// SPDX-License-Identifier: MPL-2.0

import 'dart:convert';
import 'dart:typed_data';

import 'package:test/test.dart';

import '../tool/js/legacy_doc_text_json.dart';
import 'support/structured_word_fixture.dart';

Map<String, Object?> _run(Uint8List bytes, [String? options]) =>
    jsonDecode(legacyDocExtractTextJson(bytes, options))
        as Map<String, Object?>;

void main() {
  test('text and metadata of a Word document', () {
    final result = _run(
      StructuredWordFixture(
        pieces: const [WordFixturePiece('Hello\r')],
      ).build(),
    );
    expect(result['ok'], isTrue);
    expect(result['kind'], 'compound');
    expect(result['source'], 'structured');
    expect(result['text'], 'Hello');
    expect(result['warnings'], isA<List>());
    expect(result['limitations'], isEmpty);
  });

  test('errors are typed and never thrown', () {
    final encrypted = _run(
      StructuredWordFixture(
        pieces: const [WordFixturePiece('Secret\r')],
        flags: 0x0300,
      ).build(),
    );
    expect(encrypted['ok'], isFalse);
    expect((encrypted['error'] as Map)['type'], 'encrypted');

    final rtf = _run(Uint8List.fromList(latin1.encode('{\\rtf1 x}')));
    expect(rtf['error'], containsPair('type', 'notLegacyWord'));
    expect(rtf['error'], containsPair('kind', 'rtf'));

    final options = _run(Uint8List.fromList([1, 2, 3]), 'not json');
    expect(options['error'], containsPair('type', 'invalid'));
  });

  test('hidden text can be excluded', () {
    final bytes = StructuredWordFixture(
      pieces: const [WordFixturePiece('Hello\r')],
    ).build();
    expect(_run(bytes, '{"includeHiddenText": false}')['text'], 'Hello');
  });
}
