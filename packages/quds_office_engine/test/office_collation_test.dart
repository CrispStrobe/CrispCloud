import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  test('words are in the order of a dictionary', () {
    for (final words in [
      ['Oslo', 'Ostern', 'Österreich', 'Osterz', 'Zypern'],
      ['Mass', 'Maß', 'Masse', 'Maße', 'Mast'],
      ['cote', 'coté', 'côte', 'côté', 'cotes'],
      ['ʿAbd', 'abends', 'Ābū', 'ibn', 'Łódź', 'Lot'],
      ['ἀρχή', 'βίος', 'Λόγος', 'λόγου', 'ψυχή', 'ὥρα'],
      ['אב', 'בְּרֵאשִׁית', 'גן', 'מים', 'מלך', 'שָׁלוֹם', 'תורה'],
      ['أحمد', 'بَاب', 'پدر', 'تاب', 'كتاب', 'گل', 'لوح', 'مُحَمَّد', 'يد'],
      ['', '1', '2', 'a', 'Z', 'α', 'א', 'ا', '😀'],
      ['ёж', 'ель', 'ехать', 'и', 'й'],
    ]) {
      expect(words.reversed.toList()..sort(compareOfficeText), words);
    }
  });

  test('only equal texts compare as equal', () {
    const words = [
      'a', 'A', 'ä', 'Ä', 'a\u0308', 'ae', 'æ', 'שלום', 'שָׁלוֹם', 'λογος', //
      'λόγος',
      'ΛΟΓΟΣ',
      'λογοσ',
      'محمد',
      'مُحَمَّد',
      'ﬁ',
      'fi',
      '',
      ' ',
      '\u05B8',
      'İ', 'i', 'ı', 'ß', 'ẞ', 'ss', 'پ', 'ب', 'ك', 'ک', '😀', '😁',
    ];
    for (final a in words) {
      for (final b in words) {
        expect(compareOfficeText(a, b, ignoreCase: false) == 0, a == b);
        expect(
          compareOfficeText(a, b) == 0,
          a.toLowerCase() == b.toLowerCase(),
          reason: '$a $b',
        );
        for (final ignoreCase in [true, false]) {
          int compare(String x, String y) =>
              compareOfficeText(x, y, ignoreCase: ignoreCase).sign;
          expect(compare(a, b), -compare(b, a));
          for (final c in words) {
            if (compare(a, b) <= 0 && compare(b, c) <= 0) {
              expect(compare(a, c), lessThanOrEqualTo(0), reason: '$a $b $c');
            }
          }
        }
      }
    }
    expect(compareOfficeText('A', 'a', ignoreCase: false), isNegative);
  });

  test('a sheet is sorted by numbers, words and blank cells', () {
    List<String> sorted(List<Object?> values, {bool ascending = true}) {
      final sheet = SmlWorkbook().firstSheet;
      for (final (i, value) in values.indexed) {
        sheet.cellA1('A${i + 1}').value = value;
        sheet.cellA1('B${i + 1}').value = i;
      }
      SmlAnalysis.sort(sheet, SmlRange.parse('A1:B${values.length}'), [
        SmlSortKey(column: 0, ascending: ascending),
      ], hasHeader: false);
      return [
        for (var i = 1; i <= values.length; i++) sheet.cellA1('A$i').asString,
      ];
    }

    const values = ['Zypern', '1a', null, 10, 'Österreich', 9, 'Oslo', 'ψ'];
    expect(sorted(values), [
      ...['9', '10', '1a', 'Oslo', 'Österreich', 'Zypern', 'ψ', ''],
    ]);
    expect(sorted(values, ascending: false), [
      ...['ψ', 'Zypern', 'Österreich', 'Oslo', '1a', '10', '9', ''],
    ]);
  });

  test('equal rows of a sheet keep their order', () {
    final sheet = SmlWorkbook().firstSheet;
    for (var i = 0; i < 200; i++) {
      sheet.cellA1('A${i + 1}').value = i.isEven ? 'b' : 'a';
      sheet.cellA1('B${i + 1}').value = i;
    }
    SmlAnalysis.sort(sheet, SmlRange.parse('A1:B200'), const [
      SmlSortKey(column: 0),
    ], hasHeader: false);
    expect(
      [for (var i = 1; i <= 200; i++) sheet.cellA1('B$i').asNumber],
      [for (var i = 1; i < 200; i += 2) i, for (var i = 0; i < 200; i += 2) i],
    );
  });

  test('formulas compare words in the same order', () {
    final book = SmlWorkbook();
    final sheet = book.firstSheet;
    for (final (i, word) in ['Zypern', 'Österreich', 'Oslo'].indexed) {
      sheet.cellA1('A${i + 1}').value = word;
    }
    final context = FormulaContext(
      workbook: book,
      sheet: sheet,
      origin: SmlCellRef.parse('F1'),
    );
    expect(evaluateFormula('="Ö"<"P"', context), true);
    expect(evaluateFormula('="ö"="Ö"', context), true);
    expect(evaluateFormula('="ö"="o"', context), false);
    expect(evaluateFormula('=COUNTIF(A1:A3,"<P")', context), 2);
    // Texts come after numbers, and those with digits are texts.
    expect(evaluateFormula('=A1>5', context), true);
    expect(evaluateFormula('=5>=A1', context), false);
    expect(evaluateFormula('="10"<"9"', context), true);
    expect(evaluateFormula('=B1<"a"', context), true);
    expect(evaluateFormula('=1+A1', context), '#VALUE!');
    FormulaEvaluator.applyInput(
      book,
      sheet,
      sheet.cellA1('D1'),
      '=SORT(A1:A3)',
    );
    expect(
      [for (var i = 1; i <= 3; i++) sheet.cellA1('D$i').value],
      ['Oslo', 'Österreich', 'Zypern'],
    );
  });

  test('a table in a text is sorted in the same order', () {
    WmlTableRow row(String text) => WmlTableRow(
      cells: [
        WmlTableCell(
          blocks: [
            WmlParagraph(inlines: [WmlRun(text: text)]),
          ],
        ),
      ],
    );
    final rows = ['ὥρα', 'βίος', 'ἀρχή', ''].map(row).toList();
    expect(
      WordTable.sortedRowGroups(
        WmlTable(grid: [96], rows: rows),
        [(column: 0, kind: WordTableSortKind.text, descending: false)],
        headerRows: 0,
        locale: 'el',
        caseSensitive: false,
      )!.expand((group) => group),
      [rows[2], rows[1], rows[0], rows[3]],
    );
  });
}
