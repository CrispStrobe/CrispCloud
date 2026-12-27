import 'dart:convert';
import 'package:flutter/material.dart';
import 'word_zotero_strings.dart';

class ZoteroTransferDialog extends StatefulWidget {
  const ZoteroTransferDialog({
    super.key,
    required this.run,
    required this.browse,
  });
  final Future<String> Function(List<String>) run;
  final Future<String?> Function(bool directory) browse;
  @override
  State<ZoteroTransferDialog> createState() => _TransferState();
}

class _TransferState extends State<ZoteroTransferDialog> {
  final library = TextEditingController(),
      zip = TextEditingController(),
      other = TextEditingController();
  String mode = 'verify';
  bool busy = false, linked = false;
  String message = '';
  String? restored;

  @override
  void dispose() {
    for (final field in [library, zip, other]) {
      field.dispose();
    }
    super.dispose();
  }

  Widget pathField(
    TextEditingController field,
    String label, {
    bool directory = false,
    bool canPick = true,
  }) => TextField(
    controller: field,
    enabled: !busy,
    onChanged: (_) => setState(() {
      message = '';
      restored = null;
    }),
    decoration: InputDecoration(
      labelText: zt(label),
      suffixIcon: canPick
          ? IconButton(
              tooltip: zt('Browse'),
              icon: const Icon(Icons.folder_open),
              onPressed: busy
                  ? null
                  : () async {
                      final path = await widget.browse(directory);
                      if (mounted && path != null) {
                        setState(() {
                          field.text = path;
                          message = '';
                          restored = null;
                        });
                      }
                    },
            )
          : null,
    ),
  );

  Future<void> execute({bool load = false}) async {
    if (busy) return;
    final dir = library.text.trim(),
        file = zip.text.trim(),
        second = other.text.trim();
    final useLibrary =
        mode == 'restore' ||
        mode == 'export' ||
        (mode == 'verify' && dir.isNotEmpty);
    if (!file.startsWith('/') ||
        (useLibrary && !dir.startsWith('/')) ||
        (mode == 'compare' && !second.startsWith('/'))) {
      setState(() => message = zt('Use absolute paths.'));
      return;
    }
    setState(() {
      busy = true;
      message = '';
    });
    try {
      if (load) {
        final csl = await widget.run(['--library', restored!, 'csl']);
        if (mounted) Navigator.pop(context, csl);
        return;
      }
      final output = await widget.run([
        if (useLibrary) ...['--library', dir],
        mode,
        file,
        if (mode == 'compare') second,
        if (mode == 'export' && linked) '--include-linked',
      ]);
      if (!mounted) return;
      final report = jsonDecode(output) as Map<String, dynamic>;
      if (mode == 'compare') {
        final changes = report['changes'] as Map<String, dynamic>;
        message = changes.isEmpty
            ? zt('No changes.')
            : const JsonEncoder.withIndent('  ').convert(changes);
      } else {
        message = zt('{} records, {} files, {} unresolved links.', [
          report['records'] as int,
          report['files'] as int,
          (report['unresolved'] as List).length,
        ]);
        if (mode == 'restore' && report['verified'] == true) {
          restored = dir;
          final identities =
              report['citationIdentities'] as Map<String, dynamic>?;
          final verified = zt(
            'Restore verified. Existing document citations still refer to the original library.',
          );
          message += '\n$verified';
          if (identities != null) {
            final summary = zt(
              '{} changed citation IDs, {} added, {} missing.',
              [
                for (final k in ['changed', 'added', 'missing'])
                  (identities[k] as List).length,
              ],
            );
            message += '\n$summary';
          }
        }
      }
    } catch (e) {
      if (mounted) {
        message = zt(
          e is FormatException && zoteroTranslations.containsKey(e.message)
              ? e.message
              : 'Operation failed. Check the ZIP, library path and Zotero installation. New destinations must not exist.',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: AlertDialog(
      title: Text(zt('Manage Zotero libraries')),
      content: SizedBox(
        width: 510,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              DropdownButton<String>(
                value: mode,
                isExpanded: true,
                items: [
                  for (final e in const {
                    'verify': 'Verify ZIP',
                    'compare': 'Compare ZIPs',
                    'export': 'Export library',
                    'restore': 'Restore library',
                  }.entries)
                    DropdownMenuItem(value: e.key, child: Text(zt(e.value))),
                ],
                onChanged: busy
                    ? null
                    : (value) => setState(() {
                        mode = value!;
                        message = '';
                        restored = null;
                        linked = false;
                        library.clear();
                        zip.clear();
                        other.clear();
                      }),
              ),
              if (mode != 'compare')
                pathField(
                  library,
                  mode == 'restore'
                      ? 'New library directory'
                      : mode == 'verify'
                      ? 'Managed library (optional)'
                      : 'Managed library',
                  directory: true,
                  canPick: mode != 'restore',
                ),
              pathField(
                zip,
                mode == 'export' ? 'New ZIP path' : 'ZIP archive',
                canPick: mode != 'export',
              ),
              if (mode == 'compare') pathField(other, 'Second ZIP archive'),
              if (mode == 'export')
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: linked,
                  onChanged: busy ? null : (v) => setState(() => linked = v!),
                  title: Text(zt('Copy accessible linked files')),
                ),
              const SizedBox(height: 12),
              if (busy) const LinearProgressIndicator(),
              if (message.isNotEmpty) SelectableText(message),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(context),
          child: Text(zt('Close')),
        ),
        if (restored != null)
          FilledButton(
            onPressed: busy ? null : () => execute(load: true),
            child: Text(zt('Load restored references')),
          )
        else
          FilledButton(
            onPressed: busy ? null : () => execute(),
            child: Text(zt('Run')),
          ),
      ],
    ),
  );
}
