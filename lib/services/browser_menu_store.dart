import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/browser_menu_layout.dart';
import '../utils/async_lock.dart';

abstract interface class BrowserMenuStorage {
  Future<String?> read(String key);
  Future<bool> write(String key, String value);
}

class PreferencesBrowserMenuStorage implements BrowserMenuStorage {
  const PreferencesBrowserMenuStorage();
  @override
  Future<String?> read(String key) async =>
      (await SharedPreferences.getInstance()).getString(key);
  @override
  Future<bool> write(String key, String value) async =>
      (await SharedPreferences.getInstance()).setString(key, value);
}

/// Writes are serialized and validated before replacing the live layout. A
/// corrupt current record can fall back to the previous verified configuration
/// without erasing either stored record just by opening the application.
class BrowserMenuStore extends ChangeNotifier {
  BrowserMenuStore({BrowserMenuStorage? storage})
    : _storage = storage ?? const PreferencesBrowserMenuStorage() {
    ready = _load();
  }
  static const currentKey = 'browser_menu_layout_v1';
  static const backupKey = 'browser_menu_layout_last_good_v1';
  final BrowserMenuStorage _storage;
  final _lock = AsyncLock();
  late final Future<void> ready;
  BrowserMenuLayout _layout = BrowserMenuLayout.defaults();
  BrowserMenuLayout get layout => _layout;
  bool recovered = false;
  bool loaded = false;
  bool _disposed = false;
  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> _load() async {
    try {
      final raw = await _storage.read(currentKey);
      if (raw != null) _layout = BrowserMenuLayout.decode(raw);
    } catch (_) {
      recovered = true;
      try {
        final backup = await _storage.read(backupKey);
        if (backup != null) _layout = BrowserMenuLayout.decode(backup);
      } catch (_) {
        /* Usable defaults remain available. */
      }
    } finally {
      try {
        // One-time upgrades of saved layouts. All pending ones are applied in
        // a single write so the backup keeps the user's own last layout.
        final pending = <String, BrowserMenuLayout Function(BrowserMenuLayout)>{
          'browser_menu_documents_migrated_v1': (l) => l.withDocumentCommands(),
          'browser_menu_print_file_list_migrated_v1': (l) =>
              l.withPrintFileListCommand(),
          'browser_menu_share_migrated_v1': (l) => l.withShareCommand(),
          'browser_menu_selection_pack_v1': (l) =>
              l.withSelectionAndPackCommands(),
          'browser_menu_commander_menus_v1': (l) => l.withCommanderMenus(),
        };
        if (!recovered) {
          final markers = <String>[];
          var updated = _layout;
          for (final entry in pending.entries) {
            if (await _storage.read(entry.key) == '1') continue;
            markers.add(entry.key);
            updated = entry.value(updated);
          }
          if (!identical(updated, _layout)) {
            if (!await _storage.write(backupKey, _layout.encode()) ||
                !await _storage.write(currentKey, updated.encode())) {
              throw StateError('Could not add new commands to the saved menu.');
            }
            _layout = updated;
          }
          for (final marker in markers) {
            await _storage.write(marker, '1');
          }
        }
      } catch (_) {
        /* Custom menus remain usable if an upgrade cannot persist. */
      }
      loaded = true;
      _changed();
    }
  }

  Future<void> save(BrowserMenuLayout layout) {
    // Snapshot caller-owned data and reject it before entering a write queue.
    final serialized = layout.encode();
    final captured = BrowserMenuLayout.decode(serialized);
    return _lock.synchronized(() async {
      await ready;
      if (_disposed) throw StateError('Menu settings are no longer available.');
      if (!await _storage.write(backupKey, _layout.encode()) ||
          !await _storage.write(currentKey, serialized)) {
        throw StateError('Menu settings could not be saved.');
      }
      _layout = captured;
      recovered = false;
      _changed();
    });
  }

  Future<void> reset() => save(BrowserMenuLayout.defaults());

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
