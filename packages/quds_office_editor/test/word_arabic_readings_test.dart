import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

const _nominative = {
  'diac': 'النُّبُوَّةُ',
  'lex': 'نُبُوَّة',
  'root': 'ن.ب.و',
  'pos': 'noun',
  'cas': 'n',
};

const _genitive = {
  'diac': 'النُّبُوَّةِ',
  'lex': 'نُبُوَّة',
  'root': 'ن.ب.و',
  'pos': 'noun',
  'cas': 'g',
};

class _Morphology implements ArabicContextMorphology {
  _Morphology({this.canDisambiguate = true, this.isAvailable = true});

  @override
  final bool isAvailable;

  @override
  final bool canDisambiguate;

  List<List<String>>? sentences;
  List<String>? words;
  int wordLookups = 0;

  @override
  Future<Map<String, List<ArabicAnalysis>>> analyzeWords(
    Iterable<String> words,
  ) async {
    wordLookups++;
    this.words = words.toList();
    return {
      for (final word in words) word: [_nominative, _genitive],
    };
  }

  @override
  Future<List<List<ArabicContextReading>>> disambiguate(
    List<List<String>> sentences,
  ) async {
    this.sentences = sentences;
    return [
      [
        ArabicContextReading.none,
        ArabicContextReading([_nominative, _genitive], [.2, .8], [1, 0]),
        ArabicContextReading.none,
      ],
    ];
  }
}

void main() {
  for (final (ranked, available) in [
    (true, true),
    (false, true),
    (false, false),
  ]) {
    testWidgets(
      'Arabic context menu with ranked=$ranked and installed=$available',
      (tester) async {
        const text = 'في النبوة.';
        final morphology = _Morphology(
          canDisambiguate: ranked,
          isAvailable: available,
        );
        final controller = WordEditorController(
          document: WmlDocument.empty(text: text),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: QudsWordEditor(
                controller: controller,
                enableLiveProofing: false,
                arabicMorphology: () => morphology,
              ),
            ),
          ),
        );
        final canvas = tester.widget<WordCanvas>(find.byType(WordCanvas));
        canvas.onContextMenu!(
          OfficeContextHit(
            kind: OfficeContextKind.document,
            globalPosition: const Offset(160, 120),
            paragraph: controller.document.paragraphs.first,
            proofingOffset: 4,
          ),
        );
        await tester.pumpAndSettle();
        final action = find.text('Arabic word analysis…');
        await tester.ensureVisible(action);
        await tester.tap(action);
        await tester.pumpAndSettle();
        expect(find.text('Arabic word analysis'), findsOneWidget);
        if (available) {
          expect(find.text('ن ب و'), findsWidgets);
          final genitive = tester.getTopLeft(find.text('النُّبُوَّةِ'));
          final nominative = tester.getTopLeft(find.text('النُّبُوَّةُ'));
          if (ranked) {
            expect(morphology.sentences, [
              ['في', 'النبوة', '.'],
            ]);
            expect(morphology.words, isNull);
            expect(genitive.dy, lessThan(nominative.dy));
          } else {
            expect(morphology.words, ['النبوة']);
            expect(morphology.sentences, isNull);
            expect(nominative.dy, lessThan(genitive.dy));
            await tester.tap(find.text('Classical Arabic'));
            await tester.pumpAndSettle();
            expect(
              tester.getTopLeft(find.text('النُّبُوَّةِ')).dy,
              lessThan(tester.getTopLeft(find.text('النُّبُوَّةُ')).dy),
            );
            expect(morphology.wordLookups, 1);
            expect(find.textContaining('prophethood / prophecy'), findsWidgets);
          }
        } else {
          expect(
            find.textContaining('Download the Arabic morphology database'),
            findsOneWidget,
          );
          expect(morphology.words, isNull);
          expect(morphology.sentences, isNull);
        }
        expect(controller.document.paragraphs.first.text, text);
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      },
    );
  }
}
