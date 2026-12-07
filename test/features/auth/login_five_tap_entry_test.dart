// The two hidden five-tap entries on the login screen, pinned after the
// display rename (the wordmark is now `kProductName.toUpperCase()` inside a
// scale-down FittedBox, the sign-in button `ENTER <kProductShortName>`).
//
// As lib/features/auth/login_page.dart defines them today:
//
//   1. STAFF PIN — the logo cluster (hub icon + wordmark) is one opaque
//      `Listener`. Five pointer-downs open `AppRoutes.staffPin`. Every tap
//      restarts a 3-second timer; when it runs out the count goes back to 0.
//   2. REVIEWER REVEAL — the version line at the bottom of the form card is
//      a second opaque `Listener`. Five pointer-downs, with no time window,
//      reveal the "App Store Review" button, which fills in the review
//      account's email.
//
// The "POWERED BY NEX-GEN" subtitle carries NO gesture. The reviewer reveal
// used to live there and was moved to the version line because it stole taps
// from the logo on iOS; the tests below pin the subtitle as inert so it
// cannot quietly take taps from the logo again.
//
// Neither target has a Key, so they are found by what a person sees: the
// wordmark text, the hub icon and the version text.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:nexgen_command/app_router.dart';
import 'package:nexgen_command/app_version.dart';
import 'package:nexgen_command/branding.dart';
import 'package:nexgen_command/features/auth/account_session.dart';
import 'package:nexgen_command/features/auth/login_page.dart';
import 'package:nexgen_command/services/reviewer_seed_service.dart';

import '../setup_auth/setup_auth_fixtures.dart';

// Mirrors of the private constants in `_LoginScreenState`. If the source
// changes them, these change with it.
const int _tapTarget = 5;
const Duration _logoTapWindow = Duration(seconds: 3);

/// The phone the shared text-scale harness uses by default.
const Size _phone = Size(390, 844);

/// A small phone: narrower than the wordmark at its natural size, so the
/// FittedBox is doing real work.
const Size _smallPhone = Size(320, 568);

/// The login screen's horizontal page padding.
const double _pagePadding = 24;

final String _wordmarkText = kProductName.toUpperCase();
final String _legacyLower = kLegacyProductName.toLowerCase();

Finder get _wordmark => find.text(_wordmarkText);
Finder get _logoIcon => find.byIcon(Icons.hub);
Finder get _subtitle => find.text('POWERED BY NEX-GEN');
Finder get _versionLine => find.text('v$kAppVersionName');
Finder get _reviewerButton => find.text('App Store Review');
Finder get _signInButton =>
    find.text('ENTER ${kProductShortName.toUpperCase()}');
Finder get _staffPinPage => find.text('PAGE:${AppRoutes.staffPin}');

/// Records the name of every route pushed onto the router's navigator.
/// go_router names a page after its route's path when the route has no name.
class _PushRecorder extends NavigatorObserver {
  final List<String?> pushed = <String?>[];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushed.add(route.settings.name);
  }
}

/// The pumped login screen and where its router is.
class _Login {
  _Login(this.router, this._recorder);

  final GoRouter router;
  final _PushRecorder _recorder;

  /// How many times the staff PIN route has been pushed.
  int get staffPinPushes => _recorder.pushed
      .where((String? name) => name == AppRoutes.staffPin)
      .length;

  /// The location of the topmost route.
  String get location =>
      router.routerDelegate.currentConfiguration.last.matchedLocation;
}

/// The real [LoginPage] at the app's own login path, in a real GoRouter with
/// stub pages everywhere the screen can send someone. No Firebase: the screen
/// reads no provider while building, and the one it reads on the demo link is
/// replaced with a fake.
Future<_Login> _pumpLogin(WidgetTester tester, {Size size = _phone}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  Widget stub(String name) => Scaffold(body: Center(child: Text('PAGE:$name')));
  final recorder = _PushRecorder();
  final router = GoRouter(
    initialLocation: AppRoutes.login,
    observers: [recorder],
    routes: [
      GoRoute(path: AppRoutes.login, builder: (_, __) => const LoginPage()),
      for (final path in [
        AppRoutes.staffPin,
        AppRoutes.dashboard,
        AppRoutes.demoCode,
        AppRoutes.forgotPassword,
      ])
        GoRoute(path: path, builder: (_, __) => stub(path)),
    ],
  );

  await tester.pumpWidget(ProviderScope(
    overrides: [
      accountSessionProvider.overrideWithValue(
          FakeAccountSession(isSignedIn: false, uid: null, email: null)),
    ],
    child: MaterialApp.router(routerConfig: router),
  ));
  await tester.pumpAndSettle();
  return _Login(router, recorder);
}

/// Taps [target] [times] times with no time passing in between. A plain
/// `pump()` runs a frame without advancing the fake clock, so the taps all
/// land inside any time window.
///
/// [reveal] scrolls the target into view first, for the controls at the
/// bottom of the form card.
Future<void> _tap(
  WidgetTester tester,
  Finder target, {
  int times = 1,
  bool reveal = false,
}) async {
  if (reveal) {
    await tester.ensureVisible(target);
    await tester.pump();
  }
  for (var i = 0; i < times; i++) {
    await tester.tap(target);
    await tester.pump();
  }
}

void _expectStillOnLogin(_Login login, {String? reason}) {
  expect(login.staffPinPushes, 0, reason: reason);
  expect(login.location, AppRoutes.login, reason: reason);
  expect(_staffPinPage, findsNothing, reason: reason);
  expect(_wordmark, findsOneWidget, reason: reason);
}

void _expectOnStaffPin(_Login login, {int pushes = 1}) {
  expect(login.staffPinPushes, pushes);
  expect(login.location, AppRoutes.staffPin);
  expect(_staffPinPage, findsOneWidget);
}

/// Every string the tree would show or read out, on stage or off: all
/// rendered text (a `Text` builds a `RichText`), what is typed in the fields,
/// tooltips and semantics labels.
List<String> _shownStrings(WidgetTester tester) {
  final strings = <String>[];
  for (final w in tester
      .widgetList<RichText>(find.byType(RichText, skipOffstage: false))) {
    strings.add(w.text.toPlainText());
  }
  for (final w in tester.widgetList<EditableText>(
      find.byType(EditableText, skipOffstage: false))) {
    strings.add(w.controller.text);
  }
  for (final w in tester
      .widgetList<Tooltip>(find.byType(Tooltip, skipOffstage: false))) {
    final message = w.message;
    if (message != null) strings.add(message);
  }
  for (final w in tester
      .widgetList<Semantics>(find.byType(Semantics, skipOffstage: false))) {
    final label = w.properties.label;
    if (label != null) strings.add(label);
  }
  return strings;
}

void _expectNoLegacyName(WidgetTester tester, {required String state}) {
  final strings = _shownStrings(tester);
  // Guard against a scan that reads nothing.
  expect(strings, contains(_wordmarkText),
      reason: 'the scan should at least see the wordmark ($state)');
  for (final s in strings) {
    expect(s.toLowerCase(), isNot(contains(_legacyLower)),
        reason: 'the old name is shown on the login screen ($state)');
  }
}

void main() {
  // ── 1. Logo + wordmark → staff PIN ────────────────────────────────────────
  group('logo five-tap — staff PIN entry', () {
    testWidgets('the fifth tap on the wordmark opens the staff PIN route',
        (tester) async {
      final login = await _pumpLogin(tester);
      _expectStillOnLogin(login, reason: 'before any tap');

      for (var n = 1; n < _tapTarget; n++) {
        await _tap(tester, _wordmark);
        await tester.pump(const Duration(milliseconds: 100));
        _expectStillOnLogin(login, reason: 'after tap $n of $_tapTarget');
      }

      await _tap(tester, _wordmark);
      await tester.pumpAndSettle();

      _expectOnStaffPin(login);
    });

    testWidgets('the hub icon and the wordmark are one target', (tester) async {
      final login = await _pumpLogin(tester);

      await _tap(tester, _logoIcon, times: 3);
      _expectStillOnLogin(login, reason: 'three taps on the icon');
      await _tap(tester, _wordmark, times: 2);
      await tester.pumpAndSettle();

      _expectOnStaffPin(login);
    });

    testWidgets('five taps on the icon alone open it too', (tester) async {
      final login = await _pumpLogin(tester);

      await _tap(tester, _logoIcon, times: _tapTarget);
      await tester.pumpAndSettle();

      _expectOnStaffPin(login);
    });

    testWidgets(
        'four taps, a pause past the window, then one more tap does NOT '
        'navigate — the count started over', (tester) async {
      final login = await _pumpLogin(tester);

      await _tap(tester, _wordmark, times: _tapTarget - 1);
      _expectStillOnLogin(login, reason: 'four taps');

      // Fake time: past the 3-second window after the last tap.
      await tester.pump(_logoTapWindow + const Duration(milliseconds: 1));

      // Without the reset this would be the fifth tap.
      await _tap(tester, _wordmark);
      await tester.pumpAndSettle();
      _expectStillOnLogin(login, reason: 'one tap after the window ran out');

      // That tap was number one of a new run: three more are still short...
      await _tap(tester, _wordmark, times: _tapTarget - 2);
      await tester.pumpAndSettle();
      _expectStillOnLogin(login, reason: 'four taps into the new run');

      // ...and the fifth of the new run opens it.
      await _tap(tester, _wordmark);
      await tester.pumpAndSettle();
      _expectOnStaffPin(login);
    });

    testWidgets('a fifth tap just inside the window still counts',
        (tester) async {
      final login = await _pumpLogin(tester);

      await _tap(tester, _wordmark, times: _tapTarget - 1);
      await tester.pump(_logoTapWindow - const Duration(milliseconds: 100));
      _expectStillOnLogin(login, reason: 'waiting inside the window');

      await _tap(tester, _wordmark);
      await tester.pumpAndSettle();

      _expectOnStaffPin(login);
    });

    testWidgets(
        'the window restarts on every tap: five slow taps, each inside the '
        'window of the one before, still open it', (tester) async {
      final login = await _pumpLogin(tester);
      const gap = Duration(milliseconds: 2500);
      // The whole run takes longer than one window.
      expect(gap * (_tapTarget - 1), greaterThan(_logoTapWindow));

      for (var n = 1; n < _tapTarget; n++) {
        await _tap(tester, _wordmark);
        await tester.pump(gap);
        _expectStillOnLogin(login, reason: 'after slow tap $n');
      }
      await _tap(tester, _wordmark);
      await tester.pumpAndSettle();

      _expectOnStaffPin(login);
    });

    testWidgets('a slow run never gets there: a tap every 4 seconds',
        (tester) async {
      final login = await _pumpLogin(tester);

      for (var n = 1; n <= _tapTarget * 2; n++) {
        await _tap(tester, _wordmark);
        await tester.pump(_logoTapWindow + const Duration(seconds: 1));
        _expectStillOnLogin(login, reason: 'after isolated tap $n');
      }
    });

    testWidgets(
        'the count starts over after it opens: back on login, it takes five '
        'more taps', (tester) async {
      final login = await _pumpLogin(tester);

      await _tap(tester, _wordmark, times: _tapTarget);
      await tester.pumpAndSettle();
      _expectOnStaffPin(login);

      login.router.pop();
      await tester.pumpAndSettle();
      expect(login.location, AppRoutes.login);
      expect(_staffPinPage, findsNothing);
      expect(_wordmark, findsOneWidget);

      await _tap(tester, _wordmark, times: _tapTarget - 1);
      await tester.pumpAndSettle();
      expect(login.staffPinPushes, 1, reason: 'four taps after coming back');
      expect(login.location, AppRoutes.login);

      await _tap(tester, _wordmark);
      await tester.pumpAndSettle();
      _expectOnStaffPin(login, pushes: 2);
    });

    testWidgets(
        'on a small phone the wordmark is scaled to fit on one line and '
        'still takes the five taps', (tester) async {
      final login = await _pumpLogin(tester, size: _smallPhone);
      expect(tester.takeException(), isNull);

      final Rect mark = tester.getRect(_wordmark);
      expect(mark.left, greaterThanOrEqualTo(_pagePadding - 0.5));
      expect(mark.right,
          lessThanOrEqualTo(_smallPhone.width - _pagePadding + 0.5));
      // One line of the 40 pt wordmark is about 40-50 px tall before it is
      // scaled down; wrapped onto two lines it would be 80 or more.
      expect(mark.height, lessThan(70),
          reason: 'the wordmark should stay on one line');

      await _tap(tester, _wordmark, times: _tapTarget);
      await tester.pumpAndSettle();

      _expectOnStaffPin(login);
    });
  });

  // ── 2. The subtitle is not a target ───────────────────────────────────────
  group('"POWERED BY NEX-GEN" subtitle', () {
    testWidgets('carries no gesture: taps on it open and reveal nothing',
        (tester) async {
      final login = await _pumpLogin(tester);
      expect(_subtitle, findsOneWidget);

      await _tap(tester, _subtitle, times: _tapTarget * 2);
      await tester.pumpAndSettle();

      _expectStillOnLogin(login, reason: 'ten taps on the subtitle');
      expect(_reviewerButton, findsNothing);
    });

    testWidgets("a tap on it does not count toward the logo's five",
        (tester) async {
      final login = await _pumpLogin(tester);

      await _tap(tester, _wordmark, times: _tapTarget - 1);
      await _tap(tester, _subtitle);
      await tester.pumpAndSettle();
      _expectStillOnLogin(login, reason: 'four logo taps and one subtitle tap');

      await _tap(tester, _wordmark);
      await tester.pumpAndSettle();
      _expectOnStaffPin(login);
    });
  });

  // ── 3. Version line → App Store reviewer reveal ───────────────────────────
  group('version line five-tap — reviewer entry', () {
    testWidgets('the fifth tap reveals the review button, and goes nowhere',
        (tester) async {
      final login = await _pumpLogin(tester);
      expect(_versionLine, findsOneWidget);
      expect(_reviewerButton, findsNothing);

      await _tap(tester, _versionLine, times: _tapTarget - 1, reveal: true);
      expect(_reviewerButton, findsNothing, reason: 'four taps');

      await _tap(tester, _versionLine);
      await tester.pumpAndSettle();

      expect(_reviewerButton, findsOneWidget);
      _expectStillOnLogin(login, reason: 'the reveal is not a navigation');
    });

    testWidgets('there is no time window: a long pause mid-run still counts',
        (tester) async {
      final login = await _pumpLogin(tester);

      await _tap(tester, _versionLine, times: _tapTarget - 1, reveal: true);
      await tester.pump(const Duration(minutes: 1));
      expect(_reviewerButton, findsNothing);

      await _tap(tester, _versionLine);
      await tester.pumpAndSettle();

      expect(_reviewerButton, findsOneWidget);
      _expectStillOnLogin(login);
    });

    testWidgets(
        'the review button fills in the review account email and stays put',
        (tester) async {
      final login = await _pumpLogin(tester);
      String typedEmail() => tester
          .widget<EditableText>(find.byType(EditableText).first)
          .controller
          .text;
      expect(typedEmail(), isEmpty);

      await _tap(tester, _versionLine, times: _tapTarget, reveal: true);
      await tester.pumpAndSettle();
      expect(_reviewerButton, findsOneWidget);

      await _tap(tester, _reviewerButton, reveal: true);

      expect(typedEmail(), ReviewerSeedService.reviewerEmail);
      expect(find.text('Review credentials applied'), findsOneWidget);

      // Let the 2-second snack bar come and go.
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();

      // Once revealed it stays; more taps on the version line change nothing.
      await _tap(tester, _versionLine, times: _tapTarget, reveal: true);
      await tester.pumpAndSettle();
      expect(_reviewerButton, findsOneWidget);
      _expectStillOnLogin(login);
    });

    testWidgets('the two counters are separate', (tester) async {
      final login = await _pumpLogin(tester);

      // Four on the logo, then a whole run on the version line.
      await _tap(tester, _wordmark, times: _tapTarget - 1);
      await _tap(tester, _versionLine, times: _tapTarget, reveal: true);
      await tester.pump();

      expect(_reviewerButton, findsOneWidget);
      _expectStillOnLogin(login,
          reason: 'version-line taps must not finish the logo run');

      // No time has passed, so the logo run is still open: one more opens it.
      await _tap(tester, _wordmark, reveal: true);
      await tester.pumpAndSettle();
      _expectOnStaffPin(login);
    });
  });

  // ── 4. The name on the screen ─────────────────────────────────────────────
  group('branding on the login screen', () {
    testWidgets('the wordmark and the sign-in button carry the new name',
        (tester) async {
      await _pumpLogin(tester);

      // The constants themselves must not smuggle the old name back in.
      expect(_wordmarkText.toLowerCase(), isNot(contains(_legacyLower)));
      expect(kProductShortName.toLowerCase(), isNot(contains(_legacyLower)));

      expect(_wordmark, findsOneWidget);
      expect(_logoIcon, findsOneWidget);
      expect(_signInButton, findsOneWidget);
      expect(_subtitle, findsOneWidget);

      expect(find.text(kLegacyProductName.toUpperCase()), findsNothing);
      expect(find.text('ENTER ${kLegacyProductName.toUpperCase()}'),
          findsNothing);
      expect(find.textContaining(kLegacyProductName), findsNothing);
      _expectNoLegacyName(tester, state: 'as first shown');
    });

    testWidgets(
        'no state of the screen shows the old name: review button revealed, '
        'validation errors', (tester) async {
      await _pumpLogin(tester);

      await _tap(tester, _versionLine, times: _tapTarget, reveal: true);
      await tester.pumpAndSettle();
      expect(_reviewerButton, findsOneWidget);
      _expectNoLegacyName(tester, state: 'review button revealed');

      // Empty form: validation stops before anything talks to an account.
      await _tap(tester, _signInButton, reveal: true);
      await tester.pumpAndSettle();
      expect(find.text('Email is required'), findsOneWidget);
      expect(find.text('Password is required'), findsOneWidget);
      _expectNoLegacyName(tester, state: 'validation errors');
      // The reset-password dialog is not opened here: its header row
      // overflows under the fixed-width test font (unrelated to branding, and
      // the dialog carries no product name), which would fail the test for a
      // reason it is not about.
    });
  });
}
