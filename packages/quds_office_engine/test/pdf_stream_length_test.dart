import 'dart:convert';
import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart' show PdfFile;
import 'package:quds_office_engine/src/pdf/file/cos/pdf_cos.dart';
import 'package:quds_office_engine/src/pdf/file/cos/pdf_cos_reader.dart';
import 'package:quds_office_engine/src/pdf/file/cos/pdf_open_error.dart';
import 'package:test/test.dart';

String _content(String length) {
  final object = latin1.encode(
    '1 0 obj<</Length $length>>stream\nBT ET\nendstream endobj',
  );
  final stream = PdfCosReader(object).parseObjectAt(0) as PdfCosStream;
  return latin1.decode(stream.raw).trim();
}

void main() {
  test('streams with a damaged length end where the file says so', () {
    expect(_content('5'), 'BT ET');
    expect(_content('-9'), 'BT ET');
    expect(_content('99999'), startsWith('BT ET'));
    expect(_content('9223372036854775807'), startsWith('BT ET'));
  });

  test('a file that ends in a stream with a negative length is refused', () {
    // Found by tool/fuzz/fuzz_pdf.dart.
    expect(
      () => PdfFile.open(
        Uint8List.fromList(latin1.encode('%PDF-1 0 obj<</Length -9>>stream')),
      ),
      throwsA(isA<PdfOpenException>()),
    );
  });
}
