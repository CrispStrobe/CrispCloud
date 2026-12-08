import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as raster;
import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

const _office = 'urn:oasis:names:tc:opendocument:xmlns:office:1.0';
const _text = 'urn:oasis:names:tc:opendocument:xmlns:text:1.0';
const _draw = 'urn:oasis:names:tc:opendocument:xmlns:drawing:1.0';
const _svg = 'urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0';
const _style = 'urn:oasis:names:tc:opendocument:xmlns:style:1.0';
const _table = 'urn:oasis:names:tc:opendocument:xmlns:table:1.0';
const _xlink = 'http://www.w3.org/1999/xlink';

final _png = Uint8List.fromList(
  raster.encodePng(raster.Image(width: 2, height: 3)),
);
final _jpeg = Uint8List.fromList(
  raster.encodeJpg(raster.Image(width: 4, height: 2)),
);

Uint8List _odt(
  String body, {
  String styles = '',
  Map<String, Uint8List>? files,
}) {
  final zip = ZipWriter()
    ..addFile(
      'mimetype',
      utf8.encode('application/vnd.oasis.opendocument.text'),
      store: true,
    )
    ..addFile(
      'content.xml',
      utf8.encode(
        '<office:document-content xmlns:office="$_office" xmlns:text="$_text" '
        'xmlns:draw="$_draw" xmlns:svg="$_svg" xmlns:style="$_style" '
        'xmlns:table="$_table" xmlns:xlink="$_xlink">'
        '<office:automatic-styles>$styles</office:automatic-styles>'
        '<office:body><office:text>$body</office:text></office:body>'
        '</office:document-content>',
      ),
    );
  for (final entry in (files ?? {'Pictures/image.png': _png}).entries) {
    zip.addFile(entry.key, entry.value);
  }
  return zip.close();
}

String _image({
  String href = 'Pictures/image.png',
  String anchor = 'as-char',
  String width = '24pt',
  String height = '36pt',
  String frameAttributes = '',
  String imageAttributes = '',
  String children = '',
}) =>
    '<draw:frame text:anchor-type="$anchor" draw:name="Object name" '
    'svg:width="$width" svg:height="$height" $frameAttributes>'
    '<draw:image xlink:href="$href" xlink:type="simple" $imageAttributes/>'
    '$children</draw:frame>';

String _citation(String id, String text) {
  final name = encodeXmlAttribute(
    'ZOTERO_ITEM CSL_CITATION ${jsonEncode({
      'citationID': id,
      'citationItems': [
        {
          'id': 1,
          'itemData': {'id': 1, 'type': 'book', 'title': 'Source'},
        },
      ],
      'properties': {'plainCitation': text},
    })} RND${id.padRight(10, '0')}',
  );
  return '<text:reference-mark-start text:name="$name"/>$text'
      '<text:reference-mark-end text:name="$name"/>';
}

List<WmlRun> _pictures(WmlDocument document) => [
  for (final paragraph in [
    ...document.paragraphs,
    for (final note in [...document.footnotes, ...document.endnotes])
      ...note.allParagraphs,
  ])
    ...paragraph.inlines.whereType<WmlRun>().where(
      (run) => run.inlineVisual != null,
    ),
];

void main() {
  for (final (label, inline, flipH, flipV, rotation, transparency) in [
    ('inline-horizontal', true, true, false, 0.0, 0.0),
    ('floating-vertical', false, false, true, 0.0, 0.0),
    ('inline-both-rotated', true, true, true, 90.0, 0.0),
    ('floating-both-rotated', false, true, true, -30.0, 0.0),
    ('inline-opacity', true, false, false, 0.0, 0.5),
    ('floating-opacity', false, false, false, 0.0, 0.25),
    ('invisible-opacity', true, false, false, 0.0, 1.0),
    ('flipped-opacity', true, true, false, 0.0, 0.00025),
  ]) {
    final hasOpacity = transparency > 0;
    final effect = hasOpacity ? 'picture opacity' : 'picture flips';
    test('ODT preserves $label $effect', () async {
      final image = PngBytes.rgba(
        width: 40,
        height: 24,
        plot: (x, y, rgba) {
          rgba[0] = x < 20 ? 68 : 183;
          rgba[1] = y < 12 ? 175 : 53;
          rgba[2] = 213;
          rgba[3] = hasOpacity && y >= 12 ? 128 : 255;
        },
      );
      final picture = OfficeVisual(
        kind: OfficeVisualKind.picture,
        width: 40,
        height: 24,
        offsetX: inline ? 0 : 125,
        offsetY: inline ? 0 : 35,
        imageBytes: image,
        picture: PictureAdjust(
          wrap: inline ? PictureWrap.inline : PictureWrap.inFront,
          flipH: flipH,
          flipV: flipV,
          rotationDeg: rotation,
          transparency: transparency,
          horizontalReference: inline
              ? null
              : PictureHorizontalReference.column,
          verticalReference: inline ? null : PictureVerticalReference.line,
        ),
      );
      WmlRun text(String value) => WmlRun(
        text: value,
        properties: WmlRunProps(
          asciiFont: 'Liberation Sans',
          fontSizeHalfPoints: 22,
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
                  lineSpacingRule: WmlLineSpacingRule.exact,
                  lineSpacing: 30,
                  spacingBefore: 0,
                  spacingAfter: 0,
                ),
                inlines: [
                  text('Before '),
                  WmlRun(
                    text: inline ? '\uFFFC' : '',
                    inlineVisual: WmlVisual(visual: picture),
                  ),
                  text(inline ? ' After' : 'After'),
                ],
              ),
            ],
          ),
        ],
      );
      final bytes = OdtDocumentWriter.writeBytes(source);
      final opened = await OdtDocumentReader.readBytes(bytes);
      for (final document in [
        opened,
        await OdtDocumentReader.readBytes(OdtDocumentWriter.writeBytes(opened)),
        WordDeserializer().readBytes(WordSerializer().writeBytes(opened)),
      ]) {
        final saved = _pictures(document).single.inlineVisual!.visual;
        expect(saved.imageBytes, image);
        expect(saved.picture.transparency, closeTo(transparency, 0.00001));
        expect((saved.picture.flipH, saved.picture.flipV), (flipH, flipV));
        expect(saved.picture.rotationDeg, closeTo(rotation, 0.0001));
        expect(
          saved.picture.wrap,
          inline ? PictureWrap.inline : PictureWrap.inFront,
        );
      }
      final resaved =
          Platform.environment[hasOpacity
              ? 'CRISP_WRITER_ODT_OPACITY_RESAVED'
              : 'CRISP_WRITER_ODT_FLIP_RESAVED'];
      if (resaved != null &&
          (label == 'inline-horizontal' || label == 'inline-opacity')) {
        final imported = await OdtDocumentReader.readBytes(
          File('$resaved-$label.odt').readAsBytesSync(),
        );
        final saved = _pictures(imported).single.inlineVisual!.visual;
        expect(saved.picture.flipH, flipH);
        expect(saved.picture.flipV, flipV);
        expect(saved.picture.transparency, closeTo(transparency, 0.00001));
        expect(saved.picture.wrap, PictureWrap.inline);
        expect(saved.width, closeTo(40, 0.1));
        expect(saved.height, closeTo(24, 0.1));
      }
      final fixture =
          Platform.environment[hasOpacity
              ? 'CRISP_WRITER_ODT_OPACITY_FIXTURE'
              : 'CRISP_WRITER_ODT_FLIP_FIXTURE'];
      if (fixture != null || transparency == 1) {
        final font = SfntFont.parse(
          File(
            '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
          ).readAsBytesSync(),
        );
        final pdf = OfficePdfExport.word(opened, font: font);
        if (transparency == 1) {
          final display = PdfFile.open(pdf).displayList(0);
          expect(display.error, isNull);
          expect(display.ops.whereType<PdfStrokePath>(), isEmpty);
          expect(display.ops.whereType<PdfFillPath>(), hasLength(1));
          expect(display.plainText, isNot(contains('\uFFFC')));
          expect(display.plainText, contains('Before'));
          expect(display.plainText, contains('After'));
        }
        if (fixture != null) {
          File('$fixture-$label.odt').writeAsBytesSync(bytes);
          File('$fixture-$label-crisp.pdf').writeAsBytesSync(pdf);
        }
      }
    });
  }

  test(
    'ODT validates picture opacity and applies child style overrides',
    () async {
      Uint8List withOpacity(String value) => _odt(
        '<text:p>${_image(frameAttributes: 'draw:style-name="Child"')}</text:p>',
        styles:
            '<style:style style:name="Parent" style:family="graphic">'
            '<style:graphic-properties draw:image-opacity="25.5%"/>'
            '</style:style>'
            '<style:style style:name="Child" style:family="graphic" '
            'style:parent-style-name="Parent">'
            '<style:graphic-properties $value/>'
            '</style:style>',
      );
      for (final (attributes, transparency) in [
        ('', 0.745),
        ('draw:image-opacity="100%"', 0.0),
      ]) {
        final document = await OdtDocumentReader.readBytes(
          withOpacity(attributes),
        );
        final picture = _pictures(document).single.inlineVisual!.visual.picture;
        expect(picture.transparency, closeTo(transparency, 0.00001));
      }
      for (final invalid in ['-1%', '100.1%', 'NaN%', '0.5']) {
        await expectLater(
          OdtDocumentReader.readBytes(
            withOpacity('draw:image-opacity="$invalid"'),
          ),
          throwsA(isA<UnsupportedError>()),
          reason: invalid,
        );
      }
    },
  );

  test('ODT rejects page-dependent picture flips', () async {
    final bytes = _odt(
      '<text:p>${_image(frameAttributes: 'draw:style-name="G"')}</text:p>',
      styles:
          '<style:style style:name="G" style:family="graphic">'
          '<style:graphic-properties style:mirror="horizontal-on-even vertical"/>'
          '</style:style>',
    );
    await expectLater(
      OdtDocumentReader.readBytes(bytes),
      throwsA(isA<UnsupportedError>()),
    );
  });

  for (final (label, angle) in [('quarter', 90.0), ('signed', -35.0)]) {
    test('an ODT inline picture round trips with $label rotation', () async {
      final visual = OfficeVisual(
        kind: OfficeVisualKind.picture,
        width: 8,
        height: 24,
        imageBytes: PngBytes.rgba(
          width: 8,
          height: 24,
          plot: (x, y, rgba) {
            rgba[0] = 68;
            rgba[1] = 175;
            rgba[2] = 213;
            rgba[3] = 255;
          },
        ),
        picture: PictureAdjust(rotationDeg: angle, altTitle: 'Inline picture'),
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
                inlines: [
                  WmlRun(text: 'Before '),
                  WmlRun(
                    text: '\uFFFC',
                    inlineVisual: WmlVisual(visual: visual),
                  ),
                  WmlRun(text: ' After'),
                ],
              ),
            ],
          ),
        ],
      );
      final bytes = OdtDocumentWriter.writeBytes(author);
      final opened = await OdtDocumentReader.readBytes(bytes);
      final font = SfntFont.parse(
        File(
          '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
        ).readAsBytesSync(),
      );
      for (final document in [
        opened,
        await OdtDocumentReader.readBytes(OdtDocumentWriter.writeBytes(opened)),
        WordDeserializer().readBytes(WordSerializer().writeBytes(opened)),
      ]) {
        final saved = _pictures(document).single.inlineVisual!.visual;
        expect(saved.picture.wrap, PictureWrap.inline);
        expect(saved.picture.rotationDeg, closeTo(angle, 0.0001));
        expect(saved.picture.altTitle, 'Inline picture');
        expect((saved.width, saved.height), (8, 24));
        expect((saved.offsetX, saved.offsetY), (0, 0));
        final page = WordLayoutEngine(font: font).layout(document).pages.single;
        final row = page.lines.single;
        final glyph = row.glyphs.singleWhere(
          (g) => g.glyph.codePoint == 0xFFFC,
        );
        final picture = page.frames.single;
        final radians = angle * math.pi / 180;
        final cosine = math.cos(radians).abs();
        final sine = math.sin(radians).abs();
        final width = 8 * cosine + 24 * sine;
        final height = 8 * sine + 24 * cosine;
        expect(row.text, 'Before \uFFFC After');
        expect(glyph.advance, closeTo(width, 0.001));
        expect(
          picture.x + (picture.width - width) / 2,
          closeTo(glyph.x, 0.001),
        );
        expect(
          picture.y + (picture.height + height) / 2,
          closeTo(glyph.y, 0.001),
        );
      }
      final resaved =
          Platform.environment['CRISP_WRITER_INLINE_ROTATION_RESAVED'];
      if (resaved != null) {
        final bytes = File('$resaved-$label.odt').readAsBytesSync();
        final document = await OdtDocumentReader.readBytes(bytes);
        final picture = _pictures(document).single.inlineVisual!.visual;
        expect(picture.picture.rotationDeg % 360, closeTo(angle % 360, 0.001));
        expect(picture.picture.wrap, PictureWrap.inline);
        expect(picture.width, closeTo(8, 0.04));
        expect(picture.height, closeTo(24, 0.04));
      }
      final fixture =
          Platform.environment['CRISP_WRITER_INLINE_ROTATION_FIXTURE'];
      if (fixture != null) {
        File('$fixture-$label.odt').writeAsBytesSync(bytes);
        File(
          '$fixture-$label-crisp.pdf',
        ).writeAsBytesSync(OfficePdfExport.word(opened, font: font));
      }
    });
  }

  for (final (label, angle, wrap, horizontal, vertical) in [
    ('clockwise', 30.0, PictureWrap.inFront, null, null),
    ('counterclockwise', -30.0, PictureWrap.square, null, null),
    ('quarter-turn', 90.0, PictureWrap.topAndBottom, null, null),
    (
      'horizontal-alignment',
      30.0,
      PictureWrap.inFront,
      PictureHorizontalAlignment.center,
      null,
    ),
    (
      'vertical-alignment',
      -30.0,
      PictureWrap.inFront,
      null,
      PictureVerticalAlignment.center,
    ),
    (
      'both-alignments',
      90.0,
      PictureWrap.inFront,
      PictureHorizontalAlignment.center,
      PictureVerticalAlignment.center,
    ),
  ]) {
    test('an ODT floating picture retains its $label rotation', () async {
      final visual = OfficeVisual(
        kind: OfficeVisualKind.picture,
        width: 48,
        height: 24,
        offsetX: 34,
        offsetY: 43,
        imageBytes: PngBytes.rgba(
          width: 48,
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
          rotationDeg: angle,
          horizontalReference: PictureHorizontalReference.column,
          horizontalAlignment: horizontal,
          verticalAlignment: vertical,
          verticalReference: vertical == null
              ? PictureVerticalReference.line
              : PictureVerticalReference.page,
          wrapDistT: 0,
          wrapDistB: 3,
          wrapDistL: 0,
          wrapDistR: 6,
          altTitle: 'Editable rotation',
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
                    text: 'Anchor\nBefore\nBeside\nFollowing\nTail',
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
      final bytes = OdtDocumentWriter.writeBytes(author);
      final opened = await OdtDocumentReader.readBytes(bytes);
      final native = WordSerializer().writeBytes(opened);
      final font = SfntFont.parse(
        File(
          '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
        ).readAsBytesSync(),
      );
      for (final document in [
        opened,
        await OdtDocumentReader.readBytes(OdtDocumentWriter.writeBytes(opened)),
        WordDeserializer().readBytes(native),
      ]) {
        final saved = _pictures(document).single.inlineVisual!.visual;
        expect(saved.picture.rotationDeg, closeTo(angle, 0.0001));
        expect(saved.picture.wrap, wrap);
        expect(saved.picture.altTitle, 'Editable rotation');
        expect(saved.picture.horizontalAlignment, horizontal);
        expect(saved.picture.verticalAlignment, vertical);
        expect(saved.offsetX, closeTo(horizontal == null ? 34 : 0, 0.001));
        expect(saved.offsetY, closeTo(vertical == null ? 43 : 0, 0.001));
        expect((saved.width, saved.height), (48, 24));
        final frame = WordLayoutEngine(
          font: font,
        ).layout(document).pages.single.frames.single;
        expect(frame.x, closeTo(horizontal == null ? 64 : 84, 0.01));
        expect(frame.y, closeTo(vertical == null ? 67 : 102, 0.01));
      }
      final resaved = Platform.environment['CRISP_WRITER_ODT_ROTATION_RESAVED'];
      if (resaved != null) {
        final nativeBytes = File('$resaved-$label.odt').readAsBytesSync();
        final nativeDocument = await OdtDocumentReader.readBytes(nativeBytes);
        final picture = _pictures(nativeDocument).single.inlineVisual!.visual;
        expect(picture.picture.rotationDeg, closeTo(angle, 0.001));
        expect(picture.picture.horizontalAlignment, horizontal);
        expect(picture.picture.verticalAlignment, vertical);
        expect(picture.offsetX, closeTo(horizontal == null ? 34 : 0, 0.08));
        expect(picture.offsetY, closeTo(vertical == null ? 43 : 0, 0.08));
        expect(picture.picture.wrap, wrap);
      }
      final fixture = Platform.environment['CRISP_WRITER_ODT_ROTATION_FIXTURE'];
      if (fixture != null) {
        File('$fixture-$label.odt').writeAsBytesSync(bytes);
        File(
          '$fixture-$label-crisp.pdf',
        ).writeAsBytesSync(OfficePdfExport.word(opened, font: font));
      }
    });
  }

  for (final attributes in [
    'draw:transform="scale (2 2) translate (20pt 30pt)"',
    'draw:transform="rotate (1e999) translate (20pt 30pt)"',
    'draw:transform="rotate (1) translate (9000pt 30pt)"',
    'draw:transform="rotate (1) translate (20pt 30pt)" svg:x="20pt"',
  ]) {
    test('rejects unsupported floating picture transform: $attributes', () async {
      final image = _image(
        anchor: 'char',
        frameAttributes: 'draw:style-name="Float" $attributes',
      );
      await expectLater(
        OdtDocumentReader.readBytes(
          _odt(
            '<text:p>${image}Anchor</text:p>',
            styles:
                '<style:style style:name="Float" style:family="graphic">'
                '<style:graphic-properties style:horizontal-pos="from-left" '
                'style:horizontal-rel="paragraph" style:vertical-pos="from-top" '
                'style:vertical-rel="line" style:wrap="parallel"/>'
                '</style:style>',
          ),
        ),
        throwsA(anyOf(isA<UnsupportedError>(), isA<FormatException>())),
      );
    });
  }

  for (final (mode, side) in [
    for (final side in PictureWrapSide.values) (PictureWrap.square, side),
    (PictureWrap.topAndBottom, PictureWrapSide.bothSides),
    (PictureWrap.behind, PictureWrapSide.bothSides),
    (PictureWrap.inFront, PictureWrapSide.bothSides),
  ]) {
    test(
      'floating ${mode.name} ${side.name} round trips with an editable anchor',
      () async {
        final visual = OfficeVisual(
          kind: OfficeVisualKind.picture,
          width: 48,
          height: 36,
          offsetX: 16,
          offsetY: -3,
          title: 'The picture',
          imageBytes: _jpeg,
          picture: PictureAdjust(
            wrap: mode,
            wrapSide: side,
            wrapDistT: 2,
            wrapDistB: 3,
            wrapDistL: 4,
            wrapDistR: 5,
            altTitle: 'Title',
            altDescription: 'Description',
          ),
        );
        final source = WmlDocument(
          sections: [
            WmlSection(
              blocks: [
                WmlParagraph(inlines: [WmlRun(text: 'Before')]),
                WmlVisual(visual: visual),
                WmlParagraph(inlines: [WmlRun(text: 'After')]),
              ],
            ),
          ],
        );
        final result = await OdtDocumentReader.readBytes(
          OdtDocumentWriter.writeBytes(source),
        );
        final blocks = result.sections.single.blocks;
        expect(blocks, hasLength(3));
        expect((blocks.first as WmlParagraph).text, 'Before');
        expect((blocks.last as WmlParagraph).text, 'After');
        final picture = (blocks[1] as WmlVisual).visual;
        expect(picture.imageBytes, orderedEquals(_jpeg));
        expect(
          (picture.width, picture.height, picture.offsetX, picture.offsetY),
          (48, 36, 16, -3),
        );
        expect(
          (
            picture.title,
            picture.picture.altTitle,
            picture.picture.altDescription,
          ),
          ('The picture', 'Title', 'Description'),
        );
        expect((picture.picture.wrap, picture.picture.wrapSide), (mode, side));
        if (mode == PictureWrap.square || mode == PictureWrap.topAndBottom) {
          expect(
            [
              picture.picture.wrapDistT,
              picture.picture.wrapDistB,
              picture.picture.wrapDistL,
              picture.picture.wrapDistR,
            ],
            [2, 3, 4, 5],
          );
        }
      },
    );
  }

  test('an unfilled LibreOffice frame defaults to the foreground', () async {
    const graphic =
        '<style:style style:name="Float" style:family="graphic">'
        '<style:graphic-properties '
        'xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0" '
        'style:horizontal-pos="center" style:horizontal-rel="paragraph" '
        'style:vertical-pos="from-top" style:vertical-rel="page" '
        'style:wrap="run-through" fo:background-color="transparent" '
        'fo:padding="0in" draw:fill="none" draw:opacity="100%" '
        'draw:fill-gradient-name="UnusedGradient" draw:gradient-step-count="0" '
        'draw:fill-hatch-name="UnusedHatch" draw:fill-hatch-solid="false" '
        'draw:fill-image-name="UnusedBitmap" style:repeat="repeat" '
        'draw:secondary-fill-color="#729fcf"/>'
        '</style:style>';
    final frame = _image(
      anchor: 'char',
      frameAttributes: 'draw:style-name="Float" svg:y="24pt"',
    );
    final document = await OdtDocumentReader.readBytes(
      _odt('<text:p>Text$frame</text:p>', styles: graphic),
    );
    final picture = _pictures(
      document,
    ).single.paragraphAnchoredPicture!.visual.picture;
    expect(picture.wrap, PictureWrap.inFront);
    expect(picture.horizontalReference, PictureHorizontalReference.column);
    expect(picture.horizontalAlignment, PictureHorizontalAlignment.center);
    await expectLater(
      OdtDocumentReader.readBytes(
        _odt(
          '<text:p>Text$frame</text:p>',
          styles: graphic.replaceFirst(
            'draw:fill="none"',
            'draw:fill="gradient"',
          ),
        ),
      ),
      throwsUnsupportedError,
    );
  });

  test(
    'a shared ODT anchor owns no text offsets and stays with its paragraph',
    () async {
      const graphic =
          '<style:style style:name="Float" style:family="graphic">'
          '<style:graphic-properties style:horizontal-pos="from-left" '
          'style:horizontal-rel="paragraph" style:vertical-pos="from-top" '
          'style:vertical-rel="paragraph" style:wrap="parallel"/>'
          '</style:style><style:style style:name="Strong" style:family="text">'
          '<style:text-properties xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0" fo:font-weight="bold"/>'
          '</style:style>';
      final frame = _image(
        anchor: 'paragraph',
        frameAttributes: 'draw:style-name="Float" svg:x="0pt" svg:y="0pt"',
      );
      final source = _odt(
        '<text:p>Before <text:a xlink:href="https://example.test/">'
        '<text:span text:style-name="Strong">linked</text:span></text:a>'
        '$frame after </text:p><text:p>Next</text:p>',
        styles: graphic,
      );
      final native = Platform.environment['CRISP_WRITER_NATIVE_SHARED_PICTURE'];
      var document = await OdtDocumentReader.readBytes(
        native == null ? source : File(native).readAsBytesSync(),
      );
      for (var cycle = 0; cycle < 2; cycle++) {
        final blocks = document.sections.single.blocks;
        expect(blocks, hasLength(2));
        final host = blocks.first as WmlParagraph;
        expect(host.text, 'Before linked after');
        expect((blocks.last as WmlParagraph).text, 'Next');
        final runs = host.inlines.whereType<WmlRun>().toList();
        final anchor = runs.singleWhere(
          (run) => run.paragraphAnchoredPicture != null,
        );
        expect(anchor.text, isEmpty);
        final styled = runs.singleWhere((run) => run.text == 'linked');
        expect(styled.properties.bold, isTrue);
        expect(
          styled.hyperlink?.url,
          native == null ? 'https://example.test/' : null,
        );
        expect(
          runs.indexOf(anchor),
          lessThan(runs.indexWhere((run) => run.text.contains('after'))),
        );
        final page = WordLayoutEngine(font: null).layout(document).pages.single;
        final picture = page.frames.single;
        expect(picture.visual, same(anchor.paragraphAnchoredPicture!.visual));
        expect(
          page.lines.first.x,
          greaterThanOrEqualTo(picture.x + picture.width),
        );
        expect(page.lines.first.sourceParagraph, same(host));
        final bytes = OdtDocumentWriter.writeBytes(document);
        final prefix =
            Platform.environment['CRISP_WRITER_SHARED_PICTURE_FIXTURE'];
        if (cycle == 0 && prefix != null) {
          // The cross-application fixture isolates picture anchoring and
          // authored run styling from Writer's separate visited-link style.
          final fixture = WmlDocument(
            sections: [WmlClone.section(document.sections.single)],
          );
          for (final run
              in fixture.paragraphs.first.inlines.whereType<WmlRun>()) {
            run.hyperlink = null;
          }
          File(
            '$prefix.odt',
          ).writeAsBytesSync(OdtDocumentWriter.writeBytes(fixture));
          SfntFont face(String suffix) => SfntFont.parse(
            File(
              '../quds_office_editor/fonts/LiberationSans-$suffix.ttf',
            ).readAsBytesSync(),
          );
          final regular = face('Regular');
          final fonts = OfficeFontSet(
            primary: regular,
            defaultFamily: 'Arial',
            faces: [
              OfficeFontFace(family: 'Arial', font: regular),
              OfficeFontFace(family: 'Arial', font: face('Bold'), weight: 700),
            ],
          );
          File(
            '$prefix-crisp.pdf',
          ).writeAsBytesSync(OfficePdfExport.word(fixture, fonts: fonts));
        }
        document = await OdtDocumentReader.readBytes(bytes);
      }
      final exchanged = WordDeserializer().readBytes(
        WordSerializer().writeBytes(document),
      );
      expect(exchanged.paragraphs.first.text, 'Before linked after');
      expect(
        exchanged.paragraphs.first.inlines.whereType<WmlRun>().where(
          (run) => run.paragraphAnchoredPicture != null,
        ),
        hasLength(1),
      );
      final host = document.paragraphs.first;
      WmlRunEdit.replaceRange(host, 0, host.text.length, 'Replacement text');
      expect(host.text, 'Replacement text');
      expect(
        host.inlines
            .whereType<WmlRun>()
            .singleWhere((run) => run.paragraphAnchoredPicture != null)
            .text,
        isEmpty,
      );
      final edited = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(document),
      );
      expect(edited.paragraphs.first.text, 'Replacement text');
      expect(
        edited.paragraphs.first.inlines.whereType<WmlRun>().where(
          (run) => run.paragraphAnchoredPicture != null,
        ),
        hasLength(1),
      );
      final emptyHost = edited.paragraphs.first;
      WmlRunEdit.replaceRange(emptyHost, 0, emptyHost.text.length, '');
      expect(emptyHost.text, isEmpty);
      final emptyPage = WordLayoutEngine(
        font: null,
      ).layout(edited).pages.single;
      expect(emptyPage.frames, hasLength(1));
      expect(emptyPage.lines.first.sourceParagraph, same(emptyHost));
    },
  );

  for (final numbered in [false, true]) {
    final kind = numbered ? 'numbered' : 'bulleted';
    test('a $kind ODT list keeps its paragraph pictures', () async {
      const indents = [(30.0, 14.0), (42.0, 17.0), (15.0, 14.0)];
      const fo = 'urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0';
      final level = numbered ? 'number' : 'bullet';
      final marker = numbered
          ? 'text:start-value="4" style:num-format="1" style:num-suffix="."'
          : 'text:bullet-char="•"';
      final frame = _image(
        anchor: 'paragraph',
        width: '48pt',
        frameAttributes: 'draw:style-name="Float" svg:x="300pt" svg:y="0pt"',
      );
      final source = _odt(
        '<text:list text:style-name="Items">'
        '<text:list-item><text:p text:style-name="Item0">Before $frame after</text:p></text:list-item>'
        '<text:list-item><text:p text:style-name="Item1">$frame</text:p></text:list-item>'
        '<text:list-item><text:p text:style-name="Item2">Following</text:p></text:list-item>'
        '</text:list>',
        styles:
            '<text:list-style style:name="Items">'
            '<text:list-level-style-$level text:level="1" $marker>'
            '<style:list-level-properties text:list-level-position-and-space-mode="label-alignment">'
            '<style:list-level-label-alignment text:label-followed-by="listtab" '
            'text:list-tab-stop-position="15pt" xmlns:fo="$fo" '
            'fo:margin-left="18pt" fo:text-indent="-18pt"/>'
            '</style:list-level-properties></text:list-level-style-$level>'
            '</text:list-style>'
            '<style:style style:name="Float" style:family="graphic">'
            '<style:graphic-properties style:horizontal-pos="from-left" '
            'style:horizontal-rel="paragraph" style:vertical-pos="from-top" '
            'style:vertical-rel="paragraph" style:wrap="parallel"/>'
            '</style:style>'
            '${[for (final (index, (left, hanging)) in indents.indexed) '<style:style style:name="Item$index" style:family="paragraph">'
                  '<style:paragraph-properties xmlns:fo="$fo" '
                  'fo:margin-left="${left}pt" fo:text-indent="-${hanging}pt"/>'
                  '</style:style>'].join()}',
      );
      final native =
          Platform.environment['CRISP_WRITER_NATIVE_LIST_PICTURE_PREFIX'];
      final document = await OdtDocumentReader.readBytes(
        native == null ? source : File('$native-$kind.odt').readAsBytesSync(),
      );
      final odt = OdtDocumentWriter.writeBytes(document);
      final reopenedOdt = await OdtDocumentReader.readBytes(odt);
      final twiceReopenedOdt = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(reopenedOdt),
      );
      final docx = WordSerializer().writeBytes(document);
      for (final (isOdt, reopened) in [
        (true, document),
        (true, reopenedOdt),
        (true, twiceReopenedOdt),
        (false, WordDeserializer().readBytes(docx)),
      ]) {
        final paragraphs = reopened.sections.single.blocks.cast<WmlParagraph>();
        expect(paragraphs.map((p) => p.text), [
          'Before after',
          '',
          'Following',
        ]);
        expect(
          paragraphs.map((p) => p.properties.listLabel?.trim()),
          numbered ? ['4.', '5.', '6.'] : ['•', '•', '•'],
        );
        expect(paragraphs.every((p) => p.properties.numId != null), isTrue);
        if (isOdt) {
          expect(
            paragraphs.map((p) => p.properties.numId).toSet(),
            hasLength(1),
          );
        }
        for (final (index, (left, hanging)) in indents.indexed) {
          final indent = paragraphs[index].properties.indent;
          expect(indent.left, closeTo(left, 0.051));
          expect(indent.hanging, closeTo(hanging, 0.051));
        }
        final page = WordLayoutEngine(font: null).layout(reopened).pages.single;
        final margin = reopened.sections.single.margins.left;
        for (final (index, (left, hanging)) in indents.indexed) {
          final line = page.lines[index];
          expect(line.x, closeTo(margin + left, 0.051));
          expect(line.listMarkerX, closeTo(margin + left - hanging, 0.051));
        }
        expect(page.frames, hasLength(2));
        for (final (index, box) in page.frames.indexed) {
          final owner = paragraphs[index];
          final run = owner.inlines.whereType<WmlRun>().singleWhere(
            (run) => run.paragraphAnchoredPicture != null,
          );
          final picture = run.paragraphAnchoredPicture!.visual;
          expect(picture.imageBytes, orderedEquals(_png));
          expect(picture.picture.wrap, PictureWrap.square);
          expect(box.visual, same(picture));
          final line = page.lines.singleWhere(
            (line) => identical(line.sourceParagraph, owner),
          );
          expect(line.listLabel, owner.properties.listLabel);
          expect(box.y, closeTo(line.y, 0.1));
        }
      }
      final prefix =
          Platform.environment['CRISP_WRITER_LIST_PICTURE_FIXTURE_PREFIX'];
      if (prefix != null) {
        File('$prefix-$kind.odt').writeAsBytesSync(odt);
        File('$prefix-$kind.docx').writeAsBytesSync(docx);
        final font = SfntFont.parse(
          File(
            '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
          ).readAsBytesSync(),
        );
        File(
          '$prefix-$kind-crisp.pdf',
        ).writeAsBytesSync(OfficePdfExport.word(document, font: font));
      }
    });
  }

  for (final wrap in [PictureWrap.square, PictureWrap.topAndBottom]) {
    test(
      'a shared ${wrap.name} picture follows its owner onto a new page',
      () async {
        final picture = OfficeVisual(
          kind: OfficeVisualKind.picture,
          width: 72,
          height: 36,
          imageBytes: _png,
          picture: PictureAdjust(wrap: wrap, wrapDistB: 4, wrapDistR: 6),
        );
        WmlParagraph paragraph(String text) => WmlParagraph(
          properties: WmlParagraphProps(
            lineSpacingRule: WmlLineSpacingRule.exact,
            lineSpacing: 18,
            spacingBefore: 0,
            spacingAfter: 0,
          ),
          inlines: [WmlRun(text: text)],
        );
        final host = paragraph('Owner');
        host.inlines.insert(
          0,
          WmlRun(
            text: '',
            inlineVisual: WmlVisual(visual: picture),
          ),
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
                for (var index = 0; index < 9; index++)
                  paragraph('Before$index'),
                host,
                paragraph('Following'),
              ],
            ),
          ],
        );
        for (final document in [
          source,
          await OdtDocumentReader.readBytes(
            OdtDocumentWriter.writeBytes(source),
          ),
        ]) {
          final pages = WordLayoutEngine(font: null).layout(document).pages;
          expect(pages, hasLength(2));
          expect(pages.first.frames, isEmpty);
          final last = pages.last;
          final box = last.frames.single;
          expect((box.x, box.y), (30, 24));
          expect(last.lines.map((line) => line.text), ['Owner', 'Following']);
          expect((
            last.lines.first.x,
            last.lines.first.y,
          ), wrap == PictureWrap.square ? (108, 24) : (30, 64));
        }
      },
    );
  }

  test('an ODT block picture retains its margin-relative offset', () async {
    final picture = OfficeVisual(
      kind: OfficeVisualKind.picture,
      width: 40,
      height: 36,
      offsetX: 8,
      imageBytes: _png,
      picture: PictureAdjust(
        wrap: PictureWrap.topAndBottom,
        horizontalReference: PictureHorizontalReference.margin,
      ),
    );
    final source = WmlDocument(
      sections: [
        WmlSection(
          margins: const WmlPageMargins(
            left: 30,
            right: 30,
            top: 24,
            bottom: 24,
          ),
          blocks: [
            WmlVisual(visual: picture),
            WmlParagraph(inlines: [WmlRun(text: 'Following')]),
          ],
        ),
      ],
    );
    final reopened = await OdtDocumentReader.readBytes(
      OdtDocumentWriter.writeBytes(source),
    );
    final visual = reopened.sections.single.blocks
        .whereType<WmlVisual>()
        .single
        .visual;
    expect(
      visual.picture.horizontalReference,
      PictureHorizontalReference.margin,
    );
    expect(visual.offsetX, 8);
    final page = WordLayoutEngine(font: null).layout(reopened).pages.single;
    expect((page.frames.single.x, page.frames.single.y), (38, 24));
    expect(page.lines.single.text, 'Following');
  });

  for (final (label, hostText, position, contour, offset) in [
    ('unsupported character reference', '', 'char', '', '0pt'),
    ('contour wrapping', '', 'paragraph', ' style:wrap-contour="true"', '0pt'),
    ('oversized offset', '', 'paragraph', '', '80in'),
  ]) {
    test('rejects a floating picture with $label', () async {
      const fo = 'urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0';
      final frame = _image(
        anchor: 'paragraph',
        frameAttributes: 'draw:style-name="Float" svg:x="$offset" svg:y="0pt"',
      );
      final bytes = _odt(
        '<text:p text:style-name="Anchor">$hostText$frame</text:p>',
        styles:
            '<style:style style:name="Anchor" style:family="paragraph">'
            '<style:paragraph-properties xmlns:fo="$fo" fo:line-height="1pt" '
            'fo:margin-top="0pt" fo:margin-bottom="0pt"/>'
            '<style:text-properties xmlns:fo="$fo" fo:font-size="1pt"/>'
            '</style:style>'
            '<style:style style:name="Float" style:family="graphic">'
            '<style:graphic-properties style:horizontal-pos="from-left" '
            'style:horizontal-rel="$position" style:vertical-pos="from-top" '
            'style:vertical-rel="paragraph" style:wrap="parallel"$contour/>'
            '</style:style>',
      );
      await expectLater(
        OdtDocumentReader.readBytes(bytes),
        throwsA(anyOf(isA<UnsupportedError>(), isA<FormatException>())),
      );
    });
  }

  for (final (name, points, viewBox, fails) in [
    ('bounded viewport', '10,20 40,20 40,50 10,50', '10 20 60 60', false),
    ('self-intersection', '0,0 60,60 0,60 60,0', '0 0 60 60', true),
    ('zero-width viewport', '0,0 60,0 60,60 0,60', '0 0 0 60', true),
    ('nonfinite coordinates', '0,0 Infinity,0 60,60 0,60', '0 0 60 60', true),
  ]) {
    test('floating contour import handles $name', () async {
      const fo = 'urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0';
      final frame = _image(
        anchor: 'paragraph',
        frameAttributes: 'draw:style-name="Float" svg:x="0pt" svg:y="0pt"',
        children:
            '<draw:contour-polygon svg:width="2px" svg:height="3px" '
            'svg:viewBox="$viewBox" draw:points="$points"/>',
      );
      final bytes = _odt(
        '<text:p text:style-name="Anchor">$frame</text:p>',
        styles:
            '<style:style style:name="Anchor" style:family="paragraph">'
            '<style:paragraph-properties xmlns:fo="$fo" fo:line-height="1pt" '
            'fo:margin-top="0pt" fo:margin-bottom="0pt"/>'
            '<style:text-properties xmlns:fo="$fo" fo:font-size="1pt"/>'
            '</style:style>'
            '<style:style style:name="Float" style:family="graphic">'
            '<style:graphic-properties style:horizontal-pos="from-left" '
            'style:horizontal-rel="paragraph" style:vertical-pos="from-top" '
            'style:vertical-rel="paragraph" style:wrap="right" '
            'style:wrap-contour="true" style:wrap-contour-mode="outside"/>'
            '</style:style>',
      );
      if (fails) {
        await expectLater(
          OdtDocumentReader.readBytes(bytes),
          throwsA(isA<UnsupportedError>()),
        );
      } else {
        final doc = await OdtDocumentReader.readBytes(bytes);
        final picture =
            (doc.sections.single.blocks.single as WmlVisual).visual.picture;
        expect(
          (picture.wrap, picture.wrapSide),
          (PictureWrap.tight, PictureWrapSide.right),
        );
        expect(picture.wrapOutline!.points, [
          (x: 0, y: 0),
          (x: 10800, y: 0),
          (x: 10800, y: 10800),
          (x: 0, y: 10800),
          (x: 0, y: 0),
        ]);
      }
    });
  }

  test(
    'raw inline picture preserves bytes, extents, object name, alt and hyperlink',
    () async {
      var document = await OdtDocumentReader.readBytes(
        _odt(
          '<text:p>Before<text:a xlink:href="https://example.test/source" xlink:type="simple">'
          '${_image(children: '<svg:title>Title العربية 😀</svg:title><svg:desc>Alt &amp; description</svg:desc>')}'
          '</text:a>After</text:p>',
        ),
      );
      for (var cycle = 0; cycle < 3; cycle++) {
        expect(document.paragraphs.single.text, 'Before\uFFFCAfter');
        final picture = _pictures(document).single;
        expect(picture.text, '\uFFFC');
        expect(picture.hyperlink?.url, 'https://example.test/source');
        final visual = picture.inlineVisual!.visual;
        expect(visual.imageBytes, orderedEquals(_png));
        expect(visual.width, 24);
        expect(visual.height, 36);
        expect(visual.picture.altTitle, 'Title العربية 😀');
        expect(visual.picture.altDescription, 'Alt & description');
        if (cycle == 0) expect(visual.title, 'Object name');
        document = WordDeserializer().readBytes(
          WordSerializer().writeBytes(document),
        );
      }
    },
  );

  test('PNG and RGB JPEG use the same bounded raster path', () async {
    final document = await OdtDocumentReader.readBytes(
      _odt(
        '<text:p>${_image()}${_image(href: 'Pictures/second.jpg', width: '1in', height: '0.5in')}</text:p>',
        files: {'Pictures/image.png': _png, 'Pictures/second.jpg': _jpeg},
      ),
    );
    final pictures = _pictures(document);
    expect(pictures.length, 2);
    expect(pictures.last.inlineVisual!.visual.imageBytes, orderedEquals(_jpeg));
    expect(pictures.last.inlineVisual!.visual.width, 72);
    expect(pictures.last.inlineVisual!.visual.height, 36);
  });

  test(
    'identical citations around pictures retain exact rich offsets and packets',
    () async {
      final bytes = _odt(
        '<text:p>${_citation('before', '(X)')}${_image()}'
        '${_citation('after', '(X)')}<text:s/>${_image()}${_citation('last', '(X)')}</text:p>',
      );
      final inventory = await OdfZotero.inspect(bytes);
      expect(
        inventory.issues,
        isNotEmpty,
      ); // The inventory remains conservative.
      final document = await OdtDocumentReader.readBytes(bytes);
      expect(document.paragraphs.single.text, '(X)\uFFFC(X) \uFFFC(X)');
      expect(_pictures(document).length, 2);
      final fields = WordZotero.fields(document);
      expect(fields.map((field) => field.start), [0, 4, 9]);
      expect(fields.map((field) => field.end), [3, 7, 12]);
      expect(fields.map((field) => field.citation!.citationId), [
        'before',
        'after',
        'last',
      ]);
      expect(
        fields.every((field) => field.canEdit && field.cachedText == '(X)'),
        isTrue,
      );
    },
  );

  test(
    'empty citation boundaries touching a picture preserve source order',
    () async {
      final document = await OdtDocumentReader.readBytes(
        _odt(
          '<text:p>${_citation('before', '')}${_image()}${_citation('after', '')}</text:p>',
        ),
      );
      final fields = WordZotero.fields(document);
      expect(fields.map((field) => (field.start, field.end)), [(0, 0), (1, 1)]);
      expect(_pictures(document).single.text, '\uFFFC');
    },
  );

  test('top-and-bottom cell pictures keep their paragraph in ODT and DOCX', () async {
    const styles =
        '<style:style style:name="Grid" style:family="table">'
        '<style:table-properties style:width="240pt" table:align="left"/>'
        '</style:style>'
        '<style:style style:name="Float" style:family="graphic">'
        '<style:graphic-properties style:horizontal-pos="from-left" '
        'style:horizontal-rel="paragraph" style:vertical-pos="from-top" '
        'style:vertical-rel="paragraph" style:wrap="none" '
        'xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0" '
        'fo:margin-bottom="6pt"/>'
        '</style:style>';
    final frame = _image(
      anchor: 'paragraph',
      frameAttributes: 'draw:style-name="Float" svg:x="4pt" svg:y="0pt"',
    );
    String body(String picture) =>
        '<table:table table:style-name="Grid"><table:table-column table:number-columns-repeated="2"/>'
        '<table:table-row><table:table-cell><text:p>Owner $picture text</text:p>'
        '</table:table-cell><table:table-cell><text:p>Neighbor</text:p>'
        '</table:table-cell></table:table-row>'
        '<table:table-row><table:table-cell><text:p>$picture</text:p>'
        '</table:table-cell><table:table-cell><text:p>Second</text:p>'
        '</table:table-cell></table:table-row></table:table>';
    final pixels = PngBytes.rgba(
      width: 24,
      height: 36,
      plot: (x, y, rgba) {
        rgba[0] = 68;
        rgba[1] = 175;
        rgba[2] = 213;
        rgba[3] = 255;
      },
    );
    final files = {'Pictures/image.png': pixels};
    await expectLater(
      OdtDocumentReader.readBytes(
        _odt(
          body(frame.replaceFirst('svg:x="4pt"', 'svg:x="-4pt"')),
          files: files,
          styles: styles,
        ),
      ),
      throwsA(isA<UnsupportedError>()),
    );
    final document = await OdtDocumentReader.readBytes(
      _odt(body(frame), styles: styles, files: files),
    );
    final odt = OdtDocumentWriter.writeBytes(document);
    final docx = WordSerializer().writeBytes(document);
    for (final reopened in [
      document,
      await OdtDocumentReader.readBytes(odt),
      WordDeserializer().readBytes(docx),
    ]) {
      final table = reopened.sections.single.blocks
          .whereType<WmlTable>()
          .single;
      final page = WordLayoutEngine(font: null).layout(reopened).pages.single;
      final boxes = page.frames.where((box) => box.isParagraphAnchoredPicture);
      expect(boxes, hasLength(2));
      for (final (row, box) in boxes.indexed) {
        final cell = table.rows[row].cells.first;
        final owner = cell.blocks.single as WmlParagraph;
        expect(owner.text, row == 0 ? 'Owner text' : '');
        final anchor = owner.inlines.whereType<WmlRun>().singleWhere(
          (run) => run.paragraphAnchoredPicture != null,
        );
        final picture = anchor.paragraphAnchoredPicture!.visual;
        expect(box.visual, same(picture));
        expect(picture.imageBytes, orderedEquals(pixels));
        expect(picture.picture.wrap, PictureWrap.topAndBottom);
        final line = page.lines.singleWhere(
          (line) => identical(owner, line.sourceParagraph),
        );
        final neighbor = page.lines.singleWhere(
          (line) => identical(
            table.rows[row].cells.last.blocks.single,
            line.sourceParagraph,
          ),
        );
        expect(box.x, closeTo(line.x + 4, 0.051));
        expect(line.y, closeTo(box.y + box.height + 6, 0.051));
        expect(neighbor.y, closeTo(box.y, 0.051));
        expect(box.paragraphIndex, line.paragraphIndex);
      }
    }
    final prefix = Platform.environment['CRISP_WRITER_CELL_PICTURE_FIXTURE'];
    if (prefix != null) {
      File('$prefix.odt').writeAsBytesSync(odt);
      File('$prefix.docx').writeAsBytesSync(docx);
      final font = SfntFont.parse(
        File(
          '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
        ).readAsBytesSync(),
      );
      File(
        '$prefix-crisp.pdf',
      ).writeAsBytesSync(OfficePdfExport.word(document, font: font));
    }
  });

  for (final wrap in [
    PictureWrap.square,
    PictureWrap.tight,
    PictureWrap.through,
  ]) {
    test(
      '${wrap.name} cell pictures wrap only their cell across round trips',
      () async {
        final image = PngBytes.rgba(
          width: 40,
          height: 36,
          plot: (x, y, rgba) {
            rgba[0] = 68;
            rgba[1] = 175;
            rgba[2] = 213;
            rgba[3] = 255;
          },
        );
        final picture = OfficeVisual(
          kind: OfficeVisualKind.picture,
          width: 40,
          height: 36,
          imageBytes: image,
          picture: PictureAdjust(
            wrap: wrap,
            wrapDistR: 4,
            wrapOutline: wrap == PictureWrap.square
                ? null
                : PictureWrapOutline(const [
                    (x: 0, y: 0),
                    (x: 16200, y: 0),
                    (x: 16200, y: 21600),
                    (x: 0, y: 21600),
                  ]),
          ),
        );
        WmlParagraph paragraph(String text) => WmlParagraph(
          properties: WmlParagraphProps(
            lineSpacingRule: WmlLineSpacingRule.exact,
            lineSpacing: 18,
            spacingBefore: 0,
            spacingAfter: 0,
          ),
          inlines: [WmlRun(text: text)],
        );
        final owner = paragraph('Owner')
          ..inlines.add(
            WmlRun(
              text: '',
              inlineVisual: WmlVisual(visual: picture),
            ),
          );
        final table = WmlTable(
          grid: [120, 120],
          properties: WmlTableProps(cellMargin: 0, fixedLayout: true),
          rows: [
            WmlTableRow(
              cells: [
                WmlTableCell(
                  blocks: [owner, paragraph('Beside'), paragraph('Below')],
                ),
                WmlTableCell(blocks: [paragraph('Neighbor')]),
              ],
            ),
          ],
        );
        final document = WmlDocument(
          sections: [
            WmlSection(blocks: [table]),
          ],
        );
        final odt = OdtDocumentWriter.writeBytes(document);
        final docx = WordSerializer().writeBytes(document);
        for (final reopened in [
          document,
          await OdtDocumentReader.readBytes(odt),
          WordDeserializer().readBytes(docx),
        ]) {
          final page = WordLayoutEngine(
            font: null,
          ).layout(reopened).pages.single;
          final box = page.frames.singleWhere(
            (box) => box.isParagraphAnchoredPicture,
          );
          expect(box.visual!.picture.wrap, wrap);
          expect(box.visual!.imageBytes, orderedEquals(image));
          expect(page.lines.map((line) => line.text), [
            'Owner',
            'Beside',
            'Below',
            'Neighbor',
          ]);
          final margin = reopened.sections.single.margins.left;
          final wrappedX = margin + (wrap == PictureWrap.square ? 44 : 34);
          expect(page.lines.map((line) => line.x), [
            wrappedX,
            wrappedX,
            margin,
            margin + 120,
          ]);
          expect(page.lines.map((line) => line.y), [
            box.y,
            box.y + 18,
            box.y + 36,
            box.y,
          ]);
        }

        final prefix =
            Platform.environment['CRISP_WRITER_CELL_SIDE_WRAP_FIXTURE'];
        if (prefix != null) {
          final stem = '$prefix-${wrap.name}';
          File('$stem.odt').writeAsBytesSync(odt);
          File('$stem.docx').writeAsBytesSync(docx);
          final font = SfntFont.parse(
            File(
              '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
            ).readAsBytesSync(),
          );
          File(
            '$stem-crisp.pdf',
          ).writeAsBytesSync(OfficePdfExport.word(document, font: font));
        }

        // The cell border encloses the drawing even if its text ends sooner.
        table.rows.first.cells.first.blocks.removeRange(1, 3);
        final shortPage = WordLayoutEngine(
          font: null,
        ).layout(document).pages.single;
        final cell = shortPage.frames.firstWhere(
          (box) => box.kind == LaidOutBoxKind.tableCell,
        );
        final ink = shortPage.frames.singleWhere(
          (box) => box.isParagraphAnchoredPicture,
        );
        expect(cell.y + cell.height, greaterThanOrEqualTo(ink.y + ink.height));
      },
    );
  }

  for (final wrap in [PictureWrap.topAndBottom, PictureWrap.square]) {
    test(
      '${wrap.name} picture follows its cell paragraph across a split row',
      () {
        WmlParagraph paragraph(String text) => WmlParagraph(
          properties: WmlParagraphProps(
            lineSpacingRule: WmlLineSpacingRule.exact,
            lineSpacing: 18,
            spacingBefore: 0,
            spacingAfter: 0,
          ),
          inlines: [WmlRun(text: text)],
        );
        final picture = OfficeVisual(
          kind: OfficeVisualKind.picture,
          imageBytes: _png,
          width: 24,
          height: 36,
          offsetY: wrap == PictureWrap.square ? 18 : 0,
          picture: PictureAdjust(wrap: wrap, wrapDistB: 6),
        );
        final owner = paragraph('Owner')
          ..inlines.add(
            WmlRun(
              text: '',
              inlineVisual: WmlVisual(visual: picture),
            ),
          );
        final table = WmlTable(
          grid: [140],
          properties: WmlTableProps(cellMargin: 0),
          rows: [
            WmlTableRow(
              cells: [
                WmlTableCell(
                  blocks: [
                    paragraph('First'),
                    paragraph('Second'),
                    owner,
                    for (var index = 0; index < 8; index++)
                      paragraph('Later$index'),
                  ],
                ),
              ],
            ),
          ],
        );
        final document = WmlDocument(
          sections: [
            WmlSection(
              pageSize: const WmlPageSize(width: 190, height: 130),
              margins: const WmlPageMargins(
                left: 15,
                top: 15,
                right: 15,
                bottom: 15,
              ),
              blocks: [paragraph('Before'), table],
            ),
          ],
        );
        final pages = WordLayoutEngine(font: null).layout(document).pages;
        expect(pages.length, greaterThan(1));
        expect(pages.first.lines.map((line) => line.text), contains('Second'));
        final page = pages.singleWhere(
          (page) => page.frames.any((box) => identical(box.visual, picture)),
        );
        expect(page, same(pages[1]));
        final box = page.frames.singleWhere(
          (box) => identical(box.visual, picture),
        );
        final line = page.lines.singleWhere(
          (line) => identical(owner, line.sourceParagraph),
        );
        expect(box.isParagraphAnchoredPicture, isTrue);
        if (wrap == PictureWrap.square) {
          expect(box.y, closeTo(line.y + 18, 0.051));
        } else {
          expect(line.y, closeTo(box.y + box.height + 6, 0.051));
        }
      },
    );
  }

  for (final firstParagraph in [false, true]) {
    final label = firstParagraph ? 'first-paragraph' : 'cell-flow';
    test('ODT $label retains its picture and cell constraints', () async {
      final floatStyle =
          '<style:style style:name="Float" style:family="graphic">'
          '<style:graphic-properties style:horizontal-pos="from-left" '
          'style:horizontal-rel="paragraph" style:vertical-pos="from-top" '
          'style:vertical-rel="paragraph" style:wrap="parallel" '
          'style:flow-with-text="true" '
          'style:number-wrapped-paragraphs="${firstParagraph ? '1' : 'no-limit'}"/>'
          '</style:style>';
      final offset = firstParagraph ? 0.0 : 105.0;
      final frame = _image(
        anchor: 'paragraph',
        width: '40pt',
        frameAttributes:
            'draw:style-name="Float" svg:x="${offset}pt" svg:y="0pt"',
      );
      const grid =
          '<style:style style:name="Grid" style:family="table">'
          '<style:table-properties style:width="240pt" table:align="left"/>'
          '</style:style>'
          '<style:style style:name="Body" style:family="paragraph">'
          '<style:paragraph-properties '
          'xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0" '
          'fo:margin-top="0pt" fo:margin-bottom="0pt" fo:line-height="18pt"/>'
          '</style:style>';
      final paragraphs =
          '<text:p text:style-name="Body">$frame Owner</text:p>'
          '<text:p text:style-name="Body">Following</text:p>'
          '<text:p text:style-name="Body">Below</text:p>';
      final body =
          '<table:table table:style-name="Grid">'
          '<table:table-column table:number-columns-repeated="2"/>'
          '<table:table-row><table:table-cell>$paragraphs</table:table-cell>'
          '<table:table-cell><text:p text:style-name="Body">Neighbor</text:p>'
          '</table:table-cell></table:table-row></table:table>';
      await expectLater(
        OdtDocumentReader.readBytes(
          _odt(paragraphs, styles: grid + floatStyle),
        ),
        throwsA(isA<UnsupportedError>()),
      );
      final pixels = PngBytes.rgba(
        width: 40,
        height: 36,
        plot: (x, y, rgba) {
          rgba[0] = 68;
          rgba[1] = 175;
          rgba[2] = 213;
          rgba[3] = 255;
        },
      );
      final document = await OdtDocumentReader.readBytes(
        _odt(
          body,
          styles: grid + floatStyle,
          files: {'Pictures/image.png': pixels},
        ),
      );
      final odt = OdtDocumentWriter.writeBytes(document);
      final package = OpcPackage.openBytes(odt);
      final xml = package.getPart('/content.xml')!.readText();
      expect(xml, contains('style:flow-with-text="true"'));
      if (firstParagraph) {
        expect(xml, contains('style:number-wrapped-paragraphs="1"'));
      }
      for (final source in [document, await OdtDocumentReader.readBytes(odt)]) {
        final page = WordLayoutEngine(font: null).layout(source).pages.single;
        final box = page.frames.singleWhere(
          (box) => box.isParagraphAnchoredPicture,
        );
        final picture = box.visual!;
        expect(picture.offsetX, offset);
        expect(picture.picture.wrapOnlyFirstParagraph, firstParagraph);
        expect(picture.imageBytes, orderedEquals(pixels));
        final left = source.sections.single.margins.left;
        expect(box.x, left + (firstParagraph ? 0 : 80));
        expect(page.lines.map((line) => line.text), [
          'Owner',
          'Following',
          'Below',
          'Neighbor',
        ]);
        final wrappedX = firstParagraph
            ? box.x + box.width + picture.picture.wrapDistR
            : left;
        expect(page.lines.map((line) => line.x), [
          wrappedX,
          left,
          left,
          left + 120,
        ]);
        expect(page.lines[1].y, box.y + (firstParagraph ? 36 : 18));
        expect(page.lines.last.y, box.y);
      }

      final prefix = Platform.environment['CRISP_WRITER_CELL_FLOW_FIXTURE'];
      if (prefix != null) {
        final stem = '$prefix-$label';
        File('$stem.odt').writeAsBytesSync(odt);
        final font = SfntFont.parse(
          File(
            '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
          ).readAsBytesSync(),
        );
        File(
          '$stem-crisp.pdf',
        ).writeAsBytesSync(OfficePdfExport.word(document, font: font));
      }
    });
  }

  test(
    'pictures in body table cells and authored notes remain independently owned',
    () async {
      final document = await OdtDocumentReader.readBytes(
        _odt(
          '<table:table><table:table-row><table:table-cell>'
          '<text:p>${_image()}${_citation('cell', '(C)')}</text:p>'
          '</table:table-cell></table:table-row></table:table>'
          '<text:p>Anchor<text:note text:id="n1" text:note-class="footnote">'
          '<text:note-citation>1</text:note-citation><text:note-body>'
          '<text:p>${_image()}${_citation('foot', '(F)')}</text:p>'
          '</text:note-body></text:note></text:p>'
          '<text:p>Anchor<text:note text:id="n2" text:note-class="endnote">'
          '<text:note-citation>1</text:note-citation><text:note-body>'
          '<text:p>${_image()}${_citation('end', '(E)')}</text:p>'
          '</text:note-body></text:note></text:p>',
        ),
      );
      expect(_pictures(document).length, 3);
      expect(
        WordZotero.fields(document).map((field) => field.citation!.citationId),
        ['cell', 'foot', 'end'],
      );
      expect(document.footnotes.single.paragraphs.single.text, '\uFFFC(F)');
      expect(document.endnotes.single.paragraphs.single.text, '\uFFFC(E)');
    },
  );

  test(
    'literal whitespace and Unicode retain field offsets across a picture',
    () async {
      final document = await OdtDocumentReader.readBytes(
        _odt(
          '<text:p>😀 العربية ${_image()} ${_citation('unicode', '(ع)')} tail</text:p>',
        ),
      );
      final field = WordZotero.fields(document).single;
      expect(field.paragraph.text.substring(field.start, field.end), '(ع)');
      expect(field.paragraph.text, '😀 العربية \uFFFC (ع) tail');
    },
  );

  test(
    'an inline picture inside a citation is refused even at its final text offset',
    () async {
      for (final content in ['${_image()}X', 'X${_image()}', _image()]) {
        await expectLater(
          OdtDocumentReader.readBytes(
            _odt('<text:p>${_citation('inside', content)}</text:p>'),
          ),
          throwsA(isA<FormatException>()),
        );
      }
    },
  );

  final invalidFrames = <String, String>{
    'floating anchor': _image(anchor: 'paragraph'),
    'missing raster': _image(href: 'Pictures/missing.png'),
    'external URL': _image(href: 'https://example.test/p.png'),
    'absolute package path': _image(href: '/Pictures/image.png'),
    'parent traversal': _image(href: 'Pictures/../Pictures/image.png'),
    'encoded parent traversal': _image(
      href: 'Pictures/%2e%2e/Pictures/image.png',
    ),
    'encoded slash': _image(href: 'Pictures%2fimage.png'),
    'backslash': _image(href: 'Pictures\\image.png'),
    'query': _image(href: 'Pictures/image.png?load=1'),
    'fragment': _image(href: 'Pictures/image.png#part'),
    'nonpicture package part': _image(href: 'content.xml'),
    'percent extent': _image(width: '100%'),
    'zero extent': _image(height: '0pt'),
    'overlarge extent': _image(width: '4001pt'),
    'nonfinite extent': _image(width: 'NaNpt'),
    'transformed frame': _image(frameAttributes: 'draw:transform="rotate(1)"'),
    'text box child': _image(
      children: '<draw:text-box><text:p>Hidden</text:p></draw:text-box>',
    ),
    'image alternative': _image(
      children: '<draw:image xlink:href="Pictures/image.png"/>',
    ),
    'event listeners': _image(children: '<office:event-listeners/>'),
    'nested alt markup': _image(
      children: '<svg:desc><text:span>Hidden</text:span></svg:desc>',
    ),
    'duplicate title': _image(
      children: '<svg:title>A</svg:title><svg:title>B</svg:title>',
    ),
    'image href behavior': _image(imageAttributes: 'xlink:show="new"'),
    'MIME mismatch': _image(imageAttributes: 'draw:mime-type="image/jpeg"'),
    'authored nonbreaking space in frame': _image(children: '&#160;'),
  };
  for (final entry in invalidFrames.entries) {
    test(
      'refuses ${entry.key} without publishing a partial document',
      () async {
        await expectLater(
          OdtDocumentReader.readBytes(
            _odt('<text:p>Before${entry.value}After</text:p>'),
          ),
          throwsA(anyOf(isA<UnsupportedError>(), isA<FormatException>())),
        );
      },
    );
  }

  test(
    'unrelated drawing observations remain refused after a valid picture',
    () async {
      await expectLater(
        OdtDocumentReader.readBytes(
          _odt(
            '<text:p>${_image()}<draw:object xlink:href="Object1"/></text:p>',
          ),
        ),
        throwsA(isA<UnsupportedError>()),
      );
    },
  );

  test(
    'valid picture cannot launder a picture in an ignored style story',
    () async {
      final bytes = _odt(
        '<text:p>${_image()}</text:p>',
        styles:
            '<style:style style:name="Unused" style:family="paragraph">'
            '<draw:frame text:anchor-type="as-char">'
            '<draw:image xlink:href="Pictures/image.png"/>'
            '</draw:frame></style:style>',
      );
      await expectLater(
        OdtDocumentReader.readBytes(bytes),
        throwsA(isA<UnsupportedError>()),
      );
    },
  );

  test('missing and cyclic graphic styles cannot be ignored', () async {
    final image = _image(frameAttributes: 'draw:style-name="G"');
    for (final styles in [
      '',
      '<style:style style:name="G" style:family="graphic" style:parent-style-name="G"/>',
    ]) {
      await expectLater(
        OdtDocumentReader.readBytes(
          _odt('<text:p>$image</text:p>', styles: styles),
        ),
        throwsA(isA<FormatException>()),
      );
    }
  });

  test('active graphic formatting is not silently flattened', () async {
    await expectLater(
      OdtDocumentReader.readBytes(
        _odt(
          '<text:p>${_image(frameAttributes: 'draw:style-name="G"')}</text:p>',
          styles:
              '<style:style style:name="G" style:family="graphic">'
              '<style:graphic-properties draw:opacity="50%"/></style:style>',
        ),
      ),
      throwsA(isA<UnsupportedError>()),
    );
  });

  test('embedded malformed raster and oversized data are refused', () async {
    for (final bytes in [
      Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]),
      Uint8List(4 * 1024 * 1024 + 1),
    ]) {
      await expectLater(
        OdtDocumentReader.readBytes(
          _odt(
            '<text:p>${_image()}</text:p>',
            files: {'Pictures/image.png': bytes},
          ),
        ),
        throwsA(anyOf(isA<FormatException>(), isA<ZipException>())),
      );
    }
  });

  test(
    'duplicate references count towards the document image budget',
    () async {
      await expectLater(
        OdtDocumentReader.readBytes(
          _odt('<text:p>${List.filled(33, _image()).join()}</text:p>'),
        ),
        throwsA(isA<FormatException>()),
      );
    },
  );

  WmlRun nativePicture() => WmlRun(
    text: '\uFFFC',
    inlineVisual: WmlVisual(
      visual: OfficeVisual(
        kind: OfficeVisualKind.picture,
        title: 'Object',
        imageBytes: Uint8List.fromList(_png),
        width: 24,
        height: 36,
        picture: PictureAdjust(
          altTitle: 'Title',
          altDescription: 'Description',
        ),
      ),
    ),
  );

  test('a picture in a vertical continuation survives ODT and DOCX', () async {
    final doc = WmlDocument(
      sections: [
        WmlSection(
          blocks: [
            WmlTable(
              grid: [100],
              rows: [
                WmlTableRow(
                  cells: [
                    WmlTableCell(
                      vMerge: WmlVMerge.restart,
                      blocks: [WmlParagraph()],
                    ),
                  ],
                ),
                WmlTableRow(
                  cells: [
                    WmlTableCell(
                      vMerge: WmlVMerge.cont,
                      blocks: [
                        WmlParagraph(inlines: [nativePicture()]),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ],
    );
    final reopened = await OdtDocumentReader.readBytes(
      OdtDocumentWriter.writeBytes(doc),
    );
    final docx = WordDeserializer().readBytes(
      WordSerializer().writeBytes(reopened),
    );
    for (final saved in [reopened, docx]) {
      final table = saved.sections.single.blocks.whereType<WmlTable>().single;
      final continuation = table.rows.last.cells.single;
      final paragraph = continuation.blocks.single as WmlParagraph;
      final run = paragraph.inlines.whereType<WmlRun>().single;
      expect(continuation.vMerge, WmlVMerge.cont);
      expect(run.inlineVisual?.visual.imageBytes, orderedEquals(_png));
      expect(run.inlineVisual?.visual.picture.altDescription, 'Description');
    }
  });

  WmlDocument nativeDocument(WmlRun picture) => WmlDocument(
    sections: [
      WmlSection(
        blocks: [
          WmlParagraph(
            inlines: [
              WmlRun(text: 'Before'),
              picture,
              WmlRun(text: 'After'),
            ],
          ),
        ],
      ),
    ],
  );

  for (final mutation in <String, void Function(WmlRun)>{
    'mixed placeholder text': (run) => run.text = 'Before\uFFFC',
    'missing picture bytes': (run) =>
        run.inlineVisual!.visual.imageBytes = null,
    'floating wrapping': (run) =>
        run.inlineVisual!.visual.picture.wrap = PictureWrap.square,
    'rotation': (run) => run.inlineVisual!.visual.picture.rotationDeg = 90,
    'crop': (run) => run.inlineVisual!.visual.picture.cropLeft = 0.1,
    'aspect unlocking': (run) =>
        run.inlineVisual!.visual.picture.lockAspect = false,
    'transparency': (run) =>
        run.inlineVisual!.visual.picture.transparency = 0.5,
    'nonpicture kind': (run) =>
        run.inlineVisual!.visual.kind = OfficeVisualKind.chartBar,
    'unpaired alt title surrogate': (run) =>
        run.inlineVisual!.visual.picture.altTitle = String.fromCharCode(0xd800),
    'invalid XML alt description': (run) =>
        run.inlineVisual!.visual.picture.altDescription = '\u0000',
  }.entries) {
    test('explicit output refuses ${mutation.key} atomically', () {
      final run = nativePicture();
      mutation.value(run);
      final document = nativeDocument(run);
      final paragraph = document.paragraphs.single;
      final before = paragraph.text;
      final inlines = [...paragraph.inlines];
      final imageBytes = run.inlineVisual!.visual.imageBytes;
      final byteCopy = imageBytes == null ? null : [...imageBytes];
      expect(
        () => OdtDocumentWriter.writeEditableZoteroBytes(document),
        throwsA(anyOf(isA<UnsupportedError>(), isA<FormatException>())),
      );
      expect(document.paragraphs.single, same(paragraph));
      expect(paragraph.inlines, orderedEquals(inlines));
      expect(paragraph.text, before);
      expect(run.inlineVisual!.visual.imageBytes, same(imageBytes));
      if (byteCopy != null) expect(imageBytes, orderedEquals(byteCopy));
      expect(document.package, isNull);
    });
  }

  test('explicit output refuses shared picture owners', () {
    for (final shareWrapper in [false, true]) {
      final first = nativePicture();
      final second = WmlRun(
        text: '\uFFFC',
        inlineVisual: shareWrapper
            ? first.inlineVisual
            : WmlVisual(visual: first.inlineVisual!.visual),
      );
      final document = nativeDocument(first);
      document.paragraphs.single.inlines.add(second);
      expect(
        () => OdtDocumentWriter.writeEditableZoteroBytes(document),
        throwsA(isA<UnsupportedError>()),
      );
      expect(document.paragraphs.single.inlines.last, same(second));
    }
  });

  test('explicit output refuses unsupported picture story ownership', () {
    final picture = nativePicture();
    final document = WmlDocument(
      sections: [
        WmlSection(
          header: [
            WmlParagraph(inlines: [picture]),
          ],
        ),
      ],
    );
    expect(
      () => OdtDocumentWriter.writeEditableZoteroBytes(document),
      throwsA(isA<UnsupportedError>()),
    );
    expect(
      document.sections.single.header.single.inlines.single,
      same(picture),
    );
  });

  test(
    'ordinary output writes one object position and accessibility metadata',
    () async {
      final document = nativeDocument(nativePicture());
      final bytes = OdtDocumentWriter.writeBytes(document);
      final package = OpcPackage.openBytes(bytes);
      final content = package.getPart('/content.xml')!.readText();
      expect(content, isNot(contains('\uFFFC')));
      expect(content, contains('<svg:title>Title</svg:title>'));
      expect(content, contains('<svg:desc>Description</svg:desc>'));
      final reopened = await OdtDocumentReader.readBytes(bytes);
      expect(reopened.paragraphs.single.text, 'Before\uFFFCAfter');
      expect(
        _pictures(reopened).single.inlineVisual!.visual.picture.altDescription,
        'Description',
      );
    },
  );

  test(
    'native picture run character properties survive editable ODT output',
    () async {
      final picture = nativePicture();
      picture.properties
        ..fontSizeHalfPoints = 88
        ..bold = true
        ..italic = true
        ..vertAlign = WmlVertAlign.superscript
        ..color = '123456';
      final document = nativeDocument(picture);
      final reopened = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeEditableZoteroBytes(document),
      );
      final properties = _pictures(reopened).single.properties;
      expect(properties.fontSizeHalfPoints, 88);
      expect(properties.bold, isTrue);
      expect(properties.italic, isTrue);
      expect(properties.vertAlign, WmlVertAlign.superscript);
      expect(properties.color, '123456');
    },
  );

  test(
    'equal picture titles produce distinct drawing identities across stories',
    () async {
      final first = nativePicture();
      final second = nativePicture();
      final third = nativePicture()..inlineVisual!.visual.title = 'Object 2';
      final unnamed = nativePicture()..inlineVisual!.visual.title = '';
      final document = nativeDocument(first);
      document.paragraphs.single.inlines.addAll([second, third, unnamed]);
      final header = nativePicture();
      document.sections.single.header.add(WmlParagraph(inlines: [header]));
      final package = OpcPackage.openBytes(
        OdtDocumentWriter.writeBytes(document),
      );
      final names = <String>[];
      for (final part in ['/content.xml', '/styles.xml']) {
        names.addAll(
          RegExp(r'draw:name="([^"]*)"')
              .allMatches(package.getPart(part)!.readText())
              .map((match) => match.group(1)!),
        );
      }
      expect(names.length, 5);
      expect(names.toSet().length, 5);
      expect(names, everyElement(isNotEmpty));
      expect(first.inlineVisual!.visual.title, 'Object');
      expect(second.inlineVisual!.visual.title, 'Object');
      expect(third.inlineVisual!.visual.title, 'Object 2');
      expect(unnamed.inlineVisual!.visual.title, isEmpty);
      expect(header.inlineVisual!.visual.title, 'Object');
      document.sections.single.header.clear();
      final reopened = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeEditableZoteroBytes(document),
      );
      expect(_pictures(reopened).length, 4);
      expect(
        _pictures(
          reopened,
        ).map((run) => run.inlineVisual!.visual.picture.altTitle),
        everyElement('Title'),
      );
    },
  );
}
