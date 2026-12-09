import 'package:crisp_cloud/widgets/dialog_text_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('dialog-owned text controller survives route teardown', (
    tester,
  ) async {
    String? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () async {
              result = await showDialog<String>(
                context: context,
                builder: (_) => DialogTextController(
                  initialText: 'old',
                  selectAll: true,
                  builder: (context, controller) => AlertDialog(
                    content: TextField(
                      controller: controller,
                      autofocus: true,
                    ),
                    actions: [
                      FilledButton(
                        onPressed: () =>
                            Navigator.pop(context, controller.text),
                        child: const Text('Apply'),
                      ),
                    ],
                  ),
                ),
              );
            },
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'new value');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();

    expect(result, 'new value');
    expect(tester.takeException(), isNull);
  });
}
