import 'dart:convert';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

String _content(SmlWorkbook book) => utf8.decode(
  ZipReader.fromBytes(OdsSheetWriter.writeBytes(book)).read('content.xml'),
);

SmlWorkbook _with(List<SmlConditionalRule> rules) {
  final book = SmlWorkbook();
  book.firstSheet.conditionalFormats.addAll(rules);
  return book;
}

String _show(SmlConditionalRule rule) => [
  rule.ranges.map((range) => '${range.start.a1}:${range.end.a1}').join(' '),
  rule.kind.name,
  rule.formula,
  rule.formula2,
  rule.fillRgb,
].join('|');

SmlConditionalRule _rule(
  String ranges,
  SmlConditionalKind kind,
  String formula, [
  String formula2 = '',
]) {
  final areas = ranges.split(' ').map(SmlRange.parse).toList();
  return SmlConditionalRule(
    range: areas.first,
    additionalRanges: areas.sublist(1),
    kind: kind,
    formula: formula,
    formula2: formula2,
    fillRgb: 'FF0000',
  );
}

/// The rules that LibreOffice would have written as [formats].
List<SmlConditionalRule> _read(String formats) {
  const names =
      'xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" '
      'xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" '
      'xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" '
      'xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0" '
      'xmlns:calcext='
      '"urn:org:documentfoundation:names:experimental:calc:xmlns:calcext:1.0"';
  final zip = ZipWriter()
    ..addFile(
      'content.xml',
      utf8.encode(
        '<office:document-content $names><office:body><office:spreadsheet>'
        '<table:table table:name="My Data"><table:table-row/>'
        '<calcext:conditional-formats>$formats</calcext:conditional-formats>'
        '</table:table></office:spreadsheet></office:body>'
        '</office:document-content>',
      ),
    )
    ..addFile(
      'styles.xml',
      utf8.encode(
        '<office:document-styles $names><office:styles>'
        '<style:style style:name="Bad_5f_1" style:display-name="Bad_1" '
        'style:family="table-cell"><style:table-cell-properties '
        'fo:background-color="#ff0000"/></style:style>'
        '</office:styles></office:document-styles>',
      ),
    );
  return OdsSheetReader.readBytes(zip.close()).firstSheet.conditionalFormats;
}

void main() {
  test('conditions are kept, with their references and all ranges', () {
    final book = _with([
      _rule('A1:A9 C1:C9', SmlConditionalKind.greaterThan, 'B1*2'),
      _rule('A1:A9', SmlConditionalKind.notEqual, r'$Z$1'),
      _rule('A1:A9', SmlConditionalKind.equal, '"a,b"'),
      _rule('A1:A9', SmlConditionalKind.between, r'MIN($Z$1,2)', 'MAX(B1,5)'),
      _rule('A1:A9', SmlConditionalKind.expression, 'AND(A1>1,B1<5)'),
      _rule('A1:A9', SmlConditionalKind.contains, 'say "hi"'),
      for (final period in [
        'today',
        'yesterday',
        'tomorrow',
        'last7Days',
        'thisWeek',
        'lastWeek',
        'nextWeek',
        'thisMonth',
        'lastMonth',
        'nextMonth',
      ])
        _rule('A1:A9', SmlConditionalKind.timePeriod, period),
    ]);
    final content = _content(book);
    for (final condition in [
      '&gt;[.B1]*2',
      '!=[.\$Z\$1]',
      '=&quot;a,b&quot;',
      'between(MIN([.\$Z\$1];2),MAX([.B1];5))',
      'formula-is(AND([.A1]&gt;1;[.B1]&lt;5))',
    ]) {
      expect(content, contains('calcext:value="$condition"'));
    }
    expect(content, contains('calcext:date="last-7-days"'));
    expect(
      OdsSheetReader.readBytes(
        OdsSheetWriter.writeBytes(book),
      ).firstSheet.conditionalFormats.map(_show),
      book.firstSheet.conditionalFormats.map(_show),
    );
  });

  test('the steps of scales have the names that ODS files use', () {
    SmlConditionalRule scale(SmlConditionalKind kind) => SmlConditionalRule(
      range: SmlRange.parse('A1:A9'),
      kind: kind,
      colorScaleStops: const [
        SmlColorScaleStop(type: 'min', colorRgb: 'FF0000'),
        SmlColorScaleStop(type: 'num', value: 5, colorRgb: 'FFFF00'),
        SmlColorScaleStop(type: 'max', colorRgb: '00FF00'),
      ],
    );
    final content = _content(
      _with([
        scale(SmlConditionalKind.colorScale),
        scale(SmlConditionalKind.dataBar),
        scale(SmlConditionalKind.iconSet),
      ]),
    );
    for (final name in ['minimum', 'number', 'maximum']) {
      expect('calcext:type="$name"'.allMatches(content), hasLength(3));
    }
  });

  test('formats as LibreOffice writes them are read with their color', () {
    String format(String range, String content) =>
        '<calcext:conditional-format '
        'calcext:target-range-address="$range">$content'
        '</calcext:conditional-format>';
    String condition(String value, {String base = "'My Data'.B2"}) =>
        '<calcext:condition calcext:apply-style-name="Bad_1" '
        'calcext:value="$value" calcext:base-cell-address="$base"/>';
    const area = "'My Data'.B2:'My Data'.B9";
    final rules = _read(
      format("$area 'My Data'.D2:'My Data'.D9", condition('&gt;[.A2]')) +
          format(area, condition('=[.A1]', base: "'My Data'.B1")) +
          format(area, condition('not-contains-text(&quot;x&quot;)')) +
          format(area, condition('unique') + condition('is-error')) +
          format(
            area,
            '<calcext:date-is calcext:style="Bad_1" '
            'calcext:date="last-month"/>'
            '<calcext:date-is calcext:style="Bad_1" calcext:date="last-year"/>',
          ) +
          format(
            area,
            '<calcext:data-bar><calcext:formatting-entry calcext:value="0" '
            'calcext:type="auto-minimum"/><calcext:formatting-entry '
            'calcext:value="0" calcext:type="auto-maximum"/></calcext:data-bar>',
          ),
    );
    expect(rules.map(_show).take(7), [
      'B2:B9 D2:D9|greaterThan|A2||FF0000',
      'B2:B9|equal|A2||FF0000',
      'B2:B9|expression|ISERROR(SEARCH("x",B2))||FF0000',
      r'B2:B9|expression|COUNTIF($B$2:$B$9,B2)=1||FF0000',
      'B2:B9|expression|ISERROR(B2)||FF0000',
      'B2:B9|timePeriod|lastMonth||FF0000',
      'B2:B9|expression|YEAR(B2)=YEAR(TODAY())-1||FF0000',
    ]);
    expect(rules.last.kind, SmlConditionalKind.dataBar);
    expect(rules.last.colorScaleStops.map((stop) => stop.type), [
      'minimum',
      'maximum',
    ]);
  });
}
