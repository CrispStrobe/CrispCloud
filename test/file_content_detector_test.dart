import 'dart:convert';
import 'dart:typed_data';

import 'package:crisp_cloud/services/file_content_detector.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _utf8(String value) => Uint8List.fromList(utf8.encode(value));

List<int> _le16(int value) => <int>[value & 0xFF, (value >> 8) & 0xFF];

List<int> _le32(int value) => <int>[
  value & 0xFF,
  (value >> 8) & 0xFF,
  (value >> 16) & 0xFF,
  (value >> 24) & 0xFF,
];

/// A single stored ZIP entry, enough to validate the bounded local header.
Uint8List _zipEntry(String name, List<int> data) {
  final nameBytes = utf8.encode(name);
  return Uint8List.fromList(<int>[
    0x50, 0x4B, 0x03, 0x04, // local file header
    0x14, 0x00, // version needed
    0x00, 0x00, // flags
    0x00, 0x00, // stored
    0x00, 0x00, 0x00, 0x00, // time / date
    0x00, 0x00, 0x00, 0x00, // crc32
    ..._le32(data.length),
    ..._le32(data.length),
    ..._le16(nameBytes.length),
    0x00, 0x00, // extra length
    ...nameBytes,
    ...data,
  ]);
}

void main() {
  group('FileContentDetector', () {
    test('plain ASCII behind a .doc suffix is text', () {
      final detection = FileContentDetector.detect(
        filename: 'notes.doc',
        header: _utf8('Project notes\nSecond line\n'),
      );
      expect(detection.kind, FileContentKind.text);
      expect(detection.isTextual, isTrue);
      expect(detection.isOfficeContainer, isFalse);
      expect(detection.matchesExtension, isFalse);
      expect(detection.warnings, isNotEmpty);
    });

    test('plain text names stay compatible with their extension', () {
      final detection = FileContentDetector.detect(
        filename: 'notes.txt',
        header: _utf8('Project notes\n'),
      );
      expect(detection.kind, FileContentKind.text);
      expect(detection.matchesExtension, isTrue);
    });

    test('HTML and XML text keep their presentation', () {
      final html = FileContentDetector.detect(
        filename: 'notes.doc',
        header: _utf8('<!doctype html><html><body>Hello</body></html>'),
      );
      expect(html.kind, FileContentKind.html);
      expect(html.isTextual, isTrue);

      final xml = FileContentDetector.detect(
        filename: 'notes.doc',
        header: _utf8('<?xml version="1.0"?><root/>'),
      );
      expect(xml.kind, FileContentKind.xml);
      expect(xml.isTextual, isTrue);
    });

    test('RTF stays an Office document even though it is ASCII', () {
      final detection = FileContentDetector.detect(
        filename: 'notes.doc',
        header: _utf8(r'{\rtf1\ansi Hello}'),
      );
      expect(detection.kind, FileContentKind.rtf);
      expect(detection.isTextual, isFalse);
      expect(detection.isOfficeContainer, isTrue);
    });

    test('OLE legacy Word is a container, not text', () {
      final header = Uint8List.fromList(<int>[
        0xD0,
        0xCF,
        0x11,
        0xE0,
        0xA1,
        0xB1,
        0x1A,
        0xE1,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
      ]);
      final detection = FileContentDetector.detect(
        filename: 'notes.doc',
        header: header,
      );
      expect(detection.kind, FileContentKind.legacyWord);
      expect(detection.confidence, FileContentConfidence.containerHint);
      expect(detection.isTextual, isFalse);
      expect(detection.matchesExtension, isTrue);
    });

    test('OOXML content types identify the Office family', () {
      final header = _zipEntry('[Content_Types].xml', utf8.encode('<Types/>'));
      final word = FileContentDetector.detect(
        filename: 'notes.docx',
        header: header,
      );
      expect(word.kind, FileContentKind.ooxmlWord);
      expect(word.isOfficeContainer, isTrue);
      expect(word.matchesExtension, isTrue);

      final sheet = FileContentDetector.detect(
        filename: 'budget.xlsx',
        header: header,
      );
      expect(sheet.kind, FileContentKind.ooxmlSheet);
    });

    test('stored mimetype structure verifies EPUB and ODF', () {
      final epub = FileContentDetector.detect(
        filename: 'book.epub',
        header: _zipEntry('mimetype', ascii.encode('application/epub+zip')),
      );
      expect(epub.kind, FileContentKind.epub);
      expect(epub.confidence, FileContentConfidence.structureVerified);

      final odt = FileContentDetector.detect(
        filename: 'notes.odt',
        header: _zipEntry(
          'mimetype',
          ascii.encode('application/vnd.oasis.opendocument.text'),
        ),
      );
      expect(odt.kind, FileContentKind.odfText);
      expect(odt.confidence, FileContentConfidence.structureVerified);
    });

    test('a truncated ZIP header still keeps the Office family', () {
      final header = Uint8List.fromList(<int>[0x50, 0x4B, 0x03, 0x04]);
      final detection = FileContentDetector.detect(
        filename: 'notes.docx',
        header: header,
      );
      expect(detection.kind, FileContentKind.ooxmlWord);
      expect(detection.isTextual, isFalse);
    });

    test('a strong signature wins over a misleading suffix', () {
      final detection = FileContentDetector.detect(
        filename: 'notes.doc',
        header: _utf8('%PDF-1.7\n'),
      );
      expect(detection.kind, FileContentKind.pdf);
      expect(detection.isTextual, isFalse);
    });

    test('empty and binary headers stay conservative', () {
      final empty = FileContentDetector.detect(
        filename: 'notes.doc',
        header: Uint8List(0),
      );
      expect(empty.kind, FileContentKind.unknown);
      expect(empty.confidence, FileContentConfidence.none);

      final binary = FileContentDetector.detect(
        filename: 'notes.doc',
        header: Uint8List.fromList(<int>[0, 1, 2, 3, 0, 255, 254, 0]),
      );
      expect(binary.kind, FileContentKind.binary);
      expect(binary.isTextual, isFalse);
    });
  });
}
