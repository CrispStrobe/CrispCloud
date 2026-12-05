part of 'office_controller.dart';

extension _WordTableClipboardEdits on WordEditorController {
  WordTableCellRange? get _wordTableClipboardSelection {
    if (isEditingComment ||
        isEditingHeaderFooter ||
        selectedTable != null ||
        selectedVisual != null ||
        selectedEquation != null ||
        (selectedFrame != null && !editingFrame)) {
      return null;
    }
    final band = selectedTableBand;
    if (band != null) {
      final first = math.min(band.from, band.to);
      final last = math.max(band.from, band.to);
      return (
        table: band.table,
        r0: band.column ? 0 : first,
        g0: band.column ? first : 0,
        r1: band.column ? band.table.rows.length - 1 : last,
        g1: band.column
            ? last
            : WordTable.columnCount(band.table, includeOmitted: true) - 1,
      );
    }
    return _spanningTableCellRange;
  }

  OfficeClipboardPayload _captureTableCells(WmlTable fragment) =>
      OfficeClipboardPayload.fromWordTableRange(fragment);

  bool _canReplaceTableCellContents(Iterable<WmlTableCell> cells) {
    if (document.trackRevisions) return false;
    final paragraphs = <WmlParagraph>{};
    for (final cell in cells) {
      if (cell.contentControlWrappers.isNotEmpty ||
          _containsProtectedCellBlocks(cell.blocks)) {
        return false;
      }
      paragraphs.addAll(WordTree.paragraphs(cell.blocks));
    }
    final revisions = WordRevisions.resolveParagraphs(
      document,
      document.revisions,
    );
    return !revisions.entries.any(
      (entry) => entry.key.accepted == null && paragraphs.contains(entry.value),
    );
  }

  void _clearTableCells(WordTableCellRange range, List<WmlTableCell> targets) {
    _mutateWordTable(
      range.table,
      () {
        for (final cell in targets) {
          cell.blocks = WordTableClipboard.plainContent(cell, '');
        }
      },
      (table) => _placeCaretAfterTableGridEdit(table, range.r0, range.g0),
      changesStructure: true,
      allowsRowOmissions: true,
    );
  }

  /// Returns true once the request belongs to a grid, including a rejected fit.
  bool _pasteTableCells(
    OfficeClipboardPayload payload,
    OfficePasteMode mode,
    WordTableCellRange? selection,
  ) {
    if (isEditingComment ||
        isEditingHeaderFooter ||
        selectedTable != null ||
        selectedVisual != null ||
        selectedEquation != null ||
        (selectedFrame != null && !editingFrame) ||
        payload.visual != null) {
      return false;
    }
    final block = payload.wordBlocks.singleOrNull;
    final rich =
        block is WmlTable && (payload.wordCellRange || selection != null);
    final tabularText =
        payload.hasCells ||
        !payload.hasWordBlocks && payload.plain.contains('\t');
    if (!rich && !tabularText && selection == null) return false;
    final location = selection == null ? tableAtCaret : null;
    final table = selection?.table ?? location?.table;
    if (table == null) return false;
    if (_parentBlocksOfBlock(table) == null) return true;
    final row = selection?.r0 ?? location!.row;
    final column =
        selection?.g0 ??
        table.rows[row].gridBefore +
            WordTable.gridStart(table.rows[row], location!.col);
    final keepAppearance = rich && mode == OfficePasteMode.keepSource;
    final maxRows = (selection?.r1 ?? table.rows.length - 1) - row + 1;
    final maxColumns =
        (selection?.g1 ??
            WordTable.columnCount(table, includeOmitted: true) - 1) -
        column +
        1;
    final source = rich
        ? block
        : _tableFromClipboardText(
            payload,
            maxRows: maxRows,
            maxColumns: maxColumns,
          );
    if (source == null) return true;
    final width = WordTable.columnCount(source, includeOmitted: true);
    if (selection != null &&
        (row + source.rows.length - 1 > selection.r1 ||
            column + width - 1 > selection.g1)) {
      return true;
    }
    final probe = WordTableClipboard.match(source, table, row, column);
    if (probe == null ||
        probe.isEmpty ||
        !_canReplaceTableCellContents(probe.map((match) => match.target))) {
      return true;
    }

    final replacements = Map<WmlTableCell, WmlTableCell>.identity();
    final inlineChanges = Map<WmlTableCell, List<WmlBlock>>.identity();
    if (keepAppearance) {
      if (_containsProtectedCellBlocks([source], allowBookmarks: true)) {
        return true;
      }
      final WmlTable clone;
      try {
        WordContentControls.assertCanInsert(document, [source]);
        clone =
            WordBookmarks.copyForInsertion(document, [source]).single
                as WmlTable;
      } on UnsupportedError {
        return true;
      } on FormatException {
        return true;
      }
      final matches = WordTableClipboard.match(clone, table, row, column)!;
      for (final match in matches) {
        final from = match.source;
        final to = match.target;
        final padding = from.paddingForDirection(source.properties.rightToLeft);
        if (source.properties.rightToLeft != table.properties.rightToLeft) {
          from.padding = padding;
        }
        replacements[to] = from
          ..directFillColor = from.fillColor
          ..width = to.width
          ..sourceWidthXml = to.sourceWidthXml
          ..sourceWidthPoints = to.sourceWidthPoints;
      }
    } else {
      for (final match in probe) {
        if (match.target.vMerge == WmlVMerge.cont) continue;
        inlineChanges[match.target] = WordTableClipboard.plainContent(
          match.target,
          WmlClone.plainTextOf(match.source.blocks),
        );
      }
    }
    _mutateWordTable(
      table,
      () {
        for (final target in table.rows) {
          for (final (index, cell) in target.cells.indexed) {
            if (replacements[cell] case final replacement?) {
              target.cells[index] = replacement;
            } else if (inlineChanges[cell] case final blocks?) {
              cell.blocks = blocks;
            }
          }
        }
      },
      (value) => _placeCaretAfterTableGridEdit(value, row, column),
      changesStructure: true,
      allowsRowOmissions: true,
    );
    return true;
  }
}

bool _containsProtectedCellBlocks(
  Iterable<WmlBlock> blocks, {
  bool allowBookmarks = false,
}) {
  for (final block in WordTree.descendants(blocks)) {
    if (block is WmlContentControlBlock ||
        block is WmlOpaqueBlock ||
        block is WmlTable &&
            block.rows.any(
              (row) => row.cells.any(
                (cell) => cell.contentControlWrappers.isNotEmpty,
              ),
            )) {
      return true;
    }
    if (block is! WmlParagraph) continue;
    final properties = block.properties;
    if (WordContentControls.hasStructuralControls(block) ||
        properties.noteId != null ||
        properties.fieldInstruction != null ||
        properties.fieldBegin ||
        properties.fieldEnd ||
        properties.fieldSeparate ||
        (!allowBookmarks && WordBookmarks.generatedName(block) != null) ||
        block.inlines.any(
          (inline) =>
              (!allowBookmarks && inline is WmlBookmarkBoundary) ||
              inline is WmlOpaqueInline ||
              inline is WmlNoteMarker ||
              inline is WmlFieldBoundary ||
              inline is WmlRun &&
                  (inline.noteRefId != null ||
                      inline.fieldInstruction != null ||
                      inline.commentIds.isNotEmpty),
        )) {
      return true;
    }
  }
  return false;
}

WmlTable? _tableFromClipboardText(
  OfficeClipboardPayload payload, {
  required int maxRows,
  required int maxColumns,
}) {
  if (maxRows < 1 || maxColumns < 1) return null;
  final columnLimit = math.min(maxColumns, 64);
  if (payload.hasCells &&
      (payload.cells.length > maxRows ||
          payload.cells.any((row) => row.length > columnLimit))) {
    return null;
  }
  final rows = payload.hasCells
      ? [
          for (final row in payload.cells)
            [
              for (final cell in row)
                cell.formula == null
                    ? cell.text
                    : cell.value?.toString() ?? cell.text,
            ],
        ]
      : _readWordTsv(payload.plain, maxRows: maxRows, maxColumns: columnLimit);
  if (rows == null || rows.isEmpty || rows.any((row) => row.isEmpty)) {
    return null;
  }
  final width = rows.map((row) => row.length).reduce(math.max);
  return WmlTable(
    grid: List.filled(width, 96.0),
    rows: [
      for (final row in rows)
        WmlTableRow(
          gridAfter: width - row.length,
          cells: [
            for (final text in row)
              WmlTableCell(
                blocks: WordTableClipboard.plainContent(
                  WordTable.emptyCell(),
                  text,
                ),
              ),
          ],
        ),
    ],
  );
}

List<List<String>>? _readWordTsv(
  String source, {
  required int maxRows,
  required int maxColumns,
}) {
  if (!source.contains('\t') &&
      !source.contains('\r') &&
      !source.contains('\n')) {
    return [
      [source],
    ];
  }
  final text = source.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final rows = <List<String>>[];
  var row = <String>[];
  var field = StringBuffer();
  var quoted = false;
  var atStart = true;
  for (var index = 0; index < text.length; index++) {
    final char = text[index];
    if (quoted) {
      if (char == '"') {
        if (index + 1 < text.length && text[index + 1] == '"') {
          field.write('"');
          index++;
        } else {
          quoted = false;
        }
      } else {
        field.write(char);
      }
    } else if (atStart && char == '"') {
      quoted = true;
      atStart = false;
    } else if (char == '\t' || char == '\n') {
      row.add(field.toString());
      if (row.length > maxColumns || char == '\t' && row.length == maxColumns) {
        return null;
      }
      field = StringBuffer();
      atStart = true;
      if (char == '\n') {
        rows.add(row);
        if (rows.length >= maxRows && index + 1 < text.length) return null;
        row = [];
      }
    } else {
      field.write(char);
      atStart = false;
    }
  }
  if (quoted) return null;
  if (row.isNotEmpty || !atStart || rows.isEmpty) {
    row.add(field.toString());
    rows.add(row);
  }
  return rows;
}
