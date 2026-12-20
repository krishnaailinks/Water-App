package com.krishnaailinks.marutiwater

import com.google.zxing.BarcodeFormat
import com.google.zxing.MultiFormatWriter
import kotlin.math.abs

class FrameReaderTest {
    @org.junit.Test
    fun readsAllOrientations() = main()
}
private const val W = 960
private const val H = 640
private const val SERIAL = "MWS-COM-001013-Q-001"

private class Frame {
    val pixels = ByteArray(W * H) { 235.toByte() }

    fun label(format: BarcodeFormat, value: String, x: Int, y: Int, w: Int, h: Int) {
        val encoded = MultiFormatWriter().encode(value, format, w, h)
        check(encoded.width == w && encoded.height == h)
        for (j in 0 until h) for (i in 0 until w) {
            if (encoded[i, j]) pixels[(j + y) * W + i + x] = 16
        }
    }

    // Simulate how the sensor laid out a known upright scene.
    fun read(reader: FrameReader, turn: Int): List<List<Any>> {
        val nv21 = ByteArray(W * H * 3 / 2) { 128.toByte() }
        for (j in 0 until H) for (i in 0 until W) {
            val index = when (turn) {
                0 -> j * W + i
                90 -> (W - 1 - i) * H + j
                180 -> (H - 1 - j) * W + W - 1 - i
                270 -> i * H + H - 1 - j
                else -> error("unexpected orientation")
            }
            nv21[index] = pixels[j * W + i]
        }
        return if (turn % 180 == 0) reader.read(nv21, W, H, turn)
            else reader.read(nv21, H, W, turn)
    }
}

private fun List<List<Any>>.checkCenter(value: String, x: Int, y: Int) {
    val hit = single { it[0] == value }
    check(abs(hit[1] as Double - x.toDouble() / W) < .04) { hit }
    check(abs(hit[2] as Double - y.toDouble() / H) < .04) { hit }
}

fun main() {
    val reader = FrameReader()
    check(reader.read(byteArrayOf(), W, H, 0).isEmpty())
    val blank = Frame()
    check(reader.read(blank.pixels, W, H, 0).isEmpty())
    check(reader.read(blank.pixels, W, H, 15).isEmpty())
    val sample = Frame().apply { label(BarcodeFormat.QR_CODE, SERIAL, 140, 290, 200, 200) }
    val pair = Frame().apply {
        label(BarcodeFormat.QR_CODE, SERIAL, 140, 290, 200, 200)
        label(BarcodeFormat.QR_CODE, "MWS-COM-001013-Q-002", 560, 210, 240, 240)
    }
    val mixed = Frame().apply {
        label(BarcodeFormat.CODE_128, SERIAL, 125, 140, 600, 95)
        label(BarcodeFormat.EAN_13, "5901234123457", 60, 400, 340, 110)
        label(BarcodeFormat.EAN_8, "96385074", 500, 400, 340, 110)
    }
    for (turn in 0..270 step 90) {
        val one = sample.read(reader, turn)
        check(one.size == 1) { one }
        one.checkCenter(SERIAL, 240, 390)
        val both = pair.read(reader, turn)
        check(both.size == 2) { both }
        both.checkCenter(SERIAL, 240, 390)
        both.checkCenter("MWS-COM-001013-Q-002", 680, 330)
        val bars = mixed.read(reader, turn)
        check(bars.size == 3) { bars }
        bars.checkCenter(SERIAL, 425, 187)
        bars.checkCenter("5901234123457", 230, 455)
        bars.checkCenter("96385074", 670, 455)
        println("FrameReader passed at $turn degrees")
    }
}
