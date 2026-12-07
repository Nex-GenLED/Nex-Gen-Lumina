// Single-controller guard for whole-house power and brightness.
//
// The Home power circle, the Home brightness slider and the voice shortcuts
// now call one shared action (lib/shared/house_power.dart) that can reach
// every controller in a house. A home with ONE controller must not notice:
// every repository call it makes has to be the call build 135 made, in the
// same order, with the whole-house switch on or off.
//
// Each home below is driven three ways through the same script:
//
//   (a) "before"  — the build-135 sequence written out here from the
//                   primitives that did not change (`togglePower`, then
//                   `forEachLinkedController(includeSelected: false)` and
//                   `summarizeFanOut`; a bare `setBrightness`);
//   (b) the new functions with the switch OFF;
//   (c) the new functions with the switch ON.
//
// (a), (b) and (c) must match call for call, and all three must match a
// literal log written out below, so the test also fails if they drift
// together.
//
// EVERY call on the selected controller's repository is recorded (reads
// too), and so is every call on anything handed out by
// `controllerRepositoryProvider`, and every lookup of that provider.
//
// The voice shortcuts get the same three-way comparison against THEIR
// build-135 line (the selected controller's one write, nothing else),
// including a home in which no controller is selected yet.
//
// The last group drives the real Home screen: one tap on the power circle
// and one release of the brightness slider, switch off and on.

import 'dart:convert';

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
import 'package:nexgen_command/features/wled/clock_health.dart'
    show ControllerClockInfo;
import 'package:nexgen_command/features/wled/per_pixel.dart';
import 'package:nexgen_command/features/wled/wled_providers.dart';
import 'package:nexgen_command/features/wled/wled_repository.dart';
import 'package:nexgen_command/features/wled/zone_providers.dart';
import 'package:nexgen_command/services/connectivity_service.dart';
import 'package:nexgen_command/shared/controller_targeting.dart';
import 'package:nexgen_command/shared/house_controllers.dart';
import 'package:nexgen_command/shared/house_power.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/home_dashboard_harness.dart'
    show
        SeededWledNotifier,
        homeDashboardOverrides,
        kHomeLitState,
        unmountHome;
import '../helpers/recording_wled_repository.dart';

// Documentation address and a plain record id — no real device.
const _front = ControllerInfo(id: 'front', ip: '192.0.2.10', name: 'Front');
const _uid = 'customer-c';

const _channels = [
  DeviceChannel(id: 0, name: 'Channel 1', start: 0, stop: 100, gpioPin: 2),
  DeviceChannel(id: 1, name: 'Channel 2', start: 100, stop: 200, gpioPin: 14),
];

const _unreachable = "Couldn't reach your lights — check your connection";

/// A controller that writes every call it receives into one shared [log], and
/// applies power writes to its own state the way the firmware does, so the
/// notifier's settle read sees what the last write left behind.
class _LoggedController extends RecordingWledRepository {
  _LoggedController(this.tag, this.log, {super.succeed, super.state});

  final String tag;
  final List<String> log;

  void _note(String method, [Object? args]) => log.add(
      args == null ? '$tag $method' : '$tag $method ${jsonEncode(args)}');

  void _land(Map<String, dynamic> body) {
    final live = state;
    if (live == null || !succeed) return;
    if (body['on'] is bool) live['on'] = body['on'];
    if (body['bri'] is int) live['bri'] = body['bri'];
    final segs = body['seg'];
    if (segs is! List) return;
    for (final s in segs) {
      if (s is! Map || s['id'] is! int || s['on'] is! bool) continue;
      for (final d in live['seg'] as List) {
        if ((d as Map)['id'] == s['id']) d['on'] = s['on'];
      }
    }
  }

  @override
  Future<bool> applyJson(Map<String, dynamic> payload) {
    _note('applyJson', payload);
    _land(payload);
    return super.applyJson(payload);
  }

  @override
  Future<bool> setState({
    bool? on,
    int? brightness,
    int? speed,
    Color? color,
    int? white,
    bool? forceRgbwZeroWhite,
  }) {
    _note('setState', {
      if (on != null) 'on': on,
      if (brightness != null) 'brightness': brightness,
      if (speed != null) 'speed': speed,
      if (color != null) 'color': '$color',
      if (white != null) 'white': white,
      if (forceRgbwZeroWhite != null) 'forceRgbwZeroWhite': forceRgbwZeroWhite,
    });
    _land({
      if (on != null) 'on': on,
      if (brightness != null) 'bri': brightness,
    });
    return super.setState(
      on: on,
      brightness: brightness,
      speed: speed,
      color: color,
      white: white,
      forceRgbwZeroWhite: forceRgbwZeroWhite,
    );
  }

  @override
  Future<Map<String, dynamic>?> getState() {
    _note('getState');
    return super.getState();
  }

  @override
  Future<bool> applyPerPixel({
    int segmentId = 0,
    required List<PixelSpan> spans,
    int chunkSize = kDefaultPixelChunkSize,
  }) {
    _note('applyPerPixel', {'segmentId': segmentId, 'spans': spans.length});
    return super.applyPerPixel(
        segmentId: segmentId, spans: spans, chunkSize: chunkSize);
  }

  @override
  Future<bool> savePreset({
    required int presetId,
    required Map<String, dynamic> state,
    String? presetName,
  }) {
    _note('savePreset', {'presetId': presetId, 'state': state});
    return super.savePreset(
        presetId: presetId, state: state, presetName: presetName);
  }

  @override
  Future<bool> applyGeometryJson(Map<String, dynamic> payload) {
    _note('applyGeometryJson', payload);
    return super.applyGeometryJson(payload);
  }

  @override
  Future<bool> applyConfig(Map<String, dynamic> cfg) {
    _note('applyConfig', cfg);
    return super.applyConfig(cfg);
  }

  @override
  Future<ControllerClockInfo?> fetchClockInfo() {
    _note('fetchClockInfo');
    return super.fetchClockInfo();
  }

  @override
  Future<bool?> readAudioReactiveEnabled() {
    _note('readAudioReactiveEnabled');
    return super.readAudioReactiveEnabled();
  }

  @override
  Future<bool> uploadLedMapJson(String jsonContent) {
    _note('uploadLedMapJson');
    return super.uploadLedMapJson(jsonContent);
  }

  @override
  Future<bool> configureSyncReceiver() {
    _note('configureSyncReceiver');
    return super.configureSyncReceiver();
  }

  @override
  Future<bool> configureSyncSender({
    List<String> targets = const [],
    int ddpPort = 4048,
  }) {
    _note('configureSyncSender', targets);
    return super.configureSyncSender(targets: targets, ddpPort: ddpPort);
  }

  @override
  Future<WledHardwareConfig?> getConfig() {
    _note('getConfig');
    return super.getConfig();
  }

  @override
  Future<bool> supportsRgbw() {
    _note('supportsRgbw');
    return super.supportsRgbw();
  }

  @override
  Future<List<WledSegment>> fetchSegments() {
    _note('fetchSegments');
    return super.fetchSegments();
  }

  @override
  Future<bool> renameSegment({required int id, required String name}) {
    _note('renameSegment', {'id': id});
    return super.renameSegment(id: id, name: name);
  }

  @override
  Future<bool> applyToSegments({
    required List<int> ids,
    Color? color,
    int? white,
    int? fx,
    int? speed,
    int? intensity,
  }) {
    _note('applyToSegments', ids);
    return super.applyToSegments(
      ids: ids,
      color: color,
      white: white,
      fx: fx,
      speed: speed,
      intensity: intensity,
    );
  }

  @override
  Future<bool> updateSegmentConfig({
    required int segmentId,
    int? start,
    int? stop,
  }) {
    _note('updateSegmentConfig', {'segmentId': segmentId});
    return super
        .updateSegmentConfig(segmentId: segmentId, start: start, stop: stop);
  }

  @override
  Future<int?> getTotalLedCount() {
    _note('getTotalLedCount');
    return super.getTotalLedCount();
  }

  @override
  Future<bool> loadPreset(int presetId) {
    _note('loadPreset', presetId);
    return super.loadPreset(presetId);
  }

  @override
  List<WledPreset> getPresets() {
    _note('getPresets');
    return super.getPresets();
  }

  @override
  Future<Map<int, String>> fetchPresetNames() {
    _note('fetchPresetNames');
    return super.fetchPresetNames();
  }

  @override
  void invalidatePresetCache() {
    _note('invalidatePresetCache');
    super.invalidatePresetCache();
  }

  @override
  void reset() {
    _note('reset');
    super.reset();
  }
}

/// `/json/state` after a timed OFF: master off, both channels off.
Map<String, dynamic> _afterTimedOff() => <String, dynamic>{
      'on': false,
      'bri': 120,
      'ps': -1,
      'seg': [
        for (final ch in _channels)
          <String, dynamic>{
            'id': ch.id,
            'start': ch.start,
            'stop': ch.stop,
            'on': false,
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

/// One home to run the script in.
class _Home {
  const _Home(
    this.name, {
    this.controllers = const [_front],
    this.selectedIp = '192.0.2.10',
    this.linked = const {},
    this.facts,
    this.mode = SiteMode.residential,
  });

  final String name;
  final List<ControllerInfo> controllers;

  /// Null = nothing selected: the notifier has no repository to write to.
  final String? selectedIp;
  final Set<String> linked;
  final InstallationHouseFacts? facts;
  final SiteMode mode;
}

/// One way of sending power and brightness.
class _Way {
  const _Way(this.name, this.fanOut, this.power, this.brightness);

  final String name;

  /// The whole-house switch for this run; null leaves the shipped value.
  final bool? fanOut;
  final Future<void> Function(ProviderContainer c, bool on) power;
  final Future<void> Function(ProviderContainer c, int bri, bool isFinal)
      brightness;
}

// (a) Build 135, from the primitives that did not change. This is the body
// the Home power circle had, and the slider's and the voice shortcuts' one
// line.
Future<void> _powerBefore(ProviderContainer c, bool on) async {
  await c.read(wledStateProvider.notifier).togglePower(on);
  final others = await forEachLinkedController(
    c.read,
    (repo, _) => repo.setState(on: on),
    includeSelected: false,
  );
  await c.read(wledStateProvider.notifier).runAndReport(
        Future.value(summarizeFanOut(others)),
        onFailure: "Couldn't reach your other controllers",
      );
}

Future<void> _brightnessBefore(ProviderContainer c, int bri, bool _) =>
    c.read(wledStateProvider.notifier).setBrightness(bri);

// (b) and (c): the shared action.
Future<void> _powerNow(ProviderContainer c, bool on) =>
    setHousePower(c.read, on);

Future<void> _brightnessNow(ProviderContainer c, int bri, bool isFinal) =>
    setHouseBrightness(c.read, bri, isFinal: isFinal);

const _ways = [
  _Way('(a) before: the build-135 sequence', null, _powerBefore,
      _brightnessBefore),
  _Way('(b) house action, switch OFF', false, _powerNow, _brightnessNow),
  _Way('(c) house action, switch ON', true, _powerNow, _brightnessNow),
];

// The voice shortcuts. (a) Build 135: one line each, the notifier and nothing
// else.
Future<void> _voicePowerBefore(ProviderContainer c, bool on) =>
    c.read(wledStateProvider.notifier).togglePower(on);

Future<void> _voiceBrightnessBefore(ProviderContainer c, int bri, bool _) =>
    c.read(wledStateProvider.notifier).setBrightness(bri.clamp(0, 255));

final _refProvider = Provider<Ref>((ref) => ref);

/// A shortcut returns before anything has been sent. This is long enough for
/// its write, the notifier's settle wait and the settle read, and for a
/// write to another controller that should not have happened.
Future<void> _letShortcutFinish() =>
    Future<void>.delayed(const Duration(milliseconds: 400));

// (b) and (c): the real handlers, as Siri and a deep link call them.
Future<void> _voicePowerNow(ProviderContainer c, bool on) async {
  debugHandleSiriShortcut(
    c.read(_refProvider),
    on ? SiriActivityTypes.powerOn : SiriActivityTypes.powerOff,
    const <String, dynamic>{},
  );
  await _letShortcutFinish();
}

Future<void> _voiceBrightnessNow(ProviderContainer c, int bri, bool _) async {
  debugHandleDeepLinkAction(
    c.read(_refProvider),
    DeepLinkAction(
      type: DeepLinkActionType.setBrightness,
      params: {'level': bri},
    ),
  );
  await _letShortcutFinish();
}

const _voiceWays = [
  _Way('(a) before: the build-135 shortcut', null, _voicePowerBefore,
      _voiceBrightnessBefore),
  _Way('(b) shortcut, switch OFF', false, _voicePowerNow, _voiceBrightnessNow),
  _Way('(c) shortcut, switch ON', true, _voicePowerNow, _voiceBrightnessNow),
];

/// Everything one run did.
class _Run {
  /// Every repository call, on every repository, in order.
  final List<String> calls = [];

  /// Every `controllerRepositoryProvider` lookup, in order.
  final List<String> lookups = [];

  /// Every failure message the dashboard would have shown.
  final List<String> failures = [];

  /// The notifier's state when the script ended.
  String endState = '';
}

Future<_Run> _drive(
  _Home home,
  _Way way, {
  required Future<void> Function(
          Future<void> Function(bool on) power,
          Future<void> Function(int bri, {required bool isFinal}) brightness)
      script,
  bool reachable = true,
}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final run = _Run();
  final selected = _LoggedController('selected', run.calls,
      succeed: reachable, state: _afterTimedOff());
  final others = <String, _LoggedController>{};

  final c = ProviderContainer(overrides: [
    controllersStreamProvider
        .overrideWith((ref) => Stream.value(home.controllers)),
    // As the real provider: nothing selected, nothing to write to.
    wledRepositoryProvider
        .overrideWith((ref) => home.selectedIp == null ? null : selected),
    controllerRepositoryProvider.overrideWith((ref, target) {
      run.lookups.add('${target.controllerId}@${target.ip}');
      // As the real factory: the selected address is the notifier's own
      // repository, anything else gets its own.
      if (target.ip == home.selectedIp) return selected;
      return others.putIfAbsent(
        target.ip,
        () => _LoggedController('other ${target.controllerId}', run.calls,
            state: _afterTimedOff()),
      );
    }),
    wledStateProvider.overrideWith(
        () => SeededWledNotifier(kHomeLitState.copyWith(isOn: false))),
    wledConnectivityStatusProvider.overrideWith(
        (ref) => Stream<ConnectivityStatus>.value(ConnectivityStatus.local)),
    deviceChannelsProvider.overrideWithValue(_channels),
    deviceHardwareConfigProvider.overrideWith((ref) async => null),
    participatingChannelIdsProvider.overrideWithValue(null),
    userSyncStatusProvider.overrideWith((ref) => const UserSyncStatus()),
    selectedDeviceIpProvider.overrideWith((ref) => home.selectedIp),
    effectiveUserUidProvider.overrideWith((ref) => _uid),
    if (way.fanOut != null)
      wholeHouseFanOutProvider.overrideWithValue(way.fanOut!),
  ]);
  try {
    c.read(siteModeProvider.notifier).state = home.mode;
    c.read(linkedControllersProvider.notifier).setAll(home.linked);
    c.read(installationHouseFactsProvider.notifier).state = home.facts;
    await c.read(controllersStreamProvider.future);
    await c.read(wledConnectivityStatusProvider.future);
    c.listen<WledCommandFailure?>(wledCommandFailureProvider, (_, next) {
      if (next != null) run.failures.add(next.message);
    });

    // After each step the notifier's settle read is allowed to land, as it
    // would between two taps.
    await script(
      (on) async {
        await way.power(c, on);
        await pumpEventQueue();
      },
      (bri, {required isFinal}) async {
        await way.brightness(c, bri, isFinal);
        await pumpEventQueue();
      },
    );

    final s = c.read(wledStateProvider);
    run.endState = 'on=${s.isOn} bri=${s.brightness} connected=${s.connected}';
  } finally {
    c.dispose();
  }
  return run;
}

/// Power OFF, power ON in both its shapes, and two brightness values.
Future<void> _script(
  Future<void> Function(bool on) power,
  Future<void> Function(int bri, {required bool isFinal}) brightness,
) async {
  await power(true); //   nothing read yet → master ON
  await power(false);
  await power(true); //   every channel was off → the relighting ON
  await brightness(128, isFinal: false);
  await brightness(40, isFinal: true);
  await power(false);
  await power(true); //   channels are lit → master ON
}

const _relight = '{"on":true,"seg":[{"id":0,"on":true},{"id":1,"on":true}]}';

/// What build 135 sends for [_script] in a one-controller home: seven writes
/// to the one controller, each followed by the notifier's settle read, and
/// nothing to anything else.
const _expectedCalls = [
  'selected applyJson {"on":true}',
  'selected getState',
  'selected applyJson {"on":false}',
  'selected getState',
  'selected applyJson $_relight',
  'selected getState',
  'selected applyJson {"on":true,"bri":128}',
  'selected getState',
  'selected applyJson {"on":true,"bri":40}',
  'selected getState',
  'selected applyJson {"on":false}',
  'selected getState',
  'selected applyJson {"on":true}',
  'selected getState',
];

void _expectAllThree(
  Map<String, _Run> runs, {
  required List<String> calls,
  List<String> lookups = const [],
  List<String> failures = const [],
  required String endState,
  List<_Way> ways = _ways,
}) {
  expect(runs.keys, [for (final w in ways) w.name]);
  final before = runs[ways.first.name]!;
  for (final entry in runs.entries) {
    final run = entry.value;
    // (a) == (b) == (c), call for call …
    expect(run.calls, before.calls, reason: '${entry.key}: repository calls');
    expect(run.lookups, before.lookups, reason: '${entry.key}: lookups');
    expect(run.failures, before.failures, reason: '${entry.key}: messages');
    expect(run.endState, before.endState, reason: '${entry.key}: end state');
    // … and each equal to what build 135 is known to send.
    expect(run.calls, calls, reason: '${entry.key}: literal call log');
    expect(run.lookups, lookups, reason: '${entry.key}: literal lookups');
    expect(run.failures, failures, reason: '${entry.key}: literal messages');
    expect(run.endState, endState, reason: '${entry.key}: literal end state');
  }
}

Future<Map<String, _Run>> _allThree(
  _Home home, {
  Future<void> Function(
          Future<void> Function(bool on) power,
          Future<void> Function(int bri, {required bool isFinal}) brightness)
      script = _script,
  bool reachable = true,
  List<_Way> ways = _ways,
}) async =>
    {
      for (final way in ways)
        way.name:
            await _drive(home, way, script: script, reachable: reachable),
    };

void main() {
  const oneControllerHomes = [
    _Home('one record, nothing linked, no installation facts'),
    _Home(
      'one record, linked, with installation facts that name it',
      linked: {'front'},
      facts: InstallationHouseFacts(
        uid: _uid,
        linkedIds: {'front'},
        installedIds: {'front'},
      ),
    ),
    _Home(
      'one record, and a stale linked id from a record that is gone',
      linked: {'gone'},
      facts: InstallationHouseFacts(
        uid: _uid,
        linkedIds: {'gone'},
        installedIds: {'gone'},
      ),
    ),
    _Home(
      'one record that the installation facts alone would leave out',
      linked: {'gone'},
      facts: InstallationHouseFacts(
        uid: _uid,
        linkedIds: {'gone'},
        installedIds: {'front', 'gone'},
      ),
    ),
    _Home(
      'one record, installation facts that belong to another account',
      facts: InstallationHouseFacts(
        uid: 'installer-i',
        linkedIds: {'elsewhere'},
        installedIds: {'front', 'elsewhere'},
      ),
    ),
    _Home('no records yet, a selected device only', controllers: []),
    _Home('one record, commercial mode', mode: SiteMode.commercial),
  ];

  for (final home in oneControllerHomes) {
    test('${home.name}: power and brightness send exactly the build-135 calls',
        () async {
      final runs = await _allThree(home);
      _expectAllThree(
        runs,
        calls: _expectedCalls,
        endState: 'on=true bri=40 connected=true',
      );
    });
  }

  test('one controller that does not answer: same calls, same messages',
      () async {
    final runs = await _allThree(
      const _Home('one record, unreachable'),
      reachable: false,
      script: (power, brightness) async {
        await power(false);
        await brightness(128, isFinal: true);
      },
    );
    _expectAllThree(
      runs,
      calls: const [
        // A write that fails gets no settle read.
        'selected applyJson {"on":false}',
        'selected applyJson {"on":false,"bri":128}',
      ],
      failures: const [_unreachable, _unreachable],
      endState: 'on=false bri=128 connected=false',
    );
  });

  test(
      'one record, but the app is pointed at a different address: the record '
      'still gets the build-135 master-only write, no read, no brightness',
      () async {
    // The one case in which a one-controller home has an "other" controller.
    // It must stay on the old path with the switch on: no relight read, no
    // brightness, the old wording.
    final runs = await _allThree(
      const _Home('one record, selection elsewhere', selectedIp: '192.0.2.50'),
    );
    _expectAllThree(
      runs,
      calls: const [
        'selected applyJson {"on":true}',
        'selected getState',
        'other front setState {"on":true}',
        'selected applyJson {"on":false}',
        'selected getState',
        'other front setState {"on":false}',
        'selected applyJson $_relight',
        'selected getState',
        'other front setState {"on":true}',
        'selected applyJson {"on":true,"bri":128}',
        'selected getState',
        'selected applyJson {"on":true,"bri":40}',
        'selected getState',
        'selected applyJson {"on":false}',
        'selected getState',
        'other front setState {"on":false}',
        'selected applyJson {"on":true}',
        'selected getState',
        'other front setState {"on":true}',
      ],
      lookups: const ['front@192.0.2.10'],
      endState: 'on=true bri=40 connected=true',
    );
  });

  group('voice shortcuts, one controller', () {
    test(
        'power and brightness shortcuts send exactly what the build-135 '
        'shortcuts sent: the one controller, nothing else', () async {
      final runs = await _allThree(
        const _Home('one record, selected'),
        ways: _voiceWays,
      );
      _expectAllThree(
        runs,
        ways: _voiceWays,
        calls: _expectedCalls,
        endState: 'on=true bri=40 connected=true',
      );
    });

    test(
        'nothing selected yet: a shortcut sends nothing to anyone, as before '
        '(the one record is not treated as "another controller")', () async {
      // Build 135: the notifier has no repository, so the shortcut is stopped
      // before sending. The record must not be written behind its back.
      final runs = await _allThree(
        const _Home('one record, nothing selected', selectedIp: null),
        ways: _voiceWays,
        script: (power, brightness) async {
          await power(true);
          await brightness(128, isFinal: true);
        },
      );
      _expectAllThree(
        runs,
        ways: _voiceWays,
        calls: const [],
        // The notifier was asked (its optimistic state moved) and found
        // nothing to send to.
        endState: 'on=true bri=128 connected=false',
      );
    });
  });

  group('on the Home screen, one controller', () {
    /// Taps the power circle, then drags and releases the brightness slider,
    /// on the real Home screen. Returns everything any repository was asked.
    Future<_Run> tapAndDrag(WidgetTester tester, {required bool fanOut}) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final run = _Run();
      final selected = _LoggedController('selected', run.calls);
      final c = ProviderContainer(overrides: [
        ...homeDashboardOverrides(repo: selected, controllers: const [_front]),
        selectedDeviceIpProvider.overrideWith((ref) => _front.ip),
        controllerRepositoryProvider.overrideWith((ref, target) {
          run.lookups.add('${target.controllerId}@${target.ip}');
          return target.ip == _front.ip
              ? selected
              : _LoggedController('other ${target.controllerId}', run.calls);
        }),
        wholeHouseFanOutProvider.overrideWithValue(fanOut),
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

      Future<void> settle() async {
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      expect(find.byIcon(Icons.power_settings_new), findsOneWidget);
      await tester.tap(find.byIcon(Icons.power_settings_new));
      await settle();
      expect(find.byType(Slider), findsOneWidget);
      await tester.drag(find.byType(Slider), const Offset(60, 0));
      await settle();

      final failure = c.read(wledCommandFailureProvider);
      if (failure != null) run.failures.add(failure.message);

      // Home's timers and the container must be gone before the body ends.
      await unmountHome(tester);
      await tester.pump(const Duration(milliseconds: 1));
      c.dispose();
      await tester.pump(const Duration(milliseconds: 1));
      return run;
    }

    testWidgets(
        'a power tap and a slider release are one write each to the one '
        'controller, with the switch off and with it on', (tester) async {
      final off = await tapAndDrag(tester, fanOut: false);
      final on = await tapAndDrag(tester, fanOut: true);

      for (final run in [off, on]) {
        // Home starts lit: the tap is an OFF, then the slider's value goes
        // out with that power state. Each write is followed by the notifier's
        // settle read. Nothing else is asked of any repository.
        expect(run.calls, hasLength(4), reason: '${run.calls}');
        expect(run.calls[0], 'selected applyJson {"on":false}');
        expect(run.calls[1], 'selected getState');
        expect(
          run.calls[2],
          matches(RegExp(r'^selected applyJson \{"on":false,"bri":\d+\}$')),
        );
        expect(run.calls[3], 'selected getState');
        expect(run.lookups, isEmpty);
        expect(run.failures, isEmpty);
      }
      expect(on.calls, off.calls, reason: 'the switch changes nothing here');
    });
  });

  test('the script exercises both shapes of power ON', () {
    // Guards the guard: if the relighting ON ever stopped being reached, the
    // comparison above would be weaker than it looks.
    expect(_expectedCalls.where((c) => c.contains('"seg"')), hasLength(1));
    expect(
      _expectedCalls.where((c) => c == 'selected applyJson {"on":true}'),
      hasLength(2),
    );
  });
}
