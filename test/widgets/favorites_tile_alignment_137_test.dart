// Build 137, item 2: Home > My Favorites tiles line up from tile to tile.
//
// Every tile keeps two lines' room for its name, with the first line at the
// top, so a one-line name starts where a two-line name on the next tile does
// and tiles side by side are the same height, at every width and text size.
// The add tile (and the loading / error row) takes the same height, in Edit
// mode too. At build 136 a wrapped name made its tile taller than its
// neighbour, and both names were centred, so their first lines differed.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/features/autopilot/learning_providers.dart';
import 'package:nexgen_command/models/usage_analytics_models.dart';
import 'package:nexgen_command/widgets/favorites_grid.dart';

import '../helpers/text_scale_harness.dart';

FavoritePattern _fav(String id, String name) => FavoritePattern(
      id: id,
      patternName: name,
      addedAt: DateTime(2026, 9, 1),
      patternData: const {'on': true},
    );

const _longName = 'Christmas Eve Candle Glow Twinkle Cascade Deluxe Edition';

final _whites = [_fav('w1', 'Warm White'), _fav('w2', 'Red, Green & Yellow')];

final List<TextScaleProfile> _cells = [
  for (final w in const [320.0, 375.0, 430.0])
    for (final s in const [1.0, 1.3, 2.0])
      TextScaleProfile(
        textScale: s,
        boldText: false,
        screenSize: Size(w, 1600),
        devicePixelRatio: 2.0,
        safeArea: EdgeInsets.zero,
      ),
  const TextScaleProfile(
    textScale: 2.0,
    boldText: true,
    screenSize: Size(375, 1600),
    devicePixelRatio: 2.0,
    safeArea: EdgeInsets.zero,
  ),
];

String _cellLabel(TextScaleProfile p) =>
    '${p.screenSize.width.toInt()} pt @ ${p.textScale}x'
    '${p.boldText ? ' bold' : ''}';

Future<TextScaleReport> _pump(
  WidgetTester tester,
  TextScaleProfile profile, {
  required List<FavoritePattern> favorites,
  bool editing = false,
}) {
  return pumpAtTextScale(
    tester,
    ProviderScope(
      overrides: [
        favoriteWhiteSlotsProvider.overrideWith((ref) => _whites),
        userFavoritePatternsProvider
            .overrideWith((ref) => Stream.value(favorites)),
      ],
      child: SizedBox(
        width: profile.screenSize.width,
        child: SingleChildScrollView(
          child: FavoritesGrid(initiallyEditing: editing),
        ),
      ),
    ),
    profile: profile,
    // Favourite names are customer data: two lines, then an ellipsis.
    allowEllipsis: [find.byKey(const ValueKey('favorite-tile-name'))],
  );
}

Finder _tile(String id) => find.byKey(ValueKey('favorite-tile-$id'));

Finder _nameIn(String id) => find.descendant(
    of: _tile(id), matching: find.byKey(const ValueKey('favorite-tile-name')));

/// The add tile's frame (the InkWell around the "+").
Finder get _addTile => find
    .ancestor(
        of: find.byKey(const ValueKey('favorites-add-tile')),
        matching: find.byType(InkWell))
    .first;

/// Every tile in [ids] is the same height, and its name starts the same
/// distance from the tile's top; returns that height.
double _expectTilesAligned(WidgetTester tester, List<String> ids,
    {required bool centred}) {
  final first = tester.getRect(_tile(ids.first));
  final firstName = tester.getRect(_nameIn(ids.first));
  for (final id in ids) {
    final tile = tester.getRect(_tile(id));
    final name = tester.getRect(_nameIn(id));
    expect(tile.height, moreOrLessEquals(first.height, epsilon: 0.01),
        reason: 'tile $id is as tall as tile ${ids.first}');
    expect(name.top - tile.top,
        moreOrLessEquals(firstName.top - first.top, epsilon: 0.01),
        reason: 'the name on tile $id starts at the same height');
    if (centred) {
      expect(name.center.dx - tile.center.dx,
          moreOrLessEquals(firstName.center.dx - first.center.dx,
              epsilon: 0.01),
          reason: 'the name on tile $id is centred like every other');
    } else {
      expect(name.left - tile.left,
          moreOrLessEquals(firstName.left - first.left, epsilon: 0.01),
          reason: 'the name on tile $id starts at the same x');
    }
  }
  expect(first.height, greaterThanOrEqualTo(52));
  return first.height;
}

void main() {
  for (final cell in _cells) {
    final label = _cellLabel(cell);

    testWidgets('$label: one-line and two-line names start at the same place '
        'on tiles of the same height', (tester) async {
      final report = await _pump(tester, cell,
          favorites: [_fav('f1', 'A'), _fav('f2', _longName)]);
      expect(report.isClean, isTrue, reason: report.describe());
      _expectTilesAligned(tester, ['w1', 'w2', 'f1', 'f2'], centred: true);
    });

    testWidgets('$label: a forced two-line name starts where a one-line name '
        'does, on tiles of the same height', (tester) async {
      final report = await _pump(tester, cell,
          favorites: [_fav('f1', 'Forced\nTwo Line'), _fav('f2', 'A')]);
      expect(report.isClean, isTrue, reason: report.describe());
      _expectTilesAligned(tester, ['w1', 'w2', 'f1', 'f2'], centred: true);
    });

    testWidgets('$label: the add tile is as tall as the tiles', (tester) async {
      final report =
          await _pump(tester, cell, favorites: [_fav('f1', _longName)]);
      expect(report.isClean, isTrue, reason: report.describe());
      final height =
          _expectTilesAligned(tester, ['w1', 'w2', 'f1'], centred: true);
      expect(tester.getSize(_addTile).height,
          moreOrLessEquals(height, epsilon: 0.01));
    });

    testWidgets('$label: in Edit mode every name starts at the same x and y, '
        'and the add tile matches', (tester) async {
      final report = await _pump(tester, cell,
          favorites: [_fav('f1', _longName)], editing: true);
      expect(report.isClean, isTrue, reason: report.describe());
      expect(find.byKey(const ValueKey('favorite-replace-f1')), findsOneWidget);
      final height =
          _expectTilesAligned(tester, ['w1', 'w2', 'f1'], centred: false);
      expect(tester.getSize(_addTile).height,
          moreOrLessEquals(height, epsilon: 0.01));
    });
  }
}
