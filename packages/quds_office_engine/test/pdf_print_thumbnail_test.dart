import 'dart:io';

import 'package:image/image.dart' as img;
import 'package:quds_office_engine/src/pdf/pdf_image.dart';
import 'package:test/test.dart';

void main() {
  test('dense worksheet JPEGs use the macOS print thumbnail', () {
    final image = img.Image(width: 63, height: 15)
      ..clear(img.ColorRgb8(180, 90, 45));
    final raster = PdfImageCodec.decodeJpeg(img.encodeJpg(image))!;
    expect(
      PdfImageCodec.worksheetPrintThumbnail(
        raster,
        widthPoints: 12,
        heightPoints: 3,
      ),
      isNull,
    );
    final thumbnail = PdfImageCodec.worksheetPrintThumbnail(
      raster,
      widthPoints: 10,
      heightPoints: 2,
    );
    if (!Platform.isMacOS) {
      expect(thumbnail, isNull);
      return;
    }
    expect(thumbnail, isNotNull);
    final thumbnailRaster = thumbnail!;
    expect((thumbnailRaster.width, thumbnailRaster.height), (32, 8));
    expect(thumbnailRaster.isJpeg, isFalse);
    expect(thumbnailRaster.rgb.length, 32 * 8 * 3);
    final center = (4 * 32 + 16) * 3;
    expect(thumbnailRaster.rgb[center], closeTo(180, 3));
    expect(thumbnailRaster.rgb[center + 1], closeTo(90, 3));
    expect(thumbnailRaster.rgb[center + 2], closeTo(45, 3));
  });
}
