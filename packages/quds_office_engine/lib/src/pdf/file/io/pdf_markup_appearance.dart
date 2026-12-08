import 'dart:math' as math;

import '../../pdf_canvas.dart';
import '../cos/pdf_cos.dart';
import '../model/pdf_annot.dart';
import '../model/pdf_page_info.dart';

/// Vector appearances for authored markup and existing markup lacking /AP.
abstract final class PdfMarkupAppearance {
  static bool supports(String subtype) => switch (subtype) {
    'Highlight' ||
    'Underline' ||
    'StrikeOut' ||
    'Squiggly' ||
    'Ink' ||
    'Square' ||
    'Circle' ||
    'Text' ||
    'Redact' => true,
    _ => false,
  };

  static PdfCosArray annotationRect(PdfRect rect, PdfBox crop) => PdfCosArray([
    PdfCosReal(crop.llx + rect.x),
    PdfCosReal(crop.ury - rect.y - rect.height),
    PdfCosReal(crop.llx + rect.x + rect.width),
    PdfCosReal(crop.ury - rect.y),
  ]);

  static List<PdfQuad> quadsFor(PdfAnnot annot) {
    if (!const {
      'Highlight',
      'Underline',
      'StrikeOut',
      'Squiggly',
    }.contains(annot.subtype)) {
      return const [];
    }
    if (annot.quads.isNotEmpty) return annot.quads;
    final rect = annot.rect;
    final right = rect.x + rect.width;
    final bottom = rect.y + rect.height;
    return [
      PdfQuad(
        x1: rect.x,
        y1: rect.y,
        x2: right,
        y2: rect.y,
        x3: right,
        y3: bottom,
        x4: rect.x,
        y4: bottom,
      ),
    ];
  }

  static PdfCosStream draw(PdfAnnot annot) {
    final rect = annot.rect;
    final w = rect.width;
    final h = rect.height;
    final canvas = PdfCanvas(w, h);
    final color = (annot.color & 0xffffff).toRadixString(16).padLeft(6, '0');
    double x(double pageX) => pageX - rect.x;
    double y(double pageY) => pageY - rect.y;
    final strokeWidth = math.min(1.5, math.min(w, h) / 3);
    canvas
      ..clipRect(0, 0, w, h)
      ..setStrokeColor(color)
      ..setLineCap(1)
      ..setLineJoin(1)
      ..setLineWidth(strokeWidth);
    final highlight = annot.subtype == 'Highlight';
    final alpha = (annot.color >>> 24) / 255;
    if (highlight || alpha < 1) {
      canvas.setAlpha(highlight && alpha == 1 ? .35 : alpha);
    }

    switch (annot.subtype) {
      case 'Highlight' || 'Underline' || 'StrikeOut' || 'Squiggly':
        final quads = quadsFor(annot);
        for (final quad in quads) {
          if (highlight) {
            canvas
              ..setFillColor(color)
              ..moveTo(x(quad.x1), y(quad.y1))
              ..lineTo(x(quad.x2), y(quad.y2))
              ..lineTo(x(quad.x3), y(quad.y3))
              ..lineTo(x(quad.x4), y(quad.y4))
              ..closePath()
              ..fill();
            continue;
          }
          final t = annot.subtype == 'StrikeOut' ? .5 : .86;
          final x1 = x(quad.x1 + (quad.x4 - quad.x1) * t);
          final y1 = y(quad.y1 + (quad.y4 - quad.y1) * t);
          final x2 = x(quad.x2 + (quad.x3 - quad.x2) * t);
          final y2 = y(quad.y2 + (quad.y3 - quad.y2) * t);
          canvas.moveTo(x1, y1);
          if (annot.subtype == 'Squiggly') {
            final dx = x2 - x1;
            final dy = y2 - y1;
            final length = math.sqrt(dx * dx + dy * dy);
            final waveBudget = (4096 ~/ quads.length).clamp(2, 2000);
            final steps = (length / 2.5).clamp(1, waveBudget).round();
            if (length > 0) {
              for (var i = 1; i < steps; i++) {
                final offset = i.isOdd ? 1.0 : -1.0;
                canvas.lineTo(
                  x1 + dx * i / steps - dy / length * offset,
                  y1 + dy * i / steps + dx / length * offset,
                );
              }
            }
          }
          canvas
            ..lineTo(x2, y2)
            ..stroke();
        }
      case 'Ink':
        for (final stroke in annot.ink) {
          if (stroke.length < 2) continue;
          canvas.moveTo(x(stroke.first.x), y(stroke.first.y));
          for (final point in stroke.skip(1)) {
            canvas.lineTo(x(point.x), y(point.y));
          }
          canvas.stroke();
        }
      case 'Square' || 'Circle':
        final inset = strokeWidth / 2;
        if (annot.subtype == 'Circle') {
          canvas.ellipse(inset, inset, w - strokeWidth, h - strokeWidth);
          canvas.stroke();
        } else {
          canvas.strokeRect(
            inset,
            inset,
            w - strokeWidth,
            h - strokeWidth,
            color,
          );
        }
      case 'Text':
        final fold = math.min(w, h) * .28;
        final inset = strokeWidth / 2;
        canvas
          ..setFillColor(color)
          ..setStrokeColor('423819')
          ..moveTo(inset, inset)
          ..lineTo(w - fold, inset)
          ..lineTo(w - inset, fold)
          ..lineTo(w - inset, h - inset)
          ..lineTo(inset, h - inset)
          ..closePath()
          ..fillAndStroke()
          ..moveTo(w - fold, inset)
          ..lineTo(w - fold, fold)
          ..lineTo(w - inset, fold)
          ..stroke();
      default:
        canvas.fillRect(0, 0, w, h, color);
    }
    final content = canvas.toStream();
    return PdfCosStream(
      PdfCosDict({
        'Type': const PdfCosName('XObject'),
        'Subtype': const PdfCosName('Form'),
        'BBox': PdfCosArray([
          const PdfCosInt(0),
          const PdfCosInt(0),
          PdfCosReal(w),
          PdfCosReal(h),
        ]),
        'Resources': PdfCosDict({
          if (canvas.alphaStates.isNotEmpty)
            'ExtGState': PdfCosDict({
              for (final state in canvas.alphaStates)
                state: PdfCosDict({
                  'Type': const PdfCosName('ExtGState'),
                  'CA': PdfCosReal(int.parse(state.substring(2)) / 1000),
                  'ca': PdfCosReal(int.parse(state.substring(2)) / 1000),
                  if (highlight) 'BM': const PdfCosName('Multiply'),
                }),
            }),
        }),
        'Length': PdfCosInt(content.length),
      }),
      content,
    );
  }
}
