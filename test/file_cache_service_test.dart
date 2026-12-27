// test/file_cache_service_test.dart
//
// CacheEntry serialization. Real service and disk tests live in file_cache_persistence_test.dart.

import 'package:flutter_test/flutter_test.dart';

import 'package:crisp_cloud/services/file_cache_service.dart';

void main() {
  // ---------------------------------------------------------------------------
  // CacheEntry model (supplement existing tests in infrastructure_test.dart)
  // ---------------------------------------------------------------------------
  group('CacheEntry (extended)', () {
    test('fromJson handles all fields', () {
      final entry = CacheEntry.fromJson({
        'remotePath': '/photos/vacation.jpg',
        'provider': 'onedrive',
        'sizeBytes': 5242880,
        'cachedAt': '2026-03-01T10:00:00.000',
        'lastAccessed': '2026-03-15T14:30:00.000',
        'localFileName': 'abc123def456',
      });
      expect(entry.remotePath, '/photos/vacation.jpg');
      expect(entry.provider, 'onedrive');
      expect(entry.sizeBytes, 5242880);
      expect(entry.cachedAt, DateTime(2026, 3, 1, 10, 0));
      expect(entry.lastAccessed, DateTime(2026, 3, 15, 14, 30));
      expect(entry.localFileName, 'abc123def456');
    });

    test('toJson and fromJson preserve lastAccessed mutation', () {
      final entry = CacheEntry(
        remotePath: '/x',
        provider: 'p',
        sizeBytes: 100,
        cachedAt: DateTime(2026, 1, 1),
        lastAccessed: DateTime(2026, 1, 1),
        localFileName: 'f',
      );
      // Mutate lastAccessed
      entry.lastAccessed = DateTime(2026, 6, 15);
      final json = entry.toJson();
      final restored = CacheEntry.fromJson(json);
      expect(restored.lastAccessed, DateTime(2026, 6, 15));
    });
  });
}
