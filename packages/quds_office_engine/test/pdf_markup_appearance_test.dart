import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:quds_office_engine/pdf_file.dart';
import 'package:test/test.dart';

const _rect = PdfRect(x: 20, y: 30, width: 100, height: 20);
const _quad = PdfQuad(
  x1: 20,
  y1: 30,
  x2: 65,
  y2: 30,
  x3: 65,
  y3: 50,
  x4: 20,
  y4: 50,
);

Uint8List _source([String annots = '', String contents = '']) {
  final objects = [
    '<</Type/Catalog /Pages 2 0 R>>',
    '<</Type/Pages /Kids [3 0 R] /Count 1>>',
    '<</Type/Page /MediaBox [0 0 360 480] /CropBox [20 30 320 430] '
        '/Parent 2 0 R /Annots [$annots] /Contents 4 0 R /Resources <<>>>>',
    '<</Length ${contents.length}>>\nstream\n$contents\nendstream',
  ];
  final pdf = StringBuffer('%PDF-1.7\n');
  final offsets = <int>[];
  for (final (index, object) in objects.indexed) {
    offsets.add(pdf.length);
    pdf.write('${index + 1} 0 obj\n$object\nendobj\n');
  }
  final xref = pdf.length;
  pdf.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets) {
    pdf.writeln('${offset.toString().padLeft(10, '0')} 00000 n ');
  }
  pdf.write(
    'trailer\n<</Size ${objects.length + 1} /Root 1 0 R>>\n'
    'startxref\n$xref\n%%EOF\n',
  );
  return Uint8List.fromList(ascii.encode(pdf.toString()));
}

void main() {
  test('highlight paints its quads with a transparent multiply blend', () {
    final original = _source();
    final file = PdfFile.open(original)
      ..addAnnot(
        0,
        PdfAnnot(
          id: 0,
          subtype: 'Highlight',
          rect: _rect,
          quads: [_quad],
          color: 0x66ffe066,
        ),
      );
    final preview = file.displayList(0).ops.whereType<PdfFillPath>().single;
    expect(preview.color, 0x66ffe066);
    expect(preview.blend, PdfBlendMode.multiply);
    expect(
      preview.points
          .where((pt) => pt.kind == PdfPathKind.line)
          .map((pt) => pt.x),
      everyElement(lessThanOrEqualTo(65)),
    );
    final saved = PdfIncrementalSave.write(originalBytes: original, file: file);
    final reopened = PdfFile.open(saved);
    expect(reopened.annotsOn(0).single.quads.single.x3, 65);
    expect(reopened.annotsOn(0).single.color, 0x66ffe066);
    expect(
      reopened.printDisplayList(0).ops.whereType<PdfFillPath>().single.color,
      preview.color,
    );
  });

  for (final (subtype, y, wavy) in [
    ('Underline', 47.2, false),
    ('StrikeOut', 40.0, false),
    ('Squiggly', 47.2, true),
  ]) {
    test('$subtype has a printable line appearance at the text position', () {
      final original = _source();
      final file = PdfFile.open(original)
        ..addAnnot(
          0,
          PdfAnnot(id: 0, subtype: subtype, rect: _rect, quads: [_quad]),
        );
      final saved = PdfIncrementalSave.write(
        originalBytes: original,
        file: file,
      );
      final output = PdfFile.open(saved).printDisplayList(0);
      expect(output.ops.whereType<PdfFillPath>(), isEmpty);
      final points = output.ops.whereType<PdfStrokePath>().single.points;
      expect(points.first.y, closeTo(y, .01));
      expect(points.last.x, closeTo(65, .01));
      expect(points.length, wavy ? greaterThan(2) : 2);
    });
  }

  test('ink preserves separate strokes across crop offsets and save', () {
    final original = _source();
    final file = PdfFile.open(original)
      ..addAnnot(
        0,
        PdfAnnot(
          id: 0,
          subtype: 'Ink',
          rect: _rect,
          ink: [
            [const PdfPoint(25, 34), const PdfPoint(40, 42)],
            [const PdfPoint(50, 42), const PdfPoint(67, 42)],
          ],
        ),
      );
    final saved = PdfIncrementalSave.write(originalBytes: original, file: file);
    final reopened = PdfFile.open(saved);
    expect(
      reopened
          .annotsOn(0)
          .single
          .ink
          .map((stroke) => stroke.map((point) => (point.x, point.y)).toList()),
      [
        [(25, 34), (40, 42)],
        [(50, 42), (67, 42)],
      ],
    );
    final strokes = reopened.displayList(0).ops.whereType<PdfStrokePath>();
    expect(strokes, hasLength(2));
    expect(
      (strokes.first.points.first.x, strokes.first.points.first.y),
      (25, 34),
    );
  });

  for (final (subtype, pathKind) in [
    ('Square', PdfPathKind.close),
    ('Circle', PdfPathKind.cubic),
  ]) {
    test('$subtype draws an unfilled outline', () {
      final file = PdfFile.open(_source())
        ..addAnnot(0, PdfAnnot(id: 0, subtype: subtype, rect: _rect));
      final ops = file.displayList(0).ops;
      expect(ops.whereType<PdfFillPath>(), isEmpty);
      expect(
        ops.whereType<PdfStrokePath>().single.points.map((pt) => pt.kind),
        contains(pathKind),
      );
    });
  }

  test('sticky note shows a folded icon and preserves the popup text', () {
    final original = _source();
    final file = PdfFile.open(original)
      ..addAnnot(
        0,
        PdfAnnot(id: 0, subtype: 'Text', rect: _rect, contents: 'My note'),
      );
    final saved = PdfIncrementalSave.write(originalBytes: original, file: file);
    final reopened = PdfFile.open(saved);
    final ops = reopened.displayList(0).ops;
    expect(ops.whereType<PdfFillPath>(), hasLength(1));
    expect(ops.whereType<PdfStrokePath>(), hasLength(2));
    expect(reopened.annotsOn(0).single.contents, 'My note');
    expect(reopened.displayList(0).plainText, isEmpty);
  });

  test('NoView markup stays on print, Hidden markup disappears from both', () {
    final file = PdfFile.open(
      _source('''
<< /Subtype /Underline /Rect [40 380 140 400] /F 36 >>
<< /Subtype /Square /Rect [40 350 140 370] /F 6 >>
'''),
    );
    expect(file.annotsOn(0), isEmpty);
    expect(file.displayList(0).ops.whereType<PdfStrokePath>(), isEmpty);
    expect(
      file.printDisplayList(0).ops.whereType<PdfStrokePath>(),
      hasLength(1),
    );
  });

  test(
    'direct markup survives save, can be removed, and repaint follows undo',
    () {
      final original = _source(
        '<< /Subtype /Underline /Rect [40 380 140 400] /F 4 /Contents (Direct) >>',
      );
      final file = PdfFile.open(original);
      final loaded = file.annotsOn(0).single;
      expect(file.displayList(0).ops.whereType<PdfStrokePath>(), hasLength(1));
      file.removeAnnot(0, loaded.id);
      expect(file.displayList(0).ops.whereType<PdfStrokePath>(), isEmpty);
      file.restoreAnnot(0, 0, loaded);
      expect(file.displayList(0).ops.whereType<PdfStrokePath>(), hasLength(1));
      final saved = PdfIncrementalSave.write(
        originalBytes: original,
        file: file,
      );
      final reopened = PdfFile.open(saved);
      expect(reopened.annotsOn(0).single.contents, 'Direct');
      expect(
        reopened.printDisplayList(0).ops.whereType<PdfStrokePath>(),
        hasLength(1),
      );
    },
  );

  test('page transforms and unclosed clipping scopes cannot move markup', () {
    final file = PdfFile.open(
      _source(
        '<< /Subtype /Underline /Rect [40 380 140 400] /F 4 >>',
        'q 1 0 0 1 200 200 cm 0 0 1 1 re W n',
      ),
    );
    final ops = file.displayList(0).ops;
    final stroke = ops.whereType<PdfStrokePath>().single;
    expect(stroke.points.first.x, 20);
    expect(stroke.points.first.y, closeTo(47.2, .01));
    final restores = ops
        .takeWhile((op) => !identical(op, stroke))
        .whereType<PdfRestoreGState>();
    expect(restores, hasLength(2));
    expect(
      ops.whereType<PdfRestoreGState>().length,
      ops.whereType<PdfSaveGState>().length,
    );
  });

  test('new markup appears in print before and after saving', () {
    final original = _source();
    final file = PdfFile.open(original);
    for (final (index, type) in [
      'Highlight',
      'Underline',
      'StrikeOut',
      'Squiggly',
      'Square',
      'Circle',
    ].indexed) {
      file.addAnnot(
        0,
        PdfAnnot(
          id: 0,
          subtype: type,
          rect: PdfRect(x: 20, y: 25 + index * 40, width: 100, height: 25),
          color: 0xffc81d25,
        ),
      );
    }
    final saved = PdfIncrementalSave.write(originalBytes: original, file: file);
    final reopened = PdfFile.open(saved);
    expect(
      reopened.annotsOn(0).take(4).map((mark) => mark.quads.length),
      everyElement(1),
    );
    for (final candidate in [file, reopened]) {
      expect(
        candidate.printDisplayList(0).ops.whereType<PdfFillPath>(),
        hasLength(1),
      );
      expect(
        candidate.printDisplayList(0).ops.whereType<PdfStrokePath>(),
        hasLength(5),
      );
    }
    if (Platform.environment['CRISP_PDF_MARKUP_FIXTURE']
        case final String path) {
      File(path).writeAsBytesSync(saved);
    }
  });
}
