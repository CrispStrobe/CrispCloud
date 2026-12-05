part of 'word_layout.dart';

const _cellBorderUnits = 100000;

typedef _CellBorderSpan = ({
  WmlCellEdge side,
  double start,
  double end,
  _VisibleInk ink,
});

typedef _HorizontalBorderPartition = ({
  List<WordTableBorderSection> sections,
  bool authored,
  bool? direct,
});

typedef _BorderReplacement = ({int start, int end, _VisibleInk? ink});

typedef _CellBorderOverride = ({
  int start,
  int end,
  bool enabled,
  bool? direct,
  WmlCellBorder? border,
});

class _CellEdge {
  _CellEdge({
    required this.box,
    required this.side,
    required this.start,
    required this.end,
    required this.order,
    required this.direct,
    this.override,
    this.partitioned = false,
  });

  final LaidOutBox box;
  final WmlCellEdge side;
  final int start;
  final int end;
  final int order;
  final bool? direct;
  final _CellBorderOverride? override;
  final bool partitioned;
  List<_BorderReplacement>? replacements;

  bool get blocksOpposingStroke =>
      direct == false &&
      (override == null ? box.cellBorders[side] : override!.border)?.style !=
          'none';

  _VisibleInk? get ink => override == null
      ? _visibleEdge(box, side)
      : override!.enabled
      ? _edgeInk(box, side, override!.border)
      : null;

  void replace(int start, int end, _VisibleInk? ink) {
    (replacements ??= []).add((start: start, end: end, ink: ink));
  }
}

// Quantize shared coordinates to absorb floating-point layout differences
// between the two cells meeting at a boundary.
int _borderCoordinate(double value) => (value * _cellBorderUnits).round();

// Convert against the displayed cell. A terminal continuation may have
// different row spacing from the merged box that paints its bottom border.
List<_CellBorderOverride> _layoutHorizontalBorderSections(
  _HorizontalBorderPartition partition,
  LaidOutBox box,
  List<double> columns, {
  required bool rtl,
  required bool inherited,
}) {
  final result = <_CellBorderOverride>[];
  final gridColumn = box.tableGridCol!;
  final leftInset = box.tableCellInsetLeft;
  final columnWidth = box.width + leftInset + box.tableCellInsetRight;
  final direct = partition.direct;
  var leading = 0.0;
  for (final section in partition.sections) {
    var trailing = leading;
    for (var col = section.start; col < section.end; col++) {
      trailing += columns[(gridColumn + col).clamp(0, columns.length - 1)];
    }
    final start = (rtl ? columnWidth - trailing : leading) - leftInset;
    final end = (rtl ? columnWidth - leading : trailing) - leftInset;
    final visible = WordTableBorderCascade.visible(section.border);
    result.add((
      start: _borderCoordinate(box.x + start.clamp(0, box.width)),
      end: _borderCoordinate(box.x + end.clamp(0, box.width)),
      enabled: visible ?? direct ?? inherited,
      direct: visible ?? direct,
      border:
          section.border ??
          (direct == false ? const WmlCellBorder(style: 'none') : null),
    ));
    leading = trailing;
  }
  return rtl ? result.reversed.toList() : result;
}

void _applyMergeBorderOverrides(
  WmlTable table,
  List<LaidOutBox> fragments,
  LaidOutBox merged,
  bool terminalSlice,
  int originRow,
  int originColumn,
  WordTableBorderCascade borderCascade,
) {
  void add(
    WmlCellEdge side,
    bool? enabled,
    WmlCellBorder? border,
    double start,
    double end,
  ) {
    if (enabled == null || end <= start) return;
    final sections = (merged._cellBorderOverrides ??= {}).putIfAbsent(
      side,
      () => [],
    );
    sections.add((
      start: _borderCoordinate(start),
      end: _borderCoordinate(end),
      enabled: enabled,
      direct: enabled,
      border: border,
    ));
  }

  for (final fragment in fragments) {
    final cell = table.rows[fragment.tableRow!].cells[fragment.tableCol!];
    if (cell.vMerge != WmlVMerge.cont) continue;
    final terminal = terminalSlice && identical(fragment, fragments.last);
    final styled = borderCascade.continuationAt(
      fragment.tableRow!,
      fragment.tableCol!,
      originRow: originRow,
      originColumn: originColumn,
      terminal: terminal,
    );
    void edge(WmlCellEdge side, bool? direct, double start, double end) {
      final border = styled[side];
      add(
        side,
        WordTableBorderCascade.visible(border) ?? direct,
        border ?? cell.borders[side],
        start,
        end,
      );
    }

    final end = fragment.y + fragment.height;
    edge(WmlCellEdge.left, cell.borderLeft, fragment.y, end);
    edge(WmlCellEdge.right, cell.borderRight, fragment.y, end);
    if (terminal && merged._bottomBorderPartition == null) {
      edge(
        WmlCellEdge.bottom,
        cell.borderBottom,
        merged.x,
        merged.x + merged.width,
      );
    }
  }
}

void _resolveSharedCellBorders(
  WmlTable table,
  List<Iterable<LaidOutBox>> pageFrames,
  WordTableBorderCascade borderCascade,
  List<double> columns,
) {
  if (!borderCascade.active &&
      !table.rows.any(
        (row) => row.cells.any(
          (cell) =>
              cell.borderTop != null ||
              cell.borderRight != null ||
              cell.borderBottom != null ||
              cell.topBorderSections.isNotEmpty ||
              cell.bottomBorderSections.isNotEmpty ||
              cell.borderLeft != null,
        ),
      )) {
    return;
  }

  for (final frames in pageFrames) {
    final lines = <(bool, int), (List<_CellEdge>, List<_CellEdge>)>{};
    final partitionedSides = <List<_CellEdge>>[];
    var order = 0;
    for (final box in frames) {
      if (!identical(box.table, table) ||
          box.kind != LaidOutBoxKind.tableCell ||
          box.strokeColor == '00000000' ||
          box.width <= 0 ||
          box.height <= 0) {
        continue;
      }
      final shared =
          !table.properties.separateCellBorders &&
          box.tableCellInsetLeft == 0 &&
          box.tableCellInsetRight == 0;
      final overrides = box._cellBorderOverrides;
      if (!shared &&
          overrides == null &&
          box._topBorderPartition == null &&
          box._bottomBorderPartition == null) {
        continue;
      }
      List<_CellBorderOverride>? project(
        _HorizontalBorderPartition? partition,
      ) => partition == null
          ? null
          : _layoutHorizontalBorderSections(
              partition,
              box,
              columns,
              rtl: table.properties.rightToLeft,
              inherited: table.properties.borders,
            );
      final topOverrides = project(box._topBorderPartition);
      final bottomOverrides = project(box._bottomBorderPartition);
      box
        .._cellBorderOverrides = null
        .._topBorderPartition = null
        .._bottomBorderPartition = null;
      final cell = table.rows[box.tableRow!].cells[box.tableCol!];
      final styled = borderCascade.at(box.tableRow!, box.tableCol!);
      final left = _borderCoordinate(box.x);
      final right = _borderCoordinate(box.x + box.width);
      final top = _borderCoordinate(box.y);
      final bottom = _borderCoordinate(box.y + box.height);
      if (right <= left || bottom <= top) continue;
      order++;
      void visit(
        bool horizontal,
        int at,
        int start,
        int end,
        WmlCellEdge side,
        bool? direct,
        bool leading,
      ) {
        direct = WordTableBorderCascade.visible(styled[side]) ?? direct;
        final sections = switch (side) {
          WmlCellEdge.top => topOverrides ?? overrides?[side],
          WmlCellEdge.bottom => bottomOverrides ?? overrides?[side],
          _ => overrides?[side],
        };
        if (!shared && sections == null) return;
        final line = shared
            ? lines.putIfAbsent((horizontal, at), () => ([], []))
            : null;
        final neighbors = leading ? line?.$1 : line?.$2;
        if (sections == null) {
          neighbors!.add(
            _CellEdge(
              box: box,
              side: side,
              start: start,
              end: end,
              order: order,
              direct: direct,
            ),
          );
          return;
        }
        final edges = <_CellEdge>[];
        void add(int from, int to, [_CellBorderOverride? override]) {
          if (from >= to) return;
          edges.add(
            _CellEdge(
              box: box,
              side: side,
              start: from,
              end: to,
              order: order,
              direct: override == null ? direct : override.direct,
              override: override,
              partitioned: true,
            ),
          );
        }

        var cursor = start;
        for (final section in sections) {
          final from = section.start.clamp(cursor, end);
          final to = section.end.clamp(from, end);
          if (from == to) continue;
          add(cursor, from);
          add(from, to, section);
          cursor = to;
        }
        add(cursor, end);
        partitionedSides.add(edges);
        neighbors?.addAll(edges);
      }

      visit(true, top, left, right, WmlCellEdge.top, cell.borderTop, true);
      visit(
        true,
        bottom,
        left,
        right,
        WmlCellEdge.bottom,
        cell.borderBottom,
        false,
      );
      visit(false, left, top, bottom, WmlCellEdge.left, cell.borderLeft, true);
      visit(
        false,
        right,
        top,
        bottom,
        WmlCellEdge.right,
        cell.borderRight,
        false,
      );
    }
    for (final (leading, trailing) in lines.values) {
      _resolveBorderLine(leading, trailing);
    }
    for (final side in partitionedSides) {
      _applyBorderReplacements(side);
    }
  }
}

void _resolveBorderLine(List<_CellEdge> a, List<_CellEdge> b) {
  if (a.isEmpty || b.isEmpty) return;
  int byStart(_CellEdge first, _CellEdge second) =>
      first.start.compareTo(second.start);
  a.sort(byStart);
  b.sort(byStart);
  var i = 0;
  var j = 0;
  while (i < a.length && j < b.length) {
    final lhs = a[i];
    final rhs = b[j];
    final start = math.max(lhs.start, rhs.start);
    final end = math.min(lhs.end, rhs.end);
    if (start < end && (lhs.direct != null || rhs.direct != null)) {
      // The later cell paints both sides of the shared stroke above its fill.
      final earlier = lhs.order < rhs.order ? lhs : rhs;
      final later = identical(earlier, lhs) ? rhs : lhs;
      earlier.replace(start, end, null);
      later.replace(start, end, _winningEdgeInk(earlier, later));
    }
    if (lhs.end <= rhs.end) i++;
    if (rhs.end <= lhs.end) j++;
  }
  for (final edges in [a, b]) {
    for (final edge in edges) {
      if (!edge.partitioned && edge.replacements != null) {
        _applyBorderReplacements([edge]);
      }
    }
  }
}

_VisibleInk? _winningEdgeInk(_CellEdge first, _CellEdge second) {
  if (first.blocksOpposingStroke || second.blocksOpposingStroke) return null;
  final firstInk = first.ink;
  final secondInk = second.ink;
  if (firstInk == null) return secondInk;
  if (secondInk == null || _compareEdgeInk(firstInk, secondInk) >= 0) {
    return firstInk;
  }
  return secondInk;
}

void _applyBorderReplacements(List<_CellEdge> edges) {
  final box = edges.first.box;
  final side = edges.first.side;
  final original = _visibleEdge(box, side);
  final runs = <_BorderReplacement>[];
  void add(int start, int end, _VisibleInk? ink) {
    if (start >= end || ink == null) return;
    if (runs.isNotEmpty && runs.last.end == start && runs.last.ink == ink) {
      runs.last = (start: runs.last.start, end: end, ink: ink);
    } else {
      runs.add((start: start, end: end, ink: ink));
    }
  }

  for (final edge in edges) {
    final ink = edge.ink;
    var cursor = edge.start;
    for (final patch in edge.replacements ?? const <_BorderReplacement>[]) {
      add(cursor, patch.start, ink);
      add(patch.start, patch.end, patch.ink);
      cursor = patch.end;
    }
    add(cursor, edge.end, ink);
  }

  final start = edges.first.start;
  final end = edges.last.end;
  if (runs.length == 1 &&
      runs.single.start == start &&
      runs.single.end == end &&
      (runs.single.ink!.sourceSide == null ||
          runs.single.ink!.sourceSide == side)) {
    final ink = runs.single.ink!;
    _setEdgeStroke(box, side, true);
    if (ink != original) {
      box.cellBorders = {
        ...box.cellBorders,
        side: WmlCellBorder(
          style: ink.style,
          color: ink.color,
          width: ink.width,
        ),
      };
    }
    return;
  }
  _setEdgeStroke(box, side, false);
  if (runs.isEmpty) return;
  final horizontal = side == WmlCellEdge.top || side == WmlCellEdge.bottom;
  final length = horizontal ? box.width : box.height;
  double offset(int position) => position == end
      ? length
      : ((position - start) / _cellBorderUnits).clamp(0, length);
  (box._partialCellBorders ??= []).addAll([
    for (final run in runs)
      (
        side: side,
        start: offset(run.start),
        end: offset(run.end),
        ink: run.ink!,
      ),
  ]);
}

typedef _VisibleInk = ({
  String style,
  String color,
  double width,
  WmlCellEdge? sourceSide,
});

_VisibleInk? _visibleEdge(LaidOutBox box, WmlCellEdge side) {
  final visible = switch (side) {
    WmlCellEdge.top => box.strokeTop,
    WmlCellEdge.right => box.strokeRight,
    WmlCellEdge.bottom => box.strokeBottom,
    WmlCellEdge.left => box.strokeLeft,
  };
  if (!visible || box.strokeColor == '00000000') return null;
  return _edgeInk(box, side, box.cellBorders[side]);
}

_VisibleInk? _edgeInk(LaidOutBox box, WmlCellEdge side, WmlCellBorder? ink) {
  final color = ink?.color ?? box.strokeColor;
  final width = ink?.width ?? box.strokeWidth;
  if (!width.isFinite || width <= 0 || color.isEmpty) return null;
  final style = ink?.style ?? box.strokePattern;
  final doubleLine = WordTableDoubleBorder.forStyle(style);
  return (
    style: style,
    color: color,
    width: width,
    sourceSide: doubleLine != null && doubleLine != WordTableDoubleBorder.equal
        ? side
        : null,
  );
}

void _setEdgeStroke(LaidOutBox box, WmlCellEdge side, bool visible) {
  switch (side) {
    case WmlCellEdge.top:
      box.strokeTop = visible;
    case WmlCellEdge.right:
      box.strokeRight = visible;
    case WmlCellEdge.bottom:
      box.strokeBottom = visible;
    case WmlCellEdge.left:
      box.strokeLeft = visible;
  }
}

// MS-OI29500 2.1.169 gives style numbers separately from tie precedence.
const _borderNumbers = {
  'single': 1,
  'thick': 2,
  'double': 3,
  'dotted': 4,
  'dashed': 5,
  'dotDash': 8,
  'dotDotDash': 9,
  'triple': 10,
  'thinThickSmallGap': 11,
  'thickThinSmallGap': 12,
  'thinThickThinSmallGap': 13,
  'thinThickMediumGap': 14,
  'thickThinMediumGap': 15,
  'thinThickThinMediumGap': 16,
  'thinThickLargeGap': 17,
  'thickThinLargeGap': 18,
  'thinThickThinLargeGap': 19,
  'wave': 20,
  'doubleWave': 21,
  'dashSmallGap': 22,
  'dashDotStroked': 23,
  'threeDEmboss': 24,
  'threeDEngrave': 25,
  'outset': 26,
  'inset': 27,
};

int _compareEdgeInk(_VisibleInk first, _VisibleInk second) {
  int number(_VisibleInk ink) => _borderNumbers[ink.style] ?? 1;
  int weight(_VisibleInk ink) => ink.style == 'dotted' || ink.style == 'dashed'
      ? 1
      : (ink.width * 8).round() * number(ink);
  final byWeight = weight(first).compareTo(weight(second));
  if (byWeight != 0) return byWeight;
  final byStyle = number(first).compareTo(number(second));
  if (byStyle != 0) return byStyle;

  int brightness(String color) {
    final rgb = parseHexInt(color) ?? 0;
    final red = (rgb >> 16) & 255;
    final green = (rgb >> 8) & 255;
    final blue = rgb & 255;
    return ((red + blue + 2 * green) << 18) | ((blue + 2 * green) << 8) | green;
  }

  return brightness(second.color).compareTo(brightness(first.color));
}
