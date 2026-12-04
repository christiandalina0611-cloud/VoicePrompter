import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';

import '../services/voice_scroll_engine.dart';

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

class TeleprompterOverlayState extends State<TeleprompterOverlay> {
  final GlobalKey _viewportKey = GlobalKey();
  late List<GlobalKey> _wordKeys;
  bool _isUserScrolling = false;

  @override
  void initState() {
    super.initState();
    _rebuildKeys();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.autoCenterActiveWord) {
        centerOnWord(widget.activeWordIndex, animate: false);
      }
    });
  }

  @override
  void didUpdateWidget(covariant TeleprompterOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.tokens, widget.tokens) ||
        oldWidget.tokens.length != widget.tokens.length) {
      _rebuildKeys();
    }

    final shouldCenter = widget.autoCenterActiveWord &&
        !_isUserScrolling &&
        (oldWidget.activeWordIndex != widget.activeWordIndex ||
            oldWidget.fontSize != widget.fontSize ||
            !oldWidget.autoCenterActiveWord);

    if (shouldCenter) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.autoCenterActiveWord && !_isUserScrolling) {
          centerOnWord(widget.activeWordIndex, animate: true);
        }
      });
    }
  }

  void _rebuildKeys() {
    _wordKeys = List<GlobalKey>.generate(
      widget.tokens.length,
      (_) => GlobalKey(),
    );
  }

  double get _guideTop => widget.height * 0.27;
  double get _guideHeight => math.max(40.0, widget.fontSize * 1.48);

  Future<void> centerOnWord(int index, {bool animate = true}) async {
    if (!mounted ||
        widget.tokens.isEmpty ||
        !widget.scrollController.hasClients) {
      return;
    }
    final clampedIndex = index.clamp(0, widget.tokens.length - 1);

    final viewportContext = _viewportKey.currentContext;
    final wordContext = _wordKeys[clampedIndex].currentContext;
    if (viewportContext == null || wordContext == null) {
      return;
    }

    final viewportBox = viewportContext.findRenderObject() as RenderBox?;
    final wordBox = wordContext.findRenderObject() as RenderBox?;
    if (viewportBox == null ||
        wordBox == null ||
        !viewportBox.attached ||
        !wordBox.attached) {
      return;
    }

    final wordTopLeft = viewportBox.globalToLocal(
      wordBox.localToGlobal(Offset.zero),
    );
    final wordCenterY = wordTopLeft.dy + (wordBox.size.height / 2);
    final guideCenterY = _guideTop + (_guideHeight / 2);
    final delta = wordCenterY - guideCenterY;

    if (delta.abs() < 3.0) {
      return;
    }

    final position = widget.scrollController.position;
    final targetOffset =
        (widget.scrollController.offset + delta).clamp(0.0, position.maxScrollExtent);

    if (!animate) {
      widget.scrollController.jumpTo(targetOffset);
    } else {
      await widget.scrollController.animateTo(
        targetOffset,
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
      );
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
    final bottomPadding = math.max(48.0, widget.height - _guideTop - _guideHeight);

    return RepaintBoundary(
      child: Container(
        key: _viewportKey,
        height: widget.height,
        margin: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: widget.overlayOpacity),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: Colors.white.withValues(alpha: 0.14),
            width: 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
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
                    color: const Color(0xFF38BDF8).withValues(alpha: 0.10),
                    border: Border.symmetric(
                      horizontal: BorderSide(
                        color: const Color(0xFF38BDF8).withValues(alpha: 0.30),
                        width: 1,
                      ),
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Container(
                        width: 4,
                        height: _guideHeight * 0.65,
                        decoration: const BoxDecoration(
                          color: Color(0xFF38BDF8),
                          borderRadius: BorderRadius.horizontal(
                            right: Radius.circular(4),
                          ),
                        ),
                      ),
                      Container(
                        width: 4,
                        height: _guideHeight * 0.65,
                        decoration: const BoxDecoration(
                          color: Color(0xFF38BDF8),
                          borderRadius: BorderRadius.horizontal(
                            left: Radius.circular(4),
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
                    widget.onUserDragStart?.call();
                  }
                } else {
                  if (_isUserScrolling) {
                    _isUserScrolling = false;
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
                    ? Center(
                        child: Text(
                          'This script is empty.',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.7),
                            fontSize: 18,
                          ),
                        ),
                      )
                    : SingleChildScrollView(
                        controller: widget.scrollController,
                        physics: const BouncingScrollPhysics(),
                        padding: EdgeInsets.fromLTRB(
                          18,
                          topPadding,
                          18,
                          bottomPadding,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (var p = 0; p < paragraphs.length; p++) ...[
                              Wrap(
                                spacing: widget.fontSize * 0.28,
                                runSpacing: widget.fontSize * 0.24,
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
          ],
        ),
      ),
    );
  }

  Widget _buildWordChip(ScriptToken token) {
    final isSpoken = token.index < widget.activeWordIndex;
    final isActive = token.index == widget.activeWordIndex;

    final Color textColor;
    final FontWeight fontWeight;
    final BoxDecoration? decoration;

    if (isActive) {
      textColor = Colors.white;
      fontWeight = FontWeight.w700;
      decoration = BoxDecoration(
        color: const Color(0xFF38BDF8).withValues(alpha: 0.30),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: const Color(0xFF38BDF8).withValues(alpha: 0.85),
          width: 1.2,
        ),
      );
    } else if (isSpoken) {
      textColor = Colors.white.withValues(alpha: 0.36);
      fontWeight = FontWeight.w500;
      decoration = null;
    } else {
      textColor = Colors.white.withValues(alpha: 0.96);
      fontWeight = FontWeight.w500;
      decoration = null;
    }

    return GestureDetector(
      key: _wordKeys[token.index],
      behavior: HitTestBehavior.opaque,
      onTap: () => widget.onWordTap(token.index),
      child: Container(
        padding: isActive
            ? const EdgeInsets.symmetric(horizontal: 5, vertical: 1)
            : const EdgeInsets.symmetric(horizontal: 1, vertical: 1),
        decoration: decoration,
        child: Text(
          token.displayText,
          style: TextStyle(
            fontSize: widget.fontSize,
            height: 1.32,
            color: textColor,
            fontWeight: fontWeight,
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
