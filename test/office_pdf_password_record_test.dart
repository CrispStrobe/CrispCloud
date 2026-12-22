import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart' as office;
// The security handler has no public entry point of its own.
// ignore: implementation_imports
import 'package:quds_office_engine/src/pdf/file/crypto/pdf_security.dart';

office.PdfCosDict _encryption(List<int> Function(List<int> record) pad) {
  final salts = List<int>.generate(16, (index) => index + 1);
  final user = [...sha256.convert(salts.sublist(0, 8)).bytes, ...salts];
  office.PdfCosString text(List<int> bytes) =>
      office.PdfCosString(Uint8List.fromList(bytes));
  return office.PdfCosDict()
    ..['Filter'] = const office.PdfCosName('Standard')
    ..['V'] = const office.PdfCosInt(5)
    ..['R'] = const office.PdfCosInt(5)
    ..['P'] = const office.PdfCosInt(-4)
    ..['U'] = text(pad(user))
    ..['O'] = text(pad(List.filled(48, 7)))
    ..['UE'] = text(List.filled(32, 3))
    ..['OE'] = text(List.filled(32, 4));
}

void main() {
  test('Acrobat password records padded to 127 bytes open', () {
    final exact = PdfSecurity.open(_encryption((r) => r), null);
    final padded = PdfSecurity.open(
      _encryption((r) => [...r, ...List.filled(127 - r.length, 0)]),
      null,
    );
    expect(exact, isNotNull);
    expect(padded, isNotNull);
  });

  test('records with other trailing data stay rejected', () {
    expect(
      () => PdfSecurity.open(_encryption((r) => [...r, 0, 1]), null),
      throwsA(isA<office.PdfOpenException>()),
    );
  });
}
