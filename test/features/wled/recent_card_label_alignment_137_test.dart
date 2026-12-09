// Build 137, item 2: Explore > Recent Patterns cards line up from card to
// card.
//
// At the default size a card's name and effect are one line each (120 x 66,
// pinned by recent_patterns_compact_test). With Larger Text (past 1.3x) the
// name and the effect may each take two lines; every card now keeps two
// lines' room for each, so a one-line name starts on the same line as a
// two-line name on the next card. At build 136 both were bottom-anchored, so
// their first lines differed.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/features/autopilot/learning_providers.dart';
import 'package:nexgen_command/features/wled/pattern_library_browser.dart';
import 'package:nexgen_command/models/usage_analytics_models.dart';

import '../../helpers/text_scale_harness.dart';

PatternUsageEvent _event(String id, String name, int fx) => PatternUsageEvent(
      id: id,
      createdAt: DateTime.now().subtract(const Duration(minutes: 3)),
      source: 'explore',
      patternName: name,
      effectId: fx,
      colorNames: const ['blue', 'white'],
      speed: 60,
      intensity: 128,
      wledPayload: {
        'on': true,
        'seg': [
          {
            'fx': fx,
            'sx': 60,
            'ix': 128,
            'col': const [
              [0, 70, 255, 0],
              [255, 255, 255, 0],
            ],
          }
        ],
      },
    );

/// Short, long, forced two-line and the longest Christmas name, on a still
/// effect, a short and a long moving effect.
final _events = [
  _event('e1', 'Snowman', 12), // Fade
  _event('e2', 'Red, Green & Yellow', 0), // Solid
  _event('e3', 'Christmas Eve Candle Glow Twinkle Cascade', 14),
  _event('e4', 'Forced\nTwo Line', 52), // Running Dual
  _event('e5', 'Ice Fire', 52),
];

final List<TextScaleProfile> _cells = [
  for (final w in const [320.0, 375.0, 430.0])
    for (final s in const [1.0, 1.3, 1.75, 2.0])
      TextScaleProfile(
        textScale: s,
        boldText: false,
        screenSize: Size(w, 800),
        devicePixelRatio: 2.0,
        safeArea: EdgeInsets.zero,
      ),
  for (final s in const [1.75, 2.0])
    TextScaleProfile(
      textScale: s,
      boldText: true,
      screenSize: const Size(375, 800),
      devicePixelRatio: 2.0,
      safeArea: EdgeInsets.zero,
    ),
];

final _cards = find.byWidgetPredicate(
    (w) => w.runtimeType.toString() == '_RecentPatternCard');

void main() {
  for (final cell in _cells) {
    final label = '${cell.screenSize.width.toInt()} pt @ ${cell.textScale}x'
        '${cell.boldText ? ' bold' : ''}';
    final large = cell.textScale > 1.3;

    testWidgets('$label: every card puts its name and its effect on the same '
        'lines', (tester) async {
      final report = await pumpAtTextScale(
        tester,
        ProviderScope(
          overrides: [
            recentUsageProvider
                .overrideWith((ref, limit) => Stream.value(_events)),
          ],
          child: SizedBox(
            width: cell.screenSize.width - 32,
            child: const RecentPatternsSection(),
          ),
        ),
        profile: cell,
        allowEllipsis: [
          find.byKey(const ValueKey('recent-card-name')),
          // Up to 1.3x the effect is one line (build 136 behaviour, not an
          // alignment matter): at exactly 1.3x "Theater Rainbow" is cut.
          if (!large) find.byKey(const ValueKey('recent-card-effect')),
        ],
      );
      expect(report.isClean, isTrue, reason: report.describe());
      expect(_cards, findsNWidgets(_events.length));

      final cards = _cards.evaluate().toList();
      Rect rectIn(int i, String key) => tester.getRect(find.descendant(
          of: find.byWidget(cards[i].widget), matching: find.byKey(ValueKey(key))));
      final first = tester.getRect(find.byWidget(cards.first.widget));
      final firstName = rectIn(0, 'recent-card-name');
      final firstEffect = rectIn(0, 'recent-card-effect');
      for (var i = 0; i < cards.length; i++) {
        final card = tester.getRect(find.byWidget(cards[i].widget));
        final name = rectIn(i, 'recent-card-name');
        final effect = rectIn(i, 'recent-card-effect');
        expect(card.height, moreOrLessEquals(first.height, epsilon: 0.01),
            reason: 'card $i is as tall as every other');
        expect(name.top - card.top,
            moreOrLessEquals(firstName.top - first.top, epsilon: 0.01),
            reason: 'the name on card $i starts on the same line');
        expect(name.left - card.left,
            moreOrLessEquals(firstName.left - first.left, epsilon: 0.01));
        expect(effect.top - card.top,
            moreOrLessEquals(firstEffect.top - first.top, epsilon: 0.01),
            reason: 'the effect on card $i starts on the same line');
        if (large) {
          // At the default size the motion icon gives way before a long
          // effect name is cut, so that card's effect starts 16 pt further
          // left (by design: recent_patterns_compact_test).
          expect(effect.left - card.left,
              moreOrLessEquals(firstEffect.left - first.left, epsilon: 0.01));
        }
      }
      if (cell.textScale == 1.0) {
        expect(first.size, const Size(120, 66),
            reason: 'the default-size card is unchanged');
      }
    });
  }
}
