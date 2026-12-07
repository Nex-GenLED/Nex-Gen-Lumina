// Whole-house power and brightness.
//
// A home with two controllers used to behave like two homes: the Home power
// circle reached the second controller with a bare master ON (so it stayed
// dark after a timed OFF), the brightness slider and the voice shortcuts
// reached only the selected one, and a controller added after the install was
// in nobody's list. These lock the one shared action all three now call.
//
// Real `WledNotifier` write path (a seeded notifier that does not poll), one
// recording fake per controller, real time: every write settles in 150 ms.

import 'dart:async';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/features/dashboard/wled_dashboard_page.dart';
import 'package:nexgen_command/features/discovery/device_discovery.dart';
import 'package:nexgen_command/features/installer/installer_access_providers.dart';
import 'package:nexgen_command/features/neighborhood/neighborhood_providers.dart';
import 'package:nexgen_command/features/site/controllers_providers.dart';
import 'package:nexgen_command/features/site/site_models.dart';
import 'package:nexgen_command/features/site/site_providers.dart';
import 'package:nexgen_command/features/voice/deep_link_service.dart';
import 'package:nexgen_command/features/voice/siri_shortcut_service.dart'
    show SiriActivityTypes;
import 'package:nexgen_command/features/voice/voice_providers.dart';
import 'package:nexgen_command/features/wled/cloud_relay_repository.dart';
import 'package:nexgen_command/features/wled/ddp_service.dart';
import 'package:nexgen_command/features/wled/device_identity.dart';
import 'package:nexgen_command/features/wled/wled_providers.dart';
import 'package:nexgen_command/features/wled/wled_repository.dart';
import 'package:nexgen_command/features/wled/zone_providers.dart';
import 'package:nexgen_command/services/connectivity_service.dart';
import 'package:nexgen_command/shared/house_controllers.dart';
import 'package:nexgen_command/shared/house_power.dart';
import 'package:nexgen_command/shared/write_result.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/home_dashboard_harness.dart'
    show
        SeededWledNotifier,
        homeDashboardOverrides,
        kHomeLitState,
        unmountHome;
import '../helpers/recording_wled_repository.dart';
import '../helpers/text_scale_harness.dart';

// Documentation addresses and plain record ids — no real device.
const _front = ControllerInfo(id: 'front', ip: '192.0.2.10', name: 'Front');
const _back = ControllerInfo(id: 'back', ip: '192.0.2.11', name: 'Back');
const _shed = ControllerInfo(id: 'shed', ip: '192.0.2.12', name: 'Shed');

const _uid = 'customer-c';

/// The SELECTED controller's channels. The other controllers have their own.
const _channels = [
  DeviceChannel(id: 0, name: 'Channel 1', start: 0, stop: 100, gpioPin: 2),
  DeviceChannel(id: 1, name: 'Channel 2', start: 100, stop: 200, gpioPin: 14),
];

const _unreachable = "Couldn't reach your lights — check your connection";

/// `/json/state` as a controller answers it, with one segment per entry of
/// [segments] (segment id → lit).
Map<String, dynamic> _live({
  required bool master,
  required Map<int, bool> segments,
}) =>
    <String, dynamic>{
      'on': master,
      'bri': 128,
      'seg': [
        for (final s in segments.entries)
          <String, dynamic>{'id': s.key, 'on': s.value, 'fx': 0},
      ],
    };

/// What a timed OFF leaves behind: master off and every channel off.
Map<String, dynamic> _afterTimedOff(List<int> ids) =>
    _live(master: false, segments: {for (final id in ids) id: false});

/// A controller reached through the relay. Only the three calls the house
/// action can make are answered; nothing touches the store.
class _RelayController extends CloudRelayRepository {
  _RelayController({this.live})
      : super(
          userId: _uid,
          controllerId: 'back',
          controllerIp: '192.0.2.11',
          webhookUrl: '',
          firestore: FakeFirebaseFirestore(),
        );

  final Map<String, dynamic>? live;
  final List<Map<String, dynamic>> setStates = [];
  final List<Map<String, dynamic>> applied = [];
  int getStateCalls = 0;

  @override
  Future<bool> setState({
    bool? on,
    int? brightness,
    int? speed,
    Color? color,
    int? white,
    bool? forceRgbwZeroWhite,
  }) async {
    setStates.add({
      if (on != null) 'on': on,
      if (brightness != null) 'brightness': brightness,
    });
    return true;
  }

  @override
  Future<bool> applyJson(Map<String, dynamic> payload) async {
    applied.add(payload);
    return true;
  }

  @override
  Future<Map<String, dynamic>?> getState() async {
    getStateCalls++;
    return live;
  }
}

/// A controller whose "which channels are lit" answer the test releases by
/// hand (or never).
class _SlowReadController extends RecordingWledRepository {
  final Completer<Map<String, dynamic>?> read = Completer();

  @override
  Future<Map<String, dynamic>?> getState() {
    getStateCalls++;
    return read.future;
  }
}

/// A controller whose FIRST write the test answers by hand; every later write
/// answers at once.
class _SlowFirstWriteController extends RecordingWledRepository {
  final Completer<void> answer = Completer();

  @override
  Future<bool> applyJson(Map<String, dynamic> payload) async {
    final first = applied.isEmpty;
    final ok = await super.applyJson(payload);
    if (first) await answer.future;
    return ok;
  }
}

class _ThrowingReadController extends RecordingWledRepository {
  @override
  Future<Map<String, dynamic>?> getState() async {
    getStateCalls++;
    throw StateError('read failed');
  }
}

/// Fails its first write, takes every later one.
class _FailsOnceController extends RecordingWledRepository {
  @override
  Future<bool> setState({
    bool? on,
    int? brightness,
    int? speed,
    Color? color,
    int? white,
    bool? forceRgbwZeroWhite,
  }) async {
    final first = setStates.isEmpty;
    await super.setState(on: on, brightness: brightness);
    return !first;
  }
}

/// Refuses every write the way the identity guard does: it parks its sentence
/// in the shared slot and returns false.
class _RefusingController extends RecordingWledRepository {
  @override
  Future<bool> setState({
    bool? on,
    int? brightness,
    int? speed,
    Color? color,
    int? white,
    bool? forceRgbwZeroWhite,
  }) async {
    await super.setState(on: on, brightness: brightness);
    recordIdentityRefusal(WledDeviceMismatchException(
      baseUrl: 'http://192.0.2.11',
      expectedControllerId: 'back',
      reportedMac: 'aabbccddee01',
    ));
    return false;
  }
}

/// A controller whose FIRST `setState` the test answers by hand; every later
/// one answers at once. Stands in for a controller that has stopped
/// answering: its write holds a whole-house brightness round open.
class _SlowFirstSetStateController extends RecordingWledRepository {
  final Completer<void> answer = Completer();

  @override
  Future<bool> setState({
    bool? on,
    int? brightness,
    int? speed,
    Color? color,
    int? white,
    bool? forceRgbwZeroWhite,
  }) async {
    final first = setStates.isEmpty;
    final ok = await super.setState(
      on: on,
      brightness: brightness,
      speed: speed,
      color: color,
      white: white,
      forceRgbwZeroWhite: forceRgbwZeroWhite,
    );
    if (first) await answer.future;
    return ok;
  }
}

final _refProvider = Provider<Ref>((ref) => ref);

InstallationHouseFacts _facts({
  Set<String> linked = const {},
  Set<String> installed = const {},
}) =>
    InstallationHouseFacts(
        uid: _uid, linkedIds: linked, installedIds: installed);

/// A home with [controllers], the first one selected unless [selectedIp] says
/// otherwise, and one repository per address ([repos]; null = no way to reach
/// that controller right now).
Future<ProviderContainer> _house({
  required List<ControllerInfo> controllers,
  required Map<String, WledRepository?> repos,
  String? selectedIp = '192.0.2.10',
  Set<String> linked = const {},
  SiteMode mode = SiteMode.residential,
  InstallationHouseFacts? facts,
  bool? fanOut,
  bool selectedOn = true,
  List<Override> extra = const [],
}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  clearIdentityRefusal();
  final c = ProviderContainer(overrides: [
    controllersStreamProvider.overrideWith((ref) => Stream.value(controllers)),
    controllerRepositoryProvider
        .overrideWith((ref, target) => repos[target.ip]),
    // The selected controller as the notifier sees it.
    wledRepositoryProvider.overrideWith((ref) => repos[selectedIp]),
    wledStateProvider.overrideWith(
        () => SeededWledNotifier(kHomeLitState.copyWith(isOn: selectedOn))),
    wledConnectivityStatusProvider.overrideWith(
        (ref) => Stream<ConnectivityStatus>.value(ConnectivityStatus.local)),
    deviceChannelsProvider.overrideWithValue(_channels),
    deviceHardwareConfigProvider.overrideWith((ref) async => null),
    participatingChannelIdsProvider.overrideWithValue(null),
    userSyncStatusProvider.overrideWith((ref) => const UserSyncStatus()),
    selectedDeviceIpProvider.overrideWith((ref) => selectedIp),
    effectiveUserUidProvider.overrideWith((ref) => _uid),
    if (fanOut != null) wholeHouseFanOutProvider.overrideWithValue(fanOut),
    ...extra,
  ]);
  addTearDown(c.dispose);
  c.read(siteModeProvider.notifier).state = mode;
  c.read(linkedControllersProvider.notifier).setAll(linked);
  c.read(installationHouseFactsProvider.notifier).state = facts;
  await c.read(controllersStreamProvider.future);
  await c.read(wledConnectivityStatusProvider.future);
  return c;
}

/// Every failure message the dashboard would have shown, in order.
List<String> _watchFailures(ProviderContainer c) {
  final seen = <String>[];
  c.listen<WledCommandFailure?>(wledCommandFailureProvider, (_, next) {
    if (next != null) seen.add(next.message);
  });
  return seen;
}

/// Lets the notifier finish a brightness value it replays on its own (it is
/// not awaited by anyone) before the test's container goes away.
Future<void> _letReplaySettle() =>
    Future<void>.delayed(const Duration(milliseconds: 400));

Future<void> _until(bool Function() done, {String? what}) async {
  final end = DateTime.now().add(const Duration(seconds: 5));
  while (!done()) {
    if (DateTime.now().isAfter(end)) fail('timed out waiting for $what');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// The real Home screen over a two-controller house, Front selected and lit.
Future<ProviderContainer> _pumpHome(
  WidgetTester tester, {
  required WledRepository front,
  required WledRepository? back,
}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  clearIdentityRefusal();
  final c = ProviderContainer(overrides: [
    ...homeDashboardOverrides(repo: front, controllers: const [_front, _back]),
    selectedDeviceIpProvider.overrideWith((ref) => _front.ip),
    controllerRepositoryProvider
        .overrideWith((ref, target) => target.ip == _front.ip ? front : back),
  ]);
  tester.view.physicalSize = const Size(390, 1800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await c.read(wledConnectivityStatusProvider.future);
  await tester.pumpWidget(UncontrolledProviderScope(
    container: c,
    child: const MaterialApp(home: WledDashboardPage()),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  return c;
}

/// The write path waits on timers; this lets a tap run to its end.
Future<void> _settleHome(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Home's timers and the container must be gone before the test body ends.
Future<void> _closeHome(WidgetTester tester, ProviderContainer c) async {
  await unmountHome(tester);
  await tester.pump(const Duration(milliseconds: 1));
  c.dispose();
  await tester.pump(const Duration(milliseconds: 1));
}

/// Shows [message] the way Home shows a failed command.
class _FailureSnackBar extends StatefulWidget {
  const _FailureSnackBar(this.message);
  final String message;

  @override
  State<_FailureSnackBar> createState() => _FailureSnackBarState();
}

class _FailureSnackBarState extends State<_FailureSnackBar> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(widget.message),
          backgroundColor: Colors.orange.shade800,
          duration: const Duration(seconds: 3),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => const Scaffold(body: SizedBox.expand());
}

void main() {
  group('on the Home screen', () {
    testWidgets('the power circle reaches both controllers', (tester) async {
      final front = RecordingWledRepository();
      final back = RecordingWledRepository();
      final c = await _pumpHome(tester, front: front, back: back);

      expect(find.byIcon(Icons.power_settings_new), findsOneWidget);
      await tester.tap(find.byIcon(Icons.power_settings_new));
      await _settleHome(tester);

      // Home starts lit, so the tap is an OFF.
      expect(front.applied, [
        {'on': false},
      ]);
      expect(back.setStates, [
        {'on': false},
      ]);
      expect(c.read(wledCommandFailureProvider), isNull);
      await _closeHome(tester, c);
    });

    testWidgets(
        'the power circle says which controller it could not reach, once',
        (tester) async {
      final front = RecordingWledRepository();
      final back = RecordingWledRepository(succeed: false);
      final c = await _pumpHome(tester, front: front, back: back);

      await tester.tap(find.byIcon(Icons.power_settings_new));
      await _settleHome(tester);

      expect(
        find.text("1 of 2 controllers reached. Couldn't reach Back."),
        findsOneWidget,
      );
      expect(find.byType(SnackBar), findsOneWidget);
      // Let the message time out before the screen goes.
      await tester.pump(const Duration(seconds: 4));
      await _closeHome(tester, c);
    });

    testWidgets(
        'letting go of the brightness slider sends the value to both '
        'controllers', (tester) async {
      final front = RecordingWledRepository();
      final back = RecordingWledRepository();
      final c = await _pumpHome(tester, front: front, back: back);

      expect(find.byType(Slider), findsOneWidget);
      await tester.drag(find.byType(Slider), const Offset(60, 0));
      await _settleHome(tester);

      expect(front.applied, hasLength(1));
      final sent = front.applied.single;
      expect(sent['on'], isTrue);
      expect(sent['bri'], isA<int>());
      expect(sent['bri'], isNot(kHomeLitState.brightness));
      expect(back.setStates, [
        {'on': true, 'brightness': sent['bri']},
      ]);
      await _closeHome(tester, c);
    });

    testWidgets('the longest sentence fits at large text', (tester) async {
      await expectNoTextScaleDefectsAcrossMatrix(
        tester,
        _FailureSnackBar(describeHouseReach(
          reached: 1,
          total: 4,
          missedNames: const ['Back Patio', 'Detached Garage', null],
        )),
        host: TextScaleHost.screen,
        settle: const Duration(milliseconds: 900),
        frames: 6,
      );
      expect(find.byType(SnackBar), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  group('describeHouseReach', () {
    test('names the one controller that was missed', () {
      expect(
        describeHouseReach(reached: 1, total: 2, missedNames: const ['Back']),
        "1 of 2 controllers reached. Couldn't reach Back.",
      );
    });

    test('names two, and three', () {
      expect(
        describeHouseReach(
            reached: 1, total: 3, missedNames: const ['Back', 'Shed']),
        "1 of 3 controllers reached. Couldn't reach Back and Shed.",
      );
      expect(
        describeHouseReach(
            reached: 1,
            total: 4,
            missedNames: const ['Back', 'Shed', 'Porch']),
        "1 of 4 controllers reached. Couldn't reach Back, Shed and Porch.",
      );
    });

    test('a controller with no name is "another controller"', () {
      expect(
        describeHouseReach(reached: 1, total: 2, missedNames: const [null]),
        "1 of 2 controllers reached. Couldn't reach another controller.",
      );
      expect(
        describeHouseReach(reached: 1, total: 2, missedNames: const ['  ']),
        "1 of 2 controllers reached. Couldn't reach another controller.",
      );
    });

    test('named and unnamed together', () {
      expect(
        describeHouseReach(
            reached: 1, total: 3, missedNames: const ['Back', null]),
        "1 of 3 controllers reached. Couldn't reach Back and 1 other "
        'controller.',
      );
      expect(
        describeHouseReach(
            reached: 1, total: 3, missedNames: const [null, null]),
        "1 of 3 controllers reached. Couldn't reach 2 other controllers.",
      );
    });
  });

  group('two controllers, both reached', () {
    test('OFF: the selected one through the notifier, the other master off',
        () async {
      final front = RecordingWledRepository();
      final back = RecordingWledRepository(state: _afterTimedOff([0, 1]));
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
      );
      final failures = _watchFailures(c);

      final result = await setHousePower(c.read, false);

      expect(result.ok, isTrue);
      expect(front.applied, [
        {'on': false},
      ]);
      expect(front.setStates, isEmpty);
      expect(back.setStates, [
        {'on': false},
      ]);
      expect(back.applied, isEmpty);
      expect(back.getStateCalls, 0, reason: 'OFF needs no read');
      expect(failures, isEmpty);
      expect(c.read(wledStateProvider).isOn, isFalse);
    });

    test(
        'ON after a timed OFF (every channel off): the other controller is '
        'sent an ON that names each of ITS OWN channels', () async {
      final front = RecordingWledRepository();
      // Not the selected controller's channel ids (0 and 1).
      final back = RecordingWledRepository(state: _afterTimedOff([0, 3, 5]));
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
        selectedOn: false,
      );

      final result = await setHousePower(c.read, true);

      expect(result.ok, isTrue);
      expect(back.getStateCalls, 1);
      expect(back.setStates, isEmpty);
      expect(back.applied, [
        {
          'on': true,
          'seg': [
            {'id': 0, 'on': true},
            {'id': 3, 'on': true},
            {'id': 5, 'on': true},
          ],
        },
      ]);
      for (final seg in back.applied.single['seg'] as List) {
        expect((seg as Map)['id'], isA<int>(),
            reason: 'every segment entry names its segment');
      }
      // The selected controller: one write, through the notifier.
      expect(front.writeCount, 1);
      expect(front.applied.single['on'], isTrue);
    });

    test('ON with a channel already lit: master ON only, nothing relit',
        () async {
      final front = RecordingWledRepository();
      final back = RecordingWledRepository(
          state: _live(master: false, segments: const {0: false, 1: true}));
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
        selectedOn: false,
      );

      expect((await setHousePower(c.read, true)).ok, isTrue);

      expect(back.setStates, [
        {'on': true},
      ]);
      expect(back.applied, isEmpty);
    });

    test('ON when the other controller does not say what is lit: master ON',
        () async {
      for (final back in [
        RecordingWledRepository(), // no answer
        _ThrowingReadController(),
        // A partial read is unknown, never "everything is off".
        RecordingWledRepository(state: <String, dynamic>{
          'on': false,
          'seg': [
            {'id': 0, 'on': false},
            {'id': 1},
          ],
        }),
      ]) {
        final front = RecordingWledRepository();
        final c = await _house(
          controllers: const [_front, _back],
          repos: {_front.ip: front, _back.ip: back},
          selectedOn: false,
        );

        expect((await setHousePower(c.read, true)).ok, isTrue);

        expect(back.getStateCalls, 1);
        expect(back.setStates, [
          {'on': true},
        ]);
        expect(back.applied, isEmpty);
        c.dispose();
      }
    });

    test(
        'ON when the read never comes back: master ON after the bounded '
        'wait, not after the transport gives up', () async {
      final front = RecordingWledRepository();
      final back = _SlowReadController();
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
        selectedOn: false,
      );

      final started = DateTime.now();
      expect((await setHousePower(c.read, true)).ok, isTrue);
      final took = DateTime.now().difference(started);

      expect(back.setStates, [
        {'on': true},
      ]);
      // The read never answers, so finishing at all is the bounded wait at
      // work. (Half a second of slack: wall clock against the timer's.)
      expect(
        took,
        greaterThan(
            kHouseRelightReadTimeout - const Duration(milliseconds: 500)),
      );
    });

    test('brightness: the other gets the same power state AND brightness',
        () async {
      final front = RecordingWledRepository();
      final back = RecordingWledRepository();
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
      );

      final result = await setHouseBrightness(c.read, 90, isFinal: true);

      expect(result.ok, isTrue);
      expect(front.applied, [
        {'on': true, 'bri': 90},
      ]);
      expect(back.setStates, [
        {'on': true, 'brightness': 90},
      ]);
      expect(back.applied, isEmpty);
      expect(c.read(wledCommandFailureProvider), isNull);
    });

    test('brightness while the house is off does not switch the other one on',
        () async {
      final front = RecordingWledRepository();
      final back = RecordingWledRepository();
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
        selectedOn: false,
      );

      await setHouseBrightness(c.read, 300, isFinal: true);

      expect(front.applied, [
        {'on': false, 'bri': 255},
      ]);
      expect(back.setStates, [
        {'on': false, 'brightness': 255},
      ]);
    });

    test('three controllers: every other one is written, once', () async {
      final front = RecordingWledRepository();
      final back = RecordingWledRepository();
      final shed = RecordingWledRepository();
      final c = await _house(
        controllers: const [_front, _back, _shed],
        repos: {_front.ip: front, _back.ip: back, _shed.ip: shed},
      );

      expect((await setHousePower(c.read, false)).ok, isTrue);
      expect((await setHouseBrightness(c.read, 40, isFinal: true)).ok, isTrue);

      for (final other in [back, shed]) {
        expect(other.setStates, [
          {'on': false},
          {'on': false, 'brightness': 40},
        ]);
      }
      expect(front.writeCount, 2);
    });
  });

  group('who is in the house', () {
    test(
        'a controller added after the install (a record only) is reached; '
        'one the installer left out is not', () async {
      final front = RecordingWledRepository();
      final back = RecordingWledRepository();
      final shed = RecordingWledRepository();
      final c = await _house(
        controllers: const [_front, _back, _shed],
        repos: {_front.ip: front, _back.ip: back, _shed.ip: shed},
        // What the loader restores on sign-in.
        linked: const {'front'},
        facts: _facts(
          linked: const {'front'},
          installed: const {'front', 'back'},
        ),
      );

      expect((await setHousePower(c.read, false)).ok, isTrue);
      expect((await setHouseBrightness(c.read, 70, isFinal: true)).ok, isTrue);

      expect(shed.setStates, [
        {'on': false},
        {'on': false, 'brightness': 70},
      ]);
      expect(back.writeCount, 0, reason: 'left out on install day');
      expect(back.getStateCalls, 0);
      expect(c.read(wledCommandFailureProvider), isNull);
    });

    test('the only other controller was left out: the selected one alone',
        () async {
      final front = RecordingWledRepository();
      final back = RecordingWledRepository();
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
        linked: const {'front'},
        facts: _facts(
          linked: const {'front'},
          installed: const {'front', 'back'},
        ),
      );

      expect((await setHousePower(c.read, false)).ok, isTrue);
      expect((await setHouseBrightness(c.read, 70, isFinal: true)).ok, isTrue);

      expect(front.applied, [
        {'on': false},
        {'on': false, 'bri': 70},
      ]);
      expect(back.writeCount, 0);
    });

    test('commercial mode keeps the build-135 behaviour', () async {
      final front = RecordingWledRepository();
      final back = RecordingWledRepository(state: _afterTimedOff([0, 1]));
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
        mode: SiteMode.commercial,
        selectedOn: false,
      );

      expect((await setHousePower(c.read, true)).ok, isTrue);
      expect((await setHouseBrightness(c.read, 70, isFinal: true)).ok, isTrue);

      expect(back.setStates, [
        {'on': true},
      ], reason: 'master only, and no brightness');
      expect(back.applied, isEmpty);
      expect(back.getStateCalls, 0);
    });

    test(
        'commercial mode: a voice power shortcut still reaches the selected '
        'controller only', () async {
      final front = RecordingWledRepository();
      final back = RecordingWledRepository();
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
        mode: SiteMode.commercial,
      );

      debugHandleSiriShortcut(c.read(_refProvider), SiriActivityTypes.powerOff,
          const <String, dynamic>{});
      await _until(() => front.applied.length == 1, what: 'the selected write');
      await _letReplaySettle();

      expect(front.applied, [
        {'on': false},
      ]);
      expect(back.writeCount, 0);
      expect(back.getStateCalls, 0);
    });

    test(
        'when the house cannot be worked out, the selected controller is '
        'still written exactly once and nothing throws', () async {
      final front = RecordingWledRepository();
      final back = RecordingWledRepository();
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
        extra: [
          houseControllerTargetsProvider
              .overrideWith((ref) => throw StateError('no account here')),
        ],
      );

      expect((await setHousePower(c.read, false)).ok, isTrue);
      expect((await setHouseBrightness(c.read, 70, isFinal: true)).ok, isTrue);

      expect(front.applied, [
        {'on': false},
        {'on': false, 'bri': 70},
      ]);
      expect(back.writeCount, 0);
      expect(c.read(wledCommandFailureProvider), isNull);
    });
  });

  group('a controller that was missed', () {
    test(
        'one offline: a failure that says "1 of 2 controllers reached" and '
        'names it, on the dashboard\'s failure channel', () async {
      final front = RecordingWledRepository();
      final back = RecordingWledRepository(succeed: false);
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
      );
      final failures = _watchFailures(c);

      final result = await setHousePower(c.read, false);

      expect(result.ok, isFalse, reason: 'never a success when one was missed');
      expect(result.reported, isTrue);
      expect(result.failure, WriteFailureKind.unreachable);
      expect(result.message, contains('1 of 2 controllers reached'));
      expect(result.message, contains('Back'));
      expect(result.message,
          "1 of 2 controllers reached. Couldn't reach Back.");
      expect(failures, [result.message]);
      // The selected controller did take it.
      expect(front.applied, [
        {'on': false},
      ]);
    });

    test('brightness reports the same way', () async {
      final front = RecordingWledRepository();
      final back = RecordingWledRepository(succeed: false);
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
      );
      final failures = _watchFailures(c);

      final result = await setHouseBrightness(c.read, 90, isFinal: true);

      expect(result.ok, isFalse);
      expect(result.message,
          "1 of 2 controllers reached. Couldn't reach Back.");
      expect(failures, [result.message]);
    });

    test('a controller with no way to reach it right now counts as missed',
        () async {
      final front = RecordingWledRepository();
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: null},
      );
      final failures = _watchFailures(c);

      final power = await setHousePower(c.read, false);
      expect(power.ok, isFalse);
      expect(power.failure, WriteFailureKind.blocked);
      expect(power.message,
          "1 of 2 controllers reached. Couldn't reach Back.");

      final bri = await setHouseBrightness(c.read, 90, isFinal: true);
      expect(bri.ok, isFalse);
      expect(bri.message, power.message);
      expect(failures, [power.message, power.message]);
    });

    test(
        'a drag names a missed controller once, on the value the customer '
        'let go on, not once per pause', () async {
      const sentence = "1 of 2 controllers reached. Couldn't reach Back.";
      for (final back in <WledRepository?>[
        null, // no way to reach it
        RecordingWledRepository(succeed: false), // answers "no" at once
      ]) {
        final front = RecordingWledRepository();
        final c = await _house(
          controllers: const [_front, _back],
          repos: {_front.ip: front, _back.ip: back},
        );
        final failures = _watchFailures(c);

        // Two pauses mid-drag.
        for (final value in [60, 70]) {
          final paused =
              await setHouseBrightness(c.read, value, isFinal: false);
          expect(paused.ok, isFalse, reason: 'a miss is never a success');
          expect(paused.reported, isFalse);
          expect(paused.message, sentence);
        }
        expect(failures, isEmpty, reason: 'nothing shown while dragging');

        final settled = await setHouseBrightness(c.read, 80, isFinal: true);
        expect(settled.ok, isFalse);
        expect(settled.reported, isTrue);
        expect(failures, [sentence]);
        expect(front.applied, hasLength(3));
        c.dispose();
      }
    });

    test('a controller that throws counts as missed', () async {
      final front = RecordingWledRepository();
      final back = RecordingWledRepository(throwOnWrite: true);
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
      );

      final result = await setHousePower(c.read, false);

      expect(result.ok, isFalse);
      expect(result.message,
          "1 of 2 controllers reached. Couldn't reach Back.");
    });

    test('a controller with no name is still counted and still reported',
        () async {
      const unnamed = ControllerInfo(id: 'back', ip: '192.0.2.11');
      final front = RecordingWledRepository();
      final back = RecordingWledRepository(succeed: false);
      final c = await _house(
        controllers: const [_front, unnamed],
        repos: {_front.ip: front, unnamed.ip: back},
      );

      final result = await setHousePower(c.read, false);

      expect(result.message,
          "1 of 2 controllers reached. Couldn't reach another controller.");
    });

    test('two of three missed: both are named', () async {
      final front = RecordingWledRepository();
      final back = RecordingWledRepository(succeed: false);
      final c = await _house(
        controllers: const [_front, _back, _shed],
        repos: {_front.ip: front, _back.ip: back, _shed.ip: null},
      );

      final result = await setHousePower(c.read, false);

      expect(result.failure, WriteFailureKind.unreachable);
      expect(result.message,
          "1 of 3 controllers reached. Couldn't reach Back and Shed.");
    });

    test(
        'the selected controller was stopped before sending: the others '
        'receive nothing', () async {
      final front = RecordingWledRepository();
      final back = RecordingWledRepository(state: _afterTimedOff([0, 1]));
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
      );
      // A live stream is running: the notifier sends nothing.
      c.read(ddpStreamingProvider.notifier).state = true;

      final off = await setHousePower(c.read, false);
      final on = await setHousePower(c.read, true);
      final bri = await setHouseBrightness(c.read, 90, isFinal: true);

      for (final r in [off, on, bri]) {
        expect(r.wasBlocked, isTrue);
      }
      expect(front.writeCount, 0);
      expect(back.writeCount, 0, reason: 'half a house must not change alone');
      expect(back.getStateCalls, 0);
    });

    test(
        'the selected controller has no way to be reached: the others '
        'receive nothing', () async {
      final back = RecordingWledRepository();
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: null, _back.ip: back},
      );

      final result = await setHousePower(c.read, false);

      expect(result.wasBlocked, isTrue);
      expect(back.writeCount, 0);
    });

    test(
        'everything missed: the notifier has already said so, and no '
        '"N of M" message follows it', () async {
      final front = RecordingWledRepository(succeed: false);
      final back = RecordingWledRepository(succeed: false);
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
      );
      final failures = _watchFailures(c);

      final result = await setHousePower(c.read, false);

      expect(result.ok, isFalse);
      expect(result.reported, isTrue);
      expect(failures, [_unreachable]);
      expect(result.message, _unreachable);
      // It was still attempted.
      expect(back.setStates, [
        {'on': false},
      ]);
    });

    test(
        'only the selected controller missed: still not a success, and the '
        'house sentence names it', () async {
      final front = RecordingWledRepository(succeed: false);
      final back = RecordingWledRepository();
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
      );
      final failures = _watchFailures(c);

      final result = await setHousePower(c.read, false);

      expect(result.ok, isFalse);
      expect(result.message,
          "1 of 2 controllers reached. Couldn't reach Front.");
      expect(failures, [_unreachable, result.message]);
      expect(back.setStates, [
        {'on': false},
      ]);
    });

    test(
        'a refusal on another controller is taken, so it cannot be blamed on '
        'a later, unrelated failure', () async {
      final front = RecordingWledRepository();
      final back = _RefusingController();
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
      );

      final result = await setHousePower(c.read, false);

      expect(result.ok, isFalse);
      expect(result.message,
          "1 of 2 controllers reached. Couldn't reach Back.");
      expect(takeIdentityRefusalMessage(), isNull,
          reason: 'already consumed by the house action');
    });
  });

  group('ordering', () {
    test(
        'brightness is latest-wins: three quick values while the first is in '
        'flight → the other controller gets the first and the LAST', () async {
      final front = RecordingWledRepository();
      final back = RecordingWledRepository();
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
      );

      final first = setHouseBrightness(c.read, 10, isFinal: false);
      final middle = setHouseBrightness(c.read, 20, isFinal: false);
      final last = setHouseBrightness(c.read, 30, isFinal: true);
      final results = await Future.wait([first, middle, last]);

      expect(results.every((r) => r.ok), isTrue);
      expect(back.setStates, [
        {'on': true, 'brightness': 10},
        {'on': true, 'brightness': 30},
      ]);
      // The selected controller is coalesced by the notifier, as before.
      await _until(() => front.applied.length == 2, what: 'the replayed value');
      expect(front.applied, [
        {'on': true, 'bri': 10},
        {'on': true, 'bri': 30},
      ]);
      expect(c.read(wledCommandFailureProvider), isNull);
      await _letReplaySettle();
    });

    test(
        'a miss on a value that has since been replaced is not reported, and '
        'is still not called a success', () async {
      final front = RecordingWledRepository();
      final back = _FailsOnceController();
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
      );
      final failures = _watchFailures(c);

      final stale = setHouseBrightness(c.read, 10, isFinal: false);
      final latest = setHouseBrightness(c.read, 30, isFinal: true);

      expect((await stale).ok, isFalse);
      expect((await latest).ok, isTrue);
      expect(back.setStates, [
        {'on': true, 'brightness': 10},
        {'on': true, 'brightness': 30},
      ]);
      expect(failures, isEmpty);
      await _letReplaySettle();
    });

    test(
        'power: ON then OFF quickly → a controller that was slow to answer '
        'the ON does not end up ON', () async {
      final front = RecordingWledRepository();
      final back = _SlowReadController();
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
        selectedOn: false,
      );
      final failures = _watchFailures(c);

      final on = setHousePower(c.read, true);
      await _until(() => back.getStateCalls == 1, what: "the ON's read");
      final off = await setHousePower(c.read, false);
      // Only now does the controller answer the ON's question.
      back.read.complete(_afterTimedOff([0, 1]));
      await on;

      expect(off.ok, isTrue);
      expect(back.setStates, [
        {'on': false},
      ]);
      expect(back.applied, isEmpty, reason: 'the stale ON was never sent');
      expect(front.applied, [
        {'on': true},
        {'on': false},
      ]);
      expect(failures, isEmpty);
    });

    test(
        'power: OFF then ON quickly, the selected controller slow to answer '
        'the OFF → the other controller does not end up OFF', () async {
      final front = _SlowFirstWriteController();
      final back = RecordingWledRepository();
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
      );
      final failures = _watchFailures(c);

      final off = setHousePower(c.read, false);
      await _until(() => front.applied.length == 1, what: "the OFF's write");
      // The ON overtakes it: sent, answered, and sent to the rest of the house.
      final on = await setHousePower(c.read, true);
      expect(on.ok, isTrue);
      expect(back.setStates, [
        {'on': true},
      ]);

      // Only now does the selected controller answer the OFF.
      front.answer.complete();
      expect((await off).ok, isTrue);

      expect(back.setStates, [
        {'on': true},
      ], reason: 'the stale OFF was never sent to the rest of the house');
      expect(front.applied, [
        {'on': false},
        {'on': true},
      ]);
      expect(c.read(wledStateProvider).isOn, isTrue);
      expect(failures, isEmpty);
    });

    test(
        'power: a newer tap that was stopped before sending does not cancel '
        'the older one: the house follows what the selected controller got',
        () async {
      final front = _SlowFirstWriteController();
      final back = RecordingWledRepository();
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
      );

      final off = setHousePower(c.read, false);
      await _until(() => front.applied.length == 1, what: "the OFF's write");
      // A live stream starts: the next tap sends nothing to anyone.
      c.read(ddpStreamingProvider.notifier).state = true;
      final on = await setHousePower(c.read, true);
      expect(on.wasBlocked, isTrue);
      expect(back.writeCount, 0);

      front.answer.complete();
      expect((await off).ok, isTrue);

      expect(front.applied, [
        {'on': false},
      ]);
      expect(back.setStates, [
        {'on': false},
      ], reason: 'both controllers got the OFF, neither got the ON');
      expect(back.getStateCalls, 0);
    });

    test(
        'a brightness value that waited behind a slow controller does not '
        'switch the house back ON after a power-off made in the meantime',
        () async {
      final front = RecordingWledRepository();
      final back = RecordingWledRepository();
      final shed = _SlowFirstSetStateController();
      final c = await _house(
        controllers: const [_front, _back, _shed],
        repos: {_front.ip: front, _back.ip: back, _shed.ip: shed},
      );

      // A pause mid-drag: Shed does not answer, so the round stays open.
      final paused = setHouseBrightness(c.read, 40, isFinal: false);
      await _until(() => shed.setStates.length == 1, what: "Shed's write");
      // The value the customer let go on waits behind it.
      final released = setHouseBrightness(c.read, 80, isFinal: true);
      await _until(() => front.applied.length == 2, what: 'the released value');
      await _letReplaySettle();

      // The customer turns the house off while that value is still waiting.
      expect((await setHousePower(c.read, false)).ok, isTrue);

      // Only now does Shed answer; the waiting value goes out.
      shed.answer.complete();
      await paused;
      await released;

      expect(back.setStates, [
        {'on': true, 'brightness': 40},
        {'on': false},
        {'on': false, 'brightness': 80},
      ], reason: 'the waiting value must carry the power state of NOW');
      expect(shed.setStates.last, {'on': false, 'brightness': 80});
      expect(c.read(wledStateProvider).isOn, isFalse);
    });

    test(
        'the mirror: a waiting brightness value does not switch the house '
        'back OFF after a power-on made in the meantime', () async {
      final front = RecordingWledRepository();
      final back = RecordingWledRepository();
      final shed = _SlowFirstSetStateController();
      final c = await _house(
        controllers: const [_front, _back, _shed],
        repos: {_front.ip: front, _back.ip: back, _shed.ip: shed},
        selectedOn: false,
      );

      final paused = setHouseBrightness(c.read, 40, isFinal: false);
      await _until(() => shed.setStates.length == 1, what: "Shed's write");
      final released = setHouseBrightness(c.read, 80, isFinal: true);
      await _until(() => front.applied.length == 2, what: 'the released value');
      await _letReplaySettle();

      expect((await setHousePower(c.read, true)).ok, isTrue);

      shed.answer.complete();
      await paused;
      await released;

      expect(back.setStates.first, {'on': false, 'brightness': 40});
      expect(back.setStates.last, {'on': true, 'brightness': 80});
      expect(shed.setStates.last, {'on': true, 'brightness': 80});
      expect(c.read(wledStateProvider).isOn, isTrue);
    });
  });

  group('away from home (relay)', () {
    test('brightness reaches a relayed controller only when it is final',
        () async {
      final front = RecordingWledRepository();
      final back = _RelayController();
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
      );

      final dragging = await setHouseBrightness(c.read, 60, isFinal: false);
      expect(dragging.ok, isTrue);
      expect(back.setStates, isEmpty);

      final settled = await setHouseBrightness(c.read, 80, isFinal: true);
      expect(settled.ok, isTrue);
      expect(back.setStates, [
        {'on': true, 'brightness': 80},
      ]);
      expect(front.applied, [
        {'on': true, 'bri': 60},
        {'on': true, 'bri': 80},
      ]);
    });

    test('ON through the relay is master ON only: no second relayed read',
        () async {
      final front = RecordingWledRepository();
      final back = _RelayController(live: _afterTimedOff([0, 1]));
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
        selectedOn: false,
      );

      expect((await setHousePower(c.read, true)).ok, isTrue);

      expect(back.getStateCalls, 0);
      expect(back.applied, isEmpty);
      expect(back.setStates, [
        {'on': true},
      ]);
    });
  });

  group('voice shortcuts use the same action', () {
    test('Siri "lights off" reaches every controller in the house', () async {
      final front = RecordingWledRepository();
      final back = RecordingWledRepository();
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
      );

      debugHandleSiriShortcut(c.read(_refProvider), SiriActivityTypes.powerOff,
          const <String, dynamic>{});
      await _until(() => back.writeCount == 1, what: 'the other controller');

      expect(front.applied, [
        {'on': false},
      ]);
      expect(back.setStates, [
        {'on': false},
      ]);
    });

    test('a brightness deep link is a settled value: the relay gets it too',
        () async {
      final front = RecordingWledRepository();
      final back = _RelayController();
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
      );

      debugHandleDeepLinkAction(
        c.read(_refProvider),
        const DeepLinkAction(
          type: DeepLinkActionType.setBrightness,
          params: {'level': 999},
        ),
      );
      await _until(() => back.setStates.length == 1, what: 'the relay write');

      expect(front.applied, [
        {'on': true, 'bri': 255},
      ]);
      expect(back.setStates, [
        {'on': true, 'brightness': 255},
      ]);
    });
  });

  group('switch OFF restores build 135', () {
    test('brightness reaches the selected controller only', () async {
      final front = RecordingWledRepository();
      final back = RecordingWledRepository();
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
        fanOut: false,
      );

      expect((await setHouseBrightness(c.read, 90, isFinal: true)).ok, isTrue);

      expect(front.applied, [
        {'on': true, 'bri': 90},
      ]);
      expect(back.writeCount, 0);
    });

    test(
        'power sends a master-only ON to the other controller, with no read, '
        'even after a timed OFF', () async {
      final front = RecordingWledRepository();
      final back = RecordingWledRepository(state: _afterTimedOff([0, 1]));
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
        fanOut: false,
        selectedOn: false,
      );

      expect((await setHousePower(c.read, true)).ok, isTrue);
      expect((await setHousePower(c.read, false)).ok, isTrue);

      expect(back.setStates, [
        {'on': true},
        {'on': false},
      ]);
      expect(back.applied, isEmpty);
      expect(back.getStateCalls, 0);
    });

    test(
        'a voice power shortcut reaches the selected controller only, as it '
        'did', () async {
      final front = RecordingWledRepository();
      final back = RecordingWledRepository();
      final c = await _house(
        controllers: const [_front, _back],
        repos: {_front.ip: front, _back.ip: back},
        fanOut: false,
      );

      debugHandleSiriShortcut(c.read(_refProvider), SiriActivityTypes.powerOff,
          const <String, dynamic>{});
      await _until(() => front.applied.length == 1, what: 'the selected write');
      await _letReplaySettle();

      expect(front.applied, [
        {'on': false},
      ]);
      expect(back.writeCount, 0);
      expect(back.getStateCalls, 0);
      expect(c.read(wledCommandFailureProvider), isNull);
    });

    test('the old sentences come back', () async {
      Future<String?> missed(List<bool> othersAnswer) async {
        final others = [_back, _shed].take(othersAnswer.length).toList();
        final c = await _house(
          controllers: [_front, ...others],
          repos: {
            _front.ip: RecordingWledRepository(),
            for (var i = 0; i < others.length; i++)
              others[i].ip: RecordingWledRepository(succeed: othersAnswer[i]),
          },
          fanOut: false,
        );
        final result = await setHousePower(c.read, false);
        expect(result.ok, isFalse);
        expect(c.read(wledCommandFailureProvider)?.message, result.message);
        return result.message;
      }

      expect(await missed([false]), "Couldn't reach your other controller");
      expect(await missed([false, false]),
          "Couldn't reach your other controllers");
      expect(await missed([false, true]),
          "Couldn't reach 1 of your other 2 controllers");
    });

    test('membership is the linked list, else every record', () async {
      // Linked: the added-later controller is skipped, as in build 135.
      var front = RecordingWledRepository();
      var back = RecordingWledRepository();
      var shed = RecordingWledRepository();
      var c = await _house(
        controllers: const [_front, _back, _shed],
        repos: {_front.ip: front, _back.ip: back, _shed.ip: shed},
        linked: const {'front', 'back'},
        facts: _facts(
          linked: const {'front', 'back'},
          installed: const {'front', 'back'},
        ),
        fanOut: false,
      );
      await setHousePower(c.read, false);
      expect(back.setStates, [
        {'on': false},
      ]);
      expect(shed.writeCount, 0);

      // Nothing linked: every record.
      front = RecordingWledRepository();
      back = RecordingWledRepository();
      shed = RecordingWledRepository();
      c = await _house(
        controllers: const [_front, _back, _shed],
        repos: {_front.ip: front, _back.ip: back, _shed.ip: shed},
        // Facts that would exclude 'back' if the switch were on.
        facts: _facts(
          linked: const {'front'},
          installed: const {'front', 'back'},
        ),
        fanOut: false,
      );
      await setHousePower(c.read, false);
      expect(back.setStates, [
        {'on': false},
      ]);
      expect(shed.setStates, [
        {'on': false},
      ]);
    });
  });
}
