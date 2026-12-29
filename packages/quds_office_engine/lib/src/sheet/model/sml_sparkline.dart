import 'dart:math' as math;

import 'sml_workbook.dart';

/// In-cell sparkline: a line, columns, or columns that only show gains and
/// losses.
enum SmlSparklineKind { line, column, winLoss }

/// A sparkline bound to a source range and drawn in [anchor].
class SmlSparkline {
  /// SmlSparkline API.
  SmlSparkline({
    required this.source,
    required this.anchor,
    this.kind = SmlSparklineKind.line,
    this.sourceSheetName,
    this.colorRgb = defaultColor,
    this.negativeRgb,
    this.markers = false,
  });

  static const defaultColor = '376092';

  /// source API.
  SmlRange source;

  /// The sheet of [source], or null for that of the sparkline.
  String? sourceSheetName;

  /// Cell that hosts the sparkline.
  SmlCellRef anchor;

  /// kind API.
  SmlSparklineKind kind;

  /// `RRGGBB` of the line or the columns.
  String colorRgb;

  /// `RRGGBB` of what is below zero, if it is marked.
  String? negativeRgb;

  /// Whether each value of a line has a mark.
  bool markers;

  SmlSparkline copy({
    SmlRange? source,
    SmlCellRef? anchor,
    SmlSparklineKind? kind,
  }) => SmlSparkline(
    source: source ?? this.source,
    anchor: anchor ?? this.anchor,
    kind: kind ?? this.kind,
    sourceSheetName: sourceSheetName,
    colorRgb: colorRgb,
    negativeRgb: negativeRgb,
    markers: markers,
  );

  static const _maxSamples = 10000;

  /// Numeric samples from [sheet], or from the sheet of [source] in [book].
  List<double> samples(SmlWorksheet sheet, [SmlWorkbook? book]) {
    final from = sourceSheetName == null
        ? sheet
        : book?.sheetByName(sourceSheetName!);
    return [
      if (from != null)
        for (final ref in source.cells.take(_maxSamples))
          ?from.cellOrNull(ref)?.asNumber,
    ];
  }

  /// How to draw [values] in a box that is one wide and one high, with 0 at its
  /// bottom: the points of a line, or the bars.
  ({
    List<({double x, double y})> points,
    List<({double left, double right, double bottom, double top, bool below})>
    bars,
  })
  shape(List<double> values) {
    if (values.isEmpty) return (points: const [], bars: const []);
    var (low, high) = (values.first, values.first);
    for (final value in values) {
      low = math.min(low, value);
      high = math.max(high, value);
    }
    if (kind == SmlSparklineKind.line) {
      return (
        points: [
          for (final (index, value) in values.indexed)
            (
              x: values.length == 1 ? 0.5 : index / (values.length - 1),
              y: high == low ? 0.5 : (value - low) / (high - low),
            ),
        ],
        bars: const [],
      );
    }
    final winLoss = kind == SmlSparklineKind.winLoss;
    // Bars grow from zero if there is something below, or else from just below
    // the smallest, which stays visible.
    final floor = winLoss
        ? -1.0
        : low < 0
        ? low
        : low - (high - low) * 0.08;
    final top = winLoss
        ? 1.0
        : low < 0
        ? math.max(high, 0.0)
        : high;
    final span = top - floor;
    double place(double value) => span <= 0 ? 1 : (value - floor) / span;
    final base = low < 0 || winLoss ? place(0) : 0.0;
    return (
      points: const [],
      bars: [
        for (final (index, value) in values.indexed)
          if (!winLoss || value != 0)
            () {
              final end = place(winLoss ? value.sign : value);
              return (
                left: (index + 0.1) / values.length,
                right: (index + 0.9) / values.length,
                bottom: math.min(base, end),
                top: math.max(base, end),
                below: value < 0,
              );
            }(),
      ],
    );
  }
}
