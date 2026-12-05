import 'dart:convert';
import 'dart:typed_data';

import 'package:quds_office_engine/pdf_file.dart';
import 'package:test/test.dart';

Uint8List _source({bool certified = false}) {
  final objects = <({int generation, String body})>[
    (
      generation: 2,
      body:
          '<</Type/Catalog/Pages 2 3 R/Outlines 7 0 R/PageLabels 12 0 R'
          '/Names <</Dests 11 0 R>>/Lang (en-US)/ViewerPreferences <</HideToolbar true>>'
          '/AcroForm <</Fields [14 0 R]>>'
          '${certified ? "/Perms <</DocMDP 15 0 R>>" : ""}>>',
    ),
    (
      generation: 3,
      body:
          '<</Type/Pages/Count 4/Kids [13 0 R 5 7 R 6 0 R] '
          '/MediaBox [0 0 612 792]>>',
    ),
    (generation: 0, body: '<</Type/Page/Parent 13 0 R>>'),
    (generation: 0, body: '<</Type/Page/Parent 13 0 R/Contents 16 0 R>>'),
    (
      generation: 7,
      body: '<</Type/Page/Parent 2 3 R/CropBox [20 30 570 700]/Rotate 90>>',
    ),
    (generation: 0, body: '<</Type/Page/Parent 2 3 R>>'),
    (generation: 0, body: '<</Type/Outlines/First 8 0 R/Last 10 0 R/Count 2>>'),
    (
      generation: 0,
      body:
          '<</Title (Part)/Parent 7 0 R/First 9 0 R/Last 9 0 R/Count -1/Next 10 0 R>>',
    ),
    (
      generation: 0,
      body:
          '<</Title (Opening)/Parent 8 0 R/Dest (Named section)/C [0.2 0.3 0.4]/F 2>>',
    ),
    (
      generation: 0,
      body:
          '<</Title (Website)/Parent 7 0 R/Prev 8 0 R'
          '/A <</S/URI/URI (https://example.test/guide)/Next <</S/Named/N/LastPage>>>>>>',
    ),
    (
      generation: 0,
      body: '<</Names [(Named section) [5 7 R /XYZ 72 510 1.5]]>>',
    ),
    (generation: 0, body: '<</Nums [0 <</S/r/St 4>> 2 <</S/D/P (A-)>>]>>'),
    (
      generation: 0,
      body:
          '<</Type/Pages/Parent 2 3 R/Count 2/Kids [3 0 R 4 0 R]'
          '/MediaBox [0 0 320 400]/CropBox [10 10 300 380]'
          '/Resources <</Font <</F1 <</Type/Font/Subtype/Type1/BaseFont/Helvetica>>>>>> >>',
    ),
    (generation: 0, body: '<</FT/Tx/T (Notice)/V (Unchanged)/Ff 0>>'),
    (generation: 0, body: '<</Type/Sig>>'),
    (
      generation: 0,
      body:
          '<< /Length 38 >>\nstream\nBT /F1 14 Tf 50 130 Td (Keep me) Tj ET\nendstream',
    ),
  ];
  final pdf = StringBuffer('%PDF-1.7\n');
  final offsets = <int>[];
  for (var index = 0; index < objects.length; index++) {
    offsets.add(pdf.length);
    final entry = objects[index];
    pdf.writeln('${index + 1} ${entry.generation} obj ${entry.body} endobj');
  }
  final xref = pdf.length;
  pdf.writeln('xref\n0 ${objects.length + 1}\n0000000000 65535 f ');
  for (var index = 0; index < offsets.length; index++) {
    pdf.writeln(
      '${offsets[index].toString().padLeft(10, '0')} '
      '${objects[index].generation.toString().padLeft(5, '0')} n ',
    );
  }
  // Exercise an input with EOF immediately after the final comment marker.
  pdf.write(
    'trailer\n<</Size ${objects.length + 1}/Root 1 2 R'
    '/ID [<abcd><abcd>]>>\nstartxref\n$xref\n%%EOF',
  );
  return Uint8List.fromList(ascii.encode(pdf.toString()));
}

Uint8List _save(PdfFile file) =>
    PdfIncrementalSave.write(originalBytes: file.originalBytes, file: file);

List<String> _labels(PdfFile file) => [
  for (var index = 0; index < file.pageCount; index++) file.pageAt(index).label,
];

PdfCosDict _catalog(PdfFile file) =>
    file.store.asDict(file.store.xref.trailer['Root'])!;

void main() {
  test(
    'writes edited nested bookmarks and ranges in one incremental revision',
    () {
      final original = _source();
      final file = PdfFile.open(original);
      final root = file.outline!;
      final named = root.children.first.children.single;
      final website = root.children.last;
      final retargeted = PdfOutlineNode(title: 'العربية 🗂').withDestination(
        const PdfDestination(
          pageIndex: 2,
          mode: PdfDestinationMode.fitR,
          left: 80,
          bottom: 436,
          right: 278,
          top: 488,
        ),
      );
      final replacement = root.copyWith(
        children: [
          website,
          root.children.first.copyWith(
            title: 'Teil I',
            children: [retargeted, named],
          ),
        ],
      );
      expect(file.replaceOutline(replacement), isTrue);
      expect(file.outline, same(replacement));
      expect(file.replaceOutline(replacement.copyWith()), isFalse);
      expect(
        file.replacePageLabelRanges(
          file.pageLabelRangesFor(
            1,
            2,
            style: PdfPageLabelStyle.upperLetters,
            prefix: '表-',
            start: 26,
          ),
        ),
        isTrue,
      );
      expect(_labels(file), ['iv', '表-Z', '表-AA', 'A-2']);

      final saved = _save(file);
      expect(saved.sublist(0, original.length), original);
      expect(_save(file), saved);
      final reopened = PdfFile.open(saved);
      expect(reopened.isDirty, isFalse);
      expect(_labels(reopened), _labels(file));
      expect(reopened.resolvePageLabel('表-AA'), 2);
      expect(reopened.store.xref.trailer['Root'], const PdfCosRef(1, 2));
      expect(
        reopened.store.asArray(reopened.store.xref.trailer['ID'])!.items,
        hasLength(2),
      );
      expect(_catalog(reopened)['AcroForm'], isNotNull);
      expect(_catalog(reopened)['Names'], isNotNull);
      expect(pdfCosText(_catalog(reopened)['Lang']), 'en-US');
      expect(reopened.form.field('Notice')!.value, 'Unchanged');
      expect(
        reopened.store.xref.entries[14]!.offset,
        file.store.xref.entries[14]!.offset,
      );
      expect(reopened.displayList(1).plainText, 'Keep me');
      final editedOutline = reopened.outline!;
      expect(editedOutline.children.map((node) => node.title), [
        'Website',
        'Teil I',
      ]);
      final editedWebsite = editedOutline.children.first;
      expect(editedWebsite.uri, 'https://example.test/guide');
      expect(
        reopened.store.asDict(editedWebsite.sourceDictionary!['A'])!['Next'],
        isNull,
      );
      final group = editedOutline.children.last;
      expect(group.isOpen, isFalse);
      expect(pdfCosInt(group.sourceDictionary!['Count']), -2);
      expect(group.children.first.title, 'العربية 🗂');
      expect(group.children.first.destination, retargeted.destination);
      expect(
        (group.children.first.sourceDictionary!['Dest'] as PdfCosArray)
            .items
            .first,
        const PdfCosRef(5, 7),
      );
      expect(
        pdfCosText(group.children.last.sourceDictionary!['Dest']),
        'Named section',
      );
      expect(pdfCosInt(group.children.last.sourceDictionary!['F']), 2);
      expect(group.children.last.destination!.zoom, 1.5);
    },
  );

  test('removal, resets, validation and undo back to source are lossless', () {
    final original = _source();
    final file = PdfFile.open(original);
    final root = file.outline!;
    final ranges = file.pageLabelRanges;
    expect(file.replaceOutline(null), isTrue);
    expect(file.replacePageLabelRanges([]), isTrue);
    expect(file.isDirty, isTrue);
    final removed = PdfFile.open(_save(file));
    expect(removed.outline, isNull);
    expect(removed.pageLabelRanges, isEmpty);
    expect(_catalog(removed)['Outlines'], isNull);
    expect(_catalog(removed)['PageLabels'], isNull);

    expect(file.replaceOutline(root), isTrue);
    expect(file.replacePageLabelRanges(ranges), isTrue);
    expect(file.isDirty, isFalse);
    expect(_save(file), same(original));
    expect(
      () => file.pageLabelRangesFor(
        0,
        1,
        style: PdfPageLabelStyle.lowerLetters,
        start: 6656,
      ),
      throwsArgumentError,
    );
    expect(
      () => file.replaceOutline(
        root.copyWith(
          children: [
            PdfOutlineNode(
              title: 'Unknown page',
              destination: const PdfDestination(pageIndex: 10),
            ),
          ],
        ),
      ),
      throwsArgumentError,
    );
    expect(file.isDirty, isFalse);
  });

  test(
    'insert and delete retain label and bookmark targets on the original pages',
    () {
      final file = PdfFile.open(_source());
      final root = file.outline!;
      file.replaceOutline(
        root.copyWith(
          children: [
            ...root.children,
            PdfOutlineNode(
              title: 'Last',
            ).withDestination(const PdfDestination(pageIndex: 3)),
          ],
        ),
      );
      file.replacePageLabelRanges(
        file.pageLabelRangesFor(
          2,
          2,
          style: PdfPageLabelStyle.prefixOnly,
          prefix: '未命名',
        ),
      );
      file.insertBlankPage(1);
      expect(_labels(file), ['iv', '2', 'v', '未命名', 'A-2']);
      expect(file.outline!.children.first.children.first.pageIndex, 3);
      expect(file.outline!.children.last.pageIndex, 4);
      final firstSave = _save(file);
      expect(_save(file), firstSave);
      final inserted = PdfFile.open(firstSave);
      expect(_labels(inserted), _labels(file));
      expect(inserted.pageAt(2).cropBox.width, 290);
      expect(inserted.displayList(2).plainText, 'Keep me');
      expect(inserted.outline!.children.first.children.first.pageIndex, 3);
      expect(inserted.outline!.children.last.pageIndex, 4);

      file.deletePage(3);
      final deleted = PdfFile.open(_save(file));
      expect(_labels(deleted), ['iv', '2', 'v', 'A-2']);
      expect(deleted.outline!.children.first.children.first.pageIndex, isNull);
      expect(deleted.outline!.children.last.pageIndex, 3);
      expect(deleted.resolveNamedDestination('Named section'), isNull);
    },
  );

  test('append retains page labels and rebases bookmarks from both inputs', () {
    final file = PdfFile.open(_source());
    final other = PdfFile.open(_source());
    other.replacePageLabelRanges(
      other.pageLabelRangesFor(
        0,
        1,
        style: PdfPageLabelStyle.prefixOnly,
        prefix: 'Annex',
      ),
    );
    file.appendPages(other);
    final merged = PdfFile.open(_save(file));
    expect(merged.pageCount, 8);
    expect(_labels(merged), [
      'iv',
      'v',
      'A-1',
      'A-2',
      'Annex',
      'Annex',
      'A-1',
      'A-2',
    ]);
    expect(merged.outline!.children[0].children.single.pageIndex, 2);
    expect(merged.outline!.children[2].children.single.pageIndex, 6);
  });

  test(
    'a navigation edit and form change can share a save without losing either',
    () {
      final file = PdfFile.open(_source());
      file.form.field('Notice')!.value = 'New';
      file.replacePageLabelRanges([]);
      file.replaceOutline(null);
      final reopened = PdfFile.open(_save(file));
      expect(reopened.form.field('Notice')!.value, 'New');
      expect(reopened.pageLabelRanges, isEmpty);
      expect(reopened.outline, isNull);
    },
  );

  test('certification protects navigation even through low-level save', () {
    final original = _source(certified: true);
    final file = PdfFile.open(original);
    expect(file.canEditNavigation, isFalse);
    expect(file.replaceOutline(null), isFalse);
    expect(file.replacePageLabelRanges([]), isFalse);
    expect(_save(file), same(original));
    file.outline = null;
    expect(() => _save(file), throwsStateError);
  });
}
