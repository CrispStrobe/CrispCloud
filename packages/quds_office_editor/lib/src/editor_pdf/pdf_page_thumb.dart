import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show PipelineOwner;
import 'package:flutter/widgets.dart';
import 'package:quds_office_engine/pdf_file.dart';

import 'paint_pdf_display_list.dart';
import 'pdf_font_faces.dart';
import 'pdf_page_rotation.dart';
import 'pdf_raster.dart';

/// Live thumbnail of one PDF page (same display list as the canvas).
class PdfPageThumb extends LeafRenderObjectWidget {
  /// PdfPageThumb API.
  const PdfPageThumb({
    super.key,
    required this.list,
    this.selected = false,
    this.annots = const <PdfAnnot>[],
  });

  /// list API.
  final PdfDisplayList list;

  /// selected API.
  final bool selected;

  /// annots API.
  final List<PdfAnnot> annots;

  @override
  RenderObject createRenderObject(BuildContext context) {
    return RenderPdfPageThumb(list: list, selected: selected, annots: annots);
  }

  @override
  void updateRenderObject(
    BuildContext context,
    RenderPdfPageThumb renderObject,
  ) {
    renderObject
      ..list = list
      ..selected = selected
      ..annots = annots;
  }
}

/// Class RenderPdfPageThumb.
class RenderPdfPageThumb extends RenderBox {
  /// RenderPdfPageThumb API.
  RenderPdfPageThumb({
    required this._list,
    required this._selected,
    required this._annots,
  });

  PdfDisplayList _list;
  bool _selected;
  List<PdfAnnot> _annots;
  final _images = <PdfRasterKey, ui.Image>{};
  final _decoding = <PdfRasterKey>{};
  final _failedImages = <PdfRasterKey>{};
  static const _maxThumbnailImagePixels = 1024 * 1024;
  bool _disposed = false;
  var _imageEpoch = 0;
  late final VoidCallback _fontReadyListener = _onFontReady;

  /// list API.
  set list(PdfDisplayList value) {
    if (identical(_list, value)) {
      return;
    }
    final previous = _list;
    if ((previous is DeferredPdfDisplayList && !previous.isResolved) ||
        (value is DeferredPdfDisplayList && !value.isResolved) ||
        !identical(previous.ops, value.ops)) {
      _clearImages();
    }
    _list = value;
    markNeedsLayout();
    markNeedsPaint();
  }

  /// selected API.
  set selected(bool value) {
    if (_selected == value) {
      return;
    }
    _selected = value;
    markNeedsPaint();
  }

  /// annots API.
  set annots(List<PdfAnnot> value) {
    if (identical(_annots, value)) return;
    _annots = value;
    markNeedsPaint();
  }

  @override
  bool hitTestSelf(Offset position) => true;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    // Rebuild a retained fallback picture and restore any pending listeners
    // removed by detach, even when reparenting leaves layout unchanged.
    markNeedsPaint();
  }

  @override
  void performLayout() {
    final double maxW = constraints.maxWidth;
    final double pageW = _list.page.width <= 0 ? 595 : _list.page.width;
    final double pageH = _list.page.height <= 0 ? 842 : _list.page.height;
    final double w = maxW.isFinite && maxW > 0 ? maxW : 160;
    final double h = w * pageH / pageW;
    size = constraints.constrain(Size(w, h));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final epoch = _imageEpoch;
    final fonts = Set<Uint8List>.identity();
    for (final PdfPaintOp op in _list.ops) {
      if (op is PdfDrawText &&
          op.fontBytes != null &&
          fonts.add(op.fontBytes!)) {
        PdfFontFaces.ensure(op.fontBytes!, _fontReadyListener);
      }
      if (op is PdfDrawImage && !op.placeholder && op.bytes.isNotEmpty) {
        final key = PdfRaster.keyFor(op);
        if (!_images.containsKey(key) &&
            !_failedImages.contains(key) &&
            _decoding.add(key)) {
          unawaited(
            PdfRaster.decodeAsync(
              op,
              maxPixels: _maxThumbnailImagePixels,
              stillNeeded: () => attached && epoch == _imageEpoch,
            ).then(
              (image) {
                if (_disposed || epoch != _imageEpoch) {
                  image.dispose();
                  return;
                }
                _images[key] = image;
                _decoding.remove(key);
                if (attached) markNeedsPaint();
              },
              onError: (Object error) {
                if (_disposed || epoch != _imageEpoch) return;
                _decoding.remove(key);
                if (error is PdfRasterDecodeCancelled) {
                  if (attached) markNeedsPaint();
                } else {
                  _failedImages.add(key);
                }
              },
            ),
          );
        }
      }
    }
    final Canvas canvas = context.canvas;
    final pageW = _list.page.width <= 0 ? 595.0 : _list.page.width;
    final pageH = _list.page.height <= 0 ? 842.0 : _list.page.height;
    final scale = math.min(size.width / pageW, size.height / pageH);
    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFFFFFFFF),
    );
    canvas.clipRect(Offset.zero & size);
    canvas.translate(
      (size.width - pageW * scale) / 2,
      (size.height - pageH * scale) / 2,
    );
    canvas.scale(scale);
    canvas.save();
    applyPdfPageRotation(canvas, _list.page);
    PaintPdfDisplayList.paint(
      canvas,
      _list,
      resolveImage: (op) => _images[PdfRaster.keyFor(op)],
    );
    for (final PdfAnnot annot in _annots) {
      if (!annot.needsPreviewTint) continue;
      canvas.drawRect(
        Rect.fromLTWH(
          annot.rect.x,
          annot.rect.y,
          annot.rect.width,
          annot.rect.height,
        ),
        Paint()..color = Color(annot.color).withValues(alpha: 0.28),
      );
    }
    canvas.restore();
    canvas.restore();
    canvas.drawRect(
      offset & size,
      Paint()
        ..color = _selected ? const Color(0xFFC0392B) : const Color(0xFFB0B8C4)
        ..style = PaintingStyle.stroke
        ..strokeWidth = _selected ? 2.4 : 1,
    );
  }

  void _clearImages() {
    _imageEpoch++;
    for (final image in _images.values) {
      image.dispose();
    }
    _images.clear();
    _decoding.clear();
    _failedImages.clear();
  }

  void _onFontReady() {
    if (!_disposed && attached) markNeedsPaint();
  }

  @override
  void detach() {
    PdfFontFaces.removeListener(_fontReadyListener);
    super.detach();
  }

  @override
  void dispose() {
    _disposed = true;
    PdfFontFaces.removeListener(_fontReadyListener);
    _clearImages();
    super.dispose();
  }
}
