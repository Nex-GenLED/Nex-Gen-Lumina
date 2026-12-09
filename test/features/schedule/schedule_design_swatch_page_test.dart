// 137 — the design swatch on the REAL My Schedule page.
//
// At build-136 the day hero's box showed `datedEntries.last.color` (one
// colour, from the last dated entry, not the lead row) and a power-off icon on
// every recurring-only day; the week cell's bar was grey on those days; the
// recurring list card drew `seg[0].col.take(3)` dots. These drive the page
// with every network-facing provider faked and check that each surface now
// draws the stored design's every colour through the shared swatch, and that
// the swatch's sheet is read-only: no write reaches the repository.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/features/ai/pixel_strip_preview.dart';
import 'package:nexgen_command/features/autopilot/game_day_autopilot_config.dart';
import 'package:nexgen_command/features/autopilot/game_day_autopilot_providers.dart';
import 'package:nexgen_command/features/design/design_color_summary.dart'
    show colorFromRgbw;
import 'package:nexgen_command/features/discovery/device_discovery.dart'
    show selectedDeviceIpProvider;
import 'package:nexgen_command/features/game_day/gate_status.dart';
import 'package:nexgen_command/features/game_day/gate_status_provider.dart';
import 'package:nexgen_command/features/schedule/calendar_entry.dart';
import 'package:nexgen_command/features/schedule/calendar_entry_set.dart';
import 'package:nexgen_command/features/schedule/calendar_providers.dart';
import 'package:nexgen_command/features/schedule/my_schedule_page.dart';
import 'package:nexgen_command/features/schedule/schedule_models.dart';
import 'package:nexgen_command/features/schedule/schedule_providers.dart';
import 'package:nexgen_command/features/schedule/solar_scheduling_feature_flag.dart';
import 'package:nexgen_command/features/schedule/widgets/schedule_design_swatch.dart';
import 'package:nexgen_command/features/wled/clock_health_providers.dart';
import 'package:nexgen_command/widgets/schedule_type_badge.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/home_dashboard_harness.dart';
import '../../helpers/large_text_matrix.dart';
import '../../helpers/recording_wled_repository.dart';

const _allDays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

String _today() => calendarDateKey(DateTime.now());

/// A three-colour, two-segment recurring design. The black filler slot must
/// not show.
ScheduleItem _triColor() => const ScheduleItem(
      id: 'u1-tri',
      timeLabel: '7:00 PM',
      offTimeLabel: '11:00 PM',
      repeatDays: _allDays,
      actionLabel: 'Pattern: Tri Color',
      enabled: true,
      wledPayload: {
        'on': true,
        'bri': 255,
        'seg': [
          {
            'id': 0,
            'fx': 0,
            'col': [
              [255, 0, 0, 0],
              [0, 255, 0, 0],
              [0, 0, 0, 0],
            ],
          },
          {
            'id': 1,
            'fx': 0,
            'col': [
              [0, 0, 255, 0],
            ],
          },
        ],
      },
    );

final Set<Color> _triColours = {
  colorFromRgbw(const [255, 0, 0, 0]),
  colorFromRgbw(const [0, 255, 0, 0]),
  colorFromRgbw(const [0, 0, 255, 0]),
};

class _FixedCalendar extends CalendarScheduleNotifier {
  _FixedCalendar(Ref ref, List<CalendarEntry> seed) : super(ref, null) {
    state = CalendarEntrySet.fromEntries(seed);
  }
}

Future<RecordingWledRepository> _pumpPage(
  WidgetTester tester, {
  List<ScheduleItem> schedules = const [],
  List<CalendarEntry> dated = const [],
}) async {
  tester.view.physicalSize = const Size(800, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final repo = RecordingWledRepository();
  await tester.pumpWidget(largeTextHost(
    overrides: [
      ...homeDashboardOverrides(repo: repo),
      calendarScheduleProvider
          .overrideWith((ref) => _FixedCalendar(ref, dated)),
      userSchedulesStreamProvider
          .overrideWith((ref) => Stream.value(schedules)),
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
  await _settle(tester);
  return repo;
}

/// The page carries looping animations, so a fixed number of frames rather
/// than pumpAndSettle.
Future<void> _settle(WidgetTester tester, {int frames = 8}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 150));
  }
}

Finder _heroCard() =>
    find.byWidgetPredicate((w) => w.runtimeType.toString() == '_DayHeroCard');

Finder _weekCell(String dateKey) => find.byWidgetPredicate((w) =>
    w.runtimeType.toString() == '_WeekDayCell' &&
    (w as dynamic).dateKey == dateKey);

Finder _heroSwatch() => find
    .descendant(of: _heroCard(), matching: find.byType(ScheduleDesignSwatch))
    .first;

Set<Color> _stripColours(WidgetTester tester, Finder swatch) => tester
    .widget<PixelStripPreview>(
        find.descendant(of: swatch, matching: find.byType(PixelStripPreview)))
    .colors
    .toSet();

int _writes(RecordingWledRepository r) =>
    r.applied.length +
    r.setStates.length +
    r.appliedConfigs.length +
    r.wireConfigs.length +
    r.savedPresets.length;

final Finder _body = find.byType(ScheduleDesignSheetBody);

Future<void> _tapAndOpen(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

Future<void> _close(WidgetTester tester) async {
  await tester.tap(find.descendant(of: _body, matching: find.text('Close')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
      'a recurring-only day: the hero swatch shows every colour of the '
      'design, not the power-off icon', (tester) async {
    await _pumpPage(tester, schedules: [_triColor()]);

    expect(_heroCard(), findsOneWidget);
    final hero = _heroSwatch();
    expect(_stripColours(tester, hero), _triColours);
    expect(
        find.descendant(
            of: _heroCard(), matching: find.byIcon(Icons.power_off_outlined)),
        findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      "a dated night: the hero swatch reads that night's own stored design",
      (tester) async {
    await _pumpPage(tester, dated: [
      CalendarEntry(
        entryId: 'user_1',
        dateKey: _today(),
        patternName: 'Test Night',
        color: const Color(0xFFFF0000),
        onTime: '18:00',
        offTime: '23:00',
        brightness: 90,
        type: CalendarEntryType.user,
        autopilot: false,
        wledPayload: const {
          'seg': [
            {
              'fx': 0,
              'col': [
                [255, 0, 0, 0],
                [255, 255, 255, 0],
              ],
            },
          ],
        },
      ),
    ]);

    expect(_stripColours(tester, _heroSwatch()), {
      colorFromRgbw(const [255, 0, 0, 0]),
      colorFromRgbw(const [255, 255, 255, 0]),
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'tapping the hero swatch opens the read-only design sheet: no Edit, '
      'no Delete, no write', (tester) async {
    final repo = await _pumpPage(tester, schedules: [_triColor()]);
    final before = _writes(repo);

    await _tapAndOpen(tester, _heroSwatch());

    expect(_body, findsOneWidget);
    expect(find.descendant(of: _body, matching: find.text('Tri Color')),
        findsOneWidget);
    for (var i = 0; i < 3; i++) {
      expect(
          find.descendant(
              of: _body,
              matching: find.byKey(ValueKey('schedule-design-color-$i'))),
          findsOneWidget);
    }
    expect(find.text('Edit Recurring Schedule'), findsNothing,
        reason: 'the swatch does not open the editable detail sheet');
    expect(find.text('Delete Recurring Schedule'), findsNothing);

    await _close(tester);
    expect(_body, findsNothing);
    await _settle(tester);
    expect(_writes(repo), before, reason: 'the sheet writes nothing');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      "today's week cell draws the lead row's colours as a display-only bar",
      (tester) async {
    await _pumpPage(tester, schedules: [_triColor()]);

    final swatch = find.descendant(
        of: _weekCell(_today()), matching: find.byType(ScheduleDesignSwatch));
    expect(swatch, findsOneWidget);
    final w = tester.widget<ScheduleDesignSwatch>(swatch);
    expect(w.style, ScheduleSwatchStyle.bar);
    expect(w.interactive, isFalse);
    expect(w.preview.colors.toSet(), _triColours);

    final blocks =
        find.descendant(of: swatch, matching: find.byType(ColoredBox));
    expect(blocks, findsNWidgets(3));
    for (var i = 0; i < 3; i++) {
      expect(tester.getSize(blocks.at(i)).height, 4);
    }
  });

  testWidgets(
      'the recurring list card shows the swatch; its tap shows the design, '
      'not the editor', (tester) async {
    final repo = await _pumpPage(tester, schedules: [_triColor()]);
    final before = _writes(repo);

    final card = find.byType(ScheduleIdentityCard);
    await tester.scrollUntilVisible(
      card.first,
      300,
      scrollable: find
          .byWidgetPredicate((w) =>
              w is Scrollable && w.axisDirection == AxisDirection.down)
          .first,
    );
    await _settle(tester);

    final swatch = find.descendant(
        of: card.first, matching: find.byType(ScheduleDesignSwatch));
    expect(swatch, findsOneWidget);
    expect(_stripColours(tester, swatch), _triColours);

    await _tapAndOpen(tester, swatch);
    expect(_body, findsOneWidget);
    expect(find.byType(DraggableScrollableSheet), findsNothing,
        reason: 'the schedule editor did not open');

    await _close(tester);
    expect(_body, findsNothing);
    expect(_writes(repo), before);
    expect(tester.takeException(), isNull);
  });
}
