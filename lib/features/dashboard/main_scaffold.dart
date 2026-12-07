import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:nexgen_command/app_providers.dart';
import 'package:nexgen_command/app_router.dart';
import 'package:nexgen_command/features/demo/demo_lead_service.dart';
import 'package:nexgen_command/features/demo/demo_providers.dart';
import 'package:nexgen_command/features/geofence/geofence_monitor.dart';
import 'package:nexgen_command/features/simple/simple_providers.dart';
import 'package:nexgen_command/features/onboarding/feature_tour.dart';
import 'package:nexgen_command/features/site/controllers_providers.dart';
import 'package:nexgen_command/features/site/controller_choice_prompt.dart';
import 'package:nexgen_command/features/wled/base_ladder_repair_providers.dart'
    show ladderBusChangeWatchProvider;
import 'package:nexgen_command/features/site/user_profile_providers.dart';
import 'package:nexgen_command/features/wled/wled_providers.dart';
import 'package:nexgen_command/widgets/installer_mode_banner.dart';
import 'package:nexgen_command/widgets/navigation/navigation.dart';
import 'package:nexgen_command/features/autopilot/game_day_autopilot_providers.dart';
import 'package:nexgen_command/features/autopilot/team_priority_repopulate.dart';
import 'package:nexgen_command/features/sports_alerts/services/foreground_celebration_providers.dart';
import 'package:nexgen_command/features/neighborhood/providers/sync_event_providers.dart';
import 'package:nexgen_command/features/schedule/calendar_entry_lease_manager.dart';
import 'package:nexgen_command/services/autopilot_notification_service.dart';
import 'package:nexgen_command/services/autopilot_scheduler.dart';
import 'package:nexgen_command/features/feature_visibility.dart';
import 'package:nexgen_command/services/routing_diagnostics.dart';
import 'package:nexgen_command/features/ai/lumina_sheet_controller.dart';
import 'package:nexgen_command/features/ai/ai_consent_host.dart';
import 'package:nexgen_command/features/ai/lumina_bottom_sheet.dart';
import 'package:nexgen_command/theme.dart';

/// Root shell with persistent Bottom Navigation (Glass Dock).
/// Receives a [StatefulNavigationShell] from GoRouter's StatefulShellRoute
/// to display the correct branch navigator and handle tab switching.
///
/// Branch mapping:
///   0 = Home (/dashboard)
///   1 = Schedule (/schedule)
///   2 = Explore (/explore)
///   3 = System (/settings)
/// Row 86 — what system Back does on a branch ROOT: on Home it leaves the
/// app (it was intercepted and did nothing at all); on any other tab it goes
/// to Home first.
@visibleForTesting
bool shellRootCanPop(int shellIndex) => shellIndex == 0;

class MainScaffold extends ConsumerStatefulWidget {
  final StatefulNavigationShell navigationShell;

  const MainScaffold({super.key, required this.navigationShell});

  @override
  ConsumerState<MainScaffold> createState() => _MainScaffoldState();
}

class _MainScaffoldState extends ConsumerState<MainScaffold>
    with WidgetsBindingObserver {
  bool _tourChecked = false;

  /// Unbinds the Lumina AI consent gate (registered in initState).
  VoidCallback? _unbindAiConsent;

  void _onTap(int index) {
    // If tapping the already-active tab, reset to its root
    widget.navigationShell.goBranch(
      index,
      initialLocation: index == widget.navigationShell.currentIndex,
    );
    // Keep selectedTabIndexProvider in sync for backward compatibility
    ref.read(selectedTabIndexProvider.notifier).state = index;
  }

  /// Quick tap on Lumina button → open full-screen Lumina AI chat.
  void _handleLuminaTap() {
    context.push('/lumina-ai');
  }

  /// Long-press on Lumina button → open listening sheet with haptic.
  void _handleLuminaLongPress() {
    showLuminaSheet(context, ref, mode: LuminaSheetMode.listening);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Lumina AI consent (Apple 5.1.2(i)): keep the gate in step with the
    // account and let a cloud request show the consent sheet.
    _unbindAiConsent = bindAiConsentGate(ref);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // #92 GUARD (same defect as the build() callback below, once-per-mount
      // rather than looping): every `ref` touch after an await needs a mounted
      // check, because the scaffold can be disposed while the permission probe
      // is in flight.
      if (!mounted) return;
      // Only start geofence monitoring if location permission is already
      // granted. Never prompt on launch — the dialog is shown contextually
      // when the user enables geofencing from Settings.
      if (await ref.read(geofenceMonitorProvider.notifier).hasLocationPermission()) {
        if (!mounted) return;
        await ref.read(geofenceMonitorProvider.notifier).start();
      }

      if (!mounted) return;
      ref.read(autopilotSchedulerProvider);
      // Build 119: Autopilot is hidden. A weekly-brief notification scheduled
      // by an earlier build would still fire on its Sunday; cancel it once
      // per launch (a no-op when none is pending).
      if (!kAutopilotVisible) {
        unawaited(
            ref.read(autopilotNotificationServiceProvider).cancelWeeklyBrief());
      }

      final isSimpleMode = ref.read(simpleModeProvider);
      if (!_tourChecked && !isSimpleMode) {
        _tourChecked = true;
        final tourCompleted = await isFeatureTourCompleted();
        if (!tourCompleted && mounted) {
          await Future.delayed(const Duration(milliseconds: 500));
          if (mounted) {
            ref.read(featureTourProvider.notifier).startTour(getDefaultTourSteps());
          }
        }
      }
    });
  }

  @override
  void dispose() {
    _unbindAiConsent?.call();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    // Shared foreground signal — also stops the live score-badge poller
    // ([upcomingGameProvider]) off-screen, not just the celebration coordinator.
    ref.read(appForegroundProvider.notifier).state = foreground;
    // Score celebrations are app-open-only BY DESIGN — pause the ESPN poll +
    // celebration playback whenever the app leaves the foreground.
    ref
        .read(foregroundCelebrationCoordinatorProvider)
        .setForeground(foreground);
    if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) {
      // #114: persist buffered routing records before the OS suspends us.
      unawaited(RoutingDiagnostics.instance.flush());
    }
    if (foreground) {
      // Force-refresh the persisted Firebase ID token so the background
      // workers have a valid token after the user re-foregrounds the app.
      // The token TTL is ~1 hour; on resume after a long idle window the
      // cached token may already be expired.
      unawaited(refreshSyncIdToken(ref));
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(autoConnectControllerProvider);
    // #183: re-evaluates the base ladder when the controller's bus list
    // changes, not only at connect.
    ref.watch(ladderBusChangeWatchProvider);
    // #118: remembers the controller this phone most recently connected to.
    ref.watch(controllerConnectionStampProvider);
    // #118: "Which controller should this phone use?" — only when two or
    // more of the account's controllers answer and nothing says which.
    listenForControllerChoice(ref, context);
    ref.watch(installationConfigLoaderProvider);
    ref.watch(gameDayBackgroundPersistenceKeepAliveProvider);
    // Foreground score celebrations: keep the driver alive so it pushes the
    // live-game team set into the coordinator (app-open-only; no background).
    ref.watch(foregroundCelebrationControllerProvider);
    ref.watch(syncIdTokenPersistenceKeepAliveProvider);
    // Item #61 Workstream B — eager-read the lease manager at shell
    // mount so manager.initialize() (and bootstrapCalendarLeaseFlagDoc)
    // fires on cold launch instead of waiting for the user's first
    // CalendarEntry create. Prompt 5 verification diagnosed this as
    // a missed read: only applyEntries / _handleNoFreeSlotsForEntry
    // referenced the provider in production, both lazy. MainScaffold
    // is post-auth (so the Firestore bootstrap write has a uid) and
    // stays mounted across tab switches, making it the natural
    // keep-alive site alongside the four existing watches above.
    ref.watch(calendarEntryLeaseManagerProvider);
    // Reordering the Game Day team hierarchy must actually repopulate the
    // calendar. The hierarchy is editable from BOTH the Game Day screen and
    // Edit Profile, so the wiring lives on the service callback rather than on
    // either widget, and is kept alive here for the same reason the lease
    // manager is — the shell outlives both surfaces.
    ref.watch(gameDayPriorityRepopulateProvider);

    final isSimpleMode = ref.watch(simpleModeProvider);
    final luminaState = ref.watch(luminaSheetProvider);
    final shellIndex = widget.navigationShell.currentIndex;

    // Sync selectedTabIndexProvider with shell's current index.
    //
    // #92 GUARD. This callback is registered from build(), so it re-queues on
    // EVERY rebuild — and MainScaffold rebuilds continuously while the WLED
    // poll is failing (it watches six keep-alive providers). A one-shot
    // post-frame callback fires on the next frame REGARDLESS of whether its
    // element was unmounted, so at dispose every queued callback fired and
    // each one threw `Bad state: Cannot use "ref" after the widget was
    // disposed`. That is the 31-crashes-in-one-hour burst on
    // users/nTIciU8G…/debug_errors, 2026-08-28 04:00Z.
    //
    // DEBT: the guard makes this SAFE, not CORRECT. Queueing a frame callback
    // from build to mirror state is the root shape; didUpdateWidget or a
    // ref.listen on the shell index would remove the queue entirely. Filed
    // rather than done here — a hotfix is the wrong place for it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (ref.read(selectedTabIndexProvider) != shellIndex) {
        ref.read(selectedTabIndexProvider.notifier).state = shellIndex;
      }
    });

    // Listen for external tab changes (e.g., from Lumina bottom sheet commands)
    ref.listen(selectedTabIndexProvider, (previous, next) {
      if (next != widget.navigationShell.currentIndex) {
        widget.navigationShell.goBranch(next);
      }
    });

    // Reset to Home tab when switching between simple/full mode
    ref.listen(simpleModeProvider, (previous, next) {
      if (previous != next) {
        widget.navigationShell.goBranch(0);
        ref.read(selectedTabIndexProvider.notifier).state = 0;
      }
    });

    final isBrowsing = ref.watch(demoBrowsingProvider);

    return FeatureTourOverlay(
      child: PopScope(
        // Row 86: Back on the Home root does what Back does — leaves the app.
        // It used to be intercepted everywhere and did nothing at all on
        // Home. Every other branch root still goes to Home first.
        canPop: shellRootCanPop(shellIndex),
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          // If on a non-Home branch root, switch to Home instead of exiting
          if (shellIndex != 0) {
            _onTap(0);
          }
        },
        child: Column(
          children: [
            // Installer-impersonation banner — visible whenever an
            // installer entered a customer's account from the existing-
            // customer search. Renders an empty SizedBox.shrink when no
            // session is active, so it's always safe to mount.
            const InstallerModeBanner(),
            if (isBrowsing) _DemoBanner(onExit: () => _showExitDemoSheet(context)),
            Expanded(
              // The dock floats over the branch host. NavBarShellScaffold is
              // the extendBody Scaffold this used to build inline, plus the
              // dock's height reserved twice: in the host's MediaQuery
              // (NavBarInsetShell), so every tab body and every sheet opened
              // from one clears the dock, and in this Scaffold's own status
              // messages, so they float above the dock instead of on top of
              // its buttons. See widgets/navigation/nav_bar_inset.dart.
              child: NavBarShellScaffold(
                backgroundColor: Theme.of(context).scaffoldBackgroundColor,
                body: _ShellBranchHost(
                    navigationShell: widget.navigationShell),
                navBar: isSimpleMode
                    ? SimpleNavBar(
                        index: shellIndex == 3 ? 1 : 0,
                        onTap: (i) => _onTap(i == 0 ? 0 : 3),
                      )
                    : GlassDockNavBar(
                        index: shellIndex,
                        onTap: _onTap,
                        onLuminaTap: _handleLuminaTap,
                        onLuminaLongPress: _handleLuminaLongPress,
                        isVoiceListening: luminaState.isOpen &&
                            luminaState.mode == LuminaSheetMode.listening,
                        hasActiveSession: luminaState.hasActiveSession,
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showExitDemoSheet(BuildContext context) {
    showDemoExitSheet(context, ref);
  }
}

/// Wraps the StatefulNavigationShell with two app-wide keyboard-dismiss
/// behaviors that every screen inherits automatically.
///
/// **Note on bottom nav inset**: the dock-height inset IS applied via
/// MediaQuery injection, by [NavBarInsetShell] around this host (see
/// widgets/navigation/nav_bar_inset.dart). `navBarTotalHeight(context)`
/// in `app_colors.dart` reads that injected inset back rather than adding
/// its own constant, so the 30+ existing call sites are single-padded and
/// a new screen needs nothing special: a ListView with no explicit
/// `padding:`, a SafeArea, or a Scaffold FAB already clears the dock.
///
/// 1. **Tap-outside keyboard dismiss** — translucent GestureDetector
///    that calls `unfocus()` when the user taps an inert area. The
///    `HitTestBehavior.translucent` flag is critical: without it the
///    detector either swallows taps to interactive children
///    (`opaque`) or never receives taps in empty regions (default).
///
/// 2. **Scroll-triggered keyboard dismiss** — listens for
///    [ScrollStartNotification] anywhere in the descendant tree and
///    calls `unfocus()` when scrolling begins. This is functionally
///    equivalent to setting
///    `keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag`
///    on every scroll view in the app, applied once at the shell.
///    Dropdowns and autocomplete overlays use the root Overlay (a
///    sibling of this Navigator), so their internal scrolls do NOT
///    bubble up here and will not interfere with autocomplete UX.
class _ShellBranchHost extends StatelessWidget {
  final Widget navigationShell;
  const _ShellBranchHost({required this.navigationShell});

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollStartNotification>(
      onNotification: (notification) {
        // Only dismiss for user-initiated drags, not programmatic
        // scrolls (e.g., scrollToIndex animations).
        if (notification.dragDetails != null) {
          FocusManager.instance.primaryFocus?.unfocus();
        }
        // Return false so the notification continues bubbling.
        return false;
      },
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
        child: navigationShell,
      ),
    );
  }
}

/// Persistent gradient banner shown at the top of the scaffold during demo browsing.
class _DemoBanner extends StatelessWidget {
  final VoidCallback onExit;
  const _DemoBanner({required this.onExit});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 44,
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFF6E2FFF), Color(0xFF00D4FF)],
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: SafeArea(
        bottom: false,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white.withValues(alpha: 0.9),
                  ),
                ),
                const SizedBox(width: 8),
                const Text(
                  'Demo mode \u2014 simulated lighting',
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.white,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
            GestureDetector(
              onTap: onExit,
              child: Text(
                'Exit demo',
                style: TextStyle(
                  fontSize: 12,
                  color: Colors.white.withValues(alpha: 0.85),
                  decoration: TextDecoration.underline,
                  decorationColor: Colors.white.withValues(alpha: 0.85),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Shows the demo exit bottom sheet with conversion options.
/// Reusable from any screen during demo browsing.
void showDemoExitSheet(BuildContext context, WidgetRef ref) {
  void logExit(String path) {
    try {
      final leadId = ref.read(demoLeadProvider)?.id;
      if (leadId != null) {
        final svc = ref.read(demoLeadServiceProvider);
        unawaited(svc.logExitDemoTapped(leadId, path)
            .catchError((e) => debugPrint('Demo analytics: $e')));
      }
    } catch (_) {}
  }

  showModalBottomSheet(
    context: context,
    backgroundColor: NexGenPalette.gunmetal,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    // Scrolls, and the button has no fixed height, so large text neither
    // clips the sheet nor overflows the button.
    builder: (sheetCtx) => SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 12, 24, 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Handle bar
          Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.white24,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 20),
          Text(
            'Ready for your own lights?',
            textAlign: TextAlign.center,
            style: Theme.of(sheetCtx).textTheme.titleMedium,
          ),
          const SizedBox(height: 4),
          Text(
            'Talk to a Nex-Gen dealer about your home',
            textAlign: TextAlign.center,
            style: Theme.of(sheetCtx).textTheme.bodySmall?.copyWith(
                  color: NexGenPalette.textMedium,
                ),
          ),
          const SizedBox(height: 20),
          // Request consultation
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: () {
                logExit('consultation');
                Navigator.pop(sheetCtx);
                exitDemoMode(ref);
                context.go(AppRoutes.demoComplete);
              },
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF00D4FF),
                foregroundColor: const Color(0xFF07091A),
                padding:
                    const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: const Text(
                'Request a free consultation',
                textAlign: TextAlign.center,
              ),
            ),
          ),
          // No "Create an account" here: accounts are provisioned by an
          // installer, never self-created from the demo.
          const SizedBox(height: 8),
          // Keep exploring
          TextButton(
            onPressed: () {
              logExit('keep_exploring');
              Navigator.pop(sheetCtx);
            },
            child: Text(
              'Keep exploring',
              style: TextStyle(color: NexGenPalette.textMedium, fontSize: 13),
            ),
          ),
        ],
      ),
    ),
  );
}
