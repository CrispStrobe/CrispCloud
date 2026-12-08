import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:quds_office_engine/quds_office_engine_optional.dart';
import 'package:test/test.dart';

void main() {
  test('OfficeFontResolver picks covering primary and fallbacks', () {
    final SfntFont? latin = _tryLatin();
    final SfntFont? arabic = _tryArabic();
    if (latin == null) {
      markTestSkipped('No Latin TTF available');
      return;
    }
    if (arabic == null) {
      final OfficeFontSet single = OfficeFontResolver.covering(
        <String>['Hello'],
        <SfntFont>[latin],
      );
      expect(single.primary, same(latin));
      expect(single.fallbacks, isEmpty);
      return;
    }
    final OfficeFontSet set = OfficeFontResolver.covering(
      <String>['Hello', 'مرحبا'],
      <SfntFont>[latin, arabic],
    );
    expect(set.primary, isNotNull);
    expect(set.embeddable.length, greaterThanOrEqualTo(1));
    expect(set.faceFor('H'.runes.first), isNotNull);
    expect(set.faceFor('م'.runes.first), isNotNull);
  });

  test('multi-face PDF embeds distinct font resources', () {
    final SfntFont? latin = _tryLatin();
    final SfntFont? arabic = _tryArabic();
    if (latin == null || arabic == null) {
      markTestSkipped('Need Latin + Arabic TTF for multi-face embed');
      return;
    }
    if (latin.glyphIdFor('م'.runes.first) != 0) {
      markTestSkipped('Latin face already covers Arabic; cannot force F3');
      return;
    }
    final WmlDocument doc = WmlDocument(
      sections: <WmlSection>[
        WmlSection(
          blocks: <WmlBlock>[
            WmlParagraph(
              inlines: <WmlInline>[
                WmlRun(text: 'Hello '),
                WmlRun(text: 'مرحبا'),
              ],
            ),
          ],
        ),
      ],
    );
    final Uint8List pdf = OfficePdfExport.word(
      doc,
      fonts: OfficeFontSet(primary: latin, fallbacks: <SfntFont>[arabic]),
      title: 'MultiFace',
    );
    final String ascii = utf8.decode(pdf, allowMalformed: true);
    expect(ascii, contains('/F1'));
    expect(ascii, contains('/F3'));
    expect('/FontFile2'.allMatches(ascii).length, greaterThanOrEqualTo(2));
  });

  test('PdfSaveOptions emits PDF/A and tagged catalog markers', () {
    final PdfDocument pdf = PdfDocument(title: 'Tagged', author: 'Wave4');
    final PdfCanvas canvas = PdfCanvas(200, 200);
    canvas.fillRect(0, 0, 200, 200, 'FFFFFF');
    canvas.showLatin(x: 20, y: 40, fontSize: 12, text: 'Hi', color: '000000');
    canvas.endText();
    pdf.addPage(PdfPage(width: 200, height: 200, content: canvas.toStream()));
    pdf.addOutline(const PdfOutlineItem(title: 'Intro', pageIndex: 0));
    final Uint8List bytes = pdf.save(
      options: const PdfSaveOptions(pdfA: true, tagged: true),
    );
    final String ascii = utf8.decode(bytes, allowMalformed: true);
    expect(ascii, contains('/Metadata'));
    expect(ascii, contains('/OutputIntent'));
    expect(ascii, contains('/MarkInfo'));
    expect(ascii, contains('/StructTreeRoot'));
    expect(ascii, contains('pdfaid:part'));
    expect(ascii, contains('Intro'));
  });

  test('image archive embeds a genuine ICC profile and respects page limits', () {
    final document = PdfFile.open(PdfImageArchive.write(
      width: 2,
      height: 1,
      rgba: Uint8List.fromList([20, 40, 60, 255, 0, 0, 0, 0]),
      title: 'Rötlich & Weiß',
    ));
    expect(document.pdfAProfile, 'PDF/A-2B');
    expect(document.info.title, 'Rötlich & Weiß');
    expect(document.pageAt(0).width, 6);
    expect(document.pageAt(0).height, 3);
    final image = document.displayList(0).ops.whereType<PdfDrawImage>().single;
    expect(image.bytes, [20, 40, 60, 255, 255, 255]);
    final store = document.store;
    final root = store.asDict(store.xref.trailer['Root'])!;
    expect(root['MarkInfo'], isNull);
    final intents = store.asArray(root['OutputIntents'])!;
    final intent = store.asDict(intents.items.single)!;
    final profile = store.streamBytes(intent['DestOutputProfile'])!;
    expect(ascii.decode(profile.sublist(36, 40)), 'acsp');
    expect(ascii.decode(profile.sublist(16, 20)), 'RGB ');
    expect(ByteData.sublistView(profile).getUint32(0), profile.length);
    expect(
      () => PdfImageArchive.write(width: 2, height: 1, rgba: Uint8List(3)),
      throwsFormatException,
    );
    expect(
      () => PdfImageArchive.write(width: 4801, height: 1, rgba: Uint8List(4801 * 4)),
      throwsFormatException,
    );
  });

  test('assembles encoded archival pages in order with independent dimensions', () {
    final landscape = PdfImageArchive.encodePage(
      width: 10,
      height: 2,
      rgba: Uint8List(80),
    );
    final portrait = PdfImageArchive.encodePage(
      width: 2,
      height: 10,
      rgba: Uint8List.fromList(List.generate(80, (i) => i % 4 == 3 ? 255 : 0)),
    );
    final pdf = PdfFile.open(PdfImageArchive.writePages([portrait, landscape]));
    expect(pdf.pdfAProfile, 'PDF/A-2B');
    expect(pdf.pageCount, 2);
    expect((pdf.pageAt(0).width, pdf.pageAt(0).height), (3.0, 15.0));
    expect((pdf.pageAt(1).width, pdf.pageAt(1).height), (15.0, 3.0));
    expect(pdf.displayList(0).ops.whereType<PdfDrawImage>().single.bytes,
        everyElement(0));
    expect(pdf.displayList(1).ops.whereType<PdfDrawImage>().single.bytes,
        everyElement(255));
    expect(() => PdfImageArchive.writePages([]), throwsFormatException);
  });

  test('archive stops reading pages once the PDF page limit is reached', () {
    final page = PdfImageArchive.encodePage(
      width: 1,
      height: 1,
      rgba: Uint8List(4),
    );
    Iterable<PdfImageArchivePage> pages() sync* {
      for (var index = 0; index <= PdfFile.maxPageCount; index++) {
        yield page;
      }
      fail('Read continued after the PDF page limit');
    }

    expect(() => PdfImageArchive.writePages(pages()), throwsFormatException);
  });

  test('archive keeps clipped web and internal links with archival flags', () {
    final first = PdfImageArchive.encodePage(
      width: 2,
      height: 2,
      rgba: Uint8List(16),
      pageSize: (width: 400.0, height: 300.0),
      links: [
        const PdfLinkAnnot(
          x: -10,
          y: 25,
          width: 70,
          height: 20,
          uri: 'https://example.test/scan?a=1',
        ),
        const PdfLinkAnnot(
          x: 70,
          y: 25,
          width: 30,
          height: 20,
          destPage: 1,
          destX: 35,
          destY: 40,
        ),
        const PdfLinkAnnot(
          x: 70,
          y: 25,
          width: 30,
          height: 20,
          uri: 'javascript:alert(1)',
        ),
        const PdfLinkAnnot(
          x: 70,
          y: 25,
          width: 30,
          height: 20,
          file: 'document.pdf',
        ),
        const PdfLinkAnnot(x: 70, y: 25, width: 30, height: 20, destPage: 99),
        const PdfLinkAnnot(
          x: 450,
          y: 25,
          width: 30,
          height: 20,
          uri: 'http://example.test',
        ),
        PdfLinkAnnot(
          x: 70,
          y: 25,
          width: 30,
          height: 20,
          uri: 'https://example.test/${'x' * 32768}',
        ),
      ],
    );
    final second = PdfImageArchive.encodePage(
      width: 2,
      height: 2,
      rgba: Uint8List(16),
      pageSize: (width: 520.0, height: 800.0),
    );
    final pdf = PdfFile.open(PdfImageArchive.writePages([first, second]));
    final links = pdf.annotsOn(0);
    expect(links, hasLength(2));
    expect(links.first.uri, 'https://example.test/scan?a=1');
    expect((links.first.rect.x, links.first.rect.width), (0.0, 60.0));
    expect(links.last.goToPage, 1);
    final store = pdf.store;
    final refs = store.asArray(pdf.pageRecs.first.dict['Annots'])!.items;
    for (final ref in refs) {
      expect(pdfCosInt(store.asDict(ref)!['F']), 4);
    }
    final action = store.asDict(store.asDict(refs.last)!['A'])!;
    final destination = store.asArray(action['D'])!;
    expect(destination.items.skip(2).map(pdfCosNumber), [35, 760, 0]);
  });

  test('archival bookmarks keep nested destinations and branch state', () {
    final first = PdfImageArchive.encodePage(
      width: 2,
      height: 2,
      rgba: Uint8List(16),
      pageSize: (width: 300.0, height: 400.0),
    );
    final second = PdfImageArchive.encodePage(
      width: 2,
      height: 2,
      rgba: Uint8List(16),
      pageSize: (width: 520.0, height: 800.0),
    );
    final pdf = PdfFile.open(
      PdfImageArchive.writePages(
        [first, second],
        outlines: const [
          PdfOutlineItem.group(
            title: 'Abschnitt (ä)',
            isOpen: false,
            children: [
              PdfOutlineItem(
                title: 'العربية 📖',
                pageIndex: 1,
                destX: 35,
                destY: 40,
                children: [PdfOutlineItem(title: 'Detail', pageIndex: 0)],
              ),
              PdfOutlineItem(
                title: 'Clipped',
                pageIndex: 0,
                destX: 900,
                destY: -10,
              ),
              PdfOutlineItem(title: 'Missing page', pageIndex: 99),
            ],
          ),
          PdfOutlineItem.group(title: 'Without destination', children: []),
          PdfOutlineItem(title: 'Appendix', pageIndex: 1, destY: double.nan),
        ],
      ),
    );
    final entries = pdf.outline!.children;
    expect(entries.map((item) => item.title), ['Abschnitt (ä)', 'Appendix']);
    final group = entries.first;
    expect(group.pageIndex, isNull);
    expect(group.children.map((item) => item.title), ['العربية 📖', 'Clipped']);
    expect(group.children.first.pageIndex, 1);
    expect(group.children.first.children.single.pageIndex, 0);

    final store = pdf.store;
    final catalog = store.asDict(PdfCosRef(pdf.catalogObjectId))!;
    final root = store.asDict(catalog['Outlines'])!;
    final groupDict = store.asDict(root['First'])!;
    final chapter = store.asDict(groupDict['First'])!;
    final clipped = store.asDict(groupDict['Last'])!;
    final appendix = store.asDict(root['Last'])!;
    expect(pdfCosInt(root['Count']), 2);
    expect(pdfCosInt(groupDict['Count']), -3);
    expect(pdfCosInt(chapter['Count']), 1);
    expect(groupDict['Dest'], isNull);
    expect(groupDict['Parent'], catalog['Outlines']);
    expect(groupDict['Next'], root['Last']);
    expect(appendix['Prev'], root['First']);
    expect(chapter['Parent'], root['First']);
    expect(chapter['Next'], groupDict['Last']);
    expect(clipped['Prev'], groupDict['First']);
    final dest = store.asArray(chapter['Dest'])!.items;
    expect(dest.first, PdfCosRef(pdf.pageRecs[1].objectId!));
    expect(dest.skip(2).map(pdfCosNumber), [35, 760, 0]);
    expect(store.asArray(clipped['Dest'])!.items.skip(2).map(pdfCosNumber), [
      300,
      400,
      0,
    ]);
  });

  test('archival bookmark titles stay within PDF/A string limits', () {
    final page = PdfImageArchive.encodePage(
      width: 2,
      height: 2,
      rgba: Uint8List(16),
    );
    final pdf = PdfFile.open(
      PdfImageArchive.writePages(
        [page],
        outlines: [
          PdfOutlineItem(title: '\u0000${'📖' * 17000}', pageIndex: 0),
        ],
      ),
    );
    final title = pdf.outline!.children.single.title;
    expect(title, ' ${'📖' * 8190}');
    final store = pdf.store;
    final catalog = store.asDict(PdfCosRef(pdf.catalogObjectId))!;
    final root = store.asDict(catalog['Outlines'])!;
    final item = store.asDict(root['First'])!;
    expect((item['Title'] as PdfCosString).bytes.length, lessThan(32768));
  });

  test('optional PptxMediaIo syncs media parts', () {
    final PmlPresentation deck = PmlPresentation(
      slides: <PmlSlide>[
        PmlSlide(
          id: 256,
          shapes: <PmlShape>[
            PmlShape(
              id: 2,
              name: 'Clip',
              mediaName: 'clip.mp4',
              mediaBytes: <int>[1, 2, 3, 4],
              transform: const PmlTransform(
                x: 0,
                y: 0,
                cx: 1000000,
                cy: 1000000,
              ),
            ),
          ],
        ),
      ],
    );
    final OpcPackage package = SlideSerializer().write(deck);
    final Map<PmlShape, String> ids = PptxMediaIo.sync(deck, package);
    expect(ids, isNotEmpty);
    final PackagePart? part = package.getPart('/ppt/media/clip.mp4');
    expect(part, isNotNull);
    expect(part!.readBytes(), <int>[1, 2, 3, 4]);

    deck.slides.first.shapes.first.mediaBytes.clear();
    PptxMediaIo.hydrate(deck, package);
    expect(deck.slides.first.shapes.first.mediaBytes, <int>[1, 2, 3, 4]);
  });
}

SfntFont? _tryLatin() {
  SfntFont? any;
  for (final String path in <String>[
    // Prefer the audited repository font from package or workspace root.
    '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
    'packages/quds_office_editor/fonts/LiberationSans-Regular.ttf',
    r'C:\Windows\Fonts\consola.ttf',
    r'C:\Windows\Fonts\cour.ttf',
    '/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf',
    r'C:\Windows\Fonts\arial.ttf',
    r'C:\Windows\Fonts\calibri.ttf',
    '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
  ]) {
    final SfntFont? font = _tryPath(path);
    if (font == null) {
      continue;
    }
    any ??= font;
    // Prefer a face that does not cover Arabic so a fallback is required.
    if (font.glyphIdFor('م'.runes.first) == 0) {
      return font;
    }
  }
  return any;
}

SfntFont? _tryArabic() {
  for (final String path in <String>[
    // Use a distinct bundled face so fallback embedding is deterministic.
    '../quds_office_editor/fonts/NotoNaskhArabic-Regular.ttf',
    'packages/quds_office_editor/fonts/NotoNaskhArabic-Regular.ttf',
    '/usr/share/fonts/truetype/noto/NotoNaskhArabic-Regular.ttf',
    r'C:\Windows\Fonts\NotoNaskhArabic-Regular.ttf',
    r'C:\Windows\Fonts\arial.ttf',
    r'C:\Windows\Fonts\tahoma.ttf',
  ]) {
    final SfntFont? font = _tryPath(path);
    if (font != null && font.glyphIdFor('م'.runes.first) != 0) {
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
