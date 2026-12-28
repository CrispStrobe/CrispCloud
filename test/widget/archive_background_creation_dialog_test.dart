import 'dart:async';
import 'dart:io';

import 'package:crisp_cloud/l10n/app_localizations.dart';
import 'package:crisp_cloud/models/archive_operation.dart';
import 'package:crisp_cloud/models/file_item.dart';
import 'package:crisp_cloud/models/operation_progress.dart';
import 'package:crisp_cloud/providers/transfer_provider.dart';
import 'package:crisp_cloud/services/archive_creation_service.dart';
import 'package:crisp_cloud/services/file_operation_service.dart';
import 'package:crisp_cloud/services/storage_transfer_contract.dart';
import 'package:crisp_cloud/services/transfer_journal.dart';
import 'package:crisp_cloud/services/transfer_journal_storage.dart';
import 'package:crisp_cloud/widgets/archive_creation_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/archive_creation_backend.dart';
import '../support/archive_queue_fixture.dart';

class _NativeCreationBackend extends QueueArchiveBackend {
  _NativeCreationBackend() : super('native');

  @override
  StorageTransferCapabilities get capabilities =>
      const StorageTransferCapabilities(
        boundedDownload: true,
        boundedUpload: true,
      );
}

class _ForegroundService extends ArchiveCreationService {
  FileOperationControl? receivedControl;
  final completed = Completer<ArchiveCreationResult>();

  @override
  Future<ArchiveCreationResult> create({
    required FileOperationBackend source,
    required FileOperationBackend destination,
    required List<FileItem> files,
    required String destinationDirectory,
    required ArchiveCreationOptions options,
    FileOperationControl? control,
    bool background = false,
    String? expectedSourceManifestSha256,
    Future<void> Function(Map<String, dynamic>)? onPublicationCheckpoint,
    bool Function()? isCancelled,
    void Function(ArchiveCreationProgress)? onProgress,
    ArchiveCreationWriter? writer,
  }) {
    receivedControl = control;
    return completed.future;
  }
}

ArchiveOperationHandle<ArchiveCreationResult> _job({
  DateTime Function()? now,
}) => ArchiveOperationHandle(
  id: 'archive_create_widget',
  operation: OperationProgress(
    id: 'archive_create_widget',
    type: OperationType.archive,
    sourcePath: '/input/notes.txt',
    targetPath: '/output/notes.zip',
    fileName: 'notes.zip',
    now: now,
    totalBytes: 0,
  ),
  control: FileOperationControl(),
);

void main() {
  Future<GlobalKey<NavigatorState>> show(
    WidgetTester tester, {
    Future<ArchiveOperationHandle<ArchiveCreationResult>> Function(
      ArchiveCreationOptions,
    )?
    enqueue,
    ArchiveCreationService service = const ArchiveCreationService(),
    ArchiveCreationBackend? storage,
    List<FileItem>? files,
    TransferNotifier? transfers,
    VoidCallback? onCreated,
    String language = 'en',
    double width = 1000,
    double textScale = 1,
  }) async {
    tester.view.physicalSize = Size(width, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final backend =
        storage ??
        (ArchiveCreationBackend()..put('/input/notes.txt', [1, 2, 3]));
    final selection = files ?? [(await backend.stat('/input/notes.txt'))!];
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        locale: Locale(language),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                barrierDismissible: false,
                builder: (_) => ArchiveCreationDialog(
                  source: backend,
                  destination: backend,
                  files: selection,
                  destinationDirectory: '/output',
                  service: service,
                  transfers: transfers,
                  onCreated: onCreated,
                  enqueue: enqueue,
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    return navigator;
  }

  Future<void> tap(WidgetTester tester, String key) async {
    final finder = find.byKey(ValueKey(key));
    await tester.ensureVisible(finder);
    await tester.pump();
    await tester.tap(finder);
    // An active operation deliberately keeps an indeterminate indicator alive.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  final zipGuidance = find.byKey(const ValueKey('archive-create-zip-guidance'));

  testWidgets(
    'large native ZIP estimates space and explains the password limit',
    (tester) async {
      final backend = _NativeCreationBackend()
        ..put('/input/notes.txt', [1])
        ..advertisedSizes['/input/notes.txt'] = 7 << 30;
      await show(tester, storage: backend);

      String guidance() => tester.widget<Text>(zipGuidance).data!;
      expect(guidance(), contains('system temporary drive'));
      expect(guidance(), contains('roughly 7 GiB on each drive'));
      expect(guidance(), contains('14 GiB if they share a drive'));
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey('archive-create-submit')),
            )
            .onPressed,
        isNotNull,
      );

      await tap(tester, 'archive-create-protect');
      expect(guidance(), contains('64 MiB per file or 256 MiB total'));
      expect(guidance(), contains('turn off ZIP password protection'));
      expect(guidance(), isNot(contains('14 GiB')));
      await tap(tester, 'archive-create-protect');
      expect(guidance(), contains('14 GiB if they share a drive'));
    },
  );

  testWidgets('native ZIP guidance formats sizes in the selected language', (
    tester,
  ) async {
    final backend = _NativeCreationBackend()
      ..put('/input/notes.txt', [1])
      ..advertisedSizes['/input/notes.txt'] = 15 << 29;
    await show(tester, storage: backend, language: 'de');

    final guidance = tester.widget<Text>(zipGuidance).data!;
    expect(guidance, contains('temporäre Systemdateien'));
    expect(guidance, contains('7,5 GiB je Laufwerk'));
    expect(guidance, contains('15 GiB'));
  });

  testWidgets('native ZIP explains space for folders with unknown size', (
    tester,
  ) async {
    await show(
      tester,
      storage: _NativeCreationBackend(),
      files: [FileItem(name: 'large', path: '/input/large', isFolder: true)],
    );
    final guidance = tester.widget<Text>(zipGuidance).data!;
    expect(guidance, contains('one copy on each, or two copies'));
    expect(guidance, isNot(contains('GiB')));
  });

  testWidgets('native ZIP gives an actionable warning above its input limit', (
    tester,
  ) async {
    final backend = _NativeCreationBackend()
      ..put('/input/notes.txt', [1])
      ..advertisedSizes['/input/notes.txt'] = (8 << 30) + 1;
    await show(tester, storage: backend);

    final guidance = tester.widget<Text>(zipGuidance).data!;
    expect(guidance, contains('exceed the 8 GiB ZIP input limit'));
    expect(guidance, contains('split large files first'));
  });

  testWidgets('paused queue shows the blocker until the archive starts', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final container = ProviderContainer(
      overrides: [
        transferJournalProvider.overrideWithValue(
          TransferJournal(MemoryTransferJournalStorage()),
        ),
      ],
    );
    final transfers = container.read(transferProvider);
    await transfers.setQueuePaused(true);
    final backend = QueueArchiveBackend('local')..put('/input/notes.txt', [1]);
    final service = GatedArchiveCreation();
    late ArchiveOperationHandle<ArchiveCreationResult> handle;
    await show(
      tester,
      transfers: transfers,
      enqueue: (options) async =>
          handle = await transfers.enqueueArchiveCreation(
            source: backend,
            destination: backend,
            files: [(await backend.stat('/input/notes.txt'))!],
            destinationDirectory: '/output',
            options: options,
            service: service,
          ),
    );
    await tap(tester, 'archive-create-submit');
    expect(find.text('Queue paused'), findsOneWidget);
    expect(find.text('Scanning selection…'), findsNothing);
    expect(service.calls, 0);
    await tester.ensureVisible(find.text('Resume queue'));
    await tester.pump();
    await tester.tap(find.text('Resume queue'));
    await tester.pump();
    expect(service.calls, 1);
    expect(find.text('Scanning selection…'), findsOneWidget);
    handle.creationProgress = const ArchiveCreationProgress(
      ArchiveCreationPhase.packing,
      1 << 30,
      7 << 30,
      'notes.txt',
      isByteProgress: true,
    );
    handle.update();
    await tester.pump();
    expect(find.text('1.0 GB / 7.0 GB'), findsOneWidget);
    expect(find.text('14%'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Destination: /output/notes.zip'), findsOneWidget);
    await tap(tester, 'archive-create-stop');
    expect(handle.control.isCancelled, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    // Dispose the queue's bandwidth sampler before the fake clock checks
    // for timers left behind by the test.
    container.dispose();
    expect(backend.writes, isEmpty);
  });

  testWidgets('background closes only after durable admission and detaches', (
    tester,
  ) async {
    final accepted = Completer<ArchiveOperationHandle<ArchiveCreationResult>>();
    final requests = <ArchiveCreationOptions>[];
    final job = _job();
    await show(
      tester,
      enqueue: (options) {
        requests.add(options);
        return accepted.future;
      },
    );
    await tap(tester, 'archive-create-background');
    expect(requests, hasLength(1));
    expect(requests.single.name, 'notes.zip');
    expect(find.byType(ArchiveCreationDialog), findsOneWidget);
    expect(find.text('Queueing archive…'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('archive-create-background')),
      findsNothing,
    );

    accepted.complete(job);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(ArchiveCreationDialog), findsNothing);
    expect(job.control.isCancelled, isFalse);
    job.creationProgress = const ArchiveCreationProgress(
      ArchiveCreationPhase.verifying,
      3,
      3,
      '/input/notes.txt',
    );
    job.update();
    job.settle(
      result: const ArchiveCreationResult('/output/notes.zip', 1, 120),
    );
    await job.completion;
    await tester.pump();
    expect(job.result!.path, '/output/notes.zip');
    expect(tester.takeException(), isNull);
  });

  for (final (condition, code, hint) in [
    (
      'disk full',
      Platform.isWindows ? 112 : 28,
      'temporary drive and the destination',
    ),
    (
      'file too large',
      Platform.isWindows ? 223 : 27,
      'drive that supports large files',
    ),
  ]) {
    testWidgets('$condition errors show the failing path above the form', (
      tester,
    ) async {
      final service = _ForegroundService();
      await show(tester, service: service, width: 420);
      await tap(tester, 'archive-create-submit');
      service.completed.completeError(
        FileSystemException(
          'write',
          '/scratch/output',
          OSError(condition, code),
        ),
      );
      await tester.pumpAndSettle();
      final error = find.byKey(const ValueKey('archive-create-error'));
      expect(tester.widget<Text>(error).data, contains(hint));
      expect(tester.widget<Text>(error).data, contains('/scratch/output'));
      expect(
        tester.getTopLeft(error).dy,
        lessThan(tester.getTopLeft(find.text('Selected items: 1')).dy),
      );
    });
  }

  testWidgets('failed admission leaves the reviewed dialog open', (
    tester,
  ) async {
    await show(
      tester,
      enqueue: (_) async => throw StateError('Journal unavailable'),
    );
    await tap(tester, 'archive-create-background');
    expect(find.byType(ArchiveCreationDialog), findsOneWidget);
    expect(find.textContaining('Journal unavailable'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('archive-create-background')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('archive-create-stop')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'foreground queue observer pauses resumes and stops the same job',
    (tester) async {
      final job = _job();
      var admissions = 0;
      await show(
        tester,
        enqueue: (_) async {
          admissions++;
          return job;
        },
      );
      await tap(tester, 'archive-create-submit');
      expect(admissions, 1);
      job.creationProgress = const ArchiveCreationProgress(
        ArchiveCreationPhase.packing,
        1,
        4,
        '/input/notes.txt',
      );
      job.update();
      await tester.pump();
      expect(find.text('Packing…'), findsOneWidget);
      await tap(tester, 'archive-create-pause');
      expect(job.control.isPaused, isTrue);
      expect(find.text('Paused'), findsOneWidget);
      expect(find.text('Resume'), findsOneWidget);
      await tap(tester, 'archive-create-pause');
      expect(job.control.isPaused, isFalse);
      await tap(tester, 'archive-create-pause');
      await tap(tester, 'archive-create-stop');
      expect(job.control.isCancelled, isTrue);
      expect(job.control.isPaused, isFalse);
      expect(find.text('Cancelling…'), findsOneWidget);
      job.settle(
        error: const ArchiveCreationException(ArchiveCreationError.cancelled),
      );
      await tester.pump();
      expect(
        find.text('Archive creation cancelled. No archive was published.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('shows speed and time remaining only for the running phase', (
    tester,
  ) async {
    var now = DateTime.utc(2026);
    final job = _job(now: () => now);
    await show(tester, enqueue: (_) async => job, width: 420);
    await tap(tester, 'archive-create-submit');
    job.operation
      ..totalBytes = 10 << 20
      ..updateProgress(0);
    now = now.add(const Duration(seconds: 1));
    job.operation.updateProgress(2 << 20);
    job.creationProgress = const ArchiveCreationProgress(
      ArchiveCreationPhase.verifying,
      2 << 20,
      10 << 20,
      'notes.txt',
      isByteProgress: true,
    );
    job.update();
    await tester.pump();
    expect(find.text('20%'), findsOneWidget);
    expect(find.text('2.0 MB/s'), findsOneWidget);
    expect(find.text('About 4s left in this step'), findsOneWidget);
    await tap(tester, 'archive-create-pause');
    expect(find.text('20%'), findsOneWidget);
    expect(find.text('2.0 MB/s'), findsNothing);
    expect(find.text('About 4s left in this step'), findsNothing);
    job.settle(error: const FileOperationCancelled());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('sending a paused job to background does not resume or stop it', (
    tester,
  ) async {
    final job = _job();
    await show(tester, enqueue: (_) async => job);
    await tap(tester, 'archive-create-submit');
    await tap(tester, 'archive-create-pause');
    await tap(tester, 'archive-create-background-running');
    expect(find.byType(ArchiveCreationDialog), findsNothing);
    expect(job.control.isPaused, isTrue);
    expect(job.control.isCancelled, isFalse);
    job.control.cancel();
    job.settle(error: const FileOperationCancelled());
    await job.completion;
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'external route removal during admission preserves accepted work',
    (tester) async {
      final accepted =
          Completer<ArchiveOperationHandle<ArchiveCreationResult>>();
      final job = _job();
      final navigator = await show(tester, enqueue: (_) => accepted.future);
      await tap(tester, 'archive-create-background');
      navigator.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      accepted.complete(job);
      await tester.pump();
      expect(find.byType(ArchiveCreationDialog), findsNothing);
      expect(job.control.isCancelled, isFalse);
      job.settle(
        result: const ArchiveCreationResult('/output/notes.zip', 1, 120),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('successful publication keeps success when cleanup warns', (
    tester,
  ) async {
    final job = _job();
    await show(tester, enqueue: (_) async => job);
    await tap(tester, 'archive-create-submit');
    job.settle(
      result: const ArchiveCreationResult('/output/notes.zip', 1, 120),
      publicationWarning: 'Review saved publication details',
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('archive-create-success')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('archive-create-warning')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('archive-create-error')), findsNothing);
    expect(find.byKey(const ValueKey('archive-create-submit')), findsNothing);
  });

  testWidgets('standalone foreground owner cancels on disposal', (
    tester,
  ) async {
    final service = _ForegroundService();
    final navigator = await show(tester, service: service);
    expect(
      find.byKey(const ValueKey('archive-create-background')),
      findsNothing,
    );
    await tap(tester, 'archive-create-submit');
    expect(service.receivedControl, isNotNull);
    await tap(tester, 'archive-create-pause');
    expect(service.receivedControl!.isPaused, isTrue);
    navigator.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(service.receivedControl!.isCancelled, isTrue);
    service.completed.completeError(const FileOperationCancelled());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a standalone completion observer cannot undo successful creation',
    (tester) async {
      final service = _ForegroundService();
      await show(
        tester,
        service: service,
        onCreated: () =>
            throw StateError('Could not refresh the original view'),
      );
      await tap(tester, 'archive-create-submit');
      service.completed.complete(
        const ArchiveCreationResult('/output/notes.zip', 1, 120),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('archive-create-success')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('archive-create-warning')),
        findsOneWidget,
      );
      expect(
        find.textContaining('Could not refresh the original view'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('archive-create-error')), findsNothing);
      expect(find.byKey(const ValueKey('archive-create-submit')), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.byKey(const ValueKey('archive-create-stop')), findsNothing);
      expect(find.widgetWithText(TextButton, 'Close'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final language in [
    'en',
    'de',
    'fr',
    'es',
    'pt',
    'zh',
    'ja',
    'ko',
    'ar',
  ]) {
    testWidgets('$language background controls fit narrow large text', (
      tester,
    ) async {
      final job = _job();
      await show(
        tester,
        enqueue: (_) async => job,
        language: language,
        width: 320,
        textScale: 1.8,
      );
      expect(
        find.byKey(const ValueKey('archive-create-background')),
        findsOneWidget,
      );
      await tap(tester, 'archive-create-submit');
      await tap(tester, 'archive-create-pause');
      expect(job.control.isPaused, isTrue);
      await tap(tester, 'archive-create-background-running');
      expect(find.byType(ArchiveCreationDialog), findsNothing);
      expect(job.control.isCancelled, isFalse);
      job.control.cancel();
      job.settle(error: const FileOperationCancelled());
      expect(tester.takeException(), isNull);
    });
  }
}
