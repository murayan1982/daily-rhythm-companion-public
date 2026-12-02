package io.github.murayan1982.dailyrhythmcompanion

import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.IOException

class SleepDebugActivity : MainActivity() {
    override val allowsSleepAdvice = true
    private var adviceAudio: AdviceAudio? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        adviceAudio = AdviceAudio(flutterEngine.dartExecutor.binaryMessenger, cacheDir)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "drc/debug_character_images")
            .setMethodCallHandler { call, result ->
                if (call.method == "load") {
                    result.success(loadCharacterPortraits())
                } else {
                    result.notImplemented()
                }
            }
    }

    private fun loadCharacterPortraits(): Map<String, ByteArray> =
        listOf("gentle_mina", "cheerful_sora", "cool_rei").mapNotNull { id ->
            try {
                id to assets.open("character_portraits/${id}_demo.png").use { it.readBytes() }
            } catch (_: IOException) {
                null
            }
        }.toMap()

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        adviceAudio?.close()
        adviceAudio = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
