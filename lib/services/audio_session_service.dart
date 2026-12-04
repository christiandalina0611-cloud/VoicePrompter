import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class AudioSessionService {
  static const MethodChannel _channel =
      MethodChannel('com.voiceprompter/audio_session');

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
}
