import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

WmlTable _table(String prefix) => WmlTable(
  grid: [60, 70, 80],
  rows: [
    for (var row = 1; row <= 3; row++)
      WmlTableRow(
        cells: [
          for (final column in ['A', 'B', 'C'])
            WmlTableCell(
              blocks: [
                WmlParagraph(inlines: [WmlRun(text: '$prefix$column$row')]),
              ],
            ),
        ],
      ),
  ],
);

WmlParagraph _paragraph(WmlTableCell cell) => cell.blocks.first as WmlParagraph;

List<List<String>> _values(WmlTable table) => [
  for (final row in table.rows)
    [for (final cell in row.cells) WmlClone.plainTextOf(cell.blocks)],
];

WordEditorController _editor(List<WmlBlock> blocks) => WordEditorController(
  document: WmlDocument(sections: [WmlSection(blocks: blocks)]),
);

void _jump(WordEditorController controller, WmlTableCell cell) =>
    controller.jumpToParagraph(
      controller.document.paragraphs.toList().indexOf(_paragraph(cell)),
    );

void _select(
  WordEditorController controller,
  WmlTableCell start,
  WmlTableCell end,
) {
  _jump(controller, end);
  controller.caret
    ..selectionAnchorParagraph = controller.document.paragraphs
        .toList()
        .indexOf(_paragraph(start))
    ..selectionAnchor = _paragraph(start).text.length;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final clipboard = OfficeClipboard.instance;
  setUp(() {
    clipboard.useSystem = false;
    clipboard.clear();
  });
  tearDown(() {
    clipboard.useSystem = true;
    clipboard.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  test(
    'reverse rectangle copies, cuts and pastes without changing its neighbors',
    () async {
      final original = _table('Source');
      final target = _table('Target');
      final controller = _editor([original, WmlParagraph(), target]);
      addTearDown(controller.dispose);
      final first = original.rows.first.cells.first..fillColor = '228844';
      final run = _paragraph(first).inlines.single as WmlRun;
      run.properties.bold = true;
      _select(controller, original.rows[1].cells[1], first);

      await controller.copyToClipboard();
      expect(clipboard.local?.plain, 'SourceA1\tSourceB1\nSourceA2\tSourceB2');
      final fragment = clipboard.local!.wordBlocks.single as WmlTable;
      expect(fragment.grid, [60, 70]);
      expect(_values(fragment), [
        ['SourceA1', 'SourceB1'],
        ['SourceA2', 'SourceB2'],
      ]);

      await controller.cutToClipboard();
      expect(_values(original), [
        ['', '', 'SourceC1'],
        ['', '', 'SourceC2'],
        ['SourceA3', 'SourceB3', 'SourceC3'],
      ]);
      expect(first.fillColor, '228844');
      expect(original.grid, [60, 70, 80]);
      controller.undo();
      expect(_paragraph(first).inlines.single, same(run));

      final destination = target.rows.first.cells[1];
      final neighbor = target.rows.first.cells.first;
      _jump(controller, destination);
      await controller.pasteFromClipboard();
      const expected = [
        ['TargetA1', 'SourceA1', 'SourceB1'],
        ['TargetA2', 'SourceA2', 'SourceB2'],
        ['TargetA3', 'TargetB3', 'TargetC3'],
      ];
      expect(_values(target), expected);
      expect(target.rows.first.cells.first, same(neighbor));
      expect(target.rows.first.cells[1].fillColor, '228844');
      expect(
        (_paragraph(target.rows.first.cells[1]).inlines.single as WmlRun)
            .properties
            .bold,
        isTrue,
      );
      expect(target.grid, [60, 70, 80]);
      controller.undo();
      expect(target.rows.first.cells[1], same(destination));
      expect(_values(target).first, ['TargetA1', 'TargetB1', 'TargetC1']);
      controller.redo();
      expect(_values(target), expected);

      final docx = controller.saveBytes();
      final odt = OdtDocumentWriter.writeBytes(controller.document);
      for (final reopened in [
        WordDeserializer().readBytes(docx),
        await OdtDocumentReader.readBytes(odt),
      ]) {
        final saved = reopened.sections.single.blocks
            .whereType<WmlTable>()
            .last;
        expect(_values(saved), expected);
        expect(saved.rows.first.cells[1].fillColor, '228844');
      }
      if (Platform.environment['CRISP_WRITER_CELL_CLIPBOARD_FIXTURE']
          case final path?) {
        File('$path.docx').writeAsBytesSync(docx);
        File('$path.odt').writeAsBytesSync(odt);
      }
    },
  );

  test(
    'quoted system TSV maps to a selected band and retains destination styles',
    () async {
      final table = _table('Cell');
      final first = table.rows.first.cells.first..fillColor = '778899';
      final controller = _editor([table]);
      addTearDown(controller.dispose);
      controller.selectTableBand(table, column: true, from: 0, to: 1);

      clipboard.useSystem = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.getData') {
              return {
                'text': '"line one\nline two"\t"tab\tinside"\r\n"say ""hi"""\t',
              };
            }
            return null;
          });
      await controller.pasteFromClipboard(mode: OfficePasteMode.keepTextOnly);
      expect(_values(table), [
        ['line one\nline two', 'tab\tinside', 'CellC1'],
        ['say "hi"', '', 'CellC2'],
        ['CellA3', 'CellB3', 'CellC3'],
      ]);
      expect(table.rows.first.cells.first, same(first));
      expect(first.fillColor, '778899');
      controller.undo();
      expect(_values(table).first, ['CellA1', 'CellB1', 'CellC1']);
    },
  );

  test(
    'a cell fragment that does not fit leaves the destination and history intact',
    () async {
      final source = _table('Source');
      final target = _table('Target');
      final controller = _editor([source, target]);
      addTearDown(controller.dispose);
      controller.selectTableBand(source, column: true, from: 0, to: 1);
      await controller.copyToClipboard();
      _jump(controller, target.rows.last.cells.last);
      final revision = controller.contentRevision;
      await controller.pasteFromClipboard();
      expect(controller.contentRevision, revision);
      expect(_values(target).last, ['TargetA3', 'TargetB3', 'TargetC3']);
      expect(controller.document.sections.single.blocks, [source, target]);
    },
  );

  test(
    'a pending system write cannot cut cells after the selection changes',
    () async {
      final table = _table('Source');
      final controller = _editor([table]);
      addTearDown(controller.dispose);
      controller.selectTableBand(table, column: true, from: 0, to: 0);
      final seen = Completer<void>();
      final release = Completer<void>();
      clipboard.useSystem = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              seen.complete();
              await release.future;
            }
            return null;
          });
      final cut = controller.cutToClipboard();
      await seen.future;
      controller.selectTableBand(table, column: true, from: 2, to: 2);
      release.complete();
      await cut;
      expect(_values(table).first, ['SourceA1', 'SourceB1', 'SourceC1']);
      expect(controller.canUndo, isFalse);
    },
  );
  test(
    'a system TSV copy quotes embedded separators and preserves empty slots',
    () async {
      final table = _table('Source');
      (_paragraph(table.rows.first.cells.first).inlines.single as WmlRun).text =
          'quote "and"\ta tab';
      (_paragraph(table.rows[1].cells[1]).inlines.single as WmlRun).text = '';
      final controller = _editor([WmlParagraph(), table]);
      addTearDown(controller.dispose);
      _select(controller, table.rows[1].cells[1], table.rows.first.cells.first);
      clipboard.useSystem = true;
      String? text;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              text = (call.arguments as Map)['text'] as String;
            }
            return null;
          });
      await controller.copyToClipboard();
      expect(text, '"quote ""and""\ta tab"\tSourceB1\nSourceA2\t');
    },
  );

  test('plain one-column paste works in a selected column', () async {
    final table = _table('Cell');
    final controller = _editor([table]);
    addTearDown(controller.dispose);
    controller.selectTableBand(table, column: true, from: 1, to: 1);
    clipboard.writeLocal(OfficeClipboardPayload.fromPlain('Top\nBottom'));
    await controller.pasteFromClipboard();
    expect(_values(table), [
      ['CellA1', 'Top', 'CellC1'],
      ['CellA2', 'Bottom', 'CellC2'],
      ['CellA3', 'CellB3', 'CellC3'],
    ]);
  });
}
