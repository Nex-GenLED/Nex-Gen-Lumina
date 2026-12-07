import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nexgen_command/features/installer/installer_access_providers.dart';
import 'package:nexgen_command/features/site/controllers_providers.dart';
import 'package:nexgen_command/features/site/site_models.dart';
import 'package:nexgen_command/features/site/site_providers.dart';
import 'package:nexgen_command/models/installation_model.dart';
import 'package:nexgen_command/shared/controller_targeting.dart';

/// One compile-time switch for the whole feature. false = build-135 behaviour:
/// the house is [linkedControllerTargetsProvider], the Home power circle sends
/// a master-only ON/OFF to the other linked controllers, and brightness and
/// the voice shortcuts reach the selected controller only.
const bool kWholeHouseFanOut = true;

/// [kWholeHouseFanOut] as a provider, so a test can run both sides.
final wholeHouseFanOutProvider = Provider<bool>((ref) => kWholeHouseFanOut);

/// Keep the installer's deliberate exclusion: a controller that was on the
/// install (`controller_serials`) but left out of the linked list stays out.
/// false = plain union (every record is a member).
const bool kHouseKeepsInstallTimeExclusions = true;

/// What the installation document says about which controllers make up the
/// house, for one account.
@immutable
class InstallationHouseFacts {
  /// The account the installation belongs to. The facts apply only while the
  /// app is showing this account's controllers.
  final String uid;

  /// Controller record ids the installer linked into one house.
  final Set<String> linkedIds;

  /// Every controller record id that was on the install.
  final Set<String> installedIds;

  const InstallationHouseFacts({
    required this.uid,
    required this.linkedIds,
    required this.installedIds,
  });

  /// The facts a residential [installation] carries for the account [uid].
  /// Null for any other site mode: commercial zones are not one house.
  static InstallationHouseFacts? fromInstallation({
    required String uid,
    required Installation installation,
  }) {
    if (installation.siteMode != SiteMode.residential) return null;
    final linked = installation.systemConfig?['linkedControllerIds'];
    return InstallationHouseFacts(
      uid: uid,
      linkedIds: {
        if (linked is List)
          for (final id in linked) id.toString(),
      },
      installedIds: installation.controllerSerials.toSet(),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is InstallationHouseFacts &&
      other.uid == uid &&
      setEquals(other.linkedIds, linkedIds) &&
      setEquals(other.installedIds, installedIds);

  @override
  int get hashCode => Object.hash(
        uid,
        Object.hashAllUnordered(linkedIds),
        Object.hashAllUnordered(installedIds),
      );
}

/// The signed-in account's installation facts, published by
/// `installationConfigLoaderProvider` each time it loads the installation.
/// Null until then, and for an account with no residential installation.
final installationHouseFactsProvider =
    StateProvider<InstallationHouseFacts?>((ref) => null);

/// Publishes what [installation] says about the house of the account [uid].
///
/// [uid] is the account the installation was loaded FOR: the signed-in
/// account whose profile named it. Not an id read out of a document. The
/// facts are dropped whenever they do not match the account on screen, and a
/// dropped exclusion fails open (the left-out controller becomes a member), so
/// the key must not depend on a field somebody could have written wrongly.
///
/// Nothing is published for a site that is not residential, or with no
/// account, and nothing is written when the facts have not changed.
///
/// Pass `ref.read` for [read].
void publishInstallationHouseFacts(
  T Function<T>(ProviderListenable<T> provider) read, {
  required String? uid,
  required Installation installation,
}) {
  if (uid == null || uid.isEmpty) return;
  final facts = InstallationHouseFacts.fromInstallation(
    uid: uid,
    installation: installation,
  );
  if (facts == null || facts == read(installationHouseFactsProvider)) return;
  read(installationHouseFactsProvider.notifier).state = facts;
}

/// The record ids that make up the house: the union of the customer's
/// controller records and the installation's linked list, with no duplicates,
/// in a stable order (records in the order given, then linked ids that have no
/// record).
///
///  * No [facts], or an empty linked list → every record is a member.
///  * A linked id is a member, also when it has no record. It has no address,
///    so nothing can be sent to it.
///  * A record that was on the install but was left out of the linked list is
///    NOT a member: the installer left it out on purpose. Only while
///    [keepInstallTimeExclusions].
///  * Any other record IS a member: a controller added after the install, or
///    one whose record was re-created under a new id, belongs to the house
///    without anyone having to link it.
List<String> houseMemberIds({
  required Iterable<String> recordIds,
  required InstallationHouseFacts? facts,
  bool keepInstallTimeExclusions = kHouseKeepsInstallTimeExclusions,
}) {
  final members = <String>{};
  if (facts == null || facts.linkedIds.isEmpty) {
    members.addAll(recordIds);
    return members.toList();
  }
  for (final id in recordIds) {
    final leftOutAtInstall = keepInstallTimeExclusions &&
        facts.installedIds.contains(id) &&
        !facts.linkedIds.contains(id);
    if (!leftOutAtInstall) members.add(id);
  }
  members.addAll(facts.linkedIds);
  return members.toList();
}

/// The controllers a whole-house power or brightness command goes to.
///
/// With the switch off, in commercial mode, and with no controller records,
/// this IS [linkedControllerTargetsProvider], unchanged. In a residential home
/// it is every member of the house ([houseMemberIds]) that has an address; if
/// that leaves nothing, every record with an address, as before.
///
/// Worked out when read, from the controller records and the installation
/// facts the app has already loaded. It reads nothing from the account and
/// writes nothing.
final houseControllerTargetsProvider = Provider<List<ControllerTarget>>((ref) {
  if (!ref.watch(wholeHouseFanOutProvider)) {
    return ref.watch(linkedControllerTargetsProvider);
  }
  if (ref.watch(siteModeProvider) != SiteMode.residential) {
    return ref.watch(linkedControllerTargetsProvider);
  }
  final controllers = ref.watch(controllersStreamProvider).maybeWhen(
        data: (v) => v,
        orElse: () => const <ControllerInfo>[],
      );
  // No records: the selected device alone, exactly as the linked set answers.
  if (controllers.isEmpty) return ref.watch(linkedControllerTargetsProvider);

  // Facts loaded for another account (an installer looking at a customer, or
  // the previous sign-in) say nothing about the records on screen.
  var facts = ref.watch(installationHouseFactsProvider);
  if (facts != null && facts.uid != ref.watch(effectiveUserUidProvider)) {
    facts = null;
  }

  List<ControllerTarget> targetsOf(Iterable<ControllerInfo> list) => [
        for (final c in list)
          if (c.ip.isNotEmpty)
            ControllerTarget(ip: c.ip, controllerId: c.id, name: c.name),
      ];

  final members = houseMemberIds(
    recordIds: controllers.map((c) => c.id),
    facts: facts,
  ).toSet();
  final targets = targetsOf(controllers.where((c) => members.contains(c.id)));
  if (targets.isNotEmpty) return targets;
  return targetsOf(controllers);
});
