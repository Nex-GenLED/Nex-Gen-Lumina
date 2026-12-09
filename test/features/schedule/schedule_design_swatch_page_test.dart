// 137 — the design swatch on the REAL My Schedule page.
//
// At build-136 the day hero's box showed `datedEntries.last.color` (one
// colour, from the last dated entry, not the lead row) and a power-off icon on
// every recurring-only day; the week cell's bar was grey on those days; the
// recurring list card drew `seg[0].col.take(3)` dots. These drive the page
// with every network-facing provider faked and check that each surface now
// draws the stored design's every colour through the shared swatch, and that
// the swatch's sheet is read-only: no write reaches the repository. The
// hero's day list, the day sheet's rows and the pending-change tile are
// pinned too, so removing any one wiring fails a test.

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
import 'package:nexgen_command/features/schedule/widgets/timeline_row.dart';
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

/// A dated night today with its own two-colour design: with [_triColor] it
/// makes a two-row day.
CalendarEntry _testNight() => CalendarEntry(
      entryId: 'user_2',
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
    );

final Set<Color> _nightColours = {
  colorFromRgbw(const [255, 0, 0, 0]),
  colorFromRgbw(const [255, 255, 255, 0]),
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
  PendingCalendarChanges? pending,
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
      if (pending != null)
        pendingCalendarProvider.overrideWith((ref) => pending),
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

Finder _named(String type) =>
    find.byWidgetPredicate((w) => w.runtimeType.toString() == type);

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

  testWidgets(
      "a two-row day: the hero's ALL 2 SCHEDULES list draws each row's own "
      'swatch', (tester) async {
    await _pumpPage(tester, schedules: [_triColor()], dated: [_testNight()]);

    expect(
        find.descendant(
            of: _heroCard(), matching: find.text('ALL 2 SCHEDULES')),
        findsOneWidget);
    final list = find.descendant(
        of: _heroCard(), matching: find.byType(DayTimelineList));
    expect(list, findsOneWidget);
    final swatches = find.descendant(
        of: list, matching: find.byType(ScheduleDesignSwatch));
    expect(swatches, findsNWidgets(2));
    expect([for (var i = 0; i < 2; i++) _stripColours(tester, swatches.at(i))],
        unorderedEquals([_triColours, _nightColours]));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'the day sheet: a swatch on every row; its tap opens the design sheet '
      'over the day sheet and writes nothing', (tester) async {
    final repo = await _pumpPage(tester,
        schedules: [_triColor()], dated: [_testNight()]);
    final before = _writes(repo);

    // The week cell's tap opens the day sheet (its bar has no tap of its own).
    await _tapAndOpen(tester, _weekCell(_today()));
    final daySheet = find.byType(BottomSheet);
    expect(daySheet, findsOneWidget);
    final rows = find.descendant(
        of: daySheet, matching: find.byType(TimelineRowTile));
    expect(rows, findsNWidgets(2));
    for (var i = 0; i < 2; i++) {
      expect(
          find.descendant(
              of: rows.at(i), matching: find.byType(ScheduleDesignSwatch)),
          findsOneWidget,
          reason: 'row $i has its swatch');
    }
    final swatches = find.descendant(
        of: daySheet, matching: find.byType(ScheduleDesignSwatch));
    expect([for (var i = 0; i < 2; i++) _stripColours(tester, swatches.at(i))],
        unorderedEquals([_triColours, _nightColours]));

    final tri = find.descendant(
        of: daySheet,
        matching: find.byWidgetPredicate(
            (w) => w is ScheduleDesignSwatch && w.preview.name == 'Tri Color'));
    await _tapAndOpen(tester, tri);
    expect(_body, findsOneWidget);
    for (var i = 0; i < 3; i++) {
      expect(
          find.descendant(
              of: _body,
              matching: find.byKey(ValueKey('schedule-design-color-$i'))),
          findsOneWidget);
    }
    expect(find.text('Edit Recurring Schedule'), findsNothing,
        reason: 'the swatch tap is not the row tap');

    await _close(tester);
    expect(_body, findsNothing);
    expect(rows, findsNWidgets(2), reason: 'the day sheet is still open');
    expect(_writes(repo), before, reason: 'the sheet writes nothing');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      "a pending-change tile shows the proposed night's every colour in its "
      '36 dp swatch; its tap shows the design and writes nothing',
      (tester) async {
    const five = [
      [255, 0, 0, 0],
      [0, 255, 0, 0],
      [0, 0, 255, 0],
      [255, 170, 0, 0],
      [255, 0, 255, 0],
    ];
    final proposed = CalendarEntry(
      entryId: 'u1-p1',
      dateKey: _today(),
      patternName: 'Proposed Night',
      color: const Color(0xFFFF0000),
      onTime: '18:00',
      offTime: '23:00',
      brightness: 80,
      type: CalendarEntryType.user,
      autopilot: true,
      wledPayload: {
        'seg': [
          {'fx': 0, 'col': five.sublist(0, 3)},
          {'fx': 0, 'col': five.sublist(3)},
        ],
      },
    );
    final repo = await _pumpPage(tester,
        pending: PendingCalendarChanges(
            message: 'A test proposal', changes: [proposed]));
    final before = _writes(repo);

    await _tapAndOpen(
        tester,
        find.descendant(
            of: _named('_PendingChangesBanner'), matching: find.text('Review')));
    final tile = _named('_PendingEntryTile');
    expect(tile, findsOneWidget);
    final swatch =
        find.descendant(of: tile, matching: find.byType(ScheduleDesignSwatch));
    expect(swatch, findsOneWidget);
    expect(tester.getSize(swatch), const Size(36, 36));
    expect(_stripColours(tester, swatch), {for (final c in five) colorFromRgbw(c)},
        reason: 'all five colours, though 36 dp holds 4 dots at full size');

    await _tapAndOpen(tester, swatch);
    expect(_body, findsOneWidget);
    expect(find.descendant(of: _body, matching: find.text('Proposed Night')),
        findsOneWidget);
    for (var i = 0; i < 5; i++) {
      expect(
          find.descendant(
              of: _body,
              matching: find.byKey(ValueKey('schedule-design-color-$i'))),
          findsOneWidget);
    }
    await _close(tester);
    expect(_body, findsNothing);
    expect(tile, findsOneWidget, reason: 'the review sheet is still open');

    await _tapAndOpen(
        tester,
        find.descendant(
            of: _named('_PendingPreviewSheet'), matching: find.text('Cancel')));
    expect(tile, findsNothing);
    await _settle(tester);
    expect(_writes(repo), before, reason: 'nothing was confirmed or written');
    expect(tester.takeException(), isNull);
  });
}
