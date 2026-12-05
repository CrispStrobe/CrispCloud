import '../../opc/opc_archive.dart';
import '../../opc/relationships.dart';
import '../../xml/namespaces.dart';
import '../../xml/xml_node.dart';
import '../model/sml_workbook.dart';

typedef SheetCheckboxMarker = ({int col, int row, int colEmu, int rowEmu});

/// Static print appearance of a checkbox with worksheet control anchors.
class SheetPrintCheckbox {
  const SheetPrintCheckbox._({
    required this.start,
    required this.end,
    required this.label,
    required this.family,
    required this.size,
    required this.color,
    required this.state,
  });

  final SheetCheckboxMarker start;
  final SheetCheckboxMarker end;
  final String label;
  final String? family;
  final double size;
  final String color;
  final int state;

  static const _excelVml = 'urn:schemas-microsoft-com:office:excel';
  static const _vmlDrawing = '${OfficeNamespaces.r}/vmlDrawing';
  static final _hidden = RegExp(
    r'(?:^|;)\s*visibility\s*:\s*hidden\b',
    caseSensitive: false,
  );
  static final _space = RegExp(r'[ \t\r\n]+');
  static final _rgb = RegExp(r'^#[a-fA-F0-9]{6}$');

  static List<SheetPrintCheckbox> read(OpcPackage? package, String? sheetUri) {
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
    if (controls == null) return const [];
    final checkboxes = <SheetPrintCheckbox>[];
    final seen = <String>{};
    for (final control in _worksheetChildren(controls, 'control')) {
      final shapeId = control.getAttribute('shapeId');
      final shape = shapes['_x0000_s$shapeId'];
      if (shapeId == null || shape == null || !seen.add(shapeId)) continue;
      final data = shape.firstChild('ClientData', namespaceUri: _excelVml);
      if (data == null ||
          data.getAttribute('ObjectType') != 'Checkbox' ||
          _hidden.hasMatch(shape.getAttribute('style') ?? '')) {
        continue;
      }
      final printObject = data
          .firstChild('PrintObject', namespaceUri: _excelVml)
          ?.text
          .trim()
          .toLowerCase();
      if (printObject == 'false' || printObject == '0') continue;
      final anchor = control
          .firstChild('controlPr', namespaceUri: OfficeNamespaces.x)
          ?.firstChild('anchor', namespaceUri: OfficeNamespaces.x);
      final start = _marker(anchor, 'from');
      final end = _marker(anchor, 'to');
      if (start == null ||
          end == null ||
          (end.col, end.colEmu) == (start.col, start.colEmu) ||
          (end.row, end.rowEmu) == (start.row, start.rowEmu) ||
          end.col < start.col ||
          end.row < start.row) {
        continue;
      }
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
      checkboxes.add(
        SheetPrintCheckbox._(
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
    return checkboxes;
  }

  static Iterable<XmlElement> _worksheetChildren(
    XmlElement parent,
    String name,
  ) sync* {
    for (final child in parent.childElements) {
      if (child.namespaceUri == OfficeNamespaces.x && child.localName == name) {
        yield child;
      } else if (child.namespaceUri == OfficeNamespaces.mc &&
          child.localName == 'AlternateContent') {
        final choice = child.firstChild(
          'Choice',
          namespaceUri: OfficeNamespaces.mc,
        );
        if (choice != null) {
          yield* choice.childrenNamed(name, namespaceUri: OfficeNamespaces.x);
        }
      }
    }
  }

  static SheetCheckboxMarker? _marker(XmlElement? anchor, String name) {
    final marker = anchor?.firstChild(name, namespaceUri: OfficeNamespaces.x);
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
