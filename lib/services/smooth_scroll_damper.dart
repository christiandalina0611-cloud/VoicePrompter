import 'dart:math' as math;

class WordLineLayout {
  final int tokenIndex;
  final double top;
  final double height;

  const WordLineLayout({
    required this.tokenIndex,
    required this.top,
    required this.height,
  });
}

class SmoothDampStep {
  final double value;
  final double velocity;
  final bool settled;

  const SmoothDampStep({
    required this.value,
    required this.velocity,
    required this.settled,
  });
}

class SmoothScrollDamper {
  const SmoothScrollDamper._();

  static List<double> computeWordTargetOffsets({
    required List<WordLineLayout> layouts,
    required double guideCenterY,
    required double currentScrollOffset,
    required double maxScrollExtent,
    double lineTolerance = 6.0,
  }) {
    if (layouts.isEmpty) {
      return const <double>[];
    }

    final safeMaxExtent = math.max(0.0, maxScrollExtent);
    final lines = <_VisualLine>[];

    var currentLineItems = <WordLineLayout>[layouts.first];
    var anchorTop = layouts.first.top;
    var minTop = layouts.first.top;
    var maxBottom = layouts.first.top + layouts.first.height;

    for (var i = 1; i < layouts.length; i++) {
      final item = layouts[i];
      if ((item.top - anchorTop).abs() <= lineTolerance) {
        currentLineItems.add(item);
        minTop = math.min(minTop, item.top);
        maxBottom = math.max(maxBottom, item.top + item.height);
      } else {
        lines.add(
          _VisualLine(
            items: currentLineItems,
            centerY: (minTop + maxBottom) / 2.0,
          ),
        );
        currentLineItems = <WordLineLayout>[item];
        anchorTop = item.top;
        minTop = item.top;
        maxBottom = item.top + item.height;
      }
    }
    lines.add(
      _VisualLine(
        items: currentLineItems,
        centerY: (minTop + maxBottom) / 2.0,
      ),
    );

    final lineOffsets = List<double>.filled(lines.length, 0.0);
    for (var l = 0; l < lines.length; l++) {
      var offset = (currentScrollOffset + lines[l].centerY - guideCenterY)
          .clamp(0.0, safeMaxExtent);
      if (l > 0 && offset < lineOffsets[l - 1]) {
        offset = lineOffsets[l - 1];
      }
      lineOffsets[l] = offset;
    }

    final result = List<double>.filled(layouts.length, 0.0);
    var writeIdx = 0;
    var previousOffset = 0.0;

    for (var l = 0; l < lines.length; l++) {
      final items = lines[l].items;
      final baseOffset = lineOffsets[l];
      final hasNextLine = l + 1 < lines.length;
      final nextOffset = hasNextLine ? lineOffsets[l + 1] : baseOffset;

      for (var k = 0; k < items.length; k++) {
        final frac = (!hasNextLine || items.length <= 1) ? 0.0 : k / items.length;
        var offset =
            (baseOffset + frac * (nextOffset - baseOffset)).clamp(0.0, safeMaxExtent);
        if (offset < previousOffset) {
          offset = previousOffset;
        }
        result[writeIdx++] = offset;
        previousOffset = offset;
      }
    }

    return result;
  }

  static SmoothDampStep step({
    required double current,
    required double target,
    required double velocity,
    required double dtSeconds,
    double smoothTime = 0.42,
    double maxSpeed = 190.0,
  }) {
    final clampedDt = dtSeconds.clamp(0.001, 0.05);
    if ((target - current).abs() < 0.3 && velocity.abs() < 1.5) {
      return SmoothDampStep(value: target, velocity: 0.0, settled: true);
    }

    final safeSmoothTime = math.max(0.0001, smoothTime);
    final omega = 2.0 / safeSmoothTime;
    final x = omega * clampedDt;
    final expFactor = 1.0 / (1.0 + x + 0.48 * x * x + 0.235 * x * x * x);

    var change = current - target;
    final originalTo = target;

    final maxChange = maxSpeed * safeSmoothTime;
    change = change.clamp(-maxChange, maxChange);
    final adjustedTarget = current - change;

    final temp = (velocity + omega * change) * clampedDt;
    final nextVelocity = (velocity - omega * temp) * expFactor;
    var nextValue = adjustedTarget + (change + temp) * expFactor;

    if ((originalTo - current > 0.0) == (nextValue > originalTo)) {
      nextValue = originalTo;
      return SmoothDampStep(value: nextValue, velocity: 0.0, settled: true);
    }

    return SmoothDampStep(
      value: nextValue,
      velocity: nextVelocity,
      settled: false,
    );
  }
}

class _VisualLine {
  final List<WordLineLayout> items;
  final double centerY;

  const _VisualLine({
    required this.items,
    required this.centerY,
  });
}
