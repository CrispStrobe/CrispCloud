import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

SheetEditorController _controller([Map<String, Object?> cells = const {}]) {
  final book = SmlWorkbook();
  for (final MapEntry(:key, :value) in cells.entries) {
    final cell = book.firstSheet.cellA1(key);
    value is String && value.startsWith('=')
        ? cell.formula = value
        : cell.value = value;
  }
  FormulaEvaluator.recalculate(book);
  final controller = SheetEditorController(workbook: book);
  addTearDown(controller.dispose);
  return controller;
}

void _select(SheetEditorController controller, String range) {
  final area = SmlRange.parse(range);
  controller.selection
    ..selectCell(area.start)
    ..extendTo(area.end);
}

SmlDataValidation _list(String items) => SmlDataValidation(
  range: SmlRange.parse('A1'),
  kind: SmlValidationKind.list,
  formula1: items,
);

void main() {
  // Each of these changed the sheet, but Studio did not notice: closing the
  // file did not ask to save it, and nothing could be undone.
  final commands =
      <
        String,
        (void Function(SheetEditorController), Object? Function(SmlWorksheet))
      >{
        'validation': (
          (c) => c.addValidation(_list('a,b')),
          (s) => s.validations.length,
        ),
        'rule for the selection': (
          (c) => c.setValidation(_list('a,b')),
          (s) => s.validations.length,
        ),
        'conditional format': (
          (c) => c.addConditionalFormat(
            SmlConditionalRule(
              range: SmlRange.parse('A1:A3'),
              kind: SmlConditionalKind.greaterThan,
              formula: '1',
              fillRgb: 'FF0000',
            ),
          ),
          (s) => '${s.conditionalFormats.length} ${s.cellA1('A3').fillRgb}',
        ),
        'comment': ((c) => c.setCellComment('Note'), (s) => s.comments.length),
        'protection': (
          (c) => c.protectSheet(),
          (s) => s.protection?.enabled ?? false,
        ),
        'lock': ((c) => c.setCellLocked(false), (s) => s.cellA1('A1').locked),
        'series': (
          (c) => c.fillSeries(range: SmlRange.parse('A1:A4')),
          (s) => s.cellOrNull(SmlCellRef.parse('A4'))?.value,
        ),
        'table': ((c) => c.addTable(), (s) => s.tables.length),
        'sparkline': ((c) => c.addSparkline(), (s) => s.sparklines.length),
        'print area': ((c) => c.setPrintArea(null), (s) => s.printArea?.end.a1),
        'goal': (
          (c) => c.goalSeek(
            target: SmlCellRef.parse('B1'),
            changing: SmlCellRef.parse('A1'),
            goal: 10,
          ),
          (s) => s.cellA1('A1').value,
        ),
        'csv': ((c) => c.importCsv('x,y\n1,2'), (s) => s.cellA1('A1').value),
        'rows': (
          (c) => c.importRows([
            ['x', 'y'],
          ]),
          (s) => s.cellA1('A1').value,
        ),
        'pivot': (
          (c) => c.insertPivot(
            source: SmlRange.parse('A1:B3'),
            rowField: 0,
            dataField: 1,
            origin: SmlCellRef.parse('D1'),
          ),
          (s) => '${s.pivots.length} ${s.cellA1('D1').value}',
        ),
      };
  for (final MapEntry(key: name, value: (run, read)) in commands.entries) {
    test('$name counts as a change and can be undone', () {
      final c = _controller({'A1': 1, 'A2': 2, 'A3': 9, 'B1': '=A1*5'});
      _select(c, 'A1:A3');
      expect(c.isDirty, isFalse);
      final before = read(c.sheet);
      run(c);
      final after = read(c.sheet);
      expect(after, isNot(before));
      expect(c.isDirty, isTrue);
      c.undo();
      expect(read(c.sheet), before);
      expect(c.canUndo, isFalse);
      c.redo();
      expect(read(c.sheet), after);
    });
  }

  test('a name can be undone too', () {
    final c = _controller({'A1': 4, 'B1': '=Rate*2'});
    c.defineName('Rate', range: SmlRange.parse('A1'));
    expect(c.isDirty, isTrue);
    expect(c.workbook.namedRanges.single.name, 'Rate');
    expect(c.sheet.cellA1('B1').value, 8);
    c.undo();
    expect(c.workbook.namedRanges, isEmpty);
  });

  test('a password is asked for, and undo is no way around it', () {
    final c = _controller();
    c.protectSheet(password: 'geheim');
    c.protectSheet(enabled: false);
    expect(c.sheet.protection!.enabled, isTrue);
    expect(c.lastValidationError, 'Incorrect password.');
    c.undo();
    expect(c.sheet.protection!.enabled, isTrue);
    c.protectSheet(enabled: false, password: 'geheim');
    expect(c.sheet.protection!.enabled, isFalse);
  });

  test('a protected sheet keeps its locked cells', () {
    final c = _controller({'A1': 1, 'A2': 2, 'A3': 9, 'B1': '=A1*5'});
    c.protectSheet();
    _select(c, 'A1:A3');
    c.fillSeries();
    c.setCellLocked(false);
    c.importCsv('x');
    expect(
      c.goalSeek(
        target: SmlCellRef.parse('B1'),
        changing: SmlCellRef.parse('A1'),
        goal: 10,
      ),
      isFalse,
    );
    c.setValidation(_list('a'));
    expect(c.sheet.cellA1('A1').value, 1);
    expect(c.sheet.cellA1('A3').value, 9);
    expect(c.sheet.cellA1('A1').locked, isTrue);
    expect(c.sheet.validations, isEmpty);
    expect(c.lastValidationError, SheetEditorController.protectedMessage);
  });

  test('rows are read as typed here, but no text turns into a formula', () {
    final c = _controller({'C2': 'old'});
    c.workbook.formulaLocale = 'de';
    expect(
      c.importRows([
        ['Name', 'Betrag', ''],
        ['=1+1', '1.234,5', ''],
        ['00123', '01.02.2026', '12345678901234567890'],
      ]),
      isTrue,
    );
    Object? at(String cell) => c.sheet.cellA1(cell).value;
    expect(at('A2'), '=1+1');
    expect(c.sheet.cellA1('A2').formula, isNull);
    expect(at('B2'), 1234.5);
    expect(at('C2'), isNull);
    expect(at('A3'), '00123');
    expect(at('B3'), 46054);
    expect(at('C3'), '12345678901234567890');
    expect(c.selection.range.end.a1, 'C3');

    c.moveSelectionTo(const SmlCellRef(0, SmlWorksheet.excelRowCount - 1));
    expect(
      c.importRows([
        ['a'],
        ['b'],
      ]),
      isFalse,
    );
  });

  test('limits are read and shown as people write them', () {
    final c = _controller();
    c.workbook.formulaLocale = 'de';
    expect(c.readValidationLimit(SmlValidationKind.decimal, '1,5'), '1.5');
    expect(c.readValidationLimit(SmlValidationKind.whole, '1,5'), isNull);
    expect(c.readValidationLimit(SmlValidationKind.whole, 'viel'), isNull);
    expect(c.readValidationLimit(SmlValidationKind.whole, '=B1+1'), 'B1+1');
    expect(c.readValidationLimit(SmlValidationKind.whole, '=B1+('), isNull);
    expect(
      c.readValidationLimit(SmlValidationKind.date, '01.02.2026'),
      '46054',
    );
    expect(c.validationLimitText(SmlValidationKind.decimal, '1.5'), '1,5');
    expect(c.validationLimitText(SmlValidationKind.decimal, 'B1'), '=B1');
    for (final (type, text) in [
      (SmlValidationKind.date, '01.02.2026'),
      (SmlValidationKind.time, '14:30'),
      (SmlValidationKind.textLength, '10'),
    ]) {
      final limit = c.readValidationLimit(type, text)!;
      expect(
        c.readValidationLimit(type, c.validationLimitText(type, limit)),
        limit,
        reason: '$type $text',
      );
    }
  });
}
