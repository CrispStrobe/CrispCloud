import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:quds_office_engine/src/sheet/legacy/biff_drawings.dart';
import 'package:test/test.dart';

List<int> _u16(int value) => [value & 0xFF, value >> 8 & 0xFF];
List<int> _u32(int value) => [..._u16(value), ..._u16(value >> 16)];

/// A WMF file of 200 x 100 units from records of a number and words.
Uint8List _wmf(List<(int, List<int>)> records, {bool framed = true}) {
  final body = [
    for (final (id, words) in [
      (0x020B, [0, 0]),
      (0x020C, [100, 200]),
      ...records,
      (0, const <int>[]),
    ]) ...[..._u32(words.length + 3), ..._u16(id), ...words.expand(_u16)],
  ];
  final bare = Uint8List.fromList([
    ...[1, 9, 0x300].expand(_u16),
    ..._u32(9 + body.length ~/ 2),
    ..._u16(4),
    ..._u32(100),
    ..._u16(0),
    ...body,
  ]);
  return framed ? OfficeMetafile.framed(bare, [0, 0, 200, 100]) : bare;
}

List<int> _words(List<int> bytes) => [
  for (var i = 0; i < bytes.length; i += 2)
    bytes[i] | (i + 1 < bytes.length ? bytes[i + 1] : 0) << 8,
];

/// An EMF file of 200 x 100 units from records of a number and their data.
Uint8List _emf(List<(int, List<int>)> records) {
  final body = [
    for (final (id, data) in [
      ...records,
      (14, [..._u32(0), ..._u32(16), ..._u32(20)]),
    ]) ...[..._u32(id), ..._u32(data.length + 8), ...data],
  ];
  return Uint8List.fromList([
    ..._u32(1),
    ..._u32(88),
    ...[0, 0, 199, 99].expand(_u32),
    ...[0, 0, 20000, 10000].expand(_u32),
    ..._u32(0x464D4520),
    ..._u32(0x10000),
    ..._u32(88 + body.length),
    ..._u32(records.length + 2),
    ..._u16(8),
    ..._u16(0),
    ...[0, 0, 0].expand(_u32),
    ...[200, 100, 200, 100].expand(_u32),
    ...body,
  ]);
}

/// A bitmap of 2 x 2 points: red and green above blue and white.
List<int> _dib() => [
  ..._u32(40),
  ..._u32(2),
  ..._u32(2),
  ..._u16(1),
  ..._u16(24),
  ...List.filled(24, 0),
  ...[255, 0, 0, 255, 255, 255, 0, 0],
  ...[0, 0, 255, 0, 255, 0, 0, 0],
];

List<int> _pixel(img.Image picture, int x, int y) {
  final pixel = picture.getPixel(x, y);
  return [pixel.r.toInt(), pixel.g.toInt(), pixel.b.toInt(), pixel.a.toInt()];
}

final _drawnWmf = [
  (0x02FA, [0, 3, 0, 0xFF, 0]), // A red pen.
  (0x02FC, [0, 0xFF00, 0, 0]), // A green brush.
  (0x012D, [0]),
  (0x012D, [1]),
  (0x041B, [60, 80, 10, 20]),
];

void main() {
  test('shapes of WMF files have their lines, fills and places', () {
    final drawing = OfficeMetafile.of(_wmf(_drawnWmf))!;
    expect((drawing.width, drawing.height), (200, 100));
    final shape = drawing.marks.single as MetafileShape;
    expect(shape.fill, '00FF00');
    expect(shape.stroke!.color, 'FF0000');
    expect(shape.stroke!.width, 3);
    final corners = [for (final step in shape.steps) ...step.at];
    expect(corners.reduce(max), 80);
    expect(corners.reduce(min), 10);
    final svg = utf8.decode(drawing.toSvg());
    expect(svg, contains('viewBox="0 0 1024 512"'));
    expect(svg, contains('fill="#00FF00"'));
    expect(svg, contains('stroke="#FF0000"'));
  });

  test('what is not known in a metafile does not hide the rest', () {
    final odd = _wmf([
      (0x0626, [9, 4, 1]), // Data for a printer that ends too early.
      (0x0777, [1, 2, 3]),
      (0x012D, [40]), // There is no such object.
      ..._drawnWmf,
    ]);
    expect(OfficeMetafile.of(odd)!.marks, hasLength(1));
    // Files without a head take their size from the window.
    final bare = _wmf(_drawnWmf, framed: false);
    expect(OfficeMetafile.isWmf(bare), isTrue);
    final drawing = OfficeMetafile.of(bare)!;
    expect(drawing.width / drawing.height, closeTo(2, .05));
  });

  test('letters of WMF files keep their size, color and side', () {
    final drawing = OfficeMetafile.of(
      _wmf([
        (
          0x02FB,
          [
            ...[-20 & 0xFFFF, 0, 0, 0, 700, 1, 0, 0, 0],
            ..._words([...ascii.encode('Arial'), 0]),
          ],
        ),
        (0x012D, [0]),
        (0x0209, [0x00FF, 0]),
        (0x012E, [24 | 6]), // In the middle on the base line.
        (0x0521, [2, ..._words(ascii.encode('A&')), 50, 100]),
      ]),
    )!;
    final text = drawing.marks.single as MetafileText;
    expect(text.text, 'A&');
    expect((text.x, text.y, text.size), (100, 50, 20));
    expect((text.color, text.family), ('FF0000', 'Arial'));
    expect((text.bold, text.italic, text.anchor), (true, true, .5));
    final svg = utf8.decode(drawing.toSvg());
    expect(svg, contains('text-anchor="middle"'));
    expect(svg, contains('>A&amp;</text>'));
  });

  test('bitmaps in WMF files are put in their place', () {
    final drawing = OfficeMetafile.of(
      _wmf([
        (
          0x0F43,
          [
            ...[0x0020, 0x00CC, 0],
            ...[2, 2, 0, 0],
            ...[40, 60, 10, 20],
            ..._words(_dib()),
          ],
        ),
      ]),
    )!;
    final picture = drawing.marks.single as MetafileImage;
    expect(picture.place, const Rectangle<double>(20, 10, 60, 40));
    final png = img.decodePng(picture.png)!;
    expect(_pixel(png, 0, 0), [255, 0, 0, 255]);
    expect(_pixel(png, 1, 0), [0, 255, 0, 255]);
    expect(_pixel(png, 0, 1), [0, 0, 255, 255]);
  });

  test('EMF drawings have shapes, clips and letters', () {
    final word = 'Hi'.codeUnits.expand(_u16).toList();
    final drawing = OfficeMetafile.of(
      _emf([
        (9, [..._u32(200), ..._u32(100)]),
        (11, [..._u32(200), ..._u32(100)]),
        (30, [0, 0, 50, 50].expand(_u32).toList()), // A clip.
        (39, [1, 0, 0xFF0000, 0].expand(_u32).toList()), // Blue.
        (37, _u32(1)),
        (43, [10, 20, 90, 60].expand(_u32).toList()),
        (24, _u32(0x0000FF)),
        (22, _u32(24)),
        (
          84,
          [
            ...List.filled(16, 0),
            ..._u32(2),
            ...List.filled(8, 0),
            ..._u32(30),
            ..._u32(40),
            ..._u32(2),
            ..._u32(76),
            ..._u32(0),
            ...List.filled(16, 0),
            ..._u32(0),
            ...word,
          ],
        ),
      ]),
    )!;
    final shape = drawing.marks.first as MetafileShape;
    expect(shape.fill, '0000FF');
    expect(shape.clips, hasLength(1));
    final text = drawing.marks.last as MetafileText;
    expect((text.text, text.color), ('Hi', 'FF0000'));
    expect(utf8.decode(drawing.toSvg()), contains('<clipPath id="c0">'));
  });

  test('damaged metafiles are left out or drawn in part, never thrown', () {
    final files = [
      _wmf(_drawnWmf),
      _wmf([
        (
          0x0F43,
          [
            ...[0x0020, 0x00CC, 0, 2, 2, 0, 0, 40, 60, 10, 20],
            ..._words(_dib()),
          ],
        ),
      ]),
      _emf([
        (30, [0, 0, 50, 50].expand(_u32).toList()),
        (43, [10, 20, 90, 60].expand(_u32).toList()),
      ]),
    ];
    final random = Random(7);
    for (var i = 0; i < 3000; i++) {
      final file = Uint8List.fromList(files[random.nextInt(files.length)]);
      final data = ByteData.sublistView(file);
      for (var n = random.nextInt(6) + 1; n > 0; n--) {
        final at = random.nextInt(file.length - 4);
        if (random.nextBool()) {
          file[at] = random.nextInt(256);
        } else {
          data.setUint32(
            at,
            const [0, 0xFFFFFFFF, 0x7FFFFFFF, 0x80000000][random.nextInt(4)],
            Endian.little,
          );
        }
      }
      final end = random.nextInt(4) == 0
          ? random.nextInt(file.length)
          : file.length;
      OfficeMetafile.of(Uint8List.sublistView(file, 0, end))?.toSvg();
    }
    expect(OfficeMetafile.of(Uint8List(0)), isNull);
    expect(OfficeMetafile.of(_wmf(const [])), isNull);
  });

  test('bitmaps of few colors and packed ones are read', () {
    Uint8List dib(
      int depth,
      int packing,
      List<int> palette,
      List<int> rows, {
      int height = 2,
    }) => Uint8List.fromList([
      ..._u32(40),
      ..._u32(4),
      ..._u32(height),
      ..._u16(1),
      ..._u16(depth),
      ..._u32(packing),
      ..._u32(rows.length),
      ...List.filled(8, 0),
      ..._u32(palette.length),
      ..._u32(0),
      ...palette.expand(_u32),
      ...rows,
    ]);
    List<int> reds(OfficeDib? picture) {
      final png = img.decodePng(picture!.png())!;
      return [
        for (var y = 0; y < png.height; y++)
          for (var x = 0; x < png.width; x++) _pixel(png, x, y).first,
      ];
    }

    const two = [0x000000, 0xFF0000];
    const three = [0x000000, 0xFF0000, 0x800000];
    expect(
      reds(OfficeDib.decode(dib(1, 0, two, [0xA0, 0, 0, 0, 0x50, 0, 0, 0]))),
      [0, 255, 0, 255, 255, 0, 255, 0],
    );
    // The rows of a negative height begin at the top.
    expect(
      reds(
        OfficeDib.decode(
          dib(4, 0, three, [0x12, 0, 0, 0, 0x01, 0x20, 0, 0], height: -2),
        ),
      ),
      [255, 128, 0, 0, 0, 255, 128, 0],
    );
    expect(
      reds(
        OfficeDib.decode(
          dib(8, 1, three, [3, 1, 1, 2, 0, 0, 0, 3, 2, 1, 0, 0, 1, 1, 0, 1]),
        ),
      ),
      [128, 255, 0, 255, 255, 255, 255, 128],
    );
    expect(OfficeDib.decode(Uint8List(12)), isNull);
  });

  test('pictures are named after what they are', () {
    final emf = _emf([
      (43, [10, 20, 90, 60].expand(_u32).toList()),
    ]);
    final wmf = _wmf(_drawnWmf);
    final small = img.Image(width: 2, height: 2);
    for (final (bytes, kind) in [
      (img.encodePng(small), OfficeMedia.png),
      (img.encodeJpg(small), OfficeMedia.jpeg),
      (img.encodeGif(small), OfficeMedia.gif),
      (img.encodeBmp(small), OfficeMedia.bmp),
      (img.encodeTiff(small), OfficeMedia.tiff),
      (wmf, OfficeMedia.wmf),
      (emf, OfficeMedia.emf),
    ]) {
      expect(OfficeMedia.of(bytes), kind);
      expect(OfficeMedia.named('a/b.${kind.extension}'), kind);
    }
    expect(OfficeMedia.of(Uint8List(40)), isNull);
    expect(OfficeMedia.asPng(img.encodeTiff(small)), isNotNull);
    expect(OfficeMedia.asPng(Uint8List.fromList('GIF89a'.codeUnits)), isNull);
  });

  test('metafiles keep their kind in files of all three programs', () async {
    final wmf = _wmf(_drawnWmf);
    OfficeVisual picture() => OfficeVisual(
      kind: OfficeVisualKind.picture,
      title: 'Logo',
      imageBytes: wmf,
      width: 100,
      height: 50,
    );
    WmlDocument document() => WmlDocument(
      sections: [
        WmlSection(
          blocks: [
            WmlParagraph(inlines: [WmlRun(text: 'Above')]),
            WmlVisual(visual: picture()),
          ],
        ),
      ],
    );
    Uint8List? wordPicture(WmlDocument document) => document.sections
        .expand((section) => section.blocks)
        .expand(
          (block) => block is WmlParagraph
              ? block.inlines.map((inline) => (inline as WmlRun).inlineVisual)
              : [block as WmlVisual],
        )
        .nonNulls
        .single
        .visual
        .imageBytes;
    final word = WordSerializer().write(document()).save();
    expect(wordPicture(WordDeserializer().readBytes(word)), wmf);
    final odt = OdtDocumentWriter.writeBytes(document());
    expect(wordPicture(await OdtDocumentReader.readBytes(odt)), wmf);

    final book = SmlWorkbook(
      sheets: [
        SmlWorksheet(name: 'A', sheetId: 1)
          ..drawings.add(SmlDrawing(visual: picture(), col: 1, row: 1)),
      ],
    );
    final sheets = SheetSerializer().write(book).save();
    final ods = OdsSheetWriter.writeBytes(book);
    for (final (bytes, name) in [
      (word, 'word/media/'),
      (sheets, 'xl/media/'),
      (ods, 'Pictures/'),
      (odt, 'Pictures/'),
    ]) {
      final zip = ZipReader.fromBytes(bytes);
      final names = zip.fileNames.where((path) => path.startsWith(name));
      expect(names.single, endsWith('.wmf'));
      expect(zip.read(names.single), wmf);
      final types = name == 'Pictures/'
          ? 'META-INF/manifest.xml'
          : '[Content_Types].xml';
      expect(utf8.decode(zip.read(types)), contains('image/x-wmf'));
    }
    final read = OdsSheetReader.readBytes(ods).sheets.single.drawings.single;
    expect(read.visual.imageBytes, wmf);
  });

  test('PDFs draw metafiles with crop and letters', () {
    final wmf = _wmf([
      ..._drawnWmf,
      (0x012E, [24]),
      (0x0521, [4, ..._words(ascii.encode('Logo')), 90, 10]),
    ]);
    final document = WmlDocument(
      sections: [
        WmlSection(
          blocks: [
            WmlVisual(
              visual: OfficeVisual(
                kind: OfficeVisualKind.picture,
                title: 'Hidden title',
                imageBytes: wmf,
                width: 100,
                height: 50,
                picture: PictureAdjust(cropLeft: .1, borderColor: 'CC3300'),
              ),
            ),
          ],
        ),
      ],
    );
    final list = PdfFile.open(OfficePrint.word(document)).displayList(0);
    expect(list.plainText, contains('Logo'));
    expect(list.plainText, isNot(contains('Hidden title')));
  });

  test('old workbooks show WMF, bitmap and TIFF pictures', () {
    List<int> part(int id, List<int> data, {int instance = 0}) => [
      ..._u16(instance << 4 | 0x0F),
      ..._u16(id),
      ..._u32(data.length),
      ...data,
    ];
    final bare = _wmf(_drawnWmf, framed: false);
    final tiff = img.encodeTiff(img.Image(width: 3, height: 2));
    List<int> packed(int instance, int sums) =>
        part(0xF01B, instance: instance, [
          ...List.filled(16 * sums, 0),
          ..._u32(bare.length),
          ...[0, 0, 200, 100].expand(_u32),
          ...List.filled(12, 0),
          ...[0xFE, 0xFE],
          ...bare,
        ]);
    final blips = [
      packed(0x216, 1),
      packed(0x217, 2),
      part(0xF01F, instance: 0x7A8, [...List.filled(17, 0), ..._dib()]),
      part(0xF029, instance: 0x6E4, [...List.filled(17, 0), ...tiff]),
    ];
    List<int> shape(int picture) => part(0xF004, [
      ...part(0xF00B, instance: 1, [..._u16(0x4104), ..._u32(picture)]),
      ...part(0xF010, [
        for (final number in [0, 1, 0, 2, 0, 3, 0, 4, 0]) ..._u16(number),
      ]),
    ]);
    final sheet = SmlWorksheet(name: 'A', sheetId: 1);
    BiffDrawings(
      Uint8List.fromList(
        part(
          0xF000,
          part(0xF001, [
            for (final blip in blips)
              ...part(0xF007, [...List.filled(36, 0), ...blip]),
          ]),
        ),
      ),
    ).read(
      Uint8List.fromList(
        part(
          0xF002,
          part(0xF003, [
            ...part(0xF004, const []),
            for (var i = 1; i <= blips.length; i++) ...shape(i),
          ]),
        ),
      ),
      sheet,
    );
    final pictures = [
      for (final drawing in sheet.drawings) drawing.visual.imageBytes!,
    ];
    expect(pictures.map(OfficeMedia.of), [
      OfficeMedia.wmf,
      OfficeMedia.wmf,
      OfficeMedia.png,
      OfficeMedia.png,
    ]);
    for (final wmf in pictures.take(2)) {
      final drawing = OfficeMetafile.of(wmf)!;
      expect((drawing.width, drawing.height), (200, 100));
    }
    expect(_pixel(img.decodePng(pictures[2])!, 0, 0), [255, 0, 0, 255]);
    expect(img.decodePng(pictures[3])!.width, 3);
  });
}
