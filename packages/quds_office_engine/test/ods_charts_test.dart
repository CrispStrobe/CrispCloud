import 'dart:convert';
import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

SmlWorkbook _book([String name = 'Data']) {
  final book = SmlWorkbook();
  final sheet = book.firstSheet..name = name;
  for (final (r, row) in [
    ['City', '2024', '2025'],
    ['Bonn', 3, 5],
    ['Cairo', 7, 4],
    ['Rome', 2, 9],
  ].indexed) {
    for (final (c, value) in row.indexed) {
      sheet.cell(SmlCellRef(c, r)).value = value;
    }
  }
  return book;
}

Uint8List _ods(SmlWorkbook book) => OdsSheetWriter.writeBytes(book);

String _part(Uint8List ods, String name) =>
    utf8.decode(ZipReader.fromBytes(ods).read(name));

SmlWorkbook _again(SmlWorkbook book) => OdsSheetReader.readBytes(_ods(book));

String _native(SmlWorkbook book) => SheetDrawingIo.chartXml(
  book,
  book.firstSheet,
  book.firstSheet.drawings.single,
).xml;

/// A native chart of both columns.
void _add(
  SmlWorkbook book,
  ChartKind kind, {
  List<LinkedSeriesLook> looks = const [],
  ChartDisplay? display,
  bool horizontal = false,
  bool linked = true,
}) {
  final sheet = "'${book.firstSheet.name.replaceAll("'", "''")}'!";
  SheetDrawingIo.addNativeChart(
    book,
    book.firstSheet,
    DrawingmlCharts.linked(
      kind: kind,
      title: 'People & "places"',
      horizontal: horizontal,
      looks: looks,
      display: display,
      categoriesRef: linked ? '$sheet\$A\$2:\$A\$4' : '',
      categories: const ['Bonn', 'Cairo', 'Rome'],
      xValues: const [1, 2, 3],
      series: [
        (
          name: 'First',
          nameRef: linked ? '$sheet\$B\$1' : null,
          valuesRef: linked ? '$sheet\$B\$2:\$B\$4' : '',
          values: const [3, 7, 2],
        ),
        (
          name: 'Say "hi"',
          nameRef: null,
          valuesRef: linked ? '$sheet\$C\$2:\$C\$4' : '',
          values: const [5, 4, 9],
        ),
      ],
    ),
    name: 'Chart',
    col: 4,
    row: 2,
    offsetX: 8,
    offsetY: 4,
  );
}

void main() {
  test('a chart keeps its cells, place and look', () {
    final book = _book("It's");
    final sheet = book.firstSheet;
    sheet.drawings.add(
      SmlDrawing(
        visual: OfficeVisual(
          kind: OfficeVisualKind.chartColumn,
          title: 'People',
          width: 300,
          height: 150,
          points: [
            for (final (i, value) in [3.0, 7.0, 2.0].indexed)
              ChartPoint(label: 'p$i', value: value, color: 'FF0000'),
          ],
        ),
        col: 4,
        row: 2,
        offsetX: 8,
        offsetY: 4,
        sourceFromA1: 'B2',
        sourceToA1: 'B4',
        labelsFromA1: 'A2',
        labelsToA1: 'A4',
      ),
    );
    final bytes = _ods(book);
    final xml = _part(bytes, 'Object 1/content.xml');
    expect(XmlDocument.parse(xml).root, isNotNull);
    expect(xml, contains("'It''s'.B2:'It''s'.B4"));
    expect(xml, contains('#ff0000'));
    expect(
      _part(bytes, 'META-INF/manifest.xml'),
      contains('application/vnd.oasis.opendocument.chart'),
    );
    final again = OdsSheetReader.readBytes(bytes);
    final drawing = again.firstSheet.drawings.single;
    expect(drawing.visual.kind, OfficeVisualKind.chartColumn);
    expect(drawing.visual.title, 'People');
    expect((drawing.col, drawing.row), (4, 2));
    expect(drawing.offsetX, closeTo(8, .1));
    expect(drawing.offsetY, closeTo(4, .1));
    expect(drawing.visual.width, closeTo(300, .1));
    expect((drawing.sourceFromA1, drawing.sourceToA1), ('B2', 'B4'));
    expect((drawing.labelsFromA1, drawing.labelsToA1), ('A2', 'A4'));
    expect(drawing.visual.points.map((p) => p.value), [3, 7, 2]);
    expect(drawing.visual.points.map((p) => p.label), [
      'Bonn',
      'Cairo',
      'Rome',
    ]);
  });

  test('all kinds and all of their series come back', () {
    for (final (kind, element) in const [
      (ChartKind.bar, 'barChart'),
      (ChartKind.stackedBar, 'barChart'),
      (ChartKind.percentStackedBar, 'barChart'),
      (ChartKind.line, 'lineChart'),
      (ChartKind.area, 'areaChart'),
      (ChartKind.stackedArea, 'areaChart'),
      (ChartKind.pie, 'pieChart'),
      (ChartKind.donut, 'doughnutChart'),
      (ChartKind.scatter, 'scatterChart'),
      (ChartKind.radar, 'radarChart'),
    ]) {
      final book = _book();
      _add(book, kind);
      final before = XmlDocument.parse(_native(book)).root!;
      final again = _again(book);
      final after = XmlDocument.parse(_native(again)).root!;
      XmlElement group(XmlElement root) => root
          .firstChild('chart')!
          .firstChild('plotArea')!
          .firstChild(element)!;
      String? of(XmlElement node, String name) =>
          node.firstChild(name)?.getAttribute('val');
      expect(
        of(group(after), 'grouping'),
        of(group(before), 'grouping'),
        reason: '$kind',
      );
      final series = group(after).childrenNamed('ser');
      expect(series, hasLength(2), reason: '$kind');
      expect(series.last.firstChild('tx')!.text, 'Say "hi"');
      expect(
        series.last
            .firstChild(kind == ChartKind.scatter ? 'yVal' : 'val')!
            .text,
        startsWith(r"'Data'!$C$2:$C$4"),
        reason: '$kind',
      );
      expect(
        again.firstSheet.drawings.single.visual.title,
        'People & "places"',
      );
      // It is a chart of XLSX files as well.
      final saved = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(again),
      );
      expect(
        group(XmlDocument.parse(_native(saved)).root!).childrenNamed('ser'),
        hasLength(2),
        reason: '$kind',
      );
      expect(saved.sheets.map((sheet) => sheet.name), ['Data']);
    }
  });

  test('radar charts keep their lines, points or areas', () {
    for (final shape in [SheetChartShape.radar, SheetChartShape.filledRadar]) {
      final book = _book();
      SheetCharts.insert(
        book,
        book.firstSheet,
        SmlRange.parse('A1:C4'),
        shape: shape,
        col: 4,
        row: 1,
      );
      final bytes = _ods(book);
      expect(
        _part(bytes, 'Object 1/content.xml'),
        contains(
          shape == SheetChartShape.radar
              ? 'chart:class="chart:radar"'
              : 'chart:class="chart:filled-radar"',
        ),
      );
      OfficeVisual visual(SmlWorkbook book) =>
          book.firstSheet.drawings.single.visual;
      final (before, after) = (visual(book), visual(_again(book)));
      expect(SheetChartShape.of(after), shape);
      final [a, b] = [
        for (final each in [before, after]) OfficeBarLayout(each, 400, 300),
      ];
      expect(b.dots.length, a.dots.length);
      expect(a.dots.isEmpty, shape == SheetChartShape.filledRadar);
      expect(b.areas.map((area) => area.color), a.areas.map((e) => e.color));
      expect(b.lines.map((line) => line.color), a.lines.map((e) => e.color));
    }
  });

  test('columns with a line on a second axis, labels and titles', () {
    final book = _book();
    _add(
      book,
      ChartKind.bar,
      looks: const [
        LinkedSeriesLook(color: '00AA00', showValue: true),
        LinkedSeriesLook(color: 'AA0000', line: true, secondary: true),
      ],
      display: ChartDisplay(
        categoryTitle: 'City',
        valueTitle: 'Thousands',
        legendPos: ChartLegendPos.top,
        gapWidth: 60,
      ),
    );
    final again = _again(book);
    expect(again.firstSheet.drawings.single.visual.title, 'People & "places"');
    final xml = _native(again);
    for (final part in [
      '<c:barChart>',
      '<c:lineChart>',
      '00AA00',
      'AA0000',
      '<c:showVal val="1"/>',
      '<a:t>City</a:t>',
      '<a:t>Thousands</a:t>',
      '<c:legendPos val="t"/>',
      '<c:gapWidth val="60"/>',
      '<c:crosses val="max"/>',
    ]) {
      expect(xml, contains(part));
    }
  });

  test('a chart with its own values keeps them', () {
    final book = _book();
    _add(book, ChartKind.line, linked: false);
    final bytes = _ods(book);
    expect(
      _part(bytes, 'Object 1/content.xml'),
      contains('local-table.B2:local-table.B4'),
    );
    final again = OdsSheetReader.readBytes(bytes);
    final chart = again.firstSheet.drawings.single.visual.importedLineChart!;
    expect(chart.categories, ['Bonn', 'Cairo', 'Rome']);
    expect(chart.series.map((s) => s.name), ['First', 'Say "hi"']);
    expect(chart.series.last.points.map((p) => p.value), [5, 4, 9]);
  });

  test('charts follow the cells of their new workbook', () {
    final book = _book();
    _add(book, ChartKind.line);
    final again = _again(book);
    again.firstSheet.cellA1('C3').value = 40;
    SheetChartData.refreshWorkbook(again);
    final chart = again.firstSheet.drawings.single.visual.importedLineChart!;
    expect(chart.series.last.points.map((p) => p.value), [5, 40, 9]);
  });

  test('axis titles and deleted labels do not change what is shown', () {
    final xml =
        DrawingmlCharts.linked(
          kind: ChartKind.bar,
          title: '',
          display: ChartDisplay(valueTitle: 'Thousands'),
          series: const [
            (name: 'A', nameRef: null, valuesRef: '', values: [1, 2]),
          ],
        ).replaceFirst(
          '<c:overlay val="0"/></c:legend>',
          '<c:legendEntry><c:idx val="0"/><c:delete val="1"/></c:legendEntry>'
              '<c:overlay val="0"/></c:legend>',
        );
    final visual = DrawingmlVisualIo.parseChart(
      xml,
      name: 'Chart 1',
      width: 10,
      height: 10,
    );
    expect(visual.title, 'Chart 1');
    expect(visual.chart.showTitle, isFalse);
    expect(visual.chart.showAxes, isTrue);
  });
}
