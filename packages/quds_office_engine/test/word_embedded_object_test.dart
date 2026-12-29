import 'dart:convert';
import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

// Opening and saving a document used to leave a link to nowhere of an
// equation or a table of another program, so other programs refused the file.
const _ns =
    'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" '
    'xmlns:v="urn:schemas-microsoft-com:vml" '
    'xmlns:o="urn:schemas-microsoft-com:office:office" '
    'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);
final _data = Uint8List.fromList(utf8.encode('the equation'));

String _object({String style = 'width:60pt;height:30pt', String id = '1'}) =>
    '<w:object w:dxaOrig="1200" w:dyaOrig="600">'
    '<v:shapetype id="_x0000_t75" coordsize="21600,21600"/>'
    '<v:shape id="_x0000_i102$id" type="#_x0000_t75" style="$style" o:ole="">'
    '<v:imagedata r:id="rId7" o:title=""/></v:shape>'
    '<o:OLEObject Type="Embed" ProgID="Equation.3" ShapeID="_x0000_i102$id" '
    'DrawAspect="Content" ObjectID="_123" r:id="rId8"/></w:object>';

OpcPackage _package(String body) {
  final package = OpcPackage.create(OpcPackageKind.word);
  package
    ..createPart('/word/media/image1.png', 'image/png', _png)
    ..createPart(
      '/word/embeddings/oleObject1.bin',
      'application/vnd.openxmlformats-officedocument.oleObject',
      _data,
    );
  package.relationshipsFor('/word/document.xml')
    ..add(id: 'rId7', type: RelationshipTypes.image, target: 'media/image1.png')
    ..add(
      id: 'rId8',
      type:
          'http://schemas.openxmlformats.org/officeDocument/2006/relationships/oleObject',
      target: 'embeddings/oleObject1.bin',
    );
  package
      .getPart('/word/document.xml')!
      .writeText(
        '<w:document $_ns><w:body>$body<w:sectPr/></w:body></w:document>',
      );
  return package;
}

String _inText(String object) =>
    '<w:p><w:r><w:t xml:space="preserve">so </w:t></w:r><w:r>$object</w:r>'
    '<w:r><w:t xml:space="preserve"> holds</w:t></w:r></w:p>';

String _xml(OpcPackage package) =>
    package.getPart('/word/document.xml')!.readText();

OfficeVisual _picture(WmlDocument document) => document.visuals.single.visual;

/// Expects one whole object, whose links lead to its preview and its data.
void _expectWhole(OpcPackage package, {int count = 1}) {
  final xml = _xml(package);
  expect('ProgID="Equation.3"'.allMatches(xml), hasLength(count));
  final links = package.relationshipsFor('/word/document.xml');
  Uint8List part(String element) {
    final id = RegExp('<$element [^>]*r:id="([^"]+)"').firstMatch(xml)![1]!;
    return package.getPart(links.resolve(links.byId(id)!))!.readBytes();
  }

  expect(part('v:imagedata'), _png);
  expect(part('o:OLEObject'), _data);
  expect(xml, isNot(contains('<w:drawing')));
}

void main() {
  test('an object is seen as its preview and saved as it was', () async {
    for (final body in [
      _inText(_object()),
      '<w:p><w:r>${_object()}</w:r></w:p>',
      '<w:tbl><w:tblGrid><w:gridCol w:w="3000"/></w:tblGrid><w:tr><w:tc>'
          '${_inText(_object())}</w:tc></w:tr></w:tbl><w:p/>',
    ]) {
      var document = WordDeserializer().read(_package(body));
      for (var round = 0; round < 3; round++) {
        final picture = _picture(document);
        expect(picture.imageBytes, _png);
        expect((picture.width, picture.height), (60, 30));
        final bytes = await OfficeIsolateSave.word(document);
        _expectWhole(OpcPackage.openBytes(bytes));
        document = WordDeserializer().readBytes(bytes);
      }
    }
  });

  test('its size, its cut and its description can be changed', () {
    final document = WordDeserializer().read(_package(_inText(_object())));
    final picture = _picture(document);
    picture
      ..width = 90.5
      ..height = 45
      ..picture.cropLeft = .25
      ..picture.altDescription = 'a "sum" & more';
    final saved = WordSerializer().write(document);
    _expectWhole(saved);
    expect(_xml(saved), contains('width:90.5pt;height:45pt'));
    final again = _picture(WordDeserializer().readBytes(saved.save()));
    expect((again.width, again.height), (90.5, 45));
    expect(again.picture.cropLeft, .25);
    expect(again.picture.altDescription, 'a "sum" & more');
  });

  test('another picture in its place is only a picture', () {
    final document = WordDeserializer().read(_package(_inText(_object())));
    final other = Uint8List.fromList([..._png, 0]);
    _picture(document).imageBytes = other;
    final saved = WordSerializer().write(document);
    expect(_xml(saved), isNot(contains('OLEObject')));
    expect(_xml(saved), contains('<w:drawing'));
    expect(
      _picture(WordDeserializer().readBytes(saved.save())).imageBytes,
      other,
    );
  });

  test('copies keep it, and a document without its data gets a picture', () {
    final document = WordDeserializer().read(_package(_inText(_object())));
    final copy = WmlClone.paragraph(document.paragraphs.first);
    document.sections.first.blocks.add(copy);
    _expectWhole(WordSerializer().write(document), count: 2);

    final other = WmlDocument(
      sections: [
        WmlSection(blocks: [WmlClone.paragraph(copy)]),
      ],
    );
    final saved = WordSerializer().write(other);
    expect(_xml(saved), isNot(contains('OLEObject')));
    expect(_xml(saved), contains('<w:drawing'));
  });

  test('documents that are joined keep the objects of both', () {
    final document = WordDeserializer().read(_package(_inText(_object())));
    final second = _package(_inText(_object()));
    final data = Uint8List.fromList(utf8.encode('another equation'));
    second.getPart('/word/embeddings/oleObject1.bin')!.writeBytes(data);
    WordJoin.append(document, WordDeserializer().read(second));
    final saved = OpcPackage.openBytes(WordSerializer().writeBytes(document));
    final links = saved.relationshipsFor('/word/document.xml');
    expect(
      [
        for (final match in RegExp(
          r'<o:OLEObject [^>]*r:id="([^"]+)"',
        ).allMatches(_xml(saved)))
          utf8.decode(
            saved.getPart(links.resolve(links.byId(match[1]!)!))!.readBytes(),
          ),
      ],
      ['the equation', 'another equation'],
    );
  });

  test('an object that is not in the line keeps its content unseen', () {
    final document = WordDeserializer().read(
      _package(
        _inText(_object(style: 'position:absolute;width:60pt;height:30pt')),
      ),
    );
    expect(document.visuals, isEmpty);
    _expectWhole(WordSerializer().write(document));
  });

  test('an old picture with a new look becomes a new picture', () {
    final package = _package(
      _inText(
        '<w:pict><v:shape style="width:12pt;height:12pt">'
        '<v:imagedata r:id="rId7"/></v:shape></w:pict>',
      ),
    );
    final document = WordDeserializer().read(package);
    final picture = _picture(document);
    expect(_xml(WordSerializer().write(document)), contains('<w:pict'));
    picture.picture
      ..borderColor = 'FF0000'
      ..borderWidth = 2;
    final xml = _xml(WordSerializer().write(document));
    expect(xml, isNot(contains('<w:pict')));
    expect(xml, contains('<w:drawing'));
  });

  test('comments end where they end between paragraphs', () {
    final package = _package(
      '<w:p><w:commentRangeStart w:id="3"/><w:r><w:t>one</w:t></w:r></w:p>'
      '<w:p/><w:p><w:r><w:t>two</w:t></w:r></w:p>'
      '<w:commentRangeEnd w:id="3"/>'
      '<w:p><w:r><w:commentReference w:id="3"/></w:r></w:p>'
      '<w:p><w:r><w:t>free</w:t></w:r></w:p>',
    );
    package
      ..createPart(
        '/word/comments.xml',
        OfficeContentTypes.wordComments,
        utf8.encode(
          '<w:comments $_ns><w:comment w:id="3" w:author="A">'
          '<w:p><w:r><w:t>why?</w:t></w:r></w:p></w:comment></w:comments>',
        ),
      )
      ..createPart(
        '/word/header1.xml',
        'application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml',
        utf8.encode(
          '<w:hdr $_ns><w:p><w:r><w:t>head</w:t></w:r></w:p></w:hdr>',
        ),
      );
    package.relationshipsFor('/word/document.xml')
      ..add(type: RelationshipTypes.comments, target: 'comments.xml')
      ..add(id: 'rId20', type: RelationshipTypes.header, target: 'header1.xml');
    final part = package.getPart('/word/document.xml')!;
    part.writeText(
      part.readText().replaceFirst(
        '<w:sectPr/>',
        '<w:sectPr><w:headerReference w:type="default" r:id="rId20"/>'
            '</w:sectPr>',
      ),
    );
    var document = WordDeserializer().read(package);
    for (var round = 0; round < 2; round++) {
      final commented = [
        for (final run in document.paragraphs.expand((p) => p.inlines))
          if (run is WmlRun && run.commentIds.contains(3)) run.text,
      ];
      expect(commented, ['one', 'two']);
      final saved = WordSerializer().write(document);
      for (final name in ['RangeStart', 'RangeEnd', 'Reference']) {
        expect('<w:comment$name '.allMatches(_xml(saved)), hasLength(1));
      }
      expect(
        [
          for (final name in saved.partNames)
            if (name.contains('header') && !name.contains('rels'))
              saved.getPart(name)!.readText(),
        ].join(),
        allOf(contains('head'), isNot(contains('comment'))),
      );
      document = WordDeserializer().readBytes(saved.save());
    }
  });
}
