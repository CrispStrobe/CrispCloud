import 'package:collection/collection.dart';
import 'dart:convert';
import 'sftp_reader.dart';
import 'smb_session.dart' if (dart.library.js_interop) 'smb_session_web.dart';
import 'download_state.dart';
import 'smb_backend.dart';
import 'dart:io';
import 'dart:typed_data';
import 'package:xml/xml.dart';

enum RemoteErrorCode {
  accessDenied,
  redirects,
  httpStatus,
  unreachable,
  sftpConnect,
  smbAuth,
  smbNotFound,
  smbRequest,
  smbPaused,
  closed,
  paused,
  outsideRoot,
  invalidPath,
  folderTooLarge,
  libraryTooLarge,
  invalidFile,
  fileChanged,
  incomplete,
  linksUnsupported,
  chooseFile,
  interrupted,
  deleteRoot,
  encodedAudio,
  invalidRange,
  inconsistentLength,
  downloadLimit,
  invalidCredentials,
  invalidUrl,
  invalidShare,
  invalidFingerprint,
  smbWebUnsupported,
  sftpOffsetRequired,
}

abstract interface class RemoteLocalizedFailure {
  RemoteErrorCode? get code;
  Map<String, Object> get arguments;
}

class RemoteFormatException extends FormatException
    implements RemoteLocalizedFailure {
  const RemoteFormatException(
    super.message,
    this.code, {
    this.arguments = const {},
  });
  @override
  final RemoteErrorCode code;
  @override
  final Map<String, Object> arguments;
}

class RemoteUnsupportedError extends UnsupportedError
    implements RemoteLocalizedFailure {
  RemoteUnsupportedError(super.message, this.code, {this.arguments = const {}});
  @override
  final RemoteErrorCode code;
  @override
  final Map<String, Object> arguments;
}

class RemoteException implements Exception, RemoteLocalizedFailure {
  final String message;
  final bool retryable;
  final Object? cause;
  @override
  final RemoteErrorCode? code;
  @override
  final Map<String, Object> arguments;
  const RemoteException(
    this.message, {
    this.retryable = false,
    this.cause,
    this.code,
    this.arguments = const {},
  });
  @override
  String toString() => message;
}

class RemoteConnection {
  final String id, name, kind, username, secret;
  final Uri url;
  final bool allowLocalHttp;
  final bool requireEncryption;
  final SmbBackend? smbBackend;
  final String? hostKey;
  RemoteConnection({
    required this.id,
    required this.name,
    required this.kind,
    required String url,
    this.username = '',
    required this.secret,
    this.allowLocalHttp = false,
    this.requireEncryption = true,
    this.smbBackend,
    this.hostKey,
  }) : url = validateUrl(
         url,
         allowLocalHttp,
         sftp: kind == 'sftp',
         smb: kind == 'smb',
       ) {
    if (!{'plex', 'webdav', 'sftp', 'smb'}.contains(kind) ||
        ({'sftp', 'smb'}.contains(kind) && username.trim().isEmpty) ||
        (hostKey != null &&
            !RegExp(r'^SHA256:[A-Za-z0-9+/]{43}$').hasMatch(hostKey!)) ||
        name.trim().isEmpty ||
        secret.isEmpty ||
        name.length > 200 ||
        username.contains(':') ||
        secret.contains('\r') ||
        secret.contains('\n')) {
      throw const RemoteFormatException(
        'Enter a connection name and valid credentials.',
        RemoteErrorCode.invalidCredentials,
      );
    }
  }
  static Uri validateUrl(
    String text,
    bool localHttp, {
    bool sftp = false,
    bool smb = false,
  }) {
    final uri = Uri.tryParse(text.trim());
    if (uri == null ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (sftp || smb
            ? uri.scheme != (smb ? 'smb' : 'sftp')
            : (uri.scheme != 'https' &&
                  !(uri.scheme == 'http' &&
                      localHttp &&
                      isLocalHost(uri.host))))) {
      throw const RemoteFormatException(
        'Use smb://host/share/ for SMB, sftp:// for SFTP, or HTTPS for Plex/WebDAV. Local HTTP requires explicit opt-in.',
        RemoteErrorCode.invalidUrl,
      );
    }
    final result = uri.replace(
      path: '${uri.path.replaceFirst(RegExp(r'/+$'), '')}/',
    );
    _safePath(result);
    if (smb &&
        (result.pathSegments.firstOrNull?.isEmpty != false ||
            result.pathSegments.any((s) => s.contains('/')) ||
            (result.hasPort && result.port <= 0) ||
            result.port > 65535)) {
      throw const RemoteFormatException(
        'Enter an SMB share: smb://host/share/.',
        RemoteErrorCode.invalidShare,
      );
    }
    return result;
  }

  static bool isLocalHost(String host) {
    if (host == 'localhost' || host.endsWith('.local')) return true;
    final address = InternetAddress.tryParse(host);
    if (address == null) return false;
    if (address.isLoopback || address.isLinkLocal) return true;
    final bytes = address.rawAddress;
    if (bytes.length == 4) {
      return bytes[0] == 10 ||
          (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
          (bytes[0] == 192 && bytes[1] == 168);
    }
    return (bytes[0] & 0xfe) == 0xfc;
  }

  static void _safePath(Uri uri) {
    final decoded = Uri.decodeComponent(uri.path);
    if (decoded.contains('\\') ||
        decoded.contains('\u0000') ||
        decoded.split('/').any((s) => s == '..' || s == '.')) {
      throw const RemoteFormatException(
        'Invalid server path.',
        RemoteErrorCode.invalidPath,
      );
    }
  }

  Map<String, Object?> toJson({bool credentials = false}) => {
    'id': id,
    'name': name,
    'kind': kind,
    'url': url.toString(),
    'username': username,
    'allowLocalHttp': allowLocalHttp,
    if (kind == 'smb') 'requireEncryption': requireEncryption,
    if (kind == 'smb' && smbBackend != null) 'smbBackend': smbBackend!.name,
    if (hostKey != null) 'hostKey': hostKey,
    if (credentials) 'secret': secret,
  };
  factory RemoteConnection.fromJson(Map<String, dynamic> json) =>
      RemoteConnection(
        id: json['id'] as String,
        name: json['name'] as String,
        kind: json['kind'] as String,
        url: json['url'] as String,
        username: json['username'] as String? ?? '',
        secret: json['secret'] as String,
        allowLocalHttp: json['allowLocalHttp'] == true,
        requireEncryption: json['requireEncryption'] != false,
        smbBackend: parseSmbBackend(json['smbBackend']),
        hostKey: json['hostKey'] as String?,
      );
}

class RemoteEntry {
  final String path, name, type, author;
  final int? size;
  final DateTime? modifiedAt;
  const RemoteEntry(
    this.path,
    this.name,
    this.type, {
    this.author = '',
    this.size,
    this.modifiedAt,
  });
  Map<String, Object?> toJson() => {
    'path': path,
    'name': name,
    'type': type,
    'author': author,
    'size': size,
    if (modifiedAt case final modified?)
      'modifiedAt': modified.toIso8601String(),
  };
}

/// Read-only Plex and WebDAV transport. Credentials never enter media URLs.
class RemoteClient {
  final RemoteConnection connection;
  final HttpClient _http;
  SftpReader? _sftp;
  SmbSession? _smb;
  bool _closed = false;
  RemoteClient(this.connection, {HttpClient? httpClient})
    : _http = httpClient ?? HttpClient() {
    _http.autoUncompress = false;
    _http.connectionTimeout = const Duration(seconds: 10);
    _http.idleTimeout = const Duration(seconds: 15);
  }
  Uri uri(String path) {
    final base = connection.url;
    final reference = Uri.parse(path);
    RemoteConnection._safePath(reference);
    final result = base.resolve(path);
    if ((result.hasQuery && {'sftp', 'smb'}.contains(connection.kind)) ||
        result.scheme != base.scheme ||
        result.host != base.host ||
        result.port != base.port ||
        !result.path.startsWith(base.path) ||
        result.userInfo.isNotEmpty ||
        result.hasFragment ||
        result.queryParameters.keys.any(
          (k) =>
              {'x-plex-token', 'token', 'password'}.contains(k.toLowerCase()),
        )) {
      throw const RemoteException(
        'The server returned a URL outside this connection.',
        code: RemoteErrorCode.outsideRoot,
      );
    }
    RemoteConnection._safePath(result);
    return result;
  }

  Future<HttpClientResponse> _request(
    String path, {
    bool listing = false,
    Map<String, String> headers = const {},
    bool allowRangeEnd = false,
  }) async {
    try {
      if (_closed)
        throw const RemoteException(
          'Download paused.',
          code: RemoteErrorCode.paused,
        );
      final request = await _http
          .openUrl(
            listing && connection.kind == 'webdav' ? 'PROPFIND' : 'GET',
            uri(path),
          )
          .timeout(const Duration(seconds: 15));
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      headers.forEach(request.headers.set);
      if (connection.kind == 'plex') {
        request.headers.set('X-Plex-Token', connection.secret);
        request.headers.set('X-Plex-Product', 'CrisperPlayer');
        request.headers.set(
          'X-Plex-Client-Identifier',
          'crisperplayer-${connection.id}',
        );
        request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      } else {
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Basic ${base64Encode(utf8.encode('${connection.username}:${connection.secret}'))}',
        );
        if (listing) {
          request.headers.set('Depth', '1');
          request.headers.contentType = ContentType(
            'application',
            'xml',
            charset: 'utf-8',
          );
          request.write(
            '<?xml version="1.0"?><propfind xmlns="DAV:"><prop><displayname/><resourcetype/><getcontentlength/></prop></propfind>',
          );
        }
      }
      final response = await request.close().timeout(
        const Duration(seconds: 15),
      );
      if ((response.statusCode < 200 || response.statusCode >= 300) &&
          !(allowRangeEnd && response.statusCode == 416)) {
        final status = response.statusCode;
        await response.drain<void>().timeout(const Duration(seconds: 5));
        throw RemoteException(
          switch (status) {
            401 || 403 => 'Access denied. Check the connection credentials.',
            >= 300 && < 400 =>
              'Use the final server URL; redirects are not followed.',
            _ => 'Server request failed (HTTP $status).',
          },
          retryable: status == 429 || status >= 500,
          code: status == 401 || status == 403
              ? RemoteErrorCode.accessDenied
              : status >= 300 && status < 400
              ? RemoteErrorCode.redirects
              : RemoteErrorCode.httpStatus,
          arguments: {'status': status},
        );
      }
      return response;
    } on RemoteException {
      rethrow;
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const RemoteException(
        'Could not reach the server. Check its address and network access.',
        retryable: true,
        code: RemoteErrorCode.unreachable,
      );
    }
  }

  Future<String> _text(String path, {bool listing = false}) async {
    final response = await _request(path, listing: listing);
    final data = BytesBuilder(copy: false);
    await for (final bytes in response.timeout(const Duration(seconds: 20))) {
      data.add(bytes);
      if (data.length > 16 * 1024 * 1024) {
        throw const RemoteException(
          'Server listing is too large.',
          code: RemoteErrorCode.folderTooLarge,
        );
      }
    }
    return utf8.decode(data.takeBytes());
  }

  Future<List<Map<String, dynamic>>> _plexRows(String path, String key) async {
    final rows = <Map<String, dynamic>>[];
    var offset = 0;
    while (true) {
      final target = uri(path);
      final paged = target.replace(
        queryParameters: {
          ...target.queryParameters,
          'X-Plex-Container-Start': '$offset',
          'X-Plex-Container-Size': '200',
        },
      );
      final root =
          (jsonDecode(await _text(paged.toString())) as Map)['MediaContainer']
              as Map;
      final page = (root[key] as List? ?? []).cast<Map>();
      rows.addAll(page.map((r) => r.cast<String, dynamic>()));
      final total = (root['totalSize'] as num?)?.toInt();
      if (total == null || page.isEmpty || rows.length >= total) break;
      offset += page.length;
      if (rows.length >= 10000) {
        throw const RemoteException(
          'Library is too large. Open a smaller library.',
          code: RemoteErrorCode.libraryTooLarge,
        );
      }
    }
    return rows;
  }

  Future<List<RemoteEntry>> browse(String path) async {
    if (_closed)
      throw const RemoteException(
        'Connection closed.',
        code: RemoteErrorCode.closed,
      );
    if (connection.kind == 'smb') {
      return (_smb ??= SmbSession(connection)).browse(path);
    }
    if (connection.kind == 'sftp') {
      return (_sftp ??= SftpReader(connection, uri)).browse(path);
    }
    if (connection.kind == 'plex') {
      if (path.isEmpty) {
        final rows = await _plexRows('library/sections', 'Directory');
        return [
          for (final r in rows)
            if (r['type'] == 'artist')
              RemoteEntry(
                'library/sections/${Uri.encodeComponent('${r['key']}')}/all?type=9',
                '${r['title']}',
                'folder',
              ),
        ];
      }
      final rows = await _plexRows(path, 'Metadata');
      return [
        for (final r in rows)
          if (r['type'] == 'album')
            RemoteEntry(
              'library/metadata/${Uri.encodeComponent('${r['ratingKey']}')}/children',
              '${r['title']}',
              'book',
              author: r['parentTitle'] as String? ?? '',
            ),
      ];
    }
    final target = path.isEmpty ? connection.url.toString() : path;
    final document = XmlDocument.parse(await _text(target, listing: true));
    final entries = <RemoteEntry>[];
    for (final response in document.descendants.whereType<XmlElement>().where(
      (e) => e.name.local == 'response',
    )) {
      final href = response.childElements
          .where((e) => e.name.local == 'href')
          .firstOrNull
          ?.innerText;
      if (href == null) continue;
      final resolved = uri(href);
      if (resolved.path.replaceFirst(RegExp(r'/+$'), '') ==
          uri(target).path.replaceFirst(RegExp(r'/+$'), '')) {
        continue;
      }
      final props = response.childElements
          .where((e) => e.name.local == 'propstat')
          .where(
            (p) => p.childElements.any(
              (e) =>
                  e.name.local == 'status' &&
                  RegExp(r'\s200\s').hasMatch(e.innerText),
            ),
          )
          .expand((p) => p.childElements.where((e) => e.name.local == 'prop'))
          .expand((p) => p.childElements)
          .toList();
      if (props.isEmpty) continue;
      final folder = props.any(
        (e) =>
            e.name.local == 'resourcetype' &&
            e.childElements.any((e) => e.name.local == 'collection'),
      );
      final name = props
          .where((e) => e.name.local == 'displayname')
          .firstOrNull
          ?.innerText;
      entries.add(
        RemoteEntry(
          resolved.toString(),
          name?.isNotEmpty == true
              ? name!
              : Uri.decodeComponent(
                  resolved.path.split('/').where((s) => s.isNotEmpty).last,
                ),
          folder ? 'folder' : 'file',
          size: int.tryParse(
            props
                    .where((e) => e.name.local == 'getcontentlength')
                    .firstOrNull
                    ?.innerText ??
                '',
          ),
        ),
      );
    }
    entries.sort(
      (a, b) => a.type == b.type
          ? a.name.toLowerCase().compareTo(b.name.toLowerCase())
          : a.type == 'folder'
          ? -1
          : 1,
    );
    return entries;
  }

  Future<List<RemoteEntry>> tracks(String path) async {
    if (connection.kind != 'plex') {
      return (await browse(
        path,
      )).where((e) => e.type == 'file' && isAudio(e.name)).toList()..sort(
        (a, b) => compareNatural(a.name.toLowerCase(), b.name.toLowerCase()),
      );
    }
    final rows = await _plexRows(path, 'Metadata');
    rows.sort((a, b) {
      final disc = ((a['parentIndex'] as num?)?.toInt() ?? 1).compareTo(
        (b['parentIndex'] as num?)?.toInt() ?? 1,
      );
      return disc != 0
          ? disc
          : ((a['index'] as num?)?.toInt() ?? 0).compareTo(
              (b['index'] as num?)?.toInt() ?? 0,
            );
    });
    final result = <RemoteEntry>[];
    for (final r in rows) {
      if (r['type'] != 'track') continue;
      final media = (r['Media'] as List? ?? []).whereType<Map>().firstOrNull;
      for (final part in (media?['Part'] as List? ?? []).whereType<Map>()) {
        final key = part['key'];
        if (key is! String) continue;
        final filename = (part['file'] as String? ?? '')
            .split(RegExp(r'[/\\]'))
            .last;
        final container =
            '${part['container'] ?? media?['container'] ?? 'mp3'}';
        result.add(
          RemoteEntry(
            key,
            isAudio(filename) ? filename : '${r['title']}.$container',
            'file',
            size: (part['size'] as num?)?.toInt(),
          ),
        );
      }
    }
    return result;
  }

  static bool isAudio(String name) => {
    'm4b',
    'm4a',
    'mp3',
    'flac',
    'ogg',
    'wav',
    'aac',
    'opus',
    'wma',
    'aiff',
    'aif',
    'mp2',
    'mov',
    'webm',
    '3gp',
    'mkv',
    'mka',
  }.contains(name.split('.').last.toLowerCase());

  /// A bounded native byte stream. Backpressure follows the consumer.
  Stream<List<int>> downloadStream(
    String path, {
    void Function(int, int)? onProgress,
  }) async* {
    if (_closed)
      throw const RemoteException(
        'Connection closed.',
        code: RemoteErrorCode.closed,
      );
    if (connection.kind == 'smb') {
      yield* (_smb ??= SmbSession(
        connection,
      )).stream(path, onProgress: onProgress);
      return;
    }
    if (connection.kind == 'sftp') {
      throw RemoteUnsupportedError(
        'Use SFTP offset download for this source',
        RemoteErrorCode.sftpOffsetRequired,
      );
    }
    final response = await _request(path);
    var received = 0;
    await for (final bytes in response.timeout(const Duration(seconds: 30))) {
      received += bytes.length;
      onProgress?.call(received, response.contentLength);
      yield bytes;
    }
    if (response.contentLength >= 0 && received != response.contentLength) {
      throw const RemoteException(
        'Download was incomplete.',
        code: RemoteErrorCode.incomplete,
        retryable: true,
      );
    }
  }

  Future<void> download(
    String path,
    File output, {
    void Function(int)? onBytes,
    int limit = 64 * 1024 * 1024 * 1024,
  }) async {
    if (_closed)
      throw const RemoteException(
        'Connection closed.',
        code: RemoteErrorCode.closed,
      );
    if (connection.kind == 'smb') {
      return (_smb ??= SmbSession(
        connection,
      )).download(path, output, onBytes: onBytes, limit: limit);
    }
    if (connection.kind == 'sftp') {
      return (_sftp ??= SftpReader(
        connection,
        uri,
      )).download(path, output, onBytes: onBytes, limit: limit);
    }
    final source = uri(path).toString();
    final saved = await DownloadState.read(output);
    var offset = await output.exists() ? await output.length() : 0;
    if (saved == null ||
        saved.source != source ||
        saved.validator.isEmpty ||
        offset > limit) {
      offset = 0;
    }
    var response = await _request(
      path,
      headers: offset > 0
          ? {'Range': 'bytes=$offset-', 'If-Range': saved!.validator}
          : {},
      allowRangeEnd: offset > 0,
    );
    String validator(HttpClientResponse r) {
      final etag = r.headers.value('etag');
      if (etag != null &&
          !etag.startsWith('W/') &&
          etag.startsWith('"') &&
          etag.endsWith('"')) {
        return etag;
      }
      // Without a strong ETag, restarting avoids combining different revisions.
      return '';
    }

    if (response.statusCode == 416) {
      final size = RegExp(
        r'^bytes \*/(\d+)$',
      ).firstMatch(response.headers.value('content-range') ?? '');
      final unchanged =
          size != null &&
          int.parse(size[1]!) == offset &&
          validator(response) == saved!.validator;
      await response.drain<void>().timeout(const Duration(seconds: 5));
      if (unchanged) {
        onBytes?.call(offset);
        return;
      }
      response = await _request(path);
      offset = 0;
    }
    final encoding = response.headers.value('content-encoding');
    if (encoding != null && encoding != 'identity') {
      throw const RemoteException(
        'Server returned encoded audio; an uncompressed transfer is required.',
        code: RemoteErrorCode.encodedAudio,
      );
    }
    int? total;
    if (response.statusCode == 206) {
      final range = RegExp(
        r'^bytes (\d+)-(\d+)/(\d+)$',
      ).firstMatch(response.headers.value('content-range') ?? '');
      if (offset == 0 ||
          range == null ||
          int.parse(range[1]!) != offset ||
          int.parse(range[2]!) < offset ||
          int.parse(range[2]!) + 1 != int.parse(range[3]!) ||
          (validator(response).isNotEmpty &&
              validator(response) != saved!.validator)) {
        await response.drain<void>().timeout(const Duration(seconds: 5));
        throw const RemoteException(
          'Server returned an invalid resume range. Retry the download.',
          code: RemoteErrorCode.invalidRange,
        );
      }
      total = int.parse(range[3]!);
      if (response.contentLength >= 0 &&
          response.contentLength != total - offset) {
        throw const RemoteException(
          'Server returned an inconsistent download length.',
          code: RemoteErrorCode.inconsistentLength,
        );
      }
    } else {
      offset = 0; // Range ignored or file changed: replace, never append.
      total = response.contentLength >= 0 ? response.contentLength : null;
    }
    if (total != null && total > limit) {
      throw const RemoteException(
        'File exceeds the download limit.',
        code: RemoteErrorCode.downloadLimit,
      );
    }
    final sink = output.openWrite(
      mode: offset > 0 ? FileMode.append : FileMode.write,
    );
    var received = offset;
    try {
      // Opening/truncating the file precedes its new validator, so a crash can
      // never pair old bytes with the replacement file's ETag.
      await sink.flush();
      await DownloadState(source, validator(response), total).save(output);
      onBytes?.call(received);
      await for (final bytes in response.timeout(const Duration(seconds: 30))) {
        received += bytes.length;
        if (received > limit) {
          throw const RemoteException(
            'File exceeds the download limit.',
            code: RemoteErrorCode.downloadLimit,
          );
        }
        sink.add(bytes);
        if (received % (1024 * 1024) < bytes.length) await sink.flush();
        onBytes?.call(received);
      }
      await sink.flush();
      if (received == 0 || (total != null && received != total)) {
        throw const RemoteException(
          'Download was incomplete.',
          code: RemoteErrorCode.incomplete,
          retryable: true,
        );
      }
    } finally {
      await sink.close();
    }
  }

  void close() {
    _closed = true;
    _http.close(force: true);
    _sftp?.close();
    _smb?.close();
  }
}
