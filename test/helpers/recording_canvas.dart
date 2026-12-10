// test/helpers/recording_canvas.dart
//
// A Canvas that logs EVERY call it receives, in order, one line per call, with
// the call's geometry and its whole Paint. The roofline pins (Slice 0 of the
// channel-areas plan) compare these logs. Text, not PNGs: rasterised output
// drifts between Flutter 3.41.2 and 3.47.9; these lines do not.
//
// Line shapes:
//   save | restore | translate x,y | scale sx,sy | rotate r
//   circle x,y rR | <paint>         line x1,y1 x2,y2 | <paint>
//   rect|oval|rrect l,t,r,b | <paint>
//   path l,t,r,b lenL cN | <paint>  (bounds, total length 1dp, contour count)
//   UNRECORDED <member>             (any Canvas call not listed below)
// <paint> = aarrggbb style wW cap shader mask blend [extras]
//   shader: none | gradient | image | other. dart:ui gradients are opaque, so
//           a gradient's colours are NOT logged; hue is pinned by the
//           painter's own solidLedColor tests, the lens pass's alpha, and
//           the hue pins in roofline_painter_pins_test.dart (solid branch
//           only: no chase hue is pinned).
//   mask:   - | MaskFilter.toString() (same text on both SDKs)
//   extras: only when not the default: aa:off, join:x, colorFilter,
//           imageFilter, invert
// Doubles: toStringAsFixed(2); -0.00 prints 0.00.

import 'dart:ui';

String _f(double v) {
  final s = v.toStringAsFixed(2);
  return s == '-0.00' ? '0.00' : s;
}

String _pt(Offset o) => '${_f(o.dx)},${_f(o.dy)}';

String _box(Rect r) =>
    '${_f(r.left)},${_f(r.top)},${_f(r.right)},${_f(r.bottom)}';

String _argb(Color c) => c.toARGB32().toRadixString(16).padLeft(8, '0');

/// The whole Paint, defaults included; extras only when set.
String describePaint(Paint p) {
  final shader = p.shader;
  final String shaderType;
  if (shader == null) {
    shaderType = 'none';
  } else if (shader is Gradient) {
    shaderType = 'gradient';
  } else if (shader is ImageShader) {
    shaderType = 'image';
  } else {
    shaderType = 'other';
  }
  return <String>[
    _argb(p.color),
    p.style.name,
    'w${_f(p.strokeWidth)}',
    p.strokeCap.name,
    shaderType,
    p.maskFilter?.toString() ?? '-',
    p.blendMode.name,
    if (!p.isAntiAlias) 'aa:off',
    if (p.strokeJoin != StrokeJoin.miter) 'join:${p.strokeJoin.name}',
    if (p.colorFilter != null) 'colorFilter',
    if (p.imageFilter != null) 'imageFilter',
    if (p.invertColors) 'invert',
  ].join(' ');
}

/// Logs every call; see the file header for the line shapes.
class RecordingCanvas implements Canvas {
  final List<String> log = <String>[];

  void _draw(String what, Paint paint) =>
      log.add('$what | ${describePaint(paint)}');

  @override
  void save() => log.add('save');

  @override
  void saveLayer(Rect? bounds, Paint paint) =>
      _draw('saveLayer ${bounds == null ? '-' : _box(bounds)}', paint);

  @override
  void restore() => log.add('restore');

  @override
  void translate(double dx, double dy) =>
      log.add('translate ${_f(dx)},${_f(dy)}');

  @override
  void scale(double sx, [double? sy]) =>
      log.add('scale ${_f(sx)},${sy == null ? '-' : _f(sy)}');

  @override
  void rotate(double radians) => log.add('rotate ${_f(radians)}');

  @override
  void clipRect(Rect rect,
          {ClipOp clipOp = ClipOp.intersect, bool doAntiAlias = true}) =>
      log.add('clipRect ${_box(rect)} ${clipOp.name}');

  @override
  void clipRRect(RRect rrect, {bool doAntiAlias = true}) =>
      log.add('clipRRect ${_box(rrect.outerRect)}');

  @override
  void clipPath(Path path, {bool doAntiAlias = true}) =>
      log.add('clipPath ${_box(path.getBounds())}');

  @override
  void drawCircle(Offset c, double radius, Paint paint) =>
      _draw('circle ${_pt(c)} r${_f(radius)}', paint);

  @override
  void drawLine(Offset p1, Offset p2, Paint paint) =>
      _draw('line ${_pt(p1)} ${_pt(p2)}', paint);

  @override
  void drawRect(Rect rect, Paint paint) => _draw('rect ${_box(rect)}', paint);

  @override
  void drawRRect(RRect rrect, Paint paint) =>
      _draw('rrect ${_box(rrect.outerRect)}', paint);

  @override
  void drawOval(Rect rect, Paint paint) => _draw('oval ${_box(rect)}', paint);

  @override
  void drawArc(Rect rect, double startAngle, double sweepAngle, bool useCenter,
          Paint paint) =>
      _draw('arc ${_box(rect)} ${_f(startAngle)} ${_f(sweepAngle)} $useCenter',
          paint);

  @override
  void drawPath(Path path, Paint paint) {
    var length = 0.0;
    var contours = 0;
    for (final m in path.computeMetrics()) {
      length += m.length;
      contours++;
    }
    _draw(
        'path ${_box(path.getBounds())} len${length.toStringAsFixed(1)} '
        'c$contours',
        paint);
  }

  @override
  void drawPoints(PointMode pointMode, List<Offset> points, Paint paint) =>
      _draw('points ${pointMode.name} ${points.map(_pt).join(' ')}', paint);

  @override
  void drawPaint(Paint paint) => _draw('paint', paint);

  @override
  void drawColor(Color color, BlendMode blendMode) =>
      log.add('color ${_argb(color)} ${blendMode.name}');

  /// Anything else is logged, never swallowed, so a new kind of call shows up
  /// in a pin diff.
  @override
  dynamic noSuchMethod(Invocation invocation) {
    final name = invocation.memberName
        .toString()
        .replaceAll(RegExp(r'^Symbol\("'), '')
        .replaceAll(RegExp(r'"\)$'), '');
    log.add('UNRECORDED $name');
    return null;
  }
}

/// Node-pass circles of radius [radius] (the painter's dot: r3.00 on the hero,
/// r2.60 in real-index mode).
int nodeCount(List<String> log, String radius) => log
    .where((l) => l.startsWith('circle ') && l.contains(' r$radius |'))
    .length;
