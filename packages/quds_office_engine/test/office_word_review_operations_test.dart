import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_automation.dart';
import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

Uint8List _docx() {
  final builder = DocxDocumentBuilder()
    ..heading('Report for {{client}}')
    ..paragraph('The cat sat. A category of cats.')
    ..paragraph('Bold words here.', bold: true)
    ..heading('Method', level: 2)
    ..paragraph('Old method text.')
    ..paragraph('More old text.')
    ..heading('Results', level: 2)
    ..paragraph('Signed {{name}} on {{ date }}.')
    ..table([
      ['A', 'B'],
      ['1', '2'],
    ])
    ..paragraph('End.');
  return builder.build();
}

Future<WmlDocument> _run(
  List<(String, Map<String, Object?>)> steps, [
  Uint8List? bytes,
]) async {
  final document = OfficeOperationDocument.open(
    bytes ?? _docx(),
    OfficeMacroFormat.docx,
  );
  for (final (tool, arguments) in steps) {
    document.apply('docx.$tool', arguments);
  }
  return WordDeserializer().readBytes(await document.save());
}

List<String> _texts(WmlDocument doc) => [
  for (final p in doc.paragraphs) p.text,
];

void main() {
  test('every review operation is in the catalog', () {
    final fields = OfficeOperationCatalog.fields(OfficeMacroFormat.docx);
    for (final op in [
      'findReplace',
      'fillPlaceholders',
      'replaceUnderHeading',
      'pageBreak',
      'tableDelete',
      'revisionAccept',
      'revisionReject',
      'trackChanges',
      'watermark',
      'documentProperties',
      'citationInsert',
      'citationUpdate',
      'citationDelete',
      'citationUnlink',
      'bibliographyInsert',
      'bibliographyUpdate',
    ]) {
      expect(fields, contains(op));
    }
  });

  test('comments preserve their authors with Track Changes enabled', () async {
    final doc = await _run([
      ('trackChanges', {'enabled': true}),
      (
        'commentAdd',
        {'paragraph': 1, 'text': 'Check wording', 'author': 'Ada'},
      ),
      ('commentReply', {'id': 0, 'text': 'Reviewed', 'author': 'Bo'}),
    ]);

    expect(doc.trackRevisions, isTrue);
    expect(doc.comments.map((comment) => comment.author), ['Ada', 'Bo']);
  });

  group('find', () {
    final doc = WordDeserializer().readBytes(_docx());

    test('literal, case and whole words', () {
      final all = WordFind.find(doc, WordFindQuery(find: 'cat'));
      expect(all.map((m) => m.text), ['cat', 'cat', 'cat']);
      final words = WordFind.find(
        doc,
        WordFindQuery(find: 'cat', wholeWord: true),
      );
      expect(words, hasLength(1));
      expect(words.single.paragraph, 1);
      expect(words.single.start, 4);
      expect(
        WordFind.find(doc, WordFindQuery(find: 'CAT', matchCase: true)),
        isEmpty,
      );
    });

    test('regex and formatting filters', () {
      final regex = WordFind.find(
        doc,
        WordFindQuery(find: r'\{\{\s*(\w+)\s*\}\}', regex: true),
      );
      expect(regex.map((m) => m.groups[1]), ['client', 'name', 'date']);
      final bold = WordFind.find(
        doc,
        WordFindQuery(find: 'words', match: {'bold': true}),
      );
      expect(bold, hasLength(1));
      expect(
        WordFind.find(
          doc,
          WordFindQuery(find: 'words', match: {'bold': false}),
        ),
        isEmpty,
      );
      final headings = WordFind.find(
        doc,
        WordFindQuery(find: 'e', match: {'heading': 2}),
      );
      expect(headings.map((m) => m.paragraph).toSet(), {3, 6});
      expect(
        () => WordFindQuery(find: 'x', match: {'shiny': true}),
        throwsArgumentError,
      );
      expect(() => WordFindQuery(find: '(', regex: true), throwsArgumentError);
    });
  });

  test('findReplace replaces and formats, with regex groups', () async {
    final doc = await _run([
      ('findReplace', {'find': 'cat', 'replace': 'dog', 'wholeWord': true}),
      (
        'findReplace',
        {
          'find': r'(\w+) method',
          'regex': true,
          'replace': r'New $1',
          'format': {'italic': true},
        },
      ),
      (
        'findReplace',
        {
          'find': 'words',
          'match': {'bold': true},
          'format': {'highlight': 'FFFF00'},
        },
      ),
    ]);
    final texts = _texts(doc);
    expect(texts[1], 'The dog sat. A category of cats.');
    expect(texts[4], 'New Old text.');
    final italic = doc.paragraphs.elementAt(4).inlines.whereType<WmlRun>();
    expect(italic.first.text, 'New Old');
    expect(italic.first.properties.italic, isTrue);
    final bold = doc.paragraphs.elementAt(2).inlines.whereType<WmlRun>();
    expect(
      bold.where((r) => r.text == 'words').single.properties.highlight,
      isNotNull,
    );
  });

  test('fillPlaceholders fills and refuses missing data', () async {
    final doc = await _run([
      (
        'fillPlaceholders',
        {
          'data': {'client': 'ACME', 'name': 'Ada', 'date': '1 May'},
        },
      ),
    ]);
    expect(_texts(doc).first, 'Report for ACME');
    expect(_texts(doc), contains('Signed Ada on 1 May.'));
    expect(
      () => _run([
        (
          'fillPlaceholders',
          {
            'data': {'client': 'ACME'},
          },
        ),
      ]),
      throwsA(anything),
    );
  });

  test('replaceUnderHeading swaps the section body', () async {
    final doc = await _run([
      (
        'replaceUnderHeading',
        {
          'heading': 'Method',
          'paragraphs': ['First new.', 'Second new.'],
        },
      ),
    ]);
    final texts = _texts(doc);
    final at = texts.indexOf('Method');
    expect(texts.sublist(at, at + 4), [
      'Method',
      'First new.',
      'Second new.',
      'Results',
    ]);
    expect(texts, isNot(contains('Old method text.')));
  });

  test('pageBreak, tableDelete and documentProperties', () async {
    final doc = await _run([
      ('pageBreak', {'paragraph': 1, 'offset': 13}),
      ('tableDelete', {'table': 0}),
      ('documentProperties', {'title': 'Quarterly', 'keywords': 'report, q1'}),
    ]);
    final texts = _texts(doc);
    expect(texts[1], 'The cat sat. ');
    expect(texts[2], 'A category of cats.');
    expect(doc.paragraphs.elementAt(2).properties.pageBreakBefore, isTrue);
    expect(doc.sections.expand((s) => s.blocks).whereType<WmlTable>(), isEmpty);
    expect(doc.properties.title, 'Quarterly');
    expect(doc.properties.keywords, 'report, q1');
  });

  test('Zotero citations and bibliography round trip', () async {
    const uri = 'http://zotero.org/users/12345/items/ABCD2345';
    final item = {
      'uris': [uri],
      'itemData': {
        'type': 'article-journal',
        'title': 'On cats',
        'author': [
          {'family': 'Smith', 'given': 'Ada'},
        ],
        'issued': {
          'date-parts': [
            [2020],
          ],
        },
      },
      'locator': '12',
    };
    final doc = await _run([
      (
        'citationInsert',
        {
          'paragraph': 1,
          'offset': 12,
          'items': [item],
          'text': '(Smith 2020, p. 12)',
        },
      ),
      (
        'bibliographyInsert',
        {'index': 0, 'text': 'Smith, A. (2020). On cats.'},
      ),
    ]);
    final fields = WordZotero.fields(doc);
    final citation = fields.singleWhere(
      (f) => f.kind == ZoteroFieldKind.citation,
    );
    expect(citation.cachedText, '(Smith 2020, p. 12)');
    expect(
      ((citation.citation!.toJson()['citationItems'] as List).single
          as Map)['uris'],
      [uri],
    );
    expect(
      fields.where((f) => f.kind == ZoteroFieldKind.bibliography),
      hasLength(1),
    );
    expect(doc.paragraphs.elementAt(2).text, contains('(Smith 2020, p. 12)'));

    final bytes = WordSerializer().writeBytes(doc);
    final updated = await _run([
      ('citationUpdate', {'citation': 0, 'text': '(Smith 2020)'}),
      (
        'bibliographyUpdate',
        {'bibliography': 0, 'text': 'Smith, Ada. 2020. On cats.'},
      ),
    ], bytes);
    final again = WordZotero.fields(updated);
    expect(
      again.singleWhere((f) => f.kind == ZoteroFieldKind.citation).cachedText,
      '(Smith 2020)',
    );
    final unlinked = await _run([
      ('citationUnlink', {'citation': 0}),
    ], bytes);
    expect(
      WordZotero.fields(
        unlinked,
      ).where((f) => f.kind == ZoteroFieldKind.citation),
      isEmpty,
    );
    expect(_texts(unlinked).join(), contains('(Smith 2020, p. 12)'));
    final deleted = await _run([
      ('citationDelete', {'citation': 0}),
    ], bytes);
    expect(_texts(deleted).join(), isNot(contains('Smith 2020')));
    final inspected = OfficeOperationCatalog.inspect(doc);
    expect(
      (inspected['citations']! as List).single,
      containsPair('text', '(Smith 2020, p. 12)'),
    );
  });

  test('revisions accept and reject', () async {
    Uint8List tracked() {
      final document = WmlDocument.empty(text: 'Hello world');
      WordRevisions.record(
        document,
        kind: WmlRevisionKind.insert,
        paragraphIndex: 0,
        start: 6,
        end: 11,
        text: 'world',
      );
      return WordSerializer().writeBytes(document);
    }

    final source = WordDeserializer().readBytes(tracked());
    expect(source.revisions, hasLength(1));
    final id = source.revisions.single.id;
    final inspected = OfficeOperationCatalog.inspect(source);
    expect((inspected['revisions']! as List).single, containsPair('id', id));

    final accepted = await _run([
      ('revisionAccept', {'id': id}),
    ], tracked());
    expect(accepted.revisions, isEmpty);
    expect(_texts(accepted).single, 'Hello world');
    final rejected = await _run([('revisionReject', {})], tracked());
    expect(rejected.revisions, isEmpty);
    expect(_texts(rejected).single, 'Hello ');
    expect(
      () => _run([
        ('revisionAccept', {'id': 99}),
      ], tracked()),
      throwsA(anything),
    );
    // In a document that tracks changes, edits are tracked by default and
    // direct with "track": false.
    final byDefault = await _run([
      ('replaceText', {'paragraph': 0, 'start': 0, 'end': 5, 'text': 'Bye'}),
    ], tracked());
    expect(byDefault.revisions, hasLength(3));
    expect(_texts(byDefault).single, 'HelloBye world');
    final direct = await _run([
      (
        'replaceText',
        {'paragraph': 0, 'start': 0, 'end': 5, 'text': 'Bye', 'track': false},
      ),
    ], tracked());
    expect(direct.revisions, hasLength(1));
    expect(_texts(direct).single, 'Bye world');
    // Structural steps cannot be tracked; they need "track": false.
    expect(
      () => _run([
        ('tableAdd', {'section': 0, 'rows': 1, 'columns': 1, 'width': 200}),
      ], tracked()),
      throwsA(anything),
    );
    await _run([
      (
        'tableAdd',
        {'section': 0, 'rows': 1, 'columns': 1, 'width': 200, 'track': false},
      ),
    ], tracked());
    final off = await _run([
      ('trackChanges', {'enabled': false}),
      ('replaceText', {'paragraph': 0, 'start': 0, 'end': 5, 'text': 'Bye'}),
    ], tracked());
    expect(off.trackRevisions, isFalse);
    expect(_texts(off).single, startsWith('Bye'));
  });

  group('tracked edits', () {
    test(
      'replaceText and findReplace record deletions and insertions',
      () async {
        final doc = await _run([
          (
            'replaceText',
            {
              'paragraph': 1,
              'start': 4,
              'end': 7,
              'text': 'dog',
              'track': true,
              'author': 'Agent',
            },
          ),
          (
            'findReplace',
            {'find': 'category', 'replace': 'class', 'track': true},
          ),
        ]);
        expect(doc.trackRevisions, isFalse);
        final revisions = doc.revisions;
        expect(
          revisions.map((r) => r.kind.name),
          containsAll(['delete', 'insert']),
        );
        expect(revisions.first.author, 'Agent');
        expect(revisions.first.dateIso, endsWith('Z'));
        expect(_texts(doc)[1], 'The catdog sat. A categoryclass of cats.');
        // Deleted text no longer matches.
        expect(WordFind.find(doc, WordFindQuery(find: 'category')), isEmpty);

        final accepted = await _run([
          ('revisionAccept', {}),
        ], WordSerializer().writeBytes(doc));
        expect(_texts(accepted)[1], 'The dog sat. A class of cats.');
        final rejected = await _run([
          ('revisionReject', {}),
        ], WordSerializer().writeBytes(doc));
        expect(_texts(rejected)[1], 'The cat sat. A category of cats.');
      },
    );

    test('formatting is tracked and rejected back', () async {
      final doc = await _run([
        (
          'runFormat',
          {'paragraph': 1, 'start': 0, 'end': 3, 'italic': true, 'track': true},
        ),
        (
          'paragraphFormat',
          {'paragraph': 1, 'alignment': 'center', 'track': true},
        ),
      ]);
      expect(
        doc.revisions.map((r) => r.kind),
        containsAll([
          WmlRevisionKind.runFormat,
          WmlRevisionKind.paragraphFormat,
        ]),
      );
      final first = doc.paragraphs
          .elementAt(1)
          .inlines
          .whereType<WmlRun>()
          .first;
      expect(first.properties.italic, isTrue);
      final rejected = await _run([
        ('revisionReject', {}),
      ], WordSerializer().writeBytes(doc));
      final restored = rejected.paragraphs.elementAt(1);
      expect(
        restored.inlines.whereType<WmlRun>().every((r) => !r.properties.italic),
        isTrue,
      );
      expect(restored.properties.justification, isNot(WmlJustification.center));
    });

    test('paragraph insert and delete are tracked', () async {
      final doc = await _run([
        (
          'paragraphInsert',
          {'section': 0, 'index': 1, 'text': 'Inserted.', 'track': true},
        ),
        ('paragraphDelete', {'paragraph': 5, 'track': true}),
      ]);
      expect(_texts(doc), contains('Inserted.'));
      expect(_texts(doc), contains('Old method text.'));
      final accepted = await _run([
        ('revisionAccept', {}),
      ], WordSerializer().writeBytes(doc));
      expect(_texts(accepted), contains('Inserted.'));
      expect(_texts(accepted), isNot(contains('Old method text.')));
    });

    test('untrackable steps say so', () async {
      expect(
        () => _run([
          ('tableDelete', {'table': 0, 'track': true}),
        ]),
        throwsA(anything),
      );
      expect(
        () => _run([
          ('replaceText', {'paragraph': 0, 'text': 'x', 'track': 'yes'}),
        ]),
        throwsA(anything),
      );
    });
  });

  group('equations, protection and mail merge', () {
    test('equations insert, list and delete', () async {
      final doc = await _run([
        ('equationInsert', {'section': 0, 'index': 1, 'linear': 'a^2+b^2=c^2'}),
        ('equationInsert', {'linear': '(1)/(2)'}),
      ]);
      final listed =
          OfficeOperationCatalog.inspect(doc)['equations']! as List<Object?>;
      expect(listed, hasLength(2));
      expect((listed.first! as Map)['linear'], contains('c'));
      final reopened = await _run([
        ('equationDelete', {'equation': 0}),
      ], WordSerializer().writeBytes(doc));
      expect(
        OfficeOperationCatalog.inspect(reopened)['equations'],
        hasLength(1),
      );
      expect(
        () => _run([
          ('equationInsert', {'linear': ' '}),
        ]),
        throwsA(anything),
      );
    });

    test('protection is set, blocks edits and can be lifted', () async {
      final protected = WordSerializer().writeBytes(
        await _run([
          ('replaceText', {'paragraph': 0, 'text': 'Final'}),
          ('protection', {'mode': 'readOnly'}),
        ]),
      );
      final doc = WordDeserializer().readBytes(protected);
      expect(doc.restrictEditing, isTrue);
      expect(doc.restrictMode, WmlRestrictMode.readOnly);
      expect(
        () => _run([
          ('replaceText', {'paragraph': 0, 'text': 'x'}),
        ], protected),
        throwsA(isA<UnsupportedError>()),
      );
      final lifted = await _run([
        ('protection', {'mode': 'none'}),
        ('replaceText', {'paragraph': 0, 'text': 'Edited'}),
        ('protection', {'mode': 'comments'}),
      ], protected);
      expect(_texts(lifted).first, 'Edited');
      expect(lifted.restrictMode, WmlRestrictMode.comments);
    });

    test('mail merge repeats the body per record', () async {
      final template = WmlDocument.empty(text: 'Dear {{name}},')
        ..sections.first.blocks.add(
          WmlParagraph(inlines: [WmlRun(text: 'You owe {{amount}}.')]),
        );
      final doc = await _run([
        (
          'mailMerge',
          {
            'records': [
              {'name': 'Ada', 'amount': 3},
              {'name': 'Bo', 'amount': 4.5},
            ],
          },
        ),
      ], WordSerializer().writeBytes(template));
      final texts = _texts(doc).where((t) => t.trim().isNotEmpty).toList();
      expect(texts, ['Dear Ada,', 'You owe 3.', 'Dear Bo,', 'You owe 4.5.']);
      expect(
        () => _run([
          (
            'mailMerge',
            {
              'records': [
                {'other': 1},
              ],
            },
          ),
        ], WordSerializer().writeBytes(template)),
        throwsA(anything),
      );
    });
  });

  test('picture watermark sits behind the text and can be removed', () async {
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==',
    );
    final document = OfficeOperationDocument.open(
      _docx(),
      OfficeMacroFormat.docx,
    );
    document.apply('docx.watermark', {
      'file': 'logo.png',
    }, resolveAsset: (_) => png);
    final doc = WordDeserializer().readBytes(await document.save());
    final visuals = doc.sections.first.headerVisuals;
    expect(visuals, hasLength(1));
    expect(visuals.single.visual.picture.wrap, PictureWrap.behind);
    expect(visuals.single.visual.picture.altTitle, 'Watermark');
    final removed = await _run([
      ('watermark', {'text': ''}),
    ], WordSerializer().writeBytes(doc));
    expect(removed.sections.first.headerVisuals, isEmpty);
  });

  test('content controls are listed and filled', () async {
    final bytes = File(
      'test/fixtures/fidelity/content-controls.docx',
    ).readAsBytesSync();
    final controls =
        (OfficeOperationCatalog.inspect(
                  OfficeOperationCatalog.open(bytes, OfficeMacroFormat.docx),
                )['contentControls']!
                as List)
            .cast<Map<String, Object?>>();
    expect(controls, isNotEmpty);
    final inline = controls.indexWhere(
      (c) => c['block'] == false && c['text'] == 'Inside',
    );
    expect(inline, isNonNegative);
    final block = controls.indexWhere(
      (c) => c['block'] == true && c['text'] == 'Nested Beta',
    );
    expect(block, isNonNegative);
    final doc = await _run([
      ('contentControlText', {'control': inline, 'text': 'Filled'}),
      ('contentControlText', {'control': block, 'text': 'New block text'}),
    ], bytes);
    expect(_texts(doc), contains('Inline before Filled after'));
    expect(_texts(doc), contains('New block text'));
    expect(
      () => _run([
        ('contentControlText', {'tag': 'no-such-tag', 'text': 'x'}),
      ], bytes),
      throwsA(anything),
    );
    // Tracked: the old text stays as a deletion until accepted.
    final plain = controls.indexWhere((c) => c['text'] == 'Alpha');
    final tracked = await _run([
      (
        'contentControlText',
        {'control': plain, 'text': 'Omega', 'track': true},
      ),
    ], bytes);
    expect(tracked.revisions.map((r) => r.kind).toSet(), {
      WmlRevisionKind.delete,
      WmlRevisionKind.insert,
    });
    expect(_texts(tracked), contains('Customer AlphaOmega tail'));
    WordRevisions.acceptAll(tracked);
    expect(_texts(tracked), contains('Customer Omega tail'));
  });

  test('paragraphs move plainly or as a tracked move', () async {
    final plain = await _run([
      ('paragraphMove', {'paragraph': 4, 'before': 1, 'track': false}),
    ]);
    expect(_texts(plain).take(3), [
      'Report for {{client}}',
      'Old method text.',
      'The cat sat. A category of cats.',
    ]);
    final tracked = await _run([
      ('paragraphMove', {'paragraph': 4, 'before': 1, 'track': true}),
    ]);
    expect(tracked.revisions.map((r) => r.kind).toSet(), {
      WmlRevisionKind.moveFrom,
      WmlRevisionKind.moveTo,
    });
    expect(_texts(tracked).where((t) => t == 'Old method text.'), hasLength(2));
    final accepted = WordDeserializer().readBytes(
      WordSerializer().writeBytes(tracked),
    );
    WordRevisions.acceptAll(accepted);
    expect(_texts(accepted).where((t) => t.isNotEmpty).take(3), [
      'Report for {{client}}',
      'Old method text.',
      'The cat sat. A category of cats.',
    ]);
    WordRevisions.rejectAll(tracked);
    expect(_texts(tracked).where((t) => t == 'Old method text.'), hasLength(1));
    final kept = _texts(tracked).where((t) => t.isNotEmpty).toList();
    expect(kept[kept.indexOf('Method') + 1], 'Old method text.');
  });
}
