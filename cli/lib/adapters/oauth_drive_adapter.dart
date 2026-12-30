import 'dart:io';
import 'dart:typed_data';

import 'package:crisp_oauth/crisp_oauth.dart';

import '../config/cli_config.dart';
import '../config/oauth_token_store.dart';
import 'bounded_download.dart';
import 'cli_storage_client.dart';

class OAuthDriveCliAdapter
    implements CliStorageClient, CliStreamingUpload, CliBoundedDownload {
  final DriveClient client;
  OAuthDriveCliAdapter(this.client);

  factory OAuthDriveCliAdapter.fromConfig(
    DriveProvider provider,
    Map<String, dynamic> config,
  ) {
    final id = config['client_id'];
    final tokenFile = config['token_file'];
    if (id is! String ||
        id.trim().isEmpty ||
        tokenFile is! String ||
        tokenFile.isEmpty) {
      throw CliConfigException(
        '${provider.configType} requires client_id and token_file. Run crispcloud connect ${provider.configType} <client-id>; see docs/cli-oauth.md for app registration.',
      );
    }
    return OAuthDriveCliAdapter(
      DriveClient(
        OAuthSession(
          provider: provider,
          clientId: id,
          clientSecret: provider == DriveProvider.google
              ? Platform.environment[config['client_secret_env'] as String? ??
                    'CRISP_GOOGLE_CLIENT_SECRET']
              : null,
          store: FileOAuthTokenStore(tokenFile),
        ),
      ),
    );
  }

  @override
  String get providerName => client.auth.provider == DriveProvider.google
      ? 'Google Drive'
      : 'OneDrive';
  CliFileItem _item(DriveItem item) => CliFileItem(
    name: item.name,
    path: item.path,
    isDirectory: item.isDirectory,
    size: item.size,
    modifiedAt: item.modifiedAt,
  );
  @override
  Future<List<CliFileItem>> list(String remotePath) async =>
      (await client.list(remotePath)).map(_item).toList();
  @override
  Future<CliFileItem?> stat(String remotePath) async {
    final item = await client.stat(remotePath);
    return item == null ? null : _item(item);
  }

  @override
  Future<void> upload(
    List<int> data,
    String fileName,
    String remoteDir, {
    void Function(int, int)? onProgress,
  }) => client.upload(data, fileName, remoteDir, onProgress: onProgress);
  @override
  Future<void> uploadFile(
    File file,
    String fileName,
    String remoteDir, {
    void Function(int, int)? onProgress,
  }) => client.uploadFile(file, fileName, remoteDir, onProgress: onProgress);
  @override
  Future<void> download(
    String remotePath,
    String localPath, {
    void Function(int, int)? onProgress,
  }) =>
      client.downloadFile(remotePath, File(localPath), onProgress: onProgress);
  @override
  Future<List<int>> downloadBytes(String remotePath) =>
      client.downloadBytes(remotePath);
  @override
  Future<Uint8List> downloadBytesBounded(
    String remotePath, {
    required int maxBytes,
  }) async {
    try {
      return await client.downloadBytes(remotePath, limit: maxBytes);
    } on DriveDownloadLimit {
      throw CliDownloadLimitException(maxBytes);
    }
  }

  @override
  Future<void> createDirectory(String remotePath) =>
      client.createDirectory(remotePath);
  @override
  Future<void> delete(String remotePath) => client.delete(remotePath);
  @override
  Future<void> move(String sourcePath, String targetPath) =>
      client.move(sourcePath, targetPath);
  @override
  Future<String> share(String remotePath, {Duration? expires}) =>
      client.share(remotePath, expires: expires);
  @override
  Future<void> dispose() async => client.close();
}
