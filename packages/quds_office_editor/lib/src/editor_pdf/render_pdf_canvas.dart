import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:quds_office_engine/pdf_file.dart';

import '../core/virtual_viewport.dart';
import '../core/viewport_scroll_motion.dart';
import '../embed/office_context_menu.dart';
import '../embed/office_theme.dart';
import 'paint_pdf_display_list.dart';
import 'pdf_font_faces.dart';
import 'pdf_find.dart';
import 'pdf_page_layout.dart';
import 'pdf_page_rotation.dart';
import 'pdf_raster.dart';
import 'pdf_text_selection.dart';

/// Leaf canvas for PDF pages.
class PdfCanvasView extends LeafRenderObjectWidget {
  /// PdfCanvasView API.
  const PdfCanvasView({
    super.key,
    required this.lists,
    required this.viewport,
    required this.scale,
    required this.config,
    this.selection,
    this.findMarks = const <PdfFindMark>[],
    this.findIndex = -1,
    this.annots = const <List<PdfAnnot>>[],
    this.pageAnnotations,
    this.editing = false,
    this.enableSwipe = true,
    this.swipeHorizontal = false,
    this.pageFling = true,
    this.pageSnap = false,
    this.showScrollIndicators = true,
    this.nightMode = false,
    this.backgroundColor,
    this.onChanged,
    this.onZoomBy,
    this.onFollowLink,
    this.onSelectText,
    this.onAnnotTap,
    this.onContextMenu,
    this.onRender,
    this.onPageError,
    this.onDraw,
    this.onGestureSettled,
  });

  /// lists API.
  final List<PdfDisplayList> lists;

  /// viewport API.
  final VirtualViewport viewport;

  /// Logical zoom (1 = 100%). Passed explicitly so the RenderBox dirties.
  final double scale;

  /// config API.
  final OfficeSurfaceConfig config;

  /// selection API.
  final PdfTextSelection? selection;

  /// findMarks API.
  final List<PdfFindMark> findMarks;

  /// Active search hit, or -1.
  final int findIndex;

  /// annots API.
  final List<List<PdfAnnot>> annots;

  /// Supplies annotations for the individual page being painted or hit tested.
  final List<PdfAnnot> Function(int page)? pageAnnotations;

  /// editing API.
  final bool editing;

  /// When false, pan and wheel scroll are ignored (Ctrl+zoom still works).
  final bool enableSwipe;

  /// Stack pages left-to-right.
  final bool swipeHorizontal;

  /// Keep scroll momentum after pointer-up.
  final bool pageFling;

  /// Align to nearest page when a gesture settles.
  final bool pageSnap;

  /// Show the overlay scrollbar.
  final bool showScrollIndicators;

  /// Invert page rasters for dark reading.
  final bool nightMode;

  /// Canvas chrome behind the paper.
  final Color? backgroundColor;

  /// onChanged API.
  final VoidCallback? onChanged;

  /// Ctrl/meta+wheel zoom — [factor] and content-space [focal].
  /// Pass [animate]: false for continuous pinch updates.
  final void Function(double factor, Offset focal, {bool animate})? onZoomBy;

  /// onFollowLink API.
  final void Function(PdfLinkAction action)? onFollowLink;

  /// onSelectText API.
  final void Function(PdfTextSelection? range)? onSelectText;

  /// onAnnotTap API.
  final void Function(int page, PdfAnnot annot)? onAnnotTap;

  /// Right-click on a page or the canvas gutter.
  final void Function(PdfContextHit hit)? onContextMenu;

  /// Fired when a page raster finishes.
  final void Function(int page)? onRender;

  /// Fired when a page raster fails.
  final void Function(int page, Object error)? onPageError;

  /// Optional host overlay after a page is painted.
  final void Function(Canvas canvas, Size size, int page)? onDraw;

  /// Fired after pan/fling settles (for page snap).
  final VoidCallback? onGestureSettled;

  @override
  RenderObject createRenderObject(BuildContext context) {
    return RenderPdfCanvas(
      lists: lists,
      viewport: viewport,
      scale: scale,
      config: config,
      selection: selection,
      findMarks: findMarks,
      findIndex: findIndex,
      annots: annots,
      pageAnnotations: pageAnnotations,
      editing: editing,
      enableSwipe: enableSwipe,
      swipeHorizontal: swipeHorizontal,
      pageFling: pageFling,
      pageSnap: pageSnap,
      showScrollIndicators: showScrollIndicators,
      nightMode: nightMode,
      backgroundColor: backgroundColor,
      onChanged: onChanged,
      onZoomBy: onZoomBy,
      onFollowLink: onFollowLink,
      onSelectText: onSelectText,
      onAnnotTap: onAnnotTap,
      onContextMenu: onContextMenu,
      onRender: onRender,
      onPageError: onPageError,
      onDraw: onDraw,
      onGestureSettled: onGestureSettled,
    );
  }

  @override
  void updateRenderObject(BuildContext context, RenderPdfCanvas renderObject) {
    renderObject
      ..lists = lists
      ..viewport = viewport
      ..scale = scale
      ..config = config
      ..selection = selection
      ..findMarks = findMarks
      .._indexedFindMarks = null
      .._findIndices = const {}
      ..findIndex = findIndex
      ..annots = annots
      ..pageAnnotations = pageAnnotations
      ..editing = editing
      ..enableSwipe = enableSwipe
      ..swipeHorizontal = swipeHorizontal
      ..pageFling = pageFling
      ..pageSnap = pageSnap
      ..showScrollIndicators = showScrollIndicators
      ..nightMode = nightMode
      ..backgroundColor = backgroundColor
      ..onChanged = onChanged
      ..onZoomBy = onZoomBy
      ..onFollowLink = onFollowLink
      ..onSelectText = onSelectText
      ..onAnnotTap = onAnnotTap
      ..onContextMenu = onContextMenu
      ..onRender = onRender
      ..onPageError = onPageError
      ..onDraw = onDraw
      ..onGestureSettled = onGestureSettled;
    renderObject.markNeedsPaint();
  }
}

/// Class RenderPdfCanvas.
class RenderPdfCanvas extends RenderBox implements MouseTrackerAnnotation {
  /// RenderPdfCanvas API.
  RenderPdfCanvas({
    required this._lists,
    required this._viewport,
    required this._scale,
    required this._config,
    this._selection,
    this.findMarks = const <PdfFindMark>[],
    this.findIndex = -1,
    this.annots = const <List<PdfAnnot>>[],
    this.pageAnnotations,
    this.editing = false,
    this.enableSwipe = true,
    this._swipeHorizontal = false,
    this.pageFling = true,
    this.pageSnap = false,
    this.showScrollIndicators = true,
    this.nightMode = false,
    this.backgroundColor,
    this.onChanged,
    this.onZoomBy,
    this.onFollowLink,
    this.onSelectText,
    this.onAnnotTap,
    this.onContextMenu,
    this.onRender,
    this.onPageError,
    this.onDraw,
    this.onGestureSettled,
  });

  List<PdfDisplayList> _lists;
  VirtualViewport _viewport;
  double _scale;
  OfficeSurfaceConfig _config;
  bool _disposed = false;
  late final _scrollMotion = ViewportScrollMotion(
    _panViewport,
    () => _viewport.origin,
    wheelDuration: const Duration(milliseconds: 100),
  );
  bool _scrollCallbackPending = false;
  late final VoidCallback _fontReadyListener = _onFontReady;

  PdfTextSelection? _selection;
  PdfTextSelection? _cachedSelection;
  final _selectionBoxes = <int, List<Rect>>{};
  List<PdfFindMark>? _indexedFindMarks;
  Map<int, List<int>> _findIndices = const {};
  final _currentFindPaint = Paint()..color = const Color(0x99F59E0B);
  final _otherFindPaint = Paint()..color = const Color(0x55C9A227);

  List<Rect> _selectionBoxesFor(PdfTextSelection? selection, int page) {
    if (!identical(selection, _cachedSelection)) {
      _cachedSelection = selection;
      _selectionBoxes.clear();
    }
    if (selection == null || selection.isCollapsed) return const [];
    final cached = _selectionBoxes.remove(page);
    if (cached != null) {
      _selectionBoxes[page] = cached;
      return cached;
    }
    final boxes = [
      for (final box in selection.boxes(_lists, page: page)) box.rect,
    ];
    if (_selectionBoxes.length >= _maxRetainedPages) {
      _selectionBoxes.remove(_selectionBoxes.keys.first);
    }
    return _selectionBoxes[page] = boxes;
  }

  Iterable<int> _findMarksFor(int page) {
    final marks = findMarks;
    if (marks.isEmpty) return const [];
    if (marks is PdfFindResults) return marks.indicesOnPage(page);
    if (!identical(_indexedFindMarks, findMarks)) {
      _indexedFindMarks = findMarks;
      final hits = <int, List<int>>{};
      for (var index = 0; index < findMarks.length; index++) {
        (hits[findMarks[index].page] ??= []).add(index);
      }
      _findIndices = hits;
    }
    return _findIndices[page] ?? const [];
  }

  /// selection API.
  PdfTextSelection? get selection => _selection;

  set selection(PdfTextSelection? value) {
    _selection = value;
    if (!_selecting) {
      _live = null;
      _anchor = null;
    }
    markNeedsPaint();
  }

  /// findMarks API.
  List<PdfFindMark> findMarks;

  /// Active search hit, or -1.
  int findIndex;

  /// annots API.
  List<List<PdfAnnot>> annots;
  List<PdfAnnot> Function(int page)? pageAnnotations;

  List<PdfAnnot> _annotationsAt(int page) =>
      pageAnnotations?.call(page) ??
      (page < annots.length ? annots[page] : const <PdfAnnot>[]);

  /// editing API.
  bool editing;

  /// When false, pan and wheel scroll are ignored (Ctrl+zoom still works).
  bool enableSwipe;

  /// Stack pages left-to-right.
  bool _swipeHorizontal;
  bool get swipeHorizontal => _swipeHorizontal;
  set swipeHorizontal(bool value) {
    if (_swipeHorizontal == value) return;
    _swipeHorizontal = value;
    _scrollMotion.stop();
    _stopFling();
    markNeedsLayout();
  }

  /// Keep scroll momentum after pointer-up.
  bool pageFling;

  /// Align to nearest page when a gesture settles.
  bool pageSnap;

  /// Show the overlay scrollbar.
  bool showScrollIndicators;

  /// Invert page rasters for dark reading.
  bool nightMode;

  /// Canvas chrome behind the paper.
  Color? backgroundColor;

  /// onChanged API.
  VoidCallback? onChanged;

  /// Ctrl/meta+wheel zoom — [factor] and content-space [focal].
  /// Pass [animate]: false for continuous pinch updates.
  void Function(double factor, Offset focal, {bool animate})? onZoomBy;

  /// onFollowLink API.
  void Function(PdfLinkAction action)? onFollowLink;

  /// onSelectText API.
  void Function(PdfTextSelection? range)? onSelectText;

  /// onAnnotTap API.
  void Function(int page, PdfAnnot annot)? onAnnotTap;

  /// onContextMenu API.
  void Function(PdfContextHit hit)? onContextMenu;

  /// Fired when a page raster finishes.
  void Function(int page)? onRender;

  /// Fired when a page raster fails.
  void Function(int page, Object error)? onPageError;

  /// Optional host overlay after a page is painted.
  void Function(Canvas canvas, Size size, int page)? onDraw;

  /// Fired after pan/fling settles (for page snap).
  VoidCallback? onGestureSettled;

  final _images = <PdfRasterKey, ui.Image>{};
  final _decoding = <PdfRasterKey>{};
  final _failedImages = <PdfRasterKey>{};
  final _visibleImages = <PdfRasterKey>{};
  final _pageAssets = <int, ({List<PdfDrawImage> images, Set<Uint8List> fonts})>{};
  int _decodedPixels = 0;
  var _imageEpoch = 0;
  final _pageBackdrops = <(Size, Color, Color), ui.Picture>{};
  final _tiles = <int, _PageTile>{};
  final _failedRasters = <int, double>{};
  Set<int> _rasterWanted = const {};
  int _rasterPixels = 0;
  bool _rasterInFlight = false;
  static const _maxRasterPixels = 18 * 1024 * 1024;
  static const _maxDecodedPixels = 16 * 1024 * 1024;
  static const _maxRetainedPages = 8;
  static const _nightFilter = ColorFilter.matrix(<double>[
    -1,
    0,
    0,
    0,
    255,
    0,
    -1,
    0,
    0,
    255,
    0,
    0,
    -1,
    0,
    255,
    0,
    0,
    0,
    1,
    0,
  ]);
  Timer? _zoomSettle;
  var _previewZoom = false;
  var _tileEpoch = 0;
  PanGestureRecognizer? _pan;
  var _panningSelection = false;
  var _scrollDrag = false;
  int? _scrollPageTip;
  String? _scrollTipText;
  TextPainter? _scrollTipPainter;
  Offset? _hoverLocal;
  var _selecting = false;
  PdfTextSelection? _live;
  PdfTextHit? _anchor;
  Offset? _downLocal;
  DateTime? _downAt;
  var _clickCount = 0;
  PdfLinkAction? _pendingLink;
  Offset _linkPressPosition = Offset.zero;
  var _activatedLink = false;

  /// Destination page shown in the desktop hover card, or null.
  int? _previewPage;
  var _panZoomScale = 1.0;
  Offset _flingVelocity = Offset.zero;
  Offset _flingOrigin = Offset.zero;
  double _flingScale = 1;
  var _flinging = false;
  Duration? _lastFlingFrame;

  @override
  bool get isRepaintBoundary => true;

  double get _viewScale => PdfPageLayout.viewScale(_viewport.scale);

  Size get _contentSize => PdfPageLayout.contentSize(
    _lists,
    _viewport.scale,
    horizontal: swipeHorizontal,
  );

  double get _maxScrollY => math.max(0, _contentSize.height - size.height);

  double get _maxScrollX => math.max(0, _contentSize.width - size.width);

  bool get _scrollBarVisible =>
      showScrollIndicators &&
      (swipeHorizontal ? _maxScrollX > 0 : _maxScrollY > 0);

  Rect get _vTrack {
    if (swipeHorizontal) {
      return Rect.fromLTWH(
        0,
        size.height - PdfPageLayout.scrollBar,
        size.width,
        PdfPageLayout.scrollBar,
      );
    }
    return Rect.fromLTWH(
      size.width - PdfPageLayout.scrollBar,
      0,
      PdfPageLayout.scrollBar,
      size.height,
    );
  }

  /// lists API.
  set lists(List<PdfDisplayList> value) {
    if (identical(_lists, value)) {
      return;
    }
    _stopFling();
    _scrollMotion.stop();
    _lists = value;
    _selectionBoxes.clear();
    _clearImages();
    _clearTiles();
    _live = null;
    _anchor = null;
    _selecting = false;
    markNeedsLayout();
    markNeedsPaint();
  }

  /// viewport API.
  set viewport(VirtualViewport value) {
    final bool scaleChanged =
        !identical(_viewport, value) ||
        _scale != value.scale ||
        _viewport.scale != value.scale;
    _viewport = value;
    _scale = value.scale;
    if (scaleChanged) {
      _scrollMotion.stop();
      _noteZoomInteraction();
      markNeedsLayout();
    }
    markNeedsPaint();
  }

  /// scale API.
  set scale(double value) {
    if (_scale == value && _viewport.scale == value) {
      return;
    }
    final bool zoomed = (_scale - value).abs() > 1e-9;
    _scale = value;
    if (_viewport.scale != value) {
      _viewport.setScale(value);
    }
    if (zoomed) {
      _noteZoomInteraction();
    }
    markNeedsLayout();
    markNeedsPaint();
  }

  /// config API.
  set config(OfficeSurfaceConfig value) {
    _config = value;
    markNeedsPaint();
  }

  @override
  bool hitTestSelf(Offset position) {
    _hoverLocal = position;
    _syncLinkPreview();
    return true;
  }

  @override
  MouseCursor get cursor => _cursorFor(_hoverLocal);

  @override
  PointerEnterEventListener? get onEnter => null;

  @override
  PointerExitEventListener? get onExit => (_) {
    _hoverLocal = null;
    if (_previewPage != null) {
      _previewPage = null;
      markNeedsPaint();
    }
  };

  @override
  bool get validForMouseTracker => attached;

  bool get _canSelect =>
      _config.allowsSelection || _config.mode == OfficeInteractionMode.viewing;

  MouseCursor _cursorFor(Offset? local) {
    if (local == null) {
      return SystemMouseCursors.basic;
    }
    if (_scrollBarVisible && _vTrack.contains(local)) {
      return SystemMouseCursors.grab;
    }
    if (_selecting) {
      return SystemMouseCursors.text;
    }
    final _PageHit? page = _pageHit(local);
    if (page == null) {
      return SystemMouseCursors.basic;
    }
    if (_hotspotAt(page) != null) {
      return SystemMouseCursors.click;
    }
    if (_canSelect && _textHit(page) != null) {
      return SystemMouseCursors.text;
    }
    return SystemMouseCursors.basic;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _ensureRecognizers();
    // Detach unsubscribes from pending fonts. A retained layer may otherwise
    // survive reparenting without another paint, so warm those listeners
    // again and refresh fonts that completed while this canvas was detached.
    markNeedsPaint();
  }

  @override
  void detach() {
    PdfFontFaces.removeListener(_fontReadyListener);
    _zoomSettle?.cancel();
    _zoomSettle = null;
    _flinging = false;
    _scrollMotion.stop();
    _pan?.dispose();
    _pan = null;
    super.detach();
  }

  @override
  void performLayout() {
    size = constraints.hasBoundedWidth && constraints.hasBoundedHeight
        ? constraints.biggest
        : constraints.constrain(_contentSize);
    if (!size.width.isFinite || !size.height.isFinite) {
      size = constraints.constrain(const Size(800, 600));
    }
    _viewport.extent = size;
    _viewport.clampTo(content: _contentSize, view: size);
  }

  double _pageLeft(PdfDisplayList list) {
    if (swipeHorizontal) {
      return 0;
    }
    return PdfPageLayout.crossStart(
      list.page.width * _viewScale,
      size.width,
      inset: PdfPageLayout.gutter,
      showScrollIndicators: showScrollIndicators,
    );
  }

  double _pageTop(PdfDisplayList list) {
    if (!swipeHorizontal) {
      return 0;
    }
    return PdfPageLayout.crossStart(
      list.page.height * _viewScale,
      size.height,
      inset: PdfPageLayout.gap,
      showScrollIndicators: showScrollIndicators,
    );
  }

  Rect get _vThumb {
    if (swipeHorizontal) {
      final double maxX = _maxScrollX;
      final double trackW = _vTrack.width;
      final double thumbW =
          (_contentSize.width <= 0
                  ? 22.0
                  : trackW *
                        (size.width / math.max(size.width, _contentSize.width)))
              .clamp(22.0, trackW);
      final double x = maxX <= 0
          ? 0
          : (trackW - thumbW) * (_viewport.origin.dx / maxX);
      return Rect.fromLTWH(x, _vTrack.top + 2, thumbW, _vTrack.height - 4);
    }
    final double maxY = _maxScrollY;
    final double trackH = _vTrack.height;
    final double thumbH =
        (_contentSize.height <= 0
                ? 22.0
                : trackH *
                      (size.height /
                          math.max(size.height, _contentSize.height)))
            .clamp(22.0, trackH);
    final double y = maxY <= 0
        ? 0
        : (trackH - thumbH) * (_viewport.origin.dy / maxY);
    return Rect.fromLTWH(_vTrack.left + 2, y, _vTrack.width - 4, thumbH);
  }

  void _ensureRecognizers() {
    _pan ??= PanGestureRecognizer(debugOwner: this)
      ..onStart = (_) {
        _panningSelection = _selecting;
      }
      ..onUpdate = (DragUpdateDetails details) {
        _stopFling();
        if (_scrollDrag) {
          _dragScroll(details.delta);
          return;
        }
        if (_selecting) {
          _extendSelection(details.localPosition);
          return;
        }
        if (!enableSwipe) {
          return;
        }
        _viewport.pan(-details.delta);
        _finishScroll(settle: false);
      }
      ..onEnd = (DragEndDetails details) {
        if (_panningSelection ||
            _selecting ||
            _pendingLink != null ||
            _activatedLink) {
          _panningSelection = false;
          return;
        }
        _scrollDrag = false;
        _scrollPageTip = null;
        markNeedsPaint();
        if (!enableSwipe) {
          onChanged?.call();
          return;
        }
        final Offset velocity = details.velocity.pixelsPerSecond;
        if (pageFling && velocity.distance > 80) {
          _startFling(-velocity);
        } else {
          _settleGesture();
        }
      };
  }

  void _startFling(Offset velocity) {
    _flingVelocity = velocity;
    _flingOrigin = _viewport.origin;
    _flingScale = _viewport.scale;
    if (_flinging) {
      return;
    }
    _flinging = true;
    _lastFlingFrame = null;
    SchedulerBinding.instance.scheduleFrameCallback(_onFlingFrame);
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  void _stopFling() {
    _flinging = false;
    _flingVelocity = Offset.zero;
  }

  void _onFlingFrame(Duration timestamp) {
    if (!_flinging || !attached) {
      return;
    }
    // A toolbar action or link may change the shared viewport before this
    // render object receives the next widget update.
    if (_viewport.origin != _flingOrigin || _viewport.scale != _flingScale) {
      _stopFling();
      return;
    }
    final previous = _lastFlingFrame;
    _lastFlingFrame = timestamp;
    final seconds = previous == null
        ? 1 / 60
        : (timestamp - previous).inMicroseconds.clamp(1, 48000) / 1000000;
    _viewport.pan(_flingVelocity * seconds);
    _flingVelocity *= math.pow(0.92, seconds * 60).toDouble();
    _finishScroll(settle: false);
    _flingOrigin = _viewport.origin;
    if (_flingVelocity.distance < 24) {
      _stopFling();
      _settleGesture();
      return;
    }
    SchedulerBinding.instance.scheduleFrameCallback(_onFlingFrame);
  }

  void _settleGesture() {
    _finishScroll(settle: true);
    if (pageSnap) {
      onGestureSettled?.call();
    }
  }

  void _zoomBy(double factor, Offset local) {
    final double old = _viewport.scale;
    if (old <= 0 || factor <= 0) {
      return;
    }
    _viewport.setScale(old * factor);
    final double next = _viewport.scale;
    if ((next - old).abs() < 1e-9) {
      return;
    }
    _scale = next;
    _viewport.origin = PdfPageLayout.originAfterScale(
      lists: _lists,
      origin: _viewport.origin,
      focal: _viewport.origin + local,
      oldScale: old,
      nextScale: next,
      horizontal: swipeHorizontal,
    );
    _noteZoomInteraction();
  }

  /// Stretch the last page rasters while zooming; rebuild after the gesture settles.
  void _noteZoomInteraction() {
    _previewZoom = true;
    _zoomSettle?.cancel();
    _zoomSettle = Timer(const Duration(milliseconds: 220), () {
      if (!attached) {
        return;
      }
      _previewZoom = false;
      _tileEpoch++;
      markNeedsPaint();
    });
  }

  void _clearTiles() {
    _zoomSettle?.cancel();
    _zoomSettle = null;
    _previewZoom = false;
    _tileEpoch++;
    for (final tile in _tiles.values) {
      tile.image.dispose();
    }
    _tiles.clear();
    _rasterWanted = const {};
    _rasterPixels = 0;
    _failedRasters.clear();
  }

  bool _tileMatchesScale(_PageTile tile, PdfDisplayList list, double scale) {
    final rasterScale = tile.rasterScale;
    return rasterScale == null
        ? _scanFitsViewport(tile.image, list, scale)
        : (rasterScale - scale).abs() / scale < 0.03;
  }

  bool _scanFitsViewport(ui.Image image, PdfDisplayList list, double scale) {
    final (width, height, _) = _rasterGeometry(list, scale, _devicePixelRatio);
    // Downsample very large images once into the ordinary viewport raster.
    // Nearby source resolutions are cheap enough to sample directly.
    return image.width <= width * 2 && image.height <= height * 2;
  }

  void _removeTile(int index) {
    final old = _tiles.remove(index);
    if (old == null) return;
    _rasterPixels -= old.pixels;
    old.image.dispose();
  }

  void _storeTile(int index, _PageTile tile) {
    _removeTile(index);
    _tiles[index] = tile;
    _rasterPixels += tile.pixels;
    while (_tiles.length > 1 &&
        (_tiles.length > _maxRetainedPages ||
            _rasterPixels > _maxRasterPixels)) {
      final oldestOutsideViewport = _tiles.keys
          .where((page) => !_rasterWanted.contains(page))
          .firstOrNull;
      _removeTile(oldestOutsideViewport ?? _tiles.keys.first);
    }
  }

  void _scheduleRaster(
    int pageIndex,
    double targetScale,
    List<PdfDrawImage> images,
  ) {
    if (_rasterInFlight ||
        _previewZoom ||
        _failedRasters[pageIndex] == targetScale ||
        images.any(
          (op) =>
              !_images.containsKey(PdfRaster.keyFor(op)) &&
              !_failedImages.contains(PdfRaster.keyFor(op)),
        )) {
      return;
    }
    final list = _lists[pageIndex];
    if (!PdfFontFaces.readyFor(
      list.ops,
      (Object op) => op is PdfDrawText ? op.fontBytes : null,
    )) {
      return;
    }

    _rasterInFlight = true;
    final epoch = _tileEpoch;
    // Recording a page is CPU work. Let the visible frame finish first and
    // keep at most one full-page image pending on the raster thread.
    SchedulerBinding.instance.addPostFrameCallback((_) async {
      try {
        if (!attached ||
            epoch != _tileEpoch ||
            _previewZoom ||
            !_rasterWanted.contains(pageIndex)) {
          return;
        }
        final source = _fullPageScan(list, targetScale);
        final raster = source == null
            ? await _rasterPage(list, targetScale, _devicePixelRatio)
            : null;
        final tile = source != null
            ? _PageTile(source.clone(), null)
            : raster == null
            ? null
            : _PageTile(raster, targetScale);
        if (!attached ||
            epoch != _tileEpoch ||
            _previewZoom ||
            !_rasterWanted.contains(pageIndex) ||
            (_viewScale - targetScale).abs() / targetScale > 0.05) {
          tile?.image.dispose();
          return;
        }
        if (tile != null) {
          _storeTile(pageIndex, tile);
          onRender?.call(pageIndex);
        } else {
          _failedRasters[pageIndex] = targetScale;
        }
      } catch (error) {
        if (attached && epoch == _tileEpoch) {
          _failedRasters[pageIndex] = targetScale;
          onPageError?.call(pageIndex, error);
        }
      } finally {
        _rasterInFlight = false;
        if (attached) markNeedsPaint();
      }
    });
  }

  double get _devicePixelRatio {
    final ui.FlutterView? view = ui.PlatformDispatcher.instance.implicitView;
    if (view != null && view.devicePixelRatio > 0) {
      return view.devicePixelRatio.clamp(1.0, 3.0);
    }
    return 1.0;
  }

  (int, int, double) _rasterGeometry(
    PdfDisplayList list,
    double viewScale,
    double dpr,
  ) {
    var pixelScale = viewScale * dpr;
    var w = (list.page.width * pixelScale).ceil();
    var h = (list.page.height * pixelScale).ceil();
    const int maxEdge = 4096;
    if (w > maxEdge || h > maxEdge) {
      final double fit = maxEdge / math.max(w, h);
      pixelScale *= fit;
      w = (list.page.width * pixelScale).ceil();
      h = (list.page.height * pixelScale).ceil();
    }
    w = w.clamp(1, maxEdge);
    h = h.clamp(1, maxEdge);
    return (w, h, pixelScale);
  }

  Set<int> _rasterCandidates(int first, int last, int focus, double scale) {
    final result = <int>{};
    final dpr = _devicePixelRatio;
    var allocated = 0;
    for (var distance = 0; distance < _maxRetainedPages; distance++) {
      for (final index in [
        focus - distance,
        if (distance != 0) focus + distance,
      ]) {
        if (index < first ||
            index > last ||
            result.length == _maxRetainedPages) {
          continue;
        }
        final list = _lists[index];
        final page = list.page;
        if (page.width <= 0 ||
            !page.width.isFinite ||
            page.height <= 0 ||
            !page.height.isFinite) {
          continue;
        }
        final (width, height, _) = _rasterGeometry(list, scale, dpr);
        final pixels = width * height;
        if (allocated + pixels <= _maxRasterPixels) {
          allocated += pixels;
          result.add(index);
        }
      }
    }
    return result;
  }

  ui.Image? _fullPageScan(PdfDisplayList list, double scale) {
    if (list.page.rotate != 0) return null;
    final image = switch (list.ops) {
      [final PdfDrawImage image] ||
      [PdfSaveGState(), final PdfDrawImage image, PdfRestoreGState()] => image,
      _ => null,
    };
    if (image == null ||
        image.placeholder ||
        image.transform != null ||
        image.x != 0 ||
        image.y != 0 ||
        image.width != list.page.width ||
        image.height != list.page.height ||
        image.blend != PdfBlendMode.normal ||
        !PdfRaster.isOpaqueScan(image)) {
      return null;
    }
    final decoded = _decodedImage(image);
    if (decoded == null ||
        decoded.width * decoded.height > _maxRasterPixels ||
        !_scanFitsViewport(decoded, list, scale)) {
      return null;
    }
    // Holding another handle lets the decoded-image and page caches evict
    // independently without allocating a second full-page GPU image.
    return decoded;
  }

  Future<ui.Image?> _rasterPage(
    PdfDisplayList list,
    double viewScale,
    double dpr,
  ) async {
    if (viewScale <= 0 || list.page.width <= 0 || list.page.height <= 0) {
      return null;
    }
    final (w, h, pixelScale) = _rasterGeometry(list, viewScale, dpr);
    final ui.PictureRecorder recorder = ui.PictureRecorder();
    final Canvas canvas = Canvas(recorder);
    canvas.scale(pixelScale);
    canvas.drawRect(
      Rect.fromLTWH(0, 0, list.page.width, list.page.height),
      Paint()..color = const Color(0xFFFFFFFF),
    );
    canvas.clipRect(Rect.fromLTWH(0, 0, list.page.width, list.page.height));
    canvas.save();
    applyPdfPageRotation(canvas, list.page);
    PaintPdfDisplayList.paint(
      canvas,
      list,
      resolveImage: _decodedImage,
    );
    canvas.restore();
    final ui.Picture picture = recorder.endRecording();
    try {
      return await picture.toImage(w, h);
    } finally {
      picture.dispose();
    }
  }

  void _finishScroll({bool settle = true}) {
    _viewport.clampTo(content: _contentSize, view: size);
    if (_scrollDrag) {
      _scrollPageTip = _pageAtOffset(
        swipeHorizontal
            ? _viewport.origin.dx + size.width * 0.35
            : _viewport.origin.dy + size.height * 0.35,
      );
    }
    markNeedsPaint();
    if (settle) _publishScroll();
  }

  double _pageStart(int index) => swipeHorizontal
      ? PdfPageLayout.stackStart(_lists, index, _viewport.scale)
      : PdfPageLayout.stackTop(_lists, index, _viewport.scale);

  int _pageAtOffset(double offset) => swipeHorizontal
      ? PdfPageLayout.pageAtX(_lists, offset, _viewport.scale)
      : PdfPageLayout.pageAtY(_lists, offset, _viewport.scale);

  void _publishScroll() {
    if (_scrollCallbackPending || onChanged == null) return;
    _scrollCallbackPending = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _scrollCallbackPending = false;
      if (attached) onChanged?.call();
    });
  }

  Offset _panViewport(Offset delta) {
    final old = _viewport.origin;
    _viewport.pan(delta);
    _viewport.clampTo(content: _contentSize, view: size);
    final moved = _viewport.origin - old;
    if (moved != Offset.zero) {
      markNeedsPaint();
      _publishScroll();
    }
    return moved;
  }

  void _dragScroll(Offset delta) {
    if (!_scrollBarVisible) {
      return;
    }
    if (swipeHorizontal) {
      final double maxX = _maxScrollX;
      if (maxX <= 0 || _vTrack.width <= 0) {
        return;
      }
      _viewport.origin = Offset(
        _viewport.origin.dx + delta.dx * (maxX / _vTrack.width),
        _viewport.origin.dy,
      );
    } else {
      final double maxY = _maxScrollY;
      if (maxY <= 0 || _vTrack.height <= 0) {
        return;
      }
      _viewport.origin = Offset(
        _viewport.origin.dx,
        _viewport.origin.dy + delta.dy * (maxY / _vTrack.height),
      );
    }
    _finishScroll();
  }

  void _jumpScroll(Offset local) {
    if (!_scrollBarVisible) {
      return;
    }
    if (swipeHorizontal) {
      final double maxX = _maxScrollX;
      if (maxX <= 0 || _vTrack.width <= 0) {
        return;
      }
      final double t = (local.dx / _vTrack.width).clamp(0, 1);
      _viewport.origin = Offset(maxX * t, _viewport.origin.dy);
    } else {
      final double maxY = _maxScrollY;
      if (maxY <= 0 || _vTrack.height <= 0) {
        return;
      }
      final double t = (local.dy / _vTrack.height).clamp(0, 1);
      _viewport.origin = Offset(_viewport.origin.dx, maxY * t);
    }
    _finishScroll();
  }

  void _paintScrollBar(Canvas canvas, Offset offset) {
    if (!_scrollBarVisible) {
      return;
    }
    final Rect track = _vTrack.shift(offset);
    canvas.drawRect(track, Paint()..color = _config.theme.headerFill);
    canvas.drawRRect(
      RRect.fromRectAndRadius(_vThumb.shift(offset), const Radius.circular(4)),
      Paint()..color = _config.theme.headerText.withValues(alpha: 0.45),
    );
    final int? tip = _scrollPageTip;
    if (tip == null || _lists.isEmpty) {
      return;
    }
    final String label = '${tip + 1} / ${_lists.length}';
    if (_scrollTipText != label) {
      _scrollTipText = label;
      _scrollTipPainter?.dispose();
      _scrollTipPainter = TextPainter(
        text: TextSpan(
          text: label,
          style: const TextStyle(
            color: Color(0xFFFFFFFF),
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
    }
    final painter = _scrollTipPainter!;
    final double tipW = painter.width + 16;
    final double tipH = painter.height + 10;
    final double tipX;
    final double tipY;
    if (swipeHorizontal) {
      tipX = (_vThumb.shift(offset).center.dx - tipW / 2).clamp(
        8,
        math.max(8, size.width - tipW - 8),
      );
      tipY = (track.top - tipH - 8).clamp(
        8,
        math.max(8, size.height - tipH - 8),
      );
    } else {
      tipX = (track.left - tipW - 8).clamp(
        8,
        math.max(8, size.width - tipW - 8),
      );
      tipY = (_vThumb.shift(offset).center.dy - tipH / 2).clamp(
        8,
        math.max(8, size.height - tipH - 8),
      );
    }
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(offset.dx + tipX, offset.dy + tipY, tipW, tipH),
        const Radius.circular(4),
      ),
      Paint()..color = const Color(0xE62B2B2B),
    );
    painter.paint(canvas, Offset(offset.dx + tipX + 8, offset.dy + tipY + 5));
  }

  void _drawPageBackdrop(Canvas canvas, Rect paper, Color fill, Color border) {
    canvas.drawShadow(
      Path()..addRect(paper.inflate(1)),
      const Color(0x44000000),
      8,
      false,
    );
    canvas.drawRect(paper, Paint()..color = fill);
    canvas.drawRect(
      paper,
      Paint()
        ..color = border
        ..style = PaintingStyle.stroke,
    );
  }

  void _paintPageBackdrop(Canvas canvas, Size dimensions) {
    final fill = nightMode
        ? const Color(0xFF1E1E1E)
        : _config.theme.pageBackground;
    final border = _config.theme.pageBorder;
    if (_previewZoom) {
      // Continuous zoom changes page size every frame.
      _drawPageBackdrop(canvas, Offset.zero & dimensions, fill, border);
      return;
    }
    final key = (dimensions, fill, border);
    var picture = _pageBackdrops.remove(key);
    if (picture == null) {
      final recorder = ui.PictureRecorder();
      _drawPageBackdrop(Canvas(recorder), Offset.zero & key.$1, fill, border);
      picture = recorder.endRecording();
      if (_pageBackdrops.length >= _maxRetainedPages) {
        _pageBackdrops.remove(_pageBackdrops.keys.first)!.dispose();
      }
    }
    _pageBackdrops[key] = picture;
    canvas.drawPicture(picture);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final Canvas canvas = context.canvas;
    _visibleImages.clear();
    final Color chrome =
        backgroundColor ??
        (nightMode ? const Color(0xFF121212) : _config.theme.canvasBackground);
    canvas.drawRect(offset & size, Paint()..color = chrome);
    canvas.save();
    canvas.clipRect(offset & size);
    canvas.translate(
      offset.dx - _viewport.origin.dx,
      offset.dy - _viewport.origin.dy,
    );
    final Rect view = Rect.fromLTWH(
      _viewport.origin.dx,
      _viewport.origin.dy,
      size.width,
      size.height,
    ).inflate(96);
    final double scale = _viewScale;
    final first = _pageAtOffset(swipeHorizontal ? view.left : view.top);
    final limit = swipeHorizontal ? view.right : view.bottom;
    final focus = _pageAtOffset(
      swipeHorizontal ? view.center.dx : view.center.dy,
    );
    final candidates = _rasterWanted = _lists.isEmpty || _previewZoom
        ? const <int>{}
        : _rasterCandidates(first, _pageAtOffset(limit), focus, scale);
    final sel = _selecting ? _live : selection;
    final rasterRequests = <int, List<PdfDrawImage>>{};
    for (int i = first; i < _lists.length; i++) {
      final start = _pageStart(i);
      if (start >= limit) break;
      final PdfDisplayList list = _lists[i];
      final double w = list.page.width * scale;
      final double h = list.page.height * scale;
      final double left = swipeHorizontal ? start : _pageLeft(list);
      final double top = swipeHorizontal ? _pageTop(list) : start;
      final Rect paper = Rect.fromLTWH(left, top, w, h);
      if (!view.overlaps(paper)) continue;
      final tile = _tiles.remove(i);
      if (tile != null) _tiles[i] = tile;
      final scaleMatch = tile != null && _tileMatchesScale(tile, list, scale);
      final rasterCandidate = !scaleMatch && candidates.contains(i);
      List<PdfDrawImage>? images;
      if (tile == null || rasterCandidate) {
        images = _warmImages(i, list);
        _warmFonts(i, list);
      }
      canvas.save();
      canvas.translate(left, top);
      _paintPageBackdrop(canvas, Size(w, h));
      canvas.scale(scale);
      canvas.clipRect(Rect.fromLTWH(0, 0, list.page.width, list.page.height));
      final ui.Image? cached = tile?.image;
      if (cached != null) {
        paintImage(
          canvas: canvas,
          rect: Rect.fromLTWH(0, 0, list.page.width, list.page.height),
          image: cached,
          fit: BoxFit.fill,
          colorFilter: nightMode && !editing ? _nightFilter : null,
          filterQuality: _previewZoom
              ? FilterQuality.medium
              : FilterQuality.low,
        );
      } else {
        if (nightMode && !editing) {
          canvas.saveLayer(
            Rect.fromLTWH(0, 0, list.page.width, list.page.height),
            Paint()..colorFilter = _nightFilter,
          );
        }
        canvas.save();
        applyPdfPageRotation(canvas, list.page);
        PaintPdfDisplayList.paint(
          canvas,
          list,
          resolveImage: _decodedImage,
        );
        canvas.restore();
        if (nightMode && !editing) {
          canvas.restore();
        }
      }
      if (rasterCandidate && !_rasterInFlight) {
        rasterRequests[i] = images!;
      }
      canvas.save();
      applyPdfPageRotation(canvas, list.page);
      final boxes = _selectionBoxesFor(sel, i);
      if (boxes.isNotEmpty) {
        final fill = Paint()..color = _config.theme.selectionFill;
        for (final box in boxes) {
          canvas.drawRect(box, fill);
        }
      }
      for (final h in _findMarksFor(i)) {
        final mark = findMarks[h];
        final fill = h == findIndex ? _currentFindPaint : _otherFindPaint;
        for (final Rect rect in mark.rects) {
          canvas.drawRect(rect, fill);
        }
      }
      for (final PdfAnnot annot in _annotationsAt(i)) {
        // Link annots carry a default yellow `/C` in many PDFs; Evince and
        // Acrobat do not fill them permanently — only markup types do.
        if (!annot.needsPreviewTint) {
          continue;
        }
        final double ah = annot.rect.height;
        final double at = ah < 0 ? annot.rect.y + ah : annot.rect.y;
        canvas.drawRect(
          Rect.fromLTWH(annot.rect.x, at, annot.rect.width.abs(), ah.abs()),
          Paint()..color = Color(annot.color).withValues(alpha: 0.28),
        );
      }
      canvas.restore();
      onDraw?.call(canvas, Size(list.page.width, list.page.height), i);
      canvas.restore();
    }
    canvas.restore();
    _paintScrollBar(canvas, offset);
    _paintLinkPreview(canvas, offset);
    for (final page in candidates) {
      final images = rasterRequests[page];
      if (images != null) _scheduleRaster(page, scale, images);
      if (_rasterInFlight) break;
    }
    _trimImages();
  }

  @override
  void handleEvent(PointerEvent event, covariant BoxHitTestEntry entry) {
    if (event is PointerScrollInertiaCancelEvent) {
      _scrollMotion.stop();
      _stopFling();
    }
    if (event is PointerScrollEvent) {
      GestureBinding.instance.pointerSignalResolver.register(event, (
        PointerSignalEvent signal,
      ) {
        if (signal is PointerScrollEvent) {
          if (HardwareKeyboard.instance.isControlPressed ||
              HardwareKeyboard.instance.isMetaPressed) {
            _scrollMotion.stop();
            _stopFling();
            final double factor = signal.scrollDelta.dy > 0 ? 0.9 : 1.1;
            final Offset focal = _viewport.origin + signal.localPosition;
            if (onZoomBy != null) {
              onZoomBy!(factor, focal);
            } else {
              _zoomBy(factor, signal.localPosition);
            }
            _finishScroll();
          } else if (enableSwipe) {
            _stopFling();
            Offset delta = signal.scrollDelta;
            if (HardwareKeyboard.instance.isShiftPressed &&
                delta.dx.abs() < delta.dy.abs()) {
              delta = Offset(delta.dy, 0);
            } else if (swipeHorizontal &&
                delta.dx.abs() < delta.dy.abs() &&
                !HardwareKeyboard.instance.isShiftPressed) {
              delta = Offset(delta.dy, 0);
            }
            _scrollMotion.scroll(
              delta,
              precise: signal.kind == ui.PointerDeviceKind.trackpad,
            );
          }
        }
      });
      return;
    }
    if (event is PointerPanZoomStartEvent) {
      _panZoomScale = 1;
      _stopFling();
      if (enableSwipe && pageFling) {
        _scrollMotion.beginTrackpad(event.timeStamp);
      } else {
        _scrollMotion.stop();
      }
      return;
    }
    if (event is PointerPanZoomUpdateEvent) {
      final bool zooming =
          HardwareKeyboard.instance.isControlPressed ||
          HardwareKeyboard.instance.isMetaPressed ||
          (event.scale - _panZoomScale).abs() > 0.02;
      if (zooming && _panZoomScale != 0) {
        _scrollMotion.stop();
        final double factor = event.scale / _panZoomScale;
        final Offset focal = _viewport.origin + event.localPosition;
        if (onZoomBy != null) {
          onZoomBy!(factor, focal, animate: false);
        } else {
          _zoomBy(factor, event.localPosition);
        }
        _panZoomScale = event.scale == 0 ? _panZoomScale : event.scale;
        _finishScroll();
      } else if (enableSwipe) {
        _scrollMotion.panTrackpad(-event.localPanDelta, event.timeStamp);
      }
      return;
    }
    if (event is PointerPanZoomEndEvent) {
      _scrollMotion.endTrackpad(event.timeStamp);
      _panZoomScale = 1;
      return;
    }
    if (event is PointerHoverEvent || event is PointerMoveEvent) {
      if (event is PointerMoveEvent &&
          _pendingLink != null &&
          (event.localPosition - _linkPressPosition).distance > 12) {
        _pendingLink = null;
      }
      _hoverLocal = event.localPosition;
      _syncLinkPreview();
    }
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      if (_selecting || _pendingLink != null) {
        _finishSelect(activateLink: event is PointerUpEvent);
      }
      return;
    }
    if (event is PointerDownEvent) {
      _scrollMotion.stop();
      _stopFling();
      _panningSelection = false;
      _activatedLink = false;
      _linkPressPosition = event.localPosition;
      _ensureRecognizers();
      if (_scrollBarVisible && _vTrack.contains(event.localPosition)) {
        _scrollDrag = true;
        if (!_vThumb.contains(event.localPosition)) {
          _jumpScroll(event.localPosition);
        }
        _pan?.addPointer(event);
        return;
      }
      if (event.buttons == kSecondaryMouseButton) {
        _showContextMenu(event);
        return;
      }
      final _PageHit? page = _pageHit(event.localPosition);
      if (page != null) {
        for (final PdfAnnot annot in _annotationsAt(page.index)) {
          if (!annot.rect.contains(page.x, page.y)) {
            continue;
          }
          // Link annots are followed as hotspots; markup taps stay here.
          if (annot.subtype == 'Link' ||
              annot.uri != null ||
              annot.goToPage != null ||
              annot.destination != null) {
            continue;
          }
          onAnnotTap?.call(page.index, annot);
          _pan?.addPointer(event);
          return;
        }
        final PdfLinkAction? link = event.buttons == kPrimaryButton
            ? _hotspotAt(page)
            : null;
        if (_canSelect) {
          final PdfTextHit? text = _textHit(page);
          if (text != null) {
            _pendingLink = link;
            _beginSelect(event, page, text);
            _pan?.addPointer(event);
            return;
          }
        }
        if (link != null) {
          _clearLive();
          _pendingLink = link;
          _pan?.addPointer(event);
          return;
        }
      }
      _clearLive();
      if (enableSwipe) {
        _pan?.addPointer(event);
      }
    }
  }

  void _beginSelect(PointerDownEvent event, _PageHit page, PdfTextHit text) {
    final DateTime now = DateTime.now();
    final bool again =
        _downAt != null &&
        _downLocal != null &&
        now.difference(_downAt!) < const Duration(milliseconds: 400) &&
        (event.localPosition - _downLocal!).distance < 6;
    _clickCount = again ? _clickCount + 1 : 1;
    _downAt = now;
    _downLocal = event.localPosition;
    _selecting = true;
    _anchor = text;
    final PdfTextRun run = _lists[page.index].runs[text.run];
    if (_clickCount >= 3) {
      _live = PdfTextSelection.run(page.index, text.run, run);
    } else if (_clickCount == 2) {
      _live = PdfTextSelection.word(text, run);
    } else {
      _live = PdfTextSelection.collapsed(text);
    }
    _anchor = _live!.anchor;
    markNeedsPaint();
    onSelectText?.call(_live);
  }

  void _extendSelection(Offset local) {
    final PdfTextHit? hit = _hitOrNearest(local);
    if (hit == null || _anchor == null) {
      return;
    }
    _live = PdfTextSelection(anchor: _anchor!, extent: hit);
    markNeedsPaint();
    onSelectText?.call(_live);
  }

  void _finishSelect({bool activateLink = false}) {
    final PdfLinkAction? link = _pendingLink;
    if (activateLink && link != null && (_live == null || _live!.isCollapsed)) {
      _activatedLink = true;
      _clearLive();
      onFollowLink?.call(link);
      return;
    }
    _selecting = false;
    _pendingLink = null;
    onSelectText?.call(_live);
  }

  void _clearLive() {
    _selecting = false;
    _live = null;
    _anchor = null;
    _pendingLink = null;
    onSelectText?.call(null);
    markNeedsPaint();
  }

  void _showContextMenu(PointerDownEvent event) {
    final void Function(PdfContextHit hit)? callback = onContextMenu;
    if (callback == null) {
      return;
    }
    final _PageHit? page =
        _pageHit(event.localPosition) ?? _pageBand(event.localPosition);
    if (page == null) {
      return;
    }
    PdfAnnot? markup;
    for (final PdfAnnot annot in _annotationsAt(page.index)) {
      if (!annot.rect.contains(page.x, page.y) || _isLinkAnnot(annot)) {
        continue;
      }
      markup = annot;
      break;
    }
    callback(
      PdfContextHit(
        globalPosition: event.position,
        pageIndex: page.index,
        link: _hotspotAt(page),
        annot: markup,
      ),
    );
  }

  bool _isLinkAnnot(PdfAnnot annot) {
    return annot.subtype == 'Link' ||
        annot.uri != null ||
        annot.goToPage != null;
  }

  /// Page under [window] even when the pointer is in the side gutter.
  _PageHit? _pageBand(Offset window) {
    final hit = _nearestPage(window, beforeFirstAtStart: false);
    if (hit == null) return null;
    final page = _lists[hit.index].page;
    final content = PdfPageView.fromView(
      page,
      swipeHorizontal ? hit.x.clamp(0, page.width) : 0,
      hit.y.clamp(0, page.height),
    );
    return _PageHit(hit.index, content.x, content.y);
  }

  _PageHit? _pageHit(Offset window) {
    final scale = _viewScale;
    final content = _viewport.origin + window;
    final padding = swipeHorizontal ? 8 * scale : 0;
    final axis = swipeHorizontal ? content.dx : content.dy;
    for (
      var index = _pageAtOffset(axis - padding);
      index < _lists.length;
      index++
    ) {
      final start = _pageStart(index);
      if (start > axis + padding) break;
      final list = _lists[index];
      final left = swipeHorizontal ? start : _pageLeft(list);
      final top = swipeHorizontal ? _pageTop(list) : start;
      final x = (content.dx - left) / scale;
      final y = (content.dy - top) / scale;
      if (x >= -8 &&
          x <= list.page.width + 8 &&
          y >= 0 &&
          y <= list.page.height) {
        final hit = PdfPageView.fromView(list.page, x, y);
        return _PageHit(index, hit.x, hit.y);
      }
    }
    return null;
  }

  PdfTextHit? _textHit(_PageHit page) {
    final List<PdfTextRun> runs = _lists[page.index].runs;
    for (int r = runs.length - 1; r >= 0; r--) {
      if (PdfTextSelection.containsPadded(runs[r], page.x, page.y)) {
        return PdfTextHit(
          page: page.index,
          run: r,
          offset: PdfTextSelection.offsetAt(runs[r], page.x),
        );
      }
    }
    return null;
  }

  PdfTextHit? _hitOrNearest(Offset window) {
    final _PageHit? page = _pageHit(window) ?? _nearestPage(window);
    if (page == null) {
      return null;
    }
    final PdfTextHit? exact = _textHit(page);
    if (exact != null && !_keptOnAnchorLine(page, exact)) {
      return exact;
    }
    final PdfTextHit? sticky = _hitOnAnchorLine(page);
    if (sticky != null) {
      return sticky;
    }
    if (exact != null) {
      return exact;
    }
    final List<PdfTextRun> runs = _lists[page.index].runs;
    if (runs.isEmpty) {
      return PdfTextHit(page: page.index, run: 0, offset: 0);
    }
    var best = 0;
    var bestDist = double.infinity;
    for (int r = 0; r < runs.length; r++) {
      final PdfTextRun run = runs[r];
      final double cx = run.x + run.width / 2;
      final double cy = run.y + run.height / 2;
      final double d =
          (page.x - cx) * (page.x - cx) + (page.y - cy) * (page.y - cy);
      if (d < bestDist) {
        bestDist = d;
        best = r;
      }
    }
    return PdfTextHit(
      page: page.index,
      run: best,
      offset: PdfTextSelection.offsetAt(runs[best], page.x),
    );
  }

  /// A horizontal drag stays on the anchor line until the pointer clearly
  /// enters another line. A small downward wobble used to grab the heading.
  bool _keptOnAnchorLine(_PageHit page, PdfTextHit exact) {
    final PdfTextHit? anchor = _anchor;
    if (anchor == null ||
        anchor.page != page.index ||
        exact.page != page.index) {
      return false;
    }
    final List<PdfTextRun> runs = _lists[page.index].runs;
    if (anchor.run < 0 ||
        anchor.run >= runs.length ||
        exact.run < 0 ||
        exact.run >= runs.length) {
      return false;
    }
    final PdfTextRun line = runs[anchor.run];
    if (PdfTextSelection.sameLine(line, runs[exact.run])) {
      return false;
    }
    final double pad = math.max(line.height, 8) * 0.35;
    return page.y >= line.y - 2 && page.y <= line.y + line.height + pad;
  }

  PdfTextHit? _hitOnAnchorLine(_PageHit page) {
    final PdfTextHit? anchor = _anchor;
    if (anchor == null || anchor.page != page.index) {
      return null;
    }
    final List<PdfTextRun> runs = _lists[page.index].runs;
    if (anchor.run < 0 || anchor.run >= runs.length) {
      return null;
    }
    final PdfTextRun line = runs[anchor.run];
    final double pad = math.max(line.height, 8) * 0.35;
    if (page.y < line.y - 2 || page.y > line.y + line.height + pad) {
      return null;
    }
    var best = -1;
    var bestDist = double.infinity;
    for (int r = 0; r < runs.length; r++) {
      if (!PdfTextSelection.sameLine(line, runs[r])) {
        continue;
      }
      final PdfTextRun run = runs[r];
      final double cx = run.x + run.width / 2;
      final double d = (page.x - cx).abs();
      if (d < bestDist) {
        bestDist = d;
        best = r;
      }
    }
    if (best < 0) {
      return null;
    }
    return PdfTextHit(
      page: page.index,
      run: best,
      offset: PdfTextSelection.offsetAt(runs[best], page.x),
    );
  }

  _PageHit? _nearestPage(Offset window, {bool beforeFirstAtStart = true}) {
    if (_lists.isEmpty) return null;
    final content = _viewport.origin + window;
    final axis = swipeHorizontal ? content.dx : content.dy;
    if (beforeFirstAtStart && axis < _pageStart(0)) return _PageHit(0, 0, 0);
    final scale = _viewScale;
    var index = _pageAtOffset(axis);
    var list = _lists[index];
    var start = _pageStart(index);
    final length = swipeHorizontal ? list.page.width : list.page.height;
    if (index + 1 < _lists.length && axis > start + length * scale) {
      index++;
      list = _lists[index];
      start = _pageStart(index);
    }
    final left = swipeHorizontal ? start : _pageLeft(list);
    final top = swipeHorizontal ? _pageTop(list) : start;
    return _PageHit(
      index,
      (content.dx - left) / scale,
      (content.dy - top) / scale,
    );
  }

  PdfLinkAction? _hotspotAt(_PageHit page) {
    for (final PdfHotspot spot in _lists[page.index].hotspots) {
      if (spot.rect.contains(page.x, page.y)) {
        return spot.action;
      }
    }
    return null;
  }

  bool get _hoverPreviewEnabled {
    return switch (defaultTargetPlatform) {
      TargetPlatform.windows ||
      TargetPlatform.macOS ||
      TargetPlatform.linux => true,
      TargetPlatform.android ||
      TargetPlatform.iOS ||
      TargetPlatform.fuchsia => false,
    };
  }

  int? _internalDest(PdfLinkAction? action) {
    if (action == null || action.kind == PdfLinkKind.goToR) {
      return null;
    }
    final String? uri = action.uri;
    if (uri != null && uri.isNotEmpty) {
      return null;
    }
    final int? page = action.destination?.pageIndex ?? action.pageIndex;
    if (page == null || page < 0 || page >= _lists.length) {
      return null;
    }
    return page;
  }

  void _syncLinkPreview() {
    if (!_hoverPreviewEnabled || _selecting) {
      if (_previewPage != null) {
        _previewPage = null;
        markNeedsPaint();
      }
      return;
    }
    final Offset? local = _hoverLocal;
    final _PageHit? page = local == null ? null : _pageHit(local);
    final int? dest = _internalDest(page == null ? null : _hotspotAt(page));
    if (dest != _previewPage) {
      _previewPage = dest;
      if (dest != null) {
        _warmFonts(dest, _lists[dest]);
        _warmImages(dest, _lists[dest]);
      }
      markNeedsPaint();
    } else if (dest != null) {
      markNeedsPaint();
    }
  }

  void _paintLinkPreview(Canvas canvas, Offset offset) {
    final int? dest = _previewPage;
    final Offset? local = _hoverLocal;
    if (dest == null || local == null || dest >= _lists.length) {
      return;
    }
    final _PageHit? hit = _pageHit(local);
    final PdfLinkAction? action = hit == null ? null : _hotspotAt(hit);
    if (_internalDest(action) != dest) {
      return;
    }
    const double pad = 8;
    const double cardW = 236;
    const double cardH = 176;
    const double captionH = 22;
    const double radius = 8;
    final double innerW = cardW - pad * 2;
    final double innerH = cardH - captionH - pad * 2;
    double left = local.dx + 18;
    double top = local.dy + 16;
    if (left + cardW > size.width - 8) {
      left = local.dx - cardW - 18;
    }
    if (top + cardH > size.height - 8) {
      top = local.dy - cardH - 12;
    }
    left = left.clamp(8, math.max(8.0, size.width - cardW - 8));
    top = top.clamp(8, math.max(8.0, size.height - cardH - 8));
    final Rect card = Rect.fromLTWH(
      offset.dx + left,
      offset.dy + top,
      cardW,
      cardH,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        card.shift(const Offset(0, 2)),
        const Radius.circular(radius),
      ),
      Paint()..color = const Color(0x33000000),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(card, const Radius.circular(radius)),
      Paint()..color = const Color(0xFFF8FAFC),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(card, const Radius.circular(radius)),
      Paint()
        ..color = const Color(0xFF94A3B8)
        ..style = PaintingStyle.stroke,
    );
    final PdfDisplayList list = _lists[dest];
    _warmImages(dest, list);
    final double pageW = list.page.width <= 0 ? 1 : list.page.width;
    final double pageH = list.page.height;
    final double scale = innerW / pageW;
    final double viewPts = innerH / scale;
    final PdfDestination target =
        action?.destination ??
        PdfDestination(pageIndex: dest, top: action?.destY);
    final Rect? destRegion = PdfPageLayout.destinationRect(list.page, target);
    final Offset destOffset = PdfPageLayout.destinationOffset(
      list.page,
      target,
    );
    final double destTop = destOffset.dy;
    final double originY = (destTop - 10).clamp(
      0.0,
      math.max(0.0, pageH - viewPts),
    );
    final Rect viewport = Rect.fromLTWH(
      card.left + pad,
      card.top + captionH,
      innerW,
      innerH,
    );
    canvas.save();
    canvas.clipRRect(
      RRect.fromRectAndRadius(viewport, const Radius.circular(4)),
    );
    canvas.drawRect(viewport, Paint()..color = const Color(0xFFFFFFFF));
    canvas.translate(viewport.left, viewport.top - originY * scale);
    canvas.scale(scale);
    canvas.save();
    applyPdfPageRotation(canvas, list.page);
    PaintPdfDisplayList.paint(
      canvas,
      list,
      resolveImage: _decodedImage,
    );
    canvas.restore();
    if (destRegion != null || destOffset != Offset.zero) {
      final Paint marker = Paint()
        ..color = const Color(0xCCF59E0B)
        ..strokeWidth = 1.5;
      if (destRegion != null) {
        canvas.drawRect(destRegion, marker..style = PaintingStyle.stroke);
      } else if (target.left != null && target.top != null) {
        canvas.drawCircle(destOffset, 4, marker);
      } else {
        final int rotation = list.page.rotate;
        final bool quarterTurn = rotation == 90 || rotation == 270;
        final bool lineRunsAcross = (target.top != null) != quarterTurn;
        canvas.drawLine(
          lineRunsAcross ? Offset(0, destTop) : Offset(destOffset.dx, 0),
          lineRunsAcross
              ? Offset(pageW, destTop)
              : Offset(destOffset.dx, pageH),
          marker,
        );
      }
    }
    canvas.restore();
    final String physical = '${dest + 1}';
    final String pageLabel = list.page.label;
    final bool custom = pageLabel.isNotEmpty && pageLabel != physical;
    final TextPainter label = TextPainter(
      text: TextSpan(
        text:
            '${_config.strings.pdfMenuPage} $physical${custom ? ' ($pageLabel)' : ''}',
        style: const TextStyle(
          color: Color(0xFF0F172A),
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
      textDirection: _config.textDirection,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: cardW - 16);
    label.paint(canvas, Offset(card.left + 10, card.top + 4));
    label.dispose();
  }

  ({List<PdfDrawImage> images, Set<Uint8List> fonts}) _assetsFor(
    int page,
    PdfDisplayList list,
  ) {
    final cached = _pageAssets.remove(page);
    if (cached != null) return _pageAssets[page] = cached;
    final images = <PdfDrawImage>[];
    final fonts = Set<Uint8List>.identity();
    for (final op in list.ops) {
      if (op is PdfDrawText && op.fontBytes != null) fonts.add(op.fontBytes!);
      if (op is PdfDrawImage && !op.placeholder && op.bytes.isNotEmpty) {
        images.add(op);
      }
    }
    if (_pageAssets.length >= _maxRetainedPages * 3) {
      _pageAssets.remove(_pageAssets.keys.first);
    }
    return _pageAssets[page] = (images: images, fonts: fonts);
  }

  void _warmFonts(int page, PdfDisplayList list) {
    for (final bytes in _assetsFor(page, list).fonts) {
      PdfFontFaces.ensure(bytes, _fontReadyListener);
    }
  }

  ui.Image? _decodedImage(PdfDrawImage op) => _images[PdfRaster.keyFor(op)];

  void _onFontReady() {
    if (attached) markNeedsPaint();
  }

  List<PdfDrawImage> _warmImages(int page, PdfDisplayList list) {
    final images = _assetsFor(page, list).images;
    final epoch = _imageEpoch;
    for (final op in images) {
      final key = PdfRaster.keyFor(op);
      _visibleImages.add(key);
      final cached = _images.remove(key);
      if (cached != null) {
        _images[key] = cached;
      } else if (!_failedImages.contains(key) && _decoding.add(key)) {
        unawaited(
          PdfRaster.decodeAsync(
            op,
            stillNeeded: () =>
                attached &&
                epoch == _imageEpoch &&
                _visibleImages.contains(key),
          ).then(
            (image) {
              if (_disposed || epoch != _imageEpoch) {
                image.dispose();
                return;
              }
              _decoding.remove(key);
              if (!attached || !_visibleImages.contains(key)) {
                image.dispose();
                return;
              }
              _images[key] = image;
              _decodedPixels += image.width * image.height;
              markNeedsPaint();
            },
            onError: (Object error) {
              if (_disposed || epoch != _imageEpoch) return;
              _decoding.remove(key);
              if (error is! PdfRasterDecodeCancelled) _failedImages.add(key);
              if (attached && _visibleImages.contains(key)) markNeedsPaint();
            },
          ),
        );
      }
    }
    return images;
  }

  void _trimImages() {
    if (_decodedPixels <= _maxDecodedPixels) return;
    for (final key in _images.keys.toList(growable: false)) {
      if (_visibleImages.contains(key)) continue;
      final image = _images.remove(key)!;
      _decodedPixels -= image.width * image.height;
      image.dispose();
      if (_decodedPixels <= _maxDecodedPixels) break;
    }
  }

  void _clearImages() {
    _imageEpoch++;
    for (final image in _images.values) {
      image.dispose();
    }
    _images.clear();
    _decodedPixels = 0;
    _decoding.clear();
    _failedImages.clear();
    _pageAssets.clear();
    _visibleImages.clear();
  }

  @override
  void dispose() {
    _disposed = true;
    _scrollMotion.dispose();
    _scrollTipPainter?.dispose();
    PdfFontFaces.removeListener(_fontReadyListener);
    _zoomSettle?.cancel();
    _zoomSettle = null;
    for (final _PageTile tile in _tiles.values) {
      tile.image.dispose();
    }
    _tiles.clear();
    for (final picture in _pageBackdrops.values) {
      picture.dispose();
    }
    _pageBackdrops.clear();
    _clearImages();
    super.dispose();
  }
}

class _PageTile {
  const _PageTile(this.image, this.rasterScale);

  final ui.Image image;

  /// Source scan tiles have no rasterization scale and persist through zoom.
  final double? rasterScale;

  int get pixels => image.width * image.height;
}

class _PageHit {
  _PageHit(this.index, this.x, this.y);
  final int index;
  final double x;
  final double y;
}
