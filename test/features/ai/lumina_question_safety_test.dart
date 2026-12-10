// 137 (feat/137-ai-safety) patch 3: a question ("can you...", "what...",
// "how...?") never executes a lighting command or turns the lights on.
// Build 137 merge fix: a polite opener in front of a lighting command ("can
// you turn on the lights") is a request, not a question; see
// lumina_polite_request_test.dart.
//
// The "(red at build-136)" tests reproduce the problem at the tag; the GUARD
// tests pass before and after. No Riverpod container, no Firebase, no model:
// see test/helpers/lumina_stop_ref.dart.

import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/features/ai/cloud_ai_processor.dart';
import 'package:nexgen_command/features/ai/local_command_parser.dart';
import 'package:nexgen_command/features/ai/lumina_command.dart';
import 'package:nexgen_command/features/ai/lumina_schedule_flags.dart';

import '../../helpers/lumina_stop_ref.dart';

/// A local command that would change the lights right away.
bool _actsOnLights(LuminaCommand c) =>
    c.isHighConfidence &&
    const {
      LuminaCommandType.power,
      LuminaCommandType.brightness,
      LuminaCommandType.solidColor,
      LuminaCommandType.effect,
      LuminaCommandType.scene,
    }.contains(c.type);

Future<LuminaCommandResult> _process(String prompt) =>
    CloudAIProcessor.process(StopRef(), prompt);

void main() {
  setUp(closeConsentGate);
  tearDown(resetConsentGate);

  group('137 patch 3 — a question never changes the lights', () {
    test('the local parser gives a question no lighting command '
        '(red at build-136)', () {
      final acted = <String>[];
      for (final p in const [
        'brighter?',
        'turn it up?',
        '50%?',
        "what's up?",
        'is it too bright?',
        // Build 137 merge fix: "can you make it #ff8800" is a polite request
        // and sets the colour, as at build-136
        // (lumina_polite_request_test.dart). A true question still does not.
        'what color is #ff8800',
      ]) {
        final c = LocalCommandParser.parse(p);
        if (_actsOnLights(c)) acted.add('"$p" -> ${c.type} ${c.parameters}');
      }
      expect(acted, isEmpty);
    });

    test('GUARD: the same words as commands still act locally', () {
      for (final p in const [
        'brighter',
        'turn it up',
        '50%',
        'make it #ff8800',
        'lights on',
      ]) {
        final c = LocalCommandParser.parse(p);
        expect(_actsOnLights(c), isTrue,
            reason: '"$p" -> ${c.type} ${c.parameters}');
      }
    });

    test('"what is audio mode?" does not start Audio Mode '
        '(red at build-136)', () async {
      expect(await brainOutcome('what is audio mode?'), kStopModelTier3);
    });

    test('GUARD: "audio mode" still starts Audio Mode', () async {
      expect(await brainOutcome('audio mode'), kStopAudioTier);
    });

    test('a question about a multi-night look builds no plan '
        '(red at build-136)', () async {
      final out = await brainOutcome('can you do christmas lights this weekend?');
      expect(out, isNot(contains('"isSchedule"')));
      expect(out, startsWith('reply: Here are your Christmas colors!'));
    });

    test('GUARD: the same words as a request still build the plan', () async {
      expect(await brainOutcome('christmas lights this weekend'),
          contains('"isSchedule":true'));
    });

    test('a reply to a question carries no design to apply '
        '(red at build-136)', () async {
      final r = await _process('what are good christmas colors?');
      expect(r.wledPayload, isNull, reason: 'build-136 applied a design');
      expect(r.scheduleFlags, isNull);
      expect(r.previewColors, isNotEmpty, reason: 'the swatches still show');
      expect(r.responseText, startsWith('Here are your Christmas colors!'));
      expect(r.responseText, contains("haven't changed your lights"));
    });

    test('GUARD: the same look as a request is still applied', () async {
      final r = await _process('christmas lights');
      expect(r.wledPayload, isNotNull);
      expect(r.responseText, isNot(contains("haven't changed your lights")));
    });
  });

  group('LocalCommandParser.isQuestion', () {
    test('questions', () {
      for (final q in const [
        "what's scheduled tomorrow",
        'what is scheduled tomorrow?',
        'How do I set up a schedule',
        'can you turn the lights on',
        'Could you make it red',
        'is it on?',
        'are the lights on',
        'why is it so bright',
        'do you have christmas designs',
        "Beyond, what's on right now",
        'hey beyond can you dim it',
        'hey lumina can you dim it',
        'lights on?',
        'when is my next schedule',
        "when's sunset",
        'what\u2019s up',
      ]) {
        expect(LocalCommandParser.isQuestion(q), isTrue, reason: q);
      }
    });

    test('not questions', () {
      for (final q in const [
        'turn on the lights',
        'make it brighter',
        'how about red',
        'what about the chiefs',
        'candy cane lights',
        'island vibes',
        'amber glow',
        'do something festive',
        'show me something festive',
        'christmas lights every night this week',
        'when the chiefs game ends go back to warm white',
        'when it gets dark turn on warm white',
        'beyond',
        '',
      ]) {
        expect(LocalCommandParser.isQuestion(q), isFalse, reason: q);
      }
    });
  });

  group('CloudAIProcessor.withoutWritesForQuestion', () {
    const note = CloudAIProcessor.questionNoChangeNote;

    test('a design is held back; its colours stay as swatches', () {
      final r = CloudAIProcessor.parseAiResponseForTest(
          'Red, green and gold are classic. '
          '{"patternName":"Classic Christmas",'
          '"colors":[{"name":"Red","rgb":[255,0,0,0]},'
          '{"name":"Green","rgb":[0,255,0,0]}],'
          '"wled":{"on":true,"seg":[{"fx":0,"col":[[255,0,0,0],[0,255,0,0]]}]}}',
          'what are good christmas colors?');
      expect(r.wledPayload, isNotNull, reason: 'fixture');
      final q = CloudAIProcessor.withoutWritesForQuestion(r);
      expect(q.wledPayload, isNull);
      expect(q.previewColors, r.previewColors);
      expect(q.responseText, 'Red, green and gold are classic.\n\n$note');
    });

    test('a bare "on" reply is dropped, and "Done." becomes the note', () {
      final r = CloudAIProcessor.parseAiResponseForTest(
          '{"wled":{"on":true}}', 'what is on right now?');
      expect(r.wledPayload, isNotNull, reason: 'fixture');
      final q = CloudAIProcessor.withoutWritesForQuestion(r);
      expect(q.wledPayload, isNull);
      expect(q.responseText, note);
    });

    test('a plan, a post-game session and season autopilot are dropped', () {
      final r = LuminaCommandResult(
        responseText: 'Here is your plan.',
        tier: ProcessingTier.cloud,
        scheduleFlags: LuminaScheduleFlags.fromResponseJson({
          'isSchedule': true,
          'dayCount': 1,
          'schedule': [
            {
              'dayIndex': 0,
              'date': '2026-12-20T00:00:00.000',
              'wled': {
                'on': true,
                'seg': [
                  {
                    'fx': 0,
                    'col': [
                      [255, 0, 0, 0],
                    ],
                  },
                ],
              },
            },
          ],
        }),
        ephemeralSession: const {
          'type': 'post_game_revert',
          'teamSlug': 'team_under_test',
        },
        recurringSportsAutopilot: const {'teamSlug': 'team_under_test'},
      );
      expect(r.scheduleFlags, isNotNull, reason: 'fixture');
      final q = CloudAIProcessor.withoutWritesForQuestion(r);
      expect(q.scheduleFlags, isNull);
      expect(q.ephemeralSession, isNull);
      expect(q.recurringSportsAutopilot, isNull);
      expect(q.responseText, 'Here is your plan.\n\n$note');
    });

    test('ask-first results pass through: a delete card, a schedule '
        'proposal', () {
      const del = LuminaCommandResult(
        responseText: "Here's what I found — confirm below.",
        tier: ProcessingTier.cloud,
        deleteCalendarEntries: {
          'target': 'dated',
          'scope': 'date',
          'date': '2026-12-09',
        },
      );
      expect(identical(CloudAIProcessor.withoutWritesForQuestion(del), del),
          isTrue);

      final proposal = CloudAIProcessor.parseAiResponseForTest(
          'Sure. {"patternName":"Warm White",'
          '"wled":{"on":true,"seg":[{"fx":0,"col":[[255,200,150,0]]}]},'
          '"schedulingIntent":{"timeLabel":"Sunset","repeatDays":["Mon"],'
          '"patternName":"Warm White"}}',
          'can you put warm white on at sunset every monday?');
      expect(proposal.hasSchedulingIntents, isTrue, reason: 'fixture');
      final q = CloudAIProcessor.withoutWritesForQuestion(proposal);
      expect(q.wledPayload, isNotNull,
          reason: 'the Add proposal owns it; nothing is written before Add');
      expect(q.schedulingIntents, proposal.schedulingIntents);
    });

    test('a text-only reply is returned unchanged', () {
      const r = LuminaCommandResult(
          responseText: 'Red and green are classic.',
          tier: ProcessingTier.cloud);
      expect(identical(CloudAIProcessor.withoutWritesForQuestion(r), r),
          isTrue);
    });
  });
}
