import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'oauth.dart';
import 'provider.dart';

class DriveDownloadLimit extends DriveException {
  const DriveDownloadLimit()
    : super('Download exceeds the configured byte limit.');
}

class DriveItem {
  final String id, name, path;
  final bool isDirectory;
  final int? size;
  final String? modifiedAt, mimeType;
  const DriveItem({
    required this.id,
    required this.name,
    required this.path,
    required this.isDirectory,
    this.size,
    this.modifiedAt,
    this.mimeType,
  });
}

/// Validated absolute remote paths. No platform-dependent Windows separators.
String drivePath(String value) {
  if (value.contains('\\') || value.contains('\x00')) {
    throw const DriveException('Remote paths must use forward slashes.');
  }
  final parts = value.split('/').where((part) => part.isNotEmpty).toList();
  if (parts.any((part) => part == '.' || part == '..')) {
    throw const DriveException('Relative path components are not supported.');
  }
  return '/${parts.join('/')}';
}

String _parent(String path) => path.substring(0, path.lastIndexOf('/') + 1);
String _name(String path) => path.substring(path.lastIndexOf('/') + 1);
String _segment(String value) => Uri.encodeComponent(value);
const _folderMime = 'application/vnd.google-apps.folder';
const _fields = 'id,name,mimeType,size,modifiedTime,parents';

Uri _transferUri(String value) {
  try {
    return Uri.parse(value);
  } catch (_) {
    throw const DriveException('Invalid provider transfer URL.');
  }
}

/// REST implementation with injected HTTP and credentials. It does not import
/// Flutter, launch browsers, or decide where credentials are stored.
class DriveClient {
  final OAuthSession auth;
  DriveClient(this.auth);
  bool get _google => auth.provider == DriveProvider.google;
  String get _base => _google
      ? 'https://www.googleapis.com/drive/v3'
      : 'https://graph.microsoft.com/v1.0';

  void _trustedApi(Uri uri) {
    final base = Uri.parse(_base);
    if (uri.scheme != 'https' ||
        uri.host != base.host ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        !(_google
            ? (uri.path.startsWith('/drive/v3/') ||
                  uri.path.startsWith('/upload/drive/v3/'))
            : uri.path.startsWith('/v1.0/'))) {
      throw const DriveException('Unexpected provider API URL.');
    }
  }

  Future<http.Response> _request(
    String method,
    Uri uri, {
    Object? json,
    List<int>? bytes,
    Map<String, String> headers = const {},
    bool missingAllowed = false,
  }) async {
    _trustedApi(uri);
    var token = await auth.accessToken();
    for (var attempt = 0; attempt < 2; attempt++) {
      final request = http.Request(method, uri)..followRedirects = false;
      request.headers.addAll({'Authorization': 'Bearer $token', ...headers});
      if (json != null) {
        request.headers['Content-Type'] = 'application/json';
        request.body = jsonEncode(json);
      } else if (bytes != null) {
        request.bodyBytes = bytes;
      }
      final response = await auth.send(request);
      if (response.statusCode == 401 && attempt == 0) {
        token = await auth.accessToken(rejectedToken: token);
        continue;
      }
      if (response.statusCode >= 200 && response.statusCode < 300 ||
          missingAllowed && response.statusCode == 404) {
        return response;
      }
      throw DriveException('Drive operation failed.', response.statusCode);
    }
    throw const DriveException(
      'Authentication failed. Reconnect this provider.',
    );
  }

  Uri _uri(String path, [Map<String, String>? query]) =>
      Uri.parse('$_base$path').replace(queryParameters: query);

  Future<Map<String, dynamic>> _json(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
  }) async =>
      decodeObject(await _request(method, _uri(path, query), json: body));

  DriveItem _item(Map<String, dynamic> raw, String parent) {
    final name = _google
        ? GDriveNameCodec.fromDrive(raw['name'] as String)
        : raw['name'] as String;
    if (_google && GDriveNameCodec.toDrive(name) != raw['name']) {
      throw const DriveException(
        'Google Drive filename cannot be mapped to a unique path.',
      );
    }
    // Never let remote names escape their listed directory.
    if (name.isEmpty ||
        name == '.' ||
        name == '..' ||
        name.contains('/') ||
        name.contains('\\') ||
        name.contains('\x00')) {
      throw const DriveException(
        'Provider returned an unaddressable filename.',
      );
    }
    return DriveItem(
      id: raw['id'] as String,
      name: name,
      path: drivePath('$parent/$name'),
      isDirectory: _google
          ? raw['mimeType'] == _folderMime
          : raw['folder'] != null,
      size: int.tryParse('${raw['size']}'),
      modifiedAt:
          raw[_google ? 'modifiedTime' : 'lastModifiedDateTime'] as String?,
      mimeType: raw['mimeType'] as String?,
    );
  }

  Future<List<Map<String, dynamic>>> _googleFiles(String query) async {
    final items = <Map<String, dynamic>>[];
    String? page;
    final seen = <String>{};
    do {
      final result = await _json(
        'GET',
        '/files',
        query: {
          'q': query,
          'fields': 'nextPageToken,incompleteSearch,files($_fields)',
          'pageSize': '1000',
          if (page != null) 'pageToken': page,
        },
      );
      if (result['incompleteSearch'] == true) {
        throw const DriveException(
          'Google Drive returned incomplete search results.',
        );
      }
      items.addAll((result['files'] as List).cast<Map<String, dynamic>>());
      page = result['nextPageToken'] as String?;
      if (page != null && !seen.add(page)) {
        throw const DriveException('Repeated Drive pagination token.');
      }
    } while (page != null);
    return items;
  }

  Future<DriveItem?> stat(String remotePath) async {
    final path = drivePath(remotePath);
    if (!_google) {
      final response = await _request(
        'GET',
        _uri(graphDrivePath(path)),
        missingAllowed: true,
      );
      if (response.statusCode == 404) return null;
      final raw = decodeObject(response);
      if (path == '/') {
        return DriveItem(
          id: raw['id'] as String,
          name: '',
          path: '/',
          isDirectory: true,
        );
      }
      return _item(raw, _parent(path));
    }
    var current = const DriveItem(
      id: 'root',
      name: '',
      path: '/',
      isDirectory: true,
    );
    if (path == '/') return current;
    for (final part in path.substring(1).split('/')) {
      if (!current.isDirectory) return null;
      final matches = await _googleFiles(
        "'${escapeDriveQuery(current.id)}' in parents and name='${escapeDriveQuery(GDriveNameCodec.toDrive(part))}' and trashed=false",
      );
      if (matches.isEmpty) return null;
      if (matches.length != 1) {
        throw const DriveException(
          'Ambiguous Google Drive path: duplicate names. Rename the duplicates in Drive.',
        );
      }
      current = _item(matches.single, current.path);
    }
    return current;
  }

  Future<DriveItem> _require(String path, {bool folder = false}) async {
    final item = await stat(path);
    if (item == null) {
      throw const DriveException('Remote item does not exist.', 404);
    }
    if (folder && !item.isDirectory) {
      throw const DriveException('Remote parent is not a directory.');
    }
    return item;
  }

  Future<List<DriveItem>> list(String remotePath) async {
    final path = drivePath(remotePath);
    final folder = await _require(path, folder: true);
    if (_google) {
      final children = (await _googleFiles(
        "'${escapeDriveQuery(folder.id)}' in parents and trashed=false",
      )).map((raw) => _item(raw, path)).toList();
      final names = <String>{};
      for (final child in children) {
        if (!names.add(child.name)) {
          throw const DriveException(
            'Ambiguous Google Drive listing: duplicate names.',
          );
        }
      }
      return children;
    }
    Uri? next = _uri('/me/drive/items/${_segment(folder.id)}/children');
    final seen = <String>{};
    final items = <DriveItem>[];
    while (next != null) {
      if (!seen.add(next.toString())) {
        throw const DriveException('Repeated Graph pagination URL.');
      }
      final result = decodeObject(await _request('GET', next));
      items.addAll(
        (result['value'] as List).map(
          (raw) => _item(raw as Map<String, dynamic>, path),
        ),
      );
      next = result['@odata.nextLink'] == null
          ? null
          : _transferUri(result['@odata.nextLink'] as String);
    }
    return items;
  }

  Future<void> createDirectory(String remotePath) async {
    final path = drivePath(remotePath);
    if (path == '/') return;
    var current = '/';
    for (final part in path.substring(1).split('/')) {
      final target = drivePath('$current/$part');
      final existing = await stat(target);
      if (existing != null) {
        if (!existing.isDirectory) {
          throw const DriveException(
            'A file occupies the requested directory path.',
          );
        }
      } else {
        final parent = await _require(current, folder: true);
        if (_google) {
          await _json(
            'POST',
            '/files',
            body: {
              'name': GDriveNameCodec.toDrive(part),
              'mimeType': _folderMime,
              'parents': [parent.id],
            },
          );
        } else {
          await _json(
            'POST',
            '/me/drive/items/${_segment(parent.id)}/children',
            body: {
              'name': part,
              'folder': <String, dynamic>{},
              '@microsoft.graph.conflictBehavior': 'fail',
            },
          );
        }
      }
      current = target;
    }
  }

  Future<void> delete(String remotePath) async {
    final path = drivePath(remotePath);
    if (path == '/') {
      throw const DriveException('Cannot delete the drive root.');
    }
    final item = await _require(path);
    if (_google) {
      await _request(
        'PATCH',
        _uri('/files/${_segment(item.id)}'),
        json: {'trashed': true},
      );
    } else {
      await _request('DELETE', _uri('/me/drive/items/${_segment(item.id)}'));
    }
  }

  Future<void> move(String sourcePath, String targetPath) async {
    final source = drivePath(sourcePath), target = drivePath(targetPath);
    if (source == '/' || target == '/' || target.startsWith('$source/')) {
      throw const DriveException('Invalid move destination.');
    }
    if (source == target) return;
    final item = await _require(source);
    if (await stat(target) != null) {
      throw const DriveException('Move destination already exists.');
    }
    final parent = await _require(_parent(target), folder: true);
    if (_google) {
      final metadata = await _json(
        'GET',
        '/files/${_segment(item.id)}',
        query: {'fields': 'parents'},
      );
      await _json(
        'PATCH',
        '/files/${_segment(item.id)}',
        query: {
          if (!(metadata['parents'] as List).contains(parent.id)) ...{
            'addParents': parent.id,
            'removeParents': (metadata['parents'] as List).join(','),
          },
        },
        body: {'name': GDriveNameCodec.toDrive(_name(target))},
      );
    } else {
      await _json(
        'PATCH',
        '/me/drive/items/${_segment(item.id)}',
        body: {
          'name': _name(target),
          'parentReference': {'id': parent.id},
          '@microsoft.graph.conflictBehavior': 'fail',
        },
      );
    }
  }

  /// Explicitly unsupported: the CLI contract requires expiring links, which
  /// neither provider can guarantee for arbitrary accounts/anonymous grants.
  Future<String> share(String path, {Duration? expires}) async =>
      throw UnsupportedError(
        'Expiring share links are not supported by this CLI adapter.',
      );

  void _trustedTransfer(Uri uri) {
    final hosts = _google
        ? ['googleapis.com', 'googleusercontent.com']
        : ['1drv.com', 'onedrive.com', 'sharepoint.com', 'storage.live.com'];
    if (uri.scheme != 'https' ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        !hosts.any((host) => uri.host == host || uri.host.endsWith('.$host'))) {
      throw const DriveException('Unexpected provider transfer URL.');
    }
  }

  Future<http.StreamedResponse> _download(String path, {int? limit}) async {
    final item = await _require(path);
    if (item.isDirectory) {
      throw const DriveException('Cannot download a directory.');
    }
    if (_google &&
        (item.mimeType ?? '').startsWith('application/vnd.google-apps.')) {
      throw UnsupportedError(
        'Google native documents require an explicit export; use the GUI.',
      );
    }
    if (limit != null && (item.size ?? 0) > limit) {
      throw const DriveDownloadLimit();
    }
    Uri uri;
    String? token;
    if (_google) {
      uri = _uri('/files/${_segment(item.id)}', {'alt': 'media'});
      token = await auth.accessToken();
    } else {
      final raw = await _json(
        'GET',
        '/me/drive/items/${_segment(item.id)}',
        query: {'\$select': '@microsoft.graph.downloadUrl'},
      );
      uri = _transferUri(raw['@microsoft.graph.downloadUrl'] as String);
    }
    var refreshed = false;
    for (var hops = 0; hops < 5; hops++) {
      _trustedTransfer(uri);
      final request = http.Request('GET', uri)..followRedirects = false;
      request.headers['Accept-Encoding'] = 'identity';
      if (token != null) request.headers['Authorization'] = 'Bearer $token';
      http.StreamedResponse response;
      try {
        response = await auth.client.send(request).timeout(auth.requestTimeout);
      } catch (_) {
        throw const DriveException('Download request failed or timed out.');
      }
      if (response.statusCode == 401 && token != null && !refreshed) {
        await response.stream.timeout(auth.requestTimeout).drain<void>();
        token = await auth.accessToken(rejectedToken: token);
        refreshed = true;
        continue;
      }
      if ([301, 302, 303, 307, 308].contains(response.statusCode)) {
        await response.stream.timeout(auth.requestTimeout).drain<void>();
        final location = response.headers['location'];
        if (location == null) {
          throw const DriveException('Missing download redirect.');
        }
        uri = uri.resolveUri(_transferUri(location));
        token = null; // Never forward an OAuth bearer token to a transfer host.
        continue;
      }
      if (response.statusCode != 200) {
        await response.stream.timeout(auth.requestTimeout).drain<void>();
        throw DriveException('Download failed.', response.statusCode);
      }
      final length = response.contentLength;
      if (limit != null && length != null && length > limit) {
        await response.stream.listen(null).cancel();
        throw const DriveDownloadLimit();
      }
      if (item.size != null && length != null && item.size != length) {
        await response.stream.listen(null).cancel();
        throw const DriveException('Download size changed since lookup.');
      }
      return http.StreamedResponse(
        response.stream,
        200,
        contentLength: length ?? item.size,
      );
    }
    throw const DriveException('Too many download redirects.');
  }

  Future<Uint8List> downloadBytes(
    String path, {
    int limit = 64 * 1024 * 1024,
  }) async {
    if (limit < 1) throw ArgumentError.value(limit, 'limit');
    final response = await _download(drivePath(path), limit: limit);
    final bytes = BytesBuilder(copy: false);
    try {
      await for (final chunk in response.stream.timeout(auth.requestTimeout)) {
        if (bytes.length + chunk.length > limit) {
          throw const DriveDownloadLimit();
        }
        bytes.add(chunk);
      }
    } on DriveException {
      rethrow;
    } catch (_) {
      throw const DriveException('Download interrupted.');
    }
    if (response.contentLength != null &&
        bytes.length != response.contentLength) {
      throw const DriveException('Incomplete download.');
    }
    return bytes.takeBytes();
  }

  Future<void> downloadFile(
    String path,
    File destination, {
    void Function(int, int)? onProgress,
  }) async {
    // Stage alongside the destination so a failed transfer leaves it untouched.
    final stageDir = await destination.parent.createTemp('.crisp-download-');
    final stage = File('${stageDir.path}/content');

    try {
      final response = await _download(drivePath(path));
      var received = 0;
      final sink = stage.openWrite();
      try {
        await for (final chunk in response.stream.timeout(
          auth.requestTimeout,
        )) {
          if (response.contentLength != null &&
              received + chunk.length > response.contentLength!) {
            throw const DriveException('Download exceeds expected size.');
          }
          sink.add(chunk);
          await sink.flush();
          received += chunk.length;
          onProgress?.call(received, response.contentLength ?? 0);
        }
      } finally {
        await sink.close();
      }
      if (response.contentLength != null &&
          received != response.contentLength) {
        throw const DriveException('Incomplete download.');
      }
      await stage.rename(destination.path);
    } on DriveException {
      rethrow;
    } on UnsupportedError {
      rethrow;
    } catch (_) {
      throw const DriveException(
        'Download interrupted or destination could not be written.',
      );
    } finally {
      await stageDir.delete(recursive: true);
    }
  }

  Future<void> upload(
    List<int> bytes,
    String name,
    String directory, {
    void Function(int, int)? onProgress,
  }) => _upload(
    bytes.length,
    (start, end) async => bytes.sublist(start, end),
    name,
    directory,
    onProgress,
  );

  Future<void> uploadFile(
    File file,
    String name,
    String directory, {
    void Function(int, int)? onProgress,
  }) async {
    final handle = await file.open();
    try {
      await _upload(
        await handle.length(),
        (start, end) async {
          await handle.setPosition(start);
          final bytes = await handle.read(end - start);
          if (bytes.length != end - start) {
            throw const DriveException('Local file changed during upload.');
          }
          return bytes;
        },
        name,
        directory,
        onProgress,
      );
    } finally {
      await handle.close();
    }
  }

  Future<void> _upload(
    int size,
    Future<List<int>> Function(int, int) read,
    String name,
    String directory,
    void Function(int, int)? progress,
  ) async {
    if (name.isEmpty ||
        name.contains('/') ||
        name.contains('\\') ||
        name == '.' ||
        name == '..' ||
        name.contains('\x00')) {
      throw const DriveException('Invalid upload filename.');
    }
    final parent = await _require(drivePath(directory), folder: true);
    final target = drivePath('${parent.path}/$name');
    final existing = await stat(target);
    if (existing?.isDirectory == true) {
      throw const DriveException('Upload destination is a directory.');
    }
    // Zero-byte files use simple requests; non-empty files use bounded chunks.
    if (size == 0) {
      if (_google) {
        if (existing != null) {
          await _request(
            'PATCH',
            Uri.parse(
              'https://www.googleapis.com/upload/drive/v3/files/${_segment(existing.id)}?uploadType=media',
            ),
            bytes: [],
          );
        } else {
          await _json(
            'POST',
            '/files',
            body: {
              'name': GDriveNameCodec.toDrive(name),
              'parents': [parent.id],
            },
          );
        }
      } else {
        await _request(
          'PUT',
          _uri(
            existing == null
                ? '/me/drive/items/${_segment(parent.id)}:/${_segment(name)}:/content'
                : '/me/drive/items/${_segment(existing.id)}/content',
          ),
          bytes: [],
          headers: {'Content-Type': 'application/octet-stream'},
        );
      }
      progress?.call(0, 0);
      return;
    }
    Uri session;
    if (_google) {
      final response = await _request(
        existing == null ? 'POST' : 'PATCH',
        Uri.parse(
          'https://www.googleapis.com/upload/drive/v3/files${existing == null ? '' : '/${_segment(existing.id)}'}?uploadType=resumable',
        ),
        json: {
          if (existing == null) ...{
            'name': GDriveNameCodec.toDrive(name),
            'parents': [parent.id],
          },
        },
        headers: {
          'X-Upload-Content-Length': '$size',
          'X-Upload-Content-Type': 'application/octet-stream',
        },
      );
      final location = response.headers['location'];
      if (location == null) {
        throw const DriveException('Missing resumable upload URL.');
      }
      session = _transferUri(location);
      _trustedApi(session);
    } else {
      final result = await _json(
        'POST',
        existing == null
            ? '/me/drive/items/${_segment(parent.id)}:/${_segment(name)}:/createUploadSession'
            : '/me/drive/items/${_segment(existing.id)}/createUploadSession',
        body: {
          'item': {
            '@microsoft.graph.conflictBehavior': existing == null
                ? 'fail'
                : 'replace',
            'name': name,
          },
        },
      );
      session = _transferUri(result['uploadUrl'] as String);
      _trustedTransfer(session);
    }
    // 10 MiB is a multiple of Google's 256 KiB and Graph's 320 KiB units.
    const chunkSize = 10 * 1024 * 1024;
    for (var start = 0; start < size; start += chunkSize) {
      final end = min(start + chunkSize, size);
      final request = http.Request('PUT', session)
        ..followRedirects = false
        ..headers.addAll({
          'Content-Type': 'application/octet-stream',
          'Content-Range': 'bytes $start-${end - 1}/$size',
        })
        ..bodyBytes = await read(start, end);
      // Graph upload URLs are preauthenticated and MUST NOT receive Bearer.
      if (_google) {
        request.headers['Authorization'] = 'Bearer ${await auth.accessToken()}';
      }
      final response = await auth.send(request);
      final finalChunk = end == size;
      if (finalChunk
          ? ![200, 201].contains(response.statusCode)
          : response.statusCode != (_google ? 308 : 202)) {
        throw DriveException(
          'Upload was not acknowledged; inspect the destination before retrying.',
          response.statusCode,
        );
      }
      if (!finalChunk) {
        if (_google) {
          if (response.headers['range'] != 'bytes=0-${end - 1}') {
            throw const DriveException('Unexpected Google upload offset.');
          }
        } else {
          final ranges = decodeObject(response)['nextExpectedRanges'];
          if (ranges is! List ||
              ranges.length != 1 ||
              ranges.single != '$end-') {
            throw const DriveException('Unexpected OneDrive upload offset.');
          }
        }
      }
      progress?.call(end, size);
    }
  }

  void close() => auth.close();
}
