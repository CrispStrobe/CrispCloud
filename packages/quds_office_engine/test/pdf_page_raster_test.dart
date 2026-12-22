import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

PdfDisplayList _page(List<PdfPaintOp> ops, {int rotate = 0}) => PdfDisplayList(
  page: PdfPageInfo(
    index: 0,
    mediaBox: const PdfBox(llx: 0, lly: 0, urx: 100, ury: 50),
    cropBox: const PdfBox(llx: 0, lly: 0, urx: 100, ury: 50),
    rotate: rotate,
  ),
  ops: ops,
);

List<PdfPathVerb> _rect(double x, double y, double w, double h) => [
  PdfPathVerb(PdfPathKind.move, x, y),
  PdfPathVerb(PdfPathKind.line, x + w, y),
  PdfPathVerb(PdfPathKind.line, x + w, y + h),
  PdfPathVerb(PdfPathKind.line, x, y + h),
  const PdfPathVerb(PdfPathKind.close, 0, 0),
];

bool _white((int, int, int) p) => p.$1 == 255 && p.$2 == 255 && p.$3 == 255;

void main() {
  test('fills a rectangle with anti-aliased edges on white', () {
    final image = PdfPageRaster.render(
      _page([PdfFillPath(points: _rect(10.5, 10, 20, 10), color: 0xFFFF0000)]),
    );
    expect((image.width, image.height), (100, 50));
    expect(image.pixel(20, 15), (255, 0, 0));
    expect(_white(image.pixel(5, 5)), isTrue);
    // Half the pixel at x = 10 is covered.
    final (r, g, b) = image.pixel(10, 15);
    expect(r, 255);
    expect(g, inInclusiveRange(120, 135));
    expect(b, g);
  });

  test('scale, even-odd holes and alpha blending', () {
    final ring = [..._rect(0, 0, 40, 40), ..._rect(10, 10, 20, 20)];
    final image = PdfPageRaster.render(
      _page([
        PdfFillPath(points: ring, color: 0xFF000000, evenOdd: true),
        PdfFillPath(points: _rect(60, 0, 20, 20), color: 0x80000000),
      ]),
      scale: 2,
    );
    expect((image.width, image.height), (200, 100));
    expect(image.pixel(10, 10), (0, 0, 0));
    expect(_white(image.pixel(40, 40)), isTrue);
    final (gray, _, _) = image.pixel(140, 20);
    expect(gray, inInclusiveRange(124, 130));
  });

  test('nonzero fills overlapping contours', () {
    final image = PdfPageRaster.render(
      _page([
        PdfFillPath(
          points: [..._rect(0, 0, 40, 40), ..._rect(10, 10, 20, 20)],
          color: 0xFF0000FF,
        ),
      ]),
    );
    expect(image.pixel(20, 20), (0, 0, 255));
  });

  test('strokes with width, caps and dashes', () {
    final image = PdfPageRaster.render(
      _page([
        PdfStrokePath(
          points: const [
            PdfPathVerb(PdfPathKind.move, 10, 10),
            PdfPathVerb(PdfPathKind.line, 90, 10),
          ],
          color: 0xFF00FF00,
          width: 4,
        ),
        PdfStrokePath(
          points: const [
            PdfPathVerb(PdfPathKind.move, 10, 30),
            PdfPathVerb(PdfPathKind.line, 90, 30),
          ],
          color: 0xFF000000,
          width: 2,
          dash: [10, 10],
        ),
        PdfStrokePath(
          points: const [
            PdfPathVerb(PdfPathKind.move, 50, 40),
            PdfPathVerb(PdfPathKind.cubic, 60, 50, 70, 30, 80, 40),
          ],
          color: 0xFF000000,
          cap: 1,
        ),
      ]),
    );
    expect(image.pixel(50, 9), (0, 255, 0));
    expect(image.pixel(50, 11), (0, 255, 0));
    expect(_white(image.pixel(50, 13)), isTrue);
    // Butt caps end at the path ends.
    expect(_white(image.pixel(8, 10)), isTrue);
    expect(image.pixel(15, 30), (0, 0, 0));
    expect(_white(image.pixel(25, 30)), isTrue);
    expect(image.pixel(35, 30), (0, 0, 0));
    var curve = 0;
    for (var y = 35; y < 50; y++) {
      for (var x = 48; x < 82; x++) {
        if (!_white(image.pixel(x, y))) curve++;
      }
    }
    expect(curve, greaterThan(20));
  });

  test('clips with save and restore', () {
    final image = PdfPageRaster.render(
      _page([
        const PdfSaveGState(),
        PdfClipPath(points: _rect(0, 0, 50, 50)),
        PdfFillPath(points: _rect(0, 0, 100, 25), color: 0xFF000000),
        const PdfRestoreGState(),
        PdfFillPath(points: _rect(0, 25, 100, 25), color: 0xFFFF0000),
      ]),
    );
    expect(image.pixel(25, 10), (0, 0, 0));
    expect(_white(image.pixel(75, 10)), isTrue);
    expect(image.pixel(75, 40), (255, 0, 0));
  });

  test('applies /Rotate like the viewer', () {
    final image = PdfPageRaster.render(
      _page([
        PdfFillPath(points: _rect(0, 0, 10, 10), color: 0xFF000000),
      ], rotate: 90),
    );
    expect((image.width, image.height), (50, 100));
    // The top-left corner turns to the top-right.
    expect(image.pixel(45, 5), (0, 0, 0));
    expect(_white(image.pixel(5, 5)), isTrue);
  });

  test('draws raw images through their placement', () {
    final pixels = Uint8List.fromList([
      255, 0, 0, 0, 0, 255, //
      0, 255, 0, 0, 0, 0,
    ]);
    final image = PdfPageRaster.render(
      _page([
        PdfDrawImage(
          x: 0,
          y: 0,
          width: 40,
          height: 40,
          bytes: pixels,
          pixelWidth: 2,
          pixelHeight: 2,
        ),
        PdfDrawImage(
          x: 60,
          y: 0,
          width: 20,
          height: 20,
          bytes: Uint8List(0),
          placeholder: true,
        ),
      ]),
    );
    expect(image.pixel(2, 2), (255, 0, 0));
    expect(image.pixel(38, 2), (0, 0, 255));
    expect(image.pixel(2, 38), (0, 255, 0));
    expect(image.pixel(38, 38), (0, 0, 0));
    expect(image.imagesSkipped, 1);
    expect(_white(image.pixel(70, 10)), isFalse);
  });

  test('draws text from TrueType outlines and encodes PNG', () {
    final bytes = File(
      '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
    ).readAsBytesSync();
    final font = SfntFont.parse(bytes);
    final image = PdfPageRaster.render(
      _page([
        // Embedded face: the top of the em box is at y = 10.
        PdfDrawText(
          x: 5,
          y: 10,
          size: 20,
          color: 0xFF000000,
          text: 'H',
          fontBytes: bytes,
        ),
        // Host face from the resolver, with synthetic bold.
        PdfDrawText(
          x: 40,
          y: 10,
          size: 20,
          color: 0xFF000000,
          text: 'HH',
          fontFamily: 'Helvetica',
          bold: true,
        ),
      ]),
      scale: 2,
      fonts: (family, {required bold, required italic}) => [
        PdfRasterFace(font),
      ],
    );
    int ink(int x0, int y0, int x1, int y1) {
      var n = 0;
      for (var y = y0; y < y1; y++) {
        for (var x = x0; x < x1; x++) {
          if (!_white(image.pixel(x, y))) n++;
        }
      }
      return n;
    }

    // The "H" stands on the baseline at y = 30 (60 px) and is ~14 pt tall.
    expect(ink(10, 34, 40, 58), greaterThan(100));
    expect(ink(0, 0, 200, 28), 0);
    expect(ink(0, 64, 200, 100), 0);
    // Left stem of the H is solid black.
    final stem = image.pixel(15, 50);
    expect(stem.$1, lessThan(60));
    expect(ink(80, 34, 160, 58), greaterThan(ink(10, 34, 40, 58)));
    expect(image.glyphsMissing, 0);

    final png = image.toPng();
    final decoded = img.decodePng(png)!;
    expect((decoded.width, decoded.height), (200, 100));
    final p = decoded.getPixel(15, 50);
    expect(p.r, stem.$1);
  });
}
