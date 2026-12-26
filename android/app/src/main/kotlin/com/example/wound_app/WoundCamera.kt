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
import android.media.ImageReader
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
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.math.abs

/**
 * 直接使用 Camera2 連拍「無補光 → 補光 → 無補光」。
 *
 * 比 camera 套件多做到：鎖定白平衡、固定 sRGB 色調曲線、回報對焦距離與鏡頭參數。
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

    @Volatile private var latest: TotalCaptureResult? = null
    @Volatile private var frames = 0L

    init {
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "capabilities" -> background(result) { capabilities() }
            "open" -> openWithPermission(result)
            "capture" -> background(result) { capture() }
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

    private fun openWithPermission(result: MethodChannel.Result) {
        val granted = activity.checkSelfPermission(Manifest.permission.CAMERA)
        if (granted == PackageManager.PERMISSION_GRANTED) {
            background(result) { open() }
        } else if (pendingOpen != null) {
            result.error("camera", "已經在要求相機權限", null)
        } else {
            pendingOpen = result
            activity.requestPermissions(arrayOf(Manifest.permission.CAMERA), PERMISSION_REQUEST)
        }
    }

    fun onPermissionResult(requestCode: Int) {
        if (requestCode != PERMISSION_REQUEST) return
        val result = pendingOpen ?: return
        pendingOpen = null
        val granted = activity.checkSelfPermission(Manifest.permission.CAMERA)
        if (granted == PackageManager.PERMISSION_GRANTED) {
            background(result) { open() }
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
            "raw" to modes.contains(CameraMetadata.REQUEST_AVAILABLE_CAPABILITIES_RAW),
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

    // ---- 開關 ----

    @SuppressLint("MissingPermission")
    private fun open(): Map<String, Any> {
        close()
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
            val still = pickSize(map.getOutputSizes(ImageFormat.JPEG), aspect, 1600)
            val view = pickSize(
                map.getOutputSizes(SurfaceTexture::class.java), aspect, 960,
            )

            val entry = textures.createSurfaceTexture()
            texture = entry
            entry.surfaceTexture().setDefaultBufferSize(view.width, view.height)
            val surface = Surface(entry.surfaceTexture())
            preview = surface
            val images = ImageReader.newInstance(still.width, still.height, ImageFormat.JPEG, 2)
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

    private fun capture(): Map<String, Any?> {
        val s = session ?: throw CameraError("camera", "相機還沒開啟")
        val c = info!!
        val before = mutableListOf<String>()
        val torch = mutableListOf<String>()
        val after = mutableListOf<String>()
        var lit: TotalCaptureResult? = null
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

            showPreview(torch = false, locked = true)
            waitFrames(5, 1500)
            repeat(2) { before += still(torch = false).first }
            showPreview(torch = true, locked = true)
            waitFrames(5, 1500)
            repeat(3) {
                val (path, result) = still(torch = true)
                torch += path
                lit = result
            }
            showPreview(torch = false, locked = true)
            waitFrames(5, 1500)
            after += still(torch = false).first
        } catch (e: Exception) {
            (before + torch + after).forEach { File(it).delete() }
            throw e
        } finally {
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

        val physical = c.get(CameraCharacteristics.SENSOR_INFO_PHYSICAL_SIZE)
        val pixels = c.get(CameraCharacteristics.SENSOR_INFO_PIXEL_ARRAY_SIZE)
        val active = c.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE)
        val sensorLong = if (physical == null || pixels == null || active == null) null
        else physical.width.toDouble() * active.width() / pixels.width
        return mapOf(
            "torch" to torch,
            "ambientBefore" to before,
            "ambientAfter" to after,
            "distanceCm" to lit?.let { distanceCm(it) },
            "distanceCalibrated" to (distanceCalibration(c) ==
                CameraMetadata.LENS_INFO_FOCUS_DISTANCE_CALIBRATION_CALIBRATED),
            "focalLengthMm" to lit?.get(CaptureResult.LENS_FOCAL_LENGTH)?.toDouble(),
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

    private fun still(torch: Boolean): Pair<String, TotalCaptureResult> {
        val images = reader!!
        val saved = CompletableFuture<String>()
        images.setOnImageAvailableListener({ source ->
            try {
                source.acquireNextImage().use { image ->
                    val buffer = image.planes[0].buffer
                    val bytes = ByteArray(buffer.remaining()).also { buffer.get(it) }
                    val file = File.createTempFile("wound_", ".jpg", activity.cacheDir)
                    file.writeBytes(bytes)
                    if (!saved.complete(file.path)) file.delete()
                }
            } catch (e: Exception) {
                saved.completeExceptionally(e)
            }
        }, callbacks)

        val completed = CompletableFuture<TotalCaptureResult>()
        val request = device!!.createCaptureRequest(CameraDevice.TEMPLATE_STILL_CAPTURE).apply {
            addTarget(images.surface)
            configure(torch, locked = true)
            set(CaptureRequest.JPEG_ORIENTATION, orientation(info!!))
            set(CaptureRequest.JPEG_QUALITY, 97.toByte())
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
        val result = await(completed, 5000)
        return await(saved, 5000) to result
    }

    private companion object {
        const val PERMISSION_REQUEST = 4801
    }
}
