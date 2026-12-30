part of 'office_controller.dart';

/// Which surface the slide editor paints.
enum SlideStageKind { slide, layout, master }

/// Presentation controller: slide index, shape selection, transforms.
class SlideEditorController extends OfficeController {
  /// SlideEditorController API.
  SlideEditorController({
    PmlPresentation? presentation,
    super.config,
    this._activeSlide = 0,
  }) : presentation = presentation ?? PmlPresentation();

  /// fromBytes API.
  factory SlideEditorController.fromBytes(
    Uint8List bytes, {
    String? password,
    OfficeSurfaceConfig? config,
  }) {
    final SlideEditorController controller = SlideEditorController(
      config: config,
    );
    controller.loadBytes(bytes, password: password);
    return controller;
  }

  /// presentation API.
  PmlPresentation presentation;
  int _activeSlide;
  var stageKind = SlideStageKind.slide;

  PmlShape? _selected;

  /// Primary selected shape (last clicked). Use [selectedShapes] for the full set.
  PmlShape? get selected => _selected;

  set selected(PmlShape? value) {
    _selected = value;
    if (value == null) {
      selectedShapes.clear();
    } else if (!_containsShape(selectedShapes, value)) {
      selectedShapes
        ..clear()
        ..add(value);
    }
  }

  /// All selected shapes, including group mates treated as one unit.
  final List<PmlShape> selectedShapes = <PmlShape>[];

  /// selectedTableRow API.
  int selectedTableRow = 0;

  /// selectedTableCol API.
  int selectedTableCol = 0;
  int? _selectedAnimationIndex;
  PmlSlideShow? _show;
  String? _textBeforeEdit;
  PmlShape? _textEditShape;
  PmlTableCell? _textEditCell;

  @override
  bool get _hasPendingEdits =>
      textEditor.editing &&
      _textBeforeEdit != null &&
      textEditor.formulaBar != _textBeforeEdit;

  @override
  bool get canUndo => super.canUndo || _hasPendingEdits;

  /// textEditor API.
  late final InlineCellEditor textEditor = InlineCellEditor(
    onCommit: _commitShapeText,
    onChanged: _onShapeTextChanged,
    commitOnNewline: false,
  );

  /// activeSlideIndex API.
  int get activeSlideIndex => _activeSlide;

  /// speakerNotes API.
  String get speakerNotes => slide.notes;

  /// slide API.
  PmlSlide get slide {
    if (presentation.slides.isEmpty) {
      presentation.slides.add(PmlSlide(id: 256));
    }
    return presentation.slides[_activeSlide.clamp(
      0,
      presentation.slides.length - 1,
    )];
  }

  @override
  /// kind API.
  OpcPackageKind get kind => OpcPackageKind.slide;

  /// loadBytes API.
  void loadBytes(Uint8List bytes, {String? password}) {
    _acceptOpenedPresentation(
      SlideDeserializer().read(OfficeRepair.open(bytes, password: password)),
    );
  }

  /// loadBytesAsync API.
  Future<void> loadBytesAsync(
    Uint8List bytes, {
    String? password,
    void Function(OfficeOpenProgress progress)? onProgress,
  }) async {
    final PmlPresentation opened = await OfficeIsolateOpen.presentation(
      bytes,
      password: password,
      onProgress: onProgress,
    );
    _acceptOpenedPresentation(opened);
  }

  void _acceptOpenedPresentation(PmlPresentation opened) {
    presentation = opened;
    _activeSlide = 0;
    selected = null;
    selectedTableRow = 0;
    selectedTableCol = 0;
    _selectedAnimationIndex = null;
    endShow();
    _cancelTextEditSilent();
    _dirty = false;
    notifyListeners();
  }

  /// Publishes an already validated automation result as one undoable edit.
  bool applyAutomationPresentation(
    PmlPresentation updated, {
    required int revision,
  }) {
    if (isDisposed ||
        !config.allowsMutation ||
        isPresenting ||
        textEditor.editing ||
        contentRevision != revision ||
        updated.slides.isEmpty) {
      return false;
    }
    final before = presentation;
    final active = _activeSlide;
    final beforeSelection = selected;
    final beforeSelections = selectedShapes.toList();
    final animation = _selectedAnimationIndex;
    final matchingSlide = updated.slides.indexWhere(
      (slide) => slide.id == before.slides.elementAtOrNull(active)?.id,
    );
    commands.commit(
      _CallbackCommand(
        executeFn: () {
          presentation = updated;
          _activeSlide = matchingSlide < 0
              ? active.clamp(0, updated.slides.length - 1)
              : matchingSlide;
          selected = null;
          _selectedAnimationIndex = null;
        },
        undoFn: () {
          presentation = before;
          _activeSlide = active;
          selected = beforeSelection;
          selectedShapes
            ..clear()
            ..addAll(beforeSelections);
          _selectedAnimationIndex = animation;
        },
      ),
    );
    findSession.clear();
    return true;
  }

  @override
  void commitPendingEdits() => commitTextEdit();

  @override
  void undo() {
    if (!config.enableUndo || !config.allowsMutation) {
      return;
    }
    commitTextEdit();
    super.undo();
  }

  @override
  void redo() {
    if (!config.enableUndo || !config.allowsMutation) {
      return;
    }
    commitTextEdit();
    super.redo();
  }

  @override
  /// saveBytes API.
  Uint8List saveBytes({String? password}) {
    commitPendingEdits();
    final Uint8List bytes = SlideSerializer().writeBytes(
      presentation,
      password: password,
    );
    markClean();
    return bytes;
  }

  @override
  /// saveBytesAsync API.
  Future<Uint8List> saveBytesAsync({String? password}) {
    commitPendingEdits();
    return OfficeIsolateSave.presentation(presentation, password: password);
  }

  /// setActiveSlide API.
  void setActiveSlide(int index) {
    if (textEditor.editing) {
      commitTextEdit();
    }
    _activeSlide = index.clamp(0, presentation.slides.length - 1);
    selected = null;
    _selectedAnimationIndex = null;
    notifyListeners();
  }

  /// reorderSlide API.
  void reorderSlide(int from, int to) {
    if (!config.allowsMutation) {
      return;
    }
    final List<PmlSlide> slides = presentation.slides;
    if (from < 0 ||
        to < 0 ||
        from >= slides.length ||
        to >= slides.length ||
        from == to) {
      return;
    }
    final int active = _activeSlide;
    final PmlSlideReorder move = PmlSections.planReorder(
      presentation,
      from,
      to,
    );
    commands.commit(
      _CallbackCommand(
        executeFn: () {
          move.apply();
          _activeSlide = _indexAfterReorder(active, from, to);
        },
        undoFn: () {
          move.undo();
          _activeSlide = active.clamp(0, slides.length - 1);
        },
      ),
    );
    selected = null;
    _selectedAnimationIndex = null;
    notifyListeners();
  }

  /// Copies [index] so it can be pasted after any other thumbnail.
  void copySlide(int index) {
    if (index < 0 || index >= presentation.slides.length) {
      return;
    }
    final PmlSlide slide = presentation.slides[index];
    OfficeClipboard.instance.writeLocal(
      OfficeClipboardPayload(
        kind: OfficeClipboardKind.slide,
        plain: slide.notes.trim().isEmpty ? 'Slide ${index + 1}' : slide.notes,
        slide: slide.copy(),
      ),
    );
  }

  /// True when the in-app clipboard holds a whole slide.
  bool get canPasteSlide {
    final PmlSlide? slide = OfficeClipboard.instance.local?.slide;
    return config.allowsMutation && slide != null;
  }

  /// Pastes the copied slide after [afterIndex] (or after the active slide).
  void pasteSlide({int? afterIndex}) {
    if (!canPasteSlide) {
      return;
    }
    final PmlSlide? source = OfficeClipboard.instance.local?.slide;
    if (source == null) {
      return;
    }
    insertClonedSlide(source, afterIndex: afterIndex ?? activeSlideIndex);
  }

  /// Duplicates [index] immediately after itself.
  void duplicateSlide(int index) {
    if (!config.allowsMutation) {
      return;
    }
    if (index < 0 || index >= presentation.slides.length) {
      return;
    }
    insertClonedSlide(presentation.slides[index], afterIndex: index);
  }

  /// insertClonedSlide API.
  void insertClonedSlide(PmlSlide source, {required int afterIndex}) {
    if (!config.allowsMutation) {
      return;
    }
    _insertSlide(source.copy(id: _allocateSlideId()), afterIndex + 1);
  }

  /// Puts a new slide with [shapes] behind the active one, and shows it.
  void addSlide({List<PmlShape>? shapes}) {
    if (!config.allowsMutation) return;
    _insertSlide(
      PmlSlide(id: _allocateSlideId(), shapes: shapes),
      _activeSlide + 1,
    );
  }

  /// Deletes a slide. The last one of a presentation stays.
  void deleteSlide(int index) {
    if (!config.allowsMutation ||
        presentation.slides.length < 2 ||
        index < 0 ||
        index >= presentation.slides.length) {
      return;
    }
    _commitSlides(
      () => PmlSections.removeSlide(presentation, index),
      active: _activeSlide > index
          ? _activeSlide - 1
          : math.min(_activeSlide, presentation.slides.length - 2),
    );
  }

  void _insertSlide(PmlSlide slide, int index) {
    final at = index.clamp(0, presentation.slides.length);
    _commitSlides(
      () => PmlSections.insertSlide(presentation, at, slide),
      active: at,
    );
  }

  /// Changes which slides there are as one step that can be undone. [active] is
  /// the slide to show afterwards.
  void _commitSlides(void Function() change, {required int active}) {
    commitPendingEdits();
    final deck = presentation;
    ({List<PmlSlide> slides, List<int> starts}) capture() => (
      slides: [...deck.slides],
      starts: [for (final section in deck.sections) section.startIndex],
    );
    void restore(({List<PmlSlide> slides, List<int> starts}) state) {
      deck.slides
        ..clear()
        ..addAll(state.slides);
      for (final (index, start) in state.starts.indexed) {
        deck.sections.elementAtOrNull(index)?.startIndex = start;
      }
    }

    void show(int index) {
      _activeSlide = index.clamp(0, deck.slides.length - 1);
      selected = null;
      _selectedAnimationIndex = null;
    }

    final before = capture();
    final previous = _activeSlide;
    ({List<PmlSlide> slides, List<int> starts})? after;
    commands.commit(
      _CallbackCommand(
        executeFn: () {
          if (after case final after?) {
            restore(after);
          } else {
            change();
            after = capture();
          }
          show(active);
        },
        undoFn: () {
          restore(before);
          show(previous);
        },
      ),
    );
    notifyListeners();
  }

  /// Adds [shape] to the active slide and selects it. It gets a number of its
  /// own there.
  void addShape(PmlShape shape) {
    if (!config.allowsMutation) return;
    commitPendingEdits();
    final target = slide;
    if (shape.id < 2 || target.shapes.any((other) => other.id == shape.id)) {
      shape.id = _nextSlideShapeId();
    }
    commands.commit(
      _CallbackCommand(
        executeFn: () {
          target.shapes.add(shape);
          _showSlide(target);
          selectShape(shape);
        },
        undoFn: () {
          target.shapes.remove(shape);
          _showSlide(target);
          if (identical(selected, shape)) selectShape(null);
        },
      ),
    );
    notifyListeners();
  }

  void _showSlide(PmlSlide target) {
    final index = presentation.slides.indexOf(target);
    if (index >= 0) _activeSlide = index;
  }

  int _allocateSlideId() {
    var maxId = 255;
    for (final PmlSlide slide in presentation.slides) {
      if (slide.id > maxId) {
        maxId = slide.id;
      }
    }
    return maxId + 1;
  }

  /// setSlideHidden API.
  void setSlideHidden(int index, bool hidden) {
    if (!config.allowsMutation) {
      return;
    }
    if (index < 0 || index >= presentation.slides.length) {
      return;
    }
    final PmlSlide target = presentation.slides[index];
    if (target.hidden == hidden) {
      return;
    }
    commands.commit(
      _CallbackCommand(
        executeFn: () => target.hidden = hidden,
        undoFn: () => target.hidden = !hidden,
      ),
    );
    notifyListeners();
  }

  /// toggleSlideHidden API.
  void toggleSlideHidden(int index) {
    if (index < 0 || index >= presentation.slides.length) {
      return;
    }
    setSlideHidden(index, !presentation.slides[index].hidden);
  }

  static int _indexAfterReorder(int active, int from, int to) {
    if (active == from) {
      return to;
    }
    if (from < to && active > from && active <= to) {
      return active - 1;
    }
    if (from > to && active >= to && active < from) {
      return active + 1;
    }
    return active;
  }

  /// isPlayingMotion API.
  bool get isPlayingMotion => _show?.presenting == true;

  /// isPreviewing API.
  bool get isPreviewing =>
      _show?.presenting == true && (_show?.isPreview ?? false);

  /// isPresenting API.
  bool get isPresenting =>
      _show?.presenting == true && !(_show?.isPreview ?? false);

  /// slideShow API.
  PmlSlideShow? get slideShow => _show;

  PmlShape? _restoreSelected;
  int? _restoreAnimationIndex;

  /// motionFrame API.
  final ValueNotifier<int> motionFrame = ValueNotifier<int>(0);

  /// showSamples API.
  Map<int, PmlAnimSample> get showSamples {
    final PmlSlideShow? show = _show;
    if (show == null || !show.presenting) {
      return const <int, PmlAnimSample>{};
    }
    return <int, PmlAnimSample>{
      for (final PmlShape shape in show.currentSlide.shapes)
        shape.id: show.sample(shape.id),
    };
  }

  /// selectedAnimationIndex API.
  int? get selectedAnimationIndex {
    final int? index = _selectedAnimationIndex;
    if (index == null || index < 0 || index >= slide.animations.length) {
      return null;
    }
    return index;
  }

  /// selectedAnimation API.
  PmlShapeAnimation? get selectedAnimation {
    final int? index = selectedAnimationIndex;
    if (index == null) {
      return null;
    }
    return slide.animations[index];
  }

  /// startShow API.
  void startShow({int? from, bool withTransition = false}) {
    _beginShow(from: from, withTransition: withTransition);
  }

  /// previewTransition API.
  void previewTransition() {
    if (slide.transition.isNone) {
      return;
    }
    _beginShow(
      from: _activeSlide,
      withTransition: true,
      previewOnly: true,
      endAfterTransition: true,
    );
  }

  /// previewAnimations API.
  void previewAnimations() {
    if (slide.animations.isEmpty) {
      return;
    }
    _beginShow(
      from: _activeSlide,
      withTransition: false,
      previewOnly: true,
      autoPlayClicks: true,
    );
  }

  /// previewAnimationAt API.
  void previewAnimationAt(int index) {
    if (index < 0 || index >= slide.animations.length) {
      return;
    }
    _beginShow(
      from: _activeSlide,
      withTransition: false,
      previewOnly: true,
      autoPlayClicks: true,
      onlyAnimationIndex: index,
    );
  }

  void _beginShow({
    int? from,
    bool withTransition = false,
    bool previewOnly = false,
    bool endAfterTransition = false,
    bool autoPlayClicks = false,
    int? onlyAnimationIndex,
  }) {
    if (textEditor.editing) {
      commitTextEdit();
    }
    _show?.stop();
    _show = null;
    if (previewOnly) {
      _restoreSelected = selected;
      _restoreAnimationIndex = _selectedAnimationIndex;
    } else {
      _restoreSelected = null;
      _restoreAnimationIndex = null;
    }
    final int last = presentation.slides.isEmpty
        ? 0
        : presentation.slides.length - 1;
    final int index = (from ?? _activeSlide).clamp(0, last);
    _show = PmlSlideShow(presentation)
      ..start(
        from: index,
        withTransition: withTransition,
        previewOnly: previewOnly,
        endAfterTransition: endAfterTransition,
        autoPlayClicks: autoPlayClicks,
        onlyAnimationIndex: onlyAnimationIndex,
      );
    _activeSlide = _show!.slideIndex;
    if (!previewOnly) {
      selected = null;
      startPresenter();
    }
    notifyListeners();
  }

  /// endShow API.
  void endShow() {
    stopPresenter();
    if (_show == null) {
      return;
    }
    if (_show!.presenting || _show!.finished) {
      _activeSlide = _show!.slideIndex;
    }
    _show!.stop();
    _show = null;
    if (_restoreSelected != null) {
      selected = _restoreSelected;
      _selectedAnimationIndex = _restoreAnimationIndex;
    }
    _restoreSelected = null;
    _restoreAnimationIndex = null;
    notifyListeners();
  }

  /// showNext API.
  void showNext() {
    final PmlSlideShow? show = _show;
    if (show == null) {
      return;
    }
    show.next();
    _activeSlide = show.slideIndex;
    if (show.finished) {
      endShow();
      return;
    }
    notifyListeners();
  }

  /// showPrevious API.
  void showPrevious() {
    final PmlSlideShow? show = _show;
    if (show == null) {
      return;
    }
    show.previous();
    _activeSlide = show.slideIndex;
    notifyListeners();
  }

  /// tickShow API.
  void tickShow(int milliseconds) {
    final PmlSlideShow? show = _show;
    if (show == null || !show.presenting) {
      return;
    }
    final int slideBefore = show.slideIndex;
    show.elapse(milliseconds);
    _activeSlide = show.slideIndex;
    if (show.finished) {
      endShow();
      return;
    }
    if (show.slideIndex != slideBefore) {
      notifyListeners();
      return;
    }
    motionFrame.value++;
  }

  /// setSlideTransition API.
  void setSlideTransition(
    PmlSlideTransition transition, {
    bool applyToAll = false,
    bool preview = true,
  }) {
    if (applyToAll) {
      for (final PmlSlide s in presentation.slides) {
        s.transition = transition;
      }
    } else {
      slide.transition = transition;
    }
    if (preview && !transition.isNone) {
      previewTransition();
      return;
    }
    notifyListeners();
  }

  /// addShapeAnimation API.
  void addShapeAnimation(
    PmlAnimPreset preset, {
    PmlAnimTrigger trigger = PmlAnimTrigger.onClick,
    PmlTransitionDir direction = PmlTransitionDir.left,
    int durationMs = 500,
  }) {
    final PmlShape? shape = selected;
    if (shape == null) {
      return;
    }
    slide.animations.add(
      PmlShapeAnimation(
        shapeId: shape.id,
        preset: preset,
        trigger: trigger,
        direction: direction,
        durationMs: durationMs,
        order: slide.animations.length,
      ),
    );
    _selectedAnimationIndex = slide.animations.length - 1;
    previewAnimationAt(_selectedAnimationIndex!);
  }

  /// selectAnimation API.
  void selectAnimation(int? index) {
    if (index == null || index < 0 || index >= slide.animations.length) {
      _selectedAnimationIndex = null;
      notifyListeners();
      return;
    }
    _selectedAnimationIndex = index;
    final int shapeId = slide.animations[index].shapeId;
    for (final PmlShape shape in slide.shapes) {
      if (shape.id == shapeId) {
        selected = shape;
        break;
      }
    }
    notifyListeners();
    previewAnimationAt(index);
  }

  /// updateShapeAnimation API.
  void updateShapeAnimation(
    int index, {
    PmlAnimTrigger? trigger,
    PmlTransitionDir? direction,
    int? durationMs,
    int? delayMs,
  }) {
    if (index < 0 || index >= slide.animations.length) {
      return;
    }
    final PmlShapeAnimation anim = slide.animations[index];
    if (trigger != null) {
      anim.trigger = trigger;
    }
    if (direction != null) {
      anim.direction = direction;
    }
    if (durationMs != null) {
      anim.durationMs = durationMs;
    }
    if (delayMs != null) {
      anim.delayMs = delayMs;
    }
    notifyListeners();
  }

  /// removeShapeAnimation API.
  void removeShapeAnimation(int index) {
    if (index < 0 || index >= slide.animations.length) {
      return;
    }
    slide.animations.removeAt(index);
    for (int i = 0; i < slide.animations.length; i++) {
      slide.animations[i].order = i;
    }
    if (_selectedAnimationIndex != null) {
      if (_selectedAnimationIndex == index) {
        _selectedAnimationIndex = slide.animations.isEmpty
            ? null
            : index.clamp(0, slide.animations.length - 1);
      } else if (_selectedAnimationIndex! > index) {
        _selectedAnimationIndex = _selectedAnimationIndex! - 1;
      }
    }
    notifyListeners();
  }

  /// moveShapeAnimation API.
  void moveShapeAnimation(int index, int delta) {
    final int next = (index + delta).clamp(0, slide.animations.length - 1);
    if (next == index) {
      return;
    }
    final PmlShapeAnimation item = slide.animations.removeAt(index);
    slide.animations.insert(next, item);
    for (int i = 0; i < slide.animations.length; i++) {
      slide.animations[i].order = i;
    }
    notifyListeners();
  }

  /// setAnimationTrigger API.
  void setAnimationTrigger(int index, PmlAnimTrigger trigger) {
    if (index < 0 || index >= slide.animations.length) {
      return;
    }
    slide.animations[index].trigger = trigger;
    notifyListeners();
  }

  static bool _containsShape(List<PmlShape> list, PmlShape shape) {
    for (final PmlShape item in list) {
      if (identical(item, shape)) {
        return true;
      }
    }
    return false;
  }

  void _addUniqueShape(List<PmlShape> list, PmlShape shape) {
    if (!_containsShape(list, shape)) {
      list.add(shape);
    }
  }

  List<PmlShape> _matesOf(PmlShape shape) {
    return PmlArrange.mates(slide.shapes, shape);
  }

  List<PmlShape> _selectionWithMates({PmlShape? extra}) {
    final List<PmlShape> out = <PmlShape>[];
    final List<PmlShape> seeds = selectedShapes.isNotEmpty
        ? selectedShapes
        : (selected == null ? <PmlShape>[] : <PmlShape>[selected!]);
    for (final PmlShape seed in seeds) {
      for (final PmlShape mate in _matesOf(seed)) {
        _addUniqueShape(out, mate);
      }
    }
    if (extra != null) {
      for (final PmlShape mate in _matesOf(extra)) {
        _addUniqueShape(out, mate);
      }
    }
    return out;
  }

  void _adoptSelection(List<PmlShape> shapes, {PmlShape? primary}) {
    selectedShapes
      ..clear()
      ..addAll(shapes);
    _selected =
        primary ?? (selectedShapes.isEmpty ? null : selectedShapes.last);
  }

  /// selectShape API.
  void selectShape(PmlShape? shape, {bool additive = false}) {
    if (!config.allowsSelection) {
      selected = null;
      notifyListeners();
      return;
    }
    if (textEditor.editing && !identical(selected, shape)) {
      commitTextEdit();
    }
    if (!identical(selected, shape)) {
      selectedTableRow = 0;
      selectedTableCol = 0;
    }
    if (shape == null) {
      selected = null;
      notifyListeners();
      return;
    }
    final List<PmlShape> mates = _matesOf(shape);
    if (additive) {
      final bool allIn = mates.every(
        (PmlShape mate) => _containsShape(selectedShapes, mate),
      );
      if (allIn) {
        selectedShapes.removeWhere(
          (PmlShape item) => _containsShape(mates, item),
        );
        _selected = selectedShapes.isEmpty ? null : selectedShapes.last;
      } else {
        for (final PmlShape mate in mates) {
          _addUniqueShape(selectedShapes, mate);
        }
        _selected = shape;
      }
    } else if (_containsShape(selectedShapes, shape) &&
        selectedShapes.length > 1) {
      _selected = shape;
    } else {
      _adoptSelection(mates, primary: shape);
    }
    notifyListeners();
  }

  /// selectTableCell API.
  void selectTableCell(PmlShape shape, int row, int col) {
    if (!config.allowsSelection) {
      return;
    }
    if (textEditor.editing &&
        (!identical(selected, shape) ||
            selectedTableRow != row ||
            selectedTableCol != col)) {
      commitTextEdit();
    }
    selectShape(shape);
    final PmlTable? table = shape.table;
    if (table != null && table.rowCount > 0 && table.colCount > 0) {
      selectedTableRow = row.clamp(0, table.rowCount - 1);
      selectedTableCol = col.clamp(0, table.colCount - 1);
    }
    notifyListeners();
  }

  /// selectedTable API.
  PmlTable? get selectedTable => selected?.table;

  int _nextSlideShapeId() {
    return slide.shapes.fold<int>(
          2,
          (int max, PmlShape s) => s.id > max ? s.id : max,
        ) +
        1;
  }

  /// insertTable API.
  void insertTable({int rows = 3, int cols = 3, bool arabic = false}) {
    if (!config.allowsMutation) {
      return;
    }
    final PmlShape shape = PmlShape(
      id: _nextSlideShapeId(),
      name: 'Table',
      fillColor: '',
      table: PmlTable.grid(
        rows: rows,
        cols: cols,
        header: true,
        arabic: arabic,
      ),
      transform: const PmlTransform(
        x: 600000,
        y: 1100000,
        cx: 7900000,
        cy: 2800000,
      ),
    );
    commands.commit(
      _CallbackCommand(
        executeFn: () {
          slide.shapes.add(shape);
          selected = shape;
          selectedTableRow = 0;
          selectedTableCol = 0;
        },
        undoFn: () {
          slide.shapes.remove(shape);
          if (identical(selected, shape)) {
            selected = null;
          }
        },
      ),
    );
    notifyListeners();
  }

  /// insertSelectedTableRow API.
  void insertSelectedTableRow({required bool after}) {
    final PmlTable? table = selectedTable;
    if (table == null || !config.allowsMutation) {
      return;
    }
    final int index = (after ? selectedTableRow + 1 : selectedTableRow).clamp(
      0,
      table.rowCount,
    );
    final int cols = table.colCount < 1 ? 1 : table.colCount;
    final List<PmlTableCell> row = <PmlTableCell>[
      for (int c = 0; c < cols; c++)
        PmlTableCell(fillColor: 'FFFFFF', textColor: '1A1A1A'),
    ];
    final int prevRow = selectedTableRow;
    commands.commit(
      _CallbackCommand(
        executeFn: () {
          table.rows.insert(index, row);
          selectedTableRow = index.clamp(0, table.rowCount - 1);
        },
        undoFn: () {
          table.rows.remove(row);
          selectedTableRow = prevRow.clamp(0, table.rowCount - 1);
        },
      ),
    );
    notifyListeners();
  }

  /// insertSelectedTableColumn API.
  void insertSelectedTableColumn({required bool after}) {
    final PmlTable? table = selectedTable;
    if (table == null || !config.allowsMutation) {
      return;
    }
    final int index = (after ? selectedTableCol + 1 : selectedTableCol).clamp(
      0,
      table.colCount,
    );
    final int prevCol = selectedTableCol;
    final List<PmlTableCell> added = <PmlTableCell>[];
    commands.commit(
      _CallbackCommand(
        executeFn: () {
          added.clear();
          for (final List<PmlTableCell> row in table.rows) {
            final PmlTableCell cell = PmlTableCell(
              fillColor: 'FFFFFF',
              textColor: '1A1A1A',
            );
            final int at = index.clamp(0, row.length);
            row.insert(at, cell);
            added.add(cell);
          }
          selectedTableCol = index;
        },
        undoFn: () {
          for (int i = 0; i < table.rows.length && i < added.length; i++) {
            table.rows[i].remove(added[i]);
          }
          selectedTableCol = prevCol.clamp(0, table.colCount - 1);
        },
      ),
    );
    notifyListeners();
  }

  /// deleteSelectedTableRow API.
  void deleteSelectedTableRow() {
    final PmlTable? table = selectedTable;
    if (table == null || table.rowCount <= 1 || !config.allowsMutation) {
      return;
    }
    final int index = selectedTableRow.clamp(0, table.rowCount - 1);
    final List<PmlTableCell> row = table.rows[index];
    commands.commit(
      _CallbackCommand(
        executeFn: () {
          table.rows.remove(row);
          selectedTableRow = index.clamp(0, table.rowCount - 1);
        },
        undoFn: () {
          table.rows.insert(index.clamp(0, table.rows.length), row);
          selectedTableRow = index;
        },
      ),
    );
    notifyListeners();
  }

  /// deleteSelectedTableColumn API.
  void deleteSelectedTableColumn() {
    final PmlTable? table = selectedTable;
    if (table == null || table.colCount <= 1 || !config.allowsMutation) {
      return;
    }
    final int index = selectedTableCol.clamp(0, table.colCount - 1);
    final List<PmlTableCell?> removed = <PmlTableCell?>[
      for (final List<PmlTableCell> row in table.rows)
        index < row.length ? row[index] : null,
    ];
    commands.commit(
      _CallbackCommand(
        executeFn: () {
          for (final List<PmlTableCell> row in table.rows) {
            if (index < row.length) {
              row.removeAt(index);
            }
          }
          selectedTableCol = index.clamp(0, table.colCount - 1);
        },
        undoFn: () {
          for (int i = 0; i < table.rows.length; i++) {
            final PmlTableCell? cell = i < removed.length ? removed[i] : null;
            if (cell != null) {
              table.rows[i].insert(index.clamp(0, table.rows[i].length), cell);
            }
          }
          selectedTableCol = index;
        },
      ),
    );
    notifyListeners();
  }

  /// moveSelectedTableCell API.
  void moveSelectedTableCell({required bool forward}) {
    final PmlTable? table = selectedTable;
    if (table == null || table.rowCount == 0 || table.colCount == 0) {
      return;
    }
    if (textEditor.editing) {
      commitTextEdit();
    }
    var row = selectedTableRow;
    var col = selectedTableCol;
    if (forward) {
      col++;
      if (col >= table.colCount) {
        col = 0;
        row++;
        if (row >= table.rowCount) {
          insertSelectedTableRow(after: true);
          row = table.rowCount - 1;
        }
      }
    } else {
      col--;
      if (col < 0) {
        col = table.colCount - 1;
        row--;
        if (row < 0) {
          row = 0;
          col = 0;
        }
      }
    }
    selectedTableRow = row.clamp(0, table.rowCount - 1);
    selectedTableCol = col.clamp(0, table.colCount - 1);
    beginTextEdit();
  }

  /// editingText API.
  bool get editingText => textEditor.editing;

  /// beginTextEdit API.
  void beginTextEdit({String? initial, bool replace = false, int? caret}) {
    final PmlShape? shape = selected;
    if (shape == null || shape.visual != null || !config.allowsMutation) {
      return;
    }
    commitTextEdit();
    _textEditShape = shape;
    if (shape.table != null) {
      final PmlTableCell cell = shape.table!.cellAt(
        selectedTableRow,
        selectedTableCol,
      );
      _textEditCell = cell;
      _textBeforeEdit = cell.text;
      final String seed = initial ?? (replace ? '' : cell.text);
      textEditor.begin(seed, caret: caret, multiline: true);
      notifyListeners();
      return;
    }
    _textBeforeEdit = shape.text;
    final String seed = initial ?? (replace ? '' : shape.text);
    textEditor.begin(seed, caret: caret, multiline: true);
    notifyListeners();
  }

  @override
  /// selectAll API.
  void selectAll() {
    if (!config.allowsSelection) {
      return;
    }
    if (textEditor.editing) {
      textEditor.selectAll();
      notifyListeners();
      return;
    }
    if (slide.shapes.isEmpty) {
      selected = null;
    } else {
      _adoptSelection(List<PmlShape>.from(slide.shapes));
    }
    notifyListeners();
  }

  @override
  /// canCopy API.
  bool get canCopy => selected != null || textEditor.editing;

  @override
  /// copyToClipboard API.
  Future<void> copyToClipboard() async {
    final OfficeClipboardPayload payload = _captureSlideClipboard();
    if (payload.isEmpty) {
      return;
    }
    await OfficeClipboard.instance.write(payload);
  }

  @override
  /// cutToClipboard API.
  Future<void> cutToClipboard() async {
    if (!canCut) {
      return;
    }
    await copyToClipboard();
    if (textEditor.editing) {
      _replaceSlideEditorSelection('');
      return;
    }
    deleteSelectedShape();
  }

  @override
  /// pasteFromClipboard API.
  Future<void> pasteFromClipboard({
    OfficePasteMode mode = OfficePasteMode.keepSource,
  }) async {
    if (!canPaste) {
      return;
    }
    final OfficeClipboardPayload payload = await OfficeClipboard.instance
        .read();
    if (payload.isEmpty) {
      return;
    }
    if (payload.slide != null && mode != OfficePasteMode.keepTextOnly) {
      pasteSlide(afterIndex: activeSlideIndex);
      return;
    }
    if (textEditor.editing) {
      _replaceSlideEditorSelection(payload.plain);
      return;
    }
    if (mode != OfficePasteMode.keepTextOnly && payload.shape != null) {
      _pasteSlideShape(payload.shape!);
      return;
    }
    if (mode != OfficePasteMode.keepTextOnly && payload.visual != null) {
      _pasteSlideVisual(payload.visual!);
      return;
    }
    if (selected != null && selected!.visual == null) {
      final PmlShape shape = selected!;
      if (mode == OfficePasteMode.keepTextOnly ||
          !payload.plain.contains('\n')) {
        updateSelected(text: payload.plain);
        return;
      }
      shape.text = payload.plain;
      notifyListeners();
      return;
    }
    if (payload.plain.isEmpty) {
      return;
    }
    _pasteSlideTextBox(payload.plain);
  }

  OfficeClipboardPayload _captureSlideClipboard() {
    if (textEditor.editing) {
      final String text = textEditor.hasSelection
          ? textEditor.formulaBar.substring(
              textEditor.selectionStart,
              textEditor.selectionEnd,
            )
          : textEditor.formulaBar;
      return OfficeClipboardPayload.fromPlain(text);
    }
    final PmlShape? shape = selected;
    if (shape == null) {
      return OfficeClipboardPayload.empty();
    }
    return OfficeClipboardPayload(
      kind: OfficeClipboardKind.shape,
      plain: shape.text,
      shape: cloneClipboardShape(shape, nudgeEmu: 0),
      visual: shape.visual?.copy(),
    );
  }

  @override
  String? get textBeforeCaret {
    if (!config.allowsMutation) return null;
    if (textEditor.editing) return textEditor.textBeforeCaret;
    return selected == null || selected!.visual != null ? null : '';
  }

  @override
  void typeText(String text, {int delete = 0}) {
    if (textBeforeCaret == null) return;
    if (textEditor.editing) {
      textEditor.type(text, delete: delete);
    } else if (text.isNotEmpty) {
      beginTextEdit(initial: text, replace: true);
    }
  }

  void _replaceSlideEditorSelection(String insert) {
    textEditor.replaceRange(
      textEditor.selectionStart,
      textEditor.selectionEnd,
      insert,
    );
  }

  void _pasteSlideShape(PmlShape source) {
    final int nextId =
        slide.shapes.fold<int>(
          2,
          (int max, PmlShape s) => s.id > max ? s.id : max,
        ) +
        1;
    final PmlShape clone = cloneClipboardShape(source, id: nextId);
    commands.commit(
      _CallbackCommand(
        executeFn: () {
          slide.shapes.add(clone);
          selected = clone;
        },
        undoFn: () {
          slide.shapes.remove(clone);
          if (identical(selected, clone)) {
            selected = source;
          }
        },
      ),
    );
    notifyListeners();
  }

  void _pasteSlideVisual(OfficeVisual visual) {
    final int nextId =
        slide.shapes.fold<int>(
          2,
          (int max, PmlShape s) => s.id > max ? s.id : max,
        ) +
        1;
    final PmlShape shape = PmlShape(
      id: nextId,
      name: visual.title,
      transform: const PmlTransform(
        x: 1270000,
        y: 762000,
        cx: 4572000,
        cy: 2286000,
      ),
      visual: visual.copy(),
    );
    commands.commit(
      _CallbackCommand(
        executeFn: () {
          slide.shapes.add(shape);
          selected = shape;
        },
        undoFn: () {
          slide.shapes.remove(shape);
          if (identical(selected, shape)) {
            selected = null;
          }
        },
      ),
    );
    notifyListeners();
  }

  void _pasteSlideTextBox(String text) {
    final int nextId =
        slide.shapes.fold<int>(
          2,
          (int max, PmlShape s) => s.id > max ? s.id : max,
        ) +
        1;
    final PmlShape shape = PmlShape(
      id: nextId,
      name: 'Text',
      transform: const PmlTransform(
        x: 1270000,
        y: 1270000,
        cx: 4572000,
        cy: 1270000,
      ),
      text: text,
      fillColor: '4472C4',
    );
    commands.commit(
      _CallbackCommand(
        executeFn: () {
          slide.shapes.add(shape);
          selected = shape;
        },
        undoFn: () {
          slide.shapes.remove(shape);
          if (identical(selected, shape)) {
            selected = null;
          }
        },
      ),
    );
    notifyListeners();
  }

  /// commitTextEdit API.
  void commitTextEdit() {
    if (!textEditor.editing) {
      return;
    }
    textEditor.end();
  }

  /// cancelTextEdit API.
  void cancelTextEdit() {
    if (!textEditor.editing) {
      return;
    }
    final PmlShape? shape = _textEditShape;
    final PmlTableCell? cell = _textEditCell;
    final String? before = _textBeforeEdit;
    if (shape != null && before != null) {
      if (_hasPendingEdits || (cell?.text ?? shape.text) != before) {
        _contentRevision++;
      }
      if (cell != null) {
        cell.text = before;
      } else {
        shape.text = before;
      }
    }
    _cancelTextEditSilent();
    notifyListeners();
  }

  /// placeTextCaret API.
  void placeTextCaret(int index, {bool extend = false}) {
    if (!textEditor.editing) {
      return;
    }
    textEditor.setCaret(index, extend: extend);
    notifyListeners();
  }

  /// selectTextWordAt API.
  void selectTextWordAt(int index) {
    if (!textEditor.editing) {
      return;
    }
    textEditor.selectWord(index);
    notifyListeners();
  }

  /// selectTextParagraphAt API.
  void selectTextParagraphAt(int index) {
    if (!textEditor.editing) {
      return;
    }
    textEditor.selectParagraph(index);
    notifyListeners();
  }

  /// moveTextCaret API.
  void moveTextCaret(int delta, {bool extend = false}) {
    if (!textEditor.editing) {
      return;
    }
    textEditor.moveCaret(delta, extend: extend);
  }

  /// deleteSelectedShape API.
  void deleteSelectedShape() {
    if (textEditor.editing) {
      return;
    }
    if (!config.allowsMutation) {
      return;
    }
    final List<PmlShape> targets = _selectionWithMates();
    if (targets.isEmpty) {
      return;
    }
    final List<PmlShape> shapes = slide.shapes;
    final List<({int index, PmlShape shape})> removed =
        <({int index, PmlShape shape})>[
          for (final PmlShape shape in targets)
            if (shapes.contains(shape))
              (index: shapes.indexOf(shape), shape: shape),
        ]..sort(
          (({int index, PmlShape shape}) a, ({int index, PmlShape shape}) b) =>
              a.index.compareTo(b.index),
        );
    if (removed.isEmpty) {
      return;
    }
    final List<PmlShapeAnimation> anims = <PmlShapeAnimation>[
      for (final PmlShapeAnimation animation in slide.animations)
        if (targets.any((PmlShape s) => s.id == animation.shapeId)) animation,
    ];
    commands.commit(
      _CallbackCommand(
        executeFn: () {
          for (int i = removed.length - 1; i >= 0; i--) {
            shapes.remove(removed[i].shape);
          }
          slide.animations.removeWhere(
            (PmlShapeAnimation a) =>
                targets.any((PmlShape s) => s.id == a.shapeId),
          );
          selected = null;
          _selectedAnimationIndex = null;
        },
        undoFn: () {
          for (final ({int index, PmlShape shape}) item in removed) {
            if (!shapes.contains(item.shape)) {
              shapes.insert(item.index.clamp(0, shapes.length), item.shape);
            }
          }
          for (final PmlShapeAnimation animation in anims) {
            if (!slide.animations.contains(animation)) {
              slide.animations.add(animation);
            }
          }
          _adoptSelection(targets);
        },
      ),
    );
    notifyListeners();
  }

  void _onShapeTextChanged() {
    final PmlShape? shape = _textEditShape;
    if (shape != null && textEditor.editing) {
      final PmlTableCell? cell = _textEditCell;
      final String text = textEditor.formulaBar;
      if ((cell?.text ?? shape.text) != text) {
        if (cell != null) {
          cell.text = text;
        } else {
          shape.text = text;
        }
        _contentRevision++;
      }
    }
    notifyListeners();
  }

  void _commitShapeText(String text) {
    final PmlShape? shape = _textEditShape;
    final PmlTableCell? cell = _textEditCell;
    final String prev = _textBeforeEdit ?? text;
    _clearShapeTextTracking();
    textEditor.editing = false;
    if (shape == null) {
      return;
    }
    if (cell != null) {
      cell.text = text;
      if (prev == text) {
        notifyListeners();
        return;
      }
      commands.commit(
        _CallbackCommand(
          executeFn: () => cell.text = text,
          undoFn: () => cell.text = prev,
        ),
      );
      notifyListeners();
      return;
    }
    shape.text = text;
    if (prev == text) {
      notifyListeners();
      return;
    }
    commands.commit(
      _CallbackCommand(
        executeFn: () => shape.text = text,
        undoFn: () => shape.text = prev,
      ),
    );
    notifyListeners();
  }

  void _cancelTextEditSilent() {
    if (textEditor.editing) {
      textEditor.editing = false;
      textEditor.bridge.detach();
    }
    _clearShapeTextTracking();
  }

  void _clearShapeTextTracking() {
    _textBeforeEdit = null;
    _textEditShape = null;
    _textEditCell = null;
  }

  /// nudgeSelected API.
  void nudgeSelected(int dxEmu, int dyEmu) {
    if (!config.allowsMutation) {
      return;
    }
    final List<PmlShape> targets = _selectionWithMates();
    if (targets.isEmpty) {
      return;
    }
    final Map<PmlShape, PmlTransform> next = <PmlShape, PmlTransform>{
      for (final PmlShape shape in targets)
        shape: shape.transform.copyWith(
          x: shape.transform.x + dxEmu,
          y: shape.transform.y + dyEmu,
          cx: shape.transform.cx,
          cy: shape.transform.cy,
          rot: shape.transform.rot,
          flipH: shape.transform.flipH,
          flipV: shape.transform.flipV,
        ),
    };
    applyTransforms(next);
  }

  /// updateSelected API.
  void updateSelected({
    String? text,
    String? fillColor,
    double? fontSizePt,
    bool? bold,
  }) {
    final PmlShape? shape = selected;
    if (shape == null || !config.allowsMutation) {
      return;
    }
    final String prevText = shape.text;
    final String prevFill = shape.fillColor;
    final double prevSize = shape.fontSizePt;
    final previousBold = shape.textBold;
    commands.commit(
      _CallbackCommand(
        executeFn: () {
          if (text != null) {
            shape.text = text;
          }
          if (fillColor != null) {
            shape.fillColor = fillColor;
          }
          if (bold != null) shape.textBold = bold;
          if (fontSizePt != null) {
            shape.fontSizePt = fontSizePt;
          }
        },
        undoFn: () {
          shape.text = prevText;
          shape.fillColor = prevFill;
          shape.fontSizePt = prevSize;
          shape.textBold = previousBold;
        },
      ),
    );
    notifyListeners();
  }

  /// setSelectedTextDirection API.
  void setSelectedTextDirection({required bool rtl}) {
    final PmlShape? shape = selected;
    if (shape == null || shape.visual != null || !config.allowsMutation) {
      return;
    }
    final bool? prevRtl = shape.rightToLeft;
    final PmlTextAlign prevAlign = shape.textAlign;
    commands.commit(
      _CallbackCommand(
        executeFn: () {
          shape.rightToLeft = rtl;
          shape.textAlign = rtl ? PmlTextAlign.right : PmlTextAlign.left;
        },
        undoFn: () {
          shape.rightToLeft = prevRtl;
          shape.textAlign = prevAlign;
        },
      ),
    );
    notifyListeners();
  }

  /// setSelectedTextAlign API.
  void setSelectedTextAlign(PmlTextAlign align) {
    final PmlShape? shape = selected;
    if (shape == null || shape.visual != null || !config.allowsMutation) {
      return;
    }
    final PmlTextAlign prev = shape.textAlign;
    commands.commit(
      _CallbackCommand(
        executeFn: () => shape.textAlign = align,
        undoFn: () => shape.textAlign = prev,
      ),
    );
    notifyListeners();
  }

  /// mutateSelectedShapeVisual API.
  void mutateSelectedShapeVisual(void Function(OfficeVisual visual) edit) {
    final OfficeVisual? visual = selected?.visual;
    if (visual == null || !config.allowsMutation) {
      return;
    }
    final OfficeVisual before = visual.copy();
    edit(visual);
    if (visual.isChart) NativeCharts.refresh(visual);
    final OfficeVisual after = visual.copy();
    commands.commit(
      _CallbackCommand(
        executeFn: () => visual.restoreFrom(after),
        undoFn: () => visual.restoreFrom(before),
      ),
    );
    notifyListeners();
  }

  /// reorderSelected API.
  void reorderSelected({required bool forward}) {
    final PmlShape? shape = selected;
    if (shape == null || !config.allowsMutation) {
      return;
    }
    final List<PmlShape> shapes = slide.shapes;
    final int index = shapes.indexOf(shape);
    if (index < 0) {
      return;
    }
    final int next = forward ? index + 1 : index - 1;
    if (next < 0 || next >= shapes.length) {
      return;
    }
    commands.commit(
      _CallbackCommand(
        executeFn: () {
          shapes.removeAt(index);
          shapes.insert(next, shape);
        },
        undoFn: () {
          final int now = shapes.indexOf(shape);
          if (now >= 0) {
            shapes.removeAt(now);
            shapes.insert(index, shape);
          }
        },
      ),
    );
    notifyListeners();
  }

  /// applyTransform API.
  void applyTransform(PmlShape shape, PmlTransform next) {
    if (!config.allowsMutation) {
      return;
    }
    final int dx = next.x - shape.transform.x;
    final int dy = next.y - shape.transform.y;
    final List<PmlShape> mates = _containsShape(selectedShapes, shape)
        ? _selectionWithMates(extra: shape)
        : _matesOf(shape);
    final Map<PmlShape, PmlTransform> nextByShape = <PmlShape, PmlTransform>{
      for (final PmlShape mate in mates)
        mate: identical(mate, shape)
            ? next
            : mate.transform.copyWith(
                x: mate.transform.x + dx,
                y: mate.transform.y + dy,
                cx: mate.transform.cx,
                cy: mate.transform.cy,
                rot: mate.transform.rot,
                flipH: mate.transform.flipH,
                flipV: mate.transform.flipV,
              ),
    };
    applyTransforms(nextByShape);
  }

  /// Commits a batch of shape transforms as one undo step.
  void applyTransforms(Map<PmlShape, PmlTransform> nextByShape) {
    if (!config.allowsMutation || nextByShape.isEmpty) {
      return;
    }
    final Map<PmlShape, PmlTransform> prev = <PmlShape, PmlTransform>{
      for (final MapEntry<PmlShape, PmlTransform> entry in nextByShape.entries)
        entry.key: entry.key.transform,
    };
    commands.commit(
      _CallbackCommand(
        executeFn: () {
          nextByShape.forEach((PmlShape shape, PmlTransform t) {
            shape.transform = t;
          });
        },
        undoFn: () {
          prev.forEach((PmlShape shape, PmlTransform t) {
            shape.transform = t;
          });
        },
      ),
    );
    notifyListeners();
  }

  /// groupShapes API.
  int? groupShapes({List<PmlShape>? shapes}) {
    if (!config.allowsMutation) {
      return null;
    }
    final List<PmlShape> candidates;
    if (shapes != null) {
      candidates = shapes;
    } else if (selectedShapes.length >= 2) {
      candidates = selectedShapes;
    } else if (selectedShapes.isEmpty) {
      candidates = slide.shapes;
    } else {
      return null;
    }
    final List<PmlShape> items = _arrangementMembers(candidates);
    if (items.length < 2) {
      return null;
    }
    final Map<PmlShape, PmlShape> planned = _groupPlan();
    final int id = PmlArrange.group([
      for (final shape in items) planned[shape]!,
    ], allShapes: planned.values.toList());
    _applyGroupMembership({for (final shape in items) shape: id});
    _adoptSelection(
      items,
      primary: items.contains(selected) ? selected : items.first,
    );
    notifyListeners();
    return id;
  }

  /// ungroupShapes API.
  void ungroupShapes({List<PmlShape>? shapes}) {
    if (!config.allowsMutation) {
      return;
    }
    final List<PmlShape> items = _arrangementMembers(
      shapes ?? (selectedShapes.isNotEmpty ? selectedShapes : slide.shapes),
    );
    final Map<PmlShape, PmlShape> planned = _groupPlan();
    PmlArrange.ungroup([
      for (final shape in items) planned[shape]!,
    ], allShapes: planned.values.toList());
    _applyGroupMembership({for (final shape in items) shape: null});
  }

  List<PmlShape> _arrangementMembers(List<PmlShape> shapes) {
    final Set<PmlShape> seen = Set<PmlShape>.identity();
    for (final shape in shapes) {
      if (!seen.add(shape) || !_containsShape(slide.shapes, shape)) {
        throw ArgumentError(
          'Arrangement requires unique shapes from the active slide.',
        );
      }
    }
    return List<PmlShape>.of(shapes);
  }

  Map<PmlShape, PmlShape> _groupPlan() => {
    for (final shape in slide.shapes)
      shape: PmlShape(id: shape.id, name: shape.name, groupId: shape.groupId),
  };

  void _applyGroupMembership(Map<PmlShape, int?> proposed) {
    final Map<PmlShape, int?> next = {
      for (final entry in proposed.entries)
        if (entry.key.groupId != entry.value) entry.key: entry.value,
    };
    if (next.isEmpty) {
      return;
    }
    final Map<PmlShape, int?> previous = {
      for (final shape in next.keys) shape: shape.groupId,
    };
    commands.commit(
      _CallbackCommand(
        executeFn: () => next.forEach((shape, id) => shape.groupId = id),
        undoFn: () => previous.forEach((shape, id) => shape.groupId = id),
      ),
    );
    notifyListeners();
  }

  /// setLayoutPlaceholder API.
  void setLayoutPlaceholder({
    required String layoutName,
    required String text,
    String shapeName = 'Title',
  }) {
    if (!config.allowsMutation) {
      return;
    }
    PmlLayout? layout;
    for (final PmlLayout item in presentation.layouts) {
      if (item.name == layoutName) {
        layout = item;
        break;
      }
    }
    layout ??= PmlLayout(name: layoutName);
    if (!presentation.layouts.contains(layout)) {
      presentation.layouts.add(layout);
    }
    layout.placeholderText = text;
    PmlShape? ph;
    for (final PmlShape shape in layout.placeholders) {
      if (shape.name == shapeName) {
        ph = shape;
        break;
      }
    }
    if (ph == null) {
      ph = PmlShape(
        id: layout.placeholders.length + 1,
        name: shapeName,
        placeholder: true,
      );
      layout.placeholders.add(ph);
    }
    ph.text = text;
    notifyListeners();
  }

  DateTime? _presenterStarted;
  var presenterPaused = false;
  Duration _pausedElapsed = Duration.zero;

  /// presenterElapsed API.
  Duration get presenterElapsed {
    if (presenterPaused) {
      return _pausedElapsed;
    }
    return _presenterStarted == null
        ? Duration.zero
        : DateTime.now().difference(_presenterStarted!);
  }

  /// startPresenter API.
  void startPresenter() {
    _presenterStarted = DateTime.now();
    presenterPaused = false;
    _pausedElapsed = Duration.zero;
    notifyListeners();
  }

  /// pausePresenter API.
  void pausePresenter() {
    if (_presenterStarted == null) {
      startPresenter();
      return;
    }
    if (presenterPaused) {
      _presenterStarted = DateTime.now().subtract(_pausedElapsed);
      presenterPaused = false;
    } else {
      _pausedElapsed = presenterElapsed;
      presenterPaused = true;
    }
    notifyListeners();
  }

  /// stopPresenter API.
  void stopPresenter() {
    _presenterStarted = null;
    presenterPaused = false;
    _pausedElapsed = Duration.zero;
    notifyListeners();
  }

  /// canvasSlide API.
  PmlSlide get canvasSlide {
    if (stageKind == SlideStageKind.master) {
      return PmlSlide(id: 1, shapes: presentation.master.shapes);
    }
    if (stageKind == SlideStageKind.layout) {
      final PmlLayout layout = _activeLayout;
      return PmlSlide(id: 1, shapes: layout.placeholders);
    }
    return slide;
  }

  PmlLayout get _activeLayout {
    for (final PmlLayout layout in presentation.layouts) {
      if (layout.name == slide.layoutName) {
        return layout;
      }
    }
    if (presentation.layouts.isEmpty) {
      presentation.layouts.add(PmlLayout(name: 'Blank'));
    }
    return presentation.layouts.first;
  }

  /// setStageKind API.
  void setStageKind(SlideStageKind kind) {
    stageKind = kind;
    if (kind == SlideStageKind.layout && _activeLayout.placeholders.isEmpty) {
      _activeLayout.placeholders.add(
        PmlShape(
          id: 2,
          name: 'Title',
          text: _activeLayout.placeholderText.isEmpty
              ? 'Click to add title'
              : _activeLayout.placeholderText,
          placeholder: true,
        ),
      );
    }
    if (kind == SlideStageKind.master && presentation.master.shapes.isEmpty) {
      presentation.master.shapes.add(
        PmlShape(id: 2, name: 'Master title', text: presentation.master.name),
      );
    }
    selected = canvasSlide.shapes.isEmpty ? null : canvasSlide.shapes.first;
    notifyListeners();
  }

  /// nextVisibleSlide API.
  int? get nextVisibleSlide =>
      presentation.visibleIndexAfter(_activeSlide, direction: 1);

  @override
  /// dispose API.
  void dispose() {
    motionFrame.dispose();
    super.dispose();
  }

  @override
  /// detachInput API.
  void detachInput() {
    if (textEditor.editing) {
      cancelTextEdit();
    }
  }

  @override
  /// semanticsLabel API.
  String get semanticsLabel => config.strings.slideEditor;

  @override
  /// semanticsValue API.
  String get semanticsValue {
    final PmlShape? shape = selected;
    if (shape == null) {
      return '${config.strings.pageLabel} ${_activeSlide + 1}';
    }
    return '${config.strings.shapeLabel} ${shape.name} ${shape.text}';
  }

  @override
  /// documentProperties API.
  OfficeDocumentProperties get documentProperties => presentation.properties;

  @override
  set documentProperties(OfficeDocumentProperties value) {
    presentation.properties = value;
    notifyListeners();
  }

  @override
  /// documentStats API.
  OfficeTextStats get documentStats =>
      OfficeTextStats.ofPresentation(presentation);

  @override
  /// collectFindHits API.
  List<OfficeFindHit> collectFindHits(OfficeFindOptions options) =>
      OfficeFind.inPresentation(presentation, options);

  @override
  /// applyReplace API.
  int applyReplace(OfficeFindOptions options, {OfficeFindHit? only}) {
    if (!config.allowsMutation) return 0;
    commitPendingEdits();
    final slides = [...presentation.slides];
    List<String> texts() => [
      for (final slide in slides) ...[
        slide.notes,
        for (final shape in slide.shapes) ...[
          shape.text,
          for (final row in shape.table?.rows ?? const <List<PmlTableCell>>[])
            for (final cell in row) cell.text,
        ],
      ],
    ];
    void write(List<String> texts) {
      final next = texts.iterator;
      void set(String old, void Function(String text) change) {
        next.moveNext();
        if (next.current != old) change(next.current);
      }

      for (final slide in slides) {
        set(slide.notes, (text) => slide.notes = text);
        for (final shape in slide.shapes) {
          set(shape.text, (text) => shape.text = text);
          for (final row in shape.table?.rows ?? const <List<PmlTableCell>>[]) {
            for (final cell in row) {
              set(cell.text, (text) => cell.text = text);
            }
          }
        }
      }
    }

    final before = texts();
    final count = OfficeFind.replacePresentation(
      presentation,
      options,
      only: only,
    );
    if (count == 0) return 0;
    final after = texts();
    commands.commit(
      _CallbackCommand(
        executeFn: () => write(after),
        undoFn: () => write(before),
      ),
    );
    notifyListeners();
    return count;
  }

  @override
  /// exportPdf API.
  Uint8List exportPdf({
    OfficePrintSettings settings = const OfficePrintSettings(),
    SfntFont? font,
    OfficeFontSet? fonts,
    PdfSlideExportMode mode = PdfSlideExportMode.slides,
  }) {
    return OfficePrint.presentation(
      presentation,
      settings: settings,
      font: font,
      fonts: fonts,
      mode: mode,
    );
  }

  @override
  /// revealFindHit API.
  void revealFindHit(OfficeFindHit hit) {
    final int index = hit.slideIndex ?? _activeSlide;
    setActiveSlide(index);
    final int? id = hit.shapeId;
    if (id != null) {
      for (final PmlShape shape in slide.shapes) {
        if (shape.id == id) {
          selectShape(shape);
          break;
        }
      }
    }
  }

  /// setShapeMedia API.
  void setShapeMedia(
    PmlShape shape, {
    String name = 'clip.mp4',
    List<int>? bytes,
  }) {
    if (!config.allowsMutation) {
      return;
    }
    shape.mediaName = name;
    if (bytes != null) {
      shape.mediaBytes
        ..clear()
        ..addAll(bytes);
    }
    notifyListeners();
  }

  /// playShapeMedia API.
  void playShapeMedia(PmlShape shape) {
    onPlayMedia?.call(shape);
    notifyListeners();
  }

  /// Host hook for video/audio playback.
  void Function(PmlShape shape)? onPlayMedia;

  /// setSpeakerNotes API.
  void setSpeakerNotes(String value) {
    if (!config.allowsMutation) {
      return;
    }
    final PmlSlide target = slide;
    final String before = target.notes;
    if (before == value) {
      return;
    }
    commands.commit(
      _CallbackCommand(
        executeFn: () => target.notes = value,
        undoFn: () => target.notes = before,
      ),
    );
  }

  /// addSlideSection API.
  PmlSection addSlideSection(String name, {int? startIndex}) {
    final PmlSection section = PmlSections.add(
      presentation,
      name: name,
      startIndex: startIndex ?? _activeSlide,
    );
    notifyListeners();
    return section;
  }

  /// alignShapes API.
  void alignShapes(PmlAlignAxis axis, {List<PmlShape>? shapes}) {
    if (!config.allowsMutation) {
      return;
    }
    _arrangeTransforms(
      shapes ?? slide.shapes,
      (planned) => PmlArrange.align(planned, axis),
    );
  }

  /// distributeShapes API.
  void distributeShapes({required bool horizontal, List<PmlShape>? shapes}) {
    if (!config.allowsMutation) {
      return;
    }
    _arrangeTransforms(
      shapes ?? slide.shapes,
      (planned) => PmlArrange.distribute(planned, horizontal: horizontal),
    );
  }

  void _arrangeTransforms(
    List<PmlShape> shapes,
    void Function(List<PmlShape>) arrange,
  ) {
    final List<PmlShape> items = _arrangementMembers(shapes);
    final List<PmlShape> planned = [
      for (final shape in items)
        PmlShape(id: shape.id, name: shape.name, transform: shape.transform),
    ];
    arrange(planned);
    final Map<PmlShape, PmlTransform> changes = {};
    for (int index = 0; index < items.length; index++) {
      final PmlTransform before = items[index].transform;
      final PmlTransform after = planned[index].transform;
      if (before.x != after.x ||
          before.y != after.y ||
          before.cx != after.cx ||
          before.cy != after.cy ||
          before.rot != after.rot ||
          before.flipH != after.flipH ||
          before.flipV != after.flipV) {
        changes[items[index]] = after;
      }
    }
    applyTransforms(changes);
  }

  /// applyMasterBackground API.
  void applyMasterBackground(String rgb) {
    if (!config.allowsMutation) {
      return;
    }
    presentation.master.background = rgb;
    for (final PmlSlide slide in presentation.slides) {
      slide.updateMasterBackground(rgb);
    }
    notifyListeners();
  }
}
