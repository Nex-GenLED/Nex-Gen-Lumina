import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nexgen_command/app_router.dart';
import 'package:nexgen_command/features/installer/installer_providers.dart';
import 'package:nexgen_command/theme.dart';

/// Keeps an installer signed in while they are working, and warns them before
/// the inactivity logout instead of dropping them at the login screen.
///
/// Mount it once, in the app's `builder:`, so it sits above every navigator:
///
/// ```dart
/// builder: TextScaleClamp.compose(
///   (context, child) =>
///       InstallerSessionGuard(child: child ?? const SizedBox.shrink()),
/// ),
/// ```
///
/// It does three things, and only while installer mode is active:
///
///  * any touch on any screen counts as activity and restarts the 30-minute
///    timer (before this, only the setup wizard's own buttons did);
///  * with 5 minutes left it shows a warning over whatever screen is open.
///    "Stay signed in" only restarts the timers. Nothing navigates, so the
///    page, its scroll position, typed text and the customer being worked on
///    are exactly as they were;
///  * after a real timeout it says why the installer is back at the login
///    screen.
///
/// The setup wizard keeps its own warning dialog (it offers "Save & Exit").
/// While the wizard is open this guard still counts touches but shows nothing.
///
/// This only moves Dart timers. It never mints a token, changes who is signed
/// in, or changes which customer is being viewed.
class InstallerSessionGuard extends ConsumerStatefulWidget {
  const InstallerSessionGuard({super.key, required this.child});

  /// The app below the guard: the router and every screen it shows.
  final Widget child;

  @override
  ConsumerState<InstallerSessionGuard> createState() =>
      _InstallerSessionGuardState();
}

class _InstallerSessionGuardState extends ConsumerState<InstallerSessionGuard>
    with WidgetsBindingObserver {
  bool _warningVisible = false;
  int _secondsLeft = 0;
  Timer? _countdown;

  @override
  void initState() {
    super.initState();
    // Registered here, before the router below has built, so this observer is
    // asked about the system Back button first. See [didPopRoute].
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _countdown?.cancel();
    super.dispose();
  }

  /// The warning is drawn above the navigator, not pushed as a route, so the
  /// system Back button would otherwise close the page underneath it and lose
  /// the installer's place. Swallow Back while the warning is showing.
  @override
  Future<bool> didPopRoute() async => _warningVisible;

  // Called from the notifier's timer, never during a build.
  void _showWarning() {
    if (!mounted) return;
    // Count down from the time really left, which is five minutes only when
    // this warning ran on time. If the app was suspended across the 25-minute
    // mark, the warning runs late on return but the sign-out does not wait
    // for it. Rounded up, so the count never reaches zero before the sign-out.
    final untilSignOut =
        ref.read(installerModeActiveProvider.notifier).timeUntilSignOut;
    final total = math.min(
      kSessionWarningThreshold.inSeconds,
      (untilSignOut.inMilliseconds / 1000).ceil(),
    );
    // Nothing left to warn about: the sign-out is due now and explains itself.
    if (total <= 0) return;
    _countdown?.cancel();
    _countdown = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      // `tick` also counts the ticks missed while the app was suspended, so
      // a warning that was already showing catches up when the app returns.
      final left = total - timer.tick;
      if (left <= 0) {
        // Either the logout timer fires at this same moment, or something
        // else restarted the session. In both cases the warning is over.
        _hideWarning();
        return;
      }
      setState(() => _secondsLeft = left);
    });
    setState(() {
      _warningVisible = true;
      _secondsLeft = total;
    });
  }

  void _hideWarning() {
    _countdown?.cancel();
    _countdown = null;
    if (mounted && _warningVisible) {
      setState(() => _warningVisible = false);
    }
  }

  // Called only by the inactivity timer, after it has signed the installer
  // out. A manual exit does not come through here.
  void _explainTimeout() {
    AppRouter.scaffoldMessengerKey.currentState?.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        // Longer than the default: the installer was away from the phone, so
        // give them time to read it once they look. No action button, because
        // a snackbar with one stays until tapped and would hold back every
        // message queued behind it (a wrong-PIN notice, for example).
        duration: const Duration(seconds: 10),
        content: Text(
          'Installer mode signed out after '
          '${kInstallerSessionTimeout.inMinutes} minutes with no activity. '
          'Enter your PIN to continue.',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Hand the notifier our callbacks on every build instead of keeping the
    // notifier in a field: if the provider is ever rebuilt, the new notifier
    // gets them too. These are plain fields, not provider state, so setting
    // them during build is safe.
    ref.watch(installerModeActiveProvider.notifier)
      ..onSessionWarningFallback = _showWarning
      ..onSessionTimedOut = _explainTimeout;

    // Installer mode ended (timeout, "Sign out now", or an exit elsewhere):
    // the warning has nothing left to warn about.
    ref.listen<bool>(installerModeActiveProvider, (previous, active) {
      if (!active) _hideWarning();
    });

    // The tree keeps the same shape whether or not the warning shows, so the
    // navigator below is never rebuilt from scratch and keeps all its state.
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) {
        // A pointer-down arrives before a button's onPressed. Without this
        // check, a stray tap on the dimmed background would quietly extend
        // the session; only "Stay signed in" should do that.
        if (_warningVisible) return;
        // Does nothing unless installer mode is active.
        ref.read(installerModeActiveProvider.notifier).recordActivity();
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child,
          if (_warningVisible) ...[
            const ModalBarrier(dismissible: false, color: Colors.black54),
            SafeArea(child: _buildWarning()),
          ],
        ],
      ),
    );
  }

  Widget _buildWarning() {
    final minutes = _secondsLeft ~/ 60;
    final seconds = (_secondsLeft % 60).toString().padLeft(2, '0');
    return AlertDialog(
      key: const ValueKey('installer-session-warning'),
      backgroundColor: NexGenPalette.gunmetal90,
      // Scrolls instead of overflowing at large accessibility text sizes.
      scrollable: true,
      title: const Text(
        'Still working?',
        style: TextStyle(color: Colors.white),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Installer mode signs out after '
            '${kInstallerSessionTimeout.inMinutes} minutes with no activity. '
            'You will be signed out in $minutes:$seconds.',
            key: const ValueKey('installer-session-warning-countdown'),
            style: const TextStyle(color: NexGenPalette.textMedium),
          ),
          const SizedBox(height: 12),
          const Text(
            'Stay signed in to keep working right where you are.',
            style: TextStyle(color: NexGenPalette.textMedium),
          ),
        ],
      ),
      actions: [
        TextButton(
          key: const ValueKey('installer-session-sign-out'),
          onPressed: () {
            // Turning installer mode off hides the warning (see ref.listen).
            ref.read(installerModeActiveProvider.notifier).exitInstallerMode();
          },
          child: const Text(
            'Sign out now',
            style: TextStyle(color: NexGenPalette.textMedium),
          ),
        ),
        ElevatedButton(
          key: const ValueKey('installer-session-stay'),
          onPressed: () {
            _hideWarning();
            ref.read(installerModeActiveProvider.notifier).extendSession();
          },
          style: ElevatedButton.styleFrom(backgroundColor: NexGenPalette.cyan),
          child: const Text(
            'Stay signed in',
            style: TextStyle(color: Colors.black),
          ),
        ),
      ],
    );
  }
}
