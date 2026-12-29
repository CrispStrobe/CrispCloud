part of 'word_table.dart';

enum WordTableSortKind { text, number }

/// Sorts by a zero-based logical grid column, including positions under spans.
typedef WordTableSortKey = ({
  int column,
  WordTableSortKind kind,
  bool descending,
});

List<List<WmlTableRow>>? _sortedTableRowGroups(
  WmlTable table,
  List<WordTableSortKey> keys, {
  required int headerRows,
  required String locale,
  required bool caseSensitive,
}) {
  final columns = WordTable.columnCount(table);
  if (headerRows < WordTable.headerRowCount(table) ||
      headerRows >= table.rows.length ||
      keys.isEmpty ||
      keys.length > 3 ||
      keys.any((key) => key.column < 0 || key.column >= columns) ||
      table.rows.skip(headerRows).any((row) => row.repeatHeader) ||
      !WordTable.supportsGridAddressing(table)) {
    return null;
  }
  final groups = <List<WmlTableRow>>[];
  for (final row in table.rows.skip(headerRows)) {
    if (row.cells.any((cell) => cell.vMerge == WmlVMerge.cont)) {
      // The requested header boundary must leave each vertical merge intact.
      if (groups.isEmpty) return null;
      groups.last.add(row);
    } else {
      groups.add([row]);
    }
  }
  if (groups.length < 2) return groups;
  final numeric = keys.any((key) => key.kind == WordTableSortKind.number)
      ? _TableSortNumbers(locale)
      : null;
  final indexed = [
    for (final (index, group) in groups.indexed)
      (
        index: index,
        rows: group,
        values: [
          for (final key in keys)
            _TableSortValue(
              _tableSortText(group.first, key.column),
              key.kind == WordTableSortKind.number ? numeric : null,
              caseSensitive: caseSensitive,
            ),
        ],
      ),
  ];
  indexed.sort((a, b) {
    for (var i = 0; i < keys.length; i++) {
      final order = a.values[i].compareTo(b.values[i], keys[i].descending);
      if (order != 0) return order;
    }
    return a.index.compareTo(b.index);
  });
  return [for (final group in indexed) group.rows];
}

String _tableSortText(WmlTableRow row, int column) {
  final cell = row.cells[WordTable.cellIndexAtGrid(row, column)!];
  return WordTree.paragraphs(cell.blocks).map((p) => p.text).join(' ').trim();
}

class _TableSortValue {
  _TableSortValue(
    String source,
    _TableSortNumbers? numbers, {
    required bool caseSensitive,
  }) : text = source,
       ignoreCase = !caseSensitive,
       number = numbers?.parse(source),
       numeric = numbers != null;

  final String text;
  final bool ignoreCase;
  final _TableSortDecimal? number;
  final bool numeric;

  // Text that cannot be read as a number follows numbers. Blanks are last
  // in either direction, and another key can resolve equivalent values.
  int get _rank => text.isEmpty
      ? 2
      : numeric && number == null
      ? 1
      : 0;

  int compareTo(_TableSortValue other, bool descending) {
    final rank = _rank;
    final category = rank.compareTo(other._rank);
    if (category != 0 || rank != 0) return category;
    final order = numeric
        ? number!.compareTo(other.number!)
        : compareOfficeText(text, other.text, ignoreCase: ignoreCase);
    return descending ? -order : order;
  }
}

class _TableSortNumbers {
  factory _TableSortNumbers(String locale) {
    final verified = Intl.verifiedLocale(
      locale,
      NumberFormat.localeExists,
      onFailure: (_) => 'en',
    );
    final symbols = NumberFormat.decimalPattern(verified).symbols;
    return _TableSortNumbers._(symbols.DECIMAL_SEP, symbols.GROUP_SEP);
  }

  _TableSortNumbers._(this.decimal, this.group)
    : _pattern = RegExp(
        '^([+−-]?)([0-9]+|[0-9]{1,3}(?:${RegExp.escape(group)}[0-9]{3})*)'
        '(?:${RegExp.escape(decimal)}([0-9]*))?\$',
      );

  final String decimal;
  final String group;
  final RegExp _pattern;
  static final _digits = RegExp(r'[٠-٩۰-۹]');
  static final _leadingZeros = RegExp(r'^0+');
  static final _trailingZeros = RegExp(r'0+$');
  static final _directionMarks = RegExp(r'[\u061c\u200e\u200f]');

  _TableSortDecimal? parse(String value) {
    final normalized = value.replaceAll(_directionMarks, '').replaceAllMapped(
      _digits,
      (match) {
        final digit = match[0]!.codeUnitAt(0);
        return '${digit >= 0x6f0 ? digit - 0x6f0 : digit - 0x660}';
      },
    );
    final offset =
        normalized.startsWith('+') ||
            normalized.startsWith('-') ||
            normalized.startsWith('−')
        ? 1
        : 0;
    final matched = _pattern.firstMatch(
      normalized.startsWith(decimal, offset) &&
              normalized.length > offset + decimal.length
          ? normalized.replaceRange(offset, offset, '0')
          : normalized,
    );
    if (matched == null) return null;
    final whole = matched[2]!
        .replaceAll(group, '')
        .replaceFirst(_leadingZeros, '');
    final fraction = (matched[3] ?? '').replaceFirst(_trailingZeros, '');
    final negative =
        (matched[1] == '-' || matched[1] == '−') &&
        (whole.isNotEmpty || fraction.isNotEmpty);
    return _TableSortDecimal(negative, whole, fraction);
  }
}

// Compare decimal strings without rounding long integers and fractions to
// binary floats. Missing fractional digits are trailing zeros.
class _TableSortDecimal {
  const _TableSortDecimal(this.negative, this.whole, this.fraction);

  final bool negative;
  final String whole;
  final String fraction;

  int compareTo(_TableSortDecimal other) {
    if (negative != other.negative) return negative ? -1 : 1;
    var magnitude = whole.length.compareTo(other.whole.length);
    if (magnitude == 0) magnitude = whole.compareTo(other.whole);
    if (magnitude == 0) magnitude = fraction.compareTo(other.fraction);
    return negative ? -magnitude : magnitude;
  }
}
