// Build 137, item 2 (a)+(c): Neighborhood Sync > Sync Controls > Popular.
// Every design card in the strip puts its name and its effect on the same
// lines and is the same height, whatever the name's length, whichever card is
// selected, at every width and text size.
//
// At build 136 the name was pinned to the bottom of the card above the
// effect, so a one-line name sat a line lower than a two-line name's first
// line; picking a card added a check under the effect, lifting that card's
// name about 16 pt, and its 2 pt border nudged it 1 pt more. The strip was a
// fixed 88 pt, so a picked card overflowed from 1.3x text.
//
// Pumps SyncFeaturedStrip, the strip SyncControlPanel builds (the panel
// itself reads the signed-in Firebase user).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/data/holiday_palettes.dart';
import 'package:nexgen_command/features/neighborhood/neighborhood_models.dart';
import 'package:nexgen_command/features/neighborhood/widgets/sync_control_panel.dart';
import 'package:nexgen_command/features/wled/wled_effects_catalog.dart';

import '../../helpers/text_scale_harness.dart';

/// Widths 320, 375 and 430 at 1.0x, 1.3x and 2.0x, and Bold Text at
/// 375 @ 2.0x.
final List<TextScaleProfile> _cells = [
  for (final w in const [320.0, 375.0, 430.0])
    for (final s in const [1.0, 1.3, 2.0])
      TextScaleProfile(
        textScale: s,
        boldText: false,
        screenSize: Size(w, 800),
        devicePixelRatio: 2.0,
        safeArea: EdgeInsets.zero,
      ),
  const TextScaleProfile(
    textScale: 2.0,
    boldText: true,
    screenSize: Size(375, 800),
    devicePixelRatio: 2.0,
    safeArea: EdgeInsets.zero,
  ),
];

String _cellLabel(TextScaleProfile p) =>
    '${p.screenSize.width.toInt()} pt @ ${p.textScale}x'
    '${p.boldText ? ' bold' : ''}';

/// The longest Christmas palette, computed so a palette added later is
/// covered.
final _longestChristmas = HolidayPalettes.christmas
    .reduce((a, b) => b.name.length > a.name.length ? b : a);

/// Short, long, forced two-line and the longest Christmas name. Four cards,
/// so all of them are built even at 320 pt.
List<SyncPatternAssignment> _featured() => [
      SyncPatternAssignment.fromLibraryNode(
          name: 'Ice',
          themeColors: const [Colors.blue, Colors.white],
          effectId: 28),
      SyncPatternAssignment.fromLibraryNode(
          name: 'Christmas Eve Candle Glow Twinkle Cascade Deluxe Edition',
          themeColors: const [Colors.red, Colors.green, Colors.white],
          effectId: 28),
      SyncPatternAssignment.fromLibraryNode(
          name: 'Forced\nTwo Line',
          themeColors: const [Colors.orange, Colors.purple],
          effectId: 28),
      SyncPatternAssignment.fromLibraryNode(
          name: _longestChristmas.name,
          themeColors: _longestChristmas.colors,
          effectId: 28),
    ];

/// A card's frame: the nearest AnimatedContainer around its name. Cards past
/// the strip's right edge are built (the list's cache extent) but count as
/// offstage, so they are found with skipOffstage: false.
Finder _card(String name) => find
    .ancestor(
        of: find.text(name, skipOffstage: false),
        matching: find.byType(AnimatedContainer, skipOffstage: false))
    .first;

class _Card {
  _Card(this.name, this.nameAt, this.effectAt, this.size, this.nameRect,
      this.effectRect, this.rect);
  final String name;

  /// The name's and the effect's top-left, relative to the card.
  final Offset nameAt;
  final Offset effectAt;
  final Size size;
  final Rect nameRect;
  final Rect effectRect;
  final Rect rect;
}

List<_Card> _measure(WidgetTester tester, List<SyncPatternAssignment> all) {
  final effect = WledEffectsCatalog.getName(28);
  expect(effect, isNotEmpty);
  return [
    for (final p in all)
      () {
        final card = _card(p.name);
        expect(card, findsOneWidget, reason: '"${p.name}" is in the strip');
        final rect = tester.getRect(card);
        final name = tester.getRect(find.text(p.name, skipOffstage: false));
        final fx = find.descendant(
            of: card,
            matching: find.text(effect, skipOffstage: false),
            skipOffstage: false);
        expect(fx, findsOneWidget);
        final fxRect = tester.getRect(fx);
        return _Card(p.name, name.topLeft - rect.topLeft,
            fxRect.topLeft - rect.topLeft, rect.size, name, fxRect, rect);
      }(),
  ];
}

void _expectAligned(List<_Card> cards) {
  final first = cards.first;
  for (final c in cards) {
    expect(c.size.height, moreOrLessEquals(first.size.height, epsilon: 0.01),
        reason: '"${c.name}" card is as tall as every other');
    expect(c.nameAt.dx, moreOrLessEquals(first.nameAt.dx, epsilon: 0.01));
    expect(c.nameAt.dy, moreOrLessEquals(first.nameAt.dy, epsilon: 0.01),
        reason: '"${c.name}" starts on the same line as "${first.name}"');
    expect(c.effectAt.dx, moreOrLessEquals(first.effectAt.dx, epsilon: 0.01));
    expect(c.effectAt.dy, moreOrLessEquals(first.effectAt.dy, epsilon: 0.01),
        reason: 'the effect under "${c.name}" is on the same line as every '
            'other card\'s');
    expect(c.nameRect.bottom, lessThanOrEqualTo(c.effectRect.top + 0.01),
        reason: '"${c.name}" ends above its effect line');
    expect(c.effectRect.bottom, lessThanOrEqualTo(c.rect.bottom),
        reason: 'the effect under "${c.name}" stays inside the card');
  }
}

void main() {
  for (final cell in _cells) {
    final label = _cellLabel(cell);

    testWidgets('Popular at $label: every name and effect on the same lines, '
        'before and after a card is picked', (tester) async {
      final featured = _featured();
      SyncPatternAssignment? selected;
      final report = await pumpAtTextScale(
        tester,
        SizedBox(
          // The panel's 16 pt padding on each side.
          width: cell.screenSize.width - 32,
          child: StatefulBuilder(
            builder: (context, setState) => SyncFeaturedStrip(
              featured: featured,
              selected: selected,
              onSelected: (p) => setState(() => selected = p),
            ),
          ),
        ),
        profile: cell,
        // Names are two lines, then an ellipsis.
        allowEllipsis: [find.byType(SyncFeaturedStrip)],
      );
      expect(report.isClean, isTrue, reason: report.describe());

      final before = _measure(tester, featured);
      _expectAligned(before);
      if (cell.textScale == 1.0) {
        expect(before.first.size.height, 88,
            reason: 'the strip keeps its height at the default text size');
      }

      // Pick the short one: its check appears, and nothing on it moves.
      await tester.tap(_card('Ice'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(selected?.name, 'Ice');
      expect(
          find.descendant(
              of: _card('Ice'), matching: find.byIcon(Icons.check_circle)),
          findsOneWidget);

      final after = _measure(tester, featured);
      _expectAligned(after);
      for (var i = 0; i < after.length; i++) {
        expect(after[i].nameAt, before[i].nameAt,
            reason: 'picking a card does not move "${after[i].name}"');
        expect(after[i].effectAt, before[i].effectAt);
        expect(after[i].size, before[i].size);
      }
      // A yellow-and-black overflow on the picked card would be reported here.
      expect(tester.takeException(), isNull);
    });
  }
}
