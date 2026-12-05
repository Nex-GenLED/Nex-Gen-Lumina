// Store window item 6, group 2: golf majors and trophies become descriptive
// names (App Review 5.2). Folder and palette ids are unchanged. Since the
// store-hygiene pass (2026-12-05) the hidden search keywords carry no event or
// trophy marks either ("masters", "ryder", "pga", "claret jug", "wanamaker",
// "green jacket", "amen corner" are gone); place names stay. "Augusta Golf" is
// the owner's decision for the former Masters folder (on the attorney list).

import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/features/wled/golf_library_builder.dart';
import 'package:nexgen_command/features/wled/pattern_repository.dart';

void main() {
  final nodes = GolfLibraryBuilder.buildFullGolfHierarchy();
  final shown = [for (final n in nodes) ...[n.name, n.description ?? '']].join(' | ');

  test('the folders carry the approved names', () {
    final folders = GolfLibraryBuilder.getGolfSubfolders().map((n) => n.name).toList();
    expect(folders, containsAll(const [
      'Augusta Golf', 'Team Match Play', 'National Championship',
      'Links Classic', 'Pro Championship',
    ]));
  });

  test('palettes carry the approved names', () {
    for (final name in const [
      'Clubhouse Green', 'Back Nine', 'Magnolia Drive', 'USA Red, White & Blue',
      'Europe Blue & Gold', 'Match Play Gold & Navy', 'Championship Classic',
      'Deep Rough', 'Sandhills', 'Links Trophy Silver', 'Navy & Gold Classic',
      'Silver Trophy', 'Fairway Glory',
    ]) {
      expect(nodes.map((n) => n.name), contains(name), reason: name);
    }
  });

  test('no tournament, trophy or venue mark is displayed', () {
    for (final old in const [
      'The Masters', 'Masters Green', 'Amen Corner', 'Magnolia Lane',
      'Ryder Cup', 'US Open', 'The Open', 'British Open', 'PGA', 'USGA',
      'Claret Jug', 'Wanamaker', 'Pinehurst', 'Augusta National', 'Team USA',
      'Team Europe',
    ]) {
      expect(shown, isNot(contains(old)), reason: old);
    }
  });

  test('event marks are no longer search keywords; generic ones find the themes', () async {
    for (final mark in const ['masters', 'ryder', 'pga', 'usga', 'wanamaker', 'claret']) {
      expect(GolfLibraryBuilder.searchGolfThemes(mark), isEmpty, reason: mark);
    }
    final r = await PatternRepository().searchLibrary('masters');
    expect(r.palettes.where((n) => n.id.startsWith('golf_')), isEmpty);
    expect(GolfLibraryBuilder.searchGolfThemes('clubhouse').map((n) => n.name),
        contains('Clubhouse Green'));
    expect(GolfLibraryBuilder.searchGolfThemes('match play').map((n) => n.name),
        contains('Match Play Gold & Navy'));
  });
}
