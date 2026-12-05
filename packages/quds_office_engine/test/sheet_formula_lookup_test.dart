import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  late SmlWorkbook workbook;
  late SmlWorksheet data;
  late SmlWorksheet output;

  setUp(() {
    data = SmlWorksheet(name: 'Data', sheetId: 1);
    output = SmlWorksheet(name: 'Results', sheetId: 2);
    workbook = SmlWorkbook(
      sheets: [data, output],
      namedRanges: [
        SmlNamedRange(
          name: 'NamedTable',
          sheetName: data.name,
          range: SmlRange.parse('A1:C1048576'),
        ),
      ],
    );
    final rows = <List<Object?>>[
      [10, 'ten', 'A', 40, 'forty'],
      [20, 'first', 'B', 20, 'second'],
      [20, 'second', 'B', 20, 'first'],
      [40, 'forty', 'D', 10, 'ten'],
      ['Alpha', 'one', 'x'],
      ['aB*', 'literal', 'y'],
      ['Abc', 'three', 'z'],
      [null, 'blank'],
      [0, 'zero'],
      ['0', 'text zero'],
      [true, 'true'],
      ['', 'empty text'],
    ];
    for (final (row, values) in rows.indexed) {
      for (final (col, value) in values.indexed) {
        if (value != null) data.cell(SmlCellRef(col, row)).value = value;
      }
    }
    data.cellA1('A13')
      ..value = '#DIV/0!'
      ..type = SmlCellType.error;
    data.cellA1('B13').value = 'error';
  });

  Object? evaluate(String formula) => evaluateFormula(
    formula,
    FormulaContext(
      workbook: workbook,
      sheet: output,
      origin: const SmlCellRef(0, 0),
      budget: FormulaBudget(maxRangeCells: 80),
    ),
  );

  test('legacy lookups distinguish exact and sorted approximate modes', () {
    final cases = <String, Object>{
      'VLOOKUP(25,Data!A1:C4,2)': 'second',
      'VLOOKUP(20,Data!A1:C4,2,TRUE)': 'second',
      'VLOOKUP(20,Data!A1:C4,2,FALSE)': 'first',
      'VLOOKUP("ALPHA",Data!A5:C7,2,FALSE)': 'one',
      'VLOOKUP("ab~*",Data!A5:C7,2,FALSE)': 'literal',
      'VLOOKUP("a?c",Data!A5:C7,2,FALSE)': 'three',
      'VLOOKUP(1,Data!A1:C4,2)': '#N/A',
      'VLOOKUP(20,Data!A1:C4,4,FALSE)': '#REF!',
      'VLOOKUP(20,Data!A1:C4,0,FALSE)': '#VALUE!',
      'VLOOKUP(0,Data!A8:B11,2,FALSE)': 'zero',
      'VLOOKUP("0",Data!A8:B11,2,FALSE)': 'text zero',
      'VLOOKUP(Data!A8,Data!A8:B11,2,FALSE)': 'zero',
      'MATCH(20,Data!A1:A4,0)': 2,
      'MATCH(20,Data!A1:A4)': 3,
      'MATCH(19,Data!D1:D4,-1)': 3,
      'MATCH(20,Data!D1:D4,-1)': 2,
      'MATCH("ab~*",Data!A5:A7,0)': 2,
      'MATCH("",Data!A8:A13,0)': 5,
      'MATCH(0,Data!A5:B10,0)': '#N/A',
      'MATCH(40,Data!A12:A13,0)': '#N/A',
      'MATCH(#DIV/0!,Data!A12:A13,0)': '#DIV/0!',
      'HLOOKUP("LIT*",Data!B5:B7,3,FALSE)': '#N/A',
      'HLOOKUP("ten",Data!A1:C1,1,FALSE)': 'ten',
      'LOOKUP(25,Data!A1:A4,Data!B1:B4)': 'second',
    };
    for (final MapEntry(:key, :value) in cases.entries) {
      expect(evaluate(key), value, reason: key);
    }
  });

  test('INDEX selects rows and columns and passes subarrays to aggregates', () {
    final cases = <String, Object>{
      'INDEX(Data!A1:C4,2,3)': 'B',
      'INDEX(Data!A1:C1,2)': 'ten',
      'INDEX(Data!A1:C4,2)': '#REF!',
      'INDEX(Data!A1:C4,6,1)': '#REF!',
      'INDEX(Data!A8:A11,1)': 0,
      'SUM(INDEX(Data!A1:A4,0))': 90,
      'SUM(INDEX(Data!A1:D4,2,0))': 40,
      'SUM(INDEX(Data!A1:D4,0,4))': 90,
      'INDEX(Data!A1:C4,2,3,2)': '#REF!',
    };
    for (final MapEntry(:key, :value) in cases.entries) {
      expect(evaluate(key), value, reason: key);
    }
  });

  test('modern lookups select match and search modes with lazy fallback', () {
    final cases = <String, Object>{
      'XLOOKUP(20,Data!A1:A4,Data!B1:B4)': 'first',
      'XLOOKUP(20,Data!A1:A4,Data!B1:B4,"missing",0,-1)': 'second',
      'XLOOKUP(20,Data!A1:A4,Data!B1:B4,"missing",0,2)': 'first',
      'XLOOKUP(20,Data!D1:D4,Data!E1:E4,"missing",0,-2)': 'first',
      'XLOOKUP(21,Data!A1:A4,Data!B1:B4,"missing",-1)': 'first',
      'XLOOKUP(19,Data!A1:A4,Data!B1:B4,"missing",1)': 'first',
      'XLOOKUP(25,Data!A1:A4,Data!B1:B4,"missing",-1,2)': 'second',
      'XLOOKUP(25,Data!D1:D4,Data!E1:E4,"missing",-1,-2)': 'second',
      'XLOOKUP(25,Data!A1:A4,Data!B1:B4,1/0,1)': 'forty',
      'XLOOKUP(25,Data!A1:A4,Data!B1:B4,"missing")': 'missing',
      'XLOOKUP("ab~*",Data!A5:A7,Data!B5:B7,"missing",2)': 'literal',
      'XLOOKUP(0,Data!A8:A13,Data!B8:B13,"missing")': 'zero',
      'XLOOKUP("",Data!A8:A13,Data!B8:B13,"missing")': 'empty text',
      'XLOOKUP(,Data!A8:A13,Data!B8:B13,"missing")': 'blank',
      'XLOOKUP(Data!A8,Data!A8:A13,Data!B8:B13,"missing")': 'blank',
      'XLOOKUP(20,Data!A1:A4,Data!D1:D3,"missing")': '#VALUE!',
      'XLOOKUP(20,Data!A1:A4,Data!B1:B4,,0,-1)': 'second',
      'SUM(XLOOKUP(20,Data!A1:A4,Data!A1:E4))': 40,
      'XMATCH(20,Data!A1:A4,0,-1)': 3,
      'XMATCH(19,Data!A1:A4,1)': 2,
      'XMATCH("ab~*",Data!A5:A7,2)': 2,
    };
    for (final MapEntry(:key, :value) in cases.entries) {
      expect(evaluate(key), value, reason: key);
    }
  });

  test('early whole-column matches run under a small allocation budget', () {
    expect(evaluate('XLOOKUP(20,Data!A:A,Data!B:B)'), 'first');
    expect(evaluate('VLOOKUP(10,Data!A:C,2,FALSE)'), 'ten');
    expect(evaluate('INDEX(Data!A:C,2,3)'), 'B');
    final fromName = output.cellA1('A1')
      ..formula = 'VLOOKUP(10,NamedTable,2,FALSE)';
    final fromRectangle = output.cellA1('A2')
      ..formula = 'INDEX(Data!A1:C1048576,2,3)';
    FormulaDepGraph(
      workbook,
    ).recalculate(budget: FormulaBudget(maxRangeCells: 80));
    expect(fromName.value, 'ten');
    expect(fromRectangle.value, 'B');
    expect(data.cellOrNull(SmlCellRef.parse('B1048576')), isNull);
  });

  test('sparse lookup reaches stored keys beyond the dense search prefix', () {
    data
      ..cellA1('A500000').value = 'far key'
      ..cellA1('B500000').value = 37
      ..cellA1('XFD20').value = 'last column'
      ..cellA1('XFD21').value = 71;
    final cases = <String, Object>{
      'XLOOKUP("far key",Data!A:A,Data!B:B)': 37,
      'XLOOKUP("far key",Data!A:A,Data!B:B,,0,-1)': 37,
      'HLOOKUP("last column",Data!20:21,2,FALSE)': 71,
      'MATCH("absent",Data!A:A,0)': '#N/A',
    };
    for (final MapEntry(:key, :value) in cases.entries) {
      final result = evaluateFormula(
        key,
        FormulaContext(
          workbook: workbook,
          sheet: output,
          origin: const SmlCellRef(0, 0),
          budget: FormulaBudget(maxRangeCells: 300),
        ),
      );
      expect(result, value, reason: key);
    }
    expect(data.cellOrNull(SmlCellRef.parse('B1048576')), isNull);
  });

  test('AVERAGEIFS keeps only matching numeric operands', () {
    final cases = <String, Object>{
      'AVERAGEIFS(Data!A1:A4,Data!A1:A4,">10",Data!C1:C4,"B")': 20,
      'AVERAGEIFS(Data!A:A,Data!A:A,"<>0",Data!B:B,"<>error")': 22.5,
      'AVERAGEIFS(Data!A1:A11,Data!B1:B11,"true")': '#DIV/0!',
      'AVERAGEIFS(Data!A1:A11,Data!B1:B11,"text zero")': '#DIV/0!',
      'AVERAGEIFS(Data!A1:A11,Data!B1:B11,"blank")': '#DIV/0!',
      'AVERAGEIFS(Data!A1:A11,Data!B1:B11,"zero")': 0,
      'AVERAGEIFS(Data!A1:A11,Data!B1:B10,"first")': '#VALUE!',
      'AVERAGEIFS(Data!A1:A11,Data!B1:B11,"never")': '#DIV/0!',
      'AVERAGEIFS(Data!A:A,Data!B:B,"*")': '#DIV/0!',
      'AVERAGEIFS(Data!A1:A13,Data!B1:B13,"error")': '#DIV/0!',
      'AVERAGEIFS(Data!A:A,Data!B:B,"<>error")': 18,
    };
    for (final MapEntry(:key, :value) in cases.entries) {
      expect(evaluate(key), value, reason: key);
    }
  });
}
