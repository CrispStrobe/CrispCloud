import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:quds_office_engine/src/opc/zip/zip_writer.dart';
import 'package:quds_office_engine/src/zotero/portable_library.dart';
import 'package:test/test.dart';

const _uri = 'http://zotero.org/users/local/abcDEFGH/items/BBBBBBBB';
final _file = utf8.encode('PDF fixture');

Map<String, dynamic> _manifest() => <String, dynamic>{
  'format': 'CrispZotLib/2',
  'collections': [
    {'key': 'DDDDDDDD', 'name': 'Child', 'parent': 'CCCCCCCC'},
    {'key': 'CCCCCCCC', 'name': 'Parent', 'parent': null},
  ],
  'records': [
    {
      'key': 'BBBBBBBB',
      'title': 'Notes',
      'itemType': 'book',
      'collections': ['DDDDDDDD'],
    },
    {
      'key': 'AAAAAAAA',
      'title': 'مقدمة',
      'itemType': 'journalArticle',
      'collections': <String>[],
      'date': '2024-02',
      'creators': [
        {'creatorType': 'author', 'lastName': 'Test'},
      ],
    },
  ],
  'notes': [
    {
      'key': 'EEEEEEEE',
      'itemType': 'note',
      'note': '<p>Text</p>',
      'parentItem': 'BBBBBBBB',
    },
  ],
  'attachments': [
    {
      'key': 'FFFFFFFF',
      'parentItem': 'BBBBBBBB',
      'itemType': 'attachment',
      'linkMode': 'imported_file',
      'contentType': 'application/pdf',
      'filename': 'Über.pdf',
    },
  ],
  'annotations': [
    {
      'key': 'GGGGGGGG',
      'parentItem': 'FFFFFFFF',
      'itemType': 'annotation',
      'annotationPosition': '{"pageIndex":0}',
      'annotationText': 'Text',
    },
  ],
  'unresolved': [
    {'key': 'HHHHHHHH', 'parentItem': 'AAAAAAAA', 'reason': 'external'},
  ],
  'sha256': {'FFFFFFFF': sha256.convert(_file).toString()},
  'csl': {
    'BBBBBBBB': {
      'id': _uri,
      'uris': [_uri],
      'type': 'book',
      'title': 'Native title',
    },
  },
};

Uint8List _zip(
  Map<String, dynamic> doc, {
  bool corrupt = false,
  bool extra = false,
}) {
  final writer = ZipWriter()
    ..addFile('manifest.json', utf8.encode(jsonEncode(doc)), store: true)
    ..addFile('files/FFFFFFFF', corrupt ? [1] : _file, store: true);
  if (extra) writer.addFile('../unknown', [1], store: true);
  return writer.close();
}

void main() {
  test('restore ignores membership order but rejects ambiguous profiles', () {
    PortableZoteroLibrary make(
      String first,
      String second, {
      bool reverse = false,
    }) {
      final doc = _manifest();
      final rows = (doc['records'] as List<Object?>)
          .cast<Map<String, dynamic>>();
      rows.first['collections'] = reverse
          ? ['CCCCCCCC', 'DDDDDDDD']
          : ['DDDDDDDD', 'CCCCCCCC'];
      final csl = <String, dynamic>{};
      doc['csl'] = csl;
      for (final row in rows) {
        final key = row['key'] as String;
        final profile = key == 'AAAAAAAA' ? first : second;
        final uri = 'http://zotero.org/users/local/$profile/items/$key';
        csl[key] = {
          'id': uri,
          'uris': [uri],
          'type': 'book',
          'title': row['title'],
        };
      }
      return PortableZoteroLibrary.openReferences(_zip(doc));
    }

    final original = make('ORIGINAL', 'ORIGINAL');
    expect(
      original.restoredCitationLinks(
        make('RESTORED', 'RESTORED', reverse: true),
      ),
      hasLength(2),
    );
    expect(
      () => original.restoredCitationLinks(make('RESTORED', 'DIFFERNT')),
      throwsFormatException,
    );
  });

  test(
    'restore links need two verified copies, matching record and native CSL',
    () {
      final before = PortableZoteroLibrary.openReferences(_zip(_manifest()));
      final doc = _manifest();
      final ref =
          (doc['csl'] as Map<String, dynamic>)['BBBBBBBB']
              as Map<String, dynamic>;
      final uri = _uri.replaceFirst('abcDEFGH', 'Restored');
      ref
        ..['id'] = uri
        ..['uris'] = [uri];
      Map<String, Map<String, dynamic>> links() => before.restoredCitationLinks(
        PortableZoteroLibrary.openReferences(_zip(doc)),
      );
      expect(links()[_uri]!['id'], uri);
      expect(before.restoredCitationLinks(before), isEmpty);
      expect(
        () => before.restoredCitationLinks(
          PortableZoteroLibrary.fromManifest(doc),
        ),
        throwsStateError,
      );
      ref['title'] = 'Unrelated';
      expect(links(), isEmpty);
      ref['title'] = 'Native title';
      ((doc['records'] as List<Object?>).first
              as Map<String, dynamic>)['title'] =
          'Unrelated';
      expect(links(), isEmpty);
    },
  );

  test('duplicate JSON fields cannot shadow a valid manifest', () {
    final json = jsonEncode(
      _manifest(),
    ).replaceFirst('{', '{"format":"invalid",');
    final writer = ZipWriter()
      ..addFile('manifest.json', utf8.encode(json), store: true)
      ..addFile('files/FFFFFFFF', _file, store: true);
    final bytes = writer.close();
    expect(() => PortableZoteroLibrary.open(bytes), throwsFormatException);
  });

  test('verified archives report changes by key and field', () {
    final original = PortableZoteroLibrary.open(_zip(_manifest()));
    final report = original.verificationReport();
    expect(report['files'], 1);
    expect(report['archiveVerified'], isTrue);
    expect(report['libraryFilesChecked'], isFalse);
    expect(original.compare(original)['changes'], isEmpty);
    final doc = _manifest();
    ((doc['records'] as List<Object?>).first as Map<String, dynamic>)['title'] =
        'New';
    final other = PortableZoteroLibrary.open(_zip(doc));
    expect(original.compare(other)['changes'], {
      'records': {
        'added': <String>[],
        'removed': <String>[],
        'changed': {
          'BBBBBBBB': ['title'],
        },
      },
    });
    expect(
      PortableZoteroLibrary.fromManifest(doc).verificationReport,
      throwsStateError,
    );
  });

  test(
    'picker checks stream length and verifies files before returning references',
    () async {
      final bytes = _zip(_manifest());
      final read = await PortableZoteroLibrary.readArchive(
        Stream<List<int>>.fromIterable([
          bytes.sublist(0, 17),
          bytes.sublist(17),
        ]),
        size: bytes.length,
      );
      final library = PortableZoteroLibrary.openReferences(read);
      expect(library.collectionChoices.map((e) => e.count), [2, 1, 0]);
      expect(library.citations(collection: 'DDDDDDDD').single['id'], _uri);
      expect(library.attachment('FFFFFFFF'), isNull);
      expect(library.toBytes, throwsStateError);
      expect(
        () => PortableZoteroLibrary.openReferences(
          _zip(_manifest(), corrupt: true),
        ),
        throwsFormatException,
      );
    },
  );

  test('picker refuses oversized, truncated and growing inputs', () async {
    for (final size in [1, 3, 7]) {
      await expectLater(
        PortableZoteroLibrary.readArchive(
          Stream<List<int>>.value([1, 2]),
          size: size,
          maxBytes: 4,
        ),
        throwsFormatException,
      );
    }
  });

  test(
    'a small collection remains citable in a library over the editor limit',
    () {
      final doc = _manifest();
      (doc['records'] as List<dynamic>).addAll(<Map<String, Object>>[
        for (var i = 0; i < 500; i++)
          {
            'key': i.toString().padLeft(8, '0'),
            'itemType': 'book',
            'title': 'Book $i',
            'collections': <String>[],
          },
      ]);
      final library = PortableZoteroLibrary.openReferences(_zip(doc));
      expect(() => library.citations(), throwsFormatException);
      expect(library.citations(collection: 'DDDDDDDD').single['id'], _uri);
    },
  );

  test(
    'a collection selection keeps parents, notes, PDF highlights and bytes',
    () {
      final original = PortableZoteroLibrary.open(_zip(_manifest()));
      final selected = original.select(collection: 'DDDDDDDD');
      final read = PortableZoteroLibrary.open(selected.toBytes());
      expect(read.manifest['collections'], hasLength(2));
      expect(read.manifest['notes'], _manifest()['notes']);
      expect(read.manifest['annotations'], _manifest()['annotations']);
      expect(read.attachment('FFFFFFFF'), _file);
      expect(read.manifest['unresolved'], isEmpty);
      expect(read.citations().single['id'], _uri);
      expect(read.citations().single['title'], 'Native title');
      expect(original.manifest['records'], hasLength(2));
    },
  );
  test(
    'a selection without the file omits its annotations and CSL aliases',
    () {
      final read = PortableZoteroLibrary.open(
        _zip(_manifest()),
      ).select(keys: ['AAAAAAAA']);
      final result = PortableZoteroLibrary.open(read.toBytes());
      expect(result.manifest['annotations'], isEmpty);
      expect(result.manifest['sha256'], isEmpty);
      expect(result.manifest['csl'], isEmpty);
      expect(result.manifest['unresolved'], hasLength(1));
      expect(result.attachment('FFFFFFFF'), isNull);
    },
  );
  test(
    'old manifests produce offline CSL without invented Zotero identities',
    () {
      final doc = _manifest()
        ..remove('notes')
        ..remove('annotations')
        ..remove('csl')
        ..['format'] = 'CrispZotLib/1';
      final ref = PortableZoteroLibrary.open(_zip(doc)).citations().last;
      expect(ref['title'], 'مقدمة');
      expect(ref['type'], 'article-journal');
      expect(ref['issued'], {
        'date-parts': [
          [2024],
        ],
      });
      expect(ref['author'], [
        {'family': 'Test', 'given': ''},
      ]);
      expect(ref.containsKey('uris'), isFalse);
    },
  );
  test('refuses mismatched hashes and unexpected ZIP entries', () {
    expect(
      () => PortableZoteroLibrary.open(_zip(_manifest(), corrupt: true)),
      throwsFormatException,
    );
    expect(
      () => PortableZoteroLibrary.open(_zip(_manifest(), extra: true)),
      throwsFormatException,
    );
  });
  test('refuses a cycle, an orphan and a misleading citation identity', () {
    for (final change in [
      {
        'collections': [
          {'key': 'DDDDDDDD', 'name': 'Child', 'parent': 'DDDDDDDD'},
        ],
      },
      {
        'annotations': [
          {
            'key': 'ZZZZZZZZ',
            'itemType': 'annotation',
            'parentItem': 'BBBBBBBB',
            'annotationPosition': '{}',
          },
        ],
      },
      {
        'csl': {
          'AAAAAAAA': {
            'id': _uri,
            'uris': [_uri],
            'title': 'a',
            'type': 'book',
          },
        },
      },
    ]) {
      expect(
        () => PortableZoteroLibrary.fromManifest({..._manifest(), ...change}),
        throwsFormatException,
      );
    }
  });
  test('unverified metadata cannot be saved as a verified ZIP', () {
    final metadata = PortableZoteroLibrary.fromManifest(_manifest());
    expect(metadata.toBytes, throwsStateError);
    expect(() => metadata.select(keys: ['XXXXXXXX']), throwsFormatException);
  });
}
