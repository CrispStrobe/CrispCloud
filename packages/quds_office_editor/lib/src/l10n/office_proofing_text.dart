import '../proofing/word_proofing.dart';
import 'office_language.dart';
import 'office_plural.dart';
import 'package:quds_office_engine/quds_office_engine.dart'
    show OfficeProofingStatus;

/// What a proofing pass covered and found, in [language].
String officeProofingSummary(
  WordProofingSummary summary,
  OfficeUiLanguage language,
) {
  final p = language.phrase;
  if (summary.checking) {
    return p(
      'Checking document…',
      'Dokument wird geprüft …',
      'جارٍ تدقيق المستند…',
    );
  }
  if (summary.scheduled) {
    return p(
      'Waiting for a pause in typing…',
      'Warten auf eine Eingabepause …',
      'في انتظار توقف قصير عن الكتابة…',
    );
  }
  if (!summary.hasResults) {
    return p(
      'Document has not been checked.',
      'Das Dokument wurde noch nicht geprüft.',
      'لم يُدقَّق المستند بعد.',
    );
  }
  var hasSupportedResults = false;
  Set<String>? problems;
  for (final report in summary.reports) {
    for (final result in report.results) {
      if (result.status == OfficeProofingStatus.unsupported) continue;
      hasSupportedResults = true;
      if (result.status != OfficeProofingStatus.success) {
        (problems ??= {}).add(
          result.message ??
              '${result.providerId}: ${language.isEnglish ? result.status.name : officeProofingOutcome(result.status, language)}',
        );
      }
    }
  }
  final skipped = summary.skippedContentCount;
  final checked = summary.checkedParagraphCount;
  final covered = officeProofingCoverage(
    checked,
    summary.paragraphCount,
    language,
  );
  final coverage = skipped == 0
      ? covered
      : p(
          '$covered; ${officeCount(skipped, 'excluded or unsupported content range')}',
          '$covered; ${skipped == 1 ? '1 Bereich' : '$skipped Bereiche'} ausgenommen',
          '$covered؛ أجزاء مستثناة: $skipped',
        );
  if (summary.reports.isEmpty) {
    return p(
      '$coverage. No checkable text.',
      '$coverage. Kein prüfbarer Text.',
      '$coverage. لا نص قابلًا للتدقيق.',
    );
  }
  if (!hasSupportedResults) {
    final checkedLanguage = summary.reports.first.request.language;
    return p(
      '$coverage. No configured checker supports $checkedLanguage.',
      '$coverage. Kein eingerichtetes Prüfwerkzeug kann $checkedLanguage.',
      '$coverage. لا يدعم أي مدقق معدّ اللغة $checkedLanguage.',
    );
  }
  if (problems != null) return '$coverage. ${problems.join(' ')}';
  final count = summary.issues.length;
  final findings = officeFindings(
    count,
    arabic: language.isArabic,
    german: language.isGerman,
  );
  if (summary.manualProvidersSkipped) {
    return p(
      '$coverage. $findings; choose Check document to include the manual grammar check.',
      '$coverage. $findings. „Dokument prüfen“ nimmt auch die Grammatikprüfung hinzu, die nur auf Wunsch läuft.',
      '$coverage. $findings؛ اختر «تدقيق المستند» لتشمل التدقيق النحوي اليدوي.',
    );
  }
  if (!summary.complete) {
    return p(
      '$coverage. $findings; coverage is incomplete.',
      '$coverage. $findings. Es ist noch nicht alles geprüft.',
      '$coverage. $findings؛ التغطية غير مكتملة.',
    );
  }
  return count == 0
      ? p(
          '$coverage. No issues found by the configured providers.',
          '$coverage. Die eingerichteten Prüfwerkzeuge haben keine Hinweise gefunden.',
          '$coverage. لم يجد المدققون المعدّون أي ملاحظات.',
        )
      : p(
          '$coverage. $findings to review.',
          '$coverage. $findings.',
          '$coverage. $findings للمراجعة.',
        );
}

/// "2 of 3 paragraphs checked" in [language].
String officeProofingCoverage(
  int checked,
  int count,
  OfficeUiLanguage language,
) => language.phrase(
  '$checked of ${officeParagraphs(count)} checked',
  '$checked von $count ${count == 1 ? 'Absatz' : 'Absätzen'} geprüft',
  'دُقِّق $checked من ${officeParagraphs(count, arabic: true)}',
);

/// How a checker ended, in [language].
String officeProofingOutcome(
  OfficeProofingStatus status,
  OfficeUiLanguage language,
) => switch (status) {
  OfficeProofingStatus.success => language.phrase(
    'Checked',
    'Geprüft',
    'تم التدقيق',
  ),
  OfficeProofingStatus.unsupported => language.phrase(
    'Unsupported language',
    'Sprache nicht unterstützt',
    'لغة غير مدعومة',
  ),
  OfficeProofingStatus.unavailable => language.phrase(
    'Unavailable',
    'Nicht verfügbar',
    'غير متاح',
  ),
  OfficeProofingStatus.failed => language.phrase(
    'Check failed',
    'Prüfung fehlgeschlagen',
    'فشل التدقيق',
  ),
};

final _numberedStory = RegExp(r'^(section|Footnote|Endnote|Comment) (.+)$');

/// A place in a document such as `First-page header · section 2`, in
/// [language].
String officeStory(String story, OfficeUiLanguage language) {
  if (language.isEnglish) return story;
  final p = language.phrase;
  return [
    for (final part in story.split(' · '))
      if (_numberedStory.firstMatch(part) case final match?)
        switch (match[1]) {
          'section' => p(part, 'Abschnitt ${match[2]}', 'المقطع ${match[2]}'),
          'Footnote' => p(part, 'Fußnote ${match[2]}', 'حاشية ${match[2]}'),
          'Endnote' => p(
            part,
            'Endnote ${match[2]}',
            'حاشية ختامية ${match[2]}',
          ),
          _ => p(part, 'Kommentar ${match[2]}', 'تعليق ${match[2]}'),
        }
      else
        switch (part) {
          'Body' => p(part, 'Haupttext', 'المتن'),
          'Header' => p(part, 'Kopfzeile', 'رأس الصفحة'),
          'Footer' => p(part, 'Fußzeile', 'تذييل الصفحة'),
          'First-page header' => p(
            part,
            'Kopfzeile der ersten Seite',
            'رأس الصفحة الأولى',
          ),
          'First-page footer' => p(
            part,
            'Fußzeile der ersten Seite',
            'تذييل الصفحة الأولى',
          ),
          'Even-page header' => p(
            part,
            'Kopfzeile gerader Seiten',
            'رأس الصفحات الزوجية',
          ),
          'Even-page footer' => p(
            part,
            'Fußzeile gerader Seiten',
            'تذييل الصفحات الزوجية',
          ),
          _ => part,
        },
  ].join(' · ');
}
