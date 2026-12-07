import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('inline conversion follows paragraph alignment and survives undo', () {
    final prior = WmlParagraph(inlines: [WmlRun(text: 'Before')]);
    final picture = WmlVisual(
      visual: OfficeVisual(
        kind: OfficeVisualKind.picture,
        width: 40,
        height: 24,
        picture: PictureAdjust(wrap: PictureWrap.square),
      ),
    );
    final section = WmlSection(blocks: [prior, picture]);
    final controller = WordEditorController(
      document: WmlDocument(sections: [section]),
    );
    addTearDown(controller.dispose);

    controller.selectVisual(picture);
    controller.setSelectedPictureWrap(PictureWrap.inline);
    final paragraph = section.blocks.last as WmlParagraph;
    expect(paragraph.inlines.single, isA<WmlRun>());
    expect((paragraph.inlines.single as WmlRun).inlineVisual, same(picture));
    expect(controller.caret.paragraphIndex, 1);
    controller.applyParagraphFormat(
      (props) => props.justification = WmlJustification.right,
    );
    final box = controller.documentLaidOut.pages.first.frames.singleWhere(
      (box) => identical(box.visual, picture.visual),
    );
    expect(
      box.x + box.width,
      closeTo(section.pageSize.width - section.margins.right, 1),
    );
    expect(prior.properties.justification, isNot(WmlJustification.right));

    controller.setSelectedPictureWrap(PictureWrap.behind);
    expect(paragraph.inlines, isEmpty);
    expect(section.blocks.last, same(picture));
    controller.undo();
    expect((paragraph.inlines.single as WmlRun).inlineVisual, same(picture));
    expect(picture.visual.picture.wrap, PictureWrap.inline);
    controller.undo();
    controller.undo();
    expect(section.blocks.last, same(picture));
    expect(picture.visual.picture.wrap, PictureWrap.square);
    controller.redo();
    expect(section.blocks.last, same(paragraph));
  });

  test('changing a picture wrap keeps it with the surrounding text', () {
    final picture = WmlVisual(
      visual: OfficeVisual(
        kind: OfficeVisualKind.picture,
        width: 40,
        height: 24,
      ),
    );
    final anchor = WmlRun(text: '\uFFFC', inlineVisual: picture);
    final paragraph = WmlParagraph(
      inlines: [
        WmlRun(text: 'Before '),
        anchor,
        WmlRun(text: 'after'),
      ],
    );
    final section = WmlSection(blocks: [paragraph]);
    final controller = WordEditorController(
      document: WmlDocument(sections: [section]),
    );
    addTearDown(controller.dispose);

    controller.selectVisual(picture);
    controller.setSelectedPictureWrap(PictureWrap.square);
    expect(section.blocks.single, same(paragraph));
    expect(anchor.paragraphAnchoredPicture, same(picture));
    expect(paragraph.text, 'Before after');
    controller.setSelectedPictureWrap(PictureWrap.topAndBottom);
    expect(anchor.paragraphAnchoredPicture, same(picture));
    expect(
      controller.documentLaidOut.pages.single.frames.single.visual,
      same(picture.visual),
    );
    controller.setSelectedPictureWrap(PictureWrap.inline);
    expect(anchor.text, '\uFFFC');
    expect(paragraph.text, 'Before \uFFFCafter');
    controller.undo();
    expect(picture.visual.picture.wrap, PictureWrap.topAndBottom);
    expect(anchor.paragraphAnchoredPicture, same(picture));
    controller.deleteSelectedVisual();
    expect(paragraph.inlines, isNot(contains(anchor)));
    controller.undo();
    expect(paragraph.inlines, contains(anchor));
  });

  test('a margin-relative anchor keeps its position when moved in front', () {
    final picture = WmlVisual(
      visual: OfficeVisual(
        kind: OfficeVisualKind.picture,
        width: 40,
        height: 24,
        offsetX: 12,
        picture: PictureAdjust(
          wrap: PictureWrap.square,
          horizontalReference: PictureHorizontalReference.margin,
        ),
      ),
    );
    final anchor = WmlRun(text: '', inlineVisual: picture);
    final paragraph = WmlParagraph(
      inlines: [
        anchor,
        WmlRun(text: 'Owner'),
      ],
    );
    final controller = WordEditorController(
      document: WmlDocument(
        sections: [
          WmlSection(blocks: [paragraph]),
        ],
      ),
    );
    addTearDown(controller.dispose);

    double x() => controller.documentLaidOut.pages.single.frames
        .singleWhere((box) => identical(box.visual, picture.visual))
        .x;
    final originalX = x();
    controller.selectVisual(picture);
    controller.setSelectedPictureWrap(PictureWrap.inFront);
    expect(x(), originalX);
    expect(picture.visual.picture.horizontalReference, isNull);
    expect(anchor.paragraphAnchoredPicture, same(picture));

    controller.undo();
    expect(
      picture.visual.picture.horizontalReference,
      PictureHorizontalReference.margin,
    );
    expect(picture.visual.offsetX, 12);
    expect(x(), originalX);
  });

  test('moving aligned pictures keeps alignment until a horizontal move', () {
    final picture = WmlVisual(
      visual: OfficeVisual(
        kind: OfficeVisualKind.picture,
        width: 40,
        height: 24,
        picture: PictureAdjust(
          wrap: PictureWrap.square,
          horizontalReference: PictureHorizontalReference.margin,
          horizontalAlignment: PictureHorizontalAlignment.right,
        ),
      ),
    );
    final controller = WordEditorController(
      document: WmlDocument(
        sections: [
          WmlSection(
            pageSize: const WmlPageSize(width: 480, height: 228),
            margins: const WmlPageMargins(
              left: 30,
              right: 42,
              top: 24,
              bottom: 24,
            ),
            blocks: [
              WmlParagraph(
                inlines: [
                  WmlRun(text: '', inlineVisual: picture),
                  WmlRun(text: 'Owner'),
                ],
              ),
            ],
          ),
        ],
      ),
    );
    addTearDown(controller.dispose);

    double x() => controller.documentLaidOut.pages.single.frames.single.x;
    final adjustment = picture.visual.picture;
    controller.selectVisual(picture);
    expect(x(), 398);
    controller.setSelectedPictureWrap(PictureWrap.inFront);
    expect(x(), 398);
    expect(adjustment.horizontalAlignment, PictureHorizontalAlignment.right);
    expect(adjustment.horizontalReference, PictureHorizontalReference.margin);

    controller.nudgeSelectedVisual(dy: 10);
    expect(x(), 398);
    expect(adjustment.horizontalAlignment, PictureHorizontalAlignment.right);
    controller.nudgeSelectedVisual(dx: -15);
    expect(x(), 383);
    expect(adjustment.horizontalAlignment, isNull);
    expect(picture.visual.offsetX, 353);

    controller.undo();
    expect(x(), 398);
    expect(adjustment.horizontalAlignment, PictureHorizontalAlignment.right);
    controller.redo();
    expect(x(), 383);
    expect(adjustment.horizontalAlignment, isNull);
  });

  for (final reference in [null, PictureVerticalReference.margin]) {
    test(
      'a ${reference?.name ?? 'page'} vertical offset survives wrap changes',
      () {
        final visual = OfficeVisual(
          kind: OfficeVisualKind.picture,
          width: 40,
          height: 24,
          offsetX: 100,
          offsetY: 72,
          picture: PictureAdjust(
            wrap: PictureWrap.inFront,
            verticalReference: reference,
          ),
        );
        final picture = WmlVisual(visual: visual);
        final paragraph = WmlParagraph(
          inlines: [
            WmlRun(text: 'Owner'),
            WmlRun(text: '', inlineVisual: picture),
          ],
        );
        final controller = WordEditorController(
          document: WmlDocument(
            sections: [
              WmlSection(
                margins: const WmlPageMargins(
                  left: 30,
                  right: 36,
                  top: 24,
                  bottom: 30,
                ),
                blocks: [
                  WmlParagraph(inlines: [WmlRun(text: 'Before')]),
                  paragraph,
                ],
              ),
            ],
          ),
        );
        addTearDown(controller.dispose);

        double x() => controller.documentLaidOut.pages.single.frames.single.x;
        double y() => controller.documentLaidOut.pages.single.frames.single.y;
        final expectedY = reference == null ? 72 : 96;
        controller.selectVisual(picture);
        expect(y(), expectedY);
        controller.setSelectedPictureWrap(PictureWrap.square);
        expect(x(), 100);
        expect(y(), expectedY);
        expect(
          visual.picture.verticalReference,
          reference ?? PictureVerticalReference.page,
        );
        controller.setSelectedPictureWrap(PictureWrap.behind);
        expect(x(), 100);
        expect(y(), expectedY);
        controller.undo();
        expect(y(), expectedY);
        controller.undo();
        expect(y(), expectedY);
        expect(visual.picture.verticalReference, reference);

        controller.nudgeSelectedVisual(dy: -5);
        expect(y(), expectedY - 5);
        controller.undo();
        expect(y(), expectedY);
      },
    );
  }

  test('vertical and horizontal alignment detach independently when moved', () {
    final visual = OfficeVisual(
      kind: OfficeVisualKind.picture,
      width: 40,
      height: 32,
      picture: PictureAdjust(
        wrap: PictureWrap.square,
        horizontalReference: PictureHorizontalReference.margin,
        horizontalAlignment: PictureHorizontalAlignment.right,
        verticalReference: PictureVerticalReference.margin,
        verticalAlignment: PictureVerticalAlignment.bottom,
      ),
    );
    final picture = WmlVisual(visual: visual);
    final controller = WordEditorController(
      document: WmlDocument(
        sections: [
          WmlSection(
            pageSize: const WmlPageSize(width: 480, height: 228),
            margins: const WmlPageMargins(
              left: 30,
              right: 42,
              top: 24,
              bottom: 38,
            ),
            blocks: [
              WmlParagraph(
                inlines: [
                  WmlRun(text: 'Owner'),
                  WmlRun(text: '', inlineVisual: picture),
                ],
              ),
            ],
          ),
        ],
      ),
    );
    addTearDown(controller.dispose);

    (double, double) position() {
      final box = controller.documentLaidOut.pages.single.frames.single;
      return (box.x, box.y);
    }

    controller.selectVisual(picture);
    controller.setSelectedPictureWrap(PictureWrap.inFront);
    expect(position(), (398, 158));

    controller.nudgeSelectedVisual(dx: -10);
    expect(position(), (388, 158));
    expect(visual.picture.horizontalAlignment, isNull);
    expect(visual.picture.verticalAlignment, PictureVerticalAlignment.bottom);
    controller.undo();

    controller.nudgeSelectedVisual(dy: -12);
    expect(position(), (398, 146));
    expect(visual.offsetY, 122);
    expect(
      visual.picture.horizontalAlignment,
      PictureHorizontalAlignment.right,
    );
    expect(visual.picture.verticalAlignment, isNull);
    controller.undo();
    expect(position(), (398, 158));
    expect(visual.picture.verticalAlignment, PictureVerticalAlignment.bottom);
    controller.redo();
    expect(position(), (398, 146));
    controller.undo();

    controller.nudgeSelectedVisual(dx: -10, dy: -12);
    expect(position(), (388, 146));
    expect(visual.picture.horizontalAlignment, isNull);
    expect(visual.picture.verticalAlignment, isNull);
    controller.undo();
    expect(position(), (398, 158));
  });

  test('moving and rewrapping a line-relative picture can be undone', () {
    final visual = OfficeVisual(
      kind: OfficeVisualKind.picture,
      width: 40,
      height: 24,
      offsetX: 180,
      picture: PictureAdjust(
        wrap: PictureWrap.inFront,
        verticalReference: PictureVerticalReference.line,
        verticalAlignment: PictureVerticalAlignment.center,
      ),
    );
    final picture = WmlVisual(visual: visual);
    final paragraph = WmlParagraph(
      properties: WmlParagraphProps(
        lineSpacing: 18,
        lineSpacingRule: WmlLineSpacingRule.exact,
      ),
      inlines: [
        WmlRun(text: 'Before'),
        WmlBreak(WmlBreakType.page),
        WmlRun(text: 'After'),
        WmlRun(text: '', inlineVisual: picture),
      ],
    );
    final controller = WordEditorController(
      document: WmlDocument(
        sections: [
          WmlSection(blocks: [paragraph]),
        ],
      ),
    );
    addTearDown(controller.dispose);

    double y() =>
        controller.documentLaidOut.pages.expand((page) => page.frames).single.y;
    final start = y();
    controller.selectVisual(picture);
    expect(controller.caret.logicalIndex, 'BeforeAfter'.length);
    controller.nudgeSelectedVisual(dy: 5);
    expect(y(), start + 5);
    expect(visual.offsetY, -7);
    expect(visual.picture.verticalAlignment, isNull);
    expect(visual.picture.verticalReference, PictureVerticalReference.line);
    controller.undo();
    expect(y(), start);
    expect(visual.picture.verticalAlignment, PictureVerticalAlignment.center);

    controller.setSelectedPictureWrap(PictureWrap.behind);
    expect(y(), start);
    expect(visual.picture.verticalReference, PictureVerticalReference.line);
    controller.setSelectedPictureWrap(PictureWrap.square);
    expect(y(), start);
    expect(visual.picture.verticalReference, PictureVerticalReference.page);
    expect(visual.picture.verticalAlignment, isNull);
    controller.undo();
    expect(y(), start);
    expect(visual.picture.verticalReference, PictureVerticalReference.line);
    expect(visual.picture.verticalAlignment, PictureVerticalAlignment.center);
  });

  test('moving an inside-aligned image starts from the even-page edge', () {
    final visual = OfficeVisual(
      kind: OfficeVisualKind.picture,
      width: 40,
      height: 24,
      offsetY: 72,
      picture: PictureAdjust(
        wrap: PictureWrap.inFront,
        horizontalReference: PictureHorizontalReference.margin,
        horizontalAlignment: PictureHorizontalAlignment.inside,
      ),
    );
    final picture = WmlVisual(visual: visual);
    final owner = WmlParagraph(
      properties: WmlParagraphProps(pageBreakBefore: true),
      inlines: [
        WmlRun(text: 'Owner'),
        WmlRun(text: '', inlineVisual: picture),
      ],
    );
    final controller = WordEditorController(
      document: WmlDocument(
        sections: [
          WmlSection(
            pageSize: const WmlPageSize(width: 480, height: 228),
            margins: const WmlPageMargins(
              left: 30,
              right: 42,
              top: 24,
              bottom: 38,
            ),
            blocks: [
              WmlParagraph(inlines: [WmlRun(text: 'Before')]),
              owner,
            ],
          ),
        ],
      ),
    );
    addTearDown(controller.dispose);

    double x() => controller.documentLaidOut.pages[1].frames.single.x;
    controller.selectVisual(picture);
    expect(x(), 398);
    controller.nudgeSelectedVisual(dy: 5);
    expect(x(), 398);
    expect(
      visual.picture.horizontalAlignment,
      PictureHorizontalAlignment.inside,
    );
    controller.nudgeSelectedVisual(dx: -15);
    expect(x(), 383);
    expect(visual.offsetX, 353);
    expect(visual.picture.horizontalAlignment, isNull);

    controller.undo();
    expect(x(), 398);
    expect(
      visual.picture.horizontalAlignment,
      PictureHorizontalAlignment.inside,
    );
    controller.redo();
    expect(x(), 383);
  });

  test('native wrapping changes keep the line and character references', () {
    final visual = OfficeVisual(
      kind: OfficeVisualKind.picture,
      width: 40,
      height: 24,
      offsetX: 8,
      offsetY: 36,
      picture: PictureAdjust(
        wrap: PictureWrap.square,
        horizontalReference: PictureHorizontalReference.character,
        verticalReference: PictureVerticalReference.line,
      ),
    );
    final picture = WmlVisual(visual: visual);
    final owner = WmlParagraph(
      inlines: [
        WmlRun(text: 'Before '),
        WmlRun(text: '', inlineVisual: picture),
        WmlRun(text: 'Anchor\nFollowing'),
      ],
    );
    final controller = WordEditorController(
      document: WmlDocument(
        sections: [
          WmlSection(blocks: [owner]),
        ],
      ),
    );
    addTearDown(controller.dispose);

    (double, double) position() {
      final picture = controller.documentLaidOut.pages.single.frames.single;
      return (picture.x, picture.y);
    }

    controller.selectVisual(picture);
    final start = position();
    controller.setSelectedPictureWrap(PictureWrap.topAndBottom);
    expect(position(), start);
    expect(
      visual.picture.horizontalReference,
      PictureHorizontalReference.character,
    );
    expect(visual.picture.verticalReference, PictureVerticalReference.line);
    controller.setSelectedPictureWrap(PictureWrap.behind);
    expect(position(), start);
    expect(
      visual.picture.horizontalReference,
      PictureHorizontalReference.character,
    );
    expect(visual.picture.verticalReference, PictureVerticalReference.line);
    controller.undo();
    expect(visual.picture.wrap, PictureWrap.topAndBottom);
    controller.undo();
    expect(visual.picture.wrap, PictureWrap.square);
    expect(position(), start);
  });

  test('floating an inline picture preserves its page and undo history', () {
    final visual = OfficeVisual(
      kind: OfficeVisualKind.picture,
      width: 40,
      height: 24,
      imageBytes: PngBytes.rgba(
        width: 2,
        height: 2,
        plot: (x, y, rgba) => rgba[3] = 255,
      ),
    );
    final picture = WmlVisual(visual: visual);
    final owner = WmlParagraph(
      inlines: [
        WmlRun(text: 'Before'),
        WmlBreak(WmlBreakType.page),
        WmlRun(text: '\uFFFC', inlineVisual: picture),
        WmlRun(text: 'After'),
      ],
    );
    final controller = WordEditorController(
      document: WmlDocument(
        sections: [
          WmlSection(blocks: [owner]),
        ],
      ),
    );
    addTearDown(controller.dispose);

    List<LaidOutPage> getPages() => controller.documentLaidOut.pages;
    expect(getPages().first.frames, isEmpty);
    final inline = getPages().last.frames.single;
    controller.selectVisual(picture);
    controller.setSelectedPictureWrap(PictureWrap.inFront);
    expect(visual.picture.anchorToCharacter, isTrue);
    expect(getPages().first.frames, isEmpty);
    final floating = getPages().last.frames.single;
    expect((floating.x, floating.y), (inline.x, inline.y));
    final saved = WordDeserializer().readBytes(controller.saveBytes());
    final reopened = WordLayoutEngine(font: null).layout(saved).pages;
    expect(reopened.first.frames, isEmpty);
    expect(
      reopened.last.frames.single.visual!.picture.anchorToCharacter,
      isTrue,
    );
    controller.undo();
    expect(visual.picture.anchorToCharacter, isFalse);
    expect(owner.text, 'Before\uFFFCAfter');
    controller.redo();
    expect(visual.picture.anchorToCharacter, isTrue);
    expect(getPages().last.frames.single.x, floating.x);
  });

  for (final (alignment, mirroredOffset) in [
    (null, false),
    (PictureHorizontalAlignment.center, false),
    (PictureHorizontalAlignment.outside, false),
    (null, true),
  ]) {
    final label = mirroredOffset ? 'mirrored offset' : '$alignment';
    test('rewrapping a character picture preserves position ($label)', () {
      final visual = OfficeVisual(
        kind: OfficeVisualKind.picture,
        width: 40,
        height: 24,
        offsetX: -42,
        offsetY: 28,
        picture: PictureAdjust(
          wrap: PictureWrap.inFront,
          horizontalReference: PictureHorizontalReference.character,
          horizontalAlignment: alignment,
          horizontalOffsetFromInside: mirroredOffset,
          verticalReference: PictureVerticalReference.line,
        ),
      );
      final picture = WmlVisual(visual: visual);
      final paragraph = WmlParagraph(
        properties: WmlParagraphProps(pageBreakBefore: mirroredOffset),
        inlines: [
          WmlRun(text: 'Before the anchor '),
          WmlRun(text: '', inlineVisual: picture),
          WmlRun(text: 'After'),
        ],
      );
      final controller = WordEditorController(
        document: WmlDocument(
          sections: [
            WmlSection(
              blocks: [
                if (mirroredOffset)
                  WmlParagraph(inlines: [WmlRun(text: 'First page')]),
                paragraph,
              ],
            ),
          ],
        ),
      );
      addTearDown(controller.dispose);

      (double, double) position() {
        final box = controller.documentLaidOut.pages.last.frames.single;
        return (box.x, box.y);
      }

      controller.selectVisual(picture);
      final start = position();
      final anchorX = controller
          .documentLaidOut
          .pages
          .last
          .frames
          .single
          .pictureHorizontalOffsetOrigin!;
      controller.nudgeSelectedVisual(dx: -8);
      expect(position(), (start.$1 - 8, start.$2));
      expect(visual.offsetX, closeTo(start.$1 - 8 - anchorX, 0.001));
      expect(visual.picture.horizontalAlignment, isNull);
      expect(visual.picture.horizontalOffsetFromInside, isFalse);
      expect(
        visual.picture.horizontalReference,
        PictureHorizontalReference.character,
      );
      controller.undo();
      expect(position(), start);
      expect(visual.picture.horizontalAlignment, alignment);
      expect(visual.picture.horizontalOffsetFromInside, mirroredOffset);

      controller.setSelectedPictureWrap(PictureWrap.behind);
      expect(position(), start);
      controller.setSelectedPictureWrap(PictureWrap.square);
      expect(position(), start);
      expect(visual.picture.horizontalAlignment, isNull);
      expect(visual.picture.horizontalOffsetFromInside, isFalse);
      expect(
        visual.picture.horizontalReference,
        PictureHorizontalReference.page,
      );
      expect(visual.picture.verticalReference, PictureVerticalReference.page);
      controller.undo();
      expect(position(), start);
      expect(visual.picture.horizontalAlignment, alignment);
      expect(visual.picture.horizontalOffsetFromInside, mirroredOffset);
      expect(
        visual.picture.horizontalReference,
        PictureHorizontalReference.character,
      );
      expect(visual.picture.verticalReference, PictureVerticalReference.line);

      controller.setSelectedPictureWrap(PictureWrap.inline);
      expect(visual.picture.horizontalReference, isNull);
      expect(visual.picture.horizontalAlignment, isNull);
      expect(visual.picture.horizontalOffsetFromInside, isFalse);
      controller.undo();
      expect(position(), start);
      expect(visual.picture.horizontalAlignment, alignment);
      expect(visual.picture.horizontalOffsetFromInside, mirroredOffset);
      expect(
        visual.picture.horizontalReference,
        PictureHorizontalReference.character,
      );
    });
  }

  for (final (reference, alignment, offset, start) in [
    (
      PictureHorizontalReference.rightMargin,
      PictureHorizontalAlignment.center,
      0.0,
      439.0,
    ),
    (
      PictureHorizontalReference.insideMargin,
      PictureHorizontalAlignment.inside,
      0.0,
      440.0,
    ),
    (PictureHorizontalReference.insideMargin, null, 5.0, 435.0),
    (PictureHorizontalReference.outsideMargin, null, -3.0, -7.0),
  ]) {
    final label = '${reference.name} ${alignment?.name ?? 'offset'}';
    test('moving a $label picture preserves its placement', () {
      final binding = reference.isBindingMargin;
      final physicalMargin = reference.onPage(1);
      final origin = physicalMargin == PictureHorizontalReference.leftMargin
          ? 0.0
          : 438.0;
      final visual = OfficeVisual(
        kind: OfficeVisualKind.picture,
        width: 40,
        height: 24,
        offsetX: offset,
        offsetY: 66,
        picture: PictureAdjust(
          wrap: PictureWrap.inFront,
          horizontalReference: reference,
          horizontalAlignment: alignment,
        ),
      );
      final picture = WmlVisual(visual: visual);
      final controller = WordEditorController(
        document: WmlDocument(
          sections: [
            WmlSection(
              pageSize: const WmlPageSize(width: 480, height: 228),
              margins: const WmlPageMargins(
                left: 30,
                right: 42,
                top: 24,
                bottom: 38,
              ),
              blocks: [
                if (binding) WmlParagraph(inlines: [WmlRun(text: 'Before')]),
                WmlParagraph(
                  properties: WmlParagraphProps(pageBreakBefore: binding),
                  inlines: [
                    WmlRun(text: 'Owner'),
                    WmlRun(text: '', inlineVisual: picture),
                  ],
                ),
              ],
            ),
          ],
        ),
      );
      addTearDown(controller.dispose);
      double x() => controller.documentLaidOut.pages.last.frames.single.x;
      controller.selectVisual(picture);
      expect(x(), start);
      controller.nudgeSelectedVisual(dx: -10);
      expect(x(), start - 10);
      expect(visual.offsetX, start - 10 - origin);
      expect(visual.picture.horizontalAlignment, isNull);
      controller.setSelectedPictureWrap(PictureWrap.square);
      expect(x(), start - 10);
      controller.setSelectedPictureWrap(PictureWrap.inFront);
      expect(x(), start - 10);
      expect(visual.picture.horizontalReference, physicalMargin);
      controller.undo();
      controller.undo();
      controller.undo();
      expect(x(), start);
      expect(visual.picture.horizontalReference, reference);
      expect(visual.picture.horizontalAlignment, alignment);
      expect(visual.offsetX, offset);
      controller.redo();
      expect(x(), start - 10);
      expect(visual.picture.horizontalReference, physicalMargin);
    });
  }

  for (final mirroredOffset in [false, true]) {
    final position = mirroredOffset ? 'offset' : 'alignment';
    test('a moved paragraph-margin $position survives save', () async {
      final visual = OfficeVisual(
        kind: OfficeVisualKind.picture,
        width: 40,
        height: 24,
        offsetX: mirroredOffset ? 6 : 0,
        offsetY: 66,
        imageBytes: PngBytes.rgba(
          width: 2,
          height: 2,
          plot: (x, y, rgba) => rgba[3] = 255,
        ),
        picture: PictureAdjust(
          wrap: PictureWrap.inFront,
          horizontalReference: PictureHorizontalReference.paragraphStartMargin,
          horizontalAlignment: mirroredOffset
              ? null
              : PictureHorizontalAlignment.inside,
          horizontalOffsetFromInside: mirroredOffset,
        ),
      );
      final picture = WmlVisual(visual: visual);
      final controller = WordEditorController(
        document: WmlDocument(
          sections: [
            WmlSection(
              pageSize: const WmlPageSize(width: 480, height: 228),
              margins: const WmlPageMargins(
                left: 30,
                right: 42,
                top: 24,
                bottom: 38,
              ),
              blocks: [
                WmlParagraph(inlines: [WmlRun(text: 'Before')]),
                WmlParagraph(
                  properties: WmlParagraphProps(
                    pageBreakBefore: true,
                    indent: const WmlIndent(left: 20, right: 50),
                  ),
                  inlines: [
                    WmlRun(text: 'Owner'),
                    WmlRun(text: '', inlineVisual: picture),
                  ],
                ),
              ],
            ),
          ],
        ),
      );
      addTearDown(controller.dispose);
      double x() => controller.documentLaidOut.pages.last.frames.single.x;
      controller.selectVisual(picture);
      final start = mirroredOffset ? 392.0 : 398.0;
      expect(x(), start);
      if (mirroredOffset) {
        final saved = WordDeserializer().readBytes(
          await controller.saveBytesAsync(),
        );
        expect(
          WordLayoutEngine(font: null).layout(saved).pages.last.frames.single.x,
          start,
        );
      }
      controller.nudgeSelectedVisual(dx: -14);
      expect(x(), start - 14);
      expect(
        visual.picture.horizontalReference,
        PictureHorizontalReference.paragraphEndMargin,
      );
      expect(visual.offsetX, start - 14 - 388);
      expect(visual.picture.horizontalOffsetFromInside, isFalse);
      for (final bytes in [
        controller.saveBytes(),
        await controller.saveBytesAsync(),
      ]) {
        final doc = WordDeserializer().readBytes(bytes);
        final box = WordLayoutEngine(
          font: null,
        ).layout(doc).pages.last.frames.single;
        expect(box.x, start - 14);
        expect(
          box.visual!.picture.horizontalReference,
          PictureHorizontalReference.column,
        );
      }
      controller.undo();
      expect(x(), start);
      expect(
        visual.picture.horizontalReference,
        PictureHorizontalReference.paragraphStartMargin,
      );
      expect(
        visual.picture.horizontalAlignment,
        mirroredOffset ? null : PictureHorizontalAlignment.inside,
      );
      expect(visual.picture.horizontalOffsetFromInside, mirroredOffset);
      controller.redo();
      expect(x(), start - 14);
    });
  }

  test(
    'moving a column-aligned image uses that column and undo restores alignment',
    () {
      final visual = OfficeVisual(
        kind: OfficeVisualKind.picture,
        width: 40,
        height: 24,
        offsetY: 66,
        picture: PictureAdjust(
          wrap: PictureWrap.inFront,
          horizontalReference: PictureHorizontalReference.column,
          horizontalAlignment: PictureHorizontalAlignment.right,
          horizontalAlignmentUsesParagraphIndent: true,
        ),
      );
      final picture = WmlVisual(visual: visual);
      final owner = WmlParagraph(
        properties: WmlParagraphProps(
          columnBreakBefore: true,
          indent: const WmlIndent(left: 20, right: 30, firstLine: 10),
        ),
        inlines: [
          WmlRun(text: 'Owner'),
          WmlRun(text: '', inlineVisual: picture),
        ],
      );
      final controller = WordEditorController(
        document: WmlDocument(
          sections: [
            WmlSection(
              pageSize: const WmlPageSize(width: 480, height: 228),
              margins: const WmlPageMargins(
                left: 30,
                right: 30,
                top: 24,
                bottom: 38,
              ),
              columnCount: 2,
              columnSpace: 20,
              balanceColumns: false,
              blocks: [
                WmlParagraph(inlines: [WmlRun(text: 'Before')]),
                owner,
              ],
            ),
          ],
        ),
      );
      addTearDown(controller.dispose);

      double x() => controller.documentLaidOut.pages.single.frames.single.x;
      controller.selectVisual(picture);
      expect(x(), 380);
      controller.nudgeSelectedVisual(dx: -15);
      expect(x(), 365);
      expect(visual.offsetX, 95);
      expect(visual.picture.horizontalAlignment, isNull);
      expect(visual.picture.horizontalAlignmentUsesParagraphIndent, isTrue);
      expect(
        visual.picture.horizontalReference,
        PictureHorizontalReference.column,
      );

      controller.setSelectedPictureWrap(PictureWrap.square);
      expect(x(), 365);
      controller.setSelectedPictureWrap(PictureWrap.inFront);
      expect(x(), 365);
      expect(
        visual.picture.horizontalReference,
        PictureHorizontalReference.column,
      );
      controller.undo();
      controller.undo();
      controller.undo();
      expect(x(), 380);
      expect(
        visual.picture.horizontalAlignment,
        PictureHorizontalAlignment.right,
      );
    },
  );

  test('cell pictures can switch between inline and floating wraps', () {
    final picture = WmlVisual(
      visual: OfficeVisual(
        kind: OfficeVisualKind.picture,
        width: 24,
        height: 36,
        offsetX: 4,
      ),
    );
    final anchor = WmlRun(text: '\uFFFC', inlineVisual: picture);
    final paragraph = WmlParagraph(
      inlines: [
        anchor,
        WmlRun(text: 'Owner'),
      ],
    );
    final cell = WmlTableCell(blocks: [paragraph]);
    final controller = WordEditorController(
      document: WmlDocument(
        sections: [
          WmlSection(
            blocks: [
              WmlTable(
                grid: [100],
                rows: [
                  WmlTableRow(cells: [cell]),
                ],
              ),
            ],
          ),
        ],
      ),
    );
    addTearDown(controller.dispose);

    controller.selectVisual(picture);
    controller.setSelectedPictureWrap(PictureWrap.topAndBottom);
    expect(cell.blocks.single, same(paragraph));
    expect(anchor.paragraphAnchoredPicture, same(picture));
    expect(paragraph.text, 'Owner');
    controller.previewVisualMove(-100, -100);
    expect(picture.visual.offsetX, 0);
    expect(
      controller.documentLaidOut.pages.single.frames
          .singleWhere((box) => identical(box.visual, picture.visual))
          .isParagraphAnchoredPicture,
      isTrue,
    );

    controller.setSelectedPictureWrap(PictureWrap.inline);
    expect(anchor.text, '\uFFFC');
    controller.undo();
    expect(anchor.paragraphAnchoredPicture, same(picture));

    for (final wrap in [
      PictureWrap.square,
      PictureWrap.tight,
      PictureWrap.through,
    ]) {
      controller.setSelectedPictureWrap(wrap);
      expect(cell.blocks.single, same(paragraph));
      expect(anchor.paragraphAnchoredPicture, same(picture));
      expect(
        controller.documentLaidOut.pages.single.frames
            .singleWhere((box) => identical(box.visual, picture.visual))
            .isParagraphAnchoredPicture,
        isTrue,
      );
    }
    controller.setSelectedPictureWrap(PictureWrap.behind);
    expect(cell.blocks.last, same(picture));
    expect(
      controller.documentLaidOut.pages.single.frames.any(
        (box) => identical(box.visual, picture.visual),
      ),
      isTrue,
    );
    controller.undo();
    expect(cell.blocks.single, same(paragraph));
    expect(anchor.paragraphAnchoredPicture, same(picture));
  });

  test('deleting an inline picture removes its run and undo restores it', () {
    final picture = WmlVisual(
      visual: OfficeVisual(
        kind: OfficeVisualKind.picture,
        title: 'Inline',
        width: 20,
        height: 20,
      ),
    );
    final paragraph = WmlParagraph(
      inlines: <WmlInline>[
        WmlRun(text: 'before '),
        WmlRun(text: '\uFFFC', inlineVisual: picture),
        WmlRun(text: ' after'),
      ],
    );
    final controller = WordEditorController(
      document: WmlDocument(
        sections: <WmlSection>[
          WmlSection(blocks: <WmlBlock>[paragraph]),
        ],
      ),
    );
    addTearDown(controller.dispose);

    expect(controller.visuals, contains(same(picture)));
    controller.selectVisual(picture);
    controller.deleteSelectedVisual();

    expect(paragraph.text, 'before  after');
    expect(
      paragraph.inlines.whereType<WmlRun>().any((r) => r.inlineVisual != null),
      isFalse,
    );
    expect(controller.selectedVisual, isNull);

    controller.undo();
    expect(paragraph.text, 'before ￼ after');
    expect(
      paragraph.inlines
          .whereType<WmlRun>()
          .singleWhere((run) => run.inlineVisual != null)
          .inlineVisual,
      same(picture),
    );
    expect(controller.selectedVisual, same(picture));

    controller.redo();
    expect(paragraph.text, 'before  after');
  });

  test(
    'vertical navigation finds pictures after a table through delete and undo',
    () {
      WmlVisual picture(String title) => WmlVisual(
        visual: OfficeVisual(
          kind: OfficeVisualKind.picture,
          title: title,
          width: 20,
          height: 20,
        ),
      );
      final inline = picture('Inline');
      final first = picture('First block');
      final second = picture('Second block');
      final table = WmlTable(
        grid: [120],
        rows: [
          WmlTableRow(
            cells: [
              WmlTableCell(
                blocks: [
                  WmlParagraph(
                    inlines: [WmlRun(text: '￼', inlineVisual: inline)],
                  ),
                ],
              ),
            ],
          ),
        ],
      );
      final controller = WordEditorController(
        document: WmlDocument(
          sections: [
            WmlSection(
              blocks: [
                table,
                first,
                second,
                WmlParagraph(inlines: [WmlRun(text: 'After')]),
              ],
            ),
          ],
        ),
      );
      addTearDown(controller.dispose);

      controller.moveCaretLine(1);
      expect(controller.selectedVisual, same(first));
      controller.deleteSelectedVisual();
      controller.moveCaretLine(1);
      expect(controller.selectedVisual, same(second));
      controller.undo();
      controller.selectedVisual = null;
      controller.moveCaretLine(1);
      expect(controller.selectedVisual, same(first));
    },
  );
}
