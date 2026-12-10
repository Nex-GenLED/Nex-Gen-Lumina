// 137 — the one reader every schedule swatch uses: what a stored schedule
// row will look like, from its stored payload. Pure; no ProviderScope.
//
// At build-136 the surfaces read `seg[0].col` only (multi-channel designs lost
// every channel after the first), drew black filler slots as black, dropped W
// (warm white drew black), ignored a `seg` map, and read nothing for a
// painted design. These cases pin the shared resolver that replaces them.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/data/team_led_colors.dart'
    show hasTeamLedRgb, teamLedRgb;
import 'package:nexgen_command/features/design/design_color_summary.dart'
    show colorFromRgbw;
import 'package:nexgen_command/features/schedule/calendar_entry.dart';
import 'package:nexgen_command/features/schedule/day_timeline.dart';
import 'package:nexgen_command/features/schedule/schedule_design_preview.dart';
import 'package:nexgen_command/features/schedule/schedule_models.dart';
import 'package:nexgen_command/features/wled/wled_effects_catalog.dart';

const _red = [255, 0, 0, 0];
const _green = [0, 255, 0, 0];
const _blue = [0, 0, 255, 0];
const _black = [0, 0, 0, 0];
const _warmWhite = [0, 0, 0, 255];
const _allDays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _dateKey = '2026-12-11'; // a Friday

ScheduleItem _item({
  String action = 'Pattern: Test Design',
  Map<String, dynamic>? payload,
  bool? audio,
  String? presetKind,
  String on = '7:00 PM',
  String? off = '11:00 PM',
}) =>
    ScheduleItem(
      id: 'u1-s1',
      timeLabel: on,
      offTimeLabel: off,
      repeatDays: _allDays,
      actionLabel: action,
      enabled: true,
      wledPayload: payload,
      useAudioReactive: audio,
      presetKind: presetKind,
    );

CalendarEntry _entry({
  String name = 'Test Night',
  Color? color = const Color(0xFFFF0000),
  int brightness = 80,
  Map<String, dynamic>? payload,
  String? sourceTag,
  CalendarEntryEndMode endMode = CalendarEntryEndMode.fixedTime,
  DateTime? estimatedEnd,
  String? offTime = '23:00',
}) =>
    CalendarEntry(
      entryId: 'u1-e1',
      dateKey: _dateKey,
      patternName: name,
      color: color,
      onTime: '18:00',
      offTime: offTime,
      brightness: brightness,
      type: CalendarEntryType.user,
      autopilot: false,
      sourceTag: sourceTag,
      endMode: endMode,
      estimatedEnd: estimatedEnd,
      wledPayload: payload,
    );

Map<String, dynamic> _seg(List<Map<String, dynamic>> segs, {int? bri}) => {
      'on': true,
      if (bri != null) 'bri': bri,
      'seg': segs,
    };

void main() {
  group('payload colours', () {
    test('one segment: every lit slot, the black filler dropped', () {
      final p = scheduleDesignPreviewForItem(_item(
          payload: _seg([
        {'fx': 0, 'col': [_red, _green, _black]},
      ])));
      expect(p.colors, [colorFromRgbw(_red), colorFromRgbw(_green)]);
    });

    test('every segment, de-duplicated, in paint order', () {
      final p = scheduleDesignPreviewForItem(_item(
          payload: _seg([
        {'id': 0, 'fx': 0, 'col': [_red]},
        {'id': 1, 'fx': 0, 'col': [_green, _red]},
        {'id': 2, 'fx': 0, 'col': [_blue]},
      ])));
      expect(p.colors, [
        colorFromRgbw(_red),
        colorFromRgbw(_green),
        colorFromRgbw(_blue),
      ]);
    });

    test('a seg map is read', () {
      final p = scheduleDesignPreviewForItem(_item(payload: {
        'on': true,
        'seg': {'fx': 0, 'col': [_blue]},
      }));
      expect(p.colors, [colorFromRgbw(_blue)]);
    });

    test('warm white (W only) is a lit colour, not black', () {
      final p = scheduleDesignPreviewForItem(_item(
          payload: _seg([
        {'fx': 0, 'col': [_warmWhite]},
      ])));
      expect(p.colors, [colorFromRgbw(_warmWhite)]);
      expect(p.colors.single, isNot(const Color(0xFF000000)));
    });

    test('a segment stated off paints nothing', () {
      final p = scheduleDesignPreviewForItem(_item(
          payload: _seg([
        {'id': 0, 'fx': 0, 'col': [_red]},
        {'id': 1, 'on': false, 'fx': 0, 'col': [_blue]},
      ])));
      expect(p.colors, [colorFromRgbw(_red)]);
    });

    test('a painted design reads its paint, not its bounds or black base', () {
      final p = scheduleDesignPreviewForItem(_item(
        presetKind: kSchedulePresetKindApi,
        payload: {
          'o': true,
          'on': true,
          'bri': 204,
          'seg': [
            {'id': 0, 'start': 0, 'stop': 30},
            {'id': 1, 'start': 30, 'stop': 60},
            {
              'id': 0,
              'on': true,
              'fx': 0,
              'col': [_black, _black, _black],
              'i': [0, 10, _red, 10, 30, _blue],
            },
            {'id': 1, 'start': 30, 'stop': 60, 'on': false},
          ],
        },
      ));
      expect(p.kind, ScheduleDesignKind.design);
      expect(p.colors, [colorFromRgbw(_red), colorFromRgbw(_blue)]);
      expect(p.effectName, kScheduleDesignPaintedEffectName);
      expect(p.effectId, isNull);
      expect(p.speed, isNull);
      expect(p.brightnessPercent, 80);
    });

    test('more distinct colours than the cap: the cap, flagged', () {
      final p = scheduleDesignPreviewForItem(_item(
          payload: _seg([
        {
          'fx': 0,
          'col': [
            for (var i = 0; i < 20; i++) [20 + i * 10, 0, 0, 0],
          ],
        },
      ])));
      expect(p.colors, hasLength(kScheduleDesignMaxColors));
      expect(p.hasMoreColors, isTrue);
    });
  });

  group('recurring item kinds', () {
    test('a catalog pattern: effect, speed, intensity and brightness', () {
      final p = scheduleDesignPreviewForItem(_item(
          payload: _seg([
        {'fx': 9, 'sx': 200, 'ix': 64, 'col': [_red]},
      ], bri: 128)));
      expect(p.kind, ScheduleDesignKind.design);
      expect(p.effectId, 9);
      expect(p.effectName, WledEffectsCatalog.getName(9));
      expect(p.speed, 200);
      expect(p.intensity, 64);
      expect(p.brightnessPercent, 50);
      // The catalog marks fx 9 as making its own colours.
      expect(p.effectMakesOwnColors, isTrue);
      expect(p.name, 'Test Design');
    });

    test('a solid colour pattern does not claim to make its own colours', () {
      final p = scheduleDesignPreviewForItem(_item(
          payload: _seg([
        {'fx': 0, 'col': [_red]},
      ])));
      expect(p.effectName, WledEffectsCatalog.getName(0));
      expect(p.effectMakesOwnColors, isFalse);
    });

    test('Turn Off is off, even with an old design payload', () {
      final p = scheduleDesignPreviewForItem(_item(
          action: 'Turn Off',
          payload: _seg([
            {'fx': 0, 'col': [_red]},
          ])));
      expect(p.kind, ScheduleDesignKind.off);
      expect(p.colors, isEmpty);
      expect(p.hasDesignDetails, isFalse);
    });

    test('Brightness: 40% is brightness only, at 40', () {
      final p = scheduleDesignPreviewForItem(_item(action: 'Brightness: 40%'));
      expect(p.kind, ScheduleDesignKind.brightnessOnly);
      expect(p.brightnessPercent, 40);
      expect(p.colors, isEmpty);
    });

    test('React to Music, by label or by flag, is music reactive', () {
      expect(
          scheduleDesignPreviewForItem(_item(action: 'React to Music')).kind,
          ScheduleDesignKind.musicReactive);
      expect(
          scheduleDesignPreviewForItem(_item(
                  action: 'Pattern: X',
                  audio: true,
                  payload: _seg([
                    {'fx': 0, 'col': [_red]},
                  ])))
              .kind,
          ScheduleDesignKind.musicReactive);
    });

    test('a pattern with no stored payload is unresolved', () {
      final p = scheduleDesignPreviewForItem(_item(action: 'Pattern: Legacy'));
      expect(p.kind, ScheduleDesignKind.unresolved);
      expect(p.hasDesignDetails, isFalse);
      expect(p.name, 'Legacy');
    });

    test("an event's revert ({'on': false}) is off", () {
      final p = scheduleDesignPreviewForItem(
          _item(action: 'Event ended: Expo', payload: const {'on': false}));
      expect(p.kind, ScheduleDesignKind.off);
    });

    test('days and times in words', () {
      final p = scheduleDesignPreviewForItem(_item(on: 'Sunset'));
      expect(p.whenLabel, 'Sunset → off at 11:00 PM');
      expect(p.daysLabel, 'Repeats every day');

      final p24 = scheduleDesignPreviewForItem(
          _item(on: '19:00', off: null),
          timeFormat: '24h');
      expect(p24.whenLabel, '19:00');
    });
  });

  group('dated entries', () {
    test('a carried payload fires as stored, at the entry brightness', () {
      final p = scheduleDesignPreviewForEntry(_entry(
          payload: _seg([
        {'fx': 0, 'col': [_green, _blue]},
      ])));
      expect(p.kind, ScheduleDesignKind.design);
      expect(p.colors, [colorFromRgbw(_green), colorFromRgbw(_blue)]);
      expect(p.brightnessPercent, 80);
    });

    test('colour only: that colour, as a solid', () {
      final p = scheduleDesignPreviewForEntry(
          _entry(color: const Color(0xFF00A86B)));
      expect(p.colors, [const Color(0xFF00A86B)]);
      expect(p.effectName, WledEffectsCatalog.getName(0));
    });

    test('a Game Day row claims no effect', () {
      final p = scheduleDesignPreviewForEntry(
          _entry(sourceTag: CalendarEntrySourceTag.gameDay));
      expect(p.effectName, isNull);
      expect(p.colors, [const Color(0xFFFF0000)]);
    });

    // The lease sends a Game Day row's brand colour as its LED value
    // (teamLedRgb); the preview shows what is sent, not the calendar paint.
    test('a Game Day row shows the LED colour the lease sends', () {
      const brand = 0x203731; // a calibrated team colour
      expect(hasTeamLedRgb(brand), isTrue);
      final led = colorFromRgbw(teamLedRgb(brand).toRgbw());
      expect(led, isNot(const Color(0xFF000000 | brand)));

      final p = scheduleDesignPreviewForEntry(_entry(
          color: const Color(0xFF000000 | brand),
          sourceTag: CalendarEntrySourceTag.gameDay));
      expect(p.colors, [led]);
      expect(p.effectName, isNull);

      // The lease converts the gameDay tag only; a group row ships as stored.
      final group = scheduleDesignPreviewForEntry(_entry(
          color: const Color(0xFF000000 | brand),
          sourceTag: CalendarEntrySourceTag.gameDayGroup));
      expect(group.colors, [const Color(0xFF000000 | brand)]);
    });

    test('an Off night is off', () {
      final p = scheduleDesignPreviewForEntry(
          _entry(name: 'Off', color: null, brightness: 0));
      expect(p.kind, ScheduleDesignKind.off);
      expect(p.colors, isEmpty);
    });

    test('an open-ended row states its end condition and its date', () {
      final p = scheduleDesignPreviewForEntry(_entry(
        sourceTag: CalendarEntrySourceTag.gameDay,
        endMode: CalendarEntryEndMode.untilGameEnd,
        estimatedEnd: DateTime(2026, 12, 11, 22, 15),
        offTime: null,
      ));
      expect(p.whenLabel, '6:00 PM → until game ends (est. 10:15 PM)');
      expect(p.daysLabel, 'Friday, Dec 11, 2026');
    });

    test('a fixed row states both clock times', () {
      final p = scheduleDesignPreviewForEntry(_entry());
      expect(p.whenLabel, '6:00 PM → 11:00 PM');
    });
  });

  test('timeline rows resolve through the same reader', () {
    final recurring = _item(
        payload: _seg([
      {'id': 0, 'fx': 0, 'col': [_red, _green]},
      {'id': 1, 'fx': 0, 'col': [_blue]},
    ]));
    final day = resolveDayTimeline(
      DayTimelineInputs(
        dateKey: _dateKey,
        recurringSchedules: [recurring],
        datedEntries: [_entry()],
      ),
      kActiveSchedulePrecedence,
    );
    expect(day.entries, hasLength(2));
    for (final e in day.entries) {
      final p = scheduleDesignPreviewForTimelineEntry(e);
      expect(p.name, e.label);
      if (e.recurring != null) {
        expect(p.colors, scheduleDesignPreviewForItem(e.recurring!).colors);
        expect(p.colors, hasLength(3));
      } else {
        expect(p.colors, [const Color(0xFFFF0000)]);
      }
    }
  });
}
