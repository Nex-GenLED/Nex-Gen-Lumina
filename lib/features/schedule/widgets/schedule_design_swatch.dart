// lib/features/schedule/widgets/schedule_design_swatch.dart
//
// 137 — ONE design swatch for every schedule surface. Renders the design's
// real colours as blocks on a mini strip (the existing PixelStripPreview,
// static), and a tap opens a READ-ONLY sheet: name, effect, every colour,
// speed / intensity / brightness where stored, days and times. No writes, no
// controller contact, no providers — it takes a resolved preview only
// (schedule_design_preview.dart).

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:nexgen_command/features/ai/light_effect_animator.dart'
    show EffectType, effectTypeFromWledId;
import 'package:nexgen_command/features/ai/pixel_strip_preview.dart';
import 'package:nexgen_command/features/schedule/schedule_design_preview.dart';
import 'package:nexgen_command/theme.dart';

/// Smallest and largest dot radius in a swatch strip.
const double kScheduleSwatchMinDotRadius = 2.2;
const double kScheduleSwatchMaxDotRadius = 3.0;

/// Most dots a swatch strip spreads a few colours over (a design with more
/// colours than fit gets one dot per colour: scheduleSwatchStripLayout).
const int kScheduleSwatchMaxDots = 12;

const String kScheduleDesignNoDetails =
    'No design details are available for this schedule.';

const String kScheduleDesignOwnColorsNote =
    'This effect makes its own colors, so these colors may not all show.';

/// Dot radius for a swatch [height]: a little larger in a tall box, never so
/// large that a narrow swatch holds only one or two dots.
double scheduleSwatchDotRadius(double height) =>
    (height * 0.07).clamp(kScheduleSwatchMinDotRadius,
        kScheduleSwatchMaxDotRadius);

/// Dots that fit [width] at [radius]: PixelStripPreview pads 3r a side
/// (pixel_strip_preview.dart, computePixelPositions) and spaces dots evenly
/// over the rest; keep centres >= 2.6r apart so neighbours never touch.
int scheduleSwatchDotCount(double width, double radius) {
  final usable = width - 6 * radius;
  if (usable <= 0) return 2;
  return ((usable / (2.6 * radius)).floor() + 1).clamp(2, kScheduleSwatchMaxDots);
}

/// The dots a strip swatch [width] x [height] draws for [colorCount]
/// colours. Normally as many as fit at the height's radius; when the design
/// holds more colours than that, one dot per colour, the radius shrunk by the
/// same spacing rule (width - 6r >= (n - 1) x 2.6r) so every colour still
/// fits and none is dropped.
({int dots, double radius}) scheduleSwatchStripLayout(
    double width, double height, int colorCount) {
  final radius = scheduleSwatchDotRadius(height);
  final dots = scheduleSwatchDotCount(width, radius);
  if (colorCount <= dots) return (dots: dots, radius: radius);
  final fit = width / (6 + 2.6 * (colorCount - 1));
  return (dots: colorCount, radius: math.min(radius, fit));
}

/// [colors] as contiguous blocks over [dots] (PixelRenderer cycles its list,
/// so a list of exactly [dots] entries paints one dot each). The swatch
/// always asks for at least one dot per colour (scheduleSwatchStripLayout);
/// more colours than dots → the first [dots], one each.
List<Color> scheduleSwatchBlocks(List<Color> colors, int dots) {
  if (colors.isEmpty || dots <= 0) return const <Color>[];
  final shown = colors.length > dots ? colors.sublist(0, dots) : colors;
  return [for (var k = 0; k < dots; k++) shown[k * shown.length ~/ dots]];
}

/// The neutral icon a swatch shows when there are no colours to draw.
IconData scheduleSwatchIconFor(ScheduleDesignKind kind) => switch (kind) {
      ScheduleDesignKind.off => Icons.power_off_outlined,
      ScheduleDesignKind.brightnessOnly => Icons.brightness_6_rounded,
      ScheduleDesignKind.musicReactive => Icons.graphic_eq_rounded,
      ScheduleDesignKind.design => Icons.auto_awesome_rounded,
      ScheduleDesignKind.unresolved => Icons.lightbulb_outline_rounded,
    };

/// The sentence the read-only sheet shows for a row with no colours to list,
/// or null when the colours speak for themselves.
String? scheduleDesignSheetNote(ScheduleDesignPreview p) => switch (p.kind) {
      ScheduleDesignKind.off =>
        'Turns the lights off. $kScheduleDesignNoDetails',
      // A Brightness schedule fires a brightness preset, which carries a
      // stored look of its own, so no claim is made about what shows.
      ScheduleDesignKind.brightnessOnly =>
        'Turns the lights on at a set brightness. $kScheduleDesignNoDetails',
      ScheduleDesignKind.musicReactive =>
        'Plays a music-reactive effect chosen when your schedules sync, when '
            'your lights support it. No fixed design is shown here.',
      ScheduleDesignKind.unresolved => kScheduleDesignNoDetails,
      ScheduleDesignKind.design =>
        p.hasColors ? null : 'No fixed colors are stored for this effect.',
    };

enum ScheduleSwatchStyle {
  /// A mini PixelStripPreview (static) — every surface with room for dots.
  strip,

  /// Colour blocks on a thin line — the 4 pt week-cell bar, which cannot hold
  /// a row of dots. Same colours, same block order.
  bar,
}

/// The schedule design swatch: the design's colours as a mini strip, and a
/// tap that opens [showScheduleDesignSheet].
class ScheduleDesignSwatch extends StatelessWidget {
  const ScheduleDesignSwatch({
    super.key,
    required this.preview,
    this.width = 44,
    this.height = 28,
    this.style = ScheduleSwatchStyle.strip,
    this.interactive = true,
  });

  final ScheduleDesignPreview preview;

  /// Ignored for [ScheduleSwatchStyle.bar] (fills its parent's width).
  final double width;
  final double height;
  final ScheduleSwatchStyle style;

  /// False on surfaces whose own tap must win (the week cell).
  final bool interactive;

  @override
  Widget build(BuildContext context) {
    final Widget face = switch (style) {
      ScheduleSwatchStyle.bar => _bar(),
      ScheduleSwatchStyle.strip => preview.hasColors ? _strip() : _neutral(),
    };
    if (!interactive) return face;
    return Semantics(
      button: true,
      label: 'Show colors and effect for ${preview.name}',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => showScheduleDesignSheet(context, preview),
        child: face,
      ),
    );
  }

  Widget _strip() {
    final layout =
        scheduleSwatchStripLayout(width, height, preview.colors.length);
    return SizedBox(
      width: width,
      height: height,
      child: PixelStripPreview(
        colors: scheduleSwatchBlocks(preview.colors, layout.dots),
        pixelCount: layout.dots,
        pixelRadius: layout.radius,
        animate: false,
        height: height,
        borderRadius: 8,
      ),
    );
  }

  Widget _neutral() => Container(
        width: width,
        height: height,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: NexGenPalette.gunmetal90,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: NexGenPalette.line),
        ),
        child: Icon(scheduleSwatchIconFor(preview.kind),
            size: math.min(width, height) * 0.5,
            color: NexGenPalette.textMedium),
      );

  Widget _bar() {
    final colors = preview.colors;
    if (colors.isEmpty) {
      return Container(
        height: height,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(2),
          color: NexGenPalette.line,
        ),
      );
    }
    // Every colour the preview holds (at most kScheduleDesignMaxColors), one
    // block each.
    return Container(
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(2),
        boxShadow: [
          BoxShadow(color: colors.first.withValues(alpha: 0.6), blurRadius: 4),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(2),
        // Stretch: a childless ColoredBox in a centred Row would be 0 high.
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final c in colors) Expanded(child: ColoredBox(color: c)),
          ],
        ),
      ),
    );
  }
}

/// The read-only design sheet. Root navigator + scroll-controlled + dock band,
/// exactly like showScheduleDetailSheetForEntry (my_schedule_page.dart,
/// pinned by entry_detail_sheet_nav_bar_test.dart).
Future<void> showScheduleDesignSheet(
    BuildContext context, ScheduleDesignPreview preview) {
  final callerInset = navBarTotalHeight(context);
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) {
      final mq = MediaQuery.of(ctx);
      final hasDock = callerInset > mq.padding.bottom + 0.5;
      final dockBand = hasDock ? callerInset : 0.0;
      return Padding(
        padding: EdgeInsets.only(bottom: dockBand),
        child: ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: mq.size.height - mq.padding.top - 24 - dockBand),
          child: ScheduleDesignSheetBody(
            preview: preview,
            bottomInset: hasDock ? 0.0 : mq.padding.bottom,
          ),
        ),
      );
    },
  );
}

String _pct255(int v) => '${(v * 100 / 255).round()}%';

/// The body of the read-only design sheet. Display only: its one button
/// closes the sheet.
class ScheduleDesignSheetBody extends StatelessWidget {
  const ScheduleDesignSheetBody(
      {super.key, required this.preview, this.bottomInset = 0});

  final ScheduleDesignPreview preview;
  final double bottomInset;

  @override
  Widget build(BuildContext context) {
    final p = preview;
    final note = scheduleDesignSheetNote(p);
    final effectName = p.effectName;
    final fx = p.effectId;
    final sx = p.speed;
    final ix = p.intensity;
    final bri = p.brightnessPercent;
    final days = p.daysLabel;
    final when = p.whenLabel;
    return Container(
      padding: const EdgeInsets.only(top: 12),
      decoration: BoxDecoration(
        color: NexGenPalette.matteBlack,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        border: Border.all(color: NexGenPalette.line),
      ),
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 16 + bottomInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: NexGenPalette.textMedium.withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Text(p.name,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    color: NexGenPalette.textHigh,
                    fontWeight: FontWeight.w800)),
            if (effectName != null) ...[
              const SizedBox(height: 4),
              Text(effectName,
                  style: const TextStyle(
                      color: NexGenPalette.cyan,
                      fontSize: 13,
                      fontWeight: FontWeight.w600)),
            ],
            const SizedBox(height: 16),
            if (p.hasColors) ...[
              // Animated, with the stored effect: the "what plays" view.
              PixelStripPreview(
                colors: p.colors,
                effectType:
                    fx == null ? EffectType.solid : effectTypeFromWledId(fx),
                speed: sx == null ? 0.5 : sx / 255.0,
                pixelCount: 32,
                height: 44,
                borderRadius: 10,
              ),
              const SizedBox(height: 14),
              const Text('COLORS',
                  style: TextStyle(
                      color: NexGenPalette.textMedium,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1.0)),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (var i = 0; i < p.colors.length; i++)
                  _ColorChip(
                    key: ValueKey('schedule-design-color-$i'),
                    color: p.colors[i],
                    label: 'Color ${i + 1} of ${p.colors.length}',
                  ),
              ]),
              if (p.hasMoreColors) ...[
                const SizedBox(height: 6),
                const Text('This design has more colors than shown here.',
                    style: TextStyle(
                        color: NexGenPalette.textMedium, fontSize: 11)),
              ],
              if (p.effectMakesOwnColors) ...[
                const SizedBox(height: 6),
                const Text(kScheduleDesignOwnColorsNote,
                    style: TextStyle(
                        color: NexGenPalette.textMedium, fontSize: 11)),
              ],
              const SizedBox(height: 16),
            ],
            if (note != null) ...[
              Text(note,
                  style: const TextStyle(
                      color: NexGenPalette.textMedium,
                      fontSize: 13,
                      height: 1.35)),
              const SizedBox(height: 16),
            ],
            if (sx != null)
              _SheetRow(
                  icon: Icons.speed_rounded, label: 'Speed', value: _pct255(sx)),
            if (ix != null)
              _SheetRow(
                  icon: Icons.tune_rounded,
                  label: 'Intensity',
                  value: _pct255(ix)),
            if (bri != null)
              _SheetRow(
                  icon: Icons.brightness_6_rounded,
                  label: 'Brightness',
                  value: '$bri%'),
            if (days != null)
              _SheetRow(
                  icon: Icons.calendar_today_rounded,
                  label: 'Days',
                  value: days),
            if (when != null)
              _SheetRow(
                  icon: Icons.schedule_rounded, label: 'Time', value: when),
            const SizedBox(height: 4),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => Navigator.of(context).maybePop(),
                child: const Text('Close'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ColorChip extends StatelessWidget {
  const _ColorChip({super.key, required this.color, required this.label});
  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) => Semantics(
        label: label,
        child: Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: Colors.white.withValues(alpha: 0.25)),
            boxShadow: [
              BoxShadow(color: color.withValues(alpha: 0.35), blurRadius: 6),
            ],
          ),
        ),
      );
}

class _SheetRow extends StatelessWidget {
  const _SheetRow(
      {required this.icon, required this.label, required this.value});
  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 16, color: NexGenPalette.textMedium),
            const SizedBox(width: 8),
            Text(label,
                style: const TextStyle(
                    fontSize: 12, color: NexGenPalette.textMedium)),
            const SizedBox(width: 12),
            Expanded(
              child: Text(value,
                  textAlign: TextAlign.end,
                  style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: NexGenPalette.textHigh)),
            ),
          ],
        ),
      );
}
