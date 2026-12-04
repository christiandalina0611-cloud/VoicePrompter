import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:voice_prompter/models/prompter_settings.dart';
import 'package:voice_prompter/models/script_model.dart';
import 'package:voice_prompter/services/storage_service.dart';

void main() {
  group('ScriptModel metadata', () {
    test('calculates word count and reading time accurately', () {
      final now = DateTime(2026, 1, 1);
      final emptyScript = ScriptModel(
        id: '1',
        title: 'Empty',
        content: '   ---   ',
        createdAt: now,
        updatedAt: now,
      );
      expect(emptyScript.wordCount, 0);
      expect(emptyScript.estimatedReadTime, Duration.zero);
      expect(emptyScript.formattedReadTime, '0 sec');

      final words = List<String>.filled(140, 'hello').join(' ');
      final oneMinuteScript = ScriptModel(
        id: '2',
        title: 'One Minute',
        content: words,
        createdAt: now,
        updatedAt: now,
      );
      expect(oneMinuteScript.wordCount, 140);
      expect(oneMinuteScript.estimatedReadTime, const Duration(seconds: 60));
      expect(oneMinuteScript.formattedReadTime, '~1 min');
    });
  });

  group('StorageService persistence', () {
    test('seeds exactly 1 sample script on first launch and does not re-seed after deletion', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final storage = StorageService(prefs);

      final firstLoad = await storage.loadScripts();
      expect(firstLoad.length, 1);
      expect(firstLoad.first.title, 'Welcome to VoicePrompter');
      expect(firstLoad.first.wordCount, greaterThan(50));

      await storage.deleteScript(firstLoad.first.id);
      final afterDelete = await storage.loadScripts();
      expect(afterDelete, isEmpty);

      // Subsequent app launches keep empty state rather than re-seeding sample.
      final reloadStorage = StorageService(prefs);
      final secondLaunch = await reloadStorage.loadScripts();
      expect(secondLaunch, isEmpty);
    });

    test('supports create, update, and PrompterSettings persistence', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final prefs = await SharedPreferences.getInstance();
      final storage = StorageService(prefs);

      await storage.loadScripts();

      final now = DateTime.now().add(const Duration(minutes: 1));
      final custom = ScriptModel(
        id: 'custom-1',
        title: 'Product Demo',
        content: 'Hello everyone, let us walk through the new release.',
        createdAt: now,
        updatedAt: now,
      );
      await storage.upsertScript(custom);

      var scripts = await storage.loadScripts();
      expect(scripts.length, 2);
      expect(scripts.any((s) => s.id == 'custom-1'), isTrue);

      await storage.upsertScript(
        custom.copyWith(
          title: 'Product Demo v2',
          updatedAt: now.add(const Duration(minutes: 5)),
        ),
      );
      scripts = await storage.loadScripts();
      expect(scripts.first.title, 'Product Demo v2');

      const updatedSettings = PrompterSettings(
        fontSize: 34.0,
        overlayOpacity: 0.75,
        mirrorText: true,
        countdownEnabled: false,
        videoQuality: VideoQuality.hd720,
        scrollMode: ScrollMode.manualSpeed,
        manualWpm: 165.0,
        useFrontCamera: false,
      );
      await storage.saveSettings(updatedSettings);

      final loadedSettings = storage.loadSettings();
      expect(loadedSettings.fontSize, 34.0);
      expect(loadedSettings.overlayOpacity, 0.75);
      expect(loadedSettings.mirrorText, isTrue);
      expect(loadedSettings.countdownEnabled, isFalse);
      expect(loadedSettings.videoQuality, VideoQuality.hd720);
      expect(loadedSettings.scrollMode, ScrollMode.manualSpeed);
      expect(loadedSettings.manualWpm, 165.0);
      expect(loadedSettings.useFrontCamera, isFalse);
    });
  });
}
