import 'package:flutter_test/flutter_test.dart';
import 'package:voice_prompter/services/smooth_scroll_damper.dart';

void main() {
  group('SmoothScrollDamper.step', () {
    test('converges monotonically toward target with zero overshoot', () {
      var current = 0.0;
      var velocity = 0.0;
      const target = 120.0;

      for (var frame = 0; frame < 180; frame++) {
        final next = SmoothScrollDamper.step(
          current: current,
          target: target,
          velocity: velocity,
          dtSeconds: 1 / 60,
          smoothTime: 0.42,
          maxSpeed: 190.0,
        );
        expect(next.value, greaterThanOrEqualTo(current));
        expect(next.value, lessThanOrEqualTo(target));
        current = next.value;
        velocity = next.velocity;
        if (next.settled) {
          break;
        }
      }

      expect(current, closeTo(target, 0.5));
    });

    test('caps speed smoothly during large jumps without sudden snapping', () {
      const dt = 1 / 60;
      final firstStep = SmoothScrollDamper.step(
        current: 0.0,
        target: 600.0,
        velocity: 0.0,
        dtSeconds: dt,
        smoothTime: 0.42,
        maxSpeed: 190.0,
      );

      expect(firstStep.settled, isFalse);
      expect(firstStep.value, greaterThan(0.0));
      expect(firstStep.value, lessThan(20.0));
    });
  });

  group('SmoothScrollDamper.computeWordTargetOffsets', () {
    test('interpolates smoothly across words on a line and stays monotonic', () {
      final layouts = <WordLineLayout>[
        // Line 1 (top = 100)
        const WordLineLayout(tokenIndex: 0, top: 100, height: 34),
        const WordLineLayout(tokenIndex: 1, top: 101, height: 34),
        const WordLineLayout(tokenIndex: 2, top: 100, height: 34),
        const WordLineLayout(tokenIndex: 3, top: 102, height: 34),
        // Line 2 (top = 150)
        const WordLineLayout(tokenIndex: 4, top: 150, height: 34),
        const WordLineLayout(tokenIndex: 5, top: 150, height: 34),
        // Line 3 (top = 200)
        const WordLineLayout(tokenIndex: 6, top: 200, height: 34),
      ];

      final offsets = SmoothScrollDamper.computeWordTargetOffsets(
        layouts: layouts,
        guideCenterY: 117.0,
        currentScrollOffset: 0.0,
        maxScrollExtent: 300.0,
        lineTolerance: 6.0,
      );

      expect(offsets.length, layouts.length);
      expect(offsets[0], closeTo(1.0, 0.5));
      expect(offsets[1], greaterThan(offsets[0]));
      expect(offsets[2], greaterThan(offsets[1]));
      expect(offsets[3], greaterThan(offsets[2]));
      expect(offsets[4], greaterThan(offsets[3]));
      expect(offsets[5], greaterThan(offsets[4]));
      expect(offsets[6], greaterThanOrEqualTo(offsets[5]));

      for (var i = 1; i < offsets.length; i++) {
        expect(offsets[i], greaterThanOrEqualTo(offsets[i - 1]));
        expect(offsets[i], lessThanOrEqualTo(300.0));
      }
    });
  });
}
