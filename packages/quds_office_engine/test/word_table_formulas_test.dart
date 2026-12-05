import 'dart:io';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

WmlTableCell _cell(String text, {String? code, bool locked = false}) =>
    WmlTableCell(
      blocks: [
        WmlParagraph(
          inlines: [
            WmlRun(text: text, fieldInstruction: code, fieldLocked: locked),
          ],
        ),
      ],
    );

WmlParagraph _paragraph(WmlTableCell cell) =>
    cell.blocks.single as WmlParagraph;

WmlDocument _document(WmlTable table) => WmlDocument(
  sections: [
    WmlSection(blocks: [table]),
  ],
);

WmlTable _table(WmlDocument doc) =>
    doc.sections.single.blocks.whereType<WmlTable>().single;

void _bookmarkTable(WmlTable table, String id, String name) {
  _paragraph(
    table.rows.first.cells.first,
  ).inlines.insert(0, WmlBookmarkBoundary(id: id, isStart: true, name: name));
  _paragraph(
    table.rows.last.cells.last,
  ).inlines.add(WmlBookmarkBoundary(id: id, isStart: false));
}

void main() {
  test('numbered qualified bands preserve local A1 cells and DOCX codes', () {
    final source = WmlTable(
      grid: [50, 50, 50],
      rows: [
        WmlTableRow(cells: [_cell('1'), _cell('2'), _cell('3')]),
        WmlTableRow(cells: [_cell('4'), _cell('5'), _cell('6')]),
      ],
    );
    _bookmarkTable(source, '44', 'Rates');
    const code = '=SUM(Rates R2,Rates C2:C1,C2)';
    final results = WmlTable(
      grid: [50, 50, 50],
      rows: [
        WmlTableRow(
          cells: [
            _cell('0', code: code),
            _cell('2'),
            _cell('3'),
          ],
        ),
        WmlTableRow(cells: [_cell('4'), _cell('5'), _cell('10')]),
      ],
    );
    final doc = WmlDocument(
      sections: [
        WmlSection(blocks: [results, source]),
      ],
    );
    expect(WordTableFormulas.refresh(doc), isTrue);
    expect(_paragraph(results.rows.first.cells.first).text, '37');
    String? preview(String code) =>
        WordTableFormulas.preview(results, 0, 0, code, document: doc);
    expect(preview('=SUM(C2)+C2'), '20');
    expect(preview('=SUM(Rates C9)'), isNull);
    expect(preview('=SUM(Rates C1:R2)'), isNull);
    expect(preview('=IF(0,SUM(Rates C9),7)'), '7');

    final reopened = WordDeserializer().readBytes(
      WordSerializer().writeBytes(doc),
    );
    final tables = reopened.sections.single.blocks
        .whereType<WmlTable>()
        .toList();
    final field = WordTableFormulas.field(tables.first.rows.first.cells.first)!;
    expect(field.fieldInstruction, code);
    (_paragraph(
      tables.last.rows.first.cells.first,
    ).inlines.whereType<WmlRun>().single).text = '8';
    expect(WordTableFormulas.refresh(reopened), isTrue);
    expect(field.text, '44');
  });

  test('numbered band arguments skip all slots owned by the formula', () {
    final table = WmlTable(
      grid: [50, 50, 50, 50],
      rows: [
        WmlTableRow(
          cells: [
            _cell('3'),
            _cell('0', code: '=1')
              ..gridSpan = 2
              ..vMerge = WmlVMerge.restart,
            _cell('4'),
          ],
        ),
        WmlTableRow(
          cells: [
            _cell('5'),
            _cell('')
              ..gridSpan = 2
              ..vMerge = WmlVMerge.cont,
            _cell('6'),
          ],
        ),
        WmlTableRow(cells: [_cell('7'), _cell('8'), _cell('9'), _cell('10')]),
      ],
    );
    String? band(bool byRow, int index) =>
        WordTableFormulas.numberedBandArgument(
          table,
          0,
          1,
          byRow: byRow,
          index: index,
          separator: ';',
        );
    expect(band(true, 1), 'R1C1;R1C4');
    expect(band(true, 2), 'R2C1;R2C4');
    expect(band(false, 3), 'R3C3');
    expect(band(false, 1), 'R1C1:R3C1');
    expect(band(false, 5), isNull);
    expect(
      WordTableFormulas.preview(table, 0, 1, '=SUM(${band(true, 2)})'),
      '11',
    );

    _bookmarkTable(table, '47', 'Merged');
    final document = _document(table);
    expect(
      WordTableFormulas.preview(
        table,
        0,
        1,
        '=SUM(Merged C2:C3)',
        document: document,
      ),
      '17',
    );
    expect(
      WordTableFormulas.preview(
        table,
        0,
        1,
        '=SUM(Merged R1:R2)',
        document: document,
      ),
      '18',
    );
  });

  test(
    'bookmarked table formulas use current results before DOCX reopen',
    () async {
      final prices = WmlTable(
        grid: [80, 80],
        rows: [
          WmlTableRow(cells: [_cell('2'), _cell('3')]),
          WmlTableRow(
            cells: [
              _cell('5'),
              _cell(r'$99.99', code: r'=A1/B1 \# "$0.00"'),
            ],
          ),
        ],
      );
      _bookmarkTable(prices, '41', 'Price_List');
      final total = WmlTable(
        grid: [80, 80, 80],
        rows: [
          WmlTableRow(
            cells: [
              _cell('0', code: '=price_list R2C2*3'),
              _cell('0', code: '=ROUND(SUM(Price_List R1C1:R2C2),2)'),
              _cell('0', code: '=SUM(PRICE_LIST R1C1*2)'),
            ],
          ),
        ],
      );
      // Evaluate the dependent before reaching the bookmarked table.
      final doc = WmlDocument(
        sections: [
          WmlSection(blocks: [total, prices]),
        ],
      );
      expect(WordTableFormulas.refresh(doc), isTrue);
      expect(total.rows.single.cells.map((cell) => _paragraph(cell).text), [
        '2',
        '10.67',
        '4',
      ]);
      expect(
        WordTableFormulas.field(prices.rows.last.cells.last)?.text,
        r'$0.67',
      );

      final reopened = WordDeserializer().readBytes(
        WordSerializer().writeBytes(doc),
      );
      final tables = reopened.sections.single.blocks
          .whereType<WmlTable>()
          .toList();
      final saved = tables.first;
      final source = tables.last;
      _paragraph(
        source.rows.first.cells.first,
      ).inlines.whereType<WmlRun>().single.text = '8';
      expect(WordTableFormulas.refresh(reopened), isTrue);
      expect(saved.rows.single.cells.map((cell) => _paragraph(cell).text), [
        '8',
        '18.67',
        '16',
      ]);
      expect(
        WordTableFormulas.field(
          saved.rows.single.cells.first,
        )?.fieldInstruction,
        '=price_list R2C2*3',
      );
      expect(
        WordTableFormulas.field(source.rows.last.cells.last)?.text,
        r'$2.67',
      );

      final odt = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(_document(saved)),
      );
      expect(_table(odt).rows.single.cells.map(WordTableFormulas.field), [
        null,
        null,
        null,
      ]);
      expect(
        _table(odt).rows.single.cells.map((cell) => _paragraph(cell).text),
        ['8', '18.67', '16'],
      );
    },
  );

  test(
    'cross-table cycles and missing targets retain caches and allow a guard',
    () {
      final alpha = WmlTable(
        grid: [80],
        rows: [
          WmlTableRow(cells: [_cell('5', code: '=Beta_Table R1C1+1')]),
        ],
      );
      final beta = WmlTable(
        grid: [80],
        rows: [
          WmlTableRow(cells: [_cell('7', code: '=Alpha_Table R1C1+1')]),
        ],
      );
      _bookmarkTable(alpha, '42', 'Alpha_Table');
      _bookmarkTable(beta, '43', 'Beta_Table');
      final doc = WmlDocument(
        sections: [
          WmlSection(blocks: [alpha, beta]),
        ],
      );
      final a = WordTableFormulas.field(alpha.rows.single.cells.single)!;
      final b = WordTableFormulas.field(beta.rows.single.cells.single)!;
      expect(WordTableFormulas.refresh(doc), isFalse);
      expect([a.text, b.text], ['5', '7']);
      String? preview(String code) =>
          WordTableFormulas.preview(alpha, 0, 0, code, document: doc);
      expect(preview('=Beta_Table R1C1'), isNull); // Would still form a cycle.
      expect(preview('=IF(DEFINED(Bad_Table R1C1),Bad_Table R1C1,9)'), '9');
      expect(preview('=DEFINED(Beta_Table R8C3)'), '0');
      expect(preview('=SUM(Beta_Table R1C1:A1)'), isNull);
      b.fieldInstruction = '=4';
      expect(WordTableFormulas.refresh(doc, onlyKnown: true), isTrue);
      expect([a.text, b.text], ['5', '4']);
      expect(preview('=DEFINED(Beta_Table R1C1)'), '1');
      expect(preview('=SUM(Beta_Table R1C1,Beta_Table R1C1,2)'), '10');
      b.fieldLocked = true;
      b.fieldInstruction = '=99';
      expect(preview('=Beta_Table R1C1'), '4');
    },
  );

  test(
    'numeric bookmark slices and RnCn references recalculate after reopen',
    () async {
      final source = WmlRun(text: '2,5');
      final paragraph = WmlParagraph(
        inlines: [
          WmlRun(text: 'Rate: '),
          WmlBookmarkBoundary(id: '1', isStart: true, name: 'Tax_Rate'),
          source,
          WmlBookmarkBoundary(id: '1', isStart: false),
          WmlRun(text: ' net'),
        ],
      );
      const code = '=ROUND(tax_rate*R1C1;1)';
      final table = WmlTable(
        grid: [80, 80, 80],
        rows: [
          WmlTableRow(
            cells: [
              _cell('4'),
              _cell('0', code: code),
              _cell('0', code: '=SUM(A1:R1C2)'),
            ],
          ),
        ],
      );
      final doc = WmlDocument(
        sections: [
          WmlSection(blocks: [paragraph, table]),
        ],
      )..fieldNumberSeparators = (decimal: ',', list: ';');
      expect(WordTableFormulas.refresh(doc), isTrue);
      expect(table.rows.single.cells.map((cell) => _paragraph(cell).text), [
        '4',
        '10',
        '14',
      ]);
      source.text = '3,5';
      expect(WordTableFormulas.refresh(doc, onlyKnown: true), isTrue);
      final reopened = WordDeserializer().readBytes(
        WordSerializer().writeBytes(doc),
      );
      final saved = _table(reopened);
      expect(_paragraph(saved.rows.single.cells[1]).text, '14');
      expect(
        WordTableFormulas.field(saved.rows.single.cells[1])?.fieldInstruction,
        code,
      );
      final caseInsensitive = WordTableFormulas.preview(
        saved,
        0,
        1,
        '=TAX_RATE+R1C1',
        document: reopened,
      );
      expect(caseInsensitive, '7,5');
      final odt = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(_document(saved)),
      );
      final exported = _table(odt).rows.single.cells[1];
      expect(WordTableFormulas.field(exported), isNull);
      expect(_paragraph(exported).text, '14');
    },
  );

  test(
    'DEFINED guards numeric bookmarks without borrowing ambiguous or field text',
    () {
      WmlParagraph marked(String id, String name, List<WmlInline> contents) =>
          WmlParagraph(
            inlines: [
              WmlBookmarkBoundary(id: id, isStart: true, name: name),
              ...contents,
              WmlBookmarkBoundary(id: id, isStart: false),
            ],
          );
      final table = WmlTable(
        grid: [70, 70],
        rows: [
          WmlTableRow(cells: [_cell('4'), _cell('')]),
        ],
      );
      final doc = WmlDocument(
        sections: [
          WmlSection(
            blocks: [
              marked('1', 'Other_Rate', [WmlRun(text: '7')]),
              marked('2', 'duplicate', [WmlRun(text: '6')]),
              marked('3', 'Duplicate', [WmlRun(text: '8')]),
              marked('4', 'stale', [
                WmlRun(text: '5', fieldInstruction: '=1+1'),
              ]),
              marked('5', 'label_only', [WmlRun(text: 'abc')]),
              WmlParagraph(
                properties: WmlParagraphProps(bookmarkName: 'generated_rate'),
                inlines: [WmlRun(text: '12')],
              ),
              WmlParagraph(
                inlines: [
                  WmlBookmarkBoundary(id: '6', isStart: true, name: 'orphan'),
                ],
              ),
              table,
            ],
          ),
        ],
      );
      String? preview(String code) =>
          WordTableFormulas.preview(table, 0, 1, code, document: doc);
      for (final (code, expected) in [
        ('=DEFINED(Other_Rate)', '1'),
        ('=defined(missing_name)', '0'),
        ('=DEFINED(label_only)', '0'),
        ('=DEFINED(DUPLICATE)', '0'),
        ('=DEFINED(stale)', '0'),
        ('=DEFINED(orphan)', '0'),
        ('=DEFINED(R1C1)', '1'),
        ('=DEFINED(R9C9)', '0'),
        ('=DEFINED(1)', '1'),
        ('=IF(DEFINED(missing_name),missing_name,9)', '9'),
        ('=GENERATED_RATE+R1C1', '16'),
      ]) {
        expect(preview(code), expected, reason: code);
      }
      for (final code in [
        '=orphan+1',
        '=duplicate',
        '=DEFINED(1/0)',
        '=DEFINED(Other_Rate,1)',
        '=R99999C99999',
        '=R1C2',
      ]) {
        expect(preview(code), isNull, reason: code);
      }
    },
  );

  test('cross-table depth limits do not poison shorter dependency chains', () {
    const count = 70;
    final tables = [
      for (var i = 0; i < count; i++)
        WmlTable(
          grid: [80],
          rows: [
            WmlTableRow(
              cells: [
                _cell(
                  '0',
                  code: i + 1 == count ? '=1' : '=Table_${i + 1} R1C1+1',
                ),
              ],
            ),
          ],
        ),
    ];
    for (final (i, table) in tables.indexed) {
      _bookmarkTable(table, '${i + 1}', 'Table_$i');
    }
    final doc = WmlDocument(sections: [WmlSection(blocks: tables)]);
    String result(int i) =>
        WordTableFormulas.field(tables[i].rows.single.cells.single)!.text;
    expect(WordTableFormulas.refresh(doc), isTrue);
    expect(result(0), '0');
    expect(result(count - 3), '3');
    expect(result(count - 1), '1');
  });

  test('directions, A1 ranges and dependencies follow source cells', () {
    final table = WmlTable(
      grid: [100, 100, 100],
      rows: [
        WmlTableRow(cells: [_cell('Quantity'), _cell('Price'), _cell('Total')]),
        WmlTableRow(
          cells: [
            _cell('4'),
            _cell('2.50'),
            _cell('0', code: '=PRODUCT(LEFT)'),
          ],
        ),
        WmlTableRow(
          cells: [
            _cell('6'),
            _cell('2'),
            _cell('0', code: '=PRODUCT(A3:B3)'),
          ],
        ),
        WmlTableRow(
          cells: [
            _cell(''),
            _cell(''),
            _cell('0', code: '=SUM(ABOVE)'),
          ],
        ),
      ],
    );
    final doc = _document(table);
    expect(WordTableFormulas.refresh(doc), isTrue);
    final results = table.rows
        .skip(1)
        .map((row) => _paragraph(row.cells.last).text);
    expect(results, ['10', '12', '22']);
    expect(WordTableFormulas.preview(table, 3, 0, '=AVERAGE(A2:A3)'), '5');
    expect(WordTableFormulas.preview(table, 3, 1, '=COUNT(A2:A3,7)'), '3');
    _paragraph(table.rows[1].cells.first).inlines = [WmlRun(text: '8')];
    expect(WordTableFormulas.refresh(doc, onlyKnown: true), isTrue);
    expect(results, ['20', '12', '32']);
    final bytes = WordSerializer().writeBytes(doc);
    final reopened = WordDeserializer().readBytes(bytes);
    final finalCell = _table(reopened).rows.last.cells.last;
    expect(_paragraph(finalCell).text, '32');
    expect(
      WordTableFormulas.field(finalCell)?.fieldInstruction?.trim(),
      '=SUM(ABOVE)',
    );
    if (Platform.environment['CRISP_TABLE_FORMULA_FIXTURE'] case final path?) {
      File(path).writeAsBytesSync(bytes);
    }
  });

  test(
    'cycles, locked fields and unsupported native instructions keep their caches',
    () {
      final first = _cell('01.50', code: '=B1');
      final second = _cell('2', code: '=A1');
      final unsupported = _cell('003.00', code: r'=SUM(A1:B1) \# "0.00x"');
      final locked = _cell('04.00', code: '=62', locked: true);
      final empty = _cell('');
      final table = WmlTable(
        rows: [
          WmlTableRow(cells: [first, second, unsupported, locked, empty]),
        ],
      );
      final doc = _document(table);
      expect(WordTableFormulas.refresh(doc), isFalse);
      expect(
        [
          first,
          second,
          unsupported,
          locked,
        ].map((cell) => _paragraph(cell).text),
        ['01.50', '2', '003.00', '04.00'],
      );
      expect(WordTableFormulas.preview(table, 0, 4, '=SUM(C1:D1)'), '7');
      expect(WordTableFormulas.preview(table, 0, 4, '=SUM(A1:B1)'), isNull);
      expect(WordTableFormulas.canEdit(table, 0, 3), isFalse);
      expect(WordTableFormulas.preview(table, 0, 4, '=SUM(E1)'), isNull);
    },
  );

  test('a native complex paragraph formula recalculates after DOCX reopen', () {
    final result = _cell('0');
    WordFields.stamp(
      _paragraph(result),
      WmlFieldKind.unknown,
      result: '0',
      instruction: '=SUM(ABOVE)',
    );
    final original = _document(
      WmlTable(
        grid: [100],
        rows: [
          WmlTableRow(cells: [_cell('6')]),
          WmlTableRow(cells: [result]),
        ],
      ),
    );
    final reopened = WordDeserializer().readBytes(
      WordSerializer().writeBytes(original),
    );
    WordFields.update(reopened);
    final saved = _table(reopened).rows.last.cells.single;
    expect(_paragraph(saved).text, '6');
  });
  test(
    'arithmetic respects precedence and composes with native aggregates',
    () {
      final table = WmlTable(
        rows: [
          WmlTableRow(cells: [_cell('2'), _cell('3'), _cell('')]),
        ],
      );
      String? preview(String code) =>
          WordTableFormulas.preview(table, 0, 2, code);
      expect(preview('=A1+B1*4'), '14');
      expect(preview('=(A1+B1)*4'), '20');
      expect(preview('=-SUM(LEFT,-2.5)/2+1E-3'), '-1.249');
      expect(preview('=SUM(1+PRODUCT(A1:B1),MAX(2,3))'), '10');
      expect(preview('=A1/(B1-3)'), isNull);
      expect(preview('=A1+B1 wonky'), isNull);
      expect(preview('=A1+(B1'), isNull);
      expect(preview('=${'(' * 80}1${')' * 80}'), isNull);
    },
  );

  test(
    'powers, percentages and semicolon lists calculate and survive DOCX',
    () {
      final table = WmlTable(
        grid: [90, 90, 90],
        rows: [
          WmlTableRow(cells: [_cell('2'), _cell('200'), _cell('')]),
        ],
      );
      String? preview(String code) =>
          WordTableFormulas.preview(table, 0, 2, code);
      expect(preview('=A1^3+10%*B1'), '28');
      expect(preview('=SUM(A1;B1;50%)'), '202.5');
      expect(preview('=2^3^2'), '512');
      expect(preview('=2^-2'), '0.25');
      expect(preview('=(-2)^2'), '4');
      expect(preview('=9^(1/2)'), '3');
      expect(preview('=(-2)^0.5'), isNull);
      expect(preview('=SUM(A1;B1;)'), isNull);
      expect(preview('=${'1^' * 100}1'), isNull);

      final run =
          _paragraph(table.rows.single.cells.last).inlines.single as WmlRun;
      run.fieldInstruction = '=A1^3+10%*B1';
      final original = _document(table);
      expect(WordTableFormulas.refresh(original), isTrue);
      final bytes = WordSerializer().writeBytes(original);
      final reopened = WordDeserializer().readBytes(bytes);
      final result = WordTableFormulas.field(
        _table(reopened).rows.single.cells.last,
      );
      expect(result?.fieldInstruction, '=A1^3+10%*B1');
      expect(result?.text, '28');
      if (Platform.environment['CRISP_WRITER_POWER_FIXTURE'] case final path?) {
        File(path).writeAsBytesSync(bytes);
      }
    },
  );

  test('comparisons and IF evaluate only the selected result', () async {
    final table = WmlTable(
      grid: [90, 90, 90],
      rows: [
        WmlTableRow(cells: [_cell('4'), _cell('3'), _cell('')]),
      ],
    );
    String? preview(String code) =>
        WordTableFormulas.preview(table, 0, 2, code);
    expect(preview('=A1+2>=B1*2'), '1');
    expect(preview('=A1<=B1'), '0');
    expect(preview('=A1<>B1'), '1');
    expect(preview('=A1=B1'), '0');
    expect(preview('=IF(A1>B1;IF(FALSE;1/0;9);SUM(C1:C1))'), '9');
    expect(preview('=IF(0,C1,7)'), '7');
    expect(preview('=IF(TRUE(),7,A1/0)'), '7');
    expect(preview('=IF(FALSE(),7,A1/0)'), isNull);
    expect(preview('=IF(1,7,BOGUS())'), isNull);
    expect(preview('=IF(1,7)'), isNull);
    expect(preview('=1<2<3'), isNull);

    const instruction = '=IF(A1>B1,1,0)';
    final run =
        _paragraph(table.rows.single.cells.last).inlines.single as WmlRun;
    run.fieldInstruction = instruction;
    final doc = _document(table);
    expect(WordTableFormulas.refresh(doc), isTrue);
    final bytes = WordSerializer().writeBytes(doc);
    final reopened = WordDeserializer().readBytes(bytes);
    final saved = WordTableFormulas.field(
      _table(reopened).rows.single.cells.last,
    );
    expect(saved?.fieldInstruction, instruction);
    expect(saved?.text, '1');
    final odt = await OdtDocumentReader.readBytes(
      OdtDocumentWriter.writeBytes(doc),
    );
    final odtCell = _table(odt).rows.single.cells.last;
    expect(WordTableFormulas.field(odtCell), isNull);
    expect(_paragraph(odtCell).text, '1');
    _paragraph(_table(reopened).rows.single.cells.first).inlines = [
      WmlRun(text: '2'),
    ];
    expect(WordTableFormulas.refresh(reopened), isTrue);
    expect(saved?.text, '0');
    if (Platform.environment['CRISP_WRITER_CONDITIONAL_FIXTURE']
        case final path?) {
      File(path).writeAsBytesSync(bytes);
      File('$path.pdf').writeAsBytesSync(OfficePdfExport.word(doc));
    }
  });

  test('scalar arithmetic and logical functions preserve their DOCX codes', () {
    final table = WmlTable(
      grid: [90, 90, 130],
      rows: [
        WmlTableRow(cells: [_cell('-2.6'), _cell('3'), _cell('')]),
      ],
    );
    String? preview(String code) =>
        WordTableFormulas.preview(table, 0, 2, code);
    expect(preview('=ABS(A1)+SIGN(A1)+INT(A1)'), '-0.4');
    expect(preview('=INT(-2.6)'), '-2');
    expect(preview('=SIGN(0)'), '0');
    expect(preview('=NOT(0)'), '1');
    expect(preview('=AND(A1<0,OR(B1=3,NOT(TRUE)))'), '1');
    expect(preview('=OR(A1=B1;ABS(A1)>3)'), '0');
    expect(preview('=AND(0,1/0)'), isNull);
    expect(preview('=OR(1,1/0)'), isNull);
    expect(preview('=IF(FALSE,AND(C1,1),3)'), '3');
    expect(preview('=AND(1)'), isNull);
    expect(preview('=SIGN(1,2)'), isNull);
    const instruction = '=IF(AND(A1<0,NOT(B1<3)),ABS(A1),0)';
    final result = _paragraph(table.rows.single.cells.last);
    (result.inlines.single as WmlRun).fieldInstruction = instruction;
    final doc = _document(table);
    expect(WordTableFormulas.refresh(doc), isTrue);
    final saved = WordDeserializer().readBytes(
      WordSerializer().writeBytes(doc),
    );
    final formula = WordTableFormulas.field(
      _table(saved).rows.single.cells.last,
    );
    expect(formula?.fieldInstruction, instruction);
    expect(formula?.text, '2.6');
  });

  test(
    'DOCX separators and localized pictures drive evaluation and save',
    () async {
      final table = WmlTable(
        grid: [90, 90, 90, 90],
        rows: [
          WmlTableRow(
            cells: [
              _cell('1.234,50'),
              _cell('2,5'),
              _cell('0', code: r'=SUM(A1;B1;0,125) \# "#.##0,00"'),
              _cell('0', code: '=C1-A1-B1'),
            ],
          ),
        ],
      );
      final doc = _document(table)
        ..fieldNumberSeparators = (decimal: ',', list: ';');
      expect(WordTableFormulas.refresh(doc), isTrue);
      expect(_paragraph(table.rows.single.cells[2]).text, '1.237,13');
      expect(_paragraph(table.rows.single.cells[3]).text, '0,125');

      final bytes = WordSerializer().writeBytes(doc);
      final imported = WordDeserializer().readBytes(bytes);
      expect(imported.fieldNumberSeparators, (decimal: ',', list: ';'));
      final importedTable = _table(imported);
      final cells = importedTable.rows.single.cells;
      expect(
        WordTableFormulas.preview(
          importedTable,
          0,
          2,
          '=SUM(2,5)',
          separators: imported.fieldNumberSeparators,
        ),
        '2,5',
      );
      expect(
        WordTableFormulas.preview(
          importedTable,
          0,
          2,
          '=AND(1,0)',
          separators: imported.fieldNumberSeparators,
        ),
        isNull,
      );
      expect(WordTableFormulas.preview(importedTable, 0, 2, '=SUM(2,5)'), '7');
      expect(WordTableFormulas.preview(importedTable, 0, 2, '=2,5+1'), '3,5');
      expect(
        WordTableFormulas.field(cells[2])?.fieldInstruction,
        r'=SUM(A1;B1;0,125) \# "#.##0,00"',
      );
      _paragraph(cells.first).inlines = [WmlRun(text: '2.000,25')];
      expect(WordTableFormulas.refresh(imported), isTrue);
      expect(_paragraph(cells[2]).text, '2.002,88');
      expect(_paragraph(cells[3]).text, '0,125');
      final reopened = WordDeserializer().readBytes(
        WordSerializer().writeBytes(imported),
      );
      expect(reopened.fieldNumberSeparators, imported.fieldNumberSeparators);
      expect(WordTableFormulas.refresh(reopened), isFalse);
      final odt = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(imported),
      );
      final exported = _table(odt).rows.single.cells;
      expect(_paragraph(exported[2]).text, '2.002,88');
      expect(WordTableFormulas.field(exported[3]), isNull);
    },
  );

  test('ROUND, MOD and optional digits recalculate through DOCX', () {
    final table = WmlTable(
      grid: [80, 90, 80],
      rows: [
        WmlTableRow(cells: [_cell('7'), _cell('3'), _cell('')]),
      ],
    );
    String? preview(String code) =>
        WordTableFormulas.preview(table, 0, 2, code);
    for (final (code, expected) in [
      ('=ROUND(123.456,2)', '123.46'),
      ('=ROUND(1.005,2)', '1.01'),
      ('=ROUND(-2.5,0)', '-3'),
      ('=ROUND(125,-1)', '130'),
      ('=ROUND(-125,-1)', '-130'),
      ('=ROUND(125,-1.5)', '130'),
      ('=ROUND(1.2345,1.5)', '1.2'),
      ('=ROUND(9.5E-12,12)', '1e-11'),
      ('=MOD(A1,B1)', '1'),
      ('=MOD(B1,A1)', '3'),
      ('=MOD(-7,3)', '-1'),
      ('=MOD(7,-3)', '1'),
      ('=MOD(7.5,2)', '1.5'),
      (r'=1.20 \# "000.##"', '001.2 '),
      (r'=4 \# "0.##"', '4.  '),
      (r'=12.345 \# "000,##"', '012,35'),
    ]) {
      expect(preview(code), expected, reason: code);
    }
    for (final code in ['=ROUND(1)', '=MOD(7,0)']) {
      expect(preview(code), isNull, reason: code);
    }
    expect(
      WordTableFormulas.preview(
        table,
        0,
        2,
        '=ROUND(1,005;2)',
        separators: (decimal: ',', list: ';'),
      ),
      '1,01',
    );
    const code = r'=ROUND(A1/B1,2)+MOD(A1,B1) \# "000.##"';
    final result = _paragraph(table.rows.single.cells.last);
    (result.inlines.single as WmlRun).fieldInstruction = code;
    final document = _document(table);
    expect(WordTableFormulas.refresh(document), isTrue);
    final reopened = WordDeserializer().readBytes(
      WordSerializer().writeBytes(document),
    );
    final cells = _table(reopened).rows.single.cells;
    final saved = WordTableFormulas.field(cells.last)!;
    expect(saved.fieldInstruction, code);
    expect(saved.text, '003.33');
    (_paragraph(cells.first).inlines.single as WmlRun).text = '8';
    expect(WordTableFormulas.refresh(reopened), isTrue);
    expect(saved.text, '004.67');
  });

  test(
    'currency pictures preserve signed rendering and numeric dependencies',
    () {
      const code = r'=A1 \# "$#,##0.00"';
      final rows = [
        WmlTableRow(
          cells: [
            _cell('-1234.5'),
            _cell('0', code: code),
            _cell('0', code: '=B1*2'),
            _cell(''),
          ],
        ),
      ];
      final table = WmlTable(grid: [90, 90, 90, 90], rows: rows);
      final doc = _document(table);
      String? preview(String code) =>
          WordTableFormulas.preview(table, 0, 3, code);
      expect(WordTableFormulas.refresh(doc), isTrue);
      expect(_paragraph(rows.single.cells[1]).text, r'$-1,234.50');
      expect(_paragraph(rows.single.cells[2]).text, '-2469');
      expect(preview(r'=1234.5 \# "#.##0,00 €"'), '1.234,50 €');
      expect(preview(r'=-1.2 \# "£000,##"'), '£-001,2 ');
      expect(preview(r'=2 \# "¥000"'), '¥002');
      expect(preview(r'=2 \# "$0.00¥"'), isNull);
      expect(preview(r'=2 \# "$0.0%"'), isNull);
      final opened = _table(
        WordDeserializer().readBytes(WordSerializer().writeBytes(doc)),
      );
      expect(
        WordTableFormulas.field(opened.rows.single.cells[1])?.fieldInstruction,
        code,
      );
      expect(_paragraph(opened.rows.single.cells[1]).text, r'$-1,234.50');
    },
  );

  test(
    'whole row and column operands skip the result and preserve A1 addresses',
    () {
      final table = WmlTable(
        grid: [80, 80, 80],
        rows: [
          WmlTableRow(cells: [_cell('2'), _cell('3'), _cell('5')]),
          WmlTableRow(cells: [_cell('7'), _cell(''), _cell('11')]),
          WmlTableRow(cells: [_cell('13'), _cell('17'), _cell('19')]),
        ],
      );
      String? preview(String code) =>
          WordTableFormulas.preview(table, 1, 1, code);
      expect(preview('=SUM(R)'), '18');
      expect(preview('=SUM(C)'), '20');
      expect(preview('=SUM(R,C)'), '38');
      expect(preview('=COUNT(C)'), '2');
      expect(preview('=SUM(C1)'), '5');
      expect(preview('=SUM(R1C1:R1C3)'), '10');
      expect(preview('=SUM(C2)'), '11');
    },
  );

  test('numeric pictures survive DOCX while references use full precision', () {
    final formatted = _cell('0', code: r'=A1/3 \# "#,##0.00" \* MERGEFORMAT');
    final dependent = _cell('0', code: '=B1*3');
    final table = WmlTable(
      grid: [90, 90, 90],
      rows: [
        WmlTableRow(cells: [_cell('4000'), formatted, dependent]),
      ],
    );
    final document = _document(table);
    expect(WordTableFormulas.refresh(document), isTrue);
    expect(_paragraph(formatted).text, '1,333.33');
    expect(_paragraph(dependent).text, '4000');
    final bytes = WordSerializer().writeBytes(document);
    final reopened = WordDeserializer().readBytes(bytes);
    if (Platform.environment['CRISP_WRITER_ARITHMETIC_FIXTURE']
        case final path?) {
      File(path).writeAsBytesSync(bytes);
    }
    final stored = _table(reopened).rows.single.cells;
    expect(
      WordTableFormulas.field(stored[1])?.fieldInstruction,
      r'=A1/3 \# "#,##0.00" \* MERGEFORMAT',
    );
    expect(_paragraph(stored[1]).text, '1,333.33');
    expect(_paragraph(stored[2]).text, '4000');
    final output = _cell('');
    final percent = WmlTable(
      rows: [
        WmlTableRow(cells: [output]),
      ],
    );
    expect(
      WordTableFormulas.preview(percent, 0, 0, r'=1/4 \# "0.0%"'),
      '25.0%',
    );
    expect(WordTableFormulas.preview(percent, 0, 0, r'=1 \# "0.00x"'), isNull);
  });

  test(
    'logical references resolve horizontal and vertical merges once per range',
    () {
      final master = _cell('3')
        ..gridSpan = 2
        ..vMerge = WmlVMerge.restart;
      final continuation = _cell('99')
        ..gridSpan = 2
        ..vMerge = WmlVMerge.cont;
      final range = _cell('0', code: '=SUM(A1:B2)');
      final table = WmlTable(
        grid: [80, 80, 80],
        rows: [
          WmlTableRow(cells: [master, _cell('4')]),
          WmlTableRow(cells: [continuation, range]),
          WmlTableRow(cells: [_cell(''), _cell(''), _cell('')]),
        ],
      );
      final doc = _document(table);
      expect(WordTableFormulas.refresh(doc), isTrue);
      expect(_paragraph(range).text, '3');
      expect(WordTableFormulas.preview(table, 2, 0, '=B2'), '3');
      expect(WordTableFormulas.preview(table, 2, 1, '=SUM(ABOVE)'), '3');
      expect(WordTableFormulas.preview(table, 2, 2, '=SUM(A1,B1,ABOVE)'), '13');
      expect(WordTableFormulas.canEdit(table, 1, 0), isFalse);
      final mergedFormula = _cell('')
        ..gridSpan = 2
        ..vMerge = WmlVMerge.restart;
      final covered = _cell('')
        ..gridSpan = 2
        ..vMerge = WmlVMerge.cont;
      final relative = WmlTable(
        grid: [50, 50, 50],
        rows: [
          WmlTableRow(cells: [mergedFormula, _cell('8')]),
          WmlTableRow(cells: [covered, _cell('9')]),
          WmlTableRow(cells: [_cell('2'), _cell('1'), _cell('3')]),
        ],
      );
      expect(
        WordTableFormulas.preview(relative, 0, 0, '=SUM(RIGHT,BELOW)'),
        '10',
      );
      expect(WordTableFormulas.preview(relative, 0, 0, '=SUM(B2)'), isNull);
      expect(WordTableFormulas.preview(relative, 0, 0, '=SUM(C)'), '2');
      expect(WordTableFormulas.preview(relative, 0, 0, '=SUM(R)'), '8');
      expect(WordTableFormulas.preview(table, 1, 1, '=SUM(R)'), '3');
    },
  );
}
