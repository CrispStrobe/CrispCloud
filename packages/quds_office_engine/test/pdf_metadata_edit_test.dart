import 'dart:convert';
import 'dart:typed_data';

import 'package:quds_office_engine/pdf_file.dart';
import 'package:test/test.dart';

const _packet = '''
<?xpacket begin="﻿" id="W5M0MpCehiHzreSzNTczkc9d"?>
<wrap:xmpmeta xmlns:wrap="adobe:ns:meta/">
 <graph:RDF xmlns:graph="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
  <graph:Description graph:about=""
      xmlns:d="http://purl.org/dc/elements/1.1/"
      xmlns:tool="http://ns.adobe.com/xap/1.0/"
      xmlns:old="http://ns.adobe.com/pdf/1.3/"
      xmlns:archive="http://www.aiim.org/pdfa/ns/id/"
      xmlns:extra="urn:custom"
      old:Keywords="old keywords" old:Creator="Old app"
      archive:part="2" archive:conformance="B"
      extra:source="disk &amp; paper">
   <d:title><graph:Alt>
    <graph:li xml:lang="x-default">Original</graph:li>
    <graph:li xml:lang="de">Deutscher Titel</graph:li>
   </graph:Alt></d:title>
   <d:creator><graph:Seq><graph:li>One</graph:li><graph:li>Two</graph:li></graph:Seq></d:creator>
   <tool:CreateDate>2024-01-02T00:00:00Z</tool:CreateDate>
   <tool:ModifyDate>2024-02-01T10:00:00Z</tool:ModifyDate>
   <old:Producer>Printer</old:Producer>
   <d:subject><graph:Bag><graph:li>Index tag</graph:li></graph:Bag></d:subject>
   <extra:review graph:parseType="Resource"><extra:code>AB &amp; 52</extra:code></extra:review>
  </graph:Description>
  <graph:Description graph:about="other" xmlns:d="http://purl.org/dc/elements/1.1/">
   <d:title>Other subject's title</d:title>
  </graph:Description>
 </graph:RDF>
</wrap:xmpmeta>
<?xpacket end="w"?>
''';

const _info =
    '<</Title (Original)/Producer (Printer)/Creator (Old app)'
    '/CreationDate (D:20240102000000Z)/ModDate (D:20240201100000Z)'
    '/Keywords (old keywords)/Private <</Identifier (keep)>> >>';

Uint8List _pdf({
  String? xmp,
  List<int>? rawXmp,
  String? info = _info,
  String? language = 'en-US',
  bool certified = false,
}) {
  final metadata = rawXmp ?? (xmp == null ? null : utf8.encode(xmp));
  final out = BytesBuilder();
  void add(String value) => out.add(utf8.encode(value));

  add('%PDF-1.7\n');
  final objects = <({int generation, String dict, List<int>? stream})>[
    (
      generation: 2,
      dict:
          '<</Type/Catalog/Pages 2 0 R/ViewerPreferences <</HideToolbar true>>'
          '${language == null ? '' : '/Lang ($language)'}'
          '${metadata == null ? '' : '/Metadata 5 0 R'}'
          '${certified ? '/Perms <</DocMDP 7 0 R>>' : ''}>>',
      stream: null,
    ),
    (generation: 0, dict: '<</Type/Pages/Count 1/Kids [3 0 R]>>', stream: null),
    (
      generation: 0,
      dict: '<</Type/Page/Parent 2 0 R/MediaBox [0 0 300 400]/Contents 4 0 R>>',
      stream: null,
    ),
    (
      generation: 0,
      dict: '<</Length 15>>',
      stream: ascii.encode('10 10 20 20 re f'),
    ),
    (
      generation: 0,
      dict: '<</Type/Metadata/Subtype/XML/Length ${metadata?.length ?? 0}>>',
      stream: metadata ?? const [],
    ),
    (generation: 5, dict: info ?? '<<>>', stream: null),
    (generation: 0, dict: '<</Type/Sig>>', stream: null),
  ];
  final offsets = <int>[];
  for (var index = 0; index < objects.length; index++) {
    final object = objects[index];
    offsets.add(out.length);
    add('${index + 1} ${object.generation} obj\n${object.dict}');
    if (object.stream case final stream?) {
      add('\nstream\n');
      out.add(stream);
      add('\nendstream');
    }
    add('\nendobj\n');
  }
  final xref = out.length;
  add('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (var index = 0; index < offsets.length; index++) {
    add(
      '${offsets[index].toString().padLeft(10, '0')} '
      '${objects[index].generation.toString().padLeft(5, '0')} n \n',
    );
  }
  add(
    'trailer\n<</Size ${offsets.length + 1}/Root 1 2 R'
    '${info == null ? '' : '/Info 6 5 R'}'
    '/ID [<abcd><abcd>]>>\nstartxref\n$xref\n%%EOF',
  );
  return out.takeBytes();
}

Uint8List _save(PdfFile file) =>
    PdfIncrementalSave.write(originalBytes: file.originalBytes, file: file);

PdfCosDict _catalog(PdfFile file) =>
    file.store.asDict(file.store.xref.trailer['Root'])!;

void main() {
  test(
    'updates standard Info and XMP properties with existing navigation edits',
    () {
      final original = _pdf(xmp: _packet);
      final file = PdfFile.open(original);
      expect(file.canEditMetadata, isTrue);
      expect(file.info.author, 'One; Two');
      expect(file.info.language, 'en-US');
      expect(file.info.creationDate, 'D:20240102000000Z');
      expect(file.info.modificationDate, 'D:20240201100000Z');
      expect(file.pdfAProfile, 'PDF/A-2B');
      expect(
        file.replaceOutline(
          PdfOutlineNode(
            title: '',
            children: [
              PdfOutlineNode(
                title: 'Contents',
                destination: const PdfDestination(pageIndex: 0),
              ),
            ],
          ),
        ),
        isTrue,
      );
      expect(
        file.replacePageLabelRanges([
          const PdfPageLabelRange(
            pageIndex: 0,
            style: PdfPageLabelStyle.prefixOnly,
            prefix: 'Cover',
          ),
        ]),
        isTrue,
      );
      expect(
        file.setInfo(
          title: 'مقدمة 章 📖 & <notes>',
          author: 'Anne von Zürich',
          subject: 'Line one\rline two',
          keywords: 'a & b, marché',
          creator: 'Austausch',
          language: 'sr-Latn-RS',
        ),
        isTrue,
      );
      final pending = file.documentXmp;
      expect(pending, contains('line two'));
      expect(pending, contains('&#13;'));
      expect(pending, contains('Deutscher Titel'));
      expect(pending, contains("Other subject's title"));
      expect(pending, contains('AB &amp; 52'));
      expect(pending, contains('disk &amp; paper'));
      expect(pending, contains('Index tag'));
      expect(pending, isNot(contains('old:Creator')));
      expect(pending, contains('archive:part="2"'));

      final saved = _save(file);
      expect(saved.sublist(0, original.length), original);
      expect(_save(file), saved);
      final reopened = PdfFile.open(saved);
      expect(reopened.pdfAProfile, 'PDF/A-2B');
      expect(reopened.info.xmp, pending);
      expect(reopened.info.title, file.info.title);
      expect(reopened.info.author, file.info.author);
      expect(reopened.info.subject, file.info.subject);
      expect(reopened.info.keywords, file.info.keywords);
      expect(reopened.info.creator, file.info.creator);
      expect(reopened.info.language, 'sr-Latn-RS');
      expect(reopened.info.producer, 'Printer');
      expect(reopened.info.creationDate, 'D:20240102000000Z');
      expect(reopened.info.modificationDate, 'D:20240201100000Z');
      expect(reopened.store.xref.trailer['Root'], const PdfCosRef(1, 2));
      expect(reopened.store.xref.trailer['Info'], const PdfCosRef(6, 5));
      final info = reopened.store.asDict(reopened.store.xref.trailer['Info'])!;
      expect(
        pdfCosText(reopened.store.asDict(info['Private'])!['Identifier']),
        'keep',
      );
      expect(_catalog(reopened)['ViewerPreferences'], isNotNull);
      expect(_catalog(reopened)['Metadata'], isNot(const PdfCosRef(5)));
      expect(reopened.store.get(const PdfCosRef(5)), isA<PdfCosStream>());
      expect(reopened.outline!.children.single.title, 'Contents');
      expect(reopened.pageAt(0).label, 'Cover');
      expect(
        reopened.store.xref.entries[4]!.offset,
        file.store.xref.entries[4]!.offset,
      );
      expect(reopened.isDirty, isFalse);
    },
  );

  test(
    'editing one property preserves a localized and multi-author packet',
    () {
      final file = PdfFile.open(_pdf(xmp: _packet));
      expect(file.setInfo(title: ''), isTrue);
      expect(file.documentXmp, contains('Deutscher Titel'));
      expect(
        file.documentXmp,
        contains('<graph:li>One</graph:li><graph:li>Two'),
      );
      final reopened = PdfFile.open(_save(file));
      expect(reopened.info.title, isEmpty);
      expect(reopened.info.author, 'One; Two');
      expect(
        reopened.store.asDict(reopened.store.xref.trailer['Info'])!['Title'],
        isNull,
      );
    },
  );

  test('PDF/A-4 properties reopen from XMP without introducing /Info', () {
    final source = _packet
        .replaceFirst('archive:part="2"', 'archive:part="4"')
        .replaceFirst(' archive:conformance="B"', '');
    final file = PdfFile.open(_pdf(xmp: source, info: null));
    expect(file.pdfAProfile, 'PDF/A-4');
    expect(file.info.title, 'Original');
    expect(file.info.creator, 'Old app');
    expect(
      file.setInfo(title: 'أرشيف 🧾', author: 'Armand', keywords: 'a, b'),
      isTrue,
    );
    final reopened = PdfFile.open(_save(file));
    expect(reopened.store.xref.trailer['Info'], isNull);
    expect(reopened.info.title, 'أرشيف 🧾');
    expect(reopened.info.author, 'Armand');
    expect(reopened.info.keywords, 'a, b');
    expect(reopened.pdfAProfile, 'PDF/A-4');
  });

  test('accepts UTF-16 metadata and emits canonical UTF-8 XMP', () {
    final bytes = Uint8List(2 + _packet.length * 2);
    final data = ByteData.sublistView(bytes)..setUint16(0, 0xfffe);
    for (var i = 0; i < _packet.length; i++) {
      data.setUint16(2 + i * 2, _packet.codeUnitAt(i), Endian.little);
    }
    final file = PdfFile.open(_pdf(rawXmp: bytes, info: null));
    expect(file.canEditMetadata, isTrue);
    expect(file.info.title, 'Original');
    expect(file.setInfo(subject: 'Résumé'), isTrue);
    final reopened = PdfFile.open(_save(file));
    expect(reopened.info.subject, 'Résumé');
    final stream = reopened.store.streamBytes(_catalog(reopened)['Metadata'])!;
    expect(utf8.decode(stream), contains('Résumé'));
    expect(reopened.info.xmp, contains('Deutscher Titel'));
  });

  test('language-only edits and exact undo preserve the original packet', () {
    final original = _pdf(language: 'legacy_bad');
    final file = PdfFile.open(original);
    final snapshot = file.info;
    expect(file.setInfo(language: 'x-private'), isTrue);
    final reopened = PdfFile.open(_save(file));
    expect(reopened.info.language, 'x-private');
    expect(_catalog(reopened)['Metadata'], isNull);
    expect(file.replaceDocumentInfo(snapshot), isTrue);
    expect(file.isDirty, isFalse);
    expect(_save(file), same(original));
    expect(file.setInfo(creator: 'New app'), isTrue);
    expect(file.info.language, 'legacy_bad');
    expect(file.documentXmp, contains('New app'));
    expect(file.documentXmp, contains('Original'));
    expect(file.setInfo(language: ''), isTrue);
    expect(_catalog(PdfFile.open(_save(file)))['Lang'], isNull);
  });

  test(
    'rejects invalid additions and blocks protected or unreadable packets',
    () {
      final file = PdfFile.open(_pdf());
      expect(file.setInfo(language: 'xyz_bad'), isFalse);
      expect(file.setInfo(title: 'NUL\u0000'), isFalse);
      expect(file.setInfo(author: String.fromCharCode(0xd800)), isFalse);
      expect(
        file.setInfo(keywords: 'a' * (PdfDocInfo.maxTextLength + 1)),
        isFalse,
      );
      expect(file.isDirty, isFalse);
      expect(PdfDocInfo.isValidLanguage('i-klingon'), isTrue);
      expect(PdfDocInfo.isValidLanguage('de-DE-u-co-phonebk'), isTrue);
      expect(PdfDocInfo.isValidLanguage('en\n'), isFalse);
      for (final blocked in [
        _pdf(xmp: '<x:xmpmeta', info: _info),
        _pdf(xmp: '<!DOCTYPE fake>$_packet', info: _info),
        _pdf(xmp: _packet, certified: true),
      ]) {
        final protected = PdfFile.open(blocked);
        expect(protected.canEditMetadata, isFalse);
        expect(protected.setInfo(title: 'Cannot replace'), isFalse);
        expect(_save(protected), same(blocked));
      }
    },
  );

  test(
    'page assembly carries current properties without assigning old PDF/A',
    () {
      final file = PdfFile.open(_pdf(xmp: _packet));
      expect(file.setInfo(title: 'Draft retained', language: 'ar-EG'), isTrue);
      file.appendPages(PdfFile.open(_pdf(info: null)));
      final reopened = PdfFile.open(_save(file));
      expect(reopened.pageCount, 2);
      expect(reopened.info.title, 'Draft retained');
      expect(reopened.info.language, 'ar-EG');
      expect(reopened.pdfAProfile, isNull);
    },
  );
}
