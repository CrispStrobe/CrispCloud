import 'dart:io';

import 'package:crisp_cloud/services/gdrive_client_adapter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

import 'gdrive_fixture.dart';
import 'provider_acceptance_config.dart';
import 'provider_fixture.dart';

String _setting(String key) =>
    Platform.environment['CC_ACCEPTANCE_GDRIVE_$key'] ?? '';

void registerDriveEnhancements() {
  const credentialFields = ['CLIENT_ID', 'REFRESH_TOKEN', 'EMAIL'];
  const driveIdField = 'SHARED_DRIVE_ID';
  const rootFileIdField = 'SHARED_ROOT_FILE_ID';

  void driveTest(
    String description,
    Future<void> Function(GDriveClientAdapter) action, {
    List<String> fixtures = const [],
  }) {
    test(description, () async {
      if (Platform.environment['CC_ACCEPTANCE_MODE'] != 'remote') {
        markTestSkipped(
          'Set CC_ACCEPTANCE_MODE=remote for hosted Drive tests.',
        );
        return;
      }
      final missing = [
        for (final field in [...credentialFields, ...fixtures])
          if (_setting(field).isEmpty) 'CC_ACCEPTANCE_GDRIVE_$field',
      ];
      if (missing.isNotEmpty) {
        markTestSkipped('Configure ${missing.join(', ')}.');
        return;
      }
      await reportFixture('Google Drive $description', () async {
        final root = await Directory.systemTemp.createTemp('crisp-drive-live-');
        try {
          final adapter = await connectFixtureDrive(root);
          await action(adapter);
        } finally {
          await root.delete(recursive: true);
        }
      });
    }, timeout: const Timeout(Duration(minutes: 2)));
  }

  group('Google Drive enhancements — live', () {
    driveTest('listSharedDrives identifies the designated drive', (
      adapter,
    ) async {
      final drives = await adapter.listSharedDrives();
      final designated = drives
          .where((drive) => drive['id'] == _setting(driveIdField))
          .toList();
      if (designated.length != 1 || designated.single['name']!.isEmpty) {
        throw const FixtureFailure(
          'The designated shared drive was not listed with a name.',
        );
      }
    }, fixtures: [driveIdField]);

    driveTest('listSharedDrivePath returns the designated root file', (
      adapter,
    ) async {
      final result = await adapter.listSharedDrivePath(
        _setting(driveIdField),
        '/',
      );
      final files = (result['files'] as List).cast<Map<String, dynamic>>();
      final designated = files
          .where((file) => file['uuid'] == _setting(rootFileIdField))
          .toList();
      if (designated.length != 1 ||
          (designated.single['name'] as String).isEmpty) {
        throw const FixtureFailure(
          'The designated file was not listed in the shared drive root.',
        );
      }
      expect(result['folders'], isA<List>());
    }, fixtures: [driveIdField, rootFileIdField]);

    driveTest('listStarredFiles returns the starred fixture', (adapter) async {
      await _withOwnFile(adapter, (id) async {
        await adapter.setStarred(id, true);
        final item = (await _waitForStarred(adapter, id, true))!;
        expect(item, containsPair('name', _fileName));
        expect(item, containsPair('type', 'file'));
        await adapter.setStarred(id, false);
      });
    });

    driveTest('setStarred toggles the fixture on and off', (adapter) async {
      await _withOwnFile(adapter, (id) async {
        await _waitForStarred(adapter, id, false);
        await adapter.setStarred(id, true);
        await _waitForStarred(adapter, id, true);
        await adapter.setStarred(id, false);
        await _waitForStarred(adapter, id, false);
      });
    });
  });
}

const _fileName = 'star-probe.txt';

Future<void> _withOwnFile(
  GDriveClientAdapter adapter,
  Future<void> Function(String id) run,
) async {
  final folder = '/crispcloud-drive-probe-${const Uuid().v4()}';
  if (await adapter.resolvePath(folder) != null) {
    throw const FixtureFailure('The generated probe folder is already in use.');
  }
  try {
    await adapter.createFolderPath(folder);
    await adapter.uploadFile(
      'disposable star probe'.codeUnits,
      _fileName,
      folder,
    );
    await run(await _lookupOwnFile(adapter, folder));
  } finally {
    try {
      if (await adapter.resolvePath(folder) != null) {
        await adapter.deletePath(folder);
        if (await adapter.resolvePath(folder) != null) {
          throw const FixtureFailure('The probe folder is still active.');
        }
      }
    } catch (error, stack) {
      Error.throwWithStackTrace(
        FixtureFailure(
          'Google Drive cleanup failed for generated fixture $folder.',
        ),
        stack,
      );
    }
  }
}

Future<String> _lookupOwnFile(
  GDriveClientAdapter adapter,
  String folder,
) async {
  final timer = Stopwatch()..start();
  while (true) {
    final listing = await adapter.readDirectoryForEdit(folder);
    final matches = (listing['files'] as List)
        .cast<Map<String, dynamic>>()
        .where((file) => file['name'] == _fileName)
        .toList();
    if (matches.length == 1) return matches.single['uuid'] as String;
    if (matches.length > 1 || timer.elapsed >= const Duration(seconds: 15)) {
      throw const FixtureFailure(
        'The generated star probe was not uniquely identified.',
      );
    }
    await Future<void>.delayed(const Duration(seconds: 1));
  }
}

Future<Map<String, dynamic>?> _waitForStarred(
  GDriveClientAdapter adapter,
  String id,
  bool expected,
) async {
  final timer = Stopwatch()..start();
  while (true) {
    final results = await adapter.listStarredFiles();
    final own = results.where((item) => item['uuid'] == id).singleOrNull;
    if ((own != null) == expected) return own;
    if (timer.elapsed >= const Duration(seconds: 15)) {
      throw const FixtureFailure(
        'Starred listing did not reflect the expected fixture state.',
      );
    }
    await Future<void>.delayed(const Duration(seconds: 1));
  }
}
