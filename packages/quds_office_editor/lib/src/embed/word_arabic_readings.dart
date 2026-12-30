import 'package:flutter/material.dart';
import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/office_language.dart';

/// The token and its original sentence, captured before the menu takes focus.
final class WordArabicReadingTarget {
  const WordArabicReadingTarget(this.sentence, this.index);

  final List<String> sentence;
  final int index;

  String get word => sentence[index];

  static WordArabicReadingTarget? at(String text, int offset) {
    for (final sentence in arabicContextSentences(text)) {
      final index = sentence.indexWhere(
        (token) =>
            token.start <= offset &&
            offset <= token.end &&
            _arabicLetter.hasMatch(token.text),
      );
      if (index >= 0) {
        return WordArabicReadingTarget([
          for (final token in sentence) token.text,
        ], index);
      }
    }
    return null;
  }

  static final _arabicLetter = RegExp(r'^[ء-غف-يٱ-ۓ]');
}

String wordArabicReadingsLabel(OfficeUiLanguage language) =>
    language.label('Arabic word analysis', 'التحليل الصرفي');

Future<void> showWordArabicReadings(
  BuildContext context, {
  required ArabicMorphology morphology,
  required WordArabicReadingTarget target,
  required OfficeUiLanguage language,
}) {
  final reading = morphology.isAvailable ? _read(morphology, target) : null;
  var classical = false;

  Widget arabic(String value, {double size = 22}) => Text(
    value,
    textDirection: TextDirection.rtl,
    style: TextStyle(
      fontSize: size,
      fontFamily: 'Noto Naskh Arabic',
      package: 'quds_office_editor',
    ),
  );

  return showDialog<void>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: Text(wordArabicReadingsLabel(language)),
        content: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: arabic(target.word, size: 28),
              ),
              const SizedBox(height: 8),
              if (reading == null)
                Text(
                  language.label(
                    'Download the Arabic morphology database in Dictionaries.',
                    'نزّل قاعدة بيانات الصرف العربي من القواميس.',
                  ),
                )
              else
                Flexible(
                  child: FutureBuilder<_ReadingOrders>(
                    future: reading,
                    builder: (context, snapshot) {
                      if (snapshot.hasError) {
                        return Text(
                          language.label(
                            'Arabic analysis could not be loaded.',
                            'تعذر تحميل التحليل الصرفي.',
                          ),
                        );
                      }
                      final result = snapshot.data;
                      if (result == null) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      final readings = classical
                          ? result.classical
                          : result.original;
                      if (readings.isEmpty) {
                        return Text(
                          language.label(
                            'CAMeL Morph found no readings for this word.',
                            'لم يعثر CAMeL Morph على قراءات لهذه الكلمة.',
                          ),
                        );
                      }
                      return Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SwitchListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              language.label(
                                'Classical Arabic',
                                'العربية التراثية',
                              ),
                            ),
                            value: classical,
                            onChanged: (value) =>
                                setState(() => classical = value),
                          ),
                          Text(
                            classical
                                ? language.label(
                                    'CAMeL Morph · Ranked by spelling and grammatical cues',
                                    'CAMeL Morph · ترتيب وفق القرائن الإملائية والنحوية',
                                  )
                                : result.contextual
                                ? language.label(
                                    'CAMeL Morph · Ranked by a modern Arabic context model',
                                    'CAMeL Morph · ترتيب وفق نموذج سياقي للعربية المعاصرة',
                                  )
                                : language.label(
                                    'CAMeL Morph · Unranked analyses',
                                    'CAMeL Morph · تحليلات بلا ترتيب',
                                  ),
                          ),
                          const SizedBox(height: 8),
                          Flexible(
                            child: ListView.builder(
                              shrinkWrap: true,
                              itemCount: readings.length,
                              itemBuilder: (context, index) {
                                final reading = readings[index];
                                final lemma = reading['lex'];
                                final gloss = classical && lemma != null
                                    ? classicalArabicGloss(lemma)
                                    : null;
                                final form =
                                    reading['diac'] ?? lemma ?? target.word;
                                final root = reading['root']?.replaceAll(
                                  '.',
                                  ' ',
                                );
                                final rootQuery = root?.replaceAll(' ', '');
                                final grammar = [
                                  if (reading['pos'] case final pos?)
                                    _partOfSpeech(pos, language),
                                  if (reading['cas'] == 'n')
                                    language.label('Nominative', 'مرفوع'),
                                  if (reading['cas'] == 'a')
                                    language.label('Accusative', 'منصوب'),
                                  if (reading['cas'] == 'g')
                                    language.label('Genitive', 'مجرور'),
                                ].join(' · ');
                                return Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 6,
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      arabic(form),
                                      if (lemma != null && lemma != form)
                                        arabic(lemma, size: 19),
                                      if (root != null)
                                        Wrap(
                                          spacing: 8,
                                          crossAxisAlignment:
                                              WrapCrossAlignment.center,
                                          children: [
                                            Text(
                                              language.label('Root', 'الجذر'),
                                            ),
                                            arabic(root, size: 19),
                                            if (rootQuery != null &&
                                                _dictionaryRoot.hasMatch(
                                                  rootQuery,
                                                ))
                                              IconButton(
                                                tooltip: language.label(
                                                  'Look up root in Lisān al-ʿArab',
                                                  'ابحث عن الجذر في لسان العرب',
                                                ),
                                                onPressed: () => launchUrl(
                                                  Uri.https(
                                                    'arabiclexicon.hawramani.com',
                                                    '/$rootQuery/',
                                                  ),
                                                  mode: LaunchMode
                                                      .externalApplication,
                                                ),
                                                icon: const Icon(
                                                  Icons.open_in_new,
                                                  size: 16,
                                                ),
                                              ),
                                          ],
                                        ),
                                      if (grammar.isNotEmpty) Text(grammar),
                                      if (gloss != null)
                                        Text(
                                          language.label(
                                            'English gloss ($gloss)',
                                            'المعنى بالإنجليزية ($gloss)',
                                          ),
                                        ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(MaterialLocalizations.of(context).closeButtonLabel),
          ),
        ],
      ),
    ),
  );
}

typedef _ReadingOrders = ({
  List<ArabicAnalysis> original,
  List<ArabicAnalysis> classical,
  bool contextual,
});

Future<_ReadingOrders> _read(
  ArabicMorphology morphology,
  WordArabicReadingTarget target,
) async {
  final result = await lookupArabicWord(
    morphology,
    target.word,
    sentence: target.sentence,
    index: target.index,
  );
  final analyses = result.analyses;
  final ranks = result.ranked?.ranks;
  final order = List.generate(analyses.length, (index) => index);
  if (ranks != null) {
    order.sort((a, b) {
      final rank = ranks[a].compareTo(ranks[b]);
      return rank == 0 ? a.compareTo(b) : rank;
    });
  }
  final classical = rankClassicalArabic(
    target.word,
    analyses,
    nativeRanks: ranks,
    previousWord: target.index > 0 ? target.sentence[target.index - 1] : null,
    previousAnalyses: result.previous?.analyses ?? const [],
    previousNativeRanks: result.previous?.ranks,
  );
  return (
    original: _displayReadings(order.map((i) => analyses[i])),
    classical: _displayReadings(classical.map((i) => analyses[i])),
    contextual: ranks != null,
  );
}

List<ArabicAnalysis> _displayReadings(Iterable<ArabicAnalysis> analyses) {
  final readings =
      <(String?, String?, String?, String?, String?), ArabicAnalysis>{};
  for (final analysis in analyses) {
    final reading = {
      for (final key in const ['diac', 'lex', 'root', 'pos', 'cas'])
        if (analysis[key] case final value?
            when value.isNotEmpty && value != 'na')
          key: value,
    };
    if (reading.isEmpty) continue;
    final identity = (
      reading['diac'],
      reading['lex'],
      reading['root'],
      reading['pos'],
      reading['cas'],
    );
    readings.putIfAbsent(identity, () => reading);
  }
  return readings.values.toList();
}

final _dictionaryRoot = RegExp(r'^[ء-غف-ي]{3,5}$');

String _partOfSpeech(String code, OfficeUiLanguage language) => switch (code) {
  'noun' => language.label('Noun', 'اسم'),
  'noun_prop' => language.label('Proper noun', 'اسم علم'),
  'noun_num' => language.label('Numeral', 'عدد'),
  'verb' => language.label('Verb', 'فعل'),
  'adj' => language.label('Adjective', 'صفة'),
  'adv' => language.label('Adverb', 'ظرف'),
  'pron' => language.label('Pronoun', 'ضمير'),
  'prep' => language.label('Preposition', 'حرف جر'),
  'conj' => language.label('Conjunction', 'حرف عطف'),
  'part' => language.label('Particle', 'حرف'),
  _ => code,
};
