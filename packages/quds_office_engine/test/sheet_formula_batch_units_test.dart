import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  late SmlWorkbook book;

  setUp(() => book = SmlWorkbook()..formulaLocale = 'en_US');

  Object? eval(String formula) => evaluateFormula(
    formula,
    FormulaContext(
      workbook: book,
      sheet: book.firstSheet,
      origin: SmlCellRef.parse('B1'),
    ),
  );

  test('CONVERT distinguishes dimensions, case, and powered prefixes', () {
    expect(eval('CONVERT(1,"mi","km")'), closeTo(1.609344, 1e-14));
    expect(eval('CONVERT(32,"F","C")'), closeTo(0, 1e-13));
    expect(eval('CONVERT(1,"cm^3","L")'), closeTo(0.001, 1e-16));
    expect(eval('CONVERT(1,"km2","ha")'), 100);
    expect(eval('CONVERT(1,"MiB","byte")'), '#N/A');
    expect(eval('CONVERT(1,"Mibyte","bit")'), 8388608);
    expect(eval('CONVERT(1,"m","sec")'), '#N/A');
    expect(eval('CONVERT(1,"KM","m")'), '#N/A');
    expect(eval('CONVERT(1,"kft","m")'), '#N/A');
    expect(eval('CONVERT(NA(),"ft","m")'), '#N/A');
  });

  test('BESSELI truncates order and preserves parity on the negative axis', () {
    expect(eval('BESSELI(0,0)'), 1);
    expect(eval('BESSELI(0,1)'), 0);
    expect(eval('BESSELI(-3,1.9)'), closeTo(-3.953370217402609, 1e-13));
    expect(eval('BESSELI(1,-1)'), '#NUM!');
    expect(eval('BESSELI(1,"bad")'), '#VALUE!');
  });

  test('BESSELJ handles the origin, negative inputs, and large order', () {
    expect(eval('BESSELJ(0,0)'), 1);
    expect(eval('BESSELJ(1.9,2.9)'), closeTo(0.3299257276923872, 1e-14));
    expect(eval('BESSELJ(-3,1)'), closeTo(-0.33905895852593646, 1e-14));
    expect(eval('BESSELJ(3,25)'), closeTo(1.492767400256465e-21, 1e-33));
    expect(eval('BESSELJ(1,-1)'), '#NUM!');
  });

  test('BESSELK handles small arguments and rejects zero', () {
    expect(eval('BESSELK(1,0)'), closeTo(0.4210244382407083, 1e-14));
    expect(eval('BESSELK(3,1.5)'), closeTo(0.04015643112819418, 1e-14));
    expect(eval('BESSELK(30,5)'), closeTo(3.210333510589026e-14, 1e-27));
    expect(eval('BESSELK(0,1)'), '#NUM!');
  });

  test('BESSELY handles its positive domain and large arguments', () {
    expect(eval('BESSELY(1,0)'), closeTo(0.08825696421567696, 1e-14));
    expect(eval('BESSELY(3,1)'), closeTo(0.32467442479179998, 1e-14));
    expect(eval('BESSELY(30,5)'), closeTo(0.031627359289264433, 1e-13));
    expect(eval('BESSELY(-1,0)'), '#NUM!');
  });

  test('AREAS counts reference unions without reading the targeted cells', () {
    expect(eval('AREAS(A1:C3)'), 1);
    expect(eval('AREAS(A:A)'), 1);
    expect(eval('AREAS((A1:A2,C1,D5:E9))'), 3);
    expect(eval('AREAS(((A1:A2,C1),D5:E9))'), 3);
    expect(eval('AREAS(INDEX(A1:A5,3))'), 1);
    expect(eval('AREAS(OFFSET(A1,1,1))'), 1);
    expect(eval('AREAS(INDIRECT("A1:A3"))'), 1);
    expect(eval('AREAS(NoSheet!A1)'), '#REF!');
    expect(eval('AREAS(A1:C3+1)'), '#VALUE!');
    expect(eval('AREAS({1;2})'), '#VALUE!');
  });

  test('T keeps text and errors and broadcasts mixed arrays', () {
    expect(eval('T("North")'), 'North');
    expect(eval('T(40)'), '');
    expect(eval('T("#REF!")'), '#REF!');
    expect(eval('T(1/0)'), '#DIV/0!');
    expect(eval('T(1,2)'), '#VALUE!');
    final spill = eval('T({"North",40,TRUE,#N/A})') as FormulaSpill;
    expect(spill.rows, [
      ['North', '', '', '#N/A'],
    ]);
  });

  test('DBCS widens Japanese kana and ASCII under the Japanese locale', () {
    expect(eval('DBCS("ABC ｶﾅ")'), 'ABC ｶﾅ');
    book.formulaLocale = 'ja_JP';
    expect(eval('DBCS("ABC ｶﾞﾊﾟ漢😀")'), 'ＡＢＣ　ガパ漢😀');
    expect(eval('DBCS("「カナ」")'), '「カナ」');
    expect(eval('DBCS(1/0)'), '#DIV/0!');
  });

  test(
    'IMLOG10 scales a principal complex logarithm and retains the suffix',
    () {
      expect(eval('IMLOG10("100")'), '2');
      expect(
        eval('IMAGINARY(IMLOG10("-1"))'),
        closeTo(1.3643763538418412, 1e-14),
      );
      expect(eval('IMLOG10("1+j")'), endsWith('j'));
      expect(eval('IMLOG10(0)'), '#NUM!');
    },
  );

  test('IMLOG2 preserves the branch for negative imaginary inputs', () {
    expect(eval('IMLOG2("8")'), '3');
    expect(eval('IMAGINARY(IMLOG2("-i"))'), closeTo(-2.266180070913597, 1e-14));
    expect(
      eval('IMREAL(IMLOG2("1E308+1E308j"))'),
      closeTo(1023.6538532253077, 1e-11),
    );
    expect(eval('IMLOG2("bad")'), '#NUM!');
  });

  test('GAMMADIST accepts the legacy density or cumulative argument', () {
    expect(eval('GAMMADIST(2,1,2,TRUE)'), closeTo(0.6321205588285577, 1e-14));
    expect(eval('GAMMADIST(2,1,2,FALSE)'), closeTo(0.18393972058572117, 1e-14));
    expect(eval('GAMMADIST(-1,1,2,TRUE)'), '#NUM!');
  });

  test('GAMMAINV inverts the cumulative probability and checks its domain', () {
    expect(eval('GAMMAINV(1-EXP(-1),1,2)'), closeTo(2, 1e-12));
    expect(eval('GAMMAINV(0,1,2)'), 0);
    expect(eval('GAMMAINV(1,1,2)'), '#NUM!');
  });
}
