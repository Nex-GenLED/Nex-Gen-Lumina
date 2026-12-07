// The per-channel ON/OFF controls of the channel bar.
//
// They used to be an 18 x 18 px power glyph inside each selection chip: too
// small to hit, and a miss landed on the chip body, which changes which
// channels a design goes to. They are now controls of their own:
//
//  * [ChannelPowerLayout.chips] (Home): one large labelled chip per channel,
//    wrapping onto more rows on a narrow screen.
//  * [ChannelPowerLayout.sheet] (Explore and the other pattern screens): the
//    same chips while there are one or two channels; with more, ONE
//    "Channels" control that opens a bottom sheet with a switch row per
//    channel plus "All on" and "All off".
//
// Every control is at least [kChannelPowerMinTarget] square and at least
// [kChannelPowerGap] from the next one.
//
// WHAT IS SENT IS UNCHANGED. A tap makes the call the old glyph made,
// `wledStateProvider.notifier.setChannelPower(id, on)`, and then re-reads
// `channelPowerStatesProvider`. "All off" is that same call once per lit
// channel, in the order shown; "All on" is the bar's existing "All Channels
// On" action, handed in by the bar. Nothing here builds a payload.
//
// What is new is on the screen only: the control changes the moment it is
// tapped (with a light haptic), goes back if the controller did not take the
// change, and says so with the short error message.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nexgen_command/features/wled/wled_providers.dart';
import 'package:nexgen_command/features/wled/zone_providers.dart';
import 'package:nexgen_command/shared/messages/lumina_messenger.dart';
import 'package:nexgen_command/theme.dart';
import 'package:nexgen_command/widgets/navigation/nav_bar_inset.dart'
    show showDockSafeModalBottomSheet;

/// The smallest a channel on/off control is drawn, in logical pixels, both
/// ways.
const double kChannelPowerMinTarget = 48;

/// The least space between two channel on/off controls, and between one and
/// any other tappable thing.
const double kChannelPowerGap = 8;

/// Up to this many channels, [ChannelPowerLayout.sheet] shows the chips
/// inline instead of the "Channels" control.
const int kChannelPowerInlineLimit = 2;

/// Shown when a channel did not change and the write gave no reason.
const String kChannelPowerFailedMessage =
    "Couldn't change that channel. Check your connection";

/// How a screen shows its per-channel on/off controls.
enum ChannelPowerLayout {
  /// One large chip per channel (Home).
  chips,

  /// One "Channels" control that opens a sheet of switches; chips while
  /// there are only one or two channels (Explore, pattern screens).
  sheet,
}

/// One channel as the on/off controls name it.
@immutable
class ChannelPowerTarget {
  const ChannelPowerTarget({required this.id, required this.name});

  /// The channel (bus) id the toggle call is made with.
  final int id;

  /// The name the channel bar shows for it.
  final String name;
}

/// The bar's "All Channels On" action. Completes with null when it worked,
/// else with what to tell the customer.
typedef ChannelPowerAllOn = Future<String?> Function();

/// The tap behaviour the chips and the sheet share: show the change at once,
/// make the existing call, go back if it failed.
mixin ChannelPowerToggling<T extends ConsumerStatefulWidget>
    on ConsumerState<T> {
  /// What a control shows while its own change is on the way.
  final Map<int, bool> _shown = <int, bool>{};

  /// Channels with a write in flight. A second tap waits for the first.
  final Set<int> _writing = <int>{};

  /// Which tap last set [_shown] for a channel, so an older tap finishing
  /// late does not clear a newer one.
  final Map<int, int> _tapOf = <int, int>{};
  int _taps = 0;

  /// The last read that came back with channels in it. A read that fails
  /// comes back empty; the controls keep showing this instead of vanishing
  /// at the moment a change is refused.
  Map<int, bool> _lastRead = const <int, bool>{};

  /// True while "All on" or "All off" is working.
  bool get channelPowerBulkBusy => _bulkBusy;
  bool _bulkBusy = false;

  /// Channel id to lit, as the controls should show it now. Call from
  /// `build`: it watches the live read. A channel that is not in the map has
  /// no known state and gets no control, as before.
  Map<int, bool> watchChannelPower() {
    final live = ref.watch(channelPowerStatesProvider).valueOrNull ??
        const <int, bool>{};
    if (live.isNotEmpty) _lastRead = live;
    return <int, bool>{..._lastRead, ..._shown};
  }

  /// True while [channelId]'s own change is being sent.
  bool channelPowerBusy(int channelId) => _writing.contains(channelId);

  /// Called with the customer-facing reason when a change did not land. The
  /// default shows the short error message.
  void onChannelPowerFailed(
    ScaffoldMessengerState? messenger,
    String message,
  ) {
    LuminaMessages.errorOn(messenger, message);
  }

  /// One tap on one channel's control.
  Future<void> tapChannelPower(int channelId, bool on) async {
    if (_writing.contains(channelId) || _bulkBusy) return;
    final container = ProviderScope.containerOf(context, listen: false);
    final messenger = ScaffoldMessenger.maybeOf(context);
    unawaited(HapticFeedback.lightImpact());
    final tap = _begin(<int>[channelId], on);

    final failure = await _send(container, channelId, on);
    _writing.remove(channelId);
    // The controls re-read the controller after every attempt, as before.
    container.invalidate(channelPowerStatesProvider);
    if (failure != null) {
      _end(<int>[channelId], tap);
      onChannelPowerFailed(messenger, failure);
      return;
    }
    _rebuild();
    await _reread(container);
    _end(<int>[channelId], tap);
  }

  /// "All off": the per-channel OFF, once for each channel in [litIds], in
  /// that order. Stops at the first one the controller does not take.
  Future<void> tapAllChannelsOff(List<int> litIds) async {
    if (_bulkBusy || _writing.isNotEmpty || litIds.isEmpty) return;
    final container = ProviderScope.containerOf(context, listen: false);
    final messenger = ScaffoldMessenger.maybeOf(context);
    unawaited(HapticFeedback.lightImpact());
    _bulkBusy = true;
    final tap = _begin(litIds, false);

    String? failure;
    for (final id in litIds) {
      failure = await _send(container, id, false);
      if (failure != null) break;
    }
    await _finishBulk(container, messenger, litIds, tap, failure);
  }

  /// "All on": the bar's existing action, [allOn], shown at once on [ids].
  Future<void> tapAllChannelsOn(ChannelPowerAllOn allOn, List<int> ids) async {
    if (_bulkBusy || _writing.isNotEmpty || ids.isEmpty) return;
    final container = ProviderScope.containerOf(context, listen: false);
    final messenger = ScaffoldMessenger.maybeOf(context);
    unawaited(HapticFeedback.lightImpact());
    _bulkBusy = true;
    final tap = _begin(ids, true);

    String? failure;
    try {
      failure = await allOn();
    } catch (_) {
      failure = kChannelPowerFailedMessage;
    }
    await _finishBulk(container, messenger, ids, tap, failure);
  }

  int _begin(List<int> ids, bool on) {
    final tap = ++_taps;
    setState(() {
      for (final id in ids) {
        _shown[id] = on;
        _tapOf[id] = tap;
        _writing.add(id);
      }
    });
    return tap;
  }

  void _end(List<int> ids, int tap) {
    for (final id in ids) {
      if (_tapOf[id] == tap) {
        _shown.remove(id);
        _tapOf.remove(id);
      }
    }
    _rebuild();
  }

  Future<void> _finishBulk(
    ProviderContainer container,
    ScaffoldMessengerState? messenger,
    List<int> ids,
    int tap,
    String? failure,
  ) async {
    _writing.removeAll(ids);
    container.invalidate(channelPowerStatesProvider);
    // Part of an "All off" may have landed before the one that failed, so
    // the controls wait for the fresh read either way.
    await _reread(container);
    _bulkBusy = false;
    _end(ids, tap);
    if (failure != null) onChannelPowerFailed(messenger, failure);
  }

  /// The existing per-channel call, unchanged. Null when it landed.
  Future<String?> _send(
    ProviderContainer container,
    int channelId,
    bool on,
  ) async {
    try {
      final result = await container
          .read(wledStateProvider.notifier)
          .setChannelPower(channelId, on);
      if (result.ok) return null;
      return result.message ?? kChannelPowerFailedMessage;
    } catch (_) {
      return kChannelPowerFailedMessage;
    }
  }

  Future<void> _reread(ProviderContainer container) async {
    try {
      await container.read(channelPowerStatesProvider.future);
    } catch (_) {
      // An unreadable controller leaves the last good read on screen.
    }
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }
}

/// The on/off controls for [targets], under the channel bar's selection
/// chips. Draws nothing until at least one channel's state is known.
class ChannelPowerSection extends ConsumerStatefulWidget {
  const ChannelPowerSection({
    super.key,
    required this.targets,
    required this.layout,
    required this.term,
    required this.onAllOn,
  });

  /// The channels, in the bar's order.
  final List<ChannelPowerTarget> targets;

  final ChannelPowerLayout layout;

  /// What the bar calls them: "Channels", or "Zones" once the roofline has
  /// named them.
  final String term;

  /// The bar's "All Channels On" action, for the sheet's "All on".
  final ChannelPowerAllOn onAllOn;

  @override
  ConsumerState<ChannelPowerSection> createState() =>
      _ChannelPowerSectionState();
}

class _ChannelPowerSectionState extends ConsumerState<ChannelPowerSection>
    with ChannelPowerToggling<ChannelPowerSection> {
  @override
  Widget build(BuildContext context) {
    final power = watchChannelPower();
    final known = [
      for (final t in widget.targets)
        if (power.containsKey(t.id)) t,
    ];
    if (known.isEmpty) return const SizedBox.shrink();

    final inline = widget.layout == ChannelPowerLayout.chips ||
        known.length <= kChannelPowerInlineLimit;

    if (!inline) {
      final lit = known.where((t) => power[t.id] == true).length;
      return ChannelPowerSheetButton(
        term: widget.term,
        summary: '$lit of ${known.length} on',
        onTap: () => showChannelPowerSheet(
          context,
          targets: widget.targets,
          term: widget.term,
          onAllOn: widget.onAllOn,
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        ExcludeSemantics(
          child: Text(
            'Turn on or off',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.3,
              color: Colors.white.withValues(alpha: 0.55),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: kChannelPowerGap,
          runSpacing: kChannelPowerGap,
          children: [
            for (final t in known)
              ChannelPowerChip(
                name: t.name,
                on: power[t.id]!,
                onTap: () => tapChannelPower(t.id, !power[t.id]!),
              ),
          ],
        ),
      ],
    );
  }
}

/// One channel's on/off chip: the name, and its state as colour, icon and
/// the word "On" or "Off". The whole chip is the tap target.
class ChannelPowerChip extends StatelessWidget {
  const ChannelPowerChip({
    super.key,
    required this.name,
    required this.on,
    required this.onTap,
  });

  final String name;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = on ? NexGenPalette.cyan : Colors.white.withValues(alpha: 0.55);
    final radius = BorderRadius.circular(kChannelPowerMinTarget / 2);
    return Semantics(
      container: true,
      button: true,
      label: name,
      value: on ? 'On' : 'Off',
      hint: on ? 'Turns this channel off' : 'Turns this channel on',
      onTap: onTap,
      child: ExcludeSemantics(
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            borderRadius: radius,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              constraints: const BoxConstraints(
                minWidth: kChannelPowerMinTarget,
                minHeight: kChannelPowerMinTarget,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: on
                    ? NexGenPalette.cyan.withValues(alpha: 0.16)
                    : Colors.transparent,
                borderRadius: radius,
                border: Border.all(
                  color: on
                      ? NexGenPalette.cyan
                      : Colors.white.withValues(alpha: 0.28),
                  width: on ? 1.5 : 1.0,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.power_settings_new, size: 20, color: accent),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: on ? Colors.white : Colors.white70,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    on ? 'On' : 'Off',
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: accent,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The single "Channels" control: full width, at least 48 px tall, opens the
/// sheet of switches.
class ChannelPowerSheetButton extends StatelessWidget {
  const ChannelPowerSheetButton({
    super.key,
    required this.term,
    required this.summary,
    required this.onTap,
  });

  final String term;

  /// For example "2 of 3 on".
  final String summary;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(12);
    return Semantics(
      container: true,
      button: true,
      label: '$term, $summary',
      hint: 'Opens the on and off switches',
      onTap: onTap,
      child: ExcludeSemantics(
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            borderRadius: radius,
            child: Container(
              constraints:
                  const BoxConstraints(minHeight: kChannelPowerMinTarget),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.06),
                borderRadius: radius,
                border:
                    Border.all(color: Colors.white.withValues(alpha: 0.28)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.toggle_on_outlined,
                      size: 22, color: NexGenPalette.cyan),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      term,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    summary,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 13,
                      color: Colors.white.withValues(alpha: 0.7),
                    ),
                  ),
                  const SizedBox(width: 4),
                  const Icon(Icons.chevron_right,
                      size: 20, color: Colors.white54),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Opens the sheet of per-channel switches for [targets].
Future<void> showChannelPowerSheet(
  BuildContext context, {
  required List<ChannelPowerTarget> targets,
  required String term,
  required ChannelPowerAllOn onAllOn,
}) {
  return showDockSafeModalBottomSheet<void>(
    context: context,
    backgroundColor: NexGenPalette.gunmetal90,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
    ),
    builder: (_) =>
        ChannelPowerSheet(targets: targets, term: term, onAllOn: onAllOn),
  );
}

/// The sheet: one switch row per channel, then "All off" and "All on".
class ChannelPowerSheet extends ConsumerStatefulWidget {
  const ChannelPowerSheet({
    super.key,
    required this.targets,
    required this.term,
    required this.onAllOn,
  });

  final List<ChannelPowerTarget> targets;
  final String term;
  final ChannelPowerAllOn onAllOn;

  @override
  ConsumerState<ChannelPowerSheet> createState() => _ChannelPowerSheetState();
}

class _ChannelPowerSheetState extends ConsumerState<ChannelPowerSheet>
    with ChannelPowerToggling<ChannelPowerSheet> {
  /// The last refusal, shown in the sheet itself: the app's message bar is
  /// underneath an open sheet.
  String? _failure;

  @override
  void onChannelPowerFailed(
    ScaffoldMessengerState? messenger,
    String message,
  ) {
    super.onChannelPowerFailed(messenger, message);
    if (mounted) setState(() => _failure = message);
  }

  void _clearFailure() {
    if (_failure != null) setState(() => _failure = null);
  }

  @override
  Widget build(BuildContext context) {
    final power = watchChannelPower();
    final known = [
      for (final t in widget.targets)
        if (power.containsKey(t.id)) t,
    ];
    final litIds = [
      for (final t in known)
        if (power[t.id] == true) t.id,
    ];
    final allIds = [for (final t in known) t.id];
    final busy = channelPowerBulkBusy;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.25),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Semantics(
            header: true,
            child: Text(
              widget.term,
              style: const TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (known.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                "Can't read your lights right now.",
                style: TextStyle(color: Colors.white.withValues(alpha: 0.7)),
              ),
            ),
          for (final t in known) ...[
            ChannelPowerSwitchRow(
              name: t.name,
              on: power[t.id]!,
              onChanged: busy
                  ? null
                  : (on) {
                      _clearFailure();
                      tapChannelPower(t.id, on);
                    },
            ),
            const SizedBox(height: kChannelPowerGap),
          ],
          if (_failure != null)
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 4),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  _failure!,
                  style: TextStyle(
                    fontSize: 13,
                    color: Colors.orange.shade300,
                  ),
                ),
              ),
            ),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(kChannelPowerMinTarget, 52),
                    foregroundColor: Colors.white,
                    side: BorderSide(
                      color: Colors.white.withValues(alpha: 0.35),
                    ),
                  ),
                  onPressed: busy || litIds.isEmpty
                      ? null
                      : () {
                          _clearFailure();
                          tapAllChannelsOff(litIds);
                        },
                  child: const Text('All off'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(kChannelPowerMinTarget, 52),
                    backgroundColor: NexGenPalette.cyan,
                    foregroundColor: Colors.black,
                  ),
                  onPressed: busy || allIds.isEmpty
                      ? null
                      : () {
                          _clearFailure();
                          tapAllChannelsOn(widget.onAllOn, allIds);
                        },
                  child: const Text('All on'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// One channel's row in the sheet. The whole row is the tap target, not
/// just the switch.
class ChannelPowerSwitchRow extends StatelessWidget {
  const ChannelPowerSwitchRow({
    super.key,
    required this.name,
    required this.on,
    required this.onChanged,
  });

  final String name;
  final bool on;

  /// Null while "All on" or "All off" is working.
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(12);
    final onChanged = this.onChanged;
    return MergeSemantics(
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onChanged == null ? null : () => onChanged(!on),
          borderRadius: radius,
          child: Container(
            constraints: const BoxConstraints(minHeight: 56),
            padding: const EdgeInsets.only(left: 14, right: 6),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: on ? 0.08 : 0.04),
              borderRadius: radius,
              border: Border.all(
                color: on
                    ? NexGenPalette.cyan.withValues(alpha: 0.55)
                    : Colors.white.withValues(alpha: 0.16),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      name,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                // The switch itself says on or off to a screen reader.
                ExcludeSemantics(
                  child: Text(
                    on ? 'On' : 'Off',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: on
                          ? NexGenPalette.cyan
                          : Colors.white.withValues(alpha: 0.55),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Switch(
                  value: on,
                  onChanged: onChanged,
                  activeThumbColor: Colors.black,
                  activeTrackColor: NexGenPalette.cyan,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
