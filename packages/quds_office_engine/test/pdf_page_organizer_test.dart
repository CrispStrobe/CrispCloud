import 'dart:convert';
import 'dart:typed_data';

import 'package:quds_office_engine/pdf_file.dart';
import 'package:test/test.dart';

void main() {
  test('copies ordered vector pages, duplicates and a custom blank', () {
    final first = PdfFile.open(_fixture());
    final second = PdfFile.open(_fixture(name: 'More'));
    final bytes = PdfToolbox.organize([
      PdfOrganizedPage(second, 2, rotation: 90),
      PdfOrganizedPage(first, 0),
      const PdfOrganizedPage.blank(width: 300, height: 500, rotation: -90),
      PdfOrganizedPage(first, 0, rotation: -180),
    ], propertiesFrom: first);
    final output = PdfFile.open(bytes);

    expect(output.pageCount, 4);
    expect(_text(output), ['More 3', 'Original 1', '', 'Original 1']);
    expect(output.pageRecs.map((page) => page.info.rotate), [180, 0, 270, 180]);
    expect(output.pageAt(0).cropBox.llx, 20);
    expect(output.pageAt(0).bleedBox!.llx, 5);
    expect(output.pageAt(0).artBox!.lly, 15);
    expect(output.pageAt(2).width, 500);
    expect(output.pageAt(2).height, 300);
    expect(output.info.title, 'Original title');
    expect(output.info.author, 'Writer');
    expect(output.info.language, 'en-GB');
    expect(output.pageRecs.map((page) => page.info.label), [
      'A-7',
      'iv',
      '3',
      'iv',
    ]);
    expect(
      output.store.asDict(output.store.xref.trailer['Root'])!['StructTreeRoot'],
      isNull,
    );
    expect(output.pageDict(1)['StructParents'], isNull);
    expect(first.isDirty, isFalse);
    expect(_text(first), ['Original 1', 'Original 2', 'Original 3']);
    expect(second.isDirty, isFalse);
  });

  test('rewrites named, explicit, self and orphan link targets', () {
    final source = PdfFile.open(_fixture());
    final output = PdfFile.open(
      PdfToolbox.organize([
        PdfOrganizedPage(source, 2),
        PdfOrganizedPage(source, 0),
        PdfOrganizedPage(source, 0, rotation: 90),
        PdfOrganizedPage(source, 2, rotation: 180),
      ]),
    );

    for (final index in [1, 2]) {
      final links = output
          .annotsOn(index)
          .where((annot) => annot.subtype == 'Link')
          .toList();
      expect(
        links[0].destination,
        const PdfDestination(pageIndex: 0, left: 40, top: 320, zoom: 1.5),
      );
      expect(links[1].destination, isNull);
      expect(links[2].goToPage, index);
      expect(links[3].uri, 'https://example.test/manual/doc.pdf');
      final page = output.pageRec(index);
      final rows = output.store.asArray(page.dict['Annots'])!.items;
      expect(output.store.asDict(rows[0])!['AA'], isNull);
      expect(output.store.asDict(rows[3])!['A'], isNotNull);
      expect(
        output.store.asDict(output.store.asDict(rows[3])!['A'])!['Next'],
        isNull,
      );
      expect(output.store.asDict(rows[4])!['Popup'], rows[5]);
      expect(output.store.asDict(rows[5])!['Parent'], rows[4]);
      expect(output.store.asDict(rows[6])!['IRT'], rows[4]);
      expect(output.store.asDict(rows[4])!['P'], PdfCosRef(page.objectId!));
    }
    expect(
      output.annotsOn(1).first.objectId,
      isNot(output.annotsOn(2).first.objectId),
    );
    expect(
      output.annotsOn(1).any((annot) => annot.contents == 'Note body'),
      isTrue,
    );
    expect(latin1.decode(output.originalBytes), isNot(contains('Original 2')));
    expect(
      output.store.xref.entries.keys.where(
        (id) =>
            pdfCosName(output.store.asDict(PdfCosRef(id))?['Type']) == 'Page',
      ),
      hasLength(4),
    );
  });

  test(
    'preserves bookmark hierarchy and discards targets to removed pages',
    () {
      final source = PdfFile.open(_fixture());
      final result = PdfFile.open(
        PdfToolbox.organize([
          PdfOrganizedPage(source, 2),
          PdfOrganizedPage(source, 2, rotation: 180),
          PdfOrganizedPage(source, 0),
        ]),
      );
      final outline = result.outline!.children;
      expect(outline.map((node) => node.title), ['Chapter', 'Web guide']);
      final group = outline.first;
      expect(group.pageIndex, isNull);
      expect(group.isOpen, isFalse);
      expect(
        group.children.single.destination,
        const PdfDestination(pageIndex: 0, left: 40, top: 320, zoom: 1.5),
      );
      expect(pdfCosInt(group.children.single.sourceDictionary!['F']), 2);
      expect(outline.last.uri, 'https://example.test/guide');
      expect(result.resolveNamedDestination('B'), isNull);
      expect(result.resolvePageLabel('A-7'), 0);
    },
  );

  test('unlabeled input and blanks receive physical numbers', () {
    final source = PdfFile.open(_fixture(useLabels: false));
    final output = PdfFile.open(
      PdfToolbox.organize([
        PdfOrganizedPage(source, 2),
        const PdfOrganizedPage.blank(),
        PdfOrganizedPage(source, 2),
      ]),
    );
    expect(output.pageLabelRanges, isEmpty);
    expect(output.resolvePageLabel('2'), 1);
    expect(output.info.title, 'Original title');
  });

  test('retains the PDF 2.0 version declared by an included source', () {
    final source = PdfFile.open(_fixture(catalog: '/Version /2.0'));
    final output = PdfFile.open(
      PdfToolbox.organize([PdfOrganizedPage(source, 0)]),
    );
    expect(output.version, '2.0');
  });

  test('rejects invalid plans and unfinished source edits', () {
    final source = PdfFile.open(_fixture());
    expect(() => PdfToolbox.organize([]), throwsArgumentError);
    expect(
      () => PdfToolbox.organize([PdfOrganizedPage(source, -1)]),
      throwsRangeError,
    );
    expect(
      () => PdfToolbox.organize([PdfOrganizedPage(source, 3)]),
      throwsRangeError,
    );
    expect(
      () => PdfToolbox.organize([PdfOrganizedPage(source, 0, rotation: 45)]),
      throwsArgumentError,
    );
    expect(
      () => PdfToolbox.organize([
        const PdfOrganizedPage.blank(width: double.infinity),
      ]),
      throwsArgumentError,
    );
    expect(
      () => PdfToolbox.organize(
        List.filled(
          PdfToolbox.maxOrganizedPages + 1,
          const PdfOrganizedPage.blank(),
        ),
      ),
      throwsArgumentError,
    );
    source.setInfo(title: 'Pending edit');
    expect(() => PdfToolbox.checkOrganizable(source), throwsArgumentError);
    final saved = PdfFile.open(
      PdfIncrementalSave.write(
        originalBytes: source.originalBytes,
        file: source,
      ),
    );
    expect(
      PdfFile.open(
        PdfToolbox.organize([PdfOrganizedPage(saved, 0)]),
      ).info.title,
      'Pending edit',
    );
  });

  test('refuses certification and unsupported form and layer dictionaries', () {
    for (final (catalog, extra) in [
      ('/Perms <</DocMDP 17 0 R>>', '<</Type/Sig>>'),
      (
        '/AcroForm <</Fields [17 0 R]>>',
        '<</FT/Unknown/T (Field)/V (Do not lose)>>',
      ),
      ('/AcroForm <</Fields []/XFA (data)>>', 'null'),
      (
        '/OCProperties <</OCGs [17 0 R]/D <</Order [17 0 R]>>>>',
        '<</Type/OCG>>',
      ),
    ]) {
      final source = PdfFile.open(_fixture(catalog: catalog, extra: extra));
      expect(() => PdfToolbox.checkOrganizable(source), throwsUnsupportedError);
      expect(
        () => PdfToolbox.organize([PdfOrganizedPage(source, 0)]),
        throwsUnsupportedError,
      );
    }
    final source = PdfFile.open(_fixture(catalog: '/AcroForm <</Fields []>>'));
    expect(() => PdfToolbox.checkOrganizable(source), returnsNormally);
  });
}

List<String> _text(PdfFile file) => [
  for (var index = 0; index < file.pageCount; index++)
    file.displayList(index).plainText,
];

String _stream(String contents) =>
    '<</Length ${contents.length}>>\nstream\n$contents\nendstream';

Uint8List _fixture({
  String name = 'Original',
  String catalog = '',
  String extra = 'null',
  bool useLabels = true,
}) {
  final entries = <String>[
    '<</Type/Catalog/Pages 2 0 R/Outlines 9 0 R/Names <</Dests 15 0 R>>'
        '/URI <</Base (https://example.test/manual/)>>/Lang (en-GB)'
        '/StructTreeRoot <</Type/StructTreeRoot/K []>>'
        '${useLabels ? "/PageLabels <</Nums [0 <</S/r/St 4>> 2 <</S/D/P (A-)/St 7>>]>>" : ""}'
        '$catalog>>',
    '<</Type/Pages/Count 3/Kids [3 0 R 4 0 R 5 2 R]/MediaBox [0 0 300 500]'
        '/Resources <</Font <</F1 14 0 R>>>>>>',
    '<</Type/Page/Parent 2 0 R/Contents 6 0 R/StructParents 0'
        '/Annots [<</Type/Annot/Subtype/Link/Rect [30 300 140 320]/Dest (B)/AA <</E <</S/JavaScript/JS (noop)>>>>>>'
        '<</Subtype/Link/Rect [30 325 140 340]/Dest [4 0 R /Fit]>>'
        '<</Subtype/Link/Rect [30 351 140 370]/A <</S/GoTo/D [3 0 R /Fit]>>>>'
        '<</Subtype/Link/Rect [30 371 140 390]/A <</S/URI/URI (doc.pdf)/Next <</S/Named/N/LastPage>>>>>>'
        '18 0 R 19 0 R 20 0 R]>>',
    '<</Type/Page/Parent 2 0 R/Contents 7 0 R>>',
    '<</Type/Page/Parent 2 0 R/CropBox [20 25 280 475]/BleedBox [5 10 290 490]'
        '/ArtBox [10 15 280 480]/Rotate 90/Contents 8 0 R>>',
    for (var index = 1; index <= 3; index++)
      _stream('BT /F1 16 Tf 60 120 Td ($name $index) Tj ET'),
    '<</Type/Outlines/First 10 0 R/Last 12 0 R/Count 2>>',
    '<</Title (Chapter)/Parent 9 0 R/Dest [4 0 R /Fit]/First 11 0 R/Last 11 0 R/Count -1/Next 12 0 R>>',
    '<</Title (Jump here)/Parent 10 0 R/Dest (B)/F 2/C [0 0.1 0.2]>>',
    '<</Title (Web guide)/Parent 9 0 R/Prev 10 0 R/A <</S/URI/URI (https://example.test/guide)>>>>',
    '<</Title ($name title)/Author (Writer)/Producer (Old producer)>>',
    '<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>',
    '<</Names [(B) [5 2 R /XYZ 40 320 1.5]]>>',
    'null',
    extra,
    '<</Type/Annot/Subtype/Text/Rect [20 30 55 65]/Contents (Note body)/P 3 0 R/Popup 19 0 R>>',
    '<</Type/Annot/Subtype/Popup/Rect [20 60 130 210]/Parent 18 0 R/P 3 0 R>>',
    '<</Type/Annot/Subtype/Text/Rect [20 60 53 89]/Contents (Reply)/IRT 18 0 R/P 3 0 R>>',
  ];
  final pdf = StringBuffer('%PDF-1.7\n');
  final offsets = <int>[];
  for (var i = 0; i < entries.length; i++) {
    offsets.add(pdf.length);
    pdf.writeln('${i + 1} ${i == 4 ? 2 : 0} obj ${entries[i]} endobj');
  }
  final xref = pdf.length;
  pdf.writeln('xref\n0 ${offsets.length + 1}\n0000000000 65535 f ');
  for (var i = 0; i < offsets.length; i++) {
    pdf.writeln(
      '${offsets[i].toString().padLeft(10, '0')} ${i == 4 ? '00002' : '00000'} n ',
    );
  }
  pdf.writeln(
    'trailer\n<</Size ${offsets.length + 1}/Root 1 0 R/Info 13 0 R>>\nstartxref\n$xref\n%%EOF',
  );
  return Uint8List.fromList(ascii.encode(pdf.toString()));
}
