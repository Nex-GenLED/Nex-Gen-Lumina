import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:nexgen_command/features/installer/installer_access_providers.dart';
import 'package:nexgen_command/features/installer/installer_providers.dart';
import 'package:nexgen_command/features/site/add_controller_by_ip.dart';
import 'package:nexgen_command/features/site/controller_record_writer.dart';
import 'package:nexgen_command/features/site/controllers_providers.dart';
import 'package:nexgen_command/features/site/site_providers.dart';
import 'package:nexgen_command/nav.dart';
import 'package:nexgen_command/theme.dart';

// What every "Add Controller" control on the System screens does when tapped.
//
// A customer goes straight to the Wi-Fi search, as before. An installer who
// has a customer's account open (Installer → Existing Customer) is first asked
// how: search the Wi-Fi, or type the controller's IP address. Typing the
// address runs the same flow New Install uses, saving under the customer.

/// The customer whose account an installer has open, or null.
///
/// Empty counts as "nobody", the same test [effectiveUserUidProvider] applies:
/// the choice below must appear exactly when saves are redirected to a
/// customer, never when they would land in the installer's own account.
String? impersonatedCustomerUid(WidgetRef ref) {
  final uid = ref.read(installerAccessingCustomerProvider);
  return (uid != null && uid.isNotEmpty) ? uid : null;
}

enum AddControllerChoice { findOnWifi, enterIp }

/// "How do you want to add it?" — two equal options, neither the default.
class AddControllerChooserSheet extends StatelessWidget {
  const AddControllerChooserSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
        child: Column(
          key: const ValueKey('add-controller-chooser'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Add a controller',
              style: theme.textTheme.titleLarge?.copyWith(
                color: NexGenPalette.textHigh,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'It will be added to this customer\'s account.',
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: NexGenPalette.textMedium),
            ),
            const SizedBox(height: 16),
            // Equal weight at any text size: when one label wraps and the
            // other does not, both options still take the taller one's height.
            const IntrinsicHeight(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: _ChooserOption(
                      key: ValueKey('add-controller-find-wifi'),
                      choice: AddControllerChoice.findOnWifi,
                      icon: Icons.wifi_find_outlined,
                      title: 'Find on Wi-Fi',
                      subtitle: 'Search this network for it',
                    ),
                  ),
                  SizedBox(height: 10),
                  Expanded(
                    child: _ChooserOption(
                      key: ValueKey('add-controller-enter-ip'),
                      choice: AddControllerChoice.enterIp,
                      icon: Icons.lan_outlined,
                      title: 'Enter IP address',
                      subtitle: 'Use the address it already has',
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ChooserOption extends StatelessWidget {
  const _ChooserOption({
    super.key,
    required this.choice,
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  final AddControllerChoice choice;
  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: NexGenPalette.gunmetal90,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: NexGenPalette.cyan.withValues(alpha: 0.35)),
      ),
      child: InkWell(
        onTap: () => Navigator.of(context).pop(choice),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Icon(icon, color: NexGenPalette.cyan),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: NexGenPalette.textHigh,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: NexGenPalette.textMedium),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Shows [AddControllerChooserSheet]; null when dismissed.
///
/// On the root navigator: the System screens sit inside the tab shell, and a
/// sheet on the tab's own navigator opens underneath the dock.
Future<AddControllerChoice?> showAddControllerChooser(BuildContext context) {
  return showModalBottomSheet<AddControllerChoice>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: NexGenPalette.matteBlack,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => const AddControllerChooserSheet(),
  );
}

/// Starts add-by-IP for the customer [customerUid].
typedef AddControllerByIpLauncher = Future<void> Function(
  BuildContext context,
  String customerUid,
);

/// What "Enter IP address" runs; overridden in tests.
final addControllerByIpLauncherProvider = Provider<AddControllerByIpLauncher>(
    (ref) => addControllerByIpForCustomer);

/// The shared installer add-by-IP flow, saving under [customerUid] — the
/// account that was open when "Add Controller" was tapped.
Future<void> addControllerByIpForCustomer(
  BuildContext context,
  String customerUid,
) {
  // Read through the container, not the tapped widget: the flow's sheets and
  // the wait for the controller outlive a rebuild of the screen underneath.
  final container = ProviderScope.containerOf(context, listen: false);
  return runAddControllerByIp(
    context,
    firestore: container.read(controllersFirestoreProvider),
    // Asked right before the save. The record may only go to the customer the
    // installer was looking at when they tapped, and only while their installer
    // session is still open. If the session ended or another account is open
    // by now, save nothing — never fall back to whoever is signed in.
    resolveTargetUid: () {
      // The address sheet sits above the tabs, so the System screen can be
      // replaced underneath it. The flow only asks the controller who it is,
      // and can only say what happened, while that screen is still there;
      // without it, do not save an unchecked record to a customer unseen.
      if (!context.mounted) return null;
      if (!container.read(installerModeActiveProvider)) return null;
      if (container.read(effectiveUserUidProvider) != customerUid) return null;
      return customerUid;
    },
    probe: container.read(wledInfoProbeProvider),
    savedButUnreachable: existingCustomerSavedButUnreachable,
    useRootNavigatorForTypePicker: true,
    onAdded: (docId, type, {required updatedExisting}) {
      // A record deleted from this phone is skipped by the controller
      // selection for the rest of the session. A controller that is deleted
      // and then added again comes back under the same record id (its MAC),
      // so stop skipping it — otherwise it is listed but can never be made
      // the active one.
      final deleted = container.read(deletedControllerIdsProvider.notifier);
      if (deleted.state.contains(docId)) {
        deleted.state = {...deleted.state}..remove(docId);
      }
      // The installer stays on the controller they had selected; the new one
      // only has to show up in the lists.
      container.invalidate(controllersStreamProvider);
      container.invalidate(activeAreaControllerIpsProvider);
    },
  );
}

/// The one handler behind every "Add Controller" control on the System
/// screens.
Future<void> handleAddControllerTap(BuildContext context, WidgetRef ref) async {
  final customerUid = impersonatedCustomerUid(ref);
  if (customerUid == null) {
    context.push(AppRoutes.wifiConnect);
    return;
  }

  // Choosing and typing an address is activity; without this the installer
  // session's idle timer only moves on the wizard screens.
  ref.read(installerModeActiveProvider.notifier).recordActivity();
  final launchByIp = ref.read(addControllerByIpLauncherProvider);

  final choice = await showAddControllerChooser(context);
  if (choice == null || !context.mounted) return;
  switch (choice) {
    case AddControllerChoice.findOnWifi:
      context.push(AppRoutes.wifiConnect);
    case AddControllerChoice.enterIp:
      await launchByIp(context, customerUid);
  }
}
