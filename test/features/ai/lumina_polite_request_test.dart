// Build 137 merge-time fix (release/build-137): polite requests.
//
// feat/137-ai-safety patch 3 made every message that opens with "can",
// "could", "would" or "will" a question, and a question never changes the
// lights. So "can you turn on the lights" and "could you turn them off" did
// nothing. A polite opener in front of a lighting command is a request: it
// must act exactly as it did at build-136. True questions (what, how, why,
// when, where, which, is, are, does, do) must still never change the lights.
//
// The group "polite requests act as at build-136" passes at build-136 (run
// there with test/helpers/lumina_stop_ref.dart copied in) and fails at the
// int/137-dryrun tip. The true-question group fails at build-136 by design:
// that is patch 3's fix, which must hold.

import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/features/ai/ai_consent.dart';
import 'package:nexgen_command/features/ai/cloud_ai_processor.dart';
import 'package:nexgen_command/features/ai/local_command_parser.dart';
import 'package:nexgen_command/features/ai/lumina_command.dart';

import '../../helpers/lumina_stop_ref.dart';

/// What the local parser does with [p] at once: `brightness {...}`,
/// `solidColor #rrggbb`, `power {...}`, or `none` (the message goes on to
/// the assistant).
String _local(String p) {
  final c = LocalCommandParser.parse(p);
  if (!c.isHighConfidence) return 'none';
  switch (c.type) {
    case LuminaCommandType.brightness:
    case LuminaCommandType.power:
      return '${c.type.name} ${c.parameters}';
    case LuminaCommandType.solidColor:
      return 'solidColor ${c.parameters['colorName']}';
    case LuminaCommandType.effect:
    case LuminaCommandType.scene:
      return c.type.name;
    case LuminaCommandType.navigate:
    case LuminaCommandType.unknown:
      return 'none';
  }
}

void main() {
  setUp(closeConsentGate);
  tearDown(resetConsentGate);

  group('polite requests act as at build-136', () {
    test('the local parser acts on a polite lighting command', () {
      final got = {
        for (final p in const [
          'can you turn it up',
          'could you turn it down',
          'would you dim the lights',
          'will you turn the lights down please',
          'can you set the brightness to 50%',
          'could you make it a little brighter',
          'can you please turn it up',
          'hey beyond can you dim it',
          'can you make it #ff8800',
          'please turn it up',
          'can you turn on the lights',
          'could you turn them off',
          'would you turn on the lights',
          'will you turn the lights off',
        ])
          p: _local(p),
      };
      expect(got, {
        'can you turn it up': 'brightness {relative: true, delta: 30}',
        'could you turn it down': 'brightness {relative: true, delta: -30}',
        'would you dim the lights': 'brightness {relative: true, delta: -30}',
        'will you turn the lights down please':
            'brightness {relative: true, delta: -30}',
        'can you set the brightness to 50%':
            'brightness {brightness: 128, relative: false}',
        'could you make it a little brighter':
            'brightness {relative: true, delta: 30}',
        'can you please turn it up': 'brightness {relative: true, delta: 30}',
        'hey beyond can you dim it': 'brightness {relative: true, delta: -30}',
        'can you make it #ff8800': 'solidColor #ff8800',
        'please turn it up': 'brightness {relative: true, delta: 30}',
        // On / off phrased this way never matched the local on/off rules;
        // at build-136 they went on to the assistant, and they still do.
        'can you turn on the lights': 'none',
        'could you turn them off': 'none',
        'would you turn on the lights': 'none',
        'will you turn the lights off': 'none',
      });
    });

    test('a design the assistant composes for a polite request is applied',
        () async {
      for (final p in const [
        'could you put on christmas lights',
        'can you turn on christmas lights',
        'would you turn on halloween lights',
        'will you put on halloween lights',
        'please put on christmas lights',
      ]) {
        final r = await CloudAIProcessor.process(StopRef(), p);
        expect(r.wledPayload, isNotNull, reason: p);
        expect(r.responseText, isNot(contains("haven't changed your lights")),
            reason: p);
      }
    });

    test('"can you turn on audio mode" starts Audio Mode', () async {
      expect(await brainOutcome('can you turn on audio mode'), kStopAudioTier);
      expect(await brainOutcome('could you turn on audio mode'),
          kStopAudioTier);
    });

    test('a polite multi-night request builds the plan', () async {
      expect(
          await brainOutcome(
              'can you put christmas lights on every night this week'),
          contains('"isSchedule":true'));
    });

    test('a polite tweak of the design on the lights still refines',
        () async {
      for (final p in const [
        'can you make it a little slower',
        'could you make it more red',
        'would you make it a bit warmer',
      ]) {
        final r = await CloudAIProcessor.process(StopRef(), p,
            activePatternContext: kDesignOnTheLights);
        expect(r.responseText, kAiConsentOffMessage,
            reason: '"$p" must reach the (closed) refinement call');
      }
    });
  });

  group('true questions still never change the lights', () {
    test('the local parser gives a true question no lighting command', () {
      final acted = <String>[];
      for (final p in const [
        'what is 50%',
        'how do I turn the lights up',
        'why is it so dim',
        'when do you turn it down',
        'where do I make it #ff8800',
        'which one is #ff8800',
        'is it too bright, turn it down',
        'are the lights up',
        'does it dim at night',
        'do you turn it up at sunset',
      ]) {
        final got = _local(p);
        if (got != 'none') acted.add('"$p" -> $got');
      }
      expect(acted, isEmpty);
    });

    test('a true question does not start Audio Mode', () async {
      expect(await brainOutcome('how does audio mode work'), kStopModelTier3);
      expect(await brainOutcome('is audio mode on'), kStopModelTier3);
    });

    test('a reply to a true question carries no design to apply', () async {
      for (final p in const [
        'how do I get christmas lights?',
        'which halloween lights are best',
      ]) {
        final r = await CloudAIProcessor.process(StopRef(), p);
        expect(r.wledPayload, isNull, reason: p);
        expect(r.responseText, contains("haven't changed your lights"),
            reason: p);
      }
    });

    test('a polite opener without a lighting command is still a question',
        () async {
      expect(_local('can you tell me if it is 50%'), 'none');
      final out =
          await brainOutcome('can you do christmas lights this weekend?');
      expect(out, isNot(contains('"isSchedule"')));
      final r = await CloudAIProcessor.process(
          StopRef(), 'could you tell me about christmas lights');
      expect(r.wledPayload, isNull);
    });
  });
}
