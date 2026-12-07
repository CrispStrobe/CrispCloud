import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

const _styleNs = 'urn:oasis:names:tc:opendocument:xmlns:style:1.0';
const _textNs = 'urn:oasis:names:tc:opendocument:xmlns:text:1.0';
const _drawNs = 'urn:oasis:names:tc:opendocument:xmlns:drawing:1.0';

WmlParagraph _paragraph(String text) =>
    WmlParagraph(inlines: [WmlRun(text: text)]);

({XmlElement content, XmlElement styles}) _export(WmlDocument document) {
  final package = OpcPackage.openBytes(OdtDocumentWriter.writeBytes(document));
  XmlElement part(String name) =>
      XmlDocument.parse(package.getPart('/$name.xml')!.readText()).root!;
  return (content: part('content'), styles: part('styles'));
}

Iterable<XmlElement> _elements(XmlElement root, String name) sync* {
  if (root.localName == name) yield root;
  for (final child in root.childElements) {
    yield* _elements(child, name);
  }
}

XmlElement _automaticFrameStyle(XmlElement root, XmlElement frame) {
  final name = frame.getAttribute('style-name', namespaceUri: _drawNs);
  return root
      .firstChild('automatic-styles')!
      .childrenNamed('style')
      .singleWhere(
        (style) => style.getAttribute('name', namespaceUri: _styleNs) == name,
      );
}

XmlElement _commonFrameParent(XmlElement styles, XmlElement automatic) {
  final parent = automatic.getAttribute(
    'parent-style-name',
    namespaceUri: _styleNs,
  );
  expect(parent, isNotNull);
  final common = styles
      .firstChild('styles')!
      .childrenNamed('style')
      .singleWhere(
        (style) => style.getAttribute('name', namespaceUri: _styleNs) == parent,
      );
  expect(common.getAttribute('family', namespaceUri: _styleNs), 'graphic');
  return common;
}

WmlDocument _fixedTextBoxDocument() => WmlDocument(
  sections: [
    WmlSection(
      blocks: [
        _paragraph('Before'),
        WmlFrame(
          x: 82,
          y: 120,
          width: 190,
          height: 75,
          insetLeft: 9,
          insetTop: 4,
          insetRight: 13,
          insetBottom: 6,
          blocks: [_paragraph('Frame text')],
        ),
        _paragraph('After'),
      ],
    ),
  ],
);

Uint8List _replaceInContent(Uint8List bytes, String before, String after) {
  final input = ZipReader.fromBytes(bytes);
  final output = ZipWriter();
  for (final entry in input.entries) {
    var payload = input.read(entry.fileName);
    if (entry.fileName == 'content.xml') {
      final original = utf8.decode(payload);
      expect(original, contains(before));
      payload = utf8.encode(original.replaceFirst(before, after));
    }
    output.addFile(
      entry.fileName,
      payload,
      store: entry.fileName == 'mimetype',
    );
  }
  return output.close();
}

void main() {
  test(
    'round trips a page-relative frame with four independent insets',
    () async {
      final document = _fixedTextBoxDocument();
      final bytes = OdtDocumentWriter.writeBytes(document);
      final reopened = await OdtDocumentReader.readBytes(bytes);
      final blocks = reopened.sections.single.blocks;
      expect(blocks, hasLength(3));
      expect((blocks.first as WmlParagraph).text, 'Before');
      expect((blocks.last as WmlParagraph).text, 'After');
      final frame = blocks[1] as WmlFrame;
      expect(frame.anchor, WmlFrameAnchor.page);
      expect(frame.wrap, WmlFrameWrap.none);
      expect([frame.x, frame.y, frame.width, frame.height], [82, 120, 190, 75]);
      expect(
        [frame.insetLeft, frame.insetTop, frame.insetRight, frame.insetBottom],
        [9, 4, 13, 6],
      );
      expect((frame.blocks.single as WmlParagraph).text, 'Frame text');
    },
  );

  for (final (label, before, after) in [
    (
      'text-relative anchor',
      'style:horizontal-rel="page"',
      'style:horizontal-rel="paragraph"',
    ),
    (
      'linked box',
      '<draw:text-box>',
      '<draw:text-box draw:chain-next-name="next">',
    ),
    (
      'authored host content',
      '</draw:frame></text:p>',
      '</draw:frame>Text in the host</text:p>',
    ),
    ('unbounded frame size', 'svg:width="190.00pt"', 'svg:width="9000pt"'),
  ]) {
    test('rejects a fixed-frame conversion with $label', () async {
      final bytes = OdtDocumentWriter.writeBytes(_fixedTextBoxDocument());
      await expectLater(
        OdtDocumentReader.readBytes(_replaceInContent(bytes, before, after)),
        throwsA(anyOf(isA<UnsupportedError>(), isA<FormatException>())),
      );
    });
  }

  final native = Platform.environment['CRISP_WRITER_NATIVE_FIXED_FRAMES'];
  if (native != null) {
    for (final wrap in [WmlFrameWrap.square, WmlFrameWrap.topBottom]) {
      test('reads LibreOffice-resaved ${wrap.name} frame', () async {
        final bytes = File('$native-${wrap.name}.odt').readAsBytesSync();
        final document = await OdtDocumentReader.readBytes(bytes);
        final section = document.sections.singleWhere(
          (section) => section.balanceColumns == true,
        );
        final frame = section.blocks.first as WmlFrame;
        expect(frame.anchor, WmlFrameAnchor.margin);
        expect(frame.wrap, wrap);
        expect(frame.width, closeTo(72, 0.1));
        expect(frame.height, closeTo(36, 0.1));
        expect(frame.insetLeft, closeTo(8, 0.1));
        expect(frame.insetTop, closeTo(6, 0.1));
        expect(frame.insetRight, closeTo(7, 0.1));
        expect(frame.insetBottom, closeTo(4, 0.1));
        expect((frame.blocks.single as WmlParagraph).text, 'Caption');
        final page = WordLayoutEngine(font: null).layout(document).pages.single;
        final body = page.lines
            .where((line) => line.text.startsWith('Body'))
            .toList();
        expect(body.map((line) => line.text), [
          for (var index = 1; index <= 8; index++) 'Body$index',
        ]);
        final left = body.where((line) => line.x < 200).toList();
        expect(left, hasLength(wrap == WmlFrameWrap.square ? 4 : 3));
        if (wrap == WmlFrameWrap.square) {
          expect(left.first.x, closeTo(102, 0.1));
        } else {
          expect(left.first.y, closeTo(60, 0.1));
        }
      });
    }
  }

  test('leading and later text frames share one common graphic parent', () {
    WmlFrame frame(String mark, double y) => WmlFrame(
      x: 36,
      y: y,
      width: 210,
      height: 35,
      blocks: [
        WmlParagraph(
          inlines: [
            WmlBookmarkBoundary(id: '1', isStart: true, name: mark),
            WmlRun(text: mark),
            WmlBookmarkBoundary(id: '1', isStart: false),
          ],
        ),
      ],
    );

    final leading = frame('LeadingFrame', 90);
    final later = frame('LaterFrame', 190);
    final output = _export(
      WmlDocument(
        sections: [
          WmlSection(
            blocks: [
              leading,
              _paragraph('Between'),
              later,
              _paragraph('After'),
            ],
          ),
        ],
      ),
    );
    final frames = _elements(output.content, 'frame').toList();
    expect(frames, hasLength(2));
    final names = frames
        .map((frame) => frame.getAttribute('style-name', namespaceUri: _drawNs))
        .toSet();
    expect(names, hasLength(1));
    expect(names.single, isNotNull);
    final automatic = _automaticFrameStyle(output.content, frames.first);
    final common = _commonFrameParent(output.styles, automatic);
    expect(
      _commonFrameParent(
        output.styles,
        _automaticFrameStyle(output.content, frames.last),
      ),
      same(common),
    );
    final properties = automatic.firstChild('graphic-properties')!;
    expect(
      properties.getAttribute('horizontal-rel', namespaceUri: _styleNs),
      'page',
    );
    expect(
      properties.getAttribute('vertical-rel', namespaceUri: _styleNs),
      'page',
    );
    expect(
      properties.getAttribute('horizontal-pos', namespaceUri: _styleNs),
      'from-left',
    );
    expect(
      properties.getAttribute('vertical-pos', namespaceUri: _styleNs),
      'from-top',
    );
    for (final root in [output.content, output.styles]) {
      expect(
        root
            .firstChild('automatic-styles')!
            .childrenNamed('style')
            .where(
              (style) =>
                  style.getAttribute('name', namespaceUri: _styleNs) ==
                  common.getAttribute('name', namespaceUri: _styleNs),
            ),
        isEmpty,
      );
    }
    for (final (index, mark) in ['LeadingFrame', 'LaterFrame'].indexed) {
      final frame = frames[index];
      expect(
        frame.getAttribute('anchor-type', namespaceUri: _textNs),
        'paragraph',
      );
      expect(
        _elements(frame, 'bookmark-start').single.getAttribute('name'),
        mark,
      );
      expect(
        _elements(frame, 'bookmark-end').single.getAttribute('name'),
        mark,
      );
    }
    expect(leading.y, 90);
    expect(later.y, 190);
    expect(later.width, 210);
    expect(later.height, 35);
  });

  test('documents without text frames do not add an unused graphic style', () {
    final output = _export(
      WmlDocument(
        sections: [
          WmlSection(blocks: [_paragraph('Plain body')]),
        ],
      ),
    );
    expect(
      _elements(output.styles, 'style').where(
        (style) =>
            style.getAttribute('family', namespaceUri: _styleNs) == 'graphic',
      ),
      isEmpty,
    );
  });
}
