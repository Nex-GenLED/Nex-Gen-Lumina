// Build 137 merge-time fix (release/build-137): "turn the den lights down".
//
// feat/137-ai-safety patch 2 made "N%", "up" and "down" a brightness command
// only when every word is a brightness word, so a place word ("den",
// "house", "porch") sent these to the assistant, which needs AI on. At
// build-136 they dimmed or brightened the lights at once, with AI off: turn,
// bring or put the <place> lights down or up, and dim the <place> lights.
//
// The group "named lights act as at build-136" passes at build-136 (run
// there with test/helpers/lumina_stop_ref.dart copied in) and fails at the
// int/137-dryrun tip. The group "patch 2's fixes still hold" fails at
// build-136 by design.

import 'package:flutter/painting.dart' show Color;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/features/ai/command_intent_classifier.dart';
import 'package:nexgen_command/features/ai/local_command_parser.dart';
import 'package:nexgen_command/features/ai/lumina_command.dart';
import 'package:nexgen_command/features/ai/lumina_command_router.dart';
import 'package:nexgen_command/features/favorites/favorites_providers.dart';
import 'package:nexgen_command/features/scenes/scene_models.dart';
import 'package:nexgen_command/features/scenes/scene_providers.dart';
import 'package:nexgen_command/features/wled/wled_models.dart';
import 'package:nexgen_command/features/wled/wled_providers.dart';

import '../../helpers/lumina_stop_ref.dart';

/// The local parser's brightness command for [p], or `none`.
String _brightness(String p) {
  final c = LocalCommandParser.parse(p);
  return c.type == LuminaCommandType.brightness && c.isHighConfidence
      ? '${c.parameters}'
      : 'none';
}

/// A WidgetRef for [LuminaCommandRouter.route] with the lights on at
/// brightness 200, no favourites, no saved scenes and the plain local
/// parser. Every other read throws [ProviderReached], as [StopRef] does.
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

void main() {
  // AI is off: a synthetic account with no AI grant.
  setUp(closeConsentGate);
  tearDown(resetConsentGate);

  group('named lights act as at build-136', () {
    test('turn, bring or put the <place> lights down or up; dim', () {
      final got = {
        for (final p in const [
          'turn the den lights down',
          'turn the den lights up',
          'turn the house lights down',
          'turn down the porch lights',
          'turn up the front porch lights',
          'turn the den and kitchen lights down',
          'bring the kitchen lights down',
          'bring the house lights up',
          'put the den lights down',
          'put the patio lights up',
          'dim the den lights',
          'dim the front porch lights',
          'turn the den lights down to 30%',
          'please turn the den lights down',
          'hey beyond, turn the house lights up',
        ])
          p: _brightness(p),
      };
      const down = '{relative: true, delta: -30}';
      const up = '{relative: true, delta: 30}';
      expect(got, {
        'turn the den lights down': down,
        'turn the den lights up': up,
        'turn the house lights down': down,
        'turn down the porch lights': down,
        'turn up the front porch lights': up,
        'turn the den and kitchen lights down': down,
        'bring the kitchen lights down': down,
        'bring the house lights up': up,
        'put the den lights down': down,
        'put the patio lights up': up,
        'dim the den lights': down,
        'dim the front porch lights': down,
        'turn the den lights down to 30%':
            '{brightness: 77, relative: false}',
        'please turn the den lights down': down,
        'hey beyond, turn the house lights up': up,
      });
    });

    test('unchanged from build-136: colour words and "brighten"', () {
      // A colour word was never a brightness command; "brighten" never
      // matched the local brightness rules and went on to the assistant.
      for (final p in const [
        'turn the red lights down',
        'turn the white lights up',
        'brighten the den lights',
        'brighten the lights',
      ]) {
        expect(_brightness(p), 'none', reason: p);
      }
    });

    test('with AI off, the router dims and brightens at once', () async {
      final down = await LuminaCommandRouter.route(
          _RouterRef(), 'turn the den lights down');
      expect(down.wledPayload, {'on': true, 'bri': 170});
      expect(down.tier, ProcessingTier.local);
      expect(down.responseText, 'Decreasing brightness.');

      final up = await LuminaCommandRouter.route(
          _RouterRef(), 'bring the house lights up');
      expect(up.wledPayload, {'on': true, 'bri': 230});
      expect(up.tier, ProcessingTier.local);

      final dim = await LuminaCommandRouter.route(
          _RouterRef(), 'dim the porch lights');
      expect(dim.wledPayload, {'on': true, 'bri': 170});

      final polite = await LuminaCommandRouter.route(
          _RouterRef(), 'can you turn the den lights down');
      expect(polite.wledPayload, {'on': true, 'bri': 170});
    });
  });

  group("patch 2's fixes still hold", () {
    test('up / down inside other requests is not captured', () {
      final captured = <String>[];
      for (final p in const [
        'turn the speed of the lights down',
        'turn the effect lights up',
        'put the christmas lights up for december',
        'turn the den lights down after 10',
        'put them up',
        'put the lights down',
        'set the den lights up',
        'light up the house',
        'set up a christmas schedule',
        'turn the speed up 30%',
        'show me 30% off sale colors',
        'why are the den lights down',
        'are the porch lights up',
      ]) {
        final got = _brightness(p);
        if (got != 'none') captured.add('"$p" -> $got');
      }
      expect(captured, isEmpty);
    });
  });
}
