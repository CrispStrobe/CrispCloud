// SPDX-License-Identifier: MPL-2.0

import 'dart:typed_data';

import 'package:legacy_doc_parser/legacy_doc_parser.dart';
import 'package:test/test.dart';

import 'support/metafile_fixture.dart';
import 'support/structured_word_fixture.dart';

LegacyWordMetafileInfo _wmf(
  List<Uint8List> records, {
  bool allowWmfGdiFallback = false,
}) => parseLegacyWordMetafile(
  wmfFixture(records: records),
  format: LegacyWordImageFormat.wmf,
  bounds: const LegacyWordVectorBounds(0, 0, 200, 100),
  allowWmfGdiFallback: allowWmfGdiFallback,
);

Uint8List _record(int type, List<int> values) =>
    wmfRecord(type, [for (final value in values) ...wordU16(value)]);

void main() {
  test('fallback-only WMF state records remain unsupported by default', () {
    final result = _wmf([
      _record(0x0107, [1]),
      _record(0x0626, [15, 0]),
      _record(0x0324, [2, 0, 0, 20, 10]),
    ]);
    expect(result.previewSvg, isNull);
    expect(result.unsupportedPreviewRecords, [0x0107, 0x0626]);
  });

  test('fallback replays drawings beside inert stretch and escape records', () {
    final result = _wmf([
      _record(0x0107, [1]),
      _record(0x0626, [15, 0]),
      _record(0x0626, [37, 2, 0x4241]),
      _record(0x0324, [2, 0, 0, 20, 10]),
    ], allowWmfGdiFallback: true);
    expect(result.hasCompletePreview, isTrue);
    expect(result.previewSvg, contains('<path'));
    expect(result.unsupportedPreviewRecords, isEmpty);
    expect(result.nativeEmbeddingAllowed, isFalse);
  });

  test('R2_NOP suppresses paint without dropping the metafile', () {
    final records = [
      _record(0x0104, [11]),
      _record(0x0324, [2, 0, 0, 20, 10]),
    ];
    expect(_wmf(records).previewSvg, isNull);
    final result = _wmf(records, allowWmfGdiFallback: true);
    expect(result.hasCompletePreview, isTrue);
    expect(result.previewSvg, isNot(contains('<path')));
  });

  test('fallback does not accept unknown or malformed escape payloads', () {
    for (final escape in <List<int>>[
      [99, 0],
      [15, 2, 0x41, 0x42],
    ]) {
      final result = _wmf([_record(0x0626, escape)], allowWmfGdiFallback: true);
      expect(result.previewSvg, isNull, reason: '$escape');
      expect(result.unsupportedPreviewRecords, [0x0626], reason: '$escape');
    }
  });
}
