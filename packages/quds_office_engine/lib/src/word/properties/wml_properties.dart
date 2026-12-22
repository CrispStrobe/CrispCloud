// WordprocessingML paragraph / run / table properties.
// Measurements are stored in points (1 twip = 1/20 pt, w:sz is half-points).

import 'dart:collection';

typedef WmlTableRegionBorders =
    Map<String, Map<String, ({String style, String? color, double? width})>>;

/// Enum WmlJustification.
enum WmlJustification {
  left,
  right,
  center,
  justify,
  distributed;

  /// Accepts the Dart name or the OOXML `w:jc` value (`both`, `start`,
  /// `end`).
  static WmlJustification parse(String value) => switch (value) {
    'both' => justify,
    'start' => left,
    'end' => right,
    _ => values.byName(value),
  };
}

/// Enum WmlUnderline.
enum WmlUnderline {
  none('none'),
  single('single'),
  double('double'),
  dotted('dotted'),
  wavy('wave'),
  words('words'),
  thick('thick'),
  dottedHeavy('dottedHeavy'),
  dash('dash'),
  dashedHeavy('dashedHeavy'),
  dashLong('dashLong'),
  dashLongHeavy('dashLongHeavy'),
  dotDash('dotDash'),
  dashDotHeavy('dashDotHeavy'),
  dotDotDash('dotDotDash'),
  dashDotDotHeavy('dashDotDotHeavy'),
  wavyHeavy('wavyHeavy'),
  wavyDouble('wavyDouble');

  const WmlUnderline(this.xmlValue);

  /// The `w:u/@w:val` value (ST_Underline).
  final String xmlValue;

  /// Reads `w:u/@w:val`; a missing or unknown value is a single underline.
  static WmlUnderline fromXml(String? value) {
    for (final WmlUnderline u in values) {
      if (u.xmlValue == value) return u;
    }
    return single;
  }

  /// Accepts the Dart name or the OOXML value (`wavy` or `wave`).
  static WmlUnderline parse(String value) {
    for (final WmlUnderline u in values) {
      if (u.name == value || u.xmlValue == value) return u;
    }
    throw ArgumentError.value(value, 'underline', 'Unknown underline style');
  }

  /// Drawn with a thicker stroke.
  bool get isHeavy => switch (this) {
    thick ||
    dottedHeavy ||
    dashedHeavy ||
    dashLongHeavy ||
    dashDotHeavy ||
    dashDotDotHeavy ||
    wavyHeavy => true,
    _ => false,
  };

  /// Dash pattern in multiples of the stroke width; empty for solid,
  /// double and wavy strokes.
  List<num> get dashPattern => switch (this) {
    dotted || dottedHeavy => const <num>[1, 1],
    dash || dashedHeavy => const <num>[4, 2],
    dashLong || dashLongHeavy => const <num>[8, 3],
    dotDash || dashDotHeavy => const <num>[4, 2, 1, 2],
    dotDotDash || dashDotDotHeavy => const <num>[4, 2, 1, 2, 1, 2],
    _ => const <num>[],
  };

  /// Painted as a wave.
  bool get isWavy => this == wavy || this == wavyHeavy || this == wavyDouble;
}

/// Enum WmlLineSpacingRule.
enum WmlLineSpacingRule { auto, exact, atLeast }

/// Enum WmlVertAlign.
enum WmlVertAlign { baseline, superscript, subscript }

/// Word-like script metrics: about two-thirds size, raised or lowered.
extension WmlVertAlignMetrics on WmlVertAlign {
  /// fontScale API.
  double get fontScale => switch (this) {
    WmlVertAlign.baseline => 1,
    WmlVertAlign.superscript || WmlVertAlign.subscript => 0.65,
  };

  /// baselineShift API.
  double baselineShift(double baseFontSize) => switch (this) {
    WmlVertAlign.superscript => -baseFontSize * 0.35,
    WmlVertAlign.subscript => baseFontSize * 0.14,
    WmlVertAlign.baseline => 0,
  };

  /// paintTop API.
  double paintTop({
    required double lineY,
    required double lineHeight,
    required double fontSize,
  }) => switch (this) {
    WmlVertAlign.baseline => lineY,
    WmlVertAlign.superscript => lineY,
    WmlVertAlign.subscript =>
      lineY + (lineHeight - fontSize).clamp(0, lineHeight),
  };
}

/// Enum WmlTabAlignment.
enum WmlTabAlignment { left, center, right, decimal }

/// Enum WmlTabLeader.
enum WmlTabLeader { none, dot, hyphen, underscore }

/// Enum WmlVMerge.
enum WmlVMerge { none, restart, cont }

/// Enum WmlBreakType.
enum WmlBreakType { page, column, textWrapping }

/// Enum WmlFrameAnchor.
enum WmlFrameAnchor { page, margin }

/// Enum WmlFrameWrap.
enum WmlFrameWrap { none, square, topBottom }

/// Class WmlPageSize.
class WmlPageSize {
  /// WmlPageSize API.
  const WmlPageSize({this.width = 595.28, this.height = 841.89});

  /// a4 API.
  factory WmlPageSize.a4() => const WmlPageSize();

  /// letter API.
  factory WmlPageSize.letter() => const WmlPageSize(width: 612, height: 792);

  /// legal API.
  factory WmlPageSize.legal() => const WmlPageSize(width: 612, height: 1008);

  /// a3 API.
  factory WmlPageSize.a3() => const WmlPageSize(width: 841.89, height: 1190.55);

  /// width API.
  final double width;

  /// height API.
  final double height;

  /// isLandscape API.
  bool get isLandscape => width > height + 0.5;

  /// portrait API.
  WmlPageSize get portrait =>
      isLandscape ? WmlPageSize(width: height, height: width) : this;

  /// landscape API.
  WmlPageSize get landscape =>
      isLandscape ? this : WmlPageSize(width: height, height: width);

  /// matches API.
  bool matches(WmlPageSize other) =>
      (width - other.width).abs() < 1 && (height - other.height).abs() < 1;

  /// copyWith API.
  WmlPageSize copyWith({double? width, double? height}) =>
      WmlPageSize(width: width ?? this.width, height: height ?? this.height);
}

/// Class WmlPageMargins.
class WmlPageMargins {
  /// WmlPageMargins API.
  const WmlPageMargins({
    this.top = 72,
    this.bottom = 72,
    this.left = 72,
    this.right = 72,
    this.header = 36,
    this.footer = 36,
  });

  /// Word Normal: 1" on every side.
  static const WmlPageMargins normal = WmlPageMargins();

  /// Word Narrow: 0.5" on every side.
  static const WmlPageMargins narrow = WmlPageMargins(
    top: 36,
    bottom: 36,
    left: 36,
    right: 36,
  );

  /// Word Moderate: 1" top/bottom, 0.75" left/right.
  static const WmlPageMargins moderate = WmlPageMargins(
    top: 72,
    bottom: 72,
    left: 54,
    right: 54,
  );

  /// Word Wide: 1" top/bottom, 2" left/right.
  static const WmlPageMargins wide = WmlPageMargins(
    top: 72,
    bottom: 72,
    left: 144,
    right: 144,
  );

  /// top API.
  final double top;

  /// bottom API.
  final double bottom;

  /// Distance from the top edge to the body, even when the header may overlap.
  double get bodyTopInset => top.abs();

  /// Distance from the bottom edge to the body, even when the footer may overlap.
  double get bodyBottomInset => bottom.abs();

  /// left API.
  final double left;

  /// right API.
  final double right;

  /// Distance from page top to the header band (`w:pgMar/@w:header`).
  final double header;

  /// Distance from page bottom to the footer band (`w:pgMar/@w:footer`).
  final double footer;

  /// matches API.
  bool matches(WmlPageMargins other) =>
      (top - other.top).abs() < 0.5 &&
      (bottom - other.bottom).abs() < 0.5 &&
      (left - other.left).abs() < 0.5 &&
      (right - other.right).abs() < 0.5;

  /// copyWith API.
  WmlPageMargins copyWith({
    double? top,
    double? bottom,
    double? left,
    double? right,
    double? header,
    double? footer,
  }) => WmlPageMargins(
    top: top ?? this.top,
    bottom: bottom ?? this.bottom,
    left: left ?? this.left,
    right: right ?? this.right,
    header: header ?? this.header,
    footer: footer ?? this.footer,
  );
}

/// Class WmlIndent.
class WmlIndent {
  /// WmlIndent API.
  const WmlIndent({
    this.left = 0,
    this.right = 0,
    this.firstLine = 0,
    this.hanging = 0,
  });

  /// left API.
  final double left;

  /// right API.
  final double right;

  /// firstLine API.
  final double firstLine;

  /// hanging API.
  final double hanging;

  /// copyWith API.
  WmlIndent copyWith({
    double? left,
    double? right,
    double? firstLine,
    double? hanging,
  }) => WmlIndent(
    left: left ?? this.left,
    right: right ?? this.right,
    firstLine: firstLine ?? this.firstLine,
    hanging: hanging ?? this.hanging,
  );
}

/// Class WmlTabStop.
class WmlTabStop {
  /// WmlTabStop API.
  const WmlTabStop({
    required this.position,
    this.alignment = WmlTabAlignment.left,
    this.leader = WmlTabLeader.none,
  });

  /// position API.
  final double position;

  /// alignment API.
  final WmlTabAlignment alignment;

  /// leader API.
  final WmlTabLeader leader;
}

/// Class WmlBorder.
class WmlBorder {
  /// WmlBorder API.
  const WmlBorder({
    this.style = 'single',
    this.sizeEighths = 8,
    this.color = '000000',
  });

  /// style API.
  final String style;

  /// sizeEighths API.
  final int sizeEighths;

  /// color API.
  final String color;
}

/// Ownership of paragraphs imported from one ODT list item.
final class WmlOdtListItem {
  WmlOdtListItem(this.numberingId, {this.parent});

  final int numberingId;
  final WmlOdtListItem? parent;
}

/// Class WmlParagraphProps.
class WmlParagraphProps {
  /// Original direct properties and resolved import values, for sparse export.
  String? sourcePropertiesXml;
  Map<String, String>? importedValues;

  /// Stores a comparison snapshot that copies can share until edited.
  void captureImportedValues(Map<String, String> values) {
    importedValues = _ImportedValues(_PropertyImportBaseline(Map.of(values)));
  }

  /// Import-resolved paragraph-mark formatting for blank-line layout.
  /// Direct XML remains authoritative for sparse export.
  /// This is not an extra visible run or an editable text character.
  WmlRunProps? importedParagraphMark;

  /// Whether the source separately styled the mark from its paragraph text.
  bool hasExplicitParagraphMark = false;

  /// WmlParagraphProps API.
  WmlParagraphProps({
    this.justification = WmlJustification.left,
    this.lineSpacing = 1.15,
    this.lineSpacingRule = WmlLineSpacingRule.auto,
    this.spacingBefore = 0,
    this.spacingAfter = 8,
    this.contextualSpacing = false,
    this.explicitLineSpacing = false,
    this.explicitSpacingBefore = false,
    this.explicitSpacingAfter = false,
    this.explicitJustification = false,
    this.explicitIndent = false,
    this.indent = const WmlIndent(),
    List<WmlTabStop>? tabs,
    this.keepTogether = false,
    this.keepWithNext = false,
    this.widowControl,
    this.pageBreakBefore = false,
    this.columnBreakBefore = false,
    this.numId,
    this.numberingSuppressed = false,
    this.ilvl = 0,
    this.listLabel,
    this.listLabelUsesSpace = false,
    this.listRestart,
    this.pageNumberField = false,
    this.headingLevel,
    this.styleId,
    this.defaultStyleId,
    this.fieldInstruction,
    this.fieldBegin = false,
    this.fieldSeparate = false,
    this.fieldEnd = false,
    this.bookmarkName,
    this.sourceBookmarkName,
    this.rightToLeft,
    this.proofingLanguage,
    this.suppressAutoHyphens,
    this.dropCapLines = 0,
    this.shadingFill,
    this.borderColor,
    this.noteId,
    this.endnoteRef = false,
  }) : tabs = tabs ?? <WmlTabStop>[];

  /// justification API.
  WmlJustification justification;

  /// lineSpacing API.
  double lineSpacing;

  /// lineSpacingRule API.
  WmlLineSpacingRule lineSpacingRule;

  /// spacingBefore API.
  double spacingBefore;

  /// spacingAfter API.
  double spacingAfter;

  /// Suppresses this paragraph's own spacing beside the same style.
  bool contextualSpacing;

  /// True when `w:spacing/@w:line` was set on this paragraph.
  bool explicitLineSpacing;

  /// True when `w:spacing/@w:before` was set on this paragraph.
  bool explicitSpacingBefore;

  /// True when `w:spacing/@w:after` was set on this paragraph.
  bool explicitSpacingAfter;

  /// Whether alignment was explicitly set by the source paragraph.
  bool explicitJustification;

  /// Whether indentation was explicitly set by the source paragraph.
  bool explicitIndent;

  /// indent API.
  WmlIndent indent;

  /// tabs API.
  List<WmlTabStop> tabs;

  /// keepTogether API.
  bool keepTogether;

  /// Keeps this paragraph with the beginning of its following paragraph.
  bool keepWithNext;

  /// Whether the native document prevents isolated first or last lines.
  /// A null value uses the Word default.
  bool? widowControl;

  /// pageBreakBefore API.
  bool pageBreakBefore;

  /// columnBreakBefore API.
  bool columnBreakBefore;

  /// numId API.
  int? numId;

  /// An explicit removal from numbering, including a list inherited from a
  /// paragraph style. Exported as `w:numId=0` while [numId] remains null.
  bool numberingSuppressed;

  /// ilvl API.
  int ilvl;

  /// listLabel API.
  String? listLabel;

  /// The native numbering level places a space between its label and text.
  bool listLabelUsesSpace;

  /// Restart value for multilevel numbering (`null` = continue).
  int? listRestart;

  /// Source ODT hierarchy shared by a label and its continuation paragraphs.
  WmlOdtListItem? odtListItem;

  /// pageNumberField API.
  bool pageNumberField;

  /// Word heading 1–9. `null` is body text (Normal).
  int? headingLevel;

  /// styleId API.
  String? styleId;

  /// Native default paragraph style when no direct style was authored.
  String? defaultStyleId;

  String get layoutStyleId => styleId ?? defaultStyleId ?? 'Normal';

  /// fieldInstruction API.
  String? fieldInstruction;

  /// fieldBegin API.
  bool fieldBegin;

  /// A native complex field's separator occurs in this paragraph.
  bool fieldSeparate;

  /// fieldEnd API.
  bool fieldEnd;

  /// bookmarkName API.
  String? bookmarkName;

  /// Imported compatibility alias whose real extent is stored in inline
  /// bookmark endpoints. The alias must not generate a second paragraph range.
  String? sourceBookmarkName;

  /// Word `w:bidi`. `null` lets UAX #9 pick the paragraph level.
  bool? rightToLeft;

  /// Paragraph-mark proofing language (`w:pPr/w:rPr/w:lang`).
  /// Null inherits the document or applicable style language.
  String? proofingLanguage;

  /// `w:suppressAutoHyphens`; null inherits, false explicitly allows it.
  bool? suppressAutoHyphens;

  /// Drop-cap line count; 0 is none.
  int dropCapLines;

  /// Paragraph shading RRGGBB.
  String? shadingFill;

  /// Paragraph border RRGGBB.
  String? borderColor;

  /// Footnote / endnote id referenced by this paragraph mark.
  int? noteId;

  /// endnoteRef API.
  bool endnoteRef;

  /// Embedding level for [LineBreaker]: 1 RTL, 0 LTR, `null` auto.
  int? get bidiBaseLevel {
    if (rightToLeft == true) {
      return 1;
    }
    if (rightToLeft == false) {
      return 0;
    }
    // Explicit alignment positions a paragraph; it does not declare its
    // reading direction. Retain the legacy implicit-right fallback only when
    // no authored alignment is present, otherwise let UAX #9 resolve text.
    return !explicitJustification && justification == WmlJustification.right
        ? 1
        : null;
  }

  /// copy API.
  WmlParagraphProps copy() =>
      WmlParagraphProps(
          justification: justification,
          lineSpacing: lineSpacing,
          lineSpacingRule: lineSpacingRule,
          spacingBefore: spacingBefore,
          spacingAfter: spacingAfter,
          contextualSpacing: contextualSpacing,
          explicitLineSpacing: explicitLineSpacing,
          explicitSpacingBefore: explicitSpacingBefore,
          explicitSpacingAfter: explicitSpacingAfter,
          explicitJustification: explicitJustification,
          explicitIndent: explicitIndent,
          indent: indent,
          tabs: List<WmlTabStop>.from(tabs),
          keepTogether: keepTogether,
          keepWithNext: keepWithNext,
          widowControl: widowControl,
          pageBreakBefore: pageBreakBefore,
          columnBreakBefore: columnBreakBefore,
          numId: numId,
          numberingSuppressed: numberingSuppressed,
          ilvl: ilvl,
          listLabel: listLabel,
          listLabelUsesSpace: listLabelUsesSpace,
          listRestart: listRestart,
          pageNumberField: pageNumberField,
          headingLevel: headingLevel,
          styleId: styleId,
          defaultStyleId: defaultStyleId,
          fieldInstruction: fieldInstruction,
          fieldBegin: fieldBegin,
          fieldSeparate: fieldSeparate,
          fieldEnd: fieldEnd,
          bookmarkName: bookmarkName,
          sourceBookmarkName: sourceBookmarkName,
          rightToLeft: rightToLeft,
          proofingLanguage: proofingLanguage,
          suppressAutoHyphens: suppressAutoHyphens,
          dropCapLines: dropCapLines,
          shadingFill: shadingFill,
          borderColor: borderColor,
          noteId: noteId,
          endnoteRef: endnoteRef,
        )
        ..sourcePropertiesXml = sourcePropertiesXml
        ..odtListItem = odtListItem
        ..importedParagraphMark = importedParagraphMark?.copy()
        ..hasExplicitParagraphMark = hasExplicitParagraphMark
        ..importedValues = switch (importedValues) {
          final _ImportedValues values when values._edited == null =>
            _ImportedValues(values._baseline),
          final Map<String, String> values => Map.of(values),
          null => null,
        };
}

/// Maps Word `w:highlight` names (and raw hex) to RRGGBB.
abstract final class WmlHighlight {
  /// toRgb API.
  static String? toRgb(String? value) {
    if (value == null || value.isEmpty || value == 'none') {
      return null;
    }
    switch (value) {
      case 'yellow':
        return 'FFFF00';
      case 'green':
        return '00FF00';
      case 'cyan':
        return '00FFFF';
      case 'magenta':
        return 'FF00FF';
      case 'blue':
        return '0000FF';
      case 'red':
        return 'FF0000';
      case 'darkBlue':
        return '000080';
      case 'darkCyan':
        return '008080';
      case 'darkGreen':
        return '008000';
      case 'darkMagenta':
        return '800080';
      case 'darkRed':
        return '800000';
      case 'darkYellow':
        return '808000';
      case 'darkGray':
        return '808080';
      case 'lightGray':
        return 'C0C0C0';
      case 'black':
        return '000000';
      case 'white':
        return 'FFFFFF';
      default:
        final String hex = value.replaceFirst('#', '');
        if (hex.length == 6) {
          return hex.toUpperCase();
        }
        return null;
    }
  }

  /// Inverse of [toRgb]: Word's ST_HighlightColor names, or null when the
  /// RGB value is not one of the standard highlight colours.
  static String? toName(String? rgb) {
    if (rgb == null || rgb.isEmpty) return null;
    final String value = rgb.replaceFirst('#', '').toUpperCase();
    const Map<String, String> names = <String, String>{
      'FFFF00': 'yellow',
      '00FF00': 'green',
      '00FFFF': 'cyan',
      'FF00FF': 'magenta',
      '0000FF': 'blue',
      'FF0000': 'red',
      '000080': 'darkBlue',
      '008080': 'darkCyan',
      '008000': 'darkGreen',
      '800080': 'darkMagenta',
      '800000': 'darkRed',
      '808000': 'darkYellow',
      '808080': 'darkGray',
      'C0C0C0': 'lightGray',
      '000000': 'black',
      'FFFFFF': 'white',
    };
    return names[value];
  }
}

/// Class WmlRunProps.
class WmlRunProps {
  /// Original direct properties and resolved import values, for sparse export.
  String? sourcePropertiesXml;
  // Either a shared snapshot or the map owned by this run.
  Object? _importBaseline;

  /// Effective values at import time, independently editable for each run.
  Map<String, String>? get importedValues {
    final baseline = _importBaseline;
    if (baseline is _PropertyImportBaseline) {
      final values = _ImportedValues(baseline);
      _importBaseline = values;
      return values;
    }
    return baseline as Map<String, String>?;
  }

  set importedValues(Map<String, String>? values) => _importBaseline = values;

  /// Whether this run has an import baseline, without materializing its map.
  bool get hasImportedValues => _importBaseline != null;

  /// Compares modeled values without creating an editable baseline map.
  bool matchesImportedValues(Map<String, String> current) {
    final baseline = _importBaseline;
    final values = baseline is _PropertyImportBaseline
        ? baseline.values
        : baseline as Map<String, String>?;
    if (values == null) return false;
    for (final entry in current.entries) {
      if (values[entry.key] != entry.value) return false;
    }
    return true;
  }

  /// Stores a comparison baseline that copies can share until edited.
  void captureImportedValues(Map<String, String> values) {
    _importBaseline = _PropertyImportBaseline(Map.of(values));
  }

  Object? _copyImportBaseline() => switch (_importBaseline) {
    final _ImportedValues values when values._edited == null =>
      values._baseline,
    final Map<String, String> values => Map.of(values),
    final baseline => baseline,
  };

  /// A pending native formatting revision on an imported empty run.
  ///
  /// Its complete history remains in the document revision model. This
  /// provenance lets paragraph-only field guards distinguish that run after
  /// the importer lifts `rPrChange` out of its ordinary direct properties.
  bool hasEmptyFormattingRevision = false;

  /// Direct source properties, including explicit values equal to defaults.
  final Set<String> explicitProperties = <String>{};

  /// WmlRunProps API.
  WmlRunProps({
    this.styleId,
    this.bold = false,
    this.italic = false,
    this.underline = WmlUnderline.none,
    this.strike = false,
    this.allCaps = false,
    this.smallCaps = false,
    this.color = '000000',
    this.highlight,
    this.fontSizeHalfPoints = 22,
    this.kerningHalfPoints = 1,
    this.asciiFont = 'Arial',
    this.csFont = 'Arial',
    this.vertAlign = WmlVertAlign.baseline,
    this.positionHalfPoints = 0,
    this.proofingLanguage,
    this.noProof,
    this.complexScriptLanguage,
    this.complexScript,
  });

  /// Character style reference (`w:rStyle`).
  String? styleId;

  /// bold API.
  bool bold;

  /// italic API.
  bool italic;

  /// underline API.
  WmlUnderline underline;

  /// strike API.
  bool strike;

  /// Native `w:caps`: display authored letters as full-size capitals without
  /// changing the text or its UTF-16 positions.
  bool allCaps;

  /// Native `w:smallCaps`: authored text stays unchanged. Lowercase letters
  /// are displayed as smaller capitals by the layout and painting layers.
  bool smallCaps;

  /// color API.
  String color;

  /// highlight API.
  String? highlight;

  /// fontSizeHalfPoints API.
  int fontSizeHalfPoints;

  /// Native `w:kern` minimum size in half-points. Authored documents enable
  /// kerning explicitly. Imported style defaults resolve independently: an
  /// effective null or zero disables it. Styleless legacy packages use the
  /// authoring fallback, matching Word's built-in document defaults.
  int? kerningHalfPoints;

  /// asciiFont API.
  String asciiFont;

  /// csFont API.
  String csFont;

  /// vertAlign API.
  WmlVertAlign vertAlign;

  /// Native `w:position`: positive half-points raise the text, negative values
  /// lower it, without changing its font size or horizontal advances. This is
  /// independent of superscript/subscript; zero overrides inherited position
  /// when `position` is present in [explicitProperties].
  int positionHalfPoints;

  /// Baseline displacement in the layout's downward-positive coordinates.
  double get baselineShift =>
      vertAlign.baselineShift(fontSizePoints) - positionHalfPoints / 2.0;

  /// Latin-script proofing language (`w:lang/@w:val`).
  String? proofingLanguage;

  /// `w:noProof`; null inherits the surrounding style/default.
  bool? noProof;

  /// Complex-script proofing language (`w:lang/@w:bidi`), including inherited
  /// character/paragraph style values. Null uses the live document default.
  /// Sparse export preserves unmodified native language attributes.
  String? complexScriptLanguage;

  /// `w:rtl` or `w:cs` is on: Word formats and proofs the run as complex
  /// script, so [complexScriptLanguage] applies. Read-only for routing; the
  /// original marker round-trips through [sourcePropertiesXml].
  bool? complexScript;

  /// fontSizePoints API.
  double get fontSizePoints => fontSizeHalfPoints / 2.0;

  /// copy API.
  WmlRunProps copy() =>
      WmlRunProps(
          styleId: styleId,
          bold: bold,
          italic: italic,
          underline: underline,
          strike: strike,
          allCaps: allCaps,
          smallCaps: smallCaps,
          color: color,
          highlight: highlight,
          fontSizeHalfPoints: fontSizeHalfPoints,
          kerningHalfPoints: kerningHalfPoints,
          asciiFont: asciiFont,
          csFont: csFont,
          vertAlign: vertAlign,
          positionHalfPoints: positionHalfPoints,
          proofingLanguage: proofingLanguage,
          noProof: noProof,
          complexScriptLanguage: complexScriptLanguage,
          complexScript: complexScript,
        )
        ..explicitProperties.addAll(explicitProperties)
        ..sourcePropertiesXml = sourcePropertiesXml
        ..hasEmptyFormattingRevision = hasEmptyFormattingRevision
        .._importBaseline = _copyImportBaseline();
}

// Cached style projections share a frozen comparison map. Edits detach an
// individual property's facade from that map.
final class _PropertyImportBaseline {
  _PropertyImportBaseline(this.values);

  final Map<String, String> values;
}

final class _ImportedValues extends MapBase<String, String> {
  _ImportedValues(this._baseline);

  final _PropertyImportBaseline _baseline;
  Map<String, String>? _edited;

  Map<String, String> get _values => _edited ?? _baseline.values;

  Map<String, String> _writable() => _edited ??= Map.of(_baseline.values);

  @override
  String? operator [](Object? key) => _values[key];

  @override
  void operator []=(String key, String value) {
    _writable()[key] = value;
  }

  @override
  String? remove(Object? key) => _writable().remove(key);

  @override
  void clear() => _writable().clear();

  @override
  int get length => _values.length;

  @override
  bool containsKey(Object? key) => _values.containsKey(key);

  @override
  void forEach(void Function(String key, String value) action) {
    _values.forEach(action);
  }

  @override
  Iterable<String> get keys sync* {
    yield* _values.keys;
  }
}

/// Physical padding between a table cell border and its content, in points.
class WmlTableCellInsets {
  const WmlTableCellInsets({
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });

  const WmlTableCellInsets.uniform(double margin)
    : this(left: margin, top: margin, right: margin, bottom: margin);

  final double left;
  final double top;
  final double right;
  final double bottom;

  double get horizontal => left + right;
  double get vertical => top + bottom;
}

/// Native table-style regions enabled by a table's look.
class WmlTableStyleLook {
  const WmlTableStyleLook({
    this.firstRow = true,
    this.lastRow = false,
    this.firstColumn = false,
    this.lastColumn = false,
    this.bandedRows = true,
    this.bandedColumns = false,
  });

  final bool firstRow;
  final bool lastRow;
  final bool firstColumn;
  final bool lastColumn;
  final bool bandedRows;
  final bool bandedColumns;

  /// The legacy DOCX mask uses inverted bits for row and column banding.
  int get nativeMask =>
      (firstRow ? 0x0020 : 0) |
      (lastRow ? 0x0040 : 0) |
      (firstColumn ? 0x0080 : 0) |
      (lastColumn ? 0x0100 : 0) |
      (bandedRows ? 0 : 0x0200) |
      (bandedColumns ? 0 : 0x0400);

  static const nativeRegionBits = 0x07E0;
}

/// Class WmlTableProps.
class WmlTableProps {
  /// Original direct tblPr XML and effective import values, for sparse export.
  String? sourcePropertiesXml;
  Map<String, String>? importedValues;

  /// Resolved native margins in logical order, including inherited edges.
  ({double start, double top, double end, double bottom})? importedCellMargins;

  /// Retain the current geometry as direct margins when replacing a style.
  bool writeCellMargins = false;

  /// WmlTableProps API.
  WmlTableProps({
    this.alignment = WmlJustification.left,
    this.floating = false,
    this.cellMargin = 4,
    this.cellSpacingTwips,
    this.rightToLeft = false,
    this.borders = true,
    this.separateCellBorders = false,
    this.borderColor,
    this.borderWidth = 0.5,
    this.borderStyle = 'single',
    this.fillColor,
    this.styleId,
    this.preferredWidthPercent,
    this.fixedLayout,
    this.contentAutoFit = false,
    this.keepTogether = false,
    this.leadingIndent,
    this.title,
    this.description,
  });

  /// alignment API.
  WmlJustification alignment;

  /// floating API.
  bool floating;

  /// cellMargin API.
  double cellMargin;

  /// Direct DOCX spacing inset per side, in twentieths of a point.
  int? cellSpacingTwips;

  /// Spacing inherited from the active native table style.
  int? styleCellSpacingTwips;

  /// Whether the original DOCX insets are active in the table layout.
  bool get usesImportedCellMargins =>
      importedCellMargins != null &&
      importedValues?['tblCellMar'] == '$cellMargin';

  WmlTableCellInsets get cellInsets {
    final margins = importedCellMargins;
    if (margins == null || !usesImportedCellMargins) {
      return WmlTableCellInsets.uniform(cellMargin);
    }
    return WmlTableCellInsets(
      left: rightToLeft ? margins.end : margins.start,
      top: margins.top,
      right: rightToLeft ? margins.start : margins.end,
      bottom: margins.bottom,
    );
  }

  /// Word `w:bidiVisual` — first column is drawn on the right.
  bool rightToLeft;

  /// Whether table borders are visible. Explicit off edits override a style
  /// with native nil borders; an unchanged imported absence stays absent.
  bool borders;

  /// ODF separating borders are drawn inside each cell, even at zero spacing.
  bool separateCellBorders;

  /// RRGGBB stroke for table borders.
  String? borderColor;

  /// Stroke width in points (Word `w:sz` is eighths of a point).
  double borderWidth;
  String borderStyle;
  String? fillColor;

  WmlTableStyleLook styleLook = const WmlTableStyleLook();
  int? styleRowBandSize;
  int? styleColumnBandSize;

  /// Resolved native style fills by OOXML conditional region name.
  Map<String, String?> styleFills = const {};

  /// Native style cell margins, grouped by the applicable region.
  Map<String, Map<String, double>> styleCellMargins = const {};

  /// Resolved native borders by conditional region and logical edge name.
  WmlTableRegionBorders styleRegionBorders = const {};

  /// Preferred width measured as percentage of the available story width.
  double? preferredWidthPercent;

  /// Native layout mode. Null leaves the declaration absent.
  bool? fixedLayout;

  /// Recompute the grid when this explicitly fitted table's content changes.
  bool contentAutoFit;

  /// Start in the next column or page when the whole table fits there.
  bool keepTogether;

  bool get reflowsToContents =>
      contentAutoFit && fixedLayout != true && preferredWidthPercent == null;

  /// Direct DOCX indent from the table's leading margin, in points.
  double? leadingIndent;

  /// Native DOCX table title and alternative description.
  String? title;
  String? description;

  /// `w:tblStyle` id (e.g. TableGrid).
  String? styleId;

  /// copy API.
  WmlTableProps copy() =>
      WmlTableProps(
          alignment: alignment,
          floating: floating,
          cellMargin: cellMargin,
          cellSpacingTwips: cellSpacingTwips,
          rightToLeft: rightToLeft,
          borders: borders,
          separateCellBorders: separateCellBorders,
          borderColor: borderColor,
          borderWidth: borderWidth,
          borderStyle: borderStyle,
          fillColor: fillColor,
          styleId: styleId,
          preferredWidthPercent: preferredWidthPercent,
          fixedLayout: fixedLayout,
          contentAutoFit: contentAutoFit,
          keepTogether: keepTogether,
          leadingIndent: leadingIndent,
          title: title,
          description: description,
        )
        ..sourcePropertiesXml = sourcePropertiesXml
        ..styleLook = styleLook
        ..styleRowBandSize = styleRowBandSize
        ..styleColumnBandSize = styleColumnBandSize
        ..styleFills = styleFills
        ..styleCellMargins = styleCellMargins
        ..styleRegionBorders = styleRegionBorders
        ..styleCellSpacingTwips = styleCellSpacingTwips
        ..importedCellMargins = importedCellMargins
        ..writeCellMargins = writeCellMargins
        ..importedValues = importedValues == null
            ? null
            : Map<String, String>.of(importedValues!);
}

/// pointsToTwips helper.
int pointsToTwips(double points) => (points * 20).round();

/// twipsToPoints helper.
double twipsToPoints(int twips) => twips / 20.0;

/// parseHexInt helper.
int? parseHexInt(String? raw) {
  if (raw == null || raw.isEmpty || raw == 'auto') {
    return null;
  }
  return int.tryParse(raw.replaceFirst('#', ''), radix: 16);
}
