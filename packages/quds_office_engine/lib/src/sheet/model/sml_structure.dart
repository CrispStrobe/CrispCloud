import 'dart:math' as math;

import '../../opc/package_part.dart';
import '../../opc/relationships.dart';
import '../../visual/office_visual.dart';
import '../../xml/namespaces.dart';
import '../../xml/xml_node.dart';
import '../formula/formula_ast.dart';
import '../formula/formula_eval.dart';
import '../serial/sheet_drawing_io.dart';
import 'sml_analysis.dart';
import 'sml_workbook.dart';

/// Why rows or columns cannot be inserted or deleted.
enum SmlStructureProblem {
  /// Cells with content would leave the sheet.
  offSheet,

  /// A table would lose its header or all of its rows.
  table,

  /// A pivot table would change its shape.
  pivot,
}

/// Thrown, before anything has changed, if rows or columns cannot be inserted
/// or deleted.
class SmlStructureError extends ArgumentError {
  SmlStructureError(this.problem)
    : super(switch (problem) {
        SmlStructureProblem.offSheet =>
          'This would move cells off the end of the sheet.',
        SmlStructureProblem.table =>
          'This would delete the header or all rows of a table.',
        SmlStructureProblem.pivot => 'This would change a pivot table.',
      });

  final SmlStructureProblem problem;
}

/// Inserts or deletes rows or columns with everything that refers to them:
/// formulas in every sheet, names, merged cells, rules, filters, tables,
/// comments, print ranges, page breaks, pictures and charts.
class SmlStructureEdit {
  SmlStructureEdit(
    this.workbook,
    this.sheet, {
    required this.rows,
    required this.at,
    this.count = 1,
    this.delete = false,
  }) : _whole = false,
       assert(at >= 0 && count > 0);

  /// Takes [sheet] away from all that refers to it, and leaves it as it is.
  SmlStructureEdit._whole(this.workbook, this.sheet)
    : rows = true,
      at = 0,
      count = SmlWorksheet.excelRowCount,
      delete = true,
      _whole = true;

  final bool _whole;

  /// Tables that go, by which formulas may refer to them.
  late final RegExp? _tableReference = () {
    final names = {
      for (final table in sheet.tables)
        if (_whole || _range(table.range) == null) table.name,
      if (_whole)
        for (final (_, root) in _tableParts())
          ?root.getAttribute('displayName'),
    }..removeWhere((name) => name.isEmpty);
    if (names.isEmpty) return null;
    return RegExp(
      '"[^"]*"|(?<![\\w.!\\]])(?:${names.map(RegExp.escape).join('|')})'
      r"(?:\[(?:[^\[\]]|\[(?:[^\[\]']|'.)*\])*\]|(?![\w.(\[]))",
      caseSensitive: false,
    );
  }();

  final SmlWorkbook workbook;
  final SmlWorksheet sheet;

  /// Whether rows are inserted or deleted, or else columns.
  final bool rows;

  /// The first row or column that is inserted or deleted.
  final int at;
  final int count;
  final bool delete;

  _StructureState? _other;
  var _applied = false;

  int get _limit =>
      rows ? SmlWorksheet.excelRowCount : SmlWorksheet.excelColumnCount;

  /// Changes the workbook, or changes it again after [undo].
  void apply() {
    assert(!_applied);
    final redo = _other;
    final before = _StructureState(workbook, sheet);
    if (redo != null) {
      redo.restore();
    } else {
      _check();
      _change();
    }
    _other = before;
    _applied = true;
  }

  /// Restores everything, cells that were deleted included.
  void undo() {
    assert(_applied);
    // Cells may have been created since, and later steps refer to them.
    final after = _StructureState(workbook, sheet);
    _other!.restore();
    _other = after;
    _applied = false;
  }

  (int, int)? _span(int first, int last) =>
      _shiftSpan(first, last, at, count, delete, _limit);

  int? _index(int index) => _span(index, index)?.$1;

  SmlRange? _range(SmlRange range) {
    final span = rows
        ? _span(range.minRow, range.maxRow)
        : _span(range.minCol, range.maxCol);
    if (span == null) return null;
    return rows
        ? SmlRange(
            SmlCellRef(range.minCol, span.$1),
            SmlCellRef(range.maxCol, span.$2),
          )
        : SmlRange(
            SmlCellRef(span.$1, range.minRow),
            SmlCellRef(span.$2, range.maxRow),
          );
  }

  SmlCellRef? _ref(SmlCellRef ref) => _range(SmlRange(ref, ref))?.start;

  /// [formula] of [owner], or of no sheet, with its references moved.
  String _formula(String formula, SmlWorksheet? owner) {
    final moved = mapSheetReferences(
      formula,
      sheet.name,
      unqualified: identical(owner, sheet),
      (address, axis) =>
          _whole ? null : _moveAddress(address, axis, rows, at, count, delete),
    );
    final tables = _tableReference;
    if (tables == null) return moved;
    return moved.replaceAllMapped(
      tables,
      (match) => match[0]!.startsWith('"') ? match[0]! : '#REF!',
    );
  }

  /// The sheets that change: all but one that goes.
  Iterable<SmlWorksheet> get _tabs => _whole
      ? workbook.sheets.where((tab) => !identical(tab, sheet))
      : workbook.sheets;

  /// References separated by blanks, or null if none are left.
  String? _refs(String refs) {
    final moved = [
      for (final ref in refs.split(RegExp(r'\s+')))
        if (ref.isNotEmpty)
          ?_moveAddress(ref, _isAxis(ref), rows, at, count, delete),
    ];
    return moved.isEmpty ? null : moved.join(' ');
  }

  static bool _isAxis(String ref) =>
      FormulaLexer.wholeColumnPattern.hasMatch(ref) ||
      RegExp(r'^\$?\d+:\$?\d+$').hasMatch(ref);

  bool _isSource(SmlWorksheet owner, String? name) => name == null
      ? identical(owner, sheet)
      : name.toLowerCase() == sheet.name.toLowerCase();

  void _check() {
    if (_whole) return;
    if (!delete) {
      for (final cell in sheet.allCells) {
        if ((rows ? cell.ref.row : cell.ref.col) >= _limit - count &&
            cell.hasContent) {
          throw SmlStructureError(SmlStructureProblem.offSheet);
        }
      }
    }
    for (final table in sheet.tables) {
      _checkTable(
        table.range,
        header: table.headerRow,
        totals: table.totalsRow ? 1 : 0,
        removable: true,
      );
    }
    for (final (part, root) in _tableParts()) {
      if (sheet.importedTableParts.contains(part.uri)) continue;
      _checkTable(
        SmlRange.parse(root.getAttribute('ref')!),
        header: root.getAttribute('headerRowCount') != '0',
        totals: (int.tryParse(root.getAttribute('totalsRowCount') ?? '') ?? 0),
      );
    }
    for (final tab in workbook.sheets) {
      for (final pivot in tab.pivots) {
        if (pivot.range case final cells? when identical(tab, sheet)) {
          final moved = _range(cells);
          if (moved == null || moved.cellCount != cells.cellCount) {
            throw SmlStructureError(SmlStructureProblem.pivot);
          }
        }
        final found = pivot.sourceIn(workbook, tab);
        if (found == null || !identical(found.$1, sheet)) continue;
        final source = found.$2;
        final moved = _range(source);
        if (moved == null ||
            rows && delete && _index(source.minRow) == null ||
            _width(moved) != _width(source)) {
          throw SmlStructureError(SmlStructureProblem.pivot);
        }
      }
    }
    for (final (_, root) in _pivotParts()) {
      final location = root.firstChild('location');
      final range = SmlRange.parse(location!.getAttribute('ref')!);
      final moved = _range(range);
      if (moved == null || moved.cellCount != range.cellCount) {
        throw SmlStructureError(SmlStructureProblem.pivot);
      }
    }
  }

  static int _width(SmlRange range) => range.maxCol - range.minCol + 1;

  void _checkTable(
    SmlRange range, {
    required bool header,
    int totals = 0,
    bool removable = false,
  }) {
    final moved = _range(range);
    if (moved == null) {
      if (removable) return;
    } else if (!rows || !delete) {
      return;
    } else if (!(header && _index(range.minRow) == null) &&
        moved.maxRow - moved.minRow + 1 > (header ? 1 : 0) + totals &&
        (totals == 0 || _index(range.maxRow) != null)) {
      return;
    }
    throw SmlStructureError(SmlStructureProblem.table);
  }

  void _change() {
    final texts = _nativeChanges();
    final validations = <SmlWorksheet>[
      for (final tab in workbook.sheets)
        if (tab.sourceValidationState != null &&
            tab.sourceValidationState == tab.validationState())
          tab,
    ];
    final formats = <SmlWorksheet>[
      for (final tab in workbook.sheets)
        if (tab.sourceConditionalFormatState != null &&
            tab.sourceConditionalFormatState == tab.conditionalFormatState())
          tab,
    ];
    final charts = [
      for (final tab in workbook.sheets)
        for (final drawing in tab.drawings)
          if (drawing.sourceChartState != null &&
              drawing.sourceChartState ==
                  SheetDrawingIo.chartState(drawing, tab))
            (tab, drawing),
    ];
    _moveFormulas();
    final inserted = delete ? null : _formatsToInherit();
    if (!_whole) _moveCells();
    _moveRules();
    if (!_whole) _moveRanges();
    _moveDrawings();
    inserted?.call();
    for (final tab in validations) {
      tab.sourceValidationState = tab.validationState();
    }
    for (final tab in formats) {
      tab.sourceConditionalFormatState = tab.conditionalFormatState();
    }
    for (final (tab, drawing) in charts) {
      drawing.sourceChartState = SheetDrawingIo.chartState(drawing, tab);
    }
    for (final (part, text) in texts) {
      part.writeText(text);
    }
  }

  void _moveFormulas() {
    for (final tab in _tabs) {
      for (final cell in tab.allCells) {
        final formula = cell.formula;
        if (formula != null && formula.isNotEmpty) {
          cell.moveFormula(_formula(formula, tab));
        }
        final link = cell.hyperlink;
        if (link != null && link.startsWith('#')) {
          cell.hyperlink = '#${_formula(link.substring(1), null)}';
        }
      }
    }
    for (final named in workbook.formulaNames) {
      named.formula = _formula(named.formula, null);
    }
    workbook.namedRanges.removeWhere((named) {
      if (named.sheetName.toLowerCase() != sheet.name.toLowerCase()) {
        return false;
      }
      final moved = _range(named.range);
      if (moved != null) named.range = moved;
      return moved == null;
    });
    // Its formulas are no longer copies of one another.
    for (final tab in _tabs) {
      if (identical(tab, sheet) ||
          tab.allCells.any(
            (cell) => cell.formula?.contains(sheet.name) ?? false,
          )) {
        tab.importedSharedFormulas.clear();
      }
    }
  }

  void _moveCells() {
    for (final cell in sheet.allCells.toList()) {
      if (cell.spillAnchor case final anchor?) {
        final moved = _ref(anchor);
        // Without its formula, nothing would ever clear the result again.
        if (moved == null) cell.value = null;
        cell.spillAnchor = moved;
      }
      if (cell.currentSpillRange case final spill?) {
        cell.spillRange = _range(spill);
      }
    }
    if (rows) {
      delete ? sheet.deleteRows(at, count) : sheet.insertRows(at, count);
      final hidden = {for (final row in sheet.hiddenRows) ?_index(row)};
      sheet.hiddenRows
        ..clear()
        ..addAll(hidden);
      final levels = {
        for (final entry in sheet.rowOutlineLevels.entries)
          ?_index(entry.key): entry.value,
      };
      sheet.rowOutlineLevels
        ..clear()
        ..addAll(levels);
      if (!delete) _keepOutline();
    } else {
      delete ? sheet.deleteCols(at, count) : sheet.insertCols(at, count);
    }
    sheet.movePageBreaks(rows: rows, (index) => _index(index) ?? at);
  }

  /// New rows within a group belong to it.
  void _keepOutline() {
    final level = math.min(
      sheet.rowOutlineLevels[at - 1] ?? 0,
      sheet.rowOutlineLevels[at + count] ?? 0,
    );
    if (level == 0) return;
    for (var row = at; row < at + count; row++) {
      sheet.rowOutlineLevels[row] = level;
    }
  }

  void _moveRules() {
    for (final tab in _tabs) {
      final own = identical(tab, sheet);
      bool gone(SmlDataValidation rule) {
        final moved = own ? _range(rule.range) : rule.range;
        if (moved == null) return true;
        rule
          ..range = moved
          ..formula1 = _ruleFormula(rule, rule.formula1, tab)
          ..formula2 = _ruleFormula(rule, rule.formula2, tab);
        final source = rule.listSourceRange;
        if (source != null && _isSource(tab, rule.listSourceSheet)) {
          rule.listSourceRange = _range(source);
        }
        return false;
      }

      tab.validations.removeWhere(gone);
      tab.importedExtendedValidations.removeWhere(gone);
      for (final rules in [
        tab.conditionalFormats,
        tab.importedExtendedConditionalFormats,
      ]) {
        final moved = [for (final rule in rules) ?_conditional(rule, tab)];
        rules
          ..clear()
          ..addAll(moved);
      }
    }
  }

  String _ruleFormula(
    SmlDataValidation rule,
    String formula,
    SmlWorksheet tab,
  ) {
    // The items of a list may look like references.
    if (rule.kind == SmlValidationKind.list &&
        rule.listSourceRange == null &&
        !formula.contains(RegExp(r'[!$:=(]'))) {
      return formula;
    }
    return _formula(formula, tab);
  }

  SmlConditionalRule? _conditional(SmlConditionalRule rule, SmlWorksheet tab) {
    var areas = rule.ranges.toList();
    if (identical(tab, sheet)) {
      areas = [for (final area in areas) ?_range(area)];
      if (areas.isEmpty) return null;
    }
    final text = rule.isTextTest || rule.kind == SmlConditionalKind.timePeriod;
    return rule.copyWith(
      ranges: areas,
      formula: text ? rule.formula : _formula(rule.formula, tab),
      formula2: _formula(rule.formula2, tab),
    );
  }

  void _moveRanges() {
    sheet.comments.removeWhere((comment) {
      final moved = _ref(comment.ref);
      if (moved != null) comment.ref = moved;
      return moved == null;
    });
    final filterMode = sheet.retainsImportedFilterMode;
    if (sheet.autoFilter case final filter?) {
      sheet.autoFilter = _filter(filter);
    }
    if (filterMode) sheet.rememberImportedFilterMode();
    final tableFilters = [
      for (final filter in sheet.importedTableFilters) ?_filter(filter),
    ];
    sheet.importedTableFilters
      ..clear()
      ..addAll(tableFilters);
    sheet.printArea = sheet.printArea == null ? null : _range(sheet.printArea!);
    if (rows && sheet.printTitleRows != null) {
      sheet.printTitleRows = _range(sheet.printTitleRows!);
    }
    if (!rows && sheet.printTitleCols != null) {
      sheet.printTitleCols = _range(sheet.printTitleCols!);
    }
    sheet.tables.removeWhere((table) {
      final before = table.range;
      final moved = _range(before);
      if (moved == null) return true;
      table.range = moved;
      if (table.headerRow) _nameNewColumns(before, moved);
      if (!rows) _moveColumnNames(table, before);
      return false;
    });
    for (final (part, root) in _tableParts()) {
      if (sheet.importedTableParts.contains(part.uri)) continue;
      final before = SmlRange.parse(root.getAttribute('ref')!);
      if (root.getAttribute('headerRowCount') != '0') {
        _nameNewColumns(before, _range(before)!);
      }
    }
    for (final tab in workbook.sheets) {
      for (final pivot in tab.pivots) {
        if (pivot.range case final cells? when identical(tab, sheet)) {
          pivot.range = _range(cells);
        }
        if (pivot.sourceName == null && _isSource(tab, pivot.sourceSheetName)) {
          pivot.source = _range(pivot.source)!;
        }
      }
    }
    final sparklines = [
      for (final line in sheet.sparklines)
        if ((
              _isSource(sheet, line.sourceSheetName)
                  ? _range(line.source)
                  : line.source,
              _ref(line.anchor),
            )
            case (final source?, final anchor?))
          line.copy(source: source, anchor: anchor),
    ];
    sheet.sparklines
      ..clear()
      ..addAll(sparklines);
    for (final tab in workbook.sheets) {
      if (identical(tab, sheet)) continue;
      tab.sparklines.removeWhere((line) {
        if (line.sourceSheetName == null ||
            !_isSource(tab, line.sourceSheetName)) {
          return false;
        }
        final source = _range(line.source);
        if (source != null) line.source = source;
        return source == null;
      });
    }
  }

  SmlAutoFilter? _filter(SmlAutoFilter filter) {
    final range = _range(filter.range);
    // Without its header there is nothing to filter by.
    if (range == null || rows && _index(filter.range.minRow) == null) {
      return null;
    }
    return filter.moved(
      range,
      row: rows ? _index : (row) => row,
      column: (relative) => rows
          ? relative
          : switch (_index(filter.range.minCol + relative)) {
              final col? => col - range.minCol,
              null => null,
            },
    );
  }

  /// Each column of a table has a name of its own in its header.
  void _moveColumnNames(SmlTable table, SmlRange before) {
    final names = table.columnNames;
    if (delete) {
      for (var index = names.length - 1; index >= 0; index--) {
        if (_index(before.minCol + index) == null) names.removeAt(index);
      }
    } else if (at > before.minCol && at < before.minCol + names.length) {
      names.insertAll(at - before.minCol, [
        for (var col = at; col < at + count; col++)
          sheet.cellOrNull(SmlCellRef(col, table.range.minRow))?.asString ?? '',
      ]);
    }
  }

  void _nameNewColumns(SmlRange before, SmlRange after) {
    if (rows || delete || at <= before.minCol || at > before.maxCol) return;
    final names = {
      for (var col = after.minCol; col <= after.maxCol; col++)
        sheet.cellOrNull(SmlCellRef(col, after.minRow))?.asString.toLowerCase(),
    };
    var number = 1;
    for (var col = at; col < at + count; col++) {
      while (names.contains('column$number')) {
        number++;
      }
      sheet.cell(SmlCellRef(col, after.minRow))
        ..type = SmlCellType.string
        ..value = 'Column${number++}';
    }
  }

  void _moveDrawings() {
    for (final drawing in sheet.drawings) {
      if (_whole) break;
      if (rows) {
        drawing.row = _index(drawing.row) ?? math.min(at, _limit - 1);
      } else {
        drawing.col = _index(drawing.col) ?? math.min(at, _limit - 1);
      }
    }
    (String?, String?) pair(String? from, String? to) {
      if (from == null || to == null) return (from, to);
      final moved = _range(SmlRange.parse('$from:$to'));
      return (moved?.start.a1, moved?.end.a1);
    }

    for (final tab in _tabs) {
      for (final drawing in tab.drawings) {
        if (!_isSource(tab, drawing.sourceSheetName)) continue;
        final source = pair(drawing.sourceFromA1, drawing.sourceToA1);
        final labels = pair(drawing.labelsFromA1, drawing.labelsToA1);
        drawing
          ..sourceFromA1 = source.$1
          ..sourceToA1 = source.$2
          ..labelsFromA1 = labels.$1
          ..labelsToA1 = labels.$2;
      }
    }
  }

  /// New cells look like those before them, or like those after them if the
  /// ones before are the header. Read before the cells move.
  void Function() _formatsToInherit() {
    SmlCell? at_(int index, int across) => index < 0
        ? null
        : sheet.cellOrNull(
            rows ? SmlCellRef(across, index) : SmlCellRef(index, across),
          );
    final across = <int>{
      if (rows)
        for (final index in [at - 1, at]) ...?sheet.rows[index]?.cells.keys
      else
        for (final row in sheet.rows.values)
          if (row.cells.containsKey(at - 1) || row.cells.containsKey(at))
            row.index,
    };
    final formats = <int, SmlCell>{};
    for (final index in across) {
      final before = at_(at - 1, index);
      final after = at_(at, index);
      if (before == null) continue;
      final header =
          after != null &&
          after.hasContent &&
          !(at_(at - 2, index)?.hasContent ?? false);
      final source = header ? after : before;
      if (_hasFormat(source)) formats[index] = source.copy();
    }
    return () {
      for (final entry in formats.entries) {
        for (var index = at; index < at + count; index++) {
          sheet.cell(
              rows
                  ? SmlCellRef(entry.key, index)
                  : SmlCellRef(index, entry.key),
            )
            ..assignFormat(entry.value)
            ..hyperlink = null;
        }
      }
    };
  }

  static bool _hasFormat(SmlCell cell) {
    final plain = SmlCell(ref: cell.ref);
    return cell.styleIndex != plain.styleIndex ||
        cell.horizontalAlign != plain.horizontalAlign ||
        cell.wrapText != plain.wrapText ||
        cell.fillRgb != plain.fillRgb ||
        cell.fontRgb != plain.fontRgb ||
        cell.fontBold != plain.fontBold ||
        cell.fontItalic != plain.fontItalic ||
        cell.fontSize != plain.fontSize ||
        cell.fontFamily != plain.fontFamily ||
        cell.borderRgb != plain.borderRgb ||
        cell.borderWidth != plain.borderWidth ||
        cell.locked != plain.locked;
  }

  // The parts of the file that this model keeps as they are.

  Iterable<(PackagePart, XmlElement)> _related(
    SmlWorksheet tab,
    String type,
  ) sync* {
    final package = workbook.package;
    final uri = tab.sourcePartUri;
    if (package == null || uri == null) return;
    final relationships = package.relationshipsFor(uri);
    for (final relationship in relationships.byType(type)) {
      if (relationship.targetMode != RelationshipTargetMode.internal) continue;
      final part = package.getPart(relationships.resolve(relationship));
      final root = part == null
          ? null
          : XmlDocument.parse(part.readText()).root;
      if (part != null && root != null) yield (part, root);
    }
  }

  Iterable<(PackagePart, XmlElement)> _tableParts() => _related(
    sheet,
    '${OfficeNamespaces.r}/table',
  ).where((part) => part.$2.getAttribute('ref') != null);

  Iterable<(PackagePart, XmlElement)> _pivotParts() =>
      _related(sheet, '${OfficeNamespaces.r}/pivotTable').where(
        (part) => part.$2.firstChild('location')?.getAttribute('ref') != null,
      );

  List<(PackagePart, String)> _nativeChanges() {
    final package = workbook.package;
    if (package == null) return const [];
    final changes = <(PackagePart, String)>[];
    void add(PackagePart part, XmlElement root) =>
        changes.add((part, XmlDocument(root: root).toXmlString()));
    for (final (part, root)
        in _whole ? const <(PackagePart, XmlElement)>[] : _tableParts()) {
      if (_range(SmlRange.parse(root.getAttribute('ref')!)) == null) continue;
      _moveNativeTable(root);
      add(part, root);
    }
    for (final (part, root)
        in _whole ? const <(PackagePart, XmlElement)>[] : _pivotParts()) {
      final location = root.firstChild('location')!;
      location.setAttribute('ref', _refs(location.getAttribute('ref')!)!);
      add(part, root);
    }
    if (sheet.sourceDrawingAttachment?.part case final part?
        when !_whole && SheetDrawingIo.keepsAnchors(package, part)) {
      final root = XmlDocument.parse(part.readText()).root;
      if (root != null) {
        _moveAnchors(root);
        add(part, root);
      }
    }
    for (final tab in _tabs) {
      final uri = tab.sourcePartUri;
      final part = uri == null ? null : package.getPart(uri);
      if (part == null) continue;
      final text = part.readText();
      final own = identical(tab, sheet);
      if (!RegExp(
        own
            ? r'<(?:\w+:)?(?:rowBreaks|colBreaks|autoFilter|extLst|ignoredErrors|protectedRange|conditionalFormatting|dataValidation|cellWatch)\b'
            : r'<(?:\w+:)?(?:extLst|conditionalFormatting|dataValidation)\b',
      ).hasMatch(text)) {
        continue;
      }
      final root = XmlDocument.parse(text).root;
      if (root != null && _moveNativeSheet(root, tab)) add(part, root);
    }
    for (final entry in package.parts.toList()) {
      if (!entry.contentType.contains('chart')) continue;
      final part = package.getPart(entry.uri);
      if (part == null) continue;
      final text = part.readText();
      if (!text.contains(':f>')) continue;
      final root = XmlDocument.parse(text).root;
      if (root != null && _moveChartFormulas(root)) add(part, root);
    }
    return changes;
  }

  /// Text boxes, arrows and other shapes go with their cells.
  void _moveAnchors(XmlElement parent) {
    final (name, offset) = rows ? ('row', 'rowOff') : ('col', 'colOff');
    int? move(XmlElement? marker) {
      final place = marker?.firstChild(name);
      final before = int.tryParse(place?.text.trim() ?? '');
      if (before == null) return null;
      final after = _index(before);
      place!.text = '${after ?? math.min(at, _limit - 1)}';
      if (after == null) marker!.firstChild(offset)?.text = '0';
      return int.parse(place.text) - before;
    }

    for (final anchor in parent.childElements) {
      if (!anchor.localName.endsWith('Anchor')) {
        // Alternates have their anchors within.
        if (const {
          'AlternateContent',
          'Choice',
          'Fallback',
        }.contains(anchor.localName)) {
          _moveAnchors(anchor);
        }
        continue;
      }
      if (anchor.getAttribute('editAs') == 'absolute') continue;
      final moved = move(anchor.firstChild('from'));
      final to = anchor.firstChild('to');
      if (anchor.getAttribute('editAs') == 'oneCell') {
        final place = to?.firstChild(name);
        final before = int.tryParse(place?.text.trim() ?? '');
        if (before != null && moved != null) place!.text = '${before + moved}';
      } else {
        move(to);
      }
    }
  }

  void _moveNativeTable(XmlElement root) {
    final before = SmlRange.parse(root.getAttribute('ref')!);
    final after = _range(before)!;
    root.setAttribute('ref', '${after.start.a1}:${after.end.a1}');
    final columns = root.firstChild('tableColumns');
    if (!rows && columns != null) {
      final all = columns.childrenNamed('tableColumn');
      if (delete) {
        for (final (index, column) in all.indexed) {
          if (_index(before.minCol + index) == null) {
            columns.children.remove(column);
          }
        }
      } else if (at > before.minCol && at <= before.maxCol) {
        var id = 0;
        final names = <String>{};
        for (final column in all) {
          id = math.max(id, int.tryParse(column.getAttribute('id') ?? '') ?? 0);
          names.add((column.getAttribute('name') ?? '').toLowerCase());
        }
        var place = columns.children.indexOf(all[at - before.minCol]);
        var number = 1;
        for (var i = 0; i < count; i++) {
          while (names.contains('column$number')) {
            number++;
          }
          final column =
              XmlElement(
                  localName: 'tableColumn',
                  prefix: columns.prefix,
                  namespaceUri: columns.namespaceUri,
                )
                ..setAttribute('id', '${++id}')
                ..setAttribute('name', 'Column${number++}')
                ..parent = columns;
          columns.children.insert(place++, column);
        }
      }
      columns.setAttribute(
        'count',
        '${columns.childrenNamed('tableColumn').length}',
      );
    }
    for (final filter in root.childrenNamed('autoFilter')) {
      if (!_moveNativeFilter(filter)) root.children.remove(filter);
    }
    for (final sort in root.childrenNamed('sortState')) {
      if (!_moveSort(sort)) root.children.remove(sort);
    }
  }

  bool _moveNativeFilter(XmlElement filter) {
    final ref = filter.getAttribute('ref');
    if (ref == null) return true;
    final SmlRange before;
    try {
      before = SmlRange.parse(ref);
    } on FormatException {
      return true;
    }
    final after = _range(before);
    if (after == null || rows && _index(before.minRow) == null) return false;
    filter.setAttribute('ref', '${after.start.a1}:${after.end.a1}');
    if (!rows) {
      for (final column in filter.childrenNamed('filterColumn')) {
        final id = int.tryParse(column.getAttribute('colId') ?? '');
        if (id == null) continue;
        final moved = _index(before.minCol + id);
        if (moved == null) {
          filter.children.remove(column);
        } else {
          column.setAttribute('colId', '${moved - after.minCol}');
        }
      }
    }
    for (final sort in filter.childrenNamed('sortState')) {
      if (!_moveSort(sort)) filter.children.remove(sort);
    }
    return true;
  }

  bool _moveSort(XmlElement sort) {
    if (!_moveAttribute(sort, 'ref')) return false;
    for (final condition in sort.childrenNamed('sortCondition')) {
      if (!_moveAttribute(condition, 'ref')) sort.children.remove(condition);
    }
    return sort.childrenNamed('sortCondition').isNotEmpty;
  }

  bool _moveAttribute(XmlElement element, String name) {
    final refs = element.getAttribute(name);
    if (refs == null) return true;
    final moved = _refs(refs);
    if (moved == null) return false;
    element.setAttribute(name, moved);
    return true;
  }

  bool _moveText(XmlElement element, SmlWorksheet tab) {
    final before = element.text;
    final after = _formula(before, tab);
    if (after == before) return false;
    element.text = after;
    return true;
  }

  bool _moveNativeSheet(XmlElement root, SmlWorksheet tab) {
    final own = identical(tab, sheet);
    var changed = false;
    void breaks(XmlElement parent) {
      final seen = <int>{};
      for (final item in parent.childrenNamed('brk')) {
        final id = int.tryParse(item.getAttribute('id') ?? '');
        if (id == null) continue;
        final moved = _index(id) ?? at;
        if (moved <= 0 || !seen.add(moved)) {
          parent.children.remove(item);
        } else {
          item.setAttribute('id', '$moved');
        }
      }
      final left = parent.childrenNamed('brk');
      parent
        ..setAttribute('count', '${left.length}')
        ..setAttribute(
          'manualBreakCount',
          '${left.where((item) => item.getAttribute('man') == '1').length}',
        );
    }

    // Rules live in the main part and, for newer kinds, in its extensions.
    void rules(XmlElement element) {
      for (final child in element.childElements.toList()) {
        switch (child.localName) {
          case 'conditionalFormatting' ||
              'dataValidation' ||
              'sparkline' ||
              'ignoredError' ||
              'protectedRange' ||
              'cellWatch':
            if (own) {
              final areas = [
                for (final node in child.childElements)
                  if (node.localName == 'sqref') node,
              ];
              var left =
                  _moveAttribute(child, 'sqref') && _moveAttribute(child, 'r');
              for (final area in areas) {
                final moved = _refs(area.text);
                moved == null ? left = false : area.text = moved;
              }
              changed = true;
              if (!left) {
                element.children.remove(child);
                continue;
              }
            }
            rules(child);
          case 'f' || 'formula' || 'formula1' || 'formula2':
            // Text and date rules keep words here, never bare references.
            if (child.childElements.isEmpty) {
              if (_moveText(child, tab)) changed = true;
            } else {
              rules(child);
            }
          default:
            rules(child);
        }
      }
    }

    for (final child in root.childElements.toList()) {
      switch (child.localName) {
        case 'rowBreaks' when own && rows:
        case 'colBreaks' when own && !rows:
          breaks(child);
          changed = true;
        case 'autoFilter' when own:
          if (!_moveNativeFilter(child)) root.children.remove(child);
          changed = true;
        case 'sortState' when own:
          if (!_moveSort(child)) root.children.remove(child);
          changed = true;
        case 'conditionalFormatting' ||
            'dataValidations' ||
            'ignoredErrors' ||
            'protectedRanges' ||
            'cellWatches' ||
            'extLst':
          if (child.localName == 'conditionalFormatting') {
            final holder = XmlElement(localName: 'holder');
            holder.children.add(child);
            rules(holder);
            if (holder.children.isEmpty) root.children.remove(child);
          } else {
            rules(child);
            if (child.localName != 'extLst') {
              if (child.childElements.isEmpty) {
                root.children.remove(child);
              } else if (child.getAttribute('count') != null) {
                child.setAttribute('count', '${child.childElements.length}');
              }
            }
          }
      }
    }
    return changed;
  }

  bool _moveChartFormulas(XmlElement element) {
    var changed = false;
    for (final child in element.childElements) {
      if (child.localName == 'f' && child.childElements.isEmpty) {
        final before = child.text;
        final after = _formula(before, null);
        if (after != before) {
          child.text = after;
          changed = true;
        }
      } else if (_moveChartFormulas(child)) {
        changed = true;
      }
    }
    return changed;
  }
}

/// Everything that a [SmlStructureEdit] may change, as it is now. The cells
/// themselves stay the same objects, because other steps of the history refer
/// to them.
/// Inserts a sheet into a workbook, moves it or deletes it, as one change that
/// can be undone. Names of single sheets stay with them, and references to a
/// deleted sheet become `#REF!`.
class SmlSheetsEdit {
  /// Puts [sheet], which has the names [localNames] of its own, at [index].
  SmlSheetsEdit.insert(
    this.workbook,
    this.sheet,
    int this.index, {
    this.localNames = const [],
  }) : _content = null;

  /// Moves [sheet] so that it is at [index] afterwards.
  SmlSheetsEdit.move(this.workbook, this.sheet, int this.index)
    : localNames = const [],
      _content = null;

  /// Throws an [ArgumentError] if no other sheet could be seen without it.
  SmlSheetsEdit.delete(this.workbook, this.sheet)
    : index = null,
      localNames = const [],
      _content = SmlStructureEdit._whole(workbook, sheet) {
    if (workbook.sheets.length == 1) {
      throw ArgumentError('Cannot delete the only worksheet');
    }
    if (!workbook.sheets.any(
      (other) => !identical(other, sheet) && !other.hidden,
    )) {
      throw ArgumentError('Cannot delete the only visible worksheet');
    }
  }

  final SmlWorkbook workbook;
  final SmlWorksheet sheet;

  /// Where the sheet is afterwards, or null if it is deleted.
  final int? index;
  final List<SmlDefinedName> localNames;
  final SmlStructureEdit? _content;
  void Function()? _undo;

  void apply() {
    assert(_undo == null);
    final before = _capture();
    _content?.apply();
    final sheets = [...workbook.sheets];
    workbook.sheets.remove(sheet);
    if (index case final index?) workbook.sheets.insert(index, sheet);
    int? moved(int? index) => index == null || index < 0
        ? index
        : index >= sheets.length
        ? index
        : workbook.sheets.indexOf(sheets[index]);
    bool gone(SmlDefinedName name) =>
        name.localSheetId != null &&
        (name.localSheetId = moved(name.localSheetId)) == -1;
    workbook.namedRanges.removeWhere(gone);
    workbook.formulaNames.removeWhere(gone);
    for (final name in localNames) {
      name.localSheetId = index;
      name is SmlNamedRange
          ? workbook.namedRanges.add(name)
          : workbook.formulaNames.add(name as SmlFormulaName);
    }
    final active = workbook.importedActiveSheetIndex;
    final next = moved(active);
    workbook.importedActiveSheetIndex = next == -1
        ? math.min(active!, workbook.sheets.length - 1)
        : next;
    _undo = before;
  }

  void undo() {
    _undo!();
    _undo = null;
    _content?.undo();
  }

  void Function() _capture() {
    final sheets = [...workbook.sheets];
    final ranges = [...workbook.namedRanges];
    final formulas = [...workbook.formulaNames];
    final scopes = [
      for (final name in workbook.definedNames) (name, name.localSheetId),
    ];
    final active = workbook.importedActiveSheetIndex;
    return () {
      void restore<T>(List<T> list, List<T> before) => list
        ..clear()
        ..addAll(before);
      restore(workbook.sheets, sheets);
      restore(workbook.namedRanges, ranges);
      restore(workbook.formulaNames, formulas);
      for (final (name, scope) in scopes) {
        name.localSheetId = scope;
      }
      workbook.importedActiveSheetIndex = active;
    };
  }
}

class _StructureState {
  _StructureState(this.workbook, this.sheet) {
    void list<T>(List<T> items) {
      final before = [...items];
      _restore.add(
        () => items
          ..clear()
          ..addAll(before),
      );
    }

    void map<K, V>(Map<K, V> items) {
      final before = {...items};
      _restore.add(
        () => items
          ..clear()
          ..addAll(before),
      );
    }

    for (final row in sheet.rows.values) {
      final cells = {...row.cells};
      _restore.add(() {
        row.cells
          ..clear()
          ..addAll(cells);
        for (final entry in cells.entries) {
          entry.value.ref = SmlCellRef(entry.key, row.index);
        }
      });
    }
    map(sheet.rows);
    for (final tab in workbook.sheets) {
      for (final cell in tab.allCells) {
        final formula = cell.formula;
        final link = cell.hyperlink;
        final anchor = cell.spillAnchor;
        final spill = cell.currentSpillRange;
        final mode = cell.arrayMode;
        if (formula == null && link == null && anchor == null) continue;
        final value = cell.value;
        _restore.add(() {
          cell
            ..formula = formula
            ..arrayMode = mode
            ..hyperlink = link;
          if (anchor != null) {
            cell
              ..value = value
              ..spillAnchor = anchor;
          }
          if (spill != null) cell.spillRange = spill;
        });
      }
      list(tab.validations);
      list(tab.importedExtendedValidations);
      for (final rule in tab.activeValidations) {
        final (range, formula1, formula2, source) = (
          rule.range,
          rule.formula1,
          rule.formula2,
          rule.listSourceRange,
        );
        _restore.add(
          () => rule
            ..range = range
            ..formula1 = formula1
            ..formula2 = formula2
            ..listSourceRange = source,
        );
      }
      // Rules are replaced, not changed.
      list(tab.conditionalFormats);
      list(tab.importedExtendedConditionalFormats);
      map(tab.importedSharedFormulas);
      final (validation, conditional) = (
        tab.sourceValidationState,
        tab.sourceConditionalFormatState,
      );
      _restore.add(
        () => tab
          ..sourceValidationState = validation
          ..sourceConditionalFormatState = conditional,
      );
      for (final pivot in tab.pivots) {
        final (source, range) = (pivot.source, pivot.range);
        _restore.add(
          () => pivot
            ..source = source
            ..range = range,
        );
      }
      for (final drawing in tab.drawings) {
        _drawing(drawing);
      }
    }
    list(workbook.namedRanges);
    for (final name in workbook.namedRanges) {
      final range = name.range;
      _restore.add(() => name.range = range);
    }
    for (final name in workbook.formulaNames) {
      final formula = name.formula;
      _restore.add(() => name.formula = formula);
    }
    final columns = sheet.captureColumns();
    final heights = {
      for (final row in sheet.rowHeights.keys) row: sheet.captureRowHeight(row),
    };
    final authored = sheet.captureAuthoredRowHeights();
    final hidden = {...sheet.hiddenRows};
    _restore.add(() {
      sheet
        ..restoreColumns(columns)
        ..restoreRowHeights(heights, authoredAttributes: authored);
      sheet.hiddenRows
        ..clear()
        ..addAll(hidden);
    });
    map(sheet.rowOutlineLevels);
    list(sheet.merges);
    list(sheet.comments);
    for (final comment in sheet.comments) {
      final ref = comment.ref;
      _restore.add(() => comment.ref = ref);
    }
    final filterMode = sheet.retainsImportedFilterMode;
    final (filter, area, titleRows, titleColumns) = (
      sheet.autoFilter,
      sheet.printArea,
      sheet.printTitleRows,
      sheet.printTitleCols,
    );
    _restore.add(() {
      sheet
        ..autoFilter = filter
        ..printArea = area
        ..printTitleRows = titleRows
        ..printTitleCols = titleColumns;
      if (filterMode) sheet.rememberImportedFilterMode();
    });
    list(sheet.importedTableFilters);
    for (final tab in workbook.sheets) {
      list(tab.sparklines);
      for (final line in tab.sparklines) {
        final source = line.source;
        _restore.add(() => line.source = source);
      }
    }
    list(sheet.tables);
    for (final table in sheet.tables) {
      final range = table.range;
      _restore.add(() => table.range = range);
      list(table.columnNames);
    }
    final rowBreaks = {...sheet.importedRowPageBreaks};
    final columnBreaks = {...sheet.importedColumnPageBreaks};
    _restore.add(
      () => sheet.restorePageBreaks(rows: rowBreaks, columns: columnBreaks),
    );
    final package = workbook.package;
    if (package == null) return;
    for (final entry in package.parts) {
      if (!entry.isLoaded) continue;
      final kind = entry.contentType;
      if (!kind.contains('spreadsheetml.worksheet') &&
          !kind.contains('spreadsheetml.table') &&
          !kind.contains('spreadsheetml.pivotTable') &&
          !kind.contains('chart') &&
          !kind.contains('drawing')) {
        continue;
      }
      final bytes = entry.bytesView;
      _restore.add(() {
        final part = package.getPart(entry.uri);
        if (part != null && !identical(part.bytesView, bytes)) {
          part.writeBytes(bytes);
        }
      });
    }
  }

  final SmlWorkbook workbook;
  final SmlWorksheet sheet;
  final _restore = <void Function()>[];

  void _drawing(SmlDrawing drawing) {
    final (row, col) = (drawing.row, drawing.col);
    final source = (drawing.sourceFromA1, drawing.sourceToA1);
    final labels = (drawing.labelsFromA1, drawing.labelsToA1);
    final state = drawing.sourceChartState;
    _restore.add(
      () => drawing
        ..row = row
        ..col = col
        ..sourceFromA1 = source.$1
        ..sourceToA1 = source.$2
        ..labelsFromA1 = labels.$1
        ..labelsToA1 = labels.$2
        ..sourceChartState = state,
    );
  }

  void restore() {
    for (final step in _restore) {
      step();
    }
  }
}

/// Rewrites each reference in [formula] to the sheet [target], by name or, if
/// [unqualified], without one. [move] receives the address after the name and
/// whether it is of whole rows or columns; null makes it `#REF!`.
String mapSheetReferences(
  String formula,
  String target,
  String? Function(String address, bool axis) move, {
  required bool unqualified,
}) {
  final List<FormulaToken> tokens;
  try {
    tokens = FormulaLexer(formula).tokenize();
  } on Object {
    return formula;
  }
  final out = StringBuffer();
  var last = 0;
  for (var i = 0; i < tokens.length; i++) {
    final token = tokens[i];
    if (token.kind != FormulaTokenKind.cell &&
        token.kind != FormulaTokenKind.range &&
        token.kind != FormulaTokenKind.wholeAxisRange) {
      continue;
    }
    // `LOG10(` looks like a cell, but is a function.
    if (i + 1 < tokens.length &&
        tokens[i + 1].kind == FormulaTokenKind.lparen) {
      continue;
    }
    if (token.start < last || token.end > formula.length) continue;
    final source = formula.substring(token.start, token.end);
    final bang = source.lastIndexOf('!');
    var hits = unqualified;
    if (bang >= 0) {
      var prefix = source.substring(0, bang);
      if (prefix.contains('[') || prefix.contains(':')) continue;
      if (prefix.length >= 2 &&
          prefix.startsWith("'") &&
          prefix.endsWith("'")) {
        prefix = prefix.substring(1, prefix.length - 1).replaceAll("''", "'");
      }
      hits = prefix.toLowerCase() == target.toLowerCase();
    }
    if (!hits) continue;
    final address = source.substring(bang + 1);
    final moved = move(address, token.kind == FormulaTokenKind.wholeAxisRange);
    if (moved == address) continue;
    out
      ..write(formula.substring(last, token.start))
      ..write(
        moved == null ? '#REF!' : '${source.substring(0, bang + 1)}$moved',
      );
    last = token.end;
  }
  if (last == 0) return formula;
  out.write(formula.substring(last));
  return out.toString();
}

/// Moves an inclusive interval for a structural insert or delete. Null if it
/// is gone.
(int, int)? _shiftSpan(
  int a,
  int b,
  int at,
  int count,
  bool delete,
  int limit,
) {
  if (!delete) {
    final na = a >= at ? a + count : a;
    if (na >= limit) return null;
    return (na, math.min(b >= at ? b + count : b, limit - 1));
  }
  final end = at + count;
  final na = a < at ? a : (a >= end ? a - count : at);
  final nb = b < at ? b : (b >= end ? b - count : at - 1);
  return nb < na ? null : (na, nb);
}

final _endpoint = RegExp(r'^(\$?)([A-Za-z]{1,3})(\$?)([0-9]+)$');

String _letters(int col) =>
    SmlCellRef(col, 0).a1.replaceAll(RegExp(r'[0-9]'), '');

String? _moveAddress(
  String address,
  bool axis,
  bool rows,
  int at,
  int count,
  bool delete,
) {
  final limit = rows
      ? SmlWorksheet.excelRowCount
      : SmlWorksheet.excelColumnCount;
  final parts = address.split(':');
  if (axis) {
    final columnAxis = RegExp(r'^\$?[A-Za-z]{1,3}$').hasMatch(parts.first);
    if (columnAxis == rows) return address;
    int index(String part) {
      final bare = part.replaceAll(r'$', '');
      return columnAxis
          ? SmlCellRef.parse('${bare}1').col
          : int.parse(bare) - 1;
    }

    final a = index(parts.first);
    final b = index(parts.last);
    final span = _shiftSpan(
      math.min(a, b),
      math.max(a, b),
      at,
      count,
      delete,
      limit,
    );
    if (span == null) return null;
    String write(String part, int value) {
      final fixed = part.startsWith(r'$') ? r'$' : '';
      return '$fixed${columnAxis ? _letters(value) : value + 1}';
    }

    return parts.length == 1
        ? write(parts.first, span.$1)
        : '${write(parts.first, span.$1)}:${write(parts.last, span.$2)}';
  }
  final matches = [for (final part in parts) _endpoint.firstMatch(part)];
  if (matches.any((match) => match == null)) return address;
  final refs = [
    for (final match in matches) SmlCellRef.parse(match!.group(0)!),
  ];
  final a = rows ? refs.first.row : refs.first.col;
  final b = rows ? refs.last.row : refs.last.col;
  final span = _shiftSpan(
    math.min(a, b),
    math.max(a, b),
    at,
    count,
    delete,
    limit,
  );
  if (span == null) return null;
  String write(RegExpMatch match, SmlCellRef ref, int value) {
    final col = rows ? ref.col : value;
    final row = rows ? value : ref.row;
    return '${match.group(1)}${_letters(col)}${match.group(3)}${row + 1}';
  }

  final first = write(matches.first!, refs.first, span.$1);
  return parts.length == 1
      ? first
      : '$first:${write(matches.last!, refs.last, span.$2)}';
}
