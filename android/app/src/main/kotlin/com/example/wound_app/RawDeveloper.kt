package com.example.wound_app

import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.ShortBuffer
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** 顯影一張 RAW 需要的感光元件資料。通道順序都是 R、偶數列 G、奇數列 G、B。 */
class RawInfo(
    /** 有效區域在緩衝區裡的位置，左上角必須是偶數。 */
    val left: Int,
    val top: Int,
    val width: Int,
    val height: Int,
    /** 每列的樣本數，可能比影像寬度大。 */
    val rowStride: Int,
    /** 濾色片排列：0=RGGB、1=GRBG、2=GBRG、3=BGGR。 */
    val cfa: Int,
    /** 2×2 區塊由左到右、由上到下的黑電位。 */
    val black: FloatArray,
    val white: Float,
    val whiteBalance: FloatArray,
    /** 感光元件 RGB 轉線性 sRGB，列優先。 */
    val colorTransform: FloatArray,
    /** 鏡頭陰影增益，[列][行][通道] 攤平。沒有時是 null。 */
    val shading: FloatArray?,
    val shadingColumns: Int,
    val shadingRows: Int,
)

class LinearFrame(
    val width: Int,
    val height: Int,
    val rgb: FloatArray,
    val saturated: ByteArray,
) {
    /** 小端序：HLIN、寬、高、float32 RGB、每像素一個位元組的截斷標記。 */
    fun writeTo(file: File) {
        val buffer = ByteBuffer.allocate(12 + rgb.size * 4 + saturated.size)
            .order(ByteOrder.LITTLE_ENDIAN)
        buffer.put("HLIN".toByteArray()).putInt(width).putInt(height)
        rgb.forEach { buffer.putFloat(it) }
        buffer.put(saturated)
        file.writeBytes(buffer.array())
    }
}

/** 把 RAW 直接平均縮小成線性 sRGB，不經過手機的降噪、銳化與色調處理。 */
object RawDeveloper {
    private const val SATURATED = 0.97f

    private val CHANNELS = arrayOf(
        intArrayOf(0, 1, 2, 3), // RGGB
        intArrayOf(1, 0, 3, 2), // GRBG
        intArrayOf(1, 3, 0, 2), // GBRG
        intArrayOf(3, 1, 2, 0), // BGGR
    )

    fun develop(raw: ShortBuffer, info: RawInfo, longSide: Int, rotation: Int): LinearFrame {
        // 每個輸出像素至少要涵蓋一組完整的 2×2 濾色片。
        val scale = min(
            longSide.toDouble() / max(info.width, info.height), 0.5,
        )
        val w = max(1, (info.width * scale).roundToInt())
        val h = max(1, (info.height * scale).roundToInt())
        val channels = CHANNELS[info.cfa]

        val sums = FloatArray(w * h * 4)
        val counts = IntArray(w * h * 4)
        val saturated = ByteArray(w * h)
        val limit = info.black.max() + SATURATED * (info.white - info.black.max())
        // 以 2×2 區塊決定輸出位置，四個通道才會落在同一格。
        val columns = IntArray(info.width) { x ->
            min(w - 1, ((x and 1.inv()) * w.toLong() / info.width).toInt())
        }
        val line = ShortArray(info.width)
        for (y in 0 until info.height) {
            val outRow = min(h - 1, ((y and 1.inv()) * h.toLong() / info.height).toInt()) * w
            raw.position((info.top + y) * info.rowStride + info.left)
            raw.get(line)
            val rowOffset = (y and 1) * 2
            for (x in 0 until info.width) {
                val position = rowOffset + (x and 1)
                val value = (line[x].toInt() and 0xFFFF).toFloat()
                val cell = outRow + columns[x]
                val i = cell * 4 + channels[position]
                sums[i] += value - info.black[position]
                counts[i]++
                if (value >= limit) saturated[cell] = 1
            }
        }

        val ranges = FloatArray(4)
        for (position in 0..3) {
            ranges[channels[position]] = info.white - info.black[position]
        }
        val swap = rotation % 180 != 0
        val outW = if (swap) h else w
        val outH = if (swap) w else h
        val rgb = FloatArray(w * h * 3)
        val flags = ByteArray(w * h)
        val c = FloatArray(4)
        val m = info.colorTransform
        for (y in 0 until h) for (x in 0 until w) {
            val cell = y * w + x
            for (k in 0..3) {
                val mean = sums[cell * 4 + k] / max(1, counts[cell * 4 + k]) / ranges[k]
                c[k] = mean * info.whiteBalance[k] * shade(info, x, y, w, h, k)
            }
            val g = (c[1] + c[2]) / 2
            val target = when (rotation) {
                90 -> x * outW + (h - 1 - y)
                180 -> (h - 1 - y) * outW + (w - 1 - x)
                270 -> (w - 1 - x) * outW + y
                else -> cell
            }
            for (k in 0..2) {
                val v = m[k * 3] * c[0] + m[k * 3 + 1] * g + m[k * 3 + 2] * c[3]
                rgb[target * 3 + k] = max(0f, v)
            }
            flags[target] = saturated[cell]
        }
        return LinearFrame(outW, outH, rgb, flags)
    }

    /** 雙線性內插鏡頭陰影增益。 */
    private fun shade(info: RawInfo, x: Int, y: Int, w: Int, h: Int, channel: Int): Float {
        val map = info.shading ?: return 1f
        val u = (x + 0.5f) / w * (info.shadingColumns - 1)
        val v = (y + 0.5f) / h * (info.shadingRows - 1)
        val x0 = u.toInt()
        val y0 = v.toInt()
        val x1 = min(x0 + 1, info.shadingColumns - 1)
        val y1 = min(y0 + 1, info.shadingRows - 1)
        val fx = u - x0
        val fy = v - y0
        fun at(cx: Int, cy: Int) = map[(cy * info.shadingColumns + cx) * 4 + channel]
        return (at(x0, y0) * (1 - fx) + at(x1, y0) * fx) * (1 - fy) +
            (at(x0, y1) * (1 - fx) + at(x1, y1) * fx) * fy
    }
}
