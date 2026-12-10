// Build 137 merge-time fix (release/build-137): the write gates use
// LocalCommandParser.isTrueQuestion. A polite request ("can you turn on the
// lights") is phrased as a question (isQuestion stays true) but is not a
// true question, so the parser, LuminaBrain, CloudAIProcessor and the
// refinement switch treat it as the command it is. At build-136 there was
// no question gate; see lumina_polite_request_test.dart for the behaviour.

import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/features/ai/cloud_ai_processor.dart';
import 'package:nexgen_command/features/ai/local_command_parser.dart';
import 'package:nexgen_command/features/ai/lumina_brain.dart';

void main() {
  group('LocalCommandParser.isPoliteRequest / isTrueQuestion', () {
    test('a polite opener in front of a lighting command is a request', () {
      for (final p in const [
        'can you turn on the lights',
        'Could you turn them off',
        'would you turn on the lights',
        'will you turn the lights off',
        'can you turn on the lights?',
        'can you please turn on the lights',
        'please could you turn them off',
        'could you please make it red',
        'can u dim it',
        'hey beyond, can you dim it',
        'hey lumina can you turn it up',
        'would you set it to 50%',
        'will you light up the house',
        'can you switch to twinkle',
        'can you make it a little slower',
      ]) {
        expect(LocalCommandParser.isPoliteRequest(p), isTrue, reason: p);
        expect(LocalCommandParser.isTrueQuestion(p), isFalse, reason: p);
      }
      // Phrased as a question (patch 3's isQuestion is unchanged), but not a
      // true question.
      for (final p in const [
        'can you turn on the lights',
        'Could you turn them off',
        'would you turn on the lights',
        'will you turn the lights off',
      ]) {
        expect(LocalCommandParser.isQuestion(p), isTrue, reason: p);
      }
    });

    test('"please" and plain commands are not questions', () {
      for (final p in const [
        'please turn on the lights',
        'turn on the lights please',
        'turn the lights off',
      ]) {
        expect(LocalCommandParser.isTrueQuestion(p), isFalse, reason: p);
      }
    });

    test('true questions', () {
      for (final p in const [
        'what turns the lights on',
        'how do I turn on the lights',
        'why did the lights turn off',
        'when do the lights turn on',
        'where do I set the brightness',
        'which lights are on',
        'is it on',
        'are the lights on',
        'does it turn on at sunset',
        'do you turn the lights off at night',
        'turn it up?',
        'brighter?',
      ]) {
        expect(LocalCommandParser.isTrueQuestion(p), isTrue, reason: p);
        expect(LocalCommandParser.isPoliteRequest(p), isFalse, reason: p);
      }
    });

    test('a polite opener without a lighting command is a question', () {
      for (final p in const [
        'can you tell me what is on',
        'could you do christmas lights this weekend?',
        'can you cancel tonight?',
        'would you like some ideas',
        'will it rain tonight',
        'can I turn the lights on from work',
      ]) {
        expect(LocalCommandParser.isTrueQuestion(p), isTrue, reason: p);
        expect(LocalCommandParser.isPoliteRequest(p), isFalse, reason: p);
      }
    });
  });

  test('a polite tweak stays a tweak; a true question starts a new request',
      () {
    expect(LuminaBrain.startsNewRequest('can you make it a little slower'),
        isFalse);
    expect(CloudAIProcessor.isRefinementOf('could you make it more red'),
        isTrue);
    expect(LuminaBrain.startsNewRequest('are you there?'), isTrue);
    expect(LuminaBrain.startsNewRequest('what is on right now'), isTrue);
  });
}
