import 'dart:math' as math;

class ScriptToken {
  final int index;
  final String displayText;
  final String normalized;
  final int paragraphIndex;

  const ScriptToken({
    required this.index,
    required this.displayText,
    required this.normalized,
    required this.paragraphIndex,
  });

  bool get isMatchable => normalized.isNotEmpty;
}

class VoiceScrollEngine {
  static final RegExp _nonAlphanumeric = RegExp(r'[^\p{L}\p{N}]', unicode: true);
  static final RegExp _whitespace = RegExp(r'\s+');
  static final RegExp _lineBreak = RegExp(r'\r?\n');

  static const Set<String> _fillerWords = <String>{
    'um',
    'uh',
    'uhh',
    'umm',
    'er',
    'erm',
    'ah',
    'ahh',
    'hmm',
    'hm',
  };

  static const Set<String> _commonStopwords = <String>{
    'the',
    'and',
    'a',
    'an',
    'to',
    'of',
    'in',
    'is',
    'it',
    'that',
    'for',
    'on',
    'with',
    'as',
    'at',
    'be',
    'this',
    'we',
    'you',
    'are',
    'or',
    'by',
    'i',
    'so',
    'but',
    'not',
  };

  final List<ScriptToken> tokens;
  final int lookaheadWindow;

  int _currentIndex = 0;
  int _consumedSpokenCount = 0;
  List<String> _lastTranscriptWords = <String>[];

  VoiceScrollEngine(
    String script, {
    int lookaheadWindow = 8,
  })  : lookaheadWindow = lookaheadWindow.clamp(6, 10),
        tokens = tokenize(script) {
    _skipNonMatchableFromCurrent();
  }

  int get currentIndex => _currentIndex;

  bool get isComplete => _currentIndex >= tokens.length;

  int get totalMatchableWords =>
      tokens.where((token) => token.isMatchable).length;

  double get progress {
    if (tokens.isEmpty) {
      return 0.0;
    }
    return (_currentIndex / tokens.length).clamp(0.0, 1.0);
  }

  static List<ScriptToken> tokenize(String script) {
    final trimmed = script.trim();
    if (trimmed.isEmpty) {
      return const <ScriptToken>[];
    }

    final result = <ScriptToken>[];
    final lines = trimmed.split(_lineBreak);
    var paragraphIndex = 0;

    for (final line in lines) {
      final lineTrimmed = line.trim();
      if (lineTrimmed.isEmpty) {
        continue;
      }

      final parts = lineTrimmed.split(_whitespace);
      for (final raw in parts) {
        if (raw.isEmpty) {
          continue;
        }
        result.add(
          ScriptToken(
            index: result.length,
            displayText: raw,
            normalized: normalizeWord(raw),
            paragraphIndex: paragraphIndex,
          ),
        );
      }
      paragraphIndex++;
    }

    return List<ScriptToken>.unmodifiable(result);
  }

  static String normalizeWord(String raw) {
    return raw.toLowerCase().replaceAll(_nonAlphanumeric, '');
  }

  static int levenshtein(String a, String b) {
    if (a == b) {
      return 0;
    }
    if (a.isEmpty) {
      return b.length;
    }
    if (b.isEmpty) {
      return a.length;
    }

    var previous = List<int>.generate(b.length + 1, (index) => index);
    var current = List<int>.filled(b.length + 1, 0);

    for (var i = 0; i < a.length; i++) {
      current[0] = i + 1;
      final aUnit = a.codeUnitAt(i);
      for (var j = 0; j < b.length; j++) {
        final cost = aUnit == b.codeUnitAt(j) ? 0 : 1;
        current[j + 1] = math.min(
          math.min(current[j] + 1, previous[j + 1] + 1),
          previous[j] + cost,
        );
      }
      final temp = previous;
      previous = current;
      current = temp;
    }

    return previous[b.length];
  }

  static double wordSimilarity(String spoken, String target) {
    if (spoken.isEmpty || target.isEmpty) {
      return 0.0;
    }
    if (spoken == target) {
      return 1.0;
    }

    final minLen = math.min(spoken.length, target.length);
    final maxLen = math.max(spoken.length, target.length);

    if (minLen <= 2) {
      return 0.0;
    }

    if (minLen >= 3 &&
        (target.startsWith(spoken) || spoken.startsWith(target))) {
      return (minLen / maxLen) >= 0.5 ? 0.88 : 0.78;
    }

    if (maxLen < 4) {
      return 0.0;
    }

    final dist = levenshtein(spoken, target);
    final ratio = 1.0 - (dist / maxLen);

    if (dist == 1 && maxLen >= 4) {
      return math.max(ratio, 0.85);
    }
    if (dist <= 2 && maxLen >= 6) {
      return math.max(ratio, 0.78);
    }

    return ratio >= 0.75 ? ratio : 0.0;
  }

  int processRecognizedText(String recognizedText, {bool isFinal = false}) {
    if (tokens.isEmpty || isComplete) {
      return _currentIndex;
    }

    final windowFillersAllowed = _fillersInCurrentWindow();
    final spokenWords = recognizedText
        .trim()
        .split(_whitespace)
        .map(normalizeWord)
        .where(
          (w) =>
              w.isNotEmpty &&
              (!_fillerWords.contains(w) || windowFillersAllowed.contains(w)),
        )
        .toList();

    if (spokenWords.isEmpty) {
      if (isFinal) {
        resetSpeechSession();
      }
      return _currentIndex;
    }

    // Detect recognizer session reset or partial revision shrinkage.
    if (spokenWords.length < _consumedSpokenCount) {
      final isSessionReset = _lastTranscriptWords.isNotEmpty &&
          spokenWords.first != _lastTranscriptWords.first &&
          _consumedSpokenCount >= 1;
      if (isSessionReset) {
        _consumedSpokenCount = 0;
      } else {
        _consumedSpokenCount = math.max(0, spokenWords.length - 1);
      }
    }

    var startIdx = _consumedSpokenCount;
    if (spokenWords.length - startIdx > 6) {
      startIdx = spokenWords.length - 6;
    }

    var cursor = _currentIndex;
    var lastMatchedSpokenIdx = -1;

    for (var k = startIdx; k < spokenWords.length; k++) {
      if (cursor >= tokens.length) {
        break;
      }

      final spoken = spokenWords[k];
      final maxLookaheadIndex =
          math.min(tokens.length - 1, cursor + lookaheadWindow);

      var matchedTokenIndex = -1;

      for (var j = cursor; j <= maxLookaheadIndex; j++) {
        final token = tokens[j];
        if (!token.isMatchable) {
          continue;
        }

        final score = wordSimilarity(spoken, token.normalized);
        if (score < 0.75) {
          continue;
        }

        final matchableDistance = _matchableDistance(cursor, j);

        if (matchableDistance <= 2) {
          matchedTokenIndex = j;
          break;
        }

        // Lookahead distance 3..lookaheadWindow: require either bigram confirmation
        // or a strong non-stopword content word match to prevent false jumps.
        final prevMatchableIdx = _previousMatchableIndex(j);
        final bigramConfirmed = k > 0 &&
            prevMatchableIdx >= 0 &&
            wordSimilarity(
                  spokenWords[k - 1],
                  tokens[prevMatchableIdx].normalized,
                ) >=
                0.75;

        final strongContentMatch =
            !_commonStopwords.contains(token.normalized) &&
                token.normalized.length >= 4 &&
                score >= 0.85;

        if (bigramConfirmed || strongContentMatch) {
          matchedTokenIndex = j;
          break;
        }
      }

      if (matchedTokenIndex >= 0) {
        cursor = matchedTokenIndex + 1;
        while (cursor < tokens.length && !tokens[cursor].isMatchable) {
          cursor++;
        }
        lastMatchedSpokenIdx = k;
      }
    }

    _currentIndex = cursor;

    if (lastMatchedSpokenIdx >= 0) {
      _consumedSpokenCount = lastMatchedSpokenIdx + 1;
    } else if (spokenWords.length - _consumedSpokenCount > 6) {
      _consumedSpokenCount = spokenWords.length - 6;
    }

    _lastTranscriptWords = spokenWords;

    if (isFinal) {
      resetSpeechSession();
    }

    return _currentIndex;
  }

  void resetSpeechSession() {
    _consumedSpokenCount = 0;
    _lastTranscriptWords = <String>[];
  }

  void jumpToWord(int index) {
    if (tokens.isEmpty) {
      _currentIndex = 0;
      return;
    }
    _currentIndex = index.clamp(0, tokens.length);
    _skipNonMatchableFromCurrent();
    // Ignore words already sitting in the active STT partial buffer so tracking
    // resumes cleanly from the tapped word.
    _consumedSpokenCount = _lastTranscriptWords.length;
  }

  void reset() {
    _currentIndex = 0;
    _skipNonMatchableFromCurrent();
    resetSpeechSession();
  }

  void _skipNonMatchableFromCurrent() {
    while (_currentIndex < tokens.length && !tokens[_currentIndex].isMatchable) {
      _currentIndex++;
    }
  }

  Set<String> _fillersInCurrentWindow() {
    if (tokens.isEmpty || _currentIndex >= tokens.length) {
      return const <String>{};
    }
    final end = math.min(tokens.length - 1, _currentIndex + lookaheadWindow);
    final allowed = <String>{};
    for (var i = _currentIndex; i <= end; i++) {
      final norm = tokens[i].normalized;
      if (_fillerWords.contains(norm)) {
        allowed.add(norm);
      }
    }
    return allowed;
  }

  int _matchableDistance(int fromIndex, int toIndex) {
    var distance = 0;
    for (var i = fromIndex; i < toIndex; i++) {
      if (tokens[i].isMatchable) {
        distance++;
      }
    }
    return distance;
  }

  int _previousMatchableIndex(int index) {
    for (var i = index - 1; i >= 0; i--) {
      if (tokens[i].isMatchable) {
        return i;
      }
    }
    return -1;
  }
}
