// Opt in with QUDS_PDF_SCROLL_BENCHMARK=1. See docs/PDF.md for the workload.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart' hide PdfRaster;
import 'package:quds_office_editor/src/editor_pdf/pdf_raster.dart';

const _benchPages = 29;
const _sourceWidth = 1600;
const _sourceHeight = 2200;
const _scale = 1.125;
const _page = PdfBox(llx: 0, lly: 0, urx: 612, ury: 792);

List<PdfDisplayList> _scans() {
  final rgb = Uint8List(_sourceWidth * _sourceHeight * 3);
  final rgba = Uint8List(_sourceWidth * _sourceHeight * 4);
  for (var y = 0; y < _sourceHeight; y++) {
    for (var x = 0; x < _sourceWidth; x++) {
      final index = y * _sourceWidth + x;
      final shade = x % 140 < 80 && y % 64 < 24 ? 45 : 235;
      rgb[index * 3] = shade;
      rgb[index * 3 + 1] = shade;
      rgb[index * 3 + 2] = shade;
      rgba[index * 4] = shade;
      rgba[index * 4 + 1] = shade;
      rgba[index * 4 + 2] = shade;
      rgba[index * 4 + 3] = y % 64 < 24 ? 160 : 255;
    }
  }
  return List.generate(_benchPages, (index) {
    final alpha = index.isOdd;
    return PdfDisplayList(
      page: PdfPageInfo(index: index, mediaBox: _page, cropBox: _page),
      ops: [
        PdfDrawImage(
          x: 0,
          y: 0,
          width: 612,
          height: 792,
          bytes: Uint8List.sublistView(alpha ? rgba : rgb),
          pixelWidth: _sourceWidth,
          pixelHeight: _sourceHeight,
          hasAlpha: alpha,
        ),
      ],
    );
  });
}

Map<String, int> _distribution(List<int> samples) {
  final sorted = [...samples]..sort();
  int percentile(double p) => sorted[(sorted.length * p).ceil() - 1];
  return {
    'samples': samples.length,
    'p50Us': percentile(0.50),
    'p95Us': percentile(0.95),
    'maxUs': sorted.last,
  };
}

void _scroll(WidgetTester tester, double dy) {
  tester.binding.handlePointerEvent(
    PointerScrollEvent(
      position: const Offset(380, 270),
      scrollDelta: Offset(0, dy),
      kind: PointerDeviceKind.trackpad,
    ),
  );
}

Future<void> _waitForRaster(
  WidgetTester tester,
  Set<int> rendered,
  int page,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 8));
  while (!rendered.contains(page) && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 1));
    await tester.pump(const Duration(milliseconds: 1));
  }
  expect(rendered, contains(page));
  await tester.pump();
}

void main() {
  testWidgets('timed scrolling through raw PDF scans', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(760, 540);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final key = GlobalKey();
    final pages = _scans();
    final rendered = <int>{};
    final viewport = VirtualViewport(
      scale: _scale,
      origin: const Offset(0, 144),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: RepaintBoundary(
          key: key,
          child: PdfCanvasView(
            lists: pages,
            viewport: viewport,
            scale: _scale,
            config: const OfficeSurfaceConfig(),
            showScrollIndicators: false,
            onRender: rendered.add,
          ),
        ),
      ),
    );
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;

    Future<int> readback() async {
      final watch = Stopwatch()..start();
      final image = await boundary.toImage();
      image.dispose();
      return watch.elapsedMicroseconds;
    }

    final coldRgb = <int>[];
    final coldRgba = <int>[];
    final coldReady = <int>[];
    final coldRgbReady = <int>[];
    final coldRgbaReady = <int>[];
    final coldReadback = <int>[];
    final warmUi = <int>[];
    final warmReadback = <int>[];
    final scanDecode = <int>[];
    await tester.runAsync(() async {
      await _waitForRaster(tester, rendered, 0);
      for (var page = 1; page < pages.length; page++) {
        final origin = PdfPageLayout.stackTop(pages, page, _scale) + 120;
        final watch = Stopwatch()..start();
        _scroll(tester, origin - viewport.origin.dy);
        await tester.pump(const Duration(milliseconds: 8));
        final uiMicros = watch.elapsedMicroseconds;
        await _waitForRaster(tester, rendered, page);
        final readyMicros = watch.elapsedMicroseconds;
        final rasterMicros = await readback();
        if (page <= 4) continue;
        (page.isEven ? coldRgb : coldRgba).add(uiMicros);
        coldReady.add(readyMicros);
        (page.isEven ? coldRgbReady : coldRgbaReady).add(readyMicros);
        coldReadback.add(rasterMicros);
      }
      for (var step = 0; step < 68; step++) {
        final watch = Stopwatch()..start();
        _scroll(tester, step.isEven ? 3.25 : -3.25);
        await tester.pump(const Duration(milliseconds: 8));
        final uiMicros = watch.elapsedMicroseconds;
        final rasterMicros = await readback();
        if (step < 8) continue;
        warmUi.add(uiMicros);
        warmReadback.add(rasterMicros);
      }
      for (var page = 0; page < 14; page++) {
        final op = pages[page].ops.single as PdfDrawImage;
        final watch = Stopwatch()..start();
        final image = await PdfRaster.decodeAsync(op);
        image.dispose();
        if (page >= 2) scanDecode.add(watch.elapsedMicroseconds);
      }
    });
    final result = {
      'coldRgbUi': _distribution(coldRgb),
      'coldRgbaUi': _distribution(coldRgba),
      'coldImageAndTileReady': _distribution(coldReady),
      'coldRgbReady': _distribution(coldRgbReady),
      'coldRgbaReady': _distribution(coldRgbaReady),
      'coldOffscreenReadback': _distribution(coldReadback),
      'warmUi': _distribution(warmUi),
      'warmOffscreenReadback': _distribution(warmReadback),
      'standaloneScanDecode': _distribution(scanDecode),
    };
    // Machine-readable for baseline/candidate comparison.
    // ignore: avoid_print
    print('PDF_SCROLL_BENCHMARK ${jsonEncode(result)}');
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: Platform.environment['QUDS_PDF_SCROLL_BENCHMARK'] != '1');

  testWidgets('timed final scan raster after a burst of page jumps', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(760, 540);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final scans = _scans();
    final rendered = <int>{};
    final elapsed = <int>[];
    final burstUi = <int>[];

    for (var trial = 0; trial < 7; trial++) {
      final pages = scans.toList();
      final viewport = VirtualViewport(
        scale: _scale,
        origin: const Offset(0, 144),
      );
      rendered.clear();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: PdfCanvasView(
            key: ValueKey(trial),
            lists: pages,
            viewport: viewport,
            scale: _scale,
            config: const OfficeSurfaceConfig(),
            showScrollIndicators: false,
            onRender: rendered.add,
          ),
        ),
      );

      await tester.runAsync(() async {
        await _waitForRaster(tester, rendered, 0);
        const destination = 18;
        for (var page = 1; page <= destination; page++) {
          final origin = PdfPageLayout.stackTop(pages, page, _scale) + 120;
          final watch = Stopwatch()..start();
          _scroll(tester, origin - viewport.origin.dy);
          await tester.pump(const Duration(milliseconds: 1));
          if (trial > 0) burstUi.add(watch.elapsedMicroseconds);
        }
        final readyWatch = Stopwatch()..start();
        await _waitForRaster(tester, rendered, destination);
        if (trial > 0) elapsed.add(readyWatch.elapsedMicroseconds);
      });
    }

    final result = {
      'burstInputThroughPaint': _distribution(burstUi),
      'finalRasterAfterBurst': _distribution(elapsed),
    };
    // ignore: avoid_print
    print('PDF_SCROLL_BURST_BENCHMARK ${jsonEncode(result)}');
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: Platform.environment['QUDS_PDF_SCROLL_BENCHMARK'] != '1');
}
