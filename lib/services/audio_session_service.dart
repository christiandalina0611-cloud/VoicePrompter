import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class AudioSessionService {
  static const MethodChannel _channel =
      MethodChannel('com.voiceprompter/audio_session');
  static const EventChannel _androidEventChannel =
      EventChannel('com.voiceprompter/audio_events');

  static Future<bool> configureForSimultaneousCapture() async {
    if (kIsWeb || !Platform.isIOS) {
      return true;
    }
    try {
      final configured =
          await _channel.invokeMethod<bool>('configureForSimultaneousCapture');
      return configured ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> isScreenCaptured() async {
    if (kIsWeb || !Platform.isIOS) {
      return false;
    }
    try {
      final captured = await _channel.invokeMethod<bool>('isScreenCaptured');
      return captured ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Stream<Map<String, dynamic>> get androidAudioEvents {
    if (kIsWeb || !Platform.isAndroid) {
      return const Stream<Map<String, dynamic>>.empty();
    }
    return _androidEventChannel
        .receiveBroadcastStream()
        .where((event) => event is Map)
        .map((event) => Map<String, dynamic>.from(event as Map))
        .handleError((Object _) {});
  }
}
