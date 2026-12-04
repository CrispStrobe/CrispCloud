import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'storage.dart';

String get settingsKey => 'crisp_link_safety.enabled.v1';

class PlatformStore implements SnapshotStore {
  Future<File> _file(String key) async {
    final root = await getApplicationSupportDirectory();
    return File('${root.path}/crisp_link_safety/v1/$key.snapshot');
  }

  @override
  Future<String?> read(String key) async {
    final file = await _file(key);
    try {
      if (await file.length() > 32 * 1024 * 1024 + 4096) {
        throw const FormatException('Oversize snapshot');
      }
      return await file.readAsString();
    } on PathNotFoundException {
      return null;
    }
  }

  @override
  Future<void> write(String key, String value) async {
    final target = await _file(key);
    await target.parent.create(recursive: true);
    // Use a unique staging directory on the destination filesystem.
    final stage = await target.parent.createTemp('install-');
    try {
      final temp = File('${stage.path}/data');
      await temp.writeAsString(value, flush: true);
      await temp.rename(target.path);
    } finally {
      await stage.delete(recursive: true);
    }
  }

  @override
  Future<void> remove(String key) async {
    final target = await _file(key);
    try {
      await target.delete();
    } on PathNotFoundException {
      // Removal is idempotent.
    }
  }
}
