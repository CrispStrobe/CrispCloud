import 'dart:convert';
import 'dart:math' as math;

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

const String _x = OfficeNamespaces.x;

OpcPackage _package(String sheetData, {String drawing = ''}) {
  final OpcPackage package = OpcPackage.create(OpcPackageKind.sheet);
  package
      .getPart('/xl/worksheets/sheet1.xml')!
      .writeText(
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<worksheet xmlns="$_x" xmlns:r="${OfficeNamespaces.r}">'
        '<sheetData>$sheetData</sheetData>$drawing</worksheet>',
      );
  return package;
}

SmlWorkbook _open(String sheetData) =>
    SheetDeserializer().read(_package(sheetData));

SmlCell _cell(SmlWorkbook book, String a1) =>
    book.sheets.first.cell(SmlCellRef.parse(a1));

/// A sheet with one chart whose series has `c:f` references but no caches.
SmlWorkbook _openChart(
  String sheetData, {
  required String cat,
  String? val,
  String end = '',
  String extent = 'cx="3600000" cy="2160000"',
  String? chartXml,
}) {
  final OpcPackage package = _package(
    sheetData,
    drawing: '<drawing r:id="rIdDrawing"/>',
  );
  package
      .relationshipsFor('/xl/worksheets/sheet1.xml')
      .add(
        type: RelationshipTypes.drawing,
        target: '../drawings/drawing1.xml',
        id: 'rIdDrawing',
      );
  package.createPart(
    '/xl/drawings/drawing1.xml',
    OfficeContentTypes.spreadsheetDrawing,
    utf8.encode(
      '<xdr:wsDr xmlns:xdr="${OfficeNamespaces.xdr}" '
      'xmlns:a="${OfficeNamespaces.a}" xmlns:r="${OfficeNamespaces.r}" '
      'xmlns:c="${OfficeNamespaces.c}"><xdr:twoCellAnchor editAs="oneCell">'
      '<xdr:from><xdr:col>3</xdr:col><xdr:colOff>0</xdr:colOff>'
      '<xdr:row>1</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:from>'
      '$end<xdr:graphicFrame><xdr:nvGraphicFramePr>'
      '<xdr:cNvPr id="2" name="Chart 1"/></xdr:nvGraphicFramePr>'
      '<xdr:xfrm><a:off x="0" y="0"/><a:ext $extent/>'
      '</xdr:xfrm><a:graphic><a:graphicData>'
      '<c:chart r:id="rIdChart"/></a:graphicData></a:graphic>'
      '</xdr:graphicFrame><xdr:clientData/></xdr:twoCellAnchor></xdr:wsDr>',
    ),
  );
  package
      .relationshipsFor('/xl/drawings/drawing1.xml')
      .add(
        type: RelationshipTypes.chart,
        target: '../charts/chart1.xml',
        id: 'rIdChart',
      );
  package.createPart(
    '/xl/charts/chart1.xml',
    OfficeContentTypes.drawingChart,
    utf8.encode(
      chartXml ??
          '<c:chartSpace xmlns:c="${OfficeNamespaces.c}"><c:chart><c:plotArea>'
              '<c:barChart><c:ser><c:idx val="0"/>'
              '<c:cat><c:strRef><c:f>$cat</c:f></c:strRef></c:cat>'
              '<c:val><c:numRef><c:f>${val ?? r"Sheet1!$B$1:$B$3"}</c:f>'
              '</c:numRef></c:val></c:ser></c:barChart></c:plotArea></c:chart>'
              '</c:chartSpace>',
    ),
  );
  final SmlWorkbook book = SheetDeserializer().read(package);
  FormulaEvaluator.recalculate(book);
  SheetChartData.refreshWorkbook(book);
  return book;
}

void main() {
  test('two-cell chart bounds override zero transform and survive saving', () {
    final book = _openChart(
      '',
      cat: r'Sheet1!$A$1:$A$3',
      extent: 'cx="0" cy="0"',
      end:
          '<xdr:to><xdr:col>7</xdr:col><xdr:colOff>127000</xdr:colOff>'
          '<xdr:row>20</xdr:row><xdr:rowOff>254000</xdr:rowOff></xdr:to>',
    );
    final sheet = book.firstSheet;
    final drawing = sheet.drawings.single;
    final expectedWidth =
        (sheet.columnLeft(7) - sheet.columnLeft(3)) * .75 + 10;
    final expectedHeight = (sheet.rowTop(20) - sheet.rowTop(1)) * .75 + 20;
    expect(drawing.visual.width, closeTo(expectedWidth, .001));
    expect(drawing.visual.height, closeTo(expectedHeight, .001));

    SmlDrawing roundtrip(SmlWorkbook source) => SheetDeserializer()
        .readBytes(SheetSerializer().writeBytes(source))
        .firstSheet
        .drawings
        .single;
    final saved = roundtrip(book);
    expect(saved.twoCellEnd, (col: 7, row: 20, colEmu: 127000, rowEmu: 254000));
    expect(saved.twoCellEditAs, 'oneCell');
    expect(saved.visual.width, closeTo(expectedWidth, .001));
    expect(saved.visual.height, closeTo(expectedHeight, .001));

    drawing.visual.width += 30;
    final resized = roundtrip(book);
    expect(resized.twoCellEnd, isNull);
    expect(resized.visual.width, closeTo(expectedWidth + 30, .001));
  });

  for (final uncached in [false, true]) {
    test(
      'clustered horizontal chart source values (empty cache: $uncached)',
      () {
        const categories =
            '<c:ptCount val="3"/><c:pt idx="0"><c:v>January</c:v></c:pt>'
            '<c:pt idx="1"><c:v>February</c:v></c:pt>'
            '<c:pt idx="2"><c:v>March</c:v></c:pt>';
        const sparse =
            '<c:ptCount val="3"/><c:pt idx="0"><c:v>9</c:v></c:pt>'
            '<c:pt idx="2"><c:v>6</c:v></c:pt>';
        final labels = uncached
            ? '<c:strRef><c:f>${r"Sheet1!$A$1:$C$1"}</c:f>'
                  '<c:strCache><c:ptCount val="0"/></c:strCache></c:strRef>'
            : '<c:strLit>$categories</c:strLit>';
        final firstValues = uncached
            ? '<c:numRef><c:f>${r"Sheet1!$A$3:$C$3"}</c:f>'
                  '<c:numCache><c:ptCount val="0"/></c:numCache></c:numRef>'
            : '<c:numLit><c:ptCount val="3"/><c:pt idx="0"><c:v>-8</c:v></c:pt>'
                  '<c:pt idx="1"><c:v>10</c:v></c:pt></c:numLit>';
        final book = _openChart(
          '<row r="1"><c r="A1" t="inlineStr"><is><t>January</t></is></c>'
          '<c r="B1" t="inlineStr"><is><t>February</t></is></c>'
          '<c r="C1" t="inlineStr"><is><t>March</t></is></c></row>'
          '<row r="2"><c r="A2"><v>11</v></c><c r="C2"><v>6</v></c></row>'
          '<row r="3"><c r="A3"><v>-8</v></c><c r="B3"><v>10</v></c></row>',
          cat: '',
          chartXml:
              '''
<c:chartSpace xmlns:c="${OfficeNamespaces.c}" xmlns:a="${OfficeNamespaces.a}">
<c:lang val="de-DE"/>
<c:chart><c:plotArea><c:barChart><c:barDir val="bar"/><c:grouping val="clustered"/>
<c:ser><c:idx val="0"/><c:order val="0"/><c:tx><c:v>Plan</c:v></c:tx>
<c:spPr><a:solidFill><a:srgbClr val="123456"/></a:solidFill></c:spPr>
<c:cat>$labels</c:cat>
<c:val>$firstValues</c:val></c:ser>
<c:ser><c:idx val="1"/><c:order val="1"/><c:tx><c:v>Actual</c:v></c:tx>
<c:spPr><a:solidFill><a:srgbClr val="ABCDEF"/></a:solidFill></c:spPr>
<c:val><c:numRef><c:f>${r'Sheet1!$A$2:$C$2'}</c:f>
<c:numCache>${uncached ? '<c:ptCount val="0"/>' : sparse}</c:numCache></c:numRef></c:val></c:ser>
<c:gapWidth val="150"/></c:barChart>
<c:catAx><c:scaling><c:orientation val="minMax"/></c:scaling></c:catAx>
<c:valAx><c:scaling><c:min val="-10"/><c:max val="20"/></c:scaling>
<c:majorGridlines><c:spPr><a:ln w="9525"><a:solidFill><a:srgbClr val="AABBCC"/>
</a:solidFill><a:prstDash val="dash"/></a:ln></c:spPr></c:majorGridlines>
<c:numFmt formatCode="0.0" sourceLinked="0"/>
<c:txPr><a:p><a:pPr><a:defRPr sz="1100"><a:latin typeface="Arial"/>
</a:defRPr></a:pPr></a:p></c:txPr>
<c:majorUnit val="10"/></c:valAx></c:plotArea>
<c:legend><c:legendPos val="b"/></c:legend></c:chart></c:chartSpace>''',
        );
        final visual = book.firstSheet.drawings.single.visual;
        final chart = visual.importedBarChart!;
        expect(chart.categories, ['January', 'February', 'March']);
        expect(chart.series.map((series) => series.name), ['Plan', 'Actual']);
        expect(chart.series.last.points.map((point) => point.x), [0, 2]);
        expect(chart.series.last.points.map((point) => point.value), [11, 6]);
        final layout = OfficeBarLayout(visual, 390, 220);
        expect(
          layout.labels.map((label) => label.text),
          containsAll(['Plan', 'Actual', 'February', '20,0']),
        );
        expect(layout.gridlines, hasLength(3));
        expect(
          layout.gridlines.map((line) => line.stroke),
          everyElement((color: 'AABBCC', width: .75, dashed: true)),
        );
        final number = layout.labels.singleWhere(
          (label) => label.text == '20,0',
        );
        expect((number.family, number.size), ('Arial', 11));
        expect(
          layout.labels.singleWhere((label) => label.text == 'February').family,
          'Calibri',
        );
        final bars = layout.bars.take(4).toList();
        expect(bars.map((bar) => bar.color), [
          '123456',
          '123456',
          'ABCDEF',
          'ABCDEF',
        ]);
        expect(bars[0].x + bars[0].width, closeTo(bars[2].x, .001));
        expect(bars[0].y, closeTo(bars[2].y + bars[2].height, .001));
        expect(bars[3].y, lessThan(bars[1].y));
        _cell(book, 'A2').value = 18;
        final saved = SheetSerializer().writeBytes(book);
        final part = OpcPackage.openBytes(
          saved,
        ).getPart('/xl/charts/chart1.xml')!;
        if (uncached) {
          expect(
            part.readText(),
            contains('<c:numCache><c:ptCount val="0"/></c:numCache>'),
          );
        } else {
          expect(
            part.readText(),
            contains('<c:pt idx="0"><c:v>18.0</c:v></c:pt>'),
          );
        }
        final reopened = SheetDeserializer().readBytes(saved);
        expect(
          reopened
              .firstSheet
              .drawings
              .single
              .visual
              .importedBarChart!
              .series
              .last
              .points
              .map((point) => point.value),
          [18, 6],
        );
      },
    );
  }

  test(
    'native XLSX line chart previews multiple series and retains sparse values',
    () {
      final book = _openChart(
        '',
        cat: '',
        chartXml:
            '''
<c:chartSpace xmlns:c="${OfficeNamespaces.c}" xmlns:a="${OfficeNamespaces.a}">
<c:lang val="de-DE"/>
<c:chart><c:title><c:tx><c:rich><a:p><a:r><a:rPr sz="1800" b="1"><a:latin typeface="Calibri"/></a:rPr><a:t>Trading results</a:t></a:r></a:p></c:rich></c:tx></c:title>
<c:plotArea><c:lineChart><c:grouping val="standard"/>
<c:ser><c:idx val="0"/><c:order val="0"/><c:tx><c:v>Retail</c:v></c:tx>
<c:spPr><a:ln w="25400"><a:solidFill><a:srgbClr val="FF0000"/></a:solidFill></a:ln></c:spPr>
<c:marker><c:symbol val="circle"/><c:size val="7"/></c:marker>
<c:cat><c:strLit><c:ptCount val="3"/><c:pt idx="0"><c:v>April</c:v></c:pt><c:pt idx="1"><c:v>May</c:v></c:pt><c:pt idx="2"><c:v>June</c:v></c:pt></c:strLit></c:cat>
<c:val><c:numLit><c:ptCount val="3"/><c:pt idx="2"><c:v>20</c:v></c:pt><c:pt idx="0"><c:v>-10</c:v></c:pt></c:numLit></c:val><c:smooth val="0"/></c:ser>
<c:ser><c:idx val="1"/><c:order val="1"/><c:tx><c:v>Services</c:v></c:tx><c:dLbls><c:txPr><a:p><a:pPr><a:defRPr sz="900" b="1">
<a:solidFill><a:srgbClr val="112233"/></a:solidFill>
</a:defRPr></a:pPr></a:p></c:txPr><c:showVal val="1"/></c:dLbls>
<c:spPr><a:ln><a:solidFill><a:srgbClr val="0000FF"/></a:solidFill></a:ln></c:spPr>
<c:val><c:numLit><c:ptCount val="3"/><c:pt idx="0"><c:v>3</c:v></c:pt><c:pt idx="1"><c:v>12</c:v></c:pt><c:pt idx="2"><c:v>7</c:v></c:pt></c:numLit></c:val></c:ser>
<c:dLbls><c:txPr><a:p><a:pPr><a:defRPr sz="800">
<a:latin typeface="Arial"/></a:defRPr></a:pPr></a:p></c:txPr></c:dLbls>
<c:smooth val="0"/></c:lineChart><c:catAx><c:title><c:tx><c:rich><a:p><a:r><a:t>Month</a:t></a:r></a:p></c:rich></c:tx></c:title></c:catAx>
<c:valAx><c:scaling><c:max val="24"/><c:min val="-12"/></c:scaling>
<c:majorGridlines/><c:numFmt formatCode="0.0" sourceLinked="0"/>
<c:txPr><a:bodyPr/><a:lstStyle/><a:p><a:pPr><a:defRPr sz="1000"><a:latin typeface="Calibri"/></a:defRPr></a:pPr></a:p></c:txPr>
<c:crossBetween val="between"/><c:majorUnit val="6"/></c:valAx></c:plotArea><c:legend/><c:dispBlanksAs val="gap"/></c:chart>
</c:chartSpace>''',
      );
      final reopened = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(book),
      );
      for (final version in [book, reopened]) {
        final visual = version.firstSheet.drawings.single.visual;
        final line = visual.importedLineChart!;
        expect(visual.title, 'Trading results');
        expect(visual.chart.titleSize, 18);
        expect(visual.chart.titleBold, isTrue);
        expect(visual.chart.titleFamily, 'Calibri');
        expect(line.categoryFraction(0), closeTo(1 / 6, 1e-9));
        expect(line.categoryFraction(2), closeTo(5 / 6, 1e-9));
        expect(line.pointLabel(0, 1234), isEmpty);
        expect(line.pointLabel(1, 1234), '1.234');
        expect(line.pointLabelStyle(1), (
          size: 9.0,
          family: 'Arial',
          color: '112233',
          bold: true,
        ));
        expect(line.axisTicks, [-12, -6, 0, 6, 12, 18, 24]);
        expect(line.axisLabel(6), '6,0');
        expect(line.axisLabelFamily, 'Calibri');
        expect(line.axisLabelSize, 10);
        expect(line.lineWidth(0, 1.5), 2);
        expect(line.markerSize(0), 7);
        final legend = OfficeLineLegendLayout(
          line,
          visual.chart.copy()..legendSize = 10,
          width: 420,
          height: 230,
          measure: (_, _, _, _) => 20,
        );
        expect(legend.grid.entries, hasLength(2));
        expect(
          legend.grid.entries.last.x - legend.grid.entries.first.x,
          closeTo(66.93, .01),
        );
        final narrowLegend = OfficeLineLegendLayout(
          line,
          visual.chart.copy()..legendSize = 10,
          width: 200,
          height: 230,
          measure: (_, _, _, _) => 20,
        );
        expect(
          narrowLegend.grid.entries.last.x - narrowLegend.grid.entries.first.x,
          closeTo(57.6, .01),
        );
        expect(legend.keyEnd - legend.keyStart, closeTo(19.2, .01));
        expect(visual.chart.categoryTitle, 'Month');
        expect(line.categories, ['April', 'May', 'June']);
        expect(line.series.map((series) => series.name), [
          'Retail',
          'Services',
        ]);
        expect(line.series.map((series) => series.color), ['FF0000', '0000FF']);
        expect(line.series.first.points.map((point) => point.x), [0, 2]);
        expect(line.series.first.points.map((point) => point.value), [-10, 20]);
        expect(line.limits, (min: -12.0, max: 24.0));
        expect(line.connectGaps, isFalse);
        expect(line.smoothSeries, [false, true]);
      }
      final pdf = PdfFile.open(OfficePrint.workbook(reopened));
      final outs = [
        for (var i = 0; i < pdf.pageCount; i++)
          String.fromCharCodes(
            pdf.store.streamBytes(pdf.pageDict(i)['Contents'])!,
          ),
      ].join();
      expect(outs, contains('1 0 0 RG'));
      expect(outs, contains('0 0 1 RG'));
      expect(outs, contains('Retail'));
      expect(outs, contains('Services'));
      expect(RegExp(r'/Im1 Do').allMatches(outs), hasLength(2));
      expect(outs, isNot(contains('/Im2 Do')));

      final sheet = reopened.firstSheet;
      final drawing = sheet.drawings.single
        ..sourceFromA1 = 'B1'
        ..sourceToA1 = 'B3'
        ..labelsFromA1 = 'A1'
        ..labelsToA1 = 'A3';
      sheet.cellA1('B1').value = -25;
      sheet.cellA1('B3').value = 50;
      SheetChartData.refreshDrawing(reopened, sheet, drawing);
      final updated = drawing.visual.importedLineChart!;
      expect(updated.axisTicks, [-12, -6, 0, 6, 12, 18, 24]);
      expect(updated.markerSize(0), 7);
      expect(updated.pointLabelStyle(1), (
        size: 9.0,
        family: 'Arial',
        color: '112233',
        bold: true,
      ));
      expect(updated.lineWidth(0, 1.5), 2);
      expect(updated.series.first.points.map((point) => point.x), [0, 2]);
      expect(updated.series.first.points.map((point) => point.value), [
        -25,
        50,
      ]);
      expect(updated.series.last.points.map((point) => point.value), [
        3,
        12,
        7,
      ]);
    },
  );

  test('native line labels refresh linked cell formats by category', () {
    String series(int index, String column, String format) =>
        '<c:ser><c:idx val="$index"/><c:order val="$index"/>'
        '<c:dLbls>$format<c:showVal val="1"/></c:dLbls>'
        '<c:cat><c:strLit><c:ptCount val="2"/>'
        '<c:pt idx="0"><c:v>One</c:v></c:pt>'
        '<c:pt idx="1"><c:v>Two</c:v></c:pt></c:strLit></c:cat>'
        '<c:val><c:numRef><c:f>Sheet1!$column'
        '1:$column'
        '2</c:f>'
        '<c:numCache><c:formatCode>0</c:formatCode><c:ptCount val="2"/>'
        '<c:pt idx="0"><c:v>1234.5</c:v></c:pt>'
        '<c:pt idx="1"><c:v>0.25</c:v></c:pt>'
        '</c:numCache></c:numRef></c:val></c:ser>';
    final book = _openChart(
      '<row r="1"><c r="B1"><v>1234.5</v></c>'
      '<c r="C1"><v>1234.5</v></c></row>'
      '<row r="2"><c r="B2"><v>0.25</v></c>'
      '<c r="C2"><v>0.25</v></c></row>',
      cat: '',
      chartXml:
          '<c:chartSpace xmlns:c="${OfficeNamespaces.c}"><c:lang val="en-US"/>'
          '<c:chart><c:plotArea><c:lineChart><c:grouping val="standard"/>'
          '${series(0, 'B', '')}'
          '${series(1, 'C', '<c:numFmt formatCode="0.0" sourceLinked="0"/>')}'
          '</c:lineChart><c:valAx><c:scaling><c:min val="0"/><c:max val="2000"/>'
          '</c:scaling><c:numFmt formatCode="#,##0.0" sourceLinked="0"/>'
          '<c:majorUnit val="1000"/></c:valAx></c:plotArea></c:chart>'
          '</c:chartSpace>',
    );
    book.formulaLocale = 'de_DE';
    final pdf = PdfFile.open(OfficePrint.workbook(book));
    final content = [
      for (var i = 0; i < pdf.pageCount; i++)
        String.fromCharCodes(
          pdf.store.streamBytes(pdf.pageDict(i)['Contents'])!,
        ),
    ].join();
    expect(content, contains('1.000,0'));
    book.styles = SmlStyleSheet.parse(
      '<styleSheet xmlns="$_x">'
      '<numFmts count="1"><numFmt numFmtId="164" '
      'formatCode="#,##0.00;[Red](#,##0.00)"/></numFmts>'
      '<cellXfs count="4">'
      '<xf numFmtId="0"/><xf numFmtId="4"/><xf numFmtId="9"/><xf numFmtId="164"/>'
      '</cellXfs></styleSheet>',
    );
    final sheet = book.firstSheet;
    sheet.cellA1('B1').styleIndex = 1;
    sheet.cellA1('B2').styleIndex = 2;
    sheet.cellA1('C1').styleIndex = 1;
    SheetChartData.refreshWorkbook(book);
    OfficeLineChart chart() => sheet.drawings.single.visual.importedLineChart!;
    expect(chart().pointLabel(0, 1234.5, categoryIndex: 0), '1.234,50');
    expect(chart().pointLabel(0, .25, categoryIndex: 1), '25%');
    expect(chart().pointLabel(1, 1234.5, categoryIndex: 0), '1234.5');
    expect(chart().axisLabel(1234.5), '1.234,5');

    sheet.cellA1('B1')
      ..styleIndex = 2
      ..value = .375;
    SheetChartData.refreshWorkbook(book);
    expect(chart().series.first.points.first.value, .375);
    expect(chart().pointLabel(0, .375, categoryIndex: 0), '38%');

    sheet.cellA1('B2')
      ..styleIndex = 3
      ..value = -4234.5;
    SheetChartData.refreshWorkbook(book);
    expect(chart().pointLabel(0, -4234.5, categoryIndex: 1), '(4.234,50)');
    expect(chart().pointLabelStyle(0, categoryIndex: 0).color, '222222');
    expect(chart().pointLabelStyle(0, categoryIndex: 1).color, 'FF0000');
    expect(chart().pointLabelStyle(1, categoryIndex: 1).color, '222222');

    book.formulaLocale = null;
    SheetChartData.refreshWorkbook(book);
    expect(chart().axisLabel(1234.5), '1,234.5');
  });

  test('line smoothing joins points with Excel tangents and respects gaps', () {
    final points = [
      for (final (category, value) in [(0, 3.0), (1, 0.0), (2, 9.0), (4, 5.0)])
        ChartPoint(label: '', value: value, x: category.toDouble()),
    ];
    List<List<double>> trace({
      required bool smooth,
      required bool connectGaps,
    }) {
      final chart = OfficeLineChart(
        categories: const ['A', 'B', 'C', 'D', 'E'],
        series: [ChartSeries(name: 'Test', points: points)],
        smoothSeries: [smooth],
        connectGaps: connectGaps,
      );
      final path = <List<double>>[];
      chart.traceSeries(
        0,
        category: (index) => index * 3.0,
        ordinate: (value) => value,
        moveTo: (x, y) => path.add([x, y]),
        lineTo: (x, y) => path.add([x, y]),
        curveTo: (x1, y1, x2, y2, x, y) => path.add([x1, y1, x2, y2, x, y]),
      );
      return path;
    }

    expect(trace(smooth: true, connectGaps: false), [
      [0, 3],
      [1, 2, 2, -1, 3, 0],
      [4, 1, 5, 6, 6, 9],
      [12, 5],
    ]);
    expect(trace(smooth: true, connectGaps: true).last, [
      8,
      91 / 9,
      10,
      19 / 3,
      12,
      5,
    ]);
    expect(trace(smooth: false, connectGaps: true), [
      [0, 3],
      [3, 0],
      [6, 9],
      [12, 5],
    ]);
  });

  test('spreadsheet line charts scale large positive and signed ranges', () {
    OfficeLineChart line(double first) => OfficeLineChart(
      categories: const ['A', 'B'],
      series: [
        ChartSeries(
          name: 'Value',
          points: [
            ChartPoint(label: 'A', value: first, x: 0),
            ChartPoint(label: 'B', value: 1654558, x: 1),
          ],
        ),
      ],
      connectGaps: false,
      spreadsheetAxis: true,
    );
    expect(line(98000).axisTicks, [
      for (int value = 0; value <= 1800000; value += 200000) value,
    ]);
    expect(line(-152084).axisTicks, [
      for (int value = -400000; value <= 1800000; value += 200000) value,
    ]);
  });

  test('XLSX pie charts keep native point and label styles', () {
    final book = _openChart(
      '',
      cat: '',
      chartXml:
          '''
<c:chartSpace xmlns:c="${OfficeNamespaces.c}" xmlns:a="${OfficeNamespaces.a}">
<c:chart><c:plotArea><c:pieChart><c:ser>
<c:dPt><c:idx val="1"/><c:spPr><a:solidFill><a:srgbClr val="112233"/></a:solidFill></c:spPr></c:dPt>
<c:dLbls><c:txPr><a:bodyPr/><a:lstStyle/><a:p>
<a:pPr><a:defRPr sz="1000" b="1"><a:solidFill><a:srgbClr val="1246ae"/></a:solidFill><a:latin typeface="Calibri"/></a:defRPr></a:pPr>
</a:p></c:txPr><c:dLblPos val="bestFit"/><c:showPercent val="1"/></c:dLbls>
<c:cat><c:strLit><c:pt idx="0"><c:v>Retail</c:v></c:pt><c:pt idx="1"><c:v>Parts</c:v></c:pt></c:strLit></c:cat>
<c:val><c:numLit><c:pt idx="0"><c:v>25</c:v></c:pt><c:pt idx="1"><c:v>75</c:v></c:pt></c:numLit></c:val>
</c:ser><c:firstSliceAng val="90"/></c:pieChart></c:plotArea>
<c:legend><c:legendPos val="b"/></c:legend></c:chart></c:chartSpace>''',
    );
    final reopened = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(book),
    );
    final visual = reopened.firstSheet.drawings.single.visual;
    expect(visual.chart.dataLabelSize, 10);
    expect(visual.chart.dataLabelFamily, 'Calibri');
    expect(visual.chart.dataLabelColor, '1246AE');
    expect(visual.chart.dataLabelBold, isTrue);
    expect(visual.chart.spreadsheetPieLayout, isTrue);
    final layout = OfficePieLayout(visual, 300, 200);
    expect(layout.slices.map((slice) => slice.label), ['25%', '75%']);
    expect(layout.slices.first.start, 0);
    expect(layout.slices.first.point.color, isNot('112233'));
    expect(layout.slices.last.point.color, '112233');
    expect(layout.legend, hasLength(2));
    expect(layout.legend.first.y, greaterThan(layout.cy + layout.radius));
    final firstEntry = layout.legend.first;
    expect(
      layout.legend.last.x - firstEntry.x - firstEntry.width,
      closeTo(layout.legendSize, .001),
    );

    final pdf = PdfFile.open(OfficePrint.workbook(reopened));
    final content = [
      for (var i = 0; i < pdf.pageCount; i++)
        String.fromCharCodes(
          pdf.store.streamBytes(pdf.pageDict(i)['Contents'])!,
        ),
    ].join();
    expect(content, contains('25%'));
    expect(content, contains('75%'));
    final labelText = [
      for (var i = 0; i < pdf.pageCount; i++)
        ...pdf
            .displayList(i)
            .ops
            .whereType<PdfDrawText>()
            .where((op) => op.color == 0xff1246ae),
    ].map((op) => op.text).join();
    expect(labelText, contains('25%'));
    expect(labelText, contains('75%'));

    // Editing the chart regenerates its DrawingML rather than copying the
    // original chart part.
    visual.title = 'Revised chart';
    final rebuilt = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(reopened),
    );
    final rebuiltVisual = rebuilt.firstSheet.drawings.single.visual;
    expect(rebuiltVisual.title, 'Revised chart');
    expect(rebuiltVisual.chart.dataLabelSize, 10);
    expect(rebuiltVisual.chart.dataLabelFamily, 'Calibri');
    expect(rebuiltVisual.chart.dataLabelColor, '1246AE');
    expect(rebuiltVisual.chart.dataLabelBold, isTrue);
  });

  test(
    'native line chart refreshes secondary source cells and sparse caches',
    () {
      final book = _openChart(
        '''
<row r="1"><c r="A1"><v>10</v></c><c r="B1"><v>20</v></c><c r="C1"><v>30</v></c></row>
<row r="2"><c r="A2"><v>40</v></c><c r="C2"><f>A2*2</f><v>80</v></c></row>
''',
        cat: '',
        chartXml:
            '''
<c:chartSpace xmlns:c="${OfficeNamespaces.c}">
<c:chart><c:plotArea><c:lineChart><c:grouping val="standard"/>
<c:ser><c:idx val="0"/><c:val><c:numRef><c:f>${r'Sheet1!$A$1:$C$1'}</c:f>
<c:numCache><c:formatCode>General</c:formatCode><c:ptCount val="3"/>
<c:pt idx="0"><c:v>10</c:v></c:pt><c:pt idx="1"><c:v>20</c:v></c:pt>
<c:pt idx="2"><c:v>30</c:v></c:pt></c:numCache></c:numRef></c:val></c:ser>
<c:ser><c:idx val="1"/><c:val><c:numRef><c:f>${r'Sheet1!$A$2:$C$2'}</c:f>
<c:numCache><c:formatCode>0.00</c:formatCode><c:ptCount val="3"/>
<c:pt idx="0"><c:v>41</c:v></c:pt><c:pt idx="2"><c:v>82</c:v></c:pt>
</c:numCache></c:numRef></c:val></c:ser>
<c:ser><c:idx val="2"/><c:val><c:numRef><c:f>${r"'[outside.xlsx]Sheet1'!$A$2:$C$2"}</c:f>
<c:numCache><c:ptCount val="3"/><c:pt idx="0"><c:v>500</c:v></c:pt></c:numCache>
</c:numRef></c:val></c:ser>
</c:lineChart></c:plotArea><c:dispBlanksAs val="gap"/></c:chart></c:chartSpace>''',
      );
      final sheet = book.firstSheet;
      final drawing = sheet.drawings.single;
      List<double> series(int index) => drawing
          .visual
          .importedLineChart!
          .series[index]
          .points
          .map((point) => point.value)
          .toList();
      expect(series(0), [10, 20, 30]);
      expect(series(1), [40, 80]);
      expect(series(2), [500]);
      expect(sheet.cellOrNull(SmlCellRef.parse('B2')), isNull);

      SheetRename.rename(book, sheet, 'Updated');
      _cell(book, 'A2').value = 60;
      final saved = SheetSerializer().writeBytes(book);
      expect(series(1), [60, 120]);
      final package = OpcPackage.openBytes(saved);
      final raw = package.getPart('/xl/charts/chart1.xml')!.readText();
      expect(raw, contains(r"'Updated'!$A$2:$C$2"));
      expect(raw, contains('<c:formatCode>0.00</c:formatCode>'));
      expect(raw, contains('<c:pt idx="2"><c:v>120.0</c:v></c:pt>'));
      expect(raw, contains('<c:pt idx="0"><c:v>500</c:v></c:pt>'));
      final reopened = SheetDeserializer().readBytes(saved);
      final points = reopened
          .firstSheet
          .drawings
          .single
          .visual
          .importedLineChart!
          .series[1]
          .points;
      expect(points.map((point) => point.x), [0, 2]);
    },
  );

  test('native XLSX line point labels retain series and chart placement', () {
    final positions = <String?>[null, 't', 'b', 'l', 'r', 'ctr'];
    String chartXml(String? sharedPosition) {
      final series = StringBuffer();
      for (final (index, position) in positions.indexed) {
        series.write(
          '<c:ser><c:idx val="$index"/><c:dLbls>'
          '${position == null ? '' : '<c:dLblPos val="$position"/>'}'
          '<c:showVal val="1"/></c:dLbls>'
          '<c:val><c:numLit><c:ptCount val="1"/>'
          '<c:pt idx="0"><c:v>${index + 10}</c:v></c:pt></c:numLit></c:val></c:ser>',
        );
      }
      return '''
<c:chartSpace xmlns:c="${OfficeNamespaces.c}"><c:chart><c:plotArea>
<c:lineChart><c:grouping val="standard"/>$series
${sharedPosition == null ? '' : '<c:dLbls><c:dLblPos val="$sharedPosition"/></c:dLbls>'}
</c:lineChart></c:plotArea></c:chart></c:chartSpace>''';
    }

    for (final inherited in [null, 'l']) {
      final workbook = _openChart('', cat: '', chartXml: chartXml(inherited));
      final saved = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(workbook),
      );
      final chart = saved.firstSheet.drawings.single.visual.importedLineChart!;
      expect(chart.labelPositions, [
        inherited == null ? LineLabelPosition.right : LineLabelPosition.left,
        LineLabelPosition.above,
        LineLabelPosition.below,
        LineLabelPosition.left,
        LineLabelPosition.right,
        LineLabelPosition.center,
      ]);
      expect(chart.pointLabelLeft(3, 24, worksheet: true), -31);
      expect(chart.pointLabelLeft(4, 24, worksheet: true), 7);
      expect(chart.pointLabelLeft(5, 24, worksheet: true), -12);
    }
  });

  test('XLSX line plots honor chart and axis title overlays', () {
    String title(String text, String overlay) =>
        '<c:title><c:tx><c:rich><a:bodyPr/><a:lstStyle/><a:p>'
        '<a:r><a:rPr sz="1800"/><a:t>$text</a:t></a:r>'
        '</a:p></c:rich></c:tx>$overlay</c:title>';
    const off = '<c:overlay val="0"/>';
    const on = '<c:overlay val="1"/>';
    final workbook = _openChart(
      '',
      cat: '',
      chartXml:
          '''
<c:chartSpace xmlns:c="${OfficeNamespaces.c}" xmlns:a="${OfficeNamespaces.a}">
<c:chart>${title('Chart title', '')}
<c:plotArea><c:lineChart><c:grouping val="standard"/><c:ser>
<c:cat><c:strLit><c:pt idx="0"><c:v>North</c:v></c:pt><c:pt idx="1"><c:v>South</c:v></c:pt></c:strLit></c:cat>
<c:val><c:numLit><c:pt idx="0"><c:v>25</c:v></c:pt><c:pt idx="1"><c:v>75</c:v></c:pt></c:numLit></c:val>
</c:ser></c:lineChart>
<c:catAx>${title('Region', on)}<c:tickLblPos val="nextTo"/></c:catAx>
<c:valAx>${title('Amount', off)}
<c:txPr><a:bodyPr/><a:lstStyle/><a:p><a:pPr><a:defRPr sz="1000"/></a:pPr></a:p></c:txPr>
<c:crosses val="autoZero"/><c:crossBetween val="between"/></c:valAx>
</c:plotArea><c:legend><c:legendPos val="b"/></c:legend></c:chart></c:chartSpace>''',
    );
    final visual = workbook.firstSheet.drawings.single.visual;
    final line = visual.importedLineChart!;
    final display = visual.chart;
    expect(display.titleOverlay, isNull);
    expect(display.categoryTitleOverlay, isTrue);
    expect(display.valueTitleOverlay, isFalse);
    final insets = line.worksheetInsets(
      display,
      titleHeight: 18,
      legendHeight: 18,
      widestAxisLabel: 40,
      signed: false,
    )!;
    expect(insets.top, closeTo(11.1026, .001));
    expect(insets.left, closeTo(77, .001));
    expect(insets.bottom, closeTo(54.134, .001));
    final signedInsets = line.worksheetInsets(
      display,
      titleHeight: 18,
      legendHeight: 18,
      widestAxisLabel: 40,
      signed: true,
    )!;
    expect(signedInsets.bottom, closeTo(40.185, .001));

    OfficeLineLegendLayout legend(ChartDisplay display) =>
        OfficeLineLegendLayout(
          line,
          display,
          width: 420,
          height: 230,
          measure: (_, _, _, _) => 30,
        );
    final overlayLegend = legend(display.copy()..legendSize = 10);
    final firstLegendBaseline =
        -overlayLegend.grid.height -
        overlayLegend.bottomInset +
        overlayLegend.grid.fontSize +
        1;
    expect(
      firstLegendBaseline - overlayLegend.categoryTitleBaselineFromBottom!,
      closeTo(27, .01),
    );
    expect(
      legend(
        display.copy()..categoryTitleOverlay = false,
      ).categoryTitleBaselineFromBottom,
      isNull,
    );
    expect(
      legend(
        display.copy()..showLegend = false,
      ).categoryTitleBaselineFromBottom,
      isNull,
    );

    visual.title = 'Updated line chart';
    final reopened = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(workbook),
    );
    final updated = reopened.firstSheet.drawings.single.visual;
    expect(updated.title, 'Updated line chart');
    expect(updated.chart.titleOverlay, isNull);
    expect(updated.chart.categoryTitleOverlay, isTrue);
    expect(updated.chart.valueTitleOverlay, isFalse);
  });

  test('XLSX pie titles preserve the overlay and automatic plot layout', () {
    for (final (overlay, titleSetting) in [
      (null, ''),
      (true, '<c:overlay val="1"/>'),
      (false, '<c:overlay val="0"/>'),
    ]) {
      final workbook = _openChart(
        '',
        cat: '',
        chartXml:
            '''
<c:chartSpace xmlns:c="${OfficeNamespaces.c}" xmlns:a="${OfficeNamespaces.a}">
<c:chart>
<c:title><c:tx><c:rich><a:bodyPr/><a:lstStyle/><a:p>
<a:r><a:rPr sz="1800"/><a:t>Distribution</a:t></a:r>
</a:p></c:rich></c:tx>$titleSetting</c:title>
<c:plotArea><c:pieChart><c:ser>
<c:dLbls><c:txPr><a:bodyPr/><a:lstStyle/><a:p>
<a:pPr><a:defRPr sz="1000"/></a:pPr></a:p></c:txPr>
<c:dLblPos val="bestFit"/><c:showPercent val="1"/></c:dLbls>
<c:cat><c:strLit><c:pt idx="0"><c:v>North</c:v></c:pt><c:pt idx="1"><c:v>South</c:v></c:pt></c:strLit></c:cat>
<c:val><c:numLit><c:pt idx="0"><c:v>25</c:v></c:pt><c:pt idx="1"><c:v>75</c:v></c:pt></c:numLit></c:val>
</c:ser></c:pieChart></c:plotArea>
<c:legend><c:legendPos val="b"/><c:txPr><a:bodyPr/><a:lstStyle/>
<a:p><a:pPr><a:defRPr sz="1000"/></a:pPr></a:p></c:txPr>
<c:overlay val="0"/></c:legend></c:chart></c:chartSpace>''',
      );
      final visual = workbook.firstSheet.drawings.single.visual;
      expect(visual.chart.titleOverlay, overlay);
      final layout = OfficePieLayout(visual, 546, 308);
      expect(layout.cy, closeTo(overlay == false ? 157.446 : 141.959, .01));
      expect(layout.radius, closeTo(overlay == false ? 99.662 : 113.214, .01));

      final inside = overlay == false
          ? layout.radius * .83
          : layout.radius - 13.5;
      for (final label in layout.dataLabels) {
        final x = label.x - layout.cx;
        final y = label.y - layout.cy;
        expect(x * x + y * y, closeTo(inside * inside, .01));
      }

      visual.title = 'Updated distribution';
      final reopened = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(workbook),
      );
      final updated = reopened.firstSheet.drawings.single.visual;
      expect(updated.title, 'Updated distribution');
      expect(updated.chart.titleOverlay, overlay);
      expect(updated.chart.spreadsheetPieLayout, isTrue);
    }
  });

  test('automatic XLSX bottom legends reserve the fitted number of rows', () {
    final visual = OfficeVisual(
      kind: OfficeVisualKind.chartPie,
      title: 'Annual expenses',
      chart: ChartDisplay(
        spreadsheetPieLayout: true,
        titleSize: 18,
        legendSize: 10,
        showPercent: true,
      ),
      points: [
        for (final name in ['A', 'B', 'C', 'D', 'E', 'F'])
          ChartPoint(label: name, value: 1),
      ],
    );
    const advances = [61.5, 48.4, 63.1, 43.9, 109.1, 91.0];
    double measure(String text, double size, bool bold, String? family) =>
        text.length == 1 ? advances[text.codeUnitAt(0) - 65] : 120;

    for (final (width, height, rows, radius) in [
      (235.0, 259.0, 6, 39.325),
      (390.0, 185.0, 3, 30.683),
      (390.0, 315.0, 3, 87.558),
      (451.0, 259.0, 2, 70.970),
      (510.0, 259.0, 2, 70.970),
      (570.0, 259.0, 1, 78.225),
    ]) {
      final layout = OfficePieLayout(visual, width, height, measure: measure);
      expect(layout.legend.map((entry) => entry.y).toSet(), hasLength(rows));
      expect(layout.legend.map((entry) => entry.point.label), [
        'A',
        'B',
        'C',
        'D',
        'E',
        'F',
      ]);
      expect(layout.radius, closeTo(radius, .03));
      if (rows == 1) {
        final first = layout.legend.first;
        expect(
          layout.legend[1].x - first.x - first.width,
          closeTo(16 / 7, .001),
        );
      }
      if (rows == 2) {
        final x = layout.legend.take(3).map((entry) => entry.x).toList();
        expect(x[1] - x[0], closeTo(x[2] - x[1], .001));
      }
    }
  });

  test(
    'pie labels preserve zero and allocate whole percentages to total 100',
    () {
      final visual = OfficeVisual(
        kind: OfficeVisualKind.chartPie,
        chart: ChartDisplay(showPercent: true),
        points: [
          for (final (index, value) in [56.4673, 31.3724, 12.1603, 0.0].indexed)
            ChartPoint(label: 'Category ${index + 1}', value: value),
        ],
      );
      final layout = OfficePieLayout(visual, 400, 300);
      expect(layout.slices.map((slice) => slice.label), [
        '57%',
        '31%',
        '12%',
        '0%',
      ]);
      expect(layout.slices.last.sweep, 0);
      expect(layout.legend, hasLength(4));
    },
  );

  test('broad worksheet percentages use the rounded horizontal position', () {
    final visual = OfficeVisual(
      kind: OfficeVisualKind.chartPie,
      chart: ChartDisplay(spreadsheetPieLayout: true, showPercent: true),
      points: [
        ChartPoint(label: 'A', value: 31.3),
        ChartPoint(label: 'B', value: 33.6),
        ChartPoint(label: 'C', value: 35.1),
      ],
    );
    final layout = OfficePieLayout(visual, 400, 300);
    final slice = layout.slices[1];
    final label = layout.dataLabels[1];
    final distance = layout.radius * .83;
    expect(slice.sweep, closeTo(2 * math.pi * .336, 1e-8));
    expect(label.text, '34%');
    expect(
      label.x,
      closeTo(layout.cx + distance * math.cos(82.8 * math.pi / 180), 1e-8),
    );
    expect(
      label.y,
      closeTo(
        layout.cy + distance * math.sin(slice.start + slice.sweep / 2),
        1e-8,
      ),
    );
  });

  test('measured chart titles and narrow legends retain their contents', () {
    final chart = OfficeVisual(
      kind: OfficeVisualKind.chartPie,
      title: 'Wider region has a continuous title',
      chart: ChartDisplay(
        titleSize: 18,
        titleFamily: 'Calibri',
        legendSize: 10,
      ),
      points: [
        for (final name in [
          'Meetings',
          'Technology',
          'Payroll',
          'Vehicles',
          'Advertising and representation',
          'Other expenses',
        ])
          ChartPoint(label: name, value: 1),
      ],
    );
    double measure(String value, double size, bool bold, String? family) =>
        value.length * size * .44;
    final title = chart.chartTitleLines(308, 18, measure: measure);
    expect(title, [chart.title]);
    expect(chart.chartTitleLineTop(1, 18), 21);
    chart.chart
      ..spreadsheetPieLayout = true
      ..titleOverlay = null;
    expect(chart.chartTitleLineTop(0, 18), 6);
    expect(chart.chartTitleLineTop(1, 18), 28);
    chart.chart.titleOverlay = false;
    expect(chart.chartTitleLineTop(1, 18), 21);
    chart.chart.spreadsheetPieLayout = false;
    final compact = OfficePieLayout(chart, 218, 170, measure: measure);
    expect(
      compact.legend.map((entry) => entry.point.label),
      chart.points.map((point) => point.label),
    );
    expect(
      compact.legend.map((entry) => entry.y).toSet().length,
      greaterThan(1),
    );
  });

  test('automatic pie labels separate nearby small slices and retain zero', () {
    final visual = OfficeVisual(
      kind: OfficeVisualKind.chartPie,
      title: 'Categories',
      chart: ChartDisplay(
        spreadsheetPieLayout: true,
        showPercent: true,
        titleSize: 18,
        legendSize: 10,
        dataLabelSize: 10,
      ),
      points: [
        for (final (index, number) in [75.0, 11.9, 2.4, .2, 3.5, 7.0].indexed)
          ChartPoint(label: 'Category ${index + 1}', value: number),
      ],
    );
    final layout = OfficePieLayout(
      visual,
      390,
      264,
      measure: (value, size, _, _) => value.length * size * .5,
    );
    expect(
      layout.dataLabels.map((label) => label.text),
      layout.slices.map((slice) => slice.label),
    );
    expect(layout.dataLabels.map((label) => label.text), contains('0%'));
    final small = layout.dataLabels.sublist(2, 5);
    for (final (i, a) in small.indexed) {
      for (final b in small.skip(i + 1)) {
        expect(
          (a.x - b.x).abs() >= (a.width + b.width) / 2 ||
              (a.y - b.y).abs() >= 10,
          isTrue,
        );
      }
    }
  });

  test(
    'worksheet pie stacks a narrow top label above a nearby inside label',
    () {
      final visual = OfficeVisual(
        kind: OfficeVisualKind.chartPie,
        title: 'Distribution',
        chart: ChartDisplay(
          spreadsheetPieLayout: true,
          showPercent: true,
          titleOverlay: true,
          legendSize: 10,
          dataLabelSize: 10,
        ),
        points: [
          for (final (index, value) in [73.5, 12.0, 1.9, 3.8, 1.3, 7.5].indexed)
            ChartPoint(label: 'Category ${index + 1}', value: value),
        ],
      );
      final labels = OfficePieLayout(visual, 750, 320).dataLabels;
      final above = labels.singleWhere((label) => label.text == '1%');
      final inside = labels.singleWhere((label) => label.text == '4%');
      expect(above.x, closeTo(inside.x, .001));
      expect(inside.y - above.y, greaterThan(20));
    },
  );

  test('wide side labels clear the horizontal diameter of an overlaid pie', () {
    final visual = OfficeVisual(
      kind: OfficeVisualKind.chartPie,
      title: 'Distribution',
      chart: ChartDisplay(
        spreadsheetPieLayout: true,
        showPercent: true,
        titleOverlay: true,
        dataLabelSize: 10,
      ),
      points: [
        ChartPoint(label: 'First', value: 45),
        ChartPoint(label: 'Second', value: 55),
      ],
    );
    final layout = OfficePieLayout(visual, 600, 320);
    final first = layout.dataLabels.first;
    final last = layout.dataLabels.last;
    expect(first.text, '45%');
    expect(last.text, '55%');
    expect(first.x, greaterThan(layout.cx));
    expect(last.x, lessThan(layout.cx));
    expect(first.y, lessThan(layout.cy - 20));
    expect(last.y, greaterThan(layout.cy + 20));
    expect(first.x + last.x, closeTo(2 * layout.cx, .001));
    expect(first.y + last.y, closeTo(2 * layout.cy, .001));
  });

  test('automatic pie labels use measured advance to fit inside a slice', () {
    final visual = OfficeVisual(
      kind: OfficeVisualKind.chartPie,
      title: 'Distribution',
      chart: ChartDisplay(
        spreadsheetPieLayout: true,
        showPercent: true,
        dataLabelSize: 10,
      ),
      points: [
        ChartPoint(label: 'Large', value: 95),
        ChartPoint(label: 'Small', value: 5),
      ],
    );
    OfficePieLayout layout(double labelWidth) => OfficePieLayout(
      visual,
      390,
      240,
      measure: (text, size, _, _) =>
          text == '5%' ? labelWidth : text.length * size * .5,
    );
    double squaredDistance(OfficePieLayout layout) {
      final label = layout.dataLabels.last;
      expect(label.text, '5%');
      final dx = label.x - layout.cx;
      final dy = label.y - layout.cy;
      return dx * dx + dy * dy;
    }

    final narrow = layout(10);
    final wide = layout(26);
    expect(squaredDistance(narrow), lessThan(narrow.radius * narrow.radius));
    expect(squaredDistance(wide), greaterThan(wide.radius * wide.radius));
  });

  group('headers and footers', () {
    test('font codes stay inside their section', () {
      final SmlWorkbook book = SheetDeserializer().read(
        _package(
          '',
          drawing:
              '<headerFooter><oddHeader>&amp;L&amp;"Arial,Bold"&amp;14Q3 '
              '&amp;&amp; Q4&amp;C&amp;"Times New Roman,Regular"&amp;12&amp;A'
              '</oddHeader><oddFooter xml:space="preserve">'
              '&amp;RPage &amp;P of &amp;N\n'
              '</oddFooter></headerFooter>',
        ),
      );
      final SmlHeaderFooter hf = book.sheets.first.headerFooter!;
      expect(hf.headerLeft, '&"Arial,Bold"&14Q3 && Q4');
      expect(hf.headerCenter, '&"Times New Roman,Regular"&12&A');
      expect(hf.headerRight, isEmpty);
      expect(hf.footerRight, 'Page &P of &N\n');

      final saved = SheetSerializer().write(book);
      expect(
        saved.getPart('/xl/worksheets/sheet1.xml')!.readText(),
        contains('<oddFooter xml:space="preserve">'),
      );
      final SmlHeaderFooter again = SheetDeserializer()
          .read(saved)
          .sheets
          .first
          .headerFooter!;
      expect(again.headerLeft, hf.headerLeft);
      expect(again.headerCenter, hf.headerCenter);
      expect(again.footerRight, hf.footerRight);
    });

    test('print pictures use their VML slots and worksheet scale', () {
      const sheetPath = '/xl/worksheets/sheet1.xml';
      const drawingPath = '/xl/drawings/headerPictures.vml';
      final package = _package(
        '<row r="1"><c r="A1"><v>1</v></c></row>',
        drawing:
            '<pageMargins left="0.5" right="0.75" top="1" bottom="1" '
            'header="0.25" footer="0.5"/>'
            '<pageSetup paperSize="9" scale="50"/>'
            '<headerFooter><oddHeader>&amp;L&amp;&amp;G&amp;R&amp;G</oddHeader>'
            '<oddFooter>&amp;C&amp;G</oddFooter></headerFooter>'
            '<legacyDrawingHF r:id="rIdHeaderPictures"/>',
      );
      package
          .relationshipsFor(sheetPath)
          .add(
            type: '${OfficeNamespaces.r}/vmlDrawing',
            target: '../drawings/headerPictures.vml',
            id: 'rIdHeaderPictures',
          );
      package.createPart(
        drawingPath,
        'application/vnd.openxmlformats-officedocument.vmlDrawing',
        utf8.encode(
          '<xml xmlns:v="${OfficeNamespaces.v}" xmlns:o="${OfficeNamespaces.o}">'
          '<v:shape id="RH" style="width:100pt;height:40pt">'
          '<v:imagedata o:relid="rIdLogo"/></v:shape>'
          '<v:shape id="CF" style="width:2in;height:30pt">'
          '<v:imagedata o:relid="rIdLogo"/></v:shape>'
          '<v:shape id="LH" style="width:100pt;height:40pt">'
          '<v:imagedata o:relid="rIdLogo"/></v:shape></xml>',
        ),
      );
      package
          .relationshipsFor(drawingPath)
          .add(
            type: RelationshipTypes.image,
            target: '../media/logo.png',
            id: 'rIdLogo',
          );
      package.createPart(
        '/xl/media/logo.png',
        'image/png',
        PngBytes.studioCard(width: 8, height: 8),
      );

      final book = SheetDeserializer().read(package);
      final output = PdfFile.open(OfficePrint.workbook(book));
      final page = output.pageAt(0);
      final pictures = output.displayList(0).ops.whereType<PdfDrawImage>();
      expect(pictures, hasLength(2));
      final header = pictures.first;
      expect(header.placeholder, isFalse);
      expect(header.x, closeTo(page.width - 54 - 50, .01));
      expect(header.y, closeTo(18, .01));
      expect(header.width, closeTo(50, .01));
      expect(header.height, closeTo(20, .01));
      final footer = pictures.last;
      expect(footer.placeholder, isFalse);
      expect(footer.x, closeTo((36 + page.width - 54 - 72) / 2, .01));
      expect(footer.y, closeTo(page.height - 36 - 15, .01));
      expect(footer.width, closeTo(72, .01));

      final pageSetup = book.firstSheet.pageSetup!;
      pageSetup.headerMarginIn += 0.6 / 72;
      pageSetup.footerMarginIn += 0.6 / 72;
      book.firstSheet.headerFooter!.scaleWithDocument = false;
      final unscaled = PdfFile.open(OfficePrint.workbook(book));
      final unscaledPictures = unscaled
          .displayList(0)
          .ops
          .whereType<PdfDrawImage>();
      expect(unscaledPictures.first.x, closeTo(page.width.floor() - 154, .01));
      expect(unscaledPictures.first.y, closeTo(18, .01));
      expect(unscaledPictures.first.width, closeTo(100, .01));
      expect(unscaledPictures.last.y, closeTo(page.height.ceil() - 66, .01));
      pageSetup.headerMarginIn -= 0.6 / 72;
      pageSetup.footerMarginIn -= 0.6 / 72;
      book.firstSheet.headerFooter!.scaleWithDocument = true;

      final sheet = book.firstSheet
        ..printArea = SmlRange.parse('A1:B1')
        ..printTitleCols = SmlRange.parse('A1:A1')
        ..setColumnWidth(0, 400)
        ..setColumnWidth(1, 400);
      sheet.pageSetup!.fitToPage = true;
      sheet.pageSetup!.fitToWidth = 1;
      final fitted = PdfFile.open(OfficePrint.workbook(book));
      final fittedHeader = fitted
          .displayList(0)
          .ops
          .whereType<PdfDrawImage>()
          .first;
      // The title strip adds a third 300pt column to the fit calculation.
      // At 56%, it would leave less than two points inside the page margins.
      expect(fittedHeader.width, closeTo(55, .01));
      expect(fitted.pageCount, 1);
      sheet.pageSetup!.marginRightIn -= 1 / 72;
      final wider = PdfFile.open(OfficePrint.workbook(book));
      expect(
        wider.displayList(0).ops.whereType<PdfDrawImage>().first.width,
        closeTo(56, .01),
      );

      book.styles = SmlStyleSheet.parse('''
<styleSheet xmlns="$_x">
  <fonts count="1"><font><sz val="10"/><name val="Arial"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
      sheet
        ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(12.8)
        ..cellA1('A1').fontSize = 10;
      pageSetup
        ..orientation = SmlPageOrientation.landscape
        ..fitToHeight = 10
        ..footerMarginIn += 0.6 / 72;
      final landscape = PdfFile.open(OfficePrint.workbook(book));
      final landscapePage = landscape.pageAt(0);
      final ops = landscape.displayList(0).ops;
      final scale = ops.whereType<PdfDrawText>().first.size / 10;
      final scaledFooter = ops.whereType<PdfDrawImage>().last;
      final printerBottom =
          ((landscapePage.height / scale).ceil() -
              (pageSetup.footerMarginIn * 72 / scale).floor()) *
          scale;
      expect(scale, lessThan(1));
      expect(scaledFooter.height, closeTo(30 * scale, .001));
      expect(
        scaledFooter.y + scaledFooter.height,
        closeTo(printerBottom, .001),
      );
    });

    test('text without a section code is centered', () {
      final SmlWorkbook book = SheetDeserializer().read(
        _package(
          '',
          drawing: '<headerFooter><oddHeader>Budget</oddHeader></headerFooter>',
        ),
      );
      expect(book.sheets.first.headerFooter!.headerCenter, 'Budget');
    });
  });

  group('cell import', () {
    test(
      'inlineStr cells keep their text, rich runs joined, phonetics off',
      () {
        final SmlWorkbook book = _open(
          '<row r="1">'
          '<c r="A1" t="inlineStr"><is><t>Region</t></is></c>'
          '<c r="B1" t="inlineStr"><is><r><t>Gross </t></r><r><rPr><b/></rPr>'
          '<t>margin</t></r><rPh sb="0" eb="1"><t>X</t></rPh></is></c>'
          '</row>',
        );
        expect(_cell(book, 'A1').type, SmlCellType.string);
        expect(_cell(book, 'A1').asString, 'Region');
        expect(_cell(book, 'B1').asString, 'Gross margin');
        final saved = SheetDeserializer().readBytes(
          SheetSerializer().writeBytes(book),
        );
        final cell = _cell(saved, 'B1');
        expect(cell.asString, 'Gross margin');
        expect(cell.richString?.runs.last.bold, isTrue);
        expect(
          saved.package?.getPart('/xl/sharedStrings.xml')?.readText(),
          contains('rPh'),
        );
      },
    );

    test('shared text retains separate run styles and native indices', () {
      final package = _package(
        '<row r="1"><c r="A1" t="s"><v>0</v></c>'
        '<c r="B1" t="s"><v>1</v></c><c r="C1" t="s"><v>2</v></c></row>',
      );
      package.createPart(
        '/xl/sharedStrings.xml',
        OfficeContentTypes.sheetSharedStrings,
        utf8.encode(
          '<sst xmlns="${OfficeNamespaces.x}"><si><t>Same</t></si>'
          '<si><r><rPr><b/><sz val="8"/><u/></rPr><t>Same</t></r></si>'
          '<si><t>After</t></si></sst>',
        ),
      );
      final book = SheetDeserializer().read(package);
      expect(_cell(book, 'A1').richString, isNull);
      expect(_cell(book, 'B1').richString?.runs.single.size, 8);
      expect(_cell(book, 'C1').asString, 'After');

      SmlWorkbook resave(SmlWorkbook value) =>
          SheetDeserializer().readBytes(SheetSerializer().writeBytes(value));
      final saved = resave(book);
      expect(_cell(saved, 'A1').asString, 'Same');
      expect(_cell(saved, 'A1').richString, isNull);
      expect(_cell(saved, 'B1').richString?.runs.single.underline, 'single');
      expect(_cell(saved, 'C1').asString, 'After');
      _cell(saved, 'B1').value = 'Edited';
      final edited = resave(saved);
      expect(_cell(edited, 'B1').asString, 'Edited');
      expect(_cell(edited, 'B1').richString, isNull);
    });

    test('shared formulas expand from the master to every follower', () {
      final SmlWorkbook book = _open(
        '<row r="1"><c r="A1"><v>1</v></c><c r="B1"><v>1</v></c>'
        '<c r="C1"><f t="shared" ref="C1:C4" si="0">A1*B1+1</f><v>2</v></c>'
        '</row>'
        '<row r="2"><c r="A2"><v>3</v></c><c r="B2"><v>3</v></c>'
        '<c r="C2"><f t="shared" si="0"/><v>10</v></c></row>'
        '<row r="3"><c r="A3"><v>5</v></c><c r="B3"><v>5</v></c>'
        '<c r="C3"><f t="shared" si="0"/><v>26</v></c></row>'
        '<row r="4"><c r="A4"><v>6</v></c><c r="B4"><v>7</v></c>'
        '<c r="C4"><f t="shared" si="0"/><v>43</v></c></row>',
      );
      expect(_cell(book, 'C2').formula, 'A2*B2+1');
      expect(_cell(book, 'C4').formula, 'A4*B4+1');
      FormulaEvaluator.recalculate(book);
      expect(
        <Object?>[
          for (final String a1 in <String>['C1', 'C2', 'C3', 'C4'])
            _cell(book, a1).value,
        ],
        <Object?>[2, 10, 26, 43],
      );
    });

    test('retains shared formulas across save and isolates formula edits', () {
      final book = _open(
        '<row r="1"><c r="A1"><v>3</v></c>'
        '<c r="B1"><f t="shared" ref="B1:B4" si="3">A1*2</f><v>6</v></c></row>'
        '<row r="2"><c r="B2"><f t="shared" si="3"/><v>0</v></c></row>'
        '<row r="3"><c r="B3"><f>10+1</f><v>11</v></c></row>'
        '<row r="4"><c r="B4"><f t="shared" si="3"/><v>0</v></c></row>',
      );
      final writer = SheetSerializer();
      const uri = '/xl/worksheets/sheet1.xml';

      Map<String, XmlElement?> formulas(OpcPackage package) {
        final sheet = XmlDocument.parse(package.getPart(uri)!.readText()).root!;
        return {
          for (final row in sheet.firstChild('sheetData')!.childElements)
            for (final cell in row.childElements)
              cell.getAttribute('r')!: cell.firstChild('f'),
        };
      }

      final retained = formulas(writer.write(book));
      expect(retained['B1']!.getAttribute('ref'), 'B1:B4');
      expect(retained['B1']!.getAttribute('si'), '3');
      expect(retained['B2']!.getAttribute('si'), '3');
      expect(retained['B2']!.text, isEmpty);
      expect(retained['B3']!.getAttribute('si'), isNull);
      expect(retained['B4']!.getAttribute('si'), '3');

      _cell(book, 'B2').formula = '7+1';
      final edited = writer.write(book, recalculate: true);
      final saved = formulas(edited);
      expect(saved['B2']!.getAttribute('si'), isNull);
      expect(saved['B4']!.getAttribute('si'), '3');
      final reopened = SheetDeserializer().read(edited);
      expect(_cell(reopened, 'B2').value, 8);
      expect(_cell(reopened, 'B4').formula, 'A4*2');

      _cell(book, 'B1').formula = 'A1*3';
      final anchored = formulas(writer.write(book));
      expect(anchored['B1']!.getAttribute('si'), isNull);
      expect(anchored['B4']!.getAttribute('si'), isNull);
      expect(anchored['B4']!.text, 'A4*2');
    });

    test('a follower without its master keeps the cached value', () {
      final SmlWorkbook book = _open(
        '<row r="2"><c r="C2"><f t="shared" si="7"/><v>12</v></c></row>',
      );
      expect(_cell(book, 'C2').formula, isNull);
      FormulaEvaluator.recalculate(book);
      expect(_cell(book, 'C2').asNumber, 12);
    });

    test('recalc skips empty formulas and keeps cached values it cannot '
        'compute', () {
      final SmlWorkbook book = _open(
        '<row r="1"><c r="A1"><f></f><v>5</v></c>'
        '<c r="B1"><f>NOSUCHFUNCTION(1)</f><v>42</v></c>'
        '<c r="C1" t="str"><f>_xlfn.CONCAT("Item ","A")</f><v>stale</v></c>'
        '</row>',
      );
      FormulaEvaluator.recalculate(book);
      expect(_cell(book, 'A1').asNumber, 5);
      expect(_cell(book, 'B1').asNumber, 42);
      expect(_cell(book, 'C1').asString, 'Item A');
      expect(_cell(book, 'C1').formula, '_xlfn.CONCAT("Item ","A")');
    });
  });

  group('FormulaRefShift', () {
    test(
      'moves only the relative axis of whole-row and whole-column ranges',
      () {
        expect(
          FormulaRefShift.shift(r"SUM('Data'!$A:B,2:$4)", rows: 1, columns: 2),
          r"SUM('Data'!$A:D,3:$4)",
        );
        expect(
          FormulaRefShift.shift('SUM(A:A,1:1)', rows: -1, columns: -1),
          'SUM(#REF!,#REF!)',
        );
        final references = FormulaRefScanner.scan('=SUM(E:E,3:3)');
        expect(references.map((span) => span.lexeme), ['E:E', '3:3']);
        expect(references.first.range.maxRow, SmlWorksheet.excelRowCount - 1);
        expect(references.last.range.maxCol, SmlWorksheet.excelColumnCount - 1);
      },
    );
    test('moves relative parts and keeps absolute ones', () {
      expect(
        FormulaRefShift.shift(r'SUM(A1:B2)+$C$1+C$1+$D2', rows: 2, columns: 1),
        r'SUM(B3:C4)+$C$1+D$1+$D4',
      );
    });

    test('leaves function names and strings alone, #REF! off the grid', () {
      expect(
        FormulaRefShift.shift('LOG10(A2)&"A1"', rows: 1),
        'LOG10(A3)&"A1"',
      );
      expect(FormulaRefShift.shift('A1+1', rows: -1), '#REF!+1');
    });
  });

  group('charts without a value cache', () {
    const String data =
        '<row r="1"><c r="A1" t="inlineStr"><is><t>North</t></is></c>'
        '<c r="B1"><v>10</v></c></row>'
        '<row r="2"><c r="A2" t="inlineStr"><is><t>South</t></is></c>'
        '<c r="B2"><f>B1*2</f></c></row>'
        '<row r="3"><c r="A3"><v>2026</v></c><c r="B3"><v>5</v></c></row>';

    test('points come from the c:val range with c:cat labels', () {
      final SmlWorkbook book = _openChart(data, cat: r'Sheet1!$A$1:$A$3');
      final SmlDrawing drawing = book.sheets.first.drawings.single;
      expect(drawing.sourceFromA1, 'B1');
      expect(drawing.sourceToA1, 'B3');
      expect(drawing.labelsFromA1, 'A1');
      final List<ChartPoint> points = drawing.visual.points;
      expect(
        <String>[for (final ChartPoint p in points) p.label],
        <String>['North', 'South', '2026'],
      );
      expect(
        <double>[for (final ChartPoint p in points) p.value],
        <double>[10, 20, 5],
      );
    });

    test('quoted sheet names resolve; a missing sheet leaves points as-is', () {
      final SmlWorkbook book = _openChart(
        data,
        cat: r"'Sheet1'!$A$1:$A$3",
        val: r"'Sheet1'!$B$1:$B$3",
      );
      expect(book.sheets.first.drawings.single.visual.points, hasLength(3));

      final SmlWorkbook missing = _openChart(
        data,
        cat: r'Other!$A$1:$A$3',
        val: r'Other!$B$1:$B$3',
      );
      expect(missing.sheets.first.drawings.single.visual.points, isEmpty);
    });
  });
}
