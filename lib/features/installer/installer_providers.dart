import 'dart:async';
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nexgen_command/features/site/connection_method.dart';
import 'package:nexgen_command/features/site/controllers_providers.dart';
import 'package:nexgen_command/features/site/controller_selection.dart';
import 'package:nexgen_command/features/site/site_models.dart';
import 'package:nexgen_command/features/installer/installer_preference_draft.dart';
import 'package:nexgen_command/features/installer/map_roofline/roofline_capture_state.dart';
import 'package:nexgen_command/models/commercial/brand_library_entry.dart';

/// Session timeout duration (30 minutes of inactivity)
const Duration kInstallerSessionTimeout = Duration(minutes: 30);

/// Warning threshold before session timeout (5 minutes)
const Duration kSessionWarningThreshold = Duration(minutes: 5);

/// Model representing a registered dealer
class DealerInfo {
  final String dealerCode; // 2-digit code (00-99)
  final String name;
  final String companyName;
  final String email;
  final String phone;
  final bool isActive;
  final DateTime? registeredAt;

  const DealerInfo({
    required this.dealerCode,
    required this.name,
    required this.companyName,
    this.email = '',
    this.phone = '',
    this.isActive = true,
    this.registeredAt,
  });

  Map<String, dynamic> toMap() => {
    'dealerCode': dealerCode,
    'name': name,
    'companyName': companyName,
    'email': email,
    'phone': phone,
    'isActive': isActive,
    'registeredAt': registeredAt != null ? Timestamp.fromDate(registeredAt!) : FieldValue.serverTimestamp(),
  };

  factory DealerInfo.fromMap(Map<String, dynamic> map) => DealerInfo(
    dealerCode: map['dealerCode'] as String? ?? '',
    name: map['name'] as String? ?? '',
    companyName: map['companyName'] as String? ?? '',
    email: map['email'] as String? ?? '',
    phone: map['phone'] as String? ?? '',
    isActive: map['isActive'] as bool? ?? true,
    registeredAt: (map['registeredAt'] as Timestamp?)?.toDate(),
  );
}

/// The staff role an installer doc grants when its PIN is matched.
///
/// Mirrors `StaffRole` in functions/src/staffAuth.ts:148 — the wire values
/// MUST stay identical, because mintStaffToken compares this field against
/// `roleForMode(mode)` with a strict `!==` (staffAuth.ts:356-357).
///
/// `owner` is deliberately absent: it is mintable only from the master
/// corporate PIN (staffAuth.ts:212), never from an installers doc.
enum InstallerRole {
  /// Sales-mode session. mintStaffToken mode 'sales' → role 'salesperson'.
  salesperson,

  /// Install-mode session. mode 'installer' → role 'installer'.
  installer,

  /// Dealer-admin session. mode 'admin' → role 'admin'.
  admin,
}

extension InstallerRoleWire on InstallerRole {
  /// The exact string persisted to `/installers/{id}.role` and compared by
  /// staffAuth.ts:357. Do not localize or prettify.
  String get wire => name;
}

/// Model representing a registered installer under a dealer
class InstallerInfo {
  final String installerCode; // 2-digit code (00-99)
  final String dealerCode; // Parent dealer's 2-digit code
  final String fullPin; // Combined 4-digit PIN (dealerCode + installerCode)
  final String name;
  final String email;
  final String phone;
  final bool isActive;
  final DateTime? registeredAt;
  final int totalInstallations;

  /// The staff role this installer authenticates as.
  ///
  /// ## Why this field exists (C4)
  ///
  /// `toMap()` did not emit `role`, but mintStaffToken REQUIRES it:
  ///
  /// ```ts
  /// const docRole = data.role as string | undefined;
  /// if (docRole !== roleForMode(mode)) return null;   // staffAuth.ts:356-357
  /// ```
  ///
  /// A missing `role` is a mismatch, so every installer the admin UI could
  /// create was permanently unable to authenticate — the dealer could add
  /// staff who could never sign in. The function's own comment
  /// (staffAuth.ts:352-355) predicted this and asked for the writer to be
  /// updated; that never happened, which is why the only working staff auth
  /// today is the four master PINs (all hardwired to
  /// MASTER_DEALER_CODE '55').
  ///
  /// Defaults to [InstallerRole.installer] — the overwhelmingly common case
  /// and the least-privileged of the three.
  final InstallerRole role;

  const InstallerInfo({
    required this.installerCode,
    required this.dealerCode,
    required this.name,
    this.email = '',
    this.phone = '',
    this.isActive = true,
    this.registeredAt,
    this.totalInstallations = 0,
    this.role = InstallerRole.installer,
  }) : fullPin = '$dealerCode$installerCode';

  InstallerInfo.withFullPin({
    required this.installerCode,
    required this.dealerCode,
    required this.fullPin,
    required this.name,
    this.email = '',
    this.phone = '',
    this.isActive = true,
    this.registeredAt,
    this.totalInstallations = 0,
    this.role = InstallerRole.installer,
  });

  Map<String, dynamic> toMap() => {
    'installerCode': installerCode,
    'dealerCode': dealerCode,
    'fullPin': fullPin,
    'name': name,
    'email': email,
    'phone': phone,
    'isActive': isActive,
    'registeredAt': registeredAt != null ? Timestamp.fromDate(registeredAt!) : FieldValue.serverTimestamp(),
    'totalInstallations': totalInstallations,
    // C4: REQUIRED by staffAuth.ts:357 — without it the doc can never
    // authenticate. Wire value must match StaffRole (staffAuth.ts:148).
    'role': role.wire,
  };

  /// Tolerant read: legacy docs written before C4 carry no `role`, and
  /// hand-seeded docs may carry an unrecognized one. Both fall back to
  /// [InstallerRole.installer] rather than throwing — a staff-management
  /// list must still render a doc that cannot authenticate, so the dealer
  /// can see it and the backfill can find it.
  ///
  /// NOTE: this fallback is display-only. It does NOT make a legacy doc
  /// authenticate — mintStaffToken reads Firestore directly and still sees
  /// a missing `role` (staffAuth.ts:356). Only the backfill fixes that:
  /// scripts/backfill_installer_roles.js.
  static InstallerRole parseRole(Object? raw) {
    if (raw is! String) return InstallerRole.installer;
    for (final r in InstallerRole.values) {
      if (r.wire == raw) return r;
    }
    return InstallerRole.installer;
  }

  factory InstallerInfo.fromMap(Map<String, dynamic> map) {
    final dealerCode = map['dealerCode'] as String? ?? '';
    final installerCode = map['installerCode'] as String? ?? '';
    return InstallerInfo.withFullPin(
      installerCode: installerCode,
      dealerCode: dealerCode,
      fullPin: map['fullPin'] as String? ?? '$dealerCode$installerCode',
      name: map['name'] as String? ?? '',
      email: map['email'] as String? ?? '',
      phone: map['phone'] as String? ?? '',
      isActive: map['isActive'] as bool? ?? true,
      registeredAt: (map['registeredAt'] as Timestamp?)?.toDate(),
      totalInstallations: map['totalInstallations'] as int? ?? 0,
      role: parseRole(map['role']),
    );
  }

  /// True when this doc, as stored, can actually mint a staff token.
  /// Mirrors the `docRole !== roleForMode(mode)` check at staffAuth.ts:357.
  /// Useful for surfacing "this installer cannot sign in" in the UI and for
  /// the backfill's dry-run census.
  static bool canAuthenticate(Map<String, dynamic> map) =>
      map['role'] is String &&
      InstallerRole.values.any((r) => r.wire == map['role']);
}

/// Current session info when an installer is authenticated
class InstallerSession {
  final InstallerInfo installer;
  final DealerInfo dealer;
  final DateTime authenticatedAt;

  /// The custom token minted by `mintStaffToken` for this session.
  ///
  /// Cached so the session's staff claims (`role`, `dealerCode`) can be
  /// RESTORED after the install flow creates the customer's Firebase Auth
  /// account. `createUserWithEmailAndPassword` auto-signs-in as the new
  /// customer, destroying the installer's claim-bearing session; the wizard
  /// used to recover by signing in ANONYMOUSLY, so every remaining write ran
  /// with no claims at all. That is the sole reason firestore.rules carried
  /// `|| request.auth != null` on commercial_locations / brand_profile — the
  /// banned outage-class fallback existed to admit an anonymous installer.
  ///
  /// Re-signing with this token restores the claims instead. Custom tokens are
  /// valid for ONE HOUR from mint; past that, restoration fails and the caller
  /// must surface it rather than silently continuing claim-less.
  /// See installer_setup_wizard.dart `_restoreInstallerAuth`.
  final String? staffToken;

  const InstallerSession({
    required this.installer,
    required this.dealer,
    required this.authenticatedAt,
    this.staffToken,
  });

  /// Get a display string for the current session
  String get displayName => '${installer.name} (${dealer.companyName})';

  /// Full 4-digit PIN used for this session
  String get pin => installer.fullPin;
}

/// Provider for the current installer session (null if not authenticated)
final installerSessionProvider = StateProvider<InstallerSession?>((ref) => null);

/// Tracks whether installer mode is currently active
final installerModeActiveProvider = StateNotifierProvider<InstallerModeNotifier, bool>(
  (ref) => InstallerModeNotifier(ref),
);

/// Notifier that manages installer mode state with session timeout
class InstallerModeNotifier extends StateNotifier<bool> {
  final Ref _ref;
  Timer? _sessionTimer;
  Timer? _warningTimer;
  DateTime? _lastActivity;

  // Time since the timers above were last armed. A Stopwatch runs on the
  // same clock the timers do, so the two cannot drift apart the way the
  // phone's wall clock can.
  final Stopwatch _sinceTimersArmed = Stopwatch();

  /// Callback invoked when session is about to expire (5 minutes remaining)
  VoidCallback? onSessionWarning;

  /// Used for the same warning when no screen has set [onSessionWarning].
  ///
  /// Only the setup wizard sets [onSessionWarning]. Everywhere else the
  /// app-wide `InstallerSessionGuard` fills this slot, so an installer is
  /// warned on whatever screen they are on instead of being signed out with
  /// no notice. A separate slot keeps the wizard's own dialog in charge while
  /// the wizard is open.
  VoidCallback? onSessionWarningFallback;

  /// Called after the inactivity timer has signed the installer out. It is
  /// not called for a manual exit, so the listener can explain a logout the
  /// installer did not ask for.
  VoidCallback? onSessionTimedOut;

  InstallerModeNotifier(this._ref) : super(false);

  /// Attempt to enter installer mode with the given 4-digit PIN.
  ///
  /// Validation now runs server-side via the mintStaffToken Cloud
  /// Function (functions/src/staffAuth.ts). The function returns a
  /// Firebase Auth custom token whose claims (`role`, `dealerCode`,
  /// `source`) are honored by firestore.rules `hasStaffClaim(...)`.
  /// The previous in-process master-hash compare and installers/dealers
  /// fallback queries are gone; the synthetic-master and real-installer
  /// session shapes are reconstructed locally from the response.
  Future<bool> enterInstallerMode(String enteredPin) async {
    if (enteredPin.length != 4) {
      debugPrint('InstallerMode: PIN must be 4 digits');
      return false;
    }

    try {
      final callable = FirebaseFunctions.instanceFor(region: 'us-central1')
          .httpsCallable('mintStaffToken');
      final result = await callable.call<Map<String, dynamic>>({
        'pin': enteredPin,
        'mode': 'installer',
      });

      final data = result.data;
      final token = data['token'] as String;
      final dealerCode = data['dealerCode'] as String;
      final displayName = data['displayName'] as String;
      final source = data['source'] as String;

      await FirebaseAuth.instance.signInWithCustomToken(token);

      // Reconstruct an InstallerSession with the same shape the rest of
      // the app already consumes. companyName isn't returned by the
      // callable, so fall back to a stable label per source — keeps the
      // existing displayName getter ("name (companyName)") readable.
      final installer = InstallerInfo.withFullPin(
        installerCode:
            enteredPin.length >= 4 ? enteredPin.substring(2, 4) : '00',
        dealerCode: dealerCode,
        fullPin: enteredPin,
        name: displayName,
      );
      final dealer = DealerInfo(
        dealerCode: dealerCode,
        name: displayName,
        companyName: source == 'master'
            ? 'Nex-Gen LED Systems'
            : 'Dealer $dealerCode',
      );

      _ref.read(installerSessionProvider.notifier).state = InstallerSession(
        installer: installer,
        dealer: dealer,
        authenticatedAt: DateTime.now(),
        // Cached so the wizard can restore these staff claims after customer
        // account creation clobbers the session — see InstallerSession.staffToken.
        staffToken: token,
      );

      state = true;
      _resetSessionTimer();
      debugPrint(
          'InstallerMode: Activated for ${installer.name} (source=$source)');
      return true;
    } on FirebaseFunctionsException catch (e) {
      // permission-denied is the generic "no PIN match" response.
      // Other Functions errors collapse to the same UX (Invalid PIN)
      // but log separately so debug builds can tell them apart.
      if (e.code == 'permission-denied') {
        debugPrint('InstallerMode: PIN rejected by mintStaffToken');
      } else {
        debugPrint('InstallerMode: callable error ${e.code}: ${e.message}');
      }
      return false;
    } catch (e) {
      debugPrint('InstallerMode: unexpected error: $e');
      return false;
    }
  }

  /// Exit installer mode
  void exitInstallerMode() {
    state = false;
    _ref.read(installerSessionProvider.notifier).state = null;
    _cancelSessionTimer();
    debugPrint('InstallerMode: Deactivated');

    // Roll the Firebase Auth session back to anonymous so subsequent
    // staff-pin entries (or other anonymous-only flows) work. We do
    // not attempt to restore a customer's prior session — see commit
    // body for the trade-off.
    () async {
      try {
        await restoreAnonymousAuth();
      } catch (e) {
        debugPrint('InstallerMode: auth restore failed on exit: $e');
      }
    }();
  }

  /// Replaces the staff sign-in with an anonymous one. Its own method so a
  /// test can substitute it: a unit test has no Firebase to sign out of.
  @protected
  Future<void> restoreAnonymousAuth() async {
    await FirebaseAuth.instance.signOut();
    await FirebaseAuth.instance.signInAnonymously();
  }

  /// Record activity to reset the session timer
  void recordActivity() {
    if (state) {
      _lastActivity = DateTime.now();
      _resetSessionTimer();
    }
  }

  void _resetSessionTimer() {
    _cancelSessionTimer();

    // Schedule warning at 25 minutes (5 minutes before timeout)
    _warningTimer = Timer(
      kInstallerSessionTimeout - kSessionWarningThreshold,
      () {
        debugPrint('InstallerMode: Session warning - 5 minutes remaining');
        (onSessionWarning ?? onSessionWarningFallback)?.call();
      },
    );

    // Schedule timeout at 30 minutes
    _sessionTimer = Timer(kInstallerSessionTimeout, () {
      debugPrint('InstallerMode: Session timed out due to inactivity');
      exitInstallerMode();
      onSessionTimedOut?.call();
    });
    _sinceTimersArmed
      ..reset()
      ..start();
    _lastActivity = DateTime.now();
  }

  void _cancelSessionTimer() {
    _warningTimer?.cancel();
    _warningTimer = null;
    _sessionTimer?.cancel();
    _sessionTimer = null;
  }

  /// Extend the session by resetting timers (called from warning dialog)
  void extendSession() {
    debugPrint('InstallerMode: Session extended');
    recordActivity();
  }

  /// Get remaining session time in seconds
  int get remainingSeconds {
    if (_lastActivity == null) return 0;
    final elapsed = DateTime.now().difference(_lastActivity!);
    final remaining = kInstallerSessionTimeout - elapsed;
    return remaining.inSeconds.clamp(0, kInstallerSessionTimeout.inSeconds);
  }

  /// How long until the inactivity timer signs the installer out. Zero when
  /// no session is running.
  ///
  /// The warning reads this for its countdown. The warning timer can run
  /// late: timers do not run while the app is suspended (the installer was in
  /// Wi-Fi settings or a browser), but the sign-out time does not move. So
  /// "five minutes" is only right when the warning ran on time.
  Duration get timeUntilSignOut {
    if (_sessionTimer == null) return Duration.zero;
    final left = kInstallerSessionTimeout - _sinceTimersArmed.elapsed;
    return left.isNegative ? Duration.zero : left;
  }

  @override
  void dispose() {
    _cancelSessionTimer();
    super.dispose();
  }
}

/// Model for customer information collected during installer setup
class CustomerInfo {
  final String name;
  final String email;
  final String phone;
  final String address;
  final String city;
  final String state;
  final String zipCode;
  final String notes;

  /// Latitude resolved from the Google Places selection. Null when the
  /// installer typed the address manually or the place-details fetch failed.
  /// Consumed by [UserModel.latitude] writes and the installations doc.
  final double? latitude;

  /// Longitude resolved from the Google Places selection. Null in the same
  /// fallback cases as [latitude].
  final double? longitude;

  /// Google Places placeId for the selected address. Retained for backfill
  /// and re-fetch flows.
  final String? placeId;

  /// IANA timezone (e.g. "America/Chicago") sampled from the installer's
  /// device at the moment of address selection. Null when
  /// FlutterTimezone.getLocalTimezone() fails.
  final String? ianaTimezone;

  const CustomerInfo({
    this.name = '',
    this.email = '',
    this.phone = '',
    this.address = '',
    this.city = '',
    this.state = '',
    this.zipCode = '',
    this.notes = '',
    this.latitude,
    this.longitude,
    this.placeId,
    this.ianaTimezone,
  });

  CustomerInfo copyWith({
    String? name,
    String? email,
    String? phone,
    String? address,
    String? city,
    String? state,
    String? zipCode,
    String? notes,
    double? latitude,
    double? longitude,
    String? placeId,
    String? ianaTimezone,
  }) {
    return CustomerInfo(
      name: name ?? this.name,
      email: email ?? this.email,
      phone: phone ?? this.phone,
      address: address ?? this.address,
      city: city ?? this.city,
      state: state ?? this.state,
      zipCode: zipCode ?? this.zipCode,
      notes: notes ?? this.notes,
      latitude: latitude ?? this.latitude,
      longitude: longitude ?? this.longitude,
      placeId: placeId ?? this.placeId,
      ianaTimezone: ianaTimezone ?? this.ianaTimezone,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'name': name,
      'email': email,
      'phone': phone,
      'address': address,
      'city': city,
      'state': state,
      'zipCode': zipCode,
      'notes': notes,
      'latitude': latitude,
      'longitude': longitude,
      'placeId': placeId,
      'ianaTimezone': ianaTimezone,
    };
  }

  factory CustomerInfo.fromMap(Map<String, dynamic> map) {
    return CustomerInfo(
      name: map['name'] as String? ?? '',
      email: map['email'] as String? ?? '',
      phone: map['phone'] as String? ?? '',
      address: map['address'] as String? ?? '',
      city: map['city'] as String? ?? '',
      state: map['state'] as String? ?? '',
      zipCode: map['zipCode'] as String? ?? '',
      notes: map['notes'] as String? ?? '',
      latitude: (map['latitude'] as num?)?.toDouble(),
      longitude: (map['longitude'] as num?)?.toDouble(),
      placeId: map['placeId'] as String?,
      ianaTimezone: map['ianaTimezone'] as String?,
    );
  }

  bool get isValid => name.isNotEmpty && email.isNotEmpty;
}

/// Provider for the current installer setup session's customer info
final installerCustomerInfoProvider = StateProvider<CustomerInfo>((ref) => const CustomerInfo());

/// Enum for tracking installer wizard progress.
///
/// `brandSetup` (Part 8) is positioned between `hardwareConfig` and
/// `handoff`. It auto-advances for residential installs (no UI shown)
/// and renders the commercial brand pre-seed flow for commercial
/// installs. Drafts saved before this version with currentStepIndex=4
/// (handoff) will now resolve to brandSetup; the auto-advance logic
/// makes the residential resume harmless.
enum InstallerWizardStep {
  customerInfo,
  controllerSetup,
  connectionMethod,
  zoneConfiguration,
  hardwareConfig,
  // Design Studio Slice 2: pixel-walk roofline mapping. Positioned right after
  // hardwareConfig, where per-channel bus.len counts are authoritative. Always
  // SKIPPABLE ("Map later") — an install is never blocked by mapping. Old
  // drafts with currentStepIndex 5/6 (brandSetup/handoff) now resolve to
  // mapRoofline/brandSetup; harmless because mapRoofline is skippable.
  mapRoofline,
  brandSetup,
  handoff,
}

/// Provider for tracking current wizard step
final installerWizardStepProvider = StateProvider<InstallerWizardStep>(
  (ref) => InstallerWizardStep.customerInfo,
);

/// Provider that returns true if all required installer steps are complete
final installerSetupCompleteProvider = Provider<bool>((ref) {
  final customerInfo = ref.watch(installerCustomerInfoProvider);
  // For now, just check customer info - expand as more steps are added
  return customerInfo.isValid;
});

/// Model for a completed installation record
class InstallationRecord {
  final String id;
  final String customerId; // User ID of the customer account created
  final CustomerInfo customerInfo;
  final String dealerCode;
  final String installerCode;
  final String installerName;
  final String dealerCompanyName;
  final DateTime installedAt;
  final List<String> controllerIds;
  final Map<String, dynamic>? systemConfig;
  final String? notes;

  const InstallationRecord({
    required this.id,
    required this.customerId,
    required this.customerInfo,
    required this.dealerCode,
    required this.installerCode,
    required this.installerName,
    required this.dealerCompanyName,
    required this.installedAt,
    this.controllerIds = const [],
    this.systemConfig,
    this.notes,
  });

  Map<String, dynamic> toMap() => {
    'id': id,
    'customerId': customerId,
    'customerInfo': customerInfo.toMap(),
    'dealerCode': dealerCode,
    'installerCode': installerCode,
    'installerName': installerName,
    'dealerCompanyName': dealerCompanyName,
    'installedAt': Timestamp.fromDate(installedAt),
    'controllerIds': controllerIds,
    'systemConfig': systemConfig,
    'notes': notes,
  };

  factory InstallationRecord.fromMap(Map<String, dynamic> map) => InstallationRecord(
    id: map['id'] as String? ?? '',
    customerId: map['customerId'] as String? ?? '',
    customerInfo: CustomerInfo.fromMap(map['customerInfo'] as Map<String, dynamic>? ?? {}),
    dealerCode: map['dealerCode'] as String? ?? '',
    installerCode: map['installerCode'] as String? ?? '',
    installerName: map['installerName'] as String? ?? '',
    dealerCompanyName: map['dealerCompanyName'] as String? ?? '',
    installedAt: (map['installedAt'] as Timestamp?)?.toDate() ?? DateTime.now(),
    controllerIds: List<String>.from(map['controllerIds'] as List? ?? []),
    systemConfig: map['systemConfig'] as Map<String, dynamic>?,
    notes: map['notes'] as String?,
  );
}

// ============================================================================
// INSTALLER WIZARD STATE PROVIDERS
// ============================================================================

/// Provider for site mode selection during installation
final installerSiteModeProvider = StateProvider<SiteMode>((ref) => SiteMode.residential);

/// Provider for selected controller IDs during installation setup
final installerSelectedControllersProvider = StateProvider<Set<String>>((ref) => {});

/// Resolves the IP of the controller the WIZARD has selected — the wizard's
/// own state, independent of the dashboard shell.
///
/// P0 (residential path audit 2026-09-23 §4.4): Steps 5 (Hardware Config) and
/// 6 (Map Roofline) gated on `selectedDeviceIpProvider`, which is only ever
/// populated by `autoConnectControllerProvider`, whose sole watcher is
/// `MainScaffold`. The installer wizard runs on the root navigator outside
/// that shell, so both steps reported "No controller selected / connected" and
/// offered nothing but Skip / Map later — the forced skip the owner reported.
///
/// Pure so the selection rule is testable without a container: prefer a
/// selected controller that is known-online, else the first selected one with
/// a non-empty IP. [statusById] is the step's live per-card probe result
/// (`null` = not yet probed, which is NOT treated as offline).
String? resolveInstallerControllerIp(
  Iterable<ControllerInfo> controllers,
  Set<String> selectedIds, {
  Map<String, bool?> statusById = const {},
}) {
  final selected = [
    for (final c in controllers)
      if (selectedIds.contains(c.id) && c.ip.isNotEmpty) c,
  ];
  if (selected.isEmpty) return null;
  for (final c in selected) {
    if (statusById[c.id] == true) return c.ip;
  }
  return selected.first.ip;
}

/// [resolveInstallerControllerIp] over the live controllers stream. Null until
/// the installer has selected a controller that carries an IP.
final installerSelectedControllerIpProvider = Provider<String?>((ref) {
  final controllers = ref.watch(controllersStreamProvider).maybeWhen(
        data: (list) => list,
        orElse: () => const <ControllerInfo>[],
      );
  final selected = ref.watch(installerSelectedControllersProvider);
  return resolveInstallerControllerIp(controllers, selected);
});

/// Provider for linked controller IDs (Residential mode)
final installerLinkedControllersProvider = StateProvider<Set<String>>((ref) => {});

/// Provider for installation photo URL
final installerPhotoUrlProvider = StateProvider<String?>((ref) => null);

/// Per-controller resolved [ConnectionMethod] for the connectionMethod
/// wizard step. Keyed by controller doc id. Empty when the step opens;
/// populated as the installer makes choices or as auto-probe completes.
/// Persisted to Firestore by the screen when the installer continues.
final installerConnectionMethodsProvider =
    StateProvider<Map<String, ConnectionMethod>>((ref) => const {});

/// Controllers the installer explicitly chose to skip on the
/// connectionMethod step (left in dual-homed state). Kept separate from
/// the resolved map so the Continue gate can distinguish "resolved to
/// dual-homed by choice" from "not yet resolved."
final installerConnectionMethodSkippedProvider =
    StateProvider<Set<String>>((ref) => const {});

/// Provider for the installer preference draft collected during handoff
final installerPreferenceDraftProvider = StateProvider<InstallerPreferenceDraft?>((ref) => null);

/// Provider for the brand-library entry the installer selected during the
/// commercial brandSetup wizard step (Part 8). Held in transient state
/// because the customer's UID isn't created until _completeSetup runs —
/// the brand_profile + design-generation writes happen inside
/// _completeSetup right after createUserWithEmailAndPassword resolves
/// the new customer's uid.
///
/// Null when the installer skipped brand setup OR for residential
/// installs (the brandSetup step auto-advances and never sets this).
final installerSelectedBrandLibraryEntryProvider =
    StateProvider<BrandLibraryEntry?>((ref) => null);

/// Notifier for managing zones during Commercial mode setup
class InstallerZonesNotifier extends StateNotifier<List<ZoneModel>> {
  InstallerZonesNotifier() : super([]);

  /// Add a new zone
  void addZone(ZoneModel zone) {
    state = [...state, zone];
  }

  /// Remove a zone by name
  void removeZone(String name) {
    state = state.where((z) => z.name != name).toList();
  }

  /// Update a zone
  void updateZone(String name, ZoneModel updatedZone) {
    state = state.map((z) => z.name == name ? updatedZone : z).toList();
  }

  /// Set primary controller for a zone
  void setPrimary(String zoneName, String ip) {
    state = state.map((z) {
      if (z.name == zoneName) {
        final members = z.members.contains(ip) ? z.members : [...z.members, ip];
        return z.copyWith(primaryIp: ip, members: members);
      }
      return z;
    }).toList();
  }

  /// Add a member to a zone
  void addMember(String zoneName, String ip) {
    state = state.map((z) {
      if (z.name == zoneName && !z.members.contains(ip)) {
        return z.copyWith(members: [...z.members, ip]);
      }
      return z;
    }).toList();
  }

  /// Remove a member from a zone
  void removeMember(String zoneName, String ip) {
    state = state.map((z) {
      if (z.name == zoneName) {
        final members = z.members.where((m) => m != ip).toList();
        final primaryIp = z.primaryIp == ip ? null : z.primaryIp;
        return z.copyWith(members: members, primaryIp: primaryIp);
      }
      return z;
    }).toList();
  }

  /// Toggle DDP sync for a zone
  void setDdpEnabled(String zoneName, bool enabled) {
    state = state.map((z) {
      if (z.name == zoneName) {
        return z.copyWith(ddpSyncEnabled: enabled);
      }
      return z;
    }).toList();
  }

  /// Replace all zones (for loading from draft)
  void setAll(List<ZoneModel> zones) {
    state = zones;
  }

  /// Clear all zones
  void clear() {
    state = [];
  }
}

/// Provider for zones during Commercial mode installation
final installerZonesProvider = StateNotifierProvider<InstallerZonesNotifier, List<ZoneModel>>(
  (ref) => InstallerZonesNotifier(),
);

// ============================================================================
// INSTALLER DRAFT MODEL (for saving/resuming wizard progress)
// ============================================================================

/// Model representing a saved installer wizard draft
class InstallerDraft {
  final String? sessionPin;
  final int currentStepIndex;
  final CustomerInfo customerInfo;
  final Set<String> selectedControllerIds;
  final Set<String> linkedControllerIds;
  final List<ZoneModel> zones;
  final SiteMode siteMode;
  final String? photoUrl;
  final DateTime savedAt;

  const InstallerDraft({
    this.sessionPin,
    required this.currentStepIndex,
    required this.customerInfo,
    required this.selectedControllerIds,
    required this.linkedControllerIds,
    required this.zones,
    required this.siteMode,
    this.photoUrl,
    required this.savedAt,
  });

  Map<String, dynamic> toJson() => {
        'sessionPin': sessionPin,
        'currentStepIndex': currentStepIndex,
        'customerInfo': customerInfo.toMap(),
        'selectedControllerIds': selectedControllerIds.toList(),
        'linkedControllerIds': linkedControllerIds.toList(),
        'zones': zones.map(_zoneToJson).toList(),
        'siteMode': siteMode.name,
        'photoUrl': photoUrl,
        'savedAt': savedAt.toIso8601String(),
      };

  factory InstallerDraft.fromJson(Map<String, dynamic> json) {
    return InstallerDraft(
      sessionPin: json['sessionPin'] as String?,
      currentStepIndex: json['currentStepIndex'] as int? ?? 0,
      customerInfo: CustomerInfo.fromMap(
        json['customerInfo'] as Map<String, dynamic>? ?? {},
      ),
      selectedControllerIds: Set<String>.from(
        json['selectedControllerIds'] as List? ?? [],
      ),
      linkedControllerIds: Set<String>.from(
        json['linkedControllerIds'] as List? ?? [],
      ),
      zones: (json['zones'] as List? ?? [])
          .map((z) => _zoneFromJson(z as Map<String, dynamic>))
          .toList(),
      siteMode: SiteMode.values.firstWhere(
        (e) => e.name == json['siteMode'],
        orElse: () => SiteMode.residential,
      ),
      photoUrl: json['photoUrl'] as String?,
      savedAt: json['savedAt'] != null
          ? DateTime.parse(json['savedAt'] as String)
          : DateTime.now(),
    );
  }

  String toJsonString() => jsonEncode(toJson());

  factory InstallerDraft.fromJsonString(String jsonString) {
    return InstallerDraft.fromJson(jsonDecode(jsonString) as Map<String, dynamic>);
  }

  /// Helper: Customer name for display in resume dialog
  String get customerName => customerInfo.name.isNotEmpty ? customerInfo.name : 'Unknown Customer';
}

/// Helper to serialize ZoneModel to JSON
Map<String, dynamic> _zoneToJson(ZoneModel zone) => {
      'name': zone.name,
      'primaryIp': zone.primaryIp,
      'members': zone.members,
      'ddpSyncEnabled': zone.ddpSyncEnabled,
      'ddpPort': zone.ddpPort,
    };

/// Helper to deserialize ZoneModel from JSON
ZoneModel _zoneFromJson(Map<String, dynamic> json) => ZoneModel(
      name: json['name'] as String? ?? '',
      primaryIp: json['primaryIp'] as String?,
      members: List<String>.from(json['members'] as List? ?? []),
      ddpSyncEnabled: json['ddpSyncEnabled'] as bool? ?? false,
      ddpPort: json['ddpPort'] as int? ?? 4048,
    );

/// Reset all installer wizard state providers
void resetInstallerWizardState(WidgetRef ref) {
  ref.read(installerWizardStepProvider.notifier).state = InstallerWizardStep.customerInfo;
  ref.read(installerCustomerInfoProvider.notifier).state = const CustomerInfo();
  ref.read(installerSiteModeProvider.notifier).state = SiteMode.residential;
  ref.read(installerSelectedControllersProvider.notifier).state = {};
  ref.read(installerLinkedControllersProvider.notifier).state = {};
  ref.read(installerZonesProvider.notifier).clear();
  ref.read(installerPhotoUrlProvider.notifier).state = null;
  ref.read(installerSelectedBrandLibraryEntryProvider.notifier).state = null;
  ref.read(installerConnectionMethodsProvider.notifier).state = const {};
  ref.read(installerConnectionMethodSkippedProvider.notifier).state =
      const {};
  ref.read(rooflineCaptureProvider.notifier).reset();
  // The wizard sets selectedDeviceIpProvider itself (see
  // [installerSelectedControllerIpProvider]); clear it with the rest of the
  // wizard state so a staff-session selection cannot leak into the next
  // install or into the customer's dashboard.
  ref.read(controllerSelectionProvider.notifier).clear();
}
