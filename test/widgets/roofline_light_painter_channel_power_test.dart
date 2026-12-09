// #165 (off-channel half): RooflineLightPainter.channelPower. A channel the
// device reports OFF draws dark; when every listed channel is off nothing is
// drawn on any geometry; null, an empty map or an absent channel draws
// exactly as before. Compared as full draw-call logs (recording_canvas.dart).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/models/roofline_mask.dart';
import 'package:nexgen_command/widgets/roofline_light_painter.dart';

import '../helpers/recording_canvas.dart';

const _box = Size(160, 80);
const _runA = [Offset(0.05, 0.45), Offset(0.30, 0.30)];
const _runB = [Offset(0.37, 0.30), Offset(0.50, 0.20), Offset(0.63, 0.30)];
const _runC = [Offset(0.70, 0.30), Offset(0.95, 0.45)];
const _colors = [Color(0xFFFFB347)];

const _legacyMask = RooflineMask(
  points: [
    Offset(0.05, 0.45),
    Offset(0.30, 0.30),
    Offset(0.50, 0.20),
    Offset(0.70, 0.30),
    Offset(0.95, 0.45),
  ],
  isManuallyDrawn: true,
  sourceAspectRatio: 2.0,
);

const _a = SegmentPathData(points: _runA, channelIndex: 0);
const _b = SegmentPathData(points: _runB, channelIndex: 1);
const _c = SegmentPathData(points: _runC, channelIndex: 2);
const _threeRuns = [_a, _b, _c];

RooflineLightPainter _painter({
  List<SegmentPathData>? segments = _threeRuns,
  RooflineMask? mask,
  Map<int, bool>? channelPower,
  bool realIndexMode = false,
}) =>
    RooflineLightPainter(
      colors: _colors,
      brightness: 200,
      useBoxFitCover: true,
      targetAspectRatio: 2.0,
      sourceAspectRatio: 2.0,
      segmentPaths: segments,
      mask: mask,
      realIndexMode: realIndexMode,
      channelPower: channelPower,
    );

/// The same painter without the argument at all: today's drawing.
RooflineLightPainter _today({
  List<SegmentPathData>? segments = _threeRuns,
  RooflineMask? mask,
  bool realIndexMode = false,
}) =>
    RooflineLightPainter(
      colors: _colors,
      brightness: 200,
      useBoxFitCover: true,
      targetAspectRatio: 2.0,
      sourceAspectRatio: 2.0,
      segmentPaths: segments,
      mask: mask,
      realIndexMode: realIndexMode,
    );

List<String> _log(RooflineLightPainter p) {
  final rec = RecordingCanvas();
  p.paint(rec, _box);
  return rec.log;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(RooflineLightPainter.resetAspectWarning);

  test('null draws exactly what a painter without the argument draws', () {
    final today = _log(_today());
    expect(today, isNotEmpty);
    expect(_log(_painter()), today);
  });

  test('every channel on, an empty map, or a partial map all draw as today',
      () {
    final today = _log(_today());
    for (final power in <Map<int, bool>>[
      {0: true, 1: true, 2: true},
      {},
      {0: true},
    ]) {
      expect(_log(_painter(channelPower: power)), today, reason: '$power');
    }
  });

  test('a channel reported off draws exactly as if its run were not there',
      () {
    expect(_log(_painter(channelPower: {0: true, 1: false, 2: true})),
        _log(_today(segments: const [_a, _c])));
    // Channel 2 absent from the read: drawn as before.
    expect(_log(_painter(channelPower: {0: true, 1: false})),
        _log(_today(segments: const [_a, _c])));
  });

  test('a read whose every listed channel is off draws nothing (a device '
      'read lists every segment, so that is a dark house)', () {
    expect(_log(_painter(channelPower: {1: false})), isEmpty);
  });

  test('every channel off draws nothing, on every geometry', () {
    const allOff = {0: false, 1: false, 2: false};
    expect(_log(_painter(channelPower: allOff)), isEmpty, reason: 'traced');
    expect(
        _log(_painter(
            segments: null, mask: _legacyMask, channelPower: allOff)),
        isEmpty,
        reason: 'legacy mask');
    expect(_log(_painter(segments: null, channelPower: allOff)), isEmpty,
        reason: 'arc');
    // ...while today's drawing on those geometries is not empty.
    expect(_log(_today(segments: null, mask: _legacyMask)), isNotEmpty);
    expect(_log(_today(segments: null)), isNotEmpty);
  });

  test('one channel off on a mask or arc home draws as today (no per-channel '
      'runs there)', () {
    expect(_log(_painter(segments: null, mask: _legacyMask,
            channelPower: {0: true, 1: false})),
        _log(_today(segments: null, mask: _legacyMask)));
    expect(_log(_painter(segments: null, channelPower: {0: true, 1: false})),
        _log(_today(segments: null)));
  });

  test('real-index mode with null draws as today', () {
    final ledColors =
        List<Color>.filled(10, const Color(0xFF0000FF), growable: false);
    final segs = [
      SegmentPathData(
          points: _runA, channelIndex: 0, pixelCount: 10, ledColors: ledColors),
      SegmentPathData(
          points: _runB, channelIndex: 1, pixelCount: 10, ledColors: ledColors),
    ];
    final today = _log(_today(segments: segs, realIndexMode: true));
    expect(today, isNotEmpty);
    expect(_log(_painter(segments: segs, realIndexMode: true)), today);
  });

  group('shouldRepaint', () {
    test('a change in channel power repaints', () {
      expect(
          _painter(channelPower: {1: false})
              .shouldRepaint(_painter(channelPower: null)),
          isTrue);
      expect(
          _painter(channelPower: {1: false})
              .shouldRepaint(_painter(channelPower: {1: true})),
          isTrue);
    });

    test('an equal map in a new instance does not', () {
      // Same const colours and the same segmentPaths instance, so only the
      // map differs by identity.
      expect(
          _painter(channelPower: <int, bool>{1: false})
              .shouldRepaint(_painter(channelPower: <int, bool>{1: false})),
          isFalse);
    });
  });
}
