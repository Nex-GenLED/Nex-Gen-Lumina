// The app's status messages: short, one at a time, dismissible by a tap, and
// clear of the nav dock.
//
// Every `ScaffoldMessenger.of(context).showSnackBar(...)` in the app goes
// through LuminaScaffoldMessenger (shared/messages/lumina_messenger.dart).
// Before it, measured on build 135:
//
//   * a message with an action ("Applied … / Adjust", the schedule Retry, the
//     delete Undo) was still on screen a minute later — Flutter 3.38+ makes a
//     SnackBar with an action persistent;
//   * the third of three messages first appeared 9.5 s after it was asked for;
//   * a message in the main shell was drawn at y 743–800 over a dock at
//     y 700–800, and swallowed the taps meant for the dock.
//
// These tests run on fake time (testWidgets): nothing here waits on a clock.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/app_theme.dart';
import 'package:nexgen_command/shared/messages/lumina_messenger.dart';
import 'package:nexgen_command/widgets/navigation/glass_dock_nav_bar.dart';
import 'package:nexgen_command/widgets/navigation/nav_bar_inset.dart';

const _page = Key('page');

/// A page under the app's messenger, as main.dart mounts it.
Widget _app({
  Widget? home,
  double textScale = 1.0,
  bool accessibleNavigation = false,
  Key? messengerKey,
}) {
  return MaterialApp(
    theme: nexGenPremiumDarkTheme,
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(textScale),
        accessibleNavigation: accessibleNavigation,
      ),
      child: LuminaScaffoldMessenger(key: messengerKey, child: child!),
    ),
    home: home ??
        const Scaffold(body: Center(child: Text('page', key: _page))),
  );
}

ScaffoldMessengerState _messenger(WidgetTester tester) =>
    ScaffoldMessenger.of(tester.element(find.byKey(_page)));

/// Lets a message finish arriving. Its timer starts on the frame that sees
/// the entrance animation complete.
Future<void> _arrive(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

/// Lets a message that has started leaving finish leaving. (The first frame
/// only starts the exit animation's clock.)
Future<void> _leave(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump();
}

/// The visible surface of the message on screen (the SnackBar widget's own
/// box also includes its transparent margin).
Rect _surface(WidgetTester tester) => tester.getRect(find
    .descendant(of: find.byType(SnackBar), matching: find.byType(Material))
    .first);

void main() {
  group('how long a message stays', () {
    testWidgets('information is gone after 2 seconds', (tester) async {
      await tester.pumpWidget(_app());
      // The app's default duration is 4 s; the call site asks for nothing.
      _messenger(tester)
          .showSnackBar(const SnackBar(content: Text('Schedule saved')));
      await _arrive(tester);
      expect(find.text('Schedule saved'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 1900));
      expect(find.text('Schedule saved'), findsOneWidget,
          reason: 'still up just before 2 s');

      await tester.pump(const Duration(milliseconds: 100));
      await _leave(tester);
      expect(find.text('Schedule saved'), findsNothing,
          reason: '2 s on screen, then it leaves by itself');
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a long call-site duration is shortened, a short one is kept',
        (tester) async {
      await tester.pumpWidget(_app());
      _messenger(tester).showSnackBar(const SnackBar(
        content: Text('Heads-up text'),
        duration: Duration(seconds: 8),
      ));
      await _arrive(tester);
      await tester.pump(const Duration(seconds: 2));
      await _leave(tester);
      expect(find.byType(SnackBar), findsNothing,
          reason: '8 s at the call site is 2 s on screen');

      _messenger(tester).showSnackBar(const SnackBar(
        content: Text('Copied'),
        duration: Duration(seconds: 1),
      ));
      await _arrive(tester);
      await tester.pump(const Duration(seconds: 1));
      await _leave(tester);
      expect(find.byType(SnackBar), findsNothing,
          reason: 'a message that asked for less than 2 s is not made longer');
    });

    testWidgets('an error is gone after 4 seconds and has a Dismiss action',
        (tester) async {
      await tester.pumpWidget(_app());
      _messenger(tester).showSnackBar(const SnackBar(
        content: Text("Couldn't reach your lights"),
        backgroundColor: Colors.red,
        duration: Duration(seconds: 8),
      ));
      await _arrive(tester);
      expect(find.widgetWithText(SnackBarAction, 'Dismiss'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 3900));
      expect(find.text("Couldn't reach your lights"), findsOneWidget,
          reason: 'still up just before 4 s');

      await tester.pump(const Duration(milliseconds: 100));
      await _leave(tester);
      expect(find.byType(SnackBar), findsNothing,
          reason: '4 s on screen, then it leaves by itself');
    });

    testWidgets('the Dismiss action removes an error at once', (tester) async {
      await tester.pumpWidget(_app());
      LuminaMessages.error(
          tester.element(find.byKey(_page)), 'Schedule sync failed');
      await _arrive(tester);
      expect(find.text('Schedule sync failed'), findsOneWidget);

      await tester.tap(find.widgetWithText(SnackBarAction, 'Dismiss'));
      await _leave(tester);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a message with an action no longer stays for ever, and its '
        'action still works', (tester) async {
      await tester.pumpWidget(_app());
      var adjusted = 0;
      SnackBar applied() => SnackBar(
            content: const Text('Applied Candy Cane'),
            duration: const Duration(seconds: 6),
            action: SnackBarAction(label: 'Adjust', onPressed: () => adjusted++),
          );

      _messenger(tester).showSnackBar(applied());
      await _arrive(tester);
      // Long enough to reach the action: 4 s, not the 2 s of plain info.
      await tester.pump(const Duration(milliseconds: 3900));
      expect(find.text('Applied Candy Cane'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 100));
      await _leave(tester);
      expect(find.byType(SnackBar), findsNothing,
          reason: 'on build 135 this message was still up a minute later');

      _messenger(tester).showSnackBar(applied());
      await _arrive(tester);
      await tester.tap(find.widgetWithText(SnackBarAction, 'Adjust'));
      await _leave(tester);
      expect(adjusted, 1);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('an error that has its own action keeps it and gains a close '
        'button', (tester) async {
      await tester.pumpWidget(_app());
      var retried = 0;
      _messenger(tester).showSnackBar(SnackBar(
        content: const Text("Schedule couldn't be saved"),
        duration: const Duration(seconds: 10),
        action: SnackBarAction(label: 'RETRY', onPressed: () => retried++),
      ));
      await _arrive(tester);
      expect(find.widgetWithText(SnackBarAction, 'RETRY'), findsOneWidget);
      expect(find.widgetWithText(SnackBarAction, 'Dismiss'), findsNothing);
      final close = find.descendant(
          of: find.byType(SnackBar), matching: find.byIcon(Icons.close));
      expect(close, findsOneWidget);

      await tester.tap(close);
      await _leave(tester);
      expect(find.byType(SnackBar), findsNothing);
      expect(retried, 0);
    });
  });

  group('one message at a time', () {
    testWidgets('a new message replaces the one on screen at once',
        (tester) async {
      await tester.pumpWidget(_app());
      final messenger = _messenger(tester);
      messenger.showSnackBar(const SnackBar(content: Text('Applied Aurora')));
      await _arrive(tester);
      expect(find.text('Applied Aurora'), findsOneWidget);

      messenger.showSnackBar(const SnackBar(content: Text('Applied Ember')));
      await tester.pump();
      expect(find.text('Applied Aurora'), findsNothing,
          reason: 'replaced on the very next frame, not after its own 2 s');
      expect(find.text('Applied Ember'), findsOneWidget);
    });

    testWidgets('no queue builds up behind a burst of messages',
        (tester) async {
      await tester.pumpWidget(_app());
      final messenger = _messenger(tester);
      for (final name in ['one', 'two', 'three', 'four', 'five']) {
        messenger.showSnackBar(SnackBar(content: Text('Applied $name')));
      }
      await _arrive(tester);
      expect(find.text('Applied five'), findsOneWidget,
          reason: 'the last one asked for is the one on screen');
      expect(find.byType(SnackBar), findsOneWidget);

      await tester.pump(const Duration(seconds: 2));
      await _leave(tester);
      expect(find.byType(SnackBar), findsNothing,
          reason: 'nothing was waiting behind it (build 135 took 9.5 s to '
              'reach the third of three)');
    });

    testWidgets('the same message again is not shown twice, and does not '
        'restart its time', (tester) async {
      await tester.pumpWidget(_app());
      final messenger = _messenger(tester);
      final first =
          messenger.showSnackBar(const SnackBar(content: Text('Saved')));
      await _arrive(tester);
      await tester.pump(const Duration(seconds: 1));

      final second =
          messenger.showSnackBar(const SnackBar(content: Text('Saved')));
      expect(identical(first, second), isTrue,
          reason: 'the repeat is the message already on screen');
      await tester.pump();
      expect(find.text('Saved'), findsOneWidget);

      await tester.pump(const Duration(seconds: 1));
      await _leave(tester);
      expect(find.byType(SnackBar), findsNothing,
          reason: '2 s from the first one, not from the repeat');
    });

    testWidgets('the same words after the first has gone show again',
        (tester) async {
      await tester.pumpWidget(_app());
      final messenger = _messenger(tester);
      messenger.showSnackBar(const SnackBar(content: Text('Saved')));
      await _arrive(tester);
      // The common "refresh" idiom: hide, then show the same words.
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('Saved')));
      await _arrive(tester);
      expect(find.text('Saved'), findsOneWidget,
          reason: 'a message on its way out does not swallow the next one');

      await tester.pump(const Duration(seconds: 2));
      await _leave(tester);
      messenger.showSnackBar(const SnackBar(content: Text('Saved')));
      await _arrive(tester);
      expect(find.text('Saved'), findsOneWidget);
    });

    testWidgets('an error and an info with the same words are different '
        'messages', (tester) async {
      await tester.pumpWidget(_app());
      final context = tester.element(find.byKey(_page));
      LuminaMessages.info(context, 'Front porch');
      await _arrive(tester);
      LuminaMessages.error(context, 'Front porch');
      await _arrive(tester);
      expect(find.widgetWithText(SnackBarAction, 'Dismiss'), findsOneWidget);
    });
  });

  group('a tap or a swipe dismisses any message', () {
    testWidgets('a tap on the message removes it at once', (tester) async {
      await tester.pumpWidget(_app());
      _messenger(tester)
          .showSnackBar(const SnackBar(content: Text('Schedule saved')));
      await _arrive(tester);

      await tester.tap(find.text('Schedule saved'));
      await tester.pump();
      expect(find.byType(SnackBar), findsNothing,
          reason: 'gone on the next frame, with no exit animation to wait on');
    });

    testWidgets('a tap on the padding around the words counts too',
        (tester) async {
      await tester.pumpWidget(_app());
      _messenger(tester)
          .showSnackBar(const SnackBar(content: Text('Schedule saved')));
      await _arrive(tester);

      final surface = _surface(tester);
      await tester.tapAt(surface.centerRight - const Offset(6, 0));
      await tester.pump();
      expect(find.byType(SnackBar), findsNothing,
          reason: 'the whole message is the target, not only its text');
    });

    testWidgets('a sideways swipe removes it', (tester) async {
      await tester.pumpWidget(_app());
      _messenger(tester)
          .showSnackBar(const SnackBar(content: Text('Schedule saved')));
      await _arrive(tester);

      await tester.drag(find.text('Schedule saved'), const Offset(-120, 0));
      await tester.pump();
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a downward swipe still removes it', (tester) async {
      await tester.pumpWidget(_app());
      _messenger(tester)
          .showSnackBar(const SnackBar(content: Text('Schedule saved')));
      await _arrive(tester);

      await tester.drag(find.text('Schedule saved'), const Offset(0, 120));
      await _leave(tester);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('an error and an in-progress message can be tapped away too',
        (tester) async {
      await tester.pumpWidget(_app());
      final context = tester.element(find.byKey(_page));
      LuminaMessages.error(context, 'Schedule sync failed');
      await _arrive(tester);
      await tester.tap(find.text('Schedule sync failed'));
      await tester.pump();
      expect(find.byType(SnackBar), findsNothing);

      LuminaMessages.progress(context, 'Saving…');
      await _arrive(tester);
      await tester.tap(find.text('Saving…'));
      await tester.pump();
      expect(find.byType(SnackBar), findsNothing);
    });
  });

  group('an in-progress message', () {
    testWidgets('clears the moment the operation completes, not on a timer',
        (tester) async {
      await tester.pumpWidget(_app());
      final work = Completer<String>();
      String? result;
      unawaited(LuminaMessages.during(
        tester.element(find.byKey(_page)),
        'Syncing…',
        () => work.future,
      ).then((value) => result = value));
      await _arrive(tester);
      expect(find.text('Syncing…'), findsOneWidget);
      expect(
          find.descendant(
              of: find.byType(SnackBar),
              matching: find.byType(CircularProgressIndicator)),
          findsOneWidget);

      // Far past any info or error time: it is waiting on the work.
      await tester.pump(const Duration(seconds: 45));
      expect(find.text('Syncing…'), findsOneWidget);

      work.complete('done');
      await tester.pump();
      expect(result, 'done');
      expect(find.byType(SnackBar), findsNothing,
          reason: 'gone on the frame the operation finished');
    });

    testWidgets('clears when the operation throws', (tester) async {
      await tester.pumpWidget(_app());
      final work = Completer<void>();
      Object? caught;
      unawaited(LuminaMessages.during(
        tester.element(find.byKey(_page)),
        'Saving…',
        () => work.future,
      ).catchError((Object e) {
        caught = e;
      }));
      await _arrive(tester);
      expect(find.text('Saving…'), findsOneWidget);

      work.completeError(StateError('no answer'));
      await tester.pump();
      expect(caught, isA<StateError>());
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('the result message shown at the end is not taken down with '
        'it', (tester) async {
      await tester.pumpWidget(_app());
      final messenger = _messenger(tester);
      final saving = LuminaMessages.progressOn(messenger, 'Saving…')!;
      await _arrive(tester);

      // The order a call site that reports from a catch block produces:
      // the result first, then the finally that ends the progress message.
      messenger.showSnackBar(const SnackBar(content: Text('Saved "Evening"')));
      saving.done();
      await _arrive(tester);
      expect(find.text('Saving…'), findsNothing);
      expect(find.text('Saved "Evening"'), findsOneWidget,
          reason: 'done() removes only its own message');
      saving.done(); // and may be called again
      await tester.pump();
      expect(find.text('Saved "Evening"'), findsOneWidget);
    });

    testWidgets('never becomes a permanent banner: an abandoned one leaves '
        'at the backstop', (tester) async {
      await tester.pumpWidget(_app());
      LuminaMessages.progress(tester.element(find.byKey(_page)), 'Saving…');
      await _arrive(tester);
      await tester.pump(LuminaMessagePolicy.progressBackstop);
      await _leave(tester);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a hand-built SnackBar with a progress ring is treated as '
        'in-progress, not cut to 2 s', (tester) async {
      await tester.pumpWidget(_app());
      _messenger(tester).showSnackBar(const SnackBar(
        duration: Duration(seconds: 30),
        content: Row(children: [
          SizedBox(
              width: 16, height: 16, child: CircularProgressIndicator()),
          SizedBox(width: 12),
          Text('Re-syncing controller…'),
        ]),
      ));
      await _arrive(tester);
      await tester.pump(const Duration(seconds: 20));
      expect(find.text('Re-syncing controller…'), findsOneWidget);
      _messenger(tester).removeCurrentSnackBar();
      await tester.pump();
    });
  });

  group('messages stay clear of the nav dock', () {
    const safeBottom = 34.0;
    const dockKey = Key('dock');

    void useDevice(WidgetTester tester, {Size size = const Size(390, 844)}) {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = size;
      tester.view.padding = const FakeViewPadding(bottom: safeBottom);
      tester.view.viewPadding = const FakeViewPadding(bottom: safeBottom);
      addTearDown(tester.view.reset);
    }

    /// The main shell as MainScaffold builds it: the shell Scaffold with the
    /// real dock, and a tab page with a Scaffold of its own inside it.
    Widget shell({required ValueChanged<int> onDockTap, double textScale = 1}) {
      return _app(
        textScale: textScale,
        home: NavBarShellScaffold(
          body: const Scaffold(body: Center(child: Text('page', key: _page))),
          navBar: GlassDockNavBar(key: dockKey, index: 0, onTap: onDockTap),
        ),
      );
    }

    // The dock's Lumina button animates without end: fixed frames, never
    // pumpAndSettle.
    Future<void> frames(WidgetTester tester) async {
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets('a message floats above the dock with a margin',
        (tester) async {
      useDevice(tester);
      await tester.pumpWidget(shell(onDockTap: (_) {}));
      await frames(tester);

      _messenger(tester)
          .showSnackBar(const SnackBar(content: Text('Schedule saved')));
      await frames(tester);

      final dock = tester.getRect(find.byKey(dockKey));
      final message = _surface(tester);
      expect(message.bottom, lessThanOrEqualTo(dock.top - 8),
          reason: 'message $message must end at least 8 px above dock $dock '
              '(build 135: 743–800 over a dock at 700–800)');
      expect(message.overlaps(dock), isFalse);
    });

    testWidgets('the dock buttons take taps while a message is up',
        (tester) async {
      useDevice(tester);
      final taps = <int>[];
      await tester.pumpWidget(shell(onDockTap: taps.add));
      await frames(tester);

      // An error with a Dismiss action: the tallest, widest message.
      LuminaMessages.error(tester.element(find.byKey(_page)),
          "Couldn't reach your lights — check your connection");
      await frames(tester);
      expect(find.byType(SnackBar), findsOneWidget);

      for (final label in ['Home', 'Schedule', 'Explore', 'System']) {
        await tester.tap(find.text(label));
        await tester.pump();
      }
      expect(taps, [0, 1, 2, 3],
          reason: 'every dock button is reachable through the message');
      expect(find.byType(SnackBar), findsOneWidget,
          reason: 'and a tap on the dock is not a tap on the message');
    });

    testWidgets('clear of the dock at 320 dp and 1.3x text, with no overflow',
        (tester) async {
      useDevice(tester, size: const Size(320, 640));
      await tester.pumpWidget(shell(onDockTap: (_) {}, textScale: 1.3));
      await frames(tester);

      LuminaMessages.error(tester.element(find.byKey(_page)),
          "Couldn't turn every channel on — check your connection");
      await frames(tester);

      final dock = tester.getRect(find.byKey(dockKey));
      final message = _surface(tester);
      expect(message.bottom, lessThanOrEqualTo(dock.top - 8));
      expect(message.left, greaterThanOrEqualTo(0));
      expect(message.right, lessThanOrEqualTo(320));
      expect(find.widgetWithText(SnackBarAction, 'Dismiss'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('clear of the dock while the keyboard is open',
        (tester) async {
      useDevice(tester);
      await tester.pumpWidget(shell(onDockTap: (_) {}));
      await frames(tester);
      // As the platform reports an open keyboard: the inset appears and the
      // bottom padding it covers goes to zero.
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      tester.view.padding = FakeViewPadding.zero;
      await frames(tester);

      _messenger(tester)
          .showSnackBar(const SnackBar(content: Text('Schedule saved')));
      await frames(tester);

      final dock = tester.getRect(find.byKey(dockKey));
      final message = _surface(tester);
      expect(message.bottom, lessThanOrEqualTo(dock.top - 8));
    });

    testWidgets('a page outside the shell keeps the ordinary position',
        (tester) async {
      useDevice(tester);
      await tester.pumpWidget(_app());
      _messenger(tester)
          .showSnackBar(const SnackBar(content: Text('Schedule saved')));
      await _arrive(tester);

      final message = _surface(tester);
      expect(message.bottom, 844 - safeBottom - kFloatingMessageInset.bottom,
          reason: 'no dock on this route, so no dock-height gap under it');
    });

    testWidgets('the tab page still sees the ordinary message inset',
        (tester) async {
      useDevice(tester);
      late EdgeInsets? seen;
      await tester.pumpWidget(_app(
        home: NavBarShellScaffold(
          body: Scaffold(body: Builder(builder: (context) {
            seen = Theme.of(context).snackBarTheme.insetPadding;
            return const Center(child: Text('page', key: _page));
          })),
          navBar: GlassDockNavBar(index: 0, onTap: (_) {}),
        ),
      ));
      await frames(tester);
      expect(seen, nexGenPremiumDarkTheme.snackBarTheme.insetPadding,
          reason: 'only the shell Scaffold\'s own messages carry the lift');
    });
  });

  group('screen readers', () {
    testWidgets('a message is still announced as a live region, with a '
        'dismiss action', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(_app());
      _messenger(tester)
          .showSnackBar(const SnackBar(content: Text('Schedule saved')));
      await _arrive(tester);

      final node = tester.getSemantics(find.text('Schedule saved'));
      SemanticsNode? live = node;
      while (live != null && !live.flagsCollection.isLiveRegion) {
        live = live.parent;
      }
      expect(live, isNotNull,
          reason: 'the live region is what makes the message get read out');
      expect(
          live!.getSemanticsData().hasAction(SemanticsAction.dismiss), isTrue);
      expect(find.bySemanticsLabel('Schedule saved'), findsOneWidget,
          reason: 'the words are not hidden behind the tap target');
      handle.dispose();
    });

    testWidgets('with a screen reader on, a message that has an action waits '
        'to be dismissed', (tester) async {
      await tester.pumpWidget(_app(accessibleNavigation: true));
      LuminaMessages.error(
          tester.element(find.byKey(_page)), 'Schedule sync failed');
      await _arrive(tester);

      await tester.pump(const Duration(seconds: 30));
      expect(find.text('Schedule sync failed'), findsOneWidget,
          reason: 'four seconds is not long enough to reach Dismiss by swipe '
              'navigation');

      await tester.tap(find.widgetWithText(SnackBarAction, 'Dismiss'));
      await _leave(tester);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('with a screen reader on, plain information still leaves',
        (tester) async {
      await tester.pumpWidget(_app(accessibleNavigation: true));
      _messenger(tester)
          .showSnackBar(const SnackBar(content: Text('Schedule saved')));
      await _arrive(tester);
      await tester.pump(const Duration(seconds: 2));
      await _leave(tester);
      expect(find.byType(SnackBar), findsNothing);
    });
  });

  group('the messenger is the one services use too', () {
    testWidgets('a message shown through the global key is shaped the same',
        (tester) async {
      final key = GlobalKey<ScaffoldMessengerState>();
      await tester.pumpWidget(_app(messengerKey: key));
      expect(key.currentState, isA<LuminaScaffoldMessengerState>());

      key.currentState!.showSnackBar(SnackBar(
        content: const Text("Schedule couldn't be saved — unavailable"),
        duration: const Duration(seconds: 10),
        action: SnackBarAction(label: 'RETRY', onPressed: () {}),
      ));
      await _arrive(tester);
      await tester.pump(const Duration(seconds: 4));
      await _leave(tester);
      expect(find.byType(SnackBar), findsNothing);
    });
  });

  group('LuminaMessagePolicy', () {
    LuminaMessageKind kind(String text, {Color? color}) =>
        LuminaMessagePolicy.kindOf(
            SnackBar(content: Text(text), backgroundColor: color));

    test('the colours the app puts behind a failure or a warning', () {
      for (final color in <Color>[
        Colors.red,
        Colors.red.shade600,
        Colors.red.shade700,
        Colors.red.shade800,
        Colors.redAccent,
        Colors.orange,
        Colors.orange.shade700,
        Colors.orange.shade800,
        Colors.amber,
        Colors.amber.shade700,
        Colors.amber.shade800,
        const Color(0xFFFFAB00), // NexGenPalette.amber
        const Color(0xFFFF6B6B), // the theme's error colour
      ]) {
        expect(LuminaMessagePolicy.isAlertColor(color), isTrue,
            reason: '$color');
      }
      for (final color in <Color>[
        Colors.green,
        Colors.green.shade600,
        Colors.green.shade700,
        const Color(0xFF2ECC71),
        const Color(0xFF00D4FF), // NexGenPalette.cyan
        const Color(0xFF00E5A0), // NexGenPalette.green
        const Color(0xFF111527), // NexGenPalette.gunmetal
        const Color(0xE6111527), // NexGenPalette.gunmetal90
        Colors.grey.shade800,
        Colors.cyan.shade700,
      ]) {
        expect(LuminaMessagePolicy.isAlertColor(color), isFalse,
            reason: '$color');
      }
    });

    test('a red or amber background is an error whatever the words say', () {
      expect(kind('Controller added', color: Colors.amber.shade800),
          LuminaMessageKind.error);
      expect(kind('Done', color: Colors.red), LuminaMessageKind.error);
    });

    test('with no alert colour, the words decide', () {
      const errors = [
        "Couldn't reach your lights — check your connection",
        'Couldn’t reach your lights. Check the connection.',
        'Schedule sync failed',
        'Failed to save: boom',
        'Could not restore "Evening"',
        "Can't reach your lights — they are NOT showing this preview.",
        'Sign in failed: wrong password',
        'Invalid invite code.',
        'Zone name is required',
        'Run length must be greater than 0',
        'Please enter a segment name',
        'Select at least one day',
        'No controller selected.',
        'Nothing saved. Sunrise is not available here.',
        'Profile not loaded — try again in a moment.',
        'Add a team on the Game Day screen first.',
        "Heads up — your 'Evening' schedule turns the lights off at 11 pm.",
        "Some features like home network detection won't work.",
        '"Porch" has no saved look to apply.',
      ];
      for (final text in errors) {
        expect(kind(text), LuminaMessageKind.error, reason: text);
      }
      const infos = [
        'Schedules synced to controller',
        'Applied: Candy Cane',
        'Saved "Evening" to My Designs',
        'Invite code copied!',
        'Channel added to your shows',
        'Show channels reset to your roofline design',
        'Controller re-synced successfully',
        'Password reset email sent! Check your inbox.',
        'Simple Mode enabled! Navigation simplified to Home and Settings.',
        'Testing lights — flashing white for 3 seconds',
        'Welcome back to Maple Street!',
        'Removed "Aurora" from My Favorites',
      ];
      for (final text in infos) {
        expect(kind(text), LuminaMessageKind.info, reason: text);
      }
    });

    test('the durations', () {
      Duration time(SnackBar bar) => LuminaMessagePolicy.durationFor(
          LuminaMessagePolicy.kindOf(bar), bar);

      expect(time(const SnackBar(content: Text('Saved'))),
          const Duration(seconds: 2));
      expect(
          time(const SnackBar(
              content: Text('Saved'), duration: Duration(seconds: 1))),
          const Duration(seconds: 1));
      expect(
          time(const SnackBar(
              content: Text('Save failed'), duration: Duration(seconds: 2))),
          const Duration(seconds: 4));
      expect(
          time(const SnackBar(
              content: Text('Save failed'), duration: Duration(seconds: 12))),
          const Duration(seconds: 4));
      expect(
          time(SnackBar(
              content: const Text('Deleted "Evening"'),
              duration: const Duration(seconds: 6),
              action: SnackBarAction(label: 'Undo', onPressed: () {}))),
          const Duration(seconds: 4));
      expect(
          time(const LuminaSnackBar(
              kind: LuminaMessageKind.progress,
              duration: Duration(minutes: 10),
              content: Text('Saving…'))),
          LuminaMessagePolicy.progressBackstop);
    });

    test('reads the words out of the usual content shapes', () {
      expect(LuminaMessagePolicy.textOf(const Text('Saved')), 'Saved');
      expect(
          LuminaMessagePolicy.textOf(const Row(children: [
            Icon(Icons.check),
            SizedBox(width: 8),
            Expanded(child: Text('Saved to My Designs')),
          ])),
          'Saved to My Designs');
      expect(
          LuminaMessagePolicy.textOf(const Padding(
              padding: EdgeInsets.all(4),
              child: Column(children: [Text('Line one'), Text('Line two')]))),
          'Line one Line two');
      expect(LuminaMessagePolicy.textOf(const SizedBox.shrink()), isNull);
    });
  });
}
