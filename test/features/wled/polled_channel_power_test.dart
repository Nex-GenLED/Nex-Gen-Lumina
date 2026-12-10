// #165 (off-channel half): polledChannelPowerProvider — the per-channel power
// the last trusted poll read, published by the REAL WledNotifier for the Home
// hero to draw a switched-off channel dark.
//
// DISPLAY ONLY: publishing sends nothing, no send path reads it, and a fault
// publishing it leaves the poll parse untouched. It holds the last trusted
// read through polls a write may have raced (so a brightness drag never
// flashes an off channel lit), except that such a poll may LIGHT a channel it
// reports lit, never darken one, goes UNKNOWN (null = today's picture) on a
// master-off or unreadable read, and resets on a change of controller but not
// on the #112 churn that hands back a fresh repository for the same one.
//
// Every rig test runs the real notifier against a recording controller, with
// fake time (testWidgets) and an injected clock. Rig copied from
// test/features/wled/master_power_relight_test.dart.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/features/demo/demo_wled_repository.dart';
import 'package:nexgen_command/features/neighborhood/neighborhood_providers.dart';
import 'package:nexgen_command/features/wled/channel_power_payload.dart';
import 'package:nexgen_command/features/wled/controller_defaults_healer.dart'
    show controllerDefaultsHealerProvider, ControllerHealReport;
import 'package:nexgen_command/features/wled/wled_providers.dart';
import 'package:nexgen_command/features/wled/wled_repository.dart';
import 'package:nexgen_command/features/wled/wled_service.dart';
import 'package:nexgen_command/features/wled/zone_providers.dart';
import 'package:nexgen_command/services/connectivity_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/recording_wled_repository.dart';

const _threeChannels = [
  DeviceChannel(id: 0, name: 'Channel 1', start: 0, stop: 100, gpioPin: 2),
  DeviceChannel(id: 1, name: 'Channel 2', start: 100, stop: 200, gpioPin: 4),
  DeviceChannel(id: 2, name: 'Channel 3', start: 200, stop: 300, gpioPin: 5),
];

/// `/json/state` as the device answers it: master + one segment per channel.
/// A null in [channelsOn] is a segment with no readable `on`.
Map<String, dynamic> _live({
  bool master = true,
  required List<bool?> channelsOn,
  int bri = 128,
}) =>
    <String, dynamic>{
      'on': master,
      'bri': bri,
      'ps': -1,
      'seg': [
        for (var i = 0; i < channelsOn.length; i++)
          <String, dynamic>{
            'id': i,
            'start': _threeChannels[i].start,
            'stop': _threeChannels[i].stop,
            if (channelsOn[i] != null) 'on': channelsOn[i],
            'fx': 0,
            'sx': 128,
            'ix': 128,
            'pal': 0,
            'col': [
              [0, 0, 255, 0],
              [0, 0, 0, 0],
              [0, 0, 0, 0],
            ],
          },
      ],
    };

/// An injected clock the test moves by hand.
class _Clock {
  _Clock(this.now);
  DateTime now;
  DateTime call() => now;
}

/// Lets a test swap the repository the way a change of controller does.
final _repoSwitch = StateProvider<WledRepository?>((ref) => null);

/// A LAN controller at [address] that answers [live] and sends nothing. Two
/// instances at one address are what the #112 connectivity and profile churn
/// hands back: a fresh service for the same controller.
class _LanController extends WledService {
  _LanController(this.live, {String address = 'http://192.0.2.10'})
      : super(address);

  final Map<String, dynamic> live;

  @override
  Future<Map<String, dynamic>?> getState() async => live;

  @override
  Future<bool> supportsRgbw() async => false;
}

class _Rig {
  _Rig(this.container, this.repo);
  final ProviderContainer container;
  final RecordingWledRepository repo;

  WledNotifier get notifier => container.read(wledStateProvider.notifier);
  Map<int, bool>? get shown => container.read(polledChannelPowerProvider);
}

/// A recording controller whose next read, once [holdNextRead] arms it,
/// waits for the returned completer and then answers what [state] holds at
/// that moment: a poll that is out while a write lands.
class _GatedController extends RecordingWledRepository {
  _GatedController({super.state});

  Completer<void>? _armed;

  Completer<void> holdNextRead() => _armed = Completer<void>();

  @override
  Future<Map<String, dynamic>?> getState() async {
    final gate = _armed;
    _armed = null;
    if (gate != null) await gate.future;
    return super.getState();
  }
}

/// Builds the real notifier, lets its cold-start poll land, and returns the
/// rig. The caller MUST call [_finish] at the end of the test body.
Future<_Rig> _start(
  WidgetTester tester, {
  required Map<String, dynamic>? live,
  List<Override> extra = const [],
  WledRepository? initial,
}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final repo = RecordingWledRepository(state: live);
  final clock = _Clock(DateTime.utc(2026, 1, 15, 12));
  final container = ProviderContainer(overrides: [
    _repoSwitch.overrideWith((ref) => initial ?? repo),
    wledRepositoryProvider.overrideWith((ref) => ref.watch(_repoSwitch)),
    wledConnectivityStatusProvider.overrideWith(
      (ref) => Stream<ConnectivityStatus>.value(ConnectivityStatus.local),
    ),
    wledNotifierClockProvider.overrideWithValue(clock.call),
    controllerDefaultsHealerProvider.overrideWithValue(
        () async => ControllerHealReport()..reachable = false),
    participatingChannelIdsProvider.overrideWithValue(null),
    userSyncStatusProvider.overrideWith((ref) => const UserSyncStatus()),
    deviceChannelsProvider.overrideWithValue(_threeChannels),
    ...extra,
  ]);
  container.listen(wledConnectivityStatusProvider, (_, __) {});
  container.listen(displayChannelsProvider, (_, __) {});
  // Building the notifier fires its cold-start poll.
  container.listen(wledStateProvider, (_, __) {});
  // Zero-duration pumps drain microtasks only: the cold poll lands, no poll
  // TIMER fires.
  await tester.pump();
  await tester.pump();
  return _Rig(container, repo);
}

/// Runs [action] to completion in fake time.
Future<void> _run(WidgetTester tester, Future<void> Function() action) async {
  var done = false;
  Object? error;
  StackTrace? trace;
  action().then<void>((_) {
    done = true;
  }, onError: (Object e, StackTrace s) {
    error = e;
    trace = s;
    done = true;
  });
  for (var i = 0; i < 10 && !done; i++) {
    await tester.pump(const Duration(milliseconds: 500));
  }
  if (error != null) Error.throwWithStackTrace(error!, trace!);
  expect(done, isTrue, reason: 'the action did not finish in fake time');
}

Future<void> _finish(WidgetTester tester, _Rig rig) async {
  await tester.pump(const Duration(milliseconds: 1));
  rig.container.dispose();
  await tester.pump(const Duration(milliseconds: 1));
}

const _ch1Off = {0: true, 1: false, 2: true};
const _allOn = {0: true, 1: true, 2: true};

void main() {
  group('publishing', () {
    testWidgets('the cold poll publishes what the device reports, and sends '
        'nothing', (tester) async {
      final rig =
          await _start(tester, live: _live(channelsOn: const [true, false, true]));
      expect(rig.shown, _ch1Off);
      expect(rig.repo.applied, isEmpty);
      expect(rig.repo.setStates, isEmpty);
      await _finish(tester, rig);
    });

    testWidgets('a master-off read publishes unknown', (tester) async {
      final rig =
          await _start(tester, live: _live(channelsOn: const [true, false, true]));
      expect(rig.shown, _ch1Off);
      rig.notifier.applyStateDataForTest(
          _live(master: false, channelsOn: const [false, false, false]));
      expect(rig.shown, isNull);
      await _finish(tester, rig);
    });

    testWidgets('a segment without a readable on publishes unknown',
        (tester) async {
      final rig =
          await _start(tester, live: _live(channelsOn: const [true, false, true]));
      rig.notifier
          .applyStateDataForTest(_live(channelsOn: const [true, null, true]));
      expect(rig.shown, isNull);
      await _finish(tester, rig);
    });
  });

  group('holding through polls a write may have raced', () {
    testWidgets('inside the apply window a read cannot darken a channel; '
        'after it the next read replaces the map', (tester) async {
      final rig =
          await _start(tester, live: _live(channelsOn: const [true, false, true]));
      rig.notifier.applyLocalPreview(
          colors: const [Color(0xFFFF0000)], effectId: 0);
      expect(rig.shown, _ch1Off, reason: 'an apply sends; it does not read');

      rig.notifier
          .applyStateDataForTest(_live(channelsOn: const [true, false, false]));
      expect(rig.shown, _ch1Off, reason: 'a poll inside the window may have '
          'read the device before the apply landed, so it cannot switch '
          'channel 3 dark');

      rig.notifier.debugSetLastLocalApplyAtForTest(null);
      rig.notifier
          .applyStateDataForTest(_live(channelsOn: const [true, false, false]));
      expect(rig.shown, {0: true, 1: false, 2: false});
      await _finish(tester, rig);
    });

    testWidgets('inside the apply window a read that shows a dark channel lit '
        'lights it at once (a pattern applied to every channel)',
        (tester) async {
      final rig =
          await _start(tester, live: _live(channelsOn: const [true, false, true]));
      rig.notifier.applyLocalPreview(
          colors: const [Color(0xFFFF0000)], effectId: 0);
      rig.notifier
          .applyStateDataForTest(_live(channelsOn: const [true, true, true]));
      expect(rig.shown, _allOn, reason: 'not 3.5 s or more later, at the '
          'first trusted poll after the window');
      await _finish(tester, rig);
    });

    testWidgets('a raced read lights only what it shows lit; every other '
        'channel keeps the held read', (tester) async {
      final rig = await _start(tester,
          live: _live(channelsOn: const [true, false, false]));
      expect(rig.shown, {0: true, 1: false, 2: false});
      rig.notifier.applyLocalPreview(
          colors: const [Color(0xFFFF0000)], effectId: 0);
      rig.notifier
          .applyStateDataForTest(_live(channelsOn: const [false, true, false]));
      expect(rig.shown, {0: true, 1: true, 2: false},
          reason: 'channel 2 lit; channel 1 not darkened; channel 3 still '
              'dark');
      await _finish(tester, rig);
    });

    testWidgets('a raced master-off or unreadable read changes nothing',
        (tester) async {
      final rig =
          await _start(tester, live: _live(channelsOn: const [true, false, true]));
      rig.notifier.applyLocalPreview(
          colors: const [Color(0xFFFF0000)], effectId: 0);
      rig.notifier.applyStateDataForTest(
          _live(master: false, channelsOn: const [true, true, true]));
      expect(rig.shown, _ch1Off, reason: 'master off: nothing is lit');
      rig.notifier
          .applyStateDataForTest(_live(channelsOn: const [true, null, true]));
      expect(rig.shown, _ch1Off, reason: 'channel 2 unreadable');
      await _finish(tester, rig);
    });

    testWidgets('a poll that was out while a channel was switched back on '
        'lights it when it lands', (tester) async {
      final ctl =
          _GatedController(state: _live(channelsOn: const [true, false, true]));
      final rig = await _start(tester, live: null, initial: ctl);
      expect(rig.shown, _ch1Off);

      // The poll goes out BEFORE the chip's write, so it is not trusted.
      final gate = ctl.holdNextRead();
      unawaited(rig.notifier.debugPollOnce());
      await tester.pump();
      await _run(tester,
          () => rig.notifier.setChannelPower(1, true, isManualChange: false));
      expect(ctl.applied, isNotEmpty, reason: 'the ON was sent');
      expect(rig.shown, _ch1Off, reason: 'the write itself publishes nothing');

      // The device after the ON; then the poll that was out lands.
      ctl.state = _live(channelsOn: const [true, true, true]);
      final reads = ctl.getStateCalls;
      gate.complete();
      await tester.pump();
      await tester.pump();
      // The raced poll counts its read only once the gate opens.
      expect(ctl.getStateCalls, reads + 1,
          reason: 'no other read landed: the raced poll did this');
      expect(rig.shown, _allOn);
      await _finish(tester, rig);
    });

    testWidgets('a write never clears it (a brightness drag cannot flash an '
        'off channel lit)', (tester) async {
      final rig =
          await _start(tester, live: _live(channelsOn: const [true, false, true]));
      final seen = <Map<int, bool>?>[];
      rig.container.listen<Map<int, bool>?>(
          polledChannelPowerProvider, (_, next) => seen.add(next));
      await _run(tester,
          () => rig.notifier.setBrightness(90, isManualChange: false));
      expect(rig.repo.writeCount, greaterThan(0), reason: 'the drag was sent');
      expect(seen, isNot(contains(null)));
      expect(rig.shown, _ch1Off);
      await _finish(tester, rig);
    });
  });

  group('a change of controller', () {
    testWidgets('another controller resets it; its first poll publishes',
        (tester) async {
      final rig =
          await _start(tester, live: _live(channelsOn: const [true, false, true]));
      expect(rig.shown, _ch1Off);

      final other =
          RecordingWledRepository(state: _live(channelsOn: const [true, true, true]));
      rig.container.read(_repoSwitch.notifier).state = other;
      // The repository listener runs on the next read; the reset is one
      // microtask later.
      rig.container.read(wledRepositoryProvider);
      await tester.pump();
      expect(rig.shown, isNull, reason: 'unknown until the new controller '
          'answers');

      await _run(tester, rig.notifier.debugPollOnce);
      expect(rig.shown, _allOn);
      await _finish(tester, rig);
    });

    test('the endpoint key: same address = same controller', () {
      expect(polledChannelPowerEndpoint(WledService('http://192.0.2.10')),
          polledChannelPowerEndpoint(WledService('http://192.0.2.10')));
      expect(polledChannelPowerEndpoint(WledService('http://192.0.2.10')),
          isNot(polledChannelPowerEndpoint(WledService('http://192.0.2.11'))));
      expect(polledChannelPowerEndpoint(WledService('http://192.0.2.10')),
          isNot(polledChannelPowerEndpoint(null)));
      expect(polledChannelPowerEndpoint(null), isNull);
      // Any other repository compares by instance.
      final demo = DemoWledRepository();
      expect(polledChannelPowerEndpoint(demo), same(demo));
      expect(polledChannelPowerEndpoint(DemoWledRepository()),
          isNot(polledChannelPowerEndpoint(DemoWledRepository())));
    });

    testWidgets(
        'a connectivity re-emission (fresh repository, same address) keeps '
        'the hero map (#112)', (tester) async {
      // Driven through the REAL notifier's repository listener: a listener
      // that compared repositories by instance would reset the map here, and
      // the off channel would flash lit on every churn (every 30 s or 120 s).
      final live = _live(channelsOn: const [true, false, true]);
      final rig =
          await _start(tester, live: live, initial: _LanController(live));
      expect(rig.shown, _ch1Off);

      final fresh = _LanController(live);
      rig.container.read(_repoSwitch.notifier).state = fresh;
      expect(rig.container.read(wledRepositoryProvider), same(fresh),
          reason: 'the re-emission happened');
      await tester.pump();
      await tester.pump();
      expect(rig.shown, _ch1Off,
          reason: 'same controller: the hero keeps what it shows');
      await _finish(tester, rig);
    });

    testWidgets('a fresh service at another address resets it',
        (tester) async {
      // The control for the test above: the same listener, a different key.
      final live = _live(channelsOn: const [true, false, true]);
      final rig =
          await _start(tester, live: live, initial: _LanController(live));
      expect(rig.shown, _ch1Off);

      rig.container.read(_repoSwitch.notifier).state =
          _LanController(live, address: 'http://192.0.2.11');
      rig.container.read(wledRepositoryProvider);
      await tester.pump();
      expect(rig.shown, isNull,
          reason: 'unknown until the new controller answers');
      await _finish(tester, rig);
    });
  });

  group('safety', () {
    testWidgets('a fault publishing it leaves the poll parse untouched',
        (tester) async {
      final rig = await _start(
        tester,
        live: _live(channelsOn: const [true, false, true]),
        extra: [
          polledChannelPowerProvider.overrideWith(
              (ref) => throw StateError('display store unavailable')),
        ],
      );
      rig.notifier.applyStateDataForTest(
          _live(channelsOn: const [true, false, true], bri: 77));
      expect(rig.container.read(wledStateProvider).brightness, 77);
      expect(rig.container.read(wledStateFreshProvider), isTrue);
      await _finish(tester, rig);
    });

    test("the reviewer's demo controller reports no per-channel power, so "
        "its hero is unchanged", () async {
      final state = await DemoWledRepository().getState();
      expect(state, isNotNull);
      expect(channelPowerFromState(state!), isNull);
    });
  });

  group('display only (#165)', () {
    List<String> libFiles() => Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .map((f) => f.path.replaceAll(r'\', '/'))
        .where((p) => p.endsWith('.dart'))
        .toList()
      ..sort();

    test('only the notifier and the Home hero name the provider', () {
      final users = [
        for (final f in libFiles())
          if (File(f).readAsStringSync().contains('polledChannelPowerProvider'))
            f,
      ];
      expect(users, [
        'lib/features/dashboard/wled_dashboard_page.dart',
        'lib/features/wled/wled_providers.dart',
      ]);
    });

    test('the notifier never reads it back: its one use in code is a write',
        () {
      final src =
          File('lib/features/wled/wled_providers.dart').readAsStringSync();
      // Code only; comments may name it. Anything else that names the
      // provider in this file (a watch, a read, a `.notifier).state` read, a
      // second writer) fails here.
      final code = [
        for (final line in src.split('\n'))
          if (!line.trimLeft().startsWith('//')) line,
      ].join('\n');
      final uses = [
        for (final m in RegExp(r'polledChannelPowerProvider[^\n]*')
            .allMatches(code))
          m[0]!.trim(),
      ];
      expect(uses, [
        'polledChannelPowerProvider.notifier).state = next;',
        'polledChannelPowerProvider =',
      ]);
    });

    test('the hero only watches it, never writes it', () {
      final src = File('lib/features/dashboard/wled_dashboard_page.dart')
          .readAsStringSync();
      expect(src, contains('ref.watch(polledChannelPowerProvider)'));
      expect(src, isNot(contains('polledChannelPowerProvider.notifier')));
    });
  });
}
