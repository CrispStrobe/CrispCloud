import 'dart:math' as math;
import 'dart:ui' show Offset, Rect, Size, lerpDouble;

import 'package:flutter/animation.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:quds_office_engine/quds_office_engine.dart';

import '../core/command_pipeline.dart';
import '../core/virtual_viewport.dart';
import '../editor_pdf/pdf_find.dart';
import '../editor_pdf/pdf_page_layout.dart';
import '../editor_pdf/pdf_text_selection.dart';
import 'office_clipboard.dart';
import 'office_theme.dart';
import 'office_uri.dart';
import 'pdf_viewer_options.dart';

typedef _PdfViewPosition = ({
  int page,
  double scale,
  Offset origin,
  bool horizontal,
  Size extent,
});

typedef _PdfReadingInput = ({
  PdfStructNode? structure,
  int pageCount,
  String language,
  List<PdfRedactRect> redactions,
  List<PdfDisplayList> lists,
});

/// View / select controller for an opened PDF.
class PdfViewerController extends ChangeNotifier {
  /// PdfViewerController API.
  PdfViewerController({
    PdfFile? file,
    List<PdfDisplayList>? lists,
    this.config = const OfficeSurfaceConfig(
      mode: OfficeInteractionMode.viewing,
    ),
  }) : _file = file,
       _lists = lists ?? file?.deferredDisplayLists() ?? <PdfDisplayList>[];

  /// fromBytes API.
  factory PdfViewerController.fromBytes(
    Uint8List bytes, {
    String? password,
    OfficeSurfaceConfig config = const OfficeSurfaceConfig(
      mode: OfficeInteractionMode.viewing,
    ),
  }) {
    final PdfFile file = PdfFile.open(bytes, password: password);
    return PdfViewerController(file: file, config: config);
  }

  PdfFile? _file;
  List<PdfDisplayList> _lists;
  PdfFile? _readingFile;
  List<PdfDisplayList>? _readingLists;
  PdfStructNode? _readingTree;
  List<PdfRedactRect> _readingRedactions = const [];
  String? _readingLanguage;
  int _readingRequest = 0;
  Future<void>? _readingWorker;
  Future<List<PdfReadingBlock>>? _readingOrder;
  bool _disposed = false;
  int _openRequest = 0;
  OfficeSurfaceConfig config;
  final VirtualViewport viewport = VirtualViewport();
  PdfTextSelection? selection;
  final PdfFind _pdfFind = PdfFind();
  List<PdfFindMark> _findMarks = const [];

  /// Read-only snapshot of the current search hits, in navigation order.
  List<PdfFindMark> get findMarks => _findMarks;
  var findIndex = -1;
  var pageIndex = 0;

  /// Host override for `http` / `https` / `mailto` link annots.
  /// When null, the platform opener is used.
  void Function(String uri)? onOpenUri;

  /// Optional load-failure sink (set by [QudsPdfViewer.onError]).
  void Function(Object error)? onError;

  /// Active viewer options. Updated by [QudsPdfViewer].
  PdfViewerOptions options = const PdfViewerOptions();

  /// Whether a viewer has already placed this controller on its default page
  /// and fit. A viewer mounted later, for instance after a host showed another
  /// document, continues where the reader was.
  bool hasInitialView = false;

  /// Whether pages are stacked horizontally.
  bool get swipeHorizontal => options.swipeHorizontal;

  static const Duration _zoomAnimDuration = Duration(milliseconds: 200);
  var _zoomAnimating = false;
  var _zoomFrom = 1.0;
  var _zoomTo = 1.0;
  Offset _zoomOrigin0 = Offset.zero;
  Offset _zoomFocal = Offset.zero;
  Duration? _zoomStart;
  int? _zoomCallback;

  static const int _navigationLimit = 64;
  final List<_PdfViewPosition> _back = [];
  final List<_PdfViewPosition> _forward = [];

  /// file API.
  PdfFile? get file => _file;

  /// lists API.
  List<PdfDisplayList> get lists => _lists;

  /// pageCount API.
  int get pageCount => _file?.pageCount ?? _lists.length;

  /// Apply [next] options: zoom clamps and optional default page.
  void applyOptions(PdfViewerOptions next, {bool jumpToDefaultPage = false}) {
    options = next;
    viewport.applyZoomLimits(min: next.minZoom, max: next.maxZoom);
    if (jumpToDefaultPage && pageCount > 0) {
      goToPage(next.defaultPage, history: false);
    }
    notifyListeners();
  }

  /// Fit the current page using [policy] against the live viewport extent.
  void applyFitPolicy(PdfFitPolicy policy) {
    final Size extent = viewport.extent;
    final double w = extent.width > 0 ? extent.width : 720;
    final double h = extent.height > 0 ? extent.height : 900;
    switch (policy) {
      case PdfFitPolicy.width:
        fitWidth(w);
      case PdfFitPolicy.page:
        fitPage(w, h);
      case PdfFitPolicy.height:
        fitHeight(h);
      case PdfFitPolicy.none:
        break;
    }
  }

  /// Installs the most recently requested PDF once it has opened.
  ///
  /// Superseded requests and requests finishing after disposal are ignored.
  /// A current failure is reported to [onLoadError] and [onError] and rethrown.
  Future<void> loadBytesAsync(
    Uint8List bytes, {
    String? password,
    void Function(OfficeOpenProgress progress)? onProgress,
    void Function(Object error)? onLoadError,
  }) async {
    if (_disposed) return;
    final request = ++_openRequest;
    bool isCurrent() => !_disposed && request == _openRequest;
    final PdfOpenPayload payload;
    try {
      payload = await OfficeIsolateOpen.pdf(
        bytes,
        password: password ?? options.password,
        initialPage: options.defaultPage,
        onProgress: onProgress == null
            ? null
            : (progress) {
                if (isCurrent()) onProgress(progress);
              },
      );
    } catch (error) {
      if (!isCurrent()) return;
      onLoadError?.call(error);
      if (isCurrent()) onError?.call(error);
      rethrow;
    }
    if (!isCurrent()) return;
    _file = payload.file;
    _lists = payload.lists;
    _clearTextInteraction();
    _clearNavigationHistory();
    _discardReadingOrder();
    _didInstallDocument();
    viewport.origin = Offset.zero;
    goToPage(options.defaultPage, history: false);
  }

  void _didInstallDocument() {}

  void _clearTextInteraction() {
    selection = null;
    _clearFind();
  }

  /// goToPage API.
  ///
  /// [destY] / [destX] are top-left page offsets. The page start stays visible
  /// when they are omitted or already near the start edge.
  /// Set [history] to false for incidental moves such as scroll snapping.
  void goToPage(
    int index, {
    double? destY,
    double? destX,
    bool history = true,
  }) {
    final before = history ? _viewPosition : null;
    _stopZoomAnimation();
    pageIndex = index.clamp(0, mathMax(0, pageCount - 1));
    final double scale = PdfPageLayout.viewScale(viewport.scale);
    final Offset paper = _paperOrigin(pageIndex, viewport.scale);
    final bool anchorX = destX != null && destX.isFinite && destX > 12;
    final bool anchorY = destY != null && destY.isFinite && destY > 12;
    if (swipeHorizontal) {
      viewport.origin = Offset(
        math.max(0, paper.dx + (anchorX ? destX * scale - 36 : 0)),
        anchorY
            ? math.max(0, paper.dy + destY * scale - 36)
            : viewport.origin.dy,
      );
    } else {
      viewport.origin = Offset(
        anchorX
            ? math.max(0, paper.dx + destX * scale - 36)
            : viewport.origin.dx,
        math.max(0, paper.dy + (anchorY ? destY * scale - 36 : 0)),
      );
    }
    _finishNavigation(before);
  }

  /// Follow an internal PDF destination, honoring crop, rotation and zoom.
  void goToDestination(PdfDestination destination) {
    final int index = destination.pageIndex;
    if (index < 0 || index >= _lists.length) return;
    final before = _viewPosition;
    _stopZoomAnimation();
    final PdfPageInfo page = _lists[index].page;
    final Rect? region = PdfPageLayout.destinationRect(page, destination);
    final Offset target = PdfPageLayout.destinationOffset(
      page,
      destination,
      retained: _retainedPdfPoint(),
    );
    final double nextScale = _destinationScale(destination, page, region);
    viewport.scale = nextScale;
    pageIndex = index;
    final double pixels = PdfPageLayout.viewScale(nextScale);
    final Offset paper = _paperOrigin(index, nextScale);
    final Offset content = paper + target * pixels;
    final bool fitWhole =
        destination.mode == PdfDestinationMode.fit ||
        destination.mode == PdfDestinationMode.fitB ||
        destination.mode == PdfDestinationMode.fitR;
    if (!fitWhole) {
      viewport.origin = content;
    } else {
      final Size fittedSize = region?.size ?? Size(page.width, page.height);
      final double reserved = options.showScrollIndicators
          ? PdfPageLayout.scrollBar
          : 0;
      viewport.origin =
          content -
          Offset(
            math.max(
                  0,
                  viewport.extent.width - reserved - fittedSize.width * pixels,
                ) /
                2,
            math.max(0, viewport.extent.height - fittedSize.height * pixels) /
                2,
          );
    }
    _finishNavigation(before);
  }

  /// Follow a bookmark through the same navigation path as a page link.
  void goToOutline(PdfOutlineNode outline) {
    followLink(
      PdfLinkAction(
        destination: outline.destination,
        pageIndex: outline.pageIndex,
        destY: outline.destY,
        uri: outline.uri,
      ),
    );
  }

  /// Whether an earlier explicitly visited view can be restored.
  bool get canGoBack => _back.isNotEmpty;

  /// Whether a view can be restored after using [goBack].
  bool get canGoForward => _forward.isNotEmpty;

  /// Restore the previous view including origin and zoom.
  void goBack() => _restoreNavigation(_back, _forward);

  /// Restore the next view from navigation history.
  void goForward() => _restoreNavigation(_forward, _back);

  _PdfViewPosition get _viewPosition => (
    page: pageIndex,
    scale: viewport.scale,
    origin: viewport.origin,
    horizontal: swipeHorizontal,
    extent: viewport.extent,
  );

  void _clearNavigationHistory() {
    _back.clear();
    _forward.clear();
  }

  void _finishNavigation(_PdfViewPosition? previous) {
    _clampViewport();
    if (previous != null &&
        pageCount > 0 &&
        (previous.page != pageIndex ||
            (previous.scale - viewport.scale).abs() > 1e-9 ||
            (previous.origin - viewport.origin).distanceSquared > 1e-12)) {
      _pushNavigation(_back, previous);
      _forward.clear();
    }
    notifyListeners();
  }

  void _pushNavigation(List<_PdfViewPosition> list, _PdfViewPosition position) {
    if (list.length == _navigationLimit) list.removeAt(0);
    list.add(position);
  }

  void _restoreNavigation(
    List<_PdfViewPosition> from,
    List<_PdfViewPosition> to,
  ) {
    if (from.isEmpty || pageCount == 0) return;
    _stopZoomAnimation();
    _pushNavigation(to, _viewPosition);
    final position = from.removeLast();
    pageIndex = position.page.clamp(0, pageCount - 1);
    viewport.scale = position.scale.clamp(viewport.clampMin, viewport.clampMax);
    if (position.horizontal == swipeHorizontal &&
        position.scale == viewport.scale &&
        position.extent == viewport.extent) {
      viewport.origin = position.origin;
    } else {
      final Offset before = _paperOrigin(
        pageIndex,
        position.scale,
        horizontal: position.horizontal,
        extent: position.extent,
      );
      final Offset after = _paperOrigin(pageIndex, viewport.scale);
      viewport.origin =
          after +
          (position.origin - before) * (viewport.scale / position.scale);
    }
    _finishNavigation(null);
  }

  Offset _paperOrigin(
    int index,
    double scale, {
    bool? horizontal,
    Size? extent,
  }) {
    final bool sideways = horizontal ?? swipeHorizontal;
    final Size view = extent ?? viewport.extent;
    final double pixels = PdfPageLayout.viewScale(scale);
    final PdfPageInfo? page = index < _lists.length ? _lists[index].page : null;
    if (sideways) {
      return Offset(
        PdfPageLayout.stackStart(_lists, index, scale),
        PdfPageLayout.crossStart(
          (page?.height ?? 0) * pixels,
          view.height,
          inset: PdfPageLayout.gap,
          showScrollIndicators: options.showScrollIndicators,
        ),
      );
    }
    return Offset(
      PdfPageLayout.crossStart(
        (page?.width ?? 0) * pixels,
        view.width,
        inset: PdfPageLayout.gutter,
        showScrollIndicators: options.showScrollIndicators,
      ),
      PdfPageLayout.stackTop(_lists, index, scale),
    );
  }

  Offset? _retainedPdfPoint() {
    if (pageIndex < 0 || pageIndex >= _lists.length) return null;
    final PdfPageInfo current = _lists[pageIndex].page;
    final Offset relative =
        (viewport.origin - _paperOrigin(pageIndex, viewport.scale)) /
        PdfPageLayout.viewScale(viewport.scale);
    final point = PdfPageView.fromView(current, relative.dx, relative.dy);
    return Offset(current.cropBox.llx + point.x, current.cropBox.ury - point.y);
  }

  double _destinationScale(
    PdfDestination destination,
    PdfPageInfo page,
    Rect? region,
  ) {
    final double? requested = destination.zoom;
    if (destination.mode == PdfDestinationMode.xyz) {
      return requested != null && requested.isFinite && requested > 0
          ? requested.clamp(viewport.clampMin, viewport.clampMax)
          : viewport.scale;
    }
    final double scrollbar = options.showScrollIndicators
        ? PdfPageLayout.scrollBar
        : 0;
    final double w =
        viewport.extent.width - scrollbar - PdfPageLayout.gutter * 2;
    final double h = viewport.extent.height - PdfPageLayout.gap * 2;
    final double x = w / (region?.width ?? page.width);
    final double y = h / (region?.height ?? page.height);
    final double fit = switch (destination.mode) {
      PdfDestinationMode.fitH || PdfDestinationMode.fitBH => x,
      PdfDestinationMode.fitV || PdfDestinationMode.fitBV => y,
      _ => math.min(x, y),
    };
    return fit.isFinite && fit > 0
        ? (fit / PdfPageLayout.pointsToPixels).clamp(
            viewport.clampMin,
            viewport.clampMax,
          )
        : viewport.scale;
  }

  /// Keep [pageIndex] aligned with the visible stack (wheel / scrollbar).
  void adoptVisiblePage() {
    if (_lists.isEmpty) {
      return;
    }
    if (swipeHorizontal) {
      final double x =
          viewport.origin.dx +
          (viewport.extent.width > 0 ? viewport.extent.width * 0.35 : 0);
      pageIndex = PdfPageLayout.pageAtX(_lists, x, viewport.scale);
    } else {
      final double y =
          viewport.origin.dy +
          (viewport.extent.height > 0 ? viewport.extent.height * 0.35 : 0);
      pageIndex = PdfPageLayout.pageAtY(_lists, y, viewport.scale);
    }
  }

  /// Snap the viewport origin to the nearest page start edge.
  void snapToNearestPage() {
    if (_lists.isEmpty || !options.pageSnap) {
      return;
    }
    adoptVisiblePage();
    goToPage(pageIndex, history: false);
  }

  /// Canvas pan / wheel / pinch finished — keep chrome in sync.
  void viewportChanged() {
    final previous = pageIndex;
    adoptVisiblePage();
    if (pageIndex != previous) notifyListeners();
  }

  /// setScale API. Zooms about [focal] (content space) or the view center.
  ///
  /// When [animate] is true (default), scale and origin ease over ~200ms so the
  /// last page raster stretches like an image instead of jumping.
  void setScale(double scale, {Offset? focal, bool animate = true}) {
    final Offset focus = focal ?? _viewCenter();
    final double old = viewport.scale;
    final double clamped = scale.clamp(viewport.clampMin, viewport.clampMax);
    final double pending = _zoomAnimating ? _zoomTo : old;
    if ((clamped - pending).abs() < 1e-9) {
      return;
    }
    if (!animate) {
      _stopZoomAnimation();
      _commitScale(clamped, focus: focus, from: old, origin0: viewport.origin);
      return;
    }
    _beginZoomAnimation(
      from: old,
      to: clamped,
      origin0: viewport.origin,
      focal: focus,
    );
  }

  /// Multiply the current scale (ribbon / shortcuts / ctrl+wheel).
  void zoomBy(double factor, {Offset? focal, bool animate = true}) {
    final double base = _zoomAnimating ? _zoomTo : viewport.scale;
    setScale(base * factor, focal: focal, animate: animate);
  }

  Offset _viewCenter() {
    final Size extent = viewport.extent;
    if (extent.width <= 0 || extent.height <= 0) {
      return viewport.origin;
    }
    return viewport.origin + Offset(extent.width / 2, extent.height / 2);
  }

  void _clampViewport() {
    final Size extent = viewport.extent;
    if (extent.width <= 0 || extent.height <= 0) {
      return;
    }
    viewport.clampTo(
      content: PdfPageLayout.contentSize(
        _lists,
        viewport.scale,
        horizontal: swipeHorizontal,
      ),
      view: extent,
    );
  }

  void _commitScale(
    double next, {
    required Offset focus,
    required double from,
    required Offset origin0,
  }) {
    viewport.setScale(next);
    viewport.origin = PdfPageLayout.originAfterScale(
      lists: _lists,
      origin: origin0,
      focal: focus,
      oldScale: from,
      nextScale: viewport.scale,
      horizontal: swipeHorizontal,
    );
    _clampViewport();
    notifyListeners();
  }

  void _beginZoomAnimation({
    required double from,
    required double to,
    required Offset origin0,
    required Offset focal,
  }) {
    if ((to - from).abs() < 1e-9) {
      return;
    }
    _zoomFrom = from;
    _zoomTo = to;
    _zoomOrigin0 = origin0;
    _zoomFocal = focal;
    _zoomStart = null;
    if (_zoomAnimating) {
      return;
    }
    _zoomAnimating = true;
    _scheduleZoomFrame();
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  void _scheduleZoomFrame() {
    _zoomCallback = SchedulerBinding.instance.scheduleFrameCallback(
      _onZoomFrame,
    );
  }

  void _onZoomFrame(Duration timestamp) {
    _zoomCallback = null;
    if (!_zoomAnimating) {
      return;
    }
    final Duration start = _zoomStart ??= timestamp;
    final int elapsedMs = (timestamp - start).inMilliseconds.clamp(0, 1 << 30);
    final double t = (elapsedMs / _zoomAnimDuration.inMilliseconds).clamp(
      0.0,
      1.0,
    );
    final double eased = Curves.easeOutCubic.transform(t);
    final double next = lerpDouble(_zoomFrom, _zoomTo, eased)!;
    viewport.scale = next;
    viewport.origin = PdfPageLayout.originAfterScale(
      lists: _lists,
      origin: _zoomOrigin0,
      focal: _zoomFocal,
      oldScale: _zoomFrom,
      nextScale: next,
      horizontal: swipeHorizontal,
    );
    _clampViewport();
    notifyListeners();
    if (!_zoomAnimating) return;
    if (t < 1) {
      _scheduleZoomFrame();
      return;
    }
    _zoomAnimating = false;
    viewport.setScale(_zoomTo);
    viewport.origin = PdfPageLayout.originAfterScale(
      lists: _lists,
      origin: _zoomOrigin0,
      focal: _zoomFocal,
      oldScale: _zoomFrom,
      nextScale: viewport.scale,
      horizontal: swipeHorizontal,
    );
    _clampViewport();
    notifyListeners();
  }

  void _stopZoomAnimation() {
    _zoomAnimating = false;
    final int? callback = _zoomCallback;
    if (callback != null) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(callback);
      _zoomCallback = null;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _discardReadingOrder();
    _stopZoomAnimation();
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (_readingOrder != null &&
        (!identical(_readingFile, _file) ||
            !identical(_readingLists, _lists) ||
            !identical(_readingTree, _file?.structTree) ||
            _readingLanguage != _file?.info.language ||
            !listEquals(_readingRedactions, _file?.redactions))) {
      _discardReadingOrder();
    }
    super.notifyListeners();
  }

  void _discardReadingOrder() {
    _readingRequest++;
    _readingFile = null;
    _readingLists = null;
    _readingTree = null;
    _readingLanguage = null;
    _readingRedactions = const [];
    _readingOrder = null;
  }

  /// copySelection API.
  String copySelection() =>
      canCopyText ? selection?.plainText(_lists) ?? '' : '';

  /// Whether this document permits copying selected text.
  bool get canCopyText => _file?.permissions?.canCopy ?? true;

  /// Extracts structured reading text with the current visibility and run
  /// positions. Repeated calls reuse the same result while the page data is
  /// unchanged.
  Future<List<PdfReadingBlock>> readingBlocksAsync({bool refresh = false}) {
    final file = _file;
    if (file == null || _disposed) return Future.value(const []);
    if (!refresh &&
        identical(_readingFile, file) &&
        identical(_readingLists, _lists) &&
        identical(_readingTree, file.structTree) &&
        _readingLanguage == file.info.language &&
        listEquals(_readingRedactions, file.redactions)) {
      return _readingOrder!;
    }
    _readingFile = file;
    _readingLists = _lists;
    _readingTree = file.structTree;
    _readingLanguage = file.info.language;
    _readingRedactions = file.redactions.toList();
    final id = ++_readingRequest;
    final pageLists = _lists;
    final structure = file.structTree;
    final pageCount = file.pageCount;
    final language = file.info.language;
    final masks = _readingRedactions;
    final prior = _readingWorker ?? Future<void>.value();
    bool isCurrent() => !_disposed && id == _readingRequest;
    final reading = prior.then<List<PdfReadingBlock>>((_) async {
      if (!isCurrent()) return const [];
      try {
        final textLists = <PdfDisplayList>[];
        for (final list in pageLists) {
          if (textLists.isNotEmpty && textLists.length % 8 == 0) {
            await Future<void>.delayed(Duration.zero);
            if (!isCurrent()) return const [];
          }
          textLists.add(
            PdfDisplayList(page: list.page, runs: list.selectableRuns),
          );
        }
        if (!isCurrent()) return const [];
        final blocks = await compute(_readPdfBlocks, (
          structure: structure,
          pageCount: pageCount,
          language: language,
          redactions: masks,
          lists: textLists,
        ), debugLabel: 'Read PDF structure');
        return isCurrent() ? blocks : const [];
      } catch (_) {
        if (!isCurrent()) return const [];
        _discardReadingOrder();
        rethrow;
      }
    });
    _readingWorker = reading.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return _readingOrder = reading;
  }

  /// Jumps from a reading-order row to its first visible text run or page.
  void goToReadingBlock(PdfReadingBlock block, {int? onPage}) {
    final span = onPage == null
        ? block.spans.firstOrNull
        : block.spans.where((span) => span.pageIndex == onPage).firstOrNull;
    final index =
        span?.pageIndex ?? (block.spans.isEmpty ? block.pageIndex : null);
    if (onPage != null && index != onPage) return;
    if (index == null || index < 0 || index >= _lists.length) return;
    if (span == null) {
      goToPage(index);
      return;
    }
    final run = span.run;
    final crop = _lists[index].page.cropBox;
    goToDestination(
      PdfDestination(
        pageIndex: index,
        left: crop.llx + run.x,
        top: crop.ury - run.y,
      ),
    );
  }

  /// Copies just the current visual selection in document reading order.
  Future<void> copySelectionInReadingOrder() async {
    final file = _file;
    final lists = _lists;
    final selected = selection;
    if (!canCopyText ||
        file == null ||
        selected == null ||
        selected.isCollapsed) {
      return;
    }
    final range = selected.normalized;
    final tree = file.structTree;
    final language = file.info.language;
    final redactions = file.redactions.toList();
    final reading = readingBlocksAsync();
    final List<PdfReadingBlock> blocks;
    try {
      blocks = await reading;
    } on Object {
      return;
    }
    if (_disposed ||
        !listEquals(file.redactions, redactions) ||
        !identical(tree, file.structTree) ||
        language != file.info.language ||
        !identical(file, _file) ||
        !identical(reading, _readingOrder) ||
        !identical(lists, _lists) ||
        !identical(selected, selection) ||
        !canCopyText) {
      return;
    }
    final buffer = StringBuffer();
    for (final block in blocks) {
      final text = block.selectedText((page, run) {
        final hit = PdfTextHit(page: page, run: run, offset: 0);
        final start = range.anchor;
        final end = range.extent;
        final from = hit.compareTo(
          PdfTextHit(page: start.page, run: start.run, offset: 0),
        );
        final to = hit.compareTo(
          PdfTextHit(page: end.page, run: end.run, offset: 0),
        );
        if (from < 0 || to > 0) return null;
        final length = lists[page].selectableRuns[run].text.length;
        return (from == 0 ? start.offset : 0, to == 0 ? end.offset : length);
      });
      if (text.isEmpty) continue;
      if (buffer.isNotEmpty) buffer.write('\n');
      buffer.write(text);
    }
    if (buffer.isNotEmpty) {
      await OfficeClipboard.instance.write(
        OfficeClipboardPayload.fromPlain(buffer.toString()),
      );
    }
  }

  /// copyToClipboard API.
  Future<void> copyToClipboard() async {
    final String text = copySelection();
    if (text.isEmpty) {
      return;
    }
    await OfficeClipboard.instance.write(
      OfficeClipboardPayload.fromPlain(text),
    );
  }

  /// Search the opened display lists. Empty [query] clears the marks.
  List<PdfFindMark> find(String query) {
    if (query.trim().isEmpty) {
      _clearFind();
      notifyListeners();
      return const <PdfFindMark>[];
    }
    _findMarks = PdfFindResults.ordered(_pdfFind.find(_lists, query));
    findIndex = findMarks.isEmpty ? -1 : 0;
    _revealFind(history: false);
    return findMarks;
  }

  /// Next match, wrapping. Reveals the hit.
  PdfFindMark? findNext() {
    if (findMarks.isEmpty) {
      return null;
    }
    findIndex = (findIndex + 1) % findMarks.length;
    _revealFind(history: true);
    return findMarks[findIndex];
  }

  /// Previous match, wrapping. Reveals the hit.
  PdfFindMark? findPrevious() {
    if (findMarks.isEmpty) {
      return null;
    }
    findIndex = findIndex <= 0 ? findMarks.length - 1 : findIndex - 1;
    _revealFind(history: true);
    return findMarks[findIndex];
  }

  void _clearFind() {
    _findMarks = const [];
    findIndex = -1;
  }

  void _revealFind({required bool history}) {
    if (findIndex < 0 || findIndex >= findMarks.length) {
      notifyListeners();
      return;
    }
    final PdfFindMark mark = findMarks[findIndex];
    final Rect? rect = mark.rects.firstOrNull;
    if (rect == null) {
      goToPage(mark.page, history: history);
      return;
    }
    final PdfPageInfo page = _lists[mark.page].page;
    final first = PdfPageView.toView(page, rect.left, rect.top);
    final last = PdfPageView.toView(page, rect.right, rect.bottom);
    goToPage(
      mark.page,
      destX: math.min(first.x, last.x),
      destY: math.min(first.y, last.y),
      history: history,
    );
  }

  /// Select every text run in the file.
  void selectAll() {
    if (_lists.isEmpty) {
      return;
    }
    var first = -1;
    var last = -1;
    for (int i = 0; i < _lists.length; i++) {
      if (_lists[i].selectableRuns.isNotEmpty) {
        first = i;
        break;
      }
    }
    for (int i = _lists.length - 1; i >= 0; i--) {
      if (_lists[i].selectableRuns.isNotEmpty) {
        last = i;
        break;
      }
    }
    if (first < 0 || last < 0) {
      selection = null;
      notifyListeners();
      return;
    }
    final List<PdfTextRun> end = _lists[last].selectableRuns;
    selection = PdfTextSelection(
      anchor: PdfTextHit(page: first, run: 0, offset: 0),
      extent: PdfTextHit(
        page: last,
        run: end.length - 1,
        offset: end.last.text.length,
      ),
    );
    notifyListeners();
  }

  /// Select every text run on [index].
  void selectPage(int index) {
    if (index < 0 || index >= _lists.length) {
      return;
    }
    final List<PdfTextRun> runs = _lists[index].selectableRuns;
    if (runs.isEmpty) {
      setSelection(null);
      return;
    }
    selection = PdfTextSelection(
      anchor: PdfTextHit(page: index, run: 0, offset: 0),
      extent: PdfTextHit(
        page: index,
        run: runs.length - 1,
        offset: runs.last.text.length,
      ),
    );
    goToPage(index, history: false);
  }

  /// selectRun API.
  void selectRun(int page, PdfTextRun run) {
    if (page < 0 || page >= _lists.length) return;
    final int index = _runIndex(_lists[page].selectableRuns, run);
    if (index >= 0) setSelection(PdfTextSelection.run(page, index, run));
  }

  /// setSelection API.
  void setSelection(PdfTextSelection? range) {
    selection = range;
    if (range != null) {
      pageIndex = range.normalized.extent.page.clamp(
        0,
        mathMax(0, pageCount - 1),
      );
    }
    notifyListeners();
  }

  static int _runIndex(List<PdfTextRun> runs, PdfTextRun run) {
    final exact = runs.indexOf(run);
    if (exact >= 0) return exact;
    return runs.indexWhere(
      (item) => item.x == run.x && item.y == run.y && item.text == run.text,
    );
  }

  /// Select a view configuration without editing the PDF.
  void selectLayerConfiguration(int index) {
    final file = _file;
    if (file == null || !file.selectLayerConfiguration(index)) return;
    _refreshVisibleLayers(file);
  }

  /// Toggle an optional-content group and rebuild display lists.
  void setLayerVisible(int objectId, bool visible) {
    final file = _file;
    if (file == null || !file.setLayerVisible(objectId, visible)) return;
    _refreshVisibleLayers(file);
  }

  /// Restore the active configuration’s starting layer visibility.
  void resetLayers() {
    final file = _file;
    if (file == null || !file.resetLayers()) return;
    _refreshVisibleLayers(file);
  }

  void _refreshVisibleLayers(PdfFile file) {
    _lists = file.deferredDisplayLists();
    _clearTextInteraction();
    notifyListeners();
  }

  /// followLink API.
  void followLink(PdfLinkAction action) {
    final layerAction = action.layerAction;
    if (layerAction != null) {
      final file = _file;
      if (file != null && file.applyLayerAction(layerAction)) {
        _refreshVisibleLayers(file);
      }
      return;
    }
    final PdfDestination? destination = action.destination;
    final int? page = action.pageIndex;
    if (action.kind != PdfLinkKind.goToR) {
      if (destination != null) {
        goToDestination(destination);
      } else if (page != null && page >= 0 && page < _lists.length) {
        final double? top = action.destY;
        if (top == null) {
          goToPage(page);
        } else {
          goToDestination(PdfDestination(pageIndex: page, top: top));
        }
      }
    }
    final String? uri = action.uri;
    if (uri == null || !launchableUri(uri)) {
      return;
    }
    if (options.preventLinkNavigation) {
      return;
    }
    final void Function(String uri)? host = onOpenUri;
    if (host != null) {
      host(uri);
    } else {
      openExternalUri(uri);
    }
  }

  /// stats API.
  OfficeTextStats stats() {
    final PdfFile? file = _file;
    if (file == null) {
      return const OfficeTextStats();
    }
    return OfficeTextStats.ofPdf(file);
  }

  /// fitWidth API.
  void fitWidth(double viewportWidth) {
    final PdfFile? file = _file;
    if (file == null || file.pageCount == 0 || viewportWidth <= 0) {
      return;
    }
    final double usable =
        viewportWidth - PdfPageLayout.gutter * 2 - PdfPageLayout.scrollBar;
    if (usable <= 0) {
      return;
    }
    setScale(
      usable / file.pageAt(pageIndex).width / PdfPageLayout.pointsToPixels,
    );
  }

  /// Fit the current page to the live canvas width.
  void fitVisibleWidth() {
    final double width = viewport.extent.width;
    fitWidth(width > 0 ? width : 720);
  }

  /// fitPage API.
  void fitPage(double viewportWidth, double viewportHeight) {
    final PdfFile? file = _file;
    if (file == null || file.pageCount == 0) {
      return;
    }
    final PdfPageInfo page = file.pageAt(pageIndex);
    final double sx =
        (viewportWidth - PdfPageLayout.gutter * 2 - PdfPageLayout.scrollBar) /
        page.width;
    final double sy = (viewportHeight - PdfPageLayout.gap * 2) / page.height;
    setScale((sx < sy ? sx : sy) / PdfPageLayout.pointsToPixels);
  }

  /// Scale so the page height fills [viewportHeight].
  void fitHeight(double viewportHeight) {
    final PdfFile? file = _file;
    if (file == null || file.pageCount == 0 || viewportHeight <= 0) {
      return;
    }
    final double usable = viewportHeight - PdfPageLayout.gap * 2;
    if (usable <= 0) {
      return;
    }
    setScale(
      usable / file.pageAt(pageIndex).height / PdfPageLayout.pointsToPixels,
    );
  }

  /// isDirty API.
  bool get isDirty => _file?.isDirty ?? false;

  int mathMax(int a, int b) => a > b ? a : b;
}

/// A structural edit of an existing bookmark relative to its siblings.
enum PdfBookmarkMove { up, down, indent, outdent }

/// Editing controller for annotations, forms, navigation and document metadata.
class PdfEditorController extends PdfViewerController {
  /// PdfEditorController API.
  PdfEditorController({
    super.file,
    List<PdfDisplayList>? lists,
    super.config = const OfficeSurfaceConfig(),
  }) : super(lists: lists?.toList()) {
    commands.addListener(_recordContentChange);
  }

  /// fromBytes API.
  factory PdfEditorController.fromBytes(
    Uint8List bytes, {
    String? password,
    OfficeSurfaceConfig config = const OfficeSurfaceConfig(),
  }) {
    final PdfFile file = PdfFile.open(bytes, password: password);
    return PdfEditorController(file: file, config: config);
  }

  final CommandPipeline commands = CommandPipeline();

  int _contentRevision = 0;
  int _savedRevision = 0;
  PdfFile? _savedFile;

  /// Monotonic revision of edits observed by this controller. Hosts compare
  /// this with the captured revision after asynchronous file writing.
  int get contentRevision => _contentRevision;

  @override
  bool get isDirty => identical(file, _savedFile)
      ? _contentRevision != _savedRevision
      : super.isDirty;

  /// Records a successful save without removing undo or redo history.
  /// Call only after writing and checking [contentRevision] and [file].
  void markClean() {
    _savedFile = file;
    _savedRevision = _contentRevision;
    notifyListeners();
  }

  void _recordContentChange() {
    _contentRevision++;
    notifyListeners();
  }

  @override
  void _didInstallDocument() {
    commands.removeListener(_recordContentChange);
    try {
      commands.clear();
    } finally {
      commands.addListener(_recordContentChange);
    }
    _contentRevision++;
    _savedFile = file;
    _savedRevision = _contentRevision;
  }

  @override
  void dispose() {
    commands.removeListener(_recordContentChange);
    super.dispose();
  }

  /// canUndo API.
  bool get canUndo =>
      commands.canUndo && _canRunHistoryCommand(commands.nextUndoCommand);

  /// canRedo API.
  bool get canRedo =>
      commands.canRedo && _canRunHistoryCommand(commands.nextRedoCommand);

  bool _canRunHistoryCommand(OfficeCommand? command) => switch (command) {
    _PdfFileEditCommand(:final canRun) => canRun(),
    _PdfAnnotCommand() || _PdfRemoveAnnotCommand() => canEditPdfDocument,
    CompositeCommand(:final commands) => commands.every(_canRunHistoryCommand),
    _ => true,
  };

  /// Whether this controller can change bookmarks and numbering in this PDF.
  bool get canEditNavigation =>
      config.allowsMutation && (_file?.canEditNavigation ?? false);

  /// Whether changes can be serialized in this workspace.
  bool get canEditPdfDocument =>
      config.allowsMutation && _file != null && !_file!.encrypted;

  /// Whether this controller can change the PDF's document properties.
  bool get canEditMetadata =>
      config.allowsMutation && (_file?.canEditMetadata ?? false);

  /// Apply the editable document properties as one undoable change.
  bool replaceDocumentInfo(PdfDocInfo value) {
    final file = _file;
    if (file == null || !canEditMetadata) return false;
    final before = file.info;
    return _commitFileEdit(
      file,
      permitted: () => canEditMetadata,
      apply: () => file.replaceDocumentInfo(value),
      revert: () => file.replaceDocumentInfo(before),
    );
  }

  /// Append a bookmark to the document outline or to [parent]'s children.
  /// A null [targetPage] creates a heading with no destination. With
  /// [captureCurrentView], the current page, anchor and zoom are used instead.
  PdfOutlineNode? addBookmark({
    required String title,
    int? targetPage,
    bool isOpen = true,
    PdfOutlineNode? parent,
    bool captureCurrentView = false,
  }) {
    final file = _file;
    title = title.trim();
    if (file == null || !canEditNavigation || title.isEmpty) return null;
    final root = file.outline ?? PdfOutlineNode(title: '');
    final path = parent == null ? const <int>[] : _bookmarkPath(root, parent);
    if (path == null ||
        !captureCurrentView && !_validBookmarkPage(file, targetPage)) {
      return null;
    }
    final destination = captureCurrentView
        ? _currentBookmarkDestination(file)
        : _bookmarkPageStart(file, targetPage);
    if (captureCurrentView && destination == null) return null;
    final bookmark = PdfOutlineNode(
      title: title,
      destination: destination,
      isOpen: isOpen,
    );
    final next = _withBookmarkChildren(root, path, [
      ..._bookmarkAt(root, path).children,
      bookmark,
    ]);
    return _commitOutline(file, next) ? bookmark : null;
  }

  /// Edit a bookmark in the current document. Set [replaceTarget] to retarget
  /// it to a physical page, or pass a null [targetPage] to make it a heading.
  /// Leaving [replaceTarget] false preserves the source action and coordinates.
  /// [captureCurrentView] saves the current page, anchor and zoom as its target.
  PdfOutlineNode? editBookmark(
    PdfOutlineNode node, {
    required String title,
    bool? isOpen,
    int? targetPage,
    bool replaceTarget = false,
    bool captureCurrentView = false,
  }) {
    final file = _file;
    if (file == null || !canEditNavigation || title.trim().isEmpty) return null;
    if (replaceTarget &&
        !captureCurrentView &&
        !_validBookmarkPage(file, targetPage)) {
      return null;
    }
    var changed = node.copyWith(title: title, isOpen: isOpen);
    if (captureCurrentView) {
      final destination = _currentBookmarkDestination(file);
      if (destination == null) return null;
      changed = changed.withDestination(destination);
    } else if (replaceTarget) {
      changed = changed.withDestination(_bookmarkPageStart(file, targetPage));
    }
    return _replaceBookmark(file, node, changed);
  }

  /// Retarget a bookmark to the current page, PDF user-space anchor and zoom.
  PdfOutlineNode? setBookmarkToCurrentView(PdfOutlineNode node) {
    final file = _file;
    if (file == null || !canEditNavigation) return null;
    final destination = _currentBookmarkDestination(file);
    if (destination == null) return null;
    return _replaceBookmark(file, node, node.withDestination(destination));
  }

  /// Delete a bookmark and its descendants in one undoable edit.
  bool deleteBookmark(PdfOutlineNode node) {
    final file = _file;
    final root = file?.outline;
    if (file == null || root == null || !canEditNavigation) return false;
    final path = _bookmarkPath(root, node);
    if (path == null) return false;
    final parentPath = path.sublist(0, path.length - 1);
    final siblings = _bookmarkAt(root, parentPath).children.toList()
      ..removeAt(path.last);
    return _commitOutline(
      file,
      _withBookmarkChildren(root, parentPath, siblings),
    );
  }

  /// Whether the specified bookmark has the relatives required for [move].
  bool canMoveBookmark(PdfOutlineNode node, PdfBookmarkMove move) {
    final root = _file?.outline;
    if (root == null || !canEditNavigation) return false;
    final path = _bookmarkPath(root, node);
    return path != null && _canMoveBookmark(root, path, move);
  }

  /// Move a bookmark and its descendants, preserving the bookmark's identity.
  /// Indent nests it under the previous sibling. Outdent places it immediately
  /// after its current parent.
  PdfOutlineNode? moveBookmark(PdfOutlineNode node, PdfBookmarkMove move) {
    final file = _file;
    final root = file?.outline;
    if (file == null || root == null || !canEditNavigation) return null;
    final path = _bookmarkPath(root, node);
    if (path == null || !_canMoveBookmark(root, path, move)) return null;
    final parentPath = path.sublist(0, path.length - 1);
    final index = path.last;
    final siblings = _bookmarkAt(root, parentPath).children.toList()
      ..removeAt(index);
    final PdfOutlineNode next;
    switch (move) {
      case PdfBookmarkMove.up:
        siblings.insert(index - 1, node);
        next = _withBookmarkChildren(root, parentPath, siblings);
      case PdfBookmarkMove.down:
        siblings.insert(index + 1, node);
        next = _withBookmarkChildren(root, parentPath, siblings);
      case PdfBookmarkMove.indent:
        final previous = siblings[index - 1];
        siblings[index - 1] = previous.copyWith(
          children: [...previous.children, node],
        );
        next = _withBookmarkChildren(root, parentPath, siblings);
      case PdfBookmarkMove.outdent:
        final grandparentPath = parentPath.sublist(0, parentPath.length - 1);
        final withoutNode = _withBookmarkChildren(root, parentPath, siblings);
        final branches = _bookmarkAt(
          withoutNode,
          grandparentPath,
        ).children.toList()..insert(parentPath.last + 1, node);
        next = _withBookmarkChildren(withoutNode, grandparentPath, branches);
    }
    return _commitOutline(file, next) ? node : null;
  }

  /// Set numbering for zero-based physical pages [firstPage] through [lastPage]
  /// inclusive. Existing labels before and after the edit are preserved.
  bool setPageLabelRange({
    required int firstPage,
    required int lastPage,
    required PdfPageLabelStyle style,
    String prefix = '',
    int start = 1,
  }) {
    final file = _file;
    if (file == null || !canEditNavigation) return false;
    final List<PdfPageLabelRange> next;
    try {
      next = file.pageLabelRangesFor(
        firstPage,
        lastPage,
        style: style,
        prefix: prefix,
        start: start,
      );
    } on ArgumentError {
      return false;
    }
    return _commitPageLabels(file, next);
  }

  /// Restore physical numbering on the full PDF or one inclusive page range.
  bool resetPageLabels({int? firstPage, int? lastPage}) {
    final file = _file;
    if (file == null || !canEditNavigation) return false;
    if (firstPage == null && lastPage == null) {
      return _commitPageLabels(file, const []);
    }
    if (firstPage == null || lastPage == null) return false;
    return setPageLabelRange(
      firstPage: firstPage,
      lastPage: lastPage,
      style: PdfPageLabelStyle.decimal,
      start: firstPage + 1,
    );
  }

  PdfOutlineNode? _replaceBookmark(
    PdfFile file,
    PdfOutlineNode node,
    PdfOutlineNode changed,
  ) {
    final root = file.outline;
    if (root == null) return null;
    final path = _bookmarkPath(root, node);
    if (path == null) return null;
    final parentPath = path.sublist(0, path.length - 1);
    final siblings = _bookmarkAt(root, parentPath).children.toList();
    siblings[path.last] = changed;
    final next = _withBookmarkChildren(root, parentPath, siblings);
    return _commitOutline(file, next) ? _bookmarkAt(file.outline!, path) : null;
  }

  bool _commitOutline(PdfFile file, PdfOutlineNode root) {
    final before = file.outline;
    final after = root.children.isEmpty ? null : root;
    return _commitFileEdit(
      file,
      permitted: () => canEditNavigation,
      apply: () => file.replaceOutline(after),
      revert: () => file.replaceOutline(before),
    );
  }

  bool _commitPageLabels(PdfFile file, List<PdfPageLabelRange> after) {
    final before = file.pageLabelRanges;
    bool apply(List<PdfPageLabelRange> ranges) {
      if (!file.replacePageLabelRanges(ranges)) return false;
      // These edits change metadata only. Keep the display list container and
      // all paint operations so the renderer can retain decoded images/tiles.
      for (var index = 0; index < _lists.length; index++) {
        final old = _lists[index];
        final page = file.pageAt(index);
        if (page.label == old.page.label) continue;
        _lists[index] = old.withPage(page);
      }
      return true;
    }

    return _commitFileEdit(
      file,
      permitted: () => canEditNavigation,
      apply: () => apply(after),
      revert: () => apply(before),
    );
  }

  bool _commitFileEdit(
    PdfFile file, {
    required bool Function() permitted,
    required bool Function() apply,
    required VoidCallback revert,
  }) {
    try {
      if (!apply()) return false;
    } on ArgumentError {
      return false;
    }
    commands.commit(
      _PdfFileEditCommand(
        canRun: () => identical(_file, file) && permitted(),
        apply: apply,
        revert: revert,
      ),
    );
    return true;
  }

  bool _validBookmarkPage(PdfFile file, int? page) =>
      page == null || page >= 0 && page < file.pageCount;

  PdfDestination? _bookmarkPageStart(PdfFile file, int? index) {
    if (index == null) return null;
    final page = file.pageAt(index);
    final point = PdfPageView.fromView(page, 0, 0);
    return PdfDestination(
      pageIndex: index,
      left: page.cropBox.llx + point.x,
      top: page.cropBox.ury - point.y,
    );
  }

  PdfDestination? _currentBookmarkDestination(PdfFile file) {
    if (pageIndex < 0 || pageIndex >= file.pageCount) return null;
    final point = _retainedPdfPoint();
    if (point == null) return null;
    final crop = file.pageAt(pageIndex).cropBox;
    return PdfDestination(
      pageIndex: pageIndex,
      left: point.dx.clamp(crop.llx, crop.urx),
      top: point.dy.clamp(crop.lly, crop.ury),
      zoom: viewport.scale,
    );
  }

  List<int>? _bookmarkPath(PdfOutlineNode root, PdfOutlineNode bookmark) {
    final path = <int>[];
    bool visit(PdfOutlineNode branch) {
      for (var index = 0; index < branch.children.length; index++) {
        final child = branch.children[index];
        path.add(index);
        if (identical(child, bookmark) || visit(child)) return true;
        path.removeLast();
      }
      return false;
    }

    return visit(root) ? path : null;
  }

  PdfOutlineNode _bookmarkAt(PdfOutlineNode root, List<int> path) {
    var node = root;
    for (final index in path) {
      node = node.children[index];
    }
    return node;
  }

  bool _canMoveBookmark(
    PdfOutlineNode root,
    List<int> path,
    PdfBookmarkMove move,
  ) => switch (move) {
    PdfBookmarkMove.up || PdfBookmarkMove.indent => path.last > 0,
    PdfBookmarkMove.down =>
      path.last + 1 <
          _bookmarkAt(root, path.sublist(0, path.length - 1)).children.length,
    PdfBookmarkMove.outdent => path.length > 1,
  };

  PdfOutlineNode _withBookmarkChildren(
    PdfOutlineNode root,
    List<int> path,
    List<PdfOutlineNode> children,
  ) {
    PdfOutlineNode replace(PdfOutlineNode node, int depth) {
      if (depth == path.length) {
        return node.copyWith(children: children);
      }
      final index = path[depth];
      final siblings = node.children.toList();
      siblings[index] = replace(siblings[index], depth + 1);
      return node.copyWith(children: siblings);
    }

    return replace(root, 0);
  }

  /// highlightSelection API.
  void highlightSelection({int color = 0x66FFE066}) {
    markSelection('Highlight', color: color);
  }

  /// Mark up the current selection with a highlight, line, or squiggle.
  void markSelection(String subtype, {int? color}) {
    final PdfFile? file = _file;
    final PdfTextSelection? range = selection;
    if (file == null ||
        range == null ||
        range.isCollapsed ||
        !const {
          'Highlight',
          'StrikeOut',
          'Underline',
          'Squiggly',
        }.contains(subtype) ||
        !canEditPdfDocument) {
      return;
    }
    if (file.permissions != null && !file.permissions!.canAnnotate) {
      return;
    }
    final List<({int page, Rect rect})> boxes = range.boxes(_lists);
    if (boxes.isEmpty) {
      return;
    }
    final edits = <_PdfAnnotCommand>[];
    for (final ({int page, Rect rect}) item in boxes) {
      final Rect box = item.rect;
      edits.add(
        _PdfAnnotCommand(
          file,
          item.page,
          PdfAnnot(
            id: 0,
            subtype: subtype,
            rect: PdfRect(
              x: box.left,
              y: box.top,
              width: box.width,
              height: box.height,
            ),
            quads: <PdfQuad>[
              PdfQuad(
                x1: box.left,
                y1: box.top,
                x2: box.right,
                y2: box.top,
                x3: box.right,
                y3: box.bottom,
                x4: box.left,
                y4: box.bottom,
              ),
            ],
            color: color ?? (subtype == 'Highlight' ? 0x66FFE066 : 0xFFBD2C2C),
          ),
        ),
      );
    }
    _addAnnotations(file, edits);
  }

  /// addNote API.
  void addNote(PdfRect rect, String text) {
    final PdfFile? file = _file;
    if (file == null ||
        !canEditPdfDocument ||
        rect.width <= 0 ||
        rect.height <= 0 ||
        !rect.x.isFinite ||
        !rect.y.isFinite ||
        !rect.width.isFinite ||
        !rect.height.isFinite) {
      return;
    }
    _addAnnotations(file, [
      _PdfAnnotCommand(
        file,
        pageIndex,
        PdfAnnot(id: 0, subtype: 'Text', rect: rect, contents: text),
      ),
    ]);
  }

  /// addInk API.
  void addInk(List<PdfPoint> points) {
    final PdfFile? file = _file;
    if (file == null ||
        points.length < 2 ||
        !canEditPdfDocument ||
        points.any((point) => !point.x.isFinite || !point.y.isFinite)) {
      return;
    }
    var minX = points.first.x, minY = points.first.y, maxX = minX, maxY = minY;
    for (final PdfPoint p in points) {
      if (p.x < minX) minX = p.x;
      if (p.y < minY) minY = p.y;
      if (p.x > maxX) maxX = p.x;
      if (p.y > maxY) maxY = p.y;
    }
    if (![maxX - minX, maxY - minY].every((value) => value.isFinite) ||
        (minX == maxX && minY == maxY)) {
      return;
    }
    const inset = 1.0;
    _addAnnotations(file, [
      _PdfAnnotCommand(
        file,
        pageIndex,
        PdfAnnot(
          id: 0,
          subtype: 'Ink',
          color: 0xFF24486E,
          rect: PdfRect(
            x: minX - inset,
            y: minY - inset,
            width: maxX - minX + inset * 2,
            height: maxY - minY + inset * 2,
          ),
          ink: [List<PdfPoint>.unmodifiable(points)],
        ),
      ),
    ]);
  }

  void _addAnnotations(PdfFile file, List<_PdfAnnotCommand> edits) {
    final batch = CompositeCommand(edits);
    final pages = edits.map((edit) => edit.page).toSet();
    commands.commit(
      _PdfFileEditCommand(
        canRun: () => canEditPdfDocument && identical(_file, file),
        apply: () {
          batch.execute();
          _refreshAnnotationPages(file, pages);
        },
        revert: () {
          batch.undo();
          _refreshAnnotationPages(file, pages);
        },
        applied: false,
      ),
    );
  }

  void _refreshAnnotationPages(PdfFile file, Iterable<int> pages) {
    final lists = _lists.toList();
    for (final page in pages) {
      lists[page] = file.deferredDisplayList(page);
    }
    _lists = lists;
  }

  /// setFieldValue API.
  void setFieldValue(String name, String value) =>
      setFieldValues({name: value});

  /// Apply a group of form edits through one undo command.
  bool setFieldValues(Map<String, String> values) {
    final file = _file;
    if (file == null || !canEditPdfDocument || values.isEmpty) return false;
    final fields = file.form.namedFields;
    final changes = <PdfFormField, (String, String)>{};
    for (final entry in values.entries) {
      final field = fields[entry.key];
      if (field == null || !field.canEdit || !field.acceptsValue(entry.value)) {
        return false;
      }
      if (field.value != entry.value) {
        changes[field] = (field.value, entry.value);
      }
    }
    if (changes.isEmpty) return false;
    final pages = {
      for (final field in changes.keys) ...[
        field.pageIndex,
        ...field.widgets.map((widget) => widget.pageIndex),
      ],
    };
    void update(bool edited) {
      for (final entry in changes.entries) {
        entry.key.value = edited ? entry.value.$2 : entry.value.$1;
      }
      final lists = _lists.toList();
      for (final page in pages) {
        if (page < 0 || page >= lists.length) continue;
        lists[page] = file.displayList(page);
      }
      _lists = lists;
      _clearTextInteraction();
    }

    commands.commit(
      _PdfFileEditCommand(
        canRun: () => canEditPdfDocument && identical(_file, file),
        apply: () => update(true),
        revert: () => update(false),
        applied: false,
      ),
    );
    return true;
  }

  /// Deletes an existing page and keeps the view on the same surviving page.
  void deletePageAt(int index) {
    final file = _file;
    if (file == null ||
        !canEditPdfDocument ||
        index < 0 ||
        index >= pageCount ||
        pageCount <= 1) {
      return;
    }
    final anchor = _pageAnchor;
    final previous = pageIndex;
    file.deletePage(index);
    _refreshPageStructure(
      file,
      index < previous ? previous - 1 : previous,
      index == previous ? Offset.zero : anchor,
    );
  }

  /// Inserts a blank page without moving away from the current page.
  void insertBlankPage(int index) {
    final file = _file;
    if (file == null || !canEditPdfDocument) return;
    final at = index.clamp(0, pageCount);
    final anchor = _pageAnchor;
    final target = at <= pageIndex ? pageIndex + 1 : pageIndex;
    file.insertBlankPage(at);
    _refreshPageStructure(file, target, anchor);
  }

  Offset get _pageAnchor =>
      viewport.origin - _paperOrigin(pageIndex, viewport.scale);

  void _refreshPageStructure(PdfFile file, int target, Offset anchor) {
    _stopZoomAnimation();
    _lists = file.deferredDisplayLists();
    _clearNavigationHistory();
    _clearTextInteraction();
    pageIndex = target.clamp(0, mathMax(0, pageCount - 1));
    viewport.origin = _paperOrigin(pageIndex, viewport.scale) + anchor;
    _clampViewport();
    commands.clear();
  }

  /// rotatePage API.
  void rotateCurrentPage(int degrees) => rotatePageAt(pageIndex, degrees);

  /// Rotate [index] by [degrees] and rebuild the display lists.
  void rotatePageAt(int index, int degrees) {
    final file = _file;
    if (file == null ||
        index < 0 ||
        index >= pageCount ||
        degrees % 90 != 0 ||
        !canEditPdfDocument ||
        file.permissions?.canModify == false) {
      return;
    }
    final before = file.pageAt(index).rotate;
    final after = ((before + degrees) % 360 + 360) % 360;
    if (after == before) return;
    void apply(int rotation) {
      file.rotatePage(index, rotation - file.pageAt(index).rotate);
      final anchor = _pageAnchor;
      _stopZoomAnimation();
      _lists = _lists.toList()
        ..[index] = _lists[index].withPage(file.pageAt(index));
      _clearNavigationHistory();
      viewport.origin = _paperOrigin(pageIndex, viewport.scale) + anchor;
      _clampViewport();
    }

    commands.commit(
      _PdfFileEditCommand(
        canRun: () => canEditPdfDocument && identical(_file, file),
        apply: () => apply(after),
        revert: () => apply(before),
        applied: false,
      ),
    );
  }

  /// Remove a markup annotation, undoable.
  void deleteAnnot(int page, PdfAnnot annot) {
    final PdfFile? file = _file;
    if (file == null ||
        !canEditPdfDocument ||
        page < 0 ||
        page >= pageCount ||
        file.permissions?.canAnnotate == false) {
      return;
    }
    final annotations = file.pageRec(page).annots;
    final index = annotations.indexWhere((item) => item.id == annot.id);
    if (index < 0) return;
    commands.commit(
      _PdfRemoveAnnotCommand(file, page, index, annotations[index], () {
        _refreshAnnotationPages(file, [page]);
        _clearTextInteraction();
      }),
    );
  }

  /// mergeFrom API.
  void mergeFrom(PdfFile other) {
    final file = _file;
    if (file == null ||
        !canEditPdfDocument ||
        other.encrypted ||
        other.pageCount == 0) {
      return;
    }
    final anchor = _pageAnchor;
    file.appendPages(other);
    _refreshPageStructure(file, pageIndex, anchor);
  }

  /// extractPages API.
  Uint8List? extractPages(List<int> indices) =>
      _file?.encrypted == true ? null : _file?.extractPages(indices);

  /// exportXfdf API.
  String exportXfdf() {
    final PdfFile? file = _file;
    if (file == null || file.encrypted) {
      return '';
    }
    return PdfXfdf.exportXml(file);
  }

  /// importXfdf API.
  void importXfdf(String xml) {
    final PdfFile? file = _file;
    if (file == null || !canEditPdfDocument) {
      return;
    }
    if (!PdfXfdf.importXml(file, xml)) return;
    _lists = file.deferredDisplayLists();
    _clearTextInteraction();
    _recordContentChange();
  }

  /// redactSelection API.
  void redactSelection({PdfRedactMode mode = PdfRedactMode.visual}) {
    final PdfFile? file = _file;
    final PdfTextSelection? range = selection;
    if (file == null ||
        range == null ||
        range.isCollapsed ||
        !canEditPdfDocument) {
      return;
    }
    final List<({int page, Rect rect})> boxes = range.boxes(_lists);
    if (boxes.isEmpty) return;
    for (final ({int page, Rect rect}) item in boxes) {
      file.redactRect(
        item.page,
        PdfRect(
          x: item.rect.left,
          y: item.rect.top,
          width: item.rect.width,
          height: item.rect.height,
        ),
        mode: mode,
      );
    }
    _refreshAnnotationPages(file, boxes.map((box) => box.page).toSet());
    _recordContentChange();
  }

  /// saveBytes API.
  Uint8List saveBytes() {
    final PdfFile? file = _file;
    if (file == null) {
      return Uint8List(0);
    }
    return _encodePdfSnapshot(file);
  }

  /// Encodes without committing save state or changing the editable PDF model.
  Future<Uint8List> saveBytesAsync() async {
    final PdfFile? file = _file;
    if (file == null) return Uint8List(0);
    return compute<PdfFile, Uint8List>(_encodePdfSnapshot, file);
  }

  /// Captures the current source for private raster redaction staging.
  ///
  /// The source still contains sensitive content and is never the export.
  Future<Uint8List> redactionSourceBytesAsync() async {
    final file = _file;
    if (file == null) return Uint8List(0);
    if (!file.isDirty) {
      if (file.encrypted) {
        throw UnsupportedError('Redaction requires an unencrypted PDF');
      }
      return file.originalBytes;
    }
    return compute(PdfIncrementalSave.redactionSource, file);
  }

  /// undo API.
  void undo() {
    if (canUndo) {
      commands.undo();
    }
  }

  /// redo API.
  void redo() {
    if (canRedo) {
      commands.redo();
    }
  }
}

/// A file edit that has already passed initial validation and application.
class _PdfFileEditCommand implements OfficeCommand {
  _PdfFileEditCommand({
    required this.canRun,
    required this.apply,
    required this.revert,
    bool applied = true,
  }) : _alreadyApplied = applied;

  final bool Function() canRun;
  final VoidCallback apply;
  final VoidCallback revert;
  bool _alreadyApplied;

  @override
  void execute() {
    if (_alreadyApplied) {
      _alreadyApplied = false;
    } else {
      apply();
    }
  }

  @override
  void undo() => revert();

  @override
  OfficeCommand invert() => _PdfFileEditCommand(
    canRun: canRun,
    apply: revert,
    revert: apply,
    applied: false,
  );
}

// The incremental writer keeps its PDF object allocations local. Saving
// captures bytes for this revision without changing editor state.
Uint8List _encodePdfSnapshot(PdfFile file) =>
    PdfIncrementalSave.write(originalBytes: file.originalBytes, file: file);

List<PdfReadingBlock> _readPdfBlocks(_PdfReadingInput input) =>
    PdfExtract.readingBlocksFromLists(
      structure: input.structure,
      pageCount: input.pageCount,
      language: input.language,
      redactions: input.redactions,
      lists: input.lists,
    );

class _PdfRemoveAnnotCommand implements OfficeCommand {
  _PdfRemoveAnnotCommand(
    this.file,
    this.page,
    this.index,
    this.annot,
    this.refresh,
  );

  final PdfFile file;
  final int page;
  final int index;
  final PdfAnnot annot;
  final VoidCallback refresh;

  @override
  void execute() {
    file.removeAnnot(page, annot.id);
    refresh();
  }

  @override
  void undo() {
    file.restoreAnnot(page, index, annot);
    refresh();
  }

  @override
  OfficeCommand invert() => _PdfFileEditCommand(
    canRun: () => true,
    apply: undo,
    revert: execute,
    applied: false,
  );
}

class _PdfAnnotCommand implements OfficeCommand {
  _PdfAnnotCommand(this.file, this.page, this.annot);

  final PdfFile file;
  final int page;
  final PdfAnnot annot;
  PdfAnnot? _created;
  int? _index;

  @override
  void execute() {
    final created = _created;
    if (created == null) {
      _index = file.pageRec(page).annots.length;
      _created = file.addAnnot(page, annot);
    } else {
      file.restoreAnnot(page, _index!, created);
    }
  }

  @override
  void undo() {
    final created = _created;
    if (created != null) file.removeAnnot(page, created.id);
  }

  @override
  OfficeCommand invert() => this;
}
