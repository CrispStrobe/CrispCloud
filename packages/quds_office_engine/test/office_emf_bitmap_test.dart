import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  test(
    'embedded EMF decodes padded bottom-up BGR rows and their placement',
    () {
      final preview = OfficeEmfBitmap.decode(_emf())!;
      expect((preview.width, preview.height), (3, 3));
      expect(preview.alpha, [0, 0, 0, 0, 255, 0, 0, 255, 0]);
      expect(preview.rgb.sublist(12, 15), [255, 0, 0]);
      expect(preview.rgb.sublist(21, 24), [0, 0, 255]);
      expect(PdfImageCodec.decode(_emf())!.rgb, preview.rgb);
    },
  );

  test(
    'EMF rejects unsupported operations and bitmap lengths outside the record',
    () {
      final foreignRecord = _emf();
      ByteData.sublistView(foreignRecord).setUint32(88, 42, Endian.little);
      expect(OfficeEmfBitmap.decode(foreignRecord), isNull);
      final invalidOffset = _emf();
      ByteData.sublistView(
        invalidOffset,
      ).setUint32(88 + 56, 2048, Endian.little);
      expect(OfficeEmfBitmap.decode(invalidOffset), isNull);
    },
  );

  test('EMF permits an in-bounds repeat of a solid background fill', () {
    final preview = OfficeEmfBitmap.decode(_emfWithBackground())!;
    expect(preview.alpha, isNull);
    expect(preview.rgb.sublist(0, 3), [255, 255, 255]);
    expect(preview.rgb.sublist(12, 15), [255, 0, 0]);

    expect(OfficeEmfBitmap.decode(_emfWithBackground(partialWidth: 3)), isNull);
    expect(
      OfficeEmfBitmap.decode(_emfWithBackground(partialBrush: 0x80000004)),
      isNull,
    );
  });

  test('EMF print sampling uses DIB pixel centers inside its canvas', () {
    final preview = OfficeEmfBitmap.decodePreview(
      _emfWithBackground(wideDib: true),
    )!;
    expect(preview.dib, (x: 1, y: 1, width: 2, height: 2));
    expect(preview.samplePrintDib(), [128, 128, 128]);
  });

  test(
    'workbook saves the original EMF and prints the actual small anchor',
    () {
      final sheet = SmlWorksheet(name: 'Drawing', sheetId: 1)
        ..pageSetup = SmlPageSetup()
        ..cellA1('A1').value = 'Marker';
      sheet.drawings.add(
        SmlDrawing(
          col: 0,
          row: 0,
          importedEndMarker: (col: 0, row: 0, colEmu: 101600, rowEmu: 76200),
          visual: OfficeVisual(
            kind: OfficeVisualKind.picture,
            imageBytes: _emf(),
          ),
        ),
      );
      final package = SheetSerializer().write(SmlWorkbook(sheets: [sheet]));
      final media = package.parts.singleWhere(
        (part) => part.uri.endsWith('.emf'),
      );
      expect(media.contentType, 'image/x-emf');
      expect(media.readBytes(), _emf());

      final workbook = SheetDeserializer().read(package);
      final pdf = PdfFile.open(OfficePrint.workbook(workbook));
      final image = pdf.displayList(0).ops.whereType<PdfDrawImage>().single;
      expect(image.placeholder, isFalse);
      expect(image.width, closeTo(8, .01));
      expect(image.height, closeTo(6, .01));
      expect((image.pixelWidth, image.pixelHeight), (3, 3));
    },
  );
  test(
    'edited workbook preserves ActiveX data and prints its static EMF preview',
    () {
      final sheet = SmlWorksheet(name: 'Control preview', sheetId: 1)
        ..pageSetup = SmlPageSetup()
        ..printArea = SmlRange.parse('A1:B2');
      final package = SheetSerializer().write(SmlWorkbook(sheets: [sheet]));
      const sheetUri = '/xl/worksheets/sheet1.xml';
      const controlUri = '/xl/activeX/activeX1.xml';
      const binaryUri = '/xl/activeX/activeX1.bin';
      const binaryType = 'application/vnd.ms-office.activeX';
      const controlType = 'application/vnd.ms-office.activeX+xml';
      const binaryRel =
          'http://schemas.microsoft.com/office/2006/relationships/activeXControlBinary';
      final binary = Uint8List.fromList([0x21, 0x43, 0x65, 0x87]);
      package.createPart(binaryUri, binaryType).writeBytes(binary);
      final controlPart = package.createPart(controlUri, controlType);
      final persistence = controlPart.relationships.add(
        type: binaryRel,
        target: 'activeX1.bin',
      );
      controlPart.writeText('''
<ax:ocx xmlns:ax="http://schemas.microsoft.com/office/2006/activeX"
  xmlns:r="${OfficeNamespaces.r}" ax:persistence="persistStreamInit"
  r:id="${persistence.id}"/>''');
      package
          .createPart('/xl/media/preview.emf', 'image/x-emf')
          .writeBytes(_emf());
      package
          .createPart(
            '/xl/drawings/control.vml',
            'application/vnd.openxmlformats-officedocument.vmlDrawing',
          )
          .writeText('''
<xml xmlns:v="${OfficeNamespaces.v}" xmlns:e="urn:schemas-microsoft-com:office:excel">
  <v:shape id="_x0000_s1025"><e:ClientData ObjectType="Pict"/></v:shape>
</xml>''');
      final links = package.relationshipsFor(sheetUri);
      final drawing = links.add(
        type: '${OfficeNamespaces.r}/vmlDrawing',
        target: '../drawings/control.vml',
      );
      final preview = links.add(
        type: RelationshipTypes.image,
        target: '../media/preview.emf',
      );
      final control = links.add(
        type: '${OfficeNamespaces.r}/control',
        target: '../activeX/activeX1.xml',
      );
      final worksheet = package.getPart(sheetUri)!;
      worksheet.writeText(
        worksheet.readText().replaceFirst('</worksheet>', '''
<legacyDrawing xmlns:r="${OfficeNamespaces.r}" r:id="${drawing.id}"/>
<controls xmlns:r="${OfficeNamespaces.r}" xmlns:xdr="${OfficeNamespaces.xdr}">
  <control shapeId="1025" r:id="${control.id}"><controlPr r:id="${preview.id}"><anchor>
    <from><xdr:col>0</xdr:col><xdr:colOff>0</xdr:colOff><xdr:row>0</xdr:row><xdr:rowOff>0</xdr:rowOff></from>
    <to><xdr:col>0</xdr:col><xdr:colOff>104140</xdr:colOff><xdr:row>0</xdr:row><xdr:rowOff>78740</xdr:rowOff></to>
  </anchor></controlPr></control>
</controls>
</worksheet>'''),
      );
      final imported = SheetDeserializer().readBytes(package.save());
      imported.firstSheet.cellA1('B2').value = 'Edited';
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(imported),
      );
      expect(book.firstSheet.cellA1('B2').value, 'Edited');
      final saved = book.package!;
      expect(saved.getPart(binaryUri)!.contentType, binaryType);
      expect(saved.getPart(binaryUri)!.readBytes(), binary);
      expect(saved.getPart(controlUri)!.contentType, controlType);
      expect(saved.getPart(controlUri)!.readBytes(), controlPart.readBytes());
      final savedSheet = saved.getPart(sheetUri)!;
      final savedLinks = saved.relationshipsFor(sheetUri);
      expect(savedSheet.readText(), contains('r:id="${control.id}"'));
      expect(savedLinks.resolve(savedLinks.byId(control.id)!), controlUri);
      final savedControl = saved.relationshipsFor(controlUri);
      final savedPersistence = savedControl.byId(persistence.id)!;
      expect(savedPersistence.type, binaryRel);
      expect(savedControl.resolve(savedPersistence), binaryUri);
      final page = PdfFile.open(OfficePrint.workbook(book)).displayList(0);
      final image = page.ops.whereType<PdfDrawImage>().single;
      expect(image.placeholder, isFalse);
      expect((image.pixelWidth, image.pixelHeight), (3, 3));
      expect(image.width, closeTo(8.2, .01));
      expect(image.height, closeTo(6.2, .01));

      book.firstSheet.pageSetup!.scale = 70;
      final scaled = PdfFile.open(OfficePrint.workbook(book)).displayList(0);
      final scaledImage = scaled.ops.whereType<PdfDrawImage>().single;
      expect(scaledImage.width, closeTo(5.25, .01));
      expect(scaledImage.height, closeTo(3.85, .01));

      worksheet.writeText(worksheet.readText().replaceFirst('78740', '104140'));
      final square = SheetDeserializer().readBytes(package.save());
      square.firstSheet.pageSetup!.scale = 70;
      final squarePage = PdfFile.open(
        OfficePrint.workbook(square),
      ).displayList(0);
      final squareImage = squarePage.ops.whereType<PdfDrawImage>().single;
      expect(squareImage.width, closeTo(6.44, .01));
      expect(squareImage.height, closeTo(6.44, .01));
    },
  );
  test('worksheet PDF prints a detached VML control preview', () {
    final sheet = SmlWorksheet(name: 'Control preview', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1:B2');
    final package = SheetSerializer().write(SmlWorkbook(sheets: [sheet]));
    const sheetUri = '/xl/worksheets/sheet1.xml';
    const vmlUri = '/xl/drawings/control.vml';
    const drawingUri = '/xl/drawings/control.xml';
    final links = package.relationshipsFor(sheetUri);
    final drawing = links.add(
      type: '${OfficeNamespaces.r}/drawing',
      target: '../drawings/control.xml',
    );
    final legacy = links.add(
      type: '${OfficeNamespaces.r}/vmlDrawing',
      target: '../drawings/control.vml',
    );
    final image = package
        .relationshipsFor(vmlUri)
        .add(type: RelationshipTypes.image, target: '../media/preview.emf');
    package
        .createPart('/xl/media/preview.emf', 'image/x-emf')
        .writeBytes(_emf());
    package
        .createPart(
          vmlUri,
          'application/vnd.openxmlformats-officedocument.vmlDrawing',
        )
        .writeText('''
<xml xmlns:v="${OfficeNamespaces.v}" xmlns:o="${OfficeNamespaces.o}"
    xmlns:e="urn:schemas-microsoft-com:office:excel">
  <v:shape id="Test_x0020_control">
    <e:ClientData ObjectType="Pict"/><v:imagedata o:relid="${image.id}"/>
  </v:shape>
</xml>''');
    package
        .createPart(drawingUri, OfficeContentTypes.spreadsheetDrawing)
        .writeText('''
<xdr:wsDr xmlns:xdr="${OfficeNamespaces.xdr}" xmlns:mc="${OfficeNamespaces.mc}">
  <mc:AlternateContent><mc:Choice Requires="xdr">
    <xdr:twoCellAnchor>
      <xdr:from><xdr:col>0</xdr:col><xdr:colOff>0</xdr:colOff><xdr:row>0</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:from>
      <xdr:to><xdr:col>0</xdr:col><xdr:colOff>101600</xdr:colOff><xdr:row>0</xdr:row><xdr:rowOff>76200</xdr:rowOff></xdr:to>
      <xdr:sp><xdr:nvSpPr><xdr:cNvPr name="Test control" hidden="1"/></xdr:nvSpPr></xdr:sp>
    </xdr:twoCellAnchor>
  </mc:Choice></mc:AlternateContent>
</xdr:wsDr>''');
    final worksheet = package.getPart(sheetUri)!;
    worksheet.writeText(
      worksheet.readText().replaceFirst('</worksheet>', '''
<drawing xmlns:r="${OfficeNamespaces.r}" r:id="${drawing.id}"/>
<legacyDrawing xmlns:r="${OfficeNamespaces.r}" r:id="${legacy.id}"/>
</worksheet>'''),
    );
    final book = SheetDeserializer().readBytes(package.save());
    final page = PdfFile.open(OfficePrint.workbook(book)).displayList(0);
    final preview = page.ops.whereType<PdfDrawImage>().single;
    expect(preview.placeholder, isFalse);
    expect((preview.pixelWidth, preview.pixelHeight), (3, 3));
    expect(preview.width, closeTo(8, .01));
    expect(preview.height, closeTo(6, .01));
  });
}

Uint8List _emfWithBackground({
  int partialWidth = 2,
  int partialBrush = 0x80000000,
  bool wideDib = false,
}) {
  const header = 88;
  const selectSize = 12;
  const fillSize = 100;
  final original = _emf(wideDib: wideDib);
  final bytes = Uint8List(original.length + 2 * (selectSize + fillSize));
  bytes.setRange(0, header, original);
  final data = ByteData.sublistView(bytes);
  void dword(int offset, int value) =>
      data.setUint32(offset, value, Endian.little);
  dword(48, bytes.length);
  dword(52, 7);
  var offset = header;
  void fill(int brush, int x, int width) {
    dword(offset, 37); // SELECTOBJECT
    dword(offset + 4, selectSize);
    dword(offset + 8, brush);
    offset += selectSize;
    dword(offset, 76); // BITBLT
    dword(offset + 4, fillSize);
    dword(offset + 24, x);
    dword(offset + 32, width);
    dword(offset + 36, 3);
    dword(offset + 40, 0x00f00021); // PATCOPY
    offset += fillSize;
  }

  fill(0x80000000, 0, 3);
  fill(partialBrush, 1, partialWidth);
  bytes.setRange(offset, bytes.length, original, header);
  return bytes;
}

Uint8List _emf({bool wideDib = false}) {
  const header = 88;
  final bitmapLength = wideDib ? 16 : 8;
  final copy = 120 + bitmapLength;
  const eof = 20;
  final bytes = Uint8List(header + copy + eof);
  final data = ByteData.sublistView(bytes);
  void dword(int offset, int value) =>
      data.setUint32(offset, value, Endian.little);
  void word(int offset, int value) =>
      data.setUint16(offset, value, Endian.little);
  dword(0, 1);
  dword(4, header);
  dword(16, 2);
  dword(20, 2);
  dword(40, 0x464d4520);
  dword(44, 0x10000);
  dword(48, bytes.length);
  dword(52, 3);

  void record(int index, int value) => dword(header + index * 4, value);
  record(0, 81);
  record(1, copy);
  record(6, 1);
  record(7, 1);
  record(10, wideDib ? 2 : 1);
  record(11, 2);
  record(12, 80);
  record(13, 40);
  record(14, 120);
  record(15, bitmapLength);
  record(17, 0x00cc0020);
  record(18, wideDib ? 2 : 1);
  record(19, 2);
  dword(header + 80, 40);
  dword(header + 84, wideDib ? 2 : 1);
  dword(header + 88, 2);
  word(header + 92, 1);
  word(header + 94, 24);
  bytes.setRange(
    header + 120,
    header + copy,
    wideDib
        ? [255, 0, 0, 255, 255, 255, 0, 0, 0, 0, 255, 0, 255, 0, 0, 0]
        : [255, 0, 0, 0, 0, 0, 255, 0],
  );
  dword(header + copy, 14);
  dword(header + copy + 4, eof);
  dword(header + copy + 16, eof);
  return bytes;
}
