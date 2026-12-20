package com.krishnaailinks.marutiwater

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "maruti/live-camera",
            MarutiCameraFactory(this, flutterEngine.dartExecutor.binaryMessenger)
        )
    }
}
