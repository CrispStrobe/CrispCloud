import 'package:flutter/widgets.dart';

/// [text] in the language that [context] is shown in, with [values] in place of
/// its `{}`. English where there is no translation.
String zoteroText(
  BuildContext context,
  String text, [
  List<Object> values = const [],
]) => zoteroTextIn(Localizations.maybeLocaleOf(context), text, values);

/// [zoteroText] for a known [locale].
String zoteroTextIn(
  Locale? locale,
  String text, [
  List<Object> values = const [],
]) {
  final known = zoteroTranslations[text];
  final arabic = locale?.languageCode == 'ar';
  final parts = switch (locale?.languageCode) {
    'de' => known?.$1 ?? text,
    'ar' => known?.$2 ?? text,
    _ => text,
  }.split('{}');
  return [
    for (final (index, part) in parts.indexed) ...[
      part,
      if (index < values.length)
        // A name keeps its own direction in an Arabic sentence.
        arabic && values[index] is! num
            ? '\u2068${values[index]}\u2069'
            : '${values[index]}',
    ],
  ].join();
}

/// A place such as `Body · section 1 · paragraph 2` in the language of
/// [context].
String zoteroLocationText(BuildContext context, String location) => [
  for (final part in location.split(' · '))
    if (_numbered.firstMatch(part) case final match?)
      zoteroText(context, '${match[1]} {}${match[3] ?? ''}', [match[2]!])
    else
      zoteroText(context, part),
].join(' · ');

final _numbered = RegExp(
  r'^(section|paragraph|Comment|Footnote \(source ID|Endnote \(source ID|'
  r'Footnote|Endnote) ([^()]+)(\))?$',
);

/// [zoteroText] in the state of a widget, also after it was removed.
extension ZoteroStateText<T extends StatefulWidget> on State<T> {
  /// See [zoteroText].
  String zt(String text, [List<Object> values = const []]) => zoteroTextIn(
    mounted ? Localizations.maybeLocaleOf(context) : null,
    text,
    values,
  );
}

/// German and Arabic by the English text. `{}` stands for a number or a name.
const zoteroTranslations = <String, (String, String)>{
  'Reconnect restored citations': (
    'Wiederhergestellte Zitate neu verknüpfen',
    'إعادة ربط الاستشهادات المستعادة',
  ),
  'Choose the ZIP used for restore. Only basic citations with matching original URIs can change.': (
    'Wählen Sie das zur Wiederherstellung verwendete ZIP. Nur einfache Zitate mit passender ursprünglicher URI können geändert werden.',
    'اختر الأرشيف المستخدم للاستعادة. لن تتغير إلا الاستشهادات البسيطة ذات المعرّفات الأصلية المطابقة.',
  ),
  'Choose original ZIP': ('Ursprüngliches ZIP wählen', 'اختيار الأرشيف الأصلي'),
  'Export the restored library to a new ZIP and choose it here.': (
    'Exportieren Sie die wiederhergestellte Bibliothek in ein neues ZIP und wählen Sie es hier aus.',
    'صدّر المكتبة المستعادة إلى أرشيف جديد واختره هنا.',
  ),
  'Choose restored ZIP': (
    'Wiederhergestelltes ZIP wählen',
    'اختيار الأرشيف المستعاد',
  ),
  'No complete basic citations matched both local libraries.': (
    'Keine vollständigen einfachen Zitate stimmen mit beiden lokalen Bibliotheken überein.',
    'لا توجد استشهادات بسيطة كاملة تطابق المكتبتين المحليتين.',
  ),
  'Choose exports from one original and one restored local library.': (
    'Wählen Sie Exporte aus je einer ursprünglichen und einer wiederhergestellten lokalen Bibliothek.',
    'اختر تصديرًا من مكتبة محلية أصلية وآخر من مكتبة مستعادة.',
  ),
  'Update {} citations from profile {} to {}? {} citations and all bibliographies will stay unchanged.': (
    '{} Zitate von Profil {} auf {} umstellen? {} Zitate und alle Literaturverzeichnisse bleiben unverändert.',
    'تحديث {} من الاستشهادات من الملف {} إلى {}؟ ستبقى {} من الاستشهادات وجميع قوائم المراجع دون تغيير.',
  ),
  'Reconnect': ('Neu verknüpfen', 'إعادة الربط'),
  'The citations changed. Reopen the dialog and try again.': (
    'Die Zitate wurden geändert. Öffnen Sie den Dialog erneut.',
    'تغيرت الاستشهادات. أعد فتح الحوار وحاول مجددًا.',
  ),
  'Manage Zotero libraries': (
    'Zotero-Bibliotheken verwalten',
    'إدارة مكتبات زوتيرو',
  ),
  'Browse': ('Durchsuchen', 'تصفح'),
  'Run': ('Ausführen', 'تنفيذ'),
  'Verify ZIP': ('ZIP prüfen', 'التحقق من ZIP'),
  'Compare ZIPs': ('ZIP-Dateien vergleichen', 'مقارنة ملفي ZIP'),
  'Export library': ('Bibliothek exportieren', 'تصدير المكتبة'),
  'Restore library': ('Bibliothek wiederherstellen', 'استعادة المكتبة'),
  'Managed library': ('Verwaltete Bibliothek', 'المكتبة المُدارة'),
  'Managed library (optional)': (
    'Verwaltete Bibliothek (optional)',
    'المكتبة المُدارة (اختياري)',
  ),
  'New library directory': ('Neuer Bibliotheksordner', 'مجلد مكتبة جديد'),
  'ZIP archive': ('ZIP-Archiv', 'أرشيف ZIP'),
  'New ZIP path': ('Pfad der neuen ZIP-Datei', 'مسار ملف ZIP الجديد'),
  'Second ZIP archive': ('Zweites ZIP-Archiv', 'أرشيف ZIP الثاني'),
  'Copy accessible linked files': (
    'Erreichbare verknüpfte Dateien kopieren',
    'نسخ الملفات المرتبطة المتاحة',
  ),
  'Use absolute paths.': ('Absolute Pfade verwenden.', 'استخدم مسارات مطلقة.'),
  'No changes.': ('Keine Änderungen.', 'لا تغييرات.'),
  '{} records, {} files, {} unresolved links.': (
    '{} Einträge, {} Dateien, {} nicht aufgelöste Links.',
    '{} سجلات، {} ملفات، {} روابط غير محلولة.',
  ),
  'Restore verified. Existing document citations still refer to the original library.': (
    'Wiederherstellung geprüft. Vorhandene Zitate verweisen weiterhin auf die ursprüngliche Bibliothek.',
    'تم التحقق من الاستعادة. لا تزال استشهادات المستند تشير إلى المكتبة الأصلية.',
  ),
  '{} changed citation IDs, {} added, {} missing.': (
    'Zitierkennungen: {} geändert, {} hinzugefügt, {} fehlen.',
    'معرّفات الاستشهاد: {} تغيّرت، {} أُضيفت، {} مفقودة.',
  ),
  'Load restored references': (
    'Wiederhergestellte Titel laden',
    'تحميل المراجع المستعادة',
  ),
  'Operation failed. Check the ZIP, library path and Zotero installation. New destinations must not exist.': (
    'Vorgang fehlgeschlagen. ZIP, Bibliothekspfad und Zotero-Installation prüfen. Neue Ziele dürfen noch nicht existieren.',
    'فشلت العملية. تحقق من الأرشيف ومسار المكتبة وتثبيت زوتيرو. يجب ألا تكون الوجهة الجديدة موجودة.',
  ),
  'embedded content': ('eingebettete Inhalte', 'محتوى مضمّن'),
  'paragraph layout': ('Anordnung der Absätze', 'تخطيط الفقرات'),
  'unsupported inline style': (
    'nicht unterstützte Zeichenformate',
    'أنماط نص غير مدعومة',
  ),
  'The Zotero connection or library changed. Close this view and reopen the reference details.': (
    'Die Verbindung oder die Bibliothek hat gewechselt. Schließen Sie diese Ansicht und öffnen Sie die Angaben noch einmal.',
    'تغيّر اتصال Zotero أو المكتبة. أغلق هذا العرض وأعد فتح تفاصيل المرجع.',
  ),
  'This note cannot be shown as plain text. Open it in Zotero.': (
    'Diese Notiz lässt sich nicht als reiner Text zeigen. Öffnen Sie sie in Zotero.',
    'لا يمكن عرض هذه الملاحظة كنص عادي. افتحها في Zotero.',
  ),
  'Untitled note': ('Notiz ohne Titel', 'ملاحظة بلا عنوان'),
  'Untitled attachment': ('Anhang ohne Titel', 'مرفق بلا عنوان'),
  'The Zotero library may have changed while paging. Reload to start again at the first page.': (
    'Die Zotero-Bibliothek hat sich beim Blättern wohl geändert. Laden Sie neu, um wieder auf der ersten Seite zu beginnen.',
    'ربما تغيّرت مكتبة Zotero أثناء التصفح. أعد التحميل للبدء من الصفحة الأولى.',
  ),
  'Retry in {} seconds.': (
    'Neuer Versuch in {} Sekunden möglich.',
    'أعد المحاولة بعد {} ثانية.',
  ),
  'Could not load notes and attachments. Try again later.': (
    'Notizen und Anhänge ließen sich nicht laden. Bitte versuchen Sie es später noch einmal.',
    'تعذّر تحميل الملاحظات والمرفقات. حاول مرة أخرى لاحقًا.',
  ),
  'Notes and attachments': ('Notizen und Anhänge', 'الملاحظات والمرفقات'),
  'Read research notes and attachment details. Only items visible to this Zotero connection are shown.': (
    'Notizen lesen und Angaben zu Anhängen ansehen. Gezeigt wird nur, was diese Verbindung mit Zotero sehen darf.',
    'اقرأ ملاحظات البحث وتفاصيل المرفقات. لا يظهر إلا ما يتاح لاتصال Zotero هذا.',
  ),
  'Reload': ('Neu laden', 'إعادة التحميل'),
  'Retry': ('Noch einmal', 'إعادة المحاولة'),
  'The previously loaded page is still shown.': (
    'Die zuvor geladene Seite wird weiter gezeigt.',
    'ما زالت الصفحة المحمّلة سابقًا معروضة.',
  ),
  'No notes or attachments were returned. Note access depends on the library and API-key permissions.': (
    'Es kamen keine Notizen oder Anhänge. Ob Notizen lesbar sind, hängt von der Bibliothek und den Rechten des API-Schlüssels ab.',
    'لم تَرِد ملاحظات أو مرفقات. يتوقف الوصول إلى الملاحظات على المكتبة وأذونات مفتاح API.',
  ),
  'Note · Plain-text preview': (
    'Notiz · Vorschau als reiner Text',
    'ملاحظة · معاينة كنص عادي',
  ),
  'Note · Preview unavailable': (
    'Notiz · keine Vorschau möglich',
    'ملاحظة · المعاينة غير متاحة',
  ),
  'Attachment': ('Anhang', 'مرفق'),
  '0 items on this page': (
    '0 Einträge auf dieser Seite',
    'لا عناصر في هذه الصفحة',
  ),
  'Previous page': ('Vorige Seite', 'الصفحة السابقة'),
  'Next page': ('Nächste Seite', 'الصفحة التالية'),
  'Back to reference details': (
    'Zurück zu den Angaben',
    'العودة إلى تفاصيل المرجع',
  ),
  'Stored file': ('Gespeicherte Datei', 'ملف مخزّن'),
  'Stored from URL': ('Aus dem Web gespeichert', 'مخزّن من عنوان ويب'),
  'Linked file': ('Verknüpfte Datei', 'ملف مرتبط'),
  'Web link': ('Weblink', 'رابط ويب'),
  'Embedded image': ('Eingebettetes Bild', 'صورة مضمّنة'),
  'Title': ('Titel', 'العنوان'),
  'Type': ('Art', 'النوع'),
  'Note': ('Notiz', 'ملاحظة'),
  'Filename': ('Dateiname', 'اسم الملف'),
  'Content type': ('Inhaltstyp', 'نوع المحتوى'),
  'Storage': ('Speicherung', 'التخزين'),
  'URL': ('URL', 'عنوان URL'),
  'Could not copy. Select the text to copy it manually.': (
    'Kopieren nicht möglich. Markieren Sie den Text und kopieren Sie ihn selbst.',
    'تعذّر النسخ. حدّد النص لنسخه يدويًا.',
  ),
  'Research note': ('Notiz', 'ملاحظة بحثية'),
  'Attachment details': ('Angaben zum Anhang', 'تفاصيل المرفق'),
  'Attachment metadata. File contents remain in Zotero.': (
    'Angaben zum Anhang. Der Inhalt der Datei bleibt in Zotero.',
    'بيانات المرفق الوصفية. تبقى محتويات الملف في Zotero.',
  ),
  'Note text': ('Text der Notiz', 'نص الملاحظة'),
  'Attachment note': ('Notiz zum Anhang', 'ملاحظة المرفق'),
  'Plain-text preview. Formatting and active citation links are not copied.': (
    'Vorschau als reiner Text. Formatierung und aktive Verknüpfungen von Zitationen werden nicht kopiert.',
    'معاينة كنص عادي. لا يُنسخ التنسيق ولا روابط الاستشهادات النشطة.',
  ),
  'Images or other embedded content are omitted from this preview.': (
    'Bilder und andere eingebettete Inhalte fehlen in dieser Vorschau.',
    'لا تشمل هذه المعاينة الصور أو المحتويات المضمّنة الأخرى.',
  ),
  'No plain-text note content was returned.': (
    'Die Notiz enthält keinen reinen Text.',
    'لم يَرِد نص عادي للملاحظة.',
  ),
  'Note text copied.': ('Text der Notiz kopiert.', 'نُسخ نص الملاحظة.'),
  'Copy note text': ('Text der Notiz kopieren', 'نسخ نص الملاحظة'),
  'Attachment details copied.': (
    'Angaben zum Anhang kopiert.',
    'نُسخت تفاصيل المرفق.',
  ),
  'Copy details': ('Angaben kopieren', 'نسخ التفاصيل'),
  'Back to notes and attachments': (
    'Zurück zu Notizen und Anhängen',
    'العودة إلى الملاحظات والمرفقات',
  ),
  'No formatted citation was returned.': (
    'Es kam keine formatierte Zitation zurück.',
    'لم يَرِد استشهاد منسّق.',
  ),
  'The style preview could not be loaded. Your current text was kept.': (
    'Die Vorschau des Stils ließ sich nicht laden. Ihr Text ist geblieben.',
    'تعذّر تحميل معاينة النمط. بقي نصك الحالي كما هو.',
  ),
  'Insert Zotero citation': (
    'Zotero-Zitation einfügen',
    'إدراج استشهاد Zotero',
  ),
  'Edit Zotero citation': (
    'Zotero-Zitation bearbeiten',
    'تحرير استشهاد Zotero',
  ),
  'Source metadata stays linked. Review the visible text before inserting.': (
    'Die Angaben zur Quelle bleiben verknüpft. Prüfen Sie vor dem Einfügen den sichtbaren Text.',
    'تبقى بيانات المصدر مرتبطة. راجع النص الظاهر قبل الإدراج.',
  ),
  '{} source(s)': ('{} Quelle(n)', 'المصادر: {}'),
  'Add at least one source to continue.': (
    'Fügen Sie mindestens eine Quelle hinzu.',
    'أضف مصدرًا واحدًا على الأقل للمتابعة.',
  ),
  'Add stored sources': (
    'Gespeicherte Quellen hinzufügen',
    'إضافة مصادر مخزّنة',
  ),
  'Search Zotero…': ('In Zotero suchen …', 'البحث في Zotero…'),
  'Adding sources is limited to 20 per citation. Existing sources stay available to edit, reorder or remove.': (
    'Eine Zitation nimmt höchstens 20 Quellen auf. Vorhandene lassen sich weiter bearbeiten, umordnen und entfernen.',
    'الحد الأقصى 20 مصدرًا لكل استشهاد. يمكن تحرير المصادر الحالية وترتيبها وإزالتها.',
  ),
  'To add sources, select library references or load CSL JSON in the workspace first.': (
    'Um Quellen hinzuzufügen, wählen Sie zuerst Einträge der Bibliothek aus oder laden Sie CSL JSON.',
    'لإضافة مصادر، حدّد أولًا مراجع من المكتبة أو حمّل CSL JSON.',
  ),
  'Citation text format': ('Format der Zitation', 'تنسيق نص الاستشهاد'),
  'Basic author–year': ('Einfach: Autor–Jahr', 'أساسي: المؤلف والسنة'),
  'Custom text / preserve current format': (
    'Eigener Text / jetziges Format behalten',
    'نص مخصص / الإبقاء على التنسيق الحالي',
  ),
  'Loading style preview…': (
    'Vorschau des Stils wird geladen …',
    'جارٍ تحميل معاينة النمط…',
  ),
  'Use {} single-source preview': (
    'Vorschau einer Quelle in {} übernehmen',
    'استخدام معاينة {} لمصدر واحد',
  ),
  'Individual preview only. Review locators and document numbering before inserting.': (
    'Nur eine Vorschau der einzelnen Zitation. Prüfen Sie Fundstellen und Nummerierung vor dem Einfügen.',
    'معاينة منفردة فقط. راجع مواضع الاقتباس وترقيم المستند قبل الإدراج.',
  ),
  'Visible citation text': (
    'Sichtbarer Text der Zitation',
    'نص الاستشهاد الظاهر',
  ),
  'Sources, order or citation options changed. Edit the visible text or confirm that it matches the current sources and options before applying. Previous formatted styling will be discarded.': (
    'Quellen, Reihenfolge oder Optionen haben sich geändert. Passen Sie den sichtbaren Text an oder bestätigen Sie, dass er dazu stimmt. Die bisherige Formatierung geht verloren.',
    'تغيّرت المصادر أو ترتيبها أو خيارات الاستشهاد. حرّر النص الظاهر أو أكّد مطابقته للمصادر والخيارات الحالية قبل التطبيق. سيُهمل التنسيق السابق.',
  ),
  'I reviewed this text for the current sources.': (
    'Ich habe diesen Text für die jetzigen Quellen geprüft.',
    'راجعتُ هذا النص للمصادر الحالية.',
  ),
  'Basic format is a portable fallback, not a full CSL style. Imported citations keep their current text until you choose a replacement.': (
    'Das einfache Format ist ein Ersatz, der überall geht, kein vollständiger CSL-Stil. Importierte Zitationen behalten ihren Text, bis Sie einen anderen wählen.',
    'التنسيق الأساسي بديل عام وليس نمط CSL كاملًا. تحتفظ الاستشهادات المستوردة بنصها حتى تختار بديلًا.',
  ),
  'Cancel': ('Abbrechen', 'إلغاء'),
  'Insert citation': ('Zitation einfügen', 'إدراج الاستشهاد'),
  'Update citation': ('Zitation aktualisieren', 'تحديث الاستشهاد'),
  'Offline embedded source': (
    'Eingebettete Quelle ohne Verbindung',
    'مصدر مضمّن دون اتصال',
  ),
  'Linked Zotero source': (
    'Mit Zotero verknüpfte Quelle',
    'مصدر مرتبط بـ Zotero',
  ),
  'Locator (e.g. 12–15)': ('Fundstelle (z. B. 12–15)', 'الموضع (مثل 12–15)'),
  'Locator label': ('Art der Fundstelle', 'نوع الموضع'),
  'Page (default)': ('Seite (Standard)', 'صفحة (افتراضي)'),
  'Prefix': ('Präfix', 'بادئة'),
  'Suffix': ('Suffix', 'لاحقة'),
  'Suppress author': ('Autor unterdrücken', 'إخفاء المؤلف'),
  'Author only': ('Nur Autor', 'المؤلف فقط'),
  'Stored reference details': (
    'Gespeicherte Angaben',
    'تفاصيل المرجع المخزّنة',
  ),
  'Move source up': ('Quelle nach oben', 'نقل المصدر إلى أعلى'),
  'Move source down': ('Quelle nach unten', 'نقل المصدر إلى أسفل'),
  'Remove source from citation': (
    'Quelle aus der Zitation entfernen',
    'إزالة المصدر من الاستشهاد',
  ),
  'Select at most {} additional source(s).': (
    'Wählen Sie höchstens {} weitere Quelle(n).',
    'حدّد ما لا يزيد على {} من المصادر الإضافية.',
  ),
  'Add citation sources': (
    'Quellen zur Zitation hinzufügen',
    'إضافة مصادر إلى الاستشهاد',
  ),
  'Choose stored references from the document, your selection or loaded CSL JSON. New sources start without earlier citation options.': (
    'Wählen Sie gespeicherte Quellen aus dem Dokument, aus Ihrer Auswahl oder aus geladenem CSL JSON. Neue Quellen beginnen ohne frühere Optionen.',
    'اختر مراجع مخزّنة من المستند أو من تحديدك أو من CSL JSON المحمّل. تبدأ المصادر الجديدة دون خيارات الاستشهاد السابقة.',
  ),
  'Search available sources': (
    'Verfügbare Quellen durchsuchen',
    'البحث في المصادر المتاحة',
  ),
  'Title, creator, year or DOI': (
    'Titel, Autor, Jahr oder DOI',
    'العنوان أو المؤلف أو السنة أو DOI',
  ),
  '{} of {} references · {} selected': (
    '{} von {} Quellen · {} ausgewählt',
    '{} من {} من المراجع · المحدد: {}',
  ),
  '{} selected outside these results': (
    '{} ausgewählte nicht in diesen Ergebnissen',
    '{} محدد خارج هذه النتائج',
  ),
  'No matching references.': ('Keine passenden Quellen.', 'لا مراجع مطابقة.'),
  'Add {} source(s)': ('{} Quelle(n) hinzufügen', 'إضافة المصادر ({})'),
  'Could not search Zotero. Check the connection and try again. Your selections are kept.': (
    'Die Suche in Zotero ging nicht. Prüfen Sie die Verbindung und versuchen Sie es noch einmal. Ihre Auswahl bleibt.',
    'تعذّر البحث في Zotero. تحقق من الاتصال وأعد المحاولة. بقيت تحديداتك محفوظة.',
  ),
  'Search Zotero library': (
    'Zotero-Bibliothek durchsuchen',
    'البحث في مكتبة Zotero',
  ),
  'Search the connected library without leaving this citation. Results are staged until you add them; the document stays unchanged until you update the citation.': (
    'Durchsuchen Sie die verbundene Bibliothek, ohne diese Zitation zu verlassen. Das Dokument ändert sich erst, wenn Sie die Zitation aktualisieren.',
    'ابحث في المكتبة المتصلة دون مغادرة هذا الاستشهاد. لا يتغير المستند حتى تحدّث الاستشهاد.',
  ),
  'Search titles, creators or years': (
    'Titel, Autoren oder Jahre suchen',
    'البحث في العناوين أو المؤلفين أو السنوات',
  ),
  'Searching…': ('Suche läuft …', 'جارٍ البحث…'),
  'Search': ('Suchen', 'بحث'),
  '{} results loaded': ('{} Ergebnisse geladen', 'النتائج المحمّلة: {}'),
  '{} selected': ('{} ausgewählt', 'المحدد: {}'),
  '{} hidden': ('{} verborgen', 'المخفي: {}'),
  'Review selected': ('Auswahl prüfen', 'مراجعة المحدد'),
  'Use the arrow keys to browse results and Enter or Space to select.': (
    'Pfeiltasten gehen durch die Ergebnisse, Eingabe oder Leertaste wählt aus.',
    'استخدم مفاتيح الأسهم لتصفح النتائج، وEnter أو المسافة للتحديد.',
  ),
  'Enter a query to search your connected library.': (
    'Geben Sie einen Suchbegriff ein, um die verbundene Bibliothek zu durchsuchen.',
    'أدخل عبارة للبحث في مكتبتك المتصلة.',
  ),
  'No citable sources with CSL data were returned.': (
    'Es kamen keine zitierbaren Quellen mit CSL-Daten.',
    'لم تَرِد مصادر قابلة للاستشهاد ببيانات CSL.',
  ),
  'Load more': ('Mehr laden', 'تحميل المزيد'),
  'Finish the current text composition before using Zotero.': (
    'Beenden Sie erst die laufende Texteingabe, bevor Sie Zotero verwenden.',
    'أنهِ إدخال النص الجاري قبل استخدام Zotero.',
  ),
  'Finish or cancel the open Zotero dialog. If Zotero remains busy, restart Zotero before trying again.': (
    'Schließen Sie den offenen Dialog in Zotero ab oder brechen Sie ihn ab. Bleibt Zotero beschäftigt, starten Sie es neu, bevor Sie es wieder versuchen.',
    'أكمل مربع حوار Zotero المفتوح أو ألغِه. إذا بقي Zotero مشغولًا فأعد تشغيله قبل المحاولة مجددًا.',
  ),
  'This field cannot be changed safely.': (
    'Dieses Feld lässt sich nicht sicher ändern.',
    'لا يمكن تغيير هذا الحقل بأمان.',
  ),
  'Check the library ID, search text, selected sources, style, and locale.': (
    'Prüfen Sie Bibliotheks-ID, Suchtext, ausgewählte Quellen, Stil und Sprache.',
    'تحقق من معرّف المكتبة ونص البحث والمصادر المحددة والنمط واللغة.',
  ),
  'The operation could not finish. Existing document content was kept.': (
    'Der Vorgang ließ sich nicht abschließen. Der Inhalt des Dokuments ist geblieben.',
    'تعذّر إكمال العملية. بقي محتوى المستند كما هو.',
  ),
  'The document or insertion point changed. Close Zotero and reopen it to continue.': (
    'Das Dokument oder die Einfügestelle hat sich geändert. Schließen Sie Zotero und öffnen Sie es wieder.',
    'تغيّر المستند أو موضع الإدراج. أغلق Zotero وأعد فتحه للمتابعة.',
  ),
  'Document updated. You can undo this change.': (
    'Dokument aktualisiert. Sie können das rückgängig machen.',
    'حُدّث المستند. يمكنك التراجع عن هذا التغيير.',
  ),
  'Unlink all Zotero citations?': (
    'Alle Zotero-Zitationen lösen?',
    'هل تريد فك ارتباط كل استشهادات Zotero؟',
  ),
  'Convert {} citation field(s) and {} bibliography field(s) throughout this document to ordinary text.': (
    '{} Zitationen und {} Literaturverzeichnisse im ganzen Dokument in normalen Text umwandeln.',
    'تحويل حقول الاستشهاد ({}) وحقول قائمة المراجع ({}) في المستند كله إلى نص عادي.',
  ),
  '{} field(s) have damaged reference data. Their displayed text will be kept when the field can be converted safely.': (
    '{} Feld(er) haben beschädigte Angaben. Ihr sichtbarer Text bleibt, wenn sich das Feld sicher umwandeln lässt.',
    'حقول ذات بيانات مرجعية تالفة: {}. سيبقى نصها الظاهر إذا أمكن تحويل الحقل بأمان.',
  ),
  'The visible text, formatting and notes will stay in place. Zotero will no longer be able to update these references. Save a linked copy first if you will need citation updates later.': (
    'Sichtbarer Text, Formatierung und Notizen bleiben an ihrem Platz. Zotero kann diese Quellen dann nicht mehr aktualisieren. Speichern Sie zuerst eine verknüpfte Kopie, wenn Sie das später brauchen.',
    'يبقى النص الظاهر والتنسيق والملاحظات في مكانها. لن يتمكن Zotero من تحديث هذه المراجع بعد ذلك. احفظ نسخة مرتبطة أولًا إذا كنت ستحتاج إلى التحديث لاحقًا.',
  ),
  'You can undo the complete conversion while this document remains open. If any field cannot be converted safely, the whole document will be kept unchanged.': (
    'Solange dieses Dokument offen ist, können Sie die ganze Umwandlung rückgängig machen. Lässt sich ein Feld nicht sicher umwandeln, bleibt das ganze Dokument unverändert.',
    'يمكنك التراجع عن التحويل كاملًا ما دام هذا المستند مفتوحًا. وإذا تعذّر تحويل أي حقل بأمان فسيبقى المستند كله دون تغيير.',
  ),
  'Unlink all': ('Alle lösen', 'فك ارتباط الكل'),
  '{} Zotero field(s) converted to ordinary text. You can undo the complete conversion.': (
    '{} Zotero-Feld(er) in normalen Text umgewandelt. Sie können die ganze Umwandlung rückgängig machen.',
    'حُوّلت حقول Zotero ({}) إلى نص عادي. يمكنك التراجع عن التحويل كاملًا.',
  ),
  'Convert damaged reference to text?': (
    'Beschädigte Zitation in Text umwandeln?',
    'هل تريد تحويل المرجع التالف إلى نص؟',
  ),
  'The stored reference metadata is damaged. Converting this reference keeps its visible text and formatting, but Zotero will no longer update it. You can undo this change while the document remains open.': (
    'Die gespeicherten Angaben sind beschädigt. Beim Umwandeln bleiben sichtbarer Text und Formatierung, aber Zotero aktualisiert sie nicht mehr. Solange das Dokument offen ist, können Sie das rückgängig machen.',
    'بيانات المرجع المخزّنة تالفة. يُبقي التحويل النص الظاهر والتنسيق، لكن Zotero لن يحدّثه بعد ذلك. يمكنك التراجع ما دام المستند مفتوحًا.',
  ),
  'Convert to text': ('In Text umwandeln', 'تحويل إلى نص'),
  'Desktop Zotero is unavailable in this host.': (
    'Zotero auf dem Computer ist hier nicht verfügbar.',
    'تطبيق Zotero لسطح المكتب غير متاح هنا.',
  ),
  'Connected to Zotero desktop. Local library access is read-only; no API key is used.': (
    'Mit Zotero auf diesem Computer verbunden. Die Bibliothek wird nur gelesen, ein API-Schlüssel ist nicht nötig.',
    'تم الاتصال بتطبيق Zotero. الوصول إلى المكتبة المحلية للقراءة فقط ولا يُستخدم مفتاح API.',
  ),
  'Desktop Zotero disconnected. Citations stay in the document.': (
    'Verbindung mit Zotero auf diesem Computer getrennt. Die Zitationen bleiben im Dokument.',
    'قُطع الاتصال بتطبيق Zotero. تبقى الاستشهادات في المستند.',
  ),
  'This host has no Zotero network transport. Use CSL JSON import.': (
    'Von hier aus ist keine Verbindung zu Zotero möglich. Importieren Sie CSL JSON.',
    'لا يتوفر هنا اتصال شبكي بـ Zotero. استخدم استيراد CSL JSON.',
  ),
  'Connected as {}. Library access is read-only.': (
    'Verbunden als {}. Die Bibliothek wird nur gelesen.',
    'متصل باسم {}. الوصول إلى المكتبة للقراءة فقط.',
  ),
  'Tags with surrounding spaces cannot be filtered exactly here.': (
    'Nach Tags mit Leerzeichen am Rand lässt sich hier nicht genau filtern.',
    'لا يمكن هنا التصفية بدقة حسب وسوم تحيط بها مسافات.',
  ),
  'Use Zotero 10 or later and reconnect to inspect notes and attachments.': (
    'Verwenden Sie Zotero 10 oder neuer und verbinden Sie es neu, um Notizen und Anhänge anzusehen.',
    'استخدم Zotero 10 أو أحدث وأعد الاتصال لعرض الملاحظات والمرفقات.',
  ),
  'Collection tags: {}': ('Tags der Sammlung: {}', 'وسوم المجموعة: {}'),
  'Library tags (not limited to the saved search)': (
    'Tags der Bibliothek (nicht nur der gespeicherten Suche)',
    'وسوم المكتبة (لا تقتصر على البحث المحفوظ)',
  ),
  'Library tags': ('Tags der Bibliothek', 'وسوم المكتبة'),
  'The document or source selection changed. Open cited references again to continue.': (
    'Das Dokument oder die Auswahl hat sich geändert. Öffnen Sie die zitierten Quellen noch einmal.',
    'تغيّر المستند أو تحديد المصادر. أعد فتح المراجع المستشهد بها للمتابعة.',
  ),
  'This citation can no longer be shown. Open cited references again.': (
    'Diese Zitation lässt sich nicht mehr zeigen. Öffnen Sie die zitierten Quellen noch einmal.',
    'لم يعد عرض هذا الاستشهاد ممكنًا. أعد فتح المراجع المستشهد بها.',
  ),
  'Enter a numeric Zotero user or group ID.': (
    'Geben Sie die Nummer eines Zotero-Kontos oder einer Gruppe ein.',
    'أدخل المعرّف الرقمي لمستخدم أو مجموعة في Zotero.',
  ),
  'Disconnected. The saved key was removed; citations remain in the document.': (
    'Getrennt. Der gespeicherte Schlüssel ist gelöscht, die Zitationen bleiben im Dokument.',
    'قُطع الاتصال وأُزيل المفتاح المحفوظ؛ تبقى الاستشهادات في المستند.',
  ),
  'The saved key was removed. This connection is session-only.': (
    'Der gespeicherte Schlüssel ist gelöscht. Diese Verbindung gilt nur, bis Studio geschlossen wird.',
    'أُزيل المفتاح المحفوظ. هذا الاتصال للجلسة الحالية فقط.',
  ),
  'Connect a Zotero library first.': (
    'Verbinden Sie zuerst eine Zotero-Bibliothek.',
    'اتصل بمكتبة Zotero أولًا.',
  ),
  'This source belongs to an unsynced desktop library. Choose Zotero desktop and connect to the matching library.': (
    'Diese Quelle gehört zu einer nicht synchronisierten Bibliothek auf einem Computer. Wählen Sie „Zotero auf diesem Computer“ und verbinden Sie die passende Bibliothek.',
    'ينتمي هذا المصدر إلى مكتبة محلية غير متزامنة. اختر تطبيق Zotero واتصل بالمكتبة المطابقة.',
  ),
  'Select at most 20 sources per citation.': (
    'Wählen Sie höchstens 20 Quellen je Zitation.',
    'حدّد 20 مصدرًا على الأكثر لكل استشهاد.',
  ),
  'Zotero did not provide enough source data. Refresh the library and select this item again.': (
    'Zotero hat zu wenig Angaben geliefert. Aktualisieren Sie die Bibliothek und wählen Sie den Eintrag noch einmal.',
    'لم يقدّم Zotero بيانات كافية عن المصدر. حدّث المكتبة وحدّد العنصر مرة أخرى.',
  ),
  'Zotero returned no CSL data for this item.': (
    'Zotero hat für diesen Eintrag keine CSL-Daten geliefert.',
    'لم يُرجع Zotero بيانات CSL لهذا العنصر.',
  ),
  'This source will be embedded without a Zotero link because the desktop library did not provide a persistent item URI.': (
    'Diese Quelle wird ohne Verknüpfung eingebettet, weil die Bibliothek auf dem Computer keine dauerhafte Adresse des Eintrags geliefert hat.',
    'سيُضمَّن هذا المصدر دون رابط Zotero لأن المكتبة المحلية لم تقدّم عنوانًا دائمًا للعنصر.',
  ),
  'This source has no linked Zotero identity for a style preview.': (
    'Diese Quelle ist nicht mit Zotero verknüpft. Eine Vorschau des Stils ist deshalb nicht möglich.',
    'لا يرتبط هذا المصدر بهوية في Zotero لمعاينة النمط.',
  ),
  'Zotero desktop citation tools are unavailable in this host.': (
    'Die Werkzeuge von Zotero auf dem Computer sind hier nicht verfügbar.',
    'أدوات الاستشهاد في تطبيق Zotero غير متاحة هنا.',
  ),
  'Zotero returned an invalid dialog.': (
    'Zotero hat einen ungültigen Dialog geschickt.',
    'أرجع Zotero مربع حوار غير صالح.',
  ),
  'OK': ('OK', 'موافق'),
  'No': ('Nein', 'لا'),
  'Yes': ('Ja', 'نعم'),
  'Zotero requested an unsupported dialog.': (
    'Zotero wollte einen Dialog zeigen, den Studio nicht kennt.',
    'طلب Zotero مربع حوار غير مدعوم.',
  ),
  'No document style was selected. The document and selected sources were kept.': (
    'Es wurde kein Stil gewählt. Dokument und ausgewählte Quellen sind geblieben.',
    'لم يُحدَّد نمط للمستند. بقي المستند والمصادر المحددة كما هي.',
  ),
  'No Zotero annotation was inserted. The document was kept.': (
    'Es wurde keine Anmerkung aus Zotero eingefügt. Das Dokument ist geblieben, wie es war.',
    'لم يُدرج تعليق توضيحي من Zotero. بقي المستند كما هو.',
  ),
  'No Zotero note was inserted. The document was kept.': (
    'Es wurde keine Notiz aus Zotero eingefügt. Das Dokument ist geblieben, wie es war.',
    'لم تُدرج ملاحظة من Zotero. بقي المستند كما هو.',
  ),
  'No citation was inserted. The document and selected sources were kept.': (
    'Es wurde keine Zitation eingefügt. Dokument und ausgewählte Quellen sind geblieben.',
    'لم يُدرج استشهاد. بقي المستند والمصادر المحددة كما هي.',
  ),
  'Zotero finished without changing the document.': (
    'Zotero ist fertig und hat das Dokument nicht geändert.',
    'انتهى Zotero دون تغيير المستند.',
  ),
  'Review Zotero formatting': (
    'Formatierung von Zotero prüfen',
    'مراجعة تنسيق Zotero',
  ),
  '{} citation or bibliography field(s) will be updated.': (
    '{} Zitation(en) oder Literaturverzeichnis(se) werden aktualisiert.',
    'سيُحدَّث من حقول الاستشهاد أو قوائم المراجع: {}.',
  ),
  'Citation identity, source data and Zotero style preferences will be kept. Review the resulting text before applying.': (
    'Welche Quellen zitiert sind, ihre Angaben und die Einstellungen des Stils bleiben. Prüfen Sie den Text, bevor Sie ihn übernehmen.',
    'تبقى هوية الاستشهادات وبيانات المصادر وتفضيلات نمط Zotero. راجع النص الناتج قبل التطبيق.',
  ),
  'Apply Zotero result': ('Ergebnis übernehmen', 'تطبيق نتيجة Zotero'),
  'Zotero result discarded. The document was kept.': (
    'Ergebnis von Zotero verworfen. Das Dokument ist geblieben, wie es war.',
    'أُهملت نتيجة Zotero. بقي المستند كما هو.',
  ),
  'The document is prepared for Zotero transfer. Save a copy as DOCX for Word or ODT for LibreOffice, open it in the destination word processor, and use Zotero Refresh to restore active citations. You can undo this operation.': (
    'Das Dokument ist für die Übergabe vorbereitet. Speichern Sie eine Kopie als DOCX für Word oder als ODT für LibreOffice, öffnen Sie sie dort und stellen Sie die Zitationen mit „Refresh“ von Zotero wieder her. Sie können den Vorgang rückgängig machen.',
    'المستند جاهز للنقل إلى Zotero. احفظ نسخة DOCX لبرنامج Word أو ODT لبرنامج LibreOffice وافتحها هناك، ثم استخدم أمر التحديث في Zotero لاستعادة الاستشهادات النشطة. يمكنك التراجع عن هذه العملية.',
  ),
  'Zotero restored and formatted the transferred references. Save the document to keep the active fields. You can undo the complete import.': (
    'Zotero hat die übergebenen Quellen wiederhergestellt und formatiert. Speichern Sie das Dokument, damit die aktiven Felder bleiben. Sie können den ganzen Import rückgängig machen.',
    'استعاد Zotero المراجع المنقولة ونسّقها. احفظ المستند للإبقاء على الحقول النشطة. يمكنك التراجع عن الاستيراد كاملًا.',
  ),
  'Zotero updated the document using its selected style. You can undo the complete operation.': (
    'Zotero hat das Dokument in seinem Stil aktualisiert. Sie können den ganzen Vorgang rückgängig machen.',
    'حدّث Zotero المستند وفق النمط المحدد. يمكنك التراجع عن العملية كاملة.',
  ),
  'Zotero desktop citation tools': (
    'Werkzeuge von Zotero auf diesem Computer',
    'أدوات الاستشهاد في تطبيق Zotero',
  ),
  'This document contains Zotero transfer data. Import the transferred references with Zotero before editing citations. The original document stays intact until the import finishes.': (
    'Dieses Dokument enthält Daten für die Übergabe an Zotero. Importieren Sie die Quellen mit Zotero, bevor Sie Zitationen bearbeiten. Das Dokument bleibt unverändert, bis der Import fertig ist.',
    'يحتوي هذا المستند على بيانات نقل Zotero. استورد المراجع المنقولة باستخدام Zotero قبل تحرير الاستشهادات. يبقى المستند الأصلي سليمًا حتى ينتهي الاستيراد.',
  ),
  'Use Zotero’s source picker and installed citation styles. Refresh processes the whole document together, including numbering, disambiguation and style-dependent ibid. / Ebd. with page locators.': (
    'Mit der Quellenauswahl und den installierten Stilen von Zotero. Beim Aktualisieren wird das ganze Dokument bearbeitet: Nummern, Unterscheidung gleicher Angaben und je nach Stil ibid. / Ebd. mit Seitenzahlen.',
    'استخدم منتقي المصادر وأنماط الاستشهاد المثبّتة في Zotero. يعالج التحديث المستند كله معًا، بما في ذلك الترقيم وإزالة اللبس وصيغ ibid. / Ebd. مع أرقام الصفحات بحسب النمط.',
  ),
  'Citation in Zotero…': ('Zitation in Zotero …', 'استشهاد في Zotero…'),
  'Insert research content at the body or Notes caret, or replace selected ordinary text across paragraphs in the same body section or authored note.': (
    'Fügt Inhalte an der Schreibstelle im Text oder in einer Notiz ein oder ersetzt markierten normalen Text, auch über Absätze desselben Abschnitts oder derselben Notiz.',
    'أدرج محتوى بحثيًا عند موضع الكتابة في النص أو الملاحظات، أو استبدل نصًا عاديًا محددًا عبر فقرات المقطع نفسه أو الملاحظة نفسها.',
  ),
  'Add note from Zotero…': ('Notiz aus Zotero …', 'إضافة ملاحظة من Zotero…'),
  'Insert text, image and ink annotations at the body or Notes caret, or replace selected ordinary text across paragraphs in the same body section or authored note. Requires Zotero 9 or later.': (
    'Fügt Text-, Bild- und Handschrift-Anmerkungen an der Schreibstelle im Text oder in einer Notiz ein oder ersetzt markierten normalen Text, auch über Absätze desselben Abschnitts oder derselben Notiz. Ab Zotero 9.',
    'أدرج تعليقات نصية أو صورًا أو حبرًا عند موضع الكتابة في النص أو الملاحظات، أو استبدل نصًا عاديًا محددًا عبر فقرات المقطع نفسه أو الملاحظة نفسها. يتطلب Zotero 9 أو أحدث.',
  ),
  'Add annotation from Zotero…': (
    'Anmerkung aus Zotero …',
    'إضافة تعليق توضيحي من Zotero…',
  ),
  'Document style…': ('Stil des Dokuments …', 'نمط المستند…'),
  'Import transferred references…': (
    'Übergebene Quellen importieren …',
    'استيراد المراجع المنقولة…',
  ),
  'Refresh all with Zotero': (
    'Alles mit Zotero aktualisieren',
    'تحديث الكل باستخدام Zotero',
  ),
  'Bibliography in Zotero…': (
    'Literaturverzeichnis in Zotero …',
    'قائمة المراجع في Zotero…',
  ),
  'Convert active citations to Zotero transfer links, then save a DOCX copy for Word or an ODT copy for LibreOffice. Zotero Refresh restores the active fields in the destination.': (
    'Wandelt aktive Zitationen in Übergabe-Links um. Speichern Sie dann eine Kopie als DOCX für Word oder als ODT für LibreOffice. „Refresh“ von Zotero stellt dort die aktiven Felder wieder her.',
    'حوّل الاستشهادات النشطة إلى روابط نقل Zotero، ثم احفظ نسخة DOCX لبرنامج Word أو ODT لبرنامج LibreOffice. يستعيد أمر التحديث في Zotero الحقول النشطة هناك.',
  ),
  'Prepare document for transfer…': (
    'Dokument für Übergabe vorbereiten …',
    'تجهيز المستند للنقل…',
  ),
  'Open Zotero on this computer. In Document style, choose a style that uses ibid. and German for Ebd.; the selected style controls punctuation and pages. Footnotes and endnotes are supported. Moving an existing note citation between formats requires a note containing only that citation.': (
    'Öffnen Sie Zotero auf diesem Computer. Wählen Sie unter „Stil des Dokuments“ einen Stil mit ibid. und für „Ebd.“ die Sprache Deutsch; der Stil bestimmt Zeichensetzung und Seitenzahlen. Fuß- und Endnoten sind möglich. Eine Zitation in einer Note wechselt das Format nur, wenn die Note nichts anderes enthält.',
    'افتح Zotero على هذا الحاسوب. في «نمط المستند» اختر نمطًا يستخدم ibid. واللغة الألمانية للحصول على Ebd.؛ يحدد النمط علامات الترقيم والصفحات. الحواشي السفلية والختامية مدعومة. يتطلب نقل استشهاد حاشية من تنسيق إلى آخر أن تحتوي الحاشية على ذلك الاستشهاد وحده.',
  ),
  'The transferred style and language will be restored during import.': (
    'Stil und Sprache werden beim Import wiederhergestellt.',
    'سيُستعاد النمط واللغة المنقولان أثناء الاستيراد.',
  ),
  'The saved Zotero document style could not be read. Open Document style… to review it.': (
    'Der gespeicherte Stil ließ sich nicht lesen. Öffnen Sie „Stil des Dokuments …“, um ihn zu prüfen.',
    'تعذّرت قراءة نمط مستند Zotero المحفوظ. افتح «نمط المستند…» لمراجعته.',
  ),
  'No document style selected. Insert with Zotero… opens the style chooser before inserting your first catalog citation.': (
    'Noch kein Stil gewählt. „Mit Zotero einfügen …“ fragt vor der ersten Zitation danach.',
    'لم يُحدَّد نمط للمستند. يفتح «إدراج باستخدام Zotero…» منتقي الأنماط قبل إدراج أول استشهاد.',
  ),
  'Footnotes': ('Fußnoten', 'حواشٍ سفلية'),
  'Endnotes': ('Endnoten', 'حواشٍ ختامية'),
  'In text': ('Im Text', 'في النص'),
  'Document style: {}': ('Stil des Dokuments: {}', 'نمط المستند: {}'),
  'Language: {}': ('Sprache: {}', 'اللغة: {}'),
  'Style default': ('wie im Stil', 'افتراضي النمط'),
  'This bibliography has Zotero additions, exclusions, or custom entries. Update it with Zotero to retain those choices.': (
    'Dieses Literaturverzeichnis hat Ergänzungen, Auslassungen oder eigene Einträge aus Zotero. Aktualisieren Sie es mit Zotero, damit sie bleiben.',
    'تحتوي قائمة المراجع هذه على إضافات أو استثناءات أو إدخالات مخصصة من Zotero. حدّثها باستخدام Zotero للإبقاء عليها.',
  ),
  'Insert a citation before creating its bibliography.': (
    'Fügen Sie erst eine Zitation ein, dann das Literaturverzeichnis.',
    'أدرج استشهادًا قبل إنشاء قائمة مراجعه.',
  ),
  'Some sources cannot be resolved through this library connection. Use the basic bibliography or copy embedded CSL JSON.': (
    'Einige Quellen sind über diese Verbindung nicht zu finden. Verwenden Sie das einfache Literaturverzeichnis oder kopieren Sie das eingebettete CSL JSON.',
    'يتعذّر العثور على بعض المصادر عبر اتصال المكتبة هذا. استخدم قائمة المراجع الأساسية أو انسخ CSL JSON المضمّن.',
  ),
  'A Zotero-formatted bibliography needs at most 50 sources in one library. Use basic format or export CSL JSON.': (
    'Zotero formatiert ein Literaturverzeichnis mit höchstens 50 Quellen aus einer Bibliothek. Verwenden Sie das einfache Format oder exportieren Sie CSL JSON.',
    'تتسع قائمة المراجع المنسّقة في Zotero لـ 50 مصدرًا على الأكثر من مكتبة واحدة. استخدم التنسيق الأساسي أو صدّر CSL JSON.',
  ),
  'No bibliography text was returned.': (
    'Es kam kein Text für das Literaturverzeichnis zurück.',
    'لم يَرِد نص لقائمة المراجع.',
  ),
  'Review Zotero bibliography': (
    'Literaturverzeichnis von Zotero prüfen',
    'مراجعة قائمة مراجع Zotero',
  ),
  'Basic bibliography': (
    'Einfaches Literaturverzeichnis',
    'قائمة مراجع أساسية',
  ),
  'No basic author–year citations to refresh. Imported or custom-formatted citations are kept as they are.': (
    'Keine einfachen Autor–Jahr-Zitationen zum Aktualisieren. Importierte und eigene bleiben, wie sie sind.',
    'لا استشهادات أساسية (المؤلف والسنة) لتحديثها. تبقى الاستشهادات المستوردة أو المخصصة كما هي.',
  ),
  'One or more citations cannot be safely edited.': (
    'Mindestens eine Zitation lässt sich nicht sicher bearbeiten.',
    'يتعذّر تحرير استشهاد واحد أو أكثر بأمان.',
  ),
  'Refresh at most 1,000 distinct linked sources at once.': (
    'Es lassen sich höchstens 1.000 verschiedene verknüpfte Quellen auf einmal aktualisieren.',
    'حدّث 1000 مصدر مرتبط مختلف على الأكثر في المرة الواحدة.',
  ),
  'These sources belong to different Zotero desktop libraries. Their embedded data was kept.': (
    'Diese Quellen gehören zu verschiedenen Bibliotheken auf Computern. Ihre eingebetteten Daten sind geblieben.',
    'تنتمي هذه المصادر إلى مكتبات Zotero محلية مختلفة. بقيت بياناتها المضمّنة.',
  ),
  'A source has no CSL data. Existing citations were kept.': (
    'Eine Quelle hat keine CSL-Daten. Die vorhandenen Zitationen sind geblieben.',
    'يفتقر أحد المصادر إلى بيانات CSL. بقيت الاستشهادات الحالية كما هي.',
  ),
  'Select sources from one Zotero library to export.': (
    'Wählen Sie zum Exportieren Quellen aus einer einzigen Zotero-Bibliothek.',
    'حدّد مصادر من مكتبة Zotero واحدة للتصدير.',
  ),
  'Reference data copied to the clipboard.': (
    'Angaben in die Zwischenablage kopiert.',
    'نُسخت بيانات المراجع إلى الحافظة.',
  ),
  'Could not copy stored reference metadata to the clipboard.': (
    'Die gespeicherten Angaben ließen sich nicht in die Zwischenablage kopieren.',
    'تعذّر نسخ بيانات المراجع المخزّنة إلى الحافظة.',
  ),
  'Stored reference metadata copied to the clipboard.': (
    'Gespeicherte Angaben in die Zwischenablage kopiert.',
    'نُسخت بيانات المراجع المخزّنة إلى الحافظة.',
  ),
  'Zotero references': ('Quellen aus Zotero', 'مراجع Zotero'),
  'Close Zotero': ('Zotero schließen', 'إغلاق Zotero'),
  'Finish or cancel the citation/style dialog in Zotero to continue. Changes are staged until the operation finishes.': (
    'Schließen Sie den Dialog in Zotero ab oder brechen Sie ihn ab. Das Dokument ändert sich erst, wenn der Vorgang fertig ist.',
    'أكمل مربع حوار الاستشهاد أو النمط في Zotero أو ألغِه للمتابعة. لا تُطبَّق التغييرات حتى تنتهي العملية.',
  ),
  'Cancelling…': ('Wird abgebrochen …', 'جارٍ الإلغاء…'),
  'Cancel operation': ('Vorgang abbrechen', 'إلغاء العملية'),
  'Library': ('Bibliothek', 'المكتبة'),
  'Document': ('Dokument', 'المستند'),
  'Import CSL JSON': ('CSL JSON', 'استيراد CSL JSON'),
  'Turn off Track changes to insert or edit citations. Existing fields remain preserved.': (
    'Schalten Sie „Änderungen nachverfolgen“ aus, um Zitationen einzufügen oder zu bearbeiten. Vorhandene Felder bleiben.',
    'أوقف تتبع التغييرات لإدراج الاستشهادات أو تحريرها. تبقى الحقول الحالية محفوظة.',
  ),
  'This document is read-only. You can browse and export reference data.': (
    'Dieses Dokument ist schreibgeschützt. Sie können Quellen ansehen und exportieren.',
    'هذا المستند للقراءة فقط. يمكنك تصفح بيانات المراجع وتصديرها.',
  ),
  'Zotero citation': ('Zotero-Zitation', 'استشهاد Zotero'),
  'Zotero bibliography': ('Zotero-Literaturverzeichnis', 'قائمة مراجع Zotero'),
  'Add note from Zotero': ('Notiz aus Zotero', 'إضافة ملاحظة من Zotero'),
  'Add annotation from Zotero': (
    'Anmerkung aus Zotero',
    'إضافة تعليق توضيحي من Zotero',
  ),
  'Refresh Zotero citations': (
    'Zotero-Zitationen aktualisieren',
    'تحديث استشهادات Zotero',
  ),
  'Zotero document style': ('Zotero-Stil des Dokuments', 'نمط مستند Zotero'),
  'Unlink Zotero citations': (
    'Zotero-Zitationen lösen',
    'فك ارتباط استشهادات Zotero',
  ),
  'Prepare Zotero document transfer': (
    'Dokument für Zotero-Übergabe vorbereiten',
    'تجهيز المستند للنقل إلى Zotero',
  ),
  'Finish or cancel the open dialog in Zotero. You will return to your document when Zotero finishes.': (
    'Schließen Sie den Dialog in Zotero ab oder brechen Sie ihn ab. Danach kehren Sie zu Ihrem Dokument zurück.',
    'أكمل مربع الحوار المفتوح في Zotero أو ألغِه. ستعود إلى مستندك عند انتهاء Zotero.',
  ),
  'Requires Zotero 9 or later. Insert text, image or ink annotations with active citations.': (
    'Ab Zotero 9. Fügt Text-, Bild- oder Handschrift-Anmerkungen mit aktiven Zitationen ein.',
    'يتطلب Zotero 9 أو أحدث. أدرج تعليقات نصية أو صورًا أو حبرًا مع استشهادات نشطة.',
  ),
  'Return to document': ('Zurück zum Dokument', 'العودة إلى المستند'),
  'Search in': ('Suchen in', 'البحث في'),
  'Titles, creators and years': (
    'Titel, Autoren und Jahre',
    'العناوين والمؤلفون والسنوات',
  ),
  'Include full text': ('Auch im Volltext', 'تضمين النص الكامل'),
  'Reference type': ('Art der Quelle', 'نوع المرجع'),
  'All types': ('Alle Arten', 'كل الأنواع'),
  'Book': ('Buch', 'كتاب'),
  'Book section': ('Buchteil', 'فصل من كتاب'),
  'Journal article': ('Zeitschriftenartikel', 'مقال في مجلة'),
  'Conference paper': ('Konferenzbeitrag', 'ورقة مؤتمر'),
  'Thesis': ('Dissertation', 'أطروحة'),
  'Report': ('Bericht', 'تقرير'),
  'Web page': ('Webseite', 'صفحة ويب'),
  'Sort by': ('Sortieren nach', 'الترتيب حسب'),
  'Date modified': ('Änderungsdatum', 'تاريخ التعديل'),
  'Date added': ('Hinzugefügt am', 'تاريخ الإضافة'),
  'Creator': ('Autor', 'المؤلف'),
  'Publication date': ('Erscheinungsdatum', 'تاريخ النشر'),
  'Order': ('Reihenfolge', 'الترتيب'),
  'Ascending': ('Aufsteigend', 'تصاعدي'),
  'Descending': ('Absteigend', 'تنازلي'),
  'Filter by tag': ('Nach Tag filtern', 'التصفية حسب الوسم'),
  'Enter an exact tag name': ('Genauer Name des Tags', 'أدخل اسم الوسم بدقة'),
  'Add tag': ('Tag hinzufügen', 'إضافة وسم'),
  'Browse tags…': ('Tags ansehen …', 'تصفح الوسوم…'),
  'Match every added tag. Press Enter or + to add one. Capitalization is kept as entered.': (
    'Alle hinzugefügten Tags müssen passen. Eingabetaste oder + fügt eines hinzu. Groß- und Kleinschreibung bleibt.',
    'يجب أن تتطابق كل الوسوم المضافة. اضغط Enter أو + لإضافة وسم. تبقى حالة الأحرف كما أُدخلت.',
  ),
  'Remove tag {}': ('Tag {} entfernen', 'إزالة الوسم {}'),
  'Clear tags': ('Tags leeren', 'مسح الوسوم'),
  'Options apply to the complete result set. Full-text matches depend on what Zotero has indexed.': (
    'Die Optionen gelten für alle Ergebnisse. Treffer im Volltext hängen davon ab, was Zotero indexiert hat.',
    'تنطبق الخيارات على كل النتائج. تتوقف نتائج النص الكامل على ما فهرسه Zotero.',
  ),
  'Saved search': ('Gespeicherte Suche', 'بحث محفوظ'),
  'No saved searches in this library': (
    'Keine gespeicherten Suchen in dieser Bibliothek',
    'لا عمليات بحث محفوظة في هذه المكتبة',
  ),
  'Choose a saved search': ('Gespeicherte Suche wählen', 'اختر بحثًا محفوظًا'),
  'More searches': ('Weitere Suchen', 'عمليات بحث أخرى'),
  'Refresh saved searches': (
    'Gespeicherte Suchen aktualisieren',
    'تحديث عمليات البحث المحفوظة',
  ),
  'Reference library source': (
    'Woher die Quellen kommen',
    'مصدر مكتبة المراجع',
  ),
  'Online Zotero library': (
    'Zotero-Bibliothek im Internet',
    'مكتبة Zotero عبر الإنترنت',
  ),
  'Zotero desktop (this computer)': (
    'Zotero auf diesem Computer',
    'تطبيق Zotero (هذا الحاسوب)',
  ),
  'Open Zotero on this computer. In Settings → Advanced, enable “Allow other applications on this computer to communicate with Zotero”. No API key is needed.': (
    'Öffnen Sie Zotero auf diesem Computer. Erlauben Sie dort unter Einstellungen → Erweitert, dass andere Anwendungen auf diesem Computer mit Zotero kommunizieren. Ein API-Schlüssel ist nicht nötig.',
    'افتح Zotero على هذا الحاسوب. من الإعدادات ← متقدم، فعّل السماح للتطبيقات الأخرى على هذا الحاسوب بالتواصل مع Zotero. لا حاجة إلى مفتاح API.',
  ),
  'Connect desktop': ('Mit Zotero verbinden', 'الاتصال بالتطبيق'),
  'Disconnect desktop': ('Von Zotero trennen', 'قطع الاتصال بالتطبيق'),
  'Read-only Zotero API key': (
    'API-Schlüssel (Lesen)',
    'مفتاح Zotero API للقراءة فقط',
  ),
  'Connect': ('Verbinden', 'اتصال'),
  'Create a read-only key': (
    'Schlüssel nur zum Lesen anlegen',
    'إنشاء مفتاح للقراءة فقط',
  ),
  'Remember key when connecting': (
    'Schlüssel beim Verbinden merken',
    'تذكّر المفتاح عند الاتصال',
  ),
  'Disconnect & forget': (
    'Trennen und vergessen',
    'قطع الاتصال ونسيان المفتاح',
  ),
  'Online access is unavailable in this host. Import CSL JSON to work offline.': (
    'Von hier aus ist kein Zugriff über das Internet möglich. Importieren Sie CSL JSON, um ohne Verbindung zu arbeiten.',
    'الوصول عبر الإنترنت غير متاح هنا. استورد CSL JSON للعمل دون اتصال.',
  ),
  'More groups': ('Weitere Gruppen', 'مجموعات أخرى'),
  'Open a library by ID': (
    'Bibliothek nach Nummer öffnen',
    'فتح مكتبة بالمعرّف',
  ),
  'Group': ('Gruppe', 'مجموعة'),
  'User': ('Benutzer', 'مستخدم'),
  'Numeric library ID': ('Nummer der Bibliothek', 'المعرّف الرقمي للمكتبة'),
  'Open library': ('Bibliothek öffnen', 'فتح المكتبة'),
  'Public libraries work without a key. Private libraries need read access.': (
    'Öffentliche Bibliotheken gehen ohne Schlüssel. Private brauchen das Recht zu lesen.',
    'تعمل المكتبات العامة دون مفتاح. تحتاج المكتبات الخاصة إلى إذن قراءة.',
  ),
  'Collections': ('Sammlungen', 'المجموعات'),
  'Saved searches': ('Gespeicherte Suchen', 'عمليات البحث المحفوظة'),
  'Collection': ('Sammlung', 'مجموعة'),
  'All items': ('Alle Einträge', 'كل العناصر'),
  'More collections': ('Weitere Sammlungen', 'مجموعات أخرى'),
  'Search within saved search': (
    'In der gespeicherten Suche suchen',
    'البحث ضمن البحث المحفوظ',
  ),
  'Search references and full text': (
    'Quellen und Volltext durchsuchen',
    'البحث في المراجع والنص الكامل',
  ),
  'Search title, creator, or year': (
    'Titel, Autor oder Jahr suchen',
    'البحث بالعنوان أو المؤلف أو السنة',
  ),
  'Search options': ('Suchoptionen', 'خيارات البحث'),
  'Connect a Zotero library to browse references.': (
    'Verbinden Sie eine Zotero-Bibliothek, um ihre Quellen zu sehen.',
    'اتصل بمكتبة Zotero لتصفح المراجع.',
  ),
  'Choose a saved search to browse its references.': (
    'Wählen Sie eine gespeicherte Suche, um ihre Quellen zu sehen.',
    'اختر بحثًا محفوظًا لتصفح مراجعه.',
  ),
  'Loading references…': ('Quellen werden geladen …', 'جارٍ تحميل المراجع…'),
  'No references loaded. Choose a view or search again.': (
    'Keine Quellen geladen. Wählen Sie eine Ansicht oder suchen Sie noch einmal.',
    'لم تُحمَّل مراجع. اختر عرضًا أو ابحث مرة أخرى.',
  ),
  'No citable references on this page.': (
    'Keine zitierbaren Quellen auf dieser Seite.',
    'لا مراجع قابلة للاستشهاد في هذه الصفحة.',
  ),
  'Embedded source only': ('Nur eingebettet', 'مصدر مضمّن فقط'),
  'Reference details': ('Angaben zur Quelle', 'تفاصيل المرجع'),
  '0 references': ('0 Quellen', 'لا مراجع'),
  '{}–{} of {}': ('{}–{} von {}', '{}–{} من {}'),
  'Clear selection': ('Auswahl aufheben', 'مسح التحديد'),
  'Insert selected sources using the document style. Zotero asks for a style when none has been selected.': (
    'Fügt die ausgewählten Quellen im Stil des Dokuments ein. Zotero fragt nach einem Stil, wenn noch keiner gewählt ist.',
    'أدرج المصادر المحددة بنمط المستند. يطلب Zotero نمطًا إذا لم يُحدَّد أي نمط.',
  ),
  'Insert with Zotero…': ('Mit Zotero einfügen …', 'إدراج باستخدام Zotero…'),
  'Insert basic citation': (
    'Einfache Zitation einfügen',
    'إدراج استشهاد أساسي',
  ),
  'Copy selected references': (
    'Ausgewählte Quellen kopieren',
    'نسخ المراجع المحددة',
  ),
  'Copy stored CSL JSON': (
    'Gespeichertes CSL JSON kopieren',
    'نسخ CSL JSON المخزّن',
  ),
  'Copy {}': ('{} kopieren', 'نسخ {}'),
  'Export selected': ('Auswahl exportieren', 'تصدير المحدد'),
  'Citation fields retain source data in DOCX. Basic author–year text supports offline work; Zotero-formatted bibliographies use your selected style.': (
    'Zitationen behalten ihre Angaben in DOCX. Einfacher Autor–Jahr-Text geht auch ohne Verbindung; Literaturverzeichnisse von Zotero verwenden den gewählten Stil.',
    'تحتفظ حقول الاستشهاد ببيانات المصدر في DOCX. يدعم نص المؤلف والسنة الأساسي العمل دون اتصال، وتستخدم قوائم المراجع المنسّقة في Zotero النمط المحدد.',
  ),
  'Preview / export style ID': (
    'Stil für Vorschau / Export',
    'معرّف نمط المعاينة / التصدير',
  ),
  'Locale': ('Sprache', 'اللغة'),
  'Cited references…': ('Zitierte Quellen …', 'المراجع المستشهد بها…'),
  'Refresh basic citations': (
    'Einfache Zitationen aktualisieren',
    'تحديث الاستشهادات الأساسية',
  ),
  'Copy embedded CSL JSON': (
    'Eingebettetes CSL JSON kopieren',
    'نسخ CSL JSON المضمّن',
  ),
  'Unlink all citations…': (
    'Alle Zitationen lösen …',
    'فك ارتباط كل الاستشهادات…',
  ),
  '{} selected across all tabs': (
    '{} auf allen Karten ausgewählt',
    'المحدد في كل علامات التبويب: {}',
  ),
  'Review and insert citation…': (
    'Prüfen und Zitation einfügen …',
    'مراجعة الاستشهاد وإدراجه…',
  ),
  'Basic refresh updates only citations created with basic author–year format. Desktop citation tools process the document using Zotero’s selected CSL style; preview/export settings above are separate.': (
    'Das einfache Aktualisieren betrifft nur einfache Autor–Jahr-Zitationen. Die Werkzeuge von Zotero bearbeiten das Dokument im CSL-Stil, der dort gewählt ist; der Stil für Vorschau und Export oben ist davon unabhängig.',
    'يحدّث التحديث الأساسي الاستشهادات المنشأة بتنسيق المؤلف والسنة الأساسي فقط. تعالج أدوات تطبيق Zotero المستند بنمط CSL المحدد فيه؛ أما إعدادات المعاينة والتصدير أعلاه فمستقلة.',
  ),
  'No Zotero fields in this document.': (
    'Keine Zotero-Felder in diesem Dokument.',
    'لا حقول Zotero في هذا المستند.',
  ),
  '(Empty cached text)': ('(Kein Text)', '(نص فارغ)'),
  'damaged reference metadata': ('Angaben beschädigt', 'بيانات المرجع تالفة'),
  'preserved, read-only structure': (
    'Aufbau bleibt, nur lesbar',
    'بنية محفوظة للقراءة فقط',
  ),
  'Reference actions': ('Befehle für diese Quelle', 'إجراءات المرجع'),
  'Go to reference': ('Zur Stelle im Dokument', 'الانتقال إلى المرجع'),
  'Edit in Zotero…': ('In Zotero bearbeiten …', 'تحرير في Zotero…'),
  'Repair in Zotero…': ('In Zotero reparieren …', 'إصلاح في Zotero…'),
  'Edit citation': ('Zitation bearbeiten', 'تحرير الاستشهاد'),
  'Update basic bibliography': (
    'Einfaches Literaturverzeichnis aktualisieren',
    'تحديث قائمة المراجع الأساسية',
  ),
  'Update Zotero bibliography': (
    'Zotero-Literaturverzeichnis aktualisieren',
    'تحديث قائمة مراجع Zotero',
  ),
  'Convert to text (undoable)': (
    'In Text umwandeln (widerrufbar)',
    'تحويل إلى نص (يمكن التراجع)',
  ),
  'Citation at the caret': (
    'Zitation an der Schreibstelle',
    'الاستشهاد عند موضع الكتابة',
  ),
  'Bibliography at the caret': (
    'Literaturverzeichnis an der Schreibstelle',
    'قائمة المراجع عند موضع الكتابة',
  ),
  'Stored reference metadata is damaged. Repair it with Zotero or convert this reference to keep its visible text.': (
    'Die gespeicherten Angaben sind beschädigt. Reparieren Sie sie mit Zotero oder wandeln Sie die Zitation um, um ihren sichtbaren Text zu behalten.',
    'بيانات المرجع المخزّنة تالفة. أصلحها باستخدام Zotero أو حوّل المرجع للإبقاء على نصه الظاهر.',
  ),
  'This damaged reference has a structure that cannot be repaired safely here. Its original text and metadata are preserved.': (
    'Der Aufbau dieser beschädigten Zitation lässt sich hier nicht sicher reparieren. Text und Angaben bleiben, wie sie sind.',
    'بنية هذا المرجع التالف لا يمكن إصلاحها هنا بأمان. حُفظ نصه الأصلي وبياناته.',
  ),
  'Edit current reference in Zotero…': (
    'Diese Zitation in Zotero bearbeiten …',
    'تحرير المرجع الحالي في Zotero…',
  ),
  'Repair current reference in Zotero…': (
    'Diese Zitation in Zotero reparieren …',
    'إصلاح المرجع الحالي في Zotero…',
  ),
  'Edit current citation…': (
    'Diese Zitation bearbeiten …',
    'تحرير الاستشهاد الحالي…',
  ),
  'Convert to text…': ('In Text umwandeln …', 'تحويل إلى نص…'),
  'CSL JSON (up to 1 MB / 500 sources)': (
    'CSL JSON (bis 1 MB / 500 Quellen)',
    'CSL JSON (حتى 1 م.ب / 500 مصدر)',
  ),
  '{} references loaded. Search or choose sources below.': (
    '{} Quellen geladen. Suchen oder wählen Sie unten.',
    'المراجع المحمّلة: {}. ابحث أو اختر المصادر أدناه.',
  ),
  'Load references': ('Quellen laden', 'تحميل المراجع'),
  'Search imported references': (
    'Importierte Quellen durchsuchen',
    'البحث في المراجع المستوردة',
  ),
  'Title, creator, year or DOI. All words must match.': (
    'Titel, Autor, Jahr oder DOI. Alle Wörter müssen vorkommen.',
    'العنوان أو المؤلف أو السنة أو DOI. يجب أن تتطابق كل الكلمات.',
  ),
  'Clear imported reference search': (
    'Suche in importierten Quellen leeren',
    'مسح البحث في المراجع المستوردة',
  ),
  '{} of {} shown': ('{} von {} gezeigt', 'المعروض {} من {}'),
  '{} selected ({} outside these results)': (
    '{} ausgewählt ({} nicht in diesen Ergebnissen)',
    'المحدد: {} (خارج هذه النتائج: {})',
  ),
  'No imported references match this search.': (
    'Keine importierte Quelle passt zu dieser Suche.',
    'لا مراجع مستوردة تطابق هذا البحث.',
  ),
  'Insert {} selected source(s)': (
    '{} ausgewählte Quelle(n) einfügen',
    'إدراج المصادر المحددة ({})',
  ),
  'Keep Zotero formatting': (
    'Formatierung von Zotero behalten',
    'الإبقاء على تنسيق Zotero',
  ),
  'Turn off to edit the bibliography as plain text.': (
    'Schalten Sie das aus, um das Literaturverzeichnis als reinen Text zu bearbeiten.',
    'أوقفه لتحرير قائمة المراجع كنص عادي.',
  ),
  'Some source formatting is simplified: {}.': (
    'Ein Teil der Formatierung ist vereinfacht: {}.',
    'بُسّط بعض تنسيق المصدر: {}.',
  ),
  'Review before inserting': (
    'Vor dem Einfügen prüfen',
    'المراجعة قبل الإدراج',
  ),
  'Use bibliography': (
    'Literaturverzeichnis übernehmen',
    'استخدام قائمة المراجع',
  ),
  'Select at most 20 sources per citation across all tabs.': (
    'Wählen Sie höchstens 20 Quellen je Zitation, alle Karten zusammen.',
    'حدّد 20 مصدرًا على الأكثر لكل استشهاد في كل علامات التبويب.',
  ),
  'Cited references': ('Zitierte Quellen', 'المراجع المستشهد بها'),
  'Reuse references already cited in this document. Stored metadata works offline; page numbers and other citation options start fresh.': (
    'Quellen wiederverwenden, die in diesem Dokument schon zitiert sind. Das geht auch ohne Verbindung; Seitenzahlen und andere Optionen beginnen neu.',
    'أعد استخدام مراجع سبق الاستشهاد بها في هذا المستند. تعمل البيانات المخزّنة دون اتصال، وتبدأ أرقام الصفحات وسائر خيارات الاستشهاد من جديد.',
  ),
  'Search cited references': (
    'Zitierte Quellen durchsuchen',
    'البحث في المراجع المستشهد بها',
  ),
  'Clear cited reference search': (
    'Suche in zitierten Quellen leeren',
    'مسح البحث في المراجع المستشهد بها',
  ),
  '{} selected here': ('{} hier ausgewählt', 'المحدد هنا: {}'),
  '{} selected in other tabs': (
    '{} auf anderen Karten ausgewählt',
    'المحدد في علامات تبويب أخرى: {}',
  ),
  '{} selected reference(s) outside these results.': (
    '{} ausgewählte Quelle(n) nicht in diesen Ergebnissen.',
    'مراجع محددة خارج هذه النتائج: {}.',
  ),
  'No cited references in this document.': (
    'In diesem Dokument sind keine Quellen zitiert.',
    'لا مراجع مستشهد بها في هذا المستند.',
  ),
  'No cited references match this search.': (
    'Keine zitierte Quelle passt zu dieser Suche.',
    'لا مراجع مستشهد بها تطابق هذا البحث.',
  ),
  '{} citation occurrence(s)': ('{}-mal zitiert', 'مرات الاستشهاد: {}'),
  'No stored bibliographic details; retained source identity only': (
    'Keine bibliographischen Angaben gespeichert, nur die Kennung der Quelle',
    'لا تفاصيل ببليوغرافية مخزّنة؛ حُفظت هوية المصدر فقط',
  ),
  'Show citations': ('Zitationen zeigen', 'عرض الاستشهادات'),
  'Use selected sources': ('Auswahl verwenden', 'استخدام المصادر المحددة'),
  'This citation is no longer available. Close this list and open cited references again.': (
    'Diese Zitation gibt es nicht mehr. Schließen Sie die Liste und öffnen Sie die zitierten Quellen noch einmal.',
    'لم يعد هذا الاستشهاد متاحًا. أغلق هذه القائمة وأعد فتح المراجع المستشهد بها.',
  ),
  'Citation occurrences': ('Wo die Quelle zitiert ist', 'مواضع الاستشهاد'),
  '{} distinct citation field(s). A source repeated inside one citation appears once here.': (
    '{} verschiedene Zitation(en). Eine Quelle, die in einer Zitation mehrmals vorkommt, steht hier einmal.',
    'حقول استشهاد مختلفة: {}. المصدر المكرر داخل استشهاد واحد يظهر هنا مرة واحدة.',
  ),
  'Going to a citation closes the workspace without applying changes to selected sources.': (
    'Wenn Sie zu einer Zitation gehen, schließt sich das Fenster, ohne Änderungen an der Auswahl zu übernehmen.',
    'يؤدي الانتقال إلى استشهاد إلى إغلاق النافذة دون تطبيق تغييرات المصادر المحددة.',
  ),
  '(Empty citation text)': ('(Zitation ohne Text)', '(نص استشهاد فارغ)'),
  'Navigation is unavailable for this citation or document mode.': (
    'Zu dieser Zitation oder in dieser Ansicht kann nicht gesprungen werden.',
    'التنقل غير متاح لهذا الاستشهاد أو لوضع المستند هذا.',
  ),
  'Go to citation': ('Zur Zitation', 'الانتقال إلى الاستشهاد'),
  'Back to cited references': (
    'Zurück zu den zitierten Quellen',
    'العودة إلى المراجع المستشهد بها',
  ),
  'Citation selected by Zotero': (
    'Von Zotero ausgewählte Zitation',
    'الاستشهاد الذي حدده Zotero',
  ),
  'Bibliography selected by Zotero': (
    'Von Zotero ausgewähltes Literaturverzeichnis',
    'قائمة المراجع التي حددها Zotero',
  ),
  'Reference selected by Zotero': (
    'Von Zotero ausgewählte Stelle',
    'المرجع الذي حدده Zotero',
  ),
  'Document body': ('Haupttext', 'متن المستند'),
  'Endnote': ('Endnote', 'حاشية ختامية'),
  'Footnote': ('Fußnote', 'حاشية سفلية'),
  '{} · paragraph {}': ('{} · Absatz {}', '{} · الفقرة {}'),
  '{} · {} paragraphs': ('{} · {} Absätze', '{} · الفقرات: {}'),
  'The stored reference metadata is damaged. The original text below is kept until this Zotero operation finishes.': (
    'Die gespeicherten Angaben sind beschädigt. Der Text unten bleibt, bis dieser Vorgang fertig ist.',
    'بيانات المرجع المخزّنة تالفة. يبقى النص الأصلي أدناه حتى تنتهي عملية Zotero هذه.',
  ),
  '(Empty reference)': ('(Ohne Text)', '(مرجع فارغ)'),
  'Excerpt of the current document reference.': (
    'Ausschnitt aus der jetzigen Stelle im Dokument.',
    'مقتطف من مرجع المستند الحالي.',
  ),
  'Zotero is preparing this transferred reference. Its document position will be available when the import finishes.': (
    'Zotero bereitet diese übergebene Quelle vor. Ihre Stelle im Dokument steht nach dem Import fest.',
    'يجهّز Zotero هذا المرجع المنقول. سيتوفر موضعه في المستند عند انتهاء الاستيراد.',
  ),
  'Zotero is preparing a new reference. Its document position will be available when insertion finishes.': (
    'Zotero bereitet eine neue Quelle vor. Ihre Stelle im Dokument steht nach dem Einfügen fest.',
    'يجهّز Zotero مرجعًا جديدًا. سيتوفر موضعه في المستند عند انتهاء الإدراج.',
  ),
  'The formatted reference is too large.': (
    'Der formatierte Text ist zu lang.',
    'المرجع المنسّق كبير جدًا.',
  ),
  'Import at most 1 MB of CSL JSON at a time.': (
    'Es lässt sich höchstens 1 MB CSL JSON auf einmal importieren.',
    'استورد 1 م.ب على الأكثر من CSL JSON في المرة الواحدة.',
  ),
  'Paste a valid CSL JSON object or array.': (
    'Fügen Sie ein gültiges CSL-JSON-Objekt oder eine Liste davon ein.',
    'الصق كائن CSL JSON أو مصفوفة صالحة.',
  ),
  'Import between 1 and 500 CSL references.': (
    'Importieren Sie zwischen 1 und 500 CSL-Einträgen.',
    'استورد ما بين 1 و500 مرجع CSL.',
  ),
  'Each CSL reference needs a type and title.': (
    'Jeder CSL-Eintrag braucht eine Art und einen Titel.',
    'يحتاج كل مرجع CSL إلى نوع وعنوان.',
  ),
  'Zotero could not be opened on this device.': (
    'Zotero ließ sich auf diesem Gerät nicht öffnen.',
    'تعذّر فتح Zotero على هذا الجهاز.',
  ),
  'Open in Zotero': ('In Zotero öffnen', 'فتح في Zotero'),
  'Creators': ('Autoren und Mitwirkende', 'المؤلفون'),
  'Publication': ('Veröffentlichung', 'المنشور'),
  'Date': ('Datum', 'التاريخ'),
  'Publisher': ('Verlag', 'الناشر'),
  'DOI': ('DOI', 'DOI'),
  'Zotero item': ('Zotero-Eintrag', 'عنصر Zotero'),
  'Tags': ('Tags', 'الوسوم'),
  'Abstract': ('Zusammenfassung', 'الملخص'),
  'This tag filter is already active.': (
    'Nach diesem Tag wird schon gefiltert.',
    'عامل تصفية هذا الوسم مفعّل بالفعل.',
  ),
  'Reference details copied.': ('Angaben kopiert.', 'نُسخت تفاصيل المرجع.'),
  'Notes and attachments…': ('Notizen und Anhänge …', 'الملاحظات والمرفقات…'),
  'Tags ({})': ('Tags ({})', 'الوسوم ({})'),
  'Choose a tag to filter the current search.': (
    'Wählen Sie ein Tag, um die jetzige Suche zu filtern.',
    'اختر وسمًا لتصفية البحث الحالي.',
  ),
  'Close': ('Schließen', 'إغلاق'),
  'Metadata stored with this reference. No updates are fetched.': (
    'Mit dieser Quelle gespeicherte Angaben. Neuere werden nicht abgerufen.',
    'بيانات مخزّنة مع هذا المرجع. لا تُجلب أي تحديثات.',
  ),
  'Selected references': ('Ausgewählte Quellen', 'المراجع المحددة'),
  'Review references from every page. Move them to change citation order, or remove individual sources. Zotero styles may apply their own order.': (
    'Prüfen Sie die ausgewählten Quellen aller Seiten. Verschieben ändert die Reihenfolge in der Zitation. Manche Stile ordnen selbst.',
    'راجع المراجع من كل الصفحات. انقلها لتغيير ترتيب الاستشهاد أو أزل مصادر بعينها. قد تطبق أنماط Zotero ترتيبها الخاص.',
  ),
  'No references selected.': ('Keine Quellen ausgewählt.', 'لم تُحدَّد مراجع.'),
  'Move reference up': ('Nach oben', 'نقل المرجع إلى أعلى'),
  'Move reference down': ('Nach unten', 'نقل المرجع إلى أسفل'),
  'Remove selected reference': (
    'Aus der Auswahl entfernen',
    'إزالة المرجع المحدد',
  ),
  'Apply selection': ('Auswahl übernehmen', 'تطبيق التحديد'),
  'This note is too large to preview.': (
    'Diese Notiz ist zu lang für eine Vorschau.',
    'هذه الملاحظة كبيرة جدًا للمعاينة.',
  ),
  'This note contains markup that cannot be previewed safely.': (
    'Diese Notiz enthält Auszeichnungen, die sich nicht sicher zeigen lassen.',
    'تحتوي هذه الملاحظة على ترميز لا يمكن معاينته بأمان.',
  ),
  'This note is too complex to preview.': (
    'Diese Notiz ist zu verschachtelt für eine Vorschau.',
    'هذه الملاحظة معقدة جدًا للمعاينة.',
  ),
  'Copy at most 500 stored references at a time.': (
    'Es lassen sich höchstens 500 gespeicherte Quellen auf einmal kopieren.',
    'انسخ 500 مرجع مخزّن على الأكثر في المرة الواحدة.',
  ),
  'A selected reference has incomplete stored CSL metadata. Reload that reference before copying.': (
    'Einer ausgewählten Quelle fehlen gespeicherte CSL-Angaben. Laden Sie sie neu, bevor Sie kopieren.',
    'بيانات CSL المخزّنة لأحد المراجع المحددة ناقصة. أعد تحميل المرجع قبل النسخ.',
  ),
  'A stored CSL reference has an invalid ID.': (
    'Eine gespeicherte Quelle hat eine ungültige Kennung.',
    'يحمل أحد مراجع CSL المخزّنة معرّفًا غير صالح.',
  ),
  'A stored reference has malformed URI metadata. Reload that reference before copying.': (
    'Eine gespeicherte Quelle hat fehlerhafte Adressen. Laden Sie sie neu, bevor Sie kopieren.',
    'يحتوي أحد المراجع المخزّنة على بيانات عناوين غير سليمة. أعد تحميله قبل النسخ.',
  ),
  'Select at least one reference to copy.': (
    'Wählen Sie mindestens eine Quelle zum Kopieren.',
    'حدّد مرجعًا واحدًا على الأقل لنسخه.',
  ),
  'Stored CSL JSON exceeds the 1 MB import limit. Select fewer references to copy.': (
    'Das gespeicherte CSL JSON ist größer als 1 MB und ließe sich nicht importieren. Wählen Sie weniger Quellen.',
    'يتجاوز CSL JSON المخزّن حد الاستيراد البالغ 1 م.ب. حدّد مراجع أقل لنسخها.',
  ),
  'Resolve at most 10,000 Zotero source aliases at once.': (
    'Es lassen sich höchstens 10.000 Kennungen von Zotero-Quellen auf einmal zuordnen.',
    'عالج 10000 اسم بديل لمصادر Zotero على الأكثر في المرة الواحدة.',
  ),
  'Edition': ('Auflage', 'الطبعة'),
  'Volume': ('Band', 'المجلد'),
  'Issue': ('Heft', 'العدد'),
  'Pages': ('Seiten', 'الصفحات'),
  'Issued date (literal)': ('Datum (wörtlich)', 'تاريخ الإصدار (حرفي)'),
  'Issued date (raw)': ('Datum (roh)', 'تاريخ الإصدار (خام)'),
  'Issued season': ('Jahreszeit', 'موسم الإصدار'),
  'Approximate date': ('Ungefähres Datum', 'تاريخ تقريبي'),
  'Publisher place': ('Verlagsort', 'مكان النشر'),
  'ISBN': ('ISBN', 'ISBN'),
  'ISSN': ('ISSN', 'ISSN'),
  'Language': ('Sprache', 'اللغة'),
  'Reference ID': ('Kennung der Quelle', 'معرّف المرجع'),
  'Stored CSL ID': ('Gespeicherte CSL-Kennung', 'معرّف CSL المخزّن'),
  'Zotero links': ('Links zu Zotero', 'روابط Zotero'),
  'Authors': ('Autoren', 'المؤلفون'),
  'Editors': ('Herausgeber', 'المحررون'),
  'Translators': ('Übersetzer', 'المترجمون'),
  'Chairs': ('Vorsitz', 'رؤساء الجلسات'),
  'Collection editors': ('Reihenherausgeber', 'محررو السلسلة'),
  'Compilers': ('Zusammenstellung', 'الجامعون'),
  'Composers': ('Komponisten', 'الملحنون'),
  'Container authors': ('Autoren des Sammelwerks', 'مؤلفو العمل الحاوي'),
  'Contributors': ('Mitwirkende', 'المساهمون'),
  'Curators': ('Kuratoren', 'أمناء المعرض'),
  'Directors': ('Regie', 'المخرجون'),
  'Editors and translators': (
    'Herausgeber und Übersetzer',
    'المحررون والمترجمون',
  ),
  'Editorial directors': ('Redaktionsleitung', 'مديرو التحرير'),
  'Executive producers': ('Ausführende Produzenten', 'المنتجون المنفذون'),
  'Guests': ('Gäste', 'الضيوف'),
  'Hosts': ('Moderation', 'المضيفون'),
  'Illustrators': ('Illustratoren', 'الرسامون'),
  'Interviewers': ('Interviewer', 'المحاورون'),
  'Narrators': ('Erzähler', 'الرواة'),
  'Organizers': ('Veranstalter', 'المنظمون'),
  'Original authors': ('Ursprüngliche Autoren', 'المؤلفون الأصليون'),
  'Performers': ('Darsteller', 'المؤدون'),
  'Producers': ('Produzenten', 'المنتجون'),
  'Recipients': ('Empfänger', 'المستلمون'),
  'Reviewed authors': ('Rezensierte Autoren', 'المؤلفون المراجَعون'),
  'Script writers': ('Drehbuch', 'كتّاب السيناريو'),
  'Series creators': ('Urheber der Reihe', 'مبتكرو السلسلة'),
  'Issued date': ('Erscheinungsdatum', 'تاريخ الإصدار'),
  'Stored URI metadata': ('Gespeicherte Adressen', 'بيانات العناوين المخزّنة'),
  'Source linkage': ('Verknüpfung', 'ارتباط المصدر'),
  'Use a shorter tag search without control characters.': (
    'Verwenden Sie einen kürzeren Suchbegriff ohne Steuerzeichen.',
    'استخدم عبارة بحث أقصر دون أحرف تحكم.',
  ),
  'Could not load tags. Try searching again when Zotero is available.': (
    'Die Tags ließen sich nicht laden. Suchen Sie noch einmal, wenn Zotero erreichbar ist.',
    'تعذّر تحميل الوسوم. أعد البحث عندما يتاح Zotero.',
  ),
  'Browse tags': ('Tags ansehen', 'تصفح الوسوم'),
  'Choose tags to require every selected name. Zotero usage counts may cover the whole library, including notes and attachments.': (
    'Wählen Sie Tags, die alle vorkommen müssen. Die Zahlen von Zotero gelten oft für die ganze Bibliothek mit Notizen und Anhängen.',
    'اختر وسومًا يلزم توفرها جميعًا. قد تشمل أعداد الاستخدام في Zotero المكتبة كلها، بما فيها الملاحظات والمرفقات.',
  ),
  'Search tag names': ('Tags suchen', 'البحث في أسماء الوسوم'),
  'Search tags': ('Tags suchen', 'بحث في الوسوم'),
  'Match tag names': ('Namen, die', 'مطابقة أسماء الوسوم'),
  'Containing the search': (
    'den Suchbegriff enthalten',
    'تحتوي على عبارة البحث',
  ),
  'Starting with the search': (
    'mit dem Suchbegriff beginnen',
    'تبدأ بعبارة البحث',
  ),
  '{} tag filters selected': ('{} Tags ausgewählt', 'الوسوم المحددة: {}'),
  'Remove selected tag {}': (
    'Ausgewähltes Tag {} entfernen',
    'إزالة الوسم المحدد {}',
  ),
  'No tags match this search.': (
    'Kein Tag passt zu dieser Suche.',
    'لا وسوم تطابق هذا البحث.',
  ),
  '{} items reported by Zotero': (
    '{} Einträge laut Zotero',
    'عدد العناصر بحسب Zotero: {}',
  ),
  'Page {}': ('Seite {}', 'الصفحة {}'),
  'Previous tags': ('Vorige Tags', 'الوسوم السابقة'),
  'Next tags': ('Weitere Tags', 'الوسوم التالية'),
  'Apply tags': ('Tags übernehmen', 'تطبيق الوسوم'),
  'Zotero desktop reported an error. No document changes were applied.': (
    'Zotero hat einen Fehler gemeldet. Das Dokument wurde nicht geändert.',
    'أبلغ تطبيق Zotero عن خطأ. لم تُطبَّق أي تغييرات على المستند.',
  ),
  'The Zotero desktop request did not finish. No document changes were applied.': (
    'Die Anfrage an Zotero wurde nicht fertig. Das Dokument wurde nicht geändert.',
    'لم يكتمل الطلب إلى تطبيق Zotero. لم تُطبَّق أي تغييرات على المستند.',
  ),
  'Zotero desktop could not complete this citing request.': (
    'Zotero konnte diesen Vorgang nicht abschließen.',
    'تعذّر على تطبيق Zotero إكمال طلب الاستشهاد هذا.',
  ),
  'Zotero requested a document operation this editor does not support.': (
    'Zotero wollte etwas am Dokument tun, das dieser Editor nicht kann.',
    'طلب Zotero عملية على المستند لا يدعمها هذا المحرر.',
  ),
  'The document changed or this Zotero operation could not be applied safely.': (
    'Das Dokument hat sich geändert, oder der Vorgang ließ sich nicht sicher ausführen.',
    'تغيّر المستند أو تعذّر تطبيق عملية Zotero هذه بأمان.',
  ),
  'Zotero is already processing a document. Finish that operation before trying again.':
      (
        'Zotero bearbeitet schon ein Dokument. Schließen Sie das erst ab.',
        'يعالج Zotero مستندًا بالفعل. أكمل تلك العملية قبل المحاولة مجددًا.',
      ),
  'The Zotero operation was cancelled. No document changes were applied.': (
    'Der Vorgang wurde abgebrochen. Das Dokument wurde nicht geändert.',
    'أُلغيت عملية Zotero. لم تُطبَّق أي تغييرات على المستند.',
  ),
  'The Zotero citing transaction returned an invalid command or document response.': (
    'Zotero hat einen ungültigen Befehl oder eine ungültige Antwort geschickt.',
    'أرجعت معاملة الاستشهاد في Zotero أمرًا أو ردًا غير صالح.',
  ),
  'The Zotero citing transaction exceeded the supported document or request size.': (
    'Das Dokument oder die Anfrage ist zu groß für die Zusammenarbeit mit Zotero.',
    'تجاوزت معاملة الاستشهاد في Zotero الحجم المدعوم للمستند أو الطلب.',
  ),
  'Only a local Zotero client can probe the desktop.': (
    'Nur eine Verbindung auf diesem Computer kann nach Zotero suchen.',
    'لا يمكن فحص تطبيق Zotero إلا من عميل محلي.',
  ),
  'Zotero desktop does not use a Web API key.': (
    'Zotero auf diesem Computer braucht keinen API-Schlüssel.',
    'لا يستخدم تطبيق Zotero مفتاح Web API.',
  ),
  'Enter a Zotero API key to connect your library.': (
    'Geben Sie einen API-Schlüssel von Zotero ein, um Ihre Bibliothek zu verbinden.',
    'أدخل مفتاح Zotero API للاتصال بمكتبتك.',
  ),
  'This saved search is no longer available. Refresh saved searches and choose again.': (
    'Diese gespeicherte Suche gibt es nicht mehr. Aktualisieren Sie die Suchen und wählen Sie neu.',
    'لم يعد هذا البحث المحفوظ متاحًا. حدّث عمليات البحث المحفوظة واختر من جديد.',
  ),
  'Saved searches require a Zotero desktop connection.': (
    'Gespeicherte Suchen gibt es nur mit Zotero auf diesem Computer.',
    'تتطلب عمليات البحث المحفوظة اتصالًا بتطبيق Zotero.',
  ),
  'Zotero desktop library changed. Reconnect to its local library.': (
    'Die Bibliothek auf diesem Computer hat gewechselt. Verbinden Sie sie neu.',
    'تغيّرت مكتبة تطبيق Zotero. أعد الاتصال بمكتبته المحلية.',
  ),
  'The Zotero notes and attachments response is too large.': (
    'Zotero hat zu viele Notizen und Anhänge auf einmal geschickt.',
    'رد Zotero بالملاحظات والمرفقات كبير جدًا.',
  ),
  'This Zotero desktop does not provide a database identity and library version. Use Zotero 10 or later and reconnect to export or format these sources safely. Individual previews and metadata refresh remain available.': (
    'Dieses Zotero gibt nicht an, um welche Datenbank und welchen Stand es sich handelt. Verwenden Sie Zotero 10 oder neuer und verbinden Sie es neu, um diese Quellen sicher zu exportieren oder zu formatieren. Einzelne Vorschauen und das Aktualisieren der Angaben gehen weiterhin.',
    'لا يقدّم تطبيق Zotero هذا هوية قاعدة البيانات وإصدار المكتبة. استخدم Zotero 10 أو أحدث وأعد الاتصال لتصدير هذه المصادر أو تنسيقها بأمان. تبقى المعاينات المنفردة وتحديث البيانات متاحة.',
  ),
  'The Zotero library changed while preparing the selection. Try again; existing citations were kept.': (
    'Die Bibliothek hat sich währenddessen geändert. Versuchen Sie es noch einmal; die vorhandenen Zitationen sind geblieben.',
    'تغيّرت مكتبة Zotero أثناء تجهيز التحديد. أعد المحاولة؛ بقيت الاستشهادات الحالية كما هي.',
  ),
  'Zotero did not return the selected source identities. Check the connected library; existing citations were kept.': (
    'Zotero hat die ausgewählten Quellen nicht geliefert. Prüfen Sie die verbundene Bibliothek; die vorhandenen Zitationen sind geblieben.',
    'لم يُرجع Zotero هويات المصادر المحددة. تحقق من المكتبة المتصلة؛ بقيت الاستشهادات الحالية كما هي.',
  ),
  'Zotero requested a pause. Try again after the retry period.': (
    'Zotero bittet um eine Pause. Versuchen Sie es danach noch einmal.',
    'طلب Zotero التوقف مؤقتًا. حاول مرة أخرى بعد انقضاء المهلة.',
  ),
  'Could not reach Zotero desktop. Open Zotero on this computer and try again.': (
    'Zotero ist auf diesem Computer nicht erreichbar. Öffnen Sie es und versuchen Sie es noch einmal.',
    'تعذّر الوصول إلى تطبيق Zotero. افتح Zotero على هذا الحاسوب وأعد المحاولة.',
  ),
  'Could not reach Zotero. Check the connection and try again.': (
    'Zotero ist nicht erreichbar. Prüfen Sie die Verbindung und versuchen Sie es noch einmal.',
    'تعذّر الوصول إلى Zotero. تحقق من الاتصال وأعد المحاولة.',
  ),
  'Zotero denied access. Check the API key and its library permissions.': (
    'Zotero hat den Zugriff verweigert. Prüfen Sie den API-Schlüssel und seine Rechte für die Bibliothek.',
    'رفض Zotero الوصول. تحقق من مفتاح API وأذوناته للمكتبة.',
  ),
  'Zotero returned an unexpected response. Try again later.': (
    'Zotero hat unerwartet geantwortet. Versuchen Sie es später noch einmal.',
    'أرجع Zotero ردًا غير متوقع. حاول مرة أخرى لاحقًا.',
  ),
  'Filter with at most 20 Zotero tags.': (
    'Filtern Sie nach höchstens 20 Tags.',
    'صفِّ حسب 20 وسمًا على الأكثر.',
  ),
  'Use Zotero tags of at most 256 characters without control characters.': (
    'Ein Tag darf höchstens 256 Zeichen und keine Steuerzeichen haben.',
    'استخدم وسوم Zotero لا يزيد طولها على 256 حرفًا ودون أحرف تحكم.',
  ),
  'Use at most 2,048 characters across Zotero tags.': (
    'Alle Tags zusammen dürfen höchstens 2.048 Zeichen haben.',
    'استخدم 2048 حرفًا على الأكثر في مجموع وسوم Zotero.',
  ),
  'Use valid Unicode text for Zotero tags.': (
    'Tags müssen aus gültigem Unicode-Text bestehen.',
    'استخدم نص Unicode صالحًا لوسوم Zotero.',
  ),
  'Enter a nonempty Zotero tag.': (
    'Geben Sie ein Tag ein.',
    'أدخل وسمًا غير فارغ.',
  ),
  'The local library alias has no persistent item URI.': (
    'Die Bibliothek auf dem Computer hat keine dauerhafte Adresse für Einträge.',
    'لا يحمل الاسم البديل للمكتبة المحلية عنوانًا دائمًا للعناصر.',
  ),
  'This local item has no persistent Zotero URI.': (
    'Dieser Eintrag hat keine dauerhafte Adresse in Zotero.',
    'لا يحمل هذا العنصر المحلي عنوان Zotero دائمًا.',
  ),
  'The formatted reference is too complex.': (
    'Der formatierte Text ist zu verschachtelt.',
    'المرجع المنسّق معقد جدًا.',
  ),
  'The formatted reference contains an unsupported HTML entity.': (
    'Der formatierte Text enthält ein HTML-Zeichen, das Studio nicht kennt.',
    'يحتوي المرجع المنسّق على كيان HTML غير مدعوم.',
  ),
  'Zotero returned malformed formatted text. The existing field was kept.': (
    'Zotero hat fehlerhaft formatierten Text geschickt. Das vorhandene Feld ist geblieben.',
    'أرجع Zotero نصًا منسّقًا غير سليم. بقي الحقل الحالي كما هو.',
  ),
  'The formatted reference has too many text spans.': (
    'Der formatierte Text besteht aus zu vielen Teilen.',
    'يحتوي المرجع المنسّق على مقاطع نصية كثيرة جدًا.',
  ),
  'Body': ('Haupttext', 'المتن'),
  'Header': ('Kopfzeile', 'رأس الصفحة'),
  'Footer': ('Fußzeile', 'تذييل الصفحة'),
  'First-page header': ('Kopfzeile der ersten Seite', 'رأس الصفحة الأولى'),
  'First-page footer': ('Fußzeile der ersten Seite', 'تذييل الصفحة الأولى'),
  'Even-page header': ('Kopfzeile gerader Seiten', 'رأس الصفحات الزوجية'),
  'Even-page footer': ('Fußzeile gerader Seiten', 'تذييل الصفحات الزوجية'),
  'section {}': ('Abschnitt {}', 'المقطع {}'),
  'paragraph {}': ('Absatz {}', 'الفقرة {}'),
  'Footnote {}': ('Fußnote {}', 'حاشية سفلية {}'),
  'Endnote {}': ('Endnote {}', 'حاشية ختامية {}'),
  'Footnote (custom mark)': (
    'Fußnote (eigenes Zeichen)',
    'حاشية سفلية (علامة مخصصة)',
  ),
  'Endnote (custom mark)': (
    'Endnote (eigenes Zeichen)',
    'حاشية ختامية (علامة مخصصة)',
  ),
  'Footnote (source ID {})': (
    'Fußnote (Kennung {})',
    'حاشية سفلية (المعرّف {})',
  ),
  'Endnote (source ID {})': (
    'Endnote (Kennung {})',
    'حاشية ختامية (المعرّف {})',
  ),
  'Comment {}': ('Kommentar {}', 'تعليق {}'),
  'citation': ('Zitation', 'استشهاد'),
  'bibliography': ('Literaturverzeichnis', 'قائمة مراجع'),
  'page': ('Seite', 'صفحة'),
  'chapter': ('Kapitel', 'فصل'),
  'section': ('Abschnitt', 'قسم'),
  'paragraph': ('Absatz', 'فقرة'),
  'volume': ('Band', 'مجلد'),
  'figure': ('Abbildung', 'شكل'),
  'book': ('Buch', 'كتاب'),
  'bookSection': ('Buchteil', 'فصل من كتاب'),
  'journalArticle': ('Zeitschriftenartikel', 'مقال في مجلة'),
  'magazineArticle': ('Magazinartikel', 'مقال في مجلة عامة'),
  'newspaperArticle': ('Zeitungsartikel', 'مقال في صحيفة'),
  'conferencePaper': ('Konferenzbeitrag', 'ورقة مؤتمر'),
  'thesis': ('Dissertation', 'أطروحة'),
  'report': ('Bericht', 'تقرير'),
  'webpage': ('Webseite', 'صفحة ويب'),
  'blogPost': ('Blogbeitrag', 'تدوينة'),
  'encyclopediaArticle': ('Enzyklopädieartikel', 'مقال موسوعي'),
  'dictionaryEntry': ('Wörterbucheintrag', 'مدخل معجم'),
  'manuscript': ('Manuskript', 'مخطوطة'),
  'letter': ('Brief', 'رسالة'),
  'interview': ('Interview', 'مقابلة'),
  'presentation': ('Vortrag', 'عرض تقديمي'),
  'preprint': ('Preprint', 'نسخة أولية'),
  'document': ('Dokument', 'وثيقة'),
  'dataset': ('Datensatz', 'مجموعة بيانات'),
  'map': ('Karte', 'خريطة'),
  'Paste CSL JSON from Zotero or manifest.json from a CrispZotLib ZIP. This imports citation metadata only. Records without a Zotero item URI remain offline references.': (
    'Fügen Sie CSL JSON aus Zotero oder die manifest.json aus einem ZIP von CrispZotLib ein. Das übernimmt nur die Angaben zu den Titeln. Einträge ohne Zotero-Adresse bleiben Verweise ohne Verbindung.',
    'ألصق CSL JSON من Zotero أو ملف manifest.json من ملف ZIP الخاص بـ CrispZotLib. يستورد ذلك بيانات الاستشهاد فقط. تبقى السجلات بلا معرّف Zotero مراجع غير متصلة.',
  ),
  'Choose references': ('Titel wählen', 'اختيار المراجع'),
  'All references': ('Alle Titel', 'كل المراجع'),
  'Select up to 500 records with the CLI first': (
    'Wählen Sie erst auf der Kommandozeile höchstens 500 Einträge aus',
    'اختر أولًا ما لا يزيد على 500 سجل عبر سطر الأوامر',
  ),
  'Open CrispZotLib ZIP': (
    'ZIP von CrispZotLib öffnen',
    'فتح ملف ZIP من CrispZotLib',
  ),
  'The file provider could not read this ZIP.': (
    'Dieses ZIP ließ sich an seinem Speicherort nicht lesen.',
    'تعذّرت قراءة ملف ZIP هذا من موقع حفظه.',
  ),
  'The selected ZIP is damaged or incomplete.': (
    'Das gewählte ZIP ist beschädigt oder unvollständig.',
    'ملف ZIP المحدد تالف أو غير مكتمل.',
  ),
  'Invalid Zotero key.': (
    'Ungültiger Zotero-Schlüssel.',
    'مفتاح Zotero غير صالح.',
  ),
  'Unsupported CrispZotLib format.': (
    'Dieses Format von CrispZotLib wird nicht unterstützt.',
    'تنسيق CrispZotLib غير مدعوم.',
  ),
  'Missing collection name.': (
    'Einer Sammlung fehlt der Name.',
    'اسم إحدى المجموعات مفقود.',
  ),
  'Invalid collection hierarchy.': (
    'Die Ordnung der Sammlungen ist ungültig.',
    'تسلسل المجموعات غير صالح.',
  ),
  'Invalid record or collection.': (
    'Ungültiger Eintrag oder ungültige Sammlung.',
    'سجل أو مجموعة غير صالحة.',
  ),
  'Invalid stored attachment.': (
    'Ungültiger gespeicherter Anhang.',
    'مرفق محفوظ غير صالح.',
  ),
  'Invalid note.': ('Ungültige Notiz.', 'ملاحظة غير صالحة.'),
  'Invalid annotation position.': (
    'Ungültige Stelle einer Anmerkung.',
    'موضع تعليق غير صالح.',
  ),
  'Invalid attachment inventory.': (
    'Die Liste der Anhänge ist ungültig.',
    'قائمة المرفقات غير صالحة.',
  ),
  'Invalid citation index.': (
    'Das Verzeichnis der Zitate ist ungültig.',
    'فهرس الاستشهادات غير صالح.',
  ),
  'Invalid citation metadata.': (
    'Ungültige Angaben zu einem Titel.',
    'بيانات استشهاد غير صالحة.',
  ),
  'The selected ZIP exceeds the size limit.': (
    'Das gewählte ZIP ist zu groß.',
    'ملف ZIP المحدد يتجاوز الحجم المسموح.',
  ),
  'The ZIP changed size during the read.': (
    'Die Größe des ZIP hat sich beim Lesen geändert.',
    'تغيّر حجم ملف ZIP أثناء القراءة.',
  ),
  'Incomplete ZIP file.': ('Das ZIP ist unvollständig.', 'ملف ZIP غير مكتمل.'),
  'Library exceeds 256 MiB.': (
    'Die Bibliothek ist größer als 256 MiB.',
    'المكتبة أكبر من 256 ميبيبايت.',
  ),
  'Invalid stored ZIP entry.': (
    'Ungültige Datei im ZIP.',
    'ملف غير صالح داخل ZIP.',
  ),
  'Missing library manifest.': (
    'Im ZIP fehlt das Verzeichnis der Bibliothek.',
    'بيان المكتبة مفقود في ملف ZIP.',
  ),
  'Unexpected ZIP contents.': (
    'Unerwarteter Inhalt im ZIP.',
    'محتوى غير متوقع في ملف ZIP.',
  ),
  'Unknown collection key.': ('Unbekannte Sammlung.', 'مجموعة غير معروفة.'),
  'No match for the requested selection.': (
    'Zu dieser Auswahl gibt es nichts.',
    'لا نتائج مطابقة لهذا الاختيار.',
  ),
  'Manifest too large.': (
    'Das Verzeichnis der Bibliothek ist zu groß.',
    'بيان المكتبة كبير جدًا.',
  ),
  'Select up to 500 sources.': (
    'Wählen Sie höchstens 500 Quellen.',
    'اختر 500 مصدر كحد أقصى.',
  ),
  'Select 1–500 sources within 1 MiB.': (
    'Wählen Sie 1 bis 500 Quellen, zusammen höchstens 1 MiB.',
    'اختر من 1 إلى 500 مصدر ضمن 1 ميبيبايت.',
  ),
  'A manifest alone cannot verify stored files.': (
    'Mit dem Verzeichnis allein lassen sich die gespeicherten Dateien nicht prüfen.',
    'لا يمكن التحقق من الملفات المحفوظة بالبيان وحده.',
  ),
};
