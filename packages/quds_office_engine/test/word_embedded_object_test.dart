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
    'xmlns:w10="urn:schemas-microsoft-com:office:word" '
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

  test('border and rotation edits keep the equation and its preview', () async {
    final document = WordDeserializer().read(_package(_inText(_object())));
    _picture(document).picture
      ..rotationDeg = 37.5
      ..borderColor = '2B579A'
      ..borderWidth = 2.25;
    final bytes = await OfficeIsolateSave.word(document);
    final saved = OpcPackage.openBytes(bytes);
    _expectWhole(saved);
    expect(_xml(saved), contains('width:60pt;height:30pt;rotation:37.5'));
    expect(_xml(saved), contains('strokecolor="#2B579A"'));
    expect(_xml(saved), contains('strokeweight="2.25pt"'));
    final reopened = WordDeserializer().readBytes(bytes);
    final look = _picture(reopened).picture;
    expect(
      (look.rotationDeg, look.borderColor, look.borderWidth),
      (37.5, '2B579A', 2.25),
    );
    _expectWhole(WordSerializer().write(reopened));
  });

  test('reads a native stroke and can remove it and reset rotation', () {
    final object = _object(style: 'width:60pt;height:30pt;rotation:-15')
        .replaceFirst(
          '<v:imagedata',
          '<v:stroke on="t" color="#268" weight="4px" dashstyle="dash"/>'
              '<v:imagedata',
        );
    final document = WordDeserializer().read(_package(_inText(object)));
    final look = _picture(document).picture;
    expect(
      (look.rotationDeg, look.borderColor, look.borderWidth),
      (345, '226688', 3),
    );
    expect(_xml(WordSerializer().write(document)), contains('rotation:-15'));
    look
      ..rotationDeg = 0
      ..borderColor = ''
      ..borderWidth = 0;
    final saved = WordSerializer().write(document);
    _expectWhole(saved);
    expect(_xml(saved), contains('dashstyle="dash"'));
    expect(_xml(saved), contains('stroked="f"'));
    final again = _picture(WordDeserializer().readBytes(saved.save())).picture;
    expect(
      (again.rotationDeg, again.borderColor, again.borderWidth),
      (0, '', 0),
    );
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

  test('a floating preview wraps text and preserves its embedding', () async {
    final object =
        _object(
          style:
              'position:absolute;margin-left:12pt;margin-top:0pt;'
              'width:60pt;height:30pt;z-index:9;mso-wrap-distance-right:7pt',
        ).replaceFirst(
          '</v:shape>',
          '<w10:wrap type="square" anchorx="margin" anchory="margin"/></v:shape>',
        );
    final document = WordDeserializer().read(_package(_inText(object)));
    final picture = _picture(document);
    final anchor = document.paragraphs.single.inlines
        .whereType<WmlRun>()
        .singleWhere((run) => run.paragraphAnchoredPicture != null);
    expect(anchor.text, isEmpty);
    expect(document.paragraphs.single.text, 'so  holds');
    final layout = WordLayoutEngine(font: null);
    final page = layout.layout(document).pages.single;
    final box = page.frames.single;
    expect(box.visual, same(picture));
    expect(box.isParagraphAnchoredPicture, isTrue);
    expect(box.x, closeTo(document.sections.single.margins.left + 12, .01));
    expect(page.lines.first.x, greaterThanOrEqualTo(box.x + box.width + 6.99));

    final unchanged = WordSerializer().write(document);
    _expectWhole(unchanged);
    expect(_xml(unchanged), contains('z-index:9'));
    expect(_xml(unchanged), contains('anchory="margin"'));
    picture
      ..offsetX = 36.5
      ..picture.wrap = PictureWrap.topAndBottom
      ..picture.wrapDistB = 6;
    final bytes = await OfficeIsolateSave.word(document);
    _expectWhole(OpcPackage.openBytes(bytes));
    final reopened = WordDeserializer().readBytes(bytes);
    final saved = _picture(reopened);
    expect((saved.offsetX, saved.offsetY), (36.5, 0));
    expect(saved.picture.wrap, PictureWrap.topAndBottom);
    expect(saved.picture.wrapDistB, 6);
    expect(
      saved.picture.horizontalReference,
      PictureHorizontalReference.margin,
    );
    expect(saved.picture.verticalReference, PictureVerticalReference.margin);
    final after = layout.layout(reopened).pages.single;
    expect(
      after.lines.first.y,
      greaterThanOrEqualTo(after.frames.single.y + 30),
    );
  });

  test('an inline object can become a floating preview and return inline', () {
    final document = WordDeserializer().read(_package(_inText(_object())));
    final run = document.paragraphs.single.inlines
        .whereType<WmlRun>()
        .singleWhere((run) => run.inlineVisual != null);
    final visual = run.inlineVisual!.visual;
    run.text = '';
    visual
      ..offsetX = 48
      ..offsetY = 62
      ..picture.wrap = PictureWrap.inFront;
    final floating = WordSerializer().write(document);
    _expectWhole(floating);
    final reopened = WordDeserializer().readBytes(floating.save());
    final moved = _picture(reopened);
    expect((moved.offsetX, moved.offsetY), (48, 62));
    expect(moved.picture.wrap, PictureWrap.inFront);
    expect(moved.picture.horizontalReference, PictureHorizontalReference.page);
    expect(moved.picture.verticalReference, PictureVerticalReference.page);
    reopened.paragraphs.single.inlines
            .whereType<WmlRun>()
            .singleWhere((run) => run.paragraphAnchoredPicture != null)
            .text =
        '\uFFFC';
    moved.picture.wrap = PictureWrap.inline;
    final inline = WordSerializer().write(reopened);
    _expectWhole(inline);
    expect(_xml(inline), isNot(contains('position:absolute')));
    final again = WordDeserializer().readBytes(inline.save());
    expect(again.paragraphs.single.text, 'so \uFFFC holds');
    expect(_picture(again).picture.wrap, PictureWrap.inline);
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
