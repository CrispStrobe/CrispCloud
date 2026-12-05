import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  late SmlWorkbook workbook;
  late SmlWorksheet sheet;

  setUp(() {
    sheet = SmlWorksheet(name: 'Sheet1', sheetId: 1);
    workbook = SmlWorkbook(sheets: [sheet]);
  });

  Object? calculate(String expression) => evaluateFormula(
    expression,
    FormulaContext(
      workbook: workbook,
      sheet: sheet,
      origin: const SmlCellRef(0, 0),
    ),
  );

  void cases(Map<String, Object> expected) {
    for (final MapEntry(:key, :value) in expected.entries) {
      expect(calculate(key), value, reason: key);
    }
  }

  test('BIN2HEX pads positive values and sign-extends ten-bit negatives', () {
    cases({
      'BIN2HEX(11111011,4)': '00FB',
      'BIN2HEX("101",)': '5',
      'BIN2HEX("1111111111",1)': 'FFFFFFFFFF',
      'BIN2HEX("102")': '#NUM!',
      'BIN2HEX("101","x")': '#VALUE!',
    });
  });

  test('BIN2OCT converts binary text into signed octal notation', () {
    cases({
      'BIN2OCT("1001",3.9)': '011',
      'BIN2OCT("1000000000")': '7777777000',
      'BIN2OCT("1111111111")': '7777777777',
      'BIN2OCT("1111",1)': '#NUM!',
    });
  });

  test('OCT2BIN enforces the smaller signed binary destination range', () {
    cases({
      'OCT2BIN(3,3)': '011',
      'OCT2BIN("7777777000")': '1000000000',
      'OCT2BIN("7777777777")': '1111111111',
      'OCT2BIN("7777776777")': '#NUM!',
      'OCT2BIN("1000")': '#NUM!',
    });
  });

  test(
    'OCT2DEC decodes the signed 30-bit range and validates octal digits',
    () {
      cases({
        'OCT2DEC(54)': 44,
        'OCT2DEC("4000000000")': -536870912,
        'OCT2DEC("3777777777")': 536870911,
        'OCT2DEC("7777777533")': -165,
        'OCT2DEC("00000001002")': '#NUM!',
        'OCT2DEC(18)': '#NUM!',
      });
    },
  );

  test('OCT2HEX extends negative input to the 40-bit hexadecimal width', () {
    cases({
      'OCT2HEX("100",4)': '0040',
      'OCT2HEX("4000000000",2)': 'FFE0000000',
      'OCT2HEX("7777777777")': 'FFFFFFFFFF',
      'OCT2HEX(#N/A)': '#N/A',
    });
  });

  test(
    'HEX2BIN handles lowercase and returns ten-bit two’s-complement text',
    () {
      cases({
        'HEX2BIN("2a",8)': '00101010',
        'HEX2BIN("FFFFFFFE00")': '1000000000',
        'HEX2BIN("FFFFFFFFFF")': '1111111111',
        'HEX2BIN("FFFFFFFDFF")': '#NUM!',
        'HEX2BIN("200")': '#NUM!',
      });
    },
  );

  test('HEX2OCT accepts signed values in the destination bounds', () {
    cases({
      'HEX2OCT("3B4E")': '35516',
      'HEX2OCT("FFFFFFFF00",1)': '7777777400',
      'HEX2OCT("FFE0000000")': '4000000000',
      'HEX2OCT("FFDFFFFFFF")': '#NUM!',
      'HEX2OCT("4000000000")': '#NUM!',
    });
  });

  test('BITAND uses all 48 bit positions and rejects noninteger words', () {
    cases({
      'BITAND(6,3)': 2,
      'BITAND(281474976710655,1099511627776)': 1099511627776,
      'BITAND(2.9,1.9)': '#NUM!',
      'BITAND(-0.2,2)': '#NUM!',
      'BITAND("bad",2)': '#VALUE!',
      'BITAND(2,#REF!)': '#REF!',
    });
  });

  test('BITOR combines low and high bits without narrowing to 32 bits', () {
    cases({
      'BITOR(6,3)': 7,
      'BITOR(140737488355328,1)': 140737488355329,
      'BITOR(281474976710656,1)': '#NUM!',
      'BITOR(0,0)': 0,
    });
  });

  test('BITXOR cancels matching bits and supports the maximum word', () {
    cases({
      '_xlfn.BITXOR(6,3)': 5,
      'BITXOR(281474976710655,281474976710654)': 1,
      'BITXOR(281474976710655,0)': 281474976710655,
      'BITXOR(1,-1)': '#NUM!',
    });
  });

  test('BITLSHIFT handles direction, fractional counts, and overflow', () {
    cases({
      'BITLSHIFT(4,2)': 16,
      'BITLSHIFT(1,47)': 140737488355328,
      'BITLSHIFT(1,48)': '#NUM!',
      'BITLSHIFT(8,-1)': 4,
      'BITLSHIFT(8,1.9)': 16,
      'BITLSHIFT(0,53)': 0,
      'BITLSHIFT(0,54)': '#NUM!',
    });
  });

  test('BITRSHIFT preserves upper bits and reverses negative shifts', () {
    cases({
      'BITRSHIFT(24,3)': 3,
      'BITRSHIFT(8,-1.9)': 16,
      'BITRSHIFT(281474976710655,47)': 1,
      'BITRSHIFT(281474976710655,53)': 0,
      'BITRSHIFT(1,-48)': '#NUM!',
      'BITRSHIFT(1,54)': '#NUM!',
    });
  });

  test('engineering functions spill over dynamic worksheet inputs', () {
    sheet.cellA1('A1').value = 1099511627776;
    sheet.cellA1('A2').value = 6;
    final result = calculate('BITOR(A1:A2,{1,2})') as FormulaSpill;
    expect(result.rows, [
      [1099511627777, 1099511627778],
      [7, 6],
    ]);
    final conversions = calculate('BIN2HEX({"1001","102"},3)') as FormulaSpill;
    expect(conversions.rows, [
      ['009', '#NUM!'],
    ]);
  });
}
