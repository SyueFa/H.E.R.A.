package com.example.wound_app

import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraMetadata
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.CaptureResult
import android.hardware.camera2.params.ColorSpaceTransform
import android.hardware.camera2.params.RggbChannelVector
import android.util.Rational
import kotlin.math.roundToInt

/** 建檔時的曝光與白平衡，追蹤時沿用，照片之間才好比較。 */
class FixedSettings private constructor(
    private val iso: Int,
    private val exposureNs: Long,
    private val gains: RggbChannelVector?,
    private val transform: ColorSpaceTransform?,
) {
    fun apply(request: CaptureRequest.Builder) {
        request.set(CaptureRequest.CONTROL_AE_MODE, CameraMetadata.CONTROL_AE_MODE_OFF)
        request.set(CaptureRequest.SENSOR_SENSITIVITY, iso)
        request.set(CaptureRequest.SENSOR_EXPOSURE_TIME, exposureNs)
        if (gains != null && transform != null) {
            request.set(CaptureRequest.CONTROL_AWB_MODE, CameraMetadata.CONTROL_AWB_MODE_OFF)
            request.set(
                CaptureRequest.COLOR_CORRECTION_MODE,
                CameraMetadata.COLOR_CORRECTION_MODE_TRANSFORM_MATRIX,
            )
            request.set(CaptureRequest.COLOR_CORRECTION_GAINS, gains)
            request.set(CaptureRequest.COLOR_CORRECTION_TRANSFORM, transform)
        }
    }

    /** 跟現在測光的結果相差不到 [MAX_RATIO] 倍才適合沿用。 */
    fun suits(metered: CaptureResult?): Boolean {
        val nowIso = metered?.get(CaptureResult.SENSOR_SENSITIVITY) ?: return false
        val nowExposure = metered.get(CaptureResult.SENSOR_EXPOSURE_TIME) ?: return false
        return isClose(iso.toDouble() * exposureNs, nowIso.toDouble() * nowExposure)
    }

    companion object {
        private const val MAX_RATIO = 1.6

        fun isClose(a: Double, b: Double) =
            a > 0 && b > 0 && a / b in 1 / MAX_RATIO..MAX_RATIO

        /** 不是同一支手機、手機不支援手動控制或資料不完整時回傳 null。 */
        fun parse(
            values: Map<String, Any?>?,
            phone: String,
            c: CameraCharacteristics,
        ): FixedSettings? {
            if (values == null || values["phone"] != phone) return null
            val modes = c.get(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES) ?: return null
            if (CameraMetadata.REQUEST_AVAILABLE_CAPABILITIES_MANUAL_SENSOR !in modes) return null
            val iso = (values["iso"] as? Number)?.toInt() ?: return null
            val exposure = (values["exposureNs"] as? Number)?.toLong() ?: return null
            if (c.get(CameraCharacteristics.SENSOR_INFO_SENSITIVITY_RANGE)?.contains(iso) != true ||
                c.get(CameraCharacteristics.SENSOR_INFO_EXPOSURE_TIME_RANGE)
                    ?.contains(exposure) != true
            ) return null

            val color = CameraMetadata.REQUEST_AVAILABLE_CAPABILITIES_MANUAL_POST_PROCESSING in modes
            val g = numbers(values["gains"], 4)?.takeIf { color }
            val t = numbers(values["transform"], 9)?.takeIf { color }
            return FixedSettings(
                iso, exposure,
                g?.let {
                    RggbChannelVector(
                        it[0].toFloat(), it[1].toFloat(), it[2].toFloat(), it[3].toFloat(),
                    )
                },
                t?.let { m ->
                    ColorSpaceTransform(Array(9) { Rational((m[it] * 10000).roundToInt(), 10000) })
                },
            )
        }

        private fun numbers(value: Any?, size: Int): List<Double>? =
            (value as? List<*>)?.mapNotNull { (it as? Number)?.toDouble() }
                ?.takeIf { it.size == size }

        /** 存起來供之後沿用。手機沒有回報曝光時回傳 null。 */
        fun describe(result: CaptureResult, phone: String): Map<String, Any?>? {
            val iso = result.get(CaptureResult.SENSOR_SENSITIVITY) ?: return null
            val exposure = result.get(CaptureResult.SENSOR_EXPOSURE_TIME) ?: return null
            val gains = result.get(CaptureResult.COLOR_CORRECTION_GAINS)
            val matrix = result.get(CaptureResult.COLOR_CORRECTION_TRANSFORM)
            return mapOf(
                "phone" to phone,
                "iso" to iso,
                "exposureNs" to exposure,
                "gains" to gains?.let {
                    listOf(it.red, it.greenEven, it.greenOdd, it.blue).map(Float::toDouble)
                },
                "transform" to matrix?.let { m ->
                    List(9) { m.getElement(it % 3, it / 3).toDouble() }
                },
            )
        }
    }
}
