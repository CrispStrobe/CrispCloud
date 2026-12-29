import 'dart:math' as math;
import 'dart:typed_data';

import '../../builders/drawingml_charts.dart';
import '../../visual/office_visual.dart';
import '../../visual/sheet_chart_data.dart';
import '../model/sml_workbook.dart';
import '../serial/sheet_drawing_io.dart';
import 'biff_formula.dart';
import 'ods_charts.dart';

/// A record of a chart.
typedef BiffRecord = ({int id, Uint8List data});

/// The cells or the own values of a series, a name or the categories.
typedef _Cells = ({String? address, List<String> texts, List<double?> numbers});

/// Reads the charts of old Excel files, which are lists of records of their own
/// within those of a sheet.
class BiffCharts {
  BiffCharts._(this._book, this._names, this._palette);

  final SmlWorkbook _book;
  final BiffNames _names;

  /// The color with a number.
  final String? Function(int index) _palette;

  /// The values that the file has for a chart without its cells, by what they
  /// are for, and by their series.
  final _cached = <(int, int), Map<int, Object>>{};

  static const _maxSeries = 255;
  static const _maxPoints = 4096;

  /// The chart in [records] as a native chart, or null if there is nothing to
  /// show.
  static ({String xml, String title})? read(
    Iterable<BiffRecord> records,
    SmlWorkbook book,
    BiffNames names,
    String? Function(int index) palette,
  ) {
    try {
      return BiffCharts._(book, names, palette)._read(records);
    } on FormatException {
      return null;
    }
  }

  ({String xml, String title})? _read(Iterable<BiffRecord> records) {
    final top = _Node(0, Uint8List(0));
    final open = [top];
    var index = 0;
    for (final (:id, :data) in records) {
      switch (id) {
        case 0x1033: // BEGIN
          open.add(open.last.children.lastOrNull ?? _Node(0, data));
        case 0x1034: // END
          if (open.length > 1) open.removeLast();
        case 0x1065: // SIINDEX
          index = BiffBytes(data).u16();
        case 0x0203 || 0x0204 when index > 0: // NUMBER, LABEL
          final bytes = BiffBytes(data);
          final (point, series) = (bytes.u16(), bytes.u16());
          bytes.u16();
          if (point >= _maxPoints) continue;
          (_cached[(index, series)] ??= {})[point] = id == 0x0203
              ? bytes.f64()
              : bytes.longText();
        default:
          open.last.children.add(_Node(id, data));
      }
    }
    final chart = top.child(0x1002);
    if (chart == null) return null;

    // The groups of series that are drawn in one way.
    final parents = chart.all(0x1041).toList();
    final groups = [
      for (final parent in parents)
        for (final group in parent.all(0x1014))
          (node: group, secondary: parent.bytes.u16() == 1),
    ];
    if (groups.isEmpty) return null;
    int groupOf(_Node series) =>
        (series.child(0x1045)?.bytes.u16() ?? 0).clamp(0, groups.length - 1);
    final all = [
      for (final (index, series) in chart.all(0x1003).indexed)
        // Trends and error bars are no series of their own.
        if (index < _maxSeries && series.child(0x104A) == null)
          (index: index, node: series, group: groupOf(series)),
    ];
    if (all.isEmpty) return null;
    final used = {for (final series in all) series.group}.toList()..sort();
    final main = used.firstWhere(
      (index) => _isBars(groups[index].node),
      orElse: () => used.first,
    );
    final group = groups[main].node;
    final (kind, :filled) = _kindOf(group);
    final bars = kind == ChartKind.bar;
    final pie = kind == ChartKind.pie || kind == ChartKind.donut;
    final flags = switch (group.child(0x1017) ??
        group.child(0x1018) ??
        group.child(0x101A)) {
      _Node(id: 0x1017, :final bytes) => (bytes..take(4)).u16(),
      // Lines and areas have the same marks one place further to the right.
      final other? => other.bytes.u16() << 1,
      _ => 0,
    };
    // Prices are lines from the highest to the lowest one, alone or over the
    // columns of their volumes.
    final priced = used.where(
      (index) =>
          groups[index].node.all(0x101C).any((line) => line.bytes.u16() == 1),
    );
    final priceCount = all
        .where((series) => series.group == priced.firstOrNull)
        .length;
    final prices =
        (priceCount == 3 || priceCount == 4) &&
        (kind == ChartKind.line && used.length == 1 ||
            bars && used.length == 2 && priced.first != main);

    // The labels of all points of a series.
    final labels = <int, int>{};
    for (final text in chart.all(0x1025)) {
      final link = text.child(0x1027)?.bytes;
      if (link == null || link.u16() != 4) continue;
      final (series, point) = (link.u16(), link.u16());
      if (point == 0xFFFF) labels[series] = _textFlags(text);
    }

    final scatter = kind == ChartKind.scatter;
    final bubbles = switch (group.child(0x101B)) {
      // Older files have nothing in it.
      final points? when points.data.length >= 6 =>
        (points.bytes..take(4)).u16() & 1 != 0,
      _ => false,
    };
    final series = <LinkedChartSeries>[];
    final places = <LinkedChartPoints>[];
    final looks = <LinkedSeriesLook>[];
    _Cells? categories;
    for (final (:index, :node, group: groupIndex) in all) {
      final own = groups[groupIndex];
      final values = _cells(node, 1, index);
      if (values == null || values.numbers.isEmpty) continue;
      final labelCells = _cells(node, 2, index);
      categories ??= labelCells;
      final sizes = bubbles ? _cells(node, 3, index) : null;
      if (scatter) {
        places.add((
          xRef: labelCells == null ? null : labelCells.address ?? '',
          x: labelCells?.numbers ?? const [],
          sizesRef: sizes == null ? null : sizes.address ?? '',
          sizes: sizes?.numbers ?? const [],
        ));
      }
      final name = _cells(node, 0, index);
      final text = node.child(0x100D);
      final (ownKind, filled: _) = _kindOf(own.node);
      final line = bars && ownKind != ChartKind.bar;
      series.add((
        name:
            name?.texts.firstOrNull ??
            (text == null ? null : _seriesText(text)) ??
            'Series ${index + 1}',
        nameRef: name?.address,
        valuesRef: values.address ?? '',
        values: values.numbers,
      ));
      looks.add(
        _look(
          node,
          own.node,
          index,
          values.numbers.length,
          lines:
              line ||
              !bars && !pie && !bubbles && kind != ChartKind.area && !filled,
          line: line,
          secondary: line && own.secondary,
          labels: labels[index] ?? 0,
          varied: pie,
        ),
      );
    }
    if (series.isEmpty) return null;

    final parent = parents.first;
    _Node? axis(int kind) => parent
        .all(0x101D)
        .where((axis) => axis.bytes.u16() == kind)
        .firstOrNull;
    bool shown(_Node? axis) {
      if (axis == null) return false;
      final tick = axis.child(0x101E);
      if (tick != null && (tick.bytes..take(2)).u8() == 0) return false;
      for (final (index, node) in axis.children.indexed) {
        if (node.id != 0x1021 || node.bytes.u16() != 0) continue;
        final line = axis.children.elementAtOrNull(index + 1);
        // The look of its line tells whether there is an axis at all.
        return line?.id != 0x1007 || (line!.bytes..take(8)).u16() & 4 != 0;
      }
      return true;
    }

    String title(_Node parent, int link) {
      for (final text in parent.all(0x1025)) {
        if (text.child(0x1027)?.bytes.u16() != link) continue;
        final words = text.child(0x100D);
        if (words == null || _textFlags(text) & 0x40 != 0) continue;
        return _seriesText(words);
      }
      return '';
    }

    final value = axis(1);
    final second = parents
        .where((parent) => parent.bytes.u16() == 1)
        .expand((parent) => parent.all(0x101D))
        .where((axis) => axis.bytes.u16() == 1)
        .firstOrNull;
    final legend = groups
        .map((group) => group.node.child(0x1015))
        .nonNulls
        .firstOrNull;
    final properties = chart.child(0x1044)?.bytes;
    final showHidden = properties != null && properties.u16() & 2 == 0;
    final blanks = properties == null || properties.remaining == 0
        ? 0
        : properties.u8();
    final slices = group.child(0x1019)?.bytes;
    final gap = group.child(0x1017)?.bytes;
    final display = ChartDisplay(
      showHidden: showHidden,
      showLegend: legend != null,
      legendPos: switch (legend == null ? 3 : (legend.bytes..take(16)).u8()) {
        0 => ChartLegendPos.bottom,
        1 => ChartLegendPos.topRight,
        2 => ChartLegendPos.top,
        4 => ChartLegendPos.left,
        _ => ChartLegendPos.right,
      },
      showAxes: pie || shown(axis(0)) || shown(value),
      showGridlines:
          value?.all(0x1021).any((line) => line.bytes.u16() == 1) ?? false,
      categoryTitle: title(parent, 3),
      valueTitle: title(parent, 2),
      gapWidth: gap == null ? 150 : (gap..take(2)).u16().clamp(0, 500),
      firstSliceAng: slices == null ? 0 : slices.u16() % 360,
    );
    final heading = title(chart, 1);
    final cells = SheetDrawingIo.seriesRange(categories?.address);
    final sheet = _book.sheetByName(cells?.sheet ?? '');
    final xml = DrawingmlCharts.linked(
      kind: kind,
      title: heading,
      series: series,
      horizontal: bars && flags & 1 != 0,
      categoriesRef: categories == null ? null : categories.address ?? '',
      categoryFormat: cells == null || sheet == null
          ? null
          : SheetChartData.labelFormat(_book, sheet, cells.range),
      categories: categories?.texts ?? const [],
      xValues: categories?.numbers ?? const [],
      looks: looks,
      points: places,
      display: display,
      filled: filled,
      prices: prices,
      stacking:
          prices ||
              !(bars || const {ChartKind.line, ChartKind.area}.contains(kind))
          ? null
          : flags & 4 != 0
          ? 'percentStacked'
          : flags & 2 != 0
          ? 'stacked'
          : null,
      blanks: switch (blanks) {
        1 => 'zero',
        2 => 'span',
        _ => 'gap',
      },
      scale: _scaleOf(value),
      secondScale: _scaleOf(second),
    );
    return (xml: xml, title: heading);
  }

  /// The limits of [axis] that are not chosen by themselves.
  static ChartAxisScale _scaleOf(_Node? axis) {
    final range = axis?.child(0x101F)?.bytes;
    if (range == null || range.remaining < 42) {
      return (minimum: null, maximum: null, unit: null);
    }
    final [low, high, major, _, _] = [for (var i = 0; i < 5; i++) range.f64()];
    final automatic = range.u16();
    double? own(double number, int bit) =>
        automatic & bit == 0 && number.isFinite ? number : null;
    return (
      minimum: own(low, 1),
      maximum: own(high, 2),
      unit: switch (own(major, 4)) {
        final unit? when unit > 0 => unit,
        _ => null,
      },
    );
  }

  static bool _isBars(_Node group) =>
      group.child(0x1017) != null || group.child(0x103F) != null;

  static (ChartKind, {bool filled}) _kindOf(_Node group) {
    for (final node in group.children) {
      switch (node.id) {
        case 0x1017 || 0x103F: // bars, and surfaces
          return (ChartKind.bar, filled: false);
        case 0x1018:
          return (ChartKind.line, filled: false);
        case 0x1019:
          final bytes = node.bytes..u16();
          return (
            bytes.u16() == 0 ? ChartKind.pie : ChartKind.donut,
            filled: false,
          );
        case 0x1061: // a pie with a second one
          return (ChartKind.pie, filled: false);
        case 0x101A:
          return (ChartKind.area, filled: false);
        case 0x101B:
          return (ChartKind.scatter, filled: false);
        case 0x103E:
          return (ChartKind.radar, filled: false);
        case 0x1040:
          return (ChartKind.radar, filled: true);
      }
    }
    return (ChartKind.bar, filled: false);
  }

  /// What a text shows, and whether it is shown at all.
  static int _textFlags(_Node text) {
    final bytes = text.bytes;
    if (bytes.remaining < 26) return 0;
    return (bytes..take(24)).u16();
  }

  static String _seriesText(_Node node) {
    final bytes = node.bytes..u16();
    return bytes.text(bytes.u8()).replaceAll('\r', '\n').trim();
  }

  /// What a series has for its name (0), its values (1) or its categories (2).
  _Cells? _cells(_Node series, int kind, int index) {
    for (final node in series.all(0x1051)) {
      final bytes = node.bytes;
      if (bytes.u8() != kind) continue;
      final source = bytes.u8();
      bytes.take(4);
      final tokens = bytes.take(math.min(bytes.u16(), bytes.remaining));
      final address = source == 2 ? BiffFormula.decode(tokens, _names) : null;
      final place = SheetDrawingIo.seriesRange(address);
      final sheet = _book.sheetByName(place?.sheet ?? '');
      if (place != null && sheet != null) {
        final values = OdsCharts.valuesOf(_book, sheet, place.range);
        return (address: address, texts: values.texts, numbers: values.numbers);
      }
      final cached = _cached[(kind, index)] ?? _cached[(kind, 0)];
      if (kind == 0 || cached == null) return null;
      final count = cached.keys.reduce(math.max) + 1;
      return (
        address: null,
        texts: [
          for (var i = 0; i < count; i++)
            switch (cached[i]) {
              final double number =>
                number == number.roundToDouble() && number.abs() < 1e15
                    ? '${number.toInt()}'
                    : '$number',
              final other => '${other ?? ''}',
            },
        ],
        numbers: [
          for (var i = 0; i < count; i++)
            switch (cached[i]) {
              final double number => number,
              _ => null,
            },
        ],
      );
    }
    return null;
  }

  LinkedSeriesLook _look(
    _Node series,
    _Node group,
    int index,
    int count, {
    required bool lines,
    required bool line,
    required bool secondary,
    required int labels,
    required bool varied,
  }) {
    _Node? whole;
    final points = <int, _Node>{};
    for (final format in series.all(0x1006)) {
      final point = format.bytes.u16();
      if (point == 0xFFFF) {
        whole ??= format;
      } else {
        points[point] = format;
      }
    }
    // What the series does not say itself is said for the whole group.
    _Node? find(int id) => whole?.child(id) ?? group.child(0x1006)?.child(id);
    final stroke = find(0x1007);
    final marker = find(0x1009);
    final attached = find(0x100C)?.bytes.u16() ?? 0;
    final color = lines
        ? _lineColor(stroke) ??
              _markerColor(marker) ??
              _palette((index < 8 ? 32 : 24) + index % 8)
        : _gradientColor(find(0x1066)) ??
              _fillColor(find(0x100A)) ??
              _palette(24 + index % 40);
    return LinkedSeriesLook(
      color: color,
      pointColors: lines
          ? const []
          : [
              for (var i = 0; i < math.min(count, _maxPoints); i++)
                _gradientColor(points[i]?.child(0x1066)) ??
                    _fillColor(points[i]?.child(0x100A)) ??
                    (varied ? _palette(24 + i % 40) : null),
            ],
      line: line,
      secondary: secondary,
      stroke: stroke == null || (stroke.bytes..take(4)).u16() != 5,
      marker: marker == null || (marker.bytes..take(8)).u16() != 0,
      smooth: (find(0x105D)?.bytes.u16() ?? 0) & 1 != 0,
      showValue: labels & 0x0004 != 0 || attached & 0x01 != 0,
      showPercent: labels & 0x1800 != 0 || attached & 0x06 != 0,
      showCategory: labels & 0x4800 != 0 || attached & 0x14 != 0,
    );
  }

  static String _rgb(BiffBytes bytes) {
    final parts = bytes.take(4);
    return [
      for (final part in parts.take(3)) part.toRadixString(16).padLeft(2, '0'),
    ].join().toUpperCase();
  }

  static String? _lineColor(_Node? format) {
    if (format == null || format.data.length < 10) return null;
    final bytes = format.bytes;
    final color = _rgb(bytes);
    final pattern = bytes.u16();
    bytes.u16();
    return pattern == 5 || bytes.u16() & 1 != 0 ? null : color;
  }

  static String? _fillColor(_Node? format) {
    if (format == null || format.data.length < 12) return null;
    final bytes = format.bytes;
    final color = _rgb(bytes);
    bytes.take(4);
    final pattern = bytes.u16();
    return pattern == 0 || bytes.u16() & 1 != 0 ? null : color;
  }

  /// The first color of a gradient, which the plain fill beside it is not.
  String? _gradientColor(_Node? format) {
    if (format == null || format.data.length < 8) return null;
    final bytes = format.bytes;
    final count = bytes.u16() >> 4;
    if (bytes.u16() != 0xF00B) return null;
    bytes.take(4);
    var gradient = false;
    String? color;
    for (var i = 0; i < count && bytes.remaining >= 6; i++) {
      final property = bytes.u16();
      if (property == 0x0180) {
        final kind = bytes.u16();
        gradient = kind >= 4 && kind <= 8;
        bytes.u16();
      } else if (property == 0x0181) {
        final parts = bytes.take(4);
        // It is one of the palette or made of its red, green and blue parts.
        color = parts[3] == 8
            ? _palette(parts[0])
            : parts[3] == 0
            ? _rgb(BiffBytes(parts))
            : null;
      } else {
        bytes.take(4);
      }
    }
    return gradient ? color : null;
  }

  static String? _markerColor(_Node? format) {
    if (format == null || format.data.length < 12) return null;
    final bytes = format.bytes;
    final edge = _rgb(bytes);
    bytes.take(4);
    final shape = bytes.u16();
    return shape == 0 || bytes.u16() & 1 != 0 ? null : edge;
  }
}

/// A record with those that belong to it.
class _Node {
  _Node(this.id, this.data);

  final int id;
  final Uint8List data;
  final children = <_Node>[];

  BiffBytes get bytes => BiffBytes(data);

  Iterable<_Node> all(int id) => children.where((node) => node.id == id);

  _Node? child(int id) => all(id).firstOrNull;
}
