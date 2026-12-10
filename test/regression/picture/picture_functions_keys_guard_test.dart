// test/regression/picture/picture_functions_keys_guard_test.dart
//
// G4 (channel areas plan, Slice 0; audit 2026-12-08 §6.2): the server code
// (functions/src) never references the picture data keys later slices add.
// That data is display-only; no planner, relay or Game Day function may read
// it, so it can never change what a server sends to a controller.
//
// Key names are the ones the audit fixes (§5.0) plus their camelCase forms.
// functions/lib (compiled output) and the rules files are deliberately not
// scanned: Slice 5 adds a rules block on purpose.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const kFunctionsSrc = 'functions/src';

const kPictureKeys = [
  'picture_light_types',
  'picture_areas',
  'area_photos',
  'pictureLightTypes',
  'pictureAreas',
  'areaPhotos',
];

/// The picture keys [source] contains.
List<String> keyHits(String source) => [
      for (final k in kPictureKeys)
        if (source.contains(k)) k,
    ];

List<String> _serverFiles() => Directory(kFunctionsSrc)
    .listSync(recursive: true)
    .whereType<File>()
    .map((f) => f.path.replaceAll(r'\', '/'))
    .where((p) => p.endsWith('.ts') || p.endsWith('.js') || p.endsWith('.json'))
    .toList()
  ..sort();

void main() {
  test('canary: the scanner finds every key in a sample', () {
    for (final k in kPictureKeys) {
      expect(keyHits("const doc = data['$k'];"), [k], reason: k);
    }
  });

  test('functions/src exists and holds TypeScript (the scan is not vacuous)',
      () {
    expect(Directory(kFunctionsSrc).existsSync(), isTrue);
    expect(_serverFiles().where((p) => p.endsWith('.ts')), isNotEmpty);
  });

  test('G4: no server file references a picture data key', () {
    final hits = <String>[
      for (final f in _serverFiles())
        for (final k in keyHits(File(f).readAsStringSync())) '$f: $k',
    ];
    expect(hits, isEmpty,
        reason: 'the picture data is display-only; no server code may read it');
  });
}
