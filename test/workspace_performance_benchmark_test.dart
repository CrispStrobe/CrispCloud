@Tags(['benchmark'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crisp_cloud/models/panel_side.dart';
import 'package:crisp_cloud/providers/providers.dart';
import 'package:crisp_cloud/services/cloud_storage_interface.dart';
import 'package:crisp_cloud/services/file_operation_backend.dart';
import 'package:crisp_cloud/services/local_file_service.dart';
import 'package:crisp_cloud/services/thumbnail_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/workflow_fake_client.dart';
import 'support/workspace_fixture.dart';

class _Local extends Fake implements LocalFileService {
  @override
  String currentPath = '/';
  @override
  Future<bool> ensureAccess(String path) async => true;
  @override
  String get grantedBasePath => '/';
}

class _Pages extends WorkflowFakeClient
    implements ProgressiveCloudDirectoryReader {
  int count = 0;

  @override
  Stream<Map<String, dynamic>> listPathPages(String path) async* {
    for (var offset = 0; offset < count; offset += 500) {
      yield {
        'files': [
          for (var i = offset; i < offset + 500; i++)
            {'name': 'entry-${count - i}.txt', 'size': i},
        ],
      };
    }
  }
}

void report(String name, Map<String, int> metrics) {
  // ignore: avoid_print
  print(jsonEncode({'benchmark': name, ...metrics}));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('workspace_benchmark_');
    addTearDown(() => root.delete(recursive: true));
  });

  test(
    'thumbnail startup and deferred maintenance with 2000 cached entries',
    () async {
      for (var i = 0; i < 2000; i++) {
        File('${root.path}/$i.thumb').writeAsBytesSync([1]);
      }
      final eager = ThumbnailService();
      final lazy = ThumbnailService();
      final clock = Stopwatch()..start();
      await eager.init(cacheDirectory: root.path);
      final eagerUs = clock.elapsedMicroseconds;
      clock.reset();
      await lazy.init(cacheDirectory: root.path, deferPruning: true);
      final lazyUs = clock.elapsedMicroseconds;
      clock.reset();
      await lazy.pruneDisk();
      final pruneUs = clock.elapsedMicroseconds;
      expect(await lazy.getDiskCacheCount(), 2000);
      report('thumbnail_startup', {
        'eagerUs': eagerUs,
        'deferredUs': lazyUs,
        'maintenanceUs': pruneUs,
      });
    },
  );

  test('100000 rows through progressive provider and real panel', () async {
    final cloud = _Pages();
    final container = ProviderContainer(
      overrides: [
        authProvider.overrideWith((_) => WorkspaceTestAuth(cloud)),
        localFileServiceProvider.overrideWithValue(_Local()),
      ],
    );
    addTearDown(container.dispose);
    final panel = container.read(panelProvider(PanelSide.remote));
    cloud.count = 100000;
    final startRss = ProcessInfo.currentRss;
    int? firstMs;
    int? initialRows;
    var publishes = 0;
    final clock = Stopwatch()..start();
    panel.addListener(() {
      if (panel.files?.isNotEmpty == true) {
        firstMs ??= clock.elapsedMilliseconds;
        initialRows ??= panel.files!.length;
        publishes++;
      }
    });
    await panel.refresh();
    clock.stop();
    expect(initialRows, 500);
    expect(panel.files, hasLength(cloud.count));
    expect(panel.hasVerifiedDirectoryListing, isTrue);
    report('panel_listing', {
      'rows': cloud.count,
      'firstRowsMs': firstMs!,
      'publications': publishes,
      'elapsedMs': clock.elapsedMilliseconds,
      'rssDeltaBytes': ProcessInfo.currentRss - startRss,
    });
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('sustained 256 MiB native staged write from bounded chunks', () async {
    const total = 256 * 1024 * 1024;
    final output = File('${root.path}/payload');
    final local = LocalOperationBackend(_Local(), isCurrent: () => true);
    final chunk = Uint8List(64 * 1024);
    final baseline = ProcessInfo.currentRss;
    var peak = baseline;
    var sent = 0;
    Stream<List<int>> data() async* {
      while (sent < total) {
        if (sent % (4 * 1024 * 1024) == 0) {
          final rss = ProcessInfo.currentRss;
          if (rss > peak) peak = rss;
        }
        sent += chunk.length;
        yield chunk;
      }
    }

    final clock = Stopwatch()..start();
    await local.writeFile(output.path, data(), total, replace: false);
    clock.stop();
    expect(await output.length(), total);
    expect(sent, total);
    report('native_staged_write', {
      'bytes': total,
      'elapsedMs': clock.elapsedMilliseconds,
      'sampledPeakRssDeltaBytes': peak - baseline,
    });
  }, timeout: const Timeout(Duration(minutes: 3)));
}
