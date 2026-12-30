import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crisp_cloud/services/cloud_storage_interface.dart';
import 'package:crisp_cloud/services/file_operation_backend.dart';
import 'package:crisp_cloud/services/file_operation_service.dart';
import 'package:crisp_cloud/services/installation_identity.dart';
import 'package:crisp_cloud/services/local_file_service.dart';
import 'package:crisp_cloud/services/native_file_primitives.dart';
import 'package:crisp_cloud/services/transfer_journal.dart';
import 'package:crisp_cloud/services/transfer_journal_storage.dart';
import 'package:crisp_cloud/services/transfer_recovery_service.dart';
import 'package:crisp_cloud/models/transfer_job.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('operation listings bypass cached provider directory IDs', () async {
    final client = _FreshCloudClient()..put('/current.txt', 'fresh contents');
    final backend = CloudOperationBackend(client, isCurrent: () => true);
    final file = await backend.stat('/current.txt');
    expect(file?.size, 14);
    expect(client.freshReads, isNotEmpty);
    expect(client.cachedReads, isEmpty);
  });

  test(
    'copy revalidates exact remote source without listing its directory',
    () async {
      final remote = _ExactReadCloudClient()
        ..directories.add('/folder')
        ..put('/folder/item.txt', 'contents');
      final targetClient = _CloudClient();
      final source = CloudOperationBackend(remote, isCurrent: () => true);
      final target = CloudOperationBackend(targetClient, isCurrent: () => true);
      const service = FileOperationService();
      final plan = await service.prepare(
        source: source,
        destination: target,
        files: [(await source.stat('/folder/item.txt'))!],
        targetDirectory: '/target',
      );
      expect(plan.errors, isEmpty);
      remote.freshReads.clear();

      await service.execute(plan, control: FileOperationControl());

      expect(remote.exactReads, ['/folder/item.txt']);
      expect(remote.freshReads, isEmpty);
      expect(targetClient.text('/target/item.txt'), 'contents');
    },
  );

  test(
    'small independent copies borrow one slot and finish both files',
    () async {
      final workspace = await Directory.systemTemp.createTemp('copy-window-');
      addTearDown(() => workspace.delete(recursive: true));
      final originals = [
        await File(p.join(workspace.path, 'a.txt')).writeAsString('a'),
        await File(p.join(workspace.path, 'b.txt')).writeAsString('bb'),
      ];
      final source = LocalOperationBackend(
        LocalFileService(),
        isCurrent: () => true,
      );
      final remote = _ExactReadCloudClient()..directories.add('/target');
      expect(
        CloudOperationBackend(
          remote,
          isCurrent: () => true,
        ).supportsConcurrentWrites,
        isFalse,
      );
      final target = _ConcurrentUploadBackend(remote);
      const service = FileOperationService();
      final plan = await service.prepare(
        source: source,
        destination: target,
        files: [for (final file in originals) (await source.stat(file.path))!],
        targetDirectory: '/target',
        options: const FileOperationOptions(
          fileConflict: FileConflictPolicy.skip,
        ),
      );
      expect(plan.errors, isEmpty);
      final bothStarted = Completer<void>();
      var started = 0;
      var borrowed = 0;
      var released = 0;
      await service.execute(
        plan,
        control: FileOperationControl(),
        tryBorrowCopySlot: () {
          borrowed++;
          return () {
            released++;
          };
        },
        checkpoint: (_, phase) async {
          if (phase != 'creatingParent') return;
          if (++started == 2) bothStarted.complete();
          await bothStarted.future.timeout(const Duration(seconds: 5));
        },
      );
      expect((borrowed, released), (1, 1));
      expect(remote.text('/target/a.txt'), 'a');
      expect(remote.text('/target/b.txt'), 'bb');
      expect(
        plan.entries.map((entry) => entry.outcome),
        everyElement(FileOperationOutcome.copied),
      );
    },
  );

  for (final nested in [false, true]) {
    test(
      'transformed download length drives copy planning (nested: $nested)',
      () async {
        const contents = 'decrypted plaintext';
        final client = _TransformedCloudClient(nested: nested)
          ..put('/plain.txt', contents);
        final source = CloudOperationBackend(client, isCurrent: () => true);
        final targetClient = _CloudClient();
        final destination = CloudOperationBackend(
          targetClient,
          isCurrent: () => true,
        );
        final file = (await source.stat('/plain.txt'))!;
        expect(file.size, utf8.encode(contents).length);
        expect(file.metadata!['size'], utf8.encode(contents).length + 28);
        // Real stream overrides remain usable even when older adapters have not
        // yet advertised their bounded-transfer capability flags.
        expect(source.capabilities.boundedDownload, isFalse);
        final plan = await const FileOperationService().prepare(
          source: source,
          destination: destination,
          files: [file],
          targetDirectory: '/target',
        );
        expect(plan.errors, isEmpty);
        await const FileOperationService().execute(
          plan,
          control: FileOperationControl(),
        );
        expect(plan.entries.single.outcome, FileOperationOutcome.copied);
        expect(targetClient.lastUploadLength, utf8.encode(contents).length);
        expect(targetClient.text('/target/plain.txt'), contents);
      },
    );
  }

  test(
    'invalid exact download lengths stop before transfer planning',
    () async {
      for (final length in [-1, 1.5, '19', double.nan]) {
        final client = _TransformedCloudClient(lengthOverride: length)
          ..put('/plain.txt', 'decrypted plaintext');
        final backend = CloudOperationBackend(client, isCurrent: () => true);
        await expectLater(backend.stat('/plain.txt'), throwsStateError);
        expect(client.uploads, isEmpty);
      }
    },
  );

  test(
    'a restored job reuses its exact opaque multipart staging target',
    () async {
      final original = _ResumableCloudClient('source')
        ..put('/source', 'complete original');
      final cloud = _ResumableCloudClient('destination')..interruptNext = true;
      final source = CloudOperationBackend(original, isCurrent: () => true);
      final target = CloudOperationBackend(cloud, isCurrent: () => true);
      final prepared = await const FileOperationService().prepare(
        source: source,
        destination: target,
        files: [(await source.stat('/source'))!],
        targetDirectory: '/target',
        options: const FileOperationOptions(),
      );
      final store = MemoryTransferJournalStorage();
      final journal = TransferJournal(store);
      await journal.create('multipart', prepared);
      await JournaledTransferRunner(
        journal,
      ).execute('multipart', prepared, control: FileOperationControl());
      final initial = journal.job('multipart')!;
      final stage = initial.entries.single.recovery['stagedPath'] as String;
      expect(initial.entries.single.recovery['multipartUploadPending'], isTrue);
      expect(await target.stat(stage), isNull);
      expect(cloud.pending.keys, [stage]);
      final restored = TransferJournal(store);
      await restored.initialize();
      final preview = await const TransferRecoveryService().prepare(
        restored.job('multipart')!,
        source: source,
        destination: target,
        control: FileOperationControl(),
      );
      expect(preview.issues, isEmpty);
      expect(preview.actions[0], contains('multipart'));
      expect(preview.plan.entries.single.recovery?['resumeUploadPath'], stage);
      await JournaledTransferRunner(
        restored,
      ).execute('multipart', preview.plan, control: FileOperationControl());
      expect(cloud.uploads, [stage, stage]);
      expect(cloud.resumed, [stage]);
      expect(cloud.text('/target/source'), 'complete original');
      expect(restored.job('multipart')!.status, TransferJobStatus.completed);
      expect(cloud.pending, isEmpty);
    },
  );

  test(
    'restart does not silently reattach a previous multipart session',
    () async {
      final original = _ResumableCloudClient('source')
        ..put('/source', 'original');
      final cloud = _ResumableCloudClient('destination')..interruptNext = true;
      final source = CloudOperationBackend(original, isCurrent: () => true);
      final target = CloudOperationBackend(cloud, isCurrent: () => true);
      final prepared = await const FileOperationService().prepare(
        source: source,
        destination: target,
        files: [(await source.stat('/source'))!],
        targetDirectory: '/target',
        options: const FileOperationOptions(),
      );
      final journal = TransferJournal(MemoryTransferJournalStorage());
      await journal.create('multipart', prepared);
      await JournaledTransferRunner(
        journal,
      ).execute('multipart', prepared, control: FileOperationControl());
      final preview = await const TransferRecoveryService().prepare(
        journal.job('multipart')!,
        source: source,
        destination: target,
        control: FileOperationControl(),
        mode: TransferRecoveryMode.restartIncomplete,
      );
      expect(preview.issues, isEmpty);
      expect(preview.plan.entries.single.recovery?['resumeUploadPath'], isNull);
      await JournaledTransferRunner(
        journal,
      ).execute('multipart', preview.plan, control: FileOperationControl());
      expect(cloud.uploads.last, isNot(cloud.uploads.first));
      expect(cloud.resumed, isEmpty);
    },
  );

  test(
    'expired, outside, occupied and malformed saved upload targets are rejected before reading source',
    () async {
      const name = '.crisp-transfer-01234567-89ab-4cde-8f01-23456789abcd.tmp';
      for (final path in [
        '/other/$name',
        '/target/../$name',
        '/target/plain.tmp',
        '/target/$name/child',
        '/target/$name',
      ]) {
        final cloud = _ResumableCloudClient('destination');
        final target = CloudOperationBackend(cloud, isCurrent: () => true);
        var read = false;
        Stream<List<int>> input() async* {
          read = true;
          yield [1];
        }

        if (path != '/target/$name') cloud.pending[path] = 1;
        await expectLater(
          target.writeConfiguredFile(
            '/target/final',
            input(),
            1,
            replace: false,
            resumeUploadPath: path,
          ),
          throwsStateError,
        );
        expect(read, isFalse);
        expect(cloud.uploads, isEmpty);
      }
      final cloud = _ResumableCloudClient('destination')
        ..pending['/target/$name'] = 1;
      cloud.put('/target/$name', 'external');
      final target = CloudOperationBackend(cloud, isCurrent: () => true);
      await expectLater(
        target.writeConfiguredFile(
          '/target/final',
          Stream.value([1]),
          1,
          replace: false,
          resumeUploadPath: '/target/$name',
        ),
        throwsStateError,
      );
      expect(cloud.text('/target/$name'), 'external');
      expect(cloud.uploads, isEmpty);
    },
  );

  group(
    'native transfer storage',
    () {
      late Directory root;
      late LocalOperationBackend backend;
      late bool current;

      setUp(() async {
        root = await Directory.systemTemp.createTemp('crisp_transfer_test_');
        current = true;
        backend = LocalOperationBackend(
          LocalFileService(),
          isCurrent: () => current,
        );
      });

      tearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });

      Future<File> existingFile([String contents = 'original']) async {
        final file = File(p.join(root.path, 'a.txt'));
        await file.writeAsString(contents);
        return file;
      }

      Future<void> expectNoStages() async {
        final entries = await root.list().toList();
        expect(
          entries.where(
            (entry) => p.basename(entry.path).startsWith('.crisp-transfer-'),
          ),
          isEmpty,
        );
      }

      Future<T> duringFinalDestinationProbe<T>(
        String target,
        bool Function() committing,
        void Function() interrupt,
        Future<T> Function() action,
      ) {
        final outer = Zone.current;
        var interrupted = false;
        return IOOverrides.runZoned(
          action,
          fseGetType: (path, followLinks) async {
            final type = await outer.run(
              () => FileSystemEntity.type(path, followLinks: followLinks),
            );
            if (!interrupted && path == target && committing()) {
              interrupted = true;
              interrupt();
            }
            return type;
          },
        );
      }

      for (final revoked in [false, true]) {
        test(
          'guarded publication stops ${revoked ? 'backend revocation' : 'cancellation'} during the final native probe',
          () async {
            final target = File(p.join(root.path, 'recovered.zip'));
            final control = FileOperationControl();
            final phases = <String>[];
            var guardCalls = 0;
            expect(backend.supportsGuardedStagedPublication, isTrue);
            await expectLater(
              duringFinalDestinationProbe(
                target.path,
                () => phases.contains('committing'),
                () {
                  if (revoked) {
                    current = false;
                  } else {
                    control.cancel();
                  }
                },
                () => backend.writeGuardedPreparedFile(
                  target.path,
                  Stream.value(utf8.encode('verified')),
                  8,
                  replace: false,
                  checkpoint: (state) async {
                    phases.add(state['phase'] as String);
                    await control.checkpoint();
                  },
                  canInstall: () {
                    guardCalls++;
                    if (control.isCancelled) {
                      throw const FileOperationCancelled();
                    }
                    return !control.isPaused;
                  },
                ),
              ),
              revoked
                  ? throwsStateError
                  : throwsA(isA<FileOperationCancelled>()),
            );
            expect(guardCalls, revoked ? 0 : 1);
            expect(await target.exists(), isFalse);
            expect(phases, isNot(contains('committed')));
            await expectNoStages();
          },
        );
      }

      test(
        'guarded publication repeats its proof checkpoint after a late pause',
        () async {
          final target = File(p.join(root.path, 'recovered.zip'));
          final control = FileOperationControl();
          final retry = Completer<void>();
          var commitChecks = 0;
          var guardCalls = 0;
          final pending = duringFinalDestinationProbe(
            target.path,
            () => commitChecks == 1,
            control.pause,
            () => backend.writeGuardedPreparedFile(
              target.path,
              Stream.value(utf8.encode('verified')),
              8,
              replace: false,
              checkpoint: (state) async {
                if (state['phase'] == 'committing') {
                  commitChecks++;
                  if (commitChecks == 2) retry.complete();
                }
                await control.checkpoint();
              },
              canInstall: () {
                guardCalls++;
                if (control.isCancelled) {
                  throw const FileOperationCancelled();
                }
                return !control.isPaused;
              },
              verifyStaged: (staged) async {
                expect(await File(staged.path!).readAsString(), 'verified');
              },
            ),
          );
          await retry.future.timeout(const Duration(seconds: 10));
          expect(control.isPaused, isTrue);
          expect(await target.exists(), isFalse);
          expect(guardCalls, 1);
          control.resume();
          await pending;
          expect(commitChecks, 2);
          expect(guardCalls, 2);
          expect(await target.readAsString(), 'verified');
          await expectNoStages();
        },
      );

      test(
        'guarded exclusive installation preserves a concurrent destination',
        () async {
          final target = File(p.join(root.path, 'recovered.zip'));
          var committing = false;
          await expectLater(
            duringFinalDestinationProbe(
              target.path,
              () => committing,
              () => target.writeAsStringSync('concurrent writer'),
              () => backend.writeGuardedPreparedFile(
                target.path,
                Stream.value(utf8.encode('verified')),
                8,
                replace: false,
                checkpoint: (state) async {
                  if (state['phase'] == 'committing') committing = true;
                },
                canInstall: () => true,
              ),
            ),
            throwsA(isA<FileSystemException>()),
          );
          expect(await target.readAsString(), 'concurrent writer');
          await expectNoStages();
        },
      );

      test(
        'guarded installation reaches the filesystem before a queued cancellation',
        () async {
          final target = File(p.join(root.path, 'recovered.zip'));
          final control = FileOperationControl();
          bool? installedBeforeCancellation;
          final phases = <String>[];
          await backend.writeGuardedPreparedFile(
            target.path,
            Stream.value(utf8.encode('verified')),
            8,
            replace: false,
            checkpoint: (state) async {
              phases.add(state['phase'] as String);
            },
            canInstall: () {
              scheduleMicrotask(() {
                installedBeforeCancellation = target.existsSync();
                control.cancel();
              });
              return true;
            },
          );
          expect(installedBeforeCancellation, isTrue);
          expect(control.isCancelled, isTrue);
          expect(phases.last, 'committed');
          expect(await target.readAsString(), 'verified');
          await expectNoStages();
        },
      );

      test(
        'guarded publication rejects replacement before consuming input',
        () async {
          final original = await existingFile();
          var consumed = false;
          Stream<List<int>> input() async* {
            consumed = true;
            yield [1];
          }

          await expectLater(
            backend.writeGuardedPreparedFile(
              original.path,
              input(),
              1,
              replace: true,
              checkpoint: (_) async {},
              canInstall: () => true,
            ),
            throwsUnsupportedError,
          );
          expect(consumed, isFalse);
          expect(await original.readAsString(), 'original');
          await expectNoStages();
        },
      );

      test(
        'stat is unaffected by unrelated siblings disappearing during enumeration',
        () async {
          final requested = await existingFile();
          final outer = Zone.current;
          await IOOverrides.runZoned(
            () async {
              final result = await backend.stat(requested.path);
              expect(result?.size, 8);
              final files = await backend.list(root.path);
              expect(files.map((item) => item.name), ['a.txt']);
            },
            createDirectory: (path) => path == root.path
                ? _DirectoryWithDisappearedChild(root)
                : outer.run(() => Directory(path)),
          );
          expect(await backend.stat(p.join(root.path, 'missing.txt')), isNull);
        },
      );

      test(
        'native stat propagates access errors suppressed by the type lookup',
        () async {
          final denied = p.join(root.path, 'denied.txt');
          final outer = Zone.current;
          await IOOverrides.runZoned(
            () async {
              await expectLater(
                backend.stat(denied),
                throwsA(
                  isA<FileSystemException>().having(
                    (error) => error.osError?.errorCode,
                    'permission error',
                    13,
                  ),
                ),
              );
            },
            createFile: (path) => path == denied
                ? _DeniedResolutionFile(path)
                : outer.run(() => File(path)),
          );
        },
      );

      test(
        'native stat retains dangling link identity without reading its target',
        () async {
          final link = Link(p.join(root.path, 'dangling'));
          await link.create(p.join(root.path, 'missing-target'));
          final item = await backend.stat(link.path);
          expect(item?.isSymlink, isTrue);
          expect(item?.symlinkTarget, p.join(root.path, 'missing-target'));
          expect(item?.size, isNull);
        },
      );

      test(
        'staged verification rejects corruption before replacing the original',
        () async {
          final file = await existingFile();
          final phases = <String>[];
          await expectLater(
            backend.writePreparedFile(
              file.path,
              Stream.value(utf8.encode('new')),
              3,
              replace: true,
              checkpoint: (state) async {
                phases.add(state['phase'] as String);
              },
              verifyStaged: (staged) async {
                expect(staged.path, isNot(file.path));
                expect(await File(staged.path!).readAsString(), 'new');
                expect(await file.readAsString(), 'original');
                throw StateError('Digest mismatch');
              },
            ),
            throwsStateError,
          );
          expect(await file.readAsString(), 'original');
          expect(phases, contains('staging'));
          expect(phases, isNot(contains('committed')));
          await expectNoStages();
        },
      );

      test(
        'allocation requires a size before consuming or staging the source',
        () async {
          final file = await existingFile();
          var consumed = false;
          Stream<List<int>> stream() async* {
            consumed = true;
            yield [1];
          }

          await expectLater(
            backend.writeConfiguredFile(
              file.path,
              stream(),
              null,
              replace: true,
              preallocate: true,
            ),
            throwsUnsupportedError,
          );
          expect(consumed, isFalse);
          expect(await file.readAsString(), 'original');
          await expectNoStages();
        },
      );

      test(
        'short allocated streams never commit their pre-sized zero tail',
        () async {
          final file = await existingFile();
          await expectLater(
            backend.writeConfiguredFile(
              file.path,
              Stream.value(utf8.encode('short')),
              1024,
              replace: true,
              preallocate: true,
            ),
            throwsA(anyOf(isA<StateError>(), isA<UnsupportedError>())),
          );
          expect(await file.readAsString(), 'original');
          await expectNoStages();
        },
      );

      test(
        'allocation happens before streaming and retains exact final bytes',
        () async {
          final file = await existingFile();
          String? stage;
          var read = false;
          Stream<List<int>> stream() async* {
            read = true;
            expect(await File(stage!).length(), 3);
            yield utf8.encode('new');
          }

          try {
            await backend.writeConfiguredFile(
              file.path,
              stream(),
              3,
              replace: true,
              preallocate: true,
              checkpoint: (state) async {
                if (state['phase'] == 'allocating') {
                  stage = state['stagedPath'] as String;
                }
              },
            );
          } on UnsupportedError {
            expect(read, isFalse);
            expect(await file.readAsString(), 'original');
            return;
          }
          expect(read, isTrue);
          expect(await file.readAsString(), 'new');
          await expectNoStages();
        },
      );

      test(
        'native ranges seek directly to the requested byte offset',
        () async {
          final file = await existingFile();
          final item = (await backend.stat(file.path))!;
          int? openedAt;
          final outer = Zone.current;
          await IOOverrides.runZoned(
            () async {
              final bytes = await backend
                  .readRange(item, 5)
                  .expand((chunk) => chunk)
                  .toList();
              expect(utf8.decode(bytes), 'nal');
            },
            createFile: (path) => path == file.path
                ? _ObservedRangeFile(file, (start) => openedAt = start)
                : outer.run(() => File(path)),
          );
          expect(openedAt, 5);
          await expectLater(
            backend.readRange(item, 100).toList(),
            throwsStateError,
          );
        },
      );

      test(
        'native replacement preserves mode without copying old contents into the stage',
        () async {
          if (!supportsNativePermissions) return;
          final file = await existingFile();
          await setNativeFileMode(file.path, 0x1a0); // 0640
          await backend.writeFile(
            file.path,
            Stream.value(utf8.encode('new')),
            3,
            replace: true,
          );
          expect((await file.stat()).mode & 0x1ff, 0x1a0);
          final metadata = await backend.readMetadata(file.path);
          expect(metadata.mode, 0x1a0);
          await backend.writeMetadata(
            file.path,
            const TransferMetadata(mode: 0x1e0),
          ); // 0740
          expect((await file.stat()).mode & 0x1ff, 0x1e0);
        },
      );

      test(
        'a rejected clone verifier retains the original destination',
        () async {
          final target = await existingFile();
          final source = await File(
            p.join(root.path, 'clone-source'),
          ).writeAsString('replacement');
          var verified = false;
          try {
            final cloned = await backend.clonePreparedFile(
              (await backend.stat(source.path))!,
              target.path,
              replace: true,
              verifyStaged: (stage) async {
                verified = true;
                expect(await File(stage.path!).readAsString(), 'replacement');
                throw StateError('Verification refused');
              },
            );
            expect(cloned, isFalse);
            expect(verified, isFalse);
          } on StateError catch (error) {
            expect(error.message, 'Verification refused');
            expect(verified, isTrue);
          }
          expect(await target.readAsString(), 'original');
          expect(await source.readAsString(), 'replacement');
          await expectNoStages();
        },
      );

      test('a stream error never truncates an existing destination', () async {
        final file = await existingFile();
        Stream<List<int>> failingStream() async* {
          yield utf8.encode('part');
          throw StateError('source connection lost');
        }

        await expectLater(
          backend.writeFile(file.path, failingStream(), 20, replace: true),
          throwsStateError,
        );
        expect(await file.readAsString(), 'original');
        await expectNoStages();
      });

      test(
        'an acknowledged journal retains a nonempty interrupted native stage',
        () async {
          SharedPreferences.setMockInitialValues({});
          await InstallationIdentityService.instance.initialize();
          expect(backend.canRecover, isTrue);
          final file = await existingFile();
          String? stage;
          Stream<List<int>> failingStream() async* {
            yield utf8.encode('part');
            throw StateError('source connection lost');
          }

          await expectLater(
            backend.writeConfiguredFile(
              file.path,
              failingStream(),
              20,
              replace: true,
              retainPartialFileOnFailure: true,
              checkpoint: (state) async {
                if (state['phase'] == 'staging') {
                  stage = state['stagedPath'] as String;
                }
              },
            ),
            throwsStateError,
          );
          expect(await file.readAsString(), 'original');
          expect(stage, isNotNull);
          expect(await File(stage!).readAsString(), 'part');
          expect(p.basename(p.dirname(stage!)), startsWith('.crisp-transfer-'));
        },
      );

      test(
        'retention without a durable staging checkpoint does not leave partial files',
        () async {
          final file = await existingFile();
          for (final failCheckpoint in [false, true]) {
            Stream<List<int>> failingStream() async* {
              yield utf8.encode('part');
              throw StateError('source connection lost');
            }

            await expectLater(
              backend.writeConfiguredFile(
                file.path,
                failingStream(),
                20,
                replace: true,
                retainPartialFileOnFailure: true,
                checkpoint: failCheckpoint
                    ? (_) async {
                        throw StateError('journal write failed');
                      }
                    : null,
              ),
              throwsStateError,
            );
            expect(await file.readAsString(), 'original');
            await expectNoStages();
          }
        },
      );

      test(
        'journal retention removes empty and oversized failed stages',
        () async {
          final file = await existingFile();
          for (final bytes in [<int>[], utf8.encode('too long')]) {
            Stream<List<int>> failingStream() async* {
              yield bytes;
              throw StateError('source failed');
            }

            await expectLater(
              backend.writeConfiguredFile(
                file.path,
                failingStream(),
                2,
                replace: true,
                retainPartialFileOnFailure: true,
                checkpoint: (_) async {},
              ),
              throwsStateError,
            );
            expect(await file.readAsString(), 'original');
            await expectNoStages();
          }
        },
      );

      test(
        'a successful journaled write cleans its private staging directory',
        () async {
          final file = await existingFile();
          await backend.writeConfiguredFile(
            file.path,
            Stream.value(utf8.encode('replacement')),
            11,
            replace: true,
            retainPartialFileOnFailure: true,
            checkpoint: (_) async {},
          );
          expect(await file.readAsString(), 'replacement');
          await expectNoStages();
        },
      );

      test(
        'a length mismatch preserves the original and removes staging files',
        () async {
          final file = await existingFile();
          await expectLater(
            backend.writeFile(
              file.path,
              Stream.value(utf8.encode('short')),
              30,
              replace: true,
            ),
            throwsStateError,
          );
          expect(await file.readAsString(), 'original');
          await expectNoStages();
        },
      );

      test(
        'an account/source change during streaming prevents commit',
        () async {
          final file = await existingFile();
          Stream<List<int>> changedSource() async* {
            yield utf8.encode('replacement');
            current = false;
          }

          await expectLater(
            backend.writeFile(file.path, changedSource(), 11, replace: true),
            throwsStateError,
          );
          expect(await file.readAsString(), 'original');
          await expectNoStages();
        },
      );

      test('exclusive creation refuses existing files', () async {
        final file = await existingFile();
        await expectLater(
          backend.writeFile(
            file.path,
            Stream.value([1, 2, 3]),
            3,
            replace: false,
          ),
          throwsA(isA<FileSystemException>()),
        );
        expect(await file.readAsString(), 'original');
        await expectNoStages();
      });

      test(
        'complete staged replacement and new file creation write exact bytes',
        () async {
          final existing = await existingFile();
          final created = File(p.join(root.path, 'new.bin'));
          await backend.writeFile(
            existing.path,
            Stream.fromIterable([
              [0, 1],
              [2, 255],
            ]),
            4,
            replace: true,
          );
          await backend.writeFile(
            created.path,
            Stream.value([5, 6, 7]),
            3,
            replace: false,
          );
          expect(await existing.readAsBytes(), [0, 1, 2, 255]);
          expect(await created.readAsBytes(), [5, 6, 7]);
          await expectNoStages();
        },
      );

      test(
        'symbolic-link destinations and parents cannot redirect a write',
        () async {
          final outside = await Directory(
            p.join(root.path, 'outside'),
          ).create();
          final protected = File(p.join(outside.path, 'keep.txt'));
          await protected.writeAsString('keep');
          final direct = Link(p.join(root.path, 'direct'));
          final parent = Link(p.join(root.path, 'via-link'));
          await direct.create(protected.path);
          await parent.create(outside.path);
          for (final path in [direct.path, p.join(parent.path, 'keep.txt')]) {
            await expectLater(
              backend.writeFile(
                path,
                Stream.value(utf8.encode('overwrite')),
                9,
                replace: true,
              ),
              throwsA(isA<FileSystemException>()),
            );
          }
          expect(await protected.readAsString(), 'keep');
          expect(
            await FileSystemEntity.type(direct.path, followLinks: false),
            FileSystemEntityType.link,
          );
        },
        skip: Platform.isWindows
            ? 'Creating native links requires Windows privileges.'
            : false,
      );

      test(
        'root-level system links (macOS /var, /tmp) do not block writes',
        () async {
          // On macOS the temp root lives under /var -> /private/var.
          final target = p.join(root.path, 'written.txt');
          await backend.writeFile(
            target,
            Stream.value(utf8.encode('ok')),
            2,
            replace: false,
          );
          expect(await File(target).readAsString(), 'ok');
          final viaTmp = Directory('/tmp');
          if (Platform.isMacOS && await FileSystemEntity.isLink(viaTmp.path)) {
            final dir = await viaTmp.createTemp('crisp_root_link_');
            addTearDown(() => dir.delete(recursive: true));
            final file = p.join(dir.path, 'a.txt');
            await backend.writeFile(
              file,
              Stream.value(utf8.encode('tmp')),
              3,
              replace: false,
            );
            expect(await File(file).readAsString(), 'tmp');
          }
        },
        skip: Platform.isWindows ? 'No root-level links on Windows.' : false,
      );

      test(
        'empty-directory cleanup never recursively deletes a populated folder',
        () async {
          final folder = await Directory(p.join(root.path, 'folder')).create();
          final child = File(p.join(folder.path, 'keep.txt'));
          await child.writeAsString('retain');
          await expectLater(
            backend.deleteEmptyDirectory(folder.path),
            throwsA(isA<FileSystemException>()),
          );
          expect(await child.readAsString(), 'retain');
        },
      );

      test(
        'verified native move retains bytes and modification time',
        () async {
          final from = await Directory(p.join(root.path, 'from')).create();
          final to = await Directory(p.join(root.path, 'to')).create();
          final original = File(p.join(from.path, 'a.txt'));
          await original.writeAsString('native transfer payload');
          final modified = DateTime.utc(2024, 3, 4, 5, 6, 7);
          await original.setLastModified(modified);
          final sourceItem = (await backend.stat(original.path))!;
          const service = FileOperationService();
          final plan = await service.prepare(
            files: [sourceItem],
            source: backend,
            destination: backend,
            targetDirectory: to.path,
            options: const FileOperationOptions(
              kind: FileOperationKind.move,
              verifyContents: true,
              preserveModified: true,
            ),
          );
          expect(plan.errors, isEmpty);
          await service.execute(plan, control: FileOperationControl());
          expect(plan.entries.single.outcome, FileOperationOutcome.moved);
          expect(await original.exists(), isFalse);
          final written = File(p.join(to.path, 'a.txt'));
          expect(await written.readAsString(), 'native transfer payload');
          expect(
            (await written.lastModified()).difference(modified).abs(),
            lessThan(const Duration(seconds: 1)),
          );
        },
      );
    },
    skip: !Platform.isLinux && !Platform.isWindows
        ? 'This suite targets the Linux and Windows local filesystem backend.'
        : false,
  );

  group('cloud staged transfers', () {
    late _CloudClient client;
    late CloudOperationBackend backend;
    setUp(() {
      client = _CloudClient();
      backend = CloudOperationBackend(client, isCurrent: () => true);
    });

    test(
      'same-folder publication checks one listing on each side of rename',
      () async {
        final observed = _FreshCloudClient();
        final destination = CloudOperationBackend(
          observed,
          isCurrent: () => true,
        );
        var commitDirectoryReads = 0;
        var preCommitDirectoryReads = 0;
        await destination.writePreparedFile(
          '/target/result.txt',
          Stream.value(utf8.encode('copy')),
          4,
          replace: false,
          checkpoint: (state) async {
            if (state['phase'] == 'staged') observed.freshReads.clear();
            if (state['phase'] == 'committing') {
              preCommitDirectoryReads = observed.freshReads.length;
              observed.freshReads.clear();
            }
            if (state['phase'] == 'committed') {
              commitDirectoryReads = observed.freshReads
                  .where((path) => path == '/target')
                  .length;
            }
          },
        );
        expect(observed.text('/target/result.txt'), 'copy');
        expect(preCommitDirectoryReads, 0);
        expect(commitDirectoryReads, 2);
      },
    );

    test(
      'known transfer metadata: missing stage and commit entries recover',
      () async {
        final observed = _LaggingTransferCloudClient()..hidePublishedReads = 1;
        observed.afterUpload = () => observed.hide(observed.uploads.single, 1);
        final destination = CloudOperationBackend(
          observed,
          isCurrent: () => true,
        );
        await destination.writePreparedFile(
          '/target/result.txt',
          Stream.value(utf8.encode('copy')),
          4,
          replace: false,
          checkpoint: (state) async {
            if (state['phase'] == 'committing') {
              observed.hide(state['stagedPath'] as String, 1);
            }
          },
        );
        expect(observed.text('/target/result.txt'), 'copy');
        expect(observed.hiddenReads, 3);
        expect(observed.renames, hasLength(1));
        expect(observed.uploads, hasLength(1));
      },
    );

    test(
      'known transfer metadata: absence does not authorize a late collision',
      () async {
        final observed = _LaggingTransferCloudClient();
        final destination = CloudOperationBackend(
          observed,
          isCurrent: () => true,
        );
        await expectLater(
          destination.writePreparedFile(
            '/target/result.txt',
            Stream.value(utf8.encode('copy')),
            4,
            replace: false,
            checkpoint: (state) async {
              if (state['phase'] == 'committing') {
                observed.hide(state['stagedPath'] as String, 1);
                observed.afterHiddenRead = () {
                  observed.put('/target/result.txt', 'other');
                };
              }
            },
          ),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              contains('Destination changed while committing'),
            ),
          ),
        );
        expect(observed.text('/target/result.txt'), 'other');
        expect(observed.renames, isEmpty);
      },
    );

    test(
      'known transfer metadata: account change stops re-observation',
      () async {
        final observed = _LaggingTransferCloudClient()..hidePublishedReads = 99;
        final destination = CloudOperationBackend(
          observed,
          isCurrent: () => true,
        );
        observed.afterHiddenRead = () => observed.authenticated = false;
        await expectLater(
          destination.writePreparedFile(
            '/target/result.txt',
            Stream.value(utf8.encode('copy')),
            4,
            replace: false,
          ),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              contains('cloud account changed'),
            ),
          ),
        );
        expect(observed.hiddenReads, 1);
        expect(observed.renames, hasLength(1));
        expect(observed.deleted, isEmpty);
      },
    );

    test(
      'known transfer metadata: persistent absence fails after bounded reads',
      () async {
        final observed = _LaggingTransferCloudClient()..hidePublishedReads = 99;
        final destination = CloudOperationBackend(
          observed,
          isCurrent: () => true,
        );
        await expectLater(
          destination.writePreparedFile(
            '/target/result.txt',
            Stream.value(utf8.encode('copy')),
            4,
            replace: false,
          ),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              contains('missing from directory listing'),
            ),
          ),
        );
        expect(observed.hiddenReads, 4);
        expect(observed.text('/target/result.txt'), 'copy');
        expect(observed.renames, hasLength(1));
        expect(observed.deleted, isEmpty);
      },
    );

    test(
      'known transfer metadata: mismatched destination is not retried',
      () async {
        final observed = _LaggingTransferCloudClient()..replacePublished = true;
        final destination = CloudOperationBackend(
          observed,
          isCurrent: () => true,
        );
        await expectLater(
          destination.writePreparedFile(
            '/target/result.txt',
            Stream.value(utf8.encode('copy')),
            4,
            replace: false,
          ),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              contains('size mismatch'),
            ),
          ),
        );
        expect(observed.publishedReads, 1);
        expect(observed.text('/target/result.txt'), 'different');
        expect(observed.renames, hasLength(1));
        expect(observed.deleted, isEmpty);
      },
    );

    test('publication preserves a file that appears while the upload finishes', () async {
      await expectLater(
        backend.writePreparedFile(
          '/target/result.txt',
          Stream.value(utf8.encode('copy')),
          4,
          replace: true,
          checkpoint: (state) async {
            if (state['phase'] == 'staged') {
              client.put('/target/result.txt', 'concurrent writer');
            }
          },
        ),
        throwsA(isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('Destination changed while committing'),
        )),
      );
      expect(client.text('/target/result.txt'), 'concurrent writer');
      expect(client.renames, isEmpty);
    });

    test('cloud storage cannot fall back from guarded publication', () async {
      var consumed = false;
      Stream<List<int>> input() async* {
        consumed = true;
        yield [1];
      }

      expect(backend.supportsGuardedStagedPublication, isFalse);
      await expectLater(
        backend.writeGuardedPreparedFile(
          '/target/recovered.zip',
          input(),
          1,
          replace: false,
          checkpoint: (_) async {},
          canInstall: () => true,
        ),
        throwsUnsupportedError,
      );
      expect(consumed, isFalse);
      expect(client.uploads, isEmpty);
      expect(client.files, isEmpty);
    });

    test(
      'cloud verification runs before the old destination is backed up',
      () async {
        client.put('/target/a.txt', 'original');
        await expectLater(
          backend.writePreparedFile(
            '/target/a.txt',
            Stream.value(utf8.encode('new')),
            3,
            replace: true,
            verifyStaged: (staged) async {
              expect(staged.path, contains('.crisp-transfer-'));
              expect(client.text('/target/a.txt'), 'original');
              throw StateError('Digest mismatch');
            },
          ),
          throwsStateError,
        );
        expect(client.text('/target/a.txt'), 'original');
        expect(client.renames, isEmpty);
      },
    );

    test('case aliases cannot bypass cloud no-overwrite checks', () async {
      client.put('/target/Photo.txt', 'original');
      expect(
        (await backend.stat('/TARGET/photo.txt'))!.path,
        '/target/Photo.txt',
      );
      await expectLater(
        backend.writeFile(
          '/TARGET/photo.txt',
          Stream.value(utf8.encode('new')),
          3,
          replace: false,
        ),
        throwsStateError,
      );
      expect(client.text('/target/Photo.txt'), 'original');
      expect(client.uploads, isEmpty);
    });

    test(
      'case-ambiguous cloud listings are rejected instead of choosing an item',
      () async {
        client.put('/target/Photo.txt', 'one');
        client.put('/target/photo.txt', 'two');
        await expectLater(
          backend.stat('/target/photo.txt'),
          throwsA(
            isA<StateError>().having(
              (e) => e.toString(),
              'message',
              contains('case-ambiguous'),
            ),
          ),
        );
        expect(client.text('/target/Photo.txt'), 'one');
        expect(client.text('/target/photo.txt'), 'two');
        expect(client.deleted, isEmpty);
      },
    );

    test(
      'an actual cloud destination matching the source blocks move and permits Keep both copy',
      () async {
        client.put('/target/Photo.txt', 'original');
        final source = (await backend.stat('/target/Photo.txt'))!;
        const service = FileOperationService();
        final move = await service.prepare(
          files: [source],
          source: backend,
          destination: backend,
          targetDirectory: '/TARGET',
          options: const FileOperationOptions(
            kind: FileOperationKind.move,
            fileConflict: FileConflictPolicy.replace,
          ),
        );
        expect(move.canExecute, isFalse);
        expect(move.errors.join(), contains('into itself'));
        final copy = await service.prepare(
          files: [source],
          source: backend,
          destination: backend,
          targetDirectory: '/TARGET',
          options: const FileOperationOptions(
            fileConflict: FileConflictPolicy.keepBoth,
          ),
        );
        expect(copy.canExecute, isTrue);
        expect(copy.entries.single.destination, '/target/Photo (1).txt');
        await service.execute(copy, control: FileOperationControl());
        expect(copy.entries.single.outcome, FileOperationOutcome.copied);
        expect(client.text('/target/Photo.txt'), 'original');
        expect(client.text('/target/Photo (1).txt'), 'original');
        expect(client.deleted, isEmpty);
      },
    );

    test(
      'cloud collision reservations keep both case-distinct source rows',
      () async {
        client.directories.addAll(['/one', '/two']);
        client.put('/one/Photo.txt', 'one');
        client.put('/two/photo.txt', 'two');
        final selected = [
          (await backend.stat('/one/Photo.txt'))!,
          (await backend.stat('/two/photo.txt'))!,
        ];
        const service = FileOperationService();
        final collision = await service.prepare(
          files: selected,
          source: backend,
          destination: backend,
          targetDirectory: '/target',
        );
        expect(collision.entries, hasLength(2));
        expect(collision.canExecute, isFalse);
        expect(collision.errors.join(), contains('Several source items'));
        final keepBoth = await service.prepare(
          files: selected,
          source: backend,
          destination: backend,
          targetDirectory: '/target',
          options: const FileOperationOptions(
            fileConflict: FileConflictPolicy.keepBoth,
          ),
        );
        expect(keepBoth.entries, hasLength(2));
        expect(keepBoth.entries.map((entry) => entry.destination), [
          '/target/Photo.txt',
          '/target/photo (1).txt',
        ]);
        await service.execute(keepBoth, control: FileOperationControl());
        expect(
          keepBoth.entries.map((entry) => entry.outcome),
          everyElement(FileOperationOutcome.copied),
        );
        expect(client.text('/target/Photo.txt'), 'one');
        expect(client.text('/target/photo (1).txt'), 'two');
      },
    );

    Future<void> write(String contents, {bool replace = true, int? length}) =>
        backend.writeFile(
          '/target/a.txt',
          Stream.value(utf8.encode(contents)),
          length ?? utf8.encode(contents).length,
          replace: replace,
        );

    test(
      'a backup rename with a lost acknowledgement still reports the recovery file',
      () async {
        client.put('/target/a.txt', 'original');
        client.afterBackup = () {
          throw StateError('Rename acknowledgement lost');
        };
        client.failRestore = true;
        Object? failure;
        try {
          await write('replacement');
        } catch (error) {
          failure = error;
        }
        final backup = client.files.keys.singleWhere(
          (name) => name.contains('/.crisp-replaced-'),
        );
        expect(client.text(backup), 'original');
        expect(failure, isA<StateError>());
        expect(failure.toString(), contains('Rename acknowledgement lost'));
        expect(failure.toString(), contains(backup));
        expect(client.deleted, isNot(contains(backup)));
      },
    );

    test(
      'unknown-length uploads supply the actual length to the provider',
      () async {
        await backend.writeFile(
          '/target/a.txt',
          Stream.fromIterable([
            [1, 2],
            [3, 4, 5],
          ]),
          null,
          replace: false,
        );
        expect(client.lastUploadLength, 5);
        expect(client.files['/target/a.txt'], [1, 2, 3, 4, 5]);
        expect(client.files.keys, ['/target/a.txt']);
      },
    );

    test(
      'replacement uploads under a temporary name before committing',
      () async {
        client.put('/target/a.txt', 'original');
        String? valueDuringUpload;
        client.afterUpload = () {
          valueDuringUpload = client.text('/target/a.txt');
        };
        await write('replacement');
        expect(valueDuringUpload, 'original');
        expect(client.uploads.single, contains('/.crisp-transfer-'));
        expect(client.text('/target/a.txt'), 'replacement');
        expect(client.files.keys, ['/target/a.txt']);
        expect(client.renames, hasLength(2));
        expect(client.renames.first.$1, '/target/a.txt');
        expect(client.renames.first.$2, startsWith('.crisp-replaced-'));
        expect(client.renames.last.$2, 'a.txt');
      },
    );

    test(
      'failed upload preserves existing data and removes the partial stage',
      () async {
        client.put('/target/a.txt', 'original');
        client.failUpload = true;
        await expectLater(write('replacement'), throwsStateError);
        expect(client.text('/target/a.txt'), 'original');
        expect(client.files.keys, ['/target/a.txt']);
        expect(client.renames, isEmpty);
        expect(client.deleted, everyElement(contains('/.crisp-transfer-')));
      },
    );

    test('source stream errors leave the destination unchanged', () async {
      client.put('/target/a.txt', 'original');
      Stream<List<int>> failedRead() async* {
        yield [1, 2, 3];
        throw StateError('read failed');
      }

      await expectLater(
        backend.writeFile('/target/a.txt', failedRead(), 50, replace: true),
        throwsStateError,
      );
      expect(client.text('/target/a.txt'), 'original');
      expect(client.files.keys, ['/target/a.txt']);
    });

    test(
      'length mismatch is rejected before moving the previous destination',
      () async {
        client.put('/target/a.txt', 'original');
        await expectLater(write('short', length: 100), throwsStateError);
        expect(client.text('/target/a.txt'), 'original');
        expect(client.renames, isEmpty);
        expect(client.files.keys, ['/target/a.txt']);
      },
    );

    test(
      'failed commit restores the previous destination from its backup',
      () async {
        client.put('/target/a.txt', 'original');
        client.failCommit = true;
        await expectLater(write('replacement'), throwsStateError);
        expect(client.text('/target/a.txt'), 'original');
        final stage = client.files.keys.singleWhere(
          (path) => path.contains('.crisp-transfer-'),
        );
        expect(client.text(stage), 'replacement');
        expect(client.files.keys, hasLength(2));
        expect(client.renames.last.$1, contains('/.crisp-replaced-'));
        expect(client.renames.last.$2, 'a.txt');
      },
    );

    test(
      'failed restore preserves and reports the original recovery path',
      () async {
        client.put('/target/a.txt', 'original');
        client.failCommit = true;
        client.failRestore = true;
        Object? failure;
        try {
          await write('replacement');
        } catch (error) {
          failure = error;
        }
        expect(failure, isA<StateError>());
        final backup = client.files.keys.singleWhere(
          (name) => name.contains('/.crisp-replaced-'),
        );
        expect(client.text(backup), 'original');
        expect(failure.toString(), contains(backup));
        expect(client.deleted, isNot(contains(backup)));
      },
    );

    test(
      'account changes after backup prevent commit and all cleanup writes',
      () async {
        client.put('/target/a.txt', 'original');
        client.afterBackup = () {
          client.authenticated = false;
        };
        await expectLater(write('replacement'), throwsStateError);
        final backup = client.files.keys.singleWhere(
          (name) => name.contains('/.crisp-replaced-'),
        );
        expect(client.text(backup), 'original');
        expect(client.renames, hasLength(1));
        expect(client.deleted, isEmpty);
        expect(
          client.files.keys.where((name) => name.contains('/.crisp-transfer-')),
          hasLength(1),
        );
      },
    );

    test(
      'a competing destination created during upload is never replaced in no-overwrite mode',
      () async {
        client.afterUpload = () {
          client.put('/target/a.txt', 'concurrent writer');
        };
        await expectLater(write('new data', replace: false), throwsStateError);
        expect(client.text('/target/a.txt'), 'concurrent writer');
        expect(client.renames, isEmpty);
        expect(client.files.keys, ['/target/a.txt']);
      },
    );

    test(
      'failure to remove a recovery backup does not invalidate a completed copy',
      () async {
        client.put('/target/a.txt', 'original');
        client.failBackupDeletion = true;
        await write('replacement');
        expect(client.text('/target/a.txt'), 'replacement');
        final backup = client.files.keys.singleWhere(
          (name) => name.contains('/.crisp-replaced-'),
        );
        expect(client.text(backup), 'original');
      },
    );

    test(
      'cloud source directories are retained when conditional empty deletion is unavailable',
      () async {
        client.directories.add('/target/folder');
        client.put('/target/folder/keep.txt', 'keep');
        await expectLater(
          backend.deleteEmptyDirectory('/target/folder'),
          throwsUnsupportedError,
        );
        expect(client.text('/target/folder/keep.txt'), 'keep');
        expect(client.deleted, isEmpty);
      },
    );
  });

  group('conditional object commit', () {
    late _ExactObjectClient client;
    late CloudOperationBackend backend;
    setUp(() {
      client = _ExactObjectClient();
      backend = CloudOperationBackend(client, isCurrent: () => true);
    });

    Future<void> write({
      bool replace = false,
      Future<void> Function(Map<String, dynamic>)? checkpoint,
    }) => backend.writePreparedFile(
      '/target/a.txt',
      Stream.value(utf8.encode('new')),
      3,
      replace: replace,
      checkpoint: checkpoint,
    );

    test(
      'replacement uses conditional copy and version-specific cleanup throughout',
      () async {
        client.put('/target/a.txt', 'original');
        final checkpoints = <Map<String, dynamic>>[];
        await write(
          replace: true,
          checkpoint: (state) async {
            checkpoints.add(state);
          },
        );
        expect(client.renames, isEmpty);
        expect(client.text('/target/a.txt'), 'new');
        expect(client.files.keys, ['/target/a.txt']);
        expect(client.copies, hasLength(2));
        expect(client.conditionalDeletes, hasLength(3));
        expect(
          checkpoints.map((state) => state['phase']),
          containsAllInOrder([
            'backupCopied',
            'backedUp',
            'commitCopied',
            'committed',
          ]),
        );
        expect(
          checkpoints.firstWhere(
            (state) => state['phase'] == 'commitCopied',
          )['commitCopyVersion'],
          isNotNull,
        );
      },
    );

    test(
      'a target created inside the exact commit is never overwritten',
      () async {
        client.beforeCopy = (source, target) {
          if (target == '/target/a.txt') client.put(target, 'concurrent');
        };
        await expectLater(write(), throwsStateError);
        expect(client.text('/target/a.txt'), 'concurrent');
        expect(client.conditionalDeletes, isEmpty);
        expect(
          client.files.keys.where((path) => path.contains('.crisp-transfer-')),
          hasLength(1),
        );
      },
    );

    test(
      'a changed original is retained after its backup copy completes',
      () async {
        client.put('/target/a.txt', 'original');
        client.beforeConditionalDelete = (path) {
          if (path == '/target/a.txt') client.put(path, 'changed original');
        };
        await expectLater(write(replace: true), throwsStateError);
        expect(client.text('/target/a.txt'), 'changed original');
        final backup = client.files.keys.singleWhere(
          (path) => path.contains('.crisp-replaced-'),
        );
        expect(client.text(backup), 'original');
        expect(client.renames, isEmpty);
      },
    );

    test(
      'a failed copy checkpoint preserves both confirmed copy and original stage',
      () async {
        await expectLater(
          write(
            checkpoint: (state) async {
              if (state['phase'] == 'commitCopied') {
                throw StateError('Journal unavailable');
              }
            },
          ),
          throwsStateError,
        );
        expect(client.text('/target/a.txt'), 'new');
        expect(client.conditionalDeletes, isEmpty);
        final stage = client.files.keys.singleWhere(
          (path) => path.contains('.crisp-transfer-'),
        );
        expect(client.text(stage), 'new');
      },
    );

    test(
      'a lost conditional delete reply reconciles exact destination version',
      () async {
        client.loseDeleteReply = true;
        await write();
        expect(client.text('/target/a.txt'), 'new');
        expect(client.files.keys, ['/target/a.txt']);
      },
    );

    test(
      'a failed commit restores the original through exact conditional primitives',
      () async {
        client.put('/target/a.txt', 'original');
        client.beforeCopy = (source, target) {
          if (source.contains('.crisp-transfer-')) {
            throw StateError('Copy refused');
          }
        };
        await expectLater(write(replace: true), throwsStateError);
        expect(client.text('/target/a.txt'), 'original');
        expect(client.renames, isEmpty);
        expect(
          client.files.keys.where((path) => path.contains('.crisp-replaced-')),
          isEmpty,
        );
      },
    );

    test(
      'unsupported object stores fail before upload or source consumption',
      () async {
        final unsupported = _UnsupportedObjectClient();
        var consumed = false;
        Stream<List<int>> content() async* {
          consumed = true;
          yield [1];
        }

        await expectLater(
          CloudOperationBackend(
            unsupported,
            isCurrent: () => true,
          ).writePreparedFile('/target/a.txt', content(), 1, replace: false),
          throwsUnsupportedError,
        );
        expect(consumed, isFalse);
        expect(unsupported.uploads, isEmpty);
      },
    );
  });
}

class _UnsupportedObjectClient extends _CloudClient
    implements ObjectStorageNamespace {}

class _ExactObjectClient extends _CloudClient
    with CloudTransferOperations
    implements ObjectStorageNamespace {
  final versions = <String, String>{};
  final copies = <(String, String)>[];
  final conditionalDeletes = <(String, String?)>[];
  int nextVersion = 0;
  bool loseDeleteReply = false;
  void Function(String, String)? beforeCopy;
  void Function(String)? beforeConditionalDelete;
  @override
  StorageTransferCapabilities get transferCapabilities =>
      const StorageTransferCapabilities(
        caseSensitivity: StorageCaseSensitivity.sensitive,
        nativeCopy: true,
        noReplaceCopy: true,
        conditionalCopy: true,
        conditionalDelete: true,
      );
  @override
  void put(String path, String text) {
    super.put(path, text);
    versions[path] = '${++nextVersion}';
  }

  @override
  Future<void> uploadStream(
    Stream<List<int>> dataStream,
    int length,
    String fileName,
    String targetPath, {
    Function(int, int)? onProgress,
  }) async {
    await super.uploadStream(
      dataStream,
      length,
      fileName,
      targetPath,
      onProgress: onProgress,
    );
    versions[p.posix.join(targetPath, fileName)] = '${++nextVersion}';
  }

  @override
  Future<Map<String, dynamic>> listPath(String path) async {
    final result = await super.listPath(path);
    for (final file in result['files'] as List) {
      file['eTag'] = versions[p.posix.join(path, file['name'] as String)];
    }
    return result;
  }

  @override
  Future<CloudTransferResult> copyToExact(
    String sourcePath,
    String destinationPath, {
    bool replace = false,
    String? expectedSourceVersion,
    String? expectedDestinationVersion,
    TransferCheckpoint? checkpoint,
    void Function(int, int)? onProgress,
  }) async {
    expect(replace, isFalse);
    beforeCopy?.call(sourcePath, destinationPath);
    if (expectedSourceVersion == null ||
        versions[sourcePath] != expectedSourceVersion ||
        files.containsKey(destinationPath)) {
      throw StateError('Conditional copy refused');
    }
    copies.add((sourcePath, destinationPath));
    files[destinationPath] = Uint8List.fromList(files[sourcePath]!);
    final version = versions[destinationPath] = '${++nextVersion}';
    return CloudTransferResult(
      path: destinationPath,
      version: version,
      size: files[destinationPath]!.length,
    );
  }

  @override
  Future<void> deleteTransferFile(
    String path, {
    String? expectedVersion,
  }) async {
    beforeConditionalDelete?.call(path);
    if (expectedVersion == null || versions[path] != expectedVersion) {
      throw StateError('Conditional delete refused');
    }
    conditionalDeletes.add((path, expectedVersion));
    files.remove(path);
    versions.remove(path);
    if (loseDeleteReply) throw StateError('Delete reply lost');
  }

  @override
  Future<void> renamePath(String path, String newName) async {
    throw StateError('Legacy rename must not be used for object commits');
  }
}

/// Deliberately models destructive streaming uploads. The adapter must stage
/// away from the destination to make this provider behavior safe.
class _CloudClient extends CloudStorageClient {
  final files = <String, Uint8List>{};
  final directories = <String>{'/', '/target'};
  final uploads = <String>[];
  final renames = <(String, String)>[];
  final deleted = <String>[];
  int? lastUploadLength;
  bool authenticated = true;
  bool failUpload = false;
  bool failCommit = false;
  bool failRestore = false;
  bool failBackupDeletion = false;
  FutureOr<void> Function()? afterUpload;
  FutureOr<void> Function()? afterBackup;

  void put(String path, String text) =>
      files[path] = Uint8List.fromList(utf8.encode(text));
  String text(String path) => utf8.decode(files[path]!);

  @override
  String get providerName => 'Fake staged cloud';
  @override
  String get rootPath => '/';
  @override
  bool get isAuthenticated => authenticated;
  @override
  String? get userId => 'test-user';
  @override
  String? get bucketId => null;
  @override
  Future<void> login(
    String email,
    String password, {
    String? twoFactorCode,
  }) async {
    authenticated = true;
  }

  @override
  Future<bool> is2faNeeded(String email) async => false;
  @override
  Future<void> logout() async {
    authenticated = false;
  }

  @override
  Future<Map<String, dynamic>?> resolvePath(String path) async =>
      files.containsKey(path) || directories.contains(path)
      ? {'path': path}
      : null;

  @override
  Future<Map<String, dynamic>> listPath(String path) async {
    if (!directories.contains(path)) {
      throw StateError('Directory missing: $path');
    }
    return {
      'folders': directories
          .where((entry) => entry != path && p.posix.dirname(entry) == path)
          .map((entry) => {'name': p.posix.basename(entry), 'uuid': entry})
          .toList(),
      'files': files.entries
          .where((entry) => p.posix.dirname(entry.key) == path)
          .map(
            (entry) => {
              'name': p.posix.basename(entry.key),
              'uuid': entry.key,
              'size': entry.value.length,
            },
          )
          .toList(),
    };
  }

  @override
  Future<void> createFolderPath(String path) async {
    directories.add(path);
  }

  @override
  Future<void> uploadFile(
    List<int> fileData,
    String fileName,
    String targetPath, {
    Function(int, int)? onProgress,
  }) async {
    files[p.posix.join(targetPath, fileName)] = Uint8List.fromList(fileData);
  }

  @override
  Future<void> uploadStream(
    Stream<List<int>> dataStream,
    int length,
    String fileName,
    String targetPath, {
    Function(int, int)? onProgress,
  }) async {
    lastUploadLength = length;
    final path = p.posix.join(targetPath, fileName);
    uploads.add(path);
    files[path] = Uint8List(0);
    final received = <int>[];
    await for (final chunk in dataStream) {
      received.addAll(chunk);
      files[path] = Uint8List.fromList(received);
      if (failUpload) throw StateError('Upload connection failed');
    }
    await afterUpload?.call();
  }

  @override
  Future<Uint8List> downloadFileBytes(
    String remotePath, {
    Function(int, int)? onProgress,
  }) async => Uint8List.fromList(files[remotePath]!);

  @override
  Stream<List<int>> downloadStream(
    String remotePath, {
    Function(int, int)? onProgress,
  }) async* {
    yield Uint8List.fromList(files[remotePath]!);
  }

  @override
  Future<void> downloadFileByPath(
    String remotePath,
    String localPath, {
    Function(int, int)? onProgress,
  }) async {
    await File(localPath).writeAsBytes(files[remotePath]!);
  }

  @override
  Future<void> renamePath(String path, String newName) async {
    renames.add((path, newName));
    if (failCommit && path.contains('/.crisp-transfer-')) {
      throw StateError('Commit rename failed');
    }
    if (failRestore && path.contains('/.crisp-replaced-')) {
      throw StateError('Recovery rename failed');
    }
    final destination = p.posix.join(p.posix.dirname(path), newName);
    if (files.containsKey(destination) || directories.contains(destination)) {
      throw StateError('Rename would overwrite another item');
    }
    final bytes = files.remove(path);
    if (bytes == null) throw StateError('Missing rename source');
    files[destination] = bytes;
    if (newName.startsWith('.crisp-replaced-')) await afterBackup?.call();
  }

  @override
  Future<void> movePath(String sourcePath, String targetPath) async =>
      throw UnimplementedError();

  @override
  Future<void> deletePath(String path) async {
    deleted.add(path);
    if (failBackupDeletion && path.contains('/.crisp-replaced-')) {
      throw StateError('Recovery backup retained');
    }
    files.remove(path);
    directories.remove(path);
  }
}

// Return an incomplete directory snapshot without changing the backing
// object. This models an observed absence, not an accepted mismatch.
class _LaggingTransferCloudClient extends _CloudClient
    with CloudTransferOperations {
  @override
  StorageTransferCapabilities get transferCapabilities =>
      const StorageTransferCapabilities(retryMissingTransferMetadata: true);

  String? hiddenPath;
  int remainingHiddenReads = 0;
  int hidePublishedReads = 0;
  int hiddenReads = 0;
  int publishedReads = 0;
  bool replacePublished = false;
  String? publishedPath;
  void Function()? afterHiddenRead;

  void hide(String path, int reads) {
    hiddenPath = path;
    remainingHiddenReads = reads;
  }

  @override
  Future<Map<String, dynamic>> listPath(String path) async {
    final result = await super.listPath(path);
    if (publishedPath != null && p.posix.dirname(publishedPath!) == path) {
      publishedReads++;
    }
    final hidden = hiddenPath;
    if (hidden != null &&
        p.posix.dirname(hidden) == path &&
        remainingHiddenReads > 0) {
      (result['files'] as List).removeWhere(
        (file) => file['name'] == p.posix.basename(hidden),
      );
      remainingHiddenReads--;
      hiddenReads++;
      final callback = afterHiddenRead;
      afterHiddenRead = null;
      callback?.call();
    }
    return result;
  }

  @override
  Future<void> renamePath(String path, String newName) async {
    await super.renamePath(path, newName);
    final target = p.posix.join(p.posix.dirname(path), newName);
    if (!path.contains('/.crisp-transfer-')) return;
    publishedPath = target;
    if (hidePublishedReads > 0) hide(target, hidePublishedReads);
    if (replacePublished) put(target, 'different');
  }
}

class _FreshCloudClient extends _CloudClient
    implements FreshCloudDirectoryReader {
  final List<String> freshReads = [];
  final List<String> cachedReads = [];
  @override
  Future<Map<String, dynamic>> listPath(String path) async {
    cachedReads.add(path);
    throw StateError('Stale listing path was used');
  }

  @override
  Future<Map<String, dynamic>> readDirectoryForEdit(String path) {
    freshReads.add(path);
    return super.listPath(path);
  }
}

class _ConcurrentUploadBackend extends CloudOperationBackend {
  _ConcurrentUploadBackend(super.client) : super(isCurrent: () => true);

  @override
  bool get supportsConcurrentWrites => true;
}

class _ExactReadCloudClient extends _FreshCloudClient
    implements CloudExactSourceReader {
  final exactReads = <String>[];

  @override
  String get providerName => 'Fixture with exact source reads';

  @override
  Future<Map<String, dynamic>?> statExactSource(String path) async {
    exactReads.add(path);
    final file = files[path];
    if (file == null) return null;
    return {'uuid': path, 'name': p.posix.basename(path), 'size': file.length};
  }
}

class _TransformedCloudClient extends _FreshCloudClient {
  _TransformedCloudClient({this.nested = false, this.lengthOverride});
  final bool nested;
  final Object? lengthOverride;

  @override
  Future<Map<String, dynamic>> readDirectoryForEdit(String path) async {
    final result = await super.readDirectoryForEdit(path);
    for (final file in result['files'] as List) {
      final downloadSize = lengthOverride ?? file['size'];
      file['size'] = (file['size'] as int) + 28;
      if (nested) {
        file['metadata'] = {'downloadSize': downloadSize};
      } else {
        file['downloadSize'] = downloadSize;
        file['metadata'] = {'downloadSize': 999};
      }
    }
    return result;
  }

  @override
  Future<Uint8List> downloadFileBytes(
    String remotePath, {
    Function(int, int)? onProgress,
  }) => throw UnsupportedError('Only the bounded stream is available.');
}

class _DirectoryWithDisappearedChild extends Fake implements Directory {
  _DirectoryWithDisappearedChild(this.directory);
  final Directory directory;
  @override
  String get path => directory.path;
  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) async* {
    yield File(p.join(path, 'disappeared-sibling'));
    yield* directory.list(recursive: recursive, followLinks: followLinks);
  }
}

class _DeniedResolutionFile extends Fake implements File {
  _DeniedResolutionFile(this.path);
  @override
  final String path;
  @override
  Future<String> resolveSymbolicLinks() async => throw FileSystemException(
    'Permission denied',
    path,
    const OSError('Permission denied', 13),
  );
}

class _ObservedRangeFile extends Fake implements File {
  _ObservedRangeFile(this.file, this.opened);
  final File file;
  final void Function(int?) opened;
  @override
  String get path => file.path;
  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) =>
      file.open(mode: mode);
  @override
  Stream<List<int>> openRead([int? start, int? end]) {
    opened(start);
    return file.openRead(start, end);
  }
}

class _ResumableCloudClient extends _CloudClient with CloudTransferOperations {
  _ResumableCloudClient(this.account);
  final String account;
  final pending = <String, int>{};
  final resumed = <String>[];
  bool interruptNext = false;
  @override
  String get userId => account;
  @override
  StorageTransferCapabilities get transferCapabilities =>
      const StorageTransferCapabilities(
        resumableUpload: true,
        boundedUpload: true,
        boundedDownload: true,
      );
  @override
  Future<bool> hasPendingUpload(String path, {int? length}) async =>
      pending.containsKey(path) && (length == null || pending[path] == length);
  @override
  Future<void> uploadStream(
    Stream<List<int>> dataStream,
    int length,
    String fileName,
    String targetPath, {
    Function(int, int)? onProgress,
  }) async {
    final path = p.posix.join(targetPath, fileName);
    if (interruptNext) {
      interruptNext = false;
      uploads.add(path);
      pending[path] = length;
      await dataStream.first;
      throw StateError(
        'Multipart upload was interrupted before becoming an object.',
      );
    }
    if (pending.remove(path) != null) resumed.add(path);
    await super.uploadStream(
      dataStream,
      length,
      fileName,
      targetPath,
      onProgress: onProgress,
    );
  }
}
