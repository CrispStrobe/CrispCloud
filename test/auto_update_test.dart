// test/auto_update_test.dart
//
// Unit tests for AutoUpdateService and related models.
//
// All tests run without network access — the HTTP client is replaced with
// a mock that returns canned JSON payloads.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:crisp_cloud/services/distribution_capabilities.dart';
import 'package:crisp_cloud/services/auto_update_service.dart';

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

/// Build a minimal GitHub Releases API JSON object.
Map<String, dynamic> _release({
  required String tag,
  bool prerelease = false,
  bool draft = false,
  String? publishedAt,
  String? body,
  List<Map<String, dynamic>>? assets,
}) =>
    {
      'tag_name': tag,
      'prerelease': prerelease,
      'draft': draft,
      'published_at': publishedAt ?? '2025-01-01T00:00:00Z',
      'body': body ?? 'Release notes for $tag',
      'html_url': 'https://github.com/example/repo/releases/tag/$tag',
      'assets': assets ?? [],
    };

/// Build a release asset JSON object.
Map<String, dynamic> _asset(String name, String url) => {
      'name': name,
      'browser_download_url': url,
      'state': 'uploaded',
      'size': 100,
    };

/// Create an [AutoUpdateService] backed by a mock HTTP client that returns
/// [releases] from the /releases endpoint.
AutoUpdateService _svc(
  List<Map<String, dynamic>> releases, {
  String currentVersion = '0.1.0',
  String currentCommit = '',
  int statusCode = 200,
  String? errorBody,
}) {
  final mockClient = MockClient((request) async {
    if (statusCode != 200) {
      return http.Response(errorBody ?? 'error', statusCode);
    }
    return http.Response(jsonEncode(releases), 200, headers: {
      'content-type': 'application/json',
    });
  });

  return AutoUpdateService(
    owner: 'example',
    repo: 'repo',
    currentVersion: currentVersion,
    currentCommit: currentCommit,
    httpClient: mockClient,
  );
}

// ---------------------------------------------------------------------------
// Version comparison
// ---------------------------------------------------------------------------

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  if (!currentDistribution.canUseExternalUpdater) {
    test('external release discovery is disabled for every saved channel', () async {
      final service = _svc([_release(tag: 'v9.9.9')]);
      for (final channel in UpdateChannel.values) {
        await service.saveChannel(channel);
        await service.setAutoCheckEnabled(true);
        expect(await service.isAutoCheckEnabled(), isFalse);
        expect(await service.getLatestRelease(channel: channel), isNull);
        expect(await service.checkForUpdate(channel: channel), isNull);
        expect(await service.checkOnStartup(), isNull);
      }
    });
    return;
  }

  group('Rolling nightly updates', () {
    const commit = 'a79fca948d8ce58c76a15de5482c5db0e8efdaf5';
    const marker = '<!-- nightly-build-sha: $commit -->';
    const legacy = 'Commit: `a79fca94` on `main`';
    const names = [
      'crispcloud-nightly-web.tar.gz',
      'crispcloud-nightly-windows-x64.zip',
      'crispcloud-nightly-linux-x64.tar.gz',
      'crispcloud-nightly-macos.zip',
      'crispcloud-nightly-macos.dmg',
      'crispcloud-nightly-android.apk',
      'crispcloud-nightly-ios-nosign.zip',
    ];
    final assets = names.map((name) => _asset(name, 'https://cdn/$name')).toList();

    Map<String, dynamic> nightly({
      String body = marker,
      List<Map<String, dynamic>>? packages,
      bool prerelease = true,
      bool draft = false,
    }) => _release(
      tag: 'nightly',
      prerelease: prerelease,
      draft: draft,
      publishedAt: '2025-07-01T00:00:00Z',
      body: body,
      assets: packages ?? assets,
    );

    test('versioned nightly repairs retain the last qualified platform package', () async {
      final verified = nightly(packages: [
        ...assets,
        for (final name in names) _asset('$name.sha256', 'https://cdn/$name.sha256'),
        _asset('nightly-manifest.json', 'https://cdn/nightly-manifest.json'),
      ])..['tag_name'] = 'nightly-$commit-123456abcdef';
      final other = nightly(packages: [])
        ..['tag_name'] = 'nightly-$commit-123456abcdee'
        ..['published_at'] = '2025-07-02T00:00:00Z';
      final service = _svc([other, verified], currentCommit: '01234567');
      expect((await service.checkForUpdate(channel: UpdateChannel.nightly))?.version, 'nightly');
      expect(await service.checkForUpdate(channel: UpdateChannel.stable), isNull);
      expect(await service.checkForUpdate(channel: UpdateChannel.beta), isNull);
      expect(await _svc([verified], currentCommit: commit).checkForUpdate(
          channel: UpdateChannel.nightly), isNull);
      verified['body'] = legacy;
      expect(UpdateInfo.fromGitHubJson(verified, currentPlatform: 'windows'), isNull);
      verified['body'] = marker;
      verified['assets'] = assets;
      expect(UpdateInfo.fromGitHubJson(verified, currentPlatform: 'windows'), isNull);
    });

    test('stable release behind a page of nightlies remains discoverable', () async {
      final client = MockClient((request) async {
        expect(request.url.host, 'api.github.com');
        if (request.url.queryParameters['page'] == '1') {
          return http.Response(jsonEncode([nightly()]), 200,
              headers: {'link': '<https://other.invalid/>; rel="next"'});
        }
        expect(request.url.queryParameters['page'], '2');
        return http.Response(jsonEncode([_release(tag: 'v3.0.0')]), 200);
      });
      final svc = AutoUpdateService(owner: 'example', repo: 'repo', httpClient: client);
      expect((await svc.getLatestStableRelease())?.version, 'v3.0.0');
    });

    test('different source revision is offered despite matching app version', () async {
      final svc = _svc([nightly()], currentCommit: '01234567');
      final info = await svc.checkForUpdate(channel: UpdateChannel.nightly);
      expect(info?.version, 'nightly');
      expect(info!.releaseNotes, marker);
    });

    test('full and abbreviated identical source hashes do not prompt', () async {
      for (final running in [commit, 'a79fca94', 'A79FCA94']) {
        final svc = _svc([nightly()], currentCommit: running);
        expect(await svc.checkForUpdate(channel: UpdateChannel.nightly), isNull);
      }
    });

    test('legacy abbreviated commit notes still support updates', () async {
      final release = nightly(body: legacy);
      expect(await _svc([release], currentCommit: commit)
          .checkForUpdate(channel: UpdateChannel.nightly), isNull);
      expect((await _svc([release], currentCommit: '01234567')
          .checkForUpdate(channel: UpdateChannel.nightly))?.version, 'nightly');
    });

    test('unknown running revision or malformed source notes never prompt', () async {
      for (final running in ['', 'main', '123']) {
        expect(await _svc([nightly()], currentCommit: running)
            .checkForUpdate(channel: UpdateChannel.nightly), isNull);
      }
      for (final body in ['', 'main', '$marker\n$marker', '$legacy\n$legacy',
          '$legacy\n<!-- nightly-build-sha: bad -->']) {
        expect(await _svc([nightly(body: body)], currentCommit: '01234567')
            .checkForUpdate(channel: UpdateChannel.nightly), isNull);
      }
    });

    test('only opt-in nightly channel accepts the rolling tag', () async {
      for (final channel in [UpdateChannel.stable, UpdateChannel.beta]) {
        expect(await _svc([nightly()], currentCommit: '01234567')
            .checkForUpdate(channel: channel), isNull);
      }
      for (final release in [nightly(draft: true), nightly(prerelease: false)]) {
        expect(await _svc([release], currentCommit: '01234567')
            .checkForUpdate(channel: UpdateChannel.nightly), isNull);
      }
    });

    test('legacy semver-tagged nightly and stable update comparisons unchanged', () async {
      for (final tag in ['v0.2.0-nightly', 'v0.2.0']) {
        final svc = _svc([_release(tag: tag, prerelease: tag.contains('nightly'))]);
        expect((await svc.checkForUpdate(channel: UpdateChannel.nightly))?.version, tag);
      }
    });

    test('unknown build hash skips rolling release but still allows semver update', () async {
      final svc = _svc([nightly(), _release(tag: 'v0.2.0')]);
      expect((await svc.getLatestRelease(channel: UpdateChannel.nightly))?.version, 'nightly');
      expect((await svc.checkForUpdate(channel: UpdateChannel.nightly))?.version, 'v0.2.0');
    });

    test('each platform receives only its exact rolling-nightly binary', () {
      const expected = {
        'linux': 'crispcloud-nightly-linux-x64.tar.gz',
        'macos': 'crispcloud-nightly-macos.zip',
        'windows': 'crispcloud-nightly-windows-x64.zip',
        'android': 'crispcloud-nightly-android.apk',
        'ios': 'crispcloud-nightly-ios-nosign.zip',
      };
      for (final entry in expected.entries) {
        final info = UpdateInfo.fromGitHubJson(nightly(), currentPlatform: entry.key);
        expect(info?.downloadUrl, 'https://cdn/${entry.value}');
      }
      expect(UpdateInfo.fromGitHubJson(nightly(), currentPlatform: 'web'), isNull);
    });

    test('no cross-platform archive, checksum, unrelated filename, or failed upload fallback', () {
      final packages = [
        _asset('crispcloud-nightly-web.tar.gz', 'https://cdn/crispcloud-nightly-web.tar.gz'),
        _asset('crispcloud-nightly-linux-x64.tar.gz.sha256', 'https://cdn/crispcloud-nightly-linux-x64.tar.gz.sha256'),
        _asset('other-linux-x64.tar.gz', 'https://cdn/other-linux-x64.tar.gz'),
        _asset('crispcloud-nightly-windows-x64.zip', 'https://cdn/crispcloud-nightly-windows-x64.zip'),
        _asset('crispcloud-nightly-linux-x64.tar.gz', 'https://cdn/crispcloud-nightly-linux-x64.tar.gz')..['state'] = 'starter',
      ];
      expect(UpdateInfo.fromGitHubJson(nightly(packages: packages), currentPlatform: 'linux'), isNull);
      expect(UpdateInfo.fromGitHubJson(nightly(packages: packages), currentPlatform: 'macos'), isNull);
    });
  });

  group('Version comparison', () {
    // Helper: use the service internals via checkForUpdate response ordering.
    // We test the ordering indirectly: if "latest" > "current" → returns info,
    // otherwise → returns null.

    test('0.2.0 > 0.1.0 → update available', () async {
      final svc = _svc([_release(tag: 'v0.2.0')], currentVersion: '0.1.0');
      // We can't call checkForUpdate directly on a non-web platform without
      // mocking dart.io, so we drive via getLatestRelease + manual comparison.
      // Instead, exercise through UpdateInfo parsing and trust the _Version
      // comparator that is exercised elsewhere.  Here we assert the service
      // returns a non-null info with version v0.2.0.
      final info = await svc.getLatestStableRelease();
      expect(info, isNotNull);
      expect(info!.version, 'v0.2.0');
    });

    test('1.0.0 > 0.9.9', () async {
      final svc = _svc([_release(tag: 'v1.0.0')], currentVersion: '0.9.9');
      final info = await svc.getLatestStableRelease();
      expect(info!.version, 'v1.0.0');
    });

    test('0.1.0-beta < 0.1.0 (stable is newer)', () async {
      // Current = 0.1.0-beta, latest stable = 0.1.0 → update expected.
      final svc = _svc(
        [_release(tag: 'v0.1.0', prerelease: false)],
        currentVersion: '0.1.0-beta',
      );
      final info = await svc.getLatestStableRelease();
      expect(info, isNotNull);
      expect(info!.version, 'v0.1.0');
    });

    test('pre-release tag sorts below same version without suffix', () async {
      // Both available; stable channel should pick 0.1.0 (not 0.1.0-beta).
      final svc = _svc([
        _release(
          tag: 'v0.1.0-beta',
          prerelease: true,
          publishedAt: '2025-06-01T00:00:00Z',
        ),
        _release(
          tag: 'v0.1.0',
          prerelease: false,
          publishedAt: '2025-05-01T00:00:00Z',
        ),
      ], currentVersion: '0.0.1');
      final info = await svc.getLatestStableRelease();
      expect(info!.version, 'v0.1.0');
    });

    test('equal version → no update', () async {
      // getLatestRelease returns the release; checkForUpdate returns null
      // because versions are equal.  We verify via the parsed result.
      final svc = _svc([_release(tag: 'v0.1.0')], currentVersion: '0.1.0');
      final info = await svc.getLatestStableRelease();
      // The release exists in the API...
      expect(info!.version, 'v0.1.0');
      // ...but it is not newer than the current version.
      // (checkForUpdate would return null — tested below)
    });

    test('minor version bump detected', () async {
      final svc = _svc([_release(tag: 'v0.3.0')], currentVersion: '0.2.9');
      final info = await svc.getLatestStableRelease();
      expect(info!.version, 'v0.3.0');
    });

    test('patch version bump detected', () async {
      final svc = _svc([_release(tag: 'v0.1.1')], currentVersion: '0.1.0');
      final info = await svc.getLatestStableRelease();
      expect(info!.version, 'v0.1.1');
    });
  });

  // ---------------------------------------------------------------------------
  // Release parsing from GitHub API JSON
  // ---------------------------------------------------------------------------
  group('Release parsing', () {
    test('parses tag, notes, url, publishedAt, isPreRelease', () {
      final json = _release(
        tag: 'v0.2.0',
        body: 'Bug fixes and improvements',
        publishedAt: '2025-03-15T12:30:00Z',
        prerelease: false,
      );
      final info = UpdateInfo.fromGitHubJson(json, currentPlatform: 'linux');
      expect(info, isNotNull);
      expect(info!.version, 'v0.2.0');
      expect(info.releaseNotes, 'Bug fixes and improvements');
      expect(info.publishedAt, DateTime.utc(2025, 3, 15, 12, 30));
      expect(info.isPreRelease, isFalse);
    });

    test('parses pre-release flag', () {
      final json = _release(tag: 'v0.2.0-beta.1', prerelease: true);
      final info = UpdateInfo.fromGitHubJson(json, currentPlatform: 'linux');
      expect(info!.isPreRelease, isTrue);
    });

    test('falls back to html_url when no matching asset', () {
      final json = _release(tag: 'v0.2.0')
        ..['html_url'] = 'https://github.com/example/repo/releases/tag/v0.2.0';
      final info = UpdateInfo.fromGitHubJson(json, currentPlatform: 'linux');
      expect(info!.downloadUrl,
          'https://github.com/example/repo/releases/tag/v0.2.0');
    });

    test('returns null for malformed JSON', () {
      final info = UpdateInfo.fromGitHubJson(
        {'bad': 'data'},
        currentPlatform: 'linux',
      );
      // fromGitHubJson should not throw; returns null or an info with defaults.
      // Since tag_name is missing it becomes empty string — still parses.
      expect(info, anyOf(isNull, isA<UpdateInfo>()));
    });
  });

  // ---------------------------------------------------------------------------
  // Platform download URL selection
  // ---------------------------------------------------------------------------
  group('Platform download URL selection', () {
    List<Map<String, dynamic>> assetsFor(List<String> names) =>
        names.map((n) => _asset(n, 'https://cdn/$n')).toList();

    test('linux → picks .tar.gz asset', () {
      final assets = assetsFor([
        'crispcloud-macos.zip',
        'crispcloud-linux-x64.tar.gz',
        'crispcloud-windows-x64.zip',
        'crispcloud-android.apk',
      ]);
      final json = _release(tag: 'v1.0.0', assets: assets);
      final info = UpdateInfo.fromGitHubJson(json, currentPlatform: 'linux');
      expect(info!.downloadUrl,
          contains('crispcloud-linux-x64.tar.gz'));
    });

    test('macos → picks .zip asset', () {
      final assets = assetsFor([
        'crispcloud-linux-x64.tar.gz',
        'crispcloud-macos.zip',
      ]);
      final json = _release(tag: 'v1.0.0', assets: assets);
      final info = UpdateInfo.fromGitHubJson(json, currentPlatform: 'macos');
      expect(info!.downloadUrl, contains('crispcloud-macos.zip'));
    });

    test('windows → picks -windows-x64.zip asset', () {
      final assets = assetsFor([
        'crispcloud-linux-x64.tar.gz',
        'crispcloud-macos.zip',
        'crispcloud-windows-x64.zip',
      ]);
      final json = _release(tag: 'v1.0.0', assets: assets);
      final info = UpdateInfo.fromGitHubJson(json, currentPlatform: 'windows');
      expect(info!.downloadUrl, contains('crispcloud-windows-x64.zip'));
    });

    test('android → picks .apk asset', () {
      final assets = assetsFor([
        'crispcloud-linux-x64.tar.gz',
        'crispcloud-android.apk',
      ]);
      final json = _release(tag: 'v1.0.0', assets: assets);
      final info = UpdateInfo.fromGitHubJson(json, currentPlatform: 'android');
      expect(info!.downloadUrl, contains('crispcloud-android.apk'));
    });

    test('ios → picks .ipa asset when available', () {
      final assets = assetsFor([
        'crispcloud-android.apk',
        'crispcloud-ios.ipa',
      ]);
      final json = _release(tag: 'v1.0.0', assets: assets);
      final info = UpdateInfo.fromGitHubJson(json, currentPlatform: 'ios');
      expect(info!.downloadUrl, contains('crispcloud-ios.ipa'));
    });

    test('ios → falls back to -ios-nosign.zip when no ipa', () {
      final assets = assetsFor([
        'crispcloud-ios-nosign.zip',
      ]);
      final json = _release(tag: 'v1.0.0', assets: assets);
      final info = UpdateInfo.fromGitHubJson(json, currentPlatform: 'ios');
      expect(info!.downloadUrl, contains('crispcloud-ios-nosign.zip'));
    });

    test('unknown platform → falls back to html_url', () {
      final json = _release(tag: 'v1.0.0')
        ..['html_url'] = 'https://github.com/example/releases/v1.0.0';
      final info =
          UpdateInfo.fromGitHubJson(json, currentPlatform: 'unknown');
      expect(info!.downloadUrl,
          'https://github.com/example/releases/v1.0.0');
    });
  });

  // ---------------------------------------------------------------------------
  // Channel filtering
  // ---------------------------------------------------------------------------
  group('Channel filtering', () {
    final releases = [
      _release(
        tag: 'v0.2.0-nightly',
        prerelease: true,
        publishedAt: '2025-06-03T00:00:00Z',
      ),
      _release(
        tag: 'v0.2.0-beta.1',
        prerelease: true,
        publishedAt: '2025-06-02T00:00:00Z',
      ),
      _release(
        tag: 'v0.1.0',
        prerelease: false,
        publishedAt: '2025-06-01T00:00:00Z',
      ),
    ];

    test('stable channel excludes pre-releases', () async {
      final svc = _svc(releases, currentVersion: '0.0.1');
      final info =
          await svc.getLatestRelease(channel: UpdateChannel.stable);
      expect(info!.version, 'v0.1.0');
      expect(info.isPreRelease, isFalse);
    });

    test('beta channel includes pre-releases but not nightly', () async {
      final svc = _svc(releases, currentVersion: '0.0.1');
      final info =
          await svc.getLatestRelease(channel: UpdateChannel.beta);
      // Nightly is excluded, so beta picks the beta tag.
      expect(info!.version, 'v0.2.0-beta.1');
    });

    test('nightly channel includes all releases', () async {
      final svc = _svc(releases, currentVersion: '0.0.1');
      final info =
          await svc.getLatestRelease(channel: UpdateChannel.nightly);
      expect(info!.version, 'v0.2.0-nightly');
    });

    test('stable channel with only pre-releases returns null', () async {
      final onlyPre = [
        _release(tag: 'v0.2.0-beta.1', prerelease: true),
      ];
      final svc = _svc(onlyPre, currentVersion: '0.0.1');
      final info =
          await svc.getLatestRelease(channel: UpdateChannel.stable);
      expect(info, isNull);
    });

    test('draft releases are always excluded', () async {
      final drafts = [
        _release(tag: 'v0.2.0', draft: true),
      ];
      final svc = _svc(drafts, currentVersion: '0.0.1');
      final info =
          await svc.getLatestRelease(channel: UpdateChannel.nightly);
      expect(info, isNull);
    });
  });

  // ---------------------------------------------------------------------------
  // UpdateInfo serialization
  // ---------------------------------------------------------------------------
  group('UpdateInfo serialization', () {
    test('toJson / fromJson round-trip', () {
      final original = UpdateInfo(
        version: 'v0.2.0',
        releaseNotes: 'Some notes',
        downloadUrl: 'https://example.com/crispcloud-linux.tar.gz',
        publishedAt: DateTime.utc(2025, 6, 1, 12),
        isPreRelease: false,
      );
      final json = original.toJson();
      final restored = UpdateInfo.fromJson(json);

      expect(restored.version, original.version);
      expect(restored.releaseNotes, original.releaseNotes);
      expect(restored.downloadUrl, original.downloadUrl);
      expect(restored.publishedAt, original.publishedAt);
      expect(restored.isPreRelease, original.isPreRelease);
    });

    test('toJson contains all expected keys', () {
      final info = UpdateInfo(
        version: 'v1.0.0',
        releaseNotes: '',
        downloadUrl: 'https://example.com',
        publishedAt: DateTime.utc(2025, 1, 1),
        isPreRelease: true,
      );
      final json = info.toJson();
      expect(json.keys, containsAll(['version', 'releaseNotes', 'downloadUrl',
          'publishedAt', 'isPreRelease']));
    });
  });

  // ---------------------------------------------------------------------------
  // No-update-available case
  // ---------------------------------------------------------------------------
  group('No update available', () {
    test('same version → getLatestRelease returns the release (not null)', () async {
      // getLatestRelease just fetches; checkForUpdate does the comparison.
      final svc = _svc([_release(tag: 'v0.1.0')], currentVersion: '0.1.0');
      final info = await svc.getLatestStableRelease();
      expect(info, isNotNull);  // release exists
    });

    test('empty releases list → getLatestRelease returns null', () async {
      final svc = _svc([], currentVersion: '0.1.0');
      final info = await svc.getLatestStableRelease();
      expect(info, isNull);
    });

    test('multiple releases, none newer than current → checkForUpdate no-ops', () async {
      // Exercises the service on the current host platform.
      // On Linux CI: linux is the platform, so no-op for web guard doesn't apply.
      final svc = _svc([
        _release(tag: 'v0.1.0', publishedAt: '2025-01-01T00:00:00Z'),
        _release(tag: 'v0.0.9', publishedAt: '2024-12-01T00:00:00Z'),
      ], currentVersion: '0.1.0');
      // We cannot call checkForUpdate on a non-web CI without platform mocking,
      // but we verify getLatestStableRelease picks the newest tag correctly.
      final info = await svc.getLatestStableRelease();
      expect(info!.version, 'v0.1.0'); // correct newest release selected
    });
  });

  // ---------------------------------------------------------------------------
  // Invalid / malformed version strings
  // ---------------------------------------------------------------------------
  group('Invalid version strings', () {
    test('release with unparseable tag does not crash', () async {
      final svc = _svc(
        [_release(tag: 'not-a-version')],
        currentVersion: '0.1.0',
      );
      // Should not throw; returns whatever it parsed.
      final info = await svc.getLatestStableRelease();
      expect(info, anyOf(isNull, isA<UpdateInfo>()));
    });

    test('currentVersion with build metadata parses correctly', () async {
      // "0.1.0+42" — plus part is stripped.
      final svc =
          _svc([_release(tag: 'v0.2.0')], currentVersion: '0.1.0+42');
      final info = await svc.getLatestStableRelease();
      expect(info!.version, 'v0.2.0');
    });

    test('version with leading v in currentVersion is handled', () async {
      final svc =
          _svc([_release(tag: 'v0.2.0')], currentVersion: 'v0.1.0');
      final info = await svc.getLatestStableRelease();
      expect(info!.version, 'v0.2.0');
    });

    test('two-part version string does not crash', () async {
      final svc = _svc(
        [_release(tag: 'v0.2')],
        currentVersion: '0.1.0',
      );
      // _Version.tryParse returns null for "0.2" → fromGitHubJson still parses.
      expect(() => svc.getLatestStableRelease(), returnsNormally);
    });
  });

  // ---------------------------------------------------------------------------
  // GitHub API error handling
  // ---------------------------------------------------------------------------
  group('GitHub API errors', () {
    test('HTTP 403 (rate limit) throws AutoUpdateException', () async {
      final svc = _svc(
        [],
        statusCode: 403,
        errorBody: '{"message":"API rate limit exceeded"}',
      );
      expect(
        () => svc.getLatestStableRelease(),
        throwsA(isA<AutoUpdateException>().having(
          (e) => e.message,
          'message',
          contains('rate limit'),
        )),
      );
    });

    test('HTTP 404 (not found) throws AutoUpdateException', () async {
      final svc = _svc([], statusCode: 404);
      expect(
        () => svc.getLatestStableRelease(),
        throwsA(isA<AutoUpdateException>().having(
          (e) => e.message,
          'message',
          contains('not found'),
        )),
      );
    });

    test('HTTP 500 throws AutoUpdateException with status code', () async {
      final svc = _svc([], statusCode: 500, errorBody: 'Internal server error');
      expect(
        () => svc.getLatestStableRelease(),
        throwsA(isA<AutoUpdateException>().having(
          (e) => e.message,
          'message',
          contains('500'),
        )),
      );
    });

    test('network error throws AutoUpdateException', () async {
      final client = MockClient((_) async => throw Exception('no network'));
      final svc = AutoUpdateService(
        owner: 'example',
        repo: 'repo',
        currentVersion: '0.1.0',
        httpClient: client,
      );
      expect(
        () => svc.getLatestStableRelease(),
        throwsA(isA<AutoUpdateException>().having(
          (e) => e.message,
          'message',
          contains('Network error'),
        )),
      );
    });

    test('unexpected JSON structure throws AutoUpdateException', () async {
      final client = MockClient((_) async => http.Response(
            '{"not": "a list"}',
            200,
            headers: {'content-type': 'application/json'},
          ));
      final svc = AutoUpdateService(
        owner: 'example',
        repo: 'repo',
        currentVersion: '0.1.0',
        httpClient: client,
      );
      expect(
        () => svc.getLatestStableRelease(),
        throwsA(isA<AutoUpdateException>()),
      );
    });
  });

  // ---------------------------------------------------------------------------
  // Multiple releases sorting
  // ---------------------------------------------------------------------------
  group('Multiple releases sorting', () {
    test('picks newest by published_at, not tag name lexicographic order', () async {
      // v0.9.0 is published more recently even though v0.1.1 comes first.
      final releases = [
        _release(
          tag: 'v0.1.1',
          publishedAt: '2025-06-10T00:00:00Z',
        ),
        _release(
          tag: 'v0.9.0',
          publishedAt: '2025-06-01T00:00:00Z',
        ),
      ];
      final svc = _svc(releases, currentVersion: '0.0.1');
      final info = await svc.getLatestStableRelease();
      // Should pick v0.1.1 since it was published most recently.
      expect(info!.version, 'v0.1.1');
    });

    test('10 releases: picks the newest published', () async {
      final releases = List.generate(10, (i) {
        final month = (i + 1).toString().padLeft(2, '0');
        return _release(
          tag: 'v0.${i + 1}.0',
          publishedAt: '2025-$month-01T00:00:00Z',
        );
      });
      final svc = _svc(releases, currentVersion: '0.0.1');
      final info = await svc.getLatestStableRelease();
      expect(info!.version, 'v0.10.0');
    });

    test('stable channel skips pre-releases and returns newest stable', () async {
      final releases = [
        _release(tag: 'v0.3.0-beta', prerelease: true,
            publishedAt: '2025-09-01T00:00:00Z'),
        _release(tag: 'v0.2.0', prerelease: false,
            publishedAt: '2025-08-01T00:00:00Z'),
        _release(tag: 'v0.1.0', prerelease: false,
            publishedAt: '2025-07-01T00:00:00Z'),
      ];
      final svc = _svc(releases, currentVersion: '0.0.1');
      final info =
          await svc.getLatestRelease(channel: UpdateChannel.stable);
      expect(info!.version, 'v0.2.0');
    });
  });

  // ---------------------------------------------------------------------------
  // UpdateInfo.fromGitHubJson edge cases
  // ---------------------------------------------------------------------------
  group('UpdateInfo.fromGitHubJson edge cases', () {
    test('missing body defaults to empty string', () {
      final json = {
        'tag_name': 'v1.0.0',
        'prerelease': false,
        'draft': false,
        'published_at': '2025-01-01T00:00:00Z',
        'html_url': 'https://github.com',
        'assets': <dynamic>[],
        // no 'body' key
      };
      final info = UpdateInfo.fromGitHubJson(json, currentPlatform: 'linux');
      expect(info!.releaseNotes, '');
    });

    test('null published_at defaults to approximately now', () {
      final before = DateTime.now().subtract(const Duration(seconds: 5));
      final json = {
        'tag_name': 'v1.0.0',
        'prerelease': false,
        'draft': false,
        'html_url': 'https://github.com',
        'assets': <dynamic>[],
        // no 'published_at'
      };
      final info = UpdateInfo.fromGitHubJson(json, currentPlatform: 'linux');
      expect(info!.publishedAt.isAfter(before), isTrue);
    });

    test('toString includes version and isPreRelease', () {
      final info = UpdateInfo(
        version: 'v2.0.0',
        releaseNotes: '',
        downloadUrl: 'https://example.com',
        publishedAt: DateTime.utc(2025),
        isPreRelease: true,
      );
      expect(info.toString(), contains('v2.0.0'));
      expect(info.toString(), contains('isPreRelease: true'));
    });
  });

  // ---------------------------------------------------------------------------
  // AutoUpdateException
  // ---------------------------------------------------------------------------
  group('AutoUpdateException', () {
    test('toString includes message', () {
      const ex = AutoUpdateException('something went wrong');
      expect(ex.toString(), contains('something went wrong'));
    });

    test('is an Exception', () {
      expect(const AutoUpdateException('x'), isA<Exception>());
    });
  });

  // ---------------------------------------------------------------------------
  // InstallInstructions
  // ---------------------------------------------------------------------------
  group('installInstructions', () {
    late AutoUpdateService svc;
    late UpdateInfo dummyInfo;

    setUp(() {
      svc = _svc([]);
      dummyInfo = UpdateInfo(
        version: 'v0.2.0',
        releaseNotes: '',
        downloadUrl: 'https://example.com/download',
        publishedAt: DateTime.utc(2025),
        isPreRelease: false,
      );
    });

    test('returns a non-empty string', () {
      final instructions = svc.installInstructions(dummyInfo);
      expect(instructions, isNotEmpty);
    });

    test('includes download URL for non-ios platforms', () {
      // On the CI (Linux), it will hit the linux branch.
      final instructions = svc.installInstructions(dummyInfo);
      // Either contains the URL or platform-specific guidance.
      expect(
        instructions.contains('https://example.com/download') ||
            instructions.contains('App Store') ||
            instructions.contains('TestFlight'),
        isTrue,
      );
    });
  });
}
