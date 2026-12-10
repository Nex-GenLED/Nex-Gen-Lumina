import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nexgen_command/features/ai/lumina_channel_apply.dart';
import 'package:nexgen_command/features/discovery/device_discovery.dart';
import 'package:nexgen_command/features/schedule/schedule_enforcement.dart';
import 'package:nexgen_command/features/wled/wled_models.dart';
import 'package:nexgen_command/features/wled/wled_payload_utils.dart';
import 'package:nexgen_command/features/wled/device_identity.dart';
import 'package:nexgen_command/features/wled/wled_service.dart';
import 'package:nexgen_command/features/wled/ddp_service.dart';
import 'package:nexgen_command/features/wled/wled_repository.dart';
import 'package:nexgen_command/features/demo/demo_wled_repository.dart';
import 'package:nexgen_command/features/wled/cloud_relay_repository.dart';
import 'package:nexgen_command/features/wled/controller_defaults_healer.dart';
import 'package:nexgen_command/features/wled/controller_restart_watch.dart';
import 'package:nexgen_command/features/site/user_profile_providers.dart';
import 'package:nexgen_command/features/site/controllers_providers.dart';
import 'package:nexgen_command/features/site/controller_selection.dart';
import 'package:nexgen_command/services/connectivity_service.dart';
import 'package:nexgen_command/services/routing_diagnostics.dart';
import 'package:nexgen_command/features/wled/zone_providers.dart';
import 'package:nexgen_command/app_providers.dart';
import 'package:nexgen_command/features/neighborhood/widgets/sync_warning_dialog.dart';
import 'package:nexgen_command/services/bridge_health_service.dart';
import 'package:nexgen_command/services/bridge_pairing.dart';
import 'package:nexgen_command/services/reviewer_seed_service.dart';
import 'package:nexgen_command/shared/apply_blocked_reason.dart';
import 'package:nexgen_command/shared/write_result.dart';

/// Defensive int coercion used by [WledNotifier.applyPayloadWithLabel] when
/// reading WLED JSON payload fields that may be `int`, `num`, or absent.
int? _asInt(Object? v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  return null;
}

/// Connectivity status stream that checks if user is on home network.
///
/// Polls every 10 seconds using the user's saved homeSsidHash from their
/// profile. Re-evaluates whenever the user profile changes (e.g. after
/// saving a new home SSID in Remote Access settings).
///
/// Also invalidated on app resume via [_connectivityRefreshProvider] so a
/// fresh SSID check runs immediately when the user opens the app.
final wledConnectivityStatusProvider = StreamProvider<ConnectivityStatus>((ref) {
  // Prevent the stream from being disposed when temporarily unwatched
  // (e.g. during screen transitions). Without this, navigating away from
  // every screen that watches this provider would destroy & recreate the
  // stream, causing a brief "loading" gap → null repository → false offline.
  ref.keepAlive();

  // Watch the refresh counter — incrementing it restarts this stream,
  // which clears the SSID cache and forces a fresh network check.
  ref.watch(_connectivityRefreshProvider);

  final connectivityService = ref.watch(connectivityServiceProvider);
  final userProfile = ref.watch(currentUserProfileProvider).maybeWhen(
    data: (user) => user,
    orElse: () => null,
  );

  final homeSsidHash = userProfile?.homeSsidHash;

  // #114 FIX — the controller this account drives. Consulted ONLY when Wi-Fi
  // is not reported as active, so the app can tell "no Wi-Fi interface" from
  // "actually away". Watched, so re-pointing at another controller re-checks.
  final homeControllerIp = ref.watch(selectedDeviceIpProvider);

  // Clear cached SSID so the first emission uses a live value.
  connectivityService.clearCache();

  // #112 — an UNCHANGED result is re-emitted at most every 30 s (Direct /
  // offline) or 120 s (Via Bridge). Every emission rebuilds
  // wledRepositoryProvider and re-runs its dependents; over the relay that made
  // clockHealthProvider issue a `getInfo` command every 10.0 s. A CHANGED result
  // still passes immediately, so routing reacts exactly as fast as before.
  return suppressRepeatedConnectivity(
    connectivityService.watchConnectivity(
      homeSsidHash,
      homeControllerIp: homeControllerIp,
    ),
  );
});

/// #112 — how long an unchanged connectivity result waits before re-emitting.
Duration connectivityRepeatInterval(ConnectivityStatus status) =>
    status == ConnectivityStatus.remote
        ? const Duration(seconds: 120)
        : const Duration(seconds: 30);

/// #112 — passes every CHANGE at once, and an unchanged result only once
/// [connectivityRepeatInterval] has elapsed since the last emission.
///
/// Deliberately not `distinct()`: the periodic re-emission is what re-runs
/// dependents that cache a failure (e.g. `deviceHardwareConfigProvider`, #63),
/// so it is slowed rather than removed.
Stream<ConnectivityStatus> suppressRepeatedConnectivity(
  Stream<ConnectivityStatus> source, {
  DateTime Function() clock = DateTime.now,
}) async* {
  ConnectivityStatus? last;
  DateTime? lastAt;
  await for (final status in source) {
    final now = clock();
    if (last == null ||
        status != last ||
        now.difference(lastAt!) >= connectivityRepeatInterval(status)) {
      last = status;
      lastAt = now;
      yield status;
    }
  }
}

/// #91 — is the app on the venue/home LAN right now?
///
/// The single question every LAN-ONLY surface must ask before enabling itself.
/// Three capabilities genuinely cannot cross the relay and must be DISABLED
/// rather than hidden:
///   • hardware config editing — `/json/cfg`; `CloudRelayRepository.applyConfig`
///     raises `CfgWriteUnsupportedException`,
///   • channel direction — `applyGeometryJson` throws `UnsupportedError`,
///   • boundary / geometry edits — same provisioning door.
///
/// Hiding them was the old behaviour by accident (no channels ⇒ no controls),
/// and it taught the user that their channels had vanished. Showing a disabled
/// control with a reason is the honest version.
///
/// Defaults to `true` while the stream is loading so a transient gap never
/// flashes a working control into a disabled one; the stream settles in
/// milliseconds and a genuinely remote session then disables correctly.
final isLanConnectedProvider = Provider<bool>((ref) {
  final status = ref.watch(wledConnectivityStatusProvider).maybeWhen(
        data: (s) => s,
        orElse: () => ConnectivityStatus.local,
      );
  return status == ConnectivityStatus.local;
});

/// User-facing reason a LAN-only control is disabled. One string, one place —
/// so the three surfaces cannot drift into three different explanations.
const String kLanOnlyMessage =
    'Connect to venue Wi-Fi to change hardware settings';

/// #92 — the app believes it is on the controller's network, and direct reads
/// are failing anyway.
///
/// WHY THIS IS ITS OWN STATE. With no `homeSsid` hash on the profile,
/// `_checkConnectivity` classifies ANY Wi-Fi as `local`
/// (`no-hash-configured(assume-local)`), so the relay is never consulted and
/// every read retries a LAN address that may be nowhere near the user. The
/// dashboard then rendered a cached, healthy-LOOKING UI over a device it could
/// not reach — and #91's display fallback made that MORE convincing, not less,
/// because the channels came back.
///
/// True only when all three hold: connectivity says `local`, a repository
/// exists (so this is not the no-controller-selected case), and the WLED
/// notifier is not connected. `connected` already reflects the notifier's own
/// consecutive-failure handling, so this does not re-count failures.
///
/// Deliberately MINIMAL — one honest sentence and a badge. The full state
/// machine (probe-then-fall-back-to-relay, onboarding SSID capture) is P2-66.
final lanUnreachableProvider = Provider<bool>((ref) {
  if (!ref.watch(isLanConnectedProvider)) return false;
  if (ref.watch(wledRepositoryProvider) == null) return false;
  return !ref.watch(wledStateProvider).connected;
});

/// The one sentence shown when [lanUnreachableProvider] is true.
const String kLanUnreachableMessage =
    "Can't reach your controller on this network";

/// Last-known connectivity status. Updated whenever the stream emits.
/// Used as fallback during stream rebuilds so the repository provider
/// never sees null during the async loading gap.
final _lastConnectivityStatusProvider = StateProvider<ConnectivityStatus?>((ref) => null);

/// When [_lastConnectivityStatusProvider] was cached. Paired with it so the
/// fallback below can tell which of the two known signals is fresher.
final _lastConnectivityStatusAtProvider = StateProvider<DateTime?>((ref) => null);

/// #114 TAIL FIX — the status to use while the connectivity stream is in a
/// loading gap (app resume restarts it; a fresh iOS check can take seconds).
///
/// Before: the last EMITTED status was used, so after a completed check had
/// already decided "local", commands kept routing to the bridge until the new
/// stream emitted — 3–7 s, observed 2026-09-16 14:53:28–34Z.
///
/// Now: whichever is newer, the last emission or the last COMPLETED check
/// (published by `ConnectivityService._publishCheck`). Pure and unit-tested;
/// it decides nothing itself, it only picks the fresher of two known answers.
@visibleForTesting
ConnectivityStatus? freshestKnownStatus({
  required ConnectivityStatus? cached,
  required DateTime? cachedAt,
  required ConnectivityCheckSnapshot? lastCheck,
}) {
  if (lastCheck == null) return cached;
  if (cachedAt != null && cachedAt.isAfter(lastCheck.checkedAt)) return cached;
  for (final status in ConnectivityStatus.values) {
    if (status.name == lastCheck.outcome) return status;
  }
  return cached;
}

ConnectivityStatus? _fallbackStatus(Ref ref) => freshestKnownStatus(
      cached: ref.read(_lastConnectivityStatusProvider),
      cachedAt: ref.read(_lastConnectivityStatusAtProvider),
      lastCheck: RoutingDiagnostics.instance.lastCheck,
    );

/// Counter that, when incremented, forces [wledConnectivityStatusProvider]
/// to restart its stream and re-check the network.
final _connectivityRefreshProvider = StateProvider<int>((ref) => 0);

/// Call this to force an immediate network re-check (e.g. on app resume).
void refreshConnectivityStatus(WidgetRef ref) {
  ref.read(connectivityServiceProvider).clearCache();
  ref.read(_connectivityRefreshProvider.notifier).state++;
}

/// Overload for use inside providers / notifiers (Ref instead of WidgetRef).
void refreshConnectivityStatusFromRef(Ref ref) {
  ref.read(connectivityServiceProvider).clearCache();
  ref.read(_connectivityRefreshProvider.notifier).state++;
}

/// Whether the app is currently in remote mode (cloud relay).
/// Falls back to last-known status during stream loading gaps.
final isRemoteModeProvider = Provider<bool>((ref) {
  final status = ref.watch(wledConnectivityStatusProvider).maybeWhen(
    data: (s) => s,
    orElse: () => _fallbackStatus(ref),
  );
  return status == ConnectivityStatus.remote;
});

/// Shared bridge reachability state.
///
/// Set to `true` by the Remote Access screen (or any future code) when a
/// Firestore round-trip through the ESP32 bridge succeeds. Set to `false`
/// when a bridge test fails or times out. `null` means "never tested yet."
///
/// The home-screen indicator reads this to decide whether to show
/// "bridge active" (green/teal) vs "offline" (red) when in remote mode.
final bridgeReachableProvider = StateProvider<bool?>((ref) => null);

/// One-time startup bridge health check.
///
/// Runs when the authenticated user has a registered controller. Writes a
/// ping document to Firestore and waits up to 15 s for the ESP32 bridge to
/// acknowledge it. The result is exposed as [BridgeHealth] for future UI use.
final bridgeHealthProvider = FutureProvider<BridgeHealth>((ref) async {
  final userId = ref.watch(authStateProvider).maybeWhen(
    data: (user) => user?.uid,
    orElse: () => null,
  );
  final controllerId = ref.watch(selectedControllerIdProvider);
  final ip = ref.watch(selectedDeviceIpProvider);

  // Can't run the check without auth + a registered controller.
  if (userId == null || controllerId == null || ip == null) {
    return BridgeHealth.unreachable;
  }

  // Relay eligibility (2026-09-30). The ping IS a relay command: with no
  // bridge paired to this account it can only sit in the queue until the
  // sweeper expires it. Before this gate every launch and every resume of a
  // bridge-less account wrote one (one bridge-less account's entire command history
  // was these pings plus the server's probes).
  //
  // `read`, not `watch`: the registry stream re-emits on every 30 s heartbeat,
  // and a watch here would turn each heartbeat into a fresh ping. The answer
  // is taken once per evaluation (launch, resume, post-pairing invalidate).
  // A cold local cache answers `unknown` first; give the server a moment to
  // reply so a bridge-less account is not pinged on every launch, but never
  // hold the launch check for long — `unknown` keeps the ping, as before.
  //
  // The registry answers are relayed through a listener (not `.stream`, which
  // Riverpod has deprecated) that is closed as soon as the answer is taken.
  final lookups = StreamController<PairedBridgeLookup>();
  final sub = ref.listen<AsyncValue<PairedBridgeLookup>>(
    pairedBridgeProvider,
    (_, next) => next.whenData((l) {
      if (!lookups.isClosed) lookups.add(l);
    }),
    fireImmediately: true,
  );
  final PairedBridgeState paired;
  try {
    paired = await firstKnownPairedBridgeState(
      lookups.stream,
      initial: ref.read(pairedBridgeStateProvider),
    );
  } finally {
    sub.close();
    await lookups.close();
  }

  final service = BridgeHealthService();
  return service.check(
    userId: userId,
    controllerIp: ip,
    hasPairedBridge: paired != PairedBridgeState.none,
  );
});

/// The first non-`unknown` registry answer, or `unknown` after [wait].
///
/// Exposed for tests; pure over the stream it is handed.
@visibleForTesting
Future<PairedBridgeState> firstKnownPairedBridgeState(
  Stream<PairedBridgeLookup> lookups, {
  required PairedBridgeState initial,
  Duration wait = const Duration(seconds: 2),
}) async {
  if (initial != PairedBridgeState.unknown) return initial;
  try {
    final lookup = await lookups
        .firstWhere((l) => l.state != PairedBridgeState.unknown)
        .timeout(wait);
    return lookup.state;
  } catch (_) {
    return PairedBridgeState.unknown;
  }
}

/// Provides a WledRepository based on Demo Mode, network location, and
/// controller registration.
///
/// Priority:
/// 1.  Demo / reviewer mode                         → DemoWledRepository
/// 2.  No selected device IP                        → null
/// 3.  Connectivity loading                         → null (wait for check)
/// 4.  Offline                                      → null
/// 5.  Local WiFi                                   → WledService (direct HTTP, fastest)
/// 6.  Remote + userId + controllerId               → CloudRelayRepository (bridge relay)
/// 7.  Everything else                              → null
/// #94 — ADOPTION WRITE. Teach a legacy, identity-less controller document who
/// it is actually talking to.
///
/// Controller docs created before the claim-fix were keyed by IP
/// (`192_168_1_150`) or by a Firestore auto-id, and carry no `mac` field at
/// all. #93's identity guard compares the DOC ID against the reported MAC, so
/// every one of those accounts had every write refused — four live customers,
/// shown a connectivity banner while a healthy controller sat there.
///
/// This writes what the device reported onto the EXISTING document:
///   • `mac`          — so the installer flow's dedupe-by-MAC can find it, and
///                      so the next session has a real identity to check.
///   • `canonical_id` — the MAC-shaped id this doc SHOULD be keyed by, recorded
///                      now so the eventual server-side re-key has its mapping
///                      without having to reach every device again.
///
/// The document id is deliberately NOT changed here. Re-keying client-side
/// would strand `controller_health`, the relay's `controllerId`, pixelMap
/// subdocs and the installer's readers mid-write, on a phone, with no
/// transaction across them. That migration is server-side and later.
///
/// Merge-write, best effort: this runs inside a light command and must never be
/// the reason one fails.
Future<void> adoptControllerIdentity({
  required String userId,
  required String controllerDocId,
  required String canonicalMac,
}) async {
  try {
    await FirebaseFirestore.instance
        .collection('users')
        .doc(userId)
        .collection('controllers')
        .doc(controllerDocId)
        .set({
      'mac': canonicalMac,
      'canonical_id': canonicalIdFromMac(canonicalMac),
      'identity_adopted_at': FieldValue.serverTimestamp(),
      'identity_adopted_from_doc_id': controllerDocId,
    }, SetOptions(merge: true));
    debugPrint('LUMINA_IDENTITY adopted mac=$canonicalMac onto '
        'users/$userId/controllers/$controllerDocId');
  } catch (e) {
    debugPrint('LUMINA_IDENTITY adoption write failed (non-fatal) — $e');
  }
}

/// `80f3daae6f04` → `80_f3_da_ae_6f_04`, the doc-id shape the fleet uses.
String canonicalIdFromMac(String canonicalMac) {
  final pairs = <String>[];
  for (var i = 0; i + 2 <= canonicalMac.length; i += 2) {
    pairs.add(canonicalMac.substring(i, i + 2));
  }
  return pairs.join('_');
}

final wledRepositoryProvider = Provider<WledRepository?>((ref) {
  // ── 1. Demo / reviewer mode ───────────────────────────────────────────────
  final isDemo = ref.watch(demoModeProvider);
  if (isDemo) {
    debugPrint('RepositoryInit: selected=DemoWledRepository, network=n/a, hasControllerId=n/a');
    return DemoWledRepository();
  }

  final authUser = ref.watch(authStateProvider).maybeWhen(
    data: (user) => user,
    orElse: () => null,
  );
  final userId = authUser?.uid;
  if (ReviewerSeedService.isReviewer(authUser)) {
    debugPrint('RepositoryInit: selected=DemoWledRepository, network=n/a, hasControllerId=n/a');
    return DemoWledRepository();
  }

  // ── 2. Require a selected device ─────────────────────────────────────────
  final ip = ref.watch(selectedDeviceIpProvider);
  if (ip == null) {
    debugPrint('RepositoryInit: selected=null, network=n/a, hasControllerId=n/a');
    return null;
  }

  // ── 3. Network location ──────────────────────────────────────────────────
  //
  // When the connectivity stream rebuilds (profile change, app resume) there
  // is a brief async gap where the StreamProvider is in "loading" state.
  // Fall back to the last-known status so we don't flash null → offline.
  final connectivityStatus = ref.watch(wledConnectivityStatusProvider).maybeWhen(
    data: (status) {
      // Cache every successful emission for use during future loading gaps.
      // Defer to a microtask so the mutation lands AFTER this provider's
      // build completes — Riverpod forbids providers from mutating other
      // providers during their own initialization (debug-only assertion,
      // fired 8x per cold launch). Microtasks drain before the next event
      // loop iteration, so no listener can observe stale state visibly.
      // Item #68.
      Future.microtask(() {
        ref.read(_lastConnectivityStatusProvider.notifier).state = status;
        ref.read(_lastConnectivityStatusAtProvider.notifier).state =
            DateTime.now();
      });
      return status;
    },
    orElse: () => _fallbackStatus(ref),
  );

  if (connectivityStatus == null) {
    debugPrint('RepositoryInit: selected=null, network=null (loading), hasControllerId=n/a');
    return null;
  }

  // ── 4. Offline → no repository ───────────────────────────────────────────
  // Decided here as well as in [buildRoutedRepository] so an offline phone
  // takes no dependency on the profile or the controller list.
  if (connectivityStatus == ConnectivityStatus.offline) {
    debugPrint('RepositoryInit: selected=null, network=offline, hasControllerId=n/a');
    return null;
  }

  // ── 5-7. Local / relay / nothing ─────────────────────────────────────────
  final userProfile = ref.watch(currentUserProfileProvider).maybeWhen(
    data: (user) => user,
    orElse: () => null,
  );
  return buildRoutedRepository(ControllerRoute(
    ip: ip,
    controllerId: ref.watch(selectedControllerIdProvider),
    userId: userId,
    connectivity: connectivityStatus,
    webhookUrl: userProfile?.webhookUrl,
    pairedBridge: ref.watch(pairedBridgeStateProvider),
  ));
});

/// Everything the transport decision reads, for ONE controller.
class ControllerRoute {
  final String ip;

  /// The controller's account record id. Null when the address is not a
  /// registered controller (first-run discovery), which rules out the relay.
  final String? controllerId;
  final String? userId;
  final ConnectivityStatus connectivity;
  final String? webhookUrl;

  /// Whether a `bridge_registry` row is paired to [userId]. `unknown` routes
  /// exactly as before the eligibility gate existed (relay). See
  /// `lib/services/bridge_pairing.dart` for why this is existence, not
  /// freshness.
  final PairedBridgeState pairedBridge;

  const ControllerRoute({
    required this.ip,
    required this.controllerId,
    required this.userId,
    required this.connectivity,
    required this.webhookUrl,
    this.pairedBridge = PairedBridgeState.unknown,
  });
}

/// THE transport decision — steps 4-7 of [wledRepositoryProvider], as a
/// function of one controller, so the selected controller and every other
/// linked controller are routed by the same code:
///
///   offline                        → null
///   home network                   → [WledService] (direct, identity-checked)
///   away + account + controller id → [CloudRelayRepository]
///   anything else                  → null
///
/// There is deliberately no second way to reach a controller. A helper that
/// builds its own `WledService('http://…')` talks to the home network whatever
/// the phone is actually on: away from home it times out silently, and it
/// skips the identity check that stops a write landing on the wrong device.
///
/// [firestore] is for tests; production leaves it null and the relay uses the
/// app's own instance.
WledRepository? buildRoutedRepository(
  ControllerRoute route, {
  FirebaseFirestore? firestore,
}) {
  final connectivityStatus = route.connectivity;
  final controllerId = route.controllerId;
  final userId = route.userId;
  final ip = route.ip;

  // ── 4. Offline → no repository ───────────────────────────────────────────
  if (connectivityStatus == ConnectivityStatus.offline) {
    debugPrint('RepositoryInit: selected=null, network=offline, hasControllerId=n/a');
    return null;
  }

  final webhookUrl = route.webhookUrl;

  // ── 5. Local WiFi → always use direct HTTP ───────────────────────────────
  //
  // Direct HTTP to the controller is faster and more reliable than any relay.
  // The bridge/cloud relay paths are for remote access only.
  if (connectivityStatus == ConnectivityStatus.local) {
    debugPrint('RepositoryInit: selected=WledService, '
        'network=${connectivityStatus.name}, hasControllerId=$controllerId');
    // #92 — hand the LAN service the identity it is supposed to be driving so
    // it can prove the device before the session's first write. Null when no
    // controller is selected, which skips verification exactly as before.
    return WledService(
      'http://$ip',
      expectedControllerId: controllerId,
      // #94 — when the expected id is a legacy non-MAC doc id, the guard adopts
      // instead of refusing and hands the learned MAC here.
      onIdentityAdopted: (userId == null || controllerId == null)
          ? null
          : (mac) => adoptControllerIdentity(
                userId: userId,
                controllerDocId: controllerId,
                canonicalMac: mac,
              ),
      // #114 diagnostics — marks this as the ROUTED instance.
      recordsRouting: true,
    );
  }

  // ── 6. Remote + Firestore bridge relay ───────────────────────────────────
  if (userId != null && controllerId != null) {
    final hasWebhook = webhookUrl != null && webhookUrl.isNotEmpty;

    // Relay eligibility (2026-09-30). In bridge mode a queued command is only
    // ever picked up by a bridge paired to this account. With no registry row
    // there is nothing to pick it up: the command sat until the sweeper
    // expired it and the customer waited 45 s to be told to "check your
    // connection" (124 such commands across five live accounts in one week).
    // So: no repository. The apply gate then says at once that control from
    // away needs a bridge.
    //
    //   `none`    → no relay (this branch)
    //   `unknown` → relay, exactly as before this change (registry not yet
    //               answered; fail OPEN so a lookup gap never strands anyone)
    //   `paired`  → relay, whatever `lastSeen` says — a briefly offline
    //               bridge must take the "can't reach" path and recover alone
    //
    // Webhook mode is a Cloud Function, not a bridge, so it is never gated.
    if (!hasWebhook && route.pairedBridge == PairedBridgeState.none) {
      debugPrint('RepositoryInit: selected=null, '
          'network=${connectivityStatus.name}, hasControllerId=$controllerId, '
          'pairedBridge=none');
      return null;
    }

    final mode = hasWebhook ? 'Webhook relay' : 'ESP32 Bridge';
    final bridgeTarget = hasWebhook ? webhookUrl : 'firestore://$userId/commands';
    debugPrint('🏠 BridgeRouter: routing via BRIDGE, url=$bridgeTarget ($mode)');
    debugPrint('RepositoryInit: selected=CloudRelayRepository, '
        'network=${connectivityStatus.name}, hasControllerId=$controllerId');
    return CloudRelayRepository(
      userId: userId,
      controllerId: controllerId,
      controllerIp: ip,
      webhookUrl: webhookUrl ?? '',
      firestore: firestore,
    );
  }

  // ── 7. Remote but no relay path available ────────────────────────────────
  debugPrint('RepositoryInit: selected=null, '
      'network=${connectivityStatus.name}, hasControllerId=$controllerId');
  return null;
}

/// One controller to send to: its address, and its account record id when it
/// has one.
@immutable
class ControllerTarget {
  final String ip;
  final String? controllerId;

  /// What the customer called it, for messages. Never used for routing.
  final String? name;

  const ControllerTarget({required this.ip, this.controllerId, this.name});

  @override
  bool operator ==(Object other) =>
      other is ControllerTarget &&
      other.ip == ip &&
      other.controllerId == controllerId;

  @override
  int get hashCode => Object.hash(ip, controllerId);

  @override
  String toString() =>
      'ControllerTarget(${name ?? controllerId ?? 'unregistered'})';
}

/// THE per-controller repository factory: the repository for [target], routed
/// exactly as [wledRepositoryProvider] routes the selected controller.
///
/// The SELECTED controller is answered with [wledRepositoryProvider]'s own
/// instance rather than a second one. Two instances for one device would mean
/// two identity checks and two connections to a controller that accepts very
/// few, and it would let the two disagree about which transport is in use.
///
/// Cached per target by Riverpod, so a fan-out that runs on every tap does not
/// build a new repository — and open a new connection — every time.
final controllerRepositoryProvider =
    Provider.family<WledRepository?, ControllerTarget>((ref, target) {
  if (target.ip.isEmpty) return null;
  if (target.ip == ref.watch(selectedDeviceIpProvider)) {
    return ref.watch(wledRepositoryProvider);
  }

  if (ref.watch(demoModeProvider)) return DemoWledRepository();
  final authUser = ref.watch(authStateProvider).maybeWhen(
        data: (user) => user,
        orElse: () => null,
      );
  if (ReviewerSeedService.isReviewer(authUser)) return DemoWledRepository();

  final connectivityStatus =
      ref.watch(wledConnectivityStatusProvider).maybeWhen(
            data: (status) => status,
            orElse: () => _fallbackStatus(ref),
          );
  if (connectivityStatus == null) return null;

  final userProfile = ref.watch(currentUserProfileProvider).maybeWhen(
        data: (user) => user,
        orElse: () => null,
      );
  return buildRoutedRepository(ControllerRoute(
    ip: target.ip,
    controllerId: target.controllerId,
    userId: authUser?.uid,
    connectivity: connectivityStatus,
    webhookUrl: userProfile?.webhookUrl,
    pairedBridge: ref.watch(pairedBridgeStateProvider),
  ));
});

/// Provider for the currently selected controller's Firestore document ID.
/// Needed for cloud relay to identify which controller to target, and handed
/// to the LAN service as the identity it must prove (#92) before writing.
///
/// #118 — the selected RECORD's id, from [controllerSelectionProvider]. It used
/// to be found by matching the selected address against the controller list,
/// which answered "no id" whenever the two disagreed (another account's
/// address, a record's old address) and whenever the list was reloading: the
/// repository built then carried no identity expectation and could not use the
/// relay. An address the selection did not choose (a device being set up, or a
/// value written directly) is still matched against the list, as before.
final selectedControllerIdProvider = Provider<String?>((ref) {
  final selectedIp = ref.watch(selectedDeviceIpProvider);
  final selection = ref.watch(controllerSelectionProvider);
  if (selectedIp == null) return null;
  if (selection.controllerId != null && selection.ip == selectedIp) {
    return selection.controllerId;
  }

  final controllers = ref.watch(controllersStreamProvider).maybeWhen(
    data: (list) => list,
    orElse: () => <dynamic>[],
  );
  for (final controller in controllers) {
    if (controller.ip == selectedIp) {
      return controller.id;
    }
  }

  return null;
});

/// #118 — remembers, per account on this phone, the controller it most
/// recently connected to: the selection's tie-break when an account has
/// several records and its saved choice is gone. Watched by MainScaffold.
/// Stamped when the connection comes up.
final controllerConnectionStampProvider = Provider<void>((ref) {
  ref.listen<bool>(wledStateProvider.select((s) => s.connected), (_, next) {
    if (next) ref.read(controllerSelectionProvider.notifier).markConnected();
  });
});

/// Provider that fetches the total LED count from the connected WLED device.
/// Returns null if no device is connected or if the count cannot be fetched.
final deviceTotalLedCountProvider = FutureProvider<int?>((ref) async {
  final repo = ref.watch(wledRepositoryProvider);
  if (repo == null) return null;

  try {
    return await repo.getTotalLedCount();
  } catch (e) {
    debugPrint('Error fetching device LED count: $e');
    return null;
  }
});

/// Provider that fetches the full hardware LED configuration (buses, power, etc.)
/// from the connected WLED device via GET /json/cfg.
final deviceHardwareConfigProvider = FutureProvider<WledHardwareConfig?>((ref) async {
  final repo = ref.watch(wledRepositoryProvider);
  if (repo == null) return null;

  try {
    return await repo.getConfig();
  } catch (e) {
    debugPrint('Error fetching device hardware config: $e');
    return null;
  }
});

/// Provider for updating segment configuration on the WLED device.
/// Returns a function that can be called to update a segment's boundaries.
final updateSegmentConfigProvider = Provider<Future<bool> Function({
  required int segmentId,
  int? start,
  int? stop,
})>((ref) {
  return ({required int segmentId, int? start, int? stop}) async {
    final repo = ref.read(wledRepositoryProvider);
    if (repo == null) return false;

    try {
      return await repo.updateSegmentConfig(
        segmentId: segmentId,
        start: start,
        stop: stop,
      );
    } catch (e) {
      debugPrint('Error updating segment config: $e');
      return false;
    }
  };
});

/// Tag for a continuous-knob command class that coalesces latest-wins
/// inside [WledNotifier._postUpdate]. Discrete intents (power on/off,
/// pattern apply, preset load) MUST NOT be tagged — every tap must
/// execute. See [WledNotifier._postUpdate] for the gate logic.
const String _kTransientBrightness = 'brightness';
const String _kTransientSpeed = 'speed';
const String _kTransientColor = 'color';

/// Args carried forward when a transient write is coalesced. Stored in
/// [WledNotifier._transientPending] and replayed by the in-flight write's
/// `finally` block. Latest-wins: each new arrival overwrites the slot.
class _PendingPost {
  final bool? on;
  final int? brightness;
  final int? speed;
  final Color? color;
  final int? white;
  final bool? forceRgbwZeroWhite;
  final bool isManualChange;
  const _PendingPost({
    this.on,
    this.brightness,
    this.speed,
    this.color,
    this.white,
    this.forceRgbwZeroWhite,
    required this.isManualChange,
  });
}

/// Pure, deterministic background-poll cadence policy for [WledNotifier].
///
/// Extracted so the throttle/backoff logic is unit-testable without a
/// ProviderContainer. The goal is to stop the phone overwhelming its own
/// bridge with status polls — measured: 90% of all command timeouts were the
/// remote getState poll firing every 10s into a serial bridge queue.
///
///   • Remote base 10s / local base 1.5s (unchanged steady-state).
///   • Backgrounded → poll rarely (remote 60s) / slowly (local 10s): the user
///     isn't watching live state, so don't flood the queue.
///   • Failure backoff applies ONLY once the bridge is already marked offline
///     (consecutiveFailures >= downgradeThreshold). The first N failures stay
///     at base cadence so the offline indicator still trips on time; afterward
///     we stop hammering a dead bridge, capped at [maxBackoff], still polling
///     often enough to notice recovery.
class PollCadencePolicy {
  static const remoteBase = Duration(seconds: 10);
  static const localBase = Duration(milliseconds: 1500);
  static const remoteBackground = Duration(seconds: 60);
  static const localBackground = Duration(seconds: 10);
  static const maxBackoff = Duration(seconds: 120);

  static Duration intervalFor({
    required bool isRemote,
    required bool backgrounded,
    required int consecutiveFailures,
    required int downgradeThreshold,
  }) {
    final base = isRemote ? remoteBase : localBase;
    if (backgrounded) return isRemote ? remoteBackground : localBackground;
    // Failure backoff is remote-only: a LAN failure flips offline immediately
    // and a fast local retry is cheap. Kicks in only after the offline
    // threshold so the indicator isn't slowed.
    if (isRemote && consecutiveFailures >= downgradeThreshold) {
      final over = consecutiveFailures - downgradeThreshold; // 0,1,2,...
      final shift = (over + 1).clamp(1, 4); // mult 2,4,8,16
      final backed = base * (1 << shift);
      return backed > maxBackoff ? maxBackoff : backed;
    }
    return base;
  }
}

/// Thin lifecycle observer that forwards app foreground/background transitions
/// to [WledNotifier] so it can adjust poll cadence. Kept separate so the
/// notifier doesn't have to be a WidgetsBindingObserver itself.
class _WledPollLifecycleObserver extends WidgetsBindingObserver {
  _WledPollLifecycleObserver(this.onState);
  final void Function(AppLifecycleState) onState;
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => onState(state);
}

/// The clock [WledNotifier] reads for its age checks (build 133: how old the
/// polled per-channel power is). Tests override it.
final wledNotifierClockProvider =
    Provider<DateTime Function()>((ref) => DateTime.now);

/// Build 133 — how old a poll's per-channel power may be and still decide a
/// master power-ON (see [WledNotifier.togglePower]). The LAN poll runs every
/// 1.5 s and the relay poll every 10 s plus its round trip, so a healthy
/// session is always well inside this. Older than this the read is stale and
/// the ON stays master-only.
const Duration kChannelPowerSnapshotMaxAge = Duration(seconds: 30);

class WledNotifier extends Notifier<WledStateModel> {
  Timer? _poller;

  /// Nesting depth of [pausePolling] calls. While > 0 the poller issues no
  /// `getState` and does not reschedule itself.
  ///
  /// WHY (audit/SYNC_PACING_FIX_STATUS.md §1(c)): the poller runs CONCURRENTLY
  /// with a sync's flash writes. `_polling` only stops the poller stacking
  /// against ITSELF — nothing stopped it interleaving `getState` between a
  /// `psave` and the cfg commit, which is the concurrent-request half of the
  /// burst that precedes the observed wedge.
  ///
  /// A DEPTH, not a bool, because the Game Day path can legitimately nest:
  /// the calendar populate pauses around its whole loop, and a `syncAll` the
  /// loop triggers pauses again inside it. A bool would let the inner resume
  /// restart polling while the outer operation was still writing.
  int _pollPauseDepth = 0;

  /// True while any caller holds a polling pause.
  bool get isPollingPaused => _pollPauseDepth > 0;
  GammaWatchdog? _gammaWatchdog;
  ControllerRestartWatch? _restartWatch;
  bool _posting = false;
  bool _polling = false;
  bool _infoQueried = false;

  /// True while the app is backgrounded — drives poll-cadence backoff so a
  /// suspended app doesn't keep flooding the bridge queue with status polls.
  bool _appBackgrounded = false;

  /// Set in onDispose so the self-scheduling poller stops rescheduling after
  /// the notifier is torn down.
  bool _disposed = false;

  /// Per-transient-type in-flight gate + latest-wins pending slot.
  ///
  /// While a write of a given transient type (brightness/speed/color) is
  /// in flight, a newer write of the SAME type replaces the slot in
  /// [_transientPending] rather than issuing a second durable command.
  /// The in-flight write's `finally` block drains the slot recursively.
  /// Discrete commands (power, pattern apply) pass `transientType: null`
  /// and bypass this entirely.
  final Set<String> _transientInFlight = <String>{};
  final Map<String, _PendingPost> _transientPending = <String, _PendingPost>{};

  // Monotonically incremented for every _resolvePresetName invocation. The
  // resolver captures its seq at entry and aborts the write if a newer call
  // has since started — prevents a stale HTTP response from clobbering a
  // freshly-written user label.
  int _resolveSeq = 0;

  // Monotonically incremented by every optimistic device-state setter
  // (togglePower / setBrightness / setSpeed / setColor / setWarmWhite). Each
  // poll captures this value just before its getState dispatch and passes it
  // into [_applyStateData]; if the counter has since advanced (a newer
  // optimistic write landed while the poll was in flight), the poll's
  // device-echoed visual fields are suppressed at the commit site — closing
  // the #87b optimistic-UI vs stale-poll race. Distinct from [_resolveSeq]
  // (preset-name resolver) — different lifecycle, different write set.
  int _stateApplySeq = 0;

  /// Consecutive remote poll failures. After 3, bridge is marked unreachable
  /// even if it was previously confirmed — prevents stale "Connected" status.
  int _consecutiveRemoteFailures = 0;
  static const _maxRemoteFailuresBeforeDowngrade = 3;

  /// One-shot guard for the cold-start Now Playing label reconciliation.
  /// Flipped true on the first successful /json/state parse after notifier
  /// construction (or refreshConnection-driven rebuild), preventing
  /// subsequent polls from re-triggering reconcile. See
  /// ActivePresetLabelNotifier.reconcileWithDeviceState.
  bool _hasReconciledOnStartup = false;

  /// Flipped true at the END of the first successful _applyStateData, AFTER
  /// the cold-start reconciler has run. Gates the steady-state polling
  /// resolver: on the first poll, cold-start reconciliation owns the label
  /// outcome and the resolver does not touch activePresetLabelProvider;
  /// on subsequent polls, the resolver handles steady-state drift
  /// (preset changes + effect-only changes) via [_resolvePresetName] and
  /// the effect-drift clear branch. See the comment block in
  /// [_applyStateData] for the full lifecycle.
  bool _hasPolledOnce = false;

  /// Wall-clock time of the most recent [applyLocalPreview] /
  /// [applyPreviewSync] call. Within [_kLocalApplyPollSuppressWindow] of
  /// this stamp, [_applyStateData] skips writes to the visual fields the
  /// local apply just owned — preventing the polled (lossy) representation
  /// of the device state from clobbering the as-sent preview.
  ///
  /// The user-facing apply paths bypass `_postUpdate` and call `applyJson`
  /// directly, so the regular 1.5s periodic poller is the clobber source.
  /// Window sizing math (local mode, 1.5s poll cadence):
  ///   need ≥ poll_cadence + max_observed_echo_lag
  /// On-device validation of the 2s window showed a slow-effect residual
  /// race where the device's `/json/state` echo lagged >2s; a poll fired
  /// between window-close (2s) and next-cycle (3s) read the stale device
  /// state and clobbered. 3500ms covers two full poll cycles (3.0s) plus
  /// a 500ms buffer for slower effect transitions while still letting
  /// external visual-field changes surface within ~4s. Remote mode (10s
  /// cadence) sees no poll inside the window so the guard is a no-op there.
  DateTime? _lastLocalApplyAt;
  static const _kLocalApplyPollSuppressWindow =
      Duration(milliseconds: 3500);

  bool _isPollOverwriteSuppressed() {
    final at = _lastLocalApplyAt;
    if (at == null) return false;
    return DateTime.now().difference(at) < _kLocalApplyPollSuppressWindow;
  }

  // ── Build 133: per-channel power as the last trusted poll read it ───────
  //
  // [state] keeps segment 0 only, so it cannot say whether EVERY channel is
  // off. [togglePower] needs exactly that after a timed OFF (the OFF preset
  // stores every segment `on:false`). Each poll records `seg[].on` here.
  //
  // The read is trusted only while nothing can have changed it unseen:
  //  * every write this notifier sends forgets it ([_forgetChannelPower]),
  //    and a poll dispatched before that forget is not recorded (the epoch);
  //  * a poll inside the local-apply window, or one superseded by an
  //    optimistic setter, is not recorded;
  //  * a pause (sync, Game Day), a reconnect or a repository change forgets
  //    it;
  //  * at use it must be younger than [kChannelPowerSnapshotMaxAge] by the
  //    injected clock, and the notifier must be connected and fresh.
  // Anything else is UNKNOWN, and an unknown read keeps the master-only ON.
  Map<int, bool>? _channelPower;
  DateTime? _channelPowerReadAt;
  int _channelPowerEpoch = 0;

  DateTime _now() => ref.read(wledNotifierClockProvider)();

  void _forgetChannelPower() {
    _channelPowerEpoch++;
    _channelPower = null;
    _channelPowerReadAt = null;
  }

  void _recordChannelPower(
    Map<String, dynamic> data, {
    required bool trusted,
    DateTime? readAt,
  }) {
    if (!trusted) {
      _channelPower = null;
      _channelPowerReadAt = null;
      return;
    }
    final power = channelPowerFromState(data);
    _channelPower = power;
    _channelPowerReadAt = power == null ? null : (readAt ?? _now());
  }

  /// The recorded per-channel power when it may still be trusted, else null.
  Map<int, bool>? _trustedChannelPower() {
    final power = _channelPower;
    final at = _channelPowerReadAt;
    if (power == null || at == null) return null;
    if (!state.connected) return null;
    if (!ref.read(wledStateFreshProvider)) return null;
    if (_isPollOverwriteSuppressed()) return null;
    final age = _now().difference(at);
    // A clock that has gone backwards cannot vouch for the read either.
    if (age.isNegative || age > kChannelPowerSnapshotMaxAge) return null;
    return power;
  }

  /// #165 — what this notifier last wrote to [polledChannelPowerProvider],
  /// so it never has to read the display store back. [_shownChannelPowerSet]
  /// is false until the first write lands, so a fresh notifier always writes.
  Map<int, bool>? _shownChannelPower;
  bool _shownChannelPowerSet = false;

  /// #165 — hands the Home hero the per-channel power the last trusted poll
  /// read ([polledChannelPowerProvider]). Display only: nothing that sends
  /// reads it, and the notifier itself only ever writes it. Never throws
  /// into the poll parse; a fault here leaves [state] and polling untouched.
  void _publishPolledChannelPower(Map<int, bool>? power) {
    try {
      final next = power == null ? null : Map<int, bool>.unmodifiable(power);
      if (_shownChannelPowerSet && mapEquals(_shownChannelPower, next)) return;
      ref.read(polledChannelPowerProvider.notifier).state = next;
      _shownChannelPower = next;
      _shownChannelPowerSet = true;
    } catch (e) {
      debugPrint('WledNotifier: polled channel power publish failed: $e');
    }
  }

  /// #165 — what a poll a write may have raced (the apply window, an
  /// optimistic setter, any write since dispatch) does to the hero map.
  ///
  /// Such a poll cannot say a channel is OFF: it may have read the device
  /// before the write landed. It CAN say a channel is lit: polls run one at a
  /// time, so it read the device after the read the hero holds, and a channel
  /// it reports lit (master on, segment on) has been switched on since. So it
  /// only lights channels the hero holds dark (a pattern applied to every
  /// channel, a channel switched back on while a poll was out) and never
  /// darkens one; the next trusted poll replaces the whole map as before. If
  /// a later write has already switched that channel off again, it draws lit
  /// until that poll, which is how every channel drew before #165.
  ///
  /// Display only, like [_publishPolledChannelPower]; never throws into the
  /// poll parse.
  void _liftPolledChannelPower(
    Map<String, dynamic> data, {
    required bool masterOn,
  }) {
    try {
      final held = _shownChannelPower;
      if (!masterOn || held == null || !held.containsValue(false)) return;
      final read = channelPowerFromState(data);
      if (read == null) return;
      _publishPolledChannelPower({
        for (final e in held.entries) e.key: e.value || read[e.key] == true,
      });
    } catch (e) {
      debugPrint('WledNotifier: polled channel power lift failed: $e');
    }
  }

  @override
  WledStateModel build() {
    final s = WledStateModel.initial();
    // Lifecycle-aware poll backoff: when the app is backgrounded the user
    // isn't watching live state, so we poll far less often (don't flood the
    // bridge queue). Registration is defensive — a plain unit test without a
    // WidgetsBinding simply runs without lifecycle backoff (the cadence policy
    // is still exercised directly in PollCadencePolicy tests).
    final lifecycleObserver = _WledPollLifecycleObserver((appState) {
      final bg = appState == AppLifecycleState.paused ||
          appState == AppLifecycleState.hidden ||
          appState == AppLifecycleState.detached;
      if (bg == _appBackgrounded) return;
      _appBackgrounded = bg;
      if (!bg) {
        // Resumed: refresh immediately, then return to fast cadence.
        unawaited(_pollOnce());
      }
      _scheduleNextPoll();
    });
    try {
      WidgetsBinding.instance.addObserver(lifecycleObserver);
    } catch (_) {
      // No binding (unit test) — lifecycle backoff is inert here.
    }
    // Controller-defaults self-heal: on each NEW controller connect, remediate
    // the silent schedule-killers clock-health detects (failed NTP host, UTC
    // tz, 0,0 coords) plus the color-gamma standard — heal-only-broken, one
    // evaluation per connect, surgical POSTs. Fire-and-forget; failures retry
    // on the next connect. The endpoint guard in [shouldHealOnConnect] keeps
    // this to once per controller, so the frequent wledRepositoryProvider
    // rebuilds (connectivity/profile churn, each a fresh repo for the same
    // endpoint) don't re-fire the evaluation.
    ref.listen<WledRepository?>(wledRepositoryProvider, (prev, next) {
      // A different repository may be a different controller: what the last
      // poll read about its channels no longer applies (build 133).
      if (!identical(prev, next)) _forgetChannelPower();
      if (!shouldHealOnConnect(prev, next)) return;
      // Build 117 grey screen: after an account change the repository is
      // rebuilt INSIDE the provider graph's refresh, and the healer's first
      // reads (the selected controller, the facts publisher) re-entered a
      // provider that was still walking its own dependencies (Riverpod's
      // ConcurrentModificationError). The heal was already fire-and-forget;
      // it now starts one microtask later, after the refresh has finished.
      Future.microtask(() {
        if (_disposed) return;
        unawaited(ref.read(controllerDefaultsHealerProvider)());
      });
    }, fireImmediately: true);
    // #165 (display only): a different controller means the hero's
    // per-channel power is unknown until that controller's first trusted
    // poll. Keyed by endpoint, so the frequent rebuilds that hand back a
    // fresh repository for the same controller (#112 connectivity and
    // profile churn) keep it. Deferred one microtask: this can fire inside
    // the provider graph's refresh (build 117) and, via fireImmediately,
    // during build().
    ref.listen<WledRepository?>(wledRepositoryProvider, (prev, next) {
      if (polledChannelPowerEndpoint(prev) ==
          polledChannelPowerEndpoint(next)) {
        return;
      }
      Future.microtask(() {
        if (!_disposed) _publishPolledChannelPower(null);
      });
    }, fireImmediately: true);
    // Gamma watchdog: the connect heal above fires once per connect, so a
    // mid-session device-side gamma revert would persist until reconnect. This
    // re-asserts gamma on a low-frequency (≥60s) readback-gated cadence — a
    // healthy board incurs zero cfg writes (every tick is a GET that skips),
    // and a real revert costs exactly one corrective write. LAN-only; ticks
    // no-op off-LAN.
    final gammaWatchdog = ref.read(gammaWatchdogProvider);
    _gammaWatchdog = gammaWatchdog;
    gammaWatchdog.start();
    // +122 item 2 (TD-9): a restart on the SAME endpoint is not a new connect,
    // so the heal above never sees it. The watch reads uptime on the LAN and
    // re-runs the geometry heal on a drop or a cold start.
    final restartWatch = ref.read(controllerRestartWatchProvider);
    _restartWatch = restartWatch;
    restartWatch.start();
    _startPolling();
    ref.onDispose(() {
      _disposed = true;
      try {
        WidgetsBinding.instance.removeObserver(lifecycleObserver);
      } catch (_) {}
      _poller?.cancel();
      _poller = null;
      _gammaWatchdog?.stop();
      _gammaWatchdog = null;
      _restartWatch?.stop();
      _restartWatch = null;
    });
    return s;
  }

  /// Suspend background polling for the duration of a controller-write
  /// operation (a sync, a Game Day fire/populate).
  ///
  /// ALWAYS pair with [resumePolling] in a `finally` — a thrown sync must not
  /// leave the dashboard permanently un-polled.
  void pausePolling() {
    // The pause holder writes to the controller while nothing polls it.
    _forgetChannelPower();
    _pollPauseDepth++;
    if (_pollPauseDepth == 1) {
      _poller?.cancel();
      _poller = null;
      debugPrint('🔕 WledNotifier: polling paused');
    }
  }

  /// Release one pause. Polling restarts only when the LAST holder releases.
  ///
  /// Tolerates an unbalanced extra call (clamped at zero) rather than throwing:
  /// this runs in `finally` blocks on error paths, and an exception raised
  /// while unwinding another exception would mask the original failure.
  void resumePolling() {
    if (_pollPauseDepth == 0) return;
    _pollPauseDepth--;
    if (_pollPauseDepth == 0 && !_disposed) {
      debugPrint('🔔 WledNotifier: polling resumed');
      _scheduleNextPoll();
    }
  }

  void _startPolling() {
    _poller?.cancel();
    // Cold-start hydration: fire one immediate fetch so the dashboard doesn't
    // sit on WledStateModel.initial() for a full poll interval (BRIDGE_LATENCY
    // _AUDIT_2026-05 §1). `_pollOnce` is re-entry-safe (`_polling` guard) and
    // null-repo-safe; on null repo it returns silently and the scheduled loop
    // retries once the repository resolves.
    unawaited(_pollOnce());
    _scheduleNextPoll();
  }

  /// Self-scheduling background poll (replaces the old fixed Timer.periodic).
  ///
  /// One-shot timer that reschedules itself after every tick, with the
  /// interval computed by [PollCadencePolicy] — so the cadence adapts to
  /// app-background state and to consecutive-failure backoff. This is the
  /// SINGLE getState stream to the bridge: the previous separate 10s reconnect
  /// timer (unguarded, ran concurrently with this poller, doubling load on an
  /// already-struggling bridge) has been removed. This poller never stops on
  /// its own, so it also owns recovery detection.
  void _scheduleNextPoll() {
    if (_disposed) return;
    _poller?.cancel();
    // Paused: do NOT arm a timer. resumePolling() reschedules on release, so
    // the loop restarts exactly once, from the releasing caller.
    if (isPollingPaused) return;
    final interval = PollCadencePolicy.intervalFor(
      isRemote: ref.read(isRemoteModeProvider),
      backgrounded: _appBackgrounded,
      consecutiveFailures: _consecutiveRemoteFailures,
      downgradeThreshold: _maxRemoteFailuresBeforeDowngrade,
    );
    _poller = Timer(interval, () async {
      await _runPollTick();
      _scheduleNextPoll();
    });
  }

  /// One background poll attempt. Preserves the original periodic-callback
  /// semantics — in-flight + posting guards, remote-failure counting, the
  /// 3-strike offline downgrade, and the one-shot RGBW query — only the
  /// scheduling moved out into [_scheduleNextPoll].
  Future<void> _runPollTick() async {
    // A tick already queued when the pause landed must not fire the request.
    if (isPollingPaused) return;
    final service = ref.read(wledRepositoryProvider);
    if (service == null) return;
    if (_posting) return; // avoid fighting with user updates
    // In-flight guard: in remote mode CloudRelayRepository.getState() can take
    // up to 45s. Skipping while one is pending prevents the poll pile-up that
    // floods the bridge's serial queue — caps in-flight depth at 1.
    if (_polling) {
      debugPrint('🔍 BridgeRouter: poll skipped (previous in-flight)');
      return;
    }
    _polling = true;
    try {
      // Capture the state-apply token BEFORE dispatch. If an optimistic setter
      // advances the counter while this getState is in flight (the #87b race —
      // worst case a remote getState pending up to 45s), the commit below
      // suppresses the stale device-echoed visual fields.
      final tokenAtDispatch = _stateApplySeq;
      final channelPowerEpoch = _channelPowerEpoch;
      final readAt = _now();
      final data = await service.getState();
      // The container can tear down during the up-to-45s remote getState above.
      // Bail before any ref.read / state mutation so a post-dispose write can't
      // throw "Bad state: ... after dispose". The finally only touches the
      // _polling bool (safe post-dispose).
      if (_disposed) return;
      final isRemote = ref.read(isRemoteModeProvider);
      if (data == null) {
        if (isRemote) {
          _consecutiveRemoteFailures++;
          // Fix D: defer state.connected flip until threshold reached in
          // remote mode. A single null/timeout poll is normal during bridge
          // queue spikes and shouldn't trigger the disconnected indicator.
          // The same threshold gates both the dot and bridgeReachableProvider
          // so they flip together. Backoff (PollCadencePolicy) only engages
          // AFTER this threshold, so the indicator still trips on time.
          if (_consecutiveRemoteFailures >= _maxRemoteFailuresBeforeDowngrade) {
            if (state.connected) {
              state = state.copyWith(connected: false);
            }
            ref.read(bridgeReachableProvider.notifier).state = false;
          }
        } else {
          // Local mode: flip immediately as before — LAN HTTP failure is
          // more likely real (no queue layer to absorb transient spikes).
          if (state.connected) {
            state = state.copyWith(connected: false);
          }
          // Repository transitioned remote → local at some point; clear
          // any stacked remote failures so the next remote session starts
          // fresh (Fix D reset semantics).
          _consecutiveRemoteFailures = 0;
        }
        return;
      }
      // Reset the consecutive-failure counter on ANY successful poll — also
      // collapses the failure backoff back to base cadence on the next
      // schedule, and clears the offline indicator.
      _consecutiveRemoteFailures = 0;
      if (isRemote) {
        ref.read(bridgeReachableProvider.notifier).state = true;
      }
      try {
        _applyStateData(data,
            tokenAtDispatch: tokenAtDispatch,
            channelPowerEpochAtDispatch: channelPowerEpoch,
            readAt: readAt);
      } catch (e) {
        debugPrint('WLED parse state error: $e');
      }
    } finally {
      _polling = false;
    }

    // Query RGBW support once after connection
    if (!_infoQueried) {
      _infoQueried = true;
      try {
        final rgbw = await service.supportsRgbw();
        state = state.copyWith(supportsRgbw: rgbw);
      } catch (e) {
        debugPrint('supportsRgbw check failed: $e');
      }
    }
  }

  /// Single immediate state fetch — used right after a command completes so
  /// the UI reflects device-confirmed state without waiting for the next
  /// 1.5s periodic tick. Respects the same `_polling` guard as the periodic
  /// poller to avoid overlapping requests.
  Future<void> _pollOnce() async {
    if (_polling) return;
    final service = ref.read(wledRepositoryProvider);
    if (service == null) return;
    _polling = true;
    try {
      // Token captured before dispatch (see _runPollTick). The settle re-poll
      // from _postUpdate runs AFTER the optimistic write, so it captures the
      // current token and reconciles normally; only polls dispatched before a
      // newer optimistic write are suppressed.
      final tokenAtDispatch = _stateApplySeq;
      final channelPowerEpoch = _channelPowerEpoch;
      final readAt = _now();
      final data = await service.getState();
      if (data == null) return;
      try {
        _applyStateData(data,
            tokenAtDispatch: tokenAtDispatch,
            channelPowerEpochAtDispatch: channelPowerEpoch,
            readAt: readAt);
      } catch (e) {
        debugPrint('WLED parse state error (pollOnce): $e');
      }
    } catch (e) {
      debugPrint('WLED pollOnce failed: $e');
    } finally {
      _polling = false;
    }
  }

  /// Parse a full /json/state response and update all state fields.
  /// Used by both polling and refreshConnection to avoid duplication.
  void _applyStateData(
    Map<String, dynamic> data, {
    int? tokenAtDispatch,
    int? channelPowerEpochAtDispatch,
    DateTime? readAt,
  }) {
    final prevPresetId = state.presetId;
    final prevEffectId = state.effectId;
    // Within the post-apply window, polled writes to fields the local apply
    // just owned are suppressed so the dashboard preview reflects the
    // as-sent payload instead of snapping to the device's (lossy) echo.
    // Non-visual fields (paletteId, presetId, reverse, connected) update
    // either way — external state changes still surface.
    //
    // Two independent suppression conditions, OR'd:
    //   1. Time window (_isPollOverwriteSuppressed) — covers the apply-path
    //      lossy-echo race (pattern/effect/grp/spc reduced by /json/state).
    //   2. Sequence token (#87b) — covers the optimistic-setter race: a poll
    //      whose getState was dispatched BEFORE the latest optimistic write
    //      (togglePower/setBrightness/setSpeed/setColor/setWarmWhite) carries a
    //      stale tokenAtDispatch and must not snap the UI back to pre-tap state.
    //      A null token (e.g. the test seam) skips this check.
    final suppressVisual = _isPollOverwriteSuppressed() ||
        (tokenAtDispatch != null && tokenAtDispatch != _stateApplySeq);
    // Build 133: the per-channel power this poll read, unless a write may
    // have landed after it was dispatched (see [_trustedChannelPower]).
    final channelPowerTrusted = !suppressVisual &&
        (channelPowerEpochAtDispatch == null ||
            channelPowerEpochAtDispatch == _channelPowerEpoch);
    _recordChannelPower(
      data,
      trusted: channelPowerTrusted,
      readAt: readAt,
    );
    // #165: captured now, published once [state] is updated (below).
    final polledChannelPower = channelPowerTrusted ? _channelPower : null;
    final isOn = (data['on'] as bool?) ?? (data['bri'] != null ? (data['bri'] as int) > 0 : state.isOn);
    final bri = (data['bri'] as int?) ?? state.brightness;
    int speed = state.speed;
    int intensity = state.intensity;

    // Parse active preset ID from WLED state (0 = no preset active)
    final ps = (data['ps'] is num) ? (data['ps'] as num).toInt() : state.presetId;

    // WLED 'seg' in /json/state can be either a List or a single Map depending on build.
    final dynamic segAny = data['seg'];
    Map<dynamic, dynamic>? firstSeg;
    if (segAny is List && segAny.isNotEmpty) {
      final s0 = segAny.first;
      if (s0 is Map) firstSeg = s0;
    } else if (segAny is Map) {
      firstSeg = segAny;
    }

    int effectId = state.effectId;
    int paletteId = state.paletteId;
    bool reverse = state.reverse;
    int colorGroupSize = state.colorGroupSize;
    int spacing = state.spacing;

    if (firstSeg != null) {
      final sx = firstSeg['sx'];
      if (sx is int) speed = sx;

      final ix = firstSeg['ix'];
      if (ix is int) intensity = ix;

      final fx = firstSeg['fx'];
      if (fx is int) effectId = fx;

      final pal = firstSeg['pal'];
      if (pal is int) paletteId = pal;

      final rev = firstSeg['rev'];
      if (rev is bool) reverse = rev;

      // WLED grouping/spacing for spaced patterns (e.g. "1 On 2 Off").
      // Without parsing these, the home dashboard preview falls back to
      // "all on" defaults even though the device is showing the spacing.
      final grp = firstSeg['grp'];
      if (grp is int) colorGroupSize = grp.clamp(1, 64);

      final spc = firstSeg['spc'];
      if (spc is int) spacing = spc.clamp(0, 64);

      final cols = firstSeg['col'];
      if (cols is List && cols.isNotEmpty && cols.first is List) {
        final List<Color> colorSequence = [];
        Color? primaryColor;
        int ww = state.warmWhite;

        // Solid mode (fx=0) only uses col[0]; col[1]/col[2] in solid are
        // residual values from prior writes (audit 2026-05-29). Take just
        // the primary slot so the preview and the persisted-label
        // fingerprint stay aligned with what the device is actually
        // rendering. Non-solid effects can legitimately use multi-slot
        // colors, so they parse all entries as before.
        final Iterable<dynamic> colsToParse =
            effectId == 0 ? cols.take(1) : cols;

        for (final c in colsToParse) {
          if (c is List && c.length >= 3) {
            final rr = (c[0] as num).toInt().clamp(0, 255);
            final gg = (c[1] as num).toInt().clamp(0, 255);
            final bb = (c[2] as num).toInt().clamp(0, 255);

            if (rr > 0 || gg > 0 || bb > 0) {
              colorSequence.add(Color.fromARGB(255, rr, gg, bb));
            }

            if (primaryColor == null) {
              primaryColor = Color.fromARGB(255, rr, gg, bb);
              if (c.length >= 4) {
                ww = (c[3] as num).toInt().clamp(0, 255);
              }
            }
          }
        }

        if (primaryColor != null && !suppressVisual) {
          state = state.copyWith(
            color: primaryColor,
            warmWhite: ww,
            colorSequence: colorSequence,
          );
        }
      }
    }

    if (suppressVisual) {
      // Visual fields owned by [applyLocalPreview] (isOn, brightness, speed,
      // intensity, effectId, colorGroupSize, spacing, color, colorSequence)
      // stay at their just-applied values. Non-visual fields still update.
      state = state.copyWith(
        paletteId: paletteId,
        presetId: ps,
        reverse: reverse,
        connected: true,
      );
    } else {
      state = state.copyWith(
        isOn: isOn,
        brightness: bri,
        speed: speed,
        intensity: intensity,
        effectId: effectId,
        paletteId: paletteId,
        presetId: ps,
        reverse: reverse,
        colorGroupSize: colorGroupSize,
        spacing: spacing,
        connected: true,
      );
    }

    // Mark that we have received a live fetch
    ref.read(wledStateFreshProvider.notifier).state = true;

    // #165: the hero draws a channel the device reports off as dark. DISPLAY
    // ONLY (see [polledChannelPowerProvider]). A trusted master-off read
    // publishes unknown, so the next master ON never draws a dark house. A
    // poll a write may have raced (the apply window, an optimistic setter,
    // any write since dispatch) keeps the last published read on screen,
    // except that it lights a channel it reports lit
    // ([_liftPolledChannelPower]).
    if (channelPowerTrusted) {
      _publishPolledChannelPower(isOn ? polledChannelPower : null);
    } else {
      _liftPolledChannelPower(data, masterOn: isOn);
    }

    // First-poll cold-start is handled by
    // activePresetLabelProvider.reconcileWithDeviceState in
    // app_providers.dart, gated by [_hasReconciledOnStartup] below. This
    // resolver handles steady-state drift only — when the device's effect
    // or preset changes after [_hasPolledOnce] is true without a
    // corresponding user-driven label write within the 3-second race-guard
    // window. On the first poll all three branches are skipped so
    // reconcile owns the label outcome and the persisted fingerprint
    // controls whether a previously-set label is restored.
    if (_hasPolledOnce) {
      // Preset slot changed to a new non-zero value → resolve the
      // device-side preset name and write it via setLabelWithFingerprint.
      // Race-guard inside [_resolvePresetName] protects against a
      // user-driven label write landing while fetchPresetNames is in flight.
      if (ps > 0 && ps != prevPresetId) {
        _resolvePresetName(ps);
      }

      // Preset slot dropped to 0. Use the custom effect name when present
      // (Lumina-set), otherwise clear so the dashboard falls through to the
      // P3 effect-name display.
      if (ps <= 0 && prevPresetId > 0) {
        try {
          final customName = state.customEffectName;
          if (customName != null && customName.isNotEmpty) {
            // `state` here is the Notifier's WledStateModel (just updated by
            // the surrounding _applyStateData call), so we can fingerprint
            // against it directly rather than re-reading wledStateProvider.
            ref
                .read(activePresetLabelProvider.notifier)
                .setLabelWithFingerprint(customName, state);
          } else {
            ref.read(activePresetLabelProvider.notifier).clear();
          }
        } catch (e) {
          debugPrint('Error in WledNotifier clearing preset label: $e');
        }
      }

      // Effect drifted on-device without a matching preset change (manual
      // WLED web-UI tap, autopilot fired, wall switch loaded a different
      // scene, etc.). The persisted Lumina label is no longer truthful —
      // clear it so the dashboard falls through to the live effect name.
      // The 3-second race guard prevents this from clobbering a label the
      // user just set when the device's response races ahead of the
      // optimistic state update.
      if (ps == prevPresetId && effectId != prevEffectId) {
        try {
          final notifier = ref.read(activePresetLabelProvider.notifier);
          final lastSet = notifier.labelUserSetAt;
          final recentUserWrite = lastSet != null &&
              DateTime.now().difference(lastSet).inSeconds < 3;
          if (!recentUserWrite) {
            debugPrint(
                '🏷️ Effect drift detected (fx $prevEffectId → $effectId, ps unchanged at $ps), clearing stale label');
            notifier.clear();
          } else {
            debugPrint(
                '🏷️ Effect drift detected (fx $prevEffectId → $effectId), '
                'but recent user write ${DateTime.now().difference(lastSet).inMilliseconds}ms ago — label preserved');
          }
        } catch (e) {
          debugPrint('Error in WledNotifier drift clear: $e');
        }
      }
    }

    // One-shot cold-start reconciliation of any persisted Now Playing
    // label intent against the freshly-parsed device state. Fires on the
    // first successful poll after notifier construction; subsequent polls
    // are no-ops because the notifier's escrow has been emptied. See
    // ActivePresetLabelNotifier.reconcileWithDeviceState for the
    // fingerprint-matching logic.
    if (!_hasReconciledOnStartup) {
      _hasReconciledOnStartup = true;
      try {
        ref
            .read(activePresetLabelProvider.notifier)
            .reconcileWithDeviceState(state);
      } catch (e) {
        debugPrint('🏷️ Reconcile on startup failed: $e');
      }
    }

    // Flip the steady-state gate ONLY after the cold-start reconciler has
    // run on this poll. The drift branches above check this flag at the top
    // of the next poll so they don't see the first poll's effectId/ps
    // values as "drift from the initial WledStateModel.initial() zeros".
    _hasPolledOnce = true;
  }

  /// Test-only entry point that directly drives the polling parse + drift
  /// handlers without going through the periodic Timer. Tests can simulate
  /// a sequence of polls by calling this with successive state maps.
  @visibleForTesting
  void applyStateDataForTest(Map<String, dynamic> data) {
    _applyStateData(data);
  }

  @visibleForTesting
  bool get hasPolledOnceForTest => _hasPolledOnce;

  @visibleForTesting
  bool get hasReconciledOnStartupForTest => _hasReconciledOnStartup;

  // ── Poll-throttle test hooks (cut bridge backpressure) ──────────────
  @visibleForTesting
  Future<void> debugPollOnce() => _pollOnce();

  @visibleForTesting
  Future<void> debugRunPollTick() => _runPollTick();

  @visibleForTesting
  bool get debugIsPolling => _polling;

  @visibleForTesting
  int get debugConsecutiveFailures => _consecutiveRemoteFailures;

  @visibleForTesting
  set debugBackgrounded(bool v) => _appBackgrounded = v;

  /// The interval the next scheduled poll would use, given current failure /
  /// background state. Mirrors what [_scheduleNextPoll] reads.
  @visibleForTesting
  Duration debugNextPollInterval() => PollCadencePolicy.intervalFor(
        isRemote: ref.read(isRemoteModeProvider),
        backgrounded: _appBackgrounded,
        consecutiveFailures: _consecutiveRemoteFailures,
        downgradeThreshold: _maxRemoteFailuresBeforeDowngrade,
      );

  /// Fetches preset names from the WLED controller and sets the active label.
  /// If the requested preset isn't in the cached map (e.g. it was added
  /// after we first fetched), drop the cache and retry once.
  ///
  /// Concurrency: every call captures its own seq at entry. After the awaited
  /// HTTP returns, we abort if a newer call has started OR if the label was
  /// written within the last 3 s — that window covers the case where the user
  /// taps a pattern card while a stale resolution is still in flight.
  Future<void> _resolvePresetName(int presetId) async {
    final service = ref.read(wledRepositoryProvider);
    if (service == null) return;

    final seq = ++_resolveSeq;

    try {
      var presetNames = await service.fetchPresetNames();
      var name = presetNames[presetId];
      if (name == null || name.isEmpty) {
        service.invalidatePresetCache();
        presetNames = await service.fetchPresetNames();
        name = presetNames[presetId];
      }
      if (name != null && name.isNotEmpty) {
        // Guard 1: a newer resolution has started — drop this stale write.
        if (seq != _resolveSeq) {
          debugPrint('🏷️ Preset $presetId → "$name" superseded (seq=$seq, latest=$_resolveSeq)');
          return;
        }
        // Guard 2: the label was just set (e.g. user tapped a pattern card)
        // — don't clobber a fresh user-driven write with a stale device ps.
        final notifier = ref.read(activePresetLabelProvider.notifier);
        final lastSet = notifier.labelUserSetAt;
        if (lastSet != null &&
            DateTime.now().difference(lastSet).inSeconds < 3) {
          debugPrint('🏷️ Preset $presetId → "$name" skipped (label set ${DateTime.now().difference(lastSet).inMilliseconds}ms ago)');
          return;
        }
        // `state` here is the Notifier's WledStateModel; passing it directly
        // avoids a second provider read and ensures the fingerprint reflects
        // exactly the state that this resolver is naming.
        notifier.setLabelWithFingerprint(name, state);
        debugPrint('🏷️ Resolved WLED preset $presetId → "$name"');
      }
    } catch (e) {
      debugPrint('🏷️ Preset name lookup failed for $presetId: $e');
    }
  }

  /// Force refresh connection state - call when app resumes from background
  Future<void> refreshConnection() async {
    debugPrint('🔄 WledNotifier: Refreshing connection...');
    // Unblock the poller/poster in case a Future hung across the suspend.
    // Without this, a stuck flag would cause every subsequent 1.5s tick to
    // return early and the connection would appear permanently lost.
    _polling = false;
    _posting = false;
    // Fix D: reset the remote-failure counter on app-resume / explicit
    // reconnect so a successful refresh doesn't inherit stale failures
    // accumulated before the suspend.
    _consecutiveRemoteFailures = 0;
    // Mark state as stale until fresh data arrives
    ref.read(wledStateFreshProvider.notifier).state = false;
    _forgetChannelPower();
    final service = ref.read(wledRepositoryProvider);
    if (service == null) {
      debugPrint('🔄 WledNotifier: No repository available');
      return;
    }

    // Purge cached device capabilities + preset names and drop any stale
    // connection-level resources so the first request after resume doesn't
    // sit on an iOS-invalidated socket.
    service.reset();

    try {
      // Token captured before dispatch (see _runPollTick).
      final tokenAtDispatch = _stateApplySeq;
      final channelPowerEpoch = _channelPowerEpoch;
      final readAt = _now();
      final data = await service.getState();
      if (data != null) {
        debugPrint('🔄 WledNotifier: Connection restored');
        // Full state parse — colors, effect, speed, reverse, etc.
        _applyStateData(data,
            tokenAtDispatch: tokenAtDispatch,
            channelPowerEpochAtDispatch: channelPowerEpoch,
            readAt: readAt);
        // Query RGBW support if not yet done
        if (!_infoQueried) {
          _infoQueried = true;
          try {
            final rgbw = await service.supportsRgbw();
            state = state.copyWith(supportsRgbw: rgbw);
          } catch (e) {
            debugPrint('Error in WledNotifier querying RGBW support: $e');
          }
        }
        // Restart polling to keep state fresh
        _startPolling();
      } else {
        debugPrint('🔄 WledNotifier: Connection failed, starting reconnect timer');
        state = state.copyWith(connected: false);
        _scheduleNextPoll();
      }
    } catch (e) {
      debugPrint('🔄 WledNotifier: Refresh failed: $e');
      state = state.copyWith(connected: false);
      _scheduleNextPoll();
    }
  }

  /// Master power — the Home power circle, voice (dashboard, deep link,
  /// Siri) and the other master callers.
  ///
  /// Build 133: after a timed OFF the OFF preset leaves every segment
  /// `on:false`, so `{"on":true}` alone brought the master up with every
  /// channel dark. Turning ON now reads the per-channel power the last
  /// trusted poll recorded: when it shows EVERY channel off, the ON names
  /// every channel ([buildMasterPowerOnPayload] → the "All Channels On"
  /// body). At least one channel on, or the read unknown or stale, keeps the
  /// master-only ON, so a channel switched off on purpose stays off.
  ///
  /// The channels named are the display census — device buses on the LAN,
  /// the #91 fallback off it (the relay has no `/json/cfg`), the same
  /// fallback [setChannelPower] uses. The decision is made before the first
  /// await, from what the app already knows: no extra read, so a power tap
  /// is as quick as before. App-side only; the stored OFF preset is untouched.
  Future<WriteResult> togglePower(bool value,
      {bool isManualChange = true}) async {
    debugPrint('🔌 togglePower called: $value (manual: $isManualChange)');
    final relightAll = value ? _relightAllChannelsPayload() : null;
    _stateApplySeq++;
    state = state.copyWith(isOn: value);
    if (relightAll != null) {
      debugPrint('🔌 togglePower: every channel was off — naming '
          '${(relightAll['seg'] as List).length} channels ON');
      return _postUpdate(
        on: true,
        statePayload: relightAll,
        isManualChange: isManualChange,
      );
    }
    // Only send power state - don't include brightness when turning off
    return _postUpdate(on: value, isManualChange: isManualChange);
  }

  /// The every-channel ON body when the trusted live read shows every
  /// channel off; null for the master-only ON.
  Map<String, dynamic>? _relightAllChannelsPayload() {
    final live = _trustedChannelPower();
    if (live == null) return null;
    final ids = [
      for (final c in ref.read(displayChannelsProvider).channels) c.id,
    ];
    final payload =
        buildMasterPowerOnPayload(liveChannelPower: live, channelIds: ids);
    return payload.containsKey('seg') ? payload : null;
  }

  /// PER-CHANNEL power (P1-43) — the ADDITIVE seg-scoped counterpart to the
  /// whole-house master [togglePower]. Firmware segment independence is
  /// bench-proven; the app previously had no way to express a per-seg off
  /// (power was master-only). Reads LIVE device state (master + which channels'
  /// segments are on) and force-refreshes the hardware config for fresh bounds,
  /// then emits the policy payload from [buildChannelPowerPayload]. Routes
  /// through applyJson (`/json/state` only — NO cfg writes). Leaves
  /// [togglePower] and its master callers (dashboard circle, voice, Game Day /
  /// Neighborhood resume) untouched.
  Future<WriteResult> setChannelPower(int channelId, bool on,
      {bool isManualChange = true}) async {
    debugPrint('🔌 setChannelPower ch$channelId → $on');
    // This write changes which channels are lit (build 133).
    _forgetChannelPower();
    final service = ref.read(wledRepositoryProvider);
    if (service == null) {
      if (state.connected) state = state.copyWith(connected: false);
      return _blockedResult();
    }

    // 1. LIVE state — master + which channels' segments are currently on.
    //    Never guess from cached UI state (per policy).
    var masterOn = state.isOn;
    final litChannelIds = <int>{};
    try {
      final live = await service.getState();
      if (live != null) {
        masterOn = live['on'] == true;
        final segs = live['seg'];
        if (segs is List) {
          for (final s in segs) {
            if (s is Map && s['on'] == true && s['id'] is int) {
              litChannelIds.add(s['id'] as int);
            }
          }
        }
      }
    } catch (_) {
      // Fall back to cached master + empty lit set; better to act than stall.
    }

    // 2. CHANNEL CENSUS (#95: ids only — the builder no longer emits bounds).
    //
    //    The refresh stays. It was introduced for FRESH BOUNDS (P1-42), and
    //    bounds are gone — but it also does a second job that is easy to miss
    //    and expensive to get wrong: it guarantees the census is POPULATED.
    //    Case 3 (master off + channel on) enumerates every channel so master-on
    //    doesn't relight the whole house; with a cold `deviceChannelsProvider`
    //    and no re-fetch, that enumeration collapses to the target alone and
    //    the house comes up lit. Removing the refresh as "bounds-only" caused
    //    exactly that, and the integration test caught it.
    //
    //    Cached list captured first so the enumeration still has ids if the
    //    refresh fails.
    //
    //    #91: that fallback is `displayChannelsProvider`, not
    //    `deviceChannelsProvider`. OFF-LAN the refresh below ALWAYS resolves to
    //    null (`CloudRelayRepository.getConfig()` is a stub) AND the cached list
    //    is empty for the same reason — so case 3 collapsed to the target
    //    channel alone and turning one channel on lit the whole house, exactly
    //    the failure the integration test caught on LAN. Display provenance is
    //    sound HERE, and only here, because the census contributes ids and
    //    nothing else: `buildChannelPowerPayload` emits `{id, on}` per channel
    //    and has emitted no bounds since #95.
    final cachedChannels = ref.read(displayChannelsProvider).channels;
    List<DeviceChannel> channels;
    try {
      ref.invalidate(deviceHardwareConfigProvider);
      final cfg = await ref
          .read(deviceHardwareConfigProvider.future)
          .timeout(const Duration(seconds: 3), onTimeout: () => null);
      channels = deviceChannelsFromConfig(cfg);
    } catch (_) {
      channels = const [];
    }
    if (channels.isEmpty) channels = cachedChannels;

    // 3. Build the policy payload.
    final payload = buildChannelPowerPayload(
      channelId: channelId,
      on: on,
      masterOn: masterOn,
      litChannelIds: litChannelIds,
      channels: channels,
    );

    // 4. Optimistic master reflection: only the master-writing cases carry a
    //    top-level `on`. Seg-scoped writes leave master as-is.
    if (payload.containsKey('on')) {
      state = state.copyWith(isOn: payload['on'] == true);
    }

    if (isManualChange) {
      try {
        ref.read(scheduleEnforcementServiceProvider).recordManualOverride();
      } catch (e) {
        debugPrint('Could not record manual override: $e');
      }
      SyncWarningDialog.autoPauseIfInSync(ref);
    }

    final ok = await service.applyJson(payload);
    if (!ok) {
      // #92b — an identity refusal is NOT a connectivity problem, and telling
      // the user to check their connection would send them to fix the wrong
      // thing. `takeIdentityRefusalMessage` returns non-null only when this
      // failure WAS a refusal; otherwise the ordinary sentence stands.
      final refusal = takeIdentityRefusalMessage();
      if (refusal == null && state.connected) {
        state = state.copyWith(connected: false);
        _scheduleNextPoll();
      }
      return _reportFailure(_failedWrite(refusal));
    }
    return const WriteResult.success();
  }

  Future<WriteResult> setBrightness(int bri,
      {bool isManualChange = true}) async {
    _stateApplySeq++;
    state = state.copyWith(brightness: bri);
    // Always send power state with brightness to ensure WLED interprets correctly
    return _postUpdate(
      on: state.isOn,
      brightness: bri,
      isManualChange: isManualChange,
      transientType: _kTransientBrightness,
    );
  }

  Future<WriteResult> setSpeed(int sx, {bool isManualChange = true}) async {
    _stateApplySeq++;
    state = state.copyWith(speed: sx);
    return _postUpdate(
      speed: sx,
      isManualChange: isManualChange,
      transientType: _kTransientSpeed,
    );
  }

  Future<WriteResult> setColor(Color color,
      {bool isManualChange = true}) async {
    _stateApplySeq++;
    state = state.copyWith(color: color);
    // Force W=0 unconditionally so the dedicated white LED never mixes into a
    // picked color. This closes the cold-start pink residual: supportsRgbw
    // defaults false and flips true only after the async /json/info probe, so
    // gating zero-white on it let a desaturated red take the auto-white-
    // extraction branch (W = min(r,g,b)) before the probe resolved → pink.
    // The device LED type (RGBW vs RGB) is itself only known via async probes,
    // so there is no early synchronous signal to gate on — and forcing W=0 is
    // safe for both strip types: on RGBW it's the desired pure-color path
    // (gamma handles accuracy), and on an RGB bus WLED ignores the W channel.
    // Pure dark red (G=B=0) is byte-identical either way (min=0), so it stays
    // unaffected. Intentional white (setWarmWhite) is a separate path and still
    // honors supportsRgbw.
    return _postUpdate(
      color: color,
      forceRgbwZeroWhite: true,
      isManualChange: isManualChange,
      transientType: _kTransientColor,
    );
  }

  Future<WriteResult> setWarmWhite(int white,
      {bool isManualChange = true}) async {
    _stateApplySeq++;
    final clamped = white.clamp(0, 255);
    state = state.copyWith(warmWhite: clamped);
    // Send an update including current color and the updated white channel
    // (same _kTransientColor channel as setColor — both write the col[] array,
    // so they coalesce together latest-wins).
    return _postUpdate(
      color: state.color,
      white: state.supportsRgbw ? clamped : null,
      isManualChange: isManualChange,
      transientType: _kTransientColor,
    );
  }

  /// Sets Lumina pattern metadata (colors, effect name) when a pattern is applied.
  /// This preserves the rich information from Lumina's AI response so it displays
  /// correctly on the home screen even after device polling overwrites raw values.
  void setLuminaPatternMetadata({
    List<Color>? colorSequence,
    List<String>? colorNames,
    String? effectName,
  }) {
    state = state.copyWith(
      colorSequence: colorSequence,
      colorNames: colorNames,
      customEffectName: effectName,
    );
    debugPrint('🎨 Set Lumina pattern metadata: ${colorSequence?.length ?? 0} colors, effect: $effectName');
  }

  /// Applies a pattern to the local preview state without requiring device connection.
  /// This allows users to see the roofline LED preview on the house image even when
  /// the WLED controller is offline. The next successful device poll will sync with
  /// actual device state.
  ///
  /// [colorGroupSize] and [spacing] map to WLED `grp`/`spc`. Pass them when
  /// applying spacing patterns (e.g. "1 On 2 Off") so the home dashboard
  /// roofline preview matches the device. They reset to defaults (1/0) when
  /// not provided so non-spaced patterns clear any previous spacing.
  ///
  /// Also arms the poll-overwrite suppression window so the next ~2s of
  /// polls don't clobber these just-applied visual fields with the device's
  /// (lossy) echo of the same payload. See [_isPollOverwriteSuppressed].
  void applyLocalPreview({
    required List<Color> colors,
    required int effectId,
    int speed = 128,
    int intensity = 128,
    int brightness = 255,
    String? effectName,
    int colorGroupSize = 1,
    int spacing = 0,
    // The as-sent `pal`, when the caller knows it. The dashboard hero tells a
    // Blocks look (fx 83 + pal 5) from an Alternating one (fx 83 + pal 0) by
    // it; null keeps the previous value until the next poll corrects it.
    int? paletteId,
  }) {
    state = state.copyWith(
      isOn: true,
      colorSequence: colors,
      color: colors.isNotEmpty ? colors.first : Colors.white,
      effectId: effectId,
      paletteId: paletteId,
      speed: speed,
      intensity: intensity,
      brightness: brightness,
      customEffectName: effectName,
      colorGroupSize: colorGroupSize,
      spacing: spacing,
    );
    _lastLocalApplyAt = DateTime.now();
    _forgetChannelPower(); // an apply sets channel power (build 133)
    debugPrint('🎨 Applied local preview: ${colors.length} colors, effect: $effectName, grp=$colorGroupSize spc=$spacing (offline OK)');
  }

  /// Single chokepoint every user-initiated apply path routes through.
  ///
  /// Writes the as-sent payload to [wledStateProvider] (via
  /// [applyLocalPreview]) so the dashboard hero stays aligned with what
  /// was just sent to the device. Also arms the poll-overwrite
  /// suppression window via [applyLocalPreview]'s timestamp side effect.
  void applyPreviewSync({
    required List<Color> colors,
    required int effectId,
    String? effectName,
    int speed = 128,
    int intensity = 128,
    int brightness = 255,
    int colorGroupSize = 1,
    int spacing = 0,
    int? paletteId,
  }) {
    applyLocalPreview(
      colors: colors,
      effectId: effectId,
      speed: speed,
      intensity: intensity,
      brightness: brightness,
      effectName: effectName,
      colorGroupSize: colorGroupSize,
      spacing: spacing,
      paletteId: paletteId,
    );
  }

  /// Persistent-pattern apply chokepoint for non-user writers (schedule,
  /// autopilot, scene, geofence, Game Day, AI design, etc.).
  ///
  /// Wraps [WledRepository.applyJson] and on success fans the change out to
  /// the same UI surfaces the cluster fix already paired manually at each
  /// call site:
  ///
  ///   • [wledStateProvider] via [applyPreviewSync]
  ///     (visual cache + dashboard hero)
  ///   • [activePresetLabelProvider] via [setLabelWithFingerprint]
  ///     (Now Playing chip) — ONLY when [labelHint] is non-null
  ///
  /// [labelHint] semantics — important:
  ///   • Non-null  → PERSISTENT pattern change (scheduled, autopilot, scene,
  ///     geofence, manually applied). Updates label.
  ///   • null      → TRANSIENT effect (score-celebration flash, override-
  ///     restore returning to prior state). Device write + visual cache
  ///     update happens but Now Playing stays at whatever persistent
  ///     pattern the user had — the flash does not steal the label.
  ///
  /// Payload extraction is defensive: missing fields fall back to current
  /// state. A `{'on': false}` power-off payload is handled specially —
  /// only [wledStateProvider.isOn] is updated; the label is left alone
  /// (the cluster fix's TurnOff teardown owns the label-clear-on-off
  /// case separately).
  ///
  /// Returns whatever [WledRepository.applyJson] returned. On a write
  /// failure no provider is mutated.
  Future<bool> applyPayloadWithLabel(
    Map<String, dynamic> payload, {
    required String? labelHint,
  }) async {
    final repo = ref.read(wledRepositoryProvider);
    if (repo == null) return false;

    _forgetChannelPower(); // an apply sets channel power (build 133)
    final success = await repo.applyJson(payload);
    if (!success) return false;

    // Power-off short-circuit: don't fan a black-render to the preview hero.
    if (payload['on'] == false) {
      state = state.copyWith(isOn: false);
      if (labelHint != null) {
        ref
            .read(activePresetLabelProvider.notifier)
            .setLabelWithFingerprint(labelHint, state);
      }
      return true;
    }

    final current = state;
    // The DESIGN seg, not seg[0] — applyChannelFilter now emits the #67 full
    // partition, so an apply scoped away from channel 0 puts the exclusion
    // `{id:0, on:false}` first. Reading that as the design blanked the preview.
    final Map<String, dynamic>? firstSeg = firstDesignSeg(payload['seg']);

    final effectId = _asInt(firstSeg?['fx']) ?? current.effectId;
    final speed = _asInt(firstSeg?['sx']) ?? current.speed;
    final intensity = _asInt(firstSeg?['ix']) ?? current.intensity;
    final brightness = _asInt(payload['bri']) ?? current.brightness;

    List<Color> colors;
    final colArr = firstSeg?['col'];
    if (colArr is List && colArr.isNotEmpty) {
      colors = colArr.whereType<List>().take(3).map((c) {
        final r = c.isNotEmpty ? (_asInt(c[0]) ?? 0) : 0;
        final g = c.length > 1 ? (_asInt(c[1]) ?? 0) : 0;
        final b = c.length > 2 ? (_asInt(c[2]) ?? 0) : 0;
        return Color.fromARGB(
          255,
          r.clamp(0, 255),
          g.clamp(0, 255),
          b.clamp(0, 255),
        );
      }).toList();
    } else {
      colors = current.colorSequence.isNotEmpty
          ? current.colorSequence
          : const [Colors.white];
    }

    applyPreviewSync(
      colors: colors,
      effectId: effectId,
      effectName: labelHint,
      speed: speed,
      intensity: intensity,
      brightness: brightness,
    );

    if (labelHint != null) {
      // Fix 3 / Bug A: compose effect + color when the caller's hint
      // matches a vanilla catalog effect name. Custom labels ("Royals
      // Game Day"), unknown effects, and color-ignoring effects
      // (rainbow, palette) pass through unchanged. See composeEffectLabel
      // for the full heuristic.
      final composedLabel = composeEffectLabel(
        labelHint: labelHint,
        effectId: effectId,
        colors: colors
            .map((c) => [c.red, c.green, c.blue, 0])
            .toList(growable: false),
      );
      ref
          .read(activePresetLabelProvider.notifier)
          .setLabelWithFingerprint(composedLabel ?? labelHint, state);
    }

    return true;
  }

  /// Class-1 multi-channel chokepoint. The SINGLE apply path every
  /// aesthetic-command site that builds a RAW broadcast payload routes
  /// through (Current Colors, Lumina AI, Audio, Geofence, Voice, library
  /// Scenes). Mirrors the reference fix in
  /// [applySavedDesign](apply_saved_design.dart:50-63) and
  /// [game_day_apply.dart:88].
  ///
  /// Guarantees, in order:
  ///   1. **U1 gate** — reads [effectiveChannelIdsProvider] (channel selector
  ///      ∩ participation ∩ device buses). Empty → skip-apply, return false.
  ///      Never POST an empty seg array.
  ///   2. **[applyChannelFilter]** (RAW payloads only — see discriminator) —
  ///      rewrites the single template seg into one seg per effective channel
  ///      id, each with explicit `id`/`on:true` and **NO `start`/`stop`**
  ///      (corrected +80 — this comment claimed bounds were emitted, which
  ///      stopped being true at #89 and read as a licence to expect geometry
  ///      on this path; bounds are provisioning's). The result is
  ///      multi-seg-with-ids that survives the [expandForParticipation]
  ///      chokepoint via Rule 4, and is **cache-independent** — it does NOT
  ///      depend on the SharedPreferences participation cache being warm
  ///      (dissolving the Class-3 cold-cache dependency for these paths).
  ///   3. **[applyPayloadWithLabel]** — the device write + preview/label
  ///      fan-out (`labelHint` semantics unchanged: non-null = persistent
  ///      Now Playing label; null = transient / caller sets its own label).
  ///
  /// **Double-filter guard (Phase-3).** Only RAW broadcast-intent payloads
  /// (a single template seg with NO explicit `id`) are expanded. An
  /// ALREADY-filtered multi-seg / id-bearing payload (custom scenes, saved
  /// designs, getState snapshots — these reach this method via the Lumina AI
  /// command router's scene path, [lumina_command_router.dart] `_executeScene`)
  /// passes straight through: re-filtering would template off `seg.first` and
  /// flatten per-channel looks to bus-0 (the saved-design trap from the Game
  /// Day fix). This mirrors [expandForParticipation]'s raw-vs-prefiltered
  /// discriminator and keeps the helper idempotent and safe for any caller.
  Future<bool> applyToDevice(
    Map<String, dynamic> payload, {
    required String? labelHint,
  }) async =>
      (await applyToDeviceResult(payload, labelHint: labelHint)).ok;

  /// [applyToDevice], returning WHY when nothing was applied.
  ///
  /// Differs from the bool form in nothing but the return value: same gate,
  /// same filter, same write, same preview and label fan-out. A closed gate
  /// comes back as [WriteResult.blocked] carrying `applyBlockedReason`'s
  /// sentence; a write the controller did not take comes back as a failure.
  ///
  /// Neither form puts anything on the shared failure state by itself —
  /// automated callers (geofence, schedule, Game Day) come through here too,
  /// and a snackbar for a command the customer did not just issue would be
  /// its own confusion. A caller acting on a TAP wraps this in [runAndReport].
  Future<WriteResult> applyToDeviceResult(
    Map<String, dynamic> payload, {
    required String? labelHint,
  }) async {
    // Waits only when a channel source is still being read (first seconds
    // after launch; first command away from home). Returns at once otherwise.
    final channels = await resolveEffectiveChannelIds(ref.read);
    if (_disposed) return const WriteResult.failed(WriteFailureKind.error);
    if (channels.isEmpty) {
      debugPrint('applyToDevice: skip (U1 gate — no effective channels)');
      return _blockedResult();
    }

    // Discriminator: expand only a single template seg with no explicit id.
    final seg = payload['seg'];
    final isRawBroadcast = seg is List &&
        seg.length == 1 &&
        seg.first is Map &&
        !(seg.first as Map).containsKey('id');

    final outgoing = isRawBroadcast
        ? applyChannelFilter(
            payload, channels, ref.read(applyFilterChannelsProvider))
        : payload;
    if (ref.read(wledRepositoryProvider) == null) return _blockedResult();
    final ok = await applyPayloadWithLabel(outgoing, labelHint: labelHint);
    return ok ? const WriteResult.success() : _failedWrite(null);
  }

  /// The apply for a Lumina AI reply (#163): ONE look for the house, sent as
  /// one fully stated segment to EVERY participating channel.
  ///
  /// Whatever shape the builder or the cloud model produced for a single
  /// look — a segment pinned to `id: 0`, a bare segment object, one id-less
  /// segment — it reaches every channel of the census that takes part in
  /// shows, the same set a design apply targets. The Home channel bar's
  /// selection does not narrow it: nothing in the chat shows that selection,
  /// and the reply names the channels the look went to.
  ///
  /// Display metadata never rides to the controller. A payload that is not a
  /// single look — a power or brightness change (no `seg`), or a scene that
  /// states each channel itself — goes through [applyToDeviceResult] as
  /// before.
  ///
  /// A success carries the channel ids it stated in [WriteResult.channels]
  /// and, as its message, the line that names them ("All 3 channels").
  Future<WriteResult> applyLuminaDesign(Map<String, dynamic> payload) async {
    final device = luminaDevicePayload(payload);
    final template = luminaSingleLookTemplate(device);
    if (template == null) {
      return applyToDeviceResult(device, labelHint: null);
    }

    // Waits only while a channel source is still being read.
    await resolveEffectiveChannelIds(ref.read);
    if (_disposed) return const WriteResult.failed(WriteFailureKind.error);

    var targets = ref.read(applyChannelCensusProvider).ids.toSet();
    final participating = ref.read(participatingChannelIdsProvider);
    if (participating != null) {
      targets = targets.intersection(participating.toSet());
    }
    final ids = targets.toList()..sort();
    if (ids.isEmpty) {
      debugPrint('applyLuminaDesign: skip (no participating channels)');
      return _blockedResult();
    }
    if (ref.read(wledRepositoryProvider) == null) return _blockedResult();

    final outgoing = luminaPayloadForChannels(device, template, ids);
    final ok = await applyPayloadWithLabel(outgoing, labelHint: null);
    if (!ok) return _failedWrite(null);

    final known = ref.read(deviceChannelsProvider);
    final census = [
      for (final id in ref.read(applyChannelCensusProvider).ids)
        known.where((c) => c.id == id).firstOrNull ??
            DeviceChannel(
                id: id, name: 'Channel ${id + 1}', start: 0, stop: 0, gpioPin: 0),
    ];
    return WriteResult.success(
      channels: ids,
      message: luminaChannelsLabel(ids, census),
    );
  }

  // ── Write-and-report ────────────────────────────────────────────────────

  /// Awaits [write], puts a failure on the shared failure state the dashboard
  /// already renders ([wledCommandFailureProvider]), and returns the result so
  /// the caller's snackbar can branch on it.
  ///
  /// THE ONE SHAPE for "do the thing, then tell the customer what happened":
  ///
  /// ```dart
  /// final result = await ref.read(wledStateProvider.notifier).runAndReport(
  ///   service.saveSomething(),
  ///   onSuccess: 'Saved',
  ///   onFailure: "Couldn't save — try again",
  /// );
  /// if (result.ok) showSuccess(result.message!);
  /// // On failure there is nothing more to show: it is already on screen.
  /// ```
  ///
  ///  * Success → the result, carrying [onSuccess] as its message.
  ///  * Failure → the message is the result's OWN reason when it has one (a
  ///    closed gate, a refused device), else [onFailure]. It is shown once,
  ///    through the shared state, and the returned result has `reported` set
  ///    so the caller does not show it a second time.
  ///  * A write that throws is a failure, not an unhandled error.
  ///
  /// Takes a `Future<WriteResult>`; a `Future<bool>` write adapts with
  /// `.then(WriteResult.fromBool)`.
  Future<WriteResult> runAndReport(
    Future<WriteResult> write, {
    String? onSuccess,
    required String onFailure,
  }) async {
    WriteResult result;
    try {
      result = await write;
    } catch (e) {
      debugPrint('runAndReport: write threw — $e');
      result = WriteResult.failed(WriteFailureKind.error, error: e);
    }
    if (result.ok) {
      return onSuccess == null ? result : result.copyWith(message: onSuccess);
    }
    return _reportFailure(result.copyWith(message: result.message ?? onFailure));
  }

  /// Puts [result]'s message on the shared failure state, once.
  WriteResult _reportFailure(WriteResult result) {
    if (result.ok || result.reported) return result;
    final message = result.message ?? _kUnreachableMessage;
    if (!_disposed) {
      ref.read(wledCommandFailureProvider.notifier).state =
          WledCommandFailure(message);
    }
    return result.copyWith(message: message, reported: true);
  }

  /// A write that was attempted and did not land. [refusal] is the identity
  /// guard's sentence when the failure was a refusal, else null.
  WriteResult _failedWrite(String? refusal) => refusal == null
      ? WriteResult.failed(
          WriteFailureKind.unreachable,
          message: _unreachableMessage(),
        )
      : WriteResult.failed(WriteFailureKind.refused, message: refusal);

  /// The "did not land" sentence. Away from home with a paired bridge that
  /// has gone quiet, name the bridge; otherwise the generic wording. Bridge
  /// freshness chooses WORDS here and nowhere else — it never decides whether
  /// the relay is used (`lib/services/bridge_pairing.dart`).
  String _unreachableMessage() {
    if (_disposed) return _kUnreachableMessage;
    try {
      if (!ref.read(isRemoteModeProvider)) return _kUnreachableMessage;
      return relayUnreachableMessage(
        bridge: ref.read(pairedBridgeInfoProvider),
        fallback: _kUnreachableMessage,
      );
    } catch (_) {
      return _kUnreachableMessage;
    }
  }

  /// Nothing was sent. Carries the shared "why not".
  WriteResult _blockedResult() => WriteResult.blocked(
      applyBlockedReason(ref.read) ?? kApplyBlockedFallback);

  static const String _kUnreachableMessage =
      "Couldn't reach your lights — check your connection";

  /// Test-only knob: rewind the poll-suppression timestamp so the next
  /// poll behaves as if the [_kLocalApplyPollSuppressWindow] has expired.
  /// Lets tests verify post-window behavior without sleeping 2 real seconds.
  @visibleForTesting
  void debugSetLastLocalApplyAtForTest(DateTime? at) {
    _lastLocalApplyAt = at;
  }

  /// Clears custom Lumina pattern metadata (e.g., when user manually adjusts pattern).
  /// The next poll will restore device-reported values.
  void clearLuminaPatternMetadata() {
    state = state.copyWith(
      colorNames: [],
      clearCustomEffectName: true,
    );
    debugPrint('🗑️ Cleared Lumina pattern metadata');
  }

  Future<WriteResult> _postUpdate({
    bool? on,
    int? brightness,
    int? speed,
    Color? color,
    int? white,
    bool? forceRgbwZeroWhite,
    bool isManualChange = false,
    String? transientType,
    // Build 133: a complete `/json/state` body that names its own segments
    // (the every-channel master ON). Sent as-is through applyJson, skipping
    // the channel targeting below: power is not a show, so the channel
    // selector does not narrow it. Never set together with [transientType].
    Map<String, dynamic>? statePayload,
  }) async {
    assert(statePayload == null || transientType == null);
    // Every write may change which channels are lit; the next poll re-reads
    // them (build 133, see [_trustedChannelPower]).
    _forgetChannelPower();

    // Per-transient-type latest-wins coalescing.
    //
    // When a same-type write is already in flight, replace the pending
    // slot and return. The in-flight write's `finally` block drains the
    // slot via a recursive call, so the LATEST value always lands —
    // earlier intermediate values are dropped on the floor. Discrete
    // commands (power, pattern apply) pass `transientType: null` and
    // bypass this gate so every tap executes.
    if (transientType != null && _transientInFlight.contains(transientType)) {
      _transientPending[transientType] = _PendingPost(
        on: on,
        brightness: brightness,
        speed: speed,
        color: color,
        white: white,
        forceRgbwZeroWhite: forceRgbwZeroWhite,
        isManualChange: isManualChange,
      );
      // Not a failure: the in-flight write replays this value when it lands.
      return const WriteResult.success();
    }

    // If DDP streaming is active, avoid HTTP state updates to prevent conflicts.
    final ddpStreaming = ref.read(ddpStreamingProvider);
    if (ddpStreaming) {
      debugPrint('Skipping HTTP update because DDP streaming is active');
      return const WriteResult.blocked(
          "Your lights are showing a live stream right now, so this change "
          "wasn't sent.");
    }
    final service = ref.read(wledRepositoryProvider);
    if (service == null) {
      // Surface the reason so the UI can react (red dot + message).
      final connStatus = ref.read(wledConnectivityStatusProvider).maybeWhen(
        data: (s) => s,
        orElse: () => null,
      );
      if (connStatus == ConnectivityStatus.remote) {
        debugPrint('❌ Command blocked: on remote network but remote access '
            'not configured or userId/controllerId unavailable');
      } else if (connStatus == null) {
        debugPrint('⏳ Command blocked: connectivity check still in progress');
      } else {
        debugPrint('❌ Command blocked: no repository (offline or no device selected)');
      }
      // Mark disconnected so the UI shows the red dot immediately
      // rather than waiting for a poll timeout.
      if (state.connected) {
        state = state.copyWith(connected: false);
      }
      return _blockedResult();
    }

    // Record manual override for schedule enforcement
    if (isManualChange) {
      try {
        ref.read(scheduleEnforcementServiceProvider).recordManualOverride();
      } catch (e) {
        // Ignore errors if enforcement service not available
        debugPrint('Could not record manual override: $e');
      }

      // Auto-pause Neighborhood Sync — user's local action always takes priority.
      // This runs fire-and-forget so it never delays the user's command.
      SyncWarningDialog.autoPauseIfInSync(ref);
    }

    _posting = true;
    if (transientType != null) {
      _transientInFlight.add(transientType);
    }
    bool ok = false;
    var result = const WriteResult.success();
    try {
      // Check if a channel filter is active (user selected specific channels).
      var effectiveChannels = ref.read(effectiveChannelIdsProvider);

      // Only segment-level props need per-channel targeting. Power/brightness
      // are device-global (top-level write), so they must NOT pay the
      // cold-resolve latency below — a power tap stays instant on a cold/
      // offline device.
      final needsChannels = speed != null || color != null || white != null;

      if (effectiveChannels.isEmpty && needsChannels) {
        // Cold start: device channels derive from the hardware config, which
        // may still be loading (FutureProvider unresolved in the first seconds
        // after launch / device select). Resolve it once — bounded so a slider
        // drag never blocks on a slow/offline config fetch — then re-read.
        // Without this a colour/speed change in that window falls to a bus-0
        // single-seg setState on a multi-bus install (Ellie, Blue Line).
        try {
          await ref
              .read(deviceHardwareConfigProvider.future)
              .timeout(const Duration(seconds: 3), onTimeout: () => null);
          effectiveChannels = ref.read(effectiveChannelIdsProvider);
        } catch (_) {
          // Genuine no-config / fetch error — fall through to setState below.
        }
      }

      if (statePayload != null) {
        // Build 133: the body already names every segment it means.
        ok = await service.applyJson(statePayload);
      } else if (effectiveChannels.isEmpty) {
        // Still no channel map: device has no resolvable buses. setState sends
        // a top-level GLOBAL write for power/brightness (correct on any
        // device); colour/speed fall to seg 0 — the only segment addressable
        // without a channel map.
        ok = await service.setState(
          on: on,
          brightness: brightness,
          speed: speed,
          color: color,
          white: white,
          forceRgbwZeroWhite: forceRgbwZeroWhite,
        );
      } else {
        // Target ALL effective channels (all segments, or filtered subset).
        final Map<String, dynamic> payload = {};
        // Device-level properties always apply globally.
        if (on != null) payload['on'] = on;
        if (brightness != null) payload['bri'] = brightness.clamp(0, 255);

        // Segment-specific properties go to each effective channel.
        final Map<String, dynamic> segTemplate = {};
        if (speed != null) segTemplate['sx'] = speed.clamp(0, 255);
        if (color != null || white != null) {
          final rgbw = rgbToRgbw(
            color?.red ?? 0,
            color?.green ?? 0,
            color?.blue ?? 0,
            explicitWhite: white,
            forceZeroWhite: forceRgbwZeroWhite == true,
          );
          segTemplate['col'] = [rgbw];
        }

        if (segTemplate.isNotEmpty) {
          final deviceCh = ref.read(deviceChannelsProvider);
          payload['seg'] = effectiveChannels.map((id) {
            // 'on': true per seg — a colour/speed tweak must relight a
            // targeted channel that is currently off (the channel-2-dark
            // class; mirrors applyChannelFilter). Scoped to the channels
            // being targeted; non-targeted channels are omitted, not touched.
            final s = <String, dynamic>{'id': id, ...segTemplate, 'on': true};
            for (final ch in deviceCh) {
              if (ch.id == id) {
                s['start'] = ch.start;
                s['stop'] = ch.stop;
                break;
              }
            }
            return s;
          }).toList();
        }

        ok = await service.applyJson(payload);
      }

      // #94 — take the refusal FIRST, before the connectivity bookkeeping. An
      // identity refusal is not a connectivity failure: marking the controller
      // disconnected here would start a reconnect poll for a device that is
      // answering perfectly well, and then tell the user to check a working
      // network. Same pattern as `_postUpdate`.
      final refusal = ok ? null : takeIdentityRefusalMessage();
      if (!ok && refusal == null && state.connected) {
        state = state.copyWith(connected: false);
        _scheduleNextPoll();
      }
      if (!ok) {
        // Surface failure so the dashboard can show a non-blocking snackbar.
        // Optimistic state updates above are preserved — this only notifies.
        result = _reportFailure(_failedWrite(refusal));
      }
      // Wait before allowing poller to read back state.
      // In remote mode the bridge processes commands sequentially, so give it
      // extra time to finish before we queue another getState poll.
      final isRemote = ref.read(isRemoteModeProvider);
      await Future.delayed(Duration(milliseconds: isRemote ? 3000 : 150));
    } finally {
      _posting = false;
      if (transientType != null) {
        _transientInFlight.remove(transientType);
        // Drain the latest-wins slot: any same-type writes that arrived
        // during this in-flight period collapsed to one pending args set.
        // Replay them now so the most recent value lands on the device.
        // Runs in the finally so it executes even if the network write
        // threw — a transient gate must never deadlock.
        final pending = _transientPending.remove(transientType);
        if (pending != null) {
          unawaited(_postUpdate(
            on: pending.on,
            brightness: pending.brightness,
            speed: pending.speed,
            color: pending.color,
            white: pending.white,
            forceRgbwZeroWhite: pending.forceRgbwZeroWhite,
            isManualChange: pending.isManualChange,
            transientType: transientType,
          ));
        }
      }
    }

    // Trigger an immediate single poll so the UI reflects device-confirmed
    // state without waiting for the next 1.5s periodic tick.
    if (ok) {
      unawaited(_pollOnce());
    }
    return result;
  }

}

final wledStateProvider = NotifierProvider<WledNotifier, WledStateModel>(WledNotifier.new);

/// Whether the WLED state has been fetched live from the controller at least
/// once since launch or the most recent app resume. Reset to false on resume
/// so the dashboard can show a "Last Known State" indicator until fresh data
/// arrives.
final wledStateFreshProvider = StateProvider<bool>((ref) => false);

/// #165 — per-channel power (`seg[].id` → `seg[].on`) as the last trusted
/// poll read it, for the Home hero to draw a switched-off channel dark.
/// Segment id = channel index, the convention the channel power chips use.
///
/// DISPLAY ONLY. No send path may read it (a source guard enforces this);
/// power decisions use [WledNotifier]'s own snapshot, which every write
/// forgets. This one is not cleared by writes: it holds the last trusted
/// read until the next one, so a brightness drag cannot flash an off channel
/// lit, and a change the app just sent shows once a poll confirms it. A poll
/// a write may have raced can only light a channel it holds dark, never
/// darken one (`_liftPolledChannelPower`).
///
/// Null = unknown, and the hero draws every channel as it always has: before
/// the first poll, while the master is off, after a read with an unreadable
/// segment, and after a change of controller ([polledChannelPowerEndpoint]).
final polledChannelPowerProvider =
    StateProvider<Map<int, bool>?>((ref) => null);

/// #165 — which controller a repository reaches, for resetting
/// [polledChannelPowerProvider]. A fresh instance for the same endpoint
/// (connectivity or profile churn, #112) is the same controller; any other
/// repository (demo, test fakes) compares by instance, and null is null.
@visibleForTesting
Object? polledChannelPowerEndpoint(WledRepository? repo) {
  if (repo is WledService) return 'lan:${repo.baseUrl}';
  if (repo is CloudRelayRepository) {
    return 'relay:${repo.controllerId}:${repo.controllerIp}';
  }
  return repo;
}

/// Surfaces the most recent failed WLED command so the dashboard can show
/// a non-blocking snackbar. Each set carries a timestamp so consecutive
/// failures with identical messages still notify (StateProvider deduplicates
/// on equality, and the timestamp is part of equality).
class WledCommandFailure {
  final String message;
  final DateTime at;
  WledCommandFailure(this.message) : at = DateTime.now();
}

final wledCommandFailureProvider =
    StateProvider<WledCommandFailure?>((ref) => null);
