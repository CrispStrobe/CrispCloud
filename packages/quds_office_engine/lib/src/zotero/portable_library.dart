import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../opc/zip/zip_reader.dart';
import '../opc/zip/zip_writer.dart';

typedef _Row = Map<String, dynamic>;

List<_Row> _rows(_Row doc, String table) =>
    (doc[table] as List<dynamic>).cast<_Row>();

/// An offline CrispZotLib collection. No network, SQLite or path extraction.
/// Opening a ZIP checks every stored file. Pasted manifests are metadata only.
final class PortableZoteroLibrary {
  PortableZoteroLibrary._(this._doc, this._files, [this._checked = false]);
  final bool _checked;
  final _Row _doc;
  final Map<String, Uint8List>? _files;
  static const _manifestLimit = 64 * 1024 * 1024;
  static const _archiveLimit = 256 * 1024 * 1024;
  static const _tables = [
    'records',
    'collections',
    'attachments',
    'unresolved',
    'notes',
    'annotations',
  ];
  static final _id = RegExp(r'^[A-Z0-9]{8}$');

  static String _key(Object? value) {
    if (value is! String || !_id.hasMatch(value)) {
      throw const FormatException('Invalid Zotero key.');
    }
    return value;
  }

  /// Parse a versioned manifest without trusting or opening external files.
  factory PortableZoteroLibrary.fromManifest(Map<String, dynamic> input) {
    final doc = <String, dynamic>{...input};
    final version = doc['format'];
    if (version != 'CrispZotLib/1' && version != 'CrispZotLib/2') {
      throw const FormatException('Unsupported CrispZotLib format.');
    }
    final items = <String>{};
    for (final table in _tables) {
      final children = table == 'notes' || table == 'annotations';
      if (children && version == 'CrispZotLib/1') {
        doc.putIfAbsent(table, () => <_Row>[]);
      }
      final rows = doc[table];
      if (rows is! List ||
          (children && version == 'CrispZotLib/1' && rows.isNotEmpty)) {
        throw FormatException('Invalid $table.');
      }
      final keys = table == 'collections' ? <String>{} : items;
      for (final row in rows) {
        if (row is! _Row || !keys.add(_key(row['key']))) {
          throw FormatException('Invalid or duplicate key in $table.');
        }
      }
      doc[table] = rows.cast<_Row>();
    }
    final parents = <String, String?>{};
    for (final _Row c in _rows(doc, 'collections')) {
      if (c['name'] is! String || (c['name'] as String).trim().isEmpty) {
        throw const FormatException('Missing collection name.');
      }
      parents[c['key'] as String] = c['parent'] == null
          ? null
          : _key(c['parent']);
    }
    final done = <String>{};
    for (final start in parents.keys) {
      final chain = <String>{};
      String? cursor = start;
      while (cursor != null && !done.contains(cursor)) {
        if (!parents.containsKey(cursor) || !chain.add(cursor)) {
          throw const FormatException('Invalid collection hierarchy.');
        }
        cursor = parents[cursor];
      }
      done.addAll(chain);
    }
    final records = <String>{};
    for (final _Row r in _rows(doc, 'records')) {
      final memberships = r['collections'];
      if (memberships is! List ||
          memberships.any((k) => !parents.containsKey(k)) ||
          const [
            'path',
            'filename',
            'linkMode',
            'parentItem',
          ].any(r.containsKey) ||
          r['itemType'] is! String ||
          const ['attachment', 'annotation', 'note'].contains(r['itemType'])) {
        throw const FormatException('Invalid record or collection.');
      }
      records.add(r['key'] as String);
    }
    final pdfs = <String>{};
    final stored = <String>{};
    for (final table in ['attachments', 'unresolved', 'notes', 'annotations']) {
      for (final _Row r in _rows(doc, table)) {
        if (!(table == 'annotations' ? pdfs : records).contains(
          r['parentItem'],
        )) {
          throw FormatException('Orphan in $table.');
        }
        if (table == 'unresolved') continue;
        if (r['itemType'] != table.substring(0, table.length - 1) ||
            (table != 'attachments' &&
                const [
                  'filename',
                  'linkMode',
                  'collections',
                ].any(r.containsKey)) ||
            r.containsKey('path') ||
            r.containsKey('sourcePath')) {
          throw FormatException('Invalid entry in $table.');
        }
        if (table == 'attachments') {
          if (r['linkMode'] == 'linked_url') continue;
          final name = r['filename'];
          if (r['linkMode'] != 'imported_file' ||
              name is! String ||
              name.isEmpty ||
              name == '.' ||
              name == '..' ||
              RegExp(r'[\\/:\x00-\x1f]').hasMatch(name)) {
            throw const FormatException('Invalid stored attachment.');
          }
          stored.add(r['key'] as String);
          if (r['contentType'] == 'application/pdf') {
            pdfs.add(r['key'] as String);
          }
        }
        if (table == 'notes' && r['note'] is! String) {
          throw const FormatException('Invalid note.');
        }
        if (table == 'annotations' &&
            (r['annotationPosition'] is! String ||
                jsonDecode(r['annotationPosition'] as String) is! Map)) {
          throw const FormatException('Invalid annotation position.');
        }
      }
    }
    final hashes = doc['sha256'];
    if (hashes is! _Row ||
        hashes.length != stored.length ||
        stored.any(
          (k) =>
              hashes[k] is! String ||
              !RegExp(r'^[0-9a-f]{64}$').hasMatch(hashes[k] as String),
        )) {
      throw const FormatException('Invalid attachment inventory.');
    }
    final csl = doc.putIfAbsent('csl', () => <String, dynamic>{});
    if (csl is! _Row || csl.keys.any((key) => !records.contains(key))) {
      throw const FormatException('Invalid citation index.');
    }
    for (final entry in csl.entries) {
      final ref = entry.value;
      if (ref is! _Row ||
          ref['type'] is! String ||
          ref['title'] is! String ||
          ref['id'] is! String ||
          !RegExp(
            r'^https?://(?:www\.)?zotero\.org/(?:users/(?:local/[a-zA-Z0-9]{8}|[1-9][0-9]*)|groups/[1-9][0-9]*)/items/[A-Z0-9]{8}$',
          ).hasMatch(ref['id'] as String) ||
          !(ref['id'] as String).endsWith('/items/${entry.key}') ||
          ref['uris'] is! List ||
          (ref['uris'] as List).length != 1 ||
          (ref['uris'] as List).first != ref['id'] ||
          ref.containsKey('uri')) {
        throw const FormatException('Invalid citation metadata.');
      }
    }
    return PortableZoteroLibrary._(doc, null);
  }

  /// Bound both the advertised size and the actual stream from a file picker.
  static Future<Uint8List> readArchive(
    Stream<List<int>> stream, {
    required int size,
    int maxBytes = _archiveLimit,
  }) async {
    if (size < 0 || size > maxBytes || size > _archiveLimit) {
      throw const FormatException('The selected ZIP exceeds the size limit.');
    }
    final result = Uint8List(size);
    var offset = 0;
    await for (final chunk in stream) {
      if (chunk.length > size - offset) {
        throw const FormatException('The ZIP changed size during the read.');
      }
      result.setRange(offset, offset + chunk.length, chunk);
      offset += chunk.length;
    }
    if (offset != size) throw const FormatException('Incomplete ZIP file.');
    return result;
  }

  /// Verified metadata for the editor. Release stored bytes after hashing.
  static PortableZoteroLibrary openReferences(Uint8List bytes) =>
      PortableZoteroLibrary.open(bytes, retainFiles: false);

  /// Direct membership counts. A book in two collections counts once in each.
  List<({String key, String name, int count})> get collectionChoices {
    final counts = <String, int>{};
    for (final item in _rows(_doc, 'records')) {
      for (final key
          in (item['collections'] as List<dynamic>).cast<String>().toSet()) {
        counts.update(key, (n) => n + 1, ifAbsent: () => 1);
      }
    }
    return [
      (key: '', name: 'All references', count: _rows(_doc, 'records').length),
      for (final row in _rows(_doc, 'collections'))
        (
          key: row['key'] as String,
          name: row['name'] as String,
          count: counts[row['key']] ?? 0,
        ),
    ];
  }

  /// Read stored entries only. Never resolve a filename from the manifest.
  factory PortableZoteroLibrary.open(
    Uint8List bytes, {
    bool retainFiles = true,
  }) {
    if (bytes.length > _archiveLimit) {
      throw const FormatException('Library exceeds 256 MiB.');
    }
    final zip = ZipReader.fromBytes(
      bytes,
      maxEntries: 50001,
      rejectDuplicateNames: true,
    );
    var total = 0;
    for (final entry in zip.entries) {
      total += entry.uncompressedSize;
      if (entry.compressionMethod != zipMethodStore ||
          entry.compressedSize != entry.uncompressedSize ||
          total > bytes.length) {
        throw const FormatException('Invalid stored ZIP entry.');
      }
    }
    // Count decoded fields before duplicate names can collapse into one map entry.
    var fields = 0;
    final raw = jsonDecode(
      utf8.decode(zip.read('manifest.json', maxBytes: _manifestLimit)),
      reviver: (key, value) {
        if (key is String) fields++;
        if (value is _Row) fields -= value.length;
        return value;
      },
    );
    if (fields != 0) throw const FormatException('Duplicate manifest field.');
    if (raw is! _Row) throw const FormatException('Missing library manifest.');
    final doc = PortableZoteroLibrary.fromManifest(raw)._doc;
    final hashes = doc['sha256'] as _Row;
    if (zip.entries.length != hashes.length + 1) {
      throw const FormatException('Unexpected ZIP contents.');
    }
    final files = <String, Uint8List>{};
    for (final hash in hashes.entries) {
      final data = zip.read('files/${hash.key}', maxBytes: _archiveLimit);
      if (sha256.convert(data).toString() != hash.value) {
        throw FormatException('Checksum mismatch for ${hash.key}.');
      }
      if (retainFiles) files[hash.key] = data;
    }
    return PortableZoteroLibrary._(doc, retainFiles ? files : null, true);
  }

  /// Only a complete, validated archive can attest to its file contents.
  Map<String, Object?> verificationReport() {
    if (_files == null) throw StateError('Open the complete archive first.');
    return {
      for (final table in _tables)
        if (table != 'unresolved') table: _rows(_doc, table).length,
      'files': _files.length,
      'unresolved': manifest['unresolved'],
      'format': _doc['format'],
      'citations': (_doc['csl'] as _Row).length,
      'archiveVerified': true,
      'libraryFilesChecked': false,
    };
  }

  /// Match two verified exports of the same records, even if the picker
  /// discarded attachment bytes. Never infer a new owner from an item key.
  Map<String, Map<String, dynamic>> restoredCitationLinks(
    PortableZoteroLibrary restored,
  ) {
    if (!_checked || !restored._checked) {
      throw StateError('Open both ZIP archives first.');
    }
    final before = _doc['csl'] as _Row;
    final after = restored._doc['csl'] as _Row;
    _Row normalized(_Row row) => {
      ...row,
      'collections': List<String>.from(row['collections'] as List)..sort(),
    };
    final records = {
      for (final row in _rows(restored._doc, 'records')) row['key']: row,
    };
    final result = <String, Map<String, dynamic>>{};
    final sourceProfiles = <String>{}, targetProfiles = <String>{};
    _Row metadata(_Row ref) => {...ref}
      ..remove('id')
      ..remove('uris');
    for (final row in _rows(_doc, 'records')) {
      final key = row['key'];
      final old = before[key] as _Row?, next = after[key] as _Row?;
      final record = records[key];
      if (old == null ||
          next == null ||
          record == null ||
          !_same(normalized(row), normalized(record))) {
        continue;
      }
      final from = old['id'] as String, to = next['id'] as String;
      final a = Uri.parse(from).pathSegments, b = Uri.parse(to).pathSegments;
      if (a.length != 5 ||
          b.length != 5 ||
          a[2] == b[2] ||
          !_same(metadata(old), metadata(next))) {
        continue;
      }
      sourceProfiles.add(a[2]);
      targetProfiles.add(b[2]);
      result[from] = jsonDecode(jsonEncode(next)) as _Row;
    }
    if (sourceProfiles.length > 1 || targetProfiles.length > 1) {
      throw const FormatException(
        'Choose exports from one original and one restored local library.',
      );
    }
    return result;
  }

  static bool _same(Object? a, Object? b) {
    if (a is List && b is List) {
      return a.length == b.length &&
          a.asMap().entries.every((e) => _same(e.value, b[e.key]));
    }
    if (a is _Row && b is _Row) {
      return a.length == b.length &&
          a.entries.every(
            (e) => b.containsKey(e.key) && _same(e.value, b[e.key]),
          );
    }
    return a == b;
  }

  /// Report keys and differing field names without exposing bibliographic text.
  Map<String, Object?> compare(PortableZoteroLibrary after) {
    if (_files == null || after._files == null) {
      throw StateError('Open both complete archives first.');
    }
    final changes = <String, Object>{};
    for (final table in [..._tables, 'sha256', 'csl']) {
      _Row index(_Row doc) => doc[table] is _Row
          ? doc[table] as _Row
          : {for (final row in _rows(doc, table)) row['key'] as String: row};
      final left = index(_doc), right = index(after._doc);
      final a = left.keys.toSet(), b = right.keys.toSet();
      final added = b.difference(a).toList()..sort();
      final removed = a.difference(b).toList()..sort();
      final changed = <String, List<String>>{};
      for (final key in a.intersection(b).toList()..sort()) {
        if (_same(left[key], right[key])) continue;
        if (table == 'sha256') {
          changed[key] = ['content'];
          continue;
        }
        final old = left[key] as _Row, next = right[key] as _Row;
        final fields = {...old.keys, ...next.keys}.where((field) {
          if (table == 'records' && field == 'collections') {
            return !_same(
              List<String>.from(old[field] as List)..sort(),
              List<String>.from(next[field] as List)..sort(),
            );
          }
          return old.containsKey(field) != next.containsKey(field) ||
              !_same(old[field], next[field]);
        }).toList()..sort();
        if (fields.isNotEmpty) changed[key] = fields;
      }
      if (added.isNotEmpty || removed.isNotEmpty || changed.isNotEmpty) {
        changes[table] = {
          'added': added,
          'removed': removed,
          'changed': changed,
        };
      }
    }
    return {
      'formats': [_doc['format'], after._doc['format']],
      'changes': changes,
    };
  }

  /// A copy of the metadata, including note HTML and PDF annotation positions.
  Map<String, dynamic> get manifest => jsonDecode(jsonEncode(_doc)) as _Row;

  /// Stored file bytes, never an external URL or a linked path.
  Uint8List? attachment(String key) => _files?[key]?.asUnmodifiableView();

  /// Restrict to direct collection membership and/or selected item keys.
  /// Include ancestor collections, all memberships and the full child tree.
  PortableZoteroLibrary select({
    String? collection,
    Iterable<String> keys = const [],
  }) {
    final doc = manifest;
    final collections = {
      for (final _Row c in _rows(doc, 'collections')) c['key'] as String: c,
    };
    if (collection != null && !collections.containsKey(collection)) {
      throw const FormatException('Unknown collection key.');
    }
    final wanted = keys.toSet();
    final selected = <String>{};
    final keep = <String>{};
    final rows = _rows(doc, 'records');
    rows.retainWhere((r) {
      final groups = r['collections'] as List;
      if ((collection != null && !groups.contains(collection)) ||
          (wanted.isNotEmpty && !wanted.contains(r['key']))) {
        return false;
      }
      selected.add(r['key'] as String);
      for (final k in groups) {
        String? id = k as String;
        while (id != null && keep.add(id)) {
          id = collections[id]!['parent'] as String?;
        }
      }
      return true;
    });
    if (selected.isEmpty || !selected.containsAll(wanted)) {
      throw const FormatException('No match for the requested selection.');
    }
    _rows(doc, 'collections').retainWhere((c) => keep.contains(c['key']));
    for (final field in ['attachments', 'notes', 'unresolved']) {
      _rows(doc, field).retainWhere((r) => selected.contains(r['parentItem']));
    }
    final children = {for (final _Row r in _rows(doc, 'attachments')) r['key']};
    _rows(
      doc,
      'annotations',
    ).retainWhere((r) => children.contains(r['parentItem']));
    (doc['sha256'] as _Row).removeWhere((k, v) => !children.contains(k));
    (doc['csl'] as _Row).removeWhere((k, v) => !selected.contains(k));
    return PortableZoteroLibrary._(
      PortableZoteroLibrary.fromManifest(doc)._doc,
      _files == null
          ? null
          : {
              for (final e in _files.entries)
                if (children.contains(e.key)) e.key: e.value,
            },
    );
  }

  /// Repack verified bytes for restoration by CrispZotLib.
  Uint8List toBytes() {
    final files = _files;
    if (files == null) {
      throw StateError('A manifest alone cannot verify stored files.');
    }
    final writer = ZipWriter();
    final json = utf8.encode(jsonEncode(_doc));
    if (json.length > _manifestLimit) {
      throw const FormatException('Manifest too large.');
    }
    writer.addFile('manifest.json', json, store: true);
    for (final entry in files.entries) {
      writer.addFile('files/${entry.key}', entry.value, store: true);
    }
    return writer.close();
  }

  /// Zotero's own CSL takes priority. Older files get offline references
  /// without a fabricated personal or group library URI.
  List<Map<String, dynamic>> citations({String? collection}) {
    final csl = _doc['csl'] as _Row;
    final refs = <Map<String, dynamic>>[];
    for (final _Row row in _rows(_doc, 'records')) {
      if (collection != null &&
          !(row['collections'] as List<dynamic>).contains(collection)) {
        continue;
      }
      if (refs.length == 500) {
        throw const FormatException('Select up to 500 sources.');
      }
      final ref = csl[row['key']];
      if (ref != null) {
        refs.add(jsonDecode(jsonEncode(ref)) as _Row);
        continue;
      }
      final title = row['title'];
      if (title is! String || title.trim().isEmpty) {
        throw FormatException('Missing title for ${row['key']}.');
      }
      final authors = <String, List<_Row>>{};
      for (final c in (row['creators'] as List? ?? const [])) {
        if (c is! _Row) continue;
        final role = c['creatorType'];
        if (!const ['author', 'editor', 'translator'].contains(role)) continue;
        (authors[role as String] ??= []).add(
          c['name'] != null
              ? {'literal': c['name']}
              : {'family': c['lastName'] ?? '', 'given': c['firstName'] ?? ''},
        );
      }
      final year = RegExp(
        r'\b[0-9]{4}\b',
      ).firstMatch('${row['date']}')?.group(0);
      refs.add({
        'id': 'crispzot-${row['key']}',
        'title': title,
        ...authors,
        'type':
            const {
              'bookSection': 'chapter',
              'journalArticle': 'article-journal',
              'conferencePaper': 'paper-conference',
              'webpage': 'webpage',
              'book': 'book',
              'report': 'report',
              'thesis': 'thesis',
              'newspaperArticle': 'article-newspaper',
              'magazineArticle': 'article-magazine',
            }[row['itemType']] ??
            'article',
        if (year != null)
          'issued': {
            'date-parts': [
              [int.parse(year)],
            ],
          },
        for (final name in [
          'DOI',
          'ISBN',
          'ISSN',
          'publisher',
          'volume',
          'issue',
          'edition',
          'language',
        ])
          if (row[name] != null) name: row[name],
        if (row['publicationTitle'] != null || row['bookTitle'] != null)
          'container-title': row['publicationTitle'] ?? row['bookTitle'],
        if (row['place'] != null) 'publisher-place': row['place'],
        if (row['pages'] != null) 'page': row['pages'],
        if (row['url'] != null) 'URL': row['url'],
      });
    }
    if (refs.isEmpty ||
        refs.length > 500 ||
        utf8.encode(jsonEncode(refs)).length > 1024 * 1024) {
      throw const FormatException('Select 1–500 sources within 1 MiB.');
    }
    return refs;
  }
}
