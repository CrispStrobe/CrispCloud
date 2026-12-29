@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crisp_cloud/models/file_item.dart';
import 'package:crisp_cloud/models/transfer_job.dart';
import 'package:crisp_cloud/providers/transfer_provider.dart';
import 'package:crisp_cloud/services/file_operation_backend.dart';
import 'package:crisp_cloud/services/file_operation_service.dart';
import 'package:crisp_cloud/services/installation_identity.dart';
import 'package:crisp_cloud/services/local_file_service.dart';
import 'package:crisp_cloud/services/transfer_journal.dart';
import 'package:crisp_cloud/services/transfer_journal_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _RecordingDestination extends LocalOperationBackend {
  _RecordingDestination() : super(LocalFileService(), isCurrent: () => true);

  final created = <String>[];

  @override
  Future<void> createDirectory(String path) async {
    created.add(path);
    await super.createDirectory(path);
  }
}

class _GatedLocal extends LocalOperationBackend {
  _GatedLocal() : super(LocalFileService(), isCurrent: () => true);

  final ready = Completer<void>();
  final release = Completer<void>();
  final started = <String>{};

  @override
  Stream<List<int>> readFile(FileItem file) async* {
    await for (final chunk in super.readFile(file)) {
      yield chunk;
      if (started.add(file.path!)) {
        if (started.length == 3) ready.complete();
        await release.future;
      }
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final mode in ['files', 'folders', 'merge', 'skip', 'keep', 'new']) {
    final newDirectory = mode == 'new';
    final merge = mode == 'merge';
    final folders = mode == 'folders' || merge;
    final keepBoth = mode == 'keep';
    final skipExisting = mode == 'skip';
    test(
      switch (mode) {
        'new' => 'local copy creates each missing parent once for three simultaneous streams',
        'merge' => 'local folder merges stream three children and preserve existing files',
        'folders' => 'one local folder selection streams three children before publishing any',
        'keep' => 'local keep both streams three numbered copies without overwriting originals',
        'skip' =>
          'local copy skips existing files between three simultaneous streams',
        _ => 'local pane copy streams three files before publishing any',
      },
      () async {
        SharedPreferences.setMockInitialValues({});
        await InstallationIdentityService.instance.initialize();
        final temp = await Directory.systemTemp.createTemp('crisp-local-copy-');
        addTearDown(() => temp.delete(recursive: true));
        final root = await temp.resolveSymbolicLinks();
        final output = newDirectory
            ? Directory(p.join(root, 'new parent', 'copies'))
            : await Directory(p.join(root, 'copies')).create();
        final source = _GatedLocal();
        final destination = _RecordingDestination();
        expect(source.identity, destination.identity);
        final files = <FileItem>[];
        final retained = <String, String>{};
        for (var i = 0; i < (skipExisting ? 5 : 4); i++) {
          final file = folders
              ? File(p.join(root, 'folder $i', 'sub', 'résumé.bin'))
              : File(p.join(root, 'résumé $i.bin'));
          if (merge) {
            final keep = File(
              p.join(output.path, 'folder $i', 'sub', 'keep.txt'),
            );
            await keep.parent.create(recursive: true);
            await keep.writeAsString('keep $i');
          }
          if (keepBoth || skipExisting && i.isOdd) {
            final name = p.basename(file.path);
            retained[name] = 'keep $i';
            await File(p.join(output.path, name)).writeAsString('keep $i');
          }
          await file.parent.create(recursive: true);
          await file.writeAsBytes(Uint8List(1048577 + i)..[0] = i);
          files.add(
            (await source.stat(folders ? file.parent.parent.path : file.path))!,
          );
        }
        String relativePath(FileItem item) =>
            folders ? p.join(item.name, 'sub', 'résumé.bin') : item.name;
        final plan = await const FileOperationService().prepare(
          files: files,
          source: source,
          destination: destination,
          targetDirectory: output.path,
          options: FileOperationOptions(
            fileConflict: keepBoth
                ? FileConflictPolicy.keepBoth
                : skipExisting
                ? FileConflictPolicy.skip
                : FileConflictPolicy.ask,
            copyMethod: FileCopyMethod.stream,
            verifyContents: true,
          ),
        );
        expect(plan.errors, isEmpty);
        if (newDirectory) {
          expect(await output.parent.exists(), isFalse);
          expect(plan.hasFixedFileTargets, isFalse);
        }
        if (merge) {
          expect(plan.entries.where((e) => e.existing != null), hasLength(8));
          expect(plan.hasIsolatedFolderTargets, isFalse);
        }
        final journal = TransferJournal(MemoryTransferJournalStorage());
        final container = ProviderContainer(
          overrides: [transferJournalProvider.overrideWithValue(journal)],
        );
        addTearDown(() async {
          container.dispose();
          await journal.closeWrites();
        });
        final queue = container.read(transferProvider);
        await queue.setConcurrency(3);
        final run = queue.runFileOperation(
          plan,
          control: FileOperationControl(),
        );
        try {
          await source.ready.future.timeout(const Duration(seconds: 15));
          expect(queue.usedSlots, 3);
          expect(source.started, hasLength(3));
          for (final item in files) {
            if (keepBoth) {
              expect(
                await File(p.join(output.path, item.name)).readAsString(),
                retained[item.name],
              );
              expect(
                await File(
                  p.join(
                    output.path,
                    '${p.basenameWithoutExtension(item.name)} (1).bin',
                  ),
                ).exists(),
                isFalse,
              );
              continue;
            }
            if (retained.containsKey(item.name)) {
              expect(source.started, isNot(contains(item.path)));
              continue;
            }
            expect(
              await File(p.join(output.path, relativePath(item))).exists(),
              isFalse,
            );
          }
        } finally {
          source.release.complete();
          await run;
        }
        expect(
          queue.savedJob(queue.operations.single.id)?.status,
          TransferJobStatus.completed,
        );
        expect(queue.usedSlots, 0);
        if (newDirectory) {
          expect(destination.created, [output.parent.path, output.path]);
        }
        expect(
          await output.list().length,
          keepBoth ? 2 * files.length : files.length,
        );
        if (keepBoth) {
          for (final item in files) {
            final copy = File(
              p.join(
                output.path,
                '${p.basenameWithoutExtension(item.name)} (1).bin',
              ),
            );
            expect(
              await copy.readAsBytes(),
              await File(item.path!).readAsBytes(),
            );
          }
        }
        if (merge) {
          for (var i = 0; i < files.length; i++) {
            final keep = File(
              p.join(output.path, 'folder $i', 'sub', 'keep.txt'),
            );
            expect(await keep.readAsString(), 'keep $i');
          }
        }
        for (final item in files) {
          final relative = relativePath(item);
          expect(
            await File(p.join(output.path, relative)).readAsBytes(),
            retained.containsKey(relative)
                ? retained[relative]!.codeUnits
                : await File(p.join(root, relative)).readAsBytes(),
          );
        }
      },
    );
  }
}
