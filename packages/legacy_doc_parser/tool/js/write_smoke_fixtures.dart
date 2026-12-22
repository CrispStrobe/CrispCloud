// SPDX-License-Identifier: MPL-2.0

/// Writes synthetic documents for the JavaScript bundle smoke test, with the
/// Dart VM's JSON result for each, so the bundle can be checked for exact
/// parity with the VM. Every fixture is generated here; none is taken from
/// real documents.
///
/// Usage: dart run tool/js/write_smoke_fixtures.dart <output directory>
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../test/support/structured_word_fixture.dart';
import 'legacy_doc_text_json.dart';

Uint8List _b(String text) => Uint8List.fromList(latin1.encode(text));

List<int> _u16(int value) => [value & 0xff, value >> 8 & 0xff];

List<int> _u32(int value) => [
  value & 0xff,
  value >> 8 & 0xff,
  value >> 16 & 0xff,
  value >> 24 & 0xff,
];

Uint8List _word2(String text, {int flags = 0}) {
  final body = _b(text);
  final header = Uint8List(0x180);
  final data = ByteData.sublistView(header);
  data.setUint16(0, 0xa5db, Endian.little);
  data.setUint16(2, 0x2d, Endian.little);
  data.setUint16(10, flags, Endian.little);
  data.setUint32(0x18, 0x180, Endian.little);
  data.setUint32(0x1c, 0x180 + body.length, Endian.little);
  data.setUint32(0x34, body.length, Endian.little);
  return Uint8List.fromList([...header, ...body, ...List.filled(128, 7)]);
}

Uint8List _dos(List<int> text, {int ident = 0xbe31}) {
  final header = Uint8List(128);
  final data = ByteData.sublistView(header);
  data.setUint16(0, ident, Endian.little);
  data.setUint16(4, 0xab00, Endian.little);
  data.setUint32(0x0e, 128 + text.length, Endian.little);
  final padding = (128 - text.length % 128) % 128;
  return Uint8List.fromList([
    ...header,
    ...text,
    ...List.filled(padding, 0),
    ...List.filled(128, 0x55),
  ]);
}

Uint8List _wordPerfect(List<int> document, {int key = 0}) =>
    Uint8List.fromList([
      0xff, 0x57, 0x50, 0x43, //
      ..._u32(32),
      1, 0x0a, 0, 1, //
      ..._u16(key),
      0, 0,
      ...List.filled(16, 0),
      ...document,
    ]);

List<int> _wpExtended(int set, int character) => [0xc0, character, set, 0xc0];

void main(List<String> arguments) {
  if (arguments.length != 1) {
    stderr.writeln('usage: write_smoke_fixtures.dart <output directory>');
    exitCode = 64;
    return;
  }
  final fixtures = <String, Uint8List>{
    'word97.doc': StructuredWordFixture(
      pieces: const [WordFixturePiece('Hello legacy Word\rSecond paragraph\r')],
    ).build(),
    'word97-unicode.doc': StructuredWordFixture(
      pieces: const [
        WordFixturePiece('Grüße – “Zitat” € Ωmega\r', compressed: false),
      ],
    ).build(),
    'word97-encrypted.doc': StructuredWordFixture(
      pieces: const [WordFixturePiece('Secret\r')],
      flags: 0x0300,
    ).build(),
    'word2.doc': _word2('Gr\xfc\xdfe \x93Text\x94\r\nZweite Zeile\r\n'),
    'word2-fastsaved.doc': _word2('x\r\n', flags: 4),
    'word-dos.doc': _dos([
      ...latin1.encode('Gr'),
      0x81,
      0xe1,
      0x65,
      13,
      10,
      0x8e,
      0x70,
    ]),
    'write.wri': _dos(latin1.encode('Windows Write\r\nText'), ident: 0xbe32),
    'wordperfect.wpd': _wordPerfect([
      ...latin1.encode('Gr'),
      ..._wpExtended(1, 71),
      ...latin1.encode('n WordPerfect'),
      0x0a,
      ...latin1.encode('Zweite Zeile'),
      0x0a,
    ]),
    'wordperfect-locked.wpd': _wordPerfect([0x41], key: 0x1234),
    'rtf.doc': _b('{\\rtf1 Hello}'),
    'empty.doc': Uint8List(0),
  };
  final directory = Directory(arguments.single)..createSync(recursive: true);
  final manifest = <String, Object?>{};
  for (final MapEntry(key: name, value: bytes) in fixtures.entries) {
    File('${directory.path}/$name').writeAsBytesSync(bytes);
    manifest[name] = jsonDecode(legacyDocExtractTextJson(bytes, null));
  }
  File(
    '${directory.path}/manifest.json',
  ).writeAsStringSync(const JsonEncoder.withIndent('  ').convert(manifest));
  stdout.writeln('Wrote ${fixtures.length} fixtures to ${directory.path}');
}
