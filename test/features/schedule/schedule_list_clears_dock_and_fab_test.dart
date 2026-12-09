// 137 (item 2b): My Schedule's last row must scroll fully clear of BOTH the
// glass dock and the page's own "+" FloatingActionButton. The shell injects
// the dock height into MediaQuery (NavBarInsetShell) and Scaffold lifts the
// FAB above that inset by itself, so a list padded only by navBarTotalHeight
// ended level with the dock but UNDER the FAB, which covered the last card's
// Edit / Delete / enable switch. Hosted like the large-text gate hosts this
// page (real dock, NavBarInsetShell, a branch Navigator) with every
// Firestore/network provider overridden. Synthetic ids only.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show Ref;
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/features/autopilot/game_day_autopilot_config.dart';
import 'package:nexgen_command/features/autopilot/game_day_autopilot_providers.dart';
import 'package:nexgen_command/features/discovery/device_discovery.dart'
    show selectedDeviceIpProvider;
import 'package:nexgen_command/features/game_day/gate_status.dart';
import 'package:nexgen_command/features/game_day/gate_status_provider.dart';
import 'package:nexgen_command/features/schedule/calendar_entry_set.dart';
import 'package:nexgen_command/features/schedule/calendar_providers.dart';
import 'package:nexgen_command/features/schedule/my_schedule_page.dart';
import 'package:nexgen_command/features/schedule/schedule_models.dart';
import 'package:nexgen_command/features/schedule/schedule_providers.dart';
import 'package:nexgen_command/features/schedule/solar_scheduling_feature_flag.dart';
import 'package:nexgen_command/features/wled/clock_health_providers.dart';
import 'package:nexgen_command/widgets/navigation/glass_dock_nav_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/home_dashboard_harness.dart';
import '../../helpers/large_text_matrix.dart';
import '../../helpers/recording_wled_repository.dart';

const Size _kPhone = Size(390, 844);
const double _kTop = 47;
const double _kHomeIndicator = 34;

class _EmptyCalendar extends CalendarScheduleNotifier {
  _EmptyCalendar(Ref ref) : super(ref, null) {
    state = CalendarEntrySet.empty;
  }
}

const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];

/// Six one-day schedules: enough rows to overflow the viewport, no overlaps.
List<ScheduleItem> _sixSchedules() => [
      for (var i = 0; i < 6; i++)
        ScheduleItem(
          id: 's${i + 1}',
          timeLabel: '6:30 PM',
          offTimeLabel: '11:00 PM',
          repeatDays: [_days[i]],
          actionLabel: 'Pattern: Warm White Glow',
          enabled: true,
        ),
    ];

/// The dock's Lumina button animates forever: explicit frames, never settle.
Future<void> _frames(WidgetTester tester, {int count = 9}) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('the last schedule card scrolls clear of the dock AND the FAB',
      (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = _kPhone;
    tester.view.padding =
        const FakeViewPadding(top: _kTop, bottom: _kHomeIndicator);
    tester.view.viewPadding =
        const FakeViewPadding(top: _kTop, bottom: _kHomeIndicator);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(largeTextHost(
      overrides: [
        ...homeDashboardOverrides(repo: RecordingWledRepository()),
        calendarScheduleProvider.overrideWith((ref) => _EmptyCalendar(ref)),
        userSchedulesStreamProvider
            .overrideWith((ref) => Stream.value(_sixSchedules())),
        gateStatusProvider.overrideWith((_) => Stream.value(GateStatus.unknown)),
        gameDayAutopilotConfigsProvider.overrideWith(
            (_) => Stream.value(const <GameDayAutopilotConfig>[])),
        solarSchedulingEnabledProvider.overrideWith((_) => Stream.value(false)),
        clockHealthProvider.overrideWith((_) async => null),
        selectedDeviceIpProvider.overrideWith((ref) => null),
      ],
      page: const MySchedulePage(),
      dock: 1,
    ));
    await _frames(tester);

    final list = find.byWidgetPredicate((w) =>
        w is ListView && !w.shrinkWrap && w.scrollDirection == Axis.vertical);
    expect(list, findsOneWidget);
    final position = tester
        .state<ScrollableState>(find
            .descendant(of: list, matching: find.byType(Scrollable))
            .first)
        .position;
    expect(position.maxScrollExtent, greaterThan(0),
        reason: 'the rows must overflow the viewport or this proves nothing');
    // A lazy list's extent is an estimate until its end has been laid out.
    for (var i = 0; i < 5 && position.pixels < position.maxScrollExtent; i++) {
      position.jumpTo(position.maxScrollExtent);
      await tester.pump();
    }
    await _frames(tester, count: 2);
    expect(position.pixels, moreOrLessEquals(position.maxScrollExtent),
        reason: 'the list must be scrolled to its very end');

    final cards = find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_ScheduleCard');
    expect(cards, findsWidgets);
    final last = tester.getRect(cards.last);
    final dockTop = tester.getRect(find.byType(GlassDockNavBar)).top;
    final fab = tester.getRect(find.byType(FloatingActionButton));

    expect(last.bottom, lessThanOrEqualTo(dockTop + 0.5),
        reason: 'last card bottom ${last.bottom} is under the dock (top $dockTop)');
    expect(last.bottom, lessThanOrEqualTo(fab.top + 0.5),
        reason: 'last card bottom ${last.bottom} is under the "+" FAB '
            '(top ${fab.top}); the list must pad by navBarPlusFabHeight');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });
}
