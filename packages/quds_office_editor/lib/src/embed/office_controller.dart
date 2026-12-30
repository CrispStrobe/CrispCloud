import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' show Intl;
import 'package:quds_office_engine/quds_office_engine.dart';

import '../core/command_pipeline.dart';
import '../core/input_bridge.dart';
import '../core/virtual_viewport.dart';
import '../editor_sheet/inline_cell_editor.dart';
import '../editor_sheet/selection_matrix.dart';
import '../editor_sheet/sheet_font_metrics.dart';
import '../editor_sheet/sheet_scroll_extent.dart';
import '../editor_word/caret_engine.dart';
import '../editor_word/office_ruler.dart';
import '../editor_word/paint_run_text.dart';
import '../editor_word/proofing_geometry.dart';
import '../editor_word/table_history.dart';
import '../editor_word/word_run_metrics.dart';
import '../proofing/word_proofing.dart';
import 'office_clipboard.dart';
import 'office_host_fonts.dart';
import 'office_theme.dart';
import 'word_autocorrect.dart';
import 'word_page_layout.dart';
import 'word_picture_outline.dart';

part 'word_table_clipboard.dart';
part 'word_editor_controller.dart';
part 'sheet_editor_controller.dart';
part 'slide_editor_controller.dart';
part 'office_edit_history.dart';

/// The persistent review workspace shown beside (or below) a Word document.
enum WordReviewPaneTab { proofing, changes }

enum WordTableSortOutcome { applied, unchanged, unavailable, protectedRange }

/// The page variant of the header or footer currently being edited.
enum WordHeaderFooterVariant { standard, firstPage, evenPage }

/// Selection in a Notes pane, measured in [WordNotes.editableText] offsets.
/// The automatic note marker and its hidden separator are not editable text.
/// A line of the body and how far below the top edge of the view it is.
typedef _TopOfView = ({int paragraph, int offset, double below});

typedef WordNoteEditingTarget = ({
  WmlNote note,
  TextSelection selection,
  TextRange composing,
});

/// An immutable view of the selected text, or the whole current paragraph.
///
/// Keep this handle with a displayed control and supply it when applying an
/// option. The controller refuses a handle whose document, caret, source or
/// proofing settings have changed, including model edits made by a host.
@immutable
final class WordTextProofingTarget {
  const WordTextProofingTarget._(
    this._context,
    this._ranges, {
    required this.isSelection,
    required this.language,
    required this.checkingEnabled,
    required this.unavailableReason,
    this.scriptLanguages = const {},
    this.detectedLanguages = const {},
    this.detectionPending = false,
  });

  final bool isSelection;

  /// Effective language, or null when the target contains several languages.
  final String? language;

  /// The Word language of the target's text per script, in text order:
  /// `w:lang/@w:val` for Latin (and other non-complex) scripts,
  /// `w:lang/@w:bidi` for Arabic and Hebrew. A null value means the text of
  /// that script has several languages.
  final Map<TextScript, String?> scriptLanguages;

  /// Languages automatic detection found per script (null: several). Empty
  /// when detection is off, has not run yet ([detectionPending]) or found
  /// nothing certain.
  final Map<TextScript, String?> detectedLanguages;

  /// Detection is configured but has not run for this text yet; hosts may
  /// call [WordEditorController.detectTextProofingLanguages].
  final bool detectionPending;

  /// Whether "Apply detected language" would change a script's language.
  bool get canApplyDetectedLanguages =>
      canEdit &&
      detectedLanguages.entries.any((entry) {
        final detected = entry.value;
        if (detected == null) return true;
        final current = scriptLanguages[entry.key];
        return current == null ||
            primaryLanguageSubtag(current) != primaryLanguageSubtag(detected);
      });

  /// Whether this text permits proofing; null denotes a mixed selection.
  /// This is independent of the session's Check as you type preference.
  final bool? checkingEnabled;
  final String? unavailableReason;
  bool get canEdit => unavailableReason == null;

  final Object _context;
  final List<_WordTextProofingRange> _ranges;

  bool _matches(WordTextProofingTarget other) =>
      _context == other._context &&
      _ranges.length == other._ranges.length &&
      _ranges.indexed.every((entry) {
        final before = entry.$2;
        final after = other._ranges[entry.$1];
        return identical(before.paragraph, after.paragraph) &&
            before.start == after.start &&
            before.end == after.end &&
            before.source == after.source &&
            listEquals(before.inlines, after.inlines);
      });
}

final class _WordTextProofingRange {
  _WordTextProofingRange({
    required this.paragraph,
    required this.start,
    required this.end,
    required this.source,
  }) : inlines = List.unmodifiable(paragraph.inlines);

  final WmlParagraph paragraph;
  final int start;
  final int end;
  final String source;
  final List<WmlInline> inlines;
}

typedef _WordTextProofingParagraph = ({
  WmlParagraph paragraph,
  List<WmlContentControlData> controls,
  List<Object?> styleContext,
  bool generated,
});

/// Why the explicit thesaurus action could not capture an editable source.
enum WordThesaurusTargetStatus {
  ready,
  noText,
  multipleParagraphs,
  mixedLanguage,
  protectedContent,
  composing,
  unsupportedTarget,
  invalidRange,
}

final class WordThesaurusCapture {
  const WordThesaurusCapture._(this.status, {this.target, this.message});

  final WordThesaurusTargetStatus status;
  final WordThesaurusTarget? target;
  final String? message;
  bool get isReady => target != null;
}

/// Immutable source selection. Only [WordEditorController] can capture one;
/// it is independent of the spelling/grammar finding membership contract.
final class WordThesaurusTarget {
  WordThesaurusTarget._(
    this._owner,
    this._source,
    this._caret,
    this._selection,
    this._trackRevisions,
  );

  final WordEditorController _owner;
  final WordTextRangeTarget _source;
  final CaretEngine _caret;
  final ({
    WmlParagraph? paragraph,
    int offset,
    int? anchor,
    int? anchorParagraph,
  })
  _selection;
  final bool _trackRevisions;
  String get text => _source.text;
  String get language => _source.language;
  String get story => _source.story;
  int get start => _source.start;
  int get end => _source.end;
}

/// A returned provider result bound to one captured source and pack revision.
/// A literal candidate from this exact result is required for replacement.
final class WordThesaurusLookup {
  WordThesaurusLookup._(
    this.target,
    this.result,
    this.language,
    this._service,
    this._serviceRevision,
    this._generation,
  );

  final WordThesaurusTarget target;
  final OfficeThesaurusResult result;
  final String language;
  final OfficeThesaurusService _service;
  final int _serviceRevision;
  final int _generation;
}

/// One replacement inside a text, in UTF-16 offsets. An empty range inserts.
typedef OfficeTextChange = ({int start, int end, String text});

/// The paragraphs a whole-text conversion covers, as they were when captured.
///
/// [texts] holds each paragraph in full, so that a converter sees the words
/// around a selection; [ranges] says which part of it may change.
@immutable
final class WordTextScope {
  const WordTextScope._(
    this._paragraphs,
    this.texts,
    this.ranges, {
    required this.isSelection,
  });

  final List<WmlParagraph> _paragraphs;
  final List<String> texts;
  final List<({int start, int end})> ranges;

  /// False when nothing was selected and the scope is the whole text.
  final bool isSelection;
}

/// Live find/replace cursor shared by every host.
class OfficeFindSession {
  /// OfficeFindSession API.
  OfficeFindSession();

  /// hits API.
  List<OfficeFindHit> hits = <OfficeFindHit>[];

  /// index API.
  var index = -1;

  /// options API.
  OfficeFindOptions? options;

  /// active API.
  var active = false;

  /// current API.
  OfficeFindHit? get current =>
      index >= 0 && index < hits.length ? hits[index] : null;

  /// clear API.
  void clear() {
    hits = <OfficeFindHit>[];
    index = -1;
    options = null;
    active = false;
  }
}

/// Shared undo, dirty-state, and interaction mode for every embedded editor.
abstract class OfficeController extends ChangeNotifier {
  /// OfficeController API.
  OfficeController({OfficeSurfaceConfig? config})
    : _config = config ?? const OfficeSurfaceConfig() {
    commands.addListener(_onCommands);
  }

  /// commands API.
  final CommandPipeline commands = CommandPipeline();

  /// viewport API.
  final VirtualViewport viewport = VirtualViewport();

  /// findSession API.
  final OfficeFindSession findSession = OfficeFindSession();

  /// Host chrome: Ctrl+F.
  VoidCallback? onFindRequested;

  /// Host chrome: Ctrl+H.
  VoidCallback? onReplaceRequested;

  /// Host chrome: Ctrl+P.
  VoidCallback? onPrintRequested;

  /// Host chrome: F7.
  VoidCallback? onSpellCheckRequested;

  /// Gives a host's configured shortcuts priority over the surface defaults.
  /// Return true after dispatching a command or retiring a default binding.
  /// Only focused document surfaces call this hook; native text fields keep
  /// their own editing actions. Null preserves standalone editor shortcuts.
  bool Function(KeyEvent event)? onShortcutKeyEvent;

  /// The text between the start of the edited paragraph or cell and the
  /// caret. Empty when a selection would be replaced, or when typing starts a
  /// new cell or shape text. Null when nothing takes typed text right now.
  String? get textBeforeCaret => null;

  /// Types [text] as a keyboard would, first deleting [delete] UTF-16 units
  /// before the caret. A selection is replaced and [delete] is ignored.
  ///
  /// Keyboards drawn by the host use this. They must not rely on the platform
  /// input method, which knows only its own layout.
  void typeText(String text, {int delete = 0}) {}

  /// Fired after [find] / [findNext] updates [findSession].
  void Function(OfficeFindHit? hit)? onFindResult;

  OfficeSurfaceConfig _config;
  var _dirty = false;
  var _disposed = false;
  var _contentRevision = 0;

  /// config API.
  OfficeSurfaceConfig get config => _config;

  /// mode API.
  OfficeInteractionMode get mode => _config.mode;

  /// theme API.
  OfficeTheme get theme => _config.theme;

  /// isDirty API.
  bool get isDirty => _dirty || _hasPendingEdits;

  /// Allows asynchronous host workflows to reject a closed editor safely.
  bool get isDisposed => _disposed;

  // Drafts contribute to dirty state without replacing the state of unrelated
  // committed commands. Discarding a draft therefore cannot clear those edits.
  bool get _hasPendingEdits => false;

  /// Monotonic revision for controller-observed document changes. Hosts can
  /// capture this after committing pending edits and compare it after an
  /// asynchronous save. Caret, viewport and layout notifications do not advance
  /// it; changed note, cell and slide text drafts do, before their undo command
  /// is committed. Discarding a changed draft advances it as well.
  int get contentRevision => _contentRevision;

  /// canUndo API.
  bool get canUndo => commands.canUndo;

  /// canRedo API.
  bool get canRedo => commands.canRedo;

  /// kind API.
  OpcPackageKind get kind;

  /// config API.
  set config(OfficeSurfaceConfig value) {
    if (identical(_config, value)) {
      return;
    }
    _config = value;
    notifyListeners();
  }

  /// Assigns [value] without notifying listeners (safe during widget build).
  void syncConfig(OfficeSurfaceConfig value) {
    final bool directionChanged = _config.textDirection != value.textDirection;
    _config = value;
    if (directionChanged) {
      onSurfaceDirectionChanged();
    }
  }

  /// Hook when [OfficeSurfaceConfig.textDirection] changes (e.g. studio language).
  void onSurfaceDirectionChanged() {}

  /// setMode API.
  void setMode(OfficeInteractionMode mode) {
    _config = _config.copyWith(mode: mode);
    if (!config.allowsMutation) {
      detachInput();
    }
    notifyListeners();
  }

  /// markClean API.
  void markClean() {
    _dirty = false;
    notifyListeners();
  }

  /// Hosts and surfaces call this after pointer-driven state changes.
  void refresh() {
    notifyListeners();
  }

  /// undo API.
  void undo() {
    if (!config.enableUndo || !config.allowsMutation || !commands.canUndo) {
      return;
    }
    beforeHistoryChange();
    commands.undo();
    afterHistoryChange();
  }

  /// redo API.
  void redo() {
    if (!config.enableUndo || !config.allowsMutation || !commands.canRedo) {
      return;
    }
    beforeHistoryChange();
    commands.redo();
    afterHistoryChange();
  }

  /// Snapshot state that IME must not echo back after undo/redo.
  void beforeHistoryChange() {}

  /// Relayout / refresh after undo/redo.
  void afterHistoryChange() {}

  /// Applies active editor drafts and records their undo commands.
  ///
  /// Hosts should call this before capturing [contentRevision] for a save.
  /// [isDirty] already includes changed drafts, so a close prompt can inspect it
  /// without committing. Both byte-saving APIs also commit drafts.
  void commitPendingEdits() {}

  /// saveBytes API.
  Uint8List saveBytes({String? password});

  /// Encodes the package, using a worker isolate when the file is large.
  ///
  /// Unlike [saveBytes], this does not mark the controller clean — the host
  /// should call [markClean] after the bytes are written to disk.
  Future<Uint8List> saveBytesAsync({String? password}) async {
    commitPendingEdits();
    return saveBytes(password: password);
  }

  /// detachInput API.
  void detachInput();

  /// canCopy API.
  bool get canCopy => false;

  /// canCut API.
  bool get canCut => canCopy && config.allowsMutation;

  /// canPaste API.
  bool get canPaste => config.allowsMutation;

  /// selectAll API.
  void selectAll() {}

  /// copyToClipboard API.
  Future<void> copyToClipboard() async {}

  /// cutToClipboard API.
  Future<void> cutToClipboard() async {
    await copyToClipboard();
  }

  /// pasteFromClipboard API.
  Future<void> pasteFromClipboard({
    OfficePasteMode mode = OfficePasteMode.keepSource,
  }) async {}

  /// semanticsLabel API.
  String get semanticsLabel;

  /// semanticsValue API.
  String get semanticsValue;

  /// canFind API.
  bool get canFind => true;

  /// canPrint API.
  bool get canPrint => true;

  /// hasTrackedChanges API.
  bool get hasTrackedChanges => false;

  /// documentProperties API.
  OfficeDocumentProperties get documentProperties;

  /// documentProperties API.
  set documentProperties(OfficeDocumentProperties value);

  /// documentStats API.
  OfficeTextStats get documentStats;

  /// selectionStats API.
  OfficeTextStats get selectionStats => documentStats;

  /// collectFindHits API.
  List<OfficeFindHit> collectFindHits(OfficeFindOptions options);

  /// applyReplace API.
  int applyReplace(OfficeFindOptions options, {OfficeFindHit? only});

  /// exportPdf API.
  Uint8List exportPdf({
    OfficePrintSettings settings = const OfficePrintSettings(),
    SfntFont? font,
    OfficeFontSet? fonts,
  });

  /// revealFindHit API.
  void revealFindHit(OfficeFindHit hit) {}

  /// find API.
  List<OfficeFindHit> find(OfficeFindOptions options) {
    final hits = collectFindHits(options);
    _showHits(options, hits, 0);
    return hits;
  }

  void _showHits(
    OfficeFindOptions options,
    List<OfficeFindHit> hits,
    int index,
  ) {
    final hit = hits.elementAtOrNull(index);
    if (hit != null) {
      revealFindHit(hit);
    }
    // A rejected reveal (for example, an invalid worksheet draft) must not
    // replace the previous query, result list or selected result.
    findSession
      ..active = true
      ..options = options
      ..hits = hits
      ..index = hit == null ? -1 : index;
    onFindResult?.call(hit);
    notifyListeners();
  }

  /// findNext API.
  OfficeFindHit? findNext({bool wrap = true}) {
    if (findSession.hits.isEmpty) {
      final OfficeFindOptions? options = findSession.options;
      if (options != null) {
        find(options);
      }
      return findSession.current;
    }
    final int nextIndex;
    if (findSession.index + 1 < findSession.hits.length) {
      nextIndex = findSession.index + 1;
    } else if (wrap && findSession.hits.isNotEmpty) {
      nextIndex = 0;
    } else {
      return findSession.current;
    }
    final OfficeFindHit? hit =
        nextIndex >= 0 && nextIndex < findSession.hits.length
        ? findSession.hits[nextIndex]
        : null;
    if (hit != null) {
      revealFindHit(hit);
    }
    findSession.index = nextIndex;
    onFindResult?.call(hit);
    notifyListeners();
    return hit;
  }

  /// findPrevious API.
  OfficeFindHit? findPrevious({bool wrap = true}) {
    if (findSession.hits.isEmpty) {
      return findNext(wrap: wrap);
    }
    final int previousIndex;
    if (findSession.index > 0) {
      previousIndex = findSession.index - 1;
    } else if (wrap && findSession.hits.isNotEmpty) {
      previousIndex = findSession.hits.length - 1;
    } else {
      previousIndex = findSession.index;
    }
    final OfficeFindHit? hit =
        previousIndex >= 0 && previousIndex < findSession.hits.length
        ? findSession.hits[previousIndex]
        : null;
    if (hit != null) {
      revealFindHit(hit);
    }
    findSession.index = previousIndex;
    onFindResult?.call(hit);
    notifyListeners();
    return hit;
  }

  /// replace API.
  int replace(OfficeFindOptions options, {OfficeFindHit? only}) {
    if (!config.allowsMutation) {
      return 0;
    }
    final before = findSession.hits;
    final at = only == null ? -1 : before.indexOf(only);
    final int count = applyReplace(options, only: only);
    if (count > 0) {
      final hits = collectFindHits(options);
      // Goes on behind the new text, which may have what was looked for, too.
      final next = at < 0 ? 0 : at + 1 + hits.length - before.length;
      _showHits(options, hits, next < hits.length ? math.max(0, next) : 0);
    }
    return count;
  }

  /// replaceAll API.
  int replaceAll(OfficeFindOptions options) {
    if (!config.allowsMutation) {
      return 0;
    }
    final int count = applyReplace(options);
    findSession
      ..options = options
      ..hits = const <OfficeFindHit>[]
      ..index = -1;
    notifyListeners();
    return count;
  }

  /// requestFind API.
  void requestFind() {
    findSession.active = true;
    onFindRequested?.call();
    notifyListeners();
  }

  /// requestReplace API.
  void requestReplace() {
    findSession.active = true;
    onReplaceRequested?.call();
    notifyListeners();
  }

  /// requestPrint API.
  void requestPrint() {
    onPrintRequested?.call();
  }

  /// requestSpellCheck API.
  void requestSpellCheck() {
    onSpellCheckRequested?.call();
  }

  /// closeFind API.
  void closeFind() {
    findSession.clear();
    notifyListeners();
  }

  /// replaceCurrent API.
  int replaceCurrent() {
    final OfficeFindHit? hit = findSession.current;
    final OfficeFindOptions? options = findSession.options;
    if (hit == null || options == null) {
      return 0;
    }
    final count = replace(options, only: hit);
    // Such as the result of a formula. The others can still be replaced.
    if (count == 0 &&
        config.allowsMutation &&
        identical(findSession.current, hit) &&
        hit.kind != OpcPackageKindHint.word) {
      findNext();
    }
    return count;
  }

  void _onCommands() {
    _contentRevision++;
    _dirty = true;
    if (_editNotifyDepth > 0 && coalesceEditNotifications) {
      // The edit in progress notifies once when it is done.
      _commandNotifyPending = true;
      return;
    }
    notifyListeners();
  }

  /// Typing edits commit undo commands before they lay out and notify.
  /// While one runs, the command stack's notification is folded into the
  /// edit's own, so listeners (chrome, proofing, the editor widget) run once
  /// per keystroke instead of twice, and never see the model before the
  /// relayout. `--dart-define=QUDS_COALESCE_EDIT_NOTIFY=false` turns it off.
  static bool coalesceEditNotifications = const bool.fromEnvironment(
    'QUDS_COALESCE_EDIT_NOTIFY',
    defaultValue: true,
  );

  int _editNotifyDepth = 0;
  bool _commandNotifyPending = false;

  /// Runs [edit] with command notifications folded into one notification
  /// (the edit's own, or one at the end when it did not notify).
  T _coalescingNotifications<T>(T Function() edit) {
    _editNotifyDepth++;
    try {
      return edit();
    } finally {
      _editNotifyDepth--;
      if (_editNotifyDepth == 0 && _commandNotifyPending) {
        _commandNotifyPending = false;
        notifyListeners();
      }
    }
  }

  @override
  /// notifyListeners API.
  void notifyListeners() {
    if (_disposed) {
      return;
    }
    _commandNotifyPending = false;
    super.notifyListeners();
  }

  @override
  /// dispose API.
  void dispose() {
    _disposed = true;
    commands.removeListener(_onCommands);
    detachInput();
    super.dispose();
  }
}
