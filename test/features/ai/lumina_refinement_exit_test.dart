// 137 (feat/137-ai-safety) patch 1: a NEW request typed after a design is
// on the lights leaves refinement mode. At build-136 any reply with a design
// set the sheet's activePatternContext, and from then on CloudAIProcessor
// sent EVERY message that the local parser did not take to the refinement
// ("tweak") prompt, which cannot schedule, cancel, answer, or start a team or
// event look. A real tweak ("a little slower", "more red") must still refine,
// and "make it brighter" must still brighten locally.
//
// The "(red at build-136)" tests reproduce the problem at the tag; the GUARD
// tests pass before and after.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/data/team_color_resolver.dart';
import 'package:nexgen_command/features/ai/ai_consent.dart';
import 'package:nexgen_command/features/ai/cloud_ai_processor.dart';
import 'package:nexgen_command/features/ai/command_intent_classifier.dart';
import 'package:nexgen_command/features/ai/local_command_parser.dart';
import 'package:nexgen_command/features/ai/lumina_brain.dart';
import 'package:nexgen_command/features/ai/lumina_command.dart';
import 'package:nexgen_command/features/ai/lumina_command_router.dart';

import '../../helpers/lumina_stop_ref.dart';

const _greeting = 'Hey! What would you like to do with your lights?';

/// [prompt] typed while [kDesignOnTheLights] is the active design.
Future<LuminaCommandResult> _processAfterDesign(String prompt) =>
    CloudAIProcessor.process(StopRef(), prompt,
        activePatternContext: kDesignOnTheLights);

/// The router's reply to [prompt] typed after a design, or `stop: provider`
/// when it went past Tier 0 and read a provider.
Future<String> _routeAfterDesign(String prompt) async {
  try {
    final r = await LuminaCommandRouter.route(StopRef(), prompt,
        activePatternContext: kDesignOnTheLights);
    return r.responseText;
  } on ProviderReached catch (e) {
    return 'stop: ${e.provider}';
  }
}

void main() {
  setUp(closeConsentGate);
  tearDown(resetConsentGate);

  group('137 patch 1 — a new request leaves refinement mode', () {
    test('a multi-night request builds the plan (red at build-136)', () async {
      final r =
          await _processAfterDesign('christmas lights every night this week');
      expect(r.responseText, isNot(kAiConsentOffMessage),
          reason: 'build-136 sent it to the refinement prompt');
      expect(r.scheduleFlags?.isSchedule, isTrue);
      expect(r.scheduleFlags!.hasOccurrences, isTrue);
    });

    test('a team by name gets the team look (red at build-136)', () async {
      final r = await _processAfterDesign('chiefs colors');
      expect(r.wledPayload, isNotNull,
          reason: 'build-136: ${r.responseText}');
      expect(r.responseText, contains('Kansas City Chiefs'));
    });

    test('a named event gets the event look (red at build-136)', () async {
      final r = await _processAfterDesign('housewarming party lights');
      expect(r.responseText, startsWith('Fresh White & Gold'));
    });

    test('a status question is answered on the phone (red at build-136)',
        () async {
      expect(await _routeAfterDesign('are you there?'), _greeting);
    });

    test('the router hands its classification to the refinement switch '
        '(red at build-136)', () {
      final src = File('lib/features/ai/lumina_command_router.dart')
          .readAsStringSync();
      expect(src, contains('classification: classification.classification'));
    });

    test('GUARD: a real tweak still goes to the refinement prompt', () async {
      for (final p in const [
        'a little slower',
        'more red',
        'tone it down',
        'keep the holiday colors but slower',
        'keep the current colors but slower',
        'a little more baby blue',
      ]) {
        final r = await _processAfterDesign(p);
        expect(r.responseText, kAiConsentOffMessage,
            reason: '"$p" must reach the (closed) refinement call');
        expect(r.wledPayload, isNull, reason: p);
      }
    });

    test('GUARD: "make it brighter" is still a local brightness step', () {
      final c = LocalCommandParser.parse('make it brighter');
      expect(c.type, LuminaCommandType.brightness);
      expect(c.isHighConfidence, isTrue);
      expect(c.parameters, {'relative': true, 'delta': 30});
    });
  });

  group('LuminaBrain.startsNewRequest', () {
    test('new requests', () {
      for (final p in const [
        'cancel tonight',
        'cancel tomorrow night',
        'what is scheduled tomorrow?',
        'are you there?',
        'christmas lights every night this week',
        'turn the lights on at sunset',
        'set up a christmas schedule',
        'red tomorrow',
        'chiefs colors',
        'kc current colors',
        'housewarming party lights',
        'baby shower colors',
      ]) {
        expect(LuminaBrain.startsNewRequest(p), isTrue, reason: p);
      }
    });

    test('tweaks', () {
      for (final p in const [
        'a little slower',
        'more red',
        'tone it down',
        'add some twinkle',
        'keep the holiday colors but slower',
        'keep the current colors but slower',
        'more of a party feel',
        'a little more baby blue',
        'make the house side brighter',
      ]) {
        expect(LuminaBrain.startsNewRequest(p), isFalse, reason: p);
      }
    });
  });

  test('CloudAIProcessor.isRefinementOf follows the classifier', () {
    expect(CloudAIProcessor.isRefinementOf('surprise me'), isTrue);
    expect(
        CloudAIProcessor.isRefinementOf('surprise me',
            classification: CommandClassification.newScene),
        isFalse);
    expect(
        CloudAIProcessor.isRefinementOf('a little slower',
            classification: CommandClassification.adjustment),
        isTrue);
    expect(
        CloudAIProcessor.isRefinementOf('a little slower',
            classification: CommandClassification.ambiguous),
        isTrue);
    expect(CloudAIProcessor.isRefinementOf('cancel tonight'), isFalse);
  });

  test('ordinary words in a tweak are not team names', () {
    for (final p in const [
      'keep the current colors but slower',
      'more sky blue',
      'a deeper forest green',
    ]) {
      expect(LuminaBrain.startsNewRequest(p), isFalse, reason: p);
    }
    expect(LuminaBrain.startsNewRequest('kc current colors'), isTrue);
    expect(LuminaBrain.mentionsKnownTeam('kc current'), isTrue);
  });

  // Review of 6dbce81a: the tweak-only words were added to the GLOBAL team
  // gate, so a team nickname on its own stopped reaching the team tier
  // anywhere, not only while a design was on the lights.
  test('review: a team nickname is still a team name outside a tweak '
      '(red at 6dbce81a)', () {
    for (final p in const [
      'fever colors',
      'go liberty',
      'sparks lights',
      'mercury colors',
      'current colors',
    ]) {
      expect(LuminaBrain.mentionsKnownTeam(p), isTrue, reason: p);
      expect(LuminaBrain.isSportsRequest(p), isTrue, reason: p);
    }
    for (final p in const [
      'fever colors',
      'go liberty',
      'sparks lights',
      'mercury colors',
    ]) {
      expect(LuminaBrain.startsNewRequest(p), isTrue, reason: p);
    }
  });

  // Patch 2 lets "turn the den lights down" past the brightness rules, so
  // the brain sees it. The resolver does match the Denver alias "den"; the
  // short-alias list is what keeps it a lighting request.
  test('GUARD: a short team alias inside a dim request is not a team', () {
    const p = 'turn the den lights down';
    expect(TeamColorResolver.resolve(p)?.matchedAlias, 'den');
    expect(LuminaBrain.mentionsKnownTeam(p), isFalse);
  });
}
