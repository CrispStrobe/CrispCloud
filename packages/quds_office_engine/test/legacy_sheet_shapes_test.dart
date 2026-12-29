import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

/// Files that LibreOffice wrote for these tests, without private data.
void main() {
  Uint8List file(String name) =>
      File('test/fixtures/fidelity/$name').readAsBytesSync();
  SmlWorkbook saved(SmlWorkbook book) =>
      SheetDeserializer().readBytes(SheetSerializer().writeBytes(book));
  List<SheetShape> shapes(SmlWorkbook book) =>
      SheetShapes.of(book, book.firstSheet);

  for (final (state, book) in [
    ('read', LegacySheetReader.readBytes(file('legacy-shapes.xls'))),
    ('saved', saved(LegacySheetReader.readBytes(file('legacy-shapes.xls')))),
  ]) {
    group(state, () {
      final all = shapes(book);
      PmlShape named(String name) =>
          all.singleWhere((shape) => shape.shape.name == name).shape;

      test('all shapes are there, in their order', () {
        expect(all, hasLength(42));
        expect(all.take(4).map((shape) => shape.shape.name), [
          'star5',
          'right-brace',
          'cloud-callout',
          'round-rectangular-callout',
        ]);
        expect(book.firstSheet.cellA1('A3').value, 2);
      });

      test('they have their kind, their colors and their lines', () {
        final star = named('star5');
        expect(star.preset, PmlShapePreset.freeform);
        expect(star.fillColor, 'FFC000');
        expect(star.strokeColor, '1F4E79');
        expect(star.path, isNotEmpty);
        expect(named('heart').path.length, greaterThan(20));
        expect(named('hexagon').preset, PmlShapePreset.hexagon);
        expect(named('cloud-callout').fillColor, '');
        // The long side of a trapezoid is on top in old files.
        expect(named('trapezoid').transform.flipV, isTrue);
        final own = named('non-primitive');
        expect(own.preset, PmlShapePreset.freeform);
        expect(own.path.length, greaterThan(8));
        final line = all.singleWhere(
          (shape) => shape.shape.preset == PmlShapePreset.connector,
        );
        expect(line.shape.lineEnd, PmlLineEnd.triangle);
        expect(line.shape.lineStart, PmlLineEnd.none);
      });

      test('texts have their letters, places and directions', () {
        final box = named('Box');
        expect(box.text, 'Two kinds\nand שלום');
        final [first, last] = box.richText;
        final [two, space, kinds] = first.runs;
        expect((two.text, two.fontSizePt, two.bold), ('Two', 12, true));
        expect(two.color, 'C00000');
        expect(space.text, ' ');
        expect((kinds.text, kinds.fontSizePt), ('kinds', 9));
        expect((kinds.italic, kinds.bold), (true, false));
        expect(first.align, PmlTextAlign.left);
        expect(last.runs.map((run) => run.text).join(), 'and שלום');
      });

      test('they are where they were', () {
        final star = all.first;
        expect(star.start!.row, 2);
        final size = star.placeOn(book.firstSheet)!;
        expect(size.width / size.height, closeTo(2.4 / 1.8, 0.1));
      });
    });
  }

  test('shapes keep their order with charts', () {
    final book = LegacySheetReader.readBytes(file('legacy-chart-shapes.xls'));
    expect(book.firstSheet.drawings.single.visual.isChart, isTrue);
    for (final book in [book, saved(book)]) {
      final all = shapes(book);
      expect(book.firstSheet.drawings, hasLength(1));
      expect([
        for (final shape in all) shape.shape.name,
      ], containsAllInOrder(['Note', 'Oval', 'Arrow', 'Star', 'Elbow']));
      expect(all.map((shape) => shape.below).toSet(), {1});
      expect(
        all.singleWhere((shape) => shape.shape.name == 'Oval').shape.text,
        'نص',
      );
    }
  });

  test('damaged files with shapes are read or end in the error for that', () {
    final bytes = file('legacy-shapes.xls');
    final random = Random(5);
    for (var i = 0; i < 150; i++) {
      final broken = Uint8List.fromList(bytes);
      for (var n = 0; n < 12; n++) {
        broken[512 + random.nextInt(broken.length - 512)] = random.nextInt(256);
      }
      final SmlWorkbook book;
      try {
        book = LegacySheetReader.readBytes(broken);
      } on LegacySheetFormatException {
        continue;
      }
      for (final sheet in book.sheets) {
        SheetShapes.of(book, sheet);
      }
      saved(book);
    }
  });
}
