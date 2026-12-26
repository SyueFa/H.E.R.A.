package com.example.wound_app

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.ImageFormat
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CameraMetadata
import android.hardware.camera2.CaptureFailure
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.CaptureResult
import android.hardware.camera2.TotalCaptureResult
import android.hardware.camera2.params.ColorSpaceTransform
import android.hardware.camera2.params.RggbChannelVector
import android.media.Image
import android.media.ImageReader
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.util.Size
import android.view.Surface
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.File
import java.nio.ByteOrder
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.math.abs

/**
 * 直接使用 Camera2 連拍「無補光 → 補光 → 無補光」。
 *
 * 比 camera 套件多做到：鎖定白平衡、拍 RAW、回報對焦距離與鏡頭參數。
 * 不支援 RAW 的手機改拍 JPEG，並盡量固定使用 sRGB 色調曲線。
 * 所有相機操作都在單一工作執行緒依序執行。
 */
class WoundCamera(private val activity: Activity, engine: FlutterEngine) :
    MethodChannel.MethodCallHandler {

    private class CameraError(val code: String, message: String) : Exception(message)

    private val textures: TextureRegistry = engine.renderer
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "hera/camera")
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val callbackThread = HandlerThread("wound-camera").apply { start() }
    private val callbacks = Handler(callbackThread.looper)
    private val manager = activity.getSystemService(Context.CAMERA_SERVICE) as CameraManager

    private var device: CameraDevice? = null
    private var session: CameraCaptureSession? = null
    private var texture: TextureRegistry.SurfaceTextureEntry? = null
    private var preview: Surface? = null
    private var reader: ImageReader? = null
    private var info: CameraCharacteristics? = null
    private var pendingOpen: MethodChannel.Result? = null
    private var pendingRaw = true
    private var usingRaw = false

    /** 這次連拍要固定使用的曝光與白平衡。null 時鎖定自動測光的結果。 */
    private var fixed: FixedSettings? = null

    /** 換手機時設定可能一起搬過來，所以要記是哪一支手機。 */
    private val phone = "${Build.MANUFACTURER}/${Build.MODEL}"

    @Volatile private var latest: TotalCaptureResult? = null
    @Volatile private var frames = 0L

    init {
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "capabilities" -> background(result) { capabilities() }
            "open" -> openWithPermission(result, call.argument<Boolean>("raw") ?: true)
            "capture" -> background(result) {
                capture(
                    call.argument<Boolean>("resetColor") ?: false,
                    call.argument<Map<String, Any?>>("settings"),
                )
            }
            "close" -> background(result) { close(); null }
            else -> result.notImplemented()
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        worker.execute {
            close()
            callbackThread.quitSafely()
        }
        worker.shutdown()
    }

    private fun background(result: MethodChannel.Result, task: () -> Any?) {
        worker.execute {
            try {
                val value = task()
                main.post { result.success(value) }
            } catch (e: Exception) {
                val cause = if (e is ExecutionException) e.cause ?: e else e
                val code = (cause as? CameraError)?.code ?: "camera"
                main.post { result.error(code, cause.message ?: cause.toString(), null) }
            }
        }
    }

    // ---- 權限 ----

    private fun openWithPermission(result: MethodChannel.Result, raw: Boolean) {
        val granted = activity.checkSelfPermission(Manifest.permission.CAMERA)
        if (granted == PackageManager.PERMISSION_GRANTED) {
            background(result) { open(raw) }
        } else if (pendingOpen != null) {
            result.error("camera", "已經在要求相機權限", null)
        } else {
            pendingOpen = result
            pendingRaw = raw
            activity.requestPermissions(arrayOf(Manifest.permission.CAMERA), PERMISSION_REQUEST)
        }
    }

    fun onPermissionResult(requestCode: Int) {
        if (requestCode != PERMISSION_REQUEST) return
        val result = pendingOpen ?: return
        pendingOpen = null
        val granted = activity.checkSelfPermission(Manifest.permission.CAMERA)
        if (granted == PackageManager.PERMISSION_GRANTED) {
            background(result) { open(pendingRaw) }
        } else {
            result.error("permission", "沒有相機權限", null)
        }
    }

    // ---- 裝置資訊 ----

    private fun backCamera(): String = manager.cameraIdList.firstOrNull {
        manager.getCameraCharacteristics(it).get(CameraCharacteristics.LENS_FACING) ==
            CameraMetadata.LENS_FACING_BACK
    } ?: throw CameraError("noBackCamera", "這支裝置沒有後鏡頭")

    private fun capabilities(): Map<String, Any?> {
        val c = manager.getCameraCharacteristics(backCamera())
        val modes = c.get(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES) ?: IntArray(0)
        return mapOf(
            "phone" to phone,
            "raw" to (rawSize(c) != null),
            "manualSensor" to
                modes.contains(CameraMetadata.REQUEST_AVAILABLE_CAPABILITIES_MANUAL_SENSOR),
            "torch" to (c.get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true),
            "whiteBalanceLock" to
                (c.get(CameraCharacteristics.CONTROL_AWB_LOCK_AVAILABLE) == true),
            "exposureLock" to (c.get(CameraCharacteristics.CONTROL_AE_LOCK_AVAILABLE) == true),
            "srgbCurve" to hasSrgbCurve(c),
            "distance" to when (distanceCalibration(c)) {
                CameraMetadata.LENS_INFO_FOCUS_DISTANCE_CALIBRATION_CALIBRATED -> "calibrated"
                CameraMetadata.LENS_INFO_FOCUS_DISTANCE_CALIBRATION_APPROXIMATE -> "approximate"
                else -> "none"
            },
        )
    }

    private fun distanceCalibration(c: CameraCharacteristics) =
        c.get(CameraCharacteristics.LENS_INFO_FOCUS_DISTANCE_CALIBRATION)
            ?: CameraMetadata.LENS_INFO_FOCUS_DISTANCE_CALIBRATION_UNCALIBRATED

    private fun hasSrgbCurve(c: CameraCharacteristics) =
        c.get(CameraCharacteristics.TONEMAP_AVAILABLE_TONE_MAP_MODES)
            ?.contains(CameraMetadata.TONEMAP_MODE_PRESET_CURVE) == true

    /** 可以用來分析的 RAW 尺寸。缺少顯影需要的資料時是 null。 */
    private fun rawSize(c: CameraCharacteristics): Size? {
        val modes = c.get(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES) ?: return null
        val results = c.availableCaptureResultKeys
        val cfa = c.get(CameraCharacteristics.SENSOR_INFO_COLOR_FILTER_ARRANGEMENT)
        if (!modes.contains(CameraMetadata.REQUEST_AVAILABLE_CAPABILITIES_RAW) ||
            cfa == null || cfa !in 0..3 ||
            c.get(CameraCharacteristics.SENSOR_BLACK_LEVEL_PATTERN) == null ||
            c.get(CameraCharacteristics.SENSOR_INFO_WHITE_LEVEL) == null ||
            CaptureResult.COLOR_CORRECTION_GAINS !in results ||
            CaptureResult.COLOR_CORRECTION_TRANSFORM !in results
        ) return null
        // 一次要留住六張，太大的 RAW 會吃光記憶體。
        return c.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
            ?.getOutputSizes(ImageFormat.RAW_SENSOR)
            ?.filter { it.width.toLong() * it.height <= MAX_RAW_PIXELS }
            ?.maxByOrNull { it.width.toLong() * it.height }
    }

    // ---- 開關 ----

    private fun open(raw: Boolean): Map<String, Any> {
        if (raw && rawSize(manager.getCameraCharacteristics(backCamera())) != null) {
            try {
                return openWith(raw = true)
            } catch (e: CameraError) {
                // 有些手機宣稱支援 RAW 卻開不起來，改用 JPEG。
            }
        }
        return openWith(raw = false)
    }

    @SuppressLint("MissingPermission")
    private fun openWith(raw: Boolean): Map<String, Any> {
        close()
        usingRaw = raw
        try {
            val id = backCamera()
            val c = manager.getCameraCharacteristics(id)
            info = c
            val map = c.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
                ?: throw CameraError("camera", "無法取得相機支援的尺寸")
            val active = c.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE)
                ?: throw CameraError("camera", "無法取得感光元件尺寸")
            // 長寬比要跟感光元件一致，照片才會涵蓋整個感光元件，面積換算才正確。
            val aspect = active.width().toDouble() / active.height()
            val still = if (raw) rawSize(c)!!
            else pickSize(map.getOutputSizes(ImageFormat.JPEG), aspect, 1600)
            val view = pickSize(
                map.getOutputSizes(SurfaceTexture::class.java), aspect, 960,
            )

            val entry = main.createTexture(textures)
            texture = entry
            entry.surfaceTexture().setDefaultBufferSize(view.width, view.height)
            val surface = Surface(entry.surfaceTexture())
            preview = surface
            val images = ImageReader.newInstance(
                still.width, still.height,
                if (raw) ImageFormat.RAW_SENSOR else ImageFormat.JPEG, SHOTS + 1,
            )
            reader = images

            val opened = CompletableFuture<CameraDevice>()
            manager.openCamera(id, object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    // 等待逾時後才開好的相機沒有人會用，要直接關掉。
                    if (!opened.complete(camera)) camera.close()
                }

                override fun onDisconnected(camera: CameraDevice) {
                    camera.close()
                    opened.completeExceptionally(CameraError("camera", "相機被其他 App 使用"))
                }

                override fun onError(camera: CameraDevice, error: Int) {
                    camera.close()
                    opened.completeExceptionally(CameraError("camera", "相機錯誤（$error）"))
                }
            }, callbacks)
            val camera = await(opened, 5000)
            device = camera

            val configured = CompletableFuture<CameraCaptureSession>()
            @Suppress("DEPRECATION")
            camera.createCaptureSession(
                listOf(surface, images.surface),
                object : CameraCaptureSession.StateCallback() {
                    override fun onConfigured(s: CameraCaptureSession) {
                        configured.complete(s)
                    }

                    override fun onConfigureFailed(s: CameraCaptureSession) {
                        configured.completeExceptionally(CameraError("camera", "相機設定失敗"))
                    }
                },
                callbacks,
            )
            session = await(configured, 5000)
            showPreview(torch = false, locked = false)

            // 感光元件多半是橫放，直式畫面要把長寬對調。
            val rotated = orientation(c) % 180 != 0
            return mapOf(
                "textureId" to entry.id(),
                "width" to if (rotated) view.height else view.width,
                "height" to if (rotated) view.width else view.height,
                "raw" to raw,
            )
        } catch (e: Exception) {
            close()
            throw e
        }
    }

    private fun close() {
        runCatching { session?.close() }
        runCatching { device?.close() }
        runCatching { reader?.close() }
        runCatching { preview?.release() }
        texture?.let { entry -> main.post { entry.release() } }
        session = null
        device = null
        reader = null
        preview = null
        texture = null
        latest = null
    }

    private fun orientation(c: CameraCharacteristics) =
        c.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90

    /** 長寬比相符、長邊至少 [minLong] 的最小尺寸；都不夠大就取最大的。 */
    private fun pickSize(sizes: Array<Size>, aspect: Double, minLong: Int): Size {
        val matching = sizes.filter { abs(it.width.toDouble() / it.height - aspect) < 0.03 }
        if (matching.isEmpty()) throw CameraError("camera", "沒有跟感光元件比例相同的尺寸")
        return matching.filter { it.width >= minLong }.minByOrNull { it.width }
            ?: matching.maxByOrNull { it.width }!!
    }

    private fun <T> await(future: CompletableFuture<T>, millis: Long): T = try {
        future.get(millis, TimeUnit.MILLISECONDS)
    } catch (e: java.util.concurrent.TimeoutException) {
        future.cancel(true)
        throw CameraError("camera", "相機沒有回應")
    }

    // ---- 拍攝 ----

    private val previewCallback = object : CameraCaptureSession.CaptureCallback() {
        override fun onCaptureCompleted(
            s: CameraCaptureSession,
            request: CaptureRequest,
            result: TotalCaptureResult,
        ) {
            latest = result
            frames++
            if (frames % 10 == 0L) {
                val distance = distanceCm(result)
                main.post { channel.invokeMethod("distance", distance) }
            }
        }
    }

    private fun CaptureRequest.Builder.configure(torch: Boolean, locked: Boolean) {
        val c = info!!
        set(CaptureRequest.CONTROL_MODE, CameraMetadata.CONTROL_MODE_AUTO)
        // 關掉情境最佳化、特效，以及會拿到開燈前舊畫面的零延遲拍照。
        set(CaptureRequest.CONTROL_SCENE_MODE, CameraMetadata.CONTROL_SCENE_MODE_DISABLED)
        set(CaptureRequest.CONTROL_EFFECT_MODE, CameraMetadata.CONTROL_EFFECT_MODE_OFF)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            set(CaptureRequest.CONTROL_ENABLE_ZSL, false)
        }
        set(CaptureRequest.CONTROL_AE_MODE, CameraMetadata.CONTROL_AE_MODE_ON)
        set(CaptureRequest.CONTROL_AWB_MODE, CameraMetadata.CONTROL_AWB_MODE_AUTO)
        val focusModes = c.get(CameraCharacteristics.CONTROL_AF_AVAILABLE_MODES) ?: IntArray(0)
        if (focusModes.contains(CameraMetadata.CONTROL_AF_MODE_CONTINUOUS_PICTURE)) {
            set(CaptureRequest.CONTROL_AF_MODE, CameraMetadata.CONTROL_AF_MODE_CONTINUOUS_PICTURE)
        }
        if (c.get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true) {
            set(
                CaptureRequest.FLASH_MODE,
                if (torch) CameraMetadata.FLASH_MODE_TORCH else CameraMetadata.FLASH_MODE_OFF,
            )
        }
        if (c.get(CameraCharacteristics.CONTROL_AE_LOCK_AVAILABLE) == true) {
            set(CaptureRequest.CONTROL_AE_LOCK, locked)
        }
        if (c.get(CameraCharacteristics.CONTROL_AWB_LOCK_AVAILABLE) == true) {
            set(CaptureRequest.CONTROL_AWB_LOCK, locked)
        }
        if (hasSrgbCurve(c)) {
            // 固定用標準 sRGB 曲線，反算回線性才準確。
            set(CaptureRequest.TONEMAP_MODE, CameraMetadata.TONEMAP_MODE_PRESET_CURVE)
            set(CaptureRequest.TONEMAP_PRESET_CURVE, CameraMetadata.TONEMAP_PRESET_CURVE_SRGB)
        }
        if (locked) fixed?.apply(this)
    }

    private fun previewRequest(torch: Boolean, locked: Boolean): CaptureRequest.Builder =
        device!!.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
            addTarget(preview!!)
            configure(torch, locked)
        }

    private fun showPreview(torch: Boolean, locked: Boolean) {
        session!!.setRepeatingRequest(
            previewRequest(torch, locked).build(), previewCallback, callbacks,
        )
    }

    /** 等到 [done] 成立或逾時。至少等 [minFrames] 張新畫面，避免讀到舊狀態。 */
    private fun waitFrames(
        minFrames: Int,
        timeout: Long,
        done: (CaptureResult) -> Boolean = { true },
    ) {
        val start = frames
        val deadline = System.nanoTime() + timeout * 1_000_000
        while (System.nanoTime() < deadline) {
            val result = latest
            if (frames - start >= minFrames && result != null && done(result)) return
            Thread.sleep(15)
        }
        if (frames == start) throw CameraError("camera", "相機沒有回應")
    }

    private class Shot(val image: Image, val result: TotalCaptureResult)

    private fun capture(resetColor: Boolean, settings: Map<String, Any?>?): Map<String, Any?> {
        val s = session ?: throw CameraError("camera", "相機還沒開啟")
        val c = info!!
        val shots = mutableListOf<Shot>()
        val files = mutableListOf<String>()
        try {
            val reused = burst(s, shots, FixedSettings.parse(settings, phone, c))
            // 拍完才處理，連拍的間隔越短越不容易晃動。
            val lit = shots[2].result
            val color = if (usingRaw) rawColor(lit, resetColor) else null
            for (shot in shots) files += save(shot, color)
            return describe(c, lit, files, color) +
                mapOf("settings" to FixedSettings.describe(lit, phone), "reusedSettings" to reused)
        } catch (e: Exception) {
            files.forEach { File(it).delete() }
            throw e
        } finally {
            shots.forEach { it.image.close() }
        }
    }

    /** 回傳有沒有沿用 [wanted]。 */
    private fun burst(
        s: CameraCaptureSession,
        shots: MutableList<Shot>,
        wanted: FixedSettings?,
    ): Boolean {
        try {
            // 先開燈測光、對焦再鎖定，後面每張都沿用同一組設定。
            showPreview(torch = true, locked = false)
            waitFrames(12, 3000) { settled(it) }
            s.capture(
                previewRequest(torch = true, locked = false).apply {
                    set(CaptureRequest.CONTROL_AF_TRIGGER, CameraMetadata.CONTROL_AF_TRIGGER_START)
                }.build(),
                previewCallback,
                callbacks,
            )
            waitFrames(3, 1500) { focusLocked(it) }
            // 距離差太多時沿用會過亮或過暗，改用這次測光的結果。
            fixed = wanted?.takeIf { it.suits(latest) }

            showPreview(torch = false, locked = true)
            waitFrames(5, 1500)
            repeat(2) { shots += still(torch = false) }
            showPreview(torch = true, locked = true)
            waitFrames(5, 1500)
            repeat(3) { shots += still(torch = true) }
            showPreview(torch = false, locked = true)
            waitFrames(5, 1500)
            shots += still(torch = false)
            return fixed != null
        } finally {
            fixed = null
            runCatching {
                s.capture(
                    previewRequest(torch = false, locked = false).apply {
                        set(
                            CaptureRequest.CONTROL_AF_TRIGGER,
                            CameraMetadata.CONTROL_AF_TRIGGER_CANCEL,
                        )
                    }.build(),
                    previewCallback,
                    callbacks,
                )
                showPreview(torch = false, locked = false)
            }
        }
    }

    private fun describe(
        c: CameraCharacteristics,
        lit: CaptureResult,
        files: List<String>,
        color: RawColor?,
    ): Map<String, Any?> {
        val physical = c.get(CameraCharacteristics.SENSOR_INFO_PHYSICAL_SIZE)
        val pixels = c.get(CameraCharacteristics.SENSOR_INFO_PIXEL_ARRAY_SIZE)
        val active = c.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE)
        val sensorLong = if (physical == null || pixels == null || active == null) null
        else physical.width.toDouble() * active.width() / pixels.width
        return mapOf(
            "ambientBefore" to files.subList(0, 2),
            "torch" to files.subList(2, 5),
            "ambientAfter" to files.subList(5, SHOTS),
            "raw" to (color != null),
            "colorId" to color?.id,
            "distanceCm" to distanceCm(lit),
            "distanceCalibrated" to (distanceCalibration(c) ==
                CameraMetadata.LENS_INFO_FOCUS_DISTANCE_CALIBRATION_CALIBRATED),
            "focalLengthMm" to lit.get(CaptureResult.LENS_FOCAL_LENGTH)?.toDouble(),
            "sensorLongSideMm" to sensorLong,
        )
    }

    private fun settled(r: CaptureResult): Boolean {
        val ae = r.get(CaptureResult.CONTROL_AE_STATE)
        val awb = r.get(CaptureResult.CONTROL_AWB_STATE)
        val af = r.get(CaptureResult.CONTROL_AF_STATE)
        return (ae == null || ae == CaptureResult.CONTROL_AE_STATE_CONVERGED ||
            ae == CaptureResult.CONTROL_AE_STATE_FLASH_REQUIRED) &&
            (awb == null || awb == CaptureResult.CONTROL_AWB_STATE_CONVERGED) &&
            (af == null || af == CaptureResult.CONTROL_AF_STATE_PASSIVE_FOCUSED ||
                af == CaptureResult.CONTROL_AF_STATE_INACTIVE)
    }

    private fun focusLocked(r: CaptureResult): Boolean {
        val af = r.get(CaptureResult.CONTROL_AF_STATE) ?: return true
        return af == CaptureResult.CONTROL_AF_STATE_FOCUSED_LOCKED ||
            af == CaptureResult.CONTROL_AF_STATE_NOT_FOCUSED_LOCKED ||
            af == CaptureResult.CONTROL_AF_STATE_INACTIVE
    }

    /** 沒校正過的手機，回報值沒有實際單位，不能當成距離。 */
    private fun distanceCm(r: CaptureResult): Double? {
        if (distanceCalibration(info ?: return null) ==
            CameraMetadata.LENS_INFO_FOCUS_DISTANCE_CALIBRATION_UNCALIBRATED
        ) return null
        val diopters = r.get(CaptureResult.LENS_FOCUS_DISTANCE) ?: return null
        return if (diopters > 0f) 100.0 / diopters else null
    }

    private fun still(torch: Boolean): Shot {
        val images = reader!!
        val saved = CompletableFuture<Image>()
        images.setOnImageAvailableListener({ source ->
            try {
                val image = source.acquireNextImage()
                if (!saved.complete(image)) image.close()
            } catch (e: Exception) {
                saved.completeExceptionally(e)
            }
        }, callbacks)

        val completed = CompletableFuture<TotalCaptureResult>()
        val request = device!!.createCaptureRequest(CameraDevice.TEMPLATE_STILL_CAPTURE).apply {
            addTarget(images.surface)
            configure(torch, locked = true)
            if (usingRaw) {
                val maps = info!!.get(
                    CameraCharacteristics.STATISTICS_INFO_AVAILABLE_LENS_SHADING_MAP_MODES,
                )
                if (maps?.contains(CameraMetadata.STATISTICS_LENS_SHADING_MAP_MODE_ON) == true) {
                    set(
                        CaptureRequest.STATISTICS_LENS_SHADING_MAP_MODE,
                        CameraMetadata.STATISTICS_LENS_SHADING_MAP_MODE_ON,
                    )
                }
            } else {
                set(CaptureRequest.JPEG_ORIENTATION, orientation(info!!))
                set(CaptureRequest.JPEG_QUALITY, 97.toByte())
            }
        }.build()
        session!!.capture(request, object : CameraCaptureSession.CaptureCallback() {
            override fun onCaptureCompleted(
                s: CameraCaptureSession,
                r: CaptureRequest,
                result: TotalCaptureResult,
            ) {
                completed.complete(result)
            }

            override fun onCaptureFailed(
                s: CameraCaptureSession,
                r: CaptureRequest,
                failure: CaptureFailure,
            ) {
                completed.completeExceptionally(CameraError("camera", "拍照失敗"))
            }
        }, callbacks)
        try {
            val result = await(completed, 5000)
            return Shot(await(saved, 5000), result)
        } catch (e: Exception) {
            if (!saved.cancel(true)) runCatching { saved.get().close() }
            throw e
        }
    }

    // ---- 存檔與 RAW 顯影 ----

    private fun save(shot: Shot, color: RawColor?): String {
        val plane = shot.image.planes[0]
        if (color == null) {
            val bytes = ByteArray(plane.buffer.remaining()).also { plane.buffer.get(it) }
            return File.createTempFile("wound_", ".jpg", activity.cacheDir)
                .apply { writeBytes(bytes) }.path
        }
        val frame = RawDeveloper.develop(
            plane.buffer.order(ByteOrder.nativeOrder()).asShortBuffer(),
            rawInfo(shot, color),
            WORKING_LONG_SIDE,
            orientation(info!!),
        )
        return File.createTempFile("wound_", ".hlin", activity.cacheDir)
            .also { frame.writeTo(it) }.path
    }

    /** 感光元件數值轉成標準顏色的係數。[id] 不同的照片，顏色不能直接比較。 */
    private class RawColor(val id: String, val gains: FloatArray, val transform: FloatArray)

    /**
     * 補光燈的顏色固定，所以整支手機都沿用同一組係數，不受每次自動白平衡影響。
     * 做補光校正（[reset]）時重新取得。
     */
    private fun rawColor(result: CaptureResult, reset: Boolean): RawColor {
        val store = activity.getSharedPreferences("raw_color", Context.MODE_PRIVATE)
        val saved = store.getString(phone, null)?.split(';')
        if (!reset && saved?.size == 3) {
            fun floats(text: String) = text.split(',').map { it.toFloat() }.toFloatArray()
            return RawColor(saved[0], floats(saved[1]), floats(saved[2]))
        }
        val gains: RggbChannelVector = result.get(CaptureResult.COLOR_CORRECTION_GAINS)
            ?: throw CameraError("camera", "手機沒有回報白平衡資料")
        val matrix: ColorSpaceTransform = result.get(CaptureResult.COLOR_CORRECTION_TRANSFORM)
            ?: throw CameraError("camera", "手機沒有回報色彩轉換資料")
        val color = RawColor(
            "raw-${System.currentTimeMillis()}",
            floatArrayOf(gains.red, gains.greenEven, gains.greenOdd, gains.blue),
            FloatArray(9) { matrix.getElement(it % 3, it / 3).toFloat() },
        )
        store.edit().putString(
            phone,
            listOf(
                color.id, color.gains.joinToString(","), color.transform.joinToString(","),
            ).joinToString(";"),
        ).apply()
        return color
    }

    private fun rawInfo(shot: Shot, color: RawColor): RawInfo {
        val c = info!!
        val image = shot.image
        val area = c.get(CameraCharacteristics.SENSOR_INFO_PRE_CORRECTION_ACTIVE_ARRAY_SIZE)
            ?: c.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE)!!
        // RAW 可能包含有效區外的遮光像素，要切掉。
        val whole = area.right <= image.width && area.bottom <= image.height
        val left = if (whole) (area.left + 1) / 2 * 2 else 0
        val top = if (whole) (area.top + 1) / 2 * 2 else 0
        val pattern = c.get(CameraCharacteristics.SENSOR_BLACK_LEVEL_PATTERN)!!
        val map = if (c.get(CameraCharacteristics.SENSOR_INFO_LENS_SHADING_APPLIED) == true) null
        else shot.result.get(CaptureResult.STATISTICS_LENS_SHADING_CORRECTION_MAP)
        return RawInfo(
            left = left,
            top = top,
            width = ((if (whole) area.right else image.width) - left) / 2 * 2,
            height = ((if (whole) area.bottom else image.height) - top) / 2 * 2,
            rowStride = image.planes[0].rowStride / 2,
            cfa = c.get(CameraCharacteristics.SENSOR_INFO_COLOR_FILTER_ARRANGEMENT)!!,
            black = shot.result.get(CaptureResult.SENSOR_DYNAMIC_BLACK_LEVEL)
                ?: FloatArray(4) { pattern.getOffsetForIndex(it % 2, it / 2).toFloat() },
            white = (shot.result.get(CaptureResult.SENSOR_DYNAMIC_WHITE_LEVEL)
                ?: c.get(CameraCharacteristics.SENSOR_INFO_WHITE_LEVEL)!!).toFloat(),
            whiteBalance = color.gains,
            colorTransform = color.transform,
            shading = map?.let { m -> FloatArray(m.gainFactorCount).also { m.copyGainFactors(it, 0) } },
            shadingColumns = map?.columnCount ?: 0,
            shadingRows = map?.rowCount ?: 0,
        )
    }

    private companion object {
        const val PERMISSION_REQUEST = 4801

        /** 無補光 2 張、補光 3 張、無補光 1 張。 */
        const val SHOTS = 6
        const val MAX_RAW_PIXELS = 20_000_000L

        /** 跟 Dart 端的 ImagingParams.workingLongSide 一致。 */
        const val WORKING_LONG_SIDE = 800
    }
}
