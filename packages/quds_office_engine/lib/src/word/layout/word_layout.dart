import 'dart:collection';
import 'dart:math' as math;

import '../../bidi/grapheme_clusters.dart';
import '../../bidi/line_breaker.dart';
import '../../bidi/office_hyphenator.dart';
import '../../bidi/uax9_bidi.dart';
import '../../fonts/font_metrics.dart';
import '../../fonts/gpos_mark_to_base.dart';
import '../../fonts/gsub_forms.dart';
import '../../fonts/office_font_set.dart';
import '../../fonts/office_typeface.dart';
import '../../fonts/sfnt_parser.dart';
import '../../visual/office_visual.dart';
import '../../xml/namespaces.dart';
import '../../xml/xml_node.dart';
import '../math/omml_document.dart';
import '../math/omml_layout.dart';
import '../model/wml_clone.dart';
import '../model/wml_document.dart';
import '../model/wml_run_edit.dart';
import '../model/word_fields.dart';
import '../model/word_link.dart';
import '../model/word_notes.dart';
import '../model/word_small_caps.dart';
import '../model/word_table.dart';
import '../model/word_table_double_border.dart';
import '../model/word_table_style_borders.dart';
import '../model/word_toc.dart';
import '../model/word_tree.dart';
import '../properties/wml_properties.dart';

part 'word_contained_layout.dart';
part 'word_chrome_frames.dart';
part 'word_incremental_layout.dart';
part 'word_note_layout.dart';
part 'word_run_measure.dart';
part 'word_table_row_layout.dart';
part 'word_table_border_layout.dart';
part 'word_wrap_layout.dart';

/// Class LaidOutGlyph.
class LaidOutGlyph {
  /// LaidOutGlyph API.
  LaidOutGlyph({
    required this.glyph,
    required this.x,
    required double y,
    required this.color,
    required this.fontSize,
    required this.bold,
    required this.underline,
    this.italic = false,
    this.kerning = true,
    this.strike = false,
    this.highlight,
    this.fontFamily,
    this.vertAlign = WmlVertAlign.baseline,
    this.positionHalfPoints = 0,
    this.hyperlink,
    List<int>? commentIds,
    this.displayText,
    this.displayOffset = 0,
    this.sourceEnd,
    this.actualText,
    double? advance,
    double? paintDx,
    double? paintDy,
  }) : // A named parameter cannot be private; y moves only in layout.
       // ignore: prefer_initializing_formals
       _y = y,
       commentIds = commentIds ?? const <int>[],
       advance = advance ?? glyph.advance,
       paintDx = paintDx ?? glyph.paintDx,
       paintDy = paintDy ?? glyph.paintDy;

  /// glyph API.
  final ShapedGlyph glyph;

  /// x API.
  double x;

  /// y API.
  double get y => _y;
  double _y;

  /// Vertical-alignment shift used for [y] by body paragraph layout, so an
  /// incremental layout can place the same line at another height with the
  /// same arithmetic (see `_translateParagraph`).
  double _baselineShift = 0;

  /// color API.
  final String color;

  /// fontSize API.
  final double fontSize;

  /// bold API.
  final bool bold;

  /// underline API.
  final WmlUnderline underline;

  /// italic API.
  final bool italic;

  /// Pair kerning selected by the effective native run threshold.
  final bool kerning;

  /// strike API.
  final bool strike;

  /// highlight API.
  final String? highlight;

  /// fontFamily API.
  final String? fontFamily;

  /// vertAlign API.
  final WmlVertAlign vertAlign;

  /// Independent native baseline position, positive upward, in half-points.
  final int positionHalfPoints;

  /// hyperlink API.
  final WmlHyperlink? hyperlink;

  /// commentIds API.
  final List<int> commentIds;

  /// Presentation text painted in place of a source range, including an
  /// automatic field label or a selected discretionary hyphen.
  /// All glyphs in one label share the source start/end; [displayOffset]
  /// identifies this glyph within [displayText] for shaping and hit testing.
  final String? displayText;
  final int displayOffset;
  final int? sourceEnd;

  /// Authored source for a synthetic character presentation. PDF exporters
  /// mark the complete display group with this text for copy and search.
  /// Automatic note labels intentionally leave this null.
  final String? actualText;

  int get logicalEnd =>
      sourceEnd ??
      glyph.logicalIndex +
          (glyph.sourceLength ?? (glyph.codePoint > 0xffff ? 2 : 1));

  /// advance API.
  double advance;

  /// Horizontal shift so tashkeel paints on its base letter.
  final double paintDx;

  /// Upward shift (font space) so tashkeel uses the GPOS mark anchor.
  final double paintDy;
}

/// Class LaidOutLine.
class LaidOutLine {
  /// LaidOutLine API.
  LaidOutLine({
    required this.glyphs,
    this.trailingGlyphs = const <LaidOutGlyph>[],
    this.trailsLeft = false,
    required this.x,
    required double y,
    required this.width,
    required this.height,
    required this.pageIndex,
    required this.justification,
    this.paragraphIndex = 0,
    this.listLabel,
    double listMarkerX = 0,
    this.isParagraphStart = false,
    this.isFooter = false,
    this.overlayText,
    this.overlayColor,
    this.overlaySize = 11,
    this.overlayBold = false,
    this.overlayBaseline,
    this.sourceText,
    this.sourceParagraph,
    this.proofingOffsets,
    this.emptyCaretOffset,
    this.sourceCaretEnd,
    this.tocTargetParagraph,
    this.tocLeader = false,
    this.hyperlink,
    this.justificationRatio = 0,
    double boxX = 0,
    double boxWidth = 0,
    this.isRepeatedTableHeader = false,
    this.horizontalScale = 1,
    // A named parameter cannot be private; y moves only in layout.
    // ignore: prefer_initializing_formals
  }) : _y = y,
       // ignore: prefer_initializing_formals
       _listMarkerX = listMarkerX,
       // ignore: prefer_initializing_formals
       _boxX = boxX,
       // ignore: prefer_initializing_formals
       _boxWidth = boxWidth;

  /// Shaped source spaces trimmed from the painted end of the line. They are
  /// not painted, but give trailing-space carets their real advance.
  final List<LaidOutGlyph> trailingGlyphs;

  /// Whether the trimmed spaces stand left of the text. They take the
  /// direction of the paragraph, whatever the last word is (UAX #9, L1).
  final bool trailsLeft;

  /// Exact model paragraph for this layout story, independent of body indexes.
  final WmlParagraph? sourceParagraph;

  /// A visual copy of a source row on a continuation page.
  final bool isRepeatedTableHeader;

  /// Horizontal scale of text outlines, already reflected in glyph positions.
  final double horizontalScale;

  /// Source insertion point for a blank paragraph or an empty soft-break line.
  final int? emptyCaretOffset;

  /// Last insertion point owned by this line, including clipped whitespace.
  final int? sourceCaretEnd;

  /// Note labels can add display-only UTF-16 units before/between source runs.
  /// A null entry denotes such a label; otherwise each entry is the original
  /// source offset. Null list means the identity mapping.
  final List<int?>? proofingOffsets;

  /// Baseline leading and ascent of a body paragraph line (null for other
  /// lines): with them `_translateParagraph` recomputes glyph heights exactly
  /// as paragraph layout does.
  ({double leading, double ascent})? _baseline;

  int? proofingOffsetAt(int layoutOffset) => proofingOffsets == null
      ? layoutOffset
      : layoutOffset < 0 || layoutOffset >= proofingOffsets!.length
      ? null
      : proofingOffsets![layoutOffset];

  /// Default table-cell inset, matching [WmlTableProps.cellMargin].
  ///
  /// Actual table layout uses each table's configured margin. This constant
  /// remains the fallback for callers without a table model.
  static const double tableCellPad = 4;

  /// Inner pad for absolutely placed [WmlFrame] text.
  static const double framePad = 8;

  /// glyphs API.
  final List<LaidOutGlyph> glyphs;

  /// x API.
  double x;

  /// y API.
  double get y => _y;
  double _y;

  /// width API.
  double width;

  /// height API.
  final double height;

  /// pageIndex API.
  final int pageIndex;

  /// justification API.
  final WmlJustification justification;

  /// paragraphIndex API.
  ///
  /// Mutable only so incremental layout can renumber reused lines after a
  /// paragraph was inserted or removed before them.
  int paragraphIndex;

  /// Logical source text covered by this line, including shaped note content.
  String get text {
    if (glyphs.isEmpty) return overlayText ?? '';
    final List<LaidOutGlyph> logical = List<LaidOutGlyph>.of(glyphs)
      ..sort(
        (LaidOutGlyph a, LaidOutGlyph b) =>
            a.glyph.logicalIndex.compareTo(b.glyph.logicalIndex),
      );
    final String? source = sourceText ?? sourceParagraph?.text;
    if (logical.any((glyph) => glyph.displayText != null)) {
      logical.sort((a, b) {
        final bySource = a.glyph.logicalIndex.compareTo(b.glyph.logicalIndex);
        return bySource != 0
            ? bySource
            : a.displayOffset.compareTo(b.displayOffset);
      });
      final out = StringBuffer();
      var lastDisplayStart = -1;
      var sourceOffset = logical.first.glyph.logicalIndex;
      for (final glyph in logical) {
        final at = glyph.glyph.logicalIndex;
        if (source != null && sourceOffset < at) {
          // Invisible authored controls can lie between painted glyphs.
          out.write(source.substring(sourceOffset, at.clamp(0, source.length)));
          sourceOffset = at;
        }
        if (glyph.glyph.isDiscretionaryHyphen) {
          out.write(glyph.actualText ?? '');
          sourceOffset = math.max(sourceOffset, glyph.logicalEnd);
          continue;
        }
        if (glyph.displayText case final String display) {
          if (glyph.glyph.logicalIndex != lastDisplayStart) out.write(display);
          lastDisplayStart = glyph.glyph.logicalIndex;
        } else if (source != null && glyph.glyph.logicalIndex < source.length) {
          out.write(
            source.substring(
              glyph.glyph.logicalIndex,
              glyph.logicalEnd.clamp(glyph.glyph.logicalIndex, source.length),
            ),
          );
        } else if (glyph.glyph.codePoint != 0) {
          out.writeCharCode(glyph.glyph.codePoint);
        }
        sourceOffset = math.max(sourceOffset, glyph.logicalEnd);
      }
      return out.toString();
    }
    if (source != null) {
      final int start = logical.first.glyph.logicalIndex.clamp(
        0,
        source.length,
      );
      final LaidOutGlyph last = logical.last;
      final int end = last.logicalEnd.clamp(start, source.length);
      return source.substring(start, end);
    }
    return String.fromCharCodes(
      logical.map((LaidOutGlyph g) => g.glyph.codePoint),
    );
  }

  /// listLabel API.
  final String? listLabel;

  /// Page X of the list marker (hanging indent / RTL-aware).
  double get listMarkerX => _listMarkerX;
  double _listMarkerX;

  /// isParagraphStart API.
  final bool isParagraphStart;

  /// isFooter API.
  final bool isFooter;

  /// overlayText API.
  final String? overlayText;

  /// overlayColor API.
  final String? overlayColor;

  /// overlaySize API.
  final double overlaySize;

  /// overlayBold API.
  final bool overlayBold;

  /// Baseline measured from the top of the line box for an overlay.
  final double? overlayBaseline;

  /// sourceText API.
  final String? sourceText;

  /// tocTargetParagraph API.
  final int? tocTargetParagraph;

  /// tocLeader API.
  final bool tocLeader;

  /// hyperlink API.
  final WmlHyperlink? hyperlink;

  /// Non-zero on wrapped justified lines. Last lines stay packed.
  final double justificationRatio;

  /// Page X of the paragraph content box (column / cell / frame origin).
  double get boxX => _boxX;
  double _boxX;

  /// Width of the paragraph content box, before first-line indent.
  double get boxWidth => _boxWidth;
  double _boxWidth;

  double _xInWrapBand(_WrapBand band) =>
      band.left +
      switch (justification) {
        WmlJustification.center => (band.width - width) / 2,
        WmlJustification.right => band.width - width,
        _ => 0.0,
      };

  void _moveToWrapBand(_WrapBand band, {required bool rightToLeft}) {
    final newX = _xInWrapBand(band);
    final dx = newX - x;
    for (final glyph in glyphs) {
      glyph.x += dx;
    }
    x = newX;
    if (listLabel != null) {
      _listMarkerX += rightToLeft
          ? band.left + band.width - (_boxX + _boxWidth)
          : band.left - _boxX;
    }
    _boxX = band.left;
    _boxWidth = band.width;
  }

  /// Stretches word spaces so the line fills [targetWidth], capping extreme
  /// gaps so narrow columns stay readable (soft justify when stretch is huge).
  void applyJustification({double? targetWidth}) {
    if (glyphs.isEmpty) {
      return;
    }
    if (justification != WmlJustification.justify &&
        justification != WmlJustification.distributed) {
      return;
    }
    if (justificationRatio == 0) {
      return;
    }
    final double target = targetWidth ?? width;
    var used = 0.0;
    final List<int> spaceIndexes = <int>[];
    for (int i = 0; i < glyphs.length; i++) {
      final LaidOutGlyph glyph = glyphs[i];
      used += glyph.advance;
      // Tabs keep their stop width; only word spaces absorb justify stretch.
      if (glyph.glyph.isSpace && glyph.glyph.codePoint != 0x09) {
        spaceIndexes.add(i);
      }
    }
    final double slack = target - used;
    final int spaces = spaceIndexes.length;
    if (spaces <= 0 || slack <= 0.5) {
      return;
    }
    final double em = glyphs[spaceIndexes.first].fontSize;
    // ~0.45em per gap ≈ Word-like comfort; beyond that, leave a slight shortfall
    // instead of "rivers" of white space in narrow columns.
    final double maxExtra = math.max(em * 0.45, 1.0);
    final double extra = math.min(slack / spaces, maxExtra);
    final Set<int> stretch = spaceIndexes.toSet();
    var x = this.x;
    for (int i = 0; i < glyphs.length; i++) {
      final LaidOutGlyph glyph = glyphs[i];
      glyph.x = x + glyph.paintDx;
      if (stretch.contains(i)) {
        glyph.advance += extra;
      }
      x += glyph.advance;
    }
    width = used + extra * spaces;
  }
}

/// Enum LaidOutBoxKind.
enum LaidOutBoxKind {
  tableCell,
  picture,
  chart,
  diagram,
  equation,
  tocEntry,
  frame,
  columnSep,
  paragraphShade,
  footnote,
  lineNumber,
}

/// Decorative box in page coordinates (table cell, picture, chart).
class LaidOutBox {
  late final _PictureWrapGeometry? _wrapGeometry = _pictureWrapGeometry(this);

  /// LaidOutBox API.
  LaidOutBox({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    this.fillColor,
    this.strokeColor = 'B0B0B0',
    this.paragraphIndex,
    this.paragraphEnd,
    this.kind = LaidOutBoxKind.tableCell,
    this.visual,
    this.equation,
    this.omml,
    this.table,
    this.tableRow,
    this.tableCol,
    this.tableGridCol,
    this.tableRowGeometry,
    this.tableAvailableWidth,
    this.tableCellInsetLeft = 0,
    this.tableCellInsetRight = 0,
    this.frame,
    this.strokeTop = true,
    this.strokeRight = true,
    this.strokeBottom = true,
    this.strokeLeft = true,
    this.strokeWidth = 0.5,
    this.cellBorders = const {},
    this.strokePattern = 'single',
    this.isNoteContent = false,
    this.isRepeatedTableHeader = false,
    this.isParagraphAnchoredPicture = false,
    this.pictureHorizontalOffsetOrigin,
    this.pictureColumnOffset,
    double? pictureDocxHorizontalOffset,
  }) : pictureDocxHorizontalOffset =
           pictureDocxHorizontalOffset ?? pictureColumnOffset;

  /// Owned by a body paragraph, with placement resolved from its text flow.
  final bool isParagraphAnchoredPicture;

  /// Page X from which a manual horizontal picture offset is measured.
  final double? pictureHorizontalOffsetOrigin;

  /// Fixed DOCX offset when the native reference differs from the layout.
  final double? pictureDocxHorizontalOffset;

  /// Resolved column offset for a picture positioned in a paragraph margin.
  final double? pictureColumnOffset;

  /// Nonempty for patterned column separators only. The pairs alternate
  /// painted and empty lengths in layout points.
  List<double> get columnSeparatorDash => kind == LaidOutBoxKind.columnSep
      ? WmlColumnSeparatorStroke.values
                .where((style) => style.odfValue == strokePattern)
                .firstOrNull
                ?.dash ??
            const []
      : const [];

  /// x API.
  double x;

  /// y API.
  double y;

  /// width API.
  double width;

  /// height API.
  double height;

  /// fillColor API.
  String? fillColor;

  /// strokeColor API.
  String strokeColor;

  /// paragraphIndex API.
  int? paragraphIndex;

  /// paragraphEnd API.
  int? paragraphEnd;

  /// kind API.
  LaidOutBoxKind kind;

  /// visual API.
  OfficeVisual? visual;

  /// equation API.
  WmlEquation? equation;

  /// omml API.
  LaidOutOmml? omml;

  /// table API.
  WmlTable? table;

  /// tableRow API.
  int? tableRow;

  /// tableCol API.
  int? tableCol;

  /// tableGridCol API.
  int? tableGridCol;

  /// Physical row bounds before vertically merged fragments are consolidated.
  ///
  /// Visible [tableRow] and paragraph ownership resolve to the merge origin;
  /// row selection and insertion still need the actual row on this page.
  ({int row, double y, double height})? tableRowGeometry;

  /// Width of the enclosing column, frame, or cell before sizing this table.
  double? tableAvailableWidth;

  /// Horizontal inset of the painted cell from its logical grid slot.
  final double tableCellInsetLeft;
  final double tableCellInsetRight;

  double get tableGridLeft => x - tableCellInsetLeft;
  double get tableGridRight => x + width + tableCellInsetRight;

  /// frame API.
  WmlFrame? frame;

  /// strokeTop API.
  bool strokeTop;

  /// strokeRight API.
  bool strokeRight;

  /// strokeBottom API.
  bool strokeBottom;

  /// strokeLeft API.
  bool strokeLeft;

  /// strokeWidth API.
  double strokeWidth;
  Map<WmlCellEdge, WmlCellBorder> cellBorders;
  String strokePattern;
  List<_CellBorderSpan>? _partialCellBorders;
  Map<WmlCellEdge, List<_CellBorderOverride>>? _cellBorderOverrides;
  _HorizontalBorderPartition? _topBorderPartition, _bottomBorderPartition;

  /// Physical table edges as straight strokes for both canvas and PDF.
  Iterable<
    ({double x1, double y1, double x2, double y2, double weight, String color})
  >
  tableBorderSegments() sync* {
    if (strokeColor == '00000000') return;
    final separating = table?.properties.separateCellBorders == true;
    final edges = <(WmlCellEdge, double, double, double, bool, _VisibleInk?)>[
      if (strokeTop) (WmlCellEdge.top, x, y, width, true, null),
      if (strokeBottom) (WmlCellEdge.bottom, x, y + height, width, true, null),
      if (strokeLeft) (WmlCellEdge.left, x, y, height, false, null),
      if (strokeRight) (WmlCellEdge.right, x + width, y, height, false, null),
      for (final span in _partialCellBorders ?? const <_CellBorderSpan>[])
        switch (span.side) {
          WmlCellEdge.top => (
            span.side,
            x + span.start,
            y,
            span.end - span.start,
            true,
            span.ink,
          ),
          WmlCellEdge.bottom => (
            span.side,
            x + span.start,
            y + height,
            span.end - span.start,
            true,
            span.ink,
          ),
          WmlCellEdge.left => (
            span.side,
            x,
            y + span.start,
            span.end - span.start,
            false,
            span.ink,
          ),
          WmlCellEdge.right => (
            span.side,
            x + width,
            y + span.start,
            span.end - span.start,
            false,
            span.ink,
          ),
        },
    ];
    for (final (edge, left, top, length, horizontal, resolved) in edges) {
      final ink = cellBorders[edge];
      final color = resolved?.color ?? ink?.color ?? strokeColor;
      final weight = resolved?.width ?? ink?.width ?? strokeWidth;
      if (color.isEmpty || !weight.isFinite || weight <= 0 || length <= 0) {
        continue;
      }
      final style = resolved?.style ?? ink?.style ?? strokePattern;
      final doubleLine = WordTableDoubleBorder.forStyle(style);
      final widths = doubleLine?.components(weight);
      final footprint = widths == null
          ? weight
          : widths.inner + widths.gap + widths.outer;
      final inward = !separating
          ? 0.0
          : (edge == WmlCellEdge.top || edge == WmlCellEdge.left ? 1 : -1) *
                footprint /
                2;
      ({
        double x1,
        double y1,
        double x2,
        double y2,
        double weight,
        String color,
      })
      segment(double start, double end, {double offset = 0, double? stroke}) =>
          (
            x1: left + (horizontal ? start : offset + inward),
            y1: top + (horizontal ? offset + inward : start),
            x2: left + (horizontal ? end : offset + inward),
            y2: top + (horizontal ? offset + inward : end),
            weight: stroke ?? weight,
            color: color,
          );
      if (widths != null) {
        final source = resolved?.sourceSide ?? edge;
        final innerFollows =
            source == WmlCellEdge.top || source == WmlCellEdge.left;
        final before = innerFollows ? widths.outer : widths.inner;
        final after = innerFollows ? widths.inner : widths.outer;
        yield segment(
          0,
          length,
          offset: -(widths.gap + after) / 2,
          stroke: before,
        );
        yield segment(
          0,
          length,
          offset: (widths.gap + before) / 2,
          stroke: after,
        );
      } else if (style == 'triple') {
        const count = 3;
        final unit = weight / (count * 2 - 1);
        for (var line = 0; line < count; line++) {
          yield segment(
            0,
            length,
            offset: (2 * line - count + 1) * unit,
            stroke: unit,
          );
        }
      } else if (const {
        'dotted',
        'dashed',
        'dashSmallGap',
        'dotDash',
        'dotDotDash',
      }.contains(style)) {
        final pattern = switch (style) {
          'dotted' => const [1, 2],
          'dashSmallGap' => const [2, 1],
          'dotDash' => const [4, 2, 1, 2],
          'dotDotDash' => const [4, 2, 1, 2, 1, 2],
          _ => const [4, 2],
        };
        final unit = math.max(weight, length / 2048);
        final minimumGap = style == 'dotted' || style == 'dashed' ? 1.0 : 0.0;
        var position = 0.0;
        while (position < length) {
          for (var i = 0; i < pattern.length && position < length; i += 2) {
            final end = position + unit * pattern[i];
            yield segment(position, math.min(length, end));
            position = end + math.max(minimumGap, unit * pattern[i + 1]);
          }
        }
      } else if (style != 'nil' && style != 'none') {
        yield segment(0, length);
      }
    }
  }

  /// True for note borders, drawings and separators, outside the body flow.
  final bool isNoteContent;

  /// Whether this box belongs to a repeated header on a continuation page.
  final bool isRepeatedTableHeader;
}

/// Class LaidOutBand.
class LaidOutBand {
  /// LaidOutBand API.
  const LaidOutBand({
    required this.left,
    required this.top,
    required this.width,
    required this.height,
  });

  /// left API.
  final double left;

  /// top API.
  final double top;

  /// width API.
  final double width;

  /// height API.
  final double height;

  /// contains API.
  bool contains(double x, double y) {
    return x >= left && x <= left + width && y >= top && y <= top + height;
  }
}

/// Class LaidOutPage.
class LaidOutPage {
  /// LaidOutPage API.
  LaidOutPage({
    required this.index,
    required this.width,
    required this.height,
    required this.lines,
    this.sectionIndex = 0,
    List<LaidOutBox>? frames,
    List<LaidOutLine>? header,
    List<LaidOutLine>? footer,
    List<LaidOutLine>? notes,
    LaidOutBand? headerBand,
    LaidOutBand? footerBand,
  }) : frames = frames ?? <LaidOutBox>[],
       header = header ?? <LaidOutLine>[],
       footer = footer ?? <LaidOutLine>[],
       notes = notes ?? <LaidOutLine>[],
       headerBand =
           headerBand ?? LaidOutBand(left: 0, top: 0, width: width, height: 72),
       footerBand =
           footerBand ??
           LaidOutBand(left: 0, top: height - 72, width: width, height: 72);

  /// index API.
  final int index;

  /// sectionIndex API.
  final int sectionIndex;

  /// width API.
  final double width;

  /// height API.
  final double height;

  /// lines API.
  final List<LaidOutLine> lines;

  /// frames API.
  final List<LaidOutBox> frames;

  /// header API.
  final List<LaidOutLine> header;

  /// footer API.
  final List<LaidOutLine> footer;

  /// Footnote lines stacked above the footer band.
  final List<LaidOutLine> notes;

  /// headerBand API.
  final LaidOutBand headerBand;

  /// footerBand API.
  final LaidOutBand footerBand;

  /// How the engine made this page, so incremental layout can remake it.
  _PageOrigin? _origin;
}

/// A line's position in the document's ordered pages and body lines.
typedef WordBodyLinePosition = ({int page, int line});

/// Class LaidOutDocument.
class LaidOutDocument {
  /// LaidOutDocument API.
  LaidOutDocument({
    required List<LaidOutPage> pages,
    required this.pageSize,
    this.isPreview = false,
    this.contentFitGrids = const {},
  }) : pages = List.unmodifiable(pages);

  /// Grids measured during this pass. Reused pages keep the prior grid.
  final Map<WmlTable, List<double>> contentFitGrids;

  /// A published prefix of an opening layout. Its metrics are still in use
  /// by the paginator and must not be modified for painting.
  final bool isPreview;

  /// Flow checkpoints recorded by the engine for incremental relayout.
  _IncrementalState? _incremental;

  /// True when [WordLayoutEngine.layout] can reuse this result for a local
  /// edit (see `reuse` and `dirtyParagraphs`).
  bool get supportsIncrementalReuse => _incremental != null;

  /// Call after mutating any laid-out line, glyph or box in place (for
  /// example paint-metric fitting): reusing such objects would no longer
  /// reproduce a fresh layout, so the next local edit falls back to the
  /// section-level path.
  void discardIncrementalState() {
    _incremental = null;
    _bodyLineIndex = null;
  }

  /// pages API.
  final List<LaidOutPage> pages;

  /// Resolved offsets for picture positions without a direct DOCX equivalent.
  Map<OfficeVisual, double> docxPictureHorizontalOffsets() => {
    for (final page in pages)
      for (final box in page.frames)
        if (box.visual != null && box.pictureDocxHorizontalOffset != null)
          box.visual!: box.pictureDocxHorizontalOffset!,
  };

  /// Positions for exporting paragraph-margin pictures to DOCX.
  Map<OfficeVisual, double> paragraphMarginPictureOffsets() => {
    for (final page in pages)
      for (final box in page.frames)
        if (box.visual != null && box.pictureColumnOffset != null)
          box.visual!: box.pictureColumnOffset!,
  };

  /// pageSize API.
  final WmlPageSize pageSize;

  Map<int, _BodyParagraphLines>? _bodyLineIndex;

  Map<int, _BodyParagraphLines> _indexBodyLines() {
    final index = <int, _BodyParagraphLines>{};
    for (var ordinal = 0; ordinal < pages.length; ordinal++) {
      final page = pages[ordinal];
      for (final (lineOffset, line) in page.lines.indexed) {
        if (line.isRepeatedTableHeader) continue;
        final group = index[line.paragraphIndex];
        if (group == null) {
          index[line.paragraphIndex] = _BodyParagraphLines(
            ordinal,
            page,
            lineOffset,
            line,
          );
        } else {
          group.include(ordinal, page, lineOffset, line);
        }
      }
    }
    return index;
  }

  _BodyParagraphLines? _bodyLinesAt(int paragraphIndex) =>
      (_bodyLineIndex ??= _indexBodyLines())[paragraphIndex];

  /// First body line in page order, used to reveal a paragraph.
  ({LaidOutPage page, LaidOutLine line})? firstBodyLine(int paragraphIndex) {
    final group = _bodyLinesAt(paragraphIndex);
    return group == null
        ? null
        : (page: pages[group.firstPage], line: group.firstLine);
  }

  /// Body lines in the same order as their containing pages.
  Iterable<({LaidOutPage page, LaidOutLine line})> bodyLinesOf(
    int paragraphIndex,
  ) sync* {
    for (final entry in bodyLineLocationsOf(paragraphIndex)) {
      yield (page: pages[entry.position.page], line: entry.line);
    }
  }

  /// Positions of a paragraph's lines in document order, including the last
  /// line in that order for caret movement across wraps.
  Iterable<
    ({WordBodyLinePosition position, LaidOutLine line, bool lastOfParagraph})
  >
  bodyLineLocationsOf(int paragraphIndex) sync* {
    final group = _bodyLinesAt(paragraphIndex);
    if (group == null) return;
    for (var page = group.firstPage; page <= group.lastPage; page++) {
      final lines = pages[page].lines;
      final first = page == group.firstPage ? group.firstLineOffset : 0;
      final end = page == group.lastPage
          ? group.lastLineOffset + 1
          : lines.length;
      for (var offset = first; offset < end; offset++) {
        final line = lines[offset];
        if (line.paragraphIndex != paragraphIndex ||
            line.isRepeatedTableHeader) {
          continue;
        }
        yield (
          position: (page: page, line: offset),
          line: line,
          lastOfParagraph:
              page == group.lastPage && offset == group.lastLineOffset,
        );
      }
    }
  }

  /// Steps through ordered body lines, skipping pages with no body text.
  LaidOutLine? bodyLineAtOffset(WordBodyLinePosition position, int delta) {
    var page = position.page;
    var line = position.line + delta;
    while (page >= 0 && page < pages.length) {
      final lines = pages[page].lines;
      if (line < 0) {
        page--;
        if (page >= 0) line += pages[page].lines.length;
      } else if (line >= lines.length) {
        line -= lines.length;
        page++;
      } else {
        return lines[line];
      }
    }
    return null;
  }

  /// Body line that owns the selection's trailing paragraph mark.
  LaidOutLine? lastBodyLine(int paragraphIndex) =>
      _bodyLinesAt(paragraphIndex)?.lastLine;

  /// Whether a body line of this paragraph follows [line] on this or a
  /// later page. Lines at the same vertical position may share a boundary.
  bool hasBodyLineAfter(LaidOutPage page, LaidOutLine line) {
    if (line.isRepeatedTableHeader) {
      return page.lines.any(
        (other) =>
            other.isRepeatedTableHeader &&
            other.paragraphIndex == line.paragraphIndex &&
            other.y > line.y + 0.01,
      );
    }
    final group = _bodyLinesAt(line.paragraphIndex);
    if (group == null) return false;
    final latest = group.pageWithMaxY;
    if (latest.index != page.index) return latest.index > page.index;
    if (identical(latest, page)) return group.maxY > line.y + 0.01;
    return page.lines.any(
      (other) =>
          other.paragraphIndex == line.paragraphIndex &&
          other.y > line.y + 0.01,
    );
  }

  // A layout publishes its pages in order. Index their geometry once, so
  // repaint and scrolling cost does not grow with the document length.
  late final List<double> _pageHeightPrefix = _indexPageHeights();

  List<double> _indexPageHeights() {
    final heights = List<double>.filled(pages.length + 1, 0);
    for (var i = 0; i < pages.length; i++) {
      heights[i + 1] = heights[i] + pages[i].height;
    }
    return heights;
  }

  /// The widest page, including the base page size for an empty layout.
  late final double maxPageWidth = pages.fold<double>(
    pageSize.width,
    (width, page) => math.max(width, page.width),
  );

  /// Vertical offset of page [index] in the stacked Word canvas.
  double pageStackTop(int index, double scale) {
    final count = index.clamp(0, pages.length);
    final extra = math.max(0, index - pages.length);
    return 24 * (count + extra + 1) +
        (_pageHeightPrefix[count] + extra * pageSize.height) * scale;
  }

  /// The page whose span (including half either gutter) contains [contentY].
  int pageIndexAtContentY(double contentY, double scale) {
    var low = 0;
    var high = math.max(0, pages.length - 1);
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (contentY < pageStackTop(middle + 1, scale) - 12) {
        high = middle;
      } else {
        low = middle + 1;
      }
    }
    return low;
  }
}

class _BodyParagraphLines {
  _BodyParagraphLines(
    this.firstPage,
    LaidOutPage page,
    this.firstLineOffset,
    this.firstLine,
  ) : lastPage = firstPage,
      lastLineOffset = firstLineOffset,
      lastLine = firstLine,
      pageWithMaxY = page,
      maxY = firstLine.y;

  final int firstPage;
  final int firstLineOffset;
  final LaidOutLine firstLine;
  int lastPage;
  int lastLineOffset;
  LaidOutLine lastLine;
  LaidOutPage pageWithMaxY;
  double maxY;

  void include(int ordinal, LaidOutPage page, int offset, LaidOutLine line) {
    lastPage = ordinal;
    lastLineOffset = offset;
    if (line.pageIndex > lastLine.pageIndex ||
        (line.pageIndex == lastLine.pageIndex && line.y > lastLine.y + 0.01)) {
      lastLine = line;
    }
    if (page.index > pageWithMaxY.index ||
        (page.index == pageWithMaxY.index && line.y > maxY)) {
      pageWithMaxY = page;
      maxY = line.y;
    }
  }
}

typedef _InlineFlowBreak = ({int offset, WmlBreakType type});
typedef _ColumnContinuation = ({
  int line,
  int offset,
  int nextBreak,
  bool usesPreparedBreaks,
});
typedef _ColumnRowFragment = ({
  double bottom,
  List<LaidOutLine> lines,
  List<LaidOutBox> frames,
});
typedef _MergedCellOwner = ({
  String? fillColor,
  int? paragraphIndex,
  int? paragraphEnd,
});
typedef _ColumnTableContinuation = ({
  WmlTable table,
  int row,
  int paragraphIndex,
  double headerHeight,
  double headerX,
  double headerTop,
  List<LaidOutLine> headerLines,
  List<LaidOutBox> headerFrames,
  _ColumnRowFragment? fragment,
  _SplitRowContinuation? splitRow,
  Map<WmlTableCell, _MergedCellOwner> continuedMerges,
});

class _ColumnTrialOverflow implements Exception {
  const _ColumnTrialOverflow();
}

class _Flow {
  _Flow(
    this.section,
    this.pages,
    this.makePage,
    this.sectionIndex,
    this.noteReserve,
    this.headerBodyTop, {
    this.columnLimit,
    this.trialTableRowHeights,
    this.forcedTableBreakRow,
  }) : trialColumnStarts = columnLimit == null ? null : <int>{},
       trialAuthoredColumnStarts = columnLimit == null ? null : <int>{},
       pageIndex = pages.length,
       y = section.margins.bodyTopInset,
       columnTop = section.margins.bodyTopInset;

  /// section API.
  final WmlSection section;

  /// sectionIndex API.
  final int sectionIndex;

  /// pages API.
  final List<LaidOutPage> pages;

  /// Function API.
  final LaidOutPage Function(
    WmlSection section,
    int index,
    List<LaidOutLine> lines,
    List<LaidOutBox> frames, {
    required int sectionIndex,
    required bool firstInSection,
  })
  /// makePage API.
  makePage;

  final double Function(int) noteReserve;
  final double Function(int pageIndex, {required bool firstInSection})
  headerBodyTop;

  /// A balancing trial may use less than the available page height.
  final double? columnLimit;
  final Set<int>? trialColumnStarts;
  final Set<int>? trialAuthoredColumnStarts;
  final Map<WmlTable, Map<int, double>>? trialTableRowHeights;
  final int? forcedTableBreakRow;
  int? earlierTableBreakRow;
  bool balancedColumns = false;

  /// Resume the first paragraph on the current page if it began earlier.
  _ColumnContinuation? columnContinuation;

  /// The paragraph whose authored break already opened this page.
  WmlParagraph? openingAuthoredBreak;

  /// A paragraph mark moved here by an inline break at the end of its text.
  WmlParagraph? openingParagraphMark;

  /// Resume a continued table on the current page.
  _ColumnTableContinuation? tableContinuation;
  bool trackContinuedTables = false;

  /// current API.
  final List<LaidOutLine> current = <LaidOutLine>[];

  /// currentFrames API.
  final List<LaidOutBox> currentFrames = <LaidOutBox>[];

  /// pageIndex API.
  int pageIndex;

  /// columnIndex API.
  int columnIndex = 0;

  /// y API.
  double y;

  /// Top of every column on the current page (below prior continuous content).
  double columnTop;

  /// originX API.
  double get originX => section.columnOriginX(columnIndex);

  /// colWidth API.
  double get colWidth => section.columnWidthAt(columnIndex);

  /// bottom API.
  double get bottom =>
      columnLimit ??
      (section.pageSize.height -
          section.margins.bodyBottomInset -
          noteReserve(pageIndex));

  /// hasContent API.
  bool get hasContent => current.isNotEmpty || currentFrames.isNotEmpty;

  /// flushPage API.
  void flushPage() {
    if (columnLimit != null) throw const _ColumnTrialOverflow();
    pages.add(_make());
    current.clear();
    currentFrames.clear();
    pageIndex++;
    columnIndex = 0;
    columnContinuation = null;
    openingAuthoredBreak = null;
    openingParagraphMark = null;
    tableContinuation = null;
    y = headerBodyTop(pageIndex, firstInSection: false);
    columnTop = y;
  }

  /// nextColumn API.
  void nextColumn({bool authored = false}) {
    if (columnIndex + 1 < section.resolvedColumnCount) {
      columnIndex++;
      trialColumnStarts?.add(current.length);
      if (authored) trialAuthoredColumnStarts?.add(current.length);
      y = columnTop;
    } else {
      flushPage();
    }
  }

  /// breakPage API.
  void breakPage() {
    if (hasContent || columnIndex > 0) {
      flushPage();
    }
  }

  /// ensure API.
  void ensure(double height) {
    if (y + height > bottom && (hasContent || columnIndex > 0)) {
      nextColumn();
    }
  }

  void _addSeparators({required bool limitToContent}) {
    if (!section.columnSep || section.resolvedColumnCount < 2) return;
    final style =
        section.columnSeparatorStyle ?? WmlSection.defaultColumnSeparator;
    final legacyPageRule =
        section.columnSeparatorStyle == null &&
        !section.columnsFromPageStyle &&
        !limitToContent &&
        section.breakKind != WmlSectionBreakKind.continuous;
    final start = legacyPageRule ? section.margins.bodyTopInset : columnTop;
    final extent =
        limitToContent ||
            section.columnSeparatorStyle != null &&
                !section.columnsFromPageStyle
        ? math.min(
            bottom,
            WordLayoutEngine._occupiedBodyBottom(start, current, currentFrames),
          )
        : legacyPageRule
        ? section.pageSize.height - section.margins.bodyBottomInset
        : bottom;
    final span = extent - start;
    if (span <= 0) return;
    final height = span * style.heightPercent / 100;
    final top =
        start +
        switch (style.alignment) {
          WmlColumnSeparatorAlignment.top => 0,
          WmlColumnSeparatorAlignment.middle => (span - height) / 2,
          WmlColumnSeparatorAlignment.bottom => span - height,
        };
    for (int i = 1; i < section.resolvedColumnCount; i++) {
      final center = section.columnOriginX(i) - section.columnGapBefore(i) / 2;
      currentFrames.add(
        LaidOutBox(
          x: legacyPageRule ? center : center - style.width / 2,
          y: top,
          width: style.width,
          height: height,
          fillColor: style.color,
          strokeColor: legacyPageRule ? style.color : '',
          strokePattern: style.stroke.odfValue,
          kind: LaidOutBoxKind.columnSep,
        ),
      );
    }
  }

  LaidOutPage _make({bool limitSeparatorToContent = false}) {
    _addSeparators(limitToContent: limitSeparatorToContent || balancedColumns);
    final bool first = pages.every(
      (LaidOutPage page) => page.sectionIndex != sectionIndex,
    );
    return makePage(
      section,
      pageIndex,
      current,
      currentFrames,
      sectionIndex: sectionIndex,
      firstInSection: first,
    );
  }

  /// finish API.
  void finish({required bool followedByContinuousSection}) {
    if (hasContent || pages.isEmpty) {
      pages.add(_make(limitSeparatorToContent: followedByContinuousSection));
      current.clear();
      currentFrames.clear();
    }
  }
}

/// Word's default tab-stop interval (0.5 inch).
const double kDefaultTabWidth = 36;

/// Advance width in points of [codePoint] set in [props] at [sizePoints].
///
/// Hosts that paint with their own text stack (for example Flutter's
/// `TextPainter`) can supply scalar fallback metrics. Contextual shaping needs
/// [WordLayoutEngine.measureRun], which measures complete logical runs.
typedef WordGlyphMeasure =
    double Function(int codePoint, double sizePoints, WmlRunProps props);

/// Actual face metrics from a host that owns fonts outside the engine pack.
/// Width shaping and vertical line metrics must use the same resolved face.
typedef WordFontMeasure =
    FontMetrics? Function(int codePoint, double sizePoints, WmlRunProps props);

/// Real progress from a Word layout pass.
class WordLayoutProgress {
  const WordLayoutProgress({
    required this.blocksDone,
    required this.blocksTotal,
    required this.notesDone,
    required this.notesTotal,
    required this.pages,
  });

  final int blocksDone;
  final int blocksTotal;
  final int notesDone;
  final int notesTotal;
  final int pages;

  double get fraction {
    final total = blocksTotal + notesTotal;
    return total <= 0 ? 1 : (blocksDone + notesDone) / total;
  }
}

/// Word-style greedy wrapping with shaped line measurements and pagination.
class WordLayoutEngine {
  /// WordLayoutEngine API.
  WordLayoutEngine({
    required this.font,
    this.fonts,
    this.fallbackWidthFactor = 0.5,
    this.measure,
    this.measureRun,
    this.measureFont,
    this.onProgress,
    this.fitsNarrowPages = false,
  });

  /// Keeps indents, text boxes and pictures inside pages narrower than those
  /// the document was written for (see [WordWindowView]). Off, their authored
  /// sizes and positions are kept, as printed pages need.
  final bool fitsNarrowPages;

  /// Primary face used when [fonts] does not cover a code point.
  final SfntFont? font;

  /// Multi-face pack for mixed-script documents (Latin + Arabic, …).
  final OfficeFontSet? fonts;

  /// Em fraction per character when neither [fonts], [font] nor [measure]
  /// can size a code point. Table cells and frames use at least 0.72 so
  /// their text stays inside the border.
  final double fallbackWidthFactor;

  /// Host measurement used when [fonts] and [font] do not cover a code point.
  final WordGlyphMeasure? measure;

  /// Optional host shaping metrics, applied before wrapping. Valid run metrics
  /// take precedence over scalar/font metrics; null or invalid measurements
  /// retain the pure-Dart fallback. This does not change glyph IDs for PDF.
  final WordRunMeasure? measureRun;

  final WordFontMeasure? measureFont;

  /// Optional real progress callback. It reports completed body blocks and
  /// shaped notes, never a timer-derived percentage.
  final void Function(WordLayoutProgress progress)? onProgress;

  final Map<(SfntFont, double), FontMetrics> _metricsCache = {};

  WmlDocument? _layoutDoc;
  WordNoteNumbering? _noteNumbering;
  // Tall-row layout shares its owner's body sequence, not a temporary subset.
  WordNoteNumbering? _inheritedNoteNumbering;
  // Temporary tall-row shaping records absolute frame anchors without moving
  // their page coordinates into the row's local coordinate system.
  Map<WmlFrame, ({double y, int paragraphIndex})>? _deferredContainedFrames;
  int _containedMeasureDepth = 0;
  Map<WmlVisual, double>? _deferredContainedVisuals;
  ({
    WmlTable table,
    List<_TallCellContent> cells,
    _TableSpacing spacing,
    WmlTableCellInsets rowInsets,
    WordTableBorderCascade borderCascade,
    int sourceRow,
    Set<int> hiddenCells,
  })?
  _captureTallCells;
  final _emptyContinuation = WmlParagraph(
    properties: WmlParagraphProps(spacingBefore: 0, spacingAfter: 0),
  );
  WmlSection? _containedPhysicalSection;
  int _containedTableDepth = 0;
  // Sum of one-sided margins of all enclosing table cells. Nested tables may
  // have different margins; depth alone cannot describe their usable height.
  double _containedVerticalInsets = 0;
  final _footnotesById = <int, WmlNote>{};
  final Map<WmlNote, _NoteStory> _noteStories = <WmlNote, _NoteStory>{};
  final _notePages = <int, _NotePageReservation>{};
  int _lastReservedNotePage = -1;
  final Set<int> _placedNotes = <int>{};

  /// [_placedNotes] in placement order (incremental layout restores
  /// prefixes of it).
  final List<int> _placedOrder = <int>[];

  int _progressBlocksDone = 0;
  int _progressBlocksTotal = 0;
  int _progressNotesDone = 0;
  int _progressNotesTotal = 0;
  final Stopwatch _progressClock = Stopwatch();
  int _lastProgressEmit = -1000;

  void _resetLayoutProgress(WmlDocument document) {
    _progressBlocksDone = 0;
    _progressNotesDone = 0;
    _progressBlocksTotal = 0;
    for (final section in document.sections) {
      _progressBlocksTotal += WordTree.visibleBlocks(section.blocks).length;
    }
    _progressNotesTotal = document.footnotes.length + document.endnotes.length;
    _progressClock
      ..reset()
      ..start();
    _lastProgressEmit = -1000;
    _emitLayoutProgress(0);
  }

  void _noteLaidOut() {
    _progressNotesDone++;
    _emitLayoutProgress(0);
  }

  void _emitLayoutProgress(int pages) {
    final callback = onProgress;
    if (callback == null) return;
    final elapsed = _progressClock.elapsedMilliseconds;
    final done = _progressBlocksDone + _progressNotesDone;
    final total = _progressBlocksTotal + _progressNotesTotal;
    if (done < total && elapsed - _lastProgressEmit < 80) return;
    _lastProgressEmit = elapsed;
    callback(
      WordLayoutProgress(
        blocksDone: _progressBlocksDone,
        blocksTotal: _progressBlocksTotal,
        notesDone: _progressNotesDone,
        notesTotal: _progressNotesTotal,
        pages: pages,
      ),
    );
  }

  void _blockLaidOut(int pages) {
    _progressBlocksDone++;
    _emitLayoutProgress(pages);
  }

  /// Note slices reserved on pages from [fromPage] on, copied; null if none.
  Map<int, List<_NoteSlice>>? _pendingNotes(int fromPage) {
    Map<int, List<_NoteSlice>>? result;
    // Earlier pages are sealed. A checkpoint only needs the reservations on
    // its current page and in any footnote continuation pages ahead.
    for (var page = fromPage; page <= _lastReservedNotePage; page++) {
      final slices = _notePages[page]?.slices;
      if (slices != null && slices.isNotEmpty) {
        (result ??= <int, List<_NoteSlice>>{})[page] = List<_NoteSlice>.of(
          slices,
        );
      }
    }
    return result;
  }

  /// The note state of the flow equals the one recorded in [cp] (whose
  /// layout placed notes in [oldOrder]).
  bool _notesMatch(_Checkpoint cp, List<int> oldOrder) {
    if (_placedOrder.length != cp.placedNotes ||
        oldOrder.length < cp.placedNotes) {
      return false;
    }
    for (int i = 0; i < cp.placedNotes; i++) {
      if (!_placedNotes.contains(oldOrder[i])) return false;
    }
    final Map<int, List<_NoteSlice>>? pending = cp.pendingNotes;
    for (final entry in _notePages.entries) {
      if (entry.key >= cp.pagesLength &&
          !_sameSlices(entry.value.slices, pending?[entry.key])) {
        return false;
      }
    }
    if (pending != null) {
      for (final MapEntry<int, List<_NoteSlice>> entry in pending.entries) {
        if (!_sameSlices(entry.value, _notePages[entry.key]?.slices)) {
          return false;
        }
      }
    }
    return true;
  }

  /// Note order, labels and the section of each reference: shaped note
  /// stories (sized for the section that first places them) and reference
  /// labels in the body are valid while this is unchanged.
  List<Object> _noteNumberingSignature(WmlDocument document) {
    final WordNoteNumbering numbering = _noteNumbering!;
    final List<Object> result = <Object>[];
    for (final WmlNote note in numbering.notes) {
      result
        ..add(note)
        ..add(numbering.labelFor(note));
    }
    for (int s = 0; s < document.sections.length; s++) {
      for (final WmlParagraph p in WordTree.paragraphs(
        document.sections[s].blocks,
      )) {
        for (final WmlInline inline in p.inlines) {
          if (inline is WmlRun && inline.noteRefId != null) {
            result.add(
              '$s:${inline.noteRefEndnote ? 'e' : 'f'}${inline.noteRefId}',
            );
          }
        }
      }
    }
    return result;
  }

  /// Note definitions, their paragraphs and text.
  static List<Object> _noteContentSignature(WmlDocument document) => <Object>[
    // Separator geometry affects every page's body reservation and must not be
    // reused after a document preference change, even when no note text changed.
    document.footnoteSeparator ??
        'legacy-footnote-separator:${document.sourceFootnoteSeparatorsPresent}',
    if (document.sourceBlankFootnoteSeparators) 'blank-footnote-separators',
    for (final WmlNote note in <WmlNote>[
      ...document.footnotes,
      ...document.endnotes,
    ]) ...<Object>[
      note,
      '${note.blocks.length}',
      for (final WmlParagraph p in WordTree.paragraphs(note.blocks)) ...[
        p,
        p.text,
      ],
    ],
  ];

  double get _footnoteSeparatorHeight {
    final separator = _layoutDoc?.footnoteSeparator;
    separator?.validate();
    return separator?.reservedHeight ?? 8;
  }

  double _noteReserve(int page) {
    final reservation = _notePages[page];
    return reservation == null
        ? 0
        : _footnoteSeparatorHeight + reservation.height;
  }

  double _bodyBottom(WmlSection section, int page) =>
      section.pageSize.height -
      section.margins.bodyBottomInset -
      _noteReserve(page);

  static double _occupiedBodyBottom(
    double bottom,
    Iterable<LaidOutLine> lines,
    Iterable<LaidOutBox> frames,
  ) {
    for (final line in lines) {
      bottom = math.max(bottom, line.y + line.height);
    }
    for (final frame in frames) {
      // Explicitly positioned pictures do not extend the body flow.
      if (!frame.isNoteContent &&
          frame.kind != LaidOutBoxKind.columnSep &&
          frame.visual?.picture.verticalReference == null &&
          frame.visual?.picture.followsAnchorLine != true) {
        bottom = math.max(bottom, frame.y + frame.height);
      }
    }
    return bottom;
  }

  _NoteStory _story(WmlNote note, WmlSection section) => _noteStories
      .putIfAbsent(note, () => _NoteStory.shape(note, section, this));

  List<WmlNote> _newNotes(Iterable<int> ids) => <WmlNote>[
    for (final int id in ids.toSet())
      if (!_placedNotes.contains(id))
        if (_footnotesById[id] case final WmlNote note) note,
  ];

  double _minimumNotes(Iterable<int> ids, WmlSection section, int page) {
    if (ids.isEmpty) return 0;
    final List<WmlNote> notes = _newNotes(ids);
    if (notes.isEmpty) return 0;
    return (_noteReserve(page) == 0 ? _footnoteSeparatorHeight : 0) +
        notes.fold<double>(
          0,
          (double h, WmlNote note) => h + _story(note, section).firstHeight,
        );
  }

  void _reserveNotes(
    Iterable<int> ids,
    WmlSection section,
    int page,
    double bodyBottom,
  ) {
    final List<WmlNote> notes = _newNotes(ids);
    for (var ni = 0; ni < notes.length; ni++) {
      final WmlNote note = notes[ni];
      _placedNotes.add(note.id);
      _placedOrder.add(note.id);
      final _NoteStory story = _story(note, section);
      var start = 0.0;
      var target = page;
      while (start < story.height - 0.01) {
        final double minimumRemaining = target == page
            ? notes
                  .skip(ni + 1)
                  .fold<double>(
                    0,
                    (double h, WmlNote n) => h + _story(n, section).firstHeight,
                  )
            : 0;
        final double top = target == page
            ? bodyBottom
            : section.margins.bodyTopInset;
        final reserved = _noteReserve(target);
        final double available =
            section.pageSize.height -
            section.margins.bodyBottomInset -
            top -
            reserved -
            (reserved == 0 ? _footnoteSeparatorHeight : 0) -
            minimumRemaining;
        final double end = story.cut(start, available);
        if (end <= start + 0.01) {
          if (target > page && _noteReserve(target) == 0) {
            throw StateError(
              'Note ${note.id} contains content taller than a page',
            );
          }
          target++;
          continue;
        }
        _notePages
            .putIfAbsent(target, _NotePageReservation.new)
            .add(
              _NoteSlice(
                story,
                start,
                end,
                section,
                _layoutDoc!.sections.indexOf(section),
              ),
            );
        _lastReservedNotePage = math.max(_lastReservedNotePage, target);
        start = end;
        target++;
      }
    }
  }

  SfntFont? _faceFor(int cp, WmlRunProps props) =>
      fonts?.faceFor(
        cp,
        family: OfficeTypeface.familyForRun(props, cp),
        weight: props.bold ? 700 : 400,
        italic: props.italic,
      ) ??
      (font != null && font!.glyphIdFor(cp) != 0 ? font : null);

  double get _defaultTabWidth => _layoutDoc?.defaultTabStop ?? kDefaultTabWidth;

  double _advanceOf(
    int cp,
    double sizePoints,
    double emFallback,
    WmlRunProps props,
  ) {
    if (cp == 0x09) {
      return _defaultTabWidth;
    }
    final SfntFont? face = _faceFor(cp, props);
    if (face == null) {
      final WordGlyphMeasure? hostMeasure = measure;
      return hostMeasure != null
          ? hostMeasure(cp, sizePoints, props)
          : sizePoints * emFallback;
    }
    final FontMetrics metrics = _metricsCache.putIfAbsent((
      face,
      sizePoints,
    ), () => FontMetrics(font: face, fontSizePoints: sizePoints));
    return metrics.characterWidth(cp);
  }

  /// Tallest header logo height for [section] (0 if none).
  static double _headerLogoHeight(WmlSection section) {
    var maxH = 0.0;
    void consider(Iterable<WmlVisual> visuals) {
      for (final WmlVisual item in visuals) {
        maxH = math.max(maxH, item.visual.height);
      }
    }

    consider(section.headerVisuals);
    consider(section.firstHeaderVisuals);
    consider(section.evenHeaderVisuals);
    for (final story in [
      section.header,
      section.firstHeader,
      section.evenHeader,
    ]) {
      consider([
        for (final paragraph in story)
          for (final run in paragraph.inlines.whereType<WmlRun>())
            if (run.inlineVisual != null) run.inlineVisual!,
      ]);
    }
    return maxH;
  }

  /// Body Y that clears a header logo when content would sit underneath it.
  static double _bodyTopClearingLogo(WmlSection section) {
    if (section.margins.top < 0) return section.margins.bodyTopInset;
    final double logoH = _headerLogoHeight(section);
    if (logoH <= 0) {
      return section.margins.bodyTopInset;
    }
    return math.max(
      section.margins.bodyTopInset,
      section.margins.header + logoH + 2,
    );
  }

  /// Keep continued table rows below the running header and its artwork.
  double _tablePageTop(WmlSection section, int pageIndex) => math.max(
    _bodyTopClearingLogo(section),
    _headerBodyTop(section, pageIndex, firstInSection: false),
  );

  double _headerBodyTop(
    WmlSection section,
    int pageIndex, {
    required bool firstInSection,
  }) {
    if (section.margins.top < 0) return section.margins.bodyTopInset;
    final preserved = section.preservedStories;
    final (story, key) =
        section.differentFirstPage &&
            firstInSection &&
            (section.firstHeader.isNotEmpty ||
                preserved.containsKey('firstHeader'))
        ? (section.firstHeader, 'firstHeader')
        : section.differentOddEven &&
              (pageIndex + 1).isEven &&
              (section.evenHeader.isNotEmpty ||
                  preserved.containsKey('evenHeader'))
        ? (section.evenHeader, 'evenHeader')
        : (section.header, 'header');
    final anchor = preserved[key]?.headerAnchor;
    final paragraphs = story.isEmpty && anchor != null ? [anchor] : story;
    if (paragraphs.isEmpty) return section.margins.bodyTopInset;

    var bottom = section.margins.header;
    _AdjacentWordParagraph? previous;
    for (final paragraph in paragraphs) {
      final props = paragraph.properties;
      final source = props.sourcePropertiesXml;
      if (props.dropCapLines == 0 &&
          source != null &&
          source.contains('framePr') &&
          XmlDocument.parse(
                source,
              ).root?.firstChild('framePr', namespaceUri: OfficeNamespaces.w) !=
              null) {
        continue;
      }
      final text = paragraph.text;
      final point = text.runes.firstOrNull ?? 0x20;
      final run = text.isEmpty
          ? props.importedParagraphMark ?? WmlRunEdit.propsAt(paragraph, 0)
          : WmlRunEdit.propsAt(paragraph, 0);
      final size = run.fontSizePoints;
      final face = _faceFor(point, run);
      final metrics =
          measureFont?.call(point, size, run) ??
          (face == null ? null : FontMetrics(font: face, fontSizePoints: size));
      var height = _lineHeight(props, metrics, size);
      for (final inline in paragraph.inlines.whereType<WmlRun>()) {
        final picture = inline.inlineVisual?.visual;
        if (picture != null && picture.picture.wrap == PictureWrap.inline) {
          height = math.max(height, picture.height.clamp(12.0, 120.0));
        }
      }
      bottom += props.spacingBefore + height + props.spacingAfter;
      if (previous != null) bottom -= _paragraphGapOverlap(previous, props);
      previous = _afterParagraph(props);
    }
    return math.max(section.margins.bodyTopInset, bottom);
  }

  /// Global switch for paragraph-level incremental relayout of local edits.
  /// When false, [layout] ignores `dirtyParagraphs` and uses the
  /// section-level path (lay out from `fromSectionIndex`). Build with
  /// `--dart-define=QUDS_FULL_RELAYOUT=true` to start with it off.
  static bool incrementalLayout = !const bool.fromEnvironment(
    'QUDS_FULL_RELAYOUT',
  );

  /// Debug aid: after every incremental layout, also run a full layout and
  /// throw a [StateError] when the two differ ([wordLayoutFingerprint]).
  /// `--dart-define=QUDS_VERIFY_INCREMENTAL_LAYOUT=true` turns it on.
  static bool verifyIncrementalLayout = const bool.fromEnvironment(
    'QUDS_VERIFY_INCREMENTAL_LAYOUT',
  );

  _Recorder? _recorder;
  final Object _incrementalOwner = Object();

  /// Incremental layout places an unchanged paragraph that only moved
  /// vertically on the same page by copying its previous lines at the new
  /// height (`_translateParagraph`) instead of laying it out again. Build
  /// with `--dart-define=QUDS_TRANSLATE_PARAGRAPHS=false` to turn it off.
  static bool translateParagraphs = const bool.fromEnvironment(
    'QUDS_TRANSLATE_PARAGRAPHS',
    defaultValue: true,
  );

  /// [lines] (the previous layout of unchanged [paragraph], all on the page
  /// the flow is filling) moved to the flow's current height, with the
  /// arithmetic of [_layoutParagraph]; null when that layout could differ
  /// (a line would cross the page bottom, notes, no recorded baseline). The
  /// line objects move from the previous layout, which this one replaces.
  ({double y, int pageIndex})? _translateParagraph(
    WmlParagraph paragraph,
    WmlSection section,
    _Flow flow,
    List<LaidOutLine> lines,
    int paragraphIndex,
  ) {
    if (lines.isEmpty) return null;
    for (final WmlInline inline in paragraph.inlines) {
      if (inline is WmlRun &&
          (inline.noteRefId != null ||
              inline.paragraphAnchoredPicture != null)) {
        return null;
      }
    }
    final int idx = flow.pageIndex;
    final double bottom = _bodyBottom(section, idx);
    final double top = flow.y + paragraph.properties.spacingBefore;
    var cursorY = top;
    for (final LaidOutLine line in lines) {
      if (line._baseline == null || cursorY + line.height > bottom) {
        return null;
      }
      cursorY += line.height;
    }
    // The previous layout is replaced by this one: its lines move.
    cursorY = top;
    for (final LaidOutLine line in lines) {
      final ({double leading, double ascent}) baseline = line._baseline!;
      final double lineTop = cursorY;
      if (line._y != lineTop) {
        line._y = lineTop;
        for (final LaidOutGlyph g in line.glyphs) {
          g._y =
              lineTop +
              baseline.leading +
              baseline.ascent +
              g._baselineShift -
              g.glyph.paintDy;
        }
      }
      line.paragraphIndex = paragraphIndex;
      flow.current.add(line);
      cursorY += line.height;
    }
    WordIncrementalLayoutStats.blocksTranslated++;
    return (y: cursorY + paragraph.properties.spacingAfter, pageIndex: idx);
  }

  /// Last line breaks per paragraph (see [_BreakCache]).
  final Expando<_BreakCache> _breakCache = Expando<_BreakCache>();

  final _contentFitGrids = <WmlTable, (double, List<double>)>{};
  var _contentWidths =
      Expando<
        ({String text, double limit, double page, double tab, double width})
      >();

  /// True while laying out a block an incremental layout proved unchanged.
  bool _breakCacheReadable = false;

  /// layout API.
  ///
  /// With [reuse] and [dirtyParagraphs] (and no field update), lays out only
  /// what a local edit can have changed: the result equals a full layout of
  /// [document] provided that, since [reuse] was laid out from it, the model
  /// changed only inside [dirtyParagraphs], by inserting or removing
  /// top-level blocks, or in paragraph text. Falls back to the section-level
  /// path from [fromSectionIndex] otherwise.
  LaidOutDocument layout(
    WmlDocument document, {
    bool updateFields = true,
    int fromSectionIndex = 0,
    LaidOutDocument? reuse,
    Set<WmlParagraph>? dirtyParagraphs,
  }) {
    if (reuse != null &&
        dirtyParagraphs != null &&
        !updateFields &&
        incrementalLayout) {
      final LaidOutDocument? incremental = _layoutIncremental(
        document,
        reuse,
        dirtyParagraphs,
      );
      if (incremental != null) {
        WordIncrementalLayoutStats.incremental++;
        if (verifyIncrementalLayout) {
          _verifyIncremental(document, incremental);
        }
        return incremental;
      }
      WordIncrementalLayoutStats.fallbacks++;
    }
    _prepareLayout(document, updateFields: updateFields);
    _resetLayoutProgress(document);
    final _IncrementalState? previousState = reuse?._incremental;
    if (previousState != null &&
        (!identical(previousState.owner, _incrementalOwner) ||
            !identical(previousState.document, document) ||
            previousState.noSpaceRaiseLower !=
                document.sourceNoSpaceRaiseLower ||
            previousState.splitPageBreakAndParagraphMark !=
                document.sourceSplitPageBreakAndParagraphMark)) {
      // Pages of another engine or another document cannot be reused.
      // A rejected incremental attempt must not keep earlier sections from a
      // different engine's font or measurement environment in its fallback.
      reuse = null;
      fromSectionIndex = 0;
    }
    if (document.footnotes.isNotEmpty || document.endnotes.isNotEmpty) {
      fromSectionIndex = 0;
    }
    final _Recorder recorder = _recorder = _Recorder(document.sections.length);
    try {
      final result = _layoutFrom(
        document,
        updateFields: updateFields,
        fromSectionIndex: fromSectionIndex,
        reuse: reuse,
        recorder: recorder,
      );
      _progressBlocksDone = _progressBlocksTotal;
      _progressNotesDone = _progressNotesTotal;
      _lastProgressEmit = -1000;
      _emitLayoutProgress(result.pages.length);
      return result;
    } finally {
      _recorder = null;
    }
  }

  // A nested note or temporary table row transfers its geometry to the
  // enclosing layout. It never receives an incremental edit of its own.
  LaidOutDocument _layoutTransient(WmlDocument document) {
    _prepareLayout(document, updateFields: false);
    return _layoutFrom(
      document,
      updateFields: false,
      fromSectionIndex: 0,
      reuse: null,
      recorder: null,
    );
  }

  /// Paginates with the same flow as [layout], giving the host a chance to
  /// paint between blocks. A following continuous section may reopen the last
  /// page, so publish only an earlier, finalized prefix.
  Future<LaidOutDocument> layoutProgressively(
    WmlDocument document, {
    required void Function(LaidOutDocument) onFirstPage,
    required bool Function() isCurrent,
    void Function(int pages)? onPageProgress,
  }) async {
    _prepareLayout(document, updateFields: true);
    _resetLayoutProgress(document);
    final recorder = _recorder = _Recorder(document.sections.length);
    final pages = <LaidOutPage>[];
    final slice = Stopwatch()..start();
    var paragraphIndex = 0;
    var published = false;
    try {
      for (var i = 0; i < document.sections.length; i++) {
        final steps = _layoutSectionSteps(
          document.sections[i],
          pages,
          sectionIndex: i,
          paragraphIndex: paragraphIndex,
        );
        for (final step in steps) {
          if (step.paragraphIndex case final nextIndex?) {
            paragraphIndex = nextIndex;
          }
          if (!published && step.firstPageSealed) {
            published = true;
            onFirstPage(
              LaidOutDocument(
                pages: [pages.first],
                pageSize: document.sections.first.pageSize,
                isPreview: true,
              ),
            );
            // Give the host a full frame for the first page.
            await Future<void>.delayed(const Duration(milliseconds: 17));
          } else if (slice.elapsedMicroseconds >= 6000) {
            onPageProgress?.call(pages.length);
            await Future<void>.delayed(Duration.zero);
          } else {
            continue;
          }
          if (!isCurrent()) throw StateError('The Word open was superseded.');
          slice.reset();
        }
      }
      return _finishLayout(
        document,
        pages,
        updateFields: true,
        state: _IncrementalState(
          _incrementalOwner,
          document,
          recorder.sections,
        ),
      );
    } finally {
      _recorder = null;
    }
  }

  void _prepareLayout(
    WmlDocument document, {
    required bool updateFields,
    bool retainContentMetrics = false,
  }) {
    if (!retainContentMetrics || !identical(_layoutDoc, document)) {
      _contentWidths = Expando();
    }
    _contentFitGrids.clear();
    _layoutDoc = document;
    _footnotesById.clear();
    for (final note in document.footnotes) {
      _footnotesById.putIfAbsent(note.id, () => note);
    }
    _noteNumbering = _inheritedNoteNumbering ?? WordNoteNumbering(document);
    _noteStories.clear();
    _notePages.clear();
    _lastReservedNotePage = -1;
    _placedNotes.clear();
    _placedOrder.clear();
    // Materialize every nested TOC before paragraph indices are counted. A
    // normal engine layout also binds imported cached entries to live headings;
    // temporary row shaping keeps their original document-wide targets.
    for (final toc in WordToc.tocs(document)) {
      WordToc.ensureBody(toc);
    }
    if (updateFields) {
      WordToc.rebindHeadings(document);
      WordFields.update(document);
    }
  }

  LaidOutDocument _layoutFrom(
    WmlDocument document, {
    required bool updateFields,
    required int fromSectionIndex,
    required LaidOutDocument? reuse,
    required _Recorder? recorder,
  }) {
    final List<LaidOutPage> pages = <LaidOutPage>[];
    var paragraphIndex = 0;
    var recorded = recorder != null;
    var start = fromSectionIndex.clamp(0, document.sections.length);
    if (start > 0 && reuse != null && start < document.sections.length) {
      while (start > 0 &&
          document.sections[start].breakKind ==
              WmlSectionBreakKind.continuous) {
        start--;
      }
      for (final LaidOutPage page in reuse.pages) {
        if (page.sectionIndex >= start) {
          break;
        }
        pages.add(page);
      }
      if (start > 0 && pages.isEmpty) {
        start = 0;
      } else {
        for (int i = 0; i < start; i++) {
          paragraphIndex += _layoutParagraphCount(document.sections[i]);
        }
        // Reused sections keep their checkpoints when the old layout has
        // them for the same sections; otherwise this result cannot seed an
        // incremental layout.
        final _IncrementalState? old = reuse._incremental;
        for (int i = 0; i < start; i++) {
          final _SectionRecord? record =
              old != null &&
                  identical(old.document, document) &&
                  i < old.sections.length
              ? old.sections[i]
              : null;
          if (record == null ||
              !identical(record.section, document.sections[i])) {
            recorded = false;
            break;
          }
          recorder?.sections[i] = record;
        }
      }
    } else {
      start = 0;
    }
    for (int i = start; i < document.sections.length; i++) {
      paragraphIndex = _layoutSection(
        document.sections[i],
        pages,
        sectionIndex: i,
        paragraphIndex: paragraphIndex,
      );
    }
    return _finishLayout(
      document,
      pages,
      updateFields: updateFields,
      state: recorded
          ? _IncrementalState(_incrementalOwner, document, recorder!.sections)
          : null,
    );
  }

  LaidOutDocument _finishLayout(
    WmlDocument document,
    List<LaidOutPage> pages, {
    required bool updateFields,
    required _IncrementalState? state,
  }) {
    if (pages.isEmpty) {
      pages.add(
        _makePage(
          document.sections.first,
          0,
          <LaidOutLine>[],
          <LaidOutBox>[],
          sectionIndex: 0,
          firstInSection: true,
        ),
      );
    }
    final int flowPages = pages.length;
    while (pages.length <= _lastReservedNotePage) {
      final slice = _notePages[pages.length]?.slices.firstOrNull;
      final WmlSection section = slice?.section ?? document.sections.last;
      pages.add(
        _makePage(
          section,
          pages.length,
          <LaidOutLine>[],
          <LaidOutBox>[],
          sectionIndex: slice?.sectionIndex ?? document.sections.length - 1,
          firstInSection: false,
        ),
      );
    }
    final bool hasNotes =
        document.footnotes.isNotEmpty || document.endnotes.isNotEmpty;
    final int endnotePage = document.endnotes.isNotEmpty
        ? pages.length - 1
        : -1;
    final int endnoteLines = endnotePage < 0 ? 0 : pages.last.notes.length;
    final int endnoteFrames = endnotePage < 0 ? 0 : pages.last.frames.length;
    _appendEndnotes(document, pages);
    if (updateFields) {
      WordFields.update(document, pageCount: pages.length);
    }
    if (state != null) {
      state.flowPages = flowPages;
      if (hasNotes) {
        state.notes = _NoteState(
          slices: <int, List<_NoteSlice>>{
            for (final entry in _notePages.entries)
              entry.key: List<_NoteSlice>.of(entry.value.slices),
          },
          placedOrder: List<int>.of(_placedOrder),
          stories: Map<WmlNote, _NoteStory>.of(_noteStories),
          numbering: _noteNumberingSignature(document),
          content: _noteContentSignature(document),
          endnotePage: endnotePage,
          endnoteLines: endnoteLines,
          endnoteFrames: endnoteFrames,
        );
      }
    }
    return LaidOutDocument(
      pages: pages,
      pageSize: document.sections.first.pageSize,
      contentFitGrids: _contentFitGrids.isEmpty
          ? const {}
          : Map.unmodifiable(
              _contentFitGrids.map((table, fit) => MapEntry(table, fit.$2)),
            ),
    ).._incremental = state;
  }

  /// Incremental layout after a local edit, or null when it cannot be proven
  /// equal to a full layout (see word_incremental_layout.dart).
  LaidOutDocument? _layoutIncremental(
    WmlDocument document,
    LaidOutDocument reuse,
    Set<WmlParagraph> dirtyParagraphs,
  ) {
    final _IncrementalState? old = reuse._incremental;
    if (old == null ||
        !identical(old.owner, _incrementalOwner) ||
        !identical(old.document, document) ||
        old.noSpaceRaiseLower != document.sourceNoSpaceRaiseLower ||
        old.splitPageBreakAndParagraphMark !=
            document.sourceSplitPageBreakAndParagraphMark ||
        old.sections.length != document.sections.length ||
        (document.footnotes.isNotEmpty || document.endnotes.isNotEmpty) !=
            (old.notes != null)) {
      return null;
    }
    final int sectionCount = document.sections.length;
    final visibleBlocksBySection = <List<WmlBlock>>[];
    var firstSection = -1;
    var firstBlock = 0;
    var lastSection = -1;
    var lastCandidate = 0;
    var lastOffset = 0;
    final Set<WmlBlock> dirtyBlocks = Set<WmlBlock>.identity();
    for (int s = 0; s < sectionCount; s++) {
      final WmlSection section = document.sections[s];
      final _SectionRecord? record = old.sections[s];
      if (record == null || !identical(record.section, section)) return null;
      // The recorded order already is the visible order when it matches the
      // live top-level blocks. Keep that snapshot for text-only edits.
      final List<WmlBlock> now = _sameObjects(section.blocks, record.blocks)
          ? record.blocks
          : WordTree.visibleBlocks(section.blocks).toList();
      visibleBlocksBySection.add(now);
      final int n = now.length;
      final int m = record.blocks.length;
      // Only a block whose layout may be reused needs a text comparison.
      // Blocks in the reflowed range get a fresh snapshot from the recorder.
      bool clean(int i, int j) {
        final block = now[i];
        if (!identical(block, record.blocks[j])) return false;
        final text = record.texts[j];
        return block is WmlParagraph
            ? !dirtyParagraphs.contains(block) && block.text == text
            : _matchesContainerText(block, text, dirtyParagraphs);
      }

      var p = 0;
      while (p < n && p < m && clean(p, p)) {
        p++;
      }
      if (p == n && p == m) continue;
      var q = 0;
      while (q < n - p && q < m - p && clean(n - 1 - q, m - 1 - q)) {
        q++;
      }
      // One block of margin on each side: an edit can adjust a neighbour
      // (split/join, list or direction sync) without changing its text.
      var start = p > 0 ? p - 1 : 0;
      // Reflow the beginning of any keep-with-next chain the edit touches.
      while (start > 0) {
        final prior = now[start - 1];
        if (prior is! WmlParagraph || !prior.properties.keepWithNext) break;
        start--;
      }
      final int suffix = q > 0 ? q - 1 : 0;
      dirtyBlocks.addAll(now.sublist(start, n - suffix));
      if (firstSection < 0) {
        if (m == 0 || start >= m) return null;
        firstSection = s;
        firstBlock = start;
      }
      lastSection = s;
      lastCandidate = n - suffix;
      lastOffset = n - m;
    }
    // Edits at or before a balanced section can change its earlier line
    // positions. Checkpoints after the last such section remain reusable.
    if (firstSection >= 0 &&
        firstSection <= document.sections.lastIndexWhere(_hasColumnBalancing)) {
      return null;
    }
    _prepareLayout(document, updateFields: false, retainContentMetrics: true);
    for (final paragraph in dirtyParagraphs) {
      _contentWidths[paragraph] = null;
    }
    final _NoteState? oldNotes = old.notes;
    if (oldNotes != null) {
      // Labels in the body, note stories and their placement are valid only
      // while note order, labels, reference sections and content are equal.
      // Declared dirty note paragraphs may have changed mutable formatting
      // without changing text or identity, including inside nested tables.
      if (<WmlNote>[...document.footnotes, ...document.endnotes].any(
            (note) => note.blocks.any(
              (block) => _blockContainsAny(block, dirtyParagraphs),
            ),
          ) ||
          !_sameObjects(
            oldNotes.numbering,
            _noteNumberingSignature(document),
          ) ||
          !_sameObjects(oldNotes.content, _noteContentSignature(document))) {
        return null;
      }
      _noteStories.addAll(oldNotes.stories);
    }
    final _Recorder recorder = _recorder = _Recorder(sectionCount)
      ..dirtyBlocks = dirtyBlocks;
    try {
      if (firstSection < 0) {
        // Nothing changed in the body (for example a comment edit).
        for (int s = 0; s < sectionCount; s++) {
          recorder.sections[s] = old.sections[s];
        }
        return LaidOutDocument(
            pages: List<LaidOutPage>.of(reuse.pages),
            pageSize: document.sections.first.pageSize,
          )
          .._incremental =
              (_IncrementalState(_incrementalOwner, document, recorder.sections)
                ..flowPages = old.flowPages
                ..notes = oldNotes);
      }
      final _SectionRecord resumeRecord = old.sections[firstSection]!;
      final _Checkpoint cp = resumeRecord.checkpoints[firstBlock];
      // Note-overflow and endnote pages are made again after the flow.
      if (old.flowPages > reuse.pages.length) return null;
      final List<LaidOutPage> oldPages = reuse.pages.sublist(0, old.flowPages);
      if (cp.pagesLength > oldPages.length) return null;
      final List<LaidOutLine> lines = <LaidOutLine>[];
      final List<LaidOutBox> frames = <LaidOutBox>[];
      if (cp.hasContent) {
        if (cp.pagesLength >= oldPages.length) return null;
        final LaidOutPage partial = oldPages[cp.pagesLength];
        final _PageOrigin? origin = partial._origin;
        if (origin == null ||
            partial.lines.length < cp.lines ||
            origin.bodyFrames < cp.frames) {
          return null;
        }
        lines.addAll(partial.lines.take(cp.lines));
        frames.addAll(partial.frames.take(cp.frames));
      }
      for (int s = 0; s < firstSection; s++) {
        recorder.sections[s] = old.sections[s];
      }
      if (oldNotes != null) {
        // Finished pages keep their final slices; unfinished pages get the
        // slices reserved before the resume block.
        oldNotes.slices.forEach((int page, List<_NoteSlice> slices) {
          if (page < cp.pagesLength) {
            _notePages[page] = _NotePageReservation.fromSlices(slices);
          }
        });
        cp.pendingNotes?.forEach((int page, List<_NoteSlice> slices) {
          _notePages[page] = _NotePageReservation.fromSlices(slices);
        });
        _lastReservedNotePage = _notePages.keys.fold(-1, math.max);
        for (final int id in oldNotes.placedOrder.take(cp.placedNotes)) {
          _placedNotes.add(id);
          _placedOrder.add(id);
        }
      } else if (cp.placedNotes != 0 || cp.pendingNotes != null) {
        return null;
      }
      final _SectionRecord prefix = _SectionRecord(resumeRecord.section)
        ..blocks.addAll(resumeRecord.blocks.take(firstBlock))
        ..texts.addAll(resumeRecord.texts.take(firstBlock))
        ..checkpoints.addAll(resumeRecord.checkpoints.take(firstBlock));
      recorder.convergence = _Convergence(
        old: old,
        oldPages: oldPages,
        lastDirtySection: lastSection,
        firstCandidateBlock: lastCandidate,
        blockOffset: lastOffset,
      );
      final List<LaidOutPage> pages = oldPages.sublist(0, cp.pagesLength);
      // Incremental flow may move or renumber lines taken from the old pages.
      reuse._bodyLineIndex = null;
      var paragraphIndex = _layoutSection(
        document.sections[firstSection],
        pages,
        sectionIndex: firstSection,
        paragraphIndex: cp.paragraphIndex,
        visibleBlocks: visibleBlocksBySection[firstSection],
        resume: (
          block: firstBlock,
          checkpoint: cp,
          lines: lines,
          frames: frames,
          prefix: prefix,
        ),
      );
      for (
        int s = firstSection + 1;
        s < sectionCount && recorder.splice == null;
        s++
      ) {
        paragraphIndex = _layoutSection(
          document.sections[s],
          pages,
          sectionIndex: s,
          paragraphIndex: paragraphIndex,
          visibleBlocks: visibleBlocksBySection[s],
        );
      }
      final _Splice? splice = recorder.splice;
      if (splice != null) {
        WordIncrementalLayoutStats.converged++;
        _applySplice(splice, pages, oldPages, old, recorder);
      }
      return _finishLayout(
        document,
        pages,
        updateFields: false,
        state: _IncrementalState(
          _incrementalOwner,
          document,
          recorder.sections,
        ),
      );
    } finally {
      _recorder = null;
      _breakCacheReadable = false;
    }
  }

  void _applySplice(
    _Splice splice,
    List<LaidOutPage> pages,
    List<LaidOutPage> oldPages,
    _IncrementalState old,
    _Recorder recorder,
  ) {
    final _Checkpoint cp = splice.checkpoint;
    final int at = cp.pagesLength;
    final int delta = splice.delta;
    final _NoteState? oldNotes = old.notes;
    if (oldNotes != null) {
      // From here on the old flow repeats: its reserved slices for the
      // remaining pages and its later placements are the full layout's.
      _notePages.removeWhere((int page, _) => page >= at);
      oldNotes.slices.forEach((int page, List<_NoteSlice> slices) {
        if (page >= at) {
          _notePages[page] = _NotePageReservation.fromSlices(slices);
        }
      });
      _lastReservedNotePage = _notePages.keys.fold(-1, math.max);
      for (final int id in oldNotes.placedOrder.skip(cp.placedNotes)) {
        if (_placedNotes.add(id)) _placedOrder.add(id);
      }
    }
    if (at < oldPages.length) {
      final LaidOutPage partial = oldPages[at];
      final _PageOrigin origin = partial._origin!;
      final List<LaidOutLine> tailLines = partial.lines.sublist(cp.lines);
      final List<LaidOutBox> tailFrames = partial.frames.sublist(
        cp.frames,
        origin.bodyFrames,
      );
      _shiftParagraphIndices(tailLines, tailFrames, delta);
      pages.add(
        _makePage(
          origin.section,
          partial.index,
          <LaidOutLine>[...splice.lines, ...tailLines],
          <LaidOutBox>[...splice.frames, ...tailFrames],
          sectionIndex: origin.sectionIndex,
          firstInSection: origin.firstInSection,
        ),
      );
      for (int i = at + 1; i < oldPages.length; i++) {
        LaidOutPage page = oldPages[i];
        final int body = page._origin?.bodyFrames ?? page.frames.length;
        _shiftParagraphIndices(page.lines, page.frames.take(body), delta);
        if (oldNotes != null && i == oldNotes.endnotePage) {
          // Endnotes are appended again after the flow.
          page = _withoutEndnotes(page, oldNotes);
        }
        pages.add(page);
      }
    }
    // The converged section: new checkpoints up to the splice block, then
    // the old ones; later sections keep their old records.
    final int s = splice.sectionIndex;
    final _SectionRecord oldRecord = old.sections[s]!;
    final _SectionRecord record = recorder.sections[s]!;
    _Checkpoint carry(_Checkpoint c) => c.shifted(
      delta,
      page: at,
      lineDelta: splice.lines.length - cp.lines,
      frameDelta: splice.frames.length - cp.frames,
    );
    for (int j = splice.oldBlock; j < oldRecord.blocks.length; j++) {
      record.blocks.add(oldRecord.blocks[j]);
      record.texts.add(oldRecord.texts[j]);
      record.checkpoints.add(carry(oldRecord.checkpoints[j]));
    }
    for (int t = s + 1; t < old.sections.length; t++) {
      final _SectionRecord? later = old.sections[t];
      if (later == null) {
        recorder.sections[t] = null;
        continue;
      }
      final _SectionRecord copy = _SectionRecord(later.section)
        ..blocks.addAll(later.blocks)
        ..texts.addAll(later.texts);
      for (final _Checkpoint c in later.checkpoints) {
        copy.checkpoints.add(carry(c));
      }
      recorder.sections[t] = copy;
    }
  }

  /// [page] as it was before endnotes were appended to it.
  static LaidOutPage _withoutEndnotes(LaidOutPage page, _NoteState notes) =>
      LaidOutPage(
        index: page.index,
        width: page.width,
        height: page.height,
        lines: page.lines,
        sectionIndex: page.sectionIndex,
        frames: page.frames.sublist(0, notes.endnoteFrames),
        header: page.header,
        footer: page.footer,
        notes: page.notes.sublist(0, notes.endnoteLines),
        headerBand: page.headerBand,
        footerBand: page.footerBand,
      ).._origin = page._origin;

  void _verifyIncremental(WmlDocument document, LaidOutDocument incremental) {
    final bool saved = incrementalLayout;
    incrementalLayout = false;
    final LaidOutDocument full;
    try {
      full = layout(document, updateFields: false);
    } finally {
      incrementalLayout = saved;
    }
    final String a = wordLayoutFingerprint(incremental);
    final String b = wordLayoutFingerprint(full);
    if (a == b) return;
    final List<String> la = a.split('\n');
    final List<String> lb = b.split('\n');
    var i = 0;
    while (i < la.length && i < lb.length && la[i] == lb[i]) {
      i++;
    }
    throw StateError(
      'Incremental layout differs from a full layout at fingerprint line '
      '$i:\n  incremental: ${i < la.length ? la[i] : '<end>'}\n'
      '  full:        ${i < lb.length ? lb[i] : '<end>'}',
    );
  }

  static Iterable<LaidOutBox> _bodyFrames(LaidOutPage page) => page.frames
      .take(page._origin?.bodyFrames ?? page.frames.length)
      .where((frame) => !frame.isNoteContent);

  static double _contentBottom(LaidOutPage page, {required double fallback}) =>
      _occupiedBodyBottom(fallback, page.lines, _bodyFrames(page));

  int _layoutSection(
    WmlSection section,
    List<LaidOutPage> pages, {
    required int sectionIndex,
    required int paragraphIndex,
    List<WmlBlock>? visibleBlocks,
    ({
      int block,
      _Checkpoint checkpoint,
      List<LaidOutLine> lines,
      List<LaidOutBox> frames,
      _SectionRecord prefix,
    })?
    resume,
  }) => _layoutSectionSteps(
    section,
    pages,
    sectionIndex: sectionIndex,
    paragraphIndex: paragraphIndex,
    visibleBlocks: visibleBlocks,
    resume: resume,
  ).last.paragraphIndex!;

  Iterable<({int? paragraphIndex, bool firstPageSealed})> _layoutSectionSteps(
    WmlSection section,
    List<LaidOutPage> pages, {
    required int sectionIndex,
    required int paragraphIndex,
    List<WmlBlock>? visibleBlocks,
    ({
      int block,
      _Checkpoint checkpoint,
      List<LaidOutLine> lines,
      List<LaidOutBox> frames,
      _SectionRecord prefix,
    })?
    resume,
  }) sync* {
    final _Flow flow;
    double headerBodyTop(int index, {required bool firstInSection}) =>
        _headerBodyTop(section, index, firstInSection: firstInSection);
    _AdjacentWordParagraph? adjacentParagraph;
    if (resume == null) {
      _padSectionBreak(section, pages, sectionIndex);
      final bool continuous =
          sectionIndex > 0 &&
          section.breakKind == WmlSectionBreakKind.continuous;
      flow = _Flow(
        section,
        pages,
        _makePage,
        sectionIndex,
        _noteReserve,
        headerBodyTop,
      );
      // Leave room under a floating header logo for title/body on page 1.
      flow.y = math.max(
        _bodyTopClearingLogo(section),
        headerBodyTop(flow.pageIndex, firstInSection: true),
      );
      flow.columnTop = flow.y;
      if (continuous && pages.isNotEmpty) {
        final LaidOutPage last = pages.removeLast();
        flow.current.addAll(last.lines);
        // Chrome is recreated for this section when the page is made again;
        // carrying it here would duplicate it and count it as body content.
        flow.currentFrames.addAll(_bodyFrames(last));
        flow.pageIndex = last.index;
        flow.y = _contentBottom(last, fallback: _bodyTopClearingLogo(section));
        flow.columnTop = flow.y;
      }
      _recorder?.begin(section, sectionIndex);
    } else {
      final _Checkpoint cp = resume.checkpoint;
      flow =
          _Flow(
              section,
              pages,
              _makePage,
              sectionIndex,
              _noteReserve,
              headerBodyTop,
            )
            ..pageIndex = cp.pageIndex
            ..columnIndex = cp.columnIndex
            ..y = cp.y
            ..columnTop = cp.columnTop;
      flow.current.addAll(resume.lines);
      flow.currentFrames.addAll(resume.frames);
      adjacentParagraph = cp.adjacentParagraph;
      _recorder?.begin(section, sectionIndex, prefix: resume.prefix);
    }
    final blocks =
        visibleBlocks ?? WordTree.visibleBlocks(section.blocks).toList();
    final canBalance =
        _hasColumnBalancing(section) &&
        blocks.every(
          (block) => switch (block) {
            WmlFrame() => WordTree.visibleBlocks(
              block.blocks,
            ).every(_canMeasureKeepParagraph),
            WmlVisual() =>
              _wrapsPicture(block.visual) ||
                  block.visual.isPicture &&
                      block.visual.picture.wrap == PictureWrap.topAndBottom,
            _ => _canBalanceColumnBlock(
              block,
              allowAuthoredBreaks: true,
              allowParagraphPictures: true,
            ),
          },
        );
    flow.trackContinuedTables = canBalance;
    final startPage = flow.pageIndex;
    final startLine = flow.current.length;
    final startFrame = flow.currentFrames.length;
    final startParagraph = paragraphIndex;
    var keepGroupEnd = -1;
    for (int bi = resume?.block ?? 0; bi < blocks.length; bi++) {
      final WmlBlock block = blocks[bi];
      List<LaidOutLine>? translation;
      final _Recorder? recorder = _recorder;
      if (recorder != null) {
        if (recorder.converge(
          sectionIndex,
          bi,
          flow,
          paragraphIndex,
          adjacentParagraph,
          _notesMatch,
        )) {
          yield (
            paragraphIndex: paragraphIndex,
            firstPageSealed: pages.length > 1,
          );
          return;
        }
        translation = translateParagraphs && block is WmlParagraph
            ? recorder.translationSource(
                sectionIndex,
                bi,
                block,
                flow,
                adjacentParagraph,
              )
            : null;
        recorder.record(
          sectionIndex,
          block,
          flow,
          paragraphIndex,
          adjacentParagraph,
          placedNotes: _placedOrder.length,
          pendingNotes: _pendingNotes(flow.pages.length),
        );
        if (recorder.convergence != null) {
          WordIncrementalLayoutStats.blocksLaidOut++;
        }
        _breakCacheReadable =
            recorder.convergence != null &&
            !recorder.dirtyBlocks.contains(block);
      }
      switch (block) {
        case WmlContentControlBlock():
        case WmlOpaqueBlock():
          break;
        case WmlParagraph():
          final pageBreakBefore = block.properties.pageBreakBefore;
          final columnBreakBefore =
              !pageBreakBefore && _hasColumnBreakBefore(block);
          if (pageBreakBefore) {
            flow.breakPage();
            adjacentParagraph = null;
          } else if (columnBreakBefore) {
            final previousPage = flow.pageIndex;
            flow.nextColumn(authored: true);
            if (canBalance && flow.pageIndex != previousPage) {
              flow.openingAuthoredBreak = block;
            }
            adjacentParagraph = null;
          }
          if (_hasBreak(block, WmlBreakType.page)) {
            // A standalone manual break still ends the page when a
            // paragraph property has already moved it to an empty page.
            final content = block.inlines.where(
              (inline) =>
                  inline is! WmlBookmarkBoundary &&
                  !(inline is WmlRun &&
                      inline.text.isEmpty &&
                      !inline.isAtomic),
            );
            if (content.every(
              (inline) =>
                  inline is WmlBreak && inline.type == WmlBreakType.page,
            )) {
              final mark = _layoutAfterTrailingPageBreak(
                block,
                flow,
                paragraphIndex,
              );
              flow.y = mark.y;
              flow.pageIndex = mark.pageIndex;
              adjacentParagraph = flow.hasContent
                  ? _afterParagraph(block.properties)
                  : null;
              paragraphIndex++;
              break;
            }
          }
          if (block.properties.keepWithNext && bi > keepGroupEnd) {
            keepGroupEnd = _endOfKeepGroup(blocks, bi);
            if (_advanceForKeepGroup(
              blocks,
              bi,
              keepGroupEnd,
              flow,
              adjacentParagraph,
            )) {
              adjacentParagraph = null;
            }
          }
          if (adjacentParagraph != null) {
            flow.y -= _paragraphGapOverlap(adjacentParagraph, block.properties);
          }
          final ({double y, int pageIndex}) para =
              (translation == null
                  ? null
                  : _translateParagraph(
                      block,
                      section,
                      flow,
                      translation,
                      paragraphIndex,
                    )) ??
              _layoutParagraph(
                block,
                section,
                pages,
                flow.current,
                flow.currentFrames,
                flow.pageIndex,
                flow.y,
                paragraphIndex,
                originX: flow.originX,
                maxWidthOverride: flow.colWidth,
                flow: flow,
              );
          flow.y = para.y;
          flow.pageIndex = para.pageIndex;
          paragraphIndex++;
          adjacentParagraph = flow.hasContent
              ? _afterParagraph(block.properties)
              : null;
          if (flow.y > flow.bottom) {
            flow.nextColumn();
            adjacentParagraph = null;
          }
        case WmlTable():
          adjacentParagraph = null;
          final ({double y, int pageIndex}) table = _layoutTable(
            block,
            section,
            pages,
            flow.current,
            flow.currentFrames,
            flow.pageIndex,
            flow.y,
            paragraphIndex,
            originX: flow.originX,
            maxWidthOverride: flow.colWidth,
            flow: flow,
          );
          flow.y = table.y;
          flow.pageIndex = table.pageIndex;
          paragraphIndex += _tableParagraphCount(block);
        case WmlVisual():
          adjacentParagraph = null;
          _placeFlowVisual(block.visual, flow);
        case WmlFrame():
          adjacentParagraph = null;
          paragraphIndex = _layoutFrame(block, section, flow, paragraphIndex);
        case WmlEquation():
          adjacentParagraph = null;
          final ({double y, int pageIndex}) equation = _layoutEquation(
            block,
            section,
            pages,
            flow.current,
            flow.currentFrames,
            flow.pageIndex,
            flow.y,
          );
          flow.y = equation.y;
          flow.pageIndex = equation.pageIndex;
        case WmlToc():
          adjacentParagraph = null;
          WordToc.ensureBody(block);
          final ({double y, int pageIndex}) toc = _layoutToc(
            block,
            section,
            pages,
            flow.current,
            flow.currentFrames,
            flow.pageIndex,
            flow.y,
            paragraphIndex,
            flow: flow,
          );
          flow.y = toc.y;
          flow.pageIndex = toc.pageIndex;
          paragraphIndex += 1 + block.itemParagraphs.length;
      }
      _blockLaidOut(flow.pages.length);
      // A continuous section may reopen the last page. Once the next page
      // contains content, the first page is safe to publish before that
      // next page has been filled and added to the page stack.
      yield (
        paragraphIndex: null,
        firstPageSealed:
            pages.length > 1 || (pages.length == 1 && flow.hasContent),
      );
    }
    if (canBalance && flow.current.isNotEmpty) {
      final onStartingPage = flow.pageIndex == startPage;
      final line = onStartingPage ? startLine : 0;
      final frame = onStartingPage ? startFrame : 0;
      // Earlier pages already filled their columns. Start the final page
      // at its exact paragraph and source break, including continuations.
      final first = flow.current.elementAtOrNull(line);
      final continuation = flow.columnContinuation;
      final tableContinuation = flow.tableContinuation;
      final openingMark = flow.openingParagraphMark;
      if (first != null &&
          (first.isParagraphStart ||
              continuation != null ||
              tableContinuation != null ||
              (openingMark != null &&
                  identical(openingMark, first.sourceParagraph))) &&
          flow.current.length > line + 1) {
        final paragraph = first.paragraphIndex;
        final pageDrawings = flow.currentFrames
            .skip(frame)
            .map((box) => box.frame ?? box.visual)
            .nonNulls
            .toList();
        final firstBlock = _columnBalanceStart(
          blocks,
          startParagraph,
          first,
          pages.lastOrNull,
          tableContinuation,
          pageDrawings,
        );
        final tableResume =
            firstBlock != null &&
                identical(tableContinuation?.table, blocks[firstBlock])
            ? tableContinuation
            : null;
        final balanced = firstBlock == null
            ? null
            : _balanceColumnPage(
                flow,
                blocks.sublist(firstBlock),
                tableResume?.paragraphIndex ?? paragraph,
                line,
                frame,
                continuation,
                tableResume,
                pageDrawings,
              );
        if (balanced != null) {
          flow.current.replaceRange(
            line,
            flow.current.length,
            balanced.current,
          );
          flow.currentFrames.replaceRange(
            frame,
            flow.currentFrames.length,
            balanced.currentFrames,
          );
        }
        flow.balancedColumns = firstBlock != null;
      }
    }
    final sections = _layoutDoc?.sections;
    final nextIndex = sectionIndex + 1;
    flow.finish(
      followedByContinuousSection:
          sections != null &&
          nextIndex < sections.length &&
          sections[nextIndex].breakKind == WmlSectionBreakKind.continuous,
    );
    yield (paragraphIndex: paragraphIndex, firstPageSealed: pages.length > 1);
  }

  static bool _hasColumnBalancing(WmlSection section) =>
      section.balanceColumns == true &&
      !section.columnsFromPageStyle &&
      section.resolvedColumnCount > 1;

  static bool _canBalanceColumnBlock(
    WmlBlock block, {
    bool allowAuthoredBreaks = false,
    bool allowParagraphPictures = false,
  }) {
    if (block is! WmlTable) {
      return _canMeasureKeepParagraph(
        block,
        allowAuthoredBreaks: allowAuthoredBreaks,
        allowFootnoteReferences: true,
        allowParagraphPictures: allowParagraphPictures,
      );
    }
    return block.rows.isNotEmpty &&
        block.rows.every(
          (row) =>
              row.cells.isNotEmpty &&
              row.cells.every(
                (cell) =>
                    (cell.blocks.isNotEmpty || cell.vMerge == WmlVMerge.cont) &&
                    cell.blocks.every(_canBalanceColumnBlock),
              ),
        );
  }

  static int? _columnBalanceStart(
    List<WmlBlock> blocks,
    int startParagraph,
    LaidOutLine first,
    LaidOutPage? previousPage,
    _ColumnTableContinuation? tableContinuation,
    List<Object> pageDrawings,
  ) {
    var paragraph = startParagraph;
    for (final (index, block) in blocks.indexed) {
      final count = switch (block) {
        WmlTable() => _tableParagraphCount(block),
        WmlFrame() => WordTree.paragraphs(block.blocks).length,
        WmlVisual() => 0,
        _ => 1,
      };
      if (count == 0 &&
          first.paragraphIndex == paragraph &&
          pageDrawings.contains(block is WmlVisual ? block.visual : block)) {
        return index;
      }
      if (first.paragraphIndex < paragraph + count) {
        // A table that has already started needs a continuation checkpoint.
        if (block is WmlTable &&
            !identical(tableContinuation?.table, block) &&
            (first.paragraphIndex != paragraph ||
                first.isRepeatedTableHeader ||
                previousPage?.frames.any(
                      (frame) => identical(frame.table, block),
                    ) ==
                    true)) {
          return null;
        }
        return index;
      }
      paragraph += count;
    }
    return null;
  }

  _Flow? _balanceColumnPage(
    _Flow source,
    List<WmlBlock> blocks,
    int firstParagraph,
    int firstLine,
    int firstFrame,
    _ColumnContinuation? continuation,
    _ColumnTableContinuation? tableContinuation,
    List<Object> pageDrawings,
  ) {
    final section = source.section;
    final top = source.columnTop;
    final lines = source.current.skip(firstLine);
    final equalWidths = section.explicitColumns.isEmpty;
    var low = top;
    var high = top;
    var total = 0.0;
    for (final line in lines) {
      total += line.height;
      high = math.max(high, line.y + line.height);
    }
    for (final frame in source.currentFrames.skip(firstFrame)) {
      high = math.max(high, frame.y + frame.height);
    }
    high = math.min(high, source.bottom);
    final prefixWrap = source.currentFrames
        .take(firstFrame)
        .where(_excludesWordText)
        .toList();
    final hasTables = blocks.any((block) => block is WmlTable);
    final mayRewrap =
        !equalWidths ||
        pageDrawings.isNotEmpty ||
        prefixWrap.isNotEmpty ||
        continuation?.usesPreparedBreaks == true;
    final fixedLineWidths = !mayRewrap && !hasTables;
    if (fixedLineWidths) {
      // Equal-width columns retain their existing breaks. Try the average
      // occupied height first, which often fits without any further passes.
      low += total / section.resolvedColumnCount;
    }
    var tryLowerBound = fixedLineWidths && low <= high;
    // The text and shaping context are constant across trial heights.
    final trialBreakers = mayRewrap
        ? <WmlParagraph, PreparedLineBreaker>{}
        : null;
    final keepHeights = <(int, int, double), double>{};
    final tableHeights = <WmlTable, double>{};
    // The grid width is fixed across the candidate columns, so their
    // complete rows have the same measured heights in every trial.
    final rowHeights = hasTables ? <WmlTable, Map<int, double>>{} : null;
    // Footnotes use a page-wide band. A trial reuses the spaces reserved by
    // normal pagination and must keep the same reference sequence on the page.
    final noteRuns = {
      if (_footnotesById.isNotEmpty)
        for (final paragraph in WordTree.paragraphs(blocks))
          if (paragraph.inlines.whereType<WmlRun>().any(
            (run) => run.noteRefId != null && !run.noteRefEndnote,
          ))
            paragraph: _LayoutRunIndex(paragraph),
    };
    List<int> footnotesIn(Iterable<LaidOutLine> lines) => [
      for (final line in lines)
        if (noteRuns[line.sourceParagraph] case final runs?)
          ...runs.footnoteIds(
            line.glyphs.map((glyph) => glyph.glyph.logicalIndex),
          ),
    ];
    final sourceFootnotes = noteRuns.isEmpty
        ? const <int>[]
        : footnotesIn(lines);
    final frameParagraphs = {
      for (final frame in pageDrawings.whereType<WmlFrame>())
        ...WordTree.paragraphs(frame.blocks),
    };
    _Flow? runTrial(double limit, {int? breakBeforeRow}) {
      final trial =
          _Flow(
              section,
              [],
              _makePage,
              source.sectionIndex,
              _noteReserve,
              source.headerBodyTop,
              columnLimit: limit,
              trialTableRowHeights: rowHeights,
              forcedTableBreakRow: breakBeforeRow,
            )
            ..pageIndex = source.pageIndex
            ..columnTop = top
            ..y = top;
      trial.currentFrames.addAll(prefixWrap);
      try {
        _AdjacentWordParagraph? previous;
        var keepGroupEnd = -1;
        var paragraphIndex = firstParagraph;
        for (final (index, block) in blocks.indexed) {
          if (block is WmlFrame || block is WmlVisual) {
            if (block is WmlFrame) {
              paragraphIndex = _layoutFrame(
                block,
                section,
                trial,
                paragraphIndex,
              );
            } else {
              _placeFlowVisual((block as WmlVisual).visual, trial);
            }
            previous = null;
            continue;
          }
          final opensPage =
              paragraphIndex == firstParagraph && trial.current.isEmpty;
          if (block is WmlTable) {
            final resume = opensPage ? tableContinuation : null;
            _placeBalancedTable(
              block,
              trial,
              paragraphIndex,
              tableHeights,
              resume: resume,
            );
            paragraphIndex += _tableParagraphCount(
              block,
              startRow: resume?.row ?? 0,
            );
            previous = null;
            continue;
          }
          final paragraph = block as WmlParagraph;
          final props = paragraph.properties;
          final movedParagraphMark =
              opensPage && identical(source.openingParagraphMark, paragraph);
          if (props.pageBreakBefore) {
            // A page break can only open the page this trial is replacing.
            if (!opensPage) throw const _ColumnTrialOverflow();
          } else if (_hasColumnBreakBefore(paragraph) &&
              !(opensPage &&
                  (continuation != null ||
                      movedParagraphMark ||
                      identical(source.openingAuthoredBreak, paragraph)))) {
            trial.nextColumn(authored: true);
            previous = null;
          }
          if (props.keepWithNext && index > keepGroupEnd) {
            keepGroupEnd = _endOfKeepGroup(blocks, index);
            if (_advanceForKeepGroup(
              blocks,
              index,
              keepGroupEnd,
              trial,
              previous,
              measuredHeights: keepHeights,
            )) {
              previous = null;
            }
          }
          if (previous != null) {
            trial.y -= _paragraphGapOverlap(previous, props);
          }
          final layout = _layoutParagraph(
            paragraph,
            section,
            trial.pages,
            trial.current,
            trial.currentFrames,
            trial.pageIndex,
            trial.y,
            paragraphIndex,
            originX: trial.originX,
            maxWidthOverride: trial.colWidth,
            flow: trial,
            movedParagraphMark: movedParagraphMark,
            columnContinuation: opensPage ? continuation : null,
            inlinePageBreakAlreadyApplied: opensPage,
            trialBreakers: trialBreakers,
          );
          trial.y = layout.y;
          paragraphIndex++;
          if (trial.y > limit && index + 1 < blocks.length) {
            trial.nextColumn();
            previous = null;
          } else {
            previous = _afterParagraph(props);
          }
        }
      } on _ColumnTrialOverflow {
        return null;
      }
      trial.currentFrames.removeRange(0, prefixWrap.length);
      // A shared anchor is placed while painting its paragraph. Compare the
      // resulting drawing order so trials cannot move one to a different page
      // or recreate the anchor of a paragraph continuing from another page.
      final drawings = trial.currentFrames
          .map((box) => box.frame ?? box.visual)
          .nonNulls
          .iterator;
      for (final drawing in pageDrawings) {
        if (!drawings.moveNext() || !identical(drawing, drawings.current)) {
          return null;
        }
      }
      if (drawings.moveNext()) return null;
      // The layout keeps a line taller than an empty column visible.
      // Such a trial does not fit the requested height.
      if (_occupiedBodyBottom(top, trial.current, trial.currentFrames) >
              limit ||
          !_keepsColumnParagraphGroups(
            trial.current,
            trial.trialColumnStarts!,
            trial.trialAuthoredColumnStarts!,
            frameParagraphs,
          )) {
        return null;
      }
      if (noteRuns.isNotEmpty) {
        final trialFootnotes = footnotesIn(trial.current);
        if (trialFootnotes.length != sourceFootnotes.length ||
            sourceFootnotes.indexed.any(
              (entry) => trialFootnotes[entry.$1] != entry.$2,
            )) {
          return null;
        }
      }
      return trial;
    }

    _Flow? best;
    final saveCacheReadable = _breakCacheReadable;
    _breakCacheReadable = true;
    try {
      // A sub-point precision keeps the search bounded while preserving
      // the actual painted line positions from the winning trial.
      while (tryLowerBound || high - low > .1) {
        final limit = tryLowerBound ? low : (low + high) / 2;
        tryLowerBound = false;
        final trial = runTrial(limit);
        if (trial == null) {
          low = limit;
          continue;
        }
        if (limit == low) return trial;
        best = trial;
        high = limit;
      }
      final earlierBreak = best?.earlierTableBreakRow;
      if (equalWidths &&
          section.resolvedColumnCount == 2 &&
          earlierBreak != null) {
        // Both breaks can reach the same maximum height. Prefer the earlier
        // row boundary only if another trial fits the winning painted height.
        final bottom = _occupiedBodyBottom(
          top,
          best!.current,
          best.currentFrames,
        );
        best = runTrial(bottom + .01, breakBeforeRow: earlierBreak) ?? best;
      }
    } finally {
      _breakCacheReadable = saveCacheReadable;
    }
    return best;
  }

  void _placeBalancedTable(
    WmlTable table,
    _Flow flow,
    int paragraphIndex,
    Map<WmlTable, double> heights, {
    _ColumnTableContinuation? resume,
  }) {
    double place({bool allowBreak = false}) => _layoutTable(
      table,
      flow.section,
      flow.pages,
      flow.current,
      flow.currentFrames,
      flow.pageIndex,
      flow.y,
      paragraphIndex,
      originX: flow.originX,
      maxWidthOverride: flow.colWidth,
      flow: flow,
      allowBreak: allowBreak,
      resume: resume,
    ).y;

    if (!WordTable.keepsTogether(table)) {
      flow.y = place(allowBreak: true);
      return;
    }

    final knownHeight = heights[table];
    if (knownHeight != null && flow.y + knownHeight > flow.bottom + .01) {
      if (flow.columnTop + knownHeight > flow.bottom + .01) {
        throw const _ColumnTrialOverflow();
      }
      flow.nextColumn();
    }
    final lineStart = flow.current.length;
    final frameStart = flow.currentFrames.length;
    var bottom = place();
    heights[table] = bottom - flow.y;
    if (bottom > flow.bottom + .01 && flow.y > flow.columnTop) {
      flow.current.removeRange(lineStart, flow.current.length);
      flow.currentFrames.removeRange(frameStart, flow.currentFrames.length);
      flow.nextColumn();
      bottom = place();
    }
    if (bottom > flow.bottom + .01) throw const _ColumnTrialOverflow();
    flow.y = bottom;
  }

  static bool _keepsColumnParagraphGroups(
    List<LaidOutLine> lines,
    Set<int> columnStarts,
    Set<int> authoredStarts,
    Set<WmlParagraph> frameParagraphs,
  ) {
    LaidOutLine? previous;
    var linesInColumn = 0;
    var split = false;
    bool validClosingGroup() =>
        !split ||
        linesInColumn > 1 ||
        previous?.sourceParagraph?.properties.widowControl == false;
    for (final (index, line) in lines.indexed) {
      // A frame has its own paragraph flow and ends any body keep chain.
      if (frameParagraphs.contains(line.sourceParagraph)) {
        if (!validClosingGroup()) return false;
        previous = null;
        linesInColumn = 0;
        split = false;
        continue;
      }
      final startsColumn = columnStarts.contains(index);
      final authored = authoredStarts.contains(index);
      if (authored || line.paragraphIndex != previous?.paragraphIndex) {
        if (!validClosingGroup() ||
            startsColumn &&
                !authored &&
                previous?.sourceParagraph?.properties.keepWithNext == true) {
          return false;
        }
        linesInColumn = 0;
        split = false;
      } else if (startsColumn) {
        final props = line.sourceParagraph!.properties;
        if (props.keepTogether ||
            (props.widowControl != false && linesInColumn < 2)) {
          return false;
        }
        linesInColumn = 0;
        split = true;
      }
      linesInColumn++;
      previous = line;
    }
    return validClosingGroup();
  }

  static bool _canMeasureKeepParagraph(
    WmlBlock block, {
    bool allowAuthoredBreaks = false,
    bool allowFootnoteReferences = false,
    bool allowParagraphPictures = false,
  }) =>
      block is WmlParagraph &&
      (allowAuthoredBreaks ||
          (!block.properties.pageBreakBefore &&
              !block.properties.columnBreakBefore)) &&
      block.properties.dropCapLines == 0 &&
      (allowAuthoredBreaks || !_hasBreak(block, WmlBreakType.page)) &&
      (allowAuthoredBreaks || !_hasBreak(block, WmlBreakType.column)) &&
      !block.inlines.whereType<WmlRun>().any(
        (run) =>
            (run.inlineVisual != null &&
                !(allowParagraphPictures &&
                    run.paragraphAnchoredPicture != null)) ||
            (run.noteRefId != null &&
                (!allowFootnoteReferences || run.noteRefEndnote)),
      );

  static int _endOfKeepGroup(List<WmlBlock> blocks, int first) {
    var end = first;
    while (end + 1 < blocks.length &&
        (blocks[end] as WmlParagraph).properties.keepWithNext &&
        _canMeasureKeepParagraph(blocks[end + 1])) {
      end++;
    }
    return end;
  }

  bool _advanceForKeepGroup(
    List<WmlBlock> blocks,
    int first,
    int last,
    _Flow flow,
    _AdjacentWordParagraph? previous, {
    Map<(int, int, double), double>? measuredHeights,
  }) {
    if (last == first ||
        flow.y <= flow.columnTop ||
        !_canMeasureKeepParagraph(blocks[first]) ||
        flow.currentFrames.any(
          (box) => box.frame != null && box.frame!.wrap != WmlFrameWrap.none,
        )) {
      return false;
    }

    final section = flow.section;
    final props = (blocks[first] as WmlParagraph).properties;
    final overlap = previous == null
        ? 0.0
        : _paragraphGapOverlap(previous, props);
    double groupHeight(double width) {
      double measure() => _measureKeepGroup(blocks, first, last, flow, width);
      return measuredHeights?.putIfAbsent((first, last, width), measure) ??
          measure();
    }

    final height = groupHeight(flow.colWidth);
    if (flow.y - overlap + height <= flow.bottom) return false;

    final nextColumn = flow.columnIndex + 1;
    final onSamePage = nextColumn < section.resolvedColumnCount;
    if (!onSamePage && flow.columnLimit != null) return false;
    final nextWidth = section.columnWidthAt(onSamePage ? nextColumn : 0);
    final nextCapacity = onSamePage
        ? flow.bottom - flow.columnTop
        : _bodyBottom(section, flow.pageIndex + 1) -
              flow.headerBodyTop(flow.pageIndex + 1, firstInSection: false);
    final nextHeight = nextWidth == flow.colWidth
        ? height
        : groupHeight(nextWidth);
    if (nextHeight > nextCapacity) return false;
    flow.nextColumn();
    return true;
  }

  double _measureKeepGroup(
    List<WmlBlock> blocks,
    int first,
    int last,
    _Flow flow,
    double width,
  ) {
    var height = 0.0;
    _AdjacentWordParagraph? previous;
    for (var i = first; i <= last; i++) {
      final para = blocks[i] as WmlParagraph;
      final props = para.properties;
      if (previous != null) height -= _paragraphGapOverlap(previous, props);
      final lines = <LaidOutLine>[];
      final layout = _layoutParagraph(
        para,
        flow.section,
        [],
        lines,
        [],
        flow.pageIndex,
        0,
        0,
        maxWidthOverride: width,
        allowBreak: false,
        measureBody: true,
      );
      if (i == last) {
        if (props.keepTogether || lines.isEmpty) {
          height += layout.y - props.spacingAfter;
        } else {
          final count = props.widowControl == false
              ? 1
              : math.min(lines.length, lines.length == 3 ? 3 : 2);
          final line = lines[count - 1];
          height += line.y + line.height;
        }
      } else {
        height += layout.y;
        previous = _afterParagraph(props);
      }
    }
    return height;
  }

  static bool _hasColumnBreakBefore(WmlParagraph paragraph) =>
      paragraph.properties.columnBreakBefore ||
      _hasLeadingInlineColumnBreak(paragraph);

  static bool _hasLeadingInlineColumnBreak(WmlParagraph paragraph) {
    for (final inline in paragraph.inlines) {
      if (inline is WmlBreak) return inline.type == WmlBreakType.column;
      if (inline is WmlRun && (inline.text.isNotEmpty || inline.isAtomic)) {
        return false;
      }
    }
    return false;
  }

  static bool _hasBreak(WmlParagraph paragraph, WmlBreakType type) {
    for (final WmlInline inline in paragraph.inlines) {
      if (inline is WmlBreak && inline.type == type) {
        return true;
      }
    }
    return false;
  }

  int _layoutParagraphCount(WmlSection section) {
    return _layoutParagraphCountIn(section.blocks);
  }

  int _layoutParagraphCountIn(List<WmlBlock> blocks) =>
      WordTree.paragraphs(blocks).length;

  static int _tableParagraphCount(WmlTable table, {int startRow = 0}) => table
      .rows
      .skip(startRow)
      .expand((row) => row.cells)
      .map((cell) => WordTree.paragraphs(cell.blocks).length)
      .fold(0, (count, length) => count + length);

  /// Fits table content using the same font, tab and inline-object metrics
  /// as the rendered document.
  void autoFitTableContents(
    WmlTable table,
    WmlSection section, {
    required double contentWidth,
  }) {
    WordTable.autoFit(
      table,
      WordTableAutoFit.contents,
      contentWidth: contentWidth,
      measureBlock: (block) => block is WmlParagraph
          ? _measureContentWidth(block, section, contentWidth)
          : null,
    );
  }

  /// The indents of a paragraph in [width], which on a narrow page leave most
  /// of it to the text.
  WmlIndent _indentOf(WmlParagraphProps properties, double width) {
    final indent = properties.indent;
    if (!fitsNarrowPages) return indent;
    final most = width * _narrowIndentShare;
    final left = math.min(indent.left, most);
    return WmlIndent(
      left: left,
      right: math.min(indent.right, most / 2),
      firstLine: math.min(indent.firstLine, most),
      hanging: math.min(indent.hanging, math.max(left, 0)),
    );
  }

  static const double _narrowIndentShare = 0.3;

  double _measureContentWidth(
    WmlParagraph paragraph,
    WmlSection section,
    double contentWidth, {
    bool memoize = false,
  }) {
    final text = memoize ? paragraph.text : '';
    final tab = _defaultTabWidth;
    final page = section.pageSize.width;
    final cached = memoize ? _contentWidths[paragraph] : null;
    if (cached != null &&
        cached.text == text &&
        cached.limit == contentWidth &&
        cached.page == page &&
        cached.tab == tab) {
      return cached.width;
    }
    var width = 0.0;
    _layoutParagraph(
      paragraph,
      section,
      [],
      [],
      [],
      0,
      0,
      0,
      originX: 0,
      maxWidthOverride: contentWidth,
      allowBreak: false,
      measureBody: true,
      wrapText: false,
      onIntrinsicWidth: (value) => width = value,
    );
    if (memoize) {
      _contentWidths[paragraph] = (
        text: text,
        limit: contentWidth,
        page: page,
        tab: tab,
        width: width,
      );
    }
    return width;
  }

  List<double> _columnWidths(
    WmlTable table,
    WmlSection section, [
    double? maxWidth,
  ]) {
    final authoredColumns = WordTable.columnCount(table, includeOmitted: true);
    final columns = authoredColumns.clamp(1, 64);
    final storyWidth = maxWidth ?? section.contentWidth;
    if (table.properties.reflowsToContents &&
        authoredColumns == columns &&
        !identical(table, _captureTallCells?.table) &&
        !WordTable.hasRowOmissions(table)) {
      final previous = _contentFitGrids[table];
      if (previous != null && previous.$1 == storyWidth) {
        return previous.$2;
      }
      final widths = List<double>.unmodifiable(
        WordTable.contentFitGrid(
          table,
          contentWidth: storyWidth,
          measureBlock: (block) => block is WmlParagraph
              ? _measureContentWidth(block, section, storyWidth, memoize: true)
              : null,
        ),
      );
      if (widths.isNotEmpty) {
        _contentFitGrids[table] = (storyWidth, widths);
        return widths;
      }
    }
    final relative = table.properties.preferredWidthPercent;
    final available = relative == null
        ? storyWidth
        : storyWidth * math.min(relative, 100) / 100;
    final grid = table.grid.take(columns).toList();
    final used = grid.fold<double>(0, (sum, width) => sum + width);
    if (grid.length < columns) {
      final missing = columns - grid.length;
      final double rest = relative == null && grid.isNotEmpty
          ? ((available - used) / missing).clamp(
              math.min(36, available),
              available,
            )
          : grid.isEmpty
          ? available / columns
          : used / grid.length;
      grid.addAll(List<double>.filled(missing, rest));
      if (relative == null) return grid;
    }
    final total = relative == null
        ? used
        : grid.fold<double>(0, (sum, width) => sum + width);
    if ((relative != null || total > available) && total > 0) {
      final scale = available / total;
      return [for (final width in grid) width * scale];
    }
    return grid;
  }

  ({double y, int pageIndex}) _layoutAfterTrailingPageBreak(
    WmlParagraph paragraph,
    _Flow flow,
    int paragraphIndex,
  ) {
    flow.flushPage();
    if (_layoutDoc?.sourceSplitPageBreakAndParagraphMark != true) {
      return (y: flow.y, pageIndex: flow.pageIndex);
    }
    final mark = _layoutParagraph(
      paragraph,
      flow.section,
      flow.pages,
      flow.current,
      flow.currentFrames,
      flow.pageIndex,
      flow.y,
      paragraphIndex,
      originX: flow.originX,
      maxWidthOverride: flow.colWidth,
      flow: flow,
      movedParagraphMark: true,
    );
    if (_hasColumnBalancing(flow.section)) {
      flow.openingParagraphMark = paragraph;
    }
    return mark;
  }

  ({double y, int pageIndex}) _layoutParagraph(
    WmlParagraph paragraph,
    WmlSection section,
    List<LaidOutPage> pages,
    List<LaidOutLine> current,
    List<LaidOutBox> currentFrames,
    int pageIndex,
    double y,
    int paragraphIndex, {
    double? originX,
    double? maxWidthOverride,
    String? sourceText,
    int? tocTargetParagraph,
    String? overlayText,
    bool tocLeader = false,
    _Flow? flow,
    bool allowBreak = true,
    bool measureBody = false,
    bool wrapText = true,
    bool fitText = false,
    List<LaidOutBox>? cellWrapBoxes,
    bool movedParagraphMark = false,
    void Function(double)? onIntrinsicWidth,
    _ColumnContinuation? columnContinuation,
    bool inlinePageBreakAlreadyApplied = false,
    Map<WmlParagraph, PreparedLineBreaker>? trialBreakers,
  }) {
    double bodyBottom(int page) =>
        flow?.columnLimit ?? _bodyBottom(section, page);
    final reserveFootnotes = allowBreak && flow?.columnLimit == null;
    wrapText = wrapText && !fitText;
    if (!movedParagraphMark && !measureBody && !_breakCacheReadable) {
      // Dirty blocks and full layouts cannot retain breaks from an earlier
      // version of this paragraph. Clear before any empty or frame-wrapping
      // path, which may produce no replacement cache entry; otherwise a later
      // clean layout could resurrect those stale glyphs after the flow moves.
      _breakCache[paragraph] = null;
    }
    final paragraphText = paragraph.text;
    // A native writer can add a contentless run to a blank paragraph.
    final WmlRunProps runProps =
        movedParagraphMark ||
            paragraph.inlines.isEmpty ||
            (paragraphText.isEmpty &&
                paragraph.properties.hasExplicitParagraphMark)
        ? paragraph.properties.importedParagraphMark ??
              WmlRunEdit.propsAt(
                paragraph,
                movedParagraphMark ? paragraphText.length : 0,
              )
        : WmlRunEdit.propsAt(paragraph, 0);
    final double fontSize = runProps.fontSizePoints;
    final text = movedParagraphMark ? '' : paragraphText;
    final isContinuationMark = movedParagraphMark && paragraphText.isNotEmpty;
    final firstRune = text.runes.firstOrNull;
    final int firstCodePoint = firstRune == null || firstRune == 0x09
        ? 0x20
        : firstRune;
    final SfntFont? firstFace = _faceFor(firstCodePoint, runProps);
    final FontMetrics? metrics =
        measureFont?.call(firstCodePoint, fontSize, runProps) ??
        (firstFace == null
            ? null
            : FontMetrics(font: firstFace, fontSizePoints: fontSize));
    final double lineHeight = _lineHeight(
      paragraph.properties,
      metrics,
      fontSize,
    );
    final String? listLabel = paragraph.properties.listLabel;
    final indent = _indentOf(
      paragraph.properties,
      maxWidthOverride ?? section.contentWidth,
    );
    final double hanging = indent.hanging;
    final double indentLeft = indent.left;
    final double firstLineShift = isContinuationMark
        ? 0
        : hanging > 0
        ? (listLabel == null && paragraph.properties.bidiBaseLevel != 1
              ? -hanging
              : 0)
        : indent.firstLine;
    // Hanging indent: marker sits in [left-hanging, left); text wraps at left.
    final double markerSlot = listLabel == null
        ? 0
        : (hanging > 0
              ? hanging
              : math.min(18, indentLeft > 0 ? indentLeft : 16));
    final double textLeft = indentLeft > 0
        ? indentLeft
        : (listLabel == null ? 0 : markerSlot);
    // [maxWidthOverride] is the content box (e.g. cell inner width). Indents
    // still consume that box ? otherwise wrapped text overflows the right edge.
    var contentBox = maxWidthOverride ?? section.contentWidth;
    final minimumWidth = fitText ? math.min(0.05, contentBox) : 12.0;
    double usableWidth(double box) => (box - textLeft - indent.right).clamp(
      minimumWidth,
      section.pageSize.width,
    );
    var maxWidth = usableWidth(contentBox);
    double firstWidth(double width) =>
        (width - firstLineShift).clamp(minimumWidth, section.pageSize.width);
    var firstLineWidth = firstWidth(maxWidth);
    final followsColumnWidth =
        allowBreak && flow != null && section.explicitColumns.isNotEmpty;
    void updateColumnWidth() {
      if (!followsColumnWidth) return;
      contentBox = flow.colWidth;
      maxWidth = usableWidth(contentBox);
      firstLineWidth = firstWidth(maxWidth);
    }

    // Empty paragraphs are a full blank line in Word. A tab is content.
    // Several flow breaks can give a textless paragraph multiple fragments.
    if (movedParagraphMark ||
        (text.isEmpty &&
            cellWrapBoxes?.isNotEmpty != true &&
            listLabel == null &&
            !paragraph.properties.pageNumberField &&
            paragraph.properties.noteId == null &&
            !(allowBreak &&
                flow != null &&
                (paragraph.inlines.whereType<WmlBreak>().take(2).length > 1 ||
                    paragraph.inlines.whereType<WmlRun>().any(
                      (run) => run.paragraphAnchoredPicture != null,
                    ))))) {
      if (onIntrinsicWidth != null) {
        onIntrinsicWidth(0);
        return (y: y, pageIndex: pageIndex);
      }
      if (!movedParagraphMark && !measureBody) _breakCache[paragraph] = null;
      final spacingBefore = isContinuationMark
          ? 0.0
          : paragraph.properties.spacingBefore;
      final lineExtent = spacingBefore + lineHeight;
      final gap = lineExtent + paragraph.properties.spacingAfter;
      // A blank paragraph owns a caret line and can itself cross a page.
      var top = y;
      var page = pageIndex;
      var origin = originX ?? section.margins.left;
      if (allowBreak &&
          flow != null &&
          y + lineExtent > flow.bottom &&
          (y > flow.columnTop || flow.hasContent)) {
        flow.nextColumn();
        updateColumnWidth();
        top = flow.y;
        page = flow.pageIndex;
        origin = flow.originX;
        current = flow.current;
      }
      final start = origin + textLeft + firstLineShift;
      final x = switch (paragraph.properties.justification) {
        WmlJustification.right => start + firstLineWidth,
        WmlJustification.center => start + firstLineWidth / 2,
        _ => start,
      };
      current.add(
        LaidOutLine(
          glyphs: const [],
          x: x,
          y: top + spacingBefore,
          width: 0,
          height: lineHeight,
          pageIndex: page,
          justification: paragraph.properties.justification,
          paragraphIndex: paragraphIndex,
          isParagraphStart: !isContinuationMark,
          sourceText: paragraphText,
          sourceParagraph: paragraph,
          emptyCaretOffset: movedParagraphMark ? paragraphText.length : 0,
          boxX: start,
          boxWidth: firstLineWidth,
        ),
      );
      return (y: top + gap, pageIndex: page);
    }
    // Table cells and frames (laid out without page breaks) use a wider em
    // so the painted text stays inside their border.
    final double em = allowBreak || (measureBody && onIntrinsicWidth == null)
        ? fallbackWidthFactor
        : math.max(fallbackWidthFactor, 0.72);
    final runIndex = _LayoutRunIndex(paragraph);
    final propsAt = runIndex.propsAt;
    // Inline pictures: one U+FFFC per picture (WmlRun.inlineVisual). It
    // advances by the picture's width and is shaped as a space glyph, so no
    // painter draws a character there; the picture itself becomes a box on
    // the baseline once the line is placed.
    Map<int, OfficeVisual>? pictures;
    List<OfficeVisual>? paragraphPictures;
    List<({int offset, int breaks, OfficeVisual picture})>? linePictures;
    Map<int, ({String text, int end, double scale, bool note})>? labels;
    var hasCapitalizedRuns = false;
    List<_InlineFlowBreak>? inlineFlowBreaks;
    {
      var offset = 0;
      for (final WmlInline inline in paragraph.inlines) {
        if (inline is WmlBreak && allowBreak && flow != null) {
          final type = inline.type;
          final last = inlineFlowBreaks?.lastOrNull;
          if (type == WmlBreakType.column ||
              type == WmlBreakType.page &&
                  (last != (offset: offset, type: type) ||
                      linePictures?.lastOrNull?.breaks ==
                          inlineFlowBreaks?.length)) {
            (inlineFlowBreaks ??= []).add((offset: offset, type: type));
          }
        }
        if (inline is! WmlRun) continue;
        final WmlVisual? picture = inline.inlineVisual;
        if (inline.paragraphAnchoredPicture case final anchor?) {
          if (allowBreak && flow != null) {
            final picture = anchor.visual;
            if (picture.picture.followsAnchorLine) {
              (linePictures ??= []).add((
                offset: offset,
                breaks: inlineFlowBreaks?.length ?? 0,
                picture: picture,
              ));
            } else {
              (paragraphPictures ??= []).add(picture);
            }
          }
        } else if (picture != null) {
          (pictures ??= {})[offset] = picture.visual;
        }
        hasCapitalizedRuns =
            hasCapitalizedRuns ||
            inline.properties.smallCaps ||
            inline.properties.allCaps;
        final label = _noteNumbering?.referenceLabel(inline);
        if (label != null) {
          (labels ??= {})[offset] = (
            text: label,
            end: offset + inline.text.length,
            scale: 1,
            note: true,
          );
        }
        offset += inline.text.length;
      }
    }
    final flowBreaks = inlineFlowBreaks ?? const <_InlineFlowBreak>[];
    final trailingPageBreak =
        flowBreaks.lastOrNull ==
            (offset: text.length, type: WmlBreakType.page) &&
        linePictures?.lastOrNull?.breaks != flowBreaks.length;
    final movesMark =
        trailingPageBreak &&
        _layoutDoc?.sourceSplitPageBreakAndParagraphMark == true;
    final breakCount = flowBreaks.length - (trailingPageBreak ? 1 : 0);
    // Outer paragraph flow handles its first leading column break, including
    // precedence when both paragraph-start page and column breaks are set.
    final firstBreak =
        flowBreaks.firstOrNull == (offset: 0, type: WmlBreakType.column) &&
            _hasLeadingInlineColumnBreak(paragraph)
        ? 1
        : 0;
    final startsAfterPageBreak =
        firstBreak < breakCount &&
        flowBreaks[firstBreak] == (offset: 0, type: WmlBreakType.page) &&
        (linePictures?.firstOrNull?.breaks ?? flowBreaks.length) > firstBreak;
    final firstTextBreak = firstBreak + (startsAfterPageBreak ? 1 : 0);
    if (startsAfterPageBreak &&
        columnContinuation == null &&
        !inlinePageBreakAlreadyApplied) {
      flow!.flushPage();
      if (_hasColumnBalancing(section)) flow.openingAuthoredBreak = paragraph;
      updateColumnWidth();
      y = flow.y;
      pageIndex = flow.pageIndex;
      originX = flow.originX;
    }
    var nextFlowBreak = columnContinuation?.nextBreak ?? firstTextBreak;
    var fragmentStart = nextFlowBreak == 0
        ? 0
        : flowBreaks[nextFlowBreak - 1].offset;
    var fragmentEnd = nextFlowBreak < breakCount
        ? flowBreaks[nextFlowBreak].offset
        : text.length;
    final splitsAcrossFlow = breakCount > firstTextBreak;
    final inlinePictures = pictures;
    List<int> notesOn(BrokenLine line) =>
        runIndex.footnoteIds(line.glyphs.map((glyph) => glyph.logicalIndex));

    if (hasCapitalizedRuns) {
      for (final segment in WordSmallCaps.segments(text)) {
        if (segment.text == text.substring(segment.start, segment.end) ||
            !(propsAt(segment.start).smallCaps ||
                propsAt(segment.start).allCaps) ||
            inlinePictures?[segment.start] != null ||
            (labels?.containsKey(segment.start) ?? false)) {
          continue;
        }
        // A grapheme that crosses a run with different formatting must stay
        // intact. Do not claim that differently styled marks share one run.
        final props = propsAt(segment.start);
        if (!List.generate(
          segment.end - segment.start,
          (i) => segment.start + i,
        ).every((offset) => identical(propsAt(offset), props))) {
          continue;
        }
        (labels ??= {})[segment.start] = (
          text: segment.text,
          end: segment.end,
          // Prefer full-size capitals for malformed input with both flags on.
          // This is a display fallback; retain the authored text and flags.
          scale: props.allCaps ? 1 : segment.scale,
          note: false,
        );
      }
    }
    final displayLabels = labels;
    Map<OfficeVisual, ({double width, double height})>? rotatedInlineSizes;
    ({double width, double height}) inlineFootprint(OfficeVisual picture) {
      final angle = picture.picture.rotationDeg;
      if (!picture.isPicture || !angle.isFinite || angle.abs() <= 0.05) {
        return (width: picture.width, height: picture.height);
      }
      return (rotatedInlineSizes ??= {}).putIfAbsent(picture, () {
        final radians = angle * math.pi / 180;
        final cosine = math.cos(radians).abs();
        final sine = math.sin(radians).abs();
        return (
          width: cosine * picture.width + sine * picture.height,
          height: sine * picture.width + cosine * picture.height,
        );
      });
    }

    double widthAt(int cp, int offset) {
      final OfficeVisual? picture = inlinePictures?[offset];
      if (picture != null) {
        return math.min(inlineFootprint(picture).width, maxWidth);
      }
      final props = propsAt(offset);
      return _advanceOf(
        cp,
        props.fontSizePoints *
            props.vertAlign.fontScale *
            (displayLabels?[offset]?.scale ?? 1),
        em,
        props,
      );
    }

    int glyphIdAt(int cp, int offset) => inlinePictures?[offset] != null
        ? _faceFor(0x20, propsAt(offset))?.glyphIdFor(0x20) ?? 0
        : _faceFor(cp, propsAt(offset))?.glyphIdFor(cp) ?? 0;

    List<ShapedGlyph> displayReplacements(List<ShapedGlyph> source) {
      final result = <ShapedGlyph>[];
      var skipUntil = -1;
      for (final glyph in source) {
        if (glyph.logicalIndex < skipUntil) continue;
        final label = displayLabels![glyph.logicalIndex];
        if (label == null) {
          result.add(glyph);
          continue;
        }
        skipUntil = label.end;
        for (final cp in label.text.isEmpty ? const [0] : label.text.runes) {
          final replacement = ShapedGlyph(
            codePoint: cp,
            glyphId: glyphIdAt(cp, glyph.logicalIndex),
            advance: cp == 0 ? 0 : widthAt(cp, glyph.logicalIndex),
            logicalIndex: glyph.logicalIndex,
            // Numeric and Roman note labels form one left-to-right unit.
            level: label.note && glyph.level.isOdd
                ? glyph.level + 1
                : glyph.level,
          );
          result.add(replacement);
        }
      }
      return result;
    }

    // An actual line can be unsupported even when the full paragraph was
    // measurable. Preserve the original font/scalar advances before applying
    // host metrics so a declined fragment does not reuse a different context.
    // Repeated display-label scalars share this source/style and scalar width.
    List<ShapedGlyph?>? fallbackGlyphs;
    Map<(int, int, int), double>? labelAdvances;
    late final pictureOffsets = inlinePictures?.keys.toSet() ?? const <int>{};
    final hasMeasuredTabs =
        text.contains('\t') && paragraph.properties.bidiBaseLevel != 1;
    // On a narrow page, a stop beyond its edge that text ends at moves to the
    // edge, and one that text begins at is left out.
    late final tabStops = [
      for (final stop in paragraph.properties.tabs)
        if (!fitsNarrowPages || stop.position <= textLeft + maxWidth)
          stop
        else if (stop.alignment == WmlTabAlignment.right ||
            stop.alignment == WmlTabAlignment.decimal)
          WmlTabStop(
            position: textLeft + maxWidth,
            alignment: stop.alignment,
            leader: stop.leader,
          ),
    ]..sort((a, b) => a.position.compareTo(b.position));
    List<ShapedGlyph> measureTabs(List<ShapedGlyph> glyphs) {
      if (!hasMeasuredTabs) return glyphs;
      final result = [...glyphs];
      var pen =
          textLeft +
          (glyphs.firstOrNull?.logicalIndex == 0 ? firstLineShift : 0);
      for (var i = 0; i < glyphs.length; i++) {
        final glyph = glyphs[i];
        if (glyph.codePoint == 0x0a || glyph.codePoint == 0x0d) {
          pen = textLeft;
          continue;
        }
        if (glyph.codePoint != 0x09) {
          pen += glyph.advance;
          continue;
        }
        var fieldWidth = 0.0;
        var decimalWidth = 0.0;
        var foundDecimal = false;
        for (var j = i + 1; j < glyphs.length; j++) {
          final next = glyphs[j];
          if (next.codePoint == 0x09 ||
              next.codePoint == 0x0a ||
              next.codePoint == 0x0d) {
            break;
          }
          if (next.codePoint == 0x2e) foundDecimal = true;
          if (!foundDecimal) decimalWidth += next.advance;
          fieldWidth += next.advance;
        }
        final stop = tabStops
            .where((stop) => stop.position > pen + .001)
            .firstOrNull;
        final target =
            stop?.position ??
            (hanging > 0 && pen < textLeft - .001
                ? textLeft
                : ((pen / _defaultTabWidth).floor() + 1) * _defaultTabWidth);
        final inset = switch (stop?.alignment ?? WmlTabAlignment.left) {
          WmlTabAlignment.left => 0.0,
          WmlTabAlignment.center => fieldWidth / 2,
          WmlTabAlignment.right => fieldWidth,
          WmlTabAlignment.decimal => decimalWidth,
        };
        final advance = fitsNarrowPages && target > textLeft + maxWidth
            ? math.min(glyph.advance, 12.0)
            : math.max(0.0, target - inset - pen);
        result[i] = _withMeasuredAdvance(glyph, advance);
        pen += advance;
      }
      return result;
    }

    List<ShapedGlyph> measureHostRuns(
      List<ShapedGlyph> presented, {
      double Function(ShapedGlyph glyph)? fallbackAdvance,
    }) {
      final host = measureRun;
      if (host == null) return measureTabs(presented);
      return measureTabs(
        _measureWordRuns(
          glyphs: presented,
          text: text,
          runIndex: runIndex,
          labels: displayLabels ?? const {},
          pictures: pictureOffsets,
          measure: host,
          fallbackAdvance: fallbackAdvance,
        ),
      );
    }

    double scalarAdvance(ShapedGlyph glyph) {
      final index = fallbackGlyphs;
      final offset = glyph.logicalIndex;
      if (index != null) {
        final original = offset < index.length ? index[offset] : null;
        return original != null &&
                original.codePoint == glyph.codePoint &&
                original.glyphId == glyph.glyphId
            ? original.advance
            : glyph.advance;
      }
      return labelAdvances?[(offset, glyph.codePoint, glyph.glyphId)] ??
          glyph.advance;
    }

    // A successful fragment measurement replaces all of that run's advances.
    // Only restore scalar widths for fragments the host declined or skipped.
    List<ShapedGlyph> measuredLine(List<ShapedGlyph> presented) =>
        measureRun == null
        ? measureTabs(presented)
        : measureHostRuns(presented, fallbackAdvance: scalarAdvance);

    List<ShapedGlyph> measuredRuns(List<ShapedGlyph> source) {
      final presented = displayLabels == null
          ? source
          : displayReplacements(source);
      if (measureRun == null) return measureTabs(presented);
      if (displayLabels == null) {
        final index = fallbackGlyphs ??= List<ShapedGlyph?>.filled(
          text.length,
          null,
        );
        for (final glyph in presented) {
          index[glyph.logicalIndex] = glyph;
        }
      } else {
        // A display label can have multiple glyphs at the same source offset.
        final advances = labelAdvances ??= {};
        for (final glyph in presented) {
          advances[(glyph.logicalIndex, glyph.codePoint, glyph.glyphId)] =
              glyph.advance;
        }
        // Match the scalar widths for repeated code points within a label.
        return measuredLine(presented);
      }
      return measureHostRuns(presented);
    }

    // Widths and glyph IDs are resolved before wrapping, using each run's
    // actual family, style and size. Scaling only after wrapping lets bold or
    // large runs overflow the line and produces incorrect PDF positioning.
    SfntFont? faceOf(ShapedGlyph glyph) =>
        _faceFor(glyph.codePoint, propsAt(glyph.logicalIndex));
    double sizeOf(ShapedGlyph glyph) {
      final props = propsAt(glyph.logicalIndex);
      return props.fontSizePoints *
          props.vertAlign.fontScale *
          (displayLabels?[glyph.logicalIndex]?.scale ?? 1);
    }

    List<({double dx, double dy})> markAttach(
      ShapedGlyph base,
      List<ShapedGlyph> marks,
    ) {
      final unplaced = (dx: LineBreaker.unplacedMarkDx(base), dy: 0.0);
      final baseFace = faceOf(base);
      if (baseFace == null) return List.filled(marks.length, unplaced);
      final baseSize = sizeOf(base);
      bool fits(ShapedGlyph mark) =>
          mark.codePoint == 0 ||
          (identical(baseFace, faceOf(mark)) && baseSize == sizeOf(mark));
      final own = marks.where(fits).toList();
      final placed = GposMarkToBase.fnFor(baseFace, baseSize)(base, own);
      var next = 0;
      return [for (final mark in marks) fits(mark) ? placed[next++] : unplaced];
    }

    final glyphForm = GsubForms.fnFor(faceOf: faceOf, sizeOf: sizeOf);

    final anchoredPictures = paragraphPictures;
    bool wrapsText(OfficeVisual picture) =>
        _wrapsPicture(picture) ||
        picture.picture.wrap == PictureWrap.topAndBottom;
    final bool wrapsFrames =
        cellWrapBoxes?.isNotEmpty == true ||
        (allowBreak &&
            flow != null &&
            (anchoredPictures?.any(wrapsText) == true ||
                linePictures?.any((anchor) => wrapsText(anchor.picture)) ==
                    true ||
                currentFrames.any(_excludesWordText)));
    // Wrapping uses a separate breaker and does not replace the ordinary
    // paragraph cache. Discard an older entry: a dirty paragraph may change
    // its font or text while wrapping, then later move off the frame's page.
    final needsPreparedBreaker =
        wrapsFrames ||
        followsColumnWidth ||
        splitsAcrossFlow ||
        columnContinuation?.usesPreparedBreaks == true;
    if (wrapsFrames || followsColumnWidth) {
      _breakCache[paragraph] = null;
    }
    // Line breaks of a paragraph the caller proved unchanged since the last
    // layout (incremental layout, clean block) are reused when the width
    // environment is the same; shaping dominates layout cost.
    final _BreakCache? cachedBreaks =
        measureBody || needsPreparedBreaker || !wrapText || !_breakCacheReadable
        ? null
        : _breakCache[paragraph];
    final List<BrokenLine>? reusedBreaks =
        cachedBreaks != null &&
            cachedBreaks.matches(
              maxWidth: maxWidth,
              allowBreak: allowBreak,
              document: _layoutDoc,
            )
        ? cachedBreaks.lines
        : null;
    if (reusedBreaks != null) WordIncrementalLayoutStats.breaksReused++;
    List<int> hyphenationFor(String fragment, {int sourceOffset = 0}) =>
        reusedBreaks != null ||
            onIntrinsicWidth != null ||
            _layoutDoc?.autoHyphenation != true ||
            paragraph.properties.suppressAutoHyphens == true
        ? const <int>[]
        : runIndex.hyphenationOffsets(
            fragment,
            paragraph.properties.proofingLanguage ??
                _layoutDoc?.proofingLanguage,
            sourceOffset: sourceOffset,
          );
    int sourceStyleOffset(ShapedGlyph glyph) =>
        glyph.isDiscretionaryHyphen && glyph.sourceLength == 0
        ? (glyph.logicalIndex - 1).clamp(0, text.length)
        : glyph.logicalIndex;

    final justify =
        paragraph.properties.justification == WmlJustification.justify ||
        paragraph.properties.justification == WmlJustification.distributed;
    late final fragmentBaseLevel =
        paragraph.properties.bidiBaseLevel ??
        (splitsAcrossFlow ? Uax9Bidi.paragraphLevel(text) : null);
    PreparedLineBreaker prepareFragment(int start, int end) {
      final fragment = start == 0 && end == text.length
          ? text
          : text.substring(start, end);
      return LineBreaker.prepare(
        text: fragment,
        sourceOffset: start,
        balanceLines: false,
        breakLongWordsFrom: math.min(maxWidth, firstLineWidth),
        hyphenationOffsets: hyphenationFor(fragment, sourceOffset: start),
        widthOf: (cp) => widthAt(cp, start),
        widthAt: widthAt,
        glyphIdAt: glyphIdAt,
        markAttachOf: markAttach,
        glyphFormOf: glyphForm,
        baseLevel: fragmentBaseLevel,
        justify: justify,
        measureLine: measureRun == null && !hasMeasuredTabs
            ? null
            : measuredLine,
        ligate: displayLabels == null && measureRun == null && !hasMeasuredTabs
            ? null
            : measuredRuns,
      );
    }

    var wrapBreaker = needsPreparedBreaker
        ? trialBreakers?.putIfAbsent(
                paragraph,
                () => prepareFragment(fragmentStart, fragmentEnd),
              ) ??
              prepareFragment(fragmentStart, fragmentEnd)
        : null;
    final List<BrokenLine> broken = wrapBreaker != null
        ? const []
        : reusedBreaks ??
              LineBreaker.breakLines(
                text: text,
                preserveFinalEmptyLine: true,
                balanceLines: false,
                hyphenationOffsets: hyphenationFor(text),
                maxWidth: wrapText ? maxWidth : 1e12,
                firstLineWidth: !wrapText || firstLineWidth == maxWidth
                    ? null
                    : firstLineWidth,
                widthOf: (cp) => widthAt(cp, 0),
                widthAt: widthAt,
                glyphIdAt: glyphIdAt,
                markAttachOf: markAttach,
                glyphFormOf: glyphForm,
                baseLevel: paragraph.properties.bidiBaseLevel,
                justify: wrapText && justify,
                measureLine: measureRun == null && !hasMeasuredTabs
                    ? null
                    : measuredLine,
                breakLongWords: fitsNarrowPages || onIntrinsicWidth == null,
                ligate:
                    displayLabels == null &&
                        measureRun == null &&
                        !hasMeasuredTabs
                    ? null
                    : measuredRuns,
              );
    if (onIntrinsicWidth != null) {
      var width = 0.0;
      final right = math.max(0.0, indent.right);
      for (final (index, line) in broken.indexed) {
        final left = math.max(
          0.0,
          textLeft + (index == 0 ? firstLineShift : 0),
        );
        width = math.max(width, left + line.width + right);
      }
      onIntrinsicWidth(width);
      return (y: y, pageIndex: pageIndex);
    }
    if (_recorder != null &&
        !measureBody &&
        wrapBreaker == null &&
        reusedBreaks == null &&
        wrapText) {
      _breakCache[paragraph] = _BreakCache(
        broken,
        maxWidth: maxWidth,
        allowBreak: allowBreak,
        document: _layoutDoc,
      );
    }
    var cursorY =
        y +
        (columnContinuation == null ? paragraph.properties.spacingBefore : 0);
    var idx = pageIndex;
    var lineOrigin = originX ?? section.margins.left;
    final int dropLines = paragraph.properties.dropCapLines;
    final double dropWidth = dropLines > 0 ? fontSize * 2.4 : 0;
    // Each line owns its strut. A large opening run must not enlarge all
    // subsequent lines, nor may one family's metrics stand in for another.
    final faceMetrics = <(WmlRunProps, int), FontMetrics?>{};
    final lineMetrics = <BrokenLine, ({double ascent, double height})>{};
    final lastTextOffset = text.trimRight().length;
    final marker = movesMark
        ? null
        : paragraph.properties.importedParagraphMark;
    ({double ascent, double height}) metricsOn(BrokenLine line) =>
        lineMetrics.putIfAbsent(line, () {
          var ascent = 0.0;
          var descent = 0.0;
          var count = 0;
          void include(WmlRunProps props, int cp, {double displayScale = 1}) {
            final size = props.fontSizePoints;
            // A tab participates in the line's strut with its run's font,
            // whose cmap need not contain an actual tab glyph.
            final metricPoint = cp == 0x09 ? 0x20 : cp;
            final metric = faceMetrics.putIfAbsent((props, metricPoint), () {
              final host = measureFont?.call(metricPoint, size, props);
              if (host != null) return host;
              final face = _faceFor(metricPoint, props);
              return face == null
                  ? null
                  : _metricsCache.putIfAbsent((
                      face,
                      size,
                    ), () => FontMetrics(font: face, fontSizePoints: size));
            });
            final runAscent = metric?.typographicAscender ?? size * 0.8;
            final height = metric?.typographicLineHeight ?? size * 1.32;
            ascent = math.max(ascent, runAscent);
            descent = math.max(descent, height - runAscent);
            if (props.positionHalfPoints != 0 &&
                paragraph.properties.lineSpacingRule !=
                    WmlLineSpacingRule.exact &&
                _layoutDoc?.sourceNoSpaceRaiseLower != true) {
              // Position moves a run without scaling it. Keep the ordinary
              // unshifted strut, then include the painted run's shifted
              // ascent/descent so auto/atLeast lines reserve enough space.
              // Superscript/subscript and small-cap display scaling stay
              // independent; exact spacing and noSpaceRaiseLower opt out.
              final scale = props.vertAlign.fontScale * displayScale;
              final shift = props.baselineShift;
              ascent = math.max(ascent, runAscent * scale - shift);
              descent = math.max(descent, (height - runAscent) * scale + shift);
            }
            count++;
          }

          for (final glyph in line.glyphs) {
            if (inlinePictures?[glyph.logicalIndex] != null) continue;
            include(
              propsAt(sourceStyleOffset(glyph)),
              glyph.codePoint,
              displayScale: displayLabels?[glyph.logicalIndex]?.scale ?? 1,
            );
          }
          // The paragraph mark is an unpainted final-line participant. Its
          // effective font comes from defaults/styles/direct mark properties.
          if (marker != null && line.logicalEnd >= lastTextOffset) {
            include(marker, firstCodePoint);
          }
          if (count == 0) include(runProps, 0x20);
          return (ascent: ascent, height: ascent + descent);
        });

    double textHeightOfLine(BrokenLine line) {
      final height = metricsOn(line).height;
      return switch (paragraph.properties.lineSpacingRule) {
        WmlLineSpacingRule.exact => paragraph.properties.lineSpacing,
        WmlLineSpacingRule.atLeast => math.max(
          height,
          paragraph.properties.lineSpacing,
        ),
        WmlLineSpacingRule.auto => height * paragraph.properties.lineSpacing,
      };
    }

    double pictureHeightOn(BrokenLine line) {
      var tallest = 0.0;
      for (final ShapedGlyph g in line.glyphs) {
        final OfficeVisual? picture = inlinePictures?[g.logicalIndex];
        if (picture != null) {
          final footprint = inlineFootprint(picture);
          final scale = footprint.width > maxWidth
              ? maxWidth / footprint.width
              : 1.0;
          tallest = math.max(tallest, footprint.height * scale);
        }
      }
      return tallest;
    }

    double textAscentOn(BrokenLine line) => metricsOn(line).ascent;

    // An inline picture sits on the baseline: a picture taller than the
    // text ascent raises the baseline and the line (exact spacing clips).
    double heightOfLine(BrokenLine line) {
      final double text = textHeightOfLine(line);
      if (paragraph.properties.lineSpacingRule == WmlLineSpacingRule.exact) {
        return text;
      }
      final double picture = pictureHeightOn(line);
      final double ascent = textAscentOn(line);
      if (picture <= ascent) return text;
      return text + (picture - ascent);
    }

    bool hasFootnotes() => paragraph.inlines.whereType<WmlRun>().any(
      (run) => run.noteRefId != null && !run.noteRefEndnote,
    );
    final canPlanBreaks =
        allowBreak &&
        wrapBreaker == null &&
        broken.length > 1 &&
        !hasFootnotes();
    double nextCapacity(_Flow currentFlow) =>
        currentFlow.columnIndex + 1 < section.resolvedColumnCount
        ? bodyBottom(idx) - currentFlow.columnTop
        : section.contentHeight;
    if (flow != null &&
        canPlanBreaks &&
        paragraph.properties.keepTogether &&
        y > flow.columnTop) {
      final height = broken.fold(
        0.0,
        (total, line) => total + heightOfLine(line),
      );
      // An oversized paragraph can still flow across page boundaries.
      if (cursorY + height > bodyBottom(idx) && height <= nextCapacity(flow)) {
        flow.nextColumn();
        cursorY = flow.y;
        idx = flow.pageIndex;
        lineOrigin = flow.originX;
      }
    }
    final widowControl =
        paragraph.properties.widowControl != false && dropLines == 0;
    final planUnequalColumns =
        followsColumnWidth &&
        !wrapsFrames &&
        !splitsAcrossFlow &&
        (widowControl || paragraph.properties.keepTogether) &&
        (inlinePictures?.isEmpty ?? true) &&
        !hasFootnotes();
    // Discard the probe's shaped lines after this column. The painter can use
    // the same lines measured here, including exact metrics and trailing breaks.
    final plannedLines = planUnequalColumns
        ? <int, ({BrokenLine line, int nextOffset})>{}
        : null;

    final hasTrailingEmptyLine = text.endsWith('\n') || text.endsWith('\r');
    int? planColumn(_Flow currentFlow, int offset, int lineNumber) {
      final breaker = wrapBreaker!;
      ({List<int> offsets, bool complete}) scan(
        int start,
        double width,
        double capacity, {
        required bool lookahead,
        int? maxLines,
      }) {
        final ends = <int>[];
        var height = 0.0;
        var lineStart = start;
        while (true) {
          final first = lineNumber == 0 && lineStart == 0;
          final candidate = breaker.breakNext(
            start: lineStart,
            maxWidth: first ? firstWidth(width) : width,
            lookahead: lookahead,
          );
          height += heightOfLine(candidate.line);
          if (height > capacity) return (offsets: ends, complete: false);
          if (!lookahead) plannedLines![lineStart] = candidate;
          ends.add(candidate.nextOffset);
          if (candidate.nextOffset == lineStart ||
              candidate.nextOffset == text.length && !hasTrailingEmptyLine) {
            return (offsets: ends, complete: true);
          }
          if (ends.length == maxLines) return (offsets: ends, complete: false);
          lineStart = candidate.nextOffset;
        }
      }

      plannedLines!.clear();
      final here = scan(
        offset,
        maxWidth,
        bodyBottom(idx) - cursorY,
        lookahead: false,
      );
      if (here.complete || here.offsets.isEmpty) return null;

      final nextIndex =
          (currentFlow.columnIndex + 1) % section.resolvedColumnCount;
      final nextWidth = usableWidth(section.columnWidthAt(nextIndex));
      final capacity = nextIndex != 0
          ? bodyBottom(idx) - currentFlow.columnTop
          : bodyBottom(idx + 1) -
                currentFlow.headerBodyTop(idx + 1, firstInSection: false);
      if (capacity <= 0) return null;
      final canMoveWhole =
          lineNumber == 0 &&
          y > currentFlow.columnTop &&
          cursorY > currentFlow.columnTop;
      if (canMoveWhole &&
          paragraph.properties.keepTogether &&
          scan(offset, nextWidth, capacity, lookahead: true).complete) {
        return offset;
      }
      if (!widowControl) return null;

      // A wide destination can absorb several short lines into one. Work
      // backwards from the last fitting line until the tail forms two lines
      // at its destination. Leave at least two lines in this column too.
      for (var index = here.offsets.length - 1; index >= 1; index--) {
        final end = here.offsets[index];
        final tail = scan(
          end,
          nextWidth,
          capacity,
          lookahead: true,
          maxLines: 2,
        );
        if (tail.offsets.length == 2) {
          return index == here.offsets.length - 1 ? null : end;
        }
        if (!tail.complete) break;
      }
      if (!canMoveWhole) return null;
      final beginning = scan(
        offset,
        nextWidth,
        capacity,
        lookahead: true,
        maxLines: here.offsets.length == 1 ? 2 : null,
      );
      return beginning.complete ||
              here.offsets.length == 1 && beginning.offsets.length >= 2
          ? offset
          : null;
    }

    var lineStart = current.length;
    var paraTop = cursorY;
    var isFirstFragment = columnContinuation == null;
    final trackColumnFragments =
        splitsAcrossFlow ||
        followsColumnWidth ||
        flow != null && _hasColumnBalancing(section);
    final shade = paragraph.properties.shadingFill;
    final border = paragraph.properties.borderColor;

    void finishFragment() {
      if (dropWidth > 0 && current.length > lineStart && isFirstFragment) {
        final LaidOutLine first = current[lineStart];
        first.x += dropWidth;
        for (
          int i = lineStart + 1;
          i < current.length && i < lineStart + dropLines;
          i++
        ) {
          current[i].x += dropWidth * 0.35;
        }
        currentFrames.add(
          LaidOutBox(
            x: lineOrigin,
            y: first.y,
            width: dropWidth,
            height: lineHeight * dropLines,
            fillColor: '',
            strokeColor: '',
            kind: LaidOutBoxKind.frame,
            paragraphIndex: paragraphIndex,
          ),
        );
      }
      if ((shade != null && shade.isNotEmpty) ||
          (border != null && border.isNotEmpty)) {
        currentFrames.add(
          LaidOutBox(
            x: lineOrigin,
            y: paraTop,
            width: maxWidth,
            height: math.max(lineHeight, cursorY - paraTop),
            fillColor: shade,
            strokeColor: border ?? '',
            kind: LaidOutBoxKind.paragraphShade,
            paragraphIndex: paragraphIndex,
          ),
        );
      }
    }

    var lineNumber = columnContinuation?.line ?? 0;
    var segmentStartLine = lineNumber;
    var wrappedOffset = columnContinuation?.offset ?? 0;
    final lineAnchors = linePictures;
    var nextLineAnchor = 0;
    if (lineAnchors != null && columnContinuation != null) {
      final start = wrapBreaker == null
          ? broken[lineNumber].logicalStart
          : wrappedOffset;
      while (nextLineAnchor < lineAnchors.length) {
        final anchor = lineAnchors[nextLineAnchor];
        if (anchor.offset >= start && anchor.breaks >= nextFlowBreak) break;
        nextLineAnchor++;
      }
    }
    List<LaidOutBox> tentativePictures = const [];
    (int, int)? pictureColumn;
    bool fragmentEndsWithBlankLine() {
      if (fragmentStart == fragmentEnd) {
        // Consecutive and trailing column breaks leave an editable blank
        // fragment, as they do when exchanged as ODT paragraphs.
        final anchor = lineAnchors?.elementAtOrNull(nextLineAnchor);
        return (nextFlowBreak > 0 &&
                flowBreaks[nextFlowBreak - 1].type == WmlBreakType.column) ||
            (anchor?.offset == fragmentStart &&
                anchor?.breaks == nextFlowBreak);
      }
      if (fragmentEnd == text.length) return hasTrailingEmptyLine;
      if (flowBreaks[nextFlowBreak].type != WmlBreakType.column) return false;
      final last = text.codeUnitAt(fragmentEnd - 1);
      return last == 0x0A || last == 0x0D;
    }

    var wrappedFinalEmptyLine = fragmentEndsWithBlankLine();
    var columnBreakOffset = planUnequalColumns
        ? planColumn(flow, wrappedOffset, lineNumber)
        : null;
    ({double x, double scale, double width}) horizontalLine(
      BrokenLine line,
      double left,
      double width,
    ) {
      final scale = fitText && line.width > width ? width / line.width : 1.0;
      final fittedWidth = line.width * scale;
      final x =
          left +
          switch (paragraph.properties.justification) {
            WmlJustification.center => (width - fittedWidth) / 2,
            WmlJustification.right => width - fittedWidth,
            _ => 0.0,
          };
      return (x: x, scale: scale, width: fittedWidth);
    }

    List<LaidOutGlyph> placeGlyphs(
      BrokenLine line,
      double x,
      double scale,
      double baseline,
    ) {
      var gx = x;
      final List<LaidOutGlyph> glyphs = <LaidOutGlyph>[];
      // Mark attachment can replace a shaped glyph object. Track display
      // offsets by source ownership rather than that transient identity.
      final displayOffsets = <int, int>{};
      for (final ShapedGlyph g in line.glyphs) {
        final WmlRunProps props = propsAt(sourceStyleOffset(g));
        final double baseSize = props.fontSizePoints;
        final sourceRun = runIndex.at(g.logicalIndex);
        final comments = sourceRun?.commentIds;
        final display = g.isDiscretionaryHyphen
            ? null
            : displayLabels?[g.logicalIndex];
        final double size =
            baseSize * props.vertAlign.fontScale * (display?.scale ?? 1);
        glyphs.add(
          LaidOutGlyph(
            glyph: g,
            // The visible break has separate source ownership.
            displayText: g.isDiscretionaryHyphen ? '-' : display?.text,
            displayOffset: displayOffsets[g.logicalIndex] ?? 0,
            sourceEnd: g.isDiscretionaryHyphen
                ? g.logicalIndex + (g.sourceLength ?? 0)
                : display?.end,
            actualText: g.isDiscretionaryHyphen
                ? (g.sourceLength == 0 ? '' : '\u00ad')
                : display != null && !display.note
                ? text.substring(g.logicalIndex, display.end)
                : null,
            x: gx + g.paintDx * scale,
            y: baseline + props.baselineShift - g.paintDy,
            color: props.color,
            fontSize: size,
            bold: props.bold,
            underline: props.underline,
            italic: props.italic,
            kerning:
                (props.kerningHalfPoints ?? 0) > 0 &&
                size * 2 >= props.kerningHalfPoints!,
            strike: props.strike,
            highlight: WmlHighlight.toRgb(props.highlight) ?? props.highlight,
            fontFamily: OfficeTypeface.familyForRun(
              props,
              g.codePoint == 0 && display == null
                  ? _sourceCodePoint(text, g.logicalIndex)
                  : g.codePoint,
            ),
            vertAlign: props.vertAlign,
            positionHalfPoints: props.positionHalfPoints,
            hyperlink: runIndex.linkAt(g.logicalIndex, sourceRun),
            commentIds: comments == null || comments.isEmpty
                ? null
                : List<int>.of(comments),
            advance: g.advance * scale,
            paintDx: g.paintDx * scale,
            paintDy: g.paintDy,
          ).._baselineShift = props.baselineShift,
        );
        if (display != null) {
          displayOffsets[g.logicalIndex] =
              (displayOffsets[g.logicalIndex] ?? 0) +
              (g.codePoint > 0xffff ? 2 : 1);
        }
        gx += g.advance * scale;
      }
      return glyphs;
    }

    late final trailsLeft =
        paragraph.properties.rightToLeft == true ||
        (paragraph.properties.bidiBaseLevel ?? Uax9Bidi.paragraphLevel(text)) ==
            1;

    List<LaidOutGlyph> placeTrailingGlyphs(
      BrokenLine line,
      List<LaidOutGlyph> painted,
      double x,
      double scale,
      double baseline,
    ) {
      if (line.trailingGlyphs.isEmpty) {
        return const <LaidOutGlyph>[];
      }
      double startX = x;
      if (trailsLeft) {
        for (final glyph in painted) {
          startX = math.min(startX, glyph.x);
        }
        for (final glyph in line.trailingGlyphs) {
          startX -= glyph.advance * scale;
        }
      } else {
        for (final glyph in painted) {
          startX = math.max(startX, glyph.x + glyph.advance);
        }
      }
      return placeGlyphs(
        BrokenLine(
          glyphs: trailsLeft
              ? line.trailingGlyphs.reversed.toList()
              : line.trailingGlyphs,
          width: 0,
          logicalStart: 0,
          logicalEnd: 0,
          justificationRatio: 0,
        ),
        startX,
        scale,
        baseline,
      );
    }

    LaidOutLine provisionalAnchorLine(BrokenLine line, _WrapBand band) {
      final geometry = horizontalLine(line, band.left, band.width);
      final painted = placeGlyphs(line, geometry.x, geometry.scale, 0);
      return LaidOutLine(
        glyphs: painted,
        trailingGlyphs: placeTrailingGlyphs(
          line,
          painted,
          geometry.x,
          geometry.scale,
          0,
        ),
        trailsLeft: trailsLeft,
        x: geometry.x,
        y: band.y,
        width: geometry.width,
        height: 0,
        pageIndex: 0,
        justification: paragraph.properties.justification,
        paragraphIndex: paragraphIndex,
        justificationRatio: line.justificationRatio,
      )..applyJustification(targetWidth: band.width);
    }

    final bool paraRtl =
        paragraph.properties.rightToLeft == true ||
        paragraph.properties.bidiBaseLevel == 1;
    var wrapStart = current.length;
    double paragraphAnchorY(double lineY) =>
        current.length > wrapStart ? current[wrapStart].y : lineY;

    bool canReachEarlierLine(OfficeVisual picture) {
      final adjust = picture.picture;
      if (!_wrapsPicture(picture) && adjust.wrap != PictureWrap.topAndBottom) {
        return false;
      }
      if (adjust.verticalReference != PictureVerticalReference.line ||
          adjust.rotationDeg != 0) {
        return true;
      }
      final offset =
          adjust.verticalAlignment?.offsetFromLineTop(picture.height) ??
          picture.offsetY;
      return offset < adjust.wrapDistT;
    }

    final trackWrapOffsets =
        !fitText &&
        dropWidth == 0 &&
        lineAnchors?.any((anchor) => canReachEarlierLine(anchor.picture)) ==
            true;
    final wrapOffsets = trackWrapOffsets ? <int>[] : null;
    Map<LaidOutLine, List<int>>? attachedPictureIndices;
    Set<LaidOutLine>? protectedWrapLines;

    void startWrapFragment() {
      wrapStart = current.length;
      wrapOffsets?.clear();
      attachedPictureIndices?.clear();
      protectedWrapLines?.clear();
    }

    ({double leading, double ascent}) lineBaseline(BrokenLine line) {
      final pictureAscent =
          paragraph.properties.lineSpacingRule == WmlLineSpacingRule.exact
          ? 0.0
          : pictureHeightOn(line);
      final ascent = math.max(textAscentOn(line), pictureAscent);
      // Word places fixed-spacing text at 80% of the line box, independent
      // of the face's descender or the run's point size.
      final leading = switch (paragraph.properties.lineSpacingRule) {
        WmlLineSpacingRule.exact => lineHeight * 0.8 - ascent,
        WmlLineSpacingRule.atLeast =>
          textHeightOfLine(line) - metricsOn(line).height,
        WmlLineSpacingRule.auto => 0.0,
      };
      return (leading: leading, ascent: ascent);
    }

    double wrapLeft(bool first) =>
        lineOrigin + textLeft + (first ? firstLineShift : 0);

    _WrapBand earlierWrapBand({
      required bool first,
      required double y,
      required double height,
    }) => _frameWrapBand(
      currentFrames,
      left: wrapLeft(first),
      width: first ? firstLineWidth : maxWidth,
      y: y,
      height: height,
      rightToLeft: paragraph.properties.bidiBaseLevel == 1,
    );

    bool isReplayBoundary(LaidOutLine line) =>
        line.glyphs.isEmpty ||
        line.overlayText != null ||
        line.tocTargetParagraph != null ||
        line.tocLeader ||
        protectedWrapLines?.contains(line) == true;

    int? rebreakEarlierLines(int first, int stop) {
      final offsets = wrapOffsets;
      final breaker = wrapBreaker;
      if (offsets == null || breaker == null) return null;

      final proposals =
          <({BrokenLine line, _WrapBand band, double height, int start})>[];
      var offset = offsets[first - wrapStart];
      final end = offsets[stop - wrapStart];
      final paragraphStart = current[first].isParagraphStart;
      var y = current[first].y;
      final stopY = current[stop].y;
      // Preserve the text range and vertical extent before the next row that
      // must stay in place, whether it owns this picture or another object.
      bool containsBand(_WrapBand actual, _WrapBand chosen) =>
          actual.y == chosen.y &&
          actual.left <= chosen.left + 0.001 &&
          actual.left + actual.width >= chosen.left + chosen.width - 0.001;

      while (offset < end && y < stopY) {
        final isFirst = paragraphStart && proposals.isEmpty;
        _WrapBand bandAt(double height) =>
            earlierWrapBand(first: isFirst, y: y, height: height);
        final sample = current[math.min(first + proposals.length, stop - 1)];
        var band = bandAt(sample.height);
        if (band.y != y) return null;
        var candidate = breaker.breakNext(start: offset, maxWidth: band.width);
        var height = heightOfLine(candidate.line);
        if (height != sample.height) {
          final measured = bandAt(height);
          if (!containsBand(measured, band)) {
            if (measured.y != y) return null;
            band = measured;
            candidate = breaker.breakNext(start: offset, maxWidth: band.width);
            height = heightOfLine(candidate.line);
            if (!containsBand(bandAt(height), band)) return null;
          }
        }
        if (candidate.nextOffset <= offset ||
            candidate.nextOffset > end ||
            candidate.line.glyphs.isEmpty ||
            candidate.line.width > band.width + 0.001 ||
            !height.isFinite ||
            height <= 0) {
          return null;
        }
        proposals.add((
          line: candidate.line,
          band: band,
          height: height,
          start: offset,
        ));
        offset = candidate.nextOffset;
        y += height;
        if (y > stopY + 0.001) return null;
      }
      if (offset != end || (y - stopY).abs() > 0.001) return null;

      final replacement = <LaidOutLine>[];
      for (final (index, proposal) in proposals.indexed) {
        final line = proposal.line;
        final band = proposal.band;
        final geometry = horizontalLine(line, band.left, band.width);
        final baseline = lineBaseline(line);
        final replacementY = band.y + baseline.leading + baseline.ascent;
        final painted = placeGlyphs(
          line,
          geometry.x,
          geometry.scale,
          replacementY,
        );
        replacement.add(
          LaidOutLine(
            glyphs: painted,
            trailingGlyphs: placeTrailingGlyphs(
              line,
              painted,
              geometry.x,
              geometry.scale,
              replacementY,
            ),
            trailsLeft: trailsLeft,
            x: geometry.x,
            y: band.y,
            width: geometry.width,
            height: proposal.height,
            pageIndex: idx,
            justification: paragraph.properties.justification,
            paragraphIndex: paragraphIndex,
            listLabel: listLabel,
            listMarkerX: listLabel == null
                ? 0
                : paraRtl
                ? band.left + band.width + 2
                : band.left - markerSlot,
            isParagraphStart: paragraphStart && index == 0,
            sourceText: sourceText ?? text,
            sourceParagraph: paragraph,
            justificationRatio: line.justificationRatio,
            boxX: band.left,
            boxWidth: band.width,
          )..applyJustification(targetWidth: band.width),
        );
      }
      current.replaceRange(first, stop, replacement);
      offsets.replaceRange(
        first - wrapStart,
        stop - wrapStart,
        proposals.map((proposal) => proposal.start),
      );
      lineNumber += replacement.length - (stop - first);
      return first + replacement.length;
    }

    void wrapEarlierLines(double top) {
      var first = current.length - 1;
      while (first > wrapStart &&
          current[first - 1].y + current[first - 1].height > top) {
        first--;
      }
      double? committedBottom;
      bool exclusionReachesPlacedText(int index) {
        final box = currentFrames[index];
        if (!_excludesWordText(box)) return false;
        // Exclusions that reach already placed text need a second check,
        // including where text was placed in an earlier column.
        committedBottom ??= current.fold<double>(
          current.last.y + current.last.height,
          (bottom, line) => math.max(bottom, line.y + line.height),
        );
        return _wrapExclusionTop(box) < committedBottom! - 0.001;
      }

      bool canMoveExclusion(
        LaidOutBox shifted,
        LaidOutLine owner,
        _WrapBand ownerBand,
      ) {
        final picture = shifted.visual!.picture;
        final needsFullWidth =
            _floatingPictureTopBottom(shifted) ||
            picture.wrapSide == PictureWrapSide.largest;
        final boxes = [shifted];
        final top = _wrapExclusionTop(shifted);
        final bottom =
            shifted.y +
            (shifted._wrapGeometry?.bottom ?? shifted.height) +
            picture.wrapDistB;
        for (final (index, row) in current.indexed) {
          if (row.glyphs.isEmpty ||
              row.y + row.height <= top + 0.001 ||
              row.y >= bottom - 0.001) {
            continue;
          }
          // List markers can occupy space outside the row's text area.
          if (row.isParagraphStart && row.listLabel != null) return false;
          final left = identical(row, owner)
              ? ownerBand.left
              : row.boxWidth > 0
              ? row.boxX
              : row.x;
          final width = identical(row, owner)
              ? ownerBand.width
              : row.boxWidth > 0
              ? row.boxWidth
              : row.width;
          if (width <= 0) continue;
          _WrapInterval? unwrappedArea;
          if (needsFullWidth) {
            // Top and Bottom clears the whole area. Largest Side also uses
            // the unwrapped width when deciding which side is available.
            // This fragment is the one whose original width is known.
            if (index < wrapStart) return false;
            final first = row.isParagraphStart;
            final left = wrapLeft(first);
            unwrappedArea = (
              left: left,
              right: left + (first ? firstLineWidth : maxWidth),
            );
          }
          final clear = _frameWrapBand(
            boxes,
            left: left,
            width: width,
            y: row.y,
            height: row.height,
            rightToLeft: false,
            minimumWidth: width,
            enforceWrapSide: true,
            unwrappedArea: unwrappedArea,
          );
          if (clear.y != row.y ||
              (clear.left - left).abs() > 0.001 ||
              clear.width < width - 0.001) {
            return false;
          }
        }
        return true;
      }

      void moveEarlierLine(
        LaidOutLine line,
        _WrapBand band,
        List<int>? attached, {
        bool checkPlacedText = false,
      }) {
        final dx = line._xInWrapBand(band) - line.x;
        if (attached != null && dx != 0) {
          final replacements = <(int, LaidOutBox)>[];
          for (final index in attached) {
            final box = currentFrames[index];
            if (!box.isParagraphAnchoredPicture) continue;
            final shifted = _paragraphPictureBox(
              box.visual!,
              flow!,
              line.y,
              paragraphY: paragraphAnchorY(line.y),
              indent: indent,
              characterX: box.pictureHorizontalOffsetOrigin! + dx,
            );
            if (checkPlacedText &&
                exclusionReachesPlacedText(index) &&
                !canMoveExclusion(shifted, line, band)) {
              return;
            }
            replacements.add((index, shifted));
          }
          for (final (index, box) in replacements) {
            currentFrames[index] = box;
          }
          for (final index in attached) {
            final box = currentFrames[index];
            if (!box.isParagraphAnchoredPicture) box.x += dx;
          }
        }
        line._moveToWrapBand(band, rightToLeft: paraRtl);
      }

      _WrapBand bandFor(LaidOutLine line) => earlierWrapBand(
        first: line.isParagraphStart,
        y: line.y,
        height: line.height,
      );

      List<LaidOutLine>? deferred;
      var replayStart = first;
      var triedRebreak = false;
      for (var i = first; i < current.length - 1; i++) {
        final earlier = current[i];
        final boundary = wrapOffsets != null && isReplayBoundary(earlier);
        if (boundary) {
          replayStart = i + 1;
          triedRebreak = false;
        }
        final attached = attachedPictureIndices?[earlier];
        if (earlier.glyphs.isEmpty) continue;
        if (attached?.any(exclusionReachesPlacedText) == true) {
          (deferred ??= []).add(earlier);
          continue;
        }
        final band = bandFor(earlier);
        if (band.y != earlier.y) continue;
        if (band.width < earlier.width) {
          if (wrapOffsets != null && !boundary && !triedRebreak) {
            triedRebreak = true;
            var stop = i + 1;
            while (stop < current.length - 1 &&
                !isReplayBoundary(current[stop])) {
              stop++;
            }
            final next = rebreakEarlierLines(replayStart, stop);
            if (next != null) {
              i = next - 1;
              replayStart = next;
            }
          }
        } else if (band.left != earlier.boxX ||
            band.width != earlier.boxWidth) {
          moveEarlierLine(earlier, band, attached);
        }
      }

      // Other rows have already wrapped around the new picture. Use their
      // resulting text areas to check the proposed exclusion before moving it.
      if (deferred != null) {
        for (final earlier in deferred) {
          final band = bandFor(earlier);
          if (band.y == earlier.y &&
              band.width >= earlier.width &&
              (band.left != earlier.boxX || band.width != earlier.boxWidth)) {
            moveEarlierLine(
              earlier,
              band,
              attachedPictureIndices?[earlier],
              checkPlacedText: true,
            );
          }
        }
      }
    }

    while (wrapBreaker == null
        ? lineNumber < broken.length
        : wrappedOffset < text.length ||
              lineNumber == 0 ||
              wrappedFinalEmptyLine ||
              nextFlowBreak < breakCount) {
      while (wrapBreaker != null &&
          !wrappedFinalEmptyLine &&
          nextFlowBreak < breakCount &&
          wrappedOffset == fragmentEnd) {
        if (current.length > lineStart) finishFragment();
        final authoredBreak = flowBreaks[nextFlowBreak++];
        if (authoredBreak.type == WmlBreakType.column) {
          flow!.nextColumn(authored: true);
        } else {
          flow!.flushPage();
        }
        updateColumnWidth();
        idx = flow.pageIndex;
        lineOrigin = flow.originX;
        cursorY = paraTop = flow.y;
        lineStart = current.length;
        startWrapFragment();
        isFirstFragment = false;
        segmentStartLine = lineNumber;
        fragmentStart = wrappedOffset;
        fragmentEnd = nextFlowBreak < breakCount
            ? flowBreaks[nextFlowBreak].offset
            : text.length;
        wrapBreaker = prepareFragment(fragmentStart, fragmentEnd);
        wrappedFinalEmptyLine = fragmentEndsWithBlankLine();
      }
      if (wrappedOffset == fragmentEnd) wrappedFinalEmptyLine = false;
      var line = wrapBreaker == null
          ? broken[lineNumber]
          : BrokenLine(
              glyphs: const [],
              width: 0,
              logicalStart: 0,
              logicalEnd: 0,
              justificationRatio: 0,
            );
      var nextOffset = wrappedOffset;
      var lineLeft = lineOrigin + textLeft;
      var lineWidth = lineNumber == 0 ? firstLineWidth : maxWidth;
      void rebreakLine() {
        // A float belongs to the paragraph's first painted line. Try it in
        // the candidate column, then commit it only when that line fits.
        if (lineNumber == 0 && anchoredPictures != null) {
          final column = (idx, flow!.columnIndex);
          if (pictureColumn != column) {
            pictureColumn = column;
            tentativePictures = [
              for (final picture in anchoredPictures)
                _paragraphPictureBox(picture, flow, cursorY, indent: indent),
            ];
          }
        }
        final breaker = wrapBreaker;
        if (breaker == null) return;
        final shift = lineNumber == 0 ? firstLineShift : 0.0;
        final available = lineNumber == 0 ? firstLineWidth : maxWidth;
        final rtl = paragraph.properties.bidiBaseLevel == 1;
        final left = lineOrigin + textLeft + shift;
        final wrapBoxes =
            cellWrapBoxes ??
            (tentativePictures.isEmpty
                ? currentFrames
                : [...currentFrames, ...tentativePictures]);
        var band = (left: left, width: available, y: cursorY);
        ({BrokenLine line, int nextOffset}) candidate;
        if (wrapsFrames && wrapBoxes.isNotEmpty) {
          var height = lineHeight;
          _WrapBand bandAt(double minimumWidth) => _frameWrapBand(
            wrapBoxes,
            left: left,
            width: available,
            y: cursorY,
            height: height,
            rightToLeft: rtl,
            minimumWidth: minimumWidth,
          );

          band = bandAt(12);
          candidate = breaker.breakNext(
            start: wrappedOffset,
            maxWidth: band.width,
          );
          while (true) {
            // Clear the frame when a word cannot fit beside it.
            if (candidate.line.width > band.width + 0.001 &&
                band.width < available) {
              band = bandAt(candidate.line.width.clamp(12.0, available));
              candidate = breaker.breakNext(
                start: wrappedOffset,
                maxWidth: band.width,
              );
            }
            // Large runs and inline pictures can extend past the nominal row
            // and into a float. Use the actual height to find a clear band.
            final measuredHeight = heightOfLine(candidate.line);
            if (!(measuredHeight > height)) break;
            height = measuredHeight;
            final measuredBand = bandAt(12);
            if (measuredBand.width != band.width) {
              candidate = breaker.breakNext(
                start: wrappedOffset,
                maxWidth: measuredBand.width,
              );
            }
            band = measuredBand;
          }
        } else {
          candidate =
              plannedLines?.remove(wrappedOffset) ??
              breaker.breakNext(start: wrappedOffset, maxWidth: available);
        }
        // A picture can wrap its own line if the adjusted line still
        // contains the anchor and the resulting picture leaves its band free.
        if (flow != null &&
            lineAnchors != null &&
            nextLineAnchor < lineAnchors.length) {
          bool containsAnchor(int end, int offset) =>
              offset < end ||
              (offset == end && end == fragmentEnd && !wrappedFinalEmptyLine);
          List<({int offset, int breaks, OfficeVisual picture})>? candidates;
          var hasCharacterPosition = false;
          for (var i = nextLineAnchor; i < lineAnchors.length; i++) {
            final anchor = lineAnchors[i];
            if (anchor.breaks > nextFlowBreak ||
                !containsAnchor(candidate.nextOffset, anchor.offset)) {
              break;
            }
            if (_wrapsPicture(anchor.picture)) {
              (candidates ??= []).add(anchor);
              hasCharacterPosition |=
                  anchor.picture.picture.horizontalReference ==
                  PictureHorizontalReference.character;
            }
          }
          if (candidates case final ownAnchors?) {
            _WrapBand bandAroundAnchors(BrokenLine line, _WrapBand placement) {
              LaidOutLine? provisional;
              final pictures = [
                ...wrapBoxes,
                for (final anchor in ownAnchors)
                  _paragraphPictureBox(
                    anchor.picture,
                    flow,
                    placement.y,
                    paragraphY: paragraphAnchorY(placement.y),
                    indent: indent,
                    characterX:
                        anchor.picture.picture.horizontalReference ==
                            PictureHorizontalReference.character
                        ? _pictureAnchorX(
                            provisional ??= provisionalAnchorLine(
                              line,
                              placement,
                            ),
                            anchor.offset,
                          )
                        : null,
                  ),
              ];
              return _frameWrapBand(
                pictures,
                left: left,
                width: available,
                y: placement.y,
                height: heightOfLine(line),
                rightToLeft: rtl,
              );
            }

            final narrowed = bandAroundAnchors(candidate.line, band);
            if (narrowed.y == band.y &&
                (narrowed.left != band.left || narrowed.width < band.width)) {
              final wrapped = breaker.breakNext(
                start: wrappedOffset,
                maxWidth: narrowed.width,
              );
              if (containsAnchor(wrapped.nextOffset, ownAnchors.last.offset) &&
                  wrapped.line.width <= narrowed.width + 0.001 &&
                  heightOfLine(wrapped.line) <= heightOfLine(candidate.line)) {
                // Character-relative geometry can move during the rebreak.
                // Accept the line only if its chosen band is still clear.
                final resolved = hasCharacterPosition
                    ? bandAroundAnchors(wrapped.line, narrowed)
                    : narrowed;
                if (resolved.y == narrowed.y &&
                    resolved.left <= narrowed.left + 0.001 &&
                    resolved.left + resolved.width >=
                        narrowed.left + narrowed.width - 0.001) {
                  band = narrowed;
                  candidate = wrapped;
                }
              }
            }
          }
        }
        cursorY = band.y;
        lineLeft = band.left;
        lineWidth = band.width;
        line = candidate.line;
        nextOffset = candidate.nextOffset;
      }

      rebreakLine();
      var lineH = heightOfLine(line);
      if (flow != null &&
          canPlanBreaks &&
          widowControl &&
          (lineNumber > 0 || y > flow.columnTop) &&
          cursorY > flow.columnTop) {
        final remaining = broken.length - lineNumber;
        final placedOnColumn = lineNumber - segmentStartLine;
        if (remaining >= 2 &&
            (placedOnColumn == 0 || remaining == 2 && placedOnColumn >= 2)) {
          final capacity = nextCapacity(flow);
          var groupHeight = lineH + heightOfLine(broken[lineNumber + 1]);
          // Three lines cannot be split into two groups of at least two.
          if (placedOnColumn == 0 && remaining == 3) {
            final thirdHeight = heightOfLine(broken[lineNumber + 2]);
            if (groupHeight + thirdHeight <= capacity) {
              groupHeight += thirdHeight;
            }
          }
          if (cursorY + groupHeight > bodyBottom(idx) &&
              groupHeight <= capacity) {
            if (trackColumnFragments && current.length > lineStart) {
              finishFragment();
              isFirstFragment = false;
            }
            flow.nextColumn();
            cursorY = flow.y;
            idx = flow.pageIndex;
            lineOrigin = flow.originX;
            startWrapFragment();
            segmentStartLine = lineNumber;
            if (trackColumnFragments) {
              lineStart = current.length;
              paraTop = cursorY;
            }
          }
        }
      }
      var noteIds = reserveFootnotes ? notesOn(line) : const <int>[];
      double occupiedBottom() => _occupiedBodyBottom(
        _occupiedBodyBottom(cursorY + lineH, current, currentFrames),
        const [],
        tentativePictures,
      );

      while (allowBreak &&
          (wrappedOffset == columnBreakOffset ||
              cursorY + lineH > bodyBottom(idx) ||
              tentativePictures.any(
                (box) =>
                    _excludesWordText(box) &&
                    box.visual?.picture.hasFixedVerticalReference != true &&
                    box.y + box.height > bodyBottom(idx),
              ) ||
              (_minimumNotes(noteIds, section, idx) > 0 &&
                  occupiedBottom() + _minimumNotes(noteIds, section, idx) >
                      bodyBottom(idx)))) {
        if (current.isEmpty &&
            currentFrames.isEmpty &&
            _noteReserve(idx) == 0 &&
            (cursorY <=
                    (flow?.columnTop ?? section.margins.bodyTopInset) + 0.01 ||
                tentativePictures.isNotEmpty &&
                    flow!.y <= flow.columnTop + 0.01)) {
          if (_minimumNotes(noteIds, section, idx) > 0) {
            throw StateError(
              'A note reference and its first line cannot fit the page',
            );
          }
          break; // Retain the existing oversized-body-line behavior.
        }
        // A new note affects every column: move its marker to a new page when
        // reserving its first line would overlap earlier column content.
        final bool noteBreak = _minimumNotes(noteIds, section, idx) > 0;
        if (flow != null) {
          final decoratesSplitFragment =
              trackColumnFragments && current.length > lineStart;
          if (decoratesSplitFragment) finishFragment();
          flow.y = cursorY;
          if (noteBreak) {
            flow.flushPage();
          } else {
            flow.nextColumn();
          }
          updateColumnWidth();
          cursorY = flow.y;
          idx = flow.pageIndex;
          lineOrigin = flow.originX;
          startWrapFragment();
          if (trackColumnFragments) {
            lineStart = current.length;
            paraTop = cursorY;
            if (decoratesSplitFragment) isFirstFragment = false;
          }
        } else {
          pages.add(
            _makePage(
              section,
              idx,
              current,
              currentFrames,
              sectionIndex: pages.isEmpty ? 0 : pages.last.sectionIndex,
              firstInSection: false,
            ),
          );
          current.clear();
          currentFrames.clear();
          startWrapFragment();
          idx++;
          cursorY = section.margins.bodyTopInset;
        }
        segmentStartLine = lineNumber;
        columnBreakOffset = planUnequalColumns
            ? planColumn(flow, wrappedOffset, lineNumber)
            : null;
        rebreakLine();
        lineH = heightOfLine(line);
        if (reserveFootnotes) noteIds = notesOn(line);
      }
      if (noteIds.isNotEmpty) {
        _reserveNotes(noteIds, section, idx, occupiedBottom());
      }
      if (tentativePictures.isNotEmpty) {
        currentFrames.addAll(tentativePictures);
        tentativePictures = const [];
      }
      final x0 = wrapBreaker == null
          ? lineOrigin + textLeft + (lineNumber == 0 ? firstLineShift : 0)
          : lineLeft;
      final (x: x, scale: scale, width: fittedWidth) = horizontalLine(
        line,
        x0,
        lineWidth,
      );
      final (leading: baselineLeading, ascent: baselineAscent) = lineBaseline(
        line,
      );
      final baseline = cursorY + baselineLeading + baselineAscent;
      final glyphs = placeGlyphs(line, x, scale, baseline);
      final placedTrailingGlyphs = placeTrailingGlyphs(
        line,
        glyphs,
        x,
        scale,
        baseline,
      );
      final double markerX = listLabel == null
          ? 0
          : (paraRtl ? lineLeft + lineWidth + 2 : lineLeft - markerSlot);
      final int? nextSourceLineStart = wrapBreaker == null
          ? (lineNumber + 1 < broken.length
                ? broken[lineNumber + 1].logicalStart
                : null)
          : (nextOffset < text.length || wrappedFinalEmptyLine
                ? nextOffset
                : null);
      final LaidOutLine laid = LaidOutLine(
        glyphs: glyphs,
        trailingGlyphs: placedTrailingGlyphs,
        trailsLeft: trailsLeft,
        x: x,
        y: cursorY,
        width: fittedWidth,
        horizontalScale: scale,
        height: lineH,
        pageIndex: idx,
        justification: paragraph.properties.justification,
        paragraphIndex: paragraphIndex,
        listLabel: listLabel,
        listMarkerX: markerX,
        isParagraphStart: lineNumber == 0,
        sourceText: sourceText ?? text,
        sourceParagraph: paragraph,
        emptyCaretOffset: glyphs.isEmpty ? line.logicalStart : null,
        sourceCaretEnd: nextSourceLineStart == null
            ? (nextFlowBreak < breakCount || movesMark
                  ? (fragmentEnd > 0 ? fragmentEnd - 1 : null)
                  : text.length)
            : nextSourceLineStart - 1,
        tocTargetParagraph: tocTargetParagraph,
        overlayText:
            (wrapBreaker == null
                ? lineNumber == broken.length - 1
                : nextOffset >= text.length)
            ? overlayText
            : null,
        tocLeader:
            tocLeader &&
            (wrapBreaker == null
                ? lineNumber == broken.length - 1
                : nextOffset >= text.length),
        justificationRatio: line.justificationRatio,
        boxX: wrapsFrames ? lineLeft : lineOrigin,
        boxWidth: wrapsFrames ? lineWidth : contentBox,
      );
      laid.applyJustification(targetWidth: lineWidth);
      if (lineNumber > 0 &&
          current.isEmpty &&
          flow != null &&
          flow.columnLimit == null &&
          _hasColumnBalancing(section)) {
        // The prepared breaker consumes UTF-16 source offsets, including
        // invisible controls and hard breaks. Equal widths reuse line indexes.
        flow.columnContinuation = (
          line: lineNumber,
          offset: wrappedOffset,
          nextBreak: nextFlowBreak,
          usesPreparedBreaks: wrapBreaker != null,
        );
      }
      if (wrapBreaker == null) {
        laid._baseline = (leading: baselineLeading, ascent: baselineAscent);
      }
      current.add(laid);
      wrapOffsets?.add(wrappedOffset);
      if (wrapOffsets != null && noteIds.isNotEmpty) {
        (protectedWrapLines ??= {}).add(laid);
      }
      if (lineAnchors != null && nextLineAnchor < lineAnchors.length) {
        final isLastLine = wrapBreaker == null
            ? lineNumber + 1 == broken.length
            : nextOffset == fragmentEnd && !wrappedFinalEmptyLine;
        final end = wrapBreaker != null
            ? nextOffset
            : isLastLine
            ? text.length
            : broken[lineNumber + 1].logicalStart;
        // A zero-width anchor at a soft-wrap boundary follows the next line.
        // On an authored break, the source run's order decides which side owns it.
        var wrapTop = double.infinity;
        while (nextLineAnchor < lineAnchors.length) {
          final anchor = lineAnchors[nextLineAnchor];
          if (anchor.breaks > nextFlowBreak ||
              anchor.offset > end ||
              (anchor.offset == end && !isLastLine)) {
            break;
          }
          if (wrapOffsets != null) {
            (protectedWrapLines ??= {}).add(laid);
          }
          final adjustment = anchor.picture.picture;
          final fromCharacter =
              adjustment.horizontalReference ==
              PictureHorizontalReference.character;
          if (fromCharacter) {
            ((attachedPictureIndices ??= {})[laid] ??= []).add(
              currentFrames.length,
            );
          }
          final box = _paragraphPictureBox(
            anchor.picture,
            flow!,
            cursorY,
            paragraphY: paragraphAnchorY(cursorY),
            indent: indent,
            characterX: fromCharacter
                ? _pictureAnchorX(laid, anchor.offset)
                : null,
          );
          currentFrames.add(box);
          if (_excludesWordText(box)) {
            wrapTop = math.min(wrapTop, _wrapExclusionTop(box));
          }
          nextLineAnchor++;
        }
        if (wrapTop < laid.y) wrapEarlierLines(wrapTop);
      }
      if (inlinePictures != null) {
        for (final LaidOutGlyph placed in laid.glyphs) {
          final OfficeVisual? picture =
              inlinePictures[placed.glyph.logicalIndex];
          if (picture == null) continue;
          if (wrapOffsets != null) {
            (protectedWrapLines ??= {}).add(laid);
          }
          if (lineAnchors != null && wrapsFrames) {
            ((attachedPictureIndices ??= {})[laid] ??= []).add(
              currentFrames.length,
            );
          }
          final footprint = inlineFootprint(picture);
          final scale = footprint.width > lineWidth
              ? lineWidth / footprint.width
              : 1.0;
          currentFrames.add(
            _visualBox(
              picture,
              placed.x + (footprint.width - picture.width) * scale / 2,
              baseline - (footprint.height + picture.height) * scale / 2,
              picture.width * scale,
              picture.height * scale,
            ),
          );
        }
      }
      cursorY += lineH;
      lineNumber++;
      wrappedOffset = nextOffset;
    }
    finishFragment();
    if (trailingPageBreak) {
      return _layoutAfterTrailingPageBreak(paragraph, flow!, paragraphIndex);
    }
    return (y: cursorY + paragraph.properties.spacingAfter, pageIndex: idx);
  }

  ({double y, int pageIndex}) _layoutToc(
    WmlToc toc,
    WmlSection section,
    List<LaidOutPage> pages,
    List<LaidOutLine> current,
    List<LaidOutBox> currentFrames,
    int pageIndex,
    double y,
    int paragraphIndex, {
    _Flow? flow,
    double? originX,
    double? maxWidthOverride,
    bool allowBreak = true,
  }) {
    var cursorY = y;
    var idx = pageIndex;
    var para = paragraphIndex;
    final source = toc.sourcePresentation;
    if (source == null || source.paragraphs.any((p) => p.title)) {
      final title = _layoutParagraph(
        toc.titleParagraph,
        section,
        pages,
        current,
        currentFrames,
        idx,
        cursorY,
        para,
        sourceText: toc.titleParagraph.text,
        originX: originX ?? flow?.originX,
        maxWidthOverride: maxWidthOverride ?? flow?.colWidth,
        flow: flow,
        allowBreak: allowBreak,
      );
      cursorY = title.y;
      idx = title.pageIndex;
    }
    para++;
    final int itemCount = toc.itemParagraphs.length;
    for (int i = 0; i < itemCount; i++) {
      final WmlParagraph item = toc.itemParagraphs[i];
      final WmlTocEntry? entry = i < toc.entries.length ? toc.entries[i] : null;
      final target = entry?.headingParagraphIndex ?? -1;
      final int lineStart = current.length;
      final ({double y, int pageIndex}) laid = _layoutParagraph(
        item,
        section,
        pages,
        current,
        currentFrames,
        idx,
        cursorY,
        para,
        sourceText: item.text,
        originX: originX ?? flow?.originX,
        maxWidthOverride: maxWidthOverride ?? flow?.colWidth,
        flow: flow,
        allowBreak: allowBreak,
        tocTargetParagraph: target >= 0 ? target : null,
        overlayText: entry != null && toc.showsPageNumberForLevel(entry.level)
            ? '${entry.pageNumber}'
            : null,
        tocLeader: entry != null && toc.showsPageNumberForLevel(entry.level),
      );
      cursorY = laid.y;
      idx = laid.pageIndex;
      para++;
      final List<LaidOutLine> entryLines = lineStart <= current.length
          ? current.sublist(lineStart)
          : List<LaidOutLine>.from(current);
      if (entryLines.isNotEmpty && target >= 0) {
        final LaidOutLine first = entryLines.first;
        final LaidOutLine last = entryLines.last;
        currentFrames.add(
          LaidOutBox(
            x: first.boxX,
            y: first.y,
            width: first.boxWidth,
            height: (last.y + last.height) - first.y,
            strokeColor: '00000000',
            kind: LaidOutBoxKind.tocEntry,
            paragraphIndex: target,
          ),
        );
      }
    }
    return (y: cursorY + 8, pageIndex: idx);
  }

  ({double y, int pageIndex}) _layoutTable(
    WmlTable table,
    WmlSection section,
    List<LaidOutPage> pages,
    List<LaidOutLine> current,
    List<LaidOutBox> currentFrames,
    int pageIndex,
    double y,
    int paragraphIndex, {
    double? originX,
    double? maxWidthOverride,
    _Flow? flow,
    bool allowBreak = true,
    _ColumnTableContinuation? resume,
  }) {
    final cellMargin = table.properties.cellMargin;
    if (!cellMargin.isFinite || cellMargin < 0) {
      throw ArgumentError.value(
        cellMargin,
        'cellMargin',
        'Table cell margins must be finite and nonnegative.',
      );
    }
    final insets = table.properties.cellInsets;
    final previousInsets = _containedVerticalInsets;
    final nestedInsets = previousInsets + insets.vertical;
    if (!nestedInsets.isFinite) {
      throw ArgumentError.value(
        cellMargin,
        'cellMargin',
        'The combined table cell margins are not representable.',
      );
    }
    _containedVerticalInsets = nestedInsets;
    _containedTableDepth++;
    try {
      return _layoutTableContents(
        table,
        section,
        pages,
        current,
        currentFrames,
        pageIndex,
        y,
        paragraphIndex,
        originX: originX,
        maxWidthOverride: maxWidthOverride,
        insets: insets,
        flow: flow,
        allowBreak: allowBreak,
        resume: resume,
      );
    } finally {
      _containedTableDepth--;
      _containedVerticalInsets = previousInsets;
    }
  }

  static Set<int> _containedFootnoteIds(Iterable<WmlBlock> blocks) => {
    for (final paragraph in WordTree.paragraphs(blocks))
      for (final run in paragraph.inlines.whereType<WmlRun>())
        if (run.noteRefId != null && !run.noteRefEndnote) run.noteRefId!,
  };

  ({double y, int pageIndex}) _layoutTableContents(
    WmlTable table,
    WmlSection section,
    List<LaidOutPage> pages,
    List<LaidOutLine> current,
    List<LaidOutBox> currentFrames,
    int pageIndex,
    double y,
    int paragraphIndex, {
    double? originX,
    double? maxWidthOverride,
    required WmlTableCellInsets insets,
    _Flow? flow,
    bool allowBreak = true,
    _ColumnTableContinuation? resume,
  }) {
    final storyWidth = maxWidthOverride ?? section.contentWidth;
    // A row's lines and border grid can continue into a narrower column.
    // Use a single grid that fits all columns before shaping the first row.
    final availableWidth = flow != null && section.explicitColumns.isNotEmpty
        ? section.narrowestColumnWidth
        : storyWidth;
    final List<double> cols = _columnWidths(table, section, availableWidth);
    // Word tables occupy their row boxes in the surrounding story flow.
    // Keep the editor's spacing for tables authored without a DOCX source.
    // The surrounding blocks own their spacing in DOCX. Keep the table
    // position independent of whether it has been serialized yet.
    var cursorY = y;
    var idx = pageIndex;
    var para = paragraphIndex;
    final double tableWidth = cols.fold<double>(
      0,
      (double sum, double width) => sum + width,
    );
    if (!tableWidth.isFinite ||
        tableWidth <= 0 ||
        cols.any((width) => !width.isFinite || width <= 0)) {
      throw ArgumentError.value(
        cols,
        'table.grid',
        'Laid-out table columns must have finite positive widths.',
      );
    }
    final rtl = table.properties.rightToLeft;
    final indent = table.properties.leadingIndent;
    double offsetFor(double storyWidth) {
      final extraWidth = math.max(0.0, storyWidth - tableWidth);
      return switch (table.properties.alignment) {
        WmlJustification.center => extraWidth / 2,
        WmlJustification.right => extraWidth,
        WmlJustification.left when indent != null && indent.isFinite =>
          rtl ? extraWidth - indent : indent,
        _ => 0.0,
      };
    }

    var tableX = (originX ?? section.margins.left) + offsetFor(storyWidth);
    final areaFrames = <Iterable<LaidOutBox>>[];
    var tableFrameStart = currentFrames.length;
    List<LaidOutBox> copyFrames(Iterable<LaidOutBox> frames) => [
      for (final frame in frames)
        _noteBox(
          frame,
          0,
          0,
          double.negativeInfinity,
          double.infinity,
          isNoteContent: false,
          isRepeatedTableHeader: frame.isRepeatedTableHeader,
        ),
    ];
    if (resume?.fragment case final fragment?) {
      if (fragment.bottom > flow!.bottom + .01) {
        throw const _ColumnTrialOverflow();
      }
      current.addAll(fragment.lines);
      currentFrames.addAll(copyFrames(fragment.frames));
      cursorY = fragment.bottom;
    }
    var area = 0;
    var areaLineStart = 0;
    var areaFrameStart = 0;
    if (flow != null && flow.columnIndex > 0 && y <= flow.columnTop + .01) {
      areaLineStart = current.length;
      areaFrameStart = currentFrames.length;
    }

    bool areaHasContent() =>
        current.length > areaLineStart || currentFrames.length > areaFrameStart;
    double areaTop() => flow?.columnTop ?? _tablePageTop(section, idx);
    bool hasNextColumn() =>
        flow != null && flow.columnIndex + 1 < section.resolvedColumnCount;

    ({double y, int pageIndex, double x}) advanceArea({bool newPage = false}) {
      areaFrames.add(currentFrames.sublist(tableFrameStart));
      final previousPage = idx;
      if (newPage) {
        flow!.flushPage();
      } else {
        flow!.nextColumn();
      }
      idx = flow.pageIndex;
      if (idx != previousPage) {
        flow.y = flow.columnTop = math.max(
          flow.y,
          _bodyTopClearingLogo(section),
        );
      }
      cursorY = flow.y;
      tableX = flow.originX + offsetFor(flow.colWidth);
      area++;
      areaLineStart = current.length;
      areaFrameStart = currentFrames.length;
      tableFrameStart = areaFrameStart;
      return (y: cursorY, pageIndex: idx, x: tableX);
    }

    final borderCascade = WordTableBorderCascade(table);
    final bool adaptPadding =
        table.properties.preferredWidthPercent != null ||
        table.properties.usesImportedCellMargins;
    // Bound unusually large imported values to the available grid and page.
    // Keep at least one fifth of the narrowest column available for content.
    final maxHalfSpacing = math.max(
      0.0,
      math.min(
        cols.reduce(math.min) / 5,
        (_containedPhysicalSection ?? section).contentHeight / 10,
      ),
    );
    final capture = identical(table, _captureTallCells?.table)
        ? _captureTallCells
        : null;
    final rowBorderCascade = capture?.borderCascade ?? borderCascade;
    final mergeOrigins = capture == null
        ? _verticalMergeOrigins(table)
        : const <(int, int), _VerticalMergeOrigin>{};
    Set<int> hiddenCellsIn(int index) {
      if (capture != null) return capture.hiddenCells;
      if (mergeOrigins.isEmpty) return const {};
      return {
        for (final (col, cell) in table.rows[index].cells.indexed)
          if (cell.vMerge == WmlVMerge.cont &&
              mergeOrigins.containsKey((index, col)))
            col,
      };
    }

    final rowPadding = WordTableRowInsets(table, defaults: insets);
    WmlTableCellInsets rowInsetsOf(int index) =>
        capture?.rowInsets ?? rowPadding.at(index);
    Map<WmlCellEdge, WmlCellBorder> styleEdges(int row, int col) =>
        rowBorderCascade.at(capture?.sourceRow ?? row, col);
    _TableSpacing spacingOf(int index) {
      if (capture != null) return capture.spacing;
      final half = math.min(
        twipsToPoints(
          WordTable.cellSpacingTwips(
            table,
            row: table.rows[index],
          ).clamp(0, 32767),
        ),
        maxHalfSpacing,
      );
      return _TableSpacing(
        half: half,
        top: index == 0 ? half * 2 : half,
        bottom: index == table.rows.length - 1 ? half * 2 : half,
      );
    }

    // A balancing pass may reflow complete rows and repeated headers, but
    // must not invent cell continuations just to fit a shorter trial column.
    final balanceRows = allowBreak && flow?.columnLimit != null;
    final keepTableTogether =
        allowBreak && flow != null && WordTable.keepsTogether(table);
    final trackContinuation =
        flow?.trackContinuedTables == true && !keepTableTogether;
    // Any live vertical merge closes the boundary before its continuation.
    // Overlapping merges therefore keep their entire chain of rows together.
    final joinedRows =
        (balanceRows || trackContinuation) && mergeOrigins.isNotEmpty
        ? {
            for (final entry in mergeOrigins.entries)
              if (entry.key.$1 != entry.value.row) entry.key.$1,
          }
        : const <int>{};
    double areaBottom(int page) =>
        flow?.columnLimit ?? _bodyBottom(section, page);
    final headerCount = allowBreak ? WordTable.headerRowCount(table) : 0;
    final hasBody = headerCount > 0 && headerCount < table.rows.length;
    var headerTop = resume?.headerTop ?? cursorY;
    var headerArea = resume == null ? area : -1;
    var headerX = resume?.headerX ?? tableX;
    var headerLineStart = current.length;
    var headerFrameStart = currentFrames.length;
    var headerHeight = resume?.headerHeight ?? 0.0;
    var headerLines = resume?.headerLines ?? const <LaidOutLine>[];
    var headerFrames = resume?.headerFrames ?? const <LaidOutBox>[];

    final measuredRows = balanceRows
        ? flow?.trialTableRowHeights?.putIfAbsent(table, () => <int, double>{})
        : keepTableTogether
        ? <int, double>{}
        : null;
    double rowHeight(int index, {bool firstBlockOnly = false}) {
      final measure = firstBlockOnly ? null : measuredRows?[index];
      if (measure != null) return measure;
      final row = table.rows[index];
      final height = _measureTableRowHeightFrom(
        row,
        cols,
        section,
        nextBlock: List<int>.filled(row.cells.length, 0),
        insets: rowInsetsOf(index),
        rightToLeft: rtl,
        adaptPadding: adaptPadding,
        spacing: spacingOf(index),
        hiddenCells: hiddenCellsIn(index),
        firstBlockOnly: firstBlockOnly,
      );
      if (!firstBlockOnly) measuredRows?[index] = height;
      return height;
    }

    double rowGroupHeight(int firstRow, {double? firstHeight}) {
      var height = firstHeight ?? rowHeight(firstRow);
      for (var row = firstRow + 1; joinedRows.contains(row); row++) {
        height += rowHeight(row);
      }
      return height;
    }

    if (keepTableTogether) {
      final nextPage = idx + 1;
      final nextPageTop = flow.headerBodyTop(nextPage, firstInSection: false);
      final nextPageCapacity = _bodyBottom(section, nextPage) - nextPageTop;
      final nextColumnCapacity = hasNextColumn()
          ? flow.bottom - flow.columnTop
          : 0.0;
      final limit = math.max(
        flow.bottom - cursorY,
        math.max(nextPageCapacity, nextColumnCapacity),
      );
      var height = 0.0;
      for (
        var index = 0;
        index < table.rows.length && height <= limit;
        index++
      ) {
        height += rowHeight(index);
      }
      if (height <= limit) {
        final notes = <int>{};
        for (final (row, value) in table.rows.indexed) {
          final hidden = hiddenCellsIn(row);
          notes.addAll(
            _containedFootnoteIds([
              for (final (column, cell) in value.cells.indexed)
                if (!hidden.contains(column)) ...cell.blocks,
            ]),
          );
        }
        final minimum = _minimumNotes(notes, section, idx);
        final occupied = minimum == 0
            ? 0.0
            : _occupiedBodyBottom(0, current, currentFrames);
        final currentHeight = height + minimum;
        if ((cursorY + currentHeight > flow.bottom + .01 ||
                occupied + minimum > flow.bottom + .01) &&
            (flow.hasContent || _noteReserve(idx) > 0)) {
          if (hasNextColumn() &&
              currentHeight <= nextColumnCapacity + .01 &&
              occupied + minimum <= flow.bottom + .01) {
            advanceArea();
          } else if (height + _minimumNotes(notes, section, nextPage) <=
              nextPageCapacity + .01) {
            advanceArea(newPage: true);
          }
        }
        if (notes.isNotEmpty) {
          final occupiedBottom = _occupiedBodyBottom(
            cursorY + height,
            current,
            currentFrames,
          );
          if (occupiedBottom + _minimumNotes(notes, section, idx) <=
              _bodyBottom(section, idx)) {
            // Reserve below the complete table so the note does not push a
            // later row off the page.
            _reserveNotes(notes, section, idx, occupiedBottom);
          }
        }
      }
    }

    if (hasBody && resume == null) {
      var requiredHeight = balanceRows
          ? rowGroupHeight(headerCount)
          : rowHeight(
              headerCount,
              firstBlockOnly: !table.rows[headerCount].cantSplit,
            );
      for (var index = 0; index < headerCount; index++) {
        requiredHeight += rowHeight(index);
      }
      final nextPage = hasNextColumn() ? idx : idx + 1;
      final top = hasNextColumn()
          ? areaTop()
          : _tablePageTop(section, nextPage);
      if (balanceRows && areaTop() + requiredHeight > areaBottom(idx) + .01) {
        throw const _ColumnTrialOverflow();
      }
      if (cursorY + requiredHeight > areaBottom(idx) &&
          top + requiredHeight <= areaBottom(nextPage) &&
          (areaHasContent() || _noteReserve(idx) > 0)) {
        advanceArea();
      }
    }

    double repeatHeader(double top, double bodyHeight) {
      if (headerHeight <= 0 ||
          area <= headerArea ||
          areaHasContent() ||
          top + headerHeight + bodyHeight >
              areaBottom(idx) + (balanceRows ? .01 : 0)) {
        return top;
      }
      final dx = tableX - headerX;
      final dy = top - headerTop;
      for (final line in headerLines) {
        current.add(
          _noteLine(
            line,
            dx,
            dy,
            idx,
            line.sourceText,
            paragraphIndex: line.paragraphIndex,
            isRepeatedTableHeader: true,
          ),
        );
      }
      for (final frame in headerFrames) {
        currentFrames.add(
          _noteBox(
            frame,
            dx,
            dy,
            double.negativeInfinity,
            double.infinity,
            isNoteContent: false,
            isRepeatedTableHeader: true,
          ),
        );
      }
      return top + headerHeight;
    }

    void rememberContinuation(
      int row,
      int entryPage,
      int nextParagraph, {
      _SplitRowContinuation? splitPosition,
    }) {
      if (!trackContinuation || idx == entryPage || row < headerCount) {
        return;
      }
      var sawTable = false;
      var splitRow = false;
      for (final frame in pages.last.frames) {
        if (!identical(frame.table, table) || frame.isRepeatedTableHeader) {
          continue;
        }
        sawTable = true;
        if (frame.tableRow == row) splitRow = true;
      }
      if (!sawTable || (!splitRow && row == 0)) return;
      final resumeFlow = flow!;
      final continuedMerges = <WmlTableCell, _MergedCellOwner>{};
      if (joinedRows.contains(row) || splitRow) {
        if (!splitRow && resumeFlow.columnIndex != 0) return;
        final origins = {
          for (var col = 0; col < table.rows[row].cells.length; col++)
            if (mergeOrigins[(row, col)] case final origin?
                when origin.row < row || splitRow)
              (origin.row, origin.col): origin.cell,
        };
        // The owner may be several columns or pages back. Read its raw
        // metadata before the vertical merge pass compacts the cell boxes.
        captureOwners:
        for (final frames
            in origins.isEmpty ? const <Iterable<LaidOutBox>>[] : areaFrames) {
          for (final frame in frames) {
            if (!identical(frame.table, table) ||
                frame.kind != LaidOutBoxKind.tableCell ||
                frame.height <= 0 ||
                frame.isRepeatedTableHeader) {
              continue;
            }
            final owner = origins.remove((frame.tableRow, frame.tableCol));
            if (owner == null) continue;
            continuedMerges[owner] = (
              fillColor: frame.fillColor,
              paragraphIndex: frame.paragraphIndex,
              paragraphEnd: frame.paragraphEnd,
            );
            if (origins.isEmpty) break captureOwners;
          }
        }
        if (origins.isNotEmpty) return;
      }
      // A fragment that fits in the first column keeps its original cut.
      // A taller fragment needs to start again at the saved cell offsets.
      final replaySplitRow = splitRow && resumeFlow.columnIndex != 0;
      if (replaySplitRow && splitPosition == null) return;
      final keepFragment = splitRow && !replaySplitRow;
      resumeFlow.tableContinuation = (
        table: table,
        row: keepFragment ? row + 1 : row,
        paragraphIndex: keepFragment ? nextParagraph : para,
        headerHeight: headerHeight,
        headerX: headerX,
        headerTop: headerTop,
        headerLines: headerLines,
        // Snapshot before shared-border resolution mutates either area.
        headerFrames: copyFrames(headerFrames),
        fragment: keepFragment
            ? (
                bottom: cursorY,
                lines: current.toList(),
                frames: copyFrames(currentFrames),
              )
            : null,
        splitRow: replaySplitRow ? splitPosition : null,
        continuedMerges: continuedMerges,
      );
    }

    // Keep a carried merge together whenever it fits a full column. If
    // it already needs more space, the remaining rows may use the same
    // complete-row cuts that ordinary pagination allows.
    int? spanningMergeEnd;
    double? carriedGroupBottom;
    if (balanceRows &&
        resume != null &&
        resume.continuedMerges.isNotEmpty &&
        resume.row < table.rows.length &&
        (joinedRows.contains(resume.row) || resume.splitRow != null)) {
      final startsWithHeader = resume.fragment == null;
      carriedGroupBottom =
          cursorY +
          (startsWithHeader ? headerHeight : 0) +
          rowGroupHeight(
            resume.row,
            firstHeight: resume.splitRow?.remainingHeight,
          );
      if (carriedGroupBottom > _bodyBottom(section, idx) + .01) {
        var end = resume.row + 1;
        while (joinedRows.contains(end)) {
          end++;
        }
        spanningMergeEnd = end;
      }
    }

    for (
      var rowIndex = resume?.row ?? 0;
      rowIndex < table.rows.length;
      rowIndex++
    ) {
      final row = table.rows[rowIndex];
      final entryPage = idx;
      if (hasBody &&
          rowIndex == headerCount &&
          area == headerArea &&
          // A merge crossing the boundary cannot repeat only its top half.
          !row.cells.any((cell) => cell.vMerge == WmlVMerge.cont)) {
        headerHeight = cursorY - headerTop;
        headerLines = current.sublist(headerLineStart);
        headerFrames = currentFrames.sublist(headerFrameStart);
      }
      final rowInsets = rowInsetsOf(rowIndex);
      final hiddenCells = hiddenCellsIn(rowIndex);
      final rowBlocks = [
        for (final (col, cell) in row.cells.indexed)
          hiddenCells.contains(col)
              ? const <WmlBlock>[]
              : WordTree.visibleBlocks(cell.blocks).toList(),
      ];
      final cellParagraphStarts = <int>[];
      final blockParagraphOffsets = <List<int>>[];
      var rowParagraphEnd = para;
      for (final (col, blocks) in rowBlocks.indexed) {
        cellParagraphStarts.add(rowParagraphEnd);
        if (hiddenCells.contains(col)) {
          // Keep the stored source paragraph indices so the next visible
          // cell and any following block still resolve to their own text.
          rowParagraphEnd += WordTree.paragraphs(row.cells[col].blocks).length;
          blockParagraphOffsets.add(const [0]);
          continue;
        }
        final offsets = <int>[0];
        for (final block in blocks) {
          final count = WordTree.paragraphs([block]).length;
          rowParagraphEnd += count;
          offsets.add(offsets.last + count);
        }
        blockParagraphOffsets.add(offsets);
      }
      final spacing = spacingOf(rowIndex);
      final rowSpacing = spacing.vertical;
      // Contained tables lay out each row in place. Measuring first would
      // recursively lay out the same descendants with scratch buffers.
      final fullRowHeight = allowBreak ? rowHeight(rowIndex) : 0.0;
      final exactHeight = row.exactHeight;
      final canSplitRow = !balanceRows && !row.cantSplit && exactHeight == null;
      ({double y, int pageIndex, _SplitRowContinuation? continuation})
      placeSplitRow({_SplitRowContinuation? splitPosition}) {
        return _layoutSplitTableRow(
          this,
          table,
          rowIndex,
          cols,
          section,
          pages,
          current,
          currentFrames,
          idx,
          cursorY,
          para,
          tableX,
          tableWidth,
          advanceArea,
          areaHasContent: areaHasContent,
          areaTop: areaTop,
          availableWidth: availableWidth,
          spacing: spacing,
          rowInsets: rowInsets,
          borderCascade: borderCascade,
          hiddenCells: hiddenCells,
          repeatHeader: (top, bodyHeight) {
            final bottom = repeatHeader(top, bodyHeight);
            if (balanceRows && headerHeight > 0 && bottom == top) {
              throw const _ColumnTrialOverflow();
            }
            return bottom;
          },
          areaBottom: areaBottom,
          trackContinuation: trackContinuation,
          resume: splitPosition,
          balancing: balanceRows,
        );
      }

      if (rowIndex == resume?.row && resume?.splitRow != null) {
        if (spanningMergeEnd == null &&
            carriedGroupBottom != null &&
            carriedGroupBottom > areaBottom(idx) + .01) {
          throw const _ColumnTrialOverflow();
        }
        final laid = placeSplitRow(splitPosition: resume!.splitRow);
        cursorY = laid.y;
        idx = laid.pageIndex;
        para = rowParagraphEnd;
        continue;
      }

      final startsInsideMerge =
          rowIndex == resume?.row &&
          joinedRows.contains(rowIndex) &&
          resume!.continuedMerges.isNotEmpty;
      final splitsCarriedMerge =
          spanningMergeEnd != null && rowIndex < spanningMergeEnd;
      if (balanceRows &&
          rowIndex >= headerCount &&
          (startsInsideMerge ||
              splitsCarriedMerge ||
              !joinedRows.contains(rowIndex))) {
        final groupHeight = splitsCarriedMerge
            ? fullRowHeight
            : rowGroupHeight(rowIndex);
        final repeatsHere = area > headerArea && !areaHasContent();
        final requiredHere = groupHeight + (repeatsHere ? headerHeight : 0);
        final firstContinuedColumn =
            (resume?.fragment != null || splitsCarriedMerge) &&
            flow!.columnIndex == 0;
        final earlierBreak =
            firstContinuedColumn && rowIndex == flow.forcedTableBreakRow;
        if (earlierBreak || cursorY + requiredHere > areaBottom(idx) + .01) {
          // The carried merge must start in this column, even when some
          // of its rows can move to the next column.
          if (startsInsideMerge ||
              areaTop() + headerHeight + groupHeight > areaBottom(idx) + .01) {
            throw const _ColumnTrialOverflow();
          }
          if (firstContinuedColumn && flow.forcedTableBreakRow == null) {
            var previousRow = rowIndex - 1;
            while (!splitsCarriedMerge && joinedRows.contains(previousRow)) {
              previousRow--;
            }
            if (previousRow >= resume!.row) {
              flow.earlierTableBreakRow = previousRow;
            }
          }
          advanceArea();
        }
      }
      final rowNotes = _containedFootnoteIds(
        rowBlocks.expand((blocks) => blocks),
      );
      final pageBottom = _bodyBottom(section, idx);
      final repeatedHeight =
          area > headerArea &&
              !areaHasContent() &&
              cursorY + headerHeight + 12 <= pageBottom
          ? headerHeight
          : 0.0;
      final availableHeight = pageBottom - cursorY - repeatedHeight;
      final minimumNotes = allowBreak && canSplitRow && rowIndex >= headerCount
          ? _minimumNotes(rowNotes, section, idx)
          : 0.0;
      final previousContentBlocksNotes =
          minimumNotes > 0 &&
          _occupiedBodyBottom(0, current, currentFrames) + minimumNotes >
              pageBottom + .01;
      final needsContinuation =
          fullRowHeight > section.contentHeight - rowInsets.vertical ||
          canSplitRow &&
              rowIndex >= headerCount &&
              (fullRowHeight + minimumNotes > availableHeight + 0.01 ||
                  previousContentBlocksNotes);
      if (allowBreak &&
          !balanceRows &&
          exactHeight == null &&
          needsContinuation) {
        final laid = placeSplitRow();
        cursorY = laid.y;
        idx = laid.pageIndex;
        rememberContinuation(
          rowIndex,
          entryPage,
          rowParagraphEnd,
          splitPosition: laid.continuation,
        );
        para = rowParagraphEnd;
        continue;
      }
      final List<int> nextBlock = List<int>.filled(row.cells.length, 0);
      var sliceStart = true;
      while (true) {
        var remaining = false;
        for (int c = 0; c < row.cells.length; c++) {
          if (nextBlock[c] < rowBlocks[c].length) {
            remaining = true;
            break;
          }
        }
        if (!remaining && !sliceStart) {
          break;
        }

        if (allowBreak &&
            !balanceRows &&
            _minimumNotes(rowNotes, section, idx) > 0) {
          final double rowHeight = _measureTableRowHeightFrom(
            row,
            cols,
            section,
            nextBlock: nextBlock,
            insets: rowInsets,
            rightToLeft: rtl,
            adaptPadding: adaptPadding,
            spacing: spacing,
            hiddenCells: hiddenCells,
          );
          var minimum = _minimumNotes(rowNotes, section, idx);
          var occupied = _occupiedBodyBottom(0, current, currentFrames);
          while (math.max(cursorY + rowHeight, occupied) + minimum >
                  _bodyBottom(section, idx) &&
              (areaHasContent() || _noteReserve(idx) > 0 || occupied > 0)) {
            advanceArea(
              newPage: occupied + minimum > _bodyBottom(section, idx),
            );
            minimum = _minimumNotes(rowNotes, section, idx);
            occupied = _occupiedBodyBottom(0, current, currentFrames);
          }
          _reserveNotes(
            rowNotes,
            section,
            idx,
            math.min(
              math.max(cursorY + rowHeight, occupied),
              section.pageSize.height -
                  section.margins.bodyBottomInset -
                  minimum,
            ),
          );
        }
        var pageBottom = _bodyBottom(section, idx);

        // If the cursor is already past the usable area, advance the flow
        // before opening a new row slice.
        while (allowBreak &&
            !balanceRows &&
            (areaHasContent() || _noteReserve(idx) > 0) &&
            cursorY + (exactHeight ?? rowInsets.top + 12) + rowSpacing >
                pageBottom) {
          advanceArea();
          pageBottom = _bodyBottom(section, idx);
        }

        // When cantSplit is set, move the whole remaining row to the next
        // column or page if it will not fit. Otherwise start placing cells and allow
        // mid-row continuation (Word default for Table Grid).
        if (allowBreak &&
            !balanceRows &&
            sliceStart &&
            !canSplitRow &&
            areaHasContent()) {
          final double estimated = _measureTableRowHeightFrom(
            row,
            cols,
            section,
            nextBlock: nextBlock,
            insets: rowInsets,
            rightToLeft: rtl,
            adaptPadding: adaptPadding,
            spacing: spacing,
            hiddenCells: hiddenCells,
          );
          if (cursorY + estimated > pageBottom) {
            advanceArea();
            pageBottom = _bodyBottom(section, idx);
          }
        }

        if (hasBody && rowIndex == 0 && sliceStart) {
          headerTop = cursorY;
          headerArea = area;
          headerX = tableX;
          headerLineStart = current.length;
          headerFrameStart = currentFrames.length;
        }
        if (headerHeight > 0 && area > headerArea && !areaHasContent()) {
          final minimum = canSplitRow
              ? _measureTableRowHeightFrom(
                  row,
                  cols,
                  section,
                  nextBlock: nextBlock,
                  insets: rowInsets,
                  rightToLeft: rtl,
                  adaptPadding: adaptPadding,
                  spacing: spacing,
                  hiddenCells: hiddenCells,
                  firstBlockOnly: true,
                )
              : fullRowHeight;
          cursorY = repeatHeader(cursorY, minimum);
        }
        final double rowStartY = cursorY;
        var rowBottom = rowStartY + rowSpacing;
        var gridCol = WordTable.omittedBefore(row);
        final omittedWidth = cols.take(gridCol).fold(0.0, (a, b) => a + b);
        var x = rtl
            ? tableX + tableWidth - omittedWidth
            : tableX + omittedWidth;
        final int rowFrameStart = currentFrames.length;
        final List<LaidOutBox> rowFrames = <LaidOutBox>[];
        final verticalOffsets =
            <
              ({
                int lineStart,
                int lineEnd,
                int frameStart,
                int frameEnd,
                double usedBottom,
                WmlCellVerticalAlignment alignment,
              })
            >[];
        var needsContinue = false;
        for (int c = 0; c < row.cells.length; c++) {
          final lineStart = current.length;
          final frameStart = currentFrames.length;
          final anchorStart = capture == null
              ? 0
              : _deferredContainedFrames!.length;
          final visualStart = capture == null
              ? 0
              : _deferredContainedVisuals!.length;
          final WmlTableCell cell = row.cells[c];
          final int span = WordTable.spanOf(cell);
          var colW = 0.0;
          for (int k = 0; k < span; k++) {
            colW += cols[(gridCol + k).clamp(0, cols.length - 1)];
          }
          final (leading, trailing) = spacing.horizontal(c, row.cells.length);
          final leftSpacing = rtl ? trailing : leading;
          final rightSpacing = rtl ? leading : trailing;
          final frameWidth = colW - leading - trailing;
          final cellInsets = _insetsWithinCell(
            cell,
            rowInsets,
            frameWidth,
            rightToLeft: rtl,
            adaptPadding: adaptPadding || spacing.half > 0,
          );
          final contentWidth = _tableCellContentWidth(
            frameWidth,
            cellInsets.horizontal,
          );
          if (rtl) {
            x -= colW;
          }
          final int cellParaStart = cellParagraphStarts[c];
          final int cellParagraphCount = blockParagraphOffsets[c].last;
          var cellPara = cellParaStart + blockParagraphOffsets[c][nextBlock[c]];
          final cellTop = rowStartY + spacing.top + cellInsets.top;
          final cellX = x + leftSpacing + cellInsets.left;
          final cellPictures = _CellPictureFlow();
          var cellY = cellTop;
          if (sliceStart && hiddenCells.contains(c)) {
            cellY += _estimateCellBlockHeight(
              _continuationPlaceholder(cell),
              section,
              maxWidth: contentWidth,
              wrapText: cell.noWrap != true,
              fitText: cell.fitsText,
            );
          }
          final firstBlock = nextBlock[c];
          final blocks = rowBlocks[c];
          final fittedParagraph = _fittedCellParagraph(cell, blocks);
          var bi = firstBlock;
          while (bi < blocks.length) {
            final WmlBlock block = blocks[bi];
            final blockY = bi == firstBlock
                ? cellY
                : cellY - _cellParagraphOverlap(blocks[bi - 1], block);
            if (allowBreak && canSplitRow && cellY > cellTop + 0.5) {
              final probePictures = cellPictures.copy();
              final blockHeight = _estimateCellBlockHeight(
                block,
                section,
                maxWidth: contentWidth,
                x: cellX,
                y: blockY,
                cellPictures: probePictures,
                wrapText: cell.noWrap != true,
                fitText: identical(block, fittedParagraph),
              );
              final blockBottom = blockY + blockHeight;
              if (math.max(blockBottom, probePictures.bottom) > pageBottom) {
                needsContinue = true;
                break;
              }
              // Keep consecutive list siblings together at the cell break.
              if (bi + 1 < blocks.length) {
                final nextBlock = blocks[bi + 1];
                if (_listOrphanPair(block, nextBlock)) {
                  final nextY =
                      blockBottom - _cellParagraphOverlap(block, nextBlock);
                  final nextHeight = _estimateCellBlockHeight(
                    nextBlock,
                    section,
                    maxWidth: contentWidth,
                    x: cellX,
                    y: nextY,
                    cellPictures: probePictures,
                    wrapText: cell.noWrap != true,
                    fitText: identical(nextBlock, fittedParagraph),
                  );
                  if (math.max(nextY + nextHeight, probePictures.bottom) >
                      pageBottom) {
                    needsContinue = true;
                    break;
                  }
                }
              }
            }
            final laid = _layoutContainedBlock(
              this,
              block,
              section,
              pages,
              current,
              currentFrames,
              idx,
              blockY,
              cellPara,
              originX: cellX,
              cellPictures: cellPictures,
              maxWidth: contentWidth,
              wrapText: cell.noWrap != true,
              fitText: identical(block, fittedParagraph),
            );
            cellY = laid.y;
            cellPara = laid.nextParagraphIndex;
            bi++;
          }
          nextBlock[c] = bi;
          final usedBottom =
              math.max(cellY, cellPictures.bottom) +
              cellInsets.bottom +
              spacing.bottom;
          rowBottom = math.max(rowBottom, usedBottom);
          final alignment = cell.verticalAlignment;
          if (alignment != null && alignment != WmlCellVerticalAlignment.top) {
            verticalOffsets.add((
              lineStart: lineStart,
              lineEnd: current.length,
              frameStart: frameStart,
              frameEnd: currentFrames.length,
              usedBottom: usedBottom,
              alignment: alignment,
            ));
          }
          if (capture != null) {
            capture.cells.add(
              _TallCellContent(
                current.sublist(lineStart),
                currentFrames.sublist(frameStart),
                _deferredContainedFrames!.entries.skip(anchorStart).toList(),
                _deferredContainedVisuals!.entries.skip(visualStart).toList(),
                usedBottom,
              ),
            );
          }
          final bool firstSlice = sliceStart;
          final bool lastSlice = bi >= rowBlocks[c].length;
          final styled = styleEdges(rowIndex, c);
          // Empty cells still have visible borders. Their absent paragraph
          // span must not claim the next sibling's text identity.
          {
            rowFrames.add(
              LaidOutBox(
                x: x + leftSpacing,
                y: rowStartY + spacing.top,
                width: frameWidth,
                height: 0,
                tableCellInsetLeft: leftSpacing,
                tableCellInsetRight: rightSpacing,
                fillColor: cell.vMerge == WmlVMerge.cont
                    ? null
                    : WordTable.cellFill(
                        table,
                        cell,
                        rowIndex,
                        gridCol,
                        cols.length,
                      ),
                strokeColor: cell.vMerge == WmlVMerge.cont
                    ? '00000000'
                    : (table.properties.borderColor ?? '000000'),
                strokeWidth: table.properties.borderWidth,
                cellBorders: styled.isEmpty
                    ? cell.borders
                    : {...cell.borders, ...styled},
                strokePattern: table.properties.borderStyle,
                strokeTop: _cellEdge(
                  (firstSlice
                          ? WordTableBorderCascade.visible(
                              styled[WmlCellEdge.top],
                            )
                          : null) ??
                      cell.borderTop,
                  inherit: table.properties.borders && firstSlice,
                ),
                strokeBottom: _cellEdge(
                  (lastSlice
                          ? WordTableBorderCascade.visible(
                              styled[WmlCellEdge.bottom],
                            )
                          : null) ??
                      cell.borderBottom,
                  inherit: table.properties.borders && lastSlice,
                ),
                strokeLeft: _cellEdge(
                  WordTableBorderCascade.visible(styled[WmlCellEdge.left]) ??
                      cell.borderLeft,
                  inherit: table.properties.borders,
                ),
                strokeRight: _cellEdge(
                  WordTableBorderCascade.visible(styled[WmlCellEdge.right]) ??
                      cell.borderRight,
                  inherit: table.properties.borders,
                ),
                paragraphIndex: cellParagraphCount == 0 ? null : cellParaStart,
                paragraphEnd: cellParagraphCount == 0
                    ? null
                    : cellParaStart + cellParagraphCount - 1,
                table: table,
                tableRow: rowIndex,
                tableCol: c,
                tableGridCol: gridCol,
                tableAvailableWidth: availableWidth,
              ),
            );
          }
          if (span > 1 &&
              (rowBorderCascade.active ||
                  cell.topBorderSections.isNotEmpty ||
                  cell.bottomBorderSections.isNotEmpty)) {
            _HorizontalBorderPartition? partition(bool top) {
              final directSections = top
                  ? cell.topBorderSections
                  : cell.bottomBorderSections;
              final authored = directSections.isNotEmpty;
              final sections = authored
                  ? directSections
                  : rowBorderCascade.horizontalSections(
                      capture?.sourceRow ?? rowIndex,
                      c,
                      top: top,
                    );
              return sections.isEmpty
                  ? null
                  : (
                      sections: sections,
                      authored: authored,
                      direct: top ? cell.borderTop : cell.borderBottom,
                    );
            }

            final box = rowFrames.last;
            if (firstSlice) box._topBorderPartition = partition(true);
            if (lastSlice) box._bottomBorderPartition = partition(false);
          }
          if (!rtl) {
            x += colW;
          }
          gridCol += span;
        }

        final double minH = sliceStart ? (row.height ?? 0) : 0;
        final double height = exactHeight == null
            ? math.max(minH + rowSpacing, rowBottom - rowStartY)
            : exactHeight + rowSpacing;
        if (sliceStart && !needsContinue) {
          for (final placement in verticalOffsets) {
            final extra = rowStartY + height - placement.usedBottom;
            if (extra <= 0) continue;
            final dy = placement.alignment == WmlCellVerticalAlignment.center
                ? extra / 2
                : extra;
            for (var i = placement.lineStart; i < placement.lineEnd; i++) {
              final line = current[i];
              line._y += dy;
              for (final glyph in line.glyphs) {
                glyph._y += dy;
              }
            }
            for (var i = placement.frameStart; i < placement.frameEnd; i++) {
              final frame = currentFrames[i];
              frame.y += dy;
              if (frame.tableRowGeometry case final row?) {
                frame.tableRowGeometry = (
                  row: row.row,
                  y: row.y + dy,
                  height: row.height,
                );
              }
            }
          }
        }
        for (final LaidOutBox frame in rowFrames) {
          frame.height = height - rowSpacing;
          if (spacing.half > 0) {
            frame.tableRowGeometry = (
              row: rowIndex,
              y: rowStartY,
              height: height,
            );
          }
          // Close the bottom edge of a mid-row split on both columns so the
          // page break matches Word's continuous table grid.
          if (needsContinue && frame.strokeBottom == false) {
            final WmlTableCell? cell =
                frame.tableCol != null && frame.tableCol! < row.cells.length
                ? row.cells[frame.tableCol!]
                : null;
            final styledBottom = styleEdges(
              rowIndex,
              frame.tableCol ?? 0,
            )[WmlCellEdge.bottom];
            if ((WordTableBorderCascade.visible(styledBottom) ??
                    cell?.borderBottom) !=
                false) {
              frame.strokeBottom = table.properties.borders;
            }
          }
        }
        // Parent backgrounds precede rich descendants in painter order.
        currentFrames.insertAll(rowFrameStart, rowFrames);
        cursorY = rowStartY + height;
        sliceStart = false;

        if (allowBreak && needsContinue) {
          advanceArea();
          pageBottom = _bodyBottom(section, idx);
        }
      }
      rememberContinuation(rowIndex, entryPage, rowParagraphEnd);
      para = rowParagraphEnd;
    }
    if (capture == null) {
      // Compact vertical merges independently in each physical lane. Two
      // fragments of the same cell may be side by side on one page.
      areaFrames.add(currentFrames.skip(tableFrameStart));
      _applyVerticalMerges(
        table,
        areaFrames,
        borderCascade,
        mergeOrigins,
        continuedMerges: resume?.continuedMerges ?? const {},
        carriedSplitRow: resume?.fragment != null
            ? resume!.row - 1
            : resume?.splitRow != null
            ? resume!.row
            : null,
      );
      _resolveSharedCellBorders(table, areaFrames, borderCascade, cols);
    }
    return (y: cursorY, pageIndex: idx);
  }

  static bool _cellEdge(bool? explicit, {required bool inherit}) {
    if (explicit != null) {
      return explicit;
    }
    return inherit;
  }

  /// True when [a] and [b] are consecutive list paragraphs that should not
  /// be separated by a page break at the bottom of a cell.
  static bool _listOrphanPair(WmlBlock a, WmlBlock b) {
    if (a is! WmlParagraph || b is! WmlParagraph) {
      return false;
    }
    final String? la = a.properties.listLabel;
    final String? lb = b.properties.listLabel;
    if (la == null || lb == null) {
      return false;
    }
    if (a.properties.numId == null ||
        b.properties.numId == null ||
        a.properties.numId != b.properties.numId) {
      return false;
    }
    return a.properties.ilvl == b.properties.ilvl;
  }

  static _AdjacentWordParagraph _afterParagraph(WmlParagraphProps properties) =>
      (
        after: properties.spacingAfter,
        styleId: properties.layoutStyleId,
        contextualSpacing: properties.contextualSpacing,
      );

  static double _paragraphGapOverlap(
    _AdjacentWordParagraph previous,
    WmlParagraphProps next,
  ) {
    final after = math.max(0.0, previous.after);
    final before = math.max(0.0, next.spacingBefore);
    if (previous.styleId != next.layoutStyleId ||
        (!previous.contextualSpacing && !next.contextualSpacing)) {
      return math.min(after, before);
    }
    // Word ignores an opted-in before-space when combining the gaps, then
    // subtracts an opted-in after-space from the result.
    final combined = math.max(after, next.contextualSpacing ? 0.0 : before);
    final gap = combined - (previous.contextualSpacing ? after : 0.0);
    return after + before - gap;
  }

  static double _cellParagraphOverlap(WmlBlock previous, WmlBlock next) =>
      previous is WmlParagraph && next is WmlParagraph
      ? _paragraphGapOverlap(
          _afterParagraph(previous.properties),
          next.properties,
        )
      : 0;

  static WmlParagraph? _fittedCellParagraph(
    WmlTableCell cell,
    List<WmlBlock> blocks,
  ) {
    if (!cell.fitsText) return null;
    // Word fits the first paragraph. Keep inline pictures at their own size.
    final paragraph = blocks.whereType<WmlParagraph>().firstOrNull;
    if (paragraph == null ||
        paragraph.inlines.whereType<WmlRun>().any(
          (run) => run.inlineVisual != null,
        )) {
      return null;
    }
    return paragraph;
  }

  double _estimateCellBlockHeight(
    WmlBlock block,
    WmlSection section, {
    required double maxWidth,
    double x = 0,
    double y = 0,
    _CellPictureFlow? cellPictures,
    bool wrapText = true,
    bool fitText = false,
  }) {
    _containedMeasureDepth++;
    try {
      return _layoutContainedBlock(
            this,
            block,
            section,
            <LaidOutPage>[],
            <LaidOutLine>[],
            <LaidOutBox>[],
            0,
            y,
            0,
            originX: x,
            cellPictures: cellPictures,
            maxWidth: maxWidth,
            wrapText: wrapText,
            fitText: fitText,
          ).y -
          y;
    } finally {
      _containedMeasureDepth--;
    }
  }

  WmlParagraph _continuationPlaceholder(WmlTableCell cell) {
    final block = cell.blocks.singleOrNull;
    if (block is WmlParagraph &&
        block.inlines.every(
          (inline) =>
              inline is WmlRun && inline.text.isEmpty && !inline.isAtomic,
        )) {
      return block;
    }
    return _emptyContinuation;
  }

  double _measureTableRowHeightFrom(
    WmlTableRow row,
    List<double> cols,
    WmlSection section, {
    required List<int> nextBlock,
    required WmlTableCellInsets insets,
    required bool rightToLeft,
    required bool adaptPadding,
    required _TableSpacing spacing,
    required Set<int> hiddenCells,
    bool firstBlockOnly = false,
  }) {
    final rowSpacing = spacing.vertical;
    if (row.exactHeight case final height?) return height + rowSpacing;
    var rowBottom = 0.0;
    var gridCol = WordTable.omittedBefore(row);
    for (int c = 0; c < row.cells.length; c++) {
      final WmlTableCell cell = row.cells[c];
      final int span = WordTable.spanOf(cell);
      var colW = 0.0;
      for (int k = 0; k < span; k++) {
        colW += cols[(gridCol + k).clamp(0, cols.length - 1)];
      }
      final (leading, trailing) = spacing.horizontal(c, row.cells.length);
      final frameWidth = colW - leading - trailing;
      final cellInsets = _insetsWithinCell(
        cell,
        insets,
        frameWidth,
        rightToLeft: rightToLeft,
        adaptPadding: adaptPadding || spacing.half > 0,
      );
      final contentWidth = _tableCellContentWidth(
        frameWidth,
        cellInsets.horizontal,
      );
      var cellY = cellInsets.top;
      final cellPictures = _CellPictureFlow();
      final blocks = hiddenCells.contains(c)
          ? [_continuationPlaceholder(cell)]
          : WordTree.visibleBlocks(cell.blocks).toList();
      final fittedParagraph = _fittedCellParagraph(cell, blocks);
      final end = firstBlockOnly
          ? math.min(blocks.length, nextBlock[c] + 1)
          : blocks.length;
      for (int bi = nextBlock[c]; bi < end; bi++) {
        final block = blocks[bi];
        if (bi > nextBlock[c]) {
          cellY -= _cellParagraphOverlap(blocks[bi - 1], block);
        }
        cellY += _estimateCellBlockHeight(
          block,
          section,
          maxWidth: contentWidth,
          y: cellY,
          cellPictures: cellPictures,
          wrapText: cell.noWrap != true,
          fitText: identical(block, fittedParagraph),
        );
      }
      rowBottom = math.max(
        rowBottom,
        math.max(cellY, cellPictures.bottom) + cellInsets.bottom,
      );
      gridCol += span;
    }
    return math.max(row.height ?? 0, rowBottom) + rowSpacing;
  }

  static double _tableCellContentWidth(double width, double margin) {
    final innerWidth = width - margin;
    if (!innerWidth.isFinite || innerWidth <= 0) {
      throw ArgumentError.value(
        margin,
        'cellMargin',
        'Table cell margins must leave a finite positive content width.',
      );
    }
    return innerWidth;
  }

  static WmlTableCellInsets _insetsWithinCell(
    WmlTableCell cell,
    WmlTableCellInsets inherited,
    double width, {
    required bool rightToLeft,
    required bool adaptPadding,
  }) {
    final direct = cell.resolveInsets(inherited, rightToLeft: rightToLeft);
    if (direct.horizontal < width || (cell.padding == null && !adaptPadding)) {
      return direct;
    }
    // The authored padding remains in the model. Keep the text box usable
    // when an edited or imported padding exceeds the displayed column width.
    final scale = width / 2 / direct.horizontal;
    return WmlTableCellInsets(
      left: direct.left * scale,
      top: direct.top,
      right: direct.right * scale,
      bottom: direct.bottom,
    );
  }

  List<LaidOutBox> _chromeVisualFrames(
    WmlSection section,
    int pageNumber, {
    required bool firstInSection,
    required bool isFooter,
  }) {
    final List<WmlVisual> visuals = isFooter
        ? section.footerVisualsForPage(
            pageNumber,
            firstInSection: firstInSection,
          )
        : section.headerVisualsForPage(
            pageNumber,
            firstInSection: firstInSection,
          );
    final List<WmlParagraph> story = isFooter
        ? section.footerForPage(pageNumber, firstInSection: firstInSection)
        : section.headerForPage(pageNumber, firstInSection: firstInSection);
    final List<WmlVisual> inlineVisuals = <WmlVisual>[
      for (final WmlParagraph paragraph in story)
        for (final WmlRun run in paragraph.inlines.whereType<WmlRun>())
          if (run.inlineVisual != null) run.inlineVisual!,
    ];
    if (visuals.isEmpty && inlineVisuals.isEmpty) {
      return const <LaidOutBox>[];
    }
    final double bandTop = isFooter
        ? section.pageSize.height -
              math.max(
                section.margins.footer,
                section.margins.bodyBottomInset * 0.55,
              )
        : section.margins.header;
    final List<LaidOutBox> frames = <LaidOutBox>[];
    final listed = Set<WmlVisual>.identity()..addAll(visuals);
    final placed = Set<WmlVisual>.identity();
    var x = section.margins.left;
    // Header/footer tables are flattened to their paragraphs by the source
    // model. Keep their inline pictures (typically the organisation logo)
    // instead of painting U+FFFC as a row of missing-glyph boxes.
    var inlineX = section.margins.left;
    for (final WmlVisual item in inlineVisuals) {
      final OfficeVisual visual = item.visual;
      if (listed.contains(item) || !placed.add(item)) {
        // One node may be exposed through both representations; its list
        // placement owns that occurrence. Distinct nodes can share an asset.
        continue;
      }
      final double width = visual.width.clamp(16, section.contentWidth);
      final double height = visual.height.clamp(12, 120);
      frames.add(
        LaidOutBox(
          x: inlineX,
          y: bandTop,
          width: width,
          height: height,
          fillColor: null,
          strokeColor: '00000000',
          kind: LaidOutBoxKind.picture,
          visual: visual,
          strokeTop: false,
          strokeRight: false,
          strokeBottom: false,
          strokeLeft: false,
        ),
      );
      inlineX += width + 8;
    }
    for (final WmlVisual item in visuals) {
      // Repeated references to one node are one occurrence. Equal content or
      // coordinates do not identify distinct authored nodes, even with alpha.
      if (!placed.add(item)) continue;
      final OfficeVisual visual = item.visual;
      final double width = visual.width.clamp(16, section.pageSize.width);
      final double height = visual.height.clamp(12, 120);
      final double vx = visual.offsetX != 0
          ? visual.offsetX.clamp(0, section.pageSize.width - width)
          : x;
      final double vy = visual.offsetY != 0
          ? (isFooter
                ? section.pageSize.height -
                      section.margins.bodyBottomInset +
                      visual.offsetY
                : visual.offsetY)
          : bandTop;
      frames.add(
        LaidOutBox(
          x: vx,
          y: vy,
          width: width,
          height: height,
          fillColor: null,
          strokeColor: '00000000',
          kind: LaidOutBoxKind.picture,
          visual: visual,
          strokeTop: false,
          strokeRight: false,
          strokeBottom: false,
          strokeLeft: false,
        ),
      );
      x = vx + width + 8;
    }
    return frames;
  }

  static Map<(int, int), _VerticalMergeOrigin> _verticalMergeOrigins(
    WmlTable table,
  ) {
    // Resolve chains once by exact logical start and span. An orphan, shifted
    // continuation or mismatched native span cannot consume a neighboring cell.
    final origins = <(int, int), _VerticalMergeOrigin>{};
    var above = <int, _VerticalMergeOrigin>{};
    for (var r = 0; r < table.rows.length; r++) {
      final row = table.rows[r];
      final omitted = row.gridBefore + row.gridAfter;
      final invalidOmissions =
          row.gridBefore < 0 ||
          row.gridAfter < 0 ||
          (omitted > 0 &&
              table.grid.isNotEmpty &&
              row.cells.fold(omitted, (width, cell) => width + cell.gridSpan) >
                  table.grid.length);
      if (invalidOmissions || row.cells.any((cell) => cell.gridSpan < 1)) {
        above = {};
        continue;
      }
      final current = <int, _VerticalMergeOrigin>{};
      var grid = WordTable.omittedBefore(row);
      for (var c = 0; c < row.cells.length; c++) {
        final cell = row.cells[c];
        _VerticalMergeOrigin? origin;
        if (cell.gridSpan > 0 && cell.vMerge == WmlVMerge.restart) {
          origin = (row: r, col: c, grid: grid, cell: cell);
        } else if (cell.gridSpan > 0 && cell.vMerge == WmlVMerge.cont) {
          final previous = above[grid];
          if (previous != null && previous.cell.gridSpan == cell.gridSpan) {
            origin = previous;
          }
        }
        if (origin != null) {
          origins[(r, c)] = origin;
          current[grid] = origin;
        }
        grid += WordTable.spanOf(cell);
      }
      above = current;
    }
    return origins;
  }

  void _applyVerticalMerges(
    WmlTable table,
    List<Iterable<LaidOutBox>> pageFrames,
    WordTableBorderCascade borderCascade,
    Map<(int, int), _VerticalMergeOrigin> origins, {
    required Map<WmlTableCell, _MergedCellOwner> continuedMerges,
    int? carriedSplitRow,
  }) {
    if (origins.isEmpty) return;
    final finalRows = {
      for (final entry in origins.entries) entry.value.cell: entry.key.$1,
    };

    final pages = [
      for (final frames in pageFrames)
        [
          for (final box in frames)
            if (identical(box.table, table) &&
                box.kind == LaidOutBoxKind.tableCell &&
                box.height > 0)
              box,
        ],
    ];
    final masters = <WmlTableCell, _MergedCellOwner>{...continuedMerges};
    final firstSlices = <(int, int), LaidOutBox>{};
    final lastSlices = <(int, int), LaidOutBox>{};
    for (final frames in pages) {
      for (final box in frames) {
        final origin = origins[(box.tableRow, box.tableCol)];
        if (origin == null) continue;
        if (!box.isRepeatedTableHeader) {
          final position = (box.tableRow!, box.tableCol!);
          firstSlices.putIfAbsent(position, () => box);
          lastSlices[position] = box;
        }
        if (box.tableRow == origin.row && box.tableCol == origin.col) {
          // A resumed table only has copies of its original header, but
          // each copy still contains the complete merge and its owner.
          masters.putIfAbsent(
            origin.cell,
            () => (
              fillColor: box.fillColor,
              paragraphIndex: box.paragraphIndex,
              paragraphEnd: box.paragraphEnd,
            ),
          );
        }
      }
    }
    for (final frames in pages) {
      final groups = <WmlTableCell, List<LaidOutBox>>{};
      for (final box in frames) {
        final origin = origins[(box.tableRow, box.tableCol)];
        if (origin != null && masters.containsKey(origin.cell)) {
          groups.putIfAbsent(origin.cell, () => []).add(box);
        }
      }
      for (final entry in groups.entries) {
        final fragments = entry.value;
        for (final fragment in fragments) {
          fragment.tableRowGeometry ??= (
            row: fragment.tableRow!,
            y: fragment.y,
            height: fragment.height,
          );
        }
        final first = fragments.first;
        final last = fragments.last;
        final origin = origins[(first.tableRow, first.tableCol)]!;
        final master = masters[entry.key]!;
        final bottom = fragments
            .map((box) => box.y + box.height)
            .reduce(math.max);
        // Border style and physical slicing are separate. A continuation may
        // inherit a different style from its master, while a tall cell's
        // interior page cuts must remain open even with explicit true borders.
        final firstSlice =
            first.isRepeatedTableHeader ||
            (first.tableRow != carriedSplitRow &&
                identical(
                  firstSlices[(first.tableRow, first.tableCol)],
                  first,
                ));
        final lastSlice =
            last.isRepeatedTableHeader ||
            identical(lastSlices[(last.tableRow, last.tableCol)], last);
        final terminalSlice =
            lastSlice && finalRows[origin.cell] == last.tableRow;
        final openingBottom = origin.cell.borderBottom;
        final continuationBottomAllowed =
            openingBottom == null ||
            origin.cell.borders[WmlCellEdge.bottom]?.style == 'none';
        final splitBottom =
            terminalSlice &&
                (last.tableRow == origin.row ||
                    continuationBottomAllowed ||
                    last._bottomBorderPartition?.authored == true)
            ? last._bottomBorderPartition
            : null;
        if (!firstSlice || first.tableRow != origin.row) {
          first._topBorderPartition = null;
        }
        first._bottomBorderPartition = splitBottom;
        final styled = borderCascade.at(origin.row, origin.col);
        _applyMergeBorderOverrides(
          table,
          fragments,
          first,
          terminalSlice,
          origin.row,
          origin.col,
          borderCascade,
        );
        first
          ..height = bottom - first.y
          ..fillColor = master.fillColor
          ..strokeColor = table.properties.borderColor ?? '000000'
          ..strokeWidth = table.properties.borderWidth
          ..cellBorders = styled.isEmpty
              ? origin.cell.borders
              : {...origin.cell.borders, ...styled}
          ..strokePattern = table.properties.borderStyle
          ..strokeTop =
              firstSlice &&
              _cellEdge(
                (first.tableRow == origin.row
                        ? WordTableBorderCascade.visible(
                            styled[WmlCellEdge.top],
                          )
                        : null) ??
                    origin.cell.borderTop,
                inherit: table.properties.borders,
              )
          ..strokeBottom =
              lastSlice &&
              _cellEdge(
                (terminalSlice
                        ? WordTableBorderCascade.visible(
                            styled[WmlCellEdge.bottom],
                          )
                        : null) ??
                    origin.cell.borderBottom,
                inherit: table.properties.borders,
              )
          ..strokeLeft = _cellEdge(
            WordTableBorderCascade.visible(styled[WmlCellEdge.left]) ??
                origin.cell.borderLeft,
            inherit: table.properties.borders,
          )
          ..strokeRight = _cellEdge(
            WordTableBorderCascade.visible(styled[WmlCellEdge.right]) ??
                origin.cell.borderRight,
            inherit: table.properties.borders,
          )
          ..tableRow = origin.row
          ..tableCol = origin.col
          ..tableGridCol = origin.grid
          ..paragraphIndex = master.paragraphIndex
          ..paragraphEnd = master.paragraphEnd;
        for (final continuation in fragments.skip(1)) {
          // Retain physical row geometry metadata for table handles, but a
          // hidden continuation must never claim editable paragraph ownership.
          continuation
            ..height = 0
            ..fillColor = null
            ..strokeColor = '00000000'
            ..paragraphIndex = null
            ..paragraphEnd = null;
        }
      }
    }
  }

  int _layoutFrame(
    WmlFrame frame,
    WmlSection section,
    _Flow flow,
    int paragraphIndex,
  ) => fitsNarrowPages && WordTree.paragraphs(frame.blocks).isNotEmpty
      ? _layoutFrameInFlow(frame, section, flow, paragraphIndex)
      : _layoutFrameContents(
          frame,
          section,
          flow.pages,
          flow.current,
          flow.currentFrames,
          flow.pageIndex,
          paragraphIndex,
        );

  /// A text box between the paragraphs, as high as its text: at its authored
  /// place it would cover them, where the lines are wrapped otherwise.
  int _layoutFrameInFlow(
    WmlFrame frame,
    WmlSection section,
    _Flow flow,
    int paragraphIndex,
  ) {
    while (true) {
      final firstLine = flow.current.length;
      final firstBox = flow.currentFrames.length;
      final top = flow.y + 4;
      final next = _layoutFrameContents(
        frame,
        section,
        flow.pages,
        flow.current,
        flow.currentFrames,
        flow.pageIndex,
        paragraphIndex,
        top: top,
      );
      final bottom = top + flow.currentFrames[firstBox].height;
      if (bottom > flow.bottom && (firstLine > 0 || firstBox > 0)) {
        flow.current.length = firstLine;
        flow.currentFrames.length = firstBox;
        flow.nextColumn();
        continue;
      }
      flow.y = bottom + 8;
      return next;
    }
  }

  int _layoutFrameContents(
    WmlFrame frame,
    WmlSection section,
    List<LaidOutPage> pages,
    List<LaidOutLine> lines,
    List<LaidOutBox> frames,
    int pageIndex,
    int paragraphIndex, {
    double? top,
  }) {
    final width = fitsNarrowPages
        ? math.min(frame.width, section.contentWidth)
        : frame.width;
    final double x = _insidePage(frame.pageX(section), width, section);
    final double y = top ?? frame.pageY(section);
    final boxAt = frames.length;
    LaidOutBox box(double height) => LaidOutBox(
      x: x,
      y: y,
      width: width,
      height: height,
      fillColor: frame.fillColor,
      strokeColor: frame.strokeColor ?? '00000000',
      kind: LaidOutBoxKind.frame,
      frame: frame,
    );
    frames.add(box(frame.height));
    var cursorY = y + frame.insetTop;
    var para = paragraphIndex;
    final double innerX = x + frame.insetLeft;
    final double innerW = math.max(
      1,
      width - frame.insetLeft - frame.insetRight,
    );
    for (final block in WordTree.visibleBlocks(frame.blocks)) {
      final laid = _layoutContainedBlock(
        this,
        block,
        section,
        pages,
        lines,
        frames,
        pageIndex,
        cursorY,
        para,
        originX: innerX,
        maxWidth: innerW,
      );
      cursorY = laid.y;
      para = laid.nextParagraphIndex;
    }
    if (top != null) frames[boxAt] = box(cursorY + frame.insetBottom - y);
    return para;
  }

  void _placeFlowVisual(OfficeVisual visual, _Flow flow) {
    final placement = _layoutVisual(
      visual,
      flow.section,
      flow.pages,
      flow.current,
      flow.currentFrames,
      flow.pageIndex,
      flow.y,
      originX: flow.originX,
      maxWidthOverride: flow.colWidth,
      flow: flow,
    );
    flow.y = placement.y;
    flow.pageIndex = placement.pageIndex;
  }

  ({double y, int pageIndex}) _layoutVisual(
    OfficeVisual visual,
    WmlSection section,
    List<LaidOutPage> pages,
    List<LaidOutLine> current,
    List<LaidOutBox> currentFrames,
    int pageIndex,
    double y, {
    double? originX,
    double? maxWidthOverride,
    double? maxHeightOverride,
    _Flow? flow,
    bool allowBreak = true,
  }) {
    final double maxW = maxWidthOverride ?? section.contentWidth;
    final bool absolute =
        visual.picture.wrap == PictureWrap.behind ||
        visual.picture.wrap == PictureWrap.inFront;
    double fittedWidth(double referenceWidth) {
      final limit = visual.picture.horizontalReference?.isSideMargin == true
          ? section.pageSize.width
          : referenceWidth;
      return visual.width.clamp(math.min(24, limit), limit);
    }

    (double, double) bounds(double x, double width, int index) =>
        _pictureHorizontalBounds(visual, section, x, width, index);
    final pageHorizontal =
        absolute &&
        visual.picture.horizontalReference != PictureHorizontalReference.column;
    var (referenceX, referenceWidth) = pageHorizontal
        ? bounds(0, section.pageSize.width, pageIndex)
        : bounds(originX ?? section.margins.left, maxW, pageIndex);
    var width = fittedWidth(referenceWidth);
    final (referenceY, heightLimit) = _pictureVerticalBounds(
      visual,
      section,
      0,
      absolute
          ? section.pageSize.height
          : maxHeightOverride ?? section.contentHeight,
    );
    final double height = _heightAt(
      visual,
      width,
    ).clamp(math.min(24, heightLimit), heightLimit);
    if (absolute || visual.picture.hasFixedVerticalReference) {
      final x = _insidePage(
        _pictureX(visual, referenceX, referenceWidth, width, pageIndex),
        width,
        section,
      );
      currentFrames.add(
        _visualBox(
          visual,
          x,
          _pictureY(visual, referenceY, heightLimit, height),
          width,
          height,
          horizontalOffsetOrigin: referenceX,
          docxHorizontalOffset: visual.picture.needsDocxHorizontalOffset
              ? x - referenceX
              : null,
        ),
      );
      return (y: y, pageIndex: pageIndex);
    }
    final bool atTop =
        allowBreak && (y - section.margins.bodyTopInset).abs() < 0.5;
    final topBottom =
        visual.isPicture && visual.picture.wrap == PictureWrap.topAndBottom;
    final above = topBottom ? visual.picture.wrapDistT : 0.0;
    final below = topBottom ? visual.picture.wrapDistB : 0.0;
    // Top-and-bottom wrapping uses the authored clearances. The extra block
    // spacing used for ordinary visuals would enlarge the ODT/Word wrap band.
    var anchorY = y;
    var cursorY = topBottom
        ? anchorY + (atTop ? visual.offsetY : math.max(visual.offsetY, above))
        : atTop
        ? anchorY
        : anchorY + 8 + visual.offsetY;
    var idx = pageIndex;
    final startColumn = flow?.columnIndex;
    var x0 = _pictureX(visual, referenceX, referenceWidth, width, idx);
    while (allowBreak &&
        cursorY + height > (flow?.columnLimit ?? _bodyBottom(section, idx)) &&
        (current.isNotEmpty ||
            currentFrames.isNotEmpty ||
            _noteReserve(idx) > 0)) {
      if (flow != null) {
        flow.y = cursorY;
        flow.nextColumn();
        anchorY = flow.y;
        cursorY = anchorY + (topBottom ? visual.offsetY : 0);
        idx = flow.pageIndex;
        (referenceX, referenceWidth) = bounds(flow.originX, flow.colWidth, idx);
        width = fittedWidth(referenceWidth);
        x0 = _pictureX(visual, referenceX, referenceWidth, width, idx);
      } else {
        pages.add(
          _makePage(
            section,
            idx,
            current,
            currentFrames,
            sectionIndex: pages.isEmpty ? 0 : pages.last.sectionIndex,
            firstInSection: false,
          ),
        );
        current.clear();
        currentFrames.clear();
        idx++;
        (referenceX, referenceWidth) = bounds(
          originX ?? section.margins.left,
          maxW,
          idx,
        );
        width = fittedWidth(referenceWidth);
        x0 = _pictureX(visual, referenceX, referenceWidth, width, idx);
        anchorY = section.margins.bodyTopInset;
        cursorY = anchorY + (topBottom ? visual.offsetY : 0);
      }
    }
    currentFrames.add(
      _visualBox(
        visual,
        x0,
        cursorY,
        width,
        height,
        horizontalOffsetOrigin: referenceX,
        docxHorizontalOffset: visual.picture.needsDocxHorizontalOffset
            ? x0 - referenceX
            : null,
      ),
    );
    if (flow != null && _wrapsPicture(visual)) {
      // Text follows the drawing's anchor and uses the free band alongside it.
      return (
        y: idx == pageIndex && flow.columnIndex == startColumn
            ? y
            : flow.columnTop,
        pageIndex: idx,
      );
    }
    return (
      y: topBottom
          ? math.max(anchorY, cursorY + height + below)
          : cursorY + height + 10,
      pageIndex: idx,
    );
  }

  static double _pictureAnchorX(LaidOutLine line, int offset) {
    LaidOutGlyph? preceding;
    LaidOutGlyph? following;
    for (final glyph in line.glyphs) {
      final start = glyph.glyph.logicalIndex;
      final end = glyph.logicalEnd;
      if (start <= offset && offset < end && glyph.displayOffset == 0) {
        final fraction = (offset - start) / (end - start);
        final leading = glyph.glyph.level.isEven ? fraction : 1 - fraction;
        return glyph.x - glyph.paintDx + glyph.advance * leading;
      }
      if (end <= offset && (preceding == null || end > preceding.logicalEnd)) {
        preceding = glyph;
      }
      if (start > offset &&
          (following == null || start < following.glyph.logicalIndex)) {
        following = glyph;
      }
    }
    // A nonprinting source position can fall between glyphs. Follow the
    // next glyph's leading edge, or the last logical glyph's trailing edge.
    final glyph = following ?? preceding;
    if (glyph == null) return line.x;
    final useRightEdge = (following != null) == glyph.glyph.level.isOdd;
    return glyph.x - glyph.paintDx + (useRightEdge ? glyph.advance : 0);
  }

  LaidOutBox _paragraphPictureBox(
    OfficeVisual picture,
    _Flow flow,
    double y, {
    double? paragraphY,
    double? characterX,
    required WmlIndent indent,
  }) {
    final absolute =
        picture.picture.wrap == PictureWrap.behind ||
        picture.picture.wrap == PictureWrap.inFront;
    final section = flow.section;
    final horizontalReference = picture.picture.horizontalReference;
    final paragraphMargin = horizontalReference?.isParagraphMargin == true;
    final pageHorizontal =
        absolute &&
        horizontalReference != PictureHorizontalReference.column &&
        !paragraphMargin;
    final (normalX, normalWidth) = _pictureHorizontalBounds(
      picture,
      section,
      pageHorizontal ? 0 : flow.originX,
      pageHorizontal ? section.pageSize.width : flow.colWidth,
      flow.pageIndex,
    );
    final paragraphSide = horizontalReference?.onPage(
      flow.pageIndex,
      mirrored: picture.picture.mirrorsHorizontalPosition,
    );
    final (referenceX, referenceWidth) = switch (paragraphSide) {
      PictureHorizontalReference.paragraphStartMargin => (
        flow.originX,
        indent.left.clamp(0, flow.colWidth).toDouble(),
      ),
      PictureHorizontalReference.paragraphEndMargin => (
        flow.originX + flow.colWidth - indent.right.clamp(0, flow.colWidth),
        indent.right.clamp(0, flow.colWidth).toDouble(),
      ),
      _ => (normalX, normalWidth),
    };
    final useParagraphIndent =
        picture.picture.horizontalAlignmentUsesParagraphIndent &&
        picture.picture.horizontalReference ==
            PictureHorizontalReference.column;
    final horizontalOrigin =
        characterX ?? (referenceX + (useParagraphIndent ? indent.left : 0));
    final alignmentWidth = useParagraphIndent
        ? math.max(1.0, referenceWidth - indent.left - indent.right)
        : referenceWidth;
    final maxWidth = paragraphMargin
        ? flow.colWidth
        : horizontalReference?.isSideMargin == true
        ? section.pageSize.width
        : alignmentWidth;
    final verticalReference = picture.picture.verticalReference;
    final (referenceY, maxHeight) = _pictureVerticalBounds(
      picture,
      section,
      switch (verticalReference) {
        PictureVerticalReference.paragraph => paragraphY ?? y,
        PictureVerticalReference.line => y,
        _ => absolute ? 0 : y,
      },
      absolute ? section.pageSize.height : section.contentHeight,
    );
    final preserveExtent =
        absolute && (horizontalReference != null || verticalReference != null);
    double fitExtent(double size, double limit) {
      // Small pictures keep their authored footprint, including for wrap.
      if (picture.isPicture && size > 0) {
        return preserveExtent && !fitsNarrowPages
            ? size
            : math.min(size, limit);
      }
      return size.clamp(math.min(24, limit), limit);
    }

    final width = fitExtent(picture.width, maxWidth);
    final height = fitExtent(_heightAt(picture, width), maxHeight);
    final x = _insidePage(
      _pictureX(
        picture,
        horizontalOrigin,
        // Character alignment uses the anchor position as a zero-width
        // reference.
        characterX == null ? alignmentWidth : 0,
        width,
        flow.pageIndex,
      ),
      width,
      section,
    );
    final docxOrigin =
        characterX ??
        (paragraphMargin ||
                horizontalReference == PictureHorizontalReference.column
            ? flow.originX
            : normalX);
    return _visualBox(
      picture,
      x,
      _pictureY(picture, referenceY, maxHeight, height),
      width,
      height,
      paragraphAnchor: true,
      horizontalOffsetOrigin: horizontalOrigin,
      docxHorizontalOffset: picture.picture.needsDocxHorizontalOffset
          ? x - docxOrigin
          : null,
    );
  }

  static (double, double) _pictureHorizontalBounds(
    OfficeVisual picture,
    WmlSection section,
    double defaultX,
    double defaultWidth,
    int pageIndex,
  ) => switch (picture.picture.horizontalReference?.onPage(pageIndex)) {
    PictureHorizontalReference.page => (0, section.pageSize.width),
    PictureHorizontalReference.margin => (
      section.margins.left,
      section.contentWidth,
    ),
    PictureHorizontalReference.leftMargin => (0, section.margins.left),
    PictureHorizontalReference.rightMargin => (
      section.pageSize.width - section.margins.right,
      section.margins.right,
    ),
    _ => (defaultX, defaultWidth),
  };

  static (double, double) _pictureVerticalBounds(
    OfficeVisual picture,
    WmlSection section,
    double defaultY,
    double defaultHeight,
  ) => switch (picture.picture.verticalReference) {
    PictureVerticalReference.page => (0, section.pageSize.height),
    PictureVerticalReference.margin => (
      section.margins.bodyTopInset,
      section.contentHeight,
    ),
    PictureVerticalReference.paragraph ||
    PictureVerticalReference.line ||
    null => (defaultY, defaultHeight),
  };

  static double _pictureX(
    OfficeVisual picture,
    double referenceX,
    double referenceWidth,
    double width,
    int pageIndex,
  ) {
    final adjustment = picture.picture;
    // The first physical page is the right-hand (odd-numbered) page.
    final oddPage = pageIndex.isEven;
    return referenceX +
        switch ((adjustment.horizontalAlignment, oddPage)) {
          (PictureHorizontalAlignment.left, _) ||
          (PictureHorizontalAlignment.inside, true) ||
          (PictureHorizontalAlignment.outside, false) =>
            adjustment.horizontalAlignmentUsesWrapDistance
                ? adjustment.wrapDistL
                : 0,
          (PictureHorizontalAlignment.center, _) =>
            (referenceWidth - width) / 2,
          (PictureHorizontalAlignment.right, _) ||
          (PictureHorizontalAlignment.inside, false) ||
          (PictureHorizontalAlignment.outside, true) =>
            referenceWidth -
                width -
                (adjustment.horizontalAlignmentUsesWrapDistance
                    ? adjustment.wrapDistR
                    : 0),
          (null, false) when adjustment.mirrorsHorizontalOffset =>
            referenceWidth - width - picture.offsetX,
          (null, _) => picture.offsetX,
        };
  }

  /// The height that keeps the proportions of [visual] when a narrow page
  /// leaves it only [width].
  double _heightAt(OfficeVisual visual, double width) =>
      fitsNarrowPages && visual.width > width
      ? visual.height * width / visual.width
      : visual.height;

  double _insidePage(double x, double width, WmlSection section) =>
      fitsNarrowPages
      ? x.clamp(0, math.max(0, section.pageSize.width - width))
      : x;

  static double _pictureY(
    OfficeVisual picture,
    double referenceY,
    double referenceHeight,
    double height,
  ) {
    final adjustment = picture.picture;
    if (adjustment.verticalReference == PictureVerticalReference.line) {
      return referenceY +
          (adjustment.verticalAlignment?.offsetFromLineTop(height) ??
              picture.offsetY);
    }
    return referenceY +
        switch (adjustment.verticalAlignment) {
          PictureVerticalAlignment.top =>
            picture.picture.verticalAlignmentUsesWrapDistance
                ? picture.picture.wrapDistT
                : 0,
          PictureVerticalAlignment.center => (referenceHeight - height) / 2,
          PictureVerticalAlignment.bottom =>
            referenceHeight -
                height -
                (picture.picture.verticalAlignmentUsesWrapDistance
                    ? picture.picture.wrapDistB
                    : 0),
          null => picture.offsetY,
        };
  }

  LaidOutBox _visualBox(
    OfficeVisual visual,
    double x,
    double y,
    double width,
    double height, {
    bool paragraphAnchor = false,
    double? horizontalOffsetOrigin,
    double? docxHorizontalOffset,
  }) {
    return LaidOutBox(
      x: x,
      y: y,
      width: width,
      height: height,
      fillColor: visual.isPicture ? null : 'FFFFFF',
      // Charts draw their frame themselves.
      strokeColor: visual.isPicture || visual.isChart ? '' : '8FAADC',
      kind: visual.isDiagram
          ? LaidOutBoxKind.diagram
          : visual.kind == OfficeVisualKind.picture
          ? LaidOutBoxKind.picture
          : LaidOutBoxKind.chart,
      visual: visual,
      isParagraphAnchoredPicture: paragraphAnchor,
      pictureHorizontalOffsetOrigin: horizontalOffsetOrigin,
      pictureColumnOffset:
          visual.picture.horizontalReference?.isParagraphMargin == true
          ? docxHorizontalOffset
          : null,
      pictureDocxHorizontalOffset: docxHorizontalOffset,
    );
  }

  ({double y, int pageIndex}) _layoutEquation(
    WmlEquation equation,
    WmlSection section,
    List<LaidOutPage> pages,
    List<LaidOutLine> current,
    List<LaidOutBox> currentFrames,
    int pageIndex,
    double y,
  ) {
    final LaidOutOmml omml = OmmlLayout.layout(equation.math, fontSize: 16);
    final double width = math.min(
      section.contentWidth,
      math.max(72, omml.width),
    );
    final double height = math.max(28, omml.height);
    var cursorY = y + 8;
    var idx = pageIndex;
    while (cursorY + height > _bodyBottom(section, idx) &&
        (current.isNotEmpty ||
            currentFrames.isNotEmpty ||
            _noteReserve(idx) > 0)) {
      pages.add(
        _makePage(
          section,
          idx,
          current,
          currentFrames,
          sectionIndex: pages.isEmpty ? 0 : pages.last.sectionIndex,
          firstInSection: false,
        ),
      );
      current.clear();
      currentFrames.clear();
      idx++;
      cursorY = section.margins.bodyTopInset;
    }
    final double x = equation.math.display == OmmlDisplay.display
        ? section.margins.left + (section.contentWidth - width) / 2
        : section.margins.left;
    currentFrames.add(
      LaidOutBox(
        x: x,
        y: cursorY,
        width: width,
        height: height,
        fillColor: 'F7FBFF',
        strokeColor: '8FAADC',
        kind: LaidOutBoxKind.equation,
        equation: equation,
        omml: omml,
      ),
    );
    return (y: cursorY + height + 10, pageIndex: idx);
  }

  static double _lineHeight(
    WmlParagraphProps props,
    FontMetrics? metrics,
    double fontSize,
  ) {
    // Use the face's typographic line spacing, not its clipping extents plus
    // a global multiplier. WinAscent/Descent can include rare glyphs well
    // outside a normal line (notably Aptos), and a 10% margin accumulates
    // enough drift to change page breaks. Preserve the historical estimate
    // only when no real face is available; it is not native-qualified.
    final double single = metrics == null
        ? fontSize * 1.32
        : metrics.typographicLineHeight;
    switch (props.lineSpacingRule) {
      case WmlLineSpacingRule.exact:
        return props.lineSpacing;
      case WmlLineSpacingRule.atLeast:
        return single > props.lineSpacing ? single : props.lineSpacing;
      case WmlLineSpacingRule.auto:
        return single * props.lineSpacing;
    }
  }

  LaidOutPage _makePage(
    WmlSection section,
    int index,
    List<LaidOutLine> lines,
    List<LaidOutBox> frames, {
    required int sectionIndex,
    required bool firstInSection,
  }) {
    final List<LaidOutLine> headerLines = _chromeLines(
      section,
      index + 1,
      section.headerForPage(index + 1, firstInSection: firstInSection),
      isFooter: false,
    );
    final List<LaidOutLine> footerLines = _chromeLines(
      section,
      index + 1,
      section.footerForPage(index + 1, firstInSection: firstInSection),
      isFooter: true,
    );
    final double headerH = _chromeBandHeight(
      lines: headerLines,
      fallback: math.max(section.margins.header, section.margins.bodyTopInset),
      pageHeight: section.pageSize.height,
      footer: false,
    );
    final double footerH = _chromeBandHeight(
      lines: footerLines,
      fallback: math.max(
        section.margins.footer,
        section.margins.bodyBottomInset,
      ),
      pageHeight: section.pageSize.height,
      footer: true,
    );
    final LaidOutPage page = LaidOutPage(
      index: index,
      sectionIndex: sectionIndex,
      width: section.pageSize.width,
      height: section.pageSize.height,
      lines: List<LaidOutLine>.from(lines),
      frames: <LaidOutBox>[
        ...frames,
        ..._chromeVisualFrames(
          section,
          index + 1,
          firstInSection: firstInSection,
          isFooter: false,
        ),
        ..._chromeVisualFrames(
          section,
          index + 1,
          firstInSection: firstInSection,
          isFooter: true,
        ),
      ],
      header: headerLines,
      footer: footerLines,
      headerBand: LaidOutBand(
        left: 0,
        top: 0,
        width: section.pageSize.width,
        height: headerH,
      ),
      footerBand: LaidOutBand(
        left: 0,
        top: section.pageSize.height - footerH,
        width: section.pageSize.width,
        height: footerH,
      ),
    );
    page._origin = _PageOrigin(
      section,
      sectionIndex,
      firstInSection,
      frames.length,
    );
    _attachNotes(page, section);
    _attachLineNumbers(page, section);
    return page;
  }

  void _padSectionBreak(
    WmlSection section,
    List<LaidOutPage> pages,
    int sectionIndex,
  ) {
    if (sectionIndex == 0) {
      return;
    }
    switch (section.breakKind) {
      case WmlSectionBreakKind.continuous:
        return;
      case WmlSectionBreakKind.oddPage:
        while ((pages.length + 1).isEven) {
          pages.add(
            _makePage(
              section,
              pages.length,
              <LaidOutLine>[],
              <LaidOutBox>[],
              sectionIndex: sectionIndex,
              firstInSection: pages.every(
                (LaidOutPage p) => p.sectionIndex != sectionIndex,
              ),
            ),
          );
        }
      case WmlSectionBreakKind.evenPage:
        while ((pages.length + 1).isOdd) {
          pages.add(
            _makePage(
              section,
              pages.length,
              <LaidOutLine>[],
              <LaidOutBox>[],
              sectionIndex: sectionIndex,
              firstInSection: pages.every(
                (LaidOutPage p) => p.sectionIndex != sectionIndex,
              ),
            ),
          );
        }
      case WmlSectionBreakKind.nextPage:
        return;
    }
  }

  void _attachNotes(LaidOutPage page, WmlSection section) {
    final reservation = _notePages[page.index];
    if (reservation == null) return;
    final separator = _layoutDoc?.footnoteSeparator;
    final reservationTop = _bodyBottom(section, page.index);
    var y = reservationTop + _footnoteSeparatorHeight;
    if (separator != null) {
      if (separator.visible) {
        final width = section.contentWidth * separator.relativeWidth;
        final remaining = section.contentWidth - width;
        final x =
            section.margins.left +
            switch (separator.alignment) {
              WmlFootnoteSeparatorAlignment.left => 0.0,
              WmlFootnoteSeparatorAlignment.center => remaining / 2,
              WmlFootnoteSeparatorAlignment.right => remaining,
            };
        page.frames.add(
          LaidOutBox(
            x: x,
            y: reservationTop + separator.beforeSpacing,
            width: width,
            height: separator.thickness,
            fillColor: separator.color.toRadixString(16).padLeft(6, '0'),
            // A filled rectangle is the separator itself. Stroking its
            // outline would paint outside the reserved thickness in PDF.
            strokeColor: '',
            kind: LaidOutBoxKind.footnote,
            isNoteContent: true,
          ),
        );
      }
    } else if (_layoutDoc?.sourceFootnoteSeparatorsPresent != false &&
        _layoutDoc?.sourceBlankFootnoteSeparators != true) {
      page.frames.add(
        LaidOutBox(
          x: section.margins.left,
          y: y - 4,
          width: section.contentWidth,
          height: 0.6,
          fillColor: '888888',
          strokeColor: '888888',
          kind: LaidOutBoxKind.footnote,
          isNoteContent: true,
        ),
      );
    }
    for (final _NoteSlice slice in reservation.slices) {
      slice.paintInto(page, y);
      y += slice.height;
    }
  }

  void _attachLineNumbers(LaidOutPage page, WmlSection section) {
    if (!section.lineNumbers) {
      return;
    }
    var n = 1;
    for (final LaidOutLine line in page.lines) {
      page.frames.add(
        LaidOutBox(
          x: math.max(4, section.margins.left - 18),
          y: line.y,
          width: 16,
          height: line.height,
          fillColor: '',
          strokeColor: '',
          kind: LaidOutBoxKind.lineNumber,
          paragraphIndex: n,
        ),
      );
      n++;
    }
  }

  void _appendEndnotes(WmlDocument document, List<LaidOutPage> pages) {
    // Temporary table-row documents inherit labels, but never own the outer
    // document's note stories. Only append definitions belonging to this story.
    final owned = document.endnotes.toSet();
    if (owned.isEmpty) return;
    // Numbering retains orphan definitions for repair. The visual-only path
    // must not turn those (or ambiguous duplicate IDs) into visible notes.
    final definitions = <int, WmlNote?>{};
    for (final note in document.endnotes) {
      definitions[note.id] = definitions.containsKey(note.id) ? null : note;
    }
    final referenced = <WmlNote>{};
    void collectReferences(Iterable<WmlBlock> blocks) {
      // Match WordNoteNumbering's body sequence. Frames and generated TOC
      // paragraphs are separate stories, even though document.paragraphs
      // exposes them to ordinary editing operations.
      for (final block in WordTree.visibleBlocks(blocks)) {
        if (block is WmlParagraph) {
          for (final run in block.inlines.whereType<WmlRun>()) {
            if (run.noteRefEndnote) {
              if (definitions[run.noteRefId] case final WmlNote note) {
                referenced.add(note);
              }
            }
          }
        } else if (block is WmlTable) {
          for (final row in block.rows) {
            for (final cell in row.cells) {
              collectReferences(cell.blocks);
            }
          }
        }
      }
    }

    for (final section in document.sections) {
      collectReferences(section.blocks);
    }
    final List<WmlNote> notes = <WmlNote>[
      for (final WmlNote note in _noteNumbering!.notes)
        if (owned.contains(note) &&
            (note.text.trim().isNotEmpty ||
                (referenced.contains(note) && note.visuals.isNotEmpty) ||
                note.addReference ||
                note.hasReferenceMarkers))
          note,
    ];
    if (notes.isEmpty || pages.isEmpty) {
      return;
    }
    final WmlSection section = document.sections.last;
    final LaidOutPage last = pages.last;
    var y = last.lines.isEmpty
        ? section.margins.bodyTopInset
        : last.lines.last.y + last.lines.last.height + 16;
    for (final LaidOutBox frame in last.frames) {
      if (!frame.isNoteContent) {
        y = math.max(y, frame.y + frame.height + 12);
      }
    }
    LaidOutPage target = pages.last;
    var bottom = section.pageSize.height - section.margins.bodyBottomInset;
    for (final LaidOutBox frame in target.frames) {
      if (frame.kind == LaidOutBoxKind.footnote) {
        bottom = math.min(bottom, frame.y - 4);
      }
    }
    void ensureRoom(double height) {
      if (y + height <= bottom) {
        return;
      }
      target = _makePage(
        section,
        pages.length,
        <LaidOutLine>[],
        <LaidOutBox>[],
        sectionIndex: document.sections.length - 1,
        firstInSection: false,
      );
      pages.add(target);
      y = section.margins.bodyTopInset;
      bottom = section.pageSize.height - section.margins.bodyBottomInset;
    }

    ensureRoom(32);
    target.notes.add(
      LaidOutLine(
        glyphs: const <LaidOutGlyph>[],
        x: section.margins.left,
        y: y,
        width: section.contentWidth,
        height: 16,
        pageIndex: target.index,
        justification: WmlJustification.left,
        overlayText: 'Endnotes',
        overlayBold: true,
        overlaySize: 12,
      ),
    );
    y += 18;
    for (final WmlNote note in notes) {
      final _NoteStory story = _story(note, section);
      var start = 0.0;
      while (start < story.height - 0.01) {
        double end = story.cut(start, bottom - y);
        if (end <= start + 0.01) {
          ensureRoom(bottom - y + 1);
          end = story.cut(start, bottom - y);
          if (end <= start + 0.01) {
            throw StateError('Endnote content taller than a page');
          }
        }
        final _NoteSlice slice = _NoteSlice(
          story,
          start,
          end,
          section,
          document.sections.length - 1,
        );
        slice.paintInto(target, y);
        y += slice.height;
        start = end;
      }
    }
  }

  List<LaidOutLine> _chromeLines(
    WmlSection section,
    int pageNumber,
    List<WmlParagraph> story, {
    required bool isFooter,
  }) {
    if (story.isEmpty) {
      return <LaidOutLine>[];
    }
    final double y = isFooter ? 0 : math.max(8, section.margins.header);
    final List<LaidOutLine> lines = <LaidOutLine>[];
    final ordinary = _WordChromeFlow();
    final frames = <_WordChromeFlow>[];
    final fieldResults = <bool>[];
    _WordChromeFlow? activeFrame;
    var unanchored = 0;
    for (int i = 0; i < story.length; i++) {
      final WmlParagraph paragraph = story[i];
      final props = paragraph.properties;
      final frame = _WordChromeFrame.read(props.sourcePropertiesXml);
      if (frame == null) {
        activeFrame = null;
      } else if (activeFrame?.frame?.key != frame.key) {
        activeFrame = _WordChromeFlow(frame: frame);
        frames.add(activeFrame);
      }
      final flow = activeFrame ?? ordinary;
      final box =
          frame?.horizontalBox(section, pageNumber) ??
          (left: section.margins.left, width: section.contentWidth);
      final WmlDocument? doc = _layoutDoc;
      final String source = paragraph.text.replaceAll('\uFFFC', ' ');
      final String raw = source.trim();
      if (isFooter || frame != null) {
        for (final boundary
            in paragraph.inlines.whereType<WmlFieldBoundary>()) {
          switch (boundary.kind) {
            case WmlFieldBoundaryKind.begin:
              fieldResults.add(false);
            case WmlFieldBoundaryKind.separate:
              if (fieldResults.isNotEmpty) fieldResults.last = true;
            case WmlFieldBoundaryKind.end:
              if (fieldResults.isNotEmpty) fieldResults.removeLast();
            case WmlFieldBoundaryKind.instruction:
              break;
          }
        }
        // A field instruction can span native paragraphs. Its code-only
        // prefix does not create an empty line in the positioned result.
        if (frame != null && raw.isEmpty && fieldResults.contains(false)) {
          continue;
        }
      }
      final WmlRunProps run =
          (frame != null && raw.isEmpty ? props.importedParagraphMark : null) ??
          WmlRunEdit.propsAt(paragraph, 0);
      final int rawStart = source.length - source.trimLeft().length;
      final String text;
      var generated = false;
      if (doc != null &&
          (paragraph.properties.pageNumberField ||
              paragraph.properties.fieldInstruction != null)) {
        final String resolved = WordFields.chromeText(
          paragraph,
          document: doc,
          pageNumber: pageNumber,
          pageCount: math.max(pageNumber, 1),
        );
        text = resolved.isEmpty ? raw : resolved;
        generated = true;
      } else if (_isStandaloneChromePageField(paragraph)) {
        text = '$pageNumber';
        generated = true;
      } else {
        text = raw;
      }
      // These overlay lines have no glyphs. Their character positions must
      // map to the untrimmed source, not to a body paragraph or a repeated
      // label elsewhere in the same header/footer. Generated labels expose
      // no authored offsets, even when their cache happens to match the text.
      final offsets = List<int?>.generate(
        text.length + 1,
        (index) => generated ? null : rawStart + index,
      );
      final size = run.fontSizePoints > 0 ? run.fontSizePoints : 11.0;
      final point = text.isEmpty ? 0x20 : text.runes.first;
      final font = _faceFor(point, run);
      final metrics =
          measureFont?.call(point, size, run) ??
          (font == null ? null : FontMetrics(font: font, fontSizePoints: size));
      final height = _lineHeight(props, metrics, size);
      final ascent = metrics?.typographicAscender ?? size * 0.8;
      final naturalHeight = metrics?.typographicLineHeight ?? size * 1.32;
      final baseline = switch (props.lineSpacingRule) {
        WmlLineSpacingRule.exact => height * 0.8,
        WmlLineSpacingRule.atLeast => ascent + height - naturalHeight,
        WmlLineSpacingRule.auto => ascent,
      };
      flow.height += props.spacingBefore;
      if (flow.previousParagraph case final previous?) {
        flow.height -= _paragraphGapOverlap(_afterParagraph(previous), props);
      }
      flow.previousParagraph = props;
      if (frame == null) {
        while (unanchored < frames.length) {
          frames[unanchored++].textAnchor = flow.height;
        }
      }
      final String overlayColor = run.color.isEmpty ? '222222' : run.color;
      void addLine(String label, List<int?> mapping, WmlJustification align) {
        final double width = label.isEmpty
            ? box.width
            : label.runes.fold(
                0.0,
                (sum, rune) => sum + _advanceOf(rune, size, 0.52, run),
              );
        final double x = switch (align) {
          WmlJustification.center =>
            frame == null
                ? (section.pageSize.width - width) / 2
                : box.left + (box.width - width) / 2,
          WmlJustification.right => box.left + box.width - width,
          _ => box.left,
        };
        final line = LaidOutLine(
          glyphs: <LaidOutGlyph>[],
          x: x,
          y: (frame == null ? y : 0) + flow.height,
          width: width,
          height: height,
          pageIndex: pageNumber - 1,
          paragraphIndex: i,
          sourceParagraph: paragraph,
          sourceText: source,
          proofingOffsets: mapping,
          justification: align,
          isFooter: isFooter,
          overlayText: label,
          overlayColor: overlayColor,
          overlaySize: size,
          overlayBold: run.bold,
          overlayBaseline: baseline,
          hyperlink: WordLink.firstIn(paragraph),
          boxX: box.left,
          boxWidth: box.width,
        );
        flow.lines.add(line);
        lines.add(line);
      }

      final List<String> tabParts = text.split('\t');
      if (tabParts.length >= 2) {
        final parts = <({String text, List<int?> offsets})>[];
        var partStart = 0;
        for (final part in tabParts) {
          final trimmed = part.trim();
          final leading = part.length - part.trimLeft().length;
          parts.add((
            text: trimmed,
            offsets: offsets.sublist(
              partStart + leading,
              partStart + leading + trimmed.length + 1,
            ),
          ));
          partStart += part.length + 1;
        }
        final left = parts.first;
        final mid = parts.length >= 3
            ? parts[1]
            : (text: '', offsets: <int?>[null]);
        final ({String text, List<int?> offsets}) right;
        if (parts.length >= 3) {
          final rightParts = parts.sublist(2);
          final rightOffsets = <int?>[];
          for (var j = 0; j < rightParts.length; j++) {
            if (j > 0) rightOffsets.add(null); // Presentation-only join space.
            rightOffsets.addAll(
              rightParts[j].offsets.take(rightParts[j].text.length),
            );
          }
          rightOffsets.add(rightParts.last.offsets.last);
          right = (
            text: rightParts.map((part) => part.text).join(' '),
            offsets: rightOffsets,
          );
        } else {
          right = parts.last;
        }
        void addPart(
          ({String text, List<int?> offsets}) part,
          WmlJustification align,
        ) {
          if (part.text.isNotEmpty) {
            addLine(part.text, part.offsets, align);
          }
        }

        addPart(left, WmlJustification.left);
        addPart(mid, WmlJustification.center);
        addPart(right, WmlJustification.right);
      } else {
        addLine(
          text,
          offsets,
          frame?.width == null
              ? frame?.alignmentForPage(pageNumber) ?? props.justification
              : props.justification,
        );
      }
      flow.height += height + props.spacingAfter;
    }
    final top = isFooter
        ? section.pageSize.height - section.margins.footer - ordinary.height
        : y;
    if (isFooter) {
      for (final line in ordinary.lines) {
        line._y += top;
      }
    }
    for (final flow in frames) {
      final frame = flow.frame!;
      final origin = switch (frame.vertical) {
        'page' => 0.0,
        'margin' => section.margins.bodyTopInset,
        _ => top + (flow.textAnchor ?? (isFooter ? -flow.height : 0)),
      };
      for (final line in flow.lines) {
        line._y += origin + frame.y;
      }
    }
    return lines;
  }

  static double _chromeBandHeight({
    required List<LaidOutLine> lines,
    required double fallback,
    required double pageHeight,
    required bool footer,
  }) {
    var height = math.max(fallback, 28);
    for (final LaidOutLine line in lines) {
      height = math.max(
        height,
        footer ? pageHeight - line.y + 6 : line.y + line.height + 6,
      );
    }
    return height.clamp(28, pageHeight * 0.35).toDouble();
  }
}
