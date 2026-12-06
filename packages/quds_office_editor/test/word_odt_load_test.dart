import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

Uint8List _odt({bool broken = false}) {
  final name = encodeXmlAttribute(
    'ZOTERO_ITEM CSL_CITATION {"citationID":"loaded",'
    '"citationItems":[{"id":1,"locator":"9"}],'
    '"properties":{"plainCitation":"(Citation)"}} RND0123456789',
  );
  return (ZipWriter()
        ..addFile(
          'mimetype',
          utf8.encode('application/vnd.oasis.opendocument.text'),
          store: true,
        )
        ..addFile(
          'content.xml',
          utf8.encode(
            '<office:document-content '
            'xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" '
            'xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0">'
            '<office:body><office:text><text:p>Imported '
            '<text:reference-mark-start text:name="$name"/>(Citation)'
            '${broken ? '' : '<text:reference-mark-end text:name="$name"/>'}'
            '</text:p></office:text></office:body></office:document-content>',
          ),
        ))
      .close();
}

WordEditorController _controller() {
  final controller = WordEditorController(
    document: WmlDocument.empty(text: 'Keep this work'),
    proofingService: OfficeProofingService(providers: []),
  );
  addTearDown(() {
    if (!controller.isDisposed) controller.dispose();
  });
  return controller;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('unequal ODT columns survive page edits, undo, and DOCX save', () async {
    final original = WmlDocument(
      sections: [
        WmlSection(
          columnCount: 2,
          columnSpace: 20,
          textColumns: const [
            (relativeWidth: 3, startIndent: 0, endIndent: 10),
            (relativeWidth: 2, startIndent: 10, endIndent: 0),
          ],
          blocks: [
            WmlParagraph(inlines: [WmlRun(text: 'First column')]),
            WmlParagraph(
              inlines: [WmlRun(text: 'Second column')],
              properties: WmlParagraphProps(columnBreakBefore: true),
            ),
          ],
        ),
      ],
    );
    final controller = _controller();
    await controller.loadBytesAsync(OdtDocumentWriter.writeBytes(original));
    final section = controller.document.sections.single;
    final captured = controller.capturePageLayout();
    expect(section.explicitColumns, hasLength(2));
    expect(section.columnWidthAt(0), greaterThan(section.columnWidthAt(1)));
    expect(
      controller.applyPageLayout(
        captured.settings.copyWith(margins: WmlPageMargins.narrow),
        target: captured,
      ),
      isTrue,
    );
    expect(section.explicitColumns, hasLength(2));
    final changedWidth = section.columnWidthAt(0);
    final target = controller.capturePageLayout();
    expect(
      controller.applyPageLayout(
        target.settings.copyWith(columnCount: 3),
        target: target,
      ),
      isTrue,
    );
    expect(section.explicitColumns, isEmpty);
    controller.undo();
    expect(section.columnWidthAt(0), changedWidth);
    final saved = WordDeserializer()
        .readBytes(controller.saveBytes())
        .sections
        .single;
    expect(saved.columnWidthAt(0), closeTo(changedWidth, .1));
    expect(saved.columnGapBefore(1), closeTo(20, .1));
  });

  test('page-style columns survive editing and DOCX save', () async {
    final original = WmlDocument(
      sections: [
        WmlSection(
          columnsFromPageStyle: true,
          columnCount: 2,
          columnSpace: 24,
          columnSep: true,
          blocks: [
            WmlParagraph(inlines: [WmlRun(text: 'First column')]),
            WmlParagraph(
              inlines: [WmlRun(text: 'Second column')],
              properties: WmlParagraphProps(columnBreakBefore: true),
            ),
          ],
        ),
      ],
    );
    final controller = _controller();
    await controller.loadBytesAsync(OdtDocumentWriter.writeBytes(original));
    final section = controller.document.sections.single;
    expect(section.columnsFromPageStyle, isTrue);
    expect(section.columnSpace, 24);
    final lines = controller.documentLaidOut.pages.single.lines;
    expect(lines.last.x, section.columnOriginX(1));
    controller.caret
      ..paragraphIndex = 1
      ..logicalIndex = 'Second column'.length
      ..collapseSelection();
    controller.insertText(' edited');
    final saved = WordDeserializer().readBytes(controller.saveBytes());
    expect(saved.sections.single.columnCount, 2);
    expect(saved.sections.single.columnSep, isTrue);
    expect(saved.paragraphs.last.text, 'Second column edited');
  });

  test(
    'untouched LibreOffice prose publishes script formatting and saves as DOCX',
    () async {
      final fixture = File(
        '../quds_office_engine/test/fixtures/zotero/odt/native-prose.odt',
      );
      final bytes = fixture.readAsBytesSync();
      final originalBytes = Uint8List.fromList(bytes);

      void expectProse(WmlDocument document) {
        final paragraphs = document.paragraphs.toList();
        expect(paragraphs.map((paragraph) => paragraph.text), [
          'Research bold and italic prose.',
          'Second paragraph العربية 😀.',
        ]);
        final firstRuns = paragraphs.first.inlines.whereType<WmlRun>();
        expect(
          firstRuns.singleWhere((run) => run.text == 'bold').properties.bold,
          isTrue,
        );
        expect(
          firstRuns
              .singleWhere((run) => run.text == 'italic')
              .properties
              .italic,
          isTrue,
        );
        final secondRuns = paragraphs[1].inlines.whereType<WmlRun>();
        final latin = secondRuns
            .singleWhere((run) => run.text.contains('Second paragraph'))
            .properties;
        expect(latin.fontSizeHalfPoints, 22);
        expect(latin.asciiFont, 'Arial');
        expect(latin.proofingLanguage, 'en-US');
        final arabic = secondRuns
            .singleWhere((run) => run.text.contains('العربية'))
            .properties;
        expect(arabic.fontSizeHalfPoints, 20);
        expect(arabic.csFont, 'Arial');
        // The native source's language slot is independent of its glyphs.
        expect(arabic.complexScriptLanguage, 'hi-IN');
        expect(WordZotero.fields(document), isEmpty);
      }

      final controller = _controller()..insertText('Draft ');
      final previousDocument = controller.document;
      final stages = <String>[];
      final loading = controller.loadBytesAsync(
        bytes,
        onProgress: (progress) {
          stages.add(progress.stage);
          // Publication happens only after the complete import/layout result.
          expect(controller.document, same(previousDocument));
        },
      );
      expect(controller.document, same(previousDocument));
      await loading;
      expect(stages, contains('archive'));
      expect(controller.document, isNot(same(previousDocument)));
      expect(controller.isDirty, isFalse);
      expect(controller.canUndo, isFalse);
      expectProse(controller.document);

      final saved = controller.saveBytes();
      expect(OdtDocumentReader.isOdt(saved), isFalse);
      final reopened = _controller();
      await reopened.loadBytesAsync(saved);
      expectProse(reopened.document);
      expect(reopened.isDirty, isFalse);
      expect(reopened.canUndo, isFalse);
      expect(bytes, originalBytes);
      expect(fixture.readAsBytesSync(), originalBytes);
    },
  );

  test(
    'native ODT load publishes active citations and clears old file history',
    () async {
      final controller = _controller()..insertText('Draft ');
      await controller.loadBytesAsync(_odt());
      expect(controller.document.paragraphs.single.text, 'Imported (Citation)');
      expect(controller.zoteroFields.single.citation!.citationId, 'loaded');
      expect(controller.isDirty, isFalse);
      expect(controller.canUndo, isFalse);
      final reopened = WordDeserializer().read(
        OpcPackage.openBytes(controller.saveBytes()),
      );
      expect(
        WordZotero.fields(reopened).single.citation!.items.single.locator,
        '9',
      );
    },
  );

  test('native ODT load publishes editable formatted table formulas', () async {
    WmlTable tableOf(WmlDocument document) =>
        document.sections.single.blocks.whereType<WmlTable>().single;

    final source = _controller()
      ..insertTable(
        rows: 1,
        columns: 4,
        cellText: (row, column) => ['4', '3', '', ''][column],
      );
    final sourceTable = tableOf(source.document);
    source.setTableFormula(sourceTable, 0, 2, r'=PRODUCT(LEFT) \# "000,00 €"');
    source.setTableFormula(sourceTable, 0, 3, r'=C1/100 \# "0,00%"');
    final bytes = OdtDocumentWriter.writeBytes(source.document);

    final controller = _controller();
    await controller.loadBytesAsync(bytes);
    final row = tableOf(controller.document).rows.single;
    final result = WordTableFormulas.field(row.cells[2])!;
    final percentage = WordTableFormulas.field(row.cells.last)!;
    const code = r'=PRODUCT(A1:B1) \# "000,00 €"';
    expect(result.fieldInstruction, code);
    expect(result.text, '012,00 €');
    expect(percentage.text, '12,00%');
    expect(controller.isDirty, isFalse);

    final first = row.cells.first.blocks.single as WmlParagraph;
    controller.caret
      ..paragraphIndex = controller.document.paragraphs.toList().indexOf(first)
      ..logicalIndex = 1
      ..collapseSelection();
    controller.insertText('0');
    expect(result.text, '120,00 €');
    expect(percentage.text, '120,00%');

    final reopened = _controller();
    await reopened.loadBytesAsync(controller.saveBytes());
    final savedCells = tableOf(reopened.document).rows.single.cells;
    final saved = WordTableFormulas.field(savedCells[2]);
    expect(saved?.fieldInstruction, code);
    expect(saved?.text, '120,00 €');
    expect(WordTableFormulas.field(savedCells.last)?.text, '120,00%');
  });

  test(
    'failed ODT import retains document, selection, undo and dirty state',
    () async {
      final controller = _controller()..insertText('Draft ');
      final original = controller.document;
      final revision = controller.contentRevision;
      final caret = controller.caret.logicalIndex;
      await expectLater(
        controller.loadBytesAsync(_odt(broken: true)),
        throwsA(isA<StateError>()),
      );
      expect(identical(controller.document, original), isTrue);
      expect(controller.contentRevision, revision);
      expect(controller.caret.logicalIndex, caret);
      expect(controller.isDirty, isTrue);
      expect(controller.canUndo, isTrue);
      controller.undo();
      expect(controller.document.paragraphs.single.text, 'Keep this work');
    },
  );

  test(
    'an edit during native import cannot be replaced by its delayed result',
    () async {
      final controller = _controller();
      final original = controller.document;
      var edited = false;
      await expectLater(
        controller.loadBytesAsync(
          _odt(),
          onProgress: (_) {
            if (edited) return;
            edited = true;
            controller.insertText('Newer ');
          },
        ),
        throwsA(isA<StateError>()),
      );
      expect(identical(controller.document, original), isTrue);
      expect(
        controller.document.paragraphs.single.text,
        'Newer Keep this work',
      );
      expect(controller.isDirty, isTrue);
      expect(controller.canUndo, isTrue);
    },
  );

  test(
    'replacing and restoring the document invalidates the pending open',
    () async {
      final controller = _controller();
      final original = controller.document;
      var changed = false;
      await expectLater(
        controller.loadBytesAsync(
          _odt(),
          onProgress: (_) {
            if (changed) return;
            changed = true;
            controller.document = WmlDocument.empty(text: 'Temporary document');
            controller.document = original;
          },
        ),
        throwsA(isA<StateError>()),
      );
      expect(identical(controller.document, original), isTrue);
      expect(original.paragraphs.single.text, 'Keep this work');
    },
  );

  test(
    'a newer async open owns publication even when the first finishes later',
    () async {
      final controller = _controller();
      Future<void>? newer;
      final bytes = WordSerializer().writeBytes(
        WmlDocument.empty(text: 'Newest file'),
      );
      final older = controller.loadBytesAsync(
        _odt(),
        onProgress: (_) {
          newer ??= controller.loadBytesAsync(bytes);
        },
      );
      await expectLater(older, throwsA(isA<StateError>()));
      await newer;
      expect(controller.document.paragraphs.single.text, 'Newest file');
      expect(controller.zoteroFields, isEmpty);
    },
  );

  test(
    'a synchronous replacement invalidates an earlier async import',
    () async {
      final controller = _controller();
      final bytes = WordSerializer().writeBytes(
        WmlDocument.empty(text: 'Synchronous file'),
      );
      var replaced = false;
      await expectLater(
        controller.loadBytesAsync(
          _odt(),
          onProgress: (_) {
            if (replaced) return;
            replaced = true;
            controller.loadBytes(bytes);
          },
        ),
        throwsA(isA<StateError>()),
      );
      expect(controller.document.paragraphs.single.text, 'Synchronous file');
    },
  );

  test('disposing during import prevents document publication', () async {
    final controller = _controller();
    final original = controller.document;
    await expectLater(
      controller.loadBytesAsync(
        _odt(),
        onProgress: (_) {
          if (!controller.isDisposed) controller.dispose();
        },
      ),
      throwsA(isA<StateError>()),
    );
    expect(identical(controller.document, original), isTrue);
  });

  test(
    'synchronous ODT input refuses rather than discarding native fields',
    () {
      final controller = _controller()..insertText('Draft ');
      final original = controller.document;
      expect(() => controller.loadBytes(_odt()), throwsUnsupportedError);
      expect(identical(controller.document, original), isTrue);
      expect(controller.isDirty, isTrue);
      expect(controller.canUndo, isTrue);
    },
  );
}
