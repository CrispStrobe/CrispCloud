import 'dart:io';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

const _redRule = (
  width: 2.0,
  color: 'C00000',
  heightPercent: 50.0,
  stroke: WmlColumnSeparatorStroke.solid,
  alignment: WmlColumnSeparatorAlignment.middle,
);

WmlParagraph _p(String text, {bool columnBreak = false}) => WmlParagraph(
  properties: WmlParagraphProps(
    columnBreakBefore: columnBreak,
    spacingAfter: 0,
    spacingBefore: 0,
    lineSpacingRule: WmlLineSpacingRule.exact,
    lineSpacing: 18,
  ),
  inlines: [WmlRun(text: text)],
);

WmlDocument _document({bool custom = true}) => WmlDocument(
  sections: [
    WmlSection(blocks: [_p('Before')]),
    WmlSection(
      breakKind: WmlSectionBreakKind.continuous,
      columnCount: 2,
      columnSpace: 24,
      columnSep: true,
      columnSeparatorStyle: custom ? _redRule : null,
      blocks: [
        _p('LeftOne'),
        _p('LeftTwo'),
        _p('RightOne', columnBreak: true),
        _p('RightTwo'),
      ],
    ),
    WmlSection(
      breakKind: WmlSectionBreakKind.continuous,
      blocks: [_p('After')],
    ),
  ],
);

void main() {
  test(
    'continuous section limits both default and imported column dividers',
    () async {
      for (final custom in [false, true]) {
        final original = _document(custom: custom);
        final odt = OdtDocumentWriter.writeBytes(original);
        final doc = await OdtDocumentReader.readBytes(odt);
        for (final document in [
          doc,
          await OdtDocumentReader.readBytes(OdtDocumentWriter.writeBytes(doc)),
        ]) {
          final section = document.sections[1];
          final style = custom ? _redRule : WmlSection.defaultColumnSeparator;
          expect(section.columnSep, isTrue);
          expect(section.columnSeparatorStyle, style);
          final page = WordLayoutEngine(
            font: null,
          ).layout(document).pages.single;
          expect(page.lines.map((l) => l.text), [
            'Before',
            'LeftOne',
            'LeftTwo',
            'RightOne',
            'RightTwo',
            'After',
          ]);
          final box = page.frames.singleWhere(
            (f) => f.kind == LaidOutBoxKind.columnSep,
          );
          final top = page.lines[1].y;
          final bottom = page.lines.last.y;
          expect(bottom, closeTo(top + 36, .01));
          expect(
            box.height,
            closeTo((bottom - top) * style.heightPercent / 100, .01),
          );
          expect(box.y, closeTo(custom ? top + 9 : top, .01));
          expect(
            box.x + box.width / 2,
            closeTo(section.columnOriginX(1) - 12, .01),
          );
          expect(box.width, style.width);
          expect(box.fillColor, style.color);
          expect(box.strokeColor, isEmpty);
        }
        final word = WordDeserializer().readBytes(
          WordSerializer().writeBytes(doc),
        );
        expect(word.sections[1].columnSep, isTrue);
        expect(word.sections[1].columnSeparatorStyle, isNull);
        final page = WordLayoutEngine(font: null).layout(word).pages.single;
        final separator = page.frames.singleWhere(
          (f) => f.kind == LaidOutBoxKind.columnSep,
        );
        expect(separator.y + separator.height, closeTo(page.lines.last.y, .01));

        final prefix = Platform.environment['CRISP_WRITER_COLUMN_RULE_FIXTURE'];
        if (custom && prefix != null) {
          final font = SfntFont.parse(
            File(
              '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
            ).readAsBytesSync(),
          );
          File('$prefix.odt').writeAsBytesSync(odt);
          File(
            '$prefix-crisp.pdf',
          ).writeAsBytesSync(OfficePdfExport.word(doc, font: font));
        }
      }
    },
  );

  for (final stroke in WmlColumnSeparatorStroke.values.skip(1)) {
    test('${stroke.odfValue} preserves the dash pattern through ODT', () async {
      final original = _document();
      final style = (
        width: _redRule.width,
        color: _redRule.color,
        heightPercent: 100.0,
        alignment: WmlColumnSeparatorAlignment.top,
        stroke: stroke,
      );
      original.sections[1].columnSeparatorStyle = style;
      final odt = OdtDocumentWriter.writeBytes(original);
      final document = await OdtDocumentReader.readBytes(odt);
      expect(document.sections[1].columnSeparatorStyle, style);
      final page = WordLayoutEngine(font: null).layout(document).pages.single;
      final rule = page.frames.singleWhere(
        (f) => f.kind == LaidOutBoxKind.columnSep,
      );
      expect(rule.columnSeparatorDash, stroke.dash);
      expect(rule.height, closeTo(36, .01));

      if (Platform.environment['CRISP_WRITER_COLUMN_RULE_FIXTURE']
          case final prefix?) {
        final font = SfntFont.parse(
          File(
            '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
          ).readAsBytesSync(),
        );
        final name = '$prefix-${stroke.odfValue}';
        File('$name.odt').writeAsBytesSync(odt);
        File(
          '$name-crisp.pdf',
        ).writeAsBytesSync(OfficePdfExport.word(document, font: font));
      }
    });
  }

  if (Platform.environment['CRISP_WRITER_COLUMN_RULE_RESAVED']
      case final filename?) {
    test('reopens the rule from LibreOffice Writer', () async {
      final document = await OdtDocumentReader.readBytes(
        File(filename).readAsBytesSync(),
      );
      final style = document.sections[1].columnSeparatorStyle!;
      expect(style.width, closeTo(2, .08));
      expect(style.heightPercent, 50);
      expect(style.color, _redRule.color);
      expect(style.alignment, _redRule.alignment);
    });
  }
  if (Platform.environment['CRISP_WRITER_COLUMN_PATTERN_RESAVED']
      case final directory?) {
    for (final stroke in [
      WmlColumnSeparatorStroke.dotted,
      WmlColumnSeparatorStroke.dashed,
    ]) {
      test(
        'reopens the ${stroke.odfValue} rule from LibreOffice Writer',
        () async {
          final bytes = File(
            '$directory/rule-${stroke.odfValue}.odt',
          ).readAsBytesSync();
          final document = await OdtDocumentReader.readBytes(bytes);
          final rule = document.sections[1].columnSeparatorStyle!;
          expect(rule.stroke, stroke);
          expect(rule.width, closeTo(2, .08));
          expect(rule.color, _redRule.color);
        },
      );
    }
  }
}
