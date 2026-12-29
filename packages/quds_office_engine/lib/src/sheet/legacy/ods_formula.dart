import '../formula/formula_functions.dart';
import '../model/sml_external_book.dart';

/// Formulas of ODS files (OpenFormula). References stand in brackets, arguments
/// are separated with semicolons, and some functions have other names.
abstract final class OdsFormula {
  /// Functions that LibreOffice writes with the prefix `COM.MICROSOFT.`.
  static const _microsoft = {
    'AGGREGATE', 'BETA.DIST', 'BETA.INV', 'BINOM.DIST', 'BINOM.INV', //
    'CEILING', 'CEILING.MATH', 'CEILING.PRECISE', 'CHISQ.DIST',
    'CHISQ.DIST.RT', 'CHISQ.INV', 'CHISQ.INV.RT', 'CHISQ.TEST', 'CONCAT',
    'CONFIDENCE.NORM', 'CONFIDENCE.T', 'COVARIANCE.P', 'COVARIANCE.S',
    'ENCODEURL', 'ERF.PRECISE', 'ERFC.PRECISE', 'EXPON.DIST', 'F.DIST.RT',
    'F.INV.RT', 'F.TEST', 'FILTERXML', 'FLOOR', 'FLOOR.MATH', 'FLOOR.PRECISE',
    'FORECAST.ETS', 'FORECAST.ETS.CONFINT', 'FORECAST.ETS.SEASONALITY',
    'FORECAST.ETS.STAT', 'FORECAST.LINEAR', 'GAMMA.DIST', 'GAMMA.INV',
    'GAMMALN.PRECISE', 'HYPGEOM.DIST', 'IFS', 'LOGNORM.DIST', 'LOGNORM.INV',
    'MAXIFS', 'MINIFS', 'MODE.SNGL', 'MODE.MULT', 'NEGBINOM.DIST',
    'NETWORKDAYS.INTL', 'NORM.DIST', 'NORM.INV', 'NORM.S.DIST', 'NORM.S.INV',
    'PERCENTILE.EXC', 'PERCENTILE.INC', 'PERCENTRANK.EXC', 'PERCENTRANK.INC',
    'POISSON.DIST', 'QUARTILE.EXC', 'QUARTILE.INC', 'RANK.AVG', 'RANK.EQ',
    'STDEV.P', 'STDEV.S', 'SWITCH', 'T.DIST', 'T.DIST.2T', 'T.DIST.RT',
    'T.INV', 'T.INV.2T', 'T.TEST', 'TEXTJOIN', 'VAR.P', 'VAR.S', 'WEBSERVICE',
    'WEIBULL.DIST', 'WORKDAY.INTL', 'Z.TEST',
    // Newer than the standard and its Microsoft names in it.
    'CHOOSECOLS', 'CHOOSEROWS', 'DROP', 'EXPAND', 'FILTER', 'HSTACK', 'LET',
    'RANDARRAY', 'SEQUENCE', 'SORT', 'SORTBY', 'TAKE', 'TEXTAFTER',
    'TEXTBEFORE', 'TEXTSPLIT', 'TOCOL', 'TOROW', 'UNIQUE', 'VSTACK',
    'WRAPCOLS', 'WRAPROWS', 'XLOOKUP', 'XMATCH',
  };

  static const _renamed = {
    'CHIDIST': 'LEGACY.CHIDIST',
    'CHIINV': 'LEGACY.CHIINV',
    'CHITEST': 'LEGACY.CHITEST',
    'FDIST': 'LEGACY.FDIST',
    'FINV': 'LEGACY.FINV',
    'NORMSDIST': 'LEGACY.NORMSDIST',
    'NORMSINV': 'LEGACY.NORMSINV',
    'TDIST': 'LEGACY.TDIST',
    'F.DIST': 'FDIST',
    'F.INV': 'FINV',
    'SKEW.P': 'SKEWP',
    'FORMULATEXT': 'FORMULA',
  };

  static final _original = {
    for (final MapEntry(:key, :value) in _renamed.entries) value: key,
  };

  static const _sheet =
      r"(?:('(?:[^']|'')+'|(?:\[[0-9]+\])?[\p{L}_][\p{L}\p{N}_.]*)!)?";
  static final _cells = RegExp(
    '$_sheet'
    r'(\$?[A-Za-z]{1,3}\$?[1-9][0-9]*)'
    r"(?::(?:(?:'(?:[^']|'')+'|[\p{L}_][\p{L}\p{N}_.]*)!)?"
    r'(\$?[A-Za-z]{1,3}\$?[1-9][0-9]*))?(?![\p{L}\p{N}_.(!\[])',
    unicode: true,
  );
  static final _lines = RegExp(
    '$_sheet'
    r'(\$?[A-Za-z]{1,3}|\$?[1-9][0-9]*):(\$?[A-Za-z]{1,3}|\$?[1-9][0-9]*)'
    r'(?![\p{L}\p{N}_.(!\[])',
    unicode: true,
  );
  static final _name = RegExp(r'[\p{L}_\\][\p{L}\p{N}_.\\?]*', unicode: true);
  static final _numberText = RegExp(r'\d+(?:\.\d*)?(?:[eE][+-]?\d+)?|\.\d+');
  static final _error = RegExp('#(?:N/A|DIV/0!|NAME\\?|[A-Z_]+[!?]?)');

  /// [formula], as in Excel, in the way of ODS files. The files with a number
  /// in it are [externals].
  static String write(
    String formula, [
    List<SmlExternalBook> externals = const [],
  ]) {
    var input = formula.trim();
    if (input.startsWith('of:')) return input;
    if (input.startsWith('=')) input = input.substring(1);
    final out = StringBuffer('of:=');
    var array = false;
    var i = 0;
    while (i < input.length) {
      final char = input[i];
      if (char == '"') {
        final end = _stringEnd(input, i);
        out.write(input.substring(i, end));
        i = end;
        continue;
      }
      if (_cells.matchAsPrefix(input, i) case final match?) {
        out.write(_reference(match[1], match[2]!, match[3], externals));
        i = match.end;
        continue;
      }
      if (_lines.matchAsPrefix(input, i) case final match?
          when _isColumn(match[2]!) == _isColumn(match[3]!)) {
        out.write(_reference(match[1], match[2]!, match[3], externals));
        i = match.end;
        continue;
      }
      if (_numberText.matchAsPrefix(input, i) case final match?) {
        out.write(match[0]);
        i = match.end;
        continue;
      }
      if (_error.matchAsPrefix(input, i) case final match?) {
        out.write(match[0]);
        i = match.end;
        continue;
      }
      if (_name.matchAsPrefix(input, i) case final match?) {
        i = match.end;
        var name = match[0]!;
        final function = i < input.length && input[i] == '(';
        final upper = name.toUpperCase();
        if (function) {
          final plain = FormulaFunctions.stripFutureFunctionPrefix(upper);
          name =
              _renamed[plain] ??
              (_microsoft.contains(plain) ? 'COM.MICROSOFT.$plain' : plain);
        } else if (upper == 'TRUE' || upper == 'FALSE') {
          name = '$upper()';
        } else if (upper.startsWith('_XLPM.')) {
          name = name.substring(6);
        }
        out.write(name);
        continue;
      }
      if (char == '{' || char == '}') array = char == '{';
      out.write(switch (char) {
        ',' => ';',
        ';' when array => '|',
        _ => char,
      });
      i++;
    }
    return out.toString();
  }

  static bool _isColumn(String line) => !RegExp('[0-9]').hasMatch(line);

  static final _external = RegExp(r"^'?\[([0-9]+)\](.+?)'?$");

  static String _reference(
    String? sheet,
    String from,
    String? to,
    List<SmlExternalBook> externals,
  ) {
    var prefix = '';
    if (_external.firstMatch(sheet ?? '') case final match?) {
      final file = externals.elementAtOrNull(int.parse(match[1]!) - 1);
      if (file != null && file.target.isNotEmpty) {
        final name = match[2]!;
        final tab = sheet!.startsWith("'") ? "'$name'" : name;
        return "['${file.address.replaceAll("'", "''")}'#\$$tab.$from"
            "${to == null ? '' : ':.$to'}]";
      }
    }
    if (sheet != null) {
      final name = sheet.startsWith("'")
          ? sheet
          : "'${sheet.replaceAll("'", "''")}'";
      prefix = '\$$name';
    }
    return '[$prefix.$from${to == null ? '' : ':.$to'}]';
  }

  static int _stringEnd(String text, int start) {
    var i = start + 1;
    while (i < text.length) {
      if (text[i] == '"') {
        if (i + 1 >= text.length || text[i + 1] != '"') return i + 1;
        i++;
      }
      i++;
    }
    return text.length;
  }

  /// The formula [raw] of an ODS file as Excel writes it, or null if it is
  /// empty. [external] tells the number of another file at a URL.
  static String? read(String raw, {int Function(String url)? external}) {
    final equals = raw.indexOf('=');
    if (equals < 0) throw const FormatException('Invalid ODS formula');
    final formula = raw.substring(equals + 1);
    // LibreOffice can keep formulas in the way of Excel.
    if (raw.startsWith('msoxl:')) {
      return formula.trim().isEmpty ? null : formula;
    }
    final out = StringBuffer();
    var array = false;
    var i = 0;
    while (i < formula.length) {
      final char = formula[i];
      if (char == '"') {
        final end = _stringEnd(formula, i);
        if (end == i + 1 || formula[end - 1] != '"') {
          throw const FormatException('Unterminated formula string');
        }
        out.write(formula.substring(i, end));
        i = end;
        continue;
      }
      if (char == '[') {
        final end = _referenceEnd(formula, i);
        if (end < 0) throw const FormatException('Invalid ODS reference');
        final parts = _referenceParts(formula.substring(i + 1, end));
        final first = _readReference(parts.first, external);
        out.write(first);
        for (final part in parts.skip(1)) {
          final next = _readReference(part, external);
          final sheet = next.lastIndexOf('!');
          final same =
              sheet >= 0 && first.startsWith(next.substring(0, sheet + 1));
          out
            ..write(':')
            ..write(same ? next.substring(sheet + 1) : next);
        }
        i = end + 1;
        continue;
      }
      if (_name.matchAsPrefix(formula, i) case final match?) {
        var name = match[0]!;
        i = match.end;
        if (i < formula.length && formula[i] == '(') {
          final upper = name.toUpperCase();
          for (final prefix in const [
            'COM.MICROSOFT.',
            'ORG.OPENOFFICE.',
            'ORG.LIBREOFFICE.',
            '_XLFN._XLWS.',
            '_XLFN.',
          ]) {
            if (upper.startsWith(prefix)) {
              name = name.substring(prefix.length);
              break;
            }
          }
          name = name.toUpperCase();
          name = _original[name] ?? name;
          if ((upper == 'TRUE' || upper == 'FALSE') &&
              formula.startsWith('()', i)) {
            i += 2;
          }
        } else if (name.toLowerCase().startsWith('_xlpm.')) {
          name = name.substring(6);
        }
        out.write(name);
        continue;
      }
      if (_numberText.matchAsPrefix(formula, i) case final match?) {
        out.write(match[0]);
        i = match.end;
        continue;
      }
      if (_error.matchAsPrefix(formula, i) case final match?) {
        out.write(match[0]);
        i = match.end;
        continue;
      }
      if (char == '{' || char == '}') array = char == '{';
      out.write(switch (char) {
        ';' => ',',
        '|' when array => ';',
        '~' => ',',
        '!' => ' ',
        _ => char,
      });
      i++;
    }
    final result = out.toString();
    return result.trim().isEmpty ? null : result;
  }

  /// The end of the reference at [start]. A bracket can be part of a sheet name.
  static int _referenceEnd(String text, int start) {
    var quoted = false;
    for (var i = start + 1; i < text.length; i++) {
      if (text[i] == "'") quoted = !quoted;
      if (text[i] == ']' && !quoted) return i;
    }
    return text.indexOf(']', start + 1);
  }

  static List<String> _referenceParts(String text) {
    var quoted = false;
    for (var i = 0; i < text.length; i++) {
      if (text[i] == "'") quoted = !quoted;
      if (text[i] == ':' && !quoted) {
        return [text.substring(0, i), text.substring(i + 1)];
      }
    }
    return [text];
  }

  /// The sheet of another file, and a cell on it: `'file:///a.ods'#$Data.A1`.
  static final _otherFile = RegExp(
    r"^\$?'((?:[^']|'')+)'#\$?(?:'((?:[^']|'')+)'|([^.']+))\.(.+)$",
  );

  static String _readReference(
    String raw, [
    int Function(String url)? external,
  ]) {
    var reference = raw.trim();
    if (external != null) {
      if (_otherFile.firstMatch(reference) case final match?) {
        final number = external(match[1]!.replaceAll("''", "'"));
        final name = match[2]?.replaceAll("''", "'") ?? match[3]!;
        return '${SmlExternalBook.reference(number, name)}!${match[4]}';
      }
    }
    if (reference.startsWith('.')) reference = reference.substring(1);
    final dot = reference.lastIndexOf('.');
    if (dot <= 0) return reference;
    var sheet = reference.substring(0, dot).trim();
    // ODF's absolute sheet marker is separate from the cell's absolute row
    // and column markers, which remain unchanged.
    if (sheet.startsWith(r'$')) sheet = sheet.substring(1);
    final cell = reference.substring(dot + 1);
    final quoted = sheet.startsWith("'") && sheet.endsWith("'");
    if (quoted) sheet = sheet.substring(1, sheet.length - 1);
    if (sheet.isEmpty) return cell;
    final plain = RegExp(r'^[\p{L}_][\p{L}\p{N}_]*$', unicode: true);
    return quoted || !plain.hasMatch(sheet) ? "'$sheet'!$cell" : '$sheet!$cell';
  }
}
