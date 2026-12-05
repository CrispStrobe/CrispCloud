part of 'word_table.dart';

/// The native grid for two adjacent tables. Refinement keeps the original
/// row, cell, and paragraph objects so the editor can undo the join in place.
final class WordTableJoinPlan {
  WordTableJoinPlan._(
    Iterable<double> widths, [
    this._firstEdges,
    this._secondEdges,
    this.hasUnequalWidths = false,
    this.preferredWidthPercent,
  ]) : grid = List.unmodifiable(widths);

  final List<double> grid;
  final bool hasUnequalWidths;
  final double? preferredWidthPercent;
  final List<int>? _firstEdges;
  final List<int>? _secondEdges;

  bool get requiresRefinement => _firstEdges != null;

  /// Apply before installing the joined table, using the original row spans.
  void refineRows(WmlTable first, WmlTable second) {
    if (_firstEdges case final edges?) {
      _refineTableRows(first.rows, edges, columns: grid.length);
      _refineTableRows(second.rows, _secondEdges!, columns: grid.length);
    }
  }
}

bool _sameJoinWidthProperties(WmlTableProps first, WmlTableProps second) {
  final responsive = first.preferredWidthPercent != null;
  if (responsive != (second.preferredWidthPercent != null)) return false;
  final a = first.sourcePropertiesXml;
  final b = second.sourcePropertiesXml;
  if (a != b) {
    if (!responsive || a == null || b == null) return false;
    final aWithoutWidth = _withoutNativePercentageWidth(a);
    if (aWithoutWidth == null ||
        aWithoutWidth != _withoutNativePercentageWidth(b)) {
      return false;
    }
  }

  final firstValues = first.importedValues;
  final secondValues = second.importedValues;
  if (firstValues == null || secondValues == null) {
    return firstValues == secondValues;
  }
  bool match(Map<String, String> left, Map<String, String> right) =>
      left.entries.every(
        (entry) =>
            (responsive && entry.key == 'tblW') ||
            right[entry.key] == entry.value,
      );
  return match(firstValues, secondValues) && match(secondValues, firstValues);
}

String? _withoutNativePercentageWidth(String xml) {
  try {
    final document = XmlDocument.parse(xml);
    final root = document.root;
    if (root == null ||
        root.namespaceUri != OfficeNamespaces.w ||
        root.localName != 'tblPr') {
      return null;
    }
    final widths = root.children.whereType<XmlElement>().where(
      (child) =>
          child.namespaceUri == OfficeNamespaces.w && child.localName == 'tblW',
    );
    final width = widths.singleOrNull;
    if (width == null ||
        width.getAttribute('type', namespaceUri: OfficeNamespaces.w) != 'pct' ||
        width.children.isNotEmpty ||
        width.attributes.any(
          (attribute) =>
              attribute.namespaceUri != 'http://www.w3.org/2000/xmlns/' &&
              (attribute.namespaceUri != OfficeNamespaces.w ||
                  (attribute.localName != 'type' &&
                      attribute.localName != 'w')),
        )) {
      return null;
    }
    root.children.remove(width);
    return document.toXmlString(declaration: false);
  } on FormatException {
    return null;
  }
}

WordTableJoinPlan? _commonJoinGrid(WmlTable first, WmlTable second) {
  var firstEdges = _joinGridEdges(first.grid);
  var secondEdges = _joinGridEdges(second.grid);
  if (firstEdges == null || secondEdges == null) return null;
  final props = first.properties;
  final firstPercent = props.preferredWidthPercent;
  double? joinedPercent;
  if (firstPercent != null) {
    final secondPercent = second.properties.preferredWidthPercent!;
    if (!(firstPercent > 0 && firstPercent <= 100) ||
        !(secondPercent > 0 && secondPercent <= 100)) {
      return null;
    }
    joinedPercent = math.max(firstPercent, secondPercent);
    firstEdges = _responsiveJoinEdges(firstEdges, firstPercent / joinedPercent);
    secondEdges = _responsiveJoinEdges(
      secondEdges,
      secondPercent / joinedPercent,
    );
    if (firstEdges == null || secondEdges == null) return null;
  }
  final width = math.max(firstEdges.last, secondEdges.last);
  final unequal = firstEdges.last != secondEdges.last;

  List<int> align(List<int> source) {
    final gap = width - source.last;
    if (gap == 0) return source;
    // The grid is in logical column order. Alignment and table indent
    // determine which physical edge the narrower rows keep.
    final left = switch (props.alignment) {
      WmlJustification.center => (gap / 2).round(),
      WmlJustification.right => gap,
      WmlJustification.left
          when props.rightToLeft && (props.leadingIndent?.isFinite ?? false) =>
        gap,
      _ => 0,
    };
    final offset = props.rightToLeft ? gap - left : left;
    return [for (final edge in source) edge + offset];
  }

  final a = align(firstEdges);
  final b = align(secondEdges);
  final edges = {...a, ...b}.toList()..sort();
  // The Writer layout uses at most 64 physical columns.
  if (edges.length > 65) return null;
  final index = {for (final (i, edge) in edges.indexed) edge: i};
  for (final table in [first, second]) {
    for (final row in table.rows) {
      for (final cell in row.cells) {
        for (final section in [
          ...cell.topBorderSections,
          ...cell.bottomBorderSections,
        ]) {
          if (section.start < 0 ||
              section.end <= section.start ||
              section.end > cell.gridSpan) {
            return null;
          }
        }
      }
    }
  }
  final grid = [
    for (var i = 1; i < edges.length; i++)
      twipsToPoints(edges[i] - edges[i - 1]),
  ];
  final narrowest = grid.reduce(math.min);
  bool hasSpacing(WmlTable table, double limit) => table.rows.any(
    (row) => twipsToPoints(WordTable.cellSpacingTwips(table, row: row)) > limit,
  );
  int narrowestSource(List<int> edges) => [
    for (var i = 1; i < edges.length; i++) edges[i] - edges[i - 1],
  ].reduce(math.min);
  if (joinedPercent == null) {
    if (unequal &&
        (hasSpacing(first, narrowest / 5) ||
            hasSpacing(second, narrowest / 5))) {
      return null;
    }
  } else {
    // At any text width, a new narrower column can reduce effective spacing.
    if ((pointsToTwips(narrowest) < narrowestSource(a) &&
            hasSpacing(first, 0)) ||
        (pointsToTwips(narrowest) < narrowestSource(b) &&
            hasSpacing(second, 0))) {
      return null;
    }
  }
  return WordTableJoinPlan._(
    grid,
    a.map((edge) => index[edge]!).toList(),
    b.map((edge) => index[edge]!).toList(),
    unequal && joinedPercent == null,
    joinedPercent,
  );
}

List<int>? _responsiveJoinEdges(List<int> source, double fraction) {
  // The grid holds weights for responsive tables. Keep enough native precision
  // for layout and save the same weights in DOCX and ODT.
  const gridTwips = 32000;
  final edges = [0];
  for (final edge in source.skip(1)) {
    final normalized = (edge / source.last * fraction * gridTwips).round();
    if (normalized <= edges.last) return null;
    edges.add(normalized);
  }
  return edges;
}

List<int>? _joinGridEdges(List<double> widths) {
  if (widths.length > 64) return null;
  const maxExact = 0x1FFFFFFFFFFFFF;
  final edges = [0];
  for (final width in widths) {
    final twips = width * 20;
    if (twips < 0.5 || twips > maxExact - edges.last) return null;
    edges.add(edges.last + pointsToTwips(width));
  }
  return edges;
}

bool _hasJoinSensitiveFormulas(WmlTable table) {
  bool formula(String? value) => value?.trimLeft().startsWith('=') ?? false;
  return WordTree.paragraphs([table]).any(
    (paragraph) =>
        formula(paragraph.properties.fieldInstruction) ||
        paragraph.inlines.any(
          (inline) => switch (inline) {
            WmlRun(:final fieldInstruction) => formula(fieldInstruction),
            WmlFieldBoundary(
              kind: WmlFieldBoundaryKind.instruction,
              :final text,
            ) =>
              formula(text),
            _ => false,
          },
        ),
  );
}

void _refineTableRows(
  Iterable<WmlTableRow> rows,
  List<int> edges, {
  int? columns,
}) {
  for (final row in rows) {
    var start = row.gridBefore;
    row.gridBefore = edges[start];
    for (final cell in row.cells) {
      final end = start + WordTable.spanOf(cell);
      final newStart = edges[start];
      final top = cell.topBorderSections;
      final bottom = cell.bottomBorderSections;
      cell.gridSpan = edges[end] - newStart;
      List<WordTableBorderSection> remap(
        List<WordTableBorderSection> sections,
      ) {
        if (sections.isEmpty) return sections;
        return [
          for (final section in sections)
            (
              start: edges[start + section.start] - newStart,
              end: edges[start + section.end] - newStart,
              border: section.border,
            ),
        ];
      }

      cell
        ..topBorderSections = remap(top)
        ..bottomBorderSections = remap(bottom);
      start = end;
    }
    row.gridAfter = (columns ?? edges.last) - edges[start];
  }
}
