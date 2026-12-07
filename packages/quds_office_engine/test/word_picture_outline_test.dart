import 'dart:io';
import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

const _uShape = <PictureWrapPoint>[
  (x: 0, y: 0),
  (x: 4320, y: 0),
  (x: 4320, y: 17280),
  (x: 17280, y: 17280),
  (x: 17280, y: 0),
  (x: 21600, y: 0),
  (x: 21600, y: 21600),
  (x: 0, y: 21600),
];

WmlDocument _importPicture(String wrapMarkup) {
  final package = OpcPackage.openBytes(
    File('test/fixtures/fidelity/word.docx').readAsBytesSync(),
  );
  final part = package.getPart('/word/document.xml')!;
  final xml = part
      .readText()
      .replaceFirstMapped(
        RegExp(r'<wp:inline\b[^>]*>'),
        (_) => '<wp:anchor behindDoc="0">',
      )
      .replaceFirst('<wp:docPr', '$wrapMarkup<wp:docPr')
      .replaceFirst('</wp:inline>', '</wp:anchor>');
  part.writeText(xml);
  return WordDeserializer().read(package);
}

void main() {
  test('manual outlines close valid contours and reject crossed edges', () {
    const concave = <PictureWrapPoint>[
      (x: 0, y: 0),
      (x: 100, y: 60),
      (x: 200, y: 0),
      (x: 200, y: 200),
      (x: 0, y: 200),
    ];
    expect(PictureWrapOutline.manual(concave)?.points, [
      ...concave,
      concave.first,
    ]);
    expect(
      PictureWrapOutline.manual([
        const (x: 0, y: 0),
        const (x: 200, y: 200),
        const (x: 0, y: 200),
        const (x: 220, y: 0),
      ]),
      isNull,
    );
    expect(PictureWrapOutline.manual([...concave, concave[1]]), isNull);
    expect(
      PictureWrapOutline.manual([
        const (x: 0, y: 0),
        const (x: 200, y: 0),
        const (x: 100, y: 0),
        const (x: 100, y: 200),
        const (x: 0, y: 200),
      ]),
      isNull,
    );
  });

  test(
    'a wrap sample belongs to the saved polygon and has bounded dimensions',
    () {
      final document = _importPicture('<wp:wrapTight wrapText="bothSides"/>');
      final mask = PictureWrapMask.fromBits(4, 2, Uint8List.fromList([0x33]))!;
      document.visuals.single.visual.picture.wrapOutline = PictureWrapOutline(
        _uShape,
        edited: true,
        sourceMask: mask,
      );
      final package = WordSerializer().write(document);
      final part = package.getPart('/word/document.xml')!;
      final original = part.readText();
      expect(original, contains('mc:Ignorable="crispPic"'));
      PictureWrapOutline imported() => WordDeserializer()
          .read(package)
          .visuals
          .single
          .visual
          .picture
          .wrapOutline!;
      expect(imported().sourceMask?.bits, [0x33]);
      expect(imported().sourceMask?.width, 4);
      expect(imported().sourceMask?.height, 2);

      part.writeText(original.replaceFirst('x="4320"', 'x="4500"'));
      final editedElsewhere = imported();
      expect(editedElsewhere.points[1].x, 4500);
      expect(editedElsewhere.sourceMask, isNull);

      for (final invalid in ['????', 'AAAA', 'x' * 700]) {
        part.writeText(
          original.replaceFirst(
            RegExp(r'crispPic:wrapMask="[^"]+"'),
            'crispPic:wrapMask="$invalid"',
          ),
        );
        final damagedSample = imported();
        expect(damagedSample.points, _uShape);
        expect(damagedSample.sourceMask, isNull);
      }
    },
  );

  test(
    'imported custom wrap coordinates and side survive repeated DOCX saves',
    () async {
      var doc = _importPicture(
        '<wp:wrapThrough wrapText="left">'
        '<wp:wrapPolygon edited="true">'
        '<wp:start x="${_uShape.first.x}" y="${_uShape.first.y}"/>'
        '${_uShape.skip(1).map((point) => '<wp:lineTo x="${point.x}" y="${point.y}"/>').join()}'
        '</wp:wrapPolygon></wp:wrapThrough>',
      );
      for (var cycle = 0; cycle < 3; cycle++) {
        final adjust = doc.visuals.single.visual.picture;
        expect(adjust.wrap, PictureWrap.through);
        expect(adjust.wrapSide, PictureWrapSide.left);
        expect(adjust.wrapOutline!.points, _uShape);
        expect(adjust.wrapOutline!.edited, isTrue);
        doc = WordDeserializer().readBytes(await OfficeIsolateSave.word(doc));
      }
    },
  );

  test('a legacy empty Tight wrap saves with a valid closed outline', () async {
    final doc = _importPicture('<wp:wrapTight wrapText="largest"/>');
    final bytes = await OfficeIsolateSave.word(doc);
    final adjust = WordDeserializer()
        .readBytes(bytes)
        .visuals
        .single
        .visual
        .picture;
    expect(adjust.wrap, PictureWrap.tight);
    expect(adjust.wrapSide, PictureWrapSide.largest);
    expect(adjust.wrapOutline!.points, const <PictureWrapPoint>[
      (x: 0, y: 0),
      (x: 0, y: 21600),
      (x: 21600, y: 21600),
      (x: 21600, y: 0),
      (x: 0, y: 0),
    ]);
  });

  test('ODT keeps the opening in Through wrap', () async {
    final adjust = PictureAdjust(
      wrap: PictureWrap.through,
      wrapOutline: PictureWrapOutline(_uShape),
      wrapDistL: 4,
      wrapDistR: 6,
    );
    final doc = WmlDocument(
      sections: [
        WmlSection(
          blocks: [
            WmlVisual(
              visual: OfficeVisual(
                kind: OfficeVisualKind.picture,
                width: 350,
                height: 110,
                imageBytes: PngBytes.studioCard(width: 100, height: 100),
                picture: adjust,
              ),
            ),
            WmlParagraph(inlines: [WmlRun(text: 'Words beside the picture.')]),
          ],
        ),
      ],
    );
    final engine = WordLayoutEngine(font: null);
    final through = engine.layout(doc).pages.first;
    final box = through.frames.single;
    expect(through.lines.first.x, closeTo(box.x + 70 + 6, 0.1));

    adjust.wrap = PictureWrap.tight;
    final tight = engine.layout(doc).pages.first;
    expect(tight.lines.first.x, closeTo(box.x + box.width + 6, 0.1));

    for (final (wrap, expected) in [
      (PictureWrap.through, through),
      (PictureWrap.tight, tight),
    ]) {
      adjust.wrap = wrap;
      final bytes = OdtDocumentWriter.writeBytes(doc);
      final prefix =
          Platform.environment['CRISP_WRITER_CONCAVE_PICTURE_FIXTURE'];
      if (prefix != null) {
        File('$prefix-${wrap.name}.odt').writeAsBytesSync(bytes);
      }
      final native =
          Platform.environment['CRISP_WRITER_NATIVE_CONCAVE_PICTURE'];
      final documents = [
        await OdtDocumentReader.readBytes(bytes),
        if (native != null)
          await OdtDocumentReader.readBytes(
            File('$native-${wrap.name}.odt').readAsBytesSync(),
          ),
      ];
      for (final reopened in documents) {
        final page = engine.layout(reopened).pages.single;
        final picture = page.frames.single.visual!.picture;
        expect(picture.wrap, wrap);
        expect(picture.wrapOutline!.points.toSet(), _uShape.toSet());
        expect(page.lines.first.x, closeTo(expected.lines.first.x, 0.1));
      }
    }

    adjust.wrap = PictureWrap.through;
    adjust.wrapSide = PictureWrapSide.right;
    final rightOnly = engine.layout(doc).pages.first;
    expect(rightOnly.lines.first.x, closeTo(tight.lines.first.x, 0.1));

    adjust.wrapSide = PictureWrapSide.left;
    final leftOnly = engine.layout(doc).pages.first;
    expect(leftOnly.lines.first.x, closeTo(box.x, 0.1));
    expect(leftOnly.lines.first.y, greaterThanOrEqualTo(box.y + box.height));
  });

  test('Top and bottom honors the explicit distance below the picture', () {
    final adjust = PictureAdjust(wrap: PictureWrap.topAndBottom);
    final doc = WmlDocument(
      sections: [
        WmlSection(
          blocks: [
            WmlVisual(
              visual: OfficeVisual(
                kind: OfficeVisualKind.picture,
                width: 120,
                height: 70,
                picture: adjust,
              ),
            ),
            WmlParagraph(inlines: [WmlRun(text: 'Text below the picture.')]),
          ],
        ),
      ],
    );
    final engine = WordLayoutEngine(font: null);
    final baseline = engine.layout(doc).pages.first.lines.first.y;
    adjust.wrapDistB = 24;
    final padded = engine.layout(doc).pages.first.lines.first.y;
    expect(padded - baseline, closeTo(24, 0.1));
  });

  test('the outline follows horizontal flip and rotation in word and PDF', () {
    final adjust = PictureAdjust(
      wrap: PictureWrap.tight,
      wrapSide: PictureWrapSide.right,
      wrapOutline: PictureWrapOutline(const [
        (x: 0, y: 0),
        (x: 4320, y: 0),
        (x: 4320, y: 21600),
        (x: 0, y: 21600),
      ]),
    );
    final document = WmlDocument(
      sections: [
        WmlSection(
          blocks: [
            WmlVisual(
              visual: OfficeVisual(
                kind: OfficeVisualKind.picture,
                width: 100,
                height: 100,
                imageBytes: PngBytes.rgba(
                  width: 10,
                  height: 10,
                  plot: (x, y, rgba) => rgba[3] = x < 2 ? 255 : 0,
                ),
                picture: adjust,
              ),
            ),
            WmlParagraph(inlines: [WmlRun(text: 'Words beside the picture.')]),
          ],
        ),
      ],
    );
    final engine = WordLayoutEngine(font: null);
    double paragraphStart() {
      final page = engine.layout(document).pages.first;
      return page.lines.first.x - page.frames.single.x;
    }

    expect(paragraphStart(), closeTo(29, .1));
    adjust.flipH = true;
    expect(paragraphStart(), closeTo(109, .1));
    adjust.rotationDeg = 90;
    expect(paragraphStart(), closeTo(0, .1));
    adjust.flipH = false;
    expect(paragraphStart(), closeTo(109, .1));

    adjust.flipV = true;
    final pdf = PdfFile.open(OfficePdfExport.word(document));
    final stream = pdf.store.streamBytes(pdf.pageDict(0)['Contents'])!;
    expect(
      String.fromCharCodes(stream),
      contains(RegExp(r'0(?:\.0+)? 1 -1 0(?:\.0+)? 0 0 cm')),
    );
    expect(String.fromCharCodes(stream), contains('1 0 0 -1 0 0 cm'));
    expect(pdf.displayList(0).error, isNull);
  });
}
