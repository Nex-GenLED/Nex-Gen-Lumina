// The assistant answers to its new name AND its old one.
//
// Covers the two pure name-detection paths touched by the rename:
//   * LuminaCommandRouter's Tier 0 short-circuit (greetings / status probes /
//     acknowledgements never reach the cloud), and
//   * resolveLuminaDisplayName, which strips a leading "hey <name>," from the
//     prompt-derived Now Playing label.
//
// The router's Tier 0 never touches its WidgetRef, so a ref that throws on
// first use proves whether a message short-circuited (no throw) or routed on
// to the classifier / parser (throw).
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/branding.dart';
import 'package:nexgen_command/features/ai/lumina_command.dart';
import 'package:nexgen_command/features/ai/lumina_command_router.dart';
import 'package:nexgen_command/features/ai/pattern_label_resolver.dart';

class _ReachedTierOne extends Error {}

/// A WidgetRef that fails the moment the router reads a provider.
class _ThrowingRef implements WidgetRef {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw _ReachedTierOne();
}

const _greetingReply = 'Hey! What would you like to do with your lights?';

Future<LuminaCommandResult> _route(String text) =>
    LuminaCommandRouter.route(_ThrowingRef(), text);

void main() {
  group('address constants', () {
    test('both the new and the old name are accepted', () {
      expect(kAssistantAddressTokens, containsAll(<String>['beyond', 'lumina']));
      expect(
        kAssistantAddressTokens,
        contains(kLegacyProductName.toLowerCase()),
      );
      expect(
        kAssistantAddressTokens,
        contains(kProductShortName.toLowerCase()),
      );
      expect(kAssistantAddressPhrases, contains(kAssistantName.toLowerCase()));
      expect(kAssistantAddressPhrases, contains(kProductName.toLowerCase()));
    });
  });

  group('router Tier 0: the name alone is a greeting probe', () {
    for (final text in <String>[
      'lumina',
      'Lumina',
      'lumina?',
      'lumina ai',
      'beyond',
      'Beyond',
      'beyond?',
      'Beyond AI',
      'beyond ai?',
      'Nex-Gen Beyond',
      'nex gen beyond',
    ]) {
      test('"$text"', () async {
        final result = await _route(text);
        expect(result.tier, ProcessingTier.local);
        expect(result.responseText, _greetingReply);
      });
    }
  });

  group('router Tier 0: greeting + name', () {
    for (final text in <String>[
      'hi lumina',
      'hey lumina',
      'hi beyond',
      'hey beyond',
      'hello beyond ai',
      'hey nex-gen beyond',
    ]) {
      test('"$text"', () async {
        final result = await _route(text);
        expect(result.tier, ProcessingTier.local);
        expect(result.responseText, _greetingReply);
      });
    }
  });

  group('router Tier 0: acknowledgement + name', () {
    for (final text in <String>[
      'thanks lumina',
      'thanks beyond',
      'thank you beyond ai',
      'awesome, thanks beyond!',
    ]) {
      test('"$text"', () async {
        final result = await _route(text);
        expect(result.tier, ProcessingTier.local);
        expect(result.responseText, isNot(_greetingReply));
        expect(result.responseText, isNotEmpty);
      });
    }
  });

  group('router: a command that carries a name still routes on', () {
    for (final text in <String>[
      'lumina turn on the lights',
      'beyond turn on the lights',
      'hey beyond turn on the lights',
      'beyond ai set the roofline to warm white',
      'go beyond blue and add some purple',
      'to infinity and beyond',
    ]) {
      test('"$text"', () async {
        await expectLater(
          _route(text),
          throwsA(isA<_ReachedTierOne>()),
        );
      });
    }
  });

  group('label resolver: a leading address is not part of the label', () {
    const request = 'give me a royals game night';
    final bare = resolveLuminaDisplayName(null, request);

    test('the bare request yields a label', () {
      expect(bare, isNotNull);
      expect(bare!.toLowerCase(), contains('royals'));
    });

    for (final prefix in <String>[
      'lumina, ',
      'hey lumina, ',
      'beyond, ',
      'hey beyond, ',
      'ok beyond ',
      'beyond ai, ',
      'hey beyond ai, ',
      'hey nex-gen beyond, ',
    ]) {
      test('"$prefix…" gives the same label as the bare request', () {
        expect(resolveLuminaDisplayName(null, '$prefix$request'), bare);
      });
    }

    test('the name alone gives no label', () {
      expect(resolveLuminaDisplayName(null, 'lumina'), isNull);
      expect(resolveLuminaDisplayName(null, 'beyond ai'), isNull);
    });

    test('"beyond" inside a request is kept', () {
      final label = resolveLuminaDisplayName(null, 'to infinity and beyond');
      expect(label, isNotNull);
      expect(label!.toLowerCase(), contains('beyond'));
    });

    test('a non-generic AI pattern name still wins', () {
      expect(
        resolveLuminaDisplayName('Royal Sunset', 'hey beyond, something warm'),
        'Royal Sunset',
      );
    });
  });
}
