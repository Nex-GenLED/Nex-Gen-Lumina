// codemagic.yaml: the iOS Release workflow builds with a pinned Xcode and a
// pinned CocoaPods, never a floating one.
//
// Build 134 was built with `xcode: latest`, which had moved to Xcode 27.2.
// The Runner does not adopt the UIScene lifecycle, and on iOS 27 UIKit kills
// an app built that way at launch. Build 133 was built with Xcode 26.6 and
// CocoaPods 1.16.2 and opens on iOS 27, so those are the pins.
//
// Text checks, no YAML package (it is not a declared dependency): a workflow
// block is the text between its two-space-indented key and the next one, and
// its environment block is the six-space-indented keys under `environment:`.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _pinnedXcode = '26.6';
const _pinnedCocoaPods = '1.16.2';

/// Values that let Codemagic choose the version on the day of the build.
const _floating = {'latest', 'edge', 'default'};

const _doNotMove =
    'codemagic.yaml, iOS Release workflow: the toolchain pin changed. '
    'Xcode must stay $_pinnedXcode and CocoaPods $_pinnedCocoaPods: '
    'do not move to Xcode 27 until the Runner adopts the UIScene lifecycle '
    '(an Xcode 27 build of this Runner is killed at launch on iOS 27, '
    'as build 134 was).';

final _workflowKey = RegExp(r'^  ([a-z][a-z0-9-]*):\s*$', multiLine: true);

/// The text of workflow [key], from its key line to the next workflow's.
String _workflow(String yaml, String key) {
  final keys = _workflowKey.allMatches(yaml).toList();
  final i = keys.indexWhere((m) => m.group(1) == key);
  if (i < 0) fail('codemagic.yaml has no workflow "$key"');
  return yaml.substring(
      keys[i].start, i + 1 < keys.length ? keys[i + 1].start : yaml.length);
}

/// The lines of [workflow]'s `environment:` block, without the key line.
List<String> _environment(String workflow) {
  final lines = workflow.split('\n').map((l) => l.trimRight()).toList();
  final start = lines.indexOf('    environment:');
  if (start < 0) fail('the workflow has no environment block');
  final block = <String>[];
  for (final line in lines.skip(start + 1)) {
    if (line.isEmpty || line.trimLeft().startsWith('#')) continue;
    if (!line.startsWith('      ')) break;
    block.add(line);
  }
  return block;
}

/// Every value given for [key] directly under `environment:`, with any
/// trailing comment and quotes removed.
List<String> _values(List<String> environment, String key) {
  final entry = RegExp('^      ${RegExp.escape(key)}:(.*)\$');
  return [
    for (final line in environment)
      if (entry.firstMatch(line) case final m?)
        m.group(1)!.split(' #').first.trim().replaceAll(RegExp('["\']'), ''),
  ];
}

void main() {
  final yaml =
      File('codemagic.yaml').readAsStringSync().replaceAll('\r\n', '\n');
  final release = _workflow(yaml, 'ios-workflow');
  final environment = _environment(release);

  test('the workflow under test is iOS Release', () {
    expect(release, contains('    name: iOS Release\n'));
  });

  test('Xcode is pinned to $_pinnedXcode, never a floating version', () {
    final xcode = _values(environment, 'xcode');
    expect(xcode, hasLength(1), reason: _doNotMove);
    expect(_floating, isNot(contains(xcode.single.toLowerCase())),
        reason: _doNotMove);
    expect(xcode.single, _pinnedXcode, reason: _doNotMove);
  });

  test('CocoaPods is pinned to $_pinnedCocoaPods, never a floating version',
      () {
    final cocoapods = _values(environment, 'cocoapods');
    expect(cocoapods, hasLength(1), reason: _doNotMove);
    expect(_floating, isNot(contains(cocoapods.single.toLowerCase())),
        reason: _doNotMove);
    expect(cocoapods.single, _pinnedCocoaPods, reason: _doNotMove);
  });
}
