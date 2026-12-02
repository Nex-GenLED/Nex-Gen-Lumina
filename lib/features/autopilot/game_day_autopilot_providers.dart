// lib/features/autopilot/game_day_autopilot_providers.dart
//
// Riverpod providers for the individual-user Game Day Autopilot feature.
//
// Wires together:
//   - GameDayAutopilotConfig (Firestore persistence)
//   - GameDayAutopilotService (pre-game / live / post-game logic)
//   - EspnApiService + GameScheduleService (ESPN polling)
//   - WledNotifier (applying payloads to the device)
//   - AutopilotProfile.preferredEffectStyles (design auto-selection)

import 'package:nexgen_command/features/sports_alerts/services/celebration_length.dart';
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app_providers.dart';
import '../../models/roofline_segment.dart';
import '../../services/error_sink.dart';
import '../game_day/game_day_design_write.dart';
import '../game_day/game_day_server_status_provider.dart'
    show gameDayServerStatusProvider, gameDayServerStatusSyncProvider;
import '../design/roofline_config_providers.dart';
import '../neighborhood/services/channel_participation_resolver.dart';
import '../neighborhood/services/path1_game_day_snapshot.dart';
import '../neighborhood/services/sync_event_background_persistence.dart';
import '../schedule/calendar_entry.dart';
import '../schedule/schedule_providers.dart';
import '../schedule/calendar_providers.dart';
import '../schedule/schedule_priority_resolver.dart';
import '../site/user_profile_providers.dart';
import '../sports_alerts/data/team_colors.dart';
import '../sports_alerts/models/game_state.dart' show GameStatus;
import '../sports_alerts/models/score_alert_config.dart';
import '../sports_alerts/services/espn_api_service.dart';
import '../sports_alerts/services/game_schedule_service.dart';
import '../sports_alerts/services/sports_alerts_lazy_migrator.dart';
import '../sports_alerts/services/team_registration_service.dart';
import '../wled/wled_providers.dart';
import '../wled/zone_providers.dart';
import 'autopilot_providers.dart';
import 'game_day_autopilot_config.dart';
import 'game_day_autopilot_service.dart';
import 'game_day_background_persistence.dart';
import 'game_day_refresh_result.dart';
import 'team_priority.dart';
import '../wled/participation_denormalizer.dart';

// ---------------------------------------------------------------------------
// Service singletons
// ---------------------------------------------------------------------------

final _espnApiProvider = Provider<EspnApiService>((ref) {
  final svc = EspnApiService();
  ref.onDispose(svc.dispose);
  return svc;
});

final _gameScheduleProvider = Provider<GameScheduleService>((ref) {
  final svc = GameScheduleService();
  ref.onDispose(svc.dispose);
  return svc;
});

/// +114 — is a FOLLOWED team's game in progress, or starting within its lead
/// time plus an hour? Used by the on-connect ladder repair's "never during a
/// live game" guard (base_ladder_repair.dart). Returns a short reason, or null.
///
/// ONE SIGNAL AMONG SEVERAL, NEVER THE ONLY GUARD. ESPN failures surface here
/// as "no game" (both lookups swallow errors), so a dead feed cannot be told
/// from a quiet night. The calendar windows, the live sessions and (once read)
/// the server status are checked beside it; this one exists because a game
/// already under way at a cold open has no autopilot session yet.
final followedGameLiveReasonProvider =
    Provider<Future<String?> Function()>((ref) {
  return () async {
    final configs = ref.read(enabledAutopilotConfigsProvider);
    final espn = ref.read(_espnApiProvider);
    final schedule = ref.read(_gameScheduleProvider);
    for (final c in configs) {
      try {
        final g = await espn.fetchTeamGame(c.sport, c.espnTeamId);
        if (g != null &&
            (g.status == GameStatus.inProgress ||
                g.status == GameStatus.halftime)) {
          return '${c.teamName} game in progress';
        }
        if (await schedule.hasGameSoon(c.espnTeamId, c.sport,
            minutes: c.effectiveLeadTimeMinutes + 60)) {
          return '${c.teamName} game starts soon';
        }
      } catch (_) {
        // One team's lookup failing must not hide another's live game.
      }
    }
    return null;
  };
});

/// The core autopilot service instance.
final gameDayAutopilotServiceProvider =
    Provider<GameDayAutopilotService>((ref) {
  final svc = GameDayAutopilotService(
    espnApi: ref.watch(_espnApiProvider),
    scheduleService: ref.watch(_gameScheduleProvider),
  );

  // Wire the payload callback to the WLED repository.
  //
  // PART A — the apply is now AWAITED and its result inspected. Previously
  // `repo.applyJson(payload)` was called without `await`, so this try/catch
  // caught only synchronous throws and an apply that timed out reported
  // nothing at all (audit/GAMEDAY_WEDGE_U1_U6.md §2).
  svc.onApplyPayload = (payload) async {
    final repo = ref.read(wledRepositoryProvider);
    if (repo == null) {
      debugPrint('[GameDayAutopilot] No WLED repository available');
      throw StateError('No WLED repository available');
    }
    // PART B — POLLING PAUSE FOR THE APPLY (audit/GAMEDAY_WEDGE_U1_U6.md §2).
    //
    // Same pattern _doPopulateCalendars uses ~930 lines below, for the same
    // reason: an unpaced write racing the ~1.5s getState poller puts the POST
    // and roughly ten concurrent GETs on the controller inside one 15s window.
    // The populate path was taught to pause; this apply — which fires
    // UNATTENDED on a game clock — never was.
    //
    // resume lives in the finally so a failed apply cannot leave the dashboard
    // permanently un-polled. The depth counter makes nesting safe.
    final poller = ref.read(wledStateProvider.notifier);
    poller.pausePolling();
    final bool ok;
    try {
      ok = await repo.applyJson(payload);
    } finally {
      poller.resumePolling();
    }
    // applyJson returns FALSE on timeout/non-2xx rather than throwing, so a
    // silent false is the failure mode this path actually sees. Convert it
    // into something onApplyFailure can report.
    if (!ok) {
      throw StateError('WLED apply returned false (device write failed)');
    }
  };

  // +114 (D3) — server-run teams are observed, never applied or resumed.
  // Read per decision; loading/error/stale all read as "none served", which
  // is the 112 behaviour.
  svc.onGetServedTeams = () =>
      ref.read(gameDayServerStatusSyncProvider).servedTeamsAt(DateTime.now());

  svc.onApplyFailure = (design, error, stack) {
    debugPrint('[GameDayAutopilot] APPLY FAILED for "${design.designName}": '
        '$error');
    debugPrint('[GameDayAutopilot] stack: $stack');
  };

  svc.onResumeNormalSchedule = () {
    debugPrint('[GameDayAutopilot] Resuming normal schedule / turning off');
    // Turn off as default post-game behavior. The autopilot scheduler
    // will pick up the next scheduled event on its next cycle.
    try {
      ref.read(wledStateProvider.notifier).togglePower(false);
    } catch (e) {
      debugPrint('[GameDayAutopilot] Failed to turn off: $e');
    }
  };

  svc.onWriteCalendarEntries = (entries) async {
    try {
      final notifier = ref.read(calendarScheduleProvider.notifier);
      final existing = ref.read(calendarScheduleProvider);

      // Phase 1 priority resolver: silently drop incoming Game Day
      // entries that would overwrite a strictly higher-priority entry
      // already on that date (user-set or holiday). Equal-priority
      // overwrites (Game Day re-running for an existing date) and
      // strictly lower-priority overwrites are kept. See
      // SchedulePriorityResolver for the 5-tier hierarchy and the
      // Phase 2 segment-composition handoff.
      // A1: the resolver's 5-tier hierarchy is defined over one entry per
      // date (schedule_priority_resolver.dart). `.primaries` preserves that
      // exactly. Letting a Game Day coexist with a lower-priority entry on
      // the same night is a precedence change, and precedence is Prompt 4.
      final filtered = SchedulePriorityResolver.filterIncoming(
        incoming: entries,
        existing: existing.primaries,
      );
      if (filtered.dropped.isNotEmpty) {
        debugPrint('[GameDayAutopilot] Priority resolver dropped '
            '${filtered.dropped.length} entries:');
        for (final d in filtered.dropped) {
          debugPrint('  - ${d.entry.dateKey}: ${d.reason}');
        }
      }
      if (filtered.kept.isEmpty) return true;

      return await notifier.applyEntries(filtered.kept);
    } catch (e) {
      debugPrint('[GameDayAutopilot] Failed to write calendar entries: $e');
      return false;
    }
  };

  svc.onGetUserLocation = () {
    try {
      final profileAsync = ref.read(currentUserProfileProvider);
      final profile = profileAsync.maybeWhen(
        data: (p) => p,
        orElse: () => null,
      );
      if (profile?.latitude == null || profile?.longitude == null) {
        return null;
      }
      return (lat: profile!.latitude!, lon: profile.longitude!);
    } catch (e) {
      debugPrint('[GameDayAutopilot] Failed to get user location: $e');
      return null;
    }
  };

  svc.onGetPreferredStyles = () {
    try {
      return ref.read(preferredEffectStylesProvider);
    } catch (e) {
      debugPrint('[GameDayAutopilot] Failed to read preferred styles: $e');
      return const [];
    }
  };

  // The hierarchy. SLUGS — see the header note on GameDayPriorityResolver;
  // handing it `sportsTeamPriorityProvider` (display names) would make every
  // rank lookup miss and silently restore first-come-first-served.
  svc.onGetTeamPriority = () {
    try {
      return ref.read(gameDayTeamPriorityProvider);
    } catch (e) {
      debugPrint('[GameDayAutopilot] Failed to read team priority: $e');
      return const [];
    }
  };

  svc.onResolveParticipatingChannels = (config) {
    try {
      final rooflineAsync = ref.read(currentRooflineConfigProvider);
      final segments = rooflineAsync.maybeWhen(
        data: (c) => c?.segments ?? const <RooflineSegment>[],
        orElse: () => const <RooflineSegment>[],
      );
      final deviceChannelIds =
          ref.read(deviceChannelsProvider).map((c) => c.id).toList();
      // Explicit precedence: a per-config choice (dead schema today — no UI
      // writes it) is more specific than the account-wide override, so it wins
      // when both exist. The override is the dashboard include-back; without
      // it here, a Game Day resolve would re-derive from geometry and write the
      // user's re-included channel straight back out of the cache.
      final override = peekParticipationOverride();
      final resolved = resolveParticipatingChannels(
        explicit: config.participatingChannelIndices ?? override,
        segments: segments,
        allDeviceChannelIds: deviceChannelIds,
      );
      // Persist for the background isolate (Bundle 4 reads this).
      // Fire-and-forget — never block payload construction on the
      // SharedPreferences write.
      unawaited(saveLocalParticipatingChannels(resolved));
      // S3b: publish to Firestore so a SERVER-side fire can honour the same
      // set. The local cache above is unreachable from a Cloud Function —
      // `allDeviceChannelIds` comes from /json/cfg, which is LAN-only. Without
      // this a cloud Game Day fire lights every channel or falls back to
      // segment 0. Also fire-and-forget; never fatal.
      unawaited(publishParticipatingChannels(
        controllerId: ref.read(selectedControllerIdProvider),
        resolved: resolved,
        deviceChannelIds: deviceChannelIds,
        source: 'game_day',
        explicitOverride: config.participatingChannelIndices != null ||
            override != null,
      ));
      return resolved;
    } catch (e) {
      debugPrint(
        '[GameDayAutopilot] Failed to resolve participating channels: $e',
      );
      return null;
    }
  };

  svc.onGetCalendarEntry = (dateKey) {
    try {
      final entries = ref.read(calendarScheduleProvider);
      return entries[dateKey];
    } catch (e) {
      debugPrint('[GameDayAutopilot] Failed to read calendar entry: $e');
      return null;
    }
  };

  ref.onDispose(svc.dispose);
  return svc;
});

// ---------------------------------------------------------------------------
// Firestore CRUD for GameDayAutopilotConfig
// ---------------------------------------------------------------------------

/// Stream of all GameDayAutopilotConfig documents for the current user.
///
/// Before the first read we run the one-time Sports Alerts adoption, so a user
/// whose teams still live only in the retired `sports_alert_configs` prefs
/// store sees them as Game Day teams rather than losing them when that surface
/// goes away (audit/SPORTS_ALERTS_SYNC_AUDIT.md §4.2). Same shape as
/// `userSchedulesStreamProvider` (schedule_providers.dart:57-73): migrate, then
/// read. A migration failure is logged, never surfaced — we fall through and
/// read the subcollection as-is, and the unstamped marker retries next launch.
/// The Firestore instance the Game Day plan is written to. The body only runs
/// when read, so a test that overrides it never touches Firebase. Used by
/// [GameDayAutopilotNotifier.saveDesign]; the other writers still reach for
/// `FirebaseFirestore.instance` directly.
final gameDayFirestoreProvider =
    Provider<FirebaseFirestore>((_) => FirebaseFirestore.instance);

final gameDayAutopilotConfigsProvider =
    StreamProvider<List<GameDayAutopilotConfig>>((ref) async* {
  final user = ref.watch(authStateProvider).maybeWhen(
        data: (u) => u,
        orElse: () => null,
      );
  if (user == null) {
    yield const [];
    return;
  }

  try {
    await ref.read(sportsAlertsLazyMigratorProvider).ensureMigrated(user.uid);
  } catch (e) {
    debugPrint('gameDayAutopilotConfigs: sports-alerts adoption failed — $e '
        '(reading Game Day as-is)');
  }

  yield* FirebaseFirestore.instance
      .collection('users')
      .doc(user.uid)
      .collection('game_day_autopilot')
      .snapshots()
      .map((snap) => snap.docs
          .map((doc) => GameDayAutopilotConfig.fromFirestore(doc.data()))
          .toList());
});

/// Stream of enabled configs only (for the evaluation loop).
final enabledAutopilotConfigsProvider =
    Provider<List<GameDayAutopilotConfig>>((ref) {
  final configsAsync = ref.watch(gameDayAutopilotConfigsProvider);
  return configsAsync.maybeWhen(
    data: (configs) => configs.where((c) => c.enabled).toList(),
    orElse: () => const [],
  );
});

// ---------------------------------------------------------------------------
// Team priority (the hierarchy)
// ---------------------------------------------------------------------------

/// The user's ordered team SLUG list — who wins when two games overlap.
///
/// Healed on every read: the stored `game_day_team_priority` is reconciled
/// against the display-name array the user has actually arranged and against
/// the configs that exist, so an account that has never written the slug
/// field still gets a correct, ordered answer immediately. See
/// [healGameDayTeamPriority] for the rules.
///
/// Reading is free and idempotent. Persisting the healed value is a separate,
/// deliberate step — [gameDayTeamPriorityHealProvider].
final gameDayTeamPriorityProvider = Provider<List<String>>((ref) {
  final profile = ref.watch(currentUserProfileProvider).valueOrNull;
  final configs =
      ref.watch(gameDayAutopilotConfigsProvider).valueOrNull ?? const [];
  if (profile == null) return const [];

  // Sorted = Firestore document-id order, which is the order both the
  // evaluate loop and the populate loop already walk. Sorting explicitly
  // rather than trusting stream order keeps the appended tail deterministic.
  final configSlugs = configs.map((c) => c.teamSlug).toList()..sort();

  return healGameDayTeamPriority(
    storedSlugs: profile.gameDayTeamPriority,
    // Fall back to the unordered `sports_teams` mirror when the ordered array
    // is empty, exactly as `sportsTeamPriorityProvider` does — an account that
    // never reordered still has its teams in the order they were added.
    profileNames: profile.sportsTeamPriority.isNotEmpty
        ? profile.sportsTeamPriority
        : profile.sportsTeams,
    configSlugs: configSlugs,
  );
});

/// HEAL-ON-READ. Persist the derived slug ordering to the signed-in user's
/// OWN profile document, once, when it differs from what is stored.
///
/// Watched by the Game Day screen, so it runs when a user actually opens the
/// feature — the same lazy shape the pixel-map heal uses. There is
/// deliberately no bulk backfill: no account is written except the one whose
/// session is running, and nothing runs for a signed-out user.
///
/// Convergence: the write updates the profile stream, the provider above
/// recomputes, the healed value now equals the stored value, and no further
/// write is owed. [_lastHealWritten] guards the round-trip window so a second
/// stream tick carrying the pre-write value cannot queue a duplicate write.
final gameDayTeamPriorityHealProvider = Provider<void>((ref) {
  final profile = ref.watch(currentUserProfileProvider).valueOrNull;
  final healed = ref.watch(gameDayTeamPriorityProvider);
  if (profile == null) return;
  // Nothing to heal before the configs have loaded; an empty derived list on
  // an account that HAS teams would otherwise look like a legitimate clear.
  if (healed.isEmpty) return;
  if (!priorityNeedsHeal(
    storedSlugs: profile.gameDayTeamPriority,
    healedSlugs: healed,
  )) {
    return;
  }
  final signature = '${profile.id}|${healed.join(",")}';
  if (_lastHealWritten == signature) return;
  _lastHealWritten = signature;

  unawaited(() async {
    try {
      await ref
          .read(teamRegistrationServiceProvider)
          .writeHealedGameDayPriority(uid: profile.id, slugs: healed);
      debugPrint('[GameDayPriority] healed game_day_team_priority → '
          '${healed.join(", ")}');
    } catch (e) {
      // Non-fatal: the reader above still returns the healed order in memory,
      // so the hierarchy works this session even if the write failed. Clear
      // the memo so a later read can retry.
      _lastHealWritten = null;
      debugPrint('[GameDayPriority] heal write failed: $e');
    }
  }());
});

/// Signature of the last heal write attempted, so the round-trip between the
/// write and the profile stream echoing it back cannot produce a second write.
String? _lastHealWritten;

// ---------------------------------------------------------------------------
// Background persistence: SharedPreferences bridge for the background isolate
// ---------------------------------------------------------------------------

/// Side-effect provider: persists Game Day configs and user context to
/// SharedPreferences so the background worker can read them when the app
/// is closed. Watches all upstream state — any change triggers a re-save.
///
/// Kept alive by [gameDayBackgroundPersistenceKeepAliveProvider] which is
/// watched from main_scaffold.dart.
final _gameDayBackgroundPersistenceProvider = Provider<void>((ref) {
  // Resolve participation inputs once (roofline + device channels) so each
  // persisted config carries its RESOLVED participating channel set for the
  // background isolate (#29). Watching both means this re-runs — and
  // re-persists with the correct set — once device channels finish loading.
  final rooflineAsync = ref.watch(currentRooflineConfigProvider);
  final segments = rooflineAsync.maybeWhen(
    data: (c) => c?.segments ?? const <RooflineSegment>[],
    orElse: () => const <RooflineSegment>[],
  );
  final deviceChannelIds =
      ref.watch(deviceChannelsProvider).map((c) => c.id).toList();

  // Persist configs on any change
  final configsAsync = ref.watch(gameDayAutopilotConfigsProvider);
  // Same precedence as the live resolve site above. The background isolate has
  // its own module memory, so it re-reads the override from SharedPreferences
  // itself; this peek only affects what gets baked into the persisted configs.
  final override = ref.watch(participationOverrideProvider);

  configsAsync.whenData((configs) {
    final bgConfigs = configs.map((config) {
      final resolved = resolveParticipatingChannels(
        explicit: config.participatingChannelIndices ?? override,
        segments: segments,
        allDeviceChannelIds: deviceChannelIds,
      );
      // null = legacy fallback (worker keeps the single-seg payload → lights
      // ch1) when there's no explicit choice AND nothing meaningful resolved
      // (no channel info yet, or roofline excludes all) — never go dark from
      // incomplete data. An explicit user opt-out ([]) is honored verbatim so
      // the worker skip-applies.
      final List<int>? channelIds = config.participatingChannelIndices != null
          ? resolved
          : (resolved.isEmpty ? null : resolved);
      return BackgroundGameDayAutopilotConfig.fromConfig(
        config,
        participatingChannelIds: channelIds,
      );
    }).toList();
    unawaited(saveGameDayConfigsForBackground(bgConfigs));
  });

  // Persist user team priority
  final teamPriority = ref.watch(sportsTeamPriorityProvider);
  unawaited(saveUserTeamPriority(teamPriority));

  // Persist user preferred styles
  final preferredStyles = ref.watch(preferredEffectStylesProvider);
  unawaited(saveUserPreferredStyles(preferredStyles));

  // Persist user location and UID from profile
  final profileAsync = ref.watch(currentUserProfileProvider);
  profileAsync.whenData((profile) {
    if (profile?.latitude != null && profile?.longitude != null) {
      unawaited(saveUserLocation(BackgroundUserLocation(
        latitude: profile!.latitude!,
        longitude: profile.longitude!,
      )));
    } else {
      unawaited(saveUserLocation(null));
    }
    unawaited(saveGameDayUserUid(profile?.id));
  });
});

/// Public provider to keep the background persistence side-effect alive.
/// Watch from a top-level widget (main_scaffold.dart).
final gameDayBackgroundPersistenceKeepAliveProvider = Provider<void>((ref) {
  ref.watch(_gameDayBackgroundPersistenceProvider);
});

/// Whether a specific team has autopilot enabled.
final teamAutopilotEnabledProvider =
    Provider.family<bool, String>((ref, teamSlug) {
  final configsAsync = ref.watch(gameDayAutopilotConfigsProvider);
  return configsAsync.maybeWhen(
    data: (configs) =>
        configs.any((c) => c.teamSlug == teamSlug && c.enabled),
    orElse: () => false,
  );
});

/// Get a specific team's autopilot config.
final teamAutopilotConfigProvider =
    Provider.family<GameDayAutopilotConfig?, String>((ref, teamSlug) {
  final configsAsync = ref.watch(gameDayAutopilotConfigsProvider);
  return configsAsync.maybeWhen(
    data: (configs) {
      final matches = configs.where((c) => c.teamSlug == teamSlug);
      return matches.isEmpty ? null : matches.first;
    },
    orElse: () => null,
  );
});

/// Convergence-Phase-2b: Path 2 reads a team's canonical Path 1
/// [GameDayAutopilotConfig] as a 3-state [Path1SnapshotResolution].
///
/// Returns one of:
///   - [Path1SnapshotLoading] — the underlying Firestore stream has
///     not yet resolved. Callers MUST NOT collapse this to "absent"
///     (regression sentinel: doing so caused the 1b configure-twice
///     gap on Pulla — tapping a configured team mid-load deep-linked
///     to the Fan Zone builder instead of the read-only preview).
///   - [Path1SnapshotReady] — a config exists; carries the snapshot.
///     Disabled configs still resolve to Ready (with
///     `autopilotEnabled = false`) so the UI can show the existing
///     design + offer an enable action.
///   - [Path1SnapshotAbsent] — the stream resolved (or errored) and
///     this team has no Path 1 config. Callers deep-link to Path 1
///     setup. Errors fold to Absent on purpose: better the user can
///     re-attempt setup than be stuck on a spinner.
///
/// Reads the parent AsyncValue via `.when(data, loading, error)` (NOT
/// `.maybeWhen` with `orElse → null`) so AsyncLoading stays a distinct
/// signal all the way to the UI.
final path1GameDaySnapshotResolutionProvider =
    Provider.family<Path1SnapshotResolution, String>((ref, teamSlug) {
  final configsAsync = ref.watch(gameDayAutopilotConfigsProvider);
  return configsAsync.when(
    data: (configs) {
      final matches = configs.where((c) => c.teamSlug == teamSlug);
      if (matches.isEmpty) return Path1SnapshotAbsent(teamSlug);
      return Path1SnapshotReady(Path1GameDaySnapshot.fromConfig(matches.first));
    },
    loading: () => const Path1SnapshotLoading(),
    error: (_, __) => Path1SnapshotAbsent(teamSlug),
  );
});

// ---------------------------------------------------------------------------
// Notifier: CRUD operations + evaluation loop
// ---------------------------------------------------------------------------

/// Builds the list of enabled configs that should have calendar entries
/// populated for a just-toggled team. The just-written config is spliced in
/// directly so the populate path can't drop it due to Firestore stream lag.
///
/// Semantics (#63 E5 teardown tightened the disabled case):
///   1. Take every enabled config from the stream EXCEPT the just-toggled
///      team's (to avoid double-populating it).
///   2. If [justWrittenConfig] was provided:
///        - enabled → splice it in (overrides stale stream snapshot).
///        - disabled → explicit EXCLUSION; no stream fallback for this
///          slug. This is what protects the disable-path from re-
///          including the team when Firestore hasn't yet propagated the
///          enabled:false write.
///   3. If no [justWrittenConfig] was provided, fall back to the stream's
///      value for this team (covers callers that don't have the fresh
///      config in hand — e.g. background refresh).
///
/// The result is the set of teams to write calendar entries for. Pure
/// function — extracted for unit-testability without standing up the full
/// notifier + Firestore graph.
@visibleForTesting
List<GameDayAutopilotConfig> computeEnabledConfigsForTeam({
  required String teamSlug,
  required List<GameDayAutopilotConfig> streamConfigs,
  required GameDayAutopilotConfig? justWrittenConfig,
}) {
  final exceptToggled =
      streamConfigs.where((c) => c.enabled && c.teamSlug != teamSlug);
  if (justWrittenConfig == null) {
    // No fresh config: trust the stream for this slug too.
    return streamConfigs.where((c) => c.enabled).toList();
  }
  if (justWrittenConfig.enabled) {
    return [...exceptToggled, justWrittenConfig];
  }
  // Disabled justWrittenConfig is an explicit exclusion — do NOT fall
  // back to the (potentially stale) stream value for this slug.
  return exceptToggled.toList();
}

/// Predicate for [_clearFutureGameDayCalendarEntries]: should the entry
/// at [dateKey] be removed during a Game Day calendar regen?
///
/// Returns true iff ALL hold:
///   1. type == CalendarEntryType.autopilot
///   2. sourceTag == CalendarEntrySourceTag.gameDay (#63 sub-change A —
///      the locked filter that prevents neighborhood-sync entries from
///      being collateral-wiped; those carry sourceTag.neighborhoodSync)
///   3. dateKey parses to a valid date
///   4. that date is not before [todayStart] (history preserved)
///
/// Pure function — extracted for unit-testability without scaffolding
/// the calendar provider or notifier graph.
@visibleForTesting
bool shouldClearGameDayEntry({
  required String dateKey,
  required CalendarEntry entry,
  required DateTime todayStart,
}) {
  if (entry.type != CalendarEntryType.autopilot) return false;
  if (entry.sourceTag != CalendarEntrySourceTag.gameDay) return false;
  final date = DateTime.tryParse(dateKey);
  if (date == null) return false;
  if (date.isBefore(todayStart)) return false;
  return true;
}

/// Letters and digits only, lower-cased — the comparison Edit Profile uses to
/// tie a display name to a catalogue team.
String _normalizedTeamName(String name) =>
    name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

/// PURE. Which upcoming Game Day rows belong to a team that was just removed.
///
/// HOW A ROW IS TIED TO ITS TEAM. Same reading as `gameDayEntryTeamSlug`
/// (served_game_day.dart): a `gd_<slug>` entry id is honoured first, and
/// otherwise the team is the name at the front of the row's own note
/// (`<team name> vs|@ <opponent> — Game Day autopilot`), which the writer
/// takes from the config's `teamName`. So a row is cleared when its id names a
/// removed slug, or its note names the removed team.
///
/// Only rows [shouldClearGameDayEntry] would clear are considered: autopilot
/// rows tagged `game_day`, dated today or later. Past rows are history and
/// stay; a customer's own entry, a holiday, a Neighborhood Sync row and an
/// edited Game Day row (type user) are never touched.
///
/// TWO CASES ARE LEFT ALONE, counted in `leftUnattributed`:
///   * A NAME TWO TEAMS SHARE. A college name is one display name over a
///     football slug and a basketball slug, and the note carries the name
///     only. If a team that is NOT being removed is enabled under the same
///     name, the row may be that team's, so it stays. [knownConfigs] null
///     (the team list has not loaded) falls back to the catalogue: a name any
///     other catalogue team shares is treated as shared.
///   * A ROW WHOSE NOTE NAMES NO TEAM. It is cleared only when no other team
///     has an enabled Game Day doc — then every upcoming Game Day row can only
///     have been the removed team's. With the team list not loaded, it stays.
///
/// [knownConfigs] may still include the removed team (the stream lags the
/// delete); [removedSlugs] are excluded here, so the caller need not filter.
@visibleForTesting
({List<({String dateKey, String entryId})> toRemove, int leftUnattributed})
    gameDayRowsForRemovedTeam({
  required Iterable<CalendarEntry> entries,
  required Set<String> removedSlugs,
  required Set<String> removedTeamNames,
  required List<GameDayAutopilotConfig>? knownConfigs,
  required DateTime todayStart,
}) {
  final names = removedTeamNames
      .map(_normalizedTeamName)
      .where((n) => n.isNotEmpty)
      .toSet();
  final otherEnabled = knownConfigs
      ?.where((c) => c.enabled && !removedSlugs.contains(c.teamSlug))
      .toList();
  final nameShared = otherEnabled != null
      ? otherEnabled.any((c) => names.contains(_normalizedTeamName(c.teamName)))
      : kTeamColors.entries.any((e) =>
          !removedSlugs.contains(e.key) &&
          names.contains(_normalizedTeamName(e.value.teamName)));
  final anotherTeamMayBeEnabled = otherEnabled == null || otherEnabled.isNotEmpty;

  final toRemove = <({String dateKey, String entryId})>[];
  var leftUnattributed = 0;
  for (final entry in entries) {
    if (!shouldClearGameDayEntry(
        dateKey: entry.dateKey, entry: entry, todayStart: todayStart)) {
      continue;
    }
    final id = entry.entryId;
    if (id.startsWith('gd_') && id.length > 3) {
      if (removedSlugs.contains(id.substring(3))) {
        toRemove.add((dateKey: entry.dateKey, entryId: id));
      }
      continue;
    }
    final rowTeam = entry.gameDayTeamName;
    if (rowTeam == null) {
      if (anotherTeamMayBeEnabled) {
        leftUnattributed++;
      } else {
        toRemove.add((dateKey: entry.dateKey, entryId: id));
      }
      continue;
    }
    if (!names.contains(_normalizedTeamName(rowTeam))) continue;
    if (nameShared) {
      leftUnattributed++;
      continue;
    }
    toRemove.add((dateKey: entry.dateKey, entryId: id));
  }
  return (toRemove: toRemove, leftUnattributed: leftUnattributed);
}

/// What [GameDayAutopilotNotifier.clearUpcomingEntriesForRemovedTeam] did.
enum GameDayRemovalClearOutcome {
  /// The calendar had not been read from Firestore (still loading, the read
  /// failed, or signed out). Nothing was looked at and nothing was written.
  skippedNotLoaded,

  /// The calendar was loaded and held no row to clear. Nothing was written.
  nothingToClear,

  /// Every row picked was removed and saved.
  cleared,

  /// At least one row could not be removed or saved, or the clear threw.
  /// Reported through the error sink; the team removal itself is unaffected.
  failed,
}

@immutable
class GameDayRemovalClear {
  const GameDayRemovalClear(
    this.outcome, {
    this.removed = 0,
    this.leftUnattributed = 0,
  });

  final GameDayRemovalClearOutcome outcome;

  /// Rows removed and saved.
  final int removed;

  /// Upcoming Game Day rows left in place because they could not be tied to
  /// the removed team alone — see [gameDayRowsForRemovedTeam].
  final int leftUnattributed;

  @override
  String toString() => 'GameDayRemovalClear(${outcome.name}, '
      'removed=$removed, leftUnattributed=$leftUnattributed)';
}

/// +114 — how long Game Day evaluation waits for `gameday_server` at launch.
const Duration kServedStatusLaunchWait = Duration(minutes: 3);

/// PURE. Should this evaluation pass be skipped because the server status has
/// not loaded yet? Yes inside the launch window (a pass now would read every
/// team as phone-run and apply a served team's design over the server's);
/// never after it (a status that never arrives must not silence the phone).
@visibleForTesting
bool deferEvaluateForServedStatus({
  required bool statusLoaded,
  required Duration sinceBuild,
}) =>
    !statusLoaded && sinceBuild < kServedStatusLaunchWait;

class GameDayAutopilotNotifier extends Notifier<Map<String, AutopilotSession>> {
  Timer? _evaluationTimer;
  Timer? _refreshTimer;
  Timer? _backgroundSyncTimer;

  @override
  Map<String, AutopilotSession> build() {
    // Start the periodic evaluation loop.
    _evaluationTimer?.cancel();
    _evaluationTimer = Timer.periodic(
      const Duration(minutes: 1),
      (_) => _evaluate(),
    );

    // Weekly calendar refresh — catches ESPN schedule changes (rescheduled
    // games, postseason additions). Runs every 24 hours, but only actually
    // hits ESPN if the cached schedule has expired (24h TTL in
    // GameScheduleService).
    _refreshTimer?.cancel();
    _refreshTimer = Timer.periodic(
      const Duration(hours: 24),
      (_) => refreshAllCalendars(),
    );

    // Periodically reload background session state so the UI reflects
    // what the background worker is doing when the app opens mid-session.
    _backgroundSyncTimer?.cancel();
    _backgroundSyncTimer = Timer.periodic(
      const Duration(seconds: 10),
      (_) => _syncFromBackground(),
    );

    // Wire session change notifications to state updates.
    final service = ref.watch(gameDayAutopilotServiceProvider);
    service.onSessionChanged = (session) {
      state = {...state, session.teamSlug: session};
    };

    ref.onDispose(() {
      _evaluationTimer?.cancel();
      _refreshTimer?.cancel();
      _backgroundSyncTimer?.cancel();
    });

    // Run initial evaluation after a short delay, then refresh calendars
    // to catch any newly-enabled teams or schedule changes since last launch.
    Future.delayed(const Duration(seconds: 5), () async {
      await _evaluate();
      await refreshAllCalendars();
    });

    return const {};
  }

  /// When this notifier was built — the start of the launch window below.
  final DateTime _builtAt = DateTime.now();

  Future<void> _evaluate() async {
    final configs = ref.read(enabledAutopilotConfigsProvider);
    if (configs.isEmpty) return;

    // +114 (observe mode): an evaluation that runs before the server status
    // has loaded would read every team as phone-run and put a served team's
    // design on the wire over the server's. Skip passes until it loads — but
    // only for the launch window, so a status that never arrives cannot
    // silence the phone (it then runs exactly as 112).
    if (deferEvaluateForServedStatus(
      statusLoaded: ref.read(gameDayServerStatusProvider).hasValue,
      sinceBuild: DateTime.now().difference(_builtAt),
    )) {
      debugPrint('[GameDayAutopilot] evaluate deferred — Game Day server '
          'status still loading');
      return;
    }

    final service = ref.read(gameDayAutopilotServiceProvider);
    await service.evaluateConfigs(configs);
  }

  /// Reload session state from SharedPreferences (written by the
  /// background worker) and merge with in-memory sessions. Background
  /// state takes precedence for teams it has session data for.
  Future<void> _syncFromBackground() async {
    try {
      final bgSessions = await loadGameDaySessions();
      if (bgSessions.isEmpty) return;

      final merged = Map<String, AutopilotSession>.from(state);
      bgSessions.forEach((slug, bgSession) {
        merged[slug] = _hydrateSession(bgSession);
      });
      state = merged;
    } catch (e) {
      debugPrint('[GameDayAutopilot] Failed to sync from background: $e');
    }
  }

  /// Convert a BackgroundAutopilotSession into the foreground
  /// AutopilotSession model.
  AutopilotSession _hydrateSession(BackgroundAutopilotSession bg) {
    final phase = AutopilotSessionPhase.values.firstWhere(
      (p) => p.name == bg.phase,
      orElse: () => AutopilotSessionPhase.idle,
    );
    return AutopilotSession(
      teamSlug: bg.teamSlug,
      phase: phase,
      gameStart: bg.gameStart,
      gameEndDetected: bg.gameEndDetected,
      countdownEnd: bg.countdownEnd,
      activeGameId: bg.activeGameId,
      usedFallbackTimer: bg.usedFallbackTimer,
    );
  }

  /// Toggle autopilot for a team. Creates or updates the Firestore document.
  ///
  /// IDEMPOTENT per team: the doc is keyed by [teamSlug] under
  /// `game_day_autopilot/{teamSlug}`, so calling this for a team that already
  /// has a config UPDATES that single doc in place — it never creates a second
  /// parallel config. This is the single source of truth per team; two configs
  /// would write duplicate CalendarEntry rows competing for the same lease
  /// slots. Both the direct Game Day UI and the Lumina recurring-sports rule
  /// route through here, so they converge on one config.
  ///
  /// [untilDate] (optional) sets an end bound on materialization — supplied by
  /// the Lumina recurring-sports rule ("...through Oct 2026"). When non-null
  /// it is persisted (`until_date`) and honored by [populateCalendarForTeam];
  /// when null any existing bound is preserved (never clobbered).
  ///
  /// Throws [StateError] if the user is not authenticated, or [ArgumentError]
  /// if the team slug is unknown. Firestore errors propagate to the caller.
  Future<void> toggleAutopilot({
    required String teamSlug,
    required bool enabled,
    DateTime? untilDate,
  }) async {
    final user = ref.read(authStateProvider).maybeWhen(
          data: (u) => u,
          orElse: () => null,
        );
    if (user == null) {
      debugPrint('[GameDayAutopilot] toggleAutopilot: no authenticated user');
      throw StateError('You must be signed in to add a Game Day team.');
    }

    final docRef = FirebaseFirestore.instance
        .collection('users')
        .doc(user.uid)
        .collection('game_day_autopilot')
        .doc(teamSlug);

    final existing = await docRef.get();
    final now = DateTime.now();

    // Build a snapshot of what we just wrote so the populate path doesn't
    // depend on the Firestore stream propagating before it reads. This
    // closes the stream-lag race that previously caused silent early-
    // return when enabling a second team.
    GameDayAutopilotConfig? freshConfig;

    if (existing.exists) {
      await docRef.update({
        'enabled': enabled,
        'updated_at': Timestamp.fromDate(now),
        // Persist the optional end bound when supplied (Lumina recurring-
        // sports rule). Omitted when null so re-enabling without a bound
        // never clobbers a previously-set one.
        if (untilDate != null) 'until_date': Timestamp.fromDate(untilDate),
      });
      // Reconstruct the fresh config from the stream's stale snapshot +
      // the field we just changed. If the stream doesn't yet know about
      // the team (extremely unlikely since the doc exists), fall through
      // with null and the populate path will use its stream fallback.
      final streamConfigs = ref
              .read(gameDayAutopilotConfigsProvider)
              .valueOrNull ??
          const <GameDayAutopilotConfig>[];
      final stale = streamConfigs
          .where((c) => c.teamSlug == teamSlug)
          .firstOrNull;
      if (stale != null) {
        freshConfig = stale.copyWith(
          enabled: enabled,
          updatedAt: now,
          // null untilDate keeps the existing bound (copyWith treats null as
          // "no change"); a supplied value overrides it.
          untilDate: untilDate,
        );
      }
    } else {
      // Create a new config from kTeamColors. Delegates the subcollection
      // doc + profile array writes to the shared TeamRegistrationService
      // (#63 step 2). The service writes the doc with enabled:false (E5
      // decision: adding ≠ enabling). When the caller asked for
      // enabled:true (the historical create-and-enable path), a follow-up
      // update flips it — preserves the one-shot create+enable contract
      // without forking subcollection-write paths.
      try {
        await ref.read(teamRegistrationServiceProvider).addTeam(
              uid: user.uid,
              teamSlug: teamSlug,
            );
      } on ArgumentError {
        debugPrint(
            '[GameDayAutopilot] toggleAutopilot: unknown team slug "$teamSlug"');
        rethrow;
      }

      // addTeam validated the slug; this lookup is guaranteed to hit.
      final team = kTeamColors[teamSlug]!;

      if (enabled || untilDate != null) {
        await docRef.update({
          if (enabled) 'enabled': true,
          'updated_at': Timestamp.fromDate(now),
          if (untilDate != null) 'until_date': Timestamp.fromDate(untilDate),
        });
      }

      // In-memory freshConfig for the splice — mirrors the doc state the
      // service just wrote, plus the optional enable flip. Identical
      // field shape to the pre-refactor inline write so
      // _populateCalendarInBackground / computeEnabledConfigsForTeam see
      // the same value.
      freshConfig = GameDayAutopilotConfig(
        teamSlug: teamSlug,
        teamName: team.teamName,
        espnTeamId: team.espnTeamId,
        sport: team.sport,
        primaryColorValue: team.primary.toARGB32(),
        secondaryColorValue: team.secondary.toARGB32(),
        enabled: enabled,
        untilDate: untilDate,
        createdAt: now,
        updatedAt: now,
      );
    }

    // If disabling: cancel session + prune local state, then run the
    // clear-and-repopulate path so the just-disabled team's future
    // entries are stripped while remaining enabled teams' entries are
    // preserved.
    //
    // Pass [freshConfig] (which carries enabled:false here) — the
    // splice contract treats a disabled justWrittenConfig as an
    // EXPLICIT exclusion (computeEnabledConfigsForTeam, branch 2).
    // Without this, computeEnabledConfigsForTeam's null-justWritten
    // fallback would re-include the team from the (possibly stale)
    // Firestore stream snapshot, and the disabled team's entries would
    // be re-populated instead of teared down. (#63 E5 teardown.)
    if (!enabled) {
      // Awaited: cancelling the team that holds the house now hands off to
      // the next team still playing instead of powering the house off.
      await ref.read(gameDayAutopilotServiceProvider).cancelSession(teamSlug);
      state = Map.from(state)..remove(teamSlug);
      _populateCalendarInBackground(teamSlug, justWrittenConfig: freshConfig);
      return;
    }

    // If enabling, populate the calendar with upcoming games for ALL
    // enabled teams (not just this one — see Item #80). Passing
    // [freshConfig] lets the splice path bypass any Firestore stream lag
    // so the just-toggled team is guaranteed to be in the populate set.
    _populateCalendarInBackground(teamSlug, justWrittenConfig: freshConfig);
  }

  /// Toggle live scoring for a team — the ONE user-facing control for this
  /// feature (the "Live Scoring" switch on the Game Day team card).
  ///
  /// Writes BOTH fields. `score_celebration_enabled` is what this switch has
  /// always written and what 49 of 50 live configs carry;
  /// `live_scoring_enabled` is the new arming field the monitoring model reads
  /// (`BackgroundGameDayAutopilotConfig.isMonitored`). Writing only the old one
  /// would have left the new field with no writer anywhere in the app, so the
  /// arming gate could never be turned off; writing only the new one would
  /// strand the 49 existing configs. Both, until the old field is retired.
  ///
  /// `update` (not `set(merge)`) is deliberate and unchanged: this is a toggle
  /// on an existing card, so a missing doc SHOULD fail loudly rather than mint
  /// a partial config the planner might later read.
  Future<void> setLiveScoring({
    required String teamSlug,
    required bool enabled,
  }) async {
    final user = ref.read(authStateProvider).maybeWhen(
          data: (u) => u,
          orElse: () => null,
        );
    if (user == null) {
      throw StateError('You must be signed in to change live scoring.');
    }

    await FirebaseFirestore.instance
        .collection('users')
        .doc(user.uid)
        .collection('game_day_autopilot')
        .doc(teamSlug)
        .update({
      'score_celebration_enabled': enabled,
      'live_scoring_enabled': enabled,
      'updated_at': Timestamp.fromDate(DateTime.now()),
    });
  }

  /// Persist this team's chosen celebration effect — the motion that fires on
  /// a score or a win.
  ///
  /// Writes ONLY the three celebration fields. The base-design fields
  /// (`saved_design_payload`, `effect_id`, `speed`, `intensity`) are untouched:
  /// the base design is what the house runs during the game, the celebration is
  /// what interrupts it, and conflating them is what the second slot exists to
  /// prevent (audit/GAME_DAY_SPEC_AUDIT.md §4).
  ///
  /// `update` (not `set(merge)`), matching [setLiveScoring] and
  /// [setAlertSensitivity]: a control on an existing card should fail loudly
  /// rather than mint a partial config.
  Future<void> setCelebrationEffect({
    required String teamSlug,
    required int effectId,
    required int speed,
    required int intensity,
  }) async {
    final user = ref.read(authStateProvider).maybeWhen(
          data: (u) => u,
          orElse: () => null,
        );
    if (user == null) {
      throw StateError('You must be signed in to set a celebration effect.');
    }

    await FirebaseFirestore.instance
        .collection('users')
        .doc(user.uid)
        .collection('game_day_autopilot')
        .doc(teamSlug)
        .update({
      'celebration_effect_id': effectId,
      'celebration_speed': speed.clamp(0, 255),
      'celebration_intensity': intensity.clamp(0, 255),
      'updated_at': Timestamp.fromDate(DateTime.now()),
    });
  }

  /// Set how long a team's celebrations play (#169): Short, Medium (today's
  /// lengths) or Long. Every celebration stays within 5-60 s whatever this
  /// says (celebration_length.dart). `update`, like the effect: a control on
  /// an existing card.
  Future<void> setCelebrationLength({
    required String teamSlug,
    required CelebrationLength length,
  }) async {
    final user = ref.read(authStateProvider).maybeWhen(
          data: (u) => u,
          orElse: () => null,
        );
    if (user == null) {
      throw StateError('You must be signed in to set a celebration length.');
    }
    await FirebaseFirestore.instance
        .collection('users')
        .doc(user.uid)
        .collection('game_day_autopilot')
        .doc(teamSlug)
        .update({
      'celebration_length': length.wire,
      'updated_at': Timestamp.fromDate(DateTime.now()),
    });
  }

  /// Set how sensitive score alerts are for a team.
  ///
  /// `alert_sensitivity` is real, consumed behavior —
  /// `ScoreMonitorService._filterBySensitivity` gates which events fire a
  /// celebration. It used to be configurable only from the retired Sports
  /// Alerts screen; this is its replacement writer, so folding that screen into
  /// the team card loses no configurability.
  ///
  /// `update` (not `set(merge)`), matching [setLiveScoring]: this is a control
  /// on an existing card, so a missing doc should fail loudly rather than mint
  /// a partial config.
  Future<void> setAlertSensitivity({
    required String teamSlug,
    required AlertSensitivity sensitivity,
  }) async {
    final user = ref.read(authStateProvider).maybeWhen(
          data: (u) => u,
          orElse: () => null,
        );
    if (user == null) {
      throw StateError('You must be signed in to change alert sensitivity.');
    }

    await FirebaseFirestore.instance
        .collection('users')
        .doc(user.uid)
        .collection('game_day_autopilot')
        .doc(teamSlug)
        .update({
      'alert_sensitivity': sensitivity.toJson(),
      'updated_at': Timestamp.fromDate(DateTime.now()),
    });
  }

  /// Arm live scoring for a team that may not be on the user's Game Day list
  /// yet, creating the team first if needed.
  ///
  /// [setLiveScoring] is a toggle on an EXISTING card and uses `update`, so it
  /// throws for a team with no doc. This is the other entry point: "start
  /// watching this team", used where the team is discovered rather than picked
  /// — the post-apply Live Scoring prompt, and the Sports Alerts adoption.
  ///
  /// Autopilot stays OFF (`addTeam` writes `enabled:false`): arming alerts must
  /// never hand the server planner a team the user never asked to have lit.
  /// That is the same `enabled:false, liveScoringEnabled:true` shape
  /// `migrationConfigsFor` produces (unified_monitoring.dart:141).
  ///
  /// Replaces the retired path that minted a SharedPreferences ScoreAlertConfig
  /// — a store no Game Day read ever saw
  /// (audit/SPORTS_ALERTS_SYNC_AUDIT.md §4.2, bridge 3).
  Future<void> enableLiveScoringForTeam({required String teamSlug}) async {
    final user = ref.read(authStateProvider).maybeWhen(
          data: (u) => u,
          orElse: () => null,
        );
    if (user == null) {
      throw StateError('You must be signed in to enable live scoring.');
    }

    // Idempotent: no-op for the subcollection when the doc already exists, and
    // still ensures the profile arrays carry the team.
    await ref.read(teamRegistrationServiceProvider).addTeam(
          uid: user.uid,
          teamSlug: teamSlug,
        );

    await setLiveScoring(teamSlug: teamSlug, enabled: true);
  }

  /// Persist the motion-style slider value (0.0 = static, 1.0 = fast).
  /// Storage-only for now — see GameDayAutopilotConfig.motionStyle TODO.
  Future<void> setMotionStyle({
    required String teamSlug,
    required double value,
  }) async {
    final user = ref.read(authStateProvider).maybeWhen(
          data: (u) => u,
          orElse: () => null,
        );
    if (user == null) {
      throw StateError('You must be signed in to change motion style.');
    }

    await FirebaseFirestore.instance
        .collection('users')
        .doc(user.uid)
        .collection('game_day_autopilot')
        .doc(teamSlug)
        .update({
      'motion_style': value.clamp(0.0, 1.0),
      'updated_at': Timestamp.fromDate(DateTime.now()),
    });
  }

  /// Remove a team entirely from the user's Game Day: strips it from the
  /// profile's `sports_team_priority` / `sports_teams` arrays (the source
  /// of truth for My Teams) and deletes the matching game_day_autopilot
  /// subcollection doc. Cancels any live session, then clears the team's
  /// upcoming Game Day calendar rows
  /// ([clearUpcomingEntriesForRemovedTeam]).
  ///
  /// Throws [StateError] if the user is not authenticated. Profile writes
  /// propagate errors; subcollection cleanup and session cancel are best-
  /// effort and logged only. The calendar clear is started last and NOT
  /// awaited: the removal is complete without it, and a calendar save has no
  /// timeout of its own, so a slow or failing clear must not hold up the
  /// caller's "removed" confirmation.
  Future<void> removeTeam({
    required String teamSlug,
    required String teamName,
  }) async {
    final user = ref.read(authStateProvider).maybeWhen(
          data: (u) => u,
          orElse: () => null,
        );
    if (user == null) {
      throw StateError('You must be signed in to remove a Game Day team.');
    }

    // Profile strip + subcollection delete funnel through the shared
    // service (#63 step 2). Session cancel + notifier state prune stay
    // here — those are orchestration concerns local to this controller,
    // not the service's job.
    await ref.read(teamRegistrationServiceProvider).removeTeam(
          uid: user.uid,
          teamSlug: teamSlug,
          teamName: teamName,
        );

    try {
      await ref.read(gameDayAutopilotServiceProvider).cancelSession(teamSlug);
    } catch (e) {
      debugPrint('[GameDayAutopilot] Failed to cancel session $teamSlug: $e');
    }
    state = Map.from(state)..remove(teamSlug);

    final clear = clearUpcomingEntriesForRemovedTeam(
      teamSlugs: [teamSlug],
      teamName: teamName,
    );
    debugLastRemovalClear = clear;
    unawaited(clear);
  }

  /// The calendar clear the most recent [removeTeam] started. Tests await it;
  /// nothing in the app reads it.
  @visibleForTesting
  Future<GameDayRemovalClear>? debugLastRemovalClear;

  /// Remove the upcoming Game Day calendar rows of a team that was just
  /// removed, so a night the customer no longer follows cannot be armed.
  ///
  /// THE GAP THIS CLOSES. Removing a team stripped the profile arrays and
  /// deleted the team doc, and never touched `calendar_entries`. The generator
  /// only clears Game Day rows when it runs, and it runs for ENABLED team
  /// docs on a weekly gate — so the removed team's upcoming rows stayed on the
  /// calendar and the lease gate could still arm them.
  ///
  /// Each row goes through [CalendarScheduleNotifier.removeEntryById], the
  /// path a single-entry delete uses: it releases (or re-derives) the night's
  /// lease, so no timer row is left on the controller for a deleted night, and
  /// its save rebuilds the `calendar_entry_scope` and `calendar_entry_payload`
  /// sidecars in full, so the removed keys leave those too.
  ///
  /// [teamSlugs] is every slug removed in this gesture. Edit Profile removes
  /// each sport that shares a display name; passing them together is what
  /// lets a shared name be attributed (see [gameDayRowsForRemovedTeam]).
  ///
  /// Guards:
  ///   * acts only once the calendar has been READ from Firestore. A save
  ///     writes the whole in-memory set, so clearing from a calendar that
  ///     failed to load would replace the stored one with the holiday seed;
  ///   * writes only when a row is actually removed;
  ///   * never throws. A failure is reported through the error sink
  ///     ([errorReporterProvider]) and returned as
  ///     [GameDayRemovalClearOutcome.failed].
  ///
  /// Everything it needs is read from `ref` before the first await, so it is
  /// safe to leave running after the caller has gone.
  Future<GameDayRemovalClear> clearUpcomingEntriesForRemovedTeam({
    required Iterable<String> teamSlugs,
    required String teamName,
  }) async {
    const context = 'removeTeam/clearGameDayEntries';
    final slugs = teamSlugs.toSet();
    ErrorReporter? reportOrNull;
    var removed = 0;
    var leftUnattributed = 0;
    try {
      final report = ref.read(errorReporterProvider);
      reportOrNull = report;
      final calendar = ref.read(calendarScheduleProvider.notifier);
      if (!calendar.loadedFromFirestore) {
        debugPrint('[GameDayAutopilot] removal clear skipped for '
            '${slugs.join(", ")} — the calendar has not loaded; nothing '
            'written');
        return const GameDayRemovalClear(
            GameDayRemovalClearOutcome.skippedNotLoaded);
      }
      final entries = ref.read(calendarScheduleProvider);
      final configs = ref.read(gameDayAutopilotConfigsProvider).valueOrNull;

      final now = DateTime.now();
      final picked = gameDayRowsForRemovedTeam(
        entries: entries.allEntries,
        removedSlugs: slugs,
        removedTeamNames: {
          teamName,
          for (final slug in slugs) kTeamColors[slug]?.teamName ?? '',
          for (final c in configs ?? const <GameDayAutopilotConfig>[])
            if (slugs.contains(c.teamSlug)) c.teamName,
        },
        knownConfigs: configs,
        todayStart: DateTime(now.year, now.month, now.day),
      );
      leftUnattributed = picked.leftUnattributed;
      if (leftUnattributed > 0) {
        debugPrint('[GameDayAutopilot] removal clear left $leftUnattributed '
            'upcoming Game Day row(s) in place for ${slugs.join(", ")} — '
            'they could not be tied to the removed team alone');
      }
      if (picked.toRemove.isEmpty) {
        return GameDayRemovalClear(GameDayRemovalClearOutcome.nothingToClear,
            leftUnattributed: leftUnattributed);
      }

      // A release can write the controller's timer table once per leased
      // night. Hold the poller off for the run, as the generator's own clear
      // does; best-effort, because the clear matters more than the pause.
      WledNotifier? poller;
      try {
        final notifier = ref.read(wledStateProvider.notifier);
        notifier.pausePolling();
        poller = notifier;
      } catch (e) {
        debugPrint('[GameDayAutopilot] removal clear: poller not paused — $e');
      }
      final unsaved = <String>[];
      try {
        for (final row in picked.toRemove) {
          if (await calendar.removeEntryById(row.dateKey, row.entryId)) {
            removed++;
          } else {
            unsaved.add(row.dateKey);
          }
        }
      } finally {
        poller?.resumePolling();
      }

      if (unsaved.isNotEmpty) {
        final error = StateError('Game Day rows for removed team '
            '${slugs.join(", ")} could not be saved as removed on '
            '${unsaved.join(", ")} ($removed of ${picked.toRemove.length} '
            'cleared)');
        debugPrint('[GameDayAutopilot] removal clear FAILED: $error');
        await report(error: error, stack: StackTrace.current, context: context);
        return GameDayRemovalClear(GameDayRemovalClearOutcome.failed,
            removed: removed, leftUnattributed: leftUnattributed);
      }
      debugPrint('[GameDayAutopilot] removal clear: $removed upcoming Game '
          'Day row(s) removed for ${slugs.join(", ")}');
      return GameDayRemovalClear(GameDayRemovalClearOutcome.cleared,
          removed: removed, leftUnattributed: leftUnattributed);
    } catch (e, st) {
      debugPrint('[GameDayAutopilot] removal clear FAILED for '
          '${slugs.join(", ")}: $e');
      try {
        await reportOrNull?.call(error: e, stack: st, context: context);
      } catch (_) {
        // The sink never throws; a recorder in a test might. Either way the
        // removal that started this is already done.
      }
      return GameDayRemovalClear(GameDayRemovalClearOutcome.failed,
          removed: removed, leftUnattributed: leftUnattributed);
    }
  }

  /// Fire-and-forget calendar population after a team toggle. Always runs
  /// (no 7-day gate) — the user just made an explicit change and expects
  /// to see the calendar reflect it. Errors are logged but don't surface
  /// to the caller.
  ///
  /// Iterates ALL enabled teams, not just the just-toggled one, so
  /// enabling a second team doesn't wipe the first team's entries (the
  /// pre-Item-#80 single-team replace semantics caused that regression).
  ///
  /// Pass [justWrittenConfig] when the caller has the freshly-written
  /// config in hand — the splice path uses it directly, bypassing the
  /// Firestore stream-lag race that previously caused silent early-return.
  void _populateCalendarInBackground(
    String teamSlug, {
    GameDayAutopilotConfig? justWrittenConfig,
  }) {
    Future(() async {
      try {
        final streamConfigs = ref
                .read(gameDayAutopilotConfigsProvider)
                .valueOrNull ??
            const <GameDayAutopilotConfig>[];
        final enabledConfigs = computeEnabledConfigsForTeam(
          teamSlug: teamSlug,
          streamConfigs: streamConfigs,
          justWrittenConfig: justWrittenConfig,
        );
        await _doPopulateCalendars(enabledConfigs);
      } catch (e) {
        debugPrint('[GameDayAutopilot] Background populate failed: $e');
      }
    });
  }

  /// Refresh the calendar entries for all enabled autopilot teams.
  /// Called automatically every 24 hours by the refresh timer (the timer
  /// keeps firing daily, but the 7-day gate inside this method ensures the
  /// heavy regen only runs weekly). Can also be called manually from the
  /// Game Day screen — pass `force: true` to bypass the gate.
  ///
  /// Returns what the run actually did. It used to return `void`, which is
  /// why the Game Day screen reported "Schedule refreshed!" after a total
  /// failure — the loop already knew better and the knowledge had nowhere to
  /// go. See [GameDayRefreshResult].
  Future<GameDayRefreshResult> refreshAllCalendars({bool force = false}) async {
    if (!_shouldRegenerateGameDay(force: force)) {
      return const GameDayRefreshResult.skippedByGate();
    }
    final configs = ref.read(enabledAutopilotConfigsProvider);
    return _doPopulateCalendars(configs);
  }

  /// Is a populate running right now?
  ///
  /// THE GUARD. There was no re-entrancy protection here at all: two presses
  /// of the refresh button started two concurrent clear-and-repopulate cycles
  /// over the same `calendar_entries` map, each one clearing rows the other
  /// had just written. It survived only because the button was dim, duplicated
  /// per team, and rarely pressed twice. Consolidating to ONE prominent button
  /// makes a double-tap the expected input, so the guard lands with it.
  ///
  /// A plain bool, not a lock: the correct response to "already running" is to
  /// REFUSE and say so, not to queue a second full ESPN-fetch-and-rewrite
  /// behind the first. Queueing would make the double-tap cost twice as much
  /// instead of nothing.
  ///
  /// Not persisted and not in `state`: it describes one in-progress call, and
  /// a rebuild must not resurrect it. Cleared in a `finally` so a throw
  /// anywhere in the populate cannot wedge refresh off for the session.
  bool _populateInFlight = false;

  /// Whether a populate is currently running, for the UI's button state.
  bool get isRefreshing => _populateInFlight;

  /// Shared implementation of "clear all future autopilot rows, then write
  /// fresh entries for every enabled team." Used by both
  /// [_populateCalendarInBackground] (post-toggle, with optional splice)
  /// and [refreshAllCalendars] (post-gate, stream-only). Per-team failures
  /// are isolated — one team's exception does not skip its siblings.
  Future<GameDayRefreshResult> _doPopulateCalendars(
    List<GameDayAutopilotConfig> enabledConfigs,
  ) async {
    if (_populateInFlight) {
      debugPrint('[GameDayAutopilot] populate already in flight — refusing '
          're-entry (a second concurrent clear+rewrite would race the first '
          'over the same calendar_entries map)');
      return const GameDayRefreshResult.alreadyRunning();
    }
    _populateInFlight = true;
    // POLLING PAUSE FOR THE WHOLE POPULATE (audit/SYNC_PACING_FIX_STATUS.md
    // §2a). This clears entries and writes new ones in a loop; each write can
    // arm the 800ms debounce that ends in a `syncAll`, so the poller would
    // otherwise interleave `getState` across the entire burst.
    //
    // Held across the WHOLE operation, not per entry: `syncAll` pauses again
    // inside itself, and the depth counter is what makes that nesting safe —
    // the inner resume cannot restart polling while this loop is still going.
    //
    // resume lives in the finally so an ESPN failure or a Firestore throw
    // mid-loop cannot leave the dashboard permanently un-polled.
    final poller = ref.read(wledStateProvider.notifier);
    final schedules = ref.read(schedulesProvider.notifier);
    poller.pausePolling();
    // D1: collapse the loop's per-entry sync requests into ONE, deterministically
    // rather than relying on the 800ms debounce winning a race against Firestore
    // latency (audit/SYNC_PACING_FIX_STATUS.md §2a).
    schedules.beginSyncBatch();
    try {
      return await _doPopulateCalendarsInner(enabledConfigs);
    } finally {
      // Order matters: close the batch FIRST so the single owed sync is armed
      // while polling is still paused, then release the poller. syncAll pauses
      // again for itself, so the window is covered either way — but arming
      // before the resume keeps the quiet period unbroken.
      schedules.endSyncBatch();
      poller.resumePolling();
      // Released here, in the SAME finally as the poller: any exit path that
      // restores polling must also release the guard, or refresh stays dead
      // for the rest of the session.
      _populateInFlight = false;
    }
  }

  Future<GameDayRefreshResult> _doPopulateCalendarsInner(
    List<GameDayAutopilotConfig> enabledConfigs,
  ) async {
    // #63 E5 teardown edge: clear runs UNCONDITIONALLY before the empty-
    // set check so disabling the LAST enabled team still strips its
    // future entries. Pre-fix this early-returned before the clear, so
    // the final disable left the last team's games stranded on the
    // calendar.
    await _clearFutureGameDayCalendarEntries();

    if (enabledConfigs.isEmpty) {
      debugPrint('[GameDayAutopilot] No enabled configs to populate '
          '(post-clear, e.g. last team disabled)');
      await _writeGameDayLastGenerated();
      return const GameDayRefreshResult(
        outcome: GameDayRefreshOutcome.noTeams,
      );
    }

    debugPrint(
        '[GameDayAutopilot] Populating calendar for '
        '${enabledConfigs.length} enabled team(s): '
        '${enabledConfigs.map((c) => c.teamSlug).join(", ")}');

    final service = ref.read(gameDayAutopilotServiceProvider);
    var totalEntries = 0;
    final failedTeams = <String>[];

    // LEASE PRIMACY. On a night two teams share, the WLED timer ends up
    // holding whichever team wrote LAST: the lease registry keeps one lease
    // per dateKey and `CalendarEntrySet.primaries` returns the last-written
    // entry. Writing in reverse priority order makes that the user's #1 team
    // instead of whichever slug happened to sort later.
    //
    // Applied here, at the write, and NOT inside computeEnabledConfigsForTeam
    // — that function answers "which teams are in this pass" and puts a
    // just-toggled team last for Firestore-stream-lag reasons that have
    // nothing to do with primacy (pinned by game_day_multi_team_test.dart).
    // Keeping the two rules in separate places is what lets both stay true.
    final ordered = orderConfigsForCalendarWrite(
      enabledConfigs,
      ref.read(gameDayTeamPriorityProvider),
      (c) => c.teamSlug,
    );

    for (final config in ordered) {
      try {
        final r = await service.populateCalendarForTeam(config);
        totalEntries += r.entriesWritten;
        // A fetch failure no longer hides inside a zero. `populateCalendar-
        // ForTeam` reports the fault itself, so an unreachable ESPN counts
        // here exactly like a thrown exception does — which is what makes
        // "every team failed" reportable instead of looking like a quiet week.
        if (r.failed) {
          failedTeams.add(config.teamName);
        }
        debugPrint('[GameDayAutopilot] Wrote ${r.entriesWritten} entries '
            'for ${config.teamSlug}${r.failed ? " (FAILED)" : ""}');
      } catch (e) {
        debugPrint('[GameDayAutopilot] Failed to populate '
            '${config.teamSlug}: $e');
        failedTeams.add(config.teamName);
      }
    }

    debugPrint('[GameDayAutopilot] Populate complete — '
        'total entries = $totalEntries, '
        'failed teams = ${failedTeams.isEmpty ? "none" : failedTeams.join(",")}');

    await _writeGameDayLastGenerated();

    return GameDayRefreshResult.fromPopulate(
      teamsAttempted: ordered.length,
      entriesWritten: totalEntries,
      failedTeams: failedTeams,
    );
  }

  /// Honors the weekly refresh cadence. Returns true if a regeneration
  /// should proceed (force=true OR no last-generated timestamp OR ≥ 7 days
  /// since the last successful run).
  bool _shouldRegenerateGameDay({required bool force}) {
    if (force) return true;
    final lastGen = ref.read(gameDayLastGeneratedProvider);
    if (lastGen == null) return true;
    final daysSince = DateTime.now().difference(lastGen).inDays;
    if (daysSince < 7) {
      debugPrint('[GameDayAutopilot] refresh gate not met '
          '($daysSince days since last generation), skipping');
      return false;
    }
    return true;
  }

  /// Removes future calendar entries written by Game Day autopilot.
  /// Preserves past entries (history), user entries, holiday entries,
  /// auto-typed baseline entries (warm-white daily, etc.), AND
  /// neighborhood-sync autopilot entries (which share
  /// CalendarEntryType.autopilot but are tagged
  /// CalendarEntrySourceTag.neighborhoodSync).
  ///
  /// Pre-#63 this filtered only by `type != autopilot`, which collateral-
  /// wiped neighborhood-sync rows every time game-day populate ran. The
  /// sourceTag tightening (Sub-Change A) scopes the clear to game-day
  /// entries specifically. sourceTag is already written by
  /// game_day_autopilot_service.dart:_buildCalendarEntry and persisted
  /// by CalendarEntry.toJson — pure read-side scope, no schema change.
  ///
  /// Legacy in-flight game-day entries with sourceTag:null are left
  /// stranded in the future window only (acceptable: they age out, and
  /// past entries are already preserved by the isBefore(todayStart)
  /// guard below).
  Future<void> _clearFutureGameDayCalendarEntries() async {
    try {
      final notifier = ref.read(calendarScheduleProvider.notifier);
      final entries = ref.read(calendarScheduleProvider);
      final now = DateTime.now();
      final todayStart = DateTime(now.year, now.month, now.day);

      // A1: remove the Game Day ROWS, not the whole night.
      //
      // Pre-V3 a date held one entry, so `removeEntry(dateKey)` and "remove
      // the Game Day entry" were the same operation. They no longer are: a
      // user's own entry can now share the night, and wiping the date would
      // destroy it on every regeneration. Targeted by (dateKey, entryId).
      final toRemove = <({String dateKey, String entryId})>[];
      for (final entry in entries.allEntries) {
        if (shouldClearGameDayEntry(
          dateKey: entry.dateKey,
          entry: entry,
          todayStart: todayStart,
        )) {
          toRemove.add((dateKey: entry.dateKey, entryId: entry.entryId));
        }
      }

      for (final r in toRemove) {
        await notifier.removeEntryById(r.dateKey, r.entryId);
      }

      if (toRemove.isNotEmpty) {
        debugPrint('[GameDayAutopilot] Cleared ${toRemove.length} '
            'future autopilot calendar entries before regeneration');
      }
    } catch (e) {
      debugPrint('[GameDayAutopilot] Clear future entries failed: $e');
    }
  }

  /// Writes `game_day_last_generated` to the user's profile so the 7-day
  /// refresh gate can be honored on subsequent calls. Direct Firestore
  /// update — same pattern as the per-team config writes elsewhere in
  /// this controller.
  Future<void> _writeGameDayLastGenerated() async {
    try {
      final profile = ref.read(currentUserProfileProvider).valueOrNull;
      final uid = profile?.id;
      if (uid == null) return;
      await FirebaseFirestore.instance.collection('users').doc(uid).update({
        'game_day_last_generated': Timestamp.fromDate(DateTime.now()),
      });
    } catch (e) {
      debugPrint('[GameDayAutopilot] Write gameDayLastGenerated failed: $e');
    }
  }

  /// Update per-team autopilot settings (skip day games, variety mode,
  /// lead time, on/off overrides). Only non-null fields are written.
  /// Re-populates the calendar in the background after updating.
  Future<void> updateTeamSettings({
    required String teamSlug,
    bool? skipDayGames,
    AutopilotVarietyMode? designVariety,
    int? leadTimeMinutesOverride,
    String? onTimeOverride,
    String? offTimeOverride,
  }) async {
    final user = ref.read(authStateProvider).maybeWhen(
          data: (u) => u,
          orElse: () => null,
        );
    if (user == null) return;

    final docRef = FirebaseFirestore.instance
        .collection('users')
        .doc(user.uid)
        .collection('game_day_autopilot')
        .doc(teamSlug);

    final updates = <String, dynamic>{
      'updated_at': Timestamp.fromDate(DateTime.now()),
    };
    if (skipDayGames != null) updates['skip_day_games'] = skipDayGames;
    if (designVariety != null) {
      updates['design_variety'] = designVariety.name;
    }
    if (leadTimeMinutesOverride != null) {
      updates['lead_time_minutes_override'] = leadTimeMinutesOverride;
    }
    if (onTimeOverride != null) updates['on_time_override'] = onTimeOverride;
    if (offTimeOverride != null) {
      updates['off_time_override'] = offTimeOverride;
    }

    await docRef.update(updates);

    // Splice the freshly-written field values into the stream snapshot so
    // the populate path uses the latest settings even if the Firestore
    // stream hasn't yet propagated. Null params leave the existing field
    // unchanged (copyWith treats null as "keep current").
    GameDayAutopilotConfig? freshConfig;
    final streamConfigs = ref
            .read(gameDayAutopilotConfigsProvider)
            .valueOrNull ??
        const <GameDayAutopilotConfig>[];
    final stale = streamConfigs
        .where((c) => c.teamSlug == teamSlug)
        .firstOrNull;
    if (stale != null) {
      freshConfig = stale.copyWith(
        skipDayGames: skipDayGames,
        designVariety: designVariety,
        leadTimeMinutesOverride: leadTimeMinutesOverride,
        onTimeOverride: onTimeOverride,
        offTimeOverride: offTimeOverride,
        updatedAt: DateTime.now(),
      );
    }

    // Re-populate calendar with new settings for ALL enabled teams (see
    // Item #80). The user just changed this team's settings and expects to
    // see the calendar reflect them immediately, but we must not wipe
    // other teams' entries in the process.
    _populateCalendarInBackground(teamSlug, justWrittenConfig: freshConfig);
  }

  /// Save a custom design for a team's autopilot.
  /// Persist a base design for [teamSlug].
  ///
  /// [wledPayload] is the ONE representation: `effect_id` / `speed` /
  /// `intensity` / `brightness` are read from its first segment (the
  /// optional parameters only override when the payload lacks the field),
  /// so the plan's summary fields can never disagree with what it fires, and
  /// [GameDayAutopilotConfig.designLabel] derives the card's text from it.
  /// [designName] is the palette's name; the effect suffix is NOT stored.
  ///
  /// Throws when the user is signed out or the document does not exist, so
  /// a caller can report a save that did not happen.
  Future<void> saveDesign({
    required String teamSlug,
    required String designName,
    required Map<String, dynamic> wledPayload,
    int? effectId,
    int? speed,
    int? intensity,
    int? brightness,
  }) async {
    final user = ref.read(authStateProvider).maybeWhen(
          data: (u) => u,
          orElse: () => null,
        );
    if (user == null) {
      throw StateError('saveDesign: no signed-in user');
    }

    await writeGameDayDesign(
      ref.read(gameDayFirestoreProvider),
      uid: user.uid,
      teamSlug: teamSlug,
      designName: designName,
      wledPayload: wledPayload,
      effectId: effectId,
      speed: speed,
      intensity: intensity,
      brightness: brightness,
    );
  }

  /// Get the next game info for a team (for UI display).
  Future<DateTime?> fetchNextGame(String teamSlug) async {
    final team = kTeamColors[teamSlug];
    if (team == null) return null;

    final scheduleService = ref.read(_gameScheduleProvider);
    return scheduleService.fetchNextGameDate(team.espnTeamId, team.sport);
  }

  // `checkConflicts()` lived here, forwarding to the service's
  // `detectConflicts`. Both had no caller in lib/ or test/ and both are gone
  // (2026-09-22) — GameDayPriorityResolver now answers the same question
  // per-event, and two overlapping answers next to each other is how the
  // wrong one gets wired up later.
}

final gameDayAutopilotNotifierProvider =
    NotifierProvider<GameDayAutopilotNotifier, Map<String, AutopilotSession>>(
  GameDayAutopilotNotifier.new,
);

// ---------------------------------------------------------------------------
// Convenience: active session for a specific team
// ---------------------------------------------------------------------------

/// Current autopilot session phase for a specific team.
final teamAutopilotSessionProvider =
    Provider.family<AutopilotSession?, String>((ref, teamSlug) {
  final sessions = ref.watch(gameDayAutopilotNotifierProvider);
  return sessions[teamSlug];
});

/// Whether any team has an active game day autopilot session right now.
final hasActiveGameDayAutopilotProvider = Provider<bool>((ref) {
  final sessions = ref.watch(gameDayAutopilotNotifierProvider);
  return sessions.values.any((s) => s.isActive);
});
