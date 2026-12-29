import 'dart:math' as math;

import '../../builders/drawingml_charts.dart';
import '../../builders/office_markup.dart';
import '../../visual/office_visual.dart';
import '../../visual/sheet_chart_data.dart';
import '../../xml/namespaces.dart';
import '../../xml/xml_node.dart';
import '../model/sml_workbook.dart';
import '../serial/sheet_drawing_io.dart';
import '../styles/sml_styles.dart';
import 'ods_sheet_reader.dart';

/// The cells of a chart in an ODS file, or its own values in place of them.
typedef _Cells = ({String? address, List<String> texts, List<double?> numbers});

/// Charts in ODS files, each of which is a small document of its own.
abstract final class OdsCharts {
  /// Other programs name the highest price before the lowest one, and ODS files
  /// after it.
  static List<XmlElement> _pricesSwapped(List<XmlElement> series) => [
    ...series.take(series.length - 3),
    series[series.length - 2],
    series[series.length - 3],
    series.last,
  ];

  static const mime = 'application/vnd.oasis.opendocument.chart';
  static const _chart = 'urn:oasis:names:tc:opendocument:xmlns:chart:1.0';
  static const _table = 'urn:oasis:names:tc:opendocument:xmlns:table:1.0';
  static const _style = 'urn:oasis:names:tc:opendocument:xmlns:style:1.0';
  static const _office = 'urn:oasis:names:tc:opendocument:xmlns:office:1.0';
  static const _drawing = 'urn:oasis:names:tc:opendocument:xmlns:drawing:1.0';
  static const _svg =
      'urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0';
  static const _text = 'urn:oasis:names:tc:opendocument:xmlns:text:1.0';
  static const _loext =
      'urn:org:documentfoundation:names:experimental:office:xmlns:loext:1.0';

  /// The points of a series that are read or written at most.
  static const _maxPoints = 16384;

  /// The document for the chart of [drawing], and the cells that it follows.
  static ({String xml, String ranges})? write(
    SmlWorkbook book,
    SmlWorksheet sheet,
    SmlDrawing drawing,
  ) {
    final source = SheetDrawingIo.chartXml(book, sheet, drawing);
    return _write(
      source.xml,
      book: book,
      sheet: sheet,
      width: drawing.visual.width,
      height: drawing.visual.height,
      // An own chart without a title gets a stand-in from the XLSX writer.
      titled: source.native || drawing.visual.title.isNotEmpty,
    );
  }

  /// The document for the native chart [xml] of a slide or a document, which
  /// has its values in itself.
  static String? writeAlone(
    String xml, {
    required double width,
    required double height,
    bool titled = true,
    bool framed = false,
    String? ink,
  }) => _write(
    xml,
    width: width,
    height: height,
    titled: titled,
    framed: framed,
    ink: ink,
  )?.xml;

  /// The chart in the document [root] of a text, with its own values.
  static ({String xml, String title, bool framed})? readAlone(XmlElement root) {
    final chart = read(root, SmlWorkbook(), OdsSheetReader.rangeAddress);
    if (chart == null) return null;
    final name = root
        .firstChild('body', namespaceUri: _office)
        ?.firstChild('chart', namespaceUri: _office)
        ?.firstChild('chart', namespaceUri: _chart)
        ?.getAttribute('style-name', namespaceUri: _chart);
    var framed = true;
    for (final style
        in root
                .firstChild('automatic-styles', namespaceUri: _office)
                ?.childrenNamed('style', namespaceUri: _style) ??
            const <XmlElement>[]) {
      if (style.getAttribute('name', namespaceUri: _style) == name &&
          style
                  .firstChild('graphic-properties', namespaceUri: _style)
                  ?.getAttribute('stroke', namespaceUri: _drawing) ==
              'none') {
        framed = false;
      }
    }
    return (xml: chart.xml, title: chart.title, framed: framed);
  }

  static ({String xml, String ranges})? _write(
    String xml, {
    required double width,
    required double height,
    required bool titled,
    bool framed = true,
    String? ink,
    SmlWorkbook? book,
    SmlWorksheet? sheet,
  }) {
    final root = XmlDocument.parse(xml).root;
    final chart = root?.firstChild('chart');
    final plot = chart?.firstChild('plotArea');
    if (chart == null || plot == null) return null;
    final groups = [
      for (final group in plot.childElements)
        if (group.localName.endsWith('Chart') &&
            group.childrenNamed('ser').isNotEmpty)
          group,
    ];
    if (groups.isEmpty) return null;
    // Prices come after their volumes.
    final prices = groups.indexWhere(
      (group) => group.localName == 'stockChart',
    );
    if (prices >= 0) groups.add(groups.removeAt(prices));
    return _OdsChartWriter(
      book,
      sheet,
      chart,
      plot,
      groups,
      width: width,
      height: height,
      titled: titled,
      framed: framed,
      ink: ink,
    ).write();
  }

  /// Whether the document [root] is a chart.
  static bool isChart(XmlElement root) =>
      root
          .firstChild('body', namespaceUri: _office)
          ?.firstChild('chart', namespaceUri: _office) !=
      null;

  /// The chart in the document [root] as a native chart, or null if there is
  /// nothing to show. [address] reads the address of cells.
  static ({String xml, String title})? read(
    XmlElement root,
    SmlWorkbook book,
    ({String sheet, SmlRange range})? Function(String? address) address,
  ) {
    final chart = root
        .firstChild('body', namespaceUri: _office)
        ?.firstChild('chart', namespaceUri: _office)
        ?.firstChild('chart', namespaceUri: _chart);
    final plot = chart?.firstChild('plot-area', namespaceUri: _chart);
    if (chart == null || plot == null) return null;
    final styles = <String, XmlElement>{
      for (final style
          in root
                  .firstChild('automatic-styles', namespaceUri: _office)
                  ?.childrenNamed('style', namespaceUri: _style) ??
              const <XmlElement>[])
        style.getAttribute('name', namespaceUri: _style) ?? '': style,
    };
    String? property(XmlElement? node, String name, [String kind = 'chart']) {
      final style =
          styles[node?.getAttribute('style-name', namespaceUri: _chart)];
      for (final group
          in style?.childrenNamed('$kind-properties') ?? const <XmlElement>[]) {
        if (group.getAttribute(name) case final value?) return value;
      }
      return null;
    }

    bool flag(XmlElement? node, String name) => property(node, name) == 'true';
    double? number(XmlElement? node, String name) {
      final value = double.tryParse(property(node, name) ?? '');
      return value != null && value.isFinite ? value : null;
    }

    String? hex(String? color) =>
        color != null && RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(color)
        ? color.substring(1).toUpperCase()
        : null;
    String kindOf(XmlElement node) =>
        (node.getAttribute('class', namespaceUri: _chart) ?? '')
            .split(':')
            .last;

    final local = _LocalTable.read(
      chart.firstChild('table', namespaceUri: _table),
    );
    _Cells? cells(String? text) {
      if (text == null || text.isEmpty) return null;
      final place = address(text);
      if (place == null) return null;
      if (place.sheet == 'local-table') return local?.cells(place.range);
      final tab = book.sheetByName(place.sheet);
      if (tab == null) return null;
      final values = valuesOf(book, tab, place.range);
      return (
        address:
            "'${tab.name.replaceAll("'", "''")}'!${_absolute(place.range)}",
        texts: values.texts,
        numbers: values.numbers,
      );
    }

    final class_ = kindOf(chart);
    final items = plot.childrenNamed('series', namespaceUri: _chart);
    final volumes = items.isNotEmpty && kindOf(items.first) == 'bar';
    final prices =
        class_ == 'stock' &&
        items.length >= 3 &&
        items.length <= (volumes ? 5 : 4) &&
        items.skip(volumes ? 1 : 0).every((item) => kindOf(item) != 'bar') &&
        (!volumes || items.length > 3);
    final stacked = flag(plot, 'stacked');
    final percentage = flag(plot, 'percentage');
    final kind = switch (class_) {
      'circle' => ChartKind.pie,
      'ring' => ChartKind.donut,
      'line' => ChartKind.line,
      _ when prices && !volumes => ChartKind.line,
      'area' => ChartKind.area,
      'scatter' || 'bubble' => ChartKind.scatter,
      'radar' || 'filled-radar' => ChartKind.radar,
      _ => ChartKind.bar,
    };
    final bars = kind == ChartKind.bar;
    final pie = kind == ChartKind.pie || kind == ChartKind.donut;
    final scatter = kind == ChartKind.scatter;
    XmlElement? axis(String dimension) => plot
        .childrenNamed('axis', namespaceUri: _chart)
        .where(
          (axis) =>
              axis.getAttribute('dimension', namespaceUri: _chart) == dimension,
        )
        .firstOrNull;
    String title(XmlElement? parent) =>
        parent
            ?.firstChild('title', namespaceUri: _chart)
            ?.childrenNamed('p', namespaceUri: _text)
            .map((line) => line.text)
            .join('\n') ??
        '';
    String? range(XmlElement? node) =>
        node?.getAttribute('cell-range-address', namespaceUri: _table);

    final categoryAxis = axis('x');
    final valueAxis = axis('y');
    final secondAxis = plot
        .childrenNamed('axis', namespaceUri: _chart)
        .where(
          (axis) =>
              axis.getAttribute('name', namespaceUri: _chart) == 'secondary-y',
        )
        .firstOrNull;
    final categories = cells(
      range(categoryAxis?.firstChild('categories', namespaceUri: _chart)),
    );
    final interpolation = property(plot, 'interpolation');
    final series = <LinkedChartSeries>[];
    final looks = <LinkedSeriesLook>[];
    final places = <LinkedChartPoints>[];
    _Cells? domain;
    for (final (index, item)
        in (prices ? _pricesSwapped(items) : items).indexed) {
      if (index >= 255) break;
      final domains = [
        for (final node in item.childrenNamed('domain', namespaceUri: _chart))
          ?cells(range(node)),
      ];
      final own = cells(
        item.getAttribute('values-cell-range-address', namespaceUri: _chart),
      );
      // The values of bubbles are their sizes.
      final bubble = class_ == 'bubble' && domains.isNotEmpty;
      final values = bubble ? domains.first : own;
      // Series without places of their own share those of the first one.
      final x = domains.length > (bubble ? 1 : 0) ? domains.last : null;
      domain ??= x;
      if (values == null) continue;
      places.add((
        xRef: x == null ? null : x.address ?? '',
        x: x?.numbers ?? const [],
        sizesRef: bubble ? own?.address ?? '' : null,
        sizes: bubble ? own?.numbers ?? const [] : const [],
      ));
      final name = cells(
        item.getAttribute('label-cell-address', namespaceUri: _chart),
      );
      final itemKind = kindOf(item);
      final line =
          kind == ChartKind.line ||
          class_ == 'scatter' ||
          class_ == 'radar' ||
          bars && (itemKind == 'line' || prices && itemKind != 'bar');
      final points = <String?>[];
      for (final point in item.childrenNamed(
        'data-point',
        namespaceUri: _chart,
      )) {
        final count =
            int.tryParse(
              point.getAttribute('repeated', namespaceUri: _chart) ?? '',
            ) ??
            1;
        final color = hex(property(point, 'fill-color', 'graphic'));
        for (var i = 0; i < count && points.length < _maxPoints; i++) {
          points.add(color);
        }
      }
      final stroke = hex(property(item, 'stroke-color', 'graphic'));
      final fill = hex(property(item, 'fill-color', 'graphic'));
      String? label(String name) =>
          property(item, name) ?? property(plot, name);
      final labels = label('data-label-number') ?? 'none';
      series.add((
        name:
            name?.texts.firstOrNull ??
            _unquoted(
              item.getAttribute('label-string', namespaceUri: _loext),
            ) ??
            'Series ${index + 1}',
        nameRef: name?.address,
        valuesRef: values.address ?? '',
        values: values.numbers,
      ));
      looks.add(
        LinkedSeriesLook(
          color: line ? stroke ?? fill : fill ?? stroke,
          pointColors: line ? const [] : points,
          line: bars && line,
          secondary:
              item.getAttribute('attached-axis', namespaceUri: _chart) ==
              'secondary-y',
          stroke: property(item, 'stroke', 'graphic') != 'none',
          marker: (label('symbol-type') ?? 'none') != 'none',
          smooth: interpolation != null && interpolation != 'none',
          showValue: labels == 'value' || labels == 'value-and-percentage',
          showPercent:
              labels == 'percentage' || labels == 'value-and-percentage',
          showCategory: label('data-label-text') == 'true',
        ),
      );
    }
    if (series.isEmpty) return null;
    // One value axis is not a second one.
    if (looks.every((look) => look.secondary)) {
      for (final (i, look) in looks.indexed) {
        looks[i] = LinkedSeriesLook(
          color: look.color,
          pointColors: look.pointColors,
          line: look.line,
          stroke: look.stroke,
          marker: look.marker,
          smooth: look.smooth,
          showValue: look.showValue,
          showPercent: look.showPercent,
          showCategory: look.showCategory,
        );
      }
    }
    final legend = chart.firstChild('legend', namespaceUri: _chart);
    bool shown(XmlElement? axis) =>
        axis != null && property(axis, 'visible') != 'false';
    final angle = number(plot, 'angle-offset') ?? 90;
    final heading = title(chart);
    final labels = scatter ? domain ?? categories : categories;
    final display = ChartDisplay(
      showHidden: property(plot, 'include-hidden-cells') == 'true',
      showLegend: legend != null,
      legendPos: switch (legend?.getAttribute(
        'legend-position',
        namespaceUri: _chart,
      )) {
        'start' || 'top-start' || 'bottom-start' => ChartLegendPos.left,
        'top' => ChartLegendPos.top,
        'bottom' => ChartLegendPos.bottom,
        'top-end' => ChartLegendPos.topRight,
        _ => ChartLegendPos.right,
      },
      showAxes: pie || shown(categoryAxis) || shown(valueAxis),
      showGridlines:
          valueAxis?.childrenNamed('grid', namespaceUri: _chart).isNotEmpty ??
          false,
      categoryTitle: title(categoryAxis),
      valueTitle: title(valueAxis),
      gapWidth: (number(valueAxis, 'gap-width') ?? 100).round().clamp(0, 500),
      firstSliceAng: (90 - angle).round() % 360,
    );
    double? sizeOf(XmlElement? node) {
      final text = property(node, 'font-size', 'text') ?? '';
      final points = RegExp(r'^([\d.]+)pt$').firstMatch(text)?[1];
      return points == null
          ? null
          : (double.tryParse(points) ?? 10).clamp(1, 200).toDouble();
    }

    final size = sizeOf(chart.firstChild('title', namespaceUri: _chart));
    final labelCells = SheetDrawingIo.seriesRange(labels?.address);
    final labelSheet = book.sheetByName(labelCells?.sheet ?? '');
    final xml = DrawingmlCharts.linked(
      kind: kind,
      title: heading,
      series: series,
      horizontal: bars && flag(plot, 'vertical'),
      categoriesRef: labels == null ? null : labels.address ?? '',
      categoryFormat: labelCells == null || labelSheet == null
          ? null
          : SheetChartData.labelFormat(book, labelSheet, labelCells.range),
      categories: labels?.texts ?? const [],
      xValues: labels?.numbers ?? const [],
      looks: looks,
      points: scatter ? places : const [],
      display: display,
      titleSize: size?.clamp(6, 72).toDouble(),
      filled: class_ == 'filled-radar',
      prices: prices,
      stacking: scatter || pie || kind == ChartKind.radar
          ? null
          : percentage
          ? 'percentStacked'
          : stacked
          ? 'stacked'
          : null,
      blanks: switch (property(plot, 'treat-empty-cells')) {
        'use-zero' => 'zero',
        'ignore' => 'span',
        _ => 'gap',
      },
      scale: (
        minimum: number(valueAxis, 'minimum'),
        maximum: number(valueAxis, 'maximum'),
        unit: number(valueAxis, 'interval-major'),
      ),
      secondScale: (
        minimum: number(secondAxis, 'minimum'),
        maximum: number(secondAxis, 'maximum'),
        unit: number(secondAxis, 'interval-major'),
      ),
    );
    final sizes = (
      legend: sizeOf(legend),
      categories: sizeOf(categoryAxis),
      values: sizeOf(valueAxis),
      second: sizeOf(secondAxis),
    );
    return (xml: _withSizes(xml, sizes), title: heading);
  }

  /// The native chart [xml] with letters of these [sizes] in points.
  static String _withSizes(
    String xml,
    ({double? legend, double? categories, double? values, double? second})
    sizes,
  ) {
    if (sizes == (legend: null, categories: null, values: null, second: null)) {
      return xml;
    }
    final document = XmlDocument.parse(xml);
    final chart = document.root?.firstChild('chart');
    void write(XmlElement? node, double? points) {
      if (node == null || points == null) return;
      final text = XmlDocument.parse(
        '<txPr xmlns:a="${OfficeNamespaces.a}"><a:bodyPr/><a:lstStyle/>'
        '<a:p><a:pPr><a:defRPr sz="${(points * 100).round()}"/></a:pPr>'
        '<a:endParaRPr/></a:p></txPr>',
      ).root!.copy()..prefix = node.prefix;
      final old = node.firstChild('txPr');
      if (old != null) {
        old
            .firstChild('p')
            ?.firstChild('pPr')
            ?.firstChild('defRPr')
            ?.setAttribute('sz', '${(points * 100).round()}');
        return;
      }
      final next = node.children.indexWhere(
        (child) =>
            child is XmlElement &&
            const {'crossAx', 'extLst'}.contains(child.localName),
      );
      node.children.insert(
        next < 0 ? node.children.length : next,
        text..parent = node,
      );
    }

    write(chart?.firstChild('legend'), sizes.legend);
    final axes = [
      for (final node
          in chart?.firstChild('plotArea')?.childElements ??
              const <XmlElement>[])
        if (node.localName.endsWith('Ax')) node,
    ];
    final values = [
      for (final node in axes)
        if (node.localName == 'valAx') node,
    ];
    // Both axes of points are axes of values.
    final categories = axes.where((node) => node.localName != 'valAx');
    write(
      categories.firstOrNull ?? (values.length > 1 ? values.first : null),
      sizes.categories,
    );
    if (categories.isEmpty && values.length > 1) values.removeAt(0);
    write(values.firstOrNull, sizes.values);
    if (values.length > 1) write(values[1], sizes.second);
    return document.toXmlString();
  }

  static String? _unquoted(String? text) =>
      text != null &&
          text.length > 1 &&
          text.startsWith('"') &&
          text.endsWith('"')
      ? text.substring(1, text.length - 1)
      : text;

  static String _absolute(SmlRange range) {
    String cell(SmlCellRef ref) =>
        '\$${ref.a1.replaceFirst('${ref.row + 1}', '')}\$${ref.row + 1}';
    return range.isSingleCell
        ? cell(range.start)
        : '${cell(range.start)}:${cell(range.end)}';
  }

  /// The values of [range] as far as [sheet] is used.
  static ({List<String> texts, List<double?> numbers}) valuesOf(
    SmlWorkbook book,
    SmlWorksheet sheet,
    SmlRange range,
  ) {
    final used = sheet.usedExtent();
    final sideways =
        range.maxCol > range.minCol && range.maxRow == range.minRow;
    final texts = <String>[];
    final numbers = <double?>[];
    if (sideways) {
      final last = math.min(range.maxCol, math.max(used.col, range.minCol));
      for (var col = range.minCol; col <= last; col++) {
        final cell = sheet.cellOrNull(SmlCellRef(col, range.minRow));
        texts.add(cell == null ? '' : book.shownText(cell));
        numbers.add(cell?.asNumber);
      }
    } else {
      final last = math.min(
        math.min(range.maxRow, math.max(used.row, range.minRow)),
        range.minRow + _maxPoints - 1,
      );
      for (var row = range.minRow; row <= last; row++) {
        // Of labels in several columns, the last are those of the points.
        final cell = sheet.cellOrNull(SmlCellRef(range.maxCol, row));
        texts.add(cell == null ? '' : book.shownText(cell));
        numbers.add(cell?.asNumber);
      }
    }
    return (texts: texts, numbers: numbers);
  }
}

/// The table inside a chart, for charts with values of their own.
class _LocalTable {
  _LocalTable(this._rows);

  static _LocalTable? read(XmlElement? table) {
    if (table == null) return null;
    final rows = <List<(String, double?)>>[];
    void add(XmlElement parent) {
      for (final node in parent.childElements) {
        if (node.localName != 'table-row') {
          if (node.localName.contains('rows')) add(node);
          continue;
        }
        if (rows.length > OdsCharts._maxPoints) return;
        final row = <(String, double?)>[];
        for (final cell in node.childElements) {
          final count =
              int.tryParse(
                cell.getAttribute(
                      'number-columns-repeated',
                      namespaceUri: OdsCharts._table,
                    ) ??
                    '',
              ) ??
              1;
          final value = (
            cell
                .childrenNamed('p', namespaceUri: OdsCharts._text)
                .map((line) => line.text)
                .join('\n'),
            double.tryParse(
              cell.getAttribute('value', namespaceUri: OdsCharts._office) ?? '',
            ),
          );
          for (var i = 0; i < count && row.length < 1024; i++) {
            row.add(value);
          }
        }
        rows.add(row);
      }
    }

    add(table);
    return _LocalTable(rows);
  }

  final List<List<(String, double?)>> _rows;

  _Cells cells(SmlRange range) {
    final texts = <String>[];
    final numbers = <double?>[];
    for (var row = range.minRow; row <= range.maxRow; row++) {
      if (row >= _rows.length) break;
      for (var col = range.minCol; col <= range.maxCol; col++) {
        if (col >= _rows[row].length) break;
        final (text, number) = _rows[row][col];
        texts.add(text);
        numbers.add(number != null && number.isFinite ? number : null);
      }
    }
    return (address: null, texts: texts, numbers: numbers);
  }
}

/// Writes one native chart as a chart of ODF.
class _OdsChartWriter {
  _OdsChartWriter(
    this.book,
    this.sheet,
    this.chart,
    this.plot,
    this.groups, {
    required this.width,
    required this.height,
    required this.titled,
    required this.framed,
    this.ink,
  });

  final SmlWorkbook? book;
  final SmlWorksheet? sheet;
  final XmlElement chart;
  final XmlElement plot;
  final List<XmlElement> groups;
  final double width;
  final double height;
  final bool titled;
  final bool framed;

  /// The color of letters that have none of their own.
  final String? ink;

  final _styles = <String, String>{};
  static String _escape(String text) =>
      OfficeMarkup.escape(text).replaceAll('"', '&quot;');

  /// The columns of the inner table: the title of each, and its cells.
  final _columns = <(_Cells?, _Cells)>[];
  final _ranges = <String>{};
  late final bool _linked;

  static const _classes = {
    'barChart': 'bar',
    'bar3DChart': 'bar',
    'surfaceChart': 'bar',
    'surface3DChart': 'bar',
    'lineChart': 'line',
    'line3DChart': 'line',
    'stockChart': 'line',
    'areaChart': 'area',
    'area3DChart': 'area',
    'pieChart': 'circle',
    'pie3DChart': 'circle',
    'ofPieChart': 'circle',
    'doughnutChart': 'ring',
    'radarChart': 'radar',
    'scatterChart': 'scatter',
    'bubbleChart': 'bubble',
  };

  static String? _val(XmlElement? parent, String name) =>
      parent?.firstChild(name)?.getAttribute('val');

  static bool _on(XmlElement? parent, String name, {bool missing = false}) {
    final node = parent?.firstChild(name);
    if (node == null) return missing;
    final value = node.getAttribute('val');
    return value != '0' && value != 'false';
  }

  static double? _numberOf(XmlElement? parent, String name) {
    final value = double.tryParse(_val(parent, name) ?? '');
    return value != null && value.isFinite ? value : null;
  }

  String _styleName(Map<String, Map<String, String?>> properties) {
    final xml = StringBuffer();
    for (final MapEntry(key: kind, value: values) in properties.entries) {
      final set = [
        for (final MapEntry(:key, :value) in values.entries)
          if (value case final value?) '$key="${_escape(value)}"',
      ];
      if (set.isNotEmpty) {
        xml.write('<style:$kind-properties ${set.join(' ')}/>');
      }
    }
    return _styles.putIfAbsent('$xml', () => 'ch${_styles.length + 1}');
  }

  /// The color of the theme that a series without one of its own has.
  String _accent(int index) {
    final own = book?.styles?.themeColors ?? const <String>[];
    final theme = own.length < 10 ? SmlStyleSheet().themeColors : own;
    return '#${theme[4 + index % 6].toLowerCase()}';
  }

  String? _color(XmlElement? parent) {
    final fill = parent?.firstChild('solidFill');
    final rgb = _val(fill, 'srgbClr');
    if (rgb != null && RegExp(r'^[0-9A-Fa-f]{6}$').hasMatch(rgb)) {
      return '#${rgb.toLowerCase()}';
    }
    final scheme = RegExp(
      r'^accent([1-6])$',
    ).firstMatch(_val(fill, 'schemeClr') ?? '');
    if (scheme == null) return null;
    return _accent(int.parse(scheme.group(1)!) - 1);
  }

  /// The texts or numbers of [region], from the cells if they can be found.
  _Cells? _cells(XmlElement? region) {
    final source = region?.childElements.firstOrNull;
    if (source == null) return null;
    final place = SheetDrawingIo.seriesRange(source.firstChild('f')?.text);
    if (place != null) {
      final tab = place.sheet == null ? sheet : book?.sheetByName(place.sheet!);
      if (book case final book? when tab != null) {
        final name = "'${tab.name.replaceAll("'", "''")}'";
        final range = place.range;
        final values = OdsCharts.valuesOf(book, tab, range);
        return (
          address: '$name.${range.start.a1}:$name.${range.end.a1}',
          texts: values.texts,
          numbers: values.numbers,
        );
      }
    }
    var cache =
        source.firstChild('numCache') ??
        source.firstChild('strCache') ??
        source.firstChild('multiLvlStrCache') ??
        source;
    final count = (_numberOf(cache, 'ptCount') ?? 0).toInt();
    cache = cache.firstChild('lvl') ?? cache;
    final points = {
      for (final point in cache.childrenNamed('pt'))
        int.tryParse(point.getAttribute('idx') ?? '') ?? -1:
            point.firstChild('v')?.text ?? '',
      if (source.localName == 'v') 0: source.text,
    };
    final length = math.min(
      OdsCharts._maxPoints,
      math.max(count, points.keys.fold(0, (most, i) => math.max(most, i + 1))),
    );
    return (
      address: null,
      texts: [for (var i = 0; i < length; i++) points[i] ?? ''],
      numbers: [
        for (var i = 0; i < length; i++) double.tryParse(points[i] ?? ''),
      ],
    );
  }

  /// Adds a column to the inner table and tells where the cells of the chart
  /// are, and the cell with their title.
  ({String cells, String title}) _place(_Cells cells, [_Cells? title]) {
    final col = SmlCellRef(_columns.length, 0).a1.replaceFirst('1', '');
    _columns.add((title, cells));
    if (_linked) {
      _ranges.addAll([?cells.address, ?title?.address]);
      return (cells: cells.address ?? '', title: title?.address ?? '');
    }
    final last = math.max(cells.texts.length, 1) + 1;
    return (
      cells: 'local-table.${col}2:local-table.$col$last',
      title: title == null ? '' : 'local-table.${col}1:local-table.${col}1',
    );
  }

  String _title(XmlElement? title) {
    if (title == null) return '';
    final source = title.firstChild('tx');
    final lines =
        source
            ?.firstChild('rich')
            ?.childrenNamed('p')
            .map(
              (line) => [
                for (final run in line.childElements)
                  if (run.localName == 'r' || run.localName == 'fld')
                    run.firstChild('t')?.text ?? '',
              ].join(),
            )
            .toList() ??
        _cells(source)?.texts ??
        const <String>[];
    if (lines.every((line) => line.trim().isEmpty)) return '';
    final style = source
        ?.firstChild('rich')
        ?.firstChild('p')
        ?.firstChild('pPr')
        ?.firstChild('defRPr');
    final run = source
        ?.firstChild('rich')
        ?.firstChild('p')
        ?.firstChild('r')
        ?.firstChild('rPr');
    String? of(String name) =>
        run?.getAttribute(name) ?? style?.getAttribute(name);
    final name = _styleName({
      'text': _font(
        size: of('sz'),
        bold: of('b'),
        color: _color(run) ?? _color(style),
        fallback: title.parent == chart ? 14 : 10,
      ),
    });
    return '<chart:title chart:style-name="$name">'
        '${[for (final line in lines) '<text:p>${_escape(line)}</text:p>'].join()}'
        '</chart:title>';
  }

  Map<String, String?> _font({
    String? size,
    String? bold,
    String? color,
    double fallback = 10,
  }) {
    final points = (double.tryParse(size ?? '') ?? fallback * 100) / 100;
    final weight = bold == '1' || bold == 'true' ? 'bold' : null;
    return {
      'fo:color': color ?? (ink == null ? null : '#${ink!.toLowerCase()}'),
      for (final script in [
        'fo:font-size',
        'style:font-size-asian',
        'style:font-size-complex',
      ])
        script: '${_plain(points)}pt',
      for (final script in [
        'fo:font-weight',
        'style:font-weight-asian',
        'style:font-weight-complex',
      ])
        script: weight,
    };
  }

  static String _plain(double value) =>
      value == value.roundToDouble() && value.abs() < 1e15
      ? '${value.toInt()}'
      : '$value';

  /// The boxes and lines of a chart of prices.
  String _priceMarkers(XmlElement group) {
    final boxes = group.firstChild('upDownBars');
    String marker(String name, String? fill) =>
        '<chart:stock-$name chart:style-name="${_styleName({
          'graphic': {'draw:stroke': 'solid', 'svg:stroke-color': '#404040', 'draw:fill': fill == null ? null : 'solid', 'draw:fill-color': fill},
        })}"/>';
    String? color(String name) =>
        _color(boxes?.firstChild(name)?.firstChild('spPr'));
    return '${boxes == null ? '' : marker('gain-marker', color('upBars') ?? '#ffffff')}'
        '${boxes == null ? '' : marker('loss-marker', color('downBars') ?? '#404040')}'
        '${marker('range-line', null)}';
  }

  ({String xml, String ranges}) write() {
    bool filled(XmlElement group) =>
        group.localName == 'radarChart' &&
        _val(group, 'radarStyle') == 'filled';
    final last = groups.last.childrenNamed('ser');
    final prices =
        groups.last.localName == 'stockChart' &&
        (last.length == 3 || last.length == 4) &&
        (groups.length == 1 ||
            groups.length == 2 &&
                groups.first.localName == 'barChart' &&
                groups.first.childrenNamed('ser').length == 1);
    final kind = prices
        ? 'stock'
        : filled(groups.first)
        ? 'filled-radar'
        : _classes[groups.first.localName] ?? 'bar';
    final points = kind == 'scatter' || kind == 'bubble';
    final all = [
      for (final group in groups)
        for (final item
            in prices && group == groups.last
                ? OdsCharts._pricesSwapped(last)
                : group.childrenNamed('ser'))
          (group, item),
    ];
    _Cells? values(XmlElement item) => _cells(
      item.firstChild('val') ??
          item.firstChild('bubbleSize') ??
          item.firstChild('yVal'),
    );
    final categories = [
      for (final (_, item) in all)
        ?_cells(item.firstChild('cat') ?? item.firstChild('xVal')),
    ].firstOrNull;
    _linked = all.every((entry) {
      final (_, item) = entry;
      return values(item)?.address != null &&
          (item.firstChild('xVal') == null ||
              _cells(item.firstChild('xVal'))?.address != null) &&
          (item.firstChild('bubbleSize') == null ||
              _cells(item.firstChild('yVal'))?.address != null);
    });

    final categoryPlace = _place(
      categories ??
          (address: null, texts: const <String>[], numbers: const <double?>[]),
    ).cells;
    final series = StringBuffer();
    final second = <String>{};
    final axes = {
      for (final axis in plot.childElements) ?_val(axis, 'axId'): axis,
    };
    XmlElement? axisOf(XmlElement group, int index) =>
        axes[group
            .childrenNamed('axId')
            .elementAtOrNull(index)
            ?.getAttribute('val')];
    // The axes of a chart with points are alike, and otherwise named.
    XmlElement? categoryAxis(XmlElement group) => points
        ? axisOf(group, 0)
        : [
            axisOf(group, 0),
            axisOf(group, 1),
          ].nonNulls.where((axis) => axis.localName != 'valAx').firstOrNull;
    XmlElement? valueAxis(XmlElement group) => points
        ? axisOf(group, 1)
        : [
            axisOf(group, 0),
            axisOf(group, 1),
          ].nonNulls.where((axis) => axis.localName == 'valAx').firstOrNull;
    final firstValues = valueAxis(groups.first);
    XmlElement? secondValues;
    var smooth = false;
    for (final (index, (group, item)) in all.indexed) {
      final cells = values(item);
      if (cells == null) continue;
      final type = filled(group)
          ? 'filled-radar'
          : _classes[group.localName] ?? 'bar';
      final own = valueAxis(group);
      final secondary = own != null && own != firstValues;
      if (secondary) secondValues ??= own;
      final domains = [
        if (item.firstChild('bubbleSize') != null)
          ?_cells(item.firstChild('yVal')),
        ?_cells(item.firstChild('xVal')),
      ];
      final name =
          _cells(item.firstChild('tx')) ??
          (
            address: null,
            texts: ['Series ${index + 1}'],
            numbers: const <double?>[],
          );
      final domainXml = [
        for (final domain in domains)
          '<chart:domain table:cell-range-address='
              '"${_escape(_place(domain).cells)}"/>',
      ].join();
      final place = _place(cells, name);
      final line =
          type == 'line' ||
          type == 'scatter' ||
          group.localName == 'radarChart' && !filled(group);
      final properties = item.firstChild('spPr');
      final stroke = properties?.firstChild('ln');
      final symbol =
          _val(item.firstChild('marker'), 'symbol') ??
          (line &&
                  (type == 'scatter' ||
                      _val(group, 'radarStyle') == 'marker' ||
                      _on(group, 'marker'))
              ? 'auto'
              : 'none');
      if (type == 'line' && _on(item, 'smooth', missing: true) ||
          type == 'scatter' && _on(item, 'smooth')) {
        smooth = true;
      }
      final labels = item.firstChild('dLbls') ?? group.firstChild('dLbls');
      final percent = _on(labels, 'showPercent');
      final value = _on(labels, 'showVal');
      final width = double.tryParse(stroke?.getAttribute('w') ?? '');
      final strokeColor = _color(stroke) ?? (line ? _accent(index) : null);
      final fill = _color(properties) ?? _accent(index);
      final style = _styleName({
        'chart': {
          'chart:symbol-type': !line
              ? null
              : symbol == 'none'
              ? 'none'
              : 'automatic',
          'chart:data-label-number': percent && value
              ? 'value-and-percentage'
              : percent
              ? 'percentage'
              : value
              ? 'value'
              : 'none',
          'chart:data-label-text': _on(labels, 'showCatName') ? 'true' : null,
          'chart:link-data-style-to-source': 'true',
        },
        'graphic': line
            ? {
                'draw:stroke': stroke?.firstChild('noFill') != null
                    ? 'none'
                    : 'solid',
                'svg:stroke-width': width == null
                    ? '2.25pt'
                    : '${_plain(width / 12700)}pt',
                'svg:stroke-color': strokeColor,
                'draw:fill-color': strokeColor,
              }
            : {
                'draw:stroke': strokeColor == null ? 'none' : 'solid',
                'svg:stroke-color': strokeColor,
                'draw:fill': 'solid',
                'draw:fill-color': fill,
              },
        if (_defaults(labels)?.getAttribute('sz') case final size?)
          'text': _font(size: size, color: _color(_defaults(labels))),
      });
      final literal = _linked && place.title.isEmpty
          ? ' loext:label-string="${_escape('"${name.texts.firstOrNull ?? ''}"')}"'
          : '';
      if (secondary) second.add('y');
      series.write(
        '<chart:series chart:style-name="$style" '
        'chart:values-cell-range-address="${_escape(place.cells)}"'
        '${place.title.isEmpty ? literal : ' chart:label-cell-address="${_escape(place.title)}"'}'
        // Those of a ring are written like those of a pie.
        '${prices && group == groups.last ? '' : ' chart:class="chart:${type == 'ring' ? 'circle' : type}"'}'
        '${secondary ? ' chart:attached-axis="secondary-y"' : ''}>'
        '$domainXml${_points(item, cells.texts.length, line, varied: type == 'circle' || type == 'ring')}'
        '</chart:series>',
      );
    }

    final group = groups.first;
    final grouping = _val(group, 'grouping');
    final gap = _numberOf(group, 'gapWidth');
    final overlap = _numberOf(group, 'overlap');
    final round = kind == 'circle' || kind == 'ring';
    final plotStyle = _styleName({
      'chart': {
        'chart:vertical': _val(group, 'barDir') == 'bar' ? 'true' : null,
        'chart:japanese-candle-stick':
            prices && groups.last.firstChild('upDownBars') != null
            ? 'true'
            : null,
        'chart:stacked': grouping == 'stacked' ? 'true' : null,
        'chart:percentage': grouping == 'percentStacked' ? 'true' : null,
        'chart:three-dimensional': group.localName.contains('3D')
            ? 'true'
            : null,
        'chart:interpolation': smooth ? 'cubic-spline' : null,
        'chart:angle-offset': round
            ? _plain((90 - (_numberOf(group, 'firstSliceAng') ?? 0)) % 360)
            : null,
        'chart:include-hidden-cells': _on(chart, 'plotVisOnly', missing: true)
            ? 'false'
            : 'true',
        'chart:treat-empty-cells': switch (_val(chart, 'dispBlanksAs')) {
          'zero' => 'use-zero',
          'span' => 'ignore',
          _ => 'leave-gap',
        },
      },
    });
    final categoryXml =
        !_linked && categories != null || _linked && categoryPlace.isNotEmpty
        ? '<chart:categories table:cell-range-address='
              '"${_escape(categoryPlace)}"/>'
        : '';
    final none = _styleName({
      'graphic': {'draw:stroke': 'none', 'draw:fill': 'none'},
    });
    final plotXml = StringBuffer(
      '<chart:plot-area chart:style-name="$plotStyle">'
      '${_axis('x', 'primary-x', categoryAxis(group), hidden: round, reverse: group.localName == 'radarChart', between: kind == 'line' && _val(firstValues, 'crossBetween') != 'midCat' || kind == 'area' && _val(firstValues, 'crossBetween') == 'between', categories: points ? '' : categoryXml)}'
      // Slices follow each other clockwise.
      '${_axis('y', 'primary-y', firstValues, hidden: round, reverse: round, gap: gap, overlap: overlap)}'
      '${second.isEmpty ? '' : _axis('y', 'secondary-y', secondValues)}'
      '$series${prices ? _priceMarkers(groups.last) : ''}'
      '<chart:wall chart:style-name="$none"/>'
      '<chart:floor chart:style-name="$none"/></chart:plot-area>',
    );
    final legend = chart.firstChild('legend');
    final legendXml = legend == null
        ? ''
        : '<chart:legend chart:legend-position="${switch (_val(legend, 'legendPos')) {
            'l' => 'start',
            't' => 'top',
            'b' => 'bottom',
            'tr' => 'top-end',
            _ => 'end',
          }}" chart:style-name="${_styleName({
            'graphic': {'draw:stroke': 'none', 'draw:fill': 'none'},
            'text': _font(size: _defaults(legend)?.getAttribute('sz'), color: _color(_defaults(legend))),
          })}"/>';
    final title = titled ? _title(chart.firstChild('title')) : '';
    final frame = _styleName({
      'graphic': framed
          ? {
              'draw:stroke': 'solid',
              'svg:stroke-color': '#d9d9d9',
              'draw:fill': 'solid',
              'draw:fill-color': '#ffffff',
            }
          : {'draw:stroke': 'none', 'draw:fill': 'none'},
    });
    String size(double points) =>
        '${(points / 72 * 2.54).toStringAsFixed(3)}cm';
    final body =
        '<chart:chart svg:width="${size(width)}" svg:height="${size(height)}" '
        'xlink:href=".." xlink:type="simple" chart:class="chart:$kind" '
        'chart:style-name="$frame">$title$legendXml$plotXml${_innerTable()}'
        '</chart:chart>';
    final styles = [
      for (final MapEntry(key: xml, value: name) in _styles.entries)
        '<style:style style:name="$name" style:family="chart">$xml</style:style>',
    ].join();
    return (
      xml:
          '<?xml version="1.0" encoding="UTF-8"?>\n'
          '<office:document-content '
          'xmlns:office="${OdsCharts._office}" xmlns:style="${OdsCharts._style}" '
          'xmlns:text="${OdsCharts._text}" xmlns:table="${OdsCharts._table}" '
          'xmlns:draw="${OdsCharts._drawing}" xmlns:svg="${OdsCharts._svg}" '
          'xmlns:chart="${OdsCharts._chart}" xmlns:loext="${OdsCharts._loext}" '
          'xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0" '
          'xmlns:xlink="http://www.w3.org/1999/xlink" office:version="1.3">'
          '<office:automatic-styles>$styles</office:automatic-styles>'
          '<office:body><office:chart>$body</office:chart></office:body>'
          '</office:document-content>',
      ranges: _ranges.join(' '),
    );
  }

  static XmlElement? _defaults(XmlElement? node) => node
      ?.firstChild('txPr')
      ?.firstChild('p')
      ?.firstChild('pPr')
      ?.firstChild('defRPr');

  String _axis(
    String dimension,
    String name,
    XmlElement? axis, {
    bool hidden = false,
    bool reverse = false,
    bool between = false,
    double? gap,
    double? overlap,
    String categories = '',
  }) {
    final off = hidden || axis == null || _on(axis, 'delete');
    final scaling = axis?.firstChild('scaling');
    final minimum = _numberOf(scaling, 'min');
    final maximum = _numberOf(scaling, 'max');
    final unit = _numberOf(axis, 'majorUnit');
    final style = _styleName({
      'chart': {
        'chart:display-label': '${!off && _val(axis, 'tickLblPos') != 'none'}',
        'chart:visible': '${!off}',
        'chart:logarithmic': '${scaling?.firstChild('logBase') != null}',
        'chart:minimum': minimum == null ? null : _plain(minimum),
        'chart:maximum': maximum == null ? null : _plain(maximum),
        'chart:interval-major': unit == null ? null : _plain(unit),
        'chart:gap-width': gap == null ? null : _plain(gap),
        'chart:overlap': overlap == null ? null : _plain(overlap),
        'chart:reverse-direction':
            '${reverse || _val(scaling, 'orientation') == 'maxMin'}',
        'chart:link-data-style-to-source': 'true',
        'chart:axis-position': name == 'secondary-y' ? 'end' : '0',
        'loext:major-origin': between ? '0.5' : null,
      },
      'graphic': {
        'svg:stroke-color':
            _color(axis?.firstChild('spPr')?.firstChild('ln')) ?? '#878787',
      },
      'text': _font(
        size: _defaults(axis)?.getAttribute('sz'),
        color: _color(_defaults(axis)),
      ),
    });
    final grid = [
      for (final (kind, tag) in [
        ('major', 'majorGridlines'),
        ('minor', 'minorGridlines'),
      ])
        if (axis?.firstChild(tag) case final lines? when !hidden)
          '<chart:grid chart:style-name="${_styleName({
            'graphic': {'svg:stroke-color': _color(lines.firstChild('spPr')?.firstChild('ln')) ?? '#${ChartDisplay.gridColorFor(ink).toLowerCase()}'},
          })}" chart:class="$kind"/>',
    ].join();
    return '<chart:axis chart:dimension="$dimension" chart:name="$name" '
        'chart:style-name="$style">'
        '${_title(axis?.firstChild('title'))}$categories$grid</chart:axis>';
  }

  /// The points of [item] with a color of their own.
  String _points(
    XmlElement item,
    int count,
    bool line, {
    required bool varied,
  }) {
    final colors = <int, String>{
      for (final point in item.childrenNamed('dPt'))
        (_numberOf(point, 'idx') ?? -1).toInt(): ?_color(
          point.firstChild('spPr'),
        ),
    };
    if (varied) {
      for (var i = 0; i < count; i++) {
        colors[i] ??= _accent(i);
      }
    }
    if (colors.isEmpty || line) {
      return count == 0 ? '' : '<chart:data-point chart:repeated="$count"/>';
    }
    return [
      for (var i = 0; i < count; i++)
        if (colors[i] case final color?)
          '<chart:data-point chart:style-name="${_styleName({
            'graphic': {'draw:fill': 'solid', 'draw:fill-color': color},
          })}"/>'
        else
          '<chart:data-point/>',
    ].join();
  }

  String _innerTable() {
    final rows = _columns.fold(
      0,
      (most, column) => math.max(most, column.$2.texts.length),
    );
    String text(String value) => value.isEmpty
        ? '<table:table-cell><text:p/></table:table-cell>'
        : '<table:table-cell office:value-type="string">'
              '<text:p>${_escape(value)}</text:p></table:table-cell>';
    String cell(int column, int row) {
      final cells = _columns[column].$2;
      if (row >= cells.texts.length) return text('');
      final number = cells.numbers[row];
      if (column == 0) return text(cells.texts[row]);
      if (number == null) return text('');
      return '<table:table-cell office:value-type="float" '
          'office:value="${_plain(number)}">'
          '<text:p>${_plain(number)}</text:p></table:table-cell>';
    }

    return '<table:table table:name="local-table">'
        '<table:table-header-columns><table:table-column/>'
        '</table:table-header-columns><table:table-columns>'
        '<table:table-column table:number-columns-repeated="${math.max(1, _columns.length - 1)}"/>'
        '</table:table-columns><table:table-header-rows><table:table-row>'
        '${[for (final (title, _) in _columns) text(title?.texts.firstOrNull ?? '')].join()}'
        '</table:table-row></table:table-header-rows><table:table-rows>'
        '${[
          for (var row = 0; row < rows; row++) '<table:table-row>${[for (var column = 0; column < _columns.length; column++) cell(column, row)].join()}</table:table-row>',
        ].join()}'
        '</table:table-rows></table:table>';
  }
}
