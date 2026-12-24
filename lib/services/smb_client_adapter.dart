import 'dart:io';
import 'dart:typed_data';

import 'package:crisp_storage/crisp_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'cloud_storage_interface.dart';
import 'bounded_transfer_stream.dart';
import 'log_service.dart';
import 'remote_directory_listings.dart';
import 'smb_config_service.dart';
import 'smb_operation_failure.dart';

/// File-manager operations over the same SMB transport as CrisperPlayer.
class SmbClientAdapter extends CloudStorageClient
    with CloudTransferOperations
    implements CloudExactSourceReader, ProgressiveCloudDirectoryReader {
  static final _log = Log('SMB');
  @override
  StorageTransferCapabilities get transferCapabilities =>
      const StorageTransferCapabilities(
        boundedUpload: !kIsWeb,
        boundedDownload: !kIsWeb,
      );
  final SmbConfigService config;
  SmbSession? _session;
  SmbSession? _bulkSession;
  String? _username, _server;
  bool requireEncryption = true;
  SmbBackend smbBackend = SmbBackend.rust;
  SmbBackend? get effectiveBackend => _session?.effectiveBackend;
  SmbClientAdapter({required this.config});
  @override
  String get providerName => 'SMB';
  @override
  String get rootPath => '/';
  @override
  bool get isAuthenticated => _session != null;
  @override
  String? get userId => _username;
  @override
  String? get bucketId => _server;
  @override
  bool get supportsStreaming => !kIsWeb;
  @override
  bool get supportsTrash => false;
  @override
  Future<bool> is2faNeeded(String email) async => false;

  Future<SmbSession> _connect(Map<String, String> credentials) async {
    if (kIsWeb) {
      throw SmbUnsupportedFailure(
        SmbOperationCode.unsupported,
        'SMB requires the installed app.',
      );
    }
    final connection = RemoteConnection(
      id: 'crispcloud-smb',
      name: 'SMB',
      kind: 'smb',
      url: credentials['url']!,
      username: credentials['username']!,
      secret: credentials['password']!,
      requireEncryption: credentials['requireEncryption'] != 'false',
      smbBackend: parseSmbBackend(credentials['smbBackend']),
    );
    final session = SmbSession(connection);
    try {
      await session.browsePages('').take(1).drain<void>();
    } catch (_) {
      session.close();
      rethrow;
    }
    _username = connection.username;
    _server = connection.url.toString();
    requireEncryption = connection.requireEncryption;
    smbBackend = session.backend;
    return session;
  }

  Future<SmbSession> _ensure() async {
    if (_session != null) return _session!;
    final credentials = await config.readCredentials();
    if (credentials == null) {
      throw SmbStateFailure(
        SmbOperationCode.notConnected,
        'Connect to an SMB share first.',
      );
    }
    return _session = await _connect(credentials);
  }

  SmbSession _bulkFor(SmbSession browsingSession) {
    _checkCurrent(browsingSession);
    return _bulkSession ??= SmbSession(
      browsingSession.connection,
      backend: browsingSession.backend,
    );
  }

  void _checkCurrent(SmbSession browsingSession) {
    if (!identical(browsingSession, _session)) {
      throw StateError('The original SMB connection is no longer available.');
    }
  }

  void _closeSessions() {
    _invalidateListings();
    _bulkSession?.close();
    _bulkSession = null;
    _session?.close();
    _session = null;
  }

  void _invalidateListings() =>
      RemoteDirectoryListings.forClient(this).invalidate();

  @override
  Future<void> login(
    String email,
    String password, {
    String? twoFactorCode,
  }) async {
    final split = email.lastIndexOf('@smb://');
    if (split < 1) {
      throw const SmbFormatFailure(
        SmbOperationCode.invalidLogin,
        'Use username@smb://host/share/.',
      );
    }
    final credentials = {
      'username': email.substring(0, split),
      'url': email.substring(split + 1),
      'password': password,
      'requireEncryption': '$requireEncryption',
      'smbBackend': parseSmbBackend(smbBackend.name)!.name,
    };
    final session = await _connect(credentials);
    try {
      await config.saveCredentials(credentials);
    } catch (_) {
      session.close();
      rethrow;
    }
    _closeSessions();
    _session = session;
  }

  @override
  Future<void> logout() async {
    _closeSessions();
    _username = _server = null;
    await config.clearCredentials();
  }

  Future<bool> restoreCredentials() async {
    if (await config.readCredentials() == null) return false;
    await _ensure();
    return true;
  }

  String _url(SmbSession session, String path) => session.urlForPath(path);
  Map<String, dynamic> _map(RemoteEntry e, String path) => {
    'uuid': path,
    'path': path,
    'name': e.name,
    'type': e.type,
    'size': e.size,
    if (e.modifiedAt case final modified?)
      'modificationTime': modified.millisecondsSinceEpoch,
  };
  @override
  Future<Map<String, dynamic>?> resolvePath(String path) async {
    final session = await _ensure();
    final entry = await session.stat(_url(session, path));
    return entry == null ? null : _map(entry, path);
  }

  @override
  Future<Map<String, dynamic>?> statExactSource(String path) async {
    final session = await _ensure();
    if (path == '/' ||
        !p.posix.isAbsolute(path) ||
        p.posix.normalize(path) != path) {
      throw ArgumentError(
        'The SMB source path must be absolute and normalized.',
      );
    }
    final parts = p.posix.split(path).skip(1).toList();
    var current = '/';
    for (final part in parts.take(parts.length - 1)) {
      current = p.posix.join(current, part);
      final parent = await session.stat(_url(session, current));
      if (parent == null) return null;
      if (parent.type != 'folder') {
        throw StateError('SMB parent is not a regular directory: $current');
      }
    }
    final entry = await session.stat(_url(session, path));
    if (!identical(session, _session)) {
      throw StateError('The original SMB connection is no longer available.');
    }
    if (entry == null) return null;
    if (entry.type != 'file') {
      throw StateError('SMB source is not a regular file: $path');
    }
    return _map(entry, path);
  }

  @override
  Future<Map<String, int>?> getQuota() async {
    final session = await _ensure();
    final bytes = await session.freeSpace();
    _checkCurrent(session);
    return bytes >= 0 ? {'free': bytes} : null;
  }

  @override
  Future<Map<String, dynamic>> listPath(String path) async {
    final session = await _ensure();
    final entries = await session.browse(_url(session, path));
    _checkCurrent(session);
    return _directoryPage(path, entries);
  }

  Map<String, dynamic> _directoryPage(String path, List<RemoteEntry> entries) =>
      {
        'folders': [
          for (final e in entries)
            if (e.type == 'folder') _map(e, p.posix.join(path, e.name)),
        ],
        'files': [
          for (final e in entries)
            if (e.type == 'file') _map(e, p.posix.join(path, e.name)),
        ],
      };

  @override
  Stream<Map<String, dynamic>> listPathPages(String path) async* {
    final clock = Stopwatch()..start();
    final session = await _ensure();
    final timing = <SmbListingPhase, Duration>{};
    var pages = 0, rows = 0;
    Duration? first;
    Duration? firstPageResponse;
    await for (final page in session.browsePages(
      _url(session, path),
      onTiming: (event) {
        if (event.phase == SmbListingPhase.page && (event.rows ?? 0) > 0) {
          firstPageResponse ??= event.elapsed;
        }
        timing.update(
          event.phase,
          (previous) => previous + event.elapsed,
          ifAbsent: () => event.elapsed,
        );
      },
    )) {
      _checkCurrent(session);
      pages++;
      rows += page.length;
      first ??= clock.elapsed;
      yield _directoryPage(path, page);
    }
    _checkCurrent(session);
    final phases = timing.entries
        .where((entry) => entry.key != SmbListingPhase.complete)
        .map((entry) => '${entry.key.name} ${entry.value.inMilliseconds}ms')
        .join(', ');
    _log.debug(
      'Directory listing: $rows rows in $pages pages, '
      'first response ${firstPageResponse?.inMilliseconds ?? 0}ms, '
      'first delivery ${first?.inMilliseconds ?? 0}ms, '
      'total ${clock.elapsedMilliseconds}ms '
      '($phases)',
    );
  }

  String _child(String parent, String name) {
    if (name.isEmpty ||
        name == '.' ||
        name == '..' ||
        name.contains('/') ||
        name.contains(r'\') ||
        name.contains('\u0000')) {
      throw const SmbFormatFailure(
        SmbOperationCode.invalidName,
        'Enter a file name without path separators.',
      );
    }
    return p.posix.join(parent, name);
  }

  @override
  Stream<List<int>> downloadStream(
    String remotePath, {
    Function(int, int)? onProgress,
  }) async* {
    final browsingSession = await _ensure();
    final session = _bulkFor(browsingSession);
    await for (final chunk in session.stream(
      _url(session, remotePath),
      onProgress: onProgress,
    )) {
      _checkCurrent(browsingSession);
      yield chunk;
    }
  }

  @override
  Future<Uint8List> downloadFileBytes(
    String remotePath, {
    Function(int, int)? onProgress,
  }) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in downloadStream(
      remotePath,
      onProgress: onProgress,
    )) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  @override
  Future<void> downloadFileByPath(
    String remotePath,
    String localPath, {
    Function(int, int)? onProgress,
  }) async {
    final browsingSession = await _ensure();
    final session = _bulkFor(browsingSession);
    final source = _url(session, remotePath);
    final total = (await session.stat(source))?.size ?? 0;
    await session.download(
      source,
      File(localPath),
      limit: 64 * 1024 * 1024 * 1024,
      onBytes: (received) {
        _checkCurrent(browsingSession);
        onProgress?.call(received, total);
      },
    );
    _checkCurrent(browsingSession);
    // Resume hints belong to incomplete transfers, not the user's downloads.
    for (final suffix in ['.resume', '.resume.tmp']) {
      final sidecar = File('$localPath$suffix');
      if (await sidecar.exists()) await sidecar.delete();
    }
  }

  @override
  Future<void> uploadFile(
    List<int> fileData,
    String fileName,
    String targetPath, {
    Function(int, int)? onProgress,
  }) async {
    final browsingSession = await _ensure();
    final session = _bulkFor(browsingSession);
    try {
      await session.write(
        _url(session, _child(targetPath, fileName)),
        Uint8List.fromList(fileData),
      );
    } finally {
      _invalidateListings();
    }
    _checkCurrent(browsingSession);
    onProgress?.call(fileData.length, fileData.length);
  }

  @override
  Future<void> uploadStream(
    Stream<List<int>> dataStream,
    int length,
    String fileName,
    String targetPath, {
    Function(int, int)? onProgress,
  }) async {
    final browsingSession = await _ensure();
    final session = _bulkFor(browsingSession);
    var received = 0;
    final data = validatedTransferParts(dataStream, length, 64 * 1024).map((
      chunk,
    ) {
      _checkCurrent(browsingSession);
      received += chunk.length;
      onProgress?.call(received, length);
      return chunk;
    });
    try {
      await session.upload(_url(session, _child(targetPath, fileName)), data);
    } finally {
      _invalidateListings();
    }
    _checkCurrent(browsingSession);
  }

  @override
  Future<void> createFolderPath(String path) async {
    final session = await _ensure();
    // Creating nested folders matches the other file-manager providers.
    var current = '';
    session.urlForPath(path); // Validate before creating anything.
    for (final part in path.split('/').where((e) => e.isNotEmpty)) {
      current = '$current/$part';
      final url = _url(session, current);
      final entry = await session.stat(url);
      if (entry == null) {
        try {
          await session.mkdir(url);
        } finally {
          _invalidateListings();
        }
      } else if (entry.type != 'folder') {
        throw SmbStateFailure(
          SmbOperationCode.folderOccupied,
          'A file occupies the folder path.',
        );
      }
    }
  }

  @override
  Future<void> deletePath(String path) async {
    if (path.replaceAll('/', '').isEmpty) {
      throw const SmbFormatFailure(
        SmbOperationCode.deleteRoot,
        'Cannot delete the share root.',
      );
    }
    final session = await _ensure();
    final url = _url(session, path);
    final entry = await session.stat(url);
    if (entry == null) {
      throw SmbStateFailure(
        SmbOperationCode.notFound,
        'File or folder was not found.',
      );
    }
    if (entry.type == 'folder') {
      final listing = await listPath(path);
      for (final child in [
        ...listing['files'] as List,
        ...listing['folders'] as List,
      ]) {
        await deletePath(child['path'] as String);
      }
    }
    try {
      await session.delete(url, directory: entry.type == 'folder');
    } finally {
      _invalidateListings();
    }
  }

  @override
  Future<void> movePath(String sourcePath, String targetPath) async {
    final session = await _ensure();
    if (sourcePath.replaceAll('/', '').isEmpty ||
        targetPath.replaceAll('/', '').isEmpty) {
      throw const SmbFormatFailure(
        SmbOperationCode.moveRoot,
        'Cannot move the share root.',
      );
    }
    try {
      await session.rename(
        _url(session, sourcePath),
        _url(session, targetPath),
      );
    } finally {
      _invalidateListings();
    }
  }

  @override
  Future<void> renamePath(String path, String newName) async =>
      movePath(path, _child(p.posix.dirname(path), newName));
}
