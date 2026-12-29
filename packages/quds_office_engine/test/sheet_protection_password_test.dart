import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

SmlSheetProtection _native(Map<String, String> attributes) =>
    SmlSheetProtection(nativeAttributes: attributes);

void main() {
  test('passwords of files are checked as Excel does it', () {
    // The hashes come from another implementation of ISO/IEC 29500-1, 18.3.1.85.
    final modern = _native({
      'algorithmName': 'SHA-512',
      'hashValue':
          'IXm+8F/f5b0spkZCkmX3nuYxMUB2mzNgAU4vg++I4hECWJ6XRbT2NA+mdOHa/ib9WSb6'
          'xRUMlDUBUXhq0c0LQQ==',
      'saltValue': 'AAECAwQFBgcICQoLDA0ODw==',
      'spinCount': '1000',
    });
    expect(modern.needsPassword, isTrue);
    expect(modern.isPassword('Schlüssel שלום'), isTrue);
    expect(modern.isPassword('Schlüssel'), isFalse);
    expect(modern.isPassword(''), isFalse);

    final sha1 = _native({
      'algorithmName': 'SHA-1',
      'hashValue': 'BLbY8cQdE/ZbK6GQR8yejeLMTeQ=',
      'saltValue': 'AAECAwQFBgcICQoLDA0ODw==',
      'spinCount': '3',
    });
    expect(sha1.isPassword('abc'), isTrue);
    expect(sha1.isPassword('abd'), isFalse);

    // Before Excel 2013.
    for (final (hash, password) in [('CBEB', 'test'), ('83AF', 'password')]) {
      final old = _native({'password': hash});
      expect(old.isPassword(password), isTrue);
      expect(old.isPassword('$password!'), isFalse);
    }
  });

  test('without a password anyone may unprotect', () {
    expect(SmlSheetProtection().needsPassword, isFalse);
    expect(SmlSheetProtection().isPassword(''), isTrue);
    expect(SmlSheetProtection.withPassword('').needsPassword, isFalse);
  });

  test('what cannot be checked is not called wrong', () {
    for (final attributes in [
      {'algorithmName': 'WHIRLPOOL', 'hashValue': 'AAAA'},
      {'algorithmName': 'SHA-512', 'hashValue': 'AAAA', 'saltValue': '%'},
      {
        'algorithmName': 'SHA-512',
        'hashValue': 'AAAA',
        'spinCount': '999999999999',
      },
      {'password': 'XYZ'},
    ]) {
      final protection = _native(attributes);
      expect(protection.needsPassword, isTrue, reason: '$attributes');
      expect(protection.isPassword('a'), isNull, reason: '$attributes');
    }
  });

  test('a password of ours survives saving, but is not in the file', () {
    final book = SmlWorkbook();
    book.firstSheet.cellA1('A1').value = 1;
    book.firstSheet.protection = SmlSheetProtection.withPassword('geheim');
    final again = SheetDeserializer()
        .read(SheetSerializer().write(book))
        .firstSheet
        .protection!;
    expect(again.enabled, isTrue);
    expect(again.password, isEmpty);
    expect(again.nativeAttributes.values, isNot(contains('geheim')));
    expect(again.isPassword('geheim'), isTrue);
    expect(again.isPassword('Geheim'), isFalse);
  });
}
