// test/helpers/painter_pins.dart
//
// Committed draw-call pins (Slice 0 of the channel-areas plan): one text file
// per case under test/widgets/painter_pins/, holding a RecordingCanvas log
// (recording_canvas.dart), one call per line.
//
// Regenerating a pin is a deliberate act, behind its own variable so a
// LUMINA_WRITE_GOLDEN=1 run can never rewrite one:
//   LUMINA_WRITE_PAINTER_PINS=1 TZ=UTC0 flutter test <the pin test>

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const kPainterPinsDir = 'test/widgets/painter_pins';
const kWritePainterPinsEnv = 'LUMINA_WRITE_PAINTER_PINS';

/// [log] must equal the committed pin [name]. With LUMINA_WRITE_PAINTER_PINS=1
/// the pin is written instead and the test reported skipped (a run that only
/// writes proves nothing).
void expectMatchesPin(String name, List<String> log) {
  final file = File('$kPainterPinsDir/$name.txt');
  final text = '${log.join('\n')}\n';
  if (Platform.environment[kWritePainterPinsEnv] == '1') {
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(text);
    markTestSkipped('painter pin written: ${file.path}');
    return;
  }
  expect(file.existsSync(), isTrue,
      reason: 'pin missing: ${file.path} (write it on purpose with '
          '$kWritePainterPinsEnv=1)');
  final pinned = file.readAsStringSync().replaceAll('\r\n', '\n');
  if (pinned == text) return;
  final actual = File('build/painter_pins_actual/$name.txt')
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(text);
  final want = pinned.split('\n');
  final got = text.split('\n');
  var i = 0;
  while (i < want.length && i < got.length && want[i] == got[i]) {
    i++;
  }
  fail('drawing changed for pin "$name" at call #$i\n'
      '  pinned: ${i < want.length ? want[i] : '<end>'}\n'
      '  now:    ${i < got.length ? got[i] : '<end>'}\n'
      '  (${want.length - 1} pinned calls, ${got.length - 1} now; '
      'full log: ${actual.path})');
}
