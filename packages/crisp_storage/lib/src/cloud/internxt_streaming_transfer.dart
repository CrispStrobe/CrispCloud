import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;
import 'package:internxt_client/auth.dart' as sdk_auth;
import 'package:internxt_client/api.dart' as sdk_api;
import 'package:internxt_client/crypto.dart' as sdk_crypto;
import 'package:internxt_client/drive.dart' as sdk_drive;
import 'package:path/path.dart' as p;

import 'bounded_http_transfer.dart';
import 'bounded_transfer_stream.dart';
import 'internxt_transfer_platform.dart';
import 'internxt_move_batch.dart';
import 'spooled_http_upload.dart';
import 'transfer_spool.dart';
import 'transfer_stream_request.dart';

const _isWeb = bool.fromEnvironment('dart.library.js_interop');

class InternxtPathNotFound implements Exception {
  const InternxtPathNotFound();
}

typedef CreateCloudSpool =
    Future<TransferSpool> Function(
      Stream<List<int>> source, {
      int? expectedLength,
      int? maxBytes,
      Future<void> Function()? checkpoint,
    });
typedef SliceCloudSpool =
    TransferSpool Function(TransferSpool spool, int start, int end);
typedef UploadBrowserSpool =
    Future<http.Response> Function(
      Uri uri,
      TransferSpool spool, {
      required String operation,
      required void Function() checkCurrent,
      String method,
      Map<String, String> headers,
      bool allowHttp,
      void Function(int, int)? onProgress,
    });

/// A metadata connection pool owned by one signed-in adapter generation.
class InternxtMoveHttpPool {
  InternxtMoveHttpPool({http.Client Function()? createClient})
    : _createClient = createClient ?? http.Client.new;

  final http.Client Function() _createClient;
  http.Client? _client;
  bool _closed = false;

  http.Client get client {
    if (_closed) {
      throw StateError('The Internxt metadata connection is closed.');
    }
    return _client ??= _createClient();
  }

  void close() {
    _closed = true;
    _client?.close();
    _client = null;
  }
}

/// Immutable credentials for one operation. Nothing here logs or persists them.
typedef InternxtTransferAuthorization = ({
  String token,
  String bridgeUser,
  String bridgeId,
});

class InternxtTransferSession {
  InternxtTransferSession({
    required this.driveUrl,
    required this.networkUrl,
    required String token,
    required this.mnemonic,
    required this.bucket,
    required this.rootFolder,
    required String bridgeUser,
    required String userIdForAuth,
    required this.checkCurrent,
    InternxtMoveDirectoryCache? moveCache,
    this.moveHttpPool,
    this.refreshAuthorization,
  }) : _authorization = (
         token: token,
         bridgeUser: bridgeUser,
         bridgeId: userIdForAuth,
       ),
       _bridgePassword = sdk_auth.computeBridgePass(userIdForAuth),
       moveCache = moveCache ?? InternxtMoveDirectoryCache();
  final String driveUrl, networkUrl, mnemonic, bucket, rootFolder;
  final void Function() checkCurrent;
  final InternxtMoveDirectoryCache moveCache;
  final InternxtMoveHttpPool? moveHttpPool;
  final Future<InternxtTransferAuthorization> Function(String rejectedToken)?
  refreshAuthorization;
  InternxtTransferAuthorization _authorization;
  String _bridgePassword;

  String get token => _authorization.token;
  String get bridgeUser => _authorization.bridgeUser;
  String get bridgePassword => _bridgePassword;

  Future<bool> renewRejectedAuthorization(String rejectedToken) async {
    final refresh = refreshAuthorization;
    if (refresh == null) return false;
    checkCurrent();
    final renewed = await refresh(rejectedToken);
    checkCurrent();
    _authorization = renewed;
    _bridgePassword = sdk_auth.computeBridgePass(renewed.bridgeId);
    return true;
  }

  Map<String, String> get driveHeaders => {
    'authorization': 'Bearer $token',
    'accept': 'application/json',
    'content-type': 'application/json',
    'internxt-client': 'cli',
  };
  Map<String, String> get networkHeaders => {
    'authorization':
        'Basic ${base64Encode(utf8.encode('$bridgeUser:$bridgePassword'))}',
    'accept': 'application/json',
    'content-type': 'application/json',
    'internxt-client': 'cli',
    'x-api-version': '2',
  };
}

/// Bounds encrypted transfer memory independently of object or multipart size.
/// Implements the Internxt 0.2.3 start/finish/register protocol with no automatic
/// retries of mutations. SDK crypto is reused; its buffered transfer APIs are not.
/// Internxt refuses zero-byte files on every plan ("You can not have empty
/// files"); raised before any request.
class InternxtEmptyFileUnsupported extends StateError {
  InternxtEmptyFileUnsupported()
    : super('Internxt does not support empty files.');
}

class InternxtSessionRenewalFailed extends StateError {
  InternxtSessionRenewalFailed(super.message);
}

/// A drive/network request answered with an unexpected HTTP status.
class InternxtHttpStatusError extends StateError {
  InternxtHttpStatusError(String operation, this.status)
    : super('$operation failed ($status).');
  final int status;

  /// Worth retrying: rate limiting and server-side failures.
  bool get isTransient => status == 408 || status == 429 || status >= 500;
}

/// Listing row with the full file name. The drive stores names without the
/// extension (`plainName` + `type`); the Rust engine and every caller use the
/// complete name, so `name` becomes `<plainName>.<type>` (also for "x.bin"
/// stored as plainName "x.bin" + type "bin", and for the extension "file").
/// `fileType` is preserved.
Map<String, dynamic> internxtListingFile(Map<dynamic, dynamic> file) {
  final row = Map<String, dynamic>.from(file);
  final name = (row['name'] ?? row['plainName'] ?? '').toString();
  final extension = (row['fileType'] ?? '').toString();
  row['name'] = extension.isEmpty ? name : '$name.$extension';
  // The drive UUID can stay the same when new encrypted contents replace it.
  if (row['fileId'] case final String id when id.isNotEmpty) {
    row['internxtFileId'] = id;
  }
  return row;
}

/// Internxt's folder listing lags a moment behind a finished upload. Files
/// this process uploaded stay visible in [InternxtStreamingTransfer.list]
/// until the listing contains them, for at most [ttl].
class InternxtRecentUploads {
  InternxtRecentUploads._();
  static const ttl = Duration(seconds: 30);
  static final _byFolder = <String, List<(Map<String, dynamic>, DateTime)>>{};

  static void add(String folderUuid, Map<String, dynamic> file) {
    final list = _byFolder.putIfAbsent(folderUuid, () => []);
    list.removeWhere((e) => e.$1['uuid'] == file['uuid']);
    list.add((file, DateTime.now()));
  }

  /// [files] plus recent uploads the listing does not show yet.
  static List<dynamic> merge(
    String folderUuid,
    List<dynamic> files, {
    DateTime? now,
  }) {
    final list = _byFolder[folderUuid];
    if (list == null) return files;
    final at = now ?? DateTime.now();
    final listed = {
      for (final f in files)
        if (f is Map) f['uuid'],
    };
    list.removeWhere(
      (e) => at.difference(e.$2) >= ttl || listed.contains(e.$1['uuid']),
    );
    if (list.isEmpty) _byFolder.remove(folderUuid);
    return [...files, for (final e in list) e.$1];
  }

  /// Tests only.
  static void clear() => _byFolder.clear();
}

class InternxtStreamingTransfer {
  const InternxtStreamingTransfer({
    this.multipartMinimum = 100 * 1024 * 1024,
    this.preferredPartSize = 30 * 1024 * 1024,
    this.createSpool = createTransferSpool,
    this.sliceSpool = sliceInternxtSpool,
    this.uploadBrowser = uploadSpooledHttpBody,
  });
  static const chunkSize = 64 * 1024;
  static const maxUploadSize = 20 * 1024 * 1024 * 1024;
  // Adaptive part sizes keep signed-URL metadata bounded as well as file data.
  static const maxParts = 128;
  final int multipartMinimum, preferredPartSize;
  final CreateCloudSpool createSpool;
  final SliceCloudSpool sliceSpool;
  final UploadBrowserSpool uploadBrowser;

  static Uri _endpoint(
    String base,
    List<String> segments, [
    Map<String, String>? query,
  ]) {
    var uri = Uri.parse(base);
    if (!uri.hasScheme) uri = Uri.base.resolveUri(uri);
    if (uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        uri.host.isEmpty ||
        (uri.scheme != 'https' && !(_isWeb && uri.origin == Uri.base.origin))) {
      throw StateError('Internxt requires a secure API address.');
    }
    return uri.replace(
      pathSegments: [
        ...uri.pathSegments.where((s) => s.isNotEmpty),
        ...segments,
      ],
      queryParameters: query,
    );
  }

  static String _id(Object? value, String field) {
    if (value is! String ||
        value.isEmpty ||
        value.length > 256 ||
        value.contains(RegExp(r'[\x00-\x20/\\]'))) {
      throw FormatException('Internxt returned an invalid $field.');
    }
    return value;
  }

  static int _size(Object? value) {
    final size = value is int
        ? value
        : value is String && RegExp(r'^\d+$').hasMatch(value)
        ? int.tryParse(value)
        : null;
    if (size == null || size < 0 || size > 9007199254740991) {
      throw const FormatException('Internxt returned an invalid file length.');
    }
    return size;
  }

  Future<Map<String, dynamic>> _json(
    InternxtTransferSession session,
    Uri uri, {
    String method = 'GET',
    Map<String, dynamic>? body,
    bool network = false,
    Duration? timeout,
    required String operation,
  }) async {
    session.checkCurrent();
    // Requests with a deadline still own their client so timeout can abort
    // the connection without cancelling other work on the session pool.
    final borrowed = timeout == null ? session.moveHttpPool?.client : null;
    final client = borrowed ?? http.Client();
    try {
      Future<http.Response> send() {
        final request = http.Request(method, uri)
          ..followRedirects = false
          ..headers.addAll(
            network ? session.networkHeaders : session.driveHeaders,
          );
        if (body != null) request.body = jsonEncode(body);
        final pending = sendTransferRequest(
          client,
          request,
          operation: operation,
          meterUpload: false,
          meterDownload: false,
        );
        return timeout == null ? pending : pending.timeout(timeout);
      }

      final requestToken = session.token;
      var response = await send();
      // Replay only this JSON request when the gateway explicitly rejected it.
      // Signed object uploads and downloads never enter this path.
      if (response.statusCode == 401 &&
          await session.renewRejectedAuthorization(requestToken)) {
        response = await send();
        if (response.statusCode == 401) {
          throw InternxtSessionRenewalFailed(
            'Internxt rejected the renewed session. Sign in again.',
          );
        }
      }
      session.checkCurrent();
      if (response.statusCode != 200 &&
          !(method == 'POST' && response.statusCode == 201)) {
        throw InternxtHttpStatusError(operation, response.statusCode);
      }
      try {
        return Map<String, dynamic>.from(jsonDecode(response.body) as Map);
      } catch (_) {
        throw StateError('$operation returned invalid metadata.');
      }
    } finally {
      if (borrowed == null) client.close();
    }
  }

  Future<Map<String, int>> quota(InternxtTransferSession session) async {
    const timeout = Duration(seconds: 10);
    final [usage, limit] = await Future.wait([
      _json(
        session,
        _endpoint(session.driveUrl, ['users', 'usage']),
        operation: 'Internxt storage usage',
        timeout: timeout,
      ),
      _json(
        session,
        _endpoint(session.driveUrl, ['users', 'limit']),
        operation: 'Internxt storage limit',
        timeout: timeout,
      ).then<Map<String, dynamic>?>(
        (result) => result,
        onError: (Object _) => null,
      ),
    ]);
    session.checkCurrent();

    int? bytes(Object? value) {
      final count = value is int
          ? value
          : value is String
          ? int.tryParse(value.trim())
          : null;
      return count != null && count >= 0 ? count : null;
    }

    final drive = bytes(usage?['drive']);
    final backup = bytes(usage?['backup']);
    final used =
        bytes(usage?['total']) ??
        bytes(usage?['usage']) ??
        bytes(usage?['used']) ??
        (drive != null && backup != null ? drive + backup : null);
    final total = bytes(limit?['maxSpaceBytes']) ?? bytes(usage?['limit']);
    if (used == null && (total == null || total == 0)) {
      throw const FormatException(
        'Internxt returned no storage usage or limit.',
      );
    }
    return {
      if (used != null) 'used': used,
      if (total != null && total > 0) 'total': total,
    };
  }

  /// SDK path functions accept external caches. Fresh request-local maps avoid
  /// the session class's inaccessible one-hour cache after direct uploads.
  Future<Map<String, dynamic>> resolve(
    InternxtTransferSession session,
    String path,
  ) async {
    session.checkCurrent();
    final client = _MetadataClient(session, session.moveHttpPool?.client);
    try {
      final value = await sdk_drive.resolvePath(
        _endpoint(session.driveUrl, []).toString(),
        session.token,
        session.rootFolder,
        {},
        {},
        path,
        client: client,
      );
      session.checkCurrent();
      return value;
    } catch (error) {
      session.checkCurrent();
      final renewalFailure = client.renewalFailure;
      if (renewalFailure != null) throw renewalFailure;
      if (error.toString().startsWith('Exception: Path not found: ')) {
        throw const InternxtPathNotFound();
      }
      throw StateError('Internxt could not resolve the selected path.');
    } finally {
      client.close();
    }
  }

  Future<Map<String, dynamic>> list(
    InternxtTransferSession session,
    String path,
  ) async {
    final revision = session.moveCache.revision;
    final observed = DateTime.now();
    final folder = await resolve(session, path);
    if (folder['type'] != 'folder') {
      throw StateError('The selected path is not a folder.');
    }
    final uuid = _id(folder['uuid'], 'folder identity');
    session.moveCache.rememberPath(path, uuid, revision, observedAt: observed);
    return listByUuid(
      session,
      uuid,
      includeRecentUploads: true,
      knownPath: (path, revision, observed),
    );
  }

  Future<Map<String, dynamic>> listByUuid(
    InternxtTransferSession session,
    String folderUuid, {
    bool includeRecentUploads = false,
    (String, int, DateTime)? knownPath,
    http.Client? transport,
  }) async {
    final id = _id(folderUuid, 'folder identity');
    final revision = session.moveCache.revision;
    session.checkCurrent();
    final client = _MetadataClient(
      session,
      transport ?? session.moveHttpPool?.client,
    );
    try {
      final driveUrl = _endpoint(session.driveUrl, []).toString();
      final [folders, files] = await Future.wait([
        sdk_drive.listFolders(
          driveUrl,
          session.token,
          {},
          id,
          detailed: true,
          client: client,
        ),
        sdk_drive.listFolderFiles(
          driveUrl,
          session.token,
          {},
          id,
          detailed: true,
          client: client,
        ),
      ]);
      session.checkCurrent();
      if (includeRecentUploads && folders.length + files.length <= 4096) {
        final snapshot = _moveItems({
          'folders': folders,
          'files': files.map(internxtListingFile).toList(),
        });
        session.moveCache.rememberListing(id, snapshot, revision);
        if (knownPath case (final path, final pathRevision, final observed)) {
          session.moveCache.rememberChildFolders(
            path,
            snapshot,
            pathRevision,
            observed,
          );
        }
      }
      return {
        'folders': folders,
        'files': [
          for (final file
              in includeRecentUploads
                  ? InternxtRecentUploads.merge(id, files)
                  : files)
            if (file is Map) internxtListingFile(file),
        ],
      };
    } catch (_) {
      session.checkCurrent();
      final renewalFailure = client.renewalFailure;
      if (renewalFailure != null) throw renewalFailure;
      throw StateError('Internxt could not list the selected folder.');
    } finally {
      client.close();
    }
  }

  Future<void> moveByUuidOnce(
    InternxtTransferSession session,
    String uuid,
    bool folder,
    String targetUuid, {
    http.Client? client,
  }) async {
    session.checkCurrent();
    Future<void> send() => sdk_drive.moveIntoFolderOnce(
      _endpoint(session.driveUrl, []).toString(),
      session.token,
      _id(uuid, 'move source identity'),
      _id(targetUuid, 'move destination identity'),
      folder: folder,
      client: client ?? session.moveHttpPool?.client,
    );
    final token = session.token;
    try {
      await send();
    } on sdk_api.ApiException catch (error) {
      if (error.statusCode != 401 ||
          !await session.renewRejectedAuthorization(token)) {
        rethrow;
      }
      await send();
    }
    session.checkCurrent();
  }

  Future<void> renameByUuid(
    InternxtTransferSession session,
    String uuid,
    String name, {
    required bool folder,
  }) async {
    await _json(
      session,
      _endpoint(session.driveUrl, [
        folder ? 'folders' : 'files',
        _id(uuid, 'rename object identity'),
        'meta',
      ]),
      method: 'PUT',
      operation: 'Internxt rename',
      body: folder
          ? {'plainName': name}
          : {
              'plainName': p.posix.basenameWithoutExtension(name),
              'type': p.posix.extension(name).replaceFirst('.', ''),
            },
    );
  }

  InternxtMoveBatch moveBatch(InternxtTransferSession session) =>
      InternxtMoveBatch(
        rootUuid: session.rootFolder,
        cache: session.moveCache,
        checkCurrent: session.checkCurrent,
        listFolder: (uuid) async => _moveItems(await listByUuid(session, uuid)),
        openTransport: () {
          final pool = session.moveHttpPool;
          final client = pool?.client ?? http.Client();
          return (
            listFolder: (uuid) async =>
                _moveItems(await listByUuid(session, uuid, transport: client)),
            moveOnce: (uuid, target) =>
                moveByUuidOnce(session, uuid, false, target, client: client),
            close: pool == null ? client.close : () {},
          );
        },
        moveOnce: (uuid, target) =>
            moveByUuidOnce(session, uuid, false, target),
      );

  static List<InternxtMoveItem> _moveItems(Map<String, dynamic> listing) => [
    for (final (kind, folder) in [('folders', true), ('files', false)])
      for (final row in (listing[kind] as List).cast<Map>())
        InternxtMoveItem(
          row['name'] as String,
          uuid: row['uuid'] as String?,
          size: int.tryParse('${row['size']}'),
          modified: _moveModifiedTime(
            row['modificationTime'] ?? row['lastModified'],
          ),
          folder: folder,
        ),
  ];

  static DateTime? _moveModifiedTime(Object? value) => value is num
      ? DateTime.fromMillisecondsSinceEpoch(value.toInt())
      : DateTime.tryParse(value?.toString() ?? '');

  Stream<List<int>> download(
    InternxtTransferSession session,
    String path, {
    void Function(int, int)? onProgress,
    int? maxBytes,
  }) async* {
    final resolved = await resolve(session, path);
    if (resolved['type'] != 'file') {
      throw StateError('The selected path is not a file.');
    }
    yield* downloadByUuid(
      session,
      _id(resolved['uuid'], 'file identity'),
      onProgress: onProgress,
      maxBytes: maxBytes,
    );
  }

  /// Read the exact object from an already captured Drive listing.
  Stream<List<int>> downloadByUuid(
    InternxtTransferSession session,
    String fileUuid, {
    void Function(int, int)? onProgress,
    int? maxBytes,
    Duration? idleTimeout,
  }) async* {
    final uuid = _id(fileUuid, 'file identity');
    final meta = await _json(
      session,
      _endpoint(session.driveUrl, ['files', uuid, 'meta']),
      operation: 'Internxt file metadata',
      timeout: idleTimeout,
    );
    final size = _size(meta['size']);
    if (maxBytes != null && size > maxBytes) {
      throw StateError('This Internxt file requires a streaming download.');
    }
    if (meta['uuid'] != null && meta['uuid'] != uuid) {
      throw StateError('Internxt returned a different file identity.');
    }
    final bucket = _id(meta['bucket'], 'bucket identity');
    final fileId = _id(meta['fileId'], 'network file identity');
    yield* _downloadNetworkObject(
      session,
      bucket,
      fileId,
      size,
      idleTimeout: idleTimeout,
      onProgress: onProgress,
    );
  }

  /// Downloads a thumbnail referenced by an authenticated personal listing.
  Stream<List<int>> downloadThumbnail(
    InternxtTransferSession session,
    Map<dynamic, dynamic> thumbnail, {
    required int maxBytes,
  }) async* {
    final bucket = _id(thumbnail['bucket_id'], 'thumbnail bucket');
    if (bucket != session.bucket) {
      throw StateError('The thumbnail belongs to a different bucket.');
    }
    final size = _size(thumbnail['size']);
    if (size <= 0 || size > maxBytes) {
      throw StateError('The Internxt thumbnail exceeds the preview limit.');
    }
    yield* _downloadNetworkObject(
      session,
      bucket,
      _id(thumbnail['bucket_file'], 'thumbnail identity'),
      size,
      idleTimeout: const Duration(seconds: 5),
    );
  }

  Stream<List<int>> _downloadNetworkObject(
    InternxtTransferSession session,
    String bucket,
    String fileId,
    int size, {
    Duration? idleTimeout,
    void Function(int, int)? onProgress,
  }) async* {
    final links = await _json(
      session,
      _endpoint(session.networkUrl, [
        'buckets',
        bucket,
        'files',
        fileId,
        'info',
      ]),
      network: true,
      operation: 'Internxt download link',
      timeout: idleTimeout,
    );
    final index = links['index'];
    final shards = links['shards'];
    if (index is! String ||
        !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(index) ||
        shards is! List ||
        shards.length != 1 ||
        shards.single is! Map) {
      throw const FormatException(
        'Internxt returned an unsupported encrypted download layout.',
      );
    }
    final shard = shards.single as Map;
    if (shard['url'] is! String) {
      throw const FormatException('Internxt returned no download address.');
    }
    final cipher = sdk_crypto.downloadDecryptor(
      session.mnemonic,
      bucket,
      index,
    );
    final digest = _DigestSink();
    final hash = crypto.sha256.startChunkedConversion(digest);
    var received = 0;
    try {
      await for (final bytes in streamHttpDownload(
        Uri.parse(shard['url'] as String),
        operation: 'Internxt encrypted download',
        expectedLength: size,
        idleTimeout: idleTimeout,
        followRedirects: false,
        checkCurrent: session.checkCurrent,
      )) {
        for (var offset = 0; offset < bytes.length; offset += chunkSize) {
          session.checkCurrent();
          final chunk = Uint8List.fromList(
            bytes.sublist(offset, math.min(offset + chunkSize, bytes.length)),
          );
          hash.add(chunk);
          final plain = cipher.process(chunk);
          received += plain.length;
          onProgress?.call(received, size);
          yield plain;
        }
      }
    } finally {
      try {
        hash.close();
      } finally {
        sdk_crypto.closeFileCipher(cipher);
      }
    }
    session.checkCurrent();
    if (received != size) {
      throw StateError('Internxt download ended before its expected length.');
    }
    final expectedHash = shard['hash'];
    if (expectedHash is String &&
        RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(expectedHash) &&
        digest.value.toString() != expectedHash.toLowerCase()) {
      throw StateError('Internxt encrypted content failed its checksum.');
    }
    onProgress?.call(size, size);
  }

  /// Staged desktop copies can stream a known-length single part directly to
  /// the signed PUT. The network finish and Drive registration require a
  /// fully consumed, length-checked stream and its ciphertext checksum.
  Future<void> upload(
    InternxtTransferSession session,
    Stream<List<int>> source,
    int length,
    String name,
    String targetPath, {
    void Function(int, int)? onProgress,
    bool streamSinglePart = false,
  }) async {
    if (length < 0 || length > maxUploadSize) {
      throw ArgumentError.value(length, 'length', 'Expected 0–20 GiB.');
    }
    if (length == 0) throw InternxtEmptyFileUnsupported();
    if (multipartMinimum <= 0 || preferredPartSize <= 0) {
      throw StateError('Invalid multipart settings.');
    }
    if (name.isEmpty ||
        name == '.' ||
        name == '..' ||
        name.contains('/') ||
        name.contains(r'\') ||
        name.contains('\u0000')) {
      throw const FormatException('Enter a file name without path separators.');
    }
    session.checkCurrent();
    final target = await resolve(session, targetPath);
    if (target['type'] != 'folder') {
      throw StateError('The upload destination is not a folder.');
    }
    final folder = _id(target['uuid'], 'folder identity');
    final index =
        sdk_crypto.encryptStream(
              Uint8List(0),
              session.mnemonic,
              session.bucket,
            )['index']
            as String;
    final digest = _DigestSink();
    final hash = crypto.sha256.startChunkedConversion(digest);
    Stream<List<int>> encrypted() async* {
      final cipher = sdk_crypto.downloadDecryptor(
        session.mnemonic,
        session.bucket,
        index,
      );
      try {
        await for (final part in validatedTransferParts(
          source,
          length,
          chunkSize,
        )) {
          session.checkCurrent();
          final bytes = cipher.process(part);
          hash.add(bytes);
          yield bytes;
        }
        session.checkCurrent();
      } finally {
        try {
          hash.close();
        } finally {
          sdk_crypto.closeFileCipher(cipher);
        }
      }
    }

    final multipart = length >= multipartMinimum;
    final direct = streamSinglePart && !_isWeb && !multipart;
    final spool = direct
        ? null
        : await createSpool(
            encrypted(),
            expectedLength: length,
            maxBytes: maxUploadSize,
            checkpoint: () async => session.checkCurrent(),
          );
    try {
      session.checkCurrent();
      final partSize = math.max(
        preferredPartSize,
        (length + maxParts - 1) ~/ maxParts,
      );
      final count = multipart ? (length + partSize - 1) ~/ partSize : 1;
      final started = await _json(
        session,
        _endpoint(
          session.networkUrl,
          ['v2', 'buckets', session.bucket, 'files', 'start'],
          {'multiparts': '$count'},
        ),
        method: 'POST',
        network: true,
        operation: 'Internxt upload initialization',
        body: {
          'uploads': [
            {'index': 0, 'size': length},
          ],
        },
      );
      final uploads = started['uploads'];
      if (uploads is! List || uploads.length != 1 || uploads.single is! Map) {
        throw const FormatException(
          'Internxt returned an invalid upload layout.',
        );
      }
      final upload = uploads.single as Map;
      final shard = <String, dynamic>{
        'uuid': _id(upload['uuid'], 'upload identity'),
      };
      if (multipart) {
        final urls = upload['urls'];
        if (urls is! List ||
            urls.length != count ||
            urls.any((url) => url is! String)) {
          throw const FormatException(
            'Internxt returned an incomplete multipart upload layout.',
          );
        }
        shard['UploadId'] = _id(
          upload['UploadId'] ?? upload['uploadId'],
          'multipart identity',
        );
        final parts = <Map<String, dynamic>>[];
        for (var part = 0; part < count; part++) {
          final start = part * partSize,
              end = math.min((part + 1) * partSize, length);
          final slice = sliceSpool(spool!, start, end);
          final response = await _put(
            session,
            Uri.parse(urls[part] as String),
            slice,
            onProgress: (sent, total) => onProgress?.call(start + sent, length),
          );
          final etag = response.headers['etag']?.replaceAll('"', '');
          if (etag == null ||
              etag.isEmpty ||
              etag.length > 256 ||
              etag.contains(RegExp(r'[\r\n]'))) {
            throw StateError(
              'Internxt multipart response has no usable ETag; browser CORS must expose ETag.',
            );
          }
          parts.add({'PartNumber': part + 1, 'ETag': etag});
        }
        shard['parts'] = parts;
      } else {
        if (upload['url'] is! String) {
          throw const FormatException('Internxt returned no upload address.');
        }
        final url = Uri.parse(upload['url'] as String);
        if (spool == null) {
          await _putNativeStream(
            session,
            url,
            encrypted(),
            length,
            onProgress: onProgress,
          );
        } else {
          await _put(session, url, spool, onProgress: onProgress);
        }
      }
      final checksum = digest.value;
      if (checksum == null) {
        throw StateError('Internxt upload did not consume the source stream.');
      }
      shard['hash'] = checksum.toString();
      final finished = await _json(
        session,
        _endpoint(session.networkUrl, [
          'v2',
          'buckets',
          session.bucket,
          'files',
          'finish',
        ]),
        method: 'POST',
        network: true,
        operation: 'Internxt upload finalization',
        body: {
          'index': index,
          'shards': [shard],
        },
      );
      final fileId = _id(finished['id'], 'network file identity');
      final plainName = p.posix.basenameWithoutExtension(name),
          type = p.posix.extension(name).replaceFirst('.', '');
      final created = await _registerFile(session, folder, {
        'folderUuid': folder,
        'plainName': plainName,
        'type': type,
        'size': length,
        'bucket': session.bucket,
        'fileId': fileId,
        'encryptVersion': 'Aes03',
        'name': '',
        'creationTime': null,
        'modificationTime': null,
      });
      final uuid = _id(created['uuid'], 'created file identity');
      // The drive reads lag its writes: right after registration the new
      // file's metadata can still answer 404 for a moment.
      final confirmed = await _retryingNotFound(
        () => _json(
          session,
          _endpoint(session.driveUrl, ['files', uuid, 'meta']),
          operation: 'Internxt upload verification',
        ),
      );
      if (confirmed['fileId'] != fileId ||
          confirmed['bucket'] != session.bucket ||
          _size(confirmed['size']) != length ||
          confirmed['folderUuid'] != folder ||
          (confirmed['plainName'] ?? confirmed['name']) != plainName ||
          (confirmed['type'] ?? confirmed['fileType'] ?? '') != type) {
        throw StateError(
          'Internxt could not confirm the uploaded file identity, name, destination and length.',
        );
      }
      session.checkCurrent();
      InternxtRecentUploads.add(folder, {
        'type': 'file',
        'name': plainName,
        'fileType': type,
        'uuid': uuid,
        'size': length,
        'bucket': session.bucket,
        'fileId': fileId,
        'folderUuid': folder,
      });
      onProgress?.call(length, length);
    } finally {
      await spool?.dispose();
    }
  }

  /// Delays between attempts when freshly written metadata is not yet
  /// readable. Overridable for tests.
  static List<Duration> readAfterWriteDelays = const [
    Duration(milliseconds: 250),
    Duration(milliseconds: 500),
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 4),
  ];

  /// Waits before re-checking and retrying a failed `POST /files`.
  static List<Duration> registrationRetryDelays = const [
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 4),
  ];

  /// Retry [read] while it answers 404, then give up with the last error.
  static Future<T> _retryingNotFound<T>(Future<T> Function() read) async {
    for (final delay in readAfterWriteDelays) {
      try {
        return await read();
      } on InternxtHttpStatusError catch (error) {
        if (error.status != 404) rethrow;
        await Future<void>.delayed(delay);
      }
    }
    return read();
  }

  /// `POST /files`, retried on transient failures. Before each retry the
  /// destination is checked for the entry, because a request that failed on
  /// the way back may already have created it (as the Python reference
  /// client does); a retry must never register the file twice.
  Future<Map<String, dynamic>> _registerFile(
    InternxtTransferSession session,
    String folder,
    Map<String, dynamic> body,
  ) async {
    Object? lastError;
    for (
      var attempt = 0;
      attempt <= registrationRetryDelays.length;
      attempt++
    ) {
      if (attempt > 0) {
        await Future<void>.delayed(registrationRetryDelays[attempt - 1]);
        final existing = await _findRegistered(session, folder, body);
        if (existing != null) return existing;
      }
      try {
        return await _json(
          session,
          _endpoint(session.driveUrl, ['files']),
          method: 'POST',
          operation: 'Internxt file registration',
          body: body,
        );
      } on InternxtHttpStatusError catch (error) {
        if (!error.isTransient) rethrow;
        lastError = error;
      } on http.ClientException catch (error) {
        lastError = error;
      }
    }
    throw StateError('Internxt file registration failed: $lastError');
  }

  Future<Map<String, dynamic>?> _findRegistered(
    InternxtTransferSession session,
    String folder,
    Map<String, dynamic> body,
  ) async {
    final client = _MetadataClient(session, session.moveHttpPool?.client);
    try {
      final files = await sdk_drive.listFolderFiles(
        _endpoint(session.driveUrl, []).toString(),
        session.token,
        {},
        folder,
        detailed: true,
        client: client,
      );
      for (final file in files) {
        if (file['fileId'] == body['fileId']) {
          return Map<String, dynamic>.from(file);
        }
      }
      return null;
    } catch (_) {
      final renewalFailure = client.renewalFailure;
      if (renewalFailure != null) throw renewalFailure;
      return null;
    } finally {
      client.close();
    }
  }

  Future<http.Response> _put(
    InternxtTransferSession session,
    Uri uri,
    TransferSpool spool, {
    void Function(int, int)? onProgress,
  }) async {
    if (!_isWeb) {
      return _putNativeStream(
        session,
        uri,
        spool.openRead(),
        spool.length,
        onProgress: onProgress,
      );
    }
    _checkUploadUrl(uri);
    session.checkCurrent();
    final response = await uploadBrowser(
      uri,
      spool,
      operation: 'Internxt encrypted upload',
      checkCurrent: session.checkCurrent,
      onProgress: onProgress,
    );
    return _checkUploadResponse(session, response);
  }

  void _checkUploadUrl(Uri uri) {
    if (uri.scheme != 'https' || uri.host.isEmpty || uri.userInfo.isNotEmpty) {
      throw StateError('Internxt returned an insecure upload address.');
    }
  }

  Future<http.Response> _putNativeStream(
    InternxtTransferSession session,
    Uri uri,
    Stream<List<int>> source,
    int length, {
    void Function(int, int)? onProgress,
  }) async {
    _checkUploadUrl(uri);
    session.checkCurrent();
    var sent = 0;
    Stream<List<int>> body() async* {
      await for (final bytes in validatedTransferParts(
        source,
        length,
        chunkSize,
      )) {
        session.checkCurrent();
        sent += bytes.length;
        onProgress?.call(sent, length);
        yield bytes;
      }
      session.checkCurrent();
    }

    final client = http.Client();
    try {
      final response = await sendTransferRequest(
        client,
        TransferStreamRequest('PUT', uri, body(), length)
          ..headers['content-type'] = 'application/octet-stream',
        operation: 'Internxt encrypted upload',
        meterDownload: false,
      );
      if (sent != length) {
        throw StateError('Internxt did not consume the complete upload.');
      }
      return _checkUploadResponse(session, response);
    } finally {
      client.close();
    }
  }

  http.Response _checkUploadResponse(
    InternxtTransferSession session,
    http.Response response,
  ) {
    session.checkCurrent();
    if (response.statusCode != 200 && response.statusCode != 201) {
      throw StateError(
        'Internxt encrypted upload failed (${response.statusCode}).',
      );
    }
    return response;
  }
}

class _DigestSink implements Sink<crypto.Digest> {
  crypto.Digest? value;
  @override
  void add(crypto.Digest data) => value = data;
  @override
  void close() {}
}

/// SDK read-only path helpers retain their parsing/pagination behavior while
/// each response is bounded and every request checks its captured account.
class _MetadataClient extends http.BaseClient {
  _MetadataClient(this.session, [http.Client? transport])
    : _client = transport ?? http.Client(),
      _ownsClient = transport == null;
  final InternxtTransferSession session;
  final http.Client _client;
  final bool _ownsClient;
  InternxtSessionRenewalFailed? renewalFailure;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    session.checkCurrent();
    request.followRedirects = false;
    Future<http.Response> send(http.BaseRequest request) => sendTransferRequest(
      _client,
      request,
      operation: 'Internxt path lookup',
      meterUpload: false,
      meterDownload: false,
    );
    final token = session.token;
    // The SDK may reuse the initially captured token across pages.
    request.headers['authorization'] = 'Bearer $token';
    var response = await send(request);
    if (response.statusCode == 401 && request.method == 'GET') {
      try {
        if (renewalFailure == null &&
            await session.renewRejectedAuthorization(token)) {
          response = await send(
            http.Request('GET', request.url)
              ..followRedirects = false
              ..headers.addAll(request.headers)
              ..headers['authorization'] = 'Bearer ${session.token}',
          );
          if (response.statusCode == 401) {
            renewalFailure = InternxtSessionRenewalFailed(
              'Internxt rejected the renewed session. Sign in again.',
            );
          }
        }
      } on InternxtSessionRenewalFailed catch (error) {
        renewalFailure = error;
      }
    }
    session.checkCurrent();
    if (response.statusCode != 200) {
      // Return the status to the SDK so it treats an HTTP rejection as a
      // response instead of retrying it as a transport failure.
      return http.StreamedResponse(const Stream.empty(), response.statusCode);
    }
    if (request.url.path.contains('/folders/content/')) {
      try {
        final value = jsonDecode(response.body) as Map;
        final kind = request.url.pathSegments.last;
        final items = value['result'] ?? value[kind];
        if (items is! List || items.any((item) => item is! Map)) {
          throw const FormatException('Invalid directory result.');
        }
      } catch (_) {
        // Never let an incomplete/error response become an empty directory.
        return http.StreamedResponse(const Stream.empty(), 422);
      }
    }
    return http.StreamedResponse(
      Stream.value(response.bodyBytes),
      response.statusCode,
      headers: response.headers,
      contentLength: response.bodyBytes.length,
    );
  }

  @override
  void close() {
    if (_ownsClient) _client.close();
  }
}
