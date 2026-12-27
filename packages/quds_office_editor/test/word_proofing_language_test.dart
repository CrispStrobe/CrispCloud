import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';
import 'package:quds_office_editor/src/l10n/office_german.dart';
import 'package:quds_office_editor/src/l10n/office_language.dart';
import 'package:quds_office_editor/src/l10n/office_proofing_text.dart';

import 'support/thesaurus_fixture.dart';

class _DialogProvider extends OfficeProofingProvider {
  @override
  String get id => 'dialog-test';

  @override
  bool supportsLanguage(String language) => true;

  @override
  Future<OfficeProofingResult> check(OfficeProofingRequest request) async {
    final int start = request.text.indexOf('Feler');
    return OfficeProofingResult(
      request: request,
      providerId: id,
      status: OfficeProofingStatus.success,
      findings: <OfficeProofingFinding>[
        if (start >= 0)
          OfficeProofingFinding.forRequest(
            request,
            providerId: id,
            start: start,
            end: start + 'Feler'.length,
            ruleId: 'test-spelling',
            message: 'Check this spelling.',
            category: OfficeProofingCategory.spelling,
            replacements: const <String>['Fehler'],
          ),
      ],
    );
  }
}

const _german = OfficeSurfaceConfig(strings: OfficeStrings.german);
const _arabic = OfficeSurfaceConfig(
  strings: OfficeStrings.arabic,
  textDirection: TextDirection.rtl,
);

Future<WordEditorController> _open(
  WidgetTester tester,
  OfficeSurfaceConfig config,
  String text,
  Future<void> Function(BuildContext context, WordEditorController word) show,
) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(360, 640);
  addTearDown(tester.view.reset);
  final word = WordEditorController(
    document: WmlDocument.empty(text: text)..proofingLanguage = 'en-US',
    config: config,
  );
  addTearDown(word.dispose);
  word.proofing.configure(
    OfficeProofingService(providers: [_DialogProvider()]),
  );
  word.caret
    ..selectionAnchor = 0
    ..logicalIndex = 4;
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => show(context, word),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return word;
}

/// English labels that are still shown.
List<String> _english(WidgetTester tester) => [
  for (final text in tester.widgetList<Text>(find.byType(Text)))
    if (officeGerman[text.data] case final german? when german != text.data)
      text.data!,
];

void main() {
  for (final (config, title, status) in [
    (_german, 'Rechtschreibung und Grammatik', '1 von 1 Absatz geprüft'),
    (_arabic, 'الإملاء والنحو', 'دُقِّق 1 من فقرة واحدة'),
  ]) {
    testWidgets('the proofing dialog on a phone: $title', (tester) async {
      await _open(
        tester,
        config,
        'Ein Feler.',
        (context, word) => showWordProofingDialog(context, controller: word),
      );
      expect(find.text(title), findsOneWidget);
      expect(find.textContaining(status), findsWidgets);
      expect(_english(tester), isEmpty);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
      await tester.pumpAndSettle();
      expect(_english(tester), isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  for (final (config, title, meanings) in [
    (_german, 'Thesaurus', RegExp(r'^\d+ Bedeutung')),
    (_arabic, 'المكنز', RegExp(r'^المعاني: \d+')),
  ]) {
    testWidgets('the thesaurus on a phone: $title', (tester) async {
      await _open(
        tester,
        config,
        'bank',
        (context, word) => showWordThesaurusDialog(
          context,
          controller: word,
          service: testThesaurusService(),
        ),
      );
      expect(find.text(title), findsOneWidget);
      expect(find.textContaining(meanings), findsWidgets);
      expect(_english(tester), isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  test('places in a document', () {
    const story = 'First-page header · section 2';
    expect(officeStory(story, OfficeUiLanguage.english), story);
    expect(
      officeStory(story, OfficeUiLanguage.german),
      'Kopfzeile der ersten Seite · Abschnitt 2',
    );
    expect(officeStory('Footnote 3', OfficeUiLanguage.german), 'Fußnote 3');
    expect(officeStory('Body', OfficeUiLanguage.arabic), 'المتن');
    expect(officeStory('Something', OfficeUiLanguage.german), 'Something');
  });

  test('the status of a pass', () {
    expect(
      WordProofingSummary(scheduled: true).messageFor(_german),
      'Warten auf eine Eingabepause …',
    );
    expect(
      const WordProofingStatus(
        phase: WordProofingPhase.checking,
        message: 'Checking document…',
      ).messageFor(_german),
      'Dokument wird geprüft …',
    );
    expect(
      WordProofingSummary(
        hasResults: true,
        paragraphCount: 3,
        checkedParagraphCount: 2,
        skippedContentCount: 2,
      ).messageFor(_german),
      '2 von 3 Absätzen geprüft; 2 Bereiche ausgenommen. Kein prüfbarer Text.',
    );
  });
}
