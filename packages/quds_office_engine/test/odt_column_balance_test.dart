import 'dart:io';

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

WmlParagraph _p(String text) => WmlParagraph(
  properties: WmlParagraphProps(
    lineSpacingRule: WmlLineSpacingRule.exact,
    lineSpacing: 18,
    spacingBefore: 0,
    spacingAfter: 0,
  ),
  inlines: [WmlRun(text: text)],
);

WmlSection _section(
  List<WmlBlock> blocks, {
  bool continuous = true,
  bool? balance,
  List<WmlTextColumn> widths = const [],
}) => WmlSection(
  pageSize: const WmlPageSize(width: 480, height: 228),
  margins: const WmlPageMargins(left: 30, right: 30, top: 24, bottom: 24),
  breakKind: continuous
      ? WmlSectionBreakKind.continuous
      : WmlSectionBreakKind.nextPage,
  columnCount: balance == null ? 1 : 2,
  columnSpace: 20,
  balanceColumns: balance,
  textColumns: widths,
  blocks: blocks,
);

void _writeFixture(
  String name,
  WmlDocument document, {
  bool editableNotes = false,
}) {
  final prefix = Platform.environment['CRISP_WRITER_COLUMN_BALANCE_FIXTURE'];
  if (prefix == null) return;
  final stem = '$prefix-$name';
  File('$stem.odt').writeAsBytesSync(
    editableNotes
        ? OdtDocumentWriter.writeEditableZoteroBytes(document)
        : OdtDocumentWriter.writeBytes(document),
  );

  final font = SfntFont.parse(
    File(
      '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
    ).readAsBytesSync(),
  );
  File(
    '$stem-crisp.pdf',
  ).writeAsBytesSync(OfficePdfExport.word(document, font: font));
}

List<({String text, double x, double y})> _linePositions(LaidOutPage page) => [
  for (final line in page.lines) (text: line.text, x: line.x, y: line.y),
];

WmlTable _keptTable({int rows = 2, bool center = false}) => WmlTable(
  grid: [110],
  properties: WmlTableProps(
    cellMargin: 0,
    keepTogether: true,
    alignment: center ? WmlJustification.center : WmlJustification.left,
  ),
  rows: [
    for (var index = 0; index < rows; index++)
      WmlTableRow(
        height: 18,
        heightIsExact: true,
        repeatHeader: index == 0,
        cells: [
          WmlTableCell(blocks: [_p('Row$index')]),
        ],
      ),
  ],
);

WmlDocument _continuedMergeDocument({
  bool mergedHeader = false,
  bool crossesPage = false,
}) {
  final mergeStarts = {
    2,
    if (crossesPage) mergedHeader ? 17 : 18 else 20,
    23,
    if (mergedHeader) 0,
  };
  return WmlDocument(
    sections: [
      _section(
        [
          WmlTable(
            grid: [55, 55],
            properties: WmlTableProps(cellMargin: 0),
            rows: [
              for (var row = 0; row < 25; row++)
                WmlTableRow(
                  height: 18,
                  heightIsExact: true,
                  repeatHeader: row == 0 || (row == 1 && mergedHeader),
                  cells: [
                    WmlTableCell(
                      vMerge: mergeStarts.contains(row)
                          ? WmlVMerge.restart
                          : mergeStarts.contains(row - 1)
                          ? WmlVMerge.cont
                          : WmlVMerge.none,
                      fillColor: mergeStarts.contains(row) ? 'D9E8FA' : null,
                      blocks: [
                        if (!mergeStarts.contains(row - 1)) _p('Left$row'),
                      ],
                    ),
                    WmlTableCell(blocks: [_p('Right$row')]),
                  ],
                ),
            ],
          ),
          _p('After'),
        ],
        continuous: false,
        balance: true,
      )..pageSize = const WmlPageSize(width: 480, height: 230),
    ],
  );
}

void main() {
  test(
    'balances continuous text and keeps surrounding blocks in place',
    () async {
      for (final balance in [true, false]) {
        final doc = WmlDocument(
          sections: [
            _section([_p('Before')], continuous: false),
            _section([
              _p('One\nTwo\nThree\nFour\nFive\nSix'),
            ], balance: balance),
            _section([_p('After')]),
          ],
        );
        final bytes = OdtDocumentWriter.writeBytes(doc);
        final opened = await OdtDocumentReader.readBytes(bytes);
        expect(opened.sections[1].balanceColumns, balance);
        expect(WmlClone.section(opened.sections[1]).balanceColumns, balance);
        final layout = WordLayoutEngine(font: null).layout(opened);
        final lines = layout.pages.single.lines;
        expect(lines.map((line) => line.text), [
          'Before',
          'One',
          'Two',
          'Three',
          'Four',
          'Five',
          'Six',
          'After',
        ]);
        expect(lines[1].x, 30);
        expect(lines[4].x, balance ? 250 : 30);
        expect(lines.last.x, 30);
        expect(lines.last.y, balance ? 96 : 150);

        _writeFixture(balance ? 'on' : 'off', opened);
      }
    },
  );

  test('balances around fixed square and top-bottom text frames', () async {
    for (final wrap in [WmlFrameWrap.square, WmlFrameWrap.topBottom]) {
      final frame = WmlFrame(
        anchor: WmlFrameAnchor.margin,
        x: 0,
        y: 0,
        width: 72,
        height: 36,
        wrap: wrap,
        insetLeft: 8,
        insetTop: 6,
        insetRight: 7,
        insetBottom: 4,
        blocks: [_p('Caption')],
      );
      final body = [for (var index = 1; index <= 8; index++) _p('Body$index')];
      final section = _section(
        [frame, ...body],
        continuous: false,
        balance: true,
      );
      final document = WmlDocument(sections: [section]);
      final page = WordLayoutEngine(font: null).layout(document).pages.single;
      final balanced = _linePositions(page);
      section.balanceColumns = false;
      final normal = WordLayoutEngine(font: null).layout(document).pages.single;
      expect(page.frames.single.frame, same(frame));
      expect(page.frames.single.x, normal.frames.single.x);
      expect(page.frames.single.y, normal.frames.single.y);
      expect(balanced.first, _linePositions(normal).first);
      expect(balanced.map((line) => line.text), [
        'Caption',
        for (var index = 1; index <= 8; index++) 'Body$index',
      ]);
      expect(
        page.lines.skip(1).map((line) => line.paragraphIndex),
        orderedEquals(List.generate(8, (index) => index + 1)),
      );
      final right = balanced.skip(1).where((line) => line.x == 250);
      expect(right.length, wrap == WmlFrameWrap.square ? 4 : 5);
      if (wrap == WmlFrameWrap.square) {
        expect(balanced[1].x, 102);
        expect(balanced[2].x, 102);
        expect(balanced[3].x, 30);
      } else {
        expect(balanced[1].x, 30);
        expect(balanced[1].y, 60);
      }
      section.balanceColumns = true;
      final reopened = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(document),
      );
      final reopenedFrame = reopened.sections.single.blocks.first as WmlFrame;
      expect(reopenedFrame.anchor, frame.anchor);
      expect(reopenedFrame.wrap, frame.wrap);
      expect(reopenedFrame.insetLeft, frame.insetLeft);
      expect(reopenedFrame.insetTop, frame.insetTop);
      expect(
        _linePositions(
          WordLayoutEngine(font: null).layout(reopened).pages.single,
        ),
        balanced,
      );
      _writeFixture('fixed-frame-${wrap.name}', document);
    }
  });

  test('keeps a textless wrapped frame at the start of the final page', () {
    final frame = WmlFrame(
      x: 30,
      y: 24,
      width: 72,
      height: 36,
      wrap: WmlFrameWrap.square,
    );
    final document = WmlDocument(
      sections: [
        _section(
          [frame, for (var index = 0; index < 8; index++) _p('Line$index')],
          continuous: false,
          balance: true,
        ),
      ],
    );
    final page = WordLayoutEngine(font: null).layout(document).pages.single;
    expect(page.frames.single.frame, same(frame));
    expect(page.lines.map((line) => line.x), [
      102,
      102,
      30,
      30,
      250,
      250,
      250,
      250,
    ]);
  });

  test('resumes balanced text after a wrapped frame on the preceding page', () {
    final words = [
      for (var index = 0; index < 120; index++) 'Term${100 + index}',
    ];
    final paragraph = _p(words.join(' '));
    final frame = WmlFrame(
      x: 30,
      y: 24,
      width: 110,
      height: 108,
      wrap: WmlFrameWrap.square,
      blocks: [_p('Caption')],
    );
    final section = _section(
      [frame, paragraph],
      continuous: false,
      balance: true,
    );
    final document = WmlDocument(sections: [section]);
    final pages = WordLayoutEngine(font: null).layout(document).pages;
    section.balanceColumns = false;
    final original = WordLayoutEngine(font: null).layout(document).pages;
    expect(pages, hasLength(2));
    expect(_linePositions(pages.first), _linePositions(original.first));
    expect(pages.first.frames.single.frame, same(frame));
    expect(pages.last.frames, isEmpty);
    final finalLines = pages.last.lines;
    expect(
      finalLines.where((line) => line.x == 250).length,
      greaterThan(original.last.lines.where((line) => line.x == 250).length),
    );
    expect(
      pages
          .expand((page) => page.lines)
          .where((line) => identical(line.sourceParagraph, paragraph))
          .expand((line) => line.text.trim().split(RegExp(r'\s+'))),
      words,
    );
  });

  for (final (wrap, shared) in [
    for (final wrap in [
      PictureWrap.square,
      PictureWrap.tight,
      PictureWrap.through,
      PictureWrap.topAndBottom,
    ])
      for (final shared in [false, true]) (wrap, shared),
  ]) {
    final anchor = shared ? 'shared' : 'standalone';
    test('balances ${wrap.name} with a $anchor anchor', () async {
      final picture = OfficeVisual(
        kind: OfficeVisualKind.picture,
        width: 72,
        height: 36,
        imageBytes: PngBytes.rgba(
          width: 48,
          height: 48,
          plot: (x, y, rgba) {
            rgba[0] = 68;
            rgba[1] = 175;
            rgba[2] = 213;
            rgba[3] = 255;
          },
        ),
        picture: PictureAdjust(
          wrap: wrap,
          wrapDistL: 0,
          wrapDistR: 6,
          wrapDistB: 4,
          wrapOutline: PictureWrapOutline(const [
            (x: 0, y: 0),
            (x: 16200, y: 0),
            (x: 16200, y: 21600),
            (x: 0, y: 21600),
          ]),
        ),
      );
      final owner = _p('Body1');
      final drawing = WmlVisual(visual: picture);
      if (shared) {
        owner.inlines.insert(0, WmlRun(text: '', inlineVisual: drawing));
      }
      final section = _section(
        [
          if (!shared) drawing,
          owner,
          for (var index = 2; index <= 8; index++) _p('Body$index'),
        ],
        continuous: false,
        balance: true,
      );
      final document = WmlDocument(sections: [section]);
      final page = WordLayoutEngine(font: null).layout(document).pages.single;
      final box = page.frames.single;
      expect(box.visual, same(picture));
      expect((box.x, box.y, box.width, box.height), (30, 24, 72, 36));
      expect(page.lines.map((line) => line.text), [
        for (var index = 1; index <= 8; index++) 'Body$index',
      ]);
      expect(page.lines.map((line) => line.paragraphIndex), [
        for (var index = 0; index < 8; index++) index,
      ]);
      final right = page.lines.where((line) => line.x == 250).toList();
      if (wrap == PictureWrap.topAndBottom) {
        expect(page.lines.first.x, 30);
        expect(page.lines.first.y, 64);
        expect(right, hasLength(5));
      } else {
        expect(page.lines.first.x, wrap == PictureWrap.square ? 108 : 90);
        expect(page.lines[1].x, page.lines.first.x);
        expect(page.lines[2].x, page.lines.first.x);
        expect(page.lines[3].x, 30);
        expect(right, hasLength(4));
      }
      final name = '${shared ? 'shared' : 'floating'}-picture-${wrap.name}';
      final imported = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(document),
      );
      final openedPage = WordLayoutEngine(
        font: null,
      ).layout(imported).pages.single;
      expect(_linePositions(openedPage), _linePositions(page));
      final openedPicture = openedPage.frames.single.visual!.picture;
      expect(openedPicture.wrap, wrap);
      expect(openedPicture.wrapDistB, 4);
      expect(openedPicture.wrapDistR, 6);
      if (wrap == PictureWrap.tight || wrap == PictureWrap.through) {
        expect(
          openedPicture.wrapOutline!.points.take(4),
          picture.picture.wrapOutline!.points,
        );
      }
      _writeFixture(name, document);
    });
  }

  for (final (name, previous, offsetY, pictureY) in [
    ('opening-offset', false, 12.0, 36.0),
    ('body-offset', true, 12.0, 54.0),
    ('body-clearance', true, 0.0, 48.0),
  ]) {
    test('top-and-bottom picture placement uses the authored $name', () async {
      final picture = OfficeVisual(
        kind: OfficeVisualKind.picture,
        width: 72,
        height: 36,
        offsetY: offsetY,
        imageBytes: PngBytes.studioCard(width: 8, height: 8),
        picture: PictureAdjust(
          wrap: PictureWrap.topAndBottom,
          wrapDistT: 6,
          wrapDistB: 4,
          wrapDistL: 0,
          wrapDistR: 0,
        ),
      );
      final document = WmlDocument(
        sections: [
          _section([
            if (previous) _p('Before'),
            WmlVisual(visual: picture),
            _p('After'),
          ], continuous: false),
        ],
      );
      final reopened = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(document),
      );
      for (final source in [document, reopened]) {
        final page = WordLayoutEngine(font: null).layout(source).pages.single;
        expect(page.frames.single.y, pictureY);
        expect(page.lines.last.y, pictureY + 40);
      }
      final nativePrefix =
          Platform.environment['CRISP_WRITER_NATIVE_PICTURE_SPACING'];
      if (nativePrefix != null) {
        final bytes = File('$nativePrefix-$name.odt').readAsBytesSync();
        final native = await OdtDocumentReader.readBytes(bytes);
        final page = WordLayoutEngine(font: null).layout(native).pages.single;
        final box = page.frames.single;
        expect(box.visual!.offsetY, closeTo(offsetY, 0.1));
        expect(box.y, closeTo(pictureY, 0.1));
        expect(page.lines.last.y, closeTo(pictureY + 40, 0.1));
      }
      _writeFixture('picture-spacing-$name', document);
    });
  }

  for (final (label, balance, pageCount, x) in [
    ('column', false, 1, 250),
    ('page', null, 2, 30),
  ]) {
    test('top-and-bottom picture keeps its offset after a $label break', () {
      final picture = OfficeVisual(
        kind: OfficeVisualKind.picture,
        width: 72,
        height: 36,
        offsetY: 12,
        picture: PictureAdjust(
          wrap: PictureWrap.topAndBottom,
          wrapDistT: 6,
          wrapDistB: 4,
        ),
      );
      final section = _section(
        [
          for (var index = 0; index < 10; index++) _p('Before$index'),
          WmlVisual(visual: picture),
          _p('After'),
        ],
        continuous: false,
        balance: balance,
      );
      final pages = WordLayoutEngine(
        font: null,
      ).layout(WmlDocument(sections: [section])).pages;
      expect(pages, hasLength(pageCount));
      final box = pages.last.frames.single;
      expect(box.visual, same(picture));
      expect((box.x, box.y), (x, 36));
      expect(pages.last.lines.last.text, 'After');
      expect(pages.last.lines.last.y, 76);
    });
  }

  final nativePictures =
      Platform.environment['CRISP_WRITER_NATIVE_FLOATING_PICTURES'];
  if (nativePictures != null) {
    for (final (wrap, leftCount) in [
      (PictureWrap.square, 4),
      (PictureWrap.tight, 4),
      (PictureWrap.through, 4),
      (PictureWrap.topAndBottom, 3),
    ]) {
      test('reopens LibreOffice-resaved ${wrap.name} picture', () async {
        final bytes = File(
          '$nativePictures-${wrap.name}.odt',
        ).readAsBytesSync();
        final document = await OdtDocumentReader.readBytes(bytes);
        final picture = document.sections
            .singleWhere((section) => section.balanceColumns == true)
            .blocks
            .whereType<WmlVisual>()
            .single
            .visual;
        expect(picture.picture.wrap, wrap);
        expect(picture.picture.wrapDistB, closeTo(4, 0.1));
        expect(picture.picture.wrapDistR, closeTo(6, 0.1));
        expect(picture.width, closeTo(72, 0.1));
        expect(picture.height, closeTo(36, 0.1));
        if (wrap == PictureWrap.tight || wrap == PictureWrap.through) {
          expect(
            picture.picture.wrapOutline!.points,
            contains((x: 16200, y: 21600)),
          );
        }
        final page = WordLayoutEngine(font: null).layout(document).pages.single;
        expect(page.frames.single.visual, same(picture));
        expect(page.lines.map((line) => line.text), [
          for (var index = 1; index <= 8; index++) 'Body$index',
        ]);
        expect(page.lines.where((line) => line.x < 200), hasLength(leftCount));
        if (wrap == PictureWrap.tight || wrap == PictureWrap.through) {
          expect(page.lines.first.x, closeTo(90, 0.15));
        }
      });
    }
  }

  for (final shared in [false, true]) {
    final anchor = shared ? 'shared' : 'standalone';
    test('moves a $anchor anchor into the next column', () {
      final picture = OfficeVisual(
        kind: OfficeVisualKind.picture,
        width: 80,
        height: 42,
        picture: PictureAdjust(wrap: PictureWrap.square, wrapDistR: 6),
      );
      final owner = _p('Body5');
      final drawing = WmlVisual(visual: picture);
      if (shared) {
        owner.inlines.insert(0, WmlRun(text: '', inlineVisual: drawing));
      }
      final section = _section(
        [
          for (var index = 1; index <= 4; index++) _p('Body$index'),
          if (!shared) drawing,
          owner,
          for (var index = 6; index <= 8; index++) _p('Body$index'),
        ],
        continuous: false,
        balance: true,
      );
      final page = WordLayoutEngine(
        font: null,
      ).layout(WmlDocument(sections: [section])).pages.single;
      expect(page.frames.single.visual, same(picture));
      expect((page.frames.single.x, page.frames.single.y), (250, 24));
      expect(page.lines.map((line) => line.x), [
        30,
        30,
        30,
        30,
        336,
        336,
        336,
        250,
      ]);
    });
  }

  test('a picture that changes columns fits the destination column', () {
    final picture = OfficeVisual(
      kind: OfficeVisualKind.picture,
      width: 180,
      height: 36,
      picture: PictureAdjust(wrap: PictureWrap.square, wrapDistB: 0),
    );
    final section = _section(
      [
        for (var index = 1; index <= 4; index++) _p('Body$index'),
        WmlVisual(visual: picture),
        for (var index = 5; index <= 8; index++) _p('Body$index'),
      ],
      continuous: false,
      balance: true,
      widths: const [
        (relativeWidth: 280, startIndent: 0, endIndent: 20),
        (relativeWidth: 140, startIndent: 0, endIndent: 0),
      ],
    );
    final page = WordLayoutEngine(
      font: null,
    ).layout(WmlDocument(sections: [section])).pages.single;
    final box = page.frames.single;
    expect((box.x, box.y, box.width), (310, 24, 140));
    expect(page.lines.skip(4).map((line) => line.x), everyElement(310));
    expect(page.lines[4].y, 60);
  });

  test('balancing keeps a picture placed at the start of the final page', () {
    final picture = OfficeVisual(
      kind: OfficeVisualKind.picture,
      width: 72,
      height: 36,
      picture: PictureAdjust(wrap: PictureWrap.square, wrapDistR: 6),
    );
    final section = _section(
      [
        for (var index = 0; index < 20; index++) _p('Earlier$index'),
        WmlVisual(visual: picture),
        for (var index = 0; index < 8; index++) _p('Final$index'),
      ],
      continuous: false,
      balance: true,
    );
    final document = WmlDocument(sections: [section]);
    final pages = WordLayoutEngine(font: null).layout(document).pages;
    section.balanceColumns = false;
    final ordinary = WordLayoutEngine(font: null).layout(document).pages;
    expect(pages, hasLength(2));
    expect(_linePositions(pages.first), _linePositions(ordinary.first));
    expect(pages.first.frames, isEmpty);
    expect(pages.last.frames.single.visual, same(picture));
    expect(pages.last.lines.map((line) => line.x), [
      108,
      108,
      30,
      30,
      250,
      250,
      250,
      250,
    ]);
  });

  for (final shared in [false, true]) {
    final anchor = shared ? 'shared' : 'standalone';
    test(
      'a continued paragraph keeps every word after wrapping a $anchor picture',
      () {
        final words = [
          for (var index = 100; index < 220; index++) 'Word$index',
        ];
        final paragraph = _p(words.join(' '));
        final picture = OfficeVisual(
          kind: OfficeVisualKind.picture,
          width: 110,
          height: 108,
          picture: PictureAdjust(wrap: PictureWrap.square, wrapDistR: 8),
        );
        final drawing = WmlVisual(visual: picture);
        if (shared) {
          paragraph.inlines.insert(0, WmlRun(text: '', inlineVisual: drawing));
        }
        final section = _section(
          [if (!shared) drawing, paragraph],
          continuous: false,
          balance: true,
        );
        final document = WmlDocument(sections: [section]);
        final pages = WordLayoutEngine(font: null).layout(document).pages;
        section.balanceColumns = false;
        final ordinary = WordLayoutEngine(font: null).layout(document).pages;
        expect(pages, hasLength(2));
        expect(pages.first.frames.single.visual, same(picture));
        expect(pages.last.frames, isEmpty);
        expect(_linePositions(pages.first), _linePositions(ordinary.first));
        expect(
          pages.last.lines.where((line) => line.x == 250).length,
          greaterThan(
            ordinary.last.lines.where((line) => line.x == 250).length,
          ),
        );
        expect(
          pages
              .expand((page) => page.lines)
              .expand((line) => line.text.trim().split(RegExp(r'\s+'))),
          words,
        );
      },
    );
  }

  test('unequal widths rewrap the balanced text and keep every word', () {
    final words = [for (var index = 0; index < 19; index++) 'Word00$index'];
    final doc = WmlDocument(
      sections: [
        _section(
          [_p(words.join(' '))],
          continuous: false,
          balance: true,
          widths: const [
            (relativeWidth: 280, startIndent: 0, endIndent: 20),
            (relativeWidth: 140, startIndent: 0, endIndent: 0),
          ],
        ),
      ],
    );
    final page = WordLayoutEngine(font: null).layout(doc).pages.single;
    final left = page.lines.where((line) => line.x == 30);
    final right = page.lines.where((line) => line.x == 310);
    expect(left.length, greaterThan(1));
    expect(right.length, greaterThan(1));
    expect((left.last.y - right.last.y).abs(), lessThanOrEqualTo(18));
    expect(
      left.first.text.split(' ').length,
      greaterThan(right.first.text.split(' ').length),
    );
    expect(
      page.lines.expand((line) => line.text.trim().split(RegExp(r'\s+'))),
      words,
    );
    _writeFixture('unequal', doc);
  });

  test('balancing respects Keep lines together and widow control', () {
    for (final text in ['One\nTwo\nThree', 'One\nTwo\nThree\nFour']) {
      final paragraph = _p(text)
        ..properties.keepTogether = text.endsWith('Four');
      final doc = WmlDocument(
        sections: [
          _section([paragraph], continuous: false, balance: true),
        ],
      );
      final lines = WordLayoutEngine(font: null).layout(doc).pages.single.lines;
      expect(lines.map((line) => line.x), everyElement(30));
      expect(lines.map((line) => line.text), text.split('\n'));
    }
  });

  test(
    'balanced headings keep their chain across ODT and DOCX exchange',
    () async {
      final heading = _p('Heading')..properties.keepWithNext = true;
      final subtitle = _p('Subtitle')..properties.keepWithNext = true;
      final body = _p('Body1\nBody2')..properties.widowControl = true;
      final doc = WmlDocument(
        sections: [
          _section(
            [_p('Intro1'), _p('Intro2'), heading, subtitle, body, _p('After')],
            continuous: false,
            balance: true,
          ),
        ],
      );
      final opened = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(doc),
      );
      final word = WordDeserializer().readBytes(
        WordSerializer().writeBytes(opened),
      );
      for (final document in [opened, word]) {
        expect(
          document.paragraphs.elementAt(4).properties.widowControl,
          isTrue,
        );
        expect(document.paragraphs.map((p) => p.properties.keepWithNext), [
          false,
          false,
          true,
          true,
          false,
          false,
        ]);
      }
      final balanced = WordLayoutEngine(font: null).layout(opened).pages.single;
      expect(balanced.lines.map((line) => line.text), [
        'Intro1',
        'Intro2',
        'Heading',
        'Subtitle',
        'Body1',
        'Body2',
        'After',
      ]);
      expect(balanced.lines.map((line) => line.x), [
        30,
        30,
        250,
        250,
        250,
        250,
        250,
      ]);
      expect(balanced.lines[2].y, 24);
      _writeFixture('keep-next', opened);

      for (final paragraph in opened.paragraphs) {
        paragraph.properties.keepWithNext = false;
      }
      final independent = WordLayoutEngine(
        font: null,
      ).layout(opened).pages.single;
      expect(independent.lines.map((line) => line.x), [
        30,
        30,
        30,
        30,
        250,
        250,
        250,
      ]);
    },
  );

  test('an indented empty paragraph stays with its linked heading', () {
    final heading = _p('Heading')..properties.keepWithNext = true;
    final blank = _p('')..properties.indent = const WmlIndent(left: 30);
    final doc = WmlDocument(
      sections: [
        _section(
          [_p('Intro1'), _p('Intro2'), heading, blank, _p('After')],
          continuous: false,
          balance: true,
        ),
      ],
    );
    final lines = WordLayoutEngine(font: null).layout(doc).pages.single.lines;
    expect(lines.map((line) => line.text), [
      'Intro1',
      'Intro2',
      'Heading',
      '',
      'After',
    ]);
    expect(lines.map((line) => line.x), [30, 30, 250, 280, 250]);
  });

  test('Keep with next measures the destination column at its own width', () {
    for (final narrowFirst in [true, false]) {
      final heading = _p('Heading')..properties.keepWithNext = true;
      final body = _p('Detail1 Detail2 Detail3 Detail4 Detail5 Detail6')
        ..properties.keepTogether = true;
      final section = _section(
        [_p(narrowFirst ? 'Intro1' : 'Intro1\nIntro2\nIntro3'), heading, body],
        continuous: false,
        balance: false,
        widths: narrowFirst
            ? const [
                (relativeWidth: 85, startIndent: 0, endIndent: 10),
                (relativeWidth: 335, startIndent: 0, endIndent: 0),
              ]
            : const [
                (relativeWidth: 345, startIndent: 0, endIndent: 10),
                (relativeWidth: 75, startIndent: 0, endIndent: 0),
              ],
      )..pageSize = const WmlPageSize(width: 480, height: 120);
      final doc = WmlDocument(sections: [section]);
      final lines = WordLayoutEngine(
        font: null,
      ).layout(doc).pages.expand((page) => page.lines);
      final title = lines.singleWhere(
        (line) => line.sourceParagraph == heading,
      );
      expect(title.pageIndex, 0);
      expect(title.x, narrowFirst ? 115 : 30);
      if (narrowFirst) {
        expect(
          lines
              .where((line) => line.sourceParagraph == body)
              .map((line) => line.x),
          everyElement(115),
        );
      }
    }
  });

  test(
    'a kept table moves intact with balanced text after ODT reopen',
    () async {
      final doc = WmlDocument(
        sections: [
          _section(
            [
              _p('Intro1'),
              _p('Intro2'),
              _p('Intro3'),
              _keptTable(),
              _p('End1'),
              _p('End2'),
            ],
            continuous: false,
            balance: true,
          ),
          _section([_p('After')]),
        ],
      );
      final opened = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(doc),
      );
      final table = opened.sections.first.blocks.whereType<WmlTable>().single;
      expect(WordTable.keepsTogether(table), isTrue);
      final page = WordLayoutEngine(font: null).layout(opened).pages.single;
      expect(page.lines.map((line) => line.text), [
        'Intro1',
        'Intro2',
        'Intro3',
        'Row0',
        'Row1',
        'End1',
        'End2',
        'After',
      ]);
      expect(
        page.lines.map((line) => line.paragraphIndex),
        List.generate(8, (index) => index),
      );
      final cells = page.frames.where((frame) => identical(frame.table, table));
      expect(
        cells.map((frame) => (frame.tableRow, frame.x, frame.y, frame.height)),
        [(0, 250.0, 24.0, 18.0), (1, 250.0, 42.0, 18.0)],
      );
      expect(page.lines.last.y, 96);
      _writeFixture('kept-table', opened);
    },
  );

  test('balanced tables split between rows and repeat their header', () async {
    final table = _keptTable(rows: 5)..properties.keepTogether = false;
    final original = WmlDocument(
      sections: [
        _section(
          [_p('Intro'), table, _p('End')],
          continuous: false,
          balance: true,
        ),
      ],
    );
    final doc = await OdtDocumentReader.readBytes(
      OdtDocumentWriter.writeBytes(original),
    );
    final imported = doc.sections.first.blocks.whereType<WmlTable>().single;
    expect(WordTable.keepsTogether(imported), isFalse);
    final page = WordLayoutEngine(font: null).layout(doc).pages.single;
    expect(page.lines.map((line) => line.text), [
      'Intro',
      'Row0',
      'Row1',
      'Row2',
      'Row0',
      'Row3',
      'Row4',
      'End',
    ]);
    expect(page.lines.map((line) => line.paragraphIndex), [
      0,
      1,
      2,
      3,
      1,
      4,
      5,
      6,
    ]);
    expect(page.lines.map((line) => line.x), [
      30,
      30,
      30,
      30,
      250,
      250,
      250,
      250,
    ]);
    final repeated = page.lines.singleWhere(
      (line) => line.isRepeatedTableHeader,
    );
    expect(repeated.sourceParagraph, same(page.lines[1].sourceParagraph));
    final cells = page.frames.where(
      (frame) => identical(frame.table, imported),
    );
    expect(
      cells.map(
        (frame) => (frame.tableRow, frame.x, frame.isRepeatedTableHeader),
      ),
      [
        (0, 30.0, false),
        (1, 30.0, false),
        (2, 30.0, false),
        (0, 250.0, true),
        (3, 250.0, false),
        (4, 250.0, false),
      ],
    );
    _writeFixture('split-table', doc);
  });

  test('balancing moves an auto-height row instead of splitting its text', () {
    final table = WmlTable(
      grid: [110],
      properties: WmlTableProps(cellMargin: 0),
      rows: [
        for (final (index, text) in [
          'Row0',
          'Row1a\nRow1b',
          'Row2a\nRow2b',
          'Row3',
        ].indexed)
          WmlTableRow(
            repeatHeader: index == 0,
            cells: [
              WmlTableCell(blocks: [_p(text)]),
            ],
          ),
      ],
    );
    final doc = WmlDocument(
      sections: [
        _section(
          [_p('Intro'), table, _p('End')],
          continuous: false,
          balance: true,
          widths: const [
            (relativeWidth: 280, startIndent: 0, endIndent: 20),
            (relativeWidth: 140, startIndent: 0, endIndent: 0),
          ],
        ),
      ],
    );
    final page = WordLayoutEngine(font: null).layout(doc).pages.single;
    expect(page.lines.map((line) => line.text), [
      'Intro',
      'Row0',
      'Row1a',
      'Row1b',
      'Row0',
      'Row2a',
      'Row2b',
      'Row3',
      'End',
    ]);
    expect(page.lines.map((line) => line.x), [
      30,
      30,
      30,
      30,
      310,
      310,
      310,
      310,
      310,
    ]);
    expect(
      page.frames
          .where((frame) => identical(frame.table, table))
          .map((frame) => frame.tableRow),
      [0, 1, 0, 2, 3],
    );
  });

  test('a balanced row moves its nested table to the next column', () async {
    final inner = WmlTable(
      grid: [80],
      properties: WmlTableProps(cellMargin: 0),
      rows: [
        for (final text in ['Nested1', 'Nested2'])
          WmlTableRow(
            cells: [
              WmlTableCell(blocks: [_p(text)]),
            ],
          ),
      ],
    );
    final outer = _keptTable(rows: 5)..properties.keepTogether = false;
    outer.rows[4]
      ..height = null
      ..heightIsExact = false;
    outer.rows[4].cells.single.blocks
      ..clear()
      ..addAll([inner, _p('CellEnd')]);
    final original = WmlDocument(
      sections: [
        _section(
          [_p('Intro'), outer, _p('End')],
          continuous: false,
          balance: true,
        ),
      ],
    );
    final document = await OdtDocumentReader.readBytes(
      OdtDocumentWriter.writeBytes(original),
    );
    final reopened = document.sections.single.blocks
        .whereType<WmlTable>()
        .single;
    final nested = reopened.rows[4].cells.single.blocks
        .whereType<WmlTable>()
        .single;
    final page = WordLayoutEngine(font: null).layout(document).pages.single;
    expect(page.lines.map((line) => (line.text, line.x, line.paragraphIndex)), [
      ('Intro', 30.0, 0),
      ('Row0', 30.0, 1),
      ('Row1', 30.0, 2),
      ('Row2', 30.0, 3),
      ('Row3', 30.0, 4),
      ('Row0', 250.0, 1),
      ('Nested1', 250.0, 5),
      ('Nested2', 250.0, 6),
      ('CellEnd', 250.0, 7),
      ('End', 250.0, 8),
    ]);
    final host = page.frames.singleWhere(
      (frame) => identical(frame.table, reopened) && frame.tableRow == 4,
    );
    final children = page.frames
        .where((frame) => identical(frame.table, nested))
        .toList();
    expect(children.map((frame) => (frame.y, frame.height)), [
      (host.y, 18.0),
      (host.y + 18, 18.0),
    ]);
    expect(host.height, 54);
    expect(
      page.lines[6].sourceParagraph,
      same(nested.rows.first.cells.single.blocks.single),
    );
    expect(page.lines[5].isRepeatedTableHeader, isTrue);
    _writeFixture('nested-table', document);
  });

  for (final (firstMergeRow, leftRows, rightRows) in [
    (
      1,
      'Intro Left0 Right0 Left1 Right1 Right2 Left3',
      'Left0 Right0 Left4 Right4 Left5 Right5 Left6 Right6 End',
    ),
    (
      2,
      'Intro Left0 Right0 Left1 Right1 Left2 Right2 Right3 Left4',
      'Left0 Right0 Left5 Right5 Left6 Right6 End',
    ),
  ]) {
    test(
      'overlapping vertical merges from row $firstMergeRow share a column after ODT reopen',
      () async {
        final table = WmlTable(
          grid: [55, 55],
          properties: WmlTableProps(cellMargin: 0),
          rows: [
            for (var row = 0; row <= 6; row++)
              WmlTableRow(
                height: 18,
                heightIsExact: true,
                repeatHeader: row == 0,
                cells: [
                  for (var col = 0; col < 2; col++)
                    WmlTableCell(
                      vMerge: row == firstMergeRow + col
                          ? WmlVMerge.restart
                          : row == firstMergeRow + col + 1
                          ? WmlVMerge.cont
                          : WmlVMerge.none,
                      fillColor: row == firstMergeRow + col ? 'D9E8FA' : null,
                      blocks: [
                        if (row != firstMergeRow + col + 1)
                          _p('${col == 0 ? 'Left' : 'Right'}$row'),
                      ],
                    ),
                ],
              ),
          ],
        );
        final original = WmlDocument(
          sections: [
            _section(
              [_p('Intro'), table, _p('End')],
              continuous: false,
              balance: true,
            ),
          ],
        );
        final document = await OdtDocumentReader.readBytes(
          OdtDocumentWriter.writeBytes(original),
        );
        final opened = document.sections.single.blocks
            .whereType<WmlTable>()
            .single;
        final page = WordLayoutEngine(font: null).layout(document).pages.single;
        final left = page.lines.where((line) => line.x < 200);
        final right = page.lines.where((line) => line.x >= 200);
        expect(left.map((line) => line.text), leftRows.split(' '));
        expect(right.map((line) => line.text), rightRows.split(' '));
        expect(
          right
              .where((line) => line.isRepeatedTableHeader)
              .map((line) => line.text),
          ['Left0', 'Right0'],
        );
        for (final (row, column) in [
          (firstMergeRow, 0),
          (firstMergeRow + 1, 1),
        ]) {
          final master = page.frames.singleWhere(
            (frame) =>
                identical(frame.table, opened) &&
                frame.tableRow == row &&
                frame.tableCol == column,
          );
          final continuation = page.frames.singleWhere(
            (frame) =>
                identical(frame.table, opened) &&
                frame.tableRow == row + 1 &&
                frame.tableCol == column,
          );
          expect(master.fillColor, 'D9E8FA');
          expect(master.height, 36);
          expect(continuation.x, master.x);
          expect(continuation.y, master.y + 18);
          expect(continuation.height, 0);
          expect(continuation.paragraphIndex, isNull);
          expect(
            master.paragraphIndex,
            page.lines
                .singleWhere(
                  (line) => identical(
                    line.sourceParagraph,
                    opened.rows[row].cells[column].blocks.single,
                  ),
                )
                .paragraphIndex,
          );
        }
        if (firstMergeRow == 1) _writeFixture('merged-table', document);
      },
    );
  }

  test('a final page can begin with a moved table in unequal columns', () {
    final table = _keptTable(center: true);
    final doc = WmlDocument(
      sections: [
        _section(
          [
            for (var index = 0; index < 19; index++) _p('Intro$index'),
            table,
            _p('End1'),
            _p('End2'),
            _p('End3'),
          ],
          continuous: false,
          balance: true,
          widths: const [
            (relativeWidth: 280, startIndent: 0, endIndent: 20),
            (relativeWidth: 140, startIndent: 0, endIndent: 0),
          ],
        ),
      ],
    );
    final pages = WordLayoutEngine(font: null).layout(doc).pages;
    expect(pages, hasLength(2));
    expect(pages.first.lines.length, 19);
    expect(pages.last.lines.map((line) => line.text), [
      'Row0',
      'Row1',
      'End1',
      'End2',
      'End3',
    ]);
    final cells = pages.last.frames.where(
      (frame) => identical(frame.table, table),
    );
    expect(cells.map((frame) => frame.x), [105, 105]);
    expect(pages.last.lines.skip(2).map((line) => line.x), [30, 310, 310]);
  });

  for (final (header, exactRows) in [
    (true, true),
    (true, false),
    (false, true),
  ]) {
    test(
      'balances continued table rows with header=$header and exact=$exactRows',
      () async {
        final table = _keptTable(rows: 25)..properties.keepTogether = false;
        table.rows.first.repeatHeader = header;
        if (!exactRows) {
          for (final row in table.rows) {
            row.height = null;
            row.heightIsExact = false;
          }
        }
        final original = WmlDocument(
          sections: [
            _section([table, _p('After')], continuous: false, balance: true)
              ..pageSize = const WmlPageSize(width: 480, height: 230),
          ],
        );
        final doc = await OdtDocumentReader.readBytes(
          OdtDocumentWriter.writeBytes(original),
        );
        final imported = doc.sections.single.blocks
            .whereType<WmlTable>()
            .single;
        final balanced = WordLayoutEngine(font: null).layout(doc);
        doc.sections.single.balanceColumns = false;
        final sequential = WordLayoutEngine(font: null).layout(doc);
        doc.sections.single.balanceColumns = true;
        expect(balanced.pages, hasLength(2));
        expect(
          _linePositions(balanced.pages.first),
          _linePositions(sequential.pages.first),
        );
        final leftStart = header ? 19 : 20;
        final last = balanced.pages.last;
        expect(
          last.lines.map((line) => (line.text, line.x, line.paragraphIndex)),
          [
            if (header) ('Row0', 30.0, 0),
            for (var row = leftStart; row <= 22; row++) ('Row$row', 30.0, row),
            if (header) ('Row0', 250.0, 0),
            ('Row23', 250.0, 23),
            ('Row24', 250.0, 24),
            ('After', 250.0, 25),
          ],
        );
        final boxes = last.frames.where(
          (frame) => identical(frame.table, imported),
        );
        expect(
          boxes.map(
            (frame) => (frame.tableRow, frame.x, frame.isRepeatedTableHeader),
          ),
          [
            if (header) (0, 30.0, true),
            for (var row = leftStart; row <= 22; row++) (row, 30.0, false),
            if (header) (0, 250.0, true),
            (23, 250.0, false),
            (24, 250.0, false),
          ],
        );
        expect(
          last.lines
              .firstWhere((line) => !line.isRepeatedTableHeader)
              .sourceParagraph,
          same(imported.rows[leftStart].cells.single.blocks.single),
        );
        if (header && exactRows) _writeFixture('continued-table', doc);
      },
    );
  }

  for (final mergedHeader in [false, true]) {
    test(
      'balances continued merge groups with merged header=$mergedHeader',
      () async {
        final doc = await OdtDocumentReader.readBytes(
          OdtDocumentWriter.writeBytes(
            _continuedMergeDocument(mergedHeader: mergedHeader),
          ),
        );
        final table = doc.sections.single.blocks.whereType<WmlTable>().single;
        final balanced = WordLayoutEngine(font: null).layout(doc);
        doc.sections.single.balanceColumns = false;
        final sequential = WordLayoutEngine(font: null).layout(doc);
        doc.sections.single.balanceColumns = true;
        expect(balanced.pages, hasLength(2));
        expect(
          _linePositions(balanced.pages.first),
          _linePositions(sequential.pages.first),
        );
        final page = balanced.pages.last;
        final firstBodyRow = mergedHeader ? 18 : 19;
        final lastLeftRow = mergedHeader ? 21 : 22;
        expect(
          page.lines
              .where((line) => line.x < 200 && !line.isRepeatedTableHeader)
              .map((line) => line.text),
          [
            for (var row = firstBodyRow; row <= lastLeftRow; row++) ...[
              if (row != 21) 'Left$row',
              'Right$row',
            ],
          ],
        );
        expect(
          page.lines
              .where((line) => line.x >= 200 && !line.isRepeatedTableHeader)
              .map((line) => line.text),
          [
            if (mergedHeader) ...['Left22', 'Right22'],
            'Left23',
            'Right23',
            'Right24',
            'After',
          ],
        );
        for (final (row, x, repeated) in [
          if (mergedHeader) ...[(0, 30.0, true), (0, 250.0, true)],
          (20, 30.0, false),
          (23, 250.0, false),
        ]) {
          final boxes = page.frames.where(
            (frame) =>
                identical(frame.table, table) &&
                frame.tableCol == 0 &&
                frame.x == x,
          );
          final master = boxes.singleWhere((frame) => frame.tableRow == row);
          final covered = boxes.singleWhere(
            (frame) => frame.tableRow == row + 1,
          );
          expect(master.isRepeatedTableHeader, repeated);
          expect(master.fillColor, 'D9E8FA');
          expect(master.height, 36);
          expect(covered.height, 0);
          expect(covered.paragraphIndex, isNull);
          final line = page.lines.singleWhere(
            (line) => line.x == x && line.text == 'Left$row',
          );
          expect(master.paragraphIndex, line.paragraphIndex);
          expect(
            line.sourceParagraph,
            same(table.rows[row].cells.first.blocks.single),
          );
        }
        _writeFixture(
          mergedHeader
              ? 'continued-merged-header-table'
              : 'continued-merged-table',
          doc,
        );
      },
    );
  }

  for (final mergedHeader in [false, true]) {
    test(
      'balances a page starting inside a vertical merge with merged header=$mergedHeader',
      () async {
        final doc = await OdtDocumentReader.readBytes(
          OdtDocumentWriter.writeBytes(
            _continuedMergeDocument(
              crossesPage: true,
              mergedHeader: mergedHeader,
            ),
          ),
        );
        final table = doc.sections.single.blocks.whereType<WmlTable>().single;
        final balanced = WordLayoutEngine(font: null).layout(doc);
        expect(balanced.pages, hasLength(2));
        final ownerRow = mergedHeader ? 17 : 18;
        final firstRightRow = mergedHeader ? 22 : 23;
        final last = balanced.pages.last;
        expect(
          last.lines
              .where((line) => !line.isRepeatedTableHeader)
              .map((line) => (line.text, line.x >= 200)),
          [
            for (var row = ownerRow + 1; row < 25; row++) ...[
              if (row != ownerRow + 1 && row != 24)
                ('Left$row', row >= firstRightRow),
              ('Right$row', row >= firstRightRow),
            ],
            ('After', true),
          ],
        );
        final carried = last.frames.singleWhere(
          (frame) =>
              identical(frame.table, table) &&
              frame.tableRow == ownerRow &&
              frame.tableCol == 0,
        );
        final previous = balanced.pages.first.frames.singleWhere(
          (frame) =>
              identical(frame.table, table) &&
              frame.tableRow == ownerRow &&
              frame.tableCol == 0,
        );
        expect(carried.fillColor, 'D9E8FA');
        expect(carried.x, 30);
        expect(carried.height, 18);
        expect(carried.tableRowGeometry?.row, ownerRow + 1);
        expect(carried.paragraphIndex, previous.paragraphIndex);
        expect(carried.paragraphEnd, previous.paragraphEnd);
        expect(
          balanced.pages
              .expand((page) => page.lines)
              .where((line) => line.text == 'Left$ownerRow'),
          hasLength(1),
        );
        doc.sections.single.balanceColumns = false;
        final sequential = WordLayoutEngine(font: null).layout(doc);
        expect(
          _linePositions(balanced.pages.first),
          _linePositions(sequential.pages.first),
        );
        expect(
          _linePositions(last),
          isNot(_linePositions(sequential.pages.last)),
        );
        doc.sections.single.balanceColumns = true;
        _writeFixture(
          mergedHeader
              ? 'page-inside-merge-header-table'
              : 'page-inside-merge-table',
          doc,
        );
      },
    );
  }

  test(
    'preserves multiple merge owners when the first owner is two pages back',
    () {
      final table = WmlTable(
        grid: [65, 65, 65],
        properties: WmlTableProps(cellMargin: 0),
        rows: [
          for (var row = 0; row < 44; row++)
            WmlTableRow(
              height: 18,
              heightIsExact: true,
              repeatHeader: row == 0,
              cells: [
                for (final (column, first, last, fill) in [
                  (0, 4, 39, 'D9E8FA'),
                  (1, 34, 41, 'FBE2D5'),
                  (2, -1, -1, ''),
                ])
                  WmlTableCell(
                    vMerge: row == first
                        ? WmlVMerge.restart
                        : row > first && row <= last
                        ? WmlVMerge.cont
                        : WmlVMerge.none,
                    fillColor: row == first ? fill : null,
                    blocks: [
                      if (row <= first || row > last) _p('C${column}R$row'),
                    ],
                  ),
              ],
            ),
        ],
      );
      final doc = WmlDocument(
        sections: [
          _section([table, _p('After')], continuous: false, balance: true),
        ],
      );
      final engine = WordLayoutEngine(font: null);
      final pages = engine.layout(doc).pages;
      expect(pages, hasLength(3));
      final last = pages.last;
      for (final (column, row, height, fill) in [
        (0, 4, 54.0, 'D9E8FA'),
        (1, 34, 90.0, 'FBE2D5'),
      ]) {
        final owner = pages
            .take(2)
            .expand((page) => page.lines)
            .singleWhere(
              (line) => identical(
                line.sourceParagraph,
                table.rows[row].cells[column].blocks.single,
              ),
            );
        final carried = last.frames.singleWhere(
          (frame) =>
              identical(frame.table, table) &&
              frame.tableRow == row &&
              frame.tableCol == column,
        );
        expect(carried.fillColor, fill);
        expect(carried.height, height);
        expect(carried.tableRowGeometry?.row, 37);
        expect(carried.paragraphIndex, owner.paragraphIndex);
        expect(carried.paragraphEnd, owner.paragraphIndex);
      }
      expect(
        last.lines
            .where((line) => !line.isRepeatedTableHeader && line.x >= 200)
            .map((line) => line.text),
        [
          for (var row = 42; row < 44; row++)
            for (var col = 0; col < 3; col++) 'C${col}R$row',
          'After',
        ],
      );
      doc.sections.single.balanceColumns = false;
      final sequential = engine.layout(doc).pages;
      expect(
        pages.take(2).map(_linePositions),
        sequential.take(2).map(_linePositions),
      );
    },
  );

  for (final mergedHeader in [false, true]) {
    test(
      'rebalances a carried merge across the final columns with merged header=$mergedHeader',
      () async {
        final original = _continuedMergeDocument(
          crossesPage: true,
          mergedHeader: mergedHeader,
        );
        final sourceTable = original.sections.single.blocks
            .whereType<WmlTable>()
            .single;
        final ownerRow = mergedHeader ? 17 : 18;
        final mergeEnd = mergedHeader ? 28 : 30;
        final count = mergeEnd + 3;
        for (var row = ownerRow + 2; row < count; row++) {
          final replacement = WmlTableRow(
            height: 18,
            heightIsExact: true,
            cells: [
              WmlTableCell(
                vMerge: row <= mergeEnd ? WmlVMerge.cont : WmlVMerge.none,
                blocks: [if (row > mergeEnd) _p('Left$row')],
              ),
              WmlTableCell(blocks: [_p('Right$row')]),
            ],
          );
          if (row < sourceTable.rows.length) {
            sourceTable.rows[row] = replacement;
          } else {
            sourceTable.rows.add(replacement);
          }
        }
        final doc = await OdtDocumentReader.readBytes(
          OdtDocumentWriter.writeBytes(original),
        );
        final table = doc.sections.single.blocks.whereType<WmlTable>().single;
        final engine = WordLayoutEngine(font: null);
        final pages = engine.layout(doc).pages;
        expect(pages, hasLength(2));
        final split = mergedHeader ? 25 : 26;
        final last = pages.last;
        expect(
          last.lines
              .where((line) => !line.isRepeatedTableHeader)
              .map((line) => (line.text, line.x >= 200)),
          [
            for (var row = ownerRow + 1; row < count; row++) ...[
              if (row > mergeEnd) ('Left$row', row >= split),
              ('Right$row', row >= split),
            ],
            ('After', true),
          ],
        );
        final carried = last.frames.where(
          (frame) =>
              identical(frame.table, table) &&
              frame.tableRow == ownerRow &&
              frame.tableCol == 0,
        );
        final owner = pages.first.lines.singleWhere(
          (line) => identical(
            line.sourceParagraph,
            table.rows[ownerRow].cells.first.blocks.single,
          ),
        );
        expect(
          carried.map(
            (frame) => (
              frame.x,
              frame.height,
              frame.tableRowGeometry?.row,
              frame.fillColor,
              frame.paragraphIndex,
              frame.paragraphEnd,
            ),
          ),
          [
            (
              30.0,
              (split - ownerRow - 1) * 18.0,
              ownerRow + 1,
              'D9E8FA',
              owner.paragraphIndex,
              owner.paragraphIndex,
            ),
            (
              250.0,
              (mergeEnd + 1 - split) * 18.0,
              split,
              'D9E8FA',
              owner.paragraphIndex,
              owner.paragraphIndex,
            ),
          ],
        );
        expect(
          last.lines.any(
            (line) => identical(line.sourceParagraph, owner.sourceParagraph),
          ),
          isFalse,
        );
        doc.sections.single.balanceColumns = false;
        final sequential = engine.layout(doc).pages;
        expect(_linePositions(pages.first), _linePositions(sequential.first));
        expect(_linePositions(last), isNot(_linePositions(sequential.last)));
        doc.sections.single.balanceColumns = true;
        _writeFixture(
          mergedHeader ? 'spanning-merge-header-table' : 'spanning-merge-table',
          doc,
        );
      },
    );
  }

  test(
    'a carried merge retains one cell owner across three balanced columns',
    () {
      const ownerRow = 27;
      const mergeEnd = 44;
      final table = WmlTable(
        grid: [75, 75],
        properties: WmlTableProps(cellMargin: 0),
        rows: [
          for (var row = 0; row < 48; row++)
            WmlTableRow(
              height: 18,
              heightIsExact: true,
              repeatHeader: row == 0,
              cells: [
                WmlTableCell(
                  vMerge: row == ownerRow
                      ? WmlVMerge.restart
                      : row > ownerRow && row <= mergeEnd
                      ? WmlVMerge.cont
                      : WmlVMerge.none,
                  fillColor: row == ownerRow ? 'D9E8FA' : null,
                  blocks: [
                    if (row <= ownerRow || row > mergeEnd) _p('Left$row'),
                  ],
                ),
                WmlTableCell(blocks: [_p('Right$row')]),
              ],
            ),
        ],
      );
      final doc = WmlDocument(
        sections: [
          _section([table, _p('After')], continuous: false, balance: true)
            ..pageSize = const WmlPageSize(width: 640, height: 230)
            ..columnCount = 3,
        ],
      );
      final pages = WordLayoutEngine(font: null).layout(doc).pages;
      expect(pages, hasLength(2));
      final master = pages.first.lines.singleWhere(
        (line) => line.text == 'Left$ownerRow',
      );
      final last = pages.last;
      final carried = last.frames.where(
        (frame) =>
            identical(frame.table, table) &&
            frame.tableRow == ownerRow &&
            frame.tableCol == 0,
      );
      expect(
        carried.map(
          (frame) => (
            frame.x,
            frame.height,
            frame.tableRowGeometry?.row,
            frame.fillColor,
            frame.paragraphIndex,
            frame.paragraphEnd,
          ),
        ),
        [
          (
            30.0,
            126.0,
            28,
            'D9E8FA',
            master.paragraphIndex,
            master.paragraphIndex,
          ),
          (
            230.0,
            126.0,
            35,
            'D9E8FA',
            master.paragraphIndex,
            master.paragraphIndex,
          ),
          (
            430.0,
            54.0,
            42,
            'D9E8FA',
            master.paragraphIndex,
            master.paragraphIndex,
          ),
        ],
      );
      expect(
        last.lines
            .where(
              (line) =>
                  line.text.startsWith('Right') && !line.isRepeatedTableHeader,
            )
            .map((line) => (line.text, line.x)),
        [
          for (var row = 28; row < 48; row++)
            ('Right$row', 105.0 + ((row - 28) ~/ 7) * 200),
        ],
      );
      expect(
        last.lines.where((line) => line.isRepeatedTableHeader),
        hasLength(6),
      );
    },
  );

  for (final (header, tie) in [
    (false, false),
    (true, false),
    (false, true),
    (true, true),
  ]) {
    test(
      'balances a carried-over row fragment with header=$header and tied breaks=$tie',
      () async {
        final lineCount = header ? 20 : 22;
        final tall = _p(
          List.generate(lineCount, (index) => 'Line$index').join('\n'),
        );
        final table = _keptTable(rows: 7)..properties.keepTogether = false;
        table.rows.first.repeatHeader = false;
        table.rows.first
          ..height = null
          ..heightIsExact = false;
        table.rows.first.cells.single
          ..fillColor = 'D9E8FA'
          ..blocks.clear()
          ..blocks.add(tall);
        if (header) {
          table.rows.insert(
            0,
            WmlTableRow(
              repeatHeader: true,
              cells: [
                WmlTableCell(blocks: [_p('Header')]),
              ],
            ),
          );
        }
        final original = WmlDocument(
          sections: [
            _section(
              [table, _p('After'), if (!tie) _p('End')],
              continuous: false,
              balance: true,
            )..pageSize = const WmlPageSize(width: 480, height: 230),
          ],
        );
        final doc = await OdtDocumentReader.readBytes(
          OdtDocumentWriter.writeBytes(original),
        );
        final reopened = doc.sections.single.blocks
            .whereType<WmlTable>()
            .single;
        final balanced = WordLayoutEngine(font: null).layout(doc);
        doc.sections.single.balanceColumns = false;
        final sequential = WordLayoutEngine(font: null).layout(doc);
        doc.sections.single.balanceColumns = true;
        expect(balanced.pages, hasLength(2));
        expect(
          _linePositions(balanced.pages.first),
          _linePositions(sequential.pages.first),
        );
        final last = balanced.pages.last;
        final tallRow = header ? 1 : 0;
        final lastLeftRow = tie ? 2 : 3;
        final carriedText = 'Line${lineCount - 1}';
        expect(
          last.lines.map((line) => (line.text, line.x, line.paragraphIndex)),
          [
            if (header) ('Header', 30.0, 0),
            ('Line${lineCount - 2}', 30.0, tallRow),
            (carriedText, 30.0, tallRow),
            for (var row = 1; row <= lastLeftRow; row++)
              ('Row$row', 30.0, tallRow + row),
            if (header) ('Header', 250.0, 0),
            for (var row = lastLeftRow + 1; row <= 6; row++)
              ('Row$row', 250.0, tallRow + row),
            ('After', 250.0, tallRow + 7),
            if (!tie) ('End', 250.0, tallRow + 8),
          ],
        );
        final fragment = last.frames.singleWhere(
          (frame) =>
              identical(frame.table, reopened) && frame.tableRow == tallRow,
        );
        final originalFragment = sequential.pages.last.frames.singleWhere(
          (frame) =>
              identical(frame.table, reopened) && frame.tableRow == tallRow,
        );
        expect(
          (fragment.x, fragment.y, fragment.width, fragment.height),
          (
            originalFragment.x,
            originalFragment.y,
            originalFragment.width,
            originalFragment.height,
          ),
        );
        expect(fragment.fillColor, 'D9E8FA');
        final line = last.lines.singleWhere((line) => line.text == carriedText);
        expect(line.isParagraphStart, isFalse);
        expect(
          line.sourceParagraph,
          same(reopened.rows[tallRow].cells.single.blocks.single),
        );
        expect(
          last.lines.where((line) => line.isRepeatedTableHeader),
          hasLength(header ? 2 : 0),
        );
        if (!header) {
          _writeFixture(
            tie ? 'row-fragment-tie-table' : 'row-fragment-table',
            doc,
          );
        }
      },
    );
  }

  test('an earlier tied break moves a complete vertical merge group', () async {
    final table = _keptTable(rows: 7)..properties.keepTogether = false;
    final tallRow = table.rows.first;
    tallRow
      ..repeatHeader = false
      ..height = null
      ..heightIsExact = false;
    tallRow.cells.single.blocks
      ..clear()
      ..add(_p(List.generate(22, (index) => 'Line$index').join('\n')));
    table.rows[1].height = 36;
    table.rows[2].cells.single.vMerge = WmlVMerge.restart;
    table.rows[3].cells.single.vMerge = WmlVMerge.cont;
    final original = WmlDocument(
      sections: [
        _section([table, _p('After')], continuous: false, balance: true)
          ..pageSize = const WmlPageSize(width: 480, height: 230),
      ],
    );
    final doc = await OdtDocumentReader.readBytes(
      OdtDocumentWriter.writeBytes(original),
    );
    final reopened = doc.sections.single.blocks.whereType<WmlTable>().single;
    final pages = WordLayoutEngine(font: null).layout(doc).pages;
    expect(pages, hasLength(2));
    final last = pages.last;
    expect(last.lines.map((line) => (line.text, line.x)), [
      ('Line20', 30.0),
      ('Line21', 30.0),
      ('Row1', 30.0),
      ('Row2', 250.0),
      ('Row4', 250.0),
      ('Row5', 250.0),
      ('Row6', 250.0),
      ('After', 250.0),
    ]);
    final merged = last.frames.singleWhere(
      (frame) => identical(frame.table, reopened) && frame.tableRow == 2,
    );
    final covered = last.frames.singleWhere(
      (frame) => identical(frame.table, reopened) && frame.tableRow == 3,
    );
    expect((merged.x, merged.height), (250.0, 36.0));
    expect(
      (covered.x, covered.height, covered.paragraphIndex),
      (250.0, 0.0, null),
    );
  });

  for (final (lineCount, description) in [
    (24, 'a completed row fragment leaves following text available to balance'),
    (
      36,
      'a row fragment spanning both final columns rebalances its remaining lines',
    ),
  ]) {
    test(description, () {
      final table = WmlTable(
        grid: [110],
        properties: WmlTableProps(cellMargin: 0),
        rows: [
          WmlTableRow(
            cells: [
              WmlTableCell(
                blocks: [
                  _p(
                    List.generate(
                      lineCount,
                      (index) => 'Line$index',
                    ).join('\n'),
                  ),
                ],
              ),
            ],
          ),
        ],
      );
      final doc = WmlDocument(
        sections: [
          _section([table, _p('After')], continuous: false, balance: true)
            ..pageSize = const WmlPageSize(width: 480, height: 232),
        ],
      );
      final balanced = WordLayoutEngine(font: null).layout(doc);
      expect(balanced.pages, hasLength(2));
      expect(balanced.pages.last.lines.first.text, 'Line20');
      doc.sections.single.balanceColumns = false;
      final sequential = WordLayoutEngine(font: null).layout(doc);
      if (lineCount == 24) {
        final page = balanced.pages.last;
        expect(page.lines.map((line) => (line.text, line.x)), [
          for (var index = 20; index < 24; index++) ('Line$index', 30.0),
          ('After', 250.0),
        ]);
        expect(page.lines.last.paragraphIndex, 1);
        expect(
          _linePositions(balanced.pages.first),
          _linePositions(sequential.pages.first),
        );
      } else {
        expect(balanced.pages.last.lines.map((line) => (line.text, line.x)), [
          for (var index = 20; index < 36; index++)
            ('Line$index', index < 29 ? 30.0 : 250.0),
          ('After', 250.0),
        ]);
        expect(
          _linePositions(balanced.pages.first),
          _linePositions(sequential.pages.first),
        );
        doc.sections.single.balanceColumns = true;
        _writeFixture('spanning-row-fragment-table', doc);
      }
    });
  }

  test(
    'rebalances a split row across repeated headers after ODT reopen',
    () async {
      final row = _p(List.generate(34, (index) => 'Line$index').join('\n'));
      (row.inlines.single as WmlRun).properties.color = '225588';
      final doc = WmlDocument(
        sections: [
          _section(
            [
              WmlTable(
                grid: [110],
                properties: WmlTableProps(cellMargin: 0),
                rows: [
                  WmlTableRow(
                    repeatHeader: true,
                    cells: [
                      WmlTableCell(blocks: [_p('Header')]),
                    ],
                  ),
                  WmlTableRow(
                    cells: [
                      WmlTableCell(fillColor: 'D9E8FA', blocks: [row]),
                    ],
                  ),
                ],
              ),
              _p('After'),
            ],
            continuous: false,
            balance: true,
          )..pageSize = const WmlPageSize(width: 480, height: 232),
        ],
      );
      final reopened = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(doc),
      );
      final table = reopened.sections.single.blocks
          .whereType<WmlTable>()
          .single;
      final rowSource =
          table.rows.last.cells.single.blocks.single as WmlParagraph;
      final engine = WordLayoutEngine(font: null);
      final pages = engine.layout(reopened).pages;
      expect(pages, hasLength(2));
      final last = pages.last;
      expect(
        last.lines.map((line) => (line.text, line.x, line.paragraphIndex)),
        [
          ('Header', 30.0, 0),
          for (var index = 18; index < 27; index++) ('Line$index', 30.0, 1),
          ('Header', 250.0, 0),
          for (var index = 27; index < 34; index++) ('Line$index', 250.0, 1),
          ('After', 250.0, 2),
        ],
      );
      final sourceLines = last.lines.where((line) => line.paragraphIndex == 1);
      expect(
        sourceLines.map((line) => line.sourceParagraph),
        everyElement(same(rowSource)),
      );
      expect(
        sourceLines.map((line) => line.isParagraphStart),
        everyElement(isFalse),
      );
      for (final (index, line) in sourceLines.indexed) {
        expect(
          line.glyphs.first.glyph.logicalIndex,
          rowSource.text.indexOf('Line${index + 18}'),
        );
        expect(line.glyphs.first.color, '225588');
      }
      final rowFrames = last.frames.where(
        (frame) => identical(frame.table, table) && frame.tableRow == 1,
      );
      expect(
        rowFrames.map((frame) => (frame.x, frame.height, frame.fillColor)),
        [(30.0, 162.0, 'D9E8FA'), (250.0, 126.0, 'D9E8FA')],
      );
      expect(
        last.lines.where((line) => line.isRepeatedTableHeader),
        hasLength(2),
      );
      reopened.sections.single.balanceColumns = false;
      final sequential = engine.layout(reopened).pages;
      expect(_linePositions(pages.first), _linePositions(sequential.first));
      reopened.sections.single.balanceColumns = true;
      _writeFixture('spanning-row-header-fragment-table', reopened);
    },
  );

  test(
    'rebalances staggered cell text without sharing the cells source offsets',
    () {
      final left = _p(List.generate(35, (index) => 'Left$index').join('\n'));
      final right = _p(List.generate(35, (index) => 'Right$index').join('\n'))
        ..properties.spacingBefore = 9;
      final table = WmlTable(
        grid: [80, 90],
        properties: WmlTableProps(cellMargin: 0),
        rows: [
          WmlTableRow(
            cells: [
              WmlTableCell(blocks: [left]),
              WmlTableCell(blocks: [right]),
            ],
          ),
        ],
      );
      final doc = WmlDocument(
        sections: [
          _section(
            [table, _p('After')],
            continuous: false,
            balance: true,
            widths: const [
              (relativeWidth: 250, startIndent: 0, endIndent: 20),
              (relativeWidth: 170, startIndent: 0, endIndent: 0),
            ],
          ),
        ],
      );
      final engine = WordLayoutEngine(font: null);
      final balanced = engine.layout(doc).pages;
      expect(balanced, hasLength(2));
      for (final (label, paragraph) in [('Left', left), ('Right', right)]) {
        final lines = balanced
            .expand((page) => page.lines)
            .where((line) => identical(line.sourceParagraph, paragraph));
        expect(lines.map((line) => line.text), [
          for (var index = 0; index < 35; index++) '$label$index',
        ]);
        for (final line in lines) {
          expect(
            line.glyphs.first.glyph.logicalIndex,
            paragraph.text.indexOf(line.text),
          );
        }
      }
      doc.sections.single.balanceColumns = false;
      final sequential = engine.layout(doc).pages;
      expect(_linePositions(balanced.first), _linePositions(sequential.first));
      expect(
        _linePositions(balanced.last),
        isNot(_linePositions(sequential.last)),
      );
      double rowBottom(LaidOutPage page) => page.frames
          .where((frame) => identical(frame.table, table))
          .map((frame) => frame.y + frame.height)
          .reduce((a, b) => a > b ? a : b);
      expect(rowBottom(balanced.last), lessThan(rowBottom(sequential.last)));
    },
  );

  for (final (lineCount, lastRow, ownerRow) in [
    (20, 8, 1),
    (30, 4, 1),
    (30, 4, 2),
  ]) {
    test(
      'balances the remaining split row inside a vertical merge with $lineCount lines and owner row $ownerRow',
      () async {
        final tall = _p(
          List.generate(lineCount, (index) => 'Line$index').join('\n'),
        );
        (tall.inlines.single as WmlRun).properties.color = '225588';
        final table = WmlTable(
          grid: [65, 75],
          properties: WmlTableProps(cellMargin: 0),
          rows: [
            for (var row = 0; row <= lastRow; row++)
              WmlTableRow(
                height: row == 2 ? null : 18,
                heightIsExact: row != 2,
                repeatHeader: row == 0,
                cells: [
                  WmlTableCell(
                    vMerge: row == ownerRow
                        ? WmlVMerge.restart
                        : row > ownerRow && row <= 3
                        ? WmlVMerge.cont
                        : WmlVMerge.none,
                    fillColor: row == ownerRow ? 'D9E8FA' : null,
                    borderTop: row == ownerRow ? true : null,
                    blocks: [if (row <= ownerRow || row > 3) _p('Left$row')],
                  ),
                  WmlTableCell(blocks: [row == 2 ? tall : _p('Right$row')]),
                ],
              ),
          ],
        );
        final original = WmlDocument(
          sections: [
            _section([table, _p('After')], continuous: false, balance: true)
              ..pageSize = const WmlPageSize(width: 480, height: 232),
          ],
        );
        final doc = await OdtDocumentReader.readBytes(
          OdtDocumentWriter.writeBytes(original),
        );
        final reopened = doc.sections.single.blocks
            .whereType<WmlTable>()
            .single;
        final source =
            reopened.rows[2].cells.last.blocks.single as WmlParagraph;
        final engine = WordLayoutEngine(font: null);
        final pages = engine.layout(doc).pages;
        expect(pages, hasLength(2));
        final tallLines = pages
            .expand((page) => page.lines)
            .where((line) => identical(line.sourceParagraph, source))
            .toList();
        expect(tallLines.map((line) => line.text), [
          for (var index = 0; index < lineCount; index++) 'Line$index',
        ]);
        for (final line in tallLines) {
          expect(
            line.glyphs.first.glyph.logicalIndex,
            source.text.indexOf(line.text),
          );
          expect(line.glyphs.first.color, '225588');
        }
        final last = pages.last;
        final spansColumns = lineCount == 30;
        final master = pages.first.lines.singleWhere(
          (line) => line.text == 'Left$ownerRow',
        );
        final carried = last.frames.where(
          (frame) =>
              identical(frame.table, reopened) &&
              frame.tableRow == ownerRow &&
              frame.tableCol == 0,
        );
        expect(
          carried.map(
            (frame) =>
                (frame.x, frame.height, frame.paragraphIndex, frame.fillColor),
          ),
          [
            (
              30.0,
              spansColumns ? 144.0 : 72.0,
              master.paragraphIndex,
              'D9E8FA',
            ),
            if (spansColumns) (250.0, 108.0, master.paragraphIndex, 'D9E8FA'),
          ],
        );
        expect(
          tallLines
              .where((line) => line.pageIndex == 1)
              .map((line) => (line.text, line.x >= 200)),
          [
            for (var index = 17; index < lineCount; index++)
              ('Line$index', spansColumns && index >= 25),
          ],
        );
        expect(
          last.lines.where((line) => line.isRepeatedTableHeader),
          hasLength(4),
        );
        doc.sections.single.balanceColumns = false;
        final sequential = engine.layout(doc).pages;
        expect(_linePositions(pages.first), _linePositions(sequential.first));
        expect(_linePositions(last), isNot(_linePositions(sequential.last)));
        final sequentialFragments = sequential.last.frames.where(
          (frame) =>
              identical(frame.table, reopened) &&
              frame.tableRow == ownerRow &&
              frame.tableCol == 0,
        );
        expect(
          carried.map((frame) => frame.strokeTop),
          sequentialFragments.map((frame) => frame.strokeTop),
        );
        doc.sections.single.balanceColumns = true;
        if (ownerRow == 1) {
          _writeFixture(
            spansColumns
                ? 'replayed-merge-row-table'
                : 'retained-merge-row-table',
            doc,
          );
        }
      },
    );
  }

  test(
    'an originating split merge keeps its top border only on the opening slice',
    () {
      final table = WmlTable(
        grid: [65, 75],
        properties: WmlTableProps(cellMargin: 0, borders: false),
        rows: [
          WmlTableRow(
            cells: [
              WmlTableCell(
                vMerge: WmlVMerge.restart,
                borderTop: true,
                blocks: [_p('Master')],
              ),
              WmlTableCell(
                blocks: [
                  _p(List.generate(36, (index) => 'Line$index').join('\n')),
                ],
              ),
            ],
          ),
          WmlTableRow(
            height: 18,
            heightIsExact: true,
            cells: [
              WmlTableCell(vMerge: WmlVMerge.cont),
              WmlTableCell(blocks: [_p('End')]),
            ],
          ),
        ],
      );
      final doc = WmlDocument(
        sections: [
          _section([table, _p('After')], continuous: false, balance: true),
        ],
      );
      final pages = WordLayoutEngine(font: null).layout(doc).pages;
      expect(pages, hasLength(2));
      Iterable<LaidOutBox> pieces(LaidOutPage page) => page.frames.where(
        (frame) =>
            identical(frame.table, table) &&
            frame.tableRow == 0 &&
            frame.tableCol == 0 &&
            frame.height > 0,
      );
      expect(pieces(pages.first).map((frame) => frame.strokeTop), [
        true,
        false,
      ]);
      expect(
        pieces(pages.last).map((frame) => (frame.height, frame.strokeTop)),
        [(162.0, false), (144.0, false)],
      );
    },
  );

  test('a table continued onto the final page keeps its natural break', () {
    final table = _keptTable(rows: 25);
    final doc = WmlDocument(
      sections: [
        _section([table, _p('After')], continuous: false, balance: true),
      ],
    );
    final balanced = WordLayoutEngine(font: null).layout(doc);
    expect(balanced.pages.length, greaterThan(1));
    expect(
      balanced.pages.last.frames.any((box) => box.isRepeatedTableHeader),
      isTrue,
    );
    doc.sections.single.balanceColumns = false;
    final sequential = WordLayoutEngine(font: null).layout(doc);
    expect(wordLayoutFingerprint(balanced), wordLayoutFingerprint(sequential));
  });

  test('an edit before a balanced section invalidates its old positions', () {
    final before = _p('Before');
    final after = _p('After');
    final doc = WmlDocument(
      sections: [
        _section([before], continuous: false),
        _section([_p('One\nTwo\nThree\nFour\nFive\nSix')], balance: true),
        _section([after]),
      ],
    );
    final engine = WordLayoutEngine(font: null);
    final original = engine.layout(doc, updateFields: false);
    (before.inlines.single as WmlRun).text = 'Before\nExtra';
    final edited = engine.layout(
      doc,
      updateFields: false,
      reuse: original,
      dirtyParagraphs: {before},
    );
    final full = WordLayoutEngine(font: null).layout(doc, updateFields: false);
    expect(wordLayoutFingerprint(edited), wordLayoutFingerprint(full));
    expect(edited.pages.single.lines.last.y, 114);
  });

  test('edits after a balanced section can still reuse page checkpoints', () {
    final after = _p('After');
    final doc = WmlDocument(
      sections: [
        _section(
          [_p('One\nTwo\nThree\nFour')],
          continuous: false,
          balance: true,
        ),
        _section([after, _p('End')]),
      ],
    );
    final engine = WordLayoutEngine(font: null);
    final original = engine.layout(doc, updateFields: false);
    final count = WordIncrementalLayoutStats.incremental;
    (after.inlines.single as WmlRun).text = 'Changed';
    final edited = engine.layout(
      doc,
      updateFields: false,
      reuse: original,
      dirtyParagraphs: {after},
    );
    expect(WordIncrementalLayoutStats.incremental, count + 1);
    expect(
      wordLayoutFingerprint(edited),
      wordLayoutFingerprint(
        WordLayoutEngine(font: null).layout(doc, updateFields: false),
      ),
    );
  });

  test('balances only the final page when it starts a paragraph', () {
    final paragraphs = [
      for (var index = 0; index < 25; index++) _p('Line$index'),
    ];
    final doc = WmlDocument(
      sections: [_section(paragraphs, continuous: false, balance: true)],
    );
    final balanced = WordLayoutEngine(font: null).layout(doc).pages;
    expect(balanced, hasLength(2));
    expect(balanced.first.lines, hasLength(20));
    expect(balanced.last.lines.map((line) => line.x), [30, 30, 30, 250, 250]);
    expect(
      balanced.expand((page) => page.lines).map((line) => line.text),
      paragraphs.map((paragraph) => paragraph.text),
    );
    _writeFixture('multipage', doc);
  });

  test('balances a continued paragraph and leaves its first page intact', () {
    final words = [for (var index = 0; index < 25; index++) 'Line$index'];
    final paragraph = _p(words.join('\n'));
    final doc = WmlDocument(
      sections: [
        _section([paragraph], continuous: false, balance: true),
        _section([_p('After')]),
      ],
    );
    final balanced = WordLayoutEngine(font: null).layout(doc).pages;
    expect(balanced, hasLength(2));
    expect(balanced.first.lines.map((line) => line.text), words.take(20));
    expect(balanced.last.lines.map((line) => line.text), [
      ...words.skip(20),
      'After',
    ]);
    expect(balanced.last.lines.map((line) => line.x), [
      30,
      30,
      30,
      250,
      250,
      30,
    ]);
    expect(balanced.last.lines.last.y, 78);
    expect(balanced.last.lines.first.isParagraphStart, isFalse);
    expect(balanced.last.lines.first.sourceParagraph, same(paragraph));
    _writeFixture('continuation', doc);

    doc.sections.first.balanceColumns = false;
    final sequential = WordLayoutEngine(font: null).layout(doc).pages;
    expect(_linePositions(balanced.first), _linePositions(sequential.first));
    expect(
      sequential.last.lines.take(5).map((line) => line.x),
      everyElement(30),
    );
  });

  test('a continued paragraph does not repeat its indent or spacing', () {
    final words = [for (var index = 0; index < 25; index++) 'Line$index'];
    final paragraph = _p(words.join('\r\n'));
    paragraph.properties
      ..indent = const WmlIndent(firstLine: 12)
      ..spacingBefore = 4
      ..shadingFill = 'F4E4C3';
    final doc = WmlDocument(
      sections: [
        _section([paragraph], continuous: false, balance: true),
      ],
    );
    final pages = WordLayoutEngine(font: null).layout(doc).pages;
    expect(pages, hasLength(2));
    expect(pages.first.lines.first.x, 42);
    expect(pages.first.lines.first.y, 28);
    final finalLines = pages.last.lines;
    expect(finalLines.map((line) => line.text), words.skip(19));
    expect(finalLines.map((line) => line.x), [30, 30, 30, 250, 250, 250]);
    expect(finalLines.first.y, 24);
    expect(finalLines[3].y, 24);
    expect(finalLines.every((line) => !line.isParagraphStart), isTrue);
    final shades = pages.last.frames.where(
      (frame) => frame.kind == LaidOutBoxKind.paragraphShade,
    );
    expect(shades.map((frame) => (frame.x, frame.y, frame.height)), [
      (30.0, 24.0, 54.0),
      (250.0, 24.0, 54.0),
    ]);
  });

  test('unequal continuation preserves source offsets and styled runs', () {
    final words = [
      for (var index = 0; index < 110; index++)
        'Word${index.toString().padLeft(3, '0')}',
    ];
    // Reflow crosses a run boundary on page two. The non-BMP character on
    // page one must still count as two UTF-16 units in the continued offsets.
    words[0] = '😀Word000';
    final prefix = '${words.take(99).join(' ')} ';
    final suffix = words.skip(99).join(' ');
    final paragraph = _p(prefix);
    paragraph.inlines.add(
      WmlRun(
        text: suffix,
        properties: WmlRunProps(color: 'A00000'),
      ),
    );
    final doc = WmlDocument(
      sections: [
        _section(
          [paragraph],
          continuous: false,
          balance: true,
          widths: const [
            (relativeWidth: 280, startIndent: 0, endIndent: 20),
            (relativeWidth: 140, startIndent: 0, endIndent: 0),
          ],
        ),
      ],
    );
    var fullRunMeasurements = 0;
    final pages = WordLayoutEngine(
      font: null,
      measureRun: (text, _, _, _) {
        if (text.length > 500) fullRunMeasurements++;
        return null;
      },
    ).layout(doc).pages;
    expect(
      fullRunMeasurements,
      2,
      reason: 'Shape once per layout and once for the shared trials',
    );
    expect(pages, hasLength(2));
    final last = pages.last.lines;
    expect(last.first.isParagraphStart, isFalse);
    final left = last.where((line) => line.x == 30);
    final right = last.where((line) => line.x == 310);
    expect(left.length, greaterThan(1));
    expect(right.length, greaterThan(1));
    expect((left.last.y - right.last.y).abs(), lessThanOrEqualTo(18));
    expect(
      pages
          .expand((page) => page.lines)
          .expand((line) => line.text.trim().split(RegExp(r'\s+'))),
      words,
    );
    for (final glyph in last.expand((line) => line.glyphs)) {
      final offset = glyph.glyph.logicalIndex;
      final codePoint = paragraph.text.codeUnitAt(offset);
      expect(glyph.glyph.codePoint, codePoint);
      expect(glyph.color == 'A00000', offset >= prefix.length);
    }

    doc.sections.single.balanceColumns = false;
    final sequential = WordLayoutEngine(
      font: null,
      measureRun: (_, _, _, _) => null,
    ).layout(doc).pages;
    expect(_linePositions(pages.first), _linePositions(sequential.first));
    expect(_linePositions(pages.last), isNot(_linePositions(sequential.last)));
  });

  test(
    'balances the columns after an authored break in a three-column section',
    () async {
      final firstBody = _p('Body1')..properties.columnBreakBefore = true;
      final doc = WmlDocument(
        sections: [
          _section(
              [
                _p('Intro1'),
                _p('Intro2'),
                firstBody,
                for (var index = 2; index <= 8; index++) _p('Body$index'),
              ],
              continuous: false,
              balance: true,
            )
            ..pageSize = const WmlPageSize(width: 490, height: 228)
            ..columnCount = 3,
          _section([_p('After')])
            ..pageSize = const WmlPageSize(width: 490, height: 228),
        ],
      );
      final reopened = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(doc),
      );
      final header = reopened.sections.first.blocks
          .whereType<WmlParagraph>()
          .elementAt(2);
      expect(header.properties.columnBreakBefore, isTrue);
      final page = WordLayoutEngine(font: null).layout(reopened).pages.single;
      expect(page.lines.map((line) => (line.text, line.x)), [
        ('Intro1', 30.0),
        ('Intro2', 30.0),
        for (var index = 1; index <= 4; index++) ('Body$index', 180.0),
        for (var index = 5; index <= 8; index++) ('Body$index', 330.0),
        ('After', 30.0),
      ]);
      expect(page.lines.last.y, 96);
      _writeFixture('authored-column', reopened);
    },
  );

  for (final pageBreak in [true, false]) {
    test(
      'balances after an authored ${pageBreak ? 'page' : 'column'} break opens the last page',
      () async {
        final firstBody = _p('Body1');
        firstBody.properties
          ..pageBreakBefore = pageBreak
          ..columnBreakBefore = !pageBreak;
        final doc = WmlDocument(
          sections: [
            _section(
              [
                for (var index = 1; index <= 12; index++) _p('Intro$index'),
                firstBody,
                for (var index = 2; index <= 8; index++) _p('Body$index'),
              ],
              continuous: false,
              balance: true,
            ),
          ],
        );
        final reopened = await OdtDocumentReader.readBytes(
          OdtDocumentWriter.writeBytes(doc),
        );
        final balanced = WordLayoutEngine(font: null).layout(reopened);
        expect(balanced.pages, hasLength(2));
        expect(
          balanced.pages.last.lines.map(
            (line) => (line.text, line.x, line.paragraphIndex),
          ),
          [
            for (var index = 1; index <= 8; index++)
              ('Body$index', index <= 4 ? 30.0 : 250.0, index + 11),
          ],
        );
        reopened.sections.single.balanceColumns = false;
        final sequential = WordLayoutEngine(font: null).layout(reopened);
        expect(
          _linePositions(balanced.pages.first),
          _linePositions(sequential.pages.first),
        );
        reopened.sections.single.balanceColumns = true;
        _writeFixture(
          pageBreak ? 'authored-page' : 'page-opening-column',
          reopened,
        );
      },
    );
  }

  test('a continued paragraph does not replay its authored column break', () {
    final paragraph = _p(List.generate(18, (index) => 'Line$index').join('\n'))
      ..properties.columnBreakBefore = true;
    final doc = WmlDocument(
      sections: [
        _section([paragraph], continuous: false, balance: true),
      ],
    );
    final pages = WordLayoutEngine(font: null).layout(doc).pages;
    expect(pages, hasLength(2));
    expect(pages.first.lines.map((line) => line.x), everyElement(250));
    expect(pages.last.lines.map((line) => (line.text, line.x)), [
      for (var index = 10; index < 18; index++)
        ('Line$index', index < 14 ? 30.0 : 250.0),
    ]);
  });

  for (final unequal in [false, true]) {
    test('balances after inline page breaks with unequal widths=$unequal', () {
      const prefix = 'First 🍀';
      const middle = 'Second';
      const suffix = 'Third';
      final paragraph = _p(prefix)
        ..inlines.addAll([
          WmlBreak(WmlBreakType.page),
          WmlRun(text: middle),
          WmlBreak(WmlBreakType.page),
          WmlRun(text: suffix)..properties.color = '225588',
        ]);
      final doc = WmlDocument(
        sections: [
          _section(
            [
              paragraph,
              for (var index = 1; index <= 7; index++) _p('Body$index'),
            ],
            continuous: false,
            balance: true,
            widths: unequal
                ? const [
                    (relativeWidth: 170, startIndent: 0, endIndent: 20),
                    (relativeWidth: 250, startIndent: 0, endIndent: 0),
                  ]
                : const [],
          ),
        ],
      );
      final layout = WordLayoutEngine(font: null).layout(doc);
      expect(layout.pages, hasLength(3));
      expect(layout.pages[0].lines.single.text, prefix);
      expect(layout.pages[1].lines.single.text, middle);
      final lines = layout.pages.last.lines;
      final right = doc.sections.single.columnOriginX(1);
      expect(lines.map((line) => (line.text, line.x)), [
        (suffix, 30.0),
        for (var index = 1; index <= 7; index++)
          ('Body$index', index <= 3 ? 30.0 : right),
      ]);
      expect(lines.first.paragraphIndex, 0);
      expect(lines.first.sourceParagraph, same(paragraph));
      expect(lines.first.isParagraphStart, isFalse);
      expect(
        lines.first.glyphs.first.glyph.logicalIndex,
        prefix.length + middle.length,
      );
      expect(
        lines.first.glyphs.map((glyph) => glyph.color),
        everyElement('225588'),
      );
    });
  }

  test(
    'balances a fragment continued onto a later page after an inline break',
    () {
      const prefix = 'Intro 🍀';
      final suffix = List.generate(28, (index) => 'Line$index').join('\n');
      final paragraph = _p(prefix)
        ..inlines.addAll([WmlBreak(WmlBreakType.page), WmlRun(text: suffix)]);
      final doc = WmlDocument(
        sections: [
          _section([paragraph], continuous: false, balance: true),
        ],
      );
      final engine = WordLayoutEngine(font: null);
      final pages = engine.layout(doc).pages;
      expect(pages, hasLength(3));
      expect(pages.last.lines.map((line) => (line.text, line.x)), [
        for (var index = 20; index < 28; index++)
          ('Line$index', index < 24 ? 30.0 : 250.0),
      ]);
      for (final (index, line) in pages.last.lines.indexed) {
        expect(line.sourceParagraph, same(paragraph));
        expect(line.isParagraphStart, isFalse);
        expect(
          line.glyphs.first.glyph.logicalIndex,
          prefix.length + suffix.indexOf('Line${index + 20}'),
        );
      }
      doc.sections.single.balanceColumns = false;
      final sequential = engine.layout(doc).pages;
      expect(
        pages.take(2).map(_linePositions),
        sequential.take(2).map(_linePositions),
      );
    },
  );

  test('balances after a leading inline page break opens the last page', () {
    final paragraph = _p('Body1')
      ..properties.columnBreakBefore = true
      ..inlines.insert(0, WmlBreak(WmlBreakType.page));
    final doc = WmlDocument(
      sections: [
        _section(
          [
            _p('Before'),
            paragraph,
            for (var index = 2; index <= 8; index++) _p('Body$index'),
          ],
          continuous: false,
          balance: true,
        ),
      ],
    );
    final pages = WordLayoutEngine(font: null).layout(doc).pages;
    expect(pages, hasLength(2));
    expect(pages.first.lines.single.text, 'Before');
    expect(pages.last.lines.map((line) => (line.text, line.x)), [
      for (var index = 1; index <= 8; index++)
        ('Body$index', index <= 4 ? 30.0 : 250.0),
    ]);
  });

  for (final moveMark in [false, true]) {
    test(
      'balances after a trailing inline page break with moved mark=$moveMark',
      () {
        final paragraph = _p('Before')
          ..inlines.add(WmlBreak(WmlBreakType.page));
        final doc = WmlDocument(
          sections: [
            _section(
              [
                paragraph,
                for (var index = 1; index <= (moveMark ? 7 : 8); index++)
                  _p('Body$index'),
              ],
              continuous: false,
              balance: true,
            ),
          ],
        )..sourceSplitPageBreakAndParagraphMark = moveMark;
        final pages = WordLayoutEngine(font: null).layout(doc).pages;
        expect(pages, hasLength(2));
        expect(pages.first.lines.single.text, 'Before');
        final lines = pages.last.lines;
        expect(lines.map((line) => (line.text, line.x)), [
          if (moveMark) ('', 30.0),
          for (var index = 1; index <= (moveMark ? 7 : 8); index++)
            ('Body$index', index <= (moveMark ? 3 : 4) ? 30.0 : 250.0),
        ]);
        if (moveMark) {
          expect(lines.first.sourceParagraph, same(paragraph));
          expect(lines.first.emptyCaretOffset, 'Before'.length);
          expect(lines.first.isParagraphStart, isFalse);
        }
      },
    );
  }

  test(
    'balances a leading inline column break before and after ODT reopen',
    () async {
      final paragraph = _p('Body1')
        ..inlines.insert(0, WmlBreak(WmlBreakType.column));
      final doc = WmlDocument(
        sections: [
          _section(
              [
                _p('Intro1'),
                _p('Intro2'),
                paragraph,
                for (var index = 2; index <= 8; index++) _p('Body$index'),
              ],
              continuous: false,
              balance: true,
            )
            ..pageSize = const WmlPageSize(width: 490, height: 228)
            ..columnCount = 3,
          _section([_p('After')])
            ..pageSize = const WmlPageSize(width: 490, height: 228),
        ],
      );
      final reopened = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(doc),
      );
      expect(
        reopened.paragraphs.elementAt(2).properties.columnBreakBefore,
        isTrue,
      );
      for (final source in [doc, reopened]) {
        final page = WordLayoutEngine(font: null).layout(source).pages.single;
        expect(page.lines.map((line) => (line.text, line.x)), [
          ('Intro1', 30.0),
          ('Intro2', 30.0),
          for (var index = 1; index <= 8; index++)
            ('Body$index', index <= 4 ? 180.0 : 330.0),
          ('After', 30.0),
        ]);
        expect(page.lines.last.y, 96);
      }
      _writeFixture('leading-inline-column', doc);
    },
  );

  for (final prefix in ['Intro', 'Intro 🍀']) {
    test(
      'a middle inline column break preserves source offsets after $prefix',
      () async {
        final source = _p(prefix)
          ..properties.keepTogether = true
          ..properties.indent = const WmlIndent(firstLine: 10)
          ..inlines.addAll([
            WmlBreak(WmlBreakType.column),
            WmlRun(text: 'Body1')..properties.color = '225588',
          ]);
        final doc = WmlDocument(
          sections: [
            _section(
                [
                  source,
                  for (var index = 2; index <= 8; index++) _p('Body$index'),
                ],
                continuous: false,
                balance: true,
              )
              ..pageSize = const WmlPageSize(width: 490, height: 228)
              ..columnCount = 3,
            _section([_p('After')])
              ..pageSize = const WmlPageSize(width: 490, height: 228),
          ],
        );
        final engine = WordLayoutEngine(font: null);
        final original = engine.layout(doc).pages.single;
        final reopened = await OdtDocumentReader.readBytes(
          OdtDocumentWriter.writeBytes(doc),
        );
        expect(
          _linePositions(engine.layout(reopened).pages.single),
          _linePositions(original),
        );
        expect(original.lines.map((line) => (line.text, line.x)), [
          (prefix, 40.0),
          for (var index = 1; index <= 8; index++)
            ('Body$index', index <= 4 ? 180.0 : 330.0),
          ('After', 30.0),
        ]);
        final continuation = original.lines[1];
        expect(continuation.isParagraphStart, isFalse);
        expect(continuation.sourceParagraph, same(source));
        expect(continuation.glyphs.first.glyph.logicalIndex, prefix.length);
        expect(
          continuation.glyphs.map((glyph) => glyph.color),
          everyElement('225588'),
        );
        if (prefix == 'Intro') _writeFixture('middle-inline-column', doc);
      },
    );
  }

  test(
    'repeated and trailing column breaks preserve empty fragments and caret offsets',
    () async {
      final source = _p('Left')
        ..inlines.addAll([
          WmlBreak(WmlBreakType.column),
          WmlBreak(WmlBreakType.column),
          WmlRun(text: 'Right'),
          WmlBreak(WmlBreakType.column),
        ]);
      final doc = WmlDocument(
        sections: [
          _section(
            [source, for (var index = 1; index <= 7; index++) _p('Body$index')],
            continuous: false,
            balance: true,
          ),
        ],
      );
      final engine = WordLayoutEngine(font: null);
      final reopened = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(doc),
      );
      final pages = engine.layout(doc).pages;
      expect(pages, hasLength(2));
      expect(pages.first.lines.map((line) => (line.text, line.x)), [
        ('Left', 30.0),
        ('', 250.0),
      ]);
      expect(pages.first.lines.last.emptyCaretOffset, 'Left'.length);
      expect(pages.last.lines.map((line) => (line.text, line.x)), [
        ('Right', 30.0),
        ('', 250.0),
        for (var index = 1; index <= 7; index++) ('Body$index', 250.0),
      ]);
      expect(pages.last.lines[1].emptyCaretOffset, 'LeftRight'.length);
      expect(pages.last.lines[1].sourceParagraph, same(source));
      expect(
        engine.layout(reopened).pages.map(_linePositions),
        pages.map(_linePositions),
      );
      _writeFixture('repeated-inline-column', doc);
    },
  );

  test(
    'a trailing column break can open a balanced page with an editable mark',
    () {
      final source = _p('Before')..inlines.add(WmlBreak(WmlBreakType.column));
      final doc = WmlDocument(
        sections: [
          _section(
            [
              for (var index = 0; index < 11; index++) _p('Intro$index'),
              source,
              for (var index = 1; index <= 7; index++) _p('Body$index'),
            ],
            continuous: false,
            balance: true,
          ),
        ],
      );
      final pages = WordLayoutEngine(font: null).layout(doc).pages;
      expect(pages, hasLength(2));
      expect(pages.last.lines.map((line) => (line.text, line.x)), [
        ('', 30.0),
        for (var index = 1; index <= 7; index++)
          ('Body$index', index <= 3 ? 30.0 : 250.0),
      ]);
      expect(pages.last.lines.first.emptyCaretOffset, 'Before'.length);
      expect(pages.last.lines.first.sourceParagraph, same(source));
    },
  );

  test(
    'inline page and column breaks follow source order after a page continuation',
    () {
      final source = _p('Intro')
        ..inlines.addAll([
          WmlBreak(WmlBreakType.page),
          WmlRun(text: 'Before'),
          WmlBreak(WmlBreakType.column),
          WmlRun(text: 'After'),
        ]);
      final doc = WmlDocument(
        sections: [
          _section(
              [
                source,
                for (var index = 1; index <= 7; index++) _p('Body$index'),
              ],
              continuous: false,
              balance: true,
            )
            ..pageSize = const WmlPageSize(width: 490, height: 228)
            ..columnCount = 3,
        ],
      );
      final pages = WordLayoutEngine(font: null).layout(doc).pages;
      expect(pages, hasLength(2));
      expect(pages.first.lines.single.text, 'Intro');
      expect(pages.last.lines.map((line) => (line.text, line.x)), [
        ('Before', 30.0),
        ('After', 180.0),
        for (var index = 1; index <= 7; index++)
          ('Body$index', index <= 3 ? 180.0 : 330.0),
      ]);
      final fragments = pages.last.lines.take(2);
      expect(
        fragments.map((line) => line.sourceParagraph),
        everyElement(same(source)),
      );
      expect(fragments.map((line) => line.glyphs.first.glyph.logicalIndex), [
        5,
        11,
      ]);
    },
  );

  for (final mode in ['leading', 'middle', 'trailing', 'moved-mark']) {
    test('hard inline page break survives ODT reopen in mode $mode', () async {
      final before = _p('Intro');
      final after = _p('Body1');
      final pageBreak = WmlBreak(WmlBreakType.page);
      switch (mode) {
        case 'leading':
          after.inlines.insert(0, pageBreak);
        case 'middle':
          before.inlines.addAll([pageBreak, ...after.inlines]);
        default:
          before.inlines.add(pageBreak);
      }
      final doc = WmlDocument(
        sections: [
          _section(
            [
              before,
              if (mode != 'middle') after,
              for (
                var index = 2;
                index <= (mode == 'moved-mark' ? 7 : 8);
                index++
              )
                _p('Body$index'),
            ],
            continuous: false,
            balance: true,
          ),
        ],
      )..sourceSplitPageBreakAndParagraphMark = mode == 'moved-mark';
      final bytes = OdtDocumentWriter.writeBytes(doc);
      final reopened = await OdtDocumentReader.readBytes(bytes);
      final engine = WordLayoutEngine(font: null);
      final expected = engine.layout(doc).pages;
      expect(expected, hasLength(2));
      expect(
        engine.layout(reopened).pages.map(_linePositions),
        expected.map(_linePositions),
      );
      final resaved = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(reopened),
      );
      expect(
        engine.layout(resaved).pages.map(_linePositions),
        expected.map(_linePositions),
      );
      if (mode == 'trailing') {
        expect(
          reopened.paragraphs.first.inlines.whereType<WmlBreak>().single.type,
          WmlBreakType.page,
        );
      } else {
        expect(
          reopened.paragraphs.elementAt(1).properties.pageBreakBefore,
          isTrue,
        );
      }
      _writeFixture('inline-page-$mode', doc);
    });
  }

  test(
    'a leading break on the first paragraph keeps the blank page and first-line geometry',
    () async {
      final paragraph = _p('Intro')
        ..properties.spacingBefore = 6
        ..properties.indent = const WmlIndent(firstLine: 10)
        ..inlines.insert(0, WmlBreak(WmlBreakType.page));
      final doc = WmlDocument(
        sections: [
          _section([paragraph], continuous: false),
        ],
      );
      final engine = WordLayoutEngine(font: null);
      final original = engine.layout(doc).pages;
      expect(original, hasLength(2));
      expect(original.first.lines, isEmpty);
      final reopened = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(doc),
      );
      final pages = engine.layout(reopened).pages;
      expect(pages, hasLength(2));
      expect(
        pages.last.lines.map((line) => (line.text, line.x, line.y)),
        original.last.lines.map((line) => (line.text, line.x, line.y)),
      );
    },
  );

  test(
    'a standalone page break reopens without adding a painted line',
    () async {
      final standalone = _p('')
        ..inlines.addAll([
          WmlBreak(WmlBreakType.page),
          WmlBreak(WmlBreakType.page),
        ]);
      final doc = WmlDocument(
        sections: [
          _section([_p('Intro'), standalone, _p('After')], continuous: false),
        ],
      );
      final reopened = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeBytes(doc),
      );
      final pages = WordLayoutEngine(font: null).layout(reopened).pages;
      expect(
        pages.map((page) => page.lines.map((line) => line.text).toList()),
        [
          ['Intro'],
          ['After'],
        ],
      );
      expect(
        reopened.paragraphs
            .elementAt(1)
            .inlines
            .whereType<WmlBreak>()
            .single
            .type,
        WmlBreakType.page,
      );
    },
  );

  test(
    'balances body text while keeping two footnotes on their reference page',
    () async {
      final body = List.generate(8, (index) => _p('Body${index + 1}'));
      final original = WmlDocument(
        sections: [_section(body, balance: true, continuous: false)],
      );
      WordNotes.insert(original, body[0], endnote: false, text: 'AlphaNote');
      WordNotes.insert(original, body[5], endnote: false, text: 'BetaNote');
      final doc = await OdtDocumentReader.readBytes(
        OdtDocumentWriter.writeEditableZoteroBytes(original),
      );
      final engine = WordLayoutEngine(font: null);
      final balanced = engine.layout(doc).pages.single;
      expect(balanced.lines.map((line) => (line.paragraphIndex, line.x)), [
        for (var index = 0; index < 8; index++)
          (index, index < 4 ? 30.0 : 250.0),
      ]);
      expect(balanced.notes.map((line) => line.text), [
        contains('AlphaNote'),
        contains('BetaNote'),
      ]);
      doc.sections.single.balanceColumns = false;
      final sequential = engine.layout(doc).pages.single;
      expect(
        balanced.notes.map((line) => (line.text, line.x, line.y)),
        sequential.notes.map((line) => (line.text, line.x, line.y)),
      );
      final separator = balanced.frames.singleWhere(
        (frame) => frame.kind == LaidOutBoxKind.footnote,
      );
      expect(
        balanced.lines.every((line) => line.y + line.height < separator.y),
        isTrue,
      );
      doc.sections.single.balanceColumns = true;
      _writeFixture('body-footnotes', doc, editableNotes: true);
    },
  );

  test(
    'rebalancing can keep a long footnote continuation on its original page',
    () {
      final body = List.generate(4, (index) => _p('Body${index + 1}'));
      final doc = WmlDocument(
        sections: [_section(body, balance: true, continuous: false)],
      );
      WordNotes.insert(
        doc,
        body.last,
        endnote: false,
        text: List.generate(18, (index) => 'Note${index + 1}').join('\n'),
      );
      final engine = WordLayoutEngine(font: null);
      final pages = engine.layout(doc).pages;
      expect(pages.length, greaterThan(1));
      expect(pages.first.lines.map((line) => line.x), [30, 30, 250, 250]);
      expect(pages.last.notes, isNotEmpty);
      doc.sections.single.balanceColumns = false;
      final sequential = engine.layout(doc).pages;
      expect(pages, hasLength(sequential.length));
      for (final (index, page) in pages.indexed) {
        expect(
          page.notes.map((line) => (line.text, line.x, line.y)),
          sequential[index].notes.map((line) => (line.text, line.x, line.y)),
        );
      }
      expect(_linePositions(pages.last), _linePositions(sequential.last));
    },
  );

  for (final keepTogether in [false, true]) {
    test(
      'a table footnote stays reserved when keep together is $keepTogether',
      () {
        final table = _keptTable(rows: 1)
          ..properties.keepTogether = keepTogether;
        final cell =
            table.rows.single.cells.single.blocks.single as WmlParagraph;
        final doc = WmlDocument(
          sections: [
            _section(
              [table, for (var index = 1; index < 8; index++) _p('Body$index')],
              continuous: false,
              balance: true,
            ),
          ],
        );
        WordNotes.insert(doc, cell, endnote: false, text: 'TableNote');
        final engine = WordLayoutEngine(font: null);
        final balanced = engine.layout(doc).pages.single;
        expect(balanced.lines.map((line) => (line.paragraphIndex, line.x)), [
          for (var index = 0; index < 8; index++)
            (index, index < 4 ? 30.0 : 250.0),
        ]);
        expect(balanced.lines.first.sourceParagraph, same(cell));
        expect(balanced.notes.single.text, contains('TableNote'));
        doc.sections.single.balanceColumns = false;
        final sequential = engine.layout(doc).pages.single;
        expect(balanced.notes.single.y, sequential.notes.single.y);
      },
    );
  }

  test(
    'a footnote in an earlier section does not disable column balancing',
    () {
      final intro = _p('Intro');
      final doc = WmlDocument(
        sections: [
          _section([intro], continuous: false),
          _section(
            List.generate(8, (index) => _p('Body${index + 1}')),
            continuous: false,
            balance: true,
          ),
        ],
      );
      WordNotes.insert(doc, intro, endnote: false, text: 'EarlierNote');
      final pages = WordLayoutEngine(font: null).layout(doc).pages;
      expect(pages, hasLength(2));
      expect(pages.first.notes.single.text, contains('EarlierNote'));
      expect(pages.last.notes, isEmpty);
      expect(pages.last.lines.map((line) => line.x), [
        30,
        30,
        30,
        30,
        250,
        250,
        250,
        250,
      ]);
    },
  );

  test('an authored column break takes precedence over keep with next', () {
    final heading = _p('First')..properties.keepWithNext = true;
    final manual = _p('Manual')..properties.columnBreakBefore = true;
    final doc = WmlDocument(
      sections: [
        _section(
            [heading, manual, _p('Second'), _p('Third'), _p('Fourth')],
            continuous: false,
            balance: true,
          )
          ..pageSize = const WmlPageSize(width: 490, height: 228)
          ..columnCount = 3,
      ],
    );
    final lines = WordLayoutEngine(font: null).layout(doc).pages.single.lines;
    expect(lines.map((line) => (line.text, line.x)), [
      ('First', 30.0),
      ('Manual', 180.0),
      ('Second', 180.0),
      ('Third', 330.0),
      ('Fourth', 330.0),
    ]);
  });
}
