import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  Object? read(String text, String locale) =>
      readTypedCell(text, locale: locale).value;
  int day(int year, int month, int day) =>
      spreadsheetDateSerial(DateTime.utc(year, month, day));

  test('numbers as they are written in a region', () {
    for (final (locale, text, value) in [
      ('de_DE', '1,5', 1.5),
      ('de_DE', '1.234', 1234),
      ('de_DE', '1.234.567,89', 1234567.89),
      ('de_DE', '1.5', 1.5),
      ('de_DE', '-0,25', -0.25),
      ('de_DE', '\u22123', -3),
      ('de_DE', '50,5 %', 0.505),
      ('de_DE', '12,50 €', 12.5),
      ('de_DE', '-1.000 €', -1000),
      ('en_US', '1,234.5', 1234.5),
      ('en_US', r'$1,200', 1200),
      ('en_US', r'-$5', -5),
      ('en_US', '1e3', 1000),
      ('en_US', '7%', 0.07),
      ('fr', '1 234,5', 1234.5),
      ('fr', '1\u202F234,5', 1234.5),
      ('de_CH', '1’234.50', 1234.5),
      ('he', '₪ 12.5', 12.5),
      ('fa', '۱۲٫۵', 12.5),
      ('fa', '۵۰٪', 0.5),
      ('ar', '١٢٣', 123),
    ]) {
      expect(read(text, locale), value, reason: '$locale $text');
    }
  });

  test('what only looks like a number or date stays text', () {
    for (final (locale, text) in [
      ('en_US', '1,5'),
      ('en_US', '1,23,456'),
      ('de_DE', '3-4'),
      ('de_DE', '10/12'),
      ('de_DE', '1.2.3'),
      ('en_US', '12.11.2026'),
      ('de_DE', '31.02.2026'),
      ('de_DE', '3:1'),
      ('de_DE', '25:30'),
      ('de_DE', '119:176'),
      ('en_US', 'NaN'),
      ('en_US', 'Infinity'),
      ('en_US', '(5)'),
      ('en_US', '5 €%'),
      ('en_US', '1234567890123456'),
      ('en_US', "'alif"),
      ('en_US', "''alif"),
      ('he', 'א׳'),
      ('de_DE', '١٢٣'),
      ('de_DE', '-'),
      ('de_DE', '%'),
      ('de_DE', '€'),
      ('de_DE', '.'),
      ('de_DE', ','),
    ]) {
      expect(readTypedCell(text, locale: locale), (
        value: text,
        format: null,
      ), reason: '$locale $text');
    }
    expect(read("'5", 'de_DE'), '5');
    expect(read("'=A1", 'de_DE'), '=A1');
    expect(read('  ', 'de_DE'), isNull);
    expect(read('TRUE', 'de_DE'), isTrue);
  });

  test('dates and times', () {
    final date = day(2026, 12, 28);
    for (final (locale, text, value) in [
      ('de_DE', '28.12.2026', date),
      ('de_DE', '28.12.26', date),
      ('de_DE', '2026-12-28', date),
      ('de_DE', '28. Dezember 2026', date),
      ('en_US', '12/28/2026', date),
      ('en_GB', '28/12/2026', date),
      ('en_US', '28 Dec 2026', date),
      ('fr', '28/12/2026', date),
      ('he', '28.12.2026', date),
      ('fa', '2026/12/28', date),
      ('de_DE', '28.12.2026 18:00', date + 0.75),
      ('de_DE', '14:30', 14.5 / 24),
      ('de_DE', '06:00:00', 0.25),
      ('de_DE', '1.1.1900', 1),
    ]) {
      expect(read(text, locale), value, reason: '$locale $text');
    }
    expect(
      readTypedCell('1.1.1904', locale: 'de', uses1904Dates: true).value,
      0,
    );
    expect(readTypedCell('06:15', locale: 'de').format, 'hh:mm');
  });

  test('a value is read again as it was written for editing', () {
    for (final locale in ['de_DE', 'en_US', 'fr', 'de_CH', 'fa', 'ar', 'he']) {
      for (final (value, format) in [
        (1.5, 'General'),
        (1234, 'General'),
        (1.234, 'General'),
        (-0.001, '0'),
        (1e21, 'General'),
        (0.505, '0%'),
        (0.07, '0.00%'),
        (1 / 3, '0%'),
        (day(2026, 12, 28), 'mm-dd-yy'),
        (day(1926, 1, 2) + 0.25, 'm/d/yy h:mm'),
        (0.5, 'h:mm'),
        (1.5, '[h]:mm'),
        (30, 'mm-dd-yy'),
        ('text', 'General'),
        ('12', 'General'),
        ("'5", 'General'),
        ("''alif", 'General'),
        ('=x', 'General'),
        ('28.12.2026', 'General'),
      ]) {
        final written = writeTypedCell(value, locale: locale, format: format);
        final again = read(written, locale);
        if (value is num) {
          expect(again, closeTo(value, 1e-9), reason: '$locale $written');
        } else {
          expect(again, value, reason: '$locale $written');
        }
      }
    }
    expect(writeTypedCell(1.5, locale: 'de'), '1,5');
    expect(
      writeTypedCell(day(1926, 1, 2), locale: 'de', format: 'mm-dd-yy'),
      '02.01.1926',
    );
  });

  test('a cell takes the format of what is typed', () {
    final book = SmlWorkbook()..formulaLocale = 'de_DE';
    final sheet = book.firstSheet;
    String shown(SmlCell cell) =>
        book.styles!.format(cell.value, cell.styleIndex, locale: 'de_DE');
    final cell = sheet.cellA1('A1');
    for (final (typed, expected) in [
      ('12,50 €', '12,50 €'),
      ('1.234,5', '1.234,50'),
      ('28.12.2026', '28.12.26'),
      ('14:30', '14:30'),
      ('7 %', '7%'),
    ]) {
      final cell = sheet.cell(SmlCellRef(0, sheet.rows.length + 1));
      FormulaEvaluator.applyInput(book, sheet, cell, typed);
      expect(cell.type, SmlCellType.number);
      expect(shown(cell), expected);
      if (expected == '7%') {
        FormulaEvaluator.applyInput(book, sheet, cell, '12');
        expect(cell.value, 0.12);
      }
    }
    cell
      ..styleIndex = book.styles!.xfFor(numFmtCode: '@')
      ..hasExplicitStyleIndex = true;
    FormulaEvaluator.applyInput(book, sheet, cell, '007');
    expect(cell.value, '007');
    final read = SheetDeserializer().read(SheetSerializer().write(book));
    expect(read.firstSheet.cellA1('A1').value, '007');
    expect(
      read.styles!.format(
        read.firstSheet.cellA1('A3').value,
        read.firstSheet.cellA1('A3').styleIndex,
        locale: 'de_DE',
      ),
      '12,50 €',
    );
  });
}
