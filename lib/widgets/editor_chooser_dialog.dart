import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/commander_strings.dart';
import '../l10n/external_editing_strings.dart';
import '../models/file_item.dart';
import '../models/panel_side.dart';
import '../providers/panel_provider.dart';
import '../services/crisp_office_launcher.dart';
import '../services/editor_kind.dart';
import '../services/panel_source_service.dart';
import '../services/pdf_open_preferences.dart';
import '../utils/file_editability.dart';
import 'external_editing_actions.dart';
import 'file_context_menu.dart' show openListedFileWithSystemEditor;
import 'file_editor_dialog.dart' show showFileEditorDialog;
import 'file_origin_actions.dart';
import 'hex_editor_dialog.dart' show showHexEditorDialog;
import 'legacy_word_conversion_action.dart';
import 'pdf_editor_dialog.dart';

enum _OtherEditorAction { external, office, convert }

/// Alternate editors for the same file targeted by the built-in Edit action.
Future<void> showEditorChooser(
  BuildContext context,
  WidgetRef ref,
  FileItem file,
  PanelSide side, {
  PanelFileOrigin? sourceOrigin,
  bool offerSystemEditor = true,
}) async {
  if (file.isFolder) return;
  final panel = ref.read(panelProvider(side));
  final origin = sourceOrigin ?? panel.originForOperation(file);
  if (origin == null || !origin.isCurrent) return;

  final canUseNative =
      !kIsWeb && file.path != null && origin.source is LocalPanelSource;
  final legacyWord = isLegacyWordFileName(file.name);
  final external = ExternalEditingMenuAction.capture(context, ref, side, [
    file,
  ]);
  final choice = await showDialog<Object>(
    context: context,
    animationStyle: AnimationStyle.noAnimation,
    builder: (dialogContext) => SimpleDialog(
      title: Text(context.commanderTr('Edit with…')),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
          child: Text(
            file.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(dialogContext).textTheme.bodySmall,
          ),
        ),
        if (isPdfFileName(file.name))
          for (final backend in PdfEditorBackend.values)
            _option(
              dialogContext,
              Icons.picture_as_pdf_outlined,
              context.commanderTr(pdfEditorBackendLabel(backend)),
              backend,
            ),
        if (legacyWord) ...[
          if (canUseNative)
            _option(
              dialogContext,
              Icons.open_in_new,
              context.commanderTr('Open in CrispOffice'),
              _OtherEditorAction.office,
            ),
          _option(
            dialogContext,
            Icons.auto_fix_high,
            context.commanderTr('Convert to DOCX…'),
            _OtherEditorAction.convert,
          ),
        ],
        _option(
          dialogContext,
          Icons.code,
          context.commanderTr('Edit as Text'),
          EditorKind.text,
        ),
        _option(
          dialogContext,
          Icons.hexagon_outlined,
          context.commanderTr('Edit as Hex'),
          EditorKind.hex,
        ),
        if (canUseNative && offerSystemEditor)
          _option(
            dialogContext,
            Icons.open_in_new,
            context.commanderTr('Edit (System Editor)'),
            EditorKind.system,
          ),
        if (external != null)
          _option(
            dialogContext,
            Icons.edit_note,
            ExternalEditingStrings(context).text('openAction'),
            _OtherEditorAction.external,
          ),
      ],
    ),
  );
  try {
    if (choice == null || !context.mounted) return;
    requireCurrentOrigin(origin);
    switch (choice) {
      case final PdfEditorBackend backend:
        await showPdfEditorDialog(context, ref, file, side, backend: backend);
      case EditorKind.text:
        await showFileEditorDialog(context, ref, file, side, forceText: true);
      case EditorKind.hex:
        await showHexEditorDialog(context, ref, file, side);
      case EditorKind.system:
        await openListedFileWithSystemEditor(
          context,
          ref,
          file,
          sourceOrigin: origin,
        );
      case _OtherEditorAction.external:
        await external!.open();
      case _OtherEditorAction.office:
        await withNativeFileAction(ref, origin, [file.path!], () async {
          final opened = await ref
              .read(crispOfficeLauncherProvider)
              .open(file.path!);
          if (!opened && context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  context.commanderTr('CrispOffice could not be opened'),
                ),
              ),
            );
          }
        });
      case _OtherEditorAction.convert:
        await showLegacyWordConversionForFile(
          context,
          ref,
          file,
          side,
          origin: origin,
        );
    }
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            !origin.isCurrent
                ? context.commanderTr(
                    'The original file account is no longer connected.',
                  )
                : error.toString(),
          ),
        ),
      );
    }
  } finally {
    external?.menuClosed();
  }
}

Widget _option(
  BuildContext context,
  IconData icon,
  String title,
  Object value,
) {
  return SimpleDialogOption(
    onPressed: () => Navigator.of(context).pop(value),
    child: Row(
      children: [
        Icon(icon, size: 20),
        const SizedBox(width: 12),
        Expanded(child: Text(title)),
      ],
    ),
  );
}
