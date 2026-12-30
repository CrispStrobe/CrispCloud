import 'dart:math' as math;
import 'dart:typed_data';

import 'package:characters/characters.dart';
import 'package:intl/intl.dart';

import '../builders/office_markup.dart';
import '../sheet/serial/sheet_drawing_io.dart' show SmlChartCells;
import '../sheet/styles/sml_styles.dart' show applyNumberFormat;
import '../word/model/wml_document.dart' show WmlOpaqueBlock;

/// In-document visual: picture, chart, or SmartArt-style diagram.
enum OfficeVisualKind {
  picture,
  chartColumn,
  chartBar,
  chartPie,
  chartLine,
  diagramProcess,
  diagramCycle,
  diagramHierarchy,
}

/// Text wrapping for a Word inline / floating picture (`wp:inline` / `wp:anchor`).
enum PictureWrap {
  inline,
  square,
  tight,
  through,
  topAndBottom,
  behind,
  inFront,
}

/// Sides on which Word stores an optional distance between a picture and text.
enum PictureWrapDistanceEdge { top, bottom, left, right }

/// Which side of a floating picture can contain text.
enum PictureWrapSide { bothSides, left, right, largest }

/// The area used to position a floating picture horizontally.
enum PictureHorizontalReference {
  page,
  margin,
  character,
  column,
  leftMargin,
  rightMargin,
  insideMargin,
  outsideMargin,
  paragraphStartMargin,
  paragraphEndMargin;

  /// Whether this reference is a strip between the text area and page edge.
  bool get isSideMargin =>
      this == leftMargin || this == rightMargin || isBindingMargin;

  /// Whether this margin changes sides with page parity.
  bool get isBindingMargin => this == insideMargin || this == outsideMargin;

  /// Whether this area lies between the column edge and the paragraph text.
  bool get isParagraphMargin =>
      this == paragraphStartMargin || this == paragraphEndMargin;

  /// Resolves a binding margin on a zero-based physical page index.
  PictureHorizontalReference onPage(
    int pageIndex, {
    bool mirrored = false,
  }) => switch (this) {
    insideMargin => pageIndex.isEven ? leftMargin : rightMargin,
    outsideMargin => pageIndex.isEven ? rightMargin : leftMargin,
    paragraphStartMargin when mirrored && pageIndex.isOdd => paragraphEndMargin,
    paragraphEndMargin when mirrored && pageIndex.isOdd => paragraphStartMargin,
    _ => this,
  };
}

/// Origin for the vertical position of a floating picture.
enum PictureVerticalReference { page, margin, paragraph, line }

/// Vertical alignment of a floating picture within its explicit base.
enum PictureVerticalAlignment {
  top,
  center,
  bottom;

  /// A line-relative alignment places the selected point of the image at the line top.
  double offsetFromLineTop(double height) => switch (this) {
    top => 0,
    center => -height / 2,
    bottom => -height,
  };
}

/// Horizontal alignment of a floating picture within its explicit base.
enum PictureHorizontalAlignment {
  left,
  center,
  right,
  inside,
  outside;

  /// Whether alignment swaps on facing pages.
  bool get isMirrored => this == inside || this == outside;
}

typedef PictureWrapPoint = ({int x, int y});

/// A bounded, one-bit sample of a picture before cropping.
class PictureWrapMask {
  PictureWrapMask._(this.width, this.height, Uint8List bits)
    : bits = Uint8List.fromList(bits).asUnmodifiableView();

  static const maxSide = 64;

  static PictureWrapMask? fromBits(int width, int height, Uint8List bits) {
    if (width < 1 ||
        height < 1 ||
        width > maxSide ||
        height > maxSide ||
        bits.length != (width * height + 7) ~/ 8) {
      return null;
    }
    return PictureWrapMask._(width, height, bits);
  }

  final int width;
  final int height;
  final Uint8List bits;

  bool visibleAt(int x, int y) {
    if (x < 0 || y < 0 || x >= width || y >= height) return false;
    final index = y * width + x;
    return (bits[index >> 3] & (1 << (index & 7))) != 0;
  }
}

/// Word's outline coordinates use a 21600 × 21600 picture-relative grid.
class PictureWrapOutline {
  PictureWrapOutline(
    Iterable<PictureWrapPoint> points, {
    this.edited,
    this.sourceMask,
  }) : points = List.unmodifiable(points);

  static const int extent = 21600;
  static const int maxEditableVertices = 255;
  static const int maxEditableCoordinate = extent * 16;

  /// Builds a manually authored polygon. Imported polygons can be preserved
  /// verbatim, but new edits need a simple, non-degenerate boundary.
  static PictureWrapOutline? manual(List<PictureWrapPoint> vertices) {
    final points = vertices.length > 1 && vertices.first == vertices.last
        ? vertices.sublist(0, vertices.length - 1)
        : vertices;
    final count = points.length;
    if (count < 3 ||
        count > maxEditableVertices ||
        points.toSet().length != count) {
      return null;
    }
    if (points.any(
      (p) =>
          p.x < -maxEditableCoordinate ||
          p.x > maxEditableCoordinate ||
          p.y < -maxEditableCoordinate ||
          p.y > maxEditableCoordinate,
    )) {
      return null;
    }
    var area = 0;
    for (var i = 0; i < count; i++) {
      final a = points[i];
      final b = points[(i + 1) % count];
      final c = points[(i + 2) % count];
      area += a.x * b.y - a.y * b.x;
      if (_turn(a, b, c) == 0 &&
          (b.x - a.x) * (c.x - b.x) + (b.y - a.y) * (c.y - b.y) < 0) {
        return null;
      }
      for (var j = i + 2; j < count; j++) {
        if (i == 0 && j == count - 1) continue;
        if (_intersects(a, b, points[j], points[(j + 1) % count])) return null;
      }
    }
    if (area == 0) return null;
    return PictureWrapOutline([...points, points.first], edited: true);
  }

  static int _turn(
    PictureWrapPoint a,
    PictureWrapPoint b,
    PictureWrapPoint c,
  ) => (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);

  static bool _intersects(
    PictureWrapPoint a,
    PictureWrapPoint b,
    PictureWrapPoint c,
    PictureWrapPoint d,
  ) {
    if (math.max(a.x, b.x) < math.min(c.x, d.x) ||
        math.max(c.x, d.x) < math.min(a.x, b.x) ||
        math.max(a.y, b.y) < math.min(c.y, d.y) ||
        math.max(c.y, d.y) < math.min(a.y, b.y)) {
      return false;
    }
    final abc = _turn(a, b, c);
    final abd = _turn(a, b, d);
    final cda = _turn(c, d, a);
    final cdb = _turn(c, d, b);
    return (abc.sign != abd.sign || abc == 0) &&
        (cda.sign != cdb.sign || cda == 0);
  }

  final List<PictureWrapPoint> points;
  final bool? edited;

  /// Present for an outline CrispOffice traced from the original picture.
  final PictureWrapMask? sourceMask;
}

/// Legend placement (`c:legendPos`).
enum ChartLegendPos { bottom, top, left, right, topRight }

/// Native DrawingML outer shadow settings for a picture.
class PictureOuterShadow {
  const PictureOuterShadow({
    this.blurRadius = 0,
    this.distance = 0,
    this.directionDegrees = 0,
    this.color = '000000',
    this.opacity = 1,
    this.rotatesWithShape = true,
  });

  final double blurRadius;
  final double distance;
  final double directionDegrees;
  final String color;
  final double opacity;
  final bool rotatesWithShape;
}

/// Crop, tone, rotation, stroke, wrap, and effects applied to a picture.
class PictureAdjust {
  /// PictureAdjust API.
  PictureAdjust({
    this.cropLeft = 0,
    this.cropTop = 0,
    this.cropRight = 0,
    this.cropBottom = 0,
    this.rotationDeg = 0,
    this.brightness = 0,
    this.contrast = 1,
    this.transparency = 0,
    this.borderColor = '',
    this.borderWidth = 0,
    this.flipH = false,
    this.flipV = false,
    this.lockAspect = true,
    this.wrap = PictureWrap.inline,
    this.wrapSide = PictureWrapSide.bothSides,
    this.horizontalReference,
    this.verticalReference,
    this.verticalAlignment,
    this.verticalAlignmentUsesWrapDistance = false,
    this.horizontalAlignment,
    this.horizontalOffsetFromInside = false,
    this.anchorToCharacter = false,
    this.horizontalAlignmentUsesWrapDistance = false,
    this.horizontalAlignmentUsesParagraphIndent = false,
    this.wrapOutline,
    this.wrapOnlyFirstParagraph = false,
    this._wrapDistT = 0,
    this._wrapDistB = 0,
    this._wrapDistL = 9,
    this._wrapDistR = 9,
    this.altTitle = '',
    this.altDescription = '',
    this.shadow = false,
    this.outerShadow,
  });

  /// cropLeft API.
  double cropLeft;

  /// cropTop API.
  double cropTop;

  /// cropRight API.
  double cropRight;

  /// cropBottom API.
  double cropBottom;

  /// rotationDeg API.
  double rotationDeg;

  /// brightness API.
  double brightness;

  /// contrast API.
  double contrast;

  /// transparency API.
  double transparency;

  /// borderColor API.
  String borderColor;

  /// borderWidth API.
  double borderWidth;

  /// flipH API.
  bool flipH;

  /// flipV API.
  bool flipV;

  /// lockAspect API.
  bool lockAspect;

  /// wrap API.
  PictureWrap wrap;
  PictureWrapSide wrapSide;

  /// Authored base. Null uses the wrap mode's default base.
  PictureHorizontalReference? horizontalReference;

  /// Authored base. Null uses the wrap mode's default base.
  PictureVerticalReference? verticalReference;

  /// Whether this picture has an explicit position against the page geometry.
  bool get hasFixedVerticalReference =>
      verticalReference == PictureVerticalReference.page ||
      verticalReference == PictureVerticalReference.margin;

  /// When set, the picture is aligned within its reference instead of using offsetY.
  PictureVerticalAlignment? verticalAlignment;

  /// Use the ODT frame margin when aligning to the top or bottom edge.
  bool verticalAlignmentUsesWrapDistance;

  /// When set, the picture is aligned within its reference instead of using offsetX.
  PictureHorizontalAlignment? horizontalAlignment;

  /// Measure the ODT offset from alternating edges of the reference area.
  bool horizontalOffsetFromInside;

  bool get mirrorsHorizontalOffset =>
      horizontalAlignment == null &&
      (horizontalOffsetFromInside ||
          horizontalReference?.isBindingMargin == true);

  bool get mirrorsHorizontalPosition =>
      mirrorsHorizontalOffset || horizontalAlignment?.isMirrored == true;

  /// These ODT positions need a fixed offset when saved to DOCX.
  bool get needsDocxHorizontalOffset =>
      horizontalOffsetFromInside ||
      horizontalReference?.isParagraphMargin == true;

  /// Follow the drawing's text position even when both axes use page geometry.
  bool anchorToCharacter;

  /// Use the line containing the drawing to resolve its position.
  bool get followsAnchorLine =>
      verticalReference == PictureVerticalReference.line ||
      horizontalReference == PictureHorizontalReference.character ||
      ((anchorToCharacter ||
              horizontalReference == PictureHorizontalReference.column ||
              horizontalReference?.isParagraphMargin == true) &&
          (wrap == PictureWrap.inFront || wrap == PictureWrap.behind));

  /// Use the ODT frame margin when aligning to the left or right edge.
  bool horizontalAlignmentUsesWrapDistance;

  /// Position the picture relative to the ODT paragraph's indented text area.
  bool horizontalAlignmentUsesParagraphIndent;
  PictureWrapOutline? wrapOutline;

  /// Allow only the owning cell paragraph to wrap beside this ODT picture.
  bool wrapOnlyFirstParagraph;

  double _wrapDistT;
  double _wrapDistB;
  double _wrapDistL;
  double _wrapDistR;
  Set<PictureWrapDistanceEdge>? _sourceWrapDistances;
  final Set<PictureWrapDistanceEdge> _editedWrapDistances = {};

  /// Distance above the picture, in points. Assignments are explicit edits,
  /// including setting an imported, omitted distance to zero.
  double get wrapDistT => _wrapDistT;
  set wrapDistT(double value) {
    _wrapDistT = value;
    _editedWrapDistances.add(PictureWrapDistanceEdge.top);
  }

  /// Distance below the picture, in points.
  double get wrapDistB => _wrapDistB;
  set wrapDistB(double value) {
    _wrapDistB = value;
    _editedWrapDistances.add(PictureWrapDistanceEdge.bottom);
  }

  /// Distance to the left of the picture, in points.
  double get wrapDistL => _wrapDistL;
  set wrapDistL(double value) {
    _wrapDistL = value;
    _editedWrapDistances.add(PictureWrapDistanceEdge.left);
  }

  /// Distance to the right of the picture, in points.
  double get wrapDistR => _wrapDistR;
  set wrapDistR(double value) {
    _wrapDistR = value;
    _editedWrapDistances.add(PictureWrapDistanceEdge.right);
  }

  /// Capture source attribute presence after reading the four distance values.
  /// Office consumers can distinguish omission from an explicit zero.
  void retainWrapDistanceAttributes(Iterable<PictureWrapDistanceEdge> edges) {
    _sourceWrapDistances = Set<PictureWrapDistanceEdge>.unmodifiable(edges);
    _editedWrapDistances.clear();
  }

  /// New pictures emit model defaults. Imported pictures emit only source
  /// attributes and deliberate edits, preserving untouched omissions.
  bool writesWrapDistance(PictureWrapDistanceEdge edge) =>
      _sourceWrapDistances == null ||
      _sourceWrapDistances!.contains(edge) ||
      _editedWrapDistances.contains(edge);

  /// altTitle API.
  String altTitle;

  /// altDescription API.
  String altDescription;

  /// shadow API.
  bool shadow;
  PictureOuterShadow? outerShadow;

  /// copy API.
  PictureAdjust copy() =>
      PictureAdjust(
          cropLeft: cropLeft,
          cropTop: cropTop,
          cropRight: cropRight,
          cropBottom: cropBottom,
          rotationDeg: rotationDeg,
          brightness: brightness,
          contrast: contrast,
          transparency: transparency,
          borderColor: borderColor,
          borderWidth: borderWidth,
          flipH: flipH,
          flipV: flipV,
          lockAspect: lockAspect,
          wrap: wrap,
          wrapSide: wrapSide,
          horizontalReference: horizontalReference,
          verticalReference: verticalReference,
          verticalAlignment: verticalAlignment,
          verticalAlignmentUsesWrapDistance: verticalAlignmentUsesWrapDistance,
          horizontalAlignment: horizontalAlignment,
          horizontalOffsetFromInside: horizontalOffsetFromInside,
          anchorToCharacter: anchorToCharacter,
          horizontalAlignmentUsesWrapDistance:
              horizontalAlignmentUsesWrapDistance,
          horizontalAlignmentUsesParagraphIndent:
              horizontalAlignmentUsesParagraphIndent,
          wrapOutline: wrapOutline,
          wrapOnlyFirstParagraph: wrapOnlyFirstParagraph,
          wrapDistT: wrapDistT,
          wrapDistB: wrapDistB,
          wrapDistL: wrapDistL,
          wrapDistR: wrapDistR,
          altTitle: altTitle,
          altDescription: altDescription,
          shadow: shadow,
          outerShadow: outerShadow,
        )
        .._sourceWrapDistances = _sourceWrapDistances
        .._editedWrapDistances.addAll(_editedWrapDistances);

  /// reset API.
  void reset() {
    cropLeft = 0;
    cropTop = 0;
    cropRight = 0;
    cropBottom = 0;
    rotationDeg = 0;
    brightness = 0;
    contrast = 1;
    transparency = 0;
    borderColor = '';
    borderWidth = 0;
    flipH = false;
    flipV = false;
    lockAspect = true;
    wrap = PictureWrap.inline;
    wrapSide = PictureWrapSide.bothSides;
    horizontalReference = null;
    verticalReference = null;
    verticalAlignment = null;
    verticalAlignmentUsesWrapDistance = false;
    horizontalAlignment = null;
    horizontalOffsetFromInside = false;
    anchorToCharacter = false;
    horizontalAlignmentUsesWrapDistance = false;
    horizontalAlignmentUsesParagraphIndent = false;
    wrapOutline = null;
    wrapOnlyFirstParagraph = false;
    wrapDistT = 0;
    wrapDistB = 0;
    wrapDistL = 9;
    wrapDistR = 9;
    altTitle = '';
    altDescription = '';
    shadow = false;
    outerShadow = null;
  }
}

/// Legend, labels, axes, and titles for a chart or diagram.
class ChartDisplay {
  /// ChartDisplay API.
  ChartDisplay({
    this.showLegend = true,
    this.showDataLabels = false,
    this.showAxes = true,
    this.showGridlines = true,
    this.showTitle = true,
    this.showPercent = false,
    this.legendPos = ChartLegendPos.bottom,
    this.titleSize,
    this.titleBold = true,
    this.titleOverlay = false,
    this.titleFamily,
    this.legendSize,
    this.legendFamily,
    this.dataLabelSize,
    this.dataLabelFamily,
    this.dataLabelColor,
    this.dataLabelBold = false,
    this.spreadsheetPieLayout = false,
    this.linkedTitle,
    this.categoryTitle = '',
    this.categoryTitleOverlay = false,
    this.valueTitle = '',
    this.valueTitleOverlay = false,
    this.gapWidth = 120,
    this.firstSliceAng = 0,
    this.holeSize = 50,
    this.ring = false,
    this.rtl = false,
    this.view3d = false,
    this.showHidden = false,
    this.ground,
    this.ink,
  });

  /// The underlying page color for a frameless chart. The page itself may
  /// also contain pictures or gradients. Null for a chart with a white frame.
  String? ground;

  /// The color of the letters, or null for dark ones.
  String? ink;

  /// The color of grid lines that have none of their own.
  String get gridColor => gridColorFor(ink);

  /// Those among letters of the color [ink] are darker if these are light.
  static String gridColorFor(String? ink) {
    final rgb = int.tryParse(ink ?? '', radix: 16);
    return rgb != null && (rgb >> 8 & 255) > 150 ? '7F7F7F' : 'D9D9D9';
  }

  /// The color that letters have which would be of the dark [color].
  String inkFor(String color) =>
      const {'000000', '222222', '333333', '595959'}.contains(color)
      ? ink ?? color
      : color;

  /// Whether a chart of a sheet shows the cells of hidden rows and columns.
  bool showHidden;

  /// showLegend API.
  bool showLegend;

  /// showDataLabels API.
  bool showDataLabels;

  /// showAxes API.
  bool showAxes;

  /// showGridlines API.
  bool showGridlines;

  /// showTitle API.
  bool showTitle;

  /// showPercent API.
  bool showPercent;

  /// legendPos API.
  ChartLegendPos legendPos;

  /// Point size of the authored chart title, when available.
  double? titleSize;

  /// Weight specified by the native chart title.
  bool titleBold;

  /// Authored title overlay. Null uses the spreadsheet default.
  bool? titleOverlay;

  /// Font specified by the native chart title.
  String? titleFamily;

  /// Point size of native legend text.
  double? legendSize;

  /// Typeface of native legend text.
  String? legendFamily;

  /// Point size of authored chart data labels.
  double? dataLabelSize;

  /// Typeface of authored chart data labels.
  String? dataLabelFamily;

  /// Explicit RGB color of authored pie labels.
  String? dataLabelColor;

  /// Whether authored pie labels use bold text.
  bool dataLabelBold;

  /// Whether this pie uses the spreadsheet's automatic bottom legend layout.
  bool spreadsheetPieLayout;

  /// The cells whose text is the title, and the title that the file had for
  /// them. A title that was changed since then is no longer that of the cells.
  ({SmlChartCells cells, String title})? linkedTitle;

  /// categoryTitle API.
  String categoryTitle;

  /// Authored category axis title overlay. Null uses the spreadsheet default.
  bool? categoryTitleOverlay;

  /// valueTitle API.
  String valueTitle;

  /// Authored value axis title overlay. Null uses the spreadsheet default.
  bool? valueTitleOverlay;

  /// gapWidth API.
  int gapWidth;

  /// firstSliceAng API.
  int firstSliceAng;

  /// holeSize API.
  int holeSize;

  /// Whether a pie has a hole of [holeSize] percent.
  bool ring;

  /// When true, chart XML is written with `c:chart/@rtl`.
  bool rtl;

  /// Oblique 3D chart (`bar3DChart` / `pie3DChart` plus `c:view3D`).
  bool view3d;

  /// copy API.
  ChartDisplay copy() => ChartDisplay(
    showLegend: showLegend,
    showDataLabels: showDataLabels,
    showAxes: showAxes,
    showGridlines: showGridlines,
    showTitle: showTitle,
    showPercent: showPercent,
    legendPos: legendPos,
    titleSize: titleSize,
    titleBold: titleBold,
    titleOverlay: titleOverlay,
    titleFamily: titleFamily,
    legendSize: legendSize,
    legendFamily: legendFamily,
    dataLabelSize: dataLabelSize,
    dataLabelFamily: dataLabelFamily,
    dataLabelColor: dataLabelColor,
    dataLabelBold: dataLabelBold,
    spreadsheetPieLayout: spreadsheetPieLayout,
    linkedTitle: linkedTitle,
    categoryTitle: categoryTitle,
    categoryTitleOverlay: categoryTitleOverlay,
    valueTitle: valueTitle,
    valueTitleOverlay: valueTitleOverlay,
    gapWidth: gapWidth,
    firstSliceAng: firstSliceAng,
    holeSize: holeSize,
    ring: ring,
    rtl: rtl,
    view3d: view3d,
    showHidden: showHidden,
    ground: ground,
    ink: ink,
  );
}

/// Class VisualPalette.
abstract final class VisualPalette {
  /// fills API.
  static const List<String> fills = <String>[
    '2B579A',
    '217346',
    'B7472A',
    'ED7D31',
    '7030A0',
    '5B9BD5',
    '00B0F0',
    'C00000',
    '548235',
    '833C0C',
  ];

  /// borders API.
  static const List<String> borders = <String>[
    '',
    '2B579A',
    '217346',
    'B7472A',
    '000000',
    'C9A227',
  ];

  /// nextFill API.
  static String nextFill(String current) {
    final int i = fills.indexOf(current.toUpperCase());
    return fills[(i + 1) % fills.length];
  }

  /// nextBorder API.
  static String nextBorder(String current) {
    final int i = borders.indexOf(current.toUpperCase());
    return borders[(i + 1) % borders.length];
  }
}

/// Width of styled text in chart coordinates.
typedef ChartTextMeasure =
    double Function(String text, double size, bool bold, String? family);

/// A measured grid of legend cells, in source order.
class OfficeChartLegend {
  /// Computes columns that fit the legend's available width.
  OfficeChartLegend(
    List<String> labels, {
    required double width,
    required double maxHeight,
    required double size,
    required String? family,
    ChartTextMeasure? measure,
    bool vertical = false,
    double keyWidth = 14,
    bool spreadsheetBottom = false,
    double singleRowGap = 0,
    double singleRowGutter = 0,
  }) {
    fontSize = size;
    if (labels.isEmpty || width <= keyWidth || maxHeight <= 0) return;
    final natural = [
      for (final text in labels)
        (measure?.call(text, size, false, family) ??
                text.runes.length * size * .51) +
            keyWidth,
    ];
    var columns = vertical
        ? 1
        : math.min(labels.length, (width / keyWidth).floor());
    final wrappedSpreadsheetLegend =
        spreadsheetBottom &&
        natural.fold(0.0, (sum, advance) => sum + advance) > width;
    final widest = wrappedSpreadsheetLegend ? natural.reduce(math.max) : 0.0;
    if (wrappedSpreadsheetLegend) {
      columns = (width / widest).floor().clamp(1, columns);
    }
    List<double> columnWidths(int count) {
      // A wrapped spreadsheet legend aligns its keys in equal columns.
      if (wrappedSpreadsheetLegend) return List.filled(count, widest);
      final widths = List.filled(count, 0.0);
      for (final (index, measured) in natural.indexed) {
        final col = index % count;
        widths[col] = math.max(widths[col], measured);
      }
      return widths;
    }

    var widths = columnWidths(columns);
    double total() => widths.fold(0.0, (sum, value) => sum + value);
    while (columns > 1 && total() > width) {
      columns--;
      widths = columnWidths(columns);
    }
    final rows = (labels.length / columns).ceil();
    final preferredRowHeight = spreadsheetBottom ? size * 1.8083 : size + 3;
    rowHeight = math.min(preferredRowHeight, maxHeight / rows);
    fontSize = math.min(size, math.max(1, rowHeight - 2));
    // A compact worksheet legend shares the spare width between the
    // entries and the outer gutters, with a point clear at each edge.
    final spareWidth = width - total();
    final gap = vertical || rows != 1
        ? 0.0
        : spreadsheetBottom
        ? math.min(
            singleRowGap,
            math.max(0.0, (spareWidth - 2) / (columns + 1)),
          )
        : singleRowGap * (columns - 1) + 2 * singleRowGutter <= spareWidth
        ? singleRowGap
        : 0.0;
    final offsets = <double>[
      vertical ? 0 : math.max(0, (width - total() - gap * (columns - 1)) / 2),
    ];
    for (final slot in widths) {
      offsets.add(offsets.last + slot + gap);
    }
    for (var i = 0; i < labels.length; i++) {
      final col = i % columns;
      entries.add((
        index: i,
        x: offsets[col],
        y: (i ~/ columns) * rowHeight,
        width: math.min(widths[col], width - offsets[col]),
      ));
    }
    height = rows * rowHeight;
  }

  /// Legend cells relative to the top left of the legend.
  final entries = <({int index, double x, double y, double width})>[];

  /// Height reserved for all legend rows.
  double height = 0;

  /// Height of a legend row.
  double rowHeight = 0;

  /// Effective size after accounting for the available height.
  late double fontSize;
}

/// Geometry shared by the editor and PDF pie-chart renderers.
class OfficePieLayout {
  /// Builds the pie, its slice labels and its legend in chart coordinates.
  OfficePieLayout(
    OfficeVisual visual,
    double width,
    double height, {
    ChartTextMeasure? measure,
  }) {
    final chart = visual.chart;
    final nativeBottom =
        chart.spreadsheetPieLayout &&
        chart.showLegend &&
        chart.legendPos == ChartLegendPos.bottom;
    final points = visual.points
        .where((point) => point.value.isFinite)
        .toList();
    titleSize = chart.titleSize ?? 11;
    titleLines = visual.chartTitleLines(width, titleSize, measure: measure);
    var left = 8.0;
    var right = width - 8;
    var top = titleLines.isEmpty ? 6.0 : titleSize * titleLines.length + 10;
    var bottom = height - 6;
    var plotFill = .4;
    var plotPadding = 3.0;
    if (chart.showLegend && points.isNotEmpty && right > left) {
      final side =
          chart.legendPos == ChartLegendPos.left ||
          chart.legendPos == ChartLegendPos.right ||
          chart.legendPos == ChartLegendPos.topRight;
      final available = right - left;
      final grid = OfficeChartLegend(
        points.map((point) => point.label).toList(),
        width: side
            ? available * .35
            : nativeBottom
            ? width * .90
            : available,
        maxHeight:
            (bottom - top) *
            (side
                ? 1
                : nativeBottom
                ? .8
                : .45),
        size: chart.legendSize ?? 8,
        family: chart.legendFamily,
        measure: measure,
        vertical: side,
        keyWidth: nativeBottom
            ? 13
            : math.max(14, (chart.legendSize ?? 8) * 1.2),
        spreadsheetBottom: nativeBottom,
        singleRowGap: nativeBottom ? chart.legendSize ?? 8 : 0,
      );
      legendSize = grid.fontSize;
      legendRowHeight = grid.rowHeight;
      final above = chart.legendPos == ChartLegendPos.top;
      final onLeft = chart.legendPos == ChartLegendPos.left;
      final singleRow = grid.height == grid.rowHeight;
      // One beside the pie takes the width of its texts.
      final sideWidth = grid.entries.fold(
        0.0,
        (most, entry) => math.max(most, entry.x + entry.width),
      );
      final legendX = side && !onLeft
          ? right - sideWidth
          : nativeBottom
          ? width * .05 + .35 * legendSize
          : left;
      final legendY = above || chart.legendPos == ChartLegendPos.topRight
          ? top
          : side
          ? (top + bottom - grid.height) / 2
          : bottom - grid.height - (nativeBottom && singleRow ? 1.5 : 0);
      if (nativeBottom) {
        legendKeySize = legendSize * .55;
        legendKeyX = 0;
        legendKeyY = (grid.rowHeight - legendKeySize) / 2 + legendSize * .15;
        legendTextX = legendSize * .786;
        legendBaseline = grid.rowHeight / 2 + legendSize * .48;
      } else {
        legendKeySize = math.max(
          math.min(6.0, legendSize * .7),
          legendSize * .55,
        );
        legendTextX = math.max(10, legendSize);
        legendKeyY = (grid.rowHeight - legendKeySize) / 2;
        legendBaseline = legendSize + 1;
      }
      for (final entry in grid.entries) {
        legend.add((
          point: points[entry.index],
          x: legendX + entry.x,
          y: legendY + entry.y,
          width: entry.width,
        ));
      }
      if (side) {
        if (onLeft) {
          left += sideWidth + 6;
        } else {
          right -= sideWidth + 6;
        }
      } else if (nativeBottom) {
        // The pie fits within its plot after the title, legend and room for
        // outside data labels have been reserved.
        // A title that overlays the plot does not consume title height.
        // Excel still leaves a top margin proportional to the legend font.
        top = chart.titleOverlay != false && titleLines.isNotEmpty
            ? legendSize * (44 / 35)
            : titleSize * titleLines.length + legendSize * 2.5545;
        bottom = legendY - legendSize * (31 / 28);
        plotFill = .4375;
        plotPadding = 0;
      } else if (above) {
        top += grid.height;
      } else {
        bottom -= grid.height;
      }
    }
    cx = (left + right) / 2;
    cy = (top + bottom) / 2;
    radius = math.max(
      0,
      math.min(right - left, bottom - top) * plotFill - plotPadding,
    );
    if (points.isEmpty || radius == 0) return;
    if (visual.importedRings case final rings? when chart.ring) {
      _placeRings(visual, rings, measure);
      return;
    }
    final largest = points.fold(
      0.0,
      (maximum, point) => math.max(maximum, point.value.abs()),
    );
    if (largest == 0) return;
    final total = points.fold(
      0.0,
      (sum, point) => sum + point.value.abs() / largest,
    );
    final shares = [
      for (final point in points) (point.value.abs() / largest) / total,
    ];
    final percentages = chart.showPercent
        ? _wholePercentages(shares)
        : const <int>[];
    var start = (chart.firstSliceAng - 90) * math.pi / 180;
    for (final (index, point) in points.indexed) {
      final sweep = 2 * math.pi * shares[index];
      final label = chart.showPercent
          ? '${percentages[index]}%'
          : chart.showDataLabels
          ? OfficeLineChart.formatTick(point.value)
          : '';
      if (sweep > 0 || label.isNotEmpty) {
        slices.add((
          point: point,
          start: start,
          sweep: sweep,
          label: label,
          radius: radius,
        ));
      }
      start += sweep;
    }
    _placeDataLabels(
      chart,
      width,
      height,
      measure,
      bestFit: nativeBottom,
      percentages: percentages,
    );
  }

  /// Several rings around each other. The slices of the outer ones come first,
  /// so that those of the inner ones lie on top of them.
  void _placeRings(
    OfficeVisual visual,
    List<ChartSeries> rings,
    ChartTextMeasure? measure,
  ) {
    final chart = visual.chart;
    final hole = chart.holeSize.clamp(10, 90) / 100;
    final size = chart.dataLabelSize ?? 9;
    for (final (index, ring) in rings.indexed.toList().reversed) {
      final points = ring.points
          .where((point) => point.value.isFinite)
          .toList();
      final largest = points.fold(
        0.0,
        (maximum, point) => math.max(maximum, point.value.abs()),
      );
      if (largest == 0) continue;
      final total = points.fold(
        0.0,
        (sum, point) => sum + point.value.abs() / largest,
      );
      final shares = [
        for (final point in points) (point.value.abs() / largest) / total,
      ];
      final percentages = chart.showPercent
          ? _wholePercentages(shares)
          : const <int>[];
      final width = (1 - hole) / rings.length;
      final outer = radius * (hole + width * (index + 1));
      final middle = outer - radius * width / 2;
      var start = (chart.firstSliceAng - 90) * math.pi / 180;
      for (final (index, point) in points.indexed) {
        final sweep = 2 * math.pi * shares[index];
        final label = chart.showPercent
            ? '${percentages[index]}%'
            : chart.showDataLabels
            ? OfficeLineChart.formatTick(point.value)
            : '';
        if (sweep > 0) {
          slices.add((
            point: point,
            start: start,
            sweep: sweep,
            label: label,
            radius: outer,
          ));
        }
        if (sweep > 0 && label.isNotEmpty) {
          final angle = start + sweep / 2;
          dataLabels.add((
            text: label,
            x: cx + middle * math.cos(angle),
            y: cy + middle * math.sin(angle),
            width:
                measure?.call(
                  label,
                  size,
                  chart.dataLabelBold,
                  chart.dataLabelFamily,
                ) ??
                label.length * size * .5,
          ));
        }
        start += sweep;
      }
    }
  }

  void _placeDataLabels(
    ChartDisplay chart,
    double width,
    double height,
    ChartTextMeasure? measure, {
    required bool bestFit,
    required List<int> percentages,
  }) {
    final size = chart.dataLabelSize ?? 9;
    // The labels on evenly divided pies sit closer to the outer arc
    // because their wedges leave enough space for the full text there.
    final evenlyDivided = slices.every((slice) => slice.sweep >= math.pi / 2);
    final innerRadius = radius * (evenlyDivided ? .83 : .79);
    // On overlaid plots, Excel keeps inside labels a font-relative distance
    // from the arc as the plot grows. Keep the usual fit test for narrow slices.
    final insideDistance = chart.titleOverlay != false && titleLines.isNotEmpty
        ? math.max(innerRadius, radius - size * 1.35)
        : innerRadius;
    final exterior = <(int, double)>[];
    final occupied = <({String text, double x, double y, double width})>[];
    final usePercentageAngles =
        bestFit && evenlyDivided && percentages.isNotEmpty;
    var percentageStart = slices.firstOrNull?.start ?? 0;
    for (final (index, slice) in slices.indexed) {
      if (slice.label.isEmpty) continue;
      final percentageSweep = usePercentageAngles
          ? percentages[index] * math.pi / 50
          : 0.0;
      final angle = slice.start + slice.sweep / 2;
      final percentageAngle = percentageStart + percentageSweep / 2;
      percentageStart += percentageSweep;
      final advance =
          bestFit ||
              chart.dataLabelSize != null ||
              chart.dataLabelFamily != null ||
              chart.dataLabelBold
          ? measure?.call(
                  slice.label,
                  size,
                  chart.dataLabelBold,
                  chart.dataLabelFamily,
                ) ??
                slice.label.length * size * .5
          : slice.label.length * 4.0;
      final outside = bestFit
          ? slice.sweep * innerRadius < advance + size * .35
          : slice.sweep < .22;
      final distance = bestFit
          ? outside
                ? radius + size
                : insideDistance
          : radius * (outside ? 1.10 : .73);
      final radialY = distance * math.sin(angle);
      final exactX = distance * math.cos(angle);
      // On broad worksheet slices facing up or down, the printed
      // percentage controls the horizontal inset from the vertical axis.
      // Keep height tied to the slice geometry.
      final radialX = usePercentageAngles && radialY.abs() > exactX.abs()
          ? distance * math.cos(percentageAngle)
          : exactX;
      // On an overlaid worksheet pie, wide slices pointing toward either
      // side inset the label and move it away from the horizontal diameter.
      final sideLabelWeight =
          bestFit &&
              !outside &&
              chart.titleOverlay != false &&
              titleLines.isNotEmpty &&
              slice.sweep >= math.pi * .8
          ? ((size * 4 - radialY.abs()) / (size * 1.5)).clamp(0.0, 1.0)
          : 0.0;
      final label = (
        text: slice.label,
        x: cx + radialX - sideLabelWeight * size * .3 * radialX.sign,
        y:
            cy +
            radialY +
            sideLabelWeight * math.min(size / 2, radialY.abs()) * radialY.sign,
        width: advance,
      );
      if (bestFit && outside) {
        exterior.add((dataLabels.length, angle));
      } else if (bestFit) {
        occupied.add(label);
      }
      dataLabels.add(label);
    }
    // Dense charts keep their radial anchors. Searching for empty positions
    // is useful only when the frame can accommodate the labels.
    if (exterior.isEmpty || dataLabels.length > 32) return;
    final top = titleSize * titleLines.length + 8;
    final bottom = legend.firstOrNull?.y ?? height - 6;
    final middle = (exterior.length - 1) / 2;
    final order = List<int>.generate(exterior.length, (index) => index)
      ..sort((a, b) {
        final centerFirst = (a - middle).abs().compareTo((b - middle).abs());
        return centerFirst == 0 ? a.compareTo(b) : centerFirst;
      });
    bool overlaps(
      double x,
      double y,
      double span,
      double bx,
      double by,
      double bSpan,
    ) =>
        (bx - x).abs() < (span + bSpan) / 2 + size * .4 &&
        (by - y).abs() < size * 1.3;
    final centralAngle = exterior[order.first].$2;
    final centralCos = math.cos(centralAngle);
    final sideCluster = centralCos.abs() > math.sin(centralAngle).abs();
    final insideLabels = occupied.toList(growable: false);
    final preferred = [for (final (index, _) in exterior) dataLabels[index]];
    final neighbors = [
      for (var i = 0; i < preferred.length; i++)
        if (sideCluster)
          [
            for (var j = 0; j < preferred.length; j++)
              if (j != i &&
                  overlaps(
                    preferred[i].x,
                    preferred[i].y,
                    preferred[i].width,
                    preferred[j].x,
                    preferred[j].y,
                    preferred[j].width,
                  ))
                j,
          ]
        else
          const <int>[],
    ];
    if (sideCluster) {
      // A cluster at the side of the pie can leave both ends near their
      // slices by placing the most crowded labels after their neighbors.
      order.sort((a, b) {
        final byDegree = neighbors[a].length.compareTo(neighbors[b].length);
        if (byDegree != 0) return byDegree;
        final byVertical = math
            .sin(exterior[b].$2)
            .abs()
            .compareTo(math.sin(exterior[a].$2).abs());
        return byVertical == 0 ? a.compareTo(b) : byVertical;
      });
    }
    final placed = <int>[];
    for (final i in order) {
      final (index, angle) = exterior[i];
      final sin = math.sin(angle);
      final cos = math.cos(angle);
      var label = dataLabels[index];
      if (sin < -cos.abs()) {
        // Align nearly vertical labels without pulling a label across
        // its slice's natural radial position.
        var dx = math.min(label.width / 2, size * .4);
        var center = label.x;
        for (final inside in insideLabels) {
          final separation = (inside.x - label.x).abs();
          final drop = inside.y - label.y;
          if (separation < dx && drop >= size * 1.3 && drop <= size * 3.5) {
            center = inside.x;
            dx = separation;
          }
        }
        label = (text: label.text, x: center, y: label.y, width: label.width);
      }
      var best = label;
      var cost = double.infinity;
      double? neighborX;
      var neighborSin = 0.0;
      var neighborWidth = 0.0;
      var nearest = double.infinity;
      for (final j in placed) {
        final (otherIndex, otherAngle) = exterior[j];
        final other = dataLabels[otherIndex];
        final dx = label.x - other.x;
        final dy = label.y - other.y;
        final distance = dx * dx + dy * dy;
        if (distance < nearest &&
            overlaps(
              label.x,
              label.y,
              label.width,
              other.x,
              other.y,
              other.width,
            )) {
          nearest = distance;
          neighborX = other.x;
          neighborSin = math.sin(otherAngle);
          neighborWidth = other.width;
        }
      }
      // Reserve an outer column for labels squeezed by two neighbors.
      // The edge label also leaves room for its unplaced neighbor.
      final direction = cos.sign;
      double? outwardLimit;
      final adjacent = neighbors[i];
      if (adjacent.length > 1) {
        for (final j in placed.where(adjacent.contains)) {
          final edge = dataLabels[exterior[j].$1].x + direction * size * 1.2;
          if (outwardLimit == null ||
              direction * edge > direction * outwardLimit) {
            outwardLimit = edge;
          }
        }
      } else if (neighborX == null &&
          adjacent.any((j) => direction * (label.x - preferred[j].x) > 0)) {
        outwardLimit = label.x + direction * size * 1.2;
      }
      for (var radial = 0; radial <= 10; radial++) {
        for (var tangent = -8; tangent <= 8; tangent++) {
          var score = radial * radial + 1.45 * tangent * tangent;
          if (score >= cost) continue;
          final step = size * .3;
          final x = label.x + step * (radial * cos - tangent * sin);
          final y = label.y + step * (radial * sin + tangent * cos);
          if (neighborX != null) {
            // Leave room outside the nearby label, or on the other side
            // of the axis for a slice pointing almost straight up or down.
            final penalty = cos.abs() < .25
                ? math.max(
                    centralCos.sign * (x - neighborX) +
                        (label.width + neighborWidth) / 2 +
                        size * .4,
                    centralCos.sign * (x - cx) + label.width / 2 + size * .25,
                  )
                : sin.abs() > neighborSin.abs()
                ? cos.sign * (neighborX - x) + size * .45
                : 0.0;
            if (penalty > 0) score += .4 * penalty * penalty;
          }
          if (outwardLimit != null) {
            final penalty = direction * (outwardLimit - x);
            if (penalty > 0) score += .4 * penalty * penalty;
          }
          if (score >= cost) continue;
          if (x - label.width / 2 < 4 ||
              x + label.width / 2 > width - 4 ||
              y - size / 2 < top ||
              y + size / 2 > bottom ||
              occupied.any(
                (other) =>
                    overlaps(x, y, label.width, other.x, other.y, other.width),
              )) {
            continue;
          }
          best = (text: label.text, x: x, y: y, width: label.width);
          cost = score;
        }
      }
      dataLabels[index] = best;
      occupied.add(best);
      placed.add(i);
    }
  }

  static List<int> _wholePercentages(List<double> shares) {
    final exact = shares.map((share) => share * 100).toList();
    final result = exact.map((value) => value.floor()).toList();
    final remaining =
        100 - result.fold<int>(0, (total, value) => total + value);
    // Distribute the rounding remainder so visible labels sum to 100%.
    final order = List<int>.generate(exact.length, (index) => index)
      ..sort((a, b) {
        final byRemainder = (exact[b] - result[b]).compareTo(
          exact[a] - result[a],
        );
        return byRemainder == 0 ? a.compareTo(b) : byRemainder;
      });
    for (final index in order.take(math.max(0, remaining))) {
      result[index]++;
    }
    return result;
  }

  /// Drawn slices and labels, in source order, those of outer rings first.
  final slices =
      <
        ({
          ChartPoint point,
          double start,
          double sweep,
          String label,
          double radius,
        })
      >[];

  /// Label centers and measured advances in chart coordinates, in slice order.
  final dataLabels = <({String text, double x, double y, double width})>[];

  /// Legend entries with local bounds.
  final legend = <({ChartPoint point, double x, double y, double width})>[];

  /// Effective font size for the legend.
  double legendSize = 8;

  /// Legend row height used by both renderers.
  double legendRowHeight = 12;

  double legendKeySize = 0;
  double legendKeyX = 2;
  double legendKeyY = 0;
  double legendTextX = 10;
  double legendBaseline = 9;

  /// Chart title size in points.
  late final double titleSize;

  /// Chart title broken at word boundaries.
  late final List<String> titleLines;

  /// Horizontal position of the pie center within the chart.
  late final double cx;

  /// Vertical position of the pie center within the chart.
  late final double cy;

  /// Radius of the chart's pie.
  late final double radius;
}

/// Bottom legend shared by the worksheet preview and PDF line chart.
class OfficeLineLegendLayout {
  OfficeLineLegendLayout(
    OfficeLineChart chart,
    ChartDisplay display, {
    required double width,
    required double height,
    ChartTextMeasure? measure,
  }) : worksheet = chart.usesWorksheetLayout(display),
       size = display.legendSize ?? 8 {
    final keyWidth = worksheet ? size * 3.76 : 22.0;
    grid = OfficeChartLegend(
      display.showLegend
          ? chart.series.map((series) => series.name).toList()
          : [],
      width: width - 24,
      maxHeight: height * .28,
      size: size,
      family: display.legendFamily,
      measure: measure,
      keyWidth: keyWidth,
      singleRowGap: worksheet ? size * .933 : 0,
      // Worksheet line legends use the extra spacing when a key slot
      // still fits at each end of the row.
      singleRowGutter: worksheet ? keyWidth : 0,
    );
    // The title above a bottom legend stays with that legend as category
    // labels move between the bottom of the plot and the zero crossing.
    categoryTitleBaselineFromBottom =
        worksheet &&
            display.categoryTitle.isNotEmpty &&
            display.categoryTitleOverlay != false &&
            grid.entries.isNotEmpty
        ? -grid.height - bottomInset - 1.6 * grid.fontSize
        : null;
  }

  final bool worksheet;
  final double size;
  late final OfficeChartLegend grid;

  /// Baseline relative to the chart bottom for an overlaid category title.
  late final double? categoryTitleBaselineFromBottom;

  double get leftInset => worksheet ? size * 2.215 : 12;
  double get bottomInset => worksheet ? size : 5;
  double get keyStart => worksheet ? 0 : 2;
  double get keyEnd => worksheet ? size * 1.92 : 15;
  double get keyCenter => worksheet ? size * .94 : 8;
  double get keyY => grid.rowHeight / 2 + (worksheet ? size * .15 : 0);
  double get keyWidth => worksheet ? size * .2 : 1.2;
  double get markerRadius => worksheet ? size * .3 : 2;
  double get textInset => worksheet ? size * 2.12 : 17;
}

/// DrawingML text properties for the value labels of a line chart series.
typedef LinePointLabelStyle = ({
  double size,
  String? family,
  String color,
  bool bold,
});

/// A label formatted by its source cell, including a number format color.
typedef LinkedLinePointLabel = ({String text, String? color});

/// Placement of a value label relative to a line chart point.
enum LineLabelPosition { above, below, left, right, center }

/// Read-only line-chart data projected from an imported DrawingML cache.
class OfficeLineChart {
  /// Creates a chart whose point X values are zero-based category indices.
  OfficeLineChart({
    required List<String> categories,
    required List<ChartSeries> series,
    required this.connectGaps,
    this.stacking = ChartStacking.none,
    this.stock,
    List<String?> labelFormats = const [],
    List<LinePointLabelStyle> labelStyles = const [],
    List<LineLabelPosition> labelPositions = const [],
    this.locale = 'en_US',
    this.betweenCategories = false,
    this.labelsAtZero = false,
    this.spreadsheetAxis = false,
    this.minimum,
    this.maximum,
    this.majorUnit,
    this.axisFormat,
    this.axisLocale,
    this.axisLabelSize,
    this.axisLabelFamily,
    List<double?> lineWidths = const [],
    List<double?> markerSizes = const [],
    List<bool> smoothSeries = const [],
    List<int> nativeSeriesIndices = const [],
    List<Map<int, LinkedLinePointLabel>> linkedPointLabels = const [],
  }) : categories = List.unmodifiable(categories),
       series = List.unmodifiable(series),
       labelFormats = List.unmodifiable(labelFormats),
       labelStyles = List.unmodifiable(labelStyles),
       labelPositions = List.unmodifiable(labelPositions),
       lineWidths = List.unmodifiable(lineWidths),
       markerSizes = List.unmodifiable(markerSizes),
       smoothSeries = List.unmodifiable(smoothSeries),
       nativeSeriesIndices = List.unmodifiable(nativeSeriesIndices),
       _linkedPointLabels = List.unmodifiable(
         linkedPointLabels.map(Map<int, LinkedLinePointLabel>.unmodifiable),
       );

  /// Shared category axis, including slots with missing values.
  final List<String> categories;

  /// Each series keeps its own name, color, and indexed values.
  final List<ChartSeries> series;

  /// Whether each line lies on the ones before.
  final ChartStacking stacking;

  /// Set if the series are prices, which lie over their volumes.
  final ChartStock? stock;

  /// Name of the native chart group that holds the series.
  String get element => stock == null ? 'lineChart' : 'stockChart';

  /// Whether a line spans empty cells.
  final bool connectGaps;

  /// Source format for each enabled series' point labels.
  final List<String?> labelFormats;

  /// Text styles parallel to [series], with default values for omitted properties.
  final List<LinePointLabelStyle> labelStyles;

  /// Authored positions parallel to [series].
  final List<LineLabelPosition> labelPositions;

  /// Value-label placement for a series.
  LineLabelPosition pointLabelPosition(int seriesIndex) =>
      labelPositions.elementAtOrNull(seriesIndex) ?? LineLabelPosition.above;

  /// Horizontal offset of the label's leading edge from the point.
  double pointLabelLeft(
    int seriesIndex,
    double width, {
    required bool worksheet,
  }) {
    final gap = worksheet ? markerSize(seriesIndex) / 2 + 5 : 4.0;
    return switch (pointLabelPosition(seriesIndex)) {
      LineLabelPosition.left => -width - gap,
      LineLabelPosition.right => gap,
      _ => -width / 2,
    };
  }

  LinePointLabelStyle pointLabelStyle(int seriesIndex, {int? categoryIndex}) {
    final style =
        labelStyles.elementAtOrNull(seriesIndex) ??
        (size: 7.0, family: null, color: '222222', bold: false);
    final color = _linkedPointLabels
        .elementAtOrNull(seriesIndex)?[categoryIndex]
        ?.color;
    return color == null
        ? style
        : (
            size: style.size,
            family: style.family,
            color: color,
            bold: style.bold,
          );
  }

  /// Language used by the native chart's labels.
  final String locale;

  /// Leave half a category slot to either side of the line.
  final bool betweenCategories;

  /// Display categories beside the horizontal zero axis.
  final bool labelsAtZero;

  /// Use the automatic scale for a native spreadsheet value axis.
  final bool spreadsheetAxis;

  /// Explicit value-axis settings, when present.
  final double? minimum;
  final double? maximum;
  final double? majorUnit;
  final String? axisFormat;
  final String? axisLocale;
  final double? axisLabelSize;
  final String? axisLabelFamily;

  /// Authored stroke widths and marker diameters in worksheet points.
  final List<double?> lineWidths;
  final List<double?> markerSizes;

  /// Whether each imported series draws smoothed segments.
  final List<bool> smoothSeries;

  /// Indices of the projected series in the preserved native chart part.
  final List<int> nativeSeriesIndices;
  final List<Map<int, LinkedLinePointLabel>> _linkedPointLabels;

  double lineWidth(int seriesIndex, double fallback) =>
      lineWidths.elementAtOrNull(seriesIndex) ?? fallback;

  double markerSize(int seriesIndex) =>
      markerSizes.elementAtOrNull(seriesIndex) ?? 4;

  /// Refresh source values independently of the chart's display settings.
  OfficeLineChart withSeries(
    List<ChartSeries> series, {
    List<Map<int, LinkedLinePointLabel>>? linkedPointLabels,
    String? axisLocale,
    List<String>? categories,
  }) => OfficeLineChart(
    categories: categories ?? this.categories,
    series: series,
    connectGaps: connectGaps,
    stacking: stacking,
    stock: stock,
    labelFormats: labelFormats,
    labelStyles: labelStyles,
    labelPositions: labelPositions,
    locale: locale,
    betweenCategories: betweenCategories,
    labelsAtZero: labelsAtZero,
    spreadsheetAxis: spreadsheetAxis,
    minimum: minimum,
    maximum: maximum,
    majorUnit: majorUnit,
    axisFormat: axisFormat,
    axisLocale: axisLocale ?? this.axisLocale,
    axisLabelSize: axisLabelSize,
    axisLabelFamily: axisLabelFamily,
    lineWidths: lineWidths,
    markerSizes: markerSizes,
    smoothSeries: smoothSeries,
    nativeSeriesIndices: nativeSeriesIndices,
    linkedPointLabels: linkedPointLabels ?? _linkedPointLabels,
  );

  /// This without the categories at [places], which leave no gap.
  OfficeLineChart without(Set<int> places) {
    final next = _placesWithout(places, categories.length);
    return OfficeLineChart(
      categories: [
        for (final (index, label) in categories.indexed)
          if (next.containsKey(index)) label,
      ],
      series: [for (final item in series) _seriesAt(item, next)],
      connectGaps: connectGaps,
      stacking: stacking,
      stock: stock,
      labelFormats: labelFormats,
      labelStyles: labelStyles,
      labelPositions: labelPositions,
      locale: locale,
      betweenCategories: betweenCategories,
      labelsAtZero: labelsAtZero,
      spreadsheetAxis: spreadsheetAxis,
      minimum: minimum,
      maximum: maximum,
      majorUnit: majorUnit,
      axisFormat: axisFormat,
      axisLocale: axisLocale,
      axisLabelSize: axisLabelSize,
      axisLabelFamily: axisLabelFamily,
      lineWidths: lineWidths,
      markerSizes: markerSizes,
      smoothSeries: smoothSeries,
      nativeSeriesIndices: nativeSeriesIndices,
      linkedPointLabels: [
        for (final labels in _linkedPointLabels)
          {
            for (final MapEntry(:key, :value) in labels.entries)
              ?next[key]: value,
          },
      ],
    );
  }

  /// This without the series at [places].
  OfficeLineChart withoutSeries(Set<int> places) => places.isEmpty
      ? this
      : OfficeLineChart(
          categories: categories,
          series: _listWithout(series, places),
          connectGaps: connectGaps,
          stacking: stacking,
          stock: stock?.withoutSeries(places),
          labelFormats: _listWithout(labelFormats, places),
          labelStyles: _listWithout(labelStyles, places),
          labelPositions: _listWithout(labelPositions, places),
          locale: locale,
          betweenCategories: betweenCategories,
          labelsAtZero: labelsAtZero,
          spreadsheetAxis: spreadsheetAxis,
          minimum: minimum,
          maximum: maximum,
          majorUnit: majorUnit,
          axisFormat: axisFormat,
          axisLocale: axisLocale,
          axisLabelSize: axisLabelSize,
          axisLabelFamily: axisLabelFamily,
          lineWidths: _listWithout(lineWidths, places),
          markerSizes: _listWithout(markerSizes, places),
          smoothSeries: _listWithout(smoothSeries, places),
          nativeSeriesIndices: _listWithout(nativeSeriesIndices, places),
          linkedPointLabels: _listWithout(_linkedPointLabels, places),
        );

  /// Trace a line in display coordinates with gaps and authored smoothing.
  void traceSeries(
    int seriesIndex, {
    required double Function(int) category,
    required double Function(double) ordinate,
    required void Function(double, double) moveTo,
    required void Function(double, double) lineTo,
    required void Function(double, double, double, double, double, double)
    curveTo,
  }) {
    final points = placed[seriesIndex].points;
    final smooth = smoothSeries.elementAtOrNull(seriesIndex) ?? false;
    bool joins(ChartPoint a, ChartPoint b) => connectGaps || a.x! + 1 == b.x;
    var startX = 0.0;
    var startY = 0.0;
    for (final (index, point) in points.indexed) {
      final endX = category(point.x!.toInt());
      final endY = ordinate(point.value);
      if (index == 0 || !joins(points[index - 1], point)) {
        moveTo(endX, endY);
      } else if (smooth && endX != startX) {
        final previous = points[index - 1];
        final before = index >= 2 ? points[index - 2] : null;
        final after = points.elementAtOrNull(index + 1);
        final span = endX - startX;
        final rise = endY - startY;
        final beforeX = before != null && joins(before, previous)
            ? category(before.x!.toInt())
            : startX;
        final afterX = after != null && joins(point, after)
            ? category(after.x!.toInt())
            : endX;
        // Match Excel's cubic segments with a centered tangent at interior
        // samples and a one-sided tangent at the edges of contiguous runs.
        final startRise = beforeX != startX
            ? (endY - ordinate(before!.value)) * span / (endX - beforeX)
            : rise;
        final endRise = afterX != endX
            ? (ordinate(after!.value) - startY) * span / (afterX - startX)
            : rise;
        curveTo(
          startX + span / 3,
          startY + startRise / 3,
          endX - span / 3,
          endY - endRise / 3,
          endX,
          endY,
        );
      } else {
        lineTo(endX, endY);
      }
      startX = endX;
      startY = endY;
    }
  }

  /// A formatted label, or an empty string when its series has labels disabled.
  String pointLabel(int seriesIndex, double value, {int? categoryIndex}) {
    final format = labelFormats.elementAtOrNull(seriesIndex);
    if (format == null) return '';
    return _linkedPointLabels
            .elementAtOrNull(seriesIndex)?[categoryIndex]
            ?.text ??
        _format(value, format);
  }

  /// Numeric axis labels follow the workbook locale when available.
  String axisLabel(double value, {String? locale}) => _format(
    value,
    axisFormat ?? (value.abs() >= 1 || value == 0 ? '#,##0' : '0.###'),
    localeOverride: locale ?? axisLocale,
  );

  /// Standard spreadsheet arrangements with a bottom legend and centered slots.
  bool usesWorksheetLayout(ChartDisplay display) =>
      spreadsheetAxis &&
      betweenCategories &&
      display.showAxes &&
      display.legendPos == ChartLegendPos.bottom &&
      axisLabelSize != null;

  /// Plot insets used by standard worksheets with centered category slots.
  ({double left, double top, double right, double bottom})? worksheetInsets(
    ChartDisplay display, {
    required double titleHeight,
    required double legendHeight,
    required double widestAxisLabel,
    required bool signed,
  }) {
    if (!usesWorksheetLayout(display)) return null;
    final labels = axisLabelSize!;
    final labelsOnZeroLine = labelsAtZero && signed;
    final valueTitleReservesSpace =
        display.valueTitle.isNotEmpty && display.valueTitleOverlay == false;
    final categoryInset = display.categoryTitle.isEmpty
        ? 2.3
        : display.categoryTitleOverlay == false
        ? 3.73
        // Category labels drawn at zero need less space below the plot.
        : labelsOnZeroLine
        ? 2.2185
        : 1.6134;
    return (
      left: widestAxisLabel + labels * (valueTitleReservesSpace ? 3.7 : 1.6),
      top: titleHeight > 0 && display.titleOverlay != false
          ? labels * 1.11025
          : titleHeight + labels * 2.4,
      right: labels * 1.1,
      bottom:
          legendHeight + labels * (categoryInset + (labelsOnZeroLine ? 0 : 2)),
    );
  }

  String _format(double value, String code, {String? localeOverride}) {
    final verified = Intl.verifiedLocale(
      localeOverride ?? locale,
      NumberFormat.localeExists,
      onFailure: (_) => 'en_US',
    );
    final symbols = NumberFormat.decimalPattern(verified).symbols;
    return applyNumberFormat(
      value,
      code,
      displayDecimalSeparator: symbols.DECIMAL_SEP,
      displayGroupSeparator: symbols.GROUP_SEP,
    );
  }

  /// Regular grid ticks that enclose the data range.
  List<double> get axisTicks {
    return _chartValueTicks(
      limits,
      minimum,
      maximum,
      majorUnit,
      spreadsheetAxis,
    );
  }

  static List<double> _chartValueTicks(
    ({double min, double max}) range,
    double? minimum,
    double? maximum,
    double? majorUnit,
    bool spreadsheetAxis, {
    int targetIntervals = 8,
  }) {
    final span = range.max - range.min;
    if (span.isFinite && span > 1e-300 && span < 1e300) {
      final target = span / targetIntervals;
      final power = math
          .pow(10, (math.log(target) / math.ln10).floor())
          .toDouble();
      final scale = target / power;
      const steps = [1.0, 2.0, 2.5, 5.0, 10.0];
      final interval = spreadsheetAxis
          ? const [
              1.0,
              2.0,
              5.0,
            ].lastWhere((step) => step <= scale, orElse: () => 1.0)
          : steps.reduce(
              (a, b) => (a - scale).abs() <= (b - scale).abs() ? a : b,
            );
      final automaticStep = interval * power;
      final fixedStep = majorUnit;
      final step =
          fixedStep != null &&
              fixedStep.isFinite &&
              fixedStep > 0 &&
              span / fixedStep <= 500
          ? fixedStep
          : automaticStep;
      final padding = spreadsheetAxis ? span * .05 : 0;
      final first =
          minimum ??
          ((range.min < 0 ? range.min - padding : range.min) / step).floor() *
              step;
      final last =
          maximum ??
          ((range.max > 0 ? range.max + padding : range.max) / step).ceil() *
              step;
      final intervals = (last - first) / step;
      if (intervals.isFinite && intervals > 0 && intervals <= 512) {
        final count = (intervals + 1e-8).floor();
        return [
          for (var i = 0; i <= count; i++) first + i * step,
          if (intervals - count > 1e-8) last,
        ];
      }
    }
    return [
      for (var i = 0; i <= 4; i++) range.min * (1 - i / 4) + range.max * i / 4,
    ];
  }

  /// The [series] with the values at which their points are drawn.
  late final List<ChartSeries> placed = stacking == ChartStacking.none
      ? series
      : _stacked();

  List<ChartSeries> _stacked() {
    final whole = <int, double>{};
    if (stacking == ChartStacking.percent) {
      for (final item in series) {
        for (final point in item.points) {
          final category = point.x!.toInt();
          whole[category] = (whole[category] ?? 0) + point.value.abs();
        }
      }
    }
    final reached = <int, double>{};
    return [
      for (final item in series)
        ChartSeries(
          name: item.name,
          color: item.color,
          points: [
            for (final point in item.points)
              point.copyWith(
                value: () {
                  final category = point.x!.toInt();
                  final sum = (reached[category] ?? 0) + point.value;
                  reached[category] = sum;
                  final all = whole[category] ?? 0;
                  return all == 0 ? sum : sum / all;
                }(),
              ),
          ],
        ),
    ];
  }

  /// Shared signed limits for all series.
  ({double min, double max}) get limits {
    var min = 0.0;
    var max = 0.0;
    for (final series in placed) {
      for (final point in series.points) {
        min = math.min(min, point.value);
        max = math.max(max, point.value);
      }
    }
    final first = minimum ?? min;
    final last = maximum ?? (min == max ? 1 : max);
    return first < last ? (min: first, max: last) : (min: min, max: max);
  }

  /// Fraction of the shared category axis occupied by a point.
  double categoryFraction(int index) => categories.length < 2
      ? 0.5
      : betweenCategories
      ? (index + .5) / categories.length
      : index / (categories.length - 1);

  /// Interpolates a finite value on a shared axis, including signed values.
  static double valueFraction(double value, ({double min, double max}) limits) {
    final span = limits.max - limits.min;
    if (span.isFinite) return (value - limits.min) / span;
    return (value / 2 - limits.min / 2) / (limits.max / 2 - limits.min / 2);
  }

  /// Category labels to paint without crowding the axis.
  Iterable<int> get labelIndices sync* {
    final last = categories.length - 1;
    final step = math.max(1, (last / 7).ceil());
    for (var index = 0; index < last; index += step) {
      yield index;
    }
    if (last >= 0) yield last;
  }

  /// Compact labels for the display axis.
  static String formatTick(double value) {
    final (divisor, suffix) = switch (value.abs()) {
      >= 1e12 => (1e12, 'T'),
      >= 1e9 => (1e9, 'B'),
      >= 1e6 => (1e6, 'M'),
      >= 1e3 => (1e3, 'k'),
      _ => (1.0, ''),
    };
    if (value == 0) return '0';
    var text = (value / divisor).toStringAsPrecision(3);
    if (text.contains('.') && !text.contains('e')) {
      text = text
          .replaceFirst(RegExp(r'0+$'), '')
          .replaceFirst(RegExp(r'\.$'), '');
    }
    return '$text$suffix';
  }
}

/// [list] without what is at [places], for lists that go with the series.
List<T> _listWithout<T>(List<T> list, Set<int> places) => [
  for (final (index, item) in list.indexed)
    if (!places.contains(index)) item,
];

/// Where the places below [count] go when those of [hidden] are left out.
Map<int, int> _placesWithout(Set<int> hidden, int count) {
  final next = <int, int>{};
  for (var i = 0; i < count; i++) {
    if (!hidden.contains(i)) next[i] = next.length;
  }
  return next;
}

ChartSeries _seriesAt(ChartSeries series, Map<int, int> places) => ChartSeries(
  name: series.name,
  color: series.color,
  points: List.unmodifiable([
    for (final point in series.points)
      if (places[point.x!.toInt()] case final place?)
        point.copyWith(x: place.toDouble()),
  ]),
);

/// Native DrawingML major gridline styling.
typedef ChartGridStroke = ({String color, double width, bool dashed});

/// How the series of a chart with bars or columns share a category.
enum ChartStacking { none, stacked, percent }

/// How one series of a chart of points is drawn: the place of each point on the
/// other axis, the [sizes] of bubbles, and what is seen of the series.
typedef ChartScatterSeries = ({
  List<double?> x,
  List<double?> sizes,
  double line,
  bool smooth,
  bool dots,
});

/// What a chart of points has beside its series and their values.
class ChartScatter {
  /// ChartScatter API.
  const ChartScatter({
    required this.series,
    required this.element,
    this.minimum,
    this.maximum,
    this.unit,
    this.format = 'General',
  });

  final List<ChartScatterSeries> series;

  /// The element with the series in the native chart.
  final String element;
  final double? minimum;
  final double? maximum;
  final double? unit;

  /// The number format of the axis below the points.
  final String format;

  /// The values on the axis below the points.
  List<double> get ticks => OfficeBarChart._pointTicks(
    [for (final item in series) ...item.x.nonNulls],
    minimum,
    maximum,
    unit,
    roomy: true,
  );

  /// Copies this with other places and sizes.
  ChartScatter withSeries(List<ChartScatterSeries> series) => ChartScatter(
    series: List.unmodifiable(series),
    element: element,
    minimum: minimum,
    maximum: maximum,
    unit: unit,
    format: format,
  );
}

/// What happens in a chart where a cell has no number.
enum ChartBlanks { gap, zero, span }

/// How one series around a middle is drawn: the width of its line, or 0 for
/// none, and whether its points are shown.
typedef ChartRadarSeries = ({double line, bool dots, bool smooth});

/// What a chart with its categories around a middle has beside its series.
class ChartRadar {
  /// ChartRadar API.
  const ChartRadar({
    required this.series,
    this.filled = false,
    this.blanks = ChartBlanks.gap,
  });

  final List<ChartRadarSeries> series;

  /// Whether the series are areas and not lines.
  final bool filled;
  final ChartBlanks blanks;

  /// This without the series at [places].
  ChartRadar withoutSeries(Set<int> places) => ChartRadar(
    series: _listWithout(series, places),
    filled: filled,
    blanks: blanks,
  );
}

/// What a chart of prices has beside its series, which are the highest, the
/// lowest and the last price, or the first price and these three.
class ChartStock {
  /// ChartStock API.
  const ChartStock({
    required this.series,
    this.range = true,
    this.rising,
    this.falling,
    this.gapWidth = 1.5,
  });

  final List<ChartRadarSeries> series;

  /// Whether a line joins the highest and the lowest price.
  final bool range;

  /// The colors of the boxes between the first and the last price, or null for
  /// charts without boxes.
  final String? rising;
  final String? falling;
  final double gapWidth;

  /// This without the series at [places].
  ChartStock withoutSeries(Set<int> places) => ChartStock(
    series: _listWithout(series, places),
    range: range,
    rising: rising,
    falling: falling,
    gapWidth: gapWidth,
  );
}

/// Native bars or columns with several series and indexed category slots.
class OfficeBarChart {
  /// Creates the projection of a worksheet chart.
  const OfficeBarChart({
    required this.categories,
    required this.series,
    required this.gapWidth,
    required this.reverseCategories,
    required this.axisFormat,
    required this.categoryGridlines,
    required this.valueGridlines,
    required this.locale,
    this.labelFamily = 'Calibri',
    this.categoryLabelSize = 10,
    this.valueLabelSize = 10,
    this.categoryLabelFamily,
    this.valueLabelFamily,
    this.categoryStroke,
    this.valueStroke,
    this.minimum,
    this.maximum,
    this.majorUnit,
    this.stacking = ChartStacking.none,
    this.linesOnSecondAxis = false,
    this.areas = false,
    this.betweenCategories = true,
    this.scatter,
    this.radar,
    this.stock,
    this.stackedLines,
  });

  final List<String> categories;
  final List<ChartSeries> series;
  final ChartStacking stacking;

  /// Whether the lines over the columns have an axis of their own.
  final bool linesOnSecondAxis;

  /// Whether the series are areas and not bars, and whether these begin in the
  /// middle of the first category and not at the edge.
  final bool areas;
  final bool betweenCategories;

  /// The element with the series in the native chart.
  String get element => radar != null
      ? 'radarChart'
      : stock != null
      ? 'stockChart'
      : stackedLines != null
      ? 'lineChart'
      : scatter?.element ?? (areas ? 'areaChart' : 'barChart');

  /// Set if the series are lines that lie on each other.
  final List<ChartRadarSeries>? stackedLines;

  /// Set if the series are prices.
  final ChartStock? stock;

  /// Set if the categories lie around a middle.
  final ChartRadar? radar;

  /// Set if the series are points and not bars.
  final ChartScatter? scatter;
  final double gapWidth;
  final bool reverseCategories;
  final String axisFormat;
  final bool categoryGridlines;
  final bool valueGridlines;
  final String locale;
  final String labelFamily;
  final double categoryLabelSize;
  final double valueLabelSize;
  final String? categoryLabelFamily;
  final String? valueLabelFamily;
  final ChartGridStroke? categoryStroke;
  final ChartGridStroke? valueStroke;
  final double? minimum;
  final double? maximum;
  final double? majorUnit;

  /// Grid values enclosing the plotted data, or matching explicit bounds.
  List<double> get axisTicks {
    if (scatter != null || stock != null) {
      return _pointTicks(
        _extents().toList(),
        minimum,
        maximum,
        majorUnit,
        roomy: scatter?.element != 'scatterChart',
      );
    }
    var lowest = 0.0;
    var highest = 0.0;
    for (final item in _extents()) {
      lowest = math.min(lowest, item);
      highest = math.max(highest, item);
    }
    final a = minimum ?? lowest;
    final b = maximum ?? highest;
    final range = a < b
        ? (min: a, max: b)
        : (min: lowest, max: lowest == highest ? 1.0 : highest);
    return OfficeLineChart._chartValueTicks(
      range,
      minimum,
      maximum,
      majorUnit,
      false,
      targetIntervals: radar == null ? 6 : 4,
    );
  }

  static List<double> _pointTicks(
    List<double> values,
    double? minimum,
    double? maximum,
    double? unit, {
    bool roomy = false,
  }) {
    var low = values.isEmpty ? 0.0 : values.reduce(math.min);
    var high = values.isEmpty ? 1.0 : values.reduce(math.max);
    // Points that are close together and far from zero, such as years, are
    // shown without it.
    final near = (high - low) < math.max(high.abs(), low.abs()) / 6;
    if (low == high || !near) {
      low = math.min(low, 0);
      high = math.max(high, 0);
    }
    if (low == high) high = low + 1;
    final a = minimum ?? low;
    final b = maximum ?? high;
    final ticks = OfficeLineChart._chartValueTicks(
      a < b ? (min: a, max: b) : (min: low, max: high),
      a < b ? minimum : null,
      a < b ? maximum : null,
      unit,
      false,
      targetIntervals: 6,
    );
    if (!roomy || ticks.length < 2) return ticks;
    // Points do not lie on the edge, where they would be cut or cover labels.
    final step = ticks[1] - ticks[0];
    return [
      if (minimum == null && low != 0 && low - ticks.first < step / 100)
        ticks.first - step,
      ...ticks,
      if (maximum == null && high != 0 && ticks.last - high < step / 100)
        ticks.last + step,
    ];
  }

  /// The ends of all bars.
  Iterable<double> _extents() sync* {
    if (stacking == ChartStacking.none) {
      for (final item in series) {
        yield* item.points.map((point) => point.value);
      }
      return;
    }
    if (areas || stackedLines != null) {
      yield* spans().map((span) => span.to);
      return;
    }
    for (final (:above, :below) in _sums().values) {
      final whole = above - below;
      final share = stacking == ChartStacking.percent;
      yield share && whole != 0 ? above / whole : above;
      yield share && whole != 0 ? below / whole : below;
    }
  }

  /// The sums of the positive and of the negative values of the categories.
  Map<int, ({double above, double below})> _sums() {
    final sums = <int, ({double above, double below})>{};
    for (final item in series) {
      for (final point in item.points) {
        final sum = sums[point.x!.toInt()] ?? (above: 0.0, below: 0.0);
        sums[point.x!.toInt()] = (
          above: sum.above + math.max(0, point.value),
          below: sum.below + math.min(0, point.value),
        );
      }
    }
    return sums;
  }

  /// Where the bars start and end on the value axis.
  Iterable<
    ({int series, int category, ChartPoint point, double from, double to})
  >
  spans() sync* {
    final sums = _sums();
    final reached = <int, ({double above, double below})>{};
    for (final (index, item) in series.indexed) {
      for (final point in item.points) {
        final category = point.x!.toInt();
        var (from, to) = (0.0, point.value);
        if (stacking != ChartStacking.none) {
          final now = reached[category] ?? (above: 0.0, below: 0.0);
          // Areas lie on what is below them, and bars on both sides of zero.
          final negative = point.value < 0 && !areas && stackedLines == null;
          from = negative ? now.below : now.above;
          to = from + point.value;
          reached[category] = negative
              ? (above: now.above, below: to)
              : (above: to, below: now.below);
          final sum = sums[category]!;
          final whole = sum.above - sum.below;
          if (stacking == ChartStacking.percent && whole != 0) {
            from /= whole;
            to /= whole;
          }
        }
        yield (
          series: index,
          category: category,
          point: point,
          from: from,
          to: to,
        );
      }
    }
  }

  /// Labels for the numeric axis, using the workbook locale when supplied.
  List<String> axisLabels(
    List<double> ticks, {
    String? localeOverride,
    String? format,
  }) {
    final verified = Intl.verifiedLocale(
      localeOverride ?? locale,
      NumberFormat.localeExists,
      onFailure: (_) => 'en_US',
    );
    final symbols = NumberFormat.decimalPattern(verified).symbols;
    return [
      for (final value in ticks)
        applyNumberFormat(
          value,
          format ?? axisFormat,
          displayDecimalSeparator: symbols.DECIMAL_SEP,
          displayGroupSeparator: symbols.GROUP_SEP,
        ),
    ];
  }

  /// This without the categories at [places], which leave no gap.
  OfficeBarChart without(Set<int> places) {
    final next = _placesWithout(places, categories.length);
    List<double?> kept(List<double?> values) => [
      for (final (index, value) in values.indexed)
        if (next.containsKey(index)) value,
    ];
    return withSeries(
      [for (final item in series) _seriesAt(item, next)],
      categories: [
        for (final (index, label) in categories.indexed)
          if (next.containsKey(index)) label,
      ],
      scatter: scatter?.withSeries([
        for (final look in scatter!.series)
          (
            x: kept(look.x),
            sizes: kept(look.sizes),
            line: look.line,
            smooth: look.smooth,
            dots: look.dots,
          ),
      ]),
    );
  }

  /// This without the series at [places].
  OfficeBarChart withoutSeries(Set<int> places) => places.isEmpty
      ? this
      : withSeries(
          _listWithout(series, places),
          categories: categories,
          scatter: scatter?.withSeries(_listWithout(scatter!.series, places)),
          radar: radar?.withoutSeries(places),
          stock: stock?.withoutSeries(places),
          stackedLines: stackedLines == null
              ? null
              : _listWithout(stackedLines!, places),
        );

  /// Copies the chart after refreshing the referenced worksheet values.
  OfficeBarChart withSeries(
    List<ChartSeries> series, {
    required List<String> categories,
    ChartScatter? scatter,
    ChartRadar? radar,
    ChartStock? stock,
    List<ChartRadarSeries>? stackedLines,
  }) => OfficeBarChart(
    stackedLines: stackedLines ?? this.stackedLines,
    scatter: scatter ?? this.scatter,
    radar: radar ?? this.radar,
    stock: stock ?? this.stock,
    categories: List.unmodifiable(categories),
    series: List.unmodifiable(series),
    gapWidth: gapWidth,
    reverseCategories: reverseCategories,
    axisFormat: axisFormat,
    categoryGridlines: categoryGridlines,
    valueGridlines: valueGridlines,
    locale: locale,
    labelFamily: labelFamily,
    categoryLabelSize: categoryLabelSize,
    valueLabelSize: valueLabelSize,
    categoryLabelFamily: categoryLabelFamily,
    valueLabelFamily: valueLabelFamily,
    categoryStroke: categoryStroke,
    valueStroke: valueStroke,
    minimum: minimum,
    maximum: maximum,
    majorUnit: majorUnit,
    stacking: stacking,
    linesOnSecondAxis: linesOnSecondAxis,
    areas: areas,
    betweenCategories: betweenCategories,
  );
}

typedef _BarLabel = ({
  String text,
  double x,
  double y,
  double size,
  double alignment,
  bool bold,
  String? family,
});

/// Shared geometry for the Flutter worksheet and worksheet PDF.
class OfficeBarLayout {
  OfficeBarLayout(
    OfficeVisual visual,
    double width,
    double height, {
    ChartTextMeasure? measure,
    String? locale,
    bool snapBars = false,
  }) {
    final chart = visual.importedBarChart!;
    if (width <= 12 || height <= 12) return;
    if (chart.categories.isEmpty && chart.scatter == null) return;
    if (visual.kind != OfficeVisualKind.chartBar || chart.scatter != null) {
      _columns(visual, chart, width, height, measure, locale);
      return;
    }
    final display = visual.chart;
    final showTitle = display.showTitle && visual.title.isNotEmpty;
    final titleSize = display.titleSize ?? 18;
    final legendSize = display.legendSize ?? 10;
    final legendFamily = display.legendFamily ?? chart.labelFamily;
    final categoryFamily = chart.categoryLabelFamily ?? chart.labelFamily;
    final valueFamily = chart.valueLabelFamily ?? chart.labelFamily;
    double widthOf(String text, double size, String family) =>
        measure?.call(text, size, false, family) ??
        text.runes.length * size * .5;
    // Bars that stand on one another are listed as they follow, and others
    // from the top to the bottom.
    final listed = chart.stacking == ChartStacking.none
        ? chart.series.reversed.toList()
        : chart.series;
    final legend = OfficeChartLegend(
      [for (final series in listed) series.name],
      width: width - 12,
      maxHeight: display.showLegend ? height * .2 : 0,
      size: legendSize,
      family: legendFamily,
      measure: measure,
      keyWidth: math.max(9, legendSize * .9),
      singleRowGap: 13,
    );
    final legendHeight = legend.entries.isEmpty
        ? 0.0
        : legend.entries.last.y + legend.rowHeight + 4;
    final top = showTitle && display.titleOverlay == false
        ? titleSize + 12
        : 11.0;
    final bottom = height - legendHeight - (display.showAxes ? 32 : 6);
    final slot = (bottom - top) / chart.categories.length;
    final labelSize = math.min(
      chart.categoryLabelSize,
      math.max(3.0, slot * .7),
    );
    final ticks = chart.axisTicks;
    final axisLabels = display.showAxes
        ? chart.axisLabels(ticks, localeOverride: locale)
        : const <String>[];
    final left = display.showAxes
        ? math.min(
            width * .45,
            chart.categories.fold(
                  0.0,
                  (max, label) =>
                      math.max(max, widthOf(label, labelSize, categoryFamily)),
                ) +
                15,
          )
        : 6.0;
    // The last tick label needs room past the end of the plot.
    final maxValueLabel = axisLabels.fold(
      0.0,
      (max, label) =>
          math.max(max, widthOf(label, chart.valueLabelSize, valueFamily)),
    );
    final right =
        width -
        (display.showAxes
            ? math.min(maxValueLabel / 2 + 12.5, width * .15)
            : 6);
    if (slot <= 0 || left >= right) return;
    if (showTitle) {
      labels.add((
        text: visual.title,
        x: width / 2,
        y: titleSize * .65 + 7.5,
        size: titleSize,
        alignment: .5,
        bold: display.titleBold,
        family: display.titleFamily,
      ));
    }
    final seriesCount = chart.series.length;
    // Excel rounds bar thickness in chart points before page scaling.
    final stacked = chart.stacking != ChartStacking.none;
    final naturalBarHeight =
        slot / ((stacked ? 1 : seriesCount) + chart.gapWidth);
    final barHeight = snapBars && naturalBarHeight >= 1
        ? naturalBarHeight.roundToDouble()
        : naturalBarHeight;
    final limits = (min: ticks.first, max: ticks.last);
    double x(double value) =>
        left +
        (right - left) *
            OfficeLineChart.valueFraction(value, limits).clamp(0, 1);
    final zero = x(0);
    double center(int index) =>
        top +
        slot *
            ((chart.reverseCategories
                    ? chart.categories.length - 1 - index
                    : index) +
                .5);
    for (final span in chart.spans()) {
      final start = stacked ? x(span.from) : zero;
      final value = x(span.to);
      if (value == start) continue;
      bars.add((
        x: math.min(start, value),
        y:
            center(span.category) +
            (stacked ? -.5 : seriesCount / 2 - span.series - 1) * barHeight,
        width: (value - start).abs(),
        height: barHeight,
        color: span.point.color,
      ));
    }
    if (display.showAxes || display.showGridlines) {
      if (display.showGridlines && chart.categoryGridlines) {
        final step = math.max(1, (1 / slot).ceil());
        for (var index = 0; index < chart.categories.length; index += step) {
          final y = top + slot * index;
          gridlines.add((
            x1: left,
            y1: y,
            x2: right,
            y2: y,
            stroke: chart.categoryStroke,
          ));
        }
      }
      for (final (index, value) in ticks.indexed) {
        final position = x(value);
        if (display.showGridlines && chart.valueGridlines && index > 0) {
          gridlines.add((
            x1: position,
            y1: top,
            x2: position,
            y2: bottom,
            stroke: chart.valueStroke,
          ));
        }
        if (display.showAxes) {
          labels.add((
            text: axisLabels[index],
            x: position,
            y: bottom + 13,
            size: chart.valueLabelSize,
            alignment: .5,
            bold: false,
            family: valueFamily,
          ));
        }
      }
      if (display.showAxes && slot >= 4) {
        for (final (index, label) in chart.categories.indexed) {
          labels.add((
            text: label,
            x: left - 9,
            y: center(index),
            size: labelSize,
            alignment: 1,
            bold: false,
            family: categoryFamily,
          ));
        }
      }
    }
    for (final entry in legend.entries) {
      final series = listed[entry.index];
      final x = entry.x + 6;
      final keySize = legend.fontSize * .55;
      final y = height - legendHeight + entry.y + legend.rowHeight / 2 - 5;
      bars.add((
        x: x,
        y: y - keySize / 2,
        width: keySize,
        height: keySize,
        color: series.color ?? VisualPalette.fills.first,
      ));
      labels.add((
        text: series.name,
        x: x + math.max(9, legend.fontSize * .9),
        y: y,
        size: legend.fontSize,
        alignment: 0,
        bold: false,
        family: legendFamily,
      ));
    }
  }

  /// A curve through [points], in short straight lines.
  static List<({double x, double y})> _curve(
    List<({double x, double y})> points,
  ) {
    const steps = 12;
    if (points.length < 3 || points.length > 2000) return points;
    final curve = [points.first];
    for (var i = 0; i + 1 < points.length; i++) {
      final (from, to) = (points[i], points[i + 1]);
      final before = points[math.max(0, i - 1)];
      final after = points[math.min(points.length - 1, i + 2)];
      double at(double a, double b, double c, double d, double t) =>
          b +
          t *
              ((c - a) +
                  t *
                      ((2 * a - 5 * b + 4 * c - d) +
                          t * (3 * (b - c) + d - a))) /
              2;
      for (var step = 1; step <= steps; step++) {
        final t = step / steps;
        curve.add((
          x: at(before.x, from.x, to.x, after.x, t),
          y: at(before.y, from.y, to.y, after.y, t),
        ));
      }
    }
    return curve;
  }

  /// Columns, with the lines of a combined chart over them.
  void _columns(
    OfficeVisual visual,
    OfficeBarChart chart,
    double width,
    double height,
    ChartTextMeasure? measure,
    String? locale,
  ) {
    final display = visual.chart;
    final over = visual.importedLineChart;
    final legendFamily = display.legendFamily ?? chart.labelFamily;
    final categoryFamily = chart.categoryLabelFamily ?? chart.labelFamily;
    final valueFamily = chart.valueLabelFamily ?? chart.labelFamily;
    double widthOf(String text, double size, String family) =>
        measure?.call(text, size, false, family) ??
        text.runes.length * size * .5;
    const margin = 8.0;
    var top = margin;
    var bottom = height - margin;
    var left = margin;
    var right = width - margin;

    if (display.showTitle && visual.title.isNotEmpty) {
      final size = math.min(display.titleSize ?? 14, height * .12);
      labels.add((
        text: visual.title,
        x: width / 2,
        y: margin + size * .6,
        size: size,
        alignment: .5,
        bold: display.titleBold,
        family: display.titleFamily,
      ));
      if (display.titleOverlay != true) top += size * 1.5;
    }

    final names = [
      ...chart.series,
      ...?over?.series,
    ].map((series) => (series.name, series.color)).toList();
    if (display.showLegend) {
      final place = display.legendPos;
      final beside =
          place != ChartLegendPos.bottom && place != ChartLegendPos.top;
      final size = display.legendSize ?? 10;
      final legend = OfficeChartLegend(
        [for (final (name, _) in names) name],
        width: beside ? width * .35 : width - 2 * margin,
        maxHeight: beside ? bottom - top : height * .25,
        size: size,
        family: legendFamily,
        measure: measure,
        keyWidth: math.max(12, size * 1.2),
        vertical: beside,
        singleRowGap: beside ? 0 : 10,
      );
      final wide = legend.entries.fold(
        0.0,
        (most, entry) => math.max(most, entry.x + entry.width),
      );
      final (x, y) = switch (place) {
        ChartLegendPos.bottom => (margin, bottom - legend.height),
        ChartLegendPos.top => (margin, top),
        ChartLegendPos.left => (left, (top + bottom - legend.height) / 2),
        ChartLegendPos.right => (
          right - wide,
          (top + bottom - legend.height) / 2,
        ),
        ChartLegendPos.topRight => (right - wide, top),
      };
      for (final entry in legend.entries) {
        final (name, color) = names[entry.index];
        final key = legend.fontSize * .6;
        final middle = y + entry.y + legend.rowHeight / 2;
        final line =
            entry.index >= chart.series.length || chart.stackedLines != null;
        final price = entry.index < chart.series.length
            ? chart.stock?.series[entry.index]
            : over?.stock?.series[entry.index - chart.series.length];
        // Prices are the ends of lines and boxes and have no color.
        if (price == null || price.dots || price.line > 0) {
          bars.add((
            x: x + entry.x,
            y: middle - (line ? 1 : key / 2),
            width: line ? key * 1.3 : key,
            height: line ? 2 : key,
            color: color ?? VisualPalette.fills.first,
          ));
        }
        labels.add((
          text: name,
          x: x + entry.x + math.max(11, legend.fontSize * 1.1),
          y: middle,
          size: legend.fontSize,
          alignment: 0,
          bold: false,
          family: legendFamily,
        ));
      }
      if (legend.entries.isNotEmpty) {
        switch (place) {
          case ChartLegendPos.bottom:
            bottom -= legend.height + 4;
          case ChartLegendPos.top:
            top += legend.height + 4;
          case ChartLegendPos.left:
            left += wide + 8;
          case ChartLegendPos.right || ChartLegendPos.topRight:
            right -= wide + 8;
        }
      }
    }

    final sharesAxis = over != null && !chart.linesOnSecondAxis;
    final ticks = sharesAxis
        ? OfficeLineChart._chartValueTicks(
            (
              min: math.min(chart.axisTicks.first, over.limits.min),
              max: math.max(chart.axisTicks.last, over.limits.max),
            ),
            chart.minimum,
            chart.maximum,
            chart.majorUnit,
            false,
            targetIntervals: 6,
          )
        : chart.axisTicks;
    final second = over == null || !chart.linesOnSecondAxis
        ? const <double>[]
        : over.stock != null
        ? OfficeBarChart._pointTicks(
            [
              for (final item in over.series)
                for (final point in item.points) point.value,
            ],
            over.minimum,
            over.maximum,
            over.majorUnit,
            roomy: true,
          )
        : OfficeLineChart._chartValueTicks(
            over.limits,
            over.minimum,
            over.maximum,
            over.majorUnit,
            false,
            targetIntervals: 6,
          );
    final showAxes = display.showAxes;
    final axisLabels = showAxes
        ? chart.axisLabels(ticks, localeOverride: locale)
        : const <String>[];
    final secondLabels = showAxes
        ? chart.axisLabels(second, localeOverride: locale)
        : const <String>[];
    double widest(List<String> texts) => texts.fold(
      0.0,
      (most, text) =>
          math.max(most, widthOf(text, chart.valueLabelSize, valueFamily)),
    );
    if (chart.radar case final radar?) {
      _around(
        chart,
        radar,
        display,
        (left: left, top: top, right: right, bottom: bottom),
        ticks: ticks,
        tickLabels: axisLabels,
        textsOf: (value) =>
            chart.axisLabels([value], localeOverride: locale).single,
        widthOf: widthOf,
      );
      return;
    }
    if (showAxes) {
      _BarLabel heading(String text, double x, double y, double alignment) => (
        text: text,
        x: x,
        y: y,
        size: 10,
        alignment: alignment,
        bold: true,
        family: chart.labelFamily,
      );
      if (display.valueTitle.isNotEmpty) {
        labels.add(heading(display.valueTitle, left, top + 6, 0));
        top += 16;
      }
      top += chart.valueLabelSize * .5;
      left += math.min(widest(axisLabels) + 6, width * .3);
      if (secondLabels.isNotEmpty) {
        right -= math.min(widest(secondLabels) + 6, width * .3);
      }
      if (display.categoryTitle.isNotEmpty) {
        labels.add(
          heading(display.categoryTitle, (left + right) / 2, bottom - 6, .5),
        );
        bottom -= 15;
      }
      bottom -= chart.categoryLabelSize + 6;
    }
    if (right - left < 4 || bottom - top < 4) {
      labels.clear();
      bars.clear();
      return;
    }

    double place(double value, List<double> ticks) =>
        bottom -
        (bottom - top) *
            OfficeLineChart.valueFraction(value, (
              min: ticks.first,
              max: ticks.last,
            )).clamp(0, 1);
    double y(double value) => place(value, ticks);
    int every(List<double> ticks) => math.max(
      1,
      (chart.valueLabelSize * 1.2 * ticks.length / (bottom - top)).ceil(),
    );
    for (final (index, value) in ticks.indexed) {
      final line = y(value);
      if (display.showGridlines && chart.valueGridlines || value == 0) {
        gridlines.add((
          x1: left,
          y1: line,
          x2: right,
          y2: line,
          stroke: value == 0 && showAxes
              ? const (color: 'A6A6A6', width: 1, dashed: false)
              : chart.valueStroke,
        ));
      }
      if (showAxes && index % every(ticks) == 0) {
        labels.add((
          text: axisLabels[index],
          x: left - 5,
          y: line,
          size: chart.valueLabelSize,
          alignment: 1,
          bold: false,
          family: valueFamily,
        ));
      }
    }
    for (final (index, text) in secondLabels.indexed) {
      if (index % every(second) != 0) continue;
      labels.add((
        text: text,
        x: right + 5,
        y: place(second[index], second),
        size: chart.valueLabelSize,
        alignment: 0,
        bold: false,
        family: valueFamily,
      ));
    }

    // An axis in the other direction is that of sheets from right to left.
    final mirrored = !chart.reverseCategories;
    if (chart.scatter case final scatter?) {
      final across = scatter.ticks;
      double x(double value) {
        final along =
            (right - left) *
            OfficeLineChart.valueFraction(value, (
              min: across.first,
              max: across.last,
            )).clamp(0, 1);
        return mirrored ? right - along : left + along;
      }

      final texts = showAxes
          ? chart.axisLabels(
              across,
              localeOverride: locale,
              format: scatter.format,
            )
          : const <String>[];
      final wide = texts.fold(
        0.0,
        (most, text) => math.max(
          most,
          widthOf(text, chart.categoryLabelSize, categoryFamily),
        ),
      );
      final step = math.max(
        1,
        ((wide + 6) * across.length / (right - left)).ceil(),
      );
      for (final (index, value) in across.indexed) {
        final lines = display.showGridlines && chart.categoryGridlines;
        if (lines || index == 0 || value == 0) {
          gridlines.add((
            x1: x(value),
            y1: top,
            x2: x(value),
            y2: bottom,
            stroke: showAxes && (value == 0 || index == 0 && value > 0)
                ? const (color: 'A6A6A6', width: 1, dashed: false)
                : chart.categoryStroke,
          ));
        }
        if (showAxes && index % step == 0) {
          labels.add((
            text: texts[index],
            x: x(value),
            y: bottom + 4 + chart.categoryLabelSize * .6,
            size: chart.categoryLabelSize,
            alignment: .5,
            bold: false,
            family: categoryFamily,
          ));
        }
      }
      final largest = scatter.series
          .expand((item) => item.sizes.nonNulls)
          .fold(0.0, (most, size) => math.max(most, size));
      final bubbles = <({double x, double y, double radius, String color})>[];
      for (final (index, series) in chart.series.indexed) {
        final look = scatter.series[index];
        final points = <({double x, double y})>[];
        for (final point in series.points) {
          final place = point.x!.toInt();
          final across = look.x.elementAtOrNull(place);
          if (across == null) continue;
          final at = (x: x(across), y: y(point.value));
          points.add(at);
          final size = look.sizes.elementAtOrNull(place) ?? 0;
          final bubble = look.sizes.isNotEmpty;
          final radius = !bubble
              ? 2.5
              : largest > 0 && size > 0
              ? math.sqrt(size / largest) *
                    math.min(right - left, bottom - top) /
                    8
              : 0.0;
          if (look.dots && radius > 0) {
            (bubble ? bubbles : dots).add((
              x: at.x,
              y: at.y,
              radius: radius,
              color: point.color,
            ));
          }
          if (display.showDataLabels) {
            labels.add((
              text: chart.axisLabels([
                point.value,
              ], localeOverride: locale).single,
              x: at.x,
              y: bubble ? at.y : at.y - 8,
              size: 8,
              alignment: .5,
              bold: false,
              family: valueFamily,
            ));
          }
        }
        if (look.line > 0 && points.length > 1) {
          lines.add((
            points: look.smooth ? _curve(points) : points,
            color: series.color ?? VisualPalette.fills.first,
            width: look.line,
          ));
        }
      }
      // Small bubbles are seen in front of large ones.
      dots.addAll(bubbles..sort((a, b) => b.radius.compareTo(a.radius)));
      return;
    }
    final slot = (right - left) / chart.categories.length;
    final spread =
        chart.areas && !chart.betweenCategories && chart.categories.length > 1;
    double center(int index) {
      final along = spread
          ? (right - left) * index / (chart.categories.length - 1)
          : slot * (index + .5);
      return mirrored ? right - along : left + along;
    }

    final stacked = chart.stacking != ChartStacking.none;
    final count = stacked ? 1 : chart.series.length;
    final column = slot / (count + chart.gapWidth);
    if (chart.areas) {
      final edges = <int, List<({double x, double from, double to})>>{};
      for (final span in chart.spans()) {
        (edges[span.series] ??= []).add((
          x: center(span.category),
          from: y(span.from),
          to: y(span.to),
        ));
      }
      for (final MapEntry(key: index, value: edge) in edges.entries) {
        areas.add((
          points: [
            for (final point in edge) (x: point.x, y: point.to),
            for (final point in edge.reversed) (x: point.x, y: point.from),
          ],
          color: chart.series[index].color ?? VisualPalette.fills.first,
        ));
      }
    }
    if (chart.stock case final stock?) {
      _prices(chart.series, stock, slot, center, y, mirrored: mirrored);
    }
    if (chart.stackedLines case final looks?) {
      final ends = <int, List<({double x, double y})>>{};
      int? last;
      int? before;
      void finish(int index) {
        final points = ends.remove(index);
        if (points == null || points.length < 2 || looks[index].line <= 0) {
          return;
        }
        lines.add((
          points: looks[index].smooth ? _curve(points) : points,
          color: chart.series[index].color ?? VisualPalette.fills.first,
          width: looks[index].line,
        ));
      }

      for (final span in chart.spans()) {
        if (last != null &&
            (span.series != last || span.category != before! + 1)) {
          finish(last);
        }
        last = span.series;
        before = span.category;
        final point = (x: center(span.category), y: y(span.to));
        (ends[span.series] ??= []).add(point);
        if (looks[span.series].dots) {
          dots.add((
            x: point.x,
            y: point.y,
            radius: 2.5,
            color: span.point.color,
          ));
        }
        if (!display.showDataLabels) continue;
        labels.add((
          text: chart.axisLabels([
            chart.stacking == ChartStacking.percent
                ? span.to - span.from
                : span.point.value,
          ], localeOverride: locale).single,
          x: point.x,
          y: point.y - 7,
          size: 8,
          alignment: .5,
          bold: false,
          family: valueFamily,
        ));
      }
      if (last != null) finish(last);
    }
    for (final span in chart.spans()) {
      if (chart.areas || chart.stock != null || chart.stackedLines != null) {
        break;
      }
      final (from, to) = (y(span.from), y(span.to));
      final order = stacked
          ? 0
          : mirrored
          ? count - 1 - span.series
          : span.series;
      final x = center(span.category) + (order - count / 2) * column;
      if (from != to) {
        bars.add((
          x: x,
          y: math.min(from, to),
          width: column,
          height: (to - from).abs(),
          color: span.point.color,
        ));
      }
      if (!display.showDataLabels) continue;
      const size = 8.0;
      final text = chart.axisLabels([
        chart.stacking == ChartStacking.percent
            ? span.to - span.from
            : span.point.value,
      ], localeOverride: locale).single;
      if (widthOf(text, size, valueFamily) > slot) continue;
      labels.add((
        text: text,
        x: x + column / 2,
        y: stacked
            ? (from + to) / 2
            : span.point.value < 0
            ? math.min(to + 6, bottom - 5)
            : to - 6,
        size: size,
        alignment: .5,
        bold: false,
        family: valueFamily,
      ));
    }
    if (over != null) {
      final scale = second.isEmpty ? ticks : second;
      if (over.stock case final stock?) {
        _prices(
          over.series,
          stock,
          slot,
          center,
          (value) => place(value, scale),
          mirrored: mirrored,
        );
      }
      for (final (index, series) in over.series.indexed) {
        if (over.stock != null) break;
        var points = <({double x, double y})>[];
        void finish() {
          if (points.isEmpty) return;
          lines.add((
            points: points,
            color: series.color ?? series.points.first.color,
            width: over.lineWidth(index, 2),
          ));
          points = [];
        }

        over.traceSeries(
          index,
          category: center,
          ordinate: (value) => place(value, scale),
          moveTo: (x, y) {
            finish();
            points.add((x: x, y: y));
          },
          lineTo: (x, y) => points.add((x: x, y: y)),
          curveTo: (x1, y1, x2, y2, x3, y3) {
            final from = points.last;
            const steps = 12;
            for (var i = 1; i <= steps; i++) {
              final t = i / steps;
              final u = 1 - t;
              double at(double a, double b, double c, double d) =>
                  u * u * u * a +
                  3 * u * u * t * b +
                  3 * u * t * t * c +
                  t * t * t * d;
              points.add((
                x: at(from.x, x1, x2, x3),
                y: at(from.y, y1, y2, y3),
              ));
            }
          },
        );
        finish();
      }
    }
    if (!showAxes) return;
    final wide = chart.categories.fold(
      0.0,
      (most, text) => math.max(
        most,
        widthOf(text, chart.categoryLabelSize, categoryFamily),
      ),
    );
    // Labels that do not fit side by side are left out in between.
    final step = math.max(1, ((wide + 6) / slot).ceil());
    for (var i = 0; i < chart.categories.length; i += step) {
      labels.add((
        text: chart.categories[i],
        x: center(i),
        y: bottom + 4 + chart.categoryLabelSize * .6,
        size: chart.categoryLabelSize,
        alignment: .5,
        bold: false,
        family: categoryFamily,
      ));
    }
  }

  /// Lines from the highest to the lowest price, and boxes from the first to
  /// the last one.
  void _prices(
    List<ChartSeries> all,
    ChartStock stock,
    double slot,
    double Function(int index) center,
    double Function(double value) y, {
    required bool mirrored,
  }) {
    const black = '404040';
    final prices = <int, List<double?>>{};
    for (final (index, series) in all.indexed) {
      for (final point in series.points) {
        (prices[point.x!.toInt()] ??= List.filled(all.length, null))[index] =
            point.value;
      }
    }
    final wide = slot / (1 + stock.gapWidth);
    void box(double x, double from, double to, double width, String color) =>
        bars.add((
          x: x,
          y: math.min(from, to),
          width: width,
          height: math.max(.75, (to - from).abs()),
          color: color,
        ));
    for (final MapEntry(key: index, value: values) in prices.entries) {
      final middle = center(index);
      final known = values.nonNulls;
      if (stock.range) {
        box(
          middle - .5,
          y(known.reduce(math.max)),
          y(known.reduce(math.min)),
          1,
          black,
        );
      }
      final (first, last) = (values.first, values.last);
      if (stock.rising == null) {
        // Without a point of its own the last price is a short line.
        if (last != null && !stock.series.last.dots) {
          final side = math.min(wide / 2, 6.0);
          box(mirrored ? middle - side : middle, y(last), y(last), side, black);
        }
        continue;
      }
      if (first == null || last == null) continue;
      final (from, to) = (y(first), y(last));
      box(middle - wide / 2, from, to, wide, black);
      final (top, bottom) = (math.min(from, to), math.max(from, to));
      if (bottom - top > 2 && wide > 2) {
        box(
          middle - wide / 2 + .75,
          top + .75,
          bottom - .75,
          wide - 1.5,
          (last < first ? stock.falling : null) ?? stock.rising!,
        );
      }
    }
    for (final (index, series) in all.indexed) {
      final look = stock.series[index];
      final points = [
        for (final point in series.points)
          (x: center(point.x!.toInt()), y: y(point.value)),
      ];
      if (look.line > 0 && points.length > 1) {
        lines.add((
          points: points,
          color: series.color ?? VisualPalette.fills.first,
          width: look.line,
        ));
      }
      if (!look.dots) continue;
      for (final (place, point) in points.indexed) {
        dots.add((
          x: point.x,
          y: point.y,
          radius: 2,
          color: series.points[place].color,
        ));
      }
    }
  }

  /// The categories around a middle, with the values as the way from it.
  void _around(
    OfficeBarChart chart,
    ChartRadar radar,
    ChartDisplay display,
    ({double left, double top, double right, double bottom}) place, {
    required List<double> ticks,
    required List<String> tickLabels,
    required String Function(double value) textsOf,
    required double Function(String text, double size, String family) widthOf,
  }) {
    final (:left, :top, :right, :bottom) = place;
    final count = chart.categories.length;
    var cx = (left + right) / 2;
    final cy = (top + bottom) / 2;
    final (halfWidth, halfHeight) = ((right - left) / 2, (bottom - top) / 2);
    final room = math.min(halfWidth, halfHeight);
    if (room < 4) {
      labels.clear();
      bars.clear();
      return;
    }
    final categoryFamily = chart.categoryLabelFamily ?? chart.labelFamily;
    final valueFamily = chart.valueLabelFamily ?? chart.labelFamily;
    final size = chart.categoryLabelSize;
    const gap = 5.0;
    // From the top on, like a clock, or against it.
    final turn = (chart.reverseCategories ? 2 : -2) * math.pi / count;
    ({double x, double y}) way(int index) =>
        (x: math.sin(turn * index), y: -math.cos(turn * index));

    // Labels of several words take two lines, as they lie beside the chart.
    final texts = [
      for (final (index, text) in chart.categories.indexed)
        way(index).x.abs() < .1
            ? [text]
            : _halves(text, (part) => widthOf(part, size, categoryFamily)),
    ];
    final wide = [
      for (final lines in texts)
        lines.fold(
          0.0,
          (most, line) => math.max(most, widthOf(line, size, categoryFamily)),
        ),
    ];
    var most = double.infinity;
    var radius = room;
    if (display.showAxes) {
      radius = math.max(0, halfHeight - gap - size * 1.2);
      // What is needed to the left and to the right of the middle.
      (double, double) beside(double radius) {
        var (before, after) = (radius, radius);
        for (var i = 0; i < count; i++) {
          final x = way(i).x;
          if (x.abs() < .1) continue;
          final need = x.abs() * (radius + gap) + math.min(wide[i], most);
          x < 0
              ? before = math.max(before, need)
              : after = math.max(after, need);
        }
        return (before, after);
      }

      bool fits() {
        final (before, after) = beside(radius);
        return before + after <= right - left;
      }

      // The longest labels are cut short before the chart gets too small.
      final least = math.min(radius, room * .6);
      while (radius > least && !fits()) {
        radius = math.max(least, radius * .97);
      }
      most = wide.fold(0.0, math.max);
      while (most > size && !fits()) {
        most *= .95;
      }
      final (before, after) = beside(radius);
      final spare = right - left - before - after;
      cx = spare >= 0
          ? left + before + spare / 2
          : left + (right - left) * before / (before + after);
    }
    final limits = (min: ticks.first, max: ticks.last);
    double far(double value) =>
        radius * OfficeLineChart.valueFraction(value, limits).clamp(0, 1);
    ({double x, double y}) at(int index, double distance) {
      final (:x, :y) = way(index);
      return (x: cx + x * distance, y: cy + y * distance);
    }

    void line(
      ({double x, double y}) a,
      ({double x, double y}) b,
      ChartGridStroke? stroke,
    ) => gridlines.add((x1: a.x, y1: a.y, x2: b.x, y2: b.y, stroke: stroke));

    if (display.showGridlines && chart.valueGridlines) {
      for (final value in ticks.skip(1)) {
        for (var i = 0; i < count; i++) {
          line(
            at(i, far(value)),
            at((i + 1) % count, far(value)),
            chart.valueStroke,
          );
        }
      }
    }
    final slot = 2 * math.pi * radius / count;
    if (display.showAxes || display.showGridlines && chart.categoryGridlines) {
      final step = math.max(1, (3 / slot).ceil());
      for (var i = 0; i < count; i += step) {
        line(
          (x: cx, y: cy),
          at(i, radius),
          chart.categoryStroke ??
              const (color: 'BFBFBF', width: .75, dashed: false),
        );
      }
    }

    for (final (index, series) in chart.series.indexed) {
      final look = radar.series[index];
      final color = series.color ?? VisualPalette.fills.first;
      final known = <int, ({double x, double y})>{
        if (radar.filled || radar.blanks == ChartBlanks.zero)
          for (var i = 0; i < count; i++) i: at(i, far(0)),
      };
      for (final point in series.points) {
        final i = point.x!.toInt();
        if (i >= count) continue;
        final spot = known[i] = at(i, far(point.value));
        if (look.dots && !radar.filled) {
          dots.add((x: spot.x, y: spot.y, radius: 2.5, color: point.color));
        }
        if (display.showDataLabels) {
          labels.add((
            text: textsOf(point.value),
            x: spot.x,
            y: spot.y - 8,
            size: 8,
            alignment: .5,
            bold: false,
            family: valueFamily,
          ));
        }
      }
      final places = known.keys.toList()..sort();
      if (radar.filled) {
        areas.add((points: [for (final i in places) known[i]!], color: color));
        continue;
      }
      if (look.line <= 0 || places.length < 2) continue;
      // One line for each stretch without a gap. Where there is none, it goes
      // back to its start.
      var stretch = <({double x, double y})>[];
      final first = places.indexWhere(
        (i) => !known.containsKey((i - 1 + count) % count),
      );
      final whole = first < 0 || radar.blanks == ChartBlanks.span;
      final ordered = whole
          ? [...places, places.first]
          : [...places.skip(first), ...places.take(first)];
      void finish() {
        if (stretch.length > 1) {
          lines.add((points: stretch, color: color, width: look.line));
        }
        stretch = [];
      }

      int? last;
      for (final i in ordered) {
        if (!whole && last != null && i != (last + 1) % count) finish();
        stretch.add(known[i]!);
        last = i;
      }
      finish();
    }
    if (!display.showAxes) return;

    final every = math.max(
      1,
      (chart.valueLabelSize * 1.2 * ticks.length / math.max(1, radius)).ceil(),
    );
    for (var i = 0; i < ticks.length; i += every) {
      labels.add((
        text: tickLabels[i],
        x: cx - 5,
        y: cy - far(ticks[i]),
        size: chart.valueLabelSize,
        alignment: 1,
        bold: false,
        family: valueFamily,
      ));
    }
    final step = math.max(
      1,
      (size * (texts.any((text) => text.length > 1) ? 2.4 : 1.2) / slot).ceil(),
    );
    for (var i = 0; i < count; i += step) {
      final (:x, :y) = way(i);
      final beside = x.abs() >= .1;
      final space = beside
          ? (x < 0 ? cx - left : right - cx) - (radius + gap) * x.abs() + .01
          : 2 * halfWidth;
      for (final (index, full) in texts[i].indexed) {
        var text = full;
        if (widthOf(text, size, categoryFamily) > space) {
          final signs = text.characters.toList();
          do {
            if (signs.isNotEmpty) signs.removeLast();
            text = '${signs.join().trimRight()}…';
          } while (signs.isNotEmpty &&
              widthOf(text, size, categoryFamily) > space);
        }
        labels.add((
          text: text,
          x: cx + x * (radius + gap),
          y:
              cy +
              y * (radius + gap + size * .6) +
              (index - (texts[i].length - 1) / 2) * size * 1.15,
          size: size,
          alignment: !beside
              ? .5
              : x > 0
              ? 0
              : 1,
          bold: false,
          family: categoryFamily,
        ));
      }
    }
  }

  /// [text] in two lines that are as equal as can be, or in one if it is a
  /// short one or a single word.
  static List<String> _halves(String text, double Function(String) widthOf) {
    final words = text.split(' ').where((word) => word.isNotEmpty).toList();
    if (words.length < 2 || text.length < 12) return [text];
    var best = [text];
    var width = double.infinity;
    for (var i = 1; i < math.min(words.length, 40); i++) {
      final lines = [words.take(i).join(' '), words.skip(i).join(' ')];
      final wide = math.max(widthOf(lines[0]), widthOf(lines[1]));
      if (wide < width) (best, width) = (lines, wide);
    }
    return best;
  }

  /// The outlines of areas, those in front last.
  final areas = <({List<({double x, double y})> points, String color})>[];

  /// The points of a chart of points, those in front last.
  final dots = <({double x, double y, double radius, String color})>[];

  /// The lines over the columns of a combined chart.
  final lines =
      <({List<({double x, double y})> points, String color, double width})>[];
  final bars =
      <({double x, double y, double width, double height, String color})>[];
  final gridlines =
      <
        ({double x1, double y1, double x2, double y2, ChartGridStroke? stroke})
      >[];
  final labels = <_BarLabel>[];
}

/// A native chart as it was in the file, and how it was shown.
class OfficeChartSource {
  const OfficeChartSource({
    required this.uri,
    required this.xml,
    required this.look,
    this.colors = const [],
    this.family,
  });

  /// The part with the chart, and what was in it.
  final String uri;
  final String xml;

  /// The chart before anything was changed.
  final OfficeVisual look;

  /// The colors and the typeface of the theme.
  final List<String> colors;
  final String? family;
}

/// An editable visual and its optional native chart projection.
/// What a picture in a document stands for, as an equation, a table of another
/// program or a picture of an old document. It is saved again as long as the
/// picture is the same.
class OfficeVisualObject {
  const OfficeVisualObject(
    this.content,
    this.preview, {
    required this.width,
    required this.height,
    required this.picture,
    this.offsetX = 0,
    this.offsetY = 0,
  });

  final WmlOpaqueBlock content;
  final Uint8List preview;

  /// The size, position, and appearance that it has in [content].
  final double width, height;
  final double offsetX, offsetY;
  final PictureAdjust picture;
}

class OfficeVisual {
  /// OfficeVisual API.
  OfficeVisual({
    required this.kind,
    this.title = '',
    List<ChartPoint>? points,
    this.imageBytes,
    this.width = 360,
    this.height = 180,
    this.offsetX = 0,
    this.offsetY = 0,
    PictureAdjust? picture,
    ChartDisplay? chart,
    this.importedLineChart,
    this.importedBarChart,
    this.importedRings,
    this.source,
    this.object,
  }) : points = points ?? <ChartPoint>[],
       picture = picture ?? PictureAdjust(),
       chart = chart ?? ChartDisplay();

  /// kind API.
  OfficeVisualKind kind;

  /// title API.
  String title;

  /// points API.
  List<ChartPoint> points;

  /// Native line-chart display data, independent of the editable point list.
  OfficeLineChart? importedLineChart;

  /// Native clustered horizontal chart data.
  OfficeBarChart? importedBarChart;

  /// The rings of a chart with several, from the inner to the outer one.
  List<ChartSeries>? importedRings;

  /// The chart of the file that this one was read from.
  OfficeChartSource? source;

  /// The object that this picture is the preview of.
  OfficeVisualObject? object;

  /// Offset of a title line from the top of the chart frame.
  double chartTitleLineTop(int index, double size) {
    final worksheetOverlay =
        chart.titleOverlay != false &&
        (chart.spreadsheetPieLayout ||
            importedLineChart?.usesWorksheetLayout(chart) == true);
    // The standard 18-point worksheet title has more clearance above the
    // first baseline and between lines than the compact title treatment.
    if (worksheetOverlay && size == 18) return 6.0 + index * 22;
    return 3 + index * size;
  }

  /// Wraps an authored chart title within its frame.
  List<String> chartTitleLines(
    double width,
    double size, {
    ChartTextMeasure? measure,
  }) {
    if (!chart.showTitle || title.isEmpty) return const [];
    final available = width - 20;
    if (available <= 0) return const [];
    final lines = <String>[];
    for (final paragraph in title.split('\n')) {
      var line = '';
      for (final word in paragraph.split(RegExp(r'\s+'))) {
        if (word.isEmpty) continue;
        final next = line.isEmpty ? word : '$line $word';
        final advance =
            measure?.call(next, size, chart.titleBold, chart.titleFamily) ??
            next.runes.length * size * .53;
        if (line.isNotEmpty && advance > available) {
          lines.add(line);
          line = word;
        } else {
          line = next;
        }
      }
      if (line.isNotEmpty) lines.add(line);
    }
    return lines;
  }

  /// imageBytes API.
  Uint8List? imageBytes;

  /// width API.
  double width;

  /// height API.
  double height;

  /// offsetX API.
  double offsetX;

  /// offsetY API.
  double offsetY;

  /// picture API.
  PictureAdjust picture;

  /// chart API.
  ChartDisplay chart;

  /// isChart API.
  bool get isChart =>
      kind == OfficeVisualKind.chartColumn ||
      kind == OfficeVisualKind.chartBar ||
      kind == OfficeVisualKind.chartPie ||
      kind == OfficeVisualKind.chartLine;

  /// isDiagram API.
  bool get isDiagram =>
      kind == OfficeVisualKind.diagramProcess ||
      kind == OfficeVisualKind.diagramCycle ||
      kind == OfficeVisualKind.diagramHierarchy;

  /// isPicture API.
  bool get isPicture => kind == OfficeVisualKind.picture;

  /// Whether this floating picture can be placed within its anchor's cell.
  bool get canAnchorInTableCell => canAnchorInTableCellWith(picture.wrap);

  /// Whether changing the wrap can keep this picture in its cell paragraph.
  bool canAnchorInTableCellWith(PictureWrap wrap) =>
      isPicture &&
      picture.verticalAlignment == null &&
      picture.horizontalAlignment == null &&
      switch (wrap) {
        PictureWrap.behind || PictureWrap.inFront =>
          picture.horizontalReference == PictureHorizontalReference.column &&
              picture.verticalReference == PictureVerticalReference.paragraph &&
              offsetX.isFinite &&
              offsetY.isFinite,
        PictureWrap.square ||
        PictureWrap.tight ||
        PictureWrap.through ||
        PictureWrap.topAndBottom =>
          picture.horizontalReference == null &&
              picture.verticalReference == null &&
              offsetX.isFinite &&
              offsetX >= 0 &&
              offsetY.isFinite &&
              offsetY >= 0,
        _ => false,
      };

  /// copy API.
  OfficeVisual copy() => OfficeVisual(
    kind: kind,
    title: title,
    points: <ChartPoint>[
      for (final ChartPoint point in points)
        ChartPoint(label: point.label, value: point.value, color: point.color),
    ],
    imageBytes: imageBytes == null ? null : Uint8List.fromList(imageBytes!),
    width: width,
    height: height,
    offsetX: offsetX,
    offsetY: offsetY,
    picture: picture.copy(),
    chart: chart.copy(),
    importedLineChart: importedLineChart,
    importedBarChart: importedBarChart,
    importedRings: importedRings,
    source: source,
    object: object,
  );

  /// A chart without some of its [lines] and of its [bars], or what else it has.
  OfficeVisual withoutSeries({
    Set<int> bars = const {},
    Set<int> lines = const {},
  }) => copy()
    ..importedLineChart = importedLineChart?.withoutSeries(lines)
    ..importedBarChart = importedBarChart?.withoutSeries(bars)
    ..importedRings = importedRings == null
        ? null
        : _listWithout(importedRings!, bars);

  /// A chart without the categories at [places], which leave no gap.
  OfficeVisual without(Set<int> places) {
    final next = _placesWithout(
      places,
      [
        points.length,
        for (final ring in importedRings ?? const <ChartSeries>[])
          for (final point in ring.points) point.x!.toInt() + 1,
      ].fold(0, math.max),
    );
    return copy()
      ..points = [
        for (final (index, point) in points.indexed)
          if (next.containsKey(index)) point,
      ]
      ..importedLineChart = importedLineChart?.without(places)
      ..importedBarChart = importedBarChart?.without(places)
      ..importedRings = importedRings == null
          ? null
          : [for (final ring in importedRings!) _seriesAt(ring, next)];
  }

  /// restoreFrom API.
  void restoreFrom(OfficeVisual source) {
    kind = source.kind;
    title = source.title;
    points
      ..clear()
      ..addAll(source.points);
    imageBytes = source.imageBytes == null
        ? null
        : Uint8List.fromList(source.imageBytes!);
    width = source.width;
    height = source.height;
    offsetX = source.offsetX;
    offsetY = source.offsetY;
    picture = source.picture.copy();
    chart = source.chart.copy();
    importedLineChart = source.importedLineChart;
    importedBarChart = source.importedBarChart;
    importedRings = source.importedRings;
    this.source = source.source;
  }

  /// addSamplePoint API.
  void addSamplePoint({required bool arabic}) {
    final int n = points.length + 1;
    points.add(
      ChartPoint(
        label: arabic ? 'ن$n' : 'P$n',
        value: 40 + (n * 7) % 35,
        color: VisualPalette.fills[points.length % VisualPalette.fills.length],
      ),
    );
  }

  /// removeLastPoint API.
  void removeLastPoint() {
    if (points.length > 1) {
      points.removeLast();
    }
  }

  /// bumpPointValue API.
  void bumpPointValue(int index, double delta) {
    if (index < 0 || index >= points.length) {
      return;
    }
    final ChartPoint p = points[index];
    points[index] = p.copyWith(value: (p.value + delta).clamp(1, 200));
  }

  /// cyclePointColor API.
  void cyclePointColor(int index) {
    if (index < 0 || index >= points.length) {
      return;
    }
    final ChartPoint p = points[index];
    points[index] = p.copyWith(color: VisualPalette.nextFill(p.color));
  }

  /// cyclePointLabel API.
  void cyclePointLabel(int index, {required bool arabic}) {
    if (index < 0 || index >= points.length) {
      return;
    }
    const List<String> en = <String>['Q1', 'Q2', 'Q3', 'Q4', 'East', 'West'];
    const List<String> ar = <String>['ر١', 'ر٢', 'ر٣', 'ر٤', 'شرق', 'غرب'];
    final List<String> labels = arabic ? ar : en;
    final ChartPoint p = points[index];
    final int i = labels.indexOf(p.label);
    points[index] = p.copyWith(label: labels[(i + 1) % labels.length]);
  }

  /// cycleTitle API.
  void cycleTitle({required bool arabic}) {
    const List<String> en = <String>[
      'Sales',
      'Revenue',
      'Share',
      'Trend',
      'Mix',
    ];
    const List<String> ar = <String>['مبيعات', 'إيراد', 'حصة', 'اتجاه', 'مزيج'];
    final List<String> titles = arabic ? ar : en;
    final int i = titles.indexOf(title);
    title = titles[(i + 1) % titles.length];
  }

  /// cropBy API.
  void cropBy(double delta) {
    final double next = (picture.cropLeft + delta).clamp(0.0, 0.4);
    picture
      ..cropLeft = next
      ..cropTop = next
      ..cropRight = next
      ..cropBottom = next;
  }

  /// rotateBy API.
  void rotateBy(double degrees) {
    picture.rotationDeg = (picture.rotationDeg + degrees) % 360;
  }

  /// bumpBrightness API.
  void bumpBrightness(double delta) {
    picture.brightness = (picture.brightness + delta).clamp(-0.5, 0.5);
  }

  /// bumpContrast API.
  void bumpContrast(double delta) {
    picture.contrast = (picture.contrast + delta).clamp(0.5, 1.8);
  }

  /// cycleBorder API.
  void cycleBorder() {
    picture.borderColor = VisualPalette.nextBorder(picture.borderColor);
    picture.borderWidth = picture.borderColor.isEmpty ? 0 : 3;
  }

  /// bumpTransparency API.
  void bumpTransparency(double delta) {
    picture.transparency = (picture.transparency + delta).clamp(0.0, 1.0);
  }

  /// toggleFlipH API.
  void toggleFlipH() {
    picture.flipH = !picture.flipH;
  }

  /// toggleFlipV API.
  void toggleFlipV() {
    picture.flipV = !picture.flipV;
  }

  /// cycleWrap API.
  void cycleWrap() {
    const List<PictureWrap> order = PictureWrap.values;
    picture.wrap = order[(order.indexOf(picture.wrap) + 1) % order.length];
  }

  /// cycleLegendPos API.
  void cycleLegendPos() {
    const List<ChartLegendPos> order = ChartLegendPos.values;
    chart.legendPos =
        order[(order.indexOf(chart.legendPos) + 1) % order.length];
  }

  /// resetPicture API.
  void resetPicture() {
    picture.reset();
  }

  /// nextKind API.
  static OfficeVisualKind nextKind(OfficeVisualKind kind) {
    const List<OfficeVisualKind> order = OfficeVisualKind.values;
    return order[(order.indexOf(kind) + 1) % order.length];
  }

  /// sampleSeries API.
  static List<ChartPoint> sampleSeries({bool arabic = false}) {
    return <ChartPoint>[
      ChartPoint(label: arabic ? 'ر١' : 'Q1', value: 42, color: '2B579A'),
      ChartPoint(label: arabic ? 'ر٢' : 'Q2', value: 55, color: '217346'),
      ChartPoint(label: arabic ? 'ر٣' : 'Q3', value: 38, color: 'B7472A'),
      ChartPoint(label: arabic ? 'ر٤' : 'Q4', value: 61, color: 'ED7D31'),
    ];
  }

  /// sampleSteps API.
  static List<ChartPoint> sampleSteps({bool arabic = false}) {
    return <ChartPoint>[
      ChartPoint(label: arabic ? 'خطّط' : 'Plan', value: 1, color: '2B579A'),
      ChartPoint(label: arabic ? 'ابنِ' : 'Build', value: 1, color: '217346'),
      ChartPoint(label: arabic ? 'راجع' : 'Review', value: 1, color: 'B7472A'),
    ];
  }
}

/// Native worksheet drawing marker. Insets are stored in OOXML units.
typedef SmlDrawingMarker = ({int col, int row, int colEmu, int rowEmu});

/// Floating drawing anchored to a worksheet cell.
class SmlDrawing {
  /// SmlDrawing API.
  SmlDrawing({
    required this.visual,
    this.col = 6,
    this.row = 1,
    this.offsetX = 0,
    this.offsetY = 0,
    this.sourceFromA1,
    this.sourceToA1,
    this.sourceSheetName,
    this.labelsFromA1,
    this.labelsToA1,
    this.sourceChartPartUri,
    this.sourceChartState,
    this.importedEndMarker,
    this.twoCellEditAs,
    this.importedOneCellPicture = false,
    this.importedFixedPictureExtent,
    this.importedSvgPicture,
  }) : _importedGeometry = importedEndMarker == null
           ? null
           : (col, row, offsetX, offsetY, visual.width, visual.height);

  /// Original end marker from the worksheet drawing part.
  final SmlDrawingMarker? importedEndMarker;
  final (int, int, double, double, double, double)? _importedGeometry;

  /// Native end marker, available until the drawing is moved or resized.
  SmlDrawingMarker? get twoCellEnd =>
      _importedGeometry ==
          (col, row, offsetX, offsetY, visual.width, visual.height)
      ? importedEndMarker
      : null;

  /// How Excel moves or sizes the drawing when the underlying grid changes.
  final String? twoCellEditAs;

  /// The picture was authored with a native one-cell marker and extent.
  final bool importedOneCellPicture;

  /// Saved picture transform for a two-cell anchor that moves without resizing.
  final ({double width, double height})? importedFixedPictureExtent;

  /// Alternate SVG artwork and the compatibility preview it belongs to.
  final ({Uint8List artwork, Uint8List preview})? importedSvgPicture;

  /// visual API.
  OfficeVisual visual;

  /// col API.
  int col;

  /// row API.
  int row;

  /// offsetX API.
  double offsetX;

  /// offsetY API.
  double offsetY;

  /// sourceFromA1 API.
  String? sourceFromA1;

  /// sourceToA1 API.
  String? sourceToA1;

  /// Sheet holding the source and label ranges; null for the drawing's own
  /// sheet.
  String? sourceSheetName;

  /// First cell of the category (label) range, e.g. a chart's `c:cat` ref.
  String? labelsFromA1;

  /// Last cell of the category (label) range.
  String? labelsToA1;

  /// Original native chart owner and editable projection. Unchanged imported
  /// charts retain all series/title references and native chart metadata.
  String? sourceChartPartUri;
  String? sourceChartState;

  /// Whether cells of the chart had something in them. Until then it keeps the
  /// values of its file, and from then on it leaves out empty cells.
  bool followsCells = false;

  /// The cells with the values of the series, when the chart was last
  /// refreshed.
  final seriesCells = <({bool line, int index}), SmlChartCells>{};

  /// The cells with the values of the first series of points, which have no
  /// [sourceFromA1], when the chart was last refreshed.
  SmlChartCells? pointCells;
}
