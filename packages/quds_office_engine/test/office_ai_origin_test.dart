import 'dart:convert';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  group('declared output origin', () {
    test('hashes UTF-8 while measuring normalized UTF-16', () {
      final OfficeAiOrigin ascii = _origin('abc');
      expect(
        ascii.textSha256,
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      final OfficeAiOrigin unicode = _origin('😀\r\nالعربية\r漢字');
      expect(unicode.matchesText('😀\nالعربية\n漢字'), isTrue);
      expect(unicode.textLength, '😀\nالعربية\n漢字'.length);
      expect(unicode.matchesText('😀\nالعربية\n漢字 '), isFalse);
      expect(_origin('e\u0301').matchesText('é'), isFalse);
      expect(normalizeOfficeAiOriginText(' a\r\nb\rc '), ' a\nb\nc ');
    });

    test('roundtrips only declared metadata with canonical UTC time', () {
      final OfficeAiOrigin origin = _origin('A generated sentence.');
      final Map<String, Object?> json = origin.toJson();
      final OfficeAiOrigin restored = OfficeAiOrigin.fromJson(json);
      expect(restored.toJson(), json);
      expect(restored.recordedAtUtc, DateTime.utc(2026, 12, 16, 12));
      expect(restored.reportedModel, 'provider-reported-model');
      expect(
        restored.digitalSourceType,
        'https://schema.org/TrainedAlgorithmicMediaDigitalSource',
      );
      expect(json.containsKey('text'), isFalse);
      expect(json.containsKey('prompt'), isFalse);
      expect(json.containsKey('apiKey'), isFalse);
      expect(json.containsKey('documentName'), isFalse);
      json['providerId'] = 'changed-copy';
      expect(restored.providerId, 'nebius');
    });

    test('permits configured model identifiers up to 1024 units', () {
      final String model = List<String>.filled(1024, 'x').join();
      final OfficeAiOrigin origin = OfficeAiOrigin.create(
        text: 'result',
        providerId: 'custom',
        endpointOrigin: 'http://localhost:8080',
        requestedModel: model,
        reportedModel: model,
        task: 'draft',
      );
      expect(origin.requestedModel, model);
      expect(origin.reportedModel, model);
      expect(
        () => OfficeAiOrigin.fromJson(<String, Object?>{
          ...origin.toJson(),
          'requestedModel': '${model}x',
        }),
        throwsFormatException,
      );
    });

    test('rejects credentials, endpoint paths, and non-origin URLs', () {
      for (final String endpoint in <String>[
        'https://api.example.test/',
        'https://api.example.test/v1',
        'https://user:secret@api.example.test',
        'https://api.example.test?key=secret',
        'https://api.example.test#secret',
        'ftp://api.example.test',
        'api.example.test',
        'https://',
        'https://api.example.test:65536',
        'https://api.example.test:0',
        ' https://api.example.test',
      ]) {
        expect(
          () => _origin('result', endpoint: endpoint),
          throwsFormatException,
          reason: endpoint,
        );
      }
      expect(
        _origin(
          'result',
          endpoint: 'https://api.example.test:8443',
        ).endpointOrigin,
        'https://api.example.test:8443',
      );
      expect(
        _origin('result', endpoint: 'http://[::1]:8080').endpointOrigin,
        'http://[::1]:8080',
      );
    });

    test(
      'rejects control metadata and ill-formed UTF-16 without hash aliases',
      () {
        final String loneHigh = String.fromCharCode(0xd800);
        final String loneLow = String.fromCharCode(0xdc00);
        for (final String invalid in <String>[
          loneHigh,
          loneLow,
          '${loneHigh}x',
        ]) {
          expect(() => _origin(invalid), throwsFormatException);
          expect(_origin('�').matchesText(invalid), isFalse);
          expect(
            () => OfficeAiOriginData.parse(invalid),
            throwsFormatException,
          );
        }
        for (final String invalid in <String>['', ' ', 'x\ny', 'x\u0085y']) {
          expect(
            () => OfficeAiOrigin.fromJson(<String, Object?>{
              ..._origin('result').toJson(),
              'providerId': invalid,
            }),
            throwsFormatException,
          );
        }
        expect(() => _origin(''), throwsFormatException);
      },
    );

    test(
      'rejects invalid date, digest, integer, and unsupported vocabulary',
      () {
        final Map<String, Object?> base = _origin('result').toJson();
        for (final MapEntry<String, Object?> invalid
            in <MapEntry<String, Object?>>[
              const MapEntry<String, Object?>(
                'recordedAtUtc',
                '2026-12-16T12:00:00+00:00',
              ),
              const MapEntry<String, Object?>(
                'recordedAtUtc',
                '2026-02-31T12:00:00.000Z',
              ),
              const MapEntry<String, Object?>('textSha256', 'not-a-digest'),
              const MapEntry<String, Object?>('textLength', 6.0),
              const MapEntry<String, Object?>('textLength', -1),
              const MapEntry<String, Object?>('algorithm', 'sha512'),
              const MapEntry<String, Object?>('digitalSourceType', 'human'),
            ]) {
          expect(
            () => OfficeAiOrigin.fromJson(<String, Object?>{
              ...base,
              invalid.key: invalid.value,
            }),
            throwsFormatException,
            reason: invalid.key,
          );
        }
      },
    );
  });

  group('body-bound fragment manifests', () {
    test('matches only the generated fragment in a mixed document', () {
      const String body =
          'Human introduction.\nGenerated paragraph.\nHuman end.';
      const String generated = 'Generated paragraph.';
      final OfficeAiOriginEntry entry = OfficeAiOriginEntry.create(
        origin: _origin(generated),
        bodyText: body,
        start: body.indexOf(generated),
        end: body.indexOf(generated) + generated.length,
      );
      final OfficeAiOriginManifest manifest = OfficeAiOriginManifest.create(
        bodyText: body,
        entries: <OfficeAiOriginEntry>[entry],
      );
      final OfficeAiOriginVerification result = manifest.verify(body);
      expect(result.status, OfficeAiOriginStatus.matching);
      expect(result.entryCount, 1);
      expect(result.matchingEntries, 1);
      expect(result.entries.single.start, entry.start);
      expect(result.entries.single.end, entry.end);
      expect(result.toJson()['assertion'], 'self-declared');
      expect(result.toJson()['authenticated'], isFalse);
      expect(result.toJson().containsKey('humanText'), isFalse);
      expect(result.toJson().containsKey('coverage'), isFalse);
      final OfficeAiOriginData restored = OfficeAiOriginData.parse(
        OfficeAiOriginData.fromManifest(manifest).rawJson,
      );
      expect(restored.parseFailure, isNull);
      expect(restored.verify(body).status, OfficeAiOriginStatus.matching);
      expect(restored.manifest!.toJson(), manifest.toJson());
    });

    test('normalizes body before using UTF-16 ranges including emoji', () {
      const String body = '😀\r\nHuman\rGenerated';
      final String normalized = normalizeOfficeAiOriginText(body);
      final OfficeAiOriginEntry entry = OfficeAiOriginEntry.create(
        origin: _origin('Generated'),
        bodyText: body,
        start: normalized.indexOf('Generated'),
        end: normalized.length,
      );
      expect(entry.start, 9);
      expect(entry.matchesBody(normalized), isTrue);
      expect(entry.matchesBody(body), isTrue);
      expect(entry.verify(body).matchingEntries, 1);
      expect(
        () => OfficeAiOriginEntry.create(
          origin: _origin('Generated'),
          bodyText: body,
          start: body.indexOf('Generated'),
          end: body.length,
        ),
        throwsFormatException,
      );
    });

    test(
      'changed surroundings and relocation cannot rebind identical text',
      () {
        const String oldBody = 'First\nRepeated\nSecond\nRepeated';
        const String newBody = 'Second\nRepeated\nFirst\nRepeated';
        final OfficeAiOriginEntry entry = OfficeAiOriginEntry.create(
          origin: _origin('Repeated'),
          bodyText: oldBody,
          start: oldBody.lastIndexOf('Repeated'),
          end: oldBody.length,
        );
        expect(entry.matchesBody(oldBody), isTrue);
        expect(entry.matchesBody(newBody), isFalse);
        final OfficeAiOriginManifest appendedHeader =
            OfficeAiOriginManifest.create(
              bodyText: newBody,
              entries: <OfficeAiOriginEntry>[entry],
            );
        final OfficeAiOriginVerification result = appendedHeader.verify(
          newBody,
        );
        expect(result.status, OfficeAiOriginStatus.changedOrUnbound);
        expect(result.matchingEntries, 0);
        expect(appendedHeader.entries.single.bodySha256, entry.bodySha256);
      },
    );

    test(
      'appending after edits retains stale and fresh bindings separately',
      () {
        final OfficeAiOriginEntry oldEntry = OfficeAiOriginEntry.create(
          origin: _origin('Old AI'),
          bodyText: 'Old AI\nHuman',
          start: 0,
          end: 6,
        );
        const String newBody = 'New AI\nHuman';
        final OfficeAiOriginEntry newEntry = OfficeAiOriginEntry.create(
          origin: _origin('New AI'),
          bodyText: newBody,
          start: 0,
          end: 6,
        );
        final OfficeAiOriginManifest manifest = OfficeAiOriginManifest.create(
          bodyText: newBody,
          entries: <OfficeAiOriginEntry>[oldEntry, newEntry],
        );
        final OfficeAiOriginVerification result = manifest.verify(newBody);
        expect(result.status, OfficeAiOriginStatus.changedOrUnbound);
        expect(result.entryCount, 2);
        expect(result.matchingEntries, 1);
        expect(result.entries[0].status, OfficeAiOriginStatus.changedOrUnbound);
        expect(result.entries[1].status, OfficeAiOriginStatus.matching);
        expect(manifest.entries[0].bodySha256, oldEntry.bodySha256);
        expect(manifest.verify('$newBody!').matchingEntries, 0);
      },
    );

    test(
      'permits distinct overlapping declarations but refuses exact duplicates',
      () {
        final OfficeAiOriginEntry first = _entry('Same text');
        final OfficeAiOriginEntry second = OfficeAiOriginEntry.create(
          origin: _origin('Same text', task: 'rewrite'),
          bodyText: 'Same text',
          start: 0,
          end: 9,
        );
        final OfficeAiOriginManifest manifest = OfficeAiOriginManifest.create(
          bodyText: 'Same text',
          entries: <OfficeAiOriginEntry>[first, second],
        );
        expect(manifest.verify('Same text').matchingEntries, 2);
        expect(
          () => OfficeAiOriginManifest.create(
            bodyText: 'Same text',
            entries: <OfficeAiOriginEntry>[
              first,
              OfficeAiOriginEntry.fromJson(first.toJson()),
            ],
          ),
          throwsFormatException,
        );
        final Map<String, Object?> duplicateJson = <String, Object?>{
          ...manifest.toJson(),
          'entries': <Object?>[first.toJson(), first.toJson()],
        };
        expect(
          OfficeAiOriginData.parse(jsonEncode(duplicateJson)).parseFailure,
          OfficeAiOriginStatus.malformed,
        );
      },
    );

    test('rejects impossible ranges and treats hash tampering as unbound', () {
      final OfficeAiOriginEntry entry = _entry('text');
      for (final Map<String, Object?> invalid in <Map<String, Object?>>[
        <String, Object?>{...entry.toJson(), 'start': -1},
        <String, Object?>{...entry.toJson(), 'end': 5},
        <String, Object?>{...entry.toJson(), 'bodyLength': 3},
        <String, Object?>{...entry.toJson(), 'end': 0},
      ]) {
        expect(
          () => OfficeAiOriginEntry.fromJson(invalid),
          throwsFormatException,
        );
      }
      final OfficeAiOriginEntry tampered = OfficeAiOriginEntry.fromJson(
        <String, Object?>{
          ...entry.toJson(),
          'bodySha256': List<String>.filled(64, '0').join(),
        },
      );
      expect(
        tampered.verify('text').status,
        OfficeAiOriginStatus.changedOrUnbound,
      );
      expect(
        () => OfficeAiOriginEntry.create(
          origin: _origin('test'),
          bodyText: 'text',
          start: 0,
          end: 4,
        ),
        throwsFormatException,
      );
    });

    test('absence never claims human authorship and lists are immutable', () {
      expect(
        OfficeAiOriginData.verifyOptional(null, 'anything').status,
        OfficeAiOriginStatus.absent,
      );
      final List<OfficeAiOriginEntry> entries = <OfficeAiOriginEntry>[
        _entry('text'),
      ];
      final OfficeAiOriginManifest manifest = OfficeAiOriginManifest.create(
        bodyText: 'text',
        entries: entries,
      );
      entries.clear();
      expect(manifest.entries, hasLength(1));
      expect(() => manifest.entries.clear(), throwsUnsupportedError);
      final List<OfficeAiOriginEntryVerification> results =
          <OfficeAiOriginEntryVerification>[];
      final OfficeAiOriginVerification verification =
          OfficeAiOriginVerification(
            status: OfficeAiOriginStatus.unsupported,
            entries: results,
          );
      results.add(
        const OfficeAiOriginEntryVerification(
          index: 0,
          status: OfficeAiOriginStatus.matching,
          start: 0,
          end: 4,
        ),
      );
      expect(verification.entries, isEmpty);
      expect(() => verification.entries.clear(), throwsUnsupportedError);
      expect(
        OfficeAiOriginManifest.create(
          bodyText: 'text',
          entries: <OfficeAiOriginEntry>[],
        ).verify('changed').status,
        OfficeAiOriginStatus.absent,
      );
    });
  });

  group('bounded and preservable carriers', () {
    test('preserves malformed and unsupported raw strings exactly', () {
      for (final String malformed in <String>['', '{', '[1]', '{"x":true,}']) {
        final OfficeAiOriginData data = OfficeAiOriginData.parse(malformed);
        expect(data.rawJson, malformed);
        expect(data.manifest, isNull);
        expect(data.parseFailure, OfficeAiOriginStatus.malformed);
        expect(data.verify('body').status, OfficeAiOriginStatus.malformed);
      }
      final String unsupported =
          ' \r\n {"protocol":"crispoffice-ai-origin-manifest/2","future":true}\t';
      final OfficeAiOriginData data = OfficeAiOriginData.parse(unsupported);
      expect(data.rawJson, unsupported);
      expect(data.manifest, isNull);
      expect(data.parseFailure, OfficeAiOriginStatus.unsupported);
    });

    test(
      'unknown fields and algorithms remain unsupported, never discarded',
      () {
        final Map<String, Object?> base = _manifest('text').toJson();
        for (final Map<String, Object?> future in <Map<String, Object?>>[
          <String, Object?>{...base, 'futureRequiredBinding': true},
          <String, Object?>{...base, 'algorithm': 'future-hash'},
          <String, Object?>{...base, 'normalization': 'nfc'},
          <String, Object?>{...base, 'encoding': 'utf-16'},
          <String, Object?>{
            ...base,
            'entries': <Object?>[
              <String, Object?>{..._entry('text').toJson(), 'future': true},
            ],
          },
        ]) {
          final String raw = jsonEncode(future);
          final OfficeAiOriginData data = OfficeAiOriginData.parse(raw);
          expect(data.parseFailure, OfficeAiOriginStatus.unsupported);
          expect(data.rawJson, raw);
        }
      },
    );

    test(
      'rejects duplicate JSON keys, escaped aliases, and invalid syntax',
      () {
        final String valid = _manifest('text').toJsonString();
        final List<String> malformed = <String>[
          valid.replaceFirst('{', '{"bodyLength":4,'),
          valid.replaceFirst('{', r'{"body\u004cength":4,'),
          valid.replaceFirst('"start":0', '"start":0,"start":0'),
          valid.replaceFirst('"start":0', '"start":01'),
          valid.replaceFirst('"start":0', '"start":1e9999'),
          '$valid false',
          valid.replaceFirst('"task":"draft"', r'"task":"\uD800"'),
          valid.replaceFirst('"task":"draft"', r'"task":"\x00"'),
        ];
        for (final String raw in malformed) {
          expect(
            OfficeAiOriginData.parse(raw).parseFailure,
            OfficeAiOriginStatus.malformed,
            reason: raw,
          );
        }
      },
    );

    test('limits raw bytes, JSON depth, collection count, and text length', () {
      final String oversized = List<String>.filled(
        OfficeAiOriginLimits.maxCarrierBytes + 1,
        ' ',
      ).join();
      expect(() => OfficeAiOriginData.parse(oversized), throwsFormatException);
      final String multibyte = List<String>.filled(90000, '漢').join();
      expect(() => OfficeAiOriginData.parse(multibyte), throwsFormatException);
      final String deep = '${'[' * 20}0${']' * 20}';
      expect(
        OfficeAiOriginData.parse(deep).parseFailure,
        OfficeAiOriginStatus.malformed,
      );
      final OfficeAiOriginEntry entry = _entry('text');
      expect(
        () => OfficeAiOriginManifest.create(
          bodyText: 'text',
          entries: List<OfficeAiOriginEntry>.filled(129, entry),
        ),
        throwsFormatException,
      );
      expect(
        () => normalizeOfficeAiOriginText(
          'x' * (OfficeAiOriginLimits.maxTextLength + 1),
        ),
        throwsFormatException,
      );
    });
  });

  group('portable text bundles', () {
    test(
      'roundtrips normalized text and verifies an explicit JSON envelope',
      () {
        final OfficeAiOriginBundle bundle = OfficeAiOriginBundle.create(
          text: 'Line one\r\n😀 Line two',
          origin: _origin('Line one\n😀 Line two'),
        );
        expect(bundle.text, 'Line one\n😀 Line two');
        final OfficeAiOriginBundle parsed = OfficeAiOriginBundle.parse(
          bundle.toJsonString(),
        );
        expect(parsed.toJson(), bundle.toJson());
        expect(parsed.verify().status, OfficeAiOriginStatus.matching);
        expect(
          OfficeAiOriginBundle.verifyJson(
            bundle.toJsonString(),
          ).matchingEntries,
          1,
        );
        expect(parsed.verify().toJson()['authenticated'], isFalse);
        expect(
          () => OfficeAiOriginBundle.create(
            text: 'different',
            origin: bundle.origin,
          ),
          throwsFormatException,
        );
      },
    );

    test(
      'distinguishes modified, missing, malformed, and unsupported input',
      () {
        final OfficeAiOriginBundle bundle = OfficeAiOriginBundle.create(
          text: 'Generated',
          origin: _origin('Generated'),
        );
        final String tampered = jsonEncode(<String, Object?>{
          ...bundle.toJson(),
          'text': 'Changed',
        });
        expect(
          OfficeAiOriginBundle.verifyJson(tampered).status,
          OfficeAiOriginStatus.changedOrUnbound,
        );
        expect(
          OfficeAiOriginBundle.verifyJson(' \n').status,
          OfficeAiOriginStatus.absent,
        );
        expect(
          OfficeAiOriginBundle.verifyJson('ordinary plain copied text').status,
          OfficeAiOriginStatus.malformed,
        );
        expect(
          OfficeAiOriginBundle.verifyJson(
            '{"protocol":"crispoffice-ai-origin-bundle/2"}',
          ).status,
          OfficeAiOriginStatus.unsupported,
        );
        expect(
          OfficeAiOriginBundle.verifyJson(
            bundle.toJsonString().replaceFirst('{', '{"text":"Generated",'),
          ).status,
          OfficeAiOriginStatus.malformed,
        );
        expect(
          OfficeAiOriginBundle.verifyJson(
            'x' * (OfficeAiOriginLimits.maxCarrierBytes + 1),
          ).status,
          OfficeAiOriginStatus.malformed,
        );
      },
    );
  });
}

OfficeAiOrigin _origin(
  String text, {
  String endpoint = 'https://api.tokenfactory.nebius.com',
  String task = 'draft',
}) => OfficeAiOrigin.create(
  text: text,
  providerId: 'nebius',
  endpointOrigin: endpoint,
  requestedModel: 'configured-model',
  reportedModel: 'provider-reported-model',
  task: task,
  recordedAtUtc: DateTime.utc(2026, 12, 16, 12),
);

OfficeAiOriginEntry _entry(String text) => OfficeAiOriginEntry.create(
  origin: _origin(text),
  bodyText: text,
  start: 0,
  end: text.length,
);

OfficeAiOriginManifest _manifest(String text) => OfficeAiOriginManifest.create(
  bodyText: text,
  entries: <OfficeAiOriginEntry>[_entry(text)],
);
