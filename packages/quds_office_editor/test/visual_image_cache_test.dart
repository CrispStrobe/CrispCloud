import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/src/visual/paint_office_visual.dart';

ui.Image _image() {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    const ui.Rect.fromLTWH(0, 0, 1, 1),
    ui.Paint()..color = const ui.Color(0xff336699),
  );
  final picture = recorder.endRecording();
  final image = picture.toImageSync(1, 1);
  picture.dispose();
  return image;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('primed pictures skip decoding and respect the pixel budget', () {
    var decodes = 0;
    final cache = VisualImageCache(
      decodedByteBudget: 4,
      decodeImage: (_, ready) {
        decodes++;
        ready(_image());
      },
    );
    final source = _image();
    final first = Uint8List.fromList([1]);
    final second = Uint8List.fromList([2]);
    cache.prime(first, source);
    cache.prime(second, source);
    source.dispose();
    final primed = cache.get(first)!;
    expect(primed.debugDisposed, isFalse);
    expect(cache.get(second), isNull);
    cache.load(first, () {});
    expect(decodes, 0);
    cache.dispose();
    expect(primed.debugDisposed, isTrue);
  });

  test('the picture budget evicts older offscreen images first', () {
    final cache = VisualImageCache(
      decodedByteBudget: 8,
      decodeImage: (_, ready) => ready(_image()),
    );
    addTearDown(cache.dispose);
    final first = Uint8List.fromList([1]);
    final second = Uint8List.fromList([2]);
    final third = Uint8List.fromList([3]);
    cache.load(first, () {});
    cache.load(second, () {});
    final recentlyPainted = cache.get(first);
    cache.endFrame();
    cache.load(third, () {});
    final visible = cache.get(third);
    cache.endFrame();
    expect(cache.get(second), isNull);
    expect(cache.get(first), same(recentlyPainted));
    expect(cache.get(third), same(visible));
  });

  test('a frame exceeding the budget keeps visible images through paint', () {
    final images = <ui.Image>[];
    final cache = VisualImageCache(
      decodedByteBudget: 4,
      decodeImage: (_, ready) {
        final image = _image();
        images.add(image);
        ready(image);
      },
    );
    addTearDown(cache.dispose);
    final first = Uint8List.fromList([1]);
    final second = Uint8List.fromList([2]);
    cache.load(first, () {});
    cache.load(second, () {});
    expect(cache.get(first), same(images.first));
    expect(cache.get(second), same(images.last));
    cache.endFrame();
    expect(images.every((image) => !image.debugDisposed), isTrue);
    expect(cache.get(second), same(images.last));
    cache.endFrame();
    expect(cache.get(first), isNull);
    expect(images.first.debugDisposed, isTrue);
    expect(images.last.debugDisposed, isFalse);
  });

  test('embedded SVG pixels use the same owned image cache', () async {
    final cache = VisualImageCache();
    addTearDown(cache.dispose);
    final source = Uint8List.fromList(
      utf8.encode(
        '<svg xmlns="http://www.w3.org/2000/svg" width="8" height="4">'
        '<rect width="8" height="4" fill="#336699"/></svg>',
      ),
    );
    final ready = Completer<void>();
    cache.load(source, ready.complete);
    await ready.future.timeout(const Duration(seconds: 5));
    final image = cache.get(source)!;
    expect(image.width, image.height * 2);
    final pixels = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    expect(pixels!.getUint32(0), 0x336699ff);
  });

  test('Windows metafiles are drawn without a converter of the app', () async {
    // A green rectangle in the middle of a frame of 200 by 100.
    List<int> words(List<int> values) => [
      for (final value in values) ...[value & 0xFF, value >> 8 & 0xFF],
    ];
    final wmf = Uint8List.fromList([
      ...words([0xCDD7, 0x9AC6, 0, 0, 0, 200, 100, 1440, 0, 0, 0]),
      ...words([1, 9, 0x300, 45, 0, 1, 8, 0, 0]),
      ...words([5, 0, 0x020B, 0, 0]),
      ...words([5, 0, 0x020C, 100, 200]),
      ...words([7, 0, 0x02FC, 0, 0xFF00, 0, 0]),
      ...words([4, 0, 0x012D, 0]),
      ...words([7, 0, 0x041B, 75, 150, 25, 50]),
      ...words([3, 0, 0]),
    ]);
    final cache = VisualImageCache();
    addTearDown(cache.dispose);
    final ready = Completer<void>();
    cache.load(wmf, ready.complete);
    await ready.future.timeout(const Duration(seconds: 5));
    final image = cache.get(wmf)!;
    expect(image.width, 2 * image.height);
    final pixels = (await image.toByteData())!;
    int at(int x, int y) => pixels.getUint32(4 * (y * image.width + x));
    expect(at(image.width ~/ 2, image.height ~/ 2), 0x00FF00FF);
    expect(at(2, 2), 0);
  });

  test('one pending decode serves a picture and its cache owns the image', () {
    final callbacks = <void Function(ui.Image)>[];
    final cache = VisualImageCache(
      decodeImage: (_, onDecoded) => callbacks.add(onDecoded),
    );
    final bytes = Uint8List.fromList([1, 2, 3]);
    var repaints = 0;
    cache.load(bytes, () => repaints++);
    cache.load(bytes, () => repaints++);
    expect(callbacks, hasLength(1));
    final image = _image();
    callbacks.single(image);
    expect(repaints, 1);
    expect(cache.get(bytes), same(image));
    cache.load(bytes, () => repaints++);
    expect(callbacks, hasLength(1));
    cache.dispose();
    expect(image.debugDisposed, isTrue);
    expect(cache.get(bytes), isNull);
    expect(cache.dispose, returnsNormally);
  });

  test(
    'decode finishing after owner disposal releases pixels without repaint',
    () {
      final callbacks = <void Function(ui.Image)>[];
      final cache = VisualImageCache(
        decodeImage: (_, onDecoded) => callbacks.add(onDecoded),
      );
      final bytes = Uint8List.fromList([4, 5, 6]);
      var repaints = 0;
      cache.load(bytes, () => repaints++);
      cache.dispose();
      final image = _image();
      callbacks.single(image);
      expect(image.debugDisposed, isTrue);
      expect(repaints, 0);
      expect(cache.get(bytes), isNull);
      cache.load(bytes, () => repaints++);
      expect(callbacks, hasLength(1));
      expect(cache.dispose, returnsNormally);
    },
  );
}
