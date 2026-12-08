import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

Uint8List _fixture() {
  final document = PdfDocument();
  final canvas = PdfCanvas(600, 800)
    ..rect(10, 10, 40, 20)
    ..fill();
  for (var index = 0; index < 4; index++) {
    document.addPage(
      PdfPage(
        width: 600,
        height: 800,
        content: canvas.toStream(),
        label: index == 0 ? 'iv' : null,
      ),
    );
  }
  document.addOutline(
    const PdfOutlineItem(title: 'Source', pageIndex: 1, destX: 123, destY: 215),
  );
  return document.save();
}

List<String> _titles(PdfFile file) => [
  for (final bookmark in file.outline?.children ?? const <PdfOutlineNode>[])
    bookmark.title,
];

List<String> _labels(PdfFile file) => [
  for (var page = 0; page < file.pageCount; page++) file.pageAt(page).label,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('bookmarks can be added, renamed and retargeted with undo and redo', () {
    final bytes = _fixture();
    final editor = PdfEditorController.fromBytes(bytes);
    addTearDown(editor.dispose);
    final file = editor.file!;
    final original = file.outline!.children.single;
    final originalTarget = original.destination;
    final lists = editor.lists;
    editor.markClean();

    expect(editor.canEditNavigation, isTrue);
    expect(editor.editBookmark(original, title: original.title), isNull);
    expect(editor.contentRevision, 0);
    expect(editor.isDirty, isFalse);
    final renamed = editor.editBookmark(original, title: '  Résumé مرحبًا  ')!;
    expect(renamed.title, '  Résumé مرحبًا  ');
    expect(renamed.destination, originalTarget);
    expect(renamed, same(file.outline!.children.single));
    expect(editor.editBookmark(original, title: 'stale'), isNull);
    expect(editor.contentRevision, 1);
    expect(editor.lists, same(lists));
    expect(editor.isDirty, isTrue);

    final child = editor.addBookmark(
      title: 'Child',
      targetPage: 3,
      parent: renamed,
    )!;
    final current = file.outline!.children.single;
    expect(current.children.single, same(child));
    expect(child.pageIndex, 3);

    final group = editor.editBookmark(
      current,
      title: current.title,
      replaceTarget: true,
      isOpen: false,
    )!;
    expect(group.pageIndex, isNull);
    expect(group.isOpen, isFalse);
    expect(group.children.single, same(child));
    editor.undo();
    expect(file.outline!.children.single.destination, originalTarget);
    expect(editor.canRedo, isTrue);
    editor.redo();
    expect(file.outline!.children.single.pageIndex, isNull);
    final reopened = PdfFile.open(editor.saveBytes());
    expect(reopened.outline!.children.single.title, group.title);
    expect(reopened.outline!.children.single.isOpen, isFalse);
    expect(reopened.outline!.children.single.children.single.pageIndex, 3);
    expect(editor.saveBytes().take(bytes.length), bytes);
  });

  test(
    'moving and deleting bookmarks retains branches and stable identities',
    () {
      final editor = PdfEditorController.fromBytes(_fixture());
      addTearDown(editor.dispose);
      final file = editor.file!;
      final source = file.outline!.children.single;
      final first = editor.addBookmark(title: 'First')!;
      final second = editor.addBookmark(title: 'Second', targetPage: 2)!;

      expect(editor.canMoveBookmark(source, PdfBookmarkMove.up), isFalse);
      expect(editor.canMoveBookmark(second, PdfBookmarkMove.down), isFalse);
      expect(editor.canMoveBookmark(first, PdfBookmarkMove.outdent), isFalse);
      expect(editor.moveBookmark(second, PdfBookmarkMove.up), same(second));
      expect(_titles(file), ['Source', 'Second', 'First']);
      expect(editor.moveBookmark(second, PdfBookmarkMove.down), same(second));
      expect(_titles(file), ['Source', 'First', 'Second']);

      expect(editor.moveBookmark(second, PdfBookmarkMove.indent), same(second));
      expect(_titles(file), ['Source', 'First']);
      expect(file.outline!.children.last.children.single, same(second));
      expect(
        editor.moveBookmark(second, PdfBookmarkMove.outdent),
        same(second),
      );
      expect(_titles(file), ['Source', 'First', 'Second']);
      editor.undo();
      expect(file.outline!.children.last.children.single, same(second));
      expect(editor.deleteBookmark(file.outline!.children.last), isTrue);
      expect(_titles(file), ['Source']);
      expect(editor.deleteBookmark(second), isFalse);
      expect(editor.canRedo, isFalse);
      editor.undo();
      expect(file.outline!.children.last.children.single, same(second));
    },
  );

  test(
    'current view captures rotated page coordinates and zoom atomically',
    () {
      final editor = PdfEditorController.fromBytes(_fixture());
      addTearDown(editor.dispose);
      editor.rotatePageAt(1, 90);
      editor.viewport.extent = const Size(400, 300);
      editor.goToDestination(
        const PdfDestination(pageIndex: 1, left: 200, top: 300, zoom: 1.5),
      );
      final old = editor.file!.outline!.children.single;
      final before = editor.viewport.origin;
      final next = editor.editBookmark(
        old,
        title: 'Current view',
        captureCurrentView: true,
      )!;
      final dest = next.destination!;
      expect(dest.pageIndex, 1);
      expect(dest.left, closeTo(200, 1e-8));
      expect(dest.top, closeTo(300, 1e-8));
      expect(dest.zoom, 1.5);
      expect(editor.viewport.origin, before);
      expect(editor.canGoBack, isTrue);
      editor.undo();
      expect(editor.file!.outline!.children.single, same(old));
      editor.redo();
      expect(editor.file!.outline!.children.single.destination, dest);
      final centered = editor.addBookmark(
        title: 'Another',
        captureCurrentView: true,
      )!;
      expect(centered.destination, dest);
    },
  );

  test(
    'labels edit and reset inclusive ranges without discarding paint lists',
    () {
      final source = _fixture();
      final editor = PdfEditorController.fromBytes(source);
      addTearDown(editor.dispose);
      final file = editor.file!;
      editor.viewport.extent = const Size(400, 300);
      editor.goToPage(2);
      final pageOrigin = editor.viewport.origin;
      final lists = editor.lists;
      final original = lists[2];
      final paintedOps = original.ops;
      final paintedRuns = original.runs;
      expect((lists[1] as DeferredPdfDisplayList).isResolved, isFalse);
      expect(_labels(file), ['iv', '2', '3', '4']);

      bool renamePages() => editor.setPageLabelRange(
        firstPage: 1,
        lastPage: 2,
        style: PdfPageLabelStyle.upperRoman,
        prefix: 'آماده ',
        start: 5,
      );
      expect(renamePages(), isTrue);
      expect(_labels(file), ['iv', 'آماده V', 'آماده VI', '4']);
      expect(editor.lists, same(lists));
      expect(editor.lists[2].page.label, 'آماده VI');
      expect(editor.lists[2].ops, same(paintedOps));
      expect(editor.lists[2].runs, same(paintedRuns));
      expect((editor.lists[1] as DeferredPdfDisplayList).isResolved, isFalse);
      expect(editor.viewport.origin, pageOrigin);
      expect(editor.canGoBack, isTrue);

      final revision = editor.contentRevision;
      expect(renamePages(), isFalse);
      expect(editor.contentRevision, revision);
      expect(editor.resetPageLabels(firstPage: 2, lastPage: 2), isTrue);
      expect(_labels(file), ['iv', 'آماده V', '3', '4']);
      editor.undo();
      expect(_labels(file), ['iv', 'آماده V', 'آماده VI', '4']);
      editor.undo();
      expect(_labels(file), ['iv', '2', '3', '4']);
      expect(editor.saveBytes(), source);
      editor.redo();
      expect(_labels(PdfFile.open(editor.saveBytes())), [
        'iv',
        'آماده V',
        'آماده VI',
        '4',
      ]);
      expect(editor.resetPageLabels(), isTrue);
      expect(file.pageLabelRanges, isEmpty);
      expect(editor.lists[2].page.label, file.pageAt(2).label);
      expect(file.resolvePageLabel('3'), 2);
    },
  );

  test(
    'viewing mode, invalid input and stale document commands stay inert',
    () async {
      final editor = PdfEditorController.fromBytes(_fixture());
      addTearDown(editor.dispose);
      final original = editor.file!.outline!.children.single;
      expect(editor.addBookmark(title: 'Impossible', targetPage: 9), isNull);
      expect(editor.resetPageLabels(firstPage: -1, lastPage: 1), isFalse);
      expect(editor.contentRevision, 0);

      editor.addBookmark(title: 'Session');
      editor.config = const OfficeSurfaceConfig(
        mode: OfficeInteractionMode.viewing,
      );
      expect(editor.canEditNavigation, isFalse);
      expect(editor.canUndo, isFalse);
      editor.undo();
      expect(_titles(editor.file!), ['Source', 'Session']);
      expect(editor.editBookmark(original, title: 'Wrong'), isNull);
      expect(editor.resetPageLabels(), isFalse);

      editor.config = const OfficeSurfaceConfig();
      await editor.loadBytesAsync(_fixture());
      expect(_titles(editor.file!), ['Source']);
      expect(editor.canUndo, isFalse);
      expect(editor.canRedo, isFalse);
      expect(editor.deleteBookmark(original), isFalse);
      expect(editor.isDirty, isFalse);
    },
  );

  test(
    'navigation survives page insertion and invalidates obsolete undo',
    () async {
      final editor = PdfEditorController.fromBytes(_fixture());
      addTearDown(editor.dispose);
      final bookmark = editor.addBookmark(title: 'Last page', targetPage: 3)!;
      expect(
        editor.setPageLabelRange(
          firstPage: 2,
          lastPage: 2,
          style: PdfPageLabelStyle.prefixOnly,
          prefix: 'Index',
        ),
        isTrue,
      );
      editor.insertBlankPage(1);
      final file = editor.file!;
      expect(file.outline!.children.last.pageIndex, 4);
      expect(file.pageAt(1).label, '2');
      expect(file.pageAt(3).label, 'Index');
      expect(editor.canUndo, isFalse);
      expect(editor.editBookmark(bookmark, title: 'stale'), isNull);
      final revision = editor.contentRevision;
      final reopened = PdfFile.open(await editor.saveBytesAsync());
      expect(editor.contentRevision, revision);
      expect(reopened.pageCount, 5);
      expect(reopened.outline!.children.last.pageIndex, 4);
      expect(reopened.pageAt(3).label, 'Index');
    },
  );
}
