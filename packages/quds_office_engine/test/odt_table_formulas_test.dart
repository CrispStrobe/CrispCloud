import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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

WmlRun _run(WmlTable table, int row, int column) =>
    (table.rows[row].cells[column].blocks.single as WmlParagraph).inlines.single
        as WmlRun;

WmlTable _table(WmlDocument document) =>
    document.sections.single.blocks.whereType<WmlTable>().single;

WmlDocument _fixture() => WmlDocument(
  sections: [
    WmlSection(
      blocks: [
        WmlTable(
          grid: [100, 100, 100, 100],
          rows: [
            WmlTableRow(
              cells: [
                _cell('4'),
                _cell('3'),
                _cell('0', code: '=PRODUCT(LEFT)'),
                _cell('0', code: '=SUM(A1:C1,2)'),
              ],
            ),
            WmlTableRow(
              cells: [
                _cell('0', code: '=(A1+B1)*2'),
                _cell('0', code: '=AVERAGE(A1:B1)'),
                _cell('0', code: '=SUM(ABOVE)'),
                _cell('77', code: '=99', locked: true),
              ],
            ),
          ],
        ),
      ],
    ),
  ],
);

String _content(Uint8List bytes) =>
    utf8.decode(ZipReader.fromBytes(bytes).read('content.xml'));

Uint8List _change(Uint8List original, String Function(String) transform) {
  final before = ZipReader.fromBytes(original);
  final after = ZipWriter();
  for (final name in before.fileNames) {
    final data = before.read(name);
    after.addFile(
      name,
      name == 'content.xml' ? utf8.encode(transform(utf8.decode(data))) : data,
      store: name == 'mimetype',
    );
  }
  return after.close();
}

void main() {
  if (Platform.environment['CRISP_LIBREOFFICE_ODT_NESTED_FORMULA_RESULT']
      case final path?) {
    test('Writer resaves nested logic and a native square root', () async {
      final doc = await OdtDocumentReader.readBytes(
        File(path).readAsBytesSync(),
      );
      final table = _table(doc);
      expect(_run(table, 0, 4).text, '5');
      _run(table, 0, 0).text = '9';
      expect(WordTableFormulas.refresh(doc), isTrue);
      expect(_run(table, 0, 4).text, '3');
    });
  }

  if (Platform.environment['CRISP_LIBREOFFICE_ODT_MERGE_LOGIC_RESULT']
      case final path?) {
    test(
      'Writer resaves Boolean formulas and the opener of a vertical merge',
      () async {
        final doc = await OdtDocumentReader.readBytes(
          File(path).readAsBytesSync(),
        );
        final table = _table(doc);
        expect(_run(table, 0, 0).text, '9');
        expect(_run(table, 1, 3).text, '19');
        _run(table, 0, 1).text = '4';
        expect(WordTableFormulas.refresh(doc), isTrue);
        expect(_run(table, 1, 3).text, '10');
      },
    );
  }

  if (Platform.environment['CRISP_LIBREOFFICE_ODT_HORIZONTAL_FORMULA_RESULT']
      case final path?) {
    test(
      'Writer resaves editable formulas in and beside horizontal merges',
      () async {
        final doc = await OdtDocumentReader.readBytes(
          File(path).readAsBytesSync(),
        );
        final table = _table(doc);
        expect(_run(table, 1, 2).text, '96');
        _run(table, 0, 1).text = '15';
        expect(WordTableFormulas.refresh(doc), isTrue);
        expect(_run(table, 1, 2).text, '66');
      },
    );
  }

  if (Platform.environment['CRISP_LIBREOFFICE_ODT_WIDE_FORMULA_RESULT']
      case final path?) {
    test('Writer resaves case-sensitive box names after column Z', () async {
      final doc = await OdtDocumentReader.readBytes(
        File(path).readAsBytesSync(),
      );
      final table = _table(doc);
      expect(_run(table, 0, 28).text, '84');
      expect(_run(table, 0, 29).fieldInstruction, '=SUM(Z1:AB1)');
      _run(table, 0, 26).text = '25';
      expect(WordTableFormulas.refresh(doc), isTrue);
      expect(_run(table, 0, 28).text, '79');
      expect(_run(table, 0, 29).text, '79');
    });
  }

  if (Platform.environment['CRISP_LIBREOFFICE_ODT_VERT_FORMULA_RESULT']
      case final path?) {
    test('Writer resaves editable formulas beside a vertical merge', () async {
      final doc = await OdtDocumentReader.readBytes(
        File(path).readAsBytesSync(),
      );
      final table = _table(doc);
      expect(table.rows[1].cells.first.vMerge, WmlVMerge.cont);
      expect(_run(table, 0, 2).text, '12');
      expect(_run(table, 1, 2).text, '16');
      expect(_run(table, 1, 4).text, '28');
      _run(table, 1, 1).text = '6';
      expect(WordTableFormulas.refresh(doc), isTrue);
      expect(_run(table, 1, 4).text, '22');
    });
  }

  if (Platform.environment['CRISP_LIBREOFFICE_ODT_SQRT_RESULT']
      case final path?) {
    test('Writer resaves editable square roots', () async {
      final doc = await OdtDocumentReader.readBytes(
        File(path).readAsBytesSync(),
      );
      final table = _table(doc);
      expect(_run(table, 0, 2).text, '5');
      expect(_run(table, 0, 2).fieldInstruction, '=(A1)^0.5');
      _run(table, 0, 0).text = '49';
      expect(WordTableFormulas.refresh(doc), isTrue);
      expect(_run(table, 0, 2).text, '7');
    });
  }

  if (Platform.environment['CRISP_LIBREOFFICE_ODT_COMPARE_RESULT']
      case final path?) {
    test('Writer resaves editable comparisons', () async {
      final doc = await OdtDocumentReader.readBytes(
        File(path).readAsBytesSync(),
      );
      final table = _table(doc);
      expect(_run(table, 0, 2).text, '0');
      expect(_run(table, 0, 2).fieldInstruction, '=(A1 + 2)<(B1 * 3)');
      _run(table, 0, 0).text = '2';
      expect(WordTableFormulas.refresh(doc), isTrue);
      expect(_run(table, 0, 2).text, '1');
      expect(_run(table, 0, 3).text, '8');
    });
  }

  test('numeric comparisons preserve precedence and remain editable', () async {
    final doc = _fixture();
    final table = _table(doc);
    final cases = [
      ('=A1+2<B1*3', 'L', '1', '0'),
      ('=A1+2<=B1*3', 'LEQ', '1', '0'),
      ('=A1+2>B1*3', 'G', '0', '1'),
      ('=A1+2>=B1*3', 'GEQ', '0', '1'),
      ('=A1+2=B1*2', 'EQ', '1', '0'),
      ('=A1+2<>B1*2', 'NEQ', '0', '1'),
    ];
    for (final (code, operator, before, after) in cases) {
      _run(table, 0, 2).fieldInstruction = code;
      WordTableFormulas.refresh(doc);
      final bytes = OdtDocumentWriter.writeBytes(doc);
      expect(_content(bytes), contains(' ) $operator ( '));
      final opened = await OdtDocumentReader.readBytes(bytes);
      final saved = _table(opened);
      expect(_run(saved, 0, 2).fieldInstruction, isNotNull);
      expect(_run(saved, 0, 2).text, before);
      _run(saved, 0, 0).text = '10';
      expect(WordTableFormulas.refresh(opened), isTrue);
      expect(_run(saved, 0, 2).text, after);
      if (Platform.environment['CRISP_WRITER_ODT_COMPARE_FIXTURE']
          case final path? when operator == 'L') {
        File(path).writeAsBytesSync(bytes);
      }
    }
  });

  test('unmerged addresses stay editable beside vertical merges', () async {
    final table = WmlTable(
      grid: [80, 80, 80, 80, 80],
      rows: [
        WmlTableRow(
          cells: [
            _cell('12')..vMerge = WmlVMerge.restart,
            _cell('4'),
            _cell('0', code: '=B1+B2'),
            _cell('0', code: '=A2*2'),
            _cell('0', code: '=D1+1'),
          ],
        ),
        WmlTableRow(
          cells: [
            _cell('')..vMerge = WmlVMerge.cont,
            _cell('5'),
            _cell('0', code: '=B2*2'),
            _cell('0', code: '=SUM(A1:B2)'),
            _cell('0', code: '=C1+C2'),
          ],
        ),
      ],
    );
    final doc = WmlDocument(
      sections: [
        WmlSection(blocks: [table]),
      ],
    );
    expect(WordTableFormulas.refresh(doc), isTrue);
    final bytes = OdtDocumentWriter.writeBytes(doc);
    final xml = _content(bytes);
    expect('table:formula='.allMatches(xml), hasLength(5));
    expect(xml, contains('&lt;A1&gt; * 2'));
    expect(xml, contains('table:number-rows-spanned="2"'));
    if (Platform.environment['CRISP_WRITER_ODT_VERT_FORMULA_FIXTURE']
        case final path?) {
      File(path).writeAsBytesSync(bytes);
    }

    final reopened = await OdtDocumentReader.readBytes(bytes);
    final saved = _table(reopened);
    expect(saved.rows[0].cells.first.vMerge, WmlVMerge.restart);
    expect(saved.rows[1].cells.first.vMerge, WmlVMerge.cont);
    expect(_run(saved, 0, 3).fieldInstruction, '=A1 * 2');
    expect(_run(saved, 0, 4).fieldInstruction, '=D1 + 1');
    expect(_run(saved, 1, 3).fieldInstruction, isNull);
    expect(_run(saved, 1, 3).text, '21');
    _run(saved, 1, 1).text = '8';
    expect(WordTableFormulas.refresh(reopened), isTrue);
    expect(_run(saved, 0, 2).text, '12');
    expect(_run(saved, 1, 2).text, '16');
    expect(_run(saved, 1, 4).text, '28');
    for (final reference in ['&lt;A2&gt; * 2', 'SUM ( &lt;B1:B2&gt; )']) {
      await expectLater(
        OdtDocumentReader.readBytes(
          _change(
            bytes,
            (xml) => xml.replaceFirst('&lt;B2&gt; * 2', reference),
          ),
        ),
        throwsUnsupportedError,
      );
    }
  });

  test(
    'vertical merge owners and Boolean fields stay active through DOCX and ODT',
    () async {
      final table = WmlTable(
        grid: [80, 80, 80, 80],
        rows: [
          WmlTableRow(
            cells: [
              _cell('0', code: '=B1+1')..vMerge = WmlVMerge.restart,
              _cell('5'),
              _cell('0', code: '=A2*2'),
              _cell('0', code: '=AND(A1>5,B1<8)'),
            ],
          ),
          WmlTableRow(
            cells: [
              _cell('')..vMerge = WmlVMerge.cont,
              _cell('0', code: '=OR(B1=5;A2>10)'),
              _cell('0', code: '=NOT((A2<=8))'),
              _cell('0', code: '=C1+B2+C2'),
            ],
          ),
        ],
      );
      final doc = WmlDocument(
        sections: [
          WmlSection(blocks: [table]),
        ],
      );
      expect(WordTableFormulas.refresh(doc), isTrue);
      final ordinary = OdtDocumentWriter.writeBytes(doc);
      for (final bytes in [
        ordinary,
        OdtDocumentWriter.writeEditableZoteroBytes(doc),
      ]) {
        final xml = _content(bytes);
        expect('table:formula='.allMatches(xml), hasLength(6));
        expect(xml, contains('&lt;A1&gt; * 2'));
        expect(xml, isNot(contains('&lt;A2&gt;')));
        expect(xml, contains(' AND '));
        expect(xml, contains(' OR '));
        expect(xml, contains('NOT ('));
        final imported = await OdtDocumentReader.readBytes(bytes);
        final word = WordDeserializer().readBytes(
          WordSerializer().writeBytes(imported),
        );
        final native = _table(word);
        expect(_run(native, 0, 0).fieldInstruction, '=B1 + 1');
        expect(_run(native, 0, 3).text, '1');
        expect(_run(native, 1, 3).text, '13');
        _run(native, 0, 1).text = '8';
        expect(WordTableFormulas.refresh(word), isTrue);
        expect(_run(native, 0, 3).text, '0');
        expect(_run(native, 1, 3).text, '19');
      }
      if (Platform.environment['CRISP_WRITER_ODT_MERGE_LOGIC_FIXTURE']
          case final path?) {
        File(path).writeAsBytesSync(ordinary);
      }
      _run(table, 0, 0).fieldInstruction = r'=B1+1 \# "0"';
      final sharedStyle = _change(OdtDocumentWriter.writeBytes(doc), (xml) {
        final ownerStyle = RegExp(
          r'table:number-rows-spanned="2" table:style-name="([^"]+)"',
        ).firstMatch(xml)![1]!;
        return xml.replaceFirst(
          RegExp(r'<table:covered-table-cell[^>]*/>'),
          '<table:covered-table-cell table:style-name="$ownerStyle"/>',
        );
      });
      final withCoveredStyle = _table(
        await OdtDocumentReader.readBytes(sharedStyle),
      );
      expect(_run(withCoveredStyle, 0, 0).fieldInstruction, r'=B1 + 1 \# "0"');
      expect(withCoveredStyle.rows[1].cells.first.vMerge, WmlVMerge.cont);
    },
  );

  test(
    'Writer Boolean imports handle grouped operands and bound their syntax',
    () {
      expect(WordTableOdtFormulas.importExpression('0 or 1'), '=OR(0,1)');
      expect(WordTableOdtFormulas.importExpression('NOT <A1>'), '=NOT(A1)');
      expect(
        WordTableOdtFormulas.importExpression('( <A1> + 2 G 3 ) and 1'),
        isNull,
      );
      expect(WordTableOdtFormulas.importExpression('1 AND 2 OR 0'), isNull);
      expect(
        WordTableOdtFormulas.importExpression('NOT ( ( 1 AND 2 ) OR 0 )'),
        '=NOT(OR(AND(1,2),0))',
      );
      expect(
        WordTableOdtFormulas.importExpression('NOT ( SQRT ( <A1> ) )'),
        '=NOT((A1)^0.5)',
      );
      final deep = '${'NOT ( ' * 34}0${' )' * 34}';
      expect(WordTableOdtFormulas.importExpression(deep), isNull);
    },
  );

  test(
    'horizontal spans translate Writer box names and retain live fields',
    () async {
      final table = WmlTable(
        grid: [70, 70, 70, 70, 70],
        rows: [
          WmlTableRow(
            cells: [
              _cell('10')..gridSpan = 2,
              _cell('20'),
              _cell('0', code: '=B1+C1'),
              _cell('0', code: '=SUM(C1:D1)'),
            ],
          ),
          WmlTableRow(
            cells: [
              _cell('0', code: '=D1*2'),
              _cell('0', code: '=C1+1')..gridSpan = 2,
              _cell('0', code: '=C2+A2'),
              _cell('0', code: '=E1+1'),
            ],
          ),
        ],
      );
      final doc = WmlDocument(
        sections: [
          WmlSection(blocks: [table]),
        ],
      );
      expect(WordTableFormulas.refresh(doc), isTrue);
      final bytes = OdtDocumentWriter.writeBytes(doc);
      for (final serialized in [
        bytes,
        OdtDocumentWriter.writeEditableZoteroBytes(doc),
      ]) {
        final xml = _content(serialized);
        expect('table:formula='.allMatches(xml), hasLength(4));
        expect(xml, contains('&lt;A1&gt; + &lt;B1&gt;'));
        expect(xml, contains('&lt;C1&gt; * 2'));
        expect(xml, contains('&lt;B2&gt; + &lt;A2&gt;'));
        final saved = await OdtDocumentReader.readBytes(serialized);
        final reopened = WordDeserializer().readBytes(
          WordSerializer().writeBytes(saved),
        );
        final native = _table(reopened);
        expect(native.rows[1].cells[1].gridSpan, 2);
        expect(_run(native, 0, 3).fieldInstruction, isNull);
        expect(_run(native, 1, 3).fieldInstruction, isNull);
        expect(_run(native, 1, 2).text, '81');
        _run(native, 0, 1).text = '25';
        expect(WordTableFormulas.refresh(reopened), isTrue);
        expect(_run(native, 1, 2).text, '96');
        expect(_run(native, 1, 3).text, '51');
      }
      await expectLater(
        OdtDocumentReader.readBytes(
          _change(
            bytes,
            (xml) => xml.replaceFirst('&lt;C1&gt; * 2', '&lt;E1&gt; * 2'),
          ),
        ),
        throwsUnsupportedError,
      );
      _run(table, 1, 1).fieldInstruction = r'=C1+1 \# "0"';
      final formatted = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(doc),
      );
      expect(_run(_table(formatted), 1, 1).fieldInstruction, r'=C1 + 1 \# "0"');
      if (Platform.environment['CRISP_WRITER_ODT_HORIZONTAL_FORMULA_FIXTURE']
          case final path?) {
        File(path).writeAsBytesSync(bytes);
      }
    },
  );

  test('Writer columns Z, a and b map to Word columns Z, AA and AB', () async {
    final table = WmlTable(
      grid: List.filled(30, 17),
      properties: WmlTableProps(cellMargin: 0),
      rows: [
        WmlTableRow(
          cells: [
            for (var index = 1; index <= 28; index++) _cell('$index'),
            _cell('0', code: '=Z1+AA1+AB1'),
            _cell('0', code: '=SUM(Z1:AB1)'),
          ],
        ),
      ],
    );
    final doc = WmlDocument(
      sections: [
        WmlSection(blocks: [table]),
      ],
    );
    expect(WordTableFormulas.refresh(doc), isTrue);
    final bytes = OdtDocumentWriter.writeBytes(doc);
    final xml = _content(bytes);
    expect(xml, contains('&lt;Z1&gt; + &lt;a1&gt; + &lt;b1&gt;'));
    expect(xml, contains('&lt;Z1:b1&gt;'));
    final reopened = await OdtDocumentReader.readBytes(bytes);
    final native = _table(reopened);
    expect(_run(native, 0, 28).fieldInstruction, '=Z1 + AA1 + AB1');
    expect(_run(native, 0, 29).fieldInstruction, '=SUM(Z1:AB1)');
    _run(native, 0, 26).text = '30';
    expect(WordTableFormulas.refresh(reopened), isTrue);
    expect(_run(native, 0, 28).text, '84');
    expect(_run(native, 0, 29).text, '84');
    if (Platform.environment['CRISP_WRITER_ODT_WIDE_FORMULA_FIXTURE']
        case final path?) {
      File(path).writeAsBytesSync(bytes);
    }
  });

  test(
    'nested Boolean and square-root fields stay editable in DOCX and ODT',
    () async {
      final table = WmlTable(
        grid: [80, 80, 80, 80, 80],
        rows: [
          WmlTableRow(
            cells: [
              _cell('4'),
              _cell('3'),
              _cell('0', code: '=AND(OR(A1>8,B1=3),NOT(A1>8))'),
              _cell('0', code: '=(A1+0)^0.5'),
              _cell('0', code: '=C1+D1'),
            ],
          ),
        ],
      );
      final doc = WmlDocument(
        sections: [
          WmlSection(blocks: [table]),
        ],
      );
      expect(WordTableFormulas.refresh(doc), isTrue);
      final ordinary = OdtDocumentWriter.writeBytes(doc);
      for (final bytes in [
        ordinary,
        OdtDocumentWriter.writeEditableZoteroBytes(doc),
      ]) {
        final xml = _content(bytes);
        expect('table:formula='.allMatches(xml), hasLength(3));
        expect(xml, contains(' ) OR ( '));
        expect(xml, contains(' ) AND ( NOT ( '));
        expect(xml, contains('SQRT ( &lt;A1&gt; + 0 )'));
        final imported = await OdtDocumentReader.readBytes(bytes);
        final reopened = WordDeserializer().readBytes(
          WordSerializer().writeBytes(imported),
        );
        final native = _table(reopened);
        expect(_run(native, 0, 4).text, '3');
        _run(native, 0, 0).text = '25';
        expect(WordTableFormulas.refresh(reopened), isTrue);
        expect(_run(native, 0, 4).text, '5');
      }
      if (Platform.environment['CRISP_WRITER_ODT_NESTED_FORMULA_FIXTURE']
          case final path?) {
        File(path).writeAsBytesSync(ordinary);
      }
    },
  );

  test('Writer square-root syntax imports as a native power field', () async {
    final doc = _fixture();
    final table = _table(doc);
    _run(table, 0, 2).fieldInstruction = '=B1+1';
    WordTableFormulas.refresh(doc);
    final bytes = OdtDocumentWriter.writeBytes(doc);
    const powerSource = '&lt;B1&gt; + 1';
    expect(_content(bytes), contains(powerSource));
    for (final (source, expected) in [
      ('SQRT 16', '=(16)^0.5'),
      ('SQRT &lt;A1&gt;', '=(A1)^0.5'),
      ('SQRT ( &lt;A1&gt; + &lt;B1&gt; + 9 )', '=(A1 + B1 + 9)^0.5'),
    ]) {
      final changed = _change(
        bytes,
        (xml) => xml.replaceFirst(powerSource, source),
      );
      final opened = await OdtDocumentReader.readBytes(changed);
      final candidate = _run(_table(opened), 0, 2);
      expect(candidate.fieldInstruction, expected);
      _run(_table(opened), 0, 0).text = '25';
      expect(WordTableFormulas.refresh(opened), isTrue);
      expect(candidate.text, switch (source) {
        'SQRT 16' => '4',
        'SQRT &lt;A1&gt;' => '5',
        _ => '6.08276253029822',
      });
      final saved = WordDeserializer().readBytes(
        WordSerializer().writeBytes(opened),
      );
      expect(_run(_table(saved), 0, 2).fieldInstruction, expected);
    }
    if (Platform.environment['CRISP_WRITER_ODT_SQRT_FIXTURE']
        case final path?) {
      _run(table, 0, 2).fieldInstruction = '=A1^0.5';
      expect(WordTableFormulas.refresh(doc), isTrue);
      final exported = OdtDocumentWriter.writeBytes(doc);
      expect(_content(exported), contains('SQRT ( &lt;A1&gt; )'));
      File(path).writeAsBytesSync(exported);
    }
  });

  if (Platform.environment['CRISP_LIBREOFFICE_ODT_FORMULA_RESULT']
      case final path?) {
    test(
      'LibreOffice-resaved table remains editable after ODT import',
      () async {
        final document = await OdtDocumentReader.readBytes(
          File(path).readAsBytesSync(),
        );
        final table = _table(document);
        expect(_run(table, 0, 2).fieldInstruction, '=PRODUCT(A1:B1)');
        expect(_run(table, 0, 2).text, '24');
        _run(table, 0, 0).text = '4';
        expect(WordTableFormulas.refresh(document), isTrue);
        expect(_run(table, 0, 2).text, '12');
        expect(_run(table, 0, 3).text, '21');
      },
    );
  }

  if (Platform.environment['CRISP_LIBREOFFICE_ODT_SCALAR_RESULT']
      case final path?) {
    test('LibreOffice-resaved scalar fields remain editable', () async {
      final doc = await OdtDocumentReader.readBytes(
        File(path).readAsBytesSync(),
      );
      final table = _table(doc);
      expect(
        [for (var i = 1; i < 4; i++) _run(table, 0, i).text],
        ['8.25', '1', '8'],
      );
      _run(table, 0, 0).text = '-1.75';
      expect(WordTableFormulas.refresh(doc), isTrue);
      expect(
        [for (var i = 1; i < 4; i++) _run(table, 0, i).text],
        ['1.75', '-1', '-1'],
      );
    });
  }

  test('shared scalar functions remain editable after ODT exchange', () async {
    final doc = WmlDocument(
      sections: [
        WmlSection(
          blocks: [
            WmlTable(
              grid: [80, 80, 80, 80],
              rows: [
                WmlTableRow(
                  cells: [
                    _cell('-4.5'),
                    _cell('0', code: '=ABS(A1)'),
                    _cell('0', code: '=SIGN(A1)'),
                    _cell('0', code: '=INT(A1)'),
                  ],
                ),
              ],
            ),
          ],
        ),
      ],
    );
    expect(WordTableFormulas.refresh(doc), isTrue);
    final bytes = OdtDocumentWriter.writeBytes(doc);
    expect('table:formula='.allMatches(_content(bytes)), hasLength(3));
    if (Platform.environment['CRISP_WRITER_ODT_SCALAR_FIXTURE']
        case final path?) {
      File(path).writeAsBytesSync(bytes);
    }
    final reopened = await OdtDocumentReader.readBytes(bytes);
    final table = _table(reopened);
    expect(
      [for (var i = 1; i < 4; i++) _run(table, 0, i).fieldInstruction],
      ['=ABS(A1)', '=SIGN(A1)', '=INT(A1)'],
    );
    _run(table, 0, 0).text = '8.25';
    expect(WordTableFormulas.refresh(reopened), isTrue);
    expect(
      [for (var i = 1; i < 4; i++) _run(table, 0, i).text],
      ['8.25', '1', '8'],
    );
  });

  test(
    'native ODT cells retain editable formulas through DOCX conversion',
    () async {
      final document = _fixture();
      expect(WordTableFormulas.refresh(document), isTrue);
      final ordinary = OdtDocumentWriter.writeBytes(document);
      final xml = _content(ordinary);
      expect('table:formula='.allMatches(xml), hasLength(5));
      expect(xml, contains('table:formula="ooow:PRODUCT ( &lt;A1:B1&gt; )"'));
      if (Platform.environment['CRISP_WRITER_ODT_FORMULA_FIXTURE']
          case final path?) {
        File(path).writeAsBytesSync(ordinary);
      }

      for (final bytes in [
        ordinary,
        OdtDocumentWriter.writeEditableZoteroBytes(document),
      ]) {
        final reopened = await OdtDocumentReader.readBytes(bytes);
        final migrated = WordDeserializer().readBytes(
          WordSerializer().writeBytes(reopened),
        );
        final table = _table(migrated);
        expect(_run(table, 0, 2).fieldInstruction, '=PRODUCT(A1:B1)');
        expect(_run(table, 0, 3).fieldInstruction, '=SUM(A1:C1,2)');
        expect(_run(table, 1, 0).text, '14');
        expect(_run(table, 1, 1).fieldInstruction, '=AVERAGE(A1:B1)');
        expect(_run(table, 1, 2).fieldInstruction, '=SUM(C1)');
        expect(_run(table, 1, 3).fieldInstruction, isNull);
        expect(_run(table, 1, 3).text, '77');
        _run(table, 0, 0).text = '8';
        expect(WordTableFormulas.refresh(migrated), isTrue);
        expect(
          [
            for (final c in [2, 3]) _run(table, 0, c).text,
          ],
          ['24', '37'],
        );
        expect(
          [
            for (final c in [0, 1, 2]) _run(table, 1, c).text,
          ],
          ['22', '5.5', '24'],
        );
      }
    },
  );

  test('namespace aliases and legacy inline formula caches are accepted', () async {
    final document = _fixture();
    WordTableFormulas.refresh(document);
    final inline = _change(OdtDocumentWriter.writeEditableZoteroBytes(document), (
      xml,
    ) {
      final field = RegExp(
        r' table:formula="(ooow:PRODUCT[^"]+)" office:value-type="float" office:value="[^"]+"([^>]*>(?:<[^>]*>)*)12',
      );
      expect(field.allMatches(xml), hasLength(1));
      return xml
          .replaceFirstMapped(
            field,
            (match) =>
                '${match[2]}<text:table-formula text:formula="ooow:PRODUCT &lt;A1:B1&gt;">12</text:table-formula>',
          )
          .replaceAll('xmlns:ooow=', 'xmlns:writer=')
          .replaceAll('ooow:', 'writer:');
    });
    final reopened = _table(await OdtDocumentReader.readBytes(inline));
    expect(_run(reopened, 0, 2).text, '12');
    expect(_run(reopened, 0, 2).fieldInstruction, '=PRODUCT(A1:B1)');
  });

  test(
    'foreign, out-of-range and malformed formula expressions refuse import',
    () async {
      final document = _fixture();
      WordTableFormulas.refresh(document);
      final source = OdtDocumentWriter.writeEditableZoteroBytes(document);
      for (final expression in [
        'foreign:&lt;A1&gt;',
        'ooow:&lt;Other.A1&gt;',
        'ooow:&lt;Z99&gt;',
        'ooow:2 3',
        'ooow:COUNT(&lt;A1:B1&gt;)',
      ]) {
        final bytes = _change(
          source,
          (xml) => xml.replaceFirst(
            RegExp(r'table:formula="[^"]+"'),
            'table:formula="$expression"',
          ),
        );
        await expectLater(
          OdtDocumentReader.readBytes(bytes),
          throwsUnsupportedError,
        );
      }
    },
  );

  if (Platform.environment['CRISP_LIBREOFFICE_ODT_OPERATOR_RESULT']
      case final path?) {
    test('LibreOffice-resaved operators remain editable', () async {
      final doc = await OdtDocumentReader.readBytes(
        File(path).readAsBytesSync(),
      );
      final table = _table(doc);
      expect(
        [for (var i = 1; i < 4; i++) _run(table, 0, i).text],
        ['36', '3', '-36'],
      );
      _run(table, 0, 0).text = '8';
      expect(WordTableFormulas.refresh(doc), isTrue);
      expect(
        [for (var i = 1; i < 4; i++) _run(table, 0, i).text],
        ['64', '4', '-64'],
      );
    });
  }

  test('power and literal percent exchange as editable ODT formulas', () async {
    final table = WmlTable(
      grid: [75, 75, 75, 75],
      rows: [
        WmlTableRow(
          cells: [
            _cell('4'),
            _cell('0', code: '=R1C1^2'),
            _cell('0', code: '=A1*50%'),
            _cell('0', code: '=-A1^2'),
          ],
        ),
      ],
    );
    final doc = WmlDocument(
      sections: [
        WmlSection(blocks: [table]),
      ],
    );
    expect(WordTableFormulas.refresh(doc), isTrue);
    final bytes = OdtDocumentWriter.writeBytes(doc);
    if (Platform.environment['CRISP_WRITER_ODT_OPERATOR_FIXTURE']
        case final path?) {
      File(path).writeAsBytesSync(bytes);
    }
    for (final source in [
      bytes,
      _change(
        bytes,
        (xml) => xml
            .replaceAll(' ^ 2', ' POW 2')
            .replaceAll(' * 50 %', ' MUL 50 PHD'),
      ),
    ]) {
      final reopened = await OdtDocumentReader.readBytes(source);
      final output = _table(reopened);
      expect(
        [for (var i = 1; i < 4; i++) _run(output, 0, i).text],
        ['16', '2', '-16'],
      );
      _run(output, 0, 0).text = '6';
      expect(WordTableFormulas.refresh(reopened), isTrue);
      expect(
        [for (var i = 1; i < 4; i++) _run(output, 0, i).text],
        ['36', '3', '-36'],
      );
    }

    for (final (input, expected) in [
      ('<A1> DIV 2 ADD 3 SUB 1', '=A1 / 2 + 3 - 1'),
      ('(ABS(<A1>)) POW 2', '=(ABS(A1))^ 2'),
    ]) {
      final code = WordTableOdtFormulas.importExpression(input);
      expect(code?.replaceAll(' ', ''), expected.replaceAll(' ', ''));
    }
    expect(WordTableOdtFormulas.importExpression('<A1> %'), isNull);
    expect(WordTableOdtFormulas.importExpression('ABS(<A1>) ^ 2'), isNull);
    expect(WordTableOdtFormulas.importExpression('50 % ^ 2'), isNull);
    for (final code in ['=A1%', '=ABS(A1)^2', '=50%^2']) {
      _run(table, 0, 1).fieldInstruction = code;
      WordTableFormulas.refresh(doc);
      expect(
        WordTableOdtFormulas.export(table),
        isNot(contains(table.rows[0].cells[1])),
      );
    }
  });

  test(
    'ODT converts explicit row and column references to native addresses',
    () async {
      final document = _fixture();
      final table = _table(document);
      _run(table, 0, 2).fieldInstruction = '=PRODUCT(R1C1:B1)';
      _run(table, 0, 3).fieldInstruction = '=R1C3+R1C2';
      expect(WordTableFormulas.refresh(document), isTrue);
      final reopened = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(document),
      );
      final result = _table(reopened);
      expect(_run(result, 0, 2).fieldInstruction, '=PRODUCT(A1:B1)');
      expect(
        _run(result, 0, 3).fieldInstruction?.replaceAll(' ', ''),
        '=C1+B1',
      );
      _run(result, 0, 0).text = '8';
      expect(WordTableFormulas.refresh(reopened), isTrue);
      expect(_run(result, 0, 2).text, '24');
      expect(_run(result, 0, 3).text, '27');
    },
  );

  if (Platform.environment['CRISP_LIBREOFFICE_ODT_BAND_RESULT']
      case final path?) {
    test(
      'LibreOffice whole-band export remains editable after re-save',
      () async {
        final doc = await OdtDocumentReader.readBytes(
          File(path).readAsBytesSync(),
        );
        final table = _table(doc);
        expect(_run(table, 1, 1).text, '40');
        expect(_run(table, 1, 1).fieldInstruction, '=SUM(A2,C2,B1,B3)');
        _run(table, 1, 0).text = '12';
        expect(WordTableFormulas.refresh(doc), isTrue);
        expect(_run(table, 1, 1).text, '43');
      },
    );
  }

  test('ODT whole bands split around the formula cell', () async {
    final table = WmlTable(
      grid: [75, 75, 75],
      rows: [
        WmlTableRow(cells: [_cell('2'), _cell('3'), _cell('5')]),
        WmlTableRow(
          cells: [
            _cell('7'),
            _cell('0', code: '=SUM(R,C)'),
            _cell('11'),
          ],
        ),
        WmlTableRow(cells: [_cell('13'), _cell('17'), _cell('19')]),
      ],
    );
    final doc = WmlDocument(
      sections: [
        WmlSection(blocks: [table]),
      ],
    );
    expect(WordTableFormulas.refresh(doc), isTrue);
    final bytes = OdtDocumentWriter.writeBytes(doc);
    expect(
      _content(bytes),
      contains(
        'ooow:SUM ( &lt;A2&gt; | &lt;C2&gt; | &lt;B1&gt; | &lt;B3&gt; )',
      ),
    );
    if (Platform.environment['CRISP_WRITER_BAND_FIXTURES']
        case final directory?) {
      final row = WordTableFormulas.numberedBandArgument(
        table,
        1,
        1,
        byRow: true,
        index: 2,
      );
      final column = WordTableFormulas.numberedBandArgument(
        table,
        1,
        1,
        byRow: false,
        index: 2,
      );
      expect(row, 'R2C1,R2C3');
      expect(column, 'R1C2,R3C2');
      _run(table, 1, 1).fieldInstruction = '=SUM($row,$column)';
      File(
        '$directory/bands.odt',
      ).writeAsBytesSync(OdtDocumentWriter.writeBytes(doc));
      File(
        '$directory/bands.docx',
      ).writeAsBytesSync(WordSerializer().writeBytes(doc));
      _run(table, 1, 0).text = '9';
      File(
        '$directory/bands-changed.odt',
      ).writeAsBytesSync(OdtDocumentWriter.writeBytes(doc));
    }
    final reopened = await OdtDocumentReader.readBytes(bytes);
    final saved = _table(reopened);
    expect(_run(saved, 1, 1).fieldInstruction, '=SUM(A2,C2,B1,B3)');
    expect(_run(saved, 1, 1).text, '38');
    _run(saved, 1, 0).text = '9';
    expect(WordTableFormulas.refresh(reopened), isTrue);
    expect(_run(saved, 1, 1).text, '40');
  });

  test('currency pictures retain their displayed number in ODT', () async {
    final doc = _fixture();
    final table = _table(doc);
    _run(table, 0, 2).fieldInstruction = r'=PRODUCT(LEFT) \# "$000.00"';
    _run(table, 1, 2).fieldInstruction = '=D1*2';
    expect(WordTableFormulas.refresh(doc), isTrue);
    final opened = await OdtDocumentReader.readBytes(
      OdtDocumentWriter.writeBytes(doc),
    );
    final saved = _table(opened);
    expect(_run(saved, 0, 2).text, r'$012.00');
    expect(_run(saved, 0, 2).fieldInstruction, isNull);
    expect(_run(saved, 0, 3).text, '21');
    expect(_run(saved, 0, 3).fieldInstruction, isNull);
    expect(_run(saved, 1, 2).text, '42');
    expect(_run(saved, 1, 2).fieldInstruction, isNull);
    expect(_run(saved, 1, 1).fieldInstruction, '=AVERAGE(A1:B1)');
  });

  if (Platform.environment['CRISP_LIBREOFFICE_ODT_AFFIX_RESULT']
      case final path?) {
    test('Writer resaves active currency and percentage formats', () async {
      final doc = await OdtDocumentReader.readBytes(
        File(path).readAsBytesSync(),
      );
      final table = _table(doc);
      expect(_run(table, 0, 1).text, '000,50 €');
      expect(_run(table, 0, 2).text, '25,00 %');
      expect(_run(table, 0, 3).text, '2');
      expect(_run(table, 0, 1).fieldInstruction, endsWith(r'\# "000,00 €"'));
      expect(_run(table, 0, 2).fieldInstruction, endsWith(r'\# "0,00 %"'));
      _run(table, 0, 0).text = '6';
      expect(WordTableFormulas.refresh(doc), isTrue);
      expect(_run(table, 0, 1).text, '-000,50 €');
      expect(_run(table, 0, 2).text, '-25,00 %');
      expect(_run(table, 0, 3).text, '-2');
    });
  }

  test(
    'suffix currencies and percentages keep unscaled numeric caches',
    () async {
      final table = WmlTable(
        grid: [80, 100, 80, 80],
        rows: [
          WmlTableRow(
            cells: [
              _cell('8'),
              _cell('0', code: r'=(A1-10)/8 \# "000,00 €"'),
              _cell('0', code: r'=B1/2 \# "0,00 %"'),
              _cell('0', code: '=C1*8'),
            ],
          ),
        ],
      );
      final document = WmlDocument(
        sections: [
          WmlSection(blocks: [table]),
        ],
      );
      expect(WordTableFormulas.refresh(document), isTrue);
      final bytes = OdtDocumentWriter.writeBytes(document);
      final xml = _content(bytes);
      expect(
        xml,
        contains(
          'office:value-type="currency" office:currency="EUR" office:value="-0.25"',
        ),
      );
      expect(
        xml,
        contains('office:value-type="percentage" office:value="-0.125"'),
      );
      expect(
        xml,
        contains('<number:text> </number:text><number:currency-symbol>€'),
      );
      if (Platform.environment['CRISP_WRITER_ODT_AFFIX_FIXTURE']
          case final path?) {
        File(path).writeAsBytesSync(bytes);
      }
      final doc = await OdtDocumentReader.readBytes(bytes);
      final saved = _table(
        WordDeserializer().readBytes(WordSerializer().writeBytes(doc)),
      );
      expect(_run(saved, 0, 1).text, '-000,25 €');
      expect(_run(saved, 0, 2).text, '-12,50 %');
      expect(_run(saved, 0, 3).text, '-1');
      expect(_run(saved, 0, 1).fieldInstruction, endsWith(r'\# "000,00 €"'));
      expect(_run(saved, 0, 2).fieldInstruction, endsWith(r'\# "0,00 %"'));
      final literalCurrency = await OdtDocumentReader.readBytes(
        _change(
          bytes,
          (xml) =>
              xml.replaceFirst('office:currency="EUR"', 'office:currency="€"'),
        ),
      );
      expect(_run(_table(literalCurrency), 0, 1).text, '-000,25 €');
      for (final (before, after) in [
        ('office:currency="EUR"', 'office:currency="USD"'),
        (' office:currency="EUR"', ''),
        ('office:value-type="percentage"', 'office:value-type="currency"'),
        ('<number:text> %</number:text>', '<number:text>%%</number:text>'),
        ('>-12,50 %<', '>-1250,00 %<'),
      ]) {
        await expectLater(
          OdtDocumentReader.readBytes(
            _change(bytes, (xml) => xml.replaceFirst(before, after)),
          ),
          throwsUnsupportedError,
        );
      }
    },
  );

  if (Platform.environment['CRISP_LIBREOFFICE_ODT_NUMBER_RESULT']
      case final path?) {
    test(
      'Writer resaves localized formula formats as editable fields',
      () async {
        final doc = await OdtDocumentReader.readBytes(
          File(path).readAsBytesSync(),
        );
        final table = _table(doc);
        expect(_run(table, 0, 1).text, '1.302,38');
        expect(_run(table, 0, 2).text, '2604.750');
        expect(_run(table, 0, 3).text, '0102');
        expect(_run(table, 0, 4).text, '-1300');
        expect(_run(table, 0, 1).fieldInstruction, endsWith(r'\# "#.##0,00"'));
        expect(_run(table, 0, 2).fieldInstruction, endsWith(r'\# "000.000"'));
        expect(_run(table, 0, 3).fieldInstruction, endsWith(r'\# "0000"'));
        expect(_run(table, 0, 4).fieldInstruction, '=ROUND(- A1,-2)');
        _run(table, 0, 0).text = '1203';
        expect(WordTableFormulas.refresh(doc), isTrue);
        expect(_run(table, 0, 1).text, '1.203,38');
        expect(_run(table, 0, 2).text, '2406.750');
        expect(_run(table, 0, 3).text, '0003');
        expect(_run(table, 0, 4).text, '-1200');
      },
    );
  }

  test('ODT retains fixed numbers, grouping, locale and precision', () async {
    final table = WmlTable(
      grid: [80, 80, 80, 80, 80],
      rows: [
        WmlTableRow(
          cells: [
            _cell('1201'),
            _cell('0', code: r'=A1+0.375 \# "#.##0,00"'),
            _cell('0', code: r'=B1*2 \# "000.000"'),
            _cell('0', code: r'=A1-1200 \# "0000"'),
            _cell('0', code: '=ROUND(-A1,-2)'),
          ],
        ),
      ],
    );
    final doc = WmlDocument(
      sections: [
        WmlSection(blocks: [table]),
      ],
    );
    expect(WordTableFormulas.refresh(doc), isTrue);
    final bytes = OdtDocumentWriter.writeBytes(doc);
    final xml = _content(bytes);
    expect(xml, contains('number:language="de" number:country="DE"'));
    expect(xml, contains('number:grouping="true"'));
    expect(xml, contains('office:value="1201.375"'));
    expect(xml, contains('>1.201,38<'));
    expect(xml, contains('>2402.750<'));
    expect(xml, contains('>0001<'));
    expect(xml, contains('ooow:( - &lt;A1&gt; ) ROUND -2'));
    if (Platform.environment['CRISP_WRITER_ODT_NUMBER_FIXTURE']
        case final path?) {
      File(path).writeAsBytesSync(bytes);
    }
    final reopened = await OdtDocumentReader.readBytes(bytes);
    final saved = _table(
      WordDeserializer().readBytes(WordSerializer().writeBytes(reopened)),
    );
    expect(_run(saved, 0, 1).fieldInstruction, endsWith(r'\# "#.##0,00"'));
    expect(_run(saved, 0, 2).fieldInstruction, endsWith(r'\# "000.000"'));
    expect(_run(saved, 0, 3).fieldInstruction, endsWith(r'\# "0000"'));
    expect(_run(saved, 0, 2).text, '2402.750');
    expect(_run(saved, 0, 4).fieldInstruction, '=ROUND(- A1,-2)');
    final imported = _table(reopened);
    _run(imported, 0, 0).text = '1203';
    expect(WordTableFormulas.refresh(reopened), isTrue);
    expect(_run(imported, 0, 1).text, '1.203,38');
    expect(_run(imported, 0, 2).text, '2406.750');
    expect(_run(imported, 0, 3).text, '0003');
    expect(_run(imported, 0, 4).text, '-1200');
    for (final (before, after) in [
      ('>1.201,38<', '>1.201,39<'),
      ('number:grouping="true"', 'number:display-factor="100"'),
      ('number:country="DE"', 'number:country="CH"'),
      ('number:min-decimal-places="2"', 'number:min-decimal-places="0"'),
    ]) {
      await expectLater(
        OdtDocumentReader.readBytes(
          _change(bytes, (xml) => xml.replaceFirst(before, after)),
        ),
        throwsUnsupportedError,
      );
    }
  });

  test('ODT ROUND preserves grouping and literal precision', () async {
    expect(
      WordTableOdtFormulas.importExpression('<A1> ROUND 2'),
      '=ROUND(A1,2)',
    );
    expect(
      WordTableOdtFormulas.importExpression('1.25 ROUND 1'),
      '=ROUND(1.25,1)',
    );
    for (final code in [
      '(<A1>) + (<B1>) ROUND 2',
      '<A1> ROUND 2.5',
      '<A1> ROUND <B1>',
      '<A1> ROUND 21',
    ]) {
      expect(WordTableOdtFormulas.importExpression(code), isNull);
    }
    final doc = _fixture();
    final table = _table(doc);
    _run(table, 0, 2).fieldInstruction = '=ROUND(A1/B1,2)';
    _run(table, 0, 3).fieldInstruction = '=ROUND(A1/B1,B1)';
    expect(WordTableFormulas.refresh(doc), isTrue);
    final opened = await OdtDocumentReader.readBytes(
      OdtDocumentWriter.writeBytes(doc),
    );
    final saved = _table(opened);
    expect(_run(saved, 0, 2).fieldInstruction, '=ROUND(A1 / B1,2)');
    expect(_run(saved, 0, 2).text, '1.33');
    expect(_run(saved, 0, 3).fieldInstruction, isNull);
    expect(_run(saved, 0, 3).text, '1.333');
    _run(saved, 0, 0).text = '5';
    expect(WordTableFormulas.refresh(opened), isTrue);
    expect(_run(saved, 0, 2).text, '1.67');
  });

  test('optional numeric pictures and COUNT retain their ODT snapshots', () {
    final document = _fixture();
    final run = _run(_table(document), 0, 2);
    run.fieldInstruction = r'=PRODUCT(LEFT) \# "0.0#"';
    WordTableFormulas.refresh(document);
    final xml = _content(OdtDocumentWriter.writeBytes(document));
    expect(xml, contains('12.0'));
    expect(xml, isNot(contains('ooow:PRODUCT')));
    run.fieldInstruction = '=COUNT(LEFT)';
    WordTableFormulas.refresh(document);
    expect(
      _content(OdtDocumentWriter.writeBytes(document)),
      isNot(contains('ooow:COUNT')),
    );
  });
}
