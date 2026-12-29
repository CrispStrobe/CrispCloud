import 'dart:typed_data';

import '../../opc/opc_archive.dart';
import '../../opc/package_part.dart';
import '../../opc/relationships.dart';
import '../../slide/model/pml_presentation.dart';
import '../../slide/shapes/drawingml.dart';
import '../../visual/drawingml_visual_io.dart';
import '../../visual/office_visual.dart';
import '../../xml/namespaces.dart';
import '../../xml/xml_node.dart';
import '../../xml/xml_reader.dart';
import '../model/sml_workbook.dart';

/// Text boxes, arrows and other shapes on sheets, for those who draw them.
/// They stay in the drawing of the file, which keeps all that is not known
/// here.
abstract final class SheetShapes {
  static final _known =
      Expando<
        ({Uint8List bytes, List<String>? colors, List<SheetShape> all})
      >();

  /// The shapes of [sheet], from the lowest to the topmost, without charts and
  /// pictures that are among its drawings.
  static List<SheetShape> of(SmlWorkbook book, SmlWorksheet sheet) {
    final part = sheet.sourceDrawingAttachment?.part;
    final package = book.package;
    if (part == null || package == null) return const [];
    final bytes = part.bytesView;
    final colors = book.styles?.themeColors;
    final known = _known[part];
    if (known != null &&
        identical(known.bytes, bytes) &&
        identical(known.colors, colors)) {
      return known.all;
    }
    final all = _read(
      part,
      package,
      sheet,
      colors ?? const [],
      book.styles?.themeFontFamilies ?? const {},
    );
    _known[part] = (bytes: bytes, colors: colors, all: all);
    return all;
  }

  static List<SheetShape> _read(
    PackagePart part,
    OpcPackage package,
    SmlWorksheet sheet,
    List<String> themeColors,
    Map<String, String> themeFonts,
  ) {
    if (part.length > 8 * 1024 * 1024) return const [];
    final text = part.readText();
    if (!text.contains(':sp ') &&
        !text.contains(':sp>') &&
        !text.contains('cxnSp') &&
        !text.contains('grpSp')) {
      return const [];
    }
    try {
      // They are written as on slides, in a namespace of their own.
      final root = XmlDocument.parse(
        text.replaceAll('"${OfficeNamespaces.xdr}"', '"${OfficeNamespaces.p}"'),
      ).root;
      final colors = _colors(themeColors);
      final relations = package.relationshipsFor(part.uri);
      Uint8List? picture(String? id) {
        final link = id == null ? null : relations.byId(id);
        return link == null ||
                link.type != RelationshipTypes.image ||
                link.targetMode != RelationshipTargetMode.internal
            ? null
            : package.getPart(relations.resolve(link))?.bytesView;
      }

      if (root == null || root.localName != 'wsDr') return const [];
      final all = <SheetShape>[];
      var drawings = 0;
      for (final (index, child) in root.childElements.indexed) {
        for (final anchor
            in child.localName == 'AlternateContent'
                ? child.firstChild('Choice')?.childElements ??
                      const <XmlElement>[]
                : [child]) {
          final link = anchor.firstChild('grpSp') != null
              ? null
              : _last(anchor, 'chart') ?? _last(anchor, 'blip');
          final target = relations.byId(
            link?.getAttribute('id') ?? link?.getAttribute('embed') ?? '',
          );
          if (target != null &&
              target.targetMode == RelationshipTargetMode.internal &&
              package.getPart(relations.resolve(target)) != null) {
            // It is one of the charts and pictures of the sheet.
            drawings++;
            continue;
          }
          all.addAll(
            _shapesOf(
              anchor,
              (index: index, below: drawings),
              {
                for (final element in {root, child, anchor})
                  for (final attribute in element.attributes)
                    if (attribute.prefix == 'xmlns')
                      attribute.localName: attribute.value,
              },
              sheet,
              colors,
              themeFonts,
              picture,
            ),
          );
        }
      }
      return List.unmodifiable(all);
    } on XmlParseException {
      return const [];
    } on FormatException {
      return const [];
    }
  }

  static Map<String, String> _colors(List<String> theme) {
    const names = ['dk1', 'lt1', 'dk2', 'lt2'];
    final colors = {
      'dk1': '000000',
      'lt1': 'FFFFFF',
      for (final (index, name) in [
        ...names,
        for (var i = 1; i <= 6; i++) 'accent$i',
        'hlink',
        'folHlink',
      ].indexed)
        name: ?theme.elementAtOrNull(index),
    };
    for (final (index, name) in const ['tx1', 'bg1', 'tx2', 'bg2'].indexed) {
      if (colors[names[index]] case final color?) colors[name] = color;
    }
    return colors;
  }

  /// The elements in [parent], the first choice of each that has several.
  static Iterable<XmlElement> _choices(XmlElement parent) sync* {
    for (final child in parent.childElements) {
      if (child.localName != 'AlternateContent') {
        yield child;
      } else if (child.firstChild('Choice') case final choice?) {
        yield* _choices(choice);
      }
    }
  }

  static List<SheetShape> _shapesOf(
    XmlElement anchor,
    ({int index, int below}) order,
    Map<String, String> namespaces,
    SmlWorksheet sheet,
    Map<String, String> colors,
    Map<String, String> themeFonts,
    Uint8List? Function(String? id) picture,
  ) {
    final node = _choices(anchor)
        .where(
          (child) => const {'sp', 'cxnSp', 'grpSp'}.contains(child.localName),
        )
        .firstOrNull;
    if (node == null || _isHidden(node)) return const [];
    int number(XmlElement? element, String name) =>
        int.tryParse(element?.getAttribute(name) ?? '') ?? 0;
    SmlDrawingMarker? marker(String name) {
      final element = anchor.firstChild(name);
      int? value(String name) =>
          int.tryParse(element?.firstChild(name)?.text.trim() ?? '');
      final (col, row) = (value('col'), value('row'));
      return col == null ||
              row == null ||
              col < 0 ||
              row < 0 ||
              col >= SmlWorksheet.excelColumnCount ||
              row >= SmlWorksheet.excelRowCount
          ? null
          : (
              col: col,
              row: row,
              colEmu: value('colOff') ?? 0,
              rowEmu: value('rowOff') ?? 0,
            );
    }

    final start = marker('from');
    final end = marker('to');
    final position = anchor.firstChild('pos');
    final size = anchor.firstChild('ext');
    if (start == null && position == null || end == null && size == null) {
      return const [];
    }
    final group = node.localName == 'grpSp';
    // Numbers can be missing or used twice, but texts are found by them.
    final numbers = <int, int>{};
    void renumber(XmlElement element) {
      if (element.localName == 'cNvPr') {
        final own = number(element, 'id');
        final next = numbers.length + 1;
        numbers[next] = own;
        element.setAttribute('id', '$next');
      }
      for (final child in element.children.toList()) {
        if (child is! XmlElement) continue;
        if (_isHidden(child)) {
          element.children.remove(child);
        } else {
          renumber(child);
        }
      }
    }

    renumber(node);
    final place = _place(
      sheet,
      start,
      anchor.localName == 'oneCellAnchor' ? null : end,
      (number(position, 'x'), number(position, 'y')),
      (number(size, 'cx'), number(size, 'cy')),
    );
    final outer = node
        .firstChild(group ? 'grpSpPr' : 'spPr')
        ?.firstChild('xfrm');
    if (!group && place.width >= 0 && place.height >= 0) {
      // Corners and arrows are as large as the cells let them be. What the
      // file says about the size can be older.
      var (cx, cy) = (place.width, place.height);
      final turn = number(outer, 'rot') / 60000 % 180;
      if (turn >= 45 && turn < 135) (cx, cy) = (cy, cx);
      outer?.firstChild('ext')
        ?..setAttribute('cx', '${DrawingmlVisualIo.pixelsToEmu(cx)}')
        ..setAttribute('cy', '${DrawingmlVisualIo.pixelsToEmu(cy)}');
    }
    final xml = XmlDocument(root: node).toXmlString(declaration: false);
    final shapes = parseSlideShapes(
      '<sld xmlns="${OfficeNamespaces.p}"'
      '${[for (final MapEntry(:key, :value) in namespaces.entries) ' xmlns:$key="$value"'].join()}'
      '><cSld><spTree>$xml</spTree></cSld></sld>',
      colors: colors,
    );
    final transform = outer;
    final (left, top, width, height) = (
      number(transform?.firstChild('off'), 'x'),
      number(transform?.firstChild('off'), 'y'),
      number(transform?.firstChild('ext'), 'cx'),
      number(transform?.firstChild('ext'), 'cy'),
    );
    final prints = anchor
        .firstChild('clientData')
        ?.getAttribute('fPrintsWithSheet');
    return [
      for (final shape in shapes)
        if (_prepare(shape, picture, themeFonts))
          SheetShape._(
            shape: shape,
            id: numbers[shape.id] ?? 0,
            anchor: order.index,
            below: order.below,
            start: start,
            end: start == null || anchor.localName == 'oneCellAnchor'
                ? null
                : end,
            position: (number(position, 'x'), number(position, 'y')),
            size: (number(size, 'cx'), number(size, 'cy')),
            moves: start == null
                ? SheetShapeMoves.none
                : anchor.localName == 'oneCellAnchor'
                ? SheetShapeMoves.withCells
                : switch (anchor.getAttribute('editAs')) {
                    'absolute' => SheetShapeMoves.none,
                    'oneCell' => SheetShapeMoves.withCells,
                    _ => SheetShapeMoves.andSizes,
                  },
            prints: prints != '0' && prints != 'false',
            within: !group
                ? null
                : (
                    left: _share(shape.transform.x - left, width),
                    top: _share(shape.transform.y - top, height),
                    width: _share(shape.transform.cx, width),
                    height: _share(shape.transform.cy, height),
                  ),
          ),
    ];
  }

  static double _share(int part, int whole) => whole <= 0 ? 0 : part / whole;

  static bool _isHidden(XmlElement element) => switch (element
      .childElements
      .firstOrNull
      ?.firstChild('cNvPr')
      ?.getAttribute('hidden')) {
    '1' || 'true' => true,
    _ => false,
  };

  /// The last element in [element] with this name.
  static XmlElement? _last(XmlElement element, String name) {
    XmlElement? last;
    for (final child in element.childElements) {
      last = _last(child, name) ?? (child.localName == name ? child : last);
    }
    return last;
  }

  /// Gives a shape what sheets have where slides have something else, and
  /// tells whether there is anything to be seen of it.
  static bool _prepare(
    PmlShape shape,
    Uint8List? Function(String? id) picture,
    Map<String, String> themeFonts,
  ) {
    if (shape.visual case final visual?) {
      visual.imageBytes = picture(shape.embedRelId);
      return visual.imageBytes != null;
    }
    if (shape.fontSizePt <= 0) shape.fontSizePt = 11;
    if (shape.textColor.isEmpty) shape.textColor = '000000';
    if (shape.textSource case final source?) {
      // Nothing of the text was changed by that.
      shape.textSource = PmlTextSource(
        xml: source.xml,
        text: source.text,
        fontSizePt: shape.fontSizePt,
        textColor: shape.textColor,
        textAlign: source.textAlign,
        rightToLeft: source.rightToLeft,
        textInsets: source.textInsets,
        definedInsetSides: source.definedInsetSides,
        textScale: source.textScale,
        lineSpacingReduction: source.lineSpacingReduction,
      );
    }
    for (final paragraph in shape.richText) {
      for (final run in paragraph.runs) {
        if (run.fontFamily.startsWith('+')) {
          run.fontFamily =
              themeFonts[run.fontFamily.startsWith('+mj')
                  ? 'major'
                  : 'minor'] ??
              '';
        }
      }
    }
    return shape.fillColor.isNotEmpty ||
        shape.gradient != null ||
        shape.strokeColor.isNotEmpty ||
        shape.text.trim().isNotEmpty;
  }
}

/// What a shape does when the columns and rows under it change.
enum SheetShapeMoves {
  /// It stays at its place on the sheet.
  none,

  /// It goes with the cell where it begins.
  withCells,

  /// It also becomes as large as its cells.
  andSizes,
}

/// A shape on a sheet, and where it is.
class SheetShape {
  const SheetShape._({
    required this.shape,
    required this.id,
    required this.anchor,
    required this.below,
    required this.start,
    required this.end,
    required this.position,
    required this.size,
    required this.moves,
    required this.prints,
    required this.within,
  });

  /// What it looks like. Its transform has only how it is turned.
  final PmlShape shape;

  /// Its number in the file.
  final int id;

  /// Which one of the drawings in the file it belongs to.
  final int anchor;

  /// How many charts and pictures of the sheet are under it.
  final int below;

  /// The cell where it begins, or null if it does not follow any.
  final SmlDrawingMarker? start;

  /// The cell where it ends, or null if it has a [size].
  final SmlDrawingMarker? end;

  /// The place on the sheet without a [start], in units of the file.
  final (int, int) position;
  final (int, int) size;

  /// What it does when columns and rows change.
  final SheetShapeMoves moves;

  /// Whether it is on paper, too.
  final bool prints;

  /// The part of the place that it has, as one of a group.
  final ({double left, double top, double width, double height})? within;

  /// The place on [sheet] in pixels, as long as columns and rows are not
  /// zoomed. Null if it is in hidden cells.
  ({double left, double top, double width, double height})? placeOn(
    SmlWorksheet sheet,
  ) {
    final whole = wholeOn(sheet);
    return box(whole.left, whole.top, whole.width, whole.height);
  }

  /// The cells where it begins and ends on [sheet].
  ({SmlDrawingMarker start, SmlDrawingMarker end}) markersOn(
    SmlWorksheet sheet,
  ) {
    if ((start, end) case (final start?, final end?)) {
      return (start: start, end: end);
    }
    final whole = wholeOn(sheet);
    SmlDrawingMarker at(double x, double y) {
      final (col, row) = (sheet.columnAt(x), sheet.rowAt(y));
      return (
        col: col,
        row: row,
        colEmu: DrawingmlVisualIo.pixelsToEmu(x - sheet.columnLeft(col)),
        rowEmu: DrawingmlVisualIo.pixelsToEmu(y - sheet.rowTop(row)),
      );
    }

    return (
      start: start ?? at(whole.left, whole.top),
      end: at(whole.left + whole.width, whole.top + whole.height),
    );
  }

  /// The place of the group, or that of the shape itself.
  ({double left, double top, double width, double height}) wholeOn(
    SmlWorksheet sheet,
  ) => _place(sheet, start, end, position, size);

  /// The place of the shape itself within that of its group, or null if
  /// nothing is left of it.
  ({double left, double top, double width, double height})? box(
    double left,
    double top,
    double width,
    double height,
  ) {
    if (within case final part?) {
      left += part.left * width;
      top += part.top * height;
      width *= part.width;
      height *= part.height;
    } else {
      // The cells of a shape that is turned by about a quarter are those that
      // it covers then.
      final angle = shape.transform.rotationDegrees % 180;
      if (angle >= 45 && angle < 135) {
        left += (width - height) / 2;
        top += (height - width) / 2;
        (width, height) = (height, width);
      }
    }
    return width < 0 || height < 0 || width == 0 && height == 0
        ? null
        : (left: left, top: top, width: width, height: height);
  }
}

({double left, double top, double width, double height}) _place(
  SmlWorksheet sheet,
  SmlDrawingMarker? start,
  SmlDrawingMarker? end,
  (int, int) position,
  (int, int) size,
) {
  double pixels(int units) => DrawingmlVisualIo.emuToPixels(units);
  double x(SmlDrawingMarker marker) =>
      sheet.columnLeft(marker.col) + pixels(marker.colEmu);
  double y(SmlDrawingMarker marker) =>
      sheet.rowTop(marker.row) + pixels(marker.rowEmu);
  final (left, top) = switch (start) {
    final start? => (x(start), y(start)),
    _ => (pixels(position.$1), pixels(position.$2)),
  };
  final (width, height) = switch (end) {
    final end? => (x(end) - left, y(end) - top),
    _ => (pixels(size.$1), pixels(size.$2)),
  };
  return (left: left, top: top, width: width, height: height);
}
