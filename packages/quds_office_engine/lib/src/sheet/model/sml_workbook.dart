import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../office/office_document_properties.dart';
import '../../opc/opc_archive.dart';
import '../../opc/package_part.dart';
import '../../opc/relationships.dart';
import '../../visual/office_visual.dart';
import '../formula/formula_refs.dart';
import '../shared_strings.dart';
import '../styles/sml_styles.dart';
import 'sml_analysis.dart';
import 'sml_axis_offsets.dart';
import 'sml_external_book.dart';
import 'sml_sparkline.dart';

/// Enum SmlCellType.
enum SmlCellType { number, string, boolean, error, formula }

/// Class SmlCellRef.
class SmlCellRef {
  /// SmlCellRef API.
  const SmlCellRef(this.col, this.row);

  /// col API.
  final int col;

  /// row API.
  final int row;

  /// parse API.
  factory SmlCellRef.parse(String a1) {
    final Match? match = RegExp(r'^\$?([A-Za-z]+)\$?(\d+)$').firstMatch(a1);
    if (match == null) {
      throw FormatException('Invalid A1 reference: $a1');
    }
    return SmlCellRef(
      _colToIndex(match.group(1)!),
      int.parse(match.group(2)!) - 1,
    );
  }

  /// a1 API.
  String get a1 => '${_indexToCol(col)}${row + 1}';

  static int _colToIndex(String letters) {
    var n = 0;
    for (int i = 0; i < letters.length; i++) {
      n = n * 26 + (letters[i].toUpperCase().codeUnitAt(0) - 64);
    }
    return n - 1;
  }

  static String _indexToCol(int index) {
    var n = index + 1;
    final StringBuffer buffer = StringBuffer();
    while (n > 0) {
      n--;
      buffer.writeCharCode(65 + (n % 26));
      n ~/= 26;
    }
    return buffer.toString().split('').reversed.join();
  }
}

/// Class SmlRange.
class SmlRange {
  /// SmlRange API.
  const SmlRange(this.start, this.end);

  /// start API.
  final SmlCellRef start;

  /// end API.
  final SmlCellRef end;

  /// parse API.
  factory SmlRange.parse(String a1) {
    final int colon = a1.indexOf(':');
    if (colon < 0) {
      final SmlCellRef one = SmlCellRef.parse(a1);
      return SmlRange(one, one);
    }
    return SmlRange(
      SmlCellRef.parse(a1.substring(0, colon)),
      SmlCellRef.parse(a1.substring(colon + 1)),
    );
  }

  /// cells API.
  Iterable<SmlCellRef> get cells sync* {
    for (int r = minRow; r <= maxRow; r++) {
      for (int c = minCol; c <= maxCol; c++) {
        yield SmlCellRef(c, r);
      }
    }
  }

  /// minCol API.
  int get minCol => start.col < end.col ? start.col : end.col;

  /// maxCol API.
  int get maxCol => start.col > end.col ? start.col : end.col;

  /// minRow API.
  int get minRow => start.row < end.row ? start.row : end.row;

  /// maxRow API.
  int get maxRow => start.row > end.row ? start.row : end.row;

  /// Number of cells in this rectangular range, including missing cells.
  int get cellCount => (maxRow - minRow + 1) * (maxCol - minCol + 1);

  /// True when the range is a single cell.
  bool get isSingleCell => start.col == end.col && start.row == end.row;

  /// contains API.
  bool contains(int col, int row) =>
      col >= minCol && col <= maxCol && row >= minRow && row <= maxRow;

  /// containsRef API.
  bool containsRef(SmlCellRef ref) => contains(ref.col, ref.row);
}

/// A merged rectangle (`mergeCell/@ref`), inclusive on every edge.
class SmlMerge {
  /// SmlMerge API.
  SmlMerge({required int c0, required int r0, required int c1, required int r1})
    : c0 = c0 < c1 ? c0 : c1,
      r0 = r0 < r1 ? r0 : r1,
      c1 = c0 > c1 ? c0 : c1,
      r1 = r0 > r1 ? r0 : r1;

  /// parse API.
  factory SmlMerge.parse(String a1) {
    final SmlRange range = SmlRange.parse(a1);
    return SmlMerge(
      c0: range.minCol,
      r0: range.minRow,
      c1: range.maxCol,
      r1: range.maxRow,
    );
  }

  /// Left column (origin).
  final int c0;

  /// Top row (origin).
  final int r0;

  /// Right column.
  final int c1;

  /// Bottom row.
  final int r1;

  /// origin API.
  SmlCellRef get origin => SmlCellRef(c0, r0);

  /// a1 API.
  String get a1 => c0 == c1 && r0 == r1
      ? origin.a1
      : '${origin.a1}:${SmlCellRef(c1, r1).a1}';

  /// isSingle API.
  bool get isSingle => c0 == c1 && r0 == r1;

  /// contains API.
  bool contains(int col, int row) =>
      col >= c0 && col <= c1 && row >= r0 && row <= r1;

  /// containsRef API.
  bool containsRef(SmlCellRef ref) => contains(ref.col, ref.row);

  /// isOrigin API.
  bool isOrigin(int col, int row) => col == c0 && row == r0;

  /// Covered non-origin cell inside this merge.
  bool isCovered(int col, int row) => contains(col, row) && !isOrigin(col, row);

  /// overlaps API.
  bool overlaps(SmlMerge other) =>
      c0 <= other.c1 && c1 >= other.c0 && r0 <= other.r1 && r1 >= other.r0;

  /// equalsRange API.
  bool equalsRange(SmlRange range) =>
      c0 == range.minCol &&
      r0 == range.minRow &&
      c1 == range.maxCol &&
      r1 == range.maxRow;

  /// copy API.
  SmlMerge copy() => SmlMerge(c0: c0, r0: r0, c1: c1, r1: r1);
}

/// Class SmlCell.
class SmlCell {
  /// SmlCell API.
  SmlCell({
    required this.ref,
    this.type = SmlCellType.number,
    Object? value,
    this.formula,
    this.styleIndex = 0,
    this.hasExplicitStyleIndex = false,
    this.horizontalAlign = SmlHAlign.general,
    this.wrapText,
    this._fillRgb = '',
    this.hasExplicitFillColorEdit = false,
    this._fontRgb = '',
    this.hasExplicitFontColorEdit = false,
    this.fontBold = false,
    this.fontItalic,
    this.fontSize = 11,
    this.fontFamily = '',
    this.borderRgb = '',
    this.borderWidth = 0,
    this.locked = true,
    this.hyperlink,
    // The value setter clears ownership only for subsequent writes.
    // ignore: prefer_initializing_formals
  }) : _value = value;

  /// ref API.
  SmlCellRef ref;

  /// type API.
  SmlCellType type;

  /// value API.
  Object? _value;

  Object? get value => _value;
  set value(Object? value) {
    _value = value;
    spillAnchor = null;
  }

  /// Formula cell owning this generated spill value, when present.
  SmlCellRef? spillAnchor;

  SmlRange? _spillRange;
  ({int columns, int rows})? _blockedSpillSize;
  String? _spillFormula;

  /// Extent of the previous spill, retained until recalculation cleans it up.
  SmlRange? get spillRange => _spillRange;
  set spillRange(SmlRange? range) {
    _spillRange = range;
    _spillFormula = formula;
  }

  /// Extent valid for the currently authored formula.
  SmlRange? get currentSpillRange =>
      _spillFormula == formula ? _spillRange : null;

  /// Requested dimensions of the current formula's blocked spill.
  ({int columns, int rows})? get blockedSpillSize =>
      _spillFormula == formula ? _blockedSpillSize : null;
  set blockedSpillSize(({int columns, int rows})? size) {
    _blockedSpillSize = size;
    _spillFormula = formula;
  }

  /// Imported run formatting for the original cell value.
  SmlRichString? sourceRichString;

  /// Rich formatting when the current value still matches the source text.
  SmlRichString? get richString {
    final source = sourceRichString;
    return formula == null && value == source?.text ? source : null;
  }

  /// formula API.
  String? formula;

  /// Changes the references of the formula, which stays the same otherwise.
  void moveFormula(String text) {
    final spill = currentSpillRange;
    final mode = arrayMode?.formula == formula ? arrayMode : null;
    formula = text;
    if (spill != null) spillRange = spill;
    if (mode != null) arrayMode = (formula: text, scalar: mode.scalar);
  }

  /// Whether the formula takes one value from a range where it needs one, as in
  /// files of older programs, or calculates with each. Valid for this text only.
  ({String formula, bool scalar})? arrayMode;

  /// Metadata retained for an imported array formula occupying one cell.
  ({
    String formula,
    String address,
    String range,
    int? metadataIndex,
    bool? alwaysCalculateArray,
    bool? calculate,
  })?
  importedSingleCellArray;

  /// External URL or internal `Sheet!A1` location.
  String? hyperlink;

  /// styleIndex API.
  int styleIndex;

  /// Whether the imported cell explicitly selected its style, including zero.
  /// Retained through copies so native style presence survives serialization.
  bool hasExplicitStyleIndex;

  /// horizontalAlign API.
  SmlHAlign horizontalAlign;

  /// Whether the cell wraps text; null means inherit the base xf.
  bool? wrapText;

  String _fillRgb;

  /// Solid fill as `RRGGBB`; empty means no fill. Assigning this property
  /// explicitly replaces native theme, pattern or gradient fill semantics,
  /// even when the modeled RGB is unchanged.
  String get fillRgb => _fillRgb;
  set fillRgb(String value) {
    _fillRgb = value;
    hasExplicitFillColorEdit = true;
  }

  /// Whether a solid/no-fill command was applied after import. Importers and
  /// history/copy operations restore this provenance along with [fillRgb].
  bool hasExplicitFillColorEdit;

  String _fontRgb;

  /// Font color as `RRGGBB`; empty means the theme default.
  /// Assigning it explicitly replaces a native theme/indexed color even when
  /// its currently resolved RGB is equal to the requested color.
  String get fontRgb => _fontRgb;
  set fontRgb(String value) {
    _fontRgb = value;
    hasExplicitFontColorEdit = true;
  }

  /// Whether the color was explicitly assigned after import. Importers and
  /// history/copy operations restore this provenance along with [fontRgb].
  bool hasExplicitFontColorEdit;

  /// fontBold API.
  bool fontBold;

  /// Italic font; null keeps the italic state of the cell's current style.
  bool? fontItalic;

  /// Point size from the cell xf font; `11` is Calibri default.
  double fontSize;

  /// Font family from the cell xf font; `Calibri` is the OOXML default.
  String fontFamily;

  /// Uniform cell border as `RRGGBB`; empty means no true border.
  String borderRgb;

  /// Border stroke width in points when [borderRgb] is set (`0` → 0.5 pt).
  double borderWidth;

  /// Excel default: locked when the sheet is protected.
  bool locked;

  /// asNumber API.
  double? get asNumber {
    final Object? v = value;
    if (v is num) {
      return v.toDouble();
    }
    if (v is String) {
      return double.tryParse(v);
    }
    if (v is bool) {
      return v ? 1 : 0;
    }
    return null;
  }

  /// asString API.
  String get asString => value?.toString() ?? '';

  /// Another cell with the same content and format.
  SmlCell copy() => SmlCell(ref: ref)..assign(this);

  /// Takes the content and format of [source], but not its place.
  void assign(SmlCell source) {
    type = source.type;
    value = source.value;
    formula = source.formula;
    sourceRichString = source.sourceRichString;
    arrayMode = source.arrayMode;
    assignFormat(source);
  }

  /// Takes the format of [source], whose style is one of the same workbook.
  void assignFormat(SmlCell source) {
    styleIndex = source.styleIndex;
    hasExplicitStyleIndex = source.hasExplicitStyleIndex;
    horizontalAlign = source.horizontalAlign;
    wrapText = source.wrapText;
    _fillRgb = source.fillRgb;
    hasExplicitFillColorEdit = source.hasExplicitFillColorEdit;
    _fontRgb = source.fontRgb;
    hasExplicitFontColorEdit = source.hasExplicitFontColorEdit;
    fontBold = source.fontBold;
    fontItalic = source.fontItalic;
    fontSize = source.fontSize;
    fontFamily = source.fontFamily;
    borderRgb = source.borderRgb;
    borderWidth = source.borderWidth;
    locked = source.locked;
    hyperlink = source.hyperlink;
  }

  /// Takes the format that [styles] has at [index].
  void applyNativeStyle(
    SmlStyleSheet? styles,
    int index, {
    required bool explicit,
  }) {
    styleIndex = index;
    hasExplicitStyleIndex = explicit;
    horizontalAlign = styles?.alignAt(index) ?? SmlHAlign.general;
    _fillRgb = styles?.fillAt(index) ?? '';
    hasExplicitFillColorEdit = false;
    _fontRgb = styles?.fontAt(index) ?? '';
    hasExplicitFontColorEdit = false;
    fontBold = styles?.boldAt(index) ?? false;
    fontSize = styles?.sizeAt(index) ?? 11;
    fontFamily = styles?.familyAt(index) ?? 'Calibri';
    locked = styles?.lockedAt(index) ?? true;
  }

  /// hasContent API.
  bool get hasContent {
    if (formula != null && formula!.isNotEmpty) {
      return true;
    }
    if (value == null) {
      return false;
    }
    return asString.isNotEmpty;
  }
}

/// Native XLSX row formatting and border flags used for automatic sizing.
typedef SmlNativeRowLayout = ({
  int? styleIndex,
  bool customFormat,
  bool thickTop,
  bool thickBottom,
});

/// Class SmlRow.
class SmlRow {
  /// SmlRow API.
  SmlRow(
    this.index, {
    Map<int, SmlCell>? cells,
    this.nativeLayout,
    this.nativeBaselineDescentPx,
  }) : cells = cells ?? <int, SmlCell>{};

  /// Imported XLSX row format.
  SmlNativeRowLayout? nativeLayout;

  /// Native baseline distance from the bottom of the row at 100% zoom.
  double? nativeBaselineDescentPx;

  /// index API.
  final int index;

  /// cells API.
  final Map<int, SmlCell> cells;

  /// cell API.
  SmlCell cell(int col) =>
      cells.putIfAbsent(col, () => SmlCell(ref: SmlCellRef(col, index)));
}

/// Class SmlHeaderFooter.
class SmlHeaderFooter {
  /// SmlHeaderFooter API.
  SmlHeaderFooter({
    this.headerLeft = '',
    this.headerCenter = '',
    this.headerRight = '',
    this.footerLeft = '',
    this.footerCenter = '',
    this.footerRight = '',
    this.scaleWithDocument = true,
    this.alignWithMargins = true,
  });

  /// headerLeft API.
  String headerLeft;

  /// headerCenter API.
  String headerCenter;

  /// headerRight API.
  String headerRight;

  /// footerLeft API.
  String footerLeft;

  /// footerCenter API.
  String footerCenter;

  /// footerRight API.
  String footerRight;

  /// Applies the worksheet print scale to header/footer text and pictures.
  bool scaleWithDocument;

  /// Uses the worksheet's horizontal margins for headers and footers.
  bool alignWithMargins;

  /// Takes in the text of a header or footer as files have it, with a mark
  /// before each of its three parts.
  void readSections(String raw, {required bool header}) {
    // Formatting codes (`&"Arial,Bold"`, `&12`, `&B`, `&&`) stay in the
    // section text; only `&L` / `&C` / `&R` switch sections.
    final sections = {
      'L': StringBuffer(),
      'C': StringBuffer(),
      'R': StringBuffer(),
    };
    var current = sections['C']!;
    var i = 0;
    while (i < raw.length) {
      if (raw[i] != '&' || i + 1 >= raw.length) {
        current.write(raw[i++]);
        continue;
      }
      final code = raw[i + 1];
      if (sections[code] case final section?) {
        current = section;
        i += 2;
        continue;
      }
      final close = code == '"' ? raw.indexOf('"', i + 2) : i + 1;
      final end = close < 0 ? raw.length : close + 1;
      current.write(raw.substring(i, end));
      i = end;
    }
    final left = '${sections['L']}';
    final center = '${sections['C']}';
    final right = '${sections['R']}';
    if (header) {
      headerLeft = left;
      headerCenter = center;
      headerRight = right;
    } else {
      footerLeft = left;
      footerCenter = center;
      footerRight = right;
    }
  }

  /// True when any section has text.
  bool get isEmpty =>
      headerLeft.isEmpty &&
      headerCenter.isEmpty &&
      headerRight.isEmpty &&
      footerLeft.isEmpty &&
      footerCenter.isEmpty &&
      footerRight.isEmpty;

  /// copy API.
  SmlHeaderFooter copy() => SmlHeaderFooter(
    headerLeft: headerLeft,
    headerCenter: headerCenter,
    headerRight: headerRight,
    footerLeft: footerLeft,
    footerCenter: footerCenter,
    footerRight: footerRight,
    scaleWithDocument: scaleWithDocument,
    alignWithMargins: alignWithMargins,
  );
}

/// Paper orientation for a worksheet print layout.
enum SmlPageOrientation { portrait, landscape }

/// Worksheet print page setup retained across ODS and XLSX round-trips.
class SmlPageSetup {
  static const _a4WidthIn = 210 / 25.4;
  static const _a4HeightIn = 297 / 25.4;

  /// SmlPageSetup API.
  SmlPageSetup({
    this.orientation = SmlPageOrientation.portrait,
    this.paperSize = 9,
    this.paperWidthIn = _a4WidthIn,
    this.paperHeightIn = _a4HeightIn,
    this.marginLeftIn = 0.7874,
    this.marginRightIn = 0.7874,
    this.marginTopIn = 0.7874,
    this.marginBottomIn = 0.7874,
    this.headerMarginIn = 0.3937,
    this.footerMarginIn = 0.3937,
    this.scale = 100,
    this.fitToPage = false,
    this.fitToWidth = 1,
    this.fitToHeight = 1,
    this.printGridlines = false,
    this.printHeadings = false,
    this.printAcrossThenDown = false,
    this.centerHorizontally = false,
    this.centerVertically = false,
    this.firstPageNumber,
    this.useFirstPageNumber = false,
    this.blackAndWhite = false,
    this.draft = false,
  });

  SmlPageSetup copy() =>
      SmlPageSetup(
          orientation: orientation,
          paperSize: paperSize,
          paperWidthIn: paperWidthIn,
          paperHeightIn: paperHeightIn,
          marginLeftIn: marginLeftIn,
          marginRightIn: marginRightIn,
          marginTopIn: marginTopIn,
          marginBottomIn: marginBottomIn,
          headerMarginIn: headerMarginIn,
          footerMarginIn: footerMarginIn,
          scale: scale,
          fitToPage: fitToPage,
          fitToWidth: fitToWidth,
          fitToHeight: fitToHeight,
          printGridlines: printGridlines,
          printHeadings: printHeadings,
          printAcrossThenDown: printAcrossThenDown,
          centerHorizontally: centerHorizontally,
          centerVertically: centerVertically,
          firstPageNumber: firstPageNumber,
          useFirstPageNumber: useFirstPageNumber,
          blackAndWhite: blackAndWhite,
          draft: draft,
        )
        ..importedWithoutPageSetup = importedWithoutPageSetup
        ..importedWithoutPaperSize = importedWithoutPaperSize
        ..importedPrintScalingAttributes = importedPrintScalingAttributes
        ..importedPrinterPreferences = importedPrinterPreferences
        ..importedHorizontalDpi = importedHorizontalDpi
        ..importedVerticalDpi = importedVerticalDpi;

  /// Page orientation.
  SmlPageOrientation orientation;

  /// Excel `pageSetup/@paperSize` code (9 is A4).
  int paperSize;

  /// Page width in inches, used by ODF page layouts.
  double paperWidthIn;

  /// Page height in inches, used by ODF page layouts.
  double paperHeightIn;

  /// Left margin in inches.
  double marginLeftIn;

  /// Right margin in inches.
  double marginRightIn;

  /// Top margin in inches.
  double marginTopIn;

  /// Bottom margin in inches.
  double marginBottomIn;

  /// Header margin in inches.
  double headerMarginIn;

  /// Footer margin in inches.
  double footerMarginIn;

  /// Print scale percentage.
  int scale;

  /// Whether to fit to the requested page counts instead of using [scale].
  bool fitToPage;

  /// Fit-to-width page count (0 means automatic).
  int fitToWidth;

  /// Fit-to-height page count (0 means automatic).
  int fitToHeight;

  /// Whether grid lines print.
  bool printGridlines;

  /// Whether row and column headings print.
  bool printHeadings;

  /// Print horizontal page bands before advancing to the next row band.
  bool printAcrossThenDown;

  /// Center the printed sheet horizontally.
  bool centerHorizontally;

  /// Center the printed sheet vertically.
  bool centerVertically;

  /// Explicit first printed page number.
  int? firstPageNumber;

  /// Whether [firstPageNumber] is honored.
  bool useFirstPageNumber;

  /// Print in black and white.
  bool blackAndWhite;

  /// Print in draft quality.
  bool draft;

  /// The imported worksheet had margins or print options but no page setup.
  bool importedWithoutPageSetup = false;

  /// The imported page setup delegates the paper size to the print context.
  bool importedWithoutPaperSize = false;

  /// Explicit scale and fit attributes in an imported XLSX page setup.
  /// Null denotes a page setup created by the app.
  Set<String>? importedPrintScalingAttributes;

  /// Native printer preferences preserved for XLSX save without interpreting
  /// them in the PDF renderer.
  Map<String, String> importedPrinterPreferences = const {};

  /// Horizontal and vertical device resolution stored in native XLSX.
  int? importedHorizontalDpi;
  int? importedVerticalDpi;

  /// Relationship to the source XLSX worksheet's native printer settings.
  String? importedPrinterSettingsRelationshipId;

  /// Applies a known Excel paper code while retaining unfamiliar codes.
  void setExcelPaperSize(int code) {
    importedWithoutPageSetup = false;
    importedWithoutPaperSize = false;
    paperSize = code;
    final dimensions = switch (code) {
      1 => (8.5, 11.0),
      3 => (11.0, 17.0),
      5 => (8.5, 14.0),
      8 => (11.69, 16.54),
      9 => (_a4WidthIn, _a4HeightIn),
      11 => (5.83, 8.27),
      12 => (9.84, 13.9),
      13 => (6.93, 9.84),
      _ => null,
    };
    if (dimensions != null) {
      paperWidthIn = dimensions.$1;
      paperHeightIn = dimensions.$2;
    }
  }
}

/// Height metadata captured for worksheet resize and grid undo.
typedef SmlRowHeightSnapshot = ({double? pixels, bool automatic});

/// Reversible column state, retaining imported width precision and the metric
/// under which its pixel projection was captured.
class SmlColumnSnapshot {
  SmlColumnSnapshot._({
    required this.pixelWidth,
    required this.nativeWidth,
    required this.maximumDigitWidthPx,
    required Map<String, String> properties,
  }) : properties = Map<String, String>.unmodifiable(properties);

  final double? pixelWidth;
  final double? nativeWidth;
  final int maximumDigitWidthPx;
  final Map<String, String> properties;
}

/// Native selection of a worksheet pane.
typedef SmlViewSelection = ({
  String? activeCell,
  String? rangeReferences,
  String? activeRangeIndex,
});

/// Source XLSX shared formula and its expanded formulas by cell coordinate.
class SmlSharedFormulaGroup {
  SmlSharedFormulaGroup(this.range);

  final SmlRange range;
  final Map<(int, int), String> members = {};
}

/// Original image part and relationship retained with an imported picture.
typedef SmlSourcePicture = ({
  PackageRelationship relationship,
  PackagePart media,
  Uint8List mediaBytes,
});

/// Editable projection compared before rewriting native picture markup.
typedef SmlSourcePictureDrawing = ({
  Uint8List markup,
  String projection,
  List<SmlDrawing> drawings,
  List<SmlSourcePicture> pictures,
});

/// The worksheet's native drawing attachment, including opaque-only parts.
typedef SmlDrawingAttachment = ({
  PackageRelationship relationship,
  PackagePart part,
  bool editable,
  SmlSourcePictureDrawing? pictureSource,
});

/// Class SmlWorksheet.
class SmlWorksheet {
  /// SmlWorksheet API.
  SmlWorksheet({
    required this.name,
    required this.sheetId,
    this.sourcePartUri,
    this.rightToLeft = false,
    this.hidden = false,
    this.tabColorRgb,
    this.freezeRows = 0,
    this.freezeCols = 0,
    Map<int, SmlRow>? rows,
    List<SmlDrawing>? drawings,
    Map<int, double>? columnWidths,
    Map<int, Map<String, String>>? columnProperties,
    Map<int, double>? rowHeights,
    Set<int>? hiddenRows,
    Map<int, int>? rowOutlineLevels,
    List<SmlMerge>? merges,
    List<SmlDataValidation>? validations,
    List<SmlConditionalRule>? conditionalFormats,
    this.autoFilter,
    this.printArea,
    this.printTitleRows,
    this.printTitleCols,
    this.headerFooter,
    this.pageSetup,
    this.protection,
    List<SmlComment>? comments,
    List<SmlTable>? tables,
    List<SmlPivotTable>? pivots,
    List<SmlSparkline>? sparklines,
  }) : rows = rows ?? <int, SmlRow>{},
       drawings = drawings ?? <SmlDrawing>[],
       columnWidths = columnWidths ?? <int, double>{},
       columnProperties = columnProperties ?? <int, Map<String, String>>{},
       rowHeights = rowHeights ?? <int, double>{},
       hiddenRows = hiddenRows ?? <int>{},
       rowOutlineLevels = rowOutlineLevels ?? <int, int>{},
       merges = merges ?? <SmlMerge>[],
       validations = validations ?? <SmlDataValidation>[],
       conditionalFormats = conditionalFormats ?? <SmlConditionalRule>[],
       comments = comments ?? <SmlComment>[],
       tables = tables ?? <SmlTable>[],
       pivots = pivots ?? <SmlPivotTable>[],
       sparklines = sparklines ?? <SmlSparkline>[];

  /// Original owning part, retained when worksheets are reordered.
  String? sourcePartUri;

  /// Drawing save state carried with the worksheet across worker isolates.
  SmlDrawingAttachment? sourceDrawingAttachment;

  /// Whether the worksheet tab is hidden in the workbook.
  bool hidden;

  /// Optional six-digit RGB tab colour, without alpha.
  String? tabColorRgb;

  /// The color of the tab in the file, which may be one of its theme there.
  String? importedTabColorRgb;

  /// Imported native rule groups remain intact while their editable projection
  /// is unchanged. A reference-only rename rebases these snapshots atomically.
  String? sourceValidationState;
  String? sourceConditionalFormatState;

  /// Snapshot of editable XLSX validation settings, optionally rewriting refs.
  String validationState([String Function(String)? rewrite]) => jsonEncode([
    for (final rule in validations)
      [
        rule.range.start.a1,
        rule.range.end.a1,
        rule.kind.name,
        rewrite?.call(rule.formula1) ?? rule.formula1,
        rewrite?.call(rule.formula2) ?? rule.formula2,
        rule.operator.name,
        rule.allowBlank,
        rule.promptTitle,
        rule.prompt,
        rule.errorTitle,
        rule.error,
        rule.errorStyle,
        rule.showInputMessage,
        rule.showErrorMessage,
      ],
  ]);

  /// Snapshot of every editable conditional-format property.
  String conditionalFormatState([String Function(String)? rewrite]) =>
      jsonEncode([
        for (final rule in conditionalFormats)
          [
            [
              for (final area in rule.ranges) [area.start.a1, area.end.a1],
            ],
            rule.kind.name,
            rewrite?.call(rule.formula) ?? rule.formula,
            rewrite?.call(rule.formula2) ?? rule.formula2,
            rule.importedTextCriterion,
            rule.rank,
            rule.priority,
            rule.stopIfTrue,
            rule.fillRgb,
            rule.fontRgb,
            rule.dataBarColor,
            rule.iconSetType,
            [
              for (final stop in rule.colorScaleStops)
                [stop.type, stop.value, stop.colorRgb],
            ],
          ],
      ]);

  /// Excel worksheet column count (A … XFD).
  static const int excelColumnCount = 16384;

  /// Excel worksheet row count (1 … 1048576).
  static const int excelRowCount = 1048576;

  /// Default rendered column width in CSS pixels (Excel default ≈ 8.43 chars).
  static const double defaultColumnWidthPx = 64;

  /// Default rendered row height in CSS pixels (Excel default 15 pt @ 96 dpi).
  static const double defaultRowHeightPx = 20;

  /// minColumnWidthPx API.
  static const double minColumnWidthPx = 8;

  /// maxColumnWidthPx API.
  static const double maxColumnWidthPx = 800;

  /// minRowHeightPx API.
  static const double minRowHeightPx = 8;

  /// maxRowHeightPx API.
  static const double maxRowHeightPx = 409;

  /// OOXML `col/@width` units matching [defaultColumnWidthPx]. The Excel UI
  /// displays about 8.43 characters, but the stored width includes padding.
  static const double excelDefaultColumnWidth = 9.140625;

  /// Calibri 11 maximum digit width at 96 dpi, used by the default sheet font.
  static const int defaultMaximumDigitWidthPx = 7;

  /// name API.
  String name;

  /// sheetId API.
  int sheetId;

  /// Excel `sheetView/@rightToLeft`: column A sits on the right.
  bool rightToLeft;

  /// The imported worksheet has a primary view, including a default-only view.
  bool hasImportedWorksheetView = false;

  /// Native zoom and position saved in the primary Excel worksheet view.
  int? viewZoomPercent;

  /// Native zoom presets for the other worksheet views. Zero is automatic.
  int? viewNormalZoomPercent;
  int? viewPageLayoutZoomPercent;
  int? viewPageBreakPreviewZoomPercent;

  SmlCellRef? viewTopLeft;
  SmlCellRef? viewSelection;

  /// Original selection references for the active pane in the primary view.
  SmlViewSelection? importedViewSelection;

  /// Native pane and selections in the primary worksheet view.
  String? importedViewActivePane;
  SmlCellRef? importedFrozenPaneTopLeft;

  /// First visible cell of the scrolling pane for the current split.
  SmlCellRef? get frozenPaneTopLeft {
    final topLeft = importedFrozenPaneTopLeft;
    if (topLeft == null || (freezeCols == 0 && freezeRows == 0)) return null;
    return SmlCellRef(
      topLeft.col < freezeCols ? freezeCols : topLeft.col,
      topLeft.row < freezeRows ? freezeRows : topLeft.row,
    );
  }

  final Map<String, SmlViewSelection> importedPaneSelections = {};

  /// Shared formula groups eligible for reuse on XLSX export.
  final Map<int, SmlSharedFormulaGroup> importedSharedFormulas = {};

  /// Selection of this worksheet tab in the imported workbook view.
  bool? viewTabSelected;

  /// Native worksheet gridline visibility and default-color preference.
  bool? viewShowGridlines;
  bool? viewDefaultGridColor;

  /// Authored default row height in CSS pixels, before per-row overrides.
  double? importedDefaultRowHeightPx;

  /// Whether Excel marks the worksheet-wide default as explicitly sized.
  bool importedDefaultRowHeightIsCustom = false;

  double get effectiveDefaultRowHeightPx =>
      importedDefaultRowHeightPx ?? defaultRowHeightPx;

  /// Frozen row count (`pane/@ySplit`): rows `[0, freezeRows)` stay pinned.
  int freezeRows;

  /// Frozen column count (`pane/@xSplit`): cols `[0, freezeCols)` stay pinned.
  int freezeCols;

  /// rows API.
  final Map<int, SmlRow> rows;

  /// drawings API.
  final List<SmlDrawing> drawings;

  /// Custom column widths in CSS pixels, keyed by 0-based column index.
  final Map<int, double> columnWidths;

  /// Retained column formatting attributes, including hidden/grouping flags,
  /// default cell style, bestFit and phonetic. Width/min/max are modeled apart.
  final Map<int, Map<String, String>> columnProperties;

  /// Whether the worksheet explicitly hides this column.
  bool isColumnHidden(int col) => switch (columnProperties[col]?['hidden']) {
    '1' || 'true' => true,
    _ => false,
  };

  // Preserve original character widths when an import is saved unchanged:
  // several stored widths can map to the same integral pixel width.
  final Map<int, double> _importedColumnWidths = <int, double>{};

  int _maximumDigitWidthPx = defaultMaximumDigitWidthPx;
  double? _nativeDefaultColumnWidth;
  int? _nativeBaseColumnWidth;

  /// Imported default column width in native Excel character units.
  double? get nativeDefaultColumnWidth => _nativeDefaultColumnWidth;

  /// Imported base column width as a character count, before pixel padding.
  int? get nativeBaseColumnWidth => _nativeBaseColumnWidth;

  /// Active 96-dpi Normal-font metric. Seven is an explicit unresolved fallback.
  int get maximumDigitWidthPx => _maximumDigitWidthPx;

  /// Native default widths use the same Normal-font metric as explicit columns.
  /// Files omitting both default/base width retain the historical 64px default.
  double get effectiveDefaultColumnWidthPx =>
      _defaultColumnWidthForMetric(maximumDigitWidthPx);

  double _defaultColumnWidthForMetric(int metric) {
    final width = _nativeDefaultColumnWidth;
    if (width != null) {
      return columnWidthFromExcel(width, maximumDigitWidth: metric);
    }
    final base = _nativeBaseColumnWidth;
    return base == null ? defaultColumnWidthPx : base * metric + 5.0;
  }

  /// Retains native sheetFormatPr values without converting their units.
  /// The serializer preserves existing source XML, or writes these values
  /// when constructing a new worksheet such as an imported ODS copy.
  void importDefaultColumnWidth({double? excelWidth, int? baseCharacters}) {
    if (excelWidth != null && (!excelWidth.isFinite || excelWidth < 0)) {
      throw ArgumentError.value(excelWidth, 'excelWidth');
    }
    if (baseCharacters != null && baseCharacters < 0) {
      throw ArgumentError.value(baseCharacters, 'baseCharacters');
    }
    _nativeDefaultColumnWidth = excelWidth;
    _nativeBaseColumnWidth = baseCharacters;
  }

  // Direct edits to the public pixel map bypass setColumnWidth. Once observed,
  // a mismatch permanently severs its old native association: a later metric
  // must not accidentally make the edited value look like an untouched import.
  double? _currentImportedColumnWidth(int col) {
    final native = _importedColumnWidths[col];
    if (native != null &&
        columnWidths[col] !=
            columnWidthFromExcel(
              native,
              maximumDigitWidth: maximumDigitWidthPx,
            )) {
      _importedColumnWidths.remove(col);
      return null;
    }
    return native;
  }

  bool _hasNativeColumnProjection(SmlColumnSnapshot state) =>
      state.nativeWidth != null &&
      state.pixelWidth ==
          columnWidthFromExcel(
            state.nativeWidth!,
            maximumDigitWidth: state.maximumDigitWidthPx,
          );

  /// Captures a column for editor history without flattening its native width.
  SmlColumnSnapshot captureColumn(int col) => SmlColumnSnapshot._(
    pixelWidth: columnWidths[col],
    nativeWidth: _currentImportedColumnWidth(col),
    maximumDigitWidthPx: maximumDigitWidthPx,
    properties: columnProperties[col] ?? const <String, String>{},
  );

  /// Projects a history state under the current font; authored pixel edits stay
  /// pixels, whereas untouched native widths follow the resolved Normal font.
  double projectedColumnWidth(SmlColumnSnapshot state) {
    final pixels = state.pixelWidth;
    if (pixels == null) return effectiveDefaultColumnWidthPx;
    if (_hasNativeColumnProjection(state)) {
      return columnWidthFromExcel(
        state.nativeWidth!,
        maximumDigitWidth: maximumDigitWidthPx,
      );
    }
    return pixels;
  }

  /// Restores a native-aware history state. Width-only actions preserve later
  /// unrelated formatting, including column style, grouping and visibility.
  void restoreColumn(
    int col,
    SmlColumnSnapshot state, {
    bool widthOnly = false,
  }) {
    if (state.pixelWidth == null) {
      columnWidths.remove(col);
    } else {
      columnWidths[col] = projectedColumnWidth(state);
    }
    if (!_hasNativeColumnProjection(state)) {
      _importedColumnWidths.remove(col);
    } else {
      _importedColumnWidths[col] = state.nativeWidth!;
    }
    if (widthOnly) {
      final custom = state.properties['customWidth'];
      if (custom == null) {
        columnProperties[col]?.remove('customWidth');
      } else {
        (columnProperties[col] ??= <String, String>{})['customWidth'] = custom;
      }
    } else if (state.properties.isEmpty) {
      columnProperties.remove(col);
    } else {
      columnProperties[col] = Map<String, String>.of(state.properties);
    }
  }

  /// Captures all modeled and native column dimensions for grid history.
  Map<int, SmlColumnSnapshot> captureColumns() => {
    for (final col in {
      ...columnWidths.keys,
      ..._importedColumnWidths.keys,
      ...columnProperties.keys,
    })
      col: captureColumn(col),
  };

  /// Restores grid dimensions after a structural history action.
  void restoreColumns(Map<int, SmlColumnSnapshot> columns) {
    columnWidths.clear();
    _importedColumnWidths.clear();
    columnProperties.clear();
    for (final entry in columns.entries) {
      restoreColumn(entry.key, entry.value);
    }
  }

  /// Reprojects untouched imported widths, retaining native precision and later
  /// explicit pixel edits. It changes view geometry, not document content.
  void applyColumnMetrics(int maximumDigitWidth) {
    if (maximumDigitWidth <= 0) {
      throw ArgumentError.value(maximumDigitWidth, 'maximumDigitWidth');
    }
    if (maximumDigitWidth == _maximumDigitWidthPx) return;
    for (final col in _importedColumnWidths.keys.toList()) {
      final native = _currentImportedColumnWidth(col);
      if (native != null) {
        columnWidths[col] = columnWidthFromExcel(
          native,
          maximumDigitWidth: maximumDigitWidth,
        );
      }
    }
    _maximumDigitWidthPx = maximumDigitWidth;
  }

  /// Stored row heights in CSS pixels, keyed by 0-based row index.
  final Map<int, double> rowHeights;
  final Map<int, double> _importedAutomaticRowHeights = {};
  final Map<int, ({double pixels, String attribute})> _authoredRowHeights = {};

  /// Retains a native height cache separately from manually sized rows.
  void importRowHeight(
    int row,
    double pixels, {
    required bool automatic,
    String? authoredAttribute,
  }) {
    restoreRowHeight(row, (pixels: pixels, automatic: automatic));
    _authoredRowHeights.remove(row);
    _rememberAuthoredRowHeight(row, authoredAttribute);
  }

  /// The original XLSX height in points while its pixel projection remains in use.
  String? authoredRowHeightAttribute(int row) {
    final authored = _authoredRowHeights[row];
    return authored != null && authored.pixels == rowHeights[row]
        ? authored.attribute
        : null;
  }

  /// Captures authored dimensions for structural history, including original
  /// values that a later resize undo could restore.
  Map<int, String> captureAuthoredRowHeights() => {
    for (final entry in _authoredRowHeights.entries)
      entry.key: entry.value.attribute,
  };

  void _rememberAuthoredRowHeight(int row, String? attribute) {
    if (attribute == null) return;
    final points = double.tryParse(attribute);
    if (points != null && points.isFinite && points >= 0) {
      _authoredRowHeights[row] = (
        pixels: rowHeightFromExcel(points),
        attribute: attribute,
      );
    }
  }

  /// Whether the native automatic height is still in effect.
  bool hasImportedAutomaticRowHeight(int row) {
    final height = _importedAutomaticRowHeights[row];
    return height != null && height == rowHeights[row];
  }

  /// Captures the stored height and its sizing mode.
  SmlRowHeightSnapshot captureRowHeight(int row) =>
      (pixels: rowHeights[row], automatic: hasImportedAutomaticRowHeight(row));

  /// Restores a row height after undo or a canceled resize.
  void restoreRowHeight(int row, SmlRowHeightSnapshot snapshot) {
    final pixels = snapshot.pixels;
    if (pixels == null) {
      rowHeights.remove(row);
    } else {
      rowHeights[row] = pixels;
    }
    if (pixels != null && snapshot.automatic) {
      _importedAutomaticRowHeights[row] = pixels;
    } else {
      _importedAutomaticRowHeights.remove(row);
    }
  }

  /// Replaces the stored heights after a structural sheet edit is undone.
  void restoreRowHeights(
    Map<int, SmlRowHeightSnapshot> snapshots, {
    Map<int, String>? authoredAttributes,
  }) {
    rowHeights.clear();
    _importedAutomaticRowHeights.clear();
    snapshots.forEach(restoreRowHeight);
    if (authoredAttributes != null) {
      _authoredRowHeights.clear();
      authoredAttributes.forEach(_rememberAuthoredRowHeight);
    } else {
      _authoredRowHeights.removeWhere(
        (row, authored) => authored.pixels != rowHeights[row],
      );
    }
  }

  /// Merged cell rectangles (`mergeCells`).
  final List<SmlMerge> merges;

  /// validations API.
  final List<SmlDataValidation> validations;

  /// Rules that the preserved XLSX extension XML holds. Excel writes lists
  /// there that come from another sheet.
  final List<SmlDataValidation> importedExtendedValidations = [];

  /// All rules that input has to follow.
  Iterable<SmlDataValidation> get activeValidations sync* {
    yield* validations;
    yield* importedExtendedValidations;
  }

  /// Whether [validations] took over the rules of the extension XML, which must
  /// not be written again then.
  bool replacesExtendedValidations = false;

  /// Makes [rule] the only one in [range], or leaves it without any. Rules that
  /// reach beyond [range] stay in the rest of their cells. No rule object is
  /// changed, so a copy of the lists is enough to undo this.
  void setValidation(SmlRange range, SmlDataValidation? rule) {
    bool touches(SmlRange other) =>
        other.minCol <= range.maxCol &&
        other.maxCol >= range.minCol &&
        other.minRow <= range.maxRow &&
        other.maxRow >= range.minRow;
    if (importedExtendedValidations.any((rule) => touches(rule.range))) {
      // Excel reads these rules from either place.
      validations.addAll(importedExtendedValidations);
      importedExtendedValidations.clear();
      replacesExtendedValidations = true;
    }
    final kept = [
      for (final old in validations)
        if (!touches(old.range)) old else ..._outside(old, range),
      ?rule?.copyWith(range: range),
    ];
    validations
      ..clear()
      ..addAll(kept);
  }

  static Iterable<SmlDataValidation> _outside(
    SmlDataValidation rule,
    SmlRange hole,
  ) sync* {
    final old = rule.range;
    final top = math.max(old.minRow, hole.minRow);
    final bottom = math.min(old.maxRow, hole.maxRow);
    for (final (c0, r0, c1, r1) in [
      (old.minCol, old.minRow, old.maxCol, hole.minRow - 1),
      (old.minCol, top, hole.minCol - 1, bottom),
      (hole.maxCol + 1, top, old.maxCol, bottom),
      (old.minCol, hole.maxRow + 1, old.maxCol, old.maxRow),
    ]) {
      if (c0 > c1 || r0 > r1) continue;
      // Formulas are written for the first cell of the range.
      String moved(String formula) {
        if (rule.kind == SmlValidationKind.list && !rule.hasListFormula) {
          return formula;
        }
        final sign = formula.startsWith('=') ? '=' : '';
        return sign +
            FormulaRefShift.shift(
              formula.substring(sign.length),
              rows: r0 - old.minRow,
              columns: c0 - old.minCol,
            );
      }

      yield rule.copyWith(
        range: SmlRange(SmlCellRef(c0, r0), SmlCellRef(c1, r1)),
        formula1: moved(rule.formula1),
        formula2: moved(rule.formula2),
      );
    }
  }

  /// conditionalFormats API.
  final List<SmlConditionalRule> conditionalFormats;

  /// Renderable rules backed by the preserved XLSX extension XML.
  final List<SmlConditionalRule> importedExtendedConditionalFormats = [];

  /// Rules used together in worksheet painting and print.
  Iterable<SmlConditionalRule> get paintedConditionalFormats sync* {
    yield* importedExtendedConditionalFormats;
    yield* conditionalFormats;
  }

  /// autoFilter API.
  SmlAutoFilter? autoFilter;

  bool _importedFilterMode = false;
  SmlAutoFilter? _filterWithImportedMode;

  /// Remembers the XLSX worksheet's saved filter state alongside its filter.
  void rememberImportedFilterMode() {
    _importedFilterMode = true;
    _filterWithImportedMode = autoFilter;
  }

  /// The worksheet is still using its saved Excel filtering state.
  bool get retainsImportedFilterMode =>
      _importedFilterMode &&
      identical(_filterWithImportedMode, autoFilter) &&
      (autoFilter?.retainsNativeSettings ?? true);

  /// All filters of the sheet: [autoFilter] and those of further tables.
  List<SmlAutoFilter> get filters => [?autoFilter, ...importedTableFilters];

  /// The filter with [cell] in its header.
  SmlAutoFilter? filterAt(SmlCellRef cell) {
    // The grid asks this for each cell that it draws.
    bool heads(SmlAutoFilter filter) =>
        cell.row == filter.range.minRow &&
        cell.col >= filter.range.minCol &&
        cell.col <= filter.range.maxCol;
    if (autoFilter case final filter? when heads(filter)) return filter;
    for (final filter in importedTableFilters) {
      if (heads(filter)) return filter;
    }
    return null;
  }

  /// Whether the values that are not chosen in a filter hide [row]. Rows that
  /// a filter had hidden in its file are in [hiddenRows].
  bool isRowFiltered(int row) =>
      (autoFilter?.isRowHidden(this, row) ?? false) ||
      importedTableFilters.any((filter) => filter.isRowHidden(this, row));

  /// The filters of tables other than the one that [autoFilter] belongs to.
  final List<SmlAutoFilter> importedTableFilters = <SmlAutoFilter>[];

  /// The parts of the file with tables that [tables] has, or had.
  final Set<String> importedTableParts = {};

  /// printArea API.
  SmlRange? printArea;

  /// Rows repeated at the top of each printed page (`printTitles`).
  SmlRange? printTitleRows;

  /// Columns repeated at the leading edge of each printed page.
  SmlRange? printTitleCols;

  /// Optional sheet header/footer texts (`headerFooter`).
  SmlHeaderFooter? headerFooter;

  /// Optional worksheet print layout.
  SmlPageSetup? pageSetup;

  final Set<int> _importedRowPageBreaks = <int>{};
  final Set<int> _importedColumnPageBreaks = <int>{};

  /// Authored manual breaks before zero-based worksheet rows.
  Iterable<int> get importedRowPageBreaks => _importedRowPageBreaks;

  /// Authored manual breaks before zero-based worksheet columns.
  Iterable<int> get importedColumnPageBreaks => _importedColumnPageBreaks;

  /// Records a manual break from the source package for print pagination.
  /// The original rowBreaks and colBreaks elements remain in the package.
  void importManualPageBreak(int index, {required bool rows}) {
    final limit = rows ? excelRowCount : excelColumnCount;
    if (index <= 0 || index >= limit) return;
    (rows ? _importedRowPageBreaks : _importedColumnPageBreaks).add(index);
  }

  /// Moves the breaks before rows or columns to the place that [to] gives.
  void movePageBreaks(int Function(int index) to, {required bool rows}) {
    final breaks = rows ? _importedRowPageBreaks : _importedColumnPageBreaks;
    final moved = {
      for (final index in breaks)
        if (to(index) case final index when index > 0) index,
    };
    breaks
      ..clear()
      ..addAll(moved);
  }

  /// Restores breaks after undo.
  void restorePageBreaks({
    required Iterable<int> rows,
    required Iterable<int> columns,
  }) {
    _importedRowPageBreaks
      ..clear()
      ..addAll(rows);
    _importedColumnPageBreaks
      ..clear()
      ..addAll(columns);
  }

  /// protection API.
  SmlSheetProtection? protection;

  /// comments API.
  final List<SmlComment> comments;

  /// tables API.
  final List<SmlTable> tables;

  /// pivots API.
  final List<SmlPivotTable> pivots;

  /// sparklines API.
  final List<SmlSparkline> sparklines;

  /// row API.
  SmlRow row(int index) => rows.putIfAbsent(index, () => SmlRow(index));

  /// cell API.
  SmlCell cell(SmlCellRef ref) {
    final line = row(ref.row);
    final old = line.cells[ref.col];
    if (old != null) return old;
    final made = line.cell(ref.col);
    final styles = nativeStyles;
    if (styles == null) return made;
    // A file has the format of a whole row or column once, not in its cells.
    final style =
        (line.nativeLayout?.customFormat ?? false
            ? line.nativeLayout?.styleIndex
            : null) ??
        int.tryParse(columnProperties[ref.col]?['style'] ?? '');
    if (style != null && style > 0) {
      made.applyNativeStyle(styles, style, explicit: true);
    }
    return made;
  }

  /// The formats that rows and columns of an imported file refer to.
  SmlStyleSheet? nativeStyles;

  /// cellA1 API.
  SmlCell cellA1(String a1) => cell(SmlCellRef.parse(a1));

  /// Existing cell, or null when the address has never been materialized.
  SmlCell? cellOrNull(SmlCellRef ref) => rows[ref.row]?.cells[ref.col];

  /// allCells API.
  Iterable<SmlCell> get allCells sync* {
    for (final SmlRow row in rows.values) {
      yield* row.cells.values;
    }
  }

  /// mergeAt API.
  SmlMerge? mergeAt(int col, int row) {
    for (final SmlMerge merge in merges) {
      if (merge.contains(col, row)) {
        return merge;
      }
    }
    return null;
  }

  /// mergeAtRef API.
  SmlMerge? mergeAtRef(SmlCellRef ref) => mergeAt(ref.col, ref.row);

  /// True when [col]/[row] sits inside a merge but is not the origin.
  bool isCovered(int col, int row) {
    final SmlMerge? merge = mergeAt(col, row);
    return merge != null && merge.isCovered(col, row);
  }

  /// A rectangle of at least two cells can be merged.
  bool canMerge(SmlRange range) => !range.isSingleCell;

  /// True when [range] overlaps any merge (Excel Unmerge).
  bool canUnmerge(SmlRange range) {
    final SmlMerge probe = SmlMerge(
      c0: range.minCol,
      r0: range.minRow,
      c1: range.maxCol,
      r1: range.maxRow,
    );
    for (final SmlMerge merge in merges) {
      if (merge.overlaps(probe)) {
        return true;
      }
    }
    return false;
  }

  /// Excel Merge & Center: join [range] and center the origin.
  ///
  /// Keeps the top-left value. Other cells in the rectangle are cleared.
  /// Overlapping merges are removed first.
  void mergeAndCenter(SmlRange range) {
    if (!canMerge(range)) {
      return;
    }
    unmerge(range);
    final SmlMerge merge = SmlMerge(
      c0: range.minCol,
      r0: range.minRow,
      c1: range.maxCol,
      r1: range.maxRow,
    );
    final SmlCell origin = cell(merge.origin);
    if (!origin.hasContent) {
      for (final SmlCellRef ref in range.cells) {
        if (ref.col == merge.c0 && ref.row == merge.r0) {
          continue;
        }
        final SmlCell other = cell(ref);
        if (!other.hasContent) {
          continue;
        }
        origin
          ..type = other.type
          ..value = other.value
          ..formula = other.formula;
        break;
      }
    }
    for (final SmlCellRef ref in range.cells) {
      if (ref.col == merge.c0 && ref.row == merge.r0) {
        continue;
      }
      final SmlCell other = cell(ref);
      other
        ..value = null
        ..formula = null
        ..type = SmlCellType.string
        ..horizontalAlign = SmlHAlign.general;
    }
    origin.horizontalAlign = SmlHAlign.center;
    merges.add(merge);
  }

  /// Removes every merge that overlaps [range].
  void unmerge(SmlRange range) {
    final SmlMerge probe = SmlMerge(
      c0: range.minCol,
      r0: range.minRow,
      c1: range.maxCol,
      r1: range.maxRow,
    );
    merges.removeWhere((SmlMerge merge) => merge.overlaps(probe));
  }

  /// Merge & Center when the selection is not already that merge; otherwise unmerge.
  void toggleMergeAndCenter(SmlRange range) {
    if (range.isSingleCell) {
      final SmlMerge? one = mergeAt(range.minCol, range.minRow);
      if (one != null) {
        unmerge(SmlRange(one.origin, SmlCellRef(one.c1, one.r1)));
      }
      return;
    }
    if (merges.length == 1 && merges.first.equalsRange(range)) {
      unmerge(range);
      return;
    }
    mergeAndCenter(range);
  }

  /// Converts stored `col/@width` to integral pixels using ISO 29500-1
  /// 18.3.1.13. The stored width already includes the five padding pixels;
  /// adding padding again, or scaling the UI's 8.43 character default, is wrong.
  static double columnWidthFromExcel(
    double excelWidth, {
    int maximumDigitWidth = defaultMaximumDigitWidthPx,
  }) {
    if (maximumDigitWidth <= 0) {
      throw ArgumentError.value(maximumDigitWidth, 'maximumDigitWidth');
    }
    return (((256 * excelWidth + (128 / maximumDigitWidth).floor()) / 256) *
            maximumDigitWidth)
        .floorToDouble();
  }

  /// Quantizes a requested pixel width to the stored 1/256-character units.
  /// The result maps back to the nearest integral pixel under the ISO formula.
  static double columnWidthToExcel(
    double px, {
    int maximumDigitWidth = defaultMaximumDigitWidthPx,
  }) {
    if (maximumDigitWidth <= 0) {
      throw ArgumentError.value(maximumDigitWidth, 'maximumDigitWidth');
    }
    final pixelWidth = px.round();
    final scaled = pixelWidth * 256 / maximumDigitWidth;
    final lower = (scaled - (128 / maximumDigitWidth).floor()).ceil();
    final preferred = scaled.floor();
    return (preferred < lower ? lower : preferred) / 256;
  }

  /// Records both the imported character width and its rendered pixel width.
  void importColumnWidth(int col, double excelWidth) {
    columnWidths[col] = columnWidthFromExcel(
      excelWidth,
      maximumDigitWidth: maximumDigitWidthPx,
    );
    _importedColumnWidths[col] = excelWidth;
  }

  /// Retains untouched import precision and converts edited pixel widths.
  double exportColumnWidth(int col) {
    final px = columnWidths[col] ?? effectiveDefaultColumnWidthPx;
    final imported = _currentImportedColumnWidth(col);
    if (imported != null) return imported;
    return columnWidthToExcel(px, maximumDigitWidth: maximumDigitWidthPx);
  }

  /// Column formatting to export, marking explicit width edits as custom.
  Map<String, String> exportColumnProperties(int col) {
    final properties = Map<String, String>.from(
      columnProperties[col] ?? const <String, String>{},
    );
    final width = columnWidths[col];
    final original = _currentImportedColumnWidth(col);
    if (width != null && original == null) {
      properties['customWidth'] = '1';
    }
    return properties;
  }

  /// rowHeightFromExcel API.
  static double rowHeightFromExcel(double points) => points * 96 / 72;

  /// rowHeightToExcel API.
  static double rowHeightToExcel(double px) => px * 72 / 96;

  /// Resolved width at the current or supplied Normal font metric.
  /// Explicit pixel edits retain their size in either projection.
  double columnWidth(int col, {int? projectedDigitWidthPx}) {
    final pixels = columnWidths[col];
    if (projectedDigitWidthPx == null ||
        projectedDigitWidthPx == maximumDigitWidthPx) {
      return pixels ?? effectiveDefaultColumnWidthPx;
    }
    if (pixels == null) {
      return _defaultColumnWidthForMetric(projectedDigitWidthPx);
    }
    final native = unchangedNativeColumnWidth(col);
    if (native == null) return pixels;
    return columnWidthFromExcel(
      native,
      maximumDigitWidth: projectedDigitWidthPx,
    );
  }

  /// Original Excel character width for an untouched column, including the
  /// authored default where there is no explicit width.
  double? unchangedNativeColumnWidth(int col) {
    if (!columnWidths.containsKey(col)) return _nativeDefaultColumnWidth;
    final native = _importedColumnWidths[col];
    return native != null &&
            columnWidths[col] ==
                columnWidthFromExcel(
                  native,
                  maximumDigitWidth: maximumDigitWidthPx,
                )
        ? native
        : null;
  }

  /// Hidden row indices. Empty hidden rows remain part of the authored sheet.
  final Set<int> hiddenRows;

  /// Whether a row is hidden by the sheet, independently of filters.
  bool isRowHidden(int row) => hiddenRows.contains(row);

  /// Authored row outline levels, keyed by zero-based row.
  final Map<int, int> rowOutlineLevels;

  /// rowHeightAt API.
  double rowHeightAt(int row) {
    if (hiddenRows.contains(row)) return 0;
    if (isRowFiltered(row)) {
      return 0;
    }
    final authored = rowHeights[row];
    if (authored != null) return authored;
    var height = effectiveDefaultRowHeightPx;
    final cells = rows[row]?.cells.values;
    if (cells == null) return height;
    for (final cell in cells) {
      final value = cell.value;
      if (value is! String || !value.contains('\n')) continue;
      final lines = '\n'.allMatches(value).length + 1;
      final needed = (lines * cell.fontSize * 4 / 3 + 4).clamp(
        0.0,
        maxRowHeightPx,
      );
      if (needed > height) height = needed;
    }
    return height;
  }

  /// setColumnWidth API.
  void setColumnWidth(int col, double px) {
    if (col < 0 || col >= excelColumnCount) {
      return;
    }
    final double v = px.clamp(minColumnWidthPx, maxColumnWidthPx);
    _importedColumnWidths.remove(col);
    if ((v - effectiveDefaultColumnWidthPx).abs() < 0.5) {
      columnWidths.remove(col);
      columnProperties[col]?.remove('customWidth');
    } else {
      columnWidths[col] = v;
    }
  }

  /// setRowHeight API.
  void setRowHeight(int row, double px) {
    if (row < 0 || row >= excelRowCount) {
      return;
    }
    _importedAutomaticRowHeights.remove(row);
    // Keep the original attribute available for resize undo. The exporter
    // uses it only when the stored height matches the original projection.
    final double v = px.clamp(minRowHeightPx, maxRowHeightPx);
    if ((v - effectiveDefaultRowHeightPx).abs() < 0.5) {
      rowHeights.remove(row);
    } else {
      rowHeights[row] = v;
    }
  }

  /// Content X of the left edge of [col] (or the right edge when
  /// [col] == [excelColumnCount]), in unscaled pixels.
  double columnLeft(int col) {
    final int c = col < 0
        ? 0
        : (col > excelColumnCount ? excelColumnCount : col);
    final defaultWidth = effectiveDefaultColumnWidthPx;
    var x = c * defaultWidth;
    for (final MapEntry<int, double> e in columnWidths.entries) {
      if (e.key >= 0 && e.key < c && !isColumnHidden(e.key)) {
        x += e.value - defaultWidth;
      }
    }
    for (final hidden in columnProperties.keys) {
      if (hidden >= 0 && hidden < c && isColumnHidden(hidden)) {
        x -= defaultWidth;
      }
    }
    return x;
  }

  /// Where all columns begin. Hidden ones take no room.
  SmlAxisOffsets columnOffsets() => SmlAxisOffsets(
    {
      ...columnWidths,
      for (final col in columnProperties.keys)
        if (isColumnHidden(col)) col: 0,
    },
    effectiveDefaultColumnWidthPx,
    excelColumnCount,
  );

  /// Hides columns or shows them again.
  void setColumnHidden(int col, {required bool hidden}) {
    if (hidden) {
      (columnProperties[col] ??= <String, String>{})['hidden'] = '1';
    } else if (columnProperties[col] case final properties?) {
      properties.remove('hidden');
      if (properties.isEmpty) columnProperties.remove(col);
    }
  }

  /// Content Y of the top edge of [row] (or the bottom edge when
  /// [row] == [excelRowCount]), in unscaled pixels.
  double rowTop(int row) {
    return rowOffsets().offset(row);
  }

  /// Where all rows begin. Hidden and filtered rows take no room, and those
  /// with several lines take what [rowHeightAt] gives them.
  SmlAxisOffsets rowOffsets() {
    final heights = {...rowHeights};
    for (final entry in rows.entries) {
      if (heights.containsKey(entry.key)) continue;
      for (final cell in entry.value.cells.values) {
        final value = cell.value;
        if (value is String && value.contains('\n')) {
          heights[entry.key] = rowHeightAt(entry.key);
          break;
        }
      }
    }
    for (final row in hiddenRows) {
      heights[row] = 0;
    }
    for (final filter in filters) {
      if (!filter.enabled) continue;
      for (
        var row = filter.range.minRow + 1;
        row <= filter.range.maxRow;
        row++
      ) {
        if (filter.isRowHidden(this, row)) heights[row] = 0;
      }
    }
    return SmlAxisOffsets(heights, effectiveDefaultRowHeightPx, excelRowCount);
  }

  /// The column at [x]. A hidden one is never there.
  int columnAt(double x) => columnOffsets().indexAt(x);

  /// hasContentAt API.
  bool hasContentAt(SmlCellRef ref) {
    final SmlRow? row = rows[ref.row];
    if (row == null) {
      return false;
    }
    final SmlCell? cell = row.cells[ref.col];
    return cell != null && cell.hasContent;
  }

  /// Bottom-right content cell, or A1 when the sheet is empty.
  SmlCellRef usedExtent() {
    var maxC = 0;
    var maxR = 0;
    var any = false;
    for (final SmlCell cell in allCells) {
      if (!cell.hasContent) {
        continue;
      }
      any = true;
      if (cell.ref.col > maxC) {
        maxC = cell.ref.col;
      }
      if (cell.ref.row > maxR) {
        maxR = cell.ref.row;
      }
    }
    for (final SmlMerge merge in merges) {
      any = true;
      if (merge.c1 > maxC) {
        maxC = merge.c1;
      }
      if (merge.r1 > maxR) {
        maxR = merge.r1;
      }
    }
    return any ? SmlCellRef(maxC, maxR) : const SmlCellRef(0, 0);
  }

  /// firstContentColOnRow API.
  int? firstContentColOnRow(int row) {
    final SmlRow? data = rows[row];
    if (data == null) {
      return null;
    }
    int? minC;
    for (final SmlCell cell in data.cells.values) {
      if (!cell.hasContent) {
        continue;
      }
      if (minC == null || cell.ref.col < minC) {
        minC = cell.ref.col;
      }
    }
    return minC;
  }

  /// lastContentColOnRow API.
  int? lastContentColOnRow(int row) {
    final SmlRow? data = rows[row];
    if (data == null) {
      return null;
    }
    int? maxC;
    for (final SmlCell cell in data.cells.values) {
      if (!cell.hasContent) {
        continue;
      }
      if (maxC == null || cell.ref.col > maxC) {
        maxC = cell.ref.col;
      }
    }
    return maxC;
  }

  /// firstContentRowOnCol API.
  int? firstContentRowOnCol(int col) {
    int? minR;
    for (final SmlRow row in rows.values) {
      final SmlCell? cell = row.cells[col];
      if (cell == null || !cell.hasContent) {
        continue;
      }
      if (minR == null || row.index < minR) {
        minR = row.index;
      }
    }
    return minR;
  }

  /// lastContentRowOnCol API.
  int? lastContentRowOnCol(int col) {
    int? maxR;
    for (final SmlRow row in rows.values) {
      final SmlCell? cell = row.cells[col];
      if (cell == null || !cell.hasContent) {
        continue;
      }
      if (maxR == null || row.index > maxR) {
        maxR = row.index;
      }
    }
    return maxR;
  }

  /// Last cell in [dc]/[dr] that has the same filled or empty state as [from].
  ///
  /// Horizontal moves look only at [from]'s row; vertical moves look only at
  /// [from]'s column. Filled cells on other rows or columns are ignored.
  /// Already at the edge of a run, the opposite run is skipped so the caret
  /// lands on the last cell of the next same-occupancy block, or stays put.
  SmlCellRef sameOccupancy(SmlCellRef from, int dc, int dr) {
    final int stepC = dc == 0 ? 0 : (dc > 0 ? 1 : -1);
    final int stepR = dr == 0 ? 0 : (dr > 0 ? 1 : -1);
    if (stepC == 0 && stepR == 0) {
      return from;
    }
    if (stepC != 0) {
      return _sameOnLine(
        start: from.col,
        step: stepC,
        maxIndex: excelColumnCount - 1,
        firstContent: firstContentColOnRow(from.row),
        lastContent: lastContentColOnRow(from.row),
        filledAt: (int col) => hasContentAt(SmlCellRef(col, from.row)),
        makeRef: (int col) => SmlCellRef(col, from.row),
      );
    }
    return _sameOnLine(
      start: from.row,
      step: stepR,
      maxIndex: excelRowCount - 1,
      firstContent: firstContentRowOnCol(from.col),
      lastContent: lastContentRowOnCol(from.col),
      filledAt: (int row) => hasContentAt(SmlCellRef(from.col, row)),
      makeRef: (int row) => SmlCellRef(from.col, row),
    );
  }

  SmlCellRef _sameOnLine({
    required int start,
    required int step,
    required int maxIndex,
    required int? firstContent,
    required int? lastContent,
    required bool Function(int index) filledAt,
    required SmlCellRef Function(int index) makeRef,
  }) {
    if (firstContent == null || lastContent == null) {
      return makeRef(start);
    }
    final bool startFilled = filledAt(start);
    bool inScan(int index) {
      if (index < 0 || index > maxIndex) {
        return false;
      }
      if (startFilled) {
        return index >= firstContent && index <= lastContent;
      }
      return index <= lastContent;
    }

    var index = start + step;
    if (!inScan(index)) {
      return makeRef(start);
    }
    if (filledAt(index) == startFilled) {
      while (inScan(index + step) && filledAt(index + step) == startFilled) {
        index += step;
      }
      return makeRef(index);
    }
    while (inScan(index + step) && filledAt(index) != startFilled) {
      index += step;
    }
    if (filledAt(index) != startFilled) {
      return makeRef(start);
    }
    while (inScan(index + step) && filledAt(index + step) == startFilled) {
      index += step;
    }
    return makeRef(index);
  }

  /// rowAt API.
  int rowAt(double y) => rowOffsets().indexAt(y);

  /// Inserts [count] empty rows starting at [index], shifting existing cells down.
  void insertRows(int index, [int count = 1]) {
    if (count <= 0 || index < 0) {
      return;
    }
    final Map<int, SmlRow> next = <int, SmlRow>{};
    for (final MapEntry<int, SmlRow> e in rows.entries) {
      if (e.key >= index) {
        next[e.key + count] = _moveRow(e.value, e.key + count);
      } else {
        next[e.key] = e.value;
      }
    }
    rows
      ..clear()
      ..addAll(next);
    _shiftKeyedMap(rowHeights, index, count, remove: false);
    _shiftKeyedMap(_importedAutomaticRowHeights, index, count, remove: false);
    _shiftKeyedMap(_authoredRowHeights, index, count, remove: false);
    _shiftMerges(row: true, index: index, count: count, remove: false);
  }

  /// Inserts [count] empty columns starting at [index], shifting existing cells right.
  void insertCols(int index, [int count = 1]) {
    if (count <= 0 || index < 0) {
      return;
    }
    for (final SmlRow row in rows.values) {
      _shiftRowCells(row, index, count, remove: false);
    }
    _shiftKeyedMap(columnWidths, index, count, remove: false);
    _shiftKeyedMap(_importedColumnWidths, index, count, remove: false);
    _shiftKeyedMap(columnProperties, index, count, remove: false);
    _shiftMerges(row: false, index: index, count: count, remove: false);
  }

  /// Deletes [count] rows starting at [index], shifting remaining cells up.
  void deleteRows(int index, [int count = 1]) {
    if (count <= 0 || index < 0) {
      return;
    }
    final int last = index + count;
    final Map<int, SmlRow> next = <int, SmlRow>{};
    for (final MapEntry<int, SmlRow> e in rows.entries) {
      if (e.key >= index && e.key < last) {
        continue;
      }
      if (e.key >= last) {
        next[e.key - count] = _moveRow(e.value, e.key - count);
      } else {
        next[e.key] = e.value;
      }
    }
    rows
      ..clear()
      ..addAll(next);
    _shiftKeyedMap(rowHeights, index, count, remove: true);
    _shiftKeyedMap(_importedAutomaticRowHeights, index, count, remove: true);
    _shiftKeyedMap(_authoredRowHeights, index, count, remove: true);
    _shiftMerges(row: true, index: index, count: count, remove: true);
  }

  /// Deletes [count] columns starting at [index], shifting remaining cells left.
  void deleteCols(int index, [int count = 1]) {
    if (count <= 0 || index < 0) {
      return;
    }
    for (final SmlRow row in rows.values) {
      _shiftRowCells(row, index, -count, remove: true);
    }
    _shiftKeyedMap(columnWidths, index, count, remove: true);
    _shiftKeyedMap(_importedColumnWidths, index, count, remove: true);
    _shiftKeyedMap(columnProperties, index, count, remove: true);
    _shiftMerges(row: false, index: index, count: count, remove: true);
  }

  static SmlRow _moveRow(SmlRow source, int newIndex) {
    final SmlRow moved = SmlRow(
      newIndex,
      nativeLayout: source.nativeLayout,
      nativeBaselineDescentPx: source.nativeBaselineDescentPx,
    );
    for (final MapEntry<int, SmlCell> e in source.cells.entries) {
      e.value.ref = SmlCellRef(e.key, newIndex);
      moved.cells[e.key] = e.value;
    }
    return moved;
  }

  static void _shiftRowCells(
    SmlRow row,
    int index,
    int delta, {
    required bool remove,
  }) {
    final int removedLast = remove ? index - delta : -1;
    final Map<int, SmlCell> next = <int, SmlCell>{};
    for (final MapEntry<int, SmlCell> e in row.cells.entries) {
      if (remove && e.key >= index && e.key < removedLast) {
        continue;
      }
      if (e.key >= index) {
        final int col = e.key + delta;
        e.value.ref = SmlCellRef(col, row.index);
        next[col] = e.value;
      } else {
        next[e.key] = e.value;
      }
    }
    row.cells
      ..clear()
      ..addAll(next);
  }

  static void _shiftKeyedMap<T>(
    Map<int, T> map,
    int index,
    int count, {
    required bool remove,
  }) {
    final int last = index + count;
    final Map<int, T> next = <int, T>{};
    for (final MapEntry<int, T> e in map.entries) {
      if (remove && e.key >= index && e.key < last) {
        continue;
      }
      if (e.key >= (remove ? last : index)) {
        next[e.key + (remove ? -count : count)] = e.value;
      } else {
        next[e.key] = e.value;
      }
    }
    map
      ..clear()
      ..addAll(next);
  }

  void _shiftMerges({
    required bool row,
    required int index,
    required int count,
    required bool remove,
  }) {
    final int last = index + count;
    final List<SmlMerge> next = <SmlMerge>[];
    for (final SmlMerge merge in merges) {
      var a = row ? merge.r0 : merge.c0;
      var b = row ? merge.r1 : merge.c1;
      if (remove && b >= index && a < last) {
        if (a >= index && b < last) {
          continue;
        }
        if (a < index) {
          b = index - 1;
        } else {
          a = last;
        }
      }
      if (a >= (remove ? last : index)) {
        final int delta = remove ? -count : count;
        a += delta;
        b += delta;
      } else if (!remove && a < index && b >= index) {
        b += count;
      } else if (remove && a < index && b >= last) {
        b -= count;
      }
      if (a > b) {
        continue;
      }
      if (row) {
        next.add(SmlMerge(c0: merge.c0, r0: a, c1: merge.c1, r1: b));
      } else {
        next.add(SmlMerge(c0: a, r0: merge.r0, c1: b, r1: merge.r1));
      }
    }
    merges
      ..clear()
      ..addAll(next);
  }
}

/// Class SmlWorkbook.
class SmlWorkbook {
  /// SmlWorkbook API.
  SmlWorkbook({
    List<SmlWorksheet>? sheets,
    List<String>? sharedStrings,
    List<SmlNamedRange>? namedRanges,
    List<SmlFormulaName>? formulaNames,
    OfficeDocumentProperties? properties,
    this.uses1904Dates = false,
    this.formulaLocale,
    this.package,
    this.styles,
  }) : sheets =
           sheets ?? <SmlWorksheet>[SmlWorksheet(name: 'Sheet1', sheetId: 1)],
       sharedStrings = sharedStrings ?? <String>[],
       namedRanges = namedRanges ?? <SmlNamedRange>[],
       formulaNames = formulaNames ?? <SmlFormulaName>[],
       properties = properties ?? OfficeDocumentProperties();

  /// sheets API.
  List<SmlWorksheet> sheets;

  /// The active worksheet index saved in the primary XLSX workbook view.
  int? importedActiveSheetIndex;

  /// sharedStrings API.
  List<String> sharedStrings;

  /// namedRanges API.
  final List<SmlNamedRange> namedRanges;

  /// Native scalar and unsupported definitions, including worksheet scopes.
  final List<SmlFormulaName> formulaNames;

  Iterable<SmlDefinedName> get definedNames sync* {
    yield* namedRanges;
    yield* formulaNames;
  }

  /// properties API.
  OfficeDocumentProperties properties;

  /// Whether Excel serial zero denotes January 1, 1904.
  bool uses1904Dates;

  /// Whether the file does not allow to add, delete, rename, move, hide or show
  /// sheets.
  bool locksStructure = false;

  /// The value of [cell] as text in its number format, as files have it.
  String shownText(SmlCell cell) =>
      styles?.format(
        cell.value,
        cell.styleIndex,
        uses1904Dates: uses1904Dates,
      ) ??
      cell.asString;

  /// Runtime calculation locale. Workbook files do not store this choice.
  String? formulaLocale;

  /// package API.
  OpcPackage? package;

  bool _packageIsNew = false;

  /// The package of this workbook, or an empty one for its first parts.
  OpcPackage ensurePackage() {
    _packageIsNew = _packageIsNew || package == null;
    return package ??= OpcPackage.create(OpcPackageKind.sheet);
  }

  /// Whether [package] has never held the sheets of this workbook. Reading
  /// this says that they are being written now.
  bool takeNewPackage() {
    final isNew = package == null || _packageIsNew;
    _packageIsNew = false;
    return isNew;
  }

  /// The other files whose cells formulas use, in the order of their numbers.
  final externalBooks = <SmlExternalBook>[];

  /// Stored external workbook values keyed by link index, lowercase sheet
  /// name, and canonical A1 cell address. The entries come from this package.
  final externalCellValues = <(int, String, String), Object>{};

  /// Native names may contain expressions, scopes and print references that
  /// the compact named-range projection cannot represent independently.
  String? sourceDefinedNameState;

  /// Snapshot used to retain the native name collection without losing names
  /// outside the editable A1-range projection.
  String definedNameState({
    String? from,
    String? to,
    String Function(String)? rewriteFormula,
  }) {
    String sheetName(String value) =>
        from != null && value.toLowerCase() == from.toLowerCase() ? to! : value;
    String? range(SmlRange? value) =>
        value == null ? null : '${value.start.a1}:${value.end.a1}';
    return jsonEncode([
      [
        for (final name in namedRanges)
          [
            name.name,
            name.localSheetId,
            sheetName(name.sheetName),
            range(name.range),
            name.attributes,
          ],
      ],
      [
        for (final name in formulaNames)
          [
            name.name,
            name.localSheetId,
            rewriteFormula?.call(name.formula) ?? name.formula,
            name.attributes,
          ],
      ],
      [
        for (final sheet in sheets)
          [
            sheetName(sheet.name),
            range(sheet.printTitleRows),
            range(sheet.printTitleCols),
            range(sheet.printArea),
            range(sheet.autoFilter?.range),
          ],
      ],
    ]);
  }

  /// styles API.
  SmlStyleSheet? styles;

  /// Last successfully measured font, or null while using fallback metrics.
  SmlColumnMetrics? get columnMetrics => _columnMetrics;
  SmlColumnMetrics? _columnMetrics;

  /// Gives newly added sheets the already resolved workbook font before export.
  void applyResolvedColumnMetrics() {
    final metrics = _columnMetrics;
    if (metrics == null) return;
    for (final sheet in sheets) {
      sheet.applyColumnMetrics(metrics.maximumDigitWidthPx);
    }
  }

  /// Resolves the native Normal style without asking the pure engine to locate
  /// platform fonts. Null results leave the current metric and geometry intact.
  bool resolveColumnMetrics(SmlColumnMetricsResolver resolver) {
    final font = styles?.normalFont;
    if (font == null) return false;
    final measured = resolver(font);
    if (measured == null) return false;
    if (measured.maximumDigitWidthPx <= 0 ||
        measured.resolvedFontFamily.trim().isEmpty) {
      throw ArgumentError.value(measured, 'columnMetrics');
    }
    _columnMetrics = measured;
    applyResolvedColumnMetrics();
    return true;
  }

  /// firstSheet API.
  SmlWorksheet get firstSheet => sheets.first;

  /// namedRange API.
  SmlNamedRange? namedRange(String name, {SmlWorksheet? onSheet}) =>
      switch (definedName(name, onSheet: onSheet)) {
        final SmlNamedRange range => range,
        _ => null,
      };

  /// Locals shadow globals, even when the local definition cannot be evaluated.
  /// Explicit worksheet qualification uses [localOnly] and never guesses a
  /// global fallback. Ambiguous native names are retained but not calculated.
  SmlDefinedName? definedName(
    String name, {
    SmlWorksheet? onSheet,
    bool localOnly = false,
  }) {
    final key = name.toUpperCase();
    SmlDefinedName? find(int? scope) {
      SmlDefinedName? result;
      for (final candidate in definedNames) {
        if (candidate.name.toUpperCase() == key &&
            candidate.localSheetId == scope) {
          if (result != null) {
            throw UnsupportedError('Ambiguous defined name $name');
          }
          result = candidate;
        }
      }
      return result;
    }

    if (onSheet != null) {
      final index = sheets.indexOf(onSheet);
      if (index < 0) throw ArgumentError.value(onSheet, 'onSheet');
      final local = find(index);
      if (local != null) return local;
    }
    return localOnly ? null : find(null);
  }

  /// sheetByName API.
  SmlWorksheet? sheetByName(String name) {
    final key = name.toLowerCase();
    for (final SmlWorksheet s in sheets) {
      if (s.name.toLowerCase() == key) {
        return s;
      }
    }
    return null;
  }
}
