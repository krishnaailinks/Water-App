package com.krishnaailinks.marutiwater

import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.NotFoundException
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.common.BitArray
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.multi.qrcode.QRCodeMultiReader
import com.google.zxing.oned.MultiFormatOneDReader

/** One instance per decoder worker. All positions refer to the upright, uncropped
 * image. Preview scaling and front-camera mirroring belong to the view. */
internal class FrameReader {
    private val qr = QRCodeMultiReader()
    private val hints = mapOf(
        DecodeHintType.POSSIBLE_FORMATS to listOf(
            BarcodeFormat.CODE_128, BarcodeFormat.EAN_13, BarcodeFormat.EAN_8
        )
    )
    private val linear = MultiFormatOneDReader(hints)

    fun read(yuv: ByteArray, width: Int, height: Int, clockwiseDegrees: Int): List<List<Any>> {
        if (width < 40 || height < 40 || width > yuv.size / height) return emptyList()
        val turn = (clockwiseDegrees % 360 + 360) % 360
        if (turn % 90 != 0) return emptyList()
        val source = PlanarYUVLuminanceSource(yuv, width, height, 0, 0, width, height, false)
        val image = BinaryBitmap(HybridBinarizer(source))
        val labels = mutableListOf<List<Any>>()
        try {
            for (code in qr.decodeMultiple(image)) {
                // Opposite finder patterns give the center even for rotated QR codes.
                val corners = code.resultPoints
                if (corners.size < 3) continue
                val x = (corners[0].x + corners[2].x) / (2.0 * width)
                val y = (corners[0].y + corners[2].y) / (2.0 * height)
                labels += when (turn) {
                    90 -> listOf(code.text, 1.0 - y, x)
                    180 -> listOf(code.text, 1.0 - x, 1.0 - y)
                    270 -> listOf(code.text, y, 1.0 - x)
                    else -> listOf(code.text, x, y)
                }
            }
        } catch (_: NotFoundException) {
            // Ordinary frames usually contain no QR code. Check printed bars too.
        }

        // Reuse the same thresholded Y plane. Sample just the needed rows or
        // columns instead of rotating and copying a full preview buffer.
        val bits = image.blackMatrix
        val portrait = turn == 90 || turn == 270
        val w = if (portrait) height else width
        val h = if (portrait) width else height
        val row = BitArray(w)
        val bars = mutableMapOf<String, Center>()
        for (y in h / 64 until h step maxOf(1, h / 32)) {
            if (portrait) {
                row.clear()
                for (x in 0 until w) {
                    if (bits[y, x]) row.set(x)
                }
            } else {
                bits.getRow(y, row)
            }
            for (direction in 0..1) {
                val reverse = direction == 1
                if (reverse) row.reverse()
                // Remove the decoded span to reveal a second label on the same row.
                for (attempt in 1..3) {
                    val code = try {
                        linear.decodeRow(y, row, hints)
                    } catch (_: NotFoundException) {
                        break
                    }
                    val points = code.resultPoints
                    val left = points[0].x
                    val right = points[1].x
                    val x = (left + right) / (2.0 * w)
                    val fraction = (y + 0.5) / h
                    val center = bars.getOrPut(code.text) { Center() }
                    center.add(
                        if (reverse != (turn == 90 || turn == 180)) 1.0 - x else x,
                        if (turn == 180 || turn == 270) 1.0 - fraction else fraction
                    )
                    for (i in left.toInt()..right.toInt()) if (row[i]) row.flip(i)
                }
            }
        }
        for ((value, center) in bars) {
            labels += listOf(value, center.x / center.count, center.y / center.count)
        }
        return labels
    }

    private class Center {
        var x = 0.0
        var y = 0.0
        var count = 0
        fun add(px: Double, py: Double) {
            x += px
            y += py
            count++
        }
    }
}
