package io.github.murayan1982.dailyrhythmcompanion

import io.flutter.embedding.engine.FlutterEngine

class InviteActivity : MainActivity() {
    private var adviceAudio: AdviceAudio? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        adviceAudio = AdviceAudio(flutterEngine.dartExecutor.binaryMessenger, cacheDir)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        adviceAudio?.close()
        adviceAudio = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
