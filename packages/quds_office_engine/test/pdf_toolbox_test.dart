import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:quds_office_engine/pdf_file.dart';
import 'package:quds_office_engine/src/pdf/file/tools/pdf_page_graft.dart';
import 'package:test/test.dart';

void main() {
  test('graft keeps an image XObject and text through extract and merge', () {
    final Uint8List bytes = _labeledImagePdf();
    final Uint8List extracted = PdfToolbox.extract(<PdfPageSource>[
      PdfPageSource(bytes),
    ]).single;
    _expectKept(extracted);

    final Uint8List merged = PdfToolbox.merge(<PdfPageSource>[
      PdfPageSource(bytes),
      PdfPageSource(bytes),
    ]);
    final PdfFile file = PdfFile.open(merged);
    expect(file.pageCount, 2);
    _expectKept(PdfToolbox.reorder(merged, <int>[1]));
  });

  test('inherited page Resources are stamped onto the grafted page', () {
    final PdfFile file = PdfFile.open(
      PdfToolbox.extract(<PdfPageSource>[
        PdfPageSource(_inheritedImagePdf()),
      ]).single,
    );
    expect(file.displayList(0).plainText, contains('KeepMe'));
    expect(
      file
          .displayList(0)
          .ops
          .whereType<PdfDrawImage>()
          .where((PdfDrawImage op) => !op.placeholder && op.bytes.isNotEmpty),
      isNotEmpty,
    );
  });

  test('one file can contribute several ranges, one PDF or one file each', () {
    final Uint8List bytes = _threePages();
    final PdfPageSource source = PdfPageSource(
      bytes,
      ranges: <String>['1', '3'],
    );
    final Uint8List one = PdfToolbox.extract(<PdfPageSource>[source]).single;
    final PdfFile joined = PdfFile.open(one);
    expect(joined.pageCount, 2);
    expect(joined.displayList(0).plainText, contains('P1'));
    expect(joined.displayList(1).plainText, contains('P3'));

    final List<Uint8List> each = PdfToolbox.extract(<PdfPageSource>[
      source,
    ], mode: PdfExtractMode.perRange);
    expect(each, hasLength(2));
    expect(PdfFile.open(each[0]).displayList(0).plainText, contains('P1'));
    expect(PdfFile.open(each[1]).displayList(0).plainText, contains('P3'));
  });

  test('rotate is a quarter-turn and does not rewrite MediaBox', () {
    final Uint8List bytes = _boxPdf(200, 400);
    final PdfFile turned = PdfFile.open(PdfToolbox.rotate(bytes, degrees: 90));
    final PdfPageInfo page = turned.pageAt(0);
    expect(page.rotate, 90);
    expect(page.mediaBox.width, 200);
    expect(page.mediaBox.height, 400);
    expect(page.width, 400);
    expect(page.height, 200);
    final ({double x, double y}) view = PdfPageView.toView(page, 10, 20);
    expect(view.x, closeTo(380, 0.01));
    expect(view.y, closeTo(10, 0.01));
    final ({double x, double y}) back = PdfPageView.fromView(
      page,
      view.x,
      view.y,
    );
    expect(back.x, closeTo(10, 0.01));
    expect(back.y, closeTo(20, 0.01));

    final PdfFile left = PdfFile.open(
      PdfToolbox.rotate(bytes, degrees: -90, ranges: <String>['1']),
    );
    expect(left.pageAt(0).rotate, 270);
    expect(left.pageAt(0).mediaBox.width, 200);
    expect(() => PdfPageView.normalizeQuarter(45), throwsArgumentError);
  });

  test('split reorder remove reverse insert and mix keep page identity', () {
    final Uint8List bytes = _threePages();
    final List<Uint8List> chunks = PdfToolbox.split(
      bytes,
      const PdfSplitSpec.every(2),
    );
    expect(chunks.map((Uint8List part) => PdfFile.open(part).pageCount), <int>[
      2,
      1,
    ]);
    expect(
      PdfFile.open(PdfToolbox.reorder(bytes, <int>[2, 0, 0])).pageCount,
      3,
    );
    final PdfFile removed = PdfFile.open(
      PdfToolbox.remove(bytes, <String>['2']),
    );
    expect(removed.pageCount, 2);
    expect(removed.displayList(0).plainText, contains('P1'));
    expect(removed.displayList(1).plainText, contains('P3'));
    expect(
      PdfFile.open(PdfToolbox.reverse(bytes)).displayList(0).plainText,
      contains('P3'),
    );
    expect(PdfFile.open(PdfToolbox.insertBlank(bytes, 1)).pageCount, 4);
    expect(PdfToolbox.resolveRange('1-2,3', 3), <int>[0, 1, 2]);

    final Uint8List mixed = PdfToolbox.mix(
      PdfPageSource(_twoPages('A')),
      PdfPageSource(_twoPages('B')),
    );
    final PdfFile mix = PdfFile.open(mixed);
    expect(mix.pageCount, 4);
    expect(mix.displayList(0).plainText, contains('A1'));
    expect(mix.displayList(1).plainText, contains('B1'));
    expect(mix.displayList(2).plainText, contains('A2'));
    expect(mix.displayList(3).plainText, contains('B2'));
  });

  test(
    'stamp and numbers paint over the page; crop does not rewrite MediaBox',
    () {
      final Uint8List bytes = _threePages();
      final PdfFile stamped = PdfFile.open(
        PdfToolbox.stamp(bytes, text: 'DRAFT', ranges: <String>['2']),
      );
      expect(stamped.displayList(0).plainText, isNot(contains('DRAFT')));
      expect(stamped.displayList(1).plainText, contains('DRAFT'));
      expect(stamped.pageAt(1).mediaBox.width, 200);

      final PdfFile numbered = PdfFile.open(
        PdfToolbox.numberPages(bytes, bates: 'QD', header: 'Brief'),
      );
      expect(numbered.displayList(0).plainText, contains('1 / 3'));
      expect(numbered.displayList(2).plainText, contains('QD-000003'));
      expect(numbered.displayList(0).plainText, contains('Brief'));
      expect(numbered.displayList(0).plainText, contains('P1'));

      final PdfFile cropped = PdfFile.open(
        PdfToolbox.crop(bytes, left: 10, bottom: 12, right: 8, top: 6),
      );
      expect(cropped.pageAt(0).mediaBox.width, 200);
      expect(cropped.pageAt(0).mediaBox.height, 400);
      expect(cropped.pageAt(0).cropBox.width, closeTo(182, 0.01));
      expect(cropped.pageAt(0).cropBox.height, closeTo(382, 0.01));
      expect(() => PdfToolbox.stamp(bytes, text: 'مسودة'), throwsArgumentError);
    },
  );
  test('stamp resources and later stamps preserve existing page paint', () {
    final bytes = _overlaySource();
    final source = PdfFile.open(
      bytes,
    ).displayList(0).ops.whereType<PdfDrawText>().first;
    final first = PdfToolbox.stamp(bytes, text: 'First', opacity: .25);
    final twice = PdfFile.open(
      PdfToolbox.stamp(first, text: 'Else', opacity: .5),
    );
    final all = twice.displayList(0).ops.whereType<PdfDrawText>();
    final original = all.firstWhere((op) => op.text == 'S');
    expect(original.fontFamily, source.fontFamily);
    expect(original.color, source.color);
    expect(all.singleWhere((op) => op.text == 'F').color >> 24, closeTo(64, 1));
    expect(
      all.singleWhere((op) => op.text == 'E').color >> 24,
      closeTo(128, 1),
    );
  });

  test('overlay starts outside the source clip and transform', () {
    final file = PdfFile.open(
      PdfToolbox.stamp(_overlaySource(), text: 'Centered'),
    );
    final list = file.displayList(0);
    final ops = list.ops;
    final original = ops.indexWhere(
      (op) => op is PdfDrawText && op.text == 'S',
    );
    final stamp = ops.indexWhere((op) => op is PdfDrawText && op.text == 'C');
    expect(original, greaterThanOrEqualTo(0));
    expect(stamp, greaterThan(original));
    expect(
      ops.sublist(original + 1, stamp).whereType<PdfRestoreGState>(),
      isNotEmpty,
    );
    final run = list.runs.singleWhere((run) => run.text == 'Centered');
    expect(run.x + run.width / 2, closeTo(100, 0.01));
  });

  test('stamps keep every stream of an indirect Contents array', () {
    final bytes = _overlaySource(indirect: true);
    expect(
      PdfFile.open(bytes).displayList(0).plainText,
      contains('Second stream'),
    );
    final file = PdfFile.open(PdfToolbox.stamp(bytes, text: 'Stamp'));
    final text = file.displayList(0).plainText;
    for (final expected in ['Source', 'Second stream', 'Stamp']) {
      expect(text, contains(expected));
    }
  });

  for (final angle in [90, 180, 270]) {
    test('stamp and folios follow visible orientation at $angle degrees', () {
      final rotated = PdfToolbox.rotate(_boxPdf(200, 400), degrees: angle);
      final cropped = PdfToolbox.crop(
        rotated,
        left: 12,
        right: 3,
        top: 5,
        bottom: 7,
      );
      final stamped = PdfFile.open(PdfToolbox.stamp(cropped, text: 'Stamp'));
      final stamp = stamped.displayList(0).ops.whereType<PdfDrawText>().single;
      final page = stamped.pageAt(0);
      final view = _visibleBaseline(page, stamp);
      final identity = PdfFile.open(
        PdfToolbox.stamp(_boxPdf(200, 400), text: 'Stamp'),
      );
      final width = identity.displayList(0).runs.single.width;
      expect(view.x, closeTo((page.width - width) / 2, 0.1));
      expect(view.y, closeTo(page.height / 2, 0.1));

      final numbered = PdfFile.open(
        PdfToolbox.numberPages(cropped, bates: 'CASE', header: 'Heading'),
      );
      final rows = numbered.displayList(0).ops.whereType<PdfDrawText>();
      final heading = _visibleBaseline(
        page,
        rows.singleWhere((op) => op.text == 'Heading'),
      );
      final bates = _visibleBaseline(
        page,
        rows.singleWhere((op) => op.text == 'CASE-000001'),
      );
      final footer = _visibleBaseline(
        page,
        rows.singleWhere((op) => op.text == '1 / 1'),
      );
      expect(heading.x, closeTo(36, 0.01));
      expect(heading.y, closeTo(36, 0.01));
      expect(bates.y, closeTo(36, 0.01));
      final unrotated = PdfFile.open(
        PdfToolbox.numberPages(_boxPdf(200, 400), bates: 'CASE'),
      );
      final mark = unrotated
          .displayList(0)
          .runs
          .singleWhere((run) => run.text == 'CASE-000001');
      expect(bates.x + mark.width, closeTo(page.width - 36, 0.01));
      expect(footer.y, closeTo(page.height - 28, 0.01));
    });
  }

  test('stamps keep WinAnsi characters and center escaped punctuation', () {
    const label = r'Crème (Élan) € – \';
    final file = PdfFile.open(
      PdfToolbox.stamp(_boxPdf(260, 400), text: label, fontSize: 18),
    );
    final run = file.displayList(0).runs.single;
    expect(run.text, label);
    expect(run.x + run.width / 2, closeTo(130, 0.01));
  });

  test('embedded Arabic stamp retains logical text for search', () {
    final font = File(
      '../quds_office_editor/fonts/NotoNaskhArabic-Regular.ttf',
    ).readAsBytesSync();
    const text = 'مسودة';
    final file = PdfFile.open(
      PdfToolbox.stamp(_boxPdf(200, 400), text: text, fontBytes: font),
    );
    final list = file.displayList(0);
    expect(list.plainText, text);
    expect(
      list.ops.whereType<PdfDrawText>().any((op) => op.fontBytes != null),
      isTrue,
    );
  });

  test('different overlay fonts keep their own embedded glyph programs', () {
    final sans = File(
      '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
    ).readAsBytesSync();
    final serif = File(
      '../quds_office_editor/fonts/LiberationSerif-Regular.ttf',
    ).readAsBytesSync();
    final input = PdfFile.open(_boxPdf(200, 400));
    const overlay = 'BT /QzF 20 Tf 1 0 0 1 20 30 Tm <0024> Tj ET';
    final output = PdfFile.open(
      PdfPageGraft.write([
        PdfGraftSlot.page(input, 0, overlay: overlay, embeddedFont: sans),
        PdfGraftSlot.page(input, 0, overlay: overlay, embeddedFont: serif),
      ]),
    );
    expect(_overlayFontBytes(output, 0), sans);
    expect(_overlayFontBytes(output, 1), serif);
  });

  test('crop insets refer to visible sides, preserving the MediaBox', () {
    final file = PdfFile.open(
      PdfToolbox.crop(
        PdfToolbox.rotate(_boxPdf(200, 400), degrees: 90),
        left: 10,
        bottom: 12,
        right: 8,
        top: 6,
      ),
    );
    final page = file.pageAt(0);
    expect((page.width, page.height), (382, 182));
    expect(
      (page.cropBox.llx, page.cropBox.lly, page.cropBox.urx, page.cropBox.ury),
      (6, 10, 188, 392),
    );
    expect((page.mediaBox.width, page.mediaBox.height), (200, 400));
  });

  test('invalid crop, blank geometry and overlay parameters are rejected', () {
    final bytes = _boxPdf(200, 400);
    final input = PdfFile.open(bytes);
    expect(() => PdfToolbox.crop(bytes, left: double.nan), throwsArgumentError);
    expect(() => PdfToolbox.crop(bytes, right: 200), throwsArgumentError);
    expect(
      () => PdfPageGraft.write([PdfGraftSlot.page(input, 0, cropTop: -1)]),
      throwsArgumentError,
    );
    expect(
      () => PdfToolbox.insertBlank(bytes, 1, width: double.infinity),
      throwsArgumentError,
    );
    expect(
      () => PdfToolbox.insertBlank(bytes, 1, height: 0),
      throwsArgumentError,
    );
    expect(
      () => PdfToolbox.stamp(bytes, text: 'x', fontSize: double.nan),
      throwsArgumentError,
    );
    expect(
      () => PdfToolbox.stamp(bytes, text: 'x', opacity: double.infinity),
      throwsArgumentError,
    );
    expect(
      () => PdfToolbox.numberPages(bytes, bates: 'CASE', batesDigits: 1000000),
      throwsArgumentError,
    );
  });

  test(
    'ranges accept Arabic digits and pasted dash variants, retaining order',
    () {
      expect(PdfToolbox.resolveRange('٣، ۱–۲, ٣', 3), [2, 0, 1, 2]);
      expect(PdfToolbox.resolveRange('—٢,۳-', 5), [0, 1, 2, 3, 4]);
    },
  );

  test('ranges reject malformed tokens and cap expanded copies', () {
    for (final raw in ['1,,2', '1,', '-', '0x1', '+1', '3-2']) {
      expect(
        () => PdfToolbox.resolveRange(raw, 3),
        throwsArgumentError,
        reason: raw,
      );
    }
    expect(PdfToolbox.resolveRange('1-10000', 10000), hasLength(10000));
    expect(
      () => PdfToolbox.resolveRange('1-10000,1', 10000),
      throwsArgumentError,
    );
    expect(() => PdfToolbox.resolveRange('', 10001), throwsArgumentError);
  });

  test('assembly rejects more pages than the reader can open', () {
    expect(
      () => PdfPageGraft.write(
        List.filled(PdfFile.maxPageCount + 1, const PdfGraftSlot.blank()),
      ),
      throwsArgumentError,
    );
    expect(
      () => PdfToolbox.merge([
        PdfPageSource(_threePages(), ranges: List.filled(3334, '')),
      ]),
      throwsArgumentError,
    );
  });

  test('split rejects an empty selection and an invalid chunk size', () {
    expect(
      () => PdfToolbox.split(_boxPdf(200, 400), const PdfSplitSpec.even()),
      throwsArgumentError,
    );
    expect(
      () => PdfToolbox.split(_threePages(), const PdfSplitSpec.every(0)),
      throwsArgumentError,
    );
  });

  test('regular assembly retains source PDF 2.0 compatibility', () {
    final source = _overlaySource(pdf2: true);
    final output = PdfToolbox.extract([PdfPageSource(source)]).single;
    expect(PdfFile.open(output).version, '2.0');
  });
}

({double x, double y}) _visibleBaseline(PdfPageInfo page, PdfDrawText op) {
  final sin = math.sin(op.angle);
  final cos = math.cos(op.angle);
  final x = op.x - op.size * sin;
  final y = op.y + op.size * cos;
  final before = PdfPageView.toView(page, x, y);
  final after = PdfPageView.toView(page, x + cos, y + sin);
  expect(after.x - before.x, closeTo(1, 0.001));
  expect(after.y - before.y, closeTo(0, 0.001));
  return before;
}

Uint8List _overlayFontBytes(PdfFile file, int pageIndex) {
  final store = file.store;
  final pageResources = store.asDict(file.pageDict(pageIndex)['Resources'])!;
  final overlay =
      store.deref(store.asDict(pageResources['XObject'])!['QzOverlay'])!
          as PdfCosStream;
  final resources = store.asDict(overlay.dict['Resources'])!;
  final font = store.asDict(store.asDict(resources['Font'])!['QzF'])!;
  final cid = store.asDict(
    store.asArray(font['DescendantFonts'])!.items.single,
  )!;
  final descriptor = store.asDict(cid['FontDescriptor'])!;
  return (store.deref(descriptor['FontFile2'])! as PdfCosStream).raw;
}

Uint8List _overlaySource({bool indirect = false, bool pdf2 = false}) {
  const commands = '''
/QzOverlay Do
1 0 0 1 12 20 cm 0 0 160 160 re W n
/QzG gs
BT /QzF 12 Tf 12 30 Td (Source) Tj ET
''';
  const extra = 'BT /QzF 10 Tf 0 0 Td (Second stream) Tj ET';
  final version = pdf2 ? ' /Version /2.0' : '';
  return _pdfObjects([
    '1 0 obj << /Type /Catalog /Pages 2 0 R$version >> endobj\n',
    '2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj\n',
    '3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 200 400] '
        '/Contents ${indirect ? 8 : 4} 0 R /Resources << /Font << /QzF 5 0 R >> '
        '/ExtGState << /QzG 6 0 R >> /XObject << /QzOverlay 7 0 R >> >> >> endobj\n',
    '4 0 obj << /Length ${commands.length} >> stream\n${commands}endstream\nendobj\n',
    '5 0 obj << /Type /Font /Subtype /Type1 /BaseFont /Courier >> endobj\n',
    '6 0 obj << /Type /ExtGState /ca .8 /CA .8 >> endobj\n',
    '7 0 obj << /Type /XObject /Subtype /Form /BBox [0 0 200 400] /Length 0 >> '
        'stream\n\nendstream\nendobj\n',
    if (indirect) ...[
      '8 0 obj [4 0 R 9 0 R] endobj\n',
      '9 0 obj << /Length ${extra.length} >> stream\n$extra\nendstream\nendobj\n',
    ],
  ]);
}

void _expectKept(Uint8List bytes) {
  final PdfDisplayList list = PdfFile.open(bytes).displayList(0);
  expect(list.plainText, contains('KeepMe'));
  final Iterable<PdfDrawImage> images = list.ops.whereType<PdfDrawImage>();
  expect(images, isNotEmpty);
  expect(images.every((PdfDrawImage op) => !op.placeholder), isTrue);
  expect(images.first.bytes, isNotEmpty);
}

Uint8List _labeledImagePdf() {
  const String content =
      'BT /F1 12 Tf 72 700 Td (KeepMe) Tj ET\n'
      'q 10 0 0 10 72 400 cm /Im1 Do Q\n';
  return _pdfParts(<List<int>>[
    utf8.encode('1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n'),
    utf8.encode('2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj\n'),
    utf8.encode(
      '3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 200 400] '
      '/Contents 4 0 R /Resources << /Font << /F1 5 0 R >> '
      '/XObject << /Im1 6 0 R >> >> >> endobj\n',
    ),
    utf8.encode(
      '4 0 obj << /Length ${content.length} >> stream\n$content\nendstream\nendobj\n',
    ),
    utf8.encode(
      '5 0 obj << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> endobj\n',
    ),
    <int>[
      ...utf8.encode(
        '6 0 obj << /Type /XObject /Subtype /Image /Width 1 /Height 1 '
        '/ColorSpace /DeviceRGB /BitsPerComponent 8 /Length 3 >> stream\n',
      ),
      12,
      34,
      56,
      ...utf8.encode('\nendstream\nendobj\n'),
    ],
  ]);
}

Uint8List _inheritedImagePdf() {
  const String content =
      'BT /F1 12 Tf 72 700 Td (KeepMe) Tj ET\n'
      'q 8 0 0 8 40 40 cm /Im1 Do Q\n';
  return _pdfParts(<List<int>>[
    utf8.encode('1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n'),
    utf8.encode(
      '2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 '
      '/Resources << /Font << /F1 5 0 R >> /XObject << /Im1 6 0 R >> >> >> endobj\n',
    ),
    utf8.encode(
      '3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 200 400] '
      '/Contents 4 0 R >> endobj\n',
    ),
    utf8.encode(
      '4 0 obj << /Length ${content.length} >> stream\n$content\nendstream\nendobj\n',
    ),
    utf8.encode(
      '5 0 obj << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> endobj\n',
    ),
    <int>[
      ...utf8.encode(
        '6 0 obj << /Type /XObject /Subtype /Image /Width 1 /Height 1 '
        '/ColorSpace /DeviceRGB /BitsPerComponent 8 /Length 3 >> stream\n',
      ),
      9,
      8,
      7,
      ...utf8.encode('\nendstream\nendobj\n'),
    ],
  ]);
}

Uint8List _threePages() {
  return _pages(<String>['P1', 'P2', 'P3']);
}

Uint8List _twoPages(String prefix) {
  return _pages(<String>['${prefix}1', '${prefix}2']);
}

Uint8List _boxPdf(double width, double height) {
  return _pdfObjects(<String>[
    '1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n',
    '2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj\n',
    '3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 $width $height] '
        '/Resources << >> >> endobj\n',
  ]);
}

Uint8List _pages(List<String> labels) {
  final int n = labels.length;
  final int fontId = 3 + n * 2;
  final List<String> kids = <String>[
    for (int i = 0; i < n; i++) '${i + 3} 0 R',
  ];
  final List<String> objects = <String>[
    '1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n',
    '2 0 obj << /Type /Pages /Kids [${kids.join(' ')}] /Count $n >> endobj\n',
  ];
  final List<String> contents = <String>[];
  for (int i = 0; i < n; i++) {
    final int pageId = i + 3;
    final int contentId = 3 + n + i;
    final String content = 'BT /F1 18 Tf 72 700 Td (${labels[i]}) Tj ET\n';
    objects.add(
      '$pageId 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 200 400] '
      '/Contents $contentId 0 R /Resources << /Font << /F1 $fontId 0 R >> >> >> endobj\n',
    );
    contents.add(
      '$contentId 0 obj << /Length ${content.length} >> stream\n$content\nendstream\nendobj\n',
    );
  }
  objects
    ..addAll(contents)
    ..add(
      '$fontId 0 obj << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> endobj\n',
    );
  return _pdfObjects(objects);
}

Uint8List _pdfObjects(List<String> objs) {
  return _pdfParts(<List<int>>[
    for (final String obj in objs) utf8.encode(obj),
  ]);
}

Uint8List _pdfParts(List<List<int>> parts) {
  final BytesBuilder out = BytesBuilder()..add(utf8.encode('%PDF-1.7\n%\n'));
  final List<int> offsets = <int>[];
  for (final List<int> part in parts) {
    offsets.add(out.length);
    out.add(part);
  }
  final int xrefAt = out.length;
  final StringBuffer xref = StringBuffer(
    'xref\n0 ${parts.length + 1}\n0000000000 65535 f \n',
  );
  for (final int off in offsets) {
    xref.write('${off.toString().padLeft(10, '0')} 00000 n \n');
  }
  xref.write(
    'trailer\n<</Size ${parts.length + 1}/Root 1 0 R>>\nstartxref\n$xrefAt\n%%EOF\n',
  );
  out.add(utf8.encode(xref.toString()));
  return out.takeBytes();
}
