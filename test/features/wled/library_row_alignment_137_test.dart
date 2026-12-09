// Build 137, item 2 (a)+(c): on every LibraryNodeGrid list (Explore > Holidays
// > Christmas and every other palette folder, Game Day team lists, Local
// Schools, the Kelvin folders, My Designs, and every picker that hosts
// LibraryBrowserScreen) a card's name starts at the same place on every row,
// whatever that row's swatches, the name's length or the text size, and every
// row is the same height.
//
// At build 136 each name started where its own swatches ended: two dots put
// it 11 pt left of three dots, so the Christmas list's names zig-zagged. A
// saved effect design's second line (the effect) moved its name up, and its
// fixed 44 pt row overflowed from about 1.13x text.
//
// Measured only through LibraryNodeGrid, find.text and the rendered rects, so
// this file also compiles and runs against build 136 (where it fails).

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/data/holiday_palettes.dart';
import 'package:nexgen_command/data/local_schools.dart';
import 'package:nexgen_command/features/wled/library_hierarchy_models.dart';
import 'package:nexgen_command/features/wled/pattern_grid_widgets.dart';

import '../../helpers/text_scale_harness.dart';

/// In front of a row's swatches: the row's 0.5 pt border (a Container pads by
/// its border) and its 10 pt horizontal padding.
const double _kRowInsetX = 10.5;

/// Width a row draws in front of its name, gap included, as the swatches are
/// drawn: 8 pt dots with a 3 pt gap after each of the first three, the
/// 8-dot on/off strip, a saved design's 56 pt running preview, or a Kelvin
/// folder's strip plus its 14 pt icon and 6 pt gap. The gap before the name
/// is 10 pt.
double _drawnLeading(LibraryNode n) {
  if (n.isPalette) {
    final m = n.metadata;
    if (m?['isSavedDesign'] == true && m?['effectId'] is int) return 56 + 10;
    if (m?['grouping'] is int && m?['spacing'] is int) {
      return 8 * 8 + 7 * 3 + 10;
    }
    final k = n.themeColors!.length > 4 ? 4 : n.themeColors!.length;
    return k * 8.0 + (k < 4 ? k : 3) * 3 + 10;
  }
  if (n.parentId?.startsWith('arch_k') ?? false) {
    return 8 * 8 + 7 * 3 + 10 + 14 + 6;
  }
  return 0;
}

/// Widths 320, 375 and 430 at 1.0x, 1.3x and 2.0x, and Bold Text at
/// 375 @ 2.0x. 2400 pt tall so every row of the longest list is built.
final List<TextScaleProfile> _cells = [
  for (final w in const [320.0, 375.0, 430.0])
    for (final s in const [1.0, 1.3, 2.0])
      TextScaleProfile(
        textScale: s,
        boldText: false,
        screenSize: Size(w, 2400),
        devicePixelRatio: 2.0,
        safeArea: EdgeInsets.zero,
      ),
  const TextScaleProfile(
    textScale: 2.0,
    boldText: true,
    screenSize: Size(375, 2400),
    devicePixelRatio: 2.0,
    safeArea: EdgeInsets.zero,
  ),
];

String _cellLabel(TextScaleProfile p) =>
    '${p.screenSize.width.toInt()} pt @ ${p.textScale}x'
    '${p.boldText ? ' bold' : ''}';

/// The longest Christmas name, computed so a palette added later is covered
/// ('Red, Green & Yellow' at build 136).
String get _longestChristmasName => HolidayPalettes.christmas
    .map((p) => p.name)
    .reduce((a, b) => b.length > a.length ? b : a);

List<LibraryNode> _christmas() => [
      for (var i = 0; i < HolidayPalettes.christmas.length; i++)
        HolidayPalettes.christmas[i]
            .toLibraryNode('holiday_christmas', sortOrder: i),
    ];

LibraryNode _palette(String id, String name, int colours,
        {String parentId = 'cat_test', Map<String, dynamic>? metadata}) =>
    LibraryNode(
      id: id,
      name: name,
      nodeType: LibraryNodeType.palette,
      parentId: parentId,
      themeColors: [
        for (var i = 0; i < colours; i++)
          [Colors.red, Colors.green, Colors.blue, Colors.white, Colors.amber,
              Colors.purple][i],
      ],
      metadata: metadata,
    );

/// A saved EFFECT design, as pattern_providers builds My Designs nodes.
LibraryNode _savedEffect(String id, String name, int fx, int speed) =>
    LibraryNode(
      id: 'design_$id',
      name: name,
      nodeType: LibraryNodeType.palette,
      parentId: LibraryCategoryIds.myDesigns,
      themeColors: const [Colors.blue, Colors.white],
      metadata: {
        'isSavedDesign': true,
        'sourceDesignId': id,
        'isPositional': false,
        'effectId': fx,
        'speed': speed,
        'intensity': 90,
        'isPatternEditorDesign': false,
      },
    );

/// A saved PAINTED design: dots, no effect line.
LibraryNode _painted(String id, String name) => LibraryNode(
      id: 'design_$id',
      name: name,
      nodeType: LibraryNodeType.palette,
      parentId: LibraryCategoryIds.myDesigns,
      themeColors: const [Colors.red, Colors.green],
      metadata: {
        'isSavedDesign': true,
        'sourceDesignId': id,
        'isPositional': true,
        'isPatternEditorDesign': false,
      },
    );

List<LibraryNode> _myDesigns() => [
      _savedEffect('d1', 'Blue Chase', 28, 44),
      _painted('p1', 'Painted'),
      _savedEffect(
          'd2', 'Front porch warm white for the whole of Christmas Eve', 2, 90),
    ];

/// A Kelvin folder: its Brightness Patterns folder (a compact row), the
/// solid "All" palette and two on/off spacing palettes.
List<LibraryNode> _kelvin() => [
      const LibraryNode(
        id: 'arch_k2700_gradients',
        name: 'Brightness Patterns',
        nodeType: LibraryNodeType.folder,
        parentId: 'arch_k2700',
        themeColors: [Color(0xFFFFB46B)],
        sortOrder: -1,
      ),
      _palette('arch_k2700_all', 'All 2700K', 1,
          parentId: 'arch_k2700', metadata: {'grouping': 1, 'spacing': 0}),
      _palette('arch_k2700_1on1off', '1 On 1 Off', 1,
          parentId: 'arch_k2700', metadata: {'grouping': 1, 'spacing': 1}),
      _palette('arch_k2700_2on1off', '2 On 1 Off', 1,
          parentId: 'arch_k2700', metadata: {'grouping': 2, 'spacing': 1}),
    ];

/// Short, long, forced two-line and the longest Christmas name, on 2-, 3-,
/// 4- and 6-colour rows (team lists mix all of these).
List<LibraryNode> _names() => [
      _palette('n_short', 'Ice', 2),
      _palette('n_long',
          'Christmas Eve Candle Glow Twinkle Cascade Deluxe Edition', 3),
      _palette('n_two_line', 'Forced\nTwo Line', 4),
      _palette('n_xmas', _longestChristmasName, 6),
      _palette('n_one', 'One', 1),
    ];

List<LibraryNodeAction> _designActions(LibraryNode _) => [
      LibraryNodeAction(
          label: 'Apply', icon: Icons.play_arrow_rounded, onSelected: () {}),
      LibraryNodeAction(
          label: 'Delete',
          icon: Icons.delete_outline_rounded,
          isDestructive: true,
          onSelected: () {}),
    ];

class _Row {
  _Row(this.node, this.label, this.cardSize, this.labelHeight);
  final LibraryNode node;

  /// The name's top-left, relative to its card.
  final Offset label;
  final Size cardSize;

  /// The name paragraph's height: one line on every row.
  final double labelHeight;
}

Future<(TextScaleReport, List<_Row>)> _pumpRows(
  WidgetTester tester,
  List<LibraryNode> nodes,
  TextScaleProfile profile, {
  LibraryNodeActionsBuilder? actionsBuilder,
}) async {
  final report = await pumpAtTextScale(
    tester,
    ProviderScope(
      child: LibraryNodeGrid(children: nodes, actionsBuilder: actionsBuilder),
    ),
    profile: profile,
    // A row's name is one line and ellipsizes when it is too long; that is
    // not an alignment defect.
    allowEllipsis: [find.byType(LibraryNodeCard)],
  );
  final rows = <_Row>[];
  for (final node in nodes) {
    final card = find.byWidgetPredicate(
        (w) => w is LibraryNodeCard && w.node.id == node.id);
    expect(card, findsOneWidget, reason: '${node.id} is built');
    final name = find.descendant(of: card, matching: find.text(node.name));
    expect(name, findsOneWidget, reason: '${node.id} shows its name');
    rows.add(_Row(
      node,
      tester.getTopLeft(name) - tester.getTopLeft(card),
      tester.getSize(card),
      tester.renderObject<RenderParagraph>(name).size.height,
    ));
  }
  return (report, rows);
}

/// Every name at the same x and y in its card, every card the same height,
/// every name one line, nothing overflowing or clipped.
void _expectAligned(TextScaleReport report, List<_Row> rows,
    {required double dx}) {
  expect(report.isClean, isTrue, reason: report.describe());
  final first = rows.first;
  for (final r in rows) {
    expect(r.label.dx, moreOrLessEquals(dx, epsilon: 0.01),
        reason: '"${r.node.name}" starts where every other name starts '
            '(${first.node.name}: ${first.label.dx})');
    expect(r.label.dy, moreOrLessEquals(first.label.dy, epsilon: 0.01),
        reason: '"${r.node.name}" sits at the same height as '
            '"${first.node.name}"');
    expect(r.cardSize.height,
        moreOrLessEquals(first.cardSize.height, epsilon: 0.01),
        reason: '"${r.node.name}" row is as tall as every other row');
    expect(r.labelHeight, moreOrLessEquals(first.labelHeight, epsilon: 0.01),
        reason: '"${r.node.name}" is one line, like every other name');
  }
}

double _expectedDx(List<LibraryNode> nodes) =>
    _kRowInsetX +
    nodes.map(_drawnLeading).reduce((a, b) => a > b ? a : b);

void main() {
  test('the Christmas folder mixes two- and three-colour palettes (the case '
      'that zig-zagged)', () {
    final counts =
        HolidayPalettes.christmas.map((p) => p.colors.length).toSet();
    expect(counts.length, greaterThan(1));
    expect(_longestChristmasName, isNotEmpty);
  });

  for (final cell in _cells) {
    final label = _cellLabel(cell);

    testWidgets('Christmas at $label: every name starts at the same place, '
        'every row the same height', (tester) async {
      final nodes = _christmas();
      final (report, rows) = await _pumpRows(tester, nodes, cell);
      _expectAligned(report, rows, dx: _expectedDx(nodes));
      if (cell.textScale < 2.0) {
        expect(rows.first.cardSize.height, 44,
            reason: 'catalogue rows keep their 44 pt height');
      }
      final longest =
          rows.firstWhere((r) => r.node.name == _longestChristmasName);
      expect(longest.labelHeight, lessThanOrEqualTo(longest.cardSize.height - 13),
          reason: 'the longest name stays inside the row');
    });

    testWidgets('names of every length at $label: short, long, forced '
        'two-line and the longest Christmas name line up', (tester) async {
      final nodes = _names();
      final (report, rows) = await _pumpRows(tester, nodes, cell);
      _expectAligned(report, rows, dx: _expectedDx(nodes));
    });

    testWidgets('Local Schools at $label: 2- and 3-colour cards line up',
        (tester) async {
      final nodes = LocalSchoolsLibrary.schoolNodes();
      final (report, rows) = await _pumpRows(tester, nodes, cell);
      _expectAligned(report, rows, dx: _expectedDx(nodes));
    });

    testWidgets('My Designs at $label: effect and painted designs line up '
        'and never overflow', (tester) async {
      final nodes = _myDesigns();
      final (report, rows) = await _pumpRows(tester, nodes, cell,
          actionsBuilder: _designActions);
      _expectAligned(report, rows, dx: _expectedDx(nodes));
      if (cell.textScale == 1.0) {
        // 13 pt of chrome + a 12 pt name line + a 10 pt effect line: exactly
        // 44 where the engine rounds line heights to whole points (17 + 14),
        // up to 46 where it does not (ceil(17.16) + ceil(14.3)).
        expect(rows.first.cardSize.height, inInclusiveRange(44, 46),
            reason: 'about the build-136 44 pt row at the default size');
      } else {
        expect(rows.first.cardSize.height, greaterThan(44),
            reason: 'the row grows to hold the name and the effect');
      }
      // The effect line starts under the name.
      final effect = find.text('Chase · speed 44');
      expect(effect, findsOneWidget);
      final card = find.byWidgetPredicate(
          (w) => w is LibraryNodeCard && w.node.id == 'design_d1');
      final effectDx =
          tester.getTopLeft(effect).dx - tester.getTopLeft(card).dx;
      expect(effectDx, moreOrLessEquals(rows.first.label.dx, epsilon: 0.01));
    });

    testWidgets('Kelvin folder at $label: the Brightness Patterns folder and '
        'the spacing palettes line up', (tester) async {
      final nodes = _kelvin();
      final (report, rows) = await _pumpRows(tester, nodes, cell);
      _expectAligned(report, rows, dx: _expectedDx(nodes));
    });
  }
}
