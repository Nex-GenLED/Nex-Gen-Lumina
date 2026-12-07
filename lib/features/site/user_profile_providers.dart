import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nexgen_command/app_providers.dart';
import 'package:nexgen_command/features/site/site_models.dart';
import 'package:nexgen_command/features/site/site_providers.dart';
import 'package:nexgen_command/models/installation_model.dart';
import 'package:nexgen_command/features/schedule/data/schedule_repository.dart';
import 'package:nexgen_command/models/user_model.dart';
import 'package:nexgen_command/services/user_service.dart';
import 'package:nexgen_command/shared/house_controllers.dart';

/// Exposes UserService via Riverpod.
///
/// The schedule backend is injected from [scheduleRepositoryProvider], which
/// selects legacy-array vs. subcollection storage from the
/// schedules_subcollection feature flag (default false → legacy → unchanged).
final userServiceProvider = Provider<UserService>((ref) {
  return UserService(
    scheduleRepository: ref.watch(scheduleRepositoryProvider),
  );
});

/// Streams the current user's profile document from Firestore.
/// Returns null if not signed in or if document doesn't exist yet.
final currentUserProfileProvider = StreamProvider<UserModel?>((ref) {
  final user = ref.watch(authStateProvider).maybeWhen(data: (u) => u, orElse: () => null);
  if (user == null) return const Stream.empty();
  final svc = ref.watch(userServiceProvider);
  // Hand the Auth identity down so an unparseable/stub document is repaired
  // with the customer's real email and name rather than placeholders
  // (UserService.repairProfileSkeleton).
  return svc.streamUser(
    user.uid,
    authEmail: user.email,
    authDisplayName: user.displayName,
  );
});

/// Loads the Installation document for the current user (if any) and
/// initialises [linkedControllersProvider] and [siteModeProvider] from its
/// `systemConfig`. This runs once per auth session and is a no-op when the
/// user has no `installationId`.
final installationConfigLoaderProvider = FutureProvider<void>((ref) async {
  final profile = ref.watch(currentUserProfileProvider).maybeWhen(
    data: (u) => u,
    orElse: () => null,
  );
  final installationId = profile?.installationId;
  if (installationId == null || installationId.isEmpty) return;

  // The account this profile was streamed for: the same read
  // [currentUserProfileProvider] opens its stream with. The house facts below
  // are keyed on it, not on the `id` field stored inside the profile document.
  final accountUid = ref
      .watch(authStateProvider)
      .maybeWhen(data: (u) => u?.uid, orElse: () => null);

  try {
    final doc = await FirebaseFirestore.instance
        .collection('installations')
        .doc(installationId)
        .get();

    if (!doc.exists) return;

    final installation = Installation.fromFirestore(doc);

    // Restore site mode
    ref.read(siteModeProvider.notifier).state = installation.siteMode;

    // Restore linked controllers (Residential mode)
    final config = installation.systemConfig;
    if (config != null && installation.siteMode == SiteMode.residential) {
      final linkedIds = (config['linkedControllerIds'] as List<dynamic>?)
          ?.map((e) => e.toString())
          .toSet();
      if (linkedIds != null && linkedIds.isNotEmpty) {
        final current = ref.read(linkedControllersProvider);
        // Only populate if the set is still empty (avoid overwriting
        // user changes made after login).
        if (current.isEmpty) {
          ref.read(linkedControllersProvider.notifier).setAll(linkedIds);
          debugPrint('installationConfigLoader: restored ${linkedIds.length} linked controller(s)');
        }
      }
    }

    // Publish what the install says about the house (which controllers were
    // on it, which were linked) on every load, so a whole-house command can
    // also reach a controller that was added after the install. Read-only
    // facts: the linked set above is restored exactly as before.
    publishInstallationHouseFacts(
      ref.read,
      uid: accountUid,
      installation: installation,
    );
  } catch (e) {
    debugPrint('installationConfigLoader: failed to load installation $installationId: $e');
  }
});
