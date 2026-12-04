import 'dart:js_interop';
import 'package:web/web.dart' as web;
import 'storage.dart';

Uri get _appBase => Uri.parse(web.document.baseURI).resolve('.');
String get settingsKey => 'crisp_link_safety.enabled.v1:$_appBase';

// Cache Storage keeps the entire validated snapshot in one atomic entry.
// Use an app-scoped synthetic key. No request for this URL is ever sent.
class PlatformStore implements SnapshotStore {
  String get _cacheName => 'crisp-link-safety-v1:$_appBase';
  Future<web.Cache> get _cache => web.window.caches.open(_cacheName).toDart;
  JSString _key(String id) =>
      _appBase.resolve('./.crisp-link-safety/$id').toString().toJS;
  @override
  Future<String?> read(String key) async {
    final response = await (await _cache).match(_key(key)).toDart;
    if (response == null) return null;
    return (await response.text().toDart).toDart;
  }

  @override
  Future<void> write(String key, String value) async {
    await (await _cache).put(_key(key), web.Response(value.toJS)).toDart;
  }

  @override
  Future<void> remove(String key) async {
    await (await _cache).delete(_key(key)).toDart;
  }
}
