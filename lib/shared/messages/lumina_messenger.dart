// lib/shared/messages/lumina_messenger.dart
//
// THE ONE PLACE a status message ("snack bar") is shaped.
//
// The app shows its transient messages through `ScaffoldMessenger` from about
// five hundred call sites, each with its own duration, colour and action.
// Three things followed from that, and all three were on screen at once:
//
//   * A message with an action never left. Since Flutter 3.38 a `SnackBar`
//     that carries an action defaults to `persist: true`, so "Applied …" with
//     its Adjust button, the schedule Retry and the delete Undo stayed until
//     they were swiped away.
//   * Messages queued. Three taps on three patterns took about ten seconds
//     to work through, each message describing a tap that was already old.
//   * The only way out was a downward swipe that nothing on screen hinted at.
//
// [LuminaScaffoldMessenger] sits where the app's messenger sits (see
// main.dart), so every one of those call sites goes through
// [LuminaScaffoldMessengerState.showSnackBar] without being edited. It keeps
// what the message says and what its action does, and decides only how the
// message is shown:
//
//   * information and success: [LuminaMessagePolicy.infoDuration];
//   * errors and warnings: [LuminaMessagePolicy.errorDuration], with a
//     Dismiss action (a close icon when the message already has an action);
//   * a message with an action of its own gets the longer time, so the
//     action can still be reached;
//   * one message at a time: a new one replaces the one on screen at once,
//     and the same message again is not shown twice;
//   * a tap anywhere on the message, or a swipe down or sideways, removes it;
//   * an in-progress message ([LuminaMessages.progress]) is cleared by the
//     code that started it, the moment the work ends.
//
// Where a message sits is not decided here: it is the Scaffold's job, and
// the shell tells its Scaffold where the nav dock's top edge is (see
// `NavBarShellScaffold` in widgets/navigation/nav_bar_inset.dart).

import 'dart:async';

import 'package:flutter/material.dart';

/// What a status message is. It decides how long the message stays.
enum LuminaMessageKind {
  /// Something happened, or went well. Leaves by itself, quickly.
  info,

  /// Something failed, was refused, or needs the customer's attention.
  /// Stays a little longer and can be dismissed with a button.
  error,

  /// Work is under way. Cleared by the code that started it, when it ends.
  progress,
}

/// A [SnackBar] that says what it is instead of leaving the messenger to
/// work it out. New code should prefer [LuminaMessages]; this is for a call
/// site that needs a custom [content].
class LuminaSnackBar extends SnackBar {
  /// Creates a message of the given [kind].
  const LuminaSnackBar({
    super.key,
    required super.content,
    required this.kind,
    super.action,
    super.backgroundColor,
    super.duration,
  });

  /// What this message is.
  final LuminaMessageKind kind;
}

/// How long each kind of message stays, and how a plain [SnackBar] is
/// recognised as one kind or another.
class LuminaMessagePolicy {
  const LuminaMessagePolicy._();

  /// Information and success messages.
  static const Duration infoDuration = Duration(seconds: 2);

  /// Errors and warnings, and any message that carries an action.
  static const Duration errorDuration = Duration(seconds: 4);

  /// The longest an in-progress message may stay if the code that showed it
  /// never clears it. A backstop, not a timer anything is designed around.
  static const Duration progressBackstop = Duration(minutes: 2);

  /// The label of the action added to an error that has none of its own.
  static const String dismissLabel = 'Dismiss';

  /// What [snackBar] is.
  ///
  /// A [LuminaSnackBar] says so itself. Otherwise: a progress ring in the
  /// content means work is under way; a red, orange or amber background is
  /// how the app has always marked a failure or a warning; and failing
  /// both, the words decide ([looksLikeError]).
  static LuminaMessageKind kindOf(SnackBar snackBar) {
    if (snackBar is LuminaSnackBar) return snackBar.kind;
    final scan = _ContentScan.of(snackBar.content);
    if (scan.hasProgressIndicator) return LuminaMessageKind.progress;
    final background = snackBar.backgroundColor;
    if (background != null && isAlertColor(background)) {
      return LuminaMessageKind.error;
    }
    final text = scan.text;
    if (text != null && looksLikeError(text)) return LuminaMessageKind.error;
    return LuminaMessageKind.info;
  }

  /// How long [snackBar] stays, given its [kind].
  ///
  /// Nothing is ever made to stay longer than its call site asked, except an
  /// error, which always gets [errorDuration].
  static Duration durationFor(LuminaMessageKind kind, SnackBar snackBar) {
    switch (kind) {
      case LuminaMessageKind.error:
        return errorDuration;
      case LuminaMessageKind.progress:
        return _shorter(snackBar.duration, progressBackstop);
      case LuminaMessageKind.info:
        // An action needs long enough to be reached.
        if (snackBar.action != null) return errorDuration;
        return _shorter(snackBar.duration, infoDuration);
    }
  }

  static Duration _shorter(Duration a, Duration b) => a < b ? a : b;

  /// The words of [content], when it is built from plain text widgets.
  /// Null when the content cannot be read without building it.
  static String? textOf(Widget content) => _ContentScan.of(content).text;

  /// True for the reds, oranges and ambers the app uses behind a failure or
  /// a warning. Greens, cyans, greys and the dark surface are not alerts.
  static bool isAlertColor(Color color) {
    final hsv = HSVColor.fromColor(color);
    if (hsv.saturation < 0.45 || hsv.value < 0.45) return false;
    return hsv.hue < 50 || hsv.hue >= 335;
  }

  /// True when [text] reads as a failure, a refusal or a "do this first".
  ///
  /// Used only for a message with no alert colour behind it. Erring towards
  /// "error" is the safe side: it costs two more seconds and a Dismiss
  /// button, where the other mistake hides a failure after two.
  static bool looksLikeError(String text) => _errorWords.hasMatch(text);

  static final RegExp _errorWords = RegExp(
    r'\bfail(ed|ure|s|ing)?\b'
    r'|\berrors?\b'
    r"|\b(could|ca|did|does|is|are|was|were|has|have|wo)n['’]t\b"
    r'|\bcould not\b|\bcannot\b|\bunable\b'
    r'|\bnot (saved|sent|applied|found|available|connected|supported|loaded'
    r'|synced|reachable|signed|allowed|ready|set|configured|changed|enough'
    r'|yet|valid|a valid)\b'
    r'|\binvalid\b|\bdenied\b|\brefused\b|\bunreachable\b|\bunavailable\b'
    r'|\boffline\b|\btimed out\b|\bexpired\b|\bblocked\b'
    r'|\btry again\b|\brequired\b|\bmissing\b|\bmust\b|\bat least\b'
    r'|\bplease (enter|select|choose|add|check|fill|wait|sign|connect|set'
    r'|pick|provide|complete|grant|enable|allow|use|trace|name)\b'
    r'|\b(has|have) no\b'
    r'|\bno (controller|connection|internet|network|device|lights|schedule'
    r'|design|pattern|channels?|map|roofline|bridge|auth|installer'
    r'|available)\b'
    r'|\bnothing (was |to |saved|changed|sent|added)'
    r'|\btoo (many|long|short|large|few)\b'
    r'|\bproblem\b|\bwent wrong\b|\bheads up\b|\bwarnings?\b'
    r'|\bfirst[.!]?$',
    caseSensitive: false,
  );
}

/// What can be learned about a message's content without building it.
class _ContentScan {
  _ContentScan._(this.text, this.hasProgressIndicator);

  /// The content's words, or null when none could be read.
  final String? text;

  /// True when the content shows a progress ring or bar.
  final bool hasProgressIndicator;

  static _ContentScan of(Widget content) {
    final words = StringBuffer();
    var progress = false;

    void visit(Widget? widget, int depth) {
      if (widget == null || depth > 16) return;
      if (widget is Text) {
        final value = widget.data ?? widget.textSpan?.toPlainText();
        if (value != null && value.isNotEmpty) {
          if (words.isNotEmpty) words.write(' ');
          words.write(value);
        }
      } else if (widget is RichText) {
        if (words.isNotEmpty) words.write(' ');
        words.write(widget.text.toPlainText());
      } else if (widget is ProgressIndicator) {
        progress = true;
      } else if (widget is MultiChildRenderObjectWidget) {
        for (final child in widget.children) {
          visit(child, depth + 1);
        }
      } else if (widget is SingleChildRenderObjectWidget) {
        visit(widget.child, depth + 1);
      } else if (widget is ProxyWidget) {
        visit(widget.child, depth + 1);
      } else if (widget is Container) {
        visit(widget.child, depth + 1);
      }
    }

    visit(content, 0);
    return _ContentScan._(words.isEmpty ? null : words.toString(), progress);
  }
}

/// The app's [ScaffoldMessenger]. Mount it once, above the navigator; every
/// `ScaffoldMessenger.of(context)` beneath it then shapes its messages by
/// [LuminaMessagePolicy].
class LuminaScaffoldMessenger extends ScaffoldMessenger {
  /// Creates the app's messenger around [child].
  const LuminaScaffoldMessenger({super.key, required super.child});

  /// A `builder:` for `MaterialApp` that mounts the messenger with no key.
  static Widget appBuilder(BuildContext context, Widget? child) =>
      LuminaScaffoldMessenger(child: child ?? const SizedBox.shrink());

  @override
  ScaffoldMessengerState createState() => LuminaScaffoldMessengerState();
}

/// State of [LuminaScaffoldMessenger]: `ScaffoldMessenger.of(context)`
/// returns this, so `showSnackBar` from anywhere lands in the override below.
class LuminaScaffoldMessengerState extends ScaffoldMessengerState {
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _current;

  /// What the message on screen says. Null while nothing is showing, while
  /// the message is on its way out, and when its words could not be read.
  String? _currentSignature;

  /// The messenger above [context] when it is this one, else null (a test
  /// that pumps a bare `MaterialApp` has the stock messenger).
  static LuminaScaffoldMessengerState? maybeOf(BuildContext context) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    return messenger is LuminaScaffoldMessengerState ? messenger : null;
  }

  @override
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason> showSnackBar(
    SnackBar snackBar, {
    AnimationStyle? snackBarAnimationStyle,
  }) {
    final kind = LuminaMessagePolicy.kindOf(snackBar);
    final text = LuminaMessagePolicy.textOf(snackBar.content);
    final signature = text == null
        ? null
        : '${kind.name}|$text|${snackBar.action?.label ?? ''}';

    // The same message again, while it is still up: it is already on screen.
    final current = _current;
    if (current != null &&
        signature != null &&
        signature == _currentSignature) {
      return current;
    }

    // One message at a time. Whatever is showing goes now, without its exit
    // animation, so the new one is not kept waiting behind it.
    removeCurrentSnackBar();

    final controller = super.showSnackBar(
      _shaped(snackBar, kind),
      snackBarAnimationStyle: snackBarAnimationStyle,
    );
    _current = controller;
    _currentSignature = signature;
    unawaited(controller.closed.whenComplete(() {
      if (identical(_current, controller)) {
        _current = null;
        _currentSignature = null;
      }
    }));
    return controller;
  }

  @override
  void hideCurrentSnackBar({
    SnackBarClosedReason reason = SnackBarClosedReason.hide,
  }) {
    // On its way out: the same words shown again are a new message.
    _currentSignature = null;
    super.hideCurrentSnackBar(reason: reason);
  }

  @override
  void removeCurrentSnackBar({
    SnackBarClosedReason reason = SnackBarClosedReason.remove,
  }) {
    _current = null;
    _currentSignature = null;
    super.removeCurrentSnackBar(reason: reason);
  }

  @override
  void clearSnackBars() {
    _currentSignature = null;
    super.clearSnackBars();
  }

  /// Removes [controller]'s message at once if it is still the one on
  /// screen. A later message is left alone.
  void removeIfCurrent(
    ScaffoldFeatureController<SnackBar, SnackBarClosedReason> controller,
  ) {
    if (identical(_current, controller)) removeCurrentSnackBar();
  }

  SnackBar _shaped(SnackBar source, LuminaMessageKind kind) {
    final isError = kind == LuminaMessageKind.error;
    final hasOwnAction = source.action != null;
    final addDismiss = isError && !hasOwnAction;
    final showClose =
        (source.showCloseIcon ?? false) || (isError && hasOwnAction);
    final hasTrailing = hasOwnAction || addDismiss || showClose;

    // Readable on whatever is behind it: white on the app's reds and
    // oranges, dark on amber. With no background of its own the message
    // takes the theme's colours.
    final background = source.backgroundColor;
    final Color? onBackground = background == null
        ? null
        : (ThemeData.estimateBrightnessForColor(background) == Brightness.dark
            ? Colors.white
            : Colors.black87);

    // A screen reader user cannot reach an action in a few seconds, so a
    // message that has one waits for them, as it did before Flutter 3.38.
    final accessibleNavigation =
        MediaQuery.maybeAccessibleNavigationOf(context) ?? false;
    final persist = accessibleNavigation && hasTrailing;

    // The whole message is the tap target, so the content carries the
    // padding the SnackBar would otherwise put around it.
    final ownsPadding = source.padding == null;
    final Widget content = _DismissOnTapOrSwipe(
      padding: ownsPadding
          ? EdgeInsetsDirectional.only(
              start: 16,
              end: hasTrailing ? 0 : 16,
              top: 14,
              bottom: 14,
            )
          : EdgeInsets.zero,
      child: source.content,
    );

    return SnackBar(
      key: source.key,
      content: content,
      backgroundColor: source.backgroundColor,
      elevation: source.elevation,
      margin: source.margin,
      padding: ownsPadding ? EdgeInsets.zero : source.padding,
      width: source.width,
      shape: source.shape,
      hitTestBehavior: source.hitTestBehavior,
      behavior: source.behavior,
      action: source.action ??
          (addDismiss
              ? SnackBarAction(
                  label: LuminaMessagePolicy.dismissLabel,
                  textColor: onBackground,
                  onPressed: () {},
                )
              : null),
      actionOverflowThreshold: source.actionOverflowThreshold,
      showCloseIcon: showClose ? true : source.showCloseIcon,
      closeIconColor: source.closeIconColor ?? (showClose ? onBackground : null),
      duration: LuminaMessagePolicy.durationFor(kind, source),
      persist: persist,
      animation: source.animation,
      onVisible: source.onVisible,
      dismissDirection: source.dismissDirection,
      clipBehavior: source.clipBehavior,
    );
  }
}

/// Makes the whole of a message its own way out: a tap, or a sideways
/// swipe, removes it at once. (A downward swipe is the SnackBar's own.)
///
/// Not announced to a screen reader as a button: the SnackBar already offers
/// its dismiss action there, and a button inside a message's own text would
/// stop the text being read as one sentence.
class _DismissOnTapOrSwipe extends StatefulWidget {
  const _DismissOnTapOrSwipe({required this.padding, required this.child});

  final EdgeInsetsGeometry padding;
  final Widget child;

  @override
  State<_DismissOnTapOrSwipe> createState() => _DismissOnTapOrSwipeState();
}

class _DismissOnTapOrSwipeState extends State<_DismissOnTapOrSwipe> {
  /// How far a sideways drag must travel, or how fast it must end, to count.
  static const double _swipeDistance = 24;
  static const double _swipeVelocity = 200;

  double _dragged = 0;

  void _dismiss(SnackBarClosedReason reason) {
    ScaffoldMessenger.maybeOf(context)?.removeCurrentSnackBar(reason: reason);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTap: () => _dismiss(SnackBarClosedReason.dismiss),
      onHorizontalDragStart: (_) => _dragged = 0,
      onHorizontalDragUpdate: (details) =>
          _dragged += details.primaryDelta ?? 0,
      onHorizontalDragEnd: (details) {
        final fast = (details.primaryVelocity ?? 0).abs() >= _swipeVelocity;
        if (fast || _dragged.abs() >= _swipeDistance) {
          _dismiss(SnackBarClosedReason.swipe);
        }
      },
      child: Padding(padding: widget.padding, child: widget.child),
    );
  }
}

/// An in-progress message on screen. Call [done] when the work ends.
class LuminaProgressMessage {
  LuminaProgressMessage._(this._messenger, this._controller) {
    unawaited(_controller.closed.whenComplete(() => _gone = true));
  }

  final ScaffoldMessengerState _messenger;
  final ScaffoldFeatureController<SnackBar, SnackBarClosedReason> _controller;
  bool _gone = false;

  /// Clears the message now, if it is still the one on screen. Safe to call
  /// more than once, after the page has gone, and after another message has
  /// replaced this one (which is then left alone).
  void done() {
    if (_gone) return;
    _gone = true;
    final messenger = _messenger;
    if (!messenger.mounted) return;
    if (messenger is LuminaScaffoldMessengerState) {
      messenger.removeIfCurrent(_controller);
    } else {
      // The stock messenger (a test's bare MaterialApp): nothing else can
      // have replaced the message, so the one on screen is this one.
      messenger.removeCurrentSnackBar();
    }
  }
}

/// The way new code shows a status message.
///
/// Existing `ScaffoldMessenger.of(context).showSnackBar(...)` calls need no
/// change — the app's messenger shapes them. These exist so a call site can
/// say what its message is, and so in-progress work has one correct shape:
///
/// ```dart
/// final saved = await LuminaMessages.during(
///   context, 'Saving…', () => service.save(design));
/// ```
class LuminaMessages {
  const LuminaMessages._();

  /// Something happened, or went well.
  static void info(BuildContext context, String text) =>
      infoOn(ScaffoldMessenger.maybeOf(context), text);

  /// Something failed or needs attention. [action] replaces the Dismiss
  /// button (the message then shows a close icon as well).
  static void error(
    BuildContext context,
    String text, {
    SnackBarAction? action,
  }) =>
      errorOn(ScaffoldMessenger.maybeOf(context), text, action: action);

  /// [info] for code that captured its messenger before an `await`.
  static void infoOn(ScaffoldMessengerState? messenger, String text) {
    if (messenger == null || !messenger.mounted) return;
    messenger.showSnackBar(LuminaSnackBar(
      kind: LuminaMessageKind.info,
      content: Text(text),
    ));
  }

  /// [error] for code that captured its messenger before an `await`.
  static void errorOn(
    ScaffoldMessengerState? messenger,
    String text, {
    SnackBarAction? action,
  }) {
    if (messenger == null || !messenger.mounted) return;
    messenger.showSnackBar(LuminaSnackBar(
      kind: LuminaMessageKind.error,
      content: Text(text),
      action: action,
    ));
  }

  /// Shows "[text]" with a progress ring until [LuminaProgressMessage.done]
  /// is called. Returns null when there is no messenger to show it on.
  static LuminaProgressMessage? progress(BuildContext context, String text) =>
      progressOn(ScaffoldMessenger.maybeOf(context), text);

  /// [progress] for code that captured its messenger before an `await`.
  static LuminaProgressMessage? progressOn(
    ScaffoldMessengerState? messenger,
    String text,
  ) {
    if (messenger == null || !messenger.mounted) return null;
    final controller = messenger.showSnackBar(LuminaSnackBar(
      kind: LuminaMessageKind.progress,
      duration: LuminaMessagePolicy.progressBackstop,
      content: Row(children: [
        const SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
        ),
        const SizedBox(width: 12),
        Flexible(child: Text(text)),
      ]),
    ));
    return LuminaProgressMessage._(messenger, controller);
  }

  /// Shows "[text]" with a progress ring for exactly as long as [operation]
  /// runs: it clears the moment the future completes, whether it returns or
  /// throws.
  static Future<T> during<T>(
    BuildContext context,
    String text,
    Future<T> Function() operation,
  ) async {
    final message = progress(context, text);
    try {
      return await operation();
    } finally {
      message?.done();
    }
  }
}
