// Explore → Game Day Fan Zone → Local Schools (added 2026-11-29).
//
// Two cards, names and colours only. Tapping one opens the same tuner a
// Game Day team card opens, with its colours loaded through the same
// colour function; nothing about the card reaches live scores or the Game
// Day team picker.
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/data/local_schools.dart';
import 'package:nexgen_command/data/ncaa_conferences.dart';
import 'package:nexgen_command/features/game_day/team_picker_folders.dart';
import 'package:nexgen_command/features/sports_alerts/models/sport_type.dart';
import 'package:nexgen_command/features/wled/library_hierarchy_models.dart';
import 'package:nexgen_command/features/wled/pattern_repository.dart';
import 'package:nexgen_command/features/wled/selector_payload.dart';
import 'package:nexgen_command/features/wled/sports_library_builder.dart';
import 'package:nexgen_command/features/wled/wled_payload_utils.dart';

/// The owner's values, as `col` entries (RGBW, W = 0).
const _expected = <String, List<List<int>>>{
  'Blue Springs South': [
    [0x00, 0xB8, 0xFF, 0], // electric blue #00B8FF
    [0x00, 0x28, 0xC8, 0], // royal blue #0028C8
  ],
  'William Bryant Elementary': [
    [0xBE, 0x00, 0x00, 0], // maroon #BE0000
    [0xBE, 0xC3, 0xD2, 0], // grey/silver #BEC3D2
  ],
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

  test('it holds exactly the two school cards, in order', () async {
    final cards = await repo.getChildNodes(kLocalSchoolsFolderId);
    expect(cards.map((n) => n.name).toList(),
        ['Blue Springs South', 'William Bryant Elementary']);
    expect(cards, hasLength(kLocalSchools.length),
        reason: 'the folder is built from the one const');
    for (final n in cards) {
      expect(n.isPalette, isTrue, reason: n.name);
      expect(await repo.getNodeById(n.id), n, reason: 'reachable by id');
    }
  });

  test('each card\'s colours are exactly the owner\'s values', () async {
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

  test('a two-colour school card fills the third slot as an NCAA two-colour '
      'card does: sent as off', () async {
    final ncaa = NcaaConferences.getAllSchoolNodes().first;
    expect(ncaa.themeColors, hasLength(2), reason: 'sanity: NCAA cards are 2');
    final ncaaCol = _wireCol(ncaa);
    expect(ncaaCol, hasLength(3));
    expect(ncaaCol[2], [0, 0, 0, 0]);

    for (final n in await repo.getChildNodes(kLocalSchoolsFolderId)) {
      expect(_wireCol(n), [..._expected[n.name]!, [0, 0, 0, 0]], reason: n.name);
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

  test('the Game Day team picker and its team resolver never see them', () {
    expect(GameDayTeamFolders.node(kLocalSchoolsFolderId), isNull);
    for (final s in kLocalSchools) {
      for (final sport in SportType.values) {
        expect(
            SportsLibraryBuilder.resolveTeamNodeId(teamName: s.name, sport: sport),
            isNull,
            reason: '${s.name} / $sport');
      }
    }
  });
}
