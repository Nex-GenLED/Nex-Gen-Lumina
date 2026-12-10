// The ten Christmas palettes added 2026-11-29 (owner's list), pinned.
//
// Explore → Holidays → Christmas lists HolidayPalettes.christmas in order.
// Since build 137 the two three-colour cards (christmas_colorways_test.dart)
// come first; the twelve that shipped before follow, unchanged, then the ten
// new ones. "Winter Sunset" is the reserve that replaced the planned "Northern
// Lights", which Nature & Outdoors and Seasonal Vibes already use.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/data/holiday_palettes.dart';
import 'package:nexgen_command/features/wled/library_hierarchy_models.dart';
import 'package:nexgen_command/features/wled/pattern_repository.dart';
import 'package:nexgen_command/features/wled/selector_payload.dart';

/// The twelve entries that shipped before this change, in order.
const _original = [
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
];

/// The ten added, in order: id, name, 0xRRGGBB colours.
const _added = <(String, String, List<int>)>[
  ('xmas_frozenlake', 'Frozen Lake', [0x0050FF, 0x00C8FF, 0xFFFFFF]),
  ('xmas_redgold', 'Red & Gold', [0xFF0000, 0xFFA800]),
  ('xmas_evergreengold', 'Evergreen & Gold', [0x00E600, 0xFFA800]),
  ('xmas_wintersunset', 'Winter Sunset', [0xFFA100, 0xFF00B8, 0xB400FF]),
  ('xmas_sugarplum', 'Sugar Plum', [0xCC00FF, 0xFF00B8]),
  ('xmas_gingerbread', 'Gingerbread', [0xFF8000, 0xFFA800, 0xFFE1B0]),
  ('xmas_silentnight', 'Silent Night', [0x0014C8, 0x9600FF, 0xC8D2FF]),
  ('xmas_mistletoe', 'Mistletoe', [0x00E600, 0xFF00B8]),
  ('xmas_starofbethlehem', 'Star of Bethlehem', [0x0028FF, 0xFFA800]),
  ('xmas_icefire', 'Ice Fire', [0xFF0000, 0x00D2FF]),
];

/// The two three-colour cards added 2026-12-07 and moved to the top of the
/// folder for build 137. They are pinned in christmas_colorways_test.dart and
/// christmas_order_137_test.dart; they are named here only so the two order
/// checks below still describe the whole folder.
const _later = ['xmas_redgreenyellow', 'xmas_redgreenblue'];

int _rgb(Color c) => c.toARGB32() & 0xFFFFFF;

void main() {
  final christmas = HolidayPalettes.christmas;
  final byId = {for (final p in christmas) p.id: p};
  // Looked up inside each test, so a missing id fails that test, not the load.
  List<NamedPalette> addedPalettes() => [for (final a in _added) byId[a.$1]!];

  test('exactly ten new entries, after the original twelve, in order', () {
    expect(christmas.map((p) => p.id).toList(),
        [..._later, ..._original, for (final a in _added) a.$1]);
    final newIds = christmas.map((p) => p.id).toSet()
      ..removeAll(_original)
      ..removeAll(_later);
    expect(newIds, hasLength(10));
  });

  test('names and colours are exactly the owner\'s list', () {
    for (var i = 0; i < _added.length; i++) {
      final (id, name, rgb) = _added[i];
      final p = addedPalettes()[i];
      expect(p.name, name, reason: id);
      expect(p.colors.map(_rgb).toList(), rgb, reason: id);
    }
  });

  test('each new entry has two or three colours, none black, all opaque', () {
    for (final p in addedPalettes()) {
      expect(p.colors.length, inInclusiveRange(2, 3), reason: p.id);
      for (final c in p.colors) {
        expect(_rgb(c), isNot(0x000000), reason: '${p.id}: black is "off"');
        expect(c.toARGB32() >> 24, 0xFF, reason: p.id);
      }
    }
  });

  test('on the wire every new colour is RGB with W = 0', () {
    for (final p in addedPalettes()) {
      final cols = selectorPaletteCols(
          [for (final c in p.colors) c.toARGB32()],
          teamColors: false);
      expect(cols, hasLength(p.colors.length), reason: p.id);
      for (var i = 0; i < cols.length; i++) {
        final rgb = _rgb(p.colors[i]);
        expect(cols[i], [(rgb >> 16) & 0xFF, (rgb >> 8) & 0xFF, rgb & 0xFF, 0],
            reason: p.id);
      }
    }
  });

  test('names are unique across the whole Christmas set', () {
    final names = christmas.map((p) => p.name.toLowerCase()).toList();
    expect(names.toSet(), hasLength(names.length));
  });

  test('no two Christmas entries share a colour set', () {
    final sets = [
      for (final p in christmas) (p.colors.map(_rgb).toList()..sort()).join(',')
    ];
    expect(sets.toSet(), hasLength(sets.length));
  });

  test('the new names are used by no other card in the library', () async {
    final repo = PatternRepository();
    final mine = {for (final a in _added) a.$1};
    final others = <String>{};
    Future<void> visit(String? parent) async {
      for (final n in await repo.getChildNodes(parent)) {
        if (!mine.contains(n.id)) others.add(n.name.toLowerCase());
        await visit(n.id);
      }
    }

    await visit(null);
    expect(others, isNotEmpty, reason: 'sanity: the walk ran');
    for (final a in _added) {
      expect(others, isNot(contains(a.$2.toLowerCase())), reason: a.$2);
    }
  });

  test('same shape as the existing entries: effects they already use, no '
      'speed or intensity override', () {
    final existingEffects = {
      for (final id in _original) ...?byId[id]!.suggestedEffects,
    };
    for (final p in addedPalettes()) {
      expect(p.suggestedEffects, isNotNull, reason: p.id);
      expect(p.suggestedEffects!.last, 0, reason: '${p.id}: ends on Solid');
      expect(existingEffects, containsAll(p.suggestedEffects!), reason: p.id);
      expect(p.defaultSpeed, isNull, reason: p.id);
      expect(p.defaultIntensity, isNull, reason: p.id);
      expect(p.description, isNotEmpty, reason: p.id);
    }
  });

  test('Explore lists them in the Christmas folder after the original twelve',
      () async {
    final kids = await PatternRepository().getChildNodes(HolidayFolderIds.christmas);
    expect(kids.map((n) => n.id).toList(),
        [..._later, ..._original, for (final a in _added) a.$1]);
    for (final n in kids.where((k) => !_original.contains(k.id))) {
      expect(n.nodeType, LibraryNodeType.palette, reason: n.id);
      expect(n.isPalette, isTrue, reason: n.id);
      expect(n.teamColors, isFalse, reason: n.id);
    }
  });
}
