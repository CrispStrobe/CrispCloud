/// German labels for the editor's own review, proofing and notes chrome,
/// keyed by the English text each `_s(english, arabic)` call site authors.
///
/// Terminology follows the Studio's German chrome: "Rechtschreibung",
/// "Grammatik", "Prüfen", "Hinweis/Hinweise" for findings and issues,
/// "Übernehmen/Ablehnen" for tracked changes. Phrases built from values
/// (counts, names) carry their German inline instead; see
/// [OfficeUiLanguage.phrase]. `office_german_strings_test.dart` keeps this
/// table complete for every English label in those files.
const Map<String, String> officeGerman = <String, String>{
  // Review pane: header, tabs and live checking.
  'Review': 'Überprüfen',
  'Thesaurus (Shift+F7)': 'Thesaurus (Umschalt+F7)',
  'More review options': 'Weitere Überprüfungsoptionen',
  'Close review pane': 'Überprüfungsbereich schließen',
  'Writing': 'Schreiben',
  'Changes': 'Änderungen',
  'Language downloads': 'Sprachdownloads',
  'Check as you type': 'Während der Eingabe prüfen',
  'Check document': 'Dokument prüfen',
  'Document language': 'Dokumentsprache',
  'Show': 'Anzeigen',
  'All findings': 'Alle Hinweise',
  'Spelling': 'Rechtschreibung',
  'Grammar': 'Grammatik',
  'Writing style': 'Schreibstil',
  'All shown findings': 'Alle angezeigten Hinweise',
  'New results will appear here.': 'Neue Ergebnisse werden hier angezeigt.',
  'No findings match this filter.': 'Keine Hinweise entsprechen diesem Filter.',
  'No issues found by the configured providers.':
      'Die eingerichteten Prüfwerkzeuge haben keine Hinweise gefunden.',
  'No findings to display. Check coverage above.':
      'Keine Hinweise anzuzeigen. Prüfen Sie oben den Prüfumfang.',
  'Waiting for the next check.': 'Warten auf die nächste Prüfung.',
  'Review ignored findings again': 'Ignorierte Hinweise erneut prüfen',
  'Restore ignored occurrences, words, and rules. Personal dictionary entries stay unchanged.':
      'Ignorierte Stellen, Wörter und Regeln wiederherstellen. Einträge im persönlichen Wörterbuch bleiben unverändert.',
  'The document check could not finish. Try Check document again.':
      'Die Dokumentprüfung konnte nicht abgeschlossen werden. Wählen Sie erneut „Dokument prüfen“.',
  'This location cannot be selected on the canvas. Review it here.':
      'Diese Stelle kann im Dokument nicht ausgewählt werden. Prüfen Sie sie hier.',
  'Correction applied. Undo is available.':
      'Korrektur übernommen. Rückgängig machen ist möglich.',
  'The text changed or is protected. Check it again before correcting.':
      'Der Text wurde geändert oder ist geschützt. Prüfen Sie ihn vor der Korrektur erneut.',
  'Corrections are unavailable for this text in the current editing mode.':
      'Für diesen Text sind im aktuellen Bearbeitungsmodus keine Korrekturen verfügbar.',
  'Show in document': 'Im Dokument anzeigen',
  'Ignore once': 'Einmal ignorieren',
  'Ignore word': 'Wort ignorieren',
  'Add to dictionary': 'Zum Wörterbuch hinzufügen',
  'Ignore rule': 'Regel ignorieren',
  'insertion point': 'Einfügemarke',
  'Delete': 'Löschen',
  'Use space': 'Leerzeichen verwenden',
  'Use nonbreaking space': 'Geschütztes Leerzeichen verwenden',
  'Use narrow nonbreaking space': 'Schmales geschütztes Leerzeichen verwenden',
  'Use tab': 'Tabulator verwenden',

  // Language and checking settings of the selected text.
  'Select document text': 'Dokumenttext auswählen',
  'Mixed languages': 'Mehrere Sprachen',
  'Selected text': 'Ausgewählter Text',
  'Current paragraph': 'Aktueller Absatz',
  'Language and checking': 'Sprache und Prüfung',
  'Applies to the selected text.': 'Gilt für den ausgewählten Text.',
  'Applies to the current paragraph.': 'Gilt für den aktuellen Absatz.',
  'Selected text language': 'Sprache des ausgewählten Texts',
  'Paragraph language': 'Absatzsprache',
  'Use inherited language': 'Geerbte Sprache verwenden',
  'Check this text': 'Diesen Text prüfen',
  'Mixed checking settings. Turn on to check all selected text.':
      'Unterschiedliche Prüfeinstellungen. Einschalten, um den gesamten ausgewählten Text zu prüfen.',
  'Spelling, grammar, and writing suggestions':
      'Rechtschreibung, Grammatik und Schreibvorschläge',
  'Select editable document text to change these settings.':
      'Wählen Sie bearbeitbaren Dokumenttext aus, um diese Einstellungen zu ändern.',
  'Detected': 'Erkannt',
  'Apply detected language': 'Erkannte Sprache übernehmen',
  'Text checking settings updated. Undo is available.':
      'Prüfeinstellungen für den Text aktualisiert. Rückgängig machen ist möglich.',
  'Text checking settings are already up to date.':
      'Die Prüfeinstellungen für den Text sind bereits aktuell.',
  'The text or selection changed, or editing is unavailable. Choose the text again.':
      'Der Text oder die Auswahl wurde geändert, oder Bearbeiten ist nicht möglich. Wählen Sie den Text erneut aus.',
  'several languages': 'mehrere Sprachen',
  'Latin text': 'Lateinische Schrift',
  'Arabic text': 'Arabische Schrift',
  'Hebrew text': 'Hebräische Schrift',
  'Cyrillic text': 'Kyrillische Schrift',
  'Greek text': 'Griechische Schrift',
  'Other text': 'Andere Schrift',
  'Arabic': 'Arabisch',
  'German': 'Deutsch',
  'Greek': 'Griechisch',
  'English': 'Englisch',
  'Spanish': 'Spanisch',
  'Persian': 'Persisch',
  'French': 'Französisch',
  'Hebrew': 'Hebräisch',
  'Italian': 'Italienisch',
  'Kurdish': 'Kurdisch',
  'Latin': 'Latein',
  'Dutch': 'Niederländisch',
  'Polish': 'Polnisch',
  'Pashto': 'Paschtu',
  'Portuguese': 'Portugiesisch',
  'Russian': 'Russisch',
  'Sindhi': 'Sindhi',
  'Turkish': 'Türkisch',
  'Uyghur': 'Uigurisch',
  'Ukrainian': 'Ukrainisch',
  'Urdu': 'Urdu',
  'Yiddish': 'Jiddisch',

  // Tracked changes in the review pane and dialog.
  'Review updated. Undo restores the previous changes.':
      'Überprüfung aktualisiert. Rückgängig stellt die vorherigen Änderungen wieder her.',
  'This change cannot be selected on the canvas. Review its details here.':
      'Diese Änderung kann im Dokument nicht ausgewählt werden. Prüfen Sie die Details hier.',
  'This change is available here, but its story cannot be selected in the current canvas.':
      'Diese Änderung ist hier verfügbar, ihr Textbereich kann im aktuellen Dokument aber nicht ausgewählt werden.',
  'Track text changes': 'Textänderungen nachverfolgen',
  'Reviewer for new changes': 'Prüfer für neue Änderungen',
  'Set reviewer': 'Prüfer festlegen',
  'Reviewer name': 'Name des Prüfers',
  'Set author': 'Autor festlegen',
  'Filter changes': 'Änderungen filtern',
  'Search changes': 'Änderungen durchsuchen',
  'Clear search': 'Suche löschen',
  'Author': 'Autor',
  'All authors': 'Alle Autoren',
  'Unknown author': 'Unbekannter Autor',
  'Change type': 'Änderungsart',
  'All change types': 'Alle Änderungsarten',
  'Insertions': 'Einfügungen',
  'Deletions': 'Löschungen',
  'Clear filters': 'Filter zurücksetzen',
  '0 shown changes': 'Keine Änderungen angezeigt',
  'No pending tracked changes. Turn on tracking to review future text edits.':
      'Keine offenen nachverfolgten Änderungen. Schalten Sie die Nachverfolgung ein, um künftige Textänderungen zu prüfen.',
  'No pending tracked changes.': 'Keine offenen nachverfolgten Änderungen.',
  'No changes match these filters.':
      'Keine Änderungen entsprechen diesen Filtern.',
  'Only the changes matching these filters are included. Undo restores the whole batch.':
      'Nur die Änderungen, die diesen Filtern entsprechen, sind enthalten. Rückgängig stellt den gesamten Vorgang wieder her.',
  'All shown changes': 'Alle angezeigten Änderungen',
  'Accept or reject applies to both locations of this move.':
      'Übernehmen oder Ablehnen gilt für beide Stellen dieser Verschiebung.',
  'Accept keeps current formatting. Reject restores previous formatting.':
      'Übernehmen behält die aktuelle Formatierung bei. Ablehnen stellt die vorherige Formatierung wieder her.',
  'Accept': 'Übernehmen',
  'Reject': 'Ablehnen',
  'Accept change': 'Änderung übernehmen',
  'Reject change': 'Änderung ablehnen',
  'Previous shown change': 'Vorherige angezeigte Änderung',
  'Next shown change': 'Nächste angezeigte Änderung',
  'Paragraph preview': 'Absatzvorschau',
  'Preview only. Changing this view does not accept or reject changes.':
      'Nur Vorschau. Eine andere Ansicht übernimmt oder verwirft keine Änderungen.',
  'Final text': 'Endgültiger Text',
  'Original text': 'Ursprünglicher Text',
  'All markup text': 'Text mit allen Markierungen',
  'A change in this paragraph is stale or conflicted. The stored text is shown; final and original previews are unavailable.':
      'Eine Änderung in diesem Absatz ist veraltet oder steht im Konflikt. Der gespeicherte Text wird angezeigt; Vorschauen des endgültigen und des ursprünglichen Texts sind nicht verfügbar.',
  '(empty text)': '(leerer Text)',
  'Date unavailable': 'Datum nicht verfügbar',
  'Undo': 'Rückgängig',
  'Redo': 'Wiederholen',
  'Previous': 'Zurück',
  'Next': 'Weiter',

  // Document review dialog: comparison.
  'Document review': 'Dokumentüberprüfung',
  'Close': 'Schließen',
  'Tracked changes': 'Nachverfolgte Änderungen',
  'Compare documents': 'Dokumente vergleichen',
  'Could not open document': 'Dokument konnte nicht geöffnet werden',
  'The current document changed during comparison. Compare again.':
      'Das aktuelle Dokument wurde während des Vergleichs geändert. Vergleichen Sie erneut.',
  'Comparison could not finish':
      'Der Vergleich konnte nicht abgeschlossen werden',
  'Comparison report copied as JSON.': 'Vergleichsbericht als JSON kopiert.',
  'Comparison report exported.': 'Vergleichsbericht exportiert.',
  'Original': 'Original',
  'Revised': 'Überarbeitet',
  'Choose a document': 'Dokument auswählen',
  'Current editor document': 'Aktuelles Dokument im Editor',
  'Choose file': 'Datei auswählen',
  'Use current': 'Aktuelles verwenden',
  'Swap documents': 'Dokumente tauschen',
  'Ignore case': 'Groß-/Kleinschreibung ignorieren',
  'Ignore whitespace': 'Leerraum ignorieren',
  'Compare formatting': 'Formatierung vergleichen',
  'Comparison options': 'Vergleichsoptionen',
  'Compare': 'Vergleichen',
  'This report is out of date. Compare again before exporting.':
      'Dieser Bericht ist veraltet. Vergleichen Sie vor dem Exportieren erneut.',
  'Choose an original and a revised document, then compare. Both documents stay unchanged. Final text hides pending deletions; original text hides pending insertions.':
      'Wählen Sie ein Original und ein überarbeitetes Dokument aus und vergleichen Sie sie. Beide Dokumente bleiben unverändert. Der endgültige Text blendet offene Löschungen aus, der ursprüngliche Text offene Einfügungen.',
  'Side by side': 'Nebeneinander',
  'Inline markup': 'Markierungen im Text',
  'Changes only': 'Nur Änderungen',
  'Copy JSON report': 'JSON-Bericht kopieren',
  'Export report': 'Bericht exportieren',
  'Search comparison': 'Vergleich durchsuchen',
  'All differences': 'Alle Unterschiede',
  'Previous difference': 'Vorheriger Unterschied',
  'Next difference': 'Nächster Unterschied',
  'Show all differences': 'Alle Unterschiede anzeigen',
  'No differences match these filters.':
      'Keine Unterschiede entsprechen diesen Filtern.',
  'No differences in the compared content with these options.':
      'Mit diesen Optionen gibt es keine Unterschiede im verglichenen Inhalt.',
  'Unchanged': 'Unverändert',
  'Inserted': 'Eingefügt',
  'Deleted': 'Gelöscht',
  'Modified': 'Geändert',
  'Formatting': 'Formatierung',
  'Structure': 'Struktur',

  // Notes pane.
  'Checking document…': 'Dokument wird geprüft …',
  'Waiting for a pause in typing…': 'Warten auf eine Eingabepause …',
  'Check as you type is paused.':
      'Die Prüfung während der Eingabe ist angehalten.',
  'Check document (F7)': 'Dokument prüfen (F7)',
  'Previous suggestion': 'Vorheriger Vorschlag',
  'Next suggestion': 'Nächster Vorschlag',
  'Remove': 'Entfernen',
  'Finish composing before correcting.':
      'Schließen Sie die Eingabe ab, bevor Sie korrigieren.',
  'Corrections are unavailable for this text.':
      'Für diesen Text sind keine Korrekturen verfügbar.',
  'Notes': 'Fuß- und Endnoten',
  '+ Footnote': '+ Fußnote',
  '+ Endnote': '+ Endnote',
  'No notes': 'Keine Fuß- oder Endnoten',
  'custom': 'benutzerdefiniert',
  'Review changes': 'Änderungen prüfen',
  'Revisions': 'Überarbeitungen',
  'No revisions': 'Keine Überarbeitungen',

  // Status bar.
  'Language': 'Sprache',
  'Mixed': 'Gemischt',
  'Checking…': 'Wird geprüft …',
  'Waiting to check…': 'Warten auf Prüfung …',
  'Live checking paused': 'Prüfung während der Eingabe angehalten',
  'Not checked yet': 'Noch nicht geprüft',
  'No writing issues': 'Keine Schreibhinweise',

  // Thesaurus, and the dialog for spelling and grammar.
  'Also matched': 'Auch gefunden',
  'Meaning': 'Bedeutung',
  'Thesaurus sources and licenses': 'Quellen und Lizenzen des Thesaurus',
  'The lookup could not finish. Try again.':
      'Das Nachschlagen ging nicht zu Ende. Versuchen Sie es noch einmal.',
  'The bundled notices could not be verified. Reinstall the thesaurus pack.':
      'Die mitgelieferten Hinweise ließen sich nicht prüfen. Installieren Sie den Thesaurus neu.',
  'Loading source notices': 'Hinweise zu den Quellen werden geladen',
  'Close sources': 'Quellen schließen',
  'Thesaurus': 'Thesaurus',
  'Close thesaurus': 'Thesaurus schließen',
  'Looking up alternatives': 'Alternativen werden gesucht',
  'Look up in': 'Nachschlagen in',
  'Select a word or a short phrase in one paragraph.':
      'Markieren Sie ein Wort oder eine kurze Wendung in einem Absatz.',
  'The selection or thesaurus has changed. Close this dialog and look up the text again.':
      'Die Auswahl oder der Thesaurus hat sich geändert. Schließen Sie den Dialog und schlagen Sie noch einmal nach.',
  'Looking up alternatives…': 'Alternativen werden gesucht …',
  'No entry found.': 'Kein Eintrag gefunden.',
  'This language is not supported.': 'Diese Sprache wird nicht unterstützt.',
  'The thesaurus pack is not installed.':
      'Der Thesaurus ist nicht installiert.',
  'The thesaurus pack could not be verified.':
      'Der Thesaurus ließ sich nicht prüfen.',
  'Choose an alternative, then Replace. Check its meaning, register and grammar in your sentence; word endings are not adjusted automatically.':
      'Wählen Sie eine Alternative und dann „Ersetzen“. Prüfen Sie Bedeutung, Stil und Grammatik in Ihrem Satz; Endungen werden nicht angepasst.',
  'Sources and licenses': 'Quellen und Lizenzen',
  'Try again': 'Noch einmal',
  'Replace': 'Ersetzen',
  'This meaning has no other lexical alternative.':
      'Zu dieser Bedeutung gibt es kein anderes Wort.',
  'Related concepts (not replacements)': 'Verwandte Begriffe (kein Ersatz)',
  'noun': 'Substantiv',
  'verb': 'Verb',
  'adjective': 'Adjektiv',
  'adverb': 'Adverb',
  'English word form': 'englische Wortform',
  'German noun form': 'deutsche Substantivform',
  'Unicode spelling': 'Unicode-Schreibweise',
  'source word form': 'Wortform der Quelle',
  'Select text in a supported Word paragraph.':
      'Markieren Sie Text in einem Absatz.',
  'Finish the current text composition before using Thesaurus.':
      'Beenden Sie erst die laufende Texteingabe, bevor Sie den Thesaurus verwenden.',
  'Select a word or phrase within one paragraph.':
      'Markieren Sie ein Wort oder eine Wendung in einem einzigen Absatz.',
  'The text selection is no longer valid. Select it again.':
      'Die Markierung gilt nicht mehr. Markieren Sie den Text noch einmal.',
  'Select a word or phrase, or place the caret inside a word.':
      'Markieren Sie ein Wort oder eine Wendung, oder setzen Sie die Schreibmarke in ein Wort.',
  'Select a word or phrase containing text.':
      'Markieren Sie ein Wort oder eine Wendung mit Text.',
  'The selection contains more than one language. Select a single-language word or phrase.':
      'Die Markierung enthält mehrere Sprachen. Markieren Sie ein Wort oder eine Wendung in einer Sprache.',
  'This range contains protected, generated, or pending tracked content. Select ordinary text.':
      'Dieser Bereich enthält geschützten, erzeugten oder noch offenen geänderten Text. Markieren Sie normalen Text.',
  'Select complete characters within a single paragraph.':
      'Markieren Sie ganze Zeichen in einem einzigen Absatz.',
  'Thesaurus packs are available for English and German.':
      'Den Thesaurus gibt es für Englisch und Deutsch.',
  'Select a word or a short phrase to look up.':
      'Markieren Sie ein Wort oder eine kurze Wendung zum Nachschlagen.',
  'No entry was found in this pack or its supported word forms.':
      'Kein Eintrag gefunden, auch nicht zu anderen Wortformen.',
  'The thesaurus pack could not be read or verified. Reinstall it and try again.':
      'Der Thesaurus ließ sich nicht lesen oder prüfen. Installieren Sie ihn neu und versuchen Sie es noch einmal.',
  'The thesaurus pack changed. Look up the selection again.':
      'Der Thesaurus hat sich geändert. Schlagen Sie noch einmal nach.',
  'Repeated spaces': 'Doppelte Leerzeichen',
  'Spaces before punctuation': 'Leerzeichen vor Satzzeichen',
  'Spaces after punctuation': 'Leerzeichen nach Satzzeichen',
  'Repeated conjunctions': 'Doppelte Konjunktionen',
  'Pronoun and verb agreement': 'Pronomen und Verb',
  'Seit and seid usage': 'Seit und seid',
  'Pronoun case after prepositions': 'Fall des Pronomens nach Präpositionen',
  'Article case after prepositions': 'Fall des Artikels nach Präpositionen',
  'Dative plural endings': 'Endungen im Dativ Plural',
  'Noun case endings': 'Kasusendungen von Substantiven',
  'Noun and verb agreement': 'Substantiv und Verb',
  'Noun case after verbs': 'Fall des Substantivs nach Verben',
  'Agreement with sein': 'Übereinstimmung bei „sein“',
  'Main clause word order': 'Wortstellung im Hauptsatz',
  'Irregular past participles': 'Unregelmäßige Partizipien',
  'Adjective agreement': 'Endungen von Adjektiven',
  'Das and dass usage': 'Das und dass',
  'Commas before subordinate clauses': 'Kommas vor Nebensätzen',
  'Als and wie in comparisons': 'Als und wie in Vergleichen',
  'Matching brackets': 'Klammern in Paaren',
  'Matching quotation marks': 'Anführungszeichen in Paaren',
  'AOT subject and verb agreement': 'AOT: Subjekt und Verb',
  'AOT case after prepositions': 'AOT: Fall nach Präpositionen',
  'AOT adjective agreement': 'AOT: Adjektive',
  'Insert space': 'Leerzeichen einfügen',
  'Insert nonbreaking space': 'Geschütztes Leerzeichen einfügen',
  'Insert narrow nonbreaking space':
      'Schmales geschütztes Leerzeichen einfügen',
  'Insert tab': 'Tabulator einfügen',
  'The document check could not finish. Try again.':
      'Die Prüfung ging nicht zu Ende. Versuchen Sie es noch einmal.',
  'Correction applied. You can undo this change.':
      'Korrektur übernommen. Sie können sie rückgängig machen.',
  'This result can no longer be changed. Check the document again.':
      'Dieser Hinweis gilt nicht mehr. Prüfen Sie das Dokument noch einmal.',
  'This result cannot be selected in the current document view.':
      'Diese Stelle lässt sich in der jetzigen Ansicht nicht auswählen.',
  'Word added to your personal dictionary.':
      'Das Wort steht jetzt in Ihrem Wörterbuch.',
  'Spelling and grammar': 'Rechtschreibung und Grammatik',
  'Close proofing': 'Prüfung schließen',
  'Checking the document': 'Dokument wird geprüft',
  'Suggestions can be applied when the document is editable and text composition has finished.':
      'Vorschläge lassen sich übernehmen, wenn das Dokument bearbeitbar und die Texteingabe beendet ist.',
  'Checking the document…': 'Dokument wird geprüft …',
  'No issues found in the checked text.':
      'Im geprüften Text gibt es keine Hinweise.',
  'Results are incomplete. Review the checker status above.':
      'Es ist nicht alles geprüft. Oben steht, woran es liegt.',
  'Run a check to review this document.':
      'Starten Sie die Prüfung für dieses Dokument.',
  'Check entire document': 'Ganzes Dokument prüfen',
  'Checker status': 'Zustand der Prüfwerkzeuge',
  'Check while typing': 'Während der Eingabe prüfen',
  'Automatic hyphenation': 'Automatische Silbentrennung',
  'Automatic breaks use German or US/UK English patterns. Soft hyphens stay available in every language; the original text is unchanged.':
      'Getrennt wird nach den Regeln für Deutsch und Englisch (USA, Großbritannien). Weiche Trennzeichen gehen in jeder Sprache; der Text selbst ändert sich nicht.',
  'Suggested insertion': 'Vorgeschlagene Einfügung',
  'Ignored checks': 'Ignorierte Hinweise',
  'Restore a word, rule or skipped occurrence to review it again. Personal dictionary entries stay unchanged.':
      'Stellen Sie ein Wort, eine Regel oder eine übergangene Stelle wieder her, um sie neu zu prüfen. Ihr Wörterbuch bleibt, wie es ist.',
  'No ignored checks.': 'Es wird nichts ignoriert.',
  'Ignored rule': 'Ignorierte Regel',
  'Review ignored occurrences again': 'Ignorierte Stellen neu prüfen',
  'Added words belong to your current app profile. Keeping them between sessions depends on whether the app saves your dictionary.':
      'Hinzugefügte Wörter gehören zu Ihrem Profil in dieser App. Ob sie nach dem Schließen bleiben, hängt davon ab, ob die App das Wörterbuch speichert.',
  'No personal words for this language.':
      'Keine eigenen Wörter für diese Sprache.',

  // Menu of the text.
  'Ignore this word': 'Dieses Wort ignorieren',
  'Add to personal words': 'Zu eigenen Wörtern hinzufügen',
  'Open changes pane': 'Bereich „Änderungen“ öffnen',
  'Open writing pane': 'Schreibbereich öffnen',
  'Thesaurus…': 'Thesaurus …',
  'Moved from': 'Von hier verschoben',
  'Moved to': 'Hierher verschoben',
  'Text formatting': 'Textformat',
  'Paragraph formatting': 'Absatzformat',
  'Filter': 'Filter',
  'Sort ascending': 'Aufsteigend sortieren',
  'Sort descending': 'Absteigend sortieren',
  'Search': 'Suchen',
  'Nothing found': 'Nichts gefunden',
  'All that was found': 'Alles Gefundene',
  'Select all': 'Alles auswählen',
  '(Blank)': '(Leer)',
  'Cancel': 'Abbrechen',
  'Apply': 'Anwenden',
};
