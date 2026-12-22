// lib/widgets/internal_viewer_views.dart
//
// Render-mode widgets used by the F3 internal viewer dialog. Each widget is
// parameterised so it renders pure data (lines/bytes) with optional search
// highlights, and stays independent of dialog state.

import 'dart:typed_data';
import 'dart:math' as math;

import '../services/pdf_zoom_transform.dart';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HardwareKeyboard;

import '../l10n/page_navigation_strings.dart';

import 'package:pdfx/pdfx.dart';

import '../l10n/app_localizations.dart';
import '../services/file_bytes_loader.dart';
import '../services/internal_viewer_service.dart';
import '../services/viewer_search_service.dart';
import '../services/viewer_text_decoder.dart';
import '../l10n/commander_strings.dart';
import 'document_page_controls.dart';

/// Monospace text style helper shared by the line-mode views.
TextStyle monoTextStyle(double fontSize, Color color) {
  return TextStyle(
    fontFamily: 'AppMono',
    fontFamilyFallback: const [
      'Menlo',
      'Consolas',
      'DejaVu Sans Mono',
      'monospace',
    ],
    fontFeatures: const [FontFeature.tabularFigures()],
    fontSize: fontSize,
    height: 1.5,
    letterSpacing: 0,
    color: color,
    fontWeight: FontWeight.w400,
  );
}

// ---------------------------------------------------------------------------
// In-memory plain-text / safe-byte line list
// ---------------------------------------------------------------------------

/// Vertically virtualized list of monospace lines with line numbers.
/// Uniform rows ([itemExtent]) make scroll-jump math exact.
class MonoLineListView extends StatelessWidget {
  final List<String> lines;
  final double fontScale;
  final InlineSpan Function(int, String, TextStyle)? lineSpanBuilder;
  final ScrollController? controller;

  /// Row index of the active search match (highlighted), or null.
  final int? activeMatchLine;

  /// (start, end) of the match inside the active line, or null.
  final (int, int)? activeMatchLocal;

  const MonoLineListView({
    super.key,
    required this.lines,
    required this.fontScale,
    this.controller,
    this.activeMatchLine,
    this.activeMatchLocal,
    this.lineSpanBuilder,
  });

  @override
  Widget build(BuildContext context) {
    if (lines.isEmpty || (lines.length == 1 && lines.first.isEmpty)) {
      return Center(
        child: Text(AppLocalizations.of(context)?.emptyFile ?? 'Empty file'),
      );
    }

    final theme = Theme.of(context);
    final fontSize = 13.0 * fontScale;
    final rowExtent = fontSize * 1.5;
    final style = monoTextStyle(fontSize, theme.colorScheme.onSurface);
    final dimStyle = style.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      fontSize: fontSize * 0.85,
      height: 1.2,
    );

    return ListView.builder(
      controller: controller,
      itemCount: lines.length,
      itemExtent: rowExtent,
      padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
      itemBuilder: (context, i) {
        final line = lines[i];
        final isMatchRow = activeMatchLine == i && activeMatchLocal != null;

        final matchStyle = style.copyWith(
          backgroundColor: theme.colorScheme.tertiaryContainer.withValues(
            alpha: 0.9,
          ),
        );
        InlineSpan lineSpan;
        if (isMatchRow) {
          final (s, e) = activeMatchLocal!;
          final cs = s.clamp(0, line.length);
          final ce = e.clamp(cs, line.length);
          lineSpan = TextSpan(
            children: [
              TextSpan(text: line.substring(0, cs)),
              TextSpan(text: line.substring(cs, ce), style: matchStyle),
              TextSpan(text: line.substring(ce)),
            ],
          );
        } else {
          lineSpan = TextSpan(text: line);
        }

        if (lineSpanBuilder != null) {
          lineSpan = lineSpanBuilder!(i, line, matchStyle);
        }
        return Row(
          children: [
            Text('${i + 1}'.padLeft(6), style: dimStyle),
            const SizedBox(width: 8),
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Text.rich(
                  lineSpan,
                  style: style,
                  softWrap: false,
                  maxLines: 1,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Streaming safe-byte view (arbitrarily large local files)
// ---------------------------------------------------------------------------

/// One text window's byte budget. Paging and goto rebase the window anywhere in
/// the file; this is a memory bound, not a limit on which bytes can be viewed.
const int kMaxIndexedBytes = 4 * 1024 * 1024;
const int kMaxLineRenderBytes = 8 * 1024;

/// Line-indexed view over a [ViewBytesSource]: lines are discovered by scans
/// ([kMaxIndexedBytes] cap) and rendered either as decoded text ([rawText])
/// or as safe ASCII/binary ([binaryMode]). Column one shows the byte offset
/// of each line like the hex view, which keeps huge files orientable.
class StreamingSafeView extends StatefulWidget {
  final ViewBytesSource source;
  final bool binaryMode;
  final bool rawText;
  final String encoding;
  final double fontScale;
  final ScrollController? controller;

  /// Active byte-search match run (absolute offsets), or null.
  final int? matchStart;
  final int? matchEnd;

  /// When this byte offset changes (non-null) the view jumps to the line
  /// containing it — used by goto/match navigation from the dialog.
  final int? scrollToByte;

  /// Distinguishes repeated explicit jumps from unrelated parent rebuilds.
  final int scrollRequest;
  final bool wordWrap;

  const StreamingSafeView({
    super.key,
    required this.source,
    required this.fontScale,
    this.controller,
    this.binaryMode = false,
    this.rawText = false,
    this.encoding = 'utf8',
    this.matchStart,
    this.matchEnd,
    this.scrollToByte,
    this.scrollRequest = 0,
    this.wordWrap = false,
  });

  @override
  State<StreamingSafeView> createState() => _StreamingSafeViewState();
}

class _StreamingSafeViewState extends State<StreamingSafeView> {
  final List<int> _lineOffsets = [0];
  final _listKey = GlobalKey();
  final Map<int, GlobalKey> _rowKeys = {};
  int _windowStart = 0;
  int _windowEnd = 0;
  int _indexedBytes = 0;
  int _publishedThrough = 0;
  int? _pendingTarget;
  bool _windowDone = false;
  String? _error;
  static const int _indexChunk = 128 * 1024;
  static const int _maximumLines = 200000;

  int get _unit => widget.rawText ? viewerCodeUnitBytes(widget.encoding) : 1;
  // Bound each paragraph's layout work even for minified multi-megabyte lines.
  int get _renderBudget => widget.wordWrap ? 1024 : 2048;
  double get _rowExtent => 13.0 * widget.fontScale * 1.5;
  int get _offsetDigits => (widget.source.size > 0 ? widget.source.size - 1 : 0)
      .toRadixString(16)
      .length
      .clamp(8, 16);

  @override
  void initState() {
    super.initState();
    _resetWindow(
      widget.scrollToByte ?? 0,
      center: !widget.wordWrap && widget.scrollToByte != null,
    );
  }

  @override
  void didUpdateWidget(StreamingSafeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.source, widget.source) ||
        oldWidget.encoding != widget.encoding ||
        oldWidget.rawText != widget.rawText) {
      _resetWindow(
        widget.scrollToByte ?? 0,
        center: !widget.wordWrap && widget.scrollToByte != null,
      );
      return;
    }
    if (oldWidget.wordWrap != widget.wordWrap) {
      _resetWindow(_firstVisibleByte() ?? widget.scrollToByte ?? _windowStart);
      return;
    }
    final target = widget.scrollToByte;
    if (target != null &&
        (target != oldWidget.scrollToByte ||
            widget.scrollRequest != oldWidget.scrollRequest)) {
      _jumpToByte(target);
    }
  }

  void _resetWindow(int requested, {bool center = false}) {
    final size = widget.source.size;
    final target = requested.clamp(0, size > 0 ? size - 1 : 0);
    var start = (target - (center ? 128 * 1024 : 0)).clamp(0, size);
    if (widget.rawText) {
      start = alignViewerTextOffset(widget.source, start, widget.encoding);
    }
    _windowStart = start;
    _windowEnd = (start + kMaxIndexedBytes).clamp(0, size);
    if (widget.rawText && _windowEnd < size) {
      _windowEnd = alignViewerTextOffset(
        widget.source,
        _windowEnd,
        widget.encoding,
      );
    }
    _indexedBytes = start;
    _publishedThrough = start;
    _lineOffsets
      ..clear()
      ..add(start);
    _windowDone = false;
    _error = null;
    _pendingTarget = target;
    _rowKeys.clear();
    WidgetsBinding.instance.addPostFrameCallback((_) => _indexMore());
  }

  int? _firstVisibleByte() {
    final viewport = _listKey.currentContext?.findRenderObject();
    if (viewport is! RenderBox || !viewport.hasSize) return null;
    final top = viewport.localToGlobal(Offset.zero).dy;
    final bottom = top + viewport.size.height;
    int? result;
    double? firstY;
    for (final entry in _rowKeys.entries) {
      final row = entry.value.currentContext?.findRenderObject();
      if (row is! RenderBox || !row.attached || !row.hasSize) continue;
      final y = row.localToGlobal(Offset.zero).dy;
      if (y + row.size.height > top &&
          y < bottom &&
          (firstY == null || y < firstY)) {
        result = entry.key;
        firstY = y;
      }
    }
    return result;
  }

  GlobalKey _keyForRow(int offset) {
    final existing = _rowKeys[offset];
    if (existing != null) return existing;
    if (_rowKeys.length >= 256) _rowKeys.remove(_rowKeys.keys.first);
    return _rowKeys[offset] = GlobalKey();
  }

  int _lineIndexOfOffset(int byteOffset) {
    var lo = 0;
    var hi = _lineOffsets.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) ~/ 2;
      if (_lineOffsets[mid] <= byteOffset) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  void _jumpToByte(int requested, {bool indexed = false}) {
    final offset = requested.clamp(
      0,
      widget.source.size > 0 ? widget.source.size - 1 : 0,
    );
    // Wrapped blocks have variable heights. Rebase explicit navigation at the
    // target instead of applying fixed-row scroll arithmetic to those blocks.
    if (widget.wordWrap && !indexed) {
      setState(() => _resetWindow(offset));
      return;
    }
    if (offset < _windowStart || offset >= _windowEnd) {
      setState(() => _resetWindow(offset, center: true));
      return;
    }
    if (offset >= _indexedBytes && !_windowDone) {
      _pendingTarget = offset;
      return;
    }
    _pendingTarget = null;
    final controller = widget.controller;
    if (controller == null ||
        !controller.hasClients ||
        controller.positions.length != 1) {
      return;
    }
    final target = widget.wordWrap
        ? 0.0
        : 4.0 + _lineIndexOfOffset(offset) * _rowExtent;
    controller.jumpTo(target.clamp(0.0, controller.position.maxScrollExtent));
  }

  bool _newline(List<int> bytes, int index) {
    if (_unit == 1) return bytes[index] == 10;
    if (index + _unit > bytes.length) return false;
    final big = widget.encoding.endsWith('be');
    for (var j = 0; j < _unit; j++) {
      if (bytes[index + j] != (j == (big ? _unit - 1 : 0) ? 10 : 0)) {
        return false;
      }
    }
    return true;
  }

  void _indexMore() {
    if (!mounted || _windowDone || _error != null) return;
    try {
      final end = (_indexedBytes + _indexChunk).clamp(0, _windowEnd);
      final bytes = widget.source.readSync(_indexedBytes, end - _indexedBytes);
      var consumed = bytes.length;
      for (var i = 0; i < bytes.length; i += _unit) {
        final next = _indexedBytes + i + _unit;
        final newline = _newline(bytes, i);
        final longLine = next - _lineOffsets.last >= _renderBudget;
        final boundary =
            !widget.rawText ||
            !longLine ||
            alignViewerTextOffset(widget.source, next, widget.encoding) == next;
        if (next <= end && (newline || (longLine && boundary))) {
          _lineOffsets.add(next);
          if (_lineOffsets.length >= _maximumLines) {
            consumed = i + _unit;
            _windowEnd = _indexedBytes + consumed;
            break;
          }
        }
      }
      _indexedBytes += consumed;
      _windowDone = _indexedBytes >= _windowEnd;
    } catch (error) {
      _error = '$error';
      _windowDone = true;
    }
    final target = _pendingTarget;
    if (_windowDone ||
        _publishedThrough == _windowStart ||
        _indexedBytes - _publishedThrough >= 512 * 1024 ||
        (target != null && target < _indexedBytes)) {
      // Already-visible rows do not change while the index grows. Avoid
      // rebuilding and decoding them for every scanned input chunk.
      setState(() => _publishedThrough = _indexedBytes);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final target = _pendingTarget;
      if (target != null && (target < _indexedBytes || _windowDone)) {
        _jumpToByte(target, indexed: true);
      }
      if (!_windowDone) _indexMore();
    });
  }

  String _decode(List<int> bytes) => widget.rawText
      ? InternalViewerService.decodeTextForView(
          Uint8List.fromList(bytes),
          encoding: widget.encoding,
        ).text
      : InternalViewerService.renderSafeBytes(
          Uint8List.fromList(bytes),
          binaryMode: widget.binaryMode,
        );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = monoTextStyle(
      13 * widget.fontScale,
      theme.colorScheme.onSurface,
    );
    final dim = style.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      fontSize: style.fontSize! * .85,
    );
    return Column(
      children: [
        if (_windowStart > 0 || _windowEnd < widget.source.size)
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton(
                onPressed: _windowStart == 0
                    ? null
                    : () => setState(
                        () => _resetWindow(
                          (_windowStart - kMaxIndexedBytes).clamp(
                            0,
                            widget.source.size,
                          ),
                        ),
                      ),
                child: Text(context.commanderTr("Previous text window")),
              ),
              Text(
                context.commanderTr("Bytes {0}–{1} of {2}", [
                  _windowStart,
                  _windowEnd,
                  widget.source.size,
                ]),
                style: dim,
              ),
              TextButton(
                onPressed: !_windowDone || _windowEnd >= widget.source.size
                    ? null
                    : () => setState(() => _resetWindow(_windowEnd)),
                child: Text(context.commanderTr("Next text window")),
              ),
            ],
          ),
        if (!_windowDone) const LinearProgressIndicator(),
        if (_error != null)
          Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
        Expanded(
          child: ListView.builder(
            key: _listKey,
            controller: widget.controller,
            itemCount: _lineOffsets.length,
            itemExtent: widget.wordWrap ? null : _rowExtent,
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
            itemBuilder: (context, i) {
              final start = _lineOffsets[i];
              final end = i + 1 < _lineOffsets.length
                  ? _lineOffsets[i + 1]
                  : _indexedBytes;
              final bytes = widget.source.readSync(
                start,
                (end - start).clamp(0, kMaxLineRenderBytes + 4),
              );
              var text = _decode(bytes);
              if (text.endsWith('\n')) {
                text = text.substring(0, text.length - 1);
              }
              if (text.endsWith('\r')) {
                text = text.substring(0, text.length - 1);
              }
              InlineSpan span = TextSpan(text: text);
              final ms = widget.matchStart;
              final me = widget.matchEnd;
              if (ms != null &&
                  me != null &&
                  me > start &&
                  ms < start + bytes.length) {
                final byteStart = (ms - start).clamp(0, bytes.length);
                final byteEnd = (me - start).clamp(byteStart, bytes.length);
                final first = _decode(bytes.sublist(0, byteStart)).length
                    .clamp(0, text.length);
                final last = _decode(bytes.sublist(0, byteEnd)).length
                    .clamp(first, text.length);
                span = TextSpan(
                  children: [
                    TextSpan(text: text.substring(0, first)),
                    TextSpan(
                      text: text.substring(first, last),
                      style: style.copyWith(
                        backgroundColor: theme.colorScheme.tertiaryContainer
                            .withValues(alpha: .9),
                      ),
                    ),
                    TextSpan(text: text.substring(last)),
                  ],
                );
              }
              return Row(
                key: _keyForRow(start),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    start
                        .toRadixString(16)
                        .toUpperCase()
                        .padLeft(_offsetDigits, '0'),
                    style: dim,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: widget.wordWrap
                        ? Text.rich(span, style: style, softWrap: true)
                        : SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Text.rich(
                              span,
                              style: style,
                              softWrap: false,
                              maxLines: 1,
                            ),
                          ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// PDF page panel (pdfx)
// ---------------------------------------------------------------------------

class _WindowsPdfRaster extends StatefulWidget {
  const _WindowsPdfRaster({
    super.key,
    required this.document,
    required this.pageNumber,
    required this.viewport,
    required this.fitWidth,
    required this.zoom,
    required this.vertical,
    required this.horizontal,
    required this.landAtEnd,
    required this.onShown,
  });

  final PdfDocument document;
  final int pageNumber;
  final Size viewport;
  final bool fitWidth;
  final double zoom;
  final ScrollController vertical;
  final ScrollController horizontal;

  /// Open the next shown page at its bottom, for scrolling backwards.
  final bool landAtEnd;
  final ValueChanged<int> onShown;

  @override
  State<_WindowsPdfRaster> createState() => _WindowsPdfRasterState();
}

typedef _PdfRaster = ({int page, Size size, Uint8List bytes});

class _WindowsPdfRasterState extends State<_WindowsPdfRaster> {
  Object? _request;
  _PdfRaster? _shown;
  bool _failed = false;
  Future<void> _queue = Future<void>.value();

  Future<_PdfRaster?> _render(
    Object request,
    PdfDocument document,
    int number,
    Size viewport,
    double deviceRatio,
    double zoom,
    bool fitWidth,
  ) async {
    if (!mounted || request != _request) return null;
    final page = await document.getPage(number);
    try {
      if (!mounted || request != _request) return null;
      if (page.width <= 0 || page.height <= 0) {
        throw const FormatException('Invalid PDF page size');
      }
      final widthScale = math.max(1.0, viewport.width - 12) / page.width;
      final heightScale = math.max(1.0, viewport.height - 12) / page.height;
      final scale =
          (fitWidth ? widthScale : math.min(widthScale, heightScale)) * zoom;
      final size = Size(page.width * scale, page.height * scale);
      // Bound the allocation and render actual device pixels at each zoom.
      final density = math.min(
        deviceRatio,
        math.min(
          4096 / size.longestSide,
          math.sqrt(8 * 1024 * 1024 / (size.width * size.height)),
        ),
      );
      final raster = await page.render(
        width: math.max(1.0, (size.width * density).floorToDouble()),
        height: math.max(1.0, (size.height * density).floorToDouble()),
        format: PdfPageImageFormat.png,
        backgroundColor: '#FFFFFF',
      );
      if (raster == null) throw const FormatException('PDF rendering failed');
      // Decode before showing, so the new page replaces the old one in a
      // single frame.
      if (!mounted || request != _request) return null;
      await precacheImage(MemoryImage(raster.bytes), context);
      return (page: number, size: size, bytes: raster.bytes);
    } finally {
      await page.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    final deviceRatio = MediaQuery.devicePixelRatioOf(context);
    final request = (
      widget.document,
      widget.pageNumber,
      widget.viewport,
      deviceRatio,
      widget.zoom,
      widget.fitWidth,
    );
    if (_request != request) {
      _request = request;
      _queue = _queue.then((_) async {
        _PdfRaster? next;
        var failed = false;
        try {
          next = await _render(
            request,
            request.$1,
            request.$2,
            request.$3,
            request.$4,
            request.$5,
            request.$6,
          );
        } catch (_) {
          failed = true;
        }
        if (!mounted || request != _request || (next == null && !failed)) {
          return;
        }
        // The old page keeps its scroll position until it is replaced.
        if (_shown != null && next != null && next.page != _shown!.page) {
          // Set before layout, so the new page never paints elsewhere first.
          final end = next.size.height + 12 - widget.viewport.height;
          if (widget.vertical.hasClients) {
            widget.vertical.jumpTo(widget.landAtEnd ? math.max(0, end) : 0);
          }
          if (widget.horizontal.hasClients) widget.horizontal.jumpTo(0);
        }
        setState(() {
          _failed = failed;
          _shown = next ?? _shown;
        });
        widget.onShown(request.$2);
      });
    }
    if (_failed) {
      return Center(child: Text(context.commanderTr('Could not open PDF')));
    }
    // Keep the previous page visible while the next one renders. A spinner
    // here would flash the dark background on every page change.
    final raster = _shown;
    if (raster == null) {
      return const Center(child: CircularProgressIndicator());
    }
    return Scrollbar(
      controller: widget.horizontal,
      child: SingleChildScrollView(
        controller: widget.horizontal,
        scrollDirection: Axis.horizontal,
        child: SizedBox(
          width: math.max(widget.viewport.width, raster.size.width + 12),
          height: widget.viewport.height,
          child: Scrollbar(
            controller: widget.vertical,
            child: SingleChildScrollView(
              controller: widget.vertical,
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Center(
                child: Image.memory(
                  raster.bytes,
                  width: raster.size.width,
                  height: raster.size.height,
                  filterQuality: FilterQuality.high,
                  gaplessPlayback: true,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

bool get useWindowsPdfiumPages =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

class PdfPagePanel extends StatefulWidget {
  final PdfController controller;
  final PdfDocument? document;

  const PdfPagePanel({super.key, required this.controller, this.document});
  @override
  State<PdfPagePanel> createState() => PdfPagePanelState();
}

class PdfPagePanelState extends State<PdfPagePanel> {
  late PdfControllerPinch controller = PdfControllerPinch(
    document: widget.controller.document,
  );
  Size _viewport = Size.zero;
  final _pdfVertical = ScrollController();
  final _pdfHorizontal = ScrollController();
  double _windowsZoom = 1;
  bool _windowsFitWidth = false;
  int _windowsPage = 1;
  static bool get _usesSimpleViewer => useWindowsPdfiumPages;

  void scrollPage(int direction) {
    if (_usesSimpleViewer) {
      if (_pdfVertical.hasClients) {
        final position = _pdfVertical.position;
        final target =
            (position.pixels + direction * position.viewportDimension).clamp(
              position.minScrollExtent,
              position.maxScrollExtent,
            );
        if (target != position.pixels) {
          _pdfVertical.jumpTo(target);
          return;
        }
      }
      _jumpWindowsPage(_windowsPage + direction);
      return;
    }
    final count = controller.pagesCount;
    if (count == null || count == 0) return;
    final last = controller.getPageRect(count);
    if (last == null || _viewport.isEmpty) return;
    final old = controller.value.getTranslation();
    final documentHeight = last.bottom * controller.zoomRatio;
    final maxY = documentHeight > _viewport.height
        ? documentHeight - _viewport.height
        : 0.0;
    final top = (-old.y + direction * _viewport.height).clamp(0.0, maxY);
    final view = controller.value.clone()
      ..setTranslationRaw(old.x, -top, old.z);
    controller.value = view;
  }

  void _scale(double scale, {Offset? sceneCenter}) {
    controller.value = pdfZoomTransform(
      controller.value,
      _viewport,
      scale,
      sceneCenter: sceneCenter,
    );
  }

  void zoomBy(double factor) {
    if (_usesSimpleViewer) {
      setState(() => _windowsZoom = (_windowsZoom * factor).clamp(.25, 8));
    } else {
      _scale(controller.value.getMaxScaleOnAxis() * factor);
    }
  }

  void _fit(bool width) {
    if (_usesSimpleViewer) {
      setState(() {
        _windowsFitWidth = width;
        _windowsZoom = 1;
      });
      if (_pdfVertical.hasClients) _pdfVertical.jumpTo(0);
      if (_pdfHorizontal.hasClients) _pdfHorizontal.jumpTo(0);
      return;
    }
    if (controller.pagesCount == null) return;
    final rect = controller.getPageRect(controller.page);
    if (rect == null || rect.isEmpty) return;
    final x = _viewport.width / rect.width;
    final y = _viewport.height / rect.height;
    _scale(width ? x : (x < y ? x : y), sceneCenter: rect.center);
  }

  @override
  void didUpdateWidget(PdfPagePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_usesSimpleViewer &&
        !identical(oldWidget.controller, widget.controller)) {
      _windowsPage = 1;
    }
    if (!_usesSimpleViewer &&
        !identical(oldWidget.controller, widget.controller)) {
      final old = controller;
      controller = PdfControllerPinch(document: widget.controller.document);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        old.dispose();
      });
    }
  }

  @override
  void dispose() {
    _pdfVertical.dispose();
    _pdfHorizontal.dispose();
    if (!_usesSimpleViewer) controller.dispose();
    super.dispose();
  }

  int? _shownPage;
  bool _landAtEnd = false;

  /// The page's own scroll view takes the wheel first. At its edge, or when
  /// the whole page fits, the wheel turns the page.
  void _onWheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent ||
        event.scrollDelta.dy == 0 ||
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isShiftPressed) {
      return;
    }
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      // One page at a time; wait until the requested one is visible.
      if (_shownPage != _windowsPage) return;
      final back = event.scrollDelta.dy < 0;
      _jumpWindowsPage(_windowsPage + (back ? -1 : 1), landAtEnd: back);
    });
  }

  void _jumpWindowsPage(int page, {bool landAtEnd = false}) {
    final count = widget.document?.pagesCount ?? 0;
    if (page == _windowsPage || page < 1 || page > count) return;
    setState(() {
      _windowsPage = page;
      _landAtEnd = landAtEnd;
    });
  }

  @override
  Widget build(BuildContext context) {
    final BasePdfController pages = _usesSimpleViewer
        ? widget.controller
        : controller;
    void jumpToPage(int target) {
      if (_usesSimpleViewer) {
        _jumpWindowsPage(target);
      } else {
        controller.jumpToPage(target);
      }
    }

    return DocumentPageControlsLayout(
      controls: [
        IconButton(
          tooltip: PageNavigationStrings(context).text('first'),
          icon: const Icon(Icons.first_page, size: 20),
          onPressed: () => jumpToPage(1),
        ),
        IconButton(
          tooltip: PageNavigationStrings(context).text('previous'),
          icon: const Icon(Icons.chevron_left, size: 20),
          onPressed: () {
            final current = _usesSimpleViewer ? _windowsPage : pages.page;
            if (current > 1) {
              jumpToPage(current - 1);
            }
          },
        ),
        IconButton(
          tooltip: context.commanderTr('Zoom out'),
          onPressed: () => zoomBy(1 / 1.2),
          icon: const Icon(Icons.zoom_out),
        ),
        if (_usesSimpleViewer)
          Text('${(_windowsZoom * 100).round()}%')
        else
          ValueListenableBuilder<Matrix4>(
            valueListenable: controller,
            builder: (context, value, _) =>
                Text('${(value.getMaxScaleOnAxis() * 100).round()}%'),
          ),
        IconButton(
          tooltip: context.commanderTr('Zoom in'),
          onPressed: () => zoomBy(1.2),
          icon: const Icon(Icons.zoom_in),
        ),
        ...documentFitButtons(
          context,
          onWidth: () => _fit(true),
          onPage: () => _fit(false),
        ),
        if (_usesSimpleViewer)
          Text('$_windowsPage / ${widget.document?.pagesCount ?? 0}')
        else
          PdfPageNumber(
            controller: pages,
            builder: (_, __, page, total) =>
                Text('$page / $total', style: const TextStyle(fontSize: 12)),
          ),
        IconButton(
          tooltip: PageNavigationStrings(context).text('next'),
          icon: const Icon(Icons.chevron_right, size: 20),
          onPressed: () {
            final current = _usesSimpleViewer ? _windowsPage : pages.page;
            final count = _usesSimpleViewer
                ? widget.document?.pagesCount
                : pages.pagesCount;
            if (count == null || current < count) jumpToPage(current + 1);
          },
        ),
        IconButton(
          tooltip: PageNavigationStrings(context).text('last'),
          icon: const Icon(Icons.last_page, size: 20),
          onPressed: () {
            final count = _usesSimpleViewer
                ? widget.document?.pagesCount
                : pages.pagesCount;
            if (count != null && count > 0) jumpToPage(count);
          },
        ),
      ],
      child: LayoutBuilder(
        builder: (context, box) {
          _viewport = Size(box.maxWidth, box.maxHeight);
          // The Windows pdfx implementation renders images, not textures.
          if (_usesSimpleViewer) {
            final doc = widget.document;
            return doc == null
                ? const Center(child: CircularProgressIndicator())
                : Listener(
                    onPointerSignal: _onWheel,
                    child: _WindowsPdfRaster(
                      key: ObjectKey(doc),
                      landAtEnd: _landAtEnd,
                      onShown: (page) => _shownPage = page,
                      document: doc,
                      pageNumber: _windowsPage,
                      viewport: _viewport,
                      fitWidth: _windowsFitWidth,
                      zoom: _windowsZoom,
                      vertical: _pdfVertical,
                      horizontal: _pdfHorizontal,
                    ),
                  );
          }
          return PdfViewPinch(
            controller: controller,
            minScale: .25,
            maxScale: 16,
            scrollDirection: Axis.vertical,
          );
        },
      ),
    );
  }
}
