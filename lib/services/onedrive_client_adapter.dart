import 'oauth_callback_page.dart';
// lib/services/onedrive_client_adapter.dart
//
// OneDrive / SharePoint adapter using Microsoft Graph API v1.0.
// Pure HTTP + OAuth2 browser flow (no MSAL dependency).
//
// Graph API supports path-based addressing natively:
//   /me/drive/root:/{path}:/children
// so we don't need the ID-resolution caching that GDrive requires.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import 'cloud_storage_interface.dart';
import 'storage_quota.dart';
import 'bounded_http_transfer.dart';
import 'bounded_transfer_stream.dart';
import 'log_service.dart';
import 'onedrive_config_service.dart';
import 'onedrive_operation_failure.dart';
import 'secure_storage_service.dart';
import './connection_failure.dart';

class OneDriveClientAdapter extends CloudStorageClient {
  static const _log = Log('OneDriveClient');

  final OneDriveConfigService _config;

  OneDriveConfigService get config => _config;

  String? _accessToken;
  String? _refreshToken;
  String? _email;
  String? _clientId;
  String? _clientSecret;
  DateTime? _tokenExpiry;
  bool _authenticated = false;
  int _authGeneration = 0;
  Future<void>? _refreshInFlight;

  static const _graphBase = 'https://graph.microsoft.com/v1.0';
  static const _authUrl =
      'https://login.microsoftonline.com/common/oauth2/v2.0/authorize';
  static const _tokenUrl =
      'https://login.microsoftonline.com/common/oauth2/v2.0/token';
  static const _scopes = 'Files.ReadWrite.All User.Read offline_access';
  static const _redirectPort = 43824;

  OneDriveClientAdapter({required dynamic config})
    : _config = (config is OneDriveConfigService)
          ? config
          : OneDriveConfigService(
              configPath: '',
              secureStorage: InMemorySecureStorage(),
            );

  @override
  String get providerName => 'OneDrive';

  @override
  String get rootPath => '/';

  @override
  bool get isAuthenticated => _authenticated && _accessToken != null;

  /// Expose access token for direct API calls (e.g. version history, restore).
  String? get accessToken => _accessToken;

  @override
  String? get userId => _email;

  @override
  String? get bucketId => null;

  // Capability flags
  @override
  bool get supportsVersioning => true;
  @override
  bool get supportsSharing => true;
  @override
  bool get supportsNativeShare => true;
  @override
  bool get supportsSearch => true;
  @override
  bool get supportsThumbnails => true;
  @override
  bool get supportsTrash => true;
  @override
  bool get supportsServerSideCopy => true;
  @override
  bool get supportsFullTextSearch => true;
  @override
  bool get supportsStreaming => true;

  // --- Auth ---

  int _resetAuthentication() {
    _refreshInFlight = null;
    _accessToken = null;
    _refreshToken = null;
    _tokenExpiry = null;
    _email = null;
    _authenticated = false;
    return ++_authGeneration;
  }

  void _requireAuthGeneration(int generation) {
    if (generation != _authGeneration) {
      throw StateError('The original account is no longer connected.');
    }
  }

  @override
  Future<void> login(
    String identity,
    String password, {
    String? twoFactorCode,
  }) async {
    final generation = _resetAuthentication();
    // identity format: "clientId" or "clientId|clientSecret"
    final parts = identity.split('|');
    _clientId = parts[0].trim();
    _clientSecret = parts.length > 1 ? parts[1].trim() : null;

    if (_clientId == null || _clientId!.isEmpty) {
      throw OneDriveOperationFailure(
        OneDriveOperationCode.clientIdRequired,
        'Application (Client) ID is required',
      );
    }

    // Try stored refresh token first
    final creds = await _config.readCredentials();
    _requireAuthGeneration(generation);
    if (creds != null &&
        creds['refresh_token'] != null &&
        creds['client_id'] == _clientId) {
      _refreshToken = creds['refresh_token'];
      _email = creds['email'];
      try {
        await _refreshAccessToken(generation: generation);
        _requireAuthGeneration(generation);
        _authenticated = true;
        return;
      } catch (_) {
        _requireAuthGeneration(generation);
      }
    }

    if (kIsWeb) {
      throw Exception(
        'OneDrive OAuth2 on web requires a different redirect flow.',
      );
    }

    await _browserOAuthFlow(generation);
    _requireAuthGeneration(generation);
    await _fetchUserEmail(generation);
    _requireAuthGeneration(generation);
    _authenticated = true;

    await _config.saveCredentials({
      'client_id': _clientId!,
      if (_clientSecret != null) 'client_secret': _clientSecret!,
      'refresh_token': _refreshToken ?? '',
      'email': _email ?? '',
    });
  }

  @override
  Future<bool> is2faNeeded(String email) async => false;

  @override
  Future<void> logout() async {
    _resetAuthentication();
  }

  @override
  Future<Uint8List?> getThumbnail(String remotePath) async {
    await _ensureToken();
    try {
      final encodedPath = Uri.encodeComponent(
        remotePath.startsWith('/') ? remotePath.substring(1) : remotePath,
      );
      final uri = Uri.parse(
        'https://graph.microsoft.com/v1.0/me/drive/root:/$encodedPath:/thumbnails/0/medium/content',
      );
      final resp = await http.get(
        uri,
        headers: {'Authorization': 'Bearer $_accessToken'},
      );
      if (resp.statusCode == 200) return resp.bodyBytes;
    } catch (_) {}
    return null;
  }

  Future<bool> restoreCredentials() async {
    final generation = _resetAuthentication();
    final creds = await _config.readCredentials();
    if (generation != _authGeneration) return false;
    if (creds == null ||
        creds['refresh_token'] == null ||
        creds['refresh_token']!.isEmpty) {
      return false;
    }
    _clientId = creds['client_id'];
    _clientSecret = creds['client_secret'];
    _refreshToken = creds['refresh_token'];
    _email = creds['email'];

    try {
      await _refreshAccessToken(generation: generation);
      _requireAuthGeneration(generation);
      _authenticated = true;
      return true;
    } catch (e) {
      if (generation == _authGeneration) {
        _log.warn('Token refresh failed', e);
      }
      return false;
    }
  }

  // --- Path helpers ---

  /// Build a Graph API path for a drive item addressed by path.
  /// "/Documents/report.pdf" → "/me/drive/root:/Documents/report.pdf:"
  String _drivePath(String path) {
    if (path == '/' || path.isEmpty) return '/me/drive/root';
    final clean = path.startsWith('/') ? path : '/$path';
    final encoded = clean.split('/').map(Uri.encodeComponent).join('/');
    return '/me/drive/root:$encoded:';
  }

  /// Build a Graph API path for listing children of a folder.
  String _childrenPath(String path) {
    if (path == '/' || path.isEmpty) return '/me/drive/root/children';
    return '${_drivePath(path)}/children';
  }

  // --- Path Resolution ---

  @override
  Future<Map<String, dynamic>?> resolvePath(String path) async {
    await _ensureToken();
    try {
      final resp = await _graphGet(_drivePath(path));
      return resp;
    } catch (_) {
      return null;
    }
  }

  // --- List ---

  @override
  Future<Map<String, int>?> getQuota() async {
    await _ensureToken();
    final drive = await _graphGet('/me/drive?\$select=quota')
        .timeout(const Duration(seconds: 15));
    final quota = drive['quota'];
    return quota is Map
        ? storageQuota(used: quota['used'], total: quota['total'])
        : null;
  }

  @override
  Future<Map<String, dynamic>> listPath(String path) async {
    final generation = _authGeneration;
    await _ensureToken();
    _requireAuthGeneration(generation);

    final folders = <Map<String, dynamic>>[];
    final files = <Map<String, dynamic>>[];
    String? nextLink;
    var url =
        '$_graphBase${_childrenPath(path)}?\$top=200&\$select=id,name,size,lastModifiedDateTime,folder,file';

    do {
      final resp = await _getWithRefreshedToken(Uri.parse(url), generation);

      if (resp.statusCode != 200) {
        throw Exception(
          'OneDrive list failed (${resp.statusCode}): ${resp.body}',
        );
      }

      final data = json.decode(resp.body) as Map<String, dynamic>;
      final items = (data['value'] as List?) ?? [];

      for (final item in items) {
        final map = item as Map<String, dynamic>;
        final name = map['name'] as String? ?? 'Unknown';
        final id = map['id'] as String;
        final isFolder = map.containsKey('folder');

        final entry = <String, dynamic>{
          'name': name,
          'uuid': id,
          if (map['lastModifiedDateTime'] != null)
            'lastModified': map['lastModifiedDateTime'],
          if (map['size'] != null) 'size': map['size'] as int,
        };

        // Capture content hash for delta sync
        if (!isFolder) {
          final fileInfo = map['file'] as Map<String, dynamic>?;
          final hashes = fileInfo?['hashes'] as Map<String, dynamic>?;
          final crc = hashes?['crc32Hash'] as String?;
          final sha1 = hashes?['sha1Hash'] as String?;
          if (crc != null) entry['crc32Hash'] = crc;
          if (sha1 != null) entry['content_hash'] = sha1;
        }

        if (isFolder) {
          folders.add(entry);
        } else {
          files.add(entry);
        }
      }

      nextLink = data['@odata.nextLink'] as String?;
      if (nextLink != null) url = nextLink;
    } while (nextLink != null);

    return {'folders': folders, 'files': files};
  }

  // --- Delta Sync ---

  /// Fetch changes since the last delta token.
  ///
  /// Returns a map with:
  /// - `'added'`: list of new/modified items (folders + files)
  /// - `'deleted'`: list of deleted item IDs
  /// - `'deltaToken'`: token to pass on the next call (null on first call)
  ///
  /// Pass [deltaToken] from a previous call to get incremental changes only.
  /// Pass `null` to get a full enumeration.
  Future<Map<String, dynamic>> fetchDelta({String? deltaToken}) async {
    final generation = _authGeneration;
    await _ensureToken();
    _requireAuthGeneration(generation);

    final added = <Map<String, dynamic>>[];
    final deleted = <String>[];
    String? newDeltaToken;

    var url =
        deltaToken ??
        '$_graphBase/me/drive/root/delta?\$select=id,name,size,lastModifiedDateTime,folder,file,deleted,parentReference';

    do {
      final resp = await _getWithRefreshedToken(Uri.parse(url), generation);

      if (resp.statusCode != 200) {
        throw Exception(
          'OneDrive delta failed (${resp.statusCode}): ${resp.body}',
        );
      }

      final data = json.decode(resp.body) as Map<String, dynamic>;
      final items = (data['value'] as List?) ?? [];

      for (final item in items) {
        final map = item as Map<String, dynamic>;

        // Deleted items have a 'deleted' key
        if (map.containsKey('deleted')) {
          final id = map['id'] as String?;
          if (id != null) deleted.add(id);
          continue;
        }

        final name = map['name'] as String? ?? '';
        final id = map['id'] as String;
        final isFolder = map.containsKey('folder');

        final entry = <String, dynamic>{
          'name': name,
          'uuid': id,
          'type': isFolder ? 'folder' : 'file',
          if (map['lastModifiedDateTime'] != null)
            'lastModified': map['lastModifiedDateTime'],
          if (map['size'] != null) 'size': map['size'] as int,
        };

        // Extract parent path info
        final parentRef = map['parentReference'] as Map<String, dynamic>?;
        if (parentRef != null) {
          entry['parentId'] = parentRef['id'];
          if (parentRef['path'] != null) {
            entry['parentPath'] = parentRef['path'];
          }
        }

        // Capture hashes for files
        if (!isFolder) {
          final fileInfo = map['file'] as Map<String, dynamic>?;
          final hashes = fileInfo?['hashes'] as Map<String, dynamic>?;
          final crc = hashes?['crc32Hash'] as String?;
          final sha1 = hashes?['sha1Hash'] as String?;
          if (crc != null) entry['crc32Hash'] = crc;
          if (sha1 != null) entry['content_hash'] = sha1;
        }

        added.add(entry);
      }

      // Check for next page or delta link
      final nextLink = data['@odata.nextLink'] as String?;
      final deltaLink = data['@odata.deltaLink'] as String?;

      if (nextLink != null) {
        url = nextLink;
      } else {
        newDeltaToken = deltaLink;
        break;
      }
    } while (true);

    return {'added': added, 'deleted': deleted, 'deltaToken': newDeltaToken};
  }

  // --- Upload ---

  @override
  Future<void> uploadStream(
    Stream<List<int>> dataStream,
    int length,
    String fileName,
    String targetPath, {
    Function(int, int)? onProgress,
  }) async {
    if (length < 0) throw ArgumentError.value(length, 'length');
    if (length == 0) {
      await validatedTransferParts(dataStream, 0, 1).drain<void>();
      return uploadFile(const [], fileName, targetPath, onProgress: onProgress);
    }
    await _ensureToken();
    final parent = await _graphGet(
      '${_drivePath(targetPath)}?\$select=id,folder',
    );
    final parentId = parent['id'];
    if (parentId is! String || !parent.containsKey('folder')) {
      throw StateError('The upload destination is not an available folder.');
    }
    final request =
        http.Request(
            'POST',
            Uri.parse(
              '$_graphBase/me/drive/items/${Uri.encodeComponent(parentId)}:/'
              '${Uri.encodeComponent(fileName)}:/createUploadSession',
            ),
          )
          ..followRedirects = false
          ..headers.addAll({
            ..._authHeaders(),
            'Content-Type': 'application/json',
          })
          ..body = json.encode({
            'item': {
              'name': fileName,
              '@microsoft.graph.conflictBehavior': 'replace',
            },
          });
    final client = http.Client();
    Uri? sessionUri;
    var completed = false;
    try {
      final session = await sendTransferRequest(
        client,
        request,
        operation: 'OneDrive upload session',
      );
      if (session.statusCode != 200 && session.statusCode != 201) {
        throw StateError(
          'OneDrive upload session failed (${session.statusCode}).',
        );
      }
      final data = json.decode(session.body) as Map<String, dynamic>;
      sessionUri = Uri.tryParse(data['uploadUrl'] as String? ?? '');
      if (sessionUri == null ||
          sessionUri.scheme != 'https' ||
          sessionUri.host.isEmpty ||
          sessionUri.userInfo.isNotEmpty ||
          sessionUri.port != 443) {
        sessionUri = null;
        throw StateError('OneDrive returned an invalid upload session.');
      }
      var offset = 0;
      await for (final part in validatedTransferParts(
        dataStream,
        length,
        10 * 320 * 1024,
      )) {
        final end = offset + part.length;
        // The upload URL is already authorized. Graph bearer tokens must never
        // be forwarded to this separate upload host.
        final chunk = http.Request('PUT', sessionUri)
          ..followRedirects = false
          ..headers.addAll({
            'Content-Type': 'application/octet-stream',
            'Content-Range': 'bytes $offset-${end - 1}/$length',
          })
          ..bodyBytes = part;
        final response = await sendTransferRequest(
          client,
          chunk,
          operation: 'OneDrive upload',
        );
        if (end < length) {
          if (response.statusCode != 202) {
            throw StateError(
              'OneDrive did not acknowledge the uploaded range (${response.statusCode}).',
            );
          }
          final metadata = json.decode(response.body) as Map<String, dynamic>;
          final ranges = metadata['nextExpectedRanges'];
          if (ranges is! List ||
              ranges.length != 1 ||
              ranges.first is! String ||
              !RegExp('^$end-(?:[0-9]+)?\$').hasMatch(ranges.first as String)) {
            throw StateError(
              'OneDrive acknowledged a different upload offset.',
            );
          }
        } else {
          if (response.statusCode != 200 && response.statusCode != 201) {
            throw StateError(
              'OneDrive did not confirm upload completion (${response.statusCode}).',
            );
          }
          final metadata = json.decode(response.body) as Map<String, dynamic>;
          if (metadata['id'] is! String || metadata['size'] != length) {
            throw StateError(
              'OneDrive upload completion could not be verified.',
            );
          }
          completed = true;
        }
        offset = end;
        onProgress?.call(offset, length);
      }
    } finally {
      if (!completed && sessionUri != null) {
        try {
          await sendTransferRequest(
            client,
            http.Request('DELETE', sessionUri)..followRedirects = false,
            operation: 'OneDrive upload cancellation',
          );
        } catch (_) {
          // A session may already have expired or completed; never remove the
          // destination item to compensate for an ambiguous upload response.
        }
      }
      client.close();
    }
  }

  @override
  Future<void> uploadFile(
    List<int> fileData,
    String fileName,
    String targetPath, {
    Function(int, int)? onProgress,
  }) async {
    await _ensureToken();

    // This explicit byte API is retained for small editors. Transfer jobs use
    // uploadStream and a bounded upload session.
    final destination = p.posix.join(targetPath, fileName);
    final uploadUri = Uri.parse(
      '$_graphBase${_drivePath(destination)}/content',
    );

    final resp = await http.put(
      uploadUri,
      headers: {..._authHeaders(), 'Content-Type': 'application/octet-stream'},
      body: Uint8List.fromList(fileData),
    );

    if (resp.statusCode != 200 && resp.statusCode != 201) {
      throw Exception(
        'OneDrive upload failed (${resp.statusCode}): ${resp.body}',
      );
    }

    onProgress?.call(fileData.length, fileData.length);
  }

  // --- Download ---

  @override
  Stream<List<int>> downloadStream(
    String remotePath, {
    Function(int, int)? onProgress,
  }) async* {
    await _ensureToken();
    final metadata = await _graphGet(
      '${_drivePath(remotePath)}?\$select=size,@microsoft.graph.downloadUrl',
    );
    final url = metadata['@microsoft.graph.downloadUrl'];
    if (url is! String) {
      throw StateError('OneDrive did not return a download address.');
    }
    yield* streamHttpDownload(
      Uri.parse(url),
      operation: 'OneDrive download',
      expectedLength: metadata['size'] as int?,
      onProgress: onProgress,
    );
  }

  @override
  Future<Uint8List> downloadFileBytes(
    String remotePath, {
    Function(int, int)? onProgress,
  }) async {
    await _ensureToken();

    // Get download URL from item metadata
    final meta = await _graphGet(
      '${_drivePath(remotePath)}?\$select=@microsoft.graph.downloadUrl',
    );
    final downloadUrl = meta['@microsoft.graph.downloadUrl'] as String?;

    if (downloadUrl == null) {
      throw OneDriveOperationFailure(
        OneDriveOperationCode.downloadUrl,
        'No download URL for: $remotePath',
        {'path': remotePath},
      );
    }

    final resp = await http.get(Uri.parse(downloadUrl));
    if (resp.statusCode != 200) {
      throw OneDriveOperationFailure(
        OneDriveOperationCode.download,
        'OneDrive download failed (${resp.statusCode})',
        {'status': resp.statusCode},
      );
    }

    onProgress?.call(resp.bodyBytes.length, resp.bodyBytes.length);
    return resp.bodyBytes;
  }

  @override
  Future<void> downloadFileByPath(
    String remotePath,
    String localPath, {
    Function(int, int)? onProgress,
  }) async {
    final sink = File(localPath).openWrite();
    try {
      await sink.addStream(downloadStream(remotePath, onProgress: onProgress));
      await sink.flush();
    } finally {
      await sink.close();
    }
  }

  // --- Folder ---

  @override
  Future<void> createFolderPath(String path) async {
    await _ensureToken();

    final segments = path.split('/').where((s) => s.isNotEmpty).toList();
    String parentPath = '';

    for (final segment in segments) {
      final parentApiPath = parentPath.isEmpty
          ? '/me/drive/root/children'
          : '/me/drive/root:$parentPath:/children';

      final body = json.encode({
        'name': segment,
        'folder': {},
        '@microsoft.graph.conflictBehavior': 'fail',
      });

      final resp = await http.post(
        Uri.parse('$_graphBase$parentApiPath'),
        headers: {..._authHeaders(), 'Content-Type': 'application/json'},
        body: body,
      );

      // 409 Conflict = folder already exists, which is fine
      if (resp.statusCode != 201 &&
          resp.statusCode != 200 &&
          resp.statusCode != 409) {
        throw Exception(
          'OneDrive createFolder failed (${resp.statusCode}): ${resp.body}',
        );
      }

      parentPath = '$parentPath/$segment';
    }
  }

  // --- Copy ---

  @override
  Future<void> copyPath(String sourcePath, String targetPath) async {
    await _ensureToken();
    // Resolve the target folder ID
    final targetMeta = await _graphGet(
      '${_drivePath(targetPath)}?\$select=id,parentReference',
    );
    final targetId = targetMeta['id'] as String?;
    if (targetId == null) {
      throw Exception('Target folder not found: $targetPath');
    }
    final fileName = p.posix.basename(sourcePath);
    _log.info('Server-side copy (OneDrive): $sourcePath → $targetPath');
    final body = json.encode({
      'parentReference': {'id': targetId},
      'name': fileName,
      '@microsoft.graph.conflictBehavior': 'rename',
    });
    final resp = await http.post(
      Uri.parse('$_graphBase${_drivePath(sourcePath)}/copy'),
      headers: {
        ..._authHeaders(),
        'Content-Type': 'application/json',
        'Prefer': 'respond-async',
      },
      body: body,
    );
    // Graph API returns 202 Accepted for async copy; treat 200/202 as success
    if (resp.statusCode != 200 && resp.statusCode != 202) {
      throw Exception(
        'OneDrive copy failed (${resp.statusCode}): ${resp.body}',
      );
    }
  }

  // --- Delete / Move / Rename ---

  @override
  Future<void> deletePath(String path) async {
    await _ensureToken();
    final resp = await http.delete(
      Uri.parse('$_graphBase${_drivePath(path)}'),
      headers: _authHeaders(),
    );
    if (resp.statusCode != 204 && resp.statusCode != 200) {
      throw Exception(
        'OneDrive delete failed (${resp.statusCode}): ${resp.body}',
      );
    }
  }

  @override
  Future<void> movePath(String sourcePath, String targetPath) async {
    await _ensureToken();

    // Resolve target folder ID
    final targetMeta = await _graphGet(
      '${_drivePath(targetPath)}?\$select=id,parentReference',
    );
    final targetId = targetMeta['id'] as String?;
    if (targetId == null) {
      throw Exception('Target folder not found: $targetPath');
    }

    final body = json.encode({
      'parentReference': {'id': targetId},
    });

    final resp = await http.patch(
      Uri.parse('$_graphBase${_drivePath(sourcePath)}'),
      headers: {..._authHeaders(), 'Content-Type': 'application/json'},
      body: body,
    );

    if (resp.statusCode != 200) {
      throw Exception(
        'OneDrive move failed (${resp.statusCode}): ${resp.body}',
      );
    }
  }

  @override
  Future<void> renamePath(String path, String newName) async {
    await _ensureToken();

    final body = json.encode({'name': newName});
    final resp = await http.patch(
      Uri.parse('$_graphBase${_drivePath(path)}'),
      headers: {..._authHeaders(), 'Content-Type': 'application/json'},
      body: body,
    );

    if (resp.statusCode != 200) {
      throw Exception(
        'OneDrive rename failed (${resp.statusCode}): ${resp.body}',
      );
    }
  }

  // --- Full-text search ---

  @override
  Future<List<Map<String, dynamic>>> fullTextSearch(
    String query,
    String remotePath,
  ) async {
    await _ensureToken();

    // Microsoft Graph search endpoint
    final body = json.encode({
      'requests': [
        {
          'entityTypes': ['driveItem'],
          'query': {'queryString': query},
          'from': 0,
          'size': 100,
        },
      ],
    });

    final resp = await http.post(
      Uri.parse('$_graphBase/search/query'),
      headers: {..._authHeaders(), 'Content-Type': 'application/json'},
      body: body,
    );

    if (resp.statusCode != 200) {
      // Fallback to default implementation if search endpoint unavailable
      return super.fullTextSearch(query, remotePath);
    }

    final data = json.decode(resp.body) as Map<String, dynamic>;
    final results = <Map<String, dynamic>>[];

    final values = (data['value'] as List?) ?? [];
    for (final resultSet in values) {
      final hits = (resultSet['hitsContainers'] as List?) ?? [];
      for (final container in hits) {
        final hitList = (container['hits'] as List?) ?? [];
        for (final hit in hitList) {
          final resource = hit['resource'] as Map<String, dynamic>?;
          if (resource == null) continue;

          final name = resource['name'] as String? ?? 'Unknown';
          final id = resource['id'] as String? ?? '';
          final size = resource['size'] as int? ?? 0;
          final webUrl = resource['webUrl'] as String? ?? '';

          // Extract summary/snippet from hit
          final summary =
              hit['summary'] as String? ?? 'Content matches "$query"';

          results.add({
            'name': name,
            'uuid': id,
            'path': webUrl,
            'size': size,
            if (resource['lastModifiedDateTime'] != null)
              'lastModified': resource['lastModifiedDateTime'],
            'snippet': summary,
          });
        }
      }
    }

    return results;
  }

  // --- Internal ---

  Map<String, String> _authHeaders() => {
    'Authorization': 'Bearer $_accessToken',
  };

  Future<void> _ensureToken() async {
    if (_accessToken == null) {
      throw OneDriveOperationFailure(
        OneDriveOperationCode.notAuthenticated,
        'Not authenticated',
      );
    }
    if (_tokenExpiry != null && DateTime.now().isAfter(_tokenExpiry!)) {
      await _refreshAccessToken();
    }
  }

  Future<void> _refreshAccessToken({
    int? generation,
    String? rejectedToken,
  }) async {
    final session = generation ?? _authGeneration;
    _requireAuthGeneration(session);
    // A delayed 401 can arrive after another request renewed this token.
    if (rejectedToken != null && rejectedToken != _accessToken) return;

    final refresh = _refreshInFlight ??= Future<void>.microtask(
      () => _performRefresh(session),
    );
    try {
      await refresh;
      _requireAuthGeneration(session);
    } finally {
      if (identical(_refreshInFlight, refresh)) _refreshInFlight = null;
    }
  }

  Future<void> _performRefresh(int generation) async {
    _requireAuthGeneration(generation);
    if (_refreshToken == null || _clientId == null) {
      throw OneDriveOperationFailure(
        OneDriveOperationCode.refreshCredentials,
        'Cannot refresh: missing refresh token or client ID',
      );
    }

    final body = <String, String>{
      'client_id': _clientId!,
      'grant_type': 'refresh_token',
      'refresh_token': _refreshToken!,
      'scope': _scopes,
    };
    if (_clientSecret != null && _clientSecret!.isNotEmpty) {
      body['client_secret'] = _clientSecret!;
    }

    final resp = await http.post(Uri.parse(_tokenUrl), body: body);
    _requireAuthGeneration(generation);
    if (resp.statusCode != 200) {
      throw Exception(
        'Token refresh failed (${resp.statusCode}): ${resp.body}',
      );
    }

    final data = json.decode(resp.body) as Map<String, dynamic>;
    final accessToken = data['access_token'] as String;
    final refreshToken = data['refresh_token'] as String?;
    final expiresIn = data['expires_in'] as int? ?? 3600;
    _accessToken = accessToken;
    if (refreshToken != null) _refreshToken = refreshToken;
    _tokenExpiry = DateTime.now().add(Duration(seconds: expiresIn - 60));
  }

  Future<void> _browserOAuthFlow(int generation) async {
    const redirectUri = 'http://localhost:$_redirectPort';

    final authUri = Uri.parse(_authUrl).replace(
      queryParameters: {
        'client_id': _clientId!,
        'redirect_uri': redirectUri,
        'response_type': 'code',
        'scope': _scopes,
        'response_mode': 'query',
      },
    );

    final server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      _redirectPort,
    );

    if (await canLaunchUrl(authUri)) {
      await launchUrl(authUri, mode: LaunchMode.externalApplication);
    } else {
      await server.close();
      throw const ConnectionFailure(
        ConnectionFailureCode.oauthBrowserUnavailable,
        'Could not open browser for Microsoft authorization',
        {'provider': 'Microsoft'},
      );
    }

    String? authCode;
    try {
      await for (final request in server) {
        final page = await OAuthCallbackPage.effective();
        final code = request.uri.queryParameters['code'];
        final error = request.uri.queryParameters['error'];

        if (error != null) {
          request.response
            ..statusCode = 200
            ..headers.contentType = ContentType.html
            ..write(
              '<html><body><h2>Authorization denied: $error</h2><p>You can close this window.</p></body></html>',
            );
          await request.response.close();
          break;
        }

        if (code != null) {
          authCode = code;
          request.response
            ..statusCode = 200
            ..headers.contentType = ContentType.html
            ..write(
              '<html><body><h2>Authorization successful!</h2><p>You can close this window and return to CrispCloud.</p></body></html>',
            );
          await request.response.close();
          break;
        }

        request.response
          ..statusCode = 404
          ..write(page.notFound);
        await request.response.close();
      }
    } finally {
      await server.close();
    }

    if (authCode == null) {
      throw const ConnectionFailure(
        ConnectionFailureCode.oauthCancelled,
        'Microsoft authorization was cancelled or failed',
        {'provider': 'Microsoft'},
      );
    }

    // Exchange code for tokens
    _requireAuthGeneration(generation);
    final tokenBody = <String, String>{
      'code': authCode,
      'client_id': _clientId!,
      'redirect_uri': redirectUri,
      'grant_type': 'authorization_code',
      'scope': _scopes,
    };
    if (_clientSecret != null && _clientSecret!.isNotEmpty) {
      tokenBody['client_secret'] = _clientSecret!;
    }

    final tokenResp = await http.post(Uri.parse(_tokenUrl), body: tokenBody);
    _requireAuthGeneration(generation);
    if (tokenResp.statusCode != 200) {
      throw Exception(
        'Token exchange failed (${tokenResp.statusCode}): ${tokenResp.body}',
      );
    }

    final tokenData = json.decode(tokenResp.body) as Map<String, dynamic>;
    _accessToken = tokenData['access_token'] as String;
    _refreshToken = tokenData['refresh_token'] as String?;
    final expiresIn = tokenData['expires_in'] as int? ?? 3600;
    _tokenExpiry = DateTime.now().add(Duration(seconds: expiresIn - 60));
  }

  // --- Shared Libraries (SharePoint Sites) ---

  /// List SharePoint sites the user has access to.
  ///
  /// Returns site metadata: id, displayName, webUrl.
  Future<List<Map<String, dynamic>>> listSharedLibraries() async {
    await _ensureToken();

    final resp = await _graphGet(
      '/me/followedSites?\$select=id,displayName,webUrl',
    );
    final sites = (resp['value'] as List?) ?? [];

    return sites.map((s) {
      final site = s as Map<String, dynamic>;
      return <String, dynamic>{
        'id': site['id'],
        'name': site['displayName'] ?? 'Unknown Site',
        'webUrl': site['webUrl'],
      };
    }).toList();
  }

  /// List document libraries (drives) within a SharePoint site.
  Future<List<Map<String, dynamic>>> listSiteDrives(String siteId) async {
    await _ensureToken();

    final resp = await _graphGet(
      '/sites/$siteId/drives?\$select=id,name,driveType,webUrl',
    );
    final drives = (resp['value'] as List?) ?? [];

    return drives.map((d) {
      final drive = d as Map<String, dynamic>;
      return <String, dynamic>{
        'id': drive['id'],
        'name': drive['name'] ?? 'Document Library',
        'driveType': drive['driveType'] ?? 'documentLibrary',
        'webUrl': drive['webUrl'],
      };
    }).toList();
  }

  /// List files and folders in a SharePoint document library.
  ///
  /// [driveId] — the drive ID from [listSiteDrives].
  /// [path] — folder path within the library (default: root).
  Future<Map<String, List<Map<String, dynamic>>>> listSharedLibraryPath(
    String driveId, {
    String path = '/',
  }) async {
    await _ensureToken();

    final endpoint = path == '/' || path.isEmpty
        ? '/drives/$driveId/root/children'
        : '/drives/$driveId/root:$path:/children';

    final folders = <Map<String, dynamic>>[];
    final files = <Map<String, dynamic>>[];

    String? nextLink;
    var resp = await _graphGet(
      '$endpoint?\$select=id,name,size,lastModifiedDateTime,folder,file&\$top=200',
    );

    do {
      for (final item in (resp['value'] as List?) ?? []) {
        final map = item as Map<String, dynamic>;
        final isFolder = map.containsKey('folder');
        final entry = <String, dynamic>{
          'name': map['name'] as String? ?? 'Unknown',
          'uuid': map['id'] as String,
          if (map['lastModifiedDateTime'] != null)
            'lastModified': map['lastModifiedDateTime'],
          if (map['size'] != null) 'size': (map['size'] as num).toInt(),
        };

        if (isFolder) {
          folders.add(entry);
        } else {
          files.add(entry);
        }
      }

      nextLink = resp['@odata.nextLink'] as String?;
      if (nextLink != null) {
        resp = await _graphGet(nextLink);
      }
    } while (nextLink != null);

    return {'folders': folders, 'files': files};
  }

  /// Search for content across all accessible SharePoint sites.
  Future<List<Map<String, dynamic>>> searchSharePoint(String query) async {
    await _ensureToken();

    final resp = await _graphGet(
      "/search/query?requests=[{\"entityTypes\":[\"driveItem\"],"
      "\"query\":{\"queryString\":\"${Uri.encodeComponent(query)}\"}}]",
    );

    final results = <Map<String, dynamic>>[];
    final hits = resp['value'] as List? ?? [];
    for (final hitSet in hits) {
      final hitsResult = (hitSet as Map)['hitsContainers'] as List? ?? [];
      for (final container in hitsResult) {
        for (final hit in ((container as Map)['hits'] as List? ?? [])) {
          final resource =
              (hit as Map)['resource'] as Map<String, dynamic>? ?? {};
          results.add({
            'name': resource['name'] ?? 'Unknown',
            'webUrl': resource['webUrl'],
            'size': resource['size'],
            'lastModified': resource['lastModifiedDateTime'],
          });
        }
      }
    }
    return results;
  }

  Future<void> _fetchUserEmail(int generation) async {
    try {
      final data = await _graphGet('/me?\$select=userPrincipalName,mail');
      if (generation != _authGeneration) return;
      _email = (data['mail'] ?? data['userPrincipalName']) as String?;
    } catch (_) {}
  }

  Future<http.Response> _getWithRefreshedToken(Uri uri, int generation) async {
    _requireAuthGeneration(generation);
    final token = _accessToken;
    var response = await http.get(uri, headers: _authHeaders());
    _requireAuthGeneration(generation);
    if (response.statusCode == 401) {
      await _refreshAccessToken(generation: generation, rejectedToken: token);
      _requireAuthGeneration(generation);
      response = await http.get(uri, headers: _authHeaders());
      _requireAuthGeneration(generation);
    }
    return response;
  }

  Future<Map<String, dynamic>> _graphGet(String endpoint) async {
    final url = endpoint.startsWith('http') ? endpoint : '$_graphBase$endpoint';
    final resp = await _getWithRefreshedToken(Uri.parse(url), _authGeneration);

    if (resp.statusCode != 200) {
      throw OneDriveOperationFailure(
        OneDriveOperationCode.graph,
        'Graph API error (${resp.statusCode}): ${resp.body}',
        {'status': resp.statusCode, 'body': resp.body},
      );
    }

    return json.decode(resp.body) as Map<String, dynamic>;
  }
}
