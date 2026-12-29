import 'dart:convert';
import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  Uint8List bytes(List<int> list) => Uint8List.fromList(list);

  test('a byte order mark says how a text is stored', () {
    expect(
      OfficeTextEncoding.marked(bytes([0xEF, 0xBB, 0xBF, ...utf8.encode('א')])),
      'א',
    );
    expect(OfficeTextEncoding.marked(bytes([0xFF, 0xFE, 0xD0, 0x05])), 'א');
    expect(OfficeTextEncoding.marked(bytes([0xFE, 0xFF, 0x05, 0xD0])), 'א');
    expect(OfficeTextEncoding.marked(bytes([0x61, 0x62, 0x63])), isNull);
    expect(OfficeTextEncoding.marked(bytes([])), isNull);
  });

  test('Unicode is told from other encodings', () {
    expect(OfficeTextEncoding.isUtf8(utf8.encode('größer')), isTrue);
    expect(OfficeTextEncoding.isUtf8(bytes([0x67, 0xF6, 0x6C])), isFalse);
  });

  test('texts of Windows are read', () {
    for (final (encoding, codes, text) in [
      (OfficeTextEncoding.western, [0x80, 0x20, 0xFC, 0x96], '€ ü–'),
      (OfficeTextEncoding.greek, [0xEB, 0xFC, 0xE3, 0xEF, 0xF2], 'λόγος'),
      (OfficeTextEncoding.hebrew, [0xF9, 0xD1, 0xEC, 0xE5, 0xED], 'שׁלום'),
      (OfficeTextEncoding.arabic, [0xDF, 0x8D, 0xC7, 0x81, 0xED], 'كچاپي'),
      (OfficeTextEncoding.utf8, [0x61, 0xFC], 'a\uFFFD'),
      (OfficeTextEncoding.greek, [0xAA], '\uFFFD'),
    ]) {
      expect(encoding.decode(bytes(codes)), text, reason: encoding.name);
    }
  });
}
