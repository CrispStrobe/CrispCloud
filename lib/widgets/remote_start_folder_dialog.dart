import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../l10n/panel_header_strings.dart';
import '../providers/panel_provider.dart';
import '../services/panel_source_service.dart';
import '../services/remote_start_folder.dart';

Future<void> showRemoteStartFolderDialog(
  BuildContext context,
  PanelFileOrigin origin,
) async {
  final source = origin.source;
  if (source is! RemotePanelSource ||
      !origin.isCurrent ||
      !origin.storageReference.persistent) {
    return;
  }
  final preference = await RemoteStartFolder.read(source.client);
  if (!context.mounted || !origin.isCurrent) return;
  final hasHome = RemoteStartFolder.homeProvider(source.client) != null;
  await showDialog<void>(
    context: context,
    builder: (_) => _StartFolderDialog(origin, preference, hasHome),
  );
}

class _StartFolderDialog extends StatefulWidget {
  const _StartFolderDialog(this.origin, this.preference, this.hasHome);
  final PanelFileOrigin origin;
  final RemoteStartFolder preference;
  final bool hasHome;

  @override
  State<_StartFolderDialog> createState() => _StartFolderDialogState();
}

class _StartFolderDialogState extends State<_StartFolderDialog> {
  late RemoteStartMode mode = widget.preference.mode;
  late final path = TextEditingController(
    text: mode == RemoteStartMode.custom
        ? widget.preference.path
        : widget.origin.source.currentPath,
  );
  String? error;
  bool saving = false;

  @override
  void dispose() {
    path.dispose();
    super.dispose();
  }

  Future<void> save() async {
    final origin = widget.origin;
    if (!origin.isCurrent) {
      setState(() => error = 'Reconnect this account and try again.');
      return;
    }
    final target = mode == RemoteStartMode.last
        ? widget.origin.source.currentPath
        : path.text;
    if (mode == RemoteStartMode.custom &&
        !RemoteStartFolder.validPath(target, origin.storageReference.root)) {
      setState(() => error = 'Enter a valid path.');
      return;
    }
    setState(() => saving = true);
    try {
      await RemoteStartFolder(mode, path: target).save(origin.storageReference);
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(() {
          saving = false;
          error = 'Could not save start folder.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = PanelHeaderStrings(context).text;
    final l = AppLocalizations.of(context)!;
    return AlertDialog(
      scrollable: true,
      title: Text(t('Start folder')),
      content: SizedBox(
        width: 390,
        child: RadioGroup<RemoteStartMode>(
          groupValue: mode,
          onChanged: (value) {
            if (value == null || saving) return;
            setState(() {
              mode = value;
              error = null;
            });
          },
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.origin.source.displayName,
                style: Theme.of(context).textTheme.labelLarge,
              ),
              for (final option in RemoteStartMode.values)
                if (option != RemoteStartMode.home || widget.hasHome)
                  RadioListTile<RemoteStartMode>(
                    contentPadding: EdgeInsets.zero,
                    value: option,
                    title: Text(
                      t(switch (option) {
                        RemoteStartMode.home => 'Server home folder',
                        RemoteStartMode.last => 'Last visited folder',
                        RemoteStartMode.custom => 'Specific folder',
                        RemoteStartMode.root => 'Storage root',
                      }),
                    ),
                  ),
              if (mode == RemoteStartMode.custom)
                TextField(
                  key: const ValueKey('custom-start-folder'),
                  controller: path,
                  enabled: !saving,
                  autocorrect: false,
                  decoration: InputDecoration(
                    labelText: t('Absolute folder path'),
                  ),
                  onSubmitted: (_) => save(),
                ),
              if (error != null)
                Text(
                  t(error!),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.cancel),
        ),
        FilledButton(onPressed: saving ? null : save, child: Text(l.save)),
      ],
    );
  }
}
