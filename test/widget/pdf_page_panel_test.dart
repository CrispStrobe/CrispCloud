import 'dart:async';
import 'dart:ui' as ui;

import 'package:crisp_cloud/widgets/document_page_controls.dart';
import 'package:crisp_cloud/widgets/internal_viewer_views.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfx/pdfx.dart';

class _Image extends Fake implements PdfPageImage {
  _Image(this.bytes);
  @override
  final Uint8List bytes;
}

class _Page extends PdfPage {
  _Page(_Document document, int number)
    : super(
        document: document,
        id: '$number',
        pageNumber: number,
        width: 300,
        height: 400,
        autoCloseAndroid: false,
      );

  @override
  Future<PdfPageImage?> render({
    required double width,
    required double height,
    PdfPageImageFormat format = PdfPageImageFormat.jpeg,
    String? backgroundColor,
    Rect? cropRect,
    int quality = 100,
    bool forPrint = false,
    bool removeTempFile = true,
  }) async {
    final owner = document as _Document;
    if (owner.gate case final gate?) await gate.future;
    return _Image(owner.png);
  }

  @override
  Future<PdfPageTexture> createTexture() => throw UnimplementedError();
  @override
  Future<void> close() async {}
  @override
  bool operator ==(Object other) => identical(this, other);
  @override
  int get hashCode => identityHashCode(this);
}

class _Document extends PdfDocument {
  _Document(this.png) : super(sourceName: 'test', id: 'test', pagesCount: 5);
  final Uint8List png;
  Completer<void>? gate;

  @override
  Future<PdfPage> getPage(
    int pageNumber, {
    bool autoCloseAndroid = false,
  }) async => _Page(this, pageNumber);
  @override
  Future<void> close() async {}
  @override
  bool operator ==(Object other) => identical(this, other);
  @override
  int get hashCode => identityHashCode(this);
}

void main() {
  late _Document document;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
  }

  Future<GlobalKey<PdfPagePanelState>> mount(
    WidgetTester tester,
    Size size,
  ) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final png = await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawColor(Colors.white, BlendMode.src);
      final image = await recorder.endRecording().toImage(3, 4);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data!.buffer.asUint8List();
    });
    document = _Document(png!);
    final key = GlobalKey<PdfPagePanelState>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PdfPagePanel(
            key: key,
            controller: PdfController(document: Future.value(document)),
            document: document,
          ),
        ),
      ),
    );
    await settle(tester);
    return key;
  }

  testWidgets('the old page stays visible until the next one is ready', (
    tester,
  ) async {
    final key = await mount(tester, const Size(900, 700));
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('1 / 5'), findsOneWidget);

    document.gate = Completer<void>();
    key.currentState!.scrollPage(1);
    for (var i = 0; i < 5; i++) {
      await settle(tester);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(Image), findsOneWidget);
    }
    expect(find.text('2 / 5'), findsOneWidget);
    document.gate!.complete();
    document.gate = null;
    await settle(tester);
    expect(find.byType(Image), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('the mouse wheel turns one page at a time', (tester) async {
    await mount(tester, const Size(900, 700));
    Future<void> wheel(double dy) => tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(find.byType(Image)),
        scrollDelta: Offset(0, dy),
      ),
    );
    document.gate = Completer<void>();
    await wheel(100);
    await tester.pump();
    await wheel(100);
    await tester.pump();
    expect(find.text('2 / 5'), findsOneWidget);
    document.gate!.complete();
    document.gate = null;
    await settle(tester);
    await wheel(100);
    await settle(tester);
    expect(find.text('3 / 5'), findsOneWidget);
    await wheel(-100);
    await settle(tester);
    expect(find.text('2 / 5'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('controls are a rail beside the page on wide windows only', (
    tester,
  ) async {
    await mount(tester, const Size(1200, 800));
    expect(find.byKey(const ValueKey('document-page-rail')), findsOneWidget);
    expect(
      tester.getRect(find.byKey(const ValueKey('document-page-rail'))),
      const Rect.fromLTWH(0, 0, DocumentPageControlsLayout.railWidth, 800),
    );
    expect(find.byTooltip('Fit width'), findsOneWidget);
    expect(find.byTooltip('Fit page'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Fit page'), findsNothing);
    expect(tester.takeException(), isNull);

    tester.view.physicalSize = const Size(450, 800);
    await settle(tester);
    expect(find.byKey(const ValueKey('document-page-rail')), findsNothing);
    expect(
      tester.getRect(find.byKey(const ValueKey('document-page-bar'))).bottom,
      800,
    );
    expect(find.byType(Image), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
