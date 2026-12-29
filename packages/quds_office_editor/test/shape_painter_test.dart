import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

void main() {
  /// Which of [places] have the color of the shape, if it is drawn into a
  /// box of 100 points.
  Future<String> painted(PmlShape shape, List<Offset> places) async {
    final images = VisualImageCache();
    addTearDown(images.dispose);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..drawColor(const Color(0xFFFFFFFF), BlendMode.src);
    OfficeShapePainter(
      const OfficeSurfaceConfig(),
      images: images,
    ).paint(canvas, shape, const Rect.fromLTWH(10, 10, 100, 100));
    final image = await recorder.endRecording().toImage(120, 120);
    final bytes = (await image.toByteData())!;
    image.dispose();
    return [
      for (final place in places)
        bytes.getUint8((place.dy.toInt() * 120 + place.dx.toInt()) * 4 + 1) <
                128
            ? 'x'
            : '-',
    ].join();
  }

  PmlShape shape(
    PmlShapePreset preset, {
    List<PmlPathPoint>? path,
    bool flipH = false,
    bool flipV = false,
    int rot = 0,
  }) => PmlShape(
    id: 2,
    name: 'It',
    preset: preset,
    fillColor: 'C00000',
    path: path,
    pathWidth: path == null ? null : 10,
    pathHeight: path == null ? null : 10,
    transform: PmlTransform(flipH: flipH, flipV: flipV, rot: rot),
  );

  testWidgets('shapes are turned over and around', (tester) async {
    await tester.runAsync(() async {
      const topAndBottom = [Offset(20, 14), Offset(20, 104)];
      const triangle = PmlShapePreset.triangle;
      expect(await painted(shape(triangle), topAndBottom), '-x');
      expect(await painted(shape(triangle, flipV: true), topAndBottom), 'x-');
      expect(await painted(shape(triangle, rot: 10800000), topAndBottom), 'x-');
      // Half of a square, whose other half is empty.
      const corner = [
        PmlPathPoint(0, 0, move: true),
        PmlPathPoint(10, 10),
        PmlPathPoint(0, 10),
        PmlPathPoint(0, 0, close: true),
      ];
      const sides = [Offset(20, 80), Offset(100, 80)];
      const free = PmlShapePreset.freeform;
      expect(await painted(shape(free, path: corner), sides), 'x-');
      expect(
        await painted(shape(free, path: corner, flipH: true), sides),
        '-x',
      );
    });
  });

  testWidgets('lines have their arrows', (tester) async {
    await tester.runAsync(() async {
      final line = shape(PmlShapePreset.connector)
        ..fillColor = ''
        ..strokeColor = '000000'
        ..strokeWidth = 4
        ..transform = const PmlTransform(flipV: true);
      // Beside the line, near its end at the top right.
      const places = [Offset(100, 15), Offset(20, 105)];
      expect(await painted(line, places), '--');
      line.lineEnd = PmlLineEnd.triangle;
      expect(await painted(line, places), 'x-');
      line.lineStart = PmlLineEnd.triangle;
      expect(await painted(line, places), 'xx');
    });
  });
}
