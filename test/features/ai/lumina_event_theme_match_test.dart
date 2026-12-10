// 137 (feat/137-ai-safety) patch 4: the event-theme matcher matches events,
// not words that merely start like one. At build-136 its partial rule took
// any shared four-letter start, in either direction, so "house" named the
// housewarming theme: "turn off the back of the house" turned every channel
// ON in the warm "Home Sweet Home" look.
//
// The "(red at build-136)" tests reproduce the problem at the tag; the GUARD
// tests pass before and after.

import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/features/wled/event_theme_library.dart';

import '../../helpers/lumina_stop_ref.dart';

String? _themeOf(String q) => EventThemeLibrary.matchQuery(q)?.theme.id;

void main() {
  setUp(closeConsentGate);
  tearDown(resetConsentGate);

  group('137 patch 4 — event themes match events, not look-alike words', () {
    test('words that merely start like an event match nothing '
        '(red at build-136)', () {
      const wasMatched = <String, String>{
        'turn off the back of the house': 'housewarming',
        'make the house red': 'housewarming',
        'show me blue and gold': 'babyshower',
        'blue gradient': 'graduation',
        'light up part of the roofline': 'party',
      };
      final matched = <String>[
        for (final q in wasMatched.keys)
          if (_themeOf(q) != null)
            '"$q" -> ${_themeOf(q)} (build-136: ${wasMatched[q]})',
      ];
      expect(matched, isEmpty);
    });

    test('a named event beats the catch-all "party" (red at build-136)', () {
      final got = {
        for (final q in const [
          'party lights for our housewarming',
          'house warming party',
        ])
          q: _themeOf(q),
      };
      expect(got, {
        'party lights for our housewarming': 'housewarming',
        'house warming party': 'housewarming',
      });
      final m =
          EventThemeLibrary.matchQuery('party lights for our housewarming')!;
      expect(m.context, EventContext.party);
      expect(m.pattern.name, 'New Beginnings');
    });

    test('GUARD: real event requests still match', () {
      final m = EventThemeLibrary.matchQuery('housewarming party lights')!;
      expect(m.theme.id, 'housewarming');
      expect(m.context, EventContext.party);
      expect(m.pattern.name, 'New Beginnings');
      expect(EventThemeLibrary.matchQuery('housewarming')!.pattern.name,
          'Home Sweet Home');
      const cases = <String, String>{
        'lights for our house warming': 'housewarming',
        'new home': 'housewarming',
        'weddings': 'wedding',
        'wedding lights': 'wedding',
        'bridal shower': 'wedding',
        'baby shower party': 'babyshower',
        'birthday party': 'birthday',
        'birthdays': 'birthday',
        'bday lights': 'birthday',
        'graduation lights': 'graduation',
        'grad party': 'graduation',
        'anniversaries': 'anniversary',
        'retirement party': 'retirement',
        'holiday lights': 'holiday',
        'party': 'party',
        'celebrate': 'party',
      };
      cases.forEach((q, id) => expect(_themeOf(q), id, reason: q));
    });

    test('"turn off the back of the house" no longer lights the house in a '
        'housewarming look (red at build-136)', () async {
      final got = {
        for (final q in const [
          'turn off the back of the house',
          'make the house red',
        ])
          q: await brainOutcome(q),
      };
      expect(got, {
        'turn off the back of the house': kStopModelTier3,
        'make the house red': kStopModelTier3,
      });
    });

    test('GUARD: a housewarming request still gets the housewarming look',
        () async {
      expect(await brainOutcome('housewarming party lights'),
          startsWith('reply: Fresh White & Gold - here we go!'));
    });

    // Review of 6dbce81a: two adjacent words that spell a keyword counted
    // as that keyword, so "house" + "warm" spelled the short keyword
    // "housewarm" and "new" + "home" spelled "newhome". Only the event's own
    // name split in two ("house warming", "baby shower") counts now.
    test('review: "house warm" and "new home" inside an ordinary request do '
        'not name a housewarming (red at 6dbce81a)', () {
      final matched = <String>[
        for (final q in const [
          'make the house warm white',
          'make my house warm white',
          'keep the house warm',
          'make my new home red',
          'light up our new home in blue',
        ])
          if (_themeOf(q) != null) '"$q" -> ${_themeOf(q)}',
      ];
      expect(matched, isEmpty);
    });

    test('review: "make the house warm white" no longer gets the housewarming '
        'look (red at 6dbce81a)', () async {
      final got = await brainOutcome('make the house warm white');
      expect(got, isNot(startsWith('reply: Warm Welcome Glow')));
      expect(got, isNot(contains('Home Sweet Home')));
    });

    test('GUARD: "new home" on its own is still a housewarming; "new home '
        'party" is the catch-all party, as at build-136', () {
      expect(_themeOf('new home'), 'housewarming');
      expect(_themeOf('new home party'), 'party');
    });
  });
}
