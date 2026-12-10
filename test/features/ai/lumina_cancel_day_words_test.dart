// 137 (feat/137-ai-safety) patch 5: a cancel request understands "tonight"
// and "tomorrow". At build-136 the delete gate needed a schedule noun, and
// "\bnight\b" does not match "tonight", so "cancel tonight" skipped the
// delete path (the Smart prompt that carries the delete schema) and fell
// through to the lighting tiers.
//
// The "(red at build-136)" tests reproduce the problem at the tag; the GUARD
// tests pass before and after.

import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/features/ai/entry_delete_intent.dart';

import '../../helpers/lumina_stop_ref.dart';

void main() {
  setUp(closeConsentGate);
  tearDown(resetConsentGate);

  group('137 patch 5 — cancel understands tonight and tomorrow', () {
    test('"tonight", "today" and "tomorrow" name the day to cancel '
        '(red at build-136)', () {
      final missed = [
        for (final p in const [
          'cancel tonight',
          'Cancel tonight please',
          'cancel tomorrow',
          "cancel tonight's lights",
          "delete tomorrow's lights",
          'clear tomorrow',
          'remove today',
          'undo tonight',
        ])
          if (!isEntryDeleteRequest(p)) p,
      ];
      expect(missed, isEmpty);
    });

    test('GUARD: a day word without a delete verb is still a lighting '
        'command', () {
      for (final p in const [
        'warm white tonight',
        'red and green tomorrow',
        'turn off the lights tonight',
        'chiefs colors tomorrow',
        'make it brighter today',
      ]) {
        expect(isEntryDeleteRequest(p), isFalse, reason: p);
      }
    });

    test('"cancel tonight" / "cancel tomorrow" reach the delete path '
        '(red at build-136)', () async {
      const prompts = [
        'cancel tonight',
        'cancel tomorrow',
        "delete tomorrow's lights",
        'can you cancel tonight?',
      ];
      final got = {for (final p in prompts) p: await brainOutcome(p)};
      expect(got, {for (final p in prompts) p: kStopDeletePreTier});
    });

    test('GUARD: "cancel tomorrow night" still does', () async {
      expect(await brainOutcome('cancel tomorrow night'), kStopDeletePreTier);
    });

    // Review of 6dbce81a: with a day word as the delete object, a lighting
    // edit that uses "remove" / "clear" / "take off" and names a day became
    // a delete request.
    test('review: a lighting edit with a day word is not a cancel '
        '(red at 6dbce81a)', () {
      final caught = [
        for (final p in const [
          'remove the red tonight',
          'take off the green tomorrow',
          'clear the blue today',
          'remove the twinkle tonight',
        ])
          if (isEntryDeleteRequest(p)) p,
      ];
      expect(caught, isEmpty);
    });

    test('GUARD: cancel / delete with a day word anywhere is still a cancel',
        () {
      for (final p in const [
        'cancel the lights tonight',
        'delete the lights for tomorrow',
        "cancel tonight's red and green",
        'please cancel what is on tonight',
        'take off tonight',
      ]) {
        expect(isEntryDeleteRequest(p), isTrue, reason: p);
      }
    });
  });
}
