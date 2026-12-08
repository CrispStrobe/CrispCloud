import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:quds_office_engine/pdf_file.dart';
import 'package:test/test.dart';

void main() {
  test('page projection keeps local replacement and spans across pages', () {
    final file = PdfFile.open(_fixture());
    final first = PdfReadingSpan(0, 0, file.displayList(0).runs.first);
    final second = PdfReadingSpan(1, 0, file.displayList(1).runs.first);
    PdfReadingBlock replacement(String text, List<PdfReadingSpan> spans) =>
        PdfReadingBlock(
          text: text,
          role: 'Span',
          language: '',
          pageIndex: 0,
          spans: spans,
          isReplacement: true,
        );

    final crossPage = replacement('Whole phrase', [first, second]);
    expect(crossPage.textOnPage(0), first.run.text);
    expect(crossPage.textOnPage(1), second.run.text);
    expect(crossPage.textOnPage(2), isEmpty);
    expect(replacement('Spoken', [first]).textOnPage(0), 'Spoken');
    expect(replacement('', [first, second]).textOnPage(0), isEmpty);
    expect(replacement('Alt', []).textOnPage(0), 'Alt');
    expect(replacement('Alt', []).textOnPage(1), isEmpty);
  });

  test(
    'follows heading and paragraph tags across pages and retains uncovered text',
    () {
      final bytes = _fixture();
      final file = PdfFile.open(bytes);
      final lists = file.displayLists();
      expect(lists.map((list) => list.plainText), [
        'Left right Footer orphan',
        'Page two',
      ]);
      final blocks = PdfExtract.readingBlocks(
        file,
        lists: [
          for (final list in lists)
            PdfDisplayList(page: list.page, runs: list.runs),
        ],
      );
      expect(
        blocks.map(
          (block) => (
            block.role,
            block.pageIndex,
            block.language,
            block.text,
            block.isFallback,
          ),
        ),
        [
          ('H2', 0, 'en-US', 'right', false),
          ('P', 1, 'fr', 'Page two', false),
          ('P', 0, 'en-US', 'Left ', false),
          ('Unmapped', 0, 'en-US', ' orphan', true),
        ],
      );
      expect(blocks[0].spans.single.runIndex, 1);
      final prepared = PdfExtract.readingBlocksFromLists(
        structure: file.structTree,
        pageCount: file.pageCount,
        language: file.info.language,
        lists: [
          for (final list in lists)
            PdfDisplayList(page: list.page, runs: list.runs),
        ],
      );
      expect(
        prepared.map((block) => block.text),
        blocks.map((block) => block.text),
      );
      expect(
        prepared.first.spans.single.runIndex,
        blocks.first.spans.single.runIndex,
      );
      expect(blocks[0].selectedText((page, run) => (1, 4)), 'igh');
      expect(PdfExtract.readingOrder(file), 'right\nPage two\nLeft \n orphan');
      expect(
        PdfExtract.readingOrder(file, pageIndex: 0),
        'right\nLeft \n orphan',
      );
      expect(PdfExtract.readingBlocks(file, pageIndex: 2), isEmpty);
      expect(
        PdfExtract.readingBlocks(file, includeUnmapped: false),
        hasLength(3),
      );

      final destination = Platform.environment['CRISP_PDF_TAGGED_OUTPUT'];
      if (destination != null) {
        File('$destination/tagged-order.pdf').writeAsBytesSync(bytes);
      }
    },
  );

  test(
    'uses the exact MCR stream owner, scopes forms, and ignores duplicate refs',
    () {
      final file = PdfFile.open(_formFixture());
      final visual = file.displayList(0).runs;
      expect(visual.map((run) => run.text), [
        'First',
        'Second',
        'Wrapped form',
      ]);
      expect(visual.map((run) => run.markedContent?.stream?.id), [4, 5, 6]);
      final blocks = PdfExtract.readingBlocks(file);
      expect(blocks.map((block) => block.text), [
        'Wrapped form',
        'Second',
        'First',
      ]);
      expect(blocks.every((block) => !block.isFallback), isTrue);
      expect(
        blocks.expand((block) => block.spans).map((span) => span.runIndex),
        [2, 1, 0],
      );
    },
  );

  test(
    'retains a tagged form under an enclosing page MCID without a local MCID',
    () {
      final file = PdfFile.open(_formFixture(formHasMcid: false));
      final blocks = PdfExtract.readingBlocks(file);
      expect(blocks.map((block) => block.text), [
        'Second',
        'First',
        'Wrapped form',
      ]);
      expect(blocks.last.isFallback, isFalse);
    },
  );

  test(
    'suppresses empty replacements and uses alternate figure text without glyph spans',
    () {
      final file = PdfFile.open(_replacementFixture());
      final blocks = PdfExtract.readingBlocks(file);
      expect(
        blocks.map((block) => (block.role, block.text, block.isReplacement)),
        [
          ('H1', 'A title', true),
          ('P', '', true),
          ('Figure', 'A diagram', true),
          ('P', 'image words', false),
          ('P', 'label', false),
        ],
      );
      final title = blocks.first;
      expect(title.spans.map((span) => span.run.text), ['Cover ', 'title']);
      expect(title.selectedText((_, run) => run == 0 ? (0, 5) : null), 'Cover');
      expect(
        title.selectedText((_, run) => run == 0 ? (0, 6) : (0, 5)),
        'A title',
      );
      expect(blocks[1].selectedText((_, _) => (0, 4)), isEmpty);
      expect(blocks[2].spans, isEmpty);
      expect(blocks[2].pageIndex, 0);
      expect(blocks[3].spans.single.run.width, closeTo(42, .01));
      expect(
        PdfExtract.readingOrder(file),
        'A title\nA diagram\nimage words\nlabel',
      );
    },
  );

  test(
    'pending content redaction suppresses structural replacements and visible runs',
    () {
      final file = PdfFile.open(_replacementFixture());
      final runs = file.displayList(0).runs;
      final redactRun = runs.first;
      file.redactions.add(
        PdfRedactRect(
          pageIndex: 0,
          rect: PdfRect(
            x: redactRun.x,
            y: redactRun.y,
            width: redactRun.width,
            height: redactRun.height,
          ),
        ),
      );
      final blocks = PdfExtract.readingBlocks(file);
      expect(blocks.map((block) => block.text), [
        'title',
        '',
        'image words',
        'label',
      ]);
      final text = PdfExtract.readingOrder(file);
      expect(text, isNot(contains('Cover')));
      expect(text, isNot(contains('A title')));
      expect(text, isNot(contains('A diagram')));
    },
  );

  test('keeps content fallback for a damaged or untagged page', () {
    final file = PdfFile.open(_fixture(tagged: false));
    expect(PdfExtract.readingOrder(file), 'Left right orphan\nPage two');
    expect(PdfExtract.documentText(file), 'Left right Footer orphan\nPage two');
    expect(
      PdfExtract.readingBlocks(file).every((block) => block.isFallback),
      isTrue,
    );
    expect(PdfExtract.readingBlocks(file, includeUnmapped: false), isEmpty);
  });

  test('a clipped UTF-16 selection keeps an entire Unicode scalar', () {
    final span = PdfReadingSpan(
      0,
      0,
      const PdfTextRun(text: 'a😀b', x: 0, y: 0, width: 10, height: 10),
    );
    final block = PdfReadingBlock(
      role: 'P',
      language: 'en',
      pageIndex: 0,
      spans: [span],
      text: span.run.text,
    );
    expect(block.selectedText((_, _) => (1, 2)), '😀');
    expect(block.selectedText((_, _) => (2, 3)), '😀');
  });
}

const _font = '<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>';

String _stream(String contents, [String dictionary = '']) =>
    '<</Length ${contents.length} $dictionary>>\nstream\n$contents\nendstream';

String _show(String text, int x, int y) =>
    'BT /F1 14 Tf $x $y Td ($text) Tj ET';
String _marked(int id, String content) => '/P <</MCID $id>> BDC $content EMC';

Uint8List _fixture({bool tagged = true}) => _pdf([
  '<</Type/Catalog/Pages 2 0 R /Lang (en-US) '
      '${tagged ? '/MarkInfo<</Marked true>> /StructTreeRoot 8 0 R' : ''}>>',
  '<</Type/Pages/Count 2/Kids[3 0 R 4 0 R]>>',
  '<</Type/Page/Parent 2 0 R/MediaBox[0 0 300 400]/Resources<</Font<</F1 7 0 R>>>>/Contents 5 0 R /StructParents 0>>',
  '<</Type/Page/Parent 2 0 R/MediaBox[0 0 300 400]/Resources<</Font<</F1 7 0 R>>>>/Contents 6 0 R /StructParents 1>>',
  _stream(
    '${_marked(0, _show('Left ', 30, 320))} ${_marked(1, _show('right', 200, 320))}'
    ' /Artifact BMC ${_show(' Footer', 30, 10)} EMC ${_show(' orphan', 30, 300)}',
  ),
  _stream(_marked(0, _show('Page two', 30, 320))),
  _font,
  '<</Type/StructTreeRoot/K 9 0 R/RoleMap<</SectionTitle/H2>> /ParentTree 13 0 R /ParentTreeNextKey 2>>',
  '<</Type/StructElem/S/Document/P 8 0 R/K[10 0 R 11 0 R 12 0 R]>>',
  '<</Type/StructElem/S/SectionTitle/P 9 0 R/Pg 3 0 R/K[1 1]>>',
  '<</Type/StructElem/S/P/P 9 0 R/Pg 4 0 R/Lang(fr)/K<</Type/MCR/MCID 0>>>>',
  '<</Type/StructElem/S/P/P 9 0 R/Pg 3 0 R/K 0>>',
  '<</Nums[0 [12 0 R 10 0 R] 1 [11 0 R]]>>',
]);

Uint8List _formFixture({bool formHasMcid = true}) => _pdf([
  '<</Type/Catalog/Pages 2 0 R/StructTreeRoot 8 0 R>>',
  '<</Type/Pages/Count 1/Kids[3 0 R]>>',
  '<</Type/Page/Parent 2 0 R/MediaBox[0 0 300 400]/Resources<</Font<</F1 7 0 R>> '
      '/XObject<</Fm 6 0 R>> /Properties<</Named<</MCID 3>>>>>>/Contents[4 0 R 5 0 R]>>',
  _stream('${_marked(3, _show('First', 30, 350))} % stream comment'),
  _stream(
    '/P /Named BDC ${_show('Second', 30, 330)} EMC ${_marked(4, '/Fm Do')}',
  ),
  _stream(
    formHasMcid
        ? _marked(3, _show('Wrapped form', 30, 310))
        : _show('Wrapped form', 30, 310),
    '/Type/XObject/Subtype/Form/BBox[0 0 300 400]/Resources<</Font<</F1 7 0 R>>>>',
  ),
  _font,
  '<</Type/StructTreeRoot/K[9 0 R 10 0 R 11 0 R 12 0 R]>>',
  '<</Type/StructElem/S/P/P 8 0 R/Pg 3 0 R/K<</Type/MCR/MCID 3/Stm 6 0 R>>>>',
  '<</Type/StructElem/S/P/P 8 0 R/Pg 3 0 R/K<</Type/MCR/MCID 3/Stm 5 0 R>>>>',
  '<</Type/StructElem/S/P/P 8 0 R/Pg 3 0 R/K<</Type/MCR/MCID 3/Stm 4 0 R>>>>',
  '<</Type/StructElem/S/P/P 8 0 R/Pg 3 0 R/K[4 4]>>',
]);

Uint8List _replacementFixture() => _pdf([
  '<</Type/Catalog/Pages 2 0 R/StructTreeRoot 7 0 R>>',
  '<</Type/Pages/Count 1/Kids[3 0 R]>>',
  '<</Type/Page/Parent 2 0 R/MediaBox[0 0 300 400]/Resources<</Font<</F1 5 0 R>>'
      '/XObject<</Img 6 0 R>>>>/Annots[13 0 R]/Contents 4 0 R>>',
  _stream(
    '${_marked(1, _show('Cover ', 30, 350))} ${_marked(2, _show('title', 90, 350))} '
    '${_marked(3, _show('suppress me', 30, 320))} '
    '/Span <</MCID 4/ActualText (image words)>> BDC q 42 0 0 20 30 250 cm /Img Do Q EMC '
    '${_marked(5, _show('label', 30, 230))}',
  ),
  _font,
  _stream(
    '00>',
    '/Type/XObject/Subtype/Image/Width 1/Height 1/ColorSpace/DeviceGray/BitsPerComponent 8/Filter/ASCIIHexDecode',
  ),
  '<</Type/StructTreeRoot/K[8 0 R 9 0 R 10 0 R 11 0 R 12 0 R]>>',
  '<</Type/StructElem/S/H1/P 7 0 R/Pg 3 0 R /ActualText (A title)/K[1 2]>>',
  '<</Type/StructElem/S/P/P 7 0 R/Pg 3 0 R /ActualText ()/K 3>>',
  '<</Type/StructElem/S/Figure/P 7 0 R/Pg 3 0 R /Alt (A diagram)/K 40>>',
  '<</Type/StructElem/S/P/P 7 0 R/Pg 3 0 R/K 4>>',
  '<</Type/StructElem/S/P/P 7 0 R/Pg 3 0 R/K[5 <</Type/OBJR/Pg 3 0 R/Obj 13 0 R>>]>>',
  '<</Type/Annot/Subtype/Link/P 3 0 R/Rect[30 200 70 245]/Contents (label)/A<</S/URI/URI(https://example.test/)>>>>',
]);

Uint8List _pdf(List<String> objects) {
  final out = StringBuffer('%PDF-1.7\n');
  final offsets = [0];
  for (final (index, object) in objects.indexed) {
    offsets.add(out.length);
    out.write('${index + 1} 0 obj\n$object\nendobj\n');
  }
  final xref = out.length;
  out.write('xref\n0 ${offsets.length}\n0000000000 65535 f \n');
  for (final offset in offsets.skip(1)) {
    out.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  out.write(
    'trailer<</Size ${offsets.length}/Root 1 0 R>>\nstartxref\n$xref\n%%EOF\n',
  );
  return Uint8List.fromList(ascii.encode(out.toString()));
}
