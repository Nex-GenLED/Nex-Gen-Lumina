// The per-channel ON/OFF controls of the channel bar: big enough to hit, far
// enough apart, and unable to trigger anything but the channel's own switch.
//
// Measured on build 135, before this change: the control was a power glyph
// 18 x 18 logical px inside each selection chip, at every width and text
// size. A tap a few pixels off landed on the chip body, which changes which
// channels a design is sent to.
//
// WHAT IS SENT is not this file's subject and did not change: every control
// here ends in the call the old glyph made, `setChannelPower(id, on)`. The
// fake notifier below records exactly those calls.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/app_theme.dart';
import 'package:nexgen_command/features/dashboard/widgets/channel_power_controls.dart';
import 'package:nexgen_command/features/dashboard/widgets/channel_selector_bar.dart';
import 'package:nexgen_command/features/design/roofline_config_providers.dart';
import 'package:nexgen_command/features/wled/wled_models.dart';
import 'package:nexgen_command/features/wled/wled_providers.dart';
import 'package:nexgen_command/features/wled/zone_providers.dart';
import 'package:nexgen_command/shared/messages/lumina_messenger.dart';
import 'package:nexgen_command/shared/write_result.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/recording_wled_repository.dart';

const _refused = "Couldn't reach your lights";

/// The requirement, stated here and not read from the code under test: a
/// channel on/off control is at least this big, both ways, and at least
/// this far from anything else tappable (logical px).
const double _minTarget = 48;
const double _minGap = 8;

/// The controller as these tests see it: which channels are lit, and every
/// per-channel call the controls made.
class _Device {
  _Device(Map<int, bool> power) : power = Map<int, bool>.of(power);

  final Map<int, bool> power;
  final List<(int, bool)> calls = [];

  /// False: the controller takes no change, and cannot be read either.
  bool reachable = true;

  /// When set, a per-channel call waits here before it answers.
  Completer<void>? gate;

  Map<int, bool> read() =>
      reachable ? Map<int, bool>.of(power) : const <int, bool>{};
}

/// Stands in for the real notifier at the one call the controls make.
class _Notifier extends WledNotifier {
  _Notifier(this.device);
  final _Device device;

  @override
  WledStateModel build() => WledStateModel.initial();

  @override
  Future<WriteResult> setChannelPower(int channelId, bool on,
      {bool isManualChange = true}) async {
    device.calls.add((channelId, on));
    final gate = device.gate;
    if (gate != null) await gate.future;
    if (!device.reachable) {
      return const WriteResult.failed(
        WriteFailureKind.unreachable,
        message: _refused,
        reported: true,
      );
    }
    device.power[channelId] = on;
    return const WriteResult.success();
  }
}

/// Records "All Channels On" and lights the fake device the way it says.
class _Repo extends RecordingWledRepository {
  _Repo(this.device);
  final _Device device;

  @override
  Future<bool> applyJson(Map<String, dynamic> payload) async {
    final ok = await super.applyJson(payload);
    if (ok) {
      for (final seg in (payload['seg'] as List? ?? const [])) {
        device.power[(seg as Map)['id'] as int] = seg['on'] == true;
      }
    }
    return ok;
  }
}

List<DeviceChannel> _channels(List<String> names) => [
      for (var i = 0; i < names.length; i++)
        DeviceChannel(
          id: i,
          name: names[i],
          start: i * 100,
          stop: i * 100 + 100,
          gpioPin: i + 1,
        ),
    ];

const _two = ['Channel 1', 'Channel 2'];
const _three = ['Channel 1', 'Channel 2', 'Channel 3'];
const _four = ['Channel 1', 'Channel 2', 'Channel 3', 'Channel 4'];

class _Rig {
  _Rig(this.device, this.repo, this.container);
  final _Device device;
  final _Repo repo;
  final ProviderContainer container;
  int cardTaps = 0;
}

const _card = Key('card');

/// The bar as a screen hosts it: under the app's messenger, in a scroll
/// view, inside something tappable (the "card") so a tap that falls through
/// a channel control is caught.
Future<_Rig> _pump(
  WidgetTester tester, {
  required List<String> names,
  required Map<int, bool> power,
  ChannelPowerLayout layout = ChannelPowerLayout.chips,
  Size size = const Size(390, 844),
  double textScale = 1.0,
  List<int>? participating,
}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

  final device = _Device(power);
  final repo = _Repo(device);
  final container = ProviderContainer(overrides: [
    wledStateProvider.overrideWith(() => _Notifier(device)),
    wledRepositoryProvider.overrideWith((ref) => repo),
    deviceChannelsProvider.overrideWithValue(_channels(names)),
    participatingChannelIdsProvider.overrideWithValue(participating),
    currentRooflineConfigProvider.overrideWith((ref) => Stream.value(null)),
    channelPowerStatesProvider.overrideWith((ref) => device.read()),
  ]);
  addTearDown(container.dispose);
  final rig = _Rig(device, repo, container);

  await tester.pumpWidget(UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      theme: nexGenPremiumDarkTheme,
      builder: LuminaScaffoldMessenger.appBuilder,
      home: Scaffold(
        body: SingleChildScrollView(
          child: InkWell(
            key: _card,
            onTap: () => rig.cardTaps++,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: ChannelSelectorBar(powerLayout: layout),
            ),
          ),
        ),
      ),
    ),
  ));
  await tester.pump();
  // Open the bar: the on/off controls live under its header.
  await tester.tap(find.byIcon(Icons.expand_more));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 250));
  return rig;
}

/// Lets a tap's write, re-read and repaint finish.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
}

Rect _rectOf(Element e) {
  final box = e.renderObject! as RenderBox;
  return box.localToGlobal(Offset.zero) & box.size;
}

/// Clear space between two boxes: negative when they overlap.
double _gap(Rect a, Rect b) {
  final dx = math.max(a.left - b.right, b.left - a.right);
  final dy = math.max(a.top - b.bottom, b.top - a.bottom);
  return math.max(dx, dy);
}

bool _within(Element e, Element ancestor) {
  var found = false;
  e.visitAncestorElements((a) {
    if (a == ancestor) {
      found = true;
      return false;
    }
    return true;
  });
  return found;
}

/// Asserts every [controls] box is at least 48 x 48 and at least 8 px from
/// every other tappable thing inside [scope] (its own inner parts and the
/// things it sits inside excepted).
void _expectHittable(
  WidgetTester tester, {
  required Finder controls,
  required Finder scope,
  required String what,
}) {
  final scopeElement = scope.evaluate().single;
  final controlElements = controls.evaluate().toList();
  expect(controlElements, isNotEmpty, reason: 'no $what to measure');

  final tappables = find
      .byWidgetPredicate((w) => w is GestureDetector && w.onTap != null)
      .evaluate()
      .where((e) => _within(e, scopeElement))
      .toList();

  for (final control in controlElements) {
    final rect = _rectOf(control);
    expect(rect.width, greaterThanOrEqualTo(_minTarget),
        reason: '$what is ${rect.width} px wide');
    expect(rect.height, greaterThanOrEqualTo(_minTarget),
        reason: '$what is ${rect.height} px tall');

    for (final other in tappables) {
      if (other == control ||
          _within(other, control) ||
          _within(control, other)) {
        continue;
      }
      // Another control's own inner detector is measured as that control.
      final owner = controlElements
          .where((c) => c != control && _within(other, c))
          .firstOrNull;
      final otherRect = _rectOf(owner ?? other);
      expect(_gap(rect, otherRect), greaterThanOrEqualTo(_minGap),
          reason: '$what at $rect is closer than 8 px to a tappable at '
              '$otherRect');
    }
  }
}

final _chips = find.byType(ChannelPowerChip);
final _rows = find.byType(ChannelPowerSwitchRow);
final _bar = find.byType(ChannelSelectorBar);
final _sheet = find.byType(ChannelPowerSheet);

Finder _chip(String name) => find.ancestor(
    of: find.descendant(of: _chips, matching: find.text(name)),
    matching: _chips);

String _stateOf(WidgetTester tester, Finder control) {
  final on = find.descendant(of: control, matching: find.text('On'));
  final off = find.descendant(of: control, matching: find.text('Off'));
  expect(on.evaluate().length + off.evaluate().length, 1,
      reason: 'a control says exactly one of On and Off');
  return on.evaluate().isNotEmpty ? 'On' : 'Off';
}

void main() {
  group('Home: one large chip per channel', () {
    for (final (label, size, scale) in [
      ('390 dp', const Size(390, 844), 1.0),
      ('320 dp', const Size(320, 640), 1.0),
      ('320 dp at 1.3x text', const Size(320, 640), 1.3),
      ('320 dp at 2.0x text', const Size(320, 640), 2.0),
    ]) {
      testWidgets('each is at least 48 x 48 and 8 px from anything else '
          'tappable ($label)', (tester) async {
        await _pump(tester,
            names: _three,
            power: {0: true, 1: false, 2: true},
            size: size,
            textScale: scale);

        expect(_chips, findsNWidgets(3));
        _expectHittable(tester,
            controls: _chips, scope: _bar, what: 'a channel chip');
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('names the channel and says on or off in words, in the '
        "bar's order", (tester) async {
      await _pump(tester, names: _three, power: {0: true, 1: false, 2: true});

      final tops = [
        for (final n in _three) tester.getTopLeft(_chip(n)),
      ];
      for (var i = 1; i < tops.length; i++) {
        final before = tops[i - 1], after = tops[i];
        expect(
            after.dy > before.dy ||
                (after.dy == before.dy && after.dx > before.dx),
            isTrue,
            reason: 'chips follow the channel order');
      }
      expect(_stateOf(tester, _chip('Channel 1')), 'On');
      expect(_stateOf(tester, _chip('Channel 2')), 'Off');
      expect(_stateOf(tester, _chip('Channel 3')), 'On');
    });

    testWidgets('one tap toggles: the existing call, once, with a light '
        'haptic, and the chip changes at once', (tester) async {
      final rig = await _pump(tester, names: _two, power: {0: true, 1: false});
      final haptics = <Object?>[];
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          haptics.add(call.arguments);
        }
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null));

      // Hold the controller's answer: the chip must not wait for it.
      rig.device.gate = Completer<void>();
      await tester.tap(_chip('Channel 2'));
      await tester.pump();

      expect(rig.device.calls, [(1, true)]);
      expect(haptics, ['HapticFeedbackType.lightImpact']);
      expect(_stateOf(tester, _chip('Channel 2')), 'On',
          reason: 'shown before the controller has answered');

      // A second tap while the first is on its way sends nothing more.
      await tester.tap(_chip('Channel 2'));
      await tester.pump();
      expect(rig.device.calls, [(1, true)]);

      rig.device.gate!.complete();
      await _settle(tester);
      expect(_stateOf(tester, _chip('Channel 2')), 'On');
      expect(_stateOf(tester, _chip('Channel 1')), 'On');

      // And back off again: the same call with false.
      rig.device.gate = null;
      await tester.tap(_chip('Channel 2'));
      await _settle(tester);
      expect(rig.device.calls, [(1, true), (1, false)]);
      expect(_stateOf(tester, _chip('Channel 2')), 'Off');
    });

    testWidgets('a tap anywhere on the chip, edge to edge, toggles and '
        'does nothing else: no card tap, no change to which channels a '
        'design goes to', (tester) async {
      final rig =
          await _pump(tester, names: _three, power: {0: true, 1: true, 2: true});
      final rect = tester.getRect(_chip('Channel 2'));

      final points = [
        rect.center,
        rect.topLeft + const Offset(3, 3),
        rect.topRight + const Offset(-3, 3),
        rect.bottomLeft + const Offset(3, -3),
        rect.bottomRight + const Offset(-3, -3),
        rect.centerLeft + const Offset(2, 0),
      ];
      for (final p in points) {
        await tester.tapAt(p);
        await _settle(tester);
      }

      expect(rig.device.calls, hasLength(points.length));
      expect(rig.device.calls.every((c) => c.$1 == 1), isTrue);
      expect(rig.cardTaps, 0, reason: 'the card behind was never tapped');
      expect(rig.container.read(selectedChannelIdsProvider), isNull,
          reason: 'the selection chips were not touched');
    });

    testWidgets('the selection chips no longer carry a power glyph: the '
        'only one per channel is on its own chip', (tester) async {
      await _pump(tester, names: _three, power: {0: true, 1: false, 2: true});

      final glyphs = find.byIcon(Icons.power_settings_new);
      expect(glyphs, findsNWidgets(3));
      expect(find.descendant(of: _chips, matching: glyphs), findsNWidgets(3));
    });

    testWidgets('when the controller does not take the change the chip '
        'goes back, stays on screen, and the short error message says why',
        (tester) async {
      final rig = await _pump(tester, names: _two, power: {0: true, 1: false});
      rig.device.reachable = false;

      await tester.tap(_chip('Channel 2'));
      await _settle(tester);

      expect(rig.device.calls, [(1, true)]);
      expect(_chips, findsNWidgets(2),
          reason: 'an unreadable controller must not remove the controls');
      expect(_stateOf(tester, _chip('Channel 2')), 'Off');
      expect(_stateOf(tester, _chip('Channel 1')), 'On');

      expect(find.text(_refused), findsOneWidget);
      expect(find.text(LuminaMessagePolicy.dismissLabel), findsOneWidget);

      // The error message is the 4 second kind.
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(seconds: 4));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(find.text(_refused), findsNothing);
    });

    testWidgets('wraps onto more rows at 320 dp instead of overflowing',
        (tester) async {
      await _pump(tester,
          names: _four,
          power: {0: true, 1: false, 2: true, 3: false},
          size: const Size(320, 640));

      expect(_chips, findsNWidgets(4));
      final rects = [for (final e in _chips.evaluate()) _rectOf(e)];
      expect(rects.map((r) => r.top).toSet().length, greaterThan(1),
          reason: 'four chips do not fit one 320 dp row');
      final bar = tester.getRect(_bar);
      for (final r in rects) {
        expect(r.left, greaterThanOrEqualTo(bar.left));
        expect(r.right, lessThanOrEqualTo(bar.right));
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('a long name at 320 dp and 1.3x text is cut short; the '
        'On or Off word is always whole', (tester) async {
      await _pump(tester,
          names: const ['3rd Car Garage', 'Back Patio Left'],
          power: {0: true, 1: false},
          size: const Size(320, 640),
          textScale: 1.3);

      expect(tester.takeException(), isNull);
      final bar = tester.getRect(_bar);
      for (final e in _chips.evaluate()) {
        expect(_rectOf(e).right, lessThanOrEqualTo(bar.right));
      }
      expect(_stateOf(tester, _chips.first), 'On');
      expect(_stateOf(tester, _chips.last), 'Off');
      _expectHittable(tester,
          controls: _chips, scope: _bar, what: 'a channel chip');
    });

    testWidgets('a channel left out of shows keeps its chip, and it works',
        (tester) async {
      final rig = await _pump(tester,
          names: _two, power: {0: true, 1: false}, participating: [0]);

      await tester.tap(_chip('Channel 2'));
      await _settle(tester);

      expect(rig.device.calls, [(1, true)]);
      expect(_stateOf(tester, _chip('Channel 2')), 'On');
    });

    testWidgets('a screen reader hears the name and the state, and can '
        'activate it', (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(tester, names: _two, power: {0: true, 1: false});

      expect(
        tester.getSemantics(_chip('Channel 1')),
        isSemantics(
          label: 'Channel 1',
          value: 'On',
          isButton: true,
          hasTapAction: true,
        ),
      );
      expect(
        tester.getSemantics(_chip('Channel 2')),
        isSemantics(
          label: 'Channel 2',
          value: 'Off',
          isButton: true,
          hasTapAction: true,
        ),
      );
      handle.dispose();
    });

    testWidgets('"All Channels On" is 48 px tall too, 8 px clear of the '
        'chips, and fits 320 dp at 1.3x text', (tester) async {
      await _pump(tester,
          names: _two,
          power: {0: true, 1: false},
          size: const Size(320, 640),
          textScale: 1.3);

      expect(tester.takeException(), isNull,
          reason: 'this row overflowed by 17 px on build 135');
      final button = tester.getRect(find
          .ancestor(
              of: find.text('All Channels On'), matching: find.byType(InkWell))
          .first);
      expect(button.height, greaterThanOrEqualTo(_minTarget));
      for (final e in _chips.evaluate()) {
        expect(_gap(_rectOf(e), button),
            greaterThanOrEqualTo(_minGap));
      }
    });
  });

  group('Explore and the pattern screens: one "Channels" control', () {
    final button = find.byType(ChannelPowerSheetButton);

    testWidgets('with one or two channels the same chips are shown inline',
        (tester) async {
      await _pump(tester,
          names: _two,
          power: {0: true, 1: false},
          layout: ChannelPowerLayout.sheet);

      expect(button, findsNothing);
      expect(_chips, findsNWidgets(2));
      _expectHittable(tester,
          controls: _chips, scope: _bar, what: 'a channel chip');
    });

    for (final (label, size, scale) in [
      ('390 dp', const Size(390, 844), 1.0),
      ('320 dp at 1.3x text', const Size(320, 568), 1.3),
    ]) {
      testWidgets('with more there is ONE control, at least 48 px tall, '
          'that says how many are on ($label)', (tester) async {
        await _pump(tester,
            names: _three,
            power: {0: true, 1: false, 2: true},
            layout: ChannelPowerLayout.sheet,
            size: size,
            textScale: scale);

        expect(_chips, findsNothing);
        expect(button, findsOneWidget);
        expect(find.descendant(of: button, matching: find.text('Channels')),
            findsOneWidget);
        expect(find.text('2 of 3 on'), findsOneWidget);
        expect(find.byIcon(Icons.power_settings_new), findsNothing,
            reason: 'no per-channel glyph is left on the screen');
        _expectHittable(tester,
            controls: button, scope: _bar, what: 'the Channels control');
        expect(tester.getSize(button).width, greaterThan(200),
            reason: 'a large tap area: the full width of the bar');
        expect(tester.takeException(), isNull);
      });

      testWidgets('it opens a sheet with one switch row per channel, each '
          'at least 48 px tall and 8 px apart, plus All on and All off '
          '($label)', (tester) async {
        final rig = await _pump(tester,
            names: _three,
            power: {0: true, 1: false, 2: true},
            layout: ChannelPowerLayout.sheet,
            size: size,
            textScale: scale);

        await tester.tap(button);
        await tester.pumpAndSettle();

        expect(rig.cardTaps, 0, reason: 'opening it is not a card tap');
        expect(rig.device.calls, isEmpty, reason: 'opening it sends nothing');
        expect(rig.container.read(selectedChannelIdsProvider), isNull);
        expect(_sheet, findsOneWidget);
        expect(_rows, findsNWidgets(3));
        for (final n in _three) {
          expect(find.descendant(of: _sheet, matching: find.text(n)),
              findsOneWidget);
        }
        _expectHittable(tester,
            controls: _rows, scope: _sheet, what: 'a channel switch row');
        for (final text in ['All on', 'All off']) {
          final b = tester.getRect(find.ancestor(
              of: find.text(text),
              matching: find.byWidgetPredicate((w) => w is ButtonStyleButton)));
          expect(b.height, greaterThanOrEqualTo(_minTarget));
          expect(b.width, greaterThanOrEqualTo(_minTarget));
        }
        // Thumb-reachable: the sheet sits on the bottom edge of the screen.
        final screen = tester.view.physicalSize;
        expect(tester.getRect(_rows.last).bottom, lessThan(screen.height));
        expect(tester.getRect(_rows.first).top,
            greaterThan(screen.height * 0.25));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('a tap anywhere on a row, or on its switch, makes the '
        'existing per-channel call', (tester) async {
      final rig = await _pump(tester,
          names: _three,
          power: {0: true, 1: false, 2: true},
          layout: ChannelPowerLayout.sheet);
      await tester.tap(button);
      await tester.pumpAndSettle();

      final row = find.ancestor(
          of: find.descendant(of: _sheet, matching: find.text('Channel 2')),
          matching: _rows);
      expect(_stateOf(tester, row), 'Off');

      // The far left of the row, nowhere near the switch.
      await tester.tapAt(tester.getRect(row).centerLeft + const Offset(6, 0));
      await tester.pumpAndSettle();
      expect(rig.device.calls, [(1, true)]);
      expect(_stateOf(tester, row), 'On');

      // The switch itself.
      await tester
          .tap(find.descendant(of: row, matching: find.byType(Switch)));
      await tester.pumpAndSettle();
      expect(rig.device.calls, [(1, true), (1, false)]);
      expect(_stateOf(tester, row), 'Off');

      // The control under the sheet has kept up.
      Navigator.of(tester.element(_sheet)).pop();
      await tester.pumpAndSettle();
      expect(find.text('2 of 3 on'), findsOneWidget);
    });

    testWidgets('"All off" is the per-channel OFF for each lit channel, in '
        'order, and nothing else', (tester) async {
      final rig = await _pump(tester,
          names: _three,
          power: {0: true, 1: false, 2: true},
          layout: ChannelPowerLayout.sheet);
      await tester.tap(button);
      await tester.pumpAndSettle();

      await tester.tap(find.text('All off'));
      await tester.pumpAndSettle();

      expect(rig.device.calls, [(0, false), (2, false)]);
      expect(rig.repo.applied, isEmpty, reason: 'no payload of its own');
      for (final e in _rows.evaluate()) {
        expect((e.widget as ChannelPowerSwitchRow).on, isFalse);
      }
    });

    testWidgets('"All on" is the bar\'s existing "All Channels On" and '
        'nothing else', (tester) async {
      final rig = await _pump(tester,
          names: _three,
          power: {0: true, 1: false, 2: false},
          layout: ChannelPowerLayout.sheet);
      await tester.tap(button);
      await tester.pumpAndSettle();

      await tester.tap(find.text('All on'));
      await tester.pumpAndSettle();

      expect(rig.device.calls, isEmpty);
      expect(rig.repo.applied.single, buildAllChannelsOnPayload([0, 1, 2]));
      for (final e in _rows.evaluate()) {
        expect((e.widget as ChannelPowerSwitchRow).on, isTrue);
      }
    });

    testWidgets('a refused change goes back and says why inside the sheet',
        (tester) async {
      final rig = await _pump(tester,
          names: _three,
          power: {0: true, 1: false, 2: true},
          layout: ChannelPowerLayout.sheet);
      await tester.tap(button);
      await tester.pumpAndSettle();
      rig.device.reachable = false;

      final row = find.ancestor(
          of: find.descendant(of: _sheet, matching: find.text('Channel 2')),
          matching: _rows);
      await tester.tap(row);
      await _settle(tester);

      expect(rig.device.calls, [(1, true)]);
      expect(_rows, findsNWidgets(3));
      expect(_stateOf(tester, row), 'Off');
      expect(find.descendant(of: _sheet, matching: find.text(_refused)),
          findsOneWidget);
    });

    testWidgets('a screen reader hears each row as a switch with the '
        "channel's name", (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(tester,
          names: _three,
          power: {0: true, 1: false, 2: true},
          layout: ChannelPowerLayout.sheet);

      expect(
        tester.getSemantics(button),
        isSemantics(
          label: 'Channels, 2 of 3 on',
          isButton: true,
          hasTapAction: true,
        ),
      );

      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(_rows.at(0)),
        isSemantics(
          label: 'Channel 1',
          hasToggledState: true,
          isToggled: true,
          hasTapAction: true,
        ),
      );
      expect(
        tester.getSemantics(_rows.at(1)),
        isSemantics(
          label: 'Channel 2',
          hasToggledState: true,
          isToggled: false,
          hasTapAction: true,
        ),
      );
      handle.dispose();
    });
  });
}
