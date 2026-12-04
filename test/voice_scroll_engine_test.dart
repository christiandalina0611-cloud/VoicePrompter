import 'package:flutter_test/flutter_test.dart';
import 'package:voice_prompter/services/voice_scroll_engine.dart';

void main() {
  group('VoiceScrollEngine tokenization', () {
    test('tokenizes paragraphs, punctuation, and preserves display text', () {
      const script = 'Hello, world!\n\nSecond paragraph — right here.';
      final engine = VoiceScrollEngine(script);

      expect(engine.tokens.length, 7);
      expect(engine.tokens[0].displayText, 'Hello,');
      expect(engine.tokens[0].normalized, 'hello');
      expect(engine.tokens[0].paragraphIndex, 0);

      expect(engine.tokens[2].displayText, 'Second');
      expect(engine.tokens[2].paragraphIndex, 1);

      expect(engine.tokens[4].displayText, '—');
      expect(engine.tokens[4].isMatchable, isFalse);

      expect(engine.totalMatchableWords, 6);
    });
  });

  group('VoiceScrollEngine sliding-window matching', () {
    test('advances word-by-word across progressive partial STT updates', () {
      final engine = VoiceScrollEngine(
        'Welcome to VoicePrompter, your smart video teleprompter.',
      );

      expect(engine.currentIndex, 0);

      engine.processRecognizedText('welcome');
      expect(engine.currentIndex, 1);

      engine.processRecognizedText('welcome to');
      expect(engine.currentIndex, 2);

      engine.processRecognizedText('welcome to voiceprompter your');
      expect(engine.currentIndex, 4);

      engine.processRecognizedText('welcome to voiceprompter your smart video');
      expect(engine.currentIndex, 6);

      engine.processRecognizedText(
        'welcome to voiceprompter your smart video teleprompter',
        isFinal: true,
      );
      expect(engine.currentIndex, 7);
      expect(engine.isComplete, isTrue);
    });

    test('ignores filler words without stalling or skipping ahead', () {
      final engine = VoiceScrollEngine(
        'Speak naturally while looking near the camera lens.',
      );

      engine.processRecognizedText('um speak uh naturally');
      expect(engine.currentIndex, 2);

      engine.processRecognizedText('um speak uh naturally er while umm looking');
      expect(engine.currentIndex, 4);
    });

    test('supports approximate Levenshtein and prefix matching', () {
      final engine = VoiceScrollEngine(
        'Teleprompter delivers natural pronunciation automatically.',
      );

      // Prefix match for partial STT word ("tele" -> "Teleprompter")
      engine.processRecognizedText('tele');
      expect(engine.currentIndex, 1);

      // Minor misrecognition (edit distance 1: "delivers" -> "deliverd")
      engine.processRecognizedText('tele deliverd');
      expect(engine.currentIndex, 2);

      // Next approximate match ("natural" -> "naturall")
      engine.processRecognizedText('tele deliverd naturall');
      expect(engine.currentIndex, 3);
    });

    test('recovers via lookahead when speaker skips 2 to 4 words', () {
      final engine = VoiceScrollEngine(
        'Today we demonstrate how smooth voice tracking keeps your presentation flowing.',
        lookaheadWindow: 8,
      );

      engine.processRecognizedText('today we');
      expect(engine.currentIndex, 2);

      // Skips "demonstrate how smooth" and lands on "voice tracking"
      engine.processRecognizedText('today we voice tracking');
      expect(engine.currentIndex, 7);
    });

    test('prevents false jumps on distant stopwords without bigram confirmation', () {
      final engine = VoiceScrollEngine(
        'Start reading carefully now and watch the camera stay focused and steady.',
        lookaheadWindow: 8,
      );

      engine.processRecognizedText('start');
      expect(engine.currentIndex, 1);

      // Distant stopword "and" at distance >= 3 without matching bigram should not jump
      engine.processRecognizedText('start noise and');
      expect(engine.currentIndex, 1);
    });

    test('does not double-match repeated words across consecutive partials', () {
      final engine = VoiceScrollEngine(
        'Use camera today and camera tomorrow.',
      );

      engine.processRecognizedText('use cam');
      expect(engine.currentIndex, 2);

      // STT refines "cam" to "camera" — must stay at index 2, not jump to second "camera"
      engine.processRecognizedText('use camera');
      expect(engine.currentIndex, 2);
    });

    test('handles speech recognizer session restart seamlessly', () {
      final engine = VoiceScrollEngine(
        'First sentence completes cleanly. Second sentence begins right after pause.',
      );

      engine.processRecognizedText(
        'first sentence completes cleanly',
        isFinal: true,
      );
      expect(engine.currentIndex, 4);

      engine.resetSpeechSession();
      engine.processRecognizedText('second sentence');
      expect(engine.currentIndex, 6);
    });

    test('detects short-phrase recognizer reset after 1-2 words without stalling', () {
      final engine = VoiceScrollEngine(
        'Hello everyone today we test continuous tracking.',
      );

      engine.processRecognizedText('hello everyone');
      expect(engine.currentIndex, 2);

      // Recognizer silently resets after 2 words and emits a fresh 1-word phrase
      engine.processRecognizedText('today');
      expect(engine.currentIndex, 3);
    });

    test('supports manual jumpToWord forward and backward', () {
      final engine = VoiceScrollEngine(
        'One two three four five six seven eight.',
      );

      engine.processRecognizedText('one two three');
      expect(engine.currentIndex, 3);

      // Tap back to word index 1 ("two")
      engine.jumpToWord(1);
      expect(engine.currentIndex, 1);

      // Previously spoken buffer words are ignored; new spoken words continue from 1
      engine.processRecognizedText('one two three two');
      expect(engine.currentIndex, 2);

      // Tap forward to index 5 ("six")
      engine.jumpToWord(5);
      expect(engine.currentIndex, 5);
    });
  });
}
