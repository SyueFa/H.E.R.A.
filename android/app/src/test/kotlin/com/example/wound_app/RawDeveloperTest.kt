package com.example.wound_app

import java.nio.ShortBuffer
import org.junit.Assert.assertEquals
import org.junit.Test

class RawDeveloperTest {
    private val identity = floatArrayOf(1f, 0f, 0f, 0f, 1f, 0f, 0f, 0f, 1f)
    private val layouts = listOf("RGGB", "GRBG", "GBRG", "BGGR")

    /** 依濾色片排列產生 RAW。有效區外填入最大值，誤讀就會被發現。 */
    private fun raw(
        cfa: Int, w: Int, h: Int, margin: Int, stride: Int, black: Int,
        color: (x: Int, y: Int, channel: Char) -> Int,
    ): ShortBuffer {
        val data = ShortArray(stride * (h + 2 * margin)) { 0xFFFF.toShort() }
        for (y in 0 until h) for (x in 0 until w) {
            val channel = layouts[cfa][(y and 1) * 2 + (x and 1)]
            data[(y + margin) * stride + x + margin] =
                (black + color(x, y, channel)).toShort()
        }
        return ShortBuffer.wrap(data)
    }

    private fun info(
        cfa: Int, w: Int, h: Int, margin: Int, stride: Int, black: Int,
        wb: FloatArray = floatArrayOf(1f, 1f, 1f, 1f),
        transform: FloatArray = identity,
        shading: FloatArray? = null,
    ) = RawInfo(
        margin, margin, w, h, stride, cfa, FloatArray(4) { black.toFloat() },
        1000f + black, wb, transform, shading, 2, 2,
    )

    @Test
    fun everyLayoutGivesTheSameColour() {
        for (cfa in 0..3) {
            val source = raw(cfa, 64, 48, 2, 80, 64) { _, _, c ->
                when (c) { 'R' -> 600; 'G' -> 300; else -> 100 }
            }
            val out = RawDeveloper.develop(source, info(cfa, 64, 48, 2, 80, 64), 16, 0)
            assertEquals(16, out.width)
            assertEquals(12, out.height)
            for (i in 0 until 16 * 12) {
                assertEquals(0.6f, out.rgb[i * 3], 1e-4f)
                assertEquals(0.3f, out.rgb[i * 3 + 1], 1e-4f)
                assertEquals(0.1f, out.rgb[i * 3 + 2], 1e-4f)
                assertEquals(0, out.saturated[i].toInt())
            }
        }
    }

    @Test
    fun appliesWhiteBalanceThenColourTransform() {
        val source = raw(0, 8, 8, 0, 8, 0) { _, _, _ -> 100 }
        val swapRedAndBlue = floatArrayOf(0f, 0f, 1f, 0f, 1f, 0f, 1f, 0f, 0f)
        val out = RawDeveloper.develop(
            source,
            info(0, 8, 8, 0, 8, 0, floatArrayOf(2f, 1f, 1f, 3f), swapRedAndBlue), 4, 0,
        )
        assertEquals(0.3f, out.rgb[0], 1e-4f)
        assertEquals(0.1f, out.rgb[1], 1e-4f)
        assertEquals(0.2f, out.rgb[2], 1e-4f)
    }

    @Test
    fun rotatesClockwiseAndKeepsSaturationInPlace() {
        // 只有左上角過曝。順時針轉 90 度後要到右上角。
        val expected = mapOf(0 to 0, 90 to 3, 180 to 23, 270 to 20)
        for ((rotation, index) in expected) {
            val source = raw(0, 12, 8, 0, 12, 0) { x, y, _ -> if (x < 2 && y < 2) 1000 else 100 }
            val out = RawDeveloper.develop(source, info(0, 12, 8, 0, 12, 0), 6, rotation)
            assertEquals(if (rotation % 180 == 0) 6 else 4, out.width)
            assertEquals(listOf(index), out.saturated.indices.filter { out.saturated[it] > 0 })
            assertEquals(1f, out.rgb[index * 3], 1e-4f)
        }
    }

    @Test
    fun interpolatesLensShading() {
        val source = raw(0, 80, 80, 0, 80, 0) { _, _, _ -> 100 }
        // 左邊增益 1、右邊增益 3。
        val shading = FloatArray(16) { if ((it / 4) % 2 == 0) 1f else 3f }
        val out = RawDeveloper.develop(source, info(0, 80, 80, 0, 80, 0, shading = shading), 40, 0)
        assertEquals(0.1025f, out.rgb[0], 1e-3f)
        assertEquals(0.2f, (out.rgb[19 * 3] + out.rgb[20 * 3]) / 2, 1e-3f)
        assertEquals(0.2975f, out.rgb[39 * 3], 1e-3f)
    }
}
