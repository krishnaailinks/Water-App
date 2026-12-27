@file:Suppress("DEPRECATION")

package com.krishnaailinks.marutiwater

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.ImageFormat
import android.graphics.Matrix
import android.graphics.SurfaceTexture
import android.hardware.Camera
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import android.view.Surface
import android.view.TextureView
import android.view.View
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.platform.PlatformView
import kotlin.math.abs

/**
 * Independent backup for phones where the CameraX or ML Kit pipeline fails.
 * The older camera API here intentionally avoids the CameraX provider. All
 * Camera calls (including callbacks) stay on one worker, never the UI thread.
 */
internal class CompatCamera(
    context: Context,
    messenger: BinaryMessenger,
    viewId: Int,
    private val onClosed: (CompatCamera) -> Unit
) : PlatformView, TextureView.SurfaceTextureListener {
    private val view = TextureView(context)
    private val channel = MethodChannel(messenger, "maruti/live-camera/$viewId")
    private val main = Handler(Looper.getMainLooper())
    private val thread = HandlerThread("MarutiScanner").apply { start() }
    private val worker = Handler(thread.looper)
    private val reader = FrameReader()
    private var started = false
    @Volatile private var closed = false
    @Volatile private var epoch = 0
    private var streaming = false
    private var ratio = 0.0
    private var front = false
    // Only the worker accesses the camera.
    private var camera: Camera? = null

    init {
        view.surfaceTextureListener = this
        channel.setMethodCallHandler { call, reply ->
            when (call.method) {
                "start" -> {
                    started = true
                    view.surfaceTexture?.let { open(it) }
                }
                "stop" -> dispose()
                "flip" -> {
                    front = !front
                    view.surfaceTexture?.let { open(it) }
                }
                "torch" -> worker.post {
                    val cam = camera ?: return@post
                    runCatching {
                        val params = cam.parameters
                        params.flashMode = if (params.flashMode == Camera.Parameters.FLASH_MODE_TORCH)
                            Camera.Parameters.FLASH_MODE_OFF else Camera.Parameters.FLASH_MODE_TORCH
                        cam.parameters = params
                        controls(cam, epoch)
                    }
                }
                else -> {
                    reply.notImplemented()
                    return@setMethodCallHandler
                }
            }
            reply.success(null)
        }
    }

    override fun getView(): View = view

    private fun open(surface: SurfaceTexture) {
        if (!started || closed) return
        if (view.context.checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            channel.invokeMethod("failure", "permission")
            return
        }
        val session = ++epoch
        val useFront = front
        streaming = false
        val degrees = when (view.display?.rotation) {
            Surface.ROTATION_90 -> 90
            Surface.ROTATION_180 -> 180
            Surface.ROTATION_270 -> 270
            else -> 0
        }
        worker.post {
            release()
            connect(surface, session, useFront, degrees, 0)
        }
    }

    private fun connect(surface: SurfaceTexture, session: Int, useFront: Boolean, degrees: Int, attempt: Int) {
        if (closed || epoch != session) return
        var stage = "lens"
        try {
            val info = Camera.CameraInfo()
            val facing = if (useFront) Camera.CameraInfo.CAMERA_FACING_FRONT else Camera.CameraInfo.CAMERA_FACING_BACK
            val count = Camera.getNumberOfCameras()
            val id = (0 until count).firstOrNull {
                Camera.getCameraInfo(it, info)
                info.facing == facing
            } ?: 0
            Camera.getCameraInfo(id, info)
            val mirror = info.facing == Camera.CameraInfo.CAMERA_FACING_FRONT
            val rotation = (info.orientation + (if (mirror) degrees else -degrees) + 360) % 360
            stage = "open"
            val cam = Camera.open(id)
            camera = cam
            if (closed || epoch != session) {
                release()
                return
            }
            cam.setDisplayOrientation(if (mirror) (360 - rotation) % 360 else rotation)
            stage = "settings"
            val params = cam.parameters
            val size = params.supportedPreviewSizes?.minByOrNull {
                abs(it.width - 1280) + abs(it.height - 720)
            } ?: params.previewSize
            params.setPreviewSize(size.width, size.height)
            params.previewFormat = ImageFormat.NV21
            val focus = params.supportedFocusModes.orEmpty()
            listOf(Camera.Parameters.FOCUS_MODE_CONTINUOUS_PICTURE,
                Camera.Parameters.FOCUS_MODE_CONTINUOUS_VIDEO).firstOrNull { it in focus }
                ?.let { params.focusMode = it }
            // Some OEM camera drivers reject combinations they advertise.
            runCatching { cam.parameters = params }
            val actual = cam.parameters
            check(actual.previewFormat == ImageFormat.NV21)
            val w = actual.previewSize.width
            val h = actual.previewSize.height
            val aspect = if (rotation % 180 == 0) w.toDouble() / h else h.toDouble() / w
            main.post {
                if (epoch == session && !closed) {
                    ratio = aspect
                    scale()
                }
            }
            stage = "preview"
            cam.setPreviewTexture(surface)
            cam.setErrorCallback { error, source ->
                if (camera === source) send(session, "failure", "driver-$error")
            }
            var last = 0L
            var first = true
            cam.setPreviewCallbackWithBuffer { bytes, source ->
                if (closed || epoch != session || source !== camera || bytes == null) return@setPreviewCallbackWithBuffer
                try {
                    val now = SystemClock.uptimeMillis()
                    if (first || now - last >= 130) {
                        last = now
                        val rows = reader.read(bytes, w, h, rotation)
                        if (first) {
                            first = false
                            send(session, "frame", null)
                        }
                        if (rows.isNotEmpty()) main.post {
                            if (closed || epoch != session || view.width <= 0 || view.height <= 0) return@post
                            val crop = aspect * view.height / view.width
                            val mapped = rows.map {
                                val x = it[1] as Double
                                val y = it[2] as Double
                                listOf(it[0], 0.5 + (if (mirror) 0.5 - x else x - 0.5) * maxOf(1.0, crop),
                                    0.5 + (y - 0.5) * maxOf(1.0, 1.0 / crop))
                            }
                            channel.invokeMethod("labels", mapped)
                        }
                    }
                } catch (_: Exception) {
                    // A malformed frame should not terminate the camera worker.
                } finally {
                    if (!closed && source === camera) runCatching { source.addCallbackBuffer(bytes) }
                }
            }
            repeat(3) { cam.addCallbackBuffer(ByteArray(w * h * 3 / 2)) }
            cam.startPreview()
            controls(cam, session)
        } catch (e: Exception) {
            release()
            if (attempt < 2 && !closed && epoch == session) {
                // The previous pipeline can take a moment to release its lens.
                worker.postDelayed({ connect(surface, session, useFront, degrees, attempt + 1) }, 450L)
            } else {
                send(session, "failure", "$stage-" + e.javaClass.simpleName)
            }
        }
    }

    private fun controls(cam: Camera, session: Int) {
        val params = cam.parameters
        send(session, "controls", mapOf(
            "flip" to (Camera.getNumberOfCameras() > 1),
            "flash" to (params.supportedFlashModes?.contains(Camera.Parameters.FLASH_MODE_TORCH) == true),
            "on" to (params.flashMode == Camera.Parameters.FLASH_MODE_TORCH)
        ))
    }

    private fun send(session: Int, name: String, value: Any?) {
        main.post { if (session == epoch && !closed) channel.invokeMethod(name, value) }
    }

    private fun scale() {
        if (view.height <= 0 || view.width <= 0 || ratio <= 0) return
        val crop = (ratio * view.height / view.width).toFloat()
        view.setTransform(Matrix().apply {
            setScale(maxOf(1f, crop), maxOf(1f, 1f / crop), view.width / 2f, view.height / 2f)
        })
    }

    override fun onSurfaceTextureAvailable(surface: SurfaceTexture, width: Int, height: Int) = open(surface)
    override fun onSurfaceTextureSizeChanged(surface: SurfaceTexture, width: Int, height: Int) = scale()
    override fun onSurfaceTextureUpdated(surface: SurfaceTexture) {
        if (!streaming && started && !closed) {
            streaming = true
            channel.invokeMethod("streaming", null)
        }
    }

    override fun onSurfaceTextureDestroyed(surface: SurfaceTexture): Boolean {
        if (closed) return true
        epoch++
        worker.post {
            release()
            surface.release()
        }
        return false
    }

    private fun release() {
        val cam = camera ?: return
        camera = null
        runCatching { cam.setPreviewCallbackWithBuffer(null) }
        runCatching { cam.stopPreview() }
        runCatching { cam.release() }
    }

    override fun dispose() {
        if (closed) return
        closed = true
        epoch++
        channel.setMethodCallHandler(null)
        view.surfaceTextureListener = null
        worker.post { release() }
        thread.quitSafely()
        onClosed(this)
    }
}
