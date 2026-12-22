import 'dart:convert';
import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:quds_office_engine/src/automation/office_operations.dart';
import 'package:quds_office_engine/src/word/serial/word_ai_origin_io.dart';
import 'package:test/test.dart';

const _main = '/word/document.xml';
const _carrierPath = '/customXml/crispOfficeAiOrigin.json';

WmlDocument _document(List<String> paragraphs) => WmlDocument(
  sections: <WmlSection>[
    WmlSection(
      blocks: <WmlBlock>[
        for (final text in paragraphs)
          WmlParagraph(inlines: <WmlInline>[WmlRun(text: text)]),
      ],
    ),
  ],
);

OfficeAiOriginEntry _entry(
  WmlDocument document, {
  int start = 0,
  int? end,
  String model = 'test-model',
}) {
  final body = document.aiOriginBodyText;
  final stop = end ?? body.length;
  return OfficeAiOriginEntry.create(
    origin: OfficeAiOrigin.create(
      text: body.substring(start, stop),
      providerId: 'nebius',
      endpointOrigin: 'https://api.studio.nebius.com',
      requestedModel: model,
      task: 'draft',
      recordedAtUtc: DateTime.utc(2026, 12, 16),
    ),
    bodyText: body,
    start: start,
    end: stop,
  );
}

void _record(WmlDocument document, OfficeAiOriginEntry entry) =>
    OfficeOperationCatalog.apply(document, 'docx.recordAiOrigin', {
      'entry': entry.toJson(),
    });

PackagePart _carrier(OpcPackage package, {String main = _main}) {
  final relationships = package.relationshipsFor(main);
  final relationship = relationships
      .byType(WordAiOriginIo.relationshipType)
      .single;
  return package.getPart(relationships.resolve(relationship))!;
}

OfficeAiOriginVerification _verify(WmlDocument document) =>
    OfficeAiOriginData.verifyOptional(
      document.aiOrigin,
      document.aiOriginBodyText,
    );

Uint8List _replaceOdtMetadata(Uint8List bytes, String Function(String) update) {
  final source = ZipReader.fromBytes(bytes);
  final output = ZipWriter();
  for (final entry in source.entries) {
    output.addFile(
      entry.fileName,
      entry.fileName == 'meta.xml'
          ? utf8.encode(update(utf8.decode(source.read(entry.fileName))))
          : source.read(entry.fileName),
      store: entry.fileName == 'mimetype',
    );
  }
  return output.close();
}

void main() {
  test(
    'shared operation records exact UTF-16 body range and honest inspect',
    () {
      final document = _document(['Before', 'Generated 😀 نص', 'After']);
      final entry = _entry(document, start: 7, end: 22);
      _record(document, entry);
      expect(_verify(document).status, OfficeAiOriginStatus.matching);
      final inspection = OfficeOperationCatalog.inspect(document);
      final report = inspection['aiOrigin']! as Map<String, Object?>;
      expect(report['status'], 'matching');
      expect(report['matchingEntries'], 1);
      expect(report['assertion'], 'self-declared');
      expect(report['authenticated'], false);
      expect(document.aiOrigin!.manifest!.entries.single.start, 7);
      expect(
        OfficeOperationCatalog.fields(OfficeMacroFormat.docx)['recordAiOrigin'],
        ['entry'],
      );
    },
  );

  test('unmarked inspection explicitly reports absent', () {
    final document = WmlDocument.empty(text: 'Human text');
    final report =
        OfficeOperationCatalog.inspect(document)['aiOrigin']!
            as Map<String, Object?>;
    expect(report['status'], 'absent');
    expect(report['entryCount'], 0);
    expect(report['authenticated'], false);
  });

  test('stale full-body binding is never moved to an identical substring', () {
    final document = _document(['same', 'old']);
    final original = _entry(document, end: 4);
    _record(document, original);
    OfficeOperationCatalog.apply(document, 'docx.replaceText', {
      'paragraph': 1,
      'text': 'new',
    });
    expect(_verify(document).status, OfficeAiOriginStatus.changedOrUnbound);
    expect(_verify(document).matchingEntries, 0);
    // Both claims may occupy the same range across different body revisions.
    _record(document, _entry(document, end: 4, model: 'second-model'));
    final entries = document.aiOrigin!.manifest!.entries;
    expect(entries, hasLength(2));
    expect(entries.first.bodySha256, original.bodySha256);
    expect(entries.first.matchesBody(document.aiOriginBodyText), isFalse);
    expect(_verify(document).matchingEntries, 1);
    expect(_verify(document).status, OfficeAiOriginStatus.changedOrUnbound);
  });

  test('record rejects stale body and mismatching range without mutation', () {
    final document = WmlDocument.empty(text: 'same fake');
    final original = _entry(document, end: 4);
    final wrongRange = <String, Object?>{
      ...original.toJson(),
      'start': 5,
      'end': 9,
    };
    expect(
      () => OfficeOperationCatalog.apply(document, 'docx.recordAiOrigin', {
        'entry': wrongRange,
      }),
      throwsArgumentError,
    );
    expect(document.aiOrigin, isNull);
    OfficeOperationCatalog.apply(document, 'docx.replaceText', {
      'paragraph': 0,
      'text': 'same edit',
    });
    expect(() => _record(document, original), throwsArgumentError);
    expect(document.aiOrigin, isNull);
    expect(document.aiOriginBodyText, 'same edit');
  });

  test('record preserves existing data when exact duplicate is refused', () {
    final document = WmlDocument.empty(text: 'Generated');
    final entry = _entry(document);
    _record(document, entry);
    final before = document.aiOrigin;
    expect(
      () => _record(document, entry),
      throwsA(anyOf(isA<ArgumentError>(), isA<FormatException>())),
    );
    expect(identical(document.aiOrigin, before), isTrue);
  });

  test('record cannot overwrite malformed imported declaration', () {
    final document = WmlDocument.empty(text: 'Generated')
      ..aiOrigin = OfficeAiOriginData.parse('{broken');
    final before = document.aiOrigin;
    expect(() => _record(document, _entry(document)), throwsUnsupportedError);
    expect(identical(document.aiOrigin, before), isTrue);
    expect(_verify(document).status, OfficeAiOriginStatus.malformed);
  });

  test('record refuses aggregate entry overflow without losing history', () {
    final document = WmlDocument.empty(text: 'Generated');
    document.aiOrigin = OfficeAiOriginData.fromManifest(
      OfficeAiOriginManifest.create(
        bodyText: document.aiOriginBodyText,
        entries: <OfficeAiOriginEntry>[
          for (var index = 0; index < 128; index++)
            _entry(document, model: 'model-$index'),
        ],
      ),
    );
    final before = document.aiOrigin;
    expect(
      () => _record(document, _entry(document, model: 'too-many')),
      throwsA(anyOf(isA<ArgumentError>(), isA<FormatException>())),
    );
    expect(identical(document.aiOrigin, before), isTrue);
    expect(document.aiOrigin!.manifest!.entries, hasLength(128));
  });

  test('record keeps native protection and strict-field admission', () {
    final document = WmlDocument.empty(text: 'Generated');
    final entry = _entry(document);
    document.restrictEditing = true;
    expect(() => _record(document, entry), throwsUnsupportedError);
    expect(document.aiOrigin, isNull);
    document.restrictEditing = false;
    expect(
      () => OfficeOperationCatalog.apply(document, 'docx.recordAiOrigin', {
        'entry': entry.toJson(),
        'trust': true,
      }),
      throwsArgumentError,
    );
    expect(document.aiOrigin, isNull);
  });

  test('DOCX save/reopen preserves exact carrier and binding', () {
    final document = _document(['Generated 😀 text', 'Second paragraph']);
    _record(document, _entry(document));
    final original = document.aiOrigin!.rawJson;
    final bytes = WordSerializer().writeBytes(document);
    final reopened = WordDeserializer().readBytes(bytes);
    expect(reopened.aiOrigin!.rawJson, original);
    expect(reopened.aiOriginBodyText, document.aiOriginBodyText);
    expect(_verify(reopened).status, OfficeAiOriginStatus.matching);
    final stored = _carrier(reopened.package!);
    expect(stored.contentType, WordAiOriginIo.contentType);
    expect(stored.readText(), original);
  });

  test('DOCX save does not silently rebind a changed declaration', () {
    final document = _document(['same', 'old']);
    _record(document, _entry(document, end: 4));
    final original = document.aiOrigin!.rawJson;
    OfficeOperationCatalog.apply(document, 'docx.replaceText', {
      'paragraph': 1,
      'text': 'new',
    });
    final reopened = WordDeserializer().readBytes(
      WordSerializer().writeBytes(document),
    );
    expect(reopened.aiOrigin!.rawJson, original);
    expect(_verify(reopened).status, OfficeAiOriginStatus.changedOrUnbound);
    expect(_verify(reopened).matchingEntries, 0);
  });

  test('DOCX carrier collision and unrelated custom XML remain intact', () {
    final document = WmlDocument.empty(text: 'Generated');
    final package = WordSerializer().write(document);
    const unrelated = '{"unrelated":"retain"}';
    const customXml = '<data xmlns="urn:unrelated">Keep exactly</data>';
    package.createPart(
      _carrierPath,
      'application/json',
      utf8.encode(unrelated),
    );
    package.createPart(
      '/customXml/item1.xml',
      'application/xml',
      utf8.encode(customXml),
    );
    package
        .relationshipsFor(_main)
        .add(
          type: RelationshipTypes.customXml,
          target: '../customXml/item1.xml',
          id: 'keepCustomXml',
        );
    _record(document, _entry(document));
    final reopened = WordDeserializer().readBytes(
      WordSerializer().writeBytes(document),
    );
    final saved = reopened.package!;
    expect(saved.getPart(_carrierPath)!.readText(), unrelated);
    expect(saved.getPart('/customXml/item1.xml')!.readText(), customXml);
    expect(saved.relationshipsFor(_main).byId('keepCustomXml'), isNotNull);
    expect(_carrier(saved).uri, '/customXml/crispOfficeAiOrigin2.json');
    expect(_verify(reopened).status, OfficeAiOriginStatus.matching);
  });

  test('DOCX follows actual main-part ownership, independent of pathname', () {
    const main = '/office/content/body.xml';
    final package = OpcPackage.empty();
    package.createPart(
      main,
      OfficeContentTypes.wordMain,
      utf8.encode(
        '<w:document xmlns:w="${OfficeNamespaces.w}"><w:body>'
        '<w:p><w:r><w:t>Generated</w:t></w:r></w:p>'
        '<w:sectPr/></w:body></w:document>',
      ),
    );
    package.packageRelationships.add(
      type: RelationshipTypes.officeDocument,
      target: main.substring(1),
    );
    final document = WordDeserializer().read(package);
    _record(document, _entry(document));
    final reopened = WordDeserializer().readBytes(
      WordSerializer().writeBytes(document),
    );
    expect(
      _carrier(reopened.package!, main: main).readText(),
      document.aiOrigin!.rawJson,
    );
    expect(
      reopened.package!
          .relationshipsFor(_main)
          .byType(WordAiOriginIo.relationshipType),
      isEmpty,
    );
    expect(_verify(reopened).status, OfficeAiOriginStatus.matching);
  });

  test('saved metadata cannot resurrect after restoring null snapshot', () {
    final document = WmlDocument.empty(text: 'Generated');
    _record(document, _entry(document));
    final after = document.aiOrigin;
    final first = WordSerializer().write(document);
    final originalPath = _carrier(first).uri;
    document.aiOrigin = null;
    final cleared = WordDeserializer().readBytes(
      WordSerializer().writeBytes(document),
    );
    expect(cleared.aiOrigin, isNull);
    expect(cleared.package!.getPart(originalPath), isNull);
    document.aiOrigin = after;
    final restored = WordDeserializer().readBytes(
      WordSerializer().writeBytes(document),
    );
    expect(restored.aiOrigin!.rawJson, after!.rawJson);
    expect(_verify(restored).status, OfficeAiOriginStatus.matching);
  });

  test('shared carrier is detached without changing another owner', () {
    final document = WmlDocument.empty(text: 'Generated');
    _record(document, _entry(document));
    final package = WordSerializer().write(document);
    final previous = _carrier(package);
    final raw = previous.readText();
    package
        .relationshipsFor(_main)
        .add(
          type: 'urn:other:owns-data',
          target: OpcUris.relativize(_main, previous.uri),
          id: 'otherOwner',
        );
    _record(document, _entry(document, model: 'second-model'));
    WordSerializer().write(document);
    expect(_carrier(package).uri, isNot(previous.uri));
    expect(package.getPart(previous.uri)!.readText(), raw);
    document.aiOrigin = null;
    WordSerializer().write(document);
    expect(package.getPart(previous.uri)!.readText(), raw);
    expect(package.relationshipsFor(_main).byId('otherOwner'), isNotNull);
    expect(WordDeserializer().read(package).aiOrigin, isNull);
  });

  test('unowned namesake does not become an active declaration', () {
    final document = WmlDocument.empty(text: 'Generated');
    final package = WordSerializer().write(document);
    final raw = OfficeAiOriginData.fromManifest(
      OfficeAiOriginManifest.create(
        bodyText: document.aiOriginBodyText,
        entries: [_entry(document)],
      ),
    ).rawJson;
    package.createPart(
      _carrierPath,
      WordAiOriginIo.contentType,
      utf8.encode(raw),
    );
    final reopened = WordDeserializer().read(package);
    expect(reopened.aiOrigin, isNull);
    WordSerializer().write(reopened);
    expect(package.getPart(_carrierPath)!.readText(), raw);
  });

  test(
    'ambiguous owned carriers refuse import and save before body mutation',
    () {
      final document = WmlDocument.empty(text: 'Generated');
      _record(document, _entry(document));
      final package = WordSerializer().write(document);
      package.createPart(
        '/customXml/second.json',
        WordAiOriginIo.contentType,
        utf8.encode(document.aiOrigin!.rawJson),
      );
      package
          .relationshipsFor(_main)
          .add(
            type: WordAiOriginIo.relationshipType,
            target: '../customXml/second.json',
          );
      final before = package.getPart(_main)!.readText();
      expect(() => WordDeserializer().read(package), throwsFormatException);
      document.paragraphs.first.inlines = [WmlRun(text: 'Do not publish')];
      expect(() => WordSerializer().write(document), throwsFormatException);
      expect(package.getPart(_main)!.readText(), before);
      expect(package.getPart('/customXml/second.json'), isNotNull);
    },
  );

  test('external or wrong-content-type carriers refuse import', () {
    for (final external in [false, true]) {
      final package = WordSerializer().write(WmlDocument.empty(text: 'Text'));
      if (!external) {
        package.createPart(
          '/unrelated.json',
          'application/json',
          utf8.encode('{}'),
        );
      }
      package
          .relationshipsFor(_main)
          .add(
            type: WordAiOriginIo.relationshipType,
            target: external
                ? 'https://example.invalid/origin.json'
                : '/unrelated.json',
            targetMode: external
                ? RelationshipTargetMode.external
                : RelationshipTargetMode.internal,
          );
      expect(() => WordDeserializer().read(package), throwsFormatException);
    }
  });

  test('oversized owned carrier is refused before JSON decoding', () {
    final package = WordSerializer().write(WmlDocument.empty(text: 'Text'));
    package.createPart(
      _carrierPath,
      WordAiOriginIo.contentType,
      Uint8List(256 * 1024 + 1),
    );
    package
        .relationshipsFor(_main)
        .add(
          type: WordAiOriginIo.relationshipType,
          target: '../customXml/crispOfficeAiOrigin.json',
        );
    expect(() => WordDeserializer().read(package), throwsFormatException);
  });

  for (final editableZotero in [false, true]) {
    test(
      'ODT ${editableZotero ? 'editable' : 'ordinary'} export retains binding',
      () async {
        final document = _document(['Generated 😀 نص', 'Second paragraph']);
        _record(document, _entry(document));
        final bytes = editableZotero
            ? OdtDocumentWriter.writeEditableZoteroBytes(document)
            : OdtDocumentWriter.writeBytes(document);
        final reopened = await OdtDocumentReader.readBytes(bytes);
        expect(reopened.aiOrigin!.rawJson, document.aiOrigin!.rawJson);
        expect(reopened.aiOriginBodyText, document.aiOriginBodyText);
        expect(_verify(reopened).status, OfficeAiOriginStatus.matching);
        final docx = WordDeserializer().readBytes(
          WordSerializer().writeBytes(reopened),
        );
        expect(_verify(docx).status, OfficeAiOriginStatus.matching);
      },
    );
  }

  test(
    'ODT clear ignores archived old metadata on later DOCX/ODT saves',
    () async {
      final document = WmlDocument.empty(text: 'Generated');
      _record(document, _entry(document));
      final imported = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(document),
      );
      expect(
        imported.package!.getPart('/customXml/qudsOdtMetadata.xml'),
        isNotNull,
      );
      imported.aiOrigin = null;
      final docx = WordDeserializer().readBytes(
        WordSerializer().writeBytes(imported),
      );
      expect(docx.aiOrigin, isNull);
      final odt = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(docx),
      );
      expect(odt.aiOrigin, isNull);
    },
  );

  test(
    'ODT duplicate named declarations are refused instead of choosing one',
    () async {
      final document = WmlDocument.empty(text: 'Generated');
      _record(document, _entry(document));
      final bytes = _replaceOdtMetadata(
        OdtDocumentWriter.writeBytes(document),
        (xml) {
          final start = xml.indexOf('<meta:user-defined');
          final end =
              xml.indexOf('</meta:user-defined>', start) +
              '</meta:user-defined>'.length;
          final carrier = xml.substring(start, end);
          return xml.replaceFirst('</office:meta>', '$carrier</office:meta>');
        },
      );
      await expectLater(
        OdtDocumentReader.readBytes(bytes),
        throwsFormatException,
      );
    },
  );

  test('ODT wrong namespace does not create active provenance', () async {
    final document = WmlDocument.empty(text: 'Generated');
    _record(document, _entry(document));
    final bytes = _replaceOdtMetadata(OdtDocumentWriter.writeBytes(document), (
      xml,
    ) {
      return xml.replaceFirst(
        'meta:name="${WordAiOriginIo.odtMetadataName}"',
        'xmlns:other="urn:unrelated" other:name="${WordAiOriginIo.odtMetadataName}"',
      );
    });
    final reopened = await OdtDocumentReader.readBytes(bytes);
    expect(reopened.aiOrigin, isNull);
  });

  test(
    'malformed carrier survives DOCX and ODT without becoming absent',
    () async {
      const raw = ' {broken <&> "text"\r\n\u0001';
      final document = WmlDocument.empty(text: 'Text')
        ..aiOrigin = OfficeAiOriginData.parse(raw);
      final docx = WordDeserializer().readBytes(
        WordSerializer().writeBytes(document),
      );
      expect(docx.aiOrigin!.rawJson, raw);
      expect(_verify(docx).status, OfficeAiOriginStatus.malformed);
      final odt = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(docx),
      );
      expect(odt.aiOrigin!.rawJson, raw);
      expect(_verify(odt).status, OfficeAiOriginStatus.malformed);
    },
  );

  test('unknown extension data survives unchanged and blocks append', () async {
    final document = WmlDocument.empty(text: 'Generated');
    _record(document, _entry(document));
    final manifest = document.aiOrigin!.manifest!;
    final raw = jsonEncode(<String, Object?>{
      ...manifest.toJson(),
      'futureMeaning': <String, Object?>{'mustRemain': true},
    });
    document.aiOrigin = OfficeAiOriginData.parse(raw);
    expect(_verify(document).status, OfficeAiOriginStatus.unsupported);
    expect(() => _record(document, _entry(document)), throwsUnsupportedError);
    final docx = WordDeserializer().readBytes(
      WordSerializer().writeBytes(document),
    );
    final odt = await OdtDocumentReader.readBytes(
      OdtDocumentWriter.writeBytes(docx),
    );
    expect(docx.aiOrigin!.rawJson, raw);
    expect(odt.aiOrigin!.rawJson, raw);
    expect(_verify(odt).status, OfficeAiOriginStatus.unsupported);
  });

  test('malformed ODT base64 is retained and never reported absent', () async {
    final document = WmlDocument.empty(text: 'Generated');
    _record(document, _entry(document));
    final bytes = _replaceOdtMetadata(OdtDocumentWriter.writeBytes(document), (
      xml,
    ) {
      final start = xml.indexOf('base64:');
      final end = xml.indexOf('</meta:user-defined>', start);
      return xml.replaceRange(start, end, 'base64:invalid!');
    });
    final reopened = await OdtDocumentReader.readBytes(bytes);
    expect(reopened.aiOrigin!.rawJson, 'base64:invalid!');
    expect(_verify(reopened).status, OfficeAiOriginStatus.malformed);
    final savedAgain = await OdtDocumentReader.readBytes(
      OdtDocumentWriter.writeBytes(reopened),
    );
    expect(savedAgain.aiOrigin!.rawJson, 'base64:invalid!');
    expect(_verify(savedAgain).status, OfficeAiOriginStatus.malformed);
  });

  test(
    'ODT accepts a bounded raw JSON property from another producer',
    () async {
      final document = WmlDocument.empty(text: 'Generated');
      _record(document, _entry(document));
      final raw = document.aiOrigin!.rawJson;
      final bytes = _replaceOdtMetadata(
        OdtDocumentWriter.writeBytes(document),
        (xml) {
          final start = xml.indexOf('base64:');
          final end = xml.indexOf('</meta:user-defined>', start);
          return xml.replaceRange(start, end, encodeXmlText(raw));
        },
      );
      final reopened = await OdtDocumentReader.readBytes(bytes);
      expect(reopened.aiOrigin!.rawJson, raw);
      expect(_verify(reopened).status, OfficeAiOriginStatus.matching);
    },
  );
}
