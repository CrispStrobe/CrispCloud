import '../model/sml_analysis.dart';
import '../model/sml_workbook.dart';
import 'formula_ast.dart';
import 'formula_eval.dart';

/// References to tables in formulas.
abstract final class FormulaTables {
  static final _scopes = RegExp(r'\b(?:LET|LAMBDA)\s*\(', caseSensitive: false);

  /// [formula] with the addresses of the cells in place of its references to
  /// tables, so that all functions can work with them. [origin] is the cell it
  /// is in. References to tables that are not in [book] stay, and so do those
  /// to others if [only] one is given.
  static String expand(
    String formula,
    SmlWorkbook book,
    SmlWorksheet sheet,
    SmlCellRef origin, {
    SmlTable? only,
  }) {
    if (!book.sheets.any((sheet) => sheet.tables.isNotEmpty)) return formula;
    final brackets = formula.contains('[');
    // Names of values in LET may be those of tables.
    if (!brackets && !_namesTable(formula, book)) return formula;
    final plainNames = !_scopes.hasMatch(formula);
    return _replace(formula, (token) {
      if (!token.contains('[') && !plainNames) return null;
      final reference = SmlTableReference.parse(token);
      if (reference == null) return null;
      final (owner, table) = _find(reference, book, sheet, origin);
      if (table == null || only != null && !identical(table, only)) return null;
      final row = identical(owner, sheet) ? origin.row : null;
      final range = reference.rangeIn(table, owner!, row);
      if (range == null) {
        return reference.parts.contains(SmlTablePart.thisRow)
            ? '#VALUE!'
            : '#REF!';
      }
      String absolute(SmlCellRef ref) => ref.a1.replaceFirstMapped(
        RegExp(r'^([A-Z]+)(\d+)$'),
        (match) => '\$${match[1]}\$${match[2]}',
      );
      final name = "'${owner.name.replaceAll("'", "''")}'!";
      return range.isSingleCell
          ? '$name${absolute(range.start)}'
          : '$name${absolute(range.start)}:${absolute(range.end)}';
    });
  }

  /// [formula] as files have it: a reference such as `[@Price]`, which people
  /// type within a table, is `Items[[#This Row],[Price]]` there.
  static String forFile(
    String formula,
    SmlWorkbook book,
    SmlWorksheet sheet,
    SmlCellRef origin,
  ) {
    if (!formula.contains('[') || sheet.tables.isEmpty) return formula;
    return _replace(formula, (token) {
      final short = token.startsWith('[');
      if (!short && !token.contains('[@')) return null;
      final reference = SmlTableReference.parse(token);
      if (reference == null) return null;
      final (_, table) = _find(reference, book, sheet, origin);
      if (table == null) return null;
      if (!reference.parts.contains(SmlTablePart.thisRow)) {
        return '${table.name}$token';
      }
      final from = reference.from;
      final to = reference.to;
      if (from == null) return '${table.name}[#This Row]';
      final first = SmlTableReference.escape(from);
      final last = SmlTableReference.escape(to!);
      return '${table.name}[[#This Row],[$first]${from == to ? '' : ':[$last]'}]';
    });
  }

  /// [formula] with other names for columns of tables: [names] has the new ones
  /// by the names of the tables and the old ones of the columns in lower case.
  static String renameColumns(
    String formula,
    Map<String, Map<String, String>> names,
  ) {
    if (!formula.contains('[')) return formula;
    return _replace(formula, (token) {
      final bracket = token.indexOf('[');
      if (bracket < 0) return null;
      final columns = names[token.substring(0, bracket).trim().toLowerCase()];
      if (columns == null) return null;
      return token.substring(0, bracket) +
          token.substring(bracket).replaceAllMapped(
            RegExp(r"(\[@?)((?:[^\[\]']|'.)+)(?=\])"),
            (match) {
              final next =
                  columns[SmlTableReference.plain(
                    match[2]!,
                  ).trim().toLowerCase()];
              return next == null
                  ? match[0]!
                  : '${match[1]}${SmlTableReference.escape(next)}';
            },
          );
    });
  }

  /// [formula] with other [names] for tables, by the old ones in lower case.
  static String rename(String formula, Map<String, String> names) {
    final text = formula.toLowerCase();
    if (!names.keys.any(text.contains)) return formula;
    return _replace(formula, (token) {
      final bracket = token.indexOf('[');
      final name = bracket < 0 ? token : token.substring(0, bracket);
      final next = names[name.trim().toLowerCase()];
      return next == null ? null : next + token.substring(name.length);
    });
  }

  /// Names such as `Table1`, which look like cells but are to the right of all.
  static final _beyondCells = RegExp(
    r'^(?:[A-Z]{4,}|X(?:F[E-Z]|[G-Z][A-Z])|[YZ][A-Z]{2})\d+$',
    caseSensitive: false,
  );

  static bool _namesTable(String formula, SmlWorkbook book) {
    final text = formula.toLowerCase();
    return book.sheets.any(
      (sheet) =>
          sheet.tables.any((table) => text.contains(table.name.toLowerCase())),
    );
  }

  static (SmlWorksheet?, SmlTable?) _find(
    SmlTableReference reference,
    SmlWorkbook book,
    SmlWorksheet sheet,
    SmlCellRef origin,
  ) {
    if (reference.table.isEmpty) {
      return (
        sheet,
        sheet.tables
            .where((table) => table.range.containsRef(origin))
            .firstOrNull,
      );
    }
    final name = reference.table.toLowerCase();
    for (final owner in [sheet, ...book.sheets]) {
      for (final table in owner.tables) {
        if (table.name.toLowerCase() == name) return (owner, table);
      }
    }
    return (null, null);
  }

  static String _replace(String formula, String? Function(String token) next) {
    final List<FormulaToken> tokens;
    try {
      tokens = FormulaLexer(formula, strict: true).tokenize();
    } on Object {
      return formula;
    }
    final out = StringBuffer();
    var last = 0;
    for (final (index, token) in tokens.indexed) {
      if (token.start < last ||
          token.kind != FormulaTokenKind.name &&
              !(token.kind == FormulaTokenKind.cell &&
                  _beyondCells.hasMatch(token.lexeme))) {
        continue;
      }
      if (index + 1 < tokens.length &&
          tokens[index + 1].kind == FormulaTokenKind.lparen) {
        continue;
      }
      final replacement = next(formula.substring(token.start, token.end));
      if (replacement == null) continue;
      out
        ..write(formula.substring(last, token.start))
        ..write(replacement);
      last = token.end;
    }
    return last == 0
        ? formula
        : (out..write(formula.substring(last))).toString();
  }
}
