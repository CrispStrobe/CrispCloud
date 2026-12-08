import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

PdfDisplayList _transformedPage() {
  final source = Uint8List.fromList([
    for (var y = 0; y < 16; y++)
      for (var x = 0; x < 16; x++) ...[x < 8 ? 255 : 0, 0, x < 8 ? 0 : 255],
  ]);
  final canvas = PdfCanvas(100, 100)
    ..rotateAround(50, 50, 90)
    ..scaleAround(50, 50, -1, 1)
    ..drawImage('Im1', 0, 0, 100, 100);
  final doc = PdfDocument();
  doc.pages.add(
    PdfPage(
      width: 100,
      height: 100,
      content: canvas.toStream(),
      images: [
        PdfEmbeddedImage(name: 'Im1', width: 16, height: 16, bytes: source),
      ],
    ),
  );
  return PdfFile.open(doc.save()).displayList(0);
}

Future<(int, int)> _topAndBottom(
  RenderRepaintBoundary boundary,
  int pageTop,
) async {
  final image = await boundary.toImage();
  try {
    final rgba = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    int rgbAt(int y) {
      final i = ((y + pageTop) * image.width + image.width ~/ 2) * 4;
      return (rgba.getUint8(i) << 16) |
          (rgba.getUint8(i + 1) << 8) |
          rgba.getUint8(i + 2);
    }

    return (rgbAt(25), rgbAt(75));
  } finally {
    image.dispose();
  }
}

void main() {
  for (final thumbnail in [false, true]) {
    testWidgets(
      'shared bytes keep distinct alpha modes (thumbnail: $thumbnail)',
      (tester) async {
        const box = PdfBox(llx: 0, lly: 0, urx: 100, ury: 100);
        final bytes = Uint8List.fromList([230, 28, 17, 0]);
        PdfDrawImage image(double y, {required bool alpha}) => PdfDrawImage(
          x: 0,
          y: y,
          width: 100,
          height: 50,
          bytes: bytes,
          pixelWidth: 1,
          pixelHeight: 1,
          hasAlpha: alpha,
        );
        final page = PdfDisplayList(
          page: const PdfPageInfo(index: 0, mediaBox: box, cropBox: box),
          ops: [image(0, alpha: false), image(50, alpha: true)],
        );
        final top = thumbnail
            ? 0
            : PdfPageLayout.stackTop([page], 0, 1).round();
        final key = GlobalKey();
        var rendered = false;
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Center(
              child: RepaintBoundary(
                key: key,
                child: SizedBox(
                  width: 100,
                  height: 100.0 + top,
                  child: thumbnail
                      ? PdfPageThumb(list: page)
                      : PdfCanvasView(
                          lists: [page],
                          viewport: VirtualViewport(),
                          scale: 1,
                          config: const OfficeSurfaceConfig(),
                          showScrollIndicators: false,
                          onRender: (_) => rendered = true,
                        ),
                ),
              ),
            ),
          ),
        );
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        await tester.runAsync(() async {
          late (int, int) colors;
          final timeout = DateTime.now().add(const Duration(seconds: 8));
          do {
            await Future<void>.delayed(const Duration(milliseconds: 10));
            await tester.pump();
            colors = await _topAndBottom(boundary, top);
          } while ((!thumbnail && !rendered || colors.$1 != 0xe61c11) &&
              DateTime.now().isBefore(timeout));
          expect(colors, (0xe61c11, 0xffffff));
        });
      },
    );
  }

  for (final preview in [false, true]) {
    testWidgets(
      'rotated and flipped pixels in ${preview ? 'the print preview' : 'the PDF canvas raster'}',
      (tester) async {
        final page = _transformedPage();
        final placement = page.ops.whereType<PdfDrawImage>().single;
        expect(placement.transform, isNotNull);
        expect((placement.width, placement.height), (100, 100));
        final lists = [page];
        final pageTop = preview
            ? 0
            : PdfPageLayout.stackTop(lists, 0, 1).round();
        var rasterReady = false;
        final key = GlobalKey();
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Center(
              child: RepaintBoundary(
                key: key,
                child: SizedBox(
                  width: 100,
                  height: 100.0 + pageTop,
                  child: preview
                      ? PdfPageThumb(list: page)
                      : PdfCanvasView(
                          lists: lists,
                          viewport: VirtualViewport(scale: 1),
                          scale: 1,
                          config: const OfficeSurfaceConfig(),
                          showScrollIndicators: false,
                          onRender: (_) => rasterReady = true,
                        ),
                ),
              ),
            ),
          ),
        );
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        await tester.runAsync(() async {
          late (int, int) colors;
          final timeout = DateTime.now().add(const Duration(seconds: 8));
          do {
            await Future<void>.delayed(const Duration(milliseconds: 10));
            await tester.pump();
            colors = await _topAndBottom(boundary, pageTop);
          } while ((!preview && !rasterReady ||
                  colors == (0xe0e4ea, 0xe0e4ea)) &&
              DateTime.now().isBefore(timeout));
          if (!preview) expect(rasterReady, isTrue);
          expect(colors, (0x0000ff, 0xff0000));
        });
      },
    );
  }
}
