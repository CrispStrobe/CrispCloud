import 'package:crisp_cloud/widgets/office_html_widget_factory.dart';
import 'package:crisp_cloud/widgets/preview_web_link.dart';
import 'package:crisp_link_safety_flutter/crisp_link_safety_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Future<void> settleTap(WidgetTester tester) async {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
  }

  Future<List<String>> captureLaunches(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(() => LinkSafetyController.instance.load());
    final opened = <String>[];
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      opened.add((call.arguments as Map)['url'] as String);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    return opened;
  }

  for (final office in [false, true]) {
    testWidgets(
      'checks the selected ${office ? "Office" : "HTML"} anchor label',
      (tester) async {
        final opened = await captureLaunches(tester);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => HtmlWidget(
                  '<p><a href="https://actual.example/path">first</a></p>'
                  '<p><a href="https://actual.example/path"><b>https://other.example</b></a></p>',
                  factoryBuilder: () => office
                      ? OfficeHtmlWidgetFactory(context)
                      : PreviewHtmlWidgetFactory(context),
                  onTapUrl: (_) => true,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tapOnText(
          find.textRange.ofSubstring('https://other.example'),
        );
        await settleTap(tester);
        expect(find.text('Check this link'), findsOneWidget);
        expect(opened, isEmpty);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        await tester.tapOnText(find.textRange.ofSubstring('first'));
        await settleTap(tester);
        expect(opened, ['https://actual.example/path']);
      },
    );
  }

  testWidgets(
    'PDF URI review consumes cancellation and preserves external schemes',
    (tester) async {
      final opened = await captureLaunches(tester);
      // The dart-pdf viewer passes a Uri, and the CrispOffice backend passes the
      // original string. Both call this host adapter.
      late Future<bool> Function(Uri) launch;
      late void Function(String) officeLaunch;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) {
                launch = (uri) => openPdfLink(context, uri.toString());
                officeLaunch = (raw) => openPdfLink(context, raw);
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      final handled = launch(Uri.parse('https://192.0.2.1/manual'));
      await settleTap(tester);
      expect(find.text('Check this link'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await settleTap(tester);
      expect(await handled, isTrue);
      expect(opened, isEmpty);
      officeLaunch('https://docs.example/page');
      await settleTap(tester);
      expect(opened, ['https://docs.example/page']);
      expect(await launch(Uri.parse('file:///tmp/example')), isFalse);
      expect(await launch(Uri.parse('mailto:reader@example.test')), isTrue);
      expect(opened, [
        'https://docs.example/page',
        'mailto:reader@example.test',
      ]);
    },
  );
}
