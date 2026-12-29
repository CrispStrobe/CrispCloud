// Commander-style copy/move without a blocking options dialog.
//
// Total Commander and Double Commander confirm F5/F6 with a one-line target
// box and then hand the work to a background queue; the screen stays free.
// The full option dialog remains one keystroke away ("Options…", and the
// cases below that need its review, e.g. archives or mixed-account sources).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/commander_strings.dart';
import '../l10n/panel_header_strings.dart';
import '../l10n/transfer_error_strings.dart';
import '../models/file_item.dart';
import '../models/panel_side.dart';
import '../providers/core_providers.dart';
import '../providers/error_provider.dart';
import '../providers/panel_provider.dart';
import '../providers/transfer_provider.dart';
import '../services/file_operation_backend.dart';
import '../services/file_operation_profiles.dart';
import '../services/file_operation_service.dart';
import 'file_operation_conflict_dialog.dart';
import 'file_operation_dialog.dart';
import 'move_destination_field.dart';

PanelSide _opposite(PanelSide side) =>
    side == PanelSide.local ? PanelSide.remote : PanelSide.local;

/// Plans and queues a copy/move with the saved default options, without any
/// dialog. Progress shows in the status bar; an overwrite question appears
/// only when a conflict actually occurs. Cases that need the full review
/// (archives, several source accounts, an invalid plan) open the full dialog
/// instead, so nothing is ever silently dropped.
///
/// [onSettled] runs once the queued transfer has finished, failed or been
/// cancelled — or right away when the full dialog took over and closed.
Future<void> startFileOperationDirect(
  BuildContext context,
  WidgetRef ref,
  PanelSide side,
  List<FileItem> files, {
  required FileOperationKind kind,
  PanelFileOrigin? sourceOrigin,
  Map<PanelFileOrigin, List<FileItem>>? sourceGroups,
  PanelFileOrigin? destinationOrigin,
  PanelSide? destinationSide,
  String? destinationPath,
  Future<void> Function()? onSettled,
}) async {
  if (files.isEmpty) return;
  final errors = ref.read(errorProvider);
  final verb = kind == FileOperationKind.copy ? 'Copy' : 'Move';
  final errorStrings = TransferErrorStrings(context);

  Future<void> fullDialog() async {
    if (!context.mounted) return;
    await showFileOperationDialog(
      context,
      ref,
      side,
      files,
      kind: kind,
      sourceOrigin: sourceOrigin,
      sourceGroups: sourceGroups,
      destinationOrigin: destinationOrigin,
      initialDestinationSide: destinationSide,
      destinationPath: destinationPath,
    );
    await onSettled?.call();
  }

  final sourcePanel = ref.read(panelProvider(side));
  final targetSide = destinationSide ?? _opposite(side);
  final targetPanel = ref.read(panelProvider(targetSide));
  // Archive endpoints own their own container review.
  if ((destinationOrigin == null && targetPanel.isInArchive) ||
      (sourceOrigin == null &&
          sourceGroups == null &&
          sourcePanel.isInArchive)) {
    return await fullDialog();
  }

  try {
    final PanelFileOrigin destination;
    try {
      destination = destinationOrigin ??= targetPanel.captureCurrentOrigin();
    } catch (_) {
      // No verified destination in the other pane: let the dialog ask.
      return await fullDialog();
    }
    var groups = sourceGroups;
    if (groups == null && sourceOrigin == null) {
      files = await sourcePanel.prepareOperationFiles(files);
      if (!context.mounted) return;
      groups = sourcePanel.captureOperationGroups(files);
    }
    if (groups != null && groups.length > 1) return await fullDialog();
    final origin =
        sourceOrigin ??
        groups?.keys.firstOrNull ??
        sourcePanel.captureOperationOrigin(files);
    if (groups != null) files = groups.values.first;

    final local = ref.read(localFileServiceProvider);
    final sourceBackend = fileOperationBackend(
      source: origin.source,
      local: local,
      isCurrent: () => origin.isCurrent,
    );
    final destinationBackend = fileOperationBackend(
      source: destination.source,
      local: local,
      isCurrent: () => destination.isCurrent,
    );

    var options = FileOperationOptions(kind: kind);
    try {
      final saved = (await FileOperationProfiles()
          .load())['@default:${kind.name}'];
      if (saved != null && saved.kind == kind) options = saved;
    } catch (_) {
      // Unreadable defaults fall back to the built-in safe defaults.
    }

    final control = FileOperationControl();
    final plan = await const FileOperationService().prepare(
      files: files,
      source: sourceBackend,
      destination: destinationBackend,
      targetDirectory: destinationBackend.paths.join(
        destination.source.currentPath,
        destinationPath ?? '',
      ),
      control: control,
      options: options,
    );
    if (!context.mounted) return;
    if (!plan.canExecute) return await fullDialog();

    final rememberSelection = sourcePanel.captureSelectionMemoryForOperation(
      files,
    );
    // The first item that reached the destination keeps the cursor there, so
    // the user sees where the copy or move landed.
    FileOperationEntry? firstArrived;
    final transfers = ref.read(transferProvider);
    final run = transfers.runFileOperation(
      plan,
      control: control,
      resolveDetailedConflict: (entry, existing) {
        if (!context.mounted) {
          return Future.value(
            const FileConflictResolution(FileConflictDecision.cancel),
          );
        }
        return showFileOperationConflict(
          context,
          entry: entry,
          existing: existing,
          source: plan.source,
          destination: plan.destination,
          copyMethod: plan.options.copyMethod,
        );
      },
      onQueued: () {
        if (plan.source.isCurrent && plan.destination.isCurrent) {
          rememberSelection?.call();
        }
      },
      onEntryComplete: (entry) {
        if (entry.outcome == FileOperationOutcome.moved) {
          unawaited(
            sourcePanel.applyFileListChanges({
              entry.source.path!: null,
            }, origin: origin),
          );
        }
        if (firstArrived == null && entry.completed) firstArrived = entry;
      },
    );
    unawaited(
      run
          .then((_) async {
            final failedEntries = plan.entries.where((e) => e.failed).toList();
            if (failedEntries.isNotEmpty) {
              // Name the concrete failure; the queue row keeps the full detail.
              final reason = failedEntries.first.message;
              errors.addError(
                '${errorStrings.text('someFilesFailed', {'failed': failedEntries.length, 'total': plan.entries.length})}${reason == null || reason.isEmpty ? '' : ': $reason'}',
              );
            }
          })
          .catchError((Object error) {
            errors.addError('$verb failed: $error', cause: error);
          })
          .whenComplete(() async {
            try {
              // Paste may land in either pane; refresh both.
              await transfers.refreshExistingPanels();
              final arrived = firstArrived;
              if (arrived != null && plan.destination.isCurrent) {
                targetPanel.placeCursorOnCompletedRow(
                  destination,
                  arrived.destination,
                );
              }
            } catch (_) {
              // A pane closed meanwhile; nothing to refresh.
            }
            await onSettled?.call();
          }),
    );
  } catch (error) {
    errors.addError('$verb failed: $error', cause: error);
  }
}

enum _QuickChoice { start, options }

class _QuickTransferResult {
  const _QuickTransferResult(this.choice, this.target, this.destination);
  final _QuickChoice choice;
  final String target;
  final MoveDestination? destination;
}

/// Owns the target controller for the lifetime of the dialog route. Disposing
/// it from the caller immediately after showDialog() returned raced the route's
/// exit animation and left the autofocused text field depending on a disposed
/// controller.
class _QuickTransferDialog extends StatefulWidget {
  const _QuickTransferDialog({
    required this.target,
    required this.label,
    required this.count,
    required this.targetSide,
    required this.sourceSide,
    required this.sourceLabel,
    required this.targetLabel,
    this.moveChoices,
  });

  final String target;
  final String label;
  final int count;
  final PanelSide targetSide;
  final PanelSide sourceSide;
  final String sourceLabel;
  final String targetLabel;
  final MoveFolderChoices? moveChoices;

  @override
  State<_QuickTransferDialog> createState() => _QuickTransferDialogState();
}

class _QuickTransferDialogState extends State<_QuickTransferDialog> {
  late final TextEditingController _controller;
  MoveDestination? _selectedFolder;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.target)
      ..selection = TextSelection(
        baseOffset: 0,
        extentOffset: widget.target.length,
      );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _close(_QuickChoice choice) {
    Navigator.pop(
      context,
      _QuickTransferResult(choice, _controller.text, _selectedFolder),
    );
  }

  String _endpoint(BuildContext context, PanelSide side, String name) {
    final left =
        (side == PanelSide.local) ==
        (Directionality.of(context) == TextDirection.ltr);
    final pane = PanelHeaderStrings(context)
        .text(left ? 'Left pane' : 'Right pane');
    return name.isEmpty ? pane : '$pane · $name';
  }

  Widget _route(BuildContext context) {
    final t = PanelHeaderStrings(context).text;
    final destination = _selectedFolder;
    final from = _endpoint(context, widget.sourceSide, widget.sourceLabel);
    final to = _endpoint(
      context,
      destination?.side ?? widget.targetSide,
      destination?.origin.source.displayName ?? widget.targetLabel,
    );
    return Semantics(
      liveRegion: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            "${t('Source')} · $from",
            key: const ValueKey('quick-transfer-source'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          Text(
            "${t('Destination')} · $to",
            key: const ValueKey('quick-transfer-destination'),
            style: Theme.of(context).textTheme.titleSmall,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.f2): () =>
          _close(_QuickChoice.options),
    },
    child: AlertDialog(
      title: Text(
        context.commanderTr('{0} {1} item(s) to:', [
          context.commanderTr(widget.label),
          widget.count,
        ]),
      ),
      scrollable: true,
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _route(context),
            const SizedBox(height: 8),
            widget.moveChoices != null
                ? MoveDestinationField(
                    fieldKey: const ValueKey('quick-transfer-target'),
                    controller: _controller,
                    choices: widget.moveChoices!,
                    autofocus: true,
                    decoration: const InputDecoration(isDense: true),
                    onChanged: (text) => setState(() {
                      _selectedFolder = widget.moveChoices!.resolve(
                        text,
                        preferred: widget.targetSide,
                        relativeBase: widget.sourceSide,
                      );
                    }),
                    onSelected: (folder) =>
                        setState(() => _selectedFolder = folder),
                    onSubmit: () => _close(_QuickChoice.start),
                  )
                : TextField(
                    key: const ValueKey('quick-transfer-target'),
                    controller: _controller,
                    autofocus: true,
                    onSubmitted: (_) => _close(_QuickChoice.start),
                  ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('quick-transfer-options'),
          onPressed: () => _close(_QuickChoice.options),
          child: Text('${context.commanderTr('Options…')} (F2)'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.commanderTr('Cancel')),
        ),
        FilledButton(
          key: const ValueKey('quick-transfer-start'),
          onPressed: () => _close(_QuickChoice.start),
          child: Text(context.commanderTr(widget.label)),
        ),
      ],
    ),
  );
}

/// F5/F6: a one-line target box (Enter starts, "Options…" opens the full
/// dialog). It closes as soon as the transfer is queued.
Future<void> showQuickFileOperation(
  BuildContext context,
  WidgetRef ref,
  PanelSide side,
  List<FileItem> files, {
  required FileOperationKind kind,
}) async {
  if (files.isEmpty) return;
  final opposite = _opposite(side);
  final targetPanel = ref.read(panelProvider(opposite));
  final sourcePanel = ref.read(panelProvider(side));
  PanelFileOrigin? capture(PanelNotifier panel) {
    try {
      return panel.captureCurrentOrigin();
    } on StateError {
      return null;
    }
  }

  final oppositeOrigin = capture(targetPanel);
  final currentOrigin =
      kind == FileOperationKind.move && !sourcePanel.showingSearchResults
      ? capture(sourcePanel)
      : null;
  final targetOrigin = oppositeOrigin ?? currentOrigin;
  if (targetPanel.isInArchive ||
      sourcePanel.isInArchive ||
      targetOrigin == null) {
    await showFileOperationDialog(context, ref, side, files, kind: kind);
    return;
  }
  final targetSide = oppositeOrigin != null ? opposite : side;
  final target = targetOrigin.source.currentPath;
  final sourceIsCurrent = sourcePanel.captureOperationSession();
  final moveChoices = kind == FileOperationKind.move
      ? MoveFolderChoices(side, {
          if (currentOrigin != null) side: currentOrigin,
          if (oppositeOrigin != null) opposite: oppositeOrigin,
        }, (side) => ref.read(panelProvider(side)))
      : null;
  final label = kind == FileOperationKind.copy ? 'Copy' : 'Move';
  if (!context.mounted) return;
  final result = await showDialog<_QuickTransferResult>(
    context: context,
    builder: (_) => _QuickTransferDialog(
      target: target,
      label: label,
      count: files.length,
      targetSide: targetSide,
      sourceSide: side,
      sourceLabel: sourcePanel.directorySource?.displayName ?? '',
      targetLabel: targetOrigin.source.displayName,
      moveChoices: moveChoices,
    ),
  );
  if (result == null || !context.mounted || !sourceIsCurrent()) return;
  final destination = result.destination;
  // Never recapture the opposite pane after confirmation. The user reviewed
  // a particular folder and account, which may have disconnected meanwhile.
  final reviewedOrigin = destination?.origin ?? targetOrigin;
  final reviewedSide = destination?.side ?? targetSide;
  final destinationPath =
      destination?.path ??
      (result.target.trim().isEmpty || result.target == target
          ? null
          : result.target);
  if (result.choice == _QuickChoice.options) {
    await showFileOperationDialog(
      context,
      ref,
      side,
      files,
      kind: kind,
      destinationOrigin: reviewedOrigin,
      initialDestinationSide: reviewedSide,
      destinationPath: destinationPath,
    );
    return;
  }
  await startFileOperationDirect(
    context,
    ref,
    side,
    files,
    kind: kind,
    destinationOrigin: reviewedOrigin,
    destinationSide: reviewedSide,
    destinationPath: destinationPath,
  );
}
