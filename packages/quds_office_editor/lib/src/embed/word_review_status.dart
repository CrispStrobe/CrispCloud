import 'package:flutter/material.dart';

import '../proofing/word_proofing.dart';
import 'office_controller.dart';
import '../l10n/office_language.dart';
import '../l10n/office_plural.dart';

/// Always-visible entry points and honest live-check status for Word review.
/// This is host chrome; it never edits the document or starts manual providers.
class WordReviewStatusBar extends StatefulWidget {
  const WordReviewStatusBar({super.key, required this.controller});

  final WordEditorController controller;

  @override
  State<WordReviewStatusBar> createState() => _WordReviewStatusBarState();
}

/// The inputs of one status bar frame. The bar rebuilds only when one of
/// them changes, not for every keystroke or proofing progress notification.
typedef _StatusChrome = ({
  OfficeUiLanguage language,
  int pending,
  bool tracking,
  String? textLanguage,
  bool hasTarget,
  bool isSelection,
  bool enabled,
});

class _WordReviewStatusBarState extends State<WordReviewStatusBar> {
  WordEditorController get controller => widget.controller;
  WordProofingSession? _session;
  late _StatusChrome _chrome;
  int _pendingRevision = -1;
  int _pending = 0;

  @override
  void initState() {
    super.initState();
    _attach();
  }

  @override
  void didUpdateWidget(WordReviewStatusBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, controller)) {
      oldWidget.controller.removeListener(_onController);
      _session?.status.removeListener(_onStatus);
      _pendingRevision = -1;
      _attach();
    }
  }

  void _attach() {
    controller.addListener(_onController);
    _session = controller.proofing..status.addListener(_onStatus);
    _chrome = _readChrome();
  }

  @override
  void dispose() {
    controller.removeListener(_onController);
    _session?.status.removeListener(_onStatus);
    super.dispose();
  }

  _StatusChrome _readChrome() {
    // Tracked changes are counted once per content revision.
    final revision = controller.contentRevision;
    if (revision != _pendingRevision) {
      _pendingRevision = revision;
      _pending = controller.document.revisions
          .where((revision) => revision.accepted == null)
          .length;
    }
    final target = controller.textProofingTarget;
    return (
      language: OfficeUiLanguage.of(controller.config),
      pending: _pending,
      tracking: controller.document.trackRevisions,
      textLanguage: target?.language,
      hasTarget: target != null,
      isSelection: target?.isSelection == true,
      enabled: controller.proofing.enabled,
    );
  }

  void _onController() {
    if (!mounted) return;
    final session = controller.proofing;
    if (!identical(session, _session)) {
      _session?.status.removeListener(_onStatus);
      _session = session..status.addListener(_onStatus);
    }
    final next = _readChrome();
    if (next != _chrome) setState(() => _chrome = next);
  }

  void _onStatus() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final status = controller.proofing.status.value;
    final chrome = _chrome;
    final ui = chrome.language;
    final arabic = ui.isArabic;
    final german = ui.isGerman;
    String s(String english, String arabic) => ui.label(english, arabic);
    final pending = chrome.pending;
    final issueCount = status.issueCount;
    final languageLabel = !chrome.hasTarget
        ? s('Language', 'اللغة')
        : chrome.textLanguage ?? s('Mixed', 'لغات متعددة');
    final textScope = chrome.isSelection
        ? s('Selected text', 'النص المحدد')
        : s('Current paragraph', 'الفقرة الحالية');
    final languageTooltip =
        '$textScope · $languageLabel\n${s('Language and checking', 'اللغة والتدقيق')}';
    final issuesLabel = officeIssues(
      issueCount,
      arabic: arabic,
      german: german,
    );
    final changesLabel = officeChanges(pending, german: german);
    final String label;
    final IconData icon;
    switch (status.phase) {
      case WordProofingPhase.checking:
        label = s('Checking…', 'جارٍ التدقيق…');
        icon = Icons.hourglass_top;
      case WordProofingPhase.waiting:
        label = s('Waiting to check…', 'بانتظار توقف الكتابة…');
        icon = Icons.more_horiz;
      case WordProofingPhase.paused:
        label = s('Live checking paused', 'التدقيق التلقائي متوقف');
        icon = Icons.pause_circle_outline;
      case WordProofingPhase.notChecked:
        label = s('Not checked yet', 'لم يُدقّق بعد');
        icon = Icons.spellcheck;
      case WordProofingPhase.partial:
        label = ui.phrase(
          '$issuesLabel · partial check',
          '$issuesLabel · teilweise geprüft',
          '$issuesLabel · تدقيق جزئي',
        );
        icon = Icons.info_outline;
      case WordProofingPhase.complete:
        label = issueCount == 0
            ? s('No writing issues', 'لا توجد ملاحظات')
            : officeIssues(
                issueCount,
                arabic: arabic,
                german: german,
                writing: true,
              );
        icon = issueCount == 0 ? Icons.check_circle_outline : Icons.spellcheck;
    }
    return Material(
      key: const ValueKey('word-review-status'),
      color: Theme.of(context).colorScheme.surface,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: LayoutBuilder(
          builder: (context, constraints) => Row(
            children: [
              Expanded(
                child: Tooltip(
                  message: status.messageFor(controller.config),
                  child: TextButton.icon(
                    key: const ValueKey('word-review-writing-status'),
                    onPressed: () => controller.openReviewPane(),
                    icon: Icon(icon, size: 17),
                    label: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    style: TextButton.styleFrom(
                      alignment: AlignmentDirectional.centerStart,
                    ),
                  ),
                ),
              ),
              Tooltip(
                message: languageTooltip,
                child: constraints.maxWidth >= 560
                    ? ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: constraints.maxWidth * .26,
                        ),
                        child: TextButton.icon(
                          key: const ValueKey('word-review-language-status'),
                          onPressed: controller.showTextProofingOptions,
                          icon: const Icon(Icons.language, size: 17),
                          label: Text(
                            languageLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                    : IconButton(
                        key: const ValueKey('word-review-language-status'),
                        onPressed: controller.showTextProofingOptions,
                        icon: const Icon(Icons.language, size: 18),
                      ),
              ),
              Tooltip(
                message: ui.phrase(
                  '$changesLabel · Review tracked changes',
                  '$changesLabel · Nachverfolgte Änderungen prüfen',
                  '$pending تغييرات · مراجعة التغييرات المتعقبة',
                ),
                child: constraints.maxWidth < 340
                    ? IconButton(
                        key: const ValueKey('word-review-changes-status'),
                        onPressed: () => controller.openReviewPane(
                          tab: WordReviewPaneTab.changes,
                        ),
                        icon: Icon(
                          chrome.tracking
                              ? Icons.track_changes
                              : Icons.rate_review_outlined,
                          size: 18,
                        ),
                      )
                    : ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: constraints.maxWidth * .34,
                        ),
                        child: TextButton.icon(
                          key: const ValueKey('word-review-changes-status'),
                          onPressed: () => controller.openReviewPane(
                            tab: WordReviewPaneTab.changes,
                          ),
                          icon: Icon(
                            chrome.tracking
                                ? Icons.track_changes
                                : Icons.rate_review_outlined,
                            size: 17,
                          ),
                          label: Text(
                            arabic ? '$pending تغييرات' : changesLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
              ),
              IconButton(
                key: const ValueKey('word-review-thesaurus'),
                tooltip: s(
                  'Thesaurus (Shift+F7)',
                  'قاموس المرادفات (Shift+F7)',
                ),
                onPressed: controller.requestThesaurus,
                icon: const Icon(Icons.menu_book_outlined, size: 20),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
