// lib/features/schedule/my_schedule_page.dart
//
// My Schedule screen — rebuilt with:
//   • Day Hero card as the primary view (selected-day full detail)
//   • 7-day week strip (always visible, large cells with color/pattern/times)
//   • Calendar zoom views: 1 Mo / 3 Mo / 6 Mo / Full Year
//   • Lumina AI wired to calendarScheduleProvider — changes now actually apply
//   • Pending changes preview with Apply / Discard before committing

import 'package:nexgen_command/branding.dart';
import 'package:nexgen_command/features/wled/wled_effects_catalog.dart';
import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nexgen_command/features/schedule/calendar_entry.dart';
import 'package:nexgen_command/features/schedule/calendar_entry_editor.dart';
import 'package:nexgen_command/features/schedule/calendar_entry_set.dart';
import 'package:nexgen_command/features/schedule/day_timeline.dart';
import 'package:nexgen_command/features/schedule/day_timeline_providers.dart';
import 'package:nexgen_command/features/game_day/served_game_day.dart'
    show gameDayRunTagProvider;
import 'package:nexgen_command/features/schedule/widgets/ladder_repair_banner.dart';
import 'package:nexgen_command/features/schedule/widgets/schedule_sync_status_row.dart';
import 'package:nexgen_command/features/schedule/widgets/channel_scope_picker.dart';
import 'package:nexgen_command/features/schedule/widgets/timer_slot_meter.dart';
import 'package:nexgen_command/features/schedule/timer_table.dart'
    show sunScheduleSaveRefusal;
import 'package:nexgen_command/features/schedule/sunrise_off_service.dart'
    show sunriseOffEnabledProvider;
import 'package:nexgen_command/features/schedule/widgets/timeline_row.dart';
import 'package:nexgen_command/features/schedule/calendar_providers.dart';
import 'package:nexgen_command/features/schedule/dated_overwrite_dialog.dart';
import 'package:nexgen_command/features/schedule/eviction_picker_dialog.dart';
import 'package:nexgen_command/features/schedule/eviction_request.dart';
import 'package:nexgen_command/features/schedule/schedule_conflict_dialog.dart';
import 'package:nexgen_command/features/schedule/schedule_models.dart';
import 'package:nexgen_command/features/schedule/schedule_overload_banner.dart';
import 'package:nexgen_command/features/schedule/schedule_providers.dart';
import 'package:nexgen_command/features/schedule/schedule_sync.dart';
import 'package:nexgen_command/features/schedule/dated_entry_compose.dart';
import 'package:nexgen_command/features/schedule/design_api_preset.dart';
import 'package:nexgen_command/features/design/per_pixel_payload_guard.dart'
    show payloadCarriesPerPixel;
import 'package:nexgen_command/features/schedule/widgets/dated_schedule_controls.dart';
import 'package:nexgen_command/features/wled/cloud_relay_repository.dart'
    show repoCanWriteCfg;
import 'package:nexgen_command/features/wled/wled_providers.dart';
import 'package:nexgen_command/features/site/user_profile_providers.dart';
import 'package:nexgen_command/features/autopilot/autopilot_providers.dart';
import 'package:nexgen_command/features/feature_visibility.dart';
import 'package:nexgen_command/features/autopilot/autopilot_suggestions_card.dart';
import 'package:nexgen_command/features/wled/clock_health.dart';
import 'package:nexgen_command/features/wled/clock_health_providers.dart';
import 'package:nexgen_command/features/wled/clock_health_ui.dart';
import 'package:nexgen_command/features/wled/colorway_effect_selector.dart'
    show LibraryDesignSelection;
import 'package:nexgen_command/features/wled/pattern_theme_selection.dart'
    show LibraryBrowserScreen;
import 'package:nexgen_command/features/audio/services/audio_capability_detector.dart';
import 'package:nexgen_command/features/discovery/device_discovery.dart';
import 'package:nexgen_command/features/schedule/sun_time_provider.dart';
import 'package:nexgen_command/features/ai/light_effect_animator.dart';
import 'package:nexgen_command/features/ai/pixel_strip_preview.dart';
import 'package:nexgen_command/features/schedule/solar_scheduling_feature_flag.dart';
import 'package:nexgen_command/theme.dart';
import 'package:nexgen_command/features/schedule/cfg_payload_builder.dart'
    show offFallsNextDay;
import 'package:nexgen_command/utils/time_format.dart';
import 'package:nexgen_command/widgets/glass_app_bar.dart';
import 'package:nexgen_command/widgets/schedule_type_badge.dart';
import 'package:nexgen_command/widgets/section_header.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;

// ─── Constants ────────────────────────────────────────────────────────────────

const _kMonthNames = [
  '', 'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
];
const _kMonthShort = [
  '', 'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];
const _kDayFull  = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
const _kDayShort = ['S', 'M', 'T', 'W', 'T', 'F', 'S'];

// ─── Helpers ──────────────────────────────────────────────────────────────────

String _fmt(DateTime d) => calendarDateKey(d);
DateTime _startOfWeek(DateTime d) =>
    DateTime(d.year, d.month, d.day).subtract(Duration(days: d.weekday % 7));

// Weekday filtering + the enabled/evicted filters now live in
// `day_timeline.dart` (`scheduleAppliesToWeekday`, applied inside
// `resolveDayTimeline`) so every surface shares ONE definition. The local
// `_itemsForWeekday` that used to live here, and the Tonight card's separate
// inline copy of the same weekday map, are both gone.

// ─── Root Page ────────────────────────────────────────────────────────────────

class MySchedulePage extends ConsumerStatefulWidget {
  const MySchedulePage({super.key});

  @override
  ConsumerState<MySchedulePage> createState() => _MySchedulePageState();
}

class _MySchedulePageState extends ConsumerState<MySchedulePage> {
  late DateTime _weekStart;
  late DateTime _calStart; // first day of the calendar zoom range

  // Last successful schedule sync timestamp — drives the "Synced Xm ago"
  // label on the AppBar Sync button so users can tell at a glance whether
  // a recent edit landed on the controller. Updated by manual Sync taps;
  // background auto-syncs (driven by SchedulesNotifier) refresh
  // lastScheduleSyncResultProvider, which _SyncStatusRow surfaces below.
  DateTime? _lastSyncTime;

  // BUG-CLOCK-1: dismissal is mount-scoped so the controller clock-health
  // banner reappears the next time this screen opens (dismissible-but-recurring).
  bool _clockBannerDismissed = false;

  @override
  void initState() {
    super.initState();
    final today = DateTime.now();
    _weekStart = _startOfWeek(today);
    _calStart = DateTime(today.year, today.month, 1);
    // Refresh controller clock health on screen open (cached, no polling loop).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.invalidate(clockHealthProvider);
    });
  }

  // ── View mode toggle ──

  void _setViewMode(String mode) {
    ref.read(calendarViewModeProvider.notifier).state = mode;
    if (mode == 'week') {
      setState(() => _weekStart = _startOfWeek(DateTime.now()));
    } else {
      final t = DateTime.now();
      setState(() => _calStart = DateTime(t.year, t.month, 1));
    }
  }

  void _shiftWeek(int dir) =>
      setState(() => _weekStart = _weekStart.add(Duration(days: dir * 7)));

  void _shiftCal(int dir) {
    final steps = {'month': 1, '3month': 3, '6month': 6, 'year': 12};
    final mode = ref.read(calendarViewModeProvider);
    setState(() {
      _calStart = DateTime(
        _calStart.year,
        _calStart.month + dir * (steps[mode] ?? 1),
        1,
      );
    });
  }

  void _goToday() {
    final t = DateTime.now();
    ref.read(selectedCalendarDateProvider.notifier).state = _fmt(t);
    setState(() {
      _weekStart = _startOfWeek(t);
      _calStart = DateTime(t.year, t.month, 1);
    });
  }

  // Auto-sync now lives in SchedulesNotifier — every mutation method
  // triggers a debounced WLED push, so this widget-scoped listener is
  // no longer needed. The manual Sync button below remains for
  // user-driven re-sync.

  String _formatSyncAge(DateTime t) {
    final diff = DateTime.now().difference(t);
    if (diff.inSeconds < 60) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }

  // ── Week range label ──
  String get _weekLabel {
    final end = _weekStart.add(const Duration(days: 6));
    final sm = _kMonthShort[_weekStart.month];
    final em = _kMonthShort[end.month];
    final sameMonth = _weekStart.month == end.month;
    return sameMonth
        ? '$sm ${_weekStart.day} – ${end.day}, ${end.year}'
        : '$sm ${_weekStart.day} – $em ${end.day}, ${end.year}';
  }

  // ── Calendar zoom range label ──
  String get _calLabel {
    final mode = ref.read(calendarViewModeProvider);
    if (mode == 'year') return '${_calStart.year}';
    final steps = {'month': 1, '3month': 3, '6month': 6}[mode] ?? 1;
    final end = DateTime(_calStart.year, _calStart.month + steps - 1, 1);
    if (steps == 1) return '${_kMonthNames[_calStart.month]} ${_calStart.year}';
    return '${_kMonthShort[_calStart.month]} – ${_kMonthShort[end.month]} ${end.year}';
  }

  @override
  Widget build(BuildContext context) {
    final schedules  = ref.watch(schedulesProvider);
    final viewMode   = ref.watch(calendarViewModeProvider);
    final selectedKey= ref.watch(selectedCalendarDateProvider);
    final calEntries = ref.watch(calendarScheduleProvider);
    final pending    = ref.watch(pendingCalendarProvider);

    // Item #61 Workstream B — Option-C eviction picker bridge.
    // CalendarScheduleNotifier.applyEntries pushes an EvictionRequest
    // here when an incoming entry has no free WLED slot. We show the
    // picker, complete the request's completer with the user's pick
    // (or null), and clear the provider so subsequent requests fire.
    ref.listen<EvictionRequest?>(pendingEvictionRequestProvider,
        (previous, next) async {
      if (next == null) return;
      if (next.completer.isCompleted) return;
      // #166: captured before the dialog — this page can be torn down while
      // it is open (a Game Day enable fills the slots and fires this from
      // another tab), and the page's `ref` then throws.
      final pendingCtl = ref.read(pendingEvictionRequestProvider.notifier);
      ScheduleItem? choice;
      try {
        choice = await showEvictionPicker(
          context: context,
          incomingEntry: next.entry,
          leaseUntil: next.leaseUntil,
        );
      } catch (e) {
        debugPrint('EvictionPicker: dialog threw — $e');
        choice = null;
      }
      if (!next.completer.isCompleted) {
        next.completer.complete(choice);
      }
      // Clear after resolving so subsequent noFreeSlots requests can
      // re-trigger the listener.
      if (pendingCtl.state == next) pendingCtl.state = null;
    });

    // Auto-sync now lives in SchedulesNotifier — every mutation triggers
    // a debounced WLED push from the notifier, regardless of which screen
    // is mounted. The manual Sync button below remains as the user's
    // escape hatch for forcing an immediate re-push.

    final userAsync  = ref.watch(currentUserProfileProvider);
    final user       = userAsync.maybeWhen(data: (u) => u, orElse: () => null);
    final hasCoords  = user?.latitude != null && user?.longitude != null;
    final sunAsync   = hasCoords
        ? ref.watch(sunTimeProvider((lat: user!.latitude!, lon: user.longitude!)))
        : const AsyncValue.data(null);

    return Scaffold(
      appBar: GlassAppBar(
        title: const Text('My Schedule'),
        bottom: PreferredSize(
          preferredSize: Size.fromHeight(_ViewModeBar.heightFor(context)),
          child: _ViewModeBar(
            current: viewMode,
            onSelect: _setViewMode,
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: () async {
              // Route through SchedulesNotifier so the manual sync uses
              // the same path as the debounced auto-sync — bypassing the
              // debounce for an immediate /json/cfg push.
              final result = await ref
                  .read(schedulesProvider.notifier)
                  .runSyncNow();
              if (!context.mounted) return;
              final messenger = ScaffoldMessenger.of(context);
              if (result.verifying || result.queuedBehindInFlight) {
                // A sync is already in flight (verifying through the controller
                // stall) and this re-press was QUEUED behind it (+126 (e)) — it
                // runs by itself when the lock clears, so do NOT start a second
                // cfg write. Reassure, don't alarm; the in-flight one owns the
                // status row.
                messenger.showSnackBar(SnackBar(
                  content: Text(result.summaryMessage),
                  backgroundColor: NexGenPalette.cyan.withValues(alpha: 0.9),
                  duration: const Duration(seconds: 3),
                ));
              } else if (result.deferredOffLan) {
                // Off-LAN: the schedule saved fine, it just can't reach the
                // controller's timer table from here. Informational, not red.
                messenger.showSnackBar(SnackBar(
                  content: Text(result.summaryMessage),
                  backgroundColor: NexGenPalette.cyan.withValues(alpha: 0.9),
                  duration: const Duration(seconds: 4),
                ));
                if (mounted) setState(() => _lastSyncTime = DateTime.now());
              } else if (result.deferredLeaseLedger) {
                // P0-9 (part a): refused because the lease ledger was cold —
                // writing would have wiped live lease timers. Nothing broke and
                // a retry is armed, so this must NOT fall through to the red
                // failure branch below. Informational, matching off-LAN.
                messenger.showSnackBar(SnackBar(
                  content: Text(result.summaryMessage),
                  backgroundColor: NexGenPalette.cyan.withValues(alpha: 0.9),
                  duration: const Duration(seconds: 3),
                ));
              } else if (!result.success) {
                // A failure can ALSO carry per-schedule warnings — the all-stub
                // clobber guard returns success:false plus the reasons every
                // schedule was refused. This branch short-circuits the warning
                // branch below, so surface the details here too or the only
                // actionable text is lost.
                final warnings = result.presetErrors;
                messenger.showSnackBar(SnackBar(
                  content: Text(result.error ?? 'Schedule sync failed'),
                  backgroundColor: Colors.red.shade700,
                  duration: Duration(seconds: warnings.isEmpty ? 4 : 6),
                  action: warnings.isEmpty
                      ? null
                      : SnackBarAction(
                          label: 'Details',
                          textColor: Colors.white,
                          onPressed: () {
                            if (!context.mounted) return;
                            showScheduleWarningsDialog(context, warnings);
                          },
                        ),
                ));
              } else if (result.hasPresetErrors) {
                // Render the ACTUAL warning text, not a count. Every
                // presetErrors message in the sync path is composed with the
                // schedule name and an actionable remedy ("uses sunrise/sunset
                // timing … please set a specific time"), and all of it was
                // previously discarded here — customers saw only "saved with
                // warnings" and could not tell WHICH schedule failed or why.
                // First message inline (a SnackBar can't readably hold N);
                // the rest behind a "Details" action.
                final warnings = result.presetErrors;
                messenger.showSnackBar(SnackBar(
                  content: Text(
                    warnings.length == 1
                        ? warnings.first
                        : '${warnings.first}\n+${warnings.length - 1} more',
                  ),
                  backgroundColor: Colors.orange.shade700,
                  duration: const Duration(seconds: 6),
                  action: SnackBarAction(
                    label: 'Details',
                    textColor: Colors.white,
                    onPressed: () {
                      if (!context.mounted) return;
                      showScheduleWarningsDialog(context, warnings);
                    },
                  ),
                ));
                if (mounted) setState(() => _lastSyncTime = DateTime.now());
              } else {
                messenger.showSnackBar(SnackBar(
                  content: const Text('Schedules synced to controller'),
                  backgroundColor: Colors.green.shade700,
                  duration: const Duration(seconds: 2),
                ));
                if (mounted) setState(() => _lastSyncTime = DateTime.now());
              }
            },
            icon: const Icon(Icons.cloud_upload_rounded, size: 18, color: Colors.white),
            label: Text(
              _lastSyncTime == null
                  ? 'Sync'
                  : 'Synced ${_formatSyncAge(_lastSyncTime!)}',
            ),
          ),
        ],
      ),

      body: Column(
        children: [
          // ── Pending changes banner ──────────────────────────────────────
          if (pending != null)
            _PendingChangesBanner(pending: pending),

          // ── Last sync status ────────────────────────────────────────────
          // +126 (c): the persisted, homeowner-worded outcome with Retry
          // (survives a restart), then the session detail row below it for
          // the interim "verifying" state and per-schedule warnings.
          const ScheduleSyncStatusRow(),
          const _SyncStatusRow(),

          // ── +114: what the on-connect ladder repair did (renders nothing
          // unless a repair wrote and the customer has not dismissed it) ────
          const LadderRepairBanner(),

          // ── Schedule overload warning ──────────────────────────────────
          const ScheduleOverloadBanner(),

          // ── Controller clock health (BUG-CLOCK-1) ──────────────────────
          // LOCATION_UNSET only surfaces when the user actually has solar
          // (sunrise/sunset) schedules — a location-less controller is
          // harmless until a solar timer depends on it.
          ClockHealthBanner(
            solarRelevant: schedules.any((s) =>
                isSolarTimeLabel(s.timeLabel) ||
                isSolarTimeLabel(s.offTimeLabel)),
            dismissed: _clockBannerDismissed,
            onDismiss: () => setState(() => _clockBannerDismissed = true),
          ),

          // ── Main scroll area ────────────────────────────────────────────
          // Bottom padding is intentionally small here — the manual
          // _GenerateThisWeekButton sits below this Expanded and provides its
          // own SafeArea + nav-bar offset.
          Expanded(
            child: ListView(
              // Build 119: with the generate button hidden nothing below this
              // list reserves the dock, so the list pads for it itself.
              // 137: navBarPlusFabHeight, not navBarTotalHeight. This Scaffold
              // has the "+" FloatingActionButton, which the Scaffold lifts
              // above the shell-injected dock inset; padding only to the dock
              // left the FAB over the last schedule card's Edit / Delete /
              // enable switch (the Edit Profile bug, see navBarPlusFabHeight
              // in app_colors.dart).
              padding: EdgeInsets.fromLTRB(
                  14,
                  16,
                  14,
                  kWeeklyScheduleGenerationVisible
                      ? 16
                      : navBarPlusFabHeight(context)),
              children: [
                // ── Lumina AI card (with fixed schedule creation) ──
                const _LuminaAICard(),
                const SizedBox(height: 14),

                // ── Autopilot suggestions ──
                if (kAutopilotVisible) ...[
                  const AutopilotSuggestionsCard(),
                  const SizedBox(height: 14),
                ],

                // ── Day Hero: selected-day full detail ──
                _DayHeroCard(
                  dateKey: selectedKey,
                  datedEntries: calEntries.forDate(selectedKey),
                  scheduleItems: schedules,
                  sunAsync: sunAsync,
                ),
                const SizedBox(height: 14),

                // ── Week strip (always visible) ──
                _WeekStripSection(
                  weekStart: _weekStart,
                  selectedKey: selectedKey,
                  calEntries: calEntries,
                  scheduleItems: schedules,
                  pendingEntries: {for (final c in pending?.changes ?? <CalendarEntry>[]) c.dateKey: c},
                  // B2: selection AND inspection on the SAME tap. The week
                  // strip is a browsing control, so selection is kept (the day
                  // hero below follows it); the sheet is additive.
                  onDayTap: (k) {
                    ref.read(selectedCalendarDateProvider.notifier).state = k;
                    showDayDetailSheet(context, ref, k);
                  },
                  onPrevWeek: () => _shiftWeek(-1),
                  onNextWeek: () => _shiftWeek(1),
                  onToday: _goToday,
                  weekLabel: _weekLabel,
                ),

                // ── Calendar zoom view (month / 3mo / 6mo / year) ──
                if (viewMode != 'week') ...[
                  const SizedBox(height: 14),
                  _ZoomedCalendarSection(
                    viewMode: viewMode,
                    calStart: _calStart,
                    selectedKey: selectedKey,
                    calEntries: calEntries,
                    pendingEntries: {for (final c in pending?.changes ?? <CalendarEntry>[]) c.dateKey: c},
                    onDayTap: (k) {
                      ref.read(selectedCalendarDateProvider.notifier).state = k;
                      showDayDetailSheet(context, ref, k);
                    },
                    onPrev: () => _shiftCal(-1),
                    onNext: () => _shiftCal(1),
                    rangeLabel: _calLabel,
                  ),
                ],

                // ── All recurring schedules list (or empty state) ──
                if (schedules.isNotEmpty) ...[
                  const SizedBox(height: 24),
                  Row(children: [
                    Expanded(
                      child: MajorSectionHeader(
                        title: 'Recurring Schedules',
                        subtitle: '${schedules.length} total',
                        icon: Icons.repeat_rounded,
                        iconColor: NexGenPalette.cyan,
                        padding: EdgeInsets.zero,
                      ),
                    ),
                    if (schedules.length > 5)
                      TextButton.icon(
                        onPressed: () async {
                          final ok = await showDialog<bool>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                              backgroundColor: NexGenPalette.gunmetal90,
                              title: const Text('Clear All Schedules?'),
                              content: Text(
                                  'Delete all ${schedules.length} schedules? Cannot be undone.'),
                              actions: [
                                TextButton(
                                    onPressed: () => Navigator.of(ctx).pop(false),
                                    child: const Text('Cancel')),
                                FilledButton(
                                    onPressed: () => Navigator.of(ctx).pop(true),
                                    style: FilledButton.styleFrom(
                                        backgroundColor: Colors.red.shade700),
                                    child: const Text('Clear All')),
                              ],
                            ),
                          );
                          if (ok == true) {
                            ref.read(schedulesProvider.notifier).replaceAll([]);
                          }
                        },
                        icon: Icon(Icons.delete_sweep_rounded,
                            size: 18, color: Colors.red.shade400),
                        label: Text('Clear All',
                            style: TextStyle(
                                color: Colors.red.shade400, fontSize: 12)),
                      ),
                  ]),
                  const SizedBox(height: 8),
                  ...schedules.map((s) => Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _ScheduleCard(item: s),
                      )),
                ] else ...[
                  const SizedBox(height: 24),
                  if (ref.watch(autopilotEnabledProvider))
                    const _AutopilotGeneratingState()
                  else
                    const _AutopilotOffInvitation(),
                ],
              ],
            ),
          ),

          // ── Manual generate button ──────────────────────────────────────
          // Sits above the bottom nav so it's always reachable. Tapping it
          // forces a fresh schedule generation regardless of the weekly
          // refresh gate. Hidden in build 119 (see feature_visibility.dart).
          if (kWeeklyScheduleGenerationVisible) const _GenerateThisWeekButton(),
        ],
      ),

      // No manual lift: the shell injects the dock height into
      // MediaQuery.viewPadding, and Scaffold places its FAB above that.
      floatingActionButton: FloatingActionButton(
        backgroundColor: NexGenPalette.cyan,
        foregroundColor: Colors.black,
        onPressed: () => showScheduleEditor(context, ref),
        child: const Icon(CupertinoIcons.add),
      ),
    );
  }
}

// ─── View Mode Bar ─────────────────────────────────────────────────────────────

class _ViewModeBar extends StatelessWidget {
  final String current;
  final ValueChanged<String> onSelect;
  const _ViewModeBar({required this.current, required this.onSelect});

  @override
  Widget build(BuildContext context) {
    const modes = [
      ('week', 'Week'), ('month', '1 Mo'), ('3month', '3 Mo'),
      ('6month', '6 Mo'), ('year', 'Year'),
    ];
    // +120 large-text slice: the five chips sit in the app bar's fixed
    // bottom slot. They centre when they fit and scroll sideways when they
    // do not (320 pt, or Larger Text), instead of overflowing; the slot's
    // height follows the text scale (see heightFor).
    return SizedBox(
      height: heightFor(context),
      child: Center(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: modes.map((entry) {
          final (mode, label) = entry;
          final selected = mode == current;
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 3),
            child: GestureDetector(
              onTap: () => onSelect(mode),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
                decoration: BoxDecoration(
                  color: selected
                      ? NexGenPalette.cyan.withValues(alpha: 0.18)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: selected
                        ? NexGenPalette.cyan
                        : NexGenPalette.line,
                  ),
                ),
                child: Text(
                  label,
                  style: TextStyle(
                    color: selected ? NexGenPalette.cyan : NexGenPalette.textMedium,
                    fontSize: 11,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
            ),
          );
        }).toList(),
          ),
        ),
      ),
    );
  }

  /// The app-bar bottom slot was a fixed 44 pt; the chip row is 11 pt text
  /// plus 10 pt of padding and the bar's own 12 pt, so at 2.0x it needs
  /// about 68 pt. Linear in the text scale, never below today's 44.
  static double heightFor(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(10) / 10;
    return 44 + 24 * (scale - 1).clamp(0.0, 1.0);
  }
}

// ─── Pending Changes Banner ───────────────────────────────────────────────────

class _PendingChangesBanner extends ConsumerWidget {
  final PendingCalendarChanges pending;
  const _PendingChangesBanner({required this.pending});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = pending.changes.length;
    final firstNames = pending.changes
        .take(2)
        .map((e) => e.patternName)
        .join(', ');
    final summary = count <= 2
        ? firstNames
        : '$firstNames +${count - 2} more';

    return GestureDetector(
      onTap: () => _showPendingPreviewSheet(context, ref, pending),
      child: Container(
        decoration: BoxDecoration(
          color: NexGenPalette.amber.withValues(alpha: 0.10),
          border: Border(
            bottom: BorderSide(
                color: NexGenPalette.amber.withValues(alpha: 0.3)),
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            Icon(Icons.auto_awesome,
                color: NexGenPalette.amber, size: 18),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$count design${count == 1 ? '' : 's'} across $count night${count == 1 ? '' : 's'}',
                    style: TextStyle(
                      color: NexGenPalette.amber,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    summary,
                    style: TextStyle(
                      color: NexGenPalette.textMedium,
                      fontSize: 11,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(
                  horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: NexGenPalette.amber.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                    color: NexGenPalette.amber.withValues(alpha: 0.4)),
              ),
              child: Text(
                'Review',
                style: TextStyle(
                  color: NexGenPalette.amber,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(width: 6),
            GestureDetector(
              onTap: () =>
                  ref.read(pendingCalendarProvider.notifier).state = null,
              child: Icon(Icons.close,
                  color: NexGenPalette.textMedium.withValues(alpha: 0.6),
                  size: 18),
            ),
          ],
        ),
      ),
    );
  }
}

// ─── Pending Preview Bottom Sheet ─────────────────────────────────────────────

/// Shows a preview bottom sheet summarizing Lumina's proposed changes.
/// "Lumina wants to schedule X designs across Y nights."
/// Previews the first 3 entries, then Confirm or Cancel.
Future<void> _showPendingPreviewSheet(
  BuildContext context,
  WidgetRef ref,
  PendingCalendarChanges pending,
) async {
  final result = await showModalBottomSheet<bool>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (_) => _PendingPreviewSheet(pending: pending),
  );

  if (result == true) {
    // Confirm — check for recurring schedule conflicts, then apply
    final conflicts = ref
        .read(calendarScheduleProvider.notifier)
        .checkConflictsForEntries(pending.changes);
    ConflictResolution? resolution;
    if (conflicts.hasConflicts && context.mounted) {
      resolution =
          await showScheduleConflictDialog(context, conflicts);
      if (resolution == ConflictResolution.cancel) return;
    }

    final notifier = ref.read(calendarScheduleProvider.notifier);
    var changes = pending.changes;
    final skipped = <String>[];

    // A3 — a pending batch can replace user-authored dated entries. Ask first.
    var overwriteAck = false;
    if (pending.recurringIntent == null) {
      // +112 Policy B — a Game Day holds its night: skip those dates, name
      // them, and never displace the Game Day timer.
      final refusals =
          gameDayRefusals(ref.read(calendarScheduleProvider), changes);
      if (refusals.isNotEmpty) {
        final held = refusals.map((r) => r.dateKey).toSet();
        for (final r in refusals) {
          final d = DateTime.tryParse(r.dateKey);
          skipped.add('Skipped ${d == null ? r.dateKey : formatDatedDate(d)} '
              '— ${gameDayHoldsNightMessage(r.team)}');
        }
        changes = changes.where((c) => !held.contains(c.dateKey)).toList();
      }
      if (changes.isEmpty) {
        ref.read(pendingCalendarProvider.notifier).state = null;
        if (!context.mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Nothing saved. ${skipped.join(' ')}'),
          duration: const Duration(seconds: 5),
        ));
        return;
      }
      final overwrites = notifier.findDatedOverwrites(changes);
      if (overwrites.isNotEmpty) {
        if (!context.mounted) return;
        final choice = await showDatedOverwriteDialog(context, overwrites);
        if (choice == DatedOverwriteChoice.cancel) return;
        overwriteAck = true;
      }
    }

    // +112 — pool-full is REPORTED (drop), never the eviction picker from
    // here: the batch can be a week of nights and the picker speaks of one.
    final outcome = await notifier.applyEntriesDetailed(
      changes,
      resolution: resolution,
      recurringIntent: pending.recurringIntent,
      overwriteAcknowledged: overwriteAck,
      noFreeSlots: NoFreeSlotsPolicy.drop,
    );
    final ok = outcome.ok;
    if (changes.isNotEmpty) {
      ref.read(selectedCalendarDateProvider.notifier).state =
          changes.first.dateKey;
    }
    ref.read(pendingCalendarProvider.notifier).state = null;
    if (!context.mounted) return;
    final String savedText;
    if (!ok) {
      savedText = outcome.message ??
          'Schedule could not be saved. Please try again.';
    } else if (pending.recurringIntent != null) {
      savedText = 'Schedule saved — '
          '${recurrenceCopy(pending.recurringIntent!.repeatDays.toList())}';
    } else {
      final landed = changes.length - outcome.dropped.length;
      savedText = landed == 1
          ? 'Saved for ${formatDatedDate(DateTime.parse(changes.first.dateKey))}'
          : 'Saved $landed nights';
    }
    final unfitted = outcome.dropped.length;
    final extra = <String>[
      ...skipped,
      if (unfitted > 0)
        "Couldn't fit $unfitted ${unfitted == 1 ? 'night' : 'nights'} — your "
            'schedule is full. Free a slot in My Schedule and try again.',
    ];
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: Duration(seconds: extra.isEmpty ? 2 : 6),
        content: Text(extra.isEmpty
            ? savedText
            : '$savedText. ${extra.join(' ')}'),
      ),
    );
  }
  // null or false → user cancelled, keep pending state for banner
}

/// Compact status strip shown beneath the AppBar reflecting the most
/// recent schedule sync attempt. Renders nothing until the user has
/// triggered at least one sync this session.
/// Shows the full list of sync warnings (`ScheduleSyncResult.presetErrors`).
///
/// These messages are composed with the schedule name and an actionable remedy
/// at every refuse point in `schedule_sync.dart` (solar-not-enabled, dow:0,
/// dead macro, slots full, sunrise-off conflict, solar slot contention). They
/// used to be reduced to a count at both display sites, so the user was told
/// "1 warning" and never which schedule stopped working or what to do about it.
/// A dialog is the only treatment that stays readable for N messages.
void showScheduleWarningsDialog(BuildContext context, List<String> warnings) {
  if (warnings.isEmpty) return;
  showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: NexGenPalette.gunmetal,
      title: Row(children: [
        Icon(Icons.warning_amber_rounded, color: Colors.orange.shade400, size: 20),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            warnings.length == 1
                ? 'Schedule warning'
                : '${warnings.length} schedule warnings',
            style: const TextStyle(color: NexGenPalette.textHigh, fontSize: 17),
          ),
        ),
      ]),
      content: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final w in warnings)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 6, right: 8),
                      child: Icon(Icons.circle,
                          size: 5, color: Colors.orange.shade400),
                    ),
                    Expanded(
                      child: Text(
                        w,
                        style: const TextStyle(
                            color: NexGenPalette.textHigh,
                            fontSize: 13,
                            height: 1.35),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Close'),
        ),
      ],
    ),
  );
}

class _SyncStatusRow extends ConsumerWidget {
  const _SyncStatusRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final last = ref.watch(lastScheduleSyncResultProvider);
    if (last == null) return const SizedBox.shrink();
    // +126 (c): the plain "synced" / "failed" / "deferred" line now comes
    // from ScheduleSyncStatusRow (persisted). This row keeps what that one
    // cannot say: the interim verifying state and the per-schedule warnings.
    if (!last.verifying && !last.hasPresetErrors) return const SizedBox.shrink();

    final IconData icon;
    final Color color;
    final String label;
    if (last.verifying) {
      // Interim: the write committed and we're verifying through the
      // controller's post-commit stall (can take minutes). Not an error —
      // neutral/cyan so it never flashes red while the controller recovers.
      icon = Icons.sync_rounded;
      color = NexGenPalette.cyan;
      label = last.summaryMessage;
    } else if (last.deferredOffLan) {
      // Saved, just not armed yet — the user is away from home. Nothing failed,
      // so this must NOT read like an error: neutral icon, neutral colour.
      icon = Icons.home_outlined;
      color = NexGenPalette.cyan;
      label = last.summaryMessage;
    } else if (last.deferredLeaseLedger) {
      // P0-9 (part a): the cfg write was refused because the lease ledger had
      // not loaded, so the controller was left untouched ON PURPOSE — writing
      // would have wiped live lease timers. Nothing failed and a retry is
      // already armed, so this is neutral, never red. It is surfaced rather than
      // hidden because a refusal the user cannot see is indistinguishable from
      // the silent no-op this whole guard exists to prevent.
      icon = Icons.sync_rounded;
      color = NexGenPalette.cyan;
      label = last.summaryMessage;
    } else if (!last.success) {
      icon = Icons.cloud_off_rounded;
      color = Colors.red.shade400;
      // A failure can carry warnings too (the all-stub clobber guard). This
      // branch precedes the warning branch, so append them here or the
      // per-schedule reasons never render. Row is already tappable whenever
      // presetErrors is non-empty, regardless of success.
      final base = last.error ?? 'Not synced — controller offline';
      final warnings = last.presetErrors;
      label = warnings.isEmpty
          ? base
          : warnings.length == 1
              ? '$base\n${warnings.first}'
              : '$base\n${warnings.first}\n+${warnings.length - 1} more — '
                  'tap for details';
    } else if (last.hasPresetErrors) {
      icon = Icons.warning_amber_rounded;
      color = Colors.orange.shade400;
      // Show the real message, not a count. This row already wraps without
      // ellipsis (deliberate — bench 2026-07-23), so long remedy text is
      // readable here; that is exactly what it was missing. With more than one
      // warning, lead with the first and make the row tappable for the rest.
      final warnings = last.presetErrors;
      label = warnings.length == 1
          ? '${warnings.first} · ${_formatRelative(last.syncedAt)}'
          : '${warnings.first}\n+${warnings.length - 1} more — tap for details '
              '· ${_formatRelative(last.syncedAt)}';
    } else {
      icon = Icons.check_circle_rounded;
      color = Colors.green.shade400;
      label = 'Synced · ${_formatRelative(last.syncedAt)}';
    }

    // +120 large-text slice: the row keeps wrapping without ellipsis, but it
    // is a fixed child above the list, so a long failure message at 2.0x on
    // a 320x568 screen (522 pt of text) pushed the whole body off the screen.
    // It now takes at most a third of the screen and scrolls inside itself,
    // so every word is still reachable.
    final maxRowHeight = MediaQuery.sizeOf(context).height / 3;
    final row = Container(
      width: double.infinity,
      constraints: BoxConstraints(maxHeight: maxRowHeight),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      child: SingleChildScrollView(
          child: Row(
        // Top-align so the icon sits with the first line when the label wraps.
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 16, color: color),
          ),
          const SizedBox(width: 6),
          Expanded(
            // WRAP (no ellipsis) so the FULL text of every sync state is readable
            // at any phone width. The firmware-mismatch / off-LAN / write-failed
            // copy is long and was being cut off in a single ellipsized line
            // (bench 2026-07-23: could not read past "reported different value").
            // Applies to all status-row states, not just the error case.
            child: Text(
              label,
              style: TextStyle(fontSize: 12, color: color),
              softWrap: true,
            ),
          ),
        ],
      )),
    );

    // Warnings are the only state with more to show than fits the row.
    if (!last.hasPresetErrors) return row;
    return InkWell(
      onTap: () => showScheduleWarningsDialog(context, last.presetErrors),
      child: row,
    );
  }

  static String _formatRelative(DateTime t) {
    final diff = DateTime.now().difference(t);
    if (diff.inSeconds < 60) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }
}

class _PendingPreviewSheet extends StatelessWidget {
  final PendingCalendarChanges pending;
  const _PendingPreviewSheet({required this.pending});

  @override
  Widget build(BuildContext context) {
    final count = pending.changes.length;
    final preview = pending.changes.take(3).toList();
    final remaining = count - preview.length;

    return Container(
      decoration: const BoxDecoration(
        color: NexGenPalette.gunmetal,
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Drag handle
              Center(
                child: Container(
                  margin: const EdgeInsets.only(top: 10, bottom: 14),
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: NexGenPalette.textMedium.withValues(alpha: 0.3),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),

              // Header
              Row(
                children: [
                  Icon(Icons.auto_awesome,
                      color: NexGenPalette.cyan, size: 22),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '$kAssistantName wants to schedule $count design${count == 1 ? '' : 's'} '
                      'across $count night${count == 1 ? '' : 's'}',
                      style:
                          Theme.of(context).textTheme.titleMedium?.copyWith(
                                color: NexGenPalette.textHigh,
                                fontWeight: FontWeight.w700,
                              ),
                    ),
                  ),
                ],
              ),

              if (pending.message.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  pending.message,
                  style: TextStyle(
                    color: NexGenPalette.textMedium,
                    fontSize: 13,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],

              const SizedBox(height: 14),

              // Preview tiles (first 3)
              ...preview.map((entry) => Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _PendingEntryTile(entry: entry),
                  )),

              // "and N more" indicator
              if (remaining > 0)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Center(
                    child: Text(
                      '+ $remaining more night${remaining == 1 ? '' : 's'}',
                      style: TextStyle(
                        color: NexGenPalette.textMedium,
                        fontSize: 12,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ),
                ),

              const SizedBox(height: 8),

              // Action buttons
              Row(
                children: [
                  Expanded(
                    child: TextButton(
                      onPressed: () => Navigator.of(context).pop(false),
                      style: TextButton.styleFrom(
                        foregroundColor: NexGenPalette.textMedium,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                      child: const Text('Cancel'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: FilledButton.icon(
                      onPressed: () => Navigator.of(context).pop(true),
                      icon:
                          const Icon(Icons.check_rounded, size: 18),
                      label: Text(
                          'Confirm ${count == 1 ? '' : 'All '}$count'),
                      style: FilledButton.styleFrom(
                        backgroundColor: NexGenPalette.cyan,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                  ),
                ],
              ),

              // Trailing space clears the glass dock nav bar overlay so
              // the Confirm/Cancel buttons aren't hidden behind the dock.
              SizedBox(height: 16 + navBarTotalHeight(context)),
            ],
          ),
        ),
      ),
    );
  }
}

/// A single preview tile for a pending calendar entry.
class _PendingEntryTile extends ConsumerWidget {
  final CalendarEntry entry;
  const _PendingEntryTile({required this.entry});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final timeFormat = ref.watch(timeFormatPreferenceProvider);
    final date = DateTime.tryParse(entry.dateKey);
    final dayLabel = date != null
        ? '${_kDayFull[date.weekday % 7]}, ${_kMonthShort[date.month]} ${date.day}'
        : entry.dateKey;

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: NexGenPalette.matteBlack.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: entry.color?.withValues(alpha: 0.35) ??
              NexGenPalette.line,
        ),
      ),
      child: Row(
        children: [
          // Color swatch
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: entry.color ?? NexGenPalette.gunmetal90,
              borderRadius: BorderRadius.circular(8),
              boxShadow: entry.color != null
                  ? [
                      BoxShadow(
                        color: entry.color!.withValues(alpha: 0.4),
                        blurRadius: 8,
                      )
                    ]
                  : null,
            ),
            child: entry.color == null
                ? Icon(Icons.power_off_outlined,
                    color: NexGenPalette.textMedium, size: 16)
                : null,
          ),
          const SizedBox(width: 10),
          // Details
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry.displayName,
                  style: TextStyle(
                    color: NexGenPalette.textHigh,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  dayLabel,
                  style: TextStyle(
                    color: NexGenPalette.textMedium,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
          // Time + brightness
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (entry.onTime != null)
                Text(
                  entry.offTime != null
                      ? '${formatTimeLabel(entry.onTime, timeFormat: timeFormat)} → '
                          '${formatTimeLabel(entry.offTime, timeFormat: timeFormat)}'
                      : formatTimeLabel(entry.onTime, timeFormat: timeFormat),
                  style: TextStyle(
                    color: NexGenPalette.textMedium,
                    fontSize: 10,
                    fontFamily: 'monospace',
                  ),
                ),
              if (entry.brightness > 0)
                Text(
                  '${entry.brightness}%',
                  style: TextStyle(
                    color: NexGenPalette.amber,
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

// ─── Day Hero Card ─────────────────────────────────────────────────────────────

class _DayHeroCard extends ConsumerWidget {
  final String dateKey;

  /// Every dated entry on this date (Scheduling V3 A1) — no longer one.
  final List<CalendarEntry> datedEntries;

  /// ALL recurring schedules; the timeline filters to this weekday.
  final List<ScheduleItem> scheduleItems;

  final AsyncValue<SunTimeStrings?> sunAsync;

  const _DayHeroCard({
    required this.dateKey,
    required this.datedEntries,
    required this.scheduleItems,
    required this.sunAsync,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final timeFormat = ref.watch(timeFormatPreferenceProvider);
    final today = DateTime.now();
    final selDate = DateTime.parse(dateKey);
    final isToday = _fmt(today) == dateKey;
    final isPast = selDate.isBefore(DateTime(today.year, today.month, today.day));

    // A2/A3 — THE TIMELINE, not a single resolved entry.
    //
    // WAS: `resolveDay(...).newestRecurring`, where a dated entry MASKED every
    // recurring schedule and only one recurring item survived
    // (audit/SCHEDULING_V3_AUDIT.md §3.3). On a Game Day the card showed the
    // game and hid the base schedule entirely.
    //
    // NOW: the hero chrome describes the day's LEAD row (first by clock) and
    // every row is listed below it.
    final day = ref.watch(dayTimelineProvider(dateKey));
    final lead = day.primary;
    final leadDated = lead?.dated;
    final leadRecurring = lead?.recurring;

    final patternName = lead?.label;
    final color = timelineLeadColor(datedEntries);
    final brightness = leadDated?.brightness;

    final onTime = lead == null
        ? null
        : (lead.startsAt != null
            ? formatTimelineTime(lead.startsAt, timeFormat: timeFormat)
            : formatTimeLabel(leadRecurring?.timeLabel ?? leadDated?.onTime,
                timeFormat: timeFormat));
    // Open-ended ⇒ no clock end. The stat chip below states the condition.
    final offTime = (lead == null || lead.isOpenEnded || lead.endsAt == null)
        ? null
        : formatTimelineTime(lead.endsAt, timeFormat: timeFormat);

    final typeLabel = lead == null
        ? (isPast ? '—' : '⚡ Auto-Pilot')
        : timelineSourceLabel(lead);
    final typeColor =
        lead == null ? NexGenPalette.textMedium : timelineAccent(lead);

    // Extract WLED effect info for the pixel strip, from the LEAD row.
    final wledPayload = leadDated != null ? null : leadRecurring?.wledPayload;
    final stripColors = _extractStripColors(color, wledPayload);
    final effectId = _extractEffectId(wledPayload);
    final effectType = effectId != null ? effectTypeFromWledId(effectId) : EffectType.solid;
    final speed = _extractNormalized(wledPayload, 'sx');
    final bri = brightness != null ? brightness / 100.0 : 1.0;

    final sourceLabel = leadDated == null
        ? (leadRecurring != null
            ? recurrenceCopy(leadRecurring.repeatDays)
            : 'Autopilot')
        : switch (leadDated.type) {
            CalendarEntryType.holiday => 'Holiday',
            CalendarEntryType.user =>
              leadDated.autopilot ? 'AI-Generated' : 'Manual',
            CalendarEntryType.autopilot => 'Game Day Autopilot',
            CalendarEntryType.auto => 'Autopilot',
          };

    final effectLabel = effectId != null
        ? _wledEffectName(effectId)
        : patternName ?? 'Solid';


    return GestureDetector(
      // A multi-entry day opens the DAY sheet; a single-entry day goes straight
      // to that entry's detail. Tapping a Game Day night must never land on a
      // sheet that shows only the game.
      onTap: day.count > 1
          ? () => showDayDetailSheet(context, ref, dateKey)
          : (patternName != null || color != null)
          ? () => showScheduleDetailSheetForEntry(
                context,
                colors: stripColors,
                effectType: effectType,
                speed: speed,
                brightness: bri,
                patternName: patternName ?? 'No Schedule',
                effectName: effectLabel,
                onTime: onTime,
                offTime: offTime,
                brightnessPercent: brightness,
                source: sourceLabel,
                timeFormat: timeFormat,
                editable: true,
                calEntry: leadDated,
                recurringItem: leadDated == null ? leadRecurring : null,
                dateKey: dateKey,
              )
          : null,
      child: ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: color != null
                  ? [
                      color.withValues(alpha: 0.18),
                      NexGenPalette.matteBlack.withValues(alpha: 0.9),
                    ]
                  : [NexGenPalette.gunmetal90, NexGenPalette.matteBlack],
            ),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: color != null
                  ? color.withValues(alpha: 0.45)
                  : NexGenPalette.line,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Animated pixel strip at top
              if (stripColors.isNotEmpty)
                ClipRRect(
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(14)),
                  child: PixelStripPreview(
                    colors: stripColors,
                    effectType: effectType,
                    speed: speed,
                    brightness: bri,
                    pixelCount: 24,
                    height: 28,
                    borderRadius: 0,
                    backgroundColor: const Color(0xFF0A0E14),
                  ),
                ),

              Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Date + type badge
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                selDate.toLocal().toString().split(' ')[0] == dateKey
                                    ? selDate.weekday != 0
                                        ? _kDayFull[selDate.weekday % 7]
                                        : 'Sunday'
                                    : '',
                                // Weekday name
                              ),
                              Text(
                                _weekdayName(selDate),
                                style: Theme.of(context)
                                    .textTheme
                                    .headlineSmall
                                    ?.copyWith(
                                      color: isToday
                                          ? NexGenPalette.cyan
                                          : NexGenPalette.textHigh,
                                      fontWeight: FontWeight.w800,
                                      height: 1.1,
                                    ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                _fullDateLabel(selDate),
                                style: Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.copyWith(color: NexGenPalette.textMedium),
                              ),
                              if (isToday)
                                Container(
                                  margin: const EdgeInsets.only(top: 4),
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: NexGenPalette.cyan.withValues(alpha: 0.18),
                                    borderRadius: BorderRadius.circular(4),
                                    border: Border.all(
                                        color: NexGenPalette.cyan.withValues(alpha: 0.5)),
                                  ),
                                  child: Text(
                                    'TODAY',
                                    style: TextStyle(
                                      color: NexGenPalette.cyan,
                                      fontSize: 9,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: 1.2,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: typeColor.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                                color: typeColor.withValues(alpha: 0.4)),
                          ),
                          child: Text(
                            typeLabel,
                            style: TextStyle(
                              color: typeColor,
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),

                    const SizedBox(height: 14),

                    // Pattern swatch row
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: NexGenPalette.matteBlack.withValues(alpha: 0.5),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: NexGenPalette.line),
                      ),
                      child: Row(
                        children: [
                          // Color swatch
                          Container(
                            width: 52,
                            height: 52,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(10),
                              color: color ?? NexGenPalette.gunmetal90,
                              gradient: color != null
                                  ? RadialGradient(colors: [
                                      color.withValues(alpha: 0.9),
                                      color.withValues(alpha: 0.4),
                                    ])
                                  : null,
                              border: Border.all(color: NexGenPalette.line),
                              boxShadow: color != null
                                  ? [
                                      BoxShadow(
                                          color: color.withValues(alpha: 0.5),
                                          blurRadius: 12)
                                    ]
                                  : null,
                            ),
                            child: color == null
                                ? Icon(Icons.power_off_outlined,
                                    color: NexGenPalette.textMedium, size: 22)
                                : null,
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  patternName ?? 'No Schedule',
                                  style: Theme.of(context)
                                      .textTheme
                                      .titleMedium
                                      ?.copyWith(
                                        color: NexGenPalette.textHigh,
                                        fontWeight: FontWeight.w700,
                                      ),
                                ),
                                if (leadDated?.note != null) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    leadDated!.note!,
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelSmall
                                        ?.copyWith(
                                          color: NexGenPalette.textMedium,
                                          fontStyle: FontStyle.italic,
                                        ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 10),

                    // Stats row: On / Off / Brightness
                    Row(
                      children: [
                        _StatChip(
                          icon: Icons.wb_sunny_rounded,
                          label: 'On',
                          value: onTime != null
                              ? formatTimeLabel(onTime, timeFormat: timeFormat)
                              : '—',
                          color: NexGenPalette.cyan,
                        ),
                        const SizedBox(width: 8),
                        _StatChip(
                          icon: Icons.nightlight_round,
                          label: 'Off',
                          // An open-ended lead states its END CONDITION, not a
                          // clock time — the fabricated Game Day off-time used
                          // to render here as if it were real (A1).
                          value: lead != null && lead.isOpenEnded
                              ? (leadDated?.endConditionLabel(
                                      formatTime: (d) => formatTimelineTime(d,
                                          timeFormat: timeFormat)) ??
                                  'open-ended')
                              : (offTime != null
                                  ? formatTimeLabel(offTime,
                                      timeFormat: timeFormat)
                                  : '—'),
                          color: NexGenPalette.violet,
                        ),
                        const SizedBox(width: 8),
                        _StatChip(
                          icon: Icons.brightness_6_rounded,
                          label: 'Brightness',
                          value: brightness != null ? '$brightness%' : '—',
                          color: NexGenPalette.amber,
                        ),
                      ],
                    ),

                    // ── A3: THE DAY'S FULL TIMELINE ──────────────────────
                    //
                    // Every row covering this date, in clock order, with what
                    // the firing layer does to each. This is the surface that
                    // makes a Game Day and the base nightly visible together —
                    // the pair that was structurally unshowable before A1.
                    if (day.count > 1) ...[
                      const SizedBox(height: 12),
                      Divider(color: NexGenPalette.line, height: 1),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Text(
                            'ALL ${day.count} SCHEDULES',
                            style: TextStyle(
                              fontSize: 9,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1.2,
                              color: NexGenPalette.textMedium,
                            ),
                          ),
                          if (day.hasConflict) ...[
                            const SizedBox(width: 8),
                            Icon(Icons.warning_amber_rounded,
                                size: 12, color: NexGenPalette.amber),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Builder(builder: (_) {
                        final lab = ref.watch(timelineScopeLabellerProvider);
                        final runnerTag = ref.watch(gameDayRunTagProvider);
                        return DayTimelineList(
                          timeline: day,
                          timeFormat: timeFormat,
                          scopeLabelFor: lab.scopeFor,
                          controllerLabelFor: lab.controllerFor,
                          runnerTagFor: (e) =>
                              e.dated == null ? null : runnerTag(e.dated!),
                        );
                      }),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
    );
  }

  String _weekdayName(DateTime d) {
    const names = ['Monday','Tuesday','Wednesday','Thursday','Friday','Saturday','Sunday'];
    return names[d.weekday - 1];
  }

  String _fullDateLabel(DateTime d) {
    return '${_kMonthNames[d.month]} ${d.day}, ${d.year}';
  }

}

class _StatChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final Color color;

  const _StatChip({
    required this.icon,
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: 0.25)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(icon, size: 12, color: color),
              const SizedBox(width: 4),
              Flexible(
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: NexGenPalette.textMedium,
                      fontSize: 9,
                      letterSpacing: 0.6,
                    )),
              ),
            ]),
            const SizedBox(height: 3),
            Text(value,
                style: TextStyle(
                  color: NexGenPalette.textHigh,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  fontFamily: 'monospace',
                )),
          ],
        ),
      ),
    );
  }
}

// ─── Shared helpers for PixelStripPreview in schedule cards ──────────────────

/// Extract preview colors from a CalendarEntry color and/or WLED payload.
List<Color> _extractStripColors(Color? entryColor, Map<String, dynamic>? wledPayload) {
  // Try extracting from WLED payload first (multi-color)
  if (wledPayload != null) {
    final seg = wledPayload['seg'];
    if (seg is List && seg.isNotEmpty) {
      final col = seg[0] is Map ? (seg[0] as Map)['col'] : null;
      if (col is List) {
        final colors = col
            .whereType<List>()
            .where((c) => c.length >= 3)
            .map((c) => Color.fromARGB(
                  255,
                  (c[0] as num).toInt().clamp(0, 255),
                  (c[1] as num).toInt().clamp(0, 255),
                  (c[2] as num).toInt().clamp(0, 255),
                ))
            .toList();
        if (colors.isNotEmpty) return colors;
      }
    }
  }
  // Fall back to single entry color
  if (entryColor != null) return [entryColor];
  return const [];
}

/// Extract effect ID from WLED payload.
int? _extractEffectId(Map<String, dynamic>? payload) {
  if (payload == null) return null;
  final seg = payload['seg'];
  if (seg is List && seg.isNotEmpty && seg[0] is Map) {
    final fx = (seg[0] as Map)['fx'];
    if (fx is num) return fx.toInt();
  }
  return null;
}

/// Extract and normalize a 0-255 WLED field to 0.0-1.0.
double _extractNormalized(Map<String, dynamic>? payload, String key) {
  if (payload == null) return 0.5;
  final seg = payload['seg'];
  if (seg is List && seg.isNotEmpty && seg[0] is Map) {
    final val = (seg[0] as Map)[key];
    if (val is num) return (val / 255.0).clamp(0.0, 1.0);
  }
  return 0.5;
}

/// Map a WLED effect ID to its human-readable name: the controller's own
/// (#167 — the local table named a different effect for 37, 38, 39, 41, 43,
/// 46, 52, 95 and 10).
String _wledEffectName(int id) => WledEffectsCatalog.getName(id);

/// Bottom sheet showing full schedule detail for a card.
/// Phase B2 — the DAY sheet: every schedule on a date, each one openable.
///
/// WHY NOT POINT A DAY TAP AT `showScheduleDetailSheetForEntry`. That sheet
/// describes ONE entry — one pattern name, one colour strip, one on/off pair.
/// Using it for a day would show the lead row and silently hide the rest, which
/// is exactly the single-entry collapse A1 exists to remove. So a day tap opens
/// the day's TIMELINE, and a row opens that row's detail (which now carries
/// Edit and Delete).
///
/// The week strip keeps tap-to-select: this opens from the SAME tap, so
/// selecting a day and seeing what is on it does not cost two gestures.
void showDayDetailSheet(
  BuildContext context,
  WidgetRef ref,
  String dateKey,
) {
  showModalBottomSheet(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (sheetCtx) => Consumer(builder: (ctx, ref, _) {
      final timeline = ref.watch(dayTimelineProvider(dateKey));
      final timeFormat = ref.watch(timeFormatPreferenceProvider);
      final date = DateTime.tryParse(dateKey);

      return Container(
        padding: EdgeInsets.fromLTRB(20, 12, 20, 24 + navBarTotalHeight(ctx)),
        decoration: BoxDecoration(
          color: NexGenPalette.matteBlack,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          border: Border.all(color: NexGenPalette.line),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: NexGenPalette.textMedium.withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Text(
              date == null
                  ? dateKey
                  : '${_kDayFull[date.weekday % 7]}, '
                      '${_kMonthShort[date.month]} ${date.day}',
              style: Theme.of(ctx).textTheme.titleLarge?.copyWith(
                    color: NexGenPalette.textHigh,
                    fontWeight: FontWeight.w800,
                  ),
            ),
            const SizedBox(height: 2),
            Text(
              timeline.isEmpty
                  ? 'Nothing scheduled'
                  : '${timeline.count} '
                      '${timeline.count == 1 ? "schedule" : "schedules"}'
                      '${timeline.hasConflict ? " - overlap detected" : ""}',
              style: TextStyle(
                fontSize: 12,
                color: timeline.hasConflict
                    ? NexGenPalette.amber
                    : NexGenPalette.textMedium,
              ),
            ),
            const SizedBox(height: 12),
            // +112 (#124) — every day can take a one-night entry, empty or
            // not. Opens the "+" editor in "Just this day" with this date.
            AddForThisDayButton(
              onPressed: () {
                Navigator.of(sheetCtx).pop();
                showScheduleEditor(context, ref,
                    dateKey: dateKey, justThisDay: true);
              },
            ),
            if (timeline.isNotEmpty)
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final e in timeline.entries)
                        TimelineRowTile(
                          entry: e,
                          timeFormat: timeFormat,
                          scopeLabel: ref
                              .watch(timelineScopeLabellerProvider)
                              .scopeFor(e),
                          controllerLabel: ref
                              .watch(timelineScopeLabellerProvider)
                              .controllerFor(e),
                          // The day sheet is popping; the detail sheet must
                          // not inherit this Consumer's ref (it is disposed
                          // before Delete can be confirmed). It takes only
                          // values.
                          onTap: () {
                            Navigator.of(sheetCtx).pop();
                            showTimelineEntryDetail(context, e, dateKey,
                                timeFormat: timeFormat);
                          },
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      );
    }),
  );
}

/// Adapter: open the single-entry detail sheet for one timeline row.
///
/// Keeps the sheet's argument assembly in ONE place rather than letting each
/// new caller re-derive strip colours and effect ids.
void showTimelineEntryDetail(
  BuildContext context,
  TimelineEntry entry,
  String dateKey, {
  required String timeFormat,
}) {
  final dated = entry.dated;
  final recurring = entry.recurring;

  final payload = dated != null ? null : recurring?.wledPayload;
  final colors = _extractStripColors(dated?.color, payload);
  final effectId = _extractEffectId(payload);

  showScheduleDetailSheetForEntry(
    context,
    colors: colors,
    effectType:
        effectId != null ? effectTypeFromWledId(effectId) : EffectType.solid,
    speed: _extractNormalized(payload, 'sx'),
    brightness: dated != null ? dated.brightness / 100.0 : 1.0,
    patternName: entry.label,
    effectName: effectId != null ? _wledEffectName(effectId) : entry.label,
    onTime: entry.startsAt != null
        ? formatTimelineTime(entry.startsAt, timeFormat: timeFormat)
        : (recurring?.timeLabel ?? dated?.onTime),
    // An open-ended row states its CONDITION here too — the detail sheet must
    // not be the one surface still showing a fabricated clock end.
    offTime: entry.isOpenEnded
        ? (dated?.endConditionLabel(
                formatTime: (d) =>
                    formatTimelineTime(d, timeFormat: timeFormat)) ??
            'open-ended')
        : (entry.endsAt != null
            ? formatTimelineTime(entry.endsAt, timeFormat: timeFormat)
            : null),
    brightnessPercent: dated?.brightness,
    // +112 (#124) — a recurring row says how it repeats, in words.
    source: recurring != null
        ? '${timelineSourceLabel(entry)} · ${recurrenceCopy(recurring.repeatDays)}'
        : timelineSourceLabel(entry),
    timeFormat: timeFormat,
    editable: true,
    calEntry: dated,
    recurringItem: recurring,
    dateKey: dateKey,
  );
}

void showScheduleDetailSheetForEntry(
  BuildContext context, {
  required List<Color> colors,
  required EffectType effectType,
  required double speed,
  required double brightness,
  required String patternName,
  required String effectName,
  required String? onTime,
  required String? offTime,
  required int? brightnessPercent,
  required String source,
  String timeFormat = '12h',

  /// Show Edit and Delete. Replaces the old `WidgetRef? ref` parameter, whose
  /// presence meant "editable": every caller that passed a ref passes true.
  ///
  /// The sheet never borrows a caller's ref. The one the day sheet handed
  /// over was that sheet's own Consumer, popped on the way here and disposed
  /// before Delete could be confirmed, so `ref.read` threw
  /// `Cannot use "ref" after the widget was disposed` after the
  /// confirmation await: no snackbar, no write, the sheet stayed open. Edit
  /// and Delete now read providers through their own ConsumerWidget ref,
  /// which lives exactly as long as this sheet.
  bool editable = false,
  CalendarEntry? calEntry,
  ScheduleItem? recurringItem,
  String? dateKey,
}) {
  // The delete affordance is only meaningful when the caller allows edits
  // and there is an actual entry to remove. The recurring card surfaces its
  // own delete button on the schedule list, so we only wire delete here for
  // the calendar day-detail path that's missing it.
  final canDelete = editable && (calEntry != null || recurringItem != null);

  // Build 128 — the sheet goes on the ROOT navigator so it renders above
  // MainScaffold's GlassDockNavBar: the branch navigator is a SIBLING of the
  // dock in NavBarInsetShell's Stack, beneath it, so a sheet pushed there is
  // covered by the dock (showIpEntrySheet documents the same fix).
  // isScrollControlled lifts the 9/16 height cap that clipped this Column: the
  // details scroll when they outgrow the screen, and Edit / Delete sit in a
  // footer that never scrolls away and is never covered.
  //
  // The CALLER's context is beneath the dock, so its bottom inset is the whole
  // dock (its content plus the safe area it pads itself by); the root sheet's
  // own context reports the safe area alone. When the caller's inset exceeds
  // the safe area a dock is there, and the sheet stops at its top edge: the
  // dock stays visible under the barrier and no part of the sheet shares a
  // pixel with it. Opened from a surface with no dock the band is 0 and the
  // footer pads past the safe area instead.
  // Pinned by test/features/schedule/entry_detail_sheet_nav_bar_test.dart.
  final callerInset = navBarTotalHeight(context);

  showModalBottomSheet(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) {
      final mq = MediaQuery.of(ctx);
      final hasDock = callerInset > mq.padding.bottom + 0.5;
      final dockBand = hasDock ? callerInset : 0.0;
      final bottomInset = hasDock ? 0.0 : mq.padding.bottom;
      return Padding(
        padding: EdgeInsets.only(bottom: dockBand),
        child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: mq.size.height - mq.padding.top - 24 - dockBand,
        ),
        child: Container(
          padding: const EdgeInsets.only(top: 12),
          decoration: BoxDecoration(
            color: NexGenPalette.matteBlack,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
            border: Border.all(color: NexGenPalette.line),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Drag handle
              Center(
                child: Container(
                  width: 40, height: 4,
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: BoxDecoration(
                    color: NexGenPalette.textMedium.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),

              // The details. Loose-fit Flexible: as tall as the content when
              // it fits, scrolling when it does not — the footer below keeps
              // its own height either way.
              Flexible(
                child: SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(
                      20, 0, 20, canDelete ? 8 : 24 + bottomInset),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Full-width pixel strip
                      if (colors.isNotEmpty)
                        PixelStripPreview(
                          colors: colors,
                          effectType: effectType,
                          speed: speed,
                          brightness: brightness,
                          pixelCount: 32,
                          height: 48,
                          borderRadius: 10,
                        ),

                      const SizedBox(height: 16),

                      // Pattern name
                      Text(
                        patternName,
                        style: Theme.of(ctx).textTheme.titleLarge?.copyWith(
                              color: NexGenPalette.textHigh,
                              fontWeight: FontWeight.w800,
                            ),
                      ),
                      const SizedBox(height: 4),

                      // Effect name
                      Text(
                        effectName,
                        style: TextStyle(
                          color: NexGenPalette.cyan,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),

                      const SizedBox(height: 16),

                      // Detail rows
                      _DetailRow(
                        icon: Icons.wb_sunny_rounded,
                        label: 'On',
                        value: onTime != null
                            ? formatTimeLabel(onTime, timeFormat: timeFormat)
                            : '—',
                        color: NexGenPalette.cyan,
                      ),
                      const SizedBox(height: 8),
                      _DetailRow(
                        icon: Icons.nightlight_round,
                        label: 'Off',
                        value: offTime != null
                            ? formatTimeLabel(offTime, timeFormat: timeFormat)
                            : '—',
                        color: NexGenPalette.violet,
                      ),
                      const SizedBox(height: 8),
                      _DetailRow(
                        icon: Icons.brightness_6_rounded,
                        label: 'Brightness',
                        value: brightnessPercent != null ? '$brightnessPercent%' : '—',
                        color: NexGenPalette.amber,
                      ),
                      const SizedBox(height: 8),
                      _DetailRow(
                        icon: Icons.source_rounded,
                        label: 'Source',
                        value: source,
                        color: NexGenPalette.textMedium,
                      ),
                    ],
                  ),
                ),
              ),

              // Build 128 — the footer: Edit and Delete, pinned below the
              // scrolling details, padded past the device's bottom inset.
              if (canDelete)
                Padding(
                  padding: EdgeInsets.fromLTRB(20, 8, 20, 24 + bottomInset),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Divider(color: NexGenPalette.line, height: 1),
                      const SizedBox(height: 8),
                      // Phase B1 — THE EDIT AFFORDANCE.
                      //
                      // This sheet was read-only: four detail rows and a
                      // delete, with no route to any editor
                      // (audit/SCHEDULING_V3_AUDIT.md §6.2, F3-2). A dated
                      // entry had no reachable editor AT ALL — the only caller
                      // of showCalendarEntryEditor was a detail sheet that
                      // itself had zero call sites (F3-3), and which was
                      // deleted in that change. Both entry kinds edit.
                      _EditEntryButton(
                        calEntry: calEntry,
                        recurringItem: recurringItem,
                      ),
                      const SizedBox(height: 4),
                      _DeleteEntryButton(
                        calEntry: calEntry,
                        recurringItem: recurringItem,
                        dateKey: dateKey,
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        ),
      );
    },
  );
}

/// Opens the right editor for whichever kind of entry this sheet is showing.
///
/// TWO MODELS, TWO EDITORS — deliberately not unified here. `showScheduleEditor`
/// takes a `ScheduleItem` (recurrence, action type, pattern, audio-reactive);
/// `showCalendarEntryEditor` takes a `CalendarEntry` (one date, times,
/// brightness, and a this-game/all-games scope). They are not variants of one
/// form, and merging them is a model change (audit blocker F3-3), not a button.
class _EditEntryButton extends ConsumerWidget {
  final CalendarEntry? calEntry;
  final ScheduleItem? recurringItem;

  const _EditEntryButton({
    required this.calEntry,
    required this.recurringItem,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // calEntry takes precedence, matching _DeleteEntryButton: when a date has a
    // dated entry, that is what this sheet is showing.
    final isCalEntry = calEntry != null;
    final label = isCalEntry ? 'Edit This Day' : 'Edit Recurring Schedule';

    return SizedBox(
      width: double.infinity,
      child: TextButton.icon(
        style: TextButton.styleFrom(
          foregroundColor: NexGenPalette.cyan,
          padding: const EdgeInsets.symmetric(vertical: 12),
        ),
        icon: const Icon(Icons.edit_outlined, size: 18),
        label: Text(label,
            style: const TextStyle(fontWeight: FontWeight.w600)),
        onPressed: () {
          // Close the detail sheet first so the editor is not stacked behind
          // it — both are modal bottom sheets. No await between the pop and
          // the push: this element is still mounted, and both editors are
          // ConsumerStatefulWidgets that read providers through their own
          // ref, never through the one passed here.
          Navigator.of(context).pop();
          final entry = calEntry;
          final item = recurringItem;
          if (entry != null) {
            showCalendarEntryEditor(context, ref, entry: entry);
          } else if (item != null) {
            showScheduleEditor(context, ref, editing: item);
          }
        },
      ),
    );
  }
}

class _DeleteEntryButton extends ConsumerWidget {
  final CalendarEntry? calEntry;
  final ScheduleItem? recurringItem;
  final String? dateKey;

  const _DeleteEntryButton({
    required this.calEntry,
    required this.recurringItem,
    required this.dateKey,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // calEntry takes precedence: removing the one-off override reveals
    // the recurring fallback (if any) on the next render.
    final isCalEntry = calEntry != null;
    // D3 — one row, not the whole date: a Game Day entry and a customer's own
    // entry can share a night, and deleting one must leave the other.
    final label = isCalEntry ? 'Delete This Entry' : 'Delete Recurring Schedule';

    return SizedBox(
      width: double.infinity,
      child: TextButton.icon(
        style: TextButton.styleFrom(
          foregroundColor: Colors.red.shade300,
          padding: const EdgeInsets.symmetric(vertical: 12),
        ),
        icon: const Icon(Icons.delete_outline_rounded, size: 18),
        label: Text(
          label,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        onPressed: () => _confirmAndDelete(context, ref),
      ),
    );
  }

  /// [ctx] and [ref] belong to this button, which lives as long as the
  /// detail sheet. Every use after an await is guarded by `ctx.mounted`, and
  /// the navigator and messenger are captured before the first await so the
  /// pop and the snackbar do not depend on a context that may be gone.
  Future<void> _confirmAndDelete(BuildContext ctx, WidgetRef ref) async {
    final navigator = Navigator.of(ctx);
    final messenger = ScaffoldMessenger.maybeOf(ctx);

    final String title;
    final String body;
    if (calEntry != null) {
      title = 'Delete this entry?';
      final friendlyDate = _friendlyDate(dateKey);
      final name = calEntry!.patternName;
      body = friendlyDate != null
          ? 'Delete "$name" for $friendlyDate? Anything else scheduled that '
              'day stays.'
          : 'Delete "$name"? Anything else scheduled that day stays.';
    } else {
      final otherDays = (recurringItem?.repeatDays.length ?? 1) - 1;
      title = 'Delete recurring schedule?';
      body = otherDays > 0
          ? 'This will delete the recurring schedule and affect $otherDays '
              'other ${otherDays == 1 ? 'day' : 'days'}. Continue?'
          : 'This will delete the recurring schedule. Continue?';
    }

    final confirmed = await showDialog<bool>(
      context: ctx,
      builder: (dialogCtx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton.tonal(
            style: FilledButton.styleFrom(
              foregroundColor: Colors.red.shade300,
            ),
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;
    if (!ctx.mounted) return;

    bool ok = false;
    if (calEntry != null && dateKey != null) {
      ok = await ref
          .read(calendarScheduleProvider.notifier)
          .removeEntryById(dateKey!, calEntry!.entryId);
    } else if (recurringItem != null) {
      ref.read(schedulesProvider.notifier).remove(recurringItem!.id);
      ok = true;
    }

    if (ctx.mounted) {
      navigator.pop();
    }
    messenger?.showSnackBar(
      SnackBar(
        content: Text(ok ? 'Entry deleted' : 'Could not delete entry'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  String? _friendlyDate(String? key) {
    if (key == null) return null;
    try {
      final d = DateTime.parse(key);
      const weekdays = [
        'Monday', 'Tuesday', 'Wednesday', 'Thursday',
        'Friday', 'Saturday', 'Sunday',
      ];
      const months = [
        'January', 'February', 'March', 'April', 'May', 'June',
        'July', 'August', 'September', 'October', 'November', 'December',
      ];
      return '${weekdays[d.weekday - 1]}, ${months[d.month - 1]} ${d.day}';
    } catch (_) {
      return null;
    }
  }
}

class _DetailRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final Color color;

  const _DetailRow({
    required this.icon,
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 8),
        Text(
          label,
          style: TextStyle(
            color: NexGenPalette.textMedium,
            fontSize: 12,
          ),
        ),
        const SizedBox(width: 12),
        // Build 128 — the value takes the remaining width and wraps. With a
        // Spacer it overflowed the row by a few pixels at 320 pt / 2.0x
        // (the "Source" row's longer values), which the large-text matrix
        // now measures since the sheet no longer clips.
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.end,
            style: TextStyle(
              color: NexGenPalette.textHigh,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

// ─── Week Strip ───────────────────────────────────────────────────────────────

class _WeekStripSection extends StatelessWidget {
  final DateTime weekStart;
  final String selectedKey;
  final CalendarEntrySet calEntries;
  final List<ScheduleItem> scheduleItems;
  final Map<String, CalendarEntry> pendingEntries;
  final ValueChanged<String> onDayTap;
  final VoidCallback onPrevWeek;
  final VoidCallback onNextWeek;
  final VoidCallback onToday;
  final String weekLabel;

  const _WeekStripSection({
    required this.weekStart,
    required this.selectedKey,
    required this.calEntries,
    required this.scheduleItems,
    required this.pendingEntries,
    required this.onDayTap,
    required this.onPrevWeek,
    required this.onNextWeek,
    required this.onToday,
    required this.weekLabel,
  });

  @override
  Widget build(BuildContext context) {
    final days = List.generate(
      7,
      (i) => _fmt(weekStart.add(Duration(days: i))),
    );

    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: NexGenPalette.gunmetal90.withValues(alpha: 0.85),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: NexGenPalette.line),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Navigation row. +120 large-text slice: from ~1.15x the
              // legend moves under the nav row instead of pushing the week
              // label out of the card (320 pt at 1.3x overflowed by 8 px).
              Builder(builder: (context) {
                final scale =
                    MediaQuery.textScalerOf(context).scale(10) / 10;
                final legendInline = scale < 1.15;
                final legend = [
                  _LegendDot(color: NexGenPalette.green, label: 'Auto'),
                  const SizedBox(width: 8),
                  _LegendDot(color: NexGenPalette.cyan, label: 'User'),
                  const SizedBox(width: 8),
                  _LegendDot(color: NexGenPalette.amber, label: 'Pending'),
                ];
                final nav = Row(
                  children: [
                    _NavBtn(
                        icon: Icons.chevron_left_rounded, onTap: onPrevWeek),
                    const SizedBox(width: 6),
                    _NavBtn(
                        icon: Icons.chevron_right_rounded, onTap: onNextWeek),
                    const SizedBox(width: 8),
                    GestureDetector(
                      onTap: onToday,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          border: Border.all(
                              color:
                                  NexGenPalette.cyan.withValues(alpha: 0.5)),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text('Today',
                            maxLines: 1,
                            style: TextStyle(
                                color: NexGenPalette.cyan,
                                fontSize: 11,
                                fontWeight: FontWeight.w600)),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(weekLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(color: NexGenPalette.textMedium)),
                    ),
                    // Legend
                    if (legendInline) ...legend,
                  ],
                );
                if (legendInline) return nav;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    nav,
                    const SizedBox(height: 6),
                    Wrap(
                      alignment: WrapAlignment.end,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: legend,
                    ),
                  ],
                );
              }),
              const SizedBox(height: 10),

              // Day header row
              Row(
                children: List.generate(7, (i) {
                  final key = days[i];
                  final d = DateTime.parse(key);
                  return Expanded(
                    child: Center(
                      child: Text(
                        _kDayFull[d.weekday % 7],
                        style: TextStyle(
                          color: NexGenPalette.textMedium,
                          fontSize: 9,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ),
                  );
                }),
              ),
              const SizedBox(height: 6),

              // Day cells — horizontally laid out, equal width. +120: the
              // cell height follows the text scale (the day number, the
              // time and the "Off" line are text; the bars are not).
              SizedBox(
                height: _weekCellHeight(context),
                child: Row(
                  children: List.generate(7, (i) {
                    final key = days[i];
                    // A1/A3: every dated entry for the day, not just one. A
                    // pending (unsaved) entry still previews as the single
                    // thing being proposed.
                    final pending = pendingEntries[key];
                    final dated = pending != null
                        ? <CalendarEntry>[pending]
                        : calEntries.forDate(key);
                    return Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(right: i < 6 ? 5 : 0),
                        child: _WeekDayCell(
                          dateKey: key,
                          datedEntries: dated,
                          scheduleItems: scheduleItems,
                          isSelected: key == selectedKey,
                          isPending: pendingEntries.containsKey(key),
                          onTap: () => onDayTap(key),
                        ),
                      ),
                    );
                  }),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// +120 large-text slice: 118 pt at 1.0x (unchanged); the text inside a week
/// cell is roughly 60 pt of that, so the cell grows by that much per unit of
/// text scale, capped at 2.0x (the app-wide clamp).
double _weekCellHeight(BuildContext context) {
  final scale = MediaQuery.textScalerOf(context).scale(10) / 10;
  // 84 pt of growth covers the day number, two name lines, three time lines
  // and the Off pill at 2.0x with Material line heights.
  return 118 + 84 * (scale - 1).clamp(0.0, 1.0);
}

class _WeekDayCell extends ConsumerWidget {
  final String dateKey;

  /// Every dated entry on this date (A1) — or a single pending preview.
  final List<CalendarEntry> datedEntries;

  /// ALL recurring schedules; weekday filtering happens inside the timeline.
  final List<ScheduleItem> scheduleItems;
  final bool isSelected;
  final bool isPending;
  final VoidCallback onTap;

  const _WeekDayCell({
    required this.dateKey,
    required this.datedEntries,
    required this.scheduleItems,
    required this.isSelected,
    required this.isPending,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final today = DateTime.now();
    final d = DateTime.parse(dateKey);
    final isToday = _fmt(today) == dateKey;
    final isPast = d.isBefore(DateTime(today.year, today.month, today.day));
    final isWeekend = d.weekday == 6 || d.weekday == 7;

    // A3: the cell renders the TIMELINE's first row plus a count, instead of
    // one resolved entry. Built locally rather than from dayTimelineProvider so
    // a pending (unsaved) preview can be substituted for the stored entries.
    final timeFormat = ref.watch(timeFormatPreferenceProvider);
    final day = resolveDayTimeline(
      DayTimelineInputs(
        dateKey: dateKey,
        recurringSchedules: scheduleItems,
        datedEntries: datedEntries,
      ),
      kActiveSchedulePrecedence,
    );
    final lead = day.primary;

    final color = timelineLeadColor(datedEntries);
    final patternName = lead?.label;

    final onTime = lead == null
        ? null
        : (lead.startsAt != null
            ? formatTimelineTime(lead.startsAt, timeFormat: timeFormat)
            : formatTimeLabel(
                lead.recurring?.timeLabel ?? lead.dated?.onTime,
                timeFormat: timeFormat));
    // An open-ended lead has NO off time to show — showing one would be the
    // fabricated end all over again.
    final offTime = (lead == null || lead.isOpenEnded || lead.endsAt == null)
        ? null
        : formatTimelineTime(lead.endsAt, timeFormat: timeFormat);

    final borderColor = isSelected
        ? NexGenPalette.cyan
        : isToday
            ? NexGenPalette.cyan.withValues(alpha: 0.5)
            : isPending
                ? NexGenPalette.amber
                : NexGenPalette.line;

    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        decoration: BoxDecoration(
          color: isPending
              ? NexGenPalette.amber.withValues(alpha: 0.08)
              : color != null
                  ? color.withValues(alpha: 0.12)
                  : NexGenPalette.matteBlack.withValues(alpha: 0.4),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: borderColor, width: isSelected ? 1.5 : 1),
          boxShadow: isSelected
              ? [BoxShadow(color: NexGenPalette.cyan.withValues(alpha: 0.2), blurRadius: 8)]
              : null,
        ),
        child: Stack(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 7),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  // Day number. +120: scaled down rather than wrapped when
                  // the cell is narrower than two digits (320 pt).
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '${d.day}',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        color: isToday
                            ? NexGenPalette.cyan
                            : isPast
                                ? NexGenPalette.textMedium
                                : isWeekend
                                    ? NexGenPalette.amber
                                    : NexGenPalette.textHigh,
                        height: 1.1,
                      ),
                    ),
                  ),
                  const SizedBox(height: 5),

                  // Color bar or Off pill
                  if (datedEntries.isNotEmpty &&
                      datedEntries.last.brightness == 0)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                      decoration: BoxDecoration(
                        color: NexGenPalette.textMedium.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      // +120: the icon + "Off" pair is wider than a 320 pt
                      // cell (and a 375 pt one in the real font); it scales
                      // down to the cell instead of overflowing the pill.
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.nightlight_round,
                                size: 9, color: NexGenPalette.textMedium),
                            const SizedBox(width: 2),
                            Text('Off',
                                style: TextStyle(
                                    fontSize: 8,
                                    height: 1.0,
                                    color: NexGenPalette.textMedium,
                                    fontWeight: FontWeight.w600)),
                          ],
                        ),
                      ),
                    )
                  else
                    Container(
                      height: 4,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(2),
                        color: color ?? NexGenPalette.line,
                        boxShadow: color != null
                            ? [
                                BoxShadow(
                                    color: color.withValues(alpha: 0.6),
                                    blurRadius: 4)
                              ]
                            : null,
                      ),
                    ),
                  const SizedBox(height: 5),

                  // Pattern name
                  Text(
                    patternName ?? (day.isEmpty ? 'Empty' : '—'),
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 9,
                      color: isPast
                          ? NexGenPalette.textMedium
                          : NexGenPalette.textMedium,
                      height: 1.3,
                    ),
                  ),

                  const Spacer(),

                  // Time
                  if (onTime != null)
                    Text(
                      offTime != null ? '$onTime–$offTime' : onTime,
                      textAlign: TextAlign.center,
                      // +120: bounded; it already wraps in a 7-wide strip.
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 7,
                        color: NexGenPalette.textMedium.withValues(alpha: 0.7),
                        fontFamily: 'monospace',
                      ),
                    ),
                ],
              ),
            ),

            // Status pip (top right)
            Positioned(
              top: 4,
              right: 4,
              child: _statusPip(
                  datedEntries.isEmpty ? null : datedEntries.last, day),
            ),

            // A3 — MULTI-ENTRY COUNT (bottom left).
            //
            // The single most visible consequence of A1: a night holding a
            // Game Day AND the base schedule used to render as one thing, with
            // no hint the other existed. `day.count` is every row on the
            // timeline, so the badge is correct even though the cell is far too
            // small to list them.
            if (day.count > 1)
              Positioned(
                bottom: 3,
                left: 3,
                child: TimelineCountBadge(
                  count: day.count,
                  hasConflict: day.hasConflict,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _statusPip(CalendarEntry? entry, DayTimeline day) {
    if (entry?.type == CalendarEntryType.holiday) {
      return const Text('🎉', style: TextStyle(fontSize: 8));
    }
    if (entry?.type == CalendarEntryType.user) {
      return Container(
        width: 6,
        height: 6,
        decoration: BoxDecoration(
          color: NexGenPalette.cyan,
          shape: BoxShape.circle,
        ),
      );
    }
    if (entry?.type == CalendarEntryType.autopilot) {
      return Icon(Icons.auto_awesome,
          size: 8, color: NexGenPalette.cyan);
    }
    if (entry?.autopilot == true) {
      return Container(
        width: 6,
        height: 6,
        decoration: BoxDecoration(
          color: NexGenPalette.green,
          shape: BoxShape.circle,
          boxShadow: [BoxShadow(color: NexGenPalette.green.withValues(alpha: 0.6), blurRadius: 4)],
        ),
      );
    }
    // A recurring-only day had NO pip at all before — indistinguishable from an
    // empty one at a glance. The timeline knows the difference.
    if (day.isNotEmpty) {
      return Container(
        width: 5,
        height: 5,
        decoration: const BoxDecoration(
          color: NexGenPalette.violet,
          shape: BoxShape.circle,
        ),
      );
    }
    return const SizedBox.shrink();
  }

}

// ─── Zoomed Calendar Section ──────────────────────────────────────────────────

class _ZoomedCalendarSection extends StatelessWidget {
  final String viewMode;
  final DateTime calStart;
  final String selectedKey;
  final CalendarEntrySet calEntries;
  final Map<String, CalendarEntry> pendingEntries;
  final ValueChanged<String> onDayTap;
  final VoidCallback onPrev;
  final VoidCallback onNext;
  final String rangeLabel;

  const _ZoomedCalendarSection({
    required this.viewMode,
    required this.calStart,
    required this.selectedKey,
    required this.calEntries,
    required this.pendingEntries,
    required this.onDayTap,
    required this.onPrev,
    required this.onNext,
    required this.rangeLabel,
  });

  @override
  Widget build(BuildContext context) {
    final months = {'month': 1, '3month': 3, '6month': 6, 'year': 12}[viewMode]!;
    final cols   = viewMode == 'year' ? 4 : viewMode == '6month' ? 3 : viewMode == '3month' ? 3 : 1;
    final size   = viewMode == 'year' ? _CalDaySize.tiny : _CalDaySize.compact;

    final monthList = List.generate(months, (i) {
      return DateTime(calStart.year, calStart.month + i, 1);
    });

    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: NexGenPalette.gunmetal90.withValues(alpha: 0.85),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: NexGenPalette.line),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Nav
              Row(children: [
                _NavBtn(icon: Icons.chevron_left_rounded, onTap: onPrev),
                const SizedBox(width: 6),
                _NavBtn(icon: Icons.chevron_right_rounded, onTap: onNext),
                const SizedBox(width: 10),
                Text(rangeLabel,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        color: NexGenPalette.textHigh,
                        fontWeight: FontWeight.w600)),
              ]),
              const SizedBox(height: 12),

              // Month grid
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols,
                  crossAxisSpacing: 12,
                  mainAxisSpacing: 14,
                  childAspectRatio: viewMode == 'year' ? 0.9 : 0.72,
                ),
                itemCount: monthList.length,
                itemBuilder: (_, i) => _CalendarMonthBlock(
                  firstDay: monthList[i],
                  selectedKey: selectedKey,
                  calEntries: calEntries,
                  pendingEntries: pendingEntries,
                  size: size,
                  onDayTap: onDayTap,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

enum _CalDaySize { compact, tiny }

class _CalendarMonthBlock extends StatelessWidget {
  final DateTime firstDay;
  final String selectedKey;
  final CalendarEntrySet calEntries;
  final Map<String, CalendarEntry> pendingEntries;
  final _CalDaySize size;
  final ValueChanged<String> onDayTap;

  const _CalendarMonthBlock({
    required this.firstDay,
    required this.selectedKey,
    required this.calEntries,
    required this.pendingEntries,
    required this.size,
    required this.onDayTap,
  });

  @override
  Widget build(BuildContext context) {
    final daysInMonth =
        DateTime(firstDay.year, firstDay.month + 1, 0).day;
    final startOffset = firstDay.weekday % 7; // 0=Sun
    final cells = <String?>[
      ...List.filled(startOffset, null),
      ...List.generate(daysInMonth, (i) {
        final d = DateTime(firstDay.year, firstDay.month, i + 1);
        return _fmt(d);
      }),
    ];
    final cellSize = size == _CalDaySize.tiny ? 20.0 : 28.0;
    final fontSize = size == _CalDaySize.tiny ? 7.0 : 9.0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${_kMonthShort[firstDay.month]} ${firstDay.year}',
          style: TextStyle(
            color: NexGenPalette.cyan,
            fontSize: 10,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.8,
          ),
        ),
        const SizedBox(height: 4),
        // Day-of-week header
        Row(
          children: _kDayShort.map((l) => Expanded(
            child: Center(
              child: Text(l,
                  style: TextStyle(
                      color: NexGenPalette.textMedium, fontSize: 7)),
            ),
          )).toList(),
        ),
        const SizedBox(height: 3),
        // Grid
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 7,
            mainAxisSpacing: 2,
            crossAxisSpacing: 2,
            childAspectRatio: 1,
          ),
          itemCount: cells.length,
          itemBuilder: (_, i) {
            final key = cells[i];
            if (key == null) return const SizedBox.shrink();
            return _CalDayCell(
              dateKey: key,
              calEntry: pendingEntries[key] ?? calEntries[key],
              entryCount: pendingEntries.containsKey(key)
                  ? 1
                  : calEntries.countForDate(key),
              isPending: pendingEntries.containsKey(key),
              isSelected: key == selectedKey,
              size: cellSize,
              fontSize: fontSize,
              onTap: () => onDayTap(key),
            );
          },
        ),
      ],
    );
  }
}

class _CalDayCell extends StatelessWidget {
  final String dateKey;
  final CalendarEntry? calEntry;

  /// How many dated entries this date holds (A1). The zoomed grid cells are
  /// ~20px, so they show a count dot rather than a list.
  ///
  /// ⚠️ DATED ENTRIES ONLY. This cell has never been passed recurring
  /// schedules — "defect C" in the original day_resolution.dart header — and
  /// this prompt does not fix that: `_ZoomedCalendarSection` would need the
  /// schedule list threaded through two more widgets, and the cell has no room
  /// to render the result. Recorded as deferred in audit/SCHEDULE_V3_P2.md.
  final int entryCount;
  final bool isPending;
  final bool isSelected;
  final double size;
  final double fontSize;
  final VoidCallback onTap;

  const _CalDayCell({
    required this.dateKey,
    required this.calEntry,
    this.entryCount = 0,
    required this.isPending,
    required this.isSelected,
    required this.size,
    required this.fontSize,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final today = DateTime.now();
    final d = DateTime.parse(dateKey);
    final isToday = _fmt(today) == dateKey;
    final isPast = d.isBefore(DateTime(today.year, today.month, today.day));
    final color = calEntry?.color;

    final borderColor = isSelected
        ? NexGenPalette.cyan
        : isToday
            ? NexGenPalette.cyan.withValues(alpha: 0.5)
            : isPending
                ? NexGenPalette.amber
                : Colors.transparent;

    return GestureDetector(
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          color: isPending
              ? NexGenPalette.amber.withValues(alpha: 0.12)
              : color != null
                  ? color.withValues(alpha: 0.2)
                  : Colors.transparent,
          borderRadius: BorderRadius.circular(3),
          border: Border.all(color: borderColor, width: isSelected ? 1.5 : 1),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              '${d.day}',
              style: TextStyle(
                fontSize: fontSize,
                fontWeight: isToday ? FontWeight.w800 : FontWeight.w400,
                color: isToday
                    ? NexGenPalette.cyan
                    : isPast
                        ? NexGenPalette.textMedium.withValues(alpha: 0.5)
                        : NexGenPalette.textHigh,
              ),
            ),
            if (calEntry?.brightness == 0 && size >= 24)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(Icons.nightlight_round, size: 8, color: NexGenPalette.textMedium),
              )
            else if (color != null && size >= 24)
              // A3: stacked dots for a multi-entry date, capped at 3 so the
              // row cannot overflow a 28px cell.
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0;
                        i < (entryCount < 1 ? 1 : (entryCount > 3 ? 3 : entryCount));
                        i++)
                      Container(
                        width: 4,
                        height: 4,
                        margin: EdgeInsets.only(left: i == 0 ? 0 : 2),
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                                color: color.withValues(alpha: 0.6),
                                blurRadius: 1.5)
                          ],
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

// ─── Lumina AI Card (FIXED — now writes to calendarScheduleProvider) ──────────

class _LuminaAICard extends ConsumerStatefulWidget {
  const _LuminaAICard();

  @override
  ConsumerState<_LuminaAICard> createState() => _LuminaAICardState();
}

class _LuminaAICardState extends ConsumerState<_LuminaAICard>
    with SingleTickerProviderStateMixin {
  final TextEditingController _ctrl = TextEditingController();
  bool _loading = false;
  String? _lastResponse;

  late final stt.SpeechToText _speech;
  bool _listening = false;

  late final AnimationController _glowController;
  late final Animation<double> _glowAnim;

  static const _quickActions = [
    'July 4th → Independence Blue 100%',
    'Christmas week → red and green',
  ];

  @override
  void initState() {
    super.initState();
    _speech = stt.SpeechToText();
    _glowController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2000),
    )..repeat(reverse: true);
    _glowAnim = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _glowController, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _glowController.dispose();
    _speech.stop();
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _toggleVoice() async {
    if (_listening) {
      await _speech.stop();
      setState(() => _listening = false);
      return;
    }
    try {
      final available = await _speech.initialize(
        onStatus: (_) {},
        onError: (e) => debugPrint('speech: ${e.errorMsg}'),
      );
      if (!available) return;
      setState(() => _listening = true);
      await _speech.listen(
        onResult: (res) {
          if (!mounted) return;
          if (res.recognizedWords.isNotEmpty) {
            _ctrl.text = res.recognizedWords;
            _ctrl.selection =
                TextSelection.fromPosition(TextPosition(offset: _ctrl.text.length));
          }
          if (res.finalResult) setState(() => _listening = false);
        },
        listenMode: stt.ListenMode.confirmation,
        pauseFor: const Duration(seconds: 2),
        partialResults: true,
      );
    } catch (e) {
      debugPrint('Voice init: $e');
    }
  }

  // ── Core fix: calls LuminaCalendarService → sets pendingCalendarProvider ──

  Future<void> _submit() async {
    final text = _ctrl.text.trim();
    if (text.isEmpty || _loading) return;

    setState(() {
      _loading = true;
      _lastResponse = null;
    });

    try {
      final result = await LuminaCalendarService.parseRequest(ref, text);

      if (!mounted) return;

      if (result == null || result.changes.isEmpty) {
        setState(() {
          _lastResponse = result?.message ??
              "$kAssistantName couldn't find specific dates to update. Try something like "
              '"every Friday in April" or "turn off December 1st".';
        });
        return;
      }

      // Show preview sheet — user confirms before committing
      ref.read(pendingCalendarProvider.notifier).state = result;
      _ctrl.clear();
      if (!context.mounted) return;
      await _showPendingPreviewSheet(context, ref, result);
      if (mounted) setState(() => _lastResponse = result.message);
    } catch (e) {
      debugPrint('LuminaCalendarService error: $e');
      if (mounted) setState(() => _lastResponse = 'Error: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final autopilotOn = ref.watch(autopilotEnabledProvider);
    final schedules = ref.watch(schedulesProvider);
    final pending = ref.watch(pendingCalendarProvider);

    // Highlight the AI bar when schedule is empty and autopilot is off
    final bool showHighlight = schedules.isEmpty && !autopilotOn;

    return AnimatedBuilder(
      animation: _glowAnim,
      builder: (context, child) {
        final glowAlpha = showHighlight ? 0.25 + (_glowAnim.value * 0.35) : 0.0;
        return Container(
          decoration: showHighlight
              ? BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: [
                    BoxShadow(
                      color: NexGenPalette.cyan.withValues(alpha: glowAlpha),
                      blurRadius: 16,
                      spreadRadius: 2,
                    ),
                  ],
                )
              : null,
          child: child!,
        );
      },
      child: ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                NexGenPalette.cyan.withValues(alpha: showHighlight ? 0.18 : 0.12),
                NexGenPalette.violet.withValues(alpha: showHighlight ? 0.12 : 0.08),
              ],
            ),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
                color: NexGenPalette.cyan.withValues(alpha: showHighlight ? 0.55 : 0.35)),
          ),
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              // Header
              Row(children: [
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [NexGenPalette.violet, NexGenPalette.cyan],
                    ),
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(color: NexGenPalette.cyan.withValues(alpha: 0.35), blurRadius: 10),
                    ],
                  ),
                  child: const Icon(Icons.auto_awesome_rounded,
                      color: Colors.black, size: 16),
                ),
                const SizedBox(width: 8),
                Text(kAssistantName,
                    maxLines: 1,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: NexGenPalette.textHigh)),
                const SizedBox(width: 6),
                // +120 large-text slice: the subtitle yields to the card
                // width (it ran 126 px past a 320 pt card at 2.0x).
                Flexible(
                  child: Text('• Schedule Assistant',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: NexGenPalette.textMedium)),
                ),
              ]),

              const SizedBox(height: 10),

              // Input row
              Container(
                decoration: BoxDecoration(
                  color: NexGenPalette.matteBlack.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                      color: NexGenPalette.cyan.withValues(alpha: 0.4),
                      width: 1.5),
                ),
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                child: Row(
                  children: [
                    GestureDetector(
                      onTap: _toggleVoice,
                      child: Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: _listening
                              ? NexGenPalette.cyan.withValues(alpha: 0.2)
                              : NexGenPalette.gunmetal90,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: _listening
                                ? NexGenPalette.cyan
                                : NexGenPalette.line,
                          ),
                        ),
                        child: Icon(
                          _listening ? Icons.mic : Icons.mic_none,
                          color: _listening
                              ? NexGenPalette.cyan
                              : NexGenPalette.violet,
                          size: 18,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _ctrl,
                        minLines: 1,
                        maxLines: 2,
                        style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                            color: NexGenPalette.textHigh, fontSize: 15),
                        decoration: InputDecoration(
                          hintText: 'Schedule lights by date, week, or holiday…',
                          hintStyle: Theme.of(context)
                              .textTheme
                              .bodyMedium
                              ?.copyWith(
                                  color: NexGenPalette.textMedium, fontSize: 14),
                          border: InputBorder.none,
                          isDense: true,
                          contentPadding:
                              const EdgeInsets.symmetric(vertical: 4),
                        ),
                        onSubmitted: (_) => _submit(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _loading
                        ? SizedBox(
                            width: 34,
                            height: 34,
                            child: Padding(
                              padding: const EdgeInsets.all(6),
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: NexGenPalette.cyan),
                            ),
                          )
                        : GestureDetector(
                            onTap: _submit,
                            child: Container(
                              width: 34,
                              height: 34,
                              decoration: BoxDecoration(
                                color: NexGenPalette.cyan,
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(Icons.arrow_upward_rounded,
                                  size: 18, color: Colors.black),
                            ),
                          ),
                  ],
                ),
              ),

              // Lumina response / error
              if (_lastResponse != null) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: pending != null
                        ? NexGenPalette.amber.withValues(alpha: 0.1)
                        : NexGenPalette.gunmetal90,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: pending != null
                          ? NexGenPalette.amber.withValues(alpha: 0.4)
                          : NexGenPalette.line,
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        pending != null
                            ? Icons.pending_actions_rounded
                            : Icons.check_circle_outline_rounded,
                        size: 16,
                        color: pending != null
                            ? NexGenPalette.amber
                            : NexGenPalette.green,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _lastResponse!,
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(color: NexGenPalette.textHigh),
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: 10),

              // Quick-action chips
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: _quickActions
                    .map((q) => GestureDetector(
                          onTap: () => setState(() => _ctrl.text = q),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(
                              color: NexGenPalette.matteBlack,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: NexGenPalette.line),
                            ),
                            child: Text(q,
                                style: Theme.of(context)
                                    .textTheme
                                    .labelSmall
                                    ?.copyWith(
                                        color: NexGenPalette.textMedium,
                                        fontSize: 10)),
                          ),
                        ))
                    .toList(),
              ),

              // Autopilot toggle + baseline consent. Hidden in build 119.
              if (kAutopilotVisible) ...[
              const SizedBox(height: 10),
              // Autopilot toggle (unchanged from original)
              _AutopilotRow(),
              // Consent-gated daily warm-white baseline (pre-checked). Self-
              // hides when autopilot is off. Unchecking persists so a future
              // regeneration never re-adds the baseline.
              const _BaselineConsentTile(),
              ],
            ],
          ),
        ),
      ),
    ), // end AnimatedBuilder child (ClipRRect)
    ); // end AnimatedBuilder
  }
}

// ─── Baseline consent (daily warm-white) ──────────────────────────────────────
//
// Pre-checked option surfaced under the Autopilot toggle. Discloses that
// autopilot seeds a daily "warm white from sunset, off at sunrise" baseline —
// the schedule that silently turned users' lights off at sunrise. Unchecking
// persists (autopilotBaselineEnabled=false) so regeneration never re-adds it.
// It does NOT touch existing baseline schedules — those stay visible and
// deletable in the list. Self-hides when autopilot is off.
class _BaselineConsentTile extends ConsumerWidget {
  const _BaselineConsentTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(autopilotEnabledProvider)) return const SizedBox.shrink();
    final enabled = ref.watch(baselineWarmWhiteEnabledProvider);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: InkWell(
        onTap: () => ref
            .read(autopilotSettingsServiceProvider)
            .setBaselineWarmWhite(!enabled),
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                enabled
                    ? Icons.check_box_rounded
                    : Icons.check_box_outline_blank_rounded,
                size: 20,
                color: enabled ? NexGenPalette.cyan : NexGenPalette.textMedium,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Daily evening lighting',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: NexGenPalette.textHigh,
                          fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Warm white from sunset, off at sunrise',
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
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

// ─── Autopilot Row (extracted from original _AutopilotQuickToggle) ─────────────

class _AutopilotRow extends ConsumerWidget {
  const _AutopilotRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final autopilotEnabled = ref.watch(autopilotEnabledProvider);
    final autonomyLevel = ref.watch(autonomyLevelProvider);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: autopilotEnabled
            ? NexGenPalette.cyan.withValues(alpha: 0.1)
            : NexGenPalette.matteBlack.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: autopilotEnabled
              ? NexGenPalette.cyan.withValues(alpha: 0.3)
              : NexGenPalette.line,
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.smart_toy_rounded,
              color:
                  autopilotEnabled ? NexGenPalette.cyan : NexGenPalette.textMedium,
              size: 18),
          const SizedBox(width: 8),
          Text('Autopilot',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: autopilotEnabled
                      ? NexGenPalette.cyan
                      : NexGenPalette.textHigh)),
          if (autopilotEnabled) ...[
            const SizedBox(width: 10),
            _AutopilotModeChip(
              label: 'Suggest',
              selected: autonomyLevel == 1,
              onTap: () async => ref.read(autopilotSettingsServiceProvider).setAutonomyLevel(1),
            ),
            const SizedBox(width: 6),
            _AutopilotModeChip(
              label: 'Proactive',
              selected: autonomyLevel == 2,
              onTap: () async {
                final svc = ref.read(autopilotSettingsServiceProvider);
                await svc.setAutonomyLevel(2);
                await svc.generateAndPopulateSchedules();
              },
            ),
          ],
          const Spacer(),
          Transform.scale(
            scale: 0.8,
            child: CupertinoSwitch(
              value: autopilotEnabled,
              activeColor: NexGenPalette.cyan,
              onChanged: (v) async {
                await ref.read(autopilotSettingsServiceProvider).setEnabled(v);
              },
            ),
          ),
        ],
      ),
    );
  }
}

// ─── Empty States ─────────────────────────────────────────────────────────────

/// State 1: Autopilot OFF, no schedules — invite user to use Lumina AI.
class _AutopilotOffInvitation extends StatelessWidget {
  const _AutopilotOffInvitation();

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                NexGenPalette.cyan.withValues(alpha: 0.06),
                NexGenPalette.violet.withValues(alpha: 0.04),
              ],
            ),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: NexGenPalette.cyan.withValues(alpha: 0.2),
              width: 1,
            ),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          child: Column(
            children: [
              // Icon with gradient background
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      NexGenPalette.violet.withValues(alpha: 0.25),
                      NexGenPalette.cyan.withValues(alpha: 0.25),
                    ],
                  ),
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.auto_awesome_rounded,
                    color: NexGenPalette.cyan, size: 24),
              ),
              const SizedBox(height: 16),

              // Headline
              Text(
                'Your week is wide open',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: NexGenPalette.textHigh,
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(height: 6),

              // CTA pointing to Lumina AI bar
              ShaderMask(
                shaderCallback: (bounds) => LinearGradient(
                  colors: [NexGenPalette.cyan, NexGenPalette.violet],
                ).createShader(bounds),
                child: Text(
                  'Ask $kAssistantName to fill your week',
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                ),
              ),
              const SizedBox(height: 4),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.arrow_upward_rounded,
                      size: 14, color: NexGenPalette.cyan.withValues(alpha: 0.6)),
                  const SizedBox(width: 4),
                  Text(
                    'Use the $kAssistantName bar above',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: NexGenPalette.textMedium,
                        ),
                  ),
                ],
              ),

              const SizedBox(height: 18),

              // Example prompts
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: const [
                  _ExampleChip('"Warm white every night at sunset"'),
                  _ExampleChip('"Christmas week — red & green chase"'),
                ],
              ),

              // The "or … turn on Autopilot" nudge. Hidden in build 119.
              if (kAutopilotVisible) ...[
              const SizedBox(height: 18),

              // Divider with "or"
              Row(
                children: [
                  Expanded(child: Divider(color: NexGenPalette.line, height: 1)),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Text('or',
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: NexGenPalette.textMedium)),
                  ),
                  Expanded(child: Divider(color: NexGenPalette.line, height: 1)),
                ],
              ),

              const SizedBox(height: 14),

              // Autopilot nudge
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.smart_toy_rounded,
                      size: 16, color: NexGenPalette.textMedium),
                  const SizedBox(width: 6),
                  Text(
                    'Turn on Autopilot and let $kAssistantName handle it',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: NexGenPalette.textMedium,
                        ),
                  ),
                ],
              ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// State 2: Autopilot ON, schedule generation pending, in progress, or failed.
///
/// Drives off [autopilotGenerationStateProvider] for the *real* loading state
/// (loading / error / idle) and falls back to a "ready to generate" prompt
/// when idle. Auto-triggers a generation on first build if autopilot is on,
/// no schedules exist, no generation is in flight, and no error is set.
class _AutopilotGeneratingState extends ConsumerStatefulWidget {
  const _AutopilotGeneratingState();

  @override
  ConsumerState<_AutopilotGeneratingState> createState() =>
      _AutopilotGeneratingStateState();
}

class _AutopilotGeneratingStateState
    extends ConsumerState<_AutopilotGeneratingState> {
  bool _autoTriggered = false;

  void _maybeAutoTrigger() {
    if (_autoTriggered) return;
    final genState = ref.read(autopilotGenerationStateProvider);
    if (genState.status != AutopilotGenerationStatus.idle) return;

    // Only auto-trigger if schedule is actually empty. Skipping when items
    // already exist eliminates the duplicate-generation race where this
    // force:true auto-trigger ran on top of a successful boot-time regen.
    final schedules = ref.read(schedulesProvider);
    if (schedules.isNotEmpty) return;

    _autoTriggered = true;
    // Defer past the current build frame so we don't mutate provider state
    // while widgets are still building.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref
          .read(autopilotSettingsServiceProvider)
          .generateAndPopulateSchedules(force: true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final genState = ref.watch(autopilotGenerationStateProvider);
    final lastGenerated = ref.watch(autopilotLastGeneratedProvider);
    final bool isFirstRun = lastGenerated == null;

    // Compute next expected generation time (7 days after last successful run)
    final DateTime? nextFire = lastGenerated?.add(const Duration(days: 7));

    // Auto-kick a generation if we're idle and there are still no schedules.
    // Skip if there's an active error so the user has a chance to read it.
    if (genState.status == AutopilotGenerationStatus.idle) {
      _maybeAutoTrigger();
    }

    final isError = genState.hasError;
    final isLoading = genState.isLoading;

    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: isError
                  ? [
                      Colors.red.withValues(alpha: 0.10),
                      Colors.orange.withValues(alpha: 0.06),
                    ]
                  : [
                      NexGenPalette.cyan.withValues(alpha: 0.10),
                      NexGenPalette.violet.withValues(alpha: 0.06),
                    ],
            ),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isError
                  ? Colors.red.withValues(alpha: 0.4)
                  : NexGenPalette.cyan.withValues(alpha: 0.3),
              width: 1,
            ),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          child: Column(
            children: [
              // ── Status icon / progress ring ──
              SizedBox(
                width: 48,
                height: 48,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    if (isLoading)
                      SizedBox(
                        width: 48,
                        height: 48,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.5,
                          valueColor: AlwaysStoppedAnimation(
                            NexGenPalette.cyan.withValues(alpha: 0.7),
                          ),
                          backgroundColor: NexGenPalette.line,
                        ),
                      ),
                    Icon(
                      isError
                          ? Icons.error_outline_rounded
                          : Icons.smart_toy_rounded,
                      color:
                          isError ? Colors.red.shade300 : NexGenPalette.cyan,
                      size: 20,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),

              // ── Headline ──
              Text(
                isError
                    ? 'Couldn\u2019t generate schedule'
                    : (isLoading
                        ? 'Generating your schedule\u2026'
                        : 'Ready to generate your schedule'),
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: NexGenPalette.textHigh,
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(height: 8),

              // ── Subtext ──
              Text(
                isError
                    ? (genState.errorMessage ??
                        'Schedule generation failed. Please try again.')
                    : isFirstRun
                        ? '$kAssistantName is crafting your first lighting plan based on '
                            'your holidays, teams, and preferences.'
                        : '$kAssistantName is refreshing your weekly lighting plan.',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: NexGenPalette.textMedium,
                      height: 1.5,
                    ),
              ),
              const SizedBox(height: 16),

              // ── Retry button (error state only) ──
              if (isError) ...[
                FilledButton.icon(
                  onPressed: () {
                    ref
                        .read(autopilotSettingsServiceProvider)
                        .generateAndPopulateSchedules(force: true);
                  },
                  style: FilledButton.styleFrom(
                    backgroundColor: NexGenPalette.cyan,
                    foregroundColor: Colors.black,
                  ),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Try Again'),
                ),
                const SizedBox(height: 12),
              ],

              // ── Last generated / next refresh chip ──
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: NexGenPalette.cyan.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                      color: NexGenPalette.cyan.withValues(alpha: 0.2)),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (lastGenerated != null)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.history_rounded,
                              size: 14, color: NexGenPalette.cyan),
                          const SizedBox(width: 6),
                          Text(
                            'Last generated: ${_formatLastGenerated(lastGenerated)}',
                            style: Theme.of(context)
                                .textTheme
                                .labelSmall
                                ?.copyWith(
                                  color: NexGenPalette.cyan,
                                  fontWeight: FontWeight.w600,
                                ),
                          ),
                        ],
                      ),
                    if (lastGenerated != null) const SizedBox(height: 4),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.update_rounded,
                            size: 14, color: NexGenPalette.cyan),
                        const SizedBox(width: 6),
                        Text(
                          nextFire != null
                              ? 'Next refresh: ${_kMonthShort[nextFire.month]} ${nextFire.day}, ${nextFire.year}'
                              : 'Building your first week\u2026',
                          style: Theme.of(context)
                              .textTheme
                              .labelSmall
                              ?.copyWith(
                                color: NexGenPalette.cyan,
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                      ],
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

/// Format a last-generated timestamp as "Today" / "Yesterday" / "Apr 7, 2026".
String _formatLastGenerated(DateTime when) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final whenDay = DateTime(when.year, when.month, when.day);
  final diff = today.difference(whenDay).inDays;
  if (diff == 0) return 'Today';
  if (diff == 1) return 'Yesterday';
  return '${_kMonthShort[when.month]} ${when.day}, ${when.year}';
}

// ─── Manual Generate Button ──────────────────────────────────────────────────

/// Full-width primary CTA at the bottom of My Schedule. Forces a fresh
/// autopilot schedule generation, bypassing the weekly refresh gate. Reflects
/// the live state of [autopilotGenerationStateProvider] (idle / loading /
/// error) and surfaces success or failure via SnackBar.
class _GenerateThisWeekButton extends ConsumerWidget {
  const _GenerateThisWeekButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final genState = ref.watch(autopilotGenerationStateProvider);
    final isLoading = genState.isLoading;

    Future<void> handleTap() async {
      if (isLoading) return;
      final messenger = ScaffoldMessenger.of(context);
      final beforeStatus =
          ref.read(autopilotGenerationStateProvider).status;
      await ref
          .read(autopilotSettingsServiceProvider)
          .generateAndPopulateSchedules(force: true);
      if (!context.mounted) return;
      final afterState = ref.read(autopilotGenerationStateProvider);
      // Skipped because already in progress — no toast needed.
      if (beforeStatus == AutopilotGenerationStatus.loading) return;
      if (afterState.hasError) {
        messenger.showSnackBar(SnackBar(
          content: Text(
            afterState.errorMessage ??
                'Couldn\u2019t generate schedule. Try again.',
          ),
          backgroundColor: Colors.red.shade700,
        ));
      } else {
        messenger.showSnackBar(SnackBar(
          content: const Text('Schedule generated for this week.'),
          backgroundColor: Colors.green.shade700,
        ));
      }
    }

    return SafeArea(
      top: false,
      child: Padding(
        padding:
            EdgeInsets.fromLTRB(16, 8, 16, navBarTotalHeight(context) + 8),
        child: SizedBox(
          width: double.infinity,
          height: 52,
          child: FilledButton.icon(
            onPressed: isLoading ? null : handleTap,
            style: FilledButton.styleFrom(
              backgroundColor: NexGenPalette.cyan,
              foregroundColor: Colors.black,
              disabledBackgroundColor:
                  NexGenPalette.cyan.withValues(alpha: 0.4),
              disabledForegroundColor: Colors.black54,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              textStyle: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.3,
              ),
            ),
            icon: isLoading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      valueColor: AlwaysStoppedAnimation(Colors.black),
                    ),
                  )
                : const Icon(Icons.auto_awesome_rounded, size: 20),
            label: Text(
              isLoading
                  ? 'Generating\u2026'
                  : 'Generate This Week\u2019s Schedule',
            ),
          ),
        ),
      ),
    );
  }
}

class _ExampleChip extends StatelessWidget {
  final String text;
  const _ExampleChip(this.text);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: NexGenPalette.matteBlack.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: NexGenPalette.line),
      ),
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: NexGenPalette.textMedium,
              fontStyle: FontStyle.italic,
              fontSize: 11,
            ),
      ),
    );
  }
}

// ─── Shared small widgets ─────────────────────────────────────────────────────

class _NavBtn extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  const _NavBtn({required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 28,
        height: 28,
        decoration: BoxDecoration(
          color: NexGenPalette.matteBlack,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: NexGenPalette.line),
        ),
        child: Icon(icon, size: 18, color: NexGenPalette.textMedium),
      ),
    );
  }
}

class _LegendDot extends StatelessWidget {
  final Color color;
  final String label;
  const _LegendDot({required this.color, required this.label});

  @override
  Widget build(BuildContext context) {
    return Row(children: [
      Container(
          width: 6,
          height: 6,
          decoration: BoxDecoration(
              color: color, shape: BoxShape.circle,
              boxShadow: [BoxShadow(color: color.withValues(alpha: 0.5), blurRadius: 3)])),
      const SizedBox(width: 3),
      Text(label,
          style: TextStyle(
              color: NexGenPalette.textMedium, fontSize: 8, letterSpacing: 0.4)),
    ]);
  }
}

// ─── Schedule widgets ─────────────────────────────────────────────────────────
// _AutopilotModeChip, _AutopilotSetupSheet, _ScheduleCard, _ScheduleEditor,
// _DayChip, _DayCircleChip, _TimeWheel, _SolarEventPicker,
// PatternSelection, _PatternPickerRow, showScheduleEditor.
// The legacy _PatternPickerSheet / _AggregatedPatternGrid / _PatternTile grid
// was retired — "Choose a pattern" now opens the Explore library
// (LibraryBrowserScreen) in selection mode; see _PatternPickerRow.onPick.

class _AutopilotModeChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _AutopilotModeChip(
      {required this.label, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected
              ? NexGenPalette.cyan.withValues(alpha: 0.2)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
              color: selected ? NexGenPalette.cyan : NexGenPalette.line),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? NexGenPalette.cyan : NexGenPalette.textMedium,
            fontSize: 12,
            fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
          ),
        ),
      ),
    );
  }
}

/// Builds the [ScheduleItem] a Save/Update produces from the editor's resolved
/// fields. Pure and public so the write path is unit-testable in isolation.
///
/// The two load-bearing invariants live here:
///  • EDIT is in-place — [id] is the existing schedule's id (the caller passes
///    `editing?.id ?? <new id>`), so an update replaces the same doc and never
///    creates a duplicate.
///  • Design fidelity — a runPattern edit that did NOT re-pick a pattern keeps
///    the schedule's existing [ScheduleItem.wledPayload]; a re-pick uses the
///    freshly-picked payload; audio-reactive / brightness / power-off never
///    leak a stale design payload (they carry the existing one for round-trip
///    stability and let syncAll's branches own the applied state).
ScheduleItem composeEditedSchedule({
  required String id,
  required ScheduleItem? editing,
  required String timeLabel,
  required String? offTimeLabel,
  required List<String> days,
  required String actionLabel,
  required bool enabled,
  required bool isRunPattern,
  required bool useAudioReactive,
  required Map<String, dynamic>? pickedPayload,
  /// Roofline slice 2 — the picked design's id and kind (null for a catalog
  /// pattern). Read only when [pickedPayload] is set: a re-pick decides the
  /// design fields the way it decides the payload; no re-pick carries the
  /// schedule's own; any other action clears them.
  String? pickedDesignId,
  String? pickedPresetKind,
}) {
  final patternAction = isRunPattern && !useAudioReactive;
  final repicked = patternAction && pickedPayload != null;
  final carried = editing?.wledPayload;
  // Roofline slice 2 — a painted design's body (per-pixel / API-command) is
  // never carried into an action that cannot fire it: the sync refuses a
  // picture on anything but a design-kind schedule (it would fire dark), so
  // Turn Off / Brightness / React to Music drop it instead of round-tripping
  // it. Every other payload keeps today's round-trip rule.
  final carriedIsPicture =
      payloadCarriesPerPixel(carried) || isDesignApiPresetBody(carried);
  final wledPayload = patternAction
      ? (pickedPayload ?? carried)
      : (carriedIsPicture ? null : carried);
  final designId = !patternAction
      ? null
      : (repicked ? pickedDesignId : editing?.designId);
  final presetKind = !patternAction
      ? null
      : (repicked ? pickedPresetKind : editing?.presetKind);
  return ScheduleItem(
    id: id,
    timeLabel: timeLabel,
    offTimeLabel: offTimeLabel,
    repeatDays: days,
    actionLabel: actionLabel,
    enabled: enabled,
    wledPayload: wledPayload,
    presetId: editing?.presetId,
    useAudioReactive: useAudioReactive ? true : null,
    designId: designId,
    presetKind: presetKind,
  );
}

/// Root-navigator route name for the schedule pattern picker (the Explore
/// library opened in selection mode). Used to pop the whole picker stack back
/// to the editor once a design is chosen.
const String _kSchedulePatternPickerRoute = 'schedule-pattern-picker';

/// Opens the Schedule Editor bottom sheet.
void showScheduleEditor(
  BuildContext context,
  WidgetRef ref, {
  ScheduleItem? editing,
  PatternSelection? initialPattern,

  /// +112 (#124) — the day the editor was opened from (the day sheet).
  /// Pre-selects that weekday for a weekly schedule and that date for
  /// "Just this day". Replaces the dead `preselectedDayIndex`, which had no
  /// caller since the old week list was removed.
  String? dateKey,

  /// +112 (#124) — open in "Just this day" mode (the day sheet's action).
  bool justThisDay = false,
}) {
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => DraggableScrollableSheet(
      initialChildSize: 0.92,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      builder: (ctx, scroll) => _ScheduleEditor(
        editing: editing,
        initialPattern: initialPattern,
        scrollController: scroll,
        dateKey: dateKey,
        justThisDay: justThisDay,
      ),
    ),
  );
}

// ─── _ScheduleCard, _ScheduleEditor, and all supporting widgets ───────────────
// These are 100% unchanged from the original my_schedule_page.dart.

class _ScheduleCard extends ConsumerWidget {
  final ScheduleItem item;
  const _ScheduleCard({required this.item});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final timeFormat = ref.watch(timeFormatPreferenceProvider);
    // Build time display string. Any schedule with an off boundary shows BOTH
    // boundaries explicitly ("<on> → off at <off>") so the sunrise/evening OFF
    // that turns the lights off is never silent.
    final timeDisplay = formatScheduleWindow(
      item.timeLabel,
      item.hasOffTime ? item.offTimeLabel : null,
      timeFormat: timeFormat,
    );

    // Extract preview colors from WLED payload
    final previewColors = _extractStripColors(null, item.wledPayload);
    final effectId = _extractEffectId(item.wledPayload);
    final effectType = effectId != null ? effectTypeFromWledId(effectId) : EffectType.solid;
    final speed = _extractNormalized(item.wledPayload, 'sx');

    // Extract brightness from payload (top-level bri, 0-255)
    final payloadBri = item.wledPayload?['bri'];
    final briFraction = payloadBri is num ? (payloadBri / 255.0).clamp(0.0, 1.0) : 1.0;

    // Extract effect name from action label
    final effectName = item.actionLabel.startsWith('Pattern: ')
        ? item.actionLabel.substring(9)
        : null;

    // +112 (#124) — plain words: "Repeats every Tuesday", "Repeats every day".
    final recurrence = recurrenceCopy(item.repeatDays);

    return GestureDetector(
      // Tap the card to EDIT — opens the same create-editor pre-filled with
      // this schedule's values (single write path; the pencil icon does the
      // same). Previously this opened a read-only detail sheet, so users had
      // "no way to change" a schedule without finding the small pencil.
      onTap: () => showScheduleEditor(context, ref, editing: item),
      child: Column(
        children: [
          // Pixel strip above the identity card
          if (previewColors.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 0),
              child: ClipRRect(
                borderRadius: const BorderRadius.vertical(top: Radius.circular(12)),
                child: PixelStripPreview(
                  colors: previewColors,
                  effectType: effectType,
                  speed: speed,
                  brightness: briFraction,
                  pixelCount: 20,
                  height: 24,
                  borderRadius: 0,
                  backgroundColor: const Color(0xFF0A0E14),
                ),
              ),
            ),
          ScheduleIdentityCard(
            type: ScheduleEntryType.personalAutopilot,
            patternName: effectName ?? item.actionLabel,
            previewColors: previewColors,
            effectName: effectName != null ? item.actionLabel : null,
            timeLabel: timeDisplay,
            recurrenceLabel: recurrence,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: 'Edit',
                  onPressed: () => showScheduleEditor(context, ref, editing: item),
                  icon: const Icon(Icons.edit_rounded, color: Colors.white70, size: 18),
                  constraints: const BoxConstraints(minWidth: 32),
                  padding: EdgeInsets.zero,
                ),
                IconButton(
                  tooltip: 'Delete',
                  onPressed: () async {
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('Delete schedule?'),
                        content: const Text('This action cannot be undone.'),
                        actions: [
                          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
                          FilledButton.tonal(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Delete')),
                        ],
                      ),
                    );
                    if (ok == true) {
                      ref.read(schedulesProvider.notifier).remove(item.id);
                    }
                  },
                  icon: const Icon(Icons.delete_outline_rounded, color: Colors.white70, size: 18),
                  constraints: const BoxConstraints(minWidth: 32),
                  padding: EdgeInsets.zero,
                ),
                const SizedBox(width: 4),
                CupertinoSwitch(
                  value: item.enabled,
                  activeColor: NexGenPalette.cyan,
                  onChanged: (v) => ref.read(schedulesProvider.notifier).toggle(item.id, v),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ScheduleEditor extends ConsumerStatefulWidget {
  final ScheduleItem? editing;
  final ScrollController? scrollController;

  /// A design chosen elsewhere (Explore's "Save to schedule") to open a NEW
  /// schedule with. Nothing is sent to the controller by pre-selecting it.
  final PatternSelection? initialPattern;

  /// +112 (#124) — see [showScheduleEditor].
  final String? dateKey;
  final bool justThisDay;
  const _ScheduleEditor({
    this.editing,
    this.scrollController,
    this.initialPattern,
    this.dateKey,
    this.justThisDay = false,
  });
  @override
  ConsumerState<_ScheduleEditor> createState() => _ScheduleEditorState();
}

enum _TriggerType { specificTime, solarEvent }
enum _ActionType { powerOff, runPattern, brightness }

class _ScheduleEditorState extends ConsumerState<_ScheduleEditor> {
  // ON time settings
  _TriggerType _onTrigger = _TriggerType.specificTime;
  TimeOfDay _onTime = const TimeOfDay(hour: 19, minute: 0);
  String _onSolar = 'Sunset'; // 'Sunrise' or 'Sunset'

  // OFF time settings
  bool _hasOffTime = true; // Default to having an off time
  _TriggerType _offTrigger = _TriggerType.solarEvent;
  TimeOfDay _offTime = const TimeOfDay(hour: 23, minute: 0);
  String _offSolar = 'Sunrise'; // 'Sunrise' or 'Sunset'

  _ActionType _action = _ActionType.runPattern;
  double _brightness = 70; // percentage 0..100
  PatternSelection? _selectedPattern;
  bool _useAudioReactive = false;

  // D4 — channel scope. Both null = all channels, which is what every existing
  // schedule is and what a new one defaults to.
  List<int>? _channels;
  String? _controllerId;

  // Day selection represented as indices 0..6 => S M T W T F S
  final List<String> _dayLabelsShort = const ['S','M','T','W','T','F','S'];
  final List<String> _dayAbbr = const ['Sun','Mon','Tue','Wed','Thu','Fri','Sat'];
  late Set<int> _selectedDays;
  bool _enabled = true;

  // +112 (#124) — one night or a weekly routine. A date opened from the day
  // sheet pre-selects itself; the FAB defaults to weekly with "Just this
  // day" one tap away.
  ScheduleEditorMode _mode = ScheduleEditorMode.repeatsWeekly;
  late DateTime _date;

  @override
  void initState() {
    super.initState();
    // Defaults: all days (Daily) unless a specific day was preselected
    _selectedDays = {0, 1, 2, 3, 4, 5, 6};
    _enabled = true;
    final now = DateTime.now();
    _date = DateTime(now.year, now.month, now.day);
    // The field default for a NEW schedule's OFF boundary is solarEvent
    // ("off at sunrise"). With the solar flag off that default alone would
    // mint an unarmable schedule for a user who never touched the Solar
    // control — the same way the autopilot baseline did. Fall back to the
    // clock default (_offTime, 11:00 PM) instead. An EXISTING schedule is
    // hydrated below and keeps whatever it was saved with, so a stranded
    // solar schedule still opens showing its real setting. The same applies
    // on the simulated controller (review account / showroom demo), which
    // cannot arm solar at all: see scheduleSolarSelectableProvider.
    if (!ref.read(scheduleSolarSelectableProvider)) {
      _offTrigger = _TriggerType.specificTime;
    }
    if (widget.initialPattern != null) {
      _selectedPattern = widget.initialPattern;
      _action = _ActionType.runPattern;
    }
    // If editing an existing item, hydrate state from it.
    final editing = widget.editing;
    if (editing != null) {
      _enabled = editing.enabled;
      _channels = editing.channels;
      _controllerId = editing.controllerId;
      // Days
      final daysLower = editing.repeatDays.map((e) => e.toLowerCase()).toList(growable: false);
      if (daysLower.any((d) => d.contains('daily'))) {
        _selectedDays = {0, 1, 2, 3, 4, 5, 6};
      } else {
        _selectedDays.clear();
        for (int i = 0; i < 7; i++) {
          final label = _dayAbbr[i].toLowerCase();
          if (daysLower.contains(label)) _selectedDays.add(i);
        }
        if (_selectedDays.isEmpty) {
          _selectedDays = {1, 3, 5};
        }
      }
      // ON Trigger
      final tl = editing.timeLabel.trim().toLowerCase();
      if (tl == 'sunset' || tl == 'sunrise') {
        _onTrigger = _TriggerType.solarEvent;
        _onSolar = tl == 'sunrise' ? 'Sunrise' : 'Sunset';
      } else {
        _onTrigger = _TriggerType.specificTime;
        // +126 (f): the label is saved in the user's time format, so a
        // 24-hour account stores "17:30" — which the old AM/PM-only regex
        // never matched, and the editor re-opened on the 7:00 PM default.
        // parseTimeLabel reads both forms (the same parser the firing side
        // uses), so the wheel opens on the saved time either way.
        _onTime = timeOfDayFromLabel(editing.timeLabel) ?? _onTime;
      }
      // OFF Trigger
      _hasOffTime = editing.hasOffTime;
      if (editing.offTimeLabel != null) {
        final otl = editing.offTimeLabel!.trim().toLowerCase();
        if (otl == 'sunset' || otl == 'sunrise') {
          _offTrigger = _TriggerType.solarEvent;
          _offSolar = otl == 'sunrise' ? 'Sunrise' : 'Sunset';
        } else {
          _offTrigger = _TriggerType.specificTime;
          // +126 (f): same 24-hour re-open fix as the ON time above.
          _offTime = timeOfDayFromLabel(editing.offTimeLabel) ?? _offTime;
        }
      }
      // Action
      final a = editing.actionLabel.trim();
      final lower = a.toLowerCase();
      if (lower == 'react to music' || (editing.useAudioReactive == true)) {
        _action = _ActionType.runPattern;
        _useAudioReactive = true;
      } else if (lower.startsWith('pattern')) {
        _action = _ActionType.runPattern;
        final idx = a.indexOf(':');
        final name = (idx != -1 && idx + 1 < a.length) ? a.substring(idx + 1).trim() : a.replaceFirst(RegExp(r'^pattern', caseSensitive: false), '').trim();
        _selectedPattern = PatternSelection(
          id: 'existing',
          name: name,
          imageUrl: '',
          designId: widget.editing?.designId,
          presetKind: widget.editing?.presetKind,
        );
      } else if (lower.startsWith('brightness')) {
        _action = _ActionType.brightness;
        final mm = RegExp(r'(\d{1,3})%').firstMatch(lower);
        final val = int.tryParse(mm?.group(1) ?? '') ?? 70;
        _brightness = val.clamp(1, 100).toDouble();
      } else if (lower.contains('turn off')) {
        _action = _ActionType.powerOff;
      } else if (lower.contains('turn on')) {
        // Map "Turn On" to brightness 100%
        _action = _ActionType.brightness;
        _brightness = 100;
      }
      // Hydrate audio reactive state
      _useAudioReactive = editing.useAudioReactive ?? false;
    } else {
      final fromKey =
          widget.dateKey == null ? null : DateTime.tryParse(widget.dateKey!);
      if (fromKey != null) {
        _date = DateTime(fromKey.year, fromKey.month, fromKey.day);
        // DateTime.sunday == 7 → chip index 0.
        _selectedDays = {fromKey.weekday % 7};
        if (widget.justThisDay) _mode = ScheduleEditorMode.justThisDay;
      }
    }
  }

  /// +112 (#124) — "Just this day": ONE dated entry, the customer's own
  /// (type user, no source tag), written through the calendar notifier with
  /// the overwrite prompt, the Policy B refusal and pool-full REPORTED. The
  /// controller is never written from here; the lease manager arms the night
  /// on the home LAN (deferred, and said so, anywhere else).
  Future<void> _saveJustThisDay(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    void say(String text, {int seconds = 4}) => messenger.showSnackBar(
        SnackBar(content: Text(text), duration: Duration(seconds: seconds)));

    if (_useAudioReactive) {
      say("React to Music can't run on a single night — pick a pattern.");
      return;
    }
    if (_action == _ActionType.runPattern && _selectedPattern == null) {
      say('Choose a pattern to run');
      return;
    }
    if (_action == _ActionType.runPattern &&
        _selectedPattern?.wledPayload == null) {
      say("That pattern can't be saved for one night — pick it from Explore "
          'or My Designs.');
      return;
    }
    // Roofline slice 2 — a painted design is a weekly (nightly) schedule, not
    // a one-night lease: the lease path has none of the design gates
    // (composeDatedEntry and the lease manager refuse it too).
    if (_action == _ActionType.runPattern &&
        ((_selectedPattern?.isDesign ?? false) ||
            isDesignApiPresetBody(_selectedPattern?.wledPayload))) {
      say(designOneNightRefusedMessage(_selectedPattern!.name), seconds: 7);
      return;
    }
    final now = DateTime.now();
    if (_date.isBefore(DateTime(now.year, now.month, now.day))) {
      say('Pick today or a later day');
      return;
    }

    final profile = ref.read(currentUserProfileProvider).valueOrNull;
    final on = resolveDatedClock(
      trigger: _onTrigger == _TriggerType.specificTime
          ? clockFromTimeOfDay(_onTime)
          : _onSolar,
      date: _date,
      isEnd: false,
      latitude: profile?.latitude,
      longitude: profile?.longitude,
    );
    final off = _hasOffTime
        ? resolveDatedClock(
            trigger: _offTrigger == _TriggerType.specificTime
                ? clockFromTimeOfDay(_offTime)
                : _offSolar,
            date: _date,
            isEnd: true,
            latitude: profile?.latitude,
            longitude: profile?.longitude,
          )
        : null;
    // D4 — the composer refuses a painted design by throwing; the editor
    // shows that sentence instead of crashing on it (reachable now that the
    // picker hands painted designs to the schedule, A2).
    final composedEntry = composeDatedEntryOrRefusal(
      date: _date,
      action: switch (_action) {
        _ActionType.powerOff => DatedAction.powerOff,
        _ActionType.brightness => DatedAction.brightness,
        _ActionType.runPattern => DatedAction.runPattern,
      },
      onHhmm: on.hhmm,
      offHhmm: off?.hhmm,
      patternName: _selectedPattern?.name,
      patternPayload: _selectedPattern?.wledPayload,
      brightnessPercent: _brightness.round(),
      channels: _channels,
      controllerId: _controllerId,
    );
    if (composedEntry.refusal != null) {
      say(composedEntry.refusal!, seconds: 7);
      return;
    }
    final entry = composedEntry.entry!;

    final notifier = ref.read(calendarScheduleProvider.notifier);
    final refusals =
        gameDayRefusals(ref.read(calendarScheduleProvider), [entry]);
    if (refusals.isNotEmpty) {
      say(gameDayHoldsNightMessage(refusals.first.team));
      return;
    }
    var ack = false;
    final overwrites = notifier.findDatedOverwrites([entry]);
    if (overwrites.isNotEmpty) {
      final choice = await showDatedOverwriteDialog(context, overwrites);
      if (choice == DatedOverwriteChoice.cancel) return;
      ack = true;
      if (!context.mounted) return;
    }

    final outcome = await notifier.applyEntriesDetailed(
      [entry],
      overwriteAcknowledged: ack,
      noFreeSlots: NoFreeSlotsPolicy.drop,
    );
    if (!context.mounted) return;
    final when = formatDatedDate(_date);
    if (!outcome.ok) {
      say(outcome.message ??
          "Couldn't save that night. Check your connection and try again.");
      return;
    }
    if (outcome.dropped.isNotEmpty) {
      say("Couldn't save for $when — your controller's timer slots are full "
          'that night. Free a slot in My Schedule and try again.',
          seconds: 6);
      return;
    }
    final repo = ref.read(wledRepositoryProvider);
    final offLan = repo == null || !repoCanWriteCfg(repo);
    final solarNote = (on.fromSolar && !on.solarResolved) ||
            (off != null && off.fromSolar && !off.solarResolved)
        ? ' Set your home address in Settings for exact sun times.'
        : '';
    Navigator.of(context).pop();
    say(
      offLan
          ? 'Saved for $when. It will arm on your controller the next time '
              "you're on your home Wi-Fi.$solarNote"
          : 'Saved for $when.$solarNote',
      seconds: offLan || solarNote.isNotEmpty ? 6 : 3,
    );
  }

  /// The sentence under the date for a solar trigger — the resolved time for
  /// THAT day, or why it could not be resolved.
  String? _datedSolarNote() {
    final usesSolar = _onTrigger == _TriggerType.solarEvent ||
        (_hasOffTime && _offTrigger == _TriggerType.solarEvent);
    if (!usesSolar) return null;
    final profile = ref.watch(currentUserProfileProvider).valueOrNull;
    final parts = <String>[];
    var unresolved = false;
    if (_onTrigger == _TriggerType.solarEvent) {
      final c = resolveDatedClock(
          trigger: _onSolar,
          date: _date,
          isEnd: false,
          latitude: profile?.latitude,
          longitude: profile?.longitude);
      parts.add('$_onSolar is ${friendlyClock(c.hhmm)}');
      unresolved |= !c.solarResolved;
    }
    if (_hasOffTime && _offTrigger == _TriggerType.solarEvent) {
      final c = resolveDatedClock(
          trigger: _offSolar,
          date: _date,
          isEnd: true,
          latitude: profile?.latitude,
          longitude: profile?.longitude);
      parts.add('$_offSolar is ${friendlyClock(c.hhmm)}');
      unresolved |= !c.solarResolved;
    }
    final day = formatDatedDate(_date);
    return unresolved
        ? 'Set your home address in Settings for exact sun times on $day. '
            'Using ${parts.join(' and ')} for now.'
        : 'On $day, ${parts.join(' and ')}. A one-night schedule uses the '
            'clock time.';
  }

  /// +126 (g): the sentence under the wheels, from the editor's current
  /// values — the labels the Save button would write, in the account's time
  /// format, and [offFallsNextDay] over a throwaway item built from them.
  String _windowSentence() {
    final timeFormat = ref.read(timeFormatPreferenceProvider);
    final onLabel = _onTrigger == _TriggerType.specificTime
        ? formatTimeOfDay(_onTime, timeFormat: timeFormat)
        : _onSolar;
    final offLabel = _hasOffTime
        ? (_offTrigger == _TriggerType.specificTime
            ? formatTimeOfDay(_offTime, timeFormat: timeFormat)
            : _offSolar)
        : null;
    final probe = ScheduleItem(
      id: 'probe',
      timeLabel: onLabel,
      offTimeLabel: offLabel,
      repeatDays: const [],
      actionLabel: '',
      enabled: true,
    );
    return scheduleWindowSentence(
      onLabel: onLabel,
      offLabel: offLabel,
      offNextDay: offFallsNextDay(probe),
      timeFormat: timeFormat,
    );
  }

  @override
  Widget build(BuildContext context) {
    final schedules = ref.watch(schedulesProvider);
    // Solar gate: with the flag off, schedule_sync REFUSES any schedule that
    // has a sunrise/sunset boundary, so offering it here invites the user into
    // a configuration that cannot arm. Disable rather than remove the segment:
    // an EXISTING solar schedule initialises `_onTrigger`/`_offTrigger` to
    // solarEvent, and a SegmentedButton whose selected value is absent from its
    // segments asserts. Disabled-but-present also leaves 'Time' selectable, so
    // an affected user can convert a stranded solar schedule in place instead
    // of deleting and recreating it. Also disabled on the simulated
    // controller, which has no location or clock to compute sunrise from.
    final solarEnabled = ref.watch(scheduleSolarSelectableProvider);
    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 250),
          decoration: BoxDecoration(color: NexGenPalette.gunmetal90, border: Border(top: BorderSide(color: NexGenPalette.line)), boxShadow: [
            BoxShadow(color: NexGenPalette.cyan.withValues(alpha: 0.06), blurRadius: 20),
          ]),
          child: SafeArea(
            top: false,
            child: ListView(
              controller: widget.scrollController,
              // Bottom padding clears the glass dock nav bar overlay.
              // The dock sits in the parent Stack and is NOT pushed aside
              // by modal sheets opened from the inner navigator, so the
              // last action button (Save/Delete) would otherwise sit
              // behind the dock when the sheet is fully expanded.
              // Use navBarTotalHeight(context) so devices with a home
              // indicator / gesture nav also clear their safe area — a bare
              // constant would miss the bottom inset.
              padding: EdgeInsets.fromLTRB(16, 16, 16, navBarTotalHeight(context) + 16),
              children: [
                Row(children: [
                  // Close affordance — DraggableScrollableSheet at 92% height
                  // makes drag-to-dismiss / tap-outside hard to discover, so
                  // give the user an explicit way back to the schedule list.
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                    tooltip: 'Close',
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                  ),
                  const SizedBox(width: 8),
                  // +126 (g): wraps instead of overflowing — at 320 pt and
                  // 1.6x text the title plus the switch were 41 px too wide.
                  Expanded(
                    child: Text(
                      widget.editing == null ? 'New Schedule' : 'Edit Schedule',
                      style: Theme.of(context).textTheme.titleLarge,
                      softWrap: true,
                    ),
                  ),
                  const SizedBox(width: 8),
                  CupertinoSwitch(value: _enabled, activeColor: NexGenPalette.cyan, onChanged: (v) => setState(() => _enabled = v)),
                ]),
                const SizedBox(height: 16),

                // +112 (#124) — one night or weekly. Editing an existing row
                // keeps its kind; only a NEW schedule chooses.
                if (widget.editing == null) ...[
                  ScheduleModeToggle(
                    mode: _mode,
                    onChanged: (m) => setState(() => _mode = m),
                  ),
                  const SizedBox(height: 16),
                ],

                // ON TIME Section
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: NexGenPalette.cyan.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: NexGenPalette.cyan.withValues(alpha: 0.3)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.power_settings_new_rounded, color: NexGenPalette.cyan, size: 20),
                          const SizedBox(width: 8),
                          Text('Turn On', style: Theme.of(context).textTheme.titleMedium?.copyWith(color: NexGenPalette.cyan, fontWeight: FontWeight.w600)),
                        ],
                      ),
                      const SizedBox(height: 12),
                      SegmentedButton<_TriggerType>(
                        segments: [
                          const ButtonSegment(value: _TriggerType.specificTime, icon: Icon(Icons.schedule_rounded, size: 18), label: Text('Time')),
                          ButtonSegment(value: _TriggerType.solarEvent, enabled: solarEnabled, icon: const Icon(Icons.wb_sunny_rounded, size: 18), label: const Text('Solar')),
                        ],
                        selected: {_onTrigger},
                        style: ButtonStyle(
                          visualDensity: VisualDensity.compact,
                          backgroundColor: WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.selected) ? NexGenPalette.cyan.withValues(alpha: 0.16) : Colors.transparent),
                          foregroundColor: WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.selected) ? NexGenPalette.cyan : NexGenPalette.textHigh),
                          side: WidgetStatePropertyAll(BorderSide(color: NexGenPalette.line)),
                        ),
                        onSelectionChanged: (s) => setState(() => _onTrigger = s.first),
                      ),
                      const SizedBox(height: 12),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 200),
                        child: _onTrigger == _TriggerType.specificTime
                            ? _TimeWheel(key: const ValueKey('on_time'), initial: _onTime, onChanged: (t) => setState(() => _onTime = t))
                            : _SolarEventPicker(key: const ValueKey('on_solar'), selected: _onSolar, onChanged: (s) => setState(() => _onSolar = s)),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 16),

                // OFF TIME Section
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: _hasOffTime ? NexGenPalette.violet.withValues(alpha: 0.08) : Colors.transparent,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: _hasOffTime ? NexGenPalette.violet.withValues(alpha: 0.3) : NexGenPalette.line),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.power_off_rounded, color: _hasOffTime ? NexGenPalette.violet : NexGenPalette.textMedium, size: 20),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text('Turn Off', style: Theme.of(context).textTheme.titleMedium?.copyWith(
                              color: _hasOffTime ? NexGenPalette.violet : NexGenPalette.textMedium,
                              fontWeight: FontWeight.w600,
                            )),
                          ),
                          CupertinoSwitch(
                            value: _hasOffTime,
                            activeColor: NexGenPalette.violet,
                            onChanged: (v) => setState(() => _hasOffTime = v),
                          ),
                        ],
                      ),
                      if (_hasOffTime) ...[
                        const SizedBox(height: 12),
                        SegmentedButton<_TriggerType>(
                          segments: [
                            const ButtonSegment(value: _TriggerType.specificTime, icon: Icon(Icons.schedule_rounded, size: 18), label: Text('Time')),
                            ButtonSegment(value: _TriggerType.solarEvent, enabled: solarEnabled, icon: const Icon(Icons.wb_sunny_rounded, size: 18), label: const Text('Solar')),
                          ],
                          selected: {_offTrigger},
                          style: ButtonStyle(
                            visualDensity: VisualDensity.compact,
                            backgroundColor: WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.selected) ? NexGenPalette.violet.withValues(alpha: 0.16) : Colors.transparent),
                            foregroundColor: WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.selected) ? NexGenPalette.violet : NexGenPalette.textHigh),
                            side: WidgetStatePropertyAll(BorderSide(color: NexGenPalette.line)),
                          ),
                          onSelectionChanged: (s) => setState(() => _offTrigger = s.first),
                        ),
                        const SizedBox(height: 12),
                        AnimatedSwitcher(
                          duration: const Duration(milliseconds: 200),
                          child: _offTrigger == _TriggerType.specificTime
                              ? _TimeWheel(key: const ValueKey('off_time'), initial: _offTime, onChanged: (t) => setState(() => _offTime = t))
                              : _SolarEventPicker(key: const ValueKey('off_solar'), selected: _offSolar, onChanged: (s) => setState(() => _offSolar = s)),
                        ),
                      ],
                    ],
                  ),
                ),

                // +126 (g): what the wheels above add up to, in plain words.
                // Rebuilt from the same values the Save button writes, with
                // the firing side's own overnight rule, so this line and the
                // timers cannot disagree about which day the lights go off.
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    _windowSentence(),
                    key: const ValueKey('schedule-window-sentence'),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: NexGenPalette.textMedium,
                        ),
                    softWrap: true,
                  ),
                ),

                const SizedBox(height: 16),
                if (_mode == ScheduleEditorMode.justThisDay) ...[
                  // +112 (#124) — the ONE day this runs on, with a day /
                  // month / year picker, and the resolved sun time when a
                  // solar trigger is chosen (a dated timer takes a clock time).
                  ScheduleDateRow(
                    date: _date,
                    onChanged: (d) => setState(() => _date = d),
                  ),
                  if (_datedSolarNote() case final note?)
                    DatedScheduleNote(text: note),
                ] else ...[
                  Text('Repeat Days', style: Theme.of(context).textTheme.labelLarge),
                  const SizedBox(height: 8),
                  Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                    for (int i = 0; i < 7; i++)
                      _DayCircleChip(
                        label: _dayLabelsShort[i],
                        selected: _selectedDays.contains(i),
                        onTap: () => setState(() {
                          if (_selectedDays.contains(i)) {
                            _selectedDays.remove(i);
                          } else {
                            _selectedDays.add(i);
                          }
                        }),
                      ),
                  ]),
                  const SizedBox(height: 6),
                  DatedScheduleNote(
                    text: recurrenceCopy(
                        [for (final i in _selectedDays) _dayAbbr[i]]),
                  ),
                ],

                // D4 — channel scope. Self-hides on a single-channel
                // controller, so the common install sees no new chrome.
                const SizedBox(height: 16),
                ChannelScopePicker(
                  channels: _channels,
                  onChanged: (sel) => setState(() {
                    _channels = sel.channels;
                    _controllerId = sel.controllerId;
                  }),
                ),

                const SizedBox(height: 16),
                // D4 — slot accounting, visible BEFORE the save rather than as
                // a failure after it.
                TimerSlotMeter(editingId: widget.editing?.id),

                const SizedBox(height: 16),
                Text('Action', style: Theme.of(context).textTheme.labelLarge),
                const SizedBox(height: 8),
                DropdownButtonFormField<_ActionType>(
                  value: _action,
                  decoration: const InputDecoration(prefixIcon: Icon(Icons.bolt_rounded), labelText: 'What should the lights do?'),
                  items: const [
                    DropdownMenuItem(value: _ActionType.powerOff, child: Text('Turn Off')),
                    DropdownMenuItem(value: _ActionType.runPattern, child: Text('Run Pattern')),
                    DropdownMenuItem(value: _ActionType.brightness, child: Text('Set Brightness')),
                  ],
                  onChanged: (v) => setState(() => _action = v ?? _action),
                ),
                const SizedBox(height: 12),
                // React to Music toggle — only shown when audio reactivity is
                // available on the connected controller and action is runPattern
                if (_action == _ActionType.runPattern)
                  Builder(builder: (context) {
                    final ip = ref.watch(selectedDeviceIpProvider);
                    if (ip == null) return const SizedBox.shrink();
                    final capAsync = ref.watch(audioCapabilityProvider(ip));
                    return capAsync.maybeWhen(
                      data: (cap) {
                        if (!cap.isSupported) return const SizedBox.shrink();
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                            decoration: BoxDecoration(
                              color: _useAudioReactive
                                  ? NexGenPalette.cyan.withValues(alpha: 0.08)
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: _useAudioReactive
                                    ? NexGenPalette.cyan.withValues(alpha: 0.3)
                                    : NexGenPalette.line,
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(Icons.mic, size: 20, color: _useAudioReactive ? NexGenPalette.cyan : NexGenPalette.textMedium),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'React to Music',
                                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                                          color: _useAudioReactive ? NexGenPalette.cyan : NexGenPalette.textHigh,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      Text(
                                        'Use a random audio-reactive effect',
                                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                          color: NexGenPalette.textMedium,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                CupertinoSwitch(
                                  value: _useAudioReactive,
                                  activeColor: NexGenPalette.cyan,
                                  onChanged: (v) => setState(() => _useAudioReactive = v),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                      orElse: () => const SizedBox.shrink(),
                    );
                  }),
                if (_action == _ActionType.runPattern && !_useAudioReactive)
                  _PatternPickerRow(
                    selection: _selectedPattern,
                    onPick: () async {
                      // Open the CURRENT Explore Designs library (top-level
                      // catalog + My Designs) in SELECTION mode, replacing the
                      // retired _PatternPickerSheet.
                      //
                      // "+ My Designs" is TRUE as of the tree change: this
                      // opens nodeId: null, whose children are the node tree's
                      // roots, and My Designs is now one of them. It was NOT
                      // true before — My Designs was synthesised only into the
                      // PatternCategory list, which this screen never reads, so
                      // the picker could not reach a saved design at all and
                      // LibraryBrowserScreen._returnSavedDesignSelection was
                      // unreachable from here (audit/MY_DESIGNS_AUDIT.md §2b.5
                      // item 3). The comment was aspirational; the code caught
                      // up to it rather than the reverse. Nothing on this
                      // screen changed — the selection callback already handled
                      // saved designs.
                      //
                      // Pushed on the root navigator
                      // (above this editor sheet, self-contained drill-down —
                      // same mechanism Game Day uses). onDesignSelected returns
                      // the chosen design; we dismiss the whole picker stack and
                      // store it exactly as the old sheet did.
                      final rootNav = Navigator.of(context, rootNavigator: true);
                      LibraryDesignSelection? sel;
                      await rootNav.push(MaterialPageRoute(
                        settings:
                            const RouteSettings(name: _kSchedulePatternPickerRoute),
                        builder: (_) => LibraryBrowserScreen(
                          nodeId: null,
                          saveDestinationLabel: 'schedule',
                          onDesignSelected: (s) {
                            sel = s;
                            rootNav.popUntil((r) =>
                                r.settings.name == _kSchedulePatternPickerRoute);
                            rootNav.pop();
                          },
                        ),
                      ));
                      if (!mounted) return;
                      if (sel != null) {
                        setState(() => _selectedPattern = PatternSelection(
                              id: sel!.id,
                              name: sel!.name,
                              imageUrl: sel!.imageUrl,
                              wledPayload: sel!.wledPayload,
                              designId: sel!.designId,
                              presetKind: sel!.presetKind,
                            ));
                      }
                    },
                  ),
                // Roofline slice 2 — a painted design on the schedule: say
                // what will be saved to the controller and what to do when
                // the roofline changes.
                if (_action == _ActionType.runPattern &&
                    !_useAudioReactive &&
                    (_selectedPattern?.isDesign ?? false))
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      kDesignScheduleHelperCopy,
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: NexGenPalette.textMedium),
                    ),
                  ),
                if (_action == _ActionType.brightness)
                  Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      const Icon(Icons.brightness_6_rounded, size: 18, color: Colors.white70),
                      const SizedBox(width: 8),
                      Text('Brightness: ${_brightness.round()}%', style: Theme.of(context).textTheme.labelMedium),
                    ]),
                    Slider(
                      value: _brightness,
                      min: 1,
                      max: 100,
                      activeColor: NexGenPalette.cyan,
                      onChanged: (v) => setState(() => _brightness = v),
                    ),
                  ]),
                const SizedBox(height: 20),
                // Delete button (only when editing existing schedule)
                if (widget.editing != null) ...[
                  OutlinedButton.icon(
                    onPressed: () async {
                      final confirmed = await showDialog<bool>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          backgroundColor: NexGenPalette.gunmetal90,
                          title: const Text('Delete Schedule?'),
                          content: const Text('This action cannot be undone.'),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.of(ctx).pop(false),
                              child: const Text('Cancel'),
                            ),
                            FilledButton(
                              onPressed: () => Navigator.of(ctx).pop(true),
                              style: FilledButton.styleFrom(
                                backgroundColor: Colors.red.shade700,
                              ),
                              child: const Text('Delete'),
                            ),
                          ],
                        ),
                      );
                      if (confirmed == true) {
                        ref.read(schedulesProvider.notifier).remove(widget.editing!.id);
                        if (context.mounted) {
                          Navigator.of(context).pop();
                        }
                      }
                    },
                    icon: const Icon(Icons.delete_outline_rounded),
                    label: const Text('Delete Schedule'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.red.shade400,
                      side: BorderSide(color: Colors.red.shade400),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                FilledButton(
                  onPressed: () async {
                    // +112 (#124) — "Just this day" writes a dated entry and
                    // never touches the recurring pool below.
                    if (widget.editing == null &&
                        _mode == ScheduleEditorMode.justThisDay) {
                      await _saveJustThisDay(context);
                      return;
                    }
                    // Limit enforcement
                    if (widget.editing == null && schedules.length >= 20) {
                      await showDialog<void>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          title: const Text('Maximum limit reached.'),
                          content: const Text('You can have up to 20 schedules.'),
                          actions: [TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('OK'))],
                        ),
                      );
                      return;
                    }
                    if (_selectedDays.isEmpty) {
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Select at least one day')));
                      return;
                    }
                    if (_action == _ActionType.runPattern && !_useAudioReactive && _selectedPattern == null) {
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Choose a pattern to run')));
                      return;
                    }

                    // Use the original ID when editing, or generate a new one
                    final id = widget.editing?.id ?? 'sch-${DateTime.now().millisecondsSinceEpoch}';
                    final timeFormat = ref.read(timeFormatPreferenceProvider);
                    final timeLabel = _onTrigger == _TriggerType.specificTime
                        ? formatTimeOfDay(_onTime, timeFormat: timeFormat)
                        : _onSolar;
                    final offTimeLabel = _hasOffTime
                        ? (_offTrigger == _TriggerType.specificTime
                            ? formatTimeOfDay(_offTime, timeFormat: timeFormat)
                            : _offSolar)
                        : null;
                    final days = _selectedDays.map((i) => _dayAbbr[i]).toList(growable: false);

                    // BUG-CLOCK-1: non-blocking clock-health warning before
                    // save. Uses the cached health (no fetch); a solar schedule
                    // (sunrise/sunset) additionally surfaces LOCATION_UNSET.
                    final creatingSolar = isSolarTimeLabel(timeLabel) ||
                        isSolarTimeLabel(offTimeLabel);
                    final clockOk = await maybeWarnClockBeforeSave(
                      context,
                      ref.read(clockHealthProvider).valueOrNull,
                      creatingSolar: creatingSolar,
                    );
                    if (!clockOk) return;
                    if (!context.mounted) return;

                    String actionLabel;
                    switch (_action) {
                      case _ActionType.powerOff:
                        actionLabel = 'Turn Off';
                        break;
                      case _ActionType.runPattern:
                        actionLabel = _useAudioReactive
                            ? 'React to Music'
                            : 'Pattern: ${_selectedPattern!.name}';
                        break;
                      case _ActionType.brightness:
                        actionLabel = 'Brightness: ${_brightness.round()}%';
                        break;
                    }

                    // Single write-path construction (pure + unit-tested):
                    // preserves the id for in-place edit (no duplicate) and the
                    // design-payload fallback rules. See composeEditedSchedule.
                    final composed = composeEditedSchedule(
                      id: id, // widget.editing?.id when editing → same doc
                      editing: widget.editing,
                      timeLabel: timeLabel,
                      offTimeLabel: offTimeLabel,
                      days: days,
                      actionLabel: actionLabel,
                      enabled: _enabled,
                      isRunPattern: _action == _ActionType.runPattern,
                      useAudioReactive: _useAudioReactive,
                      pickedPayload: _selectedPattern?.wledPayload,
                      pickedDesignId: _selectedPattern?.designId,
                      pickedPresetKind: _selectedPattern?.presetKind,
                    );
                    // D4/D1 — scope rides the model AND the sidecar (the
                    // repository writes the sidecar from these fields).
                    // Roofline slice 2 — a painted design names every bus in
                    // its own body (a left-out channel is dark by the body),
                    // so a design schedule carries no channel scope.
                    final item = composed.copyWith(
                      channels: _channels,
                      controllerId: _controllerId,
                      clearScope: _channels == null || composed.isDesignApiPreset,
                    );

                    // D4 — refuse BEFORE the write when the pool is full,
                    // naming what is holding the slots. The old behaviour saved
                    // to Firestore and only then reported "8/8, delete an old
                    // schedule", after the fact and naming nothing.
                    // One sunrise row and one sunset row on the controller:
                    // refuse a second sunset (or sunrise) look, and a Sunrise
                    // ON while the daily sunrise-off owns that row — here, in
                    // words, instead of a silent "not armed" at the next sync.
                    final sunRefusal = sunScheduleSaveRefusal(
                      candidate: item,
                      schedules: ref.read(schedulesProvider),
                      editingId: widget.editing?.id,
                      sunriseOffOn: ref.read(sunriseOffEnabledProvider),
                    );
                    // Roofline slice 2 — the per-account cap on painted
                    // designs (owner decision 5), judged here with the
                    // editing id so editing one of four keeps working; the
                    // notifier backstops it.
                    final designRefusal = sunRefusal ??
                        designScheduleCountRefusal(
                          candidate: item,
                          schedules: ref.read(schedulesProvider),
                          editingId: widget.editing?.id,
                        );
                    if (designRefusal != null) {
                      await showDialog<void>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          title: const Text("Can't save this schedule"),
                          content: Text(designRefusal),
                          actions: [
                            TextButton(
                                onPressed: () => Navigator.of(ctx).pop(),
                                child: const Text('OK')),
                          ],
                        ),
                      );
                      return;
                    }
                    if (!context.mounted) return;

                    if (!await confirmSlotCapacity(context, ref,
                        candidate: item, editingId: widget.editing?.id)) {
                      return;
                    }
                    if (!context.mounted) return;

                    try {
                      if (widget.editing == null) {
                        await ref.read(schedulesProvider.notifier).add(item);
                      } else {
                        await ref.read(schedulesProvider.notifier).update(item);
                      }
                      if (context.mounted) {
                        Navigator.of(context).pop();
                      }
                    } catch (e) {
                      debugPrint('Schedule save/update failed: $e');
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('Failed to save schedule: $e')),
                        );
                      }
                    }
                  },
                  child: Text(widget.editing == null ? 'Save Schedule' : 'Update Schedule'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

}

// Circular single-letter day chip used in editor
class _DayCircleChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _DayCircleChip({required this.label, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final bg = selected ? NexGenPalette.cyan.withValues(alpha: 0.18) : Colors.transparent;
    final border = selected ? NexGenPalette.cyan : NexGenPalette.line;
    final color = selected ? NexGenPalette.cyan : NexGenPalette.textMedium;
    return InkWell(
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: Container(
        width: 40,
        height: 40,
        alignment: Alignment.center,
        decoration: ShapeDecoration(shape: CircleBorder(side: BorderSide(color: border, width: 1.2)), color: bg),
        child: Text(label, style: Theme.of(context).textTheme.labelLarge?.copyWith(color: color)),
      ),
    );
  }
}

// Time wheel picker wrapper
class _TimeWheel extends StatelessWidget {
  final TimeOfDay initial;
  final ValueChanged<TimeOfDay> onChanged;
  const _TimeWheel({super.key, required this.initial, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 180,
      child: CupertinoDatePicker(
        mode: CupertinoDatePickerMode.time,
        initialDateTime: DateTime(2020, 1, 1, initial.hour, initial.minute),
        use24hFormat: false,
        onDateTimeChanged: (dt) => onChanged(TimeOfDay(hour: dt.hour, minute: dt.minute)),
      ),
    );
  }
}

class _SolarEventPicker extends StatelessWidget {
  final String selected;
  final ValueChanged<String> onChanged;
  const _SolarEventPicker({super.key, required this.selected, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    Widget buildBtn(String label, IconData icon) => Expanded(
      child: InkWell(
        onTap: () => onChanged(label),
        child: Container(
          height: 56,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: selected == label ? NexGenPalette.cyan : NexGenPalette.line, width: 1.2),
            color: selected == label ? NexGenPalette.cyan.withValues(alpha: 0.12) : Colors.transparent,
          ),
          alignment: Alignment.center,
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(icon, color: selected == label ? NexGenPalette.cyan : NexGenPalette.textHigh),
            const SizedBox(width: 8),
            Text(label, style: Theme.of(context).textTheme.titleMedium?.copyWith(color: selected == label ? NexGenPalette.cyan : NexGenPalette.textHigh)),
          ]),
        ),
      ),
    );

    return Row(children: [
      buildBtn('Sunrise', Icons.wb_sunny_outlined),
      const SizedBox(width: 12),
      buildBtn('Sunset', Icons.wb_sunny_rounded),
    ]);
  }
}

// Holds selected pattern info for the editor
class PatternSelection {
  final String id;
  final String name;
  final String imageUrl;

  /// Full WLED state to apply when this pattern fires as a schedule — the raw
  /// design payload returned by the Explore library in selection mode
  /// ([LibraryDesignSelection.wledPayload], already on:true + bri + seg) at the
  /// moment the user picks it. Carrying this through the
  /// selection boundary is what lets [ScheduleSyncService.syncAll] psave a
  /// real preset instead of arming a timer macro that points at nothing.
  /// Null only for the legacy "existing" hydration case (editing a schedule
  /// without re-picking), where the editor falls back to the schedule's
  /// already-saved payload.
  final Map<String, dynamic>? wledPayload;

  /// Roofline slice 2 — set when the pick is a PAINTED design: [wledPayload]
  /// is then the API-command preset body and these are the design's id and
  /// `kSchedulePresetKindApi`, carried onto the schedule as design_id /
  /// preset_kind. Hydrated from the schedule being edited so the editor
  /// still knows a design schedule when nothing is re-picked.
  final String? designId;
  final String? presetKind;

  const PatternSelection({
    required this.id,
    required this.name,
    required this.imageUrl,
    this.wledPayload,
    this.designId,
    this.presetKind,
  });

  /// True when this selection is a painted design (an API-command preset).
  bool get isDesign => presetKind == kSchedulePresetKindApi;
}

class _PatternPickerRow extends StatelessWidget {
  final PatternSelection? selection;
  final VoidCallback onPick;
  const _PatternPickerRow({required this.selection, required this.onPick});

  @override
  Widget build(BuildContext context) {
    return Row(children: [
      Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(border: Border.all(color: NexGenPalette.line), borderRadius: BorderRadius.circular(12)),
          child: Row(children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
                child: Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(color: NexGenPalette.matteBlack.withValues(alpha: 0.2)),
                  child: selection == null || selection!.imageUrl.isEmpty
                      ? Icon(Icons.image_rounded, color: NexGenPalette.textMedium)
                      : Image.network(selection!.imageUrl, fit: BoxFit.cover),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(selection?.name ?? 'Choose a pattern', maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: NexGenPalette.textHigh)),
            ),
          ]),
        ),
      ),
      const SizedBox(width: 12),
      FilledButton.tonal(onPressed: onPick, child: const Text('Pick')),
    ]);
  }
}

