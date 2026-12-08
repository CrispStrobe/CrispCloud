import 'dart:io';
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
              bytes: bytes.asUnmodifiableView(),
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

  testWidgets('raw downsampling respects the budget and keeps alpha', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final rgba = Uint8List(20 * 4);
      rgba.setRange(0, 4, [160, 96, 32, 128]);
      final image = await PdfRaster.decodeAsync(
        PdfDrawImage(
          x: 0,
          y: 0,
          width: 20,
          height: 1,
          pixelWidth: 20,
          pixelHeight: 1,
          hasAlpha: true,
          bytes: rgba,
        ),
        maxPixels: 3,
      );
      try {
        expect((image.width, image.height), (3, 1));
        final data = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        expect(Uint8List.sublistView(data, 0, 4), [80, 48, 16, 128]);
      } finally {
        image.dispose();
      }
    });
  });

  testWidgets('encoded strips stay within budget and can be cancelled', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      ui.Canvas(
        recorder,
      ).drawPaint(ui.Paint()..color = const ui.Color(0xff336699));
      final picture = recorder.endRecording();
      final source = await picture.toImage(200, 1);
      final data = (await source.toByteData(format: ui.ImageByteFormat.png))!;
      source.dispose();
      picture.dispose();
      final op = PdfDrawImage(
        x: 0,
        y: 0,
        width: 200,
        height: 1,
        bytes: Uint8List.sublistView(data),
      );
      await expectLater(
        PdfRaster.decodeAsync(op, maxPixels: 0),
        throwsFormatException,
      );
      var checks = 0;
      await expectLater(
        PdfRaster.decodeAsync(op, stillNeeded: () => ++checks == 1),
        throwsA(isA<PdfRasterDecodeCancelled>()),
      );
      final image = await PdfRaster.decodeAsync(op, maxPixels: 3);
      try {
        expect((image.width, image.height), (3, 1));
      } finally {
        image.dispose();
      }
    });
  });

  testWidgets('raw pixels that resemble a PNG prefix still decode as raw', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final op = PdfDrawImage(
        x: 0,
        y: 0,
        width: 3,
        height: 1,
        pixelWidth: 3,
        pixelHeight: 1,
        bytes: Uint8List.fromList([137, 80, 78, 71, 0, 1, 2, 3, 4]),
      );
      expect(PdfRaster.isOpaqueScan(op), isTrue);
      final image = await PdfRaster.decodeAsync(op);
      try {
        final data = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        expect(Uint8List.sublistView(data, 0, 8), [
          137,
          80,
          78,
          255,
          71,
          0,
          1,
          255,
        ]);
      } finally {
        image.dispose();
      }
    });
  });

  test('raster cache keys distinguish masks and pixel interpretation', () {
    final bytes = Uint8List(16);
    final mask = Uint8List(4);
    PdfDrawImage op({
      Uint8List? softMask,
      bool hasAlpha = false,
      double x = 0,
    }) => PdfDrawImage(
      x: x,
      y: 0,
      width: 3,
      height: 1,
      pixelWidth: 3,
      pixelHeight: 1,
      bytes: bytes,
      softMaskJpeg: softMask,
      hasAlpha: hasAlpha,
    );
    expect(
      PdfRaster.keyFor(op(softMask: mask)),
      PdfRaster.keyFor(op(softMask: mask, x: 10)),
    );
    expect(PdfRaster.keyFor(op()), isNot(PdfRaster.keyFor(op(softMask: mask))));
    expect(PdfRaster.keyFor(op()), isNot(PdfRaster.keyFor(op(hasAlpha: true))));
  });

  testWidgets('large JPEG mask preserves scaled pixels and can be retried', (
    tester,
  ) async {
    const fixtures = 'test/fixtures/pdf_raster';
    final op = PdfDrawImage(
      x: 0,
      y: 0,
      width: 40,
      height: 40,
      jpeg: true,
      pixelWidth: 768,
      pixelHeight: 512,
      bytes: File('$fixtures/masked-color.jpg').readAsBytesSync(),
      softMaskJpeg: File('$fixtures/halves-mask.jpg').readAsBytesSync(),
    );
    await tester.runAsync(() async {
      var checks = 0;
      await expectLater(
        PdfRaster.decodeAsync(op, stillNeeded: () => ++checks < 4),
        throwsA(isA<PdfRasterDecodeCancelled>()),
      );
      final image = await PdfRaster.decodeAsync(op, stillNeeded: () => true);
      try {
        expect((image.width, image.height), (768, 512));
        final data = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        List<int> pixel(int x, int y) {
          final offset = (y * image.width + x) * 4;
          return List.generate(4, (channel) => data.getUint8(offset + channel));
        }

        expect(pixel(383, 256), [0, 0, 0, 0]);
        expect(pixel(384, 256), [
          closeTo(80, 1),
          closeTo(48, 1),
          closeTo(16, 1),
          128,
        ]);
        expect(pixel(767, 511), pixel(384, 256));
      } finally {
        image.dispose();
      }
    });
  }, skip: kIsWeb);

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
