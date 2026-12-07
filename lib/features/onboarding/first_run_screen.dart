import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:nexgen_command/branding.dart';
import 'package:nexgen_command/app_router.dart';
import 'package:nexgen_command/features/auth/account_session.dart';
import 'package:nexgen_command/features/auth/sign_out_button.dart';
import 'package:nexgen_command/features/feature_visibility.dart';
import 'package:nexgen_command/theme.dart';
import 'package:nexgen_command/features/site/user_profile_providers.dart';

/// First-run onboarding shown when welcomeCompleted == false.
///
/// Trusts the installer's handoff selections — does not re-ask the customer
/// for teams, holidays, or vibe (Bug 4a, 2026-05-07 tracker). Does not
/// auto-enable autopilot or generate a schedule (Bug 4c). The customer can
/// adjust preferences from the System tab and turn on Autopilot from the
/// Lumina AI card on the Schedule tab whenever they choose.
class FirstRunScreen extends ConsumerStatefulWidget {
  const FirstRunScreen({super.key, @visibleForTesting this.initialPage = 0});

  /// The page to open on. Tests use it to lay out each page.
  final int initialPage;

  @override
  ConsumerState<FirstRunScreen> createState() => _FirstRunScreenState();
}

class _FirstRunScreenState extends ConsumerState<FirstRunScreen> {
  late final PageController _pageController =
      PageController(initialPage: widget.initialPage);
  late int _currentPage = widget.initialPage;
  bool _finishing = false;

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  /// "Skip" and "Go to my lights".
  ///
  /// Row 15 (+110): the completion write used to be unbounded and unhandled —
  /// offline or refused, the button looked dead, the page could not be left,
  /// and every launch came back here. Now the flag is honoured for this
  /// session at once, the write is bounded, a write that does not land
  /// retries in the background, and the customer always reaches their lights.
  /// The uid comes from the session, so a profile that has not loaded yet no
  /// longer blocks the button either.
  Future<void> _completeOnboarding() async {
    if (_finishing) return;
    final uid = ref.read(accountSessionProvider).uid;
    if (uid == null || uid.isEmpty) {
      if (mounted) context.go(AppRoutes.login);
      return;
    }

    setState(() => _finishing = true);
    // Mark welcome complete. Do NOT touch teams/holidays/vibe — those were
    // set by the installer during handoff and are authoritative. Do NOT
    // enable autopilot — that's an explicit user choice on the autopilot
    // screen.
    final userService = ref.read(userServiceProvider);
    await writeAccountFlag(
      uid: uid,
      flag: AccountFlag.welcomeCompleted,
      write: () =>
          userService.updateUserProfile(uid, {'welcome_completed': true}),
    );

    if (mounted) {
      context.go(AppRoutes.dashboard);
    }
  }

  /// Lets a page scroll when large text makes it taller than the screen,
  /// while still centring it when it fits.
  Widget _scrollablePage(Widget child) {
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: IntrinsicHeight(child: child),
        ),
      ),
    );
  }

  void _nextPage() {
    if (_currentPage < 1) {
      _pageController.nextPage(
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final profileAsync = ref.watch(currentUserProfileProvider);
    final firstName = profileAsync.maybeWhen(
      data: (p) => p?.displayName.split(' ').first ?? 'there',
      orElse: () => 'there',
    );

    return Scaffold(
      backgroundColor: NexGenPalette.matteBlack,
      body: SafeArea(
        child: Column(
          children: [
            // Page indicator (Welcome → Completion)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
              child: Row(
                children: List.generate(3, (i) {
                  return Expanded(
                    child: Container(
                      height: 3,
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      decoration: BoxDecoration(
                        color: i <= _currentPage
                            ? NexGenPalette.cyan
                            : NexGenPalette.line,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  );
                }),
              ),
            ),
            // Sign out on every page (the router holds a customer here until
            // first run is finished); Skip only on the welcome page.
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                children: [
                  AccountSignOutButton(enabled: !_finishing),
                  if (_currentPage < 1)
                    TextButton(
                      key: const ValueKey('first-run-skip'),
                      onPressed: _finishing ? null : _completeOnboarding,
                      child: const Text(
                        'Skip',
                        style: TextStyle(
                            color: NexGenPalette.textMedium, fontSize: 14),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: PageView(
                controller: _pageController,
                physics: const NeverScrollableScrollPhysics(),
                onPageChanged: (page) => setState(() => _currentPage = page),
                children: [
                  _scrollablePage(_buildWelcomePage(firstName)),
                  _scrollablePage(_buildLocationPermissionPage()),
                  _scrollablePage(_buildCompletionPage()),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── Page 1: Welcome ──

  Widget _buildWelcomePage(String firstName) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(28),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: NexGenPalette.gunmetal90,
              border: Border.all(color: NexGenPalette.line),
            ),
            child: const Icon(Icons.auto_awesome, size: 56, color: NexGenPalette.cyan),
          ),
          const SizedBox(height: 40),
          Text(
            'Welcome to $kProductName, $firstName!',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 26,
              fontWeight: FontWeight.w700,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 20),
          // +110 (walk finding 3): this named an "Auto-Pilot tab" that the
          // tab bar does not have. The switch is on the Lumina AI card at the
          // top of the Schedule tab.
          // Build 119: the Autopilot switch is hidden, so the copy must not
          // send the customer looking for it.
          Text(
            kAutopilotVisible
                ? 'Your lights are ready to go. Autopilot can take over your '
                    'schedule with seasonal themes, game day colors, and holiday '
                    'displays — turn it on with the Autopilot switch on the $kAssistantName '
                    'card in the Schedule tab whenever you\'re ready.'
                : 'Your lights are ready to go. Build your week from the '
                    'Schedule tab, set up your teams in Game Day, and ask $kAssistantName '
                    'for a look whenever you\'re ready.',
            key: const ValueKey('first-run-welcome-copy'),
            style: const TextStyle(color: NexGenPalette.textMedium, fontSize: 15, height: 1.5),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 48),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: _nextPage,
              style: ElevatedButton.styleFrom(
                backgroundColor: NexGenPalette.cyan,
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
              child: const Text(
                'Let\'s get you set up',
                style: TextStyle(color: Colors.black, fontSize: 16, fontWeight: FontWeight.w600),
              ),
            ),
          ),
          const SizedBox(height: 16),
          TextButton(
            onPressed: _handleForgotPassword,
            child: const Text(
              'Forgot password? Send reset email',
              style: TextStyle(color: NexGenPalette.textMedium, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _handleForgotPassword() async {
    final session = ref.read(accountSessionProvider);
    final email = session.email;
    if (email != null && email.isNotEmpty) {
      // User is signed in — send reset to their email directly
      try {
        await session.sendPasswordResetEmail(email);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Password reset email sent to $email'),
              backgroundColor: NexGenPalette.cyan,
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Failed to send reset email: $e')),
          );
        }
      }
    } else {
      // No email on current user — show a text field dialog
      final emailCtrl = TextEditingController();
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: NexGenPalette.gunmetal90,
          title: const Text('Reset Password', style: TextStyle(color: Colors.white)),
          content: TextField(
            controller: emailCtrl,
            autofocus: true,
            keyboardType: TextInputType.emailAddress,
            style: const TextStyle(color: Colors.white),
            decoration: InputDecoration(
              labelText: 'Email address',
              labelStyle: const TextStyle(color: NexGenPalette.textMedium),
              filled: true,
              fillColor: NexGenPalette.matteBlack,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel', style: TextStyle(color: NexGenPalette.textMedium)),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(backgroundColor: NexGenPalette.cyan),
              child: const Text('Send', style: TextStyle(color: Colors.black)),
            ),
          ],
        ),
      );
      if (confirmed == true && emailCtrl.text.trim().isNotEmpty) {
        try {
          await session.sendPasswordResetEmail(emailCtrl.text.trim());
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('Password reset email sent to ${emailCtrl.text.trim()}'),
                backgroundColor: NexGenPalette.cyan,
              ),
            );
          }
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Failed to send reset email: $e')),
            );
          }
        }
      }
    }
  }

  // ── Page 2: Location Permission ──

  Widget _buildLocationPermissionPage() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(28),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: NexGenPalette.gunmetal90,
              border: Border.all(color: NexGenPalette.line),
            ),
            child: const Icon(Icons.location_on_outlined, size: 56, color: NexGenPalette.cyan),
          ),
          const SizedBox(height: 40),
          const Text(
            'Home Network Detection',
            style: TextStyle(
              color: Colors.white,
              fontSize: 26,
              fontWeight: FontWeight.w700,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 20),
          const Text(
            'Your phone needs location permission before an app can read '
            'the name of the Wi-Fi network you\'re on. $kProductName uses it to '
            'tell when you\'re home, so it can control your lights directly '
            'instead of through the cloud. It also sets your controller\'s '
            'location so sunrise and sunset schedules turn on at the right '
            'time.\n\n'
            'Location is only used while you\'re using the app, and never '
            'for advertising or tracking.',
            style: TextStyle(color: NexGenPalette.textMedium, fontSize: 15, height: 1.5),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 48),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: _requestLocationPermission,
              style: ElevatedButton.styleFrom(
                backgroundColor: NexGenPalette.cyan,
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
              child: const Text(
                'Allow Location Access',
                style: TextStyle(color: Colors.black, fontSize: 16, fontWeight: FontWeight.w600),
              ),
            ),
          ),
          const SizedBox(height: 16),
          TextButton(
            onPressed: _skipLocation,
            child: const Text(
              'Skip for Now',
              style: TextStyle(color: NexGenPalette.textMedium, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _requestLocationPermission() async {
    // Cross-platform: request whileInUse regardless of OS. iOS
    // and Android each handle the native dialog correctly via
    // permission_handler — no platform branching needed.
    try {
      final status = await Permission.locationWhenInUse.request();

      if (mounted) {
        switch (status) {
          case PermissionStatus.granted:
            // Success — silently proceed
            debugPrint('[FirstRun] Location granted');
            break;
          case PermissionStatus.permanentlyDenied:
            // Show a non-blocking dialog with Settings affordance
            await _showPermanentlyDeniedDialog();
            break;
          case PermissionStatus.denied:
          case PermissionStatus.restricted:
          case PermissionStatus.limited:
          case PermissionStatus.provisional:
            // Surface a non-blocking message
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Some features like home network detection '
                  'won\'t work without location access. You can '
                  'enable it later in Settings.',
                ),
                duration: Duration(seconds: 4),
              ),
            );
            break;
        }
      }
    } catch (e, st) {
      debugPrint('[FirstRun] Location request error: $e\n$st');
    }

    // Advance regardless of permission result — graceful degradation
    if (mounted) {
      _pageController.nextPage(
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeInOut,
      );
    }
  }

  Future<void> _showPermanentlyDeniedDialog() async {
    if (!mounted) return;
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Location Permission Disabled'),
        content: const Text(
          'You\'ve previously denied location access. To enable '
          'home network detection and sunrise and sunset timing, '
          'open Settings and grant location access.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Maybe Later'),
          ),
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              openAppSettings();
            },
            child: const Text('Open Settings'),
          ),
        ],
      ),
    );
  }

  void _skipLocation() {
    debugPrint('[FirstRun] User skipped location prompt');
    _pageController.nextPage(
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeInOut,
    );
  }

  // ── Page 3: Completion ──

  Widget _buildCompletionPage() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        children: [
          const Spacer(),
          Container(
            padding: const EdgeInsets.all(28),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: NexGenPalette.gunmetal90,
              border: Border.all(color: NexGenPalette.line),
            ),
            child: const Icon(Icons.check_circle_outline, size: 56, color: NexGenPalette.cyan),
          ),
          const SizedBox(height: 32),
          const Text(
            'You\'re all set!',
            style: TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w700),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 12),
          Text(
            kAutopilotVisible
                ? 'Your installer has set up your preferences. You can adjust them '
                    'from the System tab, and turn on Autopilot with the switch on '
                    'the $kAssistantName card in the Schedule tab whenever you\'re ready.'
                : 'Your installer has set up your preferences. You can adjust them '
                    'from the System tab whenever you\'re ready.',
            key: const ValueKey('first-run-done-copy'),
            style: const TextStyle(color: NexGenPalette.textMedium, fontSize: 15, height: 1.4),
            textAlign: TextAlign.center,
          ),
          const Spacer(),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              key: const ValueKey('first-run-finish'),
              onPressed: _finishing ? null : _completeOnboarding,
              style: ElevatedButton.styleFrom(
                backgroundColor: NexGenPalette.cyan,
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
              child: _finishing
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.black),
                    )
                  : const Text(
                      'Go to my lights',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.black, fontSize: 16, fontWeight: FontWeight.w600),
                    ),
            ),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
