import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:gal/gal.dart';
import 'package:permission_handler/permission_handler.dart';

class StudioPermissionStatus {
  final bool cameraGranted;
  final bool microphoneGranted;
  final bool speechGranted;
  final bool galleryGranted;
  final bool permanentlyDenied;

  const StudioPermissionStatus({
    required this.cameraGranted,
    required this.microphoneGranted,
    required this.speechGranted,
    required this.galleryGranted,
    required this.permanentlyDenied,
  });

  bool get canRecordVideo => cameraGranted && microphoneGranted;
  bool get canUseVoiceFollow => microphoneGranted && speechGranted;
}

class PermissionService {
  static Future<StudioPermissionStatus> requestStudioPermissions() async {
    if (kIsWeb) {
      return const StudioPermissionStatus(
        cameraGranted: false,
        microphoneGranted: false,
        speechGranted: false,
        galleryGranted: false,
        permanentlyDenied: false,
      );
    }

    final toRequest = <Permission>[
      Permission.camera,
      Permission.microphone,
      if (Platform.isIOS) Permission.speech,
    ];

    final results = await toRequest.request();

    final cameraStatus = results[Permission.camera] ?? PermissionStatus.denied;
    final micStatus = results[Permission.microphone] ?? PermissionStatus.denied;
    final speechStatus = Platform.isIOS
        ? (results[Permission.speech] ?? PermissionStatus.denied)
        : micStatus;

    var galleryGranted = false;
    try {
      galleryGranted = await Gal.hasPermission(toAlbum: true);
      if (!galleryGranted) {
        galleryGranted = await Gal.requestPermission(toAlbum: true);
      }
      if (!galleryGranted) {
        galleryGranted = await Gal.hasPermission(toAlbum: false);
      }
    } catch (_) {
      galleryGranted = false;
    }

    final permanentlyDenied = cameraStatus.isPermanentlyDenied ||
        micStatus.isPermanentlyDenied ||
        (Platform.isIOS && speechStatus.isPermanentlyDenied);

    return StudioPermissionStatus(
      cameraGranted: cameraStatus.isGranted || cameraStatus.isLimited,
      microphoneGranted: micStatus.isGranted || micStatus.isLimited,
      speechGranted: speechStatus.isGranted || speechStatus.isLimited,
      galleryGranted: galleryGranted,
      permanentlyDenied: permanentlyDenied,
    );
  }

  static Future<bool> openSettings() => openAppSettings();
}
