import '../models/storage_reference.dart';

import 'package:crisp_storage/crisp_storage.dart'
    show
        SshKnownHosts,
        HostKeyPrompt,
        openVerifiedSsh,
        SftpHostKeyException,
        readSftpBrowsableEntry,
        sftpChildPath,
        sftpEntryPath,
        sftpDeletionPath,
        createSftpDirectory,
        withSftpFile;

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
import 'bounded_transfer_stream.dart';
import 'connection_failure.dart';
import 'log_service.dart';
import 'secure_storage_service.dart';
import 'sftp_config_service.dart';
import 'remote_start_folder.dart';
import 'sftp_operation_failure.dart';
import 'web_ssh_socket.dart';

// Preserve the existing public adapter import for downstream callers.
export 'web_ssh_socket.dart' show WebSSHSocket;

class SFTPClientAdapter extends CloudStorageClient
    with CloudTransferOperations
    implements
        StorageNamespaceIdentity,
        CloudExactSourceReader,
        RemoteHomeDirectory {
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
    final entry = sftpDeletionPath(path);
    final sftp = await _ensureConnection();
    await sftp.rmdir(entry);
  }

  @override
  Future<TransferMetadata> readTransferMetadata(String path) async {
    final entry = sftpEntryPath(path);
    final sftp = await _ensureConnection();
    final attributes = await sftp.stat(entry, followLink: false);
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
    final entry = sftpEntryPath(path);
    final sftp = await _ensureConnection();
    final existing = await sftp.stat(entry, followLink: false);
    if (existing.isSymbolicLink) {
      throw UnsupportedError('Metadata on links is not changed.');
    }
    // SFTP v3 writes UID/GID and access/modification times as pairs.
    final times = metadata.modified != null || metadata.accessed != null;
    final owners = metadata.owner != null || metadata.group != null;
    await sftp.setStat(
      entry,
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
    final sftp = await _ensureConnection();
    final file = await sftp.open(path, mode: SftpFileOpenMode.read);
    var failed = false;
    try {
      await for (final chunk in file.read(offset: offset, length: length)) {
        yield chunk;
      }
    } catch (_) {
      failed = true;
      rethrow;
    } finally {
      try {
        await file.close();
      } catch (_) {
        if (!failed) rethrow;
      }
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
  _SftpConnectionAttempt? _connecting;
  int _connectionGeneration = 0;
  Future<void> _credentialUpdates = Future.value();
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
      _sftp != null &&
      !_sftp!.isClosed &&
      _sshClient != null &&
      !_sshClient!.isClosed;

  @override
  String? get userId => _username;

  @override
  String? get bucketId => _host;

  @override
  Future<String> loginDirectory() async {
    final session = _sftp;
    if (!isAuthenticated || session == null) {
      throw const SftpConnectionFailure();
    }
    final directory = await session.absolute('.');
    if (!identical(session, _sftp)) throw const SftpConnectionFailure();
    return directory;
  }

  /// Restore through the same verified SSH handshake as an interactive login.
  Future<void> restoreSession() async {
    await _ensureConnection();
  }

  // --- Connection Management ---

  Future<SftpClient> _ensureConnection({
    Map<String, String>? credentials,
  }) async {
    if (credentials == null) {
      if (isAuthenticated) return _sftp!;
      final pending = _connecting;
      if (pending != null) return pending.future;
    }
    // Publish the replacement synchronously, before waiting for old resources
    // to close. Other operations must join this login, not reconnect separately
    // with an older saved account while the explicit login is in flight.
    final closing = _closeConnection();
    final attempt = _SftpConnectionAttempt(_connectionGeneration);
    _connecting = attempt;
    attempt.future = _connectAttempt(attempt, credentials, closing);
    try {
      return await attempt.future;
    } finally {
      if (identical(_connecting, attempt)) _connecting = null;
    }
  }

  SSHClient _sshFor(SftpClient sftp) {
    final ssh = _sshClient;
    if (!identical(sftp, _sftp) || ssh == null || ssh.isClosed) {
      throw const SftpConnectionFailure();
    }
    return ssh;
  }

  void _checkAttempt(_SftpConnectionAttempt attempt) {
    if (attempt.generation != _connectionGeneration) {
      throw const SftpConnectionFailure();
    }
  }

  Future<SftpClient> _connectAttempt(
    _SftpConnectionAttempt attempt,
    Map<String, String>? credentials,
    Future<void> closing,
  ) async {
    try {
      await closing;
      _checkAttempt(attempt);
      if (credentials == null) await _credentialUpdates;
      _checkAttempt(attempt);
      final creds = credentials ?? await _config.readCredentials();
      _checkAttempt(attempt);
      if (creds == null) {
        throw SftpOperationException(
          SftpOperationCode.notLoggedIn,
          'Not logged in',
        );
      }
      final username = creds['username'];
      final host = creds['host'];
      final password = creds['password'];
      final privateKey = creds['privateKey'];
      final port = int.tryParse(creds['port'] ?? '22') ?? 22;
      if (host == null ||
          username == null ||
          (password == null && privateKey == null)) {
        throw SftpOperationException(
          SftpOperationCode.incompleteCredentials,
          'Incomplete credentials',
        );
      }
      List<SSHKeyPair>? identities;
      if (privateKey != null) {
        try {
          // An omitted passphrase is stored as an empty string, but dartssh2
          // rejects any non-null passphrase for an unencrypted OpenSSH key.
          final passphrase = creds['keyPassphrase'];
          identities = SSHKeyPair.fromPem(
            privateKey,
            passphrase == null || passphrase.isEmpty ? null : passphrase,
          );
          if (identities.isEmpty) throw const FormatException();
        } catch (_) {
          throw SftpOperationFormatException(
            SftpOperationCode.invalidPrivateKey,
            'Invalid SSH private key or passphrase',
          );
        }
      }
      if (kIsWeb) {
        final channel = WebSocketChannel.connect(webSocketEndpoint(host, port));
        attempt.socket = WebSSHSocket(channel);
        await channel.ready.timeout(const Duration(seconds: 15));
      } else {
        attempt.socket = await SSHSocket.connect(
          host,
          port,
          timeout: const Duration(seconds: 15),
        );
      }
      _checkAttempt(attempt);
      final prompt = confirmHostKey;
      final ssh = await openVerifiedSsh(
        attempt.socket!,
        username: username,
        password: password,
        identities: identities,
        onCreated: (client) => attempt.ssh = client,
        verify: (_, fingerprint) async {
          _checkAttempt(attempt);
          final accepted = await _config.knownHosts.verify(
            SshKnownHosts.endpoint(host, port),
            utf8.decode(fingerprint),
            prompt: prompt == null
                ? null
                : (endpoint, key) async {
                    _checkAttempt(attempt);
                    final accepted = await prompt(endpoint, key);
                    _checkAttempt(attempt);
                    return accepted;
                  },
          );
          _checkAttempt(attempt);
          return accepted;
        },
      );
      _checkAttempt(attempt);
      final sftp = attempt.sftp = await ssh.sftp().timeout(
        const Duration(seconds: 15),
      );
      _checkAttempt(attempt);
      await sftp.handshake.timeout(const Duration(seconds: 15));
      _checkAttempt(attempt);
      if (ssh.isClosed || sftp.isClosed) throw const SftpConnectionFailure();
      _sshClient = ssh;
      _sftp = sftp;
      _username = username;
      _host = host;
      _port = port;
      return sftp;
    } catch (error) {
      // A late failure belongs only to this attempt, never to a replacement
      // connection started by a newer login or a reconnecting caller.
      await attempt.close();
      if (error is SftpHostKeyException ||
          error is SftpOperationFailure ||
          error is SftpConnectionFailure) {
        rethrow;
      }
      _log.error('Connection error', error);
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
    final sftp = await _ensureConnection(credentials: credentials);
    final generation = _connectionGeneration;
    final ssh = _sshClient;
    try {
      await _updateCredentials(() async {
        if (generation != _connectionGeneration ||
            !identical(ssh, _sshClient) ||
            !identical(sftp, _sftp)) {
          throw const SftpConnectionFailure();
        }
        await _config.saveCredentials(credentials);
      });
      if (generation != _connectionGeneration ||
          !identical(ssh, _sshClient) ||
          !identical(sftp, _sftp)) {
        throw const SftpConnectionFailure();
      }
    } catch (_) {
      if (generation == _connectionGeneration &&
          identical(ssh, _sshClient) &&
          identical(sftp, _sftp)) {
        await _closeConnection();
      }
      rethrow;
    }
  }

  Future<void> _updateCredentials(Future<void> Function() update) {
    final pending = _credentialUpdates.then((_) => update());
    _credentialUpdates = pending.catchError((Object _) {});
    return pending;
  }

  @override
  Future<bool> is2faNeeded(String email) async => false;

  Future<void> _closeConnection() async {
    _connectionGeneration++;
    final attempt = _connecting;
    final sftp = _sftp;
    final ssh = _sshClient;
    _connecting = null;
    _sftp = null;
    _sshClient = null;
    await Future.wait([
      _closeSftpResources(sftp, ssh, null),
      if (attempt != null) attempt.close(),
    ]);
  }

  @override
  Future<void> logout() async {
    final closing = _closeConnection();
    // Queue deletion behind any previously-started save, so a delayed secure
    // storage write cannot resurrect credentials after logout completes.
    final clearing = _updateCredentials(_config.clearCredentials);
    await closing;
    await clearing;
  }

  @override
  Future<Map<String, dynamic>?> resolvePath(String path) async {
    final entry = sftpEntryPath(path);
    final sftp = await _ensureConnection();
    try {
      final stat = await sftp.stat(entry, followLink: false);
      return await _browsableEntry(sftp, entry, p.posix.basename(entry), stat);
    } on SftpStatusError catch (error) {
      if (error.code == SftpStatusCode.noSuchFile) return null;
      rethrow;
    }
  }

  @override
  Future<Map<String, dynamic>?> statExactSource(String path) async {
    final sftp = await _ensureConnection();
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
    SftpClient sftp,
    String path,
    String name,
    SftpFileAttrs item,
  ) async {
    final entry = await readSftpBrowsableEntry(sftp, path, item);
    final attributes = entry.attrs;
    return {
      ..._directoryEntry(path, name, attributes),
      'updatedAt': attributes.modifyTime == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(attributes.modifyTime! * 1000)
                .toIso8601String(),
      if (entry.isSymlink) 'isSymlink': true,
      if (entry.symlinkTarget != null) 'symlinkTarget': entry.symlinkTarget,
    };
  }

  @override
  Future<Map<String, int>?> getQuota() async {
    await _ensureConnection();
    final sftp = _sftp!;
    try {
      final info = await sftp
          .statvfs(rootPath)
          .timeout(const Duration(seconds: 10));
      final size = info.fundamentalBlockSize;
      final available = info.freeBlocksForNonRoot;
      if (!identical(_sftp, sftp) ||
          size <= 0 ||
          available < 0 ||
          available > 0x1fffffffffffff ~/ size) {
        return null;
      }
      return {'free': size * available};
    } on SftpExtensionError {
      return null;
    }
  }

  @override
  Future<Map<String, dynamic>> listPath(String path) async {
    final sftp = await _ensureConnection();

    final folders = <Map<String, dynamic>>[];
    final files = <Map<String, dynamic>>[];

    try {
      final items = await sftp.listdir(path);

      for (final item in items) {
        if (item.filename == '.' || item.filename == '..') continue;

        final fullPath = sftpChildPath(path, item.filename);
        final map = await _browsableEntry(
          sftp,
          fullPath,
          item.filename,
          item.attr,
        );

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
    final remoteFilePath = sftpChildPath(targetPath, fileName);
    final sftp = await _ensureConnection();

    final file = await sftp.open(
      remoteFilePath,
      mode:
          SftpFileOpenMode.create |
          SftpFileOpenMode.write |
          SftpFileOpenMode.truncate,
    );

    await withSftpFile(file, (file) async {
      final bytes = Uint8List.fromList(fileData);

      int offset = 0;
      const chunkSize = 32 * 1024;
      final total = bytes.length;

      while (offset < total) {
        var end = offset + chunkSize;
        if (end > total) end = total;

        final chunk = bytes.sublist(offset, end);
        await file.writeBytes(chunk, offset: offset);

        offset = end;
        if (onProgress != null) onProgress(offset, total);
      }
    });
  }

  @override
  Future<void> downloadFileByPath(
    String remotePath,
    String localPath, {
    Function(int, int)? onProgress,
  }) async {
    final file = await _openDownload(remotePath);
    await withSftpFile(file, (file) async {
      final fileSize = (await file.stat()).size ?? 0;
      final local = await File(localPath).open(mode: FileMode.write);
      var succeeded = false;
      try {
        await for (final chunk in _readDownload(file, fileSize, onProgress)) {
          await local.writeFrom(chunk);
        }
        succeeded = true;
      } finally {
        try {
          await local.close();
        } catch (_) {
          if (succeeded) rethrow;
        }
      }
    });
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
    final sftp = await _ensureConnection();
    await createSftpDirectory(sftp, path);
  }

  @override
  Future<void> deletePath(String path) async {
    final entry = sftpDeletionPath(path);
    final sftp = await _ensureConnection();
    // Deleting a directory link must unlink it, never visit its target.
    final stat = await sftp.stat(entry, followLink: false);

    if (stat.isDirectory) {
      await _deleteDirectoryRecursive(sftp, entry);
    } else {
      await sftp.remove(entry);
    }
  }

  Future<void> _deleteDirectoryRecursive(SftpClient sftp, String path) async {
    final items = await sftp.listdir(path);
    // Validate the entire listing before deleting any sibling. READDIR names
    // are filenames, never absolute paths or paths containing traversal.
    final children = <String>[];
    for (final item in items) {
      if (item.filename == '.' || item.filename == '..') continue;
      children.add(sftpChildPath(path, item.filename));
    }
    for (final fullPath in children) {
      // READDIR attributes can be missing, followed, or stale. Re-check the
      // entry itself before descending so a listed link is never traversed.
      final attributes = await sftp.stat(fullPath, followLink: false);

      if (attributes.isDirectory) {
        await _deleteDirectoryRecursive(sftp, fullPath);
      } else {
        await sftp.remove(fullPath);
      }
    }
    await sftp.rmdir(path);
  }

  @override
  Future<void> movePath(String sourcePath, String targetPath) async {
    final sftp = await _ensureConnection();
    await sftp.rename(sourcePath, targetPath);
  }

  @override
  Future<void> renamePath(String path, String newName) async {
    final entry = sftpEntryPath(path);
    final newPath = sftpChildPath(p.posix.dirname(entry), newName);
    final sftp = await _ensureConnection();
    await sftp.rename(entry, newPath);
  }

  // --- Permissions ---

  /// Get file stat including permissions.
  Future<SftpFileAttrs> getAttributes(String path) async {
    final sftp = await _ensureConnection();
    return await sftp.stat(path);
  }

  /// Set file/folder permissions via SSH chmod command.
  /// [mode] is the octal permission string (e.g. "755", "644").
  Future<void> chmod(String path, String mode) async {
    final sftp = await _ensureConnection();
    // run() returns stdout as Uint8List; use '&& echo OK' to verify success
    final result = await _sshFor(sftp)
        .run('chmod $mode ${_shellEscape(path)} 2>&1');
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
    final sftp = await _ensureConnection();
    final result = await _sshFor(sftp)
        .run('chown $owner ${_shellEscape(path)} 2>&1');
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
    final sftp = await _ensureConnection();
    final result = await _sshFor(sftp)
        .run('stat -c "%U:%G" ${_shellEscape(path)}');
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
    if (length < 0) throw ArgumentError.value(length, 'length');
    final remoteFilePath = sftpChildPath(targetPath, fileName);
    final sftp = await _ensureConnection();

    final file = await sftp.open(
      remoteFilePath,
      mode:
          SftpFileOpenMode.create |
          SftpFileOpenMode.write |
          SftpFileOpenMode.truncate,
    );

    await withSftpFile(file, (file) async {
      int written = 0;
      await for (final chunk in validatedTransferParts(
        dataStream,
        length,
        32 * 1024,
      )) {
        await file.writeBytes(chunk, offset: written);
        written += chunk.length;
        onProgress?.call(written, length);
      }
    });
  }

  @override
  Stream<List<int>> downloadStream(
    String remotePath, {
    Function(int, int)? onProgress,
  }) async* {
    final file = await _openDownload(remotePath);
    var failed = false;
    try {
      final fileSize = (await file.stat()).size ?? 0;
      await for (final chunk in _readDownload(file, fileSize, onProgress)) {
        yield chunk;
      }
    } catch (_) {
      failed = true;
      rethrow;
    } finally {
      try {
        await file.close();
      } catch (_) {
        if (!failed) rethrow;
      }
    }
  }

  Future<SftpFile> _openDownload(String path) async {
    final sftp = await _ensureConnection();
    return sftp.open(path, mode: SftpFileOpenMode.read);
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

class _SftpConnectionAttempt {
  _SftpConnectionAttempt(this.generation);
  final int generation;
  late final Future<SftpClient> future;
  SSHSocket? socket;
  SSHClient? ssh;
  SftpClient? sftp;

  // Do not memoize cleanup: a cancelled socket/open operation can finish later
  // and assign a new resource which must also be closed by its failure path.
  Future<void> close() => _closeSftpResources(sftp, ssh, socket);
}

Future<void> _closeSftpResources(
  SftpClient? sftp,
  SSHClient? ssh,
  SSHSocket? socket,
) async {
  try {
    await sftp?.close();
  } catch (_) {}
  try {
    if (ssh != null) {
      await ssh.close();
    } else {
      await socket?.close();
    }
  } catch (_) {}
}
