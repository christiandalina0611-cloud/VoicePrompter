class ScriptModel {
  static final RegExp _nonAlphanumeric = RegExp(r'[^\p{L}\p{N}]', unicode: true);
  static final RegExp _whitespace = RegExp(r'\s+');

  final String id;
  final String title;
  final String content;
  final DateTime createdAt;
  final DateTime updatedAt;

  const ScriptModel({
    required this.id,
    required this.title,
    required this.content,
    required this.createdAt,
    required this.updatedAt,
  });

  int get wordCount {
    final trimmed = content.trim();
    if (trimmed.isEmpty) {
      return 0;
    }
    return trimmed
        .split(_whitespace)
        .where((token) => token.replaceAll(_nonAlphanumeric, '').isNotEmpty)
        .length;
  }

  Duration get estimatedReadTime {
    final words = wordCount;
    if (words == 0) {
      return Duration.zero;
    }
    final seconds = (words / 140.0 * 60.0).ceil();
    return Duration(seconds: seconds);
  }

  String get formattedReadTime {
    final totalSeconds = estimatedReadTime.inSeconds;
    if (totalSeconds <= 0) {
      return '0 sec';
    }
    if (totalSeconds < 60) {
      return '~$totalSeconds sec';
    }
    final minutes = totalSeconds ~/ 60;
    final seconds = totalSeconds % 60;
    if (seconds == 0) {
      return '~$minutes min';
    }
    return '~$minutes min $seconds sec';
  }

  ScriptModel copyWith({
    String? id,
    String? title,
    String? content,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return ScriptModel(
      id: id ?? this.id,
      title: title ?? this.title,
      content: content ?? this.content,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'title': title,
      'content': content,
      'createdAt': createdAt.toIso8601String(),
      'updatedAt': updatedAt.toIso8601String(),
    };
  }

  factory ScriptModel.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now();
    return ScriptModel(
      id: json['id'] as String? ?? now.microsecondsSinceEpoch.toString(),
      title: json['title'] as String? ?? 'Untitled Script',
      content: json['content'] as String? ?? '',
      createdAt: DateTime.tryParse(json['createdAt'] as String? ?? '') ?? now,
      updatedAt: DateTime.tryParse(json['updatedAt'] as String? ?? '') ?? now,
    );
  }
}
