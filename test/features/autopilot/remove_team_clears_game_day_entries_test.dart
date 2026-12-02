// Removing a team also removes that team's upcoming Game Day calendar rows.
//
// "Remove team" stripped the profile arrays and deleted the team doc, and
// never touched `calendar_entries`. The generator only clears Game Day rows
// when it runs for an ENABLED team doc, so the removed team's upcoming rows
// stayed and the lease gate could still arm them.
//
// The real GameDayAutopilotNotifier.removeTeam, the real
// CalendarScheduleNotifier and the real CalendarEntryLeaseManager, over a
// fake Firestore (real UserService + TeamRegistrationService) and the lease
// manager's own fake controller. Nothing here reaches a device or a project.
//
// Rows are dated relative to the day the test runs, because the clear reads
// the wall clock for "today"; the boundary itself is pinned with a fixed day
// in game_day_rows_for_removed_team_test.dart.

import 'dart:async';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart' show User;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/app_providers.dart';
import 'package:nexgen_command/features/autopilot/game_day_autopilot_config.dart';
import 'package:nexgen_command/features/autopilot/game_day_autopilot_providers.dart';
import 'package:nexgen_command/features/autopilot/game_day_autopilot_service.dart'
    show AutopilotSession;
import 'package:nexgen_command/features/game_day/served_game_day.dart';
import 'package:nexgen_command/features/schedule/calendar_entry.dart';
import 'package:nexgen_command/features/schedule/calendar_entry_lease_manager.dart';
import 'package:nexgen_command/features/schedule/calendar_entry_set.dart';
import 'package:nexgen_command/features/schedule/calendar_entry_storage.dart';
import 'package:nexgen_command/features/schedule/calendar_providers.dart';
import 'package:nexgen_command/features/schedule/payload_sidecar.dart';
import 'package:nexgen_command/features/schedule/scope_sidecar.dart';
import 'package:nexgen_command/features/site/user_profile_providers.dart';
import 'package:nexgen_command/features/sports_alerts/models/sport_type.dart';
import 'package:nexgen_command/features/sports_alerts/services/team_registration_service.dart';
import 'package:nexgen_command/features/wled/wled_providers.dart';
import 'package:nexgen_command/features/wled/wled_repository.dart';
import 'package:nexgen_command/services/error_sink.dart';
import 'package:nexgen_command/services/user_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/home_dashboard_harness.dart'
    show SeededWledNotifier, kHomeLitState;

const _uid = 'test-uid';
const _chiefsSlug = 'nfl_chiefs';
const _royalsSlug = 'mlb_royals';
const _chiefs = 'Kansas City Chiefs';
const _royals = 'Kansas City Royals';

// ── Dates, relative to the run ──────────────────────────────────────────────

String _day(int offset) => calendarDateKey(
    DateTime.now().add(Duration(days: offset)));

final _fiveAgo = _day(-5);
final _yesterday = _day(-1);
final _tomorrow = _day(1);
final _inTwo = _day(2);
final _inThree = _day(3);
final _inFour = _day(4);

// ── Fakes ───────────────────────────────────────────────────────────────────

class _FakeUser extends Fake implements User {
  @override
  String get uid => _uid;
}

/// The real notifier with its timers left out: `build` is the only override,
/// so `removeTeam` and the clear are the shipped code.
class _GameDay extends GameDayAutopilotNotifier {
  @override
  Map<String, AutopilotSession> build() => const {};
}

/// A lit house whose poller only counts its pauses.
class _CountingPoller extends SeededWledNotifier {
  _CountingPoller() : super(kHomeLitState);
  int pauses = 0;
  int resumes = 0;
  @override
  void pausePolling() => pauses++;
  @override
  void resumePolling() => resumes++;
}

/// A UserService that records calendar saves and can be told how the load and
/// the save behave. Used where the test is about what is (not) written.
class _ScriptedUserService implements UserService {
  _ScriptedUserService({
    this.seed = const [],
    this.loadError,
    this.loadNeverCompletes = false,
    this.saveOk = true,
  });

  final List<CalendarEntry> seed;
  final Object? loadError;
  final bool loadNeverCompletes;
  bool saveOk;
  final List<CalendarEntrySet> saves = [];

  /// The three fields the last save handed to Firestore. The real
  /// `saveCalendarEntries` writes exactly this encoding of the set it is
  /// given, all three in one update.
  ({
    Map<String, Map<String, dynamic>> entries,
    Map<String, dynamic> scope,
    Map<String, dynamic> payload,
  }) get lastWrite => encodeCalendarEntriesWithScope(saves.last);

  @override
  Future<CalendarEntrySet> loadCalendarEntries(String userId) async {
    if (loadNeverCompletes) return Completer<CalendarEntrySet>().future;
    if (loadError != null) throw loadError!;
    return CalendarEntrySet.fromEntries(seed);
  }

  @override
  Future<bool> saveCalendarEntries(String userId, CalendarEntrySet set) async {
    saves.add(set);
    return saveOk;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A calendar whose single-entry delete throws — the clear blowing up outright.
class _ThrowingCalendar extends CalendarScheduleNotifier {
  _ThrowingCalendar(super.ref, super.userId);
  @override
  Future<bool> removeEntryById(String dateKey, String entryId) async =>
      throw StateError('calendar delete blew up');
}

class _FakeWledRepository extends WledRepository {
  final List<int> savedPresets = [];
  final List<Map<String, dynamic>> applyConfigCalls = [];

  /// The controller's timer table as it reads back: every row that is not
  /// all-zero (WLED drops the padding stubs).
  List<Map<String, dynamic>> table = [];

  /// Rows that fire a preset (a stub row carries `macro: 0`).
  List<Map<String, dynamic>> get armedRows =>
      [for (final t in table) if ((t['macro'] ?? 0) != 0) t];

  static List<Map<String, dynamic>> _compact(List<dynamic> ins) => [
        for (final t in ins.whereType<Map>())
          if (!((t['macro'] ?? 0) == 0 &&
              (t['hour'] ?? 0) == 0 &&
              (t['min'] ?? 0) == 0))
            Map<String, dynamic>.from(t),
      ];

  @override
  Future<bool> savePreset({
    required int presetId,
    required Map<String, dynamic> state,
    String? presetName,
  }) async {
    savedPresets.add(presetId);
    return true;
  }

  @override
  Future<bool> applyConfig(Map<String, dynamic> cfg) async {
    applyConfigCalls.add(Map<String, dynamic>.from(cfg));
    final ins = (cfg['timers'] as Map?)?['ins'];
    if (ins is List) table = _compact(ins);
    return true;
  }

  @override
  Future<Map<String, dynamic>?> getState() async => null;

  @override
  Future<bool> setState({
    bool? on,
    int? brightness,
    int? speed,
    Color? color,
    int? white,
    bool? forceRgbwZeroWhite,
  }) async =>
      true;

  @override
  Future<bool> applyJson(Map<String, dynamic> payload) async => true;

  @override
  Future<bool> uploadLedMapJson(String jsonContent) async => true;

  @override
  Future<bool> configureSyncReceiver() async => true;

  @override
  Future<bool> configureSyncSender({
    List<String> targets = const [],
    int ddpPort = 4048,
  }) async =>
      true;
}

class _Report {
  _Report(this.error, this.context);
  final Object error;
  final String context;
}

// ── Fixtures ────────────────────────────────────────────────────────────────

/// A Game Day row exactly as the autopilot writer stores it: no entry id of
/// its own (the legacy `primary`), the team named at the front of the note.
CalendarEntry _gameDay(
  String dateKey,
  String team, {
  String opponent = 'Opponent',
  bool scopedWithLook = false,
}) =>
    CalendarEntry(
      dateKey: dateKey,
      patternName: '$team Colors',
      color: const Color(0xFFCC0000),
      onTime: '19:00',
      offTime: '22:30',
      brightness: 90,
      type: CalendarEntryType.autopilot,
      autopilot: true,
      sourceTag: CalendarEntrySourceTag.gameDay,
      note: '$team vs $opponent — Game Day autopilot',
      channels: scopedWithLook ? const [0] : null,
      controllerId: scopedWithLook ? 'ctrl-1' : null,
      wledPayload: scopedWithLook
          ? const {
              'on': true,
              'bri': 200,
              'seg': [
                {'fx': 0, 'pal': 0},
              ],
            }
          : null,
    );

CalendarEntry _mine(String dateKey) => CalendarEntry(
      entryId: 'user_1',
      dateKey: dateKey,
      patternName: 'Birthday Blue',
      color: const Color(0xFF0033A0),
      onTime: '18:00',
      offTime: '23:00',
      brightness: 100,
      type: CalendarEntryType.user,
      autopilot: false,
    );

GameDayAutopilotConfig _config(String slug, String name, SportType sport,
        {bool enabled = true}) =>
    GameDayAutopilotConfig(
      teamSlug: slug,
      teamName: name,
      espnTeamId: '1',
      sport: sport,
      primaryColorValue: 0xFFCC0000,
      secondaryColorValue: 0xFFFFB612,
      enabled: enabled,
      createdAt: DateTime(2026, 9, 1),
      updatedAt: DateTime(2026, 9, 1),
    );

final _bothTeams = [
  _config(_chiefsSlug, _chiefs, SportType.nfl),
  _config(_royalsSlug, _royals, SportType.mlb),
];

/// The calendar most tests start from. Chiefs: one past night, tomorrow, and a
/// night in three days shared with the customer's own entry. Royals: one past
/// night and two upcoming.
List<CalendarEntry> _calendar() => [
      _gameDay(_fiveAgo, _chiefs),
      _gameDay(_yesterday, _royals),
      _gameDay(_tomorrow, _chiefs),
      _gameDay(_inTwo, _royals, scopedWithLook: true),
      _mine(_inThree),
      _gameDay(_inThree, _chiefs, scopedWithLook: true),
      _gameDay(_inFour, _royals),
    ];

// ── Harness ─────────────────────────────────────────────────────────────────

class _Harness {
  _Harness(this.c, this.db, this.repo, this.poller, this.reports);
  final ProviderContainer c;
  final FakeFirebaseFirestore db;
  final _FakeWledRepository repo;
  final _CountingPoller poller;
  final List<_Report> reports;

  _GameDay get gameDay =>
      c.read(gameDayAutopilotNotifierProvider.notifier) as _GameDay;
  CalendarScheduleNotifier get calendar =>
      c.read(calendarScheduleProvider.notifier);
  CalendarEntryLeaseManager get leases =>
      c.read(calendarEntryLeaseManagerProvider);

  /// The user-saved rows now in memory, as "date team-or-id" lines.
  List<String> rows() => [
        for (final e in calendar.state.allEntries)
          if (e.type != CalendarEntryType.holiday)
            '${e.dateKey} ${e.gameDayTeamName ?? e.entryId}',
      ];

  Future<Map<String, dynamic>> profile() async =>
      (await db.collection('users').doc(_uid).get()).data() ?? {};

  Future<List<String>> teamDocs() async {
    final snap = await db
        .collection('users')
        .doc(_uid)
        .collection('game_day_autopilot')
        .get();
    return snap.docs.map((d) => d.id).toList()..sort();
  }

  /// Remove the Chiefs and wait for the calendar clear it starts.
  Future<GameDayRemovalClear> removeChiefs() async {
    await gameDay.removeTeam(teamSlug: _chiefsSlug, teamName: _chiefs);
    return gameDay.debugLastRemovalClear!;
  }
}

/// Seeds the user document the way the app stores it: both teams in the three
/// profile arrays, a team doc each, and [stored] as `calendar_entries` with
/// its two sidecars.
Future<void> _seedFirestore(
  FakeFirebaseFirestore db,
  List<CalendarEntry> stored,
) async {
  final encoded =
      encodeCalendarEntriesWithScope(CalendarEntrySet.fromEntries(stored));
  await db.collection('users').doc(_uid).set({
    'sports_teams': [_chiefs, _royals],
    'sports_team_priority': [_chiefs, _royals],
    'game_day_team_priority': [_chiefsSlug, _royalsSlug],
    'calendar_entries': encoded.entries,
    kCalendarEntryScopeField: encoded.scope,
    kCalendarEntryPayloadField: encoded.payload,
  });
  for (final slug in [_chiefsSlug, _royalsSlug]) {
    await db
        .collection('users')
        .doc(_uid)
        .collection('game_day_autopilot')
        .doc(slug)
        .set({'team_slug': slug, 'enabled': true});
  }
}

Future<_Harness> _harness({
  List<CalendarEntry>? stored,
  UserService? users,
  List<GameDayAutopilotConfig>? configs,
  bool throwingCalendar = false,
}) async {
  final db = FakeFirebaseFirestore();
  await _seedFirestore(db, stored ?? _calendar());
  final repo = _FakeWledRepository();
  final poller = _CountingPoller();
  final reports = <_Report>[];

  final c = ProviderContainer(overrides: [
    authStateProvider.overrideWith((_) => Stream<User?>.value(_FakeUser())),
    userServiceProvider
        .overrideWithValue(users ?? UserService(firestore: db)),
    teamRegistrationServiceProvider
        .overrideWithValue(TeamRegistrationService(firestore: db)),
    gameDayAutopilotConfigsProvider
        .overrideWith((_) => Stream.value(configs ?? _bothTeams)),
    gameDayAutopilotNotifierProvider.overrideWith(_GameDay.new),
    _errorReporterOverride(reports),
    wledStateProvider.overrideWith(() => poller),
    wledRepositoryProvider.overrideWithValue(repo),
    // The lease manager, as delete_entry_by_id_test.dart sets it up.
    calendarLeaseSchedulesHydratedProvider.overrideWithValue(true),
    calendarLeaseScheduleSlotDemandProvider.overrideWith((_) => 0),
    calendarLeaseEntriesProvider.overrideWith((_) => const []),
    calendarLeaseLiveWritesEnabledSyncProvider.overrideWithValue(true),
    // No server-run Game Day here: the phone path leases as usual.
    servedGameDayEntryTestProvider
        .overrideWithValue((_, __) => ServedVerdict.notServed),
    if (throwingCalendar)
      calendarScheduleProvider.overrideWith((ref) => _ThrowingCalendar(ref, _uid)),
  ]);
  addTearDown(c.dispose);

  final authSub = c.listen(authStateProvider, (_, __) {});
  addTearDown(authSub.close);
  await c.read(authStateProvider.future);
  final configsSub = c.listen(gameDayAutopilotConfigsProvider, (_, __) {});
  addTearDown(configsSub.close);
  await c.read(gameDayAutopilotConfigsProvider.future);

  final leases = c.read(calendarEntryLeaseManagerProvider);
  leases.readTimerRowsFn = (_) async =>
      [for (final t in repo.table) Map<String, dynamic>.from(t)];
  await leases.initialize();

  // Build the calendar and let its Firestore read land.
  c.read(calendarScheduleProvider.notifier);
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);

  return _Harness(c, db, repo, poller, reports);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('removing a team clears its upcoming Game Day rows', () {
    test('its upcoming rows go, its past row stays, and the other team and '
        "the customer's own entry are untouched", () async {
      final h = await _harness();
      expect(h.calendar.loadedFromFirestore, isTrue);
      expect(h.rows(), [
        '$_fiveAgo $_chiefs',
        '$_yesterday $_royals',
        '$_tomorrow $_chiefs',
        '$_inTwo $_royals',
        '$_inThree user_1',
        '$_inThree $_chiefs',
        '$_inFour $_royals',
      ]);

      final result = await h.removeChiefs();

      expect(result.outcome, GameDayRemovalClearOutcome.cleared);
      expect(result.removed, 2);
      expect(result.leftUnattributed, 0);
      expect(h.rows(), [
        '$_fiveAgo $_chiefs',
        '$_yesterday $_royals',
        '$_inTwo $_royals',
        '$_inThree user_1',
        '$_inFour $_royals',
      ]);
      expect(h.reports, isEmpty);

      // The removal itself: the three arrays and the team doc.
      final p = await h.profile();
      expect(p['sports_teams'], [_royals]);
      expect(p['sports_team_priority'], [_royals]);
      expect(p['game_day_team_priority'], [_royalsSlug]);
      expect(await h.teamDocs(), [_royalsSlug]);
    });

    test('the calendar save and both sidecars lose the removed keys and keep '
        "the other team's", () async {
      // Asserted on what the save is handed, not on the fake's stored
      // document: fake_cloud_firestore MERGES a map field on `update`, where
      // Firestore replaces it, so a removed key would linger in the fake.
      final users = _ScriptedUserService(seed: _calendar());
      final h = await _harness(users: users);
      final before = encodeCalendarEntriesWithScope(h.calendar.state
          .where((e) => e.type != CalendarEntryType.holiday));
      expect(before.entries.keys.toSet(), {
        _fiveAgo,
        _yesterday,
        _tomorrow,
        _inTwo,
        '$_inThree#user_1',
        _inThree,
        _inFour,
      });
      // The Chiefs night in three days and the Royals night in two each carry
      // a channel scope and a look, so each has a row in both sidecars.
      expect(before.scope.keys.toSet(), {_inTwo, _inThree});
      expect(before.payload.keys.toSet(), {_inTwo, _inThree});

      final result = await h.removeChiefs();

      expect(result.outcome, GameDayRemovalClearOutcome.cleared);
      expect(users.saves, hasLength(2), reason: 'one save per removed row');
      final after = users.lastWrite;
      expect(after.entries.keys.toSet(),
          {_fiveAgo, _yesterday, _inTwo, _inThree, _inFour});
      // The customer's entry is now that night's only row, under the plain key.
      expect(after.entries[_inThree]!['entryId'], 'user_1');
      expect(after.entries[_inThree]!['sourceTag'], isNull);
      expect(after.entries[_fiveAgo]!['note'], startsWith(_chiefs),
          reason: 'the past Chiefs night is history and stays');

      expect(after.scope.keys.toSet(), {_inTwo},
          reason: "the removed night's scope row is dropped; the Royals' stays");
      expect(after.payload.keys.toSet(), {_inTwo},
          reason: "the removed night's look row is dropped; the Royals' stays");
    });

    test('a leased night is released on the controller, not left armed',
        () async {
      final h = await _harness();
      // Tomorrow's Chiefs night is inside the lease window: arm it.
      final armed = await h.leases.handleEntryCreated(_gameDay(_tomorrow, _chiefs));
      expect(armed.outcome, LeaseOutcome.leased);
      expect(h.leases.leaseFor(_tomorrow), isNotNull);
      expect(h.repo.armedRows, hasLength(1),
          reason: 'one armed timer row on the device');
      final cfgBefore = h.repo.applyConfigCalls.length;

      final result = await h.removeChiefs();

      expect(result.outcome, GameDayRemovalClearOutcome.cleared);
      expect(h.leases.leaseFor(_tomorrow), isNull);
      expect(h.repo.armedRows, isEmpty,
          reason: 'the timer row is zeroed with the calendar row');
      expect(h.repo.applyConfigCalls.length, cfgBefore + 1);
      expect(h.poller.pauses, 1);
      expect(h.poller.resumes, 1, reason: 'the poller is always released');
    });

    test("removing the other team clears only ITS upcoming rows", () async {
      final h = await _harness();
      await h.gameDay.removeTeam(teamSlug: _royalsSlug, teamName: _royals);
      final result = await h.gameDay.debugLastRemovalClear!;

      expect(result.removed, 2);
      expect(h.rows(), [
        '$_fiveAgo $_chiefs',
        '$_yesterday $_royals',
        '$_tomorrow $_chiefs',
        '$_inThree user_1',
        '$_inThree $_chiefs',
      ]);
    });
  });

  group('nothing changed → nothing written', () {
    test('a team with no upcoming rows makes no calendar save', () async {
      final users = _ScriptedUserService(seed: [
        _gameDay(_fiveAgo, _chiefs),
        _gameDay(_tomorrow, _royals),
      ]);
      final h = await _harness(users: users);

      final result = await h.removeChiefs();

      expect(result.outcome, GameDayRemovalClearOutcome.nothingToClear);
      expect(users.saves, isEmpty);
      expect(h.repo.applyConfigCalls, isEmpty);
      expect(h.poller.pauses, 0);
      expect(h.reports, isEmpty);
      expect(await h.teamDocs(), [_royalsSlug]);
    });
  });

  group('a calendar that was not loaded is never written', () {
    test('the load FAILED → the clear is skipped and writes nothing, even '
        'with matching rows in memory', () async {
      final users = _ScriptedUserService(loadError: StateError('offline'));
      final h = await _harness(users: users);
      expect(h.calendar.loadedFromFirestore, isFalse);
      // Rows written this session sit in memory over a calendar that never
      // loaded. Saving from here would replace the stored calendar.
      await h.calendar.applyEntries([_gameDay(_inFour, _chiefs)]);
      expect(h.rows(), ['$_inFour $_chiefs']);
      users.saves.clear();
      final cfgBefore = h.repo.applyConfigCalls.length;

      final result = await h.removeChiefs();

      expect(result.outcome, GameDayRemovalClearOutcome.skippedNotLoaded);
      expect(users.saves, isEmpty);
      expect(h.repo.applyConfigCalls.length, cfgBefore);
      expect(h.rows(), ['$_inFour $_chiefs'], reason: 'state is left alone');
      expect(h.reports, isEmpty, reason: 'a skip is not a failure');
      // The removal itself still happened.
      expect(await h.teamDocs(), [_royalsSlug]);
      expect((await h.profile())['sports_teams'], [_royals]);
    });

    test('the load has not finished (state unknown) → skipped, nothing '
        'written', () async {
      final users = _ScriptedUserService(loadNeverCompletes: true);
      final h = await _harness(users: users);
      expect(h.calendar.loadedFromFirestore, isFalse);

      final result = await h.removeChiefs();

      expect(result.outcome, GameDayRemovalClearOutcome.skippedNotLoaded);
      expect(users.saves, isEmpty);
      expect(h.repo.applyConfigCalls, isEmpty);
      expect(await h.teamDocs(), [_royalsSlug]);
    });
  });

  group('a clear that fails does not block the removal', () {
    test('the calendar save is refused → the team is still removed, and the '
        'failure is reported through the error sink', () async {
      final users = _ScriptedUserService(seed: _calendar(), saveOk: false);
      final h = await _harness(users: users);

      // Completes normally: no throw reaches the caller.
      await h.gameDay.removeTeam(teamSlug: _chiefsSlug, teamName: _chiefs);
      final result = await h.gameDay.debugLastRemovalClear!;

      expect(result.outcome, GameDayRemovalClearOutcome.failed);
      expect(result.removed, 0);
      expect(h.reports, hasLength(1));
      expect(h.reports.single.context, 'removeTeam/clearGameDayEntries');
      expect(h.reports.single.error.toString(), contains(_chiefsSlug));
      // The removal is complete regardless.
      expect(await h.teamDocs(), [_royalsSlug]);
      final p = await h.profile();
      expect(p['sports_teams'], [_royals]);
      expect(p['game_day_team_priority'], [_royalsSlug]);
    });

    test('the clear throws outright → removeTeam still returns, the team is '
        'removed, and the throw is reported', () async {
      final h = await _harness(throwingCalendar: true);
      // The throwing calendar loads like the real one.
      expect(h.calendar.loadedFromFirestore, isTrue);

      await h.gameDay.removeTeam(teamSlug: _chiefsSlug, teamName: _chiefs);
      final result = await h.gameDay.debugLastRemovalClear!;

      expect(result.outcome, GameDayRemovalClearOutcome.failed);
      expect(h.reports, hasLength(1));
      expect(h.reports.single.context, 'removeTeam/clearGameDayEntries');
      expect(h.reports.single.error, isA<StateError>());
      expect(h.poller.resumes, h.poller.pauses,
          reason: 'a throw mid-clear must not leave the poller paused');
      expect(await h.teamDocs(), [_royalsSlug]);
      expect((await h.profile())['sports_teams'], [_royals]);
    });

    test('removeTeam does not wait for the clear', () async {
      // A save that never answers: the removal must still finish.
      final users = _HangingSaveUserService(seed: _calendar());
      final h = await _harness(users: users);

      await h.gameDay
          .removeTeam(teamSlug: _chiefsSlug, teamName: _chiefs)
          .timeout(const Duration(seconds: 5));

      expect(await h.teamDocs(), [_royalsSlug]);
      // Let the un-awaited clear reach its (hanging) save.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(users.saveStarted, isTrue,
          reason: 'the clear did start; it is simply not awaited');
    });
  });

  group('a display name two sports share (Edit Profile removes both)', () {
    const tigers = 'Missouri Tigers';
    final both = [
      _config('ncaa_missouri', tigers, SportType.ncaaFB),
      _config('ncaamb_missouri', tigers, SportType.ncaaMB),
    ];

    test('one sport removed while the other is still enabled → the rows are '
        'left and counted, nothing written', () async {
      final users = _ScriptedUserService(seed: [_gameDay(_tomorrow, tigers)]);
      final h = await _harness(users: users, configs: both);

      final result = await h.gameDay.clearUpcomingEntriesForRemovedTeam(
          teamSlugs: ['ncaa_missouri'], teamName: tigers);

      expect(result.outcome, GameDayRemovalClearOutcome.nothingToClear);
      expect(result.leftUnattributed, 1);
      expect(users.saves, isEmpty);
      expect(h.rows(), ['$_tomorrow $tigers']);
    });

    test('both sports removed in one call → the rows go', () async {
      final users = _ScriptedUserService(seed: [_gameDay(_tomorrow, tigers)]);
      final h = await _harness(users: users, configs: both);

      final result = await h.gameDay.clearUpcomingEntriesForRemovedTeam(
          teamSlugs: ['ncaa_missouri', 'ncaamb_missouri'], teamName: tigers);

      expect(result.outcome, GameDayRemovalClearOutcome.cleared);
      expect(result.removed, 1);
      expect(h.rows(), isEmpty);
      expect(users.saves, hasLength(1));
    });
  });
}

/// A calendar save that never completes (a phone that went offline mid-way).
class _HangingSaveUserService extends _ScriptedUserService {
  _HangingSaveUserService({super.seed});
  bool saveStarted = false;

  @override
  Future<bool> saveCalendarEntries(String userId, CalendarEntrySet set) {
    saveStarted = true;
    return Completer<bool>().future;
  }
}

/// The error sink, recorded.
Override _errorReporterOverride(List<_Report> into) =>
    errorReporterProvider.overrideWithValue(({
      required Object error,
      required StackTrace? stack,
      required String context,
    }) async {
      into.add(_Report(error, context));
    });
