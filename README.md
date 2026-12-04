# VoicePrompter

A cross-platform Flutter teleprompter and video-recording studio for iOS and Android that listens to your microphone, tracks spoken words in real time, and smoothly scrolls your script at your natural speaking pace.

## Core Features

- **Script Library:** Create, edit, delete (with undo), and paste scripts stored locally via `shared_preferences`, with live word count and estimated reading time (~140 WPM) and a preloaded welcome script on first launch.
- **Camera + Teleprompter Studio:** Full-screen live camera preview (`camera`) with front/rear lens switch, 720p/1080p quality toggle, translucent eye-line teleprompter overlay positioned close to the front camera lens, font size & opacity sliders, horizontal text mirroring, 3-second countdown, live timer, screen wakelock (`wakelock_plus`), and automatic gallery export (`gal`).
- **Voice-Following Scroll Engine:**
  - Sliding-window fuzzy word matching (8-word lookahead, punctuation stripping, prefix & Levenshtein matching, filler-word skipping, and bigram lookahead protection).
  - Automatic speech-recognizer restart (`speech_to_text`, preferring on-device recognition with graceful fallback) across pauses and ~60-second OS limits.
  - Three instant studio scroll modes: **Voice**, **Speed** (WPM auto-scroll), and **Drag** (free scroll + tap any word to re-anchor), plus iOS `AVAudioSession` `.playAndRecord` + `.mixWithOthers` configuration and non-blocking audio contention fallback.

## Local Development

```bash
flutter pub get
flutter analyze
flutter test
flutter build apk --release
```

## CI/CD Release Artifacts

The GitHub Actions workflow in `.github/workflows/build.yml` runs on pushes to `main` and manual dispatch (`workflow_dispatch`), publishing:

- **`VoicePrompter-Android-APK`** (`build/app/outputs/flutter-apk/app-release.apk`)
- **`VoicePrompter-iOS-Unsigned-IPA`** (`VoicePrompter-unsigned.ipa` for sideloading)
