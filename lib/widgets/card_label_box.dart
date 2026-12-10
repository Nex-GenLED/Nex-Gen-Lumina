import 'package:flutter/material.dart';

/// Height of [lines] lines of [style] exactly as a `Text` lays them out at
/// [context]: [base] (or the ambient DefaultTextStyle) merged with [style],
/// Bold Text when the platform asks for it, and the current TextScaler
/// (already capped by TextScaleClamp at the app root). Rounded up, so a box
/// this tall never clips the lines it reserves.
///
/// Cards use it to RESERVE room for a label, so a one-line and a two-line name
/// take the same room and every card in a row or a list puts its label in the
/// same place (build 137, item 2). Pass [base] when the text is drawn under a
/// `Material` that [context] is not inside: a Material makes
/// `textTheme.bodyMedium` the default style below it.
double cardLabelLinesHeight(
  BuildContext context,
  TextStyle? style, {
  int lines = 1,
  TextStyle? base,
}) {
  assert(lines >= 1);
  final defaults = DefaultTextStyle.of(context);
  var effective = style == null || style.inherit
      ? (base ?? defaults.style).merge(style)
      : style;
  if (MediaQuery.boldTextOf(context)) {
    effective = effective.merge(const TextStyle(fontWeight: FontWeight.bold));
  }
  final painter = TextPainter(
    text: TextSpan(
        text: List<String>.filled(lines, 'Ag').join('\n'), style: effective),
    textScaler: MediaQuery.textScalerOf(context),
    textDirection: Directionality.maybeOf(context) ?? TextDirection.ltr,
    textHeightBehavior: defaults.textHeightBehavior ??
        DefaultTextHeightBehavior.maybeOf(context),
    maxLines: lines,
  )..layout();
  final height = painter.height;
  painter.dispose();
  return height.ceilToDouble();
}

/// A label that always takes at least [lines] lines of room: a shorter label
/// sits at the top of that room, a longer one ends in an ellipsis after
/// [lines] lines. So the label starts at the same place, and the card is the
/// same height, whatever the label's length (build 137, item 2).
///
/// [textKey] goes on the inner Text, so finders keyed on the label keep
/// working.
class CardLabelBox extends StatelessWidget {
  const CardLabelBox(
    this.text, {
    super.key,
    this.textKey,
    this.style,
    this.lines = 2,
    this.textAlign = TextAlign.start,
    this.alignment = AlignmentDirectional.topStart,
  }) : assert(lines >= 1);

  final String text;
  final Key? textKey;
  final TextStyle? style;
  final int lines;
  final TextAlign textAlign;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      // A minimum, so a glyph taller than the font's line (an emoji, say)
      // still is not clipped.
      constraints: BoxConstraints(
          minHeight: cardLabelLinesHeight(context, style, lines: lines)),
      child: Align(
        alignment: alignment,
        child: Text(
          text,
          key: textKey,
          style: style,
          maxLines: lines,
          overflow: TextOverflow.ellipsis,
          textAlign: textAlign,
        ),
      ),
    );
  }
}
