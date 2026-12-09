// 137 (item 2b): Edit on a painted design opens the paint editor on the
// BRANCH navigator, under the glass dock. Its scroll view pads 16 only, so
// "Save" / "Apply to Lights" ended under the dock (which takes the taps). The
// route now reserves the shell-injected inset around the editor, the way the
// Design Studio hosts the same editor. Synthetic ids only.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/app_colors.dart';
import 'package:nexgen_command/features/ar/ar_preview_providers.dart';
import 'package:nexgen_command/features/design/design_models.dart';
import 'package:nexgen_command/features/design/design_providers.dart';
import 'package:nexgen_command/features/design/manual_editor/manual_design_editor.dart';
import 'package:nexgen_command/features/design/roofline_config_providers.dart';
import 'package:nexgen_command/features/design/screens/design_detail_screen.dart';
import 'package:nexgen_command/features/installer/installer_access_providers.dart';
import 'package:nexgen_command/features/wled/zone_providers.dart';
import 'package:nexgen_command/widgets/navigation/nav_bar_inset.dart';

const Size _kPhoneSe = Size(375, 667);
const double _kHomeIndicator = 34;

final _painted = CustomDesign(
  id: 'd1',
  name: 'Porch Glow',
  ownerId: 'u1',
  createdAt: DateTime(2026, 1, 1),
  updatedAt: DateTime(2026, 1, 2),
  perPixel: true,
  channels: const [
    ChannelDesign(
      channelId: 0,
      channelName: 'Front',
      ledCount: 40,
      colorGroups: [
        LedColorGroup(startLed: 0, endLed: 39, color: [255, 140, 0, 0]),
      ],
    ),
  ],
);

Future<void> _pumpDetailUnderDock(WidgetTester tester) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = _kPhoneSe;
  tester.view.padding = const FakeViewPadding(bottom: _kHomeIndicator);
  tester.view.viewPadding = const FakeViewPadding(bottom: _kHomeIndicator);
  addTearDown(tester.view.reset);

  await tester.pumpWidget(ProviderScope(
    overrides: [
      designsStreamProvider.overrideWith((_) => Stream.value([_painted])),
      designByIdProvider('d1').overrideWith((_) async => _painted),
      effectiveUserUidProvider.overrideWithValue('u1'),
      currentRooflineConfigProvider.overrideWith((_) => Stream.value(null)),
      houseImageUrlProvider.overrideWithValue(null),
      deviceChannelsProvider.overrideWithValue(const [
        DeviceChannel(id: 0, name: 'Front', start: 0, stop: 40, gpioPin: 2),
      ]),
      participatingChannelIdsProvider.overrideWithValue(null),
    ],
    child: MaterialApp(
      // The branch navigator INSIDE the shell inset, as MainScaffold mounts
      // it, so a route pushed from the detail screen also lands under the
      // dock inset (a push onto MaterialApp's own navigator would not).
      home: NavBarInset(
        child: Navigator(
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => const DesignDetailScreen(designId: 'd1'),
          ),
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

Finder _button(String label) => find.ancestor(
      of: find.text(label),
      matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
    );

void main() {
  testWidgets('Edit on a painted design: Save and Apply clear the dock',
      (tester) async {
    await _pumpDetailUnderDock(tester);
    await tester.fling(find.byType(ListView), const Offset(0, -1200), 3000);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    expect(find.byType(ManualDesignEditor), findsOneWidget,
        reason: 'a painted design edits in the paint editor');

    final editorScroll = find.byWidgetPredicate((w) =>
        w is SingleChildScrollView && w.scrollDirection == Axis.vertical);
    expect(editorScroll, findsOneWidget);
    final position = tester
        .state<ScrollableState>(find
            .descendant(of: editorScroll, matching: find.byType(Scrollable))
            .first)
        .position;
    expect(position.maxScrollExtent, greaterThan(0),
        reason: 'the editor must overflow a 667 pt screen');
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();

    const dockTop = 667 - (kNavBarContentHeight + _kHomeIndicator);
    for (final label in ['Save', 'Apply to Lights']) {
      final b = _button(label);
      expect(b, findsOneWidget, reason: '"$label" at the editor\'s end');
      expect(tester.getRect(b).bottom, lessThanOrEqualTo(dockTop + 0.5),
          reason: '"$label" ends under the glass dock (top $dockTop); the '
              'dock is above it in z-order and would take the tap');
    }

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });
}
