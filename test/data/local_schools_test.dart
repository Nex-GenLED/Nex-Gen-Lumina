// Explore → Game Day Fan Zone → Local Schools (added 2026-11-29; 2 Color and
// 3 Color cards per school 2026-12-04).
//
// Names and colours only. Tapping a card opens the same tuner a Game Day team
// card opens, with its colours loaded through the same colour function;
// nothing about the card reaches live scores or the Game Day team picker.
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/data/local_schools.dart';
import 'package:nexgen_command/data/ncaa_conferences.dart';
import 'package:nexgen_command/features/game_day/team_picker_folders.dart';
import 'package:nexgen_command/features/sports_alerts/models/sport_type.dart';
import 'package:nexgen_command/features/wled/library_hierarchy_models.dart';
import 'package:nexgen_command/features/wled/pattern_repository.dart';
import 'package:nexgen_command/features/wled/selector_payload.dart';
import 'package:nexgen_command/features/wled/sports_library_builder.dart';
// Also re-exports kNglLightGammaConfig (wled_cfg_gamma.dart).
import 'package:nexgen_command/features/wled/wled_payload_utils.dart';

const _green = [0x00, 0xFF, 0x09, 0]; // #00FF09
const _royalBlue = [0x05, 0x52, 0xFF, 0]; // #0552FF
const _maroon = [0x7A, 0x00, 0x00, 0]; // #7A0000
const _silver = [0xB6, 0xB6, 0xB6, 0]; // #B6B6B6
const _white = [0xFF, 0xFF, 0xFF, 0]; // #FFFFFF

/// The values chosen for the lit result, as `col` entries (RGBW, W = 0), by
/// card name, in folder order.
const _expected = <String, List<List<int>>>{
  'Blue Springs South (2 Color)': [_green, _royalBlue],
  'Blue Springs South (3 Color)': [_green, _royalBlue, _white],
  'William Bryant Elementary (2 Color)': [_maroon, _silver],
  'William Bryant Elementary (3 Color)': [_maroon, _silver, _white],
};

/// Card ids, in folder order. Each 2 Color card keeps the id its school's one
/// card had before 2026-12-04, so saved favourites and recents still open it.
const _ids = [
  'local_school_blue_springs_south',
  'local_school_blue_springs_south_3_color',
  'local_school_william_bryant_elementary',
  'local_school_william_bryant_elementary_3_color',
];

/// What each card colour is, by school, in card order.
const _roles = <String, List<String>>{
  'Blue Springs South': ['green', 'royal blue', 'white'],
  'William Bryant Elementary': ['maroon', 'silver', 'white'],
};

/// What the tuner (ColorwayEffectSelectorPage._paletteColsRgbw) sends for a
/// card: the one colour function every Explore card, team or not, goes
/// through.
List<List<int>> _cardCols(LibraryNode n) => selectorPaletteCols(
      [for (final c in n.themeColors!) c.toARGB32()],
      teamColors: n.teamColors,
    );

List<dynamic> _wireCol(LibraryNode n) {
  final payload = buildSelectorPayload(
    SelectorState(effectId: 0, speed: 128, intensity: 128, colors: _cardCols(n)),
  );
  final seg = (normalizeWledPayload(payload)['seg'] as List).first as Map;
  return seg['col'] as List;
}

/// The fleet's colour gamma (`light.gc.col`, 2.8).
final double _gamma = (kNglLightGammaConfig['col'] as num).toDouble();

/// What the LEDs light for a sent `col` entry: 255*(v/255)^gamma per RGB
/// channel.
List<double> _lit(List<int> rgbw) =>
    [for (final v in rgbw.take(3)) 255 * math.pow(v / 255, _gamma).toDouble()];

/// Relative luminance of a lit RGB, on the same 0–255 scale.
double _luminance(List<double> lit) =>
    0.2126 * lit[0] + 0.7152 * lit[1] + 0.0722 * lit[2];

/// The colour's lit result in a card, by its role.
Map<String, List<double>> _litByRole(LibraryNode n) {
  final school = kLocalSchools.singleWhere((s) => s.id == n.id).school;
  final cols = _cardCols(n);
  return {
    for (var i = 0; i < cols.length; i++) _roles[school]![i]: _lit(cols[i]),
  };
}

/// How far a lit RGB is from neutral: its spread as a share of its peak.
double _tint(List<double> lit) =>
    (lit.reduce(math.max) - lit.reduce(math.min)) / lit.reduce(math.max);

void main() {
  final repo = PatternRepository();

  test('"Local Schools" is a folder under Game Day Fan Zone, listed last',
      () async {
    final kids = await repo.getChildNodes(LibraryCategoryIds.sports);
    final folder = kids.last;
    expect(folder.id, kLocalSchoolsFolderId);
    expect(folder.name, 'Local Schools');
    expect(folder.nodeType, LibraryNodeType.folder);
    expect(folder.parentId, LibraryCategoryIds.sports);
    expect(kids.where((n) => n.name == 'Local Schools'), hasLength(1));
    // Golf was last before; it keeps its place.
    expect(kids[kids.length - 2].id, LeagueFolderIds.golf);
  });

  test('it holds exactly the four school cards, in order, with stable ids',
      () async {
    final cards = await repo.getChildNodes(kLocalSchoolsFolderId);
    expect(cards.map((n) => n.name).toList(), _expected.keys.toList());
    expect(cards.map((n) => n.id).toList(), _ids);
    expect(cards, hasLength(kLocalSchools.length),
        reason: 'the folder is built from the one const');
    for (final n in cards) {
      expect(n.isPalette, isTrue, reason: n.name);
      expect(await repo.getNodeById(n.id), n, reason: 'reachable by id');
    }
  });

  test('each school has exactly two cards, 2 Color and 3 Color; the 3 Color '
      'card is the 2 Color card\'s colours with white third', () {
    expect(_roles.keys.toSet(), kLocalSchools.map((s) => s.school).toSet());
    for (final school in _roles.keys) {
      final cards = kLocalSchools.where((s) => s.school == school).toList();
      expect(cards, hasLength(2), reason: school);
      final two = cards.singleWhere((s) => s.colors.length == 2);
      final three = cards.singleWhere((s) => s.colors.length == 3);
      expect(two.name, '$school (2 Color)');
      expect(three.name, '$school (3 Color)');
      expect(three.colors.take(2), two.colors, reason: school);
      expect(three.colors[2].toARGB32(), 0xFFFFFFFF, reason: '$school: white');
      expect(three.id, '${two.id}_3_color', reason: school);
    }
  });

  test('each card\'s colours are exactly the chosen values', () async {
    for (final n in await repo.getChildNodes(kLocalSchoolsFolderId)) {
      expect(n.themeColors!.map((c) => c.toARGB32()).toList(),
          [for (final c in _expected[n.name]!) 0xFF000000 | c[0] << 16 | c[1] << 8 | c[2]],
          reason: n.name);
    }
  });

  test('loading a card yields its colours through the team cards\' colour '
      'function, unchanged on the wire', () async {
    for (final n in await repo.getChildNodes(kLocalSchoolsFolderId)) {
      expect(_cardCols(n), _expected[n.name], reason: n.name);
    }
  });

  test('a 2 Color card fills the third slot as an NCAA two-colour card does '
      '(sent as off); a 3 Color card sends white third', () async {
    final ncaa = NcaaConferences.getAllSchoolNodes().first;
    expect(ncaa.themeColors, hasLength(2), reason: 'sanity: NCAA cards are 2');
    final ncaaCol = _wireCol(ncaa);
    expect(ncaaCol, hasLength(3));
    expect(ncaaCol[2], [0, 0, 0, 0]);

    for (final n in await repo.getChildNodes(kLocalSchoolsFolderId)) {
      final expected = _expected[n.name]!;
      expect(_wireCol(n),
          expected.length == 2 ? [...expected, [0, 0, 0, 0]] : expected,
          reason: n.name);
    }
  });

  test('same card shape as an NCAA school card; no score, league, logo or '
      'mascot', () async {
    final ncaa = NcaaConferences.getAllSchoolNodes().first;
    for (final n in await repo.getChildNodes(kLocalSchoolsFolderId)) {
      expect(n.suggestedEffects, ncaa.suggestedEffects, reason: n.name);
      expect(n.defaultSpeed, ncaa.defaultSpeed, reason: n.name);
      expect(n.defaultIntensity, ncaa.defaultIntensity, reason: n.name);
      expect(n.imageUrl, isNull, reason: '${n.name}: no artwork');
      expect(n.description, isNull, reason: n.name);
      for (final key in const [
        'league', 'sport', 'espnTeamId', 'teamName', 'city', 'nickname',
        'school', 'mascot', 'logo', 'teamSlug', //
      ]) {
        expect(n.metadata?.containsKey(key), isNot(true), reason: '${n.name}: $key');
      }
      expect(n.id, isNot(startsWith('team_')),
          reason: 'the Game Day picker route reads a team_ id as a team slug');
    }
  });

  test('search finds both of a school\'s cards by its name, part of it, or '
      'its abbreviation', () async {
    const queries = {
      'William Bryant': 'William Bryant Elementary',
      'Bryant': 'William Bryant Elementary',
      'Blue Springs South': 'Blue Springs South',
      'BSS': 'Blue Springs South',
      'bss': 'Blue Springs South',
    };
    for (final MapEntry(key: q, value: school) in queries.entries) {
      final found = (await repo.searchLibrary(q)).palettes.map((n) => n.id);
      for (final s in kLocalSchools.where((s) => s.school == school)) {
        expect(found, contains(s.id), reason: '"$q" → ${s.name}');
      }
    }
  });

  test('the Game Day team picker and its team resolver never see them', () {
    expect(GameDayTeamFolders.node(kLocalSchoolsFolderId), isNull);
    for (final s in kLocalSchools) {
      for (final name in {s.name, s.school}) {
        for (final sport in SportType.values) {
          expect(
              SportsLibraryBuilder.resolveTeamNodeId(teamName: name, sport: sport),
              isNull,
              reason: '$name / $sport');
        }
      }
    }
  });

  // What the lights show. The values are sent as written; the controller's
  // colour gamma lights 255*(v/255)^2.8 per channel, so a low channel all but
  // vanishes and a mixed colour shifts hue. These pin the intent of each
  // value, not the value itself.
  group('lit result at the fleet\'s colour gamma', () {
    test('the gamma is 2.8', () => expect(_gamma, 2.8));

    test('each saturated colour lights in its own channel, off-hue channels '
        'near zero', () async {
      // role → dominant channel (0 R, 1 G, 2 B).
      const dominant = {'green': 1, 'royal blue': 2, 'maroon': 0};
      var checked = 0;
      for (final n in await repo.getChildNodes(kLocalSchoolsFolderId)) {
        for (final MapEntry(key: role, value: lit) in _litByRole(n).entries) {
          final d = dominant[role];
          if (d == null) continue;
          checked++;
          for (var ch = 0; ch < 3; ch++) {
            if (ch == d) continue;
            // Green: no red (lime) and next to no blue (teal). Royal blue: no
            // red (purple) and next to no green (cyan). Maroon: neither.
            expect(lit[ch], lessThanOrEqualTo(0.06 * lit[d]),
                reason: '${n.name} $role: channel $ch lights ${lit[ch]}');
          }
        }
      }
      expect(checked, 6, reason: 'green, royal blue and maroon on both cards');
    });

    test('green and royal blue light at full; maroon sends no green or blue',
        () async {
      for (final n in await repo.getChildNodes(kLocalSchoolsFolderId)) {
        final lit = _litByRole(n);
        if (lit.containsKey('green')) {
          expect(lit['green']![1], 255, reason: n.name);
          expect(lit['royal blue']![2], 255, reason: n.name);
        }
        if (lit.containsKey('maroon')) {
          final sent = _cardCols(n).first;
          expect([sent[1], sent[2]], [0, 0], reason: '${n.name}: maroon');
        }
      }
    });

    test('silver and white light neutral; silver at reduced brightness, '
        'maroon clearly dimmer than silver', () async {
      for (final n in await repo.getChildNodes(kLocalSchoolsFolderId)) {
        final lit = _litByRole(n);
        for (final role in const ['silver', 'white']) {
          if (!lit.containsKey(role)) continue;
          expect(_tint(lit[role]!), lessThanOrEqualTo(0.02),
              reason: '${n.name}: $role lights ${lit[role]}');
        }
        if (lit.containsKey('silver')) {
          final silver = lit['silver']!;
          final maroon = lit['maroon']!;
          expect(silver[0], lessThan(255 / 1.6),
              reason: '${n.name}: silver is a dimmed white');
          expect(maroon[0], lessThanOrEqualTo(silver[0] / 2),
              reason: '${n.name}: maroon red ${maroon[0]} vs silver ${silver[0]}');
          expect(_luminance(maroon), lessThanOrEqualTo(_luminance(silver) / 4),
              reason: '${n.name}: maroon luminance');
        }
      }
    });

    test('white lights clearly brighter than silver (at least 1.6 times)',
        () async {
      final wb3 = await repo.getNodeById(_ids[3]);
      final lit = _litByRole(wb3!);
      expect(_luminance(lit['white']!) / _luminance(lit['silver']!),
          greaterThanOrEqualTo(1.6));
    });
  });
}
