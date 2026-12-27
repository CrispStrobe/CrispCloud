import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

const _w = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main';

Map<String, String> _headers(OpcPackage package) => {
  for (final part in package.parts)
    if (part.uri.contains('/word/header'))
      part.uri: package.getPart(part.uri)!.readText(),
};

/// The watermark texts of each header part, by part name.
Map<String, List<String>> _marks(Uint8List bytes) => {
  for (final MapEntry(:key, :value) in _headers(
    OpcPackage.openBytes(bytes),
  ).entries)
    key.split('/').last: [
      for (final match in RegExp(r'string="([^"]*)"').allMatches(value))
        match.group(1)!,
    ],
};

WmlDocument _reopen(WmlDocument document) =>
    WordDeserializer().readBytes(WordSerializer().writeBytes(document));

/// A header as Word writes it: the mark hangs in the paragraph of the text.
String _nativeRun(String text, {String id = '357476642'}) =>
    '<w:r><w:pict><v:shape id="PowerPlusWaterMarkObject$id" fillcolor="red">'
    '<v:textpath style="font-family:&quot;Arial&quot;" string="$text"/>'
    '</v:shape></w:pict></w:r>';

WmlDocument _native(String body) {
  final document = WmlDocument.empty(text: 'Body');
  document.sections.first.header.add(
    WmlParagraph(inlines: [WmlRun(text: 'x')]),
  );
  final package = WordSerializer().write(document);
  package
      .getPart('/word/header1.xml')!
      .writeText(
        '<w:hdr xmlns:w="$_w" xmlns:v="urn:schemas-microsoft-com:vml">'
        '$body</w:hdr>',
      );
  return WordDeserializer().read(package);
}

void main() {
  test('a watermark stays one through repeated saves', () {
    var document = WmlDocument.empty(text: 'Body')..watermark = 'A "B" & <C>';
    document.sections.first.header.add(
      WmlParagraph(inlines: [WmlRun(text: 'Letterhead')]),
    );
    for (var cycle = 0; cycle < 3; cycle++) {
      expect(_marks(WordSerializer().writeBytes(document)), {
        'header1.xml': ['A &quot;B&quot; &amp; &lt;C&gt;'],
      });
      document = _reopen(document);
      expect(document.watermark, 'A "B" & <C>');
      expect(document.sections.first.header.map((p) => p.text), ['Letterhead']);
    }
  });

  test('a reopened watermark can be changed and removed', () {
    var document = _reopen(
      WmlDocument.empty(text: 'Body')..watermark = 'DRAFT',
    );
    expect(document.sections.first.header, isEmpty);
    document.watermark = 'FINAL';
    document = _reopen(document);
    expect(document.watermark, 'FINAL');
    document.watermark = '';
    expect(_marks(WordSerializer().writeBytes(document)), isEmpty);
    expect(_reopen(document).watermark, isEmpty);
  });

  test('the many watermarks of an earlier version become one', () {
    final package = WordSerializer().write(
      WmlDocument.empty(text: 'Body')..watermark = 'DRAFT',
    );
    final header = package.getPart('/word/header1.xml')!;
    final xml = header.readText();
    final start = xml.indexOf('<w:p');
    final mark = xml.substring(start, xml.indexOf('</w:hdr>'));
    header.writeText(
      xml.replaceFirst(
        '</w:hdr>',
        '$mark${mark.replaceAll('DRAFT', 'FINAL')}</w:hdr>',
      ),
    );
    final document = WordDeserializer().read(package);
    expect(document.watermark, 'FINAL', reason: 'the last one set');
    expect(document.sections.first.header, isEmpty);
    expect(_marks(WordSerializer().writeBytes(document)), {
      'header1.xml': ['FINAL'],
    });
  });

  test('a new watermark reaches every header, also of the first page', () {
    final document = WmlDocument.empty(text: 'One')..watermark = 'DRAFT';
    document.sections.first.differentFirstPage = true;
    final second = WmlSection(
      blocks: [
        WmlParagraph(inlines: [WmlRun(text: 'Two')]),
      ],
    );
    second.header.add(WmlParagraph(inlines: [WmlRun(text: 'Chapter two')]));
    document.sections.add(second);
    expect(_marks(WordSerializer().writeBytes(document)), {
      'header1.xml': ['DRAFT'],
      'header2.xml': ['DRAFT'],
      'header3.xml': ['DRAFT'],
    });
    final copy = _reopen(document);
    expect(copy.sections.first.header, isEmpty);
    expect(copy.sections.first.firstHeader, isEmpty);
    expect(copy.sections.last.header.map((p) => p.text), ['Chapter two']);
  });

  for (final (name, body) in [
    (
      'beside text',
      '<w:p>${_nativeRun('DRAFT')}<w:r><w:t>Letterhead</w:t></w:r></w:p>',
    ),
    (
      'in a control of the gallery',
      '<w:sdt><w:sdtPr><w:docPartObj><w:docPartGallery w:val="Watermarks"/>'
          '</w:docPartObj></w:sdtPr><w:sdtContent><w:p>${_nativeRun('DRAFT')}'
          '</w:p></w:sdtContent></w:sdt>',
    ),
  ]) {
    test('a watermark by Word $name keeps its shape', () {
      var document = _native(body);
      expect(document.watermark, 'DRAFT');
      for (var cycle = 0; cycle < 2; cycle++) {
        final bytes = WordSerializer().writeBytes(document);
        expect(_marks(bytes), {
          'header1.xml': ['DRAFT'],
        });
        document = WordDeserializer().readBytes(bytes);
      }
      // Twice, because the model keeps the header as it was imported.
      for (final text in ['FINAL', 'A & B']) {
        document.watermark = text;
        final saved = _headers(WordSerializer().write(document));
        expect(saved.keys, ['/word/header1.xml']);
        expect(
          saved.values.single,
          allOf(
            contains('string="${text.replaceAll('&', '&amp;')}"'),
            contains('PowerPlusWaterMarkObject357476642'),
            contains('fillcolor="red"'),
            isNot(contains('DRAFT')),
          ),
        );
      }
      document.watermark = '';
      final bare = _headers(WordSerializer().write(document)).values.single;
      expect(bare, isNot(contains('textpath')));
      expect(bare.contains('Letterhead'), body.contains('Letterhead'));
      expect(_reopen(document).watermark, isEmpty);
    });
  }

  test('a header that is kept as it was can still get a watermark', () {
    final document = _native(
      '<w:sdt><w:sdtPr/><w:sdtContent><w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w="100"/></w:tblGrid><w:tr>'
      '<w:tc><w:p><w:r><w:t>Logo</w:t></w:r></w:p></w:tc></w:tr></w:tbl></w:sdtContent></w:sdt><w:p/>',
    );
    expect(document.sections.first.preservedStories, contains('header'));
    document.watermark = 'DRAFT';
    final saved = _headers(WordSerializer().write(document)).values.single;
    expect(saved, allOf(contains('Logo'), contains('string="DRAFT"')));
    expect(_reopen(document).watermark, 'DRAFT');
  });
}
