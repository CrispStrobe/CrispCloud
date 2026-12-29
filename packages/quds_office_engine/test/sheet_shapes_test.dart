import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

const _xdr =
    'http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing';
const _a = 'http://schemas.openxmlformats.org/drawingml/2006/main';

String _anchor(
  (int, int) from,
  (int, int) to,
  String body, {
  String editAs = '',
}) =>
    '<xdr:twoCellAnchor$editAs xmlns:xdr="$_xdr" xmlns:a="$_a">'
    '<xdr:from><xdr:col>${from.$1}</xdr:col><xdr:colOff>9525</xdr:colOff>'
    '<xdr:row>${from.$2}</xdr:row><xdr:rowOff>9525</xdr:rowOff></xdr:from>'
    '<xdr:to><xdr:col>${to.$1}</xdr:col><xdr:colOff>0</xdr:colOff>'
    '<xdr:row>${to.$2}</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:to>'
    '$body<xdr:clientData/></xdr:twoCellAnchor>';

String _shape(int id, String name, String preset, {String text = ''}) =>
    '<xdr:sp macro="" textlink=""><xdr:nvSpPr><xdr:cNvPr id="$id" '
    'name="$name"/><xdr:cNvSpPr/></xdr:nvSpPr><xdr:spPr><a:xfrm>'
    '<a:off x="0" y="0"/><a:ext cx="100" cy="100"/></a:xfrm>'
    '<a:prstGeom prst="$preset"><a:avLst/></a:prstGeom><a:solidFill>'
    '<a:srgbClr val="FFF2CC"/></a:solidFill></xdr:spPr><xdr:txBody>'
    '<a:bodyPr/><a:p><a:r><a:rPr lang="en-US"/><a:t>$text</a:t></a:r></a:p>'
    '</xdr:txBody></xdr:sp>';

/// A sheet with a chart, or without one, and with [anchors] on it.
Uint8List _file(List<String> anchors, {bool chart = true}) {
  final book = SmlWorkbook();
  final sheet = book.firstSheet;
  for (var row = 0; row < 3; row++) {
    sheet.cell(SmlCellRef(0, row)).value = 'k$row';
    sheet.cell(SmlCellRef(1, row)).value = row + 1.0;
  }
  sheet.drawings.add(
    SmlDrawing(
      visual: OfficeVisual(
        kind: OfficeVisualKind.chartColumn,
        points: OfficeVisual.sampleSteps(),
      ),
      sourceFromA1: 'B1',
      sourceToA1: 'B3',
    ),
  );
  final package = OpcPackage.openBytes(SheetSerializer().writeBytes(book));
  final part = _part(package);
  final text = part.readText();
  final end = text.lastIndexOf('</');
  final start = chart ? end : text.indexOf('>', text.indexOf('wsDr')) + 1;
  part.writeText(
    text.substring(0, start) + anchors.join() + text.substring(end),
  );
  return package.save();
}

SmlWorkbook _open(Uint8List bytes) => SheetDeserializer().readBytes(bytes);

PackagePart _part(OpcPackage package) => package.getPart(
  package.parts
      .singleWhere(
        (part) => part.contentType == OfficeContentTypes.spreadsheetDrawing,
      )
      .uri,
)!;

XmlElement _drawing(Uint8List bytes) =>
    XmlDocument.parse(_part(OpcPackage.openBytes(bytes)).readText()).root!;

List<String> _names(Uint8List bytes) => [
  for (final anchor in _drawing(bytes).childElements)
    anchor.childElements
            .map((child) => child.childElements.firstOrNull)
            .nonNulls
            .map((child) => child.firstChild('cNvPr')?.getAttribute('name'))
            .nonNulls
            .firstOrNull ??
        '',
];

String _place(Uint8List bytes, String name) {
  final anchor = _drawing(
    bytes,
  ).childElements.elementAt(_names(bytes).indexOf(name));
  String marker(String side) {
    final marker = anchor.firstChild(side)!;
    return [
      for (final part in ['col', 'row']) marker.firstChild(part)!.text,
    ].join(',');
  }

  return '${marker('from')} ${marker('to')}';
}

void main() {
  final shapes = [
    _anchor((0, 14), (2, 18), _shape(20, 'Note', 'rect', text: 'Look here')),
    _anchor(
      (3, 14),
      (5, 18),
      _shape(21, 'Star', 'star5'),
      editAs: ' editAs="oneCell"',
    ),
    _anchor(
      (6, 14),
      (8, 18),
      _shape(22, 'Fixed', 'ellipse'),
      editAs: ' editAs="absolute"',
    ),
  ];

  test('shapes stay beside a chart that is saved again', () {
    final book = _open(_file(shapes));
    expect(book.firstSheet.drawings, hasLength(1));
    final chart = book.firstSheet.drawings.single.visual.title;
    final saved = SheetSerializer().writeBytes(book);
    expect(_names(saved), hasLength(4));
    expect(_names(saved).skip(1), ['Note', 'Star', 'Fixed']);
    expect(_drawing(saved).text, contains('Look here'));

    book.firstSheet.drawings.single.offsetX += 5;
    final moved = SheetSerializer().writeBytes(book);
    expect(_names(moved).skip(1), ['Note', 'Star', 'Fixed']);

    // Every object has a number of its own.
    final ids = RegExp(r'cNvPr id="(\d+)"')
        .allMatches(_part(OpcPackage.openBytes(moved)).readText())
        .map((match) => match[1])
        .toList();
    expect(ids.toSet(), hasLength(ids.length));

    final again = _open(moved);
    expect(again.firstSheet.drawings.single.visual.title, chart);
    again.firstSheet.drawings.clear();
    expect(_names(SheetSerializer().writeBytes(again)), [
      'Note',
      'Star',
      'Fixed',
    ]);
  });

  for (final chart in [true, false]) {
    test('shapes move with their cells, ${chart ? 'with' : 'without'} '
        'a chart', () {
      final book = _open(_file(shapes, chart: chart));
      final sheet = book.firstSheet;
      Uint8List saved() => SheetSerializer().writeBytes(book);
      SmlStructureEdit insert(int at, int count, {bool rows = true}) =>
          SmlStructureEdit(book, sheet, rows: rows, at: at, count: count)
            ..apply();
      insert(2, 3);
      expect(_place(saved(), 'Note'), '0,17 2,21');
      expect(_place(saved(), 'Star'), '3,17 5,21');
      expect(_place(saved(), 'Fixed'), '6,14 8,18');
      // Within the shapes, only those that keep their size do so.
      final within = insert(19, 2);
      expect(_place(saved(), 'Note'), '0,17 2,23');
      expect(_place(saved(), 'Star'), '3,17 5,21');
      within.undo();
      expect(_place(saved(), 'Note'), '0,17 2,21');
      within.apply();
      insert(1, 1, rows: false);
      expect(_place(saved(), 'Note'), '0,17 3,23');
      expect(_place(saved(), 'Star'), '4,17 6,21');
      SmlStructureEdit(
        book,
        sheet,
        rows: true,
        at: 10,
        count: 10,
        delete: true,
      ).apply();
      expect(_place(saved(), 'Note'), '0,10 3,13');
    });
  }

  group('the shapes of a sheet', () {
    SheetShape only(String body, {(int, int) to = (5, 5), String? anchor}) {
      final book = _open(_file([anchor ?? _anchor((3, 1), to, body)]));
      return SheetShapes.of(book, book.firstSheet).single;
    }

    test('are read with their place and their order', () {
      final chart = _file([
        _anchor((3, 1), (5, 5), _shape(20, 'Star', 'star5', text: 'Look')),
      ]);
      final book = _open(chart);
      final sheet = book.firstSheet;
      final star = SheetShapes.of(book, sheet).single;
      expect(star.id, 20);
      expect(star.below, 1);
      expect(star.shape.text, 'Look');
      expect(star.shape.fillColor, 'FFF2CC');
      expect(star.shape.preset, PmlShapePreset.freeform);
      expect(star.shape.fontSizePt, 11);
      // Its outline fits its cells, not the older size in the file.
      final place = star.placeOn(sheet)!;
      expect(place.left, sheet.columnLeft(3) + 1);
      expect(place.left + place.width, sheet.columnLeft(5));
      expect(place.top, sheet.rowTop(1) + 1);
      expect(star.shape.pathWidth, closeTo(place.width * 9525, 1));
      // They are not read twice.
      expect(SheetShapes.of(book, sheet).single, same(star));

      // Under the chart.
      final part = sheet.sourceDrawingAttachment!.part;
      final text = part.readText();
      final at = text.indexOf('>', text.indexOf('wsDr')) + 1;
      part.writeText(
        text.substring(0, at) +
            _anchor((0, 5), (1, 6), _shape(21, 'Low', 'rect')) +
            text.substring(at),
      );
      expect(
        [for (final shape in SheetShapes.of(book, sheet)) shape.below],
        [0, 1],
      );
    });

    test('that are hidden or have nothing to be seen are left out', () {
      final book = _open(
        _file([
          _anchor(
            (3, 1),
            (5, 5),
            _shape(
              20,
              'It',
              'rect',
            ).replaceFirst('id="20"', 'id="20" hidden="1"'),
          ),
          _anchor(
            (3, 1),
            (5, 5),
            _shape(21, 'Empty', 'rect').replaceFirst(
              '<a:solidFill><a:srgbClr val="FFF2CC"/></a:solidFill>',
              '<a:noFill/>',
            ),
          ),
        ]),
      );
      expect(SheetShapes.of(book, book.firstSheet), isEmpty);
      expect(SheetShapes.of(SmlWorkbook(), SmlWorkbook().firstSheet), isEmpty);
    });

    test('are found by a cell and a size, or without cells', () {
      final one = only(
        '',
        anchor: _anchor((3, 1), (5, 5), _shape(20, 'It', 'rect'))
            .replaceAll('twoCellAnchor', 'oneCellAnchor')
            .replaceFirst(
              RegExp('<xdr:to>.*</xdr:to>'),
              '<xdr:ext cx="952500" cy="476250"/>',
            ),
      );
      final sheet = SmlWorkbook().firstSheet;
      expect(one.end, isNull);
      expect(one.placeOn(sheet), (
        left: sheet.columnLeft(3) + 1,
        top: sheet.rowTop(1) + 1,
        width: 100.0,
        height: 50.0,
      ));
      expect(one.markersOn(sheet).end.row, sheet.rowAt(sheet.rowTop(1) + 51));

      final free = only(
        '',
        anchor: _anchor((3, 1), (5, 5), _shape(20, 'It', 'rect'))
            .replaceAll('twoCellAnchor', 'absoluteAnchor')
            .replaceFirst(
              RegExp('<xdr:from>.*</xdr:to>'),
              '<xdr:pos x="95250" y="190500"/>'
              '<xdr:ext cx="952500" cy="476250"/>',
            ),
      );
      expect(free.start, isNull);
      expect(free.placeOn(sheet), (
        left: 10.0,
        top: 20.0,
        width: 100.0,
        height: 50.0,
      ));
    });

    test('of a group have their part of its place', () {
      String child(int id, int x) => _shape(
        id,
        'Part',
        'rect',
      ).replaceFirst('<a:off x="0" y="0"/>', '<a:off x="$x" y="0"/>');
      final book = _open(
        _file([
          _anchor(
            (0, 0),
            (2, 4),
            '<xdr:grpSp><xdr:nvGrpSpPr><xdr:cNvPr id="30" name="All"/>'
            '<xdr:cNvGrpSpPr/></xdr:nvGrpSpPr><xdr:grpSpPr><a:xfrm>'
            '<a:off x="0" y="0"/><a:ext cx="400" cy="200"/>'
            '<a:chOff x="0" y="0"/><a:chExt cx="200" cy="100"/></a:xfrm>'
            '</xdr:grpSpPr>${child(31, 0)}${child(32, 100)}</xdr:grpSp>',
          ),
        ]),
      );
      final shapes = SheetShapes.of(book, book.firstSheet);
      expect([for (final shape in shapes) shape.id], [31, 32]);
      expect(
        [for (final shape in shapes) shape.within],
        [
          (left: 0.0, top: 0.0, width: 0.5, height: 1.0),
          (left: 0.5, top: 0.0, width: 0.5, height: 1.0),
        ],
      );
    });

    test('that are turned by a quarter have the cells they cover', () {
      final turned = only(
        _shape(
          20,
          'It',
          'rect',
        ).replaceFirst('<a:xfrm>', '<a:xfrm rot="5400000">'),
      );
      expect(turned.box(0, 0, 40, 100), (
        left: -30.0,
        top: 30.0,
        width: 100.0,
        height: 40.0,
      ));
    });

    test('are in PDF files', () {
      String pdf(List<String> anchors) {
        final bytes = OfficePdfExport.workbook(
          _open(_file(anchors, chart: false)),
        );
        return RegExp(r'stream\n([\s\S]*?)\nendstream')
            .allMatches(latin1.decode(bytes))
            .map(
              (match) => latin1.decode(zlib.decode(latin1.encode(match[1]!))),
            )
            .join();
      }

      final star = _anchor((3, 1), (5, 5), _shape(20, 'Star', 'star5'));
      const color = '1 0.949 0.800 rg';
      expect(pdf([star]), contains(color));
      expect(
        pdf([
          star.replaceFirst(
            '<xdr:clientData/>',
            '<xdr:clientData fPrintsWithSheet="0"/>',
          ),
        ]),
        isNot(contains(color)),
      );
    });
  });

  test('a copy of a sheet has its shapes, also after undoing', () {
    final bytes = _file([
      _anchor(
        (4, 1),
        (6, 4),
        _shape(
          20,
          'Note',
          'rect',
          text: 'Read me',
        ).replaceFirst('textlink=""', 'textlink="Sheet1!\$A\$1"'),
      ),
      _anchor(
        (4, 5),
        (6, 8),
        '<xdr:sp macro="" textlink=""><xdr:nvSpPr><xdr:cNvPr id="21" '
        'name="Control"><a:extLst><a:ext uri="x"><x:compatExt xmlns:x="x" '
        'spid="_x0000_s1"/></a:ext></a:extLst></xdr:cNvPr><xdr:cNvSpPr/>'
        '</xdr:nvSpPr><xdr:spPr/></xdr:sp>',
      ),
    ]);
    for (final withChart in [true, false]) {
      final book = _open(bytes);
      if (!withChart) book.firstSheet.drawings.clear();
      final copy = SmlSheets.copy(book, book.firstSheet, 'My copy');
      expect(copy.drawings, hasLength(withChart ? 1 : 0));
      final edit = SmlSheetsEdit.insert(book, copy, 1)..apply();
      expect(SheetShapes.of(book, copy), hasLength(1));
      edit.undo();
      // Not in the workbook, so not in its file either.
      final without = OpcPackage.openBytes(SheetSerializer().writeBytes(book));
      expect(
        without.parts.where((part) => part.uri.contains('/worksheets/')),
        hasLength(1),
      );
      expect(
        without.parts.where((part) => part.uri.contains('/drawings/')),
        hasLength(1),
      );
      // Another sheet does not get what the copy had.
      book.sheets.add(SmlWorksheet(name: 'Other', sheetId: 7));
      edit.apply();
      final saved = SheetSerializer().writeBytes(book);
      final again = _open(saved);
      expect(
        [for (final sheet in again.sheets) sheet.name],
        ['Sheet1', 'My copy', 'Other'],
      );
      expect(
        [for (final sheet in again.sheets) SheetShapes.of(again, sheet).length],
        [1, 1, 0],
      );
      final package = OpcPackage.openBytes(saved);
      final drawings = [
        for (final part in package.parts)
          if (part.contentType == OfficeContentTypes.spreadsheetDrawing)
            package.getPart(part.uri)!.readText(),
      ];
      expect(drawings, hasLength(2));
      // Controls have more than a shape and stay behind.
      expect(
        drawings.where((text) => text.contains('"Control"')),
        hasLength(1),
      );
      expect(
        drawings.where((text) => text.contains('My copy\'!\$A\$1')),
        hasLength(1),
      );
      // The copy of a copy, from a file.
      final third = SmlSheets.copy(again, again.sheets[1], 'Third');
      SmlSheetsEdit.insert(again, third, 2).apply();
      expect(SheetShapes.of(again, third).single.shape.name, 'Note');
    }
  });
}
