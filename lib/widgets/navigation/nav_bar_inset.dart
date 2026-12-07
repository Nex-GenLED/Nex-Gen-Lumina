// lib/widgets/navigation/nav_bar_inset.dart
//
// The ONE place the persistent bottom nav dock's footprint is reserved for
// the content it floats over.
//
// MainScaffold draws the dock as the top child of a Stack, over a
// `Positioned.fill` branch host, with `extendBody: true` so content scrolls
// under the translucent glass. Because the dock is not a Scaffold
// `bottomNavigationBar`, nothing told the content how tall it is: every
// screen had to reserve the height itself with `navBarTotalHeight(context)`,
// and every screen (and bottom sheet) that forgot lost its last rows under
// the dock. That regressed repeatedly.
//
// [NavBarInsetShell] does what Scaffold does for an `extendBody` bottom bar:
// it injects the dock's height into `MediaQuery.padding.bottom` (and
// `viewPadding.bottom`) for everything beneath the dock. From there the
// framework's own conventions take over — a ListView with no explicit
// padding, a SafeArea, a Scaffold placing its FloatingActionButton, a bottom
// sheet reading `padding.bottom` — all clear the dock without knowing it
// exists. `navBarTotalHeight(context)` (app_colors.dart) now simply reads
// that inset back, so the explicit-padding call sites stay correct and the
// same widget rendered on the root navigator (no dock) gets the plain safe
// area instead of a phantom 100 px.
//
// The dock is measured after layout rather than assumed: the glass dock is
// `kNavBarContentHeight` tall at default text scale, but the simple-mode bar
// is a few px taller and both grow with text scale. Until the first
// measurement lands (one frame) the constant is used, so the first frame is
// never under-padded.
//
// Status messages are the one thing the injected inset cannot reach: a
// floating SnackBar is drawn by the ROOT Scaffold, which is the shell's own
// (the one this dock sits in), not the tab page's. That Scaffold is above
// the injection, so its messages were laid over the dock and blocked its
// buttons. [NavBarShellScaffold] is that outer Scaffold, told how tall the
// dock is: its messages float above the dock's top edge.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import '../../app_colors.dart';

/// Lays out [body] under [navBar] and reserves the nav bar's height in the
/// body's [MediaQuery] bottom insets.
class NavBarInsetShell extends StatefulWidget {
  /// The content that scrolls under the dock (the branch host).
  final Widget body;

  /// The dock itself. Rendered at the bottom edge, above [body].
  final Widget navBar;

  /// Told the dock's content height (what it adds above the safe area)
  /// after the first layout and whenever it changes. Called after the
  /// frame, never during build or layout.
  final ValueChanged<double>? onDockContentHeight;

  const NavBarInsetShell({
    super.key,
    required this.body,
    required this.navBar,
    this.onDockContentHeight,
  });

  @override
  State<NavBarInsetShell> createState() => _NavBarInsetShellState();
}

class _NavBarInsetShellState extends State<NavBarInsetShell> {
  /// The dock's rendered height, including the bottom safe-area it pads
  /// itself by. Null until the first layout has been measured.
  double? _measuredNavBarHeight;

  void _onNavBarHeight(double height) {
    if (!mounted || _measuredNavBarHeight == height) return;
    setState(() => _measuredNavBarHeight = height);
  }

  /// The last content height handed to [NavBarInsetShell.onDockContentHeight].
  double? _reportedDockContent;

  void _reportDockContent(double dockContent) {
    if (widget.onDockContentHeight == null ||
        _reportedDockContent == dockContent) {
      return;
    }
    _reportedDockContent = dockContent;
    // The listener calls setState; never call back during build.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onDockContentHeight?.call(dockContent);
    });
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    // The dock's own content height: what it adds ABOVE the safe area.
    final measured = _measuredNavBarHeight;
    final dockContent = measured == null
        ? kNavBarContentHeight
        : (measured - mq.padding.bottom).clamp(0.0, double.infinity);
    _reportDockContent(dockContent);

    return Stack(
      children: [
        Positioned.fill(
          child: NavBarInset(
            dockContentHeight: dockContent,
            child: widget.body,
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: _MeasureHeight(
            onHeight: _onNavBarHeight,
            child: widget.navBar,
          ),
        ),
      ],
    );
  }
}

/// The gap Flutter leaves around a floating status message, and so the
/// gap between a message and the top of the dock.
const EdgeInsets kFloatingMessageInset = EdgeInsets.fromLTRB(15, 5, 15, 10);

/// The shell's outer [Scaffold]: [body] under [navBar], with the dock's
/// height reserved for the body ([NavBarInsetShell]) AND for the status
/// messages this Scaffold draws.
///
/// A floating message is laid out by the root Scaffold, which is this one;
/// the tab page's Scaffold is nested inside it and draws none. Before this
/// widget the message's bottom margin was 10 px from the screen edge, which
/// put it on top of the dock, where it also swallowed the taps meant for
/// the dock's buttons. The message's bottom inset now includes the dock's
/// measured height, so it floats [kFloatingMessageInset].bottom above the
/// dock's top edge — on any text scale, in simple mode, and with the
/// keyboard open (the inset travels with the message, wherever the Scaffold
/// puts its base line). The inset area is not a tap target, so the dock's
/// buttons stay live while a message is up.
///
/// The inset is a theme value, and only this Scaffold's own messages read
/// it: [body] is handed the ambient theme back unchanged.
class NavBarShellScaffold extends StatefulWidget {
  /// The content that scrolls under the dock (the branch host).
  final Widget body;

  /// The dock itself.
  final Widget navBar;

  /// The Scaffold's background.
  final Color? backgroundColor;

  const NavBarShellScaffold({
    super.key,
    required this.body,
    required this.navBar,
    this.backgroundColor,
  });

  @override
  State<NavBarShellScaffold> createState() => _NavBarShellScaffoldState();
}

class _NavBarShellScaffoldState extends State<NavBarShellScaffold> {
  /// What the dock adds above the safe area. The constant until the first
  /// measurement lands, so the first message is never under-lifted.
  double _dockContentHeight = kNavBarContentHeight;

  void _onDockContentHeight(double height) {
    if (!mounted || _dockContentHeight == height) return;
    setState(() => _dockContentHeight = height);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final inset = theme.snackBarTheme.insetPadding ?? kFloatingMessageInset;
    return Theme(
      data: theme.copyWith(
        snackBarTheme: theme.snackBarTheme.copyWith(
          insetPadding:
              inset.copyWith(bottom: inset.bottom + _dockContentHeight),
        ),
      ),
      child: Scaffold(
        extendBody: true,
        backgroundColor: widget.backgroundColor,
        body: Theme(
          data: theme,
          child: NavBarInsetShell(
            body: widget.body,
            navBar: widget.navBar,
            onDockContentHeight: _onDockContentHeight,
          ),
        ),
      ),
    );
  }
}

/// Adds [dockContentHeight] to the bottom [MediaQuery] insets of [child].
///
/// Split out from [NavBarInsetShell] so a test (or any surface that mounts
/// a screen without the real dock) can reproduce exactly what the shell
/// injects, with a constant height and no measurement round-trip.
class NavBarInset extends StatelessWidget {
  final double dockContentHeight;
  final Widget child;

  const NavBarInset({
    super.key,
    this.dockContentHeight = kNavBarContentHeight,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    return MediaQuery(
      data: mq.copyWith(
        padding: mq.padding.copyWith(
          bottom: mq.padding.bottom + dockContentHeight,
        ),
        viewPadding: mq.viewPadding.copyWith(
          bottom: mq.viewPadding.bottom + dockContentHeight,
        ),
      ),
      child: child,
    );
  }
}

/// Reports its child's laid-out height (after the frame) whenever it changes.
class _MeasureHeight extends SingleChildRenderObjectWidget {
  final ValueChanged<double> onHeight;

  const _MeasureHeight({required this.onHeight, required Widget child})
      : super(child: child);

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMeasureHeight(onHeight);

  @override
  void updateRenderObject(
      BuildContext context, _RenderMeasureHeight renderObject) {
    renderObject.onHeight = onHeight;
  }
}

class _RenderMeasureHeight extends RenderProxyBox {
  _RenderMeasureHeight(this.onHeight);

  ValueChanged<double> onHeight;
  double? _lastReported;

  @override
  void performLayout() {
    super.performLayout();
    final height = size.height;
    if (height == _lastReported) return;
    _lastReported = height;
    // Never call back during layout; the listener calls setState.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (attached) onHeight(height);
    });
  }
}

/// Shows a modal bottom sheet from a tab page whose content always clears
/// the glass dock, on any screen size and text scale.
///
/// A sheet opened from a tab page lives on that tab's (branch) navigator,
/// which renders UNDER the dock; [NavBarInsetShell] puts the dock's height in
/// the sheet's MediaQuery.padding, so a SafeArea inside the sheet clears it.
/// That is necessary but not sufficient: a default modal sheet is capped at
/// 9/16 of the SCREEN height, and the dock band counts against that cap. On a
/// 375×667 phone the cap is 375 pt, 100 of which are dock, and the Game Day
/// "Alert Sensitivity" sheet overflowed its Column by 40 pt (192 pt at 1.3×
/// text), painting its last option under the dock.
///
/// This helper lifts the cap (`isScrollControlled`: the sheet is as tall as
/// its content, up to the screen), keeps it below the status bar
/// (`useSafeArea`), and wraps the content in SafeArea + a scroll view, so
/// content that still does not fit scrolls ABOVE the dock instead of being
/// painted under it. [builder] returns the sheet's content without its own
/// SafeArea.
Future<T?> showDockSafeModalBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Color? backgroundColor,
  ShapeBorder? shape,
}) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: backgroundColor,
    shape: shape,
    builder: (ctx) => SafeArea(
      top: false,
      child: SingleChildScrollView(child: builder(ctx)),
    ),
  );
}
