import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:quds_office_engine/pdf_file.dart';
import 'package:quds_office_engine/src/crypto/aes.dart';
import 'package:quds_office_engine/src/pdf/file/cos/pdf_cos_reader.dart';
import 'package:quds_office_engine/src/pdf/file/cos/pdf_store.dart';
import 'package:quds_office_engine/src/pdf/file/cos/pdf_xref.dart';
import 'package:quds_office_engine/src/pdf/file/crypto/pdf_password_prep.dart';
import 'package:test/test.dart';

Uint8List _fixture(String name) =>
    File('test/fixtures/pdf_security/$name.pdf').readAsBytesSync();

Matcher _openError(PdfOpenError error) =>
    isA<PdfOpenException>().having((value) => value.error, 'error', error);

PdfCosDict _encryption(Uint8List bytes) {
  final reader = PdfCosReader(bytes);
  final xref = PdfXref.parse(bytes, reader);
  final store = PdfCosStore(bytes: bytes, xref: xref, reader: reader);
  return store.asDict(xref.trailer['Encrypt'])!;
}

void _verifyContent(PdfFile pdf) {
  expect(pdf.encrypted, isTrue);
  expect(pdf.pageCount, 1);
  expect(pdf.displayList(0).plainText, 'Protected PDF fixture');
  expect(pdf.info.author, 'Fixture Writer');
  expect(pdf.info.subject, 'Encrypted string');
  expect(pdf.documentXmp, contains('PDF security fixture metadata'));
}

void main() {
  test('full-quality print is separate from extracting protected pages', () {
    final restricted = PdfFile.open(_fixture('r6-empty'));
    expect(() => restricted.printPages([0]), throwsUnsupportedError);
    expect(() => restricted.extractPages([0]), throwsUnsupportedError);
    expect(
      () => PdfToolbox.extract([PdfPageSource(restricted.originalBytes)]),
      throwsUnsupportedError,
    );
    final printable = PdfFile.open(
      _fixture('r6-normalized'),
      password: 'pass café IX',
    );
    final spoolBytes = printable.printPages([0]);
    final spool = PdfFile.open(spoolBytes);
    expect(spool.encrypted, isFalse);
    expect(spool.displayList(0).plainText, 'Protected PDF fixture');
    expect(
      PdfIncrementalSave.write(
        originalBytes: printable.originalBytes,
        file: printable,
      ),
      printable.originalBytes,
    );
    printable.rotatePage(0, 90);
    expect(
      () => PdfIncrementalSave.write(
        originalBytes: printable.originalBytes,
        file: printable,
      ),
      throwsUnsupportedError,
    );
  });

  test('opens qpdf Revision 6 with an empty password and clear metadata', () {
    final bytes = _fixture('r6-empty');
    final pdf = PdfFile.open(bytes);
    _verifyContent(pdf);
    final security = pdf.permissions!;
    expect(security.revision, 6);
    expect(security.encryptMetadata, isFalse);
    expect(security.canPrint, isTrue);
    expect(security.canPrintHighQuality, isFalse);
    expect(security.canModify, isFalse);
    expect(security.canAnnotate, isFalse);
    expect(security.canCopy, isFalse);
    final info = pdf.store.asDict(pdf.store.xref.trailer['Info'])!;
    expect(
      pdfCosText(pdf.store.asDict(info['Custom'])?['Nested']),
      'Encrypted nested string',
    );

    final owner = PdfFile.open(bytes, password: 'owner password');
    _verifyContent(owner);
    expect(owner.permissions!.canCopy, isFalse);
    expect(owner.permissions!.canPrintHighQuality, isFalse);
    expect(
      () => PdfFile.open(bytes, password: 'bad'),
      throwsA(_openError(PdfOpenError.wrongPassword)),
    );
  });

  test('opens separate Unicode Revision 6 user and owner passwords', () {
    final bytes = _fixture('r6-unicode');
    expect(
      () => PdfFile.open(bytes),
      throwsA(_openError(PdfOpenError.encrypted)),
    );
    for (final password in ['', 'Rätsel-南', 'ägare-京都 ']) {
      expect(
        () => PdfFile.open(bytes, password: password),
        throwsA(_openError(PdfOpenError.wrongPassword)),
      );
    }
    for (final password in ['Rätsel-北', 'ägare-京都']) {
      final pdf = PdfFile.open(bytes, password: password);
      _verifyContent(pdf);
      expect(pdf.permissions!.canPrint, isFalse);
      expect(pdf.permissions!.canPrintHighQuality, isFalse);
    }
  });

  test('prepares ISO 32000 passwords before the byte limit', () {
    final bytes = _fixture('r6-normalized');
    final pdf = PdfFile.open(bytes, password: 'pass cafe\u0301\u00a0\u2168');
    _verifyContent(pdf);
    expect(pdf.permissions!.canPrintHighQuality, isTrue);
  });

  test('accepts a literal UTF-8 qpdf password and truncates at 127 bytes', () {
    final bytes = _fixture('r6-literal');
    final password = 'e\u0301${'x' * 124}';
    _verifyContent(PdfFile.open(bytes, password: password));
    _verifyContent(PdfFile.open(bytes, password: '$password ignored'));
    expect(
      () => PdfFile.open(bytes, password: 'é${'x' * 124}'),
      throwsA(_openError(PdfOpenError.wrongPassword)),
    );
  });

  test('applies SASLprep mappings, composition, and bidi constraints', () {
    expect(preparePdfPassword('I\u00adX'), 'IX');
    expect(preparePdfPassword('\u00ad'), '');
    expect(preparePdfPassword('\u00a0x\u2168'), ' xIX');
    expect(preparePdfPassword('e\u0301'), 'é');
    expect(preparePdfPassword('a\u0340'), 'à');
    expect(preparePdfPassword('A\u0307\u0323'), '\u1ea0\u0307');
    expect(preparePdfPassword('\u1100\u1161\u11a8'), '각');
    expect(preparePdfPassword('각'), '각');
    expect(preparePdfPassword('مَ1ر'), 'مَ1ر');
    expect(preparePdfPassword('مَ1رْ'), isNull);
    expect(preparePdfPassword('abcمرحبا'), isNull);
    expect(preparePdfPassword('مرحبا1'), isNull);
    expect(preparePdfPassword('x\u0007'), isNull);
    expect(preparePdfPassword('x\u0221'), isNull);
  });

  test(
    'rejects invalid permission records and inconsistent metadata flags',
    () {
      final bytes = _fixture('r6-empty');
      final original = _encryption(bytes);
      for (final changes in <Map<String, PdfCos>>[
        {'P': const PdfCosInt(-4)},
        {'EncryptMetadata': const PdfCosBool(true)},
        {'Perms': PdfCosString(Uint8List(16))},
        {'Perms': PdfCosString(Uint8List(15))},
        {'UE': PdfCosString(Uint8List(33))},
        {'V': const PdfCosInt(4)},
        {'R': const PdfCosInt(7)},
        {'StmF': const PdfCosName('Unknown')},
      ]) {
        final changed = PdfCosDict({...original.values, ...changes});
        expect(
          () => PdfSecurity.open(changed, null),
          throwsA(_openError(PdfOpenError.unsupportedHandler)),
          reason: changes.keys.join(', '),
        );
      }
    },
  );

  test('uses the declared stream/string crypt filters', () {
    final original = _encryption(_fixture('r6-empty'));
    final dictionary = PdfCosDict({
      ...original.values,
      'StmF': const PdfCosName('Identity'),
    });
    final security = PdfSecurity.open(dictionary, null)!;
    final clear = Uint8List.fromList(utf8.encode('Stream or PDF string'));
    final iv = Uint8List(16);
    final cipher = Uint8List.fromList([
      ...iv,
      ...Aes.cbcEncrypt(security.key, iv, clear),
    ]);
    PdfCos? resolve(PdfCos? value) => value;
    expect(
      () => security.decrypt(clear, 1, 0),
      throwsA(_openError(PdfOpenError.badXref)),
    );
    expect(security.decrypt(cipher, 1, 0), clear);
    expect(
      security.decryptStream(
        PdfCosStream(PdfCosDict(), clear),
        1,
        0,
        resolve: resolve,
      ),
      clear,
    );
    final explicit = PdfCosStream(
      PdfCosDict({
        'Filter': const PdfCosName('Crypt'),
        'DecodeParms': PdfCosDict({'Name': const PdfCosName('StdCF')}),
      }),
      cipher,
    );
    expect(security.decryptStream(explicit, 1, 0, resolve: resolve), clear);
  });

  test('maintains qpdf Revision 2 through 5 compatibility', () {
    for (final revision in [2, 3, 4, 5]) {
      final bytes = _fixture('r$revision');
      final pdf = PdfFile.open(
        bytes,
        password: revision == 5 ? 'user password' : 'legacy',
      );
      _verifyContent(pdf);
      expect(pdf.permissions!.revision, revision);
      expect(pdf.permissions!.canPrint, isTrue);
      expect(
        pdf.permissions!.canPrintHighQuality,
        revision == 2 || revision == 5,
      );
    }
    _verifyContent(PdfFile.open(_fixture('r5'), password: 'legacy owner'));
  });
}
