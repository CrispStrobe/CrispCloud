import 'dart:io';
import 'dart:convert';

import 'package:crisp_cloud/services/file_cache_service.dart';
import 'package:crisp_cloud/services/thumbnail_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class TempSupport extends PathProviderPlatform {
  final Directory dir;
  TempSupport(this.dir);
  @override
  Future<String?> getApplicationSupportPath() async => dir.path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FileCacheService cache;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final dir = await Directory.systemTemp.createTemp('crisp_file_cache_');
    final old = PathProviderPlatform.instance;
    PathProviderPlatform.instance = TempSupport(dir);
    addTearDown(() async {
      PathProviderPlatform.instance = old;
      await dir.delete(recursive: true);
    });
    cache = FileCacheService();
    await cache.init();
  });
  test('eviction after lowering size survives restart', () async {
    await cache.put('/file', 'fixture', [1, 2, 3]);
    await cache.setMaxSize(2);
    expect(cache.entryCount, 0);
    final second = FileCacheService();
    await second.init();
    expect(second.entryCount, 0);
  });
  test('parallel writes to same key count only one value', () async {
    await Future.wait([
      for (var i = 0; i < 2; i++) cache.put('/file', 'fixture', [1, 2, 3]),
    ]);
    expect(cache.entryCount, 1);
    expect(cache.totalSize, 3);
  });

  test(
    'provider keys and cached bytes are independent across restarts',
    () async {
      await cache.put('/file', 'a', [1, 2]);
      await cache.put('/file', 'b', [3]);
      final root = await PathProviderPlatform.instance
          .getApplicationSupportPath();
      final index = File('$root/file_cache/index.json');
      final entries = (jsonDecode(await index.readAsString()) as List)
          .map((item) => CacheEntry.fromJson(item))
          .toList();
      expect(entries.map((entry) => entry.localFileName).toSet(), hasLength(2));
      final restored = FileCacheService();
      await restored.init();
      expect(await restored.get('/file', 'a'), [1, 2]);
      expect(await restored.get('/file', 'b'), [3]);
      await restored.clear();
      expect(jsonDecode(await index.readAsString()), isEmpty);
    },
  );

  test('hits refresh recency, eviction and clearing update disk', () async {
    await cache.setMaxSize(1000);
    for (final path in ['/a', '/b', '/c']) {
      await cache.put(path, 'fixture', List.filled(200, 8));
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    expect(await cache.get('/a', 'fixture'), List.filled(200, 8));
    expect(cache.totalSize, 600);
    expect(cache.usagePercent, closeTo(0.6, 0.001));
    await cache.flushAccessTimes();
    final restored = FileCacheService();
    await restored.init();
    expect(restored.getEntries().map((entry) => entry.remotePath), [
      '/a',
      '/c',
      '/b',
    ]);
    await restored.setMaxSize(500);
    expect(restored.totalSize, 400);
    expect(restored.isCached('/b', 'fixture'), isFalse);
    await restored.remove('/c', 'fixture');
    expect(await restored.get('/c', 'fixture'), isNull);
    await restored.setMaxSize(0);
    expect(restored.usagePercent, 0);
    await restored.clear();
    final empty = FileCacheService();
    await empty.init();
    expect(empty.entryCount, 0);
    expect(empty.totalSize, 0);
    final root = await PathProviderPlatform.instance
        .getApplicationSupportPath();
    expect(Directory('$root/file_cache/files').listSync(), isEmpty);
  });

  test(
    'deferred thumbnail maintenance enforces limits after startup',
    () async {
      final root = await PathProviderPlatform.instance
          .getApplicationSupportPath();
      final dir = Directory('$root/thumbs')..createSync();
      for (var i = 0; i < 3; i++) {
        File('${dir.path}/$i.thumb').writeAsBytesSync([i]);
      }
      final thumbnails = ThumbnailService(maxDiskCacheEntries: 1);
      await thumbnails.init(cacheDirectory: dir.path, deferPruning: true);
      expect(await thumbnails.getDiskCacheCount(), 3);
      await thumbnails.pruneDisk();
      expect(await thumbnails.getDiskCacheCount(), 1);
    },
  );
}
