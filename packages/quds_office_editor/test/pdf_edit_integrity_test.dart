import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

import '../example/test/support/pdf_interactive_fixture.dart';

Uint8List _document({String title = 'Original', int pages = 3}) {
  final doc = PdfDocument(title: title);
  for (var index = 0; index < pages; index++) {
    final canvas = PdfCanvas(300, 400)
      ..showLatin(
        x: 25,
        y: 30,
        fontSize: 12,
        text: 'Page $index',
        color: '1565C0',
      )
      ..endText();
    doc.addPage(PdfPage(width: 300, height: 400, content: canvas.toStream()));
  }
  return doc.save();
}

const _note = PdfRect(x: 12, y: 20, width: 30, height: 24);

class _ReadProbe extends PdfDisplayList {
  _ReadProbe(PdfDisplayList list, this.onRead)
    : super(page: list.page, runs: list.runs);

  final VoidCallback onRead;

  @override
  List<PdfTextRun> get selectableRuns {
    onRead();
    return super.selectableRuns;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('horizontal ink refreshes only its page and survives undo and redo', () {
    final editor = PdfEditorController.fromBytes(_document());
    addTearDown(editor.dispose);
    final untouched = editor.lists[1];
    final first = editor.lists.first;
    final points = [const PdfPoint(20, 50), const PdfPoint(100, 50)];
    editor.addInk(points);
    points.clear();
    expect(editor.lists[1], same(untouched));
    expect(editor.lists.first, isNot(same(first)));
    var strokes = editor.lists.first.ops.whereType<PdfStrokePath>();
    expect(strokes.single.points.first.y, 50);
    final ink = editor.file!.annotsOn(0).single;
    expect(ink.rect.height, 2);
    expect(ink.ink.single, hasLength(2));
    editor.undo();
    expect(editor.lists.first.ops.whereType<PdfStrokePath>(), isEmpty);
    editor.redo();
    strokes = editor.lists.first.ops.whereType<PdfStrokePath>();
    expect(strokes, hasLength(1));

    final reopened = PdfEditorController.fromBytes(editor.saveBytes());
    addTearDown(reopened.dispose);
    reopened.deleteAnnot(0, reopened.file!.annotsOn(0).single);
    expect(reopened.lists.first.ops.whereType<PdfStrokePath>(), isEmpty);
    reopened.undo();
    expect(reopened.lists.first.ops.whereType<PdfStrokePath>(), hasLength(1));
  });

  test('visual redaction refreshes the rendered selection without saving', () {
    final editor = PdfEditorController.fromBytes(_document());
    addTearDown(editor.dispose);
    editor.selectAll();
    editor.redactSelection();
    expect(editor.file!.annotsOn(0).single.subtype, 'Redact');
    expect(editor.lists.first.ops.whereType<PdfFillPath>().single.color, 0xff000000);
  });

  test('latest PDF open wins and its first notification is clean', () async {
    final editor = PdfEditorController.fromBytes(_document());
    addTearDown(editor.dispose);
    editor.addNote(_note, 'Unsaved');
    final observed = <(String, bool, bool)>[];
    editor.addListener(() {
      observed.add((editor.file!.info.title, editor.isDirty, editor.canUndo));
    });
    final first = editor.loadBytesAsync(_document(title: 'Superseded'));
    final latest = editor.loadBytesAsync(_document(title: 'Latest'));
    await Future.wait([first, latest]);
    expect(observed, [('Latest', false, false)]);
    expect(editor.file!.info.title, 'Latest');
  });

  test('superseded and disposed PDF requests suppress late errors', () async {
    final editor = PdfEditorController.fromBytes(_document());
    var failures = 0;
    editor.onError = (_) => failures++;
    final bad = editor.loadBytesAsync(
      Uint8List(16),
      onLoadError: (_) => failures++,
    );
    final good = editor.loadBytesAsync(_document(title: 'Fresh'));
    await Future.wait([bad, good]);
    expect(failures, 0);
    final original = editor.file;
    final disposed = editor.loadBytesAsync(
      Uint8List(16),
      onLoadError: (_) => failures++,
    );
    editor.dispose();
    await disposed;
    expect(failures, 0);
    expect(editor.file, same(original));
    await editor.loadBytesAsync(_document());
    expect(editor.file, same(original));
  });

  test(
    'current open failure reports once and preserves the document',
    () async {
      final editor = PdfEditorController.fromBytes(_document());
      addTearDown(editor.dispose);
      editor.addNote(_note, 'Keep');
      final original = editor.file;
      final failures = <Object>[];
      editor.onError = failures.add;
      await expectLater(
        editor.loadBytesAsync(Uint8List(16)),
        throwsA(isA<PdfOpenException>()),
      );
      expect(failures, hasLength(1));
      expect(editor.file, same(original));
      expect(editor.canUndo, isTrue);
      expect(editor.isDirty, isTrue);
    },
  );

  for (final horizontal in [false, true]) {
    test(
      'insert and delete retain the page anchor (horizontal: $horizontal)',
      () {
        final editor = PdfEditorController.fromBytes(_document());
        addTearDown(editor.dispose);
        editor.applyOptions(PdfViewerOptions(swipeHorizontal: horizontal));
        editor.viewport.extent = const Size(220, 220);
        double start() => horizontal
            ? PdfPageLayout.stackStart(editor.lists, editor.pageIndex, 1)
            : PdfPageLayout.stackTop(editor.lists, editor.pageIndex, 1);
        void expectAnchor() => expect(
          (horizontal ? editor.viewport.origin.dx : editor.viewport.origin.dy) -
              start(),
          closeTo(44, 0.001),
        );
        editor.goToPage(1);
        editor.viewport.origin += horizontal
            ? const Offset(44, 0)
            : const Offset(0, 44);
        final original = editor.file!.pageRec(1);
        editor.insertBlankPage(0);
        expect(editor.pageIndex, 2);
        expect(editor.file!.pageRec(2), same(original));
        expectAnchor();
        editor.deletePageAt(0);
        expect(editor.pageIndex, 1);
        expect(editor.file!.pageRec(1), same(original));
        expectAnchor();
        editor.goToPage(2);
        editor.deletePageAt(2);
        expect(editor.pageIndex, 1);
        expect(editor.file!.pageRec(1), same(original));
      },
    );
  }

  test('structural edits clear stale find and selection coordinates', () {
    final editor = PdfEditorController.fromBytes(_document());
    addTearDown(editor.dispose);
    editor.selectPage(2);
    editor.find('Page 2');
    editor.deletePageAt(2);
    expect(editor.selection, isNull);
    expect(editor.findMarks, isEmpty);
    expect(editor.findIndex, -1);
    expect(editor.copySelection(), isEmpty);
    expect(editor.findNext(), isNull);
    editor.find('Page 1');
    editor.selectPage(1);
    editor.insertBlankPage(0);
    expect(editor.selection, isNull);
    expect(editor.findMarks, isEmpty);
  });

  test(
    'invalid page edits and last-page delete leave the document untouched',
    () {
      final editor = PdfEditorController.fromBytes(_document(pages: 1));
      addTearDown(editor.dispose);
      final list = editor.lists;
      editor.deletePageAt(0);
      editor.deletePageAt(-1);
      editor.rotatePageAt(1, 90);
      editor.rotatePageAt(0, 45);
      expect(editor.lists, same(list));
      expect(editor.file!.pageAt(0).rotate, 0);
      expect(editor.contentRevision, 0);
      expect(editor.isDirty, isFalse);

      final several = PdfEditorController.fromBytes(_document());
      addTearDown(several.dispose);
      several.deletePageAt(3);
      several.deletePageAt(-1);
      expect(several.pageCount, 3);
      expect(several.isDirty, isFalse);
    },
  );

  test('rotation keeps page paint data and obeys current edit mode', () {
    final editor = PdfEditorController.fromBytes(_document());
    addTearDown(editor.dispose);
    final original = editor.lists[1];
    final ops = original.ops;
    final unaffected = editor.lists[0];
    editor.rotatePageAt(1, 90);
    expect(editor.lists[0], same(unaffected));
    expect(editor.lists[1].ops, same(ops));
    expect(editor.lists[1].page.rotate, 90);
    editor.config = const OfficeSurfaceConfig(
      mode: OfficeInteractionMode.viewing,
    );
    editor.undo();
    expect(editor.file!.pageAt(1).rotate, 90);
    editor.config = const OfficeSurfaceConfig();
    editor.undo();
    expect(editor.lists[1].page.rotate, 0);
    expect(editor.lists[1].ops, same(ops));
  });

  test('page and run selection avoid painting and reject unrelated runs', () {
    final editor = PdfEditorController.fromBytes(_document());
    addTearDown(editor.dispose);
    final page = editor.lists[2] as DeferredPdfDisplayList;
    editor.selectPage(2);
    final selected = editor.selection;
    expect(editor.copySelection(), 'Page 2');
    expect(page.isResolved, isFalse);
    editor.selectRun(
      2,
      const PdfTextRun(text: 'Unrelated', x: 0, y: 0, width: 20, height: 10),
    );
    expect(editor.selection, same(selected));
    editor.selectRun(2, page.selectableRuns.single);
    expect(editor.copySelection(), 'Page 2');
    expect(page.isResolved, isFalse);
    editor.insertBlankPage(3);
    editor.selectPage(2);
    editor.selectPage(3);
    expect(editor.selection, isNull);
  });

  test('layer changes, links and form edits clear stale search highlights', () {
    final editor = PdfEditorController.fromBytes(interactivePdfFixture());
    addTearDown(editor.dispose);
    final file = editor.file!;
    final layer = file.layers.first.objectId!;
    editor.setLayerVisible(layer, true);
    expect(editor.find('DETAIL MARK'), hasLength(2));
    editor.selectAll();
    editor.resetLayers();
    expect(editor.selection, isNull);
    expect(editor.findMarks, isEmpty);
    editor.setLayerVisible(layer, true);
    final toggle = editor.lists.first.hotspots.single.action;
    editor.find('DETAIL MARK');
    editor.followLink(toggle);
    expect(editor.findMarks, isEmpty);
    expect(editor.find('DETAIL MARK'), isEmpty);

    editor.find('BASE MARK');
    editor.selectAll();
    editor.setFieldValue('Recipient', 'Updated');
    expect(editor.findMarks, isEmpty);
    expect(editor.selection, isNull);
  });

  test('multi-page markup records one revision and undoes as one action', () {
    final editor = PdfEditorController.fromBytes(_document());
    addTearDown(editor.dispose);
    editor.selectAll();
    var updates = 0;
    editor.addListener(() => updates++);
    editor.highlightSelection();
    final file = editor.file!;
    final marks = List.generate(3, (page) => file.annotsOn(page).single);
    expect(editor.contentRevision, 1);
    expect(updates, 1);
    editor.undo();
    expect(
      List.generate(3, file.annotsOn).every((page) => page.isEmpty),
      isTrue,
    );
    editor.redo();
    for (final (page, mark) in marks.indexed) {
      expect(file.annotsOn(page).single, same(mark));
    }
  });

  test('annotation delete undo and redo keep identity and stacking order', () {
    final editor = PdfEditorController.fromBytes(_document());
    addTearDown(editor.dispose);
    editor.addNote(_note, 'First');
    editor.addNote(_note, 'Second');
    final file = editor.file!;
    final notes = file.annotsOn(0).toList();
    editor.deleteAnnot(0, notes.first);
    expect(file.annotsOn(0), [notes.last]);
    editor.undo();
    expect(file.annotsOn(0), notes);
    editor.redo();
    expect(file.annotsOn(0), [notes.last]);
    editor.undo();
    editor.undo();
    editor.undo();
    expect(file.annotsOn(0), isEmpty);
    editor.redo();
    editor.redo();
    editor.redo();
    expect(file.annotsOn(0), [notes.last]);
    expect(
      PdfFile.open(editor.saveBytes()).annotsOn(0).single.contents,
      'Second',
    );
  });

  test(
    'deleted interactive annotations stop responding and undo restores them',
    () {
      final editor = PdfEditorController.fromBytes(interactivePdfFixture());
      addTearDown(editor.dispose);
      final file = editor.file!;
      final original = file
          .annotsOn(0)
          .singleWhere((annot) => annot.layerAction != null);
      expect(editor.lists.first.hotspots, hasLength(1));
      editor.deleteAnnot(0, original);
      expect(editor.lists.first.hotspots, isEmpty);
      editor.undo();
      expect(
        editor.lists.first.hotspots.single.action.layerAction,
        same(original.layerAction),
      );
      editor.redo();
      expect(editor.lists.first.hotspots, isEmpty);
    },
  );

  test('no-op annotations do not invalidate saves or erase dirty state', () {
    final editor = PdfEditorController.fromBytes(_document());
    addTearDown(editor.dispose);
    editor.addNote(const PdfRect(x: 0, y: 0, width: 0, height: 20), 'Invalid');
    expect(editor.contentRevision, 0);
    editor.addNote(_note, 'Valid');
    final file = editor.file!;
    final note = file.annotsOn(0).single;
    expect(file.removeAnnot(0, -5), isFalse);
    expect(file.isDirty, isTrue);
    final revision = editor.contentRevision;
    editor.deleteAnnot(-1, note);
    editor.deleteAnnot(1, note);
    expect(editor.contentRevision, revision);
    expect(file.annotsOn(0), [note]);
  });

  test(
    'XFDF keeps colors, validates rectangles and only marks actual changes',
    () {
      final editor = PdfEditorController.fromBytes(interactivePdfFixture());
      addTearDown(editor.dispose);
      editor.markClean();
      editor.importXfdf('''
<xfdf>
  <field name="Recipient"><value>Initial</value></field>
  <text page="99" rect="1,2,3,4"><contents>Elsewhere</contents></text>
  <text page="0" rect="NaN,2,3,4"><contents>Broken</contents></text>
</xfdf>
''');
      expect(editor.isDirty, isFalse);
      expect(editor.contentRevision, 0);
      editor.importXfdf('''
<xfdf>
  <field name="Recipient"><value>New &amp; valid</value></field>
  <square page="1" rect="18,30,4,8" color="#1254ae"><contents>Note</contents></square>
</xfdf>
''');
      final file = editor.file!;
      final square = file
          .annotsOn(1)
          .singleWhere((item) => item.subtype == 'Square');
      expect(file.form.field('Recipient')!.value, 'New & valid');
      expect(square.color, 0xff1254ae);
      expect(square.contents, 'Note');
      expect(
        (square.rect.x, square.rect.y, square.rect.width, square.rect.height),
        (4, 8, 14, 22),
      );
      expect(editor.contentRevision, 1);
      expect(editor.isDirty, isTrue);
    },
  );

  test('retired reads leave later pages untouched between batches', () async {
    final file = PdfFile.open(_document(pages: 20));
    var touched = 0;
    final editor = PdfEditorController(
      file: file,
      lists: [
        for (var index = 0; index < file.pageCount; index++)
          _ReadProbe(file.displayList(index), () => touched++),
      ],
    );
    addTearDown(editor.dispose);
    final obsolete = editor.readingBlocksAsync();
    await Future<void>.delayed(Duration.zero, () {
      editor.replaceDocumentInfo(const PdfDocInfo(language: 'fr'));
    });
    expect(await obsolete, isEmpty);
    expect(touched, inInclusiveRange(1, 19));
    final latest = await editor.readingBlocksAsync();
    expect(latest, hasLength(20));
    expect(latest.every((block) => block.language == 'fr'), isTrue);
  });

  test('reading links with an explicit page stay on that page', () async {
    final editor = PdfEditorController.fromBytes(_document());
    addTearDown(editor.dispose);
    final blocks = await editor.readingBlocksAsync();
    editor.goToReadingBlock(blocks[1], onPage: 2);
    expect(editor.pageIndex, 0);
    editor.goToReadingBlock(blocks[1], onPage: 1);
    expect(editor.pageIndex, 1);
  });

  test(
    'reading order retires in-flight results when document language changes',
    () async {
      final file = PdfFile.open(_document(pages: 1));
      late final PdfEditorController editor;
      var changeLanguage = true;
      final list = _ReadProbe(file.displayList(0), () {
        if (!changeLanguage) return;
        changeLanguage = false;
        editor.replaceDocumentInfo(
          const PdfDocInfo(title: 'Original', language: 'de-DE'),
        );
      });
      editor = PdfEditorController(file: file, lists: [list]);
      addTearDown(editor.dispose);
      expect(await editor.readingBlocksAsync(), isEmpty);
      final blocks = await editor.readingBlocksAsync();
      expect(blocks, isNotEmpty);
      expect(blocks.first.language, 'de-DE');
    },
  );
}
