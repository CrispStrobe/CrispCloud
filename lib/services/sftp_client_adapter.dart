import '../models/storage_reference.dart';

import 'package:crisp_storage/crisp_storage.dart'
    show SshKnownHosts, HostKeyPrompt, openVerifiedSsh, SftpHostKeyException;

// lib/services/sftp_client_adapter.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:path/path.dart' as p;
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:flutter/foundation.dart'; // for kIsWeb

import 'cloud_storage_interface.dart';
import 'connection_failure.dart';
import 'log_service.dart';
import 'secure_storage_service.dart';
import 'sftp_config_service.dart';
import 'sftp_operation_failure.dart';
import 'web_ssh_socket.dart';

// Preserve the existing public adapter import for downstream callers.
export 'web_ssh_socket.dart' show WebSSHSocket;

class SFTPClientAdapter extends CloudStorageClient
    with CloudTransferOperations
    implements StorageNamespaceIdentity, CloudExactSourceReader {
  @override
  String get storageNamespace => '${_host ?? ''}:$_port';

  @override
  StorageTransferCapabilities get transferCapabilities =>
      const StorageTransferCapabilities(
        caseSensitivity: StorageCaseSensitivity.unknown,
        // dartssh2 prefers the replacing OpenSSH POSIX rename extension.
        noReplaceMove: false,
        readRanges: true,
        setModifiedTime: true,
        setAccessedTime: true,
        permissions: true,
        ownership: true,
        deleteEmptyDirectory: true,
        boundedUpload: true,
        boundedDownload: true,
      );

  @override
  Future<void> deleteDirectoryIfEmpty(String path) async {
    await _ensureConnection();
    await _sftp!.rmdir(path);
  }

  @override
  Future<TransferMetadata> readTransferMetadata(String path) async {
    await _ensureConnection();
    final attributes = await _sftp!.stat(path, followLink: false);
    return TransferMetadata(
      mode: attributes.mode?.value,
      owner: attributes.userID?.toString(),
      group: attributes.groupID?.toString(),
      modified: attributes.modifyTime == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(
              attributes.modifyTime! * 1000,
              isUtc: true,
            ),
      accessed: attributes.accessTime == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(
              attributes.accessTime! * 1000,
              isUtc: true,
            ),
    );
  }

  @override
  Future<void> setTransferMetadata(
    String path,
    TransferMetadata metadata,
  ) async {
    await _ensureConnection();
    final existing = await _sftp!.stat(path, followLink: false);
    if (existing.isSymbolicLink) {
      throw UnsupportedError('Metadata on links is not changed.');
    }
    // SFTP v3 writes UID/GID and access/modification times as pairs.
    final times = metadata.modified != null || metadata.accessed != null;
    final owners = metadata.owner != null || metadata.group != null;
    await _sftp!.setStat(
      path,
      SftpFileAttrs(
        mode: metadata.mode == null ? null : SftpFileMode.value(metadata.mode!),
        userID: owners
            ? (metadata.owner == null
                  ? existing.userID
                  : int.parse(metadata.owner!))
            : null,
        groupID: owners
            ? (metadata.group == null
                  ? existing.groupID
                  : int.parse(metadata.group!))
            : null,
        modifyTime: times
            ? (metadata.modified?.millisecondsSinceEpoch == null
                  ? existing.modifyTime
                  : metadata.modified!.millisecondsSinceEpoch ~/ 1000)
            : null,
        accessTime: times
            ? (metadata.accessed?.millisecondsSinceEpoch == null
                  ? existing.accessTime
                  : metadata.accessed!.millisecondsSinceEpoch ~/ 1000)
            : null,
      ),
    );
  }

  @override
  Stream<List<int>> readTransferRange(
    String path,
    int offset, {
    int? length,
    String? expectedVersion,
  }) async* {
    if (offset < 0 || (length != null && length < 0)) {
      throw ArgumentError('The byte range cannot be negative.');
    }
    if (expectedVersion != null) {
      throw UnsupportedError('SFTP has no server-enforced version token.');
    }
    await _ensureConnection();
    final file = await _sftp!.open(path, mode: SftpFileOpenMode.read);
    try {
      yield* file.read(offset: offset, length: length);
    } finally {
      await file.close();
    }
  }

  static const _log = Log('SFTPClient');

  /// Preserve configured bridge URLs and bracket raw IPv6 hosts correctly.
  static Uri webSocketEndpoint(String host, int port) =>
      host.startsWith('ws://') || host.startsWith('wss://')
      ? Uri.parse(host)
      : Uri(scheme: 'wss', host: host, port: port);

  /// Build the adapter's login identity without treating IPv6 colons as a
  /// port separator. WebSocket bridge paths remain part of the endpoint.
  static String identityFromFields({
    required String username,
    required String host,
    required int port,
    bool web = false,
  }) {
    final cleanUser = username.trim();
    final cleanHost = host.trim();
    if (cleanUser.isEmpty || cleanHost.isEmpty || port < 1 || port > 65535) {
      throw SftpOperationFormatException(
        SftpOperationCode.invalidAddress,
        'Invalid SFTP server address',
      );
    }
    try {
      final isBridge =
          web &&
          (cleanHost.startsWith('ws://') || cleanHost.startsWith('wss://'));
      if (isBridge) {
        final uri = Uri.parse(cleanHost);
        if (uri.host.isEmpty ||
            uri.userInfo.isNotEmpty ||
            uri.hasQuery ||
            uri.hasFragment) {
          throw const FormatException();
        }
        return '$cleanUser@${uri.replace(port: port)}';
      }
      if (RegExp(r'[\s/?#@]').hasMatch(cleanHost)) {
        throw const FormatException();
      }
      final uri = Uri(scheme: 'ssh', host: cleanHost, port: port);
      if (uri.host.isEmpty) throw const FormatException();
      return '$cleanUser@${uri.authority}';
    } on FormatException {
      throw SftpOperationFormatException(
        SftpOperationCode.invalidAddress,
        'Invalid SFTP server address',
      );
    }
  }

  final SFTPConfigService _config;

  // FIX: Expose config for AppState to read credentials
  SFTPConfigService get config => _config;

  // SSH State
  SSHClient? _sshClient;
  SftpClient? _sftp;
  HostKeyPrompt? confirmHostKey;
  String? _username;
  String? _host;
  int _port = 22;

  SFTPClientAdapter({required dynamic config})
    : _config = (config is SFTPConfigService)
          ? config
          : SFTPConfigService(
              configPath: '',
              secureStorage: InMemorySecureStorage(),
            );

  @override
  String get providerName => 'SFTP';

  @override
  String get rootPath => '/';

  @override
  bool get isAuthenticated =>
      _sftp != null && _sshClient != null && !_sshClient!.isClosed;

  @override
  String? get userId => _username;

  @override
  String? get bucketId => _host;

  // --- Connection Management ---

  Future<void> _ensureConnection({Map<String, String>? credentials}) async {
    if (credentials == null &&
        _sshClient != null &&
        !_sshClient!.isClosed &&
        _sftp != null) {
      return;
    }
    if (credentials != null) await _closeConnection();
    final creds = credentials ?? await _config.readCredentials();
    if (creds == null)
      throw SftpOperationException(
        SftpOperationCode.notLoggedIn,
        'Not logged in',
      );

    _username = creds['username'];
    _host = creds['host'];
    final password = creds['password'];
    final privateKey = creds['privateKey'];
    _port = int.tryParse(creds['port'] ?? '22') ?? 22;

    if (_host == null ||
        _username == null ||
        (password == null && privateKey == null)) {
      throw SftpOperationException(
        SftpOperationCode.incompleteCredentials,
        'Incomplete credentials',
      );
    }

    List<SSHKeyPair>? identities;
    if (privateKey != null) {
      try {
        identities = SSHKeyPair.fromPem(privateKey, creds['keyPassphrase']);
        if (identities.isEmpty) throw const FormatException();
      } catch (_) {
        throw SftpOperationFormatException(
          SftpOperationCode.invalidPrivateKey,
          'Invalid SSH private key or passphrase',
        );
      }
    }

    try {
      if (kIsWeb) {
        _log.info('Web environment: connecting via WebSocket to $_host...');

        // 1. Determine WebSocket URI
        final uri = webSocketEndpoint(_host!, _port);

        // 2. Connect WebSocket
        final wsChannel = WebSocketChannel.connect(uri);
        await wsChannel.ready;

        // 3. Wrap in SSHSocket implementation (Fixes the type error)
        final sshSocket = WebSSHSocket(wsChannel);

        _sshClient = await openVerifiedSsh(
          sshSocket,
          username: _username!,
          password: password,
          identities: identities,
          verify: (_, fingerprint) => _config.knownHosts.verify(
            SshKnownHosts.endpoint(_host!, _port),
            utf8.decode(fingerprint),
            prompt: confirmHostKey,
          ),
        );
      } else {
        // Native TCP Connection
        final socket = await SSHSocket.connect(
          _host!,
          _port,
          timeout: const Duration(seconds: 15),
        );

        _sshClient = await openVerifiedSsh(
          socket,
          username: _username!,
          password: password,
          identities: identities,
          verify: (_, fingerprint) => _config.knownHosts.verify(
            SshKnownHosts.endpoint(_host!, _port),
            utf8.decode(fingerprint),
            prompt: confirmHostKey,
          ),
        );
      }

      await _sshClient!.authenticated;
      _sftp = await _sshClient!.sftp();
    } catch (e) {
      await _closeConnection();
      _sshClient = null;
      _sftp = null;
      _log.error('Connection error', e);
      if (e is SftpHostKeyException) rethrow;
      throw const SftpConnectionFailure();
    }
  }

  // --- Interface Implementation ---

  @override
  Future<void> login(
    String email,
    String password, {
    String? twoFactorCode,
  }) async {
    final credentials = _identityCredentials(email)..['password'] = password;
    await _loginWithCredentials(credentials);
  }

  /// Authenticate using a user-selected PEM key. The key and optional
  /// passphrase are saved through the configured secure storage after login.
  Future<void> loginWithPrivateKey(
    String identity,
    String privateKey,
    String? passphrase,
  ) async {
    if (privateKey.isEmpty || utf8.encode(privateKey).length > 1024 * 1024) {
      throw SftpOperationFormatException(
        SftpOperationCode.invalidPrivateKey,
        'Invalid SSH private key or passphrase',
      );
    }
    final credentials = _identityCredentials(identity)
      ..['privateKey'] = privateKey
      ..['keyPassphrase'] = passphrase ?? '';
    await _loginWithCredentials(credentials);
  }

  Map<String, String> _identityCredentials(String email) {
    String user = email;
    String host = '';
    String port = '22';

    if (email.contains('@')) {
      final at = email.lastIndexOf('@');
      user = email.substring(0, at);
      final hostPart = email.substring(at + 1);

      final bridge =
          kIsWeb &&
          (hostPart.startsWith('ws://') || hostPart.startsWith('wss://'));
      final endpoint = Uri.parse(bridge ? hostPart : 'ssh://$hostPart');
      host = bridge ? hostPart : endpoint.host;
      port =
          '${endpoint.hasPort ? endpoint.port : (bridge ? (endpoint.scheme == 'wss' ? 443 : 80) : 22)}';
      if (user.isEmpty ||
          endpoint.host.isEmpty ||
          endpoint.userInfo.isNotEmpty ||
          endpoint.hasQuery ||
          endpoint.hasFragment ||
          (!bridge && endpoint.path.isNotEmpty) ||
          int.parse(port) < 1 ||
          int.parse(port) > 65535) {
        throw SftpOperationFormatException(
          SftpOperationCode.invalidAddress,
          'Invalid SFTP server address',
        );
      }
    } else {
      throw SftpOperationException(
        SftpOperationCode.invalidIdentity,
        'Format must be user@host (e.g. u12345@u123.your-storagebox.de)',
      );
    }

    return {'username': user, 'host': host, 'port': port};
  }

  Future<void> _loginWithCredentials(Map<String, String> credentials) async {
    try {
      await _ensureConnection(credentials: credentials);
      await _config.saveCredentials(credentials);
    } catch (_) {
      await _closeConnection();
      rethrow;
    }
  }

  @override
  Future<bool> is2faNeeded(String email) async => false;

  Future<void> _closeConnection() async {
    final sftp = _sftp;
    final ssh = _sshClient;
    _sftp = null;
    _sshClient = null;
    try {
      await sftp?.close();
    } catch (_) {
      /* May already be disconnected. */
    }
    try {
      await ssh?.close();
    } catch (_) {
      /* Transport can already be closed. */
    }
  }

  @override
  Future<void> logout() async {
    await _closeConnection();
    _sshClient = null;
    _sftp = null;
    await _config.clearCredentials();
  }

  @override
  Future<Map<String, dynamic>?> resolvePath(String path) async {
    await _ensureConnection();
    try {
      final stat = await _sftp!.stat(path, followLink: false);
      return await _browsableEntry(path, p.posix.basename(path), stat);
    } catch (e) {
      return null;
    }
  }

  @override
  Future<Map<String, dynamic>?> statExactSource(String path) async {
    await _ensureConnection();
    final sftp = _sftp!;
    if (path == '/' ||
        !p.posix.isAbsolute(path) ||
        p.posix.normalize(path) != path) {
      throw ArgumentError(
        'The SFTP source path must be absolute and normalized.',
      );
    }
    final parts = p.posix.split(path).skip(1).toList();
    var current = '/';
    try {
      for (final part in parts.take(parts.length - 1)) {
        current = p.posix.join(current, part);
        final parent = await sftp.stat(current, followLink: false);
        if (!parent.isDirectory) {
          throw StateError('SFTP parent is not a regular directory: $current');
        }
      }
      final item = await sftp.stat(path, followLink: false);
      if (!item.isFile) {
        throw StateError('SFTP source is not a regular file: $path');
      }
      return _directoryEntry(path, parts.last, item);
    } on SftpStatusError catch (error) {
      if (error.code == SftpStatusCode.noSuchFile) return null;
      rethrow;
    }
  }

  Map<String, dynamic> _directoryEntry(
    String path,
    String name,
    SftpFileAttrs item,
  ) => {
    'uuid': path,
    'name': name,
    'size': item.size,
    'modificationTime': DateTime.fromMillisecondsSinceEpoch(
      (item.modifyTime ?? 0) * 1000,
    ).toIso8601String(),
    'type': item.isDirectory ? 'folder' : 'file',
    'path': path,
    if (item.isSymbolicLink) 'isSymlink': true,
  };

  Future<Map<String, dynamic>> _browsableEntry(
    String path,
    String name,
    SftpFileAttrs item,
  ) async {
    var attributes = item;
    String? target;
    if (item.isSymbolicLink) {
      // Let the server resolve relative, absolute and chained links. Keep the
      // alias path and link identity even when displaying target attributes.
      try {
        attributes = await _sftp!.stat(path);
      } on SftpStatusError catch (error) {
        if (error.code == SftpStatusCode.noConnection ||
            error.code == SftpStatusCode.connectionLost) {
          rethrow;
        }
        // A dangling, inaccessible or looping link must not hide its siblings.
      }
      try {
        target = await _sftp!.readlink(path);
      } on SftpStatusError catch (error) {
        if (error.code == SftpStatusCode.noConnection ||
            error.code == SftpStatusCode.connectionLost) {
          rethrow;
        }
        // READLINK is optional metadata; some servers do not support it.
      }
    }
    return {
      ..._directoryEntry(path, name, attributes),
      'updatedAt': attributes.modifyTime == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(attributes.modifyTime! * 1000)
                .toIso8601String(),
      if (item.isSymbolicLink) 'isSymlink': true,
      if (target != null) 'symlinkTarget': target,
    };
  }

  @override
  Future<Map<String, dynamic>> listPath(String path) async {
    await _ensureConnection();

    final folders = <Map<String, dynamic>>[];
    final files = <Map<String, dynamic>>[];

    try {
      final items = await _sftp!.listdir(path);

      for (final item in items) {
        if (item.filename == '.' || item.filename == '..') continue;

        final fullPath = p.posix.join(path, item.filename);
        final map = await _browsableEntry(fullPath, item.filename, item.attr);

        if (map['type'] == 'folder') {
          folders.add(map);
        } else {
          files.add(map);
        }
      }
    } catch (e) {
      _log.error('List error', e);
      throw SftpOperationException(
        SftpOperationCode.listFailed,
        'Failed to list path $path: $e',
        {'path': path, 'error': e},
      );
    }

    return {'folders': folders, 'files': files};
  }

  @override
  Future<void> uploadFile(
    List<int> fileData,
    String fileName,
    String targetPath, {
    Function(int, int)? onProgress,
  }) async {
    await _ensureConnection();
    final remoteFilePath = p.posix.join(targetPath, fileName);

    final file = await _sftp!.open(
      remoteFilePath,
      mode:
          SftpFileOpenMode.create |
          SftpFileOpenMode.write |
          SftpFileOpenMode.truncate,
    );

    try {
      final bytes = Uint8List.fromList(fileData);

      int offset = 0;
      const chunkSize = 32 * 1024;
      final total = bytes.length;

      while (offset < total) {
        var end = offset + chunkSize;
        if (end > total) end = total;

        final chunk = bytes.sublist(offset, end);
        await file.writeBytes(chunk);

        offset = end;
        if (onProgress != null) onProgress(offset, total);
      }
    } finally {
      await file.close();
    }
  }

  @override
  Future<void> downloadFileByPath(
    String remotePath,
    String localPath, {
    Function(int, int)? onProgress,
  }) async {
    final (file, fileSize) = await _openDownload(remotePath);
    try {
      final sink = File(localPath).openWrite();
      try {
        await sink.addStream(_readDownload(file, fileSize, onProgress));
      } finally {
        await sink.close();
      }
    } finally {
      await file.close();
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
  Future<void> createFolderPath(String path) async {
    await _ensureConnection();
    try {
      await _sftp!.mkdir(path);
    } catch (e) {
      // Ignore if exists
    }
  }

  @override
  Future<void> deletePath(String path) async {
    await _ensureConnection();
    // Deleting a directory link must unlink it, never visit its target.
    final stat = await _sftp!.stat(path, followLink: false);

    if (stat.isDirectory) {
      await _deleteDirectoryRecursive(path);
    } else {
      await _sftp!.remove(path);
    }
  }

  Future<void> _deleteDirectoryRecursive(String path) async {
    final items = await _sftp!.listdir(path);
    for (final item in items) {
      if (item.filename == '.' || item.filename == '..') continue;
      final fullPath = p.posix.join(path, item.filename);

      if (item.attr.isDirectory) {
        await _deleteDirectoryRecursive(fullPath);
      } else {
        await _sftp!.remove(fullPath);
      }
    }
    await _sftp!.rmdir(path);
  }

  @override
  Future<void> movePath(String sourcePath, String targetPath) async {
    await _ensureConnection();
    await _sftp!.rename(sourcePath, targetPath);
  }

  @override
  Future<void> renamePath(String path, String newName) async {
    await _ensureConnection();
    final newPath = p.posix.join(p.posix.dirname(path), newName);
    await _sftp!.rename(path, newPath);
  }

  // --- Permissions ---

  /// Get file stat including permissions.
  Future<SftpFileAttrs> getAttributes(String path) async {
    await _ensureConnection();
    return await _sftp!.stat(path);
  }

  /// Set file/folder permissions via SSH chmod command.
  /// [mode] is the octal permission string (e.g. "755", "644").
  Future<void> chmod(String path, String mode) async {
    await _ensureConnection();
    // run() returns stdout as Uint8List; use '&& echo OK' to verify success
    final result = await _sshClient!.run(
      'chmod $mode ${_shellEscape(path)} 2>&1',
    );
    final output = String.fromCharCodes(result).trim();
    if (output.isNotEmpty && !output.contains('OK')) {
      throw SftpOperationException(
        SftpOperationCode.chmodFailed,
        'chmod failed: $output',
        {'output': output},
      );
    }
    _log.info('chmod $path to $mode');
  }

  /// Change file/folder owner via SSH chown command.
  /// [owner] format: "user:group" or just "user".
  Future<void> chown(String path, String owner) async {
    await _ensureConnection();
    final result = await _sshClient!.run(
      'chown $owner ${_shellEscape(path)} 2>&1',
    );
    final output = String.fromCharCodes(result).trim();
    if (output.isNotEmpty) {
      throw SftpOperationException(
        SftpOperationCode.chownFailed,
        'chown failed: $output',
        {'output': output},
      );
    }
    _log.info('chown $path to $owner');
  }

  /// Get file owner and group via stat command.
  Future<Map<String, String>> getOwnership(String path) async {
    await _ensureConnection();
    final result = await _sshClient!.run(
      'stat -c "%U:%G" ${_shellEscape(path)}',
    );
    final output = String.fromCharCodes(result).trim();
    if (output.contains(':')) {
      final parts = output.split(':');
      return {'user': parts[0], 'group': parts[1]};
    }
    return {'user': output, 'group': ''};
  }

  /// Shell-escape a path for safe use in commands.
  static String _shellEscape(String path) {
    return "'${path.replaceAll("'", "'\\''")}'";
  }

  // --- Streaming Support ---

  @override
  bool get supportsStreaming => true;

  @override
  Future<void> uploadStream(
    Stream<List<int>> dataStream,
    int length,
    String fileName,
    String targetPath, {
    Function(int, int)? onProgress,
  }) async {
    await _ensureConnection();
    final remoteFilePath = p.posix.join(targetPath, fileName);

    final file = await _sftp!.open(
      remoteFilePath,
      mode:
          SftpFileOpenMode.create |
          SftpFileOpenMode.write |
          SftpFileOpenMode.truncate,
    );

    try {
      int written = 0;
      await for (final chunk in dataStream) {
        await file.writeBytes(Uint8List.fromList(chunk));
        written += chunk.length;
        onProgress?.call(written, length);
      }
    } finally {
      await file.close();
    }
  }

  @override
  Stream<List<int>> downloadStream(
    String remotePath, {
    Function(int, int)? onProgress,
  }) async* {
    final (file, fileSize) = await _openDownload(remotePath);
    try {
      yield* _readDownload(file, fileSize, onProgress);
    } finally {
      await file.close();
    }
  }

  Future<(SftpFile, int)> _openDownload(String path) async {
    await _ensureConnection();
    final file = await _sftp!.open(path, mode: SftpFileOpenMode.read);
    try {
      return (file, (await file.stat()).size ?? 0);
    } catch (_) {
      await file.close();
      rethrow;
    }
  }

  Stream<List<int>> _readDownload(
    SftpFile file,
    int fileSize,
    Function(int, int)? onProgress,
  ) async* {
    const chunkSize = 32 * 1024;
    var downloaded = 0;
    if (fileSize > 0) {
      await for (final chunk in file.read(
        length: fileSize,
        chunkSize: chunkSize,
        maxPendingRequests: 8,
      )) {
        yield chunk;
        downloaded += chunk.length;
        onProgress?.call(downloaded, fileSize);
      }
    }
    // Keep reading until EOF when the server omits the size or the file grows.
    while (true) {
      final chunk = await file.readBytes(length: chunkSize, offset: downloaded);
      if (chunk.isEmpty) break;
      yield chunk;
      downloaded += chunk.length;
      onProgress?.call(downloaded, fileSize);
    }
  }
}
