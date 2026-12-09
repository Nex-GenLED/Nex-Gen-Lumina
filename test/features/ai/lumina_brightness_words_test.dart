// 137 (feat/137-ai-safety) patch 2: "N%", "up" and "down" make a brightness
// command only in a brightness command. "set up a christmas schedule",
// "slow it down" and "show me 30% off sale colors" are not brightness changes.
//
// The "(red at build-136)" tests reproduce the problem at the tag; the GUARD
// tests pass before and after.

import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/features/ai/local_command_parser.dart';
import 'package:nexgen_command/features/ai/lumina_brain.dart';
import 'package:nexgen_command/features/ai/lumina_command.dart';

import '../../helpers/lumina_stop_ref.dart';

void main() {
  setUp(closeConsentGate);
  tearDown(resetConsentGate);

  group('137 patch 2 — "N%", "up" and "down" outside a brightness command', () {
    test('requests that are not a brightness change are not captured '
        '(red at build-136)', () {
      final captured = <String>[];
      for (final p in const [
        'set up a christmas schedule',
        'slow it down',
        'turn the speed up 30%',
        'show me 30% off sale colors',
        'cancel what you set up for this week',
        'cancel what you set up for tonight',
        'warm it up',
        'speed it up',
        'light up the house',
        'dim to 30% after 10',
      ]) {
        final c = LocalCommandParser.parse(p);
        if (c.type == LuminaCommandType.brightness && c.isHighConfidence) {
          captured.add('"$p" -> ${c.parameters}');
        }
      }
      expect(captured, isEmpty);
    });

    test('GUARD: brightness commands still are', () {
      const cases = <String, Map<String, dynamic>>{
        'make it brighter': {'relative': true, 'delta': 30},
        'turn it up': {'relative': true, 'delta': 30},
        'a little brighter please': {'relative': true, 'delta': 30},
        'beyond, turn it up': {'relative': true, 'delta': 30},
        'hey beyond, turn it up': {'relative': true, 'delta': 30},
        'turn the lights down': {'relative': true, 'delta': -30},
        'turn it down ten percent': {'relative': true, 'delta': -30},
        'dim the lights': {'relative': true, 'delta': -30},
        'set brightness to 50%': {'brightness': 128, 'relative': false},
        '50%': {'brightness': 128, 'relative': false},
        'dim to 30%': {'brightness': 77, 'relative': false},
        'brightness 75': {'brightness': 75, 'relative': false},
        'dim': {'brightness': 50, 'relative': false},
      };
      cases.forEach((p, params) {
        final c = LocalCommandParser.parse(p);
        expect(c.type, LuminaCommandType.brightness, reason: p);
        expect(c.isHighConfidence, isTrue, reason: p);
        expect(c.parameters, params, reason: p);
      });
    });

    // Once the parser lets these through, the brain sees them. A word that
    // is also a team's short alias ("was", "ten") must not turn a brightness
    // complaint into a team look.
    test('a brightness complaint the parser lets through is not a team '
        'request (red at build-136)', () async {
      expect(LuminaBrain.mentionsKnownTeam('it was too bright, turn it down'),
          isFalse);
      expect(await brainOutcome('it was too bright, turn it down'),
          kStopModelTier3);
    });

    test('GUARD: team names still are', () {
      for (final p in const ['chiefs colors', 'kc current', 'go royals']) {
        expect(LuminaBrain.mentionsKnownTeam(p), isTrue, reason: p);
      }
    });
  });
}
