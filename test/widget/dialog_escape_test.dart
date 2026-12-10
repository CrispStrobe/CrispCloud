import 'package:crisp_cloud/widgets/dialog_escape_scope.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late GlobalKey<NavigatorState> navigatorKey;

  setUp(() => navigatorKey = GlobalKey<NavigatorState>());

  Future<void> pumpApp(
    WidgetTester tester, {
    required void Function(BuildContext context) open,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        builder: (context, child) => DialogEscapeScope(
          navigatorKey: navigatorKey,
          child: child ?? const SizedBox.shrink(),
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => open(context),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('Escape closes a dialog that forbids barrier dismissal', (
    tester,
  ) async {
    await pumpApp(
      tester,
      open: (context) => showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (context) => const AlertDialog(title: Text('error dialog')),
      ),
    );
    expect(find.text('error dialog'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('error dialog'), findsNothing);
  });

  testWidgets('Escape closes the dialog while a text field has focus', (
    tester,
  ) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await pumpApp(
      tester,
      open: (context) => showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          title: const Text('prompt'),
          content: TextField(controller: controller, autofocus: true),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'typed');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('prompt'), findsNothing);
  });

  testWidgets('Escape keeps a dialog whose PopScope refuses the pop', (
    tester,
  ) async {
    await pumpApp(
      tester,
      open: (context) => showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (context) => PopScope(
          canPop: false,
          child: const AlertDialog(title: Text('busy dialog')),
        ),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('busy dialog'), findsOneWidget);
  });

  testWidgets('Escape leaves the main screen alone', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        builder: (context, child) => DialogEscapeScope(
          navigatorKey: navigatorKey,
          child: child ?? const SizedBox.shrink(),
        ),
        home: const Scaffold(body: Center(child: Text('browser'))),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('browser'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
