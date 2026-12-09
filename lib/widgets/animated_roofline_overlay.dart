import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nexgen_command/features/ar/ar_preview_providers.dart';
import 'package:nexgen_command/features/design/roofline_config_providers.dart';
import 'package:nexgen_command/features/wled/wled_providers.dart';
import 'package:nexgen_command/models/roofline_mask.dart';
import 'package:nexgen_command/widgets/roofline_light_painter.dart';

/// Animated overlay widget that renders LED light effects on the roofline.
///
/// This widget manages its own animation controller and responds to:
/// - Live WLED device state (colors, effects, brightness)
/// - Per-instance preview overrides via the `previewColors` /
///   `previewEffectId` / `previewSpeed` constructor parameters.
///
/// When a multi-segment RooflineConfiguration exists, renders each segment
/// independently with per-channel color/effect support. Falls back to the
/// single-path RooflineMask for legacy profiles.
class AnimatedRooflineOverlay extends ConsumerStatefulWidget {
  /// Optional override colors for preview mode
  final List<Color>? previewColors;

  /// Optional override effect ID for preview mode
  final int? previewEffectId;

  /// Optional override speed for preview mode
  final int? previewSpeed;

  /// Custom roofline mask (if user has drawn their own)
  final RooflineMask? mask;

  /// Whether the lights should be shown as on
  final bool? forceOn;

  /// Brightness override (0-255)
  final int? brightness;

  /// Target aspect ratio of the display container (width/height).
  /// Used to correctly position roofline when displaying with BoxFit.cover.
  final double? targetAspectRatio;

  /// Image alignment within the container (for BoxFit.cover).
  /// Default is center (0, 0). Range: -1 to 1 for both x and y.
  final Offset imageAlignment;

  /// Whether the image is displayed with BoxFit.cover.
  /// Set to true when the overlay is used with a cover-fitted image.
  final bool useBoxFitCover;

  /// Background color for non-active pixels (default black/off).
  final Color backgroundColor;

  /// Number of consecutive LEDs per color group in repeating patterns.
  final int colorGroupSize;

  /// Number of dark (off) LEDs after each lit group.
  final int spacing;

  /// Optional override palette id for preview mode. Paired with
  /// [previewEffectId] it is what lets the painter draw fx 83 + pal 5 as
  /// contiguous blocks and fx 83 + pal 0 / fx 84 as alternating bands
  /// (`RooflineLightPainter.solidLedColor`). Null in preview mode means
  /// pal 0 — the cycle rendering every caller had before.
  final int? previewPaletteId;

  /// #165 — per-channel power from the last poll (channel index → on). Only
  /// the Home hero passes it; null draws every channel, as every other host
  /// always has. See [RooflineLightPainter.channelPower].
  final Map<int, bool>? channelPower;

  const AnimatedRooflineOverlay({
    super.key,
    this.previewColors,
    this.previewEffectId,
    this.previewPaletteId,
    this.previewSpeed,
    this.mask,
    this.forceOn,
    this.brightness,
    this.targetAspectRatio,
    this.imageAlignment = Offset.zero,
    this.useBoxFitCover = false,
    this.backgroundColor = const Color(0xFF000000),
    this.colorGroupSize = 1,
    this.spacing = 0,
    this.channelPower,
  });

  @override
  ConsumerState<AnimatedRooflineOverlay> createState() => _AnimatedRooflineOverlayState();
}

class _AnimatedRooflineOverlayState extends ConsumerState<AnimatedRooflineOverlay>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 2),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Get live WLED state
    final wledState = ref.watch(wledStateProvider);

    // Get multi-segment configuration if available
    final rooflineConfig = ref.watch(currentRooflineConfigProvider).valueOrNull;
    final hasSegments = rooflineConfig != null &&
        rooflineConfig.segments.isNotEmpty &&
        rooflineConfig.segments.any((s) => s.points.length >= 2);

    // Determine effective values (preview overrides live state)
    List<Color> effectiveColors;
    int effectiveEffectId;
    int effectivePaletteId;
    int effectiveSpeed;
    int effectiveBrightness;
    bool isOn;
    bool effectiveReverse = false;

    if (widget.previewColors != null) {
      effectiveColors = widget.previewColors!;
      effectiveEffectId = widget.previewEffectId ?? 0;
      effectivePaletteId = widget.previewPaletteId ?? 0;
      final rawSpeed = widget.previewSpeed ?? 128;
      effectiveSpeed = (rawSpeed * 0.5).round().clamp(0, 150);
      effectiveBrightness = widget.brightness ?? 255;
      isOn = widget.forceOn ?? true;
    } else {
      effectiveColors = wledState.displayColors;
      effectiveEffectId = wledState.effectId;
      effectivePaletteId = wledState.paletteId;
      effectiveSpeed = (wledState.speed * 0.5).round().clamp(0, 150);
      effectiveBrightness = widget.brightness ?? wledState.brightness;
      isOn = widget.forceOn ?? wledState.isOn;
      effectiveReverse = wledState.reverse;
    }

    // Get mask from widget or provider
    final mask = widget.mask ?? ref.watch(rooflineMaskProvider);

    // Determine if we need animation
    final category = categorizeEffect(effectiveEffectId);
    final needsAnimation = category != EffectCategory.solid;

    // Update animation duration based on speed and effect category
    if (needsAnimation) {
      final duration = speedToDurationForEffect(effectiveSpeed, category);
      if (_controller.duration != duration) {
        _controller.duration = duration;
        if (!_controller.isAnimating) {
          _controller.repeat();
        }
      }
    } else {
      _controller.stop();
    }

    // Build segment path data for the painter if multi-segment config exists
    // §9.1(12): the per-channel pixelMap now persists the traced photo's
    // aspect, so forward it. Before this the overlay could not supply one at
    // all and the painter fell through to `mask?.sourceAspectRatio` — null on
    // every installer-mapped home, which under BoxFit.cover mis-projects the
    // whole trace in release builds (the assert that would have caught it is
    // stripped). The mask stays as the fallback for legacy homes.
    final configAspect =
        rooflineConfig?.sourceAspectRatio ?? mask?.sourceAspectRatio;

    List<SegmentPathData>? segmentPaths;
    if (hasSegments) {
      segmentPaths = rooflineConfig.segments
          .where((s) => s.points.length >= 2)
          .map((s) => SegmentPathData(
                points: s.points,
                channelIndex: s.channelIndex,
                isConnectedToPrevious: s.isConnectedToPrevious,
                overrideColor: s.overrideColor,
                sourceAspectRatio: configAspect,
              ))
          .toList();
    }

    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        return CustomPaint(
          painter: RooflineLightPainter(
            colors: effectiveColors,
            animationPhase: needsAnimation ? _controller.value : 0.0,
            effectId: effectiveEffectId,
            speed: effectiveSpeed,
            intensity: 128,
            mask: mask,
            isOn: isOn,
            brightness: effectiveBrightness,
            targetAspectRatio: widget.targetAspectRatio,
            imageAlignment: widget.imageAlignment,
            useBoxFitCover: widget.useBoxFitCover,
            sourceAspectRatio: configAspect,
            backgroundColor: widget.backgroundColor,
            colorGroupSize: widget.colorGroupSize,
            spacing: widget.spacing,
            paletteId: effectivePaletteId,
            reverse: effectiveReverse,
            segmentPaths: segmentPaths,
            channelPower: widget.channelPower,
          ),
          size: Size.infinite,
        );
      },
    );
  }
}

/// Simplified version for static color preview (no animation)
class StaticRooflineOverlay extends StatelessWidget {
  final List<Color> colors;
  final RooflineMask? mask;
  final int brightness;
  final Color backgroundColor;
  final int colorGroupSize;

  const StaticRooflineOverlay({
    super.key,
    required this.colors,
    this.mask,
    this.brightness = 255,
    this.backgroundColor = const Color(0xFF000000),
    this.colorGroupSize = 1,
  });

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: RooflineLightPainter(
        colors: colors,
        animationPhase: 0.0,
        effectId: 0,
        mask: mask,
        isOn: true,
        brightness: brightness,
        backgroundColor: backgroundColor,
        colorGroupSize: colorGroupSize,
      ),
      size: Size.infinite,
    );
  }
}
