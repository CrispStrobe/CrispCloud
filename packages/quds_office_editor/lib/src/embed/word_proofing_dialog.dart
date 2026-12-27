import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:quds_office_engine/quds_office_engine.dart';

import '../proofing/word_proofing.dart';
import 'office_controller.dart';
import '../l10n/office_language.dart';
import '../l10n/office_proofing_text.dart';

/// Commits active editor drafts before starting a document-wide review.
Future<void> showWordProofingDialog(
  BuildContext context, {
  required WordEditorController controller,
}) {
  controller.commitPendingEdits();
  return showDialog<void>(
    context: context,
    builder: (BuildContext context) =>
        WordProofingDialog(controller: controller),
  );
}

/// Reviews proofing results across the document and its additional stories.
/// The controller owns the session, vocabulary, and undoable corrections.
class WordProofingDialog extends StatefulWidget {
  const WordProofingDialog({super.key, required this.controller});

  final WordEditorController controller;

  @override
  State<WordProofingDialog> createState() => _WordProofingDialogState();
}

class _WordProofingDialogState extends State<WordProofingDialog> {
  static const Map<String, String> _languages = <String, String>{
    'de-DE': 'Deutsch (Deutschland)',
    'de-AT': 'Deutsch (Österreich)',
    'de-CH': 'Deutsch (Schweiz)',
    'en-US': 'English (United States)',
    'en-GB': 'English (United Kingdom)',
    'en-CA': 'English (Canada)',
    'en-AU': 'English (Australia)',
    'en-IN': 'English (India)',
  };

  OfficeUiLanguage get _language => OfficeUiLanguage.of(_controller.config);
  String _s(String english, String arabic) => _language.label(english, arabic);

  String _ruleLabel(String rule) => switch (rule) {
    'de.spacing.repeated' => _s('Repeated spaces', 'مسافات متكررة'),
    'de.spacing.before-punctuation' => _s(
      'Spaces before punctuation',
      'مسافات قبل علامات الترقيم',
    ),
    'de.spacing.after-punctuation' => _s(
      'Spaces after punctuation',
      'مسافات بعد علامات الترقيم',
    ),
    'de.repetition.conjunction' => _s(
      'Repeated conjunctions',
      'أدوات ربط متكررة',
    ),
    'de.grammar.pronoun-verb' => _s(
      'Pronoun and verb agreement',
      'توافق الضمير والفعل',
    ),
    'de.grammar.seit-seid' => _s('Seit and seid usage', 'استعمال Seit وseid'),
    'de.grammar.preposition-pronoun' => _s(
      'Pronoun case after prepositions',
      'حالة الضمير بعد حروف الجر',
    ),
    'de.grammar.preposition-case' => _s(
      'Article case after prepositions',
      'حالة الأداة بعد حروف الجر',
    ),
    'de.grammar.dative-plural' => _s(
      'Dative plural endings',
      'نهايات الجمع في حالة الداتيف',
    ),
    'de.grammar.noun-case' => _s('Noun case endings', 'نهايات حالات الأسماء'),
    'de.grammar.noun-verb' => _s(
      'Noun and verb agreement',
      'توافق الاسم والفعل',
    ),
    'de.grammar.verb-case' => _s(
      'Noun case after verbs',
      'حالة الاسم بعد الأفعال',
    ),
    'de.grammar.copula-agreement' => _s(
      'Agreement with sein',
      'التوافق مع sein',
    ),
    'de.grammar.word-order' => _s(
      'Main clause word order',
      'ترتيب الكلمات في الجملة الرئيسية',
    ),
    'de.grammar.participle' => _s(
      'Irregular past participles',
      'أسماء المفعول غير القياسية',
    ),
    'de.grammar.adjective-ending' => _s('Adjective agreement', 'توافق الصفات'),
    'de.grammar.das-dass' => _s('Das and dass usage', 'استعمال das وdass'),
    'de.grammar.subordinate-comma' => _s(
      'Commas before subordinate clauses',
      'فواصل قبل الجمل التابعة',
    ),
    'de.grammar.comparison' => _s(
      'Als and wie in comparisons',
      'Als وwie في المقارنات',
    ),
    'de.delimiter.balance' => _s('Matching brackets', 'تطابق الأقواس'),
    'de.quote.balance' => _s(
      'Matching quotation marks',
      'تطابق علامات الاقتباس',
    ),
    'aot.de.subject-verb-agreement' => _s(
      'AOT subject and verb agreement',
      'AOT: توافق الفاعل والفعل',
    ),
    'aot.de.preposition-case' => _s(
      'AOT case after prepositions',
      'AOT: الحالة بعد حروف الجر',
    ),
    'aot.de.adjective-agreement' => _s(
      'AOT adjective agreement',
      'AOT: توافق الصفات',
    ),
    _ => rule,
  };

  String? _notice;

  WordEditorController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _scheduleCheck();
  }

  @override
  void didUpdateWidget(WordProofingDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, _controller)) {
      _notice = null;
      _scheduleCheck();
    }
  }

  void _scheduleCheck() {
    final WordEditorController controller = _controller;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && identical(controller, _controller)) {
        unawaited(_check());
      }
    });
  }

  Future<void> _check() async {
    final WordEditorController controller = _controller;
    try {
      await controller.checkDocumentProofing();
    } catch (_) {
      if (mounted && identical(controller, _controller)) {
        setState(
          () => _notice = _s(
            'The document check could not finish. Try again.',
            'تعذّر إكمال تدقيق المستند. حاول مرة أخرى.',
          ),
        );
      }
    }
  }

  void _apply(WordProofingIssue issue, String replacement) {
    final bool applied = _controller.applyProofingSuggestion(
      issue,
      replacement,
    );
    setState(() {
      _notice = applied
          ? _s(
              'Correction applied. You can undo this change.',
              'طُبّق التصحيح. يمكنك التراجع عن هذا التغيير.',
            )
          : _s(
              'This result can no longer be changed. Check the document again.',
              'لم يعد تغيير هذه النتيجة ممكنًا. دقّق المستند مرة أخرى.',
            );
    });
    unawaited(_check());
  }

  void _show(WordProofingIssue issue) {
    if (_controller.revealProofingIssue(issue)) {
      Navigator.of(context).pop();
    } else {
      setState(() {
        _notice = _s(
          'This result cannot be selected in the current document view.',
          'لا يمكن تحديد هذه النتيجة في عرض المستند الحالي.',
        );
      });
    }
  }

  void _ignoreWord(WordProofingIssue issue) {
    _controller.proofing.ignoreWord(issue);
    unawaited(_check());
  }

  void _addWord(WordProofingIssue issue) {
    _controller.proofing.addWord(issue);
    setState(
      () => _notice = _s(
        'Word added to your personal dictionary.',
        'أُضيفت الكلمة إلى قاموسك الشخصي.',
      ),
    );
    unawaited(_check());
  }

  void _ignoreRule(WordProofingIssue issue) {
    _controller.proofing.ignoreRule(issue.finding.ruleId);
    unawaited(_check());
  }

  void _ignoreOnce(WordProofingIssue issue) {
    _controller.proofing.ignoreOnce(issue);
    unawaited(_check());
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _controller,
    builder: (BuildContext context, Widget? child) {
      final WordProofingSession session = _controller.proofing;
      final WordProofingSummary summary = session.summary;
      final double height = math.min(
        720.0,
        math.max(240.0, MediaQuery.sizeOf(context).height - 48),
      );
      return Directionality(
        textDirection: _controller.config.textDirection,
        child: Dialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 24,
          ),
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            width: 720,
            height: height,
            child: Column(
              children: <Widget>[
                Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(24, 16, 12, 8),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          _s('Spelling and grammar', 'الإملاء والنحو'),
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                      IconButton(
                        tooltip: _s('Close proofing', 'إغلاق التدقيق'),
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                ),
                if (session.checking)
                  LinearProgressIndicator(
                    key: const ValueKey<String>('proofing-progress'),
                    semanticsLabel: _s(
                      'Checking the document',
                      'جارٍ تدقيق المستند',
                    ),
                  )
                else
                  const Divider(height: 4),
                Expanded(
                  child: CustomScrollView(
                    slivers: <Widget>[
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              _settings(session),
                              const SizedBox(height: 16),
                              Semantics(
                                liveRegion: true,
                                child: Text(
                                  summary.messageFor(_controller.config),
                                  key: const ValueKey<String>(
                                    'proofing-status',
                                  ),
                                  style: Theme.of(context).textTheme.titleSmall,
                                ),
                              ),
                              _providerStatus(summary),
                              if (_notice != null) ...<Widget>[
                                const SizedBox(height: 8),
                                Semantics(
                                  liveRegion: true,
                                  child: Text(_notice!),
                                ),
                              ],
                              if (!_controller
                                  .canApplyProofingSuggestions) ...<Widget>[
                                const SizedBox(height: 8),
                                Text(
                                  _s(
                                    'Suggestions can be applied when the document is editable and text composition has finished.',
                                    'يمكن تطبيق الاقتراحات عندما يكون المستند قابلًا للتحرير وينتهي إدخال النص.',
                                  ),
                                ),
                              ],
                              if (summary.issues.isEmpty) ...<Widget>[
                                const SizedBox(height: 16),
                                Text(
                                  session.checking
                                      ? _s(
                                          'Checking the document…',
                                          'جارٍ تدقيق المستند…',
                                        )
                                      : summary.complete && summary.hasResults
                                      ? _s(
                                          'No issues found in the checked text.',
                                          'لا ملاحظات في النص المدقَّق.',
                                        )
                                      : summary.hasResults
                                      ? _s(
                                          'Results are incomplete. Review the checker status above.',
                                          'النتائج غير مكتملة. راجع حالة المدقق أعلاه.',
                                        )
                                      : _s(
                                          'Run a check to review this document.',
                                          'ابدأ التدقيق لمراجعة هذا المستند.',
                                        ),
                                  key: const ValueKey<String>('proofing-empty'),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      SliverPadding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        sliver: SliverList.builder(
                          itemCount: summary.issues.length,
                          itemBuilder: (BuildContext context, int index) =>
                              _issue(summary.issues[index], session.checking),
                        ),
                      ),
                      SliverToBoxAdapter(child: _personalWords(session)),
                      SliverToBoxAdapter(child: _ignoredChecks(session)),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 12,
                    runSpacing: 8,
                    children: <Widget>[
                      TextButton(
                        onPressed: () => Navigator.of(context).pop(),
                        child: Text(_s('Close', 'إغلاق')),
                      ),
                      FilledButton.icon(
                        key: const ValueKey<String>('proofing-check-document'),
                        onPressed: session.checking
                            ? null
                            : () => unawaited(_check()),
                        icon: const Icon(Icons.spellcheck),
                        label: Text(
                          _s('Check entire document', 'تدقيق المستند كله'),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );

  Widget _providerStatus(WordProofingSummary summary) {
    final Map<String, OfficeProofingResult> statuses =
        <String, OfficeProofingResult>{};
    for (final OfficeProofingReport report in summary.reports) {
      for (final OfficeProofingResult result in report.results) {
        if (result.status == OfficeProofingStatus.unsupported) continue;
        statuses.putIfAbsent(
          '${result.providerId}/${result.request.language}/${result.status.name}',
          () => result,
        );
      }
    }
    if (statuses.isEmpty) return const SizedBox.shrink();
    return ExpansionTile(
      key: const ValueKey<String>('proofing-provider-status'),
      tilePadding: EdgeInsets.zero,
      title: Text(_s('Checker status', 'حالة المدققات')),
      initiallyExpanded: !summary.complete,
      children: <Widget>[
        for (final OfficeProofingResult result in statuses.values)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              result.status == OfficeProofingStatus.success
                  ? Icons.check_circle_outline
                  : Icons.info_outline,
            ),
            title: Text(
              '${result.providerId} · ${result.request.language} · '
              '${officeProofingOutcome(result.status, _language)}',
            ),
            subtitle: result.message == null ? null : Text(result.message!),
          ),
      ],
    );
  }

  Widget _settings(WordProofingSession session) {
    final bool editable = _controller.config.allowsMutation;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        InputDecorator(
          decoration: InputDecoration(
            labelText: _s('Document language', 'لغة المستند'),
            border: const OutlineInputBorder(),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 4,
            ),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              key: const ValueKey<String>('proofing-language'),
              value: session.language,
              isExpanded: true,
              items: <DropdownMenuItem<String>>[
                for (final MapEntry<String, String> language
                    in _languages.entries)
                  DropdownMenuItem<String>(
                    value: language.key,
                    child: Text(language.value),
                  ),
                if (!_languages.containsKey(session.language))
                  DropdownMenuItem<String>(
                    value: session.language,
                    child: Text(session.language),
                  ),
              ],
              onChanged: !editable
                  ? null
                  : (String? value) {
                      if (value == null) return;
                      _controller.setProofingLanguage(value);
                      unawaited(_check());
                    },
            ),
          ),
        ),
        const SizedBox(height: 8),
        SwitchListTile.adaptive(
          key: const ValueKey<String>('proofing-background'),
          contentPadding: EdgeInsets.zero,
          title: Text(_s('Check while typing', 'التدقيق أثناء الكتابة')),
          value: session.enabled,
          onChanged: (bool value) => session.enabled = value,
        ),
        SwitchListTile.adaptive(
          key: const ValueKey<String>('proofing-hyphenation'),
          contentPadding: EdgeInsets.zero,
          title: Text(_s('Automatic hyphenation', 'الواصلة التلقائية')),
          subtitle: Text(
            _s(
              'Automatic breaks use German or US/UK English patterns. Soft hyphens stay available in every language; the original text is unchanged.',
              'يتبع التقسيم التلقائي أنماط الألمانية أو الإنجليزية الأمريكية/البريطانية. تبقى الواصلات اللينة متاحة في كل اللغات؛ ولا يتغير النص الأصلي.',
            ),
          ),
          value: _controller.document.autoHyphenation,
          onChanged: editable ? _controller.setAutomaticHyphenation : null,
        ),
      ],
    );
  }

  Widget _issue(WordProofingIssue issue, bool checking) {
    final OfficeProofingFinding finding = issue.finding;
    final bool canApply = !checking && _controller.canApplyProofingIssue(issue);
    final bool spelling =
        finding.category == OfficeProofingCategory.spelling &&
        finding.originalText.trim().isNotEmpty;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              finding.originalText.isEmpty
                  ? _s('Suggested insertion', 'إدراج مقترح')
                  : finding.originalText,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(finding.message),
            const SizedBox(height: 4),
            Text(
              '${switch (finding.category) {
                OfficeProofingCategory.spelling => _s('Spelling', 'إملاء'),
                OfficeProofingCategory.grammar => _s('Grammar', 'نحو'),
                OfficeProofingCategory.style => _s('Writing style', 'أسلوب الكتابة'),
              }} · ${officeStory(issue.story, _language)} · ${issue.language}',
            ),
            const SizedBox(height: 4),
            _contextExcerpt(issue),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final String replacement in finding.replacements)
                  OutlinedButton(
                    onPressed: canApply
                        ? () => _apply(issue, replacement)
                        : null,
                    child: Text(_replacementLabel(finding, replacement)),
                  ),
                TextButton(
                  onPressed: checking ? null : () => _show(issue),
                  child: Text(_s('Show in document', 'عرض في المستند')),
                ),
                TextButton(
                  onPressed: checking ? null : () => _ignoreOnce(issue),
                  child: Text(_s('Ignore once', 'تجاهل مرة واحدة')),
                ),
                if (spelling) ...<Widget>[
                  TextButton(
                    onPressed: checking ? null : () => _ignoreWord(issue),
                    child: Text(_s('Ignore word', 'تجاهل الكلمة')),
                  ),
                  TextButton(
                    onPressed: checking ? null : () => _addWord(issue),
                    child: Text(_s('Add to dictionary', 'إضافة إلى القاموس')),
                  ),
                ] else
                  TextButton(
                    onPressed: checking ? null : () => _ignoreRule(issue),
                    child: Text(_s('Ignore rule', 'تجاهل القاعدة')),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// Keep the finding visible even near the end of a long paragraph. Truncate
  /// context at grapheme boundaries, independently of the editable source.
  /// Avoid a line limit here: it can hide the highlighted error at narrow
  /// viewport widths or larger accessibility text scales.
  Widget _contextExcerpt(WordProofingIssue issue) {
    final String source = issue.sourceText;
    final OfficeProofingFinding finding = issue.finding;
    final List<GraphemeCluster> clusters = GraphemeClusters.segment(source);
    final List<int> boundaries = <int>[
      0,
      for (final GraphemeCluster cluster in clusters) cluster.end,
    ];
    final int first = boundaries.indexOf(finding.start);
    final int last = boundaries.indexOf(finding.end);
    // Findings are validated before publication. Keep review robust if a host
    // presents an older or otherwise inconsistent issue to this dialog.
    if (first < 0 || last < first) return const SizedBox.shrink();
    final int excerptFirst = math.max(0, first - 60);
    final int excerptLast = math.min(clusters.length, last + 80);
    String inline(String value) => value.replaceAll(RegExp(r'[\r\n\t]'), ' ');
    final String before = inline(
      source.substring(boundaries[excerptFirst], finding.start),
    );
    final String after = inline(
      source.substring(finding.end, boundaries[excerptLast]),
    );
    final String highlighted = first == last
        ? '│'
        : last - first > 120
        ? '${inline(source.substring(finding.start, boundaries[first + 100]))}…'
        : inline(source.substring(finding.start, finding.end));
    final ThemeData theme = Theme.of(context);
    return Text.rich(
      TextSpan(
        children: <InlineSpan>[
          TextSpan(text: '${excerptFirst == 0 ? '' : '…'}$before'),
          TextSpan(
            text: highlighted,
            semanticsLabel: first == last
                ? _s('insertion point', 'موضع الإدراج')
                : null,
            style: TextStyle(
              fontWeight: FontWeight.bold,
              decoration: TextDecoration.underline,
              color: theme.colorScheme.onPrimaryContainer,
              backgroundColor: theme.colorScheme.primaryContainer,
            ),
          ),
          TextSpan(text: '$after${excerptLast == clusters.length ? '' : '…'}'),
        ],
      ),
      key: const ValueKey<String>('proofing-context'),
      style: theme.textTheme.bodySmall,
    );
  }

  String _replacementLabel(OfficeProofingFinding finding, String replacement) {
    if (replacement.isEmpty) return _s('Delete', 'حذف');
    final insert = finding.originalText.isEmpty;
    return switch (replacement) {
      ' ' =>
        insert
            ? _s('Insert space', 'إدراج مسافة')
            : _s('Use space', 'استخدام مسافة'),
      '\u00a0' =>
        insert
            ? _s('Insert nonbreaking space', 'إدراج مسافة غير منقسمة')
            : _s('Use nonbreaking space', 'استخدام مسافة غير منقسمة'),
      '\u202f' =>
        insert
            ? _s(
                'Insert narrow nonbreaking space',
                'إدراج مسافة ضيقة غير منقسمة',
              )
            : _s(
                'Use narrow nonbreaking space',
                'استخدام مسافة ضيقة غير منقسمة',
              ),
      '\t' =>
        insert
            ? _s('Insert tab', 'إدراج علامة جدولة')
            : _s('Use tab', 'استخدام علامة جدولة'),
      _ => replacement,
    };
  }

  Widget _ignoredChecks(WordProofingSession session) {
    final Map<String, Object?> ignored =
        session.vocabulary.toJson()['ignoredWords']! as Map<String, Object?>;
    final List<({String language, String word})> words =
        <({String language, String word})>[
          for (final MapEntry<String, Object?> entry in ignored.entries)
            for (final String word in entry.value! as List<String>)
              (language: entry.key, word: word),
        ]..sort((a, b) {
          final int language = a.language.compareTo(b.language);
          return language == 0 ? a.word.compareTo(b.word) : language;
        });
    final List<String> rules = session.ignoredRuleIds.toList()..sort();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: ExpansionTile(
        key: const ValueKey<String>('proofing-ignored-checks'),
        title: Text(_s('Ignored checks', 'التدقيقات المتجاهلة')),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            _s(
              'Restore a word, rule or skipped occurrence to review it again. Personal dictionary entries stay unchanged.',
              'استعد كلمة أو قاعدة أو موضعًا متجاهلًا لمراجعته مجددًا. تبقى مدخلات القاموس الشخصي كما هي.',
            ),
          ),
          if (words.isEmpty && rules.isEmpty && !session.hasIgnoredOccurrences)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_s('No ignored checks.', 'لا تدقيقات متجاهلة.')),
            ),
          for (final entry in words)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(entry.word),
              subtitle: Text(_languages[entry.language] ?? entry.language),
              trailing: IconButton(
                tooltip: _language.phrase(
                  'Check ${entry.word} again (${entry.language})',
                  '${entry.word} wieder prüfen (${entry.language})',
                  'تدقيق ${entry.word} مجددًا (${entry.language})',
                ),
                onPressed: () {
                  session.unignoreWord(entry.word, language: entry.language);
                  unawaited(_check());
                },
                icon: const Icon(Icons.restore),
              ),
            ),
          for (final String rule in rules)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(_ruleLabel(rule)),
              subtitle: Text(_s('Ignored rule', 'قاعدة متجاهلة')),
              trailing: IconButton(
                tooltip: _language.phrase(
                  'Restore ${_ruleLabel(rule)}',
                  '${_ruleLabel(rule)}: wiederherstellen',
                  'استعادة ${_ruleLabel(rule)}',
                ),
                onPressed: () {
                  session.restoreRule(rule);
                  unawaited(_check());
                },
                icon: const Icon(Icons.restore),
              ),
            ),
          if (session.hasIgnoredOccurrences)
            TextButton.icon(
              onPressed: () {
                session.clearIgnoredOnce();
                unawaited(_check());
              },
              icon: const Icon(Icons.restore),
              label: Text(
                _s(
                  'Review ignored occurrences again',
                  'مراجعة المواضع المتجاهلة مجددًا',
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _personalWords(WordProofingSession session) {
    final List<String> words =
        session.vocabulary.wordsFor(session.language).toList()..sort();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      child: ExpansionTile(
        key: const ValueKey<String>('proofing-personal-words'),
        title: Text(
          _language.phrase(
            'Personal dictionary (${words.length})',
            'Eigenes Wörterbuch (${words.length})',
            'القاموس الشخصي (${words.length})',
          ),
        ),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            _s(
              'Added words belong to your current app profile. Keeping them between sessions depends on whether the app saves your dictionary.',
              'تنتمي الكلمات المضافة إلى ملفك الحالي في التطبيق. ويتوقف بقاؤها بين الجلسات على حفظ التطبيق لقاموسك.',
            ),
          ),
          if (words.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _s(
                  'No personal words for this language.',
                  'لا كلمات شخصية لهذه اللغة.',
                ),
              ),
            ),
          for (final String word in words)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(word),
              trailing: IconButton(
                tooltip: _language.phrase(
                  'Remove $word from dictionary',
                  '$word aus dem Wörterbuch entfernen',
                  'إزالة $word من القاموس',
                ),
                onPressed: () {
                  session.vocabulary.removeWord(
                    word,
                    language: session.language,
                  );
                  session.onVocabularyChanged?.call(
                    session.vocabulary.toJson(),
                  );
                  session.refresh();
                  unawaited(_check());
                },
                icon: const Icon(Icons.delete_outline),
              ),
            ),
        ],
      ),
    );
  }
}
