// lib/services/internxt_client_adapter.dart
//
// Adapter that exposes the published internxt_client package
// through cloud-dart's CloudStorageClient interface (so AppState
// can treat Internxt the same way it treats Filen / SFTP / WebDAV).
//
// Phase 6.c: previously delegated to an embedded ~2700-line copy
// of the protocol (see ../internxt_client.dart pre-rewire). Now
// constructs a real InternxtClient from the package, passing:
//   - URL overrides for kIsWeb (Vercel proxy paths)
//   - Host secure storage for credentials on native and web
// Bounded transfers reuse the package's cryptography with private spooling.
// Directory/path reads use request-local caches so newly uploaded objects are
// immediately visible without relying on the SDK session's one-hour cache.

import 'dart:convert';
import 'dart:typed_data';

import 'package:glob/glob.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:flutter/foundation.dart';
import 'package:internxt_client/internxt_client.dart';
import 'package:crisp_storage/rust_cloud.dart';
import 'package:crisp_storage/internxt.dart'
    show InternxtMoveBatch, InternxtMoveDirectoryCache, InternxtMoveHttpPool;

import '../utils/async_lock.dart';
import 'cloud_storage_interface.dart';
import 'connection_failure.dart';
import 'internxt_client.dart' show InternxtUrls;
import 'internxt_operation_failure.dart';
import 'internxt_flutter/secure_config_storage.dart';
import 'secure_storage_service.dart';
import 'log_service.dart';
import 'internxt_streaming_transfer.dart';
import 'internxt_transfer_platform.dart';
import 'rust_cloud_delegate.dart';
import 'storage_trash.dart';

class InternxtClientAdapter extends CloudStorageClient
    with CloudTransferOperations
    implements
        FreshCloudDirectoryReader,
        StorageTrashOperations,
        CloudNativeSpoolUploader {
  static const _log = Log('InternxtClient');
  final InternxtClient _client;
  final InternxtStreamingTransfer _streaming;
  int _authGeneration = 0;
  final _credentialsWrites = AsyncLock();
  InternxtTransferAuthorization? _renewedAuthorization;
  Future<InternxtTransferAuthorization>? _renewal;
  InternxtMoveDirectoryCache _moveCache = InternxtMoveDirectoryCache();
  InternxtMoveHttpPool _moveHttpPool = InternxtMoveHttpPool();

  void _newAuthGeneration() {
    _authGeneration++;
    _renewedAuthorization = null;
    _renewal = null;
    _moveCache.invalidate();
    _moveCache = InternxtMoveDirectoryCache();
    _moveHttpPool.close();
    _moveHttpPool = InternxtMoveHttpPool();
  }

  final RustCloudApi? _rustApiOverride;

  /// Requested engine for the next sign-in (per connection profile, default
  /// from `CRISP_INTERNXT_BACKEND`). A restored session keeps the engine whose
  /// format it was saved in; Dart and Rust sessions are not interchangeable.
  CloudEngine engine = configuredCloudEngine(RustCloudProvider.internxt);
  CloudEngine? _effectiveEngine;
  RustCloudDelegate? _rust;

  CloudEngine? get effectiveEngine => _effectiveEngine;

  @override
  bool get supportsNativeSpoolUpload => _rust != null;

  @override
  Future<void> uploadNativeSpool(
    String localPath,
    int length,
    String fileName,
    String targetPath,
  ) async {
    if (length == 0) throw InternxtEmptyFileUnsupported();
    final rust = _rust;
    if (rust == null) throw StateError('The Rust Internxt session changed.');
    await rust.uploadNativeSpool(localPath, fileName, targetPath);
  }

  RustCloudApi get _rustApi => _rustApiOverride ?? defaultRustCloudApi();

  @override
  bool get supportsStreaming => true;
  @override
  bool get supportsSearch => true;
  @override
  bool get supportsMultipart => true;
  @override
  StorageTransferCapabilities get transferCapabilities =>
      const StorageTransferCapabilities(
        moveIntoDirectoryNoReplace: true,
        boundedUpload: true,
        boundedDownload: true,
      );
  @override
  String get transferIdentity => _rust != null
      ? jsonEncode(['internxt-rust', _rust!.account, _rust!.rootId])
      : jsonEncode([
          'internxt',
          _client.driveApiUrl,
          _client.networkUrl,
          userId,
          bucketId,
          _client.rootFolderId,
        ]);

  Future<void> _persistRust(String email, String envelope) {
    final generation = _authGeneration;
    return _credentialsWrites.synchronized(() async {
      if (generation != _authGeneration) return;
      await _client.config.saveCredentials({
        'email': email,
        'engine': CloudEngine.rust.name,
        'rustSession': envelope,
      });
    });
  }

  void _closeRust() {
    _rust?.close();
    _rust = null;
  }

  /// Restore a saved login. Rust-format credentials require the Rust engine
  /// (strict: no Dart fallback); legacy Dart credentials use the Dart client.
  Future<bool> restoreSavedSession(Map<String, dynamic> creds) async {
    final envelope = creds['rustSession'];
    if (envelope is String && envelope.isNotEmpty) {
      await _rustApi.initialize();
      final session = await RustCloudSession.restore(
        _rustApi,
        RustCloudProvider.internxt,
        envelope,
      );
      final email = creds['email'] as String? ?? session.account;
      _newAuthGeneration();
      _client.setAuth({});
      _closeRust();
      _rust = RustCloudDelegate(
        session,
        persist: (renewed) => _persistRust(email, renewed),
      );
      _effectiveEngine = CloudEngine.rust;
      return true;
    }
    if (creds['token'] == null) return false;
    _closeRust();
    setAuth(creds);
    _effectiveEngine = CloudEngine.dart;
    return true;
  }

  InternxtClientAdapter({required ConfigService config, RustCloudApi? rustApi})
    : _rustApiOverride = rustApi,
      _streaming = const InternxtStreamingTransfer(),
      _client = InternxtClient(
        // Production callers inject the host's secure ConfigStorage. Keep the
        // ConfigService seam so isolated tests can supply their own backend.
        config: config,
        networkUrl: InternxtUrls.networkUrl,
        driveApiUrl: InternxtUrls.driveApiUrl,
      );

  @visibleForTesting
  InternxtClientAdapter.withClient(
    this._client, {
    InternxtStreamingTransfer? streaming,
    RustCloudApi? rustApi,
  }) : _rustApiOverride = rustApi,
       _streaming = streaming ?? const InternxtStreamingTransfer();

  /// Convenience constructor that builds the right ConfigService
  /// for the host platform. Use this when AppState doesn't already
  /// have one in hand.
  factory InternxtClientAdapter.forHost({
    required String configPath,
    required SecureStorage secureStorage,
  }) {
    return InternxtClientAdapter(
      config: createSecureInternxtConfig(
        configPath: configPath,
        secureStorage: secureStorage,
      ),
    );
  }

  ConfigService get config => _client.config;

  Map<String, dynamic>? get lastLoginResponse => _lastLoginResponse;
  Map<String, dynamic>? _lastLoginResponse;

  @override
  String get providerName => 'Internxt';

  @override
  String get rootPath => '/';

  @override
  bool get isAuthenticated => _rust != null || _client.userId != null;

  @override
  String? get userId => _rust?.account ?? _client.userId;

  @override
  String? get bucketId => _rust != null ? null : _client.bucketId;

  void setAuth(Map<String, dynamic> creds) {
    _newAuthGeneration();
    // Older CrispCloud versions saved an empty override. The SDK falls
    // back to userId only when the override is absent or null.
    final bridgeId = creds['userIdForAuth'];
    _client.setAuth(
      bridgeId == '' ? (Map.of(creds)..remove('userIdForAuth')) : creds,
    );
  }

  Future<void> saveLoginCredentials(String email) async {
    final response = _lastLoginResponse;
    if (response == null) return;
    final generation = _authGeneration;
    await _credentialsWrites.synchronized(() async {
      if (generation != _authGeneration) return;
      await config.saveCredentials({
        'email': email,
        'token': response['token'] ?? '',
        'mnemonic': response['mnemonic'] ?? '',
        'userId': response['userId'] ?? '',
        'bridgeUser': response['bridgeUser'] ?? '',
        'userIdForAuth': _client.userIdForAuth ?? '',
        'bucketId': response['bucketId'] ?? '',
        'rootFolderId': response['rootFolderId'] ?? '',
        'newToken': response['newToken'] ?? '',
      });
    });
  }

  Future<InternxtTransferAuthorization> _refreshDartAuthorization(
    String rejectedToken,
    void Function() checkCurrent,
  ) async {
    checkCurrent();
    final pending = _renewal;
    if (pending != null) return pending;
    final renewed = _renewedAuthorization;
    if (renewed != null && renewed.token != rejectedToken) return renewed;

    final refresh = _renewDartSession(rejectedToken, checkCurrent);
    _renewal = refresh;
    try {
      return await refresh;
    } finally {
      if (identical(_renewal, refresh)) _renewal = null;
    }
  }

  Future<InternxtTransferAuthorization> _renewDartSession(
    String rejectedToken,
    void Function() checkCurrent,
  ) async {
    final transport = http.Client();
    final Map<String, dynamic> response;
    try {
      response = await apiRefreshToken(
        Uri.base.resolve(_client.driveApiUrl).toString(),
        rejectedToken,
        client: transport,
      ).timeout(const Duration(seconds: 15));
    } catch (error) {
      checkCurrent();
      final rejected = RegExp(r'Token refresh failed: (401|403)\b')
          .hasMatch(error.toString());
      throw InternxtSessionRenewalFailed(
        rejected
            ? 'Internxt rejected the saved session. Sign in again.'
            : 'Internxt could not renew the saved session. Try again.',
      );
    } finally {
      transport.close();
    }

    return _credentialsWrites.synchronized(() async {
      checkCurrent();
      final user = response['user'];
      final token = response['newToken'];
      final legacyToken = response['token'];
      if (user is! Map ||
          token is! String ||
          token.isEmpty ||
          legacyToken is! String ||
          legacyToken.isEmpty) {
        throw InternxtSessionRenewalFailed(
          'Internxt returned incomplete session credentials. Sign in again.',
        );
      }
      final bridgeUser = user['bridgeUser']?.toString() ?? _client.bridgeUser;
      final bridgeId = user['userId']?.toString() ?? _client.userIdForAuth;
      if (bridgeUser == null ||
          bridgeUser.isEmpty ||
          bridgeId == null ||
          bridgeId.isEmpty) {
        throw InternxtSessionRenewalFailed(
          'Internxt did not provide storage credentials during renewal. Sign in again.',
        );
      }
      final root = user['rootFolderId']?.toString();
      final bucket = user['bucket']?.toString();
      if ((root != null && root != _client.rootFolderId) ||
          (bucket != null && bucket != _client.bucketId)) {
        throw InternxtSessionRenewalFailed(
          'Internxt returned a different storage account during renewal. Sign in again.',
        );
      }
      final creds = {
        'email': _client.userEmail,
        'token': legacyToken,
        'newToken': token,
        'bridgeUser': bridgeUser,
        'userIdForAuth': bridgeId,
        'mnemonic': _client.mnemonic,
        'userId': _client.userId,
        'bucketId': _client.bucketId,
        'rootFolderId': _client.rootFolderId,
      };
      try {
        await config.saveCredentials(creds);
      } catch (_) {
        throw InternxtSessionRenewalFailed(
          'CrispCloud could not save the renewed Internxt session.',
        );
      }
      checkCurrent();
      _client.setAuth(creds);
      return _renewedAuthorization = (
        token: token,
        bridgeUser: bridgeUser,
        bridgeId: bridgeId,
      );
    });
  }

  @override
  Future<void> login(
    String email,
    String password, {
    String? twoFactorCode,
  }) async {
    _newAuthGeneration();
    // Choose the engine before any credential leaves this method. Auto uses
    // Dart only when the Rust library cannot load; sign-in failures never
    // switch engines.
    final selected = await selectCloudEngine(
      engine,
      () => _rustApi.initialize(),
    );
    if (selected == CloudEngine.rust) {
      final session = await RustCloudSession.login(
        _rustApi,
        RustCloudProvider.internxt,
        email,
        password,
        twoFactorCode: twoFactorCode,
      );
      try {
        await _persistRust(email, session.envelope);
      } catch (_) {
        session.close();
        rethrow;
      }
      _client.setAuth({});
      _lastLoginResponse = null;
      _closeRust();
      _rust = RustCloudDelegate(
        session,
        persist: (renewed) => _persistRust(email, renewed),
      );
      _effectiveEngine = CloudEngine.rust;
      return;
    }
    _closeRust();
    _log.debug('Calling InternxtClient login...');
    try {
      final response = await _client.login(
        email,
        password,
        tfaCode: twoFactorCode,
      );
      _lastLoginResponse = response;
      _log.debug('Login successful. Keys received: ${response.keys}');
      setAuth(response);
      _effectiveEngine = CloudEngine.dart;
    } catch (e) {
      _log.error('Login failed', e);
      rethrow;
    }
  }

  @override
  Future<bool> is2faNeeded(String email) async {
    // The Rust engine reports TwoFactorRequired from sign-in instead of a
    // separate pre-check; resolve the engine without loading credentials.
    if (engine != CloudEngine.dart) {
      final selected = await selectCloudEngine(
        engine,
        () => _rustApi.initialize(),
      );
      if (selected == CloudEngine.rust) return false;
    }
    return _client.is2faNeeded(email);
  }

  @override
  Future<void> logout() async {
    _closeRust();
    _effectiveEngine = null;
    _newAuthGeneration();
    _client.setAuth({});
    _lastLoginResponse = null;
    await _credentialsWrites.synchronized(_client.config.clearCredentials);
  }

  InternxtTransferSession _capture({bool requireEncryption = true}) {
    final generation = _authGeneration;
    final user = _client.userId,
        bucket = _client.bucketId,
        root = _client.rootFolderId;
    final token = _client.newToken, mnemonic = _client.mnemonic;
    final bridge = _client.bridgeUser, bridgeId = _client.userIdForAuth;
    if (user == null || user.isEmpty) {
      throw StateError('Sign in to Internxt before transferring files.');
    }
    if (token == null || token.isEmpty) {
      throw StateError(
        'The Internxt session is missing its access token. Sign in again.',
      );
    }
    if (root == null || root.isEmpty) {
      throw StateError(
        'The Internxt session is missing its root folder ID. Sign in again.',
      );
    }
    if (requireEncryption) {
      final missing = [
        if (bucket == null || bucket.isEmpty) 'storage bucket',
        if (mnemonic == null || mnemonic.isEmpty) 'encryption key',
        if (bridge == null || bridge.isEmpty) 'storage username',
        if (bridgeId == null || bridgeId.isEmpty) 'storage account ID',
      ];
      if (missing.isNotEmpty) {
        throw StateError(
          'The Internxt session is missing required transfer credentials '
          '(${missing.join(', ')}). Sign in again.',
        );
      }
    }

    void check() {
      final originalAuthorization = (
        token: token,
        bridgeUser: bridge,
        bridgeId: bridgeId,
      );
      final activeAuthorization = (
        token: _client.newToken,
        bridgeUser: _client.bridgeUser,
        bridgeId: _client.userIdForAuth,
      );
      if (!isAuthenticated ||
          generation != _authGeneration ||
          user != _client.userId ||
          bucket != _client.bucketId ||
          root != _client.rootFolderId ||
          mnemonic != _client.mnemonic ||
          (activeAuthorization != originalAuthorization &&
              activeAuthorization != _renewedAuthorization)) {
        throw StateError(
          'The original Internxt account is no longer available.',
        );
      }
    }

    check();
    return InternxtTransferSession(
      driveUrl: _client.driveApiUrl,
      networkUrl: _client.networkUrl,
      token: token,
      mnemonic: mnemonic ?? '',
      bucket: bucket ?? '',
      rootFolder: root,
      bridgeUser: bridge ?? '',
      userIdForAuth: bridgeId ?? user,
      checkCurrent: check,
      refreshAuthorization: (rejected) =>
          _refreshDartAuthorization(rejected, check),
      moveCache: _moveCache,
      moveHttpPool: _moveHttpPool,
    );
  }

  bool get supportsPreviewByUuid => _rust == null;

  Stream<List<int>> downloadThumbnail(
    Map<dynamic, dynamic> thumbnail, {
    required int maxBytes,
  }) => _streaming.downloadThumbnail(_capture(), thumbnail, maxBytes: maxBytes);

  Stream<List<int>> downloadPreviewByUuid(
    String uuid, {
    required int maxBytes,
    void Function(int, int)? onProgress,
  }) => _streaming.downloadByUuid(
    _capture(),
    uuid,
    maxBytes: maxBytes,
    idleTimeout: const Duration(seconds: 30),
    onProgress: onProgress,
  );

  @override
  Stream<List<int>> downloadStream(
    String remotePath, {
    Function(int, int)? onProgress,
  }) async* {
    final rust = _rust;
    if (rust != null) {
      yield* rust.downloadStream(remotePath, onProgress: onProgress);
      return;
    }
    yield* _streaming.download(_capture(), remotePath, onProgress: onProgress);
  }

  @override
  Future<Uint8List> downloadFileBytes(
    String remotePath, {
    Function(int, int)? onProgress,
  }) async {
    const maxBytes = 32 * 1024 * 1024;
    final rust = _rust;
    if (rust != null) {
      return rust.downloadBytes(
        remotePath,
        onProgress: onProgress,
        maxBytes: maxBytes,
      );
    }
    final result = BytesBuilder(copy: false);
    await for (final bytes in _streaming.download(
      _capture(),
      remotePath,
      onProgress: onProgress,
      maxBytes: maxBytes,
    )) {
      if (result.length + bytes.length > maxBytes) {
        throw StateError('This Internxt file requires a streaming download.');
      }
      result.add(bytes);
    }
    return result.takeBytes();
  }

  @override
  Future<Map<String, dynamic>?> resolvePath(String path) async {
    final rust = _rust;
    if (rust != null) return rust.resolvePath(path);
    try {
      return await _streaming.resolve(_capture(requireEncryption: false), path);
    } on InternxtPathNotFound {
      return null;
    }
  }

  @override
  Future<Map<String, int>?> getQuota() =>
      _rust?.quota() ??
      _streaming.quota(_capture(requireEncryption: false));

  @override
  Future<Map<String, dynamic>> listPath(String path) =>
      _rust?.listPath(path) ??
      _streaming.list(_capture(requireEncryption: false), path);

  @override
  Future<Map<String, dynamic>> readDirectoryForEdit(String path) =>
      _rust?.listPath(path, fresh: true) ?? listPath(path);

  @override
  Future<void> uploadFile(
    List<int> fileData,
    String fileName,
    String targetPath, {
    Function(int, int)? onProgress,
  }) => uploadStream(
    Stream.value(fileData),
    fileData.length,
    fileName,
    targetPath,
    onProgress: onProgress,
  );

  @override
  Future<void> uploadStream(
    Stream<List<int>> dataStream,
    int length,
    String fileName,
    String targetPath, {
    Function(int, int)? onProgress,
    bool streamSinglePart = false,
  }) async {
    if (length == 0) throw InternxtEmptyFileUnsupported();
    final rust = _rust;
    if (rust != null) {
      return rust.uploadStream(
        dataStream,
        length,
        fileName,
        targetPath,
        onProgress: onProgress,
      );
    }
    final session = _capture();
    await session.moveCache.withMutation(
      () => _streaming.upload(
        session,
        dataStream,
        length,
        fileName,
        targetPath,
        onProgress: onProgress,
        streamSinglePart: streamSinglePart,
      ),
    );
  }

  @override
  Future<void> downloadFileByPath(
    String remotePath,
    String localPath, {
    Function(int, int)? onProgress,
  }) async {
    final rust = _rust;
    if (rust != null) {
      return rust.downloadToPath(remotePath, localPath, onProgress: onProgress);
    }
    final session = _capture();
    await saveInternxtDownload(
      _streaming.download(session, remotePath, onProgress: onProgress),
      localPath,
      checkCurrent: session.checkCurrent,
    );
  }

  @override
  Future<void> createFolderPath(String path) =>
      _rust?.createFolderPath(path) ??
      _moveCache.withMutation(() => _client.createFolderPath(path));

  @override
  Future<void> deletePath(String path) async {
    final rust = _rust;
    if (rust != null) return rust.deletePath(path);
    final session = _capture(requireEncryption: false);
    final source = await _streaming.resolve(session, path);
    session.checkCurrent();
    await session.moveCache.withMutation(
      () => _client.trashItems(
        source['uuid'] as String,
        source['type'] as String,
      ),
    );
    session.checkCurrent();
  }

  @override
  Future<TrashReceipt> trashPath(String path) async {
    final rust = _rust;
    if (rust != null) {
      return TrashReceipt(
        originalPath: path,
        trashId: await rust.trashWithReceipt(path),
      );
    }
    final session = _capture(requireEncryption: false);
    final normalized = p.posix.normalize(path);
    if (!p.posix.isAbsolute(normalized) || normalized == '/') {
      throw ArgumentError.value(
        path,
        'path',
        'Choose a file or folder to trash.',
      );
    }
    final source = await _streaming.resolve(session, normalized);
    final parent = await _streaming.resolve(
      session,
      p.posix.dirname(normalized),
    );
    final uuid = source['uuid'] as String;
    final type = source['type'] as String;
    session.checkCurrent();
    await session.moveCache.withMutation(() => _client.trashItems(uuid, type));
    session.checkCurrent();
    return TrashReceipt(
      originalPath: path,
      trashId: jsonEncode({
        'uuid': uuid,
        'folder': type == 'folder',
        'parent': parent['uuid'] as String,
      }),
    );
  }

  @override
  Future<void> restoreTrash(TrashReceipt receipt) async {
    final (uuid, folder, parentId) = _trashIdentity(receipt);
    final rust = _rust;
    if (rust != null) {
      await rust.restoreTrash(receipt.originalPath, uuid, folder, parentId);
      return;
    }
    final session = _capture(requireEncryption: false);
    final parentPath = p.posix.dirname(receipt.originalPath);
    final parent = await _streaming.resolve(session, parentPath);
    if (parent['type'] != 'folder' || parent['uuid'] != parentId) {
      throw StateError('The original parent folder has changed.');
    }
    final listing = await _streaming.listByUuid(
      session,
      parentId,
      includeRecentUploads: true,
    );
    final name = p.posix.basename(receipt.originalPath).toLowerCase();
    for (final group in ['folders', 'files']) {
      if ((listing[group] as List).any(
        (row) => (row['name'] as String).toLowerCase() == name,
      )) {
        throw StateError('The original path is already occupied.');
      }
    }
    session.checkCurrent();
    if (folder) {
      await session.moveCache.withMutation(
        () => _client.moveFolder(uuid, parentId),
      );
    } else {
      await session.moveCache.withMutation(
        () => _client.moveFile(uuid, parentId),
      );
    }
    session.checkCurrent();
  }

  @override
  Future<void> deletePermanently(String path) async {
    final rust = _rust;
    final session = rust == null ? _capture(requireEncryption: false) : null;
    final receipt = await trashPath(path);
    final (uuid, folder, _) = _trashIdentity(receipt);
    try {
      if (rust != null) {
        await rust.purgeTrash(uuid, folder);
      } else {
        session!.checkCurrent();
        await _client.deletePermanently(uuid, folder ? 'folder' : 'file');
        session.checkCurrent();
      }
    } catch (error) {
      throw StateError(
        'The item was moved to Internxt trash. Permanent deletion could not be confirmed: $error',
      );
    }
  }

  (String, bool, String) _trashIdentity(TrashReceipt receipt) {
    final value = jsonDecode(receipt.trashId);
    if (value is Map<String, dynamic>) {
      final uuid = value['uuid'];
      final folder = value['folder'];
      final parent = value['parent'];
      if (uuid is String &&
          uuid.isNotEmpty &&
          folder is bool &&
          parent is String &&
          parent.isNotEmpty) {
        return (uuid, folder, parent);
      }
    }
    throw const FormatException('Invalid Internxt trash receipt.');
  }

  @override
  Future<void> movePath(String sourcePath, String targetPath) async {
    final rust = _rust;
    if (rust != null) return rust.movePath(sourcePath, targetPath);
    final from = p.posix.normalize(sourcePath);
    final to = p.posix.normalize(targetPath);
    if (from == '/' || from == to || p.posix.isWithin(from, to)) {
      throw ArgumentError(
        'An item cannot be moved into itself or a descendant.',
      );
    }
    if (p.posix.dirname(from) == to) return;
    final session = _capture(requireEncryption: false);
    final source = await _streaming.resolve(session, sourcePath);
    final target = await _streaming.resolve(session, targetPath);
    if (target['type'] != 'folder') {
      throw StateError('The target is not a folder.');
    }
    session.checkCurrent();
    await session.moveCache.withMutation(() async {
      if (source['type'] == 'file') {
        await _client.moveFile(
          source['uuid'] as String,
          target['uuid'] as String,
        );
      } else {
        await _client.moveFolder(
          source['uuid'] as String,
          target['uuid'] as String,
        );
      }
    });
    session.checkCurrent();
  }

  InternxtMoveBatch captureMoveBatch() {
    final rust = _rust;
    return rust?.captureMoveBatch() ??
        _streaming.moveBatch(_capture(requireEncryption: false));
  }

  @override
  Future<void> renamePath(String path, String newName) =>
      _renamePath(path, newName);

  /// The transfer planner already checked the source UUID in a fresh listing.
  Future<void> renameCapturedFile(String path, String uuid, String newName) =>
      _renamePath(path, newName, fileUuid: uuid);

  Future<void> _renamePath(
    String path,
    String newName, {
    String? fileUuid,
  }) async {
    if (newName.isEmpty ||
        newName == '.' ||
        newName == '..' ||
        newName.contains('/') ||
        newName.contains(r'\') ||
        newName.contains('\u0000')) {
      throw const FormatException('Enter a file name without path separators.');
    }
    final rust = _rust;
    if (rust != null) return rust.renamePath(path, newName);
    final session = _capture(requireEncryption: false);
    final source = fileUuid == null
        ? await _streaming.resolve(session, path)
        : null;
    await session.moveCache.withMutation(
      () => _streaming.renameByUuid(
        session,
        fileUuid ?? source!['uuid'] as String,
        newName,
        folder: source?['type'] == 'folder',
      ),
    );
  }

  Future<Map<String, List<Map<String, dynamic>>>> search(
    String query, {
    bool detailed = false,
  }) async {
    final rust = _rust;
    if (rust == null) return _client.search(query, detailed: detailed);
    try {
      return await rust.searchInternxt(query, detailed: detailed);
    } on RustCloudException catch (error) {
      // Internxt limits index queries to 3–255 characters. The old gateway
      // also returns 404 for this route.
      if (error.code != RustCloudErrorCode.invalidArgument &&
          error.status != 404) {
        rethrow;
      }
    }
    final needle = query.toLowerCase();
    final folders = <Map<String, dynamic>>[];
    final files = <Map<String, dynamic>>[];
    await for (final (row, isFolder) in _walkRust(rust, rootPath)) {
      if (!(row['name'] as String).toLowerCase().contains(needle)) continue;
      (isFolder ? folders : files).add({
        ...row,
        'itemType': isFolder ? 'folder' : 'file',
        if (detailed) 'metadata': row,
      });
    }
    return {'folders': folders, 'files': files};
  }

  Future<List<Map<String, dynamic>>> findFiles(
    String path,
    String pattern, {
    int maxDepth = -1,
  }) async {
    final rust = _rust;
    if (rust == null)
      return _client.findFiles(path, pattern, maxDepth: maxDepth);
    final glob = Glob(pattern, caseSensitive: false);
    return [
      await for (final (row, isFolder) in _walkRust(
        rust,
        path,
        maxDepth: maxDepth,
      ))
        if (!isFolder && glob.matches(row['name'] as String)) row,
    ];
  }

  Stream<(Map<String, dynamic>, bool)> _walkRust(
    RustCloudDelegate rust,
    String root, {
    int maxDepth = -1,
  }) async* {
    final pending = [(root, 0)];
    final visitedFolders = <String>{};
    while (pending.isNotEmpty) {
      final (path, depth) = pending.removeLast();
      if (maxDepth >= 0 && depth >= maxDepth) continue;
      final listing = await rust.listPath(path);
      for (final group in ['folders', 'files']) {
        final isFolder = group == 'folders';
        for (final row
            in (listing[group] as List).cast<Map<String, dynamic>>()) {
          final fullPath = p.posix.join(path, row['name'] as String);
          if (isFolder) {
            if (!visitedFolders.add(row['uuid'] as String)) continue;
            pending.add((fullPath, depth + 1));
          }
          yield (
            {
              ...row,
              'fullPath': fullPath,
              if (row['lastModified'] case final int millis)
                'updatedAt': DateTime.fromMillisecondsSinceEpoch(
                  millis,
                  isUtc: true,
                ).toIso8601String(),
            },
            isFolder,
          );
        }
      }
    }
  }
}
