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
          name: 'NamedFormulaCell',
          sheetName: data.name,
          range: SmlRange.parse('A1'),
        ),
      ],
    );
    data.cellA1('A1').formula = 'UNSUPPORTED_FUNCTION()';
    data.cellA1('A2').value = 7;
    data.cellA1('A3')
      ..formula = '1/0'
      ..type = SmlCellType.error
      ..value = '#DIV/0!';
    data.cellA1('B1').value = '#DIV/0!';
  });

  FormulaContext context({FormulaBudget? budget}) => FormulaContext(
    workbook: workbook,
    sheet: output,
    origin: const SmlCellRef(0, 0),
    budget: budget,
  );

  void cases(Map<String, Object> expected) {
    for (final MapEntry(:key, :value) in expected.entries) {
      expect(evaluateFormula(key, context()), value, reason: key);
    }
  }

  test('ISFORMULA inspects formula metadata without reading cell values', () {
    cases({
      'ISFORMULA(Data!A1)': true,
      'ISFORMULA(Data!A2)': false,
      'ISFORMULA(Data!A3)': true,
      'ISFORMULA(Data!A4)': false,
      'ISFORMULA(NamedFormulaCell)': true,
      'ISFORMULA(Data!A1:A2)': true,
      'ISFORMULA(Data!A2:A3)': false,
      'ISFORMULA(INDIRECT("Data!A3"))': true,
      'ISFORMULA(INDEX(Data!A1:A3,3))': true,
      'ISFORMULA(42)': '#VALUE!',
    });
    final noReads = context(budget: FormulaBudget(maxRangeCells: 0));
    expect(evaluateFormula('ISFORMULA(Data!A:A)', noReads), isTrue);
  });

  test('ISREF distinguishes addressable references from computed values', () {
    cases({
      'ISREF(Data!A1)': true,
      'ISREF(Data!A4)': true,
      'ISREF(Data!A:A)': true,
      'ISREF(NamedFormulaCell)': true,
      'ISREF(OFFSET(Data!A1,0,1))': true,
      'ISREF(IF(TRUE,Data!A1,UNSUPPORTED_FUNCTION()))': true,
      'ISREF(IF(FALSE,Data!A1,42))': false,
      'ISREF(INDIRECT("Data!A:A"))': true,
      'ISREF(INDEX(Data!A1:A3,1))': true,
      'ISREF(INDEX(Data!A1:A3,4))': false,
      'ISREF(INDIRECT("missing!A1"))': false,
      'ISREF(Missing!A1)': false,
      'ISREF(#REF!)': false,
      'ISREF("Data!A1")': false,
      'ISREF(Data!A2+1)': false,
    });
  });

  test('ISEVEN truncates fractional input and propagates Excel errors', () {
    cases({
      'ISEVEN(-4.9)': true,
      'ISEVEN(3.9)': false,
      'ISEVEN(1E40)': true,
      'ISEVEN("4")': true,
      'ISEVEN("bad")': '#VALUE!',
      'ISEVEN(TRUE)': '#VALUE!',
      'ISEVEN(#N/A)': '#N/A',
    });
  });

  test('ISODD handles negative and zero values after truncation', () {
    cases({
      'ISODD(-3.9)': true,
      'ISODD(0.9)': false,
      'ISODD(6)': false,
      'ISODD("5")': true,
      'ISODD("bad")': '#VALUE!',
      'ISODD(TRUE)': '#VALUE!',
      'ISODD(#DIV/0!)': '#DIV/0!',
    });
  });

  test('ERROR.TYPE maps typed errors and keeps unsupported provenance', () {
    cases({
      'ERROR.TYPE(#NULL!)': 1,
      'ERROR.TYPE(Data!A3)': 2,
      'ERROR.TYPE(#VALUE!)': 3,
      'ERROR.TYPE(#REF!)': 4,
      'ERROR.TYPE(#NAME?)': 5,
      'ERROR.TYPE(#NUM!)': 6,
      'ERROR.TYPE(#N/A)': 7,
      'ERROR.TYPE(#GETTING_DATA)': 8,
      'ERROR.TYPE(#SPILL!)': 9,
      'ERROR.TYPE(#CALC!)': 14,
      'ERROR.TYPE(Data!B1)': '#N/A',
      'ERROR.TYPE(42)': '#N/A',
    });
    final spill = evaluateFormula('ERROR.TYPE(Data!A2:A3)', context());
    expect(
      spill,
      isA<FormulaSpill>().having((value) => value.rows, 'rows', [
        ['#N/A'],
        [2],
      ]),
    );
    final result = evaluateFormulaForCache(
      'ERROR.TYPE(UNSUPPORTED_FUNCTION())',
      context(),
    );
    expect(
      result,
      isA<FormulaErrorValue>().having(
        (error) => error.isUnsupported,
        'isUnsupported',
        isTrue,
      ),
    );
  });

  test('ARABIC handles signed, simplified and invalid Roman numerals', () {
    cases({
      'ARABIC("LVII")': 57,
      'ARABIC("  -mcmxii  ")': -1912,
      'ARABIC("id")': 499,
      'ARABIC("MXMVII")': 1997,
      'ARABIC("IIII")': 4,
      'ARABIC("IIV")': '#VALUE!',
      'ARABIC("VV")': '#VALUE!',
      'ARABIC("")': 0,
      'ARABIC("X Z")': '#VALUE!',
      'ARABIC(12)': '#VALUE!',
      'ARABIC(REPT("I",256))': '#VALUE!',
    });
  });

  test('ROMAN uses all five Excel forms and supports Boolean form aliases', () {
    cases({
      'ROMAN(499)': 'CDXCIX',
      'ROMAN(499,1)': 'LDVLIV',
      'ROMAN(499,2)': 'XDIX',
      'ROMAN(499,3)': 'VDIV',
      'ROMAN(499,4)': 'ID',
      'ROMAN(499,TRUE)': 'CDXCIX',
      'ROMAN(499,FALSE)': 'ID',
      'ROMAN(3999)': 'MMMCMXCIX',
      'ROMAN(0)': '',
      'ROMAN(-1)': '#VALUE!',
      'ROMAN(-0.2)': '#VALUE!',
      'ROMAN(999,3)': 'VMIV',
      'ROMAN(4000)': '#VALUE!',
      'ROMAN(20,5)': '#VALUE!',
    });
  });

  test('BIN2DEC decodes a signed ten-bit value and rejects invalid input', () {
    cases({
      'BIN2DEC("0000001010")': 10,
      'BIN2DEC(1111111111)': -1,
      'BIN2DEC("1000000000")': -512,
      'BIN2DEC("111111111")': 511,
      'BIN2DEC("102")': '#NUM!',
      'BIN2DEC("")': 0,
      'BIN2DEC("00000000001")': '#NUM!',
    });
  });

  test(
    'DEC2BIN pads positive values and uses ten bits for negative values',
    () {
      cases({
        'DEC2BIN(9,8)': '00001001',
        'DEC2BIN(-512,1)': '1000000000',
        'DEC2BIN(-1)': '1111111111',
        'DEC2BIN(3.9,4.9)': '0011',
        'DEC2BIN(512)': '#NUM!',
        'DEC2BIN(9,2)': '#NUM!',
        'DEC2BIN(9,"bad")': '#VALUE!',
      });
    },
  );

  test('DEC2HEX supports the full signed 40-bit range portably', () {
    cases({
      'DEC2HEX(100,4)': '0064',
      'DEC2HEX(-54,2)': 'FFFFFFFFCA',
      'DEC2HEX(-549755813888)': '8000000000',
      'DEC2HEX(549755813887)': '7FFFFFFFFF',
      'DEC2HEX(549755813888)': '#NUM!',
      'DEC2HEX(10,11)': '#NUM!',
      'DEC2HEX(-1,-1)': '#NUM!',
      'DEC2HEX(-1,"bad")': '#VALUE!',
    });
  });

  test('HEX2DEC decodes signed 40-bit hex and accepts lowercase digits', () {
    cases({
      'HEX2DEC("ff")': 255,
      'HEX2DEC("FFFFFFFFCA")': -54,
      'HEX2DEC("8000000000")': -549755813888,
      'HEX2DEC("7FFFFFFFFF")': 549755813887,
      'HEX2DEC("10000000000")': '#NUM!',
      'HEX2DEC("0xFF")': '#NUM!',
    });
  });

  test('DEC2OCT pads octal and enforces the signed 30-bit range', () {
    cases({
      'DEC2OCT(58,3)': '072',
      'DEC2OCT(-100,2)': '7777777634',
      'DEC2OCT(-536870912)': '4000000000',
      'DEC2OCT(536870911)': '3777777777',
      'DEC2OCT(536870912)': '#NUM!',
      'DEC2OCT(8,1)': '#NUM!',
    });
  });
}
