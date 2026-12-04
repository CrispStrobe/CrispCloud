import 'dart:convert';
import 'dart:typed_data';

import 'package:crisp_cloud/l10n/app_localizations.dart';
import 'package:crisp_cloud/services/email_message_service.dart';
import 'package:crisp_cloud/widgets/email_message_view.dart';
import 'package:crisp_link_safety_flutter/crisp_link_safety_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The controller's initial filesystem read runs in runAsync; continuations on
// its cached future can outlive the gesture's fake-async microtask queue.
Future<void> settleLinkTap(WidgetTester tester) async {
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'shows message and opens original attachment bytes through host',
    (tester) async {
      final attachment = EmailAttachment(
        name: 'hello.txt',
        contentType: 'text/plain',
        bytes: Uint8List.fromList([72, 105]),
      );
      EmailAttachment? opened;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: EmailMessageView(
              message: EmailMessageDocument(
                subject: 'Project note',
                from: 'author@example.test',
                to: 'reader@example.test',
                cc: '',
                bcc: '',
                date: '12 Nov 2026',
                plainText: 'Message contents',
                safeHtml: null,
                attachments: [attachment],
                warnings: const [],
              ),
              onOpenAttachment: (value) => opened = value,
            ),
          ),
        ),
      );
      expect(find.text('Project note'), findsOneWidget);
      expect(find.text('author@example.test'), findsOneWidget);
      expect(find.text('Message contents'), findsOneWidget);
      await tester.tap(find.byTooltip('Open attachment'));
      expect(opened, same(attachment));
    },
  );

  testWidgets('German labels and formatting-only HTML work without images', (
    tester,
  ) async {
    final message = parseEmailMessage(
      Uint8List.fromList(
        utf8.encode(
          'Subject: Beispiel\nFrom: sender@example.test\nContent-Type: text/html; charset=utf-8\n\n'
          '<p>Hello <strong>world</strong></p><img src="https://tracker.test/pixel">',
        ),
      ),
      'html.eml',
    );
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('de'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(body: EmailMessageView(message: message)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Von'), findsOneWidget);
    expect(find.text('Formatiert'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    await tester.tap(find.text('Text'));
    await tester.pump();
    expect(find.text('Hello world'), findsOneWidget);
  });

  testWidgets(
    'email link tap warns locally and only an override opens the target',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.runAsync(() => LinkSafetyController.instance.load());
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      final opened = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        opened.add((call.arguments as Map)['url'] as String);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final message = parseEmailMessage(
        Uint8List.fromList(
          utf8.encode(
            'Subject: Link\nContent-Type: text/html\n\n'
            '<p><a href="https://actual.example/access?token=private">'
            '<b>https://display.example</b></a></p>'
            '<img src="https://pixel.example/track">',
          ),
        ),
        'link.eml',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: EmailMessageView(message: message)),
        ),
      );
      await tester.pumpAndSettle();
      expect(opened, isEmpty);
      expect(find.byType(Image), findsNothing);
      final label = find.text('https://display.example', findRichText: true);
      Future<void> clickLink() async {
        await tester.ensureVisible(label);
        await tester.tapOnText(
          find.textRange.ofSubstring('https://display.example'),
        );
        await settleLinkTap(tester);
      }

      await clickLink();
      expect(find.text('Check this link'), findsOneWidget);
      expect(find.text('actual.example'), findsOneWidget);
      expect(opened, isEmpty);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(opened, isEmpty);
      await clickLink();
      await tester.tap(find.text('Open anyway'));
      await settleLinkTap(tester);
      expect(opened, ['https://actual.example/access?token=private']);
    },
  );

  testWidgets(
    'plain-text mail opens the selected URL with balanced parentheses',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.runAsync(() => LinkSafetyController.instance.load());
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      final opened = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        opened.add((call.arguments as Map)['url'] as String);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      const text = '(https://docs.example/wiki/Link_(guide)).';
      final message = parseEmailMessage(
        Uint8List.fromList(utf8.encode('Subject: Link\n\n$text')),
        'plain.eml',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: EmailMessageView(message: message)),
        ),
      );
      final label = find.text(text, findRichText: true);
      await tester.ensureVisible(label);
      await tester.tapOnText(
        find.textRange.ofSubstring('https://docs.example'),
      );
      await settleLinkTap(tester);
      expect(opened, ['https://docs.example/wiki/Link_(guide)']);
    },
  );
}
