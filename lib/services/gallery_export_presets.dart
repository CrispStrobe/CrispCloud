import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../utils/async_lock.dart';
import 'gallery_export_service.dart';

class GalleryExportPreset {
  const GalleryExportPreset(this.name, this.options);

  final String name;
  final GalleryConversionOptions options;

  static const fullResolutionJpeg = GalleryExportPreset(
    'Full-resolution JPEG',
    GalleryConversionOptions(),
  );

  static const jpeg2048 = GalleryExportPreset(
    '2048 px JPEG',
    GalleryConversionOptions(maxWidth: 2048, maxHeight: 2048),
  );
}

enum GalleryExportPresetSaveResult { saved, duplicateName }

class GalleryExportPresetStore {
  const GalleryExportPresetStore();

  static const key = 'gallery.exportPresets.v1';
  static const maxNameLength = 80;
  static final _lock = AsyncLock();

  Future<List<GalleryExportPreset>> load() async {
    return _load(await SharedPreferences.getInstance()).values.toList();
  }

  Future<GalleryExportPresetSaveResult> save(
    String name,
    GalleryConversionOptions options,
  ) => _lock.synchronized(() async {
    final trimmed = name.trim();
    final encoded = _encode(options);
    if (!_validName(trimmed) || _decode(encoded) == null) {
      throw ArgumentError('Invalid photo export preset.');
    }
    final preferences = await SharedPreferences.getInstance();
    final presets = _load(preferences);
    final id = trimmed.toLowerCase();
    if (presets.containsKey(id) ||
        id == GalleryExportPreset.fullResolutionJpeg.name.toLowerCase() ||
        id == GalleryExportPreset.jpeg2048.name.toLowerCase()) {
      return GalleryExportPresetSaveResult.duplicateName;
    }
    presets[id] = GalleryExportPreset(trimmed, options);
    await _write(preferences, presets.values);
    return GalleryExportPresetSaveResult.saved;
  });

  Future<void> delete(String name) => _lock.synchronized(() async {
    final preferences = await SharedPreferences.getInstance();
    final presets = _load(preferences);
    if (presets.remove(name.trim().toLowerCase()) != null) {
      await _write(preferences, presets.values);
    }
  });

  static bool _validName(String name) =>
      name.isNotEmpty && name.length <= maxNameLength;

  static Map<String, GalleryExportPreset> _load(SharedPreferences preferences) {
    final raw = preferences.get(key);
    if (raw is! String) return {};
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return {};
    }
    if (decoded is! Map<String, dynamic>) return {};
    final presets = <String, GalleryExportPreset>{};
    for (final entry in decoded.entries) {
      final name = entry.key.trim();
      final options = _decode(entry.value);
      if (_validName(name) && options != null) {
        presets.putIfAbsent(
          name.toLowerCase(),
          () => GalleryExportPreset(name, options),
        );
      }
    }
    return presets;
  }

  static Future<void> _write(
    SharedPreferences preferences,
    Iterable<GalleryExportPreset> presets,
  ) async {
    final encoded = jsonEncode({
      for (final preset in presets) preset.name: _encode(preset.options),
    });
    if (!await preferences.setString(key, encoded)) {
      // SharedPreferences updates its cache before writing to its backend.
      await preferences.reload();
      throw StateError('Photo export presets could not be saved.');
    }
  }

  static Map<String, Object?> _encode(GalleryConversionOptions options) => {
    'format': options.format.name,
    'quality': options.quality,
    'maxWidth': options.maxWidth,
    'maxHeight': options.maxHeight,
    'allowUpscale': options.allowUpscale,
    'quarterTurns': options.quarterTurns,
    'flipHorizontal': options.flipHorizontal,
    'flipVertical': options.flipVertical,
    'brightness': options.brightness,
    'contrast': options.contrast,
    'saturation': options.saturation,
  };

  static GalleryConversionOptions? _decode(Object? value) {
    if (value is! Map<String, dynamic>) return null;
    final format = switch (value['format']) {
      'jpeg' => GalleryExportFormat.jpeg,
      'png' => GalleryExportFormat.png,
      _ => null,
    };
    final quality = value['quality'];
    final width = value['maxWidth'];
    final height = value['maxHeight'];
    final upscale = value['allowUpscale'];
    final turns = value['quarterTurns'];
    final flipHorizontal = value['flipHorizontal'];
    final flipVertical = value['flipVertical'];
    final brightness = _color(value['brightness']);
    final contrast = _color(value['contrast']);
    final saturation = _color(value['saturation']);
    final maxDimension = GalleryExportLimits.nativeFolder.maxDimension;
    bool validDimension(Object? dimension) =>
        dimension == null ||
        dimension is int && dimension > 0 && dimension <= maxDimension;
    if (format == null ||
        quality is! int ||
        quality < 1 ||
        quality > 100 ||
        !validDimension(width) ||
        !validDimension(height) ||
        upscale is! bool ||
        turns is! int ||
        turns < 0 ||
        turns > 3 ||
        flipHorizontal is! bool ||
        flipVertical is! bool ||
        brightness == null ||
        contrast == null ||
        saturation == null) {
      return null;
    }
    return GalleryConversionOptions(
      format: format,
      quality: quality,
      maxWidth: width as int?,
      maxHeight: height as int?,
      allowUpscale: upscale,
      quarterTurns: turns,
      flipHorizontal: flipHorizontal,
      flipVertical: flipVertical,
      brightness: brightness,
      contrast: contrast,
      saturation: saturation,
    );
  }

  static double? _color(Object? value) =>
      value is num && value.isFinite && value >= 0 && value <= 2
      ? value.toDouble()
      : null;
}
