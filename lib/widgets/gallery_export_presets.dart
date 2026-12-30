import 'package:flutter/material.dart';

import '../services/gallery_export_presets.dart';
import '../services/gallery_export_service.dart';

enum _PresetAction { save, delete }

class GalleryExportPresetPicker extends StatefulWidget {
  const GalleryExportPresetPicker({
    super.key,
    required this.enabled,
    required this.readOptions,
    required this.onApply,
  });

  final bool enabled;
  final GalleryConversionOptions? Function() readOptions;
  final ValueChanged<GalleryConversionOptions> onApply;

  @override
  State<GalleryExportPresetPicker> createState() =>
      _GalleryExportPresetPickerState();
}

class _GalleryExportPresetPickerState extends State<GalleryExportPresetPicker> {
  static const _store = GalleryExportPresetStore();

  List<GalleryExportPreset> _custom = const [];
  bool _writing = false;

  bool get _german => Localizations.localeOf(context).languageCode == 'de';
  String _t(String english, String german) => _german ? german : english;

  String get _fullResolution => _t(
    GalleryExportPreset.fullResolutionJpeg.name,
    'JPEG in voller Auflösung',
  );

  @override
  void initState() {
    super.initState();
    _load().catchError((Object _) {
      // Built-in presets are still available if preferences cannot be read.
    });
  }

  Future<void> _load() async {
    final presets = await _store.load();
    if (mounted) setState(() => _custom = presets);
  }

  @override
  Widget build(BuildContext context) => PopupMenuButton<Object>(
    enabled: widget.enabled && !_writing,
    tooltip: _t('Export presets', 'Exportvorlagen'),
    onSelected: _select,
    itemBuilder: (context) => [
      PopupMenuItem(
        value: GalleryExportPreset.fullResolutionJpeg,
        child: Text(_fullResolution),
      ),
      const PopupMenuItem(
        value: GalleryExportPreset.jpeg2048,
        child: Text('2048 px JPEG'),
      ),
      if (_custom.isNotEmpty) const PopupMenuDivider(),
      for (final preset in _custom)
        PopupMenuItem(value: preset, child: Text(preset.name)),
      const PopupMenuDivider(),
      PopupMenuItem(
        value: _PresetAction.save,
        child: Text(
          _t('Save current settings…', 'Aktuelle Einstellungen speichern…'),
        ),
      ),
      if (_custom.isNotEmpty)
        PopupMenuItem(
          value: _PresetAction.delete,
          child: Text(_t('Delete preset…', 'Vorlage löschen…')),
        ),
    ],
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.bookmark_border, size: 18),
          const SizedBox(width: 6),
          Text(_t('Presets', 'Vorlagen')),
          const Icon(Icons.arrow_drop_down),
        ],
      ),
    ),
  );

  Future<void> _select(Object selection) async {
    if (!mounted || !widget.enabled || _writing) return;
    switch (selection) {
      case final GalleryExportPreset preset:
        widget.onApply(preset.options);
      case _PresetAction.save:
        await _save();
      case _PresetAction.delete:
        await _delete();
    }
  }

  Future<void> _save() async {
    final options = widget.readOptions();
    if (options == null) return;
    final form = GlobalKey<FormState>();
    var name = '';
    final reserved = {
      _fullResolution.toLowerCase(),
      GalleryExportPreset.fullResolutionJpeg.name.toLowerCase(),
      GalleryExportPreset.jpeg2048.name.toLowerCase(),
      for (final preset in _custom) preset.name.toLowerCase(),
    };
    final entered = await showDialog<String>(
      context: context,
      builder: (context) {
        void submit() {
          if (form.currentState!.validate()) {
            Navigator.pop(context, name.trim());
          }
        }

        return AlertDialog(
          title: Text(_t('Save export preset', 'Exportvorlage speichern')),
          content: Form(
            key: form,
            child: TextFormField(
              autofocus: true,
              decoration: InputDecoration(labelText: _t('Name', 'Name')),
              maxLength: GalleryExportPresetStore.maxNameLength,
              onChanged: (value) => name = value,
              onFieldSubmitted: (_) => submit(),
              validator: (value) {
                final label = value?.trim() ?? '';
                if (label.isEmpty) {
                  return _t('Enter a name.', 'Namen eingeben.');
                }
                if (reserved.contains(label.toLowerCase())) {
                  return _t(
                    'This name is in use.',
                    'Dieser Name ist bereits vergeben.',
                  );
                }
                return null;
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(_t('Cancel', 'Abbrechen')),
            ),
            FilledButton(
              onPressed: submit,
              child: Text(_t('Save', 'Speichern')),
            ),
          ],
        );
      },
    );
    if (!mounted || entered == null) return;
    await _write(() async {
      final result = await _store.save(entered, options);
      if (mounted && result == GalleryExportPresetSaveResult.duplicateName) {
        _notice(
          _t('This name is in use.', 'Dieser Name ist bereits vergeben.'),
        );
      }
    });
  }

  Future<void> _delete() async {
    final name = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(_t('Delete export preset', 'Exportvorlage löschen')),
        children: [
          for (final preset in _custom)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, preset.name),
              child: Text(preset.name),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context),
            child: Text(_t('Cancel', 'Abbrechen')),
          ),
        ],
      ),
    );
    if (!mounted || name == null) return;
    await _write(() => _store.delete(name));
  }

  Future<void> _write(Future<void> Function() update) async {
    setState(() => _writing = true);
    try {
      await update();
      await _load();
    } catch (_) {
      if (mounted) {
        _notice(
          _t(
            'Export presets could not be updated.',
            'Exportvorlagen konnten nicht aktualisiert werden.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _writing = false);
    }
  }

  void _notice(String message) {
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(message)));
  }
}
