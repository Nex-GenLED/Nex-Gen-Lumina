// 137 (feat/137-ai-safety): drive the assistant's LOCAL rules with no
// Riverpod container, no Firebase and no model.
//
// [StopRef] is a WidgetRef whose every read throws [ProviderReached], naming
// the provider. LuminaBrain.chat guards its profile, roofline, variety and
// analytics reads, so the first UNGUARDED read escapes and says how far the
// pipeline got:
//   * selectedDeviceIpProvider     = the audio tier (it writes to the lights);
//   * latestClassificationProvider = Tier 3, just before the model call.
// [closeConsentGate] signs a synthetic account in without an AI grant, so a
// model call that IS reached throws AiConsentRequiredException before any
// network; CloudAIProcessor turns that into kAiConsentOffMessage.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nexgen_command/features/ai/ai_consent.dart';
import 'package:nexgen_command/features/ai/command_intent_classifier.dart';
import 'package:nexgen_command/features/ai/lumina_brain.dart';
import 'package:nexgen_command/features/discovery/device_discovery.dart';
import 'package:nexgen_command/features/wled/semantic_pattern_matcher.dart';

/// Thrown by [StopRef] on any provider read.
class ProviderReached extends Error {
  ProviderReached(this.provider);

  /// The provider that was read (null when the read had no argument).
  final Object? provider;

  @override
  String toString() => 'ProviderReached($provider)';
}

/// A WidgetRef whose every read throws [ProviderReached].
class StopRef implements WidgetRef {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw ProviderReached(
      invocation.positionalArguments.isEmpty
          ? null
          : invocation.positionalArguments.first);
}

/// The design on the lights when a refinement-mode message is typed.
const Map<String, dynamic> kDesignOnTheLights = {
  'wled': {
    'on': true,
    'bri': 200,
    'seg': [
      {
        'fx': 0,
        'col': [
          [0, 70, 255, 0],
        ],
      },
    ],
  },
};

/// Signed in as a synthetic account with AI not granted; reply cache empty.
void closeConsentGate() {
  AiConsentGate.resetForTest();
  AiConsentGate.syncFromStore('u1', null);
  SemanticPatternMatcher.clearCache();
}

/// Undoes [closeConsentGate].
void resetConsentGate() {
  AiConsentGate.resetForTest();
  SemanticPatternMatcher.clearCache();
}

/// [brainOutcome] when the audio tier was reached (it writes to the lights).
const String kStopAudioTier = 'stop: audio tier';

/// [brainOutcome] when Tier 3 was reached, just before the model call.
const String kStopModelTier3 = 'stop: model (tier 3)';

/// [brainOutcome] when the delete pre-tier called the model.
const String kStopDeletePreTier = 'stop: model (delete pre-tier)';

/// What LuminaBrain.chat did with [prompt]: `reply: text` when a local tier
/// composed a reply, or one of the `stop: ...` constants for how far it got.
Future<String> brainOutcome(String prompt) async {
  try {
    return 'reply: ${await LuminaBrain.chat(StopRef(), prompt)}';
  } on ProviderReached catch (e) {
    if (identical(e.provider, selectedDeviceIpProvider)) return kStopAudioTier;
    if (identical(e.provider, latestClassificationProvider)) {
      return kStopModelTier3;
    }
    return 'stop: ${e.provider}';
  } on AiConsentRequiredException {
    return kStopDeletePreTier;
  }
}
