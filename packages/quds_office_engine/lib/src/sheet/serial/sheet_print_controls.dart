import '../../opc/opc_archive.dart';
import '../../opc/package_part.dart';
import '../../opc/relationships.dart';
import '../../xml/namespaces.dart';
import '../../xml/xml_node.dart';
import '../../xml/xml_reader.dart';
import '../model/sml_workbook.dart';

typedef SheetControlMarker = ({int col, int row, int colEmu, int rowEmu});

/// Static worksheet control appearance and print anchors.
class SheetPrintControl {
  const SheetPrintControl._({
    required this.start,
    required this.end,
    required this.label,
    required this.family,
    required this.size,
    required this.color,
    required this.state,
    this.preview,
  });

  final SheetControlMarker start;
  final SheetControlMarker end;
  final String label;
  final String? family;
  final double size;
  final String color;
  final int state;
  final PackagePart? preview;

  static const _excelVml = 'urn:schemas-microsoft-com:office:excel';
  static const _vmlDrawing = '${OfficeNamespaces.r}/vmlDrawing';
  static final _hidden = RegExp(
    r'(?:^|;)\s*visibility\s*:\s*hidden\b',
    caseSensitive: false,
  );
  static final _space = RegExp(r'[ \t\r\n]+');
  static final _rgb = RegExp(r'^#[a-fA-F0-9]{6}$');

  static List<SheetPrintControl> read(OpcPackage? package, String? sheetUri) {
    if (package == null || sheetUri == null) return const [];
    final links = package.relationshipsFor(sheetUri);
    if (!links
        .byType(_vmlDrawing)
        .any((link) => link.targetMode == RelationshipTargetMode.internal)) {
      return const [];
    }
    final sheetPart = package.getPart(sheetUri);
    if (sheetPart == null) return const [];
    final sheet = XmlDocument.parse(sheetPart.readText()).root;
    final id = sheet
        ?.firstChild('legacyDrawing', namespaceUri: OfficeNamespaces.x)
        ?.getAttribute('id', namespaceUri: OfficeNamespaces.r);
    if (sheet == null || id == null) return const [];
    final link = links.byId(id);
    if (link == null ||
        link.type != _vmlDrawing ||
        link.targetMode != RelationshipTargetMode.internal) {
      return const [];
    }
    final part = package.getPart(links.resolve(link));
    if (part == null || part.length > 1024 * 1024) return const [];
    final drawing = XmlDocument.parse(part.readText()).root;
    if (drawing == null) return const [];

    final shapes = {
      for (final shape in drawing.childrenNamed(
        'shape',
        namespaceUri: OfficeNamespaces.v,
      ))
        shape.getAttribute('id'): shape,
    };
    final controls = _worksheetChildren(sheet, 'controls').firstOrNull;
    if (controls == null) {
      // Excel can save a control as a static VML picture plus a hidden
      // DrawingML anchor, without a worksheet control entry.
      final drawingId = sheet
          .firstChild('drawing', namespaceUri: OfficeNamespaces.x)
          ?.getAttribute('id', namespaceUri: OfficeNamespaces.r);
      final anchorLink = drawingId == null ? null : links.byId(drawingId);
      if (anchorLink == null ||
          anchorLink.type != '${OfficeNamespaces.r}/drawing' ||
          anchorLink.targetMode != RelationshipTargetMode.internal) {
        return const [];
      }
      final anchors = package.getPart(links.resolve(anchorLink));
      if (anchors == null || anchors.length > 1024 * 1024) return const [];
      return _readDetachedPictures(package, anchors, part, shapes);
    }
    final appearances = <SheetPrintControl>[];
    final seen = <String>{};
    for (final control in _worksheetChildren(controls, 'control')) {
      final shapeId = control.getAttribute('shapeId');
      final shape = shapes['_x0000_s$shapeId'];
      if (shapeId == null || shape == null || !seen.add(shapeId)) continue;
      final data = shape.firstChild('ClientData', namespaceUri: _excelVml);
      if (data == null || _hidden.hasMatch(shape.getAttribute('style') ?? '')) {
        continue;
      }
      final controlProperties = control.firstChild(
        'controlPr',
        namespaceUri: OfficeNamespaces.x,
      );
      final printObject = data
          .firstChild('PrintObject', namespaceUri: _excelVml)
          ?.text
          .trim()
          .toLowerCase();
      if (printObject == 'false' || printObject == '0') continue;
      final anchor = controlProperties?.firstChild(
        'anchor',
        namespaceUri: OfficeNamespaces.x,
      );
      final start = _marker(anchor, 'from');
      final end = _marker(anchor, 'to');
      if (start == null || end == null || !_hasArea(start, end)) continue;
      final objectType = data.getAttribute('ObjectType');
      if (objectType == 'Pict') {
        // Embedded controls can supply a static image in controlPr. Read
        // only that internal image and leave the control package untouched.
        final previewId = controlProperties?.getAttribute(
          'id',
          namespaceUri: OfficeNamespaces.r,
        );
        final preview = _previewPart(package, sheetUri, previewId);
        if (preview != null) {
          appearances.add(_picture(start, end, preview));
        }
        continue;
      }
      if (objectType != 'Checkbox') continue;
      final textbox = shape.firstChild(
        'textbox',
        namespaceUri: OfficeNamespaces.v,
      );
      final font = textbox?.firstChild('div')?.firstChild('font');
      final label = textbox?.text.trim().replaceAll(_space, ' ') ?? '';
      if (label.length > 4096) continue;
      final fontSize = int.tryParse(font?.getAttribute('size') ?? '');
      final color = font?.getAttribute('color') ?? '';
      final checked = data
          .firstChild('Checked', namespaceUri: _excelVml)
          ?.text
          .trim();
      appearances.add(
        SheetPrintControl._(
          start: start,
          end: end,
          label: label,
          family: font?.getAttribute('face'),
          size: fontSize == null ? 8 : (fontSize / 20).clamp(1, 200),
          color: _rgb.hasMatch(color) ? color.substring(1) : '000000',
          state: switch (checked) {
            '1' => 1,
            '2' => 2,
            _ => 0,
          },
        ),
      );
    }
    return appearances;
  }

  static SheetPrintControl _picture(
    SheetControlMarker start,
    SheetControlMarker end,
    PackagePart preview,
  ) => SheetPrintControl._(
    start: start,
    end: end,
    label: '',
    family: null,
    size: 0,
    color: '',
    state: 0,
    preview: preview,
  );

  static PackagePart? _previewPart(
    OpcPackage package,
    String owner,
    String? id,
  ) {
    if (id == null) return null;
    final links = package.relationshipsFor(owner);
    final imageLink = links.byId(id);
    if (imageLink == null ||
        imageLink.type != RelationshipTypes.image ||
        imageLink.targetMode != RelationshipTargetMode.internal) {
      return null;
    }
    final part = package.getPart(links.resolve(imageLink));
    return part != null &&
            part.contentType == 'image/x-emf' &&
            part.length <= 1024 * 1024
        ? part
        : null;
  }

  static final _escapedName = RegExp(r'_x([0-9A-Fa-f]{4})_');

  static List<SheetPrintControl> _readDetachedPictures(
    OpcPackage package,
    PackagePart anchorPart,
    PackagePart vmlPart,
    Map<String?, XmlElement> shapes,
  ) {
    const xdr = OfficeNamespaces.xdr;
    final picturesByName = <String, PackagePart>{};
    for (final entry in shapes.entries) {
      final name = entry.key;
      final shape = entry.value;
      final data = shape.firstChild('ClientData', namespaceUri: _excelVml);
      final printObject = data
          ?.firstChild('PrintObject', namespaceUri: _excelVml)
          ?.text
          .trim()
          .toLowerCase();
      if (name == null ||
          data?.getAttribute('ObjectType') != 'Pict' ||
          printObject == '0' ||
          printObject == 'false' ||
          _hidden.hasMatch(shape.getAttribute('style') ?? '')) {
        continue;
      }
      final id = shape
          .firstChild('imagedata', namespaceUri: OfficeNamespaces.v)
          ?.getAttribute('relid', namespaceUri: OfficeNamespaces.o);
      final preview = _previewPart(package, vmlPart.uri, id);
      if (preview != null) {
        final decoded = name.replaceAllMapped(
          _escapedName,
          (match) => String.fromCharCode(int.parse(match[1]!, radix: 16)),
        );
        picturesByName[decoded] = preview;
      }
    }
    if (picturesByName.isEmpty) return const [];

    final XmlElement? drawing;
    try {
      drawing = XmlDocument.parse(anchorPart.readText()).root;
    } on XmlParseException {
      return const [];
    } on FormatException {
      return const [];
    }
    if (drawing?.namespaceUri != xdr || drawing?.localName != 'wsDr') {
      return const [];
    }
    final controls = <SheetPrintControl>[];
    for (final anchor in _children(drawing!, 'twoCellAnchor', xdr)) {
      final prints = anchor
          .firstChild('clientData', namespaceUri: xdr)
          ?.getAttribute('fPrintsWithSheet');
      if (prints == '0' || prints == 'false') continue;
      final props = anchor
          .firstChild('sp', namespaceUri: xdr)
          ?.firstChild('nvSpPr', namespaceUri: xdr)
          ?.firstChild('cNvPr', namespaceUri: xdr);
      final hidden = props?.getAttribute('hidden');
      if (hidden != '1' && hidden != 'true') continue;
      final preview = picturesByName.remove(props?.getAttribute('name'));
      if (preview == null) continue;
      final start = _marker(anchor, 'from', markerNamespace: xdr);
      final end = _marker(anchor, 'to', markerNamespace: xdr);
      if (start != null && end != null && _hasArea(start, end)) {
        controls.add(_picture(start, end, preview));
      }
    }
    return controls;
  }

  static bool _hasArea(SheetControlMarker start, SheetControlMarker end) =>
      (end.col > start.col ||
          end.col == start.col && end.colEmu > start.colEmu) &&
      (end.row > start.row ||
          end.row == start.row && end.rowEmu > start.rowEmu);

  static Iterable<XmlElement> _worksheetChildren(
    XmlElement parent,
    String name,
  ) => _children(parent, name, OfficeNamespaces.x);

  static Iterable<XmlElement> _children(
    XmlElement parent,
    String name,
    String namespace,
  ) sync* {
    for (final child in parent.childElements) {
      if (child.namespaceUri == namespace && child.localName == name) {
        yield child;
      } else if (child.namespaceUri == OfficeNamespaces.mc &&
          child.localName == 'AlternateContent') {
        final choice = child.firstChild(
          'Choice',
          namespaceUri: OfficeNamespaces.mc,
        );
        if (choice != null) {
          yield* choice.childrenNamed(name, namespaceUri: namespace);
        }
      }
    }
  }

  static SheetControlMarker? _marker(
    XmlElement? anchor,
    String name, {
    String markerNamespace = OfficeNamespaces.x,
  }) {
    final marker = anchor?.firstChild(name, namespaceUri: markerNamespace);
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
