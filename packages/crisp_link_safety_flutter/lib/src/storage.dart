import 'storage_native.dart'
    if (dart.library.js_interop) 'storage_web.dart'
    as platform;

abstract interface class SnapshotStore {
  factory SnapshotStore() => platform.PlatformStore();
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> remove(String key);
}

String get protectionSettingsKey => platform.settingsKey;
