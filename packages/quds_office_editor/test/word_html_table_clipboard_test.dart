import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';
import 'package:quds_office_editor/src/embed/word_html_clipboard.dart';

WmlParagraph _paragraph(WmlTableCell cell) => cell.blocks.first as WmlParagraph;

WmlTableCell _cell(String text) => WmlTableCell(
  blocks: [
    WmlParagraph(inlines: [WmlRun(text: text)]),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'HTML clipboard imports widths, table merges, and separate cell and run colors',
    () {
      final payload = OfficeClipboardPayload.fromWordClipboard(
        html: '''
      <html><head><style>.featured { background-color: #228844; }</style></head>
      <body><p>Outside fragment</p><!--StartFragment-->
      <table dir="rtl" style="border-collapse: collapse">
        <colgroup><col width="120"><col style="width:60pt"><col style="width:80pt"></colgroup>
        <thead><tr>
          <th class="featured" colspan="3">Heading</th>
        </tr></thead>
        <tbody>
          <tr>
            <td rowspan="0" style="background-color:#112233;vertical-align:middle;
              padding:4pt 8pt;border-bottom:1pt solid #0000ff">
              <strong>Left</strong><span style="background-color:yellow">Accent</span>
            </td>
            <td colspan="2"><a href="javascript:alert(1)">Right</a><script>hidden</script></td>
          </tr>
          <tr><td>Middle</td><td>End</td></tr>
        </tbody>
      </table>
      <!--EndFragment--><p>Outside fragment</p></body></html>
    ''',
      );
      expect(payload.wordCellRange, isTrue);
      final table = payload.wordBlocks.single as WmlTable;
      expect(table.grid, [90, 60, 80]);
      expect(table.properties.rightToLeft, isTrue);
      expect(table.rows.first.repeatHeader, isTrue);
      expect(table.rows.first.cells.single.gridSpan, 3);
      expect(table.rows.first.cells.single.fillColor, '228844');
      expect(
        _paragraph(
          table.rows.first.cells.single,
        ).inlines.whereType<WmlRun>().single.properties.bold,
        isTrue,
      );
      final owner = table.rows[1].cells.first;
      final tail = table.rows[2].cells.first;
      expect(owner.vMerge, WmlVMerge.restart);
      expect(tail.vMerge, WmlVMerge.cont);
      expect(owner.verticalAlignment, WmlCellVerticalAlignment.center);
      expect(owner.padding, (top: 4, right: 8, bottom: 4, left: 8));
      expect(owner.borders[WmlCellEdge.bottom]?.color, '0000FF');
      expect(owner.fillColor, '112233');
      final runs = _paragraph(owner).inlines.whereType<WmlRun>().toList();
      expect(runs.first.properties.highlight, isNull);
      expect(runs.first.properties.bold, isTrue);
      expect(runs.last.properties.highlight, 'FFFF00');
      final right = _paragraph(
        table.rows[1].cells.last,
      ).inlines.whereType<WmlRun>().single;
      expect(right.text, 'Right');
      expect(right.hyperlink, isNull);
      expect(payload.plain, 'Heading\t\t\nLeftAccent\tRight\t\n\tMiddle\tEnd');
    },
  );

  test(
    'table HTML encodes safe formatting and reopens into the same logical grid',
    () {
      final owner = _cell('Owner <&>')..vMerge = WmlVMerge.restart;
      owner
        ..fillColor = '228844'
        ..borderBottom = true
        ..borders = {
          WmlCellEdge.bottom: const WmlCellBorder(style: 'single', width: 1),
        }
        ..padding = (top: 3, right: 4, bottom: 5, left: 6);
      final run = _paragraph(owner).inlines.single as WmlRun;
      run
        ..properties.bold = true
        ..properties.color = 'FFFFCC'
        ..hyperlink = const WmlHyperlink(url: 'file:///secret');
      final right = _cell('Across')..gridSpan = 2;
      final table = WmlTable(
        grid: [80, 90, 100],
        properties: WmlTableProps(borders: false),
        rows: [
          WmlTableRow(cells: [owner, right]),
          WmlTableRow(
            cells: [
              _cell('')..vMerge = WmlVMerge.cont,
              _cell('B2'),
              _cell('C2'),
            ],
          ),
          WmlTableRow(gridBefore: 1, cells: [_cell('B3'), _cell('C3')]),
        ],
      );
      final markup = writeWordClipboardTableHtml(table)!;
      expect(markup, contains('rowspan="2"'));
      expect(markup, contains('colspan="2"'));
      expect(markup, contains('Owner &lt;&amp;&gt;'));
      expect(markup, isNot(contains('file:///secret')));
      final readBack = readWordClipboardHtml(markup).single as WmlTable;
      expect(readBack.grid, [80, 90, 100]);
      expect(readBack.rows[1].cells.first.vMerge, WmlVMerge.cont);
      expect(readBack.rows[2].gridBefore, 1);
      expect(readBack.rows.first.cells.last.gridSpan, 2);
      final restored = readBack.rows.first.cells.first;
      expect(restored.fillColor, '228844');
      expect(restored.padding?.left, 6);
      final restoredRun = _paragraph(restored).inlines.single as WmlRun;
      expect(restoredRun.text, 'Owner <&>');
      expect(restoredRun.properties.bold, isTrue);
      expect(restoredRun.properties.color, 'FFFFCC');
      if (Platform.environment['CRISP_WRITER_HTML_TABLE_FIXTURE']
          case final path?) {
        File(path).writeAsStringSync(markup);
      }
    },
  );

  test('HTML table clipboard exchanges styled manual line breaks', () {
    final table = WmlTable(
      grid: [80],
      rows: [
        WmlTableRow(cells: [_cell('First\n\nSecond\r\nThird')]),
      ],
    );
    final source = _paragraph(table.rows.single.cells.single);
    (source.inlines.single as WmlRun).properties.bold = true;
    final markup = writeWordClipboardTableHtml(table)!;
    expect(markup, contains('First<br><br>Second<br>Third'));
    final readBack = readWordClipboardHtml(markup).single as WmlTable;
    final paragraph = _paragraph(readBack.rows.single.cells.single);
    expect(paragraph.text, 'First\n\nSecond\nThird');
    expect(
      paragraph.inlines.whereType<WmlRun>().every((run) => run.properties.bold),
      isTrue,
    );
  });

  test('HTML percentage widths preserve column proportions', () {
    final markup =
        '<table style="width:80%">'
        '<colgroup><col width="30%"><col style="width:70%"></colgroup>'
        '<tr><td>A</td><td>B</td></tr></table>';
    final table = readWordClipboardHtml(markup).single as WmlTable;
    expect(table.properties.preferredWidthPercent, 80);
    expect(
      table.grid.first / table.grid.reduce((a, b) => a + b),
      closeTo(.3, .001),
    );
    final roundTrip =
        readWordClipboardHtml(writeWordClipboardTableHtml(table)!).single
            as WmlTable;
    expect(roundTrip.properties.preferredWidthPercent, 80);
    expect(roundTrip.grid, table.grid);
  });

  test('a clipboard fragment ending in a table excludes unselected cells', () {
    final blocks = readWordClipboardHtml(
      '<!--StartFragment--><table><tr><td>Selected<!--EndFragment-->ignored</td>'
      '<td>Another cell</td></tr><tr><td>Another row</td></tr></table>',
    );
    expect(blocks.whereType<WmlTable>(), isEmpty);
    expect(WmlClone.plainTextOf(blocks).trim(), 'Selected');
  });

  test('an overlapping HTML span falls back to readable content', () {
    final blocks = readWordClipboardHtml(
      '<table><tr><td>A</td><td rowspan="2">B</td></tr>'
      '<tr><td colspan="2">C</td></tr></table>',
    );
    expect(blocks.whereType<WmlTable>(), isEmpty);
    expect(WmlClone.plainTextOf(blocks), contains('C'));
  });

  test(
    'rich HTML cells paste at a caret inside a compatible Writer table',
    () async {
      final table = WmlTable(
        grid: [60, 70],
        rows: [
          WmlTableRow(cells: [_cell('Old'), _cell('Neighbor')]),
        ],
      );
      final controller = WordEditorController(
        document: WmlDocument(
          sections: [
            WmlSection(blocks: [table]),
          ],
        ),
      );
      addTearDown(controller.dispose);
      final clipboard = OfficeClipboard.instance;
      clipboard.useSystem = false;
      addTearDown(() {
        clipboard.clear();
        clipboard.useSystem = true;
      });
      clipboard.writeLocal(
        OfficeClipboardPayload.fromWordClipboard(
          html:
              '<table><tr><td style="background-color:#228844"><b>New</b></td></tr></table>',
        ),
      );
      controller.jumpToParagraph(0);
      await controller.pasteFromClipboard();
      expect(table.grid, [60, 70]);
      expect(_paragraph(table.rows.single.cells.first).text, 'New');
      expect(table.rows.single.cells.first.fillColor, '228844');
      expect(_paragraph(table.rows.single.cells.last).text, 'Neighbor');
      final run =
          _paragraph(table.rows.single.cells.first).inlines.single as WmlRun;
      expect(run.properties.bold, isTrue);
      controller.undo();
      expect(_paragraph(table.rows.single.cells.first).text, 'Old');
    },
  );

  test('an HTML table of empty cells remains editable tabular content', () {
    final payload = OfficeClipboardPayload.fromWordClipboard(
      html: '<table><tr><td></td><td></td></tr></table>',
    );
    expect(payload.wordCellRange, isTrue);
    expect(payload.isEmpty, isFalse);
    expect(payload.plain, '\t');
    expect(payload.cells.single, hasLength(2));
  });
}
