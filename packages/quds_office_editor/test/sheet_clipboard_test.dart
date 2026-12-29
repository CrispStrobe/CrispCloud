import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

SheetEditorController _controller(List<List<Object?>> rows) {
  final book = SmlWorkbook();
  for (final (r, row) in rows.indexed) {
    for (final (c, value) in row.indexed) {
      if (value == null) continue;
      FormulaEvaluator.applyInput(
        book,
        book.firstSheet,
        book.firstSheet.cell(SmlCellRef(c, r)),
        '$value',
      );
    }
  }
  final controller = SheetEditorController(workbook: book);
  addTearDown(controller.dispose);
  return controller;
}

void _select(SheetEditorController c, String from, [String? to]) {
  c.moveSelectionTo(SmlCellRef.parse(from));
  if (to != null) c.moveSelectionTo(SmlCellRef.parse(to), extend: true);
}

String? _formula(SheetEditorController c, String ref) =>
    c.sheet.cellA1(ref).formula?.replaceFirst('=', '');

Object? _value(SheetEditorController c, String ref) =>
    c.sheet.cellOrNull(SmlCellRef.parse(ref))?.value;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final clipboard = OfficeClipboard.instance;
  setUp(() => clipboard.useSystem = false);
  tearDown(() {
    clipboard
      ..useSystem = true
      ..writeLocal(OfficeClipboardPayload.empty());
  });

  test('copied formulas point at the cells beside them', () async {
    final c = _controller([
      [1, 2, '=A1+B1', r'=$A$1*B1'],
      [3, 4],
      [5, 6],
    ]);
    _select(c, 'C1', 'D1');
    await c.copyToClipboard();
    _select(c, 'C2', 'D3');
    await c.pasteFromClipboard();
    expect(_formula(c, 'C2'), 'A2+B2');
    expect(_formula(c, 'C3'), 'A3+B3');
    expect(_formula(c, 'D3'), r'$A$1*B3');
    expect([_value(c, 'C2'), _value(c, 'C3'), _value(c, 'D3')], [7, 11, 6]);
    expect(c.selection.range.end.a1, 'D3');
    c.undo();
    expect(_value(c, 'C2'), isNull);
    expect(c.canUndo, isFalse);
  });

  test('cut formulas keep their references', () async {
    final c = _controller([
      [1, 2, '=A1+B1'],
    ]);
    _select(c, 'C1');
    await c.cutToClipboard();
    expect(_value(c, 'C1'), isNull);
    _select(c, 'E5');
    await c.pasteFromClipboard();
    expect(_formula(c, 'E5'), 'A1+B1');
    expect(_value(c, 'E5'), 3);
  });

  test('formats are copied, or only the values', () async {
    final c = _controller([
      [2, '=A1*2'],
    ]);
    _select(c, 'B1');
    c.setSelectionFillRgb('FF0000');
    c.sheet.cellA1('B1').fontItalic = true;
    await c.copyToClipboard();
    _select(c, 'B2');
    await c.pasteFromClipboard(mode: OfficePasteMode.keepTextOnly);
    expect(_formula(c, 'B2'), isNull);
    expect(_value(c, 'B2'), 4);
    expect(c.sheet.cellA1('B2').type, SmlCellType.number);
    expect(c.sheet.cellA1('B2').fillRgb, isNot('FF0000'));
    _select(c, 'C1');
    await c.pasteFromClipboard();
    expect(_formula(c, 'C1'), 'B1*2');
    expect(c.sheet.cellA1('C1').fillRgb, 'FF0000');
    expect(c.sheet.cellA1('C1').fontItalic, isTrue);
  });

  test('number formats go to another workbook', () async {
    final a = _controller([
      [0.5],
    ]);
    final cell = a.sheet.cellA1('A1');
    cell
      ..styleIndex = (a.workbook.styles ??= SmlStyleSheet()).xfFor(
        numFmtCode: '0.0%',
      )
      ..hasExplicitStyleIndex = true;
    _select(a, 'A1');
    await a.copyToClipboard();
    expect(clipboard.local!.plain, '50.0%');
    final b = _controller([
      ['x'],
    ]);
    _select(b, 'B2');
    await b.pasteFromClipboard();
    expect(_value(b, 'B2'), 0.5);
    expect(b.cellDisplayText(b.sheet.cellA1('B2')), '50.0%');
  });

  test('other programs get and give values as they are shown', () async {
    final c = _controller([
      [1, '=A1+1', 'two\nlines', 'say "שָׁלוֹם"'],
    ]);
    _select(c, 'A1', 'D1');
    await c.copyToClipboard();
    final plain = clipboard.local!.plain;
    expect(plain, '1\t2\t"two\nlines"\t"say ""שָׁלוֹם"""');
    clipboard.writeLocal(OfficeClipboardPayload.fromPlain('$plain\r\n\t7\r\n'));
    _select(c, 'A3');
    await c.pasteFromClipboard();
    expect(_value(c, 'B3'), 2);
    expect(_value(c, 'C3'), 'two\nlines');
    expect(_value(c, 'D3'), 'say "שָׁלוֹם"');
    expect(_value(c, 'B4'), 7);
  });

  test('a table as text is read as it was written', () {
    for (final rows in [
      [
        ['a', '', 'b'],
        ['', '', ''],
        ['"', 'a"b', '""'],
        ['x\ty', '\n', 'z'],
      ],
    ]) {
      expect(
        OfficeClipboardPayload.parseTsv(OfficeClipboardPayload.writeTsv(rows)),
        rows,
      );
    }
    expect(OfficeClipboardPayload.parseTsv('"Hi" they said\t5"\n"open'), [
      ['"Hi" they said', '5"'],
      ['"open'],
    ]);
    expect(OfficeClipboardPayload.parseTsv('a\r\nb\r\n\r\n'), [
      ['a'],
      ['b'],
    ]);
    expect(OfficeClipboardPayload.parseTsv(''), isEmpty);
  });

  test('pasting passes over rows that the filter hides', () async {
    final c = _controller([
      ['x'],
      ['a', 0],
      ['b', 0],
      ['a', 0],
    ]);
    _select(c, 'A1', 'A4');
    c
      ..filterSelection()
      ..hideFilterValues(0, {'b'});
    clipboard.writeLocal(OfficeClipboardPayload.fromPlain('1\n2'));
    _select(c, 'B2');
    await c.pasteFromClipboard();
    expect([_value(c, 'B2'), _value(c, 'B3'), _value(c, 'B4')], [1, 0, 2]);
  });

  test('a protected or checked cell is left and reported', () async {
    final c = _controller([
      ['x'],
    ]);
    c.sheet.validations.add(
      SmlDataValidation(
        range: SmlRange.parse('A2:A2'),
        kind: SmlValidationKind.list,
        formula1: '"red,green"',
      ),
    );
    clipboard.writeLocal(OfficeClipboardPayload.fromPlain('blue\nblue'));
    _select(c, 'A2');
    await c.pasteFromClipboard();
    expect([_value(c, 'A2'), _value(c, 'A3')], [null, 'blue']);
    expect(c.lastValidationError, isNotNull);
  });

  test('fills down and right', () {
    final c = _controller([
      [1, '=A1*10'],
      [2],
      [3],
    ]);
    _select(c, 'B1', 'B3');
    c.fillSelection();
    expect([_value(c, 'B2'), _value(c, 'B3')], [20, 30]);
    _select(c, 'C2');
    c.fillSelection(right: true);
    expect(_formula(c, 'C2'), 'B2*10');
    _select(c, 'C3', 'F3');
    c.fillSelection();
    expect(_formula(c, 'C3'), 'B3*10');
    _select(c, 'A1');
    c.fillSelection();
    c.fillSelection(right: true);
    expect(_value(c, 'A1'), 1);
    c
      ..undo()
      ..undo()
      ..undo();
    expect(_value(c, 'B2'), isNull);
    expect(c.canUndo, isFalse);
  });

  test('one cell fills a whole column as far as the sheet is used', () async {
    final c = _controller([
      ['x', 1],
      [null, 2],
      [null, 3],
    ]);
    _select(c, 'A1');
    await c.copyToClipboard();
    c.moveSelectionTo(const SmlCellRef(2, 0));
    c.moveSelectionTo(
      const SmlCellRef(2, SmlWorksheet.excelRowCount - 1),
      extend: true,
    );
    await c.pasteFromClipboard();
    expect(
      [
        for (final r in ['C1', 'C3', 'C4']) _value(c, r),
      ],
      ['x', 'x', null],
    );
  });

  test('German numbers and dates are typed and edited as they are shown', () {
    final c = SheetEditorController(
      workbook: SmlWorkbook(),
      formulaLocale: 'de_DE',
    );
    addTearDown(c.dispose);
    void type(String text) {
      c.beginCellEdit(initial: text, replace: true);
      c.commitCellEdit();
    }

    type('1,5');
    expect(_value(c, 'A1'), 1.5);
    expect(c.formulaBarText, '1,5');
    type('2,5');
    expect(c.formulaBarText, '2,5');
    c.undo();
    expect(c.formulaBarText, '1,5');
    _select(c, 'A2');
    type('28.12.2026');
    expect(c.formulaBarText, '28.12.2026');
    expect(c.cellDisplayText(c.sheet.cellA1('A2')), '28.12.26');
    c.undo();
    expect(_value(c, 'A2'), isNull);
    expect(c.sheet.cellA1('A2').styleIndex, 0);
    c.redo();
    expect(c.formulaBarText, '28.12.2026');
  });

  test('rules for cells know the numbers of the region', () {
    final c = SheetEditorController(
      workbook: SmlWorkbook(),
      formulaLocale: 'de_DE',
    );
    addTearDown(c.dispose);
    c.sheet.validations.add(
      SmlDataValidation(
        range: SmlRange.parse('A1:A1'),
        kind: SmlValidationKind.decimal,
        formula1: '1',
        formula2: '2',
      ),
    );
    c
      ..beginCellEdit(initial: '1,5', replace: true)
      ..commitCellEdit();
    expect(_value(c, 'A1'), 1.5);
    c
      ..beginCellEdit(initial: '2,5', replace: true)
      ..commitCellEdit();
    expect(_value(c, 'A1'), 1.5);
    expect(c.lastValidationError, isNotNull);
  });

  test('the system clipboard gets text', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    String? text;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        text = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    clipboard.useSystem = true;
    final c = _controller([
      ['=1+2', 'a'],
    ]);
    _select(c, 'A1', 'B1');
    await c.copyToClipboard();
    expect(text, '3\ta');
  });
}
