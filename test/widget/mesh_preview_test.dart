import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:crisp_cloud/services/mesh_preview.dart'
    show meshPreviewByteLimit;
import 'package:crisp_cloud/widgets/mesh_preview.dart';

import '../mesh_preview_test.dart' show binaryStl, threeMf;

Future<void> ready(WidgetTester tester) async {
  for (
    var i = 0;
    i < 100 && find.byKey(const ValueKey('mesh-surface')).evaluate().isEmpty;
    i++
  ) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump();
  }
  expect(find.byKey(const ValueKey('mesh-surface')), findsOneWidget);
}

typedef Point = (double, double, double);
typedef Triangle = (Point, Point, Point);

Uint8List stl(List<Triangle> triangles) {
  final bytes = Uint8List(84 + triangles.length * 50);
  final view = ByteData.sublistView(bytes)
    ..setUint32(80, triangles.length, Endian.little);
  for (final (i, (a, b, c)) in triangles.indexed) {
    for (final (j, (x, y, z)) in [a, b, c].indexed) {
      for (final (k, value) in [x, y, z].indexed) {
        view.setFloat32(96 + i * 50 + j * 12 + k * 4, value, Endian.little);
      }
    }
  }
  return bytes;
}

/// Model coordinates of a point given as seen in the start view: to the right,
/// up, and toward the viewer, who stands in front, right of and above the part.
Point seen(double right, double up, double toward) {
  final s = math.sin(math.pi / 6), c = math.cos(math.pi / 6);
  return (
    right * c - up * s * s + toward * s * c,
    right * s + up * c * s - toward * c * c,
    up * c + toward * s,
  );
}

/// Two triangles that fill a rectangle facing the viewer.
List<Triangle> sheet(double halfWidth, double halfHeight, double toward) {
  final corners = [
    seen(-halfWidth, -halfHeight, toward),
    seen(halfWidth, -halfHeight, toward),
    seen(halfWidth, halfHeight, toward),
    seen(-halfWidth, halfHeight, toward),
  ];
  return [
    (corners[0], corners[1], corners[2]),
    (corners[0], corners[2], corners[3]),
  ];
}

/// A small triangle tilted away from the viewer, hence of another shade.
Triangle chip(double right, double toward) => (
  seen(right - 5, -5, toward - 4),
  seen(right + 5, -5, toward - 4),
  seen(right, 5, toward + 4),
);

const faces = {
  'bottom': [0, 2, 3, 1],
  'top': [4, 5, 7, 6],
  'front': [0, 1, 5, 4],
  'back': [2, 6, 7, 3],
  'left': [0, 4, 6, 2],
  'right': [1, 3, 7, 5],
};

List<Triangle> box(double x, double y, double z, {String? without}) {
  Point corner(int i) => ((i & 1) * x, ((i >> 1) & 1) * y, (i >> 2) * z);
  return [
    for (final MapEntry(:key, value: f) in faces.entries)
      if (key != without) ...[
        (corner(f[0]), corner(f[1]), corner(f[2])),
        (corner(f[0]), corner(f[2]), corner(f[3])),
      ],
  ];
}

class Pixels {
  Pixels(this.width, this.height, this.rgba);
  final int width, height;
  final Uint8List rgba;
  int alpha(int x, int y) => rgba[(y * width + x) * 4 + 3];
  int color(int x, int y) =>
      ByteData.sublistView(rgba).getUint32((y * width + x) * 4);

  /// Outline of the model.
  Rect get bounds {
    var left = width, top = height, right = -1, bottom = -1;
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        if (alpha(x, y) < 128) continue;
        left = math.min(left, x);
        right = math.max(right, x);
        top = math.min(top, y);
        bottom = math.max(bottom, y);
      }
    }
    return Rect.fromLTRB(left + 0, top + 0, right + 1, bottom + 1);
  }

  /// Colours inside the outline, without the softened border pixels.
  Set<int> get inside {
    final colors = <int>{};
    for (var y = 2; y < height - 2; y++) {
      for (var x = 2; x < width - 2; x++) {
        if (alpha(x - 2, y) > 0 &&
            alpha(x + 2, y) > 0 &&
            alpha(x, y - 2) > 0 &&
            alpha(x, y + 2) > 0) {
          colors.add(color(x, y));
        }
      }
    }
    return colors;
  }
}

Future<Pixels> capture(WidgetTester tester) async {
  final surface = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(const ValueKey('mesh-surface')),
  );
  return (await tester.runAsync(() async {
    final image = await surface.toImage();
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final result = Pixels(
      image.width,
      image.height,
      data!.buffer.asUint8List(),
    );
    image.dispose();
    return result;
  }))!;
}

Future<Pixels> show(
  WidgetTester tester,
  List<Triangle> model, {
  Size window = const Size(800, 600),
  Brightness brightness = Brightness.light,
}) async {
  tester.view.physicalSize = window;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(colorSchemeSeed: Colors.blue, brightness: brightness),
      home: Scaffold(
        body: MeshPreview(
          key: UniqueKey(),
          bytes: stl(model),
          filename: 'x.stl',
        ),
      ),
    ),
  );
  await tester.pump(const Duration(seconds: 1)); // Theme change animation.
  await ready(tester);
  return capture(tester);
}

void main() {
  group('hiding', () {
    testWidgets('a large triangle hides a small one behind it', (tester) async {
      final pixels = await show(tester, [...sheet(50, 30, 10), chip(0, -10)]);
      expect(pixels.inside, hasLength(1));
    });
    testWidgets('a small triangle shows in front of a large one', (
      tester,
    ) async {
      final pixels = await show(tester, [...sheet(50, 30, -10), chip(0, 10)]);
      final middle = pixels.bounds.center;
      expect(
        pixels.color(middle.dx.round(), middle.dy.round()),
        isNot(
          pixels.color(
            pixels.bounds.left.round() + 20,
            pixels.bounds.top.round() + 20,
          ),
        ),
      );
    });
    testWidgets('long slivers hide by the distance at each point', (
      tester,
    ) async {
      // A wall that runs from near (left) to far (right), made of slivers over
      // its whole length. Their mean distance says nothing about either end.
      List<Triangle> wall() => [
        for (var i = 0; i < 40; i++)
          (
            seen(-60, i * 1.0 - 20, 60),
            seen(60, i * 1.0 - 20, -60),
            seen(i.isEven ? 60 : -60, i * 1.0 - 19, i.isEven ? -60 : 60),
          ),
        for (var i = 0; i < 40; i++)
          (
            seen(i.isEven ? -60 : 60, i * 1.0 - 20, i.isEven ? 60 : -60),
            seen(60, i * 1.0 - 19, -60),
            seen(-60, i * 1.0 - 19, 60),
          ),
      ];
      // Left, the wall is 45 in front of the middle; right, 45 behind it.
      final hidden = await show(tester, [...wall(), chip(-45, 20)]);
      expect(hidden.inside, hasLength(1));
      final visible = await show(tester, [...wall(), chip(45, -20)]);
      expect(visible.inside.length, greaterThan(1));
      final scale = visible.bounds.width / 120;
      expect(
        visible.color(
          (visible.width / 2 + 45 * scale).round(),
          (visible.height / 2).round(),
        ),
        isNot(
          visible.color(
            (visible.width / 2 - 45 * scale).round(),
            (visible.height / 2).round(),
          ),
        ),
      );
    });
  });

  testWidgets('the start view shows top, front and right side', (tester) async {
    final whole = await show(tester, box(40, 30, 20));
    for (final name in faces.keys) {
      final open = await show(tester, box(40, 30, 20, without: name));
      final changed = [
        for (var i = 0; i < whole.rgba.length; i++)
          if ((whole.rgba[i] - open.rgba[i]).abs() > 2) i,
      ].length;
      if (const {'top', 'front', 'right'}.contains(name)) {
        expect(changed, greaterThan(1000), reason: '$name is visible');
      } else {
        // Border pixels may belong to either side of the edge.
        expect(changed, lessThan(100), reason: '$name is hidden');
      }
    }
  });

  for (final (name, x, y, z) in [
    ('flat plate', 100.0, 80.0, 2.0),
    ('long bar', 128.0, 8.0, 13.0),
    ('tall part', 10.0, 12.0, 90.0),
  ]) {
    for (final window in [const Size(900, 600), const Size(400, 800)]) {
      testWidgets('$name starts centred and large in $window', (tester) async {
        final pixels = await show(tester, box(x, y, z), window: window);
        final bounds = pixels.bounds;
        expect(bounds.center.dx, closeTo(pixels.width / 2, 1.5));
        expect(bounds.center.dy, closeTo(pixels.height / 2, 1.5));
        expect(
          math.max(bounds.width / pixels.width, bounds.height / pixels.height),
          closeTo(.8, .01),
        );
      });
    }
  }

  for (final brightness in Brightness.values) {
    testWidgets('a flat face has no seams, ${brightness.name} theme', (
      tester,
    ) async {
      // A fan of slivers, as triangulators produce around holes.
      Point at(int i) => i <= 100
          ? seen(i * 1.0 - 50, 30, 0)
          : seen(50, 30 - (i - 100) * .6, 0);
      final pixels = await show(tester, [
        for (var i = 0; i < 200; i++) (seen(-50, -30, 0), at(i), at(i + 1)),
      ], brightness: brightness);
      expect(pixels.inside, hasLength(1));
    });
  }

  testWidgets('fit returns to the start view after turning and zooming', (
    tester,
  ) async {
    final start = await show(tester, box(40, 30, 20));
    await tester.drag(
      find.byKey(const ValueKey('mesh-surface')),
      const Offset(150, 5000),
    );
    await tester.tap(find.byTooltip('Zoom in'));
    Future<bool> reaches(bool Function(Pixels) test) async {
      for (var i = 0; i < 200; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        if (test(await capture(tester))) return true;
      }
      return false;
    }

    // However far the drag goes, it ends at the plain top view.
    expect(await reaches((p) => p.inside.length == 1), isTrue);
    await tester.tap(find.byTooltip('Fit model'));
    expect(await reaches((p) => listEquals(p.rgba, start.rgba)), isTrue);
  });

  testWidgets('describes size and limit in the language of the app', (
    tester,
  ) async {
    Future<void> open(Uint8List bytes) => tester.pumpWidget(
      MaterialApp(
        locale: const Locale('de'),
        supportedLocales: const [Locale('de')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: Scaffold(
          body: MeshPreview(key: UniqueKey(), bytes: bytes, filename: 'x.stl'),
        ),
      ),
    );
    await open(stl(box(128, 8, 12.8)));
    await ready(tester);
    expect(find.text('STL · 12 Dreiecke · 128 × 8 × 12,8'), findsOneWidget);

    await open(Uint8List(meshPreviewByteLimit + 1));
    final message = find.textContaining('auf 16 MiB begrenzt');
    for (var i = 0; i < 100 && message.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
    }
    expect(message, findsOneWidget);
  });

  testWidgets(
    'STL renders pixels and supports rotation, zoom, wireframe and fit',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MeshPreview(bytes: binaryStl(), filename: 'x.stl'),
          ),
        ),
      );
      await ready(tester);
      final surface = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('mesh-surface')),
      );
      await tester.runAsync(() async {
        final image = await surface.toImage();
        final pixels = await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        expect(pixels, isNotNull);
        var painted = 0;
        for (var i = 3; i < pixels!.lengthInBytes; i += 4) {
          if (pixels.getUint8(i) > 0) painted++;
        }
        expect(painted, greaterThan(100));
        image.dispose();
      });
      for (final label in [
        'Zoom in',
        'Rotate right',
        'Wireframe',
        'Fit model',
      ]) {
        await tester.tap(find.byTooltip(label));
        await tester.pump();
        expect(tester.takeException(), isNull);
      }
      await tester.drag(
        find.byKey(const ValueKey('mesh-surface')),
        const Offset(100, 40),
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('3MF preview remains usable on narrow, enlarged-text screens', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 480),
            textScaler: TextScaler.linear(2),
          ),
          child: Scaffold(
            body: MeshPreview(bytes: threeMf(), filename: 'x.3mf'),
          ),
        ),
      ),
    );
    await ready(tester);
    expect(tester.takeException(), isNull);
  });
}
