// Build 137, item 2 (a)+(c): Explore search > Color Themes. Every result card
// puts its name at the same place and is the same height, whether or not the
// palette has a description and however long the name is, at every width and
// text size.
//
// At build 136 the name and the description were centred together beside the
// 48 pt swatch, so a result with no description (saved designs, Local
// Schools) put its name about 10 pt lower than a described one, and a name
// with no line limit wrapped, moving its first line up and making its card
// taller.
//
// Measured only through ExplorePatternsScreen, find.text and the rendered
// rects, so this file also compiles and runs against build 136 (where it
// fails).

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/app_providers.dart';
import 'package:nexgen_command/data/holiday_palettes.dart';
import 'package:nexgen_command/data/local_schools.dart';
import 'package:nexgen_command/features/wled/library_hierarchy_models.dart';
import 'package:nexgen_command/features/wled/pattern_explore_screen.dart';
import 'package:nexgen_command/features/wled/pattern_models.dart';
import 'package:nexgen_command/features/wled/pattern_providers.dart';
import 'package:nexgen_command/features/wled/pattern_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/text_scale_harness.dart';

/// The card's 16 pt padding, the 48 pt swatch and the 16 pt gap.
const double _kNameDx = 16 + 48 + 16;

/// Widths 320, 375 and 430 at 1.0x, 1.3x and 2.0x, and Bold Text at
/// 375 @ 2.0x. 2400 pt tall so every result is built.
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

/// The longest Christmas palette, computed so a palette added later is
/// covered.
LibraryNode get _longestChristmas {
  final p = HolidayPalettes.christmas
      .reduce((a, b) => b.name.length > a.name.length ? b : a);
  return p.toLibraryNode('holiday_christmas');
}

LibraryNode _palette(String id, String name,
        {String? description, int colours = 2}) =>
    LibraryNode(
      id: id,
      name: name,
      description: description,
      nodeType: LibraryNodeType.palette,
      parentId: 'cat_test',
      themeColors: colours == 0
          ? null
          : [
              for (var i = 0; i < colours; i++)
                [Colors.red, Colors.green, Colors.blue, Colors.white][i],
            ],
    );

/// Short, long, forced two-line and the longest Christmas name, with and
/// without a description, a Local Schools card (no description) and a
/// result with no colours (the palette icon instead of the swatch).
List<LibraryNode> _results() => [
      _palette('r_short', 'Ice', description: 'Cool blue and white'),
      _palette('r_short_bare', 'Sky', colours: 3),
      _palette('r_long',
          'Christmas Eve Candle Glow Twinkle Cascade Deluxe Edition',
          description: 'Warm candle glow with a slow twinkle across every '
              'run of lights',
          colours: 3),
      _palette('r_two_line', 'Forced\nTwo Line', colours: 4),
      _longestChristmas,
      LocalSchoolsLibrary.schoolNodes().first,
      _palette('r_no_colours', 'Saved Look', colours: 0),
    ];

class _Result {
  _Result(this.node, this.label, this.cardSize, this.labelHeight);
  final LibraryNode node;

  /// The name's top-left, relative to its card.
  final Offset label;
  final Size cardSize;

  /// The name paragraph's height: one line on every card.
  final double labelHeight;
}

Future<List<_Result>> _searchAndMeasure(
    WidgetTester tester, TextScaleProfile profile) async {
  final results = _results();
  const category = PatternCategory(
      id: 'cat_sports', name: 'Game Day Fan Zone', imageUrl: '');
  await pumpAtTextScale(
    tester,
    ProviderScope(
      overrides: [
        authStateProvider.overrideWith((_) => Stream.value(null)),
        patternCategoriesProvider.overrideWith((_) async => [category]),
        librarySearchProvider.overrideWith((ref, query) async =>
            LibrarySearchResults(
                palettes: results, folders: const [], patterns: const [])),
      ],
      child: const ExplorePatternsScreen(),
    ),
    profile: profile,
    host: TextScaleHost.screen,
  );

  await tester.enterText(find.byType(TextField).first, 'lights');
  await tester.testTextInput.receiveAction(TextInputAction.search);
  await tester.pump();
  // The 300 ms search delay, then the 500 ms type-ahead debounce.
  await tester.pump(const Duration(milliseconds: 400));
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
  expect(find.text('Color Themes'), findsOneWidget);

  final measured = <_Result>[];
  for (final node in results) {
    final name = find.text(node.name);
    expect(name, findsOneWidget, reason: '"${node.name}" is listed');
    final card = find.ancestor(of: name, matching: find.byType(Card)).first;
    final cardRect = tester.getRect(card);
    final nameRect = tester.getRect(name);
    expect(cardRect.contains(nameRect.topLeft), isTrue);
    expect(nameRect.bottom, lessThanOrEqualTo(cardRect.bottom),
        reason: '"${node.name}" stays inside its card');
    measured.add(_Result(
      node,
      nameRect.topLeft - cardRect.topLeft,
      cardRect.size,
      tester.renderObject<RenderParagraph>(name).size.height,
    ));
  }
  return measured;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('the results mix described and undescribed palettes', () {
    final results = _results();
    expect(results.where((n) => n.description != null), isNotEmpty);
    expect(results.where((n) => n.description == null), isNotEmpty);
  });

  for (final cell in _cells) {
    final label = _cellLabel(cell);

    testWidgets('Color Themes at $label: every name starts at the same place, '
        'every card the same height, with or without a description',
        (tester) async {
      final rows = await _searchAndMeasure(tester, cell);
      final first = rows.first;
      for (final r in rows) {
        expect(r.label.dx, moreOrLessEquals(_kNameDx, epsilon: 0.01),
            reason: '"${r.node.name}" starts after the 48 pt swatch slot');
        expect(r.label.dy, moreOrLessEquals(first.label.dy, epsilon: 0.01),
            reason: '"${r.node.name}" sits at the same height as '
                '"${first.node.name}"');
        expect(r.cardSize.height,
            moreOrLessEquals(first.cardSize.height, epsilon: 0.01),
            reason: '"${r.node.name}" card is as tall as every other');
        expect(r.labelHeight,
            moreOrLessEquals(first.labelHeight, epsilon: 0.01),
            reason: '"${r.node.name}" is one line, like every other name');
      }
      // A yellow-and-black overflow would be reported here.
      expect(tester.takeException(), isNull);
    });
  }
}
