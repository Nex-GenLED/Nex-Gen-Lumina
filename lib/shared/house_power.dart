import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nexgen_command/features/discovery/device_discovery.dart';
import 'package:nexgen_command/features/site/controllers_providers.dart';
import 'package:nexgen_command/features/site/site_models.dart';
import 'package:nexgen_command/features/site/site_providers.dart';
import 'package:nexgen_command/features/wled/channel_power_payload.dart';
import 'package:nexgen_command/features/wled/cloud_relay_repository.dart';
import 'package:nexgen_command/features/wled/device_identity.dart';
import 'package:nexgen_command/features/wled/wled_providers.dart';
import 'package:nexgen_command/features/wled/wled_repository.dart';
import 'package:nexgen_command/shared/controller_targeting.dart';
import 'package:nexgen_command/shared/house_controllers.dart';
import 'package:nexgen_command/shared/write_result.dart';

// Whole-house power and brightness: the Home power circle, the Home brightness
// slider and the voice shortcuts all call the two functions below, so they
// cannot drift apart.
//
// They live here rather than in `WledNotifier.togglePower` / `setBrightness`
// because scenes, Game Day and the colour shortcut call those two for ONE
// controller and must keep doing exactly that.

/// `ref.read` — a widget's, a provider's or a container's.
typedef Reader = T Function<T>(ProviderListenable<T> provider);

/// How long a controller may take to say which of its channels are lit before
/// its ON falls back to the plain master ON. The transport's own limit is far
/// longer than anyone waits on a power tap.
const Duration kHouseRelightReadTimeout = Duration(seconds: 4);

/// Turns the whole house on or off.
///
/// The selected controller always goes through the notifier, once, exactly as
/// before: it owns the optimistic state, the relight decision, the failure
/// message and the settle poll.
///
/// With one controller on the account (or none), with the whole-house switch
/// off, and in commercial mode, the rest is the build-135 sequence unchanged:
/// a master-only ON/OFF to every OTHER linked controller.
///
/// In a residential home with more than one controller, every other member of
/// the house ([houseControllerTargetsProvider]) is sent the same intent:
///
///  * OFF → master off.
///  * ON, on the home network → the controller is asked which channels are
///    lit; when every one is off (a timed OFF leaves them that way) the ON
///    names each of ITS OWN channels, as the selected controller's does. No
///    answer in time → master ON.
///  * ON, away from home → master ON. A second relayed read would double the
///    wait, so a controller left with every channel off stays dark until the
///    customer is home.
///
/// Nothing is sent to the others when the selected controller's write was
/// stopped before sending: half a house must not change on its own.
///
/// The result is a success only when every controller took the write.
/// Otherwise ONE sentence goes to the dashboard ("1 of 2 controllers reached.
/// Couldn't reach Back.") and the result is that failure. A power action that
/// a newer one overtook sends nothing more, reports nothing and returns the
/// selected controller's own result.
///
/// [legacyFanOut] says what the build-135 sequence is for this caller. The
/// Home power circle has always sent to the other linked controllers (the
/// default). The voice shortcuts never did: they pass false, and on that path
/// send the selected controller's one write and nothing else, as before. It
/// changes nothing in a residential home with more than one controller.
Future<WriteResult> setHousePower(
  Reader read,
  bool on, {
  bool legacyFanOut = true,
}) {
  final notifier = read(wledStateProvider.notifier);
  // Started before anything else is looked at, as a tap has always done.
  final selected = notifier.togglePower(on);
  return _finishHousePower(read, selected, on, legacyFanOut);
}

/// Sets the whole house's brightness.
///
/// The selected controller goes through the notifier on every call, exactly
/// as before. With one controller, with the whole-house switch off, and in
/// commercial mode, that is all that happens.
///
/// Otherwise every other member of the house is sent the brightness together
/// with the selected controller's power state at the moment the write goes
/// out. Brightness alone would switch on a controller that is off.
///
/// A drag publishes faster than a slow controller answers, so at most one
/// round to the others is in flight and one value waits behind it; a newer
/// value replaces the waiting one. Controllers reached through the relay are
/// sent only the value the customer settled on ([isFinal]): every relayed
/// command queues behind the last.
///
/// A controller that was missed is named on the dashboard only for the value
/// the customer settled on, so one drag says it once however often it paused.
/// The result of an earlier value is still that failure, never a success.
Future<WriteResult> setHouseBrightness(
  Reader read,
  int bri, {
  required bool isFinal,
}) {
  final notifier = read(wledStateProvider.notifier);
  final selected = notifier.setBrightness(bri);

  final plan = _planHouse(read);
  final others = plan.others;
  final gate = plan.gate;
  if (others == null || others.isEmpty || gate == null) return selected;

  final job = _BrightnessJob(
    seq: ++gate.brightnessSeq,
    bri: bri.clamp(0, 255),
    on: read(wledStateProvider).isOn,
    isFinal: isFinal,
    others: others,
    selected: selected,
    selectedName: plan.selectedName,
    read: read,
  );
  if (gate.brightnessInFlight) {
    // The value that was waiting is dropped: only the latest matters. Its
    // caller is answered with the selected controller's own result.
    final dropped = gate.pendingBrightness;
    if (dropped != null) dropped.done.complete(dropped.selected);
    gate.pendingBrightness = job;
  } else {
    unawaited(_runBrightness(gate, job));
  }
  return job.done.future;
}

/// The sentence for a house in which not every controller took the write.
///
/// [missedNames] has one entry per controller that was missed: what the
/// customer called it, or null/blank when it has no name.
String describeHouseReach({
  required int reached,
  required int total,
  required List<String?> missedNames,
}) {
  final named = [
    for (final n in missedNames)
      if (n != null && n.trim().isNotEmpty) n.trim(),
  ];
  final unnamed = missedNames.length - named.length;
  final parts = [
    ...named,
    if (unnamed == 1)
      named.isEmpty ? 'another controller' : '1 other controller',
    if (unnamed > 1) '$unnamed other controllers',
  ];
  final missed = parts.length <= 1
      ? parts.join()
      : '${parts.sublist(0, parts.length - 1).join(', ')} and ${parts.last}';
  final head = '$reached of $total controllers reached.';
  return missed.isEmpty ? head : "$head Couldn't reach $missed.";
}

// ── Internals ───────────────────────────────────────────────────────────────

/// One other member of the house and the routed repository it is reached
/// through right now (null = no way to reach it: offline, or away from home
/// with no relay).
class _Member {
  const _Member(this.target, this.repo);
  final ControllerTarget target;
  final WledRepository? repo;
}

/// Ordering state shared by every caller in one app session.
class _HouseGate {
  /// Bumped by every whole-house power action; the newest one wins.
  int powerGeneration = 0;

  /// Bumped by every whole-house brightness value; only the newest reports.
  int brightnessSeq = 0;
  bool brightnessInFlight = false;
  _BrightnessJob? pendingBrightness;
}

final _houseGateProvider = Provider<_HouseGate>((ref) => _HouseGate());

class _HousePlan {
  const _HousePlan._(this.others, this.gate, this.selectedName);

  /// Run the build-135 sequence as it is.
  static const legacy = _HousePlan._(null, null, null);

  /// The selected controller alone.
  static const selectedOnly = _HousePlan._(<_Member>[], null, null);

  /// Null = [legacy]. Otherwise the house's members other than the selected
  /// controller.
  final List<_Member>? others;
  final _HouseGate? gate;
  final String? selectedName;
}

/// Decides what the rest of the house is for this action.
///
/// Fewer than two controller records is always [_HousePlan.legacy]: a
/// one-controller home runs the very code it ran before, whatever the switch
/// says.
///
/// Never throws. If the house cannot be worked out (a container with no
/// account behind it), the answer is the selected controller alone, so its one
/// write still happens exactly as before.
_HousePlan _planHouse(Reader read) {
  try {
    if (!read(wholeHouseFanOutProvider)) return _HousePlan.legacy;
    if (read(siteModeProvider) != SiteMode.residential) {
      return _HousePlan.legacy;
    }
    final records = read(controllersStreamProvider).maybeWhen(
          data: (v) => v,
          orElse: () => const <ControllerInfo>[],
        );
    if (records.length < 2) return _HousePlan.legacy;

    final selectedIp = read(selectedDeviceIpProvider);
    final others = [
      for (final t in read(houseControllerTargetsProvider))
        if (t.ip != selectedIp)
          _Member(t, read(controllerRepositoryProvider(t))),
    ];
    if (others.isEmpty) return _HousePlan.selectedOnly;

    String? selectedName;
    for (final c in records) {
      if (c.ip == selectedIp) {
        selectedName = c.name;
        break;
      }
    }
    return _HousePlan._(others, read(_houseGateProvider), selectedName);
  } catch (e) {
    debugPrint('house: could not work out the house, selected only — $e');
    return _HousePlan.selectedOnly;
  }
}

Future<WriteResult> _finishHousePower(
  Reader read,
  Future<WriteResult> selectedWrite,
  bool on,
  bool legacyFanOut,
) async {
  final plan = _planHouse(read);
  final gate = plan.gate;
  final generation = gate == null ? 0 : ++gate.powerGeneration;

  // A write that THROWS is left to the caller, as before: the power circle
  // logs it and sends nothing further.
  final selected = await selectedWrite;

  final others = plan.others;
  if (others == null) {
    // Build 135 for a caller that never sent to anything but the selected
    // controller. Without this, a shortcut used while no controller is
    // selected would count every record as an "other" and write to it.
    if (!legacyFanOut) return selected;
    // Build 135, line for line.
    try {
      final outcomes = await forEachLinkedController(
        read,
        (repo, _) => repo.setState(on: on),
        includeSelected: false,
      );
      // A page that has gone away can no longer read, so nothing is reported:
      // what its `mounted` check used to do.
      final summary = await read(wledStateProvider.notifier).runAndReport(
            Future.value(summarizeFanOut(outcomes)),
            onFailure: "Couldn't reach your other controllers",
          );
      return selected.failed ? selected : summary;
    } catch (e) {
      debugPrint('house power: other controllers not sent — $e');
      return selected;
    }
  }
  if (others.isEmpty || gate == null) return selected;

  bool isCurrent() => gate.powerGeneration == generation;

  // Nothing reached the selected controller, so nothing goes to the rest.
  if (selected.wasBlocked) {
    // An action that sent nothing overtakes nothing: an older one whose
    // selected write is still out finishes the house it started on.
    if (isCurrent()) gate.powerGeneration = generation - 1;
    return selected;
  }
  // The selected controller took a while and the customer has tapped again.
  // The newer tap sends to the rest of the house; this one must not land on
  // them after it (OFF, slow, then ON would leave the others off).
  if (!isCurrent()) return selected;

  final outcomes = await Future.wait(
    others.map((m) => _sendPower(m, on, isCurrent)),
  );
  // Overtaken by a newer tap: that one speaks for the house.
  if (!isCurrent()) return selected;
  return _report(
    read,
    _summarizeHouse(selected, plan.selectedName, [
      for (final o in outcomes)
        if (o != null) o,
    ]),
  );
}

/// One other member's power write. Null when a newer power action overtook
/// this one before the write went out.
Future<ControllerWriteOutcome?> _sendPower(
  _Member member,
  bool on,
  bool Function() isCurrent,
) async {
  final repo = member.repo;
  if (repo == null) return _blocked(member);
  try {
    final bool ok;
    if (!on) {
      ok = await repo.setState(on: false);
    } else if (repo is CloudRelayRepository) {
      ok = await repo.setState(on: true);
    } else {
      final body = await _relightBody(repo);
      // The read took time. If the customer has tapped again since, this ON
      // is stale and must not land after the newer write.
      if (!isCurrent()) return null;
      ok = body.containsKey('seg')
          ? await repo.applyJson(body)
          : await repo.setState(on: true);
    }
    return ControllerWriteOutcome(member.target, _memberResult(ok));
  } catch (e) {
    debugPrint('house power: ${member.target} threw — $e');
    return ControllerWriteOutcome(
      member.target,
      WriteResult.failed(WriteFailureKind.error, error: e),
    );
  }
}

/// The ON body for one controller, decided from ITS OWN live channels: the
/// selected controller's channel list says nothing about another controller.
Future<Map<String, dynamic>> _relightBody(WledRepository repo) async {
  Map<String, dynamic>? live;
  try {
    live = await repo
        .getState()
        .timeout(kHouseRelightReadTimeout, onTimeout: () => null);
  } catch (_) {
    live = null;
  }
  final power = live == null ? null : channelPowerFromState(live);
  return buildMasterPowerOnPayload(
    liveChannelPower: power,
    channelIds: power?.keys ?? const <int>[],
  );
}

class _BrightnessJob {
  _BrightnessJob({
    required this.seq,
    required this.bri,
    required this.on,
    required this.isFinal,
    required this.others,
    required this.selected,
    required this.selectedName,
    required this.read,
  });

  final int seq;
  final int bri;

  /// The selected controller's power state when this value was published:
  /// the `on` the notifier sends with it. Only the fallback: the write to the
  /// others carries the power state at the moment it goes out.
  final bool on;
  final bool isFinal;
  final List<_Member> others;
  final Future<WriteResult> selected;
  final String? selectedName;
  final Reader read;
  final Completer<WriteResult> done = Completer<WriteResult>();
}

Future<void> _runBrightness(_HouseGate gate, _BrightnessJob job) async {
  gate.brightnessInFlight = true;
  try {
    job.done.complete(await _sendBrightness(gate, job));
  } catch (e, st) {
    // Only the selected controller's own write can throw here. It goes back
    // to the caller, as it always has.
    job.done.completeError(e, st);
  } finally {
    gate.brightnessInFlight = false;
    final next = gate.pendingBrightness;
    gate.pendingBrightness = null;
    if (next != null) unawaited(_runBrightness(gate, next));
  }
}

Future<WriteResult> _sendBrightness(_HouseGate gate, _BrightnessJob job) async {
  final selected = await job.selected;
  // Nothing reached the selected controller, so nothing goes to the rest.
  if (selected.wasBlocked) return selected;

  final members = [
    for (final m in job.others)
      if (job.isFinal || m.repo is! CloudRelayRepository) m,
  ];
  if (members.isEmpty) return selected;

  // The power state is taken when the write goes out, not when the value was
  // published. A value that waited behind a controller that has stopped
  // answering must not switch the house back on (or off) after a power tap
  // made in the meantime.
  var on = job.on;
  try {
    on = job.read(wledStateProvider).isOn;
  } catch (_) {
    // The page that published the value has gone: what it saw stands.
  }

  final outcomes = await Future.wait(members.map((m) async {
    final repo = m.repo;
    if (repo == null) return _blocked(m);
    try {
      final ok = await repo.setState(on: on, brightness: job.bri);
      return ControllerWriteOutcome(m.target, _memberResult(ok));
    } catch (e) {
      debugPrint('house brightness: ${m.target} threw — $e');
      return ControllerWriteOutcome(
        m.target,
        WriteResult.failed(WriteFailureKind.error, error: e),
      );
    }
  }));

  final summary = _summarizeHouse(selected, job.selectedName, outcomes);
  // A pause mid-drag is not the customer's answer. The value they let go on
  // follows and speaks for the house; reporting each pause as well would
  // queue the same sentence once per pause.
  if (!job.isFinal) return summary;
  // A newer value is already on its way (or waiting): it reports, not this.
  if (job.seq != gate.brightnessSeq) return summary;
  return _report(job.read, summary);
}

/// Not reachable at all right now. Counted as missed, never skipped silently.
ControllerWriteOutcome _blocked(_Member member) => ControllerWriteOutcome(
      member.target,
      const WriteResult.failed(WriteFailureKind.blocked),
    );

WriteResult _memberResult(bool ok) {
  if (ok) return const WriteResult.success();
  // The identity guard parks its refusal in ONE shared slot. Taken here, or a
  // later, unrelated failure on the selected controller would be reported as
  // "a different device answered".
  final refusal = takeIdentityRefusalMessage();
  return refusal == null
      ? const WriteResult.failed(WriteFailureKind.unreachable)
      : WriteResult.failed(WriteFailureKind.refused, message: refusal);
}

/// One result for the whole house: the selected controller plus [others].
///
/// Never a success when any controller was missed. When EVERY controller was
/// missed and the notifier has already told the customer, the answer is the
/// selected controller's own (reported) failure, so no second message follows.
WriteResult _summarizeHouse(
  WriteResult selected,
  String? selectedName,
  List<ControllerWriteOutcome> others,
) {
  final missedOthers = [
    for (final o in others)
      if (o.result.failed) o,
  ];
  if (selected.ok && missedOthers.isEmpty) return const WriteResult.success();

  final total = 1 + others.length;
  final reached = total - missedOthers.length - (selected.ok ? 0 : 1);
  if (reached == 0 && selected.reported) return selected;

  final allBlocked = (selected.ok || selected.wasBlocked) &&
      missedOthers.every((o) => o.result.wasBlocked);
  return WriteResult.failed(
    allBlocked ? WriteFailureKind.blocked : WriteFailureKind.unreachable,
    message: describeHouseReach(
      reached: reached,
      total: total,
      missedNames: [
        if (selected.failed) selectedName,
        for (final o in missedOthers) o.target.name,
      ],
    ),
  );
}

/// Puts a house failure on the dashboard's one failure channel, once.
Future<WriteResult> _report(Reader read, WriteResult summary) async {
  if (summary.ok || summary.reported) return summary;
  final WledNotifier notifier;
  try {
    // A page that has gone away can no longer read, and has no one left to
    // tell: what its `mounted` check used to do.
    notifier = read(wledStateProvider.notifier);
  } catch (_) {
    return summary;
  }
  return notifier.runAndReport(
    Future.value(summary),
    onFailure: summary.message ?? "Couldn't reach your other controllers",
  );
}
