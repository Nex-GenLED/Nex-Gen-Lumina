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

import 'package:flutter/painting.dart' show Color;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/data/team_color_resolver.dart';
import 'package:nexgen_command/features/ai/ai_consent.dart';
import 'package:nexgen_command/features/ai/cloud_ai_processor.dart';
import 'package:nexgen_command/features/ai/command_intent_classifier.dart';
import 'package:nexgen_command/features/ai/local_command_parser.dart';
import 'package:nexgen_command/features/ai/lumina_brain.dart';
import 'package:nexgen_command/features/ai/lumina_command.dart';
import 'package:nexgen_command/features/ai/lumina_command_router.dart';
import 'package:nexgen_command/features/favorites/favorites_providers.dart';
import 'package:nexgen_command/features/scenes/scene_models.dart';
import 'package:nexgen_command/features/scenes/scene_providers.dart';
import 'package:nexgen_command/features/wled/wled_models.dart';
import 'package:nexgen_command/features/wled/wled_providers.dart';

import '../../helpers/lumina_stop_ref.dart';

const _greeting = 'Hey! What would you like to do with your lights?';

/// [prompt] typed while [kDesignOnTheLights] is the active design.
Future<LuminaCommandResult> _processAfterDesign(String prompt) =>
    CloudAIProcessor.process(StopRef(), prompt,
        activePatternContext: kDesignOnTheLights);

/// A WidgetRef for [LuminaCommandRouter.route] that answers the reads the
/// router and the intent classifier make before Tier 2: no favourites, no
/// saved scenes, [kDesignOnTheLights] (solid blue) on the lights and the
/// plain local parser. Every other read throws [ProviderReached], as
/// [StopRef] does.
class _RouterRef implements WidgetRef {
  final _classification = StateController<ClassificationResult?>(null);

  @override
  T read<T>(ProviderListenable<T> provider) {
    final Object value;
    if (identical(provider, favoritesPatternsProvider)) {
      value = const AsyncValue<List<FavoritePattern>>.data([]);
    } else if (identical(provider, allScenesProvider)) {
      value = const AsyncValue<List<Scene>>.data([]);
    } else if (identical(provider, wledStateProvider)) {
      value = const WledStateModel(
        isOn: true,
        brightness: 200,
        speed: 128,
        intensity: 128,
        color: Color(0xFF0046FF),
        connected: true,
        warmWhite: 0,
        supportsRgbw: true,
      );
    } else if (identical(provider, localCommandParserProvider)) {
      value = (String text) => LocalCommandParser.parse(text);
    } else if (identical(provider, latestClassificationProvider.notifier)) {
      value = _classification;
    } else {
      throw ProviderReached(provider);
    }
    return value as T;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw ProviderReached(
      invocation.positionalArguments.isEmpty
          ? null
          : invocation.positionalArguments.first);
}

/// What the router did with [prompt] typed after a design: `refine` when it
/// reached the (closed) refinement call, otherwise its reply.
Future<String> _routeOutcome(String prompt) async {
  final r = await LuminaCommandRouter.route(_RouterRef(), prompt,
      activePatternContext: kDesignOnTheLights);
  return r.responseText == kAiConsentOffMessage ? 'refine' : r.responseText;
}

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

  test('CloudAIProcessor.isRefinementOf is the opposite of startsNewRequest',
      () {
    for (final p in const [
      'a little slower',
      'switch to twinkle',
      'how about a chase',
      'cancel tonight',
      'chiefs colors',
    ]) {
      expect(CloudAIProcessor.isRefinementOf(p),
          !LuminaBrain.startsNewRequest(p),
          reason: p);
    }
  });

  // Review of 6dbce81a: the router also passed the intent classifier's
  // result, and a classifier "new scene" left refinement mode. The
  // classifier calls a tweak said with "switch to", "how about" or "give me"
  // a new scene, so those tweaks got a fresh design that dropped the colours
  // on the lights. These go through LuminaCommandRouter.route itself, with
  // the real classifier.
  group('router, with a design on the lights', () {
    test('review: a tweak the classifier calls a new scene still refines '
        '(red at 6dbce81a)', () async {
      final got = {
        for (final p in const [
          'switch to twinkle',
          'how about a chase',
          'give me some sparkle',
          'a deeper forest green',
        ])
          p: await _routeOutcome(p),
      };
      expect(got, {
        'switch to twinkle': 'refine',
        'how about a chase': 'refine',
        'give me some sparkle': 'refine',
        'a deeper forest green': 'refine',
      });
    });

    test('GUARD: a tweak refines and a new request does not', () async {
      expect(await _routeOutcome('a little slower'), 'refine');
      expect(await _routeOutcome('keep the holiday colors but slower'),
          'refine');
      expect(await _routeOutcome('chiefs colors'), isNot('refine'));
      expect(await _routeOutcome('christmas lights every night this week'),
          isNot('refine'));
      expect(await _routeOutcome('are you there?'), _greeting);
    });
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
