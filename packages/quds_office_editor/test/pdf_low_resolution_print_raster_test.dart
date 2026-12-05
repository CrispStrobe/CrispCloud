import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';
import 'package:quds_office_editor/src/editor_pdf/pdf_font_faces.dart';

const _fixture =
    '../quds_office_engine/test/fixtures/pdf_security/r6-low-geometry.pdf';

const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFklEQVR42mPUWCDCwMDAxMDAwMDA'
    'AAAKjgDgKo4NpAAAAABJRU5ErkJggg==';
const _jpeg =
    '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEB'
    'AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQH/2wBDAQEBAQEBAQEBAQEBAQEBAQEBAQEB'
    'AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQH/wAARCAACAAIDASIA'
    'AhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAn/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFQEB'
    'AQAAAAAAAAAAAAAAAAAACQr/xAAUEQEAAAAAAAAAAAAAAAAAAAAA/9oADAMBAAIRAxEAPwCA4CmA'
    'c7//2Q==';
const _jpegMask =
    '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEB'
    'AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQH/wAALCAACAAIBAREA/8QAFAABAAAAAAAA'
    'AAAAAAAAAAAACv/EABQQAQAAAAAAAAAAAAAAAAAAAAD/2gAIAQEAAD8AP+//2Q==';

List<int> _pixel(
  Uint8List rgba,
  PdfLowResolutionPrintPageSpec spec,
  double x,
  double y,
) {
  final offset =
      ((y * spec.pixelHeight).floor() * spec.pixelWidth +
          (x * spec.pixelWidth).floor()) *
      4;
  return rgba.sublist(offset, offset + 4);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late PdfFile file;
  setUp(() {
    file = PdfFile.open(File(_fixture).readAsBytesSync());
    PdfFontFaces.debugReset();
  });
  tearDown(PdfFontFaces.debugReset);

  test('prints protected pages at their planned physical dimensions', () async {
    final specs = PdfLowResolutionPrint.plan(file, [0, 1]);
    expect((specs.first.pixelWidth, specs.first.pixelHeight), (155, 55));
    expect((specs.last.pixelWidth, specs.last.pixelHeight), (500, 333));

    final first = await rasterizePdfLowResolutionPrintPage(
      file.printDisplayList(0),
      specs.first,
    );
    expect(first.length, specs.first.pixelWidth * specs.first.pixelHeight * 4);
    expect(
      List.generate(
        first.length ~/ 4,
        (i) => first[i * 4],
      ).where((red) => red < 128),
      isNotEmpty,
    );
    final second = await rasterizePdfLowResolutionPrintPage(
      file.printDisplayList(1),
      specs.last,
    );
    expect(_pixel(second, specs.last, .5, .5), [0, 128, 255, 255]);
  });

  for (final (rotation, markedX, markedY) in [
    (0, .125, .125),
    (90, .875, .125),
    (180, .875, .875),
    (270, .125, .875),
  ]) {
    test(
      'places opaque and transparent image pixels at rotation $rotation',
      () async {
        final current = file.pageAt(0).rotate;
        file.rotatePage(0, rotation - current);
        final spec = PdfLowResolutionPrint.plan(file, [0]).single;
        final page = spec.sourcePage;
        final quarterW = page.cropBox.width / 4;
        final quarterH = page.cropBox.height / 4;
        final list = PdfDisplayList(
          page: page,
          ops: [
            PdfDrawImage(
              x: 0,
              y: 0,
              width: quarterW,
              height: quarterH,
              pixelWidth: 1,
              pixelHeight: 1,
              bytes: Uint8List.fromList([20, 140, 50]),
            ),
            PdfDrawImage(
              x: quarterW,
              y: quarterH,
              width: quarterW * 2,
              height: quarterH * 2,
              pixelWidth: 1,
              pixelHeight: 1,
              hasAlpha: true,
              bytes: Uint8List.fromList([20, 140, 50, 128]),
            ),
          ],
        );
        final rgba = await rasterizePdfLowResolutionPrintPage(list, spec);
        expect(_pixel(rgba, spec, markedX, markedY), [20, 140, 50, 255]);
        expect(_pixel(rgba, spec, 1 - markedX, 1 - markedY), [
          255,
          255,
          255,
          255,
        ]);
        final center = _pixel(rgba, spec, .5, .5);
        expect(center[0], closeTo(137, 1));
        expect(center[1], closeTo(197, 1));
        expect(center[2], closeTo(152, 1));
        expect(center[3], 255);
      },
    );
  }

  test('awaits PNG and JPEG with soft-mask decoding before painting', () async {
    final spec = PdfLowResolutionPrint.plan(file, [1]).single;
    final page = spec.sourcePage;
    final halfWidth = page.width / 2;
    final list = PdfDisplayList(
      page: page,
      ops: [
        PdfDrawImage(
          x: 0,
          y: 0,
          width: halfWidth,
          height: page.height,
          bytes: base64Decode(_png),
        ),
        PdfDrawImage(
          x: halfWidth,
          y: 0,
          width: halfWidth,
          height: page.height,
          jpeg: true,
          bytes: base64Decode(_jpeg),
          softMaskJpeg: base64Decode(_jpegMask),
        ),
      ],
    );
    final rgba = await rasterizePdfLowResolutionPrintPage(list, spec);
    expect(_pixel(rgba, spec, .25, .5), [40, 160, 20, 255]);
    final masked = _pixel(rgba, spec, .75, .5);
    expect(masked[0], closeTo(195, 2));
    expect(masked[1], closeTo(207, 2));
    expect(masked[2], closeTo(241, 2));
    expect(masked[3], 255);
  });

  test(
    'rejects a stale page, incomplete interpreter result and bad image',
    () async {
      final spec = PdfLowResolutionPrint.plan(file, [0]).single;
      await expectLater(
        rasterizePdfLowResolutionPrintPage(file.printDisplayList(1), spec),
        throwsFormatException,
      );
      await expectLater(
        rasterizePdfLowResolutionPrintPage(
          PdfDisplayList(
            page: spec.sourcePage,
            issues: const {PdfPageRenderIssue.imageStream},
          ),
          spec,
        ),
        throwsFormatException,
      );
      await expectLater(
        rasterizePdfLowResolutionPrintPage(
          PdfDisplayList(
            page: spec.sourcePage,
            ops: [
              PdfDrawImage(
                x: 0,
                y: 0,
                width: 10,
                height: 10,
                pixelWidth: 2,
                pixelHeight: 2,
                hasAlpha: true,
                bytes: Uint8List(15),
              ),
            ],
          ),
          spec,
        ),
        throwsFormatException,
      );
    },
  );

  test('waits for embedded fonts and rejects a failed registration', () async {
    final start = Completer<void>();
    final loading = Completer<void>();
    PdfFontFaces.debugLoadFont = (_, _) {
      start.complete();
      return loading.future;
    };
    final spec = PdfLowResolutionPrint.plan(file, [0]).single;
    final list = PdfDisplayList(
      page: spec.sourcePage,
      ops: [
        PdfDrawText(
          x: 3,
          y: 4,
          size: 12,
          color: 0xff000000,
          text: 'Font',
          fontBytes: Uint8List(28),
        ),
      ],
    );
    final raster = rasterizePdfLowResolutionPrintPage(list, spec);
    final failure = expectLater(raster, throwsFormatException);
    await start.future;
    loading.completeError(const FormatException('Test face rejected'));
    await failure;
  });
}
