import 'dart:convert';

import 'package:crisp_link_safety/crisp_link_safety.dart';
import 'package:test/test.dart';

void main() {
  final minimal = LinkSafetyChecker();
  final exact = ThreatDataset.domains(
    source: 'Fixture hosts',
    domains: ['Mail.Example.', 'mail.example'],
  );
  final tree = ThreatDataset.domains(
    source: 'Fixture host tree',
    domains: ['listed.example'],
    includeSubdomains: true,
  );
  final urls = ThreatDataset.urls(
    source: 'Fixture pages',
    urls: [
      'https://shared.example/form?x=1',
      'https://spa.example/#/danger',
      'https://root.example',
      'https://test.example/a%2Fb',
    ],
  );
  final checker = LinkSafetyChecker(datasets: [exact, tree, urls]);

  test('ordinary links and free-form labels are quiet', () {
    final checked = checker.check(
      'https://www.example.org/a?q=1#z',
      displayedText: 'Read more',
    );
    expect(checked.verdict, LinkVerdict.noKnownIndicators);
    expect(checked.uri.toString(), 'https://www.example.org/a?q=1#z');
    expect(checked.reasons, isEmpty);
    expect(
      minimal.check('http://localhost/help').verdict,
      LinkVerdict.noKnownIndicators,
    );
  });

  test('list scope, label boundaries, precedence and provenance', () {
    expect(exact.length, 1);
    for (final host in [
      'mail.example',
      'MAIL.EXAMPLE.',
      'a.b.listed.example',
    ]) {
      final hit = checker.check(
        'https://$host/form',
        displayedText: 'other.example',
      );
      expect(hit.verdict, LinkVerdict.knownThreat, reason: host);
      expect(hit.reasons.map((r) => r.code), [
        'listedDomain',
        'displayedHostMismatch',
      ]);
      expect(
        hit.reasons.first.source,
        host.toLowerCase().startsWith('mail')
            ? 'Fixture hosts'
            : 'Fixture host tree',
      );
    }
    for (final host in [
      'x.mail.example',
      'unlisted.example',
      'listed.example.other',
    ]) {
      expect(
        checker.check('https://$host/').verdict,
        LinkVerdict.noKnownIndicators,
        reason: host,
      );
    }
  });

  test(
    'URL entries preserve path, query, reserved escapes and fragment scope',
    () {
      for (final href in [
        'https://SHARED.EXAMPLE.:443/form?x=1#part',
        'https://spa.example/#/danger',
        'https://root.example/',
        'https://test.example/a%2Fb',
      ]) {
        final hit = checker.check(href);
        expect(hit.verdict, LinkVerdict.knownThreat, reason: href);
        expect(hit.reasons.single.code, 'listedUrl');
        expect(hit.reasons.single.source, 'Fixture pages');
      }
      for (final href in [
        'https://shared.example/form?x=2',
        'http://shared.example/form?x=1',
        'https://shared.example/FORM?x=1',
        'https://shared.example/other?x=1',
        'https://spa.example/',
        'https://spa.example/#/another',
        'https://test.example/a/b',
      ]) {
        expect(
          checker.check(href).verdict,
          LinkVerdict.noKnownIndicators,
          reason: href,
        );
      }
    },
  );

  test('visible host text and credential checks reveal the actual host', () {
    final hit = minimal.check(
      'https://service.example@elsewhere.example/path',
      displayedText: 'https://service.example/',
    );
    expect(hit.verdict, LinkVerdict.suspicious);
    expect(hit.reasons.map((r) => r.code), [
      'displayedHostMismatch',
      'userInfo',
    ]);
    expect(hit.uri!.host, 'elsewhere.example');
    expect(
      minimal
          .check(
            'https://elsewhere.example/path',
            displayedText: 'ELSEWHERE.example/',
          )
          .verdict,
      LinkVerdict.noKnownIndicators,
    );
  });

  test('malformed or ambiguous web addresses never supply a launch URI', () {
    for (final href in [
      'mailto:user@example.org',
      'javascript:void(0)',
      'data:text/plain,example',
      'file:///tmp/document',
      'https:example.org',
      '//example.org',
      '/relative',
      'https://',
      'https://%61.example/',
      'https://other.example\\foo',
      'https://bad..example',
      'https://tool.example:-1',
      'https://tool.example:+80',
      'https://tool.example:0x50',
      'https://tool.example:65536',
      'https://[::1]oops/',
      'https://example.org\n',
      'https://user@x@host.example',
      'https://example.org/a\u202Efoo',
      'https://ex ample.org',
    ]) {
      final hit = minimal.check(href);
      expect(hit.verdict, LinkVerdict.blocked, reason: href);
      expect(hit.uri, isNull);
    }
  });

  test('numeric hosts, Unicode hosts and ordinary non-ASCII paths', () {
    for (final host in ['192.0.2.7', '[2001:db8::1]', '2130706433', '0x7f.1']) {
      expect(
        minimal.check('http://$host/').reasons.single.code,
        'numericHost',
        reason: host,
      );
    }
    expect(
      minimal.check('https://bücher.example/').reasons.single.code,
      'unicodeHost',
    );
    expect(
      minimal.check('https://library.example/Bücher').verdict,
      LinkVerdict.noKnownIndicators,
    );
  });

  test(
    'internationalized mail targets survive Uri serialization and still warn',
    () {
      for (final href in [
        Uri.parse('https://bücher.example/').toString(),
        'https://xn--bcher-kva.example/',
      ]) {
        final result = minimal.check(href);
        expect(result.verdict, LinkVerdict.suspicious, reason: href);
        expect(result.reasons.single.code, 'unicodeHost');
      }
      for (final raw in [
        '%c0%af',
        '%e2%80%ae',
        '%ff',
        '%40',
        '%25',
        '%c3%bc%2e',
      ]) {
        expect(
          minimal.check('https://tag$raw.example').verdict,
          LinkVerdict.blocked,
          reason: raw,
        );
      }
    },
  );

  test('output excludes private URL parts and display label', () {
    final assessment = minimal.check(
      'https://alice:password@docs.example/receipt-abc?token=xyz#private',
      displayedText: 'other.example',
    );
    final json = jsonEncode(assessment.toJson());
    expect(json, contains('"host":"docs.example"'));
    for (final sensitive in [
      'alice',
      'password',
      'receipt-abc',
      'xyz',
      'private',
      'other.example',
    ]) {
      expect(json, isNot(contains(sensitive)));
    }
  });

  test('dataset parser rejects bad and mixed-format files atomically', () {
    final valid = {
      'schemaVersion': 1,
      'source': 'Local',
      'type': 'domains',
      'entries': ['ok.example'],
      'includeSubdomains': true,
    };
    expect(ThreatDataset.fromJson(valid).length, 1);
    for (final invalid in [
      {...valid, 'schemaVersion': 2},
      {
        ...valid,
        'entries': ['ok.example', 'bad domain'],
      },
      {
        ...valid,
        'entries': ['ok.example', 7],
      },
      {...valid, 'source': 'Log\nspoof'},
      {...valid, 'includeSubdomains': 'true'},
      {...valid, 'type': 'urls'},
      {
        ...valid,
        'entries': ['.*.example'],
      },
      {
        ...valid,
        'entries': ['com'],
      },
      {
        ...valid,
        'entries': ['K.example'],
      },
    ]) {
      expect(() => ThreatDataset.fromJson(invalid), throwsFormatException);
    }
    expect(ThreatDataset.isValidDomain('xn--bcher-kva.example.'), isTrue);
    expect(
      () =>
          ThreatDataset.urls(source: 'Fixture', urls: ['ftp://docs.example/a']),
      throwsFormatException,
    );
  });
}
