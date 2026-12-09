// lib/features/schedule/schedule_design_preview.dart
//
// 137 — WHAT A SCHEDULE WILL LOOK LIKE, read from what is stored. The ONE
// reader every schedule surface uses (swatch, strips, read-only sheet).
// Pure: no Riverpod, no repository, no network. Colour conversion is the
// design preview's own rule (colorFromRgbw); "unlit" is its isUnlitRgbw;
// effect names come from WledEffectsCatalog. The dated-entry rules mirror
// what the lease fires (CalendarEntryLeaseManager._synthesizeWledPayload).

import 'dart:ui' show Color;

import 'package:flutter/foundation.dart' show immutable;
import 'package:nexgen_command/data/team_led_colors.dart' show teamLedRgb;
import 'package:nexgen_command/features/design/design_color_summary.dart'
    show colorFromRgbw, isUnlitRgbw;
import 'package:nexgen_command/features/design/per_pixel_payload_guard.dart'
    show payloadCarriesPerPixel;
import 'package:nexgen_command/features/schedule/calendar_entry.dart';
import 'package:nexgen_command/features/schedule/cfg_payload_builder.dart'
    show kNglOffPresetIdCfg, presetForAction;
import 'package:nexgen_command/features/schedule/dated_entry_compose.dart'
    show formatDatedDate, recurrenceCopy;
import 'package:nexgen_command/features/schedule/day_timeline.dart'
    show TimelineEntry, timelineLabelForAction;
import 'package:nexgen_command/features/schedule/design_api_preset.dart'
    show isDesignApiPresetBody;
import 'package:nexgen_command/features/schedule/schedule_models.dart';
import 'package:nexgen_command/features/wled/wled_effects_catalog.dart';
import 'package:nexgen_command/utils/time_format.dart'
    show formatScheduleWindow, formatTime, formatTimeLabel, kTimeFormatDefault;

/// What kind of look a schedule row stores.
enum ScheduleDesignKind {
  /// A stored design: colours and/or an effect.
  design,

  /// Turns the lights off.
  off,

  /// A `Brightness: N%` action, which stores no design of its own.
  brightnessOnly,

  /// React to Music: the effect is picked at sync time.
  musicReactive,

  /// Nothing stored that can be read (a legacy preset-only row, an empty
  /// payload).
  unresolved,
}

/// Distinct colours a preview keeps (a painted gradient can hold hundreds).
const int kScheduleDesignMaxColors = 16;

/// Effect line for a painted (per-pixel) design: its paint entries are fx 0
/// by construction, so "Solid" would be misleading.
const String kScheduleDesignPaintedEffectName = 'Painted design';

@immutable
class ScheduleDesignPreview {
  const ScheduleDesignPreview({
    required this.kind,
    required this.name,
    this.colors = const <Color>[],
    this.hasMoreColors = false,
    this.effectId,
    this.effectName,
    this.effectMakesOwnColors = false,
    this.speed,
    this.intensity,
    this.brightnessPercent,
    this.daysLabel,
    this.whenLabel,
  });

  /// An empty day (no row at all).
  static const ScheduleDesignPreview none =
      ScheduleDesignPreview(kind: ScheduleDesignKind.unresolved, name: '');

  final ScheduleDesignKind kind;

  /// The row's name as the schedule screens show it.
  final String name;

  /// Lit colours, de-duplicated, in paint order, at most
  /// [kScheduleDesignMaxColors].
  final List<Color> colors;

  /// True when the stored design holds more distinct colours than [colors].
  final bool hasMoreColors;

  final int? effectId;
  final String? effectName;

  /// The catalog marks the effect as one that ignores the stored colours
  /// (rainbow, fire, random colours …).
  final bool effectMakesOwnColors;

  /// `sx` / `ix` as stored, 0–255.
  final int? speed;
  final int? intensity;

  /// 0–100; only when the stored data states it.
  final int? brightnessPercent;
  final String? daysLabel;
  final String? whenLabel;

  bool get hasColors => colors.isNotEmpty;
  bool get hasDesignDetails => hasColors || effectName != null;
}

/// The look a stored payload paints, before any action-label rules.
typedef ScheduleDesignLook = ({
  List<Color> colors,
  bool hasMore,
  int? effectId,
  int? speed,
  int? intensity,
});

/// Every lit colour a stored payload paints — every segment (a `seg` map
/// too), its `col` slots and its per-pixel `i` colours — unlit slots dropped,
/// de-duplicated, first-seen order; plus the effect of the first lit segment.
/// A segment stated `on:false` paints nothing.
ScheduleDesignLook scheduleDesignLookOfPayload(
  Map<String, dynamic>? payload, {
  int max = kScheduleDesignMaxColors,
}) {
  final raw = payload?['seg'];
  final segs = raw is List
      ? raw.whereType<Map>().toList()
      : (raw is Map ? <Map>[raw] : const <Map>[]);
  final seen = <int>{};
  final colors = <Color>[];
  var hasMore = false;
  int? effectId;
  int? speed;
  int? intensity;

  // False once the cap is passed: stop reading.
  bool addColor(Object? c) {
    if (c is! List || c.length < 3) return true; // an `i` index, or junk
    final rgbw = <int>[
      for (var k = 0; k < 4; k++)
        (k < c.length && c[k] is num) ? (c[k] as num).toInt().clamp(0, 255) : 0,
    ];
    if (isUnlitRgbw(rgbw)) return true; // black filler / unlit paint base
    final key = (rgbw[0] << 24) | (rgbw[1] << 16) | (rgbw[2] << 8) | rgbw[3];
    if (!seen.add(key)) return true;
    if (colors.length == max) {
      hasMore = true;
      return false;
    }
    colors.add(colorFromRgbw(rgbw));
    return true;
  }

  scan:
  for (final s in segs) {
    if (s['on'] == false) continue;
    final fx = s['fx'];
    if (effectId == null && fx is num) {
      effectId = fx.toInt();
      final sx = s['sx'];
      final ix = s['ix'];
      if (sx is num) speed = sx.toInt().clamp(0, 255);
      if (ix is num) intensity = ix.toInt().clamp(0, 255);
    }
    for (final field in const ['col', 'i']) {
      final list = s[field];
      if (list is! List) continue;
      for (final c in list) {
        if (!addColor(c)) break scan;
      }
    }
  }
  return (
    colors: colors,
    hasMore: hasMore,
    effectId: effectId,
    speed: speed,
    intensity: intensity,
  );
}

int _percentOf255(num v) => (v.clamp(0, 255) * 100 / 255).round();

bool _makesOwnColors(int? fx) =>
    fx != null &&
    WledEffectsCatalog.getById(fx)?.colorBehavior ==
        ColorBehavior.generatesOwnColors;

/// The anchored `Brightness: N%` label — the same pattern the firing side
/// matches (presetForAction), so "Pattern: Brightness Boost" is not it.
final RegExp _kBrightnessAction =
    RegExp(r'^brightness\s*:?\s*(\d{1,3})\s*%?$');

/// The preview of a recurring schedule, from its stored action label and
/// payload.
ScheduleDesignPreview scheduleDesignPreviewForItem(
  ScheduleItem item, {
  String timeFormat = kTimeFormatDefault,
}) {
  final name = timelineLabelForAction(item.actionLabel);
  final days = recurrenceCopy(item.repeatDays);
  final when = formatScheduleWindow(
    item.timeLabel,
    item.hasOffTime ? item.offTimeLabel : null,
    timeFormat: timeFormat,
  );
  ScheduleDesignPreview bare(ScheduleDesignKind kind,
          {int? brightnessPercent}) =>
      ScheduleDesignPreview(
        kind: kind,
        name: name,
        brightnessPercent: brightnessPercent,
        daysLabel: days,
        whenLabel: when,
      );

  final label = item.actionLabel.trim().toLowerCase();
  // React to Music: the sync swaps in a music effect at every sync
  // (schedule_sync.dart, the useAudioReactive block) — no fixed look.
  if (item.useAudioReactive == true || label == 'react to music') {
    return bare(ScheduleDesignKind.musicReactive);
  }
  // Fixed actions, read the way the firing side reads them. A Turn Off that
  // still carries an old design payload is shown as what it says: off.
  if (presetForAction(item.actionLabel) == kNglOffPresetIdCfg) {
    return bare(ScheduleDesignKind.off);
  }
  final bri = _kBrightnessAction.firstMatch(label);
  if (bri != null) {
    final pct = int.tryParse(bri.group(1)!);
    return bare(ScheduleDesignKind.brightnessOnly,
        brightnessPercent: (pct == null || pct > 100) ? null : pct);
  }

  final payload = item.wledPayload;
  if (payload == null || payload.isEmpty) {
    return bare(ScheduleDesignKind.unresolved);
  }
  // A commercial event's revert item stores exactly {'on': false}.
  if (payload['on'] == false) return bare(ScheduleDesignKind.off);

  final look = scheduleDesignLookOfPayload(payload);
  final fx = look.effectId;
  if (look.colors.isEmpty && fx == null) {
    return bare(ScheduleDesignKind.unresolved);
  }
  final painted = item.isDesignApiPreset ||
      isDesignApiPresetBody(payload) ||
      payloadCarriesPerPixel(payload);
  final payloadBri = payload['bri'];
  return ScheduleDesignPreview(
    kind: ScheduleDesignKind.design,
    name: name,
    colors: look.colors,
    hasMoreColors: look.hasMore,
    effectId: painted ? null : fx,
    effectName: painted
        ? kScheduleDesignPaintedEffectName
        : (fx == null ? null : WledEffectsCatalog.getName(fx)),
    effectMakesOwnColors: !painted && _makesOwnColors(fx),
    speed: painted ? null : look.speed,
    intensity: painted ? null : look.intensity,
    brightnessPercent: payloadBri is num ? _percentOf255(payloadBri) : null,
    daysLabel: days,
    whenLabel: when,
  );
}

/// The preview of a one-night (dated) entry: what the lease fires for it.
ScheduleDesignPreview scheduleDesignPreviewForEntry(
  CalendarEntry entry, {
  String timeFormat = kTimeFormatDefault,
}) {
  final name = entry.displayName;
  final date = DateTime.tryParse(entry.dateKey);
  final days = date == null ? entry.dateKey : formatDatedDate(date);
  final when = _entryWhen(entry, timeFormat);
  final pct = entry.brightness.clamp(0, 100);

  // Off exactly when the lease writes its off preset.
  if (entry.patternName.toLowerCase() == 'off' ||
      (entry.color == null && entry.brightness == 0)) {
    return ScheduleDesignPreview(
      kind: ScheduleDesignKind.off,
      name: name,
      daysLabel: days,
      whenLabel: when,
    );
  }

  // +112 — a carried payload fires as stored, at the entry's brightness; the
  // lease reads it only when `seg` is a list.
  final payload = entry.wledPayload;
  if (payload != null && payload['seg'] is List) {
    final look = scheduleDesignLookOfPayload(payload);
    final fx = look.effectId;
    if (look.colors.isNotEmpty || fx != null) {
      return ScheduleDesignPreview(
        kind: ScheduleDesignKind.design,
        name: name,
        colors: look.colors,
        hasMoreColors: look.hasMore,
        effectId: fx,
        effectName: fx == null ? null : WledEffectsCatalog.getName(fx),
        effectMakesOwnColors: _makesOwnColors(fx),
        speed: look.speed,
        intensity: look.intensity,
        brightnessPercent: pct,
        daysLabel: days,
        whenLabel: when,
      );
    }
  }

  // Colour only: the lease fires it as a solid (fx 0), white when unset. A
  // Game Day row's look is its team design, which this entry does not carry,
  // so no effect is claimed for it. Its stored colour is the team's BRAND
  // colour (the calendar paint); the lease sends that colour's LED value
  // (teamLedRgb, for the gameDay tag only), so the preview shows that.
  final gameDay = entry.holdsGameDay;
  final color = entry.color ?? const Color(0xFFFFFFFF);
  final List<Color> colors;
  if (entry.sourceTag == CalendarEntrySourceTag.gameDay) {
    final rgbw = teamLedRgb(color.toARGB32()).toRgbw();
    colors = isUnlitRgbw(rgbw) ? const <Color>[] : [colorFromRgbw(rgbw)];
  } else {
    colors = [color];
  }
  return ScheduleDesignPreview(
    kind: ScheduleDesignKind.design,
    name: name,
    colors: colors,
    effectId: gameDay ? null : 0,
    effectName: gameDay ? null : WledEffectsCatalog.getName(0),
    brightnessPercent: pct,
    daysLabel: days,
    whenLabel: when,
  );
}

/// The preview of one day-timeline row (recurring or dated).
ScheduleDesignPreview scheduleDesignPreviewForTimelineEntry(
  TimelineEntry e, {
  String timeFormat = kTimeFormatDefault,
}) {
  final recurring = e.recurring;
  if (recurring != null) {
    return scheduleDesignPreviewForItem(recurring, timeFormat: timeFormat);
  }
  final dated = e.dated;
  if (dated != null) {
    return scheduleDesignPreviewForEntry(dated, timeFormat: timeFormat);
  }
  return ScheduleDesignPreview(
      kind: ScheduleDesignKind.unresolved, name: e.label);
}

/// "6:00 PM → 11:00 PM"; an open-ended row states its end condition, never a
/// clock end (A1).
String? _entryWhen(CalendarEntry e, String timeFormat) {
  final on = e.onTime;
  if (on == null) return null;
  final start = formatTimeLabel(on, timeFormat: timeFormat);
  if (e.isOpenEnded) {
    final end = e.endConditionLabel(
        formatTime: (d) => formatTime(d, timeFormat: timeFormat));
    return '$start → $end';
  }
  final off = e.offTime;
  if (off == null || off.isEmpty) return start;
  return '$start → ${formatTimeLabel(off, timeFormat: timeFormat)}';
}
