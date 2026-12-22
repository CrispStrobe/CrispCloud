import 'dart:io';
import 'dart:typed_data';

import 'package:crisp_storage/internxt.dart';
import 'package:path/path.dart' as p;

import '../config/cli_config.dart';
import 'cli_storage_client.dart';

class InternxtDartCliAdapter implements CliStorageClient, CliStreamingUpload {
  InternxtDartCliAdapter.fromConfig(Map<String, dynamic> config)
    : _email = _credential(config, 'email'),
      _password = _credential(config, 'password'),
      _twoFactorCode = config['twoFactorCode'] == null
          ? null
          : _credential(config, 'twoFactorCode');

  static String _credential(Map<String, dynamic> config, String key) {
    final value = config[key];
    if (value is! String || value.isEmpty) {
      throw CliConfigException('Internxt requires a nonempty "$key".');
    }
    return value;
  }

  final String _email;
  final String _password;
  final String? _twoFactorCode;
  final _client = InternxtClient(
    config: ConfigService(storage: InMemoryConfigStorage()),
  );
  final _transfer = const InternxtStreamingTransfer();
  final _moveHttpPool = InternxtMoveHttpPool();
  Future<InternxtTransferSession>? _session;
  bool _disposed = false;

  @override
  String get providerName => 'Internxt';

  void _checkCurrent() {
    if (_disposed) throw StateError('The Internxt connection is closed.');
  }

  Future<InternxtTransferSession> _open() {
    _checkCurrent();
    return _session ??= _login();
  }

  Future<InternxtMoveBatch> captureMoveBatch() async =>
      _transfer.moveBatch(await _open());

  Future<InternxtTransferSession> _login() async {
    final auth = await _client.login(
      _email,
      _password,
      tfaCode: _twoFactorCode,
    );
    _checkCurrent();
    _client.setAuth(auth);
    return InternxtTransferSession(
      driveUrl: _client.driveApiUrl,
      networkUrl: _client.networkUrl,
      token: _client.newToken!,
      mnemonic: _client.mnemonic ?? '',
      bucket: _client.bucketId ?? '',
      rootFolder: _client.rootFolderId!,
      bridgeUser: _client.bridgeUser ?? '',
      userIdForAuth: _client.userIdForAuth ?? _email,
      checkCurrent: _checkCurrent,
      moveHttpPool: _moveHttpPool,
    );
  }

  static String _path(String path) =>
      p.posix.normalize(p.posix.join('/', path));

  static CliFileItem _item(
    Map<String, dynamic> data,
    String path,
    bool folder,
  ) {
    final modified = data['modificationTime'] ?? data['lastModified'];
    return CliFileItem(
      name: p.posix.basename(path),
      path: path,
      isDirectory: folder,
      size: folder ? null : int.tryParse('${data['size']}'),
      modifiedAt: modified is int
          ? DateTime.fromMillisecondsSinceEpoch(
              modified,
              isUtc: true,
            ).toIso8601String()
          : modified?.toString(),
    );
  }

  @override
  Future<List<CliFileItem>> list(String remotePath) async {
    final path = _path(remotePath);
    final listing = await _transfer.list(await _open(), path);
    return [
      for (final group in ['folders', 'files'])
        for (final row in (listing[group] as List).cast<Map<String, dynamic>>())
          _item(
            row,
            p.posix.join(path, row['name'] as String),
            group == 'folders',
          ),
    ];
  }

  @override
  Future<CliFileItem?> stat(String remotePath) async {
    final path = _path(remotePath);
    try {
      final result = await _transfer.resolve(await _open(), path);
      return _item(
        (result['metadata'] as Map).cast<String, dynamic>(),
        path,
        result['type'] == 'folder',
      );
    } on InternxtPathNotFound {
      return null;
    }
  }

  @override
  Future<void> createDirectory(String remotePath) async {
    final session = await _open();
    _checkCurrent();
    await session.moveCache.withMutation(
      () => _client.createFolderPath(_path(remotePath)),
    );
  }

  @override
  Future<void> delete(String remotePath) async {
    final path = _path(remotePath);
    if (path == '/') throw ArgumentError('The root cannot be trashed.');
    final session = await _open();
    final item = await _transfer.resolve(session, path);
    _checkCurrent();
    await session.moveCache.withMutation(
      () => _client.trashItems(item['uuid'] as String, item['type'] as String),
    );
  }

  @override
  Future<void> move(String sourcePath, String targetPath) async {
    final source = _path(sourcePath);
    final target = _path(targetPath);
    if (source == target) return;
    if (source == '/' || target == '/' || p.posix.isWithin(source, target)) {
      throw ArgumentError('Cannot move the root or move an item into itself.');
    }
    final session = await _open();
    final sourceParent = p.posix.dirname(source);
    final targetParent = p.posix.dirname(target);
    final String uuid;
    final bool folder;
    if (sourceParent == targetParent) {
      final directory = await _transfer.list(session, sourceParent);
      final sourceName = p.posix.basename(source);
      final targetName = p.posix.basename(target);
      final entries = [
        for (final (kind, isFolder) in [('folders', true), ('files', false)])
          for (final row in (directory[kind] as List).cast<Map>())
            (row['name'], row['uuid'], isFolder),
      ];
      final matches = entries.where((row) => row.$1 == sourceName).toList();
      if (matches.isEmpty) throw const InternxtPathNotFound();
      if (matches.length != 1) {
        throw StateError('Several Internxt items have the same path: $source');
      }
      if (entries.any((row) => row.$1 == targetName)) {
        throw StateError('The move destination already exists: $target');
      }
      uuid = matches.single.$2 as String;
      folder = matches.single.$3;
    } else {
      final item = await _transfer.resolve(session, source);
      if (await stat(target) != null) {
        throw StateError('The move destination already exists: $target');
      }
      uuid = item['uuid'] as String;
      folder = item['type'] == 'folder';
    }
    var current = source;
    if (sourceParent != targetParent) {
      final parent = await _transfer.resolve(session, targetParent);
      if (parent['type'] != 'folder') {
        throw StateError('The move destination parent is not a folder.');
      }
      final parentId = parent['uuid'] as String;
      _checkCurrent();
      await session.moveCache.withMutation(
        () => folder
            ? _client.moveFolder(uuid, parentId)
            : _client.moveFile(uuid, parentId),
      );
      current = p.posix.join(targetParent, p.posix.basename(source));
    }
    final name = p.posix.basename(target);
    if (p.posix.basename(current) != name) {
      try {
        _checkCurrent();
        await session.moveCache.withMutation(
          () => folder
              ? _client.renameFolder(uuid, name)
              : _client.renameFile(
                  uuid,
                  p.posix.basenameWithoutExtension(name),
                  p.posix.extension(name).replaceFirst('.', ''),
                ),
        );
      } catch (error) {
        if (current == source) rethrow;
        throw StateError(
          'Moved to $current, but rename to $name failed: $error',
        );
      }
    }
  }

  @override
  Future<void> uploadFile(
    File file,
    String fileName,
    String remoteDir, {
    void Function(int, int)? onProgress,
  }) async {
    final session = await _open();
    final length = await file.length();
    await session.moveCache.withMutation(
      () => _transfer.upload(
        session,
        file.openRead(),
        length,
        fileName,
        _path(remoteDir),
        onProgress: onProgress,
      ),
    );
  }

  @override
  Future<void> upload(
    List<int> data,
    String fileName,
    String remoteDir, {
    void Function(int, int)? onProgress,
  }) async {
    final session = await _open();
    await session.moveCache.withMutation(
      () => _transfer.upload(
        session,
        Stream.value(data),
        data.length,
        fileName,
        _path(remoteDir),
        onProgress: onProgress,
      ),
    );
  }

  @override
  Future<void> download(
    String remotePath,
    String localPath, {
    void Function(int, int)? onProgress,
  }) async {
    final session = await _open();
    await saveInternxtDownload(
      _transfer.download(session, _path(remotePath), onProgress: onProgress),
      localPath,
      checkCurrent: _checkCurrent,
    );
  }

  @override
  Future<List<int>> downloadBytes(String remotePath) async {
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in _transfer.download(
      await _open(),
      _path(remotePath),
      maxBytes: 32 * 1024 * 1024,
    )) {
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }

  @override
  Future<String> share(String remotePath, {Duration? expires}) async =>
      throw UnsupportedError(
        'Share links are unavailable for Internxt in the CLI.',
      );

  @override
  Future<void> dispose() async {
    _disposed = true;
    _moveHttpPool.close();
    _client.setAuth({});
  }
}
