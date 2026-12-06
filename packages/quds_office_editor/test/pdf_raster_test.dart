import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/src/editor_pdf/pdf_raster.dart';
import 'package:quds_office_engine/pdf_file.dart';

void main() {
  for (final (label, width, height) in [('small', 4, 1), ('large', 800, 700)]) {
    testWidgets('$label raw PDF images retain RGB and premultiplied RGBA', (
      tester,
    ) async {
      await tester.runAsync(() async {
        for (final alpha in [false, true]) {
          final channels = alpha ? 4 : 3;
          final bytes = Uint8List(width * height * channels + 4);
          final rgb = alpha
              ? [160, 96, 32, 255, 160, 96, 32, 128, 160, 96, 32, 0]
              : [160, 96, 32, 80, 48, 16, 0, 0, 0];
          bytes.setRange(0, rgb.length, rgb);

          final image = await PdfRaster.decodeAsync(
            PdfDrawImage(
              x: 0,
              y: 0,
              width: 40,
              height: 40,
              bytes: bytes,
              pixelWidth: width,
              pixelHeight: height,
              hasAlpha: alpha,
            ),
          );
          try {
            final rgba = (await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!;
            expect(image.width, width);
            expect(image.height, height);
            expect(Uint8List.sublistView(rgba, 0, 12), [
              160,
              96,
              32,
              255,
              80,
              48,
              16,
              alpha ? 128 : 255,
              0,
              0,
              0,
              alpha ? 0 : 255,
            ]);
            expect(bytes.sublist(0, rgb.length), rgb);
          } finally {
            image.dispose();
          }
        }
      });
    });
  }

  testWidgets('encoded images are decoded within the raster pixel budget', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.drawRect(
        ui.Rect.fromLTWH(0, 0, 100, 100),
        ui.Paint()..color = const ui.Color(0xff336699),
      );
      final picture = recorder.endRecording();
      final source = await picture.toImage(100, 100);
      final png = await source.toByteData(format: ui.ImageByteFormat.png);
      source.dispose();
      picture.dispose();
      final image = await PdfRaster.decodeAsync(
        PdfDrawImage(
          x: 0,
          y: 0,
          width: 40,
          height: 40,
          bytes: png!.buffer.asUint8List(),
        ),
        maxPixels: 200 * 200,
      );
      try {
        expect(image.width * image.height, lessThanOrEqualTo(200 * 200));
        expect(image.width, greaterThan(0));
        expect(image.height, greaterThan(0));
      } finally {
        image.dispose();
      }
    });
  });

  testWidgets('a queued scan can be skipped and decoded on a later visit', (
    tester,
  ) async {
    final scan = PdfDrawImage(
      x: 0,
      y: 0,
      width: 40,
      height: 40,
      bytes: Uint8List(800 * 700 * 3),
      pixelWidth: 800,
      pixelHeight: 700,
    );
    await tester.runAsync(() async {
      var visible = true;
      final active = PdfRaster.decodeAsync(scan);
      final waiting = PdfRaster.decodeAsync(scan, stillNeeded: () => visible);
      visible = false;
      await expectLater(waiting, throwsA(isA<PdfRasterDecodeCancelled>()));
      (await active).dispose();

      visible = true;
      final retried = await PdfRaster.decodeAsync(
        scan,
        stillNeeded: () => visible,
      );
      try {
        expect(retried.width, 800);
        expect(retried.height, 700);
      } finally {
        retried.dispose();
      }
    });
  }, skip: kIsWeb);
}
