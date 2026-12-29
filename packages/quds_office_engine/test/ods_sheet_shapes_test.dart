import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:quds_office_engine/src/sheet/legacy/ods_shape_path.dart';
import 'package:test/test.dart';

/// Files that LibreOffice wrote for these tests, without private data.
void main() {
  SmlWorkbook file(String name) => OdsSheetReader.readBytes(
    File('test/fixtures/fidelity/$name').readAsBytesSync(),
  );
  SmlWorkbook asOds(SmlWorkbook book) =>
      OdsSheetReader.readBytes(OdsSheetWriter.writeBytes(book));
  SmlWorkbook asXlsx(SmlWorkbook book) =>
      SheetDeserializer().readBytes(SheetSerializer().writeBytes(book));

  for (final (state, save) in [
    ('read', (SmlWorkbook book) => book),
    ('saved as ODS', asOds),
    ('saved as xlsx', asXlsx),
  ]) {
    group(state, () {
      final plain = save(file('sheet-shapes.ods'));
      final one = SheetShapes.of(plain, plain.sheets[0]);
      final two = SheetShapes.of(plain, plain.sheets[1]);
      final known = save(file('sheet-shapes-from-xlsx.ods'));
      final named = {
        for (final shape in SheetShapes.of(known, known.firstSheet))
          shape.shape.name: shape,
      };

      test('all shapes are there, also those in groups', () {
        expect(one, hasLength(11));
        expect(two, hasLength(2));
        expect(named.keys, [
          'Note', 'Oval', 'Arrow', 'Star', 'Brace', 'Turned', //
          'Elbow', 'Call', 'Plus',
        ]);
      });

      test('they have their colors, gradients and lines', () {
        final star = named['Star']!.shape;
        expect(star.fillColor, 'FFC000');
        expect(star.strokeColor, '1F4E79');
        expect(star.strokeWidth, closeTo(1.5, .01));
        expect(star.path, hasLength(11));
        expect(one[8].shape.fillOpacity, .5);

        List<(double, String)> stops(int index) => [
          for (final stop in one[index].shape.gradient!.stops)
            ((stop.position * 100).roundToDouble(), stop.color),
        ];
        expect(stops(0), [(0, 'FF0000'), (100, 'FFFF00')]);
        expect(one[0].shape.gradient!.angleDegrees, 90);
        expect(one[1].shape.gradient!.angleDegrees, 60);
        expect(stops(2), [(40, 'FF0000'), (100, 'FFFF00')]);
        // From the middle to both edges.
        expect(stops(4), [(10, 'FFFF00'), (50, 'FF0000'), (90, 'FFFF00')]);
        expect(stops(6), [(0, 'FFFF00'), (70, 'FF0000')]);
        expect(one[6].shape.gradient!.radial, isTrue);
      });

      test('dashes are as long as the file says', () {
        final long = one[8].shape.strokeDashes;
        expect(long, hasLength(2));
        expect(long.first, closeTo(4, .05));
        expect(long.last, closeTo(2, .05));
        expect(one[7].shape.strokeDashes, [1, 1]);
        expect(named['Star']!.shape.strokeDashes, isEmpty);
      });

      test('lines go from end to end, with their arrows', () {
        final arrow = named['Arrow']!;
        expect(arrow.shape.preset, PmlShapePreset.connector);
        expect(arrow.shape.lineEnd, PmlLineEnd.triangle);
        expect(arrow.shape.lineStart, PmlLineEnd.none);
        expect(arrow.shape.transform.flipV, isTrue);
        final elbow = named['Elbow']!.shape;
        expect(elbow.path, hasLength(4));
        expect(elbow.lineEnd, PmlLineEnd.triangle);
        expect(elbow.fillColor, isEmpty);
      });

      test('they are at their place, and turned', () {
        final place = named['Turned']!.placeOn(known.firstSheet)!;
        expect(place.left, closeTo(384, .5));
        expect(place.top, closeTo(400, .5));
        expect(place.width, closeTo(128.4, .5));
        expect(place.height, closeTo(80, .5));
        expect(
          named['Turned']!.shape.transform.rotationDegrees,
          closeTo(30, .01),
        );
        expect(named['Oval']!.moves, SheetShapeMoves.andSizes);
        expect(one.first.moves, SheetShapeMoves.none);
        expect(two.last.moves, SheetShapeMoves.withCells);
        // Sheets from right to left count from the right.
        expect(plain.sheets[1].rightToLeft, isTrue);
        expect(two.first.placeOn(plain.sheets[1])!.left, closeTo(37.8, .5));
      });

      test('texts have their letters, and stay out of the cells', () {
        expect(two.first.shape.text, 'يمين');
        final paragraph = two.first.shape.richText.single;
        expect(paragraph.rightToLeft, isTrue);
        expect(paragraph.align, PmlTextAlign.left);
        expect(paragraph.runs.single.color, '0000FF');
        expect(paragraph.runs.single.fontSizePt, 14);
        final note = named['Note']!.shape;
        expect(note.text, 'Look here');
        expect(note.textAnchor, PmlTextAnchor.center);
        expect(note.richText.single.align, PmlTextAlign.center);
        expect(note.richText.single.runs.first.bold, isTrue);
        expect(plain.sheets[1].cellA1('A1').value, 'first');
        expect(known.firstSheet.cellA1('A1').value, 'k1');
        expect(
          known.firstSheet.cellOrNull(const SmlCellRef(0, 14))?.value,
          isNull,
        );
      });

      test('they lie under and over the pictures and charts', () {
        expect(plain.sheets[0].drawings.single.visual.isPicture, isTrue);
        // The oval is under the picture, the group over it.
        expect([for (final shape in one.skip(7)) shape.below], [0, 1, 1, 1]);
        expect(known.firstSheet.drawings.single.visual.isChart, isTrue);
        expect(named.values.map((shape) => shape.below).toSet(), {1});
      });
    });
  }

  test('PDF files have shapes under and over pictures, and see-through', () {
    final page = _streams(OfficePdfExport.workbook(file('sheet-shapes.ods')));
    final picture = page.indexOf(RegExp(r'/Im\d+ Do'));
    expect(picture, greaterThan(0));
    final faint = page.indexOf('/GS500 gs');
    expect(faint, greaterThan(picture));
    expect('/GS500 gs'.allMatches(page), hasLength(2));
    // That of the oval is the first one in its color.
    final oval = page.indexOf(RegExp(r'0\.75\d* 0\.87\d* 1(\.0+)? rg'));
    expect(oval, inInclusiveRange(1, picture));
  });

  test('cells under a merged one keep what they have', () {
    final book = SmlWorkbook(sheets: [SmlWorksheet(name: 'A', sheetId: 1)]);
    final sheet = book.firstSheet;
    sheet.cellA1('A1').value = 'top';
    sheet.cellA1('B1').value = 5;
    sheet.merges.add(SmlMerge(c0: 0, r0: 0, c1: 2, r1: 1));
    final again = asOds(book).firstSheet;
    expect(again.cellA1('B1').value, 5);
    expect(again.merges.single.c1, 2);
  });

  group('outlines', () {
    double area(List<(String, List<double>)> steps) {
      final corners = <(double, double)>[];
      for (final (step, points) in steps) {
        if (step == 'C') {
          final (x, y) = corners.last;
          final [a, b, c, d, e, f] = points;
          for (var i = 1; i <= 20; i++) {
            final t = i / 20;
            double at(double p, double q, double r, double s) =>
                pow(1 - t, 3) * p +
                3 * pow(1 - t, 2) * t * q +
                3 * (1 - t) * t * t * r +
                t * t * t * s;
            corners.add((at(x, a, c, e), at(y, b, d, f)));
          }
        } else if (step != 'Z') {
          corners.add((points[0], points[1]));
        }
      }
      var sum = 0.0;
      for (final (index, (x, y)) in corners.indexed) {
        final next = corners[(index + 1) % corners.length];
        sum += x * next.$2 - next.$1 * y;
      }
      return sum.abs() / 2;
    }

    OdsShapeNumbers numbers([
      Map<String, String> formulas = const {},
      List<double> modifiers = const [],
    ]) => OdsShapeNumbers(
      box: const Rectangle(0, 0, 100, 100),
      modifiers: modifiers,
      formulas: formulas,
      width: 96,
      height: 48,
      stroked: true,
      filled: true,
    );

    test('arcs are drawn in all of the ways that files have', () {
      final value = numbers().value;
      for (final (path, size) in [
        ('U 50 50 50 50 0 360 Z N', pi * 2500),
        ('M 100 50 G 50 50 0 360 Z N', pi * 2500),
        ('V 0 0 100 100 50 0 50 100 Z N', pi * 1250),
        ('B 0 0 100 100 50 0 50 100 Z N', pi * 1250),
        ('M 0 50 Y 50 0 X 100 50 L 100 100 0 100 Z N', 5000 + pi * 1250),
        ('M 0 0 C 0 100 100 100 100 0 Z N', 6000.0),
        ('M 0 0 Q 50 100 100 0 Z N', 10000 / 3),
      ]) {
        final parts = OdsShapePath.enhanced(path, value)!;
        expect(parts, hasLength(1), reason: path);
        expect(area(parts.single.steps), closeTo(size, 30), reason: path);
      }
    });

    test('parts can have no area or no line', () {
      final parts = OdsShapePath.enhanced(
        'M 0 0 L 10 0 10 10 Z S N M 0 0 L 5 5 F N',
        numbers().value,
      )!;
      expect(parts.map((part) => (part.filled, part.drawn)), [
        (true, false),
        (false, true),
      ]);
    });

    test('formulas know each other, and never themselves', () {
      final value = numbers(
        {
          'f0': r'min(logwidth,logheight)*$0 /100000',
          'f1': 'if(0-?f0 ,1,-(2+3)*2)',
          'f2': 'sqrt(16)+abs(0-2)/4-cos(0)',
          'f3': '?f4 +1',
          'f4': '?f3 +1',
          'f5': '1/0',
          'f6': 'right-left+xstretch',
        },
        [50000],
      ).value;
      expect(value('?f0'), closeTo(635, .01));
      expect(value('?f1'), -10);
      expect(value('?f2'), 3.5);
      expect(value('?f3').isFinite, isTrue);
      expect(value('?f5'), 0);
      expect(value('?f6'), 150);
      expect(value(r'$7'), 0);
      expect(value('?none'), 0);
    });

    test('those of paths and points', () {
      expect(
        area(
          OdsShapePath.svg('m10 10h80v80l-80 0z', filled: true)!.single.steps,
        ),
        6400,
      );
      final smooth = OdsShapePath.svg(
        'M0 0C0 10 10 10 10 0S20 -10 20 0',
        filled: false,
      )!.single;
      expect(smooth.filled, isFalse);
      expect(smooth.steps.last.$2.take(2), [10, -10]);
      expect(
        OdsShapePath.points(
          '0,0 10,0 10,10',
          closed: true,
        )!.single.steps.last.$1,
        'Z',
      );
      expect(OdsShapePath.points('0,0', closed: true), isNull);
      expect(OdsShapePath.svg('', filled: true), isNull);
      expect(OdsShapePath.enhanced('M L Z N ?? 5', numbers().value), isNull);
    });
  });

  test('damaged shapes do no harm', () {
    const names = 'urn:oasis:names:tc:opendocument:xmlns';
    final shapes = [
      '<draw:rect/>',
      '<draw:rect svg:width="1cm" svg:height="-1cm"/>',
      '<draw:rect svg:width="1e999cm" svg:height="1cm"/>',
      '<draw:line svg:x1="nothing"/>',
      '<draw:polygon svg:width="1cm" svg:height="1cm" draw:points="1,2 3"/>',
      '<draw:path svg:width="1cm" svg:height="1cm" svg:d="M"/>',
      '<draw:connector svg:d="M5 5" svg:x1="1cm"/>',
      '<draw:custom-shape svg:width="1cm" svg:height="1cm" '
          'draw:style-name="loop" draw:transform="rotate (x) translate">'
          '<draw:enhanced-geometry draw:enhanced-path="M ?a ?b L Z T 1 N" '
          'svg:viewBox="0 0 0" draw:modifiers="x  y">'
          '<draw:equation draw:name="a" draw:formula="?b"/>'
          '<draw:equation draw:name="b" draw:formula="((((?a"/>'
          '</draw:enhanced-geometry></draw:custom-shape>',
      '${'<draw:g>' * 60}<draw:rect/>${'</draw:g>' * 60}',
      '<draw:circle draw:name="good" svg:cx="2cm" svg:cy="2cm" svg:r="1cm"/>',
    ].join();
    final zip = ZipWriter()
      ..addFile(
        'mimetype',
        utf8.encode('application/vnd.oasis.opendocument.spreadsheet'),
        store: true,
      )
      ..addFile(
        'content.xml',
        utf8.encode(
          '<office:document-content '
          '${[
            for (final (name, value) in const [('office', 'office'), ('table', 'table'), ('draw', 'drawing'), ('style', 'style'), ('svg', 'svg-compatible'), ('text', 'text')]) 'xmlns:$name="$names:$value:1.0"',
          ].join(' ')}>'
          '<office:automatic-styles><style:style style:name="loop" '
          'style:family="graphic" style:parent-style-name="loop"/>'
          '</office:automatic-styles><office:body><office:spreadsheet>'
          '<table:table table:name="A"><table:shapes>$shapes</table:shapes>'
          '</table:table></office:spreadsheet></office:body>'
          '</office:document-content>',
        ),
      );
    final book = OdsSheetReader.readBytes(zip.close());
    final good = SheetShapes.of(
      book,
      book.firstSheet,
    ).singleWhere((shape) => shape.shape.name == 'good');
    final place = good.placeOn(book.firstSheet)!;
    expect(place.left, closeTo(37.8, .1));
    expect(place.width, closeTo(75.6, .1));
    expect(OfficePdfExport.workbook(book), isNotEmpty);
    expect(OdsSheetWriter.writeBytes(book), isNotEmpty);
  });
}

/// The drawings of all pages.
String _streams(Uint8List pdf) {
  final text = latin1.decode(pdf);
  final all = StringBuffer();
  for (var at = text.indexOf('stream\n'); at >= 0;) {
    final end = text.indexOf('endstream', at);
    try {
      all.writeln(latin1.decode(zlib.decode(pdf.sublist(at + 7, end))));
    } on FormatException {
      // It is no compressed text.
    }
    at = text.indexOf('\nstream\n', end);
    if (at >= 0) at++;
  }
  return all.toString();
}
