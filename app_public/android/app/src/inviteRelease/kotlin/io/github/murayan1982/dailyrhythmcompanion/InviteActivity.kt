package io.github.murayan1982.dailyrhythmcompanion

import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class InviteActivity : MainActivity() {
    override val allowsSleepAdvice = true
    private var connectionChannel: MethodChannel? = null
    private var adviceAudio: AdviceAudio? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        adviceAudio = AdviceAudio(messenger, cacheDir)
        val settings = getSharedPreferences("drc_invite_connection", MODE_PRIVATE)
        connectionChannel = MethodChannel(messenger, "drc/invite_connection").also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "readOrigin" -> result.success(settings.getString("origin", null))
                    "writeOrigin" -> {
                        val origin = call.arguments as? String
                        if (origin == null) {
                            result.error("invalid_origin", "Expected an HTTPS origin.", null)
                        } else {
                            settings.edit().putString("origin", origin).apply()
                            result.success(null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        connectionChannel?.setMethodCallHandler(null)
        connectionChannel = null
        adviceAudio?.close()
        adviceAudio = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
