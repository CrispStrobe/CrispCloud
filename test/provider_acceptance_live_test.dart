@Tags(['live'])
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:crisp_cloud/models/file_item.dart';
import 'package:crisp_cloud/models/transfer_job.dart';
import 'package:crisp_cloud/providers/transfer_provider.dart';
import 'package:crisp_cloud/services/cloud_storage_interface.dart';
import 'package:crisp_cloud/services/external_drop_source.dart';
import 'package:crisp_cloud/services/file_operation_backend.dart';
import 'package:crisp_cloud/services/file_operation_service.dart';
import 'package:crisp_cloud/services/installation_identity.dart';
import 'package:crisp_cloud/services/internxt_client_adapter.dart';
import 'package:crisp_cloud/services/local_file_service.dart';
import 'package:crisp_cloud/services/nextcloud_client_adapter.dart';
import 'package:crisp_cloud/services/nextcloud_config_service.dart';
import 'package:crisp_cloud/services/read_only_operation_backend.dart';
import 'package:crisp_cloud/services/s3_client_adapter.dart';
import 'package:crisp_cloud/services/secure_storage_service.dart';
import 'package:crisp_cloud/services/storage_identity.dart';
import 'package:crisp_cloud/services/transfer_journal.dart';
import 'package:crisp_cloud/services/transfer_journal_storage_io.dart';
import 'package:crisp_cloud/services/transfer_recovery_service.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'mock_server/mock_s3_server.dart';
import 'support/gdrive_fixture.dart';
import 'support/provider_acceptance_config.dart';
import 'support/provider_fixture.dart';
import 'support/s3_fixture.dart';

class _Local extends Fake implements LocalFileService {
  @override
  Future<bool> ensureAccess(String path) async => true;

  @override
  Future<bool> hasAccessToPath(String path) async => true;
}

class _PowerLoss extends StateError {
  _PowerLoss() : super('Fixture interrupted journal writes');
}

/// Retains actual acknowledged checkpoints while dropping writes after the
/// interruption, including the terminal status a graceful stop would save.
class _InterruptibleJournalStorage extends NativeTransferJournalStorage {
  _InterruptibleJournalStorage(File journal) : super(file: () async => journal);

  bool interrupted = false;

  @override
  Future<void> append(String line) {
    if (interrupted) throw _PowerLoss();
    return super.append(line);
  }
}

final _env = Platform.environment;
String _value(String key) => _env['CC_ACCEPTANCE_$key'] ?? '';

String _endpoint(String prefix) => fixtureEndpoint(
  _value('${prefix}_URL'),
  loopback: _value('MODE') == 'loopback',
);

void _registerLogout(CloudStorageClient client, String provider) {
  addTearDown(() => reportFixture('$provider session cleanup', client.logout));
}

typedef _Connect = Future<CloudStorageClient> Function(Directory);

class _ProviderFixture {
  const _ProviderFixture(this.name, this.requires, this.connect);

  final String name;
  final List<String> requires;
  final _Connect connect;

  bool get configured => requires.every((key) => _value(key).isNotEmpty);
}

_ProviderFixture _nextcloud([String prefix = 'NEXTCLOUD']) => _ProviderFixture(
  'Nextcloud',
  ['${prefix}_URL', '${prefix}_USER', '${prefix}_PASSWORD'],
  (root) async {
    final client = NextcloudClientAdapter(
      config: NextcloudConfigService(
        configPath: root.path,
        secureStorage: InMemorySecureStorage(),
      ),
    );
    _registerLogout(client, 'Nextcloud');
    await client.login(
      '${_value('${prefix}_USER')}@${_endpoint(prefix)}',
      _value('${prefix}_PASSWORD'),
    );
    return client;
  },
);

_ProviderFixture _s3([String prefix = 'S3']) => _ProviderFixture(
  'S3',
  ['${prefix}_URL', '${prefix}_BUCKET', '${prefix}_KEY', '${prefix}_SECRET'],
  (root) => connectFixtureS3(
    root,
    endpoint: _endpoint(prefix),
    bucket: _value('${prefix}_BUCKET'),
    key: _value('${prefix}_KEY'),
    secret: _value('${prefix}_SECRET'),
    region: _value('${prefix}_REGION'),
  ),
);

_ProviderFixture _mockS3(MockS3Server mock, int index) => _ProviderFixture(
  'S3',
  [],
  (root) => connectFixtureS3(
    root,
    endpoint: mock.baseUrl,
    bucket: 'fixture-bucket-$index',
    key: 'fixture-user-$index',
    secret: 'fixture-secret',
    region: 'us-east-1',
  ),
);

_ProviderFixture _drive([String prefix = 'GDRIVE']) => _ProviderFixture(
  'Google Drive',
  ['${prefix}_CLIENT_ID', '${prefix}_REFRESH_TOKEN', '${prefix}_EMAIL'],
  (root) => connectFixtureDrive(root, prefix: prefix),
);

_ProviderFixture _internxt([String prefix = 'INTERNXT']) => _ProviderFixture(
  'Internxt',
  ['${prefix}_EMAIL', '${prefix}_PASSWORD'],
  (root) async {
    final client = InternxtClientAdapter.forHost(
      configPath: root.path,
      secureStorage: InMemorySecureStorage(),
    );
    _registerLogout(client, 'Internxt');
    final email = _value('${prefix}_EMAIL');
    if (await client.is2faNeeded(email)) {
      throw StateError('Test account requires interactive sign-in');
    }
    await client.login(email, _value('${prefix}_PASSWORD'));
    return client;
  },
);

class _Sandbox {
  _Sandbox(this.client) : path = '/crispcloud-acceptance-${const Uuid().v4()}';

  final CloudStorageClient client;
  final String path;

  CloudOperationBackend get backend =>
      CloudOperationBackend(client, isCurrent: () => true);

  Future<void> cleanUp() async {
    if (client is S3ClientAdapter) {
      // S3 folders are prefix markers. Delete only the generated subtree,
      // including markers for empty folders and any retained staging objects.
      Future<void> removePrefix(String directory) async {
        for (final item in await backend.list(directory)) {
          final child = item.path!;
          if (!child.startsWith('$directory/')) {
            throw StateError('Cleanup encountered a path outside the fixture');
          }
          if (item.isFolder) {
            await removePrefix(child.replaceFirst(RegExp(r'/+$'), ''));
          } else {
            await client.deletePath(child);
          }
        }
        await client.deletePath('$directory/');
      }

      await removePrefix(path);
      final uploads = await (client as S3ClientAdapter).getInterruptedUploads();
      if (uploads.any(
        (upload) =>
            upload['storageId'] == backend.storageReference.id &&
            upload['key'] is String &&
            (upload['key'] as String).startsWith('${path.substring(1)}/'),
      )) {
        throw const FixtureFailure(
          'Incomplete multipart data remains under the fixture prefix.',
        );
      }
    } else {
      await client.deletePath(path);
    }
    expect(await backend.stat(path), isNull);
  }
}

Future<_Sandbox> _openSandbox(_ProviderFixture fixture, Directory root) async {
  final client = await fixture.connect(await root.createTemp('connection-'));
  expect(client.isAuthenticated, isTrue);
  final sandbox = _Sandbox(client);
  if (await sandbox.backend.stat(sandbox.path) != null) {
    throw const FixtureFailure('Generated fixture path is already occupied.');
  }
  // Register before the request so a lost mkdir reply still gets cleanup.
  addTearDown(
    () =>
        reportFixture('${fixture.name} cleanup for ${sandbox.path}', () async {
          if (client is S3ClientAdapter ||
              await sandbox.backend.stat(sandbox.path) != null) {
            await sandbox.cleanUp();
          }
        }),
  );
  await client.createFolderPath(sandbox.path);
  return sandbox;
}

TransferJournal _journal(Directory root) => TransferJournal(
  NativeTransferJournalStorage(
    file: () async => File('${root.path}/transfers.jsonl'),
  ),
);

ProviderContainer _container(TransferJournal journal) => ProviderContainer(
  overrides: [transferJournalProvider.overrideWithValue(journal)],
);

Future<Directory> _fixtureRoot() async {
  final root = await Directory.systemTemp.createTemp('crisp-acceptance-');
  addTearDown(() => root.delete(recursive: true));
  return root;
}

Future<FileOperationPlan> _plan(
  FileOperationBackend source,
  String path,
  FileOperationBackend destination,
  String directory,
) async {
  final item = await source.stat(path);
  expect(item, isNotNull);
  final plan = await const FileOperationService().prepare(
    files: [item!],
    source: source,
    destination: destination,
    targetDirectory: directory,
    options: const FileOperationOptions(verifyContents: true),
  );
  expect(plan.canExecute, isTrue, reason: plan.errors.join(', '));
  return plan;
}

Future<void> _copy(TransferNotifier queue, FileOperationPlan plan) async {
  await queue.runFileOperation(plan, control: FileOperationControl());
  final job = queue.operations.last;
  expect(
    queue.savedJob(job.id)?.status,
    TransferJobStatus.completed,
    reason: job.errorMessage,
  );
}

Future<void> _roundTrip(
  _ProviderFixture source, {
  _ProviderFixture? destination,
}) async {
  final root = await _fixtureRoot();
  final sourceBox = await _openSandbox(source, root);
  final targetBox = destination == null
      ? sourceBox
      : await _openSandbox(destination, root);
  final tree = await Directory('${root.path}/tree').create();
  await Directory('${tree.path}/nested/empty').create(recursive: true);
  final bytes = _bytes(256 * 1024 + 17);
  await File('${tree.path}/nested/sample.bin').writeAsBytes(bytes);
  final result = await Directory('${root.path}/result').create();
  final local = LocalOperationBackend(_Local(), isCurrent: () => true);
  final journal = _journal(root);
  final container = _container(journal);
  addTearDown(() async {
    container.dispose();
    await journal.closeWrites();
  });
  final queue = container.read(transferProvider);
  await queue.ready;

  final upload = await _plan(
    local,
    tree.path,
    sourceBox.backend,
    sourceBox.path,
  );
  final client = sourceBox.client;
  final capabilities = client.transferCapabilities;
  if (client is S3ClientAdapter &&
      (!capabilities.conditionalCopy || !capabilities.conditionalDelete)) {
    // The safe queue path requires conditional publication. Prove refusal,
    // then seed the fixture with the adapter's bounded multipart upload to
    // exercise queue downloads and S3 as a cross-provider source.
    await queue.runFileOperation(upload, control: FileOperationControl());
    final refused = queue.operations.single;
    expect(queue.savedJob(refused.id)?.status, TransferJobStatus.failed);
    expect(
      refused.errorMessage,
      contains('Exact conditional copy and deletion'),
    );
    final nested = '${sourceBox.path}/tree/nested';
    expect(await sourceBox.backend.stat('$nested/sample.bin'), isNull);
    await client.createFolderPath('$nested/empty');
    await client.uploadStream(
      File('${tree.path}/nested/sample.bin').openRead(),
      bytes.length,
      'sample.bin',
      nested,
    );
  } else {
    await _copy(queue, upload);
  }
  if (destination != null) {
    await _copy(
      queue,
      await _plan(
        sourceBox.backend,
        '${sourceBox.path}/tree',
        targetBox.backend,
        targetBox.path,
      ),
    );
  }
  await _copy(
    queue,
    await _plan(
      targetBox.backend,
      '${targetBox.path}/tree',
      local,
      result.path,
    ),
  );
  expect(
    await File('${result.path}/tree/nested/sample.bin').readAsBytes(),
    bytes,
  );
  expect(await Directory('${result.path}/tree/nested/empty').exists(), isTrue);
}

enum _UploadScenario {
  pane('a pane selection'),
  drop('a native drop'),
  resize('a pane selection when the limit rises from one to three'),
  independentDrops('four independent native drops'),
  folderDrops('four independent folder drops'),
  folderSelection('one drop containing four folders'),
  folderMerge('one drop merging four existing folders'),
  competingBatches('two batches sharing an increase from two to four slots'),
  skipExisting('a selection interleaved with existing files'),
  keepBoth('a selection keeping both versions after a late conflict'),
  missingParent('a selection creating two missing destination levels'),
  limited('a selection sharing one client speed limit');

  const _UploadScenario(this.description);
  final String description;
}

class _StageUploadProbe {
  _StageUploadProbe(
    this.endpoint,
    this.folderName, {
    required this.expectedPeak,
    required this.onBodyHeld,
    required this.folderDrops,
  });

  final Uri endpoint;
  final String folderName;
  final bool folderDrops;
  final int expectedPeak;
  final Future<void> Function(int count) onBodyHeld;
  final _overlap = Completer<void>();
  final bytesByStage = <String, int>{};
  int active = 0;
  int peak = 0;

  bool observes(http.BaseRequest request) {
    final url = request.url;
    final segments = url.pathSegments;
    return request.method == 'PUT' &&
        url.origin == endpoint.origin &&
        segments.length >= (folderDrops ? 3 : 2) &&
        segments[segments.length - (folderDrops ? 3 : 2)] == folderName &&
        segments.last.startsWith('.crisp-transfer-') &&
        segments.last.endsWith('.tmp');
  }

  Stream<List<int>> watch(String path, Stream<List<int>> source) async* {
    var started = false;
    try {
      await for (final chunk in source) {
        final first = !started && chunk.isNotEmpty;
        if (first) {
          started = true;
          active++;
          if (active > peak) peak = active;
        }
        bytesByStage.update(
          path,
          (bytes) => bytes + chunk.length,
          ifAbsent: () => chunk.length,
        );
        final ordinal = bytesByStage.length;
        yield chunk;
        if (first) {
          // Wait after yielding real body data to IOClient. Request setup,
          // journaling and directory checks cannot satisfy this rendezvous.
          await onBodyHeld(ordinal);
          if (ordinal == expectedPeak) _overlap.complete();
          await _overlap.future.timeout(
            const Duration(seconds: 20),
            onTimeout: () => throw const FixtureFailure(
              'Staged Nextcloud bodies did not stream concurrently.',
            ),
          );
        }
      }
    } finally {
      if (started) active--;
    }
  }
}

class _StageObservingClient extends http.BaseClient {
  _StageObservingClient(this.probe);

  final _StageUploadProbe probe;
  final _delegate = IOClient();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _delegate.send(
        probe.observes(request)
            ? _ObservedStageRequest(request, probe)
            : request,
      );

  @override
  void close() => _delegate.close();
}

class _ObservedStageRequest extends http.BaseRequest implements http.Abortable {
  _ObservedStageRequest(this.original, this.probe)
    : super(original.method, original.url) {
    followRedirects = original.followRedirects;
    maxRedirects = original.maxRedirects;
    persistentConnection = original.persistentConnection;
    contentLength = original.contentLength;
    headers.addAll(original.headers);
  }

  final http.BaseRequest original;
  final _StageUploadProbe probe;

  @override
  Future<void>? get abortTrigger {
    final request = original;
    return request is http.Abortable ? request.abortTrigger : null;
  }

  @override
  http.ByteStream finalize() {
    final stream = original.finalize();
    contentLength = original.contentLength;
    headers
      ..clear()
      ..addAll(original.headers);
    super.finalize();
    return http.ByteStream(probe.watch(url.path, stream));
  }
}

// Hold real response bodies after the first chunk reaches a staged writer.
// Recovery can read a source for its digest before that writer starts.
class _DownloadSource extends CloudOperationBackend {
  _DownloadSource(super.client) : super(isCurrent: () => true);

  late FileOperationPlan plan;
  final streaming = <String>{};
  final ready = Completer<void>();
  final release = Completer<void>();

  @override
  Stream<List<int>> readFile(FileItem file) async* {
    final entry = plan.entries.singleWhere((e) => e.source.path == file.path);
    await for (final chunk in super.readFile(file)) {
      yield chunk;
      if (entry.recovery?['stagedPath'] != null && streaming.add(file.name)) {
        if (streaming.length == 3) ready.complete();
        await release.future;
      }
    }
  }
}

Future<void> _parallelDownload(_ProviderFixture fixture, bool reserve) async {
  final root = await _fixtureRoot();
  final sandbox = await _openSandbox(fixture, root);
  final output = await root.createTemp('downloads-');
  final contents = <String, Uint8List>{};
  for (var i = 0; i < 4; i++) {
    final name = 'download-$i.bin';
    final bytes = _bytes(1024 * 1024 + i + 17)..[0] = i;
    await sandbox.client.uploadFile(bytes, name, sandbox.path);
    contents[name] = bytes;
  }
  final source = _DownloadSource(sandbox.client);
  final plan = await const FileOperationService().prepare(
    files: await source.list(sandbox.path),
    source: source,
    destination: LocalOperationBackend(_Local(), isCurrent: () => true),
    targetDirectory: output.path,
    options: FileOperationOptions(verifyContents: true, preallocate: reserve),
  );
  expect(plan.errors, isEmpty);
  expect(plan.entries, hasLength(4));
  source.plan = plan;
  final journal = _journal(root);
  final container = _container(journal);
  addTearDown(() async {
    container.dispose();
    await journal.closeWrites();
  });
  final queue = container.read(transferProvider);
  await queue.setConcurrency(3);
  final run = queue.runFileOperation(plan, control: FileOperationControl());
  try {
    await source.ready.future.timeout(const Duration(seconds: 30));
    expect(queue.usedSlots, 3);
    expect(source.streaming, hasLength(3));
    final stages = await output.list().toList();
    expect(stages, hasLength(3));
    expect(stages, everyElement(isA<Directory>()));
    for (final entry in plan.entries) {
      expect(await File(entry.destination).exists(), isFalse);
      if (!source.streaming.contains(entry.source.name)) continue;
      final stage = File(entry.recovery!['stagedPath'] as String);
      expect(await stage.exists(), isTrue);
      if (reserve) expect(await stage.length(), entry.source.size);
    }
  } finally {
    source.release.complete();
    await run;
  }
  final job = queue.operations.single;
  expect(
    queue.savedJob(job.id)?.status,
    TransferJobStatus.completed,
    reason: job.errorMessage,
  );
  expect(queue.usedSlots, 0);
  expect(source.streaming, unorderedEquals(contents.keys));
  expect(await output.list().length, contents.length);
  for (final entry in plan.entries) {
    expect(
      await File(entry.destination).readAsBytes(),
      contents[entry.source.name],
    );
  }
}

Future<void> _nextcloudParallelUpload(
  _ProviderFixture fixture,
  _UploadScenario scenario,
) async {
  final merge = scenario == _UploadScenario.folderMerge;
  final folderDrops =
      merge ||
      scenario == _UploadScenario.folderDrops ||
      scenario == _UploadScenario.folderSelection;
  final separateDrops =
      scenario == _UploadScenario.folderDrops ||
      scenario == _UploadScenario.independentDrops;
  final competing = scenario == _UploadScenario.competingBatches;
  final dropped =
      scenario == _UploadScenario.drop ||
      folderDrops ||
      separateDrops ||
      competing;
  final endpoint = Uri.parse(_endpoint('NEXTCLOUD'));
  final root = await _fixtureRoot();
  final sandbox = await _openSandbox(fixture, root);
  final local = LocalOperationBackend(_Local(), isCurrent: () => true);
  final sourceFiles = <File>[];
  final contents = <String, Uint8List>{};
  final limited = scenario == _UploadScenario.limited;
  const rate = 4 * 1024 * 1024;
  final keepBoth = scenario == _UploadScenario.keepBoth;
  final skipExisting = scenario == _UploadScenario.skipExisting;
  final retained = <String>{};
  final fileCount = competing
      ? 6
      : skipExisting
      ? 5
      : 4;
  for (var index = 0; index < fileCount; index++) {
    final name = folderDrops
        ? 'folder $index/same name.bin'
        : 'selected-$index.bin';
    final bytes = _bytes(1024 * 1024 + index + 17)..[0] = index;
    if (keepBoth || skipExisting && index.isOdd) {
      retained.add(name);
      final original = Uint8List.fromList([42, index]);
      await sandbox.client.uploadFile(original, name, sandbox.path);
      contents[name] = original;
      if (keepBoth) contents['selected-$index (1).bin'] = bytes;
    } else {
      contents[name] = bytes;
    }
    final file = File('${root.path}/$name');
    if (folderDrops) await file.parent.create();
    await file.writeAsBytes(bytes);
    sourceFiles.add(file);
  }
  final target = sandbox.backend;
  final newDirectory = scenario == _UploadScenario.missingParent;
  final directory = newDirectory
      ? '${sandbox.path}/new parent/copies'
      : sandbox.path;
  if (merge) {
    for (var index = 0; index < fileCount; index++) {
      final folder = '${sandbox.path}/folder $index';
      await sandbox.client.createFolderPath(folder);
      await sandbox.client.uploadFile(
        Uint8List.fromList([index]),
        'keep.bin',
        folder,
      );
    }
  }
  final plans = <FileOperationPlan>[];
  final selections = switch (scenario) {
    _UploadScenario.independentDrops || _UploadScenario.folderDrops => [
      for (final file in sourceFiles) [file],
    ],
    _UploadScenario.competingBatches => [
      sourceFiles.sublist(0, 3),
      sourceFiles.sublist(3),
    ],
    _ => [sourceFiles],
  };
  for (final files in selections) {
    final drop = dropped
        ? await ExternalDropSource.prepare([
            for (final file in files)
              DropItemFile(folderDrops ? file.parent.path : file.path),
          ])
        : null;
    if (drop != null) addTearDown(drop.close);
    final plan = await const FileOperationService().prepare(
      files:
          drop?.files ??
          [for (final file in files) (await local.stat(file.path))!],
      // The pane review wraps dropped files in a read-only account guard.
      source: drop == null
          ? local
          : ReadOnlyOperationBackend(
              drop.backend,
              isAvailable: () => drop.isCurrent,
            ),
      destination: target,
      targetDirectory: directory,
      options: FileOperationOptions(
        verifyContents: true,
        clientBytesPerSecond: limited ? rate : null,
        fileConflict: switch (scenario) {
          _UploadScenario.skipExisting => FileConflictPolicy.skip,
          _UploadScenario.keepBoth => FileConflictPolicy.keepBoth,
          _ => FileConflictPolicy.ask,
        },
      ),
    );
    expect(plan.canExecute, isTrue, reason: plan.errors.join(', '));
    expect(plan.entries, hasLength(files.length * (folderDrops ? 2 : 1)));
    if (merge) {
      expect(
        plan.entries.where((e) => e.existing != null),
        hasLength(fileCount),
      );
      expect(plan.hasIsolatedFolderTargets, isFalse);
    }
    if (selections.length > 1) {
      expect(plan.options.fileConflict, FileConflictPolicy.ask);
    }
    if (newDirectory) {
      expect(await target.stat('${sandbox.path}/new parent'), isNull);
      expect(plan.hasFixedFileTargets, isFalse);
    }
    plans.add(plan);
  }

  if (keepBoth) {
    // Another writer takes the last previewed name after review.
    const taken = 'selected-3 (1).bin';
    expect(plans.single.entries.last.destination, '${sandbox.path}/$taken');
    final late = Uint8List.fromList([7, 8, 9]);
    await sandbox.client.uploadFile(late, taken, sandbox.path);
    retained.add(taken);
    contents['selected-3 (2).bin'] = contents[taken]!;
    contents[taken] = late;
  }

  final journal = _journal(root);
  final container = _container(journal);
  addTearDown(() async {
    container.dispose();
    await journal.closeWrites();
  });
  final queue = container.read(transferProvider);
  final initialLimit = switch (scenario) {
    _UploadScenario.resize => 1,
    _UploadScenario.competingBatches => 2,
    _ => 3,
  };
  if (separateDrops) {
    await queue.ready;
  } else {
    await queue.setConcurrency(initialLimit);
  }
  expect(queue.maxConcurrent, initialLimit);

  final expectedPeak = competing ? 4 : 3;
  final jobIds = <String>[];
  final probe = _StageUploadProbe(
    endpoint,
    newDirectory ? 'copies' : sandbox.path.substring(1),
    expectedPeak: expectedPeak,
    folderDrops: folderDrops,
    onBodyHeld: (count) async {
      if (count == initialLimit && initialLimit < expectedPeak) {
        expect(queue.usedSlots, initialLimit);
        if (competing) expect(jobIds.map(queue.slotsFor), [1, 1]);
        await queue.setConcurrency(expectedPeak);
      }
      if (competing && count == expectedPeak) {
        // Both batches have a third file ready. Neither may claim both
        // new slots while the first two HTTP bodies are still held.
        expect(jobIds.map(queue.slotsFor), [2, 2]);
      }
    },
  );
  final elapsed = Stopwatch()..start();
  await http.runWithClient(() async {
    if (plans.length == 1) {
      await _copy(queue, plans.single);
      return;
    }

    var conflicts = 0;
    final admitted = Completer<void>();
    if (competing) await queue.setQueuePaused(true);
    // Keep independently reviewed drops alive until all jobs settle.
    final runs = Future.wait([
      for (final plan in plans)
        queue.runFileOperation(
          plan,
          control: FileOperationControl(),
          onAdmitted: (job) {
            jobIds.add(job.id);
            if (jobIds.length == plans.length) admitted.complete();
          },
          resolveDetailedConflict: (_, _) async {
            conflicts++;
            fail('An independent drop to a new filename asked for a decision.');
          },
        ),
    ]);
    if (competing) {
      try {
        await admitted.future.timeout(const Duration(seconds: 20));
      } finally {
        await queue.setQueuePaused(false);
        await runs;
      }
    } else {
      await runs;
    }
    expect(conflicts, 0);
    expect(jobIds.toSet(), hasLength(plans.length));
    for (final id in jobIds) {
      final progress = queue.operations.singleWhere((job) => job.id == id);
      expect(
        queue.savedJob(id)?.status,
        TransferJobStatus.completed,
        reason: progress.errorMessage,
      );
    }
  }, () => _StageObservingClient(probe));
  elapsed.stop();
  if (limited) {
    final bytes = contents.values.fold<int>(0, (n, data) => n + data.length);
    expect(
      elapsed.elapsedMicroseconds,
      greaterThanOrEqualTo(bytes * Duration.microsecondsPerSecond ~/ rate),
    );
  }
  expect(probe.peak, expectedPeak);
  expect(probe.active, 0);
  expect(
    probe.bytesByStage.values,
    unorderedEquals([
      for (final entry in contents.entries)
        if (!retained.contains(entry.key)) entry.value.length,
    ]),
  );

  if (skipExisting) {
    expect(
      plans.single.entries
          .where((e) => e.outcome == FileOperationOutcome.skipped)
          .map((e) => e.source.name),
      unorderedEquals(retained),
    );
  }
  if (newDirectory) {
    expect((await target.list(sandbox.path)).single.name, 'new parent');
    expect(
      (await target.list('${sandbox.path}/new parent')).single.name,
      'copies',
    );
  }
  final remote = await target.list(directory);
  if (folderDrops) {
    expect(
      remote.map((item) => item.name),
      unorderedEquals(contents.keys.map((name) => name.split('/').first)),
    );
    for (final folder in remote) {
      expect(folder.isFolder, isTrue);
      final children = await target.list(folder.path!);
      expect(
        children.map((child) => child.name),
        unorderedEquals(['same name.bin', if (merge) 'keep.bin']),
      );
      if (merge) {
        expect(
          await sandbox.client.downloadFileBytes('${folder.path}/keep.bin'),
          [int.parse(folder.name.split(' ').last)],
        );
      }
    }
  } else {
    expect(remote.map((item) => item.name), unorderedEquals(contents.keys));
  }
  for (final entry in contents.entries) {
    expect(
      await sandbox.client.downloadFileBytes('$directory/${entry.key}'),
      entry.value,
      reason: entry.key,
    );
  }
}

Uint8List _bytes(int length) =>
    Uint8List.fromList(List.generate(length, (i) => i % 251));

Future<void> _reopen(
  _ProviderFixture provider, {
  _ProviderFixture? otherAccount,
}) async {
  final root = await _fixtureRoot();
  final sandbox = await _openSandbox(provider, root);
  const name = 'interrupted.bin';
  final bytes = _bytes(1024 * 1024 + 17);
  await sandbox.client.uploadFile(bytes, name, sandbox.path);
  final output = await Directory('${root.path}/out').create();
  final local = LocalOperationBackend(_Local(), isCurrent: () => true);
  final remotePath = '${sandbox.path}/$name';
  final plan = await _plan(sandbox.backend, remotePath, local, output.path);

  final storage = _InterruptibleJournalStorage(
    File('${root.path}/transfers.jsonl'),
  );
  final first = TransferJournal(storage);
  const id = 'interrupted-download';
  try {
    await first.create(id, plan);
    final control = FileOperationControl();
    await expectLater(
      JournaledTransferRunner(first).execute(
        id,
        plan,
        control: control,
        onProgress: (_, written, __) {
          if (written > 0) {
            storage.interrupted = true;
            control.cancel();
          }
        },
      ),
      throwsA(isA<_PowerLoss>()),
    );
    expect(storage.interrupted, isTrue);
  } finally {
    await first.closeWrites();
  }

  final journal = _journal(root);
  final container = _container(journal);
  addTearDown(() async {
    container.dispose();
    await journal.closeWrites();
  });
  final queue = container.read(transferProvider);
  await queue.ready;
  final saved = queue.savedJob(id)!;
  final target = File('${output.path}/$name');
  expect(saved.status, TransferJobStatus.interrupted);
  expect(saved.entries.single.recovery['lastMutationPhase'], 'writing');
  expect(await target.exists(), isFalse);

  Future<TransferRecoveryPreview> review(CloudStorageClient client) =>
      const TransferRecoveryService().prepare(
        saved,
        source: CloudOperationBackend(client, isCurrent: () => true),
        destination: local,
        control: FileOperationControl(),
      );

  if (otherAccount != null) {
    final switched = await otherAccount.connect(
      await root.createTemp('switched-'),
    );
    if (storageReferenceForClient(switched) == saved.source) {
      throw const FixtureFailure(
        'The second connection must identify a different account or S3 bucket.',
      );
    }
    await expectLater(
      review(switched),
      throwsA(
        isA<StateError>().having(
          (failure) => failure.message,
          'message',
          contains('Reconnect the exact original'),
        ),
      ),
    );
    expect(await target.exists(), isFalse);
    expect(queue.savedJob(id)?.status, TransferJobStatus.interrupted);
  }

  final reconnected = await provider.connect(
    await root.createTemp('reconnected-'),
  );
  final preview = await review(reconnected);
  expect(preview.issues, isEmpty);
  await queue.runFileOperation(
    preview.plan,
    recoveryJobId: id,
    control: FileOperationControl(),
  );
  expect(queue.savedJobs.single.status, TransferJobStatus.completed);
  expect(queue.savedJobs.single.id, id);
  expect(await target.readAsBytes(), bytes);
  expect(await output.list().length, 1);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final enabled = _value('MODE') == 'remote' || _value('MODE') == 'loopback';
  if (!enabled) {
    test(
      'provider acceptance is opt-in',
      () => markTestSkipped(
        'Set CC_ACCEPTANCE_MODE=remote or run the loopback runner.',
      ),
    );
    return;
  }
  final loopback = _value('MODE') == 'loopback';
  final mock = MockS3Server();
  final providers = <(_ProviderFixture, _ProviderFixture)>[
    // Use S3 as the source for pairs so compatible endpoints without
    // conditional publication can still exercise cross-provider copies.
    if (loopback)
      (_mockS3(mock, 0), _mockS3(mock, 1))
    else
      (_s3(), _s3('S3_SECOND')),
    (_nextcloud(), _nextcloud('NEXTCLOUD_SECOND')),
    if (!loopback) ...[
      (_drive(), _drive('GDRIVE_SECOND')),
      (_internxt(), _internxt('INTERNXT_SECOND')),
    ],
  ];
  final original = HttpOverrides.current;
  setUpAll(() async {
    if (!loopback) {
      checkRemoteAccounts(
        providers.map((pair) => (pair.$1.requires, pair.$2.requires)),
        _value,
      );
    }
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
    if (loopback) {
      await mock.start();
      mock.createBucket('fixture-bucket-0');
      mock.createBucket('fixture-bucket-1');
    }
    expect(
      (await InstallationIdentityService.instance.initialize()).persistent,
      isTrue,
    );
  });
  tearDownAll(() async {
    await mock.stop();
    HttpOverrides.global = original;
  });
  if (loopback) {
    final fixture = _nextcloud();
    for (final reserve in [false, true]) {
      final mode = reserve ? 'with' : 'without';
      test('Nextcloud parallel downloads $mode disk reservation', () async {
        if (!fixture.configured) {
          fail('Start the authenticated loopback Nextcloud fixture.');
        }
        await reportFixture(
          'Nextcloud parallel downloads',
          () => _parallelDownload(fixture, reserve),
        );
      }, timeout: const Timeout(Duration(minutes: 3)));
    }
    for (final scenario in _UploadScenario.values) {
      test('Nextcloud parallel uploads from ${scenario.description}', () async {
        if (!fixture.configured) {
          fail('Start the authenticated loopback Nextcloud fixture.');
        }
        await reportFixture(
          'Nextcloud parallel staged uploads',
          () => _nextcloudParallelUpload(fixture, scenario),
        );
      }, timeout: const Timeout(Duration(minutes: 5)));
    }
  }
  for (final (fixture, otherAccount) in providers) {
    final skip = fixture.configured
        ? null
        : 'Set ${fixture.requires.map((key) => 'CC_ACCEPTANCE_$key').join(', ')}.';
    Future<void> run(Future<void> Function() work, {String? reason}) async {
      final missing = skip ?? reason;
      if (missing != null) {
        markTestSkipped(missing);
        return;
      }
      await reportFixture(fixture.name, work);
    }

    test(
      '${fixture.name} recursive upload and download',
      () => run(() => _roundTrip(fixture)),
      timeout: const Timeout(Duration(minutes: 5)),
    );
    test(
      '${fixture.name} interrupted download survives a reopened queue',
      () => run(() => _reopen(fixture)),
      timeout: const Timeout(Duration(minutes: 5)),
    );
    test(
      '${fixture.name} reopened queue rejects a different account',
      () => run(
        () => _reopen(fixture, otherAccount: otherAccount),
        reason: otherAccount.configured
            ? null
            : 'A second disposable account is required.',
      ),
      timeout: const Timeout(Duration(minutes: 5)),
    );
  }
  final active = [
    for (final (fixture, _) in providers)
      if (fixture.configured) fixture,
  ];
  for (var i = 0; i < active.length; i++) {
    for (final destination in active.skip(i + 1)) {
      final source = active[i];
      test(
        '${source.name} to ${destination.name} recursive copy',
        () => reportFixture(
          '${source.name} to ${destination.name}',
          () => _roundTrip(source, destination: destination),
        ),
        timeout: const Timeout(Duration(minutes: 5)),
      );
    }
  }
}
