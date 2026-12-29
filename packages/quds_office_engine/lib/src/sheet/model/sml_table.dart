import '../styles/sml_styles.dart';
import 'sml_workbook.dart';

/// A part of a table that a formula refers to, such as `[#Totals]`.
enum SmlTablePart { all, headers, data, totals, thisRow }

/// How a table is colored, as `RRGGBB` or empty for none.
typedef SmlTableLook = ({
  String headerFill,
  String headerText,
  bool headerBold,

  /// The first and every other row below the header, and those between.
  String band,
  String otherBand,

  /// Lines between the rows, and those around the header and the totals.
  String line,
  String edge,
});

/// An Excel Table (ListObject).
class SmlTable {
  /// SmlTable API.
  SmlTable({
    required this.name,
    required this.range,
    this.headerRow = true,
    this.totalsRow = false,
    this.bandedRows = true,
    this.bandedColumns = false,
    this.emphasizesFirstColumn = false,
    this.emphasizesLastColumn = false,
    this.styleName = defaultStyle,
    List<String>? columnNames,
    this.sourcePartUri,
  }) : columnNames = columnNames ?? [];

  static const defaultStyle = 'TableStyleMedium2';

  /// name API.
  String name;

  /// All cells, those of the header and the totals included.
  SmlRange range;

  /// headerRow API.
  bool headerRow;

  /// Whether the last row has totals.
  bool totalsRow;

  /// bandedRows API.
  bool bandedRows;
  bool bandedColumns;
  bool emphasizesFirstColumn;
  bool emphasizesLastColumn;

  /// One of the table styles of Excel, or null for a table without any.
  String? styleName;

  /// The names of the columns when they were read or last saved. The cells of
  /// the header count, if there is one.
  final List<String> columnNames;

  /// The part of the file that has the table.
  String? sourcePartUri;

  /// Whether the table has a filter, or had one before it was taken away.
  bool hadFilter = false;

  /// What its filter covers: all but the totals.
  SmlRange get filterRange => SmlRange(
    range.start,
    SmlCellRef(range.maxCol, range.maxRow - (totalsRow ? 1 : 0)),
  );

  /// Takes all from [source] but what its file has.
  void assign(SmlTable source) {
    name = source.name;
    range = source.range;
    headerRow = source.headerRow;
    totalsRow = source.totalsRow;
    bandedRows = source.bandedRows;
    bandedColumns = source.bandedColumns;
    emphasizesFirstColumn = source.emphasizesFirstColumn;
    emphasizesLastColumn = source.emphasizesLastColumn;
    styleName = source.styleName;
    hadFilter = source.hadFilter;
    columnNames
      ..clear()
      ..addAll(source.columnNames);
  }

  SmlTable copy({String? name}) => SmlTable(
    name: name ?? this.name,
    range: range,
    headerRow: headerRow,
    totalsRow: totalsRow,
    bandedRows: bandedRows,
    bandedColumns: bandedColumns,
    emphasizesFirstColumn: emphasizesFirstColumn,
    emphasizesLastColumn: emphasizesLastColumn,
    styleName: styleName,
    columnNames: [...columnNames],
  );

  /// headerName API.
  String headerName(SmlWorksheet sheet, int col) {
    if (!range.contains(col, range.minRow)) return '';
    final index = col - range.minCol;
    final saved = index < columnNames.length ? columnNames[index] : '';
    if (!headerRow) return saved.isEmpty ? 'Column${index + 1}' : saved;
    final text =
        sheet.cellOrNull(SmlCellRef(col, range.minRow))?.asString ?? '';
    return text.isEmpty ? saved : text;
  }

  /// Notes the names of the columns, by which formulas still find them when the
  /// header changes.
  void rememberColumns(SmlWorksheet sheet) => columnNames
    ..clear()
    ..addAll([
      for (var col = range.minCol; col <= range.maxCol; col++)
        headerName(sheet, col),
    ]);

  int get _firstDataRow => headerRow ? range.minRow + 1 : range.minRow;
  int get _lastDataRow => totalsRow ? range.maxRow - 1 : range.maxRow;

  int? _column(SmlWorksheet sheet, String name) {
    final wanted = name.trim().toUpperCase();
    for (var col = range.minCol; col <= range.maxCol; col++) {
      if (headerName(sheet, col).trim().toUpperCase() == wanted) return col;
    }
    // A header may have changed, and the formula still have its old name.
    final saved = columnNames.indexWhere(
      (name) => name.trim().toUpperCase() == wanted,
    );
    return saved < 0 || range.minCol + saved > range.maxCol
        ? null
        : range.minCol + saved;
  }

  /// dataRangeForColumn API.
  SmlRange? dataRangeForColumn(SmlWorksheet sheet, String header) {
    final col = _column(sheet, header);
    if (col == null) return null;
    final data = dataRange;
    return SmlRange(SmlCellRef(col, data.minRow), SmlCellRef(col, data.maxRow));
  }

  /// dataRange API.
  SmlRange get dataRange => _firstDataRow > _lastDataRow
      ? range
      : SmlRange(
          SmlCellRef(range.minCol, _firstDataRow),
          SmlCellRef(range.maxCol, _lastDataRow),
        );

  /// What a reference such as `Items[Price]` on [sheet] refers to, if it is one
  /// of its own tables.
  static SmlRange? resolveRef(SmlWorksheet sheet, String token) {
    final reference = SmlTableReference.parse(token);
    if (reference == null) return null;
    for (final table in sheet.tables) {
      if (table.name.toUpperCase() != reference.table.toUpperCase()) continue;
      return reference.rangeIn(table, sheet, null);
    }
    return null;
  }

  static final _styles = RegExp(r'^TableStyle(Light|Medium|Dark)(\d+)$');

  /// The colors of [styleName] with those of the file's theme. Close to Excel,
  /// but without the finer lines of some styles.
  SmlTableLook? look(List<String> themeColors) {
    final match = _styles.firstMatch(styleName ?? '');
    if (match == null) return null;
    final number = int.parse(match[2]!);
    if (number < 1) return null;
    // Seven of a kind: one in gray and one for each accent of the theme.
    final accent = (number - 1) % 7;
    final kind = (number - 1) ~/ 7;
    String color(double white) => accent == 0
        ? switch (white) {
            0 => '000000',
            < 0.5 => '7F7F7F',
            < 0.7 => 'A6A6A6',
            _ => 'D9D9D9',
          }
        : SmlStyleSheet.resolveColor(
            theme: '${3 + accent}',
            tint: white == 0 ? null : '$white',
            themeColors: themeColors.isEmpty
                ? SmlStyleSheet().themeColors
                : themeColors,
          ).toUpperCase();
    final plain = color(0);
    SmlTableLook make({
      String headerFill = '',
      String headerText = '',
      String band = '',
      String otherBand = '',
      String line = '',
      String? edge,
    }) => (
      headerFill: headerFill,
      headerText: headerText,
      headerBold: true,
      band: band,
      otherBand: otherBand,
      line: line,
      edge: edge ?? plain,
    );
    return switch ((match[1], kind)) {
      ('Light', 0) => make(headerText: plain, band: color(0.8)),
      ('Light', 1) => make(
        headerFill: plain,
        headerText: 'FFFFFF',
        line: plain,
      ),
      ('Light', _) => make(band: color(0.8), line: plain),
      ('Medium', 0) => make(
        headerFill: plain,
        headerText: 'FFFFFF',
        band: color(0.8),
        line: color(0.4),
      ),
      ('Medium', 1) => make(
        headerFill: plain,
        headerText: 'FFFFFF',
        band: color(0.6),
        otherBand: color(0.8),
        line: 'FFFFFF',
        edge: 'FFFFFF',
      ),
      ('Medium', 2) => make(
        headerFill: plain,
        headerText: 'FFFFFF',
        band: 'D9D9D9',
        edge: '000000',
      ),
      ('Medium', _) => make(
        headerFill: color(0.8),
        band: color(0.6),
        otherBand: color(0.8),
        line: color(0.4),
      ),
      _ => make(
        headerFill: '000000',
        headerText: 'FFFFFF',
        band: color(0.4),
        otherBand: color(0.6),
        edge: 'FFFFFF',
      ),
    };
  }

  /// How the cell at [col] and [row] is colored by [look].
  ({String fill, String text, bool bold})? cellLook(
    SmlTableLook look,
    int col,
    int row,
  ) {
    if (!range.contains(col, row)) return null;
    if (headerRow && row == range.minRow) {
      return (
        fill: look.headerFill,
        text: look.headerText,
        bold: look.headerBold,
      );
    }
    if (totalsRow && row == range.maxRow) {
      return (fill: '', text: '', bold: true);
    }
    final odd = bandedRows
        ? (row - _firstDataRow).isEven
        : bandedColumns && (col - range.minCol).isEven;
    return (
      fill: odd ? look.band : look.otherBand,
      text: '',
      bold:
          emphasizesFirstColumn && col == range.minCol ||
          emphasizesLastColumn && col == range.maxCol,
    );
  }
}

/// A reference such as `Items[[#Totals],[Price]:[Tax]]`.
class SmlTableReference {
  const SmlTableReference._(this.table, this.parts, this.from, this.to);

  /// The name of the table, or empty in a formula within it.
  final String table;
  final Set<SmlTablePart> parts;

  /// The first and the last column, or null for all.
  final String? from;
  final String? to;

  static const _parts = {
    '#all': SmlTablePart.all,
    '#headers': SmlTablePart.headers,
    '#data': SmlTablePart.data,
    '#totals': SmlTablePart.totals,
    '#this row': SmlTablePart.thisRow,
  };

  static final _cache = <String, SmlTableReference?>{};

  /// Null if [text] is not a reference to a table, or to one of another file.
  static SmlTableReference? parse(String text) {
    if (_cache.length > 4096) _cache.clear();
    return _cache.putIfAbsent(text, () => _parse(text.trim()));
  }

  static SmlTableReference? _parse(String text) {
    final bracket = text.indexOf('[');
    if (bracket < 0) {
      return text.isEmpty || text.contains('!')
          ? null
          : SmlTableReference._(text, const {}, null, null);
    }
    final table = text.substring(0, bracket).trim();
    if (table.contains('!') || !text.endsWith(']')) return null;
    var inner = text.substring(bracket + 1, text.length - 1).trim();
    final parts = <SmlTablePart>{};
    if (inner.startsWith('@')) {
      parts.add(SmlTablePart.thisRow);
      inner = inner.substring(1).trim();
    }
    if (inner.isEmpty) return SmlTableReference._(table, parts, null, null);
    if (!inner.startsWith('[')) {
      final part = _parts[inner.toLowerCase()];
      if (part != null) {
        return SmlTableReference._(table, {part}, null, null);
      }
      if (inner.startsWith('#')) return null;
      final name = plain(inner);
      return SmlTableReference._(table, parts, name, name);
    }
    String? from;
    String? to;
    var range = false;
    var i = 0;
    while (i < inner.length) {
      final char = inner[i];
      if (char == '[') {
        final start = ++i;
        while (i < inner.length && inner[i] != ']') {
          i += inner[i] == "'" ? 2 : 1;
        }
        if (i >= inner.length) return null;
        final item = inner.substring(start, i++);
        final part = _parts[item.trim().toLowerCase()];
        if (part != null) {
          parts.add(part);
        } else if (from == null) {
          from = to = plain(item);
        } else if (range) {
          to = plain(item);
        } else {
          return null;
        }
        range = false;
      } else {
        if (char == ':') {
          range = true;
        } else if (char != ',' && char != ';' && char != ' ') {
          return null;
        }
        i++;
      }
    }
    return SmlTableReference._(table, parts, from, to);
  }

  /// [name] as cells have it. Some signs have an apostrophe before them
  /// in formulas.
  static String plain(String name) =>
      name.replaceAllMapped(RegExp("'(.)"), (match) => match[1]!);

  static String escape(String name) =>
      name.replaceAllMapped(RegExp(r"[\[\]#'@]"), (match) => "'${match[0]}");

  /// The cells of [table] on [sheet] that are meant in a formula in [row], or
  /// null if there are none.
  SmlRange? rangeIn(SmlTable table, SmlWorksheet sheet, int? row) {
    final range = table.range;
    final first = from == null ? range.minCol : table._column(sheet, from!);
    final last = to == null ? range.maxCol : table._column(sheet, to!);
    if (first == null || last == null) return null;
    int? top;
    int? bottom;
    void add(int a, int b) {
      top = top == null || a < top! ? a : top;
      bottom = bottom == null || b > bottom! ? b : bottom;
    }

    final data = table.dataRange;
    if (parts.isEmpty || parts.contains(SmlTablePart.data)) {
      add(data.minRow, data.maxRow);
    }
    if (parts.contains(SmlTablePart.all)) add(range.minRow, range.maxRow);
    if (parts.contains(SmlTablePart.headers)) {
      if (!table.headerRow) return null;
      add(range.minRow, range.minRow);
    }
    if (parts.contains(SmlTablePart.totals)) {
      if (!table.totalsRow) return null;
      add(range.maxRow, range.maxRow);
    }
    if (parts.contains(SmlTablePart.thisRow)) {
      if (row == null || row < data.minRow || row > data.maxRow) return null;
      add(row, row);
    }
    return SmlRange(
      SmlCellRef(first < last ? first : last, top!),
      SmlCellRef(first < last ? last : first, bottom!),
    );
  }
}
