import 'dart:async';
import 'dart:io';

import 'package:crisp_cloud/models/transfer_job.dart';
import 'package:crisp_cloud/providers/transfer_provider.dart';
import 'package:crisp_cloud/services/archive_creation_service.dart';
import 'package:crisp_cloud/services/file_operation_backend.dart';
import 'package:crisp_cloud/services/installation_identity.dart';
import 'package:crisp_cloud/services/local_file_service.dart';
import 'package:crisp_cloud/services/storage_scan_native.dart';
import 'package:crisp_cloud/services/transfer_journal.dart';
import 'package:crisp_cloud/services/transfer_journal_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

const _large = bool.fromEnvironment('CRISP_ZIP_7G');
const _unit = _large ? 1 << 30 : 1 << 20;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await InstallationIdentityService.instance.initialize();
  });
  for (final stored in [false, true]) {
    final mode = stored ? 'stored selection' : 'deflated member';
    test('queued ZIP ${_large ? "7 GiB" : "7 MiB"} $mode', () async {
      final temp = await Directory.systemTemp.createTemp('crisp-zip-');
      addTearDown(() => temp.delete(recursive: true));
      final root = Directory(await temp.resolveSymbolicLinks());
      final backend = LocalOperationBackend(
        LocalFileService(),
        isCurrent: () => true,
      );
      final sizes = stored ? [3 * _unit, 2 * _unit, 2 * _unit] : [7 * _unit];
      for (var index = 0; index < sizes.length; index++) {
        final file = File(p.join(root.path, 'file $index.bin'));
        if (_large && Platform.isWindows) {
          // NTFS otherwise allocates another 7 GiB for these mostly empty
          // inputs alongside the real spool and published ZIP.
          await file.create();
          final sparse = await Process.run('fsutil.exe', [
            'sparse',
            'setflag',
            file.path,
          ]);
          if (sparse.exitCode != 0) {
            stdout.writeln('Sparse files unavailable. Using ordinary files.');
          }
        }
        final out = await file.open(mode: FileMode.write);
        try {
          await out.truncate(sizes[index]);
          for (var at = 0; at < sizes[index]; at += _unit) {
            await out.setPosition(at);
            await out.writeFrom([index + 1, at ~/ _unit + 1]);
          }
          await out.setPosition(sizes[index] - 1);
          await out.writeByte(255 - index);
        } finally {
          await out.close();
        }
      }
      // Use exactly the snapshots supplied by a native pane. Taking another
      // backend snapshot here would hide admission failures before packing.
      final worker = await NativeStorageScanWorker.start();
      final PanelMetadataBatch batch;
      try {
        batch = await worker.readPanelMetadata([
          for (final entity in await root.list().toList())
            (p.basename(entity.path), entity.path),
        ]);
      } finally {
        await worker.close();
      }
      final files = batch.rows.nonNulls.toList();
      expect(files.map((file) => file.size), unorderedEquals(sizes));
      final journal = TransferJournal(MemoryTransferJournalStorage());
      final container = ProviderContainer(
        overrides: [transferJournalProvider.overrideWithValue(journal)],
      );
      addTearDown(() async {
        container.dispose();
        await journal.closeWrites();
      });
      final queue = container.read(transferProvider);
      final job = await queue
          .enqueueArchiveCreation(
            source: backend,
            destination: backend,
            files: files,
            destinationDirectory: root.path,
            options: ArchiveCreationOptions(
              name: 'output.zip',
              compression: stored
                  ? ArchiveCreationCompression.none
                  : ArchiveCreationCompression.normal,
            ),
          )
          .timeout(const Duration(seconds: 30));
      final timer = Stopwatch()..start();
      final started = Completer<void>();
      final completed = <ArchiveCreationPhase, int>{};
      void observe() {
        final progress = job.creationProgress;
        if (progress == null || !progress.isByteProgress) return;
        final phase = progress.phase;
        if (phase == ArchiveCreationPhase.packing &&
            progress.completed > 0 &&
            !started.isCompleted) {
          started.complete();
        }
        if (_large &&
            (completed[phase] ?? -_unit) ~/ _unit !=
                progress.completed ~/ _unit) {
          stdout.writeln(
            '$mode ${phase.name} ${progress.completed}/${progress.total} '
            'after ${timer.elapsedMilliseconds} ms',
          );
        }
        completed[phase] = progress.completed;
      }

      job.addListener(observe);
      observe();
      try {
        await Future.any([started.future, job.completion])
            .timeout(const Duration(seconds: 60));
        expect(job.error, isNull);
        expect(started.isCompleted, isTrue);
        await job.completion;
      } finally {
        job.removeListener(observe);
        if (!job.isSettled) {
          queue.cancelOperation(job.id);
          await job.completion;
        }
      }
      expect(job.error, isNull);
      expect(job.publicationWarning, isNull);
      expect(journal.job(job.id)?.status, TransferJobStatus.completed);
      expect(completed[ArchiveCreationPhase.packing], 7 * _unit);
      final packed = job.result!.bytes;
      expect(completed[ArchiveCreationPhase.verifying], 14 * _unit + packed);
      expect(completed[ArchiveCreationPhase.saving], 7 * _unit + 2 * packed);
      final archive = File(p.join(root.path, 'output.zip'));
      expect(await archive.length(), job.result!.bytes);
      if (stored) expect(job.result!.bytes, greaterThan(7 * _unit));
      expect(
        (await root.list().toList()).map((entry) => p.basename(entry.path)),
        unorderedEquals(['output.zip', ...files.map((file) => file.name)]),
      );
      if (_large) {
        final result = await Process.run(
          Platform.isWindows ? 'python' : 'python3',
          [
            'tool/verify_large_zip.py',
            archive.path,
            stored ? 'stored' : 'deflated',
          ],
        );
        expect(
          result.exitCode,
          0,
          reason: '${result.stdout}\n${result.stderr}',
        );
      }
    }, timeout: const Timeout(Duration(minutes: 55)));
  }
}
