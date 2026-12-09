// Slice 0 (channel areas plan, audit 2026-12-08 §6.2): the REAL Home hero
// over a traced house, through the shared Home harness.
//
// It pins what the hero draws with every channel on, and with one channel
// the device reports OFF. Bug #165 (off-channel half): the overlay used to be
// gated on master power only and the painter had no per-run on/off, so an
// off channel was drawn lit. The hero now reads the per-channel power the
// last trusted poll reported (polledChannelPowerProvider) and draws that
// channel dark. It also proves the hero hands the overlay exactly the
// argument set that test/widgets/roofline_painter_pins_test.dart replays, so
// those pins pin the hero.
//
// Regenerate ON PURPOSE only:
//   LUMINA_WRITE_PAINTER_PINS=1 TZ=UTC0 flutter test test/features/dashboard/hero_roofline_pins_test.dart

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/features/wled/device_channel.dart';
import 'package:nexgen_command/features/wled/wled_models.dart';
import 'package:nexgen_command/features/wled/wled_providers.dart';
import 'package:nexgen_command/models/roofline_configuration.dart';
import 'package:nexgen_command/models/roofline_segment.dart';
import 'package:nexgen_command/widgets/animated_roofline_overlay.dart';
import 'package:nexgen_command/widgets/roofline_light_painter.dart';
import 'package:nexgen_command/widgets/roofline_projection.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/home_dashboard_harness.dart';
import '../../helpers/painter_pins.dart';
import '../../helpers/recording_canvas.dart';

final _t0 = DateTime.utc(2026, 1, 1);

const _ch3 = [
  DeviceChannel(id: 0, name: 'Channel 1', start: 0, stop: 30, gpioPin: 2),
  DeviceChannel(id: 1, name: 'Channel 2', start: 30, stop: 60, gpioPin: 4),
  DeviceChannel(id: 2, name: 'Channel 3', start: 60, stop: 90, gpioPin: 5),
];

// Points inside the cover-crop window of a 2.0-aspect photo on the 358x300
// hero card (visible x is about 0.20..0.80).
const _runA = [Offset(0.22, 0.40), Offset(0.36, 0.28)];
const _runB = [Offset(0.42, 0.28), Offset(0.50, 0.20), Offset(0.58, 0.28)];
const _runC = [Offset(0.64, 0.28), Offset(0.78, 0.40)];
const _runs = [_runA, _runB, _runC];

RooflineConfiguration _heroTraced() => RooflineConfiguration(
      id: 'ctrl-test',
      name: 'Roof',
      createdAt: _t0,
      updatedAt: _t0,
      sourceAspectRatio: 2.0,
      totalChannelCount: 3,
      controllerId: 'ctrl-test',
      segments: const [
        RooflineSegment(
            id: 'a', name: 'Run A', pixelCount: 30, channelIndex: 0, points: _runA),
        RooflineSegment(
            id: 'b', name: 'Run B', pixelCount: 30, channelIndex: 1, points: _runB),
        RooflineSegment(
            id: 'c', name: 'Run C', pixelCount: 30, channelIndex: 2, points: _runC),
      ],
    );

const _amber = Color(0xFFFFB347);

const _solidOn = WledStateModel(
  isOn: true,
  brightness: 200,
  speed: 128,
  intensity: 128,
  color: _amber,
  connected: true,
  warmWhite: 0,
  supportsRgbw: false,
  colorSequence: [_amber],
);

/// `/json/state` as the device answers: master on, one segment per channel.
/// A null in [on] is a segment with no readable `on`.
Map<String, dynamic> _poll(List<bool?> on, {bool master = true}) => {
      'on': master,
      'bri': 200,
      'ps': -1,
      'seg': [
        for (var i = 0; i < on.length; i++)
          {
            'id': i,
            'start': i * 30,
            'stop': (i + 1) * 30,
            if (on[i] != null) 'on': on[i],
            'fx': 0,
            'sx': 128,
            'ix': 128,
            'pal': 0,
            'grp': 1,
            'spc': 0,
            'col': [
              [255, 179, 71, 0],
              [0, 0, 0, 0],
              [0, 0, 0, 0],
            ],
          },
      ],
    };

final _overlayFinder = find.byType(AnimatedRooflineOverlay);
final _painterFinder = find.descendant(
  of: _overlayFinder,
  matching: find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter is RooflineLightPainter),
);

/// Feeds [data] through the notifier's REAL poll parse, then lets the hero
/// rebuild (the 1 ms pump drains the zero-length timer a StateProvider write
/// leaves behind).
Future<void> _applyPoll(
    WidgetTester tester, HomeHarness h, Map<String, dynamic> data) async {
  h.container.read(wledStateProvider.notifier).applyStateDataForTest(data);
  await tester.pump(const Duration(milliseconds: 1));
  await tester.pump();
}

/// What the hero's painter draws right now, at the size it is laid out at.
List<String> _recordHero(WidgetTester tester) {
  final painter = tester.widget<CustomPaint>(_painterFinder).painter!
      as RooflineLightPainter;
  final rec = RecordingCanvas();
  painter.paint(rec, tester.getSize(_painterFinder));
  return rec.log;
}

/// The x band (± 6 px) run [i] occupies on a hero of [size].
(double, double) _band(int i, Size size) {
  final pts = projectRoofline(
      normalized: _runs[i], canvasSize: size, sourceAspectRatio: 2.0);
  final xs = pts.map((p) => p.dx);
  return (xs.reduce((a, b) => a < b ? a : b) - 6,
      xs.reduce((a, b) => a > b ? a : b) + 6);
}

final _node = RegExp(r'^circle (-?\d+\.\d+),(-?\d+\.\d+) r3\.00 ');

/// Hero dots (node pass, r3.00) whose centre lies inside [band].
int _nodesIn(List<String> log, (double, double) band) {
  var n = 0;
  for (final line in log) {
    final m = _node.firstMatch(line);
    if (m == null) continue;
    final x = double.parse(m[1]!);
    if (x >= band.$1 && x <= band.$2) n++;
  }
  return n;
}

void main() {
  setUp(() {
    // The poll parse runs the Now Playing label reconciler.
    SharedPreferences.setMockInitialValues(<String, Object>{});
    RooflineLightPainter.resetAspectWarning();
  });

  testWidgets('master off: the hero mounts no roofline overlay',
      (tester) async {
    await pumpHomeDashboard(tester,
        state: _solidOn.copyWith(isOn: false),
        channels: _ch3,
        rooflineConfig: _heroTraced());
    expect(_overlayFinder, findsNothing);
    await unmountHome(tester);
  });

  testWidgets(
      '#165: a channel the device reports OFF draws dark; the others draw as '
      'before', (tester) async {
    final h = await pumpHomeDashboard(tester,
        state: _solidOn, channels: _ch3, rooflineConfig: _heroTraced());

    await _applyPoll(tester, h, _poll([true, true, true]));
    expect(_overlayFinder, findsOneWidget);
    final size = tester.getSize(_painterFinder);
    expect(size, const Size(358, 300), reason: 'the hero card');

    // The hero hands the overlay the argument set the overlay pins replay.
    final s = h.container.read(wledStateProvider);
    final o = tester.widget<AnimatedRooflineOverlay>(_overlayFinder);
    expect(o.previewColors, s.displayColors);
    expect(o.previewEffectId, s.effectId);
    expect(o.previewPaletteId, s.paletteId);
    expect(o.previewSpeed, s.speed);
    expect(o.brightness, s.brightness);
    expect(o.forceOn, s.isOn);
    expect(o.useBoxFitCover, isTrue);
    expect(o.imageAlignment, Offset.zero);
    expect(o.colorGroupSize, s.colorGroupSize);
    expect(o.spacing, s.spacing);
    expect(o.mask, isNull);
    expect(o.targetAspectRatio, closeTo(size.width / size.height, 1e-9));
    expect(o.channelPower, {0: true, 1: true, 2: true});

    final allOn = _recordHero(tester);
    final band0 = _band(0, size);
    final band1 = _band(1, size);
    final band2 = _band(2, size);
    // Every run is drawn lit: (path length / 8 px).clamp(10, 75) dots each.
    expect([for (final b in [band0, band1, band2]) _nodesIn(allOn, b)],
        [11, 13, 11]);

    await _applyPoll(tester, h, _poll([true, false, true]));
    final ch1Off = _recordHero(tester);

    expectMatchesPin('hero__traced_all_on', allOn);
    expectMatchesPin('hero__traced_ch1_off', ch1Off);

    expect(_nodesIn(ch1Off, band1), 0,
        reason: 'a switched-off channel draws dark (#165)');
    expect(_nodesIn(ch1Off, band0), _nodesIn(allOn, band0));
    expect(_nodesIn(ch1Off, band2), _nodesIn(allOn, band2));
    expect(tester.widget<AnimatedRooflineOverlay>(_overlayFinder).channelPower,
        {0: true, 1: false, 2: true});

    await unmountHome(tester);
  });

  testWidgets('every channel off while the master is on: no lights drawn',
      (tester) async {
    final h = await pumpHomeDashboard(tester,
        state: _solidOn, channels: _ch3, rooflineConfig: _heroTraced());
    await _applyPoll(tester, h, _poll([false, false, false]));
    expect(_overlayFinder, findsOneWidget, reason: 'the master is on');
    expect(tester.widget<AnimatedRooflineOverlay>(_overlayFinder).channelPower,
        {0: false, 1: false, 2: false});
    expect(_recordHero(tester), isEmpty);
    await unmountHome(tester);
  });

  testWidgets("an unreadable segment draws every channel (today's look)",
      (tester) async {
    final h = await pumpHomeDashboard(tester,
        state: _solidOn, channels: _ch3, rooflineConfig: _heroTraced());
    await _applyPoll(tester, h, _poll([true, true, true]));
    final allOn = _recordHero(tester);
    await _applyPoll(tester, h, _poll([true, false, true]));
    expect(_recordHero(tester), isNot(allOn));

    await _applyPoll(tester, h, _poll([true, null, true]));
    expect(tester.widget<AnimatedRooflineOverlay>(_overlayFinder).channelPower,
        isNull);
    expect(_recordHero(tester), allOn);
    await unmountHome(tester);
  });

  testWidgets('a master-off read makes the per-channel power unknown',
      (tester) async {
    final h = await pumpHomeDashboard(tester,
        state: _solidOn, channels: _ch3, rooflineConfig: _heroTraced());
    await _applyPoll(tester, h, _poll([false, false, false]));
    expect(_recordHero(tester), isEmpty);

    // A timed OFF: master off, every channel off. The hero mounts nothing,
    // and the read it leaves is UNKNOWN, so the next master ON draws every
    // channel (null = today's picture, the overlay pins) until a poll says
    // otherwise.
    await _applyPoll(tester, h, _poll([false, false, false], master: false));
    expect(_overlayFinder, findsNothing);
    expect(h.container.read(polledChannelPowerProvider), isNull);
    await unmountHome(tester);
  });
}
