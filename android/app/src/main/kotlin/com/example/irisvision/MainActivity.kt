package com.example.irisvision

import android.media.MediaPlayer
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "irisvision/sound")
            .setMethodCallHandler { call, result ->
                if (call.method != "beep") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val player = MediaPlayer.create(this, R.raw.ting)
                if (player == null) {
                    result.success(null)
                    return@setMethodCallHandler
                }
                // mic dibuka selepas bunyi habis
                player.setOnCompletionListener {
                    it.release()
                    result.success(null)
                }
                player.start()
            }
    }
}