import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/src/editor_pdf/paint_pdf_display_list.dart';
import 'package:quds_office_engine/pdf_file.dart';

const _box = PdfBox(llx: 0, lly: 0, urx: 72, ury: 72);

Future<Uint8List> _paint(List<PdfPathVerb> points, bool evenOdd) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawColor(const ui.Color(0xFFDCEFFE), ui.BlendMode.src);
  PaintPdfDisplayList.paint(
    canvas,
    PdfDisplayList(
      page: const PdfPageInfo(index: 0, mediaBox: _box, cropBox: _box),
      ops: [
        PdfFillPath(
          points: points,
          color: 0xA0239660,
          evenOdd: evenOdd,
          blend: PdfBlendMode.multiply,
        ),
      ],
    ),
  );
  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(72, 72);
    try {
      final rgba = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return Uint8List.sublistView(rgba);
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}

void main() {
  testWidgets('single rectangle pixels agree with general PDF paths', (
    tester,
  ) async {
    const clockwise = [
      PdfPathVerb(PdfPathKind.move, 12.25, 16.5),
      PdfPathVerb(PdfPathKind.line, 54.25, 16.5),
      PdfPathVerb(PdfPathKind.line, 54.25, 48.5),
      PdfPathVerb(PdfPathKind.line, 12.25, 48.5),
      PdfPathVerb(PdfPathKind.close, 0, 0),
    ];
    const counterclockwise = [
      PdfPathVerb(PdfPathKind.move, 54.25, 48.5),
      PdfPathVerb(PdfPathKind.line, 54.25, 16.5),
      PdfPathVerb(PdfPathKind.line, 12.25, 16.5),
      PdfPathVerb(PdfPathKind.line, 12.25, 48.5),
      PdfPathVerb(PdfPathKind.close, 0, 0),
    ];
    const skewed = [
      PdfPathVerb(PdfPathKind.move, 18, 12),
      PdfPathVerb(PdfPathKind.line, 54, 18),
      PdfPathVerb(PdfPathKind.line, 50, 50),
      PdfPathVerb(PdfPathKind.line, 14, 44),
      PdfPathVerb(PdfPathKind.close, 0, 0),
    ];
    await tester.runAsync(() async {
      for (final points in [clockwise, counterclockwise, skewed]) {
        for (final evenOdd in [false, true]) {
          final actual = await _paint(points, evenOdd);
          // An empty contour forces the general path branch and paints no area.
          final reference = await _paint([
            ...points,
            const PdfPathVerb(PdfPathKind.move, 0, 0),
          ], evenOdd);
          expect(actual, reference);
        }
      }
    });
  });
}
