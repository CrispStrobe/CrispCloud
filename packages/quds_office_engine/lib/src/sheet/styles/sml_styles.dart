import 'dart:async';
import 'dart:math' as math;

import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';

import '../../xml/xml_node.dart';
import '../../xml/xml_reader.dart';
import 'number_section.dart';

/// Horizontal cell alignment (`alignment/@horizontal`).
enum SmlHAlign { general, left, center, right }

/// Supported authored vertical cell alignment.
enum SmlVAlign { top, center, bottom }

/// A visible edge in a native spreadsheet cell style.
typedef SmlBorderEdge = ({String color, double widthPoints, bool isDouble});

/// Physical edges of a cell. Each side can use an independent style.
typedef SmlCellBorders = ({
  SmlBorderEdge? left,
  SmlBorderEdge? top,
  SmlBorderEdge? right,
  SmlBorderEdge? bottom,
});

/// An authored border line: a SpreadsheetML style name such as `thin`,
/// `medium`, `thick`, `dashed`, `dotted` or `double`, and an `RRGGBB` color.
typedef SmlBorderLine = ({String style, String color});

/// Physical cell sides addressed by authored borders.
const smlBorderSides = <String>['left', 'right', 'top', 'bottom'];

/// A native cell fill with a visual appearance beyond a single color.
sealed class SmlNativeCellFill {
  const SmlNativeCellFill();
}

/// SpreadsheetML's light downward diagonal hatch.
final class SmlLightDownFill extends SmlNativeCellFill {
  const SmlLightDownFill(this.foreground, this.background);

  final String foreground;
  final String background;
}

/// A linear gradient in normalized cell coordinates.
final class SmlLinearCellFill extends SmlNativeCellFill {
  const SmlLinearCellFill(this.degrees, this.stops);

  final double degrees;
  final List<({double offset, int rgb})> stops;
}

/// The font used by the built-in Normal cell style for column dimensions.
///
/// Sizes are typographic points, while column metrics are measured at 96 dpi.
class SmlNormalFont {
  const SmlNormalFont({
    required this.family,
    required this.sizePoints,
    this.bold = false,
    this.italic = false,
  });

  final String family;
  final double sizePoints;
  final bool bold;
  final bool italic;
}

/// A measured Normal-font digit width, including the actual face provenance.
///
/// [resolvedFontFamily] names the font that was measured. It can differ from
/// the requested family when an application deliberately registers an alias.
class SmlColumnMetrics {
  const SmlColumnMetrics({
    required this.maximumDigitWidthPx,
    required this.resolvedFontFamily,
  });

  final int maximumDigitWidthPx;
  final String resolvedFontFamily;

  bool substitutes(SmlNormalFont font) =>
      resolvedFontFamily.toLowerCase() != font.family.toLowerCase();
}

/// Return null when the requested font cannot be resolved reliably.
typedef SmlColumnMetricsResolver =
    SmlColumnMetrics? Function(SmlNormalFont normalFont);

/// Parsed `styles.xml` subset: numFmts, fills, fonts, and cellXfs.
class SmlStyleSheet {
  XmlDocument? _source;
  final SmlNormalFont? _generatedNormalFont;
  List<XmlElement>? _sourceFonts;
  List<XmlElement>? _sourceFills;
  final Map<int, int> _fontBases = {};
  // Italic overrides for authored fonts; other fonts follow their base/native.
  final Map<int, bool> _fontItalics = {};
  final Set<int> _explicitFontColors = {};
  final Map<int, int> _xfBases = {};
  final List<SmlCellBorders> _borders = [];
  final List<SmlCellBorders?> _dxfBorders = [];
  final Map<int, SmlNativeCellFill> _nativeCellFills = {};
  final List<int> _cellXfsBorderIds = [];
  final List<String?> _verticalAlignments = [];
  final List<int> _textRotations = [];
  final List<bool> _horizontalJustification = [];
  final List<int> _indentations = [];
  // Authored decorations. Lines per border id (native borders included, so a
  // partial edit can merge with them); overrides per derived xf and font.
  final List<Map<String, SmlBorderLine>> _borderLines = [];
  var _parsedBorderCount = 0;
  final Map<int, int> _xfBorderIds = {};
  final Map<int, String> _xfVerticals = {};
  final Map<int, int> _xfRotations = {};
  final Map<int, int> _xfIndents = {};
  final Map<int, bool> _xfLocks = {};
  final List<bool> _locks = [];
  final Map<int, String> _fontUnderlines = {};
  final Map<int, bool> _fontStrikes = {};
  final Map<String, int> _decoratedXfs = {};
  final Map<String, int> _decoratedFonts = {};

  /// SmlStyleSheet API.
  SmlStyleSheet({
    Map<int, String>? numFmts,
    List<int>? cellXfsNumFmt,
    List<SmlHAlign>? cellXfsAlign,
    List<String>? fillRgbs,
    List<String>? fontRgbs,
    List<bool>? fontBolds,
    List<double>? fontSizes,
    List<String>? fontFamilies,
    List<bool>? cellXfsWrap,
    List<int>? cellXfsFillId,
    List<int>? cellXfsFontId,
    List<String>? dxfFills,
    List<String>? dxfFonts,
    List<String>? themeColors,
    Map<String, String>? themeFontFamilies,
    SmlNormalFont? normalFont,
  }) : _generatedNormalFont = normalFont,
       numFmts = numFmts ?? Map<int, String>.from(_builtIn),
       cellXfsNumFmt = cellXfsNumFmt ?? <int>[0],
       cellXfsAlign = cellXfsAlign ?? <SmlHAlign>[SmlHAlign.general],
       cellXfsWrap = cellXfsWrap ?? <bool>[false],
       fillRgbs = fillRgbs ?? <String>['', ''],
       fontRgbs = fontRgbs ?? <String>[''],
       fontBolds = fontBolds ?? <bool>[normalFont?.bold ?? false],
       fontSizes = fontSizes ?? <double>[normalFont?.sizePoints ?? 11],
       fontFamilies = fontFamilies ?? <String>[normalFont?.family ?? 'Calibri'],
       cellXfsFillId = cellXfsFillId ?? <int>[0],
       cellXfsFontId = cellXfsFontId ?? <int>[0],
       dxfFills = dxfFills ?? <String>[],
       dxfFonts = dxfFonts ?? <String>[],
       themeColors = themeColors ?? List<String>.from(_officeTheme),
       themeFontFamilies = Map<String, String>.unmodifiable(
         themeFontFamilies ?? const <String, String>{},
       );

  List<String> _indexedColors = const [];

  /// Indexed color entries supplied by the workbook, in native index order.
  List<String> get indexedColors => _indexedColors;

  /// Whether this stylesheet was parsed from a native styles part.
  bool get hasNativeSource => _source != null;

  /// numFmts API.
  final Map<int, String> numFmts;

  /// cellXfsNumFmt API.
  final List<int> cellXfsNumFmt;

  /// cellXfsAlign API.
  final List<SmlHAlign> cellXfsAlign;

  /// Wrap-text flag per cell xf.
  final List<bool> cellXfsWrap;

  /// Solid fill RGB (`RRGGBB`) per fills.xml entry; empty means no fill.
  final List<String> fillRgbs;
  final _gray125Fills = <int, ({String foreground, String background})>{};

  /// Font RGB (`RRGGBB`) per fonts.xml entry; empty means default text.
  final List<String> fontRgbs;

  /// Bold flag per fonts.xml entry.
  final List<bool> fontBolds;

  /// Point size per fonts.xml entry.
  final List<double> fontSizes;

  /// Font family per font id; generated faces default to Calibri.
  final List<String> fontFamilies;

  /// cellXfsFillId API.
  final List<int> cellXfsFillId;

  /// cellXfsFontId API.
  final List<int> cellXfsFontId;

  /// Differential-style fill RGB (`RRGGBB`) per `dxfs/dxf` entry.
  final List<String> dxfFills;

  /// Differential-style font RGB (`RRGGBB`) per `dxfs/dxf` entry.
  final List<String> dxfFonts;

  /// Theme scheme colors (dk1 … folHlink).
  final List<String> themeColors;

  /// Theme Latin faces keyed by `major` or `minor`.
  final Map<String, String> themeFontFamilies;

  /// Uses the built-in Normal identity, with the conventional untagged name
  /// as a fallback for producers that omit builtinId.
  late final SmlNormalFont? normalFont = _resolveNormalFont();

  SmlNormalFont? _resolveNormalFont() {
    final root = _source?.root;
    if (root == null) return _generatedNormalFont;
    final styles = root
        .firstChild('cellStyles', namespaceUri: root.namespaceUri)
        ?.childrenNamed('cellStyle', namespaceUri: root.namespaceUri);
    final xfs = root
        .firstChild('cellStyleXfs', namespaceUri: root.namespaceUri)
        ?.childrenNamed('xf', namespaceUri: root.namespaceUri)
        .toList();
    final implicitNormal = styles == null || styles.isEmpty;
    int? xfId;
    if (implicitNormal) {
      // The first base style is the workbook default when the producer
      // does not supply a named style table.
      xfId = 0;
    } else {
      final builtIn = styles
          .where(
            (style) => int.tryParse(_attribute(style, 'builtinId') ?? '') == 0,
          )
          .toList();
      final normal = builtIn.isNotEmpty
          ? builtIn
          : styles
                .where(
                  (style) =>
                      _attribute(style, 'builtinId') == null &&
                      _attribute(style, 'name') == 'Normal',
                )
                .toList();
      if (normal.length == 1) {
        xfId = int.tryParse(_attribute(normal.single, 'xfId') ?? '');
      } else if (normal.isEmpty &&
          styles.length == 1 &&
          xfs?.length == 1 &&
          _attribute(styles.single, 'builtinId') == null &&
          int.tryParse(_attribute(styles.single, 'xfId') ?? '') == 0) {
        // Some producers emit only the default base style and omit its
        // built-in ID. Its localized name does not change that identity.
        xfId = 0;
      }
    }
    if (xfId == null || xfs == null || xfId < 0 || xfId >= xfs.length) {
      return null;
    }
    final fontId = int.tryParse(
      xfs[xfId].getAttribute('fontId', namespaceUri: '') ?? '',
    );
    final fonts = root
        .firstChild('fonts', namespaceUri: root.namespaceUri)
        ?.childrenNamed('font', namespaceUri: root.namespaceUri)
        .toList();
    if (fontId == null ||
        fonts == null ||
        fontId < 0 ||
        fontId >= fonts.length) {
      return null;
    }
    final font = fonts[fontId];
    final scheme = font
        .firstChild('scheme', namespaceUri: root.namespaceUri)
        ?.getAttribute('val', namespaceUri: '');
    final implicitTheme = implicitNormal && themeFontFamilies.isEmpty
        ? const {'major': 'Aptos Display', 'minor': 'Aptos Narrow'}
        : const <String, String>{};
    final family =
        themeFontFamilies[scheme] ??
        implicitTheme[scheme] ??
        font
            .firstChild('name', namespaceUri: root.namespaceUri)
            ?.getAttribute('val', namespaceUri: '');
    final size = double.tryParse(
      font
              .firstChild('sz', namespaceUri: root.namespaceUri)
              ?.getAttribute('val', namespaceUri: '') ??
          '',
    );
    if (family == null ||
        family.trim().isEmpty ||
        size == null ||
        !size.isFinite ||
        size <= 0) {
      return null;
    }
    bool enabled(String name) {
      final element = font.firstChild(name, namespaceUri: root.namespaceUri);
      if (element == null) return false;
      final value = element.getAttribute('val', namespaceUri: '');
      return value == null || value == '1' || value.toLowerCase() == 'true';
    }

    return SmlNormalFont(
      family: family,
      sizePoints: size,
      bold: enabled('b'),
      italic: enabled('i'),
    );
  }

  /// Reads the Latin major/minor theme faces used for the ten ASCII digits.
  static Map<String, String> parseThemeFontFamilies(String xml) {
    final scheme = XmlDocument.parse(
      xml,
    ).root?.firstChild('themeElements')?.firstChild('fontScheme');
    return <String, String>{
      for (final kind in ['major', 'minor'])
        if (scheme
                ?.firstChild('${kind}Font')
                ?.firstChild('latin')
                ?.getAttribute('typeface')
            case final String family)
          if (family.trim().isNotEmpty) kind: family,
    };
  }

  /// parse API.
  factory SmlStyleSheet.parse(
    String xml, {
    List<String>? themeColors,
    Map<String, String>? themeFontFamilies,
  }) {
    final SmlStyleSheet sheet = SmlStyleSheet(
      cellXfsNumFmt: <int>[],
      cellXfsAlign: <SmlHAlign>[],
      cellXfsWrap: <bool>[],
      fillRgbs: <String>[],
      fontRgbs: <String>[],
      fontBolds: <bool>[],
      fontSizes: <double>[],
      cellXfsFillId: <int>[],
      cellXfsFontId: <int>[],
      dxfFills: <String>[],
      dxfFonts: <String>[],
      themeColors: themeColors,
      themeFontFamilies: themeFontFamilies,
    );
    // The source tree is retained for lossless merging, so read the modeled
    // subset from that same tree. Only direct SpreadsheetML children are
    // indices; extension elements with familiar local names are not styles.
    final source = XmlDocument.parse(xml);
    sheet._source = source;
    final root = source.root;
    if (root == null) return sheet;
    final namespace = root.namespaceUri;
    Iterable<XmlElement> entries(String container, String name) =>
        root
            .firstChild(container, namespaceUri: namespace)
            ?.childrenNamed(name, namespaceUri: namespace) ??
        const <XmlElement>[];

    final palette = root
        .firstChild('colors', namespaceUri: namespace)
        ?.firstChild('indexedColors', namespaceUri: namespace);
    if (palette != null) {
      sheet._indexedColors = List.unmodifiable([
        for (final entry
            in palette
                .childrenNamed('rgbColor', namespaceUri: namespace)
                .take(_indexed.length))
          normalizeRgb(_attribute(entry, 'rgb') ?? ''),
      ]);
    }

    String color(XmlElement? element) => resolveColor(
      rgb: element == null ? null : _attribute(element, 'rgb'),
      theme: element == null ? null : _attribute(element, 'theme'),
      indexed: element == null ? null : _attribute(element, 'indexed'),
      tint: element == null ? null : _attribute(element, 'tint'),
      themeColors: sheet.themeColors,
      indexedColors: sheet.indexedColors,
    );

    for (final format in entries('numFmts', 'numFmt')) {
      final id = int.tryParse(_attribute(format, 'numFmtId') ?? '');
      if (id != null) {
        sheet.numFmts[id] = _attribute(format, 'formatCode') ?? 'General';
      }
    }
    for (final fill in entries('fills', 'fill')) {
      final pattern = fill.firstChild('patternFill', namespaceUri: namespace);
      final foreground = color(
        pattern?.firstChild('fgColor', namespaceUri: namespace),
      );
      final background = color(
        pattern?.firstChild('bgColor', namespaceUri: namespace),
      );
      if (pattern != null && _attribute(pattern, 'patternType') == 'gray125') {
        sheet._gray125Fills[sheet.fillRgbs.length] = (
          foreground: foreground.isEmpty ? '000000' : foreground,
          background: background.isEmpty ? 'FFFFFF' : background,
        );
      }
      if (pattern != null &&
          _attribute(pattern, 'patternType') == 'lightDown') {
        sheet._nativeCellFills[sheet.fillRgbs.length] = SmlLightDownFill(
          foreground.isEmpty ? '000000' : foreground,
          background.isEmpty ? 'FFFFFF' : background,
        );
      }
      final gradient = fill.firstChild('gradientFill', namespaceUri: namespace);
      if (gradient != null &&
          (_attribute(gradient, 'type') ?? 'linear') == 'linear') {
        final degrees = double.tryParse(_attribute(gradient, 'degree') ?? '0');
        final stops = <({double offset, int rgb})>[];
        for (final stop in gradient.childrenNamed(
          'stop',
          namespaceUri: namespace,
        )) {
          final position = double.tryParse(_attribute(stop, 'position') ?? '');
          final rgb = int.tryParse(
            color(stop.firstChild('color', namespaceUri: namespace)),
            radix: 16,
          );
          if (position == null ||
              !position.isFinite ||
              position < 0 ||
              position > 1 ||
              rgb == null ||
              stops.length >= 32) {
            stops.clear();
            break;
          }
          stops.add((offset: (position * 1e7).round() / 1e7, rgb: rgb));
        }
        stops.sort((a, b) => a.offset.compareTo(b.offset));
        if (degrees != null &&
            degrees.isFinite &&
            stops.length >= 2 &&
            !stops.indexed.any(
              (entry) =>
                  entry.$1 > 0 && entry.$2.offset == stops[entry.$1 - 1].offset,
            )) {
          if (stops.first.offset > 0) {
            stops.insert(0, (offset: 0.0, rgb: stops.first.rgb));
          }
          if (stops.last.offset < 1) {
            stops.add((offset: 1.0, rgb: stops.last.rgb));
          }
          sheet._nativeCellFills[sheet.fillRgbs.length] = SmlLinearCellFill(
            degrees % 360,
            List.unmodifiable(stops),
          );
        }
      }
      sheet.fillRgbs.add(foreground.isNotEmpty ? foreground : background);
    }
    final normalFont = sheet.normalFont;
    for (final font in entries('fonts', 'font')) {
      final bold = font.firstChild('b', namespaceUri: namespace);
      final enabled = bold == null ? null : _attribute(bold, 'val');
      final size = font.firstChild('sz', namespaceUri: namespace);
      sheet.fontRgbs.add(
        color(font.firstChild('color', namespaceUri: namespace)),
      );
      sheet.fontBolds.add(
        bold != null &&
            (enabled == null ||
                enabled == '1' ||
                enabled.toLowerCase() == 'true'),
      );
      sheet.fontSizes.add(
        double.tryParse(size == null ? '' : _attribute(size, 'val') ?? '') ??
            normalFont?.sizePoints ??
            11,
      );
      final name = font.firstChild('name', namespaceUri: namespace);
      sheet.fontFamilies.add(
        (name == null ? null : _attribute(name, 'val')) ??
            normalFont?.family ??
            'Calibri',
      );
    }

    SmlBorderEdge? edge(XmlElement border, String side) {
      final node = border.firstChild(side, namespaceUri: namespace);
      if (node == null) return null;
      final style = _attribute(node, 'style');
      final width = switch (style) {
        'hair' => 0.35,
        'thin' => 0.75,
        'double' => 1.0,
        'medium' => 1.5,
        'thick' => 2.25,
        _ => null,
      };
      if (width == null) return null;
      final rgb = color(node.firstChild('color', namespaceUri: namespace));
      return (
        color: rgb.isEmpty ? '000000' : rgb,
        widthPoints: width,
        isDouble: style == 'double',
      );
    }

    SmlCellBorders borderEdges(XmlElement border) => (
      left: edge(border, 'left'),
      top: edge(border, 'top'),
      right: edge(border, 'right'),
      bottom: edge(border, 'bottom'),
    );

    for (final dxf in entries('dxfs', 'dxf')) {
      final pattern = dxf
          .firstChild('fill', namespaceUri: namespace)
          ?.firstChild('patternFill', namespaceUri: namespace);
      final fill = color(
        pattern?.firstChild('fgColor', namespaceUri: namespace),
      );
      final border = dxf.firstChild('border', namespaceUri: namespace);
      sheet._dxfBorders.add(border == null ? null : borderEdges(border));
      sheet.dxfFills.add(
        fill.isNotEmpty
            ? fill
            : color(pattern?.firstChild('bgColor', namespaceUri: namespace)),
      );
      sheet.dxfFonts.add(
        color(
          dxf
              .firstChild('font', namespaceUri: namespace)
              ?.firstChild('color', namespaceUri: namespace),
        ),
      );
    }
    for (final border in entries('borders', 'border')) {
      sheet._borders.add(borderEdges(border));
      sheet._borderLines.add({
        for (final side in smlBorderSides)
          if (border.firstChild(side, namespaceUri: namespace) case final node?)
            if (_attribute(node, 'style') case final style?
                when style != 'none')
              side: (
                style: style,
                color: color(node.firstChild('color', namespaceUri: namespace)),
              ),
      });
    }
    sheet._parsedBorderCount = sheet._borders.length;
    String? vertical(XmlElement? alignment) =>
        alignment == null ? null : _attribute(alignment, 'vertical');
    int? indent(XmlElement? alignment) => alignment == null
        ? null
        : int.tryParse(_attribute(alignment, 'indent') ?? '')?.clamp(0, 250);
    final baseFormats = entries('cellStyleXfs', 'xf').toList();
    final baseAlignments = [
      for (final style in baseFormats)
        style.firstChild('alignment', namespaceUri: namespace),
    ];
    for (final format in entries('cellXfs', 'xf')) {
      sheet._cellXfsBorderIds.add(
        int.tryParse(_attribute(format, 'borderId') ?? '') ?? 0,
      );
      sheet.cellXfsNumFmt.add(
        int.tryParse(_attribute(format, 'numFmtId') ?? '') ?? 0,
      );
      final alignment = format.firstChild('alignment', namespaceUri: namespace);
      final baseId = int.tryParse(_attribute(format, 'xfId') ?? '');
      final apply = _attribute(format, 'applyAlignment');
      final inherited =
          baseId != null && baseId >= 0 && baseId < baseAlignments.length
          ? baseAlignments[baseId]
          : null;
      final usesDirect = alignment != null && apply != '0' && apply != 'false';
      final appliedAlignment = usesDirect ? alignment : inherited ?? alignment;
      sheet._horizontalJustification.add(
        appliedAlignment != null &&
            _attribute(appliedAlignment, 'horizontal') == 'justify',
      );
      final rotation = appliedAlignment == null
          ? 0
          : int.tryParse(_attribute(appliedAlignment, 'textRotation') ?? '') ??
                0;
      sheet._textRotations.add(switch (rotation) {
        >= 0 && <= 90 => rotation,
        > 90 && <= 180 => 90 - rotation,
        _ => 0,
      });
      sheet._verticalAlignments.add(
        usesDirect
            ? vertical(alignment)
            : vertical(inherited) ?? vertical(alignment),
      );
      bool? locked(XmlElement? format) => switch (format
          ?.firstChild('protection', namespaceUri: namespace)
          ?.getAttribute('locked', namespaceUri: '')) {
        '0' || 'false' => false,
        null => null,
        _ => true,
      };
      final usesOwn = !const {
        '0',
        'false',
      }.contains(_attribute(format, 'applyProtection'));
      final ownLock = locked(format);
      final baseLock =
          baseId != null && baseId >= 0 && baseId < baseFormats.length
          ? locked(baseFormats[baseId])
          : null;
      sheet._locks.add(
        (usesOwn ? ownLock ?? baseLock : baseLock ?? ownLock) ?? true,
      );
      sheet._indentations.add(
        (usesDirect
                ? indent(alignment)
                : indent(inherited) ?? indent(alignment)) ??
            0,
      );
      sheet.cellXfsAlign.add(
        parseHAlign(
          alignment == null ? null : _attribute(alignment, 'horizontal'),
        ),
      );
      final wrap = alignment == null ? null : _attribute(alignment, 'wrapText');
      sheet.cellXfsWrap.add(
        wrap != null && (wrap == '1' || wrap.toLowerCase() == 'true'),
      );
      sheet.cellXfsFillId.add(
        int.tryParse(_attribute(format, 'fillId') ?? '') ?? 0,
      );
      sheet.cellXfsFontId.add(
        int.tryParse(_attribute(format, 'fontId') ?? '') ?? 0,
      );
    }
    return sheet;
  }

  /// parseTheme API.
  static List<String> parseTheme(String xml) {
    final List<String> colors = List<String>.from(_officeTheme);
    final XmlPullReader reader = XmlPullReader(xml);
    var inScheme = false;
    var index = 0;
    while (reader.next()) {
      if (reader.eventType == XmlEventType.endElement &&
          reader.localName == 'clrScheme') {
        break;
      }
      if (reader.eventType != XmlEventType.startElement) {
        continue;
      }
      if (reader.localName == 'clrScheme') {
        inScheme = true;
        continue;
      }
      if (!inScheme) {
        continue;
      }
      if (reader.localName == 'srgbClr') {
        final String val = normalizeRgb(reader.getAttribute('val') ?? '');
        if (val.isNotEmpty && index < colors.length) {
          colors[index] = val;
        }
        index++;
      } else if (reader.localName == 'sysClr') {
        final String val = normalizeRgb(reader.getAttribute('lastClr') ?? '');
        if (val.isNotEmpty && index < colors.length) {
          colors[index] = val;
        }
        index++;
      }
    }
    return colors;
  }

  int _numberFormatIdAt(int styleIndex) =>
      styleIndex >= 0 && styleIndex < cellXfsNumFmt.length
      ? cellXfsNumFmt[styleIndex]
      : 0;

  /// The number format code associated with this cell style.
  String numberFormatCodeAt(int styleIndex) =>
      numFmts[_numberFormatIdAt(styleIndex)] ?? 'General';

  static final _leadingNumberSpaceFill = RegExp(r'^(?:_.)*\* ');

  /// Whether this numeric section pads its left edge with repeated spaces.
  bool hasLeadingNumberSpaceFill(num value, int styleIndex) {
    final code = numberFormatCodeAt(styleIndex);
    if (!code.contains('* ')) return false;
    final sections = _numberFormatSections(code);
    return _leadingNumberSpaceFill.hasMatch(
      sections[_numberFormatSectionIndex(sections, value)],
    );
  }

  static final _minusThenSpaceFill = RegExp(r'^(?:\\?-|"-")\* ');

  /// Whether fill spaces separate the minus sign from a negative amount.
  bool hasAccountingMinusSpaceFill(num value, int styleIndex) {
    if (value >= 0) return false;
    final code = numberFormatCodeAt(styleIndex);
    if (!code.contains('* ')) return false;
    final sections = _numberFormatSections(code);
    return _minusThenSpaceFill.hasMatch(
      sections[_numberFormatSectionIndex(sections, value)],
    );
  }

  /// Character whose width the selected numeric section reserves at its end.
  String? numberFormatTrailingSpacer(num value, int styleIndex) {
    final code = numberFormatCodeAt(styleIndex);
    if (!code.contains('_')) return null;
    final sections = _numberFormatSections(code);
    final section = sections[_numberFormatSectionIndex(sections, value)];
    final tail = section.length - 2;
    if (tail < 0 || section[tail] != '_') return null;
    var quoted = false;
    for (var i = 0; i <= tail; i++) {
      final ch = section[i];
      if (ch == '"') {
        quoted = !quoted;
      } else if (!quoted && (ch == r'\' || ch == '*' || ch == '_')) {
        if (i == tail && ch == '_') return section[i + 1];
        i++;
      }
    }
    return null;
  }

  /// Blank digit positions within the formatted zero value, if specified.
  ({int offset, int count})? zeroDigitSpacingAt(int styleIndex) {
    final code = numberFormatCodeAt(styleIndex);
    if (!code.contains('?')) return null;
    final sections = _numberFormatSections(code);
    final section = sections[_numberFormatSectionIndex(sections, 0)];
    ({int offset, int count})? spacing;
    formatNumberSection(
      0,
      section.replaceAll('[Red]', ''),
      '.',
      ',',
      '.',
      ',',
      onBlankDigits: (offset, count) =>
          spacing = (offset: offset, count: count),
    );
    return spacing;
  }

  static final _textSpacerSection = RegExp(
    r'^((?:_.)*)@((?:_.)*)$',
    unicode: true,
  );
  static final _spacerGlyph = RegExp(r'_(.)', unicode: true);

  /// Glyph widths reserved around a bare text placeholder in the fourth section.
  ({String leading, String trailing})? textFormatSpacersAt(int styleIndex) {
    final code = numberFormatCodeAt(styleIndex);
    if (!code.contains('_') || !code.contains('@')) return null;
    final sections = _numberFormatSections(code);
    if (sections.length != 4) return null;
    final spacer = _textSpacerSection.firstMatch(sections[3]);
    if (spacer == null) return null;
    String glyphs(int group) => _spacerGlyph
        .allMatches(spacer.group(group)!)
        .map((match) => match.group(1)!)
        .join();
    return (leading: glyphs(1), trailing: glyphs(2));
  }

  /// format API.
  String format(
    Object? value,
    int styleIndex, {
    String? locale,
    bool uses1904Dates = false,
  }) {
    final int numFmtId = _numberFormatIdAt(styleIndex);
    final String code = numFmts[numFmtId] ?? 'General';
    if (locale == null) {
      return applyNumberFormat(value, code, uses1904Dates: uses1904Dates);
    }
    final verified =
        Intl.verifiedLocale(
          locale,
          NumberFormat.localeExists,
          onFailure: (_) => 'en_US',
        ) ??
        'en_US';
    if ((numFmtId == 14 || numFmtId == 22) && code == _builtIn[numFmtId]) {
      if (value is! num || !value.isFinite) return value?.toString() ?? '';
      final serial = value.toDouble();
      final date = _formatRegionalShortDate(serial, verified, uses1904Dates);
      if (numFmtId == 14) return date;
      final clock = _numberFormatCalendar(serial, uses1904Dates).date;
      return '$date ${DateFormat.Hm(verified).format(clock)}';
    }
    // Excel's German built-in day/month format pads the day and uses a
    // period and a space. An authored number format keeps its separators.
    if (numFmtId == 16 &&
        code == _builtIn[16] &&
        (verified == 'de' || verified == 'de_DE')) {
      return applyNumberFormat(value, 'dd. mmm', uses1904Dates: uses1904Dates);
    }
    final symbols = NumberFormat.decimalPattern(verified).symbols;
    return applyNumberFormat(
      value,
      code,
      displayDecimalSeparator: symbols.DECIMAL_SEP,
      displayGroupSeparator: symbols.GROUP_SEP,
      displayDateSeparator: code.contains('/')
          ? _shortDateSeparator
                    .firstMatch(_regionalShortDate(verified).pattern ?? '')
                    ?.group(1) ??
                '/'
          : '/',
      uses1904Dates: uses1904Dates,
    );
  }

  /// Returns the borders in a differential style such as a table border.
  SmlCellBorders? differentialBordersAt(int id) =>
      id >= 0 && id < _dxfBorders.length ? _dxfBorders[id] : null;

  /// Returns the visible borders associated with a native cell style.
  SmlCellBorders? bordersAt(int styleIndex) {
    if (styleIndex < 0) return null;
    final id = _borderIdAt(styleIndex);
    if (id < 0 || id >= _borders.length) return null;
    final edges = _borders[id];
    if (edges.left == null &&
        edges.top == null &&
        edges.right == null &&
        edges.bottom == null) {
      return null;
    }
    return edges;
  }

  /// wrapAt API.
  bool wrapAt(int styleIndex) {
    if (styleIndex < 0 || styleIndex >= cellXfsWrap.length) return false;
    return cellXfsWrap[styleIndex];
  }

  /// alignAt API.
  SmlHAlign alignAt(int styleIndex) {
    if (styleIndex >= 0 && styleIndex < cellXfsAlign.length) {
      return cellXfsAlign[styleIndex];
    }
    return SmlHAlign.general;
  }

  /// Whether this style explicitly justifies wrapped lines in the worksheet.
  bool isJustifiedAt(int styleIndex) {
    var index = styleIndex;
    while (index >= _horizontalJustification.length) {
      final base = _xfBases[index];
      if (base == null || alignAt(index) != SmlHAlign.general) return false;
      index = base;
    }
    return index >= 0 && _horizontalJustification[index];
  }

  /// Authored vertical placement, including styles derived by unrelated edits.
  SmlVAlign? verticalAlignAt(int styleIndex) =>
      switch (_verticalAlignmentNameAt(styleIndex)) {
        'top' => SmlVAlign.top,
        'center' => SmlVAlign.center,
        'bottom' => SmlVAlign.bottom,
        _ => null,
      };

  String? _verticalAlignmentNameAt(int styleIndex) {
    var index = styleIndex;
    while (true) {
      final authored = _xfVerticals[index];
      if (authored != null) return authored.isEmpty ? null : authored;
      if (index < 0) return null;
      if (index < _verticalAlignments.length) return _verticalAlignments[index];
      final base = _xfBases[index];
      if (base == null) return null;
      index = base;
    }
  }

  /// Border id selected by a cell xf, following styles derived by edits.
  /// A font/fill edit can derive several xfs from the same native style.
  int _borderIdAt(int styleIndex) {
    var index = styleIndex;
    while (true) {
      final authored = _xfBorderIds[index];
      if (authored != null) return authored;
      if (index >= 0 && index < _cellXfsBorderIds.length) {
        return _cellXfsBorderIds[index];
      }
      final base = _xfBases[index];
      if (base == null) return 0;
      index = base;
    }
  }

  /// Authored border lines of a cell style by side (left/right/top/bottom),
  /// including native styles such as dashed lines.
  Map<String, SmlBorderLine> borderLinesAt(int styleIndex) {
    if (styleIndex < 0) return const {};
    final id = _borderIdAt(styleIndex);
    return id >= 0 && id < _borderLines.length
        ? Map.unmodifiable(_borderLines[id])
        : const {};
  }

  /// The signed angle of the worksheet label, positive counterclockwise.
  int textRotationAt(int styleIndex) {
    var index = styleIndex;
    while (index >= _textRotations.length) {
      if (_xfRotations[index] case final angle?) return angle;
      final base = _xfBases[index];
      if (base == null) return 0;
      index = base;
    }
    return index < 0 ? 0 : _textRotations[index];
  }

  /// Authored cell indent in three-space levels.
  int indentationAt(int styleIndex) {
    var index = styleIndex;
    while (index >= _indentations.length) {
      if (_xfIndents[index] case final indent?) return indent;
      final base = _xfBases[index];
      if (base == null) return 0;
      index = base;
    }
    return index < 0 ? 0 : _indentations[index];
  }

  /// Whether a protected sheet keeps the cells of this style from changing.
  bool lockedAt(int styleIndex) {
    var index = styleIndex;
    while (index >= _locks.length) {
      if (_xfLocks[index] case final locked?) return locked;
      final base = _xfBases[index];
      if (base == null) return true;
      index = base;
    }
    return index < 0 || _locks[index];
  }

  /// fillAt API.
  String fillAt(int styleIndex) {
    if (styleIndex < 0 || styleIndex >= cellXfsFillId.length) {
      return '';
    }
    final int id = cellXfsFillId[styleIndex];
    if (id < 0 || id >= fillRgbs.length) {
      return '';
    }
    return fillRgbs[id];
  }

  /// Returns the colors of the imported 12.5% gray stipple, when applied.
  ({String foreground, String background})? gray125At(int styleIndex) {
    if (styleIndex < 0 || styleIndex >= cellXfsFillId.length) return null;
    return _gray125Fills[cellXfsFillId[styleIndex]];
  }

  /// Returns a supported hatch or gradient from the imported style.
  SmlNativeCellFill? nativeCellFillAt(int styleIndex) {
    if (styleIndex < 0 || styleIndex >= cellXfsFillId.length) return null;
    return _nativeCellFills[cellXfsFillId[styleIndex]];
  }

  /// fontAt API.
  String fontAt(int styleIndex) {
    if (styleIndex < 0 || styleIndex >= cellXfsFontId.length) {
      return '';
    }
    final int id = cellXfsFontId[styleIndex];
    if (id < 0 || id >= fontRgbs.length) {
      return '';
    }
    return fontRgbs[id];
  }

  /// boldAt API.
  bool boldAt(int styleIndex) {
    if (styleIndex < 0 || styleIndex >= cellXfsFontId.length) {
      return false;
    }
    final int id = cellXfsFontId[styleIndex];
    if (id < 0 || id >= fontBolds.length) {
      return false;
    }
    return fontBolds[id];
  }

  /// sizeAt API.
  double sizeAt(int styleIndex) {
    if (styleIndex < 0 || styleIndex >= cellXfsFontId.length) {
      return 11;
    }
    final int id = cellXfsFontId[styleIndex];
    if (id < 0 || id >= fontSizes.length) {
      return 11;
    }
    return fontSizes[id];
  }

  /// xfForAlign API.
  int xfForAlign(SmlHAlign align) => xfFor(align: align);

  String _familyOf(int id) {
    final XmlElement? font = _nativeFontById(id);
    if (font != null) {
      final scheme = font
          .firstChild('scheme', namespaceUri: font.namespaceUri)
          ?.getAttribute('val', namespaceUri: '');
      final resolved =
          themeFontFamilies[scheme] ??
          font
              .firstChild('name', namespaceUri: font.namespaceUri)
              ?.getAttribute('val', namespaceUri: '');
      if (resolved != null && resolved.isNotEmpty) return resolved;
    }
    if (id >= 0 && id < fontFamilies.length) return fontFamilies[id];
    return 'Calibri';
  }

  XmlElement? _nativeFontById(int id) {
    final visited = <int>{};
    while (_fontBases.containsKey(id)) {
      if (!visited.add(id)) return null;
      id = _fontBases[id]!;
    }
    final root = _source?.root;
    final fonts = _sourceFonts ??=
        root
            ?.firstChild('fonts', namespaceUri: root.namespaceUri)
            ?.childrenNamed('font', namespaceUri: root.namespaceUri)
            .toList() ??
        [];
    return id >= 0 && id < fonts.length ? fonts[id] : null;
  }

  /// Family retained in the native cell font, with major/minor theme faces
  /// resolved. Null means the model has no declared family; it is not a claim
  /// that the host's platform default has the source font's metrics.
  String? familyAt(int styleIndex) {
    if (styleIndex < 0 || styleIndex >= cellXfsFontId.length) return null;
    final font = _nativeFontAt(styleIndex);
    if (font == null) {
      return _familyOf(cellXfsFontId[styleIndex]);
    }
    final scheme = font
        .firstChild('scheme', namespaceUri: font.namespaceUri)
        ?.getAttribute('val', namespaceUri: '');
    final family =
        themeFontFamilies[scheme] ??
        font
            .firstChild('name', namespaceUri: font.namespaceUri)
            ?.getAttribute('val', namespaceUri: '');
    // Sparse font records can specify only an emphasis such as bold.
    // Excel uses the Normal face when the record omits its own family.
    return family == null || family.isEmpty ? normalFont?.family : family;
  }

  /// Italic from the retained native font. Scalar cell edits keep these source
  /// attributes, so a derived style follows its font base without rewriting it.
  bool italicAt(int styleIndex) {
    if (styleIndex < 0 || styleIndex >= cellXfsFontId.length) return false;
    return _italicOfFont(cellXfsFontId[styleIndex]);
  }

  /// Italic of font [id]: an authored override, else the native base font.
  bool _italicOfFont(int id) {
    final start = id;
    final visited = <int>{};
    while (true) {
      final override = _fontItalics[id];
      if (override != null) return override;
      final base = _fontBases[id];
      if (base == null) break;
      if (!visited.add(id)) return false;
      id = base;
    }
    final font = _nativeFontById(id);
    final value = font?.firstChild('i', namespaceUri: font.namespaceUri);
    if (value == null) {
      return start == 0 && _generatedNormalFont?.italic == true;
    }
    final enabled = value.getAttribute('val', namespaceUri: '');
    return enabled == null || enabled == '1' || enabled.toLowerCase() == 'true';
  }

  /// Underline of the cell font: an authored value, else the native font's.
  String underlineAt(int styleIndex) {
    if (styleIndex < 0 || styleIndex >= cellXfsFontId.length) return 'none';
    return _underlineOfFont(cellXfsFontId[styleIndex]);
  }

  /// Strikethrough of the cell font: an authored value, else the native one.
  bool strikeAt(int styleIndex) {
    if (styleIndex < 0 || styleIndex >= cellXfsFontId.length) return false;
    return _strikeOfFont(cellXfsFontId[styleIndex]);
  }

  String _underlineOfFont(int id) {
    var current = id;
    while (true) {
      final authored = _fontUnderlines[current];
      if (authored != null) return authored;
      final base = _fontBases[current];
      if (base == null) break;
      current = base;
    }
    final font = _nativeFontById(current);
    final underline = font?.firstChild('u', namespaceUri: font.namespaceUri);
    if (underline == null) return 'none';
    return underline.getAttribute('val', namespaceUri: '') ?? 'single';
  }

  XmlElement? _nativeFontAt(int styleIndex) {
    if (styleIndex < 0 || styleIndex >= cellXfsFontId.length) return null;
    return _nativeFontById(cellXfsFontId[styleIndex]);
  }

  bool _strikeOfFont(int id) {
    var current = id;
    while (true) {
      final authored = _fontStrikes[current];
      if (authored != null) return authored;
      final base = _fontBases[current];
      if (base == null) break;
      current = base;
    }
    final font = _nativeFontById(current);
    final strike = font?.firstChild('strike', namespaceUri: font.namespaceUri);
    if (strike == null) return false;
    final enabled = strike.getAttribute('val', namespaceUri: '');
    return enabled == null || enabled == '1' || enabled.toLowerCase() == 'true';
  }

  /// Registers a format code and returns its `.xlsx` number-format id.
  ///
  /// Custom codes start at 164; built-in codes already in the map keep their
  /// ids. This is the authoring counterpart to [format].
  int numFmtId(String code) {
    final String trimmed = code.trim();
    if (trimmed.isEmpty || trimmed == 'General') return 0;
    for (final entry in numFmts.entries) {
      if (entry.value == trimmed) return entry.key;
    }
    var id = 164;
    while (numFmts.containsKey(id)) {
      id++;
    }
    numFmts[id] = trimmed;
    return id;
  }

  /// xfFor API.
  int xfFor({
    SmlHAlign align = SmlHAlign.general,
    String fillRgb = '',
    bool fillColorExplicit = false,
    String fontRgb = '',
    bool fontColorExplicit = false,
    bool bold = false,
    double size = 11,
    String fontFamily = '',
    int? baseStyleIndex,
    String? numFmtCode,
    bool? wrapText,
    bool? italic,
  }) {
    if (cellXfsAlign.isEmpty) {
      cellXfsNumFmt.add(0);
      cellXfsAlign.add(SmlHAlign.general);
      cellXfsFillId.add(0);
      cellXfsFontId.add(0);
    }
    if (fillRgbs.isEmpty) {
      fillRgbs.addAll(<String>['', '']);
    }
    if (fontRgbs.isEmpty) {
      fontRgbs.add('');
      fontBolds.add(false);
      fontSizes.add(11);
    }
    while (cellXfsWrap.length < cellXfsAlign.length) {
      cellXfsWrap.add(false);
    }
    final int? base =
        baseStyleIndex != null &&
            baseStyleIndex >= 0 &&
            baseStyleIndex < cellXfsAlign.length
        ? baseStyleIndex
        : null;
    final String desiredFamily = fontFamily.isEmpty
        ? (base == null ? 'Calibri' : _familyOf(cellXfsFontId[base]))
        : fontFamily;
    final bool desiredWrap =
        wrapText ?? (base == null ? false : cellXfsWrap[base]);
    final int? desiredFormat = numFmtCode == null
        ? (base == null ? null : cellXfsNumFmt[base])
        : numFmtId(numFmtCode);
    final String fill = normalizeRgb(fillRgb);
    final String font = normalizeRgb(fontRgb);
    final explicitFill =
        base != null &&
        fillColorExplicit &&
        !_hasDirectFill(cellXfsFillId[base], fill);
    final explicitColor =
        base != null && fontColorExplicit && !_hasDirectFontColor(base, font);
    if (base != null &&
        !explicitFill &&
        !explicitColor &&
        alignAt(base) == align &&
        fillAt(base) == fill &&
        fontAt(base) == font &&
        boldAt(base) == bold &&
        sizeAt(base) == size &&
        (wrapText == null || cellXfsWrap[base] == desiredWrap) &&
        (italic == null || italicAt(base) == italic) &&
        _familyOf(cellXfsFontId[base]) == desiredFamily &&
        (desiredFormat == null || cellXfsNumFmt[base] == desiredFormat)) {
      return base;
    }
    // The modeled RGB is not a fill's identity: gradients may have no scalar
    // color, and patterns/theme colors may share an RGB with a different fill.
    // Unrelated font/alignment edits must retain the original native fill.
    final int fillId = base != null && !explicitFill && fillAt(base) == fill
        ? cellXfsFillId[base]
        : _fillId(fill);
    final int? baseFont = base == null ? null : cellXfsFontId[base];
    final int fontId;
    final italicChanged =
        baseFont != null && italic != null && _italicOfFont(baseFont) != italic;
    if (baseFont != null &&
        (explicitColor ||
            italicChanged ||
            fontRgbs[baseFont] != font ||
            fontBolds[baseFont] != bold ||
            fontSizes[baseFont] != size ||
            _familyOf(baseFont) != desiredFamily)) {
      fontId = fontRgbs.length;
      fontRgbs.add(font);
      fontBolds.add(bold);
      fontSizes.add(size);
      fontFamilies.add(desiredFamily);
      _fontBases[fontId] = baseFont;
      if (explicitColor) _explicitFontColors.add(fontId);
      if (italicChanged) _fontItalics[fontId] = italic;
    } else {
      fontId =
          baseFont ??
          _fontId(
            rgb: font,
            bold: bold,
            size: size,
            family: desiredFamily,
            italic: italic ?? false,
          );
    }

    for (int i = 0; i < cellXfsAlign.length; i++) {
      final int xfFill = i < cellXfsFillId.length ? cellXfsFillId[i] : 0;
      final int xfFont = i < cellXfsFontId.length ? cellXfsFontId[i] : 0;
      final int xfFormat = i < cellXfsNumFmt.length ? cellXfsNumFmt[i] : 0;
      if (base == null &&
          cellXfsAlign[i] == align &&
          _verticalAlignmentNameAt(i) == null &&
          _borderIdAt(i) == 0 &&
          textRotationAt(i) == 0 &&
          indentationAt(i) == 0 &&
          lockedAt(i) &&
          xfFill == fillId &&
          xfFont == fontId &&
          cellXfsWrap[i] == desiredWrap &&
          (desiredFormat == null || xfFormat == desiredFormat)) {
        return i;
      }
    }
    if (base != null) _xfBases[cellXfsAlign.length] = base;
    while (cellXfsWrap.length < cellXfsAlign.length) {
      cellXfsWrap.add(false);
    }
    cellXfsWrap.add(desiredWrap);
    cellXfsNumFmt.add(
      desiredFormat ?? (base == null ? 0 : cellXfsNumFmt[base]),
    );
    cellXfsAlign.add(align);
    cellXfsFillId.add(fillId);
    cellXfsFontId.add(fontId);
    return cellXfsAlign.length - 1;
  }

  /// Derives a cell xf from [styleIndex] with authored borders, vertical
  /// alignment, underline (`none`, `single`, `double`), strikethrough, text
  /// rotation in degrees, indentation or protection.
  ///
  /// [borders] maps a side of [smlBorderSides] to its new line, or to null to
  /// remove it; unmentioned sides and all other properties are inherited, so
  /// the result merges with the cell's existing native style. Equal requests
  /// share one derived xf.
  int xfWithDecorations(
    int styleIndex, {
    Map<String, SmlBorderLine?> borders = const {},
    SmlVAlign? vertical,
    String? underline,
    bool? strike,
    int? rotation,
    int? indent,
    bool? locked,
  }) {
    if (cellXfsAlign.isEmpty) xfFor();
    final base = styleIndex >= 0 && styleIndex < cellXfsAlign.length
        ? styleIndex
        : 0;
    final baseBorder = _borderIdAt(base);
    var borderId = baseBorder;
    if (borders.isNotEmpty) {
      final lines = <String, SmlBorderLine>{
        if (baseBorder >= 0 && baseBorder < _borderLines.length)
          ..._borderLines[baseBorder],
      };
      for (final MapEntry(key: side, value: line) in borders.entries) {
        if (!smlBorderSides.contains(side)) {
          throw ArgumentError.value(side, 'borders', 'Unknown border side');
        }
        if (line == null) {
          lines.remove(side);
        } else {
          lines[side] = (style: line.style, color: normalizeRgb(line.color));
        }
      }
      borderId = _borderIdFor(lines);
    }
    final baseVertical = _verticalAlignmentNameAt(base);
    final verticalName = vertical?.name ?? baseVertical;
    final baseFont = base < cellXfsFontId.length ? cellXfsFontId[base] : 0;
    final baseUnderline = _underlineOfFont(baseFont);
    final baseStrike = _strikeOfFont(baseFont);
    final desiredUnderline = underline ?? baseUnderline;
    final desiredStrike = strike ?? baseStrike;
    var fontId = baseFont;
    if (desiredUnderline != baseUnderline || desiredStrike != baseStrike) {
      fontId = _decoratedFonts['$baseFont|$desiredUnderline|$desiredStrike'] ??=
          _deriveFont(baseFont, desiredUnderline, desiredStrike);
    }
    final angle = rotation?.clamp(-90, 90) ?? textRotationAt(base);
    final desiredIndent = indent?.clamp(0, 250) ?? indentationAt(base);
    final desiredLock = locked ?? lockedAt(base);
    if (borderId == baseBorder &&
        verticalName == baseVertical &&
        angle == textRotationAt(base) &&
        desiredIndent == indentationAt(base) &&
        desiredLock == lockedAt(base) &&
        fontId == baseFont) {
      return base;
    }
    final key =
        '$base|$borderId|$verticalName|$fontId|$angle|$desiredIndent|'
        '$desiredLock';
    return _decoratedXfs[key] ??= () {
      final index = cellXfsAlign.length;
      while (cellXfsWrap.length < index) {
        cellXfsWrap.add(false);
      }
      _xfBases[index] = base;
      cellXfsWrap.add(cellXfsWrap[base]);
      cellXfsNumFmt.add(base < cellXfsNumFmt.length ? cellXfsNumFmt[base] : 0);
      cellXfsAlign.add(cellXfsAlign[base]);
      cellXfsFillId.add(base < cellXfsFillId.length ? cellXfsFillId[base] : 0);
      cellXfsFontId.add(fontId);
      if (borderId != baseBorder) _xfBorderIds[index] = borderId;
      if (verticalName != baseVertical) {
        _xfVerticals[index] = verticalName ?? '';
      }
      _xfRotations[index] = angle;
      _xfIndents[index] = desiredIndent;
      _xfLocks[index] = desiredLock;
      return index;
    }();
  }

  int _deriveFont(int baseFont, String underline, bool strike) {
    final id = fontRgbs.length;
    while (fontBolds.length < id) {
      fontBolds.add(false);
    }
    while (fontSizes.length < id) {
      fontSizes.add(11);
    }
    while (fontFamilies.length < id) {
      fontFamilies.add('Calibri');
    }
    fontRgbs.add(fontRgbs[baseFont]);
    fontBolds.add(fontBolds[baseFont]);
    fontSizes.add(fontSizes[baseFont]);
    fontFamilies.add(_familyOf(baseFont));
    _fontBases[id] = baseFont;
    _fontUnderlines[id] = underline;
    _fontStrikes[id] = strike;
    return id;
  }

  int _borderIdFor(Map<String, SmlBorderLine> lines) {
    if (_borderLines.isEmpty) {
      _borders.add((left: null, top: null, right: null, bottom: null));
      _borderLines.add(const {});
    }
    bool same(Map<String, SmlBorderLine> other) =>
        other.length == lines.length &&
        lines.entries.every((entry) => other[entry.key] == entry.value);
    if (lines.isEmpty && _borderLines.first.isEmpty) return 0;
    // Native borders may carry diagonals or theme colors beyond the modeled
    // lines, so only authored entries are reused.
    for (var i = _parsedBorderCount; i < _borderLines.length; i++) {
      if (same(_borderLines[i])) return i;
    }
    SmlBorderEdge? edge(String side) {
      final line = lines[side];
      final width = switch (line?.style) {
        'hair' => 0.35,
        'thin' => 0.75,
        'double' => 1.0,
        'medium' => 1.5,
        'thick' => 2.25,
        _ => null,
      };
      if (line == null || width == null) return null;
      return (
        color: line.color.isEmpty ? '000000' : line.color,
        widthPoints: width,
        isDouble: line.style == 'double',
      );
    }

    _borders.add((
      left: edge('left'),
      top: edge('top'),
      right: edge('right'),
      bottom: edge('bottom'),
    ));
    _borderLines.add(Map.unmodifiable(lines));
    return _borderLines.length - 1;
  }

  String _borderXml(Map<String, SmlBorderLine> lines) {
    final buf = StringBuffer('<border>');
    for (final side in smlBorderSides) {
      final line = lines[side];
      if (line == null) {
        buf.write('<$side/>');
      } else {
        final color = line.color.isEmpty ? '000000' : line.color;
        buf.write(
          '<$side style="${_escapeFormatCode(line.style)}">'
          '<color rgb="FF$color"/></$side>',
        );
      }
    }
    buf.write('<diagonal/></border>');
    return buf.toString();
  }

  bool _hasDirectFontColor(int styleIndex, String rgb) {
    var id = cellXfsFontId[styleIndex];
    while (_fontBases.containsKey(id)) {
      final base = _fontBases[id]!;
      if (_explicitFontColors.contains(id) || fontRgbs[id] != fontRgbs[base]) {
        return fontRgbs[id] == rgb;
      }
      id = base;
    }
    final root = _source?.root;
    final fonts = root
        ?.firstChild('fonts', namespaceUri: root.namespaceUri)
        ?.childrenNamed('font', namespaceUri: root.namespaceUri);
    // Newly authored fonts are already written using direct colors.
    if (fonts == null || id < 0 || id >= fonts.length) return true;
    final color = fonts[id].firstChild(
      'color',
      namespaceUri: root!.namespaceUri,
    );
    if (color == null) return rgb.isEmpty;
    if (_attribute(color, 'theme') != null ||
        _attribute(color, 'indexed') != null ||
        _attribute(color, 'tint') != null ||
        _attribute(color, 'auto') != null) {
      return false;
    }
    return normalizeRgb(_attribute(color, 'rgb') ?? '') == rgb;
  }

  int _fontId({
    required String rgb,
    required bool bold,
    required double size,
    String family = 'Calibri',
    bool italic = false,
  }) {
    final int n = fontRgbs.length;
    while (fontBolds.length < n) {
      fontBolds.add(false);
    }
    while (fontSizes.length < n) {
      fontSizes.add(11);
    }
    while (fontFamilies.length < n) {
      fontFamilies.add('Calibri');
    }
    for (int i = 0; i < n; i++) {
      if (fontRgbs[i] == rgb &&
          fontBolds[i] == bold &&
          fontSizes[i] == size &&
          fontFamilies[i] == family &&
          _italicOfFont(i) == italic &&
          _underlineOfFont(i) == 'none' &&
          !_strikeOfFont(i)) {
        return i;
      }
    }
    fontRgbs.add(rgb);
    fontBolds.add(bold);
    fontSizes.add(size);
    fontFamilies.add(family);
    if (italic != _italicOfFont(fontRgbs.length - 1)) {
      _fontItalics[fontRgbs.length - 1] = italic;
    }
    return fontRgbs.length - 1;
  }

  int _fillId(String rgb) {
    for (int i = 0; i < fillRgbs.length; i++) {
      // A solid-color command must not accidentally select a native pattern,
      // gradient or theme/indexed color that merely resolves to the same RGB.
      if (fillRgbs[i] == rgb && _hasDirectFill(i, rgb)) {
        return i;
      }
    }
    // The generated second empty fill is the required gray125 placeholder,
    // never the target of an explicit no-fill command.
    if (rgb.isEmpty && fillRgbs.length == 1) fillRgbs.add('');
    fillRgbs.add(rgb);
    return fillRgbs.length - 1;
  }

  bool _hasDirectFill(int id, String rgb) {
    if (id < 0 || id >= fillRgbs.length) return false;
    final root = _source?.root;
    final fills = _sourceFills ??=
        root
            ?.firstChild('fills', namespaceUri: root.namespaceUri)
            ?.childrenNamed('fill', namespaceUri: root.namespaceUri)
            .toList() ??
        [];
    if (id >= fills.length) {
      // Newly generated fills are direct solid colors, no fill, or gray125.
      return fillRgbs[id] == rgb && !(id == 1 && rgb.isEmpty);
    }
    final fill = fills[id];
    if (fill.firstChild('gradientFill', namespaceUri: fill.namespaceUri) !=
        null) {
      return false;
    }
    final pattern = fill.firstChild(
      'patternFill',
      namespaceUri: fill.namespaceUri,
    );
    final type = pattern == null ? 'none' : _attribute(pattern, 'patternType');
    if (rgb.isEmpty) return type == null || type == 'none';
    if (type != 'solid') return false;
    final color = pattern!.firstChild(
      'fgColor',
      namespaceUri: fill.namespaceUri,
    );
    if (color == null) return false;
    if (const [
      'theme',
      'indexed',
      'tint',
      'auto',
    ].any((name) => _attribute(color, name) != null)) {
      return false;
    }
    return normalizeRgb(_attribute(color, 'rgb') ?? '') == rgb;
  }

  /// parseHAlign API.
  static SmlHAlign parseHAlign(String? raw) {
    return switch (raw) {
      'center' => SmlHAlign.center,
      'left' => SmlHAlign.left,
      'right' => SmlHAlign.right,
      _ => SmlHAlign.general,
    };
  }

  /// hAlignName API.
  static String hAlignName(SmlHAlign align) {
    return switch (align) {
      SmlHAlign.center => 'center',
      SmlHAlign.left => 'left',
      SmlHAlign.right => 'right',
      SmlHAlign.general => 'general',
    };
  }

  /// Minimal `styles.xml` that preserves number formats, fill, and alignment.
  String toXml({List<({String fillRgb, String fontRgb})> dxfs = const []}) {
    if (fillRgbs.isEmpty) {
      fillRgbs.addAll(<String>['', '']);
    }
    if (fontRgbs.isEmpty) {
      fontRgbs.add('');
      fontBolds.add(false);
      fontSizes.add(11);
    }
    while (fontBolds.length < fontRgbs.length) {
      fontBolds.add(false);
    }
    while (fontSizes.length < fontRgbs.length) {
      fontSizes.add(11);
    }
    while (fontFamilies.length < fontRgbs.length) {
      fontFamilies.add('Calibri');
    }
    while (cellXfsWrap.length < cellXfsAlign.length) {
      cellXfsWrap.add(false);
    }
    final StringBuffer buf = StringBuffer(
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">',
    );
    // Only formats a cell xf actually selects need authoring. Built-in and
    // unused source formats stay exactly as the native stylesheet left them.
    final referenced = cellXfsNumFmt.toSet();
    final customFormats =
        numFmts.entries
            .where(
              (entry) =>
                  entry.key >= 164 &&
                  entry.value.trim().isNotEmpty &&
                  referenced.contains(entry.key),
            )
            .toList()
          ..sort((a, b) => a.key.compareTo(b.key));
    if (customFormats.isNotEmpty) {
      buf.write('<numFmts count="${customFormats.length}">');
      for (final entry in customFormats) {
        buf.write(
          '<numFmt numFmtId="${entry.key}" '
          'formatCode="${_escapeFormatCode(entry.value)}"/>',
        );
      }
      buf.write('</numFmts>');
    }
    buf.write('<fonts count="${fontRgbs.length}">');
    for (int i = 0; i < fontRgbs.length; i++) {
      final String font = fontRgbs[i];
      final bool bold = fontBolds[i];
      final String size = fontSizes[i].toString();
      buf.write('<font>');
      if (bold) {
        buf.write('<b/>');
      }
      if (_italicOfFont(i)) {
        buf.write('<i/>');
      }
      if (_strikeOfFont(i)) {
        buf.write('<strike/>');
      }
      final underline = _underlineOfFont(i);
      if (underline != 'none') {
        buf.write(
          underline == 'single'
              ? '<u/>'
              : '<u val="${_escapeFormatCode(underline)}"/>',
        );
      }
      buf.write('<sz val="$size"/>');
      if (font.isNotEmpty) {
        buf.write('<color rgb="FF$font"/>');
      }
      buf.write('<name val="${_escapeFormatCode(fontFamilies[i])}"/>');
      buf.write('</font>');
    }
    buf.write('</fonts><fills count="${fillRgbs.length}">');
    for (int i = 0; i < fillRgbs.length; i++) {
      final String rgb = fillRgbs[i];
      if (i == 1 && rgb.isEmpty) {
        buf.write('<fill><patternFill patternType="gray125"/></fill>');
      } else if (rgb.isEmpty) {
        buf.write('<fill><patternFill patternType="none"/></fill>');
      } else {
        buf.write(
          '<fill><patternFill patternType="solid">'
          '<fgColor rgb="FF$rgb"/></patternFill></fill>',
        );
      }
    }
    buf.write('</fills>');
    if (_borderLines.isEmpty) {
      buf.write(
        '<borders count="1">'
        '<border><left/><right/><top/><bottom/><diagonal/></border></borders>',
      );
    } else {
      buf.write('<borders count="${_borderLines.length}">');
      for (final lines in _borderLines) {
        buf.write(_borderXml(lines));
      }
      buf.write('</borders>');
    }
    buf.write(
      '<cellStyleXfs count="1">'
      '<xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>'
      '</cellStyleXfs>'
      '<cellXfs count="${cellXfsAlign.length}">',
    );
    for (int i = 0; i < cellXfsAlign.length; i++) {
      final int numFmtId = i < cellXfsNumFmt.length ? cellXfsNumFmt[i] : 0;
      final int fillId = i < cellXfsFillId.length ? cellXfsFillId[i] : 0;
      final int fontId = i < cellXfsFontId.length ? cellXfsFontId[i] : 0;
      final SmlHAlign align = cellXfsAlign[i];
      final borderId = _borderIdAt(i);
      buf.write(
        '<xf numFmtId="$numFmtId" fontId="$fontId" fillId="$fillId" '
        'borderId="$borderId" xfId="0"',
      );
      if (fillId > 0) {
        buf.write(' applyFill="1"');
      }
      if (fontId > 0) {
        buf.write(' applyFont="1"');
      }
      if (borderId > 0) {
        buf.write(' applyBorder="1"');
      }
      final wrap = i < cellXfsWrap.length && cellXfsWrap[i];
      final vertical = _verticalAlignmentNameAt(i);
      final angle = textRotationAt(i);
      final indent = indentationAt(i);
      final locked = lockedAt(i);
      if (!locked) buf.write(' applyProtection="1"');
      final protection = locked ? '' : '<protection locked="0"/>';
      if (align != SmlHAlign.general ||
          wrap ||
          vertical != null ||
          angle != 0 ||
          indent != 0) {
        buf.write(' applyAlignment="1">');
        final attrs = <String>[
          if (align != SmlHAlign.general) 'horizontal="${hAlignName(align)}"',
          if (vertical != null) 'vertical="$vertical"',
          if (angle != 0) 'textRotation="${angle < 0 ? 90 - angle : angle}"',
          if (wrap) 'wrapText="1"',
          if (indent != 0) 'indent="$indent"',
        ];
        buf.write('<alignment ${attrs.join(' ')}/>$protection</xf>');
      } else {
        buf.write(locked ? '/>' : '>$protection</xf>');
      }
    }
    buf.write('</cellXfs>');
    // Without its name, other programs do not take the font of the first format
    // for that of all cells.
    buf.write(
      '<cellStyles count="1">'
      '<cellStyle name="Normal" xfId="0" builtinId="0"/>'
      '</cellStyles>',
    );
    if (dxfs.isNotEmpty) {
      buf.write('<dxfs count="${dxfs.length}">');
      for (final dxf in dxfs) {
        buf.write('<dxf>');
        if (dxf.fontRgb.isNotEmpty) {
          buf.write('<font><color rgb="FF${dxf.fontRgb}"/></font>');
        }
        if (dxf.fillRgb.isNotEmpty) {
          buf.write(
            '<fill><patternFill>'
            '<bgColor rgb="FF${dxf.fillRgb}"/></patternFill></fill>',
          );
        }
        buf.write('</dxf>');
      }
      buf.write('</dxfs>');
    }
    buf.write('</styleSheet>');
    final generated = XmlDocument.parse(buf.toString());
    if (_source == null) {
      _orderFonts(generated);
      return generated.toXmlString();
    }
    final result = XmlDocument.parse(_source!.toXmlString());
    final root = result.root!;
    final namespace = root.namespaceUri;
    // Authored custom formats must be added to the native collection: the
    // generated xf may reference an id the source stylesheet has never seen.
    if (customFormats.isNotEmpty) {
      XmlElement? formats = root.firstChild('numFmts', namespaceUri: namespace);
      if (formats == null) {
        formats = XmlElement(localName: 'numFmts', namespaceUri: namespace);
        _insertStyleCollection(root, formats);
      }
      final existing = <int>{
        for (final entry in formats.childrenNamed(
          'numFmt',
          namespaceUri: namespace,
        ))
          int.tryParse(_attribute(entry, 'numFmtId') ?? '') ?? -1,
      };
      for (final entry in customFormats) {
        if (existing.contains(entry.key)) continue;
        final element = XmlElement(
          localName: 'numFmt',
          namespaceUri: namespace,
        );
        _setAttribute(element, 'numFmtId', '${entry.key}');
        _setAttribute(element, 'formatCode', entry.value);
        formats.addChild(element);
      }
      _setAttribute(formats, 'count', '${formats.childElements.length}');
    }
    for (final (name, entryName) in [
      ('fonts', 'font'),
      ('fills', 'fill'),
      if (_borderLines.length > _parsedBorderCount) ('borders', 'border'),
      ('cellXfs', 'xf'),
    ]) {
      final old = root.firstChild(name, namespaceUri: namespace);
      final fresh = generated.root!.firstChild(
        name,
        namespaceUri: generated.root!.namespaceUri,
      )!;
      if (old == null) {
        _insertStyleCollection(root, _generatedCopy(fresh, namespace));
        continue;
      }
      final oldEntries = old
          .childrenNamed(entryName, namespaceUri: namespace)
          .toList();
      final generatedEntries = fresh.childrenNamed(
        entryName,
        namespaceUri: fresh.namespaceUri,
      );
      for (int i = oldEntries.length; i < generatedEntries.length; i++) {
        XmlElement entry = _generatedCopy(generatedEntries[i], namespace);
        final base = name == 'fonts'
            ? _fontBases[i]
            : name == 'cellXfs'
            ? _xfBases[i]
            : null;
        if (base != null && base >= 0 && base < oldEntries.length) {
          final template = oldEntries[base].copy();
          if (name == 'fonts') {
            // A bold edit must not materialize a theme color as fixed RGB or
            // replace an imported size/property which the user did not edit.
            final changed = <String>[
              if (fontBolds[i] != fontBolds[base]) 'b',
              if (_italicOfFont(i) != _italicOfFont(base)) 'i',
              if (fontSizes[i] != fontSizes[base]) 'sz',
              if (_explicitFontColors.contains(i) ||
                  fontRgbs[i] != fontRgbs[base])
                'color',
              if (_familyOf(i) != _familyOf(base)) 'name',
              if (_strikeOfFont(i) != _strikeOfFont(base)) 'strike',
              if (_underlineOfFont(i) != _underlineOfFont(base)) 'u',
            ];
            for (final key in changed) {
              final previous = template.firstChild(
                key,
                namespaceUri: namespace,
              );
              final replacement = entry.firstChild(
                key,
                namespaceUri: namespace,
              );
              if (previous != null &&
                  (replacement != null || key == 'b' || key == 'i')) {
                // Preserve extension attributes and children attached to the
                // property which is changing, as well as unrelated properties.
                final attributes = key == 'color'
                    ? const ['rgb', 'theme', 'indexed', 'tint', 'auto']
                    : const ['val'];
                previous.attributes.removeWhere(
                  (attribute) =>
                      attribute.prefix.isEmpty &&
                      attribute.namespaceUri.isEmpty &&
                      attributes.contains(attribute.localName),
                );
                if (replacement == null) {
                  _setAttribute(previous, 'val', '0');
                } else {
                  for (final attribute in replacement.attributes) {
                    if (attribute.prefix.isEmpty &&
                        attribute.namespaceUri.isEmpty &&
                        attributes.contains(attribute.localName)) {
                      _setAttribute(
                        previous,
                        attribute.localName,
                        attribute.value,
                      );
                    }
                  }
                }
              } else if (replacement != null) {
                template.addChild(_generatedCopy(replacement, namespace));
              } else {
                template.children.remove(previous);
              }
            }
            _orderFontChildren(template);
          } else {
            if (cellXfsFontId[i] != cellXfsFontId[base]) {
              _setAttribute(template, 'fontId', '${cellXfsFontId[i]}');
              _setAttribute(template, 'applyFont', '1');
            }
            if (cellXfsFillId[i] != cellXfsFillId[base]) {
              _setAttribute(template, 'fillId', '${cellXfsFillId[i]}');
              _setAttribute(template, 'applyFill', '1');
            }
            if (cellXfsNumFmt[i] != cellXfsNumFmt[base]) {
              _setAttribute(template, 'numFmtId', '${cellXfsNumFmt[i]}');
              _setAttribute(template, 'applyNumberFormat', '1');
            }
            final wrapChanged =
                cellXfsWrap[i] !=
                (base < cellXfsWrap.length ? cellXfsWrap[base] : false);
            if (cellXfsAlign[i] != cellXfsAlign[base] || wrapChanged) {
              _setAttribute(template, 'applyAlignment', '1');
              var alignment = template.firstChild(
                'alignment',
                namespaceUri: namespace,
              );
              if (alignment != null) {
                if (cellXfsAlign[i] != cellXfsAlign[base]) {
                  _setAttribute(
                    alignment,
                    'horizontal',
                    hAlignName(cellXfsAlign[i]),
                  );
                }
                if (wrapChanged) {
                  _setAttribute(
                    alignment,
                    'wrapText',
                    cellXfsWrap[i] ? '1' : '0',
                  );
                }
              } else {
                alignment = _generatedCopy(
                  XmlElement(localName: 'alignment', namespaceUri: namespace),
                  namespace,
                );
                _setAttribute(
                  alignment,
                  'horizontal',
                  hAlignName(cellXfsAlign[i]),
                );
                if (cellXfsWrap[i]) {
                  _setAttribute(alignment, 'wrapText', '1');
                }
                // CT_Xf places alignment before protection and extLst.
                final after = template.children.indexWhere(
                  (node) =>
                      node is XmlElement &&
                      node.namespaceUri == namespace &&
                      (node.localName == 'protection' ||
                          node.localName == 'extLst'),
                );
                alignment.parent = template;
                template.children.insert(
                  after < 0 ? template.children.length : after,
                  alignment,
                );
              }
              final vertical = _verticalAlignmentNameAt(base);
              if (vertical != null) {
                _setAttribute(alignment, 'vertical', vertical);
              }
            }
            final borderId = _borderIdAt(i);
            if (borderId != _borderIdAt(base)) {
              _setAttribute(template, 'borderId', '$borderId');
              _setAttribute(template, 'applyBorder', '1');
            }
            final authoredVertical = _verticalAlignmentNameAt(i);
            if (authoredVertical != _verticalAlignmentNameAt(base)) {
              _setAttribute(template, 'applyAlignment', '1');
              var alignment = template.firstChild(
                'alignment',
                namespaceUri: namespace,
              );
              if (alignment == null) {
                alignment = _generatedCopy(
                  XmlElement(localName: 'alignment', namespaceUri: namespace),
                  namespace,
                );
                if (cellXfsAlign[i] != SmlHAlign.general) {
                  _setAttribute(
                    alignment,
                    'horizontal',
                    hAlignName(cellXfsAlign[i]),
                  );
                }
                if (cellXfsWrap[i]) _setAttribute(alignment, 'wrapText', '1');
                final after = template.children.indexWhere(
                  (node) =>
                      node is XmlElement &&
                      node.namespaceUri == namespace &&
                      (node.localName == 'protection' ||
                          node.localName == 'extLst'),
                );
                alignment.parent = template;
                template.children.insert(
                  after < 0 ? template.children.length : after,
                  alignment,
                );
              }
              if (authoredVertical == null) {
                alignment.attributes.removeWhere(
                  (attribute) =>
                      attribute.localName == 'vertical' &&
                      attribute.prefix.isEmpty &&
                      attribute.namespaceUri.isEmpty,
                );
              } else {
                _setAttribute(alignment, 'vertical', authoredVertical);
              }
            }
            final angle = textRotationAt(i);
            final indent = indentationAt(i);
            if (angle != textRotationAt(base) ||
                indent != indentationAt(base)) {
              _setAttribute(template, 'applyAlignment', '1');
              final alignment = _formatChild(template, 'alignment');
              if (angle != textRotationAt(base)) {
                _setAttribute(
                  alignment,
                  'textRotation',
                  '${angle < 0 ? 90 - angle : angle}',
                );
              }
              if (indent != indentationAt(base)) {
                _setAttribute(alignment, 'indent', '$indent');
              }
            }
            if (lockedAt(i) != lockedAt(base)) {
              _setAttribute(template, 'applyProtection', '1');
              _setAttribute(
                _formatChild(template, 'protection'),
                'locked',
                lockedAt(i) ? '1' : '0',
              );
            }
          }
          entry = template;
        }
        old.addChild(entry);
        oldEntries.add(entry);
      }
      _setAttribute(old, 'count', '${oldEntries.length}');
    }
    _orderFonts(result);
    return result.toXmlString();
  }

  /// The `alignment` or `protection` of a cell format, made in its place if it
  /// has none.
  static XmlElement _formatChild(XmlElement format, String name) {
    final namespace = format.namespaceUri;
    final old = format.firstChild(name, namespaceUri: namespace);
    if (old != null) return old;
    final made = _generatedCopy(
      XmlElement(localName: name, namespaceUri: namespace),
      namespace,
    )..parent = format;
    final after = format.children.indexWhere(
      (node) =>
          node is XmlElement &&
          node.namespaceUri == namespace &&
          (node.localName == 'extLst' ||
              name == 'alignment' && node.localName == 'protection'),
    );
    format.children.insert(after < 0 ? format.children.length : after, made);
    return made;
  }

  // XmlElement's convenience accessor also matches foreign attributes unless
  // a namespace is supplied. Require an unprefixed name for native attributes;
  // namespace declarations themselves are not SpreadsheetML attributes.
  static String? _attribute(XmlElement element, String name) {
    for (final attribute in element.attributes) {
      if (attribute.localName == name &&
          attribute.prefix.isEmpty &&
          attribute.namespaceUri.isEmpty) {
        return attribute.value;
      }
    }
    return null;
  }

  static void _setAttribute(XmlElement element, String name, String value) {
    for (final attribute in element.attributes) {
      if (attribute.localName == name &&
          attribute.prefix.isEmpty &&
          attribute.namespaceUri.isEmpty) {
        attribute.value = value;
        return;
      }
    }
    element.attributes.add(XmlAttribute(localName: name, value: value));
  }

  // The XML writer emits lexical names, not namespaceUri. A generated subtree
  // needs its own default binding when inserted into a prefixed source or a
  // source whose default namespace was rebound by an extension. Binding at
  // the inserted root leaves the original prefix scopes untouched.
  static XmlElement _generatedCopy(XmlElement source, String namespace) {
    final copy = source.copy();
    void bind(XmlElement element) {
      element
        ..prefix = ''
        ..namespaceUri = namespace;
      for (final child in element.childElements) {
        bind(child);
      }
    }

    bind(copy);
    _setAttribute(copy, 'xmlns', namespace);
    return copy;
  }

  static String _escapeFormatCode(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');

  static void _insertStyleCollection(XmlElement root, XmlElement collection) {
    const order = [
      'numFmts',
      'fonts',
      'fills',
      'borders',
      'cellStyleXfs',
      'cellXfs',
      'cellStyles',
      'dxfs',
      'tableStyles',
      'colors',
      'extLst',
    ];
    final rank = order.indexOf(collection.localName);
    final after = root.children.indexWhere(
      (node) =>
          node is XmlElement &&
          node.namespaceUri == root.namespaceUri &&
          order.indexOf(node.localName) > rank,
    );
    collection.parent = root;
    root.children.insert(after < 0 ? root.children.length : after, collection);
  }

  // Some import producers emit the same properties in a non-schema order.
  // Normalize native properties without rewriting foreign extension nodes.
  static void _orderFonts(XmlDocument document) {
    final root = document.root!;
    for (final font
        in root
                .firstChild('fonts', namespaceUri: root.namespaceUri)
                ?.childrenNamed('font', namespaceUri: root.namespaceUri) ??
            <XmlElement>[]) {
      _orderFontChildren(font);
    }
  }

  static void _orderFontChildren(XmlElement font) {
    const order = <String>[
      'b',
      'i',
      'strike',
      'condense',
      'extend',
      'outline',
      'shadow',
      'u',
      'vertAlign',
      'sz',
      'color',
      'name',
      'family',
      'charset',
      'scheme',
    ];
    int rank(XmlElement node) {
      final index = order.indexOf(node.localName);
      return index < 0 ? order.length : index;
    }

    final slots = <int>[
      for (var i = 0; i < font.children.length; i++)
        if (font.children[i] case final XmlElement child)
          if (child.namespaceUri == font.namespaceUri) i,
    ];
    final children =
        <(int, XmlElement)>[
          for (final i in slots) (i, font.children[i] as XmlElement),
        ]..sort((a, b) {
          final compared = rank(a.$2).compareTo(rank(b.$2));
          return compared == 0 ? a.$1.compareTo(b.$1) : compared;
        });
    for (var i = 0; i < slots.length; i++) {
      font.children[slots[i]] = children[i].$2;
    }
  }

  /// resolveColor API.
  static String resolveColor({
    String? rgb,
    String? theme,
    String? indexed,
    String? tint,
    List<String> themeColors = const <String>[],
    List<String> indexedColors = const <String>[],
  }) {
    var hex = normalizeRgb(rgb ?? '');
    if (hex.isEmpty && theme != null) {
      final int raw = int.tryParse(theme) ?? -1;
      final int i = themeSchemeIndex(raw);
      if (i >= 0 && i < themeColors.length) {
        hex = themeColors[i];
      } else if (i >= 0 && i < _officeTheme.length) {
        hex = _officeTheme[i];
      }
    }
    if (hex.isEmpty && indexed != null) {
      final int i = int.tryParse(indexed) ?? -1;
      if (i >= 0 && i < _indexed.length) {
        hex = i < indexedColors.length ? normalizeRgb(indexedColors[i]) : '';
        if (hex.isEmpty) hex = _indexed[i];
      }
    }
    if (hex.isEmpty) {
      return '';
    }
    final double? t = double.tryParse(tint ?? '');
    if (t == null || t == 0) {
      return hex;
    }
    return applyTint(hex, t);
  }

  /// SpreadsheetML `theme=` indices swap lt/dk pairs in `clrScheme`.
  static int themeSchemeIndex(int theme) {
    return switch (theme) {
      0 => 1,
      1 => 0,
      2 => 3,
      3 => 2,
      _ => theme,
    };
  }

  /// normalizeRgb API.
  static String normalizeRgb(String raw) {
    var hex = raw.trim().toUpperCase();
    if (hex.startsWith('#')) {
      hex = hex.substring(1);
    }
    if (hex.length == 8) {
      hex = hex.substring(2);
    }
    if (hex.length != 6 || int.tryParse(hex, radix: 16) == null) {
      return '';
    }
    return hex;
  }

  /// Applies SpreadsheetML tint in Excel's integer HLS colour space.
  static String applyTint(String rgb, double tint) {
    if (!tint.isFinite || tint == 0) return rgb;
    const hlsMax = 240;
    const channelMax = 255;
    final value = int.parse(rgb, radix: 16);
    final red = (value >> 16) & channelMax;
    final green = (value >> 8) & channelMax;
    final blue = value & channelMax;
    final high = math.max(red, math.max(green, blue));
    final low = math.min(red, math.min(green, blue));
    final sum = high + low;
    final light = (sum * hlsMax + channelMax) ~/ (2 * channelMax);
    // Excel stores whole-percent palette tints as truncated signed 15-bit
    // fractions, then uses the original percentage in its HLS calculation.
    const tintScale = 32767;
    final bounded = tint.clamp(-1.0, 1.0);
    final percent = (bounded * 100).round() / 100;
    final encoded = (percent * tintScale).truncate() / tintScale;
    final factor = (bounded - encoded).abs() <= 1e-12 ? percent : bounded;
    final tinted =
        (factor < 0 ? light * (1 + factor) : light + (hlsMax - light) * factor)
            .clamp(0, hlsMax)
            .toInt();

    String channel(int level) => ((level * channelMax + hlsMax ~/ 2) ~/ hlsMax)
        .toRadixString(16)
        .padLeft(2, '0')
        .toUpperCase();

    if (high == low) {
      final gray = channel(tinted);
      return '$gray$gray$gray';
    }

    final range = high - low;
    final saturationDivisor = light <= hlsMax ~/ 2 ? sum : 2 * channelMax - sum;
    final saturation =
        (range * hlsMax + saturationDivisor ~/ 2) ~/ saturationDivisor;
    const sixth = hlsMax ~/ 6;
    const third = hlsMax ~/ 3;
    int hueDistance(int component) =>
        ((high - component) * sixth + range ~/ 2) ~/ range;

    final redDistance = hueDistance(red);
    final greenDistance = hueDistance(green);
    final blueDistance = hueDistance(blue);
    final hue = red == high
        ? blueDistance - greenDistance
        : green == high
        ? third + redDistance - blueDistance
        : 2 * third + greenDistance - redDistance;
    final upper = tinted <= hlsMax ~/ 2
        ? (tinted * (hlsMax + saturation) + hlsMax ~/ 2) ~/ hlsMax
        : tinted + saturation - (tinted * saturation + hlsMax ~/ 2) ~/ hlsMax;
    final lower = 2 * tinted - upper;

    int levelAt(int angle) {
      final wrapped = angle % hlsMax;
      final edge = switch (wrapped) {
        < sixth => wrapped,
        < 3 * sixth => sixth,
        < 4 * sixth => 4 * sixth - wrapped,
        _ => 0,
      };
      return lower + ((upper - lower) * edge + sixth ~/ 2) ~/ sixth;
    }

    return '${channel(levelAt(hue + third))}'
        '${channel(levelAt(hue))}'
        '${channel(levelAt(hue - third))}';
  }
}

final _shortDateFormats = <String, DateFormat>{};
final _shortDateSeparator = RegExp(r'[dyM]+([^dyM]+)[dyM]+');

DateFormat _regionalShortDate(String locale) =>
    _shortDateFormats.putIfAbsent(locale, () {
      if (_shortDateFormats.isEmpty) {
        // Bundled Intl date data installs synchronously.
        unawaited(initializeDateFormatting());
      }
      final verified = Intl.verifiedLocale(
        locale,
        DateFormat.localeExists,
        onFailure: (_) => 'en_US',
      );
      final regional = DateFormat(null, verified);
      // CLDR's short style includes regional padding as well as field order.
      return DateFormat(regional.dateSymbols.DATEFORMATS.last, regional.locale);
    });

/// The order of day, month and year in a short date, such as `dmy`, and the sign
/// between them.
({String order, String separator}) spreadsheetShortDateOrder(String locale) {
  final pattern = _regionalShortDate(locale).pattern ?? 'M/d/y';
  final letters = pattern.toLowerCase().replaceAll(RegExp('[^dmy]'), '');
  final order = {...letters.split('')}.join();
  final separator = RegExp('[-/.]').firstMatch(pattern)?[0] ?? '/';
  return (order: order.length == 3 ? order : 'dmy', separator: separator);
}

/// The number that stands for the day [date], in UTC, in a worksheet.
int spreadsheetDateSerial(DateTime date, {bool uses1904Dates = false}) {
  if (uses1904Dates) return date.difference(DateTime.utc(1904)).inDays;
  final serial = date.difference(DateTime.utc(1899, 12, 31)).inDays;
  // Excel counts a day that never was, 29 February 1900.
  return serial < 60 ? serial : serial + 1;
}

/// Formats a civil date using the same regional short pattern as a worksheet.
String formatSpreadsheetShortDate(DateTime date, String locale) =>
    _regionalShortDate(locale).format(date);

String _formatRegionalShortDate(
  double serial,
  String locale,
  bool uses1904Dates,
) {
  final format = _regionalShortDate(locale);
  final calendar = _numberFormatCalendar(serial.floorToDouble(), uses1904Dates);
  final day = calendar.day;
  if (day == null) return format.format(calendar.date);

  // Intl supplies regional field order, separators and padding. Its DateTime
  // input cannot represent Excel's day zero or February 29, 1900.
  final pattern = format.pattern!.replaceAllMapped(
    RegExp(r"'(?:[^']|'')*'|d{1,2}"),
    (field) {
      final token = field[0]!;
      if (token.startsWith("'")) return token;
      final literal = NumberFormat(
        '0' * token.length,
        format.locale,
      ).format(day);
      return "'$literal'";
    },
  );
  return DateFormat(pattern, format.locale).format(calendar.date);
}

({DateTime date, int? day, int? weekday}) _numberFormatCalendar(
  double serial,
  bool uses1904Dates,
) {
  if (uses1904Dates) {
    // January 1, 1904 is serial 1462 in the 1900 system.
    return (date: excelSerialToDate(serial + 1462), day: null, weekday: null);
  }
  final days = serial.floor();
  final early = days >= 0 && days < 60;
  final date = excelSerialToDate(early ? serial + 1 : serial);
  return (
    date: days == 0 ? date.add(const Duration(days: 1)) : date,
    day: switch (days) {
      0 => 0,
      60 => 29,
      _ => null,
    },
    weekday: early ? (date.weekday + 5) % 7 + 1 : null,
  );
}

/// ECMA-376 §18.8.30 number formats (common subset).
String applyNumberFormat(
  Object? value,
  String code, {
  String decimalSeparator = '.',
  String groupSeparator = ',',
  String? displayDecimalSeparator,
  String? displayGroupSeparator,
  String displayDateSeparator = '/',
  bool uses1904Dates = false,
}) {
  if (value == null) {
    return '';
  }
  if (code == 'General') {
    return value is num
        ? _generalNumber(value, displayDecimalSeparator ?? decimalSeparator)
        : value.toString();
  }
  if (code == '@') {
    if (value is num && value.isFinite && value == value.roundToDouble()) {
      return value.round().toString();
    }
    return value.toString();
  }

  // A numeric format applies to numeric cells. Text that looks like a
  // number keeps its saved spelling and separators.
  if (value is! num) {
    if (value is! String || !code.contains('@')) return value.toString();
    final text = _numberFormatSections(code).last;
    return _literalFree(text).contains('@') ? _formatText(value, text) : value;
  }
  final n = value.toDouble();

  final List<String> sections = _numberFormatSections(code);
  final sectionIndex = _numberFormatSectionIndex(sections, n);
  final section = sections[sectionIndex];
  // A negative section owns its sign or enclosing parentheses.
  final shown =
      n < 0 &&
          (sectionIndex == 1 && _sectionCondition(sections.first) == null ||
              _sectionCondition(section) == ('<', 0))
      ? -n
      : n;
  final bool negativeRed = section.contains('[Red]');
  final String clean = section.replaceAll('[Red]', '');

  String out;
  if (_literalFree(clean).toLowerCase().contains('general')) {
    final general = clean.replaceFirst(
      RegExp('general', caseSensitive: false),
      '@',
    );
    out = _formatText(
      _generalNumber(shown, displayDecimalSeparator ?? decimalSeparator),
      general,
      width: ' ',
    );
  } else if (isSpreadsheetDateFormat(clean) &&
      !RegExp(r'[0#?]').hasMatch(_literalFree(clean))) {
    if (!shown.isFinite) return value.toString();
    final calendar = _numberFormatCalendar(shown, uses1904Dates);
    out = formatExcelDate(
      calendar.date,
      clean,
      serial: shown,
      calendarDay: calendar.day,
      calendarWeekday: calendar.weekday,
      dateSeparator: displayDateSeparator,
    );
  } else {
    out = formatNumberSection(
      shown,
      clean,
      decimalSeparator,
      groupSeparator,
      displayDecimalSeparator ?? decimalSeparator,
      displayGroupSeparator ?? groupSeparator,
    );
  }
  if (negativeRed && n < 0) {
    return 'RED:$out';
  }
  return out;
}

final _generalDecimal = RegExp(r'^-?[0-9]+\.(\d+)$');
final _fractionZeros = RegExp(r'\.?0+$');

/// The number [text] of the format General, which is wider than [available],
/// with as many digits as fit, and with an exponent if whole digits do not.
/// The answer is [text] itself if nothing fits. [separator] is the decimal separator in it.
String fitGeneralNumber(
  String text,
  String separator,
  double available,
  double Function(String) measure, {
  bool scientific = false,
}) {
  final invariant = text.replaceFirst(separator, '.');
  final value = double.tryParse(invariant);
  if (value == null || !value.isFinite || value == 0) return text;
  // Keep as much precision as the column allows. Print formatting leaves
  // the stored value intact.
  final decimal = scientific ? null : _generalDecimal.firstMatch(invariant);
  if (decimal != null) {
    for (var digits = decimal[1]!.length - 1; digits >= 0; digits--) {
      final fixed = value.toStringAsFixed(digits);
      final trimmed = digits == 0
          ? fixed
          : fixed.replaceFirst(_fractionZeros, '');
      if (trimmed == '0' || trimmed == '-0') break;
      final candidate = trimmed.replaceFirst('.', separator);
      if (measure(candidate) <= available + 1e-9) return candidate;
    }
  }
  // General uses at most six significant digits in scientific notation.
  // Narrow cells can reduce that precision further to fit the exponent.
  for (var digits = 5; digits >= 0; digits--) {
    final candidate = _scientificNumber(value, separator, digits);
    // Excel reserves the wider exponent sign when choosing precision.
    final fitLabel = candidate.replaceFirst('E-', 'E+');
    if (measure(fitLabel) <= available + 1e-9) return candidate;
  }
  return text;
}

String _scientificNumber(num value, String separator, int fractionDigits) {
  final parts = value.toStringAsExponential(fractionDigits).split('e');
  final coefficient = fractionDigits == 0
      ? parts.first
      : parts.first.replaceFirst(_fractionZeros, '');
  final exponent = int.parse(parts.last);
  final sign = exponent < 0 ? '-' : '+';
  final magnitude = exponent.abs().toString().padLeft(2, '0');
  return '${coefficient.replaceFirst('.', separator)}E$sign$magnitude';
}

String _generalNumber(num value, String decimalSeparator) {
  if (value is int || !value.isFinite) return value.toString();
  if (value == 0) return '0';
  // Limit the displayed precision to suppress binary calculation artifacts
  // while keeping the numeric value used by formulas and XLSX caches intact.
  final parts = value.toStringAsPrecision(15).split('e');
  var mantissa = parts.first;
  if (mantissa.contains('.')) {
    mantissa = mantissa.replaceFirst(RegExp(r'0+$'), '');
    if (mantissa.endsWith('.')) {
      mantissa = mantissa.substring(0, mantissa.length - 1);
    }
  }
  final localized = mantissa.replaceFirst('.', decimalSeparator);
  return parts.length == 1 ? localized : '${localized}e${parts.last}';
}

/// The condition of a section, such as `[>=1000]`.
(String, num)? _sectionCondition(String section) {
  if (!section.contains('[')) return null;
  final match = _condition.firstMatch(section);
  return match == null ? null : (match[1]!, num.parse(match[2]!));
}

final _condition = RegExp(
  r'^(?:\[[^\]<>=]*\])*\[(<=|>=|<>|<|>|=)\s*(-?\d+(?:\.\d+)?)\]',
);

/// Writes [text] where [section] has an `@`. The width of a character, as in
/// `_-`, is a space beside numbers. Beside texts, whoever draws them leaves it.
String _formatText(String text, String section, {String width = ''}) {
  final out = StringBuffer();
  final parts = RegExp(
    r'"([^"]*)"?|\\(.)|\[\$([^\]-]*)[^\]]*\]|\[[^\]]*\]|(_.)|\*.|(@)|.',
    dotAll: true,
  );
  for (final part in parts.allMatches(section)) {
    final whole = part[0]!;
    out.write(
      part[1] ??
          part[2] ??
          part[3] ??
          (part[4] != null
              ? width
              : part[5] != null
              ? text
              : whole.length > 1
              ? ''
              : whole),
    );
  }
  return out.toString();
}

int _numberFormatSectionIndex(List<String> sections, num value) {
  final first = _sectionCondition(sections.first);
  final second = sections.length > 1 ? _sectionCondition(sections[1]) : null;
  if (first != null || second != null) {
    bool fits((String, num) condition) => switch (condition.$1) {
      '<' => value < condition.$2,
      '<=' => value <= condition.$2,
      '>' => value > condition.$2,
      '>=' => value >= condition.$2,
      '=' => value == condition.$2,
      _ => value != condition.$2,
    };
    if (first == null ? value > 0 : fits(first)) return 0;
    if (sections.length == 1) return 0;
    if (second == null ? sections.length == 2 || value < 0 : fits(second)) {
      return 1;
    }
    return sections.length > 2 ? 2 : 1;
  }
  if (value < 0 && sections.length > 1 && sections[1].isNotEmpty) return 1;
  if (value == 0 && sections.length > 2 && sections[2].isNotEmpty) return 2;
  return 0;
}

// A literal semicolon must not turn one authored format into extra sections.
List<String> _numberFormatSections(String code) {
  final sections = <String>[];
  var start = 0;
  var quoted = false;
  for (var i = 0; i < code.length; i++) {
    if (code[i] == r'\') {
      i++;
    } else if (code[i] == '"') {
      quoted = !quoted;
    } else if (code[i] == ';' && !quoted) {
      sections.add(code.substring(start, i));
      start = i + 1;
    }
  }
  sections.add(code.substring(start));
  return sections;
}

/// [code] without quoted literals, escapes, and `[…]` blocks.
String _literalFree(String code) =>
    code.replaceAll(RegExp(r'\\.|"[^"]*"|\[[^\]]*\]'), '');

/// Whether the number format [code] shows a date or time.
bool isSpreadsheetDateFormat(String code) {
  final String c = _literalFree(code).toLowerCase();
  final String unquoted = code.replaceAll(RegExp(r'\\.|"[^"]*"'), '');
  return RegExp(
        r'\[(?:hh?|mm?|ss?)\]',
        caseSensitive: false,
      ).hasMatch(unquoted) ||
      c.contains('yy') ||
      c.contains('mmm') ||
      c.contains('dd') ||
      c.contains('d-m') ||
      c.contains('mm-') ||
      c.contains('h') ||
      c.contains('s');
}

/// Excel 1900-date-system serial → UTC date (leap-year bug included).
DateTime excelSerialToDate(double serial) {
  final int days = serial.floor();
  final int ms = ((serial - days) * 86400000).round();
  return DateTime.utc(1899, 12, 30).add(Duration(days: days, milliseconds: ms));
}

/// formatExcelDate API.
String formatExcelDate(
  DateTime dt,
  String code, {
  bool germanNames = false,
  bool lowercaseMonthIsMinute = false,
  double? serial,
  int? calendarDay,
  int? calendarWeekday,
  String dateSeparator = '/',
}) {
  const List<String> shortMonths = <String>[
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  const List<String> longMonths = <String>[
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];
  const List<String> shortDays = <String>[
    'Mon',
    'Tue',
    'Wed',
    'Thu',
    'Fri',
    'Sat',
    'Sun',
  ];
  const List<String> longDays = <String>[
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];
  const germanShortMonths = [
    'Jan',
    'Feb',
    'Mär',
    'Apr',
    'Mai',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Okt',
    'Nov',
    'Dez',
  ];
  const germanLongMonths = [
    'Januar',
    'Februar',
    'März',
    'April',
    'Mai',
    'Juni',
    'Juli',
    'August',
    'September',
    'Oktober',
    'November',
    'Dezember',
  ];
  const germanShortDays = ['Mo', 'Di', 'Mi', 'Do', 'Fr', 'Sa', 'So'];
  const germanLongDays = [
    'Montag',
    'Dienstag',
    'Mittwoch',
    'Donnerstag',
    'Freitag',
    'Samstag',
    'Sonntag',
  ];
  String pad(int value, int width) => value.toString().padLeft(width, '0');
  final String month = (germanNames
      ? germanShortMonths
      : shortMonths)[dt.month - 1];
  final monthName = (germanNames ? germanLongMonths : longMonths)[dt.month - 1];
  final weekday = (calendarWeekday ?? dt.weekday) - 1;
  final day = calendarDay ?? dt.day;
  // Literal escapes (`\.`) and quoted text must not be treated as date
  // tokens; Excel prints dd\.mm\.yyyy as 15.03.2023.
  final List<String> literals = <String>[];
  final String protected = code.replaceAllMapped(RegExp(r'\\(.)|"([^"]*)"'), (
    match,
  ) {
    literals.add(match.group(1) ?? match.group(2) ?? '');
    return '\u0000${literals.length - 1}\u0000';
  });
  final String upper = protected.toUpperCase();
  final bool twelveHour = upper.contains('AM/PM');
  final elapsedToken = RegExp(r'^\[(HH?|MM?|SS?)\]$');
  final tokens = RegExp(r'AM/PM|\[[^\]]*\]|Y+|D+|H+|M+|S+')
      .allMatches(upper)
      .where(
        (match) =>
            !match[0]!.startsWith('[') || elapsedToken.hasMatch(match[0]!),
      )
      .toList();
  final minutePositions = <int, int>{};
  for (var token = 0; token < tokens.length; token++) {
    final match = tokens[token];
    final text = match[0]!;
    if (lowercaseMonthIsMinute &&
        text.startsWith('M') &&
        protected[match.start] == 'm') {
      minutePositions[match.start] = text.length;
      continue;
    }
    if (text != 'M' && text != 'MM') continue;
    final previous = token == 0 ? '' : tokens[token - 1][0]!;
    final next = token + 1 == tokens.length ? '' : tokens[token + 1][0]!;
    // Excel m/mm denotes minutes after hours or before seconds. Other date
    // tokens reset that context, including when a date follows a time.
    if (RegExp(r'^\[?HH?\]?$').hasMatch(previous) ||
        RegExp(r'^\[?SS?\]?$').hasMatch(next)) {
      minutePositions[match.start] = text.length;
    }
  }
  final hasElapsed = tokens.any((token) => elapsedToken.hasMatch(token[0]!));
  final elapsedMilliseconds = serial == null
      ? DateTime.utc(
          dt.year,
          dt.month,
          dt.day,
          dt.hour,
          dt.minute,
          dt.second,
          dt.millisecond,
        ).difference(DateTime.utc(1899, 12, 30)).inMilliseconds
      : (serial * 86400000).round();
  final clock = hasElapsed && elapsedMilliseconds < 0
      ? excelSerialToDate(-elapsedMilliseconds / 86400000)
      : dt;
  final StringBuffer out = StringBuffer();
  var elapsedSignWritten = false;
  var i = 0;
  while (i < protected.length) {
    // Elapsed units retain their totals instead of wrapping at a day/hour.
    if (protected[i] == '[') {
      final close = protected.indexOf(']', i + 1);
      if (close > i) {
        final inner = upper.substring(i + 1, close);
        if (elapsedToken.hasMatch(upper.substring(i, close + 1))) {
          final unit = switch (inner[0]) {
            'H' => 3600000,
            'M' => 60000,
            _ => 1000,
          };
          if (elapsedMilliseconds < 0 && !elapsedSignWritten) out.write('-');
          elapsedSignWritten = true;
          out.write(pad(elapsedMilliseconds.abs() ~/ unit, inner.length));
        }
        i = close + 1;
        continue;
      }
    }
    final int ampm = upper.startsWith('AM/PM', i) ? 5 : 0;
    if (ampm > 0) {
      out.write(clock.hour < 12 ? 'AM' : 'PM');
      i += ampm;
      continue;
    }
    if (upper.startsWith('YYYY', i)) {
      out.write(dt.year);
      i += 4;
      continue;
    }
    if (upper.startsWith('YY', i)) {
      out.write(pad(dt.year % 100, 2));
      i += 2;
      continue;
    }
    final minuteLength = minutePositions[i];
    if (minuteLength != null) {
      out.write(pad(clock.minute, minuteLength == 1 ? 1 : 2));
      i += minuteLength;
      continue;
    }
    if (upper.startsWith('MMMMM', i)) {
      out.write(monthName[0]);
      i += 5;
      continue;
    }
    if (upper.startsWith('MMMM', i)) {
      out.write(monthName);
      i += 4;
      continue;
    }
    if (upper.startsWith('MMM', i)) {
      out.write(month);
      i += 3;
      continue;
    }
    if (upper.startsWith('MM', i)) {
      out.write(pad(dt.month, 2));
      i += 2;
      continue;
    }
    if (upper[i] == 'M') {
      out.write(dt.month);
      i += 1;
      continue;
    }
    if (upper.startsWith('DDDD', i)) {
      out.write((germanNames ? germanLongDays : longDays)[weekday]);
      i += 4;
      continue;
    }
    if (upper.startsWith('DDD', i)) {
      out.write((germanNames ? germanShortDays : shortDays)[weekday]);
      i += 3;
      continue;
    }
    if (upper.startsWith('DD', i)) {
      out.write(pad(day, 2));
      i += 2;
      continue;
    }
    if (upper[i] == 'D') {
      out.write(day);
      i += 1;
      continue;
    }
    if (upper.startsWith('HH', i)) {
      final hour = twelveHour
          ? (clock.hour % 12 == 0 ? 12 : clock.hour % 12)
          : clock.hour;
      var end = i + 2;
      while (end < upper.length && upper[end] == 'H') {
        end++;
      }
      out.write(end == i + 2 ? pad(hour, 2) : hour);
      i = end;
      continue;
    }
    if (upper[i] == 'H') {
      final hour = twelveHour
          ? (clock.hour % 12 == 0 ? 12 : clock.hour % 12)
          : clock.hour;
      out.write('$hour');
      i += 1;
      continue;
    }
    if (upper.startsWith('SS', i)) {
      out.write(pad(clock.second, 2));
      i += 2;
      continue;
    }
    if (upper[i] == 'S') {
      out.write('${clock.second}');
      i += 1;
      continue;
    }
    out.write(protected[i] == '/' ? dateSeparator : protected[i]);
    i += 1;
  }
  return out.toString().replaceAllMapped(
    RegExp('\u0000(\\d+)\u0000'),
    (match) => literals[int.parse(match.group(1)!)],
  );
}

const Map<int, String> _builtIn = <int, String>{
  0: 'General',
  1: '0',
  2: '0.00',
  3: '#,##0',
  4: '#,##0.00',
  9: '0%',
  10: '0.00%',
  14: 'mm-dd-yy',
  15: 'd-mmm-yy',
  16: 'd-mmm',
  17: 'mmm-yy',
  18: 'h:mm AM/PM',
  19: 'h:mm:ss AM/PM',
  20: 'h:mm',
  21: 'h:mm:ss',
  22: 'm/d/yy h:mm',
  49: '@',
  164: '"\$"#,##0.00',
};

const List<String> _officeTheme = <String>[
  '000000',
  'FFFFFF',
  '1F497D',
  'EEECE1',
  '4F81BD',
  'C0504D',
  '9BBB59',
  '8064A2',
  '4BACC6',
  'F79646',
  '0000FF',
  '800080',
];

const List<String> _indexed = <String>[
  '000000',
  'FFFFFF',
  'FF0000',
  '00FF00',
  '0000FF',
  'FFFF00',
  'FF00FF',
  '00FFFF',
  '000000',
  'FFFFFF',
  'FF0000',
  '00FF00',
  '0000FF',
  'FFFF00',
  'FF00FF',
  '00FFFF',
  '800000',
  '008000',
  '000080',
  '808000',
  '800080',
  '008080',
  'C0C0C0',
  '808080',
  '9999FF',
  '993366',
  'FFFFCC',
  'CCFFFF',
  '660066',
  'FF8080',
  '0066CC',
  'CCCCFF',
  '000080',
  'FF00FF',
  'FFFF00',
  '00FFFF',
  '800080',
  '800000',
  '008080',
  '0000FF',
  '00CCFF',
  'CCFFFF',
  'CCFFCC',
  'FFFF99',
  '99CCFF',
  'FF99CC',
  'CC99FF',
  'FFCC99',
  '3366FF',
  '33CCCC',
  '99CC00',
  'FFCC00',
  'FF9900',
  'FF6600',
  '666699',
  '969696',
  '003366',
  '339966',
  '003300',
  '333300',
  '993300',
  '993366',
  '333399',
  '333333',
];
