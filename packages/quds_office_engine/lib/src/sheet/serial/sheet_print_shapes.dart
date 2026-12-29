import 'dart:math' as math;

import '../../opc/content_types.dart';
import '../../opc/package_part.dart';
import '../../opc/relationships.dart';
import '../../slide/model/pml_presentation.dart';
import '../../slide/shapes/slide_rich_text.dart';
import '../../visual/office_visual.dart';
import '../../xml/namespaces.dart';
import '../../xml/xml_node.dart';
import '../../xml/xml_reader.dart';
import '../model/sml_workbook.dart';
import 'sheet_shapes.dart';

enum SheetPrintShapePreset { rightBrace, line, textRectangle, picture, drawn }

typedef SheetPrintGroupFrame = ({
  double left,
  double top,
  double right,
  double bottom,
});

typedef SheetPrintTextbox = ({
  String? fill,
  double fillOpacity,
  String? stroke,
  double strokeWidth,
  double left,
  double top,
  double right,
  double bottom,
  String family,
  String color,
  bool wrap,
  String anchor,
  double textScale,
  double lineSpacingReduction,
  List<PmlTextParagraph> paragraphs,
});

/// An authored DrawingML shape projected only for worksheet print output.
class SheetPrintShape {
  const SheetPrintShape._({
    required this.preset,
    required this.start,
    required this.end,
    required this.color,
    required this.flipHorizontal,
    required this.flipVertical,
    required this.bend,
    required this.tip,
    this.textbox,
    this.picture,
    this.groupFrame,
    this.anchor = -1,
    this.drawn,
  });

  /// The shapes of [own], and those of [shapes] on [sheet] that are not among
  /// them.
  static List<SheetPrintShape> withAll(
    List<SheetPrintShape> own,
    List<SheetShape> shapes,
    SmlWorksheet sheet,
  ) {
    // Groups can have shapes that are not known here, which lie among others.
    Map<int, int> count(Iterable<int> anchors) {
      final counts = <int, int>{};
      for (final anchor in anchors) {
        counts[anchor] = (counts[anchor] ?? 0) + 1;
      }
      return counts;
    }

    final known = count(own.map((shape) => shape.anchor));
    final all = count(shapes.map((shape) => shape.anchor));
    own = [
      for (final shape in own)
        if (known[shape.anchor]! >= (all[shape.anchor] ?? 0)) shape,
    ];
    known.removeWhere((anchor, count) => count < (all[anchor] ?? 0));
    final others = <SheetPrintShape>[];
    for (final shape in shapes) {
      if (!shape.prints || known.containsKey(shape.anchor)) continue;
      final (:start, :end) = shape.markersOn(sheet);
      others.add(
        SheetPrintShape._(
          preset: SheetPrintShapePreset.drawn,
          start: start,
          end: end,
          color: '000000',
          flipHorizontal: false,
          flipVertical: false,
          bend: 0,
          tip: 0,
          anchor: shape.anchor,
          drawn: shape,
        ),
      );
    }
    if (others.isEmpty) return own;
    var next = 0;
    return [
      for (final shape in own) ...[
        for (
          ;
          next < others.length && others[next].anchor < shape.anchor;
          next++
        )
          others[next],
        shape,
      ],
      ...others.skip(next),
    ];
  }

  /// Which one of the drawings in the file it belongs to.
  final int anchor;

  /// A shape of any other kind.
  final SheetShape? drawn;

  final SheetPrintShapePreset preset;
  final SmlDrawingMarker start;
  final SmlDrawingMarker end;
  final String color;
  final bool flipHorizontal;
  final bool flipVertical;
  final double bend;
  final double tip;
  final SheetPrintTextbox? textbox;
  final OfficeVisual? picture;
  final SheetPrintGroupFrame? groupFrame;

  static List<SheetPrintShape> read(
    PackagePart? part,
    List<String> themeColors, {
    Map<String, String> themeFonts = const {},
    bool loadPictures = true,
  }) {
    if (part == null ||
        part.contentType != OfficeContentTypes.spreadsheetDrawing ||
        part.length > 1024 * 1024) {
      return const [];
    }
    var index = -1;
    final anchors = <int>[];
    try {
      final root = XmlDocument.parse(
        part.readText(),
        keepRootChild: (_, child) {
          index++;
          if (child.namespaceUri != OfficeNamespaces.xdr ||
              child.localName != 'twoCellAnchor') {
            return false;
          }
          anchors.add(index);
          return true;
        },
      ).root;
      if (root == null ||
          root.namespaceUri != OfficeNamespaces.xdr ||
          root.localName != 'wsDr') {
        return const [];
      }
      return [
        for (final (index, anchor) in root.childElements.indexed)
          if (anchor.firstChild('grpSp', namespaceUri: OfficeNamespaces.xdr)
              case final group?)
            ..._readGroup(
              part,
              anchors[index],
              anchor,
              group,
              themeColors,
              themeFonts,
              loadPictures,
            )
          else
            ?_readAnchor(anchors[index], anchor, themeColors, themeFonts),
      ];
    } on XmlParseException {
      return const [];
    } on FormatException {
      return const [];
    }
  }

  static ({SmlDrawingMarker start, SmlDrawingMarker end})? _readBounds(
    XmlElement anchor,
  ) {
    const xdr = OfficeNamespaces.xdr;
    final editAs = anchor.getAttribute('editAs', namespaceUri: '');
    if (editAs != null && editAs != 'twoCell') return null;
    final client = anchor.firstChild('clientData', namespaceUri: xdr);
    final prints = client?.getAttribute('fPrintsWithSheet', namespaceUri: '');
    if (prints == '0' || prints == 'false') return null;
    final start = _marker(anchor, 'from');
    final end = _marker(anchor, 'to');
    if (start == null ||
        end == null ||
        end.col < start.col ||
        end.row < start.row ||
        end.col == start.col && end.colEmu < start.colEmu ||
        end.row == start.row && end.rowEmu < start.rowEmu ||
        end == start) {
      return null;
    }
    return (start: start, end: end);
  }

  static SheetPrintShape? _readAnchor(
    int index,
    XmlElement anchor,
    List<String> themeColors,
    Map<String, String> themeFonts,
  ) {
    const xdr = OfficeNamespaces.xdr;
    const a = OfficeNamespaces.a;
    final bounds = _readBounds(anchor);
    if (bounds == null) return null;
    final (start: start, end: end) = bounds;
    final shape =
        anchor.firstChild('sp', namespaceUri: xdr) ??
        anchor.firstChild('cxnSp', namespaceUri: xdr);
    if (shape == null) return null;
    final connector = shape.localName == 'cxnSp';
    final nonVisual = shape
        .firstChild(connector ? 'nvCxnSpPr' : 'nvSpPr', namespaceUri: xdr)
        ?.firstChild('cNvPr', namespaceUri: xdr);
    final hidden = nonVisual?.getAttribute('hidden', namespaceUri: '');
    if (hidden == '1' || hidden == 'true') return null;
    final properties = shape.firstChild('spPr', namespaceUri: xdr);
    if (properties == null) return null;
    final geometry = properties.firstChild('prstGeom', namespaceUri: a);
    final text = shape.firstChild('txBody', namespaceUri: xdr);
    if (!connector &&
        geometry?.getAttribute('prst', namespaceUri: '') == 'rect' &&
        text != null &&
        text.text.trim().isNotEmpty) {
      final textbox = _readTextbox(
        shape,
        properties,
        text,
        themeColors,
        themeFonts,
      );
      if (textbox == null) return null;
      return SheetPrintShape._(
        preset: SheetPrintShapePreset.textRectangle,
        start: start,
        end: end,
        color: '',
        flipHorizontal: false,
        flipVertical: false,
        bend: 0,
        tip: 0,
        textbox: textbox,
        anchor: index,
      );
    }
    if ((text?.text.trim().isNotEmpty ?? false) ||
        properties.childElements.any(
          (child) =>
              child.namespaceUri != a ||
              !const {'xfrm', 'prstGeom', 'noFill'}.contains(child.localName),
        )) {
      return null;
    }
    final preset = switch (geometry?.getAttribute('prst', namespaceUri: '')) {
      'rightBrace' when !connector => SheetPrintShapePreset.rightBrace,
      'line' when connector => SheetPrintShapePreset.line,
      _ => null,
    };
    if (preset == null) return null;

    // Support the unfilled, solid outline style. Unsupported fill/effect
    // references and explicit line overrides stay in the original drawing.
    final style = shape.firstChild('style', namespaceUri: xdr);
    final outline = style?.firstChild('lnRef', namespaceUri: a);
    if (outline?.getAttribute('idx', namespaceUri: '') != '1' ||
        style
                ?.firstChild('fillRef', namespaceUri: a)
                ?.getAttribute('idx', namespaceUri: '') !=
            '0' ||
        style
                ?.firstChild('effectRef', namespaceUri: a)
                ?.getAttribute('idx', namespaceUri: '') !=
            '0') {
      return null;
    }
    final paint = outline?.childElements.singleOrNull;
    if (paint == null ||
        paint.namespaceUri != a ||
        paint.childElements.isNotEmpty) {
      return null;
    }
    final color = _textboxColor(paint, _themePalette(themeColors));
    if (color == null) return null;

    final transform = properties.firstChild('xfrm', namespaceUri: a);
    final rotation = transform?.getAttribute('rot', namespaceUri: '');
    if (rotation != null && rotation != '0') return null;
    bool flipped(String axis) {
      final value = transform?.getAttribute(axis, namespaceUri: '');
      return value == '1' || value == 'true';
    }

    var bend = 8333;
    var tip = 50000;
    final adjustments = geometry!.firstChild('avLst', namespaceUri: a);
    if (adjustments != null) {
      for (final child in adjustments.childElements) {
        if (connector || child.namespaceUri != a || child.localName != 'gd') {
          return null;
        }
        final match = _adjustment.firstMatch(
          child.getAttribute('fmla', namespaceUri: '') ?? '',
        );
        final number = int.tryParse(match?.group(1) ?? '');
        if (number == null) return null;
        switch (child.getAttribute('name', namespaceUri: '')) {
          case 'adj1' when number >= 0 && number <= 25000:
            bend = number;
          case 'adj2' when number >= 0 && number <= 100000:
            tip = number;
          default:
            return null;
        }
      }
    }

    return SheetPrintShape._(
      preset: preset,
      start: start,
      end: end,
      color: color,
      flipHorizontal: flipped('flipH'),
      flipVertical: flipped('flipV'),
      bend: bend / 100000,
      tip: tip / 100000,
      anchor: index,
    );
  }

  /// Projects axis-aligned children into the outer two-cell anchor. The
  /// child's space is scaled against the printed grid later, after pagination.
  static Iterable<SheetPrintShape> _readGroup(
    PackagePart part,
    int index,
    XmlElement anchor,
    XmlElement group,
    List<String> themeColors,
    Map<String, String> themeFonts,
    bool loadPictures,
  ) sync* {
    const xdr = OfficeNamespaces.xdr;
    const a = OfficeNamespaces.a;
    final bounds = _readBounds(anchor);
    if (bounds == null || _hidden(group, 'nvGrpSpPr')) return;
    final transform = group
        .firstChild('grpSpPr', namespaceUri: xdr)
        ?.firstChild('xfrm', namespaceUri: a);
    if (transform == null || _hasRotationOrFlip(transform)) return;
    final origin = transform.firstChild('chOff', namespaceUri: a);
    final extent = transform.firstChild('chExt', namespaceUri: a);
    int? number(XmlElement? element, String attribute) =>
        int.tryParse(element?.getAttribute(attribute, namespaceUri: '') ?? '');
    final left = number(origin, 'x');
    final top = number(origin, 'y');
    final width = number(extent, 'cx');
    final height = number(extent, 'cy');
    if (left == null ||
        top == null ||
        width == null ||
        height == null ||
        width <= 0 ||
        height <= 0) {
      return;
    }

    for (final child in group.childElements) {
      if (child.namespaceUri != xdr) continue;
      final nonVisual = switch (child.localName) {
        'pic' => 'nvPicPr',
        'sp' => 'nvSpPr',
        _ => null,
      };
      if (nonVisual == null || _hidden(child, nonVisual)) continue;
      final properties = child.firstChild('spPr', namespaceUri: xdr);
      if (properties == null) continue;
      final frame = properties.firstChild('xfrm', namespaceUri: a);
      if (frame == null || _hasRotationOrFlip(frame)) continue;
      final offset = frame.firstChild('off', namespaceUri: a);
      final size = frame.firstChild('ext', namespaceUri: a);
      final x = number(offset, 'x');
      final y = number(offset, 'y');
      final cx = number(size, 'cx');
      final cy = number(size, 'cy');
      if (x == null ||
          y == null ||
          cx == null ||
          cy == null ||
          cx <= 0 ||
          cy <= 0) {
        continue;
      }

      final childFrame = (
        left: (x - left) / width,
        top: (y - top) / height,
        right: (x - left + cx) / width,
        bottom: (y - top + cy) / height,
      );
      final picture = loadPictures && child.localName == 'pic'
          ? _readPicture(part, child)
          : null;
      final isRectangle =
          child.localName == 'sp' &&
          properties
                  .firstChild('prstGeom', namespaceUri: a)
                  ?.getAttribute('prst', namespaceUri: '') ==
              'rect';
      final textbox = isRectangle
          ? _readTextbox(
              child,
              properties,
              child.firstChild('txBody', namespaceUri: xdr),
              themeColors,
              themeFonts,
              grouped: true,
            )
          : null;
      if (picture == null && textbox == null) continue;
      yield SheetPrintShape._(
        preset: picture == null
            ? SheetPrintShapePreset.textRectangle
            : SheetPrintShapePreset.picture,
        start: bounds.start,
        end: bounds.end,
        color: '',
        flipHorizontal: false,
        flipVertical: false,
        bend: 0,
        tip: 0,
        picture: picture,
        textbox: textbox,
        groupFrame: childFrame,
        anchor: index,
      );
    }
  }

  static OfficeVisual? _readPicture(PackagePart part, XmlElement picture) {
    const a = OfficeNamespaces.a;
    final fill = picture.firstChild(
      'blipFill',
      namespaceUri: OfficeNamespaces.xdr,
    );
    final embed = fill
        ?.firstChild('blip', namespaceUri: a)
        ?.getAttribute('embed', namespaceUri: OfficeNamespaces.r);
    final stretch = fill?.firstChild('stretch', namespaceUri: a);
    final fillRect = stretch?.firstChild('fillRect', namespaceUri: a);
    if (embed == null ||
        stretch == null ||
        fillRect?.attributes.isNotEmpty == true) {
      return null;
    }
    final relationships = part.relationships;
    final relationship = relationships.byId(embed);
    if (relationship == null ||
        relationship.type != RelationshipTypes.image ||
        relationship.targetMode != RelationshipTargetMode.internal) {
      return null;
    }
    final media = part.package.getPart(relationships.resolve(relationship));
    if (media == null || media.length == 0) return null;
    final crop = fill?.firstChild('srcRect', namespaceUri: a);
    double cropFraction(String side) =>
        (int.tryParse(crop?.getAttribute(side, namespaceUri: '') ?? '') ?? 0) /
        100000;
    return OfficeVisual(
      kind: OfficeVisualKind.picture,
      imageBytes: media.bytesView,
      picture: PictureAdjust()
        ..cropLeft = cropFraction('l')
        ..cropTop = cropFraction('t')
        ..cropRight = cropFraction('r')
        ..cropBottom = cropFraction('b'),
    );
  }

  static bool _hidden(XmlElement element, String nonVisual) =>
      const {'1', 'true'}.contains(
        element
            .firstChild(nonVisual, namespaceUri: OfficeNamespaces.xdr)
            ?.firstChild('cNvPr', namespaceUri: OfficeNamespaces.xdr)
            ?.getAttribute('hidden', namespaceUri: ''),
      );

  static bool _hasRotationOrFlip(XmlElement transform) =>
      ['rot', 'flipH', 'flipV'].any((name) {
        final value = transform.getAttribute(name, namespaceUri: '');
        return value != null && value != '0' && value != 'false';
      });

  static SheetPrintTextbox? _readTextbox(
    XmlElement shape,
    XmlElement properties,
    XmlElement? text,
    List<String> themeColors,
    Map<String, String> themeFonts, {
    bool grouped = false,
  }) {
    const xdr = OfficeNamespaces.xdr;
    const a = OfficeNamespaces.a;
    if (properties.childElements.any(
      (child) =>
          child.namespaceUri != a ||
          !const {
            'xfrm',
            'prstGeom',
            'noFill',
            'solidFill',
            'ln',
          }.contains(child.localName),
    )) {
      return null;
    }
    final transform = properties.firstChild('xfrm', namespaceUri: a);
    if (transform != null && _hasRotationOrFlip(transform)) return null;
    final body = text?.firstChild('bodyPr', namespaceUri: a);
    final anchor = body?.getAttribute('anchor', namespaceUri: '') ?? 't';
    if ((!grouped && body == null) ||
        !const {
          null,
          'horz',
        }.contains(body?.getAttribute('vert', namespaceUri: '')) ||
        !(grouped ? const {'t', 'ctr', 'b'} : const {'t'}).contains(anchor) ||
        !const {
          null,
          'square',
          'none',
        }.contains(body?.getAttribute('wrap', namespaceUri: '')) ||
        (body?.childElements.any(
              (element) =>
                  element.namespaceUri != a ||
                  switch (element.localName) {
                    'noAutofit' => false,
                    'spAutoFit' || 'normAutofit' => !grouped,
                    'prstTxWarp' =>
                      !grouped ||
                          element.getAttribute('prst', namespaceUri: '') !=
                              'textNoShape',
                    _ => true,
                  },
            ) ??
            false) ||
        (!grouped &&
            text
                    ?.firstChild('lstStyle', namespaceUri: a)
                    ?.childElements
                    .isNotEmpty ==
                true)) {
      return null;
    }
    final autofit = body?.firstChild('normAutofit', namespaceUri: a);
    double percentage(XmlElement? element, String attribute, double fallback) {
      final units = int.tryParse(
        element?.getAttribute(attribute, namespaceUri: '') ?? '',
      );
      return units == null ? fallback : (units / 100000).clamp(0, 1);
    }

    double inset(String name, double fallback) {
      final value = int.tryParse(
        body?.getAttribute(name, namespaceUri: '') ?? '',
      );
      return value != null && value >= 0 ? value / 12700 : fallback;
    }

    final palette = _themePalette(themeColors);
    if (grouped) {
      palette.addAll({
        'bg1': palette['lt1']!,
        'tx1': palette['dk1']!,
        'bg2': palette['lt2'] ?? 'FFFFFF',
        'tx2': palette['dk2'] ?? '000000',
      });
    }
    final solidFill = properties.firstChild('solidFill', namespaceUri: a);
    final fillPaint = solidFill?.childElements.singleOrNull;
    final fill = _textboxColor(fillPaint, palette, allowAlpha: grouped);
    if (solidFill != null && fill == null) return null;

    final line = properties.firstChild('ln', namespaceUri: a);
    if (line != null &&
        (!const {
              null,
              'sng',
            }.contains(line.getAttribute('cmpd', namespaceUri: '')) ||
            line.childElements.any(
              (element) =>
                  element.namespaceUri != a ||
                  !const {'noFill', 'solidFill'}.contains(element.localName),
            ))) {
      return null;
    }
    final lineFill = line?.firstChild('solidFill', namespaceUri: a);
    final stroke = _textboxColor(lineFill?.childElements.singleOrNull, palette);
    if (lineFill != null && stroke == null) return null;
    final strokeEmu =
        int.tryParse(line?.getAttribute('w', namespaceUri: '') ?? '') ?? 12700;
    if (strokeEmu < 0 || strokeEmu > 1270000) return null;
    final style = shape.firstChild('style', namespaceUri: xdr);
    String? styleIndex(String name) => style
        ?.firstChild(name, namespaceUri: a)
        ?.getAttribute('idx', namespaceUri: '');
    if (!const {null, '0'}.contains(styleIndex('effectRef')) ||
        (solidFill == null &&
            !const {null, '0'}.contains(styleIndex('fillRef'))) ||
        (line == null && !const {null, '0'}.contains(styleIndex('lnRef')))) {
      return null;
    }
    final font = style?.firstChild('fontRef', namespaceUri: a);
    final paragraphs = text == null
        ? const <PmlTextParagraph>[]
        : parseDrawingmlParagraphs(text, palette);
    if ((!grouped && paragraphs.isEmpty) ||
        (fill == null &&
            stroke == null &&
            paragraphs.every((p) => p.runs.isEmpty)) ||
        paragraphs.any(
          (paragraph) =>
              (grouped
                  ? paragraph.bullet != null || paragraph.indentPt != 0
                  : paragraph.definedProperties.isNotEmpty) ||
              paragraph.runs.any(
                (run) =>
                    (!grouped && run.underline) ||
                    run.strike ||
                    run.baseline != 0 ||
                    (run.letterSpacingPt ?? 0) != 0,
              ),
        )) {
      return null;
    }
    return (
      fill: fill,
      fillOpacity: percentage(
        fillPaint?.firstChild('alpha', namespaceUri: a),
        'val',
        1,
      ),
      stroke: stroke,
      strokeWidth: (strokeEmu / 12700).ceilToDouble(),
      left: inset('lIns', 7.2),
      top: inset('tIns', 3.6),
      right: inset('rIns', 7.2),
      bottom: inset('bIns', 3.6),
      family:
          themeFonts[font?.getAttribute('idx', namespaceUri: '')] ?? 'Calibri',
      color:
          _textboxColor(font?.childElements.singleOrNull, palette) ?? '000000',
      wrap: body?.getAttribute('wrap', namespaceUri: '') != 'none',
      anchor: anchor,
      textScale: percentage(autofit, 'fontScale', 1),
      lineSpacingReduction: percentage(autofit, 'lnSpcReduction', 0),
      paragraphs: paragraphs,
    );
  }

  static Map<String, String> _themePalette(List<String> themeColors) {
    const names = [
      'dk1',
      'lt1',
      'dk2',
      'lt2',
      'accent1',
      'accent2',
      'accent3',
      'accent4',
      'accent5',
      'accent6',
      'hlink',
      'folHlink',
    ];
    return {
      'dk1': '000000',
      'lt1': 'FFFFFF',
      for (
        var index = 0;
        index < names.length && index < themeColors.length;
        index++
      )
        names[index]: themeColors[index],
    };
  }

  static String? _textboxColor(
    XmlElement? paint,
    Map<String, String> colors, {
    bool allowAlpha = false,
  }) {
    if (paint == null || paint.namespaceUri != OfficeNamespaces.a) return null;
    final value = paint.getAttribute('val', namespaceUri: '');
    final color = switch (paint.localName) {
      'schemeClr' => colors[value],
      'srgbClr' => value,
      _ => null,
    };
    if (color == null || !_rgb.hasMatch(color)) return null;
    if (paint.childElements.isEmpty) return color;
    final shade = paint.childElements.singleOrNull;
    if (allowAlpha &&
        shade?.namespaceUri == OfficeNamespaces.a &&
        shade?.localName == 'alpha') {
      final alpha = int.tryParse(
        shade?.getAttribute('val', namespaceUri: '') ?? '',
      );
      return alpha != null && alpha >= 0 && alpha <= 100000 ? color : null;
    }
    final amount = int.tryParse(
      shade?.getAttribute('val', namespaceUri: '') ?? '',
    );
    if (shade?.namespaceUri != OfficeNamespaces.a ||
        shade?.localName != 'shade' ||
        amount == null ||
        amount < 0 ||
        amount > 100000) {
      return null;
    }
    // Excel applies shade in linear light and then encodes the result in sRGB.
    final rgb = int.parse(color, radix: 16);
    final result = StringBuffer();
    for (final shift in [16, 8, 0]) {
      final encoded = ((rgb >> shift) & 255) / 255;
      final linear = encoded <= 0.04045
          ? encoded / 12.92
          : math.pow((encoded + 0.055) / 1.055, 2.4);
      final adjusted = linear * amount / 100000;
      final channel = adjusted <= 0.0031308
          ? adjusted * 12.92
          : 1.055 * math.pow(adjusted, 1 / 2.4) - 0.055;
      result.write((channel * 255).round().toRadixString(16).padLeft(2, '0'));
    }
    return result.toString().toUpperCase();
  }

  static final _rgb = RegExp(r'^[0-9a-fA-F]{6}$');
  static final _adjustment = RegExp(r'^val\s+(\d+)$');

  static SmlDrawingMarker? _marker(XmlElement anchor, String name) {
    final marker = anchor.firstChild(name, namespaceUri: OfficeNamespaces.xdr);
    int? value(String name) => int.tryParse(
      marker
              ?.firstChild(name, namespaceUri: OfficeNamespaces.xdr)
              ?.text
              .trim() ??
          '',
    );
    final col = value('col');
    final row = value('row');
    final colEmu = value('colOff');
    final rowEmu = value('rowOff');
    if (col == null ||
        col < 0 ||
        col >= SmlWorksheet.excelColumnCount ||
        row == null ||
        row < 0 ||
        row >= SmlWorksheet.excelRowCount ||
        colEmu == null ||
        colEmu < 0 ||
        colEmu > 12700 * 14400 ||
        rowEmu == null ||
        rowEmu < 0 ||
        rowEmu > 12700 * 14400) {
      return null;
    }
    return (col: col, row: row, colEmu: colEmu, rowEmu: rowEmu);
  }
}
