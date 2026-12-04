import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../services/smooth_scroll_damper.dart';
import '../services/voice_scroll_engine.dart';
import '../theme/app_theme.dart';

class TeleprompterOverlay extends StatefulWidget {
  final List<ScriptToken> tokens;
  final int activeWordIndex;
  final double fontSize;
  final double overlayOpacity;
  final bool mirrorText;
  final ScrollController scrollController;
  final ValueChanged<int> onWordTap;
  final bool autoCenterActiveWord;
  final VoidCallback? onUserDragStart;
  final VoidCallback? onUserDragEnd;
  final double height;

  const TeleprompterOverlay({
    super.key,
    required this.tokens,
    required this.activeWordIndex,
    required this.fontSize,
    required this.overlayOpacity,
    required this.mirrorText,
    required this.scrollController,
    required this.onWordTap,
    this.autoCenterActiveWord = true,
    this.onUserDragStart,
    this.onUserDragEnd,
    this.height = 280,
  });

  @override
  State<TeleprompterOverlay> createState() => TeleprompterOverlayState();
}

class TeleprompterOverlayState extends State<TeleprompterOverlay>
    with SingleTickerProviderStateMixin {
  final GlobalKey _viewportKey = GlobalKey();
  late List<GlobalKey> _wordKeys;
  late final Ticker _chaseTicker;

  List<double> _wordTargetOffsets = const <double>[];
  double? _lastLayoutWidth;
  bool _metricsScheduled = false;

  bool _isUserScrolling = false;
  DateTime? _userDragCooldownUntil;

  double _targetOffset = 0.0;
  double _currentVelocity = 0.0;
  Duration _lastTickElapsed = Duration.zero;
  bool _fastCatchUp = false;

  @override
  void initState() {
    super.initState();
    _rebuildKeys();
    _chaseTicker = createTicker(_onChaseTick);
    _scheduleMetricsRecompute(
      centerIndex: widget.autoCenterActiveWord ? widget.activeWordIndex : null,
      animate: false,
    );
  }

  @override
  void dispose() {
    _chaseTicker.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant TeleprompterOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);

    final tokensChanged = !identical(oldWidget.tokens, widget.tokens) ||
        oldWidget.tokens.length != widget.tokens.length;
    final layoutChanged = tokensChanged ||
        oldWidget.fontSize != widget.fontSize ||
        oldWidget.height != widget.height;

    if (tokensChanged) {
      _rebuildKeys();
      _wordTargetOffsets = const <double>[];
      _targetOffset = 0.0;
      _currentVelocity = 0.0;
    }

    if (layoutChanged) {
      _wordTargetOffsets = const <double>[];
      _scheduleMetricsRecompute(
        centerIndex:
            widget.autoCenterActiveWord && !_isUserScrolling
                ? widget.activeWordIndex
                : null,
        animate: false,
      );
      return;
    }

    final indexChanged = oldWidget.activeWordIndex != widget.activeWordIndex;
    final switchedToAuto =
        !oldWidget.autoCenterActiveWord && widget.autoCenterActiveWord;

    if (widget.autoCenterActiveWord &&
        !_isUserScrolling &&
        (indexChanged || switchedToAuto)) {
      if (_isWithinDragCooldown() && !switchedToAuto) {
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !widget.autoCenterActiveWord || _isUserScrolling) {
          return;
        }
        scrollToWord(
          widget.activeWordIndex,
          animate: true,
          allowBackward: switchedToAuto,
        );
      });
    } else if (!widget.autoCenterActiveWord && _chaseTicker.isActive) {
      _stopChaseTicker();
    }
  }

  bool _isWithinDragCooldown() {
    final until = _userDragCooldownUntil;
    if (until == null) {
      return false;
    }
    if (DateTime.now().isBefore(until)) {
      return true;
    }
    _userDragCooldownUntil = null;
    return false;
  }

  void _rebuildKeys() {
    _wordKeys = List<GlobalKey>.generate(
      widget.tokens.length,
      (_) => GlobalKey(),
    );
  }

  double get _guideTop => widget.height * 0.27;
  double get _guideHeight => math.max(40.0, widget.fontSize * 1.48);

  void _scheduleMetricsRecompute({int? centerIndex, bool animate = false}) {
    if (_metricsScheduled) {
      return;
    }
    _metricsScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _metricsScheduled = false;
      if (!mounted) {
        return;
      }
      _recomputeLineMetrics();
      if (centerIndex != null && !_isUserScrolling) {
        scrollToWord(centerIndex, animate: animate, allowBackward: true);
      }
    });
  }

  void _recomputeLineMetrics() {
    if (!mounted ||
        widget.tokens.isEmpty ||
        !widget.scrollController.hasClients) {
      return;
    }

    final viewportContext = _viewportKey.currentContext;
    if (viewportContext == null) {
      return;
    }
    final viewportBox = viewportContext.findRenderObject() as RenderBox?;
    if (viewportBox == null || !viewportBox.attached) {
      return;
    }

    final currentScrollOffset = widget.scrollController.offset;
    final maxScrollExtent = widget.scrollController.position.maxScrollExtent;
    final guideCenterY = _guideTop + (_guideHeight / 2.0);
    final layouts = <WordLineLayout>[];

    for (var i = 0; i < _wordKeys.length; i++) {
      final ctx = _wordKeys[i].currentContext;
      final box = ctx?.findRenderObject() as RenderBox?;
      if (box == null || !box.attached) {
        // Not all keys laid out yet; fall back to per-word measurement until next pass.
        return;
      }
      final topLeft = viewportBox.globalToLocal(box.localToGlobal(Offset.zero));
      layouts.add(
        WordLineLayout(
          tokenIndex: i,
          top: topLeft.dy,
          height: box.size.height,
        ),
      );
    }

    _wordTargetOffsets = SmoothScrollDamper.computeWordTargetOffsets(
      layouts: layouts,
      guideCenterY: guideCenterY,
      currentScrollOffset: currentScrollOffset,
      maxScrollExtent: maxScrollExtent,
      lineTolerance: math.max(6.0, widget.fontSize * 0.35),
    );
  }

  double? _measureDirectTargetOffset(int clampedIndex) {
    if (!mounted ||
        widget.tokens.isEmpty ||
        !widget.scrollController.hasClients) {
      return null;
    }

    final viewportContext = _viewportKey.currentContext;
    final wordContext = _wordKeys[clampedIndex].currentContext;
    if (viewportContext == null || wordContext == null) {
      return null;
    }

    final viewportBox = viewportContext.findRenderObject() as RenderBox?;
    final wordBox = wordContext.findRenderObject() as RenderBox?;
    if (viewportBox == null ||
        wordBox == null ||
        !viewportBox.attached ||
        !wordBox.attached) {
      return null;
    }

    final wordTopLeft = viewportBox.globalToLocal(
      wordBox.localToGlobal(Offset.zero),
    );
    final wordCenterY = wordTopLeft.dy + (wordBox.size.height / 2.0);
    final guideCenterY = _guideTop + (_guideHeight / 2.0);
    final delta = wordCenterY - guideCenterY;
    final maxExtent = widget.scrollController.position.maxScrollExtent;

    return (widget.scrollController.offset + delta).clamp(0.0, maxExtent);
  }

  Future<void> centerOnWord(int index, {bool animate = true}) async {
    scrollToWord(index, animate: animate, allowBackward: true);
  }

  void scrollToWord(
    int index, {
    bool animate = true,
    bool allowBackward = false,
  }) {
    if (!mounted ||
        widget.tokens.isEmpty ||
        !widget.scrollController.hasClients) {
      return;
    }

    final clampedIndex = index.clamp(0, widget.tokens.length - 1);
    final maxExtent = widget.scrollController.position.maxScrollExtent;

    double? desired;
    if (_wordTargetOffsets.length == widget.tokens.length) {
      desired = _wordTargetOffsets[clampedIndex].clamp(0.0, maxExtent);
    } else {
      desired = _measureDirectTargetOffset(clampedIndex);
    }
    if (desired == null) {
      return;
    }

    if (!allowBackward && _chaseTicker.isActive) {
      desired = math.max(_targetOffset, desired);
    } else if (!allowBackward && desired < widget.scrollController.offset - 2.0) {
      // Never snap backward during normal forward voice tracking.
      desired = widget.scrollController.offset;
    }

    if (!animate) {
      _stopChaseTicker();
      _targetOffset = desired;
      _currentVelocity = 0.0;
      widget.scrollController.jumpTo(desired);
      return;
    }

    _userDragCooldownUntil = null;
    _targetOffset = desired;
    _fastCatchUp = allowBackward ||
        (desired - widget.scrollController.offset).abs() > 180.0;
    if (!_chaseTicker.isActive) {
      _lastTickElapsed = Duration.zero;
      _chaseTicker.start();
    }
  }

  void _stopChaseTicker() {
    if (_chaseTicker.isActive) {
      _chaseTicker.stop();
    }
    _currentVelocity = 0.0;
    _lastTickElapsed = Duration.zero;
  }

  void _onChaseTick(Duration elapsed) {
    if (!mounted || _isUserScrolling || !widget.scrollController.hasClients) {
      _stopChaseTicker();
      return;
    }

    if (_lastTickElapsed == Duration.zero) {
      _lastTickElapsed = elapsed;
      return;
    }

    final dtSeconds = (elapsed - _lastTickElapsed).inMicroseconds / 1000000.0;
    _lastTickElapsed = elapsed;

    final maxExtent = widget.scrollController.position.maxScrollExtent;
    final clampedTarget = _targetOffset.clamp(0.0, maxExtent);
    final currentOffset = widget.scrollController.offset;

    final result = SmoothScrollDamper.step(
      current: currentOffset,
      target: clampedTarget,
      velocity: _currentVelocity,
      dtSeconds: dtSeconds,
      smoothTime: _fastCatchUp ? 0.28 : 0.42,
      maxSpeed: _fastCatchUp ? 520.0 : 190.0,
    );

    _currentVelocity = result.velocity;
    widget.scrollController.jumpTo(result.value.clamp(0.0, maxExtent));

    if (result.settled) {
      _stopChaseTicker();
    }
  }

  List<List<ScriptToken>> _groupByParagraph() {
    if (widget.tokens.isEmpty) {
      return const <List<ScriptToken>>[];
    }
    final paragraphs = <List<ScriptToken>>[];
    var currentParagraphIndex = widget.tokens.first.paragraphIndex;
    var currentList = <ScriptToken>[];

    for (final token in widget.tokens) {
      if (token.paragraphIndex != currentParagraphIndex) {
        paragraphs.add(currentList);
        currentList = <ScriptToken>[];
        currentParagraphIndex = token.paragraphIndex;
      }
      currentList.add(token);
    }
    if (currentList.isNotEmpty) {
      paragraphs.add(currentList);
    }
    return paragraphs;
  }

  @override
  Widget build(BuildContext context) {
    final paragraphs = _groupByParagraph();
    final topPadding = math.max(12.0, _guideTop - 2.0);
    final bottomPadding =
        math.max(48.0, widget.height - _guideTop - _guideHeight);

    return RepaintBoundary(
      child: Container(
        key: _viewportKey,
        height: widget.height,
        margin: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: AppTheme.canvas.withValues(alpha: widget.overlayOpacity),
          borderRadius: BorderRadius.circular(24),
          border: Border.all(
            color: Colors.white.withValues(alpha: 0.12),
            width: 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: LayoutBuilder(
          builder: (context, constraints) {
            if (_lastLayoutWidth != constraints.maxWidth) {
              _lastLayoutWidth = constraints.maxWidth;
              _wordTargetOffsets = const <double>[];
              _scheduleMetricsRecompute();
            }

            return Stack(
              children: [
                // Subtle active-line eye-line reading guide near the top/front camera.
                Positioned(
                  top: _guideTop,
                  left: 0,
                  right: 0,
                  height: _guideHeight,
                  child: IgnorePointer(
                    child: Container(
                      decoration: BoxDecoration(
                        color: AppTheme.accentPeach.withValues(alpha: 0.09),
                        border: Border.symmetric(
                          horizontal: BorderSide(
                            color: AppTheme.accentPeach.withValues(alpha: 0.28),
                            width: 1,
                          ),
                        ),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Container(
                            width: 3.5,
                            height: _guideHeight * 0.56,
                            decoration: const BoxDecoration(
                              color: AppTheme.accentPeach,
                              borderRadius: BorderRadius.horizontal(
                                right: Radius.circular(3.5),
                              ),
                            ),
                          ),
                          Container(
                            width: 3.5,
                            height: _guideHeight * 0.56,
                            decoration: const BoxDecoration(
                              color: AppTheme.accentPeach,
                              borderRadius: BorderRadius.horizontal(
                                left: Radius.circular(3.5),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                NotificationListener<UserScrollNotification>(
                  onNotification: (notification) {
                    if (notification.direction != ScrollDirection.idle) {
                      if (!_isUserScrolling) {
                        _isUserScrolling = true;
                        _stopChaseTicker();
                        widget.onUserDragStart?.call();
                      }
                    } else {
                      if (_isUserScrolling) {
                        _isUserScrolling = false;
                        if (widget.scrollController.hasClients) {
                          _targetOffset = widget.scrollController.offset;
                        }
                        _userDragCooldownUntil = DateTime.now()
                            .add(const Duration(milliseconds: 1000));
                        widget.onUserDragEnd?.call();
                      }
                    }
                    return false;
                  },
                  child: Transform(
                    alignment: Alignment.center,
                    transform: widget.mirrorText
                        ? Matrix4.diagonal3Values(-1.0, 1.0, 1.0)
                        : Matrix4.identity(),
                    child: widget.tokens.isEmpty
                        ? const Center(
                            child: Text(
                              'This script is empty.',
                              style: TextStyle(
                                color: AppTheme.inkMuted,
                                fontSize: 18,
                              ),
                            ),
                          )
                        : SingleChildScrollView(
                            controller: widget.scrollController,
                            physics: const ClampingScrollPhysics(),
                            padding: EdgeInsets.fromLTRB(
                              16,
                              topPadding,
                              16,
                              bottomPadding,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (var p = 0; p < paragraphs.length; p++) ...[
                                  Wrap(
                                    spacing: widget.fontSize * 0.14,
                                    runSpacing: widget.fontSize * 0.22,
                                    children: [
                                      for (final token in paragraphs[p])
                                        _buildWordChip(token),
                                    ],
                                  ),
                                  if (p < paragraphs.length - 1)
                                    SizedBox(height: widget.fontSize * 0.75),
                                ],
                              ],
                            ),
                          ),
                  ),
                ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: 18,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            AppTheme.canvas.withValues(
                              alpha:
                                  (widget.overlayOpacity * 0.85).clamp(0.0, 0.75),
                            ),
                            Colors.transparent,
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  bottom: 0,
                  left: 0,
                  right: 0,
                  height: 18,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.bottomCenter,
                          end: Alignment.topCenter,
                          colors: [
                            AppTheme.canvas.withValues(
                              alpha:
                                  (widget.overlayOpacity * 0.85).clamp(0.0, 0.75),
                            ),
                            Colors.transparent,
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildWordChip(ScriptToken token) {
    final isSpoken = token.index < widget.activeWordIndex;
    final isActive = token.index == widget.activeWordIndex;

    final Color textColor;
    final Color backgroundColor;

    if (isActive) {
      textColor = const Color(0xFFFFFDF9);
      backgroundColor = AppTheme.accentPeach.withValues(alpha: 0.30);
    } else if (isSpoken) {
      textColor = AppTheme.inkPrimary.withValues(alpha: 0.36);
      backgroundColor = Colors.transparent;
    } else {
      textColor = const Color(0xFFFFFDF9).withValues(alpha: 0.96);
      backgroundColor = Colors.transparent;
    }

    return GestureDetector(
      key: _wordKeys[token.index],
      behavior: HitTestBehavior.opaque,
      onTap: () => widget.onWordTap(token.index),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOut,
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        decoration: BoxDecoration(
          color: backgroundColor,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          token.displayText,
          style: TextStyle(
            fontSize: widget.fontSize,
            height: 1.32,
            color: textColor,
            fontWeight: FontWeight.w600,
            shadows: const [
              Shadow(
                color: Colors.black87,
                blurRadius: 4,
                offset: Offset(0, 1),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
