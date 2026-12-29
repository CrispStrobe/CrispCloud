import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as raster;
import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  final SfntFont? font = _tryFont();

  test('printing places a vector PDF on landscape paper with margins', () {
    final canvas = PdfCanvas(200, 300)..fillRect(0, 0, 200, 300, 'FFFFFF');
    final source = PdfFile.open(
      (PdfDocument()..addPage(
            PdfPage(
              width: 200,
              height: 300,
              content: canvas.toStream(),
              links: const [
                PdfLinkAnnot(
                  x: 0,
                  y: 0,
                  width: 20,
                  height: 20,
                  uri: 'https://example.com',
                ),
              ],
            ),
          ))
          .save(),
    );
    final output = PdfFile.open(
      source.placePagesOnPaper(
        [0],
        const PdfPaperPlacement(
          paper: (width: 300, height: 500),
          landscape: true,
          margin: 50,
          border: true,
        ),
      ),
    );
    final page = output.pageAt(0);
    expect((page.width, page.height), (500, 300));
    expect(output.displayList(0).error, isNull);
    final link = output.annotsOn(0).single;
    expect(link.uri, 'https://example.com');
    expect(link.rect.x, closeTo(183.3333, 0.001));
    expect(link.rect.y, closeTo(50, 0.001));
    expect(link.rect.width, closeTo(13.3333, 0.001));
    expect(source.pageAt(0).width, 200);
    final content = output.store.asArray(output.pageDict(0)['Contents'])!;
    final border = output.store.streamBytes(content.items.last)!;
    expect(
      String.fromCharCodes(border),
      contains('400.000000 200.000000 re S'),
    );
  });

  test(
    'sheet overrides repaginate while retaining the worksheet print area',
    () {
      final sheet =
          SmlWorksheet(
              name: 'Wide',
              sheetId: 1,
              pageSetup: SmlPageSetup(orientation: SmlPageOrientation.portrait),
            )
            ..printArea = const SmlRange(SmlCellRef(0, 0), SmlCellRef(8, 0))
            ..cellA1('A1').value = 'First'
            ..cellA1('I1').value = 'Last'
            ..cellA1('J1').value = 'Excluded';
      for (var col = 0; col < 10; col++) {
        sheet.setColumnWidth(col, 300);
      }
      final book = SmlWorkbook(sheets: [sheet]);
      final pdf = PdfFile.open(
        OfficePdfExport.workbook(
          book,
          options: const PdfSheetPrintOptions(
            useWorksheetPageSetup: true,
            paperOverride: (width: 612, height: 792),
            landscapeOverride: true,
            marginOverride: 18,
            fitOverride: true,
            fitWidthOnly: true,
            pageBorder: true,
          ),
        ),
      );
      expect(pdf.pageCount, 1);
      expect((pdf.pageAt(0).width, pdf.pageAt(0).height), (792, 612));
      final text = pdf.displayList(0).runs.map((run) => run.text).join(' ');
      expect(text, contains('First'));
      expect(text, contains('Last'));
      expect(text, isNot(contains('Excluded')));
      expect(sheet.pageSetup!.orientation, SmlPageOrientation.portrait);
    },
  );

  test('imported A4 grids snap the narrow top margin at print scale', () {
    for (final (scale, inches, expected) in [
      (100, 0.0, 14.0),
      (54, .198, 14.04),
      (56, 4 / 25.4, 14.56),
      (57, 0.1, 14.25),
      (60, .2, 14.4),
    ]) {
      final sheet = SmlWorksheet(name: 'Margins', sheetId: 1)
        ..pageSetup = SmlPageSetup(
          marginTopIn: inches,
          scale: scale,
          printGridlines: true,
        );
      sheet.cellA1('A1').value = 'First row';
      final workbook = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
      );
      double firstGridY(PdfSheetPrintOptions options) {
        final pdf = PdfFile.open(
          OfficePrint.workbook(workbook, options: options),
        );
        return pdf
            .displayList(0)
            .ops
            .whereType<PdfStrokePath>()
            .first
            .points
            .first
            .y;
      }

      expect(
        firstGridY(const PdfSheetPrintOptions(useWorksheetPageSetup: true)),
        closeTo(expected, .001),
      );
      expect(
        firstGridY(
          const PdfSheetPrintOptions(
            useWorksheetPageSetup: true,
            marginOverride: 6,
          ),
        ),
        closeTo(6, .001),
      );
      expect(workbook.firstSheet.pageSetup!.marginTopIn, inches);
    }
  });

  test('XLSX one-cell pictures use authored offsets and scaled extents', () {
    final sheet = SmlWorksheet(name: 'Pictures', sheetId: 1)
      ..printArea = SmlRange.parse('A1:D6')
      ..pageSetup = SmlPageSetup(
        scale: 50,
        marginLeftIn: 0.7,
        marginTopIn: 0.75,
      )
      ..drawings.add(
        SmlDrawing(
          col: 0,
          row: 0,
          offsetX: 16,
          offsetY: 8,
          visual: OfficeVisual(
            kind: OfficeVisualKind.picture,
            imageBytes: PngBytes.rgba(
              width: 8,
              height: 8,
              plot: (x, y, rgba) {
                rgba[0] = 100;
                rgba[1] = 120;
                rgba[2] = 140;
                rgba[3] = x < y ? 0 : 255;
              },
            ),
            width: 30,
            height: 24,
          ),
        ),
      );
    final source = SheetSerializer().write(SmlWorkbook(sheets: [sheet]));
    final part = source.getPart('/xl/drawings/sheet1_drawing.xml')!;
    final original = part.readText();
    expect(original, contains('<a:ext cx="381000" cy="304800"'));
    part.writeText(
      original.replaceFirst(
        '<a:ext cx="381000" cy="304800"',
        '<a:ext cx="1270000" cy="1016000"',
      ),
    );
    final book = SheetDeserializer().read(source);
    final drawing = book.firstSheet.drawings.single;
    expect(drawing.importedOneCellPicture, isTrue);
    expect((drawing.visual.width, drawing.visual.height), (30, 24));

    final bytes = OfficePrint.workbook(book);
    final content = _inflated(bytes).join();
    expect(
      RegExp('/Interpolate true').allMatches(String.fromCharCodes(bytes)),
      hasLength(2),
    );
    expect(content, contains('56 57 15 12 re\nW n'));
    expect(content, contains('0.500 0 0 0.500 56 57 cm'));
    expect(content, contains('30 0 0 -24 0 24 cm\n/Im1 Do'));
  });

  test(
    'two-cell pictures that move without resizing keep their print extent',
    () {
      final sheet = SmlWorksheet(name: 'Pictures', sheetId: 1)
        ..pageSetup = SmlPageSetup(scale: 50)
        ..printArea = SmlRange.parse('A1:D6')
        ..drawings.add(
          SmlDrawing(
            col: 0,
            row: 0,
            importedEndMarker: (col: 2, row: 2, colEmu: 0, rowEmu: 0),
            twoCellEditAs: 'oneCell',
            visual: OfficeVisual(
              kind: OfficeVisualKind.picture,
              width: 30,
              height: 24,
              imageBytes: PngBytes.studioCard(width: 8, height: 8),
            ),
          ),
        );
      final source = SheetSerializer().write(SmlWorkbook(sheets: [sheet]));
      final part = source.getPart('/xl/drawings/sheet1_drawing.xml')!;
      expect(part.readText(), contains('<a:ext cx="381000" cy="304800"'));
      final book = SheetDeserializer().read(source);
      final drawing = book.firstSheet.drawings.single;
      expect(drawing.twoCellEnd, (col: 2, row: 2, colEmu: 0, rowEmu: 0));
      expect(drawing.importedFixedPictureExtent, (width: 30, height: 24));
      final content = _inflated(OfficePrint.workbook(book)).join();
      expect(content, contains('30 0 0 -24 0 24 cm\n/Im1 Do'));

      // Add a new picture so saving rewrites the drawing part.
      book.firstSheet.drawings.add(
        SmlDrawing(col: 0, row: 4, visual: drawing.visual),
      );
      final reloaded = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(book),
      );
      final saved = reloaded.firstSheet.drawings.first;
      expect(saved.twoCellEnd, drawing.twoCellEnd);
      expect(
        saved.importedFixedPictureExtent,
        drawing.importedFixedPictureExtent,
      );
    },
  );

  test('fixed pictures use the fitted trailing column marker', () {
    final sheet = SmlWorksheet(name: 'Cover', sheetId: 1)
      ..pageSetup = (SmlPageSetup(
        fitToPage: true,
        marginLeftIn: 1,
        marginRightIn: 1,
      )..setExcelPaperSize(1))
      ..printArea = SmlRange.parse('A1:C6')
      ..setColumnWidth(0, 90 * 4 / 3)
      ..setColumnWidth(1, 600 * 4 / 3)
      ..setColumnWidth(2, 150 * 4 / 3)
      ..drawings.add(
        SmlDrawing(
          col: 1,
          row: 0,
          offsetX: 400 * 4 / 3,
          importedEndMarker: (col: 2, row: 2, colEmu: 381000, rowEmu: 0),
          twoCellEditAs: 'oneCell',
          importedFixedPictureExtent: (width: 150, height: 24),
          visual: OfficeVisual(
            kind: OfficeVisualKind.picture,
            width: 150,
            height: 24,
            imageBytes: PngBytes.studioCard(width: 8, height: 8),
          ),
        ),
      );
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final bytes = OfficePrint.workbook(
      SmlWorkbook(sheets: [sheet], styles: styles),
    );
    expect(_pageCount(bytes), 1);
    // The full-size start offset is 400 points into the oversized column.
    // Its trailing marker is 30 points into the following column.
    expect(
      _inflated(bytes).join(),
      matches(r'98(?:\.000)? 0 0 -24(?:\.000)? 0 24(?:\.000)? cm\n/Im1 Do'),
    );
  });

  test('native print projects picture offsets past a shortened row', () {
    final sheet = SmlWorksheet(name: 'Pictures', sheetId: 1)
      ..pageSetup = SmlPageSetup(
        paperSize: 9,
        marginLeftIn: .7,
        marginTopIn: .787401575,
      )
      ..importRowHeight(
        0,
        SmlWorksheet.rowHeightFromExcel(9),
        automatic: false,
        authoredAttribute: '9',
      );
    final visual = OfficeVisual(
      kind: OfficeVisualKind.picture,
      width: 30,
      height: 24,
      imageBytes: PngBytes.studioCard(width: 8, height: 8),
    );
    sheet.drawings.add(
      SmlDrawing(
        col: 0,
        row: 0,
        offsetX: 16,
        offsetY: 13.25 * 4 / 3,
        visual: visual,
      ),
    );
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    final bytes = OfficePrint.workbook(book);
    final content = _inflated(bytes).join();
    expect(content, contains('1 0 0 1 62 65.250 cm'));
    expect(content, contains('30 0 0 -24 0 24 cm'));
  });

  test('native pictures retain their pages without trailing blank bands', () {
    final sheet = SmlWorksheet(name: 'Pictures', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..setColumnWidth(0, 400)
      ..setColumnWidth(1, 400)
      ..setColumnWidth(2, 400);
    sheet.cellA1('C1').value = 'First band';
    sheet.cellA1('A95').value = 'Last row band';
    sheet.drawings.add(
      SmlDrawing(
        col: 1,
        row: 60,
        importedEndMarker: (col: 2, row: 61, colEmu: 0, rowEmu: 0),
        visual: OfficeVisual(
          kind: OfficeVisualKind.picture,
          imageBytes: PngBytes.studioCard(width: 8, height: 8),
        ),
      ),
    );
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    final pdf = PdfFile.open(OfficePrint.workbook(book));
    expect(pdf.pageCount, 5);
    expect(
      List.generate(pdf.pageCount, (i) => pdf.displayList(i).plainText).last,
      contains('First band'),
    );
    expect(_inflated(OfficePrint.workbook(book)).join(), contains('/Im1 Do'));
  });

  test('native one-cell pictures do not print font-only spacer rows', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><b/><sz val="11"/><name val="Calibri"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="1" applyFont="1"/>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Pictures', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..setColumnWidth(0, 300)
      ..setColumnWidth(1, 300)
      ..setColumnWidth(2, 300);
    sheet.cellA1('A1').value = 'First band';
    sheet.cellA1('C1').value = 'Second band';
    sheet.setRowHeight(100, 25);
    sheet.cellA1('A101')
      ..styleIndex = 1
      ..fontBold = true;
    sheet.drawings.add(
      SmlDrawing(
        col: 2,
        row: 1,
        visual: OfficeVisual(
          kind: OfficeVisualKind.picture,
          width: 40,
          height: 40,
          imageBytes: PngBytes.studioCard(width: 8, height: 8),
        ),
      ),
    );
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    expect(book.firstSheet.drawings.single.importedOneCellPicture, isTrue);
    final pdf = PdfFile.open(OfficePrint.workbook(book));
    expect(pdf.pageCount, 2);
    expect(pdf.displayList(1).plainText, contains('Second band'));
    expect(pdf.displayList(1).ops.whereType<PdfDrawImage>(), hasLength(1));
  });

  test('whitespace does not create an extra inferred worksheet print page', () {
    final sheet = SmlWorksheet(name: 'Space', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9, scale: 65);
    sheet.cellA1('A1').value = 'First page';
    sheet.cellA1('A150').value = ' ';
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    expect(book.firstSheet.cellA1('A150').value, ' ');
    final pdf = PdfFile.open(OfficePrint.workbook(book));
    expect(pdf.pageCount, 1);
    expect(pdf.displayList(0).plainText, contains('First page'));
  });

  test('an inherited row fill can print on its own horizontal page', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><b/><sz val="11"/><name val="Calibri"/></font>
  </fonts>
  <fills count="2">
    <fill><patternFill patternType="none"/></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FF336699"/></patternFill></fill>
  </fills>
  <cellStyleXfs count="1"><xf fontId="0" fillId="0"/></cellStyleXfs>
  <cellXfs count="3">
    <xf xfId="0" fontId="0" fillId="0"/>
    <xf xfId="0" fontId="0" fillId="1" applyFill="1"/>
    <xf xfId="0" fontId="1" fillId="0" applyFont="1"/>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Row fill', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..setColumnWidth(0, 200)
      ..setColumnWidth(1, 200)
      ..setColumnWidth(2, 400);
    sheet.cellA1('A1').value = 'First page';
    sheet.cellA1('C2')
      ..styleIndex = 2
      ..fontBold = true;
    sheet.row(7).nativeLayout = (
      styleIndex: 1,
      customFormat: true,
      thickTop: false,
      thickBottom: false,
    );
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final bytes = OfficePrint.workbook(book);
    final pdf = PdfFile.open(bytes);
    expect(pdf.pageCount, 2);
    expect(pdf.displayList(1).plainText.trim(), isEmpty);
    expect(_inflated(bytes).last, contains('0.200 0.400 0.600 rg'));
  });

  test('XLSX print uses supported SVG artwork and retains its PNG preview', () {
    final sheet = SmlWorksheet(name: 'Cover', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..drawings.add(
        SmlDrawing(
          col: 0,
          row: 0,
          visual: OfficeVisual(
            kind: OfficeVisualKind.picture,
            width: 100,
            height: 100,
            imageBytes: PngBytes.studioCard(width: 8, height: 8),
          ),
        ),
      );
    final source = SheetSerializer().write(SmlWorkbook(sheets: [sheet]));
    const drawingUri = '/xl/drawings/sheet1_drawing.xml';
    const imageUri = '/xl/media/alternate.svg';
    final drawingPart = source.getPart(drawingUri)!;
    final markup = drawingPart.readText();
    final blip = RegExp(r'<a:blip[^>]+/>').firstMatch(markup)!.group(0)!;
    drawingPart.writeText(
      markup.replaceFirst(
        blip,
        '${blip.substring(0, blip.length - 2)}>'
        '<a:extLst><a:ext uri="{96DAC541-7B7A-43D3-8B79-37D633B846F1}">'
        '<asvg:svgBlip xmlns:asvg="http://schemas.microsoft.com/office/drawing/2016/SVG/main" r:embed="rIdSvg"/>'
        '</a:ext></a:extLst></a:blip>',
      ),
    );
    source
        .relationshipsFor(drawingUri)
        .add(
          type: RelationshipTypes.image,
          target: '../media/alternate.svg',
          id: 'rIdSvg',
        );
    const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
  <defs>
    <linearGradient id="a" gradientUnits="userSpaceOnUse" x1="5" y1="10" x2="95" y2="90">
      <stop offset="0" stop-color="#FF0000"/>
      <stop offset="0.5" stop-color="#00FF00"/>
      <stop offset="1" stop-color="#0000FF"/>
    </linearGradient>
  </defs>
  <rect x="0" y="0" width="100" height="100" fill="url(#a)"/>
  <path transform="matrix(1,0,0,1,-2.5,4)" d="M 0 0 C 0 0 10 5 10 10 L 0 10 Z" fill="#404040"/>
  <g opacity="0.15"><rect x="20" y="20" width="5" height="5" fill="#FFFFFF"/></g>
</svg>''';
    final alternate = source.createPart(
      imageUri,
      'image/svg+xml',
      utf8.encode(svg),
    );
    final workbook = SheetDeserializer().read(source);
    final bytes = OfficePrint.workbook(workbook);
    final contents = _inflated(bytes).join();
    expect(contents, contains('/Sh1 sh'));
    expect(contents, contains('0 0 10 5 10 10 c'));
    expect(contents, contains('1 0 0 1 -2.500 4 cm'));
    expect(contents, contains('/GS150 gs'));
    final marks = PdfFile.open(bytes).displayList(0).ops;
    expect(marks.whereType<PdfDrawImage>(), isEmpty);
    expect(
      marks.whereType<PdfFillPath>().any((mark) => mark.color == 0xFFFF0000),
      isTrue,
    );
    final reopened = SheetSerializer().write(workbook);
    expect(reopened.getPart(imageUri)?.readText(), svg);

    alternate.writeText(svg.replaceFirst('</svg>', '<foreignObject/></svg>'));
    final fallback = OfficePrint.workbook(SheetDeserializer().read(source));
    expect(_inflated(fallback).join(), contains('/Im1 Do'));
    for (final (valid, rejected) in [
      ('width="100" height="100"', 'width="80" height="100"'),
      ('matrix(1,0,0,1,-2.5,4)', 'matrix(2,0,0,1,-2.5,4)'),
      ('matrix(1,0,0,1,-2.5,4)', 'matrix(1,,0,0,1,-2.5,4)'),
    ]) {
      alternate.writeText(svg.replaceFirst(valid, rejected));
      final fallback = OfficePrint.workbook(SheetDeserializer().read(source));
      expect(_inflated(fallback).join(), contains('/Im1 Do'));
    }
    alternate.writeText(svg.replaceFirst('</svg>', '</bad>'));
    final malformed = OfficePrint.workbook(SheetDeserializer().read(source));
    expect(_inflated(malformed).join(), contains('/Im1 Do'));
  });

  test('XLSX prints WMF vector fallback with printer data kept inert', () {
    final sheet = SmlWorksheet(name: 'Vectors', sheetId: 1)
      ..drawings.add(
        SmlDrawing(
          col: 0,
          row: 0,
          visual: OfficeVisual(
            kind: OfficeVisualKind.picture,
            title: 'Vector preview',
            width: 100,
            height: 100,
            imageBytes: PngBytes.studioCard(width: 8, height: 8),
          ),
        ),
      );
    final source = SheetSerializer().write(SmlWorkbook(sheets: [sheet]));
    const drawingUri = '/xl/drawings/sheet1_drawing.xml';
    const pictureUri = '/xl/media/vector.wmf';
    final drawingPart = source.getPart(drawingUri)!;
    drawingPart.writeText(
      drawingPart.readText().replaceFirstMapped(
        RegExp(r'(<a:blip\b[^>]*\br:embed=")[^"]+"'),
        (match) => '${match[1]}rIdVector"',
      ),
    );
    source
        .relationshipsFor(drawingUri)
        .add(
          type: RelationshipTypes.image,
          target: '../media/vector.wmf',
          id: 'rIdVector',
        );
    final picture = source.createPart(pictureUri, 'image/x-wmf');
    final wmf = _placeableWmfFixture();
    picture.writeBytes(wmf);
    final decoded = parseLegacyWordMetafile(
      wmf,
      format: LegacyWordImageFormat.wmf,
      allowWmfGdiFallback: true,
    );
    expect(decoded.nativeEmbeddingAllowed, isFalse);
    expect(decoded.previewSvg, contains('viewBox="0 0 100 100"'));
    expect(decoded.previewSvg, isNot(contains('x="-20"')));
    final workbook = SheetDeserializer().read(source);
    final pdf = OfficePrint.workbook(workbook);
    final content = _inflated(pdf).join();
    expect(content, contains('0 0 1 rg'));
    // The rectangle has an outline, too.
    expect(content, contains('B*\n'));
    expect(content, isNot(contains('/Im1 Do')));
    expect(
      PdfFile.open(pdf).displayList(0).plainText,
      isNot(contains('Vector preview')),
    );
    expect(
      SheetSerializer().write(workbook).getPart(pictureUri)?.readBytes(),
      orderedEquals(wmf),
    );

    // Unknown or broken data for printers does not hide the drawing.
    for (final odd in [
      _placeableWmfFixture(escape: 9),
      _placeableWmfFixture(payloadLength: 4),
    ]) {
      picture.writeBytes(odd);
      final printed = OfficePrint.workbook(SheetDeserializer().read(source));
      expect(
        PdfFile.open(printed).displayList(0).plainText,
        isNot(contains('Vector preview')),
      );
      expect(_inflated(printed).join(), contains('0 0 1 rg'));
    }

    picture.writeBytes(wmf.sublist(0, 50));
    final broken = OfficePrint.workbook(SheetDeserializer().read(source));
    expect(
      PdfFile.open(broken).displayList(0).plainText,
      contains('Vector preview'),
    );
  });

  for (final bool cropped in <bool>[false, true]) {
    test('PPT PDF draws the authored picture border after crop=$cropped', () {
      final OfficeVisual picture = OfficeVisual(
        kind: OfficeVisualKind.picture,
        imageBytes: PngBytes.studioCard(width: 8, height: 8),
      );
      picture.picture
        ..cropLeft = cropped ? 0.25 : 0
        ..cropBottom = cropped ? 0.1 : 0
        ..borderColor = 'CC3300'
        ..borderWidth = 2.5;
      final PmlPresentation deck = PmlPresentation(
        slides: <PmlSlide>[
          PmlSlide(
            id: 256,
            shapes: <PmlShape>[
              PmlShape(
                id: 2,
                name: 'Bordered picture',
                transform: const PmlTransform(
                  x: 10 * 12700,
                  y: 20 * 12700,
                  cx: 100 * 12700,
                  cy: 50 * 12700,
                ),
                visual: picture,
              ),
            ],
          ),
        ],
      );
      final String content = _inflated(
        OfficePdfExport.presentation(deck),
      ).join();
      final int image = content.indexOf('/Im1 Do');
      final List<RegExpMatch> borders = RegExp(r'([0-9.]+) w\n')
          .allMatches(content)
          .where((match) => double.parse(match.group(1)!) == 2.5)
          .toList();
      expect(image, greaterThanOrEqualTo(0));
      expect(borders, hasLength(1));
      final int border = borders.single.start;
      expect(border, greaterThan(image));
      expect(content.substring(border), contains('0.800 0.200 0 RG'));
      expect(
        content.substring(border),
        matches(RegExp(r'10 20 100 50 re\s+S')),
      );
      if (cropped) {
        // The border follows restoration of the crop clip, so it outlines
        // the visible picture frame rather than the full expanded image.
        expect(
          RegExp(
            r'^Q$',
            multiLine: true,
          ).allMatches(content.substring(image, border)),
          hasLength(2),
        );
      }
      picture.picture.borderWidth = 0;
      final String borderless = _inflated(
        OfficePdfExport.presentation(deck),
      ).join();
      expect(borderless, contains('/Im1 Do'));
      expect(borderless, isNot(contains('0.800 0.200 0 RG')));
    });
  }

  test(
    'PPT PDF inherits the master background and honors a slide override',
    () {
      final PmlPresentation deck = PmlPresentation(
        slides: <PmlSlide>[
          PmlSlide(id: 256),
          PmlSlide(id: 257, background: '445566'),
        ],
      )..master.background = '112233';
      final List<String> streams = _inflated(
        OfficePdfExport.presentation(deck),
      );
      expect(streams.first, contains('0.067 0.133 0.200 rg'));
      expect(streams.last, contains('0.267 0.333 0.400 rg'));
      expect(streams.last, isNot(contains('0.067 0.133 0.200 rg')));
    },
  );

  test(
    'PPT rich-text PDF reflects scalar edits and later text replacement',
    () {
      final PmlShape shape = PmlShape(
        id: 2,
        name: 'Imported text',
        text: 'Original',
        fontSizePt: 18,
        textColor: '112233',
        fillColor: '',
        transform: const PmlTransform(cx: 5080000, cy: 1270000),
        textSource: const PmlTextSource(
          xml: '',
          text: 'Original',
          fontSizePt: 18,
          textColor: '112233',
          textAlign: PmlTextAlign.left,
          rightToLeft: null,
        ),
        richText: <PmlTextParagraph>[
          PmlTextParagraph(
            runs: <PmlTextRun>[
              PmlTextRun(text: 'Original', fontSizePt: 18, color: '112233'),
            ],
          ),
        ],
      );
      final PmlPresentation deck = PmlPresentation(
        slides: <PmlSlide>[
          PmlSlide(id: 256, shapes: <PmlShape>[shape]),
        ],
      );
      shape
        ..fontSizePt = 30
        ..textColor = 'CC3300';
      final String edited = _inflated(
        OfficePdfExport.presentation(deck),
      ).join();
      expect(edited, contains('/F2 30 Tf'));
      expect(edited, contains('0.800 0.200 0 rg'));
      expect(edited, isNot(contains('/F2 18 Tf')));
      expect(shape.richText.single.runs.single.fontSizePt, 18);
      expect(shape.richText.single.runs.single.color, '112233');

      shape.text = 'Replacement';
      final String replaced = _inflated(
        OfficePdfExport.presentation(deck),
      ).join();
      expect(replaced, contains('(Replacement) Tj'));
      expect(replaced, isNot(contains('(Original) Tj')));
    },
  );

  test('PPT rich-text PDF uses paragraph font defaults for unstyled runs', () {
    final PmlPresentation deck = PmlPresentation(
      slides: <PmlSlide>[
        PmlSlide(
          id: 256,
          shapes: <PmlShape>[
            PmlShape(
              id: 2,
              name: 'Paragraph default',
              text: 'Default size',
              fillColor: '',
              transform: const PmlTransform(cx: 5080000, cy: 1270000),
              richText: <PmlTextParagraph>[
                PmlTextParagraph(
                  defaultFontSizePt: 11,
                  runs: <PmlTextRun>[PmlTextRun(text: 'Default size')],
                ),
              ],
            ),
          ],
        ),
      ],
    );
    final String stream = _inflated(OfficePdfExport.presentation(deck)).join();
    expect(stream, contains('/F2 11 Tf'));
  });

  test('PPT heading fit scales explicit and inherited run sizes once', () {
    final PmlShape shape = PmlShape(
      id: 2,
      name: 'Heading',
      text: 'An unusually long heading',
      fontSizePt: 20,
      fillColor: '',
      transform: const PmlTransform(cx: 60 * 12700, cy: 30 * 12700),
      richText: <PmlTextParagraph>[
        PmlTextParagraph(
          defaultFontSizePt: 20,
          runs: <PmlTextRun>[
            PmlTextRun(text: 'An unusually '),
            PmlTextRun(text: 'long heading', fontSizePt: 20),
          ],
        ),
      ],
    );
    final PmlPresentation deck = PmlPresentation(
      slides: <PmlSlide>[
        PmlSlide(id: 256, shapes: <PmlShape>[shape]),
      ],
    );
    final String stream = _inflated(OfficePdfExport.presentation(deck)).join();
    final Set<double> sizes = RegExp(
      r'/\S+ ([0-9.]+) Tf',
    ).allMatches(stream).map((match) => double.parse(match.group(1)!)).toSet();
    expect(sizes, <double>{15});
    expect(shape.richText.single.runs.first.fontSizePt, 0);
    expect(shape.richText.single.runs.last.fontSizePt, 20);
  });

  test('PPT numeric-only text remains in authored left-to-right order', () {
    const String text = '1 2 3 4';
    final PmlPresentation deck = PmlPresentation(
      slides: <PmlSlide>[
        PmlSlide(
          id: 256,
          shapes: <PmlShape>[
            PmlShape(
              id: 2,
              name: 'Numbers',
              text: text,
              fillColor: '',
              transform: const PmlTransform(cx: 400 * 12700, cy: 100 * 12700),
              richText: <PmlTextParagraph>[
                PmlTextParagraph(
                  runs: <PmlTextRun>[PmlTextRun(text: text, fontSizePt: 20)],
                ),
              ],
            ),
          ],
        ),
      ],
    );
    final String stream = _inflated(OfficePdfExport.presentation(deck)).join();
    final List<RegExpMatch> glyphs = RegExp(
      r'1 0 0 -1 ([0-9.]+) [0-9.]+ Tm\n\(([^()]*)\) Tj',
    ).allMatches(stream).toList();
    expect(glyphs.map((match) => match.group(2)!).join(), text);
    final List<double> positions = glyphs
        .map((match) => double.parse(match.group(1)!))
        .toList();
    expect(positions, orderedEquals(<double>[...positions]..sort()));
  });

  test(
    'PPT autofit measures and paints numeric and blank line advances equally',
    () {
      final SfntFont exactFont = SfntFont.parse(
        File(
          '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
        ).readAsBytesSync(),
      );
      final double natural =
          10 *
          (exactFont.ascender - exactFont.descender + exactFont.lineGap) /
          exactFont.unitsPerEm;
      final double advance = natural * 1.3; // 150% paragraph leading minus 20%.
      final PmlShape shape = PmlShape(
        id: 2,
        name: 'Fitted',
        text: '11\n22\n\n33',
        fontSizePt: 20,
        textScale: 0.5,
        lineSpacingReduction: 0.2,
        textAnchor: PmlTextAnchor.center,
        fillColor: '',
        rightToLeft: false,
        transform: const PmlTransform(cx: 200 * 12700, cy: 200 * 12700),
        richText: [
          PmlTextParagraph(
            lineSpacing: 1.5,
            runs: [PmlTextRun(text: '11\n22', fontSizePt: 20)],
          ),
          PmlTextParagraph(lineSpacing: 1.5, defaultFontSizePt: 20),
          PmlTextParagraph(
            lineSpacing: 1.5,
            runs: [PmlTextRun(text: '33', fontSizePt: 20)],
          ),
        ],
      );
      final List<double> baselines = _autofitBaselines(shape, exactFont);
      final double first = (200 - 4 * advance) / 2 + 10;
      expect(baselines, hasLength(3));
      for (var i = 0; i < 3; i++) {
        expect(baselines[i], closeTo(first + [0, 1, 3][i] * advance, 0.01));
      }
    },
  );

  test(
    'PPT autofit uses the same advance inside wrapped text and between paragraphs',
    () {
      final SfntFont exactFont = SfntFont.parse(
        File(
          '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
        ).readAsBytesSync(),
      );
      final double advance =
          10 *
          (exactFont.ascender - exactFont.descender + exactFont.lineGap) /
          exactFont.unitsPerEm *
          0.8;
      final PmlShape shape = PmlShape(
        id: 2,
        name: 'Fitted',
        text: 'Alpha Beta Gamma\nEnd',
        fontSizePt: 20,
        textScale: 0.5,
        lineSpacingReduction: 0.2,
        fillColor: '',
        rightToLeft: false,
        transform: const PmlTransform(cx: 45 * 12700, cy: 200 * 12700),
        richText: [
          PmlTextParagraph(
            runs: [PmlTextRun(text: 'Alpha Beta Gamma', fontSizePt: 20)],
          ),
          PmlTextParagraph(runs: [PmlTextRun(text: 'End', fontSizePt: 20)]),
        ],
      );
      final List<double> baselines = _autofitBaselines(shape, exactFont);
      expect(baselines, hasLength(4));
      for (var i = 0; i < baselines.length; i++) {
        expect(baselines[i], closeTo(13.6 + i * advance, 0.01));
      }
    },
  );

  test(
    'PPT autofit mixed runs honor metrics while fixed leading ignores reduction',
    () {
      final SfntFont exactFont = SfntFont.parse(
        File(
          '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
        ).readAsBytesSync(),
      );
      final PmlShape shape = PmlShape(
        id: 2,
        name: 'Fitted',
        text: '11\n22',
        fontSizePt: 20,
        textScale: 0.5,
        lineSpacingReduction: 0.5,
        textAnchor: PmlTextAnchor.center,
        fillColor: '',
        rightToLeft: false,
        transform: const PmlTransform(cx: 200 * 12700, cy: 200 * 12700),
        richText: [
          PmlTextParagraph(
            lineSpacingPt: 30,
            runs: [
              PmlTextRun(text: '11\n', fontSizePt: 20),
              PmlTextRun(text: '22', fontSizePt: 40),
            ],
          ),
        ],
      );
      final List<double> baselines = _autofitBaselines(shape, exactFont);
      expect(baselines, hasLength(2));
      expect(baselines[0], closeTo(80, 0.01));
      expect(baselines[1], closeTo(120, 0.01));
      shape.lineSpacingReduction = 0;
      expect(_autofitBaselines(shape, exactFont), baselines);
    },
  );

  test('PPT resolved empty decorations do not revive the global master', () {
    final PmlShape master = PmlShape(
      id: 2,
      name: 'Global decoration',
      text: 'Global marker',
      fillColor: 'CC3300',
      hyperlinkUrl: 'https://example.org/global',
      transform: const PmlTransform(cx: 100 * 12700, cy: 100 * 12700),
    );
    final PmlPresentation deck = PmlPresentation(
      slides: <PmlSlide>[PmlSlide(id: 256, backgroundShapes: <PmlShape>[])],
      master: PmlMaster(
        name: 'Global',
        background: '112233',
        shapes: <PmlShape>[master],
      ),
    );
    for (final int perPage in <int>[1, 2]) {
      final Uint8List resolved = OfficePdfExport.presentation(
        deck,
        slidesPerPage: perPage,
      );
      final String stream = _inflated(resolved).join();
      expect(stream, contains('0.067 0.133 0.200 rg'));
      expect(stream, isNot(contains('(Global) Tj')));
      expect(stream, isNot(contains('(marker) Tj')));
      expect(_ascii(resolved), isNot(contains('https://example.org/global')));
    }
    deck.slides[0] = PmlSlide(id: 256);
    final Uint8List authored = OfficePdfExport.presentation(deck);
    expect(_inflated(authored).join(), contains('(Global) Tj'));
    expect(_inflated(authored).join(), contains('(marker) Tj'));
    expect(_ascii(authored), contains('https://example.org/global'));
    deck.slides.single.showMasterShapes = false;
    final Uint8List suppressed = OfficePdfExport.presentation(deck);
    expect(_inflated(suppressed).join(), isNot(contains('(Global) Tj')));
    expect(_ascii(suppressed), isNot(contains('https://example.org/global')));
  });

  test('Word PDF keeps pages, headers, tables, lists, and pictures', () {
    final WmlDocument doc = WmlDocument(
      sections: <WmlSection>[
        WmlSection(
          header: <WmlParagraph>[
            WmlParagraph(inlines: <WmlInline>[WmlRun(text: 'Quds header')]),
          ],
          footer: <WmlParagraph>[
            WmlParagraph(
              properties: WmlParagraphProps(
                justification: WmlJustification.center,
                pageNumberField: true,
              ),
            ),
          ],
          blocks: <WmlBlock>[
            WmlParagraph(
              properties: WmlParagraphProps(listLabel: '1. '),
              inlines: <WmlInline>[
                WmlRun(
                  text: 'Phase one',
                  properties: WmlRunProps(
                    bold: true,
                    underline: WmlUnderline.double,
                    highlight: 'yellow',
                    strike: true,
                  ),
                ),
              ],
            ),
            WmlTable(
              grid: <double>[160, 160],
              rows: <WmlTableRow>[
                WmlTableRow(
                  cells: <WmlTableCell>[
                    WmlTableCell(
                      fillColor: '2B579A',
                      blocks: <WmlBlock>[
                        WmlParagraph(
                          inlines: <WmlInline>[WmlRun(text: 'Alpha')],
                        ),
                      ],
                    ),
                    WmlTableCell(
                      blocks: <WmlBlock>[
                        WmlParagraph(
                          inlines: <WmlInline>[WmlRun(text: 'Beta')],
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
            WmlVisual(
              visual: OfficeVisual(
                kind: OfficeVisualKind.picture,
                imageBytes: PngBytes.studioCard(width: 48, height: 28),
                width: 160,
                height: 80,
              ),
            ),
            WmlParagraph(
              properties: WmlParagraphProps(pageBreakBefore: true),
              inlines: <WmlInline>[WmlRun(text: 'Second page')],
            ),
          ],
        ),
      ],
    );

    final Uint8List pdf = OfficePdfExport.word(
      doc,
      font: font,
      title: 'Word PDF',
    );
    expect(_header(pdf), '%PDF-1.7');
    expect(_pageCount(pdf), 2);
    expect(_ascii(pdf).contains('/Im1'), isTrue);
    expect(_inflated(pdf).join(), contains('re'));
  });

  test('Excel PDF evaluates formulas and paginates every sheet', () {
    final SmlWorkbook book = SmlWorkbook(
      sheets: <SmlWorksheet>[
        SmlWorksheet(name: 'Data', sheetId: 1),
        SmlWorksheet(name: 'Calc', sheetId: 2),
      ],
      styles: SmlStyleSheet(cellXfsNumFmt: <int>[0, 2]),
    );
    book.sheets[0].cellA1('A1').value = 10;
    book.sheets[0].cellA1('A2').value = 20;
    book.sheets[0].cellA1('A3').value = 30;
    book.sheets[1].cellA1('A1').formula = '=SUM(Data!A1:A3)';
    book.sheets[1].cellA1('B1').value = 12.3;
    book.sheets[1].cellA1('B1').styleIndex = 1;
    book.sheets[1].drawings.add(
      SmlDrawing(
        visual: OfficeVisual(
          kind: OfficeVisualKind.chartColumn,
          title: 'Mix',
          points: OfficeVisual.sampleSeries(),
        ),
        col: 3,
        row: 1,
      ),
    );

    expect(
      FormulaEvaluator.evaluateCell(
        book,
        book.sheets[1],
        book.sheets[1].cellA1('A1'),
      ),
      60,
    );
    expect(book.styles!.format(12.3, 1), '12.30');

    final Uint8List pdf = OfficePdfExport.workbook(
      book,
      font: font,
      title: 'Sheet PDF',
    );
    expect(_header(pdf), '%PDF-1.7');
    // The chart is wider than the rest of the page, and goes on on the next.
    expect(_pageCount(pdf), 3);
    if (font == null) {
      final String body = _inflated(pdf).join();
      expect(body, contains('Data'));
      expect(body, contains('60'));
      expect(body, contains('12.30'));
    } else {
      expect(_ascii(pdf), contains('/CIDFont'));
    }

    final Uint8List landscape = OfficePdfExport.workbook(
      book,
      options: PdfSheetPrintOptions.a4Landscape(),
    );
    expect(_ascii(landscape), contains('/MediaBox [0 0 841.890 595.280]'));
    expect(_pageCount(landscape), 2);
  });

  test('worksheet charts at either printable edge are clipped safely', () {
    final sheet = SmlWorksheet(name: 'Charts', sheetId: 1)
      ..printArea = const SmlRange(SmlCellRef(0, 0), SmlCellRef(1, 1))
      ..setColumnWidth(0, 164)
      ..setColumnWidth(1, 40)
      ..setRowHeight(0, 140)
      ..setRowHeight(1, 24);
    for (final (col, row, title) in [
      (1, 0, 'Right edge'),
      (0, 1, 'Bottom edge'),
    ]) {
      sheet.drawings.add(
        SmlDrawing(
          visual: OfficeVisual(
            kind: OfficeVisualKind.chartColumn,
            title: title,
            points: OfficeVisual.sampleSeries(),
          ),
          col: col,
          row: row,
        ),
      );
    }

    final bytes = OfficePdfExport.workbook(
      SmlWorkbook(sheets: [sheet]),
      options: const PdfSheetPrintOptions(
        pageWidth: 200,
        pageHeight: 200,
        margin: 20,
        showGridlines: false,
        showHeadings: false,
      ),
    );
    expect(_pageCount(bytes), 1);
    final body = _inflated(bytes).join();
    expect(body, contains('Right edge'));
    expect(body, contains('Bottom edge'));
    expect(RegExp(r'W n').allMatches(body), hasLength(2));
    expect(PdfFile.open(bytes).displayList(0).error, isNull);
  });

  test('unscaled native worksheet charts use the drawing margin', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf xfId="0" fontId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Charts', sheetId: 1)
      ..pageSetup = (SmlPageSetup(paperSize: 9)
        ..importedWithoutPageSetup = true)
      ..hasImportedWorksheetView = true
      ..importDefaultColumnWidth(baseCharacters: 10)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(14.95);
    sheet.drawings.add(
      SmlDrawing(
        col: 0,
        row: 0,
        offsetY: 3.5,
        importedEndMarker: (col: 7, row: 12, colEmu: 0, rowEmu: 0),
        visual: OfficeVisual(
          kind: OfficeVisualKind.chartLine,
          chart: ChartDisplay(showDataLabels: true),
          importedLineChart: OfficeLineChart(
            categories: const ['April', 'May'],
            series: [
              ChartSeries(
                name: 'Values',
                points: [
                  ChartPoint(label: 'April', value: 30, x: 0),
                  ChartPoint(label: 'May', value: 47, x: 1),
                ],
              ),
            ],
            connectGaps: false,
            spreadsheetAxis: true,
            betweenCategories: true,
            labelsAtZero: true,
            labelFormats: const ['0'],
            labelStyles: const [
              (size: 7, family: null, color: 'FF0000', bold: false),
            ],
            minimum: -10,
            maximum: 50,
            majorUnit: 10,
            axisLabelSize: 10,
            lineWidths: const [2.24],
            markerSizes: const [7],
          ),
        ),
      ),
    );

    final book = SmlWorkbook(sheets: [sheet], styles: styles);
    PdfFile printChart() => PdfFile.open(OfficePrint.workbook(book));
    String pageContent(PdfFile pdf) => String.fromCharCodes(
      pdf.store.streamBytes(pdf.pageDict(0)['Contents'])!,
    );
    final pdf = printChart();
    final content = pageContent(pdf);
    final textObjects = RegExp(r'^BT\n[\s\S]*?^ET$', multiLine: true);
    final strokes = RegExp(r'^S$', multiLine: true);
    expect(textObjects.allMatches(content), hasLength(greaterThan(1)));
    expect(
      strokes.allMatches(content.replaceAll(textObjects, '')),
      hasLength(strokes.allMatches(content).length),
    );
    expect(content, matches(RegExp(r'1 J\n1 j\n[0-9. ]+ RG\n2 w\n')));
    final marks = pdf.displayList(0).ops.whereType<PdfDrawImage>();
    expect(marks, hasLength(2));
    for (final mark in marks) {
      expect((mark.pixelWidth, mark.pixelHeight), (9, 9));
      expect(mark.x, closeTo(mark.x.round(), .001));
      expect(mark.y, closeTo(mark.y.round(), .001));
    }
    final chartOrigin = RegExp(r'^1 0 0 1 [\d. ]+ cm$', multiLine: true);
    final lineOrigin = chartOrigin.firstMatch(content)?.group(0);
    expect(lineOrigin, isNotNull);
    final originY = double.parse(lineOrigin!.split(' ')[5]);
    final grid = RegExp(
      r'0\.529 0\.529 0\.529 RG\n[\d.]+ ([\d.]+) m\n[\d.]+ \1 l\nS',
    ).allMatches(content).map((mark) => originY + double.parse(mark[1]!));
    expect(grid, hasLength(7));
    final [bottom, zeroAxis, ...upper] = grid.toList();
    for (final y in upper.take(4)) {
      expect(y, closeTo(y.round(), .001));
    }
    for (final y in [bottom, zeroAxis, upper.last]) {
      expect((y - y.round()).abs(), greaterThan(.001));
    }
    final labelGlyphs = pdf
        .displayList(0)
        .ops
        .whereType<PdfDrawText>()
        .where((mark) => mark.color == 0xFFFF0000);
    expect(labelGlyphs.map((mark) => mark.text).join(), '3047');
    final baselines = labelGlyphs.map((mark) => mark.y).toSet();
    expect(baselines, hasLength(2));
    for (final y in baselines) {
      expect(y, closeTo(y.round(), .001));
    }
    sheet.drawings.single.visual = OfficeVisual(
      kind: OfficeVisualKind.chartPie,
      chart: ChartDisplay(spreadsheetPieLayout: true),
      points: OfficeVisual.sampleSeries(),
    );
    final pieOrigin = chartOrigin
        .firstMatch(pageContent(printChart()))![0]!
        .split(' ');
    expect(pieOrigin[4], lineOrigin.split(' ')[4]);
    expect(double.parse(pieOrigin[5]), closeTo(originY, .0005));
    expect(double.parse(pieOrigin[5]), closeTo(58.3178, .000005));
    sheet.importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15);
    expect(
      chartOrigin.firstMatch(pageContent(printChart()))![0]!.split(' '),
      pieOrigin,
    );
  });

  test('automatic fit includes visible unwrapped text past the last cell', () {
    final sheet =
        SmlWorksheet(
            name: 'Notes',
            sheetId: 1,
            pageSetup: SmlPageSetup(
              paperWidthIn: 2.5,
              paperHeightIn: 2,
              marginLeftIn: 0,
              marginRightIn: 0,
              marginTopIn: 0,
              marginBottomIn: 0,
              fitToPage: true,
              fitToHeight: 0,
            ),
          )
          ..setRowHeight(0, 110)
          ..setRowHeight(1, 110)
          ..cellA1('A2').value = 'Second row';
    final note = sheet.cellA1('A1')
      ..value = 'A long unwrapped worksheet label with a visible ending';
    final book = SmlWorkbook(sheets: [sheet]);
    Uint8List printSheet() => OfficePrint.workbook(book);

    final overflow = printSheet();
    expect(_pageCount(overflow), 1);
    expect(_inflated(overflow).join(), contains('a visible ending'));

    note.wrapText = true;
    expect(_pageCount(printSheet()), 2);
    note.wrapText = false;
    sheet.cellA1('B1').value = 'Stop';
    expect(_pageCount(printSheet()), 2);
    sheet.cellA1('B1').value = null;
    sheet.printArea = SmlRange.parse('A1:A2');
    expect(_pageCount(printSheet()), 2);
  });

  test('authored unwrapped line feeds do not grow the print row', () {
    final sheet = SmlWorksheet(name: 'Notes', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..setColumnWidth(0, 170)
      ..setColumnWidth(1, 170)
      ..cellA1('A1').value = 'First\nSec\rond'
      ..cellA1('B1').value = 'Reference'
      ..cellA1('A2').value = 'Next row';
    final wrapped = sheet.cellA1('A3')
      ..value = 'Wrapped\nLabel'
      ..wrapText = true;
    final original = SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet]));
    final imported = SheetDeserializer().readBytes(original);
    final importedCell = imported.sheets.single.cellA1('A1');
    expect(importedCell.value, 'First\nSec\rond');
    expect(imported.sheets.single.cellA1('A3').value, wrapped.value);

    final actual = OfficePrint.workbook(imported);
    final pdf = PdfFile.open(actual);
    final text = pdf.displayList(0).runs.map((run) => run.text).join(' ');
    expect(text, contains('FirstSecond'));
    expect(text.replaceAll(' ', ''), contains('WrappedLabel'));

    importedCell.value = 'FirstSecond';
    // The line feed must affect neither the painted labels nor their positions.
    expect(_inflated(actual), _inflated(OfficePrint.workbook(imported)));
  });

  test('unwrapped rich text prints break opportunities inline', () {
    SmlWorkbook imported(String first, String second) {
      final strings = SharedStringTable.parse(
        '<sst xmlns="${OfficeNamespaces.x}"><si>'
        '<r><rPr><b/><color rgb="FFFF0000"/></rPr><t>$first</t></r>'
        '<r><t>$second</t></r></si></sst>',
      );
      final sheet = SmlWorksheet(name: 'Rich labels', sheetId: 1)
        ..pageSetup = SmlPageSetup(paperSize: 9)
        ..setColumnWidth(0, 170)
        ..cellA1('A2').value = 'Next row';
      sheet.cellA1('A1')
        ..value = strings[0]
        ..sourceRichString = strings.richAt(0);
      return SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
      );
    }

    final withBreak = imported('Heading_x000D_', '\nContinued');
    expect(withBreak.firstSheet.cellA1('A1').value, 'Heading\r\nContinued');
    final printed = _inflated(OfficePrint.workbook(withBreak));
    final inline = _inflated(
      OfficePrint.workbook(imported('Heading', 'Continued')),
    );
    expect(printed, inline);
    expect(printed.join(), contains('1 0 0 rg'));

    for (final invisible in ['\u200B', '\u200E']) {
      final marked = imported('Hea${invisible}ding', 'Continued');
      expect(
        marked.firstSheet.cellA1('A1').value,
        'Hea${invisible}dingContinued',
      );
      expect(_inflated(OfficePrint.workbook(marked)), inline);
    }
  });

  test('whole-row print area limits a full-width merged row to the sheet', () {
    final sheet = SmlWorksheet(name: "Year's report", sheetId: 1)
      ..pageSetup = SmlPageSetup(fitToPage: true)
      ..printArea = const SmlRange(
        SmlCellRef(0, 1),
        SmlCellRef(SmlWorksheet.excelColumnCount - 1, 4),
      );
    sheet.cellA1('A1').value = 'X';
    sheet.cellA1('A3').value = 'M';
    sheet.cellA1('D4').value = 'L';
    sheet.cellA1('XFD6').value = 'Y';
    sheet.merges.add(SmlMerge.parse('A3:XFD3'));
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    expect(book.firstSheet.printArea?.minRow, 1);
    expect(book.firstSheet.printArea?.maxRow, 4);
    expect(
      book.firstSheet.printArea?.maxCol,
      SmlWorksheet.excelColumnCount - 1,
    );

    final bytes = OfficePrint.workbook(book);
    expect(_pageCount(bytes), 1);
    final contents = PdfFile.open(
      bytes,
    ).displayList(0).runs.map((run) => run.text);
    expect(contents, contains('M'));
    expect(contents, contains('L'));
    expect(contents, isNot(contains('X')));
    expect(contents, isNot(contains('Y')));
  });

  test('whole-column print area survives edits and bounds exported rows', () {
    final sheet = SmlWorksheet(name: 'Report', sheetId: 1)
      ..pageSetup = SmlPageSetup(fitToPage: true)
      ..printArea = SmlRange.parse('A1:C6');
    sheet.cellA1('B3').value = 'I';
    sheet.cellA1('A1048576').value = 'X';
    final serializer = SheetSerializer();
    final book = SheetDeserializer().readBytes(
      serializer.writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    book.firstSheet.printArea = const SmlRange(
      SmlCellRef(1, 0),
      SmlCellRef(2, SmlWorksheet.excelRowCount - 1),
    );
    final reopened = SheetDeserializer().readBytes(serializer.writeBytes(book));
    expect(reopened.firstSheet.printArea?.minCol, 1);
    expect(reopened.firstSheet.printArea?.maxCol, 2);
    expect(
      reopened.firstSheet.printArea?.maxRow,
      SmlWorksheet.excelRowCount - 1,
    );
    final bytes = OfficePrint.workbook(reopened);
    expect(_pageCount(bytes), 1);
    final contents = PdfFile.open(
      bytes,
    ).displayList(0).runs.map((run) => run.text);
    expect(contents, contains('I'));
    expect(contents, isNot(contains('X')));
  });

  test('hidden columns do not take space or expose their values in PDF', () {
    final sheet = SmlWorksheet(name: 'Report', sheetId: 1)
      ..pageSetup = SmlPageSetup(marginLeftIn: 0, marginRightIn: 0)
      ..printArea = SmlRange.parse('A1:C1');
    for (var col = 0; col < 3; col++) {
      sheet.setColumnWidth(col, 100);
    }
    sheet.columnProperties[1] = {'hidden': '1'};
    sheet.cellA1('A1').value = 'F';
    sheet.cellA1('B1').value = 'H';
    sheet.cellA1('C1').value = 'L';
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    final bytes = OfficePrint.workbook(
      book,
      options: const PdfSheetPrintOptions(
        useWorksheetPageSetup: true,
        paperOverride: (width: 160, height: 200),
      ),
    );
    expect(_pageCount(bytes), 1);
    final contents = PdfFile.open(
      bytes,
    ).displayList(0).runs.map((run) => run.text);
    expect(contents, contains('F'));
    expect(contents, contains('L'));
    expect(contents, isNot(contains('H')));
  });

  test('fit to page tolerates floating-point width accumulation', () {
    final sheet = SmlWorksheet(
      name: 'Exact width',
      sheetId: 1,
      printArea: SmlRange.parse('A1:F1'),
    );
    for (var col = 0; col < 6; col++) {
      sheet.setColumnWidth(col, 40);
    }
    sheet.cellA1('F1').value = 'Last column';
    final bytes = OfficePdfExport.workbook(
      SmlWorkbook(sheets: [sheet]),
      options: const PdfSheetPrintOptions(
        pageWidth: 100,
        pageHeight: 200,
        margin: 0,
        showHeadings: false,
        fitToPage: true,
      ),
    );
    expect(_pageCount(bytes), 1);
    expect(_inflated(bytes).join(), contains('Last column'));
  });

  test('inferred print fit caps oversized columns before packing the grid', () {
    const normalStyle =
        '''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="10"/><name val="Arial"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''';
    final styles = SmlStyleSheet.parse(normalStyle);
    final sheet = SmlWorksheet(name: 'Fit', sheetId: 1)
      ..pageSetup = (SmlPageSetup(
        marginLeftIn: 1,
        marginRightIn: 1,
        fitToPage: true,
      )..setExcelPaperSize(1));
    for (final (column, width) in [420.0, 600.0, 600.0].indexed) {
      sheet.setColumnWidth(column, width * 4 / 3);
    }
    for (final (column, label) in ['X', 'Y', 'Z'].indexed) {
      sheet.cell(SmlCellRef(column, 0))
        ..value = label
        ..fontSize = 10;
    }
    final workbook = SmlWorkbook(sheets: [sheet], styles: styles);
    PdfDisplayList printSheet() {
      final pdf = PdfFile.open(OfficePrint.workbook(workbook, font: font));
      expect(pdf.pageCount, 1);
      return pdf.displayList(0);
    }

    double fontSize(PdfDisplayList page) => page.ops
        .whereType<PdfDrawText>()
        .firstWhere((mark) => mark.text == 'X')
        .size;

    final inferred = printSheet();
    expect(fontSize(inferred), closeTo(3.4, .01));
    expect(inferred.runs.map((run) => run.text), containsAll(['X', 'Y']));
    expect(inferred.runs.map((run) => run.text), isNot(contains('Z')));

    final helveticaStyles = SmlStyleSheet.parse(
      normalStyle
          .replaceFirst('Arial', 'Helvetica Neue')
          .replaceFirst(
            '<xf fontId="0" xfId="0"/>',
            '<xf fontId="0" xfId="0" applyAlignment="1">'
                '<alignment vertical="top"/></xf>',
          ),
    );
    final fittedHelvetica = OfficePrint.workbook(
      SmlWorkbook(sheets: [sheet], styles: helveticaStyles),
      font: font,
    );
    expect(_inflated(fittedHelvetica).join(), contains('72.760 60.180 Tm'));

    sheet.pageSetup!.fitToHeight = 0;
    expect(fontSize(printSheet()), closeTo(3.4, .01));
    sheet.pageSetup!.fitToHeight = 1;

    sheet.cellA1('C1').value = List.filled(180, 'W').join();
    expect(fontSize(printSheet()), lessThan(3.4));

    sheet.cellA1('C1').value = 'Z';
    sheet.printArea = SmlRange.parse('A1:C1');
    final explicitArea = printSheet();
    expect(fontSize(explicitArea), closeTo(2.8, .01));
    expect(explicitArea.runs.map((run) => run.text), contains('Z'));

    sheet.printArea = null;
    sheet.setColumnWidth(2, 220 * 4 / 3);
    final oneOversizedColumn = printSheet();
    expect(fontSize(oneOversizedColumn), closeTo(3.7, .01));
    expect(oneOversizedColumn.runs.map((run) => run.text), contains('Z'));

    sheet
      ..printArea = SmlRange.parse('A1:C1')
      ..setColumnWidth(0, 600 * 4 / 3)
      ..setColumnWidth(1, 420 * 4 / 3);
    final explicitOversizedColumn = printSheet();
    expect(fontSize(explicitOversizedColumn), closeTo(4.2, .01));
    final marks = explicitOversizedColumn.ops.whereType<PdfDrawText>();
    final wideColumnX = marks.firstWhere((mark) => mark.text == 'X').x;
    expect(
      marks.firstWhere((mark) => mark.text == 'Y').x - wideColumnX,
      closeTo(600 * .42, .01),
    );
  });

  test('fitted portrait rows use the inherited print pitch', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="12"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2"><xf fontId="0" xfId="0"/><xf fontId="1" xfId="0" applyFont="1"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet =
        SmlWorksheet(
            name: 'Fitted rows',
            sheetId: 1,
            pageSetup: SmlPageSetup(paperSize: 9, fitToPage: true),
            columnProperties: {
              for (var col = 0; col < SmlWorksheet.excelColumnCount; col++)
                col: {'style': '1'},
            },
          )
          ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
          ..printArea = SmlRange.parse('A1:C4')
          ..setColumnWidth(0, 100)
          ..setColumnWidth(1, 880)
          ..setColumnWidth(2, 100);
    const authoredHeights = [50.1, 52.5, 51.0];
    for (final (row, height) in authoredHeights.indexed) {
      // A bottom-aligned mark tracks the bottom of its row.
      sheet.importRowHeight(
        row + 1,
        SmlWorksheet.rowHeightFromExcel(height),
        automatic: false,
      );
    }
    for (var row = 0; row < 4; row++) {
      sheet.cell(SmlCellRef(0, row))
        ..value = 'X'
        ..styleIndex = 0
        ..fontSize = 11;
    }
    final book = SmlWorkbook(sheets: [sheet], styles: styles);
    final pdf = PdfFile.open(OfficePrint.workbook(book, font: font));
    expect(pdf.pageCount, 1);
    final marks = pdf
        .displayList(0)
        .ops
        .whereType<PdfDrawText>()
        .where((mark) => mark.text == 'X')
        .toList();
    expect(marks, hasLength(4));
    final scale = marks.first.size / 11;
    expect([
      for (var row = 1; row < marks.length; row++)
        marks[row].y - marks[row - 1].y,
    ], [46, 49, 47].map((points) => closeTo(points * scale, .01)));
    expect(
      sheet.rowHeights.values,
      authoredHeights.map(SmlWorksheet.rowHeightFromExcel),
    );
  });

  test('a native two-cell drawing continues across both page breaks', () {
    final sheet =
        SmlWorksheet(name: 'Drawing', sheetId: 1, pageSetup: SmlPageSetup())
          ..setColumnWidth(0, 120)
          ..setRowHeight(0, 120)
          ..importManualPageBreak(1, rows: false)
          ..importManualPageBreak(1, rows: true);
    sheet.drawings.add(
      SmlDrawing(
        col: 0,
        row: 0,
        offsetX: 16,
        offsetY: 20,
        importedEndMarker: (col: 1, row: 1, colEmu: 508000, rowEmu: 508000),
        visual: OfficeVisual(
          kind: OfficeVisualKind.chartColumn,
          title: 'Across pages',
          points: OfficeVisual.sampleSeries(),
        ),
      ),
    );

    final bytes = OfficePrint.workbook(SmlWorkbook(sheets: [sheet]));
    final pdf = PdfFile.open(bytes);
    expect(pdf.pageCount, 4);
    for (var index = 0; index < pdf.pageCount; index++) {
      final content = pdf.store.streamBytes(pdf.pageDict(index)['Contents'])!;
      expect(String.fromCharCodes(content), contains('W n'));
      expect(pdf.displayList(index).error, isNull);
    }
  });

  test(
    'authored A3 fit uses whole-point paper and margins at the scale cutoff',
    () {
      final sheet = SmlWorksheet(name: 'A3', sheetId: 1)
        ..pageSetup = (SmlPageSetup(
          orientation: SmlPageOrientation.landscape,
          marginLeftIn: 0.7,
          marginRightIn: 0.7,
          fitToPage: true,
        )..setExcelPaperSize(8))
        ..printArea = SmlRange.parse('A1:C1');
      sheet.cellA1('A1')
        ..value = 'Scale'
        ..fontSize = 10;
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
      );
      for (final (column, width) in [464.0, 464.0, 467.5].indexed) {
        book.firstSheet.setColumnWidth(column, width * 4 / 3);
      }
      final pdf = PdfFile.open(OfficePrint.workbook(book, font: font));
      expect(pdf.pageCount, 1);
      expect(
        pdf.displayList(0).ops.whereType<PdfDrawText>().first.size,
        closeTo(7.8, 0.01),
      );
    },
  );

  test('landscape Arial fit uses whole-point width and refits auto rows', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="10"/><name val="Arial"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Fit', sheetId: 1)
      ..pageSetup = SmlPageSetup(
        orientation: SmlPageOrientation.landscape,
        fitToPage: true,
      )
      ..printArea = SmlRange.parse('A1:C3')
      ..importedDefaultRowHeightPx = 17;
    for (final (column, width) in [260.0, 270.0, 338.0].indexed) {
      sheet.setColumnWidth(column, width * 4 / 3);
    }
    for (final (row, label) in ['X', 'Y', 'Z'].indexed) {
      sheet.cell(SmlCellRef(0, row))
        ..value = label
        ..fontSize = 10;
    }
    sheet.cellA1('B2')
      ..value = ' '
      ..fontSize = 10
      ..wrapText = true;
    sheet.cellA1('C3')
      ..value = 12
      ..fontSize = 10
      ..wrapText = true;
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        font: font,
      ),
    );
    expect(pdf.pageCount, 1);
    final marks = pdf.displayList(0).ops.whereType<PdfDrawText>();
    final first = marks.singleWhere((mark) => mark.text == 'X');
    final second = marks.singleWhere((mark) => mark.text == 'Y');
    final third = marks.singleWhere((mark) => mark.text == 'Z');
    expect(first.size, closeTo(8.4, .01));
    expect(second.y - first.y, closeTo(14 * .84, .01));
    expect(third.y - second.y, closeTo(13 * .84, .01));
  });

  test('centered Arial wrap reserves break spaces only for short labels', () {
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="10"/><name val="Arial"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0" applyAlignment="1">
    <alignment horizontal="center" vertical="center" wrapText="1"/>
  </xf></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final metrics = FontMetrics(font: face, fontSizePoints: 10);
    final firstLineWidth = 'AAAA BBBB'.runes.fold(
      0,
      (width, cp) => width + metrics.characterWidth(cp).round(),
    );
    final sheet = SmlWorksheet(name: 'Wrap', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9, fitToPage: true, fitToHeight: 0)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(13.2)
      ..printArea = SmlRange.parse('A1:A2')
      ..setColumnWidth(0, (firstLineWidth + 5) * 4 / 3)
      ..setRowHeight(0, SmlWorksheet.rowHeightFromExcel(52))
      ..setRowHeight(1, SmlWorksheet.rowHeightFromExcel(52));
    for (final (row, label) in ['AAAA BBBB CCCCC', 'AAAA BBBBI'].indexed) {
      sheet.cell(SmlCellRef(0, row))
        ..value = label
        ..fontSize = 10
        ..horizontalAlign = SmlHAlign.center
        ..wrapText = true;
    }
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        fonts: OfficeFontSet(
          faces: [OfficeFontFace(font: face, family: 'Arial')],
        ),
      ),
    );
    final lines = <double, StringBuffer>{};
    for (final mark in pdf.displayList(0).ops.whereType<PdfDrawText>()) {
      lines.putIfAbsent(mark.y, StringBuffer.new).write(mark.text);
    }
    expect(lines.values.map((line) => line.toString().trim()), [
      'AAAA BBBB',
      'CCCCC',
      'AAAA',
      'BBBBI',
    ]);
  });

  test('width-fitted Arial print areas reserve space for wrapped rows', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="10"/><name val="Arial"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0" xfId="0" applyAlignment="1"><alignment vertical="top"/></xf>
    <xf fontId="0" xfId="0" applyAlignment="1"><alignment wrapText="1"/></xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Print area', sheetId: 1)
      ..pageSetup = SmlPageSetup(
        paperSize: 9,
        fitToPage: true,
        fitToHeight: 0,
        printGridlines: true,
      )
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(13.2)
      ..printArea = SmlRange.parse('A1:B4')
      ..setColumnWidth(0, 350 * 4 / 3)
      ..setColumnWidth(1, 400 * 4 / 3)
      ..setRowHeight(2, SmlWorksheet.rowHeightFromExcel(24));
    for (final (row, label) in ['X', 'Y', 'Z', 'W'].indexed) {
      sheet.cell(SmlCellRef(0, row))
        ..value = label
        ..fontSize = 10;
    }
    for (final row in [0, 2]) {
      sheet.cell(SmlCellRef(1, row))
        ..value = 'Wrapped label'
        ..styleIndex = 1
        ..fontSize = 10
        ..wrapText = true;
    }
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        font: font,
      ),
    );
    expect(pdf.pageCount, 1);
    final scale =
        pdf.displayList(0).ops.whereType<PdfDrawText>().first.size / 10;
    final content = pdf.store.streamBytes(pdf.pageDict(0)['Contents'])!;
    final frames = RegExp(
      r'([\d.]+) ([\d.]+) ([\d.]+) ([\d.]+) re\s+S',
    ).allMatches(String.fromCharCodes(content)).toList();
    expect(frames, isNotEmpty);
    final firstColumn = frames.first.group(1);
    expect(
      frames
          .where((frame) => frame.group(1) == firstColumn)
          .map((frame) => double.parse(frame.group(4)!) / scale),
      [closeTo(14, .01), closeTo(13, .01), closeTo(24, .01), closeTo(13, .01)],
    );
  });

  test('fitted landscape Arial headings refit mixed-size wrapped text', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="10"/><name val="Arial"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0" applyAlignment="1">
    <alignment vertical="top" wrapText="1"/>
  </xf></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final strings = SharedStringTable.parse('''
<sst xmlns="${OfficeNamespaces.x}"><si>
  <r><t>X&#10;One&#10;Two&#10;Three&#10;</t></r>
  <r><rPr><rFont val="Arial"/><sz val="9"/></rPr><t>Small label</t></r>
</si></sst>''');
    final sheet = SmlWorksheet(name: 'Ledger', sheetId: 1)
      ..pageSetup = SmlPageSetup(
        orientation: SmlPageOrientation.landscape,
        paperSize: 9,
        fitToPage: true,
        fitToHeight: 10,
        marginLeftIn: 18 / 25.4,
        marginRightIn: 18 / 25.4,
        marginTopIn: 30 / 25.4,
      )
      ..printArea = SmlRange.parse('A1:C2')
      ..printTitleCols = SmlRange.parse('A1:A2')
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(13.2)
      ..setColumnWidth(0, 240 * 4 / 3)
      ..setColumnWidth(1, 700 * 4 / 3)
      ..setColumnWidth(2, 700 * 4 / 3)
      ..importRowHeight(
        0,
        SmlWorksheet.rowHeightFromExcel(79.2),
        automatic: true,
      );
    sheet.row(0)
      ..nativeBaselineDescentPx = .25
      ..nativeLayout = (
        styleIndex: 0,
        customFormat: true,
        thickTop: false,
        thickBottom: false,
      );
    sheet.cellA1('A1')
      ..value = strings[0]
      ..sourceRichString = strings.richAt(0)
      ..fontSize = 10;
    sheet.cellA1('A2')
      ..value = 'Y'
      ..fontSize = 10;
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        font: font,
      ),
    );
    expect(pdf.pageCount, 1);
    final marks = pdf.displayList(0).ops.whereType<PdfDrawText>();
    final first = marks.singleWhere((mark) => mark.text == 'X');
    final second = marks.singleWhere((mark) => mark.text == 'Y');
    final scale = first.size / 10;
    expect(scale, lessThan(1));
    expect(
      first.x,
      closeTo(((18 / 25.4 * 72 / scale).round() + 2) * scale, .001),
    );
    expect(second.y - first.y, closeTo(70 * scale, .001));
  });

  test(
    'fitted compact Arial grids refit rich text and align accounting zeros',
    () {
      final face = SfntFont.parse(
        File(
          '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
        ).readAsBytesSync(),
      );
      final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <numFmts count="1">
    <numFmt numFmtId="164" formatCode="0;0;_-* &quot;-&quot;??&quot; €&quot;_-"/>
  </numFmts>
  <fonts count="1"><font><sz val="10"/><name val="Arial"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="3">
    <xf fontId="0" xfId="0" applyAlignment="1">
      <alignment vertical="top" wrapText="1"/>
    </xf>
    <xf fontId="0" xfId="0" applyAlignment="1">
      <alignment vertical="center" wrapText="1"/>
    </xf>
    <xf fontId="0" xfId="0" numFmtId="164" applyAlignment="1" applyNumberFormat="1">
      <alignment vertical="top" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
      final sheet = SmlWorksheet(name: 'Rows', sheetId: 1)
        ..pageSetup = SmlPageSetup(fitToPage: true, printGridlines: true)
        ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(12.8)
        ..setColumnWidth(0, 180)
        ..importRowHeight(
          1,
          SmlWorksheet.rowHeightFromExcel(13.35),
          automatic: true,
        );
      sheet.cellA1('A1')
        ..value = 'First label'
        ..fontSize = 10;
      sheet.cellA1('A3')
        ..value = 100
        ..fontSize = 10;
      final strings = SharedStringTable.parse('''
<sst xmlns="${OfficeNamespaces.x}"><si>
  <r><rPr><rFont val="Arial"/><sz val="10"/><b/></rPr><t>Heading&#10;</t></r>
  <r><rPr><rFont val="Arial"/><sz val="10"/></rPr><t>One&#10;Two&#10;Three</t></r>
</si><si>
  <r><t xml:space="preserve">Second </t></r>
  <r><rPr><i/></rPr><t>label</t></r>
</si><si>
  <r><rPr><rFont val="Arial"/><sz val="14"/></rPr><t>Q&#10;</t></r>
  <r><rPr><rFont val="Arial"/><sz val="8"/></rPr><t>WWWWWWWWWWWWWWW JX</t></r>
</si></sst>''');
      sheet.cellA1('A2')
        ..value = strings[1]
        ..sourceRichString = strings.richAt(1)
        ..fontSize = 10;
      sheet.importRowHeight(
        3,
        SmlWorksheet.rowHeightFromExcel(52.3),
        automatic: true,
      );
      sheet.cellA1('A4')
        ..value = strings[0]
        ..sourceRichString = strings.richAt(0)
        ..styleIndex = 1
        ..fontSize = 10;
      sheet.setRowHeight(4, SmlWorksheet.rowHeightFromExcel(45));
      sheet.cellA1('A5')
        ..value = strings[2]
        ..sourceRichString = strings.richAt(2)
        ..fontSize = 14;
      sheet.cellA1('A6')
        ..value = 0
        ..styleIndex = 2
        ..fontSize = 10;
      for (final row in sheet.rows.values) {
        row.nativeBaselineDescentPx = .25;
      }
      final workbook = SmlWorkbook(sheets: [sheet], styles: styles);
      final pdf = PdfFile.open(
        OfficePrint.workbook(
          workbook,
          fonts: OfficeFontSet(
            primary: face,
            faces: [OfficeFontFace(font: face, family: 'Arial')],
          ),
        ),
      );
      final ops = pdf.displayList(0).ops;
      final rows = ops.whereType<PdfStrokePath>().toList();
      expect(rows, hasLength(6));
      double height(PdfStrokePath path) {
        final ys = path.points
            .where((point) => point.kind != PdfPathKind.close)
            .map((point) => point.y);
        return ys.reduce(math.max) - ys.reduce(math.min);
      }

      expect(rows.map(height), [
        closeTo(14, .001),
        closeTo(14, .001),
        closeTo(13, .001),
        closeTo(57, .001),
        closeTo(45, .001),
        closeTo(13, .001),
      ]);

      PdfDrawText mark(String token) =>
          ops.whereType<PdfDrawText>().firstWhere((mark) => mark.text == token);
      double baseline(String token) => mark(token).y + mark(token).size;
      final bigAscent = face.unitsToPoints(face.ascender, 14).ceil();
      final bigDescent = face.unitsToPoints(-face.descender, 14).ceil();
      final smallAscent = face.unitsToPoints(face.ascender, 8).ceil();
      final smallDescent = face.unitsToPoints(-face.descender, 8).ceil();
      final smallGap = math.max(0, face.unitsToPoints(face.lineGap, 8).ceil());
      expect(baseline('Q') - rows[4].points.first.y, closeTo(bigAscent, .001));
      expect(
        baseline('W') - baseline('Q'),
        closeTo(bigDescent + smallGap + smallAscent, .001),
      );
      expect(
        baseline('J') - baseline('W'),
        closeTo(smallDescent + smallGap + smallAscent, .001),
      );
      final metrics = FontMetrics(font: face, fontSizePoints: 10);
      expect(
        mark('€').x - mark('-').x,
        closeTo(
          metrics.characterWidth(0x2d).round() +
              3 * metrics.characterWidth(0x20).round(),
          .001,
        ),
      );
    },
  );

  for (final (defaultHeight, cachedHeight, printHeight, topMargin, gridTop) in [
    (13.0, 70.0, 70.0, .75, 54.0),
    (13.2, 66.0, 69.0, 30 / 25.4, 85.5),
    (12.8, 64.0, 69.0, 30 / 25.4, 85.5),
  ]) {
    test(
      'scaled Arial column bands project a $defaultHeight-point cache consistently',
      () {
        final font = SfntFont.parse(
          File(
            '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
          ).readAsBytesSync(),
        );
        final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <numFmts count="3">
    <numFmt numFmtId="165" formatCode="0;0;0;_-@_-"/>
    <numFmt numFmtId="166" formatCode="_-* 0.00&quot; €&quot;_-"/>
    <numFmt numFmtId="167" formatCode="_-* 0.00&quot; €&quot;_W"/>
  </numFmts>
  <fonts count="2">
    <font><sz val="10"/><name val="Arial"/></font>
    <font><sz val="11"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="4">
    <xf fontId="0" xfId="0" applyAlignment="1">
      <alignment vertical="top" wrapText="1"/>
    </xf>
    <xf fontId="1" xfId="0" numFmtId="165" applyAlignment="1">
      <alignment wrapText="1"/>
    </xf>
    <xf fontId="1" xfId="0" numFmtId="166" applyAlignment="1">
      <alignment wrapText="1"/>
    </xf>
    <xf fontId="1" xfId="0" numFmtId="167" applyAlignment="1">
      <alignment wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
        final sheet = SmlWorksheet(name: 'Bands', sheetId: 1)
          ..pageSetup = SmlPageSetup(
            paperSize: 9,
            scale: 75,
            marginTopIn: topMargin,
            marginLeftIn: 18 / 25.4,
          )
          ..printArea = SmlRange.parse('A1:B4')
          ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(
            defaultHeight,
          )
          ..importRowHeight(
            0,
            SmlWorksheet.rowHeightFromExcel(cachedHeight),
            automatic: true,
          )
          ..setRowHeight(1, SmlWorksheet.rowHeightFromExcel(30.5));
        for (var column = 0; column < 2; column++) {
          sheet.setColumnWidth(column, 420 * 4 / 3);
          sheet.cell(SmlCellRef(column, 0))
            ..value = 'H'
            ..fontSize = 10
            ..wrapText = true;
          sheet.cell(SmlCellRef(column, 1))
            ..styleIndex = 1
            ..value = 'A\nB'
            ..fontSize = 11
            ..wrapText = true;
          for (final row in [2, 3]) {
            sheet.cell(SmlCellRef(column, row))
              ..styleIndex = row
              ..value = 123.45
              ..fontSize = 11
              ..wrapText = true;
          }
        }
        sheet.rows[0]!.nativeBaselineDescentPx = .2;
        final pdf = PdfFile.open(
          OfficePrint.workbook(
            SmlWorkbook(sheets: [sheet], styles: styles),
            fonts: OfficeFontSet(
              faces: [OfficeFontFace(font: font, family: 'Arial')],
            ),
          ),
        );
        expect(pdf.pageCount, 2);
        for (var page = 0; page < pdf.pageCount; page++) {
          final marks = {
            for (final mark
                in pdf.displayList(page).ops.whereType<PdfDrawText>())
              mark.text: mark,
          };
          final a = marks['A']!;
          final b = marks['B']!;
          expect(a.x - b.x, closeTo(4 * .75, .001));
          expect(
            b.y + b.size,
            closeTo(gridTop + (printHeight + 30 - 2) * .75, .001),
          );
          if (defaultHeight != 13) {
            expect(marks['H']!.x, closeTo(53.25, .001));
            final amounts = pdf
                .displayList(page)
                .ops
                .whereType<PdfDrawText>()
                .where((mark) => mark.text.contains('€'))
                .toList();
            expect(amounts, hasLength(2));
            final metrics = FontMetrics(font: font, fontSizePoints: 11);
            final spacerDifference =
                metrics.characterWidth(0x57).round() -
                metrics.characterWidth(0x2d).round();
            expect(
              amounts[0].x - amounts[1].x,
              closeTo(spacerDifference * .75, .001),
            );
          }
        }
      },
    );
  }

  test('top-aligned print headings use the size of each wrapped line', () {
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="10"/><name val="Arial"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0" applyAlignment="1">
    <alignment horizontal="right" vertical="top" wrapText="1"/>
  </xf></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Amounts', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9, scale: 70)
      ..setColumnWidth(0, 100)
      ..setRowHeight(0, SmlWorksheet.rowHeightFromExcel(45));
    final rich = SharedStringTable.parse(
      '<sst xmlns="${OfficeNamespaces.x}"><si>'
      '<r><t>X\n</t></r>'
      '<r><rPr><rFont val="Arial"/><sz val="8"/></rPr><t>Y\nZ</t></r>'
      '</si></sst>',
    );
    sheet.cellA1('A1')
      ..value = rich[0]
      ..sourceRichString = rich.richAt(0)
      ..fontSize = 10
      ..wrapText = true
      ..horizontalAlign = SmlHAlign.right;
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        fonts: OfficeFontSet(
          faces: [OfficeFontFace(font: face, family: 'Arial')],
        ),
      ),
    );
    final marks = {
      for (final mark in pdf.displayList(0).ops.whereType<PdfDrawText>())
        mark.text: mark,
    };
    expect(marks['Y']!.size, closeTo(8 * .7, .001));
    expect(marks['Z']!.y - marks['Y']!.y, closeTo(11 * .7, .001));
  });

  test('authored worksheet justification stretches wrapped lines only', () {
    List<PdfDrawText> printMarks(String alignment) {
      final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="10"/><name val="Arial"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0" applyAlignment="1">
    <alignment horizontal="$alignment" vertical="top" wrapText="1"/>
  </xf></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
      final sheet = SmlWorksheet(name: 'Wrap', sheetId: 1)
        ..pageSetup = SmlPageSetup()
        ..setColumnWidth(0, 85 * 4 / 3)
        ..setRowHeight(0, 96);
      sheet.cellA1('A1')
        ..fontSize = 10
        ..wrapText = true
        ..value = 'Alpha beta gamma delta epsilon zeta eta theta iota';
      final pdf = PdfFile.open(
        OfficePrint.workbook(
          SmlWorkbook(sheets: [sheet], styles: styles),
          font: font,
        ),
      );
      return pdf.displayList(0).ops.whereType<PdfDrawText>().toList();
    }

    final left = printMarks('left');
    final justified = printMarks('justify');
    final justStarts = justified.where((mark) => mark.y == justified.first.y);
    final leftStarts = left.where((mark) => mark.y == left.first.y);
    expect(
      justStarts.map((mark) => mark.text),
      leftStarts.map((mark) => mark.text),
    );
    expect(justStarts.last.x, greaterThan(leftStarts.last.x));
    expect(justified.last.x, closeTo(left.last.x, .001));
  });

  test('width-fitted Arial rows retain their native print pitch', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="10"/><name val="Arial"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    for (final (defaultHeight, screenHeight, printHeight) in [
      (13.0, 29.75, 29.0),
      (13.2, 22.8, 26.0),
      (12.8, 23.5, 26.0),
    ]) {
      final sheet = SmlWorksheet(name: 'Fit to width', sheetId: 1)
        ..pageSetup = SmlPageSetup(
          paperSize: 9,
          fitToPage: true,
          fitToHeight: 0,
          marginLeftIn: .7,
          marginRightIn: .7,
          marginTopIn: .7874,
          marginBottomIn: .7874,
        )
        ..printArea = SmlRange.parse('A1:C53')
        ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(
          defaultHeight,
        );
      for (final (column, width) in [274.0, 375.0, 427.0].indexed) {
        sheet.setColumnWidth(column, width * 4 / 3);
      }
      for (var row = 0; row < 53; row++) {
        sheet.cell(SmlCellRef(0, row))
          ..value = 'X'
          ..fontSize = 10;
        sheet.rows[row]!.nativeBaselineDescentPx = .2;
        sheet.importRowHeight(
          row,
          SmlWorksheet.rowHeightFromExcel(screenHeight),
          automatic: true,
        );
      }
      if (defaultHeight == 12.8) {
        sheet.cellA1('B1')
          ..value = 'First\nSecond\nThird'
          ..fontSize = 9
          ..wrapText = true;
        sheet.cellA1('A1').fillRgb = 'D0D0D0';
      }
      final pdf = PdfFile.open(
        OfficePrint.workbook(
          SmlWorkbook(sheets: [sheet], styles: styles),
          font: font,
        ),
      );
      expect(pdf.pageCount, 1);
      final ops = pdf.displayList(0).ops;
      final marks = ops
          .whereType<PdfDrawText>()
          .where((mark) => mark.text == 'X')
          .toList();
      expect(marks, hasLength(53));
      expect(marks.first.size, closeTo(4.6, .001));
      expect(marks[2].y - marks[1].y, closeTo(printHeight * .46, .001));
      if (defaultHeight == 12.8) {
        final row = ops.whereType<PdfFillPath>().singleWhere(
          (fill) => fill.color == 0xffd0d0d0,
        );
        final ys = row.points
            .where((point) => point.kind != PdfPathKind.close)
            .map((point) => point.y);
        expect(
          ys.reduce(math.max) - ys.reduce(math.min),
          closeTo(39 * .46, .001),
        );
      }
    }
  });

  test('imported worksheet fits text and cells at the same small scale', () {
    final sheet = SmlWorksheet(
      name: 'Wide',
      sheetId: 1,
      pageSetup: SmlPageSetup(fitToPage: true),
    );
    sheet.printArea = SmlRange.parse('A1:D1');
    for (var col = 0; col < 4; col++) {
      sheet.setColumnWidth(col, 1000);
    }
    sheet.cellA1('A1')
      ..value = 'Wide worksheet'
      ..fontSize = 10;

    final source = SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet]));
    final book = SheetDeserializer().readBytes(source);
    final bytes = OfficePrint.workbook(book, font: font);
    final pdf = PdfFile.open(bytes);
    expect(pdf.pageCount, 1);
    final content = _inflated(bytes).join();
    final fontSizes = RegExp(
      r'/\S+ (\d+(?:\.\d+)?) Tf',
    ).allMatches(content).map((match) => double.parse(match[1]!));
    expect(fontSizes, isNotEmpty);
    expect(fontSizes, everyElement(inExclusiveRange(0, 4)));
  });

  test('imported fit-to-page paginates at the 10 percent minimum', () {
    final sheet = SmlWorksheet(
      name: 'Tall',
      sheetId: 1,
      pageSetup: SmlPageSetup(fitToPage: true),
      printArea: SmlRange.parse('A1:A32'),
    );
    for (var row = 0; row < 32; row++) {
      sheet.setRowHeight(row, 400);
      sheet.cell(SmlCellRef(0, row))
        ..value = 'Row ${row + 1}'
        ..fontSize = 10;
    }

    final source = SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet]));
    final book = SheetDeserializer().readBytes(source);
    final bytes = OfficePrint.workbook(book);
    final pdf = PdfFile.open(bytes);
    expect(pdf.pageCount, 2);
    final lastPage = pdf.displayList(1).runs;
    expect(lastPage.map((run) => run.text), contains('Row 32'));
    expect(_inflated(bytes).join(), matches(RegExp(r' 1(?:\.0+)? Tf')));

    final overridden = OfficePrint.workbook(
      book,
      options: const PdfSheetPrintOptions(fitOverride: true),
    );
    expect(_pageCount(overridden), 1);
  });

  test('the native fit floor leaves room for the bottom grid rule', () {
    final sheet = SmlWorksheet(name: 'Fit', sheetId: 1)
      ..pageSetup = (SmlPageSetup(
        marginTopIn: 356 / 72,
        marginBottomIn: 356 / 72,
        fitToPage: true,
      )..setExcelPaperSize(1))
      ..printArea = SmlRange.parse('A1:A5');
    for (var row = 0; row < 5; row++) {
      sheet.setRowHeight(row, 200 * 4 / 3);
      sheet.cell(SmlCellRef(0, row))
        ..value = 'Row ${row + 1}'
        ..fontSize = 10;
    }
    final workbook = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    final pdf = PdfFile.open(OfficePrint.workbook(workbook, font: font));
    expect(pdf.pageCount, 2);
    expect(
      pdf.displayList(0).runs.map((run) => run.text),
      containsAll(['Row 1', 'Row 2', 'Row 3']),
    );
    expect(
      pdf.displayList(0).runs.map((run) => run.text),
      isNot(contains('Row 4')),
    );
    expect(
      pdf.displayList(1).runs.map((run) => run.text),
      containsAll(['Row 4', 'Row 5']),
    );

    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="10"/><name val="Helvetica Neue"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0" xfId="0" applyAlignment="1"><alignment vertical="top"/></xf>
    <xf fontId="0" xfId="0" applyAlignment="1"><alignment vertical="center" wrapText="1"/></xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    sheet.pageSetup!.footerMarginIn = 0.25;
    sheet.headerFooter = SmlHeaderFooter(
      footerCenter: '&"Helvetica Neue,Regular"&12&P',
      scaleWithDocument: true,
    );
    final rich = SharedStringTable.parse(
      '<sst xmlns="${OfficeNamespaces.x}"><si><r>'
      '<rPr><sz val="10"/><u/></rPr><t>Row 1</t></r></si></sst>',
    );
    sheet.cellA1('A1').sourceRichString = rich.richAt(0);
    sheet.cellA1('A2')
      ..styleIndex = 0
      ..value = 'Text 🇺🇦';
    const url = 'https://example.test/a12';
    final label = SharedStringTable.parse(
      '<sst xmlns="${OfficeNamespaces.x}"><si>'
      '<r><t xml:space="preserve">Flag 🇺🇦 </t></r>'
      '<r><rPr><sz val="10"/><u/></rPr><t>$url</t></r></si></sst>',
    );
    sheet.setColumnWidth(0, 200);
    sheet.cellA1('A3')
      ..styleIndex = 0
      ..value = 'Flag 🇺🇦 $url'
      ..hyperlink = url
      ..sourceRichString = label.richAt(0);
    sheet.cellA1('A4')
      ..styleIndex = 1
      ..wrapText = true
      ..value = 'Flag 🇺🇦 $url'
      ..hyperlink = url
      ..sourceRichString = label.richAt(0);
    final wrappedLabel = SharedStringTable.parse(
      '<sst xmlns="${OfficeNamespaces.x}"><si>'
      '<r><t xml:space="preserve">Flag 🇺🇦&#10;</t></r>'
      '<r><rPr><sz val="10"/><u/></rPr><t>$url</t></r></si></sst>',
    );
    sheet.cellA1('A5')
      ..styleIndex = 0
      ..wrapText = true
      ..value = 'Flag 🇺🇦\n$url'
      ..hyperlink = url
      ..sourceRichString = wrappedLabel.richAt(0);
    final fittedHelvetica = OfficePrint.workbook(
      SmlWorkbook(sheets: [sheet], styles: styles),
      font: font,
    );
    expect(
      _inflated(fittedHelvetica).join(),
      matches(RegExp(r'^56\.900 356\.300 [\d.]+ [\d.]+ re$', multiLine: true)),
    );
    expect(_inflated(fittedHelvetica).join(), contains('305.600 773.500 Tm'));
    expect(_inflated(fittedHelvetica).join(), contains('56.900 377.100 Tm'));
    final fittedStream = _inflated(fittedHelvetica).join();
    expect(fittedStream, contains('56.900 397.100 Tm'));
    expect(RegExp(r' 0 re\nS').allMatches(fittedStream).length, greaterThan(1));
    // The wrapped label has a typographic baseline, while its link strokes
    // are anchored to the unscaled printer grid.
    final wrappedPage = PdfFile.open(fittedHelvetica).displayList(1);
    final linkStart = wrappedPage.ops.whereType<PdfDrawText>().firstWhere(
      (mark) => mark.text == 'h',
    );
    final stroke = wrappedPage.ops.whereType<PdfStrokePath>().firstWhere(
      (path) => (path.points.first.x - linkStart.x - .05).abs() < .001,
    );
    final baseline = linkStart.y + linkStart.size;
    expect(
      stroke.points.first.y,
      closeTo(((baseline * 10 + 1e-9).floor() + 1.5) / 10, .001),
    );
    // Embedded fonts show subset glyph IDs, synthetic fonts show ASCII; the
    // print origin itself must not move.
    expect(
      fittedStream,
      matches(RegExp(r'56\.900 377\.100 Tm\n(?:\[[^\]]*\] TJ|\([^)]*\) Tj)')),
    );
    expect(
      fittedStream,
      matches(RegExp(r'56\.900 378\.400 Tm\n(?:\[[^\]]*\] TJ|\([^)]*\) Tj)')),
    );
    final fittedPage = PdfFile.open(fittedHelvetica).displayList(0);
    final glyph = fittedPage.ops.whereType<PdfDrawText>().firstWhere(
      (mark) => mark.text == 'R',
    );
    final underline = fittedPage.ops.whereType<PdfFillPath>().firstWhere(
      (path) =>
          (path.points.first.x - glyph.x).abs() < .001 &&
          (path.points.first.y - glyph.y - glyph.size - .1).abs() < .001,
    );
    expect(underline.points[2].y - underline.points.first.y, closeTo(.1, .001));

    const destination = 'https://example.test/destination';
    sheet.cellA1('A5').hyperlink = destination;
    final captionPdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        font: font,
      ),
    );
    expect(
      captionPdf.annotsOn(1).map((annotation) => annotation.uri),
      contains(destination),
    );
    final captionPage = captionPdf.displayList(1);
    final captionStart = captionPage.ops.whereType<PdfDrawText>().lastWhere(
      (mark) => mark.text == 'h',
    );
    final captionBaseline = captionStart.y + captionStart.size;
    final captionUnderlineY =
        ((captionBaseline * 10 + 1e-9).floor() + 1.5) / 10;
    final captionStrokes = captionPage.ops.whereType<PdfStrokePath>().where(
      (path) => (path.points.first.y - captionUnderlineY).abs() < .001,
    );
    expect(captionStrokes, hasLength(greaterThan(1)));
  });

  test('plain wrapped fitted labels align to the printer baseline', () {
    final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="10"/><name val="Helvetica Neue"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0" applyAlignment="1">
    <alignment vertical="top"/>
  </xf></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>""");
    final sheet = SmlWorksheet(name: 'Fit', sheetId: 1)
      ..pageSetup = (SmlPageSetup(
        marginTopIn: 356 / 72,
        marginBottomIn: 356 / 72,
        fitToPage: true,
      )..setExcelPaperSize(1))
      ..printArea = SmlRange.parse('A1:B5')
      ..setColumnWidth(0, 100)
      ..setColumnWidth(1, 100);
    for (var row = 0; row < 5; row++) {
      sheet.setRowHeight(row, SmlWorksheet.rowHeightFromExcel(200));
    }
    sheet.setRowHeight(0, SmlWorksheet.rowHeightFromExcel(199.9));
    sheet.cellA1('A2')
      ..fontSize = 10
      ..value = 'After';
    sheet.cellA1('A1')
      ..fontSize = 10
      ..value = 'First';
    sheet.cellA1('B1')
      ..fontSize = 10
      ..wrapText = true
      ..value = 'Wrap\nNext';
    sheet.cellA1('B2')
      ..fontSize = 10
      ..wrapText = true
      ..value = 'ΑΓ\nΔ';
    final link = SharedStringTable.parse(
      '<sst xmlns="${OfficeNamespaces.x}"><si>'
      '<r><t>Read&#10;</t></r><r><rPr><u/></rPr><t>Details</t></r>'
      '</si></sst>',
    );
    sheet.cellA1('A3')
      ..fontSize = 10
      ..value = 'Sample';
    sheet.cellA1('B3')
      ..fontSize = 10
      ..wrapText = true
      ..value = 'Read\nDetails'
      ..hyperlink = 'https://example.test/guide'
      ..sourceRichString = link.richAt(0);
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        fonts: OfficeFontSet(
          primary: face,
          faces: [OfficeFontFace(font: face, family: 'Helvetica Neue')],
        ),
      ),
    );
    final marks = pdf.displayList(0).ops.whereType<PdfDrawText>();
    double top(String firstLetter) =>
        marks.firstWhere((mark) => mark.text == firstLetter).y;
    expect(top('W'), closeTo(top('F'), .001));
    expect(top('N') - top('W'), closeTo(1.3, .001));
    expect(top('A') - top('F'), closeTo(20, .001));
    expect(top('R'), closeTo(top('S'), .001));
    expect(top('D') - top('R'), closeTo(1.3, .001));
    expect(pdf.annotsOn(0).single.uri, 'https://example.test/guide');

    double left(String glyph) =>
        marks.firstWhere((mark) => mark.text == glyph).x;
    expect(top('Α'), closeTo(top('A'), .001));
    expect(top('Δ') - top('Α'), closeTo(1.3, .001));
    expect(left('Α'), closeTo(left('W'), .001));
    final alphaAdvance = FontMetrics(
      font: face,
      fontSizePoints: 10,
    ).advanceWidth(face.glyphIdFor(0x391));
    expect(left('Γ') - left('Α'), closeTo(alphaAdvance.round() / 10, .001));
  });

  test('fitted merged headings use whole-point placement and advances', () {
    final sheet = SmlWorksheet(name: 'Fit', sheetId: 1)
      ..pageSetup = (SmlPageSetup(
        marginTopIn: 356 / 72,
        marginBottomIn: 356 / 72,
        fitToPage: true,
      )..setExcelPaperSize(1))
      ..printArea = SmlRange.parse('A1:B5');
    for (var row = 0; row < 5; row++) {
      sheet.setRowHeight(row, 200 * 4 / 3);
    }
    sheet.setColumnWidth(0, 100);
    sheet.setColumnWidth(1, 100);
    sheet.merges.add(SmlMerge.parse('A1:B1'));
    sheet.cellA1('A1')
      ..styleIndex = 0
      ..fontSize = 12
      ..horizontalAlign = SmlHAlign.center
      ..value = 'WWW';

    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="10"/><name val="Helvetica Neue"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1">
    <xf fontId="0" xfId="0" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final pdf = PdfFile.open(
      OfficePrint.workbook(SmlWorkbook(sheets: [sheet], styles: styles)),
    );
    final glyphs = pdf
        .displayList(0)
        .ops
        .whereType<PdfDrawText>()
        .where((mark) => mark.text == 'W')
        .toList();
    expect(glyphs, hasLength(3));
    expect(glyphs[0].x * 10, closeTo((glyphs[0].x * 10).round(), .001));
    expect(glyphs[1].x - glyphs[0].x, closeTo(1.1, .001));
    expect(glyphs[2].x - glyphs[1].x, closeTo(1.1, .001));
  });

  test(
    'worksheet PDF prints an installed color bitmap glyph',
    () {
      final sheet = SmlWorksheet(name: 'Print', sheetId: 1)
        ..pageSetup = SmlPageSetup()
        ..printArea = SmlRange.parse('A1');
      sheet.cellA1('A1').value = '✍';
      final bytes = OfficePrint.workbook(SmlWorkbook(sheets: [sheet]));
      final images = PdfFile.open(
        bytes,
      ).displayList(0).ops.whereType<PdfDrawImage>();
      expect(images, hasLength(1));
      expect(_inflated(bytes).join(), contains('/ActualText <FEFF270d>'));
    },
    skip:
        !Platform.isMacOS ||
        !File('/System/Library/Fonts/Apple Color Emoji.ttc').existsSync(),
  );

  test(
    'worksheet emoji selectors choose presentation without extra advance',
    () {
      final diagnostics = OfficeFontDiagnostics();
      final sheet = SmlWorksheet(name: 'Print', sheetId: 1)
        ..pageSetup = SmlPageSetup()
        ..printArea = SmlRange.parse('A1:A4');
      sheet.cellA1('A1').value = '\u270dA';
      sheet.cellA1('A2').value = '\u270d\ufe0fA';
      sheet.cellA1('A3').value = '\u270d\ufe0eA';
      sheet.cellA1('A4').value = '\u270d\ufe0f\u270d\ufe0fA';
      final bytes = OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet]),
        fonts: OfficeFontSet(diagnostics: diagnostics),
      );
      final ops = PdfFile.open(bytes).displayList(0).ops;
      expect(ops.whereType<PdfDrawImage>(), hasLength(4));
      final following = ops
          .whereType<PdfDrawText>()
          .where((op) => op.text == 'A')
          .toList();
      expect(following, hasLength(4));
      expect(following[1].x, closeTo(following[0].x, .001));
      expect(following[2].x, lessThan(following[1].x));
      expect(
        following[3].x - following[1].x,
        closeTo(sheet.cellA1('A4').fontSize, .001),
      );
      expect(
        diagnostics.missingCodePoints,
        isNot(contains(anyOf(0xfe0e, 0xfe0f))),
      );
      expect(_inflated(bytes).join(), contains('/ActualText <FEFF270dfe0f>'));
    },
    skip:
        !Platform.isMacOS ||
        !File('/System/Library/Fonts/Apple Color Emoji.ttc').existsSync(),
  );

  test(
    'worksheet PDF combines adjacent regional and joined flags',
    () {
      final diagnostics = OfficeFontDiagnostics();
      final sheet = SmlWorksheet(name: 'Print', sheetId: 1)
        ..pageSetup = SmlPageSetup()
        ..printArea = SmlRange.parse('A1')
        ..setColumnWidth(0, 100);
      sheet.cellA1('A1')
        ..value = '🇩🇪🇪🇺🏳️‍🌈A'
        ..fontSize = 10;
      final bytes = OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet]),
        fonts: OfficeFontSet(primary: font, diagnostics: diagnostics),
      );
      final images = PdfFile.open(
        bytes,
      ).displayList(0).ops.whereType<PdfDrawImage>();
      expect(images, hasLength(3));
      expect(diagnostics.missingCodePoints, isEmpty);
      final content = _inflated(bytes).join();
      expect(content, contains('/ActualText <FEFFd83cdde9d83cddea>'));
      expect(content, contains('/ActualText <FEFFd83cddead83cddfa>'));
      expect(content, contains('/ActualText <FEFFd83cdff3fe0f200dd83cdf08>'));
    },
    skip:
        !Platform.isMacOS ||
        !File('/System/Library/Fonts/Apple Color Emoji.ttc').existsSync(),
  );

  test(
    'minimum fitted worksheet snaps bitmap ink without moving text',
    () {
      final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="10"/><name val="Helvetica Neue"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0" applyAlignment="1">
    <alignment vertical="top"/>
  </xf></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
      final sheet = SmlWorksheet(name: 'Fit', sheetId: 1)
        ..pageSetup = (SmlPageSetup(
          marginTopIn: 356 / 72,
          marginBottomIn: 356 / 72,
          fitToPage: true,
        )..setExcelPaperSize(1))
        ..printArea = SmlRange.parse('A1:A5')
        ..setColumnWidth(0, 100);
      for (var row = 0; row < 5; row++) {
        sheet.setRowHeight(row, SmlWorksheet.rowHeightFromExcel(200));
      }
      sheet.cellA1('A1')
        ..fontSize = 10
        ..value = 'A🦆🇩🇪A';
      final rich = SharedStringTable.parse(
        '<sst xmlns="${OfficeNamespaces.x}"><si>'
        '<r><t>🦆WW</t></r><r><rPr><u/></rPr><t> Caption</t></r></si></sst>',
      );
      sheet.cellA1('A2')
        ..fontSize = 10
        ..value = '🦆WW Caption'
        ..sourceRichString = rich.richAt(0);
      final symbol = SharedStringTable.parse(
        '<sst xmlns="${OfficeNamespaces.x}"><si>'
        '<r><t>VV▶️</t></r><r><rPr><u/></rPr><t> Play</t></r></si></sst>',
      );
      sheet.cellA1('A3')
        ..fontSize = 10
        ..value = 'VV▶️ Play'
        ..sourceRichString = symbol.richAt(0);
      final bytes = OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
      );
      final marks = PdfFile.open(bytes).displayList(0).ops;
      final images = marks.whereType<PdfDrawImage>().toList();
      expect(images, hasLength(4));
      final letters = marks.whereType<PdfDrawText>().where(
        (op) => op.text == 'A',
      );
      final firstBitmapAnchor = letters.first.x + .7;
      expect(images.first.x, closeTo(firstBitmapAnchor.round(), .001));
      expect(images[1].x - images.first.x, closeTo(1, .001));
      expect(letters.last.x - firstBitmapAnchor, closeTo(2, .001));
      final richLetters = marks
          .whereType<PdfDrawText>()
          .where((op) => op.text == 'W')
          .toList();
      expect(richLetters, hasLength(2));
      expect(richLetters[1].x - richLetters[0].x, closeTo(.944, .001));
      final gridLetters = marks
          .whereType<PdfDrawText>()
          .where((op) => op.text == 'V')
          .toList();
      expect(gridLetters, hasLength(2));
      expect(gridLetters[1].x - gridLetters[0].x, closeTo(.7, .001));
      expect(_inflated(bytes).join(), contains('/ActualText <FEFF25b6fe0f>'));
      expect(_inflated(bytes).join(), contains('/ActualText <FEFFd83edd86>'));
      expect(
        _inflated(bytes).join(),
        contains('/ActualText <FEFFd83cdde9d83cddea>'),
      );
    },
    skip:
        !Platform.isMacOS ||
        !File('/System/Library/Fonts/Apple Color Emoji.ttc').existsSync(),
  );

  test('worksheet PDF keeps a separate underline run next to emoji', () {
    final sheet = SmlWorksheet(name: 'Print', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1')
      ..setColumnWidth(0, 160);
    final strings = SharedStringTable.parse(
      '<sst xmlns="${OfficeNamespaces.x}"><si>'
      '<r><t xml:space="preserve">✍️ </t></r>'
      '<r><rPr><u/></rPr><t>Link</t></r>'
      '</si></sst>',
    );
    sheet.cellA1('A1')
      ..value = strings[0]
      ..sourceRichString = strings.richAt(0);
    final workbook = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    final page = PdfFile.open(
      OfficePrint.workbook(workbook, font: font),
    ).displayList(0);
    final firstLinkGlyph = page.ops.whereType<PdfDrawText>().firstWhere(
      (mark) => mark.text == 'L',
    );
    final underline = page.ops.whereType<PdfStrokePath>().singleWhere(
      (path) =>
          path.points.length == 2 && path.points.first.y == path.points.last.y,
    );
    expect(underline.points.first.x, closeTo(firstLinkGlyph.x, .01));
    expect(underline.points.last.x, greaterThan(underline.points.first.x));
  });

  test('worksheet PDF aligns mixed text by its paragraph direction', () {
    final sheet = SmlWorksheet(name: 'Print', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1:A3')
      ..setColumnWidth(0, 250);
    sheet.cellA1('A1').value = 'Title ābc';
    sheet.cellA1('A2').value = 'Title العربية';
    sheet.cellA1('A3').value = 'العربية Title';
    final workbook = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    final page = PdfFile.open(
      OfficePrint.workbook(workbook, font: font),
    ).displayList(0);
    final titles =
        page.ops
            .whereType<PdfDrawText>()
            .where((mark) => mark.text.startsWith('T'))
            .toList()
          ..sort((a, b) => a.y.compareTo(b.y));
    expect(titles, hasLength(3));
    expect(titles[1].x, closeTo(titles[0].x, .01));
    expect(titles[2].x, greaterThan(titles[0].x + 50));
  });

  test('XLSX PDF links only visible cells with web targets', () {
    final sheet = SmlWorksheet(
      name: 'Links',
      sheetId: 1,
      pageSetup: SmlPageSetup(),
      printArea: SmlRange.parse('A1:A7'),
    );
    final targets = [
      'https://example.test/path?key=1#section',
      'javascript:alert(1)',
      'file:///private/document',
      'https:///missing-host',
      'https://name:secret@example.test/',
      'http://example.test/hidden',
      'http://example.test/second',
      'https://example.test/excluded',
    ];
    for (final (index, target) in targets.indexed) {
      sheet.cell(SmlCellRef(0, index))
        ..value = 'Link'
        ..hyperlink = target;
    }
    sheet.hiddenRows.add(5);
    sheet.cellA1('A6').value = 'HiddenRowContent';
    final source = SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet]));
    final book = SheetDeserializer().readBytes(source);
    final pdf = PdfFile.open(OfficePrint.workbook(book));
    expect(pdf.pageCount, 1);
    final links = pdf.annotsOn(0);
    expect(links.map((link) => link.uri), [targets[0], targets[6]]);
    expect(links.first.rect.x, links.last.rect.x);
    expect(links.first.rect.y, lessThan(links.last.rect.y));
    expect(links.first.rect.width, greaterThan(0));
    expect(
      pdf.displayList(0).runs.map((run) => run.text).join(),
      isNot(contains('HiddenRowContent')),
    );
    expect(links.first.rect.height, greaterThan(0));
  });

  test('filtered rows neither print their links nor create missing cells', () {
    final sheet = SmlWorksheet(name: 'Filtered', sheetId: 1)
      ..autoFilter = SmlAutoFilter(
        range: SmlRange.parse('A1:B3'),
        hiddenValues: {
          0: {''},
        },
      );
    sheet.cellA1('A1').value = 'Filter';
    sheet.cellA1('A2').value = 'Keep';
    sheet.cellA1('B2')
      ..value = 'VisibleText'
      ..hyperlink = 'https://example.test/visible';
    sheet.cellA1('B3')
      ..value = 'FilteredText'
      ..hyperlink = 'https://example.test/filtered';

    final pdf = PdfFile.open(
      OfficePrint.workbook(SmlWorkbook(sheets: [sheet])),
    );
    final text = pdf.displayList(0).runs.map((run) => run.text).join();
    expect(text, contains('VisibleText'));
    expect(text, isNot(contains('FilteredText')));
    expect(pdf.annotsOn(0).single.uri, 'https://example.test/visible');
    expect(sheet.cellOrNull(const SmlCellRef(0, 2)), isNull);
  });

  test('native 100 percent print starts inside a whole-point left margin', () {
    for (final (margin, textX) in [(0.75, 57.0), (0.52, 40.0)]) {
      final sheet = SmlWorksheet(
        name: 'Print',
        sheetId: 1,
        pageSetup: SmlPageSetup(marginLeftIn: margin),
      );
      sheet.cellA1('A1').value = 'Label';
      final saved = SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet]));
      final book = SheetDeserializer().readBytes(saved);
      final pdf = PdfFile.open(OfficePrint.workbook(book));
      final label = pdf
          .displayList(0)
          .runs
          .singleWhere((run) => run.text == 'Label');
      expect(label.x, closeTo(textX, 0.001));
    }
  });

  test(
    'XLSX print fits fixed number formats up to the native overflow boundary',
    () {
      final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="12"/><name val="Arial"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0" numFmtId="22" applyNumberFormat="1"/>
    <xf fontId="0" numFmtId="3" applyNumberFormat="1"/>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
      final sheet = SmlWorksheet(name: 'Dates', sheetId: 1)
        ..pageSetup = SmlPageSetup()
        ..setColumnWidth(0, 48)
        ..setColumnWidth(1, 180)
        ..setColumnWidth(2, 73 * 4 / 3)
        ..setColumnWidth(3, 74 * 4 / 3);
      for (final address in ['A1', 'B1']) {
        sheet.cellA1(address)
          ..fontSize = 12
          ..value = 45000.0625;
      }
      for (final address in ['C1', 'D1']) {
        sheet.cellA1(address)
          ..styleIndex = 1
          ..fontSize = 12
          ..value = 123456789;
      }
      final face = SfntFont.parse(
        File(
          '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
        ).readAsBytesSync(),
      );
      final book = SmlWorkbook(sheets: [sheet], styles: styles)
        ..formulaLocale = 'de_DE';
      final pdf = PdfFile.open(
        OfficePrint.workbook(
          book,
          fonts: OfficeFontSet(
            primary: face,
            faces: [OfficeFontFace(font: face, family: 'Arial')],
          ),
        ),
      );
      final text = pdf.displayList(0).plainText;
      expect(RegExp(r'#+').allMatches(text), hasLength(2), reason: text);
      expect(text, contains('15.03.23 01:30'));
      expect('123.456.789'.allMatches(text), hasLength(1), reason: text);
      expect(sheet.cellA1('A1').value, 45000.0625);
    },
  );

  test('XLSX paper code zero uses Letter and survives a save', () {
    final sheet = SmlWorksheet(name: 'Sheet', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 0)
      ..cellA1('A1').value = 'Page setup';
    final source = SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet]));
    final imported = SheetDeserializer().readBytes(source);

    expect(imported.firstSheet.pageSetup!.paperSize, 0);
    final pdf = PdfFile.open(OfficePrint.workbook(imported));
    expect((pdf.pageAt(0).width, pdf.pageAt(0).height), (612, 792));

    final saved = SheetSerializer().writeBytes(imported);
    final reopened = SheetDeserializer().readBytes(saved);
    expect(reopened.firstSheet.pageSetup!.paperSize, 0);
    expect(reopened.firstSheet.pageSetup!.paperWidthIn, 8.5);
    expect(reopened.firstSheet.pageSetup!.paperHeightIn, 11);
  });

  test('workbook print respects imported landscape paper and fit to page', () {
    final sheet = SmlWorksheet(
      name: 'Worksheet',
      sheetId: 1,
      pageSetup: SmlPageSetup(
        orientation: SmlPageOrientation.landscape,
        paperSize: 8,
        paperWidthIn: 11.69,
        paperHeightIn: 16.54,
        fitToPage: true,
      ),
    );
    sheet.cellA1('A1').value = 'Title';
    sheet.cellA1('Q45').value = 'End';
    final blank = SmlWorksheet(name: 'Blank', sheetId: 2);
    final book = SmlWorkbook(sheets: [sheet, blank]);

    final pdf = OfficePrint.workbook(book);

    expect(_ascii(pdf), contains('/MediaBox [0 0 1190.880 841.680]'));
    expect(_pageCount(pdf), 1);
    expect(_inflated(pdf).join(), contains('End'));
  });

  test(
    'imported workbook uses the first printed paper in each orientation',
    () {
      final blank = SmlWorksheet(name: 'Blank', sheetId: 1)
        ..pageSetup = SmlPageSetup(paperSize: 1);
      final a4 = SmlWorksheet(name: 'A4', sheetId: 2)
        ..pageSetup = SmlPageSetup(paperSize: 9)
        ..cellA1('A1').value = 'Portrait sheet';
      final letter = SmlWorksheet(name: 'Letter', sheetId: 3)
        ..pageSetup = SmlPageSetup(
          paperSize: 1,
          orientation: SmlPageOrientation.landscape,
        );
      letter.cellA1('A1')
        ..value = 'Landscape sheet'
        ..hyperlink = 'https://example.test/landscape';

      SmlWorkbook imported(List<SmlWorksheet> sheets) => SheetDeserializer()
          .readBytes(SheetSerializer().writeBytes(SmlWorkbook(sheets: sheets)));
      final book = imported([blank, a4, letter]);
      final combined = PdfFile.open(OfficePrint.workbook(book));
      final isolated = PdfFile.open(
        OfficePrint.workbook(
          book,
          settings: const OfficePrintSettings(pageFrom: 3),
        ),
      );
      expect(combined.pageCount, 2);
      expect(combined.pageAt(0).width, closeTo(210 * 72 / 25.4, .00005));
      expect(combined.pageAt(0).height, closeTo(297 * 72 / 25.4, .00005));
      expect(combined.pageAt(1).width, combined.pageAt(0).height);
      expect(combined.pageAt(1).height, combined.pageAt(0).width);
      expect(isolated.pageCount, 1);
      expect(isolated.pageAt(0).width, 792);
      expect(isolated.pageAt(0).height, 612);
      final paperDelta = combined.pageAt(1).height - isolated.pageAt(0).height;
      final combinedLabel = combined.displayList(1).runs.single;
      final isolatedLabel = isolated.displayList(0).runs.single;
      expect(combinedLabel.text, 'Landscape sheet');
      expect(combinedLabel.x, closeTo(isolatedLabel.x, 0.001));
      expect(combinedLabel.y, closeTo(isolatedLabel.y + paperDelta, 0.001));
      final combinedLink = combined.annotsOn(1).single.rect;
      final isolatedLink = isolated.annotsOn(0).single.rect;
      expect(combinedLink.x, closeTo(isolatedLink.x, 0.001));
      expect(combinedLink.y, closeTo(isolatedLink.y + paperDelta, 0.001));

      final reversed = PdfFile.open(
        OfficePrint.workbook(imported([letter, a4])),
      );
      expect(reversed.pageAt(0).width, 792);
      expect(reversed.pageAt(0).height, 612);
      expect(reversed.pageAt(1).width, 612);
      expect(reversed.pageAt(1).height, 792);
    },
  );

  test(
    'workbook print projects native columns using the supplied Normal face',
    () {
      final book = SheetDeserializer().readBytes(
        File(
          'test/fixtures/fidelity/sheet-normal-font-native.xlsx',
        ).readAsBytesSync(),
      );
      final sheet = book.firstSheet;
      sheet
        ..printArea = SmlRange.parse('A1:B1')
        ..pageSetup = SmlPageSetup(
          paperWidthIn: 2.5,
          marginLeftIn: 0,
          marginRightIn: 0,
        );
      sheet.importColumnWidth(0, 10);
      sheet.importColumnWidth(1, 10);
      final normal = SfntFont.parse(
        File(
          '../quds_office_editor/fonts/LiberationMono-Regular.ttf',
        ).readAsBytesSync(),
      );

      expect(_pageCount(OfficePrint.workbook(book)), 1);
      expect(_pageCount(OfficePrint.workbook(book, font: normal)), 2);
      expect(book.columnMetrics, isNull);
      expect(sheet.columnWidth(0), 70);
      expect(sheet.exportColumnWidth(0), 10);

      sheet.setColumnWidth(1, 40);
      expect(_pageCount(OfficePrint.workbook(book, font: normal)), 1);
      expect(sheet.columnWidth(1), 40);
    },
  );

  test('an oversized print column does not widen later pages', () {
    final sheet = SmlWorksheet(name: 'Bands', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..printArea = SmlRange.parse('A1:C1')
      ..setColumnWidth(0, 800)
      ..setColumnWidth(1, 360)
      ..setColumnWidth(2, 360);
    for (final (col, label) in ['Wide', 'Second', 'Third'].indexed) {
      sheet.cell(SmlCellRef(col, 0)).value = label;
    }
    final pdf = PdfFile.open(
      OfficePrint.workbook(SmlWorkbook(sheets: [sheet])),
    );
    expect(pdf.pageCount, 3);
    for (final (page, label) in ['Wide', 'Second', 'Third'].indexed) {
      expect(
        pdf.displayList(page).runs.map((run) => run.text),
        contains(label),
      );
    }
  });

  test('centered Calibri prints horizontal continuations', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0" applyAlignment="1">
    <alignment horizontal="center" vertical="center"/>
  </xf></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Bands', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
      ..setColumnWidth(0, 960);
    sheet.cellA1('A1')
      ..horizontalAlign = SmlHAlign.center
      ..value = '${'W' * 100}END';
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        font: font,
      ),
    );
    expect(pdf.pageCount, 2);
    expect(pdf.displayList(1).plainText, contains('END'));

    sheet
      ..setColumnWidth(1, 200)
      ..cellA1('A1').value = 'First column';
    sheet.cellA1('B1')
      ..horizontalAlign = SmlHAlign.center
      ..value = '${'W' * 110}END';
    final ordinary = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        font: font,
      ),
    );
    expect(ordinary.pageCount, greaterThan(2));
    expect(
      ordinary.displayList(ordinary.pageCount - 1).plainText,
      contains('END'),
    );
  });

  test('cached centered Calibri rows refit soft wraps for print', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0" xfId="0"/>
    <xf fontId="0" xfId="0" applyAlignment="1">
      <alignment horizontal="center" vertical="center" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Rows', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
      ..setColumnWidth(0, 140)
      ..importRowHeight(
        0,
        SmlWorksheet.rowHeightFromExcel(45),
        automatic: true,
      );
    sheet.row(0).nativeBaselineDescentPx = .25;
    sheet.cellA1('A1')
      ..styleIndex = 1
      ..horizontalAlign = SmlHAlign.center
      ..wrapText = true
      ..value = 'print the first line and then the second';
    sheet.cellA1('A2').value = 'After';
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        font: font,
      ),
    );
    final label = pdf.displayList(0).runs.singleWhere((r) => r.text == 'After');
    expect(label.y, closeTo(100.693, .02));

    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final metrics = FontMetrics(font: face, fontSizePoints: 11);
    const word = 'ABCDEFG';
    final wordWidth = word.runes
        .map((cp) => metrics.characterWidth(cp).round())
        .reduce((a, b) => a + b);
    final digitWidth = metrics.characterWidth(0x30).round();
    sheet
      ..hasImportedWorksheetView = true
      ..importDefaultColumnWidth(baseCharacters: 10)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(14.95)
      ..importColumnWidth(0, (wordWidth + 4) / digitWidth)
      ..importRowHeight(
        0,
        SmlWorksheet.rowHeightFromExcel(44.8),
        automatic: true,
      );
    sheet.row(0).nativeBaselineDescentPx = null;
    sheet.cellA1('A1').value = ' First $word';
    final narrow = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        fonts: OfficeFontSet(
          faces: [OfficeFontFace(font: face, family: 'Calibri')],
        ),
      ),
    );
    final baselines = narrow.displayList(0).runs.map((run) => run.y).toSet();
    expect(baselines, hasLength(4));
  });

  test('inferred print projects short centered Calibri header rows', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="12"/><name val="Calibri"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0" xfId="0"/>
    <xf fontId="1" xfId="0" applyAlignment="1">
      <alignment horizontal="center" vertical="center" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Headers', sheetId: 1)
      ..pageSetup = (SmlPageSetup(paperSize: 9)
        ..importedWithoutPageSetup = true)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
      ..setColumnWidth(0, 180);
    sheet.row(0).nativeBaselineDescentPx = .25;
    sheet.cellA1('A1')
      ..styleIndex = 1
      ..fontSize = 12
      ..horizontalAlign = SmlHAlign.center
      ..wrapText = true
      ..value = 'Header';
    sheet.cellA1('A2').value = 'Body';
    final book = SmlWorkbook(sheets: [sheet], styles: styles);
    double bodyBaseline(double height) {
      sheet.importRowHeight(
        0,
        SmlWorksheet.rowHeightFromExcel(height),
        automatic: true,
      );
      final pdf = PdfFile.open(OfficePrint.workbook(book, font: font));
      return pdf.displayList(0).runs.singleWhere((r) => r.text == 'Body').y;
    }

    expect(bodyBaseline(15.75), closeTo(bodyBaseline(15.6), .001));
  });

  test('XLSX print uses the Normal digit rounded in points', () {
    final source = OpcPackage.openBytes(
      File(
        'test/fixtures/fidelity/sheet-normal-font-native.xlsx',
      ).readAsBytesSync(),
    );
    final styles = source.getPart('/xl/styles.xml')!;
    styles.writeText(
      styles.readText().replaceFirst(
        '<sz val="24"/><name val="Liberation Mono"/>',
        '<sz val="10"/><name val="Liberation Sans"/>',
      ),
    );
    final book = SheetDeserializer().read(source);
    final sheet = book.firstSheet;
    sheet
      ..printArea = SmlRange.parse('A1:B1')
      ..pageSetup = SmlPageSetup(
        paperWidthIn: 3.2,
        marginLeftIn: 0,
        marginRightIn: 0,
      );
    sheet.importColumnWidth(0, 20);
    sheet.importColumnWidth(1, 20);
    final normal = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );

    // At 72 dpi the digit rounds to 6 pt and the two columns need 240 pt.
    // Rounding first at 96 dpi would incorrectly fit them on this 230.4 pt page.
    expect(_pageCount(OfficePrint.workbook(book, font: normal)), 2);
    expect(sheet.columnWidth(0), 140);
    sheet.setColumnWidth(1, 100);
    expect(_pageCount(OfficePrint.workbook(book, font: normal)), 1);
  });

  test('missing Fira Sans or Carlito retains 11 pt Normal print columns', () {
    SmlWorkbook bookWithNormal(String family) {
      final source = OpcPackage.openBytes(
        File(
          'test/fixtures/fidelity/sheet-normal-font-native.xlsx',
        ).readAsBytesSync(),
      );
      final styles = source.getPart('/xl/styles.xml')!;
      styles.writeText(
        styles.readText().replaceFirst(
          '<sz val="24"/><name val="Liberation Mono"/>',
          '<sz val="11"/><name val="$family"/>',
        ),
      );
      final book = SheetDeserializer().read(source);
      book.firstSheet
        ..pageSetup = SmlPageSetup(paperSize: 9)
        ..printArea = SmlRange.parse('A1:B1')
        ..importColumnWidth(0, 37.9140625)
        ..importColumnWidth(1, 48.58203125);
      return book;
    }

    final book = bookWithNormal('Fira Sans');
    final sheet = book.firstSheet;
    final viewerWidth = sheet.columnWidth(0);
    expect(_pageCount(OfficePrint.workbook(book)), 2);
    expect(_pageCount(OfficePrint.workbook(bookWithNormal('Carlito'))), 2);
    expect(_pageCount(OfficePrint.workbook(bookWithNormal('Unavailable'))), 1);
    expect(sheet.columnWidth(0), viewerWidth);
    expect(sheet.exportColumnWidth(0), 37.9140625);
    expect(book.columnMetrics, isNull);

    final substitute = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationMono-Regular.ttf',
      ).readAsBytesSync(),
    );
    final widePage = const PdfSheetPrintOptions(
      useWorksheetPageSetup: true,
      paperOverride: (width: 660, height: 842),
    );
    expect(_pageCount(OfficePrint.workbook(book, options: widePage)), 1);
    expect(
      _pageCount(
        OfficePrint.workbook(
          book,
          options: widePage,
          fonts: OfficeFontSet(
            faces: [OfficeFontFace(font: substitute, family: 'Fira Sans')],
          ),
        ),
      ),
      2,
    );
    sheet.setColumnWidth(1, 300);
    expect(_pageCount(OfficePrint.workbook(book)), 1);
  });

  test('Arial 11 print columns round half points down', () {
    final source = OpcPackage.openBytes(
      File(
        'test/fixtures/fidelity/sheet-normal-font-native.xlsx',
      ).readAsBytesSync(),
    );
    final styles = source.getPart('/xl/styles.xml')!;
    styles.writeText(
      styles.readText().replaceFirst(
        '<sz val="24"/><name val="Liberation Mono"/>',
        '<sz val="11"/><name val="Arial"/>',
      ),
    );
    final book = SheetDeserializer().read(source);
    final sheet = book.firstSheet;
    sheet
      ..pageSetup = SmlPageSetup(paperWidthIn: 10)
      ..printArea = SmlRange.parse('A1:D1');
    const labels = ['A', 'B', 'C', 'D'];
    for (final (column, label) in labels.indexed) {
      sheet.cell(SmlCellRef(column, 0)).value = label;
    }
    sheet.importColumnWidth(0, 5.75);
    sheet.importColumnWidth(1, 33.125);
    sheet.importColumnWidth(2, 35.25);
    final normal = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final fonts = OfficeFontSet(
      faces: [OfficeFontFace(font: normal, family: 'Arial')],
    );
    final pdf = PdfFile.open(OfficePrint.workbook(book, fonts: fonts));
    final origins = {
      for (final run
          in pdf.displayList(0).runs.where((run) => labels.contains(run.text)))
        run.text: run.x,
    };
    expect(origins['B']! - origins['A']!, closeTo(34, 0.01));
    expect(origins['C']! - origins['B']!, closeTo(199, 0.01));
    expect(origins['D']! - origins['C']!, closeTo(211, 0.01));
  });

  test('XLSX manual page breaks survive saving and guide print pagination', () {
    final sheet = SmlWorksheet(
      name: 'Breaks',
      sheetId: 1,
      pageSetup: SmlPageSetup(),
      printArea: SmlRange.parse('B2:E6'),
    );
    sheet
      ..cellA1('B2').value = 'TopLeft'
      ..cellA1('E2').value = 'TopRight'
      ..cellA1('B6').value = 'BottomLeft'
      ..cellA1('E6').value = 'BottomRight';
    sheet.setColumnWidth(4, 100);
    final book = SmlWorkbook(sheets: [sheet]);
    final package = OpcPackage.openBytes(SheetSerializer().writeBytes(book));
    final part = package.getPart('/xl/worksheets/sheet1.xml')!;
    part.writeText(
      part.readText().replaceFirst('</worksheet>', '''
<rowBreaks count="3" manualBreakCount="2">
  <brk id="1" max="4" man="1"/>
  <brk id="4" max="4" man="true"/>
  <brk id="5" max="4"/>
</rowBreaks>
<colBreaks count="1" manualBreakCount="1">
  <brk id="3" min="1" max="5" man="1"/>
</colBreaks></worksheet>'''),
    );
    final imported = SheetDeserializer().readBytes(package.save());
    final reopened = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(imported),
    );

    final pdf = PdfFile.open(OfficePrint.workbook(reopened));
    expect(pdf.pageCount, 4);
    for (final (index, label) in [
      'TopLeft',
      'BottomLeft',
      'TopRight',
      'BottomRight',
    ].indexed) {
      expect(pdf.displayList(index).runs.map((run) => run.text), [label]);
    }
    final fit = OfficePrint.workbook(
      reopened,
      options: const PdfSheetPrintOptions(
        useWorksheetPageSetup: true,
        fitOverride: true,
      ),
    );
    expect(_pageCount(fit), 1);

    final setup = reopened.firstSheet.pageSetup!
      ..fitToPage = true
      ..fitToWidth = 1
      ..fitToHeight = 0;
    final widthFit = PdfFile.open(OfficePrint.workbook(reopened));
    expect(widthFit.pageCount, 2);
    expect(
      widthFit.displayList(0).runs.map((run) => run.text),
      unorderedEquals(['TopLeft', 'TopRight']),
    );
    expect(
      widthFit.displayList(1).runs.map((run) => run.text),
      unorderedEquals(['BottomLeft', 'BottomRight']),
    );

    setup
      ..fitToWidth = 0
      ..fitToHeight = 1;
    final heightFit = PdfFile.open(OfficePrint.workbook(reopened));
    expect(heightFit.pageCount, 2);
    expect(
      heightFit.displayList(0).runs.map((run) => run.text),
      unorderedEquals(['TopLeft', 'BottomLeft']),
    );
    expect(
      heightFit.displayList(1).runs.map((run) => run.text),
      unorderedEquals(['TopRight', 'BottomRight']),
    );
  });

  test('merged PDF labels emit only visible text on horizontal pages', () {
    final sheet = SmlWorksheet(
      name: 'Merged',
      sheetId: 1,
      pageSetup: SmlPageSetup(
        paperWidthIn: 1.5,
        marginLeftIn: 10 / 72,
        marginRightIn: 10 / 72,
      ),
    );
    sheet
      ..setColumnWidth(0, 100)
      ..setColumnWidth(1, 100)
      ..setRowHeight(0, 64)
      ..mergeAndCenter(SmlRange.parse('A1:B1'));
    final cell = sheet.cellA1('A1')..horizontalAlign = SmlHAlign.left;
    final book = SmlWorkbook(sheets: [sheet]);
    final clip = RegExp(r'10(?:\.0+)? [\d.]+ 75(?:\.0+)? [\d.]+ re\s+W n');

    for (final label in [
      'Merged label across pages',
      'Merged label across pages\nSecond line',
    ]) {
      cell.value = label;
      final bytes = OfficePrint.workbook(book);
      expect(_inflated(bytes).where(clip.hasMatch), hasLength(2));
      final pdf = PdfFile.open(bytes);
      expect(pdf.pageCount, 2);
      String page(int index) =>
          pdf.displayList(index).runs.map((run) => run.text).join();
      expect(page(0), contains('Merged'));
      expect(page(0), isNot(contains('pages')));
      expect(page(1), contains('pages'));
      expect(page(1), isNot(contains('Merged')));
      if (label.contains('\n')) {
        expect(page(0), contains('Second line'));
        expect(page(1), isNot(contains('Second')));
      }
    }
  });

  test(
    'Times fallback headings keep whole-point advances across print bands',
    () {
      final face = SfntFont.parse(
        File(
          '../quds_office_editor/fonts/LiberationSerif-Regular.ttf',
        ).readAsBytesSync(),
      );
      final fonts = OfficeFontSet(
        faces: [OfficeFontFace(font: face, family: 'Times New Roman')],
      );
      final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="22"/><name val="San source pro"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="1" applyFont="1" applyAlignment="1">
      <alignment horizontal="left" vertical="top"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
      final sheet = SmlWorksheet(name: 'Spill', sheetId: 1)
        ..pageSetup = SmlPageSetup(paperSize: 9)
        ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
        ..importedDefaultRowHeightIsCustom = true
        ..importDefaultColumnWidth(baseCharacters: 10, excelWidth: 14.42578125)
        ..setColumnWidth(0, 340)
        ..setColumnWidth(1, 340)
        ..setRowHeight(0, 32);
      sheet.cellA1('A1')
        ..value = '${List.filled(19, 'J').join(' ')} Ending'
        ..styleIndex = 1
        ..fontSize = 22
        ..horizontalAlign = SmlHAlign.left;
      sheet.cellA1('B2').value = 'Next band';
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      );
      final pdf = PdfFile.open(OfficePrint.workbook(book, fonts: fonts));
      expect(pdf.pageCount, 2);
      for (var page = 0; page < 2; page++) {
        final ops = pdf.displayList(page).ops;
        final marks = ops
            .whereType<PdfDrawText>()
            .where((glyph) => glyph.text == 'J')
            .toList();
        expect(marks.length, greaterThan(1));
        expect(marks[1].x - marks[0].x, closeTo(15, .001));
        final clips = ops.whereType<PdfClipPath>().take(2).toList();
        expect(clips, hasLength(2));
        final baseline = marks.first.y + marks.first.size;
        for (final clip in clips) {
          expect(clip.points.any((point) => point.y >= baseline + 4), isTrue);
        }
      }
      expect(pdf.displayList(1).plainText, contains('End'));
    },
  );

  test('centered Aptos text can create an inferred print continuation', () {
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="12"/><name val="Aptos Narrow"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0"/>
    <xf fontId="0" applyAlignment="1"><alignment horizontal="center"/></xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>""");
    final sheet = SmlWorksheet(name: 'Spill', sheetId: 1)
      ..pageSetup = SmlPageSetup(
        paperSize: 9,
        orientation: SmlPageOrientation.portrait,
        marginLeftIn: .7,
        marginRightIn: .7,
      )
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(16);
    for (var col = 0; col <= 6; col++) {
      sheet.setColumnWidth(col, (col == 5 ? 105 : 65) * 4 / 3);
    }
    sheet.cellA1('A2').value = 'First';
    sheet.cellA1('F2').value = 'Last';
    final label = sheet.cellA1('D1')
      ..styleIndex = 1
      ..horizontalAlign = SmlHAlign.center
      ..fontSize = 12;
    final fonts = OfficeFontSet(
      primary: face,
      faces: [OfficeFontFace(font: face, family: 'Aptos Narrow')],
    );
    PdfFile render() => PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        fonts: fonts,
      ),
    );

    label.value = 'Short title';
    expect(render().pageCount, 1);

    // All stored cells fit on the first A4 band. The last glyph extends
    // beyond it into an otherwise empty column.
    label.value = List.filled(37, 'W').join();
    final continued = render();
    expect(continued.pageCount, 2);

    sheet.printArea = SmlRange.parse('A1:F2');
    expect(render().pageCount, 1);
  });

  test('native centered labels keep their center across print bands', () {
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="10"/><name val="Arial"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0"/>
    <xf fontId="0" applyAlignment="1"><alignment horizontal="center"/></xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Spill', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..setColumnWidth(0, 100 * 4 / 3)
      ..setColumnWidth(1, 40 * 4 / 3)
      ..setColumnWidth(2, 100 * 4 / 3)
      ..cellA1('A1').fillRgb = 'FFFFFF'
      ..cellA1('A2').value = 'Left band'
      ..cellA1('C1').fillRgb = 'FFFFFF'
      ..cellA1('C2').value = 'Right band';
    const label = 'LEFT MMMM MID MMMM RIGHT';
    sheet.cellA1('B1')
      ..value = label
      ..styleIndex = 1
      ..horizontalAlign = SmlHAlign.center
      ..fontSize = 10;
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final fonts = OfficeFontSet(
      primary: face,
      faces: [OfficeFontFace(font: face, family: 'Arial')],
    );
    PdfFile render() => PdfFile.open(
      OfficePrint.workbook(
        book,
        fonts: fonts,
        options: const PdfSheetPrintOptions(
          useWorksheetPageSetup: true,
          paperOverride: (width: 140, height: 300),
          marginOverride: 10,
        ),
      ),
    );
    final pdf = render();
    final pages = List.generate(pdf.pageCount, pdf.displayList);
    expect(
      pdf.pageCount,
      3,
      reason: [
        for (final page in pages)
          [for (final run in page.runs) (run.text, run.x, run.y)],
      ].toString(),
    );
    final y = pages[1].runs.singleWhere((run) => run.text.contains('MID')).y;
    final fragments = [
      for (final page in pages)
        [
          for (final run in page.runs)
            if ((run.y - y).abs() < .01) run,
        ],
    ];
    expect(fragments.map((runs) => runs.map((run) => run.text).join()), [
      contains('LEFT'),
      contains('MID'),
      contains('RIGHT'),
    ]);
    double columnWidth(int col) =>
        (book.firstSheet.unchangedNativeColumnWidth(col)! * 6).roundToDouble();
    int advance(String text) => text.runes.fold(
      0,
      (width, cp) =>
          width +
          (face.advanceWidth(face.glyphIdFor(cp)) * 10 / face.unitsPerEm)
              .round(),
    );
    final startOfLabel =
        10 + columnWidth(0) + (columnWidth(1) - advance(label)) / 2;
    var bandOffset = 0.0;
    for (final (column, page) in pages.indexed) {
      final fragment = fragments[column].first;
      final index = label.indexOf(fragment.text);
      expect(index, isNonNegative);
      expect(
        fragment.x + bandOffset,
        closeTo(startOfLabel + advance(label.substring(0, index)), .01),
      );
      final clip = page.ops.whereType<PdfClipPath>().first;
      expect(clip.points[0].x, closeTo(10, .01));
      expect(clip.points[1].x, closeTo(10 + columnWidth(column), .01));
      bandOffset += columnWidth(column);
    }

    book.firstSheet.cellA1('C2').value = null;
    final withContinuation = render();
    expect(withContinuation.pageCount, 3);
    expect(withContinuation.displayList(2).plainText, contains('RIGHT'));

    book.firstSheet.cellA1('C2').value = 'Right band';
    book.firstSheet.cellA1('A1').fillRgb = 'FFFF00';
    book.firstSheet.cellA1('C1').value = 'Occupied';
    final obstructed = render();
    expect(obstructed.pageCount, 3);
    expect(obstructed.displayList(0).plainText, isNot(contains('LEFT')));
    expect(obstructed.displayList(2).plainText, contains('Occupied'));
    expect(obstructed.displayList(2).plainText, isNot(contains('RIGHT')));
  });

  test('centered split merges use font-space advances when painting', () {
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final sheet = SmlWorksheet(
      name: 'Merged',
      sheetId: 1,
      pageSetup: SmlPageSetup(),
    )..setRowHeight(0, 64);
    sheet
      ..setColumnWidth(0, 100)
      ..setColumnWidth(1, 100)
      ..mergeAndCenter(SmlRange.parse('A1:B1'));
    sheet.cellA1('A1')
      ..value = 'eeeeeeeeeeee'
      ..fontSize = 12
      ..wrapText = true;
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        book,
        font: face,
        options: const PdfSheetPrintOptions(
          useWorksheetPageSetup: true,
          paperOverride: (width: 108, height: 200),
          marginOverride: 10,
        ),
      ),
    );
    expect(pdf.pageCount, 2);

    final content = pdf.store.streamBytes(pdf.pageDict(0)['Contents'])!;
    final positions = RegExp(r'1 0 0 -1 ([-.0-9]+) [-.0-9]+ Tm')
        .allMatches(String.fromCharCodes(content))
        .map((match) => double.parse(match.group(1)!))
        .toList();
    expect(positions.length, greaterThan(2));
    expect(positions.first, positions.first.floorToDouble());
    // A 7-point advance at 12 points occupies 583 thousandths of an em.
    expect(positions[1] - positions[0], closeTo(6.996, 0.001));
  });

  test(
    'a vertical merge keeps its centered label on the continuation page',
    () {
      final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <cellXfs count="1">
    <xf applyAlignment="1"><alignment vertical="center"/></xf>
  </cellXfs>
</styleSheet>""");
      final sheet =
          SmlWorksheet(name: 'Merge', sheetId: 1, pageSetup: SmlPageSetup())
            ..setColumnWidth(0, 80)
            ..importManualPageBreak(1, rows: true)
            ..mergeAndCenter(SmlRange.parse('A1:A3'));
      for (var row = 0; row < 3; row++) {
        sheet.setRowHeight(row, SmlWorksheet.rowHeightFromExcel(20));
      }
      sheet.cellA1('A1')
        ..styleIndex = 0
        ..value = 'Talk';
      final pdf = PdfFile.open(
        OfficePrint.workbook(
          SmlWorkbook(sheets: [sheet], styles: styles),
          options: const PdfSheetPrintOptions(
            useWorksheetPageSetup: true,
            paperOverride: (width: 90, height: 100),
            marginOverride: 10,
          ),
        ),
      );
      expect(pdf.pageCount, 2);
      final firstContent = pdf.store.streamBytes(pdf.pageDict(0)['Contents'])!;
      expect(
        String.fromCharCodes(firstContent),
        contains('10 10 60 20 re\nW n'),
      );
      final continuation = pdf.displayList(1);
      expect(continuation.plainText, contains('Talk'));
      expect(continuation.runs.first.y, inExclusiveRange(10, 50));
    },
  );

  test('short centered Calibri labels use a whole-point print baseline', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf xfId="0" fontId="0" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Labels', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9, marginTopIn: 20 / 25.4)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
      ..setColumnWidth(0, 170);
    sheet.cellA1('A1')
      ..horizontalAlign = SmlHAlign.center
      ..value = 'Centered label';
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        font: font,
      ),
    );
    final stream = pdf.store.streamBytes(pdf.pageDict(0)['Contents'])!;
    expect(
      String.fromCharCodes(stream),
      matches(RegExp(r'1 0 0 -1 [0-9.]+ 67(?:\.0+)? Tm')),
    );
  });

  test('centered Calibri continuation text clips at the print origin', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf xfId="0" fontId="0" applyAlignment="1"><alignment vertical="center"/></xf></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Merge', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9, marginTopIn: 20 / 25.4)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
      ..setColumnWidth(0, 80)
      ..importManualPageBreak(1, rows: true)
      ..mergeAndCenter(SmlRange.parse('A1:A3'));
    for (var row = 0; row < 3; row++) {
      sheet.setRowHeight(row, SmlWorksheet.rowHeightFromExcel(20));
    }
    sheet.cellA1('A1').value = 'Talk';
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        font: font,
      ),
    );
    expect(pdf.pageCount, 2);
    final stream = pdf.store.streamBytes(pdf.pageDict(1)['Contents'])!;
    expect(
      String.fromCharCodes(stream),
      matches(
        RegExp(r'^[-.0-9]+ 57 [-.0-9]+ [-.0-9]+ re\nW n$', multiLine: true),
      ),
    );
    final label = pdf.displayList(1).runs.single;
    expect(label.text, 'Talk');
    // The bundled Liberation Sans defines the centered baseline.
    expect(label.y, closeTo(58.326, .02));
  });

  test('native small Arial rich labels keep narrow nonbreaking spaces', () {
    final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="8"/><name val="Arial"/></font></fonts>
  <cellXfs count="1"><xf fontId="0" applyAlignment="1">
    <alignment vertical="center"/>
  </xf></cellXfs>
</styleSheet>""");
    final strings = SharedStringTable.parse("""
<sst xmlns="${OfficeNamespaces.x}"><si>
  <r><t>W</t></r><r><t xml:space="preserve">&#8239;</t></r><r><t>i</t></r>
</si></sst>""");
    final sheet = SmlWorksheet(
      name: 'Labels',
      sheetId: 1,
      pageSetup: SmlPageSetup(),
    )..setColumnWidth(0, 100);
    sheet.cellA1('A1')
      ..value = strings[0]
      ..sourceRichString = strings.richAt(0)
      ..fontSize = 8;
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        book,
        font: face,
        options: const PdfSheetPrintOptions(
          useWorksheetPageSetup: true,
          marginOverride: 10,
        ),
      ),
    );
    expect(pdf.displayList(0).plainText, 'W\u202fi');
    final content = pdf.store.streamBytes(pdf.pageDict(0)['Contents'])!;
    expect(String.fromCharCodes(content), contains('1 0 0 -1 11 '));
  });

  test('wrapped Calibri print text keeps rich styles around a right arrow', () {
    final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellXfs count="1"><xf fontId="0" applyAlignment="1">
    <alignment wrapText="1" vertical="center"/>
  </xf></cellXfs>
</styleSheet>""");
    final strings = SharedStringTable.parse("""
<sst xmlns="${OfficeNamespaces.x}"><si>
  <r><t>From</t></r>
  <r><rPr><rFont val="Calibri"/><sz val="11"/><color rgb="FFFF0000"/></rPr>
    <t xml:space="preserve"> → </t></r>
  <r><t>To</t></r>
</si></sst>""");
    final sheet = SmlWorksheet(name: 'Wrap', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..setColumnWidth(0, 100);
    sheet.cellA1('A1')
      ..value = strings[0]
      ..sourceRichString = strings.richAt(0)
      ..fontSize = 11
      ..wrapText = true;
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SheetDeserializer().readBytes(
          SheetSerializer().writeBytes(
            SmlWorkbook(sheets: [sheet], styles: styles),
          ),
        ),
        fonts: OfficeFontSet(
          primary: face,
          faces: [OfficeFontFace(font: face, family: 'Calibri')],
        ),
      ),
    );
    final marks = pdf.displayList(0).ops.whereType<PdfDrawText>();
    expect(marks.singleWhere((mark) => mark.text == '→').color, 0xFFFF0000);
    expect(marks.singleWhere((mark) => mark.text == 'T').color, 0xFF222222);
  });

  test('worksheet print leaves control characters unpainted', () {
    const label = 'A\u0082B';
    final sheet = SmlWorksheet(name: 'Controls', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..setColumnWidth(0, 100);
    sheet.cellA1('A1').value = label;
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    expect(book.sheets.single.cellA1('A1').value, label);
    final pdf = PdfFile.open(OfficePrint.workbook(book, font: font));
    final display = pdf.displayList(0);
    expect(display.plainText, label);
    expect(display.ops.whereType<PdfStrokePath>(), isEmpty);
  });

  test('native print centers typed errors in General alignment', () {
    final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>""");
    final sheet = SmlWorksheet(name: 'Errors', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1:A3')
      ..setColumnWidth(0, 160);
    final book = SmlWorkbook(sheets: [sheet], styles: styles);
    sheet.cellA1('A1').value = '#N/A';
    FormulaEvaluator.applyInput(book, sheet, sheet.cellA1('A2'), '=NA()');
    final right = sheet.cellA1('A3')..horizontalAlign = SmlHAlign.right;
    FormulaEvaluator.applyInput(book, sheet, right, '=NA()');
    final page = PdfFile.open(OfficePrint.workbook(book)).displayList(0);
    final origins = page.ops
        .whereType<PdfDrawText>()
        .where((mark) => mark.text.startsWith('#'))
        .map((mark) => mark.x)
        .toList();
    expect(origins, hasLength(3));
    expect(origins[1], greaterThan(origins[0]));
    expect(origins[1], lessThan(origins[2]));
    expect(origins[1], closeTo((origins[0] + origins[2]) / 2, 1));
  });

  test('workbook print respects the authored order of page bands', () {
    final setup = SmlPageSetup(paperWidthIn: 3, paperHeightIn: 3);
    final sheet = SmlWorksheet(
      name: 'Page order',
      sheetId: 1,
      pageSetup: setup,
    );
    sheet.columnWidths
      ..[0] = 110
      ..[1] = 110;
    sheet.rowHeights
      ..[0] = 110
      ..[1] = 110;
    sheet.cellA1('A1').value = 'TopLeft';
    sheet.cellA1('B1').value = 'TopRight';
    sheet.cellA1('A2').value = 'BottomLeft';
    sheet.cellA1('B2').value = 'BottomRight';
    final book = SmlWorkbook(sheets: [sheet]);

    List<String> labelsInPageOrder() {
      final bytes = OfficePrint.workbook(book);
      expect(_pageCount(bytes), 4);
      return RegExp(r'TopLeft|TopRight|BottomLeft|BottomRight')
          .allMatches(_inflated(bytes).join())
          .map((match) => match.group(0)!)
          .toList();
    }

    expect(labelsInPageOrder(), [
      'TopLeft',
      'BottomLeft',
      'TopRight',
      'BottomRight',
    ]);
    setup.printAcrossThenDown = true;
    expect(labelsInPageOrder(), [
      'TopLeft',
      'TopRight',
      'BottomLeft',
      'BottomRight',
    ]);
  });

  test('PowerPoint PDF emits one page per slide including rotation', () {
    final PmlPresentation deck = PmlPresentation(
      slides: <PmlSlide>[
        PmlSlide(
          id: 256,
          shapes: <PmlShape>[
            PmlShape(
              id: 2,
              name: 'Title',
              text: 'مرحبا Office',
              fillColor: '2B579A',
              transform: const PmlTransform(
                x: 200000,
                y: 200000,
                cx: 4000000,
                cy: 800000,
                rot: 30 * 60000,
              ),
            ),
            PmlShape(
              id: 3,
              name: 'Chart',
              visual: OfficeVisual(
                kind: OfficeVisualKind.chartPie,
                title: 'Share',
                points: OfficeVisual.sampleSeries(),
              ),
              transform: const PmlTransform(
                x: 800000,
                y: 1600000,
                cx: 5000000,
                cy: 2800000,
              ),
            ),
          ],
          notes: 'Speaker notes for slide one',
        ),
        PmlSlide(
          id: 257,
          shapes: <PmlShape>[
            PmlShape(
              id: 4,
              name: 'Oval',
              preset: PmlShapePreset.ellipse,
              text: 'Round',
              fillColor: '217346',
            ),
          ],
        ),
      ],
    );

    final Uint8List slides = OfficePdfExport.presentation(
      deck,
      font: font,
      title: 'Deck PDF',
    );
    expect(_header(slides), '%PDF-1.7');
    expect(_pageCount(slides), 2);
    final String slideStream = _inflated(slides).join();
    expect(slideStream, contains('cm'));
    expect(slideStream, contains('0 -1'));
    if (font != null) {
      for (final Match m in RegExp(
        r'\[<([0-9a-fA-F]+)>\] TJ',
      ).allMatches(slideStream)) {
        expect(
          int.parse(m.group(1)!, radix: 16),
          lessThan(512),
          reason: 'PDF must address the subset font, not source glyph ids',
        );
      }
    }

    final Uint8List notes = OfficePdfExport.presentation(
      deck,
      mode: PdfSlideExportMode.notesPages,
    );
    expect(_pageCount(notes), 2);
    expect(_ascii(notes), contains('595.28'));
    if (font == null) {
      expect(_inflated(notes).join(), contains('Speaker notes'));
    }

    final Uint8List paired = OfficePdfExport.presentation(
      deck,
      slidesPerPage: 2,
    );
    expect(_pageCount(paired), 1);
    expect(_ascii(paired), contains('595.28'));
  });

  test(
    'PPT PDF uses changed master paper and preserves explicit slide fills',
    () {
      final PmlPresentation deck = PmlPresentation(
        slides: <PmlSlide>[
          PmlSlide(id: 256),
          PmlSlide(id: 257, background: '0000FF'),
          PmlSlide(id: 258)
            ..setInheritedBackground('00FFFF', masterBackground: 'FF0000'),
        ],
      );
      for (final int perPage in <int>[1, 2]) {
        deck.master.background = 'FF0000';
        final String red = _inflated(
          OfficePdfExport.presentation(deck, slidesPerPage: perPage),
        ).join();
        expect(red, contains('1 0 0 rg'));
        expect(red, contains('0 0 1 rg'));
        expect(red, contains('0 1 1 rg'));
        deck.master.background = '00FF00';
        final String green = _inflated(
          OfficePdfExport.presentation(deck, slidesPerPage: perPage),
        ).join();
        expect(green, contains('0 1 0 rg'));
        expect(green, contains('0 0 1 rg'));
        expect(green, isNot(contains('1 0 0 rg')));
        expect(green, isNot(contains('0 1 1 rg')));
      }
    },
  );

  test('PPT PDF applies scalar font edits to imported rich runs', () {
    final PmlShape shape = PmlShape(
      id: 2,
      name: 'Rich',
      text: 'Edited font',
      fontSizePt: 18,
      textColor: '000000',
      fillColor: '',
      transform: const PmlTransform(cx: 4572000, cy: 1270000),
      textSource: const PmlTextSource(
        xml: '',
        text: 'Edited font',
        fontSizePt: 18,
        textColor: '000000',
        textAlign: PmlTextAlign.left,
        rightToLeft: null,
      ),
      richText: <PmlTextParagraph>[
        PmlTextParagraph(
          runs: <PmlTextRun>[
            PmlTextRun(text: 'Edited font', fontSizePt: 18, color: '000000'),
          ],
        ),
      ],
    );
    final PmlPresentation deck = PmlPresentation(
      slides: <PmlSlide>[
        PmlSlide(id: 256, shapes: <PmlShape>[shape]),
      ],
    );
    final String before = _inflated(OfficePdfExport.presentation(deck)).join();
    expect(before, contains(RegExp(r'/\S+ 18 Tf')));
    shape
      ..fontSizePt = 32
      ..textColor = 'FF0000';
    final String after = _inflated(OfficePdfExport.presentation(deck)).join();
    expect(after, contains(RegExp(r'/\S+ 32 Tf')));
    expect(after, isNot(contains(RegExp(r'/\S+ 18 Tf'))));
    expect(after, contains('1 0 0 rg'));
    expect(shape.richText.single.runs.single.fontSizePt, 18);
  });

  test('fromBytes dispatches Word, Excel, and PowerPoint packages', () {
    final Uint8List docx = WordSerializer().writeBytes(
      WmlDocument.empty(text: 'Export me'),
    );
    final SmlWorkbook book = SmlWorkbook();
    book.firstSheet.cellA1('A1').value = 7;
    final Uint8List xlsx = SheetSerializer().writeBytes(book);
    final Uint8List pptx = SlideSerializer().writeBytes(
      PmlPresentation(
        slides: <PmlSlide>[
          PmlSlide(
            id: 256,
            shapes: <PmlShape>[PmlShape(id: 2, name: 'T', text: 'Deck')],
          ),
        ],
      ),
    );

    expect(_header(OfficePdfExport.fromBytes(docx)), '%PDF-1.7');
    expect(_header(OfficePdfExport.fromBytes(xlsx)), '%PDF-1.7');
    expect(_header(PdfDocument.fromPptx(pptx)), '%PDF-1.7');
    expect(_pageCount(PdfDocument.fromWorkbook(book)), 1);
  });

  test('transparent PNG pictures emit a DeviceGray SMask', () {
    final Uint8List png = PngBytes.rgba(
      width: 8,
      height: 6,
      plot: (int x, int y, List<int> rgba) {
        rgba[0] = 255;
        rgba[1] = 255;
        rgba[2] = 255;
        rgba[3] = (x < 3 || y < 2) ? 0 : 255;
      },
    );
    final PdfRaster? raster = PdfImageCodec.decode(png);
    expect(raster, isNotNull);
    expect(raster!.alpha, isNotNull);
    expect(raster.alpha!.first, 0);
    expect(raster.alpha!.last, 255);

    final WmlDocument doc = WmlDocument(
      sections: <WmlSection>[
        WmlSection(
          blocks: <WmlBlock>[
            WmlVisual(
              visual: OfficeVisual(
                kind: OfficeVisualKind.picture,
                imageBytes: png,
                width: 80,
                height: 60,
              ),
            ),
          ],
        ),
      ],
    );
    final Uint8List pdf = OfficePdfExport.word(doc, font: font, title: 'Alpha');
    final String ascii = _ascii(pdf);
    expect(ascii, contains('/SMask'));
    expect(ascii, contains('/ColorSpace /DeviceGray'));
  });

  test('Word print applies picture tone without changing PNG alpha', () {
    final png = PngBytes.rgba(
      width: 8,
      height: 4,
      plot: (x, y, rgba) {
        rgba[0] = 40;
        rgba[1] = 110;
        rgba[2] = 220;
        rgba[3] = x < 4 ? 255 : 128;
      },
    );
    final document = WmlDocument(
      sections: [
        WmlSection(
          blocks: [
            WmlVisual(
              visual: OfficeVisual(
                kind: OfficeVisualKind.picture,
                width: 80,
                height: 40,
                imageBytes: png,
                picture: PictureAdjust(brightness: 0.2, contrast: 1.3),
              ),
            ),
          ],
        ),
      ],
    );
    final bytes = OfficePrint.word(document, font: font);
    final image = PdfFile.open(
      bytes,
    ).displayList(0).ops.whereType<PdfDrawImage>().single;
    expect(image.hasAlpha, isTrue);
    expect(image.bytes.sublist(0, 4), [103, 194, 255, 255]);
    expect(image.bytes.sublist(4 * 4, 5 * 4), [103, 194, 255, 128]);
    expect(PdfImageCodec.decode(png)!.rgb.sublist(0, 3), [40, 110, 220]);
    final prefix = Platform.environment['CRISP_WRITER_PICTURE_TONE_FIXTURE'];
    if (prefix != null) File('$prefix-png.pdf').writeAsBytesSync(bytes);
  });

  test('Word print applies picture tone to JPEG in embedded orientation', () {
    final pixels = raster.Image(width: 8, height: 4);
    for (final pixel in pixels) {
      pixel
        ..r = pixel.x < 4 ? 40 : 200
        ..g = pixel.x < 4 ? 110 : 160
        ..b = pixel.x < 4 ? 220 : 90;
    }
    final encoded = raster.encodeJpg(pixels, quality: 100);
    final exif = raster.ExifData()..imageIfd.orientation = 6;
    final oriented = raster.injectJpgExif(encoded, exif)!;
    final decoded = raster
        .decodeJpg(encoded)!
        .getBytes(order: raster.ChannelOrder.rgb);
    final picture = OfficeVisual(
      kind: OfficeVisualKind.picture,
      width: 80,
      height: 40,
      imageBytes: oriented,
    );
    final document = WmlDocument(
      sections: [
        WmlSection(blocks: [WmlVisual(visual: picture)]),
      ],
    );
    final original = OfficePrint.word(document, font: font);
    expect(_ascii(original), contains('/DCTDecode'));
    picture.picture
      ..brightness = -0.3
      ..contrast = 0.7;
    final adjusted = OfficePrint.word(document, font: font);
    final image = PdfFile.open(
      adjusted,
    ).displayList(0).ops.whereType<PdfDrawImage>().single;
    expect((image.pixelWidth, image.pixelHeight), (8, 4));
    expect(image.jpeg, isFalse);
    expect(image.bytes, [
      for (final value in decoded) (value * 0.7 - 76.5).clamp(0, 255).round(),
    ]);
    expect(raster.decodeJpgExif(oriented)!.imageIfd.orientation, 6);
    final prefix = Platform.environment['CRISP_WRITER_PICTURE_TONE_FIXTURE'];
    if (prefix != null) File('$prefix-jpeg.pdf').writeAsBytesSync(adjusted);
  });

  test('Word PDF shares picture and alpha resources across placements', () {
    final png = PngBytes.rgba(
      width: 8,
      height: 6,
      plot: (x, y, rgba) {
        rgba[0] = 100;
        rgba[1] = 160;
        rgba[2] = 230;
        rgba[3] = 192;
      },
    );
    WmlVisual image(double width, PictureAdjust picture) => WmlVisual(
      visual: OfficeVisual(
        kind: OfficeVisualKind.picture,
        width: width,
        height: 40,
        imageBytes: Uint8List.fromList(png),
        picture: picture,
      ),
    );
    final doc = WmlDocument(
      sections: [
        WmlSection(
          blocks: [
            image(80, PictureAdjust()),
            image(120, PictureAdjust(cropLeft: 0.25)),
            WmlParagraph(
              properties: WmlParagraphProps(pageBreakBefore: true),
              inlines: [WmlRun(text: 'Next')],
            ),
            image(80, PictureAdjust(transparency: 0.5)),
            image(80, PictureAdjust(brightness: 0.2)),
          ],
        ),
      ],
    );
    final pdf = OfficePrint.word(doc, font: font);
    final file = PdfFile.open(pdf);
    expect(file.pageCount, 2);
    PdfCosDict imagesOn(int page) {
      final resources = file.store.asDict(file.pageDict(page)['Resources'])!;
      return file.store.asDict(resources['XObject'])!;
    }

    final shared = imagesOn(0).values.values.single;
    expect(imagesOn(1).values.values, hasLength(2));
    expect(imagesOn(1).values.values, contains(shared));
    expect('/Subtype /Image'.allMatches(_ascii(pdf)), hasLength(4));

    for (var page = 0; page < 2; page++) {
      final display = file.displayList(page);
      expect(display.error, isNull);
      final pictures = display.ops.whereType<PdfDrawImage>().toList();
      expect(pictures, hasLength(2));
      expect(pictures.every((picture) => picture.hasAlpha), isTrue);
      if (page == 0) {
        expect(pictures[0].width, closeTo(80, 0.01));
        expect(pictures[1].width, closeTo(160, 0.01)); // Cropped source extent.
      } else {
        expect(pictures[1].bytes.take(3), [151, 211, 255]);
      }
    }
  });

  test('keeps a distinct image XObject for distinct pictures', () {
    final Uint8List red = PngBytes.rgb(
      width: 24,
      height: 16,
      plot: (int x, int y, List<int> rgb) {
        rgb[0] = 200;
        rgb[1] = 10;
        rgb[2] = 10;
      },
    );
    final Uint8List blue = PngBytes.rgb(
      width: 32,
      height: 20,
      plot: (int x, int y, List<int> rgb) {
        rgb[0] = 10;
        rgb[1] = 20;
        rgb[2] = 210;
      },
    );
    final WmlDocument doc = WmlDocument(
      sections: <WmlSection>[
        WmlSection(
          blocks: <WmlBlock>[
            WmlVisual(
              visual: OfficeVisual(
                kind: OfficeVisualKind.picture,
                imageBytes: red,
                width: 120,
                height: 80,
              ),
            ),
            WmlParagraph(
              properties: WmlParagraphProps(pageBreakBefore: true),
              inlines: <WmlInline>[WmlRun(text: 'Next')],
            ),
            WmlVisual(
              visual: OfficeVisual(
                kind: OfficeVisualKind.picture,
                imageBytes: blue,
                width: 140,
                height: 90,
              ),
            ),
          ],
        ),
      ],
    );
    final Uint8List pdf = OfficePdfExport.word(doc, font: font, title: 'Pics');
    final String ascii = _ascii(pdf);
    expect(ascii, contains('/Im1'));
    expect(ascii, contains('/Im2'));
    expect(ascii, contains('/Width 24'));
    expect(ascii, contains('/Width 32'));
    final String body = _inflated(pdf).join();
    expect(body, contains('/Im1 Do'));
    expect(body, contains('/Im2 Do'));
  });

  test('Excel PDF uses Helvetica for Latin when the CID face lacks it', () {
    final SfntFont? noto = _tryNoto();
    if (noto == null) {
      return;
    }
    final SmlWorkbook book = SmlWorkbook();
    book.firstSheet.cellA1('A1').value = 'عنوان';
    book.firstSheet.cellA1('B1').value = 4200;
    final Uint8List pdf = OfficePdfExport.workbook(
      book,
      font: noto,
      title: 'Mixed',
    );
    expect(_ascii(pdf), contains('/Length1'));
    final String body = _inflated(pdf).join();
    expect(body, contains('(A)'));
    expect(body, contains('(B)'));
    expect(RegExp(r'\[<[0-9a-fA-F]+>\] TJ').hasMatch(body), isTrue);
    expect(body.contains('[<0000>] TJ'), isFalse);
  });

  test('Word PDF writes TOC and web link annotations', () {
    final WmlDocument doc = WmlDocument(
      sections: <WmlSection>[
        WmlSection(
          blocks: <WmlBlock>[
            WmlToc(title: 'Contents', minLevel: 1, maxLevel: 2),
            WmlParagraph(
              inlines: <WmlInline>[
                WordLink.linkedRun(
                  'Site',
                  const WmlHyperlink(url: 'https://example.com/docs'),
                ),
              ],
            ),
            WmlParagraph(inlines: <WmlInline>[WmlRun(text: 'Intro heading')])
              ..properties.headingLevel = 1
              ..properties.styleId = 'Heading1'
              ..properties.bookmarkName = '_Heading1_Intro',
            WmlParagraph(
              properties: WmlParagraphProps(pageBreakBefore: true),
              inlines: <WmlInline>[WmlRun(text: 'After the break')],
            ),
            WmlParagraph(inlines: <WmlInline>[WmlRun(text: 'Second heading')])
              ..properties.headingLevel = 2
              ..properties.styleId = 'Heading2'
              ..properties.bookmarkName = '_Heading2_Second',
          ],
        ),
      ],
    );
    WordToc.applyHeading(doc.paragraphs.elementAt(2), 1);
    WordToc.applyHeading(doc.paragraphs.elementAt(4), 2);
    WordToc.refreshAll(doc);
    final Uint8List pdf = OfficePdfExport.word(doc, font: font, title: 'Links');
    final String ascii = _ascii(pdf);
    expect(ascii, contains('/Annot'));
    expect(ascii, contains('/GoTo'));
    expect(ascii, contains('/URI'));
    expect(ascii, contains('https://example.com/docs'));
    expect(ascii, contains('/Link'));
    expect(ascii, contains('/Outlines'));

    final Uint8List slice = OfficePdfExport.word(
      doc,
      font: font,
      title: 'Slice',
      pageFrom: 2,
      pageTo: 2,
    );
    expect(_pageCount(slice), 1);
  });

  test('Excel PDF honors column widths, merges, and print area', () {
    final SmlWorkbook book = SmlWorkbook();
    final SmlWorksheet sheet = book.firstSheet;
    sheet.setColumnWidth(0, 120);
    sheet.setColumnWidth(1, 40);
    sheet.setRowHeight(0, 40);
    sheet.cellA1('A1').value = 'Wide';
    sheet.cellA1('B1').value = 'Narrow';
    sheet.cellA1('A2').value = 'Merged';
    sheet.mergeAndCenter(SmlRange.parse('A2:B2'));
    sheet.printArea = SmlRange.parse('A1:B2');
    final Uint8List pdf = OfficePdfExport.workbook(
      book,
      font: font,
      title: 'Geometry',
    );
    expect(_header(pdf), startsWith('%PDF-1.7'));
    expect(_pageCount(pdf), greaterThanOrEqualTo(1));
    expect(_ascii(pdf), contains('/Outlines'));
    expect(_ascii(pdf), contains(sheet.name));
  });

  test('OfficePrint forwards sheet and slide ranges', () {
    final SmlWorkbook book = SmlWorkbook();
    book.firstSheet.cellA1('A1').value = 'First';
    final SmlWorksheet second = SmlWorksheet(name: 'Second', sheetId: 2);
    second.cellA1('A1').value = 'Only second';
    book.sheets.add(second);
    final Uint8List sheets = OfficePrint.workbook(
      book,
      settings: const OfficePrintSettings(pageFrom: 2, pageTo: 2, title: 'S'),
      font: font,
    );
    expect(_pageCount(sheets), 1);
    expect(_ascii(sheets), contains('Second'));

    final PmlPresentation deck = PmlPresentation(
      slides: <PmlSlide>[
        PmlSlide(
          id: 1,
          shapes: <PmlShape>[
            PmlShape(
              id: 1,
              name: 't1',
              transform: const PmlTransform(cx: 2000000, cy: 500000),
              text: 'Alpha',
            ),
          ],
        ),
        PmlSlide(
          id: 2,
          shapes: <PmlShape>[
            PmlShape(
              id: 2,
              name: 't2',
              transform: const PmlTransform(cx: 2000000, cy: 500000),
              text: 'Beta',
            ),
          ],
        ),
      ],
    );
    final Uint8List slides = OfficePrint.presentation(
      deck,
      settings: const OfficePrintSettings(pageFrom: 2, pageTo: 2, title: 'P'),
      font: font,
    );
    expect(_pageCount(slides), 1);
    expect(_ascii(slides), contains('/Outlines'));
  });

  test('PdfReportBuilder remaps subset glyph ids', () {
    if (font == null) {
      return;
    }
    final Uint8List pdf =
        (PdfReportBuilder(font: font, title: 'Report')
              ..titleText('Hello')
              ..body('World'))
            .build();
    expect(_ascii(pdf), contains('/Length1'));
    final String body = _inflated(pdf).join();
    expect(RegExp(r'\[<[0-9a-fA-F]+>\] TJ').hasMatch(body), isTrue);
    expect(body.contains('[<0000>] TJ'), isFalse);
  });

  test('XLSX prints its base filename and scales authored header runs', () {
    final book = SmlWorkbook();
    final sheet = book.firstSheet
      ..pageSetup = SmlPageSetup(scale: 50)
      ..headerFooter = SmlHeaderFooter(
        headerLeft: '&20&A\n&10&F',
        footerRight: '&KFF0000Page &P / &N',
      );
    sheet.cellA1('A1').value = 'Body';
    PdfDisplayList render(SmlWorkbook input) => PdfFile.open(
      OfficePdfExport.workbook(
        input,
        workbookFileName: r'C:\private\budget.xlsx',
        options: const PdfSheetPrintOptions(useWorksheetPageSetup: true),
      ),
    ).displayList(0);

    final scaled = render(book);
    final filename = scaled.runs.singleWhere(
      (run) => run.text == 'budget.xlsx',
    );
    final sheetName = scaled.runs.singleWhere((run) => run.text == sheet.name);
    expect(filename.y, greaterThan(sheetName.y));
    expect(filename.height, lessThan(sheetName.height));
    expect(scaled.runs.any((run) => run.text.contains('private')), isFalse);
    expect(scaled.runs.any((run) => run.text == 'Page 1 / 1'), isTrue);

    sheet.headerFooter!.scaleWithDocument = false;
    final reopened = SheetDeserializer().read(SheetSerializer().write(book));
    expect(reopened.firstSheet.headerFooter!.scaleWithDocument, isFalse);
    final actual = render(
      reopened,
    ).runs.singleWhere((run) => run.text == 'budget.xlsx');
    expect(actual.height, closeTo(filename.height * 2, .01));
  });

  test('worksheet print directories are supplied explicitly', () {
    final book = SmlWorkbook();
    book.firstSheet
      ..pageSetup = SmlPageSetup()
      ..headerFooter = SmlHeaderFooter(footerLeft: '&Z&F');
    book.firstSheet.cellA1('A1').value = 'Body';

    String render({String? directory}) => PdfFile.open(
      OfficePrint.workbook(
        book,
        workbookFileName: r'C:\private\budget.xlsx',
        workbookDirectory: directory,
      ),
    ).displayList(0).runs.map((run) => run.text).join();

    expect(render(), contains('budget.xlsx'));
    expect(render(), isNot(contains('private')));
    expect(
      render(directory: '/exports/finance'),
      contains('/exports/finance/budget.xlsx'),
    );
    expect(
      render(directory: r'C:\exports'),
      contains(r'C:\exports\budget.xlsx'),
    );
  });

  test('PDF prints the red number format and keeps literal RED prefixes', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <numFmts count="1"><numFmt numFmtId="164" formatCode="0;[Red]-0"/></numFmts>
  <cellXfs count="2"><xf/><xf numFmtId="164" applyNumberFormat="1"/></cellXfs>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Amounts', sheetId: 1);
    sheet.cellA1('A1')
      ..value = -42
      ..styleIndex = 1;
    sheet.cellA1('A2').value = 'RED: note';
    final pdf = PdfFile.open(
      OfficePrint.workbook(SmlWorkbook(sheets: [sheet], styles: styles)),
    );
    final display = pdf.displayList(0);
    final marks = display.ops.whereType<PdfDrawText>();
    expect(
      marks
          .where((mark) => mark.color == 0xFFFF0000)
          .map((mark) => mark.text)
          .join(),
      '-42',
    );
    expect(display.runs.map((run) => run.text).join(), contains('RED: note'));
  });

  test('worksheet print fields share the job time and workbook locale', () {
    final book = SmlWorkbook()..formulaLocale = 'de_DE';
    final sheet = book.firstSheet
      ..pageSetup = SmlPageSetup()
      ..headerFooter = SmlHeaderFooter(
        headerLeft: '&D &T',
        footerRight: '&D &T',
      );
    sheet.cellA1('A1').value = 'Body';
    String dateOnPage() {
      final pdf = PdfFile.open(
        OfficePrint.workbook(book, printTime: DateTime(2026, 11, 27, 18, 20)),
      );
      return pdf.displayList(0).runs.map((run) => run.text).join('\n');
    }

    expect('27.11.26 18:20'.allMatches(dateOnPage()), hasLength(2));
    book.formulaLocale = 'en_US';
    expect('11/27/26 18:20'.allMatches(dateOnPage()), hasLength(2));
  });

  test('XLSX headers and footers can use independent horizontal margins', () {
    final book = SmlWorkbook();
    final sheet = book.firstSheet
      ..pageSetup = SmlPageSetup(marginLeftIn: 0.35, marginRightIn: 0.4)
      ..headerFooter = SmlHeaderFooter(
        headerLeft: 'Left marker',
        footerRight: 'Right marker',
        alignWithMargins: false,
      );
    sheet.cellA1('A1').value = 'Body';
    final reopened = SheetDeserializer().read(SheetSerializer().write(book));
    final footer = reopened.firstSheet.headerFooter!;
    expect(footer.alignWithMargins, isFalse);
    expect(footer.copy().alignWithMargins, isFalse);

    ({double left, double right}) positions() {
      final pdf = PdfFile.open(OfficePrint.workbook(reopened));
      final runs = pdf.displayList(0).runs;
      return (
        left: runs.singleWhere((r) => r.text == 'Left marker').x,
        right: runs.singleWhere((r) => r.text == 'Right marker').x,
      );
    }

    final independent = positions();
    expect(independent.left, closeTo(54, 0.01));
    footer.alignWithMargins = true;
    final aligned = positions();
    expect(aligned.left, closeTo(25.2, 0.01));
    expect(aligned.right - independent.right, closeTo(25.2, 0.01));
  });

  test('Excel PDF paints cell borders and header tokens', () {
    final SmlWorkbook book = SmlWorkbook();
    final SmlWorksheet sheet = book.firstSheet;
    sheet.cellA1('A1')
      ..value = 'Title'
      ..borderRgb = '000000'
      ..borderWidth = 1;
    sheet.cellA1('A2').value = 'Body';
    sheet.printTitleRows = SmlRange.parse('A1:A1');
    sheet.headerFooter = SmlHeaderFooter(
      headerCenter: '&A page &P of &N',
      footerLeft: 'Confidential',
    );
    final Uint8List pdf = OfficePdfExport.workbook(
      book,
      font: font,
      title: 'Borders',
      options: const PdfSheetPrintOptions(showGridlines: false),
    );
    expect(_header(pdf), startsWith('%PDF-1.7'));
    expect(_pageCount(pdf), 1);
    final String body = _inflated(pdf).join();
    // True border stroke when showGridlines is false (width 1 from borderWidth).
    expect(RegExp(r'(^|\s)1(\.0)?\s+w\b').hasMatch(body), isTrue);
    expect(
      RegExp(r'0(\.0+)?\s+0(\.0+)?\s+0(\.0+)?\s+RG').hasMatch(body),
      isTrue,
    );
    final SmlWorkbook opened = SheetDeserializer().read(
      SheetSerializer().write(book),
    );
    expect(opened.firstSheet.headerFooter?.footerLeft, 'Confidential');
    expect(opened.firstSheet.printTitleRows?.minRow, 0);
  });

  test('a later print title keeps leading rows and repeats only the title', () {
    final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fills count="3">
    <fill><patternFill patternType="none"/></fill>
    <fill><patternFill patternType="gray125"/></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FF663399"/></patternFill></fill>
  </fills>
  <cellXfs count="2"><xf fillId="0"/><xf fillId="2" applyFill="1"/></cellXfs>
</styleSheet>""");
    final sheet = SmlWorksheet(name: 'Form', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1:B5')
      ..printTitleRows = SmlRange.parse('A2:A2');
    for (var row = 0; row < 5; row++) {
      sheet.setRowHeight(row, SmlWorksheet.rowHeightFromExcel(20));
      sheet.cellA1('A${row + 1}').value = ['P', 'H', 'Q', 'R', 'S'][row];
    }
    sheet.row(1).nativeLayout = (
      styleIndex: 1,
      customFormat: true,
      thickTop: false,
      thickBottom: false,
    );
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        book,
        options: const PdfSheetPrintOptions(
          useWorksheetPageSetup: true,
          paperOverride: (width: 220, height: 100),
          landscapeOverride: true,
          marginOverride: 20,
        ),
      ),
    );
    expect(pdf.pageCount, 2);
    final first = pdf.displayList(0);
    final second = pdf.displayList(1);
    expect(first.runs.map((run) => run.text), ['P', 'H', 'Q']);
    expect(second.runs.map((run) => run.text), ['H', 'R', 'S']);
    for (final page in [first, second]) {
      // B2 was absent in the input. A2 has an explicit cell style.
      expect(
        page.ops.whereType<PdfFillPath>().where((p) => p.color == 0xFF663399),
        hasLength(1),
      );
    }
  });

  test('an explicitly styled regular rich run does not inherit cell bold', () {
    final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><b/><sz val="10"/><name val="Arial"/></font></fonts>
  <cellXfs count="1"><xf fontId="0" applyFont="1"/></cellXfs>
</styleSheet>""");
    final strings = SharedStringTable.parse("""
<sst xmlns="${OfficeNamespaces.x}"><si>
  <r><t xml:space="preserve">B&#9;</t></r><r><rPr><rFont val="Arial"/><sz val="10"/></rPr><t>N</t></r>
</si></sst>""");
    final sheet = SmlWorksheet(name: 'Form', sheetId: 1)
      ..pageSetup = SmlPageSetup();
    sheet.cellA1('A1')
      ..value = strings[0]
      ..sourceRichString = strings.richAt(0)
      ..fontSize = 10
      ..fontBold = true
      ..wrapText = true;
    SfntFont liberation(String style) => SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-$style.ttf',
      ).readAsBytesSync(),
    );
    final normal = liberation('Regular');
    final fonts = OfficeFontSet(
      primary: normal,
      faces: [
        OfficeFontFace(font: normal, family: 'Arial'),
        OfficeFontFace(font: liberation('Bold'), family: 'Arial', weight: 700),
      ],
    );
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        fonts: fonts,
      ),
    );
    final labels = {
      for (final glyph in pdf.displayList(0).ops.whereType<PdfDrawText>())
        glyph.text: glyph.fontBytes,
    };
    expect(labels['B'], isNotNull);
    expect(labels['N'], isNotNull);
    expect(labels['B'], isNot(equals(labels['N'])));
  });

  test('mixed-size centered worksheet rich text uses each line metrics', () {
    final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="10"/><name val="Arial"/></font>
    <font><sz val="16"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0" xfId="0"/>
    <xf fontId="1" xfId="0" applyFont="1" applyAlignment="1">
      <alignment vertical="center" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>""");
    final strings = SharedStringTable.parse("""
<sst xmlns="${OfficeNamespaces.x}"><si>
  <r><t xml:space="preserve">H&#10;</t></r>
  <r><rPr><rFont val="Arial"/><sz val="11"/></rPr><t>M&#10;L</t></r>
</si></sst>""");
    final sheet = SmlWorksheet(name: 'Form', sheetId: 1)
      ..pageSetup = SmlPageSetup(
        paperSize: 9,
        scale: 70,
        marginTopIn: 30 / 25.4,
      )
      ..printArea = SmlRange.parse('A1');
    sheet.importRowHeight(
      0,
      SmlWorksheet.rowHeightFromExcel(52),
      automatic: true,
    );
    sheet.cellA1('A1')
      ..value = strings[0]
      ..sourceRichString = strings.richAt(0)
      ..styleIndex = 1
      ..fontSize = 16
      ..wrapText = true;
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        fonts: OfficeFontSet(
          primary: face,
          faces: [OfficeFontFace(font: face, family: 'Arial')],
        ),
      ),
    );
    final baselines = {
      for (final mark in pdf.displayList(0).ops.whereType<PdfDrawText>())
        mark.text: mark.y + mark.size,
    };
    expect(baselines['H'], closeTo(96.6, .01));
    expect(baselines['M'], closeTo(107.1, .01));
    expect(baselines['L'], closeTo(116.9, .01));
  });

  test('scaled worksheet rich text reserves its native wrap inset', () {
    final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="10"/><name val="Arial"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>""");
    final strings = SharedStringTable.parse("""
<sst xmlns="${OfficeNamespaces.x}"><si>
  <r><t xml:space="preserve">AAA </t></r>
  <r><rPr><rFont val="Arial"/><sz val="10"/></rPr><t>B C</t></r>
</si></sst>""");
    final sheet = SmlWorksheet(name: 'Wrap', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9, scale: 70)
      ..printArea = SmlRange.parse('A1:A2');
    sheet.importColumnWidth(0, 35 / 6);
    for (var row = 0; row < 2; row++) {
      sheet.setRowHeight(row, SmlWorksheet.rowHeightFromExcel(40));
      sheet.cell(SmlCellRef(0, row))
        ..value = strings[0]
        ..fontSize = 10
        ..wrapText = true;
    }
    sheet.cellA1('A1').sourceRichString = strings.richAt(0);
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        fonts: OfficeFontSet(
          primary: face,
          faces: [OfficeFontFace(font: face, family: 'Arial')],
        ),
      ),
    );
    final marks = pdf.displayList(0).ops.whereType<PdfDrawText>();
    final firstLetters = marks.where((mark) => mark.text == 'A').toList();
    final secondWords = marks.where((mark) => mark.text == 'B').toList();
    expect(secondWords[0].y - firstLetters.first.y, closeTo(9.1, .01));
    expect(secondWords[1].y, closeTo(firstLetters.last.y, .01));
  });

  test('worksheet PDF paints imported gray125 fills as a stipple', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fills count="3">
    <fill><patternFill patternType="none"/></fill>
    <fill><patternFill patternType="gray125">
      <fgColor rgb="FF000000"/><bgColor rgb="FFDFDFDF"/>
    </patternFill></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FFDFDFDF"/></patternFill></fill>
  </fills>
  <cellStyleXfs count="1"><xf fillId="0"/></cellStyleXfs>
  <cellXfs count="3"><xf fillId="0"/><xf fillId="1"/><xf fillId="2"/></cellXfs>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Fills', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1:A3')
      ..setColumnWidth(0, 60);
    for (final (row, style) in [1, 2, 1].indexed) {
      sheet.setRowHeight(row, SmlWorksheet.rowHeightFromExcel(16));
      sheet.cell(SmlCellRef(0, row))
        ..value = row + 1
        ..styleIndex = style
        ..fillRgb = 'DFDFDF'
        ..hasExplicitFillColorEdit = false;
    }
    final book = SmlWorkbook(sheets: [sheet], styles: styles);
    book.firstSheet.cellA1('A3').fillRgb = 'DFDFDF';
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        book,
        options: const PdfSheetPrintOptions(
          paperOverride: (width: 120, height: 120),
          marginOverride: 12,
          useWorksheetPageSetup: true,
          gridlinesOverride: false,
          headingsOverride: false,
        ),
      ),
    );
    final content = String.fromCharCodes(
      pdf.store.streamBytes(pdf.pageDict(0)['Contents'])!,
    );
    final dots = RegExp(
      r'^([.0-9]+) ([.0-9]+) 1 1 re$',
      multiLine: true,
    ).allMatches(content).toList();
    expect(dots, isNotEmpty);
    expect(dots.every((dot) => double.parse(dot[2]!) < 28), isTrue);
    expect(content, contains('0.875 0.875 0.875 rg'));
  });

  test(
    'worksheet PDF paints an imported diagonal hatch and linear gradient',
    () {
      final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fills count="3">
    <fill><patternFill patternType="none"/></fill>
    <fill><patternFill patternType="lightDown">
      <fgColor auto="1"/><bgColor rgb="FFC0504D"/>
    </patternFill></fill>
    <fill><gradientFill degree="90">
      <stop position="0"><color rgb="FF4F81BD"/></stop>
      <stop position="0.5"><color rgb="FFFFFFFF"/></stop>
      <stop position="1"><color rgb="FFC0504D"/></stop>
    </gradientFill></fill>
  </fills>
  <cellStyleXfs count="1"><xf fillId="0"/></cellStyleXfs>
  <cellXfs count="3"><xf fillId="0"/><xf fillId="1"/><xf fillId="2"/></cellXfs>
</styleSheet>''');
      final sheet = SmlWorksheet(name: 'Fills', sheetId: 1)
        ..pageSetup = SmlPageSetup()
        ..setColumnWidth(0, 60);
      sheet.cellA1('A1')
        ..styleIndex = 1
        ..fillRgb = 'C0504D'
        ..hasExplicitFillColorEdit = false;
      sheet.cellA1('A2').styleIndex = 2;
      sheet.cellA1('A3')
        ..styleIndex = 2
        ..fillRgb = '00FF00';
      sheet.cellA1('A50')
        ..styleIndex = 2
        ..fillRgb = '';
      final workbook = SmlWorkbook(sheets: [sheet], styles: styles);
      final bytes = OfficePrint.workbook(
        workbook,
        options: const PdfSheetPrintOptions(
          useWorksheetPageSetup: true,
          paperOverride: (width: 120, height: 120),
          marginOverride: 12,
        ),
      );
      final pdf = PdfFile.open(bytes);
      expect(pdf.pageCount, 1);
      final content = String.fromCharCodes(
        pdf.store.streamBytes(pdf.pageDict(0)['Contents'])!,
      );
      final hatch = RegExp(
        r'^([.0-9]+) ([.0-9]+) 1 1 re$',
        multiLine: true,
      ).allMatches(content).toList();
      expect(hatch, isNotEmpty);
      expect(hatch.every((dot) => double.parse(dot[2]!) < 27), isTrue);
      expect(content, contains('0.753 0.314 0.302 rg'));
      expect(RegExp(r'/Sh\d+ sh').allMatches(content), hasLength(1));
      expect(String.fromCharCodes(bytes), contains('/ShadingType 2'));
      expect(content, contains('0 1 0 rg'));
    },
  );

  test('whole-point Arial notes reserve break spaces between ruled rows', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="10"/><name val="Arial"/></font></fonts>
  <borders count="3">
    <border/><border><bottom style="medium"/></border><border><top style="medium"/></border>
  </borders>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="4">
    <xf fontId="0" xfId="0"/>
    <xf fontId="0" xfId="0" borderId="1" applyBorder="1"/>
    <xf fontId="0" xfId="0" borderId="2" applyBorder="1"/>
    <xf fontId="0" xfId="0" applyAlignment="1"><alignment wrapText="1"/></xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final fonts = OfficeFontSet(
      primary: face,
      faces: [OfficeFontFace(font: face, family: 'Arial')],
    );

    const shortNote = 'AAA B C D';
    final prefix = 'AAAAA ' * 19;
    final wideNote = '${prefix}AA B C D';
    for (final (ruled, margin, width, text, firstLine) in [
      (false, .7, 45, shortNote, 'AAA B C'),
      (true, .7, 45, shortNote, 'AAA B'),
      (true, .3, 742, wideNote, prefix.trimRight()),
      (true, .7, 742, wideNote, '${prefix}AA'),
    ]) {
      final sheet = SmlWorksheet(name: 'Notes', sheetId: 1)
        ..pageSetup = SmlPageSetup(
          paperSize: 9,
          scale: 70,
          marginLeftIn: margin,
          marginRightIn: margin,
        )
        ..printArea = SmlRange.parse('A1:A3')
        ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(13)
        ..importColumnWidth(0, width / 6)
        ..importRowHeight(
          1,
          SmlWorksheet.rowHeightFromExcel(40),
          automatic: false,
        );
      sheet.cellA1('A1')
        ..value = 'X'
        ..styleIndex = ruled ? 1 : 0
        ..fontSize = 10;
      sheet.cellA1('A3')
        ..value = 'Y'
        ..styleIndex = ruled ? 2 : 0
        ..fontSize = 10;
      sheet.row(1).nativeBaselineDescentPx = .2;
      sheet.cellA1('A2')
        ..value = text
        ..styleIndex = 3
        ..fontSize = 10
        ..wrapText = true;
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      );
      final pdf = PdfFile.open(OfficePrint.workbook(book, fonts: fonts));
      final line = pdf
          .displayList(0)
          .runs
          .singleWhere((run) => run.text.startsWith('AAA'));
      expect(line.text.trimRight(), firstLine);
    }
  });

  test('scaled bordered Arial captions reserve the trailing grid point', () {
    final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="12"/><name val="Calibri"/></font>
    <font><sz val="12"/><name val="Arial"/></font>
  </fonts>
  <borders count="2"><border/><border><right style="thin"/></border></borders>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0" xfId="0"/>
    <xf fontId="1" borderId="1" xfId="0" applyBorder="1" applyAlignment="1">
      <alignment vertical="top" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>""");
    final sheet = SmlWorksheet(name: 'Wrap', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9, scale: 64, fitToPage: true)
      ..printArea = SmlRange.parse('A1:D1')
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(16)
      ..setColumnWidth(0, 68 * 4 / 3)
      ..setColumnWidth(1, 69 * 4 / 3)
      // Make the fitted width round down to the authored 64 percent.
      ..setColumnWidth(2, 300 * 4 / 3)
      ..setColumnWidth(3, 307 * 4 / 3)
      ..setRowHeight(0, SmlWorksheet.rowHeightFromExcel(40));
    sheet.cellA1('A1')
      ..value = 'AVVVVVVX'
      ..styleIndex = 1
      ..fontSize = 12;
    sheet.cellA1('B1')
      ..value = 'BVVVVVVY'
      ..styleIndex = 1
      ..fontSize = 12;
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        fonts: OfficeFontSet(
          primary: face,
          faces: [OfficeFontFace(font: face, family: 'Arial')],
        ),
      ),
    );
    final marks = pdf.displayList(0).ops.whereType<PdfDrawText>();
    PdfDrawText mark(String text) =>
        marks.singleWhere((mark) => mark.text == text);
    expect(mark('X').x, closeTo(mark('A').x, .01));
    expect(mark('X').y - mark('A').y, closeTo(15 * .64, .01));
    expect(mark('Y').y, closeTo(mark('B').y, .01));
  });

  test('native print keeps implicit row heights under wrapped merges', () {
    final sheet = SmlWorksheet(name: 'Merge', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1:B3');
    sheet.merges.add(SmlMerge(c0: 0, c1: 0, r0: 0, r1: 1));
    sheet.cellA1('A1').wrapText = true;
    sheet.cellA1('A3').value = 'Next';
    final workbook = SmlWorkbook(sheets: [sheet]);
    double nextTop(String value) {
      sheet.cellA1('A1').value = value;
      final reopened = SheetDeserializer().read(
        SheetSerializer().write(workbook),
      );
      final pdf = PdfFile.open(OfficePrint.workbook(reopened));
      return pdf.displayList(0).runs.singleWhere((run) => run.text == 'Next').y;
    }

    expect(nextTop('One\nTwo\nThree'), closeTo(nextTop('One'), .01));
    sheet.merges.clear();
    expect(nextTop('One\nTwo\nThree'), greaterThan(nextTop('One')));
  });

  test('compact Calibri right footer uses the native printer inset', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Form', sheetId: 1)
      ..pageSetup = SmlPageSetup(
        marginRightIn: 18 / 25.4,
        footerMarginIn: 8 / 25.4,
      )
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(12.75)
      ..headerFooter = SmlHeaderFooter(footerRight: 'S S');
    sheet.cellA1('A1').value = 'Body';
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        fonts: OfficeFontSet(
          primary: face,
          faces: [OfficeFontFace(font: face, family: 'Calibri')],
        ),
      ),
    );
    final marks = pdf
        .displayList(0)
        .ops
        .whereType<PdfDrawText>()
        .where((mark) => mark.text == 'S')
        .toList();
    expect(marks, hasLength(2));
    expect(marks.first.x, closeTo(526, .001));
    expect(marks.last.x - marks.first.x, closeTo(10, .001));
    expect(marks.first.y + marks.first.size, closeTo(815, .001));
  });

  test('native scaled right footer uses rounded advances and baselines', () {
    final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="10"/><name val="Arial"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>""");
    final sheet = SmlWorksheet(name: 'Form', sheetId: 1)
      ..pageSetup = SmlPageSetup(
        paperSize: 9,
        scale: 70,
        marginRightIn: 18 / 25.4,
        footerMarginIn: 8 / 25.4,
      )
      ..headerFooter = SmlHeaderFooter(
        footerRight: 'Seite &P | &N\nStand: 01.01.2025\n',
      );
    sheet.cellA1('A1').value = 'X';
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        fonts: OfficeFontSet(
          primary: face,
          faces: [OfficeFontFace(font: face, family: 'Arial')],
        ),
      ),
    );
    final dateLabel = pdf
        .displayList(0)
        .ops
        .whereType<PdfDrawText>()
        .singleWhere((mark) => mark.text == 'S' && mark.y + mark.size > 805);
    expect(dateLabel.x, closeTo(483, .01));
    expect(dateLabel.y + dateLabel.size, closeTo(808.5, .01));
  });

  test('scaled Arial landscape header uses the unscaled baseline pitch', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="10"/><name val="Arial"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Bands', sheetId: 1)
      ..pageSetup = SmlPageSetup(
        paperSize: 9,
        orientation: SmlPageOrientation.landscape,
        scale: 89,
        marginLeftIn: 18 / 25.4,
        headerMarginIn: 8 / 25.4,
      )
      ..headerFooter = SmlHeaderFooter(
        headerLeft: '&"Arial,Fett"&11H\n&"Arial,Standard"&10L',
      );
    sheet.cellA1('A1').value = 'X';
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        fonts: OfficeFontSet(
          primary: face,
          faces: [OfficeFontFace(font: face, family: 'Arial')],
        ),
      ),
    );
    final marks = pdf.displayList(0).ops.whereType<PdfDrawText>();
    final first = marks.singleWhere((mark) => mark.text == 'H');
    final next = marks.singleWhere((mark) => mark.text == 'L');
    expect(first.x, closeTo(50.73, .01));
    expect(next.x, first.x);
    expect(first.y + first.size, closeTo(32.04, .01));
    expect(next.y + next.size, closeTo(44.5, .01));
  });

  test('an XLSX double border prints two parallel colored strokes', () {
    final sheet = SmlWorksheet(name: 'Data', sheetId: 1)
      ..pageSetup = SmlPageSetup(scale: 80)
      ..printArea = SmlRange.parse('A1');
    sheet.cellA1('A1')
      ..value = 2025
      ..styleIndex = 1;
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <borders count="2"><border/><border>
    <bottom style="double"><color rgb="FF008800"/></bottom>
  </border></borders>
  <cellXfs count="2"><xf borderId="0"/><xf borderId="1"/></cellXfs>
</styleSheet>''');
    final book = SheetDeserializer().read(
      SheetSerializer().write(SmlWorkbook(sheets: [sheet], styles: styles)),
    );
    expect(book.styles!.bordersAt(1)?.bottom?.isDouble, isTrue);
    final pdf = PdfFile.open(OfficePrint.workbook(book));
    final stroke = pdf.displayList(0).ops.whereType<PdfStrokePath>().single;
    expect(stroke.color, 0xFF008800);
    expect(stroke.width, closeTo(0.8, 0.01));
    expect(stroke.points, hasLength(4));
    expect((stroke.points[2].y - stroke.points[0].y).abs(), closeTo(1.6, 0.02));
  });

  test('native worksheet print preserves a short custom spacer row', () {
    final sheet = SmlWorksheet(name: 'Rows', sheetId: 1)
      ..printArea = SmlRange.parse('A1:A3')
      ..pageSetup = SmlPageSetup();
    for (final (row, points) in [20.0, 2.25, 20.0].indexed) {
      sheet.rowHeights[row] = SmlWorksheet.rowHeightFromExcel(points);
    }
    sheet.cellA1('A1').value = 'Before';
    sheet.cellA1('A2').value = 'Clipped';
    sheet.cellA1('A3').value = 'After';
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    final text = PdfFile.open(
      OfficePrint.workbook(book, font: font),
    ).displayList(0).runs;
    final before = text.singleWhere((run) => run.text == 'Before');
    final after = text.singleWhere((run) => run.text == 'After');
    expect(after.y - before.y, closeTo(22, 0.01));
    expect(text.map((run) => run.text), isNot(contains('Clipped')));
  });

  test('print quantizes imported row heights before packing a page', () {
    for (final (height, expectedPages) in [(20.75, 1), (20.95, 2)]) {
      final sheet = SmlWorksheet(name: 'Rows', sheetId: 1)
        ..printArea = SmlRange.parse('A1:A3')
        ..pageSetup = SmlPageSetup();
      for (var row = 0; row < 3; row++) {
        sheet.rowHeights[row] = SmlWorksheet.rowHeightFromExcel(height);
        sheet.cell(SmlCellRef(0, row)).value = row;
      }
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
      );
      final pdf = OfficePrint.workbook(
        book,
        options: const PdfSheetPrintOptions(
          useWorksheetPageSetup: true,
          paperOverride: (width: 55, height: 81),
          marginOverride: 10,
        ),
      );
      expect(_pageCount(pdf), expectedPages);
      expect(
        SmlWorksheet.rowHeightToExcel(book.firstSheet.rowHeightAt(0)),
        closeTo(height, 0.001),
      );
    }
  });

  test(
    'XLSX print preserves an explicitly sized worksheet-wide row height',
    () {
      final sheet = SmlWorksheet(name: 'Rows', sheetId: 1)
        ..printArea = SmlRange.parse('A1:A3')
        ..pageSetup = SmlPageSetup(scale: 90)
        ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(20.75)
        ..importedDefaultRowHeightIsCustom = true;
      for (var row = 0; row < 3; row++) {
        sheet.rowHeights[row] = SmlWorksheet.rowHeightFromExcel(20.75);
        sheet.cell(SmlCellRef(0, row)).value = row;
      }
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
      );
      expect(book.firstSheet.importedDefaultRowHeightIsCustom, isTrue);
      final pdf = OfficePrint.workbook(
        book,
        options: const PdfSheetPrintOptions(
          useWorksheetPageSetup: true,
          paperOverride: (width: 55, height: 75),
          marginOverride: 10,
        ),
      );
      // Three 20.75pt rows at 90% need 56.025pt. Flooring the rows first
      // would fit all three within 55pt and lose the continuation page.
      expect(_pageCount(pdf), 2);
    },
  );

  test('print rounds an automatic worksheet default row height', () {
    final sheet = SmlWorksheet(name: 'Default rows', sheetId: 1)
      ..printArea = SmlRange.parse('A1:A4')
      ..pageSetup = SmlPageSetup()
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(12.8);
    for (var row = 0; row < 4; row++) {
      sheet.cell(SmlCellRef(0, row)).value = row;
    }
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    final pdf = OfficePrint.workbook(
      book,
      options: const PdfSheetPrintOptions(
        useWorksheetPageSetup: true,
        paperOverride: (width: 70, height: 81),
        marginOverride: 15,
      ),
    );
    expect(_pageCount(pdf), 2);
  });

  test('custom Arial print uses its native row heights and page bands', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="10"/><name val="Arial"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="3">
    <xf fontId="0" xfId="0"/>
    <xf fontId="0" xfId="0" applyAlignment="1"><alignment wrapText="1"/></xf>
    <xf fontId="0" xfId="0" applyAlignment="1"><alignment horizontal="center" vertical="center" wrapText="1"/></xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Rows', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9, marginTopIn: .75)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15.75)
      ..importedDefaultRowHeightIsCustom = true
      ..importRowHeight(
        1,
        SmlWorksheet.rowHeightFromExcel(15.75),
        automatic: false,
      )
      ..importRowHeight(2, SmlWorksheet.rowHeightFromExcel(42), automatic: true)
      ..cellA1('A1').value = 'First'
      ..cellA1('A2').value = 'Fixed'
      ..cellA1('A3').value = 'Wrapped row'
      ..cellA1('A4').value = 'Last';
    sheet.cellA1('B3')
      ..styleIndex = 1
      ..value = 'One\nTwo\nThree\nFour';
    final rich = SharedStringTable.parse('''
<sst xmlns="${OfficeNamespaces.x}"><si>
  <r><rPr><rFont val="Arial"/><sz val="11"/></rPr><t>Styled</t></r>
</si></sst>''');
    sheet.cellA1('B2')
      ..value = rich[0]
      ..sourceRichString = rich.richAt(0);
    sheet.cellA1('C1')
      ..value = 'Center'
      ..horizontalAlign = SmlHAlign.center;
    sheet.cellA1('C2')
      ..value = 'Cen\nter\n'
      ..horizontalAlign = SmlHAlign.center;
    sheet.importRowHeight(
      4,
      SmlWorksheet.rowHeightFromExcel(15.75),
      automatic: false,
    );
    sheet.cellA1('A5')
      ..styleIndex = 2
      ..fontSize = 10
      ..horizontalAlign = SmlHAlign.center
      ..wrapText = true
      ..hyperlink = 'https://example.invalid/'
      ..value = 'Link\nName\nTail';
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final runs = PdfFile.open(OfficePrint.workbook(book)).displayList(0).runs;
    double top(String label) => runs.singleWhere((run) => run.text == label).y;
    expect(top('Fixed') - top('First'), closeTo(15, .001));
    expect(top('Last') - top('Fixed'), closeTo(57, .001));
    // Two rows at 15 points, a four-point baseline inset and 11-point type.
    expect(top('Styled'), closeTo(54 + 30 - 4 - 11, .001));
    final centered = runs.where((run) => run.text == 'Center').toList();
    expect(centered, hasLength(2));
    expect(centered[0].x - centered[1].x, closeTo(3, .001));
    final link = book.firstSheet.cellA1('A5');
    expect(link.hyperlink, 'https://example.invalid/');
    expect(link.fontSize, 10);
    expect(book.styles!.verticalAlignAt(link.styleIndex), SmlVAlign.center);
    expect(top('L'), closeTo(54 + 15 + 15 + 42 + 15 + 6 - 10, .001));
    expect(book.firstSheet.authoredRowHeightAttribute(1), '15.75');
    expect(book.firstSheet.hasImportedAutomaticRowHeight(2), isTrue);

    book.firstSheet
      ..setColumnWidth(0, 400 * 4 / 3)
      ..setColumnWidth(1, 200 * 4 / 3)
      ..cellA1('B1').value = 'Next column'
      ..cellA1('A100').value = 'Last row';
    final bands = PdfFile.open(OfficePrint.workbook(book));
    expect(bands.pageCount, 6);
    expect(bands.displayList(2).plainText, 'Last row');
    expect(bands.displayList(5).plainText, isEmpty);
  });

  test('clipped Arial print labels truncate the signed text origin', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="10"/><name val="Arial"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1">
    <xf fontId="0" xfId="0" applyAlignment="1">
      <alignment horizontal="center" vertical="center"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Labels', sheetId: 1)
      ..pageSetup = SmlPageSetup(marginLeftIn: 0.7, marginTopIn: 0.75)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15.75)
      ..importedDefaultRowHeightIsCustom = true
      ..setColumnWidth(0, 112)
      ..setColumnWidth(1, 112);
    for (final col in [0, 1]) {
      sheet.cell(SmlCellRef(col, 0))
        ..value = 'MMMMMMMMMMMM\nMMMMMMMMMMMM'
        ..fontSize = 10
        ..horizontalAlign = SmlHAlign.center;
    }
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final commands = _inflated(OfficePrint.workbook(book)).join();
    final clippedRuns = RegExp(
      r'(\d+) 55 \d+ 13 re\nW n\n([\s\S]*?)\nQ\n',
    ).allMatches(commands).toList();
    expect(clippedRuns.map((match) => match[1]), ['51', '135']);
    final glyphStart = RegExp(r'1 0 0 -1 ([\d.]+) [\d.]+ Tm');
    // The full label origins are -4.5 and 79.5 before truncation.
    // The seventh glyph is the first with ink inside each cell's clip.
    expect(clippedRuns.map((match) => glyphStart.firstMatch(match[2]!)![1]), [
      '44',
      '127',
    ]);
  });

  test('custom Arial print fits centered wraps before rounding advances', () {
    final face =
        _tryPath('/System/Library/Fonts/Supplemental/Arial.ttf') ?? font;
    if (face == null) return;
    final fonts = OfficeFontSet(
      primary: face,
      faces: [OfficeFontFace(font: face, family: 'Arial')],
    );
    final metrics = FontMetrics(font: face, fontSizePoints: 10);
    final letter = 'abcdefghijklmnoprstuvwxyz'.runes.firstWhere((cp) {
      final width = metrics.characterWidth(cp);
      return width.round() - width >= .2;
    });
    final head = '${String.fromCharCodes(List.filled(36, letter))}-';
    const tail = 'continues here';
    final roundedWidth = head.runes
        .map((cp) => metrics.characterWidth(cp).round())
        .reduce((a, b) => a + b);
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="10"/><name val="Arial"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0" xfId="0"/>
    <xf fontId="0" xfId="0" applyAlignment="1">
      <alignment horizontal="center" vertical="center" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Wrap', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9, marginTopIn: .75)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15.75)
      ..importedDefaultRowHeightIsCustom = true
      ..setColumnWidth(0, (roundedWidth + 1) * 4 / 3)
      ..importRowHeight(
        0,
        SmlWorksheet.rowHeightFromExcel(42),
        automatic: false,
      );
    sheet.cellA1('A1')
      ..styleIndex = 1
      ..fontSize = 10
      ..horizontalAlign = SmlHAlign.center
      ..wrapText = true
      ..value = 'Heading\n$head$tail';
    final book = SmlWorkbook(sheets: [sheet], styles: styles);
    final output = PdfFile.open(OfficePrint.workbook(book, fonts: fonts));
    final lines = <double, StringBuffer>{};
    for (final mark in output.displayList(0).runs) {
      lines.putIfAbsent(mark.y, StringBuffer.new).write(mark.text);
    }
    expect(lines.values.map((line) => line.toString()), [
      'Heading',
      head,
      tail,
    ]);
  });

  test('the fixed-height worksheet link can wrap at the trailing hyphen', () {
    final face =
        _tryPath('/System/Library/Fonts/Supplemental/Arial.ttf') ?? font;
    if (face == null) return;
    final fonts = OfficeFontSet(
      primary: face,
      faces: [OfficeFontFace(font: face, family: 'Arial')],
    );
    final metrics = FontMetrics(font: face, fontSizePoints: 10);
    const firstLine = 'cable-with-adapter-';
    final roundedWidth = firstLine.runes
        .map((cp) => metrics.characterWidth(cp).round())
        .reduce((a, b) => a + b);
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="10"/><name val="Arial"/></font>
    <font><u/><sz val="10"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0" xfId="0"/>
    <xf fontId="1" xfId="0" applyFont="1" applyAlignment="1">
      <alignment horizontal="center" vertical="center" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Links', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9, marginTopIn: .75)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15.75)
      ..importedDefaultRowHeightIsCustom = true
      ..setColumnWidth(0, (roundedWidth + 2) * 4 / 3)
      ..importRowHeight(
        0,
        SmlWorksheet.rowHeightFromExcel(15.75),
        automatic: false,
      );
    sheet.cellA1('A1')
      ..styleIndex = 1
      ..fontSize = 10
      ..horizontalAlign = SmlHAlign.center
      ..wrapText = true
      ..hyperlink = 'https://example.invalid/'
      ..value = '${firstLine}connector';
    final book = SmlWorkbook(sheets: [sheet], styles: styles);
    final output = PdfFile.open(OfficePrint.workbook(book, fonts: fonts));
    final runs = output.displayList(0).runs;
    expect(
      runs.where((run) => run.y == runs.first.y).map((run) => run.text).join(),
      firstLine,
    );
  });

  test('Calibri screen row heights are projected to whole print points', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1">
    <xf fontId="0" xfId="0" applyAlignment="1"><alignment vertical="top"/></xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Rows', sheetId: 1)
      ..printArea = SmlRange.parse('A1:A8')
      ..pageSetup = SmlPageSetup()
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(14.95);
    const rows = [16.55, 16.0, 17.0, 30.0, 31.0, 64.55, 71.5];
    for (final (row, height) in rows.indexed) {
      sheet.importRowHeight(
        row,
        SmlWorksheet.rowHeightFromExcel(height),
        automatic: row == 0,
      );
    }
    for (var row = 0; row <= rows.length; row++) {
      sheet.cell(SmlCellRef(0, row)).value = 'X';
    }
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final runs = PdfFile.open(OfficePrint.workbook(book)).displayList(0).runs;
    expect(runs, hasLength(rows.length + 1));
    const expected = [15, 15, 15, 28, 29, 60, 66];
    for (final (row, height) in expected.indexed) {
      expect(runs[row + 1].y - runs[row].y, closeTo(height, 0.01));
    }

    book.firstSheet
      ..hasImportedWorksheetView = true
      ..importDefaultColumnWidth(baseCharacters: 10)
      ..importRowHeight(
        0,
        SmlWorksheet.rowHeightFromExcel(29.9),
        automatic: true,
      );
    final cachedRuns = PdfFile.open(
      OfficePrint.workbook(book),
    ).displayList(0).runs;
    expect(cachedRuns[1].y - cachedRuns[0].y, closeTo(29, .01));
    expect(cachedRuns[2].y - cachedRuns[1].y, closeTo(expected[1], .01));

    book.firstSheet.cellA1('A1').wrapText = true;
    book.firstSheet.cellA1('A2').wrapText = true;
    final fittedRuns = PdfFile.open(
      OfficePrint.workbook(book),
    ).displayList(0).runs;
    expect(fittedRuns[1].y - fittedRuns[0].y, closeTo(15, .01));
    expect(book.firstSheet.hasImportedAutomaticRowHeight(0), isTrue);

    book.firstSheet
      ..printArea = SmlRange.parse('A1:B8')
      ..importColumnWidth(1, 10)
      ..importManualPageBreak(1, rows: false);
    final number = book.firstSheet.cellA1('B1')..wrapText = true;
    double rowAdvance() {
      final rows = PdfFile.open(OfficePrint.workbook(book)).displayList(0).runs;
      return rows[1].y - rows[0].y;
    }

    number.value = 123;
    expect(rowAdvance(), closeTo(15, .01));
    number.value = 123456789012;
    expect(rowAdvance(), closeTo(29, .01));
  });

  test('wrapped text in another column band grows automatic print rows', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0" xfId="0" applyAlignment="1"><alignment vertical="top"/></xf>
    <xf fontId="0" xfId="0" applyAlignment="1">
      <alignment vertical="top" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Bands', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..printArea = SmlRange.parse('A1:B4')
      ..hasImportedWorksheetView = true
      ..importDefaultColumnWidth(baseCharacters: 10)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(14.95)
      ..importColumnWidth(0, 30)
      ..importManualPageBreak(1, rows: false)
      ..importColumnWidth(1, 10)
      ..importRowHeight(
        1,
        SmlWorksheet.rowHeightFromExcel(29.9),
        automatic: true,
      )
      ..importRowHeight(
        2,
        SmlWorksheet.rowHeightFromExcel(29.9),
        automatic: false,
      );
    for (var row = 0; row < 4; row++) {
      sheet.cell(SmlCellRef(0, row)).value = 'Row ${row + 1}';
    }
    for (var row = 0; row < 3; row++) {
      sheet.cell(SmlCellRef(1, row))
        ..styleIndex = 1
        ..wrapText = true
        ..value = 'ABCD-EFGH-IJKL-MNOP';
    }

    final workbook = SmlWorkbook(sheets: [sheet], styles: styles);
    final pdf = PdfFile.open(OfficePrint.workbook(workbook));
    expect(pdf.pageCount, 2);
    final runs = pdf.displayList(0).runs;
    expect(runs.map((run) => run.text), ['Row 1', 'Row 2', 'Row 3', 'Row 4']);
    final advances = [
      for (var row = 0; row < 3; row++) runs[row + 1].y - runs[row].y,
    ];
    expect(advances[0], greaterThan(29.9));
    expect(advances[1], closeTo(advances[0], .01));
    expect(advances[2], closeTo(27, .01));
    expect(sheet.rowHeights.containsKey(0), isFalse);
    expect(
      sheet.rowHeightAt(1),
      closeTo(SmlWorksheet.rowHeightFromExcel(29.9), .01),
    );
    expect(sheet.hasImportedAutomaticRowHeight(1), isTrue);

    sheet.columnWidths.remove(1);
    sheet.importDefaultColumnWidth(excelWidth: 10, baseCharacters: 10);
    sheet.cellA1('B2').value = 'First line with more words to print';
    final inherited = PdfFile.open(OfficePrint.workbook(workbook));
    final inheritedRuns = inherited.displayList(0).runs;
    expect(inherited.pageCount, 2);
    expect(inheritedRuns[2].y - inheritedRuns[1].y, greaterThan(29.9));
    expect(inheritedRuns[3].y - inheritedRuns[2].y, closeTo(27, .01));
  });

  test('fixed print rows bottom-align and clip wrapped Arial notes', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="9"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0" xfId="0"/>
    <xf fontId="1" xfId="0" applyFont="1" applyAlignment="1">
      <alignment wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Notes', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9, marginTopIn: .75)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(14.95)
      ..setColumnWidth(0, 360)
      ..importRowHeight(
        0,
        SmlWorksheet.rowHeightFromExcel(34),
        automatic: false,
      )
      ..importRowHeight(
        1,
        SmlWorksheet.rowHeightFromExcel(54),
        automatic: false,
      );
    sheet.cellA1('A1')
      ..styleIndex = 1
      ..fontSize = 9
      ..value = 'A\nB\nC\nD\nE';
    sheet.cellA1('A2')
      ..styleIndex = 1
      ..fontSize = 9
      ..value = 'F\nG';
    final workbook = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final imported = workbook.firstSheet
      ..hasImportedWorksheetView = true
      ..importDefaultColumnWidth(baseCharacters: 10);
    for (final implicitSetup in [false, true]) {
      imported.pageSetup!.importedWithoutPageSetup = implicitSetup;
      final pdf = PdfFile.open(OfficePrint.workbook(workbook, font: font));
      final runs = pdf.displayList(0).runs;
      expect(runs.map((run) => run.text), ['A', 'B', 'C', 'F', 'G']);
      expect(runs[1].y - runs[0].y, closeTo(12, .01));
      expect(runs[2].y - runs[1].y, closeTo(12, .01));
      expect(runs.last.y - runs[2].y, closeTo(50, .01));
      expect(runs.last.y - runs[3].y, closeTo(12, .01));
    }
  });

  test('scaled Arial print keeps the opening lines of a fixed-height note', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="10"/><name val="Arial"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="0" applyAlignment="1"><alignment wrapText="1"/></xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Notes', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9, scale: 70)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(13.2)
      ..setColumnWidth(0, 360)
      ..importRowHeight(
        0,
        SmlWorksheet.rowHeightFromExcel(34),
        automatic: false,
      );
    sheet.row(0).nativeBaselineDescentPx = .25;
    sheet.cellA1('A1')
      ..styleIndex = 1
      ..fontSize = 10
      ..wrapText = true
      ..value = 'A\nB\nC\nD\nE';
    final workbook = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final pdf = PdfFile.open(OfficePrint.workbook(workbook, font: font));
    final runs = pdf.displayList(0).runs;
    expect(runs.map((run) => run.text), ['A', 'B', 'C']);
    expect(runs[1].y - runs[0].y, closeTo(13 * .7, .01));
    expect(runs[2].y - runs[1].y, closeTo(13 * .7, .01));
  });

  test('fractional Arial row caches retain the native printer line pitch', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="10"/><name val="Arial"/></font>
    <font><sz val="11"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="1" applyFont="1"/>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');

    double markerDistance({required bool scaled}) {
      final sheet = SmlWorksheet(name: 'Rows', sheetId: 1)
        ..pageSetup = SmlPageSetup(paperSize: 9, scale: scaled ? 70 : 100)
        ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(13.2)
        ..printArea = SmlRange.parse('A1:B3');
      sheet.cellA1('A1')
        ..value = 'First'
        ..fontSize = 10;
      sheet.cellA1('A3')
        ..value = 'Last'
        ..fontSize = 10;
      if (!scaled) {
        sheet.cellA1('A2')
          ..value = 1
          ..fontSize = 10;
        sheet.cellA1('B2')
          ..styleIndex = 1
          ..fontSize = 11;
      }
      sheet.importRowHeight(
        1,
        SmlWorksheet.rowHeightFromExcel(scaled ? 12.45 : 13.8),
        automatic: true,
      );
      sheet.row(1).nativeBaselineDescentPx = .25;
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      );
      final runs = PdfFile.open(
        OfficePrint.workbook(book, font: font),
      ).displayList(0).runs;
      return runs.last.y - runs.first.y;
    }

    expect(markerDistance(scaled: false), closeTo(27, .01));
    expect(markerDistance(scaled: true), closeTo(26 * .7, .01));
  });

  test('scaled Arial and Calibri grids print default rows at 15 points', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="10"/><name val="Arial"/></font>
    <font><sz val="11"/><name val="Calibri"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="1" applyFont="1"/>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Mixed grid', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9, scale: 70)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(14.4)
      ..setColumnWidth(0, 120)
      ..setColumnWidth(1, 120);
    for (final (row, label) in ['X', 'Y', 'Z'].indexed) {
      sheet.row(row).nativeBaselineDescentPx = .3;
      sheet.cell(SmlCellRef(0, row))
        ..styleIndex = 0
        ..fontSize = 10
        ..value = label;
      if (row != 1) {
        sheet.cell(SmlCellRef(1, row))
          ..styleIndex = 1
          ..value = row + 1;
      }
    }
    sheet.importRowHeight(
      1,
      SmlWorksheet.rowHeightFromExcel(26.4),
      automatic: true,
    );
    sheet.row(1).nativeLayout = (
      styleIndex: 0,
      customFormat: true,
      thickTop: false,
      thickBottom: false,
    );
    final workbook = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final pdf = PdfFile.open(OfficePrint.workbook(workbook, font: font));
    final marks = {
      for (final mark in pdf.displayList(0).ops.whereType<PdfDrawText>())
        mark.text: mark.y,
    };
    expect(marks['Y']! - marks['X']!, closeTo(28 * .7, .01));
    expect(marks['Z']! - marks['Y']!, closeTo(15 * .7, .01));
  });

  test('width-fitted chart anchors use the projected Calibri print grid', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Drawing', sheetId: 1)
      ..pageSetup = SmlPageSetup(
        fitToPage: true,
        fitToHeight: 0,
        marginTopIn: .97,
        marginLeftIn: .75,
      )
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(14.95)
      ..setColumnWidth(0, 960)
      ..importRowHeight(
        0,
        SmlWorksheet.rowHeightFromExcel(16.55),
        automatic: true,
      );
    sheet.cellA1('A1').value = 'Title';
    sheet.drawings.add(
      SmlDrawing(
        col: 0,
        row: 1,
        offsetY: 10,
        importedEndMarker: (col: 0, row: 6, colEmu: 2540000, rowEmu: 0),
        visual: OfficeVisual(
          kind: OfficeVisualKind.chartPie,
          title: 'Chart',
          points: [ChartPoint(label: 'A', value: 1)],
        ),
      ),
    );
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final anchor = RegExp(
      r'([\d.]+) 0 0 \1 ([\d.]+) ([\d.]+) cm\s+1 1 1 rg\s+0 0 [\d.]+ [\d.]+ re',
    );
    RegExpMatch chartOrigin() =>
        anchor.firstMatch(_inflated(OfficePrint.workbook(book)).join())!;
    final origin = chartOrigin();
    final scale = double.parse(origin[1]!);
    expect(scale, lessThan(1));
    expect(
      double.parse(origin[2]!),
      closeTo(((54 / scale).ceil() - 1) * scale, .005),
    );
    // The first printed row is 15 points, the 7.5-point marker projects
    // to 6.5 points, and drawings start one point before the grid.
    expect(
      double.parse(origin[3]!),
      closeTo(((69 / scale).ceil() + 15 + 6.5 - 1) * scale, .005),
    );
    book.firstSheet.pageSetup!
      ..fitToPage = false
      ..scale = (scale * 100).round();
    expect(chartOrigin().groups([1, 2, 3]), origin.groups([1, 2, 3]));
  });

  test(
    'worksheet pie paths are outside the PDF title and label text objects',
    () {
      final face = SfntFont.parse(
        File(
          '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
        ).readAsBytesSync(),
      );
      final sheet = SmlWorksheet(name: 'Drawing', sheetId: 1)
        ..drawings.add(
          SmlDrawing(
            col: 0,
            row: 0,
            visual: OfficeVisual(
              kind: OfficeVisualKind.chartPie,
              title: 'Market share',
              width: 240,
              height: 160,
              chart: ChartDisplay(
                spreadsheetPieLayout: true,
                showPercent: true,
                dataLabelSize: 10,
                dataLabelFamily: 'Calibri',
                titleBold: false,
              ),
              points: [
                ChartPoint(label: 'A', value: 3, color: 'C0504D'),
                ChartPoint(label: 'B', value: 1, color: '9BBB59'),
              ],
            ),
          ),
        );
      final bytes = OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet]),
        fonts: OfficeFontSet(
          primary: face,
          faces: [OfficeFontFace(font: face, family: 'Calibri')],
        ),
      );
      final content = _inflated(bytes).join();
      final textObjects = RegExp(r'^BT\n([\s\S]*?)^ET$', multiLine: true);
      final curve = RegExp(r' c$', multiLine: true);
      expect(textObjects.allMatches(content), hasLength(greaterThan(1)));
      expect(curve.allMatches(content), isNotEmpty);
      expect(
        curve.allMatches(content.replaceAll(textObjects, '')),
        hasLength(curve.allMatches(content).length),
      );
      expect(
        content,
        matches(RegExp(r'^[-\d. ]+\.\d{5} [-\d. ]+ c$', multiLine: true)),
      );
      final page = PdfFile.open(bytes).displayList(0);
      expect(page.plainText, contains('Market share'));
      expect(page.plainText, contains('75%'));
      final glyphs = page.ops
          .whereType<PdfDrawText>()
          .where((glyph) => glyph.color == 0xFF000000)
          .toList();
      final firstDigit = glyphs.indexWhere((glyph) => glyph.text == '7');
      expect(firstDigit, isNonNegative);
      expect(glyphs[firstDigit + 1].text, '5');
      expect(glyphs[firstDigit + 2].text, '%');
      final digitAdvance = FontMetrics(
        font: face,
        fontSizePoints: 10,
      ).characterWidth(0x37).roundToDouble();
      expect(
        glyphs[firstDigit + 1].x - glyphs[firstDigit].x,
        closeTo(digitAdvance, .001),
      );
      expect(
        glyphs[firstDigit + 2].x - glyphs[firstDigit + 1].x,
        closeTo(digitAdvance, .001),
      );
    },
  );

  test('worksheet line stroke is outside title text', () {
    final sheet = SmlWorksheet(name: 'Drawing', sheetId: 1)
      ..drawings.add(
        SmlDrawing(
          col: 0,
          row: 0,
          visual: OfficeVisual(
            kind: OfficeVisualKind.chartLine,
            title: 'Monthly totals',
            width: 240,
            height: 160,
            points: [
              ChartPoint(label: 'A', value: 3, color: 'C0504D'),
              ChartPoint(label: 'B', value: 1, color: 'C0504D'),
            ],
          ),
        ),
      );
    final bytes = OfficePrint.workbook(SmlWorkbook(sheets: [sheet]));
    final content = _inflated(bytes).single;
    expect(
      content,
      matches(
        RegExp(r'^ET\n0\.753 0\.314 0\.302 RG\n1\.400 w\n', multiLine: true),
      ),
    );
    expect(
      PdfFile.open(bytes).displayList(0).plainText,
      contains('Monthly totals'),
    );
  });

  test('11-point Carlito uses a 14-point automatic print row', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Carlito"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Rows', sheetId: 1)
      ..printArea = SmlRange.parse('A1:A4')
      ..pageSetup = SmlPageSetup()
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
      ..setRowHeight(2, SmlWorksheet.rowHeightFromExcel(20));
    for (final (row, text) in ['W', 'X', 'Y', 'Z'].indexed) {
      sheet.cell(SmlCellRef(0, row)).value = text;
    }
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final runs = PdfFile.open(OfficePrint.workbook(book)).displayList(0).runs;
    expect(runs.map((run) => run.text), ['W', 'X', 'Y', 'Z']);
    expect(runs[1].y - runs[0].y, closeTo(14, 0.01));
    expect(runs[3].y - runs[2].y, closeTo(14, 0.01));
    expect(runs[2].y - runs[1].y, closeTo(20, 0.01));
  });

  test('inferred native print areas retain the leading worksheet space', () {
    final sheet = SmlWorksheet(name: 'Leading space', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15);
    sheet.setColumnWidth(0, 80);
    sheet.cellA1('B3').value = 'X';
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );

    PdfTextRun renderMarker() => PdfFile.open(
      OfficePrint.workbook(book),
    ).displayList(0).runs.singleWhere((run) => run.text == 'X');

    final inferred = renderMarker();
    book.firstSheet.printArea = SmlRange.parse('B3');
    final explicit = renderMarker();
    expect(inferred.x - explicit.x, closeTo(60, 1));
    expect(inferred.y - explicit.y, closeTo(30, 0.01));
  });

  test('formatted rows retain a chart frame at an inferred print break', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2"><xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="0" applyAlignment="1"><alignment wrapText="1"/></xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Chart bands', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..importManualPageBreak(3, rows: true);
    sheet.cellA1('A1').value = 'Heading';
    final blank = sheet.cellA1('A4')..styleIndex = 1;
    sheet.importRowHeight(
      3,
      SmlWorksheet.rowHeightFromExcel(22),
      automatic: false,
      authoredAttribute: '22',
    );
    sheet.drawings.add(
      SmlDrawing(
        col: 0,
        row: 1,
        importedEndMarker: (col: 2, row: 3, colEmu: 0, rowEmu: 0),
        visual: OfficeVisual(
          kind: OfficeVisualKind.chartBar,
          title: 'Bars',
          importedBarChart: OfficeBarChart(
            categories: const ['April'],
            series: const [
              ChartSeries(
                name: 'Plan',
                points: [ChartPoint(label: 'April', value: 10, x: 0)],
              ),
              ChartSeries(
                name: 'Actual',
                points: [ChartPoint(label: 'April', value: 12, x: 0)],
              ),
            ],
            gapWidth: 1.5,
            reverseCategories: true,
            axisFormat: '0',
            categoryGridlines: false,
            valueGridlines: false,
            locale: 'en_US',
          ),
        ),
      ),
    );
    final book = SmlWorkbook(sheets: [sheet], styles: styles);
    Uint8List printWorkbook() => OfficePrint.workbook(book);

    final pdf = PdfFile.open(printWorkbook());
    expect(pdf.pageCount, 2);
    final continuation = String.fromCharCodes(
      pdf.store.streamBytes(pdf.pageDict(1)['Contents'])!,
    );
    expect(
      continuation,
      matches(r'0\.851 0\.851 0\.851 rg\n[^\n]+ 0\.500 re\nf'),
    );
    expect(pdf.displayList(1).runs, isEmpty);

    sheet.printArea = SmlRange.parse('A1:B3');
    expect(_pageCount(printWorkbook()), 1);
    sheet.printArea = null;
    blank.styleIndex = 0;
    expect(_pageCount(printWorkbook()), 1);
  });

  test('native print uses worksheet defaults for automatic row heights', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="3">
    <font><sz val="12"/><name val="Aptos Narrow"/></font>
    <font><sz val="11"/><name val="Liberation Sans"/></font>
    <font><sz val="11"/><name val="Arial Narrow"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="3"><xf xfId="0" fontId="0"/><xf xfId="0" fontId="1" applyFont="1"/><xf xfId="0" fontId="2" applyFont="1"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Default rows', sheetId: 1)
      ..printArea = SmlRange.parse('A1:A2')
      ..pageSetup = SmlPageSetup()
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(16);
    sheet.cellA1('A1').value = 'X';
    sheet.cellA1('A2').value = 'X';
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    expect(
      SmlWorksheet.rowHeightToExcel(
        book.firstSheet.effectiveDefaultRowHeightPx,
      ),
      closeTo(16, 0.01),
    );

    final columnFace = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final fonts = OfficeFontSet(
      faces: [
        OfficeFontFace(font: columnFace, family: 'Liberation Sans'),
        OfficeFontFace(font: columnFace, family: 'Arial Narrow'),
      ],
    );
    double rowGap() {
      final pdf = PdfFile.open(OfficePrint.workbook(book, fonts: fonts));
      final marks = pdf
          .displayList(0)
          .runs
          .where((r) => r.text == 'X')
          .toList();
      return marks[1].y - marks[0].y;
    }

    expect(rowGap(), closeTo(15, 0.01));
    const columnStyle = {'style': '1'};
    final columns = book.firstSheet.columnProperties;
    columns[0] = columnStyle;
    expect(rowGap(), closeTo(15, 0.01));
    for (var col = 1; col < SmlWorksheet.excelColumnCount; col++) {
      columns[col] = columnStyle;
    }
    expect(rowGap(), closeTo(13, 0.01));

    book.firstSheet.importedDefaultRowHeightIsCustom = true;
    expect(rowGap(), closeTo(16, 0.01));

    book.firstSheet
      ..importedDefaultRowHeightIsCustom = false
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(16.5);
    columns.updateAll((_, _) => const {'style': '2'});
    expect(rowGap(), closeTo(14, 0.01));
    book.firstSheet.importedDefaultRowHeightIsCustom = true;
    expect(rowGap(), closeTo(16.5, 0.01));
  });

  test('automatic Calibri print rows grow for Arial Unicode MS styles', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="3">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="10"/><name val="Arial Unicode MS"/></font>
    <font><sz val="12"/><name val="Arial Unicode MS"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="3">
    <xf xfId="0" fontId="0" applyAlignment="1"><alignment vertical="top"/></xf>
    <xf xfId="0" fontId="1" applyFont="1"/>
    <xf xfId="0" fontId="2" applyFont="1"/>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Automatic rows', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
      ..setRowHeight(3, SmlWorksheet.rowHeightFromExcel(21));
    for (var row = 1; row <= 5; row++) {
      sheet.cellA1('A$row').value = 'X';
    }
    sheet.cellA1('B2')
      ..styleIndex = 1
      ..fontSize = 10
      ..value = 'Text';
    sheet.cellA1('B3')
      ..styleIndex = 2
      ..fontSize = 12;
    sheet.cellA1('B4')
      ..styleIndex = 2
      ..fontSize = 12
      ..value = 'Fixed';
    final workbook = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final rows = PdfFile.open(
      OfficePrint.workbook(workbook),
    ).displayList(0).runs.where((run) => run.text == 'X').toList();
    expect(rows, hasLength(5));
    expect(
      List.generate(4, (i) => rows[i + 1].y - rows[i].y),
      orderedEquals([14, 15, 16, 21].map((points) => closeTo(points, 0.01))),
    );
    expect(workbook.firstSheet.rowHeights.keys, [3]);
  });

  test('centered Arial Unicode MS labels use native horizontal advances', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="10"/><name val="Arial Unicode MS"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0"><alignment vertical="center"/></xf></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Labels', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9, marginLeftIn: .7)
      ..printArea = SmlRange.parse('A1')
      ..cellA1('A1').fontSize = 10
      ..cellA1('A1').value = 'AA';
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        fonts: OfficeFontSet(
          primary: face,
          faces: [OfficeFontFace(font: face, family: 'Arial Unicode MS')],
        ),
      ),
    );
    final glyphs = pdf
        .displayList(0)
        .ops
        .whereType<PdfDrawText>()
        .where((mark) => mark.text == 'A')
        .toList();
    expect(glyphs, hasLength(2));
    expect(glyphs.first.x, 53);
    expect(glyphs.last.x - glyphs.first.x, 7);
  });

  test('Calibri top-aligned labels retain native whole-point advances', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="0" applyAlignment="1"><alignment vertical="top"/></xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Top labels', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
      ..setColumnWidth(0, 250);
    const label = 'Abc:  Sender > Mark';
    sheet.cellA1('A1')
      ..styleIndex = 1
      ..value = label;
    sheet.cellA1('A2').value = label;
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final font = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final marks =
        PdfFile.open(
              OfficePrint.workbook(
                book,
                fonts: OfficeFontSet(
                  faces: [OfficeFontFace(font: font, family: 'Calibri')],
                ),
              ),
            )
            .displayList(0)
            .ops
            .whereType<PdfDrawText>()
            .where((mark) => mark.text == '>')
            .toList();
    expect(marks, hasLength(2));
    expect(marks[0].x, closeTo(marks[1].x, 0.001));
  });

  test('a Calibri wrap style reserves height for one printed line', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="3">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="0" applyAlignment="1"><alignment vertical="top"/></xf>
    <xf xfId="0" fontId="0" applyAlignment="1"><alignment wrapText="1"/></xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Wrap inset', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
      ..setColumnWidth(1, 150);
    for (var row = 1; row <= 4; row++) {
      sheet.cellA1('A$row')
        ..styleIndex = 1
        ..value = 'X';
    }
    sheet.cellA1('B1')
      ..styleIndex = 2
      ..wrapText = true
      ..value = 'Text';
    sheet.cellA1('B2')
      ..styleIndex = 2
      ..wrapText = true;
    sheet.cellA1('B3')
      ..styleIndex = 2
      ..wrapText = true
      ..value = 'More';
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final marks = PdfFile.open(
      OfficePrint.workbook(book),
    ).displayList(0).runs.where((run) => run.text == 'X').toList();
    expect(marks, hasLength(4));
    expect(
      List.generate(3, (i) => marks[i + 1].y - marks[i].y),
      orderedEquals([15, 14, 15].map((points) => closeTo(points, 0.01))),
    );
    expect(book.firstSheet.rowHeights, isEmpty);
  });

  test('print refits stale automatic heights for wrapped Calibri', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="10"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="5">
    <xf xfId="0" fontId="0" applyAlignment="1"><alignment vertical="top"/></xf>
    <xf xfId="0" fontId="0" applyAlignment="1"><alignment vertical="top" wrapText="1"/></xf>
    <xf xfId="0" fontId="0" applyAlignment="1"><alignment wrapText="1"/></xf>
    <xf xfId="0" fontId="1" applyFont="1" applyAlignment="1"><alignment vertical="center" wrapText="1"/></xf>
    <xf xfId="0" fontId="1" applyFont="1" applyAlignment="1"><alignment horizontal="left" vertical="top"/></xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Refitted rows', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
      ..importColumnWidth(0, 10)
      ..importColumnWidth(1, 60)
      ..importColumnWidth(2, 8);
    final nearFitLimit = List.filled(59, '0').join();
    for (final (row, value) in [
      'Single',
      'First\nSecond',
      'One\nTwo\nThree',
      'Fixed',
      nearFitLimit,
      '$nearFitLimit\n',
    ].indexed) {
      sheet.cellA1('A${row + 1}').value = 'X';
      sheet.cellA1('B${row + 1}')
        ..styleIndex = 1
        ..wrapText = true
        ..value = value;
    }
    for (final (offset, value) in [
      'Alpha\n\nGamma',
      nearFitLimit,
      '$nearFitLimit\n',
    ].indexed) {
      final row = offset + 7;
      sheet.cellA1('A$row').value = 'X';
      sheet.cellA1('B$row')
        ..styleIndex = 2
        ..wrapText = true
        ..value = value;
      sheet.importRowHeight(
        row - 1,
        SmlWorksheet.rowHeightFromExcel(80),
        automatic: true,
      );
    }
    sheet.cellA1('C7')
      ..styleIndex = 3
      ..fontFamily = 'Arial'
      ..fontSize = 10
      ..wrapText = true
      ..value = 'Center';
    for (final (offset, (top, bottom, value, style)) in [
      (false, true, 'single', 1),
      (false, true, 'first\nsecond', 1),
      (true, true, 'double\nedge', 1),
      (true, false, 'upper\nedge', 1),
      (false, true, 'lower\nzither', 2),
    ].indexed) {
      final row = offset + 10;
      sheet.row(row - 1).nativeLayout = (
        styleIndex: null,
        customFormat: false,
        thickTop: top,
        thickBottom: bottom,
      );
      sheet.cellA1('A$row').value = 'X';
      sheet.cellA1('B$row')
        ..styleIndex = style
        ..wrapText = true
        ..value = value;
      sheet.importRowHeight(
        row - 1,
        SmlWorksheet.rowHeightFromExcel(60.75),
        automatic: true,
      );
    }
    sheet.cellA1('A15').value = 'X';
    sheet.cellA1('C10')
      ..styleIndex = 4
      ..fontFamily = 'Arial'
      ..fontSize = 10
      ..value = 'QWW';
    sheet.row(3).nativeLayout = (
      styleIndex: null,
      customFormat: false,
      thickTop: false,
      thickBottom: true,
    );
    for (final (row, height) in [(0, 30), (1, 60), (2, 80)]) {
      sheet.importRowHeight(
        row,
        SmlWorksheet.rowHeightFromExcel(height.toDouble()),
        automatic: true,
      );
    }
    sheet.setRowHeight(3, SmlWorksheet.rowHeightFromExcel(70));
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    expect(book.firstSheet.cellA1('C7').fontSize, 10);
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final fonts = OfficeFontSet(
      faces: [
        OfficeFontFace(font: face, family: 'Calibri'),
        OfficeFontFace(font: face, family: 'Arial'),
      ],
    );
    final display = PdfFile.open(
      OfficePrint.workbook(book, fonts: fonts),
    ).displayList(0);
    final runs = display.runs;
    final markers = runs.where((run) => run.text == 'X').toList();
    expect(markers, hasLength(15));
    expect(
      List.generate(14, (i) => markers[i + 1].y - markers[i].y),
      orderedEquals(
        [
          15,
          29,
          44,
          70,
          29,
          44,
          44,
          29,
          44,
          15,
          30,
          31,
          30,
          30,
        ].map((points) => closeTo(points, 0.01)),
      ),
    );
    // The full label paints on one line in both rows. Only the auto-fit
    // calculation sees an extra wrapped line.
    final digits = runs.where((run) => run.text.contains('0')).toList();
    final digitBaselines = digits.map((run) => run.y).toSet().toList()..sort();
    expect(digitBaselines, hasLength(4));
    expect(digits.map((run) => run.text).join(), nearFitLimit * 4);
    final glyphs = display.ops.whereType<PdfDrawText>();
    final alpha = glyphs.singleWhere((glyph) => glyph.text == 'A');
    final gamma = glyphs.singleWhere((glyph) => glyph.text == 'G');
    expect(gamma.y - alpha.y, closeTo(28, 0.01));
    expect(markers[7].y - gamma.y, closeTo(14, 0.01));
    expect(markers[8].y - digitBaselines[2], closeTo(14, 0.01));
    // The final hard break reserves one advance below the visible label.
    expect(markers[9].y - digitBaselines[3], closeTo(28, 0.01));
    final arial = glyphs.singleWhere((glyph) => glyph.text == 'Q');
    final ws = glyphs.where((glyph) => glyph.text == 'W').toList();
    expect(arial.x - markers[9].x, closeTo(420, 0.01));
    expect(
      arial.y + arial.size,
      closeTo(markers[9].y + markers[9].height, 0.01),
    );
    expect(ws[1].x - ws[0].x, closeTo(9, 0.01));
    final lastBorderedBaseline = glyphs.singleWhere(
      (glyph) => glyph.text == 'z',
    );
    expect(markers.last.y - lastBorderedBaseline.y, closeTo(16, 0.01));
    for (final (row, height) in [(0, 30), (1, 60), (2, 80)]) {
      expect(book.firstSheet.hasImportedAutomaticRowHeight(row), isTrue);
      expect(
        SmlWorksheet.rowHeightToExcel(book.firstSheet.rowHeightAt(row)),
        closeTo(height, 0.01),
      );
    }
  });

  test('fixed Calibri row heights project from imported grid dimensions', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1">
    <xf xfId="0" fontId="0" applyAlignment="1"><alignment vertical="top"/></xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    const fixedHeights = [11.75, 15.85, 15.90, 20.25, 32.0, 55.5, 113.25];
    for (final (hasView, hasPageSetup, defaultHeight) in [
      (false, true, 15.0),
      (true, true, 15.0),
      (false, false, 15.0),
      (true, false, 14.949999809265137),
    ]) {
      final sheet = SmlWorksheet(name: 'Fixed sizes', sheetId: 1)
        ..pageSetup = SmlPageSetup(paperSize: 9)
        ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(
          defaultHeight,
        )
        ..hasImportedWorksheetView = hasView;
      if (defaultHeight < 15) {
        sheet.importDefaultColumnWidth(baseCharacters: 10);
      }
      for (final (row, height) in fixedHeights.indexed) {
        sheet.cell(SmlCellRef(0, row)).value = 'X';
        sheet.setRowHeight(row, SmlWorksheet.rowHeightFromExcel(height));
      }
      sheet.cell(SmlCellRef(0, fixedHeights.length)).value = 'X';
      final source = SheetSerializer().write(
        SmlWorkbook(sheets: [sheet], styles: styles),
      );
      if (!hasPageSetup) {
        final part = source.getPart('/xl/worksheets/sheet1.xml')!;
        part.writeText(
          part.readText().replaceFirst(RegExp(r'<pageSetup\b[^>]*/>'), ''),
        );
      }
      final book = SheetDeserializer().readBytes(source.save());
      expect(book.firstSheet.hasImportedWorksheetView, hasView);
      expect(
        book.firstSheet.pageSetup!.importedWithoutPageSetup,
        !hasPageSetup,
      );
      final marks = PdfFile.open(
        OfficePrint.workbook(book),
      ).displayList(0).runs.where((run) => run.text == 'X').toList();
      expect(marks, hasLength(fixedHeights.length + 1));
      final expected = switch ((hasView, hasPageSetup)) {
        (true, _) => [11, 14, 15, 19, 29, 51, 105],
        (false, true) => [11, 15, 15, 20, 32, 55, 113],
        (false, false) => [14, 19, 19, 25, 40, 69, 141],
      };
      expect(
        List.generate(
          fixedHeights.length,
          (row) => marks[row + 1].y - marks[row].y,
        ),
        orderedEquals(expected.map((height) => closeTo(height, 0.01))),
      );
      for (final (row, height) in fixedHeights.indexed) {
        expect(book.firstSheet.hasImportedAutomaticRowHeight(row), isFalse);
        expect(
          SmlWorksheet.rowHeightToExcel(book.firstSheet.rowHeightAt(row)),
          closeTo(height, 0.001),
        );
      }
    }
  });

  test('A4 print rounds custom Calibri row heights before scaling', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf xfId="0" fontId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    const stored = [null, 7.5, 13.5, 16.5, 20.25, 26.25, 39.0];
    const printed = [14, 7, 12, 15, 19, 24, 36];
    for (final (scale, orientation, top) in [
      (100, SmlPageOrientation.portrait, 56.0),
      (65, SmlPageOrientation.landscape, 56.55),
    ]) {
      final sheet = SmlWorksheet(name: 'Custom heights', sheetId: 1)
        ..pageSetup = SmlPageSetup(
          paperSize: 9,
          orientation: orientation,
          scale: scale,
          marginTopIn: 100 / 127,
        )
        ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
        ..importedDefaultRowHeightIsCustom = true
        ..importDefaultColumnWidth(baseCharacters: 10, excelWidth: 14.42578125);
      for (final (row, height) in stored.indexed) {
        if (height != null) {
          sheet.setRowHeight(row, SmlWorksheet.rowHeightFromExcel(height));
        }
        sheet.cell(SmlCellRef(0, row))
          ..value = row + 1
          ..fillRgb = '336699';
      }
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      );
      final pdf = PdfFile.open(OfficePrint.workbook(book));
      final fills = pdf
          .displayList(0)
          .ops
          .whereType<PdfFillPath>()
          .where((fill) => fill.color == 0xff336699)
          .toList();
      expect(fills, hasLength(stored.length));
      var expectedTop = top;
      for (final (row, fill) in fills.indexed) {
        final ys = fill.points
            .where((point) => point.kind != PdfPathKind.close)
            .map((point) => point.y);
        final height = printed[row] * scale / 100;
        expect(ys.reduce(math.min), closeTo(expectedTop, .01));
        expect(ys.reduce(math.max), closeTo(expectedTop + height, .01));
        expect(
          SmlWorksheet.rowHeightToExcel(book.firstSheet.rowHeightAt(row)),
          closeTo(stored[row] ?? 15, .001),
        );
        expectedTop += height;
      }
    }
  });

  test('Source Sans Pro print rows use the inherited compact pitch', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="9"/><name val="Source Sans Pro"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf xfId="0" fontId="0"/><xf xfId="0" fontId="1" applyFont="1"/>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Compact print rows', sheetId: 1)
      ..pageSetup = SmlPageSetup(
        paperSize: 9,
        orientation: SmlPageOrientation.landscape,
        scale: 37,
      )
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(12);
    const stored = [12.0, 24.0, 58.5, 12.75];
    sheet.importRowHeight(
      1,
      SmlWorksheet.rowHeightFromExcel(stored[1]),
      automatic: true,
    );
    sheet.setRowHeight(2, SmlWorksheet.rowHeightFromExcel(stored[2]));
    sheet.importRowHeight(
      3,
      SmlWorksheet.rowHeightFromExcel(stored[3]),
      automatic: true,
    );
    for (final (row, _) in stored.indexed) {
      sheet.row(row).nativeLayout = (
        styleIndex: 1,
        customFormat: true,
        thickTop: false,
        thickBottom: false,
      );
      sheet.cell(SmlCellRef(0, row))
        ..value = row + 1
        ..fillRgb = '336699';
    }
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final pdf = PdfFile.open(OfficePrint.workbook(book));
    final fills = pdf
        .displayList(0)
        .ops
        .whereType<PdfFillPath>()
        .where((fill) => fill.color == 0xff336699)
        .toList();
    expect(fills, hasLength(stored.length));
    for (final (row, fill) in fills.indexed) {
      final ys = fill.points
          .where((point) => point.kind != PdfPathKind.close)
          .map((point) => point.y);
      expect(
        ys.reduce(math.max) - ys.reduce(math.min),
        closeTo([10, 22, 54, 12][row] * .37, .001),
      );
      expect(
        SmlWorksheet.rowHeightToExcel(book.firstSheet.rowHeightAt(row)),
        closeTo(stored[row], .001),
      );
    }
  });

  test('scaled Source Sans labels align to the unscaled print grid', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="9"/><name val="Source Sans Pro"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="1" applyFont="1" applyAlignment="1">
      <alignment horizontal="left" vertical="center"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    const scale = .65;
    final sheet = SmlWorksheet(name: 'Labels', sheetId: 1)
      ..pageSetup = SmlPageSetup(
        paperSize: 9,
        orientation: SmlPageOrientation.landscape,
        scale: 65,
      )
      ..importDefaultColumnWidth(baseCharacters: 10, excelWidth: 14.42578125)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
      ..importedDefaultRowHeightIsCustom = true
      ..setRowHeight(0, SmlWorksheet.rowHeightFromExcel(13.5));
    sheet.cellA1('A1')
      ..value = 'WW'
      ..styleIndex = 1
      ..fontSize = 9
      ..horizontalAlign = SmlHAlign.left
      ..fillRgb = '336699';
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final font = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final fonts = OfficeFontSet(
      faces: [OfficeFontFace(font: font, family: 'Source Sans Pro')],
    );
    final ops = PdfFile.open(
      OfficePrint.workbook(book, fonts: fonts),
    ).displayList(0).ops;
    final marks = ops
        .whereType<PdfDrawText>()
        .where((op) => op.text == 'W')
        .toList();
    expect(marks, hasLength(2));
    final cell = ops
        .whereType<PdfFillPath>()
        .firstWhere((op) => op.color == 0xff336699)
        .points
        .first;
    expect(marks.first.x - cell.x, closeTo(scale, .001));
    expect(marks.first.y + marks.first.size - cell.y, closeTo(8 * scale, .001));
    expect(marks.last.x - marks.first.x, closeTo(8 * scale, .001));
  });

  test('scaled Source Sans headers use native style tokens and advances', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="9"/><name val="Source Sans Pro"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf xfId="0" fontId="0"/><xf xfId="0" fontId="1" applyFont="1"/>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Header', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9, scale: 37)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(12)
      ..headerFooter = SmlHeaderFooter();
    sheet.cellA1('A1').value = 'Body';
    final source = SheetSerializer().write(
      SmlWorkbook(sheets: [sheet], styles: styles),
    );
    final part = source.getPart('/xl/worksheets/sheet1.xml')!;
    part.writeText(
      part.readText().replaceFirst(
        '<sheetData',
        '<cols><col min="1" max="16384" style="1"/></cols><sheetData',
      ),
    );
    final book = SheetDeserializer().read(source);
    final fonts = OfficeFontSet(
      faces: [
        for (final (name, weight) in [('Regular', 400), ('Bold', 700)])
          OfficeFontFace(
            family: 'Source Sans Pro',
            font: SfntFont.parse(
              File(
                '../quds_office_editor/fonts/LiberationSans-$name.ttf',
              ).readAsBytesSync(),
            ),
            weight: weight,
          ),
      ],
    );
    Uint8List printWith(String style) {
      book.firstSheet.headerFooter = SmlHeaderFooter(
        headerCenter: '&"Source Sans Pro,$style"&14WWW',
      );
      return OfficePrint.workbook(book, fonts: fonts);
    }

    final localized = printWith('Fett');
    expect(localized, printWith('Regular'));
    expect(localized, isNot(printWith('Bold')));
    final marks = PdfFile.open(localized)
        .displayList(0)
        .ops
        .whereType<PdfDrawText>()
        .where((glyph) => glyph.text == 'W')
        .toList();
    expect(marks, hasLength(3));
    expect(marks[1].x - marks[0].x, closeTo(13 * .37, .001));
  });

  test('fitted portrait rows keep their cached whole-point heights', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Portrait', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9, fitToPage: true)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(14)
      ..setColumnWidth(0, 900);
    for (final (row, cell) in ['X', 'Y'].indexed) {
      sheet.importRowHeight(
        row,
        SmlWorksheet.rowHeightFromExcel(15.5),
        automatic: true,
      );
      sheet.row(row).nativeBaselineDescentPx = .35;
      sheet.cell(SmlCellRef(0, row)).value = cell;
    }
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        font: font,
      ),
    );
    final marks = pdf.displayList(0).ops.whereType<PdfDrawText>().toList();
    expect(marks.map((mark) => mark.text), ['X', 'Y']);
    final scale = marks.first.size / 11;
    expect(scale, lessThan(1));
    expect(marks.last.y - marks.first.y, closeTo(15 * scale, .001));
  });

  test('worksheet PDF rotates a centered merged label', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <cellStyleXfs count="1"><xf><alignment textRotation="90"/></xf></cellStyleXfs>
  <cellXfs count="2">
    <xf xfId="0" applyAlignment="1">
      <alignment horizontal="center" vertical="center" textRotation="90"/>
    </xf>
    <xf xfId="0" applyAlignment="0"><alignment textRotation="180"/></xf>
  </cellXfs>
</styleSheet>''');
    expect(styles.textRotationAt(0), 90);
    expect(styles.textRotationAt(1), 90);
    final sheet = SmlWorksheet(name: 'Rotated', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..setColumnWidth(0, 100)
      ..setRowHeight(0, 45)
      ..setRowHeight(1, 45);
    sheet.merges.add(SmlMerge.parse('A1:A2'));
    sheet.cellA1('A1')
      ..value = 'Up'
      ..horizontalAlign = SmlHAlign.center;
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        font: font,
      ),
    );
    final marks = pdf.displayList(0).ops.whereType<PdfDrawText>().toList();
    expect(marks.map((mark) => mark.text).join(), 'Up');
    expect(
      marks.map((mark) => mark.angle),
      everyElement(closeTo(-1.5708, .01)),
    );
  });

  test('continued rotated labels clip to whole-point native page rows', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1">
    <xf xfId="0" fontId="0" applyAlignment="1">
      <alignment horizontal="center" vertical="center" textRotation="90"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Rotated', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9, marginTopIn: 20 / 25.4)
      ..setColumnWidth(0, 100)
      ..setRowHeight(0, SmlWorksheet.rowHeightFromExcel(30))
      ..setRowHeight(1, SmlWorksheet.rowHeightFromExcel(30))
      ..importManualPageBreak(1, rows: true);
    sheet.merges.add(SmlMerge.parse('A1:A2'));
    sheet.cellA1('A1')
      ..value = 'Rotated label'
      ..horizontalAlign = SmlHAlign.center;
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        font: font,
      ),
    );
    expect(pdf.pageCount, 2);
    final stream = pdf.store.streamBytes(pdf.pageDict(0)['Contents'])!;
    final commands = String.fromCharCodes(stream);
    final clips = RegExp(
      r'^[-.0-9]+ ([-.0-9]+) [-.0-9]+ ([-.0-9]+) re\nW n',
      multiLine: true,
    ).allMatches(commands);
    expect(
      clips.where(
        (clip) =>
            clip[1] == '57' && (double.parse(clip[2]!) - 30).abs() <= .002,
      ),
      hasLength(2),
    );
    expect(commands, matches(r'1 0 0 1 [-.0-9]+ 86 cm\n0\.000 -1 1'));
  });

  test('wrapped text-format numbers use the automatic Calibri print pitch', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="0" numFmtId="49" applyNumberFormat="1" applyAlignment="1">
      <alignment wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Rows', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
      ..importRowHeight(
        1,
        SmlWorksheet.rowHeightFromExcel(14.45),
        automatic: true,
      )
      ..setRowHeight(5, SmlWorksheet.rowHeightFromExcel(17));
    for (final (row, label, value) in [
      (1, 'P', '402'),
      (2, 'Q', 402),
      (3, 'R', '402'),
      (4, 'S', 402),
      (5, 'T', '402'),
      (6, 'U', 402),
    ]) {
      sheet.cellA1('A$row').value = label;
      sheet.cellA1('B$row')
        ..value = value
        ..styleIndex = 1
        ..wrapText = true;
    }
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        font: font,
      ),
    );
    final marks = {
      for (final mark in pdf.displayList(0).ops.whereType<PdfDrawText>())
        mark.text: mark.y,
    };
    for (final (before, after, pitch) in [
      ('P', 'Q', 14),
      ('Q', 'R', 15),
      ('R', 'S', 14),
      ('S', 'T', 15),
      ('T', 'U', 17),
    ]) {
      expect(
        marks[after]! - marks[before]!,
        closeTo(pitch, .001),
        reason: after,
      );
    }
  });

  test('a rotated blank style preserves a cached Calibri print row', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="30"/><name val="Calibri"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf xfId="0" fontId="0" applyAlignment="1"><alignment vertical="top"/></xf>
    <xf xfId="0" fontId="1" applyFont="1" applyAlignment="1">
      <alignment horizontal="center" vertical="center" textRotation="90"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Rows', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
      ..importRowHeight(
        1,
        SmlWorksheet.rowHeightFromExcel(15.75),
        automatic: true,
      );
    sheet.row(1).nativeLayout = (
      styleIndex: null,
      customFormat: false,
      thickTop: false,
      thickBottom: true,
    );
    sheet.cellA1('A1').value = 'X';
    sheet.cellA1('A2').value = 'Y';
    sheet.cellA1('A3').value = 'Z';
    sheet.cellA1('B2')
      ..styleIndex = 1
      ..fontSize = 30;
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        font: font,
      ),
    );
    final marks = {
      for (final mark in pdf.displayList(0).ops.whereType<PdfDrawText>())
        mark.text: mark,
    };
    expect(marks['Z']!.y - marks['Y']!.y, closeTo(15, .001));
  });

  test('wide landscape fit uses the inherited Arial row pitch', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="13"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="3">
    <xf fontId="0" xfId="0"/>
    <xf fontId="1" xfId="0" applyFont="1" applyAlignment="1">
      <alignment vertical="top"/>
    </xf>
    <xf fontId="1" xfId="0" applyFont="1" applyAlignment="1">
      <alignment vertical="top" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Landscape', sheetId: 1)
      ..pageSetup = SmlPageSetup(
        paperSize: 9,
        orientation: SmlPageOrientation.landscape,
        fitToPage: true,
        fitToHeight: 0,
      )
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(16.5)
      ..printArea = SmlRange.parse('A1:C5');
    for (var col = 0; col < 3; col++) {
      sheet.setColumnWidth(col, 400);
    }
    (sheet.columnProperties[0] ??= {})['style'] = '1';
    sheet.importRowHeight(
      0,
      SmlWorksheet.rowHeightFromExcel(33),
      automatic: true,
    );
    sheet.setRowHeight(2, SmlWorksheet.rowHeightFromExcel(40));
    for (final (row, value) in ['A', 'B', 'C', 'D', 'E'].indexed) {
      sheet.cell(SmlCellRef(0, row))
        ..value = value
        ..fontSize = 13
        ..styleIndex = row == 1 ? 2 : 1
        ..wrapText = row == 1;
    }
    sheet.cellA1('B1')
      ..value = 'X\nY'
      ..fontSize = 13
      ..styleIndex = 2
      ..wrapText = true;
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        font: font,
      ),
    );
    final marks = {
      for (final mark in pdf.displayList(0).ops.whereType<PdfDrawText>())
        mark.text: mark,
    };
    expect(marks.keys, unorderedEquals(['A', 'B', 'C', 'D', 'E', 'X', 'Y']));
    final scale = marks['A']!.size / 13;
    expect(scale, lessThan(1));
    expect(scale * 100, closeTo((scale * 100).round(), .01));
    // Wrapped and unwrapped labels are vertically measured differently.
    expect(marks['C']!.y - marks['A']!.y, closeTo((33 + 16) * scale, .001));
    expect(marks['D']!.y - marks['C']!.y, closeTo(37 * scale, .001));
    expect(marks['E']!.y - marks['D']!.y, closeTo(15 * scale, .001));
    expect(marks['Y']!.y - marks['X']!.y, closeTo(16 * scale, .001));
  });

  test('fitted Calibri landscape projects rows, borders, and footer', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><i/><sz val="8"/><name val="Calibri"/></font>
  </fonts>
  <borders count="2"><border/><border><bottom style="thin"/></border></borders>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="5">
    <xf xfId="0" fontId="0" applyAlignment="1"><alignment vertical="top"/></xf>
    <xf xfId="0" fontId="0" borderId="1" applyBorder="1" applyAlignment="1">
      <alignment vertical="top"/>
    </xf>
    <xf xfId="0" fontId="1" applyFont="1" applyAlignment="1">
      <alignment vertical="top" wrapText="1"/>
    </xf>
    <xf xfId="0" fontId="0" applyAlignment="1">
      <alignment vertical="top" wrapText="1"/>
    </xf>
    <xf xfId="0" fontId="1" numFmtId="2" applyFont="1" applyNumberFormat="1"
        applyAlignment="1">
      <alignment horizontal="center" vertical="center"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Fitted rows', sheetId: 1)
      ..pageSetup = SmlPageSetup(
        paperSize: 9,
        orientation: SmlPageOrientation.landscape,
        fitToPage: true,
      )
      ..headerFooter = SmlHeaderFooter(footerLeft: '&8&F')
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
      ..setColumnWidth(0, 430)
      ..setColumnWidth(1, 430)
      ..setColumnWidth(2, 430)
      ..printArea = SmlRange.parse('A1:C10');
    for (final (row, screen, automatic) in [
      (0, 30.0, false),
      (1, 30.0, true),
      (2, 23.25, true),
      (3, 15.75, true),
      (7, 32.0, true),
      (8, 25.0, true),
    ]) {
      sheet.importRowHeight(
        row,
        SmlWorksheet.rowHeightFromExcel(screen),
        automatic: automatic,
      );
    }
    for (final row in [2, 3, 8]) {
      sheet.row(row).nativeLayout = (
        styleIndex: null,
        customFormat: false,
        thickTop: false,
        thickBottom: true,
      );
    }
    for (var row = 0; row < 7; row++) {
      sheet.cell(SmlCellRef(0, row))
        ..value = 'X'
        ..styleIndex = row == 4 ? 1 : 0;
    }
    sheet.cellA1('B3')
      ..value = 'A\nB'
      ..styleIndex = 2
      ..fontSize = 8;
    sheet.row(7).nativeBaselineDescentPx = .2;
    sheet.cellA1('A8')
      ..value = 'X'
      ..styleIndex = 0;
    sheet.cellA1('B8')
      ..value = 'C\nD'
      ..styleIndex = 3
      ..wrapText = true;
    sheet.cellA1('A9')
      ..value = 'X'
      ..styleIndex = 2
      ..fontSize = 8
      ..wrapText = true;
    sheet.cellA1('A10')
      ..value = 'X'
      ..styleIndex = 0;
    sheet.cellA1('C10')
      ..value = 1234.56
      ..styleIndex = 4
      ..fontSize = 8
      ..horizontalAlign = SmlHAlign.center;
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final pdf = PdfFile.open(
      OfficePrint.workbook(book, workbookFileName: 'Footer.xlsx'),
    );
    expect(pdf.pageCount, 1);
    final marks = pdf
        .displayList(0)
        .ops
        .whereType<PdfDrawText>()
        .where((mark) => mark.text == 'X')
        .toList();
    expect(marks, hasLength(10));
    final scale = marks.first.size / 11;
    expect(scale, closeTo(.75, .001));
    final filename = pdf
        .displayList(0)
        .ops
        .whereType<PdfDrawText>()
        .singleWhere((mark) => mark.text == 'F');
    final setup = book.firstSheet.pageSetup!;
    expect(
      filename.x,
      closeTo((setup.marginLeftIn * 72 / scale).ceil() * scale, .01),
    );
    final footerEdge = pdf.pageAt(0).height - setup.footerMarginIn * 72;
    expect(
      filename.y + filename.size,
      closeTo(((footerEdge / scale).floor() - 3) * scale, .01),
    );
    const heights = [28, 28, 24, 15, 13, 14, 14];
    for (final (index, height) in heights.indexed) {
      expect(marks[index + 1].y - marks[index].y, closeTo(height * scale, .01));
    }
    // Row 8 prints as two whole Calibri lines. Row 9 uses small captions
    // and projects its automatic height despite the medium bottom rule.
    expect(marks[9].y - marks[7].y, closeTo((28 + 23) * scale, .01));
    final amount = pdf
        .displayList(0)
        .ops
        .whereType<PdfDrawText>()
        .singleWhere((mark) => mark.text == '1');
    expect(amount.x / scale, closeTo((amount.x / scale).round(), .001));
  });

  for (final (titleHeight, otherHeight) in [(19.0, 16.0), (18.75, 15.75)]) {
    test(
      'Calibri projects short row caches and their border inset ($titleHeight)',
      () {
        final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="3">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="12"/><name val="Calibri"/></font>
    <font><sz val="14"/><name val="Calibri"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="3">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="1" applyFont="1"/>
    <xf xfId="0" fontId="2" applyFont="1"/>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
        final sheet = SmlWorksheet(name: 'Short rows', sheetId: 1)
          ..pageSetup = SmlPageSetup(paperSize: 9, marginTopIn: .787401575)
          ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15);
        for (final (row, label, style, size, height) in [
          (0, 'X', 2, 14.0, titleHeight),
          (1, 'Y', 1, 12.0, otherHeight),
          (2, 'Z', 0, 11.0, otherHeight),
        ]) {
          sheet.importRowHeight(
            row,
            SmlWorksheet.rowHeightFromExcel(height),
            automatic: true,
          );
          sheet.row(row).nativeBaselineDescentPx = .2;
          sheet.cellA1('A${row + 1}')
            ..value = label
            ..styleIndex = style
            ..fontSize = size;
        }
        sheet.row(2).nativeLayout = (
          styleIndex: null,
          customFormat: false,
          thickTop: false,
          thickBottom: true,
        );
        final font = SfntFont.parse(
          File(
            '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
          ).readAsBytesSync(),
        );
        final book = SmlWorkbook(sheets: [sheet], styles: styles);
        final bytes = OfficePrint.workbook(
          book,
          fonts: OfficeFontSet(
            faces: [OfficeFontFace(font: font, family: 'Calibri')],
          ),
        );
        final marks = PdfFile.open(
          bytes,
        ).displayList(0).ops.whereType<PdfDrawText>();
        expect(
          marks.map((mark) => mark.y + mark.size),
          orderedEquals([69, 85, 99]),
        );
      },
    );
  }

  test(
    'Calibri projects enlarged headings and centered text rows for print',
    () {
      final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="3">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="14"/><name val="Calibri"/></font>
    <font><sz val="16"/><name val="Calibri"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="5">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="1" applyFont="1"/>
    <xf xfId="0" fontId="2" applyFont="1"/>
    <xf xfId="0" fontId="0" applyAlignment="1">
      <alignment vertical="center" wrapText="1"/>
    </xf>
    <xf xfId="0" fontId="0" applyAlignment="1">
      <alignment vertical="center"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
      final sheet = SmlWorksheet(name: 'Checklist', sheetId: 1)
        ..pageSetup = SmlPageSetup(paperSize: 9, marginTopIn: .787401575)
        ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
        ..setColumnWidth(0, 130);
      for (final (row, label, style, size, height) in [
        (0, 'X', 2, 16.0, 21.0),
        (1, 'Y', 1, 14.0, 20.0),
        (2, 'A\nB\nC\nD', 3, 11.0, 64.0),
      ]) {
        sheet.importRowHeight(
          row,
          SmlWorksheet.rowHeightFromExcel(height),
          automatic: true,
        );
        sheet.row(row).nativeBaselineDescentPx = .25;
        sheet.cellA1('A${row + 1}')
          ..value = label
          ..styleIndex = style
          ..fontSize = size;
      }
      sheet.row(1).nativeLayout = (
        styleIndex: null,
        customFormat: false,
        thickTop: false,
        thickBottom: true,
      );
      sheet.cellA1('A4').value = 'Z';
      sheet.cellA1('A5')
        ..styleIndex = 4
        ..value = '1  =';
      final font = SfntFont.parse(
        File(
          '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
        ).readAsBytesSync(),
      );
      final book = SmlWorkbook(sheets: [sheet], styles: styles);
      Iterable<PdfDrawText> printMarks(double headingHeight) {
        sheet.importRowHeight(
          1,
          SmlWorksheet.rowHeightFromExcel(headingHeight),
          automatic: true,
        );
        final output = PdfFile.open(
          OfficePrint.workbook(
            book,
            fonts: OfficeFontSet(
              faces: [OfficeFontFace(font: font, family: 'Calibri')],
            ),
          ),
        );
        return output.displayList(0).ops.whereType<PdfDrawText>();
      }

      final marks = printMarks(20);
      PdfDrawText mark(String text) =>
          marks.singleWhere((op) => op.text == text);
      double baseline(String text) => mark(text).y + mark(text).size;
      expect([baseline('X'), baseline('Y'), baseline('Z')], [71, 88, 163]);
      expect(
        printMarks(19.5).map((op) => (op.text, op.x, op.y)),
        orderedEquals(marks.map((op) => (op.text, op.x, op.y))),
      );
      final metrics = FontMetrics(font: font, fontSizePoints: 11);
      expect(
        mark('=').x - mark('1').x,
        closeTo(
          metrics.characterWidth(0x31).round() +
              2 * metrics.characterWidth(0x20).round(),
          .001,
        ),
      );
    },
  );

  test('Calibri projects enlarged rows without native printer hints', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="3">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="14"/><name val="Calibri"/></font>
    <font><sz val="16"/><name val="Calibri"/></font>
  </fonts>
  <borders count="2">
    <border/>
    <border><bottom style="medium"><color rgb="FF000000"/></bottom></border>
  </borders>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="3">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="1" borderId="1" applyFont="1" applyBorder="1"/>
    <xf xfId="0" fontId="2" applyFont="1"/>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Checklist', sheetId: 1)
      ..pageSetup = (SmlPageSetup(paperSize: 9, marginTopIn: .75)
        ..importedWithoutPageSetup = true)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
      ..setColumnWidth(0, 130);
    for (final (row, height) in [(0, 21.0), (1, 16.0), (2, 20.0)]) {
      sheet.row(row);
      sheet.importRowHeight(
        row,
        SmlWorksheet.rowHeightFromExcel(height),
        automatic: true,
      );
    }
    sheet.cellA1('A1')
      ..value = 'X'
      ..styleIndex = 2
      ..fontSize = 16;
    sheet.cellA1('A3')
      ..value = 'Y'
      ..styleIndex = 1
      ..fontSize = 14;
    sheet.cellA1('A4').value = 'Z';
    final book = SmlWorkbook(sheets: [sheet], styles: styles);
    final pdf = PdfFile.open(OfficePrint.workbook(book));
    final marks = pdf.displayList(0).ops.whereType<PdfDrawText>();
    expect(marks.map((mark) => mark.text), ['X', 'Y', 'Z']);
    expect(marks.map((mark) => mark.y + mark.size), [69, 100, 115]);
    expect(sheet.rowHeightAt(1), SmlWorksheet.rowHeightFromExcel(16));
  });

  test('compact Calibri list caches project their whole-point print rows', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf xfId="0" fontId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'List', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9, marginTopIn: .787401575)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(18.75)
      ..setColumnWidth(0, 100);
    for (final (row, label, height, automatic) in [
      (0, 'X', 15.75, true),
      (1, 'Y', 15.0, true),
      (2, 'Z', 15.0, false),
    ]) {
      sheet.importRowHeight(
        row,
        SmlWorksheet.rowHeightFromExcel(height),
        automatic: automatic,
      );
      sheet.row(row).nativeBaselineDescentPx = .25;
      sheet.cellA1('A${row + 1}')
        ..value = label
        ..fontSize = 11;
    }
    final font = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final output = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        fonts: OfficeFontSet(
          faces: [OfficeFontFace(font: font, family: 'Calibri')],
        ),
      ),
    );

    final marks = output.displayList(0).ops.whereType<PdfDrawText>();
    expect(marks.map((mark) => mark.y + mark.size), [68, 82, 97]);
  });

  test('imported Arial-styled rows project manual heights during print', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="3">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="14"/><name val="Arial"/></font>
    <font><sz val="12"/><name val="Arial"/></font>
  </fonts>
  <borders count="3">
    <border/>
    <border><bottom style="double"><color rgb="FFFF0000"/></bottom></border>
    <border><right style="thin"><color rgb="FF0000FF"/></right></border>
  </borders>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="4">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="1" borderId="1" applyFont="1" applyBorder="1"/>
    <xf xfId="0" fontId="2" applyFont="1"/>
    <xf xfId="0" fontId="0" borderId="2" applyBorder="1"/>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Manual rows', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9, marginTopIn: .787401575)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(28.5);
    sheet.columnProperties[0] = {'style': '3'};
    sheet.row(0).nativeLayout = (
      styleIndex: 1,
      customFormat: true,
      thickTop: false,
      thickBottom: false,
    );
    for (final (row, label, height) in [
      (0, 'X', 51.0),
      (1, 'Y', 33.0),
      (2, 'Z', 33.0),
    ]) {
      sheet.importRowHeight(
        row,
        SmlWorksheet.rowHeightFromExcel(height),
        automatic: false,
      );
      sheet.cellA1('A${row + 1}')
        ..value = label
        ..styleIndex = 2
        ..fontSize = 12;
    }
    sheet.cellA1('B4');
    final book = SmlWorkbook(sheets: [sheet], styles: styles);
    final font = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final output = PdfFile.open(
      OfficePrint.workbook(
        book,
        fonts: OfficeFontSet(
          faces: [OfficeFontFace(font: font, family: 'Arial')],
        ),
      ),
    );
    final baselines = output
        .displayList(0)
        .ops
        .whereType<PdfDrawText>()
        .map((mark) => mark.y + mark.size)
        .toList();
    expect(baselines, hasLength(3));
    expect(baselines[0], closeTo(100, .5));
    expect(baselines[1] - baselines[0], closeTo(30, .01));
    expect(baselines[2] - baselines[1], closeTo(30, .01));
    final strokes = output.displayList(0).ops.whereType<PdfStrokePath>();
    final heading = strokes.singleWhere((stroke) => stroke.color == 0xFFFF0000);
    expect(heading.points.map((point) => point.y), [102, 102, 104, 104]);
    final column = strokes.singleWhere((stroke) => stroke.color == 0xFF0000FF);
    expect(column.points.map((point) => point.y), [163, 191]);
    expect(sheet.rowHeightAt(0), SmlWorksheet.rowHeightFromExcel(51));
    expect(sheet.rowHeightAt(1), SmlWorksheet.rowHeightFromExcel(33));
  });

  test('bordered centered Calibri rows refit their cached height', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="10"/><name val="Calibri"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="1" applyFont="1" applyAlignment="1">
      <alignment horizontal="center" vertical="center" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Refit', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
      ..setColumnWidth(0, 60 * 4 / 3);
    sheet.cellA1('B1').value = 'P';
    for (final (row, label, marker) in [
      (1, 'Word', 'Q'),
      (2, 'WWWWWW WWWWW', 'R'),
    ]) {
      sheet.importRowHeight(
        row,
        SmlWorksheet.rowHeightFromExcel(26.25),
        automatic: true,
      );
      sheet.row(row)
        ..nativeBaselineDescentPx = .3
        ..nativeLayout = (
          styleIndex: null,
          customFormat: false,
          thickTop: false,
          thickBottom: true,
        );
      sheet.cellA1('A${row + 1}')
        ..value = label
        ..fontSize = 10
        ..styleIndex = 1
        ..horizontalAlign = SmlHAlign.center;
      sheet.cellA1('B${row + 1}').value = marker;
    }
    final font = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final book = SmlWorkbook(sheets: [sheet], styles: styles);
    final bytes = OfficePrint.workbook(
      book,
      fonts: OfficeFontSet(
        faces: [OfficeFontFace(font: font, family: 'Calibri')],
      ),
    );
    final marks = PdfFile.open(
      bytes,
    ).displayList(0).ops.whereType<PdfDrawText>();
    double y(String label) => marks.singleWhere((mark) => mark.text == label).y;
    expect(y('Q') - y('P'), closeTo(15, .01));
    expect(y('R') - y('Q'), closeTo(29, .01));
  });

  test('native Calibri print uses whole-point row heights and baselines', () {
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final fonts = OfficeFontSet(
      faces: [OfficeFontFace(font: face, family: 'Calibri')],
    );
    for (final (size, printHeight, baselineInset) in [
      (9, 12, 2),
      (10, 14, 3),
      (12, 15, 3),
      (13, 16, 3),
      (16, 20, 4),
    ]) {
      final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="$size"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf xfId="0" fontId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
      final sheet = SmlWorksheet(name: 'Calibri', sheetId: 1)
        ..pageSetup = SmlPageSetup(marginLeftIn: 0.7, marginTopIn: 0.75)
        ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(17);
      for (final address in ['A1', 'A2']) {
        sheet.cellA1(address)
          ..value = 'X'
          ..fontFamily = 'Calibri'
          ..fontSize = size.toDouble()
          ..hasExplicitStyleIndex = true;
      }
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      );
      List<double> baselines() {
        final bytes = OfficePrint.workbook(book, fonts: fonts);
        return [
          for (final stream in _inflated(bytes))
            for (final match in RegExp(
              r'1 0 0 -1 53 ([0-9.]+) Tm',
            ).allMatches(stream))
              double.parse(match[1]!),
        ];
      }

      final firstBaseline = 54 + printHeight - baselineInset;
      expect(baselines(), [firstBaseline, firstBaseline + printHeight]);

      book.firstSheet.importedDefaultRowHeightIsCustom = true;
      final customBaseline = 54 + 17 - baselineInset;
      expect(baselines(), [customBaseline, customBaseline + 17]);
    }
  });

  test(
    'native print sizes implicit columns in points and snaps the grid origin',
    () {
      final face = SfntFont.parse(
        File(
          '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
        ).readAsBytesSync(),
      );
      final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="12"/><name val="Aptos Narrow"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf xfId="0" fontId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
      final sheet = SmlWorksheet(name: 'Print', sheetId: 1)
        ..pageSetup = SmlPageSetup(marginLeftIn: 0.7, marginTopIn: 0.75)
        ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(16);
      sheet.importDefaultColumnWidth(baseCharacters: 10);
      sheet.cellA1('A1').value = 'X';
      sheet.cellA1('B1').value = 'Y';
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      );
      final fontSet = OfficeFontSet(
        primary: face,
        faces: [OfficeFontFace(font: face, family: 'Aptos Narrow')],
      );
      final bytes = OfficePrint.workbook(book, fonts: fontSet);
      final runs = PdfFile.open(bytes).displayList(0).runs;
      final x = runs.singleWhere((run) => run.text == 'X').x;
      final y = runs.singleWhere((run) => run.text == 'Y').x;
      final digit = FontMetrics(
        font: face,
        fontSizePoints: 12,
      ).characterWidth(0x30).round();
      expect(x, closeTo(53, 0.01));
      expect(y - x, closeTo(10 * digit + 5, 0.01));
      // Top margin 54pt + automatic row 15pt - whole-point bottom inset 3pt.
      expect(_inflated(bytes).join(), contains('1 0 0 -1 53 66 Tm'));

      for (final (scale, margin, expectedX) in [
        (85, 51.0, 53.55),
        (85, 56.9, 57.8),
        (85, 57.0, 59.5),
        (90, 56.9, 58.5),
        (95, 55.1, 57.0),
        (95, 56.9, 57.95),
        (95, 58.4, 59.85),
      ]) {
        book.firstSheet.pageSetup!
          ..scale = scale
          ..marginLeftIn = margin / 72;
        final scaled = PdfFile.open(OfficePrint.workbook(book, fonts: fontSet));
        final label = scaled
            .displayList(0)
            .runs
            .singleWhere((r) => r.text == 'X');
        expect(label.x, closeTo(expectedX, 0.01));
      }
    },
  );

  test('automatic print rows round without thick horizontal borders', () {
    final sheet = SmlWorksheet(name: 'Rows', sheetId: 1)
      ..printArea = SmlRange.parse('A1:A3')
      ..pageSetup = SmlPageSetup();
    for (var row = 0; row < 3; row++) {
      sheet.cell(SmlCellRef(0, row)).value = row;
      sheet.importRowHeight(
        row,
        SmlWorksheet.rowHeightFromExcel(23.25),
        automatic: true,
      );
    }
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    Uint8List printSheet() => OfficePrint.workbook(
      book,
      options: const PdfSheetPrintOptions(
        useWorksheetPageSetup: true,
        paperOverride: (width: 70, height: 100),
        marginOverride: 15,
      ),
    );
    expect(_pageCount(printSheet()), 1);
    for (final row in book.firstSheet.rows.values) {
      row.nativeLayout = (
        styleIndex: null,
        customFormat: false,
        thickTop: false,
        thickBottom: true,
      );
    }
    expect(_pageCount(printSheet()), 2);
    for (final row in book.firstSheet.rows.keys) {
      book.firstSheet.importRowHeight(
        row,
        SmlWorksheet.rowHeightFromExcel(23),
        automatic: true,
      );
    }
    expect(_pageCount(printSheet()), 1);
  });

  test('short Calibri automatic caches use the native 15-point print row', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="11"/><name val="Segoe UI"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf xfId="0" fontId="0" applyAlignment="1"><alignment vertical="top"/></xf>
    <xf xfId="0" fontId="1" applyFont="1"/>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Short print rows', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
      ..setColumnWidth(0, 100)
      ..setColumnWidth(1, 200);
    for (var row = 1; row <= 7; row++) {
      sheet.cellA1('A$row').value = 'X';
    }
    const borders = (
      styleIndex: null,
      customFormat: false,
      thickTop: true,
      thickBottom: true,
    );
    sheet.row(1).nativeLayout = borders;
    sheet.row(2).nativeLayout = borders;
    sheet.row(5).nativeLayout = borders;
    sheet.cellA1('B4')
      ..styleIndex = 1
      ..value = 'Mixed font';
    final strings = SharedStringTable.parse(
      '<sst xmlns="${OfficeNamespaces.x}"><si><r><t>Text</t></r>'
      '<r><rPr><rFont val="Calibri"/><sz val="11"/>'
      '<vertAlign val="superscript"/></rPr><t>1</t></r></si></sst>',
    );
    sheet.cellA1('B5')
      ..value = strings[0]
      ..sourceRichString = strings.richAt(0);
    for (final (row, points) in [
      (1, 15.75),
      (2, 16.5),
      (3, 16.5),
      (4, 17.25),
    ]) {
      sheet.importRowHeight(
        row,
        SmlWorksheet.rowHeightFromExcel(points),
        automatic: true,
      );
    }
    sheet.setRowHeight(5, SmlWorksheet.rowHeightFromExcel(17));
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final markers = PdfFile.open(
      OfficePrint.workbook(book),
    ).displayList(0).runs.where((run) => run.text == 'X').toList();
    expect(markers, hasLength(7));
    expect(
      List.generate(6, (i) => markers[i + 1].y - markers[i].y),
      orderedEquals(
        [14, 15, 15, 15, 15, 17].map((points) => closeTo(points, 0.01)),
      ),
    );
  });

  test('Calibri data rows refit their fractional single-line print cache', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="3">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="12"/><name val="Calibri"/></font>
    <font><sz val="12"/><name val="Times New Roman"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="4">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="1" applyFont="1"/>
    <xf xfId="0" fontId="0" applyAlignment="1"><alignment wrapText="1"/></xf>
    <xf xfId="0" fontId="2" applyFont="1" applyAlignment="1"><alignment wrapText="1"/></xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    List<double> positions() {
      final sheet = SmlWorksheet(name: 'Table', sheetId: 1)
        ..pageSetup = SmlPageSetup(paperSize: 9)
        ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
        ..setColumnWidth(0, 100)
        ..setColumnWidth(1, 150)
        ..setColumnWidth(2, 100);
      sheet.cellA1('A1')
        ..styleIndex = 3
        ..value = 'Heading';
      for (var row = 1; row <= 4; row++) {
        sheet.cell(SmlCellRef(0, row)).value = 'Marker';
        sheet.cell(SmlCellRef(1, row))
          ..styleIndex = 1
          ..fontSize = 12
          ..value = 42;
        sheet.cell(SmlCellRef(2, row))
          ..styleIndex = 2
          ..wrapText = true
          ..value = 'OK';
        sheet.row(row).nativeLayout = (
          styleIndex: 0,
          customFormat: true,
          thickTop: false,
          thickBottom: false,
        );
      }
      for (var row = 0; row <= 4; row++) {
        sheet.row(row).nativeBaselineDescentPx = .25;
        sheet.importRowHeight(
          row,
          SmlWorksheet.rowHeightFromExcel(15.75),
          automatic: true,
        );
      }
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      );
      return PdfFile.open(OfficePrint.workbook(book))
          .displayList(0)
          .runs
          .where((run) => run.text == 'Marker')
          .map((run) => run.y)
          .toList();
    }

    final markers = positions();
    expect(markers, hasLength(4));
    expect(markers[1] - markers[0], closeTo(15, .01));
    expect(markers[3] - markers[2], closeTo(15, .01));
  });

  test('wrapped Times table headings reserve the trailing printer point', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><b/><sz val="12"/><name val="Times New Roman"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="1" applyFont="1" applyAlignment="1">
      <alignment horizontal="left" vertical="center" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Table', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
      ..setColumnWidth(0, 65 / .75)
      ..importRowHeight(
        0,
        SmlWorksheet.rowHeightFromExcel(31.5),
        automatic: true,
      );
    sheet.row(0).nativeBaselineDescentPx = .25;
    sheet.cellA1('A1')
      ..styleIndex = 1
      ..fontBold = true
      ..fontSize = 12
      ..horizontalAlign = SmlHAlign.left
      ..wrapText = true
      ..value = 'l3_2_awayplace';
    final serif = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSerif-Bold.ttf',
      ).readAsBytesSync(),
    );
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        book,
        fonts: OfficeFontSet(
          primary: serif,
          faces: [
            OfficeFontFace(font: serif, family: 'Times New Roman', weight: 700),
          ],
        ),
      ),
    );
    final lines = <double, StringBuffer>{};
    for (final run in pdf.displayList(0).runs) {
      (lines[run.y] ??= StringBuffer()).write(run.text);
    }
    expect(lines.values.map((line) => line.toString()), ['l3_2_away', 'place']);
  });

  test('Calibri automatic row caches convert to printer line heights', () {
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="4">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="14"/><name val="Calibri"/></font>
    <font><sz val="16"/><name val="Calibri"/></font>
    <font><sz val="9"/><name val="Verdana"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="5">
    <xf fontId="0"/>
    <xf fontId="0" applyAlignment="1"><alignment vertical="center" wrapText="1"/></xf>
    <xf fontId="1" applyFont="1"/>
    <xf fontId="2" applyFont="1"/>
    <xf fontId="3" applyFont="1"/>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Rows', sheetId: 1)
      ..printArea = SmlRange.parse('A1:A6')
      ..pageSetup = SmlPageSetup()
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(14.4);
    sheet.setColumnWidth(0, 170);
    sheet.cellA1('A1').value = 'Before';
    sheet.cellA1('A2')
      ..value = 'First\nSecond'
      ..styleIndex = 1
      ..wrapText = true;
    sheet.cellA1('A3')
      ..value = 'Heading'
      ..fontSize = 16
      ..styleIndex = 3;
    sheet.cellA1('A4')
      ..value = 'Subheading'
      ..fontSize = 14
      ..styleIndex = 2;
    sheet.cellA1('A5')
      ..fontSize = 16
      ..styleIndex = 3;
    sheet.cellA1('A6').value = 'After';
    for (final (index, height) in [28.8, 21.0, 18.0, 21.0].indexed) {
      sheet.importRowHeight(
        index + 1,
        SmlWorksheet.rowHeightFromExcel(height),
        automatic: true,
      );
    }
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final pdf = OfficePrint.workbook(
      book,
      fonts: OfficeFontSet(
        primary: face,
        faces: [OfficeFontFace(family: 'Calibri', font: face)],
      ),
    );
    final text = PdfFile.open(pdf).displayList(0).runs;
    double baseline(List<PdfTextRun> runs, String label) =>
        runs.singleWhere((run) => run.text == label).y;
    expect(
      baseline(text, 'After') - baseline(text, 'Before'),
      closeTo(14 + 29 + 19 + 17 + 20, 0.01),
    );
    final grid = book.firstSheet;
    grid.cellA1('B2')
      ..styleIndex = 1
      ..wrapText = true;
    final withStyledBlank = PdfFile.open(
      OfficePrint.workbook(
        book,
        fonts: OfficeFontSet(
          primary: face,
          faces: [OfficeFontFace(family: 'Calibri', font: face)],
        ),
      ),
    ).displayList(0).runs;
    expect(
      baseline(withStyledBlank, 'After') - baseline(withStyledBlank, 'Before'),
      closeTo(14 + 28 + 19 + 17 + 20, 0.01),
    );

    grid.printArea = SmlRange.parse('B1:B7');
    grid.setColumnWidth(1, 170);
    grid.cellA1('A3')
      ..styleIndex = 0
      ..fontSize = 11;
    grid.importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(14.45);
    for (var row = 0; row < 3; row++) {
      grid.importRowHeight(
        row,
        SmlWorksheet.rowHeightFromExcel(15),
        automatic: true,
      );
    }
    grid.cellA1('B1').value = 'One';
    grid.cellA1('B2')
      ..value = 'Two'
      ..styleIndex = 4
      ..fontSize = 9;
    grid.cellA1('B3').value = 'Three';
    grid.merges.add(SmlMerge(c0: 1, r0: 3, c1: 1, r1: 4));
    grid.cellA1('B4')
      ..value = 'Label\nContinued'
      ..styleIndex = 4
      ..fontSize = 9
      ..wrapText = true;
    for (final (index, height) in [27.0, 14.45, 14.45].indexed) {
      grid.importRowHeight(
        index + 3,
        SmlWorksheet.rowHeightFromExcel(height),
        automatic: false,
      );
    }
    grid.cellA1('B7').value = 'After merge';
    grid.importRowHeight(
      6,
      SmlWorksheet.rowHeightFromExcel(15),
      automatic: true,
    );
    final secondPdf = OfficePrint.workbook(
      book,
      fonts: OfficeFontSet(
        primary: face,
        faces: [OfficeFontFace(family: 'Calibri', font: face)],
      ),
    );
    final second = PdfFile.open(secondPdf).displayList(0).runs;
    expect(
      baseline(second, 'Three') - baseline(second, 'One'),
      closeTo(28, 0.01),
    );
    expect(
      baseline(second, 'After merge') - baseline(second, 'Three'),
      closeTo(25 + 13 + 13 + 14, 0.01),
    );
  });

  test('print uses the smaller height of a large styled blank cell', () {
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Arial"/></font>
    <font><sz val="18"/><name val="Helvetica Neue"/></font>
  </fonts>
  <cellXfs count="2"><xf fontId="0"/><xf fontId="1" applyFont="1"/></cellXfs>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Rows', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1:B3')
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(13);
    sheet.cellA1('A1').value = 'Before';
    sheet.cellA1('A2').value = 'Label';
    sheet.cellA1('B2')
      ..styleIndex = 1
      ..fontSize = 18;
    sheet.cellA1('A3').value = 'After';
    sheet.importRowHeight(
      1,
      SmlWorksheet.rowHeightFromExcel(23),
      automatic: true,
    );

    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final pdf = PdfFile.open(OfficePrint.workbook(book, font: face));
    final runs = pdf.displayList(0).runs;
    double baseline(String text) =>
        runs.singleWhere((run) => run.text == text).y;
    expect(baseline('After') - baseline('Before'), closeTo(21 + 13, 0.01));
  });

  test('native Calibri 12 print drops the cached thick-border allowance', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="12"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Rows', sheetId: 1)
      ..printArea = SmlRange.parse('A1:A3')
      ..pageSetup = SmlPageSetup();
    for (final (row, height) in [17.0, 17.0, 26.0].indexed) {
      sheet.cell(SmlCellRef(0, row)).value = row + 1;
      sheet.importRowHeight(
        row,
        SmlWorksheet.rowHeightFromExcel(height),
        automatic: true,
      );
      sheet.row(row).nativeLayout = (
        styleIndex: null,
        customFormat: false,
        thickTop: false,
        thickBottom: true,
      );
    }
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final marks = PdfFile.open(
      OfficePrint.workbook(book, font: font),
    ).displayList(0).runs;
    expect(marks.map((run) => run.text), ['1', '2', '3']);
    expect(marks[1].y - marks[0].y, closeTo(16, 0.01));
    expect(marks[2].y - marks[1].y, closeTo(25, 0.01));
  });

  test('fitted Arial 11 rows distinguish automatic and fixed heights', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Arial"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Fit', sheetId: 1)
      ..pageSetup = SmlPageSetup(
        orientation: SmlPageOrientation.landscape,
        fitToPage: true,
      )
      ..printArea = SmlRange.parse('A1:A2')
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(14.25);
    sheet.setColumnWidth(0, 1000);
    sheet.cellA1('A1')
      ..value = 'First'
      ..fontSize = 11;
    sheet.cellA1('A2')
      ..value = 'Next'
      ..fontSize = 11;

    PdfDrawText marker({required bool automatic}) {
      sheet.importRowHeight(
        0,
        SmlWorksheet.rowHeightFromExcel(15),
        automatic: automatic,
      );
      return PdfFile.open(
            OfficePrint.workbook(SmlWorkbook(sheets: [sheet], styles: styles)),
          )
          .displayList(0)
          .ops
          .whereType<PdfDrawText>()
          .firstWhere((mark) => mark.text.startsWith('N'));
    }

    final automatic = marker(automatic: true);
    final fixed = marker(automatic: false);
    expect(automatic.size, fixed.size);
    expect(fixed.y - automatic.y, closeTo(automatic.size / 11, .01));
  });

  test('Arial print rows refit uncached wraps and blank spacers', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Arial"/></font>
    <font><sz val="10"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0" xfId="0"/>
    <xf fontId="1" xfId="0" applyFont="1" applyAlignment="1">
      <alignment wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Print grid', sheetId: 1)
      ..pageSetup = (SmlPageSetup(orientation: SmlPageOrientation.landscape)
        ..setExcelPaperSize(9))
      ..printArea = SmlRange.parse('A1:A3')
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
      ..setColumnWidth(0, 90);
    sheet.row(0).nativeBaselineDescentPx = .25;
    sheet.cellA1('A1')
      ..styleIndex = 1
      ..fontSize = 10
      ..wrapText = true
      ..value = 'AAAAAAAA BBBBBBBB';
    sheet.cellA1('A3')
      ..fontSize = 11
      ..value = 'Next';

    List<PdfDrawText> marks() => PdfFile.open(
      OfficePrint.workbook(SmlWorkbook(sheets: [sheet], styles: styles)),
    ).displayList(0).ops.whereType<PdfDrawText>().toList();
    double next(List<PdfDrawText> marks) =>
        marks.firstWhere((mark) => mark.text.startsWith('N')).y;

    final automatic = marks();
    expect(automatic.where((mark) => mark.text.startsWith('B')), isNotEmpty);
    sheet.importRowHeight(
      0,
      SmlWorksheet.rowHeightFromExcel(15),
      automatic: false,
    );
    final fixedText = marks();
    expect(next(automatic) - next(fixedText), closeTo(13, .001));
    sheet.importRowHeight(
      1,
      SmlWorksheet.rowHeightFromExcel(15),
      automatic: false,
    );
    expect(next(marks()) - next(fixedText), closeTo(1, .001));
  });

  test('centered Arial print merges account for authored spacing', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Arial"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1">
    <xf fontId="0" xfId="0" applyAlignment="1">
      <alignment horizontal="center" vertical="center" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Title', sheetId: 1)
      ..pageSetup = (SmlPageSetup(orientation: SmlPageOrientation.landscape)
        ..setExcelPaperSize(9))
      ..printArea = SmlRange.parse('A1:B1')
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
      ..setRowHeight(0, SmlWorksheet.rowHeightFromExcel(53.65));
    sheet.merges.add(SmlMerge.parse('A1:B1'));
    sheet.row(0).nativeBaselineDescentPx = .25;
    final title = sheet.cellA1('A1')
      ..fontSize = 11
      ..horizontalAlign = SmlHAlign.center
      ..wrapText = true;
    List<PdfDrawText> marks(String text) {
      title.value = text;
      return PdfFile.open(
        OfficePrint.workbook(SmlWorkbook(sheets: [sheet], styles: styles)),
      ).displayList(0).ops.whereType<PdfDrawText>().toList();
    }

    const text = 'Heading\nSecond\nThird';
    final withoutBlank = marks(text);
    expect(withoutBlank.map((mark) => mark.y).toSet(), hasLength(3));
    final withBlank = marks('$text\n');
    expect(withBlank.map((mark) => mark.y), withoutBlank.map((mark) => mark.y));
    PdfDrawText thirdLine(List<PdfDrawText> marks) =>
        marks.firstWhere((mark) => mark.text.startsWith('T'));
    final withSpaces = thirdLine(marks('$text  \n'));
    expect(withSpaces.x, closeTo(thirdLine(withBlank).x - 3, .001));

    sheet.row(0).nativeBaselineDescentPx = null;
    expect(
      thirdLine(marks('$text\n')).y,
      closeTo(thirdLine(withBlank).y - 7, .001),
    );
  });

  test('Calibri print bands refit cached automatic rows', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="3">
    <xf fontId="0" xfId="0"/>
    <xf fontId="0" xfId="0" applyAlignment="1"><alignment wrapText="1"/></xf>
    <xf fontId="0" xfId="0" applyAlignment="1">
      <alignment wrapText="1" vertical="center"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Bands', sheetId: 1)
      ..pageSetup = (SmlPageSetup()..setExcelPaperSize(9))
      ..printArea = SmlRange.parse('A1:B2')
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(14.4)
      ..setColumnWidth(0, 100)
      ..setColumnWidth(1, 650);
    sheet.row(0).nativeBaselineDescentPx = .3;
    final wrap = sheet.cellA1('A1')
      ..styleIndex = 1
      ..fontSize = 11
      ..wrapText = true;
    sheet.cellA1('A2')
      ..fontSize = 11
      ..value = 'Next';

    List<PdfDrawText> marks(double height, {required bool automatic}) {
      sheet.importRowHeight(
        0,
        SmlWorksheet.rowHeightFromExcel(height),
        automatic: automatic,
      );
      return PdfFile.open(
        OfficePrint.workbook(SmlWorkbook(sheets: [sheet], styles: styles)),
      ).displayList(0).ops.whereType<PdfDrawText>().toList();
    }

    double origin(List<PdfDrawText> marks, String prefix) =>
        marks.firstWhere((mark) => mark.text.startsWith(prefix)).y;

    wrap.value = 'AAAAAAAA BBBBBBBB CCCCCCCC';
    final short = marks(57.6, automatic: true);
    expect(short.where((mark) => mark.text.startsWith('C')), isNotEmpty);
    expect(
      origin(marks(57.6, automatic: false), 'N') - origin(short, 'N'),
      closeTo(13, .001),
    );
    wrap.value = [
      '',
      ...List<String>.filled(24, 'Line'),
      'AAAAAAAA BBBBBBBB',
    ].join('\n');
    final capped = marks(409.6, automatic: true);
    final fixed = marks(382, automatic: false);
    expect(origin(capped, 'N'), closeTo(origin(fixed, 'N'), .001));
    expect(origin(fixed, 'L') - origin(capped, 'L'), closeTo(14, .001));
    wrap
      ..styleIndex = 2
      ..value = List<String>.filled(7, 'Line').join('\n');
    final centered = marks(115.2, automatic: true);
    expect(
      origin(centered, 'N'),
      closeTo(origin(marks(104, automatic: false), 'N'), .001),
    );
    wrap.value = ['', ...List<String>.filled(6, 'Line')].join('\n');
    final leadingBlank = marks(115.2, automatic: true);
    expect(
      origin(leadingBlank, 'N'),
      closeTo(origin(marks(117, automatic: false), 'N'), .001),
    );
  });

  test('fixed merged Calibri rows project to the native print grid', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0" xfId="0"/>
    <xf fontId="0" xfId="0" applyAlignment="1"><alignment wrapText="1"/></xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Bands', sheetId: 1)
      ..pageSetup = SmlPageSetup(marginTopIn: 20 / 25.4)
      ..printArea = SmlRange.parse('A1:C2')
      ..hasImportedWorksheetView = true
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(14.4)
      ..setColumnWidth(0, 100)
      ..setColumnWidth(1, 150)
      ..setColumnWidth(2, 650)
      ..merges.add(SmlMerge.parse('A1:B1'));
    sheet.row(0).nativeBaselineDescentPx = .3;
    sheet.importRowHeight(
      0,
      SmlWorksheet.rowHeightFromExcel(30),
      automatic: false,
    );
    sheet.cellA1('A1')
      ..styleIndex = 1
      ..fontSize = 11
      ..wrapText = true
      ..value = 'Heading\nSecond line';
    sheet.cellA1('A2')
      ..fontSize = 11
      ..value = 'Next';

    double followingRowBaseline() {
      final pdf = PdfFile.open(
        OfficePrint.workbook(SmlWorkbook(sheets: [sheet], styles: styles)),
      );
      return pdf
          .displayList(0)
          .runs
          .firstWhere((run) => run.text.startsWith('N'))
          .y;
    }

    final projected = followingRowBaseline();
    sheet.hasImportedWorksheetView = false;
    expect(
      followingRowBaseline() - projected,
      closeTo(30 - 28 + (20 / 25.4 * 72 - 56), .001),
    );
  });

  test('centered Calibri labels use printer coordinates in column bands', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0" xfId="0"/>
    <xf fontId="0" xfId="0" applyAlignment="1"><alignment vertical="center"/></xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Bands', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1:B2')
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(14.4)
      ..setColumnWidth(0, 100)
      ..setColumnWidth(1, 650);
    sheet.cellA1('A1').value = 'Bottom';
    sheet.cellA1('A2')
      ..styleIndex = 1
      ..value = 'Centered';
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        font: font,
      ),
    );
    final glyphs = pdf.displayList(0).ops.whereType<PdfDrawText>().toList();
    final bottom = glyphs.firstWhere((mark) => mark.text.startsWith('B'));
    final centered = glyphs.firstWhere((mark) => mark.text.startsWith('C'));
    final nextGlyph = glyphs[glyphs.indexOf(centered) + 1];

    expect(centered.x, closeTo(bottom.x, .001));
    expect(centered.y, closeTo(centered.y.round(), .001));
    final advance = nextGlyph.x - centered.x;
    expect(advance, closeTo(advance.round(), .001));
  });

  test('stored empty XLSX text reserves a trailing print page', () {
    final sheet = SmlWorksheet(name: 'Bands', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..setColumnWidth(0, 400)
      ..setColumnWidth(1, 400);
    sheet.cellA1('A1').value = 'Left';
    sheet.cellA1('B1').value = 'Right';
    sheet.cellA1('A80').value = 'Lower left';
    final bottomRight = sheet.cellA1('B80')..fontBold = true;

    PdfFile printed() {
      final workbook = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
      );
      return PdfFile.open(OfficePrint.workbook(workbook, font: font));
    }

    expect(printed().pageCount, 3);
    bottomRight.value = '';
    final pdf = printed();
    expect(pdf.pageCount, 4);
    expect(pdf.displayList(3).runs, isEmpty);
  });

  test('an empty text-search area does not reserve a print page', () {
    final sheet = SmlWorksheet(name: 'Bands', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..setColumnWidth(0, 400)
      ..setColumnWidth(1, 400);
    sheet.cellA1('A1').value = 'Text';
    sheet.cellA1('B1').value = 'Right';
    sheet.cellA1('A80').value = 'Lower left';
    final rule = SmlConditionalRule(
      range: SmlRange.parse('A1:A1'),
      additionalRanges: [SmlRange.parse('B80:B81')],
      kind: SmlConditionalKind.contains,
      formula: 'Text',
      formula2: 'NOT(ISERROR(SEARCH("Text",A1)))',
      importedTextCriterion: 'Text',
    );
    sheet.conditionalFormats.add(rule);

    int printedPages() => PdfFile.open(
      OfficePrint.workbook(SmlWorkbook(sheets: [sheet]), font: font),
    ).pageCount;

    expect(printedPages(), 3);
    rule.formula2 = r'NOT(ISERROR(SEARCH("Text",$A$1)))';
    expect(printedPages(), 4);
  });

  test('compact Aptos grid projects cached Calibri print rows', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="12"/><name val="Aptos Narrow"/></font>
    <font><sz val="10"/><name val="Calibri"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2"><xf fontId="0" xfId="0"/><xf fontId="1" xfId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Rows', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(12.75);

    const heights = [16.0, 16.0, 30.0, 30.0];
    const labels = ['Alpha', 'Bravo', 'Charlie', 'Delta'];
    for (final (row, label) in labels.indexed) {
      sheet.row(row).nativeBaselineDescentPx = .2;
      sheet.importRowHeight(
        row,
        SmlWorksheet.rowHeightFromExcel(heights[row]),
        automatic: row < 3,
      );
      sheet.cellA1('A${row + 1}')
        ..styleIndex = 1
        ..fontSize = 10
        ..value = label;
    }

    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        font: font,
      ),
    );
    final glyphs = pdf.displayList(0).ops.whereType<PdfDrawText>();
    double baseline(String label) =>
        glyphs.firstWhere((mark) => mark.text.startsWith(label[0])).y;

    expect(baseline('Bravo') - baseline('Alpha'), closeTo(15, .001));
    expect(baseline('Charlie') - baseline('Bravo'), closeTo(28, .001));
    expect(baseline('Delta') - baseline('Charlie'), closeTo(30, .001));
  });

  group('unscaled Calibri worksheet note heights', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="3">
    <xf fontId="0" xfId="0"/>
    <xf fontId="0" xfId="0" applyAlignment="1">
      <alignment vertical="top" wrapText="1"/>
    </xf>
    <xf fontId="0" xfId="0" applyAlignment="1"><alignment wrapText="1"/></xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');

    SmlWorksheet makeNotes() => SmlWorksheet(name: 'Notes', sheetId: 1)
      ..pageSetup = (SmlPageSetup(paperSize: 9)
        ..importedWithoutPageSetup = true)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
      ..hasImportedWorksheetView = true
      ..importDefaultColumnWidth(baseCharacters: 10)
      ..importColumnWidth(0, 63);

    test('projects a tall automatic top-aligned row to the print grid', () {
      final sheet = makeNotes();
      sheet.row(0)
        ..nativeBaselineDescentPx = .25
        ..nativeLayout = (
          styleIndex: 1,
          customFormat: true,
          thickTop: false,
          thickBottom: false,
        );
      sheet.importRowHeight(
        0,
        SmlWorksheet.rowHeightFromExcel(390),
        automatic: true,
      );
      sheet.cellA1('A1')
        ..value = ['First', ...List.filled(23, 'Line')].join('\n')
        ..styleIndex = 1
        ..wrapText = true;
      sheet.cellA1('A2')
        ..value = 'Next'
        ..styleIndex = 1
        ..wrapText = true;
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      );
      book.firstSheet.pageSetup!.importedWithoutPageSetup = true;
      final pdf = PdfFile.open(OfficePrint.workbook(book, font: font));
      final marks = pdf.displayList(0).runs;
      final first = marks.firstWhere((run) => run.text.startsWith('F'));
      final next = marks.firstWhere((run) => run.text.startsWith('N'));
      expect(next.y - first.y, closeTo(354, .5));
    });

    test('capped notes preserve empty pages in the final column band', () {
      final sheet = makeNotes()..importColumnWidth(1, 63);
      sheet.row(0).nativeBaselineDescentPx = .25;
      sheet.importRowHeight(
        0,
        SmlWorksheet.rowHeightFromExcel(409.5),
        automatic: true,
      );
      sheet.setRowHeight(2, SmlWorksheet.rowHeightFromExcel(450));
      sheet.setRowHeight(3, SmlWorksheet.rowHeightFromExcel(180));
      sheet.cellA1('A1')
        ..value = 'First'
        ..styleIndex = 1
        ..wrapText = true;
      sheet.cellA1('A2')
        ..value = 'Next'
        ..styleIndex = 1
        ..wrapText = true;
      sheet.cellA1('A4').value = 'Last';
      sheet.cellA1('B1')
        ..value = [...List.filled(25, 'Line'), '', '', '', '', ''].join('\n')
        ..styleIndex = 2
        ..wrapText = true;
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      );
      book.firstSheet.pageSetup!.importedWithoutPageSetup = true;
      final pdf = PdfFile.open(OfficePrint.workbook(book, font: font));
      expect(pdf.pageCount, 4);
      final marks = pdf.displayList(0).runs;
      final first = marks.firstWhere((run) => run.text.startsWith('F'));
      final next = marks.firstWhere((run) => run.text.startsWith('N'));
      expect(next.y - first.y, closeTo(382, .5));
      expect(pdf.displayList(1).plainText.trim(), 'Last');
      expect(pdf.displayList(2).plainText, contains('Line'));
      expect(pdf.displayList(3).plainText.trim(), isEmpty);
    });
  });

  test('automatic row height survives save and refits wrapped print text', () {
    final sheet = SmlWorksheet(name: 'Auto rows', sheetId: 1)
      ..printArea = SmlRange.parse('A1:A2')
      ..pageSetup = SmlPageSetup();
    sheet.cellA1('A1')
      ..value = 'First\nSecond\nThird'
      ..wrapText = true;
    sheet.cellA1('A2').value = 'Next row';
    sheet.importRowHeight(
      0,
      SmlWorksheet.rowHeightFromExcel(20),
      automatic: true,
    );
    sheet.setRowHeight(1, SmlWorksheet.rowHeightFromExcel(28));
    const rowLayout = (
      styleIndex: 0,
      customFormat: true,
      thickTop: true,
      thickBottom: true,
    );
    sheet.row(3).nativeLayout = rowLayout;

    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    final opened = book.firstSheet;
    expect(opened.hasImportedAutomaticRowHeight(0), isTrue);
    expect(opened.hasImportedAutomaticRowHeight(1), isFalse);
    expect(opened.rows[3]?.nativeLayout, rowLayout);
    Uint8List printSheet() => OfficePrint.workbook(
      book,
      options: const PdfSheetPrintOptions(
        useWorksheetPageSetup: true,
        paperOverride: (width: 70, height: 84),
        marginOverride: 10,
      ),
    );
    expect(_pageCount(printSheet()), 2);

    opened.insertRows(0);
    expect(opened.hasImportedAutomaticRowHeight(1), isTrue);
    expect(opened.rows[4]?.nativeLayout, rowLayout);
    opened.deleteRows(0);
    expect(opened.hasImportedAutomaticRowHeight(0), isTrue);
    expect(opened.rows[3]?.nativeLayout, rowLayout);
    opened.setRowHeight(0, SmlWorksheet.rowHeightFromExcel(20));
    expect(opened.hasImportedAutomaticRowHeight(0), isFalse);
    expect(_pageCount(printSheet()), 1);
  });

  test(
    'native Arial headers refit stale automatic heights and wrap long words',
    () {
      final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="12"/><name val="Arial"/></font></fonts>
  <cellXfs count="1"><xf fontId="0" applyAlignment="1">
    <alignment vertical="top" wrapText="1"/>
  </xf></cellXfs>
</styleSheet>''');
      final sheet = SmlWorksheet(name: 'Headers', sheetId: 1)
        ..pageSetup = SmlPageSetup()
        ..printArea = SmlRange.parse('A1:B2')
        ..setColumnWidth(0, 62);
      const label = 'ABCDEFGHIJKLMNOP';
      sheet.cellA1('A1').value = label;
      sheet.cellA1('B2').value = 'Marker';
      final cached = SmlWorksheet.rowHeightFromExcel(85);
      List<PdfTextRun> export({required bool automatic}) {
        sheet.importRowHeight(0, cached, automatic: automatic);
        final book = SheetDeserializer().readBytes(
          SheetSerializer().writeBytes(
            SmlWorkbook(sheets: [sheet], styles: styles),
          ),
        );
        return PdfFile.open(
          OfficePrint.workbook(book, font: font),
        ).displayList(0).runs;
      }

      final automatic = export(automatic: true);
      final fixed = export(automatic: false);
      PdfTextRun marker(List<PdfTextRun> runs) =>
          runs.lastWhere((run) => run.text.startsWith('M'));
      final header = automatic.take(automatic.indexOf(marker(automatic)));
      expect(header.map((run) => run.text).join(), label);
      expect(header.map((run) => run.y).toSet().length, greaterThan(1));
      expect(marker(fixed).y - marker(automatic).y, greaterThan(20));
    },
  );

  test('a formatted empty cell raises the native row baseline', () {
    final sheet = SmlWorksheet(name: 'Amounts', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1:B1');
    sheet.setRowHeight(0, SmlWorksheet.rowHeightFromExcel(23.25));
    sheet.cellA1('A1')
      ..value = 7
      ..fontSize = 10;
    sheet.cellA1('B1').fontSize = 18;
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    final blank = book.firstSheet.cellA1('B1');
    expect(blank.value, isNull);
    expect(blank.fontSize, 18);

    double amountTop() {
      final pdf = PdfFile.open(OfficePrint.workbook(book, font: font));
      return pdf.displayList(0).runs.singleWhere((run) => run.text == '7').y;
    }

    final raised = amountTop();
    blank.fontSize = 10;
    expect(amountTop() - raised, closeTo(2, 0.02));
  });

  test('native wrapped print labels use bottom alignment by default', () {
    final sheet = SmlWorksheet(name: 'Headers', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1:B1');
    sheet.setRowHeight(0, 80);
    sheet.cellA1('A1')
      ..value = 'X\nY'
      ..wrapText = true;
    sheet.cellA1('B1').value = 'Z';
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    final pdf = PdfFile.open(OfficePrint.workbook(book, font: font));
    final positions = {
      for (final run in pdf.displayList(0).runs) run.text.trim(): run.y,
    };
    expect(positions['Y']! - positions['X']!, closeTo(14, 0.02));
    expect((positions['Y']! - positions['Z']!).abs(), lessThan(2));
  });

  group('native automatic row heights at a page boundary', () {
    final printFont = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );

    SmlWorksheet makeSheet(double storedHeight, double nextHeight) {
      final sheet = SmlWorksheet(name: 'Print', sheetId: 1)
        ..pageSetup = SmlPageSetup()
        ..printArea = SmlRange.parse('A1:A2')
        ..setColumnWidth(0, 100);
      sheet.importRowHeight(
        0,
        SmlWorksheet.rowHeightFromExcel(storedHeight),
        automatic: true,
      );
      sheet.setRowHeight(1, SmlWorksheet.rowHeightFromExcel(nextHeight));
      sheet.cellA1('A2').value = 'Next';
      return sheet;
    }

    PdfFile printSheet(SmlWorksheet sheet, {SmlStyleSheet? styles}) {
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      );
      return PdfFile.open(
        OfficePrint.workbook(
          book,
          font: printFont,
          options: const PdfSheetPrintOptions(
            useWorksheetPageSetup: true,
            paperOverride: (width: 140, height: 100),
            landscapeOverride: true,
            marginOverride: 30,
          ),
        ),
      );
    }

    test('scaled native rows include the last grid point in pagination', () {
      final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="10"/><name val="Arial"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>""");
      final sheet = makeSheet(295, 278)
        ..pageSetup = SmlPageSetup(
          paperSize: 9,
          orientation: SmlPageOrientation.portrait,
          scale: 70,
          marginTopIn: 30 / 25.4,
          marginBottomIn: 35 / 25.4,
        )
        ..printArea = SmlRange.parse('A1:A5');
      sheet.setRowHeight(0, SmlWorksheet.rowHeightFromExcel(295));
      sheet.importRowHeight(
        2,
        SmlWorksheet.rowHeightFromExcel(368),
        automatic: false,
      );
      sheet.cellA1('A1').value = 'First';
      sheet.cellA1('A3').value = 'X';
      sheet.setRowHeight(3, SmlWorksheet.rowHeightFromExcel(20));
      sheet.setRowHeight(4, SmlWorksheet.rowHeightFromExcel(20));
      sheet.cellA1('A4').value = 'Z';
      sheet.cellA1('A5')
        ..value = 'MMMMMMMM MMMMMMMM MMMMMMMM Y'
        ..fontSize = 10
        ..wrapText = true;
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      );
      final pdf = PdfFile.open(OfficePrint.workbook(book, font: printFont));
      expect(pdf.pageCount, 2);
      expect(pdf.displayList(0).runs.any((run) => run.text == 'X'), isTrue);
      final lastPage = pdf.displayList(1);
      expect(lastPage.runs.any((run) => run.text == 'Z'), isTrue);
      // Text extraction reports the top of the seven-point glyph box.
      expect(
        lastPage.runs.singleWhere((run) => run.text == 'Y').y,
        closeTo(103.6, .01),
      );
    });

    test('scaled Calibri captions use the printed row and line pitches', () {
      final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><b/><sz val="10"/><name val="Calibri"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0" xfId="0"/>
    <xf fontId="1" xfId="0" applyFont="1" applyAlignment="1">
      <alignment horizontal="left" vertical="top" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>""");
      final sheet = makeSheet(100, 100)
        ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(12.75)
        ..pageSetup = SmlPageSetup(
          paperSize: 9,
          orientation: SmlPageOrientation.landscape,
          scale: 78,
        )
        ..printArea = SmlRange.parse('A1:A3');
      for (final (row, value) in ['First\nSecond', 'Third', 'Fourth'].indexed) {
        sheet.row(row).nativeBaselineDescentPx = .2;
        sheet.cell(SmlCellRef(0, row))
          ..value = value
          ..styleIndex = 1
          ..fontSize = 10
          ..fontBold = true
          ..horizontalAlign = SmlHAlign.left
          ..wrapText = true;
      }
      sheet.importRowHeight(
        0,
        SmlWorksheet.rowHeightFromExcel(57.2),
        automatic: false,
      );
      sheet.importRowHeight(
        1,
        SmlWorksheet.rowHeightFromExcel(25.5),
        automatic: true,
      );
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      );
      final fonts = OfficeFontSet(
        primary: printFont,
        faces: [
          OfficeFontFace(font: printFont, family: 'Calibri', weight: 700),
        ],
      );
      final pdf = PdfFile.open(OfficePrint.workbook(book, fonts: fonts));
      final positions = <double, StringBuffer>{};
      for (final run in pdf.displayList(0).runs) {
        positions.putIfAbsent(run.y, StringBuffer.new).write(run.text);
      }
      final rows = positions.keys.toList();
      expect(positions.values.map((label) => label.toString()), [
        'First',
        'Second',
        'Third',
        'Fourth',
      ]);
      expect(rows[1] - rows[0], closeTo(14 * .78, .01));
      expect(rows[2] - rows[0], closeTo(53 * .78, .01));
      expect(rows[3] - rows[2], closeTo(14 * .78, .01));
    });

    test('fractional scaled Arial rows use whole-point print pitches', () {
      final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="10"/><name val="Arial"/></font>
    <font><sz val="12"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0" xfId="0"/>
    <xf fontId="1" xfId="0" applyFont="1" applyAlignment="1">
      <alignment horizontal="center" vertical="center" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>""");

      List<(String, double)> locations({required bool screenCache}) {
        final sheet = makeSheet(100, 100)
          ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(13.2)
          ..pageSetup = SmlPageSetup(
            paperSize: 9,
            orientation: SmlPageOrientation.portrait,
            scale: 46,
          )
          ..printArea = SmlRange.parse('A1:A4');
        for (final (row, value) in [
          'Single',
          'First\nSecond',
          'Fixed',
          'Last',
        ].indexed) {
          sheet.cell(SmlCellRef(0, row))
            ..value = value
            ..styleIndex = row < 2 ? 1 : 0
            ..fontSize = row < 2 ? 12 : 10;
        }
        final heights = screenCache ? [30.0, 30.0, 24.9] : [17.0, 34.0, 25.0];
        for (final (row, height) in heights.indexed) {
          sheet.importRowHeight(
            row,
            SmlWorksheet.rowHeightFromExcel(height),
            automatic: screenCache && row < 2,
          );
        }
        final bytes = SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        );
        final book = SheetDeserializer().readBytes(bytes);
        final pdf = PdfFile.open(OfficePrint.workbook(book, font: printFont));
        return pdf.displayList(0).runs.map((run) => (run.text, run.y)).toList();
      }

      final expected = locations(screenCache: false);
      expect(
        expected.map((run) => run.$1).join(),
        'SingleFirstSecondFixedLast',
      );
      expect(locations(screenCache: true), expected);
    });

    test('hard line breaks share the row padding', () {
      final sheet = makeSheet(25.5, 12);
      sheet.cellA1('A1')
        ..value = 'First\nSecond'
        ..fontSize = 10
        ..wrapText = true;
      final pdf = printSheet(sheet);
      expect(pdf.pageCount, 1);
      final positions = {
        for (final run in pdf.displayList(0).runs) run.text.trim(): run.y,
      };
      expect(positions['S']! - positions['F']!, closeTo(13, 0.02));
    });

    test('centered Calibri wrap shares the automatic row padding', () {
      final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellXfs count="2">
    <xf fontId="0"/>
    <xf fontId="0" applyAlignment="1">
      <alignment vertical="center" wrapText="1"/>
    </xf>
  </cellXfs>
</styleSheet>""");
      final sheet = makeSheet(28.8, 11);
      sheet.cellA1('A1')
        ..value = 'First\nSecond'
        ..styleIndex = 1
        ..wrapText = true;
      final pdf = printSheet(sheet, styles: styles);
      expect(pdf.pageCount, 1);
      expect(pdf.displayList(0).runs.any((run) => run.text == 'Next'), isTrue);
    });

    test('single-line Franklin Gothic automatic rows fit at 15 points', () {
      final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Aptos Narrow"/></font>
    <font><sz val="12"/><name val="Franklin Gothic Book"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="1" applyFont="1"/>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>""");
      final sheet = makeSheet(16, 25);
      sheet.cellA1('A1')
        ..value = 'Label'
        ..styleIndex = 1
        ..fontSize = 12;
      expect(printSheet(sheet, styles: styles).pageCount, 1);

      sheet.setRowHeight(0, SmlWorksheet.rowHeightFromExcel(16));
      expect(printSheet(sheet, styles: styles).pageCount, 2);
    });

    test('a larger blank font outside the print area can grow the row', () {
      final sheet = makeSheet(15, 25);
      sheet.cellA1('A1')
        ..value = 'Label'
        ..fontSize = 11;
      expect(printSheet(sheet).pageCount, 1);
      sheet.cellA1('B1').fontSize = 12;
      expect(printSheet(sheet).pageCount, 2);
    });

    test('a wrapped amount that fits one line keeps its cached print row', () {
      final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="12"/><name val="Arial"/></font></fonts>
  <cellXfs count="1"><xf fontId="0" applyAlignment="1">
    <alignment horizontal="right" wrapText="1"/>
  </xf></cellXfs>
</styleSheet>""");
      final sheet = makeSheet(16, 24);
      sheet.cellA1('A1')
        ..value = 1200
        ..fontSize = 12
        ..horizontalAlign = SmlHAlign.right
        ..wrapText = true;
      final pdf = printSheet(sheet, styles: styles);
      expect(pdf.pageCount, 1);
      expect(pdf.displayList(0).plainText, contains('1200'));
    });

    test('wrapped Calibri text grows automatic rows on an Arial grid', () {
      final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Arial"/></font>
    <font><sz val="11"/><name val="Calibri"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0" xfId="0"/>
    <xf fontId="1" xfId="0" applyFont="1" applyAlignment="1">
      <alignment wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>""");
      final sheet =
          SmlWorksheet(name: 'Rows', sheetId: 1, pageSetup: SmlPageSetup())
            ..printArea = SmlRange.parse('A1:B4')
            ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
            ..setColumnWidth(1, 145)
            ..importRowHeight(
              2,
              SmlWorksheet.rowHeightFromExcel(30),
              automatic: true,
            );
      const markers = ['X', 'Y', 'Z', 'U'];
      for (final (row, label) in markers.indexed) {
        sheet.cell(SmlCellRef(0, row)).value = label;
      }
      for (final (row, label) in ['Short', 'Short', 'First\nSecond'].indexed) {
        sheet.cell(SmlCellRef(1, row))
          ..styleIndex = 1
          ..fontSize = 11
          ..value = label;
      }
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      );
      final content = PdfFile.open(
        OfficePrint.workbook(book, font: printFont),
      ).displayList(0).runs;
      final positions = {
        for (final run in content.where((run) => markers.contains(run.text)))
          run.text: run.y,
      };
      expect(positions['Y']! - positions['X']!, closeTo(16, 0.01));
      expect(positions['Z']! - positions['Y']!, closeTo(32, 0.01));
      expect(positions['U']! - positions['Z']!, closeTo(15, 0.01));
    });

    test('web-pasted cells use the automatic print row height', () {
      final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="10"/><name val="Arial"/></font>
    <font><sz val="14"/><name val="-webkit-standard"/></font>
  </fonts>
  <cellXfs count="2">
    <xf fontId="0"/>
    <xf fontId="1" applyFont="1"/>
  </cellXfs>
</styleSheet>""");
      for (final (thickBottom, value) in [(false, null), (true, 2)]) {
        final screenHeight = thickBottom ? 19.0 : 18.0;
        final sheet = makeSheet(screenHeight, 23);
        sheet.cellA1('A1')
          ..value = 'Label'
          ..fontSize = 10;
        sheet.cellA1('B1')
          ..styleIndex = 1
          ..fontSize = 14
          ..value = value;
        sheet.row(0).nativeLayout = (
          styleIndex: null,
          customFormat: false,
          thickTop: false,
          thickBottom: thickBottom,
        );
        expect(printSheet(sheet, styles: styles).pageCount, 1);

        sheet.setRowHeight(0, SmlWorksheet.rowHeightFromExcel(screenHeight));
        expect(printSheet(sheet, styles: styles).pageCount, 2);
      }
    });

    test('the default portrait print grid packs short Arial caches', () {
      final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="10"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="3">
    <xf fontId="0" xfId="0"/>
    <xf fontId="1" xfId="0" applyFont="1" applyAlignment="1">
      <alignment vertical="top"/>
    </xf>
    <xf fontId="1" xfId="0" applyFont="1" applyAlignment="1">
      <alignment vertical="top" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1">
    <cellStyle name="Normal" xfId="0" builtinId="0"/>
  </cellStyles>
</styleSheet>""");
      final sheet =
          SmlWorksheet(
              name: 'Short rows',
              sheetId: 1,
              pageSetup: SmlPageSetup()..importedWithoutPageSetup = true,
              columnProperties: {
                0: {'style': '1'},
              },
            )
            ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(13)
            ..printArea = SmlRange.parse('A1:B5')
            ..setColumnWidth(0, 100)
            ..setColumnWidth(1, 150);
      for (var row = 0; row < 5; row++) {
        sheet.cell(SmlCellRef(0, row))
          ..value = 'X'
          ..styleIndex = 1
          ..fontSize = 10;
      }
      sheet.cellA1('B4')
        ..value = 'First\nSecond'
        ..styleIndex = 2
        ..fontSize = 10
        ..wrapText = true;
      for (final (row, height, automatic) in [
        (0, 12.5, true),
        (2, 27.0, false),
        (3, 12.5, true),
      ]) {
        sheet.importRowHeight(
          row,
          SmlWorksheet.rowHeightFromExcel(height),
          automatic: automatic,
        );
      }
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      );
      expect(book.firstSheet.pageSetup!.importedWithoutPageSetup, isTrue);
      final pdf = PdfFile.open(OfficePrint.workbook(book, font: printFont));
      final marks = pdf
          .displayList(0)
          .runs
          .where((run) => run.text == 'X')
          .toList();
      expect(marks, hasLength(5));
      expect(marks[1].y - marks[0].y, closeTo(12, .01));
      expect(marks[2].y - marks[1].y, closeTo(12, .01));
      expect(marks[3].y - marks[2].y, closeTo(27, .01));
      expect(marks[4].y - marks[3].y, greaterThan(12));
    });

    test(
      'refits whole-line Calibri caches with wrapped amounts and Latin text',
      () {
        final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="3">
    <xf fontId="0" xfId="0"/>
    <xf fontId="0" xfId="0" applyAlignment="1">
      <alignment vertical="center" wrapText="1"/>
    </xf>
    <xf fontId="0" xfId="0" applyAlignment="1">
      <alignment vertical="top"/>
    </xf>
  </cellXfs>
  <cellStyles count="1">
    <cellStyle name="Normal" xfId="0" builtinId="0"/>
  </cellStyles>
</styleSheet>""");
        final sheet =
            SmlWorksheet(
                name: 'Wrapped rows',
                sheetId: 1,
                pageSetup: SmlPageSetup()..importedWithoutPageSetup = true,
              )
              ..hasImportedWorksheetView = true
              ..importDefaultColumnWidth(baseCharacters: 10)
              ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
              ..printArea = SmlRange.parse('A1:C4')
              ..setColumnWidth(0, 100)
              ..setColumnWidth(1, 150)
              ..setColumnWidth(2, 60);
        for (final (row, label, cachedHeight, automatic) in [
          (0, 'Ą short', 64.0, true),
          (1, 'First\nSecond', 80.0, true),
          (2, 'Manual', 48.0, false),
        ]) {
          sheet.row(row).nativeBaselineDescentPx = .2;
          sheet.importRowHeight(
            row,
            SmlWorksheet.rowHeightFromExcel(cachedHeight),
            automatic: automatic,
          );
          sheet.cell(SmlCellRef(1, row))
            ..value = label
            ..styleIndex = 1
            ..wrapText = true;
          sheet.cell(SmlCellRef(2, row))
            ..value = 123
            ..styleIndex = 1
            ..wrapText = true;
        }
        for (var row = 0; row < 4; row++) {
          sheet.cell(SmlCellRef(0, row))
            ..value = 'X'
            ..styleIndex = 2;
        }

        final book = SmlWorkbook(sheets: [sheet], styles: styles);
        final runs = PdfFile.open(
          OfficePrint.workbook(book, font: printFont),
        ).displayList(0).runs;
        final marks = runs.where((run) => run.text == 'X').toList();
        expect(marks, hasLength(4));
        for (final (row, height) in [15, 29, 44].indexed) {
          expect(marks[row + 1].y - marks[row].y, closeTo(height, .01));
        }
        expect(sheet.rowHeightAt(0), SmlWorksheet.rowHeightFromExcel(64));
        expect(sheet.rowHeightAt(1), SmlWorksheet.rowHeightFromExcel(80));

        final hyphenSheet =
            SmlWorksheet(
                name: 'Hyphen',
                sheetId: 2,
                pageSetup: SmlPageSetup()..importedWithoutPageSetup = true,
              )
              ..hasImportedWorksheetView = true
              ..importDefaultColumnWidth(baseCharacters: 10)
              ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
              ..printArea = SmlRange.parse('A1')
              ..importRowHeight(
                0,
                SmlWorksheet.rowHeightFromExcel(48),
                automatic: true,
              );
        hyphenSheet.row(0).nativeBaselineDescentPx = .2;
        hyphenSheet.cellA1('A1')
          ..value = 'Alpha beta-gamma delta'
          ..styleIndex = 1
          ..wrapText = true;
        final hyphenBook = SmlWorkbook(sheets: [hyphenSheet], styles: styles);
        final metrics = FontMetrics(font: printFont, fontSizePoints: 11);
        final prefixWidth = 'Alpha beta-'.runes.fold(
          0,
          (width, cp) => width + metrics.characterWidth(cp).round(),
        );
        String firstLine(int padding) {
          hyphenSheet.setColumnWidth(0, (prefixWidth + padding) * 4 / 3);
          final printed = PdfFile.open(
            OfficePrint.workbook(hyphenBook, font: printFont),
          ).displayList(0).runs;
          return printed
              .where((run) => run.y == printed.first.y)
              .map((run) => run.text)
              .join()
              .trim();
        }

        expect(firstLine(2), 'Alpha beta-');
        expect(firstLine(1), 'Alpha');
      },
    );

    test(
      'fits uncached Calibri headings and wrapped rows with extended Latin',
      () {
        final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><b/><sz val="16"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="4">
    <xf fontId="0" xfId="0"/>
    <xf fontId="1" xfId="0" applyFont="1"/>
    <xf fontId="0" xfId="0" applyAlignment="1">
      <alignment vertical="top" wrapText="1"/>
    </xf>
    <xf fontId="0" xfId="0" applyAlignment="1">
      <alignment vertical="top"/>
    </xf>
  </cellXfs>
  <cellStyles count="1">
    <cellStyle name="Normal" xfId="0" builtinId="0"/>
  </cellStyles>
</styleSheet>""");
        final sheet =
            SmlWorksheet(
                name: 'Print rows',
                sheetId: 1,
                pageSetup: SmlPageSetup()..importedWithoutPageSetup = true,
              )
              ..hasImportedWorksheetView = true
              ..importDefaultColumnWidth(baseCharacters: 8)
              ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
              ..printArea = SmlRange.parse('A1:C3')
              ..setColumnWidth(0, 60)
              ..setColumnWidth(1, 150)
              ..setColumnWidth(2, 145);
        sheet.cellA1('B1')
          ..value = 'Heading'
          ..styleIndex = 1
          ..fontSize = 16
          ..fontBold = true;
        sheet.cellA1('B2')
          ..value = 'Ş short'
          ..styleIndex = 2
          ..wrapText = true;
        sheet.cellA1('C2')
          ..value = 'Alpha beta gamma delta epsilon'
          ..styleIndex = 2
          ..wrapText = true;
        for (var row = 0; row < 3; row++) {
          sheet.cell(SmlCellRef(0, row))
            ..value = 'X'
            ..styleIndex = 3;
        }
        final book = SmlWorkbook(sheets: [sheet], styles: styles);
        final marks = PdfFile.open(
          OfficePrint.workbook(book, font: printFont),
        ).displayList(0).runs.where((run) => run.text == 'X').toList();
        expect(marks, hasLength(3));
        expect(marks[1].y - marks[0].y, closeTo(19, .01));
        expect(marks[2].y - marks[1].y, closeTo(29, .01));
        expect(sheet.rowHeights, isEmpty);
      },
    );

    test('centers a merged Calibri heading on whole print points', () {
      final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><b/><sz val="14"/><name val="Calibri"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0" xfId="0"/>
    <xf fontId="1" xfId="0" applyFont="1" applyAlignment="1">
      <alignment horizontal="center" vertical="center"/>
    </xf>
  </cellXfs>
  <cellStyles count="1">
    <cellStyle name="Normal" xfId="0" builtinId="0"/>
  </cellStyles>
</styleSheet>""");
      final sheet =
          SmlWorksheet(
              name: 'Print headings',
              sheetId: 1,
              pageSetup: SmlPageSetup(marginTopIn: 1)
                ..importedWithoutPageSetup = true,
            )
            ..hasImportedWorksheetView = true
            ..importDefaultColumnWidth(baseCharacters: 8)
            ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
            ..printArea = SmlRange.parse('A1:D1')
            ..mergeAndCenter(SmlRange.parse('A1:D1'));
      for (var col = 0; col < 4; col++) {
        sheet.setColumnWidth(col, 200);
      }
      sheet.cellA1('A1')
        ..value = 'Quarterly print summary'
        ..styleIndex = 1
        ..fontSize = 14
        ..fontBold = true;
      final book = SmlWorkbook(sheets: [sheet], styles: styles);
      final bytes = OfficePrint.workbook(book, font: printFont);
      expect(_inflated(bytes).join(), matches(RegExp(r'1 0 0 -1 \d+ 85 Tm')));
    });

    test('fits a centered single line to the Calibri print row pitch', () {
      final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="3">
    <xf fontId="0" xfId="0"/>
    <xf fontId="0" xfId="0" applyAlignment="1">
      <alignment vertical="center" wrapText="1"/>
    </xf>
    <xf fontId="0" xfId="0" applyAlignment="1">
      <alignment vertical="top"/>
    </xf>
  </cellXfs>
  <cellStyles count="1">
    <cellStyle name="Normal" xfId="0" builtinId="0"/>
  </cellStyles>
</styleSheet>""");
      final sheet =
          SmlWorksheet(
              name: 'Print rows',
              sheetId: 1,
              pageSetup: SmlPageSetup(paperSize: 9),
            )
            ..hasImportedWorksheetView = true
            ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
            ..printArea = SmlRange.parse('A1:B4')
            ..setColumnWidth(0, 100)
            ..setColumnWidth(1, 150);
      for (final (row, label, automatic) in [
        (0, 'One line', true),
        (1, 'Two\nlines', true),
        (2, 'Manual', false),
      ]) {
        sheet.row(row).nativeBaselineDescentPx = .2;
        sheet.importRowHeight(
          row,
          SmlWorksheet.rowHeightFromExcel(16),
          automatic: automatic,
        );
        sheet.cell(SmlCellRef(1, row))
          ..value = label
          ..styleIndex = 1
          ..wrapText = true;
      }
      for (var row = 0; row < 4; row++) {
        sheet.cell(SmlCellRef(0, row))
          ..value = 'X'
          ..styleIndex = 2;
      }
      final book = SmlWorkbook(sheets: [sheet], styles: styles);
      final marks = PdfFile.open(
        OfficePrint.workbook(book, font: printFont),
      ).displayList(0).runs.where((run) => run.text == 'X').toList();
      expect(marks, hasLength(4));
      expect(marks[1].y - marks[0].y, closeTo(15, .01));
      expect(marks[2].y - marks[1].y, greaterThan(16));
      expect(sheet.rowHeightAt(0), SmlWorksheet.rowHeightFromExcel(16));
    });

    test('snaps a short centered Times heading in a default Calibri row', () {
      final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="11"/><name val="Times New Roman"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0" xfId="0"/>
    <xf fontId="1" xfId="0" applyFont="1" applyAlignment="1">
      <alignment horizontal="center" vertical="center" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1">
    <cellStyle name="Normal" xfId="0" builtinId="0"/>
  </cellStyles>
</styleSheet>""");
      final sheet =
          SmlWorksheet(
              name: 'Print headings',
              sheetId: 1,
              pageSetup: SmlPageSetup(paperSize: 9),
            )
            ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
            ..printArea = SmlRange.parse('A1')
            ..setColumnWidth(0, 180);
      sheet.cellA1('A1')
        ..value = 'Order_reference'
        ..styleIndex = 1
        ..horizontalAlign = SmlHAlign.center
        ..wrapText = true;
      final book = SmlWorkbook(sheets: [sheet], styles: styles);
      final fonts = OfficeFontSet(
        primary: printFont,
        faces: [OfficeFontFace(font: printFont, family: 'Times New Roman')],
      );
      final bytes = OfficePrint.workbook(book, fonts: fonts);
      expect(
        _inflated(bytes).join(),
        matches(RegExp(r'1 0 0 -1 [\d.]+ 68(?:\.0+)? Tm')),
      );
    });

    test('Arial print headings preserve the native pitch around merges', () {
      final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="3">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="10"/><name val="Arial"/></font>
    <font><sz val="12"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="4">
    <xf fontId="0" xfId="0"/>
    <xf fontId="1" xfId="0" applyFont="1"/>
    <xf fontId="1" xfId="0" applyFont="1" applyAlignment="1">
      <alignment horizontal="center" vertical="center" wrapText="1"/>
    </xf>
    <xf fontId="2" xfId="0" applyFont="1"/>
  </cellXfs>
  <cellStyles count="1">
    <cellStyle name="Normal" xfId="0" builtinId="0"/>
  </cellStyles>
</styleSheet>""");

      double bodyPosition(double titleHeight, {required bool automatic}) {
        final sheet =
            SmlWorksheet(
                name: 'Merged headings',
                sheetId: 1,
                pageSetup: SmlPageSetup()..importedWithoutPageSetup = true,
                columnProperties: {
                  0: {'style': '1'},
                },
              )
              ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(13)
              ..printArea = SmlRange.parse('A1:B5')
              ..setColumnWidth(0, 100)
              ..setColumnWidth(1, 150)
              ..mergeAndCenter(SmlRange.parse('A1:B1'))
              ..mergeAndCenter(SmlRange.parse('A2:A4'));
        sheet.cellA1('A1')
          ..value = 'Title'
          ..styleIndex = 3
          ..fontSize = 12;
        sheet.cellA1('A2')
          ..value = 'Heading'
          ..styleIndex = 2
          ..fontSize = 10
          ..wrapText = true;
        sheet.cellA1('B2')
          ..value = 'Heading'
          ..styleIndex = 2
          ..fontSize = 10
          ..wrapText = true;
        for (final ref in ['B3', 'B4', 'B5']) {
          sheet.cellA1(ref)
            ..styleIndex = 1
            ..fontSize = 10;
        }
        sheet.cellA1('B5').value = 'Body';
        sheet.importRowHeight(
          0,
          SmlWorksheet.rowHeightFromExcel(titleHeight),
          automatic: automatic,
        );
        sheet.importRowHeight(
          1,
          SmlWorksheet.rowHeightFromExcel(14),
          automatic: automatic,
        );
        final book = SmlWorkbook(sheets: [sheet], styles: styles);
        return PdfFile.open(
          OfficePrint.workbook(book, font: printFont),
        ).displayList(0).runs.singleWhere((run) => run.text == 'Body').y;
      }

      final expected = bodyPosition(15, automatic: false);
      expect(bodyPosition(16, automatic: true), closeTo(expected, .01));
      expect(bodyPosition(16, automatic: false), closeTo(expected + 1, .01));
    });

    test('projects automatic Times rows on a fractional Fira screen grid', () {
      final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Fira Sans"/></font>
    <font><sz val="12"/><name val="Times New Roman"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0" xfId="0"/>
    <xf fontId="1" xfId="0" applyFont="1" applyAlignment="1">
      <alignment vertical="center" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1">
    <cellStyle name="Normal" xfId="0" builtinId="0"/>
  </cellStyles>
</styleSheet>""");
      SmlWorksheet worksheet(double normalHeight, List<double> heights) {
        final sheet =
            SmlWorksheet(
                name: 'Print rows',
                sheetId: 1,
                pageSetup: SmlPageSetup(paperSize: 9),
              )
              ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(
                normalHeight,
              )
              ..printArea = SmlRange.parse('A1:B8')
              ..setColumnWidth(0, 100)
              ..setColumnWidth(1, 120);
        for (final (row, height) in heights.indexed) {
          sheet.row(row).nativeLayout = (
            styleIndex: null,
            customFormat: false,
            thickTop: false,
            thickBottom: true,
          );
          sheet.importRowHeight(
            row,
            SmlWorksheet.rowHeightFromExcel(height),
            automatic: row != 5,
          );
        }
        for (final (row, label) in [
          (1, 'One'),
          (2, 'One two three four five six'),
          (3, 'One\nTwo\nThree'),
          (4, null),
          (5, 'Manual'),
        ]) {
          sheet.cell(SmlCellRef(1, row))
            ..value = label
            ..styleIndex = 1
            ..fontSize = 12
            ..wrapText = true;
        }
        for (final row in [1, 2, 3, 5, 6, 7]) {
          sheet.cell(SmlCellRef(0, row))
            ..value = 'X'
            ..fontSize = 11;
        }
        return sheet;
      }

      List<double> markPositions(SmlWorksheet sheet) {
        final book = SmlWorkbook(sheets: [sheet], styles: styles);
        return PdfFile.open(OfficePrint.workbook(book, font: printFont))
            .displayList(0)
            .runs
            .where((run) => run.text == 'X')
            .map((run) => run.y)
            .toList();
      }

      final screenHeights = [14.4, 16.2, 16.2, 47.4, 16.2, 16.2];
      final source = worksheet(13.8, screenHeights);
      final projected = worksheet(14, [15, 18, 35, 52, 17, 16.2]);
      final expected = markPositions(projected);
      expect(expected, hasLength(6));
      expect(markPositions(source), expected);
      expect(
        source.rowHeights.values,
        screenHeights.map(SmlWorksheet.rowHeightFromExcel),
      );
    });

    test('inferred portrait print refits wrapped Arial screen rows', () {
      final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Fira Sans"/></font>
    <font><sz val="10"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="3">
    <xf fontId="0" xfId="0"/>
    <xf fontId="1" xfId="0" applyFont="1" applyAlignment="1">
      <alignment vertical="top"/>
    </xf>
    <xf fontId="1" xfId="0" applyFont="1" applyAlignment="1">
      <alignment wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1">
    <cellStyle name="Normal" xfId="0" builtinId="0"/>
  </cellStyles>
</styleSheet>""");
      final sheet =
          SmlWorksheet(
              name: 'Wrapped rows',
              sheetId: 1,
              pageSetup: SmlPageSetup()..importedWithoutPageSetup = true,
            )
            ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(12.5)
            ..printArea = SmlRange.parse('A1:B5')
            ..setColumnWidth(0, 100)
            ..setColumnWidth(1, 140 * 4 / 3);
      for (final row in [0, 1, 3, 4]) {
        sheet.cell(SmlCellRef(0, row))
          ..value = 'X'
          ..styleIndex = 1
          ..fontSize = 10;
      }
      for (final (row, label) in ['One\nTwo', 'First\n${'A' * 19}'].indexed) {
        sheet.cell(SmlCellRef(1, row))
          ..value = label
          ..styleIndex = 2
          ..fontSize = 10
          ..wrapText = true;
        sheet.importRowHeight(
          row,
          SmlWorksheet.rowHeightFromExcel(25),
          automatic: true,
        );
      }
      sheet.setRowHeight(3, SmlWorksheet.rowHeightFromExcel(25));
      final book = SmlWorkbook(sheets: [sheet], styles: styles);
      final marks = PdfFile.open(
        OfficePrint.workbook(book, font: printFont),
      ).displayList(0).runs.where((run) => run.text == 'X').toList();
      expect(marks, hasLength(4));
      expect(marks[1].y - marks[0].y, closeTo(28, .01));
      expect(marks[2].y - marks[1].y, closeTo(42 + 13, .01));
      expect(marks[3].y - marks[2].y, closeTo(25, .01));
    });

    test('an inherited Arial grid projects fixed and automatic print rows', () {
      final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="10"/><name val="Aptos Narrow"/></font>
    <font><sz val="10"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="4">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="1" applyFont="1"/>
    <xf xfId="0" fontId="1" applyFont="1" applyAlignment="1">
      <alignment vertical="top" horizontal="left" wrapText="1"/>
    </xf>
    <xf xfId="0" fontId="1" applyFont="1" applyAlignment="1">
      <alignment vertical="center" horizontal="center" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>""");
      final sheet =
          SmlWorksheet(
              name: 'Rows',
              sheetId: 1,
              pageSetup: SmlPageSetup(),
              columnProperties: {
                for (var col = 0; col < SmlWorksheet.excelColumnCount; col++)
                  col: {'style': '1'},
              },
            )
            ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
            ..printArea = SmlRange.parse('A1:B5')
            ..setColumnWidth(0, 130)
            ..setColumnWidth(1, 58 * 4 / 3);
      const screenHeights = <double?>[null, 22.5, 30, 68.25, null];
      for (final (row, height) in screenHeights.indexed) {
        if (height != null) {
          sheet.setRowHeight(row, SmlWorksheet.rowHeightFromExcel(height));
        }
        sheet.cell(SmlCellRef(0, row))
          ..value = 'Row$row'
          ..styleIndex = 2
          ..fontSize = 10
          ..wrapText = true;
      }
      sheet.cellA1('B1')
        ..value = 'WWWWWW'
        ..styleIndex = 3
        ..horizontalAlign = SmlHAlign.center
        ..fontSize = 10
        ..wrapText = true;
      final book = SmlWorkbook(sheets: [sheet], styles: styles);
      final pdf = PdfFile.open(OfficePrint.workbook(book, font: printFont));
      final labels = <double, StringBuffer>{};
      for (final run in pdf.displayList(0).runs.where((run) => run.x < 130)) {
        labels.putIfAbsent(run.y, StringBuffer.new).write(run.text);
      }
      expect(labels.values.map((label) => label.toString()), [
        'Row0',
        'Row1',
        'Row2',
        'Row3',
        'Row4',
      ]);
      final rows = labels.keys.toList();
      expect([
        for (var row = 1; row < rows.length; row++) rows[row] - rows[row - 1],
      ], [26, 21, 27, 63].map((height) => closeTo(height, 0.01)));
      expect(sheet.rowHeightAt(1), SmlWorksheet.rowHeightFromExcel(22.5));
    });

    for (final family in ['Arial', 'Unavailable Workbook Font']) {
      test('compact portrait rows use printer heights with $family', () {
        final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="10"/><name val="$family"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="4">
    <xf xfId="0" fontId="0" applyAlignment="1">
      <alignment vertical="top" horizontal="left"/>
    </xf>
    <xf xfId="0" fontId="1" applyFont="1"/>
    <xf xfId="0" fontId="1" applyFont="1" applyAlignment="1">
      <alignment vertical="top" horizontal="left"/>
    </xf>
    <xf xfId="0" fontId="1" applyFont="1" applyAlignment="1">
      <alignment vertical="top" horizontal="left" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>""");
        final sheet =
            SmlWorksheet(
                name: 'Rows',
                sheetId: 1,
                pageSetup: SmlPageSetup(
                  paperSize: 9,
                  orientation: SmlPageOrientation.portrait,
                  marginTopIn: 20 / 25.4,
                ),
                columnProperties: {
                  for (var col = 0; col < SmlWorksheet.excelColumnCount; col++)
                    col: {'style': '1'},
                },
              )
              ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(
                12.75,
              )
              ..printArea = SmlRange.parse('A1:B10')
              ..setColumnWidth(0, 130)
              ..setColumnWidth(1, 42);
        const screenHeights = <double?>[
          24.95,
          24.95,
          12.75,
          38.25,
          82.9,
          131.25,
          139.15,
          null,
          null,
          null,
        ];
        for (final (row, height) in screenHeights.indexed) {
          if (height != null) {
            sheet.setRowHeight(row, SmlWorksheet.rowHeightFromExcel(height));
          }
          sheet.cell(SmlCellRef(0, row))
            ..value = 'X'
            ..styleIndex = 0
            ..fontSize = 11;
        }
        sheet.cellA1('B1')
          ..value = 'nnZ'
          ..styleIndex = 2
          ..fontSize = 10;
        sheet.cellA1('B4')
          ..value = 'pp pp'
          ..styleIndex = 3
          ..fontSize = 10
          ..wrapText = true;
        sheet.cellA1('B8')
          ..value = 't'
          ..styleIndex = 3
          ..fontSize = 10
          ..wrapText = true;
        sheet.cellA1('B9')
          ..value = 'v'
          ..styleIndex = 2
          ..fontSize = 10;
        final book = SmlWorkbook(sheets: [sheet], styles: styles);
        final page = PdfFile.open(
          OfficePrint.workbook(book, font: printFont),
        ).displayList(0);
        final rows = page.runs.where((run) => run.text == 'X').toList();
        expect(rows, hasLength(10));
        expect(
          [
            for (var row = 1; row < rows.length; row++)
              rows[row].y - rows[row - 1].y,
          ],
          [
            23,
            23,
            12,
            35,
            77,
            122,
            130,
            if (family == 'Arial') 13 else 12,
            12,
          ].map((height) => closeTo(height, .01)),
        );
        expect(sheet.rowHeightAt(0), SmlWorksheet.rowHeightFromExcel(24.95));
        if (family == 'Arial') {
          final glyphs = page.ops
              .whereType<PdfDrawText>()
              .where((glyph) => glyph.text == 'n')
              .toList();
          expect(glyphs, hasLength(2));
          expect(glyphs.first.y, closeTo(57, .001));
          final advance =
              printFont.advanceWidth(printFont.glyphIdFor(0x6e)) *
              10 /
              printFont.unitsPerEm;
          expect(glyphs[1].x - glyphs[0].x, closeTo(advance.round(), .001));
          final wrappedBaselines = page.ops
              .whereType<PdfDrawText>()
              .where((glyph) => glyph.text == 'p')
              .map((glyph) => glyph.y)
              .toSet();
          expect(wrappedBaselines, [115, 128].map((y) => closeTo(y, .001)));

          sheet
            ..printArea = null
            ..setColumnWidth(1, 300)
            ..setColumnWidth(2, 400)
            ..cellA1('B1').value = 'n' * 80;
          final continued = PdfFile.open(
            OfficePrint.workbook(book, font: printFont),
          );
          expect(continued.pageCount, 2);
          for (var index = 0; index < continued.pageCount; index++) {
            final bandGlyphs = continued
                .displayList(index)
                .ops
                .whereType<PdfDrawText>()
                .where((glyph) => glyph.text == 'n')
                .toList();
            expect(bandGlyphs, hasLength(greaterThan(2)));
            expect(bandGlyphs.first.y, closeTo(57, .001));
            expect(
              bandGlyphs[1].x - bandGlyphs[0].x,
              closeTo(advance.round(), .001),
            );
          }
        }
      });
    }

    test('inherited Arial rows paginate without a blank final band', () {
      final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="10"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="3">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="1" applyFont="1"/>
    <xf xfId="0" fontId="1" applyFont="1" applyAlignment="1">
      <alignment horizontal="left" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>""");
      final sheet =
          SmlWorksheet(
              name: 'Rows',
              sheetId: 1,
              pageSetup: SmlPageSetup(
                marginTopIn: 70.85 / 72,
                marginBottomIn: 70.85 / 72,
              ),
              columnProperties: {
                for (var col = 0; col < SmlWorksheet.excelColumnCount; col++)
                  col: {'style': '1'},
              },
            )
            ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(
              12.75,
            )
            ..headerFooter = SmlHeaderFooter(alignWithMargins: false)
            ..setColumnWidth(0, 440 * 4 / 3)
            ..setColumnWidth(1, 200 * 4 / 3);
      for (var row = 0; row < 58; row++) {
        sheet.cell(SmlCellRef(0, row))
          ..value = row == 57 ? 'Final row' : 'Left'
          ..styleIndex = row < 11 ? 2 : 1
          ..fontSize = 10
          ..wrapText = row < 11;
        if (row >= 11 && row <= 24) {
          sheet.setRowHeight(row, SmlWorksheet.rowHeightFromExcel(14.25));
        }
      }
      sheet.cellA1('B1')
        ..value = 'Right'
        ..styleIndex = 1
        ..fontSize = 10;

      final book = SmlWorkbook(sheets: [sheet], styles: styles);
      final pdf = PdfFile.open(OfficePrint.workbook(book, font: printFont));
      expect(pdf.pageCount, 3);
      final baselines = pdf.displayList(0).runs.map((run) => run.y).toSet();
      expect(baselines, hasLength(57));
      expect(baselines.elementAt(1) - baselines.first, closeTo(12, .01));
      expect(pdf.displayList(1).runs.map((run) => run.text), ['Final row']);
      expect(pdf.displayList(2).runs.map((run) => run.text), ['Right']);

      final landscape =
          SmlWorksheet(
              name: 'Landscape',
              sheetId: 2,
              pageSetup: SmlPageSetup(
                orientation: SmlPageOrientation.landscape,
                scale: 47,
                marginTopIn: 70.85 / 72,
                marginBottomIn: 70.85 / 72,
              ),
              columnProperties: sheet.columnProperties,
            )
            ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(
              12.75,
            )
            ..setColumnWidth(0, 300);
      for (var row = 0; row < 107; row++) {
        landscape.cell(SmlCellRef(0, row))
          ..value = 'Row'
          ..styleIndex = 1
          ..fontSize = 10;
      }
      final scaledBook = SmlWorkbook(sheets: [landscape], styles: styles);
      final scaledPdf = PdfFile.open(
        OfficePrint.workbook(scaledBook, font: printFont),
      );
      expect(scaledPdf.pageCount, 2);
      final scaledBaselines = scaledPdf
          .displayList(0)
          .runs
          .map((run) => run.y)
          .toSet();
      expect(scaledBaselines, hasLength(80));
      expect(
        scaledBaselines.elementAt(1) - scaledBaselines.first,
        closeTo(12 * .47, .01),
      );
    });

    test('automatic Aptos Narrow rows use the largest printed line pitch', () {
      const sizes = [12, 17, 18, 19, 24];
      const cachedHeights = [16.0, 22.75, 24.0, 25.25, 32.0];
      final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="${sizes.length}">
    ${sizes.map((size) => '<font><sz val="$size"/><name val="Aptos Narrow"/></font>').join()}
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="${sizes.length + 1}">
    <xf xfId="0" fontId="0" applyAlignment="1"><alignment vertical="top"/></xf>
    ${sizes.asMap().keys.map((index) => '<xf xfId="0" fontId="$index" applyFont="1"/>').join()}
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>""");
      final sheet =
          SmlWorksheet(name: 'Rows', sheetId: 1, pageSetup: SmlPageSetup())
            ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(16)
            ..setColumnWidth(1, 150);
      for (final (row, height) in cachedHeights.indexed) {
        sheet.importRowHeight(
          row,
          SmlWorksheet.rowHeightFromExcel(height),
          automatic: true,
        );
        sheet.cell(SmlCellRef(0, row))
          ..value = 'Row $row'
          ..fontSize = 12;
        sheet.cell(SmlCellRef(1, row))
          ..value = 'Sample'
          ..styleIndex = row + 1
          ..fontSize = sizes[row].toDouble();
      }
      sheet.cell(SmlCellRef(0, sizes.length))
        ..value = 'Row ${sizes.length}'
        ..fontSize = 12;
      final book = SmlWorkbook(sheets: [sheet], styles: styles);
      final pdf = PdfFile.open(OfficePrint.workbook(book, font: printFont));
      final runs = pdf.displayList(0).runs;
      final rows = [
        for (var row = 0; row <= sizes.length; row++)
          runs.singleWhere((run) => run.text == 'Row $row').y,
      ];
      expect([
        for (var row = 1; row < rows.length; row++) rows[row] - rows[row - 1],
      ], [15, 21, 22, 23, 30].map((height) => closeTo(height, 0.01)));
      final samples = runs.where((run) => run.text == 'Sample').toList();
      expect(samples, hasLength(sizes.length));
      for (final sample in samples.skip(1)) {
        expect(sample.x - samples.first.x, closeTo(1, 0.01));
      }
      expect(
        book.firstSheet.rowHeightAt(2),
        SmlWorksheet.rowHeightFromExcel(24),
      );
    });

    test('cached Arial notes use the printer line pitch on a Calibri grid', () {
      final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="10"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="1" applyFont="1" applyAlignment="1">
      <alignment wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
      final sheet = SmlWorksheet(name: 'Rows', sheetId: 1)
        ..pageSetup = SmlPageSetup(paperSize: 9, marginTopIn: 20 / 25.4)
        ..printArea = SmlRange.parse('A1:B3')
        ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
        ..setColumnWidth(0, 100)
        ..setColumnWidth(1, 120)
        ..importRowHeight(
          1,
          SmlWorksheet.rowHeightFromExcel(26.25),
          automatic: true,
        );
      sheet.cellA1('A1').value = 'First row';
      sheet.cellA1('A3').value = 'Following row';
      sheet.cellA1('B2')
        ..value = 'January February March April'
        ..styleIndex = 1
        ..fontSize = 10
        ..wrapText = true;
      sheet.row(1).nativeBaselineDescentPx = .25;
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      );
      final pdf = PdfFile.open(OfficePrint.workbook(book, font: printFont));
      final runs = pdf.displayList(0).runs;
      final first = runs.firstWhere((run) => run.text.startsWith('First'));
      final following = runs.firstWhere(
        (run) => run.text.startsWith('Following'),
      );
      expect(following.y - first.y, closeTo(14 + 27, .01));
      expect(
        book.firstSheet.rowHeightAt(1),
        SmlWorksheet.rowHeightFromExcel(26.25),
      );
    });

    test('the 18-point Aptos Narrow grid projects cached print rows', () {
      final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="12"/><name val="Aptos Narrow"/></font>
    <font><sz val="10"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="1" applyFont="1" applyAlignment="1">
      <alignment vertical="top"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
      const heights = [19.0, 20.0, null, 29.0, 57.0, null];
      final sheet = SmlWorksheet(name: 'Rows', sheetId: 1)
        ..pageSetup = SmlPageSetup(paperSize: 9)
        ..printArea = SmlRange.parse('A1:A6')
        ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(18)
        ..setColumnWidth(0, 144);
      for (final (row, height) in heights.indexed) {
        sheet.cell(SmlCellRef(0, row))
          ..value = 'X'
          ..styleIndex = 1
          ..fontSize = 10;
        if (height != null) {
          sheet.importRowHeight(
            row,
            SmlWorksheet.rowHeightFromExcel(height),
            automatic: true,
          );
          sheet.row(row).nativeBaselineDescentPx = .25;
        }
      }
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      );
      final pdf = PdfFile.open(OfficePrint.workbook(book, font: printFont));
      final baselines = pdf
          .displayList(0)
          .runs
          .where((run) => run.text == 'X')
          .map((run) => run.y)
          .toList();
      expect(baselines, hasLength(6));
      expect([
        for (var i = 1; i < baselines.length; i++)
          baselines[i] - baselines[i - 1],
      ], [17, 18, 17, 27, 53].map((height) => closeTo(height, .01)));
      expect(
        book.firstSheet.rowHeightAt(4),
        SmlWorksheet.rowHeightFromExcel(57),
      );
    });

    test('the native Aptos Narrow grid adjusts fixed print rows', () {
      final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="12"/><name val="Aptos Narrow"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf xfId="0" fontId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>""");
      final heights = [17.0, 18.0, 19.0, 21.0, 24.0, 28.0, 30.0];
      final sheet = SmlWorksheet(
        name: 'Rows',
        sheetId: 1,
        pageSetup: SmlPageSetup(),
      )..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(16);
      for (final (row, height) in heights.indexed) {
        sheet.setRowHeight(row, SmlWorksheet.rowHeightFromExcel(height));
        sheet.cell(SmlCellRef(0, row))
          ..value = 'X'
          ..fontSize = 12;
      }
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      );
      final pdf = PdfFile.open(
        OfficePrint.workbook(
          book,
          font: printFont,
          options: const PdfSheetPrintOptions(
            useWorksheetPageSetup: true,
            paperOverride: (width: 120, height: 300),
            marginOverride: 12,
          ),
        ),
      );
      expect(pdf.pageCount, 1);
      final content = pdf.store.streamBytes(pdf.pageDict(0)['Contents'])!;
      final baselines = RegExp(r'1 0 0 -1 [-.0-9]+ ([-.0-9]+) Tm')
          .allMatches(String.fromCharCodes(content))
          .map((match) => double.parse(match[1]!))
          .toList();
      expect(baselines.first, closeTo(25, 0.01));
      expect([
        for (var i = 1; i < baselines.length; i++)
          baselines[i] - baselines[i - 1],
      ], [17, 17, 19, 22, 26, 30].map((height) => closeTo(height, 0.01)));
    });
  });

  test(
    'native centered worksheet labels keep their visible PDF text together',
    () {
      final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <cellXfs count="1"><xf applyAlignment="1">
    <alignment horizontal="center" vertical="center"/>
  </xf></cellXfs>
</styleSheet>""");
      final sheet = SmlWorksheet(name: 'Labels', sheetId: 1)
        ..pageSetup = SmlPageSetup()
        ..printArea = SmlRange.parse('A1:A2');
      sheet.setColumnWidth(0, 160);
      sheet.cellA1('A1')
        ..value = 'Centered label'
        ..horizontalAlign = SmlHAlign.center;
      sheet.cellA1('A2')
        ..value = 'LEFTEND xxxxxxxxxxx center xxxxxxxxxxx RIGHTEND'
        ..horizontalAlign = SmlHAlign.center;
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      );
      final pdf = PdfFile.open(OfficePrint.workbook(book, font: font));
      final labels = pdf.displayList(0).runs.map((run) => run.text).toList();
      expect(labels, hasLength(2));
      expect(labels.first, 'Centered label');
      expect(labels.last, contains('center'));
      expect(labels.last, isNot(contains('LEFTEND')));
      expect(labels.last, isNot(contains('RIGHTEND')));
    },
  );

  test('native vertical alignment positions PDF cell text', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <cellStyleXfs count="1"><xf><alignment vertical="top"/></xf></cellStyleXfs>
  <cellXfs count="3">
    <xf xfId="0" applyAlignment="0"><alignment vertical="bottom"/></xf>
    <xf><alignment vertical="center"/></xf>
    <xf><alignment vertical="bottom"/></xf>
  </cellXfs>
</styleSheet>''');
    final sheet = SmlWorksheet(
      name: 'Aligned',
      sheetId: 1,
      pageSetup: SmlPageSetup(),
    );
    sheet.rowHeights[0] = SmlWorksheet.rowHeightFromExcel(60);
    for (final (column, label) in ['T', 'C', 'B'].indexed) {
      sheet.cell(SmlCellRef(column, 0))
        ..styleIndex = column
        ..value = label;
    }
    final book = SmlWorkbook(sheets: [sheet], styles: styles);
    final pdf = PdfFile.open(OfficePrint.workbook(book));
    final runs = pdf.displayList(0).runs;
    double y(String text) => runs.singleWhere((run) => run.text == text).y;
    expect(y('C') - y('T'), closeTo(23.5, 0.5));
    expect(y('B') - y('C'), closeTo(23.5, 0.5));

    final derived = styles.xfFor(align: SmlHAlign.center, baseStyleIndex: 0);
    expect(styles.verticalAlignAt(derived), SmlVAlign.top);
    final reopened = SmlStyleSheet.parse(styles.toXml());
    expect(reopened.verticalAlignAt(derived), SmlVAlign.top);
  });

  test('worksheet page tokens count the selected print job', () {
    final first = SmlWorksheet(
      name: 'First',
      sheetId: 1,
      pageSetup: SmlPageSetup(firstPageNumber: 3, useFirstPageNumber: true),
      headerFooter: SmlHeaderFooter(footerCenter: 'Page &P of &N'),
    );
    first
      ..cellA1('A1').value = 'First page'
      ..cellA1('A2').value = 'Second page'
      ..importManualPageBreak(1, rows: true);
    final blank = SmlWorksheet(name: 'Blank', sheetId: 2);
    final last = SmlWorksheet(
      name: 'Last',
      sheetId: 3,
      pageSetup: SmlPageSetup(firstPageNumber: 7, useFirstPageNumber: true),
      headerFooter: SmlHeaderFooter(footerCenter: 'Page &P of &N'),
    )..cellA1('A1').value = 'Last page';
    final book = SmlWorkbook(sheets: [first, blank, last]);

    final all = PdfFile.open(OfficePrint.workbook(book));
    expect(all.pageCount, 3);
    for (var i = 0; i < all.pageCount; i++) {
      expect(
        all.displayList(i).runs.map((run) => run.text),
        contains('Page ${i + 3} of 3'),
      );
    }
    final selected = PdfFile.open(
      OfficePrint.workbook(
        book,
        settings: const OfficePrintSettings(pageFrom: 3, pageTo: 3),
      ),
    );
    expect(selected.pageCount, 1);
    expect(
      selected.displayList(0).runs.map((run) => run.text),
      contains('Page 7 of 1'),
    );
  });

  test(
    'sheet print includes empty fills and borders within the print area',
    () {
      final sheet = SmlWorksheet(
        name: 'Template',
        sheetId: 1,
        pageSetup: SmlPageSetup(
          paperWidthIn: 2.5,
          marginLeftIn: 15 / 72,
          marginRightIn: 15 / 72,
        ),
      );
      sheet
        ..cellA1('A1').value = 'Form'
        ..cellA1('B1').fillRgb = 'FFFF00'
        ..cellA1('C1').borderRgb = '000000'
        ..cellA1('D1').fontBold = true;
      for (var col = 0; col < 4; col++) {
        sheet.setColumnWidth(col, 120);
      }
      final book = SmlWorkbook(sheets: [sheet]);
      expect(_pageCount(OfficePrint.workbook(book)), 3);

      sheet.printArea = SmlRange.parse('A1:B1');
      expect(_pageCount(OfficePrint.workbook(book)), 2);
    },
  );

  test('native Arial forms preserve print row pitch and text alignment', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="12"/><name val="Arial"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="0" numFmtId="49" applyNumberFormat="1"/>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(
      name: 'Form',
      sheetId: 1,
      pageSetup: SmlPageSetup(),
      headerFooter: SmlHeaderFooter(
        headerLeft: '&"Arial,Fett"H',
        alignWithMargins: false,
      ),
    )..printArea = SmlRange.parse('A1:A3');
    for (final row in [0, 2]) {
      sheet.importRowHeight(
        row,
        SmlWorksheet.rowHeightFromExcel(16.5),
        automatic: true,
      );
      sheet.row(row).nativeLayout = (
        styleIndex: null,
        customFormat: false,
        thickTop: false,
        thickBottom: true,
      );
    }
    sheet.setRowHeight(1, SmlWorksheet.rowHeightFromExcel(31.5));
    sheet.cellA1('A1').value = 'X';
    sheet.cellA1('A2')
      ..styleIndex = 1
      ..formula = 'B1'
      ..value = 0;
    sheet.cellA1('A3').value = 'Y';
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final pdf = PdfFile.open(OfficePrint.workbook(book, font: font));
    final runs = pdf.displayList(0).runs;
    PdfTextRun at(String text) => runs.singleWhere((run) => run.text == text);
    expect(at('0').x, closeTo(at('X').x, 0.01));
    expect(at('0').y - at('X').y, closeTo(29, 0.01));
    expect(at('Y').y - at('0').y, closeTo(16, 0.01));
    expect(at('H').x, closeTo(55, 0.01));
  });

  test('the hidden column after a print area suppresses its right border', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <borders count="2"><border/><border><right style="medium"/></border></borders>
  <cellXfs count="2"><xf/><xf borderId="1" applyBorder="1"/></cellXfs>
</styleSheet>''');
    final sheet = SmlWorksheet(
      name: 'Form',
      sheetId: 1,
      pageSetup: SmlPageSetup(),
    )..printArea = SmlRange.parse('A1:A1');
    sheet.cellA1('A1')
      ..styleIndex = 1
      ..value = 'X';
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    String content() => _inflated(OfficePrint.workbook(book)).join();
    expect(content(), contains(' l\nS'));
    book.firstSheet.columnProperties[1] = {'hidden': '1'};
    expect(content(), isNot(contains(' l\nS')));
  });

  test('implicit print columns use Normal digits and print padding', () {
    final book = SheetDeserializer().readBytes(
      File(
        'test/fixtures/fidelity/sheet-normal-font-native.xlsx',
      ).readAsBytesSync(),
    );
    final sheet = book.firstSheet;
    sheet
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1:B1')
      ..importDefaultColumnWidth();
    sheet.columnWidths.clear();
    sheet.importColumnWidth(0, 7);
    final normal = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationMono-Regular.ttf',
      ).readAsBytesSync(),
    );
    const options = PdfSheetPrintOptions(
      useWorksheetPageSetup: true,
      paperOverride: (width: 220, height: 300),
      marginOverride: 10,
    );
    expect(
      _pageCount(OfficePrint.workbook(book, font: normal, options: options)),
      2,
    );
    sheet.setColumnWidth(1, 40);
    expect(
      _pageCount(OfficePrint.workbook(book, font: normal, options: options)),
      1,
    );
  });

  test('authored 100% print truncates the A4 margins independently', () {
    PdfFile export(double top, double bottom, {double? marginOverride}) {
      final sheet = SmlWorksheet(name: 'Pagination', sheetId: 1)
        ..pageSetup = SmlPageSetup(
          paperSize: 9,
          marginTopIn: top / 72,
          marginBottomIn: bottom / 72,
        )
        ..printArea = SmlRange.parse('A1:A3');
      for (final (row, points) in [240.0, 240.0, 249.0].indexed) {
        sheet.setRowHeight(row, SmlWorksheet.rowHeightFromExcel(points));
        sheet.cell(SmlCellRef(0, row)).value = 'Row ${row + 1}';
      }
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
      );
      return PdfFile.open(
        OfficePrint.workbook(
          book,
          options: PdfSheetPrintOptions(
            useWorksheetPageSetup: true,
            marginOverride: marginOverride,
          ),
        ),
      );
    }

    expect(export(56.9, 57).pageCount, 2);
    expect(export(57, 56.9).pageCount, 2);
    expect(export(56.9, 56.9).pageCount, 1);
    expect(export(56.9, 56.9, marginOverride: 56.9).pageCount, 2);
  });

  test('native A4 column bands pack inside the snapped print boundaries', () {
    final sheet = SmlWorksheet(name: 'Bands', sheetId: 1)
      ..pageSetup = SmlPageSetup(
        paperSize: 9,
        marginLeftIn: .75,
        marginRightIn: .75,
      )
      ..printArea = SmlRange.parse('A1:B1')
      ..setColumnWidth(0, 400)
      ..setColumnWidth(1, 187 * 4 / 3)
      ..cellA1('A1').value = 'First'
      ..cellA1('B1').value = 'Next';
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    final native = PdfFile.open(OfficePrint.workbook(book));
    expect(native.pageCount, 2);
    expect(native.displayList(0).plainText, 'First');
    expect(native.displayList(1).plainText, 'Next');

    final overridden = PdfFile.open(
      OfficePrint.workbook(
        book,
        options: const PdfSheetPrintOptions(
          useWorksheetPageSetup: true,
          marginOverride: 54,
        ),
      ),
    );
    expect(overridden.pageCount, 1);
  });

  test(
    'native A4 packing truncates the paper and fractional margin separately',
    () {
      final sheet = SmlWorksheet(name: 'Bands', sheetId: 1)
        ..pageSetup = SmlPageSetup(
          paperSize: 9,
          marginLeftIn: .7,
          marginRightIn: .7,
        )
        ..printArea = SmlRange.parse('A1:B1')
        ..setColumnWidth(0, 274 * 4 / 3)
        ..setColumnWidth(1, 220 * 4 / 3)
        ..cellA1('A1').value = 'First'
        ..cellA1('B1').value = 'Next';
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
      );
      final pdf = PdfFile.open(OfficePrint.workbook(book));
      expect(pdf.pageCount, 1);
      expect(pdf.displayList(0).runs.map((run) => run.text), ['First', 'Next']);
    },
  );

  test('workbook PDF prints only visible sheets in the requested range', () {
    final first = SmlWorksheet(name: 'First', sheetId: 1)
      ..cellA1('A1').value = 'First marker';
    final hidden = SmlWorksheet(name: 'Hidden', sheetId: 2)
      ..hidden = true
      ..cellA1('A1').value = 'Hidden marker';
    final last = SmlWorksheet(name: 'Last', sheetId: 3)
      ..cellA1('A1').value = 'Last marker';
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [first, hidden, last])),
    );
    expect(book.sheets.map((sheet) => sheet.hidden), [false, true, false]);

    final native = PdfFile.open(OfficePrint.workbook(book));
    expect(native.pageCount, 2);
    expect(native.displayList(0).plainText, contains('First marker'));
    expect(native.displayList(1).plainText, contains('Last marker'));

    final range = PdfFile.open(
      OfficePrint.workbook(
        book,
        settings: const OfficePrintSettings(pageFrom: 2, landscape: true),
      ),
    );
    expect(range.pageCount, 1);
    expect(range.displayList(0).plainText, contains('Last marker'));

    final hiddenOnly = PdfFile.open(
      OfficePrint.workbook(
        book,
        settings: const OfficePrintSettings(pageFrom: 2, pageTo: 2),
      ),
    );
    expect(hiddenOnly.pageCount, 1);
    expect(hiddenOnly.displayList(0).plainText, isEmpty);
  });

  test('format-only tail rows do not multiply automatic page bands', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="0" applyAlignment="1"><alignment wrapText="1"/></xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Bands', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..setColumnWidth(0, 400 * 4 / 3)
      ..setColumnWidth(1, 400 * 4 / 3)
      ..cellA1('A1').value = 'Left'
      ..cellA1('B1').value = 'Right';
    for (var row = 0; row < 3; row++) {
      sheet.importRowHeight(
        row,
        SmlWorksheet.rowHeightFromExcel(400),
        automatic: false,
        authoredAttribute: '400',
      );
      if (row > 0) {
        sheet.cell(SmlCellRef(0, row)).styleIndex = 1;
        sheet.cell(SmlCellRef(1, row)).styleIndex = 1;
      }
    }
    final book = SmlWorkbook(sheets: [sheet], styles: styles);
    PdfFile printWorkbook() => PdfFile.open(OfficePrint.workbook(book));

    final inferred = printWorkbook();
    expect(inferred.pageCount, 2);
    expect(inferred.displayList(0).plainText.trim(), 'Left');
    expect(inferred.displayList(1).plainText.trim(), 'Right');

    sheet.headerFooter = SmlHeaderFooter(
      headerCenter: '&A',
      footerCenter: 'Page &P',
    );
    final withPageBands = printWorkbook();
    expect(withPageBands.pageCount, 2);
    expect(withPageBands.displayList(1).plainText, contains('Page 2'));

    sheet.printArea = SmlRange.parse('A1:B3');
    expect(printWorkbook().pageCount, 6);
    sheet.printArea = null;
    sheet.cellA1('B3').fillRgb = 'FFFF00';
    expect(printWorkbook().pageCount, 6);
  });

  test('automatic down-first pagination drops format-only drawing tails', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="0" applyAlignment="1"><alignment wrapText="1"/></xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Bands with art', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..setColumnWidth(0, 380 * 4 / 3)
      ..setColumnWidth(1, 380 * 4 / 3)
      ..cellA1('A1').value = 'First band'
      ..cellA1('B1').value = 'Second band';
    sheet
      ..importRowHeight(
        130,
        SmlWorksheet.rowHeightFromExcel(25),
        automatic: false,
        authoredAttribute: '25',
      )
      ..cellA1('A131').styleIndex = 1;
    sheet.drawings.add(
      SmlDrawing(
        col: 0,
        row: 1,
        importedEndMarker: (col: 0, row: 2, colEmu: 127000, rowEmu: 0),
        visual: OfficeVisual(
          kind: OfficeVisualKind.picture,
          imageBytes: PngBytes.studioCard(width: 8, height: 8),
        ),
      ),
    );
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );

    final pdf = PdfFile.open(OfficePrint.workbook(book));
    expect(pdf.pageCount, 2);
    expect(pdf.displayList(0).plainText, contains('First band'));
    expect(pdf.displayList(1).plainText, contains('Second band'));
    expect(pdf.displayList(0).ops.whereType<PdfDrawImage>(), hasLength(1));

    book.firstSheet.printArea = SmlRange.parse('A1:B131');
    expect(_pageCount(OfficePrint.workbook(book)), greaterThan(2));
  });

  test('landscape Calibri table projects cached rows before scaling', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Arial"/></font>
    <font><sz val="8"/><name val="Calibri"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="1" applyFont="1" applyAlignment="1">
      <alignment horizontal="left" vertical="top" wrapText="1" indent="2"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Table', sheetId: 1)
      ..pageSetup = SmlPageSetup(
        paperSize: 9,
        orientation: SmlPageOrientation.landscape,
        scale: 71,
      )
      ..printArea = SmlRange.parse('A1:A6')
      ..setColumnWidth(0, 240)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(14);
    for (final (row, label) in ['A', 'B', 'C', 'D', 'E'].indexed) {
      sheet.cell(SmlCellRef(0, row))
        ..value = label
        ..styleIndex = 1
        ..fontSize = 8
        ..wrapText = true
        ..horizontalAlign = SmlHAlign.left;
    }
    sheet.cellA1('A6')
      ..value = '${'abc ' * 10}abcii ABC\u2010tail'
      ..styleIndex = 1
      ..fontSize = 8
      ..wrapText = true
      ..horizontalAlign = SmlHAlign.left;
    for (final (row, points, automatic) in [
      (1, 21.0, true),
      (2, 31.5, true),
      (3, 16.5, false),
    ]) {
      sheet.importRowHeight(
        row,
        SmlWorksheet.rowHeightFromExcel(points),
        automatic: automatic,
        authoredAttribute: '$points',
      );
    }
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final fonts = OfficeFontSet(
      faces: [
        OfficeFontFace(font: face, family: 'Arial'),
        OfficeFontFace(font: face, family: 'Calibri'),
      ],
    );
    final marks = PdfFile.open(
      OfficePrint.workbook(book, fonts: fonts),
    ).displayList(0).ops.whereType<PdfDrawText>().toList();
    expect(marks.take(5).map((mark) => mark.text), ['A', 'B', 'C', 'D', 'E']);
    for (final (i, height) in [14, 24, 36, 16].indexed) {
      expect(marks[i + 1].y - marks[i].y, closeTo(height * .71, .001));
    }
    final caption = marks.skip(5).toList();
    final a = caption.firstWhere((mark) => mark.text == 'A');
    final hyphen = caption.firstWhere((mark) => mark.text == '\u2010');
    final tail = caption.firstWhere((mark) => mark.text == 't');
    expect(a.y, greaterThan(caption.first.y));
    expect(hyphen.y, closeTo(a.y, .001));
    expect(tail.y, closeTo(a.y, .001));
  });

  test('trailing blank print pages are omitted from an inferred range', () {
    final sheet = SmlWorksheet(name: 'Form', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..setColumnWidth(0, 100)
      ..setColumnWidth(1, 100)
      ..cellA1('A1').value = 'First'
      ..cellA1('A3').value = 'Third'
      ..cellA1('B1').borderRgb = '000000'
      ..cellA1('B2').fillRgb = 'FFFFFF'
      ..cellA1('B3').fillRgb = 'FFFFFF';
    for (var row = 0; row < 3; row++) {
      sheet.setRowHeight(row, 100);
    }
    const options = PdfSheetPrintOptions(
      useWorksheetPageSetup: true,
      paperOverride: (width: 140, height: 120),
      marginOverride: 10,
    );
    final book = SmlWorkbook(sheets: [sheet]);
    expect(_pageCount(OfficePrint.workbook(book, options: options)), 4);

    sheet.printArea = SmlRange.parse('A1:B3');
    expect(_pageCount(OfficePrint.workbook(book, options: options)), 6);
  });

  test(
    'manual breaks keep intervening but omit trailing blank print pages',
    () {
      final sheet = SmlWorksheet(name: 'Manual breaks', sheetId: 1)
        ..pageSetup = SmlPageSetup()
        ..setColumnWidth(0, 100)
        ..setColumnWidth(1, 100)
        ..cellA1('A1').value = 'First'
        ..cellA1('A3').value = 'Third'
        ..cellA1('B1').value = 'Fourth'
        ..cellA1('B3').fillRgb = 'FFFFFF'
        ..importManualPageBreak(1, rows: true)
        ..importManualPageBreak(2, rows: true)
        ..importManualPageBreak(1, rows: false);
      const options = PdfSheetPrintOptions(
        useWorksheetPageSetup: true,
        paperOverride: (width: 190, height: 160),
        marginOverride: 10,
      );
      final book = SmlWorkbook(sheets: [sheet]);
      final inferred = PdfFile.open(
        OfficePrint.workbook(book, options: options),
      );
      expect(inferred.pageCount, 4);
      expect(
        List.generate(
          4,
          (index) => inferred.displayList(index).plainText.trim(),
        ),
        ['First', '', 'Third', 'Fourth'],
      );

      sheet.printArea = SmlRange.parse('A1:B3');
      expect(_pageCount(OfficePrint.workbook(book, options: options)), 6);
    },
  );

  test('worksheet PDF prints static form checkboxes in the print area', () {
    final sheet = SmlWorksheet(name: 'Checklist', sheetId: 1)
      ..pageSetup = SmlPageSetup(scale: 80)
      ..printArea = SmlRange.parse('A1:B3');
    final package = SheetSerializer().write(SmlWorkbook(sheets: [sheet]));
    const sheetUri = '/xl/worksheets/sheet1.xml';
    const excelVml = 'urn:schemas-microsoft-com:office:excel';
    final drawing = package.createPart(
      '/xl/drawings/checklist.vml',
      'application/vnd.openxmlformats-officedocument.vmlDrawing',
    );
    String shape(int id, String label, String flags) =>
        '''
<v:shape id="_x0000_s$id">
  <v:textbox><div><font face="Arial" size="160">$label</font></div></v:textbox>
  <e:ClientData ObjectType="Checkbox">$flags</e:ClientData>
</v:shape>''';
    drawing.writeText('''
<xml xmlns:v="${OfficeNamespaces.v}" xmlns:e="$excelVml">
  ${shape(1025, 'Accepted', '<e:Checked>1</e:Checked>')}
  ${shape(1026, 'Outstanding', '')}
  ${shape(1027, 'Hidden from print', '<e:PrintObject>False</e:PrintObject>')}
  ${shape(1028, 'Outside the print area', '')}
</xml>''');
    final link = package
        .relationshipsFor(sheetUri)
        .add(
          type: '${OfficeNamespaces.r}/vmlDrawing',
          target: '../drawings/checklist.vml',
        );
    String control(int id, int row) =>
        '''
<mc:AlternateContent><mc:Choice Requires="x14">
  <control shapeId="$id"><controlPr><anchor>
    <from><xdr:col>0</xdr:col><xdr:colOff>0</xdr:colOff><xdr:row>$row</xdr:row><xdr:rowOff>0</xdr:rowOff></from>
    <to><xdr:col>1</xdr:col><xdr:colOff>127000</xdr:colOff><xdr:row>${row + 1}</xdr:row><xdr:rowOff>0</xdr:rowOff></to>
  </anchor></controlPr></control>
</mc:Choice></mc:AlternateContent>''';
    final worksheet = package.getPart(sheetUri)!;
    worksheet.writeText(
      worksheet.readText().replaceFirst('</worksheet>', '''
<legacyDrawing xmlns:r="${OfficeNamespaces.r}" r:id="${link.id}"/>
<mc:AlternateContent xmlns:mc="${OfficeNamespaces.mc}" xmlns:xdr="${OfficeNamespaces.xdr}" xmlns:x14="http://schemas.microsoft.com/office/spreadsheetml/2009/9/main">
  <mc:Choice Requires="x14"><controls>
    ${control(1025, 0)}${control(1026, 1)}${control(1027, 2)}${control(1028, 4)}
  </controls></mc:Choice>
</mc:AlternateContent>
</worksheet>'''),
    );
    final book = SheetDeserializer().readBytes(package.save());
    final output = OfficePrint.workbook(book);
    final pdf = PdfFile.open(output);
    expect(pdf.pageCount, 1);
    final page = pdf.displayList(0);
    final text = page.runs.map((run) => run.text).join(' ');
    expect(text, contains('Accepted'));
    expect(text, contains('Outstanding'));
    expect(text, isNot(contains('Hidden from print')));
    expect(text, isNot(contains('Outside the print area')));
    final commands = _inflated(output).join();
    expect(
      RegExp(r'5\.500 [\d.]+ 12 12 re\nS').allMatches(commands),
      hasLength(2),
    );
    expect(
      RegExp(r'9\.500 [\d.]+ m\n10\.500 [\d.]+ l').allMatches(commands),
      hasLength(1),
    );
  });

  test('worksheet PDF clips and preserves authored braces and connectors', () {
    final sheet = SmlWorksheet(name: 'Shapes', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1:B8');
    for (var row = 0; row < 8; row++) {
      sheet.setRowHeight(row, SmlWorksheet.rowHeightFromExcel(16));
    }
    final package = SheetSerializer().write(SmlWorkbook(sheets: [sheet]));
    const sheetUri = '/xl/worksheets/sheet1.xml';
    const drawingUri = '/xl/drawings/print-shapes.xml';
    final drawing = package.createPart(
      drawingUri,
      OfficeContentTypes.spreadsheetDrawing,
    );
    String marker(String name, int col, int row, int x, int y) =>
        """
<xdr:$name><xdr:col>$col</xdr:col><xdr:colOff>$x</xdr:colOff>
<xdr:row>$row</xdr:row><xdr:rowOff>$y</xdr:rowOff></xdr:$name>""";
    String shape({
      required String start,
      required String end,
      required String preset,
      required String rgb,
      bool flip = false,
      bool print = true,
      String override = '',
    }) {
      final tag = preset == 'line' ? 'cxnSp' : 'sp';
      return """
<xdr:twoCellAnchor>
  $start$end<xdr:$tag>
    <xdr:spPr>
      <a:xfrm flipV="${flip ? 1 : 0}"/><a:prstGeom prst="$preset"><a:avLst/></a:prstGeom>
      $override
    </xdr:spPr>
    <xdr:style>
      <a:lnRef idx="1"><a:srgbClr val="$rgb"/></a:lnRef>
      <a:fillRef idx="0"/><a:effectRef idx="0"/>
    </xdr:style>
  </xdr:$tag>
  <xdr:clientData fPrintsWithSheet="${print ? 1 : 0}"/>
</xdr:twoCellAnchor>""";
    }

    final horizontal = marker('from', 0, 0, 127000, 38100);
    final horizontalEnd = marker('to', 1, 0, 127000, 38100);
    drawing.writeText("""
<xdr:wsDr xmlns:xdr="${OfficeNamespaces.xdr}" xmlns:a="${OfficeNamespaces.a}">
  ${shape(start: marker('from', 0, 1, 127000, 0), end: marker('to', 0, 7, 381000, 0), preset: 'rightBrace', rgb: '000000')}
  ${shape(start: horizontal, end: horizontalEnd, preset: 'line', rgb: 'CC0000')}
  ${shape(start: marker('from', 0, 0, 127000, 38100), end: marker('to', 1, 0, 127000, 127000), preset: 'line', rgb: '0000CC', flip: true)}
  ${shape(start: horizontal, end: horizontalEnd, preset: 'line', rgb: '00CC00', print: false)}
  ${shape(start: horizontal, end: horizontalEnd, preset: 'line', rgb: 'AA00CC', override: '<a:ln><a:noFill/></a:ln>')}
</xdr:wsDr>""");
    final original = drawing.readBytes();
    final link = package
        .relationshipsFor(sheetUri)
        .add(
          type: RelationshipTypes.drawing,
          target: '../drawings/print-shapes.xml',
        );
    final worksheet = package.getPart(sheetUri)!;
    worksheet.writeText(
      worksheet.readText().replaceFirst('</worksheet>', """
<drawing xmlns:r="${OfficeNamespaces.r}" r:id="${link.id}"/>
</worksheet>"""),
    );

    final book = SheetDeserializer().readBytes(package.save());
    expect(book.firstSheet.drawings, isEmpty);
    const options = PdfSheetPrintOptions(
      useWorksheetPageSetup: true,
      paperOverride: (width: 170, height: 100),
      landscapeOverride: true,
      marginOverride: 10,
    );
    final pdf = PdfFile.open(OfficePrint.workbook(book, options: options));
    expect(pdf.pageCount, 2);
    final first = pdf.displayList(0).ops.whereType<PdfStrokePath>().toList();
    final second = pdf.displayList(1).ops.whereType<PdfStrokePath>().toList();
    expect(first, hasLength(3));
    expect(second.map((stroke) => stroke.color), isNot(contains(0xFFCC0000)));
    expect(second.map((stroke) => stroke.color), isNot(contains(0xFF0000CC)));
    final continuedBrace = second.singleWhere(
      (stroke) => stroke.points.any((point) => point.kind == PdfPathKind.cubic),
    );
    expect(
      continuedBrace.points.where((point) => point.kind == PdfPathKind.cubic),
      hasLength(4),
    );
    expect(
      first.first.points.where((point) => point.kind == PdfPathKind.cubic),
      hasLength(4),
    );
    expect(first[1].points.first.y, first[1].points.last.y);
    expect(first[2].points.first.y, greaterThan(first[2].points.last.y));
    expect(first[1].width, closeTo(1, .01));
    expect(first[1].color, 0xFFCC0000);
    expect(pdf.displayList(1).ops.whereType<PdfClipPath>(), isNotEmpty);

    book.firstSheet
      ..pageSetup = SmlPageSetup(
        paperSize: 9,
        marginLeftIn: .7,
        marginRightIn: .7,
      )
      ..setColumnWidth(0, 800);
    final wide = PdfFile.open(OfficePrint.workbook(book));
    final wideOps = wide.displayList(0).ops;
    final connector = wideOps.indexWhere(
      (op) => op is PdfStrokePath && op.color == 0xFFCC0000,
    );
    expect(connector, greaterThan(0));
    final drawingClip = wideOps.take(connector).whereType<PdfClipPath>().last;
    expect(
      drawingClip.points.map((point) => point.x).reduce(math.max),
      closeTo(545, 0.25),
    );

    final saved = SheetSerializer().write(book);
    expect(saved.getPart(drawingUri)!.readBytes(), original);

    drawing.writeText(
      drawing.readText().replaceFirst(
        '<a:srgbClr val="CC0000"/>',
        '<a:schemeClr val="accent1"/>',
      ),
    );
    final themed = SheetDeserializer().readBytes(package.save())
      ..styles = SmlStyleSheet.parse(
        '<styleSheet xmlns="${OfficeNamespaces.x}"/>',
        themeColors: ['000000', 'FFFFFF', '111111', 'EEEEEE', '4F81BD'],
      );
    final themedPdf = PdfFile.open(
      OfficePrint.workbook(themed, options: options),
    );
    expect(
      themedPdf
          .displayList(0)
          .ops
          .whereType<PdfStrokePath>()
          .map((op) => op.color),
      contains(0xFF4F81BD),
    );
    drawing.writeBytes(original);

    List<List<double>> braceInHiddenRows() {
      final imported = SheetDeserializer().readBytes(package.save());
      imported.firstSheet.hiddenRows.addAll([1, 7]);
      final printed = PdfFile.open(
        OfficePrint.workbook(imported, options: options),
      );
      return [
        for (var page = 0; page < printed.pageCount; page++)
          for (final stroke
              in printed.displayList(page).ops.whereType<PdfStrokePath>())
            if (stroke.points.any((point) => point.kind == PdfPathKind.cubic))
              stroke.points.map((point) => point.y).toList(),
      ];
    }

    final hiddenRowEdge = braceInHiddenRows();
    expect(hiddenRowEdge, hasLength(2));
    drawing.writeText(
      drawing
          .readText()
          .replaceFirst(
            marker('from', 0, 1, 127000, 0),
            marker('from', 0, 1, 127000, 190500),
          )
          .replaceFirst(
            marker('to', 0, 7, 381000, 0),
            marker('to', 0, 7, 381000, 171450),
          ),
    );
    expect(braceInHiddenRows(), hiddenRowEdge);
  });

  test('native worksheet text boxes expand and clip the print range', () {
    final sheet = SmlWorksheet(name: 'Textboxes', sheetId: 1)
      ..pageSetup = SmlPageSetup();
    sheet.cellA1('A1').value = 'First row';
    for (var row = 0; row < 7; row++) {
      sheet.setRowHeight(row, SmlWorksheet.rowHeightFromExcel(16));
    }
    final package = SheetSerializer().write(SmlWorkbook(sheets: [sheet]));
    const sheetUri = '/xl/worksheets/sheet1.xml';
    const drawingUri = '/xl/drawings/textbox.xml';
    final drawing = package.createPart(
      drawingUri,
      OfficeContentTypes.spreadsheetDrawing,
    );
    drawing.writeText("""
<xdr:wsDr xmlns:xdr="${OfficeNamespaces.xdr}" xmlns:a="${OfficeNamespaces.a}">
  <xdr:twoCellAnchor>
    <xdr:from><xdr:col>0</xdr:col><xdr:colOff>0</xdr:colOff>
      <xdr:row>1</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:from>
    <xdr:to><xdr:col>2</xdr:col><xdr:colOff>0</xdr:colOff>
      <xdr:row>7</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:to>
    <xdr:sp>
      <xdr:spPr>
        <a:prstGeom prst="rect"><a:avLst/></a:prstGeom>
        <a:solidFill><a:schemeClr val="lt1"/></a:solidFill>
        <a:ln w="9525"><a:solidFill>
          <a:schemeClr val="lt1"><a:shade val="50000"/></a:schemeClr>
        </a:solidFill></a:ln>
      </xdr:spPr>
      <xdr:txBody>
        <a:bodyPr anchor="t"/><a:lstStyle/>
        ${List.generate(7, (i) => '<a:p><a:r><a:rPr sz="1000"/><a:t>Textbox line ${i + 1}</a:t></a:r></a:p>').join()}
      </xdr:txBody>
    </xdr:sp>
    <xdr:clientData/>
  </xdr:twoCellAnchor>
</xdr:wsDr>""");
    final link = package
        .relationshipsFor(sheetUri)
        .add(
          type: RelationshipTypes.drawing,
          target: '../drawings/textbox.xml',
        );
    final worksheet = package.getPart(sheetUri)!;
    worksheet.writeText(
      worksheet.readText().replaceFirst(
        '</worksheet>',
        '<drawing xmlns:r="${OfficeNamespaces.r}" r:id="${link.id}"/></worksheet>',
      ),
    );

    final book = SheetDeserializer().read(package);
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        book,
        font: font,
        options: const PdfSheetPrintOptions(
          useWorksheetPageSetup: true,
          paperOverride: (width: 170, height: 100),
          landscapeOverride: true,
          marginOverride: 10,
        ),
      ),
    );
    expect(pdf.pageCount, 2);
    for (var page = 0; page < 2; page++) {
      final strokes = pdf.displayList(page).ops.whereType<PdfStrokePath>();
      expect(strokes.any((stroke) => stroke.color == 0xFFBCBCBC), isTrue);
      expect(pdf.displayList(page).ops.whereType<PdfClipPath>(), isNotEmpty);
      final text = pdf.displayList(page).runs.map((run) => run.text).join();
      expect(text, contains(page == 0 ? 'Textbox line 1' : 'Textbox line 7'));
      expect(
        text,
        isNot(contains(page == 0 ? 'Textbox line 7' : 'Textbox line 1')),
      );
    }
    expect(
      SheetSerializer().write(book).getPart(drawingUri)!.readBytes(),
      drawing.readBytes(),
    );
  });

  test('unscaled header and footer pictures align to whole printer points', () {
    final sheet = SmlWorksheet(name: 'Pictures', sheetId: 1)
      ..pageSetup = SmlPageSetup(scale: 70)
      ..headerFooter = SmlHeaderFooter(
        headerRight: '&G',
        footerCenter: '&G',
        scaleWithDocument: false,
      )
      ..cellA1('A1').value = 'Print';
    final package = SheetSerializer().write(SmlWorkbook(sheets: [sheet]));
    const sheetUri = '/xl/worksheets/sheet1.xml';
    final drawing = package.createPart(
      '/xl/drawings/header-footer.vml',
      'application/vnd.openxmlformats-officedocument.vmlDrawing',
    );
    package
        .createPart('/xl/media/page-picture.png', 'image/png')
        .writeBytes(PngBytes.rgb(width: 1, height: 1, plot: (_, _, _) {}));
    final image = drawing.relationships.add(
      type: RelationshipTypes.image,
      target: '../media/page-picture.png',
    );
    drawing.writeText('''
<xml xmlns:v="${OfficeNamespaces.v}" xmlns:o="${OfficeNamespaces.o}">
  <v:shape id="RH" style="width:22.5pt;height:12.5pt">
    <v:imagedata o:relid="${image.id}"/>
  </v:shape>
  <v:shape id="CF" style="width:17.5pt;height:11pt">
    <v:imagedata o:relid="${image.id}"/>
  </v:shape>
</xml>''');
    final link = package
        .relationshipsFor(sheetUri)
        .add(
          type: '${OfficeNamespaces.r}/vmlDrawing',
          target: '../drawings/header-footer.vml',
        );
    final worksheet = package.getPart(sheetUri)!;
    worksheet.writeText(
      worksheet.readText().replaceFirst('</worksheet>', '''
<legacyDrawingHF xmlns:r="${OfficeNamespaces.r}" r:id="${link.id}"/>
</worksheet>'''),
    );

    final book = SheetDeserializer().readBytes(package.save());
    final page = PdfFile.open(OfficePrint.workbook(book)).displayList(0);
    final pictures = page.ops.whereType<PdfDrawImage>().toList();
    expect(pictures, hasLength(2));
    final header = pictures.singleWhere((picture) => picture.y < 100);
    final footer = pictures.singleWhere((picture) => picture.y > 700);
    expect((header.x, header.width, header.height), (516, 23, 13));
    expect((footer.x, footer.width, footer.height), (288, 18, 11));
  });

  test('grouped worksheet artwork prints in child coordinates and order', () {
    final sheet = SmlWorksheet(name: 'Pictures', sheetId: 1)
      ..pageSetup = SmlPageSetup();
    final package = SheetSerializer().write(SmlWorkbook(sheets: [sheet]));
    const sheetUri = '/xl/worksheets/sheet1.xml';
    final drawing = package.createPart(
      '/xl/drawings/group.xml',
      OfficeContentTypes.spreadsheetDrawing,
    );
    package
        .createPart('/xl/media/group.png', 'image/png')
        .writeBytes(
          PngBytes.rgb(width: 1, height: 1, plot: (_, _, rgb) => rgb[2] = 60),
        );
    final imageLink = drawing.relationships.add(
      type: RelationshipTypes.image,
      target: '../media/group.png',
    );
    String picture(int x, int y) =>
        """
      <xdr:pic>
        <xdr:blipFill><a:blip r:embed="${imageLink.id}"/>
          <a:stretch><a:fillRect/></a:stretch>
        </xdr:blipFill>
        <xdr:spPr><a:xfrm>
          <a:off x="$x" y="$y"/><a:ext cx="300" cy="200"/>
        </a:xfrm></xdr:spPr>
      </xdr:pic>""";
    drawing.writeText("""
      <xdr:wsDr xmlns:xdr="${OfficeNamespaces.xdr}" xmlns:a="${OfficeNamespaces.a}"
                xmlns:r="${OfficeNamespaces.r}">
        <xdr:twoCellAnchor>
          <xdr:from><xdr:col>0</xdr:col><xdr:colOff>0</xdr:colOff>
            <xdr:row>0</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:from>
          <xdr:to><xdr:col>3</xdr:col><xdr:colOff>0</xdr:colOff>
            <xdr:row>5</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:to>
          <xdr:grpSp>
            <xdr:grpSpPr><a:xfrm>
              <a:chOff x="200" y="300"/><a:chExt cx="1000" cy="800"/>
            </a:xfrm></xdr:grpSpPr>
            ${picture(300, 500)}
            <xdr:sp>
              <xdr:spPr>
                <a:xfrm><a:off x="350" y="500"/><a:ext cx="500" cy="400"/></a:xfrm>
                <a:prstGeom prst="rect"><a:avLst/></a:prstGeom>
                <a:solidFill><a:srgbClr val="494748">
                  <a:alpha val="25000"/>
                </a:srgbClr></a:solidFill>
              </xdr:spPr>
              <xdr:txBody>
                <a:bodyPr anchor="ctr" lIns="0" rIns="0" tIns="0" bIns="0"/>
                <a:lstStyle/>
                <a:p>
                  <a:pPr algn="ctr"/>
                  <a:r><a:rPr sz="900" u="sng"><a:latin typeface="Fixture Drawing Face"/></a:rPr>
                    <a:t>ABC</a:t>
                  </a:r>
                </a:p>
              </xdr:txBody>
            </xdr:sp>
            ${picture(700, 700)}
          </xdr:grpSp>
          <xdr:clientData/>
        </xdr:twoCellAnchor>
      </xdr:wsDr>""");
    final link = package
        .relationshipsFor(sheetUri)
        .add(type: RelationshipTypes.drawing, target: '../drawings/group.xml');
    final worksheet = package.getPart(sheetUri)!;
    worksheet.writeText(
      worksheet.readText().replaceFirst(
        '</worksheet>',
        '<drawing xmlns:r="${OfficeNamespaces.r}" r:id="${link.id}"/></worksheet>',
      ),
    );

    final book = SheetDeserializer().read(package);
    expect(OfficePrint.workbookDrawingFontFamilies(book), {
      'Fixture Drawing Face',
    });
    final pdfBytes = OfficePrint.workbook(book, font: font);
    final display = PdfFile.open(pdfBytes).displayList(0);
    final pictures = display.ops.whereType<PdfDrawImage>().toList();
    expect(pictures, hasLength(2));
    expect(pictures.last.width, closeTo(pictures.first.width, 0.001));
    expect(pictures.last.height, closeTo(pictures.first.height, 0.001));
    expect(
      (pictures.last.x - pictures.first.x) / pictures.first.width,
      closeTo(4 / 3, 0.001),
    );
    expect(
      pictures.last.y - pictures.first.y,
      closeTo(pictures.first.height, 0.001),
    );
    final fill = display.ops.whereType<PdfFillPath>().singleWhere(
      (op) => op.color == 0x40494748,
    );
    final glyphs = display.ops.whereType<PdfDrawText>().toList();
    expect(glyphs.map((op) => op.text).join(), 'ABC');
    expect(
      display.ops.indexOf(fill),
      greaterThan(display.ops.indexOf(pictures.first)),
    );
    expect(
      display.ops.indexOf(glyphs.last),
      lessThan(display.ops.indexOf(pictures.last)),
    );
    final center = pictures.first.x + pictures.first.width;
    expect(glyphs.first.x, lessThan(center));
    expect(glyphs.last.x, greaterThan(center));
    expect(
      glyphs.first.y,
      closeTo(pictures.first.y + pictures.first.height, 9),
    );
  });

  SmlWorkbook workbookWithPrintTable(
    SmlWorksheet sheet, {
    required String range,
    required String style,
    bool stripeRows = false,
    SmlStyleSheet? styles,
    int? borderDxfId,
  }) {
    final package = OpcPackage.openBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    const sheetUri = '/xl/worksheets/sheet1.xml';
    final table = package.createPart(
      '/xl/tables/table1.xml',
      'application/vnd.openxmlformats-officedocument.spreadsheetml.table+xml',
    );
    final border = borderDxfId == null
        ? ''
        : ' tableBorderDxfId="$borderDxfId"';
    table.writeText('''
<table xmlns="${OfficeNamespaces.x}" id="1" name="Table1" displayName="Table1" ref="$range"$border>
  <tableColumns count="2"><tableColumn id="1" name="Header"/><tableColumn id="2" name="Other"/></tableColumns>
  <tableStyleInfo name="$style" showRowStripes="${stripeRows ? 1 : 0}"/>
</table>''');
    final link = package
        .relationshipsFor(sheetUri)
        .add(
          type: '${OfficeNamespaces.r}/table',
          target: '../tables/table1.xml',
        );
    final worksheet = package.getPart(sheetUri)!;
    worksheet.writeText(
      worksheet.readText().replaceFirst('</worksheet>', '''
<tableParts count="1"><tablePart xmlns:r="${OfficeNamespaces.r}" r:id="${link.id}"/></tableParts>
</worksheet>'''),
    );
    return SheetDeserializer().readBytes(package.save());
  }

  test('the native Light 1 table prints top and bottom rules', () {
    final sheet = SmlWorksheet(name: 'Table', sheetId: 1)
      ..pageSetup = SmlPageSetup();
    sheet.cellA1('A1').value = 'Header';
    sheet.cellA1('A2').value = 'Data';
    final book = workbookWithPrintTable(
      sheet,
      range: 'A1:B2',
      style: 'TableStyleLight1',
    );
    final commands = _inflated(OfficePrint.workbook(book)).join();
    final rules = RegExp(r'^[\d.]+ [\d.]+ [\d.]+ 1 re\nf$', multiLine: true);
    expect(rules.allMatches(commands), hasLength(2));

    book.firstSheet
      ..pageSetup = SmlPageSetup(paperSize: 9, marginLeftIn: 0.7)
      ..setColumnWidth(0, 900);
    final oversized = _inflated(OfficePrint.workbook(book)).join();
    expect(oversized, matches(r'51 0 536 [\d.]+ re\nW n'));
    expect(oversized, matches(r'51 [\d.]+ 544\.276 1 re\nf'));
  });

  test('authored differential perimeter rules print on an imported table', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <dxfs count="2">
    <dxf/>
    <dxf><border>
      <left style="thin"><color rgb="FF00FF00"/></left>
      <right style="thin"><color rgb="FFFF00FF"/></right>
      <top style="thin"><color rgb="FFFF0000"/></top>
      <bottom style="thin"><color rgb="FF0000FF"/></bottom>
    </border></dxf>
  </dxfs>
  <cellXfs count="1"><xf/></cellXfs>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Table', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9);
    sheet.cellA1('A1').value = 'Header';
    sheet.cellA1('A2').value = 'Body';
    sheet.cellA1('A3').value = 'Another row';
    for (final (id, count) in [(1, 1), (2, 0)]) {
      final workbook = workbookWithPrintTable(
        sheet,
        range: 'A1:B3',
        style: 'TableStyleMedium4',
        stripeRows: true,
        styles: styles,
        borderDxfId: id,
      );
      final fills = PdfFile.open(
        OfficePrint.workbook(workbook),
      ).displayList(0).ops.whereType<PdfFillPath>();
      expect(fills.where((op) => op.color == 0xffff0000), hasLength(count));
      expect(fills.where((op) => op.color == 0xff0000ff), hasLength(count));
      expect(fills.where((op) => op.color == 0xff00ff00), hasLength(count));
      expect(fills.where((op) => op.color == 0xffff00ff), hasLength(count));
      expect(fills.where((op) => op.color == 0xffd9d9d9), isEmpty);
    }
  });

  test('native Medium 2 table prints banding and honors cell shading', () {
    final sheet = SmlWorksheet(name: 'Table', sheetId: 1)
      ..pageSetup = SmlPageSetup();
    sheet.cellA1('A1').value = 'Header';
    sheet.cellA1('B1').value = 'Other';
    sheet.cellA1('A4')
      ..value = 'Manual shade'
      ..fillRgb = 'FFF2CC';
    sheet.cellA1('B4').value = 'Data';

    for (final stripes in [true, false]) {
      final workbook = workbookWithPrintTable(
        sheet,
        range: 'A1:B4',
        style: 'TableStyleMedium2',
        stripeRows: stripes,
      );
      final fills = PdfFile.open(
        OfficePrint.workbook(workbook),
      ).displayList(0).ops.whereType<PdfFillPath>();
      expect(fills.where((op) => op.color == 0xff4f81bd), hasLength(2));
      expect(fills.where((op) => op.color == 0xff95b3d7), hasLength(7));
      expect(
        fills.where((op) => op.color == 0xffdce6f1),
        hasLength(stripes ? 3 : 0),
      );
      expect(fills.where((op) => op.color == 0xfffff2cc), hasLength(1));
    }
  });

  test('Light 1 table bottom rule stops before the next column band', () {
    final sheet = SmlWorksheet(name: 'Table', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..setColumnWidth(0, 320)
      ..setColumnWidth(1, 320)
      ..setColumnWidth(2, 320);
    sheet.cellA1('A1').value = 'Header';
    sheet.cellA1('A2').value = 'Body';
    sheet.cellA1('C1').value = 'Continuation';
    final workbook = workbookWithPrintTable(
      sheet,
      range: 'A1:B2',
      style: 'TableStyleLight1',
    );
    final pdf = PdfFile.open(OfficePrint.workbook(workbook));
    expect(pdf.pageCount, 2);
    final secondPage = String.fromCharCodes(
      pdf.store.streamBytes(pdf.pageDict(1)['Contents'])!,
    );
    final continuedRule = RegExp(r'^[\d.]+ [\d.]+ 1 1 re\nf$', multiLine: true);
    expect(continuedRule.allMatches(secondPage), hasLength(1));
  });

  test('Light 1 table keeps an authored bottom border', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <borders count="2">
    <border/>
    <border><bottom style="hair"><color rgb="FFFF0000"/></bottom></border>
  </borders>
  <cellXfs count="2"><xf borderId="0"/><xf borderId="1" applyBorder="1"/></cellXfs>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Table', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9);
    sheet.cellA1('A1').value = 'Header';
    sheet.cellA1('A2')
      ..value = 'Body'
      ..styleIndex = 1;
    final workbook = workbookWithPrintTable(
      sheet,
      range: 'A1:B2',
      style: 'TableStyleLight1',
      stripeRows: true,
      styles: styles,
    );
    final bytes = OfficePrint.workbook(workbook);
    final rules = RegExp(r'^[\d.]+ [\d.]+ [\d.]+ 1 re\nf$', multiLine: true);
    expect(rules.allMatches(_inflated(bytes).join()), hasLength(2));
    final paths = PdfFile.open(
      bytes,
    ).displayList(0).ops.whereType<PdfStrokePath>();
    expect(paths.any((path) => path.color == 0xffff0000), isTrue);
  });

  test('native Light 1 prints gray body stripes only when enabled', () {
    final sheet = SmlWorksheet(name: 'Table', sheetId: 1)
      ..pageSetup = SmlPageSetup();
    sheet.cellA1('A1').value = 'Header';
    sheet.cellA1('B1').value = 'Other';
    sheet.cellA1('A4')
      ..value = 'Manual shade'
      ..fillRgb = 'FFF2CC';

    for (final stripes in [true, false]) {
      final workbook = workbookWithPrintTable(
        sheet,
        range: 'A1:B4',
        style: 'TableStyleLight1',
        stripeRows: stripes,
      );
      final bytes = OfficePrint.workbook(workbook);
      final fills = PdfFile.open(
        bytes,
      ).displayList(0).ops.whereType<PdfFillPath>();
      expect(
        fills.where((op) => op.color == 0xffd9d9d9),
        hasLength(stripes ? 3 : 0),
      );
      expect(fills.where((op) => op.color == 0xfffff2cc), hasLength(1));
      final rules = RegExp(r'^[\d.]+ [\d.]+ [\d.]+ 1 re\nf$', multiLine: true);
      expect(
        rules.allMatches(_inflated(bytes).join()),
        hasLength(stripes ? 3 : 2),
      );
    }
  });

  test(
    'wide wrapped Calibri merges print mathematical minus on the native grid',
    () {
      final face = SfntFont.parse(
        File(
          '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
        ).readAsBytesSync(),
      );
      final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="10"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1">
    <xf xfId="0" fontId="0" applyAlignment="1"><alignment wrapText="1"/></xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
      final sheet = SmlWorksheet(name: 'Merged', sheetId: 1)
        ..pageSetup = SmlPageSetup(paperSize: 9, marginTopIn: .75)
        ..setColumnWidth(0, 360)
        ..setColumnWidth(1, 360)
        ..setRowHeight(0, SmlWorksheet.rowHeightFromExcel(30))
        ..importManualPageBreak(1, rows: false)
        ..merges.add(SmlMerge.parse('A1:B1'));
      sheet.cellA1('A1')
        ..value = List.filled(3, 'Change −100 EUR from last year').join(' ')
        ..fontSize = 10
        ..wrapText = true;
      final pdf = PdfFile.open(
        OfficePrint.workbook(
          SmlWorkbook(sheets: [sheet], styles: styles),
          fonts: OfficeFontSet(
            primary: face,
            faces: [OfficeFontFace(font: face, family: 'Calibri')],
          ),
        ),
      );
      expect(pdf.pageCount, 2);
      for (var page = 0; page < pdf.pageCount; page++) {
        final glyphs = pdf.displayList(page).ops.whereType<PdfDrawText>();
        expect(glyphs.map((glyph) => glyph.text).join(), contains('−'));
        expect(glyphs.map((glyph) => glyph.y).toSet(), {69.0});
        for (final glyph in glyphs) {
          expect(glyph.x, closeTo(glyph.x.round(), .001));
        }
      }
    },
  );

  test('wrapped Arial math labels keep native advances across a merge', () {
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="10"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="1" applyFont="1" applyAlignment="1">
      <alignment vertical="center" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Amounts', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9, marginTopIn: .75)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
      ..setColumnWidth(0, 360)
      ..setColumnWidth(1, 360)
      ..setRowHeight(0, SmlWorksheet.rowHeightFromExcel(23.1))
      ..importManualPageBreak(1, rows: false)
      ..merges.add(SmlMerge.parse('A1:B1'));
    sheet.cellA1('A1')
      ..styleIndex = 1
      ..fontSize = 10
      ..wrapText = true
      ..value = List.filled(3, 'Δ amount = current − previous year').join(' ');
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        fonts: OfficeFontSet(
          primary: face,
          faces: [OfficeFontFace(font: face, family: 'Arial')],
        ),
      ),
    );
    expect(pdf.pageCount, 2);
    for (var page = 0; page < pdf.pageCount; page++) {
      final glyphs = pdf.displayList(page).ops.whereType<PdfDrawText>();
      expect(glyphs.map((glyph) => glyph.text).join(), contains('Δ'));
      expect(glyphs.map((glyph) => glyph.text).join(), contains('−'));
      for (final glyph in glyphs) {
        expect(glyph.x, closeTo(glyph.x.round(), .001));
      }
    }
  });

  test(
    'Calibri print wraps at the trailing inset and retains native math advances',
    () {
      final face = SfntFont.parse(
        File(
          '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
        ).readAsBytesSync(),
      );
      final fonts = OfficeFontSet(
        primary: face,
        faces: [OfficeFontFace(font: face, family: 'Calibri')],
      );
      final metrics = FontMetrics(font: face, fontSizePoints: 11);
      const firstLine = 'Cable → power − reserve-';
      const secondLine = 'spare lead';
      int roundedWidth(String text) => text.runes
          .map((cp) => metrics.characterWidth(cp).round())
          .reduce((a, b) => a + b);
      final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2"><xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="0" applyAlignment="1">
      <alignment vertical="top" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
      final sheet = SmlWorksheet(name: 'Wrap', sheetId: 1)
        ..pageSetup = SmlPageSetup()
        ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
        ..setColumnWidth(0, (roundedWidth(firstLine) + 2) * 4 / 3)
        ..setRowHeight(0, SmlWorksheet.rowHeightFromExcel(44));
      final cell = sheet.cellA1('A1')
        ..styleIndex = 1
        ..fontSize = 11
        ..wrapText = true
        ..value = '$firstLine $secondLine';
      final book = SmlWorkbook(sheets: [sheet], styles: styles);
      Iterable<String> printLines() {
        final pdf = PdfFile.open(OfficePrint.workbook(book, fonts: fonts));
        final glyphs = pdf.displayList(0).ops.whereType<PdfDrawText>();
        final lines = <double, StringBuffer>{};
        for (final glyph in glyphs) {
          expect(glyph.x, closeTo(glyph.x.round(), .001));
          lines.putIfAbsent(glyph.y, StringBuffer.new).write(glyph.text);
        }
        return lines.values.map((line) => line.toString().trimRight());
      }

      expect(printLines(), [firstLine, secondLine]);

      const ordinary = 'Keep the last word';
      sheet.setColumnWidth(0, (roundedWidth(ordinary) + 4) * 4 / 3);
      cell.value = '$ordinary for now';
      expect(printLines(), ['Keep the last', 'word for now']);

      // The trailing inset belongs to the whole merge, even when the
      // printer clips that merge into more than one horizontal page.
      sheet
        ..setColumnWidth(0, (roundedWidth(ordinary) - 8) * 4 / 3)
        ..setColumnWidth(1, 12 * 4 / 3)
        ..merges.add(SmlMerge.parse('A1:B1'))
        ..importManualPageBreak(1, rows: false);
      expect(_pageCount(OfficePrint.workbook(book, fonts: fonts)), 2);
      expect(printLines(), ['Keep the last', 'word for now']);

      // The line retains the same glyph spacing on both sides of the break.
      sheet
        ..setColumnWidth(0, 80 * 4 / 3)
        ..setColumnWidth(1, 80 * 4 / 3);
      cell.value = List.filled(24, '0').join();
      final clipped = PdfFile.open(OfficePrint.workbook(book, fonts: fonts));
      expect(clipped.pageCount, 2);
      final expectedAdvance = metrics.characterWidth(0x30).round() - .0011;
      for (var page = 0; page < clipped.pageCount; page++) {
        final glyphs = clipped
            .displayList(page)
            .ops
            .whereType<PdfDrawText>()
            .where((glyph) => glyph.text == '0')
            .toList();
        expect(glyphs.length, greaterThan(1));
        expect(
          glyphs.last.x - glyphs.first.x,
          closeTo((glyphs.length - 1) * expectedAdvance, .002),
        );
      }

      sheet.merges.clear();
      sheet.setColumnWidth(0, (roundedWidth(firstLine) + 10) * 4 / 3);
      cell
        ..wrapText = false
        ..value = firstLine;
      expect(printLines(), [firstLine]);

      sheet
        ..setColumnWidth(0, (roundedWidth('AB') + 5) * 4 / 3)
        ..setRowHeight(0, SmlWorksheet.rowHeightFromExcel(22));
      cell
        ..wrapText = true
        ..value = 'AB CD';
      final shallow = _inflated(OfficePrint.workbook(book, fonts: fonts)).first;
      expect(shallow, matches(r' 21(?:\.000)? re\nW n'));
      final baseline = RegExp(
        r'1 0 0 -1 [\d.]+ ([\d.]+) Tm',
      ).firstMatch(shallow)![1]!;
      expect(
        double.parse(baseline),
        closeTo(57.693 + metrics.typographicAscender.round(), .01),
      );

      sheet
        ..hasImportedWorksheetView = true
        ..importDefaultColumnWidth(baseCharacters: 10)
        ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(14.95)
        ..setColumnWidth(0, (roundedWidth(ordinary) + 4) * 4 / 3)
        ..importRowHeight(
          0,
          SmlWorksheet.rowHeightFromExcel(29.9),
          automatic: true,
        );
      cell.value = ordinary;
      expect(printLines(), ['Keep the last', 'word']);
    },
  );

  test('wrapped Calibri text uses the native bottom print baseline', () {
    final workbook = SheetDeserializer().readBytes(
      File(
        'test/fixtures/fidelity/sheet-calibri-wrapped-bottom.xlsx',
      ).readAsBytesSync(),
    );
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final fonts = OfficeFontSet(
      primary: face,
      faces: [OfficeFontFace(font: face, family: 'Calibri')],
    );
    final content = _inflated(
      OfficePrint.workbook(workbook, fonts: fonts),
    ).first;
    final baselines = RegExp(
      r'1 0 0 -1 [\d.]+ ([\d.]+) Tm',
    ).allMatches(content).map((match) => double.parse(match[1]!)).toSet();
    expect(baselines, {75, 89, 122, 136, 169, 183});
  });

  test('Medium 2 table closes only the header on an inferred Calibri grid', () {
    final sheet = SmlWorksheet(name: 'Table', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
      ..setColumnWidth(0, 480)
      ..setColumnWidth(1, 480);
    sheet.cellA1('A1').value = 'Header';
    sheet.cellA1('B1').value = 'Other';
    sheet.cellA1('B4').value = 'Data';
    for (var row = 0; row < 4; row++) {
      sheet.setRowHeight(row, SmlWorksheet.rowHeightFromExcel(230));
    }
    final workbook = workbookWithPrintTable(
      sheet,
      range: 'A1:B4',
      style: 'TableStyleMedium2',
      stripeRows: true,
    );
    final imported = workbook.firstSheet;
    workbook.styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    imported.pageSetup!.importedWithoutPageSetup = true;
    Iterable<double> verticalRuleHeights(PdfFile pdf, int page) {
      return pdf
          .displayList(page)
          .ops
          .whereType<PdfFillPath>()
          .where(
            (op) =>
                op.color == 0xff95b3d7 &&
                (op.points[1].x - op.points[0].x).abs() <= 1.001,
          )
          .map((op) => (op.points[2].y - op.points[1].y).abs());
    }

    imported.hasImportedWorksheetView = false;
    final inferred = PdfFile.open(OfficePrint.workbook(workbook));
    expect(inferred.pageCount, 4);
    expect(verticalRuleHeights(inferred, 2).single, greaterThan(1));
    expect(verticalRuleHeights(inferred, 3), isEmpty);

    imported.hasImportedWorksheetView = true;
    final savedView = PdfFile.open(OfficePrint.workbook(workbook));
    expect(savedView.pageCount, 4);
    expect(verticalRuleHeights(savedView, 3).single, greaterThan(1));
  });

  test(
    'XLSX line feeds survive round-trip and appear on separate PDF lines',
    () {
      final sheet = SmlWorksheet(name: 'Line feeds', sheetId: 1);
      final book = SmlWorkbook(sheets: [sheet]);
      FormulaEvaluator.applyInput(book, sheet, sheet.cellA1('A1'), '12\n');
      expect(sheet.cellA1('A1').value, '12\n');
      FormulaEvaluator.applyInput(
        book,
        sheet,
        sheet.cellA1('A2'),
        'First\nSecond',
      );
      sheet.cellA1('A2').wrapText = true;
      final reopened = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(book),
      );
      expect(reopened.firstSheet.cellA1('A2').asString, 'First\nSecond');
      expect(
        reopened.firstSheet.rowHeightAt(1),
        greaterThan(SmlWorksheet.defaultRowHeightPx),
      );
      final content = _inflated(OfficePrint.workbook(reopened)).join();
      final starts = RegExp(
        r'1 0 0 -1 ([\d.]+) ([\d.]+) Tm\n\(([FS])\) Tj',
      ).allMatches(content).toList();
      expect(starts.map((match) => match.group(3)), ['F', 'S']);
      expect(starts.first.group(1), starts.last.group(1));
      expect(
        double.parse(starts.last.group(2)!),
        greaterThan(double.parse(starts.first.group(2)!)),
      );
    },
  );

  test('Excel PDF extends an unwrapped label through an empty cell', () {
    final book = SmlWorkbook();
    final sheet = book.firstSheet;
    sheet.printArea = SmlRange.parse('A1:B2');
    sheet.columnWidths[0] = 64;
    sheet.columnWidths[1] = 64;
    sheet.cellA1('A1').value = 'A long overflowing heading';
    sheet.cellA1('A2').value = 'This label must stop at B2';
    sheet.cellA1('B2').value = 'Occupied';
    final body = _inflated(OfficePdfExport.workbook(book)).join();

    expect(body, matches(RegExp(r'94(?:\.0+)? [0-9.]+ re\s+W n')));
    expect(body, matches(RegExp(r'46(?:\.0+)? [0-9.]+ re\s+W n')));
  });

  test(
    'XLSX prints unwrapped labels over adjacent empty cells of the same fill',
    () {
      final book = SmlWorkbook();
      final sheet = book.firstSheet..printArea = SmlRange.parse('A1:C1');
      for (var column = 0; column < 3; column++) {
        sheet.columnWidths[column] = 64;
      }
      sheet.cellA1('A1')
        ..value = 'Unwrapped heading'
        ..fillRgb = 'FFFF00';
      sheet.cellA1('B1').fillRgb = 'FFFF00';
      sheet.cellA1('C1').fillRgb = '00FF00';
      final reopened = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(book),
      );
      final bytes = OfficePrint.workbook(reopened);
      final content = _inflated(bytes).join();
      expect(content, matches(RegExp(r'94(?:\.0+)? [0-9.]+ re\s+W n')));
      final text = PdfFile.open(bytes).displayList(0).runs;
      expect(text.any((run) => run.text == 'Unwrapped heading'), isTrue);
      expect(content, contains('0 1 0 rg'));
      expect(
        content.indexOf('0 1 0 rg'),
        lessThan(content.indexOf('/ActualText')),
      );
    },
  );

  test(
    'native print reserves the blank line after a final cell line break',
    () {
      final sheet = SmlWorksheet(name: 'Wrapped labels', sheetId: 1)
        ..pageSetup = SmlPageSetup();
      sheet
        ..setColumnWidth(0, 100)
        ..setColumnWidth(1, 100)
        ..setRowHeight(0, 96);
      sheet.cellA1('A1')
        ..value = 'Alpha\nBeta'
        ..wrapText = true;
      sheet.cellA1('B1')
        ..value = 'Gamma\nDelta\n'
        ..wrapText = true;
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
      );
      final pdf = PdfFile.open(OfficePrint.workbook(book));
      final runs = pdf.displayList(0).runs;
      final left = runs.where((run) => run.x < 110).toList();
      final right = runs.where((run) => run.x >= 110).toList();
      expect(left.map((run) => run.text).join(), 'AlphaBeta');
      expect(right.map((run) => run.text).join(), 'GammaDelta');
      expect(left.first.y - right.first.y, closeTo(14, 0.01));
      expect(left.last.y - right.last.y, closeTo(14, 0.01));
    },
  );

  test('an unwrapped terminal newline leaves the print row at its default', () {
    final sheet = SmlWorksheet(name: 'Labels', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..setColumnWidth(0, 100);
    sheet.cellA1('A1').value = 'Heading\n';
    sheet.cellA1('A2').value = 'Later';
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    final loaded = book.firstSheet;
    expect(loaded.cellA1('A1').value, 'Heading\n');
    expect(
      loaded.rowHeightAt(0),
      greaterThan(loaded.effectiveDefaultRowHeightPx),
    );

    final pdf = PdfFile.open(OfficePrint.workbook(book));
    final runs = pdf.displayList(0).runs;
    final before = runs.firstWhere((run) => run.text == 'Heading');
    final after = runs.firstWhere((run) => run.text == 'Later');
    expect(
      after.y - before.y,
      closeTo(loaded.effectiveDefaultRowHeightPx * 3 / 4, 0.01),
    );
  });

  test('XLSX PDF omits text beyond the visible cell edge', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <cellXfs count="2"><xf/><xf><alignment vertical="top"/></xf></cellXfs>
</styleSheet>''');
    final sheet = SmlWorksheet(
      name: 'Labels',
      sheetId: 1,
      pageSetup: SmlPageSetup(scale: 10),
      printArea: SmlRange.parse('A1:A2'),
    );
    sheet.setColumnWidth(0, 120);
    sheet.cellA1('A1').value = 'Visible first cell with a hidden suffix';
    sheet.cellA1('A2')
      ..styleIndex = 1
      ..value = 'Visible second cell with a hidden suffix';
    final source = SheetSerializer().writeBytes(
      SmlWorkbook(sheets: [sheet], styles: styles),
    );
    final book = SheetDeserializer().readBytes(source);
    final pdf = PdfFile.open(OfficePrint.workbook(book));
    final text = pdf.displayList(0).runs.map((run) => run.text).join();
    expect(text, contains('Visible first'));
    expect(text, contains('Visible second'));
    expect(text, isNot(contains('hidden suffix')));
  });

  test('clipped Aptos Narrow glyphs use PDF text advance precision', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="12"/><name val="Aptos Narrow"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Labels', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1:B1')
      ..setColumnWidth(0, 40);
    sheet.cellA1('A1')
      ..value = 'AAAA suffix'
      ..fontSize = 12;
    sheet.cellA1('B1')
      ..value = 'Next'
      ..fontSize = 12;
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        fonts: OfficeFontSet(
          primary: face,
          faces: [OfficeFontFace(font: face, family: 'Aptos Narrow')],
        ),
      ),
    );
    final display = pdf.displayList(0);
    final glyphs = display.ops
        .whereType<PdfDrawText>()
        .where((mark) => mark.text == 'A')
        .toList();
    expect(glyphs, hasLength(4));
    expect(glyphs[1].x - glyphs[0].x, closeTo(8.0004, .001));
    expect(glyphs[2].x - glyphs[0].x, closeTo(16.0008, .001));
    expect(
      display.runs.map((run) => run.text).join(),
      isNot(contains('suffix')),
    );
  });

  for (final (wrap, oversized, topAligned) in [
    (false, false, true),
    (false, false, false),
    (true, true, false),
    (false, true, false),
  ]) {
    test('Calibri print retains subpoint clipping '
        '(wrap=$wrap, oversized=$oversized, topAligned=$topAligned)', () {
      final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0"><alignment wrapText="${wrap ? 1 : 0}" ${topAligned ? 'vertical="top"' : ''}/></xf></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
      final sheet = SmlWorksheet(name: 'Wide', sheetId: 1)
        ..pageSetup = SmlPageSetup(paperSize: 9, marginLeftIn: .7)
        ..printArea = SmlRange.parse('A1')
        ..setColumnWidth(0, oversized ? 1000 : 160)
        ..cellA1('A1').value = 'A' * 105;
      final face = SfntFont.parse(
        File(
          '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
        ).readAsBytesSync(),
      );
      final pdf = PdfFile.open(
        OfficePrint.workbook(
          SmlWorkbook(sheets: [sheet], styles: styles),
          fonts: OfficeFontSet(
            primary: face,
            faces: [OfficeFontFace(font: face, family: 'Calibri')],
          ),
        ),
      );
      final glyphs = pdf
          .displayList(0)
          .ops
          .whereType<PdfDrawText>()
          .where((mark) => mark.text == 'A');
      final first = glyphs.first;
      final eleventh = glyphs.elementAt(10);
      final advance = FontMetrics(
        font: face,
        fontSizePoints: 11,
      ).characterWidth(0x41).round();
      final expected = wrap ? advance * 10 - .011 : 70.004;
      expect(eleventh.x - first.x, closeTo(expected, .001));
    });
  }

  test('Calibri overflow keeps subpoint advances on its final print band', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Bands', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..setColumnWidth(0, 160)
      ..setColumnWidth(1, 160)
      ..importManualPageBreak(1, rows: false)
      ..cellA1('A1').value = 'A' * 30
      ..cellA1('B2').value = 'End';
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        fonts: OfficeFontSet(
          primary: face,
          faces: [OfficeFontFace(font: face, family: 'Calibri')],
        ),
      ),
    );
    expect(pdf.pageCount, 2);
    final continuedGlyphs = pdf
        .displayList(1)
        .ops
        .whereType<PdfDrawText>()
        .where((mark) => mark.text == 'A');
    expect(continuedGlyphs.length, greaterThan(10));
    expect(
      continuedGlyphs.elementAt(10).x - continuedGlyphs.first.x,
      closeTo(70.004, .001),
    );

    sheet.cellA1('A1').fontSize = 14;
    final headingGlyphs =
        PdfFile.open(
              OfficePrint.workbook(
                SmlWorkbook(sheets: [sheet], styles: styles),
                fonts: OfficeFontSet(
                  primary: face,
                  faces: [OfficeFontFace(font: face, family: 'Calibri')],
                ),
              ),
            )
            .displayList(0)
            .ops
            .whereType<PdfDrawText>()
            .where((mark) => mark.text == 'A');
    expect(
      headingGlyphs.elementAt(10).x - headingGlyphs.first.x,
      closeTo(90.006, .001),
    );
  });

  test('styled blank Aptos grid rows keep the normal print height', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Aptos Narrow"/></font>
    <font><sz val="11"/><name val="Franklin Gothic Book"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="1" applyFont="1"/>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Blank row', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(14.4);
    sheet.cellA1('A1')
      ..styleIndex = 1
      ..fontSize = 11;
    sheet.cellA1('A2')
      ..value = 'X'
      ..styleIndex = 1
      ..fontSize = 11;

    double textY({required bool automatic}) {
      sheet.importRowHeight(
        0,
        SmlWorksheet.rowHeightFromExcel(15),
        automatic: automatic,
      );
      final book = SmlWorkbook(sheets: [sheet], styles: styles);
      return PdfFile.open(
        OfficePrint.workbook(book),
      ).displayList(0).ops.whereType<PdfDrawText>().single.y;
    }

    expect(textY(automatic: false) - textY(automatic: true), closeTo(1, .01));
  });

  test('fitted Arial print keeps width and caption advances', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="10"/><name val="Arial"/></font>
    <font><sz val="8"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0" xfId="0"/>
    <xf fontId="1" xfId="0" applyFont="1" applyAlignment="1">
      <alignment horizontal="left" vertical="top"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Portrait', sheetId: 1)
      ..pageSetup = SmlPageSetup(
        paperSize: 9,
        fitToPage: true,
        marginLeftIn: .7,
        marginRightIn: .7,
      )
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(12.75)
      ..printArea = SmlRange.parse('A1:B2')
      ..setColumnWidth(0, 465 * 4 / 3)
      ..setColumnWidth(1, 466 * 4 / 3);
    sheet.cellA1('A1')
      ..value = 'Test'
      ..fontSize = 10;
    sheet.merges.add(SmlMerge.parse('A2:B2'));
    sheet.cellA1('A2')
      ..value = 'ai'
      ..styleIndex = 1
      ..fontSize = 8
      ..horizontalAlign = SmlHAlign.left;
    final arial = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        fonts: OfficeFontSet(
          faces: [OfficeFontFace(font: arial, family: 'Arial')],
        ),
      ),
    );
    expect(pdf.pageCount, 1);
    expect(
      pdf.displayList(0).ops.whereType<PdfDrawText>().first.size,
      closeTo(5.3, .01),
    );
    final content = String.fromCharCodes(
      pdf.store.streamBytes(pdf.pageDict(0)['Contents'])!,
    );
    final caption = content.split('/F1 4.240 Tf').last;
    final origins = RegExp(
      r'1 0 0 -1 ([0-9.]+) [0-9.]+ Tm',
    ).allMatches(caption).map((match) => double.parse(match[1]!)).toList();
    expect(origins, hasLength(2));
    expect(origins[1] - origins[0], closeTo(4 * .53, .001));
  });

  test('snapped A4 band edges retain clipped Aptos ink', () {
    final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="12"/><name val="Aptos Narrow"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>""");
    final sheet = SmlWorksheet(name: 'Bands', sheetId: 1)
      ..pageSetup = SmlPageSetup(
        paperSize: 9,
        marginLeftIn: .75,
        marginRightIn: .75,
      )
      ..printArea = SmlRange.parse('A1:B1')
      ..setColumnWidth(0, 400)
      ..setColumnWidth(1, 187 * 4 / 3)
      ..cellA1('B1').value = 'Next';
    sheet.cellA1('A1')
      ..value = '${'A' * 50} clipped suffix'
      ..fontSize = 12;
    final pdf = PdfFile.open(
      OfficePrint.workbook(SmlWorkbook(sheets: [sheet], styles: styles)),
    );
    expect(pdf.pageCount, 2);
    final content = pdf.store.streamBytes(pdf.pageDict(0)['Contents'])!;
    expect(
      String.fromCharCodes(content),
      matches(RegExp(r'56 [0-9.]+ 298\.250* [0-9.]+ re\nW n')),
    );
    expect(pdf.displayList(0).plainText, isNot(contains('clipped suffix')));
  });

  test(
    'centered worksheet labels spill until a neighboring cell blocks them',
    () {
      const label = 'A centered label across two neighboring cells';
      final sheet = SmlWorksheet(name: 'Spill', sheetId: 1)
        ..pageSetup = SmlPageSetup()
        ..printArea = SmlRange.parse('A1:E2');
      for (var col = 0; col < 5; col++) {
        sheet.setColumnWidth(col, 66);
      }
      for (final reference in ['C1', 'C2']) {
        sheet.cellA1(reference)
          ..value = label
          ..horizontalAlign = SmlHAlign.center;
      }
      sheet.cellA1('B2').value = 'Left';
      sheet.cellA1('D2').value = 'Right';
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
      );
      final pdf = PdfFile.open(OfficePrint.workbook(book, font: font));
      final runs = pdf.displayList(0).runs;
      expect(runs.where((run) => run.text == label), hasLength(1));
      expect(runs.map((run) => run.text), containsAll(['Left', 'Right']));
    },
  );

  test('right-aligned print labels spill left without moving their anchor', () {
    const label = 'A right-aligned worksheet heading';
    final sheet = SmlWorksheet(name: 'Spill', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1:D1')
      ..setColumnWidth(0, 130)
      ..setColumnWidth(1, 100)
      ..setColumnWidth(2, 70)
      ..setColumnWidth(3, 70);
    sheet.cellA1('D1')
      ..value = label
      ..horizontalAlign = SmlHAlign.right;
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    PdfDisplayList printPage() =>
        PdfFile.open(OfficePrint.workbook(book, font: font)).displayList(0);
    final freePage = printPage();
    expect(freePage.plainText, contains(label));

    book.firstSheet.cellA1('C1').value = 'Stop';
    final blockedPage = printPage();
    expect(blockedPage.plainText, contains('Stop'));
    expect(blockedPage.plainText, isNot(contains(label)));
    final freeLastGlyph = freePage.ops.whereType<PdfDrawText>().last;
    final blockedLastGlyph = blockedPage.ops.whereType<PdfDrawText>().last;
    expect(blockedLastGlyph.text, freeLastGlyph.text);
    expect(blockedLastGlyph.x, closeTo(freeLastGlyph.x, .001));
  });

  test('fitted top-aligned Arial labels spill into adjacent blank cells', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="10"/><name val="Arial"/></font>
    <font><sz val="7"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0" xfId="0" applyAlignment="1"><alignment horizontal="left" vertical="top"/></xf>
    <xf fontId="1" xfId="0" applyFont="1" applyAlignment="1"><alignment horizontal="right" vertical="top"/></xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Spill', sheetId: 1)
      ..pageSetup = SmlPageSetup(fitToPage: true, fitToHeight: 0)
      ..printArea = SmlRange.parse('A1:D2')
      ..setColumnWidth(0, 40)
      ..setColumnWidth(1, 140)
      ..setColumnWidth(2, 140)
      ..setColumnWidth(3, 40);
    const leftLabel = 'Copyright and publication information';
    const rightLabel = 'Dates are subject to change';
    sheet.cellA1('A1')
      ..value = leftLabel
      ..fontSize = 10
      ..horizontalAlign = SmlHAlign.left;
    sheet.cellA1('D2')
      ..value = rightLabel
      ..fontSize = 7
      ..styleIndex = 1
      ..horizontalAlign = SmlHAlign.right;
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    PdfDisplayList printPage() =>
        PdfFile.open(OfficePrint.workbook(book, font: font)).displayList(0);
    final freePage = printPage();
    expect(freePage.plainText, contains(leftLabel));
    expect(freePage.plainText, contains(rightLabel));

    book.firstSheet.cellA1('C2').value = 'Stop';
    final blockedPage = printPage();
    expect(blockedPage.plainText, contains('Stop'));
    expect(blockedPage.plainText, isNot(contains(rightLabel)));
    final freeLastGlyph = freePage.ops.whereType<PdfDrawText>().last;
    final blockedLastGlyph = blockedPage.ops.whereType<PdfDrawText>().last;
    expect(blockedLastGlyph.text, freeLastGlyph.text);
    expect(blockedLastGlyph.x, closeTo(freeLastGlyph.x, .001));
  });

  test('a printed overflowing label hides the border it crosses', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <borders count="3">
    <border/>
    <border><right style="thin"><color rgb="FFFF0000"/></right></border>
    <border>
      <left style="thin"><color rgb="FFFF0000"/></left>
      <right style="thin"><color rgb="FF0000FF"/></right>
    </border>
  </borders>
  <cellXfs count="3"><xf/><xf borderId="1"/><xf borderId="2"/></cellXfs>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Labels', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1:C1');
    sheet.setColumnWidth(0, 64);
    sheet.setColumnWidth(1, 120);
    sheet.cellA1('A1')
      ..value = 'A long heading spilling'
      ..styleIndex = 1;
    sheet.cellA1('B1').styleIndex = 2;
    sheet.cellA1('C1').value = 123;
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );

    Set<int> borderColors() {
      final pdf = PdfFile.open(OfficePrint.workbook(book, font: font));
      return pdf
          .displayList(0)
          .ops
          .whereType<PdfStrokePath>()
          .map((stroke) => stroke.color)
          .toSet();
    }

    expect(borderColors(), {0xFF0000FF});
    book.firstSheet.cellA1('A1').value = 'Short';
    expect(borderColors(), {0xFFFF0000, 0xFF0000FF});
  });

  test(
    'a narrow centered print label clears the separator to an empty cell',
    () {
      final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="10"/><name val="Arial"/></font></fonts>
  <borders count="2">
    <border/>
    <border>
      <left style="thin"><color rgb="FFFF0000"/></left>
      <right style="thin"><color rgb="FF0000FF"/></right>
    </border>
  </borders>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0"/>
    <xf fontId="0" borderId="1" applyBorder="1" applyAlignment="1">
      <alignment horizontal="center"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
      final sheet = SmlWorksheet(name: 'Labels', sheetId: 1)
        ..pageSetup = SmlPageSetup(paperSize: 9, scale: 53)
        ..printArea = SmlRange.parse('A1:C1');
      sheet.setColumnWidth(1, 36);
      sheet.cellA1('B1')
        ..value = 'Centered title'
        ..horizontalAlign = SmlHAlign.center
        ..styleIndex = 1;
      sheet.cellA1('C1').value = 'Occupied';
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      );
      final face = SfntFont.parse(
        File(
          '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
        ).readAsBytesSync(),
      );
      Set<int> borders() =>
          PdfFile.open(
                OfficePrint.workbook(
                  book,
                  fonts: OfficeFontSet(
                    primary: face,
                    faces: [OfficeFontFace(font: face, family: 'Arial')],
                  ),
                ),
              )
              .displayList(0)
              .ops
              .whereType<PdfStrokePath>()
              .map((stroke) => stroke.color)
              .toSet();

      expect(borders(), {0xFF0000FF});
      book.firstSheet.cellA1('A1').value = 'Occupied';
      expect(borders(), {0xFFFF0000, 0xFF0000FF});
    },
  );

  test('a centered print label clears the inferred trailing separator', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <borders count="2">
    <border/><border><right style="thin"><color rgb="FFFF0000"/></right></border>
  </borders>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0" xfId="0"/>
    <xf fontId="0" xfId="0" borderId="1" applyBorder="1" applyAlignment="1">
      <alignment horizontal="center" vertical="center"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Labels', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..hasImportedWorksheetView = true
      ..importDefaultColumnWidth(baseCharacters: 10)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(14.95)
      ..importColumnWidth(0, 7);
    final heading = sheet.cellA1('A1')
      ..styleIndex = 1
      ..horizontalAlign = SmlHAlign.center
      ..value = 'Centered title';
    final workbook = SmlWorkbook(sheets: [sheet], styles: styles);
    Set<int> borders() => PdfFile.open(OfficePrint.workbook(workbook))
        .displayList(0)
        .ops
        .whereType<PdfStrokePath>()
        .map((stroke) => stroke.color)
        .toSet();

    expect(borders(), isEmpty);
    sheet.printArea = SmlRange.parse('A1:A1');
    expect(borders(), {0xFFFF0000});

    sheet.printArea = null;
    heading.value = 'Short';
    expect(borders(), {0xFFFF0000});
  });

  test('XLSX labels overflow into absent cells with inherited row styling', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fills count="2">
    <fill><patternFill patternType="none"/></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FFFFC7CE"/></patternFill></fill>
  </fills>
  <borders count="2">
    <border/>
    <border><bottom style="thin"><color rgb="FFB2B2B2"/></bottom></border>
  </borders>
  <cellXfs count="2"><xf fillId="0"/><xf fillId="1" borderId="1" applyFill="1" applyBorder="1"/></cellXfs>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Labels', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1:C1')
      ..setColumnWidth(0, 60)
      ..setColumnWidth(1, 200)
      ..cellA1('A1').value = 'First label continues'
      ..cellA1('C1').value = 'Stop';
    sheet.row(0).nativeLayout = (
      styleIndex: 1,
      customFormat: true,
      thickTop: false,
      thickBottom: false,
    );
    final source = SheetSerializer().writeBytes(
      SmlWorkbook(sheets: [sheet], styles: styles),
    );
    final book = SheetDeserializer().readBytes(source);
    expect(book.firstSheet.cellOrNull(SmlCellRef.parse('B1')), isNull);

    final pdf = PdfFile.open(OfficePrint.workbook(book));
    final display = pdf.displayList(0);
    expect(display.plainText, contains('First label continues'));
    expect(
      display.ops.whereType<PdfStrokePath>().map((stroke) => stroke.color),
      contains(0xFFB2B2B2),
    );
    final content = pdf.store.streamBytes(pdf.pageDict(0)['Contents'])!;
    expect(String.fromCharCodes(content), contains('1 0.780 0.808 rg'));
  });

  test('native overflow hides the authored separator at a page break', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <borders count="2">
    <border/>
    <border><right style="thin"><color rgb="FFFF0000"/></right></border>
  </borders>
  <cellXfs count="2"><xf/><xf borderId="1"/></cellXfs>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Bands', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..setColumnWidth(0, 320)
      ..setColumnWidth(1, 320);
    sheet.cellA1('A1')
      ..value =
          'A long heading that continues across the next empty spreadsheet column'
      ..styleIndex = 1;
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    const options = PdfSheetPrintOptions(
      useWorksheetPageSetup: true,
      paperOverride: (width: 290, height: 300),
      marginOverride: 15,
    );
    PdfFile render() =>
        PdfFile.open(OfficePrint.workbook(book, font: font, options: options));
    bool hasSeparator(PdfFile pdf) => pdf
        .displayList(0)
        .ops
        .whereType<PdfStrokePath>()
        .any((stroke) => stroke.color == 0xFFFF0000);

    final splitLabel = render();
    expect(splitLabel.pageCount, 2);
    expect(hasSeparator(splitLabel), isFalse);

    book.firstSheet.cellA1('B1').value = 'Occupied';
    expect(hasSeparator(render()), isTrue);
  });

  test('XLSX print applies matching differential border edges by priority', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <dxfs count="2">
    <dxf><border><right style="thin"><color rgb="FFFF0000"/></right></border></dxf>
    <dxf><border>
      <right style="thin"><color rgb="FF00FF00"/></right>
      <bottom style="thin"><color rgb="FF0000FF"/></bottom>
    </border></dxf>
  </dxfs>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Conditional borders', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9);
    sheet.cellA1('A1').value = 1;
    sheet.cellA1('A2').value = 2;
    sheet.conditionalFormats.addAll([
      SmlConditionalRule(
        range: SmlRange.parse('A1:A2'),
        kind: SmlConditionalKind.expression,
        formula: 'A1=1',
        priority: 1,
        dxfId: 0,
      ),
      SmlConditionalRule(
        range: SmlRange.parse('A1:A2'),
        kind: SmlConditionalKind.expression,
        formula: 'A1=1',
        priority: 2,
        dxfId: 1,
      ),
    ]);
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final resolver = SmlConditionalResolver(
      sheet: book.firstSheet,
      workbook: book,
    );
    final edges = resolver.resolve(SmlCellRef.parse('A1')).borders;
    expect(edges?.right?.color, 'FF0000');
    expect(edges?.bottom?.color, '0000FF');
    expect(resolver.resolve(SmlCellRef.parse('A2')).borders, isNull);
    final pdf = PdfFile.open(OfficePrint.workbook(book));
    final strokes = pdf.displayList(0).ops.whereType<PdfStrokePath>();
    expect(strokes.map((stroke) => stroke.color), [0xFFFF0000, 0xFF0000FF]);
  });

  test('fixed-scale XLSX print carries overflow onto continuation pages', () {
    final sheet = SmlWorksheet(name: 'Labels', sheetId: 1)
      ..pageSetup = SmlPageSetup(printGridlines: true);
    const label = 'One long heading with an allocation reference and a clerk';
    sheet.cellA1('A1')
      ..value = label
      ..fontRgb = '334455';
    sheet.conditionalFormats.add(
      SmlConditionalRule(
        range: SmlRange.parse('A1'),
        kind: SmlConditionalKind.contains,
        formula: 'long',
        fontRgb: '006100',
      ),
    );
    for (var col = 0; col < 8; col++) {
      sheet.setColumnWidth(col, 64);
    }
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    const options = PdfSheetPrintOptions(
      useWorksheetPageSetup: true,
      paperOverride: (width: 150, height: 200),
      marginOverride: 15,
    );
    final bytes = OfficePrint.workbook(book, options: options);
    final pdf = PdfFile.open(bytes);
    expect(pdf.pageCount, greaterThan(1));
    String pageText(int index) =>
        pdf.displayList(index).runs.map((run) => run.text).join();
    expect(pageText(0), contains('One long'));
    expect(pageText(0), isNot(contains('clerk')));
    expect(pageText(pdf.pageCount - 1), contains('clerk'));
    expect(pageText(pdf.pageCount - 1), isNot(contains('One long')));
    Set<int> textColors(int index) => pdf
        .displayList(index)
        .ops
        .whereType<PdfDrawText>()
        .map((mark) => mark.color)
        .toSet();
    expect(textColors(0), contains(0xFF006100));
    expect(textColors(pdf.pageCount - 1), contains(0xFF334455));
    expect(textColors(pdf.pageCount - 1), isNot(contains(0xFF006100)));

    final grid = pdf.store.streamBytes(pdf.pageDict(0)['Contents'])!;
    final gridCommands = String.fromCharCodes(grid);
    expect(gridCommands, contains('0 0 0 RG'));
    // Column A and B share only the horizontal grid edges under the label.
    expect(gridCommands, contains('15 15 m\n63 15 l'));
    expect(gridCommands, isNot(contains('63 15 m\n63 30 l')));

    book.firstSheet.printArea = SmlRange.parse('A1');
    expect(_pageCount(OfficePrint.workbook(book, options: options)), 1);
  });

  test('wrapped native labels use whole-point advances before zoom', () {
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final metrics = FontMetrics(font: face, fontSizePoints: 11);
    const label = 'kkkk kkkk kkkk';
    var exact = 0.0;
    var rounded = 0.0;
    for (final cp in label.runes) {
      final advance = metrics.characterWidth(cp);
      exact += advance;
      rounded += advance.round();
    }
    expect(rounded, greaterThan(exact + 3));
    for (final family in ['Liberation Sans', 'Verdana']) {
      final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="$family"/></font></fonts>
  <cellXfs count="1"><xf fontId="0"><alignment wrapText="1"/></xf></cellXfs>
</styleSheet>''');
      final sheet = SmlWorksheet(name: 'Labels', sheetId: 1)
        ..pageSetup = SmlPageSetup(scale: 85)
        ..printArea = SmlRange.parse('A1');
      final width = ((exact + rounded) / 2 + 4) * 4 / 3;
      sheet.setColumnWidth(0, width);
      sheet.setRowHeight(0, 60);
      sheet.cellA1('A1')
        ..value = label
        ..fontSize = 11
        ..wrapText = true;
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      );
      final pdf = PdfFile.open(
        OfficePrint.workbook(
          book,
          fonts: OfficeFontSet(
            primary: face,
            faces: [OfficeFontFace(family: family, font: face)],
          ),
        ),
      );
      final runs = pdf.displayList(0).runs;
      expect(
        runs.map((run) => run.y).toSet(),
        hasLength(family == 'Verdana' ? 1 : 2),
      );
    }
  });

  test('compact Calibri lists reserve one trailing point when wrapping', () {
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1">
    <xf xfId="0" fontId="0" applyAlignment="1">
      <alignment vertical="bottom" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final metrics = FontMetrics(font: face, fontSizePoints: 11);
    for (final (separator, padding, lines) in [(',', 4, 2), (':', 5, 1)]) {
      final label = '1/2$separator${'1' * 60}';
      final labelWidth = label.runes.fold<int>(
        0,
        (width, cp) => width + metrics.characterWidth(cp).round(),
      );
      final sheet = SmlWorksheet(name: 'Labels', sheetId: 1)
        ..pageSetup = SmlPageSetup(paperSize: 9)
        ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
        ..setColumnWidth(0, (labelWidth + padding) * 4 / 3)
        ..setRowHeight(0, SmlWorksheet.rowHeightFromExcel(45));
      sheet.cellA1('A1')
        ..value = label
        ..wrapText = true;
      final pdf = PdfFile.open(
        OfficePrint.workbook(
          SmlWorkbook(sheets: [sheet], styles: styles),
          fonts: OfficeFontSet(
            faces: [OfficeFontFace(family: 'Calibri', font: face)],
          ),
        ),
      );
      expect(
        pdf.displayList(0).runs.map((run) => run.y).toSet(),
        hasLength(lines),
      );
    }
  });

  test('inferred Calibri print wraps text at the trailing inset', () {
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf xfId="0" fontId="0" applyAlignment="1"><alignment wrapText="1"/></xf>
    <xf xfId="0" fontId="0" applyAlignment="1">
      <alignment vertical="top" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final printDigit = FontMetrics(
      font: face,
      fontSizePoints: 11,
    ).characterWidth(0x30).round();
    final sheet = SmlWorksheet(name: 'Wrap', sheetId: 1)
      ..pageSetup = (SmlPageSetup()..importedWithoutPageSetup = true)
      ..hasImportedWorksheetView = true
      ..importDefaultColumnWidth(baseCharacters: 10)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(14.95)
      ..importRowHeight(
        0,
        SmlWorksheet.rowHeightFromExcel(38),
        automatic: false,
      );
    sheet.cellA1('A1')
      ..value = 'One last word'
      ..wrapText = true;
    final fonts = OfficeFontSet(
      faces: [OfficeFontFace(family: 'Calibri', font: face)],
    );
    for (final (hasView, defaultHeight) in [
      (true, 14.95),
      (false, 15.0),
      (true, 15.0),
    ]) {
      final workbook = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      );
      final imported = workbook.firstSheet
        ..hasImportedWorksheetView = hasView
        ..importDefaultColumnWidth(baseCharacters: hasView ? 10 : null)
        ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(
          defaultHeight,
        );
      imported.pageSetup!.importedWithoutPageSetup = true;
      for (final (merged, styleIndex, size, label) in [
        (false, 0, 11.0, 'One last word'),
        (false, 0, 11.0, 'Δ equals −100 EUR'),
        if (hasView) ...[
          (false, 1, 10.0, 'Estimated change from plan'),
          (false, 1, 10.0, 'Notes for İpek'),
          (false, 1, 11.0, 'One last word'),
          (false, 1, 11.0, 'Change −100 EUR'),
        ],
        (true, 0, 11.0, 'One last word'),
        (true, 0, 11.0, 'Δ equals −100 EUR'),
        (true, 0, 9.0, 'One last word'),
      ]) {
        final retainedGridCase =
            merged && size == 9 || !merged && styleIndex == 1 && size == 10;
        if (hasView && defaultHeight == 15 && !retainedGridCase) continue;
        imported.cellA1('A1')
          ..styleIndex = styleIndex
          ..fontSize = size
          ..value = label;
        final metrics = FontMetrics(font: face, fontSizePoints: size);
        final labelWidth = label.runes.fold<int>(
          0,
          (width, cp) => width + metrics.characterWidth(cp).round(),
        );
        const secondColumnWidth = 24;
        if (merged && imported.merges.isEmpty) {
          imported.merges.add(SmlMerge.parse('A1:B1'));
          imported.importColumnWidth(1, secondColumnWidth / printDigit);
        }
        for (final (padding, expected) in [(4, 2), (5, 1)]) {
          final firstColumnWidth =
              labelWidth + padding - (merged ? secondColumnWidth : 0);
          imported.importColumnWidth(0, firstColumnWidth / printDigit);
          final pdf = PdfFile.open(
            OfficePrint.workbook(workbook, fonts: fonts),
          );
          final baselines = pdf.displayList(0).runs.map((run) => run.y).toSet();
          expect(
            baselines,
            hasLength(expected),
            reason:
                'Worksheet view: $hasView, height: $defaultHeight, merged: $merged, style: $styleIndex, font size: $size, clearance: $padding',
          );
          if (styleIndex == 1 && size == 10 && expected == 2) {
            expect(baselines.last - baselines.first, closeTo(14, .001));
          }
        }
      }
    }
  });

  test('merged Calibri notes fit whole lines inside fixed print rows', () {
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1">
    <xf xfId="0" fontId="0" applyAlignment="1"><alignment wrapText="1"/></xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Notes', sheetId: 1)
      ..pageSetup = (SmlPageSetup(paperSize: 9, marginTopIn: .75)
        ..importedWithoutPageSetup = true)
      ..hasImportedWorksheetView = true
      ..importDefaultColumnWidth(baseCharacters: 10)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
      ..setColumnWidth(0, 140)
      ..setColumnWidth(1, 140)
      ..merges.add(SmlMerge.parse('A1:B2'));
    for (var row = 0; row < 2; row++) {
      sheet.importRowHeight(
        row,
        SmlWorksheet.rowHeightFromExcel(28),
        authoredAttribute: '28',
        automatic: false,
      );
    }
    sheet.cellA1('A1')
      ..fontSize = 10
      ..wrapText = true
      ..value = 'First\nSecond\nThird\nFourth\nFifth';

    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        fonts: OfficeFontSet(
          primary: face,
          faces: [OfficeFontFace(font: face, family: 'Calibri')],
        ),
      ),
    );
    final lines = <double, StringBuffer>{};
    for (final run in pdf.displayList(0).runs) {
      lines.putIfAbsent(run.y, StringBuffer.new).write(run.text);
    }
    expect(lines.values.map((line) => line.toString().trim()), [
      'First',
      'Second',
      'Third',
      'Fourth',
    ]);
    final baselines = lines.keys.toList();
    for (var line = 1; line < baselines.length; line++) {
      expect(baselines[line] - baselines[line - 1], closeTo(14, .001));
    }
  });

  group('Arial text on an imported 11-point Carlito print grid', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="3">
    <font><sz val="11"/><name val="Carlito"/></font>
    <font><sz val="11"/><name val="Arial"/></font>
    <font><b/><sz val="14"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="3">
    <xf fontId="0" xfId="0"/>
    <xf fontId="1" xfId="0" applyFont="1" applyAlignment="1"><alignment vertical="top" wrapText="1"/></xf>
    <xf fontId="2" xfId="0" applyFont="1"/>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final fonts = OfficeFontSet(
      primary: face,
      faces: [OfficeFontFace(font: face, family: 'Arial')],
    );

    SmlWorkbook imported(SmlWorksheet sheet) => SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );

    test('wraps at the trailing boundary except after a hard hyphen', () {
      final sheet = SmlWorksheet(name: 'Wrap', sheetId: 1)
        ..pageSetup = SmlPageSetup(paperSize: 9)
        ..printArea = SmlRange.parse('A1')
        ..setRowHeight(0, 60);
      sheet.cellA1('A1')
        ..styleIndex = 1
        ..value = 'Fixture';
      final book = imported(sheet);
      final metrics = FontMetrics(font: face, fontSizePoints: 11);
      String firstLine(String text, String prefix, int padding) {
        final width = prefix.runes.fold(
          padding,
          (width, cp) => width + metrics.characterWidth(cp).round(),
        );
        book.firstSheet
          ..cellA1('A1').value = text
          ..setColumnWidth(0, width * 4 / 3);
        final runs = PdfFile.open(
          OfficePrint.workbook(book, fonts: fonts),
        ).displayList(0).runs;
        return runs
            .where((run) => run.y == runs.first.y)
            .map((run) => run.text)
            .join()
            .trim();
      }

      expect(
        firstLine('Alpha beta gamma delta', 'Alpha beta gamma', 4),
        'Alpha beta',
      );
      expect(
        firstLine('Alpha beta gamma delta', 'Alpha beta gamma', 5),
        'Alpha beta gamma',
      );
      expect(
        firstLine('Alpha beta-gamma delta', 'Alpha beta-', 2),
        'Alpha beta-',
      );
      expect(firstLine('A ≥ B and C more', 'A ≥ B and C', 5), 'A ≥ B and C');
    });

    test('grows an automatic row for a larger unmerged Arial heading', () {
      final sheet = SmlWorksheet(name: 'Heading', sheetId: 1)
        ..pageSetup = SmlPageSetup(paperSize: 9)
        ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
        ..printArea = SmlRange.parse('A1:A3');
      sheet.cellA1('A1').value = 'X';
      sheet.cellA1('A2')
        ..styleIndex = 2
        ..fontSize = 14
        ..fontBold = true
        ..value = 'Heading';
      sheet.cellA1('A3').value = 'Y';
      final runs = PdfFile.open(
        OfficePrint.workbook(imported(sheet), fonts: fonts),
      ).displayList(0).runs;
      final before = runs.singleWhere((run) => run.text == 'X');
      final after = runs.singleWhere((run) => run.text == 'Y');
      expect(after.y - before.y, closeTo(14 + 18, .01));
    });
  });

  test('Carlito print grid uses a five-point inset for a final Arial line', () {
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Carlito"/></font>
    <font><sz val="10"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0" xfId="0"/>
    <xf fontId="1" xfId="0" applyFont="1" applyAlignment="1"><alignment vertical="top" wrapText="1"/></xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    const label = 'alpha beta gamma';
    final sheet = SmlWorksheet(name: 'Text', sheetId: 1)
      ..pageSetup = SmlPageSetup(marginTopIn: 0.75)
      ..printArea = SmlRange.parse('A1')
      ..setRowHeight(0, 60);
    sheet.cellA1('A1')
      ..styleIndex = 1
      ..fontSize = 10
      ..value = label;
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final metrics = FontMetrics(font: face, fontSizePoints: 10);
    final fonts = OfficeFontSet(
      primary: face,
      faces: [OfficeFontFace(family: 'Arial', font: face)],
    );
    int countLines(String text, int padding) {
      final width = text.runes.fold(
        0,
        (w, cp) => w + metrics.characterWidth(cp).round(),
      );
      book.firstSheet
        ..cellA1('A1').value = text
        ..setColumnWidth(0, (width + padding) * 4 / 3);
      final pdf = PdfFile.open(OfficePrint.workbook(book, fonts: fonts));
      return pdf.displayList(0).runs.map((run) => run.y).toSet().length;
    }

    for (final text in [label, 'A − B → C ≤ D ≈ E']) {
      expect(countLines(text, 4), 2);
      expect(countLines(text, 5), 1);
    }
    final commands = _inflated(OfficePrint.workbook(book, fonts: fonts)).join();
    final firstMatrix = RegExp(
      r'1 0 0 -1 [\d.]+ ([\d.]+) Tm',
    ).firstMatch(commands)!;
    expect(
      double.parse(firstMatrix[1]!),
      closeTo(55 + metrics.typographicAscender.ceil(), 0.01),
    );
    expect(commands, matches(r'55 [\d.]+ 44 re\nW n'));

    final printed = book.firstSheet..printArea = SmlRange.parse('A1:A5');
    for (final (row, height) in [300, 302, 43, 43, 43].indexed) {
      printed.setRowHeight(row, height * 4 / 3);
    }
    for (final address in ['A3', 'A4']) {
      printed.cellA1(address)
        ..styleIndex = 1
        ..fontSize = 10
        ..value = label;
    }
    printed.cellA1('A5').fillRgb = 'D0D0D0';
    final edgeCommands = _inflated(
      OfficePrint.workbook(book, fonts: fonts),
    ).join();
    expect(edgeCommands, matches(r'657 [\d.]+ 42 re\nW n'));
    final clip = RegExp(r'700 [\d.]+ 42\.001 re\nW n').firstMatch(edgeCommands);
    final underlay = RegExp(r'742 [\d.]+ 43 re\nf').firstMatch(edgeCommands);
    expect(clip, isNotNull);
    expect(underlay, isNotNull);
    expect(underlay!.start, lessThan(clip!.start));
  });

  test('centered native print measures a Western label with an LRM', () {
    const family = 'Arial';
    const plain = 'P555-555-555';
    const marked = 'P555-\u200E555-555';
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Bold.ttf',
      ).readAsBytesSync(),
    );
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><b/><sz val="10"/><name val="$family"/></font></fonts>
  <cellXfs count="1">
    <xf fontId="0" applyFont="1" applyAlignment="1">
      <alignment horizontal="center" vertical="center"/>
    </xf>
  </cellXfs>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Labels', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1:A2')
      ..setColumnWidth(0, 180);
    for (final (row, label) in [plain, marked].indexed) {
      sheet.setRowHeight(row, 30);
      sheet.cell(SmlCellRef(0, row))
        ..value = label
        ..fontSize = 10
        ..fontBold = true
        ..horizontalAlign = SmlHAlign.center;
    }
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final pdf = OfficePrint.workbook(
      book,
      fonts: OfficeFontSet(
        faces: [OfficeFontFace(font: face, family: family, weight: 700)],
      ),
    );
    final rows = <double, List<double>>{};
    final matrices = RegExp(r'1 0 0 -1 ([\d.]+) ([\d.]+) Tm');
    for (final match in matrices.allMatches(_inflated(pdf).join())) {
      final x = double.parse(match[1]!);
      final y = double.parse(match[2]!);
      (rows[y] ??= []).add(x);
    }
    final [unmarked, directionMarked] = rows.values.toList();
    expect(
      (unmarked.length, directionMarked.length),
      (plain.length, plain.length),
    );

    final metrics = FontMetrics(font: face, fontSizePoints: 10);
    final gridWidth = plain.runes.fold(
      0,
      (width, cp) => width + metrics.characterWidth(cp).round(),
    );
    final offset = (gridWidth - metrics.measureText(plain)) / 2;
    expect(directionMarked.first - unmarked.first, closeTo(offset, 0.001));
    for (var i = 1; i < plain.length; i++) {
      expect(directionMarked[i] - unmarked[i], closeTo(offset, 0.001));
    }
    expect(book.firstSheet.cellA1('A2').value, marked);
  });

  test('centered Aptos uses whole-point print advances', () {
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Aptos"/></font></fonts>
  <cellXfs count="1">
    <xf fontId="0" applyAlignment="1"><alignment vertical="center"/></xf>
  </cellXfs>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Centered', sheetId: 1)
      ..pageSetup = SmlPageSetup(scale: 85)
      ..printArea = SmlRange.parse('A1');
    sheet.setColumnWidth(0, 100);
    sheet.cellA1('A1').value = 'kkkk';
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final bytes = OfficePrint.workbook(book, font: face);
    final positions = RegExp(r'1 0 0 -1 ([0-9.]+) [0-9.]+ Tm')
        .allMatches(_inflated(bytes).join())
        .map((match) => double.parse(match.group(1)!))
        .toList();
    expect(positions, hasLength(4));
    for (var i = 1; i < positions.length; i++) {
      expect(positions[i] - positions[i - 1], closeTo(6 * 0.85, 0.001));
    }
  });

  test('accounting text reserves glyph widths without inserting spaces', () {
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <numFmts count="1"><numFmt numFmtId="164" formatCode="0;0;0;_-@_-"/></numFmts>
  <cellXfs count="2"><xf/><xf numFmtId="164" applyNumberFormat="1"/></cellXfs>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Labels', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..setColumnWidth(0, 100);
    sheet.cellA1('A1').value = 'Plain';
    sheet.cellA1('A2')
      ..value = 'Padded'
      ..styleIndex = 1;
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final pdf = PdfFile.open(OfficePrint.workbook(book, font: face));
    final runs = pdf.displayList(0).runs;
    final plain = runs.singleWhere((run) => run.text == 'Plain');
    final padded = runs.singleWhere((run) => run.text == 'Padded');
    final metrics = FontMetrics(font: face, fontSizePoints: 11);
    expect(
      padded.x - plain.x,
      closeTo(metrics.characterWidth(0x2d).round(), 0.01),
    );
    expect(book.firstSheet.cellA1('A2').value, 'Padded');
  });

  test('accounting zero reserves digit widths before the currency symbol', () {
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <numFmts count="4">
    <numFmt numFmtId="164" formatCode="0;0;&quot;-&quot;??&quot; €&quot;"/>
    <numFmt numFmtId="165" formatCode="0;0;&quot;- €&quot;"/>
    <numFmt numFmtId="166" formatCode="0;0;&quot;-?? €&quot;"/>
    <numFmt numFmtId="167" formatCode="0;0;* &quot;-&quot;??&quot; €&quot;"/>
  </numFmts>
  <cellXfs count="4">
    <xf numFmtId="164" applyNumberFormat="1"/>
    <xf numFmtId="165" applyNumberFormat="1"/>
    <xf numFmtId="166" applyNumberFormat="1"/>
    <xf numFmtId="167" applyNumberFormat="1" applyAlignment="1">
      <alignment horizontal="left"/>
    </xf>
  </cellXfs>
</styleSheet>''');
    expect(styles.zeroDigitSpacingAt(0), (offset: 1, count: 2));
    expect(styles.zeroDigitSpacingAt(2), isNull);
    expect(styles.format(0, 0), '- €');
    final sheet = SmlWorksheet(name: 'Amounts', sheetId: 1)
      ..pageSetup = SmlPageSetup(scale: 70)
      ..setColumnWidth(0, 120);
    for (var row = 0; row < 2; row++) {
      sheet.cell(SmlCellRef(0, row))
        ..value = 0
        ..styleIndex = row;
    }
    sheet.cellA1('A3')
      ..value = 0
      ..horizontalAlign = SmlHAlign.left
      ..styleIndex = 3;
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final pdf = PdfFile.open(OfficePrint.workbook(book, font: face));
    final marks = pdf.displayList(0).ops.whereType<PdfDrawText>();
    final dashes = marks.where((mark) => mark.text == '-').toList();
    final euros = marks.where((mark) => mark.text == '€').toList();
    expect(dashes, hasLength(3));
    expect(euros, hasLength(3));
    expect(dashes[1].x - dashes[0].x, closeTo(8.4, .01));
    expect(euros[0].x, closeTo(euros[1].x, .01));
    expect(dashes[2].x, closeTo(dashes[0].x, .01));
    expect(euros[2].x, closeTo(euros[0].x, .01));
  });

  test('accounting space fill separates the minus sign from the amount', () {
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <numFmts count="2">
    <numFmt numFmtId="164" formatCode="0;&#92;-* 0_x"/>
    <numFmt numFmtId="165" formatCode="0;&#92;-0_x"/>
  </numFmts>
  <cellXfs count="3">
    <xf numFmtId="164" applyNumberFormat="1"/>
    <xf numFmtId="165" applyNumberFormat="1"/>
    <xf numFmtId="164" applyNumberFormat="1" applyAlignment="1">
      <alignment horizontal="left"/>
    </xf>
  </cellXfs>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Amounts', sheetId: 1)
      ..pageSetup = SmlPageSetup(scale: 70)
      ..setColumnWidth(0, 120);
    sheet.cellA1('A1')
      ..value = -5
      ..styleIndex = 0;
    sheet.cellA1('A2')
      ..value = -5
      ..styleIndex = 1;
    sheet.cellA1('A3')
      ..value = -5
      ..horizontalAlign = SmlHAlign.left
      ..styleIndex = 2;
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final pdf = PdfFile.open(OfficePrint.workbook(book, font: face));
    final marks = pdf.displayList(0).ops.whereType<PdfDrawText>();
    final signs = marks.where((mark) => mark.text == '-').toList();
    final digits = marks.where((mark) => mark.text == '5').toList();
    expect(signs, hasLength(3));
    expect(digits, hasLength(3));
    expect(signs[0].x, lessThan(signs[1].x - 30));
    expect(digits[0].x, closeTo(digits[1].x, .001));
    expect(signs[2].x, closeTo(signs[0].x, .001));
    expect(digits[2].x, closeTo(digits[0].x, .001));
  });

  test('native indent uses three Normal font spaces per level', () {
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="10"/><name val="Liberation Sans"/></font>
    <font><sz val="8"/><name val="Liberation Sans"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="4">
    <xf fontId="1"><alignment horizontal="left" wrapText="1"/></xf>
    <xf fontId="1"><alignment horizontal="left" wrapText="1" indent="1"/></xf>
    <xf fontId="1"><alignment horizontal="right"/></xf>
    <xf fontId="1"><alignment horizontal="right" indent="2"/></xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Indent', sheetId: 1)
      ..pageSetup = SmlPageSetup(scale: 80)
      ..printArea = SmlRange.parse('A1:A4');
    sheet.setColumnWidth(0, 150);
    for (var i = 0; i < 4; i++) {
      final cell = sheet.cell(SmlCellRef(0, i))
        ..value = 'X'
        ..styleIndex = i
        ..fontSize = 8
        ..horizontalAlign = i < 2 ? SmlHAlign.left : SmlHAlign.right
        ..wrapText = i < 2;
      if (i == 1) cell.fillRgb = 'EEEEEE';
    }
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final editedStyle = book.firstSheet.cellA1('A2').styleIndex;
    expect(book.styles!.indentationAt(editedStyle), 1);
    final print = PdfFile.open(OfficePrint.workbook(book, font: face));
    final runs = print.displayList(0).runs.where((r) => r.text == 'X').toList();
    expect(runs, hasLength(4));
    expect(runs[1].x - runs[0].x, closeTo(7.2, 0.01));
    expect(runs[2].x - runs[3].x, closeTo(14.4, 0.01));
  });

  test(
    'native print fits a localized General decimal without changing the value',
    () {
      final sheet = SmlWorksheet(name: 'Print', sheetId: 1)
        ..pageSetup = SmlPageSetup()
        ..printArea = SmlRange.parse('A1');
      sheet.setColumnWidth(0, 56);
      const original = 12.3456789;
      sheet.cellA1('A1').value = original;
      final styles = SmlStyleSheet.parse(
        '<styleSheet xmlns="${OfficeNamespaces.x}">'
        '<cellXfs count="1"><xf numFmtId="0"/></cellXfs></styleSheet>',
      );
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      )..formulaLocale = 'de_DE';
      final bytes = OfficePrint.workbook(book);
      final text = PdfFile.open(
        bytes,
      ).displayList(0).runs.map((r) => r.text).join();
      expect(text, '12,346');
      expect(book.firstSheet.cellA1('A1').value, original);
    },
  );

  test(
    'General print fits long integers with localized scientific notation',
    () {
      final sheet = SmlWorksheet(name: 'Print', sheetId: 1)
        ..pageSetup = SmlPageSetup()
        ..printArea = SmlRange.parse('A1:B3');
      sheet.setColumnWidth(0, 65 * 4 / 3);
      sheet.setColumnWidth(1, 82 * 4 / 3);
      sheet.cellA1('A1').value = 1234567890;
      sheet.cellA1('A2').value = 123456789012345;
      sheet.cellA1('B1').value = 123456789012345;
      sheet.cellA1('B2').value = 123456789012.5;
      sheet.cellA1('A3')
        ..wrapText = true
        ..value = 123456789012345;
      final styles = SmlStyleSheet.parse(
        '<styleSheet xmlns="${OfficeNamespaces.x}">'
        '<cellXfs count="1"><xf numFmtId="0"/></cellXfs></styleSheet>',
      );
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      )..formulaLocale = 'de_DE';
      final face = SfntFont.parse(
        File(
          '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
        ).readAsBytesSync(),
      );
      final pdf = PdfFile.open(OfficePrint.workbook(book, font: face));
      final rows = <double, StringBuffer>{};
      for (final run in pdf.displayList(0).runs) {
        rows.putIfAbsent(run.y, StringBuffer.new).write(run.text);
      }
      expect(rows.values.map((row) => row.toString()), [
        '1234567890'
            '1,23457E+14',
        '1,2346E+14'
            '1,23457E+11',
        '1,235E+14',
      ]);
      expect(book.firstSheet.cellA1('A2').value, 123456789012345);
      expect(book.firstSheet.cellA1('A3').value, 123456789012345);
    },
  );

  test('General print fits inherited Calibri columns at native precision', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf fontId="0" xfId="0" numFmtId="0"/></cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final digitWidth = FontMetrics(
      font: face,
      fontSizePoints: 11,
    ).characterWidth(0x30).round();
    final sheet = SmlWorksheet(name: 'Amounts', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..hasImportedWorksheetView = true
      ..importDefaultColumnWidth(
        excelWidth: 52 / digitWidth,
        baseCharacters: 10,
      )
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(14.95);
    sheet.cellA1('A1').value = 1234567890;
    final book = SmlWorkbook(sheets: [sheet], styles: styles)
      ..formulaLocale = 'de_DE';
    final fonts = OfficeFontSet(
      faces: [OfficeFontFace(font: face, family: 'Calibri')],
    );
    String printed() => PdfFile.open(
      OfficePrint.workbook(book, fonts: fonts),
    ).displayList(0).runs.map((run) => run.text).join();
    expect(printed(), '1,2E+09');
    sheet.importColumnWidth(0, 52 / digitWidth);
    expect(printed(), '1,23E+09');
    expect(sheet.cellA1('A1').value, 1234567890);
  });

  final legacyPrintStyles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="10"/><name val="MS Sans Serif"/></font>
    <font><sz val="10"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="4">
    <xf fontId="0" xfId="0" numFmtId="0"/>
    <xf fontId="1" xfId="0" numFmtId="0" applyFont="1"/>
    <xf fontId="1" xfId="0" numFmtId="0" applyFont="1" applyAlignment="1">
      <alignment vertical="top" wrapText="1"/>
    </xf>
    <xf fontId="1" xfId="0" numFmtId="0" applyFont="1" applyAlignment="1">
      <alignment vertical="top"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');

  test('Unavailable MS Sans Serif keeps native print column widths', () {
    final sheet = SmlWorksheet(name: 'Print', sheetId: 1)
      ..pageSetup = SmlPageSetup(marginLeftIn: 0.7, marginRightIn: 0.7)
      ..printArea = SmlRange.parse('A1:C1')
      ..importColumnWidth(0, 5.7265625)
      ..importColumnWidth(1, 85.7265625)
      ..importColumnWidth(2, 5.7265625);
    sheet.cellA1('B1').value = 'First';
    sheet.cellA1('C1').value = 'Last';
    final book = SmlWorkbook(sheets: [sheet], styles: legacyPrintStyles);
    final pdf = PdfFile.open(OfficePrint.workbook(book));

    expect(pdf.pageCount, 1);
    final text = pdf.displayList(0).runs;
    expect(text.map((run) => run.text).join(), 'FirstLast');
    expect(text.last.x - text.first.x, closeTo(429, 0.001));
  });

  test('top-aligned Calibri and Arial text use the native 10-point grid', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="10"/><name val="Calibri"/></font>
    <font><sz val="10"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="3">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="0" applyAlignment="1">
      <alignment vertical="top"/>
    </xf>
    <xf xfId="0" fontId="1" applyFont="1" applyAlignment="1">
      <alignment vertical="top"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Labels', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9, marginLeftIn: 0.7)
      ..printArea = SmlRange.parse('A1:B1')
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(12.75)
      ..setColumnWidth(0, 100);
    sheet.cellA1('B1').value = 'Next label';
    final book = SmlWorkbook(sheets: [sheet], styles: styles);
    for (final style in [1, 2]) {
      sheet.cellA1('A1')
        ..styleIndex = style
        ..fontSize = 10
        ..value = 'First label';
      final pdf = PdfFile.open(OfficePrint.workbook(book, font: font));
      final first = pdf.displayList(0).ops.whereType<PdfDrawText>().first;
      expect(first.text, startsWith('F'));
      expect(first.x, closeTo(53, .001));
    }
  });

  test('Arial print wrapping refits automatic rows on a Calibri 10 grid', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="3">
    <font><sz val="10"/><name val="Calibri"/></font>
    <font><sz val="14"/><name val="Arial"/></font>
    <font><sz val="10"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="3">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="1" applyFont="1" applyAlignment="1">
      <alignment vertical="top" wrapText="1"/>
    </xf>
    <xf xfId="0" fontId="2" applyFont="1" applyAlignment="1">
      <alignment vertical="top"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Wrap', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..printArea = SmlRange.parse('A1:B3')
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(12.75)
      ..setColumnWidth(0, 100)
      ..setColumnWidth(1, 100);
    sheet.importRowHeight(
      0,
      SmlWorksheet.rowHeightFromExcel(36),
      automatic: true,
    );
    sheet.setRowHeight(1, SmlWorksheet.rowHeightFromExcel(45));
    final rich = SharedStringTable.parse(
      '<sst xmlns="${OfficeNamespaces.x}"><si>'
      '<r><t>First</t></r>'
      '<r><rPr><rFont val="Arial"/><sz val="14"/><b/></rPr>'
      '<t xml:space="preserve">\nSecond</t></r>'
      '</si><si>'
      '<r><t>First</t></r>'
      '<r><rPr><rFont val="Arial"/><sz val="8"/><u/></rPr>'
      '<t xml:space="preserve">\nY \nZ</t></r>'
      '</si></sst>',
    );
    for (final row in [0, 1]) {
      sheet.cell(SmlCellRef(0, row))
        ..styleIndex = 1
        ..fontSize = 14
        ..wrapText = true
        ..value = rich[row]
        ..sourceRichString = rich.richAt(row);
    }
    for (final row in [0, 1, 2]) {
      sheet.cell(SmlCellRef(1, row))
        ..styleIndex = 2
        ..fontSize = 10
        ..value = 'X';
    }
    final book = SmlWorkbook(sheets: [sheet], styles: styles);
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        book,
        fonts: OfficeFontSet(
          primary: face,
          faces: [OfficeFontFace(font: face, family: 'Arial')],
        ),
      ),
    );
    final marks = pdf.displayList(0).ops.whereType<PdfDrawText>();
    final ys = [
      for (final op in marks)
        if (op.text == 'X') op.y,
    ];
    expect(ys, hasLength(3));
    expect(ys[1] - ys[0], closeTo(38, .001));
    expect(ys[2] - ys[1], closeTo(45, .001));
    final y = marks.singleWhere((op) => op.text == 'Y');
    final z = marks.singleWhere((op) => op.text == 'Z');
    expect(z.y - y.y, closeTo(11, .001));
    final lines = pdf.displayList(0).ops.whereType<PdfStrokePath>().toList();
    expect(lines, hasLength(2));
    final metrics = FontMetrics(font: face, fontSizePoints: 8);
    final expectedWidth =
        metrics.characterWidth(0x59).round() +
        metrics.characterWidth(0x20).round();
    final firstLine = lines.first.points;
    expect(firstLine.last.x - firstLine.first.x, closeTo(expectedWidth, .001));
  });

  test('width-fitted Arial rows project cached line heights', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="10"/><name val="Arial"/></font>
    <font><sz val="9"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf xfId="0" fontId="0" applyAlignment="1">
      <alignment vertical="top" wrapText="1"/>
    </xf>
    <xf xfId="0" fontId="1" applyFont="1" applyAlignment="1">
      <alignment vertical="top" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Wrap', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9, fitToPage: true, fitToHeight: 0)
      ..printArea = SmlRange.parse('A1:B8')
      ..setColumnWidth(0, 100)
      ..setColumnWidth(1, 150)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(13.2);
    for (final (row, label, cachedHeight, styleIndex) in [
      (0, 'Simple', 26.4, 0),
      (1, 'First\nSecond', 26.4, 0),
      (2, 'First\nSecond', 22.8, 1),
      (3, 'First\nSecond\nThird', 34.2, 1),
      (4, 'Last', 13.8, 0),
      (5, 'First\nSecond', 39.6, 0),
      (6, 'First\nSecond\nThird', 45.6, 1),
      (7, 'Last', 13.8, 0),
    ]) {
      sheet.row(row).nativeBaselineDescentPx = .25;
      sheet.importRowHeight(
        row,
        SmlWorksheet.rowHeightFromExcel(cachedHeight),
        automatic: true,
      );
      sheet.cell(SmlCellRef(0, row))
        ..styleIndex = styleIndex
        ..fontSize = styleIndex == 1 ? 9 : 10
        ..value = label;
      sheet.cell(SmlCellRef(1, row))
        ..fontSize = 10
        ..value = 'X';
    }
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        font: font,
      ),
    );
    final baselines = [
      for (final op in pdf.displayList(0).ops.whereType<PdfDrawText>())
        if (op.text == 'X') op.y,
    ];
    expect(baselines, hasLength(8));
    for (final (row, expected) in const [14, 28, 26, 39, 14, 28, 39].indexed) {
      expect(baselines[row + 1] - baselines[row], closeTo(expected, .001));
    }
    sheet.cellA1('A7').value = 'X-ray';
    sheet.cellA1('A8')
      ..styleIndex = 1
      ..fontSize = 9
      ..value = 'X‐ray';
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final hyphens = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        fonts: OfficeFontSet(
          primary: face,
          faces: [OfficeFontFace(family: 'Arial', font: face)],
        ),
      ),
    ).displayList(0).ops.whereType<PdfDrawText>();
    final labels = hyphens.where((op) => op.text == 'X').toList();
    expect(labels, hasLength(10));
    // The marker column stays farther right than both measured labels.
    final insets = labels.map((glyph) => glyph.x).toSet().toList()..sort();
    expect(insets, hasLength(2));
  });

  final consolasPrintStyles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><sz val="11"/><name val="Consolas"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="3">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="1" applyFont="1" applyAlignment="1">
      <alignment vertical="top" wrapText="1"/>
    </xf>
    <xf xfId="0" fontId="1" applyFont="1" applyAlignment="1">
      <alignment wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');

  test('Consolas worksheet heights project onto the print grid', () {
    final sheet = SmlWorksheet(name: 'Wrap', sheetId: 1)
      ..pageSetup = SmlPageSetup(
        paperSize: 9,
        marginTopIn: .65,
        marginBottomIn: .65,
      )
      ..printArea = SmlRange.parse('A1:A5')
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(14);
    sheet.importRowHeight(
      0,
      SmlWorksheet.rowHeightFromExcel(96),
      automatic: true,
    );
    sheet.setRowHeight(1, SmlWorksheet.rowHeightFromExcel(15));
    sheet.importRowHeight(
      2,
      SmlWorksheet.rowHeightFromExcel(409.6),
      automatic: true,
    );
    sheet.importRowHeight(
      3,
      SmlWorksheet.rowHeightFromExcel(256),
      automatic: true,
    );
    for (final row in [0, 1, 2, 3, 4]) {
      sheet.row(row).nativeBaselineDescentPx = 0.2;
      sheet.cell(SmlCellRef(0, row))
        ..styleIndex = 1
        ..fontSize = 11
        ..wrapText = true
        ..value = 'X';
    }
    final book = SmlWorkbook(sheets: [sheet], styles: consolasPrintStyles);
    final pdf = PdfFile.open(OfficePrint.workbook(book, font: font));
    final baselines = [
      for (final op in pdf.displayList(0).ops.whereType<PdfDrawText>())
        if (op.text == 'X') op.y,
    ];
    expect(baselines, hasLength(5));
    expect(baselines[1] - baselines[0], closeTo(89, .001));
    expect(baselines[2] - baselines[1], closeTo(14, .001));
    expect(baselines[3] - baselines[2], closeTo(382, .001));
    expect(baselines[4] - baselines[3], closeTo(239, .001));
  });

  test('Consolas print wrap reserves a point except after a hard hyphen', () {
    final sheet = SmlWorksheet(name: 'Wrap', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..printArea = SmlRange.parse('A1')
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(14);
    sheet.importRowHeight(
      0,
      SmlWorksheet.rowHeightFromExcel(64),
      automatic: true,
    );
    sheet.row(0).nativeBaselineDescentPx = .2;
    final cell = sheet.cellA1('A1')
      ..styleIndex = 1
      ..fontSize = 11
      ..wrapText = true;
    final book = SmlWorkbook(sheets: [sheet], styles: consolasPrintStyles);
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationMono-Regular.ttf',
      ).readAsBytesSync(),
    );
    final fonts = OfficeFontSet(
      primary: face,
      faces: [OfficeFontFace(font: face, family: 'Consolas')],
    );
    String firstLine(String text, int width) {
      cell.value = text;
      sheet.setColumnWidth(0, width * 4 / 3);
      final runs = PdfFile.open(
        OfficePrint.workbook(book, fonts: fonts),
      ).displayList(0).runs;
      return runs
          .where((run) => run.y == runs.first.y)
          .map((run) => run.text)
          .join()
          .trimRight();
    }

    final glyphWidth = FontMetrics(
      font: face,
      fontSizePoints: 11,
    ).characterWidth(0x2d).round();
    final prefixWidth = 'Alpha beta-'.length * glyphWidth;
    expect(firstLine('Alpha beta-gamma', prefixWidth + 1), 'Alpha beta-');
    expect(firstLine('Alpha beta-gamma', prefixWidth), 'Alpha');
    expect(firstLine('Alpha betas gamma', prefixWidth + 4), 'Alpha');
    expect(firstLine('Alpha betas gamma', prefixWidth + 5), 'Alpha betas');
  });

  test('wrapped bottom Consolas labels end three points inside the row', () {
    final sheet = SmlWorksheet(name: 'Wrap', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9, marginTopIn: .5)
      ..printArea = SmlRange.parse('A1')
      ..setColumnWidth(0, 60)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(14);
    sheet.importRowHeight(
      0,
      SmlWorksheet.rowHeightFromExcel(64),
      automatic: true,
    );
    sheet.row(0).nativeBaselineDescentPx = .2;
    sheet.cellA1('A1')
      ..styleIndex = 2
      ..fontSize = 11
      ..wrapText = true
      ..value = 'Alpha betas';
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationMono-Regular.ttf',
      ).readAsBytesSync(),
    );
    final fonts = OfficeFontSet(
      primary: face,
      faces: [OfficeFontFace(font: face, family: 'Consolas')],
    );
    final book = SmlWorkbook(sheets: [sheet], styles: consolasPrintStyles);
    final pdf = PdfFile.open(OfficePrint.workbook(book, fonts: fonts));
    final marks = pdf.displayList(0).ops.whereType<PdfDrawText>().toList();
    // Display-list text positions include the glyph's font size. The row
    // starts at 36 pt and its 64 pt screen height projects to 59 pt.
    expect(marks.last.y + marks.last.size, closeTo(36 + 59 - 3, .001));
    expect(marks.last.y - marks.first.y, closeTo(14, .001));
  });

  test('Consolas superscripts extend the incoming line step by two points', () {
    final sheet = SmlWorksheet(name: 'Wrap', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..printArea = SmlRange.parse('A1')
      ..setColumnWidth(0, 100)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(14);
    sheet.importRowHeight(
      0,
      SmlWorksheet.rowHeightFromExcel(64),
      automatic: true,
    );
    sheet.row(0).nativeBaselineDescentPx = .2;
    final rich = SharedStringTable.parse(
      '<sst xmlns="${OfficeNamespaces.x}"><si>'
      '<r><t>A&#10;B</t></r>'
      '<r><rPr><vertAlign val="superscript"/></rPr><t>*</t></r>'
      '<r><t>&#10;C</t></r>'
      '</si></sst>',
    );
    sheet.cellA1('A1')
      ..styleIndex = 1
      ..fontSize = 11
      ..wrapText = true
      ..value = rich[0]
      ..sourceRichString = rich.richAt(0);
    final book = SmlWorkbook(sheets: [sheet], styles: consolasPrintStyles);
    final pdf = PdfFile.open(OfficePrint.workbook(book, font: font));
    final marks = {
      for (final mark in pdf.displayList(0).ops.whereType<PdfDrawText>())
        mark.text: mark,
    };
    double baseline(String label) => marks[label]!.y + marks[label]!.size;
    expect(baseline('B') - baseline('A'), closeTo(16, .001));
    expect(baseline('C') - baseline('B'), closeTo(14, .001));
    expect(marks['*']!.size, 7);
    expect(baseline('B') - baseline('*'), closeTo(4, .001));
  });

  test('Calibri 11 wraps refit automatic rows on Calibri 10 print grids', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="10"/><name val="Calibri"/></font>
    <font><sz val="11"/><name val="Calibri"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="4">
    <xf xfId="0" fontId="0"/>
    <xf xfId="0" fontId="1" applyFont="1" applyAlignment="1">
      <alignment horizontal="left" vertical="top" wrapText="1"/>
    </xf>
    <xf xfId="0" fontId="1" applyFont="1" applyAlignment="1">
      <alignment horizontal="left" vertical="top"/>
    </xf>
    <xf xfId="0" fontId="1" applyFont="1" applyAlignment="1">
      <alignment wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Wrap', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9)
      ..printArea = SmlRange.parse('A1:B3')
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(15)
      ..setColumnWidth(0, 100)
      ..setColumnWidth(1, 100);
    sheet.columnProperties[0] = const {'style': '2'};
    sheet.importRowHeight(
      0,
      SmlWorksheet.rowHeightFromExcel(30.75),
      automatic: true,
    );
    sheet.setRowHeight(1, SmlWorksheet.rowHeightFromExcel(40));
    for (final row in [0, 1]) {
      sheet.cell(SmlCellRef(0, row))
        ..styleIndex = 1
        ..fontSize = 11
        ..wrapText = true
        ..horizontalAlign = SmlHAlign.left
        ..value = 'One\nTwo\nThree';
    }
    for (final row in [0, 1, 2]) {
      sheet.cell(SmlCellRef(1, row))
        ..styleIndex = 2
        ..fontSize = 11
        ..horizontalAlign = SmlHAlign.left
        ..value = 'X';
    }
    final book = SmlWorkbook(sheets: [sheet], styles: styles);
    for (final inherited in [true, false]) {
      if (!inherited) {
        sheet.columnProperties.remove(0);
        sheet.importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(
          12.75,
        );
        sheet.cellA1('A1')
          ..styleIndex = 3
          ..horizontalAlign = SmlHAlign.general;
      }
      final pdf = PdfFile.open(OfficePrint.workbook(book, font: font));
      final baselines = [
        for (final op in pdf.displayList(0).ops.whereType<PdfDrawText>())
          if (op.text == 'X') op.y,
      ];
      expect(baselines, hasLength(3));
      expect(baselines[1] - baselines[0], closeTo(48, .001));
      expect(baselines[2] - baselines[1], closeTo(40, .001));
    }
  });

  test('Legacy anchored cover pictures follow the saved grid dimensions', () {
    final sheet = SmlWorksheet(name: 'Cover', sheetId: 1)
      ..pageSetup = SmlPageSetup(marginLeftIn: 0.7, marginRightIn: 0.7)
      ..importDefaultColumnWidth(excelWidth: 11.453125, baseCharacters: 10)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(14.5);
    for (var col = 0; col < SmlWorksheet.excelColumnCount; col++) {
      sheet.columnProperties[col] = const {'style': '1'};
    }
    sheet.drawings.add(
      SmlDrawing(
        col: 0,
        row: 0,
        importedEndMarker: (col: 13, row: 29, colEmu: 152400, rowEmu: 133350),
        visual: OfficeVisual(
          kind: OfficeVisualKind.picture,
          imageBytes: PngBytes.studioCard(width: 8, height: 8),
        ),
      ),
    );
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final bytes = OfficePrint.workbook(
      SmlWorkbook(sheets: [sheet], styles: legacyPrintStyles),
      fonts: OfficeFontSet(
        faces: [OfficeFontFace(font: face, family: 'Arial')],
      ),
    );

    expect(PdfFile.open(bytes).pageCount, 2);
    final content = _inflated(bytes).join();
    expect(content, contains('1 0 0 1 50 56 cm'));
    expect(content, contains('1 0 0 1 -406 56 cm'));
    expect(content, contains('753 0 0 -445.500 0 445.500 cm'));
  });

  test('Legacy Arial print refits automatic wrapped rows only', () {
    final sheet = SmlWorksheet(name: 'Wrap', sheetId: 1)
      ..pageSetup = SmlPageSetup(marginLeftIn: 0.7, marginRightIn: 0.7)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(12.5)
      ..importColumnWidth(0, 5.7265625)
      ..importColumnWidth(1, 85.7265625);
    for (var col = 0; col < SmlWorksheet.excelColumnCount; col++) {
      sheet.columnProperties[col] = const {'style': '1'};
    }
    for (final row in [0, 1, 3]) {
      sheet.cell(SmlCellRef(0, row))
        ..styleIndex = 2
        ..fontSize = 10
        ..value = 'M';
      if (row < 2) {
        sheet.cell(SmlCellRef(1, row))
          ..styleIndex = 2
          ..fontSize = 10;
      }
    }
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final fonts = OfficeFontSet(
      faces: [OfficeFontFace(font: face, family: 'Arial')],
    );
    final book = SmlWorkbook(sheets: [sheet], styles: legacyPrintStyles);
    List<double> rowOffsets() {
      final pdf = PdfFile.open(OfficePrint.workbook(book, fonts: fonts));
      final ys = [
        for (final run in pdf.displayList(0).runs)
          if (run.text == 'M') run.y,
      ];
      return [ys[1] - ys[0], ys[2] - ys[1]];
    }

    for (final (columnWidth, fits, wraps) in [
      (85.7265625, '${'X' * 58}i', '${'X' * 57}iiiii'),
      (49.0, 'X' * 33, '${'X' * 32}iiii'),
      (13.0, '${'X' * 8}i', '${'X' * 7}iiiii'),
    ]) {
      sheet.importColumnWidth(1, columnWidth);
      sheet.cellA1('B1').value = fits;
      sheet.cellA1('B2').value = wraps;
      // The automatic row uses 28 points, then the blank row uses 13.
      expect(rowOffsets(), [closeTo(14, 0.001), closeTo(41, 0.001)]);
    }
    sheet.setRowHeight(1, SmlWorksheet.rowHeightFromExcel(19));
    // The marker inside the fixed row snaps to a whole-point baseline.
    // The two outer markers still span 14 + 19 + 13 points.
    expect(rowOffsets().reduce((a, b) => a + b), closeTo(46, 0.001));
  });

  test('Legacy worksheet page bands use native serif text and origins', () {
    final sheet = SmlWorksheet(name: 'Amounts', sheetId: 1)
      ..pageSetup = SmlPageSetup(headerMarginIn: 0.5, footerMarginIn: 0.5)
      ..headerFooter = SmlHeaderFooter(
        headerCenter: '&A',
        footerCenter: 'Page &P',
      );
    sheet.cellA1('A1').value = 'Body';
    final serif = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSerif-Regular.ttf',
      ).readAsBytesSync(),
    );
    final fonts = OfficeFontSet(
      faces: [OfficeFontFace(font: serif, family: 'Times New Roman')],
    );
    final book = SmlWorkbook(sheets: [sheet], styles: legacyPrintStyles);
    final bytes = OfficePrint.workbook(book, fonts: fonts);
    final content = _inflated(bytes).join();
    final metrics = FontMetrics(font: serif, fontSizePoints: 10);
    for (final (label, baseline) in [('Amounts', 47), ('Page 1', 802)]) {
      final width = label.runes.fold<double>(
        0,
        (sum, rune) => sum + metrics.characterWidth(rune),
      );
      final x = ((210 / 25.4 * 72 - width) / 2).round();
      expect(content, contains('1 0 0 -1 $x $baseline Tm'));
    }
    expect(OfficeFontSet.worksheetPrintFallbackFamilies('MS Sans Serif'), [
      'Times New Roman',
    ]);
  });

  test('Legacy Arial top-aligned labels use native advances and wrapping', () {
    final sheet = SmlWorksheet(name: 'Wrap', sheetId: 1)
      ..pageSetup = SmlPageSetup(marginLeftIn: 0.7, marginRightIn: 0.7)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(12.5)
      ..importColumnWidth(0, 85.7265625);
    sheet.cellA1('A1')
      ..styleIndex = 3
      ..fontSize = 10
      ..value = 'WWW';
    sheet.cellA1('A2')
      ..styleIndex = 2
      ..fontSize = 10
      ..value = '${'X' * 60} i';
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final fonts = OfficeFontSet(
      faces: [OfficeFontFace(font: face, family: 'Arial')],
    );
    final book = SmlWorkbook(sheets: [sheet], styles: legacyPrintStyles);
    final pdf = PdfFile.open(OfficePrint.workbook(book, fonts: fonts));
    final glyphs = pdf.displayList(0).ops.whereType<PdfDrawText>();
    final widths = glyphs.where((g) => g.text == 'W').map((g) => g.x).toList();
    expect(widths[1] - widths[0], closeTo(9, 0.001));
    final x = glyphs.firstWhere((g) => g.text == 'X');
    final i = glyphs.singleWhere((g) => g.text == 'i');
    expect(i.y - x.y, closeTo(13, 0.001));

    sheet.setRowHeight(1, SmlWorksheet.rowHeightFromExcel(29));
    final fixed = _inflated(OfficePrint.workbook(book, fonts: fonts)).join();
    expect(fixed, contains('51 70 428 28 re\nW n'));
    expect(fixed, contains('1 0 0 -1 53 80 Tm'));
  });

  test('Legacy worksheet Arial keeps native advances for Latin Extended A', () {
    final sheet = SmlWorksheet(name: 'Names', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(13)
      ..importColumnWidth(0, 40);
    const label = 'WłśWW';
    sheet.cellA1('A1')
      ..styleIndex = 1
      ..fontSize = 10
      ..value = label;
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final fonts = OfficeFontSet(
      faces: [OfficeFontFace(font: face, family: 'Arial')],
    );
    final book = SmlWorkbook(sheets: [sheet], styles: legacyPrintStyles);
    final pdf = PdfFile.open(OfficePrint.workbook(book, fonts: fonts));
    final marks = pdf.displayList(0).ops.whereType<PdfDrawText>().toList();
    expect(marks.map((mark) => mark.text).join(), label);
    final metrics = FontMetrics(font: face, fontSizePoints: 10);
    for (var i = 1; i < marks.length; i++) {
      expect(
        marks[i].x - marks[i - 1].x,
        closeTo(metrics.characterWidth(label.codeUnitAt(i - 1)).round(), 0.001),
      );
    }
  });

  test('General print uses six significant digits for long integers', () {
    final sheet = SmlWorksheet(name: 'Print', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1:A4');
    sheet.setColumnWidth(0, 180);
    sheet.cellA1('A1').value = 12345678901;
    sheet.cellA1('A2').value = 123456789012345;
    sheet.cellA1('A3').value = -123450000000;
    sheet.cellA1('A4')
      ..styleIndex = 1
      ..value = 123456789012345;
    final styles = SmlStyleSheet.parse(
      '<styleSheet xmlns="${OfficeNamespaces.x}"><cellXfs count="2">'
      '<xf numFmtId="0"/>'
      '<xf numFmtId="1" applyNumberFormat="1"/></cellXfs></styleSheet>',
    );
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    )..formulaLocale = 'de_DE';
    final pdf = PdfFile.open(OfficePrint.workbook(book));
    final rows = <double, StringBuffer>{};
    for (final run in pdf.displayList(0).runs) {
      rows.putIfAbsent(run.y, StringBuffer.new).write(run.text);
    }
    expect(rows.values.map((row) => row.toString()), [
      '12345678901',
      '1,23457E+14',
      '-1,2345E+11',
      '123456789012345',
    ]);
    expect(book.firstSheet.cellA1('A2').value, 123456789012345);
  });

  test('native Accounting print aligns a leading space fill to the right', () {
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <numFmts count="3">
    <numFmt numFmtId="170" formatCode="_-* #,##0.00_-"/>
    <numFmt numFmtId="171" formatCode="#,##0.00_-"/>
    <numFmt numFmtId="172" formatCode="&quot;* &quot;#,##0.00"/>
  </numFmts>
  <cellXfs count="6">
    <xf numFmtId="170" applyAlignment="1">
      <alignment horizontal="left" vertical="top" wrapText="1"/>
    </xf>
    <xf numFmtId="171" applyAlignment="1">
      <alignment horizontal="right" vertical="top"/>
    </xf>
    <xf numFmtId="171" applyAlignment="1">
      <alignment horizontal="left" vertical="top" wrapText="1"/>
    </xf>
    <xf numFmtId="172"/>
    <xf numFmtId="170" applyAlignment="1">
      <alignment horizontal="left" vertical="top"/>
    </xf>
    <xf numFmtId="170" applyAlignment="1">
      <alignment horizontal="center" vertical="top" wrapText="1"/>
    </xf>
  </cellXfs>
</styleSheet>''');
    expect(styles.hasLeadingNumberSpaceFill(200, 0), isTrue);
    expect(styles.hasLeadingNumberSpaceFill(200, 3), isFalse);

    final sheet = SmlWorksheet(name: 'Amounts', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1:A5')
      ..setColumnWidth(0, 130);
    final alignments = [
      SmlHAlign.left,
      SmlHAlign.right,
      SmlHAlign.left,
      SmlHAlign.left,
      SmlHAlign.center,
    ];
    for (var row = 0; row < alignments.length; row++) {
      sheet.cell(SmlCellRef(0, row))
        ..value = 200
        ..styleIndex = row < 3 ? row : row + 1
        ..horizontalAlign = alignments[row]
        ..wrapText = row == 0 || row == 2 || row == 4;
    }
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final pdf = PdfFile.open(OfficePrint.workbook(book, font: face));
    final numbers = pdf
        .displayList(0)
        .runs
        .where((run) => run.text.contains('200'))
        .toList();
    expect(numbers, hasLength(5));
    // The full first text run includes a spacer before the visible digits.
    expect(numbers[0].x, closeTo(numbers[1].x, 4));
    expect(numbers[0].x, greaterThan(numbers[2].x + 30));
    expect(numbers[3].x, closeTo(numbers[0].x, .001));
    expect(numbers[4].x, closeTo(numbers[0].x, .001));
  });

  test('Accounting overflow hashes reserve the trailing format spacer', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <numFmts count="2">
    <numFmt numFmtId="170" formatCode="_-* #,##0.00_-"/>
    <numFmt numFmtId="171" formatCode="#,##0.00"/>
  </numFmts>
  <cellXfs count="2">
    <xf numFmtId="170" applyNumberFormat="1"/>
    <xf numFmtId="171" applyNumberFormat="1"/>
  </cellXfs>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Amounts', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1:A2')
      ..setColumnWidth(0, 100);
    sheet.cellA1('A1').value = 123456789012345;
    sheet.cellA1('A2')
      ..styleIndex = 1
      ..value = 123456789012345;
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final pdf = PdfFile.open(OfficePrint.workbook(book, font: font));
    final hashCounts = <double, int>{};
    for (final mark in pdf.displayList(0).ops.whereType<PdfDrawText>()) {
      final count = '#'.allMatches(mark.text).length;
      if (count > 0) {
        hashCounts.update(mark.y, (n) => n + count, ifAbsent: () => count);
      }
    }
    expect(hashCounts, hasLength(2));
    expect(hashCounts.values.first, lessThan(hashCounts.values.last));
  });

  test(
    'native Accounting print reserves the width of a trailing format glyph',
    () {
      final face = SfntFont.parse(
        File(
          '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
        ).readAsBytesSync(),
      );
      final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <numFmts count="2">
    <numFmt numFmtId="170" formatCode="#,##0.00 &quot;€&quot;"/>
    <numFmt numFmtId="171" formatCode="#,##0.00 &quot;€&quot;_-;(#,##0.00 &quot;€&quot;);&quot;-&quot;_)"/>
  </numFmts>
  <cellXfs count="4">
    <xf numFmtId="170"/>
    <xf numFmtId="171"/>
    <xf numFmtId="171" applyAlignment="1"><alignment vertical="center"/></xf>
    <xf applyAlignment="1"><alignment horizontal="right" vertical="center"/></xf>
  </cellXfs>
</styleSheet>''');
      expect(styles.numberFormatTrailingSpacer(1, 1), '-');
      expect(styles.numberFormatTrailingSpacer(-1, 1), isNull);
      expect(styles.numberFormatTrailingSpacer(0, 1), ')');

      final sheet = SmlWorksheet(name: 'Print', sheetId: 1)
        ..pageSetup = SmlPageSetup()
        ..printArea = SmlRange.parse('A1:A5');
      sheet.setColumnWidth(0, 140);
      sheet.cellA1('A1').value = 12345.67;
      sheet.cellA1('A2')
        ..value = 12345.67
        ..styleIndex = 1;
      sheet.cellA1('A3')
        ..value = 12345.67
        ..styleIndex = 2;
      sheet.cellA1('A4')
        ..value = 'Label '
        ..horizontalAlign = SmlHAlign.right
        ..styleIndex = 3;
      sheet.cellA1('A5')
        ..value = 'Label  '
        ..horizontalAlign = SmlHAlign.right
        ..styleIndex = 3;
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      )..formulaLocale = 'de_DE';
      final pdf = PdfFile.open(OfficePrint.workbook(book, font: face));
      final euros = pdf
          .displayList(0)
          .runs
          .where((run) => run.text.contains('€'))
          .toList();
      final dash = FontMetrics(
        font: face,
        fontSizePoints: 11,
      ).characterWidth(0x2d);
      expect(euros.map((run) => run.text.trim()), [
        '12.345,67 €',
        '12.345,67 €',
        '12.345,67 €',
      ]);
      expect(euros.first.x - euros[1].x, closeTo(dash.round(), 0.01));
      expect(euros[2].x, closeTo(euros[1].x, 0.01));

      expect(book.firstSheet.cellA1('A4').value, 'Label ');
      expect(book.firstSheet.cellA1('A5').value, 'Label  ');
      expect(book.firstSheet.cellA1('A4').horizontalAlign, SmlHAlign.right);
      final labels = pdf
          .displayList(0)
          .runs
          .where((run) => run.text.trim() == 'Label')
          .toList();
      final space = FontMetrics(
        font: face,
        fontSizePoints: 11,
      ).characterWidth(0x20).round();
      expect(labels, hasLength(2));
      expect(labels.first.x - labels.last.x, closeTo(space, 0.01));
    },
  );

  test(
    'synthetic Franklin bold adds printed advance without shifting alignment',
    () {
      final face = SfntFont.parse(
        File(
          '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
        ).readAsBytesSync(),
      );
      const family = 'Franklin Gothic Book';
      final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="15"/><name val="$family"/></font>
    <font><b/><sz val="15"/><name val="$family"/></font>
  </fonts>
  <cellXfs count="3">
    <xf fontId="0"/><xf fontId="1" applyFont="1"/>
    <xf fontId="1" applyFont="1" applyAlignment="1">
      <alignment horizontal="center" vertical="center"/>
    </xf>
  </cellXfs>
</styleSheet>""");
      final sheet = SmlWorksheet(name: 'Amounts', sheetId: 1)
        ..pageSetup = SmlPageSetup()
        ..printArea = SmlRange.parse('A1:A4');
      sheet.setColumnWidth(0, 125);
      for (final (row, bold) in [false, true].indexed) {
        sheet.setRowHeight(row, 40);
        sheet.cell(SmlCellRef(0, row))
          ..styleIndex = row
          ..value = 1234
          ..fontSize = 15
          ..fontBold = bold;
      }
      final rich = SharedStringTable.parse(
        '<sst xmlns="${OfficeNamespaces.x}"><si>'
        '<r><rPr><b/><sz val="15"/><rFont val="$family"/></rPr><t>1234</t></r>'
        '<r><t>X</t></r></si></sst>',
      );
      sheet.cellA1('A3')
        ..value = rich[0]
        ..sourceRichString = rich.richAt(0)
        ..fontSize = 15;
      sheet.cellA1('A4')
        ..value = 1234
        ..styleIndex = 2
        ..horizontalAlign = SmlHAlign.center
        ..fontSize = 15
        ..fontBold = true;
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      );
      final pdf = OfficePrint.workbook(
        book,
        fonts: OfficeFontSet(
          primary: face,
          faces: [OfficeFontFace(family: family, font: face)],
        ),
      );
      final positions = <double, List<double>>{};
      final matrices = RegExp(r'1 0 0 -1 ([\d.]+) ([\d.]+) Tm');
      for (final match in matrices.allMatches(_inflated(pdf).join())) {
        final x = double.parse(match[1]!);
        final y = double.parse(match[2]!);
        (positions[y] ??= []).add(x);
      }
      expect(positions.values.map((line) => line.length), [4, 8, 9, 8]);
      final [normal, bold, mixed, centered] = positions.values.toList();
      expect(bold.first, closeTo(normal.first, 0.01));
      expect(normal[1] - normal.first, closeTo(8, 0.01));
      expect(bold[2] - bold.first, closeTo(9, 0.01));
      expect(mixed[2] - mixed.first, closeTo(9, 0.01));
      expect(mixed.last - mixed.first, closeTo(4 * 8, 0.01));
      expect(centered[2] - centered.first, closeTo(9, 0.01));

      final labels = SmlWorksheet(name: 'Labels', sheetId: 1)
        ..pageSetup = SmlPageSetup()
        ..printArea = SmlRange.parse('A1:B1')
        ..setColumnWidth(0, 40)
        ..setColumnWidth(1, 120);
      labels.cellA1('A1')
        ..value = '1234.'
        ..styleIndex = 2
        ..horizontalAlign = SmlHAlign.center
        ..fontSize = 15
        ..fontBold = true;
      final neighbor = labels.cellA1('B1')
        ..value = 'Next'
        ..horizontalAlign = SmlHAlign.center;
      PdfDisplayList printLabels() => PdfFile.open(
        OfficePrint.workbook(
          SheetDeserializer().readBytes(
            SheetSerializer().writeBytes(
              SmlWorkbook(sheets: [labels], styles: styles),
            ),
          ),
          fonts: OfficeFontSet(
            primary: face,
            faces: [OfficeFontFace(family: family, font: face)],
          ),
        ),
      ).displayList(0);
      double firstLabelClipRight(PdfDisplayList page) {
        final clips = page.ops.whereType<PdfClipPath>().toList()
          ..sort((a, b) => a.points.first.x.compareTo(b.points.first.x));
        return clips.first.points[1].x;
      }

      final freePage = printLabels();
      expect(
        freePage.ops.whereType<PdfDrawText>().any((glyph) => glyph.text == '.'),
        isTrue,
      );
      neighbor.horizontalAlign = SmlHAlign.left;
      final blockedPage = printLabels();
      expect(
        firstLabelClipRight(freePage),
        greaterThan(firstLabelClipRight(blockedPage)),
        reason: [freePage, blockedPage]
            .map(
              (page) => page.ops
                  .whereType<PdfClipPath>()
                  .map((path) => path.points.map((point) => point.x).toList())
                  .toList(),
            )
            .toList()
            .toString(),
      );
    },
  );

  test('native numeric print inset grows with larger fonts', () {
    final sheet = SmlWorksheet(name: 'Amounts', sheetId: 1)
      ..pageSetup = SmlPageSetup(scale: 85)
      ..printArea = SmlRange.parse('A1:A3');
    sheet.setColumnWidth(0, 100);
    for (final (index, size) in [10.0, 15.0, 18.0].indexed) {
      sheet.setRowHeight(index, 40);
      sheet.cell(SmlCellRef(0, index))
        ..value = index + 1
        ..fontSize = size;
    }
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    final bytes = OfficePrint.workbook(book);
    final text = PdfFile.open(bytes).displayList(0).runs;
    double x(String digit) => text.singleWhere((run) => run.text == digit).x;
    expect(x('1') - x('2'), closeTo(1.7, 0.02));
    expect(x('1') - x('3'), closeTo(4.25, 0.02));
  });

  test('native unwrapped print labels use the worksheet text inset', () {
    final sheet = SmlWorksheet(name: 'Labels', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1')
      ..setColumnWidth(0, 140);
    sheet.cellA1('A1').value = 'Heading';
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    final unicodeFont = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    for (final (label, face) in [
      ('Heading', null),
      ('Δ Value − Loss', unicodeFont),
    ]) {
      book.firstSheet.cellA1('A1').value = label;
      final bytes = OfficePrint.workbook(
        book,
        font: face,
        options: const PdfSheetPrintOptions(
          useWorksheetPageSetup: true,
          paperOverride: (width: 200, height: 300),
          marginOverride: 10,
        ),
      );
      final text = PdfFile.open(bytes).displayList(0).runs;
      expect(text.first.x, closeTo(12, 0.02));
      expect(text.map((run) => run.text).join(), label);
    }
  });

  test('native worksheet underlines follow wrapped and unwrapped labels', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2"><font/><font><u/><sz val="11"/><name val="Arial"/></font></fonts>
  <cellXfs count="2"><xf fontId="0"/><xf fontId="1"/></cellXfs>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Labels', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1')
      ..setColumnWidth(0, 160)
      ..setRowHeight(0, 64);
    for (final (label, lines) in [('Heading', 1), ('Heading\nContinued', 2)]) {
      sheet.cellA1('A1')
        ..value = label
        ..styleIndex = 1
        ..wrapText = lines > 1;
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      );
      final bytes = OfficePrint.workbook(book);
      final strokes = RegExp(r' m\s+[-.\d]+ [-.\d]+ l\s+S');
      expect(strokes.allMatches(_inflated(bytes).join()), hasLength(lines));
    }
  });

  test('XLSX PDF uses the size and underline of each rich text run', () {
    final sheet = SmlWorksheet(name: 'Labels', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1');
    sheet.setColumnWidth(0, 200);
    final rich = SharedStringTable.parse(
      '<sst xmlns="${OfficeNamespaces.x}"><si>'
      '<r><t>Ref: </t></r>'
      '<r><rPr><sz val="8"/><b/><u/></rPr><t>9</t></r>'
      '</si></sst>',
    );
    sheet.cellA1('A1')
      ..value = rich[0]
      ..sourceRichString = rich.richAt(0)
      ..fontSize = 12;

    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    final bytes = OfficePrint.workbook(book, font: font);
    final text = PdfFile.open(bytes).displayList(0).runs;
    final prefix = text.firstWhere((run) => run.text.contains('R'));
    final amount = text.firstWhere((run) => run.text.contains('9'));
    final advance = amount.x - prefix.x;
    expect(advance, isPositive);
    expect(advance, closeTo(advance.round(), 0.01));
    expect(amount.height, lessThan(prefix.height));
    expect(
      _inflated(bytes).join(),
      matches(RegExp(r' m\s+[-.\d]+ [-.\d]+ l\s+S')),
    );
  });

  test('XLSX PDF resolves themed, tinted and indexed rich text colors', () {
    final styles = SmlStyleSheet.parse(
      '<styleSheet xmlns="${OfficeNamespaces.x}">'
      '<colors><indexedColors><rgbColor rgb="FF112233"/></indexedColors></colors>'
      '</styleSheet>',
      themeColors: ['000000', 'FFFFFF', '111111', 'EEEEEE', '204060'],
    );
    final rich = SharedStringTable.parse(
      '<sst xmlns="${OfficeNamespaces.x}"><si>'
      '<r><rPr><color theme="4"/></rPr><t>A</t></r>'
      '<r><rPr><color theme="4" tint="-0.5"/></rPr><t>B</t></r>'
      '<r><rPr><color indexed="0"/></rPr><t>C</t></r>'
      '<r><rPr><color rgb="FFFF0000"/></rPr><t>D</t></r>'
      '</si></sst>',
    );
    final sheet = SmlWorksheet(name: 'Colors', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1');
    sheet.cellA1('A1')
      ..value = rich[0]
      ..sourceRichString = rich.richAt(0);
    final book = SmlWorkbook(sheets: [sheet], styles: styles);
    final pdf = PdfFile.open(OfficePrint.workbook(book, font: font));
    final colors = {
      for (final mark in pdf.displayList(0).ops.whereType<PdfDrawText>())
        mark.text: mark.color,
    };
    expect(colors, {
      'A': 0xFF204060,
      'B': 0xFF102030,
      'C': 0xFF112233,
      'D': 0xFFFF0000,
    });
  });

  test('only the unstyled rich run inherits the cell underline', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2"><font/><font><u/><sz val="11"/><name val="Arial"/></font></fonts>
  <cellXfs count="2"><xf fontId="0"/><xf fontId="1"/></cellXfs>
</styleSheet>''');
    final rich = SharedStringTable.parse(
      '<sst xmlns="${OfficeNamespaces.x}"><si>'
      '<r><t>Heading</t></r>'
      '<r><rPr><rFont val="Arial"/><sz val="11"/></rPr><t>\nDetail</t></r>'
      '</si></sst>',
    );
    final sheet = SmlWorksheet(name: 'Labels', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1')
      ..setColumnWidth(0, 160)
      ..setRowHeight(0, 64);
    sheet.cellA1('A1')
      ..value = rich[0]
      ..sourceRichString = rich.richAt(0)
      ..styleIndex = 1
      ..wrapText = true;
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final pdf = PdfFile.open(OfficePrint.workbook(book, font: font));
    final marks = pdf.displayList(0).ops;
    final line = marks.whereType<PdfStrokePath>().single;
    final heading = marks.whereType<PdfDrawText>().firstWhere(
      (mark) => mark.text.startsWith('H'),
    );
    final detail = marks.whereType<PdfDrawText>().firstWhere(
      (mark) => mark.text.startsWith('D'),
    );
    expect(line.points.first.y, inExclusiveRange(heading.y, detail.y));
  });

  test('XLSX PDF extracts a single-line mixed-weight label as one string', () {
    final sheet = SmlWorksheet(name: 'Labels', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1')
      ..setColumnWidth(0, 200);
    final rich = SharedStringTable.parse(
      '<sst xmlns="${OfficeNamespaces.x}"><si>'
      '<r><t xml:space="preserve">Adjustment (</t></r>'
      '<r><rPr><b/></rPr><t>25%</t></r>'
      '<r><t>)</t></r>'
      '</si></sst>',
    );
    sheet.cellA1('A1')
      ..value = rich[0]
      ..sourceRichString = rich.richAt(0);
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    final page = PdfFile.open(
      OfficePrint.workbook(book, font: font),
    ).displayList(0);
    expect(page.runs.map((run) => run.text), ['Adjustment (25%)']);
    expect(
      page.ops.whereType<PdfDrawText>().map((op) => op.text),
      contains('%'),
    );
  });

  test('a split XLSX rich label keeps visible text on its own PDF page', () {
    final sheet = SmlWorksheet(name: 'Labels', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1:B1')
      ..setColumnWidth(0, 100)
      ..setColumnWidth(1, 100)
      ..mergeAndCenter(SmlRange.parse('A1:B1'));
    final rich = SharedStringTable.parse(
      '<sst xmlns="${OfficeNamespaces.x}"><si>'
      '<r><t xml:space="preserve">Left </t></r>'
      '<r><rPr><b/></rPr><t>MIXED</t></r>'
      '<r><t xml:space="preserve"> 12345678 TAIL</t></r>'
      '</si></sst>',
    );
    sheet.cellA1('A1')
      ..horizontalAlign = SmlHAlign.left
      ..value = rich[0]
      ..sourceRichString = rich.richAt(0);
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        book,
        font: font,
        options: const PdfSheetPrintOptions(
          useWorksheetPageSetup: true,
          paperOverride: (width: 108, height: 200),
          marginOverride: 10,
        ),
      ),
    );
    expect(pdf.pageCount, 2);
    String textOnPage(int page) =>
        pdf.displayList(page).runs.map((run) => run.text).join();
    expect(pdf.displayList(0).runs.map((run) => run.text), contains('MIXED'));
    expect(textOnPage(0), isNot(contains('TAIL')));
    expect(textOnPage(1), contains('TAIL'));
    expect(textOnPage(1), isNot(contains('MIXED')));
  });

  test('wrapped XLSX PDF text retains and measures each rich run', () {
    final sheet = SmlWorksheet(name: 'Labels', sheetId: 1)
      ..pageSetup = SmlPageSetup()
      ..printArea = SmlRange.parse('A1');
    sheet.setColumnWidth(0, 86);
    sheet.setRowHeight(0, 120);
    final rich = SharedStringTable.parse(
      '<sst xmlns="${OfficeNamespaces.x}"><si>'
      '<r><t>Ref:\n</t></r>'
      '<r><rPr><sz val="16"/><u/></rPr><t>Wide Wide Wide</t></r>'
      '</si></sst>',
    );
    sheet.cellA1('A1')
      ..value = rich[0]
      ..sourceRichString = rich.richAt(0)
      ..fontSize = 8
      ..wrapText = true;
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );
    final bytes = OfficePrint.workbook(book, font: font);
    final text = PdfFile.open(bytes).displayList(0).runs;
    final prefix = text.firstWhere((run) => run.text == 'R');
    final wide = text.where((run) => run.text.startsWith('W')).toList();
    expect(wide, hasLength(3));
    expect(wide.map((run) => run.y).toSet(), hasLength(3));
    expect(wide.first.height, greaterThan(prefix.height * 1.5));
    expect(
      RegExp(r' m\s+[-.\d]+ [-.\d]+ l\s+S').allMatches(_inflated(bytes).join()),
      hasLength(3),
    );
  });

  test('native PDF centers wrapped text in a short worksheet row', () {
    final face = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <cellXfs count="2">
    <xf/>
    <xf applyAlignment="1"><alignment vertical="center" wrapText="1"/></xf>
  </cellXfs>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Text', sheetId: 1)
      ..pageSetup = SmlPageSetup(scale: 85)
      ..printArea = SmlRange.parse('A1:B1');
    sheet.setColumnWidth(0, 145);
    sheet.setColumnWidth(1, 145);
    sheet.setRowHeight(0, 25 * 4 / 3);
    sheet.cellA1('A1')
      ..styleIndex = 1
      ..value = 'Top\nBottom'
      ..fontSize = 11
      ..wrapText = true;
    sheet.cellA1('B1')
      ..styleIndex = 1
      ..value = 'Center'
      ..fontSize = 11
      ..wrapText = true;
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(
        SmlWorkbook(sheets: [sheet], styles: styles),
      ),
    );
    final text = PdfFile.open(
      OfficePrint.workbook(book, font: face),
    ).displayList(0).runs;
    final top = text.firstWhere((run) => run.text.startsWith('T')).y;
    final bottom = text.firstWhere((run) => run.text.startsWith('B')).y;
    final center = text.firstWhere((run) => run.text.startsWith('C')).y;
    expect(bottom - top, closeTo(14 * 0.85, 0.01));
    expect((top + bottom) / 2, closeTo(center, 0.01));
  });

  test(
    'centered XLSX print gives wrapped superscripts room above the line',
    () {
      final face = SfntFont.parse(
        File(
          '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
        ).readAsBytesSync(),
      );
      final styles = SmlStyleSheet.parse("""
<styleSheet xmlns="${OfficeNamespaces.x}">
  <cellXfs count="2">
    <xf/>
    <xf applyAlignment="1"><alignment vertical="center" wrapText="1"/></xf>
  </cellXfs>
</styleSheet>""");
      final sheet = SmlWorksheet(name: 'Scripts', sheetId: 1)
        ..pageSetup = SmlPageSetup(scale: 80)
        ..printArea = SmlRange.parse('A1:B1');
      sheet.setColumnWidth(0, 160);
      sheet.setColumnWidth(1, 160);
      sheet.setRowHeight(0, 80);
      final rich = SharedStringTable.parse(
        '<sst xmlns="${OfficeNamespaces.x}"><si>'
        '<r><t>Top\nBottom</t></r>'
        '<r><rPr><vertAlign val="superscript"/></rPr><t>*</t></r>'
        '</si></sst>',
      );
      sheet.cellA1('A1')
        ..styleIndex = 1
        ..value = rich[0]
        ..fontSize = 11
        ..sourceRichString = rich.richAt(0)
        ..wrapText = true;
      sheet.cellA1('B1')
        ..styleIndex = 1
        ..value = 'Center'
        ..fontSize = 11
        ..wrapText = true;
      final book = SheetDeserializer().readBytes(
        SheetSerializer().writeBytes(
          SmlWorkbook(sheets: [sheet], styles: styles),
        ),
      );
      final bytes = OfficePrint.workbook(book, font: face);
      final text = PdfFile.open(bytes).displayList(0).runs;
      final top = text.firstWhere((run) => run.text.startsWith('T')).y;
      final bottom = text.firstWhere((run) => run.text.startsWith('B')).y;
      final center = text.firstWhere((run) => run.text.startsWith('C')).y;
      expect(bottom - top, closeTo(16 * 0.8, 0.01));
      expect((top + bottom) / 2, closeTo(center, 0.01));
    },
  );

  test('fixed scaled Arial print rows reserve a terminal blank line', () {
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="1"><font><sz val="10"/><name val="Arial"/></font></fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="1">
    <xf fontId="0" xfId="0" applyAlignment="1">
      <alignment vertical="bottom" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Notes', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9, scale: 70)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(13)
      ..printArea = SmlRange.parse('A1:A2')
      ..setColumnWidth(0, 360)
      ..importRowHeight(
        0,
        SmlWorksheet.rowHeightFromExcel(409.25),
        automatic: false,
      );
    sheet.row(0).nativeBaselineDescentPx = .15;
    final cell = sheet.cellA1('A1')
      ..fontSize = 10
      ..wrapText = true;
    sheet.cellA1('A2').value = 'Following row';
    final workbook = SmlWorkbook(sheets: [sheet], styles: styles);
    final text = [...List.filled(31, 'Note'), 'Last line'].join('\n');

    (double, double) baselines(String value) {
      cell.value = value;
      final marks = PdfFile.open(
        OfficePrint.workbook(workbook),
      ).displayList(0).ops.whereType<PdfDrawText>();
      return (
        marks.firstWhere((mark) => mark.text.startsWith('L')).y,
        marks.firstWhere((mark) => mark.text.startsWith('F')).y,
      );
    }

    final (last, following) = baselines(text);
    final (lastWithBlank, followingWithBlank) = baselines('$text\n');
    expect(last - lastWithBlank, closeTo(13 * .7, .001));
    expect(followingWithBlank, closeTo(following, .001));
  });

  test('scaled Arial prose adds leading only to the raised text line', () {
    final font = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="10"/><name val="Arial"/></font>
    <font><sz val="16"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0" xfId="0"/>
    <xf fontId="1" xfId="0" applyAlignment="1">
      <alignment horizontal="justify" vertical="top" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    final sheet = SmlWorksheet(name: 'Prose', sheetId: 1)
      ..pageSetup = SmlPageSetup(paperSize: 9, scale: 70)
      ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(13)
      ..setColumnWidth(0, 420)
      ..importRowHeight(
        0,
        SmlWorksheet.rowHeightFromExcel(80.75),
        automatic: true,
      );
    final rich = SharedStringTable.parse(
      '<sst xmlns="${OfficeNamespaces.x}"><si>'
      '<r><t>A\nB</t></r>'
      '<r><rPr><vertAlign val="superscript"/></rPr><t>*</t></r>'
      '<r><t>\nC</t></r>'
      '</si></sst>',
    );
    sheet.cellA1('A1')
      ..styleIndex = 1
      ..fontSize = 16
      ..value = rich[0]
      ..sourceRichString = rich.richAt(0)
      ..wrapText = true;
    sheet.rows[0]!.nativeBaselineDescentPx = .2;
    final pdf = PdfFile.open(
      OfficePrint.workbook(
        SmlWorkbook(sheets: [sheet], styles: styles),
        fonts: OfficeFontSet(
          faces: [OfficeFontFace(font: font, family: 'Arial')],
        ),
      ),
    );
    final glyphs = {
      for (final mark in pdf.displayList(0).ops.whereType<PdfDrawText>())
        mark.text: mark,
    };
    expect(glyphs['B']!.y - glyphs['A']!.y, closeTo(23 * .7, .001));
    expect(glyphs['C']!.y - glyphs['B']!.y, closeTo(19 * .7, .001));
    final raised = glyphs['*']!;
    final normal = glyphs['B']!;
    expect(
      normal.y + normal.size - raised.y - raised.size,
      closeTo(8 * .7, .001),
    );
    expect(glyphs['*']!.size, closeTo(11 * .7, .001));
  });

  test('scaled Arial prose repaginates automatic rows on fractional grids', () {
    final font = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final styles = SmlStyleSheet.parse('''
<styleSheet xmlns="${OfficeNamespaces.x}">
  <fonts count="2">
    <font><sz val="10"/><name val="Arial"/></font>
    <font><sz val="16"/><name val="Arial"/></font>
  </fonts>
  <cellStyleXfs count="1"><xf fontId="0"/></cellStyleXfs>
  <cellXfs count="2">
    <xf fontId="0" xfId="0"/>
    <xf fontId="1" xfId="0" applyAlignment="1">
      <alignment horizontal="justify" vertical="top" wrapText="1"/>
    </xf>
  </cellXfs>
  <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>''');
    for (final defaultHeight in [12.8, 13.2]) {
      final sheet = SmlWorksheet(name: 'Prose', sheetId: 1)
        ..pageSetup = SmlPageSetup(paperSize: 9, scale: 70)
        ..importedDefaultRowHeightPx = SmlWorksheet.rowHeightFromExcel(
          defaultHeight,
        )
        ..setColumnWidth(0, 1008);

      for (final (row, label, height, automatic) in [
        (0, 'A\nB', 102.0, true),
        (1, 'C\nG', 40.8, true),
        (2, 'D', 40.95, false),
        (3, List.filled(49, 'E').join(' '), 61.2, true),
        (4, 'F', 21.0, true),
      ]) {
        sheet.row(row).nativeBaselineDescentPx = .25;
        sheet.importRowHeight(
          row,
          SmlWorksheet.rowHeightFromExcel(height),
          automatic: automatic,
        );
        sheet.cell(SmlCellRef(0, row))
          ..styleIndex = 1
          ..fontSize = 16
          ..wrapText = true
          ..fillRgb = 'D0D0D0'
          ..value = label;
      }
      final pdf = PdfFile.open(
        OfficePrint.workbook(
          SmlWorkbook(sheets: [sheet], styles: styles),
          fonts: OfficeFontSet(
            faces: [OfficeFontFace(font: font, family: 'Arial')],
          ),
        ),
      );
      final rowFills = pdf
          .displayList(0)
          .ops
          .whereType<PdfFillPath>()
          .where((fill) => fill.color == 0xffd0d0d0)
          .toList();
      expect(rowFills, hasLength(5));
      // The penultimate row reserves two lines even though its text paints as one.
      for (final (row, height) in const [42, 42, 41, 42].indexed) {
        final current = rowFills[row].points.first.y;
        final next = rowFills[row + 1].points.first.y;
        expect((next - current).abs(), closeTo(height * .7, .001));
      }
    }
  });

  test('XLSX rich text prints smaller raised and lowered scripts', () {
    final sheet = SmlWorksheet(name: 'Scripts', sheetId: 1)
      ..pageSetup = SmlPageSetup(scale: 80)
      ..printArea = SmlRange.parse('A1:A1');
    sheet.setColumnWidth(0, 160);
    sheet.setRowHeight(0, 64);
    final rich = SharedStringTable.parse(
      '<sst xmlns="${OfficeNamespaces.x}"><si>'
      '<r><t>A</t></r>'
      '<r><rPr><vertAlign val="superscript"/></rPr><t>B</t></r>'
      '<r><rPr><vertAlign val="subscript"/></rPr><t>C</t></r>'
      '</si></sst>',
    );
    sheet.cellA1('A1')
      ..value = rich[0]
      ..sourceRichString = rich.richAt(0)
      ..fontSize = 11;
    final book = SheetDeserializer().readBytes(
      SheetSerializer().writeBytes(SmlWorkbook(sheets: [sheet])),
    );

    for (final wrap in [false, true]) {
      book.firstSheet.cellA1('A1').wrapText = wrap;
      final bytes = OfficePrint.workbook(book, font: font);
      final positions = {
        for (final run in PdfFile.open(bytes).displayList(0).runs)
          run.text: run,
      };
      final normal = positions['A']!;
      final raised = positions['B']!;
      final lowered = positions['C']!;
      expect(raised.x, greaterThan(normal.x));
      expect(lowered.x, greaterThan(raised.x));
      expect(raised.height / normal.height, closeTo(7 / 11, 0.01));
      expect(lowered.height, closeTo(raised.height, 0.01));
      expect(lowered.y - raised.y, closeTo(5.6, 0.02));
    }
  });

  test('PPT PDF strokes shapes and emits URI link annots', () {
    final PmlPresentation deck = PmlPresentation(
      slides: <PmlSlide>[
        PmlSlide(
          id: 1,
          shapes: <PmlShape>[
            PmlShape(
              id: 2,
              name: 'LinkBox',
              transform: const PmlTransform(
                x: 914400,
                y: 914400,
                cx: 2000000,
                cy: 800000,
              ),
              fillColor: '4472C4',
              strokeColor: 'C00000',
              strokeWidth: 1.5,
              hyperlinkUrl: 'https://example.com/docs',
              text: 'Docs',
            ),
          ],
        ),
      ],
    );
    final Uint8List pdf = OfficePdfExport.presentation(
      deck,
      font: font,
      title: 'Links',
    );
    expect(_ascii(pdf), contains('/URI'));
    expect(_ascii(pdf), contains('https://example.com/docs'));
  });

  test('chart serializers honor ChartDisplay.rtl', () {
    final OfficeVisual visual = OfficeVisual(
      kind: OfficeVisualKind.chartBar,
      title: 'RTL',
      points: OfficeVisual.sampleSeries(),
      chart: ChartDisplay(rtl: true),
    );
    final PmlPresentation deck = PmlPresentation(
      slides: <PmlSlide>[
        PmlSlide(
          id: 1,
          shapes: <PmlShape>[
            PmlShape(
              id: 2,
              name: 'Chart',
              transform: const PmlTransform(cx: 3000000, cy: 2000000),
              visual: visual,
            ),
          ],
        ),
      ],
    );
    final OpcPackage package = SlideSerializer().write(deck);
    final PackagePart? chart = package.getPart('/ppt/charts/slide1_chart1.xml');
    expect(chart, isNotNull);
    expect(chart!.readText(), contains('rtl="1"'));
  });
}

SfntFont? _tryFont() {
  for (final String path in <String>[
    '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
    r'C:\Windows\Fonts\calibri.ttf',
    r'C:\Windows\Fonts\arial.ttf',
    '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
  ]) {
    final SfntFont? font = _tryPath(path);
    if (font != null) {
      return font;
    }
  }
  return null;
}

SfntFont? _tryNoto() {
  for (final String path in <String>[
    '/usr/share/fonts/truetype/noto/NotoNaskhArabic-Regular.ttf',
    r'C:\Windows\Fonts\NotoNaskhArabic-Regular.ttf',
  ]) {
    final SfntFont? font = _tryPath(path);
    if (font != null) {
      return font;
    }
  }
  return null;
}

SfntFont? _tryPath(String path) {
  if (!File(path).existsSync()) {
    return null;
  }
  return SfntFont.parse(File(path).readAsBytesSync());
}

String _header(Uint8List pdf) => String.fromCharCodes(pdf.take(8));

String _ascii(Uint8List pdf) => String.fromCharCodes(pdf);

int _pageCount(Uint8List pdf) {
  final Match? match = RegExp(r'/Count (\d+)').firstMatch(_ascii(pdf));
  expect(match, isNotNull);
  return int.parse(match!.group(1)!);
}

List<String> _inflated(Uint8List pdf) {
  final List<String> out = <String>[];
  final List<int> mark = 'stream\n'.codeUnits;
  var i = 0;
  while (i < pdf.length - mark.length) {
    var hit = true;
    for (int k = 0; k < mark.length; k++) {
      if (pdf[i + k] != mark[k]) {
        hit = false;
        break;
      }
    }
    if (!hit) {
      i++;
      continue;
    }
    final int start = i + mark.length;
    final int end = _indexOf(pdf, 'endstream', start);
    if (end < 0) {
      break;
    }
    var payload = Uint8List.sublistView(pdf, start, end);
    if (payload.isNotEmpty && payload.last == 0x0A) {
      payload = Uint8List.sublistView(payload, 0, payload.length - 1);
    }
    if (payload.length >= 2 && payload[0] == 0x78) {
      try {
        out.add(String.fromCharCodes(PdfFlate.decompress(payload)));
      } catch (_) {}
    }
    i = end + 9;
  }
  return out;
}

int _indexOf(Uint8List data, String token, int from) {
  final List<int> needle = token.codeUnits;
  for (int i = from; i <= data.length - needle.length; i++) {
    var ok = true;
    for (int k = 0; k < needle.length; k++) {
      if (data[i + k] != needle[k]) {
        ok = false;
        break;
      }
    }
    if (ok) {
      return i;
    }
  }
  return -1;
}

List<double> _autofitBaselines(PmlShape shape, SfntFont font) {
  final String content = _inflated(
    OfficePdfExport.presentation(
      PmlPresentation(
        slides: [
          PmlSlide(id: 256, shapes: [shape]),
        ],
      ),
      font: font,
    ),
  ).join();
  return RegExp(r'1 0 0 -1 [-0-9.]+ ([-0-9.]+) Tm')
      .allMatches(content)
      .map((match) => double.parse(match.group(1)!))
      .toSet()
      .toList()
    ..sort();
}

Uint8List _placeableWmfFixture({int escape = 37, int payloadLength = 2}) {
  final records = <List<int>>[
    [0x020b, -10, -20], // Window origin at the placeable bounds.
    [0x0107, 3], // Bitmap stretch mode.
    [0x012e, 25], // Text alignment.
    [0x0626, escape, payloadLength, 0x254d],
    [0x0104, 11], // R2_NOP.
    [0x041b, 80, 60, -10, -20],
    [0x0104, 13], // R2_COPYPEN.
    [0x02fc, 0, 0, 255, 0], // Solid blue brush.
    [0x012d, 0],
    [0x041b, 50, 50, 0, -10],
    [0],
  ];
  final recordsWords = records.fold<int>(
    0,
    (n, record) => n + 2 + record.length,
  );
  final words = <int>[0xcdd7, 0x9ac6, 0, -20, -10, 80, 90, 1440, 0, 0];
  words.add(words.fold(0, (checksum, word) => checksum ^ (word & 0xffff)));
  words.addAll([1, 9, 0x300, 9 + recordsWords, 0, 1, 7, 0, 0]);
  for (final record in records) {
    words.addAll([record.length + 2, 0, ...record]);
  }
  final data = ByteData(words.length * 2);
  for (var i = 0; i < words.length; i++) {
    data.setUint16(i * 2, words[i], Endian.little);
  }
  return data.buffer.asUint8List();
}
