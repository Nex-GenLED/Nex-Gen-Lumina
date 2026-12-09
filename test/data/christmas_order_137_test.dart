// Build 137 (owner's request, 2026-12-08): the two three-colour Christmas
// cards added for build 136 move to the top of Explore → Holidays →
// Christmas and take new display names. Which name goes on which card is the
// owner's assumption, recorded here: "Retro Bulbs" is the red / green /
// YELLOW card (xmas_redgreenyellow), "Toy Workshop" the red / green / BLUE
// card (xmas_redgreenblue).
//
// Ids, colours and effects are unchanged, so anything that stored an id
// (favourites, schedules, saved designs, the generated card ids
// gen_<id>_fx_<n>) still resolves. The old names become hidden search
// aliases.
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/data/holiday_palettes.dart';
import 'package:nexgen_command/features/wled/library_hierarchy_models.dart';
import 'package:nexgen_command/features/wled/pattern_repository.dart';

/// The two cards in their new order: id, new name, old name, the aliases they
/// already carried (in order), 0xRRGGBB colours.
const _top = <(String, String, String, List<String>, List<int>)>[
  (
    'xmas_redgreenyellow',
    'Retro Bulbs',
    'Red, Green & Yellow',
    ['holiday', 'gold', 'tri-color', 'tricolor'],
    [0xFF0000, 0x00FF00, 0xFFDF00],
  ),
  (
    'xmas_redgreenblue',
    'Toy Workshop',
    'Red, Green & Blue',
    ['holiday', 'tri-color', 'tricolor'],
    [0xFF0000, 0x00FF00, 0x0084FF],
  ),
];

/// The other twenty-two, in the order build 136 shipped them.
const _rest = [
  'xmas_classic',
  'xmas_candycane',
  'xmas_grinch',
  'xmas_frosty',
  'xmas_santa',
  'xmas_nutcracker',
  'xmas_winterwonderland',
  'xmas_northpole',
  'xmas_goldbells',
  'xmas_silvertinsel',
  'xmas_rudolph',
  'xmas_snowflake',
  'xmas_frozenlake',
  'xmas_redgold',
  'xmas_evergreengold',
  'xmas_wintersunset',
  'xmas_sugarplum',
  'xmas_gingerbread',
  'xmas_silentnight',
  'xmas_mistletoe',
  'xmas_starofbethlehem',
  'xmas_icefire',
];

void main() {
  final christmas = HolidayPalettes.christmas;
  final wantOrder = [for (final t in _top) t.$1, ..._rest];
  NamedPalette paletteOf(String id) => christmas.firstWhere((p) => p.id == id);

  test('the two cards are first, with their new names', () {
    for (var i = 0; i < _top.length; i++) {
      expect(christmas[i].id, _top[i].$1, reason: 'position $i');
      expect(christmas[i].name, _top[i].$2, reason: _top[i].$1);
    }
  });

  test('still twenty-four cards; the other twenty-two keep their order', () {
    expect(christmas, hasLength(24));
    expect(christmas.map((p) => p.id).toList(), wantOrder);
  });

  test('ids are unique', () {
    final ids = christmas.map((p) => p.id).toList();
    expect(ids.toSet(), hasLength(ids.length));
  });

  test('sortOrder is the list index: 0 and 1 for the two, then 2 to 23',
      () async {
    final nodes = {
      for (final n in HolidayPalettes.getAllHolidayPaletteNodes())
        if (n.parentId == HolidayFolderIds.christmas) n.id: n,
    };
    expect(nodes, hasLength(24));
    expect(nodes['xmas_redgreenyellow']!.sortOrder, 0);
    expect(nodes['xmas_redgreenblue']!.sortOrder, 1);
    for (var i = 0; i < wantOrder.length; i++) {
      expect(nodes[wantOrder[i]]!.sortOrder, i, reason: wantOrder[i]);
    }
    // The node the app reads carries the same value.
    final repo = PatternRepository();
    expect((await repo.getNodeById('xmas_redgreenyellow'))!.sortOrder, 0);
    expect((await repo.getNodeById('xmas_redgreenblue'))!.sortOrder, 1);
  });

  test('Explore lists the Christmas folder in that order', () async {
    final kids =
        await PatternRepository().getChildNodes(HolidayFolderIds.christmas);
    expect(kids.map((n) => n.id).toList(), wantOrder);
    expect(kids.take(2).map((n) => n.name).toList(),
        ['Retro Bulbs', 'Toy Workshop']);
  });

  test('ids, colours and effects did not change', () {
    for (final (id, _, _, _, rgb) in _top) {
      final p = paletteOf(id);
      expect([for (final c in p.colors) c.toARGB32() & 0xFFFFFF], rgb,
          reason: id);
      expect(p.suggestedEffects, [12, 43, 0], reason: '$id: Fade, Rain, Solid');
      expect(p.defaultSpeed, isNull, reason: id);
      expect(p.defaultIntensity, isNull, reason: id);
    }
  });

  test('generated designs keep their ids and show the new name', () async {
    final repo = PatternRepository();
    for (final (id, name, _, _, _) in _top) {
      final items =
          await repo.generatePatternsForNode((await repo.getNodeById(id))!);
      final solid = items.where((i) => i.id == 'gen_${id}_fx_0');
      expect(solid, hasLength(1), reason: id);
      expect(solid.single.name, 'Classic $name', reason: id);
    }
  });

  test('the old names are hidden aliases; the existing aliases stay', () async {
    final repo = PatternRepository();
    for (final (id, _, old, aliases, _) in _top) {
      expect(paletteOf(id).searchAliases, [old, ...aliases], reason: id);
      final n = (await repo.getNodeById(id))!;
      expect(n.metadata?['searchAliases'], [old, ...aliases], reason: id);
      expect(n.name, isNot(contains(old)), reason: id);
      expect(n.description ?? '', isNot(contains(old)), reason: id);
    }
  });

  group('search', () {
    test('each card is the first result for its new name', () async {
      final repo = PatternRepository();
      for (final (id, name, _, _, _) in _top) {
        expect((await repo.searchLibrary(name)).palettes.first.id, id,
            reason: name);
      }
    });

    // PatternRepository.searchLibrary shows only the first ten palettes:
    // exact name, then names that start with the query, then alphabetical.
    // The old names' words match dozens of palettes that sort before "Retro
    // Bulbs" and "Toy Workshop", so typing an old name does NOT put the card
    // in the ten shown. That ranking is the parked search item, not this
    // change's. What is pinned here: the REAL search function matches the
    // card's own metadata for its old name. A probe copy keeps the card's
    // metadata but takes a name and description that match nothing and sort
    // first ('0' sorts before every catalog name; the lowest start with '1'),
    // so the ten-result cut cannot hide it. The control copy drops
    // searchAliases and must not match: the alias alone carries the old name.
    test('searchLibrary matches each card\'s old name through its alias',
        () async {
      final repo = PatternRepository();
      for (final (id, _, old, _, _) in _top) {
        final n = (await repo.getNodeById(id))!;
        final probe =
            n.copyWith(id: 'probe_$id', name: '0 probe', description: '');
        final control = probe.copyWith(
          id: 'control_$id',
          metadata: Map<String, dynamic>.from(n.metadata!)
            ..remove('searchAliases'),
        );
        final shown = (await repo.searchLibrary(old,
                extraNodes: [probe, control]))
            .palettes
            .map((p) => p.id)
            .toList();
        expect(shown, contains('probe_$id'), reason: old);
        expect(shown, isNot(contains('control_$id')), reason: old);
      }
    });
  });
}
