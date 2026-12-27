import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';
import 'package:quds_office_editor/src/embed/word_zotero_composer.dart';
import 'package:quds_office_editor/src/embed/word_zotero_strings.dart';

final _literals = RegExp(r"'((?:[^'\\]|\\.)*)'");

/// Every text that [source] passes to `zt` or `zoteroText`, or throws to be
/// shown.
Iterable<String> _texts(String source) sync* {
  for (final call in RegExp(
    r'\b(?:zt|zoteroText|FormatException|StateError|UnsupportedError)\('
    r'\s*(?:context,\s*)?',
  ).allMatches(source)) {
    final rest = RegExp(
      r"(?:'(?:[^'\\]|\\.)*'\s*)+",
    ).matchAsPrefix(source, call.end);
    if (rest == null) continue;
    yield _literals
        .allMatches(rest[0]!)
        .map((match) => match[1]!)
        .join()
        .replaceAll(r"\'", "'");
  }
}

/// Lets the widgets of Material run in any language.
class _AnyLanguage extends LocalizationsDelegate<MaterialLocalizations> {
  const _AnyLanguage();

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<MaterialLocalizations> load(Locale locale) =>
      DefaultMaterialLocalizations.load(const Locale('en'));

  @override
  bool shouldReload(_AnyLanguage old) => false;
}

final _csl = jsonEncode([
  {
    'id': 'a',
    'type': 'book',
    'title': 'Tashkīl',
    'author': [
      {'family': 'Hassan', 'given': 'Amal'},
    ],
    'issued': {
      'date-parts': [
        [2024],
      ],
    },
  },
]);

Future<void> _pump(
  WidgetTester tester,
  String language,
  void Function(BuildContext context) open,
) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(360, 640);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => Localizations.override(
        context: context,
        locale: Locale(language),
        delegates: const [_AnyLanguage()],
        child: Directionality(
          textDirection: language == 'ar'
              ? TextDirection.rtl
              : TextDirection.ltr,
          child: child!,
        ),
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => open(context),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

/// Texts on the screen that are still the English ones.
List<String> _english(WidgetTester tester, String language) => [
  for (final text in tester.widgetList<Text>(find.byType(Text)))
    if (zoteroTranslations[text.data] case final known?)
      if ((language == 'de' ? known.$1 : known.$2) != text.data) text.data!,
];

void main() {
  test('every text about Zotero is there in German and Arabic', () {
    final missing = <String>{
      for (final file in Directory('lib/src/embed').listSync())
        if (file is File &&
            file.path.contains('word_zotero_') &&
            !file.path.endsWith('word_zotero_strings.dart'))
          for (final text in _texts(file.readAsStringSync()))
            if (!zoteroTranslations.containsKey(text)) text,
    };
    expect(missing, isEmpty);
  });

  test('a translation has the places for values that the English has', () {
    int places(String text) => '{}'.allMatches(text).length;
    for (final MapEntry(key: english, value: (german, arabic))
        in zoteroTranslations.entries) {
      expect(places(german), places(english), reason: english);
      expect(places(arabic), places(english), reason: english);
    }
  });

  test('a name in an Arabic sentence keeps its direction', () {
    expect(
      zoteroTextIn(const Locale('ar'), 'Copy {}', ['DOI']),
      'نسخ \u2068DOI\u2069',
    );
    expect(
      zoteroTextIn(const Locale('de'), 'Copy {}', ['DOI']),
      'DOI kopieren',
    );
    expect(zoteroTextIn(const Locale('fr'), 'Copy {}', ['DOI']), 'Copy DOI');
    expect(zoteroTextIn(null, 'Unknown {} here', [3]), 'Unknown 3 here');
  });

  for (final (language, locale) in [
    ('de', 'de-DE'),
    ('ar', 'ar'),
    ('en', 'en-US'),
  ]) {
    testWidgets('citations begin in the language of the user: $language', (
      tester,
    ) async {
      final controller = WordEditorController(
        document: WmlDocument.empty(text: 'Text'),
      );
      addTearDown(controller.dispose);
      final session = ZoteroSession();
      final chosen = ZoteroSession()..locale = 'fr-FR';
      for (final each in [session, chosen]) {
        await _pump(
          tester,
          language,
          (context) => showWordZoteroDialog(
            context,
            controller: controller,
            session: each,
          ),
        );
        Navigator.of(tester.element(find.byType(TabBar))).pop();
        await tester.pumpAndSettle();
      }
      expect(session.locale, locale);
      expect(chosen.locale, 'fr-FR');
    });
  }

  for (final (language, title) in [
    ('de', 'Quellen aus Zotero'),
    ('ar', 'مراجع Zotero'),
  ]) {
    for (final tab in WordZoteroTab.values) {
      testWidgets('the workspace fits a phone in $language: ${tab.name}', (
        tester,
      ) async {
        final controller = WordEditorController(
          document: WmlDocument.empty(text: 'Text'),
        );
        addTearDown(controller.dispose);
        await _pump(
          tester,
          language,
          (context) => showWordZoteroDialog(
            context,
            controller: controller,
            initialTab: tab,
          ),
        );
        expect(find.text(title), findsWidgets);
        expect(_english(tester, language), isEmpty);
      });
    }

    testWidgets('the composer fits a phone in $language', (tester) async {
      await _pump(
        tester,
        language,
        (context) => showDialog<void>(
          context: context,
          builder: (_) =>
              ZoteroCitationComposer(items: zoteroImportCslJson(_csl)),
        ),
      );
      expect(
        find.text(zoteroTranslations['Insert Zotero citation']!.$1),
        language == 'de' ? findsOneWidget : findsNothing,
      );
      expect(_english(tester, language), isEmpty);
    });
  }
}
