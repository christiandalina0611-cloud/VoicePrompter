import 'package:camera/camera.dart';

enum ScrollMode {
  voiceFollow,
  manualSpeed,
  manualDrag;

  String get label {
    switch (this) {
      case ScrollMode.voiceFollow:
        return 'Voice';
      case ScrollMode.manualSpeed:
        return 'Speed';
      case ScrollMode.manualDrag:
        return 'Drag';
    }
  }
}

enum VideoQuality {
  hd720,
  fullHd1080;

  ResolutionPreset get resolutionPreset {
    switch (this) {
      case VideoQuality.hd720:
        return ResolutionPreset.high;
      case VideoQuality.fullHd1080:
        return ResolutionPreset.veryHigh;
    }
  }

  String get label {
    switch (this) {
      case VideoQuality.hd720:
        return '720p';
      case VideoQuality.fullHd1080:
        return '1080p';
    }
  }
}

class PrompterSettings {
  static const double minFontSize = 18.0;
  static const double maxFontSize = 52.0;
  static const double minOverlayOpacity = 0.0;
  static const double maxOverlayOpacity = 0.90;
  static const double minManualWpm = 60.0;
  static const double maxManualWpm = 260.0;

  final double fontSize;
  final double overlayOpacity;
  final bool mirrorText;
  final bool countdownEnabled;
  final VideoQuality videoQuality;
  final ScrollMode scrollMode;
  final double manualWpm;
  final bool useFrontCamera;

  const PrompterSettings({
    this.fontSize = 28.0,
    this.overlayOpacity = 0.55,
    this.mirrorText = false,
    this.countdownEnabled = true,
    this.videoQuality = VideoQuality.fullHd1080,
    this.scrollMode = ScrollMode.voiceFollow,
    this.manualWpm = 140.0,
    this.useFrontCamera = true,
  });

  PrompterSettings copyWith({
    double? fontSize,
    double? overlayOpacity,
    bool? mirrorText,
    bool? countdownEnabled,
    VideoQuality? videoQuality,
    ScrollMode? scrollMode,
    double? manualWpm,
    bool? useFrontCamera,
  }) {
    return PrompterSettings(
      fontSize: (fontSize ?? this.fontSize).clamp(minFontSize, maxFontSize),
      overlayOpacity: (overlayOpacity ?? this.overlayOpacity)
          .clamp(minOverlayOpacity, maxOverlayOpacity),
      mirrorText: mirrorText ?? this.mirrorText,
      countdownEnabled: countdownEnabled ?? this.countdownEnabled,
      videoQuality: videoQuality ?? this.videoQuality,
      scrollMode: scrollMode ?? this.scrollMode,
      manualWpm: (manualWpm ?? this.manualWpm).clamp(minManualWpm, maxManualWpm),
      useFrontCamera: useFrontCamera ?? this.useFrontCamera,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'fontSize': fontSize,
      'overlayOpacity': overlayOpacity,
      'mirrorText': mirrorText,
      'countdownEnabled': countdownEnabled,
      'videoQuality': videoQuality.name,
      'scrollMode': scrollMode.name,
      'manualWpm': manualWpm,
      'useFrontCamera': useFrontCamera,
    };
  }

  factory PrompterSettings.fromJson(Map<String, dynamic> json) {
    final rawFontSize = (json['fontSize'] as num?)?.toDouble() ?? 28.0;
    final rawOpacity = (json['overlayOpacity'] as num?)?.toDouble() ?? 0.55;
    final rawWpm = (json['manualWpm'] as num?)?.toDouble() ?? 140.0;

    final qualityName = json['videoQuality'] as String?;
    final quality = VideoQuality.values.firstWhere(
      (q) => q.name == qualityName,
      orElse: () => VideoQuality.fullHd1080,
    );

    final modeName = json['scrollMode'] as String?;
    final mode = ScrollMode.values.firstWhere(
      (m) => m.name == modeName,
      orElse: () => ScrollMode.voiceFollow,
    );

    return PrompterSettings(
      fontSize: rawFontSize.clamp(minFontSize, maxFontSize),
      overlayOpacity: rawOpacity.clamp(minOverlayOpacity, maxOverlayOpacity),
      mirrorText: json['mirrorText'] as bool? ?? false,
      countdownEnabled: json['countdownEnabled'] as bool? ?? true,
      videoQuality: quality,
      scrollMode: mode,
      manualWpm: rawWpm.clamp(minManualWpm, maxManualWpm),
      useFrontCamera: json['useFrontCamera'] as bool? ?? true,
    );
  }
}
