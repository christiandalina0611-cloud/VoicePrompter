package com.voiceprompter.voice_prompter

import android.content.Context
import android.media.AudioManager
import android.media.AudioRecordingConfiguration
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val audioSessionChannelName = "com.voiceprompter/audio_session"
    private val audioEventsChannelName = "com.voiceprompter/audio_events"

    private val mainHandler = Handler(Looper.getMainLooper())
    private var audioManager: AudioManager? = null
    private var recordingCallback: AudioManager.AudioRecordingCallback? = null
    private var eventSink: EventChannel.EventSink? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        audioManager = applicationContext.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        MethodChannel(messenger, audioSessionChannelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "getAudioCaptureState" -> {
                    val configs = audioManager?.activeRecordingConfigurations ?: emptyList()
                    result.success(buildCaptureStateMap(configs))
                }
                else -> result.notImplemented()
            }
        }

        EventChannel(messenger, audioEventsChannelName).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                    registerRecordingCallback()
                }

                override fun onCancel(arguments: Any?) {
                    unregisterRecordingCallback()
                    eventSink = null
                }
            }
        )
    }

    override fun onDestroy() {
        unregisterRecordingCallback()
        eventSink = null
        super.onDestroy()
    }

    private fun registerRecordingCallback() {
        val manager = audioManager ?: return
        unregisterRecordingCallback()

        val callback = object : AudioManager.AudioRecordingCallback() {
            override fun onRecordingConfigChanged(configs: MutableList<AudioRecordingConfiguration>?) {
                val list = configs ?: emptyList()
                val payload = buildCaptureStateMap(list)
                mainHandler.post {
                    eventSink?.success(payload)
                }
            }
        }

        recordingCallback = callback
        try {
            manager.registerAudioRecordingCallback(callback, mainHandler)
            val current = manager.activeRecordingConfigurations
            mainHandler.post {
                eventSink?.success(buildCaptureStateMap(current))
            }
        } catch (_: Throwable) {
            recordingCallback = null
        }
    }

    private fun unregisterRecordingCallback() {
        val manager = audioManager ?: return
        val callback = recordingCallback ?: return
        try {
            manager.unregisterAudioRecordingCallback(callback)
        } catch (_: Throwable) {
            // Ignore cleanup errors during teardown.
        }
        recordingCallback = null
    }

    private fun buildCaptureStateMap(configs: List<AudioRecordingConfiguration>): Map<String, Any> {
        var silenced = false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            silenced = configs.any { it.isClientSilenced }
        }
        return mapOf(
            "type" to "audioCaptureState",
            "clientSilenced" to silenced,
            "activeCount" to configs.size
        )
    }
}
