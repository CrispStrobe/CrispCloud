import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:quds_office_engine/pdf_file.dart';

import 'paint_pdf_display_list.dart';
import 'pdf_font_faces.dart';
import 'pdf_page_rotation.dart';
import 'pdf_raster.dart';

/// Paints a print display list into opaque RGBA pixels at the size authorized
/// by [spec]. The engine's restricted print plan supplies the dimensions.
///
/// Missing images or failed embedded font loads fail the page instead of
/// freezing a screen placeholder or a transient font substitution into print.
Future<Uint8List> rasterizePdfLowResolutionPrintPage(
  PdfDisplayList list,
  PdfLowResolutionPrintPageSpec spec,
) async {
  final page = list.page;
  final source = spec.sourcePage;
  final rasterWidth = spec.pixelWidth;
  final rasterHeight = spec.pixelHeight;
  final crop = page.cropBox;
  final expectedCrop = source.cropBox;
  if (list.failed ||
      page.index != source.index ||
      page.rotate != source.rotate ||
      page.width <= 0 ||
      page.height <= 0 ||
      !page.width.isFinite ||
      !page.height.isFinite ||
      crop.llx != expectedCrop.llx ||
      crop.lly != expectedCrop.lly ||
      crop.urx != expectedCrop.urx ||
      crop.ury != expectedCrop.ury) {
    throw const FormatException(
      'Print page does not match the approved layout',
    );
  }

  const maxDecodedImagePixels = 32 * 1024 * 1024;
  var remainingImagePixels = maxDecodedImagePixels;
  final images = <PdfRasterKey, ui.Image>{};
  final fonts = Set<Uint8List>.identity();
  try {
    for (final op in list.ops) {
      if (op is PdfDrawText && op.angle.abs() <= 0.01) {
        final bytes = op.fontBytes;
        if (bytes != null) fonts.add(bytes);
      }
      if (op is PdfDrawImage) {
        final key = PdfRaster.keyFor(op);
        if (images.containsKey(key)) continue;
        final image = await PdfRaster.decodeAsync(
          op,
          maxPixels: remainingImagePixels,
        );
        images[key] = image;
        remainingImagePixels -= image.width * image.height;
      }
    }
    await Future.wait(fonts.map(PdfFontFaces.waitForEmbeddedFace));
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    final bounds = ui.Rect.fromLTWH(
      0,
      0,
      rasterWidth.toDouble(),
      rasterHeight.toDouble(),
    );
    try {
      canvas.drawRect(bounds, ui.Paint()..color = const ui.Color(0xFFFFFFFF));
      canvas.clipRect(bounds);
      canvas.scale(rasterWidth / page.width, rasterHeight / page.height);
      applyPdfPageRotation(canvas, page);
      PaintPdfDisplayList.paint(
        canvas,
        list,
        resolveImage: (op) => images[PdfRaster.keyFor(op)],
      );
    } on Object {
      recorder.endRecording().dispose();
      rethrow;
    }
    final picture = recorder.endRecording();
    try {
      final image = await picture.toImage(rasterWidth, rasterHeight);
      try {
        final pixels = await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        if (pixels == null) {
          throw const FormatException('Could not read the print raster');
        }
        return Uint8List.sublistView(pixels);
      } finally {
        image.dispose();
      }
    } finally {
      picture.dispose();
    }
  } finally {
    for (final image in images.values) {
      image.dispose();
    }
  }
}
