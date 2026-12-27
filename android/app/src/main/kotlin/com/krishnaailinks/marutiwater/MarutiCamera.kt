package com.krishnaailinks.marutiwater

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.view.View
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.TorchState
import androidx.camera.mlkit.vision.MlKitAnalyzer
import androidx.camera.view.CameraController
import androidx.camera.view.LifecycleCameraController
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.Observer
import com.google.mlkit.vision.barcode.BarcodeScanner
import com.google.mlkit.vision.barcode.BarcodeScanning
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

// CameraX unbinds all use cases on close. Retire the previous view before
// binding a new one and ignore late disposal from an earlier route.
internal class MarutiCameraFactory(
    private val owner: LifecycleOwner,
    private val messenger: BinaryMessenger
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    private var current: PlatformView? = null

    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        current?.dispose()
        if (args == "compat") {
            return CompatCamera(context, messenger, viewId) {
                if (current === it) current = null
            }.also { current = it }
        }
        return MarutiCamera(context, owner, messenger, viewId) {
            if (current === it) current = null
        }.also { current = it }
    }
}

private class MarutiCamera(
    private val context: Context,
    private val owner: LifecycleOwner,
    messenger: BinaryMessenger,
    viewId: Int,
    private val onClosed: (MarutiCamera) -> Unit
) : PlatformView {
    private val channel = MethodChannel(messenger, "maruti/live-camera/$viewId")
    private val main = ContextCompat.getMainExecutor(context)
    private val preview = PreviewView(context).apply {
        implementationMode = PreviewView.ImplementationMode.COMPATIBLE
        scaleType = PreviewView.ScaleType.FILL_CENTER
    }
    private var camera: LifecycleCameraController? = null
    private var scanner: BarcodeScanner? = null
    private var closed = false
    private var seenFrame = false
    private var failures = 0
    private var generation = 0
    private var canFlip = false

    private val streamObserver = Observer<PreviewView.StreamState> { state ->
        if (!closed && state == PreviewView.StreamState.STREAMING) {
            channel.invokeMethod("streaming", null)
            controls()
        }
    }

    init {
        channel.setMethodCallHandler { call, reply ->
            if (closed) {
                reply.error("closed", null, null)
                return@setMethodCallHandler
            }
            try {
                when (call.method) {
                    "start" -> start()
                    "stop" -> dispose()
                    "flip" -> {
                        val current = camera
                        if (current != null && canFlip) {
                            val front = current.cameraSelector == CameraSelector.DEFAULT_FRONT_CAMERA
                            current.enableTorch(false)
                            current.cameraSelector = if (front) CameraSelector.DEFAULT_BACK_CAMERA
                                else CameraSelector.DEFAULT_FRONT_CAMERA
                            attachReader(current)
                            controls()
                        }
                    }
                    "torch" -> {
                        val current = camera
                        if (current?.cameraInfo?.hasFlashUnit() == true) {
                            val on = current.torchState.value == TorchState.ON
                            current.enableTorch(!on).addListener({ controls() }, main)
                        }
                    }
                    else -> {
                        reply.notImplemented()
                        return@setMethodCallHandler
                    }
                }
                reply.success(null)
            } catch (e: Exception) {
                reply.error(call.method, e.javaClass.simpleName, null)
            }
        }
    }

    override fun getView(): View = preview

    private fun start() {
        if (camera != null) return
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA)
            != PackageManager.PERMISSION_GRANTED) {
            fail("permission")
            return
        }
        preview.previewStreamState.observe(owner, streamObserver)
        val current = LifecycleCameraController(context)
        camera = current
        val ready = current.initializationFuture
        ready.addListener({
            if (closed || camera !== current) return@addListener
            var step = "provider"
            try {
                ready.get()
                step = "lens"
                val back = current.hasCamera(CameraSelector.DEFAULT_BACK_CAMERA)
                val front = current.hasCamera(CameraSelector.DEFAULT_FRONT_CAMERA)
                if (!back && !front) {
                    fail("no-lens")
                    return@addListener
                }
                canFlip = back && front
                step = "configure"
                current.setEnabledUseCases(CameraController.IMAGE_ANALYSIS)
                current.cameraSelector = if (back) CameraSelector.DEFAULT_BACK_CAMERA
                    else CameraSelector.DEFAULT_FRONT_CAMERA
                step = "reader"
                attachReader(current)
                step = "view"
                preview.controller = current
                step = "bind"
                current.bindToLifecycle(owner)
            } catch (e: SecurityException) {
                fail("permission")
            } catch (e: Exception) {
                fail("$step-" + (e.cause ?: e).javaClass.simpleName)
            }
        }, main)
    }

    private fun attachReader(current: LifecycleCameraController) {
        val session = ++generation
        seenFrame = false
        failures = 0
        val reader = scanner ?: BarcodeScanning.getClient().also { scanner = it }
        val analyzer = MlKitAnalyzer(
            listOf(reader), ImageAnalysis.COORDINATE_SYSTEM_VIEW_REFERENCED, main
        ) { result ->
            if (closed || generation != session) return@MlKitAnalyzer
            if (result.getThrowable(reader) != null) {
                if (++failures == 5) fail("reader")
                return@MlKitAnalyzer
            }
            val codes = result.getValue(reader) ?: return@MlKitAnalyzer
            failures = 0
            if (!seenFrame) {
                seenFrame = true
                channel.invokeMethod("frame", null)
                controls()
            }
            // Coordinates are in the visible PreviewView, including its crop,
            // rotation and mirror. Do not assume the analysis and preview
            // buffers share an aspect ratio.
            val width = preview.width.toDouble()
            val height = preview.height.toDouble()
            if (codes.isEmpty() || width <= 0 || height <= 0) return@MlKitAnalyzer
            val detections = codes.mapNotNull { code ->
                val value = code.rawValue ?: code.displayValue ?: return@mapNotNull null
                val box = code.boundingBox ?: return@mapNotNull null
                listOf(value, box.exactCenterX() / width, box.exactCenterY() / height)
            }
            if (detections.isNotEmpty()) channel.invokeMethod("labels", detections)
        }
        current.setImageAnalysisAnalyzer(main, analyzer)
    }

    private fun controls() {
        if (closed) return
        channel.invokeMethod("controls", mapOf(
            "flash" to (camera?.cameraInfo?.hasFlashUnit() == true),
            "on" to (camera?.torchState?.value == TorchState.ON),
            "flip" to canFlip
        ))
    }

    private fun fail(reason: String) {
        if (!closed) channel.invokeMethod("failure", reason)
        dispose()
    }

    override fun dispose() {
        if (closed) return
        closed = true
        channel.setMethodCallHandler(null)
        preview.previewStreamState.removeObserver(streamObserver)
        runCatching { camera?.clearImageAnalysisAnalyzer() }
        runCatching { camera?.unbind() }
        runCatching { preview.controller = null }
        runCatching { scanner?.close() }
        scanner = null
        camera = null
        onClosed(this)
    }
}
