// test/regression/picture/picture_source_guard_test.dart
//
// G2 (channel areas plan, Slice 0; audit 2026-12-08 §6.2): the source and
// import guard for the display-only picture code that later slices add under
// lib/features/picture/.
//
//  (a) No command file may import lib/features/picture/. What the house
//      picture shows must never feed what is sent.
//  (b) Nothing under lib/features/picture/ may name a command-path symbol:
//      choosing an area to LOOK at it must never narrow, retarget or send.
//
// A text guard misses indirect calls, so it is always paired with G1 (the
// wire-identity pass in test/regression/single_controller_guard_test.dart).
// Modelled on test/features/ai/lumina_surfaces_source_guard_test.dart and the
// branding guard's file walker.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const kPictureDir = 'lib/features/picture/';

/// (a) Command folders: every .dart file under them.
const kCommandDirs = [
  'lib/features/wled',
  'lib/features/game_day',
  'lib/features/neighborhood',
  // Beyond the audit's list (review of Slice 0): scenes apply to the
  // selected controller.
  'lib/features/scenes',
];

/// (a) Command files picked by name prefix inside a folder (not recursive).
const kCommandGlobs = {
  // smart_preset_apply / _logic / _models.
  'lib/features/design/smart_presets': 'smart_preset_',
  // The Game Day autopilot (config, providers, service).
  'lib/features/autopilot': 'game_day_',
};

/// (a) Single command files.
const kCommandFiles = [
  'lib/shared/house_power.dart',
  'lib/shared/house_controllers.dart',
  'lib/shared/apply_blocked_reason.dart',
  'lib/features/ai/lumina_channel_apply.dart',
  'lib/features/design/apply_saved_design.dart',
  'lib/features/design/manual_editor/design_apply.dart',
  'lib/features/favorites/favorite_apply.dart',
  'lib/features/schedule/schedule_sync.dart',
  'lib/features/schedule/design_api_preset.dart',
  'lib/features/ai/lumina_brain.dart',
  'lib/services/segment_pattern_generator.dart',
  'lib/features/design/services/pattern_composer.dart',
  'lib/services/wled_config_pusher.dart',
  // Beyond the audit's list (review of Slice 0): other files that send.
  // The channel on/off chips are reused unchanged by the area view, so they
  // stay picture-free too.
  'lib/features/dashboard/widgets/channel_power_controls.dart',
  'lib/features/schedule/pattern_preset_fanout.dart',
  'lib/features/schedule/calendar_entry_lease_manager.dart',
  'lib/features/schedule/schedule_enforcement.dart',
  'lib/features/schedule/sunrise_off_service.dart',
];

/// (b) Nothing under lib/features/picture/ may contain these (comments too,
/// on purpose: reword the comment).
const kForbiddenInPicture = [
  'selectedChannelIdsProvider.notifier',
  'saveParticipationOverride',
  'controllerSelectionProvider',
  '.use(',
  'rooflineTargetControllerIdProvider',
  'livePreviewEnabledProvider',
  'applyLocalPreview',
  'applyPreviewSync',
  'applyPayloadWithLabel',
  'wledRepositoryProvider',
  'controllerRepositoryProvider',
  'invalidate(channelPowerStatesProvider',
  'invalidate(deviceHardwareConfigProvider',
  'setChannelPower',
  'renameSegment',
];

final _directive = RegExp(
  r'''^\s*(?:import|export|part)\s+['"]([^'"]+)['"]''',
  multiLine: true,
);

/// The lib/ path [uri] names when written in [fromFile], or null for dart:
/// and other packages.
String? resolveLibPath(String fromFile, String uri) {
  const pkg = 'package:nexgen_command/';
  if (uri.startsWith(pkg)) return 'lib/${uri.substring(pkg.length)}';
  if (uri.contains(':')) return null;
  final p = Uri.parse('file:///$fromFile').resolve(uri).path;
  return p.startsWith('/') ? p.substring(1) : p;
}

/// The import/export/part URIs in [source] that reach lib/features/picture/.
List<String> pictureImports(String fromFile, String source) => [
      for (final m in _directive.allMatches(source))
        if ((resolveLibPath(fromFile, m[1]!) ?? '').startsWith(kPictureDir))
          m[1]!,
    ];

/// The forbidden command-path strings [source] contains.
List<String> forbiddenHits(String source) => [
      for (final s in kForbiddenInPicture)
        if (source.contains(s)) s,
    ];

String _rel(FileSystemEntity e) => e.path.replaceAll(r'\', '/');

List<String> _dartFilesUnder(String dir) => Directory(dir)
    .listSync(recursive: true)
    .whereType<File>()
    .map(_rel)
    .where((p) => p.endsWith('.dart'))
    .toList()
  ..sort();

List<String> _globFiles(String dir, String prefix) => Directory(dir)
    .listSync()
    .whereType<File>()
    .map(_rel)
    .where((p) => p.split('/').last.startsWith(prefix) && p.endsWith('.dart'))
    .toList()
  ..sort();

List<String> _commandFiles() => [
      for (final d in kCommandDirs) ..._dartFilesUnder(d),
      for (final g in kCommandGlobs.entries) ..._globFiles(g.key, g.value),
      ...kCommandFiles,
    ];

void main() {
  group('G2 canaries (neither scanner may rot into checking nothing)', () {
    test('a package import of the picture folder is caught', () {
      expect(
          pictureImports('lib/features/wled/x.dart',
              "import 'package:nexgen_command/features/picture/a.dart';"),
          ['package:nexgen_command/features/picture/a.dart']);
    });

    test('a relative import from a sibling feature is caught', () {
      expect(
          pictureImports(
              'lib/features/wled/x.dart', "import '../picture/a.dart';"),
          ['../picture/a.dart']);
    });

    test('a relative import from lib/shared is caught', () {
      expect(
          pictureImports('lib/shared/house_power.dart',
              "import '../features/picture/a.dart';"),
          ['../features/picture/a.dart']);
    });

    test('an export is caught', () {
      expect(
          pictureImports('lib/features/wled/x.dart',
              "export 'package:nexgen_command/features/picture/a.dart';"),
          hasLength(1));
    });

    test('a folder that only starts with the same word is not caught', () {
      expect(
          pictureImports('lib/features/wled/x.dart',
              "import 'package:nexgen_command/features/pictures_other/a.dart';"),
          isEmpty);
    });

    test('every forbidden string is found in a sample that contains it', () {
      for (final s in kForbiddenInPicture) {
        expect(forbiddenHits('final x = 1; // $s here'), contains(s),
            reason: s);
      }
    });
  });

  test('every listed command file and folder exists', () {
    for (final f in kCommandFiles) {
      expect(File(f).existsSync(), isTrue, reason: 'missing: $f');
    }
    for (final d in kCommandDirs) {
      expect(_dartFilesUnder(d), isNotEmpty, reason: 'no .dart under $d');
    }
    for (final g in kCommandGlobs.entries) {
      expect(_globFiles(g.key, g.value), isNotEmpty,
          reason: 'no ${g.value}*.dart in ${g.key}');
    }
  });

  test('(a) no command file imports lib/features/picture/', () {
    final hits = <String>[
      for (final f in _commandFiles())
        for (final uri in pictureImports(f, File(f).readAsStringSync()))
          '$f: $uri',
    ];
    expect(hits, isEmpty,
        reason: 'what the house picture shows must never feed what is sent');
  });

  test(
      '(b) lib/features/picture/ names no command-path symbol (absent at '
      'Slice 0: nothing to scan)', () {
    final dir = Directory('lib/features/picture');
    if (!dir.existsSync()) {
      // A pass, not a skip: the first slice that creates the folder makes
      // this check live automatically.
      expect(dir.existsSync(), isFalse);
      return;
    }
    final hits = <String>[
      for (final f in _dartFilesUnder(dir.path))
        for (final s in forbiddenHits(File(f).readAsStringSync())) '$f: $s',
    ];
    expect(hits, isEmpty,
        reason: 'viewing the picture must never narrow, retarget or send');
  });
}
