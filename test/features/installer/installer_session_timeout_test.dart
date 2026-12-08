// Installer session: 30 minutes with no activity signs the installer out.
//
// What these tests pin:
//   * any touch on any screen counts as activity, not only the setup wizard's
//     own buttons;
//   * with 5 minutes left a warning appears on whatever screen is open, and
//     "Stay signed in" keeps the installer exactly where they were;
//   * a real timeout explains itself; a manual exit does not;
//   * none of this touches which customer the installer is viewing.
//
// The tests run on fake time (`tester.pump(duration)`). The one exception
// waits 60 real milliseconds, because fake time does not move the stopwatch
// behind the countdown.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:nexgen_command/app_router.dart';
import 'package:nexgen_command/features/installer/installer_access_providers.dart';
import 'package:nexgen_command/features/installer/installer_providers.dart';
import 'package:nexgen_command/features/installer/installer_session_guard.dart';
import 'package:nexgen_command/shared/accessibility/text_scale_clamp.dart';
import 'package:nexgen_command/shared/messages/lumina_messenger.dart';
import 'package:nexgen_command/theme.dart';

import '../../helpers/text_scale_harness.dart';

/// The real notifier with the two things a unit test cannot do replaced:
/// the PIN check (a Cloud Function) and the Firebase sign-out.
class _TestInstaller extends InstallerModeNotifier {
  _TestInstaller(super.ref, {bool active = true}) {
    if (active) signIn();
  }

  int authRestores = 0;

  /// Stands in for a warning that ran late. Fake time moves the timers but
  /// not the stopwatch behind [timeUntilSignOut], so a test says directly how
  /// much time is left when the warning runs.
  Duration? timeLeftWhenWarned;

  @override
  Duration get timeUntilSignOut =>
      timeLeftWhenWarned ?? super.timeUntilSignOut;

  /// What a correct PIN does: installer mode on, both timers armed.
  void signIn() {
    state = true;
    recordActivity();
  }

  @override
  Future<void> restoreAnonymousAuth() async {
    authRestores++;
  }
}

ProviderContainer _container({bool active = true}) {
  return ProviderContainer(overrides: [
    installerModeActiveProvider
        .overrideWith((ref) => _TestInstaller(ref, active: active)),
  ]);
}

_TestInstaller _installer(ProviderContainer c) =>
    c.read(installerModeActiveProvider.notifier) as _TestInstaller;

InstallerSession _session() {
  return InstallerSession(
    installer: InstallerInfo.withFullPin(
      installerCode: '00',
      dealerCode: '00',
      fullPin: '0000',
      name: 'Installer I',
    ),
    dealer: const DealerInfo(
      dealerCode: '00',
      name: 'Dealer D',
      companyName: 'Dealer D',
    ),
    authenticatedAt: DateTime.utc(2026, 1, 15, 12),
  );
}

/// The guard, mounted the way `lib/main.dart` mounts it.
final TransitionBuilder _guardBuilder = TextScaleClamp.compose(
  (context, child) =>
      InstallerSessionGuard(child: child ?? const SizedBox.shrink()),
);

Widget _app(ProviderContainer c) {
  return UncontrolledProviderScope(
    container: c,
    child: MaterialApp(
      scaffoldMessengerKey: AppRouter.scaffoldMessengerKey,
      builder: _guardBuilder,
      home: const _Home(),
    ),
  );
}

/// A first screen with one ordinary button and a door to a second screen.
class _Home extends StatefulWidget {
  const _Home();

  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  int _taps = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextButton(
              onPressed: () => setState(() => _taps++),
              child: Text('Any button ($_taps)'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const _WorkScreen()),
              ),
              child: const Text('Open work screen'),
            ),
          ],
        ),
      ),
    );
  }
}

/// A pushed screen holding the kinds of state an installer would lose by
/// being thrown back to the login page: typed text and a scroll position.
class _WorkScreen extends StatelessWidget {
  const _WorkScreen();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Work screen')),
      body: Column(
        children: [
          const TextField(key: ValueKey('notes')),
          Expanded(
            child: ListView.builder(
              key: const ValueKey('rows'),
              itemCount: 100,
              itemBuilder: (_, i) =>
                  SizedBox(height: 48, child: Text('row $i')),
            ),
          ),
        ],
      ),
    );
  }
}

final Finder _warning = find.text('Still working?');
final Finder _signedOutNotice = find.textContaining(
    'Installer mode signed out after 30 minutes with no activity.');

double _rowsOffset(WidgetTester tester) {
  return tester
      .state<ScrollableState>(find
          .descendant(
            of: find.byKey(const ValueKey('rows')),
            matching: find.byType(Scrollable),
          )
          .first)
      .position
      .pixels;
}

/// Unmount first, then dispose: the notifier's timers must be gone before the
/// test body ends, and Riverpod needs a moment of fake time on each side.
Future<void> _finish(WidgetTester tester, ProviderContainer c) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 1));
  c.dispose();
  await tester.pump(const Duration(milliseconds: 1));
}

void main() {
  group('session timers', () {
    testWidgets(
        'warns at 25:00, not at 24:59, and signs out at 30:00 without '
        'touching the customer being viewed', (tester) async {
      final c = _container();
      final installer = _installer(c);
      c.read(installerSessionProvider.notifier).state = _session();
      c.read(installerAccessingCustomerProvider.notifier).state = 'customer-c';
      c.read(installerAccessingCustomerNameProvider.notifier).state =
          'Customer C';
      var warnings = 0;
      var timeouts = 0;
      installer.onSessionWarningFallback = () => warnings++;
      installer.onSessionTimedOut = () => timeouts++;

      await tester.pump(const Duration(minutes: 24, seconds: 59));
      expect(warnings, 0);
      await tester.pump(const Duration(seconds: 1));
      expect(warnings, 1);
      expect(c.read(installerModeActiveProvider), isTrue);
      expect(c.read(installerSessionProvider), isNotNull);

      await tester.pump(const Duration(minutes: 4, seconds: 59));
      expect(c.read(installerModeActiveProvider), isTrue);
      expect(timeouts, 0);
      expect(installer.authRestores, 0);

      await tester.pump(const Duration(seconds: 1));
      expect(c.read(installerModeActiveProvider), isFalse);
      expect(c.read(installerSessionProvider), isNull);
      expect(installer.authRestores, 1);
      expect(timeouts, 1);
      // Which customer is being viewed is not this change's to decide: it is
      // left exactly as the timeout found it.
      expect(c.read(installerAccessingCustomerProvider), 'customer-c');
      expect(c.read(installerAccessingCustomerNameProvider), 'Customer C');

      // Nothing is left running after the sign-out.
      await tester.pump(const Duration(hours: 2));
      expect(warnings, 1);
      expect(timeouts, 1);
      expect(installer.authRestores, 1);

      await _finish(tester, c);
    });

    testWidgets('activity at 20:00 moves the warning to 45:00',
        (tester) async {
      final c = _container();
      final installer = _installer(c);
      var warnings = 0;
      installer.onSessionWarningFallback = () => warnings++;

      await tester.pump(const Duration(minutes: 20));
      installer.recordActivity();

      await tester.pump(const Duration(minutes: 24, seconds: 59));
      expect(warnings, 0, reason: '44:59 — the old 25:00 warning is gone');
      await tester.pump(const Duration(seconds: 1));
      expect(warnings, 1);
      expect(c.read(installerModeActiveProvider), isTrue);

      await _finish(tester, c);
    });

    testWidgets(
        'extending after the warning keeps the session; sign-out comes 30 '
        'minutes after the extension', (tester) async {
      final c = _container();
      final installer = _installer(c);
      var warnings = 0;
      var timeouts = 0;
      installer.onSessionWarningFallback = () => warnings++;
      installer.onSessionTimedOut = () => timeouts++;

      await tester.pump(const Duration(minutes: 27));
      expect(warnings, 1);
      installer.extendSession();

      await tester.pump(const Duration(minutes: 3));
      expect(c.read(installerModeActiveProvider), isTrue,
          reason: '30:00 after the PIN, but only 3:00 after extending');
      expect(timeouts, 0);

      await tester.pump(const Duration(minutes: 26, seconds: 59));
      expect(c.read(installerModeActiveProvider), isTrue);
      expect(warnings, 2);
      await tester.pump(const Duration(seconds: 1));
      expect(c.read(installerModeActiveProvider), isFalse);
      expect(timeouts, 1);
      expect(installer.authRestores, 1);

      await _finish(tester, c);
    });

    testWidgets('a screen that set its own warning handler keeps it',
        (tester) async {
      final c = _container();
      final installer = _installer(c);
      var screenWarnings = 0;
      var fallbackWarnings = 0;
      installer.onSessionWarning = () => screenWarnings++;
      installer.onSessionWarningFallback = () => fallbackWarnings++;

      await tester.pump(const Duration(minutes: 25));
      expect(screenWarnings, 1);
      expect(fallbackWarnings, 0);

      await _finish(tester, c);
    });

    testWidgets('a manual exit is not reported as a timeout', (tester) async {
      final c = _container();
      final installer = _installer(c);
      var warnings = 0;
      var timeouts = 0;
      installer.onSessionWarningFallback = () => warnings++;
      installer.onSessionTimedOut = () => timeouts++;

      await tester.pump(const Duration(minutes: 10));
      installer.exitInstallerMode();
      expect(c.read(installerModeActiveProvider), isFalse);
      expect(installer.authRestores, 1);

      await tester.pump(const Duration(hours: 2));
      expect(warnings, 0);
      expect(timeouts, 0);
      expect(installer.authRestores, 1);

      await _finish(tester, c);
    });

    test('timeUntilSignOut follows the time since the last activity',
        () async {
      final c = _container(active: false);
      addTearDown(c.dispose);
      final installer = _installer(c);
      expect(installer.timeUntilSignOut, Duration.zero, reason: 'no session');

      installer.signIn();
      final atStart = installer.timeUntilSignOut;
      expect(atStart.inMicroseconds,
          lessThanOrEqualTo(kInstallerSessionTimeout.inMicroseconds));
      expect(atStart.inMicroseconds,
          greaterThan(kSessionWarningThreshold.inMicroseconds),
          reason: 'a warning that runs on time gets its full five minutes');

      // Real time on purpose: see the note at the top of this file.
      await Future<void>.delayed(const Duration(milliseconds: 60));
      final later = installer.timeUntilSignOut;
      expect(later.inMicroseconds,
          lessThanOrEqualTo(atStart.inMicroseconds - 40 * 1000));

      installer.recordActivity();
      expect(installer.timeUntilSignOut.inMicroseconds,
          greaterThan(later.inMicroseconds),
          reason: 'activity restarts the 30 minutes');

      installer.exitInstallerMode();
      expect(installer.timeUntilSignOut, Duration.zero);
    });
  });

  group('InstallerSessionGuard', () {
    testWidgets('a tap on any screen counts as activity', (tester) async {
      final c = _container();
      await tester.pumpWidget(_app(c));

      await tester.pump(const Duration(minutes: 20));
      await tester.tap(find.text('Any button (0)'));
      await tester.pump();
      expect(find.text('Any button (1)'), findsOneWidget);

      await tester.pump(const Duration(minutes: 5));
      expect(_warning, findsNothing,
          reason: '25:00 after the PIN, but only 5:00 after the last touch');

      await tester.pump(const Duration(minutes: 19, seconds: 59));
      expect(_warning, findsNothing);
      await tester.pump(const Duration(seconds: 1));
      expect(_warning, findsOneWidget);

      await _finish(tester, c);
    });

    testWidgets(
        'the warning appears on whatever screen is open, and staying signed '
        'in keeps the page, the typed text and the scroll position',
        (tester) async {
      final c = _container();
      c.read(installerAccessingCustomerProvider.notifier).state = 'customer-c';
      c.read(installerAccessingCustomerNameProvider.notifier).state =
          'Customer C';
      await tester.pumpWidget(_app(c));

      await tester.tap(find.text('Open work screen'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.enterText(
          find.byKey(const ValueKey('notes')), 'half-typed note');
      await tester.drag(
          find.byKey(const ValueKey('rows')), const Offset(0, -300));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final offsetBefore = _rowsOffset(tester);
      expect(offsetBefore, greaterThan(0));

      await tester.pump(const Duration(minutes: 25));
      expect(_warning, findsOneWidget);
      expect(find.text('Sign out now'), findsOneWidget);
      expect(
        find.text('Stay signed in to keep working right where you are.'),
        findsOneWidget,
      );

      await tester.tap(find.text('Stay signed in'));
      await tester.pump();

      expect(_warning, findsNothing);
      expect(c.read(installerModeActiveProvider), isTrue);
      expect(find.text('Work screen'), findsOneWidget);
      expect(find.text('Open work screen'), findsNothing,
          reason: 'still on the pushed screen, not back on the first one');
      expect(find.text('half-typed note'), findsOneWidget);
      expect(_rowsOffset(tester), offsetBefore);
      expect(c.read(installerAccessingCustomerProvider), 'customer-c');
      expect(c.read(installerAccessingCustomerNameProvider), 'Customer C');
      expect(_installer(c).authRestores, 0);
      expect(_signedOutNotice, findsNothing);

      // Staying restarted the full 30 minutes.
      await tester.pump(const Duration(minutes: 24, seconds: 59));
      expect(_warning, findsNothing);
      await tester.pump(const Duration(seconds: 1));
      expect(_warning, findsOneWidget);

      await _finish(tester, c);
    });

    testWidgets('the warning counts down the time that is left',
        (tester) async {
      final c = _container();
      await tester.pumpWidget(_app(c));

      await tester.pump(const Duration(minutes: 25));
      expect(
        find.text('Installer mode signs out after 30 minutes with no '
            'activity. You will be signed out in 5:00.'),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('signed out in 4:59.'), findsOneWidget);
      await tester.pump(const Duration(seconds: 60));
      expect(find.textContaining('signed out in 3:59.'), findsOneWidget);

      await _finish(tester, c);
    });

    testWidgets(
        'a warning that runs late counts down from the time really left',
        (tester) async {
      final c = _container();
      await tester.pumpWidget(_app(c));
      // The installer left for Wi-Fi settings before 25:00 and came back at
      // 28:00. The overdue warning runs then, two minutes before the sign-out.
      _installer(c).timeLeftWhenWarned = const Duration(minutes: 2);

      await tester.pump(const Duration(minutes: 25));
      expect(_warning, findsOneWidget);
      expect(find.textContaining('signed out in 2:00.'), findsOneWidget);
      expect(find.textContaining('signed out in 5:00.'), findsNothing);
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('signed out in 1:59.'), findsOneWidget);

      await _finish(tester, c);
    });

    testWidgets('a part second left is rounded up, never down',
        (tester) async {
      final c = _container();
      await tester.pumpWidget(_app(c));
      _installer(c).timeLeftWhenWarned =
          const Duration(seconds: 90, milliseconds: 400);

      await tester.pump(const Duration(minutes: 25));
      expect(find.textContaining('signed out in 1:31.'), findsOneWidget,
          reason: 'the count must not reach zero before the sign-out');

      await _finish(tester, c);
    });

    testWidgets(
        'a warning with no time left is not shown; the sign-out still '
        'explains itself', (tester) async {
      final c = _container();
      await tester.pumpWidget(_app(c));
      _installer(c).timeLeftWhenWarned = Duration.zero;

      await tester.pump(const Duration(minutes: 25));
      expect(_warning, findsNothing);

      await tester.pump(const Duration(minutes: 5));
      expect(c.read(installerModeActiveProvider), isFalse);
      expect(_signedOutNotice, findsOneWidget);

      await _finish(tester, c);
    });

    testWidgets(
        'while the warning shows, a tap beside it neither extends the '
        'session nor reaches the screen underneath', (tester) async {
      final c = _container();
      await tester.pumpWidget(_app(c));
      final buttonCentre = tester.getCenter(find.text('Any button (0)'));

      await tester.pump(const Duration(minutes: 25));
      expect(_warning, findsOneWidget);

      await tester.tapAt(buttonCentre);
      await tester.pump();
      expect(find.text('Any button (0)'), findsOneWidget,
          reason: 'the screen under the warning did not get the tap');
      expect(_warning, findsOneWidget);

      await tester.pump(const Duration(minutes: 4, seconds: 59));
      expect(c.read(installerModeActiveProvider), isTrue);
      expect(_warning, findsOneWidget);

      await tester.pump(const Duration(seconds: 1));
      expect(c.read(installerModeActiveProvider), isFalse,
          reason: 'signed out at 30:00: the stray tap did not buy more time');
      expect(_installer(c).authRestores, 1);
      expect(_warning, findsNothing);

      await _finish(tester, c);
    });

    testWidgets('a real timeout says why the installer was signed out',
        (tester) async {
      final c = _container();
      // Mounted the way lib/main.dart mounts it, app messenger included: the
      // guard, then the app's messenger (carrying the global key) around the
      // screens. The messenger is what shapes the notice.
      await tester.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          builder: TextScaleClamp.compose(
            (context, child) => InstallerSessionGuard(
              child: LuminaScaffoldMessenger(
                key: AppRouter.scaffoldMessengerKey,
                child: child ?? const SizedBox.shrink(),
              ),
            ),
          ),
          home: const _Home(),
        ),
      ));

      await tester.pump(const Duration(minutes: 29, seconds: 59));
      expect(_signedOutNotice, findsNothing);
      await tester.pump(const Duration(seconds: 1));

      expect(c.read(installerModeActiveProvider), isFalse);
      final notice = find.text('Installer mode signed out after 30 minutes '
          'with no activity. Enter your PIN to continue.');
      expect(notice, findsOneWidget);
      // Shown as an error: the 4-second error time and a Dismiss button,
      // not the 2 seconds a plain message with no action gets.
      final shown = tester.widget<SnackBar>(find
          .ancestor(of: notice, matching: find.byWidgetPredicate((w) => w is SnackBar))
          .first);
      expect(shown.duration, LuminaMessagePolicy.errorDuration);
      expect(
        find.widgetWithText(SnackBarAction, LuminaMessagePolicy.dismissLabel),
        findsOneWidget,
      );

      await _finish(tester, c);
    });

    testWidgets('"Sign out now" signs out at once, with no timeout notice',
        (tester) async {
      final c = _container();
      c.read(installerSessionProvider.notifier).state = _session();
      await tester.pumpWidget(_app(c));

      await tester.pump(const Duration(minutes: 25));
      await tester.tap(find.text('Sign out now'));
      await tester.pump();

      expect(c.read(installerModeActiveProvider), isFalse);
      expect(c.read(installerSessionProvider), isNull);
      expect(_installer(c).authRestores, 1);
      expect(_warning, findsNothing);
      expect(_signedOutNotice, findsNothing);

      // And nothing arrives later: the timers went with the session.
      await tester.pump(const Duration(hours: 1));
      expect(_warning, findsNothing);
      expect(_signedOutNotice, findsNothing);
      expect(_installer(c).authRestores, 1);

      await _finish(tester, c);
    });

    testWidgets('an exit from elsewhere in the app shows no timeout notice',
        (tester) async {
      final c = _container();
      await tester.pumpWidget(_app(c));

      await tester.pump(const Duration(minutes: 26));
      expect(_warning, findsOneWidget);
      _installer(c).exitInstallerMode();
      await tester.pump();

      expect(_warning, findsNothing,
          reason: 'the warning goes away when installer mode ends');
      expect(_signedOutNotice, findsNothing);
      await tester.pump(const Duration(hours: 1));
      expect(_signedOutNotice, findsNothing);

      await _finish(tester, c);
    });

    testWidgets(
        "with the setup wizard's own warning handler set, the guard shows "
        'nothing of its own', (tester) async {
      final c = _container();
      await tester.pumpWidget(_app(c));
      var wizardWarnings = 0;
      _installer(c).onSessionWarning = () => wizardWarnings++;

      await tester.pump(const Duration(minutes: 25));
      expect(wizardWarnings, 1);
      expect(_warning, findsNothing);

      await _finish(tester, c);
    });

    testWidgets('outside installer mode a tap starts no timer',
        (tester) async {
      final c = _container(active: false);
      // Disposed in tear-down on purpose. The framework fails a test that
      // ends with a timer still pending, and it checks before tear-downs
      // run, so a session timer armed by these taps would fail this test.
      addTearDown(c.dispose);
      await tester.pumpWidget(_app(c));

      await tester.tap(find.text('Any button (0)'));
      await tester.pump();
      await tester.tap(find.text('Any button (1)'));
      await tester.pump();

      await tester.pump(const Duration(minutes: 31));
      expect(c.read(installerModeActiveProvider), isFalse);
      expect(_warning, findsNothing);
      expect(_signedOutNotice, findsNothing);
      expect(_installer(c).authRestores, 0);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
        'the system Back button does not close the page under the warning',
        (tester) async {
      Widget page(String name) => Scaffold(body: Text('PAGE:$name'));
      final router = GoRouter(initialLocation: '/', routes: [
        GoRoute(
          path: '/',
          builder: (_, __) => page('home'),
          routes: [GoRoute(path: 'work', builder: (_, __) => page('work'))],
        ),
      ]);
      addTearDown(router.dispose);
      final c = _container();
      await tester.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: MaterialApp.router(
          routerConfig: router,
          builder: _guardBuilder,
        ),
      ));

      Future<void> open() async {
        router.push('/work');
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('PAGE:work'), findsOneWidget);
      }

      Future<void> back() async {
        await tester.binding.handlePopRoute();
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
      }

      // Control: with no warning showing, Back closes the page as usual.
      await open();
      await back();
      expect(find.text('PAGE:work'), findsNothing);
      expect(find.text('PAGE:home'), findsOneWidget);

      await open();
      await tester.pump(const Duration(minutes: 25));
      expect(_warning, findsOneWidget);
      await back();
      expect(find.text('PAGE:work'), findsOneWidget,
          reason: 'Back must not pop the page the installer was working on');
      expect(_warning, findsOneWidget);

      await tester.tap(find.text('Stay signed in'));
      await tester.pump();
      expect(_warning, findsNothing);
      expect(find.text('PAGE:work'), findsOneWidget);

      // Back is the app's again once the warning is gone.
      await back();
      expect(find.text('PAGE:home'), findsOneWidget);

      await _finish(tester, c);
    });

    testWidgets('the warning lays out cleanly at large text sizes',
        (tester) async {
      for (final profile in TextScaleProfile.standardMatrix) {
        await expectNoTextScaleDefects(
          tester,
          ProviderScope(
            overrides: [
              installerModeActiveProvider
                  .overrideWith((ref) => _TestInstaller(ref)),
            ],
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: nexGenPremiumDarkTheme,
              builder: _guardBuilder,
              home: const Scaffold(body: Center(child: Text('Any screen'))),
            ),
          ),
          profile: profile,
          host: TextScaleHost.none,
          // The harness measures after this one pump. Make it long enough
          // for the warning timer to fire, so the warning is what it measures.
          settle: const Duration(minutes: 25),
        );
        expect(_warning, findsOneWidget, reason: profile.label);
        // Both choices are on screen and can be tapped at this size.
        final screen = Offset.zero & profile.screenSize;
        for (final label in const ['Sign out now', 'Stay signed in']) {
          final rect = tester.getRect(find.text(label));
          expect(screen.contains(rect.topLeft), isTrue,
              reason: '$label at ${profile.label}');
          expect(screen.contains(rect.bottomRight), isTrue,
              reason: '$label at ${profile.label}');
          expect(find.text(label).hitTestable(), findsOneWidget,
              reason: '$label at ${profile.label}');
        }
      }

      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  test('the app root mounts the guard above every navigator', () {
    // Source guard: the guard only works from MaterialApp.router's builder
    // (the one place above the shell, root routes, dialogs and sheets), and
    // the app root cannot be pumped in a test because it needs Firebase.
    final source = File('lib/main.dart').readAsStringSync();
    expect(
      RegExp(r'builder:\s*TextScaleClamp\.compose\(\s*\(context, child\)\s*=>'
              r'\s*InstallerSessionGuard\(')
          .hasMatch(source),
      isTrue,
    );
  });
}
