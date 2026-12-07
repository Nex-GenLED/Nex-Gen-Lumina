import 'dart:async';
import 'dart:io';
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nexgen_command/features/voice/deep_link_service.dart';
import 'package:nexgen_command/features/voice/siri_shortcut_service.dart';
import 'package:nexgen_command/features/voice/android_shortcut_service.dart';
import 'package:nexgen_command/features/scenes/scene_models.dart';
import 'package:nexgen_command/features/scenes/scene_providers.dart';
import 'package:nexgen_command/features/wled/wled_providers.dart';
import 'package:nexgen_command/features/wled/pattern_providers.dart';
import 'package:nexgen_command/features/schedule/schedule_providers.dart';
import 'package:nexgen_command/app_providers.dart';
import 'package:nexgen_command/features/wled/usage_tracking_extension.dart';
import 'package:nexgen_command/shared/house_power.dart';

/// Provider for the Siri Shortcuts service (iOS only)
final siriShortcutServiceProvider = Provider<SiriShortcutService?>((ref) {
  if (!Platform.isIOS) return null;

  final service = SiriShortcutService(
    onShortcutActivated: (activityType, userInfo) {
      debugPrint('Voice: Siri shortcut activated: $activityType');
      _handleSiriShortcut(ref, activityType, userInfo);
    },
    onAddToSiriResult: (success, phrase, error) {
      debugPrint('Voice: Add to Siri result - success: $success, phrase: $phrase');
    },
  );

  ref.onDispose(() => service.dispose());

  // One-time, versioned re-donation (see [kVoiceShortcutRefreshVersion]).
  unawaited(_runVoiceShortcutRefresh(
    ref,
    (userScenes) => _redonateSceneShortcuts(service, userScenes),
  ));
  return service;
});

/// Provider for the Android Shortcuts service
final androidShortcutServiceProvider = Provider<AndroidShortcutService?>((ref) {
  if (!Platform.isAndroid) return null;
  // Use full implementation with native Kotlin ShortcutManagerPlugin
  final service = AndroidShortcutService();

  // One-time, versioned re-publish (see [kVoiceShortcutRefreshVersion]).
  unawaited(_runVoiceShortcutRefresh(
    ref,
    (userScenes) => _republishDynamicShortcuts(service, userScenes),
  ));
  return service;
});

/// Provider for the Deep Link service
final deepLinkServiceProvider = Provider<DeepLinkService>((ref) {
  final service = DeepLinkService(
    onAction: (action) {
      debugPrint('Voice: Deep link action received: ${action.type}');
      _handleDeepLinkAction(ref, action);
    },
  );

  // Initialize the service
  service.initialize();

  ref.onDispose(() => service.dispose());
  return service;
});

/// Initialize voice assistant services
/// Call this early in app startup
Future<void> initializeVoiceServices(ProviderContainer container) async {
  // Touch the providers to initialize them
  container.read(deepLinkServiceProvider);

  if (Platform.isIOS) {
    container.read(siriShortcutServiceProvider);
  } else if (Platform.isAndroid) {
    container.read(androidShortcutServiceProvider);
  }

  debugPrint('Voice: Services initialized');
}

/// Donate a scene to Siri for suggestions
final donateSceneToSiriProvider = Provider<Future<bool> Function(Scene)>((ref) {
  return (scene) async {
    final siriService = ref.read(siriShortcutServiceProvider);
    if (siriService == null) return false;
    return siriService.donateSceneShortcut(scene);
  };
});

/// Present "Add to Siri" UI for a scene
final presentAddToSiriProvider = Provider<Future<bool> Function(Scene)>((ref) {
  return (scene) async {
    final siriService = ref.read(siriShortcutServiceProvider);
    if (siriService == null) return false;
    return siriService.presentAddToSiri(scene);
  };
});

/// Check if Siri Shortcuts are available
final isSiriAvailableProvider = Provider<bool>((ref) {
  return Platform.isIOS;
});

/// Check if Android Shortcuts are available
final isAndroidShortcutsAvailableProvider = Provider<bool>((ref) {
  return Platform.isAndroid;
});

/// Auto-donate a scene to voice assistants after save.
/// Call this from scene save providers to register with Siri/Android shortcuts.
final autoRegisterVoiceShortcutProvider = Provider<Future<void> Function(Scene)>((ref) {
  return (scene) async {
    // Donate to Siri on iOS
    if (Platform.isIOS) {
      final donateToSiri = ref.read(donateSceneToSiriProvider);
      await donateToSiri(scene);
      debugPrint('Voice: Auto-donated scene "${scene.name}" to Siri');
    }

    // Update dynamic shortcuts on Android
    if (Platform.isAndroid) {
      final androidService = ref.read(androidShortcutServiceProvider);
      if (androidService != null) {
        // Get all user scenes and update shortcuts
        final allScenesAsync = ref.read(allScenesProvider);
        allScenesAsync.whenData((scenes) {
          final userScenes = scenes.where((s) => s.type != SceneType.system).toList();
          androidService.updateShortcuts(userScenes);
        });
        debugPrint('Voice: Updated Android shortcuts after scene save');
      }
    }
  };
});

/// Donate system shortcuts (power on/off, colors) on app startup
final donateSystemShortcutsProvider = Provider<Future<void> Function()>((ref) {
  return () async {
    if (!Platform.isIOS) return;

    final siriService = ref.read(siriShortcutServiceProvider);
    if (siriService == null) return;

    // Donate power shortcuts
    await siriService.donatePowerShortcut(on: true);
    await siriService.donatePowerShortcut(on: false);

    // Donate color shortcuts
    await siriService.donateAllColorShortcuts();

    debugPrint('Voice: Donated system shortcuts to Siri');
  };
});

// ============== One-time shortcut refresh ==============

/// Version of the shortcut set this build donates (iOS) or publishes
/// (Android). Raise it to make every install hand its shortcuts to the system
/// again, once, on the next launch.
///
/// 1 = the product rename. The name under the icon changed, so each install
/// re-donates its saved scenes to Siri and re-publishes its Android dynamic
/// shortcuts (same ids, so they update in place) under the new name.
const int kVoiceShortcutRefreshVersion = 1;

/// Prefs key holding the last [kVoiceShortcutRefreshVersion] this install
/// completed.
const String kVoiceShortcutRefreshPrefsKey = 'voice_shortcut_refresh_version';

bool _voiceShortcutRefreshRecorded(SharedPreferences prefs) =>
    (prefs.getInt(kVoiceShortcutRefreshPrefsKey) ?? 0) >=
    kVoiceShortcutRefreshVersion;

/// Runs [republish] once per [kVoiceShortcutRefreshVersion] and records it.
///
/// Returns true when this install is up to date afterwards: the version was
/// already recorded, or [republish] succeeded and the version is now stored.
/// A false [republish] leaves the record untouched, so the refresh is tried
/// again.
@visibleForTesting
Future<bool> refreshVoiceShortcutsIfNeeded({
  required SharedPreferences prefs,
  required Future<bool> Function() republish,
}) async {
  if (_voiceShortcutRefreshRecorded(prefs)) return true;
  if (!await republish()) return false;
  await prefs.setInt(
      kVoiceShortcutRefreshPrefsKey, kVoiceShortcutRefreshVersion);
  return true;
}

/// Starts the one-time shortcut refresh for the service that was just
/// created. It waits for a signed-in user's scene list: before sign-in the
/// list holds no user scenes, and recording the refresh then would skip it.
///
/// Nothing is deleted. No donated title or phrase ever carried the product
/// name (they are scene names and "Set lights to ..."), so every existing
/// entry is still correct and is refreshed in place by its identifier.
Future<void> _runVoiceShortcutRefresh(
  Ref ref,
  Future<bool> Function(List<Scene> userScenes) republish,
) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    if (_voiceShortcutRefreshRecorded(prefs)) return;

    ProviderSubscription<AsyncValue<List<Scene>>>? subscription;
    var busy = false;
    var finished = false;

    Future<void> attempt(AsyncValue<List<Scene>> scenesAsync) async {
      if (busy || finished) return;
      busy = true;
      try {
        if (ref.read(authStateProvider).valueOrNull == null) return;
        final scenes = scenesAsync.valueOrNull;
        if (scenes == null) return;

        final userScenes =
            scenes.where((s) => s.type != SceneType.system).toList();
        finished = await refreshVoiceShortcutsIfNeeded(
          prefs: prefs,
          republish: () => republish(userScenes),
        );
        if (finished) {
          debugPrint('Voice: Shortcut refresh '
              'v$kVoiceShortcutRefreshVersion done');
        }
      } catch (e) {
        debugPrint('Voice: Shortcut refresh failed: $e');
      } finally {
        busy = false;
        if (finished) subscription?.close();
      }
    }

    subscription = ref.listen<AsyncValue<List<Scene>>>(
      allScenesProvider,
      (_, next) => unawaited(attempt(next)),
      fireImmediately: true,
    );
  } catch (e) {
    debugPrint('Voice: Shortcut refresh not started: $e');
  }
}

/// iOS: donate every saved scene again. A donation with the same persistent
/// identifier (the scene id) replaces the earlier one. The power and colour
/// shortcuts are not repeated here: [donateSystemShortcutsProvider] already
/// donates them on every launch. False when any donation failed, so the
/// refresh is tried again.
Future<bool> _redonateSceneShortcuts(
  SiriShortcutService service,
  List<Scene> userScenes,
) async {
  var allDonated = true;
  for (final scene in userScenes) {
    if (!await service.donateSceneShortcut(scene)) allDonated = false;
  }
  return allDonated;
}

/// Android: publish the dynamic shortcuts again with the same ids, which
/// updates them (and a pinned shortcut that shares an id) in place. An empty
/// list is never published: that would clear the launcher's shortcuts.
Future<bool> _republishDynamicShortcuts(
  AndroidShortcutService service,
  List<Scene> userScenes,
) async {
  if (userScenes.isEmpty) return true;
  return service.updateShortcuts(userScenes);
}

// ============== Private Handlers ==============

/// Handle Siri Shortcut activation
void _handleSiriShortcut(Ref ref, String activityType, Map<String, dynamic> userInfo) {
  switch (activityType) {
    case SiriActivityTypes.applyScene:
      final sceneId = userInfo['sceneId'] as String?;
      if (sceneId != null) {
        _applySceneById(ref, sceneId);
      }
      break;

    case SiriActivityTypes.powerOn:
      _setPower(ref, true);
      break;

    case SiriActivityTypes.powerOff:
      _setPower(ref, false);
      break;

    case SiriActivityTypes.setBrightness:
      final level = userInfo['level'] as int?;
      if (level != null) {
        _setBrightness(ref, level);
      }
      break;

    case SiriActivityTypes.setColor:
      _setColor(ref, userInfo);
      break;
  }
}

/// Handle Deep Link action
void _handleDeepLinkAction(Ref ref, DeepLinkAction action) {
  switch (action.type) {
    case DeepLinkActionType.powerOn:
      _setPower(ref, true);
      break;

    case DeepLinkActionType.powerOff:
      _setPower(ref, false);
      break;

    case DeepLinkActionType.setBrightness:
      final level = action.params['level'] as int?;
      if (level != null) {
        _setBrightness(ref, level);
      }
      break;

    case DeepLinkActionType.applySceneById:
      final sceneId = action.params['id'] as String?;
      if (sceneId != null) {
        _applySceneById(ref, sceneId);
      }
      break;

    case DeepLinkActionType.applySceneByName:
      final sceneName = action.params['name'] as String?;
      if (sceneName != null) {
        _applySceneByName(ref, sceneName);
      }
      break;

    case DeepLinkActionType.runSchedule:
      _runSchedule(ref);
      break;
  }
}

/// Apply scene by ID
void _applySceneById(Ref ref, String sceneId) {
  debugPrint('Voice: Applying scene by ID: $sceneId');

  final allScenesAsync = ref.read(allScenesProvider);
  allScenesAsync.whenData((scenes) {
    final scene = scenes.firstWhere(
      (s) => s.id == sceneId || s.id.endsWith(sceneId),
      orElse: () => scenes.first,
    );

    ref.read(applySceneProvider)(scene);
  });
}

/// Apply scene by name
void _applySceneByName(Ref ref, String sceneName) {
  debugPrint('Voice: Applying scene by name: $sceneName');

  final allScenesAsync = ref.read(allScenesProvider);
  allScenesAsync.whenData((scenes) {
    // Find scene by exact name match or partial match
    final scene = scenes.firstWhere(
      (s) => s.name.toLowerCase() == sceneName.toLowerCase(),
      orElse: () => scenes.firstWhere(
        (s) => s.name.toLowerCase().contains(sceneName.toLowerCase()),
        orElse: () => scenes.first,
      ),
    );

    ref.read(applySceneProvider)(scene);
  });
}

/// Test seam: the deep-link handler exactly as [DeepLinkService]'s callback
/// runs it.
@visibleForTesting
void debugHandleDeepLinkAction(Ref ref, DeepLinkAction action) =>
    _handleDeepLinkAction(ref, action);

/// Test seam: the Siri shortcut handler exactly as [SiriShortcutService]'s
/// callback runs it.
@visibleForTesting
void debugHandleSiriShortcut(
        Ref ref, String activityType, Map<String, dynamic> userInfo) =>
    _handleSiriShortcut(ref, activityType, userInfo);

/// Set power on/off. Goes through the same [setHousePower] as the Home power
/// circle, so a voice "turn on" relights the channels exactly as a tap does
/// (build 133) and reaches every controller of a multi-controller home.
///
/// `legacyFanOut: false` — outside such a home a shortcut keeps sending to
/// the selected controller only, as it always has.
void _setPower(Ref ref, bool on) {
  debugPrint('Voice: Setting power: $on');

  setHousePower(ref.read, on, legacyFanOut: false);
}

/// Set brightness level. The same [setHouseBrightness] as the Home slider; a
/// spoken level is a settled value, not a drag in progress.
void _setBrightness(Ref ref, int level) {
  debugPrint('Voice: Setting brightness: $level');

  setHouseBrightness(ref.read, level.clamp(0, 255), isFinal: true);
}

/// Set color from Siri shortcut
void _setColor(Ref ref, Map<String, dynamic> userInfo) {
  final r = (userInfo['r'] as num?)?.toInt() ?? 255;
  final g = (userInfo['g'] as num?)?.toInt() ?? 255;
  final b = (userInfo['b'] as num?)?.toInt() ?? 255;
  final w = (userInfo['w'] as num?)?.toInt();
  final colorName = userInfo['colorName'] as String? ?? 'Custom';

  debugPrint('Voice: Setting color to $colorName: RGB($r, $g, $b) W:$w');

  // Ensure lights are on
  ref.read(wledStateProvider.notifier).togglePower(true);

  // Set the color
  ref.read(wledStateProvider.notifier).setColor(Color.fromARGB(255, r, g, b));

  // Set white channel if specified (for RGBW strips)
  if (w != null && w > 0) {
    ref.read(wledStateProvider.notifier).setWarmWhite(w);
  }

  // Update the preset label
  ref.read(activePresetLabelProvider.notifier).setLabelWithFingerprint(colorName, ref.read(wledStateProvider));
}

/// Run the current schedule - applies whatever pattern/action should be active now
Future<void> _runSchedule(Ref ref) async {
  debugPrint('Voice: Running schedule');

  // Find the current scheduled action based on time and day
  final currentSchedule = ref.read(currentScheduledActionProvider);

  if (currentSchedule == null) {
    debugPrint('Voice: No schedule is active right now');
    return;
  }

  final repo = ref.read(wledRepositoryProvider);
  if (repo == null) {
    debugPrint('Voice: No controller connected');
    return;
  }

  debugPrint('Voice: Applying "${currentSchedule.actionLabel}" from schedule "${currentSchedule.timeLabel}"');

  try {
    final action = currentSchedule.actionLabel.trim();
    final actionLower = action.toLowerCase();

    if (actionLower.contains('turn off') || actionLower == 'off') {
      await repo.applyJson({'on': false});
      ref.read(activePresetLabelProvider.notifier).setLabelWithFingerprint('Off (Scheduled)', ref.read(wledStateProvider));
    } else if (actionLower.startsWith('brightness')) {
      final match = RegExp(r'(\d{1,3})%').firstMatch(action);
      final brightness = int.tryParse(match?.group(1) ?? '') ?? 100;
      final bri = (brightness * 255 / 100).round().clamp(0, 255);
      await repo.applyJson({'on': true, 'bri': bri});
      ref.read(activePresetLabelProvider.notifier).setLabelWithFingerprint('Brightness $brightness%', ref.read(wledStateProvider));
    } else if (actionLower.startsWith('pattern')) {
      final idx = action.indexOf(':');
      final patternName = (idx != -1 && idx + 1 < action.length)
          ? action.substring(idx + 1).trim()
          : action.replaceFirst(RegExp(r'^(?i)pattern'), '').trim();

      final library = ref.read(publicPatternLibraryProvider);
      final pattern = library.all.where(
        (p) => p.answersTo(patternName)
      ).firstOrNull;

      if (pattern != null) {
        await ref
            .read(wledStateProvider.notifier)
            .applyToDevice(pattern.toWledPayload(), labelHint: null);
        ref.read(activePresetLabelProvider.notifier).setLabelWithFingerprint(patternName, ref.read(wledStateProvider));

        // Track usage
        ref.trackPatternUsage(pattern: pattern, source: 'voice');
      } else {
        debugPrint('Voice: Pattern "$patternName" not found, applying generic');
        await ref.read(wledStateProvider.notifier).applyToDevice(
            {'on': true, 'bri': 200, 'seg': [{'fx': 0}]}, labelHint: null);
        ref.read(activePresetLabelProvider.notifier).setLabelWithFingerprint(patternName, ref.read(wledStateProvider));
      }
    } else if (actionLower.contains('turn on') || actionLower == 'on') {
      await repo.applyJson({'on': true, 'bri': 200});
      ref.read(activePresetLabelProvider.notifier).setLabelWithFingerprint('On (Scheduled)', ref.read(wledStateProvider));
    } else {
      debugPrint('Voice: Unknown schedule action: $action');
      await repo.applyJson({'on': true});
      ref.read(activePresetLabelProvider.notifier).setLabelWithFingerprint(action, ref.read(wledStateProvider));
    }

    debugPrint('Voice: Successfully applied schedule');
  } catch (e) {
    debugPrint('Voice: Run Schedule failed: $e');
  }
}
