import 'dart:convert';
import 'dart:typed_data';

import 'package:quds_office_engine/pdf_file.dart';
import 'package:quds_office_engine/quds_office_engine.dart' show PdfFlate;
import 'package:test/test.dart';

Uint8List _pdf(List<List<int>> objects, {String trailer = ''}) {
  final out = BytesBuilder()..add(ascii.encode('%PDF-1.7\n'));
  final offsets = <int>[];
  for (final (index, object) in objects.indexed) {
    offsets.add(out.length);
    out.add(ascii.encode('${index + 1} 0 obj\n'));
    out.add(object);
    out.add(ascii.encode('\nendobj\n'));
  }
  final xref = out.length;
  out.add(
    ascii.encode(
      'xref\n0 ${offsets.length + 1}\n0000000000 65535 f \n'
      '${offsets.map((offset) => '${'$offset'.padLeft(10, '0')} 00000 n \n').join()}'
      'trailer\n<< /Size ${offsets.length + 1} /Root 1 0 R $trailer >>\n'
      'startxref\n$xref\n%%EOF\n',
    ),
  );
  return out.takeBytes();
}

List<int> _stream(List<int> data, [String dictionary = '']) => [
  ...ascii.encode('<< /Length ${data.length} $dictionary >>\nstream\n'),
  ...data,
  ...ascii.encode('\nendstream'),
];

Uint8List _page(List<int> content, {String trailer = '', String filter = ''}) =>
    _pdf([
      ascii.encode('<< /Type /Catalog /Pages 2 0 R /OpenAction 8 0 R >>'),
      ascii.encode(
        '<< /Type /Pages /Kids [3 0 R] /Count 1 '
        '/Resources << /Font << /F1 5 0 R >> /XObject << /Im 6 0 R >> >> >>',
      ),
      ascii.encode(
        '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] '
        '/Contents 4 0 R /Annots [7 0 R] >>',
      ),
      _stream(content, filter),
      ascii.encode('<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>'),
      _stream([
        1,
        2,
        3,
      ], '/Subtype /Image /Width 65535 /Height 65535 /Filter /JPXDecode'),
      ascii.encode('<< /Subtype /Text /Contents (Annotation marker) >>'),
      ascii.encode('<< /S /JavaScript /JS (Script marker) >>'),
    ], trailer: trailer);

Uint8List _modernPdf() {
  final out = BytesBuilder()..add(ascii.encode('%PDF-1.7\n'));
  final offsets = <int, int>{};
  void add(int id, List<int> object) {
    offsets[id] = out.length;
    out.add(ascii.encode('$id 0 obj\n'));
    out.add(object);
    out.add(ascii.encode('\nendobj\n'));
  }

  add(
    3,
    ascii.encode(
      '<< /Type /Page /Parent 2 0 R /Contents 4 0 R '
      '/Resources << /Font << /F1 5 0 R >> >> >>',
    ),
  );
  add(4, _stream(ascii.encode('BT /F1 12 Tf (Modern ledger) Tj ET')));
  add(
    5,
    ascii.encode('<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>'),
  );

  const catalog = '<< /Type /Catalog /Pages 2 0 R >> ';
  const pages = '<< /Type /Pages /Kids [3 0 R] /Count 1 >>';
  final header = '1 0 2 ${catalog.length} ';
  add(
    6,
    _stream(
      PdfFlate.compress(ascii.encode('$header$catalog$pages')),
      '/Type /ObjStm /N 2 /First ${header.length} /Filter /FlateDecode',
    ),
  );

  final xrefOffset = out.length;
  final table = ByteData(8 * 7);
  for (var id = 0; id < 8; id++) {
    final at = id * 7;
    final packed = id == 1 || id == 2;
    table.setUint8(at, id == 0 ? 0 : (packed ? 2 : 1));
    table.setUint32(at + 1, packed ? 6 : (offsets[id] ?? xrefOffset));
    table.setUint16(at + 5, packed ? id - 1 : 0);
  }
  add(
    7,
    _stream(
      PdfFlate.compress(table.buffer.asUint8List()),
      '/Type /XRef /Size 8 /W [1 4 2] /Root 1 0 R /Filter /FlateDecode',
    ),
  );
  out.add(ascii.encode('startxref\n$xrefOffset\n%%EOF\n'));
  return out.takeBytes();
}

final _limit = throwsA(
  isA<PdfOpenException>().having(
    (error) => error.error,
    'error',
    PdfOpenError.limit,
  ),
);

void main() {
  test(
    'extracts compressed page text and skips actions, annotations and images',
    () {
      final bytes = _page(
        PdfFlate.compress(
          ascii.encode('q /Im Do Q BT /F1 12 Tf (Invoice Harbor) Tj ET'),
        ),
        filter: '/Filter /FlateDecode',
      );
      expect(PdfFile.searchText(bytes), 'Invoice Harbor');
      expect(() => PdfFile.searchText(bytes, maxTextCodeUnits: 5), _limit);
    },
  );

  test('reads compressed cross-reference and object streams', () {
    expect(PdfFile.searchText(_modernPdf()), 'Modern ledger');
  });

  test('rejects encrypted and malformed files without a text projection', () {
    final protected = _page(
      ascii.encode('BT (Hidden text) Tj ET'),
      trailer: '/Encrypt 8 0 R',
    );
    expect(
      () => PdfFile.searchText(protected),
      throwsA(
        isA<PdfOpenException>().having(
          (error) => error.error,
          'error',
          PdfOpenError.encrypted,
        ),
      ),
    );
    expect(
      () => PdfFile.searchText(
        Uint8List.fromList(ascii.encode('%PDF-1.7\nfake')),
      ),
      throwsA(isA<PdfOpenException>()),
    );
  });

  test('rejects oversized stream expansion and nested page operands', () {
    final bomb = _page(
      PdfFlate.compress(Uint8List(500 * 1024)),
      filter: '/Filter /FlateDecode',
    );
    expect(() => PdfFile.searchText(bomb), _limit);
    final nested = _page(ascii.encode('${'[' * 70}(literal)${']' * 70} TJ'));
    expect(() => PdfFile.searchText(nested), _limit);
  });
}
