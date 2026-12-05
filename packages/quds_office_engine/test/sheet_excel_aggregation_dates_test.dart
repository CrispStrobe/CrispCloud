import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

FormulaContext _context(SmlWorkbook book, {FormulaBudget? budget}) =>
    FormulaContext(
      workbook: book,
      sheet: book.sheets.last,
      origin: const SmlCellRef(2, 0),
      budget: budget,
    );

void main() {
  test(
    'SUBTOTAL implements the eleven selectors for both visibility modes',
    () {
      final book = SmlWorkbook();
      final sheet = book.firstSheet;
      sheet
        ..cellA1('A1').value = 'Header'
        ..cellA1('A2').value = 2
        ..cellA1('A3').value = 6
        ..cellA1('A4').value = 10
        ..cellA1('A5').value = 300
        ..cellA1('A6').value = '20'
        ..cellA1('A7').value = true
        ..autoFilter = SmlAutoFilter(
          range: SmlRange.parse('A1:A7'),
          hiddenValues: {
            0: {'300'},
          },
        );
      sheet.hiddenRows.add(3);
      const includesHidden = <double>[
        6,
        3,
        5,
        10,
        2,
        120,
        4,
        3.265986323710904,
        18,
        16,
        10.666666666666666,
      ];
      const excludesHidden = <double>[
        4,
        2,
        4,
        6,
        2,
        12,
        2.8284271247461903,
        2,
        8,
        8,
        4,
      ];
      for (final (index, expected) in includesHidden.indexed) {
        final operation = index + 1;
        expect(
          evaluateFormula('SUBTOTAL($operation,A2:A7)', _context(book)),
          closeTo(expected, 1e-10),
        );
        expect(
          evaluateFormula('SUBTOTAL(${operation + 100},A2:A7)', _context(book)),
          closeTo(excludesHidden[index], 1e-10),
        );
      }
      expect(evaluateFormula('SUBTOTAL(12,A2:A7)', _context(book)), '#VALUE!');
      expect(evaluateFormula('SUBTOTAL(9,2)', _context(book)), '#VALUE!');
      expect(evaluateFormula('SUBTOTAL(9,#REF!)', _context(book)), '#REF!');
      expect(
        evaluateFormula('SUBTOTAL(9,Sheet1:Sheet3!A1:A5)', _context(book)),
        '#VALUE!',
      );
      expect(evaluateFormula('SUBTOTAL(1,B1:B2)', _context(book)), '#DIV/0!');
      expect(evaluateFormula('SUBTOTAL(6,B1:B2)', _context(book)), 0);
    },
  );

  test(
    'SUBTOTAL excludes formulas containing nested subtotals across references',
    () {
      final data = SmlWorksheet(name: 'Amounts', sheetId: 1);
      final totals = SmlWorksheet(name: 'Totals', sheetId: 2);
      final book = SmlWorkbook(sheets: [data, totals]);
      data
        ..cellA1('A1').value = 5
        ..cellA1('A2').formula = '1+SUBTOTAL(9,A1)'
        ..cellA1('A3').formula = 'IF(FALSE,SUBTOTAL(9,A1),90)'
        ..cellA1('A4').formula = 'IF("SUBTOTAL("="SUBTOTAL(",3,0)'
        ..cellA1('A1048576').value = 10
        ..cellA1('XFD8').value = 7;
      book.namedRanges.add(
        SmlNamedRange(
          name: 'NamedAmounts',
          sheetName: data.name,
          range: SmlRange.parse('A1:A4'),
        ),
      );
      totals
        ..cellA1('B1').formula = 'SUBTOTAL(9,Amounts!A:A,Amounts!8:8)'
        ..cellA1('B2').formula = 'SUBTOTAL(9,NamedAmounts,Amounts!A2)'
        ..cellA1('B3').formula = 'SUBTOTAL(9,OFFSET(Amounts!A1,0,0,2,1))'
        ..cellA1('B4').formula = 'SUBTOTAL(9,INDIRECT("Amounts!A1:A4"))';
      final before = data.allCells.length;
      FormulaDepGraph(
        book,
      ).recalculate(budget: FormulaBudget(maxRangeCells: 80));
      expect(totals.cellA1('B1').value, 25);
      expect(totals.cellA1('B2').value, 8);
      expect(totals.cellA1('B3').value, 5);
      expect(totals.cellA1('B4').value, 8);
      expect(data.allCells.length, before);
      final limited = evaluateFormulaForCache(
        'SUBTOTAL(9,Amounts!A:A)',
        _context(book, budget: FormulaBudget(maxRangeCells: 1)),
      );
      expect(
        limited,
        isA<FormulaErrorValue>().having(
          (error) => error.isUnsupported,
          'isUnsupported',
          isTrue,
        ),
      );
    },
  );

  test(
    'SUBTOTAL handles referenced errors according to the selected operation',
    () {
      final book = SmlWorkbook();
      final sheet = book.firstSheet;
      sheet.cellA1('A1')
        ..value = '#N/A'
        ..type = SmlCellType.error;
      sheet
        ..cellA1('A2').value = '#N/A'
        ..cellA1('A3').value = 2
        ..cellA1('A4').formula = 'UNKNOWN_FUNCTION()';
      final context = _context(book);
      expect(evaluateFormula('SUBTOTAL(9,A1:A3)', context), '#N/A');
      expect(evaluateFormula('SUBTOTAL(9,A2:A3)', context), 2);
      expect(evaluateFormula('SUBTOTAL(2,A1:A3)', context), 1);
      expect(evaluateFormula('SUBTOTAL(3,A1:A3)', context), 3);
      final unknown = evaluateFormulaForCache('SUBTOTAL(2,A3:A4)', context);
      expect(
        unknown,
        isA<FormulaErrorValue>().having(
          (error) => error.isUnsupported,
          'isUnsupported',
          isTrue,
        ),
      );
    },
  );

  test(
    'SUBTOTAL distinguishes saved value filters from manually hidden rows',
    () {
      final book = SmlWorkbook();
      book.firstSheet
        ..cellA1('A1').value = 'Status'
        ..cellA1('B1').value = 'Amount'
        ..cellA1('A2').value = 'Show'
        ..cellA1('A3').value = 'Hide'
        ..cellA1('A4').value = 'Show'
        ..cellA1('B2').value = 2
        ..cellA1('B3').value = 5
        ..cellA1('B4').value = 11
        ..cellA1('B5').value = 21
        ..cellA1('C1').formula = 'SUBTOTAL(9,B2:B4)'
        ..cellA1('C2').formula = 'SUBTOTAL(109,B2:B4)'
        ..cellA1('C1').value = 43
        ..cellA1('C2').value = 42
        ..hiddenRows.addAll([2, 3, 4]);
      final checks = SmlWorksheet(name: 'Totals', sheetId: 2);
      checks.cellA1('A1').formula = 'SUBTOTAL(9,Sheet1!B2:B4,Sheet1!B5)';
      book.sheets.add(checks);
      const sheetUri = '/xl/worksheets/sheet1.xml';
      const valueFilter =
          '<autoFilter ref="A1:B4"><filterColumn colId="0">'
          '<filters><filter val="Show"/></filters></filterColumn></autoFilter>';
      const opaqueFilter =
          '<autoFilter ref="A1:B4"><filterColumn colId="0">'
          '<customFilters><customFilter val="Show"/></customFilters>'
          '</filterColumn></autoFilter>';
      final template = SheetSerializer().writeBytes(book, recalculate: false);
      SmlWorkbook reload(String filterXml, {bool filterMode = false}) {
        final package = OpcPackage.openBytes(template);
        final part = package.getPart(sheetUri)!;
        var source = part.readText();
        if (filterMode) {
          source = source.replaceFirstMapped(
            RegExp(r'<worksheet\b[^>]*>'),
            (match) => '${match[0]}<sheetPr filterMode="1"/>',
          );
        }
        part.writeText(
          source.replaceFirst('</sheetData>', '</sheetData>$filterXml'),
        );
        final opened = SheetDeserializer().read(package);
        FormulaDepGraph(opened).recalculate();
        return opened;
      }

      final selected = reload(valueFilter);
      expect(selected.firstSheet.cellA1('C1').value, 13);
      expect(selected.firstSheet.cellA1('C2').value, 2);
      expect(selected.sheets.last.cellA1('A1').value, 34);
      expect(
        SheetSerializer().write(selected).getPart(sheetUri)!.readText(),
        contains('<filter val="Show"'),
      );
      final opaque = reload(opaqueFilter);
      expect(opaque.firstSheet.cellA1('C1').value, 43);
      expect(opaque.firstSheet.cellA1('C2').value, 2);

      final native = reload(valueFilter, filterMode: true);
      expect(native.firstSheet.cellA1('C1').value, 2);
      expect(native.firstSheet.cellA1('C2').value, 2);
      expect(native.sheets.last.cellA1('A1').value, 2);
      expect(
        reload(opaqueFilter, filterMode: true).sheets.last.cellA1('A1').value,
        2,
      );
      final savedNative = SheetSerializer().writeBytes(native);
      final reopenedNative = SheetDeserializer().readBytes(savedNative);
      FormulaDepGraph(reopenedNative).recalculate();
      expect(reopenedNative.sheets.last.cellA1('A1').value, 2);
      reopenedNative.firstSheet.autoFilter = null;
      FormulaDepGraph(reopenedNative).recalculate();
      expect(reopenedNative.sheets.last.cellA1('A1').value, 39);
      expect(
        SheetSerializer().write(reopenedNative).getPart(sheetUri)!.readText(),
        isNot(contains('filterMode="1"')),
      );
      expect(reload('').sheets.last.cellA1('A1').value, 39);

      const tableUri = '/xl/tables/table1.xml';
      final package = OpcPackage.openBytes(template);
      final table = package.createPart(
        tableUri,
        'application/vnd.openxmlformats-officedocument.spreadsheetml.table+xml',
        [],
      );
      table.writeText('''
<table xmlns="${OfficeNamespaces.x}" id="1" name="NativeTable"
       displayName="NativeTable" ref="A1:B4">
  $valueFilter
  <tableColumns count="2"><tableColumn id="1" name="Status"/>
    <tableColumn id="2" name="Amount"/></tableColumns>
</table>''');
      final relationship = package
          .relationshipsFor(sheetUri)
          .add(
            type: '${OfficeNamespaces.r}/table',
            target: '../tables/table1.xml',
          );
      final part = package.getPart(sheetUri)!;
      part.writeText(
        part.readText().replaceFirst('</worksheet>', '''
<tableParts count="1"><tablePart xmlns:r="${OfficeNamespaces.r}"
  r:id="${relationship.id}"/></tableParts></worksheet>'''),
      );
      final tableFiltered = SheetDeserializer().read(package);
      FormulaDepGraph(tableFiltered).recalculate();
      expect(tableFiltered.firstSheet.cellA1('C1').value, 13);
      expect(tableFiltered.firstSheet.cellA1('C2').value, 2);

      book.firstSheet
        ..hiddenRows.remove(2)
        ..autoFilter = SmlAutoFilter(
          range: SmlRange.parse('A1:B4'),
          hiddenValues: {
            0: {'Hide'},
          },
        );
      final saved = SheetSerializer().writeBytes(book);
      final reopened = SheetDeserializer().readBytes(saved);
      FormulaDepGraph(reopened).recalculate();
      expect(reopened.firstSheet.cellA1('C1').value, 13);
      expect(reopened.firstSheet.cellA1('C2').value, 2);
    },
  );

  test(
    'MODE and MODE.SNGL handle ties, reference coercion and native errors',
    () {
      final book = SmlWorkbook();
      final sheet = book.firstSheet;
      sheet
        ..cellA1('A1').value = 0
        ..cellA1('A2').value = false
        ..cellA1('A3').value = '0'
        ..cellA1('A4').value = 1
        ..cellA1('A5').value = 1;
      sheet.cellA1('B1')
        ..value = '#DIV/0!'
        ..type = SmlCellType.error;
      final context = _context(book);
      expect(evaluateFormula('MODE(A:A)', context), 1);
      expect(evaluateFormula('_xlfn.MODE.SNGL(A1:A5)', context), 1);
      expect(evaluateFormula('MODE(2,1,1,2)', context), 2);
      expect(evaluateFormula('MODE(1,2,2,1)', context), 1);
      expect(evaluateFormula('MODE(TRUE,1,2)', context), '#N/A');
      expect(evaluateFormula('MODE(TRUE,TRUE,2)', context), '#N/A');
      expect(evaluateFormula('MODE("2",1,2)', context), '#N/A');
      expect(evaluateFormula('MODE(A1:A4)', context), '#N/A');
      expect(evaluateFormula('MODE(A1:B5)', context), '#DIV/0!');
      expect(evaluateFormula('MODE("#DIV/0!",1,1)', context), '#VALUE!');
    },
  );

  test('DATEDIF handles all units, date systems and month-end behavior', () {
    final book = SmlWorkbook(formulaLocale: 'en_US');
    final cases = <String, Object>{
      'DATEDIF(DATE(2021,6,1),DATE(2022,8,15),"Y")': 1,
      'DATEDIF(DATE(2021,6,1),DATE(2022,8,15),"M")': 14,
      'DATEDIF(DATE(2021,6,1),DATE(2022,8,15),"D")': 440,
      'DATEDIF(DATE(2021,6,1),DATE(2022,8,15),"YM")': 2,
      'DATEDIF(DATE(2021,6,1),DATE(2022,8,15),"YD")': 75,
      'DATEDIF(DATE(2015,1,3),DATE(2016,7,28),"YD")': 206,
      'DATEDIF(DATE(2016,1,21),DATE(2023,3,27),"YD")': 66,
      'DATEDIF(DATE(2021,6,1),DATE(2022,8,15),"MD")': 14,
      'DATEDIF(DATE(2024,1,31),DATE(2024,3,1),"md")': -1,
      'DATEDIF(DATE(2024,1,31),DATE(2024,2,29),"md")': 29,
      'DATEDIF(DATE(2020,2,29),DATE(2024,2,28),"y")': 3,
      'DATEDIF(DATE(2020,2,29),DATE(2024,2,28),"ym")': 11,
      'DATEDIF(DATE(2020,2,29),DATE(2024,2,28),"yd")': 365,
      'DATEDIF("1/31/2024","2/29/2024","m")': 0,
      'DATEDIF(59,61,"D")': 2,
      'DATEDIF(59,60,"D")': 1,
      'DATEDIF(60,61,"D")': 1,
      'DATEDIF(5,2,"d")': '#NUM!',
      'DATEDIF("bad",2,"d")': '#VALUE!',
      'DATEDIF(1,2,"w")': '#VALUE!',
      'DATEDIF(#N/A,2,"d")': '#N/A',
    };
    for (final entry in cases.entries) {
      expect(
        evaluateFormula(entry.key, _context(book)),
        entry.value,
        reason: entry.key,
      );
    }
    final mac = SmlWorkbook(uses1904Dates: true);
    expect(evaluateFormula('DATEDIF(0,366,"Y")', _context(mac)), 1);
    expect(evaluateFormula('DATEDIF(0,366,"YD")', _context(mac)), 0);
  });
}
