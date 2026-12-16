import 'dart:convert';
import 'dart:io';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

import '../tool/fidelity/office_steps.dart' as cli;

// A picture inside a line of text used to be pulled out of its paragraph
// and written as a paragraph of its own after the text.
const _w = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

String _picture(
  String rid,
  int id, {
  int cx = 190500,
  int cy = 190500,
  int? drawingCx,
  String? anchorPosition,
}) =>
    '<w:r><w:drawing><wp:${anchorPosition == null ? 'inline' : 'anchor layoutInCell="1" behindDoc="1"'}'
    ' xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing">'
    '${anchorPosition ?? ''}<wp:extent cx="$cx" cy="$cy"/>'
    '${anchorPosition == null ? '' : '<wp:wrapNone/>'}<wp:docPr id="$id" name="Picture $id"/>'
    '<a:graphic xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">'
    '<a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">'
    '<pic:pic xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">'
    '<pic:nvPicPr><pic:cNvPr id="$id" name="p$id"/><pic:cNvPicPr/></pic:nvPicPr>'
    '<pic:blipFill><a:blip xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" r:embed="$rid"/>'
    '<a:stretch><a:fillRect/></a:stretch></pic:blipFill>'
    '<pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="${drawingCx ?? cx}" cy="$cy"/></a:xfrm>'
    '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic>'
    '</a:graphicData></a:graphic></wp:${anchorPosition == null ? 'inline' : 'anchor'}></w:drawing></w:r>';

OpcPackage _package({bool withHeader = false}) {
  final package = OpcPackage.create(OpcPackageKind.word);
  package.createPart('/word/media/icon.png', 'image/png', _png);
  package
      .relationshipsFor('/word/document.xml')
      .add(id: 'rId9', type: RelationshipTypes.image, target: 'media/icon.png');
  if (withHeader) {
    package
        .createPart('/word/header1.xml', OfficeContentTypes.wordHeader)
        .writeText(
          '<w:hdr xmlns:w="$_w" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
          '<w:p><w:r><w:t xml:space="preserve">Confidential </w:t></w:r>'
          '${_picture('rIdH', 7)}'
          '<w:r><w:t xml:space="preserve"> draft</w:t></w:r></w:p></w:hdr>',
        );
    package
        .relationshipsFor('/word/header1.xml')
        .add(
          id: 'rIdH',
          type: RelationshipTypes.image,
          target: 'media/icon.png',
        );
    package
        .relationshipsFor('/word/document.xml')
        .add(
          id: 'rIdHdr',
          type: RelationshipTypes.header,
          target: 'header1.xml',
        );
  }
  package
      .getPart('/word/document.xml')!
      .writeText(
        '<w:document xmlns:w="$_w" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><w:body>'
        '<w:p><w:r><w:t xml:space="preserve">Click </w:t></w:r>${_picture('rId9', 1)}'
        '<w:r><w:t xml:space="preserve"> to continue.</w:t></w:r></w:p>'
        '<w:p>${_picture('rId9', 2, cx: 952500, cy: 952500)}</w:p>'
        '<w:sectPr>${withHeader ? '<w:headerReference w:type="default" r:id="rIdHdr"/>' : ''}</w:sectPr>'
        '</w:body></w:document>',
      );
  return package;
}

String _xml(WmlDocument doc) =>
    WordSerializer().write(doc).getPart('/word/document.xml')!.readText();

WmlDocument _importParagraphOverlay({bool inTableCell = false}) {
  final package = _package();
  final drawing = _picture(
    'rId9',
    1,
    cx: 300 * 12700,
    drawingCx: 5 * 12700,
    anchorPosition:
        '<wp:positionH relativeFrom="column"><wp:posOffset>-127000</wp:posOffset></wp:positionH>'
        '<wp:positionV relativeFrom="paragraph"><wp:posOffset>-63500</wp:posOffset></wp:positionV>',
  );
  const first = '<w:p><w:r><w:t>Opening line</w:t></w:r></w:p>';
  final paragraph =
      '<w:p><w:r><w:t>Before break</w:t><w:br/><w:t>After break</w:t></w:r>$drawing</w:p>';
  final content = inTableCell
      ? '<w:tbl><w:tblGrid><w:gridCol w:w="2800"/></w:tblGrid><w:tr><w:tc>$first$paragraph</w:tc></w:tr></w:tbl>'
      : '<w:p><w:r><w:br w:type="column"/></w:r></w:p>$first$paragraph';
  package
      .getPart('/word/document.xml')!
      .writeText(
        '<w:document xmlns:w="$_w"><w:body>$content'
        '<w:sectPr><w:cols w:num="2"/></w:sectPr></w:body></w:document>',
      );
  return WordDeserializer().read(package);
}

void main() {
  for (final inTableCell in [false, true]) {
    test(
      'paragraph-relative overlay round trips in table=$inTableCell',
      () async {
        var doc = _importParagraphOverlay(inTableCell: inTableCell);
        for (var cycle = 0; cycle < 3; cycle++) {
          final engine = WordLayoutEngine(font: null);
          final page = engine.layout(doc).pages.single;
          final picture = page.frames.singleWhere((box) => box.visual != null);
          final model = picture.visual!;
          expect(picture.isParagraphAnchoredPicture, isTrue);
          expect(model.picture.wrap, PictureWrap.behind);
          expect(
            model.picture.horizontalReference,
            PictureHorizontalReference.column,
          );
          expect(
            model.picture.verticalReference,
            PictureVerticalReference.paragraph,
          );
          expect(picture.width, 300);
          expect(picture.height, 15);
          final anchor = page.lines.firstWhere(
            (line) => line.sourceText?.contains('Before break') == true,
          );
          expect(picture.x, closeTo(anchor.x - 10, 0.01));
          expect(picture.y, closeTo(anchor.y - 5, 0.01));

          final paragraph = doc.paragraphs.firstWhere(
            (paragraph) => paragraph.text.startsWith('Before break'),
          );
          final marker = paragraph.inlines.whereType<WmlRun>().singleWhere(
            (run) => run.paragraphAnchoredPicture != null,
          );
          paragraph.inlines.remove(marker);
          final withoutPicture = engine.layout(doc).pages.single;
          expect(
            withoutPicture.lines.map((line) => line.y),
            page.lines.map((line) => line.y),
          );
          paragraph.inlines.add(marker);

          final saved = WordSerializer().write(doc);
          final xml = saved.getPart('/word/document.xml')!.readText();
          expect(xml, contains('<wp:positionV relativeFrom="paragraph">'));
          if (cycle == 0) {
            doc = WordDeserializer().read(saved);
          } else if (cycle == 1) {
            doc = await OdtDocumentReader.readBytes(
              OdtDocumentWriter.writeBytes(doc),
            );
          }
        }
      },
    );
  }

  test(
    'square wraps text beside the picture while top and bottom clears it',
    () {
      final picture = OfficeVisual(
        kind: OfficeVisualKind.picture,
        width: 120,
        height: 75,
        picture: PictureAdjust(wrap: PictureWrap.square),
      );
      final paragraph = WmlParagraph(
        inlines: [WmlRun(text: 'Text next to a picture.')],
      );
      final doc = WmlDocument(
        sections: [
          WmlSection(
            blocks: [
              WmlVisual(visual: picture),
              paragraph,
            ],
          ),
        ],
      );
      final engine = WordLayoutEngine(font: null);
      var page = engine.layout(doc).pages.first;
      var box = page.frames.single;
      expect(
        page.lines.first.x,
        greaterThanOrEqualTo(box.x + box.width + 9 - 0.1),
      );
      expect(page.lines.first.y, lessThan(box.y + box.height));
      picture.picture.wrap = PictureWrap.topAndBottom;
      page = engine.layout(doc).pages.first;
      box = page.frames.single;
      expect(page.lines.first.y, greaterThanOrEqualTo(box.y + box.height));
    },
  );

  test('a picture inside a sentence stays inside it', () async {
    var doc = WordDeserializer().read(_package());
    for (var cycle = 0; cycle < 3; cycle++) {
      final first = doc.paragraphs.first;
      expect(first.text, 'Click ￼ to continue.', reason: '$cycle');
      final run = first.inlines.whereType<WmlRun>().singleWhere(
        (r) => r.inlineVisual != null,
      );
      expect(run.isAtomic, isTrue);
      expect(run.inlineVisual!.visual.width, closeTo(15, 0.5));
      final xml = _xml(doc);
      final paragraphs = RegExp(r'<w:p[ >].*?</w:p>').allMatches(xml).toList();
      final sentence = paragraphs.firstWhere(
        (m) => m[0]!.contains('Click'),
      )[0]!;
      expect(sentence, contains('<w:drawing>'));
      expect(
        sentence.indexOf('Click'),
        lessThan(sentence.indexOf('<w:drawing>')),
      );
      expect(
        sentence.indexOf('<w:drawing>'),
        lessThan(sentence.indexOf('to continue')),
      );
      expect(xml, isNot(contains('￼')));
      doc = WordDeserializer().readBytes(await OfficeIsolateSave.word(doc));
    }
  });

  for (final wrap in [
    PictureWrap.square,
    PictureWrap.topAndBottom,
    PictureWrap.behind,
    PictureWrap.inFront,
  ]) {
    test(
      'DOCX reopens a shared ${wrap.name} picture in its original paragraph',
      () async {
        final pageRelative =
            wrap == PictureWrap.behind || wrap == PictureWrap.inFront;
        final image = OfficeVisual(
          kind: OfficeVisualKind.picture,
          width: 72,
          height: 36,
          offsetX: pageRelative ? 34 : 4,
          offsetY: pageRelative ? 27 : 3,
          title: 'Shared picture',
          imageBytes: PngBytes.studioCard(width: 8, height: 8),
          picture: PictureAdjust(
            wrap: wrap,
            wrapDistT: 0,
            wrapDistB: 4,
            wrapDistL: 0,
            wrapDistR: 6,
          ),
        );
        WmlParagraph paragraph(List<WmlInline> inlines) => WmlParagraph(
          properties: WmlParagraphProps(
            lineSpacingRule: WmlLineSpacingRule.exact,
            lineSpacing: 18,
            spacingBefore: 0,
            spacingAfter: 0,
          ),
          inlines: inlines,
        );
        final source = WmlDocument(
          sections: [
            WmlSection(
              pageSize: const WmlPageSize(width: 480, height: 228),
              margins: const WmlPageMargins(
                left: 30,
                right: 30,
                top: 24,
                bottom: 24,
              ),
              blocks: [
                paragraph([
                  WmlRun(text: 'Before '),
                  WmlRun(
                    text: '',
                    inlineVisual: WmlVisual(visual: image),
                  ),
                  WmlRun(text: 'bold', properties: WmlRunProps(bold: true)),
                  WmlRun(text: ' after'),
                ]),
                paragraph([WmlRun(text: 'Next')]),
              ],
            ),
          ],
        );
        final bytes = WordSerializer().writeBytes(source);
        final prefix =
            Platform.environment['CRISP_WRITER_DOCX_SHARED_PICTURE_FIXTURE'];
        if (prefix != null) {
          File('$prefix-${wrap.name}.docx').writeAsBytesSync(bytes);
        }
        final native =
            Platform.environment['CRISP_WRITER_NATIVE_DOCX_SHARED_PICTURE'];
        var doc = WordDeserializer().readBytes(
          native == null
              ? bytes
              : File('$native-${wrap.name}.docx').readAsBytesSync(),
        );
        for (var cycle = 0; cycle < 2; cycle++) {
          final blocks = doc.sections.single.blocks;
          expect(blocks, hasLength(2));
          final host = blocks.first as WmlParagraph;
          expect(host.text, 'Before bold after');
          final runs = host.inlines.whereType<WmlRun>().toList();
          expect(
            runs.singleWhere((run) => run.text == 'bold').properties.bold,
            isTrue,
          );
          final marker = runs.singleWhere(
            (run) => run.paragraphAnchoredPicture != null,
          );
          expect(marker.text, isEmpty);
          final picture = marker.paragraphAnchoredPicture!.visual;
          expect(picture.picture.wrap, wrap);
          expect(picture.offsetX, closeTo(image.offsetX, 0.1));
          expect(picture.offsetY, closeTo(image.offsetY, 0.1));
          if (native == null) {
            expect(
              runs.indexOf(marker),
              greaterThan(runs.indexWhere((run) => run.text == 'Before ')),
            );
            expect(
              runs.indexOf(marker),
              lessThan(runs.indexWhere((run) => run.text == 'bold')),
            );
          }
          final page = WordLayoutEngine(font: null).layout(doc).pages.single;
          expect(page.frames.single.visual, same(picture));
          expect(page.lines.first.sourceParagraph, same(host));
          expect(page.frames.single.x, closeTo(34, 0.1));
          expect(page.frames.single.y, closeTo(27, 0.1));
          expect(
            page.lines.first.x,
            closeTo(wrap == PictureWrap.square ? 112 : 30, 0.1),
          );
          expect(
            page.lines.first.y,
            closeTo(wrap == PictureWrap.topAndBottom ? 67 : 24, 0.1),
          );
          doc = WordDeserializer().readBytes(WordSerializer().writeBytes(doc));
        }
      },
    );
  }

  for (final (reference, alignment) in [
    for (final reference in [
      PictureHorizontalReference.page,
      PictureHorizontalReference.margin,
    ])
      for (final alignment in [
        null,
        PictureHorizontalAlignment.left,
        PictureHorizontalAlignment.center,
        PictureHorizontalAlignment.right,
      ])
        (reference, alignment),
  ]) {
    test(
      'a DOCX ${reference.name}-relative ${alignment?.name ?? 'offset'} picture follows its body paragraph',
      () async {
        final image = OfficeVisual(
          kind: OfficeVisualKind.picture,
          width: 50,
          height: 36,
          offsetX: reference == PictureHorizontalReference.page ? 254 : 224,
          imageBytes: PngBytes.rgba(
            width: 50,
            height: 36,
            plot: (x, y, rgba) {
              rgba[0] = 68;
              rgba[1] = 175;
              rgba[2] = 213;
              rgba[3] = 255;
            },
          ),
          picture: PictureAdjust(
            wrap: alignment == null
                ? PictureWrap.square
                : PictureWrap.topAndBottom,
            wrapDistL: alignment == null ? 0 : 3,
            wrapDistR: 4,
          ),
        );
        WmlParagraph paragraph(String text, {bool newColumn = false}) =>
            WmlParagraph(
              properties: WmlParagraphProps(
                columnBreakBefore: newColumn,
                lineSpacingRule: WmlLineSpacingRule.exact,
                lineSpacing: 18,
                spacingBefore: 0,
                spacingAfter: 0,
              ),
              inlines: [WmlRun(text: text)],
            );
        final host = paragraph('Owner', newColumn: true);
        host.inlines.add(
          WmlRun(
            text: '',
            inlineVisual: WmlVisual(visual: image),
          ),
        );
        final document = WmlDocument(
          sections: [
            WmlSection(
              pageSize: const WmlPageSize(width: 480, height: 228),
              margins: WmlPageMargins(
                left: 30,
                right: alignment == null ? 30 : 42,
                top: 24,
                bottom: 24,
              ),
              columnCount: 2,
              columnSpace: 20,
              balanceColumns: false,
              blocks: [paragraph('First'), host, paragraph('Following')],
            ),
          ],
        );
        final package = WordSerializer().write(document);
        final part = package.getPart('/word/document.xml')!;
        final xml = part.readText();
        expect(xml, contains('wp:positionH relativeFrom="column"'));
        final positionedXml = xml.replaceFirst(
          'wp:positionH relativeFrom="column"',
          'wp:positionH relativeFrom="${reference.name}"',
        );
        part.writeText(
          alignment == null
              ? positionedXml
              : positionedXml.replaceFirst(
                  RegExp(r'<wp:posOffset>[^<]+</wp:posOffset>'),
                  '<wp:align>${alignment.name}</wp:align>',
                ),
        );
        final expectedX = switch ((reference, alignment)) {
          (
            PictureHorizontalReference.character ||
                PictureHorizontalReference.column ||
                PictureHorizontalReference.leftMargin ||
                PictureHorizontalReference.rightMargin ||
                PictureHorizontalReference.insideMargin ||
                PictureHorizontalReference.outsideMargin ||
                PictureHorizontalReference.paragraphStartMargin ||
                PictureHorizontalReference.paragraphEndMargin,
            _,
          ) =>
            throw StateError('This fixture checks page positions.'),
          (
            _,
            PictureHorizontalAlignment.inside ||
                PictureHorizontalAlignment.outside,
          ) =>
            throw StateError('This fixture checks physical positions.'),
          (_, null) => 254.0,
          (PictureHorizontalReference.page, PictureHorizontalAlignment.left) =>
            0.0,
          (
            PictureHorizontalReference.page,
            PictureHorizontalAlignment.center,
          ) =>
            215.0,
          (PictureHorizontalReference.page, PictureHorizontalAlignment.right) =>
            430.0,
          (
            PictureHorizontalReference.margin,
            PictureHorizontalAlignment.left,
          ) =>
            30.0,
          (
            PictureHorizontalReference.margin,
            PictureHorizontalAlignment.center,
          ) =>
            209.0,
          (
            PictureHorizontalReference.margin,
            PictureHorizontalAlignment.right,
          ) =>
            388.0,
        };
        final reopened = WordDeserializer().read(package);
        final docx = WordSerializer().writeBytes(reopened);
        final odt = OdtDocumentWriter.writeBytes(reopened);
        final odtDocument = await OdtDocumentReader.readBytes(odt);
        for (final (source, usesMargins) in [
          (reopened, false),
          (WordDeserializer().readBytes(docx), false),
          (odtDocument, alignment != null),
          (
            await OdtDocumentReader.readBytes(
              OdtDocumentWriter.writeBytes(odtDocument),
            ),
            alignment != null,
          ),
          (
            WordDeserializer().readBytes(
              WordSerializer().writeBytes(odtDocument),
            ),
            false,
          ),
        ]) {
          final x =
              expectedX +
              (usesMargins
                  ? switch (alignment) {
                      PictureHorizontalAlignment.left => 3,
                      PictureHorizontalAlignment.right => -4,
                      _ => 0,
                    }
                  : 0);
          final paragraphs = source.paragraphs.toList();
          expect(paragraphs.map((p) => p.text), [
            'First',
            'Owner',
            'Following',
          ]);
          final picture = paragraphs[1].inlines
              .whereType<WmlRun>()
              .singleWhere((run) => run.paragraphAnchoredPicture != null)
              .paragraphAnchoredPicture!
              .visual;
          expect(picture.picture.horizontalReference, reference);
          expect(picture.picture.horizontalAlignment, alignment);
          expect(
            picture.picture.horizontalAlignmentUsesWrapDistance,
            usesMargins,
          );
          expect(picture.offsetX, alignment == null ? image.offsetX : 0);
          final page = WordLayoutEngine(font: null).layout(source).pages.single;
          final box = page.frames.singleWhere(
            (box) => box.isParagraphAnchoredPicture,
          );
          expect(box.visual, same(picture));
          expect((box.x, box.y, box.width, box.height), (x, 24, 50, 36));
          if (alignment == null) {
            expect(page.lines.map((line) => (line.text, line.x)), [
              ('First', 30),
              ('Owner', 308),
              ('Following', 308),
            ]);
          } else {
            picture.width = 70;
            final resized = WordLayoutEngine(
              font: null,
            ).layout(source).pages.single.frames.single;
            expect(
              resized.x,
              x -
                  switch (alignment) {
                    PictureHorizontalAlignment.left => 0,
                    PictureHorizontalAlignment.center => 10,
                    PictureHorizontalAlignment.right => 20,
                    _ => throw StateError(
                      'This fixture checks physical positions.',
                    ),
                  },
            );
            picture.width = 50;
          }
        }

        final prefix =
            Platform.environment['CRISP_WRITER_HORIZONTAL_PICTURE_FIXTURE'];
        if (prefix != null) {
          final stem = alignment == null
              ? '$prefix-${reference.name}'
              : '$prefix-${reference.name}-${alignment.name}';
          File('$stem.odt').writeAsBytesSync(odt);
          File('$stem.docx').writeAsBytesSync(docx);
          final font = SfntFont.parse(
            File(
              '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
            ).readAsBytesSync(),
          );
          File(
            '$stem-crisp.pdf',
          ).writeAsBytesSync(OfficePdfExport.word(reopened, font: font));
          if (alignment != null) {
            File(
              '$stem-odt-crisp.pdf',
            ).writeAsBytesSync(OfficePdfExport.word(odtDocument, font: font));
          }
        }

        final editedHost = reopened.paragraphs.elementAt(1);
        WmlRunEdit.replaceRange(editedHost, 0, editedHost.text.length, '');
        final edited = WordDeserializer().readBytes(
          WordSerializer().writeBytes(reopened),
        );
        expect(edited.paragraphs.elementAt(1).text, isEmpty);
        final box = WordLayoutEngine(
          font: null,
        ).layout(edited).pages.single.frames.single;
        expect(box.isParagraphAnchoredPicture, isTrue);
        expect(box.x, expectedX);
      },
    );
  }

  for (final (reference, alignment, offset) in [
    for (final reference in [
      PictureHorizontalReference.page,
      PictureHorizontalReference.margin,
      PictureHorizontalReference.character,
    ])
      for (final alignment in [
        PictureHorizontalAlignment.inside,
        PictureHorizontalAlignment.outside,
      ])
        (reference, alignment, 0.0),
    (PictureHorizontalReference.character, null, 9.0),
    (PictureHorizontalReference.character, null, -7.0),
  ]) {
    final label =
        alignment?.name ?? (offset < 0 ? 'negative-offset' : 'positive-offset');
    final mirroredOffset = alignment == null;
    test(
      '${reference.name}-relative $label pictures flip on facing pages',
      () async {
        final pageRelative = reference == PictureHorizontalReference.page;
        final characterRelative =
            reference == PictureHorizontalReference.character;
        final foreground = pageRelative || characterRelative;
        final image = PngBytes.rgba(
          width: 50,
          height: 36,
          plot: (x, y, rgba) {
            rgba[0] = 68;
            rgba[1] = 175;
            rgba[2] = 213;
            rgba[3] = 255;
          },
        );
        WmlParagraph paragraph(String text, {bool pageBreak = false}) =>
            WmlParagraph(
              properties: WmlParagraphProps(
                pageBreakBefore: pageBreak,
                lineSpacingRule: WmlLineSpacingRule.exact,
                lineSpacing: 18,
                spacingBefore: 0,
                spacingAfter: 0,
              ),
              inlines: [WmlRun(text: text)],
            );
        final blocks = <WmlBlock>[];
        for (var index = 0; index < 3; index++) {
          final owner = paragraph('Owner', pageBreak: index != 0);
          owner.inlines.add(
            WmlRun(
              text: '',
              inlineVisual: WmlVisual(
                visual: OfficeVisual(
                  kind: OfficeVisualKind.picture,
                  offsetX: offset,
                  offsetY: foreground ? 62 : 38,
                  width: 50,
                  height: 36,
                  imageBytes: image,
                  picture: PictureAdjust(
                    wrap: !foreground
                        ? PictureWrap.square
                        : offset < 0
                        ? PictureWrap.behind
                        : PictureWrap.inFront,
                    horizontalReference: mirroredOffset ? reference : null,
                    horizontalOffsetFromInside: mirroredOffset,
                    wrapDistL: 3,
                    wrapDistR: 4,
                  ),
                ),
              ),
            ),
          );
          blocks.addAll([owner, paragraph('Next'), paragraph('Tail')]);
        }
        final document = WmlDocument(
          sections: [
            WmlSection(
              pageSize: const WmlPageSize(width: 480, height: 228),
              margins: const WmlPageMargins(
                left: 34,
                right: 58,
                top: 24,
                bottom: 38,
              ),
              blocks: blocks,
            ),
          ],
        );

        final WmlDocument imported;
        if (mirroredOffset) {
          imported = document;
        } else {
          // Replace the authored fixture with a native DOCX alignment token.
          final package = WordSerializer().write(document);
          final part = package.getPart('/word/document.xml')!;
          final xml = part.readText();
          final offsetPosition = RegExp(
            r'<wp:positionH relativeFrom="[^"]+"><wp:posOffset>[^<]+</wp:posOffset>',
          );
          expect(offsetPosition.allMatches(xml), hasLength(3));
          part.writeText(
            xml.replaceAll(
              offsetPosition,
              '<wp:positionH relativeFrom="${reference.name}"><wp:align>${alignment.name}</wp:align>',
            ),
          );
          imported = WordDeserializer().read(package);
        }
        final odt = OdtDocumentWriter.writeBytes(imported);
        final odtDocument = await OdtDocumentReader.readBytes(odt);
        final docx = WordSerializer().writeBytes(odtDocument);

        final leftOnOdd =
            mirroredOffset || alignment == PictureHorizontalAlignment.inside;
        double expectedX(
          LaidOutPage page,
          bool onLeft, {
          required bool odtSpacing,
        }) {
          if (characterRelative) {
            final glyph = page.lines
                .singleWhere((line) => line.text == 'Owner')
                .glyphs
                .singleWhere((glyph) => glyph.logicalEnd == 'Owner'.length);
            final anchorX = glyph.x - glyph.paintDx + glyph.advance;
            return anchorX + (onLeft ? offset : -50 - offset);
          }
          if (pageRelative) return onLeft ? 0 : 430;
          return onLeft ? (odtSpacing ? 37 : 34) : (odtSpacing ? 368 : 372);
        }

        for (final (source, usesOdtSpacing, isDocx) in [
          (imported, false, false),
          (WordDeserializer().readBytes(docx), false, true),
          (odtDocument, true, false),
          (
            await OdtDocumentReader.readBytes(
              OdtDocumentWriter.writeBytes(odtDocument),
            ),
            true,
            false,
          ),
        ]) {
          final pages = WordLayoutEngine(font: null).layout(source).pages;
          expect(pages, hasLength(3));
          for (final (index, page) in pages.indexed) {
            final onLeft = index.isEven == leftOnOdd;
            final x = expectedX(page, onLeft, odtSpacing: usesOdtSpacing);
            final box = page.frames.single;
            final picture = box.visual!;
            expect(box.isParagraphAnchoredPicture, isTrue);
            expect(picture.picture.horizontalReference, reference);
            expect(picture.picture.horizontalAlignment, alignment);
            expect(
              picture.picture.horizontalOffsetFromInside,
              mirroredOffset && !isDocx,
            );
            if (mirroredOffset) {
              expect(
                picture.offsetX,
                isDocx && !onLeft ? -50 - offset : offset,
              );
            }
            expect((box.x, box.y, box.width, box.height), (x, 62, 50, 36));
            expect(
              page.lines.singleWhere((line) => line.text == 'Tail').x,
              !foreground && onLeft ? x + 54 : 34,
            );
            picture.width = 70;
          }
          final resized = WordLayoutEngine(font: null).layout(source).pages;
          for (final (index, page) in resized.indexed) {
            final onLeft = index.isEven == leftOnOdd;
            expect(
              page.frames.single.x,
              expectedX(page, onLeft, odtSpacing: usesOdtSpacing) -
                  (onLeft || (mirroredOffset && isDocx) ? 0 : 20),
            );
            page.frames.single.visual!.width = 50;
          }
        }

        final prefix =
            Platform.environment['CRISP_WRITER_FACING_PICTURE_FIXTURE'];
        if (prefix != null) {
          final stem = '$prefix-${reference.name}-$label';
          File('$stem.odt').writeAsBytesSync(odt);
          File('$stem.docx').writeAsBytesSync(docx);
          final font = SfntFont.parse(
            File(
              '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
            ).readAsBytesSync(),
          );
          File(
            '$stem-crisp.pdf',
          ).writeAsBytesSync(OfficePdfExport.word(imported, font: font));
          File(
            '$stem-odt-crisp.pdf',
          ).writeAsBytesSync(OfficePdfExport.word(odtDocument, font: font));
        }

        final reflowed = mirroredOffset ? odtDocument : imported;
        final first = reflowed.paragraphs.first;
        first.properties.pageBreakBefore = true;
        reflowed.sections.single.blocks.insert(0, paragraph('Preface'));
        final shifted = WordLayoutEngine(font: null).layout(reflowed).pages;
        expect(shifted, hasLength(4));
        expect(shifted.first.frames, isEmpty);
        expect(
          shifted[1].frames.single.x,
          expectedX(shifted[1], !leftOnOdd, odtSpacing: false),
        );
      },
    );
  }

  for (final reference in [
    PictureHorizontalReference.leftMargin,
    PictureHorizontalReference.rightMargin,
    PictureHorizontalReference.insideMargin,
    PictureHorizontalReference.outsideMargin,
  ]) {
    for (final alignment in [
      null,
      if (reference.isBindingMargin) ...[
        PictureHorizontalAlignment.inside,
        PictureHorizontalAlignment.outside,
      ] else ...[
        PictureHorizontalAlignment.left,
        PictureHorizontalAlignment.center,
        PictureHorizontalAlignment.right,
      ],
    ]) {
      final offset = reference == PictureHorizontalReference.outsideMargin
          ? -3.0
          : 5.0;
      final label = '${reference.name}-${alignment?.name ?? 'offset'}';
      test('a $label picture keeps its page-side reference', () async {
        bool onLeft(int index) => switch (reference) {
          PictureHorizontalReference.leftMargin => true,
          PictureHorizontalReference.insideMargin => index.isEven,
          PictureHorizontalReference.outsideMargin => index.isOdd,
          _ => false,
        };
        double origin(int index) => onLeft(index) ? 0 : 422;
        double expectedX(int index, double width) {
          final available = (onLeft(index) ? 34 : 58) - width;
          return origin(index) +
              switch (alignment) {
                PictureHorizontalAlignment.center => available / 2,
                PictureHorizontalAlignment.right => available,
                PictureHorizontalAlignment.left => 0,
                PictureHorizontalAlignment.inside =>
                  index.isEven ? 0 : available,
                PictureHorizontalAlignment.outside =>
                  index.isEven ? available : 0,
                null when reference.isBindingMargin && index.isOdd =>
                  available - offset,
                null => offset,
              };
        }

        final image = PngBytes.rgba(
          width: 28,
          height: 24,
          plot: (x, y, rgba) {
            rgba[0] = 68;
            rgba[1] = 175;
            rgba[2] = 213;
            rgba[3] = 255;
          },
        );
        final template = WmlDocument(
          sections: [
            WmlSection(
              pageSize: const WmlPageSize(width: 480, height: 228),
              margins: const WmlPageMargins(
                left: 34,
                right: 58,
                top: 24,
                bottom: 38,
              ),
              blocks: [
                for (var index = 0; index < 2; index++) ...[
                  WmlParagraph(
                    properties: WmlParagraphProps(
                      pageBreakBefore: index != 0,
                      lineSpacing: 18,
                      lineSpacingRule: WmlLineSpacingRule.exact,
                      spacingBefore: 0,
                      spacingAfter: 0,
                    ),
                    inlines: [
                      WmlRun(text: 'Owner'),
                      WmlRun(
                        text: '',
                        inlineVisual: WmlVisual(
                          visual: OfficeVisual(
                            kind: OfficeVisualKind.picture,
                            imageBytes: image,
                            width: 28,
                            height: 24,
                            offsetX: alignment == null ? offset : 0,
                            offsetY: 62,
                            picture: PictureAdjust(
                              wrap: onLeft(0)
                                  ? PictureWrap.inFront
                                  : PictureWrap.behind,
                              wrapDistL: 0,
                              wrapDistR: 0,
                              horizontalReference: reference,
                              horizontalAlignment: alignment,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  WmlParagraph(inlines: [WmlRun(text: 'Next')]),
                ],
              ],
            ),
          ],
        );
        final imported = WordDeserializer().readBytes(
          WordSerializer().writeBytes(template),
        );
        final odt = OdtDocumentWriter.writeBytes(imported);
        final reopened = await OdtDocumentReader.readBytes(odt);
        final docx = WordSerializer().writeBytes(reopened);
        for (final document in [
          imported,
          reopened,
          await OdtDocumentReader.readBytes(
            OdtDocumentWriter.writeBytes(reopened),
          ),
          WordDeserializer().readBytes(docx),
        ]) {
          final pages = WordLayoutEngine(font: null).layout(document).pages;
          expect(pages, hasLength(2));
          for (final (index, page) in pages.indexed) {
            final box = page.frames.single;
            final props = box.visual!.picture;
            expect(box.isParagraphAnchoredPicture, isTrue);
            expect(props.horizontalReference, reference);
            expect(props.horizontalAlignment, alignment);
            if (alignment == null) expect(box.visual!.offsetX, offset);
            expect(box.pictureHorizontalOffsetOrigin, origin(index));
            expect(
              (box.x, box.y, box.width, box.height),
              (expectedX(index, 28), 62, 28, 24),
            );
          }
        }

        final prefix =
            Platform.environment['CRISP_WRITER_SIDE_MARGIN_PICTURE_FIXTURE'];
        if (prefix != null) {
          final stem = '$prefix-$label';
          File('$stem.odt').writeAsBytesSync(odt);
          File('$stem.docx').writeAsBytesSync(docx);
          final font = SfntFont.parse(
            File(
              '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
            ).readAsBytesSync(),
          );
          File(
            '$stem-crisp.pdf',
          ).writeAsBytesSync(OfficePdfExport.word(imported, font: font));
        }
        for (final run
            in reopened.paragraphs
                .expand((paragraph) => paragraph.inlines)
                .whereType<WmlRun>()) {
          run.paragraphAnchoredPicture?.visual.width = 75;
        }
        final resized = WordLayoutEngine(font: null).layout(reopened).pages;
        for (final (index, page) in resized.indexed) {
          expect(
            (page.frames.single.x, page.frames.single.width),
            (expectedX(index, 75), 75),
          );
        }
      });
    }
  }

  for (final (label, reference, alignment, dx, mirroredOffset, indented) in [
    (
      'start-center',
      PictureHorizontalReference.paragraphStartMargin,
      PictureHorizontalAlignment.center,
      0.0,
      false,
      false,
    ),
    (
      'start-offset',
      PictureHorizontalReference.paragraphStartMargin,
      null,
      -12.0,
      false,
      false,
    ),
    (
      'end-right',
      PictureHorizontalReference.paragraphEndMargin,
      PictureHorizontalAlignment.right,
      0.0,
      false,
      false,
    ),
    (
      'end-offset',
      PictureHorizontalReference.paragraphEndMargin,
      null,
      5.0,
      false,
      false,
    ),
    (
      'start-inside',
      PictureHorizontalReference.paragraphStartMargin,
      PictureHorizontalAlignment.inside,
      0.0,
      false,
      false,
    ),
    (
      'end-outside',
      PictureHorizontalReference.paragraphEndMargin,
      PictureHorizontalAlignment.outside,
      0.0,
      false,
      false,
    ),
    (
      'start-mirrored-offset',
      PictureHorizontalReference.paragraphStartMargin,
      null,
      9.0,
      true,
      false,
    ),
    (
      'end-mirrored-offset',
      PictureHorizontalReference.paragraphEndMargin,
      null,
      -5.0,
      true,
      false,
    ),
    (
      'page-mirrored-offset',
      PictureHorizontalReference.page,
      null,
      12.0,
      true,
      false,
    ),
    (
      'margin-mirrored-offset',
      PictureHorizontalReference.margin,
      null,
      9.0,
      true,
      false,
    ),
    (
      'column-mirrored-offset',
      PictureHorizontalReference.column,
      null,
      15.0,
      true,
      false,
    ),
    (
      'indent-mirrored-offset',
      PictureHorizontalReference.column,
      null,
      9.0,
      true,
      true,
    ),
  ]) {
    test(
      'a $label floating picture keeps its placement across formats',
      () async {
        final image = PngBytes.rgba(
          width: 40,
          height: 24,
          plot: (x, y, rgba) {
            rgba[0] = 68;
            rgba[1] = 175;
            rgba[2] = 213;
            rgba[3] = 255;
          },
        );
        final document = WmlDocument(
          sections: [
            WmlSection(
              pageSize: const WmlPageSize(width: 480, height: 228),
              margins: const WmlPageMargins(
                left: 30,
                right: 30,
                top: 24,
                bottom: 38,
              ),
              columnCount: 2,
              textColumns: const [
                (relativeWidth: 160, startIndent: 0.0, endIndent: 20.0),
                (relativeWidth: 260, startIndent: 0.0, endIndent: 0.0),
              ],
              balanceColumns: false,
              blocks: [
                for (var index = 0; index < 2; index++) ...[
                  WmlParagraph(
                    properties: WmlParagraphProps(pageBreakBefore: index != 0),
                    inlines: [WmlRun(text: 'First')],
                  ),
                  WmlParagraph(
                    properties: WmlParagraphProps(
                      columnBreakBefore: true,
                      lineSpacingRule: WmlLineSpacingRule.exact,
                      lineSpacing: 18,
                      spacingBefore: 0,
                      spacingAfter: 0,
                      indent: const WmlIndent(
                        left: 60,
                        right: 70,
                        firstLine: 10,
                      ),
                    ),
                    inlines: [
                      WmlRun(text: 'Owner'),
                      WmlRun(
                        text: '',
                        inlineVisual: WmlVisual(
                          visual: OfficeVisual(
                            kind: OfficeVisualKind.picture,
                            imageBytes: image,
                            width: 40,
                            height: 24,
                            offsetX: dx,
                            offsetY: 66,
                            picture: PictureAdjust(
                              wrap: PictureWrap.inFront,
                              horizontalReference: reference,
                              horizontalAlignment: alignment,
                              horizontalAlignmentUsesParagraphIndent: indented,
                              horizontalOffsetFromInside: mirroredOffset,
                              wrapDistL: 0,
                              wrapDistR: 0,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ],
        );
        final odt = OdtDocumentWriter.writeBytes(document);
        final opened = await OdtDocumentReader.readBytes(odt);
        final docx = WordSerializer().writeBytes(opened);
        final converted = WordDeserializer().readBytes(docx);
        bool leftStrip(int page) =>
            (reference == PictureHorizontalReference.paragraphStartMargin) !=
            ((mirroredOffset || alignment?.isMirrored == true) && page.isOdd);

        for (final (source, keepsReference) in [
          (opened, true),
          (
            await OdtDocumentReader.readBytes(
              OdtDocumentWriter.writeBytes(opened),
            ),
            true,
          ),
          (converted, false),
        ]) {
          final pages = WordLayoutEngine(font: null).layout(source).pages;
          expect(pages, hasLength(2));
          for (final (index, page) in pages.indexed) {
            final left = leftStrip(index);
            final (origin, width) = switch (reference) {
              PictureHorizontalReference.page => (0.0, 480.0),
              PictureHorizontalReference.margin => (30.0, 420.0),
              PictureHorizontalReference.column =>
                indented ? (250.0, 130.0) : (190.0, 260.0),
              _ => left ? (190.0, 60.0) : (380.0, 70.0),
            };
            final available = width - 40;
            final x =
                origin +
                switch (alignment) {
                  PictureHorizontalAlignment.center => available / 2,
                  PictureHorizontalAlignment.right => available,
                  PictureHorizontalAlignment.inside =>
                    index.isEven ? 0 : available,
                  PictureHorizontalAlignment.outside =>
                    index.isEven ? available : 0,
                  _ when mirroredOffset && index.isOdd => available - dx,
                  _ => dx,
                };
            final box = page.frames.single;
            final props = box.visual!.picture;
            expect(props.horizontalReference, switch (reference) {
              _ when keepsReference => reference,
              PictureHorizontalReference.page => null,
              _ when reference.isParagraphMargin =>
                PictureHorizontalReference.column,
              _ => reference,
            });
            expect(
              props.horizontalAlignment,
              keepsReference ? alignment : null,
            );
            expect(
              props.horizontalOffsetFromInside,
              keepsReference && mirroredOffset,
            );
            expect((box.x, box.y, box.width, box.height), (x, 66, 40, 24));
            expect(
              box.pictureHorizontalOffsetOrigin,
              !keepsReference && (reference.isParagraphMargin || indented)
                  ? 190
                  : origin,
            );
          }
        }

        final prefix = Platform
            .environment['CRISP_WRITER_PARAGRAPH_MARGIN_PICTURE_FIXTURE'];
        if (prefix != null) {
          final stem = '$prefix-$label';
          File('$stem.odt').writeAsBytesSync(odt);
          File('$stem.docx').writeAsBytesSync(docx);
          final font = SfntFont.parse(
            File(
              '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
            ).readAsBytesSync(),
          );
          File(
            '$stem-crisp.pdf',
          ).writeAsBytesSync(OfficePdfExport.word(opened, font: font));
        }
      },
    );
  }

  for (final (label, alignment, wrap, indented) in [
    ('left', PictureHorizontalAlignment.left, PictureWrap.square, false),
    ('center', PictureHorizontalAlignment.center, PictureWrap.inFront, false),
    ('right', PictureHorizontalAlignment.right, PictureWrap.square, false),
    ('offset', null, PictureWrap.inFront, false),
    ('indented', PictureHorizontalAlignment.right, PictureWrap.inFront, true),
    (
      'indented-left',
      PictureHorizontalAlignment.left,
      PictureWrap.inFront,
      true,
    ),
    (
      'indented-center',
      PictureHorizontalAlignment.center,
      PictureWrap.inFront,
      true,
    ),
    (
      'indented-inside',
      PictureHorizontalAlignment.inside,
      PictureWrap.inFront,
      true,
    ),
    (
      'indented-outside',
      PictureHorizontalAlignment.outside,
      PictureWrap.inFront,
      true,
    ),
    ('indented-offset', null, PictureWrap.inFront, true),
    ('indented-negative-offset', null, PictureWrap.inFront, true),
  ]) {
    test(
      'a $label image follows an unequal column through editing and saves',
      () async {
        final foreground = wrap == PictureWrap.inFront;
        final offset = label == 'indented-negative-offset' ? -12.0 : 18.0;
        final visual = OfficeVisual(
          kind: OfficeVisualKind.picture,
          width: 50,
          height: 36,
          offsetX: alignment == null ? offset : 0,
          offsetY: foreground ? 66 : 42,
          imageBytes: PngBytes.rgba(
            width: 50,
            height: 36,
            plot: (x, y, rgba) {
              rgba[0] = 68;
              rgba[1] = 175;
              rgba[2] = 213;
              rgba[3] = 255;
            },
          ),
          picture: PictureAdjust(
            wrap: wrap,
            wrapDistL: 0,
            wrapDistR: 0,
            horizontalReference: indented
                ? PictureHorizontalReference.column
                : null,
            horizontalAlignment: indented ? alignment : null,
            horizontalAlignmentUsesParagraphIndent: indented,
          ),
        );
        WmlParagraph paragraph(
          String text, {
          bool newColumn = false,
          WmlIndent indent = const WmlIndent(),
        }) => WmlParagraph(
          properties: WmlParagraphProps(
            columnBreakBefore: newColumn,
            lineSpacingRule: WmlLineSpacingRule.exact,
            lineSpacing: 18,
            spacingBefore: 0,
            spacingAfter: 0,
            indent: indent,
          ),
          inlines: [WmlRun(text: text)],
        );
        final host = paragraph(
          'Owner',
          newColumn: true,
          indent: indented
              ? const WmlIndent(left: 20, right: 30, firstLine: 10)
              : const WmlIndent(),
        );
        host.inlines.add(
          WmlRun(
            text: '',
            inlineVisual: WmlVisual(visual: visual),
          ),
        );
        final template = WmlDocument(
          sections: [
            WmlSection(
              pageSize: const WmlPageSize(width: 480, height: 228),
              margins: const WmlPageMargins(
                left: 30,
                right: 30,
                top: 24,
                bottom: 38,
              ),
              columnCount: 2,
              textColumns: const [
                (relativeWidth: 160, startIndent: 0.0, endIndent: 20.0),
                (relativeWidth: 260, startIndent: 0.0, endIndent: 0.0),
              ],
              balanceColumns: false,
              blocks: [paragraph('First'), host, paragraph('Following')],
            ),
          ],
        );
        late final WmlDocument docxSource;
        if (!indented) {
          final package = WordSerializer().write(template);
          final part = package.getPart('/word/document.xml')!;
          final xml = part.readText();
          final pattern = RegExp(
            r'<wp:positionH relativeFrom="[^"]+"><wp:posOffset>([^<]+)</wp:posOffset>',
          );
          expect(pattern.allMatches(xml), hasLength(1));
          part.writeText(
            xml.replaceFirstMapped(pattern, (match) {
              final position = alignment == null
                  ? '<wp:posOffset>${match[1]}</wp:posOffset>'
                  : '<wp:align>${alignment.name}</wp:align>';
              return '<wp:positionH relativeFrom="column">$position';
            }),
          );
          docxSource = WordDeserializer().read(package);
        }
        final odt = OdtDocumentWriter.writeBytes(
          indented ? template : docxSource,
        );
        final odtSource = await OdtDocumentReader.readBytes(odt);
        final docx = WordSerializer().writeBytes(odtSource);
        for (final (source, usesIndent) in [
          if (!indented) (docxSource, false),
          (WordDeserializer().readBytes(docx), false),
          (odtSource, indented),
          (
            await OdtDocumentReader.readBytes(
              OdtDocumentWriter.writeBytes(odtSource),
            ),
            indented,
          ),
        ]) {
          final owner = source.paragraphs.elementAt(1);
          final image = owner.inlines
              .whereType<WmlRun>()
              .map((run) => run.paragraphAnchoredPicture)
              .nonNulls
              .single
              .visual;
          expect(
            image.picture.horizontalReference,
            PictureHorizontalReference.column,
          );
          expect(image.picture.horizontalAlignment, alignment);
          expect(
            image.picture.horizontalAlignmentUsesParagraphIndent,
            usesIndent,
          );
          final page = WordLayoutEngine(font: null).layout(source).pages.single;
          final box = page.frames.single;
          final leftIndent = usesIndent ? 20 : 0;
          final x = switch (alignment) {
            PictureHorizontalAlignment.left ||
            PictureHorizontalAlignment.inside => 190 + leftIndent,
            PictureHorizontalAlignment.center => usesIndent ? 290 : 295,
            PictureHorizontalAlignment.right ||
            PictureHorizontalAlignment.outside => usesIndent ? 370 : 400,
            null => 190 + offset + (indented ? 20 : 0),
          };
          expect((box.x, box.y, box.width, box.height), (x, 66, 50, 36));
          expect(box.pictureHorizontalOffsetOrigin, 190 + leftIndent);
          if (alignment == null) {
            expect(image.offsetX, offset + (indented && !usesIndent ? 20 : 0));
          }
          image.width = 70;
          final resized = WordLayoutEngine(
            font: null,
          ).layout(source).pages.single.frames.single;
          expect(
            resized.x,
            x -
                switch (alignment) {
                  PictureHorizontalAlignment.center => 10,
                  PictureHorizontalAlignment.right ||
                  PictureHorizontalAlignment.outside => 20,
                  _ => 0,
                },
          );
          image.width = 50;
        }

        final prefix =
            Platform.environment['CRISP_WRITER_COLUMN_PICTURE_FIXTURE'];
        if (prefix != null) {
          final stem = '$prefix-$label';
          File('$stem.odt').writeAsBytesSync(odt);
          if (!indented || alignment == null) {
            File('$stem.docx').writeAsBytesSync(docx);
          }
          final font = SfntFont.parse(
            File(
              '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
            ).readAsBytesSync(),
          );
          File('$stem-crisp.pdf').writeAsBytesSync(
            OfficePdfExport.word(indented ? odtSource : docxSource, font: font),
          );
        }

        final source = indented ? odtSource : docxSource;
        final owner = source.paragraphs.elementAt(1);
        owner.properties.columnBreakBefore = false;
        owner.inlines.removeWhere(
          (inline) => inline is WmlBreak && inline.type == WmlBreakType.column,
        );
        final moved = WordLayoutEngine(
          font: null,
        ).layout(source).pages.single.frames.single;
        expect(moved.pictureHorizontalOffsetOrigin, indented ? 50 : 30);
        expect(moved.x, switch (alignment) {
          PictureHorizontalAlignment.left ||
          PictureHorizontalAlignment.inside => indented ? 50 : 30,
          PictureHorizontalAlignment.center => indented ? 70 : 75,
          PictureHorizontalAlignment.right ||
          PictureHorizontalAlignment.outside => indented ? 90 : 120,
          null => (indented ? 50 : 30) + offset,
        });
      },
    );
  }

  test(
    'a foreground column alignment follows the drawing across a break inside its paragraph',
    () async {
      final image = WmlVisual(
        visual: OfficeVisual(
          kind: OfficeVisualKind.picture,
          width: 40,
          height: 24,
          offsetY: 72,
          imageBytes: _png,
          picture: PictureAdjust(
            wrap: PictureWrap.inFront,
            horizontalReference: PictureHorizontalReference.column,
            horizontalAlignment: PictureHorizontalAlignment.center,
          ),
        ),
      );
      final paragraph = WmlParagraph(
        inlines: [
          WmlRun(text: 'First'),
          WmlBreak(WmlBreakType.column),
          WmlRun(text: 'Next'),
          WmlRun(text: '', inlineVisual: image),
        ],
      );
      final source = WmlDocument(
        sections: [
          WmlSection(
            pageSize: const WmlPageSize(width: 480, height: 228),
            margins: const WmlPageMargins(
              left: 30,
              right: 30,
              top: 24,
              bottom: 38,
            ),
            columnCount: 2,
            columnSpace: 20,
            balanceColumns: false,
            blocks: [paragraph],
          ),
        ],
      );
      for (final document in [
        source,
        WordDeserializer().readBytes(WordSerializer().writeBytes(source)),
        await OdtDocumentReader.readBytes(OdtDocumentWriter.writeBytes(source)),
      ]) {
        final page = WordLayoutEngine(font: null).layout(document).pages.single;
        expect(page.lines.map((line) => (line.text, line.x)), [
          ('First', 30),
          ('Next', 250),
        ]);
        final box = page.frames.single;
        expect(
          (box.x, box.y, box.pictureHorizontalOffsetOrigin),
          (330, 72, 250),
        );
      }
    },
  );

  for (final (reference, wrap, expectedY, alignment) in [
    (PictureVerticalReference.page, PictureWrap.square, 73.0, null),
    (PictureVerticalReference.margin, PictureWrap.square, 73.0, null),
    (PictureVerticalReference.margin, PictureWrap.topAndBottom, 73.0, null),
    (PictureVerticalReference.margin, PictureWrap.inFront, 73.0, null),
    (PictureVerticalReference.margin, PictureWrap.behind, 14.0, null),
    (
      PictureVerticalReference.page,
      PictureWrap.square,
      0.0,
      PictureVerticalAlignment.top,
    ),
    (
      PictureVerticalReference.page,
      PictureWrap.inFront,
      96.0,
      PictureVerticalAlignment.center,
    ),
    (
      PictureVerticalReference.page,
      PictureWrap.square,
      192.0,
      PictureVerticalAlignment.bottom,
    ),
    (
      PictureVerticalReference.margin,
      PictureWrap.square,
      24.0,
      PictureVerticalAlignment.top,
    ),
    (
      PictureVerticalReference.margin,
      PictureWrap.behind,
      89.0,
      PictureVerticalAlignment.center,
    ),
    (
      PictureVerticalReference.margin,
      PictureWrap.square,
      154.0,
      PictureVerticalAlignment.bottom,
    ),
  ]) {
    test(
      'a ${reference.name}-relative vertical ${alignment?.name ?? 'offset'} survives ${wrap.name}',
      () async {
        final absolute =
            wrap == PictureWrap.inFront || wrap == PictureWrap.behind;
        final alignBothAxes =
            alignment == PictureVerticalAlignment.center &&
            reference == PictureVerticalReference.margin;
        final x = alignment == null
            ? 254.0
            : alignBothAxes
            ? 400.0
            : 360.0;
        final offsetY =
            expectedY - (reference == PictureVerticalReference.margin ? 24 : 0);
        final visual = OfficeVisual(
          kind: OfficeVisualKind.picture,
          width: 50,
          height: 36,
          offsetX: absolute ? x : x - 250,
          offsetY: offsetY,
          imageBytes: PngBytes.rgba(
            width: 50,
            height: 36,
            plot: (x, y, rgba) {
              rgba[0] = 68;
              rgba[1] = 175;
              rgba[2] = 213;
              rgba[3] = 255;
            },
          ),
          picture: PictureAdjust(
            wrap: wrap,
            wrapDistL: 0,
            wrapDistR: 4,
            wrapDistT: alignment == null ? 0 : 3,
            wrapDistB: alignment == null ? 0 : 4,
          ),
        );
        WmlParagraph paragraph(String text, {bool newColumn = false}) =>
            WmlParagraph(
              properties: WmlParagraphProps(
                columnBreakBefore: newColumn,
                lineSpacingRule: WmlLineSpacingRule.exact,
                lineSpacing: 18,
                spacingBefore: 0,
                spacingAfter: 0,
              ),
              inlines: [WmlRun(text: text)],
            );
        final host = paragraph('Owner');
        host.inlines.add(
          WmlRun(
            text: '',
            inlineVisual: WmlVisual(visual: visual),
          ),
        );
        final document = WmlDocument(
          sections: [
            WmlSection(
              pageSize: const WmlPageSize(width: 480, height: 228),
              margins: WmlPageMargins(
                left: 30,
                right: 30,
                top: 24,
                bottom: alignment == null ? 24 : 38,
              ),
              columnCount: 2,
              columnSpace: 20,
              balanceColumns: false,
              blocks: [
                paragraph('First'),
                paragraph('Lead', newColumn: true),
                host,
                paragraph('Following'),
                paragraph('Last'),
              ],
            ),
          ],
        );

        final package = WordSerializer().write(document);
        final part = package.getPart('/word/document.xml')!;
        final xml = part.readText();
        final original =
            'wp:positionV relativeFrom="${absolute ? 'page' : 'paragraph'}"';
        expect(xml, contains(original));
        var positionedXml = xml.replaceFirst(
          original,
          'wp:positionV relativeFrom="${reference.name}"',
        );
        if (alignBothAxes) {
          positionedXml = positionedXml.replaceFirst(
            RegExp(
              r'<wp:positionH relativeFrom="page"><wp:posOffset>[^<]+</wp:posOffset>',
            ),
            '<wp:positionH relativeFrom="margin"><wp:align>right</wp:align>',
          );
        }
        part.writeText(
          alignment == null
              ? positionedXml
              : positionedXml.replaceFirstMapped(
                  RegExp(
                    r'(<wp:positionV[^>]*>)<wp:posOffset>[^<]+</wp:posOffset>',
                  ),
                  (match) =>
                      '${match[1]}<wp:align>${alignment.name}</wp:align>',
                ),
        );

        final imported = WordDeserializer().read(package);
        final odt = OdtDocumentWriter.writeBytes(imported);
        final odtDocument = await OdtDocumentReader.readBytes(odt);
        final docx = WordSerializer().writeBytes(odtDocument);

        final odtEdgeShift = switch (alignment) {
          PictureVerticalAlignment.top => 3,
          PictureVerticalAlignment.bottom => -4,
          _ => 0,
        };
        for (final (reopened, isOdt) in [
          (imported, false),
          (odtDocument, true),
          (
            await OdtDocumentReader.readBytes(
              OdtDocumentWriter.writeBytes(odtDocument),
            ),
            true,
          ),
          (WordDeserializer().readBytes(docx), false),
        ]) {
          final y = expectedY + (isOdt ? odtEdgeShift : 0);
          final owner = reopened.paragraphs.elementAt(2);
          expect(owner.text, 'Owner');
          final picture = owner.inlines
              .whereType<WmlRun>()
              .map((run) => run.paragraphAnchoredPicture)
              .nonNulls
              .single
              .visual;
          expect(picture.picture.verticalReference, reference);
          expect(picture.picture.wrap, wrap);
          expect(picture.picture.verticalAlignment, alignment);
          expect(
            picture.picture.verticalAlignmentUsesWrapDistance,
            isOdt && alignment != null,
          );
          expect(
            picture.picture.horizontalAlignment,
            alignBothAxes ? PictureHorizontalAlignment.right : null,
          );
          expect(picture.offsetY, alignment == null ? offsetY : 0);
          final page = WordLayoutEngine(
            font: null,
          ).layout(reopened).pages.single;
          final box = page.frames.single;
          expect(box.visual, same(picture));
          expect(box.isParagraphAnchoredPicture, isTrue);
          expect((box.x, box.y, box.width, box.height), (x, y, 50, 36));
          if (alignment != null) {
            picture.height = 56;
            final resized = WordLayoutEngine(
              font: null,
            ).layout(reopened).pages.single.frames.single;
            expect(
              resized.y,
              y -
                  switch (alignment) {
                    PictureVerticalAlignment.top => 0,
                    PictureVerticalAlignment.center => 10,
                    PictureVerticalAlignment.bottom => 20,
                  },
            );
            picture.height = 36;
          } else if (wrap == PictureWrap.square) {
            expect(
              page.lines.singleWhere((line) => line.text == 'Last').x,
              308,
            );
          }
          if (wrap == PictureWrap.topAndBottom) {
            expect(
              page.lines.singleWhere((line) => line.text == 'Last').y,
              greaterThanOrEqualTo(109),
            );
          }
        }

        final prefix =
            Platform.environment['CRISP_WRITER_VERTICAL_PICTURE_FIXTURE'];
        if (prefix != null) {
          final stem =
              '$prefix-${reference.name}-${alignment?.name ?? wrap.name}';
          File('$stem.odt').writeAsBytesSync(odt);
          File('$stem.docx').writeAsBytesSync(docx);
          final font = SfntFont.parse(
            File(
              '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
            ).readAsBytesSync(),
          );
          File(
            '$stem-crisp.pdf',
          ).writeAsBytesSync(OfficePdfExport.word(imported, font: font));
          if (alignment != null) {
            File(
              '$stem-odt-crisp.pdf',
            ).writeAsBytesSync(OfficePdfExport.word(odtDocument, font: font));
          }
        }

        // Moving the paragraph to another page retains the same physical y.
        final lead = imported.paragraphs.elementAt(1);
        lead.properties
          ..columnBreakBefore = false
          ..pageBreakBefore = true;
        final moved = WordLayoutEngine(font: null).layout(imported).pages;
        expect(moved, hasLength(2));
        expect(moved.first.frames, isEmpty);
        expect(moved.last.frames.single.y, expectedY);

        final owner = imported.paragraphs.elementAt(2);
        WmlRunEdit.replaceRange(owner, 0, owner.text.length, '');
        final blankOwner = WordDeserializer().readBytes(
          WordSerializer().writeBytes(imported),
        );
        final blankBox = WordLayoutEngine(
          font: null,
        ).layout(blankOwner).pages.last.frames.single;
        expect(blankBox.y, expectedY);
        expect(blankBox.isParagraphAnchoredPicture, isTrue);

        // Extending a fixed picture into the bottom margin cannot push its anchor.
        final picture = blankBox.visual!;
        picture.picture.verticalAlignment = null;
        picture.offsetY =
            175 - (reference == PictureVerticalReference.margin ? 24 : 0);
        final overflow = WordLayoutEngine(font: null).layout(blankOwner).pages;
        expect(overflow, hasLength(2));
        expect(overflow.last.frames.single.y, 175);
      },
    );
  }

  for (final (label, wrap, offset, alignment, expectedY) in [
    ('down', PictureWrap.behind, 7.0, null, 67.0),
    ('up', PictureWrap.inFront, -7.0, null, 53.0),
    ('top', PictureWrap.behind, 0.0, PictureVerticalAlignment.top, 60.0),
    ('center', PictureWrap.inFront, 0.0, PictureVerticalAlignment.center, 42.0),
    ('bottom', PictureWrap.behind, 0.0, PictureVerticalAlignment.bottom, 24.0),
  ]) {
    test(
      'a line-relative picture retains $label placement and paragraph ownership',
      () async {
        final picture = WmlVisual(
          visual: OfficeVisual(
            kind: OfficeVisualKind.picture,
            width: 50,
            height: 36,
            imageBytes: PngBytes.rgba(
              width: 50,
              height: 36,
              plot: (x, y, rgba) {
                rgba[0] = 68;
                rgba[1] = 175;
                rgba[2] = 213;
                rgba[3] = 255;
              },
            ),
            picture: PictureAdjust(
              wrap: wrap,
              horizontalReference: PictureHorizontalReference.margin,
              horizontalAlignment: PictureHorizontalAlignment.right,
            ),
          ),
        );
        WmlParagraph paragraph(String text, {bool newColumn = false}) =>
            WmlParagraph(
              properties: WmlParagraphProps(
                columnBreakBefore: newColumn,
                lineSpacingRule: WmlLineSpacingRule.exact,
                lineSpacing: 18,
                spacingBefore: 0,
                spacingAfter: 0,
              ),
              inlines: [WmlRun(text: text)],
            );
        final host = paragraph('Owner\nBefore');
        host.inlines.add(WmlRun(text: '', inlineVisual: picture));
        final document = WmlDocument(
          sections: [
            WmlSection(
              pageSize: const WmlPageSize(width: 480, height: 228),
              margins: const WmlPageMargins(
                left: 30,
                right: 30,
                top: 24,
                bottom: 38,
              ),
              columnCount: 2,
              columnSpace: 20,
              balanceColumns: false,
              blocks: [
                paragraph('First'),
                paragraph('Lead', newColumn: true),
                host,
                paragraph('Following'),
              ],
            ),
          ],
        );
        final package = WordSerializer().write(document);
        final part = package.getPart('/word/document.xml')!;
        final xml = part.readText();
        final sourcePosition =
            '<wp:positionV relativeFrom="page"><wp:posOffset>0</wp:posOffset>';
        expect(xml, contains(sourcePosition));
        final position = alignment == null
            ? '<wp:posOffset>${(offset * 12700).round()}</wp:posOffset>'
            : '<wp:align>${alignment.name}</wp:align>';
        part.writeText(
          xml.replaceFirst(
            sourcePosition,
            '<wp:positionV relativeFrom="line">$position',
          ),
        );
        final imported = WordDeserializer().read(package);
        final odt = OdtDocumentWriter.writeBytes(imported);
        final odtDocument = await OdtDocumentReader.readBytes(odt);
        final docx = WordSerializer().writeBytes(odtDocument);

        for (final source in [
          imported,
          odtDocument,
          await OdtDocumentReader.readBytes(
            OdtDocumentWriter.writeBytes(odtDocument),
          ),
          WordDeserializer().readBytes(docx),
        ]) {
          final owner = source.paragraphs.elementAt(2);
          expect(owner.text, 'Owner\nBefore');
          final anchor = owner.inlines.whereType<WmlRun>().last;
          final visual = anchor.paragraphAnchoredPicture!.visual;
          expect(anchor.text, isEmpty);
          expect(visual.picture.wrap, wrap);
          expect(
            visual.picture.verticalReference,
            PictureVerticalReference.line,
          );
          expect(visual.picture.verticalAlignment, alignment);
          expect(visual.offsetY, offset);
          final page = WordLayoutEngine(font: null).layout(source).pages.single;
          expect(page.lines.map((line) => (line.text, line.y)), [
            ('First', 24),
            ('Lead', 24),
            ('Owner', 42),
            ('Before', 60),
            ('Following', 78),
          ]);
          final box = page.frames.single;
          expect(box.visual, same(visual));
          expect(box.isParagraphAnchoredPicture, isTrue);
          expect(
            (box.x, box.y, box.width, box.height),
            (400, expectedY, 50, 36),
          );
        }

        final prefix =
            Platform.environment['CRISP_WRITER_LINE_PICTURE_FIXTURE'];
        if (prefix != null) {
          final stem = '$prefix-$label';
          File('$stem.odt').writeAsBytesSync(odt);
          File('$stem.docx').writeAsBytesSync(docx);
          final font = SfntFont.parse(
            File(
              '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
            ).readAsBytesSync(),
          );
          File(
            '$stem-crisp.pdf',
          ).writeAsBytesSync(OfficePdfExport.word(imported, font: font));
        }
      },
    );
  }

  for (final (label, characterRelative, mirroredOffset) in [
    ('line', false, false),
    ('character', true, false),
    ('mirrored character', true, true),
  ]) {
    test(
      '$label anchors follow soft wraps, edited text, and automatic page breaks',
      () {
        final picture = WmlVisual(
          visual: OfficeVisual(
            kind: OfficeVisualKind.picture,
            width: 30,
            height: 24,
            offsetX: characterRelative ? 8 : 140,
            offsetY: 3,
            picture: PictureAdjust(
              wrap: PictureWrap.inFront,
              horizontalReference: characterRelative
                  ? PictureHorizontalReference.character
                  : null,
              verticalReference: PictureVerticalReference.line,
              horizontalOffsetFromInside: mirroredOffset,
            ),
          ),
        );
        final before = WmlRun(text: List.filled(22, 'alpha ').join());
        final paragraph = WmlParagraph(
          properties: WmlParagraphProps(
            lineSpacingRule: WmlLineSpacingRule.exact,
            lineSpacing: 18,
            widowControl: false,
          ),
          inlines: [
            before,
            WmlRun(text: '', inlineVisual: picture),
            WmlRun(text: 'Marker'),
          ],
        );
        final document = WmlDocument(
          sections: [
            WmlSection(
              pageSize: const WmlPageSize(width: 216, height: 102),
              margins: const WmlPageMargins(
                left: 30,
                right: 30,
                top: 24,
                bottom: 24,
              ),
              blocks: [paragraph],
            ),
          ],
        );
        void checkPlacement({required bool continued}) {
          final pages = WordLayoutEngine(font: null).layout(document).pages;
          final page = pages.singleWhere((page) => page.frames.isNotEmpty);
          final line = pages
              .expand((page) => page.lines)
              .singleWhere((line) => line.text.contains('Marker'));
          expect(page.index, line.pageIndex);
          expect(page.index > 0, continued);
          expect(page.frames.single.y, line.y + 3);
          if (characterRelative) {
            final glyph = line.glyphs.singleWhere(
              (glyph) =>
                  glyph.glyph.logicalIndex == paragraph.text.indexOf('Marker'),
            );
            if (mirroredOffset && continued) expect(page.index, 1);
            final dx = mirroredOffset && page.index.isOdd ? -38 : 8;
            expect(
              page.frames.single.x,
              closeTo(glyph.x - glyph.paintDx + dx, 1e-8),
            );
          }
        }

        checkPlacement(continued: true);
        WmlRunEdit.replaceRange(paragraph, 0, before.text.length, 'Start ');
        checkPlacement(continued: false);
        expect(paragraph.text, 'Start Marker');
      },
    );
  }

  test(
    'line anchors on opposite sides of an authored page break stay separate',
    () async {
      WmlRun drawing(double offset) => WmlRun(
        text: '',
        inlineVisual: WmlVisual(
          visual: OfficeVisual(
            kind: OfficeVisualKind.picture,
            width: 30,
            height: 24,
            offsetY: offset,
            imageBytes: _png,
            picture: PictureAdjust(
              wrap: PictureWrap.inFront,
              verticalReference: PictureVerticalReference.line,
            ),
          ),
        ),
      );
      final document = WmlDocument(
        sections: [
          WmlSection(
            blocks: [
              WmlParagraph(
                inlines: [
                  drawing(3),
                  WmlBreak(WmlBreakType.page),
                  drawing(5),
                  WmlBreak(WmlBreakType.page),
                  drawing(7),
                ],
              ),
            ],
          ),
        ],
      );
      for (final source in [
        document,
        WordDeserializer().readBytes(WordSerializer().writeBytes(document)),
        await OdtDocumentReader.readBytes(
          OdtDocumentWriter.writeBytes(document),
        ),
      ]) {
        final pages = WordLayoutEngine(font: null).layout(source).pages;
        expect(pages, hasLength(3));
        for (final (index, page) in pages.indexed) {
          expect(page.frames.single.y, page.lines.single.y + 3 + index * 2);
        }
      }
    },
  );

  for (final (label, dx, vertical, expectedY, alignment) in [
    ('right', 40.0, PictureVerticalReference.line, 67.0, null),
    ('left', -42.0, PictureVerticalReference.line, 67.0, null),
    ('page', 40.0, PictureVerticalReference.page, 24.0, null),
    ('margin', 40.0, PictureVerticalReference.margin, 72.0, null),
    for (final alignment in [
      PictureHorizontalAlignment.left,
      PictureHorizontalAlignment.center,
      PictureHorizontalAlignment.right,
    ])
      (
        'align-${alignment.name}',
        0.0,
        PictureVerticalReference.line,
        67.0,
        alignment,
      ),
  ]) {
    test('character picture $label survives DOCX and ODT', () async {
      final picture = WmlVisual(
        visual: OfficeVisual(
          kind: OfficeVisualKind.picture,
          width: 50,
          height: 36,
          offsetX: dx,
          offsetY: switch (vertical) {
            PictureVerticalReference.line ||
            PictureVerticalReference.paragraph => 7,
            PictureVerticalReference.page => expectedY,
            PictureVerticalReference.margin => expectedY - 24,
          },
          imageBytes: PngBytes.rgba(
            width: 50,
            height: 36,
            plot: (x, y, rgba) {
              rgba[0] = 68;
              rgba[1] = 175;
              rgba[2] = 213;
              rgba[3] = 255;
            },
          ),
          picture: PictureAdjust(
            wrap: dx < 0 || alignment == PictureHorizontalAlignment.right
                ? PictureWrap.behind
                : PictureWrap.inFront,
            verticalReference: vertical,
            horizontalAlignment: alignment,
          ),
        ),
      );
      WmlParagraph paragraph(String text, {bool newColumn = false}) =>
          WmlParagraph(
            properties: WmlParagraphProps(
              columnBreakBefore: newColumn,
              lineSpacingRule: WmlLineSpacingRule.exact,
              lineSpacing: 18,
              spacingBefore: 0,
              spacingAfter: 0,
            ),
            inlines: [WmlRun(text: text)],
          );
      final host = paragraph('Owner\nBefore');
      host.inlines.addAll([
        WmlRun(text: '', inlineVisual: picture),
        WmlRun(text: 'After'),
      ]);
      final document = WmlDocument(
        sections: [
          WmlSection(
            pageSize: const WmlPageSize(width: 480, height: 228),
            margins: const WmlPageMargins(
              left: 30,
              right: 30,
              top: 24,
              bottom: 38,
            ),
            columnCount: 2,
            columnSpace: 20,
            balanceColumns: false,
            blocks: [
              paragraph('First'),
              paragraph('Lead', newColumn: true),
              host,
              paragraph('Following'),
            ],
          ),
        ],
      );
      final package = WordSerializer().write(document);
      final part = package.getPart('/word/document.xml')!;
      final xml = part.readText();
      expect(xml, contains('wp:positionH relativeFrom="page"'));
      part.writeText(
        xml.replaceFirst(
          'wp:positionH relativeFrom="page"',
          'wp:positionH relativeFrom="character"',
        ),
      );
      final imported = WordDeserializer().read(package);
      final odt = OdtDocumentWriter.writeBytes(imported);
      final odtDocument = await OdtDocumentReader.readBytes(odt);
      final docx = WordSerializer().writeBytes(odtDocument);

      double checkPlacement(WmlDocument source, String prefix) {
        final owner = source.paragraphs.elementAt(2);
        expect(owner.text, '${prefix}After');
        final draw = owner.inlines
            .whereType<WmlRun>()
            .map((run) => run.paragraphAnchoredPicture)
            .nonNulls
            .single
            .visual;
        expect(
          draw.picture.horizontalReference,
          PictureHorizontalReference.character,
        );
        expect(
          draw.picture.verticalReference,
          vertical == PictureVerticalReference.page ? null : vertical,
        );
        expect(draw.offsetX, dx);
        expect(draw.picture.horizontalAlignment, alignment);
        final page = WordLayoutEngine(font: null).layout(source).pages.single;
        final anchorGlyph = page.lines
            .where((line) => identical(line.sourceParagraph, owner))
            .expand((line) => line.glyphs)
            .singleWhere((glyph) => glyph.glyph.logicalIndex == prefix.length);
        final box = page.frames.single;
        expect(box.visual, same(draw));
        final shift = switch (alignment) {
          PictureHorizontalAlignment.center => -box.width / 2,
          PictureHorizontalAlignment.right => -box.width,
          _ => dx,
        };
        expect(
          box.x,
          closeTo(anchorGlyph.x - anchorGlyph.paintDx + shift, 1e-8),
        );
        expect(
          box.pictureHorizontalOffsetOrigin,
          closeTo(anchorGlyph.x - anchorGlyph.paintDx, 1e-8),
        );
        expect(box.y, expectedY);
        return box.x;
      }

      for (final source in [
        imported,
        odtDocument,
        await OdtDocumentReader.readBytes(
          OdtDocumentWriter.writeBytes(odtDocument),
        ),
        WordDeserializer().readBytes(docx),
      ]) {
        checkPlacement(source, 'Owner\nBefore');
      }

      final prefix =
          Platform.environment['CRISP_WRITER_CHARACTER_PICTURE_FIXTURE'];
      if (prefix != null) {
        final stem = '$prefix-$label';
        File('$stem.odt').writeAsBytesSync(odt);
        File('$stem.docx').writeAsBytesSync(docx);
        final font = SfntFont.parse(
          File(
            '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
          ).readAsBytesSync(),
        );
        File(
          '$stem-crisp.pdf',
        ).writeAsBytesSync(OfficePdfExport.word(imported, font: font));
      }

      final priorX = checkPlacement(imported, 'Owner\nBefore');
      final owner = imported.paragraphs.elementAt(2);
      WmlRunEdit.replaceRange(
        owner,
        'Owner\n'.length,
        'Owner\n'.length,
        'More ',
      );
      final editedX = checkPlacement(imported, 'Owner\nMore Before');
      expect(editedX, greaterThan(priorX));
    });
  }

  for (final mirroredOffset in [false, true]) {
    final label = mirroredOffset ? 'mirrored offset' : 'fixed offset';
    test('a character picture uses the leading RTL edge with a $label', () {
      final picture = WmlVisual(
        visual: OfficeVisual(
          kind: OfficeVisualKind.picture,
          width: 30,
          height: 24,
          offsetX: -42,
          picture: PictureAdjust(
            wrap: PictureWrap.behind,
            horizontalReference: PictureHorizontalReference.character,
            horizontalOffsetFromInside: mirroredOffset,
            verticalReference: PictureVerticalReference.line,
          ),
        ),
      );
      final paragraph = WmlParagraph(
        properties: WmlParagraphProps(
          rightToLeft: true,
          pageBreakBefore: mirroredOffset,
          lineSpacingRule: WmlLineSpacingRule.exact,
          lineSpacing: 18,
        ),
        inlines: [
          WmlRun(text: 'אבגד'),
          WmlRun(text: '', inlineVisual: picture),
          WmlRun(text: 'הוז'),
        ],
      );
      final document = WmlDocument(
        sections: [
          WmlSection(
            blocks: [
              if (mirroredOffset)
                WmlParagraph(inlines: [WmlRun(text: 'First page')]),
              paragraph,
            ],
          ),
        ],
      );
      final page = WordLayoutEngine(font: null).layout(document).pages.last;
      final line = page.lines.single;
      final glyph = line.glyphs.singleWhere(
        (glyph) => glyph.glyph.logicalIndex == 4,
      );
      expect(glyph.glyph.level.isOdd, isTrue);
      expect(
        page.frames.single.x,
        closeTo(
          glyph.x - glyph.paintDx + glyph.advance + (mirroredOffset ? 12 : -42),
          1e-8,
        ),
      );
      expect(page.frames.single.y, line.y);
    });
  }

  for (final (label, followsText, foreground, horizontal, vertical, expectedX)
      in [
        ('character-page', true, true, null, null, 260.0),
        (
          'character-margin',
          true,
          false,
          PictureHorizontalReference.margin,
          PictureVerticalReference.margin,
          290.0,
        ),
        (
          'character-binding',
          true,
          true,
          PictureHorizontalReference.insideMargin,
          PictureVerticalReference.page,
          440.0,
        ),
        ('paragraph-page', false, true, null, null, 260.0),
      ]) {
    test('a $label picture keeps its anchor page and position', () async {
      final image = PngBytes.rgba(
        width: 40,
        height: 24,
        plot: (x, y, rgba) {
          rgba[0] = 68;
          rgba[1] = 175;
          rgba[2] = 213;
          rgba[3] = 255;
        },
      );
      final prefixText = List.filled(126, 'Before ').join();
      final document = WmlDocument(
        sections: [
          WmlSection(
            pageSize: const WmlPageSize(width: 480, height: 228),
            margins: const WmlPageMargins(
              left: 30,
              right: 48,
              top: 24,
              bottom: 38,
            ),
            blocks: [
              WmlParagraph(
                properties: WmlParagraphProps(
                  lineSpacingRule: WmlLineSpacingRule.exact,
                  lineSpacing: 18,
                  widowControl: false,
                  spacingBefore: 0,
                  spacingAfter: 0,
                ),
                inlines: [
                  WmlRun(text: prefixText),
                  WmlRun(
                    inlineVisual: WmlVisual(
                      visual: OfficeVisual(
                        kind: OfficeVisualKind.picture,
                        width: 40,
                        height: 24,
                        imageBytes: image,
                        offsetX:
                            horizontal ==
                                PictureHorizontalReference.insideMargin
                            ? 0
                            : 260,
                        offsetY: vertical == PictureVerticalReference.margin
                            ? 28
                            : 52,
                        picture: PictureAdjust(
                          wrap: foreground
                              ? PictureWrap.inFront
                              : PictureWrap.behind,
                          anchorToCharacter: followsText,
                          horizontalReference: horizontal,
                          horizontalAlignment:
                              horizontal ==
                                  PictureHorizontalReference.insideMargin
                              ? PictureHorizontalAlignment.inside
                              : null,
                          verticalReference: vertical,
                        ),
                      ),
                    ),
                    text: '',
                  ),
                  WmlRun(text: 'Anchor'),
                ],
              ),
            ],
          ),
        ],
      );
      final odt = OdtDocumentWriter.writeBytes(document);
      final opened = await OdtDocumentReader.readBytes(odt);
      final docx = WordSerializer().writeBytes(opened);
      final docxDocument = WordDeserializer().readBytes(docx);
      for (final (source, characterAnchor) in [
        (document, followsText),
        (opened, followsText),
        (
          await OdtDocumentReader.readBytes(
            OdtDocumentWriter.writeBytes(opened),
          ),
          followsText,
        ),
        (docxDocument, true),
        (
          await OdtDocumentReader.readBytes(
            OdtDocumentWriter.writeBytes(docxDocument),
          ),
          true,
        ),
      ]) {
        final pages = WordLayoutEngine(font: null).layout(source).pages;
        expect(pages, hasLength(2));
        final anchor = pages.last.lines.singleWhere(
          (line) => line.text.endsWith('Anchor'),
        );
        expect(anchor.pageIndex, 1);
        expect(pages[followsText ? 0 : 1].frames, isEmpty);
        final picture = pages[followsText ? 1 : 0].frames.single;
        expect(picture.visual!.picture.anchorToCharacter, characterAnchor);
        expect(picture.visual!.picture.horizontalReference, horizontal);
        expect(
          (picture.x, picture.y, picture.width, picture.height),
          (expectedX, 52, 40, 24),
        );
      }

      final prefix =
          Platform.environment['CRISP_WRITER_PAGE_CHARACTER_FIXTURE'];
      if (prefix != null) {
        final stem = '$prefix-$label';
        File('$stem.odt').writeAsBytesSync(odt);
        File('$stem.docx').writeAsBytesSync(docx);
        final font = SfntFont.parse(
          File(
            '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
          ).readAsBytesSync(),
        );
        File(
          '$stem-crisp.pdf',
        ).writeAsBytesSync(OfficePdfExport.word(opened, font: font));
      }

      final owner = opened.paragraphs.single;
      WmlRunEdit.replaceRange(owner, 0, prefixText.length, 'Short ');
      final page = WordLayoutEngine(font: null).layout(opened).pages.single;
      expect(page.lines.single.text, 'Short Anchor');
      expect(
        page.frames.single.x,
        horizontal == PictureHorizontalReference.insideMargin ? 0 : expectedX,
      );
      expect(page.frames.single.y, 52);
    });
  }

  for (final (label, wrap, largeText, exact, clearsPicture) in [
    ('square', PictureWrap.square, 'Tall', false, false),
    ('tight', PictureWrap.tight, 'Tall', false, false),
    ('through', PictureWrap.through, 'Tall', false, false),
    ('wide-word', PictureWrap.square, 'WIDEWORD', false, true),
    ('top-bottom', PictureWrap.topAndBottom, 'Tall', false, true),
    ('exact', PictureWrap.square, 'Tall', true, false),
  ]) {
    test('$label wrapping uses the following row’s measured height', () async {
      final visual = OfficeVisual(
        kind: OfficeVisualKind.picture,
        width: 60,
        height: 24,
        offsetY: 30,
        imageBytes: PngBytes.rgba(
          width: 60,
          height: 24,
          plot: (x, y, rgba) {
            rgba[0] = 68;
            rgba[1] = 175;
            rgba[2] = 213;
            rgba[3] = 255;
          },
        ),
        picture: PictureAdjust(
          wrap: wrap,
          verticalReference: PictureVerticalReference.line,
          wrapDistL: 0,
          wrapDistR: 6,
          wrapOutline: wrap == PictureWrap.tight || wrap == PictureWrap.through
              ? PictureWrapOutline(const [
                  (x: 0, y: 0),
                  (x: 21600, y: 0),
                  (x: 21600, y: 21600),
                  (x: 0, y: 21600),
                ])
              : null,
        ),
      );
      WmlRun run(String text, {int size = 22}) => WmlRun(
        text: text,
        properties: WmlRunProps(
          asciiFont: 'Liberation Sans',
          fontSizeHalfPoints: size,
        ),
      );
      final author = WmlDocument(
        sections: [
          WmlSection(
            pageSize: const WmlPageSize(width: 216, height: 228),
            margins: const WmlPageMargins(
              left: 30,
              right: 30,
              top: 24,
              bottom: 38,
            ),
            blocks: [
              WmlParagraph(
                properties: WmlParagraphProps(
                  lineSpacingRule: exact
                      ? WmlLineSpacingRule.exact
                      : WmlLineSpacingRule.auto,
                  lineSpacing: exact ? 13 : 1,
                  spacingBefore: 0,
                  spacingAfter: 0,
                ),
                inlines: [
                  WmlRun(
                    text: '',
                    inlineVisual: WmlVisual(visual: visual),
                  ),
                  run('Anchor\n'),
                  run(largeText, size: 44),
                  run('\nTail'),
                ],
              ),
            ],
          ),
        ],
      );
      final native = WordSerializer().writeBytes(author);
      final imported = WordDeserializer().readBytes(native);
      final odt = OdtDocumentWriter.writeBytes(imported);
      final opened = await OdtDocumentReader.readBytes(odt);
      final font = SfntFont.parse(
        File(
          '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
        ).readAsBytesSync(),
      );
      final engine = WordLayoutEngine(font: font);
      for (final source in [
        imported,
        opened,
        WordDeserializer().readBytes(WordSerializer().writeBytes(opened)),
      ]) {
        final page = engine.layout(source).pages.single;
        expect(page.lines.map((line) => line.text), [
          'Anchor',
          largeText,
          'Tail',
        ]);
        final [anchor, tall, tail] = page.lines;
        final picture = page.frames.single;
        expect(anchor.y, 24);
        expect((picture.x, picture.y), (30, 54));
        expect(tall.x, exact || clearsPicture ? 30 : closeTo(96, 0.02));
        expect(
          tall.y,
          clearsPicture
              ? closeTo(78, 0.02)
              : closeTo(anchor.y + anchor.height, 0.001),
        );
        expect(tall.height, exact ? 13 : closeTo(2 * anchor.height, 0.001));
        expect(tail.y, greaterThanOrEqualTo(tall.y + tall.height));
        expect(tail.x, clearsPicture ? 30 : closeTo(96, 0.02));
      }

      final fixture =
          Platform.environment['CRISP_WRITER_MEASURED_WRAP_FIXTURE'];
      if (fixture != null) {
        final stem = '$fixture-$label';
        File('$stem.docx').writeAsBytesSync(native);
        File('$stem.odt').writeAsBytesSync(odt);
        File(
          '$stem-crisp.pdf',
        ).writeAsBytesSync(OfficePdfExport.word(opened, font: font));
      }
    });
  }

  for (final (label, wrap, fromCharacter, verticalOffset) in [
    ('square', PictureWrap.square, false, 36.0),
    ('character', PictureWrap.square, true, 36.0),
    ('tight', PictureWrap.tight, false, 36.0),
    ('through', PictureWrap.through, false, 36.0),
    ('top-bottom', PictureWrap.topAndBottom, false, 36.0),
    ('owner-square', PictureWrap.square, false, 0.0),
    ('owner-tight', PictureWrap.tight, false, 0.0),
    ('owner-through', PictureWrap.through, false, 0.0),
    ('prior-square', PictureWrap.square, false, -18.0),
    ('prior-tight', PictureWrap.tight, false, -18.0),
    ('prior-through', PictureWrap.through, false, -18.0),
    ('prior-character', PictureWrap.square, true, -18.0),
  ]) {
    test('a line-positioned $label picture wraps text', () async {
      final anchor = WmlRun(
        text: '',
        inlineVisual: WmlVisual(
          visual: OfficeVisual(
            kind: OfficeVisualKind.picture,
            width: 60,
            height: 24,
            offsetY: verticalOffset,
            imageBytes: PngBytes.rgba(
              width: 60,
              height: 24,
              plot: (x, y, rgba) {
                rgba[0] = 68;
                rgba[1] = 175;
                rgba[2] = 213;
                rgba[3] = 255;
              },
            ),
            picture: PictureAdjust(
              wrap: wrap,
              horizontalReference: fromCharacter
                  ? PictureHorizontalReference.character
                  : null,
              verticalReference: PictureVerticalReference.line,
              wrapDistL: 0,
              wrapDistR: 6,
              wrapOutline:
                  wrap == PictureWrap.tight || wrap == PictureWrap.through
                  ? PictureWrapOutline(const [
                      (x: 0, y: 0),
                      (x: 21600, y: 0),
                      (x: 21600, y: 21600),
                      (x: 0, y: 21600),
                    ])
                  : null,
            ),
          ),
        ),
      );
      WmlParagraph paragraph(List<WmlRun> runs) => WmlParagraph(
        properties: WmlParagraphProps(
          lineSpacingRule: WmlLineSpacingRule.exact,
          lineSpacing: 18,
          spacingBefore: 0,
          spacingAfter: 0,
        ),
        inlines: runs,
      );
      final author = WmlDocument(
        sections: [
          WmlSection(
            pageSize: const WmlPageSize(width: 480, height: 240),
            margins: const WmlPageMargins(
              left: 30,
              right: 30,
              top: 24,
              bottom: 38,
            ),
            blocks: [
              paragraph([
                WmlRun(text: 'Lead\n'),
                anchor,
                WmlRun(text: 'Anchor\nNext\nAround\nClear\nTail'),
              ]),
              paragraph([WmlRun(text: 'Following')]),
            ],
          ),
        ],
      );
      final native = WordSerializer().writeBytes(author);
      final docxDocument = WordDeserializer().readBytes(native);
      final odt = OdtDocumentWriter.writeBytes(docxDocument);
      final opened = await OdtDocumentReader.readBytes(odt);
      final docx = WordSerializer().writeBytes(opened);
      final topBottom = wrap == PictureWrap.topAndBottom;
      final pictureY = 42 + verticalOffset;
      final reachesEarlier = verticalOffset < 0;
      final wrapsOwner = verticalOffset <= 0 && !fromCharacter;
      final wrapsFollowing = verticalOffset == 0;
      for (final source in [
        docxDocument,
        opened,
        await OdtDocumentReader.readBytes(OdtDocumentWriter.writeBytes(opened)),
        WordDeserializer().readBytes(docx),
      ]) {
        final page = WordLayoutEngine(font: null).layout(source).pages.single;
        final picture = page.frames.single;
        expect(
          (picture.x, picture.y, picture.width, picture.height),
          (30, pictureY, 60, 24),
        );
        expect(picture.isParagraphAnchoredPicture, isTrue);
        expect(picture.visual!.picture.wrap, wrap);
        expect(
          picture.visual!.picture.verticalReference,
          PictureVerticalReference.line,
        );
        if (fromCharacter) {
          expect(
            picture.visual!.picture.horizontalReference,
            PictureHorizontalReference.character,
          );
        }
        expect(page.lines.map((line) => (line.text, line.x, line.y)), [
          ('Lead', reachesEarlier ? 96 : 30, 24),
          ('Anchor', wrapsOwner ? 96 : 30, 42),
          ('Next', wrapsFollowing ? 96 : 30, 60),
          (
            'Around',
            topBottom || verticalOffset <= 0 ? 30 : 96,
            topBottom ? 102 : 78,
          ),
          (
            'Clear',
            topBottom || verticalOffset <= 0 ? 30 : 96,
            topBottom ? 120 : 96,
          ),
          ('Tail', 30, topBottom ? 138 : 114),
          ('Following', 30, topBottom ? 156 : 132),
        ]);
      }

      final prefix =
          Platform.environment['CRISP_WRITER_WRAPPED_LINE_PICTURE_FIXTURE'];
      if (prefix != null) {
        final stem = '$prefix-$label';
        File('$stem.odt').writeAsBytesSync(odt);
        File('$stem.docx').writeAsBytesSync(docx);
        final font = SfntFont.parse(
          File(
            '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
          ).readAsBytesSync(),
        );
        File(
          '$stem-crisp.pdf',
        ).writeAsBytesSync(OfficePdfExport.word(opened, font: font));
      }

      final owner = opened.paragraphs.first;
      WmlRunEdit.replaceRange(owner, 0, 0, 'Preface\n');
      final edited = WordLayoutEngine(font: null).layout(opened).pages.single;
      final editedY = pictureY + 18;
      expect((edited.frames.single.x, edited.frames.single.y), (30, editedY));
      expect(edited.lines.singleWhere((line) => line.text == 'Anchor').y, 60);
      final lead = edited.lines.singleWhere((line) => line.text == 'Lead');
      expect(lead.x, reachesEarlier ? 96 : 30);
      expect(lead.boxX, lead.x);
      expect(lead.boxWidth, reachesEarlier ? 354 : 420);
      owner.inlines.insertAll(0, [
        WmlRun(text: 'Earlier page'),
        WmlBreak(WmlBreakType.page),
      ]);
      final paginated = WordLayoutEngine(font: null).layout(opened).pages;
      expect(paginated, hasLength(2));
      expect(paginated.first.frames, isEmpty);
      expect(paginated.last.frames.single.y, editedY);
    });
  }

  for (final (label, wrap, fits) in [
    ('square', PictureWrap.square, true),
    ('tight', PictureWrap.tight, true),
    ('through', PictureWrap.through, true),
    ('needs another row', PictureWrap.square, false),
  ]) {
    test(
      'an upward $label float rebreaks earlier lines only within their rows',
      () async {
        final visual = OfficeVisual(
          kind: OfficeVisualKind.picture,
          width: 60,
          height: 24,
          offsetY: -53,
          imageBytes: PngBytes.rgba(
            width: 60,
            height: 24,
            plot: (x, y, rgba) {
              rgba[0] = 68;
              rgba[1] = 175;
              rgba[2] = 213;
              rgba[3] = 255;
            },
          ),
          picture: PictureAdjust(
            wrap: wrap,
            verticalReference: PictureVerticalReference.line,
            wrapDistL: 0,
            wrapDistR: 6,
            wrapOutline: wrap == PictureWrap.square
                ? null
                : PictureWrapOutline(const [
                    (x: 0, y: 0),
                    (x: 21600, y: 0),
                    (x: 21600, y: 21600),
                    (x: 0, y: 21600),
                  ]),
          ),
        );
        final prefix = fits
            ? 'One two three four five six seven eight'
            : 'One two three four five six\nSecond';
        final owner = WmlParagraph(
          properties: WmlParagraphProps(
            lineSpacingRule: WmlLineSpacingRule.exact,
            lineSpacing: 18,
            spacingBefore: 0,
            spacingAfter: 0,
          ),
          inlines: [
            WmlRun(text: '$prefix\n'),
            WmlRun(
              text: '',
              inlineVisual: WmlVisual(visual: visual),
            ),
            WmlRun(text: 'Anchor\nTail'),
          ],
        );
        final source = WmlDocument(
          sections: [
            WmlSection(
              pageSize: const WmlPageSize(width: 216, height: 228),
              margins: const WmlPageMargins(
                left: 30,
                right: 30,
                top: 24,
                bottom: 38,
              ),
              blocks: [owner],
            ),
          ],
        );
        final engine = WordLayoutEngine(font: null);
        visual.picture.wrap = PictureWrap.inFront;
        final original = engine
            .layout(source)
            .pages
            .single
            .lines
            .take(2)
            .map((line) => line.text)
            .toList();
        visual.picture.wrap = wrap;

        final imported = WordDeserializer().readBytes(
          WordSerializer().writeBytes(source),
        );
        final odt = OdtDocumentWriter.writeBytes(imported);
        final opened = await OdtDocumentReader.readBytes(odt);
        final docx = WordSerializer().writeBytes(opened);
        for (final document in [
          imported,
          opened,
          WordDeserializer().readBytes(docx),
        ]) {
          final page = engine.layout(document).pages.single;
          expect(page.lines.map((line) => line.y), [24, 42, 60, 78]);
          final earlier = page.lines.take(2).map((line) => line.text).toList();
          if (fits) {
            expect(earlier, isNot(original));
            expect(earlier.join(' '), prefix);
            expect(page.lines.first.x, 96);
            expect(page.lines.first.boxWidth, 90);
          } else {
            expect(earlier, original);
            expect(page.lines.first.x, 30);
          }
          expect(page.lines[2].text, 'Anchor');
          expect((page.frames.single.x, page.frames.single.y), (30, 7));
        }

        final fixture =
            Platform.environment['CRISP_WRITER_REBREAK_PRIOR_FIXTURE'];
        if (fixture != null && fits) {
          final stem = '$fixture-$label';
          File('$stem.odt').writeAsBytesSync(odt);
          File('$stem.docx').writeAsBytesSync(docx);
          final font = SfntFont.parse(
            File(
              '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
            ).readAsBytesSync(),
          );
          File(
            '$stem-crisp.pdf',
          ).writeAsBytesSync(OfficePdfExport.word(opened, font: font));
        }
      },
    );
  }

  for (final stable in [true, false]) {
    final label = stable ? 'redistributes' : 'retains';
    test(
      'an upward float $label earlier row heights without moving its anchor',
      () async {
        final visual = OfficeVisual(
          kind: OfficeVisualKind.picture,
          width: 60,
          height: 24,
          imageBytes: PngBytes.rgba(
            width: 60,
            height: 24,
            plot: (x, y, rgba) {
              rgba[0] = 68;
              rgba[1] = 175;
              rgba[2] = 213;
              rgba[3] = 255;
            },
          ),
          picture: PictureAdjust(
            wrap: PictureWrap.inFront,
            verticalReference: PictureVerticalReference.line,
            wrapDistL: 0,
            wrapDistR: 6,
          ),
        );
        WmlRun run(String text, {int size = 22}) => WmlRun(
          text: text,
          properties: WmlRunProps(
            asciiFont: 'Liberation Sans',
            fontSizeHalfPoints: size,
          ),
        );
        final owner = WmlParagraph(
          properties: WmlParagraphProps(
            lineSpacingRule: WmlLineSpacingRule.atLeast,
            lineSpacing: 18,
            spacingBefore: 0,
            spacingAfter: 0,
          ),
          inlines: [
            run('One two three '),
            run('BOLD', size: 52),
            if (stable)
              run(' four five six\n')
            else ...[
              run(' four '),
              run('BIG', size: 52),
              run(' six\n'),
            ],
            WmlRun(
              text: '',
              inlineVisual: WmlVisual(visual: visual),
            ),
            run('Anchor\nTail'),
          ],
        );
        final source = WmlDocument(
          sections: [
            WmlSection(
              pageSize: const WmlPageSize(width: 216, height: 228),
              margins: const WmlPageMargins(
                left: 30,
                right: 30,
                top: 24,
                bottom: 38,
              ),
              blocks: [owner],
            ),
          ],
        );
        final font = SfntFont.parse(
          File(
            '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
          ).readAsBytesSync(),
        );
        final engine = WordLayoutEngine(font: font);
        final original = engine.layout(source).pages.single.lines;
        expect(original, hasLength(4));
        final tall = original.first.height;
        expect(tall, greaterThan(18));
        expect(original[1].height, stable ? 18 : closeTo(tall, 0.001));
        final anchorY = original[2].y;
        visual
          ..offsetY = 9 - anchorY
          ..picture.wrap = PictureWrap.square;

        final imported = WordDeserializer().readBytes(
          WordSerializer().writeBytes(source),
        );
        final odt = OdtDocumentWriter.writeBytes(imported);
        final opened = await OdtDocumentReader.readBytes(odt);
        final docx = WordSerializer().writeBytes(opened);
        for (final document in [
          imported,
          opened,
          WordDeserializer().readBytes(docx),
        ]) {
          final page = engine.layout(document).pages.single;
          expect(page.lines, hasLength(4));
          final earlier = page.lines.take(2).toList();
          if (stable) {
            expect(earlier.first.text, 'One two three');
            expect(earlier.last.text, 'BOLD four five six');
            expect(earlier.first.height, 18);
            expect(earlier.last.height, closeTo(tall, 0.001));
            expect(earlier.last.y, 42);
            expect(earlier.first.x, 96);
          } else {
            expect(
              earlier.map((line) => line.text),
              original.take(2).map((line) => line.text),
            );
            expect(
              earlier.map((line) => line.height),
              everyElement(closeTo(tall, 0.001)),
            );
            expect(earlier.last.y, closeTo(original[1].y, 0.001));
            expect(earlier.first.x, 30);
          }
          expect(page.lines[2].text, 'Anchor');
          expect(page.lines[2].y, closeTo(anchorY, 0.001));
          expect(page.frames.single.y, closeTo(9, 0.01));
        }

        final fixture =
            Platform.environment['CRISP_WRITER_VARIABLE_WRAP_HEIGHT_FIXTURE'];
        if (fixture != null && stable) {
          final stem = '$fixture-variable';
          File('$stem.odt').writeAsBytesSync(odt);
          File('$stem.docx').writeAsBytesSync(docx);
          File(
            '$stem-crisp.pdf',
          ).writeAsBytesSync(OfficePdfExport.word(opened, font: font));
        }
      },
    );
  }

  test('an upward float can add earlier rows within the same height', () async {
    final visual = OfficeVisual(
      kind: OfficeVisualKind.picture,
      width: 100,
      height: 24,
      imageBytes: PngBytes.rgba(
        width: 100,
        height: 24,
        plot: (x, y, rgba) {
          rgba[0] = 68;
          rgba[1] = 175;
          rgba[2] = 213;
          rgba[3] = 255;
        },
      ),
      picture: PictureAdjust(
        wrap: PictureWrap.inFront,
        verticalReference: PictureVerticalReference.line,
        wrapDistL: 0,
        wrapDistR: 6,
      ),
    );
    WmlRun run(String text, {int size = 22}) => WmlRun(
      text: text,
      properties: WmlRunProps(
        asciiFont: 'Liberation Sans',
        fontSizeHalfPoints: size,
      ),
    );
    final source = WmlDocument(
      sections: [
        WmlSection(
          pageSize: const WmlPageSize(width: 216, height: 228),
          margins: const WmlPageMargins(
            left: 30,
            right: 30,
            top: 24,
            bottom: 38,
          ),
          blocks: [
            WmlParagraph(
              properties: WmlParagraphProps(
                lineSpacingRule: WmlLineSpacingRule.auto,
                lineSpacing: 1,
                spacingBefore: 0,
                spacingAfter: 0,
                widowControl: false,
              ),
              inlines: [
                run('One two three four '),
                run('TALL BOLD', size: 44),
                run('\n'),
                WmlRun(
                  text: '',
                  inlineVisual: WmlVisual(visual: visual),
                ),
                run('Anchor\nTail'),
              ],
            ),
          ],
        ),
      ],
    );
    final font = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final engine = WordLayoutEngine(font: font);
    final original = engine.layout(source).pages.single.lines;
    expect(original.map((line) => line.text), [
      'One two three four TALL',
      'BOLD',
      'Anchor',
      'Tail',
    ]);
    final shortHeight = original.last.height;
    expect(original.first.height, closeTo(2 * shortHeight, 0.001));
    expect(original[1].height, closeTo(original.first.height, 0.001));
    final anchorY = original[2].y;
    visual
      ..height = 2 * shortHeight - 0.5
      ..offsetY = 24 - anchorY
      ..picture.wrap = PictureWrap.square;

    final docx = WordSerializer().writeBytes(source);
    final imported = WordDeserializer().readBytes(docx);
    final odt = OdtDocumentWriter.writeBytes(imported);
    final opened = await OdtDocumentReader.readBytes(odt);
    for (final document in [
      source,
      imported,
      opened,
      WordDeserializer().readBytes(WordSerializer().writeBytes(opened)),
    ]) {
      final page = engine.layout(document).pages.single;
      expect(page.lines.map((line) => line.text), [
        'One two',
        'three four',
        'TALL BOLD',
        'Anchor',
        'Tail',
      ]);
      expect(page.lines.map((line) => line.x), [136, 136, 30, 30, 30]);
      expect(page.lines[1].y, closeTo(24 + shortHeight, 0.001));
      expect(page.lines[2].y, closeTo(24 + 2 * shortHeight, 0.001));
      expect(page.lines[3].y, closeTo(anchorY, 0.001));
      expect(page.lines.last.y, closeTo(original.last.y, 0.001));
      expect(page.frames.single.x, closeTo(30, 0.01));
      expect(page.frames.single.y, closeTo(24, 0.01));
    }

    final fixture = Platform.environment['CRISP_WRITER_WRAP_ROW_COUNT_FIXTURE'];
    if (fixture != null) {
      File('$fixture-increase.docx').writeAsBytesSync(docx);
      File('$fixture-increase.odt').writeAsBytesSync(odt);
      File(
        '$fixture-increase-crisp.pdf',
      ).writeAsBytesSync(OfficePdfExport.word(opened, font: font));
    }
    // A blank row before the drawing is a replay boundary. Earlier text
    // can still add a row without moving either the blank row or the anchor.
    source.paragraphs.single.inlines.insert(3, run('\n'));
    visual.offsetY -= shortHeight;
    final page = engine.layout(source).pages.single;
    expect(page.lines.map((line) => line.text), [
      'One two',
      'three four',
      'TALL BOLD',
      '',
      'Anchor',
      'Tail',
    ]);
    expect(page.lines[3].y, closeTo(anchorY, 0.001));
    expect(page.lines[4].y, closeTo(anchorY + shortHeight, 0.001));
    expect(page.frames.single.y, closeTo(24, 0.01));
  });

  test('an upward float shifts rows with pictures', () async {
    final pinned = OfficeVisual(
      kind: OfficeVisualKind.picture,
      width: 10,
      height: 8,
      offsetX: 70,
      imageBytes: PngBytes.rgba(
        width: 10,
        height: 8,
        plot: (x, y, rgba) {
          rgba[0] = 161;
          rgba[1] = 53;
          rgba[2] = 71;
          rgba[3] = 255;
        },
      ),
      picture: PictureAdjust(
        wrap: PictureWrap.inFront,
        horizontalReference: PictureHorizontalReference.character,
        verticalReference: PictureVerticalReference.line,
      ),
    );
    final rising = OfficeVisual(
      kind: OfficeVisualKind.picture,
      width: 60,
      height: 89.5,
      offsetY: -90,
      imageBytes: PngBytes.rgba(
        width: 60,
        height: 90,
        plot: (x, y, rgba) {
          rgba[0] = 68;
          rgba[1] = 175;
          rgba[2] = 213;
          rgba[3] = 255;
        },
      ),
      picture: PictureAdjust(
        wrap: PictureWrap.inFront,
        verticalReference: PictureVerticalReference.line,
        wrapDistL: 0,
        wrapDistR: 6,
      ),
    );
    final font = SfntFont.parse(
      File(
        '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
      ).readAsBytesSync(),
    );
    final engine = WordLayoutEngine(font: font);
    WmlRun run(String text) => WmlRun(
      text: text,
      properties: WmlRunProps(
        asciiFont: 'Liberation Sans',
        fontSizeHalfPoints: 22,
      ),
    );
    const upper = 'One two three four five six seven';
    const lower = 'Eight nine ten red green blue plum';
    final source = WmlDocument(
      sections: [
        WmlSection(
          pageSize: const WmlPageSize(width: 216, height: 228),
          margins: const WmlPageMargins(
            left: 30,
            right: 30,
            top: 24,
            bottom: 38,
          ),
          blocks: [
            WmlParagraph(
              properties: WmlParagraphProps(
                lineSpacingRule: WmlLineSpacingRule.exact,
                lineSpacing: 18,
                spacingBefore: 0,
                spacingAfter: 0,
              ),
              inlines: [
                run('$upper\n'),
                WmlRun(
                  text: '',
                  inlineVisual: WmlVisual(visual: pinned),
                ),
                run('Pinned\n'),
                run('$lower\n'),
                WmlRun(
                  text: '',
                  inlineVisual: WmlVisual(visual: rising),
                ),
                run('Anchor\nTail'),
              ],
            ),
          ],
        ),
      ],
    );
    final original = engine.layout(source).pages.single;
    expect(original.lines.map((line) => line.y), [
      24,
      42,
      60,
      78,
      96,
      114,
      132,
    ]);
    expect(original.lines[2].text, 'Pinned');
    expect(original.lines[5].text, 'Anchor');
    final originalText = original.lines.map((line) => line.text).toList();
    rising.picture.wrap = PictureWrap.square;

    final docx = WordSerializer().writeBytes(source);
    final imported = WordDeserializer().readBytes(docx);
    final odt = OdtDocumentWriter.writeBytes(imported);
    final opened = await OdtDocumentReader.readBytes(odt);
    for (final document in [
      source,
      imported,
      opened,
      WordDeserializer().readBytes(WordSerializer().writeBytes(opened)),
    ]) {
      final page = engine.layout(document).pages.single;
      final lines = page.lines;
      expect(lines.map((line) => line.y), [24, 42, 60, 78, 96, 114, 132]);
      expect(lines.map((line) => line.x), [96, 96, 96, 96, 96, 30, 30]);
      expect(lines.take(2).map((line) => line.text).join(' '), upper);
      expect(lines.skip(3).take(2).map((line) => line.text).join(' '), lower);
      expect(lines.first.text, isNot(originalText.first));
      expect(lines[3].text, isNot(originalText[3]));
      expect(lines[2].text, 'Pinned');
      expect(lines.skip(5).map((line) => line.text), ['Anchor', 'Tail']);
      expect(page.frames, hasLength(2));
      final foreground = page.frames.singleWhere(
        (frame) => frame.visual?.picture.wrap == PictureWrap.inFront,
      );
      final floating = page.frames.singleWhere(
        (frame) => frame.visual?.picture.wrap == PictureWrap.square,
      );
      expect(foreground.x, closeTo(166, 0.02));
      expect(foreground.width, closeTo(10, 0.02));
      expect(foreground.height, closeTo(8, 0.02));
      expect(foreground.pictureHorizontalOffsetOrigin, 96);
      expect(foreground.y, closeTo(60, 0.02));
      expect(floating.x, closeTo(30, 0.02));
      expect(floating.y, closeTo(24, 0.02));
    }

    final fixture = Platform.environment['CRISP_WRITER_PINNED_WRAP_FIXTURE'];
    if (fixture != null) {
      File('$fixture-pinned.docx').writeAsBytesSync(docx);
      File('$fixture-pinned.odt').writeAsBytesSync(odt);
      File(
        '$fixture-pinned-crisp.pdf',
      ).writeAsBytesSync(OfficePdfExport.word(opened, font: font));
    }
    // A hard break can prevent one segment from fitting. The later
    // segment can still wrap around the same picture.
    source.paragraphs.single.inlines[0] = run(
      'One two three four five\nSeven\n',
    );
    final edited = engine.layout(source).pages.single.lines;
    expect(edited.map((line) => line.y), [24, 42, 60, 78, 96, 114, 132]);
    expect(edited.map((line) => line.x), [30, 96, 96, 96, 96, 30, 30]);
    expect(edited.first.text, 'One two three four five');
    expect(edited.skip(3).take(2).map((line) => line.text).join(' '), lower);
    expect(edited[3].text, isNot(originalText[3]));

    final background = pinned.copy()
      ..offsetX = 84
      ..picture.wrap = PictureWrap.behind;
    source.paragraphs.single.inlines.insert(
      2,
      WmlRun(
        text: '',
        inlineVisual: WmlVisual(visual: background),
      ),
    );
    final layered = engine.layout(source).pages.single;
    expect(layered.lines[2].x, 96);
    for (final (visual, x) in [(pinned, 166), (background, 180)]) {
      final box = layered.frames.singleWhere((box) => box.visual == visual);
      expect((box.x, box.y, box.width, box.height), (x, 60, 10, 8));
      expect(box.pictureHorizontalOffsetOrigin, 96);
    }

    final inline = pinned.copy()..picture.wrap = PictureWrap.inline;
    final inlines = source.paragraphs.single.inlines;
    inlines[0] = run('$upper\n');
    inlines.replaceRange(1, 3, [
      WmlRun(
        text: '\uFFFC',
        inlineVisual: WmlVisual(visual: inline),
      ),
    ]);
    final inlineDocx = WordSerializer().writeBytes(source);
    final inlineImported = WordDeserializer().readBytes(inlineDocx);
    final inlineOdt = OdtDocumentWriter.writeBytes(inlineImported);
    final inlineOpened = await OdtDocumentReader.readBytes(inlineOdt);
    for (final document in [
      inlineImported,
      inlineOpened,
      WordDeserializer().readBytes(WordSerializer().writeBytes(inlineOpened)),
    ]) {
      final page = engine.layout(document).pages.single;
      final line = page.lines[2];
      final glyph = line.glyphs.singleWhere((g) => g.glyph.codePoint == 0xFFFC);
      final box = page.frames.singleWhere(
        (frame) => frame.visual?.picture.wrap == PictureWrap.inline,
      );
      expect(line.text, '\uFFFCPinned');
      expect((line.x, line.y), (96, 60));
      expect(box.x, closeTo(glyph.x, 0.02));
      expect(box.y + box.height, closeTo(glyph.y, 0.02));
      expect(box.width, closeTo(10, 0.02));
      expect(box.height, closeTo(8, 0.02));
      expect(page.lines.take(2).map((line) => line.text).join(' '), upper);
      expect(
        page.lines.skip(3).take(2).map((line) => line.text).join(' '),
        lower,
      );
      expect(page.lines.skip(5).map((line) => line.text), ['Anchor', 'Tail']);
    }

    if (fixture != null) {
      File('$fixture-inline.docx').writeAsBytesSync(inlineDocx);
      File('$fixture-inline.odt').writeAsBytesSync(inlineOdt);
      File(
        '$fixture-inline-crisp.pdf',
      ).writeAsBytesSync(OfficePdfExport.word(inlineOpened, font: font));
    }

    final following = pinned.copy()
      ..offsetX = 20
      ..offsetY = 72
      ..picture.wrap = PictureWrap.square
      ..picture.wrapSide = PictureWrapSide.right
      ..picture.wrapDistL = 0
      ..picture.wrapDistR = 0;
    inlines[1] = WmlRun(
      text: '',
      inlineVisual: WmlVisual(visual: following),
    );
    final followingDocx = WordSerializer().writeBytes(source);
    final followingImported = WordDeserializer().readBytes(followingDocx);
    final followingOdt = OdtDocumentWriter.writeBytes(followingImported);
    final followingOpened = await OdtDocumentReader.readBytes(followingOdt);
    for (final document in [
      followingImported,
      followingOpened,
      WordDeserializer().readBytes(
        WordSerializer().writeBytes(followingOpened),
      ),
    ]) {
      final page = engine.layout(document).pages.single;
      final attachment = page.frames.singleWhere(
        (frame) =>
            frame.visual?.picture.horizontalReference ==
            PictureHorizontalReference.character,
      );
      expect(page.lines[2].text, 'Pinned');
      expect((page.lines[2].x, page.lines[2].y), (96, 60));
      expect((attachment.x, attachment.y), (116, 132));
      expect(attachment.width, closeTo(10, 0.02));
      expect(attachment.height, closeTo(8, 0.02));
      expect(page.lines.last.text, 'Tail');
      expect(page.lines.last.x, closeTo(126, 0.02));
      expect(page.lines.last.y, 132);
    }

    if (fixture != null) {
      File('$fixture-following.docx').writeAsBytesSync(followingDocx);
      File('$fixture-following.odt').writeAsBytesSync(followingOdt);
      File(
        '$fixture-following-crisp.pdf',
      ).writeAsBytesSync(OfficePdfExport.word(followingOpened, font: font));
    }

    inlines.last = run('Anchor\nTail\nClear');
    final afterPicture = engine.layout(source).pages.single.lines.last;
    expect(
      (afterPicture.text, afterPicture.x, afterPicture.y),
      ('Clear', 30, 150),
    );
    inlines.last = run('Anchor\nTail');

    // Top clearance reaches the last committed line even when the picture
    // itself starts below it. Moving that exclusion could invalidate its wrap.
    following.picture.wrapDistT = 10;
    final constrained = engine.layout(source).pages.single;
    final attachment = constrained.frames.singleWhere(
      (frame) => identical(frame.visual, following),
    );
    expect((constrained.lines[2].x, constrained.lines[2].y), (30, 60));
    expect((attachment.x, attachment.y), (50, 132));
    expect(constrained.lines.last.x, 60);

    following.picture
      ..wrapDistT = 0
      ..rotationDeg = 90;
    final rotated = engine.layout(source).pages.single;
    expect(rotated.lines[2].x, 30);
    expect(
      rotated.frames.singleWhere((frame) => frame.visual == following).x,
      50,
    );

    // The small picture fits in the larger picture's right clearance.
    following
      ..offsetX = -5
      ..offsetY = 30
      ..width = 4
      ..picture.rotationDeg = 0
      ..picture.wrapSide = PictureWrapSide.bothSides;
    for (final (variant, side) in [
      ('safe', PictureWrapSide.bothSides),
      ('safe-right', PictureWrapSide.right),
      ('safe-largest', PictureWrapSide.largest),
    ]) {
      following.picture.wrapSide = side;
      final safeDocx = WordSerializer().writeBytes(source);
      final safeImported = WordDeserializer().readBytes(safeDocx);
      final safeOdt = OdtDocumentWriter.writeBytes(safeImported);
      final safeOpened = await OdtDocumentReader.readBytes(safeOdt);
      for (final document in [
        safeImported,
        safeOpened,
        WordDeserializer().readBytes(WordSerializer().writeBytes(safeOpened)),
      ]) {
        final page = engine.layout(document).pages.single;
        final shifted = page.frames.singleWhere(
          (frame) =>
              frame.visual?.picture.horizontalReference ==
              PictureHorizontalReference.character,
        );
        expect(page.lines.map((line) => (line.x, line.y)), [
          (96, 24),
          (96, 42),
          (96, 60),
          (96, 78),
          (96, 96),
          (30, 114),
          (30, 132),
        ]);
        expect(shifted.x, closeTo(91, 0.02));
        expect(shifted.y, closeTo(90, 0.02));
        expect(shifted.pictureHorizontalOffsetOrigin, 96);
        expect(shifted.visual!.picture.wrapSide, side);
      }
      if (fixture != null) {
        File('$fixture-$variant.docx').writeAsBytesSync(safeDocx);
        File('$fixture-$variant.odt').writeAsBytesSync(safeOdt);
        File(
          '$fixture-$variant-crisp.pdf',
        ).writeAsBytesSync(OfficePdfExport.word(safeOpened, font: font));
      }
    }

    // Moving the same exclusion into the established right-hand band
    // would invalidate those rows. Keep both the owner and picture in place.
    // A picture outside the text band can still prohibit using that side.
    following.picture.wrapSide = PictureWrapSide.left;
    final wrongSide = engine.layout(source).pages.single;
    expect(wrongSide.lines[2].x, 30);
    expect(
      wrongSide.frames.singleWhere((frame) => frame.visual == following).x,
      25,
    );

    following.picture.wrapSide = PictureWrapSide.right;
    following.offsetX = 5;
    final obstructed = engine.layout(source).pages.single;
    expect(obstructed.lines[2].x, 30);
    expect(
      obstructed.frames.singleWhere((frame) => frame.visual == following).x,
      35,
    );
    expect(obstructed.lines[3].x, 96);
    expect(obstructed.lines[4].x, 96);

    // The small picture would still clear the narrow committed right
    // band. Largest-side wrapping prefers the left of the original area.
    rising.width = 100;
    inlines[0] = run('One\nTwo\n');
    inlines[3] = run('Three\nFour\n');
    following.offsetX = -16;
    final rightOnly = engine.layout(source).pages.single;
    expect(rightOnly.lines[2].x, 136);
    expect(
      rightOnly.frames.singleWhere((frame) => frame.visual == following).x,
      120,
    );
    following.picture.wrapSide = PictureWrapSide.largest;
    final largest = engine.layout(source).pages.single;
    expect(largest.lines[2].x, 30);
    expect(
      largest.frames.singleWhere((frame) => frame.visual == following).x,
      14,
    );
    expect(largest.lines[3].x, 136);
    expect(largest.lines[4].x, 136);

    // Top and Bottom clears the full text area, even if the picture
    // would sit entirely outside the narrowed right-hand band.
    rising.width = 60;
    inlines[0] = run('$upper\n');
    inlines[3] = run('$lower\n');
    following
      ..offsetX = -5
      ..picture.wrapSide = PictureWrapSide.bothSides
      ..picture.wrap = PictureWrap.topAndBottom;
    final clearsWholeRow = engine.layout(source).pages.single;
    expect(clearsWholeRow.lines[2].x, 30);
    expect(
      clearsWholeRow.frames.singleWhere((frame) => frame.visual == following).x,
      25,
    );

    // A wide right margin keeps both positions on the page and outside
    // the paragraph's full text area.
    following.offsetX = 160;
    final wideMargin = WmlDocument(
      sections: [
        WmlSection(
          pageSize: const WmlPageSize(width: 300, height: 228),
          margins: const WmlPageMargins(
            left: 30,
            right: 114,
            top: 24,
            bottom: 38,
          ),
          blocks: [source.paragraphs.single],
        ),
      ],
    );
    final marginDocx = WordSerializer().writeBytes(wideMargin);
    final marginImported = WordDeserializer().readBytes(marginDocx);
    final marginOdt = OdtDocumentWriter.writeBytes(marginImported);
    final marginOpened = await OdtDocumentReader.readBytes(marginOdt);
    for (final document in [
      marginImported,
      marginOpened,
      WordDeserializer().readBytes(WordSerializer().writeBytes(marginOpened)),
    ]) {
      final page = engine.layout(document).pages.single;
      final shifted = page.frames.singleWhere(
        (frame) => frame.visual?.picture.wrap == PictureWrap.topAndBottom,
      );
      expect(page.lines.map((line) => (line.x, line.y)), [
        (96, 24),
        (96, 42),
        (96, 60),
        (96, 78),
        (96, 96),
        (30, 114),
        (30, 132),
      ]);
      expect(shifted.x, closeTo(256, 0.02));
      expect(shifted.y, closeTo(90, 0.02));
      expect(shifted.pictureHorizontalOffsetOrigin, 96);
    }
    if (fixture != null) {
      File('$fixture-safe-top-bottom.docx').writeAsBytesSync(marginDocx);
      File('$fixture-safe-top-bottom.odt').writeAsBytesSync(marginOdt);
      File(
        '$fixture-safe-top-bottom-crisp.pdf',
      ).writeAsBytesSync(OfficePdfExport.word(marginOpened, font: font));
    }
  });

  for (final (label, x, width, height, nextY) in [
    ('crosses', 188.0, 8.0, 24.0, 67.0),
    ('clears', 179.0, 24.0, 8.0, 42.0),
  ]) {
    test('a rotated Top and Bottom picture $label the text area', () {
      final visual = OfficeVisual(
        kind: OfficeVisualKind.picture,
        width: width,
        height: height,
        offsetX: x - 30,
        offsetY: 24,
        imageBytes: PngBytes.rgba(
          width: width.toInt(),
          height: height.toInt(),
          plot: (x, y, rgba) {
            rgba[0] = 68;
            rgba[1] = 175;
            rgba[2] = 213;
            rgba[3] = 255;
          },
        ),
        picture: PictureAdjust(
          wrap: PictureWrap.topAndBottom,
          rotationDeg: 90,
          horizontalReference: PictureHorizontalReference.column,
          verticalReference: PictureVerticalReference.line,
          wrapDistT: 0,
          wrapDistB: 3,
        ),
      );
      final author = WmlDocument(
        sections: [
          WmlSection(
            pageSize: const WmlPageSize(width: 216, height: 228),
            margins: const WmlPageMargins(
              left: 30,
              right: 30,
              top: 24,
              bottom: 38,
            ),
            blocks: [
              WmlParagraph(
                properties: WmlParagraphProps(
                  lineSpacingRule: WmlLineSpacingRule.exact,
                  lineSpacing: 18,
                  spacingBefore: 0,
                  spacingAfter: 0,
                ),
                inlines: [
                  WmlRun(
                    text: '',
                    inlineVisual: WmlVisual(visual: visual),
                  ),
                  WmlRun(
                    text: 'Anchor\nNext\nTail',
                    properties: WmlRunProps(
                      asciiFont: 'Liberation Sans',
                      fontSizeHalfPoints: 22,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ],
      );
      final docx = WordSerializer().writeBytes(author);
      final opened = WordDeserializer().readBytes(docx);
      final font = SfntFont.parse(
        File(
          '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
        ).readAsBytesSync(),
      );
      for (final document in [author, opened]) {
        final page = WordLayoutEngine(font: font).layout(document).pages.single;
        expect(page.lines.map((line) => (line.text, line.x)), [
          ('Anchor', 30),
          ('Next', 30),
          ('Tail', 30),
        ]);
        expect(page.lines.map((line) => line.y), [
          24,
          closeTo(nextY, 0.001),
          closeTo(nextY + 18, 0.001),
        ]);
        final picture = page.frames.single;
        expect(
          (picture.x, picture.y, picture.width, picture.height),
          (x, 48, width, height),
        );
        expect(picture.visual!.picture.rotationDeg, 90);
      }

      final fixture =
          Platform.environment['CRISP_WRITER_ROTATED_TOP_BOTTOM_FIXTURE'];
      if (fixture != null) {
        final pdf = OfficePdfExport.word(opened, font: font);
        File('$fixture-$label.docx').writeAsBytesSync(docx);
        File('$fixture-$label-crisp.pdf').writeAsBytesSync(pdf);
        if (label == 'crosses') {
          // A flat rectangle at the rotated bounds is a native control
          // for the painted area and baseline positions.
          visual
            ..width = height
            ..height = width
            ..offsetX += (width - height) / 2
            ..offsetY += (height - width) / 2
            ..picture.rotationDeg = 0;
          File(
            '$fixture-upright.docx',
          ).writeAsBytesSync(WordSerializer().writeBytes(author));
          File('$fixture-upright-crisp.pdf').writeAsBytesSync(pdf);
        }
      }
    });
  }

  test('an upward float wraps earlier text only in its own column', () {
    final picture = WmlVisual(
      visual: OfficeVisual(
        kind: OfficeVisualKind.picture,
        width: 60,
        height: 24,
        offsetY: -18,
        picture: PictureAdjust(
          wrap: PictureWrap.square,
          verticalReference: PictureVerticalReference.line,
          wrapDistL: 0,
          wrapDistR: 6,
        ),
      ),
    );
    final owner = WmlParagraph(
      properties: WmlParagraphProps(
        lineSpacingRule: WmlLineSpacingRule.exact,
        lineSpacing: 18,
        widowControl: false,
      ),
      inlines: [
        WmlRun(text: 'First\nSecond\nThird\nLead\n'),
        WmlRun(text: '', inlineVisual: picture),
        WmlRun(text: 'Anchor'),
      ],
    );
    final document = WmlDocument(
      sections: [
        WmlSection(
          pageSize: const WmlPageSize(width: 480, height: 100),
          margins: const WmlPageMargins(
            left: 30,
            right: 30,
            top: 24,
            bottom: 22,
          ),
          columnCount: 2,
          columnSpace: 20,
          balanceColumns: false,
          blocks: [owner],
        ),
      ],
    );
    final page = WordLayoutEngine(font: null).layout(document).pages.single;
    expect(page.lines.map((line) => (line.text, line.x, line.y)), [
      ('First', 30, 24),
      ('Second', 30, 42),
      ('Third', 30, 60),
      ('Lead', 316, 24),
      ('Anchor', 316, 42),
    ]);
    expect((page.frames.single.x, page.frames.single.y), (250, 24));
  });

  for (final (label, objectWrap) in [
    ('wide text', null),
    ('an inline picture', PictureWrap.inline),
    ('a foreground picture', PictureWrap.inFront),
    ('a background picture', PictureWrap.behind),
    ('a character-anchored wrapping picture', PictureWrap.square),
  ]) {
    test('an upward float handles a preceding line with $label', () {
      final movesWithText =
          objectWrap == PictureWrap.inFront ||
          objectWrap == PictureWrap.behind ||
          objectWrap == PictureWrap.inline;
      final earlierPicture = WmlVisual(
        visual: OfficeVisual(
          kind: OfficeVisualKind.picture,
          width: 15,
          height: 12,
          offsetY: objectWrap == PictureWrap.square ? 17 : 0,
          picture: PictureAdjust(
            wrap: objectWrap ?? PictureWrap.inline,
            horizontalReference: objectWrap == PictureWrap.inline
                ? null
                : PictureHorizontalReference.character,
            verticalReference: PictureVerticalReference.line,
          ),
        ),
      );
      final floating = WmlVisual(
        visual: OfficeVisual(
          kind: OfficeVisualKind.picture,
          width: 100,
          height: 24,
          offsetY: -18,
          picture: PictureAdjust(
            wrap: PictureWrap.square,
            verticalReference: PictureVerticalReference.line,
            wrapDistL: 0,
            wrapDistR: 6,
          ),
        ),
      );
      final owner = WmlParagraph(
        properties: WmlParagraphProps(
          lineSpacingRule: WmlLineSpacingRule.exact,
          lineSpacing: 18,
        ),
        inlines: [
          if (objectWrap != null)
            WmlRun(
              text: objectWrap == PictureWrap.inline ? '\uFFFC' : '',
              inlineVisual: earlierPicture,
            ),
          WmlRun(text: objectWrap == null ? 'Before the anchor\n' : 'Lead\n'),
          WmlRun(text: '', inlineVisual: floating),
          WmlRun(text: 'Here'),
        ],
      );
      final document = WmlDocument(
        sections: [
          WmlSection(
            pageSize: const WmlPageSize(width: 216, height: 228),
            margins: const WmlPageMargins(
              left: 30,
              right: 30,
              top: 24,
              bottom: 38,
            ),
            blocks: [owner],
          ),
        ],
      );
      final page = WordLayoutEngine(font: null).layout(document).pages.single;
      expect((
        page.lines.first.x,
        page.lines.first.y,
        page.lines.first.boxWidth,
      ), movesWithText ? (136, 24, 50) : (30, 24, 156));
      expect(
        (page.lines.last.text, page.lines.last.x, page.lines.last.y),
        ('Here', 136, 42),
      );
      final box = page.frames.singleWhere(
        (box) => identical(box.visual, floating.visual),
      );
      expect((box.x, box.y), (30, 24));
      if (objectWrap != null) {
        expect(
          page.frames
              .singleWhere(
                (box) => identical(box.visual, earlierPicture.visual),
              )
              .x,
          movesWithText ? 136 : 30,
        );
      }
    });
  }

  for (final (label, wrap, stable) in [
    ('square', PictureWrap.square, true),
    ('tight', PictureWrap.tight, true),
    ('through', PictureWrap.through, true),
    ('unstable', PictureWrap.square, false),
  ]) {
    test(
      'a character-relative $label picture wraps its owning line only when stable',
      () async {
        final anchor = WmlRun(
          text: '',
          inlineVisual: WmlVisual(
            visual: OfficeVisual(
              kind: OfficeVisualKind.picture,
              width: 60,
              height: 24,
              offsetX: stable ? 83 : 0,
              imageBytes: PngBytes.rgba(
                width: 60,
                height: 24,
                plot: (x, y, rgba) {
                  rgba[0] = 68;
                  rgba[1] = 175;
                  rgba[2] = 213;
                  rgba[3] = 255;
                },
              ),
              picture: PictureAdjust(
                wrap: wrap,
                wrapSide: stable ? PictureWrapSide.left : PictureWrapSide.right,
                horizontalReference: PictureHorizontalReference.character,
                verticalReference: PictureVerticalReference.line,
                wrapDistL: 0,
                wrapDistR: 6,
                wrapOutline: wrap == PictureWrap.square
                    ? null
                    : PictureWrapOutline(const [
                        (x: 0, y: 0),
                        (x: 21600, y: 0),
                        (x: 21600, y: 21600),
                        (x: 0, y: 21600),
                      ]),
              ),
            ),
          ),
        );
        final author = WmlDocument(
          sections: [
            WmlSection(
              pageSize: const WmlPageSize(width: 480, height: 240),
              margins: const WmlPageMargins(
                left: 30,
                right: 30,
                top: 24,
                bottom: 38,
              ),
              blocks: [
                WmlParagraph(
                  properties: WmlParagraphProps(
                    lineSpacingRule: WmlLineSpacingRule.exact,
                    lineSpacing: 18,
                    spacingBefore: 0,
                    spacingAfter: 0,
                  ),
                  inlines: [
                    WmlRun(text: 'Lead\n'),
                    anchor,
                    WmlRun(
                      text:
                          'Anchor Alpha Bravo Charlie\nNext\nAround\nClear\nTail',
                    ),
                  ],
                ),
              ],
            ),
          ],
        );
        final imported = WordDeserializer().readBytes(
          WordSerializer().writeBytes(author),
        );
        final odt = OdtDocumentWriter.writeBytes(imported);
        final opened = await OdtDocumentReader.readBytes(odt);
        final docx = WordSerializer().writeBytes(opened);
        for (final document in [
          imported,
          opened,
          WordDeserializer().readBytes(docx),
        ]) {
          final page = WordLayoutEngine(
            font: null,
          ).layout(document).pages.single;
          final box = page.frames.single;
          expect((box.x, box.y), (stable ? 113 : 30, 42));
          expect(
            box.visual!.picture.horizontalReference,
            PictureHorizontalReference.character,
          );
          expect(box.visual!.picture.wrap, wrap);
          expect(
            page.lines.take(4).map((line) => (line.text, line.x, line.y)),
            [
              ('Lead', 30, 24),
              if (stable) ...[
                ('Anchor Alpha', 30, 42),
                ('Bravo Charlie', 30, 60),
                ('Next', 30, 78),
              ] else ...[
                ('Anchor Alpha Bravo Charlie', 30, 42),
                ('Next', 96, 60),
                ('Around', 30, 78),
              ],
            ],
          );
        }

        final prefix =
            Platform.environment['CRISP_WRITER_CHARACTER_LINE_WRAP_FIXTURE'];
        if (prefix != null && stable) {
          final stem = '$prefix-$label';
          File('$stem.odt').writeAsBytesSync(odt);
          File('$stem.docx').writeAsBytesSync(docx);
          final font = SfntFont.parse(
            File(
              '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
            ).readAsBytesSync(),
          );
          File(
            '$stem-crisp.pdf',
          ).writeAsBytesSync(OfficePdfExport.word(opened, font: font));
        }
      },
    );
  }

  test('an anchor can use an equally wide band on the opposite side', () {
    WmlRun drawing(double x, double width, {required bool fromLine}) => WmlRun(
      text: '',
      inlineVisual: WmlVisual(
        visual: OfficeVisual(
          kind: OfficeVisualKind.picture,
          width: width,
          height: 24,
          offsetX: x,
          offsetY: fromLine ? 0 : 18,
          picture: PictureAdjust(
            wrap: PictureWrap.square,
            verticalReference: fromLine ? PictureVerticalReference.line : null,
            wrapDistL: 0,
            wrapDistR: 0,
          ),
        ),
      ),
    );
    final anchor = drawing(0, 54, fromLine: true);
    final owner = WmlParagraph(
      properties: WmlParagraphProps(
        lineSpacingRule: WmlLineSpacingRule.exact,
        lineSpacing: 18,
      ),
      inlines: [
        drawing(54, 48, fromLine: false),
        WmlRun(text: 'Lead\n'),
        anchor,
        WmlRun(text: 'Anchor'),
      ],
    );
    final document = WmlDocument(
      sections: [
        WmlSection(
          pageSize: const WmlPageSize(width: 216, height: 228),
          margins: const WmlPageMargins(
            left: 30,
            right: 30,
            top: 24,
            bottom: 38,
          ),
          blocks: [owner],
        ),
      ],
    );
    final page = WordLayoutEngine(font: null).layout(document).pages.single;
    expect(page.lines.map((line) => (line.text, line.x, line.y)), [
      ('Lead', 30, 24),
      ('Anchor', 132, 42),
    ]);
    final box = page.frames.singleWhere(
      (frame) => identical(frame.visual, anchor.inlineVisual!.visual),
    );
    expect((box.x, box.y), (30, 42));
  });

  for (final width in [100.0, 156.0]) {
    test(
      'an anchor stays on its line if a picture leaves $width points occupied',
      () {
        final picture = WmlVisual(
          visual: OfficeVisual(
            kind: OfficeVisualKind.picture,
            width: width,
            height: 24,
            picture: PictureAdjust(
              wrap: PictureWrap.square,
              verticalReference: PictureVerticalReference.line,
              wrapDistL: 0,
              wrapDistR: 6,
            ),
          ),
        );
        final owner = WmlParagraph(
          properties: WmlParagraphProps(
            lineSpacingRule: WmlLineSpacingRule.exact,
            lineSpacing: 18,
          ),
          inlines: [
            WmlRun(text: 'Before the '),
            WmlRun(text: '', inlineVisual: picture),
            WmlRun(text: 'Anchor'),
          ],
        );
        final page = WordLayoutEngine(font: null)
            .layout(
              WmlDocument(
                sections: [
                  WmlSection(
                    pageSize: const WmlPageSize(width: 216, height: 228),
                    margins: const WmlPageMargins(
                      left: 30,
                      right: 30,
                      top: 24,
                      bottom: 38,
                    ),
                    blocks: [owner],
                  ),
                ],
              ),
            )
            .pages
            .single;
        final line = page.lines.single;
        expect(line.text, 'Before the Anchor');
        expect((line.x, line.y), (30, 24));
        expect((page.frames.single.x, page.frames.single.y), (30, 24));
      },
    );
  }

  test('a wrapped DOCX line-relative picture stays in its drawing run', () {
    final package = _package();
    final part = package.getPart('/word/document.xml')!;
    final xml = part.readText();
    final floating = _picture('rId9', 1)
        .replaceFirst('wp:inline', 'wp:anchor behindDoc="0"')
        .replaceFirst('</wp:inline>', '</wp:anchor>')
        .replaceFirst(
          '<wp:extent',
          '<wp:positionH relativeFrom="page"><wp:align>right</wp:align></wp:positionH>'
              '<wp:positionV relativeFrom="line"><wp:posOffset>0</wp:posOffset></wp:positionV>'
              '<wp:wrapSquare wrapText="bothSides"/><wp:extent',
        );
    part.writeText(xml.replaceFirst(_picture('rId9', 1), floating));
    final document = WordDeserializer().read(package);
    final blocks = document.sections.single.blocks;
    final owner = blocks.first as WmlParagraph;
    expect(owner.text, 'Click  to continue.');
    final picture = owner.inlines
        .whereType<WmlRun>()
        .map((run) => run.paragraphAnchoredPicture)
        .nonNulls
        .single;
    expect(picture.visual.picture.wrap, PictureWrap.square);
    expect(
      picture.visual.picture.verticalReference,
      PictureVerticalReference.line,
    );
  });

  test('a picture-only paragraph keeps its block representation', () {
    final doc = WordDeserializer().read(_package());
    expect(doc.sections.single.blocks.whereType<WmlVisual>(), hasLength(1));
    expect(doc.inlineVisuals, hasLength(1));
    expect(doc.visuals, hasLength(2));
  });

  test('image steps reach inline pictures', () {
    final doc = WordDeserializer().read(_package());
    final inline = doc.inlineVisuals.single;
    final index = doc.visuals.toList().indexOf(inline);
    cli.applyStep(doc, {
      'op': 'imageSize',
      'image': index,
      'width': 30,
      'height': 30,
    });
    expect(inline.visual.width, 30);
    expect(_xml(doc), contains('cx="381000"'));
  });

  test('a header picture stays inline and keeps its media', () async {
    final doc = WordDeserializer().read(_package(withHeader: true));
    final section = doc.sections.single;
    expect(section.header.single.text, 'Confidential ￼ draft');
    expect(section.headerVisuals, isEmpty);

    final saved = WordSerializer().write(doc);
    final rels = saved.relationshipsFor('/word/document.xml');
    final headerUri = rels.resolve(
      rels.items.singleWhere((rel) => rel.type == RelationshipTypes.header),
    );
    final header = saved.getPart(headerUri)!.readText();
    expect(header, contains('<w:drawing>'));
    expect(header, isNot(contains('￼')));
    final headerRels = saved.relationshipsFor(headerUri);
    final imageUri = headerRels.resolve(
      headerRels.items.singleWhere(
        (rel) => rel.type == RelationshipTypes.image,
      ),
    );
    expect(saved.getPart(imageUri)!.readBytes(), _png);

    final reopened = WordDeserializer().read(saved);
    expect(reopened.sections.single.header.single.text, 'Confidential ￼ draft');
  });

  group('layout', () {
    LaidOutPage page(WmlDocument doc) =>
        WordLayoutEngine(font: null).layout(doc).pages.first;

    for (final rule in WmlLineSpacingRule.values) {
      test('the picture shares the baseline with ${rule.name} spacing', () {
        final doc = WordDeserializer().read(_package());
        final paragraph = doc.paragraphs.firstWhere(
          (p) => p.text.contains('\uFFFC'),
        );
        paragraph.properties
          ..lineSpacingRule = rule
          ..lineSpacing = rule == WmlLineSpacingRule.auto ? 1 : 24;
        if (rule == WmlLineSpacingRule.atLeast) {
          doc.inlineVisuals.single.visual.height = 40;
        }
        final first = page(doc);
        final line = first.lines.firstWhere(
          (l) => l.glyphs.any((g) => g.glyph.codePoint == 0xFFFC),
        );
        final placeholder = line.glyphs.firstWhere(
          (g) => g.glyph.codePoint == 0xFFFC,
        );
        final box = first.frames.firstWhere(
          (b) => identical(b.visual, doc.inlineVisuals.single.visual),
        );
        expect(box.x, closeTo(placeholder.x, 0.01));
        expect(box.y + box.height, closeTo(placeholder.y, 0.01));
        expect(box.y + box.height, lessThanOrEqualTo(line.y + line.height));
        expect(box.width, closeTo(15, 0.5));
        // Text after the picture starts after it.
        final after = line.glyphs[line.glyphs.indexOf(placeholder) + 1];
        expect(after.x, greaterThanOrEqualTo(box.x + box.width - 0.01));
        // The picture-only paragraph is still a block visual below the line.
        final block = first.frames.firstWhere(
          (b) => !identical(b.visual, doc.inlineVisuals.single.visual),
        );
        expect(block.y, greaterThan(line.y + line.height - 0.01));
      });
    }

    test('a picture taller than the text grows its line', () {
      final small = WordDeserializer().read(_package());
      final tall = WordDeserializer().read(_package());
      tall.inlineVisuals.single.visual
        ..width = 60
        ..height = 60;
      double heightOf(WmlDocument doc) => page(doc).lines
          .firstWhere((l) => l.glyphs.any((g) => g.glyph.codePoint == 0xFFFC))
          .height;
      expect(heightOf(tall), greaterThan(heightOf(small) + 40));
    });
  });
}
