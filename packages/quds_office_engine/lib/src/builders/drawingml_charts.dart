import '../visual/drawingml_visual_io.dart';
import '../visual/office_visual.dart';
import 'office_document_theme.dart';
import 'office_markup.dart';

/// Enum ChartKind.
enum ChartKind {
  pie,
  donut,
  bar,
  line,
  area,
  stackedBar,
  percentStackedBar,
  stackedArea,
  scatter,
  bubble,
  radar,
  combo,
}

/// A chart series bound to worksheet cells. [valuesRef] and [nameRef] are
/// absolute references such as `'Sales'!$B$2:$B$4`; [values] is the cache.
typedef LinkedChartSeries = ({
  String name,
  String? nameRef,
  String valuesRef,
  List<double?> values,
});

/// Where the points of a series are, if they do not share it with the others:
/// their cells and values on the axis below, and the sizes of bubbles. What is
/// null is not there, and values without cells have an empty reference.
typedef LinkedChartPoints = ({
  String? xRef,
  List<double?> x,
  String? sizesRef,
  List<double?> sizes,
});

/// How [DrawingmlCharts.linked] draws one series.
class LinkedSeriesLook {
  /// LinkedSeriesLook API.
  const LinkedSeriesLook({
    this.color,
    this.pointColors = const [],
    this.line = false,
    this.secondary = false,
    this.stroke = true,
    this.marker = false,
    this.smooth = false,
    this.showValue = false,
    this.showPercent = false,
    this.showCategory = false,
  });

  /// Six hexadecimal digits, or null for the color of the palette.
  final String? color;

  /// The colors of single points, such as the slices of a pie.
  final List<String?> pointColors;

  /// Drawn as a line in a chart of columns.
  final bool line;

  /// Measured on the second value axis.
  final bool secondary;

  /// Whether the points of a line are connected, and shown.
  final bool stroke;
  final bool marker;
  final bool smooth;

  /// What the points are labeled with.
  final bool showValue;
  final bool showPercent;
  final bool showCategory;
}

/// The limits of the value axis of a chart.
typedef ChartAxisScale = ({double? minimum, double? maximum, double? unit});

/// DrawingML chart parts shared by Word and PowerPoint.
abstract final class DrawingmlCharts {
  static const _linkedPalette = <String>[
    '4472C4',
    'ED7D31',
    'A5A5A5',
    'FFC000',
    '5B9BD5',
    '70AD47',
    '264478',
    '9E480E',
    '636363',
    '997300',
  ];

  /// A spreadsheet chart whose series reference worksheet cells, so the
  /// consuming application recalculates it from the sheet.
  ///
  /// [kind] is one of bar, stackedBar, percentStackedBar, line, area,
  /// stackedArea, pie, donut or scatter. [categoriesRef] holds the category
  /// labels ([categories] is its cache); for scatter it holds the x values
  /// ([xValues] is the cache). Without it, points are numbered from 1.
  /// [points] has other places for the points of some series, and the sizes of
  /// bubbles.
  static String linked({
    required ChartKind kind,
    required String title,
    required List<LinkedChartSeries> series,
    String? categoriesRef,
    List<String> categories = const <String>[],
    List<double?> xValues = const <double?>[],
    bool horizontal = false,
    List<LinkedSeriesLook> looks = const [],
    ChartDisplay? display,
    ChartAxisScale? scale,
    String? stacking,
    String blanks = 'gap',
    double? titleSize,
    bool filled = false,
    bool prices = false,
    ChartAxisScale? secondScale,
    String? categoryFormat,
    List<LinkedChartPoints> points = const [],
  }) {
    const supported = {
      ChartKind.bar,
      ChartKind.stackedBar,
      ChartKind.percentStackedBar,
      ChartKind.line,
      ChartKind.area,
      ChartKind.stackedArea,
      ChartKind.pie,
      ChartKind.donut,
      ChartKind.scatter,
      ChartKind.radar,
    };
    if (!supported.contains(kind)) {
      throw ArgumentError.value(kind, 'kind', 'Unsupported linked chart');
    }
    if (series.isEmpty) throw ArgumentError('A chart needs a series');
    final escape = OfficeMarkup.escape;
    String number(double value) =>
        value == value.roundToDouble() && value.abs() < 1e15
        ? value.toInt().toString()
        : value.toString();
    String numRef(
      String ref,
      List<double?> values, [
      String format = 'General',
    ]) {
      final cache = ref.isEmpty ? 'numLit' : 'numCache';
      final buf = StringBuffer(
        '${ref.isEmpty ? '' : '<c:numRef><c:f>${escape(ref)}</c:f>'}<c:$cache>'
        '<c:formatCode>${escape(format)}</c:formatCode>'
        '<c:ptCount val="${values.length}"/>',
      );
      for (var i = 0; i < values.length; i++) {
        final value = values[i];
        if (value == null || !value.isFinite) continue;
        buf.write('<c:pt idx="$i"><c:v>${number(value)}</c:v></c:pt>');
      }
      buf.write('</c:$cache>${ref.isEmpty ? '' : '</c:numRef>'}');
      return buf.toString();
    }

    String strRef(String ref, List<String> values) {
      final cache = ref.isEmpty ? 'strLit' : 'strCache';
      final buf = StringBuffer(
        '${ref.isEmpty ? '' : '<c:strRef><c:f>${escape(ref)}</c:f>'}<c:$cache>'
        '<c:ptCount val="${values.length}"/>',
      );
      for (var i = 0; i < values.length; i++) {
        buf.write('<c:pt idx="$i"><c:v>${escape(values[i])}</c:v></c:pt>');
      }
      buf.write('</c:$cache>${ref.isEmpty ? '' : '</c:strRef>'}');
      return buf.toString();
    }

    String fill(String color) =>
        '<a:solidFill><a:srgbClr val="$color"/></a:solidFill>';
    String outline(String color) =>
        '<c:spPr><a:ln w="9525">${fill(color)}</a:ln></c:spPr>';
    final pie = kind == ChartKind.pie || kind == ChartKind.donut;
    final scatter = kind == ChartKind.scatter;
    final bubbles = scatter && points.any((item) => item.sizesRef != null);
    final bar =
        kind == ChartKind.bar ||
        kind == ChartKind.stackedBar ||
        kind == ChartKind.percentStackedBar;
    const plain = LinkedSeriesLook();
    LinkedSeriesLook lookOf(int index) =>
        index < looks.length ? looks[index] : plain;
    // Prices can lie over columns with their volumes.
    bool isPrice(LinkedSeriesLook look) =>
        prices && (kind == ChartKind.line || look.line);
    final priceCount = [
      for (var s = 0; s < series.length; s++)
        if (isPrice(lookOf(s))) s,
    ].length;
    // Series that are drawn alike, on the same axes, are in one group.
    final groups = <(bool, bool), StringBuffer>{};
    for (var s = 0; s < series.length; s++) {
      final item = series[s];
      final look = lookOf(s);
      final line =
          kind == ChartKind.line ||
          kind == ChartKind.radar && !filled ||
          look.line;
      final secondary =
          look.secondary && !pie && !scatter && kind != ChartKind.radar;
      final serXml = groups.putIfAbsent((
        look.line,
        secondary,
      ), StringBuffer.new);
      final color = look.color ?? _linkedPalette[s % _linkedPalette.length];
      final nameRef = item.nameRef;
      serXml.write(
        '<c:ser><c:idx val="$s"/><c:order val="$s"/><c:tx>'
        '${nameRef == null ? '<c:v>${escape(item.name)}</c:v>' : strRef(nameRef, [item.name])}'
        '</c:tx>',
      );
      if (isPrice(look)) {
        // Without boxes the last price needs a mark.
        final mark = s == series.length - 1 && priceCount < 4;
        serXml
          ..write('<c:spPr><a:ln w="28575"><a:noFill/></a:ln></c:spPr>')
          ..write(
            mark
                ? '<c:marker><c:symbol val="dot"/><c:size val="5"/><c:spPr>'
                      '${fill('404040')}<a:ln w="9525">${fill('404040')}</a:ln>'
                      '</c:spPr></c:marker>'
                : '<c:marker><c:symbol val="none"/></c:marker>',
          );
      } else if (line || scatter && !bubbles) {
        serXml.write(
          look.stroke
              ? '<c:spPr><a:ln w="28575" cap="rnd">${fill(color)}'
                    '${scatter ? '' : '<a:round/>'}</a:ln></c:spPr>'
              : '<c:spPr><a:ln w="28575"><a:noFill/></a:ln></c:spPr>',
        );
        serXml.write(
          scatter || look.marker
              ? '<c:marker><c:symbol val="circle"/><c:size val="5"/>'
                    '<c:spPr>${fill(color)}</c:spPr></c:marker>'
              : '<c:marker><c:symbol val="none"/></c:marker>',
        );
      } else if (!pie) {
        serXml.write('<c:spPr>${fill(color)}</c:spPr>');
        if (bar || bubbles) {
          serXml.write('<c:invertIfNegative val="0"/>');
        }
        for (final (i, point) in look.pointColors.indexed) {
          if (point == null || point == color) continue;
          serXml.write(
            '<c:dPt><c:idx val="$i"/><c:bubble3D val="0"/>'
            '<c:spPr>${fill(point)}</c:spPr></c:dPt>',
          );
        }
      } else {
        for (var i = 0; i < item.values.length; i++) {
          serXml.write(
            '<c:dPt><c:idx val="$i"/><c:bubble3D val="0"/><c:spPr>'
            '${fill(look.pointColors.elementAtOrNull(i) ?? _linkedPalette[i % _linkedPalette.length])}'
            '<a:ln w="19050">${fill('FFFFFF')}</a:ln></c:spPr></c:dPt>',
          );
        }
      }
      if (look.showValue || look.showPercent || look.showCategory) {
        String flag(bool value) => value ? '1' : '0';
        serXml.write(
          '<c:dLbls><c:showLegendKey val="0"/>'
          '<c:showVal val="${flag(look.showValue)}"/>'
          '<c:showCatName val="${flag(look.showCategory)}"/>'
          '<c:showSerName val="0"/>'
          '<c:showPercent val="${flag(look.showPercent)}"/>'
          '<c:showBubbleSize val="0"/></c:dLbls>',
        );
      }
      final categoryRef = categoriesRef;
      if (scatter) {
        final own = points.elementAtOrNull(s);
        final xRef = own?.xRef ?? categoryRef;
        if (xRef != null) {
          final x = own?.xRef == null ? xValues : own!.x;
          serXml.write(
            '<c:xVal>${numRef(xRef, x, categoryFormat ?? 'General')}</c:xVal>',
          );
        }
        serXml.write('<c:yVal>${numRef(item.valuesRef, item.values)}</c:yVal>');
        if (own?.sizesRef case final sizes?) {
          serXml.write(
            '<c:bubbleSize>${numRef(sizes, own!.sizes)}</c:bubbleSize>',
          );
        }
        serXml.write(
          bubbles
              ? '<c:bubble3D val="0"/>'
              : '<c:smooth val="${look.smooth ? 1 : 0}"/>',
        );
      } else {
        if (categoryRef != null) {
          serXml.write(
            '<c:cat>${categoryFormat == null ? strRef(categoryRef, categories) : numRef(categoryRef, xValues, categoryFormat)}</c:cat>',
          );
        }
        serXml.write('<c:val>${numRef(item.valuesRef, item.values)}</c:val>');
        if (line && kind != ChartKind.radar) {
          serXml.write('<c:smooth val="${look.smooth ? 1 : 0}"/>');
        }
      }
      serXml.write('</c:ser>');
    }
    final grouping =
        stacking ??
        switch (kind) {
          ChartKind.stackedBar || ChartKind.stackedArea => 'stacked',
          ChartKind.percentStackedBar => 'percentStacked',
          ChartKind.bar => 'clustered',
          _ => 'standard',
        };
    String heading(String text, {double size = 1000}) => text.trim().isEmpty
        ? ''
        : '<c:title><c:tx><c:rich><a:bodyPr/><a:lstStyle/><a:p><a:pPr>'
              '<a:defRPr sz="${size.round()}" b="0"/></a:pPr><a:r>'
              '<a:rPr lang="en-US"/><a:t>${escape(text)}</a:t></a:r></a:p>'
              '</c:rich></c:tx><c:overlay val="0"/></c:title>';
    final hidden = display?.showAxes == false;
    String axis(
      String tag,
      String id,
      String cross,
      String position, {
      bool second = false,
    }) {
      final value = tag == 'valAx' && (id != '500000001' || second);
      final limits = !value ? null : (second ? secondScale : scale);
      final lines =
          tag == 'valAx' &&
          !second &&
          (position == 'l' || !scatter && position == 'b') &&
          (display?.showGridlines ?? true);
      final orientation =
          '${limits?.maximum == null ? '' : '<c:max val="${number(limits!.maximum!)}"/>'}'
          '${limits?.minimum == null ? '' : '<c:min val="${number(limits!.minimum!)}"/>'}';
      final text = second
          ? ''
          : (value ? display?.valueTitle : display?.categoryTitle) ?? '';
      return '<c:$tag><c:axId val="$id"/>'
          '<c:scaling><c:orientation val="minMax"/>$orientation</c:scaling>'
          '<c:delete val="${hidden || second && !value ? 1 : 0}"/>'
          '<c:axPos val="$position"/>'
          '${lines ? '<c:majorGridlines>${outline('D9D9D9')}</c:majorGridlines>' : ''}${heading(text)}'
          '${value && grouping == 'percentStacked' ? '<c:numFmt formatCode="0%" sourceLinked="0"/>' : '<c:numFmt formatCode="${OfficeMarkup.escapeAttr(value ? 'General' : categoryFormat ?? 'General')}" sourceLinked="1"/>'}'
          '<c:majorTickMark val="out"/><c:minorTickMark val="none"/>'
          '<c:tickLblPos val="nextTo"/>${outline('BFBFBF')}'
          '<c:crossAx val="$cross"/>'
          '<c:crosses val="${second && value ? 'max' : 'autoZero'}"/>'
          '${tag == 'catAx' ? '<c:auto val="${categoryFormat == null ? 1 : 0}"/><c:lblAlgn val="ctr"/>'
                    '<c:lblOffset val="100"/><c:noMultiLvlLbl val="0"/>' : '<c:crossBetween val="${scatter ? 'midCat' : 'between'}"/>'}'
          '${limits?.unit == null ? '' : '<c:majorUnit val="${number(limits!.unit!)}"/>'}'
          '</c:$tag>';
    }

    final plot = StringBuffer();
    for (final MapEntry(key: (asLine, second), value: serXml)
        in groups.entries) {
      final axes =
          '<c:axId val="50000000${second ? 3 : 1}"/>'
          '<c:axId val="50000000${second ? 4 : 2}"/>';
      final edge = '<a:ln w="9525">${fill('404040')}<a:round/></a:ln></c:spPr>';
      plot.write(switch (kind) {
        _ when prices && (asLine || kind == ChartKind.line) =>
          '<c:stockChart>$serXml<c:hiLowLines><c:spPr>$edge</c:hiLowLines>'
              '${priceCount < 4 ? '' : '<c:upDownBars><c:gapWidth val="150"/>'
                        '<c:upBars><c:spPr>${fill('FFFFFF')}$edge</c:upBars>'
                        '<c:downBars><c:spPr>${fill('404040')}$edge</c:downBars>'
                        '</c:upDownBars>'}'
              '$axes</c:stockChart>',
        _ when asLine =>
          '<c:lineChart><c:grouping val="standard"/><c:varyColors val="0"/>'
              '$serXml<c:marker val="1"/>$axes</c:lineChart>',
        ChartKind.pie =>
          '<c:pieChart><c:varyColors val="1"/>$serXml'
              '<c:firstSliceAng val="${display?.firstSliceAng ?? 0}"/>'
              '</c:pieChart>',
        ChartKind.donut =>
          '<c:doughnutChart><c:varyColors val="1"/>$serXml'
              '<c:firstSliceAng val="${display?.firstSliceAng ?? 0}"/>'
              '<c:holeSize val="${display?.holeSize ?? 50}"/>'
              '</c:doughnutChart>',
        ChartKind.line =>
          '<c:lineChart><c:grouping val="$grouping"/><c:varyColors val="0"/>'
              '$serXml<c:marker val="1"/>$axes</c:lineChart>',
        ChartKind.radar =>
          '<c:radarChart><c:radarStyle val="${filled ? 'filled' : 'marker'}"/>'
              '<c:varyColors val="0"/>$serXml$axes</c:radarChart>',
        ChartKind.area || ChartKind.stackedArea =>
          '<c:areaChart><c:grouping val="$grouping"/><c:varyColors val="0"/>'
              '$serXml$axes</c:areaChart>',
        ChartKind.scatter when bubbles =>
          '<c:bubbleChart><c:varyColors val="0"/>$serXml'
              '<c:bubbleScale val="100"/><c:showNegBubbles val="0"/>'
              '$axes</c:bubbleChart>',
        ChartKind.scatter =>
          '<c:scatterChart><c:scatterStyle val="lineMarker"/>'
              '<c:varyColors val="0"/>$serXml$axes</c:scatterChart>',
        _ =>
          '<c:barChart><c:barDir val="${horizontal ? 'bar' : 'col'}"/>'
              '<c:grouping val="$grouping"/><c:varyColors val="0"/>$serXml'
              '<c:gapWidth val="${display?.gapWidth ?? 150}"/>'
              '${grouping == 'clustered' ? '' : '<c:overlap val="100"/>'}'
              '$axes</c:barChart>',
      });
    }
    if (!pie) {
      plot
        ..write(
          axis(
            scatter ? 'valAx' : 'catAx',
            '500000001',
            '500000002',
            horizontal ? 'l' : 'b',
          ),
        )
        ..write(
          axis('valAx', '500000002', '500000001', horizontal ? 'b' : 'l'),
        );
      if (groups.keys.any((group) => group.$2)) {
        plot
          ..write(
            axis(
              'catAx',
              '500000003',
              '500000004',
              horizontal ? 'l' : 'b',
              second: true,
            ),
          )
          ..write(
            axis(
              'valAx',
              '500000004',
              '500000003',
              horizontal ? 't' : 'r',
              second: true,
            ),
          );
      }
    }
    final hasTitle = title.trim().isNotEmpty;
    final titleXml = heading(title, size: (titleSize ?? 14) * 100);
    final legend = display?.showLegend ?? (series.length > 1 || pie)
        ? '<c:legend><c:legendPos val="${display != null
                  ? DrawingmlVisualIo.legendPosXml(display.legendPos)
                  : pie
                  ? 'r'
                  : 'b'}"/>'
              '<c:overlay val="0"/></c:legend>'
        : '';
    return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<c:chartSpace xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart" '
        'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '<c:date1904 val="0"/><c:lang val="en-US"/><c:roundedCorners val="0"/>'
        '<c:chart>$titleXml<c:autoTitleDeleted val="${hasTitle ? 0 : 1}"/>'
        '<c:plotArea><c:layout/>$plot</c:plotArea>$legend'
        '<c:plotVisOnly val="${display?.showHidden ?? false ? 0 : 1}"/>'
        '<c:dispBlanksAs val="$blanks"/></c:chart>'
        '</c:chartSpace>';
  }

  /// pie API.
  static String pie({
    required String title,
    required List<ChartPoint> series,
    required bool rtl,
    String titleColor = '2E75B6',
    OfficeDocumentTheme? theme,
    ChartDisplay? display,
  }) {
    return singleSeries(
      title: title,
      points: series,
      rtl: rtl,
      titleColor: titleColor,
      kind: ChartKind.pie,
      theme: theme,
      display: display,
    );
  }

  /// donut API.
  static String donut({
    required String title,
    required List<ChartPoint> series,
    required bool rtl,
    String titleColor = '2E75B6',
    int holeSize = 50,
    OfficeDocumentTheme? theme,
    ChartDisplay? display,
  }) {
    return singleSeries(
      title: title,
      points: series,
      rtl: rtl,
      titleColor: titleColor,
      kind: ChartKind.donut,
      holeSize: holeSize,
      theme: theme,
      display: display,
    );
  }

  /// bar API.
  static String bar({
    required String title,
    required List<ChartPoint> series,
    required bool rtl,
    bool horizontal = true,
    String titleColor = '2E75B6',
    OfficeDocumentTheme? theme,
    ChartDisplay? display,
  }) {
    return singleSeries(
      title: title,
      points: series,
      rtl: rtl,
      titleColor: titleColor,
      kind: ChartKind.bar,
      horizontal: horizontal,
      theme: theme,
      display: display,
    );
  }

  /// line API.
  static String line({
    required String title,
    required List<ChartSeries> series,
    required bool rtl,
    bool markers = true,
    String titleColor = '2E75B6',
    OfficeDocumentTheme? theme,
    ChartDisplay? display,
  }) {
    return multiSeries(
      title: title,
      series: series,
      rtl: rtl,
      titleColor: titleColor,
      kind: ChartKind.line,
      markers: markers,
      theme: theme,
      display: display,
    );
  }

  /// area API.
  static String area({
    required String title,
    required List<ChartSeries> series,
    required bool rtl,
    String titleColor = '2E75B6',
    OfficeDocumentTheme? theme,
    ChartDisplay? display,
  }) {
    return multiSeries(
      title: title,
      series: series,
      rtl: rtl,
      titleColor: titleColor,
      kind: ChartKind.area,
      theme: theme,
      display: display,
    );
  }

  /// stackedBar API.
  static String stackedBar({
    required String title,
    required List<ChartSeries> series,
    required bool rtl,
    bool horizontal = false,
    String titleColor = '2E75B6',
    OfficeDocumentTheme? theme,
    ChartDisplay? display,
  }) {
    return multiSeries(
      title: title,
      series: series,
      rtl: rtl,
      titleColor: titleColor,
      kind: ChartKind.stackedBar,
      horizontal: horizontal,
      theme: theme,
      display: display,
    );
  }

  /// singleSeries API.
  static String singleSeries({
    required String title,
    required List<ChartPoint> points,
    required bool rtl,
    required ChartKind kind,
    String titleColor = '2E75B6',
    bool horizontal = false,
    int holeSize = 50,
    OfficeDocumentTheme? theme,
    ChartDisplay? display,
  }) {
    final List<ChartPoint> filtered = _filterPoints(points, theme);
    if (filtered.isEmpty) {
      return _emptyChart();
    }
    return _emit(
      title: title,
      rtl: rtl,
      titleColor: theme?.palette.primary ?? titleColor,
      kind: kind,
      horizontal: horizontal,
      holeSize: holeSize,
      categories: <String>[for (final ChartPoint p in filtered) p.label],
      series: <({String name, String color, List<double> values})>[
        (
          name: title,
          color: filtered.first.color,
          values: <double>[for (final ChartPoint p in filtered) p.value],
        ),
      ],
      pointColors: <String>[for (final ChartPoint p in filtered) p.color],
      markers: false,
      display: display,
    );
  }

  /// multiSeries API.
  static String multiSeries({
    required String title,
    required List<ChartSeries> series,
    required bool rtl,
    required ChartKind kind,
    String titleColor = '2E75B6',
    bool horizontal = false,
    bool markers = false,
    List<bool> lines = const <bool>[],
    List<bool> secondary = const <bool>[],
    OfficeDocumentTheme? theme,
    ChartDisplay? display,
  }) {
    final List<String> categories = <String>[];
    for (final ChartSeries s in series) {
      for (final ChartPoint p in s.points) {
        if (p.value.isFinite && p.label.trim().isNotEmpty) {
          if (!categories.contains(p.label.trim())) {
            categories.add(p.label.trim());
          }
        }
      }
    }
    final List<({String name, String color, List<double> values})> rows =
        <({String name, String color, List<double> values})>[];
    for (int i = 0; i < series.length; i++) {
      final ChartSeries s = series[i];
      final List<ChartPoint> pts = _filterPoints(s.points, theme);
      if (pts.isEmpty) {
        continue;
      }
      final Map<String, double> byLabel = <String, double>{
        for (final ChartPoint p in pts) p.label: p.value,
      };
      rows.add((
        name: s.name.trim().isEmpty ? 'Series ${i + 1}' : s.name.trim(),
        color: OfficeMarkup.srgb(
          s.color ?? theme?.colorAt(i) ?? pts.first.color,
        ),
        values: <double>[
          for (final String cat in categories) byLabel[cat] ?? 0,
        ],
      ));
    }
    if (rows.isEmpty || categories.isEmpty) {
      return _emptyChart();
    }
    return _emit(
      title: title,
      rtl: rtl,
      titleColor: theme?.palette.primary ?? titleColor,
      kind: kind,
      horizontal: horizontal,
      holeSize: 50,
      categories: categories,
      series: rows,
      pointColors: const <String>[],
      markers: markers,
      lines: lines,
      secondary: secondary,
      display: display,
    );
  }

  /// Scatter or bubble chart. Each point's [ChartPoint.x] is the X value
  /// (the category index when it is null) and [ChartPoint.value] is Y.
  static String xy({
    required String title,
    required List<ChartSeries> series,
    required bool rtl,
    required bool bubble,
    String titleColor = '404040',
    OfficeDocumentTheme? theme,
    ChartDisplay? display,
  }) {
    final ChartDisplay view = display ?? ChartDisplay();
    final StringBuffer serXml = StringBuffer();
    var s = 0;
    for (final ChartSeries seriesItem in series) {
      final List<ChartPoint> pts = <ChartPoint>[
        for (final ChartPoint p in seriesItem.points)
          if (p.value.isFinite) p,
      ];
      if (pts.isEmpty) {
        continue;
      }
      final String color = OfficeMarkup.srgb(
        seriesItem.color ?? theme?.colorAt(s) ?? pts.first.color,
      );
      final StringBuffer xLit = StringBuffer(
        '<c:numLit><c:formatCode>General</c:formatCode>'
        '<c:ptCount val="${pts.length}"/>',
      );
      final StringBuffer yLit = StringBuffer(
        '<c:numLit><c:formatCode>General</c:formatCode>'
        '<c:ptCount val="${pts.length}"/>',
      );
      final StringBuffer zLit = StringBuffer(
        '<c:numLit><c:formatCode>General</c:formatCode>'
        '<c:ptCount val="${pts.length}"/>',
      );
      for (int i = 0; i < pts.length; i++) {
        final double x = pts[i].x ?? (i + 1).toDouble();
        xLit.write('<c:pt idx="$i"><c:v>$x</c:v></c:pt>');
        yLit.write('<c:pt idx="$i"><c:v>${pts[i].value}</c:v></c:pt>');
        zLit.write('<c:pt idx="$i"><c:v>${pts[i].size ?? 1}</c:v></c:pt>');
      }
      xLit.write('</c:numLit>');
      yLit.write('</c:numLit>');
      zLit.write('</c:numLit>');
      final String name = seriesItem.name.trim().isEmpty
          ? 'Series ${s + 1}'
          : seriesItem.name.trim();
      serXml.write(
        '<c:ser><c:idx val="$s"/><c:order val="$s"/>'
        '<c:tx><c:v>${OfficeMarkup.escape(name)}</c:v></c:tx>'
        '<c:spPr><a:solidFill><a:srgbClr val="$color"/></a:solidFill></c:spPr>'
        '<c:xVal>$xLit</c:xVal><c:yVal>$yLit</c:yVal>'
        '${bubble ? '<c:bubbleSize>$zLit</c:bubbleSize>' : ''}'
        '<c:marker><c:symbol val="circle"/><c:size val="7"/>'
        '<c:spPr><a:solidFill><a:srgbClr val="$color"/></a:solidFill>'
        '</c:spPr></c:marker></c:ser>',
      );
      s++;
    }
    if (s == 0) {
      return _emptyChart();
    }
    final String tag = bubble ? 'bubbleChart' : 'scatterChart';
    final String style = bubble
        ? '<c:bubbleScale val="100"/>'
        : '<c:scatterStyle val="marker"/>';
    final String plot =
        '<c:$tag><c:varyColors val="0"/>$style$serXml'
        '<c:axId val="100"/><c:axId val="200"/></c:$tag>'
        '${_axes(horizontal: false, display: view)}';
    return _wrap(
      title: title,
      rtl: rtl,
      titleColor: titleColor,
      plot: plot,
      display: view,
    );
  }

  static List<ChartPoint> _filterPoints(
    List<ChartPoint> series,
    OfficeDocumentTheme? theme,
  ) {
    final List<ChartPoint> points = <ChartPoint>[];
    for (int i = 0; i < series.length; i++) {
      final ChartPoint s = series[i];
      if (!s.value.isFinite) {
        continue;
      }
      final bool custom = s.color.toUpperCase() != '4472C4';
      points.add(
        ChartPoint(
          label: s.label.trim().isEmpty ? '—' : s.label.trim(),
          value: s.value,
          color: OfficeMarkup.srgb(
            custom ? s.color : (theme?.colorAt(i) ?? s.color),
          ),
          x: s.x,
          size: s.size,
        ),
      );
    }
    return points;
  }

  static String _emptyChart() =>
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<c:chartSpace xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart"/>';

  static String _emit({
    required String title,
    required bool rtl,
    required String titleColor,
    required ChartKind kind,
    required bool horizontal,
    required int holeSize,
    required List<String> categories,
    required List<({String name, String color, List<double> values})> series,
    required List<String> pointColors,
    required bool markers,
    List<bool> lines = const <bool>[],
    List<bool> secondary = const <bool>[],
    ChartDisplay? display,
  }) {
    final ChartDisplay view = display ?? ChartDisplay();
    final int n = categories.length;
    final StringBuffer cats = StringBuffer('<c:strLit><c:ptCount val="$n"/>');
    for (int i = 0; i < n; i++) {
      cats.write(
        '<c:pt idx="$i"><c:v>${OfficeMarkup.escape(categories[i])}</c:v></c:pt>',
      );
    }
    cats.write('</c:strLit>');

    final StringBuffer serXml = StringBuffer();
    final StringBuffer barSer = StringBuffer();
    final StringBuffer lineSer = StringBuffer();
    for (int s = 0; s < series.length; s++) {
      final ({String name, String color, List<double> values}) row = series[s];
      final StringBuffer vals = StringBuffer(
        '<c:numLit><c:formatCode>General</c:formatCode><c:ptCount val="$n"/>',
      );
      final StringBuffer pts = StringBuffer();
      for (int i = 0; i < n; i++) {
        final double v = i < row.values.length ? row.values[i] : 0;
        vals.write('<c:pt idx="$i"><c:v>$v</c:v></c:pt>');
        final String color = i < pointColors.length
            ? pointColors[i]
            : row.color;
        if (kind == ChartKind.pie || kind == ChartKind.donut) {
          pts.write(
            '<c:dPt><c:idx val="$i"/><c:bubble3D val="0"/>'
            '<c:spPr><a:solidFill><a:srgbClr val="$color"/></a:solidFill>'
            '<a:ln><a:solidFill><a:srgbClr val="FFFFFF"/></a:solidFill></a:ln>'
            '</c:spPr></c:dPt>',
          );
        } else if (kind == ChartKind.bar ||
            kind == ChartKind.stackedBar ||
            kind == ChartKind.percentStackedBar) {
          pts.write(
            '<c:dPt><c:idx val="$i"/><c:invertIfNegative val="0"/>'
            '<c:spPr><a:solidFill><a:srgbClr val="$color"/></a:solidFill>'
            '</c:spPr></c:dPt>',
          );
        }
      }
      vals.write('</c:numLit>');
      final String marker = markers
          ? '<c:marker><c:symbol val="circle"/><c:size val="7"/>'
                '<c:spPr><a:solidFill><a:srgbClr val="${row.color}"/></a:solidFill>'
                '</c:spPr></c:marker>'
          : '<c:marker><c:symbol val="none"/></c:marker>';
      final String lineFill =
          '<c:spPr><a:ln w="19050"><a:solidFill><a:srgbClr val="${row.color}"/>'
          '</a:solidFill></a:ln>'
          '${kind == ChartKind.area ? '<a:solidFill><a:srgbClr val="${row.color}">'
                    '<a:alpha val="40000"/></a:srgbClr></a:solidFill>' : ''}'
          '</c:spPr>';
      final bool asLine =
          kind == ChartKind.combo && s < lines.length && lines[s];
      final bool sec = s < secondary.length && secondary[s];
      final String ax = sec ? '<c:axId val="100"/><c:axId val="400"/>' : '';
      final String one =
          '<c:ser><c:idx val="$s"/><c:order val="$s"/>'
          '<c:tx><c:v>${OfficeMarkup.escape(row.name)}</c:v></c:tx>'
          '${kind == ChartKind.line || kind == ChartKind.area || kind == ChartKind.stackedArea || kind == ChartKind.radar || asLine ? '$marker$lineFill' : ''}'
          '$pts<c:cat>$cats</c:cat><c:val>$vals</c:val>$ax</c:ser>';
      serXml.write(one);
      if (asLine) {
        lineSer.write(one);
      } else {
        barSer.write(one);
      }
    }

    final String lang = rtl ? 'ar-SA' : 'en-US';
    final String algn = rtl ? 'r' : 'l';
    final bool showTitle = view.showTitle && title.trim().isNotEmpty;
    final String titleOverlay = _titleOverlayXml(view.titleOverlay);
    final String titleXml = showTitle
        ? '<c:title><c:tx><c:rich><a:bodyPr/><a:lstStyle/>'
              '<a:p><a:pPr algn="$algn"${rtl ? ' rtl="1"' : ''}/><a:r>'
              '<a:rPr lang="$lang" sz="1400" b="1">'
              '<a:solidFill><a:srgbClr val="${OfficeMarkup.srgb(titleColor)}"/></a:solidFill>'
              '<a:cs typeface="Arial"/></a:rPr>'
              '<a:t>${OfficeMarkup.escape(title)}</a:t></a:r></a:p>'
              '</c:rich></c:tx>$titleOverlay</c:title>'
        : '';

    final int showVal = view.showDataLabels && !view.showPercent ? 1 : 0;
    final int showPct =
        view.showPercent ||
            (view.showDataLabels &&
                (kind == ChartKind.pie || kind == ChartKind.donut))
        ? 1
        : 0;
    final pieLabelSize = view.dataLabelSize;
    final pieLabelFamily = view.dataLabelFamily;
    final pieLabelColor = view.dataLabelColor;
    final pieLabelProperties =
        (kind == ChartKind.pie || kind == ChartKind.donut) &&
            (pieLabelSize != null ||
                pieLabelFamily != null ||
                pieLabelColor != null ||
                view.dataLabelBold)
        ? '<c:txPr><a:bodyPr/><a:lstStyle/><a:p><a:pPr>'
              '<a:defRPr'
              '${pieLabelSize == null ? '' : ' sz="${(pieLabelSize * 100).round()}"'}'
              '${view.dataLabelBold ? ' b="1"' : ''}>'
              '${pieLabelColor == null ? '' : '<a:solidFill><a:srgbClr val="${OfficeMarkup.srgb(pieLabelColor)}"/></a:solidFill>'}'
              '${pieLabelFamily == null ? '' : '<a:latin typeface="${OfficeMarkup.escape(pieLabelFamily)}"/>'}'
              '</a:defRPr></a:pPr></a:p></c:txPr>'
        : '';
    final String dLbls =
        '<c:dLbls>$pieLabelProperties${view.spreadsheetPieLayout ? '<c:dLblPos val="bestFit"/>' : ''}'
        '<c:showLegendKey val="0"/><c:showVal val="$showVal"/>'
        '<c:showCatName val="0"/><c:showSerName val="0"/>'
        '<c:showPercent val="$showPct"/><c:showBubbleSize val="0"/>'
        '<c:showLeaderLines val="1"/></c:dLbls>';
    final int hole = view.holeSize.clamp(10, 90);
    final int slice = view.firstSliceAng.clamp(0, 359);
    final int gap = view.gapWidth.clamp(0, 500);
    final String axes = _axes(horizontal: horizontal, display: view);

    final String barTag = view.view3d ? 'bar3DChart' : 'barChart';
    final String pieTag = view.view3d ? 'pie3DChart' : 'pieChart';
    final String grouping = switch (kind) {
      ChartKind.stackedBar => 'stacked',
      ChartKind.percentStackedBar => 'percentStacked',
      _ => 'clustered',
    };
    final String areaGrouping = kind == ChartKind.stackedArea
        ? 'stacked'
        : 'standard';
    final String secondAxis = secondary.contains(true)
        ? '<c:valAx><c:axId val="400"/>'
              '<c:scaling><c:orientation val="minMax"/></c:scaling>'
              '<c:delete val="0"/><c:axPos val="r"/>'
              '<c:majorTickMark val="out"/><c:minorTickMark val="none"/>'
              '<c:crossAx val="100"/><c:crosses val="max"/>'
              '<c:crossBetween val="between"/></c:valAx>'
        : '';
    final String plot = switch (kind) {
      ChartKind.pie =>
        '<c:$pieTag><c:varyColors val="0"/>$serXml$dLbls'
            '<c:firstSliceAng val="$slice"/></c:$pieTag>',
      ChartKind.donut =>
        '<c:doughnutChart><c:varyColors val="0"/>$serXml$dLbls'
            '<c:firstSliceAng val="$slice"/><c:holeSize val="$hole"/>'
            '</c:doughnutChart>',
      ChartKind.bar || ChartKind.stackedBar || ChartKind.percentStackedBar =>
        '<c:$barTag><c:barDir val="${horizontal ? 'bar' : 'col'}"/>'
            '<c:grouping val="$grouping"/>'
            '<c:varyColors val="0"/>$serXml$dLbls'
            '<c:gapWidth val="$gap"/><c:axId val="100"/><c:axId val="200"/>'
            '</c:$barTag>$axes$secondAxis',
      ChartKind.line =>
        '<c:lineChart><c:grouping val="standard"/><c:varyColors val="0"/>'
            '$serXml<c:marker val="${markers ? 1 : 0}"/>'
            '<c:axId val="100"/><c:axId val="200"/></c:lineChart>$axes',
      ChartKind.area || ChartKind.stackedArea =>
        '<c:areaChart><c:grouping val="$areaGrouping"/><c:varyColors val="0"/>'
            '$serXml<c:axId val="100"/><c:axId val="200"/></c:areaChart>$axes',
      ChartKind.radar =>
        '<c:radarChart><c:radarStyle val="${markers ? 'marker' : 'standard'}"/>'
            '<c:varyColors val="0"/>$serXml'
            '<c:axId val="100"/><c:axId val="200"/></c:radarChart>$axes',
      ChartKind.scatter || ChartKind.bubble =>
        '<c:lineChart><c:grouping val="standard"/><c:varyColors val="0"/>'
            '$serXml<c:axId val="100"/><c:axId val="200"/></c:lineChart>$axes',
      ChartKind.combo =>
        '<c:$barTag><c:barDir val="col"/><c:grouping val="clustered"/>'
            '<c:varyColors val="0"/>$barSer$dLbls'
            '<c:gapWidth val="$gap"/><c:axId val="100"/><c:axId val="200"/>'
            '</c:$barTag>'
            '<c:lineChart><c:grouping val="standard"/><c:varyColors val="0"/>'
            '$lineSer<c:marker val="1"/>'
            '<c:axId val="100"/><c:axId val="200"/></c:lineChart>'
            '$axes$secondAxis',
    };

    final bool showLegend = view.showLegend;
    final String pos = rtl && view.legendPos == ChartLegendPos.bottom
        ? 'l'
        : DrawingmlVisualIo.legendPosXml(view.legendPos);
    final String legend = showLegend
        ? '<c:legend><c:legendPos val="$pos"/><c:overlay val="0"/></c:legend>'
        : '';

    return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<c:chartSpace xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart" '
        'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '<c:date1904 val="0"/><c:lang val="$lang"/><c:roundedCorners val="0"/>'
        '<c:chart>$titleXml<c:autoTitleDeleted val="${showTitle ? 0 : 1}"/>'
        '<c:plotArea><c:layout/>${view.view3d ? '<c:view3D><c:rotX val="18"/>'
                  '<c:rotY val="20"/><c:rAngAx val="0"/>'
                  '<c:perspective val="20"/></c:view3D>' : ''}$plot</c:plotArea>'
        '$legend<c:plotVisOnly val="1"/></c:chart></c:chartSpace>';
  }

  static String _wrap({
    required String title,
    required bool rtl,
    required String titleColor,
    required String plot,
    required ChartDisplay display,
  }) {
    final String lang = rtl ? 'ar-SA' : 'en-US';
    final String algn = rtl ? 'r' : 'l';
    final bool showTitle = display.showTitle && title.trim().isNotEmpty;
    final String titleXml = showTitle
        ? '<c:title><c:tx><c:rich><a:bodyPr/><a:lstStyle/>'
              '<a:p><a:pPr algn="$algn"${rtl ? ' rtl="1"' : ''}/><a:r>'
              '<a:rPr lang="$lang" sz="1400" b="1">'
              '<a:solidFill><a:srgbClr val="${OfficeMarkup.srgb(titleColor)}"/></a:solidFill>'
              '<a:cs typeface="Arial"/></a:rPr>'
              '<a:t>${OfficeMarkup.escape(title)}</a:t></a:r></a:p>'
              '</c:rich></c:tx>${_titleOverlayXml(display.titleOverlay)}</c:title>'
        : '';
    final String pos = rtl && display.legendPos == ChartLegendPos.bottom
        ? 'l'
        : DrawingmlVisualIo.legendPosXml(display.legendPos);
    final String legend = display.showLegend
        ? '<c:legend><c:legendPos val="$pos"/><c:overlay val="0"/></c:legend>'
        : '';
    final String view3d = display.view3d
        ? '<c:view3D><c:rotX val="18"/><c:rotY val="20"/>'
              '<c:rAngAx val="0"/><c:perspective val="20"/></c:view3D>'
        : '';
    return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<c:chartSpace xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart" '
        'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '<c:date1904 val="0"/><c:lang val="$lang"/><c:roundedCorners val="0"/>'
        '<c:chart>$titleXml<c:autoTitleDeleted val="${showTitle ? 0 : 1}"/>'
        '<c:plotArea><c:layout/>$view3d$plot</c:plotArea>'
        '$legend<c:plotVisOnly val="1"/></c:chart></c:chartSpace>';
  }

  static String _titleOverlayXml(bool? overlay) => switch (overlay) {
    true => '<c:overlay val="1"/>',
    false => '<c:overlay val="0"/>',
    null => '',
  };

  static String _axisTitle(String text, bool? overlay) {
    if (text.trim().isEmpty) {
      return '';
    }
    return '<c:title><c:tx><c:rich><a:bodyPr/><a:lstStyle/>'
        '<a:p><a:r><a:rPr sz="1000"/><a:t>${OfficeMarkup.escape(text)}</a:t>'
        '</a:r></a:p></c:rich></c:tx>${_titleOverlayXml(overlay)}</c:title>';
  }

  static String _axes({
    required bool horizontal,
    required ChartDisplay display,
  }) {
    final String hide = display.showAxes ? '0' : '1';
    final String grid = display.showGridlines ? '<c:majorGridlines/>' : '';
    return '<c:catAx><c:axId val="100"/>'
        '<c:scaling><c:orientation val="minMax"/></c:scaling>'
        '<c:delete val="$hide"/><c:axPos val="${horizontal ? 'l' : 'b'}"/>'
        '${_axisTitle(display.categoryTitle, display.categoryTitleOverlay)}'
        '<c:majorTickMark val="out"/><c:minorTickMark val="none"/>'
        '<c:tickLblPos val="nextTo"/><c:crossAx val="200"/>'
        '<c:crosses val="autoZero"/><c:auto val="1"/>'
        '<c:lblAlgn val="ctr"/><c:lblOffset val="100"/>'
        '<c:noMultiLvlLbl val="0"/></c:catAx>'
        '<c:valAx><c:axId val="200"/>'
        '<c:scaling><c:orientation val="minMax"/></c:scaling>'
        '<c:delete val="$hide"/><c:axPos val="${horizontal ? 'b' : 'l'}"/>'
        '${_axisTitle(display.valueTitle, display.valueTitleOverlay)}$grid'
        '<c:majorTickMark val="out"/>'
        '<c:minorTickMark val="none"/><c:tickLblPos val="nextTo"/>'
        '<c:crossAx val="100"/><c:crosses val="autoZero"/>'
        '<c:crossBetween val="between"/></c:valAx>';
  }
}
