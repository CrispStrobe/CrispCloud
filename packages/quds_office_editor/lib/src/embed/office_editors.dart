import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:super_drag_and_drop/super_drag_and_drop.dart';

import '../l10n/office_language.dart';
import '../editor_sheet/render_sheet_grid.dart';
import '../editor_slide/render_slide_stage.dart';
import '../editor_word/paint_run_text.dart';
import '../editor_word/render_word_canvas.dart';
import 'office_clipboard.dart';
import 'office_context_menu.dart';
import 'office_controller.dart';
import 'office_direction_keys.dart';
import 'office_theme.dart';
import 'sheet_filter_menu.dart';
import 'word_image_import.dart';
import 'word_notes_pane.dart';
import 'word_proofing_dialog.dart';
import 'word_review_dialog.dart';
import 'word_review_pane.dart';
import 'word_review_status.dart';
import 'word_table_dialog.dart';
import 'word_tab_indent_dialog.dart';
import 'word_thesaurus_dialog.dart';
import '../proofing/word_proofing.dart';

/// Class OfficeUndoIntent.
class OfficeUndoIntent extends Intent {
  /// OfficeUndoIntent API.
  const OfficeUndoIntent();
}

/// Class OfficeRedoIntent.
class OfficeRedoIntent extends Intent {
  /// OfficeRedoIntent API.
  const OfficeRedoIntent();
}

/// Class OfficeSelectAllIntent.
class OfficeSelectAllIntent extends Intent {
  /// OfficeSelectAllIntent API.
  const OfficeSelectAllIntent();
}

/// Class OfficeCopyIntent.
class OfficeCopyIntent extends Intent {
  /// OfficeCopyIntent API.
  const OfficeCopyIntent();
}

/// Class OfficeCutIntent.
class OfficeCutIntent extends Intent {
  /// OfficeCutIntent API.
  const OfficeCutIntent();
}

/// Class OfficePasteIntent.
class OfficePasteIntent extends Intent {
  /// OfficePasteIntent API.
  const OfficePasteIntent([this.mode = OfficePasteMode.keepSource]);

  /// mode API.
  final OfficePasteMode mode;
}

/// Class OfficeFindIntent.
class OfficeFindIntent extends Intent {
  /// OfficeFindIntent API.
  const OfficeFindIntent();
}

/// Class OfficeReplaceIntent.
class OfficeReplaceIntent extends Intent {
  /// OfficeReplaceIntent API.
  const OfficeReplaceIntent();
}

/// Class OfficePrintIntent.
class OfficePrintIntent extends Intent {
  /// OfficePrintIntent API.
  const OfficePrintIntent();
}

/// Class OfficeSpellCheckIntent.
class OfficeSpellCheckIntent extends Intent {
  /// OfficeSpellCheckIntent API.
  const OfficeSpellCheckIntent();
}

/// Look up the selected word or phrase without changing the document.
class OfficeThesaurusIntent extends Intent {
  const OfficeThesaurusIntent();
}

/// Class OfficeFindNextIntent.
class OfficeFindNextIntent extends Intent {
  /// OfficeFindNextIntent API.
  const OfficeFindNextIntent({this.forward = true});

  /// forward API.
  final bool forward;
}

/// Handles document shortcuts from Focus.onKeyEvent (Shortcuts is a child).
bool officeHandleDocumentShortcut(OfficeController controller, KeyEvent event) {
  if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
    return false;
  }
  final bool ctrl =
      HardwareKeyboard.instance.isControlPressed ||
      HardwareKeyboard.instance.isMetaPressed;
  final bool shift = HardwareKeyboard.instance.isShiftPressed;
  if (ctrl && event.logicalKey == LogicalKeyboardKey.keyF) {
    controller.requestFind();
    return true;
  }
  if (HardwareKeyboard.instance.isControlPressed &&
      !HardwareKeyboard.instance.isMetaPressed &&
      event.logicalKey == LogicalKeyboardKey.keyH) {
    controller.requestReplace();
    return true;
  }
  if (ctrl && !shift && event.logicalKey == LogicalKeyboardKey.keyP) {
    controller.requestPrint();
    return true;
  }
  if (event.logicalKey == LogicalKeyboardKey.f3) {
    if (controller.findSession.hits.isEmpty &&
        (controller.findSession.options == null ||
            controller.findSession.options!.query.isEmpty)) {
      controller.requestFind();
    } else {
      _stepDocumentFind(controller, forward: !shift);
    }
    return true;
  }
  if (event.logicalKey == LogicalKeyboardKey.f7) {
    if (controller is WordEditorController &&
        HardwareKeyboard.instance.isAltPressed &&
        !ctrl) {
      _stepWritingFinding(controller, shift ? -1 : 1);
      return true;
    }
    if (shift &&
        controller is WordEditorController &&
        !ctrl &&
        !HardwareKeyboard.instance.isAltPressed) {
      controller.requestThesaurus();
      return true;
    }
    controller.requestSpellCheck();
    return true;
  }
  if (event.logicalKey == LogicalKeyboardKey.escape &&
      controller.findSession.active) {
    controller.closeFind();
    return true;
  }
  if (ctrl && controller.config.allowsMutation) {
    if (controller is WordEditorController) {
      if (event.logicalKey == LogicalKeyboardKey.keyB) {
        controller.applyRunFormat((WmlRunProps p) => p.bold = !p.bold);
        return true;
      }
      if (event.logicalKey == LogicalKeyboardKey.keyI) {
        controller.applyRunFormat((WmlRunProps p) => p.italic = !p.italic);
        return true;
      }
      if (event.logicalKey == LogicalKeyboardKey.keyU) {
        controller.applyRunFormat((WmlRunProps p) {
          p.underline = p.underline == WmlUnderline.none
              ? WmlUnderline.single
              : WmlUnderline.none;
        });
        return true;
      }
    }
  }
  return false;
}

void _stepWritingFinding(WordEditorController controller, int delta) {
  if (controller.input.composing.isValid &&
      !controller.input.composing.isCollapsed) {
    return;
  }
  controller.openReviewPane();
  controller.stepProofingIssue(delta);
}

class _WritingFindingIntent extends Intent {
  const _WritingFindingIntent(this.delta);

  final int delta;
}

class _WordContextIntent extends Intent {
  const _WordContextIntent();
}

/// A dropped file whose host may need to authorize access before reading.
typedef WordDroppedFile =
    Future<Uint8List?> Function(
      Future<Uint8List?> Function(String path) readLocalPath,
    );

/// Embeddable Word surface with focus, IME, shortcuts, and chrome slots.
class QudsWordEditor extends StatefulWidget {
  /// QudsWordEditor API.
  const QudsWordEditor({
    super.key,
    required this.controller,
    this.config,
    this.focusNode,
    this.toolbarBuilder,
    this.statusBarBuilder,
    this.findBarBuilder,
    this.navigationBuilder,
    this.notesPaneBuilder,
    this.enableImageDrop = false,
    this.fileDropBuilder,
    this.onViewportChanged,
    this.trimTrailingPageWhitespace = false,
    this.wrapsToWindow = false,
    this.onImageDropRejected,
    this.onSelectionChanged,
    this.onCommentContextMenuRequested,
    this.onRulerSettingsRequested,
    this.enableLiveProofing = true,
    this.showReviewStatus = true,
    this.thesaurusService,
    this.onPasteOverride,
  });

  /// controller API.
  final WordEditorController controller;

  /// config API.
  final OfficeSurfaceConfig? config;

  /// focusNode API.
  final FocusNode? focusNode;

  /// Function API.
  final Widget Function(BuildContext context, WordEditorController controller)?
  /// toolbarBuilder API.
  toolbarBuilder;

  /// Function API.
  final Widget Function(BuildContext context, WordEditorController controller)?
  /// statusBarBuilder API.
  statusBarBuilder;

  /// Function API.
  final Widget Function(BuildContext context, WordEditorController controller)?
  /// findBarBuilder API.
  findBarBuilder;

  /// Function API.
  final Widget Function(BuildContext context, WordEditorController controller)?
  /// navigationBuilder API.
  navigationBuilder;

  /// Function API.
  final Widget Function(BuildContext context, WordEditorController controller)?
  /// notesPaneBuilder API.
  notesPaneBuilder;

  /// Optional host paste hook. It runs before the editor's text paste; the
  /// host must perform the normal paste itself when the clipboard has no
  /// files/images. This lets Mail turn Cmd/Ctrl+V into attachments without
  /// changing text paste for other editors.
  final Future<void> Function({required bool keepTextOnly})? onPasteOverride;

  /// Wraps the text to the width of the editor instead of showing the pages of
  /// the document, whose page setup it keeps. Headers and footers are shown on
  /// pages again while they are edited.
  final bool wrapsToWindow;

  /// Allows importing images dragged onto the editable document canvas.
  final bool enableImageDrop;

  /// Wraps the canvas with a host file-drop target. The host must keep any
  /// needed file access available until the import callback completes.
  final Widget Function(
    Widget canvas,
    Future<void> Function(Offset position, List<WordDroppedFile> files)
    importFiles,
  )?
  fileDropBuilder;

  /// Handles pointer-driven page and zoom changes independently of edits.
  final VoidCallback? onViewportChanged;

  /// Limit scrolling past the final line on a disposable compose surface.
  final bool trimTrailingPageWhitespace;

  /// Called when a drop contains an image the editor cannot embed.
  final VoidCallback? onImageDropRejected;

  /// onSelectionChanged API.
  final VoidCallback? onSelectionChanged;

  /// Opens the host's context menu at the active comment caret when the user
  /// presses the Menu key or Shift+F10. The host owns the comment canvas and
  /// must validate its current source and restore focus after dismissal.
  final VoidCallback? onCommentContextMenuRequested;

  /// Opens the host's tab stop and indent settings from the horizontal ruler.
  final VoidCallback? onRulerSettingsRequested;

  /// Enables background checks on first attachment unless the session already
  /// has an explicit preference. Optional manual providers remain explicit.
  final bool enableLiveProofing;

  /// Shows live check status and entry points to the non-modal review pane.
  final bool showReviewStatus;

  /// Uses the installed offline packs by default. Hosts may inject their own
  /// verified pack loader without coupling the engine to Flutter assets.
  final OfficeThesaurusService? thesaurusService;

  @override
  /// createState API.
  State<QudsWordEditor> createState() => _QudsWordEditorState();
}

class _QudsWordEditorState extends State<QudsWordEditor>
    with WidgetsBindingObserver {
  late final FocusNode _focus;
  late final bool _ownsFocus;
  Timer? _caretBlink;
  bool _caretCanBlink = false;
  bool _animationsEnabled = true;
  bool _appActive = true;
  final GlobalKey _canvasKey = GlobalKey(debugLabel: 'word-document-canvas');
  OverlayEntry? _contextMenu;
  bool _contextKeyboard = false;
  bool _proofingOpen = false;
  bool _thesaurusOpen = false;
  WordProofingIssue? _contextProofingIssue;
  int? _contextContentRevision;
  Timer? _inlineReviewTimer;
  ModalRoute<dynamic>? _inputRoute;
  bool? _inputRouteWasCurrent;
  final _directionKeys = OfficeDirectionKeyChord();
  late final bool Function() _inputGuard = _allowsWordInput;

  bool _allowsWordInput() =>
      mounted &&
      _focus.hasPrimaryFocus &&
      (_inputRoute?.isCurrent ?? true) &&
      _c.config.allowsMutation;

  /// controller API.
  WordEditorController get _c => widget.controller;

  var _readingImageDrop = false;

  Widget _wrapped(Widget Function() canvas) {
    void wrap(double? width) {
      final wrapped = _c.wrapsToWindow;
      _c.wrapToWindow(
        width,
        letterSize: MediaQuery.textScalerOf(context).scale(1),
      );
      if (_c.wrapsToWindow == wrapped) return;
      // The host shows the zoom and the pages, but is being built.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _c.refreshView();
      });
    }

    if (!widget.wrapsToWindow) {
      wrap(null);
      return _withImageDrop(canvas());
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        wrap(_c.isEditingHeaderFooter ? null : constraints.maxWidth);
        return _withImageDrop(canvas());
      },
    );
  }

  Widget _withImageDrop(Widget canvas) {
    if (!widget.enableImageDrop || !_c.config.allowsMutation) return canvas;
    if (widget.fileDropBuilder case final buildTarget?) {
      return buildTarget(
        canvas,
        (position, files) => _receiveImageDrop(position, [
          for (final file in files) () => file(WordImageImport.readLocalPath),
        ]),
      );
    }
    return DropRegion(
      formats: const [Formats.fileUri, ...WordImageImport.formats],
      onDropOver: (event) {
        final items = event.session.items;
        return !_readingImageDrop &&
                (_inputRoute?.isCurrent ?? true) &&
                _c.canImportPictures &&
                event.session.allowedOperations.contains(DropOperation.copy) &&
                items.length <= WordImageImport.maxDropItems &&
                items.any(
                  (item) =>
                      item.canProvide(Formats.fileUri) ||
                      WordImageImport.formats.any(item.canProvide),
                )
            ? DropOperation.copy
            : DropOperation.none;
      },
      onPerformDrop: (event) async {
        if (event.acceptedOperation != DropOperation.copy) return;
        // Begin the reads during the native callback. Decoding can finish
        // after the drag session has ended.
        unawaited(
          _receiveImageDrop(event.position.global, [
            for (final item in event.session.items)
              () async {
                final reader = item.dataReader;
                return reader == null
                    ? null
                    : WordImageImport.readBytes(reader, localFiles: true);
              },
          ]),
        );
      },
      child: canvas,
    );
  }

  Future<void> _receiveImageDrop(
    Offset position,
    List<Future<Uint8List?> Function()> readers,
  ) async {
    if (!mounted ||
        _readingImageDrop ||
        !(_inputRoute?.isCurrent ?? true) ||
        !_c.canImportPictures ||
        readers.isEmpty ||
        readers.length > WordImageImport.maxDropItems) {
      return;
    }
    final controller = _c;
    final document = controller.document;
    final revision = controller.contentRevision;
    final render = _canvasKey.currentContext?.findRenderObject();
    if (render is! RenderWordCanvas) return;
    final target = render.pictureDropPosition(position);
    if (target == null) return;
    bool current() =>
        mounted &&
        identical(controller, _c) &&
        identical(document, controller.document) &&
        (_inputRoute?.isCurrent ?? true) &&
        controller.canImportPictures &&
        controller.contentRevision == revision;
    _readingImageDrop = true;
    try {
      final batches = await Future.wait([for (final read in readers) read()]);
      if (!current()) return;
      final pictures = <OfficeVisual>[];
      var size = 0;
      var embedded = 0;
      for (final bytes in batches) {
        if (bytes == null ||
            bytes.length > WordImageImport.maxBatchBytes - size) {
          continue;
        }
        size += bytes.length;
        final picture = await WordImageImport.normalize(
          bytes,
          onDecoded: (encoded, image) {
            if (encoded.length <= WordImageImport.maxBatchBytes - embedded &&
                current() &&
                identical(
                  _canvasKey.currentContext?.findRenderObject(),
                  render,
                )) {
              render.primeDroppedPicture(encoded, image);
            }
          },
        );
        if (!current()) return;
        if (picture == null) continue;
        final outputSize = picture.imageBytes!.length;
        if (outputSize > WordImageImport.maxBatchBytes - embedded) continue;
        embedded += outputSize;
        pictures.add(picture);
      }
      if (pictures.isEmpty ||
          !controller.insertImportedPictures(
            pictures,
            after: target.paragraph,
            inlineOffset: target.offset,
          )) {
        widget.onImageDropRejected?.call();
        return;
      }
      _focus.requestFocus();
      if (pictures.length != readers.length) {
        widget.onImageDropRejected?.call();
      }
    } finally {
      _readingImageDrop = false;
    }
  }

  WordReviewStatusBar? _statusBar;

  /// One instance per controller: editor rebuilds (every keystroke) skip the
  /// status bar, which rebuilds only for its own state transitions.
  WordReviewStatusBar _reviewStatusBar() {
    final cached = _statusBar;
    if (cached != null && identical(cached.controller, _c)) return cached;
    return _statusBar = WordReviewStatusBar(controller: _c);
  }

  @override
  /// initState API.
  void initState() {
    super.initState();
    _ownsFocus = widget.focusNode == null;
    _focus = widget.focusNode ?? FocusNode(debugLabel: 'QudsWordEditor');
    _c.input.inputAllowed = _inputGuard;
    _c.detachInput();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _appActive = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    _c.addListener(_onCtrl);
    SemanticsBinding.instance.addSemanticsEnabledListener(_onSemanticsChanged);
    _c.onSpellCheckRequested ??= _openProofing;
    _c.onThesaurusRequested ??= _openThesaurus;
    PaintingBinding.instance.systemFonts.addListener(_onSystemFonts);
    _c.onRequestFocus = () {
      if (mounted && (_inputRoute?.isCurrent ?? true)) {
        _focus.requestFocus();
      }
    };
    if (widget.config != null) {
      _c.syncConfig(widget.config!);
    }
    if (_c.config.autofocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && (_inputRoute?.isCurrent ?? true)) _focus.requestFocus();
      });
    }
    _enableLiveProofing();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _animationsEnabled = TickerMode.valuesOf(context).enabled;
    _c.input.viewId = View.of(context).viewId;
    final route = ModalRoute.of(context);
    final isCurrent = route?.isCurrent ?? true;
    final routeChanged =
        !identical(_inputRoute, route) || _inputRouteWasCurrent != isCurrent;
    _inputRoute = route;
    _inputRouteWasCurrent = isCurrent;
    _syncCaretBlink();
    if (!routeChanged) return;
    if (!isCurrent) _dismissContextMenu();
    // A route can cover or reveal Word without changing its primary focus
    // (for example a requestFocus:false dialog). Reconcile the IME after the
    // route update even when no FocusNode notification will arrive.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _onFocus();
    });
  }

  @override
  /// didUpdateWidget API.
  void didUpdateWidget(QudsWordEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, _c)) {
      if (identical(oldWidget.controller.input.inputAllowed, _inputGuard)) {
        oldWidget.controller.detachInput();
        oldWidget.controller.input.inputAllowed = () => false;
      }
      oldWidget.controller.removeListener(_onCtrl);
      if (oldWidget.controller.onSpellCheckRequested == _openProofing) {
        oldWidget.controller.onSpellCheckRequested = null;
      }
      if (oldWidget.controller.onThesaurusRequested == _openThesaurus) {
        oldWidget.controller.onThesaurusRequested = null;
      }
      oldWidget.controller.onRequestFocus = null;
      _c.input.viewId = View.of(context).viewId;
      _c.input.inputAllowed = _inputGuard;
      _c.detachInput();
      _c.addListener(_onCtrl);
      _c.onSpellCheckRequested ??= _openProofing;
      _c.onThesaurusRequested ??= _openThesaurus;
      _c.onRequestFocus = () {
        if (mounted && (_inputRoute?.isCurrent ?? true)) {
          _focus.requestFocus();
        }
      };
      _dismissContextMenu();
      _enableLiveProofing();
    }
    if (widget.config != null && !identical(widget.config, _c.config)) {
      _c.syncConfig(widget.config!);
    }
    if (!oldWidget.enableLiveProofing && widget.enableLiveProofing) {
      _enableLiveProofing();
    }
    // Replacing a controller need not change the FocusNode, so no focus event
    // is guaranteed to attach the new controller or apply its mode.
    _onFocus();
  }

  void _onSystemFonts() {
    PaintRunText.clearAdvanceCache();
    if (mounted) {
      _c.refreshMetrics();
    }
  }

  Future<void> _openProofing() async {
    if (!mounted || _proofingOpen) return;
    _c.commitPendingEdits();
    _c.openReviewPane();
    await _checkProofing(includeManualProviders: true);
  }

  void _openThesaurus() => unawaited(_presentThesaurus());

  Future<void> _presentThesaurus({WordThesaurusCapture? capture}) async {
    if (!mounted || _thesaurusOpen || _proofingOpen) return;
    final controller = _c;
    final target = capture ?? controller.captureThesaurusTarget();
    if (target.status == WordThesaurusTargetStatus.composing ||
        (controller.input.composing.isValid &&
            !controller.input.composing.isCollapsed)) {
      // The helper reports the refusal without opening a route. Do not run
      // modal focus restoration: attaching the editor would clear its IME.
      await showWordThesaurusDialog(
        context,
        controller: controller,
        service: widget.thesaurusService,
        capture: target,
      );
      return;
    }
    _thesaurusOpen = true;
    try {
      await showWordThesaurusDialog(
        context,
        controller: controller,
        service: widget.thesaurusService,
        capture: target,
      );
    } finally {
      _thesaurusOpen = false;
      if (mounted &&
          identical(controller, _c) &&
          (_inputRoute?.isCurrent ?? true)) {
        _focus.requestFocus();
      }
    }
  }

  void _enableLiveProofing() {
    if (!widget.enableLiveProofing) return;
    final controller = _c;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.enableLiveProofing && identical(controller, _c)) {
        controller.proofing.enableBackgroundByDefault();
      }
    });
  }

  Future<void> _checkProofing({required bool includeManualProviders}) async {
    final controller = _c;
    try {
      if (includeManualProviders) {
        await controller.checkDocumentProofing();
      } else {
        await controller.proofing.checkNow(includeManualProviders: false);
      }
    } on Object {
      // Provider failures are normally summarized by the session. Keep the
      // editable surface alive if a host provider fails outside that contract.
      if (mounted && identical(controller, _c)) controller.openReviewPane();
    }
  }

  Future<void> _openReviewOptions() async {
    if (!mounted || _proofingOpen) return;
    _proofingOpen = true;
    try {
      if (_c.reviewPaneTab == WordReviewPaneTab.changes) {
        await showWordReviewDialog(context, controller: _c);
      } else {
        await showWordProofingDialog(context, controller: _c);
      }
    } finally {
      _proofingOpen = false;
    }
  }

  void _onSemanticsChanged() => setState(() {});

  void _onCtrl() {
    if (mounted) {
      _syncCaretBlink(restart: true);
      _inlineReviewTimer?.cancel();
      if (_contextMenu != null &&
          (_contextContentRevision != _c.contentRevision ||
              (_contextProofingIssue != null &&
                  !_c.proofing.isCurrent(_contextProofingIssue!)))) {
        _dismissContextMenu();
      }
      setState(() {});
      widget.onSelectionChanged?.call();
    }
  }

  @override
  /// dispose API.
  void dispose() {
    _contextKeyboard = false;
    _dismissContextMenu();
    if (identical(_c.input.inputAllowed, _inputGuard)) {
      _c.detachInput();
      _c.input.inputAllowed = () => false;
    }
    _caretBlink?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    SemanticsBinding.instance.removeSemanticsEnabledListener(
      _onSemanticsChanged,
    );
    _c.removeListener(_onCtrl);
    if (_c.onSpellCheckRequested == _openProofing) {
      _c.onSpellCheckRequested = null;
    }
    if (_c.onThesaurusRequested == _openThesaurus) {
      _c.onThesaurusRequested = null;
    }
    PaintingBinding.instance.systemFonts.removeListener(_onSystemFonts);
    _c.onRequestFocus = null;
    if (_ownsFocus) {
      _focus.dispose();
    }
    super.dispose();
  }

  void _restoreContextFocus() {
    if (!_contextKeyboard) return;
    _contextKeyboard = false;
    if (mounted && (_inputRoute?.isCurrent ?? true)) _focus.requestFocus();
  }

  void _dismissContextMenu() {
    _inlineReviewTimer?.cancel();
    OfficeContextMenu.dismiss(_contextMenu);
    _contextMenu = null;
    _contextProofingIssue = null;
    _contextContentRevision = null;
    _restoreContextFocus();
  }

  void _showCaretContext() {
    if (!mounted ||
        !(_inputRoute?.isCurrent ?? true) ||
        (_c.input.composing.isValid && !_c.input.composing.isCollapsed)) {
      return;
    }
    if (_c.isEditingComment) {
      if (_c.config.allowsSelection) {
        widget.onCommentContextMenuRequested?.call();
      }
      return;
    }
    final canvas = _canvasKey.currentContext?.findRenderObject();
    if (canvas is! RenderWordCanvas) return;
    final useBodyLineIndex = _c.canUseBodyLineIndex(canvas.laidOut);
    var hit = canvas.contextHitForCaret(useBodyLineIndex: useBodyLineIndex);
    if (hit == null) return;
    // A reviewed range ends just after its source. Preserve explicit identity
    // as well as its offset: findings can overlap and revisions can be adjacent.
    final selected = _c.selectedProofingIssue;
    final selectedRevision = _c.selectedRevision;
    final caret = _c.caret;
    bool matchesSelection(int start, int end) =>
        caret.selectionAnchorParagraph == caret.paragraphIndex &&
        ((caret.selectionAnchor == start && caret.logicalIndex == end) ||
            (caret.selectionAnchor == end && caret.logicalIndex == start));
    WordProofingIssue? preferredIssue;
    WmlRevision? preferredRevision;
    if (selected != null &&
        identical(selected.paragraph, hit.paragraph) &&
        matchesSelection(selected.finding.start, selected.finding.end)) {
      preferredIssue = selected;
    }
    if (selectedRevision != null &&
        selectedRevision.accepted == null &&
        identical(
          WordRevisions.resolveParagraph(_c.document, selectedRevision),
          hit.paragraph,
        ) &&
        matchesSelection(selectedRevision.start, selectedRevision.end)) {
      preferredRevision = selectedRevision;
    }
    final sourceOffset =
        preferredIssue?.finding.start ?? preferredRevision?.start;
    if (sourceOffset != null) {
      hit = canvas.contextHitForCaret(
        proofingOffset: sourceOffset,
        useBodyLineIndex: useBodyLineIndex,
      );
      if (hit == null) return;
    }
    _showWordContext(
      hit,
      keyboardNavigation: true,
      preferredIssue: preferredIssue,
      preferredRevision: preferredRevision,
    );
  }

  void _showInlineReview(OfficeContextHit hit) {
    _inlineReviewTimer?.cancel();
    final controller = _c;
    _inlineReviewTimer = Timer(kDoubleTapTimeout, () {
      if (mounted && identical(controller, _c)) _presentInlineReview(hit);
    });
  }

  void _presentInlineReview(OfficeContextHit hit) {
    final paragraph = hit.paragraph;
    final offset = hit.proofingOffset;
    if (paragraph == null || offset == null) return;
    final issue = _c.proofing.issuesAt(paragraph, offset).firstOrNull;
    if (issue != null) {
      _c.selectProofingIssue(issue, reveal: false);
      if (_c.reviewPaneVisible) {
        _c.setReviewPaneTab(WordReviewPaneTab.proofing);
      } else {
        _showWordContext(hit, reviewOnly: true);
      }
      return;
    }
    final revision = _revisionAt(hit);
    if (revision != null) {
      _c.selectedRevisionIndex = _c.document.revisions.indexOf(revision);
      _c.openReviewPane(tab: WordReviewPaneTab.changes);
    }
  }

  WmlRevision? _revisionAt(OfficeContextHit hit) {
    final paragraph = hit.paragraph;
    final offset = hit.proofingOffset;
    if (paragraph == null || offset == null) return null;
    return _c.document.revisions
        .where(
          (revision) =>
              revision.accepted == null &&
              identical(
                WordRevisions.resolveParagraph(_c.document, revision),
                paragraph,
              ) &&
              offset >= revision.start &&
              offset < revision.end,
        )
        .firstOrNull;
  }

  String _s(String english, String arabic) =>
      OfficeUiLanguage.of(_c.config).label(english, arabic);

  String _revisionCaption(WmlRevision revision) {
    final kind = switch (revision.kind) {
      WmlRevisionKind.insert => _s('Inserted', 'إدراج'),
      WmlRevisionKind.delete => _s('Deleted', 'حذف'),
      WmlRevisionKind.moveFrom => _s('Moved from', 'منقول من هنا'),
      WmlRevisionKind.moveTo => _s('Moved to', 'منقول إلى هنا'),
      WmlRevisionKind.runFormat => _s('Text formatting', 'تنسيق النص'),
      WmlRevisionKind.paragraphFormat => _s(
        'Paragraph formatting',
        'تنسيق الفقرة',
      ),
    };
    return OfficeUiLanguage.of(_c.config).phrase(
      '$kind by ${revision.author}',
      '$kind von ${revision.author}',
      '$kind بواسطة ${revision.author}',
    );
  }

  void _showWordContext(
    OfficeContextHit hit, {
    bool reviewOnly = false,
    bool keyboardNavigation = false,
    WordProofingIssue? preferredIssue,
    WmlRevision? preferredRevision,
  }) {
    _dismissContextMenu();
    if (hit.kind == OfficeContextKind.horizontalRuler) {
      if (!_c.config.allowsMutation) return;
      _contextMenu = OfficeContextMenu.show(
        context: context,
        globalPosition: hit.globalPosition,
        enableFiltering: false,
        actions: [
          OfficeContextAction(
            id: 'rulerTabsAndIndents',
            label: _c.config.strings.rulerTabStops,
          ),
        ],
        onDismiss: () => _contextMenu = null,
        onSelect: (_) {
          _contextMenu = null;
          final open = widget.onRulerSettingsRequested;
          if (open != null) {
            open();
          } else {
            unawaited(
              showWordTabIndentDialog(
                context,
                controller: _c,
                unit: _c.config.lengthUnit,
              ),
            );
          }
        },
      );
      return;
    }
    // Capture before the menu steals focus or detaches an active IME.
    final thesaurusCapture = _c.captureThesaurusTarget();
    final issues = hit.paragraph != null && hit.proofingOffset != null
        ? _c.proofing.issuesAt(hit.paragraph!, hit.proofingOffset!)
        : const <WordProofingIssue>[];
    final issue = preferredIssue != null && issues.contains(preferredIssue)
        ? preferredIssue
        : issues.firstOrNull;
    final revision =
        preferredRevision != null &&
            preferredRevision.accepted == null &&
            _c.document.revisions.contains(preferredRevision) &&
            identical(
              WordRevisions.resolveParagraph(_c.document, preferredRevision),
              hit.paragraph,
            )
        ? preferredRevision
        : _revisionAt(hit);
    var canResolveRevision = revision != null && _c.config.allowsMutation;
    if (canResolveRevision) {
      try {
        WordRevisions.validateRevision(_c.document, revision);
      } on Object {
        canResolveRevision = false;
      }
    }
    final actions = <OfficeContextAction>[
      if (issue != null) ...[
        OfficeContextAction.caption(issue.finding.message),
        for (var i = 0; i < issue.finding.replacements.length && i < 8; i++)
          OfficeContextAction(
            id: 'proofing:replace:$i',
            label: issue.finding.replacements[i].isEmpty
                ? _s('Delete', 'حذف')
                : issue.finding.replacements[i],
            enabled: _c.canApplyProofingIssue(issue),
          ),
        OfficeContextAction(
          id: 'proofing:ignore',
          label: _s('Ignore once', 'تجاهل مرة واحدة'),
        ),
        if (issue.finding.category == OfficeProofingCategory.spelling)
          OfficeContextAction(
            id: 'proofing:ignoreWord',
            label: _s('Ignore this word', 'تجاهل هذه الكلمة'),
          ),
        if (issue.finding.category == OfficeProofingCategory.spelling)
          OfficeContextAction(
            id: 'proofing:add',
            label: _s('Add to personal words', 'إضافة إلى الكلمات الشخصية'),
          ),
      ],
      if (revision != null) ...[
        OfficeContextAction.caption(
          _revisionCaption(revision),
          separatorBefore: issue != null,
        ),
        OfficeContextAction(
          id: 'revision:accept',
          label: _s('Accept change', 'قبول التغيير'),
          enabled: canResolveRevision,
        ),
        OfficeContextAction(
          id: 'revision:reject',
          label: _s('Reject change', 'رفض التغيير'),
          enabled: canResolveRevision,
        ),
        OfficeContextAction(
          id: 'revision:review',
          label: _s('Open changes pane', 'فتح لوحة التغييرات'),
        ),
      ],
      OfficeContextAction(
        id: 'proofing:review',
        label: _s('Open writing pane', 'فتح لوحة الكتابة'),
        shortcut: 'F7',
        separatorBefore: true,
      ),
      OfficeContextAction(
        id: 'thesaurus',
        label: _s('Thesaurus…', 'المكنز…'),
        shortcut: 'Shift+F7',
      ),
      if (!reviewOnly) ...OfficeContextMenu.word(hit: hit, controller: _c),
    ];
    _contextProofingIssue = issue;
    _contextContentRevision = _c.contentRevision;
    _contextKeyboard = keyboardNavigation;
    _contextMenu = OfficeContextMenu.show(
      context: context,
      globalPosition: hit.globalPosition,
      actions: actions,
      enableFiltering: !reviewOnly,
      keyboardNavigation: keyboardNavigation,
      onDismiss: () {
        _contextMenu = null;
        _contextProofingIssue = null;
        _contextContentRevision = null;
        _restoreContextFocus();
      },
      onSelect: (String id) {
        _contextMenu = null;
        if (id == 'thesaurus') {
          unawaited(_presentThesaurus(capture: thesaurusCapture));
          return;
        }
        if (id == 'proofing:review') {
          _c.openReviewPane();
          return;
        }
        if (revision != null && id.startsWith('revision:')) {
          _c.selectedRevisionIndex = _c.document.revisions.indexOf(revision);
          if (id == 'revision:review') {
            _c.openReviewPane(tab: WordReviewPaneTab.changes);
          } else {
            try {
              if (id == 'revision:accept') _c.acceptRevision(revision);
              if (id == 'revision:reject') _c.rejectRevision(revision);
            } on Object {
              _c.openReviewPane(tab: WordReviewPaneTab.changes);
            }
          }
          return;
        }
        if (issue != null && id.startsWith('proofing:')) {
          if (id == 'proofing:ignore') {
            _c.proofing.ignoreOnce(issue);
          } else if (id == 'proofing:ignoreWord') {
            _c.proofing.ignoreWord(issue);
          } else if (id == 'proofing:add') {
            _c.proofing.addWord(issue);
          } else if (id.startsWith('proofing:replace:')) {
            final index = int.tryParse(id.split(':').last);
            if (index != null &&
                index >= 0 &&
                index < issue.finding.replacements.length) {
              _c.applyProofingSuggestion(
                issue,
                issue.finding.replacements[index],
              );
            }
          }
          if (!_c.proofing.enabled) {
            unawaited(_checkProofing(includeManualProviders: false));
          }
          return;
        }
        _runWordContext(hit, id);
      },
    );
  }

  void _runWordContext(OfficeContextHit hit, String id) {
    switch (id) {
      case 'cut':
        _c.cutToClipboard();
      case 'copy':
        _c.copyToClipboard();
      case 'paste':
        _c.pasteFromClipboard();
      case 'selectAll':
        _c.selectAll();
      case 'tableLayout' || 'tableCellLayout':
        if (hit.table case final table?) {
          final cell = id == 'tableCellLayout';
          unawaited(
            showWordTableLayoutDialog(
              context,
              _c,
              table,
              rowIndex: cell ? hit.tableRow : null,
              columnIndex: cell ? hit.tableCol : null,
            ),
          );
        }
      case 'tableStyles':
        if (hit.table case final table?) {
          unawaited(showWordTableStyleGallery(context, _c, table));
        }
      case 'tableFormula':
        if ((hit.table, hit.tableRow, hit.tableCol) case (
          final table?,
          final row?,
          final column?,
        )) {
          unawaited(
            showWordTableFormulaDialog(context, _c, table, row, column),
          );
        }
      case 'recalculateTableFormulas':
        _c.recalculateTableFormulas();
      case 'insertRowAbove':
        _c.insertTableRow(after: false, table: hit.table, row: hit.tableRow);
      case 'convertTableToText':
        if (hit.table case final table?) {
          unawaited(showWordTableToTextDialog(context, _c, table));
        }
      case 'splitTable':
        if ((hit.table, hit.tableRow) case (final table?, final row?)) {
          unawaited(showWordSplitTableDialog(context, _c, table, row));
        }
      case 'sortTableRows':
        if (hit.table case final table?) {
          final row = hit.tableRow;
          final column = hit.tableCol;
          unawaited(
            showWordSortTableDialog(
              context,
              _c,
              table,
              column:
                  row != null &&
                      row >= 0 &&
                      row < table.rows.length &&
                      column != null &&
                      column >= 0 &&
                      column < table.rows[row].cells.length
                  ? WordTable.gridStart(table.rows[row], column)
                  : null,
            ),
          );
        }
      case 'joinPreviousTable' || 'joinNextTable':
        if (hit.table case final table?) {
          _c.joinTable(table, previous: id == 'joinPreviousTable');
        }
      case 'insertRowBelow':
        _c.insertTableRow(after: true, table: hit.table, row: hit.tableRow);
      case 'insertColLeft' || 'insertColRight':
        _c.insertTableColumn(
          after:
              (id == 'insertColRight') !=
              (hit.table?.properties.rightToLeft ?? false),
          table: hit.table,
          row: hit.tableRow,
          col: hit.tableCol,
        );
      case 'deleteRow':
        _c.deleteTableRow(table: hit.table, row: hit.tableRow);
      case 'deleteCol':
        _c.deleteTableColumn(
          table: hit.table,
          row: hit.tableRow,
          col: hit.tableCol,
        );
      case 'deleteTable':
        _c.deleteTable(table: hit.table);
      case 'autoFitContents':
        _c.autoFitTable(WordTableAutoFit.contents, table: hit.table);
      case 'autoFitWindow':
        _c.autoFitTable(WordTableAutoFit.window, table: hit.table);
      case 'autoFitFixed':
        _c.autoFitTable(WordTableAutoFit.fixed, table: hit.table);
      case 'mergeTableCells':
        _c.mergeTableCells();
      case 'unmergeTableCells':
        _c.unmergeTableCells();
      case 'splitTableCell':
        if ((hit.table, hit.tableRow, hit.tableCol) case (
          final table?,
          final row?,
          final column?,
        )) {
          unawaited(showWordSplitCellDialog(context, _c, table, row, column));
        }
      case 'insertComment':
        _c.insertComment();
      case 'replyComment':
        if (hit.commentId != null) {
          _c.insertComment(parentId: hit.commentId);
          if (_c.document.comments.isNotEmpty) {
            _c.beginCommentEdit(_c.document.comments.last.id);
          }
        }
      case 'resolveComment':
        if (hit.commentId != null) {
          _c.setCommentResolved(hit.commentId!, true);
        }
      case 'reopenComment':
        if (hit.commentId != null) {
          _c.setCommentResolved(hit.commentId!, false);
        }
      case 'deleteComment':
        if (hit.commentId != null) {
          _c.deleteComment(hit.commentId!);
        }
      case 'followLink':
        if (hit.link != null) {
          _c.followLink(hit.link!);
        }
      case 'cropPicture':
        _c.togglePictureCropMode();
    }
  }

  void _onFocus() {
    if (_inputGuard()) {
      _c.clearNoteEditingTarget();
      _c.attachInput();
    } else {
      _directionKeys.reset();
      _c.detachInput();
    }
    if (mounted) {
      _syncCaretBlink();
      setState(() {});
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appActive = state == AppLifecycleState.resumed;
    _syncCaretBlink();
  }

  void _syncCaretBlink({bool restart = false}) {
    final canBlink =
        _appActive &&
        _animationsEnabled &&
        _focus.hasPrimaryFocus &&
        (_inputRoute?.isCurrent ?? true) &&
        _c.config.showsCaret &&
        _c.caret.isCollapsed;
    if (canBlink == _caretCanBlink && !restart) return;
    _caretCanBlink = canBlink;
    _caretBlink?.cancel();
    _caretBlink = null;
    _setCaretVisible(true);
    if (!canBlink) return;

    // A stationary caret stays visible after ten seconds. Wake the renderer
    // only for the half-second visibility changes while editing is active.
    _caretBlink = Timer.periodic(const Duration(milliseconds: 500), (timer) {
      if (timer.tick >= 20) {
        timer.cancel();
        _caretBlink = null;
        _setCaretVisible(true);
      } else {
        _setCaretVisible(!_c.caret.visible);
      }
    });
  }

  void _setCaretVisible(bool visible) {
    final caret = _c.caret;
    if (caret.visible == visible) return;
    caret.visible = visible;
    final render = _canvasKey.currentContext?.findRenderObject();
    if (render is RenderWordCanvas && render.hasFocus) render.repaintCaret();
  }

  KeyEventResult _onWordKey(FocusNode node, KeyEvent event) {
    if (!_focus.hasPrimaryFocus || !(_inputRoute?.isCurrent ?? true)) {
      return KeyEventResult.ignored;
    }
    final directionRtl = _directionKeys.handle(event);
    if (directionRtl != null && _c.config.allowsMutation) {
      _c.setParagraphDirection(rtl: directionRtl);
      return KeyEventResult.handled;
    }
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape && _contextMenu != null) {
      _dismissContextMenu();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.contextMenu ||
        (event.logicalKey == LogicalKeyboardKey.f10 &&
            HardwareKeyboard.instance.isShiftPressed &&
            !HardwareKeyboard.instance.isControlPressed &&
            !HardwareKeyboard.instance.isMetaPressed &&
            !HardwareKeyboard.instance.isAltPressed)) {
      if (event is KeyDownEvent) _showCaretContext();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.f7) _dismissContextMenu();
    if (node.hasPrimaryFocus && (_c.onShortcutKeyEvent?.call(event) ?? false)) {
      return KeyEventResult.handled;
    }
    if (officeHandleDocumentShortcut(_c, event)) {
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.f9 &&
        !HardwareKeyboard.instance.isShiftPressed &&
        !HardwareKeyboard.instance.isControlPressed &&
        !HardwareKeyboard.instance.isMetaPressed &&
        !HardwareKeyboard.instance.isAltPressed &&
        _c.config.allowsMutation &&
        _c.tableAtCaret != null) {
      if (event is KeyDownEvent) _c.recalculateTableFormulas();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape && _c.reviewPaneVisible) {
      _c.closeReviewPane();
      return KeyEventResult.handled;
    }
    final bool shift = HardwareKeyboard.instance.isShiftPressed;
    if (_c.isEditingHeaderFooter &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      _c.endHeaderFooterEdit();
      return KeyEventResult.handled;
    }
    if (_c.selectedFrame != null && !_c.editingFrame) {
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        _c.selectFrame(null);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowLeft ||
          event.logicalKey == LogicalKeyboardKey.arrowRight ||
          event.logicalKey == LogicalKeyboardKey.arrowUp ||
          event.logicalKey == LogicalKeyboardKey.arrowDown) {
        final double step = shift ? 12 : 8;
        final double dx = event.logicalKey == LogicalKeyboardKey.arrowLeft
            ? -step
            : (event.logicalKey == LogicalKeyboardKey.arrowRight ? step : 0);
        final double dy = event.logicalKey == LogicalKeyboardKey.arrowUp
            ? -step
            : (event.logicalKey == LogicalKeyboardKey.arrowDown ? step : 0);
        _c.nudgeSelectedFrame(dx: dx, dy: dy, resize: shift);
        return KeyEventResult.handled;
      }
    }
    if (_c.editingFrame && event.logicalKey == LogicalKeyboardKey.escape) {
      _c.selectFrame(_c.selectedFrame);
      return KeyEventResult.handled;
    }
    if (_c.selectedVisual != null) {
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        if (_c.pictureCropMode) {
          _c.togglePictureCropMode();
        } else {
          _c.selectVisual(null);
        }
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.keyC &&
          !HardwareKeyboard.instance.isControlPressed &&
          !HardwareKeyboard.instance.isMetaPressed) {
        _c.togglePictureCropMode();
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowLeft ||
          event.logicalKey == LogicalKeyboardKey.arrowRight ||
          event.logicalKey == LogicalKeyboardKey.arrowUp ||
          event.logicalKey == LogicalKeyboardKey.arrowDown) {
        final double step = shift ? 12 : 8;
        final double dx = event.logicalKey == LogicalKeyboardKey.arrowLeft
            ? -step
            : (event.logicalKey == LogicalKeyboardKey.arrowRight ? step : 0);
        final double dy = event.logicalKey == LogicalKeyboardKey.arrowUp
            ? -step
            : (event.logicalKey == LogicalKeyboardKey.arrowDown ? step : 0);
        _c.nudgeSelectedVisual(
          dx: dx,
          dy: dy,
          resize: shift,
          crop: _c.pictureCropMode,
        );
        return KeyEventResult.handled;
      }
    }
    if (_c.selectedEquation != null) {
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        _c.selectEquation(null);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.tab) {
        _c.moveEquationSlot(HardwareKeyboard.instance.isShiftPressed ? -1 : 1);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
        _c.moveEquationArrow(dx: 1, dy: 0);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
        _c.moveEquationArrow(dx: -1, dy: 0);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
        _c.moveEquationArrow(dx: 0, dy: 1);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
        _c.moveEquationArrow(dx: 0, dy: -1);
        return KeyEventResult.handled;
      }
    }
    if (event.logicalKey == LogicalKeyboardKey.tab) {
      final keyboard = HardwareKeyboard.instance;
      if (keyboard.isAltPressed &&
          !keyboard.isMetaPressed &&
          !keyboard.isControlPressed &&
          !shift &&
          _c.isInTable) {
        if (_c.config.allowsMutation) _c.insertText('\t');
        return KeyEventResult.handled;
      }
      if (_c.moveTableCell(forward: !shift)) {
        return KeyEventResult.handled;
      }
      if (_c.config.allowsMutation && !shift) {
        _c.insertText('\t');
        return KeyEventResult.handled;
      }
    }
    if (_c.config.allowsSelection) {
      final keyboard = HardwareKeyboard.instance;
      final mac = defaultTargetPlatform == TargetPlatform.macOS;
      final byWord = mac
          ? keyboard.isAltPressed &&
                !keyboard.isMetaPressed &&
                !keyboard.isControlPressed
          : keyboard.isControlPressed &&
                !keyboard.isAltPressed &&
                !keyboard.isMetaPressed;
      final command =
          mac &&
          keyboard.isMetaPressed &&
          !keyboard.isAltPressed &&
          !keyboard.isControlPressed;
      final key = event.logicalKey;
      if (key == LogicalKeyboardKey.arrowLeft ||
          key == LogicalKeyboardKey.arrowRight) {
        final right = key == LogicalKeyboardKey.arrowRight;
        if (byWord) {
          _c.moveCaretWord(forward: right, visual: true, extend: shift);
        } else if (command) {
          _c.moveCaretToBoundary(end: right, line: true, extend: shift);
        } else {
          _c.moveCaretVisual(toRight: right, extend: shift);
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowUp ||
          key == LogicalKeyboardKey.arrowDown) {
        final down = key == LogicalKeyboardKey.arrowDown;
        if (command || byWord) {
          _c.moveCaretToBoundary(end: down, document: command, extend: shift);
        } else {
          _c.moveCaretLine(down ? 1 : -1, extend: shift);
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.pageUp ||
          key == LogicalKeyboardKey.pageDown) {
        final down = key == LogicalKeyboardKey.pageDown;
        if (keyboard.isControlPressed || keyboard.isMetaPressed) {
          _c.moveCaretToAdjacentPage(next: down, extend: shift);
        } else {
          _c.moveCaretScreen(down: down, extend: shift);
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.insert &&
          keyboard.isControlPressed &&
          !shift &&
          !keyboard.isAltPressed) {
        _c.copyToClipboard();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.home || key == LogicalKeyboardKey.end) {
        _c.moveCaretToBoundary(
          end: key == LogicalKeyboardKey.end,
          line: !keyboard.isControlPressed,
          document: keyboard.isControlPressed,
          extend: shift,
        );
        return KeyEventResult.handled;
      }
    }
    final bool ctrl =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    if (ctrl &&
        HardwareKeyboard.instance.isAltPressed &&
        (event.logicalKey == LogicalKeyboardKey.keyC ||
            event.logicalKey == LogicalKeyboardKey.keyR)) {
      // These combinations belong to the host's Zotero commands. In
      // particular, Alt+C must not be consumed as ordinary Copy here.
      return KeyEventResult.ignored;
    }
    if (ctrl && event.logicalKey == LogicalKeyboardKey.keyA) {
      _c.selectAll();
      return KeyEventResult.handled;
    }
    if (ctrl && event.logicalKey == LogicalKeyboardKey.keyC) {
      _c.copyToClipboard();
      return KeyEventResult.handled;
    }
    if (!_c.config.allowsMutation) {
      return KeyEventResult.ignored;
    }
    if (ctrl && event.logicalKey == LogicalKeyboardKey.keyZ) {
      if (HardwareKeyboard.instance.isShiftPressed) {
        _c.redo();
      } else {
        _c.undo();
      }
      return KeyEventResult.handled;
    }
    if (ctrl && event.logicalKey == LogicalKeyboardKey.keyY) {
      _c.redo();
      return KeyEventResult.handled;
    }
    // Shift+Delete and Shift+Insert are the older cut and paste keys.
    final shiftOnly = shift && !ctrl && !HardwareKeyboard.instance.isAltPressed;
    if (ctrl && event.logicalKey == LogicalKeyboardKey.keyX ||
        shiftOnly &&
            defaultTargetPlatform != TargetPlatform.macOS &&
            !_c.caret.isCollapsed &&
            event.logicalKey == LogicalKeyboardKey.delete) {
      _c.cutToClipboard();
      return KeyEventResult.handled;
    }
    final pasteKey = shiftOnly && event.logicalKey == LogicalKeyboardKey.insert;
    if (pasteKey || ctrl && event.logicalKey == LogicalKeyboardKey.keyV) {
      final keepTextOnly = shift && !pasteKey;
      final override = widget.onPasteOverride;
      if (override != null) {
        unawaited(override(keepTextOnly: keepTextOnly));
      } else {
        _c.pasteFromClipboard(
          mode: keepTextOnly
              ? OfficePasteMode.keepTextOnly
              : OfficePasteMode.keepSource,
        );
      }
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.backspace ||
        event.logicalKey == LogicalKeyboardKey.delete) {
      final keyboard = HardwareKeyboard.instance;
      _c.deleteSelectionOr(
        backward: event.logicalKey == LogicalKeyboardKey.backspace,
        byWord: defaultTargetPlatform == TargetPlatform.macOS
            ? keyboard.isAltPressed && !keyboard.isMetaPressed
            : keyboard.isControlPressed && !keyboard.isAltPressed,
      );
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      // Modified Enter belongs to host actions such as page/column breaks.
      if (ctrl || HardwareKeyboard.instance.isAltPressed) {
        return KeyEventResult.ignored;
      }
      if (shift) {
        _c.insertLineBreak();
      } else {
        _c.insertParagraphBreak();
      }
      return KeyEventResult.handled;
    }
    // Fallback when IME is detached (e.g. after ribbon / language click).
    if (!_c.input.isAttached) {
      final String? ch = event.character;
      if (ch != null &&
          ch.isNotEmpty &&
          !HardwareKeyboard.instance.isControlPressed &&
          !HardwareKeyboard.instance.isMetaPressed &&
          !HardwareKeyboard.instance.isAltPressed) {
        final int unit = ch.codeUnitAt(0);
        if (unit >= 32 || unit == 9) {
          _c.insertText(ch);
          _c.attachInput();
          return KeyEventResult.handled;
        }
      }
    }
    return KeyEventResult.ignored;
  }

  Map<ShortcutActivator, Intent> get _shortcuts {
    return <ShortcutActivator, Intent>{
      const SingleActivator(LogicalKeyboardKey.keyZ, control: true):
          const OfficeUndoIntent(),
      const SingleActivator(LogicalKeyboardKey.keyZ, meta: true):
          const OfficeUndoIntent(),
      const SingleActivator(LogicalKeyboardKey.keyY, control: true):
          const OfficeRedoIntent(),
      const SingleActivator(LogicalKeyboardKey.keyY, meta: true):
          const OfficeRedoIntent(),
      const SingleActivator(
        LogicalKeyboardKey.keyZ,
        control: true,
        shift: true,
      ): const OfficeRedoIntent(),
      const SingleActivator(LogicalKeyboardKey.keyA, control: true):
          const OfficeSelectAllIntent(),
      const SingleActivator(LogicalKeyboardKey.keyA, meta: true):
          const OfficeSelectAllIntent(),
      const SingleActivator(LogicalKeyboardKey.keyC, control: true):
          const OfficeCopyIntent(),
      const SingleActivator(LogicalKeyboardKey.keyC, meta: true):
          const OfficeCopyIntent(),
      const SingleActivator(LogicalKeyboardKey.keyX, control: true):
          const OfficeCutIntent(),
      const SingleActivator(LogicalKeyboardKey.keyX, meta: true):
          const OfficeCutIntent(),
      const SingleActivator(LogicalKeyboardKey.keyV, control: true):
          const OfficePasteIntent(),
      const SingleActivator(LogicalKeyboardKey.keyV, meta: true):
          const OfficePasteIntent(),
      const SingleActivator(
        LogicalKeyboardKey.keyV,
        control: true,
        shift: true,
      ): const OfficePasteIntent(
        OfficePasteMode.keepTextOnly,
      ),
      const SingleActivator(LogicalKeyboardKey.keyV, meta: true, shift: true):
          const OfficePasteIntent(OfficePasteMode.keepTextOnly),
      const SingleActivator(LogicalKeyboardKey.keyV, control: true, alt: true):
          const OfficePasteIntent(OfficePasteMode.mergeFormatting),
      const SingleActivator(LogicalKeyboardKey.arrowLeft):
          const _MoveCaretIntent(-1),
      const SingleActivator(LogicalKeyboardKey.arrowRight):
          const _MoveCaretIntent(1),
      const SingleActivator(LogicalKeyboardKey.arrowLeft, shift: true):
          const _MoveCaretIntent(-1, extend: true),
      const SingleActivator(LogicalKeyboardKey.arrowRight, shift: true):
          const _MoveCaretIntent(1, extend: true),
      const SingleActivator(LogicalKeyboardKey.arrowUp):
          const _MoveParagraphIntent(-1),
      const SingleActivator(LogicalKeyboardKey.arrowDown):
          const _MoveParagraphIntent(1),
      const SingleActivator(LogicalKeyboardKey.arrowUp, shift: true):
          const _MoveParagraphIntent(-1, extend: true),
      const SingleActivator(LogicalKeyboardKey.arrowDown, shift: true):
          const _MoveParagraphIntent(1, extend: true),
      const SingleActivator(LogicalKeyboardKey.backspace): const _DeleteIntent(
        backward: true,
      ),
      const SingleActivator(LogicalKeyboardKey.delete): const _DeleteIntent(
        backward: false,
      ),
      const SingleActivator(LogicalKeyboardKey.enter): const _BreakIntent(),
      const SingleActivator(LogicalKeyboardKey.keyF, control: true):
          const OfficeFindIntent(),
      const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
          const OfficeFindIntent(),
      const SingleActivator(LogicalKeyboardKey.keyH, control: true):
          const OfficeReplaceIntent(),
      const SingleActivator(LogicalKeyboardKey.keyH, meta: true):
          const OfficeReplaceIntent(),
      const SingleActivator(LogicalKeyboardKey.keyP, control: true):
          const OfficePrintIntent(),
      const SingleActivator(LogicalKeyboardKey.keyP, meta: true):
          const OfficePrintIntent(),
      const SingleActivator(LogicalKeyboardKey.f7):
          const OfficeSpellCheckIntent(),
      const SingleActivator(LogicalKeyboardKey.f7, alt: true):
          const _WritingFindingIntent(1),
      const SingleActivator(LogicalKeyboardKey.f7, alt: true, shift: true):
          const _WritingFindingIntent(-1),
      const SingleActivator(LogicalKeyboardKey.f10, shift: true):
          const _WordContextIntent(),
      const SingleActivator(LogicalKeyboardKey.contextMenu):
          const _WordContextIntent(),
      const SingleActivator(LogicalKeyboardKey.f7, shift: true):
          const OfficeThesaurusIntent(),
      const SingleActivator(LogicalKeyboardKey.f3):
          const OfficeFindNextIntent(),
      const SingleActivator(LogicalKeyboardKey.f3, shift: true):
          const OfficeFindNextIntent(forward: false),
    };
  }

  @override
  /// build API.
  Widget build(BuildContext context) {
    final OfficeSurfaceConfig config = widget.config ?? _c.config;
    return Directionality(
      textDirection: config.textDirection,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (widget.toolbarBuilder != null)
            widget.toolbarBuilder!(context, _c),
          if (widget.findBarBuilder != null &&
              (config.showFindChrome || _c.findSession.active))
            widget.findBarBuilder!(context, _c),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final semantics = SemanticsBinding.instance.semanticsEnabled;
                final semanticsLabel = semantics ? _c.semanticsLabel : '';
                final semanticsValue = semantics ? _c.semanticsValue : '';
                final canvas = Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    if (widget.navigationBuilder != null &&
                        config.effectiveShowNavigationPane(
                          MediaQuery.sizeOf(context),
                        ))
                      SizedBox(
                        width: 220,
                        child: widget.navigationBuilder!(context, _c),
                      ),
                    Expanded(
                      child: Focus(
                        focusNode: _focus,
                        onFocusChange: (_) => _onFocus(),
                        onKeyEvent: _onWordKey,
                        child: Shortcuts(
                          shortcuts: _shortcuts,
                          child: Actions(
                            actions: <Type, Action<Intent>>{
                              ..._documentActions(_c),
                              _WritingFindingIntent:
                                  CallbackAction<_WritingFindingIntent>(
                                    onInvoke: (intent) {
                                      _stepWritingFinding(_c, intent.delta);
                                      return null;
                                    },
                                  ),
                              _WordContextIntent:
                                  CallbackAction<_WordContextIntent>(
                                    onInvoke: (_) {
                                      _showCaretContext();
                                      return null;
                                    },
                                  ),
                              OfficeUndoIntent:
                                  CallbackAction<OfficeUndoIntent>(
                                    onInvoke: (_) {
                                      _c.undo();
                                      return null;
                                    },
                                  ),
                              OfficeRedoIntent:
                                  CallbackAction<OfficeRedoIntent>(
                                    onInvoke: (_) {
                                      _c.redo();
                                      return null;
                                    },
                                  ),
                              OfficeSelectAllIntent:
                                  CallbackAction<OfficeSelectAllIntent>(
                                    onInvoke: (_) {
                                      _c.selectAll();
                                      return null;
                                    },
                                  ),
                              OfficeCopyIntent:
                                  CallbackAction<OfficeCopyIntent>(
                                    onInvoke: (_) {
                                      _c.copyToClipboard();
                                      return null;
                                    },
                                  ),
                              OfficeCutIntent: CallbackAction<OfficeCutIntent>(
                                onInvoke: (_) {
                                  _c.cutToClipboard();
                                  return null;
                                },
                              ),
                              OfficePasteIntent:
                                  CallbackAction<OfficePasteIntent>(
                                    onInvoke: (OfficePasteIntent i) {
                                      _c.pasteFromClipboard(mode: i.mode);
                                      return null;
                                    },
                                  ),
                              ..._documentActions(_c),
                              _MoveCaretIntent:
                                  CallbackAction<_MoveCaretIntent>(
                                    onInvoke: (_MoveCaretIntent i) {
                                      _c.moveCaretVisual(
                                        toRight: i.delta > 0,
                                        extend: i.extend,
                                      );
                                      return null;
                                    },
                                  ),
                              _MoveParagraphIntent:
                                  CallbackAction<_MoveParagraphIntent>(
                                    onInvoke: (_MoveParagraphIntent i) {
                                      _c.moveCaretLine(
                                        i.delta,
                                        extend: i.extend,
                                      );
                                      return null;
                                    },
                                  ),
                              _DeleteIntent: CallbackAction<_DeleteIntent>(
                                onInvoke: (_DeleteIntent i) {
                                  _c.deleteSelectionOr(backward: i.backward);
                                  return null;
                                },
                              ),
                              _BreakIntent: CallbackAction<_BreakIntent>(
                                onInvoke: (_) {
                                  _c.insertParagraphBreak();
                                  return null;
                                },
                              ),
                            },
                            child: Semantics(
                              container: true,
                              label: semanticsLabel,
                              value: semanticsValue,
                              readOnly: !config.allowsMutation,
                              textField: config.allowsMutation,
                              child: _wrapped(
                                () => WordCanvas(
                                  key: _canvasKey,
                                  document: _c.laidOutDocument,
                                  wrapsToWindow: _c.wrapsToWindow,
                                  proofingLookup:
                                      _c.proofing.paintFindingsLookup,
                                  laidOut: _c.documentLaidOut,
                                  bodyLayoutIsCurrent: _c.canUseBodyLineIndex(
                                    _c.documentLaidOut,
                                  ),
                                  caret: _c.caret,
                                  findHits: _c.findSession.hits,
                                  activeFindIndex: _c.findSession.index,
                                  zoteroFieldRanges:
                                      _c.zoteroFieldContext?.sourceRanges ??
                                      const <WordZoteroFieldSelectionRange>[],
                                  viewport: _c.viewport,
                                  trimTrailingPageWhitespace:
                                      widget.trimTrailingPageWhitespace,
                                  config: config,
                                  hasFocus:
                                      !_c.isEditingComment &&
                                      (_focus.hasFocus || _c.input.isAttached),
                                  semanticsLabel: semanticsLabel,
                                  semanticsValue: semanticsValue,
                                  selectedVisual: _c.selectedVisual,
                                  selectedFrame: _c.selectedFrame,
                                  editingFrame: _c.editingFrame,
                                  selectedEquation: _c.selectedEquation,
                                  equationSlot: _c.equationSlot,
                                  equationCaret: _c.equationCaret,
                                  pictureCropMode: _c.pictureCropMode,
                                  onBeginVisualTransform:
                                      _c.beginVisualTransform,
                                  onPreviewVisualMove: _c.previewVisualMove,
                                  onPreviewVisualResize: _c.previewVisualResize,
                                  onPreviewVisualCrop: _c.previewVisualCrop,
                                  onPreviewVisualRotate: _c.previewVisualRotate,
                                  onCommitVisualTransform:
                                      _c.commitVisualTransform,
                                  isVisualInSelection: _c.isVisualInSelection,
                                  onExtendThroughVisual:
                                      _c.extendSelectionThroughVisual,
                                  onSelectVisual: _c.selectVisualFromOffice,
                                  onSelectFrame: (WmlFrame? frame) =>
                                      _c.selectFrame(frame),
                                  onEditFrame: (WmlFrame frame) =>
                                      _c.selectFrame(frame, editing: true),
                                  onBeginFrameTransform: _c.beginFrameTransform,
                                  onPreviewFrameMove: _c.previewFrameMove,
                                  onPreviewFrameResize: _c.previewFrameResize,
                                  onCommitFrameTransform:
                                      _c.commitFrameTransform,
                                  onSelectEquation:
                                      (
                                        WmlEquation? equation,
                                        int? slot,
                                        int? caret,
                                      ) {
                                        _c.selectEquation(
                                          equation,
                                          slot: slot,
                                          caret: caret,
                                        );
                                      },
                                  onActivateVisual: (OfficeVisual visual) {
                                    _c.selectVisualFromOffice(visual);
                                    _c.cycleSelectedVisualKind();
                                  },
                                  onJumpParagraph: _c.jumpToParagraph,
                                  onFollowLink: _c.followLink,
                                  selectedCommentId: _c.selectedCommentId,
                                  onSelectComment: _c.selectComment,
                                  onContextMenu: _showWordContext,
                                  onReviewTap: _showInlineReview,
                                  onInsertTableRowAt: _c.insertTableRowAt,
                                  onInsertTableColumnAt: _c.insertTableColumnAt,
                                  onBeginTableResize: _c.beginTableResize,
                                  onPreviewTableColumnWidth:
                                      _c.previewTableColumnWidth,
                                  onPreviewTableRowHeight:
                                      _c.previewTableRowHeight,
                                  onCommitTableResize: _c.commitTableResize,
                                  selectedTable: _c.selectedTable,
                                  onSelectTable: _c.selectTable,
                                  selectedTableBand: _c.selectedTableBand,
                                  onSelectTableBand: _c.selectTableBand,
                                  storyParagraphs: _c.isEditingHeaderFooter
                                      ? _c.headerFooterParagraphs
                                      : null,
                                  editingHeader: _c.isEditingHeader,
                                  editingFooter: _c.isEditingFooter,
                                  onBeginHeaderFooterEdit:
                                      _c.beginHeaderFooterEdit,
                                  onEndHeaderFooterEdit: _c.endHeaderFooterEdit,
                                  onBeginRulerEdit: _c.beginRulerEdit,
                                  onPreviewRulerEdit: _c.previewRulerEdit,
                                  onCommitRulerEdit: _c.commitRulerEdit,
                                  onViewportChanged:
                                      widget.onViewportChanged ??
                                      _c.refreshView,
                                  onChanged: () {
                                    _c.clearNoteEditingTarget();
                                    _focus.requestFocus();
                                    if (config.allowsMutation) {
                                      _c.attachInput();
                                    }
                                    _c.refreshView();
                                  },
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (config.showNotesPane)
                      SizedBox(
                        width: 240,
                        child: widget.notesPaneBuilder != null
                            ? widget.notesPaneBuilder!(context, _c)
                            : WordNotesPane(controller: _c),
                      ),
                  ],
                );
                final pane = !_c.reviewPaneVisible
                    ? null
                    : WordReviewPane(
                        controller: _c,
                        initialTab: _c.reviewPaneTab,
                        onTabChanged: _c.setReviewPaneTab,
                        onClose: _c.closeReviewPane,
                        onMoreOptions: _openReviewOptions,
                      );
                final wide = constraints.maxWidth >= 760;
                // Keep both editing surfaces at a stable element location.
                // Opening or resizing Review must not dispose Notes and its IME.
                return Flex(
                  direction: wide ? Axis.horizontal : Axis.vertical,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: canvas),
                    if (pane != null)
                      SizedBox(
                        width: wide ? 344 : null,
                        height: wide
                            ? null
                            : math.min(320, constraints.maxHeight * 0.52),
                        child: pane,
                      ),
                  ],
                );
              },
            ),
          ),
          if (widget.showReviewStatus) _reviewStatusBar(),
          if (widget.statusBarBuilder != null)
            widget.statusBarBuilder!(context, _c),
        ],
      ),
    );
  }
}

/// Embeddable spreadsheet surface.
class QudsSheetEditor extends StatefulWidget {
  /// QudsSheetEditor API.
  const QudsSheetEditor({
    super.key,
    required this.controller,
    this.config,
    this.focusNode,
    this.toolbarBuilder,
    this.statusBarBuilder,
    this.findBarBuilder,
    this.navigationBuilder,
    this.frozenRows = 0,
    this.frozenCols = 0,
  });

  /// controller API.
  final SheetEditorController controller;

  /// config API.
  final OfficeSurfaceConfig? config;

  /// focusNode API.
  final FocusNode? focusNode;

  /// Function API.
  final Widget Function(BuildContext context, SheetEditorController controller)?
  /// toolbarBuilder API.
  toolbarBuilder;

  /// Function API.
  final Widget Function(BuildContext context, SheetEditorController controller)?
  /// statusBarBuilder API.
  statusBarBuilder;

  /// Function API.
  final Widget Function(BuildContext context, SheetEditorController controller)?
  /// findBarBuilder API.
  findBarBuilder;

  /// Function API.
  final Widget Function(BuildContext context, SheetEditorController controller)?
  /// navigationBuilder API.
  navigationBuilder;

  /// frozenRows API.
  final int frozenRows;

  /// frozenCols API.
  final int frozenCols;

  @override
  /// createState API.
  State<QudsSheetEditor> createState() => _QudsSheetEditorState();
}

class _QudsSheetEditorState extends State<QudsSheetEditor> {
  late final FocusNode _focus;
  late final bool _ownsFocus;
  ModalRoute<dynamic>? _inputRoute;
  final _directionKeys = OfficeDirectionKeyChord();
  late final bool Function() _inputGuard = _allowsSheetInput;

  bool _allowsSheetInput() =>
      mounted &&
      _focus.hasPrimaryFocus &&
      (_inputRoute?.isCurrent ?? true) &&
      _c.config.allowsMutation;
  Timer? _navRepeat;
  OverlayEntry? _contextMenu;

  /// controller API.
  SheetEditorController get _c => widget.controller;

  @override
  /// initState API.
  void initState() {
    super.initState();
    _ownsFocus = widget.focusNode == null;
    _focus = widget.focusNode ?? FocusNode(debugLabel: 'QudsSheetEditor');
    _c.cellEditor.bridge.inputAllowed = _inputGuard;
    _c.cellEditor.bridge.detach();
    _c.addListener(_rebuild);
    _c.measureColumn = _measureColumn;
    _focus.addListener(_onSheetFocus);
    if (widget.config != null) {
      _c.syncConfig(widget.config!);
    }
    if (_c.config.autofocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && (_inputRoute?.isCurrent ?? true)) _focus.requestFocus();
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _c.cellEditor.bridge.viewId = View.of(context).viewId;
    _inputRoute = ModalRoute.of(context);
  }

  @override
  /// didUpdateWidget API.
  void didUpdateWidget(QudsSheetEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, _c)) {
      oldWidget.controller.cellEditor.bridge.inputAllowed = () => false;
      oldWidget.controller.cellEditor.bridge.detach();
      _c.cellEditor.bridge.viewId = View.of(context).viewId;
      _c.cellEditor.bridge.inputAllowed = _inputGuard;
      _c.cellEditor.bridge.detach();
      oldWidget.controller.removeListener(_rebuild);
      if (oldWidget.controller.measureColumn == _measureColumn) {
        oldWidget.controller.measureColumn = null;
      }
      _c.addListener(_rebuild);
      _c.measureColumn = _measureColumn;
      _stopNavRepeat();
      _dismissContextMenu();
    }
    if (widget.config != null && !identical(widget.config, _c.config)) {
      _c.syncConfig(widget.config!);
    }
  }

  void _rebuild() {
    if (mounted) {
      setState(() {});
    }
  }

  void _onSheetFocus() {
    if (!_inputGuard()) {
      _directionKeys.reset();
      _stopNavRepeat();
      _c.cellEditor.bridge.detach();
    } else if (_c.cellEditor.editing) {
      _c.cellEditor.bridge.attach();
    }
  }

  Widget _withFormulaBar(OfficeSurfaceConfig config, Widget grid) {
    if (!config.showFormulaBar) return grid;
    return Stack(
      fit: StackFit.expand,
      children: [
        grid,
        Positioned(
          left: 0,
          top: 0,
          right: 0,
          height: 28,
          child: _SheetFormulaBar(
            controller: _c,
            config: config,
            focusGrid: _focus.requestFocus,
          ),
        ),
      ],
    );
  }

  @override
  /// dispose API.
  void dispose() {
    _dismissContextMenu();
    if (identical(_c.cellEditor.bridge.inputAllowed, _inputGuard)) {
      _c.cellEditor.bridge.detach();
      _c.cellEditor.bridge.inputAllowed = () => false;
    }
    _stopNavRepeat();
    _focus.removeListener(_onSheetFocus);
    _c.removeListener(_rebuild);
    if (_c.measureColumn == _measureColumn) _c.measureColumn = null;
    if (_ownsFocus) {
      _focus.dispose();
    }
    super.dispose();
  }

  void _dismissContextMenu() {
    OfficeContextMenu.dismiss(_contextMenu);
    _contextMenu = null;
  }

  void _showSheetContext(OfficeContextHit hit) {
    _dismissContextMenu();
    // A menu is about what it was opened on, unless that is selected already.
    if (hit.cell case final cell? when _c.config.allowsSelection) {
      final selection = _c.selection;
      if (hit.kind == OfficeContextKind.sheetColHeader) {
        if (!selection.isFullColumnSelection || !selection.contains(cell)) {
          selection.selectColumn(cell.col);
          _c.refresh();
        }
      } else if (hit.kind == OfficeContextKind.sheetRowHeader) {
        if (!selection.isFullRowSelection || !selection.contains(cell)) {
          selection.selectRow(cell.row);
          _c.refresh();
        }
      } else if (!_c.cellEditor.editing && !selection.contains(cell)) {
        _c.moveSelectionTo(cell);
      }
    }
    _contextMenu = OfficeContextMenu.show(
      context: context,
      globalPosition: hit.globalPosition,
      actions: OfficeContextMenu.sheet(hit: hit, controller: _c),
      onSelect: (String id) {
        _contextMenu = null;
        _runSheetContext(id);
      },
    );
  }

  final _gridKey = GlobalKey();

  /// Shows the values of the filter or list that [cell] has an arrow for.
  Future<void> _showList(SmlCellRef cell, Rect rect) async {
    _dismissContextMenu();
    try {
      _c.commitPendingEdits();
    } on StateError {
      if (_c.lastValidationError == null) rethrow;
      return;
    }
    final sheet = _c.sheet;
    final filter = sheet.filterAt(cell);
    if (filter == null) {
      _c.moveSelectionTo(cell);
      _contextMenu = OfficeContextMenu.show(
        context: context,
        globalPosition: rect.bottomLeft,
        keyboardNavigation: true,
        actions: [
          for (final item in _c.validationItems(cell))
            OfficeContextAction(id: item, label: item),
        ],
        onSelect: (value) {
          _contextMenu = null;
          _c.applyValidationChoice(value);
          _focus.requestFocus();
        },
        onDismiss: () {
          _contextMenu = null;
          _focus.requestFocus();
        },
      );
      return;
    }
    final column = cell.col - filter.range.minCol;
    // The first cell with a value tells how it is written.
    final labels = <String, String>{};
    var blank = false;
    for (var r = filter.range.minRow + 1; r <= filter.range.maxRow; r++) {
      final at = sheet.cellOrNull(SmlCellRef(cell.col, r));
      final value = SmlAutoFilter.valueOf(at);
      if (value.isEmpty) {
        blank = true;
      } else {
        labels[value] ??= _c.cellDisplayText(at!);
      }
    }
    final choice = await showSheetFilterMenu(
      context,
      anchor: rect,
      title: sheet.cellOrNull(cell)?.asString ?? '',
      values: [
        for (final value in filter.uniqueValues(sheet, column))
          (value: value, label: labels[value] ?? value),
        if (blank) (value: '', label: ''),
      ],
      hidden: filter.hiddenIn(sheet, column),
      language: OfficeUiLanguage.of(widget.config ?? _c.config),
    );
    if (!mounted) return;
    _focus.requestFocus();
    if (choice == null || !identical(_c.sheet, sheet)) return;
    if (choice.hidden case final hidden?) {
      _c.hideFilterValues(column, hidden, filter: filter);
    } else if (choice.ascending case final ascending?) {
      // A filter from a file hides rows by their place, which sorting changes.
      if (filter.retainsNativeSettings &&
          sheet.hiddenRows.any(
            (row) => row > filter.range.minRow && row <= filter.range.maxRow,
          )) {
        _c.hideFilterValues(
          column,
          filter.hiddenIn(sheet, column),
          filter: filter,
        );
      }
      _c.sortSelection(
        column: cell.col,
        ascending: ascending,
        range: filter.range,
      );
    }
  }

  /// The column where Tab was first pressed, and the cell that it led to.
  ({int column, SmlCellRef end})? _tabStart;

  RenderSheetGrid? get _grid {
    final grid = _gridKey.currentContext?.findRenderObject();
    return grid is RenderSheetGrid ? grid : null;
  }

  double? _measureColumn(int col) => _grid?.contentWidth(col);

  /// Makes a column, or all selected ones, as wide as its longest text.
  void _fitColumns(int col) {
    final grid = _grid;
    if (grid == null) return;
    _c.resizeColumns({
      for (final col in _c.columnsForResize(col)) col: grid.contentWidth(col),
    });
  }

  /// Makes a row, or all selected ones, as high as its text.
  void _fitRows(int row) {
    final grid = _grid;
    if (grid == null) return;
    _c.resizeRows({
      for (final row in _c.rowsForResize(row)) row: grid.contentHeight(row),
    });
  }

  void _runSheetContext(String id) {
    switch (id) {
      case 'cut':
        _c.cutToClipboard();
      case 'copy':
        _c.copyToClipboard();
      case 'paste':
        _c.pasteFromClipboard();
      case 'insertSheetRow':
        _c.insertSheetRows(after: false);
      case 'insertSheetCol':
        _c.insertSheetCols(after: false);
      case 'deleteSheetRow':
        _c.deleteSheetRows();
      case 'deleteSheetCol':
        _c.deleteSheetCols();
      case 'fitColumns':
        _fitColumns(_c.selection.focus.col);
      case 'hideColumns':
        _c.setColumnsHidden(true);
      case 'showColumns':
        _c.setColumnsHidden(false);
      case 'hideRows':
        _c.setRowsHidden(true);
      case 'showRows':
        _c.setRowsHidden(false);
      case 'clearCells':
        _c.clearSelectedCells();
      case 'mergeAndCenter':
        _c.toggleMergeAndCenter();
      case 'unmergeCells':
        _c.unmergeCells();
    }
  }

  void _stopNavRepeat() {
    _navRepeat?.cancel();
    _navRepeat = null;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final directionRtl = _directionKeys.handle(event);
    if (directionRtl != null && _c.config.allowsMutation) {
      _c.setSheetRightToLeft(directionRtl);
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent) {
      if (_isSheetNavKey(event.logicalKey)) {
        _stopNavRepeat();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    final bool repeat = event is KeyRepeatEvent;
    if (event is! KeyDownEvent && !repeat) {
      return KeyEventResult.ignored;
    }
    if (node.hasPrimaryFocus && (_c.onShortcutKeyEvent?.call(event) ?? false)) {
      return KeyEventResult.handled;
    }
    if (repeat) {
      if (_isSheetNavKey(event.logicalKey)) {
        _stopNavRepeat();
      }
      if (_handleSheetNav(event, startRepeat: false)) {
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (officeHandleDocumentShortcut(_c, event)) {
      return KeyEventResult.handled;
    }
    final bool ctrl =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    if (ctrl && event.logicalKey == LogicalKeyboardKey.keyA) {
      _c.selectAll();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowDown &&
        HardwareKeyboard.instance.isAltPressed &&
        _c.config.allowsMutation) {
      final grid = _gridKey.currentContext?.findRenderObject();
      final cell = _c.activeCell;
      if (grid is RenderSheetGrid && grid.hasList(cell)) {
        grid.openList(cell);
        return KeyEventResult.handled;
      }
    }
    if (_c.cellEditor.editing && _c.functionSuggestions.isNotEmpty) {
      if (event.logicalKey == LogicalKeyboardKey.arrowDown ||
          event.logicalKey == LogicalKeyboardKey.arrowUp) {
        _c.moveFunctionSuggestion(
          event.logicalKey == LogicalKeyboardKey.arrowDown ? 1 : -1,
        );
        return KeyEventResult.handled;
      }
      if (!ctrl &&
          !HardwareKeyboard.instance.isAltPressed &&
          event.logicalKey == LogicalKeyboardKey.tab) {
        _c.applyFunctionSuggestion();
        return KeyEventResult.handled;
      }
    }
    if (_handleSheetNav(event)) {
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      final keyboard = HardwareKeyboard.instance;
      if (keyboard.isAltPressed) {
        if (!_c.config.allowsMutation) return KeyEventResult.ignored;
        if (!_c.cellEditor.editing) _c.beginCellEdit();
        final editor = _c.cellEditor;
        editor.replaceRange(editor.selectionStart, editor.selectionEnd, '\n');
        return KeyEventResult.handled;
      }
      if (ctrl && _c.cellEditor.editing) {
        _c.commitEditToSelection();
        return KeyEventResult.handled;
      }
      if (ctrl || !_c.config.allowsSelection) return KeyEventResult.ignored;
      if (_c.cellEditor.editing && _c.functionSuggestions.isNotEmpty) {
        _c.applyFunctionSuggestion();
      } else {
        if (_stepInSelection(across: false, back: keyboard.isShiftPressed)) {
          return KeyEventResult.handled;
        }
        final start = _tabStart;
        final row = _c.activeCell.row;
        final tabbed = start != null && start.end.a1 == _c.activeCell.a1;
        _tabStart = null;
        _moveSheet(
          0,
          keyboard.isShiftPressed ? -1 : 1,
          extend: false,
          leaveEdit: true,
          startRepeat: false,
        );
        // Someone who fills in a table with Tab goes on in its next row.
        if (tabbed &&
            !keyboard.isShiftPressed &&
            !_c.cellEditor.editing &&
            _c.activeCell.row != row) {
          _c.moveSelectionTo(SmlCellRef(start.column, _c.activeCell.row));
        }
      }
      return KeyEventResult.handled;
    }
    if (!_c.config.allowsMutation) {
      return KeyEventResult.ignored;
    }
    if (ctrl && event.logicalKey == LogicalKeyboardKey.keyZ) {
      if (_c.cellEditor.editing) {
        _c.commitCellEdit();
      }
      if (HardwareKeyboard.instance.isShiftPressed) {
        _c.redo();
      } else {
        _c.undo();
      }
      return KeyEventResult.handled;
    }
    if (ctrl && event.logicalKey == LogicalKeyboardKey.keyY) {
      if (_c.cellEditor.editing) {
        _c.commitCellEdit();
      }
      _c.redo();
      return KeyEventResult.handled;
    }
    if (ctrl && event.logicalKey == LogicalKeyboardKey.keyC) {
      _c.copyToClipboard();
      return KeyEventResult.handled;
    }
    if (ctrl && event.logicalKey == LogicalKeyboardKey.keyX) {
      _c.cutToClipboard();
      return KeyEventResult.handled;
    }
    if (ctrl &&
        !_c.cellEditor.editing &&
        (event.logicalKey == LogicalKeyboardKey.keyD ||
            event.logicalKey == LogicalKeyboardKey.keyR)) {
      _c.fillSelection(right: event.logicalKey == LogicalKeyboardKey.keyR);
      return KeyEventResult.handled;
    }
    if (ctrl && event.logicalKey == LogicalKeyboardKey.keyV) {
      _c.pasteFromClipboard(
        mode: HardwareKeyboard.instance.isShiftPressed
            ? OfficePasteMode.keepTextOnly
            : OfficePasteMode.keepSource,
      );
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.f4 &&
        _c.cellEditor.editing &&
        !ctrl) {
      _c.cycleEditReference();
      return KeyEventResult.handled;
    }
    // AltGr counts as Ctrl and Alt on Windows, and types characters.
    final alt = HardwareKeyboard.instance.isAltPressed;
    if (alt && !ctrl && event.logicalKey == LogicalKeyboardKey.equal) {
      _c.insertTotals();
      return KeyEventResult.handled;
    }
    if (HardwareKeyboard.instance.isControlPressed && !alt) {
      final key = event.logicalKey;
      if (key == LogicalKeyboardKey.semicolon ||
          key == LogicalKeyboardKey.period) {
        _c.insertNow();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.colon) {
        _c.insertNow(time: true);
        return KeyEventResult.handled;
      }
    }
    if (event.logicalKey == LogicalKeyboardKey.f2) {
      if (_c.cellEditor.editing) {
        return KeyEventResult.ignored;
      }
      _c.beginCellEdit();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (_c.cellEditor.editing && _c.functionSuggestions.isNotEmpty) {
        _c.dismissFunctionSuggestions();
        return KeyEventResult.handled;
      }
      _c.cancelCellEdit();
      return KeyEventResult.handled;
    }
    if (_c.cellEditor.editing) {
      if (event.logicalKey == LogicalKeyboardKey.backspace) {
        _c.deleteEditBackward();
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.delete) {
        _c.deleteEditForward();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.backspace ||
        event.logicalKey == LogicalKeyboardKey.delete) {
      _c.clearSelectedCells();
      return KeyEventResult.handled;
    }
    final String? ch = event.character;
    if (ch == null ||
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    if (ch.isNotEmpty && ch.codeUnitAt(0) >= 32) {
      _c.beginCellEdit(initial: ch, replace: true);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Keeps what is typed and goes on within the selected cells, if there are
  /// several.
  bool _stepInSelection({required bool across, required bool back}) {
    if (_c.selection.range.isSingleCell) return false;
    if (_c.cellEditor.editing) {
      try {
        _c.commitPendingEdits();
      } on StateError {
        if (_c.lastValidationError == null) rethrow;
        return true;
      }
    }
    return _c.stepInSelection(across: across, back: back);
  }

  void _fill(SmlRange source, SmlRange target, {required bool other}) {
    final single =
        target.minCol == source.minCol && target.maxCol == source.maxCol
        ? source.minRow == source.maxRow
        : source.minCol == source.maxCol;
    final value = _c.sheet.cellOrNull(source.start)?.value;
    _c.fillFrom(
      source,
      target,
      // With Ctrl, 1 becomes 1, 2, 3, but Monday stays Monday.
      mode: !other
          ? SmlFillMode.auto
          : single && value is num
          ? SmlFillMode.series
          : SmlFillMode.copy,
    );
  }

  bool _isSheetNavKey(LogicalKeyboardKey key) {
    return key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.tab ||
        key == LogicalKeyboardKey.pageDown ||
        key == LogicalKeyboardKey.pageUp ||
        key == LogicalKeyboardKey.home ||
        key == LogicalKeyboardKey.end;
  }

  /// [Focus.onKeyEvent] is a parent of [Shortcuts], so ignored keys bubble
  /// up and never reach the arrow bindings. Navigate here instead.
  bool _handleSheetNav(KeyEvent event, {bool startRepeat = true}) {
    if (!_c.config.allowsSelection) {
      return false;
    }
    final keyboard = HardwareKeyboard.instance;
    final extend = keyboard.isShiftPressed;
    final key = event.logicalKey;
    if (keyboard.isControlPressed &&
        (key == LogicalKeyboardKey.pageUp ||
            key == LogicalKeyboardKey.pageDown ||
            key == LogicalKeyboardKey.tab)) {
      final previous =
          key == LogicalKeyboardKey.pageUp ||
          key == LogicalKeyboardKey.tab && extend;
      try {
        _c.showNextSheet(previous: previous);
      } on StateError {
        if (_c.lastValidationError == null) rethrow;
      }
      return true;
    }
    if (!_c.cellEditor.editing && key == LogicalKeyboardKey.space) {
      if (extend && !keyboard.isControlPressed && !keyboard.isMetaPressed) {
        _c.selection.selectRow(_c.selection.focus.row);
        _c.refresh();
        return true;
      }
      if (keyboard.isControlPressed && !extend) {
        _c.selection.selectColumn(_c.selection.focus.col);
        _c.refresh();
        return true;
      }
    }
    if (key == LogicalKeyboardKey.tab) {
      if (keyboard.isMetaPressed || keyboard.isAltPressed) return false;
      if (_stepInSelection(across: true, back: extend)) return true;
      final before = _c.activeCell;
      final column = _tabStart?.end.a1 == before.a1
          ? _tabStart!.column
          : before.col;
      _moveSheet(
        extend ? -1 : 1,
        0,
        extend: false,
        leaveEdit: true,
        startRepeat: false,
      );
      _tabStart = extend ? null : (column: column, end: _c.activeCell);
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.pageDown) {
      _moveSheet(
        0,
        _c.visibleRowPage,
        extend: extend,
        leaveEdit: true,
        startRepeat: startRepeat,
      );
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.pageUp) {
      _moveSheet(
        0,
        -_c.visibleRowPage,
        extend: extend,
        leaveEdit: true,
        startRepeat: startRepeat,
      );
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.home && !_c.cellEditor.editing) {
      if (HardwareKeyboard.instance.isControlPressed ||
          HardwareKeyboard.instance.isMetaPressed) {
        _c.moveSelectionTo(const SmlCellRef(0, 0), extend: extend);
      } else {
        _c.moveSelectionTo(
          SmlCellRef(0, _c.selection.focus.row),
          extend: extend,
        );
      }
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.end && !_c.cellEditor.editing) {
      if (HardwareKeyboard.instance.isControlPressed ||
          HardwareKeyboard.instance.isMetaPressed) {
        _c.moveSelectionTo(_c.lastUsedCell(), extend: extend);
      } else {
        _c.moveSelectionTo(
          SmlCellRef(
            _c.lastUsedColOnRow(_c.selection.focus.row),
            _c.selection.focus.row,
          ),
          extend: extend,
        );
      }
      return true;
    }
    final (int dc, int dr)? step = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowLeft => (-1, 0),
      LogicalKeyboardKey.arrowRight => (1, 0),
      LogicalKeyboardKey.arrowUp => (0, -1),
      LogicalKeyboardKey.arrowDown => (0, 1),
      _ => null,
    };
    if (step == null) {
      return false;
    }
    final bool ctrl =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    if (ctrl) {
      if (_c.cellEditor.editing) {
        _c.commitCellEdit();
      }
      final int navDc = _c.sheet.rightToLeft ? -step.$1 : step.$1;
      _c.jumpSelectionByOccupancy(navDc, step.$2, extend: extend);
      return true;
    }
    _moveSheet(
      step.$1,
      step.$2,
      extend: extend,
      leaveEdit: false,
      startRepeat: startRepeat,
    );
    return true;
  }

  void _moveSheet(
    int dc,
    int dr, {
    required bool extend,
    required bool leaveEdit,
    bool startRepeat = true,
  }) {
    if (_c.cellEditor.editing) {
      if (!leaveEdit && dr == 0) {
        _c.moveEditCaret(dc, extend: extend);
        return;
      }
      try {
        _c.commitPendingEdits();
      } on StateError {
        if (_c.lastValidationError == null) rethrow;
        return;
      }
    }
    final int navDc = (!leaveEdit && _c.sheet.rightToLeft) ? -dc : dc;
    _c.moveSelection(navDc, dr, extend: extend);
    if (startRepeat && _navRepeat == null) {
      _navRepeat = Timer(const Duration(milliseconds: 380), () {
        _moveSheet(
          dc,
          dr,
          extend: extend,
          leaveEdit: leaveEdit,
          startRepeat: false,
        );
        _navRepeat = Timer.periodic(const Duration(milliseconds: 42), (_) {
          _moveSheet(
            dc,
            dr,
            extend: extend,
            leaveEdit: leaveEdit,
            startRepeat: false,
          );
        });
      });
    }
  }

  @override
  /// build API.
  Widget build(BuildContext context) {
    final OfficeSurfaceConfig config = widget.config ?? _c.config;
    final TextDirection direction = _c.sheet.rightToLeft
        ? TextDirection.rtl
        : config.textDirection;
    return Directionality(
      textDirection: direction,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (widget.toolbarBuilder != null)
            widget.toolbarBuilder!(context, _c),
          if (widget.findBarBuilder != null &&
              (config.showFindChrome || _c.findSession.active))
            widget.findBarBuilder!(context, _c),
          Expanded(
            child: _withFormulaBar(
              config,
              Focus(
                focusNode: _focus,
                onKeyEvent: _onKey,
                child: Shortcuts(
                  shortcuts: const <ShortcutActivator, Intent>{
                    SingleActivator(LogicalKeyboardKey.keyF, control: true):
                        OfficeFindIntent(),
                    SingleActivator(LogicalKeyboardKey.keyH, control: true):
                        OfficeReplaceIntent(),
                    SingleActivator(LogicalKeyboardKey.keyP, control: true):
                        OfficePrintIntent(),
                    SingleActivator(LogicalKeyboardKey.f7):
                        OfficeSpellCheckIntent(),
                    SingleActivator(LogicalKeyboardKey.f3):
                        OfficeFindNextIntent(),
                    SingleActivator(LogicalKeyboardKey.f3, shift: true):
                        OfficeFindNextIntent(forward: false),
                    SingleActivator(LogicalKeyboardKey.keyZ, control: true):
                        OfficeUndoIntent(),
                    SingleActivator(LogicalKeyboardKey.keyY, control: true):
                        OfficeRedoIntent(),
                    SingleActivator(LogicalKeyboardKey.keyY, meta: true):
                        OfficeRedoIntent(),
                    SingleActivator(LogicalKeyboardKey.keyA, control: true):
                        OfficeSelectAllIntent(),
                    SingleActivator(LogicalKeyboardKey.keyA, meta: true):
                        OfficeSelectAllIntent(),
                    SingleActivator(LogicalKeyboardKey.arrowLeft):
                        _SheetMoveIntent(-1, 0),
                    SingleActivator(LogicalKeyboardKey.arrowRight):
                        _SheetMoveIntent(1, 0),
                    SingleActivator(LogicalKeyboardKey.arrowUp):
                        _SheetMoveIntent(0, -1),
                    SingleActivator(LogicalKeyboardKey.arrowDown):
                        _SheetMoveIntent(0, 1),
                    SingleActivator(LogicalKeyboardKey.arrowLeft, shift: true):
                        _SheetMoveIntent(-1, 0, extend: true),
                    SingleActivator(LogicalKeyboardKey.arrowRight, shift: true):
                        _SheetMoveIntent(1, 0, extend: true),
                    SingleActivator(LogicalKeyboardKey.arrowUp, shift: true):
                        _SheetMoveIntent(0, -1, extend: true),
                    SingleActivator(LogicalKeyboardKey.arrowDown, shift: true):
                        _SheetMoveIntent(0, 1, extend: true),
                    SingleActivator(LogicalKeyboardKey.tab): _SheetMoveIntent(
                      1,
                      0,
                      leaveEdit: true,
                    ),
                    SingleActivator(LogicalKeyboardKey.tab, shift: true):
                        _SheetMoveIntent(-1, 0, leaveEdit: true),
                    SingleActivator(LogicalKeyboardKey.backspace):
                        _SheetClearIntent(),
                    SingleActivator(LogicalKeyboardKey.delete):
                        _SheetClearIntent(),
                    SingleActivator(LogicalKeyboardKey.keyC, control: true):
                        OfficeCopyIntent(),
                    SingleActivator(LogicalKeyboardKey.keyX, control: true):
                        OfficeCutIntent(),
                    SingleActivator(LogicalKeyboardKey.keyV, control: true):
                        OfficePasteIntent(),
                    SingleActivator(
                      LogicalKeyboardKey.keyV,
                      control: true,
                      shift: true,
                    ): OfficePasteIntent(
                      OfficePasteMode.keepTextOnly,
                    ),
                  },
                  child: Actions(
                    actions: <Type, Action<Intent>>{
                      ..._documentActions(_c),
                      OfficeUndoIntent: CallbackAction<OfficeUndoIntent>(
                        onInvoke: (_) {
                          _c.undo();
                          return null;
                        },
                      ),
                      OfficeRedoIntent: CallbackAction<OfficeRedoIntent>(
                        onInvoke: (_) {
                          _c.redo();
                          return null;
                        },
                      ),
                      OfficeSelectAllIntent:
                          CallbackAction<OfficeSelectAllIntent>(
                            onInvoke: (_) {
                              _c.selectAll();
                              return null;
                            },
                          ),
                      _SheetMoveIntent: CallbackAction<_SheetMoveIntent>(
                        onInvoke: (_SheetMoveIntent i) {
                          _moveSheet(
                            i.dc,
                            i.dr,
                            extend: i.extend,
                            leaveEdit: i.leaveEdit,
                          );
                          return null;
                        },
                      ),
                      _SheetClearIntent: CallbackAction<_SheetClearIntent>(
                        onInvoke: (_) {
                          _c.clearSelectedCells();
                          return null;
                        },
                      ),
                      OfficeCopyIntent: CallbackAction<OfficeCopyIntent>(
                        onInvoke: (_) {
                          _c.copyToClipboard();
                          return null;
                        },
                      ),
                      OfficeCutIntent: CallbackAction<OfficeCutIntent>(
                        onInvoke: (_) {
                          _c.cutToClipboard();
                          return null;
                        },
                      ),
                      OfficePasteIntent: CallbackAction<OfficePasteIntent>(
                        onInvoke: (OfficePasteIntent i) {
                          _c.pasteFromClipboard(mode: i.mode);
                          return null;
                        },
                      ),
                    },
                    child: Semantics(
                      container: true,
                      label: _c.semanticsLabel,
                      value: _c.semanticsValue,
                      readOnly: !config.allowsMutation,
                      child: SheetGrid(
                        key: _gridKey,
                        sheet: _c.sheet,
                        workbook: _c.workbook,
                        selection: _c.selection,
                        findHits: _c.findSession.hits,
                        activeFindIndex: _c.findSession.index,
                        formulaBar: _c.formulaBarText,
                        nameBox: _c.nameBoxText,
                        frozenRows: widget.frozenRows > 0
                            ? widget.frozenRows
                            : _c.sheet.freezeRows,
                        frozenCols: widget.frozenCols > 0
                            ? widget.frozenCols
                            : _c.sheet.freezeCols,
                        config: config,
                        hasFocus: _focus.hasFocus,
                        semanticsLabel: _c.semanticsLabel,
                        semanticsValue: _c.semanticsValue,
                        viewport: _c.viewport,
                        selectedDrawingIndex: _c.selectedDrawingIndex,
                        editing: _c.cellEditor.editing,
                        editText: _c.cellEditor.formulaBar,
                        editCaret: _c.cellEditor.caretIndex,
                        editBase: _c.cellEditor.selectionBase,
                        cellLabel: _c.cellDisplayText,
                        onSelectDrawing: _c.selectDrawing,
                        onActivateDrawing: _c.cycleSelectedDrawingKind,
                        onPlaceEditCaret: _c.placeEditCaret,
                        onCommitEdit: _c.commitCellEdit,
                        onPointRef: _c.pointEditRef,
                        functionSuggestions: _c.functionSuggestions,
                        functionSuggestionIndex: _c.functionSuggestionIndex,
                        functionTooltipArabic: identical(
                          config.strings,
                          OfficeStrings.arabic,
                        ),
                        onHighlightFunction: _c.highlightFunctionSuggestion,
                        onApplyFunction: (int index) {
                          _c.applyFunctionSuggestion(index);
                        },
                        onResizeColumn: _c.previewColumnWidth,
                        onResizeRow: _c.previewRowHeight,
                        onCommitResize: _c.commitResize,
                        onFitColumn: _fitColumns,
                        onFill: _fill,
                        onFillDown: _c.fillDownBesideNeighbor,
                        onFitRow: _fitRows,
                        onBeginDrawingTransform: _c.beginDrawingTransform,
                        onMoveDrawing: _c.previewDrawingMove,
                        onResizeDrawing: _c.previewDrawingResize,
                        onCommitDrawingTransform: _c.commitDrawingTransform,
                        onViewportChanged: (zoomChanged) {
                          if (zoomChanged) _c.refresh();
                        },
                        onChanged: () {
                          _focus.requestFocus();
                          _c.refresh();
                        },
                        onActivate: _c.beginCellEdit,
                        onContextMenu: _showSheetContext,
                        onOpenList: _showList,
                        onInsertRowAt: (int index) {
                          _c.insertSheetRows(after: false, index: index);
                        },
                        onInsertColAt: (int index) {
                          _c.insertSheetCols(after: false, index: index);
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (widget.navigationBuilder != null)
            widget.navigationBuilder!(context, _c),
          if (widget.statusBarBuilder != null)
            widget.statusBarBuilder!(context, _c),
        ],
      ),
    );
  }
}

class _SheetFormulaBar extends StatefulWidget {
  const _SheetFormulaBar({
    required this.controller,
    required this.config,
    required this.focusGrid,
  });

  final SheetEditorController controller;
  final OfficeSurfaceConfig config;
  final VoidCallback focusGrid;

  @override
  State<_SheetFormulaBar> createState() => _SheetFormulaBarState();
}

class _SheetFormulaBarState extends State<_SheetFormulaBar> {
  final _focus = FocusNode(debugLabel: 'Spreadsheet formula bar');
  late final _text = TextEditingController(
    text: widget.controller.formulaBarText,
  );
  bool _ownsDraft = false;

  bool get _canEdit {
    final c = widget.controller;
    return widget.config.allowsMutation &&
        !(c.sheet.protection?.enabled == true &&
            c.sheet.cell(c.activeCell).locked);
  }

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocus);
  }

  @override
  void didUpdateWidget(_SheetFormulaBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final c = widget.controller;
    if (!identical(oldWidget.controller, c) || !c.cellEditor.editing) {
      _ownsDraft = false;
    }
    final value = c.formulaBarText;
    if (_text.text != value) {
      _text.value = TextEditingValue(
        text: value,
        selection: TextSelection.collapsed(offset: value.length),
      );
    }
  }

  void _onFocus() {
    if (!_focus.hasFocus && _ownsDraft) {
      _ownsDraft = false;
      widget.controller.commitCellEdit();
    }
  }

  void _change(String text) {
    if (!_canEdit) return;
    final c = widget.controller;
    if (!c.cellEditor.editing) c.beginCellEdit(initial: text);
    _ownsDraft = c.cellEditor.editing;
    c.cellEditor.updateDraft(_text.value);
  }

  void _insertLineBreak() {
    if (!_canEdit) return;
    final value = _text.value;
    final selection = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    final text = value.text.replaceRange(selection.start, selection.end, '\n');
    _text.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: selection.start + 1),
    );
    _change(text);
  }

  void _finish({required bool commit, int rowDelta = 1}) {
    _ownsDraft = false;
    final c = widget.controller;
    if (commit) {
      try {
        c.commitPendingEdits();
      } on StateError {
        if (c.lastValidationError == null) rethrow;
        _ownsDraft = c.cellEditor.editing;
        return;
      }
      c.moveSelection(0, rowDelta);
    } else {
      c.cancelCellEdit();
    }
    widget.focusGrid();
  }

  @override
  Widget build(BuildContext context) {
    final config = widget.config;
    final theme = config.theme;
    final style = TextStyle(color: theme.chromeText, fontSize: 12);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.chromeFill,
        border: Border(bottom: BorderSide(color: theme.gridLine)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 3, 4, 4),
        child: Row(
          children: [
            Container(
              width: 88,
              padding: const EdgeInsets.symmetric(horizontal: 4),
              alignment: AlignmentDirectional.centerStart,
              decoration: BoxDecoration(
                color: theme.pageBackground,
                border: Border.all(color: theme.gridLine),
              ),
              child: Text(
                widget.controller.nameBoxText,
                style: style,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 4),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                'fx',
                style: TextStyle(
                  color: theme.chromeText,
                  fontSize: 12,
                  fontStyle: FontStyle.italic,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: ExcludeFocus(
                excluding: !config.allowsSelection,
                child: CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.escape): () =>
                        _finish(commit: false),
                    for (final key in [
                      LogicalKeyboardKey.enter,
                      LogicalKeyboardKey.numpadEnter,
                    ]) ...{
                      SingleActivator(key): () => _finish(commit: true),
                      SingleActivator(key, shift: true): () =>
                          _finish(commit: true, rowDelta: -1),
                      SingleActivator(key, alt: true): _insertLineBreak,
                    },
                  },
                  child: Semantics(
                    label: config.strings.formulaBar,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: theme.pageBackground,
                        border: Border.all(color: theme.gridLine),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Center(
                          child: EditableText(
                            key: const ValueKey('sheet-formula-input'),
                            controller: _text,
                            focusNode: _focus,
                            style: style,
                            cursorColor: theme.chromeText,
                            backgroundCursorColor: theme.gridLine,
                            maxLines: 3,
                            minLines: 1,
                            textInputAction: TextInputAction.done,
                            autocorrect: false,
                            enableSuggestions: false,
                            readOnly: !_canEdit,
                            onChanged: _change,
                            onEditingComplete: () {},
                            onSubmitted: (_) => _finish(commit: true),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocus);
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }
}

/// Embeddable slide surface.
class QudsSlideEditor extends StatefulWidget {
  /// QudsSlideEditor API.
  const QudsSlideEditor({
    super.key,
    required this.controller,
    this.config,
    this.focusNode,
    this.toolbarBuilder,
    this.statusBarBuilder,
    this.findBarBuilder,
    this.navigationBuilder,
    this.notesPaneBuilder,
  });

  /// controller API.
  final SlideEditorController controller;

  /// config API.
  final OfficeSurfaceConfig? config;

  /// focusNode API.
  final FocusNode? focusNode;

  /// Function API.
  final Widget Function(BuildContext context, SlideEditorController controller)?
  /// toolbarBuilder API.
  toolbarBuilder;

  /// Function API.
  final Widget Function(BuildContext context, SlideEditorController controller)?
  /// statusBarBuilder API.
  statusBarBuilder;

  /// Function API.
  final Widget Function(BuildContext context, SlideEditorController controller)?
  /// findBarBuilder API.
  findBarBuilder;

  /// Function API.
  final Widget Function(BuildContext context, SlideEditorController controller)?
  /// navigationBuilder API.
  navigationBuilder;

  /// Function API.
  final Widget Function(BuildContext context, SlideEditorController controller)?
  /// notesPaneBuilder API.
  notesPaneBuilder;

  @override
  /// createState API.
  State<QudsSlideEditor> createState() => _QudsSlideEditorState();
}

class _QudsSlideEditorState extends State<QudsSlideEditor>
    with SingleTickerProviderStateMixin {
  late final FocusNode _focus;
  late final bool _ownsFocus;
  ModalRoute<dynamic>? _inputRoute;
  final _directionKeys = OfficeDirectionKeyChord();
  late final bool Function() _inputGuard = _allowsSlideInput;

  bool _allowsSlideInput() =>
      mounted &&
      _focus.hasPrimaryFocus &&
      (_inputRoute?.isCurrent ?? true) &&
      _c.config.allowsMutation;
  Ticker? _showTicker;

  /// zero API.
  Duration _lastTick = Duration.zero;
  var _wasPlayingMotion = false;
  OverlayEntry? _showOverlay;
  OverlayEntry? _contextMenu;

  /// controller API.
  SlideEditorController get _c => widget.controller;

  @override
  /// initState API.
  void initState() {
    super.initState();
    _ownsFocus = widget.focusNode == null;
    _focus = widget.focusNode ?? FocusNode(debugLabel: 'QudsSlideEditor');
    _c.textEditor.bridge.inputAllowed = _inputGuard;
    _c.textEditor.bridge.detach();
    _c.addListener(_rebuild);
    _focus.addListener(_onSlideFocus);
    _c.motionFrame.addListener(_onMotionFrame);
    if (widget.config != null) {
      _c.syncConfig(widget.config!);
    }
    _syncShowTicker();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _syncShowOverlay();
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _c.textEditor.bridge.viewId = View.of(context).viewId;
    _inputRoute = ModalRoute.of(context);
  }

  @override
  /// didUpdateWidget API.
  void didUpdateWidget(QudsSlideEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, _c)) {
      oldWidget.controller.removeListener(_rebuild);
      oldWidget.controller.motionFrame.removeListener(_onMotionFrame);
      oldWidget.controller.textEditor.bridge.inputAllowed = () => false;
      oldWidget.controller.textEditor.bridge.detach();
      _c.textEditor.bridge.viewId = View.of(context).viewId;
      _c.textEditor.bridge.inputAllowed = _inputGuard;
      _c.textEditor.bridge.detach();
      _c.addListener(_rebuild);
      _c.motionFrame.addListener(_onMotionFrame);
    }
    if (widget.config != null && !identical(widget.config, _c.config)) {
      _c.syncConfig(widget.config!);
    }
  }

  void _onSlideFocus() {
    if (!_inputGuard()) {
      _directionKeys.reset();
      _c.textEditor.bridge.detach();
    } else if (_c.textEditor.editing) {
      _c.textEditor.bridge.attach(multiline: true);
    }
  }

  void _rebuild() {
    if (mounted) {
      setState(() {});
      _syncShowTicker();
      _syncShowOverlay();
      if (_c.isPlayingMotion &&
          !_focus.hasFocus &&
          (_inputRoute?.isCurrent ?? true)) {
        _focus.requestFocus();
      }
    }
  }

  void _onMotionFrame() {
    if (!mounted) {
      return;
    }
    setState(() {});
    _showOverlay?.markNeedsBuild();
  }

  void _syncShowTicker() {
    final bool playing = _c.isPlayingMotion;
    if (playing) {
      _showTicker ??= createTicker(_onShowTick);
      if (!(_showTicker!.isActive)) {
        _lastTick = Duration.zero;
        _showTicker!.start();
      } else if (!_wasPlayingMotion) {
        _lastTick = Duration.zero;
      }
    } else if (_showTicker != null && _showTicker!.isActive) {
      _showTicker!.stop();
      _lastTick = Duration.zero;
    }
    _wasPlayingMotion = playing;
  }

  void _onShowTick(Duration elapsed) {
    var dt = elapsed.inMilliseconds - _lastTick.inMilliseconds;
    if (_lastTick == Duration.zero) {
      _lastTick = elapsed;
      dt = elapsed.inMilliseconds.clamp(0, 32);
    } else {
      _lastTick = elapsed;
    }
    if (dt <= 0) {
      return;
    }
    if (dt > 32) {
      dt = 32;
    }
    _c.tickShow(dt);
  }

  void _syncShowOverlay() {
    if (_c.isPresenting) {
      final OverlayState? overlay = Overlay.maybeOf(context, rootOverlay: true);
      if (overlay == null) {
        return;
      }
      if (_showOverlay == null) {
        _showOverlay = OverlayEntry(builder: _buildFullscreenShow);
        overlay.insert(_showOverlay!);
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      } else {
        _showOverlay!.markNeedsBuild();
      }
    } else if (_showOverlay != null) {
      _showOverlay!.remove();
      _showOverlay = null;
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
  }

  Widget _buildFullscreenShow(BuildContext context) {
    final OfficeSurfaceConfig config = widget.config ?? _c.config;
    return Positioned.fill(
      child: Focus(
        autofocus: true,
        onKeyEvent: _onSlideKey,
        child: ColoredBox(
          color: const Color(0xFF000000),
          child: SlideStage(
            slide: _c.slideShow?.currentSlide ?? _c.slide,
            master: _c.presentation.master,
            slideSize: Size(
              _c.presentation.slideWidth / 12700,
              _c.presentation.slideHeight / 12700,
            ),
            selected: null,
            viewport: _c.viewport,
            config: config,
            hasFocus: true,
            semanticsLabel: _c.semanticsLabel,
            semanticsValue: _c.semanticsValue,
            outgoingSlide: _c.slideShow?.outgoingSlide,
            transitionProgress: _c.slideShow?.transitionProgress ?? 1,
            playingTransition:
                _c.slideShow?.playingTransition ??
                (_c.slideShow?.currentSlide ?? _c.slide).transition,
            animSamples: _c.showSamples,
            presenting: true,
            onShowAdvance: _c.showNext,
          ),
        ),
      ),
    );
  }

  KeyEventResult _onSlideKey(FocusNode node, KeyEvent event) {
    if ((event is KeyDownEvent || event is KeyRepeatEvent) &&
        node.hasPrimaryFocus &&
        (_c.onShortcutKeyEvent?.call(event) ?? false)) {
      return KeyEventResult.handled;
    }
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    if (!_c.isPresenting && officeHandleDocumentShortcut(_c, event)) {
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.f5) {
      if (_c.isPresenting) {
        _c.endShow();
      } else {
        if (_c.isPreviewing) {
          _c.endShow();
        }
        if (HardwareKeyboard.instance.isShiftPressed) {
          _c.startShow(from: _c.activeSlideIndex);
        } else {
          _c.startShow(from: 0);
        }
      }
      return KeyEventResult.handled;
    }
    if (_c.isPreviewing && event.logicalKey == LogicalKeyboardKey.escape) {
      _c.endShow();
      return KeyEventResult.handled;
    }
    if (_c.isPresenting) {
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        _c.endShow();
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowLeft ||
          event.logicalKey == LogicalKeyboardKey.pageUp ||
          event.logicalKey == LogicalKeyboardKey.backspace) {
        _c.showPrevious();
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowRight ||
          event.logicalKey == LogicalKeyboardKey.arrowDown ||
          event.logicalKey == LogicalKeyboardKey.pageDown ||
          event.logicalKey == LogicalKeyboardKey.space ||
          event.logicalKey == LogicalKeyboardKey.enter ||
          event.logicalKey == LogicalKeyboardKey.numpadEnter) {
        _c.showNext();
        return KeyEventResult.handled;
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _dismissContextMenu() {
    OfficeContextMenu.dismiss(_contextMenu);
    _contextMenu = null;
  }

  void _showSlideContext(OfficeContextHit hit) {
    _dismissContextMenu();
    _contextMenu = OfficeContextMenu.show(
      context: context,
      globalPosition: hit.globalPosition,
      actions: OfficeContextMenu.slide(hit: hit, controller: _c),
      onSelect: (String id) {
        _contextMenu = null;
        switch (id) {
          case 'cut':
            _c.cutToClipboard();
          case 'copy':
            _c.copyToClipboard();
          case 'paste':
            _c.pasteFromClipboard();
          case 'deleteShape':
            _c.deleteSelectedShape();
        }
      },
    );
  }

  @override
  /// dispose API.
  void dispose() {
    _dismissContextMenu();
    if (identical(_c.textEditor.bridge.inputAllowed, _inputGuard)) {
      _c.textEditor.bridge.detach();
      _c.textEditor.bridge.inputAllowed = () => false;
    }
    _showOverlay?.remove();
    _showOverlay = null;
    _showTicker?.dispose();
    _focus.removeListener(_onSlideFocus);
    _c.motionFrame.removeListener(_onMotionFrame);
    _c.removeListener(_rebuild);
    if (_ownsFocus) {
      _focus.dispose();
    }
    super.dispose();
  }

  @override
  /// build API.
  Widget build(BuildContext context) {
    final OfficeSurfaceConfig config = widget.config ?? _c.config;
    return Directionality(
      textDirection: config.textDirection,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (widget.toolbarBuilder != null)
            widget.toolbarBuilder!(context, _c),
          if (widget.findBarBuilder != null &&
              (config.showFindChrome || _c.findSession.active))
            widget.findBarBuilder!(context, _c),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (widget.navigationBuilder != null &&
                    !_c.isPresenting &&
                    config.effectiveShowNavigationPane(
                      MediaQuery.sizeOf(context),
                    ))
                  SizedBox(
                    width: 220,
                    child: widget.navigationBuilder!(context, _c),
                  ),
                Expanded(
                  child: Focus(
                    autofocus: true,
                    focusNode: _focus,
                    onKeyEvent: (FocusNode node, KeyEvent event) {
                      final directionRtl = _directionKeys.handle(event);
                      if (directionRtl != null &&
                          _c.config.allowsMutation &&
                          !_c.isPresenting) {
                        _c.setSelectedTextDirection(rtl: directionRtl);
                        return KeyEventResult.handled;
                      }
                      final KeyEventResult show = _onSlideKey(node, event);
                      if (show != KeyEventResult.ignored) {
                        return show;
                      }
                      if (event is! KeyDownEvent) {
                        return KeyEventResult.ignored;
                      }
                      if (event.logicalKey == LogicalKeyboardKey.tab &&
                          _c.selectedTable != null &&
                          _c.config.allowsMutation) {
                        _c.moveSelectedTableCell(
                          forward: !HardwareKeyboard.instance.isShiftPressed,
                        );
                        return KeyEventResult.handled;
                      }
                      final bool ctrl =
                          HardwareKeyboard.instance.isControlPressed ||
                          HardwareKeyboard.instance.isMetaPressed;
                      if (ctrl && event.logicalKey == LogicalKeyboardKey.keyA) {
                        _c.selectAll();
                        return KeyEventResult.handled;
                      }
                      if (!_c.config.allowsMutation) {
                        return KeyEventResult.ignored;
                      }
                      if (ctrl && event.logicalKey == LogicalKeyboardKey.keyZ) {
                        if (HardwareKeyboard.instance.isShiftPressed) {
                          _c.redo();
                        } else {
                          _c.undo();
                        }
                        return KeyEventResult.handled;
                      }
                      if (ctrl && event.logicalKey == LogicalKeyboardKey.keyY) {
                        _c.redo();
                        return KeyEventResult.handled;
                      }
                      if (ctrl && event.logicalKey == LogicalKeyboardKey.keyC) {
                        _c.copyToClipboard();
                        return KeyEventResult.handled;
                      }
                      if (ctrl && event.logicalKey == LogicalKeyboardKey.keyX) {
                        _c.cutToClipboard();
                        return KeyEventResult.handled;
                      }
                      if (ctrl && event.logicalKey == LogicalKeyboardKey.keyV) {
                        _c.pasteFromClipboard(
                          mode: HardwareKeyboard.instance.isShiftPressed
                              ? OfficePasteMode.keepTextOnly
                              : OfficePasteMode.keepSource,
                        );
                        return KeyEventResult.handled;
                      }
                      if (event.logicalKey == LogicalKeyboardKey.escape) {
                        if (_c.editingText) {
                          _c.cancelTextEdit();
                          return KeyEventResult.handled;
                        }
                      }
                      if (event.logicalKey == LogicalKeyboardKey.f2) {
                        _c.beginTextEdit();
                        return KeyEventResult.handled;
                      }
                      if (_c.editingText) {
                        return KeyEventResult.ignored;
                      }
                      if (event.logicalKey == LogicalKeyboardKey.arrowLeft ||
                          event.logicalKey == LogicalKeyboardKey.arrowRight ||
                          event.logicalKey == LogicalKeyboardKey.arrowUp ||
                          event.logicalKey == LogicalKeyboardKey.arrowDown) {
                        if (_c.selected == null) {
                          return KeyEventResult.ignored;
                        }
                        final int step =
                            HardwareKeyboard.instance.isShiftPressed
                            ? 12700
                            : 127000;
                        final int dx =
                            event.logicalKey == LogicalKeyboardKey.arrowLeft
                            ? -step
                            : (event.logicalKey == LogicalKeyboardKey.arrowRight
                                  ? step
                                  : 0);
                        final int dy =
                            event.logicalKey == LogicalKeyboardKey.arrowUp
                            ? -step
                            : (event.logicalKey == LogicalKeyboardKey.arrowDown
                                  ? step
                                  : 0);
                        _c.nudgeSelected(dx, dy);
                        return KeyEventResult.handled;
                      }
                      if (event.logicalKey == LogicalKeyboardKey.enter ||
                          event.logicalKey == LogicalKeyboardKey.numpadEnter) {
                        _c.beginTextEdit();
                        return KeyEventResult.handled;
                      }
                      if (event.logicalKey == LogicalKeyboardKey.delete ||
                          event.logicalKey == LogicalKeyboardKey.backspace) {
                        _c.deleteSelectedShape();
                        return KeyEventResult.handled;
                      }
                      final String? ch = event.character;
                      if (ch != null &&
                          ch.isNotEmpty &&
                          ch.codeUnitAt(0) >= 32 &&
                          !ctrl) {
                        _c.beginTextEdit(initial: ch, replace: true);
                        return KeyEventResult.handled;
                      }
                      return KeyEventResult.ignored;
                    },
                    child: Shortcuts(
                      shortcuts: const <ShortcutActivator, Intent>{
                        SingleActivator(LogicalKeyboardKey.keyF, control: true):
                            OfficeFindIntent(),
                        SingleActivator(LogicalKeyboardKey.keyH, control: true):
                            OfficeReplaceIntent(),
                        SingleActivator(LogicalKeyboardKey.keyP, control: true):
                            OfficePrintIntent(),
                        SingleActivator(LogicalKeyboardKey.f7):
                            OfficeSpellCheckIntent(),
                        SingleActivator(LogicalKeyboardKey.f3):
                            OfficeFindNextIntent(),
                        SingleActivator(LogicalKeyboardKey.f3, shift: true):
                            OfficeFindNextIntent(forward: false),
                        SingleActivator(LogicalKeyboardKey.keyZ, control: true):
                            OfficeUndoIntent(),
                        SingleActivator(LogicalKeyboardKey.keyY, control: true):
                            OfficeRedoIntent(),
                        SingleActivator(LogicalKeyboardKey.keyY, meta: true):
                            OfficeRedoIntent(),
                        SingleActivator(LogicalKeyboardKey.keyA, control: true):
                            OfficeSelectAllIntent(),
                        SingleActivator(LogicalKeyboardKey.keyA, meta: true):
                            OfficeSelectAllIntent(),
                        SingleActivator(LogicalKeyboardKey.arrowLeft):
                            _NudgeIntent(-127000, 0),
                        SingleActivator(LogicalKeyboardKey.arrowRight):
                            _NudgeIntent(127000, 0),
                        SingleActivator(LogicalKeyboardKey.arrowUp):
                            _NudgeIntent(0, -127000),
                        SingleActivator(LogicalKeyboardKey.arrowDown):
                            _NudgeIntent(0, 127000),
                        SingleActivator(
                          LogicalKeyboardKey.arrowLeft,
                          shift: true,
                        ): _NudgeIntent(
                          -12700,
                          0,
                        ),
                        SingleActivator(
                          LogicalKeyboardKey.arrowRight,
                          shift: true,
                        ): _NudgeIntent(
                          12700,
                          0,
                        ),
                        SingleActivator(
                          LogicalKeyboardKey.arrowUp,
                          shift: true,
                        ): _NudgeIntent(
                          0,
                          -12700,
                        ),
                        SingleActivator(
                          LogicalKeyboardKey.arrowDown,
                          shift: true,
                        ): _NudgeIntent(
                          0,
                          12700,
                        ),
                        SingleActivator(LogicalKeyboardKey.keyC, control: true):
                            OfficeCopyIntent(),
                        SingleActivator(LogicalKeyboardKey.keyX, control: true):
                            OfficeCutIntent(),
                        SingleActivator(LogicalKeyboardKey.keyV, control: true):
                            OfficePasteIntent(),
                        SingleActivator(
                          LogicalKeyboardKey.keyV,
                          control: true,
                          shift: true,
                        ): OfficePasteIntent(
                          OfficePasteMode.keepTextOnly,
                        ),
                      },
                      child: Actions(
                        actions: <Type, Action<Intent>>{
                          ..._documentActions(_c),
                          OfficeUndoIntent: CallbackAction<OfficeUndoIntent>(
                            onInvoke: (_) {
                              _c.undo();
                              return null;
                            },
                          ),
                          OfficeRedoIntent: CallbackAction<OfficeRedoIntent>(
                            onInvoke: (_) {
                              _c.redo();
                              return null;
                            },
                          ),
                          OfficeSelectAllIntent:
                              CallbackAction<OfficeSelectAllIntent>(
                                onInvoke: (_) {
                                  _c.selectAll();
                                  return null;
                                },
                              ),
                          OfficeCopyIntent: CallbackAction<OfficeCopyIntent>(
                            onInvoke: (_) {
                              _c.copyToClipboard();
                              return null;
                            },
                          ),
                          OfficeCutIntent: CallbackAction<OfficeCutIntent>(
                            onInvoke: (_) {
                              _c.cutToClipboard();
                              return null;
                            },
                          ),
                          OfficePasteIntent: CallbackAction<OfficePasteIntent>(
                            onInvoke: (OfficePasteIntent i) {
                              _c.pasteFromClipboard(mode: i.mode);
                              return null;
                            },
                          ),
                          _NudgeIntent: CallbackAction<_NudgeIntent>(
                            onInvoke: (_NudgeIntent i) {
                              if (_c.editingText) {
                                final int delta = i.dx < 0 || i.dy < 0 ? -1 : 1;
                                _c.moveTextCaret(delta);
                                return null;
                              }
                              _c.nudgeSelected(i.dx, i.dy);
                              return null;
                            },
                          ),
                        },
                        child: Semantics(
                          container: true,
                          label: _c.semanticsLabel,
                          value: _c.semanticsValue,
                          readOnly: !config.allowsMutation,
                          child: SlideStage(
                            slide: _c.isPlayingMotion
                                ? (_c.slideShow?.currentSlide ?? _c.slide)
                                : _c.canvasSlide,
                            master: _c.presentation.master,
                            slideSize: Size(
                              _c.presentation.slideWidth / 12700,
                              _c.presentation.slideHeight / 12700,
                            ),
                            selected: _c.isPresenting ? null : _c.selected,
                            selectedShapes: _c.isPresenting
                                ? const <PmlShape>[]
                                : _c.selectedShapes,
                            viewport: _c.viewport,
                            config: config,
                            hasFocus: _focus.hasFocus,
                            semanticsLabel: _c.semanticsLabel,
                            semanticsValue: _c.semanticsValue,
                            editing: _c.editingText,
                            editCaret: _c.textEditor.caretIndex,
                            editBase: _c.textEditor.selectionBase,
                            outgoingSlide: _c.slideShow?.outgoingSlide,
                            transitionProgress:
                                _c.slideShow?.transitionProgress ?? 1,
                            playingTransition: _c.isPlayingMotion
                                ? (_c.slideShow?.playingTransition ??
                                      (_c.slideShow?.currentSlide ?? _c.slide)
                                          .transition)
                                : null,
                            animSamples: _c.isPlayingMotion
                                ? _c.showSamples
                                : null,
                            presenting: _c.isPlayingMotion,
                            onShowAdvance: _c.isPresenting
                                ? _c.showNext
                                : _c.endShow,
                            onSelect: _c.selectShape,
                            onSelectTableCell: _c.selectTableCell,
                            onTransforms: _c.applyTransforms,
                            selectedTableRow: _c.selectedTableRow,
                            selectedTableCol: _c.selectedTableCol,
                            onContextMenu: _showSlideContext,
                            onTransform: _c.applyTransform,
                            onActivate: _c.beginTextEdit,
                            onPlaceCaret: (int index, {bool extend = false}) {
                              _c.placeTextCaret(index, extend: extend);
                            },
                            onSelectWord: _c.selectTextWordAt,
                            onSelectParagraph: _c.selectTextParagraphAt,
                            onCommitEdit: _c.commitTextEdit,
                            onChanged: () {
                              _focus.requestFocus();
                              _c.refresh();
                            },
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (!_c.isPresenting && widget.notesPaneBuilder != null)
            widget.notesPaneBuilder!(context, _c)
          else if (!_c.isPresenting && _c.speakerNotes.trim().isNotEmpty)
            SizedBox(
              height: 72,
              child: SpeakerNotesBar(
                label: config.strings.speakerNotes,
                notes: _c.speakerNotes,
                theme: config.theme,
                fontFamily: config.theme.fontFamily,
              ),
            ),
          if (widget.statusBarBuilder != null)
            widget.statusBarBuilder!(context, _c),
        ],
      ),
    );
  }
}

/// Opens any Office package and hosts the matching editor, with chrome slots.
class QudsOfficeHost extends StatefulWidget {
  /// QudsOfficeHost API.
  const QudsOfficeHost({
    super.key,
    this.bytes,
    this.password,
    this.kind,
    this.word,
    this.sheet,
    this.slide,
    this.config = const OfficeSurfaceConfig(),
    this.toolbarBuilder,
    this.statusBarBuilder,
    this.findBarBuilder,
    this.navigationBuilder,
    this.onControllerReady,
  });

  /// bytes API.
  final Uint8List? bytes;

  /// password API.
  final String? password;

  /// kind API.
  final OpcPackageKind? kind;

  /// word API.
  final WordEditorController? word;

  /// sheet API.
  final SheetEditorController? sheet;

  /// slide API.
  final SlideEditorController? slide;

  /// config API.
  final OfficeSurfaceConfig config;

  /// Function API.
  final Widget Function(BuildContext context, OfficeController controller)?
  /// toolbarBuilder API.
  toolbarBuilder;

  /// Function API.
  final Widget Function(BuildContext context, OfficeController controller)?
  /// statusBarBuilder API.
  statusBarBuilder;

  /// Function API.
  final Widget Function(BuildContext context, OfficeController controller)?
  /// findBarBuilder API.
  findBarBuilder;

  /// Function API.
  final Widget Function(BuildContext context, OfficeController controller)?
  /// navigationBuilder API.
  navigationBuilder;

  /// Function API.
  final void Function(OfficeController controller)? onControllerReady;

  @override
  /// createState API.
  State<QudsOfficeHost> createState() => _QudsOfficeHostState();
}

class _QudsOfficeHostState extends State<QudsOfficeHost> {
  late OfficeController _controller;
  var _owns = false;

  @override
  /// initState API.
  void initState() {
    super.initState();
    _controller = _create();
    widget.onControllerReady?.call(_controller);
  }

  OfficeController _create() {
    if (widget.word != null) {
      widget.word!.config = widget.config;
      return widget.word!;
    }
    if (widget.sheet != null) {
      widget.sheet!.config = widget.config;
      return widget.sheet!;
    }
    if (widget.slide != null) {
      widget.slide!.config = widget.config;
      return widget.slide!;
    }
    _owns = true;
    final Uint8List? bytes = widget.bytes;
    if (bytes != null) {
      final OpcPackage package = OfficeRepair.open(
        bytes,
        password: widget.password,
      );
      switch (package.kind) {
        case OpcPackageKind.word:
          return WordEditorController.fromBytes(
            bytes,
            password: widget.password,
            config: widget.config,
          );
        case OpcPackageKind.sheet:
          return SheetEditorController.fromBytes(
            bytes,
            password: widget.password,
            config: widget.config,
          );
        case OpcPackageKind.slide:
          return SlideEditorController.fromBytes(
            bytes,
            password: widget.password,
            config: widget.config,
          );
        case OpcPackageKind.unknown:
          break;
      }
    }
    return switch (widget.kind ?? OpcPackageKind.word) {
      OpcPackageKind.sheet => SheetEditorController(config: widget.config),
      OpcPackageKind.slide => SlideEditorController(config: widget.config),
      OpcPackageKind.word ||
      OpcPackageKind.unknown => WordEditorController(config: widget.config),
    };
  }

  @override
  /// dispose API.
  void dispose() {
    if (_owns) {
      _controller.dispose();
    }
    super.dispose();
  }

  @override
  /// build API.
  Widget build(BuildContext context) {
    final OfficeController controller = _controller;
    return switch (controller) {
      WordEditorController c => QudsWordEditor(
        controller: c,
        config: widget.config,
        toolbarBuilder: widget.toolbarBuilder == null
            ? null
            : (BuildContext ctx, WordEditorController _) =>
                  widget.toolbarBuilder!(ctx, c),
        statusBarBuilder: widget.statusBarBuilder == null
            ? null
            : (BuildContext ctx, WordEditorController _) =>
                  widget.statusBarBuilder!(ctx, c),
        findBarBuilder: widget.findBarBuilder == null
            ? null
            : (BuildContext ctx, WordEditorController _) =>
                  widget.findBarBuilder!(ctx, c),
        navigationBuilder: widget.navigationBuilder == null
            ? null
            : (BuildContext ctx, WordEditorController _) =>
                  widget.navigationBuilder!(ctx, c),
      ),
      SheetEditorController c => QudsSheetEditor(
        controller: c,
        config: widget.config,
        toolbarBuilder: widget.toolbarBuilder == null
            ? null
            : (BuildContext ctx, SheetEditorController _) =>
                  widget.toolbarBuilder!(ctx, c),
        statusBarBuilder: widget.statusBarBuilder == null
            ? null
            : (BuildContext ctx, SheetEditorController _) =>
                  widget.statusBarBuilder!(ctx, c),
        findBarBuilder: widget.findBarBuilder == null
            ? null
            : (BuildContext ctx, SheetEditorController _) =>
                  widget.findBarBuilder!(ctx, c),
        navigationBuilder: widget.navigationBuilder == null
            ? null
            : (BuildContext ctx, SheetEditorController _) =>
                  widget.navigationBuilder!(ctx, c),
      ),
      SlideEditorController c => QudsSlideEditor(
        controller: c,
        config: widget.config,
        toolbarBuilder: widget.toolbarBuilder == null
            ? null
            : (BuildContext ctx, SlideEditorController _) =>
                  widget.toolbarBuilder!(ctx, c),
        statusBarBuilder: widget.statusBarBuilder == null
            ? null
            : (BuildContext ctx, SlideEditorController _) =>
                  widget.statusBarBuilder!(ctx, c),
        findBarBuilder: widget.findBarBuilder == null
            ? null
            : (BuildContext ctx, SlideEditorController _) =>
                  widget.findBarBuilder!(ctx, c),
        navigationBuilder: widget.navigationBuilder == null
            ? null
            : (BuildContext ctx, SlideEditorController _) =>
                  widget.navigationBuilder!(ctx, c),
      ),
      OfficeController() => const SizedBox.shrink(),
    };
  }
}

class _MoveCaretIntent extends Intent {
  /// extend API.
  const _MoveCaretIntent(this.delta, {this.extend = false});

  /// delta API.
  final int delta;

  /// extend API.
  final bool extend;
}

class _MoveParagraphIntent extends Intent {
  /// extend API.
  const _MoveParagraphIntent(this.delta, {this.extend = false});

  /// delta API.
  final int delta;

  /// extend API.
  final bool extend;
}

class _DeleteIntent extends Intent {
  const _DeleteIntent({required this.backward});

  /// backward API.
  final bool backward;
}

class _BreakIntent extends Intent {
  const _BreakIntent();
}

class _SheetMoveIntent extends Intent {
  const _SheetMoveIntent(
    this.dc,
    this.dr, {
    this.extend = false,
    this.leaveEdit = false,
  });

  /// dc API.
  final int dc;

  /// dr API.
  final int dr;

  /// extend API.
  final bool extend;

  /// leaveEdit API.
  final bool leaveEdit;
}

class _SheetClearIntent extends Intent {
  const _SheetClearIntent();
}

class _NudgeIntent extends Intent {
  const _NudgeIntent(this.dx, this.dy);

  /// dx API.
  final int dx;

  /// dy API.
  final int dy;
}

/// Speaker-notes strip painted by a RenderBox (not a TextField / ListView).
class SpeakerNotesBar extends LeafRenderObjectWidget {
  /// SpeakerNotesBar API.
  const SpeakerNotesBar({
    super.key,
    required this.label,
    required this.notes,
    required this.theme,
    this.fontFamily,
  });

  /// label API.
  final String label;

  /// notes API.
  final String notes;

  /// theme API.
  final OfficeTheme theme;

  /// fontFamily API.
  final String? fontFamily;

  @override
  /// createRenderObject API.
  RenderObject createRenderObject(BuildContext context) {
    return RenderSpeakerNotesBar(
      label: label,
      notes: notes,
      theme: theme,
      fontFamily: fontFamily,
    );
  }

  @override
  /// updateRenderObject API.
  void updateRenderObject(
    BuildContext context,
    RenderSpeakerNotesBar renderObject,
  ) {
    renderObject
      ..label = label
      ..notes = notes
      ..theme = theme
      ..fontFamily = fontFamily;
  }
}

/// Class RenderSpeakerNotesBar.
class RenderSpeakerNotesBar extends RenderBox {
  /// RenderSpeakerNotesBar API.
  RenderSpeakerNotesBar({
    required this._label,
    required this._notes,
    required this._theme,
    this._fontFamily,
  });

  String _label;
  String _notes;
  OfficeTheme _theme;
  String? _fontFamily;

  /// label API.
  set label(String value) {
    if (_label == value) {
      return;
    }
    _label = value;
    markNeedsPaint();
  }

  /// notes API.
  set notes(String value) {
    if (_notes == value) {
      return;
    }
    _notes = value;
    markNeedsPaint();
  }

  /// theme API.
  set theme(OfficeTheme value) {
    if (_theme == value) {
      return;
    }
    _theme = value;
    markNeedsPaint();
  }

  /// fontFamily API.
  set fontFamily(String? value) {
    if (_fontFamily == value) {
      return;
    }
    _fontFamily = value;
    markNeedsPaint();
  }

  @override
  /// performLayout API.
  void performLayout() {
    size = constraints.constrain(Size(constraints.maxWidth, 72));
  }

  @override
  /// paint API.
  void paint(PaintingContext context, Offset offset) {
    final Canvas canvas = context.canvas;
    canvas.drawRect(offset & size, Paint()..color = _theme.chromeFill);
    canvas.drawRect(
      Rect.fromLTWH(offset.dx, offset.dy, size.width, 1),
      Paint()..color = _theme.gridLine,
    );
    final ui.ParagraphBuilder head = ui.ParagraphBuilder(
      ui.ParagraphStyle(fontSize: 10, fontFamily: _fontFamily),
    );
    head.pushStyle(ui.TextStyle(color: _theme.headerText, fontSize: 10));
    head.addText(_label);
    final ui.Paragraph headP = head.build()
      ..layout(ui.ParagraphConstraints(width: size.width - 16));
    canvas.drawParagraph(headP, offset + const Offset(8, 6));
    final ui.ParagraphBuilder body = ui.ParagraphBuilder(
      ui.ParagraphStyle(fontSize: 12, fontFamily: _fontFamily, maxLines: 2),
    );
    body.pushStyle(ui.TextStyle(color: _theme.chromeText, fontSize: 12));
    body.addText(_notes);
    final ui.Paragraph bodyP = body.build()
      ..layout(ui.ParagraphConstraints(width: size.width - 16));
    canvas.drawParagraph(bodyP, offset + const Offset(8, 24));
  }
}

void _stepDocumentFind(OfficeController controller, {required bool forward}) {
  try {
    if (forward) {
      controller.findNext();
    } else {
      controller.findPrevious();
    }
  } on StateError catch (error) {
    // The sheet controller retains the draft and notifies host chrome with
    // lastValidationError. Keyboard navigation must leave that correction path
    // available instead of forwarding an expected validation error to Flutter.
    if (controller is! SheetEditorController ||
        controller.lastValidationError != error.message) {
      rethrow;
    }
  }
}

Map<Type, Action<Intent>> _documentActions(OfficeController controller) {
  return <Type, Action<Intent>>{
    if (controller is WordEditorController)
      OfficeThesaurusIntent: CallbackAction<OfficeThesaurusIntent>(
        onInvoke: (_) {
          controller.requestThesaurus();
          return null;
        },
      ),
    OfficeFindIntent: CallbackAction<OfficeFindIntent>(
      onInvoke: (_) {
        controller.requestFind();
        return null;
      },
    ),
    OfficeReplaceIntent: CallbackAction<OfficeReplaceIntent>(
      onInvoke: (_) {
        controller.requestReplace();
        return null;
      },
    ),
    OfficePrintIntent: CallbackAction<OfficePrintIntent>(
      onInvoke: (_) {
        controller.requestPrint();
        return null;
      },
    ),
    OfficeSpellCheckIntent: CallbackAction<OfficeSpellCheckIntent>(
      onInvoke: (_) {
        controller.requestSpellCheck();
        return null;
      },
    ),
    OfficeFindNextIntent: CallbackAction<OfficeFindNextIntent>(
      onInvoke: (OfficeFindNextIntent i) {
        _stepDocumentFind(controller, forward: i.forward);
        return null;
      },
    ),
  };
}
