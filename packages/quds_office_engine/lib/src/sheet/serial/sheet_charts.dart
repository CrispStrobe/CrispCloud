import 'dart:math' as math;
import 'dart:typed_data';

import '../../builders/drawingml_charts.dart';
import '../../opc/content_types.dart';
import '../../visual/office_visual.dart';
import '../../visual/sheet_chart_data.dart';
import '../../xml/xml_node.dart';
import '../model/sml_workbook.dart';
import '../styles/sml_styles.dart' show isSpreadsheetDateFormat;
import 'sheet_drawing_io.dart';

/// The native chart behind a drawing, to undo a change of it.
typedef SheetChartSource = ({String? uri, String? state, Uint8List? bytes});

/// The shapes in which a sheet shows its numbers.
enum SheetChartShape {
  columns(ChartKind.bar),
  stackedColumns(ChartKind.stackedBar),
  shareColumns(ChartKind.percentStackedBar),
  bars(ChartKind.bar, horizontal: true),
  stackedBars(ChartKind.stackedBar, horizontal: true),
  shareBars(ChartKind.percentStackedBar, horizontal: true),
  lines(ChartKind.line),
  areas(ChartKind.area),
  stackedAreas(ChartKind.stackedArea),
  pie(ChartKind.pie),
  ring(ChartKind.donut),
  points(ChartKind.scatter),
  joinedPoints(ChartKind.scatter),

  /// Points as large as the numbers beside theirs.
  bubbles(ChartKind.scatter),

  /// The categories around a middle, with lines or areas between the values.
  radar(ChartKind.radar),
  filledRadar(ChartKind.radar),

  /// Lines of which each lies on the ones before.
  stackedLines(ChartKind.line),

  /// The highest, lowest and last price, after the first one if there are four.
  prices(ChartKind.line),

  /// Those of [prices] over the columns of their volumes, which come first.
  pricesWithVolumes(ChartKind.bar),

  /// Columns, with the last series as a line on an axis of its own.
  columnsWithLine(ChartKind.bar);

  const SheetChartShape(this.kind, {this.horizontal = false});

  final ChartKind kind;
  final bool horizontal;

  /// Whether the chart [visual] can have this shape.
  bool suitsVisual(OfficeVisual visual) =>
      of(visual) == this ||
      suits(
        (visual.importedBarChart?.series.length ?? 0) +
            (visual.importedLineChart?.series.length ?? 0) +
            (visual.importedRings?.length ?? 0),
      );

  /// Whether a chart with [series] can have this shape. The sizes of bubbles
  /// are a series, too, until they belong to them.
  bool suits(int series) => switch (this) {
    prices => series == 3 || series == 4,
    pricesWithVolumes => series == 4 || series == 5,
    bubbles => series > 0 && series.isEven,
    _ => true,
  };

  bool get _hasPrices => this == prices || this == pricesWithVolumes;

  /// The shape of [visual], or null for what is no chart.
  static SheetChartShape? of(OfficeVisual visual) {
    final chart = visual.importedBarChart;
    final scatter = chart?.scatter;
    if (scatter?.element == 'bubbleChart') return bubbles;
    if (scatter != null) {
      return scatter.series.any((item) => item.line > 0)
          ? joinedPoints
          : points;
    }
    if (chart?.radar case final round?) {
      return round.filled ? filledRadar : radar;
    }
    if (chart?.stock != null) return prices;
    final stacking = chart?.stacking ?? ChartStacking.none;
    return switch (visual.kind) {
      OfficeVisualKind.chartLine =>
        chart?.stackedLines == null ? lines : stackedLines,
      OfficeVisualKind.chartPie => visual.chart.ring ? ring : pie,
      OfficeVisualKind.chartBar => switch (stacking) {
        ChartStacking.none => bars,
        ChartStacking.stacked => stackedBars,
        ChartStacking.percent => shareBars,
      },
      OfficeVisualKind.chartColumn when chart?.areas ?? false =>
        stacking == ChartStacking.none ? areas : stackedAreas,
      OfficeVisualKind.chartColumn
          when visual.importedLineChart?.stock != null =>
        pricesWithVolumes,
      OfficeVisualKind.chartColumn when visual.importedLineChart != null =>
        columnsWithLine,
      OfficeVisualKind.chartColumn => switch (stacking) {
        ChartStacking.none => columns,
        ChartStacking.stacked => stackedColumns,
        ChartStacking.percent => shareColumns,
      },
      _ => null,
    };
  }

  LinkedSeriesLook _look(
    int index,
    int count, {
    String? color,
    bool showValue = false,
    bool showPercent = false,
  }) {
    final line = this == pricesWithVolumes
        ? index > 0
        : this == columnsWithLine && count > 1 && index == count - 1;
    return LinkedSeriesLook(
      color: color,
      line: line,
      secondary: line,
      stroke: this != points,
      marker: this == radar,
      showValue: showValue,
      showPercent: showPercent && (this == pie || this == ring),
    );
  }
}

/// Charts with all of the series of the cells they show.
abstract final class SheetCharts {
  /// The most series that a chart takes.
  static const maxSeries = 255;

  /// Puts a chart of [range] on [sheet], with a series for each column. The
  /// first column holds the categories, or the x values of points, and a first
  /// row with text the names. Wide ranges with few rows are read by rows if
  /// [rowsToo] is set. For bubbles, a column with their sizes follows each one
  /// with their places, and a first one with words is passed over.
  static SmlDrawing insert(
    SmlWorkbook book,
    SmlWorksheet sheet,
    SmlRange range, {
    required SheetChartShape shape,
    bool rowsToo = false,
    String? title,
    ChartDisplay? display,
    required int col,
    required int row,
    double width = 360,
    double height = 180,
  }) {
    String text(SmlCellRef ref) => SheetChartData.labelText(book, sheet, ref);
    double? number(SmlCellRef ref) => sheet.cellOrNull(ref) == null
        ? null
        : SheetChartData.number(book, sheet, ref);
    bool isDate(SmlCellRef ref) =>
        number(ref) != null &&
        isSpreadsheetDateFormat(
          book.styles?.numberFormatCodeAt(
                sheet.cellOrNull(ref)?.styleIndex ?? 0,
              ) ??
              '',
        );
    bool isHeader(SmlCellRef ref) =>
        text(ref).trim().isNotEmpty && number(ref) == null;
    final prefix = "'${sheet.name.replaceAll("'", "''")}'!";
    String absolute(SmlCellRef ref) => ref.a1.replaceFirstMapped(
      RegExp(r'^([A-Z]+)'),
      (letters) => '\$${letters[1]}\$',
    );
    String address(SmlRange cells) => cells.isSingleCell
        ? '$prefix${absolute(cells.start)}'
        : '$prefix${absolute(cells.start)}:${absolute(cells.end)}';

    final bubbles = shape == SheetChartShape.bubbles;
    final corner = SmlCellRef(range.minCol, range.maxRow);
    if (bubbles &&
        range.maxCol - range.minCol >= 3 &&
        shape.suits(range.maxCol - range.minCol - 1) &&
        isHeader(corner) &&
        isHeader(SmlCellRef(range.maxCol, range.minRow))) {
      // The bubbles have names, which are not shown.
      range = SmlRange(SmlCellRef(range.minCol + 1, range.minRow), range.end);
    }
    final rows = range.maxRow - range.minRow + 1;
    final cols = range.maxCol - range.minCol + 1;
    // With [across], what is said of columns goes for rows.
    final across = bubbles
        ? shape.suits(rows - 1) &&
              (!shape.suits(cols - 1) ||
                  isHeader(SmlCellRef(range.minCol, range.maxRow)))
        : shape._hasPrices
        // Few days have fewer rows than there are prices.
        ? !isDate(SmlCellRef(range.minCol, range.maxRow)) &&
              (isDate(SmlCellRef(range.maxCol, range.minRow)) ||
                  !shape.suits(cols) && !shape.suits(cols - 1))
        : rows == 1 || rowsToo && rows > 1 && cols > rows;
    SmlCellRef at(int series, int place) => across
        ? SmlCellRef(range.minCol + place, range.minRow + series)
        : SmlCellRef(range.minCol + series, range.minRow + place);
    final (series, places) = across ? (rows, cols) : (cols, rows);
    final labeled =
        series > 1 &&
        (shape.kind == ChartKind.scatter ||
            !rowsToo ||
            _areLabels([for (var i = 1; i < places; i++) at(0, i)], number) ||
            isDate(at(0, places - 1)));
    final first = labeled ? 1 : 0;
    final header =
        places > 1 &&
        (rows > 1 || rowsToo) &&
        (Iterable<int>.generate(
              series - first,
            ).any((index) => isHeader(at(first + index, 0))) ||
            // Years over the columns, with nothing or a word in the corner.
            labeled &&
                rowsToo &&
                number(at(0, 0)) == null &&
                (isDate(at(series - 1, 0)) && !isDate(at(series - 1, 1)) ||
                    _areYears([
                      for (var i = 1; i < series; i++) at(i, 0),
                    ], number)));
    final start = header ? 1 : 0;
    if (start >= places) throw ArgumentError('The chart range has no data');
    if (series - first > maxSeries) {
      throw ArgumentError('A chart takes at most $maxSeries series');
    }
    if (!shape.suits(series - first)) {
      throw ArgumentError(
        'A chart of prices needs three or four of them, and one of volumes '
        'the volumes, too. Bubbles need their places on both axes and their '
        'sizes',
      );
    }
    SmlRange cells(int index) =>
        SmlRange(at(index, start), at(index, places - 1));
    String name(int index) => header ? text(at(index, 0)).trim() : '';
    final categories = labeled ? cells(0) : null;
    final labels = categories?.cells ?? const <SmlCellRef>[];
    final items = <LinkedChartSeries>[
      for (var i = first; i < series; i += bubbles ? 2 : 1)
        (
          name: name(i).isEmpty
              ? 'Series ${(i - first) ~/ (bubbles ? 2 : 1) + 1}'
              : name(i),
          nameRef: header ? address(SmlRange(at(i, 0), at(i, 0))) : null,
          valuesRef: address(cells(i)),
          values: [for (final cell in cells(i).cells) number(cell)],
        ),
    ];
    final heading =
        title ?? (items.length == 1 && header ? items.single.name : '');
    return SheetDrawingIo.addNativeChart(
      book,
      sheet,
      DrawingmlCharts.linked(
        kind: shape.kind,
        filled: shape == SheetChartShape.filledRadar,
        prices: shape._hasPrices,
        stacking: shape == SheetChartShape.stackedLines ? 'stacked' : null,
        title: heading,
        series: items,
        looks: [
          for (var i = 0; i < items.length; i++)
            shape._look(
              i,
              items.length,
              showValue: display?.showDataLabels ?? false,
              showPercent: display?.showPercent ?? false,
            ),
        ],
        horizontal: shape.horizontal,
        display: display,
        categoriesRef: categories == null ? null : address(categories),
        categories: [for (final cell in labels) text(cell)],
        categoryFormat: categories == null
            ? null
            : SheetChartData.labelFormat(book, sheet, categories),
        xValues: [for (final cell in labels) number(cell)],
        points: [
          if (bubbles)
            for (var i = first + 1; i < series; i += 2)
              (
                xRef: null,
                x: const [],
                sizesRef: address(cells(i)),
                sizes: [for (final cell in cells(i).cells) number(cell)],
              ),
        ],
      ),
      name: heading,
      col: col,
      row: row,
      width: width,
      height: height,
    );
  }

  /// Whether [cells] are no series of their own: texts, or years and numbers
  /// that count up by one.
  static bool _areLabels(
    List<SmlCellRef> cells,
    double? Function(SmlCellRef cell) number,
  ) {
    final values = [for (final cell in cells) number(cell)];
    if (values.any((value) => value == null)) return true;
    if (values.length < 2) return false;
    for (var i = 1; i < values.length; i++) {
      if (values[i]! - values[i - 1]! != 1) return false;
    }
    return true;
  }

  static bool _areYears(
    List<SmlCellRef> cells,
    double? Function(SmlCellRef cell) number,
  ) =>
      cells.length > 1 &&
      cells.every((cell) => number(cell) != null) &&
      _areLabels(cells, number) &&
      cells.every((cell) => number(cell)! >= 1800 && number(cell)! < 2200);

  static const _groups = {
    'barChart',
    'lineChart',
    'areaChart',
    'pieChart',
    'doughnutChart',
    'scatterChart',
    'bubbleChart',
    'radarChart',
    'stockChart',
  };

  /// Changes the native chart [xml] from the look of [before] to that of
  /// [after], or to another [shape]. Returns null where this cannot be done in
  /// the chart itself.
  static String? changed(
    String xml,
    OfficeVisual before,
    OfficeVisual after, {
    SheetChartShape? shape,
  }) {
    final document = XmlDocument.parse(xml);
    final chart = document.root?.firstChild('chart');
    final plot = chart?.firstChild('plotArea');
    if (chart == null || plot == null) return null;
    final groups = [
      for (final node in plot.childElements)
        if (node.childrenNamed('ser').isNotEmpty) node,
    ];
    final series = [for (final group in groups) ...group.childrenNamed('ser')];
    if (series.isEmpty) return null;
    // A chart with one series has points that can be changed one by one.
    if (shape == null &&
        series.length == 1 &&
        (before.points.length != after.points.length ||
            before.points.indexed.any(
              (point) => point.$2.color != after.points[point.$1].color,
            ))) {
      return null;
    }
    if (shape != null ||
        before.kind != after.kind ||
        after.chart.ring != before.chart.ring) {
      if (groups.any((group) => !_groups.contains(group.localName))) {
        return null;
      }
      return _rebuilt(plot, groups, after, shape);
    }
    _change(chart, plot, groups, before, after);
    return document.toXmlString();
  }

  /// The series of [groups] as a chart of another kind.
  static String? _rebuilt(
    XmlElement plot,
    List<XmlElement> groups,
    OfficeVisual visual,
    SheetChartShape? shape,
  ) {
    final next =
        shape ??
        switch (visual.kind) {
          OfficeVisualKind.chartColumn => SheetChartShape.columns,
          OfficeVisualKind.chartBar => SheetChartShape.bars,
          OfficeVisualKind.chartLine => SheetChartShape.lines,
          OfficeVisualKind.chartPie =>
            visual.chart.ring ? SheetChartShape.ring : SheetChartShape.pie,
          _ => null,
        };
    if (next == null) return null;
    XmlElement? cache(XmlElement? data) {
      final source = data?.childElements.firstOrNull;
      return source?.firstChild('numCache') ??
          source?.firstChild('strCache') ??
          source;
    }

    List<String?> texts(XmlElement? data) {
      final points = {
        for (final point
            in cache(data)?.childrenNamed('pt') ?? const <XmlElement>[])
          int.tryParse(point.getAttribute('idx') ?? '') ?? 0: point
              .firstChild('v')
              ?.text,
      };
      final count = points.keys.fold(-1, math.max) + 1;
      return [for (var i = 0; i < math.min(count, 4096); i++) points[i]];
    }

    String? address(XmlElement? data) =>
        data?.childElements.firstOrNull?.firstChild('f')?.text;
    double? number(String? text) => double.tryParse(text ?? '');
    final all = [
      for (final group in groups)
        for (final item in group.childrenNamed('ser')) (group, item),
    ];
    final bubbles = next == SheetChartShape.bubbles;
    // Each second series has the sizes of the bubbles before it.
    final paired = bubbles && groups.first.localName != 'bubbleChart';
    if ((!bubbles || paired) && !next.suits(all.length)) return null;
    final shown = [for (var i = 0; i < all.length; i += paired ? 2 : 1) all[i]];
    XmlElement? values(XmlElement item) =>
        item.firstChild('val') ?? item.firstChild('yVal');
    LinkedChartPoints pointsOf(int index) {
      final x = shown[index].$2.firstChild('xVal');
      final sizes = paired
          ? values(all[index * 2 + 1].$2)
          : bubbles
          ? shown[index].$2.firstChild('bubbleSize')
          : null;
      return (
        xRef: x == null ? null : address(x) ?? '',
        x: [for (final text in texts(x)) number(text)],
        sizesRef: sizes == null ? null : address(sizes) ?? '',
        sizes: [for (final text in texts(sizes)) number(text)],
      );
    }

    final labels = [
      for (final (_, item) in all)
        ?item.firstChild('cat') ?? item.firstChild('xVal'),
    ].firstOrNull;
    final stacking = groups.first.firstChild('grouping')?.getAttribute('val');
    final valueAxis = plot.firstChild('valAx');
    double? limit(String name) => number(
      valueAxis?.firstChild('scaling')?.firstChild(name)?.getAttribute('val'),
    );
    final round = groups.first.localName.startsWith(RegExp('pie|dough'));
    // Limits of the sums do not fit shares, and the other way round.
    final scaled =
        !round &&
        (shape == null ||
            // Those of the volumes do not fit prices either.
            next != SheetChartShape.pricesWithVolumes &&
                !(groups.length > 1 &&
                    groups.any((group) => group.localName == 'stockChart')) &&
                stacking != 'percentStacked' &&
                stacking != 'stacked' &&
                const {
                  ChartKind.bar,
                  ChartKind.line,
                  ChartKind.area,
                }.contains(next.kind));
    return DrawingmlCharts.linked(
      kind: next.kind,
      filled: next == SheetChartShape.filledRadar,
      prices: next._hasPrices,
      title: visual.chart.showTitle ? visual.title : '',
      horizontal: next.horizontal,
      stacking: shape == SheetChartShape.stackedLines
          ? 'stacked'
          : shape == null &&
                (stacking == 'stacked' || stacking == 'percentStacked')
          ? stacking
          : null,
      display: round
          ? (visual.chart.copy()..showGridlines = true)
          : visual.chart,
      scale: !scaled
          ? null
          : (
              minimum: limit('min'),
              maximum: limit('max'),
              unit: number(
                valueAxis?.firstChild('majorUnit')?.getAttribute('val'),
              ),
            ),
      categoriesRef: labels == null ? null : address(labels) ?? '',
      categoryFormat: labels
          ?.firstChild('numRef')
          ?.firstChild('numCache')
          ?.firstChild('formatCode')
          ?.text,
      categories: [for (final text in texts(labels)) text ?? ''],
      xValues: [for (final text in texts(labels)) number(text)],
      looks: [
        for (final (index, (_, item)) in shown.indexed)
          next._look(
            index,
            shown.length,
            color: _color(item, index, visual),
            showValue: visual.chart.showDataLabels,
            showPercent: visual.chart.showPercent,
          ),
      ],
      series: [
        for (final (index, (_, item)) in shown.indexed)
          (
            name:
                texts(item.firstChild('tx')).firstOrNull ??
                item.firstChild('tx')?.firstChild('v')?.text ??
                'Series ${index + 1}',
            nameRef: address(item.firstChild('tx')),
            valuesRef: address(values(item)) ?? '',
            values: [for (final text in texts(values(item))) number(text)],
          ),
      ],
      points: [
        if (next.kind == ChartKind.scatter)
          for (var i = 0; i < shown.length; i++) pointsOf(i),
      ],
    );
  }

  /// The color of a series, where it says so itself.
  static String? _color(XmlElement series, int index, OfficeVisual visual) {
    final properties = series.firstChild('spPr');
    for (final fill in [
      properties?.firstChild('solidFill'),
      properties?.firstChild('ln')?.firstChild('solidFill'),
    ]) {
      final color = fill?.firstChild('srgbClr')?.getAttribute('val');
      if (color != null && RegExp(r'^[0-9A-Fa-f]{6}$').hasMatch(color)) {
        return color.toUpperCase();
      }
    }
    final known =
        visual.importedBarChart?.series ?? visual.importedLineChart?.series;
    return known?.elementAtOrNull(index)?.color;
  }

  /// Changes only what is different, and leaves all else in the chart alone.
  static void _change(
    XmlElement chart,
    XmlElement plot,
    List<XmlElement> groups,
    OfficeVisual before,
    OfficeVisual after,
  ) {
    XmlElement element(String name, [String? value]) {
      final node = XmlElement(localName: name, prefix: chart.prefix);
      if (value != null) node.setAttribute('val', value);
      return node;
    }

    void drop(XmlElement parent, String name) => parent.children.removeWhere(
      (node) => node is XmlElement && node.localName == name,
    );
    // Puts [node] after the last of the children named in [names].
    void put(XmlElement parent, XmlElement node, Set<String> names) {
      drop(parent, node.localName);
      final place = parent.children.lastIndexWhere(
        (child) => child is XmlElement && names.contains(child.localName),
      );
      node.parent = parent;
      parent.children.insert(place + 1, node);
    }

    String flag(bool value) => value ? '1' : '0';
    final (old, now) = (before.chart, after.chart);
    if (old.showTitle != now.showTitle || before.title != after.title) {
      final show = now.showTitle && after.title.trim().isNotEmpty;
      drop(chart, 'title');
      if (show) {
        final written = XmlDocument.parse(
          DrawingmlCharts.linked(
            kind: ChartKind.bar,
            title: after.title,
            series: const [
              (name: '', nameRef: null, valuesRef: '', values: []),
            ],
            titleSize: now.titleSize,
          ),
        ).root!.firstChild('chart')!.firstChild('title')!.copy();
        void prefix(XmlElement node) {
          if (node.prefix != 'a') node.prefix = chart.prefix;
          node.childElements.forEach(prefix);
        }

        prefix(written);
        written.setAttribute(
          'a',
          'http://schemas.openxmlformats.org/drawingml/2006/main',
          prefix: 'xmlns',
        );
        put(chart, written, const {});
      }
      put(chart, element('autoTitleDeleted', flag(!show)), const {'title'});
    }
    if (old.showLegend != now.showLegend || old.legendPos != now.legendPos) {
      final legend = chart.firstChild('legend');
      if (!now.showLegend) {
        drop(chart, 'legend');
      } else {
        final place = element('legendPos', switch (now.legendPos) {
          ChartLegendPos.bottom => 'b',
          ChartLegendPos.top => 't',
          ChartLegendPos.left => 'l',
          ChartLegendPos.right => 'r',
          ChartLegendPos.topRight => 'tr',
        });
        if (legend == null) {
          put(
            chart,
            element('legend')
              ..addChild(place)
              ..addChild(element('overlay', '0')),
            const {'plotArea'},
          );
        } else {
          put(legend, place, const {});
          drop(legend, 'layout');
        }
      }
    }
    for (final axis in plot.childElements.toList()) {
      if (!axis.localName.endsWith('Ax')) continue;
      if (old.showAxes != now.showAxes) {
        put(axis, element('delete', flag(!now.showAxes)), const {
          'axId',
          'scaling',
        });
      }
      if (old.showGridlines != now.showGridlines && axis.localName == 'valAx') {
        drop(axis, 'majorGridlines');
        if (now.showGridlines) {
          put(axis, element('majorGridlines'), const {
            'axId',
            'scaling',
            'delete',
            'axPos',
          });
        }
      }
    }
    if (old.showDataLabels == now.showDataLabels &&
        old.showPercent == now.showPercent) {
      return;
    }
    for (final group in groups) {
      final pie = group.localName.startsWith(RegExp('pie|dough'));
      for (final item in group.childrenNamed('ser')) {
        drop(item, 'dLbls');
      }
      put(
        group,
        element('dLbls')
          ..addChild(element('showLegendKey', '0'))
          ..addChild(element('showVal', flag(now.showDataLabels)))
          ..addChild(element('showCatName', '0'))
          ..addChild(element('showSerName', '0'))
          ..addChild(element('showPercent', flag(pie && now.showPercent)))
          ..addChild(element('showBubbleSize', '0')),
        const {'barDir', 'grouping', 'varyColors', 'wireframe', 'ser'},
      );
    }
  }

  /// The native chart of [drawing] as it is now.
  static SheetChartSource source(SmlWorkbook book, SmlDrawing drawing) {
    final uri = drawing.sourceChartPartUri;
    return (
      uri: uri,
      state: drawing.sourceChartState,
      bytes: uri == null ? null : book.package?.getPart(uri)?.bytesView,
    );
  }

  /// Gives [drawing] the native chart that it had.
  static void restore(
    SmlWorkbook book,
    SmlDrawing drawing,
    SheetChartSource source,
  ) {
    drawing
      ..sourceChartPartUri = source.uri
      ..sourceChartState = source.state;
    final bytes = source.bytes;
    if (source.uri == null || bytes == null) return;
    final package = book.ensurePackage();
    final part = package.getPart(source.uri!);
    if (part == null) {
      package.createPart(source.uri!, OfficeContentTypes.drawingChart, bytes);
    } else {
      part.writeBytes(bytes);
    }
  }
}
