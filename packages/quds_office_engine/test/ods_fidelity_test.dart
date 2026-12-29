import 'dart:convert';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

SmlWorkbook _again(SmlWorkbook book) =>
    OdsSheetReader.readBytes(OdsSheetWriter.writeBytes(book));

String _part(SmlWorkbook book, String name) => utf8.decode(
  ZipReader.fromBytes(OdsSheetWriter.writeBytes(book)).read(name),
);

SmlWorkbook _book() => SmlWorkbook(styles: SmlStyleSheet());

void main() {
  test('cells keep their borders, fonts and alignment', () {
    final book = _book();
    final sheet = book.firstSheet;
    final styles = book.styles!;
    sheet.cellA1('A1')
      ..value = 'שלום'
      ..fontFamily = 'David CLM'
      ..fontBold = true
      ..fontItalic = true
      ..fontSize = 14
      ..styleIndex = styles.xfWithDecorations(
        0,
        borders: {
          'left': (style: 'thin', color: '000000'),
          'right': (style: 'medium', color: '112233'),
          'top': (style: 'double', color: 'FF0000'),
          'bottom': (style: 'dashed', color: '00FF00'),
        },
        vertical: SmlVAlign.center,
        underline: 'double',
        strike: true,
        rotation: -30,
        indent: 2,
      )
      ..hasExplicitStyleIndex = true;
    // Without content, the frame of a cell is still there.
    sheet.cellA1('B2')
      ..styleIndex = styles.xfWithDecorations(
        0,
        borders: {'bottom': (style: 'thick', color: '000000')},
      )
      ..hasExplicitStyleIndex = true;

    // Arabic and Hebrew take these, and not the ones for Latin letters.
    final xml = _part(book, 'content.xml');
    expect(xml, contains('style:font-family-complex="David CLM"'));
    expect(xml, contains('style:font-weight-complex="bold"'));
    expect(xml, contains('style:font-size-complex="14pt"'));

    final read = _again(book);
    final cell = read.firstSheet.cellA1('A1');
    final look = read.styles!;
    expect(cell.fontItalic, isTrue);
    expect(cell.fontFamily, 'David CLM');
    expect(look.borderLinesAt(cell.styleIndex), {
      'left': (style: 'thin', color: '000000'),
      'right': (style: 'medium', color: '112233'),
      'top': (style: 'double', color: 'FF0000'),
      'bottom': (style: 'dashed', color: '00FF00'),
    });
    expect(look.verticalAlignAt(cell.styleIndex), SmlVAlign.center);
    expect(look.underlineAt(cell.styleIndex), 'double');
    expect(look.strikeAt(cell.styleIndex), isTrue);
    expect(look.textRotationAt(cell.styleIndex), -30);
    expect(look.indentationAt(cell.styleIndex), 2);
    final empty = read.firstSheet.cellA1('B2');
    expect(look.borderLinesAt(empty.styleIndex)['bottom']!.style, 'thick');
  });

  test('numbers are shown as before', () {
    final book = _book();
    const formats = {
      '0.00': 1234.5,
      '#,##0;[Red]-#,##0': -1234.5,
      r'#,##0.00\ "€"': 1234.5,
      'yyyy-mm-dd': 45678.5,
      'dd.mm.yyyy hh:mm': 45678.5,
      '[h]:mm': 1.5,
      'h:mm AM/PM': 0.75,
      '0.0%': 0.123,
      '0.00E+00': 12345,
      '# ?/?': 2.5,
      '0.0,"k"': 12345,
      '[>=1000]0.0,"k";0': 12,
      'dddd, d. mmmm yyyy': 45678,
      '00000': 42,
    };
    for (final (row, entry) in formats.entries.indexed) {
      book.firstSheet.cell(SmlCellRef(0, row))
        ..value = entry.value
        ..styleIndex = book.styles!.xfFor(numFmtCode: entry.key)
        ..hasExplicitStyleIndex = true;
    }
    final read = _again(book);
    for (final (row, entry) in formats.entries.indexed) {
      final before = book.firstSheet.cell(SmlCellRef(0, row));
      final after = read.firstSheet.cell(SmlCellRef(0, row));
      expect(
        read.styles!.format(after.value, after.styleIndex),
        book.styles!.format(before.value, before.styleIndex),
        reason: entry.key,
      );
    }
  });

  test('formulas are written as OpenFormula and come back', () {
    const formulas = {
      'LOG10(100)': 'of:=LOG10(100)',
      'SUM({1,2;3,4})': 'of:=SUM({1;2|3;4})',
      'SUM(A:A)': 'of:=SUM([.A:.A])',
      r'SUM($2:$3)': r'of:=SUM([.$2:.$3])',
      'IF(A2>1,"a,b;{1,2}",TRUE)':
          'of:=IF([.A2]&gt;1;&quot;a,b;{1,2}&quot;;TRUE())',
      "'It''s'!B2+Übersicht!C3":
          "of:=[\$&apos;It&apos;&apos;s&apos;.B2]+[\$&apos;Übersicht&apos;.C3]",
      'STDEV.S(A2:A4)': 'of:=COM.MICROSOFT.STDEV.S([.A2:.A4])',
      'CHIDIST(1,2)': 'of:=LEGACY.CHIDIST(1;2)',
      'IFERROR(#N/A,1.5E+3)': 'of:=IFERROR(#N/A;1.5E+3)',
      'SUM(A2:A3,sales)': 'of:=SUM([.A2:.A3];sales)',
    };
    final book = _book();
    book.sheets
      ..add(SmlWorksheet(name: "It's", sheetId: 2))
      ..add(SmlWorksheet(name: 'Übersicht', sheetId: 3));
    for (final (row, formula) in formulas.keys.indexed) {
      book.firstSheet.cell(SmlCellRef(3, row)).formula = formula;
    }
    final xml = _part(book, 'content.xml');
    final read = _again(book).firstSheet;
    for (final (row, entry) in formulas.entries.indexed) {
      expect(
        xml.replaceAll("'", '&apos;'),
        contains('table:formula="${entry.value}"'),
      );
      expect(
        read.cell(SmlCellRef(3, row)).formula,
        entry.key.replaceFirst('Übersicht!', "'Übersicht'!"),
      );
    }
  });

  test('formulas that fill several cells still do', () {
    final book = _book();
    final sheet = book.firstSheet;
    for (var row = 0; row < 3; row++) {
      sheet.cell(SmlCellRef(0, row)).value = row + 1;
    }
    sheet.cellA1('C1').formula = 'A1:A3*2';
    FormulaEvaluator.recalculate(book);
    expect(sheet.cellA1('C3').value, 6);
    expect(
      _part(book, 'content.xml'),
      contains(
        'table:number-matrix-columns-spanned="1" '
        'table:number-matrix-rows-spanned="3"',
      ),
    );
    final read = _again(book);
    final again = read.firstSheet;
    expect(again.cellA1('C1').formula, 'A1:A3*2');
    again.cellA1('A3').value = 10;
    FormulaEvaluator.recalculate(read);
    expect(again.cellA1('C3').value, 20);
    // One without this mark takes the value beside it, as in LibreOffice.
    expect(
      OdsSheetReader.readBytes(
        OdsSheetWriter.writeBytes(
          _book()..firstSheet.cellA1('C1').formula = 'A1:A3*2',
        ),
      ).firstSheet.cellA1('C1').arrayMode?.scalar,
      isTrue,
    );
  });

  test('a filter keeps its values, and the rows stay hidden', () {
    final book = _book();
    final sheet = book.firstSheet;
    const kinds = ['Kind', 'x', 'y', '', 'z', 'x'];
    for (final (row, kind) in kinds.indexed) {
      if (kind.isNotEmpty) sheet.cell(SmlCellRef(0, row)).value = kind;
      sheet.cell(SmlCellRef(1, row)).value = row == 0 ? 'Count' : row / 2;
    }
    sheet.autoFilter = SmlAutoFilter(
      range: SmlRange.parse('A1:B6'),
      hiddenValues: {
        0: {'y', ''},
        1: {'2.5'},
      },
    );
    sheet.hiddenRows.add(8);
    final xml = _part(book, 'content.xml');
    expect('table:visibility="filter"'.allMatches(xml), hasLength(3));
    final read = _again(book).firstSheet;
    expect(read.autoFilter!.hiddenValues[0], {'y', ''});
    expect(read.autoFilter!.hiddenValues[1], {'2.5'});
    expect(read.hiddenRows, {8});

    // LibreOffice drops a filter with choices within those of a column, so
    // blank cells are one of the values.
    expect(xml, isNot(contains('filter-or')));

    sheet.autoFilter = SmlAutoFilter(
      range: SmlRange.parse('A1:B6'),
      hiddenValues: {
        0: {'y'},
      },
    );
    expect(_again(book).firstSheet.autoFilter!.hiddenValues, {
      0: {'y'},
    });
  });

  test('protection, frozen rows, titles, groups and direction', () {
    final book = _book();
    final sheet = book.firstSheet..name = 'My Data';
    book.sheets.add(SmlWorksheet(name: 'Two', sheetId: 2));
    sheet
      ..rightToLeft = true
      ..freezeRows = 1
      ..freezeCols = 2
      ..viewZoomPercent = 150
      ..viewShowGridlines = false
      ..printTitleRows = SmlRange.parse('A1:A2')
      ..printTitleCols = SmlRange.parse('B1:B1')
      ..printArea = SmlRange.parse('A1:C9')
      ..protection = SmlSheetProtection(
        password: 'geheim',
        nativeAttributes: {'insertRows': '0', 'selectLockedCells': '1'},
      );
    sheet.cellA1('A1')
      ..value = 1
      ..locked = false;
    sheet.cellA1('B5').value = 2;
    sheet.columnProperties[3] = {'outlineLevel': '1', 'hidden': '1'};
    final read = _again(book).firstSheet;
    String at(SmlRange? range) => '${range?.start.a1}:${range?.end.a1}';
    expect(read.rightToLeft, isTrue);
    expect((read.freezeRows, read.freezeCols), (1, 2));
    expect((read.viewZoomPercent, read.viewShowGridlines), (150, false));
    expect(at(read.printTitleRows), 'A1:A2');
    expect(at(read.printTitleCols), 'B1:B1');
    expect(at(read.printArea), 'A1:C9');
    expect(read.columnProperties[3], {'outlineLevel': '1', 'hidden': '1'});
    final protection = read.protection!;
    expect(protection.isPassword('geheim'), isTrue);
    expect(protection.isPassword('Geheim'), isFalse);
    expect(protection.allows('insertRows'), isTrue);
    expect(protection.allows('deleteRows'), isFalse);
    expect(protection.nativeAttributes['selectLockedCells'], '1');
    expect(read.cellA1('A1').locked, isFalse);
    expect(read.cellA1('B5').locked, isTrue);
    expect(_again(book).sheets.last.protection, isNull);
  });

  test('columns have the width they had', () {
    final book = _book();
    book.firstSheet
      ..cellA1('A1').value = 1
      ..setColumnWidth(1, 150);
    final read = _again(book).firstSheet;
    expect(read.columnWidth(0), closeTo(64, 1));
    expect(read.columnWidth(1), closeTo(150, 1));
    expect(read.columnWidth(9), closeTo(64, 1));
  });

  test('comments with several lines and links within the file', () {
    final book = _book();
    book.sheets.add(SmlWorksheet(name: 'v1.2', sheetId: 2));
    book.firstSheet
      ..comments.add(
        SmlComment(ref: SmlCellRef.parse('B2'), text: 'a  b\nc', author: 'Me'),
      )
      ..cellA1('A1').value = 'go'
      ..cellA1('A1').hyperlink = "'v1.2'!B3";
    final read = _again(book).firstSheet;
    expect(read.comments.single.text, 'a  b\nc');
    expect(read.cellA1('A1').hyperlink, "'v1.2'!B3");
  });
}
