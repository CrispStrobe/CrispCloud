import 'dart:convert';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

const _sheetUri = '/xl/worksheets/sheet1.xml';
const _drawingUri = '/xl/drawings/drawing1.xml';
const _imageUri = '/xl/media/image1.png';
const _groupImageUri = '/xl/media/sheet1_image1.png';

String _anchor(int id) =>
    '''
<xdr:twoCellAnchor editAs="oneCell">
  <xdr:from><xdr:col>1</xdr:col><xdr:colOff>400</xdr:colOff>
    <xdr:row>0</xdr:row><xdr:rowOff>755</xdr:rowOff></xdr:from>
  <xdr:to><xdr:col>4</xdr:col><xdr:colOff>440</xdr:colOff>
    <xdr:row>4</xdr:row><xdr:rowOff>149956</xdr:rowOff></xdr:to>
  <xdr:pic>
    <xdr:nvPicPr>
      <xdr:cNvPr id="$id" name="Picture">
        <a:extLst><a:ext uri="{FF2B5EF4-FFF2-40B4-BE49-F238E27FC236}">
          <a16:creationId xmlns:a16="http://schemas.microsoft.com/office/drawing/2014/main"
            id="{00000000-0008-0000-0000-00000${id}000000}"/>
        </a:ext></a:extLst>
      </xdr:cNvPr>
      <xdr:cNvPicPr><a:picLocks noChangeAspect="1"/></xdr:cNvPicPr>
    </xdr:nvPicPr>
    <xdr:blipFill><a:blip r:embed="rIdImage"/><a:stretch><a:fillRect/></a:stretch></xdr:blipFill>
    <xdr:spPr>
      <a:xfrm><a:off x="9772649" y="755"/><a:ext cx="1372041" cy="673076"/></a:xfrm>
      <a:prstGeom prst="rect"><a:avLst/></a:prstGeom>
    </xdr:spPr>
  </xdr:pic>
  <xdr:clientData/>
</xdr:twoCellAnchor>''';

const _opaqueAnchor = '''
<xdr:twoCellAnchor editAs="oneCell">
  <xdr:from><xdr:col>1</xdr:col><xdr:colOff>0</xdr:colOff>
    <xdr:row>0</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:from>
  <xdr:to><xdr:col>1</xdr:col><xdr:colOff>15000</xdr:colOff>
    <xdr:row>0</xdr:row><xdr:rowOff>15000</xdr:rowOff></xdr:to>
  <xdr:sp>
    <xdr:nvSpPr><xdr:cNvPr id="1025" name="Shape" hidden="1"/><xdr:cNvSpPr/></xdr:nvSpPr>
    <xdr:spPr><a:prstGeom prst="rect"><a:avLst/></a:prstGeom><a:noFill/></xdr:spPr>
  </xdr:sp>
  <xdr:clientData/>
</xdr:twoCellAnchor>''';

const _groupAnchor = '''
<xdr:oneCellAnchor>
  <xdr:from><xdr:col>0</xdr:col><xdr:colOff>0</xdr:colOff>
    <xdr:row>0</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:from>
  <xdr:ext cx="38100" cy="38100"/>
  <xdr:grpSp>
    <xdr:nvGrpSpPr><xdr:cNvPr id="2" name="Group"/><xdr:cNvGrpSpPr/></xdr:nvGrpSpPr>
    <xdr:grpSpPr><a:xfrm>
      <a:off x="0" y="0"/><a:ext cx="38100" cy="38100"/>
      <a:chOff x="0" y="0"/><a:chExt cx="38100" cy="38100"/>
    </a:xfrm></xdr:grpSpPr>
    <xdr:pic>
      <xdr:nvPicPr><xdr:cNvPr id="3" name="Grouped picture"/><xdr:cNvPicPr/></xdr:nvPicPr>
      <xdr:blipFill><a:blip r:embed="rIdGroupImage"/><a:stretch><a:fillRect/></a:stretch></xdr:blipFill>
      <xdr:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="19050" cy="19050"/></a:xfrm>
        <a:prstGeom prst="rect"><a:avLst/></a:prstGeom></xdr:spPr>
    </xdr:pic>
  </xdr:grpSp>
  <xdr:clientData/>
</xdr:oneCellAnchor>''';

OpcPackage _picturePackage({
  bool twoPictures = false,
  bool sharedDrawing = false,
  bool opaqueAnchor = false,
  bool groupAnchor = false,
  bool directPicture = true,
}) {
  final package = sharedDrawing
      ? SheetSerializer().write(
          SmlWorkbook(
            sheets: [
              SmlWorksheet(name: 'Sheet1', sheetId: 1),
              SmlWorksheet(name: 'Sheet2', sheetId: 2),
            ],
          ),
        )
      : OpcPackage.create(OpcPackageKind.sheet);
  package.getPart(_sheetUri)!.writeText('''
<worksheet xmlns="${OfficeNamespaces.x}" xmlns:r="${OfficeNamespaces.r}">
  <sheetData>
    <row r="1"><c r="A1"><v>5</v></c></row>
  </sheetData>
  <drawing r:id="rIdDrawing"/>
</worksheet>''');
  package
      .relationshipsFor(_sheetUri)
      .add(
        type: RelationshipTypes.drawing,
        target: '../drawings/drawing1.xml',
        id: 'rIdDrawing',
      );
  if (sharedDrawing) {
    const otherSheetUri = '/xl/worksheets/sheet2.xml';
    package
        .getPart(otherSheetUri)!
        .writeText(package.getPart(_sheetUri)!.readText());
    package
        .relationshipsFor(otherSheetUri)
        .add(
          type: RelationshipTypes.drawing,
          target: '../drawings/drawing1.xml',
          id: 'rIdDrawing',
        );
  }
  package.createPart(
    _drawingUri,
    OfficeContentTypes.spreadsheetDrawing,
    utf8.encode('''
<xdr:wsDr xmlns:xdr="${OfficeNamespaces.xdr}" xmlns:a="${OfficeNamespaces.a}"
  xmlns:r="${OfficeNamespaces.r}">
  ${opaqueAnchor ? _opaqueAnchor : ''}
  ${groupAnchor ? _groupAnchor : ''}
  ${directPicture ? _anchor(groupAnchor ? 4 : 3) : ''}
  ${twoPictures ? _anchor(4) : ''}
</xdr:wsDr>'''),
  );
  package
      .relationshipsFor(_drawingUri)
      .add(
        type: RelationshipTypes.image,
        target: '../media/image1.png',
        id: 'rIdImage',
      );
  package.createPart(
    _imageUri,
    'image/png',
    PngBytes.rgb(width: 2, height: 2, plot: (x, y, color) => color[0] = 128),
  );
  if (groupAnchor) {
    package
        .relationshipsFor(_drawingUri)
        .add(
          type: RelationshipTypes.image,
          target: '../media/sheet1_image1.png',
          id: 'rIdGroupImage',
        );
    package.createPart(
      _groupImageUri,
      'image/png',
      PngBytes.rgb(width: 2, height: 2, plot: (x, y, color) => color[2] = 128),
    );
  }
  return package;
}

SmlWorkbook _saveAndRead(SmlWorkbook book) =>
    SheetDeserializer().readBytes(SheetSerializer().writeBytes(book));

void main() {
  test('a group alone stays opaque and survives workbook save', () async {
    final package = _picturePackage(groupAnchor: true, directPicture: false);
    final originalDrawing = package.getPart(_drawingUri)!.readBytes();
    final originalImage = package.getPart(_groupImageUri)!.readBytes();
    final book = await OfficeIsolateOpen.workbook(package.save());
    expect(book.firstSheet.drawings, isEmpty);
    book.firstSheet.cellA1('A1').value = 42;

    final reopened = SheetDeserializer().readBytes(
      await OfficeIsolateSave.workbook(book),
    );
    expect(reopened.firstSheet.drawings, isEmpty);
    expect(
      reopened.package!.getPart(_drawingUri)!.readBytes(),
      originalDrawing,
    );
    expect(
      reopened.package!.getPart(_groupImageUri)!.readBytes(),
      originalImage,
    );
  });

  test('editing and deleting a picture beside a group retain the group', () {
    final package = _picturePackage(groupAnchor: true);
    final originalDrawing = package.getPart(_drawingUri)!.readBytes();
    final originalImage = package.getPart(_groupImageUri)!.readBytes();
    final siblingImage = package.getPart(_imageUri)!.readBytes();
    final book = SheetDeserializer().read(package);
    expect(book.firstSheet.drawings.single.visual.title, 'Picture');
    final unchanged = _saveAndRead(book);
    expect(
      unchanged.package!.getPart(_drawingUri)!.readBytes(),
      originalDrawing,
    );

    unchanged.firstSheet.drawings.single.visual.width = 215;
    final changed = _saveAndRead(unchanged);
    expect(changed.firstSheet.drawings.single.visual.width, 215);
    expect(changed.firstSheet.drawings.single.visual.imageBytes, siblingImage);
    final changedMarkup = changed.package!.getPart(_drawingUri)!.readText();
    expect(changedMarkup, contains(_groupAnchor));
    expect(changedMarkup, contains('<xdr:cNvPr id="4" name="Picture"'));
    expect(
      changed.package!.getPart(_groupImageUri)!.readBytes(),
      originalImage,
    );
    final rel = changed.package!
        .relationshipsFor(_drawingUri)
        .byId('rIdGroupImage')!;
    expect(
      changed.package!.relationshipsFor(_drawingUri).resolve(rel),
      _groupImageUri,
    );

    changed.firstSheet.drawings.clear();
    final deleted = _saveAndRead(changed);
    expect(deleted.firstSheet.drawings, isEmpty);
    expect(
      deleted.package!.getPart(_drawingUri)!.readText(),
      contains(_groupAnchor),
    );
    expect(
      deleted.package!.getPart(_groupImageUri)!.readBytes(),
      originalImage,
    );
    expect(
      deleted.package!
          .relationshipsFor(_sheetUri)
          .byType(RelationshipTypes.drawing),
      hasLength(1),
    );
  });

  test(
    'isolated cell edits retain picture transforms and their shared image',
    () async {
      final package = _picturePackage(twoPictures: true);
      final originalMarkup = package.getPart(_drawingUri)!.readBytes();
      final originalImage = package.getPart(_imageUri)!.readBytes();
      final book = await OfficeIsolateOpen.workbook(package.save());
      final drawing = book.firstSheet.drawings.first;
      expect(drawing.twoCellEnd, (col: 4, row: 4, colEmu: 440, rowEmu: 149956));
      expect(drawing.visual.width, isNot(closeTo(1372041 / 12700, .001)));

      book.firstSheet.cell(SmlCellRef.parse('A1')).value = 42;
      final saved = SheetDeserializer().readBytes(
        await OfficeIsolateSave.workbook(book),
      );
      final output = saved.package!;
      expect(saved.firstSheet.drawings, hasLength(2));
      expect(saved.firstSheet.cell(SmlCellRef.parse('A1')).value, 42);
      expect(output.getPart(_drawingUri)!.readBytes(), originalMarkup);
      expect(output.getPart(_imageUri)!.readBytes(), originalImage);
      final relationship = output.relationshipsFor(_drawingUri).items.single;
      expect(relationship.id, 'rIdImage');
      expect(relationship.target, '../media/image1.png');
      expect(
        output.parts.where((part) => part.uri.startsWith('/xl/media/')),
        hasLength(1),
      );
    },
  );

  test(
    'cell edits retain an opaque anchor beside a projected picture',
    () async {
      final package = _picturePackage(opaqueAnchor: true);
      final originalMarkup = package.getPart(_drawingUri)!.readBytes();
      final book = await OfficeIsolateOpen.workbook(package.save());
      expect(book.firstSheet.drawings, hasLength(1));
      book.firstSheet.cellA1('A1').value = 42;

      final reopened = SheetDeserializer().readBytes(
        await OfficeIsolateSave.workbook(book),
      );
      final output = reopened.package!;
      expect(reopened.firstSheet.drawings, hasLength(1));
      expect(reopened.firstSheet.cellA1('A1').value, 42);
      expect(output.getPart(_drawingUri)!.readBytes(), originalMarkup);
      expect(output.relationshipsFor(_drawingUri).items.single.id, 'rIdImage');
      expect(
        output.parts.where((part) => part.uri.startsWith('/xl/media/')),
        hasLength(1),
      );
    },
  );

  test('picture edits still write through a mixed drawing snapshot', () {
    final book = SheetDeserializer().read(_picturePackage(opaqueAnchor: true));
    final drawing = book.firstSheet.drawings.removeLast();
    book.firstSheet.drawings.add(
      SmlDrawing(visual: drawing.visual, col: 7, row: 5),
    );
    book.firstSheet.drawings.add(
      SmlDrawing(visual: drawing.visual.copy(), col: 2, row: 3),
    );

    final reopened = _saveAndRead(book);
    expect(reopened.firstSheet.drawings.map((item) => (item.col, item.row)), [
      (7, 5),
      (2, 3),
    ]);
  });

  test(
    'picture edits still serialize instead of retaining the native anchor',
    () {
      final book = SheetDeserializer().read(_picturePackage());
      final picture = book.firstSheet.drawings.single.visual;
      picture.width = 215;
      picture.picture.rotationDeg = 15;

      final saved = _saveAndRead(book);
      final drawing = saved.firstSheet.drawings.single;
      expect(drawing.twoCellEnd, isNull);
      expect(drawing.visual.width, 215);
      expect(drawing.visual.picture.rotationDeg, 15);
    },
  );

  test('an in-place change to the embedded bytes saves the new image', () {
    final book = SheetDeserializer().read(_picturePackage());
    final bytes = book.firstSheet.drawings.single.visual.imageBytes!;
    final replacement = PngBytes.rgb(
      width: 2,
      height: 2,
      plot: (x, y, color) => color[2] = 128,
    );
    expect(replacement, isNot(bytes));
    bytes.setAll(0, replacement);

    final saved = _saveAndRead(book);
    expect(saved.firstSheet.drawings.single.visual.imageBytes, replacement);
  });

  test(
    'reorders, additions and partial removals bypass the native drawing snapshot',
    () {
      final package = _picturePackage(twoPictures: true);
      final originalMarkup = package.getPart(_drawingUri)!.readText();
      final book = SheetDeserializer().read(package);
      final drawings = book.firstSheet.drawings;
      drawings.insert(0, drawings.removeLast());
      expect(
        _saveAndRead(book).package!.getPart(_drawingUri)!.readText(),
        isNot(originalMarkup),
      );

      drawings.add(SmlDrawing(visual: drawings.first.visual.copy()));
      expect(_saveAndRead(book).firstSheet.drawings, hasLength(3));
      final removed = SheetDeserializer().read(
        _picturePackage(twoPictures: true),
      );
      removed.firstSheet.drawings.removeLast();
      expect(_saveAndRead(removed).firstSheet.drawings, hasLength(1));
    },
  );

  test(
    'isolated deletion of all pictures detaches only their mixed drawing link',
    () async {
      final package = _picturePackage(
        twoPictures: true,
        sharedDrawing: true,
        opaqueAnchor: true,
      );
      final originalMarkup = package.getPart(_drawingUri)!.readBytes();
      final originalImage = package.getPart(_imageUri)!.readBytes();
      final book = SheetDeserializer().readBytes(package.save());
      expect(book.sheets.map((sheet) => sheet.drawings.length), [2, 2]);
      book.firstSheet.drawings.clear();

      var reopened = SheetDeserializer().readBytes(
        await OfficeIsolateSave.workbook(book),
      );
      for (var cycle = 0; cycle < 2; cycle++) {
        expect(reopened.sheets.map((sheet) => sheet.drawings.length), [0, 2]);
        final saved = reopened.package!;
        expect(
          saved.relationshipsFor(_sheetUri).byType(RelationshipTypes.drawing),
          isEmpty,
        );
        final xml = XmlDocument.parse(saved.getPart(_sheetUri)!.readText());
        expect(
          xml.root!.firstChild('drawing', namespaceUri: OfficeNamespaces.x),
          isNull,
        );
        expect(saved.getPart(_drawingUri)!.readBytes(), originalMarkup);
        expect(saved.getPart(_imageUri)!.readBytes(), originalImage);
        reopened = _saveAndRead(reopened);
      }
    },
  );

  test(
    'opaque native shapes keep their authored attachment in isolated saves',
    () async {
      final package = _picturePackage();
      final drawing = package.getPart(_drawingUri)!;
      drawing.writeText(
        drawing.readText().replaceFirst(
          RegExp(r'<xdr:pic>[\s\S]*?</xdr:pic>'),
          '''
        <xdr:sp>
          <xdr:nvSpPr><xdr:cNvPr id="3" name="Shape"/><xdr:cNvSpPr/></xdr:nvSpPr>
          <xdr:spPr>
            <a:xfrm><a:off x="9772649" y="755"/><a:ext cx="1372041" cy="673076"/></a:xfrm>
            <a:prstGeom prst="rect"><a:avLst/></a:prstGeom>
          </xdr:spPr>
        </xdr:sp>''',
        ),
      );
      final sheet = package.getPart(_sheetUri)!;
      sheet.writeText(
        sheet.readText().replaceFirst(
          '<drawing r:id="rIdDrawing"/>',
          '<drawing r:id="rIdDrawing" xmlns:hint="urn:test-hint" hint:preserve="1"/>',
        ),
      );
      final originalDrawing = drawing.readBytes();
      final book = await OfficeIsolateOpen.workbook(package.save());
      expect(book.firstSheet.drawings, isEmpty);

      final saved = OpcPackage.openBytes(
        await OfficeIsolateSave.workbook(book),
      );
      expect(saved.getPart(_drawingUri)!.readBytes(), originalDrawing);
      final rel = saved.relationshipsFor(_sheetUri).items.single;
      expect(rel.id, 'rIdDrawing');
      expect(rel.target, '../drawings/drawing1.xml');
      final xml = XmlDocument.parse(saved.getPart(_sheetUri)!.readText());
      final attachment = xml.root!.firstChild(
        'drawing',
        namespaceUri: OfficeNamespaces.x,
      )!;
      expect(
        attachment.getAttribute('id', namespaceUri: OfficeNamespaces.r),
        'rIdDrawing',
      );
      expect(
        attachment.getAttribute('preserve', namespaceUri: 'urn:test-hint'),
        '1',
      );
    },
  );

  test('an unreferenced drawing relationship cannot resurrect a picture', () {
    final package = _picturePackage();
    final sheet = package.getPart(_sheetUri)!;
    sheet.writeText(
      sheet.readText().replaceFirst('<drawing r:id="rIdDrawing"/>', ''),
    );
    expect(package.relationshipsFor(_sheetUri).items.single.id, 'rIdDrawing');
    final book = SheetDeserializer().readBytes(package.save());
    expect(book.firstSheet.drawings, isEmpty);
  });

  test('the attached drawing ID takes precedence over obsolete links', () {
    final package = _picturePackage();
    final rels = package.relationshipsFor(_sheetUri);
    final active = rels.items.single;
    rels.removeById(active.id);
    rels.add(type: RelationshipTypes.drawing, target: '../drawings/stale.xml');
    rels.add(type: active.type, target: active.target, id: active.id);

    final book = SheetDeserializer().readBytes(package.save());
    expect(book.firstSheet.drawings, hasLength(1));
    final saved = _saveAndRead(book);
    final link = saved.package!.relationshipsFor(_sheetUri).items.single;
    expect(link.id, active.id);
    expect(link.target, active.target);
  });

  test(
    'a new picture can follow a saved deletion without overwriting old parts',
    () {
      final source = SheetDeserializer().read(_picturePackage());
      final first = source.firstSheet.drawings.single;
      final sheet = SmlWorksheet(name: 'New', sheetId: 1)..drawings.add(first);
      final book = SmlWorkbook(sheets: [sheet]);
      final saved = SheetSerializer().write(book);
      const generatedDrawing = '/xl/drawings/sheet1_drawing.xml';
      const generatedMedia = '/xl/media/sheet1_image1.png';
      final originalMarkup = saved.getPart(generatedDrawing)!.readBytes();
      final originalImage = saved.getPart(generatedMedia)!.readBytes();
      book.firstSheet.drawings.clear();
      var reopened = _saveAndRead(book);
      expect(reopened.firstSheet.drawings, isEmpty);

      final second = first.visual.copy();
      final secondBytes = PngBytes.rgb(
        width: 2,
        height: 2,
        plot: (x, y, color) => color[1] = 128,
      );
      second.imageBytes = secondBytes;
      reopened.firstSheet.drawings.add(SmlDrawing(visual: second));
      reopened = _saveAndRead(reopened);
      expect(
        reopened.firstSheet.drawings.single.visual.imageBytes,
        secondBytes,
      );

      // Rewriting the replacement drawing still leaves the detached data intact.
      reopened.firstSheet.drawings.single.visual.width += 10;
      reopened = _saveAndRead(reopened);
      final package = reopened.package!;
      expect(
        reopened.firstSheet.drawings.single.visual.imageBytes,
        secondBytes,
      );
      expect(package.getPart(generatedDrawing)!.readBytes(), originalMarkup);
      expect(package.getPart(generatedMedia)!.readBytes(), originalImage);
    },
  );

  test(
    'a mixed picture and chart drawing refreshes the native chart cache',
    () {
      final package = _picturePackage();
      final drawingPart = package.getPart(_drawingUri)!;
      drawingPart.writeText(
        drawingPart.readText().replaceFirst('</xdr:wsDr>', '''
  <xdr:oneCellAnchor xmlns:c="${OfficeNamespaces.c}">
    <xdr:from><xdr:col>5</xdr:col><xdr:colOff>0</xdr:colOff>
      <xdr:row>0</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:from>
    <xdr:ext cx="3600000" cy="2160000"/>
    <xdr:graphicFrame><xdr:nvGraphicFramePr>
      <xdr:cNvPr id="5" name="Chart"/><xdr:cNvGraphicFramePr/>
    </xdr:nvGraphicFramePr>
    <xdr:xfrm><a:off x="0" y="0"/><a:ext cx="3600000" cy="2160000"/></xdr:xfrm>
    <a:graphic><a:graphicData uri="${OfficeNamespaces.c}"><c:chart r:id="rIdChart"/>
    </a:graphicData></a:graphic></xdr:graphicFrame>
    <xdr:clientData/>
  </xdr:oneCellAnchor>
</xdr:wsDr>'''),
      );
      package
          .relationshipsFor(_drawingUri)
          .add(
            id: 'rIdChart',
            type: RelationshipTypes.chart,
            target: '../charts/chart1.xml',
          );
      package.createPart(
        '/xl/charts/chart1.xml',
        OfficeContentTypes.drawingChart,
        utf8.encode(
          '''
<c:chartSpace xmlns:c="${OfficeNamespaces.c}"><c:chart><c:plotArea>
<c:barChart><c:barDir val="col"/><c:ser><c:idx val="0"/><c:order val="0"/>
<c:val><c:numRef><c:f>Sheet1!\$A\$1:\$A\$1</c:f>
  <c:numCache><c:ptCount val="1"/><c:pt idx="0"><c:v>5</c:v></c:pt></c:numCache>
</c:numRef></c:val></c:ser></c:barChart></c:plotArea></c:chart></c:chartSpace>''',
        ),
      );

      final book = SheetDeserializer().read(package);
      expect(book.firstSheet.drawings.map((item) => item.visual.isChart), [
        false,
        true,
      ]);
      book.firstSheet.cell(SmlCellRef.parse('A1')).value = 42;
      final saved = _saveAndRead(book);
      final nativeChart = saved.package!
          .getPart('/xl/charts/chart1.xml')!
          .readText();
      expect(nativeChart, contains('<c:v>42'));
    },
  );
}
