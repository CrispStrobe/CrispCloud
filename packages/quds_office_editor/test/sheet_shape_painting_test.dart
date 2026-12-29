import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

/// A sheet with a chart in D2, and a blue shape on or under it.
SmlWorkbook _book({bool under = false, bool rtl = false}) {
  final book = SmlWorkbook();
  book.firstSheet.drawings.add(
    SmlDrawing(
      col: 3,
      row: 1,
      visual: OfficeVisual(
        kind: OfficeVisualKind.chartColumn,
        points: OfficeVisual.sampleSteps(),
        width: 200,
        height: 100,
      ),
    ),
  );
  final package = OpcPackage.openBytes(SheetSerializer().writeBytes(book));
  final part = package.getPart(
    package.parts
        .singleWhere(
          (part) => part.contentType == OfficeContentTypes.spreadsheetDrawing,
        )
        .uri,
  )!;
  final text = part.readText();
  final at = under
      ? text.indexOf('>', text.indexOf('wsDr')) + 1
      : text.lastIndexOf('</');
  part.writeText(
    '${text.substring(0, at)}'
    '<x:twoCellAnchor xmlns:x="${OfficeNamespaces.xdr}" '
    'xmlns:a="${OfficeNamespaces.a}">'
    '<x:from><x:col>1</x:col><x:colOff>0</x:colOff>'
    '<x:row>1</x:row><x:rowOff>0</x:rowOff></x:from>'
    '<x:to><x:col>4</x:col><x:colOff>0</x:colOff>'
    '<x:row>5</x:row><x:rowOff>0</x:rowOff></x:to>'
    '<x:sp><x:nvSpPr><x:cNvPr id="9" name="Box"/><x:cNvSpPr/></x:nvSpPr>'
    '<x:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="9" cy="9"/></a:xfrm>'
    '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom>'
    '<a:solidFill><a:srgbClr val="0000FF"/></a:solidFill></x:spPr></x:sp>'
    '<x:clientData/></x:twoCellAnchor>'
    '${text.substring(at)}',
  );
  final opened = SheetDeserializer().readBytes(package.save());
  opened.firstSheet.rightToLeft = rtl;
  return opened;
}

void main() {
  Future<bool Function(double x, double y)> pump(
    WidgetTester tester,
    SmlWorkbook book, {
    void Function(double dx, double dy)? onMoveDrawing,
    int? selected,
    int frozenCols = 0,
    Offset scrolled = Offset.zero,
  }) async {
    tester.view.physicalSize = const Size(700, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final key = GlobalKey();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: RepaintBoundary(
          key: key,
          child: SheetGrid(
            sheet: book.firstSheet,
            workbook: book,
            selection: SelectionMatrix(
              anchor: const SmlCellRef(0, 30),
              focus: const SmlCellRef(0, 30),
            ),
            config: const OfficeSurfaceConfig(
              showFormulaBar: false,
              showGridHeaders: false,
            ),
            viewport: VirtualViewport(origin: scrolled),
            selectedDrawingIndex: selected,
            onMoveDrawing: onMoveDrawing,
            frozenCols: frozenCols,
          ),
        ),
      ),
    );
    await tester.pump();
    final data = (await tester.runAsync(() async {
      final image = await tester
          .renderObject<RenderRepaintBoundary>(find.byKey(key))
          .toImage();
      final data = await image.toByteData();
      image.dispose();
      return data;
    }))!;
    return (double x, double y) =>
        data.getUint32((y.toInt() * 700 + x.toInt()) * 4) == 0x0000FFFF;
  }

  testWidgets('shapes of a sheet are seen over and under its charts', (
    tester,
  ) async {
    final book = _book();
    final sheet = book.firstSheet;
    final (left, right) = (sheet.columnLeft(1), sheet.columnLeft(4));
    final y = (sheet.rowTop(1) + sheet.rowTop(5)) / 2;
    var blue = await pump(tester, book);
    expect(blue(left - 5, y), isFalse);
    expect(blue(left + 5, y), isTrue);
    expect(blue(right - 5, y), isTrue);
    expect(blue(right + 5, y), isFalse);

    blue = await pump(tester, _book(under: true));
    expect(blue(left + 5, y), isTrue);
    expect(blue(right - 5, y), isFalse);

    // What begins in a frozen column stays there.
    blue = await pump(
      tester,
      book,
      frozenCols: 2,
      scrolled: const Offset(40, 0),
    );
    expect(blue(left + 5, y), isTrue);
    blue = await pump(tester, book, scrolled: const Offset(40, 0));
    expect(blue(left - 35, y), isTrue);
    expect(blue(right - 35, y), isFalse);
  });

  testWidgets('drawings begin at the right on sheets that go to the left', (
    tester,
  ) async {
    final book = _book(rtl: true);
    final sheet = book.firstSheet;
    final y = (sheet.rowTop(1) + sheet.rowTop(5)) / 2;
    final blue = await pump(tester, book);
    expect(blue(700 - sheet.columnLeft(1) - 5, y), isTrue);
    expect(blue(700 - sheet.columnLeft(1) + 5, y), isFalse);
    expect(blue(700 - sheet.columnLeft(4) + 5, y), isTrue);
    expect(blue(700 - sheet.columnLeft(4) - 5, y), isFalse);

    // A chart that is dragged to the left goes to later columns.
    final moves = <double>[];
    await pump(
      tester,
      book,
      selected: 0,
      onMoveDrawing: (dx, dy) => moves.add(dx),
    );
    final gesture = await tester.startGesture(
      Offset(700 - sheet.columnLeft(3) - 100, sheet.rowTop(1) + 50),
      kind: PointerDeviceKind.mouse,
    );
    for (var i = 0; i < 5; i++) {
      await gesture.moveBy(const Offset(-10, 0));
    }
    await gesture.up();
    expect(moves, isNotEmpty);
    expect(moves.every((dx) => dx >= 0), isTrue);
  });
}
