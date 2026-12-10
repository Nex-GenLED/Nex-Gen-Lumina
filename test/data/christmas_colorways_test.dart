// The two three-colour Christmas cards added 2026-12-07 (owner's request),
// renamed and moved to the top of the folder for build 137 (2026-12-08):
// "Retro Bulbs" (was "Red, Green & Yellow") and "Toy Workshop" (was
// "Red, Green & Blue"). Ids, colours and effects are unchanged.
//
// Explore → Holidays → Christmas lists HolidayPalettes.christmas in order.
// These two come first; the twenty-two cards that shipped in build 135
// follow, unchanged and in their order. Their hex values are what is SENT.
// The fleet's colour gamma 2.8 (kNglLightGammaConfig) lights
// 255*(v/255)^2.8 per channel, and the values were chosen for that LIT
// result, so the tests below check the lit colour.
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/data/holiday_palettes.dart';
import 'package:nexgen_command/features/wled/library_hierarchy_models.dart';
import 'package:nexgen_command/features/wled/pattern_repository.dart';
import 'package:nexgen_command/features/wled/selector_payload.dart';
import 'package:nexgen_command/features/wled/wled_cfg_gamma.dart';

/// Every Christmas card of build 135, in order: id, name, 0xRRGGBB colours,
/// suggested effects. Read from the build-135 source, not from the code under
/// test.
const _build135 = <(String, String, List<int>, List<int>)>[
  ('xmas_classic', 'Classic Christmas', [0xFF0000, 0x00FF00, 0xFFFFFF], [12, 41, 43, 0]),
  ('xmas_candycane', 'Candy Cane', [0xFF0000, 0xFFFFFF], [12, 41, 0]),
  ('xmas_grinch', 'Grumpy Green Guy', [0x00FF00, 0x228B22, 0xFF0000], [2, 41, 0]),
  ('xmas_frosty', 'Snowman', [0x87CEEB, 0xFFFFFF, 0xADD8E6], [43, 2, 0]),
  ('xmas_santa', 'Santa Claus', [0xFF0000, 0xFFFFFF, 0x000000], [12, 0]),
  ('xmas_nutcracker', 'Nutcracker', [0xDC143C, 0xFFD700, 0x000000], [12, 41, 0]),
  ('xmas_winterwonderland', 'Winter Wonderland', [0xC0C0C0, 0x4169E1, 0xFFFFFF], [43, 2, 0]),
  ('xmas_northpole', 'North Pole', [0x00FF00, 0xFF0000, 0xFFD700], [12, 43, 0]),
  ('xmas_goldbells', 'Gold Bells', [0xFFD700, 0xFFFDD0, 0xDAA520], [2, 43, 0]),
  ('xmas_silvertinsel', 'Silver Tinsel', [0xC0C0C0, 0xFFFFFF, 0xE8E8E8], [43, 87, 0]),
  ('xmas_rudolph', 'Reindeer Glow', [0xFF0000, 0x8B4513, 0xFFD700], [2, 0]),
  ('xmas_snowflake', 'Snowflake', [0xFFFFFF, 0xB0E0E6], [43, 0]),
  ('xmas_frozenlake', 'Frozen Lake', [0x0050FF, 0x00C8FF, 0xFFFFFF], [43, 2, 0]),
  ('xmas_redgold', 'Red & Gold', [0xFF0000, 0xFFA800], [12, 41, 0]),
  ('xmas_evergreengold', 'Evergreen & Gold', [0x00E600, 0xFFA800], [12, 41, 0]),
  ('xmas_wintersunset', 'Winter Sunset', [0xFFA100, 0xFF00B8, 0xB400FF], [2, 43, 0]),
  ('xmas_sugarplum', 'Sugar Plum', [0xCC00FF, 0xFF00B8], [2, 43, 0]),
  ('xmas_gingerbread', 'Gingerbread', [0xFF8000, 0xFFA800, 0xFFE1B0], [2, 43, 0]),
  ('xmas_silentnight', 'Silent Night', [0x0014C8, 0x9600FF, 0xC8D2FF], [43, 2, 0]),
  ('xmas_mistletoe', 'Mistletoe', [0x00E600, 0xFF00B8], [12, 41, 0]),
  ('xmas_starofbethlehem', 'Star of Bethlehem', [0x0028FF, 0xFFA800], [43, 87, 0]),
  ('xmas_icefire', 'Ice Fire', [0xFF0000, 0x00D2FF], [12, 41, 0]),
];

// The LIT targets (owner's table): what each colour should look like on the
// house, per channel, W = 0.
const _litRed = [255, 0, 0];
const _litGreen = [0, 255, 0];
const _litYellow = [255, 175, 0];
const _litBlue = [0, 40, 255];

/// One new card: id, name, the lit target of each colour in order, and the
/// words a search must find it by.
class _Card {
  const _Card(this.id, this.name, this.lit, this.keywords);
  final String id;
  final String name;
  final List<List<int>> lit;
  final List<String> keywords;
}

const _cards = [
  _Card(
    'xmas_redgreenyellow',
    'Retro Bulbs',
    [_litRed, _litGreen, _litYellow],
    ['christmas', 'holiday', 'red', 'green', 'yellow', 'gold', 'tri-color'],
  ),
  _Card(
    'xmas_redgreenblue',
    'Toy Workshop',
    [_litRed, _litGreen, _litBlue],
    ['christmas', 'holiday', 'red', 'green', 'blue', 'tri-color'],
  ),
];

/// The stored values the owner's table works out to, 0xRRGGBB.
const _stored = {
  'xmas_redgreenyellow': [0xFF0000, 0x00FF00, 0xFFDF00],
  'xmas_redgreenblue': [0xFF0000, 0x00FF00, 0x0084FF],
};

int _rgb(Color c) => c.toARGB32() & 0xFFFFFF;
List<int> _channels(int rgb) => [(rgb >> 16) & 0xFF, (rgb >> 8) & 0xFF, rgb & 0xFF];

/// What a stored channel value lights at the fleet's colour gamma.
double _lit(int stored, double gamma) =>
    255 * math.pow(stored / 255, gamma).toDouble();

void main() {
  final christmas = HolidayPalettes.christmas;
  final byId = {for (final p in christmas) p.id: p};
  final gamma = (kNglLightGammaConfig['col'] as num).toDouble();

  Future<List<LibraryNode>> wholeLibrary() async {
    final repo = PatternRepository();
    final all = <LibraryNode>[];
    Future<void> visit(String? parent) async {
      for (final n in await repo.getChildNodes(parent)) {
        all.add(n);
        await visit(n.id);
      }
    }

    await visit(null);
    return all;
  }

  group('the existing cards', () {
    test('all twenty-two of build 135 follow the two, in order, unchanged', () {
      expect(christmas.length, _build135.length + _cards.length);
      for (var i = 0; i < _build135.length; i++) {
        final (id, name, rgb, effects) = _build135[i];
        final p = christmas[_cards.length + i];
        expect(p.id, id, reason: 'position ${_cards.length + i}');
        expect(p.name, name, reason: id);
        expect(p.colors.map(_rgb).toList(), rgb, reason: id);
        expect(p.suggestedEffects, effects, reason: id);
        expect(p.defaultSpeed, isNull, reason: id);
        expect(p.defaultIntensity, isNull, reason: id);
      }
    });

    test('Explore lists them after the two in the Christmas folder', () async {
      final kids =
          await PatternRepository().getChildNodes(HolidayFolderIds.christmas);
      expect(kids.skip(_cards.length).map((n) => n.id).toList(),
          [for (final e in _build135) e.$1]);
    });
  });

  group('the two new cards', () {
    test('exist once each, first in the list, with the agreed names', () {
      expect(christmas.take(_cards.length).map((p) => p.id).toList(),
          [for (final c in _cards) c.id]);
      for (final c in _cards) {
        expect(christmas.where((p) => p.id == c.id), hasLength(1), reason: c.id);
        expect(byId[c.id]!.name, c.name, reason: c.id);
      }
    });

    test('their ids are new: not in build 135, and unique in the whole library',
        () async {
      final old = {for (final e in _build135) e.$1};
      final all = await wholeLibrary();
      for (final c in _cards) {
        expect(old, isNot(contains(c.id)));
        expect(all.where((n) => n.id == c.id), hasLength(1), reason: c.id);
      }
    });

    test('their names are used by no other card in the library', () async {
      final mine = {for (final c in _cards) c.id};
      final others = {
        for (final n in await wholeLibrary())
          if (!mine.contains(n.id)) n.name.toLowerCase(),
      };
      expect(others, isNotEmpty, reason: 'sanity: the walk ran');
      for (final c in _cards) {
        expect(others, isNot(contains(c.name.toLowerCase())), reason: c.name);
      }
    });

    // Brands and characters stay covered library-wide by
    // test/compliance/third_party_names_guard_test.dart, which scans every
    // card's name and searchAliases.
    test('renamed for build 137: the old colour names are hidden aliases', () {
      const old = {
        'xmas_redgreenyellow': 'Red, Green & Yellow',
        'xmas_redgreenblue': 'Red, Green & Blue',
      };
      for (final c in _cards) {
        final p = byId[c.id]!;
        expect(p.name, isNot(old[c.id]), reason: c.id);
        expect(p.searchAliases, contains(old[c.id]), reason: c.id);
      }
    });

    test('category: palettes in Holidays → Christmas, before the existing cards',
        () async {
      final repo = PatternRepository();
      final kids = await repo.getChildNodes(HolidayFolderIds.christmas);
      expect(kids.take(_cards.length).map((n) => n.id).toList(),
          [for (final c in _cards) c.id]);
      for (final c in _cards) {
        final n = (await repo.getNodeById(c.id))!;
        expect(n.parentId, HolidayFolderIds.christmas, reason: c.id);
        expect(n.nodeType, LibraryNodeType.palette, reason: c.id);
        expect(n.isPalette, isTrue, reason: c.id);
        expect(n.teamColors, isFalse, reason: c.id);
        final folder = (await repo.getNodeById(n.parentId!))!;
        expect(folder.parentId, LibraryCategoryIds.holidays, reason: c.id);
      }
    });

    test('same shape as North Pole: its effects, no speed or intensity override',
        () {
      final northPole = byId['xmas_northpole']!;
      for (final c in _cards) {
        final p = byId[c.id]!;
        expect(p.colors, hasLength(3), reason: c.id);
        expect(p.suggestedEffects, northPole.suggestedEffects, reason: c.id);
        expect(p.suggestedEffects!.last, 0, reason: '${c.id}: ends on Solid');
        expect(p.defaultSpeed, isNull, reason: c.id);
        expect(p.defaultIntensity, isNull, reason: c.id);
        expect(p.description, isNotEmpty, reason: c.id);
      }
    });

    test('no Christmas card shares a colour set with another', () {
      final sets = [
        for (final p in christmas) (p.colors.map(_rgb).toList()..sort()).join(',')
      ];
      expect(sets.toSet(), hasLength(sets.length));
    });
  });

  group('colours', () {
    test('the fleet colour gamma is 2.8', () {
      expect(gamma, 2.8);
    });

    test('stored values are the ones the lit targets work out to', () {
      for (final c in _cards) {
        expect(byId[c.id]!.colors.map(_rgb).toList(), _stored[c.id], reason: c.id);
        // stored = 255 * (lit / 255) ^ (1 / 2.8), rounded.
        for (var i = 0; i < c.lit.length; i++) {
          final want = [
            for (final l in c.lit[i])
              (255 * math.pow(l / 255, 1 / gamma)).round(),
          ];
          expect(_channels(_stored[c.id]![i]), want, reason: '${c.id} colour $i');
        }
      }
    });

    test('through the 2.8 gamma each colour lands within 3 of its lit target',
        () {
      for (final c in _cards) {
        final colors = byId[c.id]!.colors;
        expect(colors, hasLength(c.lit.length), reason: c.id);
        for (var i = 0; i < colors.length; i++) {
          final stored = _channels(_rgb(colors[i]));
          for (var ch = 0; ch < 3; ch++) {
            expect(_lit(stored[ch], gamma), closeTo(c.lit[i][ch], 3),
                reason: '${c.id} colour $i channel $ch');
          }
          expect(colors[i].toARGB32() >> 24, 0xFF, reason: '${c.id}: opaque');
        }
      }
    });

    test('on the wire every colour is its stored RGB with W = 0', () async {
      final repo = PatternRepository();
      for (final c in _cards) {
        final node = (await repo.getNodeById(c.id))!;
        final want = [
          for (final rgb in _stored[c.id]!) [..._channels(rgb), 0],
        ];
        // The card page's tuner.
        expect(
            selectorPaletteCols(
                [for (final col in node.themeColors!) col.toARGB32()],
                teamColors: node.teamColors),
            want,
            reason: '${c.id}: tuner');
        // The generated cards: no channel is "cleaned" away on the way out.
        expect(PatternRepository.colorsToWledCol(node.themeColors!), want,
            reason: '${c.id}: generated cards');
      }
    });

    test('every generated design of the two cards sends W = 0', () async {
      final repo = PatternRepository();
      for (final c in _cards) {
        final node = (await repo.getNodeById(c.id))!;
        final items = await repo.generatePatternsForNode(node);
        expect(items, hasLength(PatternRepository.kColorwayEffectIds.length),
            reason: c.id);
        for (final item in items) {
          final seg = (item.wledPayload['seg'] as List).single as Map;
          for (final col in seg['col'] as List) {
            expect(col, hasLength(4), reason: item.id);
            expect((col as List)[3], 0, reason: '${item.id}: W');
          }
        }
        // Solid is the plain statement of the card's colours.
        final solid = items.firstWhere((i) => i.id == 'gen_${c.id}_fx_0');
        expect(((solid.wledPayload['seg'] as List).single as Map)['col'],
            [for (final rgb in _stored[c.id]!) [..._channels(rgb), 0]],
            reason: c.id);
      }
    });
  });

  group('search', () {
    // PatternRepository.searchLibrary matches a palette on its name, its
    // description and its hidden searchAliases, then SHOWS the first ten
    // palettes: names that start with the query, then alphabetical.
    //
    // So two things are checked. The keywords few enough cards answer to put
    // both in the ten shown (first test). And every keyword matches each card
    // (third test). "red", "green", "yellow", "gold" and "blue" match too, but
    // dozens of palettes carry those words and the ten shown are the
    // alphabetically first, as for every other card in the library; that
    // ranking is not this change's to alter. ("red" was in the first list
    // while the names began "Red, …"; since the build-137 rename it is not.)
    test('Explore search shows both for christmas, holiday and tri-color',
        () async {
      final repo = PatternRepository();
      for (final q in const [
        'christmas', 'Christmas', 'holiday', 'tri-color', 'tricolor',
      ]) {
        final shown = (await repo.searchLibrary(q)).palettes.map((n) => n.id);
        for (final c in _cards) {
          expect(shown, contains(c.id), reason: '"$q"');
        }
      }
    });

    test('each card is the first result for its own name', () async {
      final repo = PatternRepository();
      for (final c in _cards) {
        final r = await repo.searchLibrary(c.name);
        expect(r.palettes.first.id, c.id, reason: c.name);
      }
    });

    List<String> aliasesOf(LibraryNode n) => [
          for (final a in (n.metadata?['searchAliases'] as List? ?? const []))
            (a as String).toLowerCase(),
        ];
    // The three things the search reads for a palette.
    List<String> searchedText(LibraryNode n) => [
          n.name.toLowerCase(),
          (n.description ?? '').toLowerCase(),
          ...aliasesOf(n),
        ];

    test('every keyword is carried by the name, description or hidden aliases',
        () async {
      final repo = PatternRepository();
      for (final c in _cards) {
        final n = (await repo.getNodeById(c.id))!;
        for (final k in c.keywords) {
          expect(searchedText(n).any((t) => t.contains(k)), isTrue,
              reason: '${c.id}: "$k"');
        }
        // Hidden words stay hidden: none of them is in what the card shows.
        for (final a in aliasesOf(n)) {
          expect(n.name.toLowerCase(), isNot(contains(a)), reason: c.id);
          expect((n.description ?? '').toLowerCase(), isNot(contains(a)),
              reason: c.id);
        }
      }
    });

    test('neither card answers to the other one\'s colour', () async {
      final repo = PatternRepository();
      final yellow = (await repo.getNodeById('xmas_redgreenyellow'))!;
      final blue = (await repo.getNodeById('xmas_redgreenblue'))!;
      expect(searchedText(yellow).any((t) => t.contains('blue')), isFalse);
      for (final k in const ['yellow', 'gold']) {
        expect(searchedText(blue).any((t) => t.contains(k)), isFalse, reason: k);
      }
    });
  });
}
