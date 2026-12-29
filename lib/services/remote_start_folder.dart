import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/storage_reference.dart';
import 'cloud_storage_interface.dart';
import 'encrypted_storage_wrapper.dart';
import 'storage_identity.dart';

/// Implemented only when the server can report its own login directory.
abstract interface class RemoteHomeDirectory {
  Future<String> loginDirectory();
}

enum RemoteStartMode { home, last, custom, root }

class RemoteStartFolder {
  const RemoteStartFolder(this.mode, {this.path});

  final RemoteStartMode mode;
  final String? path;

  static RemoteHomeDirectory? homeProvider(CloudStorageClient client) {
    final raw = client is EncryptedStorageWrapper ? client.inner : client;
    return raw is RemoteHomeDirectory ? raw as RemoteHomeDirectory : null;
  }

  static bool validPath(String? path, String root) {
    if (path == null ||
        !p.posix.isAbsolute(path) ||
        path.startsWith('//') ||
        path.contains(RegExp(r'[\x00-\x1f\x7f]')) ||
        path.contains(':/') ||
        path.contains('\\') ||
        p.posix.normalize(path) != path) {
      return false;
    }
    return path == root || p.posix.isWithin(root, path);
  }

  static String _key(StorageReference storage) =>
      'remote_start_folder_v1_${storage.accountKey}';

  static Future<RemoteStartFolder> read(CloudStorageClient client) async {
    final storage = storageReferenceForClient(client);
    final fallback = RemoteStartFolder(
      homeProvider(client) == null
          ? RemoteStartMode.root
          : RemoteStartMode.home,
    );
    if (!storage.persistent) return fallback;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.get(_key(storage));
      if (raw is! String) return fallback;
      final data = jsonDecode(raw);
      if (data is! Map) return fallback;
      final mode = RemoteStartMode.values
          .where((m) => m.name == data['mode'])
          .firstOrNull;
      if (mode == null) return fallback;
      final path = data['path'];
      return RemoteStartFolder(
        mode,
        path: path is String && validPath(path, storage.root) ? path : null,
      );
    } on Exception {
      return fallback;
    }
  }

  /// Last location is opt-in. Changing to root or home forgets the old path.
  Future<void> save(StorageReference storage) async {
    final storesPath =
        mode == RemoteStartMode.custom || mode == RemoteStartMode.last;
    if (storage.isLocal ||
        !storage.persistent ||
        (storesPath && !validPath(path, storage.root))) {
      throw const FormatException('Invalid remote start folder');
    }
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString(
      _key(storage),
      jsonEncode({'mode': mode.name, if (storesPath) 'path': path}),
    )) {
      throw StateError('Could not save start folder');
    }
  }

  static Future<void> remember(StorageReference storage, String path) async {
    if (!storage.persistent ||
        storage.isLocal ||
        !validPath(path, storage.root)) {
      return;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = _key(storage);
      final raw = prefs.get(key);
      if (raw is! String) return;
      final data = jsonDecode(raw);
      if (data is Map &&
          data['mode'] == RemoteStartMode.last.name &&
          data['path'] != path) {
        await prefs.setString(
          key,
          jsonEncode({'mode': RemoteStartMode.last.name, 'path': path}),
        );
      }
    } on Exception {
      // Preference storage failure must not undo a successful navigation.
    }
  }

  static Future<String> resolve(
    CloudStorageClient client,
    bool Function() current,
  ) async {
    final root = client.rootPath;
    final start = await read(client);
    if (!current() || start.mode == RemoteStartMode.root) return root;
    if (start.mode != RemoteStartMode.home && start.path != null) {
      return start.path!;
    }
    final home = homeProvider(client);
    if (home != null) {
      try {
        final path = await home.loginDirectory().timeout(
          const Duration(seconds: 8),
        );
        if (current() && validPath(path, root)) return path;
      } on Exception {
        // Restricted servers may refuse REALPATH even for the login directory.
      }
    }
    return root;
  }
}
