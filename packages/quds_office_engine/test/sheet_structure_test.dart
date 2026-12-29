import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  late SmlWorkbook book;
  late SmlWorksheet sheet;
  late SmlWorksheet other;

  void put(String cell, String text, [SmlWorksheet? on]) {
    final target = on ?? sheet;
    FormulaEvaluator.applyInput(
      book,
      target,
      target.cell(SmlCellRef.parse(cell)),
      text,
    );
  }

  String? formula(String cell, [SmlWorksheet? on]) =>
      (on ?? sheet).cellOrNull(SmlCellRef.parse(cell))?.formula;
  Object? value(String cell, [SmlWorksheet? on]) =>
      (on ?? sheet).cellOrNull(SmlCellRef.parse(cell))?.value;
  String a1(SmlRange? range) =>
      range == null ? '' : '${range.start.a1}:${range.end.a1}';

  SmlStructureEdit edit({
    bool rows = true,
    required int at,
    int count = 1,
    bool delete = false,
  }) => SmlStructureEdit(
    book,
    sheet,
    rows: rows,
    at: at,
    count: count,
    delete: delete,
  )..apply();

  /// What a user can see of the workbook, to compare it after undo.
  String state() => [
    for (final tab in book.sheets) ...[
      for (final cell in tab.allCells)
        if (cell.hasContent || cell.styleIndex != 0)
          '${tab.name} ${cell.ref.a1} ${cell.formula} ${cell.value} '
              '${cell.fontBold} ${cell.hyperlink}',
      tab.validationState(),
      tab.conditionalFormatState(),
      tab.hiddenRows.toList()..sort(),
      tab.rowOutlineLevels,
      tab.columnWidths,
      tab.rowHeights,
      a1(tab.autoFilter?.range),
      tab.autoFilter?.hiddenValues,
      a1(tab.printArea),
      [for (final table in tab.tables) a1(table.range)],
      [for (final merge in tab.merges) '${merge.origin.a1}-${merge.r1}'],
      [for (final comment in tab.comments) comment.ref.a1],
      [
        for (final drawing in tab.drawings)
          '${drawing.row} ${drawing.col} ${drawing.sourceFromA1}',
      ],
    ],
    book.definedNameState(),
  ].join('\n');

  setUp(() {
    sheet = SmlWorksheet(name: 'Data', sheetId: 1);
    other = SmlWorksheet(name: 'My sums', sheetId: 2);
    book = SmlWorkbook(sheets: [sheet, other]);
    for (var row = 1; row <= 4; row++) {
      put('A$row', '$row');
    }
    put('A5', '=SUM(A1:A4)');
    put('B1', r'=A3*$A$4');
    put('C1', '=B1&"A3"');
    put('A1', '=Data!A5+A1', other);
    put('B1', '=SUM(Data!2:3)', other);
    FormulaEvaluator.recalculate(book);
  });

  test('formulas in every sheet follow inserted rows', () {
    final before = state();
    final step = edit(at: 2, count: 2);
    FormulaEvaluator.recalculate(book);
    expect(formula('A7'), contains('SUM(A1:A6)'));
    expect(value('A7'), 10);
    expect(formula('B1'), contains(r'A5*$A$6'));
    expect(value('B1'), 12);
    expect(formula('C1'), contains('"A3"'));
    expect(formula('A1', other), contains('Data!A7+A1'));
    expect(formula('B1', other), contains('Data!2:5'));

    step.undo();
    FormulaEvaluator.recalculate(book);
    expect(state(), before);
    step.apply();
    FormulaEvaluator.recalculate(book);
    expect(value('A7'), 10);
  });

  test('deleted cells become errors, and ranges get smaller', () {
    final before = state();
    final step = edit(at: 2, delete: true);
    FormulaEvaluator.recalculate(book);
    expect(formula('A4'), contains('SUM(A1:A3)'));
    expect(value('A4'), 7);
    expect(formula('B1'), contains(r'#REF!*$A$3'));
    step.undo();
    FormulaEvaluator.recalculate(book);
    expect(state(), before);
  });

  test('columns move references across, not down', () {
    final step = edit(rows: false, at: 0);
    expect(formula('B5'), contains('SUM(B1:B4)'));
    expect(formula('C1'), contains(r'B3*$B$4'));
    expect(formula('A1', other), contains('Data!B5+A1'));
    expect(formula('B1', other), contains('Data!2:3'));
    step.undo();
    expect(formula('A5'), contains('SUM(A1:A4)'));
  });

  test('rules, names, filters, comments and pictures move along', () {
    sheet
      ..hiddenRows.add(3)
      ..rowOutlineLevels.addAll({1: 1, 2: 1})
      ..printArea = SmlRange.parse('A1:C5')
      ..autoFilter = SmlAutoFilter(
        range: SmlRange.parse('A1:B4'),
        hiddenValues: {
          0: {'2'},
        },
      )
      ..comments.add(SmlComment(ref: SmlCellRef.parse('A4'), text: 'x'))
      ..validations.add(
        SmlDataValidation(
          range: SmlRange.parse('B2:B4'),
          kind: SmlValidationKind.list,
          formula1: 'A1,A2,A3',
        ),
      )
      ..conditionalFormats.add(
        SmlConditionalRule(
          range: SmlRange.parse('A3:A4'),
          kind: SmlConditionalKind.expression,
          formula: r'A3>$B$1+$A$4',
        ),
      );
    other.validations.add(
      SmlDataValidation(
        range: SmlRange.parse('B2:B4'),
        kind: SmlValidationKind.list,
        formula1: r'Data!$A$1:$A$4',
      ),
    );
    book.namedRanges.add(
      SmlNamedRange(
        name: 'Values',
        sheetName: 'data',
        range: SmlRange.parse('A1:A4'),
      ),
    );
    final before = state();
    final step = edit(at: 2);
    expect(sheet.hiddenRows, {4});
    expect(sheet.rowOutlineLevels, {1: 1, 2: 1, 3: 1});
    expect(a1(sheet.printArea), 'A1:C6');
    expect(a1(sheet.autoFilter!.range), 'A1:B5');
    expect(sheet.autoFilter!.isRowHidden(sheet, 1), isTrue);
    expect(sheet.comments.single.ref.a1, 'A5');
    expect(a1(sheet.validations.single.range), 'B2:B5');
    expect(sheet.validations.single.listItems, ['A1', 'A2', 'A3']);
    expect(a1(sheet.conditionalFormats.single.range), 'A4:A5');
    expect(sheet.conditionalFormats.single.formula, r'A4>$B$1+$A$5');
    expect(other.validations.single.formula1, r'Data!$A$1:$A$5');
    expect(a1(book.namedRanges.single.range), 'A1:A5');
    step.undo();
    expect(state(), before);

    // The filter keeps its column if one is inserted before it.
    edit(rows: false, at: 0);
    expect(a1(sheet.autoFilter!.range), 'B1:C4');
    expect(sheet.autoFilter!.hiddenValues.keys, [0]);
    edit(rows: false, at: 1, delete: true);
    expect(a1(sheet.autoFilter!.range), 'B1:B4');
    expect(sheet.autoFilter!.hiddenValues, isEmpty);
  });

  test('new rows look like their neighbours, but not like the header', () {
    sheet.cell(SmlCellRef.parse('A1')).fontBold = true;
    sheet.cell(SmlCellRef.parse('A2')).fillRgb = 'FFFF00';
    sheet.cell(SmlCellRef.parse('A3'))
      ..fillRgb = '00FF00'
      ..hyperlink = 'https://example.org';
    edit(at: 1);
    expect(sheet.cell(SmlCellRef.parse('A2')).fontBold, isFalse);
    expect(sheet.cell(SmlCellRef.parse('A2')).fillRgb, 'FFFF00');
    edit(at: 4);
    expect(sheet.cell(SmlCellRef.parse('A5')).fillRgb, '00FF00');
    expect(sheet.cell(SmlCellRef.parse('A5')).hyperlink, isNull);
  });

  test('tables keep their header and get names for new columns', () {
    put('D1', 'Name');
    put('E1', 'Column1');
    put('D2', 'x');
    sheet.tables.add(SmlTable(name: 'T', range: SmlRange.parse('D1:E2')));
    expect(
      () => edit(at: 0, delete: true),
      throwsA(
        isA<SmlStructureError>().having(
          (error) => error.problem,
          'problem',
          SmlStructureProblem.table,
        ),
      ),
    );
    expect(value('D1'), 'Name');
    final step = edit(rows: false, at: 4);
    expect(value('E1'), 'Column2');
    expect(a1(sheet.tables.single.range), 'D1:F2');
    step.undo();
    expect(a1(sheet.tables.single.range), 'D1:E2');
    edit(rows: false, at: 3, count: 2, delete: true);
    expect(sheet.tables, isEmpty);
  });

  test('cells do not fall off the end of the sheet', () {
    put('A1048576', 'last');
    expect(() => edit(at: 0), throwsA(isA<SmlStructureError>()));
    expect(value('A1'), 1);
  });

  test('results that spill move with their formula', () {
    put('E2', '=SEQUENCE(3)');
    FormulaEvaluator.recalculate(book);
    expect(value('E4'), 3);
    final step = edit(at: 0);
    FormulaEvaluator.recalculate(book);
    expect([value('E2'), value('E3'), value('E5')], [null, 1, 3]);
    step.undo();
    FormulaEvaluator.recalculate(book);
    expect([value('E2'), value('E4'), value('E5')], [1, 3, null]);
    edit(at: 1, delete: true);
    FormulaEvaluator.recalculate(book);
    expect([value('E2'), value('E3')], [null, null]);
  });
}
