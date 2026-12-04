import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

class SpeechService {
  final SpeechToText _speech = SpeechToText();

  bool _initialized = false;
  bool _shouldKeepListening = false;
  bool _isRestarting = false;
  bool _preferOnDevice = true;
  bool _receivedWordsInSession = false;
  bool _disposed = false;
  bool _isRecordingVideo = false;
  int _sessionGeneration = 0;
  int _consecutiveErrors = 0;
  final List<DateTime> _recentRecordingErrorTimes = <DateTime>[];
  Timer? _restartTimer;
  String? _localeId;

  void Function(String recognizedWords, bool isFinal)? onWords;
  VoidCallback? onSessionRestarted;
  void Function(bool isListening)? onListeningChanged;
  void Function(String reason)? onAudioContention;

  bool get isListening => _speech.isListening;
  bool get isInitialized => _initialized;
  bool get preferOnDevice => _preferOnDevice;

  void setRecordingVideo(bool recording) {
    _isRecordingVideo = recording;
    if (!recording) {
      _recentRecordingErrorTimes.clear();
    }
  }

  Future<bool> initialize() async {
    if (_disposed) {
      return false;
    }
    if (_initialized) {
      return true;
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
    _consecutiveErrors = 0;

    if (!_initialized) {
      final ok = await initialize();
      if (!ok) {
        onListeningChanged?.call(false);
        return false;
      }
    }

    return _startListenCycle();
  }

  Future<void> stopListening() async {
    _shouldKeepListening = false;
    _restartTimer?.cancel();
    _sessionGeneration++;
    _isRestarting = false;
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
    _restartTimer?.cancel();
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
    if (!_isRecordingVideo) {
      return;
    }

    final lower = reason.toLowerCase();
    final isAudioContention = lower.contains('audio') ||
        lower.contains('busy') ||
        lower.contains('microphone') ||
        lower.contains('client');

    if (isAudioContention) {
      onAudioContention?.call(
        'This device may restrict simultaneous mic access during video recording.',
      );
      return;
    }

    final now = DateTime.now();
    _recentRecordingErrorTimes.add(now);
    _recentRecordingErrorTimes.removeWhere(
      (t) => now.difference(t) > const Duration(seconds: 5),
    );
    if (_recentRecordingErrorTimes.length >= 3 && !_receivedWordsInSession) {
      onAudioContention?.call(
        'Speech recognition is unavailable while recording on this device.',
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
    try {
      await _speech.cancel();
    } catch (_) {
      // Ignore cleanup errors.
    }
  }
}
