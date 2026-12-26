package com.example.wound_app

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.graphics.ImageFormat
import android.graphics.Rect
import android.graphics.YuvImage
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.media.Image
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Surface
import com.google.ar.core.ArCoreApk
import com.google.ar.core.CameraConfigFilter
import com.google.ar.core.Config
import com.google.ar.core.Coordinates2d
import com.google.ar.core.Frame
import com.google.ar.core.Session
import com.google.ar.core.TrackingState
import com.google.ar.core.exceptions.NotYetAvailableException
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.ByteArrayOutputStream
import java.nio.ByteOrder
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.abs
import kotlin.math.min

/** 用 ARCore 取得照片與對齊好的深度點，供 Dart 端計算實際面積。 */
class DepthScanner(private val activity: Activity, engine: FlutterEngine) :
    MethodChannel.MethodCallHandler {

    private class ScanError(val code: String, message: String) : Exception(message)

    private val textures: TextureRegistry = engine.renderer
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "hera/depth")
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private var scan: Scan? = null

    /** 目前用第幾個相機設定（解析度由高到低）。找到能用的之後，下次直接沿用。 */
    @Volatile private var camera = 0

    init {
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "supported" -> background(result) { availability().isSupported }
            "open" -> background(result) { open(call.argument<Boolean>("depth") ?: true) }
            "snap" -> background(result) {
                (scan ?: throw ScanError("depth", "掃描還沒開始")).snap()
            }
            "close" -> background(result) { close(); null }
            else -> result.notImplemented()
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        worker.execute { close() }
        worker.shutdown()
    }

    private fun background(result: MethodChannel.Result, task: () -> Any?) {
        worker.execute {
            try {
                val value = task()
                main.post { result.success(value) }
            } catch (e: Exception) {
                val cause = if (e is ExecutionException) e.cause ?: e else e
                val code = (cause as? ScanError)?.code ?: "depth"
                main.post { result.error(code, describe(cause), null) }
            }
        }
    }

    /** ARCore 的例外多半沒有說明文字，改成看得懂的訊息。 */
    private fun describe(e: Throwable): String = when {
        e is ScanError -> e.message!!
        e.javaClass.name.startsWith("com.google.ar") ->
            "AR 服務無法使用，請更新 Google Play 的 AR 服務後再試（${e.javaClass.simpleName}）"
        else -> e.message ?: e.toString()
    }

    /** 第一次查詢可能要等 ARCore 確認裝置，最多等 5 秒。 */
    private fun availability(): ArCoreApk.Availability {
        val deadline = System.nanoTime() + 5_000_000_000
        var value = ArCoreApk.getInstance().checkAvailability(activity)
        while (value.isTransient && System.nanoTime() < deadline) {
            Thread.sleep(200)
            value = ArCoreApk.getInstance().checkAvailability(activity)
        }
        return value
    }

    /** [depth] 只有測試時會是 false：模擬器沒有深度，但其他步驟仍然可以檢查。 */
    private fun open(depth: Boolean): Map<String, Any> {
        close()
        if (activity.checkSelfPermission(Manifest.permission.CAMERA) !=
            PackageManager.PERMISSION_GRANTED
        ) throw ScanError("permission", "沒有相機權限")
        if (!availability().isSupported) throw ScanError("unsupported", "這支手機不支援 ARCore")

        val installed = CompletableFuture<ArCoreApk.InstallStatus>()
        main.post {
            try {
                installed.complete(ArCoreApk.getInstance().requestInstall(activity, true))
            } catch (e: Exception) {
                installed.completeExceptionally(e)
            }
        }
        if (installed.get(10, TimeUnit.SECONDS) != ArCoreApk.InstallStatus.INSTALLED) {
            throw ScanError("install", "請先安裝 Google Play 的 AR 服務，裝好後再試一次")
        }
        val started = Scan(depth)
        scan = started
        try {
            started.start()
        } catch (e: Exception) {
            close()
            throw e
        }
        return mapOf("textureId" to started.textureId, "width" to WIDTH, "height" to HEIGHT)
    }

    private fun close() {
        scan?.stop()
        scan = null
    }

    /** 一次連線結束的原因。 */
    private enum class End { STOPPED, WRONG_SIZE, STALLED }

    /** 一次掃描。ARCore 與 OpenGL 都只在 [thread] 上使用。 */
    private inner class Scan(private val depth: Boolean) {
        private val entry = main.createTexture(textures)
        private val ready = CompletableFuture<Unit>()
        private val request = AtomicReference<CompletableFuture<Map<String, Any>>?>()
        private val thread = Thread(::run, "wound-depth")
        @Volatile private var running = true
        val textureId get() = entry.id()

        fun start() {
            thread.start()
            ready.get(15, TimeUnit.SECONDS)
        }

        fun stop() {
            running = false
            thread.join(5000)
            main.post { entry.release() }
        }

        fun snap(): Map<String, Any> {
            val future = CompletableFuture<Map<String, Any>>()
            request.set(future)
            try {
                return future.get(5, TimeUnit.SECONDS)
            } catch (e: TimeoutException) {
                request.compareAndSet(future, null)
                throw ScanError("notReady", "相機還沒準備好，請稍等再試")
            }
        }

        private fun run() {
            try {
                entry.surfaceTexture().setDefaultBufferSize(WIDTH, HEIGHT)
                // 照片對不上鏡頭資料時換下一個相機設定，整個重建才能確定相機正常恢復。
                while (true) {
                    when (scan()) {
                        End.STOPPED -> break
                        End.WRONG_SIZE -> camera++
                        End.STALLED -> {
                            Log.w("wound-depth", "相機畫面停住，重新連線")
                            sendState(false, 0, null)
                        }
                    }
                }
            } catch (e: Exception) {
                if (!ready.completeExceptionally(e)) {
                    request.getAndSet(null)?.completeExceptionally(e)
                    main.post { channel.invokeMethod("failed", describe(e)) }
                }
            } finally {
                request.getAndSet(null)?.completeExceptionally(ScanError("depth", "掃描已經結束"))
            }
        }

        /** 用目前的相機設定掃描，直到停止或需要重建。 */
        private fun scan(): End {
            var preview: ArPreview? = null
            var session: Session? = null
            try {
                val view = ArPreview(Surface(entry.surfaceTexture()), WIDTH, HEIGHT)
                preview = view
                val s = Session(activity)
                session = s
                configure(s)
                s.setCameraTextureName(view.cameraTexture)
                s.setDisplayGeometry(Surface.ROTATION_0, WIDTH, HEIGHT)
                s.resume()
                ready.complete(Unit)
                return loop(s, view)
            } finally {
                runCatching { session?.pause() }
                runCatching { session?.close() }
                runCatching { preview?.release() }
            }
        }

        private fun configure(s: Session) {
            val mode = if (!depth) Config.DepthMode.DISABLED
            else listOf(Config.DepthMode.RAW_DEPTH_ONLY, Config.DepthMode.AUTOMATIC)
                .firstOrNull { s.isDepthModeSupported(it) }
                ?: throw ScanError("unsupported", "這支手機的 ARCore 不支援深度")
            // 傷口在畫面裡很小，從解析度最高的相機影像開始試。
            s.cameraConfig = s.getSupportedCameraConfigs(CameraConfigFilter(s))
                .sortedByDescending { it.imageSize.width.toLong() * it.imageSize.height }
                .getOrNull(camera)
                ?: throw ScanError("unsupported", "這支手機的 AR 鏡頭資料跟照片對不上，無法量測")
            s.configure(
                s.config.apply {
                    depthMode = mode
                    focusMode = Config.FocusMode.AUTO
                    planeFindingMode = Config.PlaneFindingMode.DISABLED
                    lightEstimationMode = Config.LightEstimationMode.DISABLED
                    updateMode = Config.UpdateMode.BLOCKING
                },
            )
        }

        /**
         * 有些裝置交出來的照片尺寸跟選定的設定不同，鏡頭參數就對不上照片。
         * 還沒有照片時回傳 null。
         */
        private fun verify(s: Session, frame: Frame): Boolean? = try {
            frame.acquireCameraImage().use { image ->
                val lens = frame.camera.imageIntrinsics
                Log.i(
                    "wound-depth",
                    "設定 $camera ${s.cameraConfig.imageSize}，照片 ${image.width}x${image.height}，" +
                        "鏡頭 ${lens.imageDimensions.toList()}，焦距 " +
                        "${lens.focalLength.toList()}，中心 ${lens.principalPoint.toList()}",
                )
                matches(image, frame)
            }
        } catch (e: NotYetAvailableException) {
            null
        }

        private fun matches(image: Image, frame: Frame): Boolean {
            val (w, h) = frame.camera.imageIntrinsics.imageDimensions
            return image.width == w && image.height == h
        }

        private fun loop(s: Session, view: ArPreview): End {
            var count = 0
            var verified = false
            var lastFrame = 0L
            var lastChange = System.nanoTime()
            while (running) {
                val frame = s.update()
                if (frame.timestamp != lastFrame) {
                    lastFrame = frame.timestamp
                    lastChange = System.nanoTime()
                } else {
                    // 相機偶爾會停止送出畫面，重建後會恢復。重建後仍完全沒有畫面才放棄。
                    val waited = System.nanoTime() - lastChange
                    if (lastFrame != 0L && waited > STALL_NANOS) return End.STALLED
                    if (waited > START_NANOS) throw ScanError("depth", "相機沒有畫面，請重新掃描")
                }
                if (frame.timestamp == 0L) continue
                view.draw(frame)
                if (!verified) {
                    verified = verify(s, frame)?.also { if (!it) return End.WRONG_SIZE } ?: false
                    continue
                }
                request.getAndSet(null)?.let { future ->
                    try {
                        future.complete(capture(s, frame))
                    } catch (e: NotYetAvailableException) {
                        future.completeExceptionally(notReady())
                    } catch (e: Exception) {
                        future.completeExceptionally(e)
                    }
                }
                if (count++ % 10 == 0) report(frame)
            }
            return End.STOPPED
        }

        private fun report(frame: Frame) {
            val (w, h) = frame.camera.imageIntrinsics.imageDimensions
            val points = runCatching { depthPoints(frame, w, h) }.getOrDefault(FloatArray(0))
            val near = (points.indices step 3).filter {
                abs(points[it] - w / 2f) < h * 0.15f && abs(points[it + 1] - h / 2f) < h * 0.15f
            }.map { points[it + 2] }.sorted()
            sendState(
                frame.camera.trackingState == TrackingState.TRACKING,
                near.size, near.getOrNull(near.size / 2)?.let { it / 10.0 },
            )
        }

        private fun sendState(tracking: Boolean, points: Int, distanceCm: Double?) {
            val state = mapOf(
                "tracking" to tracking, "points" to points, "distanceCm" to distanceCm,
            )
            main.post { channel.invokeMethod("state", state) }
        }

        private fun notReady() = ScanError("notReady", "還沒量到深度，請慢慢左右移動手機")

        private fun capture(s: Session, frame: Frame): Map<String, Any> {
            if (depth && frame.camera.trackingState != TrackingState.TRACKING) throw notReady()
            val rotation = (activity.getSystemService(CameraManager::class.java))
                .getCameraCharacteristics(s.cameraConfig.cameraId)
                .get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90
            frame.acquireCameraImage().use { image ->
                val lens = frame.camera.imageIntrinsics
                if (!matches(image, frame)) {
                    throw ScanError("depth", "鏡頭資料跟照片的尺寸不同，無法量測")
                }
                val points =
                    if (depth) depthPoints(frame, image.width, image.height) else FloatArray(0)
                if (depth && points.isEmpty()) throw notReady()
                // 只留中央，保持原始解析度。座標都改成以裁切後的左上角為準。
                val side = min(CROP, min(image.width, image.height)) / 2 * 2
                val left = (image.width - side) / 4 * 2
                val top = (image.height - side) / 4 * 2
                for (i in points.indices step 3) {
                    points[i] -= left
                    points[i + 1] -= top
                }
                return mapOf(
                    "photo" to jpeg(image, left, top, side),
                    "side" to side,
                    "rotation" to rotation,
                    "points" to points,
                    "fx" to lens.focalLength[0].toDouble(),
                    "fy" to lens.focalLength[1].toDouble(),
                    "cx" to lens.principalPoint[0].toDouble() - left,
                    "cy" to lens.principalPoint[1].toDouble() - top,
                )
            }
        }

        /** 可信的深度點：在 [width]×[height] 影像上的座標 x、y 與深度（公釐），三個一組。 */
        private fun depthPoints(frame: Frame, width: Int, height: Int): FloatArray {
            frame.acquireRawDepthImage16Bits().use { depth ->
                frame.acquireRawDepthConfidenceImage().use { confidence ->
                    val w = depth.width
                    val h = depth.height
                    val values = depth.planes[0]
                    val z = values.buffer.order(ByteOrder.LITTLE_ENDIAN)
                    val trust = confidence.planes[0]
                    val trustData = trust.buffer
                    val texture = ArrayList<Float>()
                    val depths = ArrayList<Float>()
                    for (y in 0 until h) for (x in 0 until w) {
                        val mm = z.getShort(y * values.rowStride + x * 2).toInt() and 0xFFFF
                        val c = trustData.get(y * trust.rowStride + x * trust.pixelStride)
                            .toInt() and 0xFF
                        if (mm == 0 || c < MIN_CONFIDENCE) continue
                        texture += (x + 0.5f) / w
                        texture += (y + 0.5f) / h
                        depths += mm.toFloat()
                    }
                    if (depths.isEmpty()) return FloatArray(0)
                    val pixels = FloatArray(texture.size)
                    frame.transformCoordinates2d(
                        Coordinates2d.TEXTURE_NORMALIZED, texture.toFloatArray(),
                        Coordinates2d.IMAGE_NORMALIZED, pixels,
                    )
                    return FloatArray(depths.size * 3) {
                        when (it % 3) {
                            0 -> pixels[it / 3 * 2] * width
                            1 -> pixels[it / 3 * 2 + 1] * height
                            else -> depths[it / 3]
                        }
                    }
                }
            }
        }

        private fun jpeg(image: Image, left: Int, top: Int, side: Int): ByteArray {
            val (yPlane, uPlane, vPlane) = image.planes
            // ARCore 每次取 buffer 都會建立新物件，先取出來再逐像素讀。
            val (yData, uData, vData) = listOf(yPlane.buffer, uPlane.buffer, vPlane.buffer)
            val nv21 = ByteArray(side * side * 3 / 2)
            var out = 0
            for (row in top until top + side) for (col in left until left + side) {
                nv21[out++] = yData.get(row * yPlane.rowStride + col * yPlane.pixelStride)
            }
            for (row in top / 2 until (top + side) / 2) {
                for (col in left / 2 until (left + side) / 2) {
                    nv21[out++] = vData.get(row * vPlane.rowStride + col * vPlane.pixelStride)
                    nv21[out++] = uData.get(row * uPlane.rowStride + col * uPlane.pixelStride)
                }
            }
            return ByteArrayOutputStream().also {
                YuvImage(nv21, ImageFormat.NV21, side, side, null)
                    .compressToJpeg(Rect(0, 0, side, side), 95, it)
            }.toByteArray()
        }
    }

    private companion object {
        const val WIDTH = 720
        const val HEIGHT = 1280
        const val CROP = 640

        /** 畫面停住多久就重新連線，以及開啟後最多等多久。 */
        const val STALL_NANOS = 3_000_000_000L
        const val START_NANOS = 10_000_000_000L

        /** ARCore 文件建議捨棄信心低於一半的深度。 */
        const val MIN_CONFIDENCE = 128
    }
}
