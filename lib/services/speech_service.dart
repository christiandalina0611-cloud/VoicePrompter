import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

import 'audio_session_service.dart';

class SpeechService {
  static const MethodChannel _iosSpeechChannel =
      MethodChannel('com.voiceprompter/ios_speech');
  static const EventChannel _iosSpeechEvents =
      EventChannel('com.voiceprompter/ios_speech_events');

  final SpeechToText _speech = SpeechToText();

  bool _initialized = false;
  bool _shouldKeepListening = false;
  bool _isRestarting = false;
  bool _preferOnDevice = true;
  bool _receivedWordsInSession = false;
  bool _disposed = false;
  bool _isRecordingVideo = false;
  bool _isIosListening = false;
  bool _wasClientSilenced = false;

  int _sessionGeneration = 0;
  int _consecutiveErrors = 0;
  final List<DateTime> _recentErrorTimes = <DateTime>[];
  Timer? _restartTimer;
  Timer? _postListenVerifyTimer;
  String? _localeId;

  StreamSubscription<dynamic>? _iosEventSub;
  StreamSubscription<Map<String, dynamic>>? _androidAudioSub;

  void Function(String recognizedWords, bool isFinal)? onWords;
  VoidCallback? onSessionRestarted;
  void Function(bool isListening)? onListeningChanged;
  void Function(String reason, {bool isScreenCaptured})? onAudioContention;
  void Function(bool isCaptured)? onScreenCaptureChanged;

  bool get _useNativeIosEngine => !kIsWeb && Platform.isIOS;

  bool get isListening =>
      _useNativeIosEngine ? _isIosListening : _speech.isListening;
  bool get isInitialized => _initialized;
  bool get preferOnDevice => _preferOnDevice;

  Future<void> setRecordingVideo(bool recording) async {
    _isRecordingVideo = recording;
    if (!recording) {
      _recentErrorTimes.clear();
    }
    if (_useNativeIosEngine) {
      try {
        await _iosSpeechChannel.invokeMethod<bool>(
          'setRecordingVideo',
          <String, dynamic>{'recording': recording},
        );
      } catch (_) {
        // Ignore channel errors during setup/teardown.
      }
    }
  }

  Future<bool> initialize() async {
    if (_disposed) {
      return false;
    }
    if (_initialized) {
      return true;
    }

    if (_useNativeIosEngine) {
      try {
        _subscribeIosEvents();
        final ok = await _iosSpeechChannel.invokeMethod<bool>('initialize');
        _initialized = ok ?? false;
        return _initialized;
      } catch (_) {
        _initialized = false;
        return false;
      }
    }

    try {
      _initialized = await _speech.initialize(
        onStatus: _handleStatus,
        onError: _handleError,
      );
      if (_initialized) {
        final systemLocale = await _speech.systemLocale();
        _localeId = systemLocale?.localeId;
      }
      return _initialized;
    } catch (_) {
      _initialized = false;
      return false;
    }
  }

  Future<bool> startListening() async {
    if (_disposed) {
      return false;
    }
    _shouldKeepListening = true;
    _restartTimer?.cancel();
    _postListenVerifyTimer?.cancel();
    _consecutiveErrors = 0;

    if (!_initialized) {
      final ok = await initialize();
      if (!ok) {
        onListeningChanged?.call(false);
        return false;
      }
    }

    if (_useNativeIosEngine) {
      _subscribeIosEvents();
      try {
        final ok = await _iosSpeechChannel.invokeMethod<bool>('startListening');
        final started = ok ?? false;
        _isIosListening = started;
        onListeningChanged?.call(started);
        return started;
      } catch (_) {
        onListeningChanged?.call(false);
        return false;
      }
    }

    _subscribeAndroidAudioEvents();
    return _startListenCycle();
  }

  Future<void> stopListening() async {
    _shouldKeepListening = false;
    _restartTimer?.cancel();
    _postListenVerifyTimer?.cancel();
    _sessionGeneration++;
    _isRestarting = false;

    if (_useNativeIosEngine) {
      _isIosListening = false;
      try {
        await _iosSpeechChannel.invokeMethod<bool>('stopListening');
      } catch (_) {
        // Ignore cleanup errors.
      }
      onListeningChanged?.call(false);
      return;
    }

    await _androidAudioSub?.cancel();
    _androidAudioSub = null;
    _wasClientSilenced = false;

    try {
      if (_speech.isListening) {
        await _speech.stop();
      }
    } catch (_) {
      // Ignore stop errors during teardown/pause.
    }
    onListeningChanged?.call(false);
  }

  Future<void> restartSession() async {
    if (_disposed || !_shouldKeepListening) {
      return;
    }
    if (_useNativeIosEngine) {
      try {
        await _iosSpeechChannel.invokeMethod<bool>('restartSession');
      } catch (_) {
        // Ignore errors.
      }
      return;
    }

    _restartTimer?.cancel();
    _postListenVerifyTimer?.cancel();
    _sessionGeneration++;
    try {
      if (_speech.isListening) {
        await _speech.stop();
      }
    } catch (_) {
      // Proceed with restart.
    }
    await _startListenCycle();
  }

  Future<void> ensureActiveAfterRecordingChange() async {
    if (_disposed || !_shouldKeepListening) {
      return;
    }
    if (_useNativeIosEngine) {
      try {
        await _iosSpeechChannel.invokeMethod<bool>('ensureRunning');
      } catch (_) {
        // Ignore errors.
      }
      return;
    }

    if (!_speech.isListening) {
      await startListening();
    }
  }

  void _subscribeIosEvents() {
    if (_iosEventSub != null) {
      return;
    }
    _iosEventSub = _iosSpeechEvents.receiveBroadcastStream().listen(
      (dynamic rawEvent) {
        if (_disposed || rawEvent is! Map) {
          return;
        }
        final event = Map<String, dynamic>.from(rawEvent);
        final type = event['type'] as String? ?? '';

        switch (type) {
          case 'result':
            if (!_shouldKeepListening) {
              return;
            }
            final words = event['words'] as String? ?? '';
            final isFinal = event['isFinal'] as bool? ?? false;
            if (words.trim().isNotEmpty) {
              _receivedWordsInSession = true;
              _consecutiveErrors = 0;
            }
            onWords?.call(words, isFinal);
          case 'sessionRestarted':
            _receivedWordsInSession = false;
            onSessionRestarted?.call();
          case 'listeningChanged':
            final listening = event['isListening'] as bool? ?? false;
            _isIosListening = listening;
            onListeningChanged?.call(listening);
          case 'interrupted':
            _isIosListening = false;
            onListeningChanged?.call(false);
          case 'recovered':
            // Native manager automatically rolls over after interruption.
            break;
          case 'screenCaptureChanged':
            final isCaptured = event['isCaptured'] as bool? ?? false;
            onScreenCaptureChanged?.call(isCaptured);
          case 'audioContention':
            final reason = event['reason'] as String? ??
                'Audio input is currently unavailable for voice tracking.';
            final captured = event['isScreenCaptured'] as bool? ?? false;
            onAudioContention?.call(reason, isScreenCaptured: captured);
        }
      },
      onError: (Object _) {},
    );
  }

  void _subscribeAndroidAudioEvents() {
    if (_androidAudioSub != null || kIsWeb || !Platform.isAndroid) {
      return;
    }
    _androidAudioSub = AudioSessionService.androidAudioEvents.listen(
      (event) {
        if (_disposed) {
          return;
        }
        final silenced = event['clientSilenced'] as bool? ?? false;
        if (silenced && !_wasClientSilenced) {
          _wasClientSilenced = true;
          onAudioContention?.call(
            'Screen recording or another app with microphone access may interfere with speech recognition. Use VoicePrompter\'s built-in Record button or switch to Manual Speed.',
            isScreenCaptured: true,
          );
        } else if (!silenced && _wasClientSilenced) {
          _wasClientSilenced = false;
          if (_shouldKeepListening) {
            restartSession();
          }
        }
      },
      onError: (Object _) {},
    );
  }

  Future<bool> _startListenCycle() async {
    if (_disposed || !_shouldKeepListening) {
      return false;
    }
    if (_speech.isListening) {
      onListeningChanged?.call(true);
      return true;
    }

    final generation = ++_sessionGeneration;
    _receivedWordsInSession = false;
    onSessionRestarted?.call();

    try {
      await _speech.listen(
        onResult: _handleResult,
        listenOptions: SpeechListenOptions(
          partialResults: true,
          listenMode: ListenMode.dictation,
          cancelOnError: false,
          onDevice: _preferOnDevice,
          listenFor: const Duration(seconds: 55),
          pauseFor: const Duration(seconds: 5),
          localeId: _localeId,
        ),
      );
      if (_disposed || generation != _sessionGeneration) {
        return false;
      }
      onListeningChanged?.call(_speech.isListening || _shouldKeepListening);

      _postListenVerifyTimer?.cancel();
      _postListenVerifyTimer = Timer(const Duration(milliseconds: 600), () {
        if (_disposed ||
            !_shouldKeepListening ||
            generation != _sessionGeneration) {
          return;
        }
        if (!_speech.isListening && !_isRestarting) {
          _scheduleRestart(delay: const Duration(milliseconds: 250));
        }
      });
      return true;
    } catch (error) {
      if (_preferOnDevice) {
        // Fallback to hybrid/network recognition when on-device model is unavailable.
        _preferOnDevice = false;
        _scheduleRestart(delay: const Duration(milliseconds: 180));
        return false;
      }
      _recordContentionIfNeeded(error.toString());
      _scheduleRestart(delay: const Duration(milliseconds: 600));
      return false;
    }
  }

  void _handleResult(SpeechRecognitionResult result) {
    if (_disposed || !_shouldKeepListening) {
      return;
    }
    if (result.recognizedWords.trim().isNotEmpty) {
      _receivedWordsInSession = true;
      _consecutiveErrors = 0;
    }
    onWords?.call(result.recognizedWords, result.finalResult);
  }

  void _handleStatus(String status) {
    if (_disposed) {
      return;
    }
    final normalized = status.toLowerCase();
    if (normalized == 'listening') {
      _postListenVerifyTimer?.cancel();
      onListeningChanged?.call(true);
      return;
    }

    if (normalized == 'done' || normalized == 'notlistening') {
      onListeningChanged?.call(false);
      if (_shouldKeepListening) {
        _scheduleRestart(delay: const Duration(milliseconds: 220));
      }
    }
  }

  void _handleError(SpeechRecognitionError error) {
    if (_disposed) {
      return;
    }
    final msg = error.errorMsg.toLowerCase();
    _consecutiveErrors++;

    final onDeviceFailure = _preferOnDevice &&
        !_receivedWordsInSession &&
        (msg.contains('on_device') ||
            msg.contains('language_unavailable') ||
            msg.contains('network') ||
            msg.contains('client') ||
            msg.contains('not_available'));

    if (onDeviceFailure) {
      _preferOnDevice = false;
      if (_shouldKeepListening) {
        _scheduleRestart(
          delay: const Duration(milliseconds: 200),
          forceCancelIfListening: true,
        );
      }
      return;
    }

    _recordContentionIfNeeded(error.errorMsg);

    if (!_shouldKeepListening) {
      return;
    }

    if (msg.contains('permission')) {
      _shouldKeepListening = false;
      onListeningChanged?.call(false);
      onAudioContention?.call(
        'Microphone or speech recognition permission is unavailable.',
        isScreenCaptured: false,
      );
      return;
    }

    final backoffMs = (250 + (_consecutiveErrors - 1) * 250).clamp(250, 1200);
    _scheduleRestart(
      delay: Duration(milliseconds: backoffMs),
      forceCancelIfListening: true,
    );
  }

  void _recordContentionIfNeeded(String reason) {
    final lower = reason.toLowerCase();
    final isAudioContention = lower.contains('audio') ||
        lower.contains('busy') ||
        lower.contains('microphone') ||
        lower.contains('listen_failed') ||
        lower.contains('client');

    if (isAudioContention) {
      onAudioContention?.call(
        _isRecordingVideo
            ? 'Microphone contention detected during video recording. Another app or screen recorder with mic on may also interfere with speech recognition.'
            : 'Microphone is busy or silenced (for example, by system screen recording with mic on), which may interfere with speech recognition.',
        isScreenCaptured: _wasClientSilenced,
      );
      return;
    }

    final now = DateTime.now();
    _recentErrorTimes.add(now);
    _recentErrorTimes.removeWhere(
      (t) => now.difference(t) > const Duration(seconds: 5),
    );
    if (_recentErrorTimes.length >= 3 && !_receivedWordsInSession) {
      onAudioContention?.call(
        _isRecordingVideo
            ? 'Speech recognition is unavailable while recording on this device. You can switch to Manual Speed anytime.'
            : 'Speech recognition is interrupted (system screen recording with microphone enabled may interfere). Retrying automatically or use Manual Speed.',
        isScreenCaptured: _wasClientSilenced,
      );
    }
  }

  void _scheduleRestart({
    required Duration delay,
    bool forceCancelIfListening = false,
  }) {
    if (_disposed || !_shouldKeepListening || _isRestarting) {
      return;
    }
    _isRestarting = true;
    _restartTimer?.cancel();
    _restartTimer = Timer(delay, () async {
      _isRestarting = false;
      if (_disposed || !_shouldKeepListening) {
        return;
      }
      if (forceCancelIfListening && _speech.isListening) {
        try {
          await _speech.cancel();
        } catch (_) {
          // Proceed with fresh listen attempt.
        }
      }
      await _startListenCycle();
    });
  }

  Future<void> dispose() async {
    _disposed = true;
    _shouldKeepListening = false;
    _restartTimer?.cancel();
    _postListenVerifyTimer?.cancel();
    await _iosEventSub?.cancel();
    await _androidAudioSub?.cancel();

    if (_useNativeIosEngine) {
      try {
        await _iosSpeechChannel.invokeMethod<bool>('stopListening');
      } catch (_) {
        // Ignore cleanup errors.
      }
      return;
    }

    try {
      await _speech.cancel();
    } catch (_) {
      // Ignore cleanup errors.
    }
  }
}
