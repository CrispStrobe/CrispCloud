import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show NumberFormat;
import 'package:path/path.dart' as p;

import '../services/distribution_capabilities.dart';
import '../l10n/archive_creation_strings.dart';
import '../l10n/archive_job_strings.dart';
import '../l10n/archive_external_packer_strings.dart';
import '../l10n/commander_strings.dart';
import '../models/archive_operation.dart';
import '../models/file_item.dart';
import '../models/panel_side.dart';
import '../providers/providers.dart';
import '../services/archive_creation_service.dart';
import '../services/archive_creation_batch.dart';
import '../services/archive_service.dart';
import '../services/archive_types.dart';
import 'archive_external_packer_dialog.dart';
import 'archive_jobs_dialog.dart';
import 'archive_zip_space.dart';
import '../services/file_operation_backend.dart';
import '../services/file_operation_service.dart';
import '../services/panel_source_service.dart';
import '../utils/formatters.dart' show formatBytes, formatDuration, formatSpeed;

Future<void> showArchiveCreationDialog(
  BuildContext context,
  WidgetRef ref,
  PanelSide side,
  List<FileItem> files, {
  required PanelFileOrigin sourceOrigin,
  ArchiveCreationFormat initialFormat = ArchiveCreationFormat.zip,
  bool autoStart = false,
}) async {
  try {
    if (kIsWeb ||
        sourceOrigin.source is! LocalPanelSource ||
        !sourceOrigin.isCurrent ||
        files.isEmpty ||
        files.any((file) => file.path == null)) {
      throw const ArchiveCreationException(
        ArchiveCreationError.sourceUnavailable,
      );
    }
    // Keep both the rows and their output directory from the original menu.
    // Navigation while the review is open cannot redirect the operation.
    final selection = List<FileItem>.unmodifiable(files);
    final rememberSelection = ref
        .read(panelProvider(side))
        .captureSelectionMemoryForOperation(selection);
    final directory = p.dirname(selection.first.path!);
    final backend = fileOperationBackend(
      source: sourceOrigin.source,
      local: ref.read(localFileServiceProvider),
      isCurrent: () => sourceOrigin.isCurrent,
    );
    final transfers = ref.read(transferProvider);
    await showDialog<ArchiveCreationResult>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ArchiveCreationDialog(
        source: backend,
        destination: backend,
        files: selection,
        destinationDirectory: directory,
        initialFormat: initialFormat,
        autoStart: autoStart,
        transfers: transfers,
        onCreated: rememberSelection,
        onQueueBatch:
            !kIsWeb &&
                const {
                  TargetPlatform.linux,
                  TargetPlatform.macOS,
                  TargetPlatform.windows,
                }.contains(defaultTargetPlatform)
            ? (items) async {
                await transfers.enqueueArchiveCreationBatch(
                  source: backend,
                  destination: backend,
                  items: items,
                  onCreated: rememberSelection,
                );
              }
            : null,
        onViewJobs: () => showArchiveJobsDialog(context, ref),
        onExternalPacker:
            currentDistribution.canUseExternalTools &&
                !kIsWeb &&
                const {
                  TargetPlatform.linux,
                  TargetPlatform.macOS,
                  TargetPlatform.windows,
                }.contains(defaultTargetPlatform)
            ? (onPublished) => showArchiveExternalPackerDialog(
                context,
                source: backend,
                destination: backend,
                files: selection,
                destinationDirectory: directory,
                onPublished: onPublished,
              )
            : null,
        enqueue: (options) => transfers.enqueueArchiveCreation(
          source: backend,
          destination: backend,
          files: selection,
          destinationDirectory: directory,
          options: options,
          onCreated: rememberSelection,
        ),
      ),
    );
    if (context.mounted) await ref.read(panelProvider(side)).refresh();
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(archiveCreationError(context, error))),
      );
    }
  }
}

class ArchiveCreationDialog extends StatefulWidget {
  const ArchiveCreationDialog({
    super.key,
    required this.source,
    required this.destination,
    required this.files,
    required this.destinationDirectory,
    this.initialFormat = ArchiveCreationFormat.zip,
    this.autoStart = false,
    this.service = const ArchiveCreationService(),
    this.onCreated,
    this.transfers,
    this.enqueue,
    this.onQueueBatch,
    this.onViewJobs,
    this.onExternalPacker,
  });

  final FileOperationBackend source;
  final FileOperationBackend destination;
  final List<FileItem> files;
  final String destinationDirectory;
  final ArchiveCreationFormat initialFormat;
  final bool autoStart;
  final ArchiveCreationService service;
  final VoidCallback? onCreated;
  final TransferNotifier? transfers;

  /// Returns only after the queue has durably accepted the original selection.
  /// The owner of this callback owns the resulting job, including its lifetime.
  final Future<ArchiveOperationHandle<ArchiveCreationResult>> Function(
    ArchiveCreationOptions options,
  )?
  enqueue;
  final Future<void> Function(List<ArchiveCreationBatchItem>)? onQueueBatch;
  final Future<void> Function()? onViewJobs;

  /// Reports publication independently of the child route's eventual pop value.
  final Future<ArchiveCreationResult?> Function(
    ValueChanged<ArchiveCreationResult> onPublished,
  )?
  onExternalPacker;

  @override
  State<ArchiveCreationDialog> createState() => _ArchiveCreationDialogState();
}

class _ArchiveCreationDialogState extends State<ArchiveCreationDialog> {
  late final TextEditingController _name;
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  late ArchiveCreationFormat _format;
  late ArchiveCreationCompression _compression;
  bool _protect = false, _hideNames = true, _busy = false, _admitting = false;
  ArchiveOperationHandle<ArchiveCreationResult>? _job;
  FileOperationControl? _localControl;
  StreamSubscription<void>? _localControlChanges;
  ArchiveCreationProgress? _progress;
  Object? _error;
  String? _validation;
  ArchiveCreationResult? _result;
  bool _batch = false;
  int _queuedCount = 0;

  FileOperationControl? get _control => _job?.control ?? _localControl;
  bool get _cancelled => _control?.isCancelled ?? false;
  bool get _paused => _control?.isPaused ?? false;

  @override
  void initState() {
    super.initState();
    _format = widget.initialFormat;
    _compression = _format.defaultCompression;
    final first = widget.files.length == 1 ? widget.files.single : null;
    final stem = first == null
        ? 'archive'
        : first.isFolder
        ? first.name
        : p.basenameWithoutExtension(first.name);
    _name = TextEditingController(text: '$stem${_format.extension}');
    if (widget.autoStart) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _result == null && !_busy) _create();
      });
    }
  }

  @override
  void dispose() {
    // A queue-owned job outlives this route. Only the standalone foreground
    // fallback belongs to the dialog and must stop when its owner disappears.
    _job?.removeListener(_jobChanged);
    unawaited(_localControlChanges?.cancel());
    _localControl?.cancel();
    _name.dispose();
    _password.dispose();
    _confirmation.dispose();
    super.dispose();
  }

  void _chooseFormat(ArchiveCreationFormat format) {
    setState(() {
      final old = _format.extension;
      if (_name.text.toLowerCase().endsWith(old.toLowerCase())) {
        var stem = _name.text.substring(0, _name.text.length - old.length);
        if (format.singlePayload &&
            widget.files.length == 1 &&
            !widget.files.single.isFolder &&
            stem == p.basenameWithoutExtension(widget.files.single.name)) {
          stem = widget.files.single.name;
        }
        _name.text = '$stem${format.extension}';
      }
      _format = format;
      _compression = format.defaultCompression;
      if (!format.supportsPassword) {
        _protect = false;
        _password.clear();
        _confirmation.clear();
      }
      _validation = null;
      _error = null;
    });
  }

  void _jobChanged() {
    final job = _job;
    if (!mounted || job == null) return;
    setState(() {
      _progress = job.creationProgress;
      _result = job.result;
      _error = job.error;
      _busy = !job.isSettled;
    });
  }

  void _attachJob(ArchiveOperationHandle<ArchiveCreationResult> job) {
    _job?.removeListener(_jobChanged);
    _job = job;
    job.addListener(_jobChanged);
    _jobChanged();
  }

  void _togglePause() {
    final control = _control;
    if (control == null || control.isCancelled) return;
    if (control.isPaused) {
      control.resume();
    } else {
      control.pause();
    }
    setState(() {});
  }

  void _stop() {
    _control?.cancel();
    setState(() {});
  }

  Widget _creationStatus(ArchiveCreationProgress? progress) {
    String tr(String key) => archiveCreationText(context, key);
    if (_cancelled) return Text(tr('Cancelling…'));
    if (_admitting) return Text(tr('Queueing archive…'));
    if (_paused) return Text(tr('Paused'));
    final transfers = widget.transfers;
    final job = _job;
    if (progress == null && transfers != null && job != null) {
      // Queue state can change before the worker emits its first event.
      return ListenableBuilder(
        listenable: transfers,
        builder: (context, _) {
          final reason = transfers.queueBlockedReason(job.id);
          if (reason == null) return Text(tr('Scanning selection…'));
          return Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              Text(context.commanderTr(reason)),
              if (transfers.queuePaused)
                TextButton(
                  onPressed: () async {
                    try {
                      await transfers.setQueuePaused(false);
                    } catch (error) {
                      if (mounted) setState(() => _error = error);
                    }
                  },
                  child: Text(context.commanderTr('Resume queue')),
                ),
            ],
          );
        },
      );
    }
    return Text(
      tr(switch (progress?.phase) {
        ArchiveCreationPhase.packing => 'Packing…',
        ArchiveCreationPhase.verifying => 'Verifying archive…',
        ArchiveCreationPhase.saving => 'Saving verified archive…',
        _ => 'Scanning selection…',
      }),
    );
  }

  ArchiveCreationOptions? _options() {
    setState(() {
      _validation = null;
      _error = null;
    });
    if (_protect && _password.text.isEmpty) {
      setState(() => _validation = 'Enter a password.');
      return null;
    }
    if (_protect && _password.text != _confirmation.text) {
      setState(() => _validation = 'Passwords do not match.');
      return null;
    }
    final options = ArchiveCreationOptions(
      name: _batch
          ? archiveCreationBatchName(widget.files.first, _format)
          : _name.text,
      format: _format,
      compression: _compression,
      password: _protect ? _password.text : null,
      encryptNames: _protect && _format.supportsHiddenNames && _hideNames,
    );
    try {
      options.validate();
      return options;
    } catch (error) {
      setState(() => _error = error);
      return null;
    }
  }

  Future<void> _queueBatch() async {
    if (_busy ||
        !_batch ||
        _result != null ||
        _queuedCount != 0 ||
        widget.onQueueBatch == null) {
      return;
    }
    final options = _options();
    if (options == null) return;
    setState(() {
      _busy = true;
      _admitting = true;
    });
    try {
      final items = planArchiveCreationBatch(
        files: widget.files,
        destinationDirectory: widget.destinationDirectory,
        options: options,
      );
      await widget.onQueueBatch!(items);
      if (mounted) setState(() => _queuedCount = items.length);
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) {
        _password.clear();
        _confirmation.clear();
        setState(() {
          _busy = false;
          _admitting = false;
        });
      }
    }
  }

  Future<void> _external() async {
    final action = widget.onExternalPacker;
    if (action == null ||
        _protect ||
        _busy ||
        _batch ||
        _result != null ||
        _queuedCount != 0) {
      return;
    }
    setState(() {
      _busy = true;
      _admitting = true;
      _error = null;
    });
    ArchiveCreationResult? published;
    void retainPublication(ArchiveCreationResult result) {
      if (published != null) return;
      published = result;
      var accepted = result;
      try {
        widget.onCreated?.call();
      } catch (error) {
        accepted = ArchiveCreationResult(
          result.path,
          result.entryCount,
          result.bytes,
          publicationWarning: result.publicationWarning ?? error,
        );
      }
      published = accepted;
      if (mounted) setState(() => _result = accepted);
    }

    try {
      final result = await action(retainPublication);
      if (result != null) retainPublication(result);
    } catch (error) {
      if (mounted) {
        final completed = published;
        setState(() {
          if (completed == null) {
            _error = error;
          } else {
            _result = ArchiveCreationResult(
              completed.path,
              completed.entryCount,
              completed.bytes,
              publicationWarning: completed.publicationWarning ?? error,
            );
          }
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _admitting = false;
        });
      }
    }
  }

  Future<void> _create({bool background = false}) async {
    if (_busy || _batch || _result != null || _queuedCount != 0) return;
    setState(() {
      _validation = null;
      _error = null;
    });
    if (_protect && _password.text.isEmpty) {
      setState(() => _validation = 'Enter a password.');
      return;
    }
    if (_protect && _password.text != _confirmation.text) {
      setState(() => _validation = 'Passwords do not match.');
      return;
    }
    final options = ArchiveCreationOptions(
      name: _name.text,
      format: _format,
      compression: _compression,
      password: _protect ? _password.text : null,
      encryptNames: _protect && _format.supportsHiddenNames && _hideNames,
    );
    try {
      options.validate();
    } catch (error) {
      setState(() => _error = error);
      return;
    }
    try {
      _job?.removeListener(_jobChanged);
      _job = null;
      setState(() {
        _busy = true;
        _admitting = widget.enqueue != null;
        _validation = null;
        _error = null;
        _progress = null;
      });
      final enqueue = widget.enqueue;
      if (enqueue != null) {
        final job = await enqueue(options);
        // Admission may finish after an external navigator has removed this
        // route. Ownership still belongs to the queue; do not cancel the job.
        if (!mounted) return;
        _admitting = false;
        _attachJob(job);
        if (background) Navigator.of(context).pop();
        return;
      }
      final control = FileOperationControl();
      _localControl = control;
      _localControlChanges = control.changes.listen((_) {
        if (mounted) setState(() {});
      });
      final result = await widget.service.create(
        source: widget.source,
        destination: widget.destination,
        files: widget.files,
        destinationDirectory: widget.destinationDirectory,
        options: options,
        control: control,
        isCancelled: () => control.isCancelled || !mounted,
        onProgress: (value) {
          if (mounted) setState(() => _progress = value);
        },
      );
      var published = result;
      try {
        widget.onCreated?.call();
      } catch (error) {
        // The standalone observer has the same publication boundary as a
        // queue observer: failure after install cannot make creation retryable.
        published = ArchiveCreationResult(
          result.path,
          result.entryCount,
          result.bytes,
          publicationWarning: result.publicationWarning ?? error,
        );
      }
      if (mounted) setState(() => _result = published);
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error;
          _busy = false;
        });
      }
    } finally {
      // Removing this in-memory listener is synchronous. A completed archive
      // must leave its busy state without waiting for an observer-cleanup
      // future (which may have been created in a different event-loop zone).
      unawaited(_localControlChanges?.cancel());
      _localControlChanges = null;
      _localControl = null;
      if (mounted) {
        _password.clear();
        _confirmation.clear();
        setState(() {
          _admitting = false;
          if (_job == null) _busy = false;
        });
      }
    }
  }

  String _compressionLabel(ArchiveCreationCompression value) => switch (value) {
    ArchiveCreationCompression.none => 'Store (no compression)',
    ArchiveCreationCompression.fast => 'Fast',
    ArchiveCreationCompression.normal => 'Normal',
    ArchiveCreationCompression.maximum => 'Maximum',
    ArchiveCreationCompression.deflate => 'Deflate',
    ArchiveCreationCompression.lzma2 => 'LZMA2',
  };

  // Keep the current phase and controls visible on small windows. Building
  // the full editor on every progress event also re-lays out disabled fields.
  List<Widget> _runningDetails(BuildContext context) {
    final progress = _progress;
    final operation = _job?.operation;
    final fraction = progress == null || progress.total <= 0
        ? null
        : (progress.completed / progress.total).clamp(0.0, 1.0);
    final speed = operation?.currentSpeed ?? 0;
    final remaining = operation?.estimatedSecondsRemaining ?? 0;
    return [
      Semantics(liveRegion: true, child: _creationStatus(progress)),
      const SizedBox(height: 8),
      LinearProgressIndicator(value: fraction),
      const SizedBox(height: 8),
      if (progress != null && progress.isByteProgress)
        Wrap(
          spacing: 12,
          runSpacing: 4,
          children: [
            if (fraction != null)
              Text(
                '${(fraction * 100).floor()}%',
                key: const ValueKey('archive-create-phase-percent'),
              ),
            Text(
              '${formatBytes(progress.completed)} / ${formatBytes(progress.total)}',
              textDirection: TextDirection.ltr,
            ),
            if (!_paused && !_cancelled && speed > 0 && remaining > 0) ...[
              Text(formatSpeed(speed), textDirection: TextDirection.ltr),
              Text(
                archiveCreationText(context, 'About {0} left in this step', [
                  formatDuration(Duration(seconds: remaining.ceil())),
                ]),
              ),
            ],
          ],
        ),
      if (progress != null && progress.path.isNotEmpty)
        Text(progress.path, maxLines: 2, overflow: TextOverflow.ellipsis),
      const SizedBox(height: 12),
      SelectableText(
        archiveCreationText(context, 'Destination: {0}', [
          _batch
              ? widget.destinationDirectory
              : widget.destination.paths.join(
                  widget.destinationDirectory,
                  _name.text,
                ),
        ]),
      ),
      if (_error != null)
        Text(
          archiveCreationError(context, _error!),
          key: const ValueKey('archive-create-error'),
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
    ];
  }

  String? _zipGuidance(BuildContext context) {
    if (_batch) return null;

    final seen = <String>{};
    var listedBytes = 0;
    var hasLargeFile = false;
    var complete = true;
    for (final file in widget.files) {
      final path = file.path;
      if (path != null && !seen.add(widget.source.pathKey(path))) continue;
      // Only count a cached folder size for a single selection. With several
      // selected rows, a folder's count could include other selected rows.
      final size = file.isSymlink == true
          ? null
          : file.isFolder
          ? (widget.files.length == 1 ? file.calculatedSize : null)
          : file.size;
      if (size == null || size < 0) {
        complete = false;
        continue;
      }
      listedBytes += size;
      if (!file.isFolder && size > kArchiveReadLimit) hasLargeFile = true;
    }

    if (listedBytes > kArchiveStreamingLimit) {
      return archiveCreationText(
        context,
        'The listed sizes exceed the 8 GiB ZIP input limit. Select fewer files or split large files first.',
      );
    }
    if (_protect) {
      if (complete &&
          !hasLargeFile &&
          listedBytes <= ArchiveService.maxExtractedBytes &&
          !widget.files.any((file) => file.isFolder)) {
        return null;
      }
      return archiveCreationText(
        context,
        'For more than 64 MiB per file or 256 MiB total, turn off ZIP password protection or choose smaller files.',
      );
    }

    if (!complete) {
      return archiveCreationText(
        context,
        'For a large ZIP, check free space on the system temporary drive and the destination drive. Allow room for one copy on each, or two copies if they share a drive.',
      );
    }
    const bytesPerGiB = 1 << 30;
    if (listedBytes < bytesPerGiB) return null;
    final number = NumberFormat(
      '0.#',
      Localizations.localeOf(context).toLanguageTag(),
    );
    return archiveCreationText(
      context,
      'ZIP verification keeps a copy on the system temporary drive and one on the destination drive. If compression saves little space, allow roughly {0} GiB on each drive, or {1} GiB if they share a drive.',
      [
        number.format(listedBytes / bytesPerGiB),
        number.format(2 * listedBytes / bytesPerGiB),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    String tr(String key, [List<Object?> values = const []]) =>
        archiveCreationText(context, key, values);
    if (_busy) {
      return PopScope(
        canPop: false,
        child: AlertDialog(
          key: const ValueKey('archive-create-running'),
          title: Text(tr('Create archive')),
          content: SizedBox(
            width: 560,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: _runningDetails(context),
              ),
            ),
          ),
          actions: [
            if (!_admitting) ...[
              TextButton(
                key: const ValueKey('archive-create-pause'),
                onPressed: _cancelled ? null : _togglePause,
                child: Text(tr(_paused ? 'Resume' : 'Pause')),
              ),
              TextButton(
                key: const ValueKey('archive-create-stop'),
                onPressed: _cancelled ? null : _stop,
                child: Text(tr('Stop')),
              ),
              if (_job != null)
                TextButton.icon(
                  key: const ValueKey('archive-create-background-running'),
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.queue),
                  label: Text(tr('Run in background')),
                ),
            ],
          ],
        ),
      );
    }
    final enabled = _result == null && _queuedCount == 0;
    final streamedTar = ArchiveCreationService.supportsStreamedTarCreation(
      format: _format,
      source: widget.source,
      destination: widget.destination,
    );
    final nativeStreamedCommon =
        ArchiveCreationService.supportsStreamedCreation(
          format: _format,
          source: widget.source,
          destination: widget.destination,
          compression: _compression,
        );
    final streamedCommon = nativeStreamedCommon && !_protect;
    final zipGuidance =
        enabled && nativeStreamedCommon && _format == ArchiveCreationFormat.zip
        ? _zipGuidance(context)
        : null;
    final streamedDisk = ArchiveCreationService.supportsStreamedDiskCreation(
      format: _format,
      source: widget.source,
      destination: widget.destination,
    );
    final publicationWarning =
        _job?.publicationWarning ?? _result?.publicationWarning;
    return PopScope(
      canPop: true,
      child: AlertDialog(
        title: Text(tr('Create archive')),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_queuedCount > 0) ...[
                  const SizedBox(height: 12),
                  Text(
                    archiveJobText(context, 'Queued {0} archives.', [
                      _queuedCount,
                    ]),
                    key: const ValueKey('archive-create-queued'),
                  ),
                  if (widget.onViewJobs != null)
                    TextButton(
                      onPressed: widget.onViewJobs,
                      child: Text(archiveJobText(context, 'View jobs')),
                    ),
                ],
                if (_validation != null || _error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _validation != null
                        ? tr(_validation!)
                        : archiveCreationError(context, _error!),
                    key: const ValueKey('archive-create-error'),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
                if (_result != null) ...[
                  const SizedBox(height: 12),
                  SelectableText(
                    tr('Created and verified: {0}', [_result!.path]),
                    key: const ValueKey('archive-create-success'),
                  ),
                  if (publicationWarning != null)
                    Text(
                      tr('The archive was created. Recovery information: {0}', [
                        publicationWarning,
                      ]),
                      key: const ValueKey('archive-create-warning'),
                    ),
                ],
                if (_queuedCount > 0 ||
                    _result != null ||
                    _error != null ||
                    _validation != null)
                  const SizedBox(height: 12),
                Text(tr('Selected items: {0}', [widget.files.length])),
                const SizedBox(height: 4),
                for (final file in widget.files.take(5))
                  Text(
                    file.path ?? file.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textDirection: TextDirection.ltr,
                  ),
                if (widget.files.length > 5)
                  Text('… +${widget.files.length - 5}'),
                const SizedBox(height: 8),
                SelectableText(
                  tr('Destination: {0}', [widget.destinationDirectory]),
                ),
                if (zipGuidance != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    zipGuidance,
                    key: const ValueKey('archive-create-zip-guidance'),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  if (!_protect && widget.destination is LocalOperationBackend)
                    ArchiveZipSpace(directory: widget.destinationDirectory),
                ],
                if (widget.enqueue != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    tr(
                      'Background archives continue while CrispCloud is open. Manage them in the operation queue.',
                    ),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                const SizedBox(height: 16),
                if (widget.onQueueBatch != null &&
                    widget.files.length > 1 &&
                    widget.files.length <= 128)
                  CheckboxListTile(
                    key: const ValueKey('archive-create-batch'),
                    contentPadding: EdgeInsets.zero,
                    value: _batch,
                    title: Text(
                      archiveJobText(context, 'One archive per selected item'),
                    ),
                    subtitle: Text(
                      archiveJobText(
                        context,
                        'Each archive becomes a separate background job. Source files are retained.',
                      ),
                    ),
                    onChanged: enabled
                        ? (value) => setState(() {
                            _batch = value ?? false;
                            _error = null;
                            _validation = null;
                          })
                        : null,
                  ),
                if (_batch) ...[
                  Text(archiveJobText(context, 'Planned archives')),
                  for (final file in widget.files)
                    SelectableText(
                      p.join(
                        widget.destinationDirectory,
                        archiveCreationBatchName(file, _format),
                      ),
                      textDirection: TextDirection.ltr,
                    ),
                  const SizedBox(height: 12),
                ] else
                  TextField(
                    key: const ValueKey('archive-create-name'),
                    controller: _name,
                    enabled: enabled,
                    decoration: InputDecoration(
                      labelText: tr('Archive name'),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                const SizedBox(height: 12),
                DropdownButtonFormField<ArchiveCreationFormat>(
                  key: const ValueKey('archive-create-format'),
                  initialValue: _format,
                  isExpanded: true,
                  menuMaxHeight: 400,
                  decoration: InputDecoration(
                    labelText: tr('Format'),
                    border: const OutlineInputBorder(),
                  ),
                  items: [
                    for (final value in ArchiveCreationFormat.values)
                      DropdownMenuItem(
                        value: value,
                        child: Text(tr(value.label)),
                      ),
                  ],
                  onChanged: enabled
                      ? (value) {
                          if (value != null) _chooseFormat(value);
                        }
                      : null,
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<ArchiveCreationCompression>(
                  key: ValueKey('archive-create-compression-${_format.name}'),
                  initialValue: _compression,
                  decoration: InputDecoration(
                    labelText: tr('Compression'),
                    border: const OutlineInputBorder(),
                  ),
                  isExpanded: true,
                  items: [
                    for (final value in _format.compressions)
                      DropdownMenuItem(
                        value: value,
                        child: Text(tr(_compressionLabel(value))),
                      ),
                  ],
                  onChanged: enabled && _format.compressions.length > 1
                      ? (value) {
                          if (value != null) {
                            setState(() => _compression = value);
                          }
                        }
                      : null,
                ),
                if (_format.supportsPassword) ...[
                  SwitchListTile(
                    key: const ValueKey('archive-create-protect'),
                    contentPadding: EdgeInsets.zero,
                    title: Text(tr('Password protection')),
                    value: _protect,
                    onChanged: enabled
                        ? (value) => setState(() {
                            _protect = value;
                            if (!value) {
                              _password.clear();
                              _confirmation.clear();
                            }
                          })
                        : null,
                  ),
                  if (_protect) ...[
                    TextField(
                      key: const ValueKey('archive-create-password'),
                      controller: _password,
                      enabled: enabled,
                      obscureText: true,
                      enableSuggestions: false,
                      autocorrect: false,
                      decoration: InputDecoration(
                        labelText: tr('Password'),
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      key: const ValueKey('archive-create-confirmation'),
                      controller: _confirmation,
                      enabled: enabled,
                      obscureText: true,
                      enableSuggestions: false,
                      autocorrect: false,
                      decoration: InputDecoration(
                        labelText: tr('Confirm password'),
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    if (_format.supportsHiddenNames)
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(tr('Hide filenames')),
                        value: _hideNames,
                        onChanged: enabled
                            ? (value) =>
                                  setState(() => _hideNames = value ?? true)
                            : null,
                      ),
                    const SizedBox(height: 8),
                    Text(
                      tr(
                        !_format.supportsHiddenNames
                            ? 'AES-256. ZIP filenames remain visible.'
                            : 'AES-256. Passwords are not saved.',
                      ),
                    ),
                  ],
                ],
                const SizedBox(height: 12),
                Text(
                  tr(
                    _format.diskImage
                        ? streamedDisk
                              ? _format == ArchiveCreationFormat.iso
                                    ? 'Create a data image up to 8 GiB. Each ISO file must be smaller than 4 GiB. Temporary disk space is required. Existing files are never replaced.'
                                    : 'Create a data image up to 8 GiB from local files and folders. Temporary disk space is required. Existing files are never replaced.'
                              : 'Create a data image from local files and folders. Up to 2 GiB of image output. Existing files are never replaced.'
                        : streamedCommon
                        ? 'Create an archive up to 8 GiB, including headers, with up to 8 GiB of expanded contents. Temporary disk space is required. Existing files are never replaced.'
                        : streamedTar
                        ? 'Stream local files into a new TAR or CBT archive up to 2 GiB, including headers. Existing files are never replaced.'
                        : _format.singlePayload
                        ? 'Select one local file, up to 64 MiB. Its name after decompression comes from the output filename.'
                        : _format == ArchiveCreationFormat.ar
                        ? 'Select regular local files without folders. Up to 64 MiB per file and 256 MiB total.'
                        : 'Local files only. Up to 64 MiB per file and 256 MiB total. Existing files are never replaced.',
                  ),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (!streamedCommon &&
                    _format.wrapper != null &&
                    !_format.singlePayload)
                  Text(
                    tr(
                      'Compressed TAR is limited to 64 MiB after decompression, including archive headers.',
                    ),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                if (!streamedCommon &&
                    (_format.wrapper != null || _format.singlePayload))
                  Text(
                    tr(
                      'Single-file compressors and compressed TAR are limited to 64 MiB of encoded output.',
                    ),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                if (_format == ArchiveCreationFormat.lz4 ||
                    _format == ArchiveCreationFormat.tarLz4)
                  Text(
                    tr(
                      'LZ4 offers fast compression or storage without compression. Both modes include content checksums.',
                    ),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                if (_format == ArchiveCreationFormat.lzma ||
                    _format == ArchiveCreationFormat.tarLzma)
                  Text(
                    tr(
                      'LZMA uses a 64 KiB dictionary for Fast, 8 MiB for Normal and 64 MiB for Maximum. The format has no content checksum.',
                    ),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                if (_format == ArchiveCreationFormat.compress ||
                    _format == ArchiveCreationFormat.tarCompress)
                  Text(
                    tr(
                      'UNIX compress uses 12-bit dictionaries for Fast, 14-bit for Normal and 16-bit for Maximum. The format has no content checksum or decoded length.',
                    ),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                if (_format.legacyCpio)
                  Text(
                    tr(
                      'Use legacy CPIO for compatibility. These profiles have no content checksum or encryption; names, sizes and metadata must fit their older fields.',
                    ),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                if (_format == ArchiveCreationFormat.hfsx ||
                    _format == ArchiveCreationFormat.dmg)
                  Text(
                    tr(
                      'Creates a case-sensitive HFSX data volume. Names use HFS Unicode normalization. Resource forks, extended attributes and symbolic links are not copied.',
                    ),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                if (_format == ArchiveCreationFormat.iso)
                  Text(
                    tr(
                      'Creates a data-only ISO with Rock Ridge and Joliet names. Boot records and UDF filesystems are not created.',
                    ),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(_result),
            child: Text(
              tr(_result == null && _queuedCount == 0 ? 'Cancel' : 'Close'),
            ),
          ),
          if (enabled &&
              !_batch &&
              !_protect &&
              widget.onExternalPacker != null)
            TextButton(
              onPressed: _external,
              child: Text(
                archiveExternalPackerText(context, 'Use installed packer…'),
              ),
            ),
          if (enabled && _batch && widget.onQueueBatch != null)
            OutlinedButton(
              key: const ValueKey('archive-create-queue'),
              onPressed: _queueBatch,
              child: Text(
                archiveJobText(context, 'Queue {0} archives', [
                  widget.files.length,
                ]),
              ),
            ),
          if (enabled && !_batch) ...[
            if (widget.enqueue != null)
              OutlinedButton.icon(
                key: const ValueKey('archive-create-background'),
                onPressed: () => _create(background: true),
                icon: const Icon(Icons.queue),
                label: Text(tr('Queue in background')),
              ),
            FilledButton(
              key: const ValueKey('archive-create-submit'),
              onPressed: _create,
              child: Text(tr('Create archive')),
            ),
          ],
        ],
      ),
    );
  }
}
