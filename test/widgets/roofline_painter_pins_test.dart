// Slice 0 (channel areas plan, audit 2026-12-08 §6.2): PINS of today's
// roofline drawing. RooflineLightPainter is the one light-state painter over
// the house photo; it serves 9 hosts (5 AnimatedRooflineOverlay, 4
// DesignPreview). Every later slice must leave an untyped channel drawing
// exactly this.
//
// Homes:
//   traced — three photo-traced runs, one per channel;
//   arc    — installer-mapped (LED ranges, no photo points), so the painter's
//            made-up arc (roofline_light_painter.dart:206-210);
//   mask   — the legacy single-path mask (:200-204);
//   stock  — the demo stock trace: no stored aspect, so the fallback
//            projection (:523-541). A real account on the stock photo with no
//            trace draws the arc pins.
// Looks: solid; grp 2 + spc 1; Blocks (fx 83 + pal 5); Chase at phase 0.25
// (fake time). Plus master off, brightness 0, and DesignPreview real-index
// mode.
//
// The pins lock in today's bugs too (made-up dot counts, the arc over real
// photos, the frozen 2 s chase period). That is the point: a change to any of
// them must regenerate its pins ON PURPOSE:
//   LUMINA_WRITE_PAINTER_PINS=1 TZ=UTC0 flutter test test/widgets/roofline_painter_pins_test.dart

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/features/ar/ar_preview_providers.dart';
import 'package:nexgen_command/features/design/manual_editor/design_preview.dart';
import 'package:nexgen_command/features/design/roofline_config_providers.dart';
import 'package:nexgen_command/features/wled/wled_models.dart';
import 'package:nexgen_command/features/wled/wled_providers.dart';
import 'package:nexgen_command/models/roofline_configuration.dart';
import 'package:nexgen_command/models/roofline_mask.dart';
import 'package:nexgen_command/models/roofline_segment.dart';
import 'package:nexgen_command/widgets/animated_roofline_overlay.dart';
import 'package:nexgen_command/widgets/roofline_light_painter.dart';

import '../helpers/home_dashboard_harness.dart' show SeededWledNotifier;
import '../helpers/painter_pins.dart';
import '../helpers/recording_canvas.dart';

const _box = Size(160, 80);
final _t0 = DateTime.utc(2026, 1, 1);

const _runA = [Offset(0.05, 0.45), Offset(0.30, 0.30)];
const _runB = [Offset(0.37, 0.30), Offset(0.50, 0.20), Offset(0.63, 0.30)];
const _runC = [Offset(0.70, 0.30), Offset(0.95, 0.45)];

RooflineConfiguration _config(List<RooflineSegment> s, {double? aspect}) =>
    RooflineConfiguration(
      id: 'ctl-test',
      name: 'Roof',
      segments: s,
      createdAt: _t0,
      updatedAt: _t0,
      sourceAspectRatio: aspect,
      totalChannelCount: 3,
      controllerId: 'ctl-test',
    );

RooflineConfiguration _tracedHome() => _config(const [
      RooflineSegment(
          id: 'a', name: 'Run A', pixelCount: 30, channelIndex: 0, points: _runA),
      RooflineSegment(
          id: 'b', name: 'Run B', pixelCount: 30, channelIndex: 1, points: _runB),
      RooflineSegment(
          id: 'c', name: 'Run C', pixelCount: 30, channelIndex: 2, points: _runC),
    ], aspect: 2.0);

// Installer-mapped: LED ranges, no photo points → the painter's made-up arc.
RooflineConfiguration _arcHome() => _config(const [
      RooflineSegment(id: 'a', name: 'Run 1', pixelCount: 30, channelIndex: 0),
      RooflineSegment(id: 'b', name: 'Run 1', pixelCount: 30, channelIndex: 1),
    ]);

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

// The demo stock trace (6 runs on 2 channels, NO source aspect).
RooflineConfiguration _stockHome() => RooflineConfiguration.fromJson(
    'demo_stock_home',
    jsonDecode(File('assets/demo/demo_home_trace.json').readAsStringSync())
        as Map<String, dynamic>);

class _Home {
  const _Home(this.config, this.mask, this.check);
  final RooflineConfiguration? Function() config;
  final RooflineMask? mask;

  /// Proves the painter took the branch this home is meant to pin.
  final void Function(RooflineLightPainter p) check;
}

final _homes = <String, _Home>{
  'traced': _Home(_tracedHome, null,
      (p) => expect(p.segmentPaths, hasLength(3), reason: 'traced branch')),
  'arc': _Home(_arcHome, null,
      (p) => expect(p.segmentPaths, isNull, reason: 'arc branch')),
  'mask': _Home(() => null, _legacyMask,
      (p) => expect(p.segmentPaths, isNull, reason: 'mask branch')),
  'stock': _Home(_stockHome, null, (p) {
    expect(p.segmentPaths, hasLength(6), reason: 'stock trace branch');
    expect(p.sourceAspectRatio, isNull, reason: 'no stored aspect');
  }),
};

WledStateModel _look({
  required int fx,
  int pal = 0,
  required List<Color> colors,
  int grp = 1,
  int spc = 0,
  bool isOn = true,
  int brightness = 200,
}) =>
    WledStateModel(
      isOn: isOn,
      brightness: brightness,
      speed: 128,
      intensity: 128,
      color: colors.first,
      connected: true,
      warmWhite: 0,
      supportsRgbw: false,
      effectId: fx,
      paletteId: pal,
      colorSequence: colors,
      colorGroupSize: grp,
      spacing: spc,
    );

const _amber = Color(0xFFFFB347);
const _red = Color(0xFFFF0000);
const _white = Color(0xFFFFFFFF);
const _blue = Color(0xFF0000FF);

final _looks = <String, WledStateModel>{
  'solid': _look(fx: 0, colors: const [_amber]),
  'grp2_spc1': _look(fx: 83, colors: const [_red, _white], grp: 2, spc: 1),
  'blocks': _look(fx: 83, pal: 5, colors: const [_red, _white, _blue]),
  'chase_p25': _look(fx: 28, colors: const [_red, _blue]),
};

/// The Home hero's overlay call (wled_dashboard_page.dart:696-711 at
/// build-136). hero_roofline_pins_test.dart proves the hero passes these.
Widget _heroOverlay(WledStateModel s) => AnimatedRooflineOverlay(
      previewColors: s.displayColors,
      previewEffectId: s.effectId,
      previewPaletteId: s.paletteId,
      previewSpeed: s.speed,
      brightness: s.brightness,
      forceOn: s.isOn,
      targetAspectRatio: _box.width / _box.height,
      imageAlignment: Offset.zero,
      useBoxFitCover: true,
      colorGroupSize: s.colorGroupSize,
      spacing: s.spacing,
    );

final _painterFinder = find.byWidgetPredicate(
    (w) => w is CustomPaint && w.painter is RooflineLightPainter);

RooflineLightPainter _painter(WidgetTester tester) =>
    tester.widget<CustomPaint>(_painterFinder).painter! as RooflineLightPainter;

/// Hosts the hero's overlay for [state] on [config] / [mask], lets the config
/// stream emit (without it the overlay silently draws the arc), and returns
/// the painter.
Future<RooflineLightPainter> _pumpOverlay(
  WidgetTester tester, {
  required WledStateModel state,
  RooflineConfiguration? config,
  RooflineMask? mask,
}) async {
  await tester.pumpWidget(ProviderScope(
    overrides: [
      // The overlay watches it even in preview mode; this also means no
      // poller runs.
      wledStateProvider.overrideWith(() => SeededWledNotifier(state)),
      currentRooflineConfigProvider.overrideWith(
          (ref) => Stream<RooflineConfiguration?>.value(config)),
      rooflineMaskProvider.overrideWithValue(mask),
    ],
    child: Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: SizedBox.fromSize(size: _box, child: _heroOverlay(state)),
      ),
    ),
  ));
  await tester.pump();
  await tester.pump();
  expect(tester.getSize(_painterFinder), _box);
  return _painter(tester);
}

List<String> _record(RooflineLightPainter painter, [Size size = _box]) {
  final rec = RecordingCanvas();
  painter.paint(rec, size);
  return rec.log;
}

/// One letter per look colour (keyed by ARGB), so a hue pin reads at a
/// glance.
final _hueLetter = <int, String>{
  _amber.toARGB32(): 'A',
  _red.toARGB32(): 'R',
  _white.toARGB32(): 'W',
  _blue.toARGB32(): 'B',
};

/// HUE PIN probe. Every dot paints through a gradient shader, and dart:ui
/// gradients are opaque, so the draw log cannot see hue (a red/blue swap
/// would pass every pin above). This is the overlay's own painter with every
/// argument copied; it records the colour the solid branch hands each dot it
/// draws, one string per run (each run starts again at LED 0). Its draw log
/// must equal the overlay painter's, so it draws exactly what the hero drew.
class _HueProbe extends RooflineLightPainter {
  _HueProbe(RooflineLightPainter p)
      : super(
          colors: p.colors,
          animationPhase: p.animationPhase,
          effectId: p.effectId,
          speed: p.speed,
          intensity: p.intensity,
          mask: p.mask,
          isOn: p.isOn,
          brightness: p.brightness,
          ledCount: p.ledCount,
          targetAspectRatio: p.targetAspectRatio,
          imageAlignment: p.imageAlignment,
          useBoxFitCover: p.useBoxFitCover,
          sourceAspectRatio: p.sourceAspectRatio,
          backgroundColor: p.backgroundColor,
          colorGroupSize: p.colorGroupSize,
          spacing: p.spacing,
          paletteId: p.paletteId,
          reverse: p.reverse,
          segmentPaths: p.segmentPaths,
          realIndexMode: p.realIndexMode,
        );

  final List<StringBuffer> runs = [];

  @override
  Color solidLedColor(int index, int count, List<Color> colors) {
    final c = super.solidLedColor(index, count, colors);
    if (index == 0 || runs.isEmpty) runs.add(StringBuffer());
    final argb = c.toARGB32();
    runs.last.write(
        _hueLetter[argb] ?? '<${argb.toRadixString(16).padLeft(8, '0')}>');
    return c;
  }
}

void main() {
  setUp(RooflineLightPainter.resetAspectWarning);

  group('Slice 0 pins: the hero overlay, home x look', () {
    for (final home in _homes.entries) {
      for (final look in _looks.entries) {
        testWidgets('${home.key} x ${look.key}', (tester) async {
          var painter = await _pumpOverlay(tester,
              state: look.value,
              config: home.value.config(),
              mask: home.value.mask);
          if (look.key == 'chase_p25') {
            // initState starts a 2 s repeat; build changes the duration
            // without restarting it (HF6), so 0.5 s is phase 0.25.
            await tester.pump(const Duration(milliseconds: 500));
            painter = _painter(tester);
            expect(painter.animationPhase, 0.25, reason: 'chase phase');
          } else {
            expect(painter.animationPhase, 0.0);
          }
          home.value.check(painter);

          final log = _record(painter);
          expect(log, isNotEmpty);
          for (final line in log) {
            for (final banned in const [
              'UNRECORDED',
              'line ',
              'path ',
              'rect ',
              'oval ',
            ]) {
              expect(line.startsWith(banned), isFalse,
                  reason: 'today the hero draws dots only: $line');
            }
          }
          expectMatchesPin('${home.key}__${look.key}', log);
          await tester.pumpWidget(const SizedBox.shrink());
        });
      }
    }
  });

  group('Slice 0 pins: readable invariants (derived from the build-136 code)',
      () {
    Future<List<String>> tracedLog(WidgetTester tester, String look) async {
      final painter = await _pumpOverlay(tester,
          state: _looks[look]!, config: _tracedHome());
      final log = _record(painter);
      await tester.pumpWidget(const SizedBox.shrink());
      return log;
    }

    testWidgets('traced x solid: 10 dots per run (each run is under 80 px)',
        (tester) async {
      expect(nodeCount(await tracedLog(tester, 'solid'), '3.00'), 30);
    });

    testWidgets('traced x blocks: 10 dots per run', (tester) async {
      expect(nodeCount(await tracedLog(tester, 'blocks'), '3.00'), 30);
    });

    testWidgets('traced x grp 2 + spc 1: indices 2, 5 and 8 dark per run',
        (tester) async {
      expect(nodeCount(await tracedLog(tester, 'grp2_spc1'), '3.00'), 21);
    });

    testWidgets('master off draws nothing', (tester) async {
      final painter = await _pumpOverlay(tester,
          state: _look(fx: 0, colors: const [_amber], isOn: false),
          config: _tracedHome());
      expect(painter.isOn, isFalse);
      expect(_record(painter), isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('brightness 0 draws nothing', (tester) async {
      final painter = await _pumpOverlay(tester,
          state: _look(fx: 0, colors: const [_amber], brightness: 0),
          config: _tracedHome());
      expect(_record(painter), isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('Slice 0 hue pins: the colour of each dot, traced home (solid branch)',
      () {
    // Derived by hand from the build-136 painter, 10 dots per run:
    //   solid      one colour on every dot;
    //   grp2_spc1  _getColorForLed's (i ~/ 2) % 2 on the drawn indices
    //              0,1,3,4,6,7,9 (2, 5 and 8 are the spacing gaps);
    //   blocks     solidPaletteBlockIndex(i, 10, 3) = (i * 3) ~/ 10.
    // The chase look does not go through solidLedColor, so it has no hue pin.
    const expected = <String, String>{
      'solid': 'AAAAAAAAAA',
      'grp2_spc1': 'RRWRWWR',
      'blocks': 'RRRRWWWBBB',
    };
    for (final look in expected.entries) {
      testWidgets('traced x ${look.key}', (tester) async {
        final painter = await _pumpOverlay(tester,
            state: _looks[look.key]!, config: _tracedHome());
        final probe = _HueProbe(painter);
        expect(_record(probe), _record(painter),
            reason: 'the probe must draw exactly what the overlay drew');
        expect([for (final r in probe.runs) r.toString()],
            List<String>.filled(3, look.value),
            reason: 'one string per run, in draw order');
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  });

  testWidgets('Slice 0 pin: DesignPreview real-index mode', (tester) async {
    final config = _config(const [
      RooflineSegment(
          id: 'a', name: 'Run A', pixelCount: 10, channelIndex: 0, points: _runA),
      RooflineSegment(
          id: 'b',
          name: 'Peak B',
          pixelCount: 10,
          channelIndex: 1,
          points: _runB,
          type: SegmentType.peak),
      RooflineSegment(
          id: 'c', name: 'Run C', pixelCount: 10, channelIndex: 2, points: _runC),
    ], aspect: 2.0);
    // Channel 2 is deliberately absent: its dots are black, and the painter's
    // luminance cut draws nothing for them (design_preview.dart:157-164).
    final frame = <int, List<Color>>{
      0: [for (var i = 0; i < 10; i++) i.isEven ? _red : _white],
      1: List<Color>.filled(10, _blue),
    };
    await tester.pumpWidget(ProviderScope(
      overrides: [
        currentRooflineConfigProvider.overrideWith(
            (ref) => Stream<RooflineConfiguration?>.value(config)),
        // A non-http path is an AssetImage; the aspect is stored, so no
        // decode is needed for the projection.
        houseImageUrlProvider
            .overrideWithValue('assets/images/Demohomephoto.jpg'),
        rooflineMaskProvider.overrideWithValue(null),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: _box.width,
              child: DesignPreview(frame: frame, height: _box.height),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.pump();

    expect(tester.getSize(_painterFinder), _box);
    final painter = _painter(tester);
    expect(painter.realIndexMode, isTrue);
    final log = _record(painter);
    expect(log.where((l) => l.startsWith('path ')), hasLength(1),
        reason: 'the peak feature tint');
    expect(log.where((l) => l.startsWith('UNRECORDED')), isEmpty);
    expect(nodeCount(log, '2.60'), 20);
    expectMatchesPin('design_preview__real_index', log);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
