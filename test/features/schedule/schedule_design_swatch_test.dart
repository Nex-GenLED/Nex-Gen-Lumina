// 137 — the shared schedule design swatch and its read-only sheet.
//
// The swatch draws EVERY colour of the stored design as blocks on a static
// mini strip (the existing PixelStripPreview), shows a neutral icon when the
// row stores no design, and a tap opens a read-only sheet. No ProviderScope
// is pumped anywhere in this file: the swatch and the sheet touch no
// provider, no repository and no controller, and a provider read would throw.
//
// Every colour-count case, the unresolved case and the tap-to-sheet path run
// at 320 dp and text scale 2.0 (the item's floor).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/features/ai/pixel_effect_controller.dart';
import 'package:nexgen_command/features/ai/pixel_strip_preview.dart';
import 'package:nexgen_command/features/design/design_color_summary.dart'
    show colorFromRgbw;
import 'package:nexgen_command/features/schedule/day_timeline.dart';
import 'package:nexgen_command/features/schedule/schedule_design_preview.dart';
import 'package:nexgen_command/features/schedule/schedule_models.dart';
import 'package:nexgen_command/features/schedule/widgets/schedule_design_swatch.dart';
import 'package:nexgen_command/features/schedule/widgets/timeline_row.dart';

import '../../helpers/text_scale_harness.dart';

const _red = [255, 0, 0, 0];
const _green = [0, 255, 0, 0];
const _blue = [0, 0, 255, 0];
const _amber = [255, 170, 0, 0];
const _allDays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

const _p320x2 = TextScaleProfile(
  textScale: 2.0,
  boldText: true,
  screenSize: Size(320, 568),
  devicePixelRatio: 2.0,
  safeArea: EdgeInsets.only(top: 20),
);

ScheduleItem _item(String name, List<List<int>> seg0,
        [List<List<int>> seg1 = const []]) =>
    ScheduleItem(
      id: 'u1-s1',
      timeLabel: '7:00 PM',
      offTimeLabel: '11:00 PM',
      repeatDays: _allDays,
      actionLabel: 'Pattern: $name',
      enabled: true,
      wledPayload: {
        'on': true,
        'bri': 255,
        'seg': [
          {'id': 0, 'fx': 0, 'sx': 128, 'ix': 128, 'col': seg0},
          if (seg1.isNotEmpty) {'id': 1, 'fx': 0, 'col': seg1},
        ],
      },
    );

ScheduleDesignPreview _preview(List<List<int>> seg0,
        [List<List<int>> seg1 = const []]) =>
    scheduleDesignPreviewForItem(_item('Test Design', seg0, seg1));

ScheduleDesignPreview _bare(String action) => scheduleDesignPreviewForItem(
      ScheduleItem(
        id: 'u1-s2',
        timeLabel: '7:00 PM',
        offTimeLabel: '11:00 PM',
        repeatDays: _allDays,
        actionLabel: action,
        enabled: true,
      ),
    );

Set<Color> _expected(List<List<int>> rgbw) =>
    {for (final c in rgbw) colorFromRgbw(c)};

final Finder _swatch = find.byType(ScheduleDesignSwatch);

final Finder _strip =
    find.descendant(of: _swatch, matching: find.byType(PixelStripPreview));

final Finder _body = find.byType(ScheduleDesignSheetBody);

Finder _chip(int i) => find.byKey(ValueKey('schedule-design-color-$i'));

/// The colours the swatch strip's painter will draw.
List<Color> _rendered(WidgetTester tester) {
  final paint = tester.widget<CustomPaint>(
      find.descendant(of: _strip, matching: find.byType(CustomPaint)));
  final controller =
      (paint.painter as dynamic).effectController as PixelEffectController;
  return List.of(controller.colors);
}

/// The sheet's strip animates, so fixed pumps rather than pumpAndSettle.
Future<void> _openSheet(WidgetTester tester, [Finder? on]) async {
  await tester.tap(on ?? _swatch.first);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

Future<void> _closeSheet(WidgetTester tester) async {
  await tester.tap(find.text('Close'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

/// A swatch beside a long name, the way the schedule rows lay it out.
Widget _swatchRow(ScheduleDesignPreview p) => Row(
      children: [
        ScheduleDesignSwatch(preview: p, width: 44, height: 28),
        const SizedBox(width: 8),
        const Expanded(
          child: Text('A long holiday design name that has to wrap'),
        ),
      ],
    );

Future<void> _expectColourCase(
  WidgetTester tester, {
  required List<List<int>> seg0,
  List<List<int>> seg1 = const [],
}) async {
  final p = _preview(seg0, seg1);
  final want = _expected([...seg0, ...seg1]);
  expect(p.colors.toSet(), want);

  final report =
      await pumpAtTextScale(tester, _swatchRow(p), profile: _p320x2);
  expect(report.ofKind(TextScaleDefectKind.overflow), isEmpty,
      reason: report.describe());

  final strip = tester.widget<PixelStripPreview>(_strip);
  expect(strip.animate, isFalse, reason: 'a swatch is a static strip');
  expect(strip.pixelCount,
      scheduleSwatchDotCount(44, scheduleSwatchDotRadius(28)));
  expect(strip.colors.toSet(), want, reason: 'every colour is on the strip');
  expect(_rendered(tester).toSet(), want,
      reason: 'the static frame paints the colours, not black');

  await _openSheet(tester);
  expect(_body, findsOneWidget);
  for (var i = 0; i < want.length; i++) {
    expect(_chip(i), findsOneWidget, reason: 'colour chip $i');
  }
  expect(_chip(want.length), findsNothing);
  expect(tester.takeException(), isNull);
}

void main() {
  group('every colour, at 320 dp and 2.0x', () {
    testWidgets('one colour', (tester) async {
      await _expectColourCase(tester, seg0: [_red]);
    });

    testWidgets('two colours, in paint order', (tester) async {
      await _expectColourCase(tester, seg0: [_red, _green]);
      final strip = tester.widget<PixelStripPreview>(_strip);
      expect(strip.colors.first, colorFromRgbw(_red));
      expect(strip.colors.last, colorFromRgbw(_green));
    });

    testWidgets('three and more colours, across two segments',
        (tester) async {
      await _expectColourCase(tester,
          seg0: [_red, _green], seg1: [_blue, _amber]);
    });

    // A 36 dp box holds 4 dots at its own radius; a 7-colour design must not
    // lose 3 of them.
    testWidgets('more colours than dots: one dot per colour, none dropped',
        (tester) async {
      const seven = [
        _red,
        _green,
        _blue,
        _amber,
        [255, 0, 255, 0],
        [0, 255, 255, 0],
        [255, 255, 255, 0],
      ];
      final p = _preview(seven.sublist(0, 4), seven.sublist(4));
      final want = _expected(seven);
      expect(p.colors.toSet(), want);
      expect(scheduleSwatchDotCount(36, scheduleSwatchDotRadius(36)),
          lessThan(7));

      final report = await pumpAtTextScale(
        tester,
        Row(
          children: [
            ScheduleDesignSwatch(preview: p, width: 36, height: 36),
            const SizedBox(width: 8),
            const Expanded(
              child: Text('A long holiday design name that has to wrap'),
            ),
          ],
        ),
        profile: _p320x2,
      );
      expect(report.ofKind(TextScaleDefectKind.overflow), isEmpty,
          reason: report.describe());

      final strip = tester.widget<PixelStripPreview>(_strip);
      expect(strip.pixelCount, 7);
      expect(strip.colors.toSet(), want, reason: 'every colour has a dot');
      expect(_rendered(tester).toSet(), want);
      // The shrunk dots still fit 36 dp without touching.
      final r = strip.pixelRadius!;
      expect((36 - 6 * r) / 6, greaterThanOrEqualTo(2 * r));

      await _openSheet(tester);
      for (var i = 0; i < 7; i++) {
        expect(_chip(i), findsOneWidget, reason: 'colour chip $i');
      }
      expect(tester.takeException(), isNull);
    });
  });

  test('strip layout: at least one dot per colour at every swatch size', () {
    const sizes = [
      (36.0, 36.0), // pending tile
      (36.0, 22.0), // compact timeline row
      (44.0, 28.0), // timeline row
      (44.0, 20.0), // list card
      (52.0, 52.0), // day hero
    ];
    for (final (w, h) in sizes) {
      final ownRadius = scheduleSwatchDotRadius(h);
      final own = scheduleSwatchDotCount(w, ownRadius);
      for (var n = 1; n <= kScheduleDesignMaxColors; n++) {
        final l = scheduleSwatchStripLayout(w, h, n);
        final at = '${w}x$h, $n colours';
        if (n <= own) {
          expect(l.dots, own, reason: at);
          expect(l.radius, ownRadius, reason: at);
        } else {
          expect(l.dots, n, reason: at);
          expect(l.radius, greaterThan(0), reason: at);
          expect(l.radius, lessThanOrEqualTo(ownRadius), reason: at);
          expect((w - 6 * l.radius) / (n - 1), greaterThanOrEqualTo(2 * l.radius),
              reason: '$at: neighbouring dots do not touch');
        }
      }
    }
  });

  group('no design: a neutral icon, and the sheet says so', () {
    testWidgets('an unresolved row at 320 dp and 2.0x', (tester) async {
      final p = _bare('Pattern: Legacy');
      expect(p.kind, ScheduleDesignKind.unresolved);
      final report =
          await pumpAtTextScale(tester, _swatchRow(p), profile: _p320x2);
      expect(report.ofKind(TextScaleDefectKind.overflow), isEmpty,
          reason: report.describe());
      expect(_strip, findsNothing);
      expect(find.byIcon(Icons.lightbulb_outline_rounded), findsOneWidget);

      await _openSheet(tester);
      expect(_body, findsOneWidget);
      expect(find.text(kScheduleDesignNoDetails), findsOneWidget);
      expect(_chip(0), findsNothing);
      expect(find.text('Legacy'), findsWidgets);
      expect(find.text('Repeats every day'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Turn Off: the off icon, and no design details',
        (tester) async {
      final p = _bare('Turn Off');
      await pumpAtTextScale(tester, _swatchRow(p), profile: _p320x2);
      expect(find.byIcon(Icons.power_off_outlined), findsOneWidget);

      await _openSheet(tester);
      expect(find.textContaining('Turns the lights off.'), findsOneWidget);
      expect(find.textContaining(kScheduleDesignNoDetails), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Brightness: 40% claims no look, and states 40%',
        (tester) async {
      final p = _bare('Brightness: 40%');
      await pumpAtTextScale(tester, _swatchRow(p), profile: _p320x2);
      expect(find.byIcon(Icons.brightness_6_rounded), findsOneWidget);

      await _openSheet(tester);
      expect(
          find.textContaining('Turns the lights on at a set brightness.'),
          findsOneWidget);
      expect(find.textContaining(kScheduleDesignNoDetails), findsOneWidget);
      expect(find.text('40%'), findsOneWidget);
      expect(find.textContaining('keep'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('tap opens the read-only sheet', () {
    testWidgets('name, effect, every colour, settings, days and times',
        (tester) async {
      final p = _preview([_red, _green], [_blue]);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: ScheduleDesignSwatch(preview: p, width: 52, height: 52),
          ),
        ),
      ));
      await _openSheet(tester);

      Finder inBody(Finder f) => find.descendant(of: _body, matching: f);
      expect(inBody(find.text('Test Design')), findsOneWidget);
      expect(inBody(find.text('Solid')), findsOneWidget);
      for (var i = 0; i < 3; i++) {
        expect(inBody(_chip(i)), findsOneWidget);
      }
      expect(_chip(3), findsNothing);
      expect(inBody(find.text('Speed')), findsOneWidget);
      expect(inBody(find.text('Intensity')), findsOneWidget);
      expect(inBody(find.text('50%')), findsNWidgets(2));
      expect(inBody(find.text('Brightness')), findsOneWidget);
      expect(inBody(find.text('100%')), findsOneWidget);
      expect(inBody(find.text('Repeats every day')), findsOneWidget);
      expect(inBody(find.text('7:00 PM → off at 11:00 PM')), findsOneWidget);
      // Read-only: nothing to edit or delete from here.
      expect(find.textContaining('Edit'), findsNothing);
      expect(find.textContaining('Delete'), findsNothing);

      await _closeSheet(tester);
      expect(_body, findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('an effect that makes its own colors says so', (tester) async {
      final p = scheduleDesignPreviewForItem(ScheduleItem(
        id: 'u1-s3',
        timeLabel: '7:00 PM',
        repeatDays: _allDays,
        actionLabel: 'Pattern: Rainbow Night',
        enabled: true,
        wledPayload: const {
          'on': true,
          'seg': [
            {
              'fx': 9,
              'sx': 200,
              'col': [_red],
            },
          ],
        },
      ));
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(child: ScheduleDesignSwatch(preview: p)),
        ),
      ));
      await _openSheet(tester);
      expect(find.text(kScheduleDesignOwnColorsNote), findsOneWidget);
      await _closeSheet(tester);
      expect(tester.takeException(), isNull);
    });
  });

  group('the week-cell bar', () {
    testWidgets('every colour as a 4 pt block, and no tap of its own',
        (tester) async {
      final p = _preview([_red, _green], [_blue]);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 40,
              child: ScheduleDesignSwatch(
                preview: p,
                style: ScheduleSwatchStyle.bar,
                height: 4,
                interactive: false,
              ),
            ),
          ),
        ),
      ));
      final blocks =
          find.descendant(of: _swatch, matching: find.byType(ColoredBox));
      expect(blocks, findsNWidgets(3));
      final colours = <Color>{};
      for (var i = 0; i < 3; i++) {
        expect(tester.getSize(blocks.at(i)).height, 4,
            reason: 'a block is the full bar height, not 0');
        colours.add(tester.widget<ColoredBox>(blocks.at(i)).color);
      }
      expect(colours, _expected([_red, _green, _blue]));
      expect(find.descendant(of: _swatch, matching: find.byType(GestureDetector)),
          findsNothing);
    });

    testWidgets('more than 12 colours: every colour still gets a block',
        (tester) async {
      // 14 distinct lit colours.
      final fourteen = [
        for (var k = 0; k < 14; k++) [k * 18, 255 - k * 18, 40, 0],
      ];
      final p = _preview(fourteen);
      expect(p.colors, hasLength(14));
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 40,
              child: ScheduleDesignSwatch(
                preview: p,
                style: ScheduleSwatchStyle.bar,
                height: 4,
                interactive: false,
              ),
            ),
          ),
        ),
      ));
      final blocks =
          find.descendant(of: _swatch, matching: find.byType(ColoredBox));
      expect(blocks, findsNWidgets(14));
      expect(
          {for (var i = 0; i < 14; i++) tester.widget<ColoredBox>(blocks.at(i)).color},
          _expected(fourteen));
    });
  });

  group('320 dp at 2.0x', () {
    testWidgets('the sheet body, four colours', (tester) async {
      await expectNoTextScaleDefects(
        tester,
        ScheduleDesignSheetBody(
            preview: _preview([_red, _green], [_blue, _amber])),
        profile: _p320x2,
      );
    });

    testWidgets('the sheet body, no design', (tester) async {
      await expectNoTextScaleDefects(
        tester,
        ScheduleDesignSheetBody(preview: _bare('Pattern: Legacy')),
        profile: _p320x2,
      );
    });

    testWidgets('a timeline row: the swatch tap opens the sheet, the row tap '
        'still opens the row', (tester) async {
      final e = resolveDayTimeline(
        DayTimelineInputs(
          dateKey: '2026-12-11',
          recurringSchedules: [
            _item('Holiday Stripes', [_red, _green], [_blue]),
          ],
          datedEntries: const [],
        ),
        kActiveSchedulePrecedence,
      ).entries.single;
      var rowTaps = 0;
      final report = await pumpAtTextScale(
        tester,
        TimelineRowTile(
          entry: e,
          showDesignSwatch: true,
          onTap: () => rowTaps++,
        ),
        profile: _p320x2,
      );
      expect(report.ofKind(TextScaleDefectKind.overflow), isEmpty,
          reason: report.describe());
      expect(tester.widget<PixelStripPreview>(_strip).colors.toSet(),
          _expected([_red, _green, _blue]));

      await tester.tap(find.text(e.label));
      await tester.pump();
      expect(rowTaps, 1);
      expect(_body, findsNothing);

      await _openSheet(tester);
      expect(_body, findsOneWidget);
      expect(rowTaps, 1, reason: 'the swatch tap is the swatch\'s own');
      expect(tester.takeException(), isNull);
    });

    testWidgets('rows without the flag render exactly as before',
        (tester) async {
      final e = resolveDayTimeline(
        DayTimelineInputs(
          dateKey: '2026-12-11',
          recurringSchedules: [
            _item('Holiday Stripes', [_red, _green], [_blue]),
          ],
        ),
        kActiveSchedulePrecedence,
      ).entries.single;
      await pumpAtTextScale(tester, TimelineRowTile(entry: e),
          profile: _p320x2);
      expect(_swatch, findsNothing);
    });
  });
}
