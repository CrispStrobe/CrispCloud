import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:quds_office_engine/quds_office_engine.dart';

import '../thesaurus/bundled_thesaurus.dart';
import 'office_controller.dart';
import '../l10n/office_language.dart';

/// Captures the selection before focus leaves the document. Active composition
/// is reported to the user rather than committed as a side effect of lookup.
/// No modal route is opened during composition: a non-focus-taking notice is
/// shown when a Scaffold is available; otherwise this returns without opening.
Future<void> showWordThesaurusDialog(
  BuildContext context, {
  required WordEditorController controller,
  OfficeThesaurusService? service,
  WordThesaurusCapture? capture,
}) {
  final target = capture ?? controller.captureThesaurusTarget();
  // A menu may supply an earlier capture. Recheck the live IME before opening
  // a route, because returning focus to the editor would reset its composition.
  if (target.status == WordThesaurusTargetStatus.composing ||
      (controller.input.composing.isValid &&
          !controller.input.composing.isCollapsed)) {
    if (Scaffold.maybeOf(context) != null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(
            _thesaurusMessage(
              'Finish the current text composition before using Thesaurus.',
              OfficeUiLanguage.of(controller.config),
            ),
          ),
        ),
      );
    }
    return Future<void>.value();
  }
  return showDialog<void>(
    context: context,
    builder: (context) => Directionality(
      textDirection: controller.config.textDirection,
      child: WordThesaurusDialog(
        controller: controller,
        service: service ?? BundledOfficeThesaurus.shared,
        capture: target,
      ),
    ),
  );
}

/// Explicit, offline alternatives grouped by their original source meanings.
class WordThesaurusDialog extends StatefulWidget {
  const WordThesaurusDialog({
    super.key,
    required this.controller,
    required this.service,
    required this.capture,
  });

  final WordEditorController controller;
  final OfficeThesaurusService service;
  final WordThesaurusCapture capture;

  @override
  State<WordThesaurusDialog> createState() => _WordThesaurusDialogState();
}

class _WordThesaurusDialogState extends State<WordThesaurusDialog> {
  static const _languages = <String, String>{
    'en-US': 'English (United States)',
    'en-GB': 'English (United Kingdom)',
    'en-CA': 'English (Canada)',
    'en-AU': 'English (Australia)',
    'en-IN': 'English (India)',
    'de-DE': 'Deutsch (Deutschland)',
    'de-AT': 'Deutsch (Österreich)',
    'de-CH': 'Deutsch (Schweiz)',
  };

  OfficeUiLanguage get _language =>
      OfficeUiLanguage.of(widget.controller.config);
  String _s(String english, String arabic) => _language.label(english, arabic);

  String? _told(String? message) =>
      message == null ? null : _thesaurusMessage(message, _language);

  String _documentLanguage(String name) => _language.phrase(
    'Document language: $name. This choice applies to the lookup only.',
    'Sprache des Dokuments: $name. Diese Wahl gilt nur für das Nachschlagen.',
    'لغة المستند: $name. ينطبق هذا الاختيار على البحث فقط.',
  );

  String _meanings(int count) => _language.phrase(
    count == 1 ? '1 meaning group' : '$count meaning groups',
    count == 1 ? '1 Bedeutung' : '$count Bedeutungen',
    'المعاني: $count',
  );

  String? _languageOverride;
  WordThesaurusLookup? _lookup;
  OfficeThesaurusTerm? _selected;
  bool _loading = false;
  bool _applied = false;
  String? _notice;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(WordThesaurusDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.controller, oldWidget.controller) ||
        !identical(widget.service, oldWidget.service) ||
        !identical(widget.capture, oldWidget.capture)) {
      _languageOverride = null;
      _applied = false;
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final target = widget.capture.target;
    final generation = ++_generation;
    if (target == null || _applied) return;
    setState(() {
      _loading = true;
      _lookup = null;
      _selected = null;
      _notice = null;
    });
    try {
      final lookup = await widget.controller.lookupThesaurus(
        target,
        widget.service,
        languageOverride: _languageOverride,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _lookup = lookup;
        _loading = false;
      });
    } on Object {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _notice = _s(
          'The lookup could not finish. Try again.',
          'تعذّر إكمال البحث. حاول مرة أخرى.',
        );
      });
    }
  }

  void _replace() {
    final lookup = _lookup;
    final term = _selected;
    if (lookup == null || term == null) return;
    final applied = widget.controller.applyThesaurusTerm(lookup, term);
    setState(() {
      _applied = applied;
      _notice = applied
          ? _language.phrase(
              'Replaced with “${term.text}”. You can undo this change.',
              'Durch „${term.text}“ ersetzt. Sie können das rückgängig machen.',
              'استُبدل بـ «${term.text}». يمكنك التراجع عن هذا التغيير.',
            )
          : _s(
              'The selection or thesaurus has changed. Close this dialog and look up the text again.',
              'تغيّر التحديد أو المكنز. أغلق مربع الحوار وابحث عن النص مرة أخرى.',
            );
      _selected = null;
    });
  }

  void _retry() {
    // Failed manifest futures and old shards are cached until invalidation.
    // Explicit retry must be able to read a repaired/reinstalled pack.
    widget.service.clear();
    unawaited(_load());
  }

  Future<void> _showSources() async {
    final lookup = _lookup;
    if (lookup?.result.pack == null) return;
    final result = lookup!.result;
    final pack = result.pack!;
    // Start the read in the dialog build, where FutureBuilder attaches its
    // error handler immediately (before a missing/corrupt notice can fail).
    Future<List<OfficeThesaurusNotice>>? notices;
    await showDialog<void>(
      context: context,
      builder: (context) => Directionality(
        textDirection: widget.controller.config.textDirection,
        child: AlertDialog(
          title: Text(
            _s('Thesaurus sources and licenses', 'مصادر المكنز وتراخيصه'),
          ),
          content: SizedBox(
            width: 640,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText(
                    '${pack.name} · ${pack.version}\n${pack.license}',
                  ),
                  const SizedBox(height: 12),
                  SelectableText(pack.attribution),
                  const SizedBox(height: 8),
                  SelectableText(pack.sourceUrl),
                  const SizedBox(height: 16),
                  FutureBuilder<List<OfficeThesaurusNotice>>(
                    future: notices ??= widget.service.notices(result),
                    builder: (context, snapshot) {
                      if (snapshot.hasError) {
                        return Text(
                          _s(
                            'The bundled notices could not be verified. Reinstall the thesaurus pack.',
                            'تعذّر التحقق من الإشعارات المضمّنة. أعد تثبيت حزمة المكنز.',
                          ),
                        );
                      }
                      if (!snapshot.hasData) {
                        return LinearProgressIndicator(
                          semanticsLabel: _s(
                            'Loading source notices',
                            'جارٍ تحميل إشعارات المصادر',
                          ),
                        );
                      }
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final notice in snapshot.data!)
                            ExpansionTile(
                              title: Text(notice.path.split('/').last),
                              childrenPadding: const EdgeInsets.all(12),
                              expandedCrossAxisAlignment:
                                  CrossAxisAlignment.start,
                              children: [SelectableText(notice.text)],
                            ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(_s('Close sources', 'إغلاق المصادر')),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.controller,
    builder: (context, _) {
      final target = widget.capture.target;
      final lookup = _lookup;
      final result = lookup?.result;
      final current =
          target != null && widget.controller.isThesaurusTargetCurrent(target);
      final stale =
          !_applied &&
          target != null &&
          (!current ||
              (lookup != null &&
                  !widget.controller.isThesaurusLookupCurrent(lookup)));
      final canReplace =
          !_applied &&
          !_loading &&
          lookup != null &&
          _selected != null &&
          widget.controller.canApplyThesaurusTerm(lookup, _selected!);
      // One sentence needs no tall window.
      final brief =
          target == null ||
          !_loading &&
              result != null &&
              result.status != OfficeThesaurusStatus.ready;
      final height = math.min(720.0, MediaQuery.sizeOf(context).height - 48);
      final language = _languageOverride ?? target?.language ?? 'en-US';
      return Dialog(
        key: const ValueKey('word-thesaurus-dialog'),
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: 760,
          height: brief ? null : math.max(120, height),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(24, 12, 12, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _s('Thesaurus', 'المكنز'),
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                    IconButton(
                      tooltip: _s('Close thesaurus', 'إغلاق المكنز'),
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              if (_loading)
                LinearProgressIndicator(
                  key: const ValueKey('thesaurus-progress'),
                  semanticsLabel: _s(
                    'Looking up alternatives',
                    'جارٍ البحث عن بدائل',
                  ),
                )
              else
                const Divider(height: 4),
              Flexible(
                fit: brief ? FlexFit.loose : FlexFit.tight,
                child: ListView(
                  key: const ValueKey('thesaurus-content'),
                  shrinkWrap: brief,
                  padding: const EdgeInsets.fromLTRB(24, 12, 24, 16),
                  children: [
                    if (target != null) ...[
                      SelectableText(
                        target.text,
                        key: const ValueKey('thesaurus-query'),
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 12),
                      InputDecorator(
                        decoration: InputDecoration(
                          labelText: _s('Look up in', 'البحث في'),
                          border: const OutlineInputBorder(),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 4,
                          ),
                        ),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<String>(
                            key: const ValueKey('thesaurus-language'),
                            value: language,
                            isExpanded: true,
                            items: [
                              for (final entry in _languages.entries)
                                DropdownMenuItem(
                                  value: entry.key,
                                  child: Text(entry.value),
                                ),
                              if (!_languages.containsKey(language))
                                DropdownMenuItem(
                                  value: language,
                                  child: Text(language),
                                ),
                            ],
                            onChanged: !current || _applied
                                ? null
                                : (value) {
                                    if (value == null) return;
                                    _languageOverride = value;
                                    unawaited(_load());
                                  },
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _documentLanguage(
                          _languages[target.language] ?? target.language,
                        ),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 16),
                    ],
                    if (target == null)
                      _status(
                        _told(widget.capture.message) ??
                            _s(
                              'Select a word or a short phrase in one paragraph.',
                              'حدّد كلمة أو عبارة قصيرة في فقرة واحدة.',
                            ),
                      ),
                    if (stale)
                      _status(
                        _s(
                          'The selection or thesaurus has changed. Close this dialog and look up the text again.',
                          'تغيّر التحديد أو المكنز. أغلق مربع الحوار وابحث عن النص مرة أخرى.',
                        ),
                      ),
                    if (_notice != null)
                      _status(_notice!, key: 'thesaurus-notice'),
                    if (_loading)
                      Text(
                        _s('Looking up alternatives…', 'جارٍ البحث عن بدائل…'),
                      ),
                    if (result != null &&
                        result.status != OfficeThesaurusStatus.ready)
                      _status(
                        _told(result.message) ??
                            switch (result.status) {
                              OfficeThesaurusStatus.noEntry => _s(
                                'No entry found.',
                                'لم يُعثر على مدخل.',
                              ),
                              OfficeThesaurusStatus.unsupportedLanguage => _s(
                                'This language is not supported.',
                                'هذه اللغة غير مدعومة.',
                              ),
                              OfficeThesaurusStatus.missingPack => _s(
                                'The thesaurus pack is not installed.',
                                'حزمة المكنز غير مثبّتة.',
                              ),
                              OfficeThesaurusStatus.failedPack => _s(
                                'The thesaurus pack could not be verified.',
                                'تعذّر التحقق من حزمة المكنز.',
                              ),
                              OfficeThesaurusStatus.ready => '',
                            },
                        key: 'thesaurus-${result.status.name}',
                      ),
                    if (result?.status == OfficeThesaurusStatus.ready) ...[
                      Text(
                        '${_meanings(result!.senses.length)} · '
                        '${result.pack?.name ?? ''}',
                        key: const ValueKey('thesaurus-summary'),
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _s(
                          'Choose an alternative, then Replace. Check its meaning, register and grammar in your sentence; word endings are not adjusted automatically.',
                          'اختر بديلًا ثم «استبدال». تحقق من معناه ومستواه ونحوه في جملتك؛ لا تُضبط أواخر الكلمات تلقائيًا.',
                        ),
                      ),
                      if (result.matchedTerms.any(
                        (match) => match.reason != 'lexical',
                      ))
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            '${_s('Also matched', 'طوبق أيضًا')}: ${result.matchedTerms.where((match) => match.reason != 'lexical').map((match) => '${match.text} (${_matchLabel(match.reason)})').join(', ')}',
                            key: const ValueKey('thesaurus-word-forms'),
                          ),
                        ),
                      const SizedBox(height: 12),
                      for (var i = 0; i < result.senses.length; i++)
                        _sense(result.senses[i], i + 1, !stale && !_applied),
                    ],
                  ],
                ),
              ),
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.all(12),
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    if (result?.pack != null)
                      TextButton(
                        key: const ValueKey('thesaurus-sources'),
                        onPressed: () => unawaited(_showSources()),
                        child: Text(
                          _s('Sources and licenses', 'المصادر والتراخيص'),
                        ),
                      ),
                    if (!_applied &&
                        current &&
                        !_loading &&
                        (result?.status == OfficeThesaurusStatus.failedPack ||
                            _notice != null))
                      TextButton(
                        onPressed: _retry,
                        child: Text(_s('Try again', 'إعادة المحاولة')),
                      ),
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: Text(_s('Close', 'إغلاق')),
                    ),
                    FilledButton(
                      key: const ValueKey('thesaurus-replace'),
                      onPressed: canReplace ? _replace : null,
                      child: Text(_s('Replace', 'استبدال')),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _status(String text, {String key = 'thesaurus-status'}) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Semantics(liveRegion: true, child: Text(text, key: ValueKey(key))),
  );

  Widget _sense(OfficeThesaurusSense sense, int number, bool enabled) {
    final text = widget.capture.target?.text ?? '';
    final alternatives = sense.terms
        .where((term) => term.text != text)
        .toList();
    return Card(
      key: ValueKey('thesaurus-sense-${sense.id}'),
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${_s('Meaning', 'المعنى')} $number${sense.pos == null ? '' : ' · ${_posLabel(sense.pos!)}'}',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            if (sense.gloss != null) ...[
              const SizedBox(height: 4),
              Text(sense.gloss!),
            ],
            if (sense.labels.isNotEmpty) Text(sense.labels.join(' · ')),
            for (final example in sense.examples)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '“$example”',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            const SizedBox(height: 8),
            if (alternatives.isEmpty)
              Text(
                _s(
                  'This meaning has no other lexical alternative.',
                  'لا بديل آخر لهذا المعنى.',
                ),
              ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final term in alternatives)
                  ChoiceChip(
                    key: ValueKey('thesaurus-term-${sense.id}-${term.id}'),
                    selected: identical(_selected, term),
                    label: Text(
                      '${term.text}${term.labels.isEmpty ? '' : ' · ${term.labels.join(', ')}'}${term.note == null ? '' : ' (${term.note})'}',
                    ),
                    onSelected: !enabled
                        ? null
                        : (selected) => setState(
                            () => _selected = selected ? term : null,
                          ),
                  ),
              ],
            ),
            if (sense.relations.isNotEmpty ||
                sense.terms.any((term) => term.relations.isNotEmpty))
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text(
                  _s(
                    'Related concepts (not replacements)',
                    'مفاهيم ذات صلة (ليست بدائل)',
                  ),
                ),
                children: [
                  for (final relation in sense.relations)
                    ListTile(
                      dense: true,
                      title: Text(
                        '${relation.type}: ${relation.label ?? relation.target}',
                      ),
                    ),
                  for (final term in sense.terms)
                    for (final relation in term.relations)
                      ListTile(
                        dense: true,
                        title: Text(
                          '${term.text} · ${relation.type}: ${relation.label ?? relation.target}',
                        ),
                      ),
                ],
              ),
            const SizedBox(height: 6),
            Text(
              '${sense.source} · ${sense.id}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }

  String _posLabel(String pos) => switch (pos) {
    'n' => _s('noun', 'اسم'),
    'v' => _s('verb', 'فعل'),
    'a' || 's' => _s('adjective', 'صفة'),
    'r' => _s('adverb', 'ظرف'),
    _ => pos,
  };

  String _matchLabel(String reason) => switch (reason) {
    'wordnet-detachment' => _s('English word form', 'صيغة كلمة إنجليزية'),
    'unicode-noun-form' => _s('German noun form', 'صيغة اسم ألمانية'),
    'canonical-form' => _s('Unicode spelling', 'كتابة يونيكود'),
    _ => _s('source word form', 'صيغة الكلمة في المصدر'),
  };
}

/// What the thesaurus or the capture of a selection reports, in [language].
String _thesaurusMessage(String message, OfficeUiLanguage language) {
  String s(String english, String arabic) => language.label(english, arabic);
  final pack = _missingPack.firstMatch(message)?[1];
  if (pack != null) {
    return language.phrase(
      message,
      'Der Thesaurus für $pack ist nicht installiert.',
      'حزمة المكنز $pack غير مثبّتة.',
    );
  }
  return switch (message) {
    'Select text in a supported Word paragraph.' => s(
      'Select text in a supported Word paragraph.',
      'حدّد نصًا في فقرة مدعومة.',
    ),
    'Finish the current text composition before using Thesaurus.' => s(
      'Finish the current text composition before using Thesaurus.',
      'أنهِ إدخال النص الجاري قبل استخدام المكنز.',
    ),
    'Select a word or phrase within one paragraph.' => s(
      'Select a word or phrase within one paragraph.',
      'حدّد كلمة أو عبارة ضمن فقرة واحدة.',
    ),
    'The text selection is no longer valid. Select it again.' => s(
      'The text selection is no longer valid. Select it again.',
      'لم يعد تحديد النص صالحًا. حدّده مرة أخرى.',
    ),
    'Select a word or phrase, or place the caret inside a word.' => s(
      'Select a word or phrase, or place the caret inside a word.',
      'حدّد كلمة أو عبارة، أو ضع المؤشر داخل كلمة.',
    ),
    'Select a word or phrase containing text.' => s(
      'Select a word or phrase containing text.',
      'حدّد كلمة أو عبارة تحتوي على نص.',
    ),
    'The selection contains more than one language. Select a single-language word or phrase.' =>
      s(
        'The selection contains more than one language. Select a single-language word or phrase.',
        'يحتوي التحديد على أكثر من لغة. حدّد كلمة أو عبارة بلغة واحدة.',
      ),
    'This range contains protected, generated, or pending tracked content. Select ordinary text.' => s(
      'This range contains protected, generated, or pending tracked content. Select ordinary text.',
      'يحتوي هذا النطاق على محتوى محمي أو مُولّد أو تغييرات معلّقة. حدّد نصًا عاديًا.',
    ),
    'Select complete characters within a single paragraph.' => s(
      'Select complete characters within a single paragraph.',
      'حدّد أحرفًا كاملة ضمن فقرة واحدة.',
    ),
    'Thesaurus packs are available for English and German.' => s(
      'Thesaurus packs are available for English and German.',
      'تتوفر حزم المكنز للإنجليزية والألمانية.',
    ),
    'Select a word or a short phrase to look up.' => s(
      'Select a word or a short phrase to look up.',
      'حدّد كلمة أو عبارة قصيرة للبحث عنها.',
    ),
    'No entry was found in this pack or its supported word forms.' => s(
      'No entry was found in this pack or its supported word forms.',
      'لم يُعثر على مدخل في هذه الحزمة ولا في صيغ الكلمات المدعومة.',
    ),
    'The thesaurus pack could not be read or verified. Reinstall it and try again.' =>
      s(
        'The thesaurus pack could not be read or verified. Reinstall it and try again.',
        'تعذّرت قراءة حزمة المكنز أو التحقق منها. أعد تثبيتها وحاول مرة أخرى.',
      ),
    'The thesaurus pack changed. Look up the selection again.' => s(
      'The thesaurus pack changed. Look up the selection again.',
      'تغيّرت حزمة المكنز. ابحث عن التحديد مرة أخرى.',
    ),
    _ => message,
  };
}

final _missingPack = RegExp(r'^The (\S+) thesaurus pack is not installed\.$');
