import 'dart:convert';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

String _content(SmlWorkbook book) => utf8.decode(
  ZipReader.fromBytes(OdsSheetWriter.writeBytes(book)).read('content.xml'),
);

SmlWorkbook _reopened(SmlWorkbook book) =>
    OdsSheetReader.readBytes(OdsSheetWriter.writeBytes(book));

String _show(SmlDataValidation rule) =>
    '${rule.range.start.a1}:${rule.range.end.a1} ${rule.kind.name} '
    '${rule.operator.name} ${rule.formula1} | ${rule.formula2}';

void main() {
  test('every kind of limit is kept, written as other programs do', () {
    final conditions = {
      for (final kind in [
        SmlValidationKind.whole,
        SmlValidationKind.decimal,
        SmlValidationKind.date,
        SmlValidationKind.time,
        SmlValidationKind.textLength,
      ])
        for (final operator in SmlValidationOperator.values)
          (kind, operator): switch (kind) {
            SmlValidationKind.textLength => 'cell-content-text-length',
            _ =>
              'cell-content-is-'
                  '${switch (kind) {
                    SmlValidationKind.whole => 'whole-number',
                    SmlValidationKind.decimal => 'decimal-number',
                    _ => kind.name,
                  }}() and cell-content',
          },
    };
    final signs = {
      SmlValidationOperator.between: '-is-between(1,[.\$Z\$1]*2)',
      SmlValidationOperator.notBetween: '-is-not-between(1,[.\$Z\$1]*2)',
      SmlValidationOperator.equal: '()=1',
      SmlValidationOperator.notEqual: '()!=1',
      SmlValidationOperator.greaterThan: '()>1',
      SmlValidationOperator.lessThan: '()<1',
      SmlValidationOperator.greaterThanOrEqual: '()>=1',
      SmlValidationOperator.lessThanOrEqual: '()<=1',
    };
    for (final MapEntry(key: (kind, operator), value: start)
        in conditions.entries) {
      final two =
          operator == SmlValidationOperator.between ||
          operator == SmlValidationOperator.notBetween;
      final book = SmlWorkbook();
      book.firstSheet.validations.add(
        SmlDataValidation(
          range: SmlRange.parse('B2:C5'),
          kind: kind,
          operator: operator,
          formula1: '1',
          formula2: two ? r'$Z$1*2' : '',
        ),
      );
      final condition = RegExp('table:condition="([^"]*)"')
          .firstMatch(_content(book))![1]!
          .replaceAll('&lt;', '<')
          .replaceAll('&gt;', '>');
      expect(condition, 'of:$start${signs[operator]}');
      expect(
        _show(_reopened(book).firstSheet.validations.single),
        _show(book.firstSheet.validations.single),
      );
    }
  });

  test('dates are written as numbers, not as subtractions', () {
    final book = SmlWorkbook();
    book.firstSheet.validations.add(
      SmlDataValidation(
        range: SmlRange.parse('A1'),
        kind: SmlValidationKind.date,
        operator: SmlValidationOperator.greaterThan,
        formula1: '2026-02-03',
      ),
    );
    expect(_content(book), contains('cell-content()&gt;46056"'));
  });

  test('a rule for a whole column stays one rule', () {
    final book = SmlWorkbook();
    book.firstSheet
      ..cellA1('A1').value = 'Name'
      ..cellA1('B3').value = 4
      ..validations.addAll([
        SmlDataValidation(
          range: SmlRange.parse('B2:B1048576'),
          kind: SmlValidationKind.custom,
          formula1: 'B2>A2',
        ),
        SmlDataValidation(
          range: SmlRange.parse('D2:F1500'),
          kind: SmlValidationKind.whole,
          formula1: '1',
          formula2: '5',
        ),
      ]);
    final sheet = _reopened(book).firstSheet;
    expect(sheet.validations.map(_show), [
      'B2:B1048576 custom between B2>A2 | ',
      'D2:F1500 whole between 1 | 5',
    ]);
    expect(sheet.cellA1('B3').value, 4);
    expect(sheet.usedExtent().row, 2);
  });

  test('formulas are moved for the parts of a rule', () {
    final book = SmlWorkbook();
    final sheet = book.firstSheet;
    // The later rule wins, and splits the first into parts.
    sheet.validations.addAll([
      SmlDataValidation(
        range: SmlRange.parse('B1:B5'),
        kind: SmlValidationKind.custom,
        formula1: 'B1>A1',
      ),
      SmlDataValidation(
        range: SmlRange.parse('B3'),
        kind: SmlValidationKind.any,
        prompt: 'Total',
      ),
    ]);
    final rules = _reopened(book).firstSheet.validations;
    expect(rules.map(_show), [
      'B1:B2 custom between B1>A1 | ',
      'B4:B5 custom between B4>A4 | ',
      'B3:B3 any between  | ',
    ]);
    expect(rules.last.prompt, 'Total');
  });

  test('lists keep their source, and items may hold separators', () {
    final book = SmlWorkbook();
    SmlDataValidation list(String range, String source) => SmlDataValidation(
      range: SmlRange.parse(range),
      kind: SmlValidationKind.list,
      formula1: source,
    );
    book.firstSheet
      ..cellA1('Z1').value = 3
      ..cellA1('Z2').value = 'x;y'
      ..validations.addAll([
        list('A1:A9', r'=$Z$1:$Z$2'),
        list('B1:B9', '=colors'),
        list('C1:C9', 'a;b,c "d"'),
      ]);
    final reopened = _reopened(book);
    final rules = reopened.firstSheet.validations;
    expect(rules.map((rule) => rule.formula1), [
      r'=$Z$1:$Z$2',
      '=colors',
      'a;b,c "d"',
    ]);
    expect(
      SmlValidationCheck(
        reopened,
        reopened.firstSheet,
      ).items(rules.first, rules.first.range.start),
      ['3', 'x;y'],
    );
  });

  test('wrong values are refused only if the file says so', () {
    final book = SmlWorkbook();
    for (final (row, shown) in [null, true, false].indexed) {
      book.firstSheet.validations.add(
        SmlDataValidation(
          range: SmlRange.parse('A${row + 1}'),
          kind: SmlValidationKind.whole,
          formula1: '1',
          formula2: '5',
          showErrorMessage: shown,
        ),
      );
    }
    expect(
      _reopened(
        book,
      ).firstSheet.validations.map((rule) => rule.showErrorMessage),
      [true, true, false],
    );
  });

  test('names are written so that they do not move', () {
    final book = SmlWorkbook();
    book.namedRanges.add(
      SmlNamedRange(
        name: 'prices',
        sheetName: book.firstSheet.name,
        range: SmlRange.parse('A1:B2'),
      ),
    );
    expect(
      _content(book),
      matches(r"table:cell-range-address=.\$'?Sheet1'?\.\$A\$1:\.\$B\$2"),
    );
    final name = _reopened(book).namedRanges.single;
    expect((name.name, name.range.end.a1), ('prices', 'B2'));
  });

  test('days that are counted from 1904 stay the same days', () {
    final book = SmlWorkbook(uses1904Dates: true);
    book.firstSheet.cellA1('A1').value = 40000;
    expect(
      _content(book),
      contains('<table:null-date table:date-value="1904-01-01"/>'),
    );
    final reopened = _reopened(book);
    expect(reopened.uses1904Dates, isTrue);
    expect(reopened.firstSheet.cellA1('A1').value, 40000);
    expect(_reopened(SmlWorkbook()).uses1904Dates, isFalse);
  });

  test('a book whose sheets are protected stays so', () {
    final book = SmlWorkbook()..locksStructure = true;
    expect(_content(book), contains('table:structure-protected="true"'));
    expect(_reopened(book).locksStructure, isTrue);
    expect(_reopened(SmlWorkbook()).locksStructure, isFalse);
    expect(_content(SmlWorkbook()), isNot(contains('structure-protected')));
  });

  test('numbers without a format are shortened to fit', () {
    String fit(String text, int room, [String separator = '.']) =>
        fitGeneralNumber(
          text,
          separator,
          room + .0,
          (text) => text.length + .0,
        );
    expect(fit('12345.6789', 8), '12345.68');
    expect(fit('12345,6789', 7, ','), '12345,7');
    expect(fit('12345.6789', 5), '12346');
    expect(fit('123456789012', 11), '1.23457E+11');
    expect(fit('123456789012', 7), '1.2E+11');
    expect(fit('-123456789012', 6), '-1E+11');
    expect(fit('0.0000123', 7), '0.00001');
    expect(fit('0.0000123', 6), '1E-05');
    // Nothing fits.
    expect(fit('123456789012', 4), '123456789012');
  });
}
