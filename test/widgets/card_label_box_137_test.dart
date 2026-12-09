// Build 137, item 2: CardLabelBox and cardLabelLinesHeight, the shared way a
// card reserves room for its label so a one-line and a two-line name start at
// the same place and take the same room.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexgen_command/widgets/card_label_box.dart';

import '../helpers/text_scale_harness.dart';

const _style = TextStyle(fontSize: 12, fontWeight: FontWeight.w600);

TextScaleProfile _profile(double width, double scale, {bool bold = false}) =>
    TextScaleProfile(
      textScale: scale,
      boldText: bold,
      screenSize: Size(width, 800),
      devicePixelRatio: 2.0,
      safeArea: EdgeInsets.zero,
    );

void main() {
  group('cardLabelLinesHeight measures what a Text lays out', () {
    for (final scale in const [1.0, 1.3, 2.0]) {
      for (final bold in const [false, true]) {
        testWidgets('${scale}x, bold ${bold ? 'on' : 'off'}', (tester) async {
          late double one;
          late double two;
          await pumpAtTextScale(
            tester,
            Builder(builder: (context) {
              one = cardLabelLinesHeight(context, _style);
              two = cardLabelLinesHeight(context, _style, lines: 2);
              return const Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Ag', key: ValueKey('one'), style: _style),
                  Text('Ag\nAg', key: ValueKey('two'), style: _style),
                ],
              );
            }),
            profile: _profile(375, scale, bold: bold),
          );
          expect(one,
              tester.getSize(find.byKey(const ValueKey('one'))).height
                  .ceilToDouble());
          expect(two,
              tester.getSize(find.byKey(const ValueKey('two'))).height
                  .ceilToDouble());
          expect(two, greaterThan(one));
        });
      }
    }
  });

  group('CardLabelBox: a short and a long label take the same room', () {
    const shortLabel = 'Snowman';
    const longLabel =
        'Red, Green & Yellow and a much longer tail that wraps past two lines';
    for (final width in const [320.0, 375.0, 430.0]) {
      for (final scale in const [1.0, 1.3, 2.0]) {
        testWidgets('${width.toInt()} pt @ ${scale}x', (tester) async {
          final report = await pumpAtTextScale(
            tester,
            const Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 120,
                  child: CardLabelBox(shortLabel,
                      key: ValueKey('short-box'),
                      textKey: ValueKey('short-text'),
                      style: _style),
                ),
                SizedBox(width: 12),
                SizedBox(
                  width: 120,
                  child: CardLabelBox(longLabel,
                      key: ValueKey('long-box'),
                      textKey: ValueKey('long-text'),
                      style: _style),
                ),
              ],
            ),
            profile: _profile(width, scale),
            allowEllipsis: [find.byKey(const ValueKey('long-box'))],
          );
          expect(report.isClean, isTrue, reason: report.describe());

          final shortBox = tester.getRect(find.byKey(const ValueKey('short-box')));
          final longBox = tester.getRect(find.byKey(const ValueKey('long-box')));
          expect(shortBox.height, longBox.height,
              reason: 'both reserve two lines');

          final shortText = tester.getRect(find.byKey(const ValueKey('short-text')));
          final longText = tester.getRect(find.byKey(const ValueKey('long-text')));
          expect(shortText.top - shortBox.top, longText.top - longBox.top,
              reason: 'both labels start at the top of their box');
          expect(shortText.left - shortBox.left, longText.left - longBox.left);

          final paragraph = tester.renderObject<RenderParagraph>(
              find.byKey(const ValueKey('long-text')));
          expect(paragraph.didExceedMaxLines, isTrue,
              reason: 'the long label stops at two lines, with an ellipsis');
          expect(longText.height, lessThanOrEqualTo(longBox.height));

          expect(
              tester.widget<Text>(find.byKey(const ValueKey('short-text'))).data,
              shortLabel,
              reason: 'textKey is on the Text itself');
        });
      }
    }
  });
}
