import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:gal/gal.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../models/prompter_settings.dart';
import '../models/script_model.dart';
import '../services/audio_session_service.dart';
import '../services/permission_service.dart';
import '../services/speech_service.dart';
import '../services/storage_service.dart';
import '../services/voice_scroll_engine.dart';
import '../theme/app_theme.dart';
import '../widgets/teleprompter_overlay.dart';

class StudioScreen extends StatefulWidget {
  final ScriptModel script;
  final StorageService storageService;

  const StudioScreen({
    super.key,
    required this.script,
    required this.storageService,
  });

  @override
  State<StudioScreen> createState() => _StudioScreenState();
}

class _StudioScreenState extends State<StudioScreen>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  final ScrollController _scrollController = ScrollController();
  final GlobalKey<TeleprompterOverlayState> _overlayKey =
      GlobalKey<TeleprompterOverlayState>();

  late PrompterSettings _settings;
  late VoiceScrollEngine _engine;
  late SpeechService _speechService;
  late final Ticker _manualScrollTicker;

  List<CameraDescription> _cameras = <CameraDescription>[];
  CameraController? _cameraController;
  StudioPermissionStatus? _permissions;

  bool _isInitializing = true;
  bool _isSwitchingCamera = false;
  bool _isRecording = false;
  bool _isSavingVideo = false;
  bool _isVoiceTrackingActive = false;
  bool _isListeningLive = false;
  bool _isManualScrolling = false;
  bool _showAppearanceControls = false;
  bool _isUserDragging = false;
  bool _isScreenCaptured = false;
  bool _bannerDismissedForCurrentCapture = false;

  int? _countdownSeconds;
  Timer? _countdownTimer;
  Timer? _recordingTimer;
  Duration _recordingDuration = Duration.zero;
  Duration _lastTickerElapsed = Duration.zero;

  String? _cameraError;
  String? _contentionBanner;
  String _lastRecognizedSnippet = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _settings = widget.storageService.loadSettings();
    _engine = VoiceScrollEngine(widget.script.content, lookaheadWindow: 8);
    _speechService = SpeechService()
      ..onWords = _handleRecognizedWords
      ..onSessionRestarted = _handleSpeechSessionRestarted
      ..onListeningChanged = _handleListeningChanged
      ..onAudioContention = _handleAudioContention
      ..onScreenCaptureChanged = _handleScreenCaptureChanged;

    _manualScrollTicker = createTicker(_onManualScrollTick);

    WakelockPlus.enable();
    _initializeStudio();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _countdownTimer?.cancel();
    _recordingTimer?.cancel();
    _manualScrollTicker.dispose();
    _speechService.dispose();
    _cameraController?.dispose();
    _scrollController.dispose();
    WakelockPlus.disable();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      _handleAppPaused();
    } else if (state == AppLifecycleState.resumed) {
      _handleAppResumed();
    }
  }

  Future<void> _handleAppPaused() async {
    _cancelCountdown();
    _stopManualAutoScroll();
    await _speechService.stopListening();
    if (_isRecording) {
      await _stopRecordingAndSave();
    }
    final controller = _cameraController;
    if (controller != null) {
      _cameraController = null;
      if (mounted) {
        setState(() {});
      }
      await controller.dispose();
    }
  }

  Future<void> _handleAppResumed() async {
    if (!mounted) {
      return;
    }
    final captured = await AudioSessionService.isScreenCaptured();
    if (mounted) {
      setState(() {
        _isScreenCaptured = captured;
        if (!captured) {
          _bannerDismissedForCurrentCapture = false;
        }
      });
    }
    if (_permissions?.canRecordVideo == true && _cameraController == null) {
      await _initCamera();
    }
    if (_settings.scrollMode == ScrollMode.voiceFollow &&
        _isVoiceTrackingActive) {
      await _startVoiceTracking();
    }
  }

  Future<void> _initializeStudio() async {
    setState(() {
      _isInitializing = true;
      _cameraError = null;
    });

    final perms = await PermissionService.requestStudioPermissions();
    if (!mounted) {
      return;
    }

    final captured = await AudioSessionService.isScreenCaptured();
    if (!mounted) {
      return;
    }

    setState(() {
      _permissions = perms;
      _isScreenCaptured = captured;
    });

    if (!perms.canRecordVideo) {
      setState(() {
        _isInitializing = false;
      });
      return;
    }

    await AudioSessionService.configureForSimultaneousCapture();
    await _initCamera();

    if (_settings.scrollMode == ScrollMode.voiceFollow) {
      await _startVoiceTracking();
    }

    if (mounted) {
      setState(() {
        _isInitializing = false;
      });
    }
  }

  Future<void> _initCamera() async {
    try {
      _cameras = await availableCameras();
      if (_cameras.isEmpty) {
        if (mounted) {
          setState(() {
            _cameraError = 'No cameras were found on this device.';
          });
        }
        return;
      }

      final preferredDirection = _settings.useFrontCamera
          ? CameraLensDirection.front
          : CameraLensDirection.back;

      final selected = _cameras.firstWhere(
        (c) => c.lensDirection == preferredDirection,
        orElse: () => _cameras.first,
      );

      final controller = CameraController(
        selected,
        _settings.videoQuality.resolutionPreset,
        enableAudio: true,
      );

      await controller.initialize();
      await AudioSessionService.configureForSimultaneousCapture();
      try {
        await controller.prepareForVideoRecording();
      } catch (_) {
        // Not all Android implementations require explicit prepareForVideoRecording.
      }

      if (!mounted) {
        await controller.dispose();
        return;
      }

      setState(() {
        _cameraController = controller;
        _cameraError = null;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _cameraError = 'Unable to start camera preview: $e';
        });
      }
    }
  }

  Future<void> _reconfigureCamera() async {
    if (_isRecording || _countdownSeconds != null || _isSwitchingCamera) {
      return;
    }
    setState(() {
      _isSwitchingCamera = true;
    });

    final old = _cameraController;
    _cameraController = null;
    if (mounted) {
      setState(() {});
    }
    await old?.dispose();
    await _initCamera();

    if (mounted) {
      setState(() {
        _isSwitchingCamera = false;
      });
    }
  }

  Future<void> _startVoiceTracking() async {
    if (_permissions != null && !_permissions!.canUseVoiceFollow) {
      setState(() {
        _isVoiceTrackingActive = false;
        _contentionBanner =
            'Speech recognition permission is unavailable. Use Manual Speed to scroll.';
      });
      return;
    }

    await AudioSessionService.configureForSimultaneousCapture();
    _engine.resetSpeechSession();
    setState(() {
      _isVoiceTrackingActive = true;
    });

    final started = await _speechService.startListening();
    if (!started && mounted) {
      setState(() {
        _isVoiceTrackingActive = _speechService.isListening;
      });
    }
  }

  Future<void> _pauseVoiceTracking() async {
    await _speechService.stopListening();
    if (mounted) {
      setState(() {
        _isVoiceTrackingActive = false;
        _isListeningLive = false;
      });
    }
  }

  void _handleSpeechSessionRestarted() {
    _engine.resetSpeechSession();
  }

  void _handleListeningChanged(bool isListening) {
    if (!mounted) {
      return;
    }
    setState(() {
      _isListeningLive = isListening;
    });
  }

  void _handleRecognizedWords(String words, bool isFinal) {
    if (!mounted || _settings.scrollMode != ScrollMode.voiceFollow) {
      return;
    }

    final previousIndex = _engine.currentIndex;
    final updatedIndex = _engine.processRecognizedText(words, isFinal: isFinal);

    final trimmed = words.trim();
    final snippet = trimmed.length > 48
        ? '...${trimmed.substring(trimmed.length - 48)}'
        : trimmed;

    if (updatedIndex != previousIndex || snippet != _lastRecognizedSnippet) {
      setState(() {
        _lastRecognizedSnippet = snippet;
        if (updatedIndex != previousIndex) {
          _contentionBanner = null;
          _bannerDismissedForCurrentCapture = true;
        }
      });
    }
  }

  void _handleAudioContention(String reason, {bool isScreenCaptured = false}) {
    if (!mounted) {
      return;
    }
    setState(() {
      _contentionBanner = reason;
      if (isScreenCaptured) {
        _isScreenCaptured = true;
        _bannerDismissedForCurrentCapture = false;
      }
    });
  }

  void _handleScreenCaptureChanged(bool isCaptured) {
    if (!mounted) {
      return;
    }
    setState(() {
      if (isCaptured && !_isScreenCaptured) {
        _bannerDismissedForCurrentCapture = false;
      } else if (!isCaptured) {
        _bannerDismissedForCurrentCapture = false;
        _contentionBanner = null;
      }
      _isScreenCaptured = isCaptured;
    });
  }

  void _updateSettings(PrompterSettings next) {
    setState(() {
      _settings = next;
    });
    widget.storageService.saveSettings(next);
  }

  Future<void> _setScrollMode(ScrollMode mode) async {
    if (_settings.scrollMode == mode) {
      return;
    }

    _updateSettings(_settings.copyWith(scrollMode: mode));

    if (mode == ScrollMode.voiceFollow) {
      _stopManualAutoScroll();
      setState(() {
        _contentionBanner = null;
      });
      await _startVoiceTracking();
      if (mounted && !_engine.isComplete) {
        _overlayKey.currentState?.scrollToWord(
          _engine.currentIndex,
          animate: true,
          allowBackward: true,
        );
      }
    } else if (mode == ScrollMode.manualSpeed) {
      await _pauseVoiceTracking();
      setState(() {
        _contentionBanner = null;
      });
      if (_isRecording) {
        _startManualAutoScroll();
      }
    } else {
      _stopManualAutoScroll();
      await _pauseVoiceTracking();
      setState(() {
        _contentionBanner = null;
      });
    }
  }

  void _startManualAutoScroll() {
    if (_isManualScrolling) {
      return;
    }
    _lastTickerElapsed = Duration.zero;
    setState(() {
      _isManualScrolling = true;
    });
    if (!_manualScrollTicker.isActive) {
      _manualScrollTicker.start();
    }
  }

  void _stopManualAutoScroll() {
    if (_manualScrollTicker.isActive) {
      _manualScrollTicker.stop();
    }
    if (mounted && _isManualScrolling) {
      setState(() {
        _isManualScrolling = false;
      });
    } else {
      _isManualScrolling = false;
    }
  }

  void _onManualScrollTick(Duration elapsed) {
    if (!mounted ||
        !_isManualScrolling ||
        _settings.scrollMode != ScrollMode.manualSpeed ||
        _isUserDragging ||
        !_scrollController.hasClients) {
      _lastTickerElapsed = elapsed;
      return;
    }

    if (_lastTickerElapsed == Duration.zero) {
      _lastTickerElapsed = elapsed;
      return;
    }

    final dtSeconds = (elapsed - _lastTickerElapsed).inMicroseconds / 1000000.0;
    _lastTickerElapsed = elapsed;
    if (dtSeconds <= 0 || dtSeconds > 0.25) {
      return;
    }

    final maxExtent = _scrollController.position.maxScrollExtent;
    if (maxExtent <= 0) {
      return;
    }

    final wordTotal = _engine.totalMatchableWords;
    if (wordTotal <= 0) {
      return;
    }

    final totalSeconds = ((wordTotal / _settings.manualWpm) * 60.0).clamp(2.0, 3600.0);
    final pixelsPerSecond = maxExtent / totalSeconds;
    final nextOffset =
        (_scrollController.offset + pixelsPerSecond * dtSeconds).clamp(0.0, maxExtent);

    _scrollController.jumpTo(nextOffset);

    if (_engine.tokens.isNotEmpty) {
      final ratio = (nextOffset / maxExtent).clamp(0.0, 1.0);
      final estimatedIndex =
          (ratio * (_engine.tokens.length - 1)).round().clamp(0, _engine.tokens.length - 1);
      if (estimatedIndex != _engine.currentIndex) {
        _engine.jumpToWord(estimatedIndex);
        setState(() {});
      }
    }

    if (nextOffset >= maxExtent - 0.5) {
      _stopManualAutoScroll();
    }
  }

  void _handleWordTap(int tokenIndex) {
    _engine.jumpToWord(tokenIndex);
    setState(() {});
    if (_settings.scrollMode == ScrollMode.voiceFollow) {
      _overlayKey.currentState?.scrollToWord(
        _engine.currentIndex,
        animate: true,
        allowBackward: true,
      );
    }
  }

  void _resetScriptToStart() {
    _stopManualAutoScroll();
    _engine.reset();
    setState(() {
      _lastRecognizedSnippet = '';
    });
    if (_settings.scrollMode == ScrollMode.voiceFollow) {
      _overlayKey.currentState?.scrollToWord(
        0,
        animate: true,
        allowBackward: true,
      );
    } else if (_scrollController.hasClients) {
      _scrollController.animateTo(
        0.0,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      );
    }
  }

  Future<void> _onRecordButtonPressed() async {
    if (_isSavingVideo || _isSwitchingCamera) {
      return;
    }
    if (_countdownSeconds != null) {
      _cancelCountdown();
      return;
    }
    if (_isRecording) {
      await _stopRecordingAndSave();
      return;
    }

    final controller = _cameraController;
    if (controller == null || !controller.value.isInitialized) {
      return;
    }

    if (_settings.countdownEnabled) {
      _startCountdown();
    } else {
      await _beginRecording();
    }
  }

  void _startCountdown() {
    _countdownTimer?.cancel();
    setState(() {
      _countdownSeconds = 3;
    });

    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      final current = _countdownSeconds ?? 0;
      if (current <= 1) {
        timer.cancel();
        setState(() {
          _countdownSeconds = null;
        });
        _beginRecording();
      } else {
        setState(() {
          _countdownSeconds = current - 1;
        });
      }
    });
  }

  void _cancelCountdown() {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    if (mounted && _countdownSeconds != null) {
      setState(() {
        _countdownSeconds = null;
      });
    }
  }

  Future<void> _beginRecording() async {
    final controller = _cameraController;
    if (controller == null || !controller.value.isInitialized) {
      return;
    }

    try {
      await controller.startVideoRecording();

      await _speechService.setRecordingVideo(true);
      _recordingDuration = Duration.zero;
      _recordingTimer?.cancel();
      _recordingTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) {
          setState(() {
            _recordingDuration += const Duration(seconds: 1);
          });
        }
      });

      if (mounted) {
        setState(() {
          _isRecording = true;
        });
      }

      if (_settings.scrollMode == ScrollMode.voiceFollow) {
        Future<void>.delayed(const Duration(milliseconds: 400), () async {
          if (!mounted || !_isRecording) {
            return;
          }
          if (_settings.scrollMode == ScrollMode.voiceFollow) {
            await _speechService.ensureActiveAfterRecordingChange();
          }
        });
      } else if (_settings.scrollMode == ScrollMode.manualSpeed) {
        _startManualAutoScroll();
      }
    } catch (e) {
      await _speechService.setRecordingVideo(false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not start recording: $e')),
        );
      }
    }
  }

  Future<void> _stopRecordingAndSave() async {
    final controller = _cameraController;
    _recordingTimer?.cancel();
    _recordingTimer = null;
    await _speechService.setRecordingVideo(false);
    _stopManualAutoScroll();

    if (controller == null || !controller.value.isRecordingVideo) {
      if (mounted) {
        setState(() {
          _isRecording = false;
        });
      }
      return;
    }

    setState(() {
      _isRecording = false;
      _isSavingVideo = true;
    });

    XFile? recordedFile;
    try {
      recordedFile = await controller.stopVideoRecording();

      var hasGalleryAccess = await Gal.hasPermission(toAlbum: true);
      if (!hasGalleryAccess) {
        hasGalleryAccess = await Gal.requestPermission(toAlbum: true);
      }

      var savedToAlbum = true;
      try {
        await Gal.putVideo(recordedFile.path, album: 'VoicePrompter');
      } on GalException {
        savedToAlbum = false;
        await Gal.putVideo(recordedFile.path);
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            backgroundColor: const Color(0xFF0F172A),
            content: Row(
              children: [
                const Icon(
                  Icons.check_circle_rounded,
                  color: Color(0xFF34D399),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    savedToAlbum
                        ? 'Video saved to gallery (VoicePrompter album).'
                        : 'Video saved to your device gallery.',
                    style: const TextStyle(color: Colors.white),
                  ),
                ),
              ],
            ),
          ),
        );
      }
    } on GalException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Gallery save failed: ${e.type.message}'),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to save recording: $e')),
        );
      }
    } finally {
      if (recordedFile != null) {
        try {
          final tempFile = File(recordedFile.path);
          if (await tempFile.exists()) {
            await tempFile.delete();
          }
        } catch (_) {
          // Ignore temp file cleanup errors.
        }
      }
      if (mounted) {
        setState(() {
          _isSavingVideo = false;
        });
      }
    }
  }

  Future<void> _handleBackPressed() async {
    if (_countdownSeconds != null) {
      _cancelCountdown();
      return;
    }
    if (!_isRecording) {
      if (mounted) {
        Navigator.of(context).pop();
      }
      return;
    }

    final shouldStopAndLeave = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Recording in Progress'),
        content: const Text(
          'Stop and save your current take before leaving the studio?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Keep Recording'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Stop & Save'),
          ),
        ],
      ),
    );

    if (shouldStopAndLeave == true) {
      await _stopRecordingAndSave();
      if (mounted) {
        Navigator.of(context).pop();
      }
    }
  }

  String _formatTimer(Duration duration) {
    final minutes = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
    final hours = duration.inHours;
    if (hours > 0) {
      return '${hours.toString().padLeft(2, '0')}:$minutes:$seconds';
    }
    return '$minutes:$seconds';
  }

  @override
  Widget build(BuildContext context) {
    if (!_isInitializing && _permissions != null && !_permissions!.canRecordVideo) {
      return _buildPermissionsRequiredView();
    }

    final screenHeight = MediaQuery.sizeOf(context).height;
    final overlayHeight = (screenHeight * 0.36).clamp(210.0, 320.0);

    return PopScope(
      canPop: !_isRecording && _countdownSeconds == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _handleBackPressed();
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          fit: StackFit.expand,
          children: [
            _buildCameraPreviewLayer(),
            SafeArea(
              child: Column(
                children: [
                  _buildTopToolbar(),
                  const SizedBox(height: 6),
                  TeleprompterOverlay(
                    key: _overlayKey,
                    tokens: _engine.tokens,
                    activeWordIndex: _engine.currentIndex,
                    fontSize: _settings.fontSize,
                    overlayOpacity: _settings.overlayOpacity,
                    mirrorText: _settings.mirrorText,
                    scrollController: _scrollController,
                    autoCenterActiveWord:
                        _settings.scrollMode == ScrollMode.voiceFollow,
                    height: overlayHeight,
                    onWordTap: _handleWordTap,
                    onUserDragStart: () {
                      _isUserDragging = true;
                    },
                    onUserDragEnd: () {
                      _isUserDragging = false;
                    },
                  ),
                  if (_settings.scrollMode == ScrollMode.voiceFollow &&
                      (_contentionBanner != null ||
                          (_isScreenCaptured &&
                              !_bannerDismissedForCurrentCapture)))
                    _buildContentionBanner(),
                  const Spacer(),
                  if (_showAppearanceControls) _buildAppearanceDrawer(),
                  _buildBottomStudioDock(),
                ],
              ),
            ),
            if (_countdownSeconds != null) _buildCountdownOverlay(),
            if (_isSavingVideo)
              Container(
                color: Colors.black.withValues(alpha: 0.56),
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 26,
                      vertical: 22,
                    ),
                    decoration: BoxDecoration(
                      color: AppTheme.surface,
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(color: AppTheme.hairline),
                    ),
                    child: const Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 28,
                          height: 28,
                          child: CircularProgressIndicator(
                            color: AppTheme.accentPeach,
                            strokeWidth: 2.8,
                          ),
                        ),
                        SizedBox(height: 14),
                        Text(
                          'Saving video to gallery...',
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: AppTheme.inkPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildCameraPreviewLayer() {
    if (_cameraError != null) {
      return Container(
        color: AppTheme.canvas,
        padding: const EdgeInsets.all(24),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 68,
                height: 68,
                decoration: BoxDecoration(
                  color: AppTheme.surface,
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: AppTheme.hairline),
                ),
                child: const Icon(
                  Icons.videocam_off_rounded,
                  size: 32,
                  color: AppTheme.inkMuted,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                _cameraError!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppTheme.inkPrimary, height: 1.4),
              ),
              const SizedBox(height: 18),
              FilledButton.icon(
                onPressed: _reconfigureCamera,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Retry Camera'),
              ),
            ],
          ),
        ),
      );
    }

    final controller = _cameraController;
    if (_isInitializing ||
        _isSwitchingCamera ||
        controller == null ||
        !controller.value.isInitialized) {
      return Container(
        color: AppTheme.canvas,
        child: const Center(
          child: SizedBox(
            width: 30,
            height: 30,
            child: CircularProgressIndicator(
              color: AppTheme.accentPeach,
              strokeWidth: 2.8,
            ),
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final isLandscape =
            MediaQuery.orientationOf(context) == Orientation.landscape;
        final rawAspect = controller.value.aspectRatio;
        final previewRatio = isLandscape ? rawAspect : (1.0 / rawAspect);
        final safeRatio = previewRatio > 0 ? previewRatio : (9.0 / 16.0);
        final width = constraints.maxWidth;
        final height = width / safeRatio;

        return ClipRect(
          child: SizedBox.expand(
            child: FittedBox(
              fit: BoxFit.cover,
              child: SizedBox(
                width: width,
                height: height,
                child: CameraPreview(controller),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildTopToolbar() {
    final controlsLocked = _isRecording || _countdownSeconds != null;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Row(
        children: [
          _GlassIconButton(
            icon: Icons.arrow_back_ios_new_rounded,
            tooltip: 'Back to scripts',
            onPressed: _handleBackPressed,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _GlassPillButton(
                    icon: Icons.cameraswitch_rounded,
                    label: _settings.useFrontCamera ? 'Front' : 'Rear',
                    enabled: !controlsLocked,
                    onPressed: controlsLocked
                        ? null
                        : () async {
                            _updateSettings(
                              _settings.copyWith(
                                useFrontCamera: !_settings.useFrontCamera,
                              ),
                            );
                            await _reconfigureCamera();
                          },
                  ),
                  const SizedBox(width: 6),
                  _GlassPillButton(
                    icon: Icons.hd_rounded,
                    label: _settings.videoQuality.label,
                    enabled: !controlsLocked,
                    onPressed: controlsLocked
                        ? null
                        : () async {
                            final nextQuality =
                                _settings.videoQuality == VideoQuality.fullHd1080
                                    ? VideoQuality.hd720
                                    : VideoQuality.fullHd1080;
                            _updateSettings(
                              _settings.copyWith(videoQuality: nextQuality),
                            );
                            await _reconfigureCamera();
                          },
                  ),
                  const SizedBox(width: 6),
                  _GlassPillButton(
                    icon: Icons.timer_outlined,
                    label: _settings.countdownEnabled ? '3s On' : '3s Off',
                    highlighted: _settings.countdownEnabled,
                    enabled: !controlsLocked,
                    onPressed: controlsLocked
                        ? null
                        : () {
                            _updateSettings(
                              _settings.copyWith(
                                countdownEnabled: !_settings.countdownEnabled,
                              ),
                            );
                          },
                  ),
                  const SizedBox(width: 6),
                  _GlassIconButton(
                    icon: Icons.replay_rounded,
                    tooltip: 'Reset script to start',
                    onPressed: _resetScriptToStart,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          _GlassIconButton(
            icon: Icons.info_outline_rounded,
            tooltip: 'Studio tips & audio notes',
            onPressed: _showStudioHelpSheet,
          ),
          const SizedBox(width: 6),
          _GlassIconButton(
            icon: Icons.tune_rounded,
            tooltip: 'Text & overlay controls',
            highlighted: _showAppearanceControls,
            onPressed: () {
              setState(() {
                _showAppearanceControls = !_showAppearanceControls;
              });
            },
          ),
        ],
      ),
    );
  }

  void _showStudioHelpSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        side: BorderSide(color: AppTheme.hairline),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 16, 22, 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Studio & Audio Tips',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.inkPrimary,
                  letterSpacing: -0.2,
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                '• Voice: Tracks your spoken words in real time and smoothly advances your script.\n'
                '• Speed: Scrolls continuously at your chosen WPM.\n'
                '• Drag: Scroll manually or tap any word to re-anchor.',
                style: TextStyle(color: AppTheme.inkMuted, height: 1.5),
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFF2A1E16),
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: AppTheme.accentPeach.withValues(alpha: 0.35),
                  ),
                ),
                child: const Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.info_outline_rounded,
                      color: AppTheme.accentPeach,
                      size: 18,
                    ),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Note: System screen recording with the microphone turned on may interfere with live speech recognition on iOS and Android. For best voice tracking while recording video, use VoicePrompter\'s built-in Record button or switch to Manual Speed.',
                        style: TextStyle(
                          color: AppTheme.inkPrimary,
                          fontSize: 12.5,
                          height: 1.45,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('Got it'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildContentionBanner() {
    final bannerText = _contentionBanner ??
        'System screen recording is active. Screen recording with the microphone turned on may interfere with speech recognition — use VoicePrompter\'s Record button or switch to Manual Speed.';

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFF2A1E16).withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: AppTheme.accentPeach.withValues(alpha: 0.45),
        ),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.mic_off_rounded,
            color: AppTheme.accentPeach,
            size: 18,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              bannerText,
              style: const TextStyle(
                color: AppTheme.inkPrimary,
                fontSize: 12,
                height: 1.35,
              ),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: () => _setScrollMode(ScrollMode.manualSpeed),
            style: TextButton.styleFrom(
              backgroundColor: AppTheme.accentPeach,
              foregroundColor: AppTheme.accentOnPeach,
              shape: const StadiumBorder(),
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            ),
            child: const Text(
              'Speed',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
            ),
          ),
          IconButton(
            onPressed: () {
              setState(() {
                _contentionBanner = null;
                _bannerDismissedForCurrentCapture = true;
              });
            },
            icon: const Icon(
              Icons.close_rounded,
              size: 18,
              color: AppTheme.inkMuted,
            ),
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }

  Widget _buildAppearanceDrawer() {
    final sliderTheme = SliderTheme.of(context).copyWith(
      trackHeight: 3,
      activeTrackColor: AppTheme.accentPeach,
      inactiveTrackColor: Colors.white.withValues(alpha: 0.14),
      thumbColor: AppTheme.accentPeach,
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
      overlayColor: AppTheme.accentPeach.withValues(alpha: 0.18),
    );

    return SliderTheme(
      data: sliderTheme,
      child: Container(
        margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
        padding: const EdgeInsets.fromLTRB(16, 12, 14, 10),
        decoration: BoxDecoration(
          color: AppTheme.canvas.withValues(alpha: 0.86),
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.format_size_rounded,
                  size: 17,
                  color: AppTheme.inkMuted,
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 92,
                  child: Text(
                    'Size ${_settings.fontSize.round()}',
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.inkPrimary,
                    ),
                  ),
                ),
                Expanded(
                  child: Slider(
                    value: _settings.fontSize,
                    min: PrompterSettings.minFontSize,
                    max: PrompterSettings.maxFontSize,
                    divisions: 17,
                    onChanged: (value) {
                      _updateSettings(_settings.copyWith(fontSize: value));
                    },
                  ),
                ),
              ],
            ),
            Row(
              children: [
                const Icon(
                  Icons.opacity_rounded,
                  size: 17,
                  color: AppTheme.inkMuted,
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 92,
                  child: Text(
                    'Backdrop ${(_settings.overlayOpacity * 100).round()}%',
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.inkPrimary,
                    ),
                  ),
                ),
                Expanded(
                  child: Slider(
                    value: _settings.overlayOpacity,
                    min: PrompterSettings.minOverlayOpacity,
                    max: PrompterSettings.maxOverlayOpacity,
                    divisions: 18,
                    onChanged: (value) {
                      _updateSettings(
                        _settings.copyWith(overlayOpacity: value),
                      );
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Row(
                  children: [
                    Icon(Icons.flip_rounded, size: 17, color: AppTheme.inkMuted),
                    SizedBox(width: 8),
                    Text(
                      'Mirror text',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.inkPrimary,
                      ),
                    ),
                  ],
                ),
                Switch.adaptive(
                  value: _settings.mirrorText,
                  onChanged: (value) {
                    _updateSettings(_settings.copyWith(mirrorText: value));
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBottomStudioDock() {
    final totalWords = _engine.tokens.length;
    final currentWord = _engine.currentIndex.clamp(0, totalWords);
    final progress =
        totalWords > 0 ? (currentWord / totalWords).clamp(0.0, 1.0) : 0.0;

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: AppTheme.canvas.withValues(alpha: 0.76),
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildModeControlsBar(),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
            ),
            child: Row(
              children: [
                for (final mode in ScrollMode.values)
                  Expanded(
                    child: _ModeTabButton(
                      mode: mode,
                      selected: _settings.scrollMode == mode,
                      onTap: () => _setScrollMode(mode),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              SizedBox(
                width: 100,
                child: Row(
                  children: [
                    Container(
                      width: 8.5,
                      height: 8.5,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: _isRecording
                            ? AppTheme.recordCoral
                            : AppTheme.accentMint,
                      ),
                    ),
                    const SizedBox(width: 7),
                    Text(
                      _isRecording ? _formatTimer(_recordingDuration) : 'READY',
                      style: TextStyle(
                        fontSize: _isRecording ? 14 : 12,
                        letterSpacing: _isRecording ? 0 : 0.8,
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
                        color: _isRecording
                            ? AppTheme.inkPrimary
                            : AppTheme.inkMuted,
                      ),
                    ),
                  ],
                ),
              ),
              _RecordShutterButton(
                isRecording: _isRecording,
                isCountdownActive: _countdownSeconds != null,
                onPressed: _onRecordButtonPressed,
              ),
              SizedBox(
                width: 100,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '$currentWord/$totalWords',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        fontFeatures: [FontFeature.tabularFigures()],
                        color: AppTheme.inkMuted,
                      ),
                    ),
                    const SizedBox(height: 5),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: SizedBox(
                        width: 64,
                        child: LinearProgressIndicator(
                          value: progress,
                          minHeight: 3.5,
                          backgroundColor: Colors.white.withValues(alpha: 0.12),
                          color: AppTheme.accentPeach,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildModeControlsBar() {
    switch (_settings.scrollMode) {
      case ScrollMode.voiceFollow:
        return Row(
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: _isVoiceTrackingActive
                    ? (_isListeningLive
                        ? AppTheme.accentMint
                        : AppTheme.accentPeach)
                    : AppTheme.inkMuted.withValues(alpha: 0.45),
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              _isVoiceTrackingActive
                  ? (_isListeningLive
                      ? Icons.graphic_eq_rounded
                      : Icons.mic_rounded)
                  : Icons.mic_off_rounded,
              size: 17,
              color: _isVoiceTrackingActive
                  ? AppTheme.accentMint
                  : AppTheme.inkMuted,
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                !_isVoiceTrackingActive
                    ? 'Voice tracking paused'
                    : (_lastRecognizedSnippet.isEmpty
                        ? 'Listening for your voice...'
                        : _lastRecognizedSnippet),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  color: _isVoiceTrackingActive
                      ? AppTheme.inkPrimary
                      : AppTheme.inkMuted,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Material(
              color: _isVoiceTrackingActive
                  ? Colors.white.withValues(alpha: 0.08)
                  : AppTheme.accentPeach.withValues(alpha: 0.18),
              shape: StadiumBorder(
                side: BorderSide(
                  color: _isVoiceTrackingActive
                      ? Colors.white.withValues(alpha: 0.10)
                      : AppTheme.accentPeach.withValues(alpha: 0.35),
                ),
              ),
              child: InkWell(
                customBorder: const StadiumBorder(),
                onTap: () {
                  if (_isVoiceTrackingActive) {
                    _pauseVoiceTracking();
                  } else {
                    _startVoiceTracking();
                  }
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 5,
                  ),
                  child: Text(
                    _isVoiceTrackingActive ? 'Pause' : 'Listen',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: _isVoiceTrackingActive
                          ? AppTheme.inkPrimary
                          : AppTheme.accentPeach,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );

      case ScrollMode.manualSpeed:
        final speedSliderTheme = SliderTheme.of(context).copyWith(
          trackHeight: 3,
          activeTrackColor: AppTheme.accentPeach,
          inactiveTrackColor: Colors.white.withValues(alpha: 0.14),
          thumbColor: AppTheme.accentPeach,
          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6.5),
          overlayShape: const RoundSliderOverlayShape(overlayRadius: 13),
          overlayColor: AppTheme.accentPeach.withValues(alpha: 0.18),
        );

        return Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: AppTheme.accentPeach.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: AppTheme.accentPeach.withValues(alpha: 0.30),
                ),
              ),
              child: Text(
                '${_settings.manualWpm.round()} WPM',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  fontFeatures: [FontFeature.tabularFigures()],
                  color: AppTheme.accentPeach,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: SliderTheme(
                data: speedSliderTheme,
                child: Slider(
                  value: _settings.manualWpm,
                  min: PrompterSettings.minManualWpm,
                  max: PrompterSettings.maxManualWpm,
                  divisions: 20,
                  onChanged: (value) {
                    _updateSettings(_settings.copyWith(manualWpm: value));
                  },
                ),
              ),
            ),
            const SizedBox(width: 6),
            Material(
              color: AppTheme.accentPeach,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () {
                  if (_isManualScrolling) {
                    _stopManualAutoScroll();
                  } else {
                    _startManualAutoScroll();
                  }
                },
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Icon(
                    _isManualScrolling
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    color: AppTheme.accentOnPeach,
                    size: 18,
                  ),
                ),
              ),
            ),
          ],
        );

      case ScrollMode.manualDrag:
        return const Row(
          children: [
            Icon(
              Icons.pan_tool_alt_rounded,
              size: 17,
              color: AppTheme.accentLavender,
            ),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Drag freely or tap any word to anchor.',
                style: TextStyle(fontSize: 12.5, color: AppTheme.inkMuted),
              ),
            ),
          ],
        );
    }
  }

  Widget _buildCountdownOverlay() {
    return GestureDetector(
      onTap: _cancelCountdown,
      child: Container(
        color: AppTheme.canvas.withValues(alpha: 0.52),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 136,
                height: 136,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: AppTheme.surface.withValues(alpha: 0.88),
                  border: Border.all(
                    color: AppTheme.accentPeach.withValues(alpha: 0.50),
                    width: 2,
                  ),
                ),
                alignment: Alignment.center,
                child: Text(
                  '$_countdownSeconds',
                  style: const TextStyle(
                    fontSize: 72,
                    fontWeight: FontWeight.w800,
                    fontFeatures: [FontFeature.tabularFigures()],
                    color: AppTheme.inkPrimary,
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: AppTheme.surface.withValues(alpha: 0.90),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: AppTheme.hairline),
                ),
                child: const Text(
                  'Tap anywhere to cancel',
                  style: TextStyle(color: AppTheme.inkMuted, fontSize: 13),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPermissionsRequiredView() {
    final permanentlyDenied = _permissions?.permanentlyDenied ?? false;
    return Scaffold(
      backgroundColor: AppTheme.canvas,
      appBar: AppBar(
        backgroundColor: AppTheme.canvas,
        title: const Text('Permissions Required'),
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 84,
                  height: 84,
                  decoration: BoxDecoration(
                    color: AppTheme.accentPeach.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(28),
                    border: Border.all(
                      color: AppTheme.accentPeach.withValues(alpha: 0.30),
                    ),
                  ),
                  child: const Icon(
                    Icons.videocam_rounded,
                    size: 38,
                    color: AppTheme.accentPeach,
                  ),
                ),
                const SizedBox(height: 20),
                const Text(
                  'Camera & Microphone Access Needed',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.inkPrimary,
                    letterSpacing: -0.3,
                  ),
                ),
                const SizedBox(height: 10),
                const Text(
                  'VoicePrompter needs camera, microphone, speech recognition, and gallery permissions to record teleprompter videos and follow your voice.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppTheme.inkMuted, height: 1.5),
                ),
                const SizedBox(height: 24),
                FilledButton.icon(
                  onPressed: permanentlyDenied
                      ? PermissionService.openSettings
                      : _initializeStudio,
                  icon: Icon(
                    permanentlyDenied
                        ? Icons.settings_rounded
                        : Icons.check_rounded,
                    size: 18,
                  ),
                  label: Text(
                    permanentlyDenied
                        ? 'Open App Settings'
                        : 'Grant Permissions',
                  ),
                ),
                const SizedBox(height: 12),
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  style: TextButton.styleFrom(
                    foregroundColor: AppTheme.inkMuted,
                  ),
                  child: const Text('Back to Scripts'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _GlassIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool highlighted;

  const _GlassIconButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.highlighted = false,
  });

  @override
  Widget build(BuildContext context) {
    final Color foregroundColor;
    if (highlighted) {
      foregroundColor = AppTheme.accentOnPeach;
    } else if (onPressed == null) {
      foregroundColor = AppTheme.inkMuted.withValues(alpha: 0.45);
    } else {
      foregroundColor = AppTheme.inkPrimary;
    }

    return Tooltip(
      message: tooltip,
      child: Material(
        color: highlighted
            ? AppTheme.accentPeach
            : AppTheme.canvas.withValues(alpha: 0.72),
        shape: CircleBorder(
          side: BorderSide(
            color: highlighted
                ? AppTheme.accentPeach
                : Colors.white.withValues(alpha: 0.12),
          ),
        ),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onPressed,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Icon(
              icon,
              size: 19,
              color: foregroundColor,
            ),
          ),
        ),
      ),
    );
  }
}

class _GlassPillButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool highlighted;
  final bool enabled;

  const _GlassPillButton({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.highlighted = false,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    final Color foregroundColor;
    if (highlighted) {
      foregroundColor = AppTheme.accentOnPeach;
    } else if (enabled) {
      foregroundColor = AppTheme.inkPrimary;
    } else {
      foregroundColor = AppTheme.inkMuted.withValues(alpha: 0.45);
    }

    return Material(
      color: highlighted
          ? AppTheme.accentPeach
          : AppTheme.canvas.withValues(alpha: 0.72),
      shape: StadiumBorder(
        side: BorderSide(
          color: highlighted
              ? AppTheme.accentPeach
              : Colors.white.withValues(alpha: 0.12),
        ),
      ),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: enabled ? onPressed : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 15,
                color: foregroundColor,
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: foregroundColor,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ModeTabButton extends StatelessWidget {
  final ScrollMode mode;
  final bool selected;
  final VoidCallback onTap;

  const _ModeTabButton({
    required this.mode,
    required this.selected,
    required this.onTap,
  });

  IconData get _icon {
    switch (mode) {
      case ScrollMode.voiceFollow:
        return Icons.mic_rounded;
      case ScrollMode.manualSpeed:
        return Icons.speed_rounded;
      case ScrollMode.manualDrag:
        return Icons.pan_tool_alt_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final foregroundColor =
        selected ? AppTheme.accentOnPeach : AppTheme.inkMuted;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOutCubic,
      decoration: BoxDecoration(
        color: selected ? AppTheme.accentPeach : Colors.transparent,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  _icon,
                  size: 16,
                  color: foregroundColor,
                ),
                const SizedBox(width: 6),
                Text(
                  mode.label,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                    color: foregroundColor,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RecordShutterButton extends StatelessWidget {
  final bool isRecording;
  final bool isCountdownActive;
  final VoidCallback onPressed;

  const _RecordShutterButton({
    required this.isRecording,
    required this.isCountdownActive,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onPressed,
      child: Container(
        width: 68,
        height: 68,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(
            color:
                isCountdownActive ? AppTheme.accentPeach : AppTheme.inkPrimary,
            width: 3,
          ),
          color: AppTheme.canvas.withValues(alpha: 0.40),
        ),
        child: Center(
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            width: isRecording ? 24 : 52,
            height: isRecording ? 24 : 52,
            decoration: BoxDecoration(
              color: isCountdownActive
                  ? AppTheme.accentPeach
                  : AppTheme.recordCoral,
              borderRadius: BorderRadius.circular(isRecording ? 7 : 26),
            ),
          ),
        ),
      ),
    );
  }
}
