import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

bool isHeifName(String name) => const {
  'heic',
  'heif',
  'heics',
  'heifs',
}.contains(name.split('.').last.toLowerCase());

/// HEIF and video both use ISO BMFF. Inspect the ftyp brands before assigning
/// a media player. Only the first box and bytes present in the prefix count.
bool isHeifHeader(Uint8List header) {
  if (header.length < 12 ||
      header[4] != 0x66 ||
      header[5] != 0x74 ||
      header[6] != 0x79 ||
      header[7] != 0x70) {
    return false;
  }
  final size =
      header[0] * 0x1000000 +
      header[1] * 0x10000 +
      header[2] * 0x100 +
      header[3];
  if (size < 16) return false;
  const brands = {
    'heic',
    'heix',
    'hevc',
    'hevx',
    'heim',
    'heis',
    'hevm',
    'hevs',
    'mif1',
    'msf1',
  };
  final major = String.fromCharCodes(header, 8, 12);
  if (major == 'avif' || major == 'avis') return false;
  if (brands.contains(major)) return true;
  final limit = size.clamp(0, header.length);
  for (var offset = 16; offset + 4 <= limit; offset += 4) {
    if (brands.contains(String.fromCharCodes(header, offset, offset + 4))) {
      return true;
    }
  }
  return false;
}

bool get hasNativeHeifBridge =>
    !kIsWeb &&
    const {
      TargetPlatform.macOS,
      TargetPlatform.iOS,
      TargetPlatform.windows,
    }.contains(defaultTargetPlatform);

bool get hasDesktopRasterBridge =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.windows);

String? nativeRasterFormat(String name) {
  if (isHeifName(name)) return 'heif';
  return switch (name.split('.').last.toLowerCase()) {
    'jpg' || 'jpeg' || 'jpe' => 'jpeg',
    'png' => 'png',
    _ => null,
  };
}

/// Byte-only channel. File access stays with the captured gallery source.
class HeifRaster {
  const HeifRaster(
    this.bytes,
    this.width,
    this.height,
    this.sourceWidth,
    this.sourceHeight,
    this.frameCount, {
    this.exportWidth,
    this.exportHeight,
  });

  final Uint8List bytes;
  final int width, height, sourceWidth, sourceHeight, frameCount;
  final int? exportWidth, exportHeight;

  static const channel = MethodChannel('crispcloud/heif');

  static Future<HeifRaster> convert(
    Uint8List bytes, {
    String inputFormat = 'heif',
    required String format,
    required int quality,
    required int maxInputPixels,
    required int maxOutputPixels,
    required int maxOutputBytes,
    required int maxDimension,
    int? maxWidth,
    int? maxHeight,
    bool allowUpscale = false,
    int quarterTurns = 0,
    bool flipHorizontal = false,
    bool flipVertical = false,
    double brightness = 1,
    double contrast = 1,
    double saturation = 1,
    bool preview = false,
  }) async {
    final result = await channel.invokeMapMethod<String, dynamic>('convert', {
      'bytes': bytes,
      'inputFormat': inputFormat,
      'format': format,
      'quality': quality,
      'allowUpscale': allowUpscale,
      'quarterTurns': quarterTurns,
      'flipHorizontal': flipHorizontal,
      'flipVertical': flipVertical,
      'brightness': brightness,
      'contrast': contrast,
      'saturation': saturation,
      if (preview) 'preview': true,
      if (maxWidth != null) 'maxWidth': maxWidth,
      if (maxHeight != null) 'maxHeight': maxHeight,
      'maxInputPixels': maxInputPixels,
      'maxOutputPixels': maxOutputPixels,
      'maxOutputBytes': maxOutputBytes,
      'maxDimension': maxDimension,
    });
    final data = result?['bytes'];
    int dimension(String key) {
      final value = result?[key];
      if (value is! int || value < 1 || value > maxDimension) {
        throw const FormatException('Invalid HEIF dimensions');
      }
      return value;
    }

    final width = dimension('width');
    final height = dimension('height');
    final sourceWidth = dimension('sourceWidth');
    final sourceHeight = dimension('sourceHeight');
    final frames = result?['frameCount'];
    final exportWidth = preview ? dimension('exportWidth') : width;
    final exportHeight = preview ? dimension('exportHeight') : height;
    if (sourceWidth * sourceHeight > maxInputPixels ||
        exportWidth * exportHeight > maxOutputPixels ||
        exportWidth > (maxWidth ?? maxDimension) ||
        exportHeight > (maxHeight ?? maxDimension) ||
        (preview && (width > 512 || height > 512)) ||
        data is! Uint8List ||
        data.isEmpty ||
        data.length > maxOutputBytes ||
        frames is! int ||
        frames < 1) {
      throw const FormatException('Invalid HEIF conversion result');
    }
    return HeifRaster(
      data,
      width,
      height,
      sourceWidth,
      sourceHeight,
      frames,
      exportWidth: exportWidth,
      exportHeight: exportHeight,
    );
  }
}
