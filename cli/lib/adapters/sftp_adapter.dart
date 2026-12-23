import 'dart:convert';
import 'package:crisp_storage/crisp_storage.dart'
    show
        HostKeyPrompt,
        SftpHostKeyException,
        createSftpDirectory,
        openVerifiedSsh,
        readSftpBrowsableEntry,
        sftpChildPath,
        sftpDeletionPath,
        sftpEntryPath,
        withSftpFile;
// lib/adapters/sftp_adapter.dart
//
// Pure-Dart SFTP adapter for the crisp CLI, backed by dartssh2.
// Ported from lib/services/sftp_client_adapter.dart with Flutter / kIsWeb
// dependencies removed (native TCP only in CLI context).

import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:path/path.dart' as p;

import '../config/cli_config.dart';
import 'bounded_download.dart';
import 'cli_storage_client.dart';

class SftpCliAdapter implements CliStorageClient, CliBoundedDownload {
  final String _username;
  final String _password;
  final String _host;
  final int _port;

  String? _hostKey;
  String? get trustedHostKey => _hostKey;
  HostKeyPrompt? confirmHostKey;
  SSHClient? _ssh;
  SftpClient? _sftp;
  SSHClient? _pendingSsh;
  Future<void>? _connecting;
  Future<void>? _disposing;
  int _connectionGeneration = 0;
  bool _disposed = false;

  SftpCliAdapter({
    required String username,
    required String password,
    required String host,
    int port = 22,
    String? hostKey,
  }) : _username = username,
       _password = password,
       _host = host,
       _port = port,
       _hostKey = hostKey;

  factory SftpCliAdapter.fromConfig(Map<String, dynamic> cfg) {
    final username = cfg['username'] as String?;
    final password = cfg['password'] as String?;
    final host = cfg['host'] as String?;
    final port = int.tryParse((cfg['port'] ?? '22').toString()) ?? 22;

    if (username == null || password == null || host == null) {
      throw CliConfigException(
        'SFTP provider config missing required fields: username, password, host',
      );
    }
    return SftpCliAdapter(
      username: username,
      password: password,
      host: host,
      port: port,
      hostKey: cfg['hostKey'] as String?,
    );
  }

  /// Parse the identity string used with `crisp connect`:
  ///   user@host[:port]
  static Map<String, String> parseIdentity(String identity, String password) {
    final atIdx = identity.lastIndexOf('@');
    if (atIdx < 0) {
      throw CliConfigException(
        'Invalid SFTP identity format. Expected: username@host[:port]',
      );
    }
    final username = identity.substring(0, atIdx);
    final hostPort = identity.substring(atIdx + 1);
    final address = Uri.tryParse('ssh://$hostPort');
    if (username.isEmpty ||
        address == null ||
        address.host.isEmpty ||
        address.userInfo.isNotEmpty ||
        address.path.isNotEmpty ||
        address.hasQuery ||
        address.hasFragment ||
        (address.hasPort && (address.port < 1 || address.port > 65535))) {
      throw CliConfigException('Invalid SFTP server address');
    }
    final host = address.host;
    final port = '${address.hasPort ? address.port : 22}';

    return {
      'username': username,
      'password': password,
      'host': host,
      'port': port,
    };
  }

  @override
  String get providerName => 'SFTP';

  Future<SftpClient> _ensureConnected() async {
    if (_disposed) throw StateError('The SFTP adapter has been disposed.');
    final cached = _sftp;
    if (_ssh != null && !_ssh!.isClosed && cached != null && !cached.isClosed) {
      return cached;
    }

    // Concurrent operations share one attempt, including its failure. A later
    // operation may retry after that attempt has finished cleaning up.
    final connecting = _connecting ??= _connect(++_connectionGeneration);
    try {
      await connecting;
    } finally {
      if (identical(_connecting, connecting)) _connecting = null;
    }
    if (_disposed) throw StateError('The SFTP adapter has been disposed.');
    final connected = _sftp;
    if (connected == null || connected.isClosed) {
      throw SftpAbortError('The SFTP session closed before the operation.');
    }
    return connected;
  }

  void _checkConnectionAttempt(int generation) {
    if (_disposed || generation != _connectionGeneration) {
      throw StateError('The SFTP connection attempt was cancelled.');
    }
  }

  Future<void> _connect(int generation) async {
    final previousSftp = _sftp;
    final previousSsh = _ssh;
    _sftp = null;
    _ssh = null;
    await _closeClients(previousSftp, previousSsh);

    SSHSocket? socket;
    SSHClient? candidateSsh;
    SftpClient? candidateSftp;
    var installed = false;
    try {
      _checkConnectionAttempt(generation);
      socket = await SSHSocket.connect(
        _host,
        _port,
        timeout: const Duration(seconds: 20),
      );
      _checkConnectionAttempt(generation);
      final ssh = await openVerifiedSsh(
        socket,
        username: _username,
        password: _password,
        onCreated: (client) {
          candidateSsh = client;
          _pendingSsh = client;
        },
        verify: (_, bytes) async {
          _checkConnectionAttempt(generation);
          final observed = utf8.decode(bytes);
          if (_hostKey == observed) return true;
          final endpoint = '$_host:$_port';
          final prompt = confirmHostKey;
          if (_hostKey != null || prompt == null) {
            throw SftpHostKeyException(
              observed,
              expected: _hostKey,
              endpoint: endpoint,
            );
          }
          final approved = await prompt(endpoint, observed);
          _checkConnectionAttempt(generation);
          if (!approved) {
            throw SftpHostKeyException(observed, endpoint: endpoint);
          }
          _hostKey = observed;
          return true;
        },
      );
      _checkConnectionAttempt(generation);
      final sftp = candidateSftp = await ssh.sftp().timeout(
        const Duration(seconds: 20),
      );
      await sftp.handshake.timeout(const Duration(seconds: 20));
      _checkConnectionAttempt(generation);
      if (ssh.isClosed || sftp.isClosed) {
        throw SftpAbortError('The SFTP session closed during connection.');
      }
      _ssh = ssh;
      _sftp = sftp;
      installed = true;
    } finally {
      if (identical(_pendingSsh, candidateSsh)) _pendingSsh = null;
      if (!installed) {
        await _closeClients(candidateSftp, candidateSsh);
        if (candidateSsh == null) socket?.destroy();
      }
    }
  }

  Future<void> _closeClients(SftpClient? sftp, SSHClient? ssh) async {
    try {
      await sftp?.close();
    } catch (_) {}
    try {
      await ssh?.close();
    } catch (_) {}
  }

  @override
  Future<List<CliFileItem>> list(String remotePath) async {
    final directory = sftpEntryPath(remotePath);
    final sftp = await _ensureConnected();
    final items = await sftp.listdir(directory);
    final result = <CliFileItem>[];
    for (final item in items) {
      if (item.filename == '.' || item.filename == '..') continue;
      final fullPath = sftpChildPath(directory, item.filename);
      result.add(
        await _browsableItem(sftp, fullPath, item.filename, item.attr),
      );
    }
    return result;
  }

  Future<CliFileItem> _browsableItem(
    SftpClient sftp,
    String path,
    String name,
    SftpFileAttrs attrs,
  ) async {
    final entry = await readSftpBrowsableEntry(sftp, path, attrs);
    final modified = entry.attrs.modifyTime;
    return CliFileItem(
      name: name,
      path: path,
      isDirectory: entry.attrs.isDirectory,
      size: entry.attrs.size,
      modifiedAt: modified == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(
              modified * 1000,
            ).toIso8601String(),
      isSymlink: entry.isSymlink,
      symlinkTarget: entry.symlinkTarget,
    );
  }

  @override
  Future<void> upload(
    List<int> data,
    String fileName,
    String remoteDir, {
    void Function(int sent, int total)? onProgress,
  }) async {
    final remoteFilePath = sftpChildPath(remoteDir, fileName);
    final sftp = await _ensureConnected();
    final file = await sftp.open(
      remoteFilePath,
      mode:
          SftpFileOpenMode.create |
          SftpFileOpenMode.write |
          SftpFileOpenMode.truncate,
    );

    return withSftpFile<void>(file, (file) async {
      final bytes = Uint8List.fromList(data);
      const chunkSize = 32 * 1024;
      int offset = 0;

      while (offset < bytes.length) {
        final end = (offset + chunkSize > bytes.length)
            ? bytes.length
            : offset + chunkSize;
        await file.writeBytes(bytes.sublist(offset, end), offset: offset);
        offset = end;
        onProgress?.call(offset, bytes.length);
      }
    });
  }

  @override
  Future<List<int>> downloadBytes(String remotePath) async {
    final sftp = await _ensureConnected();
    final file = await sftp.open(remotePath, mode: SftpFileOpenMode.read);
    return withSftpFile(file, (file) async {
      final builder = BytesBuilder(copy: false);
      int offset = 0;
      while (true) {
        final chunk = await file.readBytes(length: 32 * 1024, offset: offset);
        if (chunk.isEmpty) break;
        builder.add(chunk);
        offset += chunk.length;
      }
      return builder.takeBytes();
    });
  }

  @override
  Future<Uint8List> downloadBytesBounded(
    String remotePath, {
    required int maxBytes,
  }) async {
    if (maxBytes < 1) throw ArgumentError.value(maxBytes, 'maxBytes');
    final sftp = await _ensureConnected();
    final file = await sftp.open(remotePath, mode: SftpFileOpenMode.read);
    return withSftpFile(file, (file) async {
      if (((await file.stat()).size ?? 0) > maxBytes) {
        throw CliDownloadLimitException(maxBytes);
      }
      final builder = BytesBuilder(copy: false);
      while (true) {
        final remaining = maxBytes - builder.length + 1;
        final chunk = await file.readBytes(
          length: remaining < 32 * 1024 ? remaining : 32 * 1024,
          offset: builder.length,
        );
        if (chunk.isEmpty) return builder.takeBytes();
        if (builder.length + chunk.length > maxBytes) {
          throw CliDownloadLimitException(maxBytes);
        }
        builder.add(chunk);
      }
    });
  }

  @override
  Future<void> download(
    String remotePath,
    String localPath, {
    void Function(int received, int total)? onProgress,
  }) async {
    final sftp = await _ensureConnected();
    final file = await sftp.open(remotePath, mode: SftpFileOpenMode.read);
    return withSftpFile<void>(file, (file) async {
      final fileSize = (await file.stat()).size ?? 0;
      final destination = await File(localPath).open(mode: FileMode.write);
      var succeeded = false;
      try {
        var offset = 0;
        while (true) {
          final chunk = await file.readBytes(length: 32 * 1024, offset: offset);
          if (chunk.isEmpty) break;
          // Wait for local acceptance before reading another chunk or reporting
          // progress. Buffered sink errors can otherwise arrive much later.
          await destination.writeFrom(chunk);
          offset += chunk.length;
          onProgress?.call(offset, fileSize);
        }
        succeeded = true;
      } finally {
        try {
          await destination.close();
        } catch (_) {
          if (succeeded) rethrow;
        }
      }
    });
  }

  @override
  Future<void> createDirectory(String remotePath) async {
    final sftp = await _ensureConnected();
    await createSftpDirectory(sftp, remotePath);
  }

  @override
  Future<void> delete(String remotePath) async {
    final path = sftpDeletionPath(remotePath);
    final sftp = await _ensureConnected();
    await _deleteEntry(sftp, path);
  }

  Future<void> _deleteEntry(SftpClient sftp, String path) async {
    final attrs = await sftp.stat(path, followLink: false);
    if (!attrs.isDirectory) {
      await sftp.remove(path);
      return;
    }
    final items = await sftp.listdir(path);
    // Validate every name before the first removal in this directory. READDIR
    // attributes may be stale, so each child is classified by a fresh LSTAT.
    final children = [
      for (final item in items)
        if (item.filename != '.' && item.filename != '..')
          sftpChildPath(path, item.filename),
    ];
    for (final child in children) {
      await _deleteEntry(sftp, child);
    }
    await sftp.rmdir(path);
  }

  @override
  Future<void> move(String sourcePath, String targetPath) async {
    final sftp = await _ensureConnected();
    await sftp.rename(sourcePath, targetPath);
  }

  @override
  Future<CliFileItem?> stat(String remotePath) async {
    final path = sftpEntryPath(remotePath);
    final sftp = await _ensureConnected();
    try {
      final attrs = await sftp.stat(path, followLink: false);
      return await _browsableItem(sftp, path, p.posix.basename(path), attrs);
    } on SftpStatusError catch (error) {
      if (error.code == SftpStatusCode.noSuchFile) return null;
      rethrow;
    }
  }

  @override
  Future<String> share(String remotePath, {Duration? expires}) {
    throw UnsupportedError('SFTP does not support share links.');
  }

  @override
  Future<void> dispose() => _disposing ??= _dispose();

  Future<void> _dispose() async {
    _disposed = true;
    _connectionGeneration++;
    final sftp = _sftp;
    final ssh = _ssh;
    final pendingSsh = _pendingSsh;
    _ssh = null;
    _sftp = null;
    _pendingSsh = null;
    await _closeClients(sftp, ssh);
    if (!identical(pendingSsh, ssh)) await _closeClients(null, pendingSsh);
  }
}
