import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

Uint8List _fixture({String title = 'Draft'}) {
  final document = PdfDocument(title: title, author: 'Source Author');
  for (var index = 0; index < 3; index++) {
    final canvas = PdfCanvas(480, 600);
    canvas.showLatin(
      x: 48,
      y: 120,
      fontSize: 12,
      text: 'Keep this text',
      color: '1565C0',
    );
    canvas.endText();
    document.addPage(
      PdfPage(
        width: 480,
        height: 600,
        content: canvas.toStream(),
        label: index == 0 ? 'iv' : null,
      ),
    );
  }
  document.addOutline(const PdfOutlineItem(title: 'Contents', pageIndex: 1));
  return document.save();
}

Uint8List _catalogFixture({bool certified = false, String language = ''}) {
  final objects = [
    '<</Type/Catalog/Pages 2 0 R'
        '${certified ? '/Perms <</DocMDP 4 0 R>>' : ''}'
        '${language.isNotEmpty ? '/Lang ($language)' : ''}>>',
    '<</Type/Pages/Count 1/Kids [3 0 R]>>',
    '<</Type/Page/Parent 2 0 R/MediaBox [0 0 300 400]>>',
    '<</Type/Sig>>',
  ];
  final buffer = StringBuffer('%PDF-1.7\n');
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(buffer.length);
    buffer.writeln('${i + 1} 0 obj ${objects[i]} endobj');
  }
  final xref = buffer.length;
  buffer.writeln('xref\n0 5\n0000000000 65535 f ');
  for (final offset in offsets) {
    buffer.writeln('${offset.toString().padLeft(10, '0')} 00000 n ');
  }
  buffer.write('trailer\n<</Size 5/Root 1 0 R>>\nstartxref\n$xref\n%%EOF\n');
  return Uint8List.fromList(ascii.encode(buffer.toString()));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'PDF properties are one undoable edit with no view or paint cache changes',
    () async {
      final bytes = _fixture();
      final editor = PdfEditorController.fromBytes(bytes);
      addTearDown(editor.dispose);
      final file = editor.file!;
      final before = file.info;
      final outline = file.outline;
      editor.viewport.extent = const Size(400, 300);
      editor.find('this text');
      editor.goToDestination(
        const PdfDestination(pageIndex: 1, left: 52, top: 320, zoom: 1.4),
      );
      editor.selectPage(1);
      final selection = editor.selection;
      final marks = editor.findMarks.toList();
      expect(selection, isNotNull);
      expect(marks, isNotEmpty);
      final view = (
        editor.pageIndex,
        editor.viewport.scale,
        editor.viewport.origin,
      );
      final lists = editor.lists;
      final paint = lists[1].ops;
      final beforeRevision = editor.contentRevision;
      var notifications = 0;
      editor.addListener(() => notifications++);

      expect(editor.canEditMetadata, isTrue);
      expect(editor.replaceDocumentInfo(before.copyWith()), isFalse);
      expect(
        editor.replaceDocumentInfo(before.copyWith(language: 'invalid_tag')),
        isFalse,
      );
      expect(editor.contentRevision, beforeRevision);
      expect(notifications, 0);
      final updated = before.copyWith(
        title: 'Récit 漢字',
        author: 'ليلى',
        subject: 'Paper and digital',
        keywords: 'research; papers',
        creator: 'CrispOffice test',
        language: 'fr-CA',
      );
      expect(editor.replaceDocumentInfo(updated), isTrue);
      expect(editor.contentRevision, beforeRevision + 1);
      expect(notifications, 1);
      expect(editor.isDirty, isTrue);
      expect(editor.canUndo, isTrue);
      expect(file.outline, same(outline));
      expect(file.pageAt(0).label, 'iv');
      expect(editor.lists, same(lists));
      expect(editor.lists[1].ops, same(paint));
      expect(editor.selection, same(selection));
      expect(editor.findMarks, marks);
      expect((
        editor.pageIndex,
        editor.viewport.scale,
        editor.viewport.origin,
      ), view);
      expect(editor.canGoBack, isTrue);

      final pending = editor.saveBytesAsync();
      editor.undo();
      expect(file.info.title, before.title);
      expect(editor.saveBytes(), bytes);
      expect(editor.canRedo, isTrue);
      editor.redo();
      expect(file.info.title, updated.title);
      expect(notifications, 3);
      expect(editor.replaceDocumentInfo(updated), isFalse);
      expect(notifications, 3);

      final saved = await pending;
      expect(saved.take(bytes.length), bytes);
      final reopened = PdfFile.open(saved);
      expect(reopened.info.title, updated.title);
      expect(reopened.info.author, updated.author);
      expect(reopened.info.subject, updated.subject);
      expect(reopened.info.keywords, updated.keywords);
      expect(reopened.info.creator, updated.creator);
      expect(reopened.info.language, updated.language);
      expect(reopened.pageAt(0).label, 'iv');
      expect(reopened.outline!.children.single.title, 'Contents');
      expect(
        reopened.displayList(1).runs.map((run) => run.text).join(),
        'Keep this text',
      );
      expect(editor.isDirty, isTrue);
    },
  );

  test(
    'read-only mode and loaded document identity protect metadata history',
    () async {
      final editor = PdfEditorController.fromBytes(_fixture());
      addTearDown(editor.dispose);
      final file = editor.file!;
      final edited = file.info.copyWith(title: 'Edited');
      expect(editor.replaceDocumentInfo(edited), isTrue);
      editor.config = const OfficeSurfaceConfig(
        mode: OfficeInteractionMode.viewing,
      );
      expect(editor.canEditMetadata, isFalse);
      expect(editor.canUndo, isFalse);
      editor.undo();
      expect(
        editor.replaceDocumentInfo(edited.copyWith(title: 'Blocked')),
        isFalse,
      );
      expect(file.info.title, 'Edited');
      editor.config = const OfficeSurfaceConfig();
      editor.undo();
      editor.config = const OfficeSurfaceConfig(
        mode: OfficeInteractionMode.viewing,
      );
      expect(editor.canRedo, isFalse);
      editor.redo();
      expect(file.info.title, 'Draft');

      editor.config = const OfficeSurfaceConfig();
      final revisionBeforeLoad = editor.contentRevision;
      var sawLoadedDocument = false;
      editor.addListener(() {
        if (identical(editor.file, file)) return;
        sawLoadedDocument = true;
        expect(editor.commands.canRedo, isFalse);
        expect(editor.canRedo, isFalse);
        expect(editor.isDirty, isFalse);
      });
      await editor.loadBytesAsync(_fixture(title: 'Next PDF'));
      expect(sawLoadedDocument, isTrue);
      expect(editor.file, isNot(same(file)));
      expect(editor.contentRevision, greaterThan(revisionBeforeLoad));
      expect(editor.canUndo, isFalse);
      expect(editor.canRedo, isFalse);
      expect(editor.isDirty, isFalse);
      editor.redo();
      expect(editor.file!.info.title, 'Next PDF');
    },
  );

  test('certification makes document properties read-only', () {
    final bytes = _catalogFixture(certified: true);
    final editor = PdfEditorController.fromBytes(bytes);
    addTearDown(editor.dispose);
    final file = editor.file!;
    expect(editor.canEditMetadata, isFalse);
    expect(
      editor.replaceDocumentInfo(file.info.copyWith(title: 'Blocked')),
      isFalse,
    );
    expect(editor.contentRevision, 0);
    expect(editor.canUndo, isFalse);
    expect(editor.saveBytes(), bytes);
  });

  test(
    'appending pages preserves draft properties and retires old history',
    () {
      final editor = PdfEditorController.fromBytes(_fixture());
      addTearDown(editor.dispose);
      final file = editor.file!;
      expect(
        editor.replaceDocumentInfo(
          file.info.copyWith(title: 'Working report', language: 'en-GB'),
        ),
        isTrue,
      );
      expect(editor.canUndo, isTrue);
      editor.mergeFrom(PdfFile.open(_fixture(title: 'Attachment')));
      expect(editor.pageCount, 6);
      expect(editor.file!.info.title, 'Working report');
      expect(editor.canUndo, isFalse);
      expect(editor.canRedo, isFalse);
      final reopened = PdfFile.open(editor.saveBytes());
      expect(reopened.info.title, 'Working report');
      expect(reopened.info.language, 'en-GB');
      expect(reopened.pageCount, 6);
    },
  );

  test('properties and navigation share history and one saved revision', () {
    final bytes = _fixture();
    final editor = PdfEditorController.fromBytes(bytes);
    addTearDown(editor.dispose);
    final file = editor.file!;
    final oldLabel = file.pageAt(1).label;
    editor.addBookmark(title: 'New bookmark', targetPage: 2);
    expect(
      editor.replaceDocumentInfo(file.info.copyWith(title: 'New title')),
      isTrue,
    );
    expect(
      editor.setPageLabelRange(
        firstPage: 1,
        lastPage: 1,
        style: PdfPageLabelStyle.prefixOnly,
        prefix: 'Index',
      ),
      isTrue,
    );
    final reopened = PdfFile.open(editor.saveBytes());
    expect(reopened.info.title, 'New title');
    expect(reopened.pageAt(1).label, 'Index');
    expect(reopened.outline!.children.last.title, 'New bookmark');

    editor.undo();
    expect(file.info.title, 'New title');
    expect(file.pageAt(1).label, oldLabel);
    editor.undo();
    expect(file.info.title, 'Draft');
    expect(file.outline!.children.last.title, 'New bookmark');
    editor.undo();
    expect(editor.saveBytes(), bytes);
    expect(editor.canUndo, isFalse);
    expect(editor.canRedo, isTrue);
  });

  test('undo restores the source language after correcting a legacy tag', () {
    final bytes = _catalogFixture(language: 'en_US');
    final editor = PdfEditorController.fromBytes(bytes);
    addTearDown(editor.dispose);
    final file = editor.file!;
    expect(file.info.language, 'en_US');
    expect(
      editor.replaceDocumentInfo(file.info.copyWith(language: 'en-US')),
      isTrue,
    );
    expect(file.info.language, 'en-US');
    editor.undo();
    expect(file.info.language, 'en_US');
    expect(editor.saveBytes(), bytes);
    editor.redo();
    expect(file.info.language, 'en-US');
  });

  testWidgets('canvas properties are delegated to the host in viewing mode', (
    tester,
  ) async {
    final editor = PdfEditorController.fromBytes(
      _fixture(),
      config: const OfficeSurfaceConfig(mode: OfficeInteractionMode.viewing),
    );
    addTearDown(editor.dispose);
    var opened = 0;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: const MediaQueryData(size: Size(800, 600)),
          child: Overlay(
            initialEntries: [
              OverlayEntry(
                builder: (_) => QudsPdfEditor(
                  controller: editor,
                  onDocumentProperties: () => opened++,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final canvas = find.byType(PdfCanvasView);
    await tester.tapAt(
      tester.getTopLeft(canvas) + const Offset(80, 80),
      buttons: kSecondaryMouseButton,
    );
    await tester.pump();
    final action = find.text('Properties');
    expect(action, findsOneWidget);
    await tester.ensureVisible(action);
    await tester.tap(action);
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(editor.canEditMetadata, isFalse);
    expect(editor.contentRevision, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
