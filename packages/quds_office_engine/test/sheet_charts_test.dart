import 'dart:io';
import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  SmlWorkbook book([List<List<Object?>>? rows]) {
    final sheet = SmlWorksheet(name: 'My Data', sheetId: 1);
    for (final (row, values)
        in (rows ??
                [
                  ['City', 2024, 2025],
                  ['Bonn', 3, 5],
                  ['Cairo', 7, 4],
                  ['Rome', 2, 9],
                ])
            .indexed) {
      for (final (col, value) in values.indexed) {
        if (value == null) continue;
        sheet.cell(SmlCellRef(col, row))
          ..value = value is num ? value.toDouble() : value
          ..type = value is num ? SmlCellType.number : SmlCellType.string;
      }
    }
    return SmlWorkbook(sheets: [sheet]);
  }

  SmlDrawing insert(
    SmlWorkbook book, {
    SheetChartShape shape = SheetChartShape.columns,
    String range = 'A1:C4',
    String? title,
  }) => SheetCharts.insert(
    book,
    book.firstSheet,
    SmlRange.parse(range),
    shape: shape,
    rowsToo: true,
    title: title,
    col: 5,
    row: 1,
  );

  /// Those with one column for each series. Bubbles have two.
  final everyShape = [
    for (final shape in SheetChartShape.values)
      if (shape != SheetChartShape.bubbles) shape,
  ];

  /// The fewest series, from two on, that a chart of [shape] can have.
  int fewest(SheetChartShape shape) =>
      Iterable<int>.generate(9, (i) => i + 2).firstWhere(shape.suits);

  SmlWorkbook reopened(SmlWorkbook book) =>
      SheetDeserializer().readBytes(SheetSerializer().writeBytes(book));

  String partOf(SmlWorkbook book, [int sheet = 0]) => book.package!
      .getPart(book.sheets[sheet].drawings.first.sourceChartPartUri!)!
      .readText();

  List<List<double>> values(SmlDrawing drawing) => [
    for (final series in drawing.visual.importedBarChart!.series)
      [for (final point in series.points) point.value],
  ];

  test('columns show every series, with years as names', () {
    final data = book();
    final chart = insert(data).visual.importedBarChart!;
    expect(chart.series.map((series) => series.name), ['2024', '2025']);
    expect(chart.categories, ['Bonn', 'Cairo', 'Rome']);
    final again = reopened(data).firstSheet.drawings.single;
    expect(values(again), [
      [3, 7, 2],
      [5, 4, 9],
    ]);
  });

  test('wide ranges are read by rows', () {
    final data = book([
      [null, 'Mon', 'Tue', 'Wed', 'Thu'],
      ['In', 1, 2, 3, 4],
      ['Out', 4, 3, 2, 1],
    ]);
    final chart = insert(data, range: 'A1:E3').visual.importedBarChart!;
    expect(chart.series.map((series) => series.name), ['In', 'Out']);
    expect(chart.categories, ['Mon', 'Tue', 'Wed', 'Thu']);
  });

  test('numbers alone are series and no labels', () {
    final data = book([
      [3, 5],
      [8, 4],
      [1, 9],
    ]);
    final chart = insert(data, range: 'A1:B3').visual.importedBarChart!;
    expect(chart.series, hasLength(2));
    expect(chart.series.first.points, hasLength(3));
  });

  test('all series follow their cells', () {
    final data = book();
    final drawing = insert(data);
    data.firstSheet.cellA1('C4').value = 20.0;
    SheetChartData.refreshWorkbook(data);
    expect(values(drawing).last, [5, 4, 20]);
    expect(values(reopened(data).firstSheet.drawings.single).last, [5, 4, 20]);
  });

  test('a changed chart keeps its series and what else it has', () {
    final data = book();
    final drawing = insert(data);
    final part = data.package!.getPart(drawing.sourceChartPartUri!)!;
    part.writeText(
      part.readText().replaceFirst(
        '<c:invertIfNegative val="0"/>',
        '<c:invertIfNegative val="1"/>',
      ),
    );
    final display = drawing.visual.chart;
    drawing.visual.title = 'A & B';
    display
      ..showTitle = true
      ..showLegend = false
      ..showGridlines = false
      ..showDataLabels = true;
    expect(
      SheetDrawingIo.changeNativeChart(data, data.firstSheet, drawing),
      isTrue,
    );
    final next = reopened(data);
    final visual = next.firstSheet.drawings.single.visual;
    expect(visual.title, 'A & B');
    expect(visual.chart.showLegend, isFalse);
    expect(visual.chart.showGridlines, isFalse);
    expect(visual.chart.showDataLabels, isTrue);
    expect(visual.importedBarChart!.series, hasLength(2));
    expect(partOf(next), contains('invertIfNegative val="1"'));
    expect(partOf(next), isNot(contains('majorGridlines')));
  });

  test('charts keep all series when their kind changes, and in between', () {
    final data = book();
    final drawing = insert(data);
    for (final kind in [
      OfficeVisualKind.chartPie,
      OfficeVisualKind.chartLine,
      OfficeVisualKind.chartBar,
    ]) {
      drawing.visual.kind = kind;
      expect(
        SheetDrawingIo.changeNativeChart(data, data.firstSheet, drawing),
        isTrue,
      );
      expect(drawing.visual.kind, kind);
      expect('<c:ser>'.allMatches(partOf(data)), hasLength(2));
    }
    expect(values(drawing).last, [5, 4, 9]);
    expect(partOf(data), contains("<c:f>'My Data'!\$C\$2:\$C\$4</c:f>"));
  });

  test('changes that were made without the editor are saved whole too', () {
    final data = book();
    insert(data).visual.kind = OfficeVisualKind.chartBar;
    final next = reopened(data).firstSheet.drawings.single;
    expect(next.visual.kind, OfficeVisualKind.chartBar);
    expect(values(next), hasLength(2));
  });

  test('a changed chart can be put back', () {
    final data = book();
    final drawing = insert(data);
    final (before, visual) = (partOf(data), drawing.visual.copy());
    final source = SheetCharts.source(data, drawing);
    drawing.visual.kind = OfficeVisualKind.chartLine;
    SheetDrawingIo.changeNativeChart(data, data.firstSheet, drawing);
    expect(partOf(data), isNot(before));
    drawing.visual.restoreFrom(visual);
    SheetCharts.restore(data, drawing, source);
    expect(partOf(data), before);
    expect(values(drawing), hasLength(2));
  });

  test('stacks reach the sum, and shares the whole', () {
    for (final (shape, top) in [
      (SheetChartShape.stackedColumns, 11.0),
      (SheetChartShape.shareColumns, 1.0),
    ]) {
      final chart = insert(book(), shape: shape).visual.importedBarChart!;
      final ends = chart.spans().map((span) => span.to);
      expect(ends.reduce((a, b) => a > b ? a : b), closeTo(top, 1e-9));
      expect(chart.axisTicks.last, greaterThanOrEqualTo(top));
    }
  });

  test('stacked areas lie on what is below them, also below zero', () {
    final chart = insert(
      book([
        ['City', 'a', 'b'],
        ['Bonn', 3, 5],
        ['Cairo', 7, -9],
      ]),
      shape: SheetChartShape.stackedAreas,
      range: 'A1:C3',
    ).visual.importedBarChart!;
    expect(chart.spans().map((span) => span.to), [3, 7, 8, -2]);
    expect(chart.axisTicks.first, lessThanOrEqualTo(-2));
  });

  test('areas, rings and columns with lines are drawn as such', () {
    OfficeBarLayout layout(OfficeVisual visual) =>
        OfficeBarLayout(visual, 400, 300);
    final area = insert(book(), shape: SheetChartShape.stackedAreas).visual;
    expect(area.importedBarChart!.areas, isTrue);
    expect(layout(area).areas, hasLength(2));
    expect(
      insert(book(), shape: SheetChartShape.ring).visual.chart.ring,
      isTrue,
    );

    final data = book();
    final both = SheetDrawingIo.addNativeChart(
      data,
      data.firstSheet,
      DrawingmlCharts.linked(
        kind: ChartKind.bar,
        title: '',
        looks: const [
          LinkedSeriesLook(),
          LinkedSeriesLook(line: true, secondary: true),
        ],
        categoriesRef: "'My Data'!\$A\$2:\$A\$4",
        categories: const ['Bonn', 'Cairo', 'Rome'],
        series: const [
          (
            name: 'a',
            nameRef: null,
            valuesRef: "'My Data'!\$B\$2:\$B\$4",
            values: [3, 7, 2],
          ),
          (
            name: 'b',
            nameRef: null,
            valuesRef: "'My Data'!\$C\$2:\$C\$4",
            values: [5, 4, 9],
          ),
        ],
      ),
      name: '',
      col: 5,
      row: 1,
    ).visual;
    expect(both.importedBarChart!.linesOnSecondAxis, isTrue);
    expect(layout(both).lines.single.points, hasLength(3));
  });

  test('every shape is saved, read and made of every other one', () {
    for (final from in everyShape) {
      if (!from.suits(2)) continue;
      final data = book();
      final drawing = insert(data, shape: from);
      expect(SheetChartShape.of(drawing.visual), from);
      final read = reopened(data).firstSheet.drawings.single.visual;
      expect(SheetChartShape.of(read), from, reason: '$from read');
      for (final to in everyShape) {
        if (!to.suits(2)) {
          expect(to.suitsVisual(drawing.visual), isFalse);
          continue;
        }
        SheetDrawingIo.changeNativeChart(
          data,
          data.firstSheet,
          drawing,
          shape: to,
        );
        expect(SheetChartShape.of(drawing.visual), to, reason: '$from $to');
        expect('<c:ser>'.allMatches(partOf(data)), hasLength(2));
        expect(partOf(data), contains("'My Data'!\$C\$2:\$C\$4"));
      }
    }
  });

  test('prices are lines from low to high, with boxes from first to last', () {
    for (final first in [true, false]) {
      final data = book([
        ['Day', if (first) 'Open', 'High', 'Low', 'Close'],
        [46027, if (first) 100, 110, 95, 105],
        [46034, if (first) 105, 112, 101, 103],
        [46041, if (first) 103, 108, 99, null],
      ]);
      final styles = data.styles = SmlStyleSheet();
      for (final row in [2, 3, 4]) {
        data.firstSheet.cellA1('A$row').styleIndex = styles.xfFor(
          numFmtCode: 'd mmm',
        );
      }
      final range = first ? 'A1:E4' : 'A1:D4';
      expect(
        () => insert(
          data,
          shape: SheetChartShape.prices,
          range: 'A1:${first ? 'C' : 'B'}4',
        ),
        throwsArgumentError,
      );
      final drawing = insert(data, shape: SheetChartShape.prices, range: range);
      for (final visual in [
        drawing.visual,
        reopened(data).firstSheet.drawings.single.visual,
        OdsSheetReader.readBytes(
          OdsSheetWriter.writeBytes(data),
        ).firstSheet.drawings.single.visual,
      ]) {
        expect(SheetChartShape.of(visual), SheetChartShape.prices);
        final chart = visual.importedBarChart!;
        expect(chart.series.map((series) => series.name), [
          if (first) 'Open',
          'High',
          'Low',
          'Close',
        ]);
        expect(chart.categories, ['5 Jan', '12 Jan', '19 Jan']);
        expect(chart.stock!.rising, first ? 'FFFFFF' : null);
        final layout = OfficeBarLayout(visual, 400, 300);
        final lines = layout.bars.where((bar) => bar.width == 1).toList();
        expect(lines, hasLength(3));
        // The first line goes from 95 to 110, and the second from 101 to 112.
        expect(lines[0].height / lines[1].height, closeTo(15 / 11, 1e-6));
        expect(lines[0].y, greaterThan(lines[1].y));
        final boxes = [
          for (final bar in layout.bars)
            if (bar.color == 'FFFFFF') bar,
        ];
        // The price rose on the first day only, and the last has no end.
        expect(boxes, hasLength(first ? 1 : 0));
        expect(layout.lines, isEmpty);
      }
      expect(partOf(data), contains('<c:auto val="0"/>'));
      expect(partOf(data), contains('<c:formatCode>d mmm</c:formatCode>'));

      SheetDrawingIo.changeNativeChart(
        data,
        data.firstSheet,
        drawing,
        shape: SheetChartShape.columns,
      );
      expect(drawing.visual.importedBarChart!.stock, isNull);
      expect(drawing.visual.importedBarChart!.categories, [
        '5 Jan',
        '12 Jan',
        '19 Jan',
      ]);
      expect(SheetChartShape.prices.suitsVisual(drawing.visual), isTrue);
    }
  });

  test('formats below a chart can have quotation marks', () {
    final data = book([
      ['Day', 'First', 'Second'],
      [46027, 3, 5],
      [46034, 4, 4],
    ]);
    final styles = data.styles = SmlStyleSheet();
    for (final row in [2, 3]) {
      data.firstSheet.cellA1('A$row').styleIndex = styles.xfFor(
        numFmtCode: 'd". <&> "mmm',
      );
    }
    final drawing = insert(data, range: 'A1:C3');
    for (final book in [data, reopened(data)]) {
      expect(
        book.firstSheet.drawings.single.visual.importedBarChart!.categories,
        ['5. <&> Jan', '12. <&> Jan'],
      );
    }
    // Points lie at their dates.
    SheetDrawingIo.changeNativeChart(
      data,
      data.firstSheet,
      drawing,
      shape: SheetChartShape.points,
    );
    expect(
      OfficeBarLayout(drawing.visual, 600, 300).labels.map((e) => e.text),
      contains('6. <&> Jan'),
    );
  });

  test('whole columns end with what is in use', () {
    for (final shape in everyShape) {
      final many = fewest(shape);
      final data = book([
        ['', 'First', 'Second', if (many > 2) 'Third', if (many > 3) 'Fourth'],
        ['A', 3, 5, if (many > 2) 4, if (many > 3) 4],
        ['B', 4, 4, if (many > 2) 4, if (many > 3) 4],
      ]);
      insert(data, shape: shape, range: 'A1:${'BCDE'[many - 1]}3');
      final part = data.package!.getPart(
        data.firstSheet.drawings.single.sourceChartPartUri!,
      )!;
      final original = part.readText();
      for (final whole in [true, false]) {
        part.writeText(
          original.replaceAllMapped(
            RegExp(r'\$([A-E])\$2:\$[A-E]\$3'),
            (match) => whole
                ? '\$${match[1]}:\$${match[1]}'
                : '\$${match[1]}\$2:\$${match[1]}\$1048576',
          ),
        );
        final read = reopened(data);
        final sheet = read.firstSheet;
        final visual = sheet.drawings.single.visual;
        final series = [
          ...?visual.importedBarChart?.series,
          ...?visual.importedLineChart?.series,
          ...?visual.importedRings,
        ];
        if (shape != SheetChartShape.pie) {
          expect(series, hasLength(many), reason: '$shape $whole');
          expect(series.first.points.last.value, 4, reason: '$shape $whole');
        }
        expect(visual.points.length, lessThan(4));
        // No cells are made only to look at them.
        expect(sheet.allCells.length, lessThan(100));
      }
    }
  });

  test('stacked lines lie on each other', () {
    final data = book([
      ['', 'First', 'Second'],
      ['A', 3, 5],
      ['B', 4, 4],
      ['C', 2, null],
      ['D', 2, 6],
      ['E', 1, 1],
    ]);
    final drawing = insert(
      data,
      shape: SheetChartShape.stackedLines,
      range: 'A1:C6',
    );
    for (final visual in [
      drawing.visual,
      reopened(data).firstSheet.drawings.single.visual,
      OdsSheetReader.readBytes(
        OdsSheetWriter.writeBytes(data),
      ).firstSheet.drawings.single.visual,
    ]) {
      expect(SheetChartShape.of(visual), SheetChartShape.stackedLines);
      final chart = visual.importedBarChart!;
      expect(chart.stacking, ChartStacking.stacked);
      expect(chart.axisTicks.last, 8);
      final layout = OfficeBarLayout(visual, 400, 300);
      expect(layout.lines, hasLength(3));
      final [first, second, _] = layout.lines;
      expect(first.points, hasLength(5));
      // The second line has a gap, and lies at 8 of 8 before it.
      expect(second.points, hasLength(2));
      expect(second.points.first.y, closeTo(second.points.last.y, 1e-6));
      expect(second.points.first.y, lessThan(first.points.first.y));
    }
    final part = data.package!.getPart(drawing.sourceChartPartUri!)!;
    part.writeText(
      part.readText().replaceFirst(
        '<c:grouping val="stacked"/>',
        '<c:grouping val="percentStacked"/>',
      ),
    );
    final chart = reopened(
      data,
    ).firstSheet.drawings.single.visual.importedBarChart!;
    expect(chart.stacking, ChartStacking.percent);
    expect(chart.axisTicks.last, 1);
  });

  test('lines over columns can be stacked and smooth', () {
    final data = book([
      ['', 'First', 'Second', 'Third'],
      ['A', 1, 5, 2],
      ['B', 1, 4, 1],
      ['C', 1, 6, 3],
    ]);
    final drawing = insert(
      data,
      shape: SheetChartShape.columnsWithLine,
      range: 'A1:D4',
    );
    final part = data.package!.getPart(drawing.sourceChartPartUri!)!;
    // The second column becomes a line, too.
    final document = XmlDocument.parse(part.readText());
    final plot = document.root!.firstChild('chart')!.firstChild('plotArea')!;
    final (bars, over) = (
      plot.firstChild('barChart')!,
      plot.firstChild('lineChart')!,
    );
    final moved = bars.childrenNamed('ser').last;
    bars.children.remove(moved);
    moved.parent = over;
    over.children.insert(
      over.children.indexOf(over.childrenNamed('ser').first),
      moved,
    );
    final standard = document.toXmlString();
    OfficeVisual read(String grouping, {bool smooth = false}) {
      var text = standard.replaceFirst(
        '<c:grouping val="standard"/>',
        '<c:grouping val="$grouping"/>',
      );
      text = text.replaceAll(RegExp(r'<c:smooth val="\d"/>'), '');
      if (!smooth) {
        final split = text.indexOf('<c:lineChart>');
        text =
            text.substring(0, split) +
            text
                .substring(split)
                .replaceAll('</c:ser>', '<c:smooth val="0"/></c:ser>');
      }
      part.writeText(text);
      return reopened(data).firstSheet.drawings.single.visual;
    }

    List<double> tops(OfficeVisual visual) => [
      for (final item in visual.importedLineChart!.placed)
        item.points.last.value,
    ];
    expect(tops(read('standard')), [6, 3]);
    final stacked = read('stacked');
    expect(tops(stacked), [6, 9]);
    expect(stacked.importedLineChart!.limits.max, 9);
    // The values themselves stay as they are in the cells.
    expect(stacked.importedLineChart!.series.last.points.last.value, 3);
    final plain = OfficeBarLayout(stacked, 400, 300).lines;
    expect(plain.map((line) => line.points.length), [3, 3]);
    expect(plain.last.points.last.y, lessThan(plain.first.points.last.y));
    final share = read('percentStacked');
    expect(tops(share).first, closeTo(6 / 9, 1e-9));
    expect(tops(share).last, 1);
    final curved = OfficeBarLayout(read('stacked', smooth: true), 400, 300);
    expect(curved.lines.first.points, hasLength(1 + 2 * 12));
    expect(curved.lines.first.points.last, plain.first.points.last);
  });

  test('categories without names are counted', () {
    final data = book([
      ['', 'First', 'Second'],
      ['A', 3, 5],
      ['B', 4, 4],
    ]);
    final drawing = insert(
      data,
      shape: SheetChartShape.columns,
      range: 'A1:C3',
    );
    final part = data.package!.getPart(drawing.sourceChartPartUri!)!;
    part.writeText(
      part.readText().replaceAll(
        RegExp('<c:cat>.*?</c:cat>', dotAll: true),
        '',
      ),
    );
    final visual = reopened(data).firstSheet.drawings.single.visual;
    expect(visual.importedBarChart!.categories, ['1', '2']);
  });

  test('a title in a cell is followed until it is changed', () {
    final data = book([
      ['Sales', 'First', 'Second'],
      ['A', 3, 5],
      ['B', 4, 4],
    ]);
    for (final shape in [
      SheetChartShape.columns,
      SheetChartShape.lines,
      SheetChartShape.pie,
    ]) {
      data.firstSheet.drawings.clear();
      data.firstSheet.cell(const SmlCellRef(0, 0)).value = 'Sales';
      final drawing = insert(
        data,
        shape: shape,
        range: 'A1:C3',
        title: 'Sales',
      );
      final part = data.package!.getPart(drawing.sourceChartPartUri!)!;
      part.writeText(
        part.readText().replaceFirst(
          RegExp('<c:title>.*?</c:title>', dotAll: true),
          '<c:title><c:tx><c:strRef><c:f>Sheet1!\$A\$1</c:f>'
                  '<c:strCache><c:ptCount val="1"/><c:pt idx="0"><c:v>Sales</c:v>'
                  '</c:pt></c:strCache></c:strRef></c:tx></c:title>'
              .replaceFirst('Sheet1', data.firstSheet.name),
        ),
      );
      final read = reopened(data);
      final sheet = read.firstSheet;
      final linked = sheet.drawings.single;
      String title() => SheetChartData.shown(read, sheet, linked).title;
      expect(title(), 'Sales', reason: '$shape');
      sheet.cell(const SmlCellRef(0, 0)).value = 'Orders';
      expect(title(), 'Orders', reason: '$shape');
      linked.visual.title = 'My own';
      expect(title(), 'My own', reason: '$shape');
    }
  });

  test('negative slices are as large as positive ones', () {
    final data = book([
      ['', 'First'],
      ['A', 3],
      ['B', -3],
      ['C', 6],
    ]);
    final drawing = insert(data, shape: SheetChartShape.pie, range: 'A1:B4');
    drawing.visual.chart
      ..showPercent = false
      ..showDataLabels = true;
    final slices = OfficePieLayout(drawing.visual, 300, 200).slices;
    expect(slices, hasLength(3));
    expect(slices[1].sweep, closeTo(slices[0].sweep, 1e-9));
    expect(slices[2].sweep, closeTo(2 * slices[0].sweep, 1e-9));
    expect(slices[1].label, '-3');
  });

  test('prices can be put over their volumes', () {
    for (final first in [true, false]) {
      final data = book([
        ['Day', 'Volume', if (first) 'Open', 'High', 'Low', 'Close'],
        ['Mon', 1200, if (first) 44, 55, 41, 50],
        ['Tue', 900, if (first) 50, 57, 44, 46],
        ['Wed', 1500, if (first) 46, 50, 41, 48],
      ]);
      const shape = SheetChartShape.pricesWithVolumes;
      expect(
        () => insert(data, shape: shape, range: 'A1:D4'),
        throwsArgumentError,
      );
      final drawing = insert(
        data,
        shape: shape,
        range: 'A1:${first ? 'F' : 'E'}4',
      );
      for (final visual in [
        drawing.visual,
        reopened(data).firstSheet.drawings.single.visual,
        OdsSheetReader.readBytes(
          OdsSheetWriter.writeBytes(data),
        ).firstSheet.drawings.single.visual,
      ]) {
        expect(SheetChartShape.of(visual), shape);
        expect(visual.importedBarChart!.series.single.name, 'Volume');
        final prices = visual.importedLineChart!;
        expect(prices.series.map((item) => item.name), [
          if (first) 'Open',
          'High',
          'Low',
          'Close',
        ]);
        expect(prices.stock!.rising, first ? isNotNull : isNull);
        expect(shape.suitsVisual(visual), isTrue);
        final texts = OfficeBarLayout(visual, 400, 300).labels;
        expect(texts.map((label) => label.text), contains('60'));
      }
      // Limits of the volumes do not become those of lines, or the other way
      // round.
      for (final next in [SheetChartShape.lines, shape]) {
        SheetDrawingIo.changeNativeChart(
          data,
          data.firstSheet,
          drawing,
          shape: next,
        );
        expect(SheetChartShape.of(drawing.visual), next);
      }
      expect(drawing.visual.importedLineChart!.stock, isNotNull);
    }
  });

  test('prices can lie in rows, too', () {
    final data = book([
      ['', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri'],
      ['High', 9, 8, 9, 7, 9],
      ['Low', 5, 4, 3, 5, 6],
      ['Close', 6, 7, 8, 6, 7],
    ]);
    final drawing = insert(data, shape: SheetChartShape.prices, range: 'A1:F4');
    final chart = drawing.visual.importedBarChart!;
    expect(chart.series.map((series) => series.name), ['High', 'Low', 'Close']);
    expect(chart.categories, ['Mon', 'Tue', 'Wed', 'Thu', 'Fri']);
  });

  test('points lie at their numbers, and years do not begin at zero', () {
    final data = book([
      ['Year', 'a', 'b'],
      [2019, 3, 5],
      [2020, 7, 4],
      [2025, 6, -1],
    ]);
    final drawing = insert(data, shape: SheetChartShape.points);
    OfficeBarLayout layout() => OfficeBarLayout(drawing.visual, 400, 300);
    final chart = drawing.visual.importedBarChart!;
    expect(chart.series.map((series) => series.name), ['a', 'b']);
    expect(chart.scatter!.ticks.first, 2018);
    expect(chart.scatter!.ticks.last, 2026);
    expect(chart.axisTicks.first, lessThanOrEqualTo(-1));
    final dots = layout().dots;
    expect(dots, hasLength(6));
    expect(layout().lines, isEmpty);
    expect((dots[2].x - dots[1].x) / (dots[1].x - dots[0].x), closeTo(5, 1e-6));
    data.firstSheet.cellA1('A4').value = 2021.0;
    SheetChartData.refreshWorkbook(data);
    final moved = layout().dots;
    expect(
      (moved[2].x - moved[1].x) / (moved[1].x - moved[0].x),
      closeTo(1, 1e-6),
    );
    SheetDrawingIo.changeNativeChart(
      data,
      data.firstSheet,
      drawing,
      shape: SheetChartShape.joinedPoints,
    );
    expect(layout().lines, hasLength(2));
  });

  test('rings lie around each other and follow their cells', () {
    final data = book();
    final drawing = insert(data, shape: SheetChartShape.ring);
    drawing.visual.chart.showDataLabels = true;
    OfficePieLayout layout() => OfficePieLayout(drawing.visual, 400, 300);
    final before = layout();
    expect(before.slices, hasLength(6));
    // The last series is the outer ring, and drawn first.
    expect(before.slices.map((slice) => slice.point.value), [5, 4, 9, 3, 7, 2]);
    expect(before.slices.first.radius, before.radius);
    expect(before.slices.last.radius, closeTo(before.radius * .75, 1e-6));
    expect(before.dataLabels.map((label) => label.text), [
      ...['5', '4', '9', '3', '7', '2'],
    ]);
    expect(before.legend, hasLength(3));
    data.firstSheet.cellA1('C2').value = 6.0;
    SheetChartData.refreshWorkbook(data);
    expect(layout().slices.first.point.value, 6);
    final read = reopened(data).firstSheet.drawings.single.visual;
    expect(read.importedRings!.map((ring) => ring.name), ['2024', '2025']);
    expect(read.importedRings!.last.points.first.value, 6);
    expect(read.copy().importedRings, hasLength(2));
    SheetDrawingIo.changeNativeChart(
      data,
      data.firstSheet,
      drawing,
      shape: SheetChartShape.pie,
    );
    expect(drawing.visual.importedRings, isNull);
    expect(layout().slices, hasLength(3));
  });

  test('a radar chart has its categories around a middle', () {
    final data = book([
      ['Subject', 'Anna', 'Ben'],
      ['North', 8, 4],
      ['East', 6, 5],
      ['South', 4, null],
      ['West', 2, 8],
    ]);
    final drawing = insert(data, shape: SheetChartShape.radar, range: 'A1:C5');
    OfficeBarLayout layout([SmlDrawing? of]) =>
        OfficeBarLayout((of ?? drawing).visual, 400, 300);
    expect(SheetChartShape.of(drawing.visual), SheetChartShape.radar);
    final before = layout();
    expect(before.bars, hasLength(2), reason: 'only the legend');
    expect(before.dots, hasLength(7));
    // North, east, south and west lie where they do on a map.
    final [north, east, south, west] = before.dots.take(4).toList();
    final (x, y) = (north.x, east.y);
    expect(north.y, lessThan(y));
    expect(east.x, greaterThan(x));
    expect(south.y, greaterThan(y));
    expect(west.x, lessThan(x));
    expect(south.x, closeTo(x, 1e-6));
    expect(west.y, closeTo(y, 1e-6));
    expect((y - north.y) / (x - west.x), closeTo(4, 1e-6));
    // The first line is closed, and the second one open where a mark is
    // missing.
    final [whole, open] = before.lines;
    expect(whole.points, hasLength(5));
    expect(whole.points.first, whole.points.last);
    expect(open.points, hasLength(3));
    final labels = {for (final label in before.labels) label.text: label};
    expect(labels['North']!.y, lessThan(north.y));
    expect(labels['East']!.x, greaterThan(east.x));
    expect(labels['East']!.alignment, 0);
    expect(labels['West']!.alignment, 1);
    expect(labels, contains('0'));

    data.firstSheet.cellA1('B2').value = 4.0;
    SheetChartData.refreshWorkbook(data);
    final again = reopened(data).firstSheet.drawings.single;
    for (final changed in [layout(), layout(again)]) {
      expect(changed.dots.first.y, closeTo(2 * y - changed.dots[2].y, 1e-6));
    }
    expect(SheetChartShape.of(again.visual.copy()), SheetChartShape.radar);

    expect(
      SheetDrawingIo.changeNativeChart(
        data,
        data.firstSheet,
        drawing,
        shape: SheetChartShape.filledRadar,
      ),
      isTrue,
    );
    expect(partOf(data), contains('<c:radarStyle val="filled"/>'));
    expect(layout().areas.map((area) => area.points.length), [4, 4]);
    expect(layout().lines, isEmpty);
    expect(layout().dots, isEmpty);
    final filled = reopened(data).firstSheet.drawings.single.visual;
    expect(SheetChartShape.of(filled), SheetChartShape.filledRadar);

    SheetDrawingIo.changeNativeChart(
      data,
      data.firstSheet,
      drawing,
      shape: SheetChartShape.columns,
    );
    expect(drawing.visual.importedBarChart!.radar, isNull);
    expect(layout().bars, hasLength(7 + 2));
  });

  test('charts take in new numbers and leave out cleared cells', () {
    for (final shape in everyShape) {
      if (shape == SheetChartShape.pie || !shape.suits(2)) continue;
      final data = book([
        ['', 'First', 'Second'],
        [1, 3, 5],
        [2, null, 4],
        [3, 2, null],
        [4, 6, 9],
      ]);
      final sheet = data.firstSheet;
      final drawing = insert(data, shape: shape, range: 'A1:C5');
      List<List<(int, double)>> points(SmlDrawing drawing) {
        final visual = drawing.visual;
        return [
          for (final series in [
            ...?visual.importedBarChart?.series,
            ...?visual.importedLineChart?.series,
            ...?visual.importedRings,
          ])
            [
              for (final point in series.points)
                (point.x!.toInt(), point.value),
            ],
        ];
      }

      List<List<(int, double)>> after(void Function() change) {
        change();
        SheetChartData.refreshWorkbook(data);
        final now = points(drawing);
        expect(OfficePdfExport.workbook(data), isNotEmpty);
        expect(
          points(reopened(data).firstSheet.drawings.single),
          now,
          reason: '$shape',
        );
        // What the file says is the same, for programs that do not calculate.
        final plot = XmlDocument.parse(
          partOf(data),
        ).root!.firstChild('chart')!.firstChild('plotArea')!;
        expect(
          [
            for (final group in plot.childElements)
              for (final item in group.childrenNamed('ser'))
                [
                  for (final point
                      in (item.firstChild('val') ?? item.firstChild('yVal'))!
                          .firstChild('numRef')!
                          .firstChild('numCache')!
                          .childrenNamed('pt'))
                    (
                      int.parse(point.getAttribute('idx')!),
                      double.parse(point.firstChild('v')!.text),
                    ),
                ],
          ],
          now,
          reason: '$shape',
        );
        return now;
      }

      expect(points(drawing), [
        [(0, 3), (2, 2), (3, 6)],
        [(0, 5), (1, 4), (3, 9)],
      ], reason: '$shape');
      expect(
        after(() {
          sheet.cellA1('B3')
            ..value = 7.0
            ..type = SmlCellType.number;
          sheet.cellA1('C4').formula = 'B4*4';
          sheet.cellA1('C2').value = null;
        }),
        [
          [(0, 3), (1, 7), (2, 2), (3, 6)],
          [(1, 4), (2, 8), (3, 9)],
        ],
        reason: '$shape',
      );
      expect(
        after(() {
          for (var row = 2; row < 6; row++) {
            sheet.cellA1('C$row')
              ..value = null
              ..formula = null;
          }
          sheet.cellA1('B2').value = null;
        }),
        [
          [(1, 7), (2, 2), (3, 6)],
          <(int, double)>[],
        ],
        reason: '$shape',
      );
    }
  });

  test('hidden and filtered rows have no place in a chart', () {
    for (final shape in everyShape) {
      if (!shape.suits(2)) continue;
      final data = book([
        ['City', 'First', 'Second'],
        ['A', 3, 5],
        ['B', 4, 4],
        ['C', 2, 1],
        ['D', 6, 8],
      ]);
      final sheet = data.firstSheet;
      final drawing = insert(data, shape: shape, range: 'A1:C5');
      List<Object> seen([SmlWorkbook? of]) {
        final tab = (of ?? data).firstSheet;
        final visual = SheetChartData.shown(
          of ?? data,
          tab,
          tab.drawings.single,
        );
        final labels = (visual.importedLineChart ?? visual.importedBarChart);
        return [
          for (final series in [
            ...?visual.importedBarChart?.series,
            ...?visual.importedLineChart?.series,
            ...?visual.importedRings,
          ])
            [for (final point in series.points) (point.x!, point.value)],
          visual.points.map((point) => point.value).toList(),
          if (shape == SheetChartShape.pie || shape == SheetChartShape.ring)
            visual.points.map((point) => point.label).join()
          else if (labels case final OfficeLineChart chart)
            chart.categories.join()
          else if (labels case final OfficeBarChart chart
              when chart.scatter == null)
            chart.categories.join(),
        ];
      }

      final points = shape.kind == ChartKind.scatter;
      expect(
        identical(SheetChartData.shown(data, sheet, drawing), drawing.visual),
        isTrue,
      );
      final all = seen();
      sheet.hiddenRows.add(2);
      expect(seen(), [
        if (shape != SheetChartShape.pie) ...[
          [(0.0, 3.0), (1.0, 2.0), (2.0, 6.0)],
          [(0.0, 5.0), (1.0, 1.0), (2.0, 8.0)],
        ],
        [
          if (!points) ...[3.0, 2.0, 6.0],
        ],
        if (!points) 'ACD',
      ], reason: '$shape');
      expect(OfficePdfExport.workbook(data), isNotEmpty);
      sheet
        ..hiddenRows.clear()
        ..autoFilter = SmlAutoFilter(range: SmlRange.parse('A1:C5'));
      sheet.autoFilter!.hideValues(sheet, 0, {'A', 'C'});
      expect(seen(), [
        if (shape != SheetChartShape.pie) ...[
          [(0.0, 4.0), (1.0, 6.0)],
          [(0.0, 4.0), (1.0, 8.0)],
        ],
        [
          if (!points) ...[4.0, 6.0],
        ],
        if (!points) 'BD',
      ], reason: '$shape');
      // The saved file still has all of the numbers.
      final again = reopened(data);
      again.firstSheet
        ..autoFilter = null
        ..hiddenRows.clear();
      expect(seen(again), all, reason: '$shape');

      drawing.visual.chart.showHidden = true;
      expect(seen(), all, reason: '$shape');
    }
  });

  test('dates and prices below a chart look like in their cells', () {
    for (final shape in everyShape) {
      if (shape.kind == ChartKind.scatter || !shape.suits(2)) continue;
      final data = book([
        ['Day', 'First', 'Second'],
        [46027, 3, 5],
        [46034, 4, 4],
      ]);
      final sheet = data.firstSheet;
      final styles = data.styles = SmlStyleSheet();
      final day = styles.xfFor(numFmtCode: 'd mmm yyyy');
      final price = styles.xfFor(numFmtCode: '0.00');
      for (final row in [2, 3]) {
        sheet.cellA1('A$row').styleIndex = day;
      }
      final drawing = insert(data, shape: shape, range: 'A1:C3');
      List<String> labels(SmlWorkbook book) {
        final visual = book.firstSheet.drawings.single.visual;
        return visual.importedLineChart?.categories ??
            visual.importedBarChart?.categories ??
            [for (final point in visual.points) point.label];
      }

      expect(labels(data), ['5 Jan 2026', '12 Jan 2026'], reason: '$shape');
      expect(labels(reopened(data)), labels(data), reason: '$shape');
      sheet.cellA1('A2')
        ..value = 2.5
        ..styleIndex = price;
      SheetChartData.refreshWorkbook(data);
      expect(labels(data), ['2.50', '12 Jan 2026'], reason: '$shape');

      // An axis can have a format of its own.
      if (shape.kind == ChartKind.pie || shape.kind == ChartKind.donut) {
        continue;
      }
      final part = data.package!.getPart(drawing.sourceChartPartUri!)!;
      part.writeText(
        part.readText().replaceFirst(
          RegExp('formatCode="[^"]*" sourceLinked="1"'),
          'formatCode="yyyy" sourceLinked="0"',
        ),
      );
      expect(labels(reopened(data)).last, '2026', reason: '$shape');
    }
  });

  test('dates over the numbers are labels or names, and no numbers', () {
    for (final wide in [true, false]) {
      final data = book([
        ['', 46023, 46054, 46082, if (wide) 46113],
        ['Bonn', 3, 5, 7, if (wide) 9],
        ['Cairo', 4, 4, 2, if (wide) 1],
        if (!wide) ...[
          ['Rome', 1, 2, 3],
          ['Oslo', 6, 2, 3],
          ['Lima', 6, 2, 3],
        ],
      ]);
      final styles = data.styles = SmlStyleSheet();
      final month = styles.xfFor(numFmtCode: 'mmm yyyy');
      for (final column in ['B', 'C', 'D', if (wide) 'E']) {
        data.firstSheet.cellA1('${column}1').styleIndex = month;
      }
      final chart = insert(
        data,
        range: wide ? 'A1:E3' : 'A1:D6',
      ).visual.importedBarChart!;
      final months = ['Jan 2026', 'Feb 2026', 'Mar 2026', if (wide) 'Apr 2026'];
      final names = chart.series.map((series) => series.name);
      expect(wide ? chart.categories : names, months);
      expect(wide ? names : chart.categories, contains('Cairo'));
    }
  });

  test('names follow their cells, and hidden columns have no series', () {
    for (final shape in everyShape) {
      final many = fewest(shape);
      final data = book([
        ['', 'First', 'Second', if (many > 2) 'Third', if (many > 3) 'Fourth'],
        ['A', 3, 5, if (many > 2) 4, if (many > 3) 4],
        ['B', 4, 4, if (many > 2) 4, if (many > 3) 4],
        ['C', 2, 1, if (many > 2) 1, if (many > 3) 2],
      ]);
      final sheet = data.firstSheet;
      final range = 'A1:${'BCDE'[many - 1]}4';
      final drawing = insert(data, shape: shape, range: range);
      List<String> names(OfficeVisual visual) => [
        for (final series in [
          ...?visual.importedBarChart?.series,
          ...?visual.importedLineChart?.series,
          ...?visual.importedRings,
        ])
          series.name,
      ];
      OfficeVisual shown() => SheetChartData.shown(data, sheet, drawing);
      if (shape == SheetChartShape.pie) {
        sheet.setColumnHidden(1, hidden: true);
        expect(shown().points, isEmpty);
        expect(drawing.visual.points, hasLength(3));
        continue;
      }
      sheet.cellA1('B1').value = 'Renamed';
      SheetChartData.refreshWorkbook(data);
      expect(names(shown()), [
        'Renamed',
        'Second',
        if (many > 2) 'Third',
        if (many > 3) 'Fourth',
      ]);
      expect(names(reopened(data).firstSheet.drawings.single.visual), [
        'Renamed',
        'Second',
        if (many > 2) 'Third',
        if (many > 3) 'Fourth',
      ], reason: '$shape');
      sheet.setColumnHidden(1, hidden: true);
      expect(names(shown()), [
        'Second',
        if (many > 2) 'Third',
        if (many > 3) 'Fourth',
      ], reason: '$shape');
      if (shown().importedBarChart != null) {
        OfficeBarLayout(shown(), 400, 300);
      }
      sheet.setColumnHidden(2, hidden: true);
      sheet.setColumnHidden(3, hidden: true);
      sheet.setColumnHidden(4, hidden: true);
      expect(names(shown()), isEmpty);
      if (shown().importedBarChart != null) {
        final layout = OfficeBarLayout(shown(), 400, 300);
        expect(layout.dots, isEmpty);
        expect(
          layout.lines.length,
          shape.kind == ChartKind.radar ? anything : 0,
        );
      }
      drawing.visual.chart.showHidden = true;
      expect(names(shown()), hasLength(many));
    }
  });

  test('a file can say that its chart shows hidden cells', () {
    final data = book();
    final drawing = insert(data);
    final part = data.package!.getPart(drawing.sourceChartPartUri!)!;
    part.writeText(
      part.readText().replaceFirst(
        'plotVisOnly val="1"',
        'plotVisOnly val="0"',
      ),
    );
    final read = reopened(data);
    final ods = OdsSheetReader.readBytes(OdsSheetWriter.writeBytes(read));
    for (final book in [read, ods, reopened(ods)]) {
      expect(book.firstSheet.drawings.single.visual.chart.showHidden, isTrue);
    }
    expect(drawing.visual.chart.showHidden, isFalse);
  });

  test('empty cells count as zero in lines whose file says so', () {
    final data = book([
      ['', 'First', 'Second'],
      ['A', 3, 5],
      ['B', 4, 4],
      ['C', 2, 1],
    ]);
    final drawing = insert(data, shape: SheetChartShape.lines, range: 'A1:C4');
    final part = data.package!.getPart(drawing.sourceChartPartUri!)!;
    part.writeText(part.readText().replaceFirst('val="gap"', 'val="zero"'));
    data.firstSheet.cellA1('B3').value = null;
    data.firstSheet.cellA1('C3').value = null;
    SheetChartData.refreshWorkbook(data);
    for (final each in [drawing, reopened(data).firstSheet.drawings.single]) {
      expect(
        each.visual.importedLineChart!.series.map(
          (series) => series.points.map((point) => point.value).toList(),
        ),
        [
          [3, 0, 2],
          [5, 0, 1],
        ],
      );
    }
    expect(partOf(data), isNot(contains('idx="1"><c:v>0')));
  });

  test('a radar chart joins or fills what is missing as its file says', () {
    final data = book([
      ['', 'Marks'],
      ['A', 8],
      ['B', null],
      ['C', 4],
      ['D', 2],
      ['E', null],
    ]);
    final drawing = insert(data, shape: SheetChartShape.radar, range: 'A1:B6');
    final part = data.package!.getPart(drawing.sourceChartPartUri!)!;
    final xml = part.readText();
    List<int> stretches(String blanks) {
      part.writeText(xml.replaceFirst('val="gap"', 'val="$blanks"'));
      final visual = reopened(data).firstSheet.drawings.single.visual;
      return [
        for (final line in OfficeBarLayout(visual, 400, 300).lines)
          line.points.length,
      ];
    }

    expect(xml, contains('<c:dispBlanksAs val="gap"/>'));
    expect(stretches('gap'), [2]);
    expect(stretches('span'), [4]);
    expect(stretches('zero'), [6]);
  });

  test('radar charts stay inside their frame', () {
    for (final count in [1, 2, 3, 24, 400]) {
      final data = book([
        ['Name', 'First', 'Second'],
        for (var i = 0; i < count; i++)
          ['A long name with many words $i', i % 7 - 2, 3],
      ]);
      final drawing = insert(
        data,
        shape: SheetChartShape.radar,
        range: 'A1:C${count + 1}',
      );
      for (final (width, height) in [
        (400.0, 300.0),
        (120.0, 200.0),
        (30.0, 20.0),
      ]) {
        final layout = OfficeBarLayout(drawing.visual, width, height);
        for (final (x, y) in [
          for (final dot in layout.dots) (dot.x, dot.y),
          for (final line in layout.gridlines) ...[
            (line.x1, line.y1),
            (line.x2, line.y2),
          ],
          for (final label in layout.labels) (label.x, label.y),
        ]) {
          expect(x, inInclusiveRange(0, width), reason: '$count $width');
          expect(y, inInclusiveRange(0, height), reason: '$count $width');
        }
      }
    }
  });

  test('a new chart shows the values that were asked for', () {
    final data = book();
    final visual = SheetCharts.insert(
      data,
      data.firstSheet,
      SmlRange.parse('A1:C4'),
      shape: SheetChartShape.ring,
      rowsToo: true,
      display: ChartDisplay(showPercent: true),
      col: 5,
      row: 1,
    ).visual;
    expect(visual.chart.showPercent, isTrue);
    expect(OfficePieLayout(visual, 400, 300).dataLabels.last.text, '17%');
  });

  test('bubbles have a column with places and one with sizes', () {
    const shape = SheetChartShape.bubbles;
    final cells = [
      ['Town', 'Age', 'Bread', 'Weight', 'Milk', 'Mass'],
      ['A', 3, 5, 10, 6, 1],
      ['B', 4, 4, 40, 2, 2],
      ['C', 7, 1, 90, 8, 3],
    ];
    final sideways = [
      for (var i = 1; i < 6; i++) [for (final row in cells) row[i]],
    ];
    for (final (rows, range, count) in [
      (cells, 'A1:D4', 1),
      (cells, 'B1:D4', 1),
      (cells, 'A1:F4', 2),
      (cells, 'B1:F4', 2),
      (sideways, 'A1:D3', 1),
      (sideways, 'A1:D5', 2),
    ]) {
      final data = book(rows);
      final drawing = insert(data, shape: shape, range: range);
      for (final visual in [
        drawing.visual,
        reopened(data).firstSheet.drawings.single.visual,
        OdsSheetReader.readBytes(
          OdsSheetWriter.writeBytes(data),
        ).firstSheet.drawings.single.visual,
      ]) {
        expect(SheetChartShape.of(visual), shape, reason: range);
        expect(shape.suitsVisual(visual), isTrue);
        final chart = visual.importedBarChart!;
        expect(chart.series.map((item) => item.name), [
          'Bread',
          if (count > 1) 'Milk',
        ]);
        expect(chart.series.first.points.map((point) => point.value), [
          5,
          4,
          1,
        ]);
        for (final item in chart.scatter!.series) {
          expect(item.x, [3, 4, 7]);
        }
        expect(chart.scatter!.series.first.sizes, [10, 40, 90]);
        expect(OfficeBarLayout(visual, 400, 300).dots, hasLength(3 * count));
      }
    }
    for (final range in ['A1:B4', 'B1:C4', 'B1:E4']) {
      expect(
        () => insert(book(cells), shape: shape, range: range),
        throwsArgumentError,
        reason: range,
      );
    }

    final data = book(cells);
    final sheet = data.firstSheet;
    final drawing = insert(data, shape: shape, range: 'B1:F4');
    sheet.hiddenRows.add(1);
    final seen = SheetChartData.shown(data, sheet, drawing);
    expect(seen.importedBarChart!.scatter!.series.first.sizes, [40, 90]);
    sheet.hiddenRows.clear();
    void change(SheetChartShape shape) => expect(
      SheetDrawingIo.changeNativeChart(data, sheet, drawing, shape: shape),
      isTrue,
    );
    // The series stay, and two of them become places and sizes.
    change(SheetChartShape.joinedPoints);
    expect(drawing.visual.importedBarChart!.scatter!.series.last.x, [3, 4, 7]);
    change(SheetChartShape.columns);
    expect(drawing.visual.importedBarChart!.series, hasLength(2));
    change(shape);
    final chart = drawing.visual.importedBarChart!;
    expect(chart.series.single.name, 'Bread');
    expect(chart.scatter!.series.single.sizes, [6, 2, 8]);
    expect(SheetChartShape.columnsWithLine.suitsVisual(drawing.visual), isTrue);
  });

  test('points keep the places of each series in another look', () {
    final data = LegacySheetReader.readBytes(
      File('test/fixtures/fidelity/legacy-bubbles.xls').readAsBytesSync(),
    );
    final sheet = data.firstSheet;
    for (final drawing in sheet.drawings) {
      SheetDrawingIo.changeNativeChart(
        data,
        sheet,
        drawing,
        shape: SheetChartShape.points,
      );
      expect(SheetChartShape.of(drawing.visual), SheetChartShape.points);
      expect(
        drawing.visual.importedBarChart!.scatter!.series.map((item) => item.x),
        [
          [1, 4, 6, 9],
          [2, 3, 5, 8],
        ],
      );
    }
  });

  test('bubbles have the area of their numbers, small ones in front', () {
    String ref(String name, String cells, List<int> values) =>
        '<c:$name><c:numRef><c:f>Data!$cells</c:f><c:numCache>'
        '<c:ptCount val="3"/>${[for (final (i, v) in values.indexed) '<c:pt idx="$i"><c:v>$v</c:v></c:pt>'].join()}'
        '</c:numCache></c:numRef></c:$name>';
    final data = SmlWorkbook(sheets: [SmlWorksheet(name: 'Data', sheetId: 1)]);
    final visual = SheetDrawingIo.addNativeChart(
      data,
      data.firstSheet,
      '<c:chartSpace xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart">'
      '<c:chart><c:plotArea><c:bubbleChart><c:ser><c:idx val="0"/>'
      '${ref('xVal', r'$A$1:$A$3', [1, 2, 3])}${ref('yVal', r'$B$1:$B$3', [4, 5, 6])}'
      '${ref('bubbleSize', r'$C$1:$C$3', [1, 4, 16])}</c:ser>'
      '<c:axId val="1"/><c:axId val="2"/></c:bubbleChart>'
      '<c:valAx><c:axId val="1"/></c:valAx><c:valAx><c:axId val="2"/></c:valAx>'
      '</c:plotArea></c:chart></c:chartSpace>',
      name: '',
      col: 4,
      row: 0,
    ).visual;
    final dots = OfficeBarLayout(visual, 400, 300).dots;
    expect(dots, hasLength(3));
    expect(dots[0].radius / dots[1].radius, closeTo(2, 1e-6));
    expect(dots[1].radius / dots[2].radius, closeTo(2, 1e-6));
    expect(dots[0].x, greaterThan(dots[2].x));
  });

  test('files that hold no values for a chart show those of the cells', () {
    final data = book();
    final drawing = insert(data);
    final part = data.package!.getPart(drawing.sourceChartPartUri!)!;
    part.writeText(
      part.readText().replaceAll(
        RegExp(r'<c:(num|str)Cache>.*?</c:\1Cache>'),
        '',
      ),
    );
    expect(values(reopened(data).firstSheet.drawings.single), [
      [3, 7, 2],
      [5, 4, 9],
    ]);
  });

  test('a copied sheet has the whole chart of its own cells', () {
    final data = book();
    insert(data);
    final copy = SmlSheets.copy(data, data.firstSheet, 'Copy');
    data.sheets.add(copy);
    copy.cellA1('C4').value = 1.0;
    final next = reopened(data);
    expect(partOf(next, 1), isNot(contains('My Data')));
    expect(values(next.sheets[1].drawings.single).last, [5, 4, 1]);
    expect(values(next.sheets[0].drawings.single).last, [5, 4, 9]);
  });
}
