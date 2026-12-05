// Store hygiene (App Review 5.2, 2026-12-05): no palette, folder, preset or
// event label the app ships may name a film studio, franchise, character,
// toy brand or a third-party event / tournament mark. Checked: display names,
// descriptions, subtitles, search keywords, search aliases and tag values.
//
// Deliberately NOT checked (each one is an identity, not displayed text):
//   * node / palette ids (e.g. 'disney_mickey', 'golf_masters', 'xmas_grinch'):
//     favorites, schedules and saved designs refer to them; never shown.
//   * GradientPattern.legacyNames ('Christmas - The Grinch'): presets have no
//     id, so voice "Pattern: <name>" and smart suggestions find a renamed
//     preset by its old name. Never shown.
//   * team names and the league tokens in team metadata ('FIFA World Cup'):
//     team names stay as they are, and the league token is how Game Day and
//     the library match a team to its folder. The folder shows
//     'International Soccer'.
// The term list lives only in this file.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/data/golf_themes.dart';
import 'package:nexgen_command/data/movies_superheroes_palettes.dart';
import 'package:nexgen_command/features/sports_alerts/models/sport_type.dart';
import 'package:nexgen_command/features/wled/library_hierarchy_models.dart';
import 'package:nexgen_command/features/wled/pattern_providers.dart';
import 'package:nexgen_command/features/wled/pattern_repository.dart';

/// Terms found in the store-hygiene audit (studios, franchises, characters,
/// toy brands, event and trophy marks). Matched case-insensitively on word
/// boundaries, so generic words that merely contain one ("Frozen Lake",
/// "author") do not trip it.
const List<String> _kBannedTerms = [
  // Studios and franchises
  'disney', 'pixar', 'marvel', 'dreamworks', 'lucasfilm', 'dc comics',
  'star wars', 'harry potter', 'wizarding world', 'nintendo', 'pokemon',
  'pokémon',
  // Characters, places and items from those franchises
  'mickey', 'minnie', 'cinderella', 'moana', 'lion king', 'little mermaid',
  'rapunzel', 'aladdin', 'sleeping beauty', 'elsa', 'olaf',
  'spider-man', 'spiderman', 'iron man', 'captain america', 'hulk', 'thor',
  'black panther', 'scarlet witch', 'loki', 'doctor strange', 'avengers',
  'guardians of the galaxy', 'guardians of galaxy', 'asgard', 'vibranium',
  'darth vader', 'vader', 'jedi', 'sith', 'yoda', 'mandalorian', 'beskar',
  'grogu', 'r2-d2', 'c-3po', 'mace windu', 'lightsaber',
  'batman', 'superman', 'wonder woman', 'aquaman', 'the flash',
  'green lantern', 'joker', 'harley quinn', 'justice league', 'dark knight',
  'man of steel', 'toy story', 'buzz lightyear', 'nemo', 'incredibles',
  'monsters inc', 'lightning mcqueen', 'wall-e', 'ratatouille', 'shrek',
  'toothless', 'kung fu panda', 'boss baby', 'megamind',
  'hogwarts', 'gryffindor', 'slytherin', 'ravenclaw', 'hufflepuff',
  'deathly hallows', 'patronus', 'dementor', 'quidditch', 'snitch', 'fawkes',
  'mario', 'luigi', 'zelda', 'hyrule', 'pikachu', 'pokeball', 'kirby',
  'metroid', 'samus', 'yoshi', 'donkey kong', 'splatoon',
  'grinch', 'rudolph', 'frosty the snowman',
  // Toy and product brands
  'barbie', 'minecraft', 'lego', 'hello kitty', 'hot wheels',
  // Event, tournament and trophy marks
  'fifa', 'world cup', 'super bowl', 'march madness', 'final four',
  'olympic', 'olympics', 'kentucky derby', 'stanley cup', 'world series',
  'masters', 'ryder', 'ryder cup', 'pga', 'usga', 'us open', 'u.s. open',
  'the open championship', 'british open', 'claret jug', 'wanamaker', 'green jacket', 'amen corner', 'augusta national', 'heisman',
  'wimbledon', 'daytona 500', 'indy 500',
];

final RegExp _kBanned = RegExp(
  r'(?<![A-Za-z0-9])(' +
      _kBannedTerms.map(RegExp.escape).join('|') +
      r')(?![A-Za-z0-9])',
  caseSensitive: false,
);

/// Every banned term found in [text].
List<String> bannedTermsIn(String text) =>
    _kBanned.allMatches(text).map((m) => m.group(1)!).toList();

/// Displayed or searchable text of one library node.
Iterable<String> _nodeTexts(LibraryNode n) sync* {
  yield n.name;
  if (n.description != null) yield n.description!;
  final meta = n.metadata ?? const <String, dynamic>{};
  for (final key in const ['keywords', 'searchAliases', 'theme', 'tags']) {
    final v = meta[key];
    if (v is String) yield v;
    if (v is Iterable) yield* v.whereType<String>();
  }
}

Future<List<LibraryNode>> _walk(PatternRepository repo) async {
  final out = <LibraryNode>[];
  final seen = <String>{};
  Future<void> visit(String? parentId) async {
    for (final n in await repo.getChildNodes(parentId)) {
      if (!seen.add(n.id)) continue;
      out.add(n);
      await visit(n.id);
    }
  }

  await visit(null);
  return out;
}

void main() {
  test('the matcher flags marks and leaves generic words alone', () {
    expect(bannedTermsIn('Mickey Mouse'), ['Mickey']);
    expect(bannedTermsIn('FIFA World Cup'), ['FIFA', 'World Cup']);
    expect(bannedTermsIn('Dark side saber, Jedi blue'), ['Jedi']);
    expect(bannedTermsIn('Frozen Lake'), isEmpty);
    expect(bannedTermsIn('Snowman'), isEmpty);
    expect(bannedTermsIn('Lantern Glow'), isEmpty);
    expect(bannedTermsIn('author of the thorough flashlight'), isEmpty);
  });

  test('no library node (hidden Movies category included) names a mark',
      () async {
    final nodes = [
      ...await _walk(PatternRepository(moviesVisible: true)),
      ...MoviesSuperheroesPalettes.getAllFranchiseFolders(),
      ...MoviesSuperheroesPalettes.getAllMoviesPaletteNodes(),
    ];
    expect(nodes.length, greaterThan(500), reason: 'the walk reached the catalog');
    expect(nodes.where((n) => n.id == 'disney_mickey'), isNotEmpty,
        reason: 'the hidden Movies palettes are in the walk');
    expect(nodes.where((n) => n.id == 'golf_masters_classic'), isNotEmpty,
        reason: 'the golf themes are in the walk');

    final hits = <String>[];
    for (final n in nodes) {
      if (n.teamColors) continue; // team names stay as they are
      for (final t in _nodeTexts(n)) {
        final found = bannedTermsIn(t);
        if (found.isNotEmpty) hits.add('${n.id}: "$t" -> $found');
      }
    }
    expect(hits, isEmpty, reason: hits.join('\n'));
  });

  test('golf themes: names, descriptions and keywords', () {
    final hits = <String>[];
    for (final g in GolfThemesDatabase.allThemes) {
      for (final t in [g.name, g.description ?? '', ...g.keywords]) {
        final found = bannedTermsIn(t);
        if (found.isNotEmpty) hits.add('${g.id}: "$t" -> $found');
      }
    }
    expect(hits, isEmpty, reason: hits.join('\n'));
  });

  test('preset names and subtitles (legacyNames are identities, not checked)',
      () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final hits = <String>[];
    for (final p in c.read(publicPatternLibraryProvider).all) {
      for (final t in [p.name, p.subtitle ?? '']) {
        final found = bannedTermsIn(t);
        if (found.isNotEmpty) hits.add('${p.name}: "$t" -> $found');
      }
    }
    expect(hits, isEmpty, reason: hits.join('\n'));
  });

  test('sport and league labels shown for events', () {
    final hits = [
      for (final s in SportType.values)
        if (bannedTermsIn(s.displayName).isNotEmpty) '${s.name}: ${s.displayName}',
    ];
    expect(hits, isEmpty, reason: hits.join('\n'));
  });
}
