import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

final viewerModeMenu = find.byKey(const ValueKey('viewer-mode-menu'));

Future<void> openViewerModes(WidgetTester tester) async {
  await tester.tap(viewerModeMenu);
  await tester.pumpAndSettle();
}

Finder viewerModeOption(String label) =>
    find.widgetWithText(CheckedPopupMenuItem<VoidCallback>, label);

Future<void> selectViewerMode(WidgetTester tester, String label) async {
  await openViewerModes(tester);
  final option = viewerModeOption(label);
  await tester.ensureVisible(option);
  await tester.tap(option);
  await tester.pumpAndSettle();
}

/// Obtain the action without opening a popup for tests that deliberately
/// change mode while a background operation is still in flight.
CheckedPopupMenuItem<VoidCallback> viewerModeItem(
  WidgetTester tester,
  String label,
) {
  final context = tester.element(viewerModeMenu);
  final menu = tester.widget<PopupMenuButton<VoidCallback>>(viewerModeMenu);
  return menu
      .itemBuilder(context)
      .whereType<CheckedPopupMenuItem<VoidCallback>>()
      .singleWhere((item) => (item.child as Text).data == label);
}
