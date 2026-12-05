import 'dart:convert';
import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:quds_office_engine/src/fonts/sbix_bitmap_font.dart';
import 'package:test/test.dart';

void main() {
  test('reads a glyph from the first collection face with bounded reads', () {
    final font = _testFont();
    final source = _CountingSource(font);
    final reader = SbixBitmapFont.open(source)!;

    expect(reader.glyph(0x270c), isNull);
    final glyph = reader.glyph(0x270d)!;
    expect(glyph.pixelsPerEm, 20);
    expect(glyph.offsetX, -2);
    expect(glyph.offsetY, 1);
    expect(PdfImageCodec.decodePng(glyph.png)?.width, 1);
    expect(source.bytesRead, lessThan(font.length));
  });

  test('rejects invalid table and bitmap ranges', () {
    final badStrike = _testFont();
    ByteData.sublistView(badStrike).setUint32(154, 0x7fffffff);
    final reader = SbixBitmapFont.open(MemoryByteSource(badStrike))!;
    expect(reader.glyph(0x270d), isNull);

    final badTable = _testFont();
    ByteData.sublistView(badTable).setUint32(80, 0xffffffff);
    expect(SbixBitmapFont.open(MemoryByteSource(badTable)), isNull);
  });

  test('resolves a named flag and bounds malformed PostScript names', () {
    final font = _testFontWithFlag();
    final reader = SbixBitmapFont.open(MemoryByteSource(font))!;
    expect(reader.flag(0x1f1e9, 0x1f1ea)?.png, reader.glyph(0x270d)!.png);
    expect(reader.flag(0x1f1ea, 0x1f1e9), isNull);

    // Mark the final Pascal string as having more bytes than its table.
    font[font.length - 14] = 63;
    final malformed = SbixBitmapFont.open(MemoryByteSource(font))!;
    expect(malformed.flag(0x1f1e9, 0x1f1ea), isNull);
    expect(malformed.glyph(0x270d), isNotNull);
  });

  test('shared image and mask paint on both pages using one object each', () {
    final glyph = PdfEmbeddedImage(
      name: 'Glyph',
      width: 1,
      height: 1,
      bytes: Uint8List.fromList([230, 150, 20]),
      maskBytes: Uint8List.fromList([200]),
      reuseAcrossPages: true,
    );
    final doc = PdfDocument();
    for (var index = 0; index < 2; index++) {
      final canvas = PdfCanvas(72, 72)..drawImage(glyph.name, 12, 12, 8, 8);
      doc.addPage(
        PdfPage(
          width: 72,
          height: 72,
          content: canvas.toStream(),
          images: [glyph],
        ),
      );
    }
    final bytes = doc.save();
    final file = PdfFile.open(bytes);
    expect(file.pageCount, 2);
    for (var index = 0; index < 2; index++) {
      expect(
        file.displayList(index).ops.whereType<PdfDrawImage>(),
        hasLength(1),
      );
    }
    expect('/Subtype /Image'.allMatches(latin1.decode(bytes)), hasLength(2));
  });
}

Uint8List _testFont() {
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8'
    '/x8AAwMCAO+aA1sAAAAASUVORK5CYII=',
  );
  final font = Uint8List(166 + png.length);
  final data = ByteData.sublistView(font);
  // TTC header and a single SFNT table directory.
  data.setUint32(0, 0x74746366);
  data.setUint32(4, 0x00010000);
  data.setUint32(8, 1);
  data.setUint32(12, 24);
  data.setUint32(24, 0x00010000);
  data.setUint16(28, 3);

  void table(int entry, int tag, int offset, int size) {
    data.setUint32(entry, tag);
    data.setUint32(entry + 8, offset);
    data.setUint32(entry + 12, size);
  }

  table(36, 0x6d617870, 84, 6);
  table(52, 0x636d6170, 90, 40);
  table(68, 0x73626978, 130, font.length - 130);
  // One Unicode cmap group maps the writing-hand character to glyph 1.
  data.setUint16(88, 2);
  data.setUint16(92, 1);
  data.setUint16(96, 4);
  data.setUint32(98, 12);
  data.setUint16(102, 12);
  data.setUint32(106, 28);
  data.setUint32(114, 1);
  data.setUint32(118, 0x270d);
  data.setUint32(122, 0x270d);
  data.setUint32(126, 1);

  data.setUint16(130, 1);
  data.setUint32(134, 1);
  data.setUint32(138, 12);
  data.setUint16(142, 20);
  data.setUint16(144, 72);
  data.setUint32(146, 16);
  data.setUint32(150, 16);
  data.setUint32(154, 24 + png.length);
  data.setInt16(158, -2);
  data.setInt16(160, 1);
  data.setUint32(162, 0x706e6720);
  font.setAll(166, png);
  return font;
}

Uint8List _testFontWithFlag() {
  final base = _testFont();
  final postOffset = base.length + 16;
  final name = ascii.encode('u1F1E9_u1F1EA');
  final postLength = 38 + 1 + name.length;
  // Make room for a fourth SFNT directory entry.
  final font = Uint8List(postOffset + postLength)
    ..setAll(0, base.take(84))
    ..setAll(100, base.skip(84));
  final data = ByteData.sublistView(font);
  data.setUint16(28, 4);
  for (final offset in [44, 60, 76]) {
    data.setUint32(offset, data.getUint32(offset) + 16);
  }
  data.setUint32(84, 0x706f7374);
  data.setUint32(92, postOffset);
  data.setUint32(96, postLength);
  data.setUint32(postOffset, 0x00020000);
  data.setUint16(postOffset + 32, 2);
  data.setUint16(postOffset + 36, 258);
  data.setUint8(postOffset + 38, name.length);
  font.setAll(postOffset + 39, name);
  return font;
}

class _CountingSource extends MemoryByteSource {
  _CountingSource(super.bytes);

  int bytesRead = 0;

  @override
  Uint8List view(int offset, int length) {
    bytesRead += length;
    return super.view(offset, length);
  }
}
