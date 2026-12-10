// 137 — a static PixelStripPreview (animate: false) paints its colours.
//
// At build-136 PixelRendererState computed pixel colours only from the
// ticker, and a static strip never ticks: every pixel stayed at the effect
// controller's allocated black, and a colour change waited for a cross-fade
// tick that never came. The schedule design swatch is a static strip, so
// these pin the t=0 frame and the immediate update.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/features/ai/pixel_effect_controller.dart';
import 'package:nexgen_command/features/ai/pixel_strip_preview.dart';

const _red = Color(0xFFFF0000);
const _green = Color(0xFF00FF00);
const _blue = Color(0xFF0000FF);

Widget _host(List<Color> colors, {bool animate = false}) => MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 120,
            height: 30,
            child: PixelStripPreview(
              colors: colors,
              pixelCount: 4,
              animate: animate,
              height: 30,
            ),
          ),
        ),
      ),
    );

/// The colours the strip's painter will draw, read from its controller (the
/// painter class is private to pixel_renderer.dart; its controller is not).
List<Color> _rendered(WidgetTester tester) {
  final paint = tester.widget<CustomPaint>(find.descendant(
      of: find.byType(PixelStripPreview), matching: find.byType(CustomPaint)));
  final controller =
      (paint.painter as dynamic).effectController as PixelEffectController;
  return List.of(controller.colors);
}

void main() {
  testWidgets('a static strip paints its colours, not black', (tester) async {
    await tester.pumpWidget(_host(const [_red, _blue]));
    expect(_rendered(tester), [_red, _blue, _red, _blue]);
  });

  testWidgets('a static strip shows a colour change at once', (tester) async {
    await tester.pumpWidget(_host(const [_red]));
    expect(_rendered(tester), everyElement(_red));

    await tester.pumpWidget(_host(const [_green]));
    expect(_rendered(tester), everyElement(_green));
  });

  testWidgets('an animated strip starts from its colours, not black',
      (tester) async {
    await tester.pumpWidget(_host(const [_red, _blue], animate: true));
    expect(_rendered(tester).toSet(), {_red, _blue});
    // Stop the endless ticker before the test ends.
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
