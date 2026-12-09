// test/regression/picture/picture_ai_prompt_identity_test.dart
//
// G3 (channel areas plan, Slice 0; audit 2026-12-08 §6.2): the AI roofline
// prompt is byte-identical with and without the picture data later slices
// add (a light type per channel, areas on the house photo). That data is for
// the house picture only; it must never change what the model is told.
//
// The builder is LuminaBrain._buildRooflineContext (lumina_brain.dart), the
// one roofline block every AI context and the system prompt use. The expected
// text below was derived by hand from that builder at build-136; with lib
// untouched it must match on the first run. If a later change to the builder
// is intended, update these constants on purpose.
//
// Fixtures are copied (not imported) from
// test/features/ai/roofline_context_snapshot_test.dart: three buses of
// 162 / 128 / 100 with a peak at the end of bus 3. Nothing here is a real
// account or controller.

import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/features/ai/lumina_brain.dart';
import 'package:nexgen_command/models/roofline_configuration.dart';
import 'package:nexgen_command/models/roofline_segment.dart';

final _now = DateTime(2026, 11, 5);
const _counts = {0: 162, 1: 128, 2: 100};

RooflineConfiguration _bare() => RooflineConfiguration(
      id: 'ctl-a',
      name: 'Roof',
      createdAt: _now,
      updatedAt: _now,
      totalChannelCount: 3,
      controllerId: 'ctl-a',
      segments: const [
        RooflineSegment(
            id: 'a', name: 'Front run', pixelCount: 162, channelIndex: 0),
        RooflineSegment(
            id: 'b', name: 'Side run', pixelCount: 128, channelIndex: 1),
        RooflineSegment(
            id: 'c', name: 'Garage run', pixelCount: 90, channelIndex: 2),
        RooflineSegment(
            id: 'p',
            name: 'Garage peak',
            pixelCount: 10,
            startPixel: 90,
            channelIndex: 2,
            type: SegmentType.peak),
      ],
    ).withChannelPixelCounts(_counts);

/// The same house with an architectural role, a location, an anchor and a
/// prominent segment, so every optional line of the block is exercised.
RooflineConfiguration _rich() => RooflineConfiguration(
      id: 'ctl-a',
      name: 'Roof',
      createdAt: _now,
      updatedAt: _now,
      totalChannelCount: 3,
      controllerId: 'ctl-a',
      segments: const [
        RooflineSegment(
            id: 'a', name: 'Front run', pixelCount: 162, channelIndex: 0),
        RooflineSegment(
            id: 'b',
            name: 'Side run',
            pixelCount: 128,
            channelIndex: 1,
            architecturalRole: ArchitecturalRole.eave,
            location: 'front'),
        RooflineSegment(
            id: 'c', name: 'Garage run', pixelCount: 90, channelIndex: 2),
        RooflineSegment(
            id: 'p',
            name: 'Garage peak',
            pixelCount: 10,
            startPixel: 90,
            channelIndex: 2,
            type: SegmentType.peak,
            anchorPixels: [5],
            isProminent: true),
      ],
    ).withChannelPixelCounts(_counts);

const _guidance = 'ROOFLINE-AWARE PATTERN GUIDANCE:\n'
    '- User can request patterns by architectural feature (e.g., "light the peaks")\n'
    '- For downlighting effects, ensure corners and peaks are always lit\n'
    '- Chase effects should flow naturally along the roofline direction\n'
    '- Use anchor points as accent areas for special colors\n'
    '- Peak segments are great focal points for holiday themes\n'
    '- Symmetry suggestions: mirror patterns across the main peak when possible\n'
    '- Prominent segments should be prioritized in design suggestions\n';

const _bareText = 'ROOFLINE INSTALLATION:\n'
    '- Total LED Count: 390\n'
    '- Number of Segments: 4\n'
    '- Hardware channels: 3 (162, 128, 100 LEDs)\n'
    '- Segment Types: 3 horizontal runs, 1 peak\n'
    '\n'
    'Segments (in order from LED #0):\n'
    '  Front run (horizontal run): LEDs 0-161 (162 pixels)\n'
    '  Side run (horizontal run): LEDs 162-289 (128 pixels)\n'
    '  Garage run (horizontal run): LEDs 290-379 (90 pixels)\n'
    '  Garage peak (peak): LEDs 380-389 (10 pixels)\n'
    '\n'
    '$_guidance';

const _richText = 'ROOFLINE INSTALLATION:\n'
    '- Total LED Count: 390\n'
    '- Number of Segments: 4\n'
    '- Hardware channels: 3 (162, 128, 100 LEDs)\n'
    '- Segment Types: 3 horizontal runs, 1 peak\n'
    '- Architectural Features: 1 eaves\n'
    '- Accent Points (corners/peaks): 1\n'
    '\n'
    'Segments (in order from LED #0):\n'
    '  Front run (horizontal run): LEDs 0-161 (162 pixels)\n'
    '  Side run [Eave] - front: LEDs 162-289 (128 pixels)\n'
    '  Garage run (horizontal run): LEDs 290-379 (90 pixels)\n'
    '  Garage peak (peak): LEDs 380-389 (10 pixels) [1 anchors] *PROMINENT*\n'
    '\n'
    '$_guidance';

/// G3 hook: the config as it would load with the picture data present.
/// EMPTY (identity) until a slice adds data; each slice that adds a key
/// fills it.
RooflineConfiguration _withPictureData(RooflineConfiguration c) => c;

String _build(RooflineConfiguration c) => LuminaBrain.buildRooflineContext(c);

void main() {
  test('the bare house gives exactly today\'s roofline block', () {
    expect(_build(_bare()), _bareText);
  });

  test('the rich house gives exactly today\'s roofline block', () {
    expect(_build(_rich()), _richText);
  });

  test('G3: the picture data changes no byte of the prompt', () {
    for (final c in [_bare(), _rich()]) {
      expect(_build(_withPictureData(c)), _build(c));
    }
  });

  test(
      'loader ignores unknown keys (hook; the picture data lives on the '
      'controller doc, not in this config)', () {
    final json = _rich().toJson();
    final withKeys = <String, dynamic>{
      ...json,
      'picture_light_types': {
        '0': 'puck',
        '1': 'cob_diffused',
        '2': 'landscape_point',
      },
      'picture_areas': ['front'],
    };
    String load(Map<String, dynamic> j) => _build(
        RooflineConfiguration.fromJson('ctl-a', j).withChannelPixelCounts(_counts));
    expect(load(withKeys), load(json));
  });

  test('the prompt names no controller record', () {
    for (final c in [_bare(), _rich()]) {
      expect(_build(c), isNot(contains('ctl-a')));
    }
  });
}
