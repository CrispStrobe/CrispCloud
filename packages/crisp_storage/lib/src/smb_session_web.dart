import 'dart:io';
import 'dart:typed_data';
import 'remote_client.dart';
import 'smb_backend.dart';
import 'smb_listing_timing.dart';
export 'smb_backend.dart' show SmbBackend, parseSmbBackend;
export 'smb_listing_timing.dart';

/// Browsers cannot connect to SMB TCP sockets.
class SmbSession {
  final RemoteConnection connection;
  final SmbBackend backend;
  SmbSession(this.connection, {SmbBackend? backend})
    : backend = backend ?? connection.smbBackend ?? configuredSmbBackend();
  SmbBackend? get effectiveBackend => null;
  Never _unsupported() => throw RemoteUnsupportedError(
    'SMB requires the installed app.',
    RemoteErrorCode.smbWebUnsupported,
  );
  String urlForPath(String path) => _unsupported();
  Future<List<RemoteEntry>> browse(String path) => _unsupported();
  Stream<List<RemoteEntry>> browsePages(
    String path, {
    void Function(SmbListingTiming)? onTiming,
  }) => _unsupported();
  Future<int> freeSpace() => _unsupported();
  Future<RemoteEntry?> stat(String path) => _unsupported();
  Stream<List<int>> stream(
    String path, {
    void Function(int, int)? onProgress,
  }) => _unsupported();
  Future<void> download(
    String path,
    File output, {
    void Function(int)? onBytes,
    required int limit,
  }) => _unsupported();
  Future<void> write(String path, Uint8List bytes) => _unsupported();
  Future<void> upload(String path, Stream<List<int>> data) => _unsupported();
  Future<void> mkdir(String path) => _unsupported();
  Future<void> rename(String from, String to) => _unsupported();
  Future<void> delete(String path, {required bool directory}) => _unsupported();
  void close() {}
}

/// Browsers never load the Rust SMB bridge.
String? get rustSmbLibraryLocation => null;
