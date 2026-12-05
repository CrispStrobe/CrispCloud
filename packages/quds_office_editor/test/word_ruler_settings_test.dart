import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump();
}

Future<RenderWordCanvas> _mount(
  WidgetTester tester,
  WordEditorController controller,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: QudsWordEditor(controller: controller, enableLiveProofing: false),
      ),
    ),
  );
  await _frames(tester);
  return tester.renderObject<RenderWordCanvas>(find.byType(WordCanvas));
}

void main() {
  setUpAll(OfficeHostFonts.ensureRegistered);

  testWidgets(
    'horizontal ruler settings apply with Return and update markers',
    (tester) async {
      final controller = WordEditorController(
        document: WmlDocument.empty(text: 'Ruler settings'),
        config: const OfficeSurfaceConfig(
          showRulers: true,
          lengthUnit: OfficeLengthUnit.inches,
        ),
      );
      final canvas = await _mount(tester, controller);
      final left = controller.sectionAtCaret.margins.left;
      Offset ruler(double offset, double y) =>
          Offset(canvas.windowForPagePoint(0, Offset(left + offset, 0)).dx, y);
      Future<void> open() async {
        final gesture = await tester.startGesture(
          canvas.localToGlobal(ruler(150, 10)),
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await gesture.up();
        await _frames(tester);
        await tester.tap(find.text('Tab Stops and Indents…'));
        await _frames(tester);
      }

      const applyKey = ValueKey('word-tab-indent-apply');
      await open();
      final initialFocus = FocusManager.instance.primaryFocus?.context;
      expect(
        initialFocus?.findAncestorWidgetOfExactType<FilledButton>()?.key,
        applyKey,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _frames(tester);
      expect(find.byKey(applyKey), findsNothing);
      expect(controller.canUndo, isFalse);

      final indentMarker = ruler(27, 16);
      final tabMarker = ruler(84, 17);
      expect(canvas.cursorFor(indentMarker), SystemMouseCursors.precise);
      expect(canvas.cursorFor(tabMarker), SystemMouseCursors.precise);
      await open();
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Left indent (in)'),
        '27 pt',
      );
      final add = find.byKey(const ValueKey('word-tab-add'));
      await tester.ensureVisible(add);
      await tester.tap(add);
      await _frames(tester);
      await tester.ensureVisible(
        find.byKey(const ValueKey('word-tab-position-0')),
      );
      await tester.enterText(
        find.byKey(const ValueKey('word-tab-position-0')),
        '84 pt',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _frames(tester);
      expect(find.byKey(applyKey), findsNothing);
      expect(controller.activeParagraphProperties.indent.left, 27);
      expect(controller.activeParagraphProperties.tabs.single.position, 84);
      expect(canvas.cursorFor(indentMarker), SystemMouseCursors.resizeColumn);
      expect(canvas.cursorFor(tabMarker), SystemMouseCursors.resizeColumn);
      controller.undo();
      await _frames(tester);
      expect(canvas.cursorFor(indentMarker), SystemMouseCursors.precise);
      expect(canvas.cursorFor(tabMarker), SystemMouseCursors.precise);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    },
  );

  testWidgets(
    'Option bypasses snapping and Shift adds quarter-speed precision',
    (tester) async {
      final controller = WordEditorController(
        document: WmlDocument.empty(text: 'Drag the first line'),
        config: const OfficeSurfaceConfig(
          showRulers: true,
          lengthUnit: OfficeLengthUnit.inches,
        ),
      )..setParagraphIndent(left: 30, firstLine: 12);
      final canvas = await _mount(tester, controller);
      final documentLeft = controller.sectionAtCaret.margins.left;
      final markerX = canvas
          .windowForPagePoint(0, Offset(documentLeft + 42, 0))
          .dx;
      final start = canvas.localToGlobal(Offset(markerX + 2, 7));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      final gesture = await tester.startGesture(
        start,
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(const Offset(20, 0));
      await _frames(tester);
      expect(
        controller.activeParagraphProperties.indent.firstLine,
        closeTo(27, 0.01),
      );
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await gesture.moveBy(const Offset(24, 0));
      await _frames(tester);
      expect(
        controller.activeParagraphProperties.indent.firstLine,
        closeTo(31.5, 0.01),
      );
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await gesture.moveBy(const Offset(4, 0));
      await gesture.up();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await _frames(tester);
      expect(
        controller.activeParagraphProperties.indent.firstLine,
        closeTo(34.5, 0.01),
      );
      controller.undo();
      expect(controller.activeParagraphProperties.indent.firstLine, 12);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    },
    variant: const TargetPlatformVariant({TargetPlatform.macOS}),
  );
}
