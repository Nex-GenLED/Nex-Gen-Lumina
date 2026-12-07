import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:nexgen_command/features/demo/demo_wled_repository.dart';
import 'package:nexgen_command/features/site/controllers_providers.dart';
import 'package:nexgen_command/features/wled/wled_providers.dart';
import 'package:nexgen_command/features/site/controller_choice_prompt.dart';
import 'package:nexgen_command/features/site/controller_selection.dart';
import 'package:nexgen_command/features/site/site_models.dart';
import 'package:nexgen_command/features/site/user_profile_providers.dart';
import 'package:nexgen_command/models/controller_type.dart';
import 'package:nexgen_command/nav.dart';
import 'package:nexgen_command/services/wled_config_pusher.dart';
import 'package:nexgen_command/shared/messages/lumina_messenger.dart';
import 'package:nexgen_command/theme.dart';
import 'package:nexgen_command/widgets/glass_app_bar.dart';

class ManageControllersPage extends ConsumerWidget {
  const ManageControllersPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final asyncList = ref.watch(controllersStreamProvider);
    return Scaffold(
      appBar: const GlassAppBar(title: Text('Controllers')),
      // No manual lift: the shell injects the dock height into
      // MediaQuery.viewPadding, and Scaffold places its FAB above that.
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => context.push(AppRoutes.wifiConnect),
        icon: const Icon(Icons.add, color: Colors.black),
        label: const Text('Add Controller'),
      ),
      body: Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, navBarPlusFabHeight(context)),
        child: asyncList.when(
          data: (items) {
            if (items.isEmpty) {
              return _EmptyManageState(onAdd: () => context.push(AppRoutes.wifiConnect));
            }
            return ListView.separated(
              itemCount: items.length,
              separatorBuilder: (_, __) => const SizedBox(height: 12),
              itemBuilder: (_, i) => _ControllerTile(item: items[i]),
            );
          },
          loading: () => const Center(child: CircularProgressIndicator(strokeWidth: 2)),
          error: (e, st) => Center(child: Text('Failed to load: $e')),
        ),
      ),
    );
  }
}

class _ControllerTile extends ConsumerWidget {
  final ControllerInfo item;
  const _ControllerTile({required this.item});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // #118: the active record by its id; a choice only with 2+ records.
    final isActive = ref.watch(selectedControllerIdProvider) == item.id;
    final canChoose = ref.watch(controllerChoiceAvailableProvider);
    final deleteController = ref.watch(deleteControllerProvider);
    return Card(
      child: ListTile(
        leading: Icon(Icons.router_outlined, color: isActive ? NexGenPalette.cyan : Theme.of(context).colorScheme.onSurfaceVariant),
        title: Row(
          children: [
            Expanded(child: Text(item.name ?? 'Controller')),
            if (isActive)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: NexGenPalette.cyan,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Text(
                  'Active',
                  style: TextStyle(fontSize: 10, color: Colors.black, fontWeight: FontWeight.bold),
                ),
              ),
          ],
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 4),
            // #118: wraps rather than cutting the address short at large text
            // sizes, where the three actions leave little width.
            Text('IP: ${item.ip}'),
            if (item.wifiConfigured == true && item.ssid != null)
              Text('Network: ${item.ssid}', style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ],
        ),
        isThreeLine: item.wifiConfigured == true && item.ssid != null,
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          IconButton(
            tooltip: 'Re-sync Configuration',
            onPressed: () => _resyncConfiguration(context, ref),
            icon: const Icon(Icons.sync_rounded),
          ),
          IconButton(
            tooltip: 'Details',
            onPressed: () => _showDetails(context, ref),
            icon: const Icon(Icons.info_outline),
          ),
          IconButton(
            tooltip: 'Remove',
            onPressed: () => _confirmDelete(context, deleteController),
            icon: const Icon(Icons.delete_outline),
          )
        ]),
        onTap: isActive || !canChoose
            ? null
            : () => ref.read(controllerSelectionProvider.notifier).use(item.id),
      ),
    );
  }

  /// Re-runs [pushDefaultsForControllerType] against this controller using
  /// the signed-in customer's lat/lon/timezone. Idempotent — re-running
  /// produces the same on-device state. This is the migration path for
  /// controllers installed before the geocoding-capture work landed; the
  /// installer flow now pushes time/location automatically.
  Future<void> _resyncConfiguration(BuildContext context, WidgetRef ref) async {
    // The simulated controller (App Store review account, showroom demo) has
    // no device behind it. The pusher talks HTTP straight to item.ip, which
    // is a placeholder there, so this used to spin for 30 s or more and end
    // in a red "Re-sync failed". Say what is true instead, and send nothing.
    if (ref.read(wledRepositoryProvider) is DemoWledRepository) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
              'This is a simulated controller, so there is nothing to '
              're-sync. Re-sync applies to a real Nex-Gen controller.'),
        ),
      );
      return;
    }

    final profile = ref.read(currentUserProfileProvider).valueOrNull;
    if (profile == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Profile not loaded — try again in a moment.')),
      );
      return;
    }

    // An in-progress message: it is taken down the moment the push returns
    // (or throws), whether or not this page is still on screen. It used to
    // sit on a 30-second timer and was only closed early while mounted.
    final messenger = ScaffoldMessenger.of(context);
    final resyncing =
        LuminaMessages.progressOn(messenger, 'Re-syncing controller…');

    final WledConfigPushResult result;
    try {
      result = await pushDefaultsForControllerType(
        item.ip,
        // ControllerInfo doesn't carry a [ControllerType] today — the
        // SKIKBILY profile is the Lumina standard and matches the install-
        // time defaults pushed by hardware_config_step.
        ControllerType.skikbily,
        latitude: profile.latitude,
        longitude: profile.longitude,
        ianaTimezone: profile.timeZone,
      );
    } finally {
      resyncing?.done();
    }

    if (!context.mounted) return;

    if (result.success && result.warnings.isEmpty) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Controller re-synced successfully'),
          backgroundColor: Colors.green,
        ),
      );
    } else if (result.success) {
      messenger.showSnackBar(
        SnackBar(
          backgroundColor: Colors.amber.shade700,
          content: Text(
            'Re-synced with warnings: ${result.warnings.join("; ")}',
            style: const TextStyle(color: Colors.black),
          ),
        ),
      );
    } else {
      messenger.showSnackBar(
        SnackBar(
          backgroundColor: Colors.red,
          content: Text('Re-sync failed: ${result.errorMessage ?? "unknown error"}'),
        ),
      );
    }
  }

  void _showDetails(BuildContext context, WidgetRef ref) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(item.name ?? 'Controller Details'),
        // #118: scrolls at large text sizes (it overflowed at 1.75x and 2.0x
        // with Bold Text).
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _DetailRow(label: 'Name', value: item.name ?? 'Unnamed'),
              _DetailRow(label: 'IP Address', value: item.ip),
              _DetailRow(label: 'Serial', value: item.serial ?? 'N/A'),
              if (item.ssid != null) _DetailRow(label: 'Wi-Fi Network', value: item.ssid!),
              _DetailRow(label: 'Wi-Fi Configured', value: (item.wifiConfigured == true || item.ip.isNotEmpty) ? 'Yes' : 'No'),
              if (item.createdAt != null)
                _DetailRow(label: 'Added', value: _formatDate(item.createdAt)),
              if (item.updatedAt != null)
                _DetailRow(label: 'Last Updated', value: _formatDate(item.updatedAt)),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Close')),
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              _showRenameDialog(context, ref);
            },
            child: const Text('Rename'),
          ),
          if (ref.read(controllerChoiceAvailableProvider) &&
              ref.read(selectedControllerIdProvider) != item.id)
            FilledButton(
              onPressed: () {
                ref.read(controllerSelectionProvider.notifier).use(item.id);
                Navigator.of(ctx).pop();
              },
              child: const Text(kUseThisControllerLabel),
            ),
        ],
      ),
    );
  }

  void _showRenameDialog(BuildContext context, WidgetRef ref) {
    final controller = TextEditingController(text: item.name ?? '');
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rename Controller'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Controller Name',
            hintText: 'Enter a name for this controller',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              final newName = controller.text.trim();
              if (newName.isEmpty) return;
              Navigator.of(ctx).pop();
              final rename = ref.read(renameControllerProvider);
              final ok = await rename(item.id, newName);
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(ok ? 'Controller renamed to "$newName"' : 'Failed to rename controller'),
                    backgroundColor: ok ? Colors.green : Colors.red,
                  ),
                );
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmDelete(BuildContext context, Future<bool> Function(String) deleteController) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove Controller'),
        content: Text('Remove ${item.name ?? 'this controller'} from your account?\n\nThis will delete all saved settings for this controller.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok == true && context.mounted) {
      final res = await deleteController(item.id);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(res ? 'Controller removed successfully' : 'Failed to remove controller'),
            backgroundColor: res ? Colors.green : Colors.red,
          ),
        );
      }
    }
  }

  String _formatDate(dynamic timestamp) {
    try {
      if (timestamp == null) return 'N/A';
      final dt = timestamp.toDate() as DateTime;
      return '${dt.month}/${dt.day}/${dt.year}';
    } catch (e) {
      return 'N/A';
    }
  }
}

class _DetailRow extends StatelessWidget {
  final String label;
  final String value;
  const _DetailRow({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 120,
            child: Text(
              '$label:',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyManageState extends StatelessWidget {
  final VoidCallback onAdd;
  const _EmptyManageState({required this.onAdd});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.router, color: NexGenPalette.violet, size: 48),
        const SizedBox(height: 12),
        Text('No controllers yet', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        Text('Add your Nex-Gen Controller to manage it here.', style: Theme.of(context).textTheme.bodyMedium, textAlign: TextAlign.center),
        const SizedBox(height: 16),
        FilledButton.icon(onPressed: onAdd, icon: const Icon(Icons.add), label: const Text('Add Controller')),
      ]),
    );
  }
}
