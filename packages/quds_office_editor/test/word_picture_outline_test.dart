import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';
import 'package:quds_office_editor/src/embed/word_picture_outline.dart';

const _size = 10;
bool _uShape(int x, int y) => x < 2 || x >= 8 || y >= 8;

Uint8List _pixels(bool Function(int, int) visible) =>
    Uint8List(_size * _size * 4)..setAll(0, [
      for (var y = 0; y < _size; y++)
        for (var x = 0; x < _size; x++) ...[0, 0, 0, visible(x, y) ? 255 : 0],
    ]);

Uint8List _png(bool Function(int, int) visible) =>
    PngBytes.fromRgba(width: _size, height: _size, pixels: _pixels(visible));

PictureWrapOutline? _trace(bool Function(int, int) visible) =>
    WordPictureOutline.fromRgba(_pixels(visible), width: _size, height: _size);

const _uOutline = <PictureWrapPoint>[
  (x: 0, y: 0),
  (x: 4320, y: 0),
  (x: 4320, y: 17280),
  (x: 17280, y: 17280),
  (x: 17280, y: 0),
  (x: 21600, y: 0),
  (x: 21600, y: 21600),
  (x: 0, y: 21600),
  (x: 0, y: 0),
];

WmlVisual _visual(Uint8List png, {PictureWrapOutline? existing}) => WmlVisual(
  visual: OfficeVisual(
    kind: OfficeVisualKind.picture,
    imageBytes: png,
    width: 350,
    height: 110,
    picture: PictureAdjust(wrap: PictureWrap.square, wrapOutline: existing),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('tracing keeps open concavities and drops collinear vertices', () {
    expect(_trace(_uShape)?.points, _uOutline);
  });

  test(
    'manual editing replaces the automatic mask in one undoable edit',
    () async {
      final traced = _trace(_uShape)!;
      final picture = _visual(_png(_uShape), existing: traced);
      picture.visual.picture.wrap = PictureWrap.tight;
      final doc = WmlDocument(
        sections: [
          WmlSection(
            blocks: [
              picture,
              WmlParagraph(
                inlines: [WmlRun(text: 'Words beside the picture.')],
              ),
            ],
          ),
        ],
      );
      final controller = WordEditorController(document: doc);
      addTearDown(controller.dispose);
      controller.selectVisual(picture);
      double textStart() =>
          controller.documentLaidOut.pages.first.lines.first.x;
      final tracedTextStart = textStart();
      expect(controller.setSelectedPictureOutline(traced.points), isFalse);
      const triangle = <PictureWrapPoint>[
        (x: 0, y: 0),
        (x: 21600, y: 21600),
        (x: 0, y: 21600),
      ];
      expect(controller.setSelectedPictureOutline(triangle), isTrue);
      final manual = picture.visual.picture.wrapOutline!;
      expect(manual.points, [...triangle, triangle.first]);
      expect(manual.sourceMask, isNull);
      expect(textStart(), lessThan(tracedTextStart));
      expect(
        controller.setSelectedPictureOutline(triangle.take(2).toList()),
        isFalse,
      );
      controller.undo();
      expect(picture.visual.picture.wrapOutline, same(traced));
      expect(textStart(), closeTo(tracedTextStart, .1));
      controller.redo();
      expect(picture.visual.picture.wrapOutline, same(manual));

      final saved = WordDeserializer().readBytes(
        await OfficeIsolateSave.word(doc),
      );
      final outline = saved.visuals.single.visual.picture.wrapOutline!;
      expect(outline.points, manual.points);
      expect(outline.edited, isTrue);
      expect(outline.sourceMask, isNull);
    },
  );

  test('large PNG decoding keeps the aspect ratio in the sample', () async {
    final png = PngBytes.rgba(
      width: 512,
      height: 256,
      plot: (x, y, rgba) {
        rgba[3] = x >= 128 && x < 384 && y >= 64 && y < 192 ? 255 : 0;
      },
    );
    final outline = await WordPictureOutline.trace(png);
    expect(outline?.points, [
      (x: 5400, y: 5400),
      (x: 16200, y: 5400),
      (x: 16200, y: 16200),
      (x: 5400, y: 16200),
      (x: 5400, y: 5400),
    ]);
    expect(await WordPictureOutline.trace(Uint8List(20)), isNull);
  });

  test('opaque, clear and disconnected pixels use safe fallbacks', () {
    expect(_trace((x, y) => true), isNull);
    expect(_trace((x, y) => false), isNull);
    expect(_trace((x, y) => (x == 2 || x == 7) && (y == 1 || y == 8))?.points, [
      (x: 4320, y: 2160),
      (x: 17280, y: 2160),
      (x: 17280, y: 19440),
      (x: 4320, y: 19440),
      (x: 4320, y: 2160),
    ]);
    final donut = _trace(
      (x, y) =>
          x != 0 &&
          x != 9 &&
          y != 0 &&
          y != 9 &&
          (x == 1 || x == 8 || y == 1 || y == 8),
    );
    expect(donut?.points, [
      (x: 2160, y: 2160),
      (x: 19440, y: 2160),
      (x: 19440, y: 19440),
      (x: 2160, y: 19440),
      (x: 2160, y: 2160),
    ]);
  });

  test(
    'automatic PNG outline moves text and round-trips with one undo',
    () async {
      final picture = _visual(_png(_uShape));
      final document = WmlDocument(
        sections: [
          WmlSection(
            blocks: [
              picture,
              WmlParagraph(
                inlines: [WmlRun(text: 'Words beside the picture.')],
              ),
            ],
          ),
        ],
      );
      final controller = WordEditorController(document: document);
      addTearDown(controller.dispose);
      controller.selectVisual(picture);
      expect(
        await controller.applySelectedPictureWrap(PictureWrap.through),
        isTrue,
      );
      final adjust = picture.visual.picture;
      expect(adjust.wrapOutline?.points, _uOutline);
      final page = controller.documentLaidOut.pages.first;
      expect(page.lines.first.x, closeTo(page.frames.single.x + 79, 0.1));

      controller.undo();
      expect(adjust.wrap, PictureWrap.square);
      expect(adjust.wrapOutline, isNull);
      controller.redo();
      expect(adjust.wrap, PictureWrap.through);
      expect(adjust.wrapOutline?.points, _uOutline);

      final saved = WordDeserializer().readBytes(
        await OfficeIsolateSave.word(document),
      );
      final reopened = saved.visuals.single.visual.picture;
      expect(reopened.wrap, PictureWrap.through);
      expect(reopened.wrapOutline?.points, _uOutline);
    },
  );

  test('imported contours are retained unless explicitly retraced', () async {
    final existing = PictureWrapOutline(_uOutline.reversed);
    final picture = _visual(_png(_uShape), existing: existing);
    final controller = WordEditorController(
      document: WmlDocument(
        sections: [
          WmlSection(blocks: [picture]),
        ],
      ),
    );
    addTearDown(controller.dispose);
    controller.selectVisual(picture);
    await controller.applySelectedPictureWrap(PictureWrap.tight);
    expect(picture.visual.picture.wrapOutline, same(existing));
    expect(
      await controller.applySelectedPictureWrap(
        PictureWrap.tight,
        retraceOutline: true,
      ),
      isTrue,
    );
    expect(picture.visual.picture.wrapOutline?.points, _uOutline);
    controller.undo();
    expect(picture.visual.picture.wrapOutline, same(existing));
    controller.mutateSelectedVisual((visual) => visual.picture.cropLeft = .2);
    expect(picture.visual.picture.wrapOutline, same(existing));
  });

  test('cropped silhouette traces on a flipped and rotated image', () async {
    final picture = _visual(_png((x, y) => x >= 2 && x < 6));
    final adjust = picture.visual.picture
      ..cropLeft = .2
      ..flipH = true
      ..rotationDeg = 90;
    final document = WmlDocument(
      sections: [
        WmlSection(blocks: [picture]),
      ],
    );
    final controller = WordEditorController(document: document);
    addTearDown(controller.dispose);
    controller.selectVisual(picture);
    expect(
      await controller.applySelectedPictureWrap(PictureWrap.tight),
      isTrue,
    );
    expect(adjust.wrapOutline?.points.map((point) => point.x).toSet(), {
      0,
      10800,
    });

    final initial = adjust.wrapOutline;
    controller.beginVisualTransform();
    controller.previewVisualCrop(left: 0, top: 0, right: 0, bottom: 0);
    controller.commitVisualTransform();
    expect(adjust.wrapOutline?.points.map((point) => point.x).toSet(), {
      4320,
      12960,
    });
    controller.undo();
    expect(adjust.wrapOutline, same(initial));
    expect(adjust.cropLeft, .2);
    final reopenedDocument = WordDeserializer().readBytes(
      await OfficeIsolateSave.word(document),
    );
    final reopenedPicture = reopenedDocument.visuals.single;
    final reopened = reopenedPicture.visual.picture;
    expect(reopened.cropLeft, .2);
    expect(reopened.flipH, isTrue);
    expect(reopened.rotationDeg, 90);
    expect(reopened.wrapOutline?.points, initial?.points);
    expect(reopened.wrapOutline?.sourceMask?.bits, initial?.sourceMask?.bits);

    final resumed = WordEditorController(document: reopenedDocument);
    addTearDown(resumed.dispose);
    resumed.selectVisual(reopenedPicture);
    resumed.mutateSelectedVisual((visual) => visual.picture.cropLeft = 0);
    final uncropped = reopenedPicture.visual.picture.wrapOutline;
    expect(uncropped?.points.map((point) => point.x).toSet(), {4320, 12960});
    resumed.undo();
    expect(reopenedPicture.visual.picture.wrapOutline?.points, initial?.points);
    resumed.redo();
    expect(
      reopenedPicture.visual.picture.wrapOutline?.points,
      uncropped?.points,
    );
  });

  test(
    'stale traces cannot overwrite a more recent wrap or selection',
    () async {
      final picture = _visual(_png(_uShape));
      final other = _visual(_png(_uShape));
      final controller = WordEditorController(
        document: WmlDocument(
          sections: [
            WmlSection(blocks: [picture, other]),
          ],
        ),
      );
      addTearDown(controller.dispose);

      controller.selectVisual(picture);
      final prior = controller.applySelectedPictureWrap(PictureWrap.through);
      await controller.applySelectedPictureWrap(PictureWrap.behind);
      expect(await prior, isFalse);
      expect(picture.visual.picture.wrap, PictureWrap.behind);
      expect(picture.visual.picture.wrapOutline, isNull);

      final pending = controller.applySelectedPictureWrap(PictureWrap.tight);
      controller.selectVisual(other);
      expect(await pending, isFalse);
      expect(picture.visual.picture.wrap, PictureWrap.behind);
      expect(other.visual.picture.wrap, PictureWrap.square);
    },
  );
}
