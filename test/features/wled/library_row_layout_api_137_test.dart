// Build 137, item 2: the shared row layout behind LibraryNodeGrid's list rows.
//
// LibraryNodeCard.rowLeadingExtent says how wide a row's swatches are, and
// LibraryRowLayout gives every row of a list the widest one, so every name
// starts at the same x. These tests tie the static widths to what a card
// really draws, so a later change to a dot or the preview cannot silently
// break the alignment.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/data/holiday_palettes.dart';
import 'package:nexgen_command/features/wled/library_hierarchy_models.dart';
import 'package:nexgen_command/features/wled/pattern_grid_widgets.dart';

import '../../helpers/text_scale_harness.dart';

/// In front of a row's swatches: the row's 0.5 pt border (a Container pads by
/// its border) and its 10 pt horizontal padding.
const double _kRowInsetX = 10.5;

LibraryNode _palette(String id, int colours,
        {String parentId = 'cat_test', Map<String, dynamic>? metadata}) =>
    LibraryNode(
      id: id,
      name: 'Palette $id',
      nodeType: LibraryNodeType.palette,
      parentId: parentId,
      themeColors: [
        for (var i = 0; i < colours; i++)
          [Colors.red, Colors.green, Colors.blue, Colors.white, Colors.amber,
              Colors.purple][i],
      ],
      metadata: metadata,
    );

final LibraryNode _spacing = _palette('arch_k2700_1on1off', 1,
    parentId: 'arch_k2700', metadata: {'grouping': 1, 'spacing': 1});

const LibraryNode _savedEffect = LibraryNode(
  id: 'design_d1',
  name: 'Blue Chase',
  nodeType: LibraryNodeType.palette,
  parentId: LibraryCategoryIds.myDesigns,
  themeColors: [Colors.blue, Colors.white],
  metadata: {
    'isSavedDesign': true,
    'sourceDesignId': 'd1',
    'isPositional': false,
    'effectId': 28,
    'speed': 44,
    'intensity': 90,
  },
);

const LibraryNode _painted = LibraryNode(
  id: 'design_p1',
  name: 'Painted',
  nodeType: LibraryNodeType.palette,
  parentId: LibraryCategoryIds.myDesigns,
  themeColors: [Colors.red, Colors.green],
  metadata: {
    'isSavedDesign': true,
    'sourceDesignId': 'p1',
    'isPositional': true,
  },
);

const LibraryNode _compactFolder = LibraryNode(
  id: 'arch_k2700_gradients',
  name: 'Brightness Patterns',
  nodeType: LibraryNodeType.folder,
  parentId: 'arch_k2700',
  themeColors: [Color(0xFFFFB46B)],
);

const LibraryNode _heroFolder = LibraryNode(
  id: 'holiday_christmas',
  name: 'Christmas',
  nodeType: LibraryNodeType.folder,
  parentId: 'cat_holiday',
);

const _at375 = TextScaleProfile(
  textScale: 1.0,
  boldText: false,
  screenSize: Size(375, 800),
  devicePixelRatio: 2.0,
  safeArea: EdgeInsets.zero,
);

void main() {
  group('LibraryNodeCard.rowLeadingExtent', () {
    test('dots: 8 pt each, a 3 pt gap after each of the first three, then '
        '10 pt before the name', () {
      expect(LibraryNodeCard.rowLeadingExtent(_palette('c1', 1)), 21);
      expect(LibraryNodeCard.rowLeadingExtent(_palette('c2', 2)), 32);
      expect(LibraryNodeCard.rowLeadingExtent(_palette('c3', 3)), 43);
      expect(LibraryNodeCard.rowLeadingExtent(_palette('c4', 4)), 51);
      expect(LibraryNodeCard.rowLeadingExtent(_palette('c6', 6)), 51,
          reason: 'at most four dots are drawn');
    });

    test('the on/off strip, a saved effect design, a painted design, a '
        'Kelvin folder and a folder card', () {
      expect(LibraryNodeCard.rowLeadingExtent(_spacing), 95);
      expect(LibraryNodeCard.rowLeadingExtent(_savedEffect), 66);
      expect(LibraryNodeCard.rowLeadingExtent(_painted), 32);
      expect(LibraryNodeCard.rowLeadingExtent(_compactFolder), 115);
      expect(LibraryNodeCard.rowLeadingExtent(_heroFolder), 0);
    });

    test('only a saved effect design shows an effect line', () {
      expect(LibraryNodeCard.showsEffectLine(_savedEffect), isTrue);
      expect(LibraryNodeCard.showsEffectLine(_painted), isFalse);
      expect(LibraryNodeCard.showsEffectLine(_palette('c3', 3)), isFalse);
      expect(LibraryNodeCard.showsEffectLine(_compactFolder), isFalse);
    });

    for (final node in [
      _palette('c1', 1),
      _palette('c2', 2),
      _palette('c3', 3),
      _palette('c4', 4),
      _palette('c6', 6),
      _spacing,
      _savedEffect,
      _painted,
      _compactFolder,
    ]) {
      testWidgets('is exactly what a card on its own draws: ${node.id}',
          (tester) async {
        await pumpAtTextScale(
          tester,
          ProviderScope(
            child: SizedBox(
                width: 343, height: 44, child: LibraryNodeCard(node: node)),
          ),
          profile: _at375,
        );
        final card = find.byType(LibraryNodeCard);
        final name = find.descendant(of: card, matching: find.text(node.name));
        expect(tester.getTopLeft(name).dx - tester.getTopLeft(card).dx,
            moreOrLessEquals(
                _kRowInsetX + LibraryNodeCard.rowLeadingExtent(node),
                epsilon: 0.01));
      });
    }
  });

  group('LibraryRowLayout.of', () {
    Future<LibraryRowLayout> layoutFor(
        WidgetTester tester, List<LibraryNode> nodes,
        [TextScaleProfile profile = _at375]) async {
      late LibraryRowLayout layout;
      await pumpAtTextScale(
        tester,
        Builder(builder: (context) {
          layout = LibraryRowLayout.of(context, nodes);
          return const SizedBox.shrink();
        }),
        profile: profile,
      );
      return layout;
    }

    testWidgets('Christmas: the three-dot slot, no effect line, 44 pt rows',
        (tester) async {
      final nodes = [
        for (final p in HolidayPalettes.christmas)
          p.toLibraryNode('holiday_christmas'),
      ];
      final layout = await layoutFor(tester, nodes);
      expect(layout.leadingExtent, 43);
      expect(layout.reserveSubtitle, isFalse);
      expect(layout.subtitleHeight, 0);
      expect(layout.rowHeight, kLibraryRowMinHeight);
    });

    testWidgets('My Designs: the preview slot and the effect line kept on '
        'every row; still 44 pt at the default size', (tester) async {
      final layout = await layoutFor(tester, const [_savedEffect, _painted]);
      expect(layout.leadingExtent, 66);
      expect(layout.reserveSubtitle, isTrue);
      expect(layout.subtitleHeight, greaterThan(0));
      // 13 pt of chrome + a 12 pt name line + a 10 pt effect line: exactly
      // 44 where the engine rounds line heights to whole points (17 + 14), up
      // to 46 where it does not (ceil(17.16) + ceil(14.3)).
      expect(layout.rowHeight,
          inInclusiveRange(kLibraryRowMinHeight, kLibraryRowMinHeight + 2));
    });

    testWidgets('rows grow with the text, never shrink below 44 pt',
        (tester) async {
      final small = await layoutFor(tester, const [_savedEffect, _painted]);
      final large = await layoutFor(tester, const [_savedEffect, _painted],
          _at375.copyWith(textScale: 2.0));
      expect(large.rowHeight, greaterThan(small.rowHeight));
      expect(large.subtitleHeight, greaterThan(small.subtitleHeight));
      expect(large.leadingExtent, small.leadingExtent,
          reason: 'swatches do not scale with text');
    });
  });
}
