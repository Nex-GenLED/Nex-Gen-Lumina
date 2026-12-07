import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:nexgen_command/features/site/controller_record_writer.dart';
import 'package:nexgen_command/features/wled/wled_service.dart';
import 'package:nexgen_command/models/controller_type.dart';
import 'package:nexgen_command/theme.dart';
import 'package:nexgen_command/widgets/ip_entry_sheet.dart';

// The installer's "add a controller by its IP address" flow: pick the
// hardware, type the address, ask the controller who it is, save the record.
// One flow with two hosts — New Install (the setup wizard's Controllers step)
// and Existing Customer (System → Controllers while an installer has a
// customer's account open). It was private to the wizard; it is shared, not
// copied, so both hosts ask, check and save the same way. The parameters of
// [runAddControllerByIp] are the only things that differ between them.

/// The "saved, but it did not answer" message for New Install. The wizard's
/// next step refuses to continue until the controller answers, so it says so.
String newInstallSavedButUnreachable(String ip) =>
    'Controller saved, but it did not answer at $ip. '
    'Step 3 (Connection Method) will not let you continue '
    'until it does — check power and cabling, then open '
    'WLED in a browser at this IP → Config → WiFi '
    'Setup → set a Static IP → Save & Reboot.';

/// The same message for Existing Customer, where there is no wizard step to
/// name.
String existingCustomerSavedButUnreachable(String ip) =>
    'Controller saved, but it did not answer at $ip. '
    'Check power and cabling, then open '
    'WLED in a browser at this IP → Config → WiFi '
    'Setup → set a Static IP → Save & Reboot.';

/// Called after the record is saved and before the result message is shown,
/// so a host can refresh whatever it keeps about the account's controllers.
/// [updatedExisting] is true when the controller was already on the account
/// and only its address changed.
typedef ControllerAddedCallback = void Function(
  String docId,
  ControllerType type, {
  required bool updatedExisting,
});

/// Shows a bottom sheet with three tappable hardware-type cards and returns
/// the user's selection, or `null` if they dismiss.
///
/// [useRootNavigator] is for a host inside the tab shell, where a sheet on the
/// tab's own navigator opens underneath the dock and hides "Continue".
Future<ControllerType?> showControllerTypePicker(
  BuildContext context, {
  bool useRootNavigator = false,
}) async {
  var selected = ControllerType.digOcta;

  return showModalBottomSheet<ControllerType>(
    context: context,
    useRootNavigator: useRootNavigator,
    backgroundColor: NexGenPalette.matteBlack,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheetState) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Select controller hardware',
                style: TextStyle(
                  color: NexGenPalette.textHigh,
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 20),
              Row(
                children: ControllerType.values.map((type) {
                  final isSelected = type == selected;
                  return Expanded(
                    child: Padding(
                      padding: EdgeInsets.only(
                        right: type != ControllerType.values.last ? 10 : 0,
                      ),
                      child: GestureDetector(
                        onTap: () {
                          HapticFeedback.selectionClick();
                          setSheetState(() => selected = type);
                        },
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 150),
                          padding: const EdgeInsets.symmetric(
                            vertical: 16,
                            horizontal: 8,
                          ),
                          decoration: BoxDecoration(
                            color: NexGenPalette.gunmetal,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: isSelected
                                  ? NexGenPalette.cyan
                                  : Colors.transparent,
                              width: 2,
                            ),
                          ),
                          child: Column(
                            children: [
                              SvgPicture.asset(
                                type.iconAsset,
                                width: 48,
                                height: 48,
                              ),
                              const SizedBox(height: 6),
                              Text(
                                type.fullName,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  color: NexGenPalette.textHigh,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                type.defaultChannelCount != null
                                    ? '${type.defaultChannelCount} channels'
                                    : 'Variable',
                                style: TextStyle(
                                  color: NexGenPalette.textHigh
                                      .withValues(alpha: 0.6),
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 24),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () => Navigator.pop(ctx, selected),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: NexGenPalette.cyan,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: const Text(
                    'Continue',
                    style: TextStyle(
                      color: Colors.black,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// Fetches /json/info from [ip], validates against [expected], and shows a
/// warning dialog if the channel count doesn't match. Returns a record with
/// `proceed` (true if the caller should continue with saving) and `info`
/// (the parsed response, when the device was reachable — so the caller can
/// enrich the Firestore doc without a second fetch).
Future<({bool proceed, WledInfoResponse? info})> validateControllerTypeAtIp(
  BuildContext context, {
  required String ip,
  required ControllerType expected,
  required ControllerInfoProbe probe,
}) async {
  final info = await probe(ip);

  // If we can't reach the device at all, let the existing status-check
  // flow surface the problem — don't block the add.
  if (info == null) return (proceed: true, info: null);

  final result = validateControllerMatch(info, expected);
  if (result.isMatch || result.warningMessage == null) {
    return (proceed: true, info: info);
  }

  if (!context.mounted) return (proceed: false, info: info);

  final continueAnyway = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      backgroundColor: NexGenPalette.gunmetal90,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: NexGenPalette.violet, width: 2),
      ),
      title: Row(
        children: [
          Icon(Icons.warning_amber_rounded,
              color: NexGenPalette.violet, size: 24),
          const SizedBox(width: 10),
          const Expanded(
            child: Text(
              'Hardware Mismatch',
              style: TextStyle(color: Colors.white, fontSize: 18),
            ),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            result.warningMessage!,
            style: const TextStyle(
              color: NexGenPalette.textHigh,
              fontSize: 14,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            'WLED ${info.ver}  •  ${info.arch}',
            style: TextStyle(
              color: NexGenPalette.textHigh.withValues(alpha: 0.6),
              fontSize: 12,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Go Back',
              style: TextStyle(color: NexGenPalette.textMedium)),
        ),
        ElevatedButton(
          onPressed: () => Navigator.pop(ctx, true),
          style: ElevatedButton.styleFrom(
            backgroundColor: NexGenPalette.violet,
          ),
          child: const Text('Continue Anyway',
              style: TextStyle(color: Colors.white)),
        ),
      ],
    ),
  );

  return (proceed: continueAnyway == true, info: info);
}

/// Runs the whole add: hardware picker → static-IP reminder → IP entry → one
/// probe of the controller (with the hardware-mismatch question when it
/// applies) → the record → the result message.
///
/// * [firestore] and [resolveTargetUid] say whose account the record goes to.
///   [resolveTargetUid] is asked late, right before the write: the probe and
///   the mismatch question can take a while, and the answer may have changed
///   by then. Null or empty means there is nowhere safe to write, and nothing
///   is written.
/// * [probe] is the one request made to the controller.
/// * [savedButUnreachable] is the only message that differs between hosts.
/// * [onAdded] is the host's own bookkeeping after a save.
/// * [useRootNavigatorForTypePicker]: see [showControllerTypePicker].
Future<void> runAddControllerByIp(
  BuildContext context, {
  required FirebaseFirestore firestore,
  required String? Function() resolveTargetUid,
  required ControllerInfoProbe probe,
  required String Function(String ip) savedButUnreachable,
  ControllerAddedCallback? onAdded,
  bool useRootNavigatorForTypePicker = false,
}) async {
  // Step 1: Pick controller hardware type
  final controllerType = await showControllerTypePicker(
    context,
    useRootNavigator: useRootNavigatorForTypePicker,
  );
  if (controllerType == null || !context.mounted) return;

  // Step 2: IP entry — bottom sheet that lifts above the iOS keyboard
  // via viewInsets.bottom padding at the widget root (the legacy
  // AlertDialog pattern was unreliable on iOS regardless of inset
  // strategy). Static-IP reminder previously shown as an in-dialog
  // banner is now surfaced as a SnackBar before the sheet opens, so
  // installers still see the cue without breaking the keyboard fix.
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Set a static IP in WLED first '
          '(Config → WiFi Setup → Static IP). DHCP IPs will drift.',
          style: TextStyle(fontSize: 12),
        ),
        backgroundColor: Colors.amber,
        duration: Duration(seconds: 4),
      ),
    );
  }
  if (!context.mounted) return;
  final ip = await showIpEntrySheet(
    context,
    title: 'Enter Controller IP',
    hintText: '192.168.50.200',
  );

  if (ip == null || ip.isEmpty) return;

  // Step 3: Validate controller type against live device info. The
  // validation call also returns the parsed /json/info so we can enrich
  // the Firestore doc without a second network round-trip.
  WledInfoResponse? info;
  if (context.mounted) {
    final validation = await validateControllerTypeAtIp(
      context,
      ip: ip,
      expected: controllerType,
      probe: probe,
    );
    if (!validation.proceed || !context.mounted) return;
    info = validation.info;
  }

  final uid = resolveTargetUid();
  if (uid == null || uid.isEmpty) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No auth session — please re-enter your PIN')),
      );
    }
    return;
  }

  final facts = ControllerProbeFacts.fromInfo(info);
  final controllersRef = controllerRecordsRef(firestore, uid);

  try {
    final written = await writeControllerRecordByIp(
      controllers: controllersRef,
      ip: ip,
      type: controllerType,
      facts: facts,
    );
    onAdded?.call(
      written.docId,
      controllerType,
      updatedExisting: written.updatedExisting,
    );

    if (written.updatedExisting) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
                'Controller already registered — updated IP address.'),
          ),
        );
      }
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text(
              '✓ Controller added. If the red dot persists, open '
              'WLED in a browser at this IP → Config → WiFi Setup '
              '→ set a Static IP → Save & Reboot.',
            ),
            duration: const Duration(seconds: 8),
            backgroundColor: Colors.amber.shade800,
            action: SnackBarAction(
              label: 'Got it',
              textColor: Colors.white,
              onPressed: () {},
            ),
          ),
        );
      }
      return;
    }

    if (context.mounted) {
      // P1 (residential path audit §9.1 item 13 / S10). `info == null` means
      // /json/info never answered, so the doc goes in with
      // connectionMethod: 'unknown'. In New Install, Step 3 then HARD-BLOCKS
      // on exactly that — Continue disabled, no Skip — and the installer only
      // discovers it two steps after the add "succeeded". Say so here, while
      // they are still standing at the controller.
      final unreachable = info == null;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            unreachable
                ? savedButUnreachable(ip)
                : '✓ Controller added. If the red dot persists, open '
                    'WLED in a browser at this IP → Config → WiFi '
                    'Setup → set a Static IP → Save & Reboot.',
          ),
          duration: Duration(seconds: unreachable ? 12 : 8),
          backgroundColor:
              unreachable ? Colors.red.shade800 : Colors.amber.shade800,
          action: SnackBarAction(
            label: 'Got it',
            textColor: Colors.white,
            onPressed: () {},
          ),
        ),
      );
    }
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to add controller: $e')),
      );
    }
  }
}
