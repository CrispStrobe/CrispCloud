import '../model/sml_workbook.dart';
import '../styles/sml_styles.dart';
import 'dep_graph.dart';
import 'formula_ast.dart';
import 'formula_functions.dart';
import 'formula_spill_placement.dart';
import 'formula_tables.dart';
import 'typed_cell_input.dart';

/// Tokenizes an Excel formula (leading `=` optional).
class FormulaLexer {
  /// FormulaLexer API.
  FormulaLexer(String source, {this.strict = false})
    : _src = source.startsWith('=') ? source.substring(1) : source,
      _base = source.startsWith('=') ? 1 : 0;

  /// Formula editing may contain an unfinished string. Evaluation uses strict
  /// mode so partial input cannot replace an imported cached value.
  final bool strict;

  final String _src;
  final int _base;
  int _i = 0;

  int get _raw => _base + _i;

  /// tokenize API.
  List<FormulaToken> tokenize() {
    final List<FormulaToken> tokens = <FormulaToken>[];
    while (!_done) {
      _skipWs();
      if (_done) {
        break;
      }
      final int ch = _src.codeUnitAt(_i);
      if (ch == 0x22) {
        tokens.add(_string());
      } else if (ch == 0x23) {
        tokens.add(_errorOrOperator());
      } else if (ch == 0x27) {
        tokens.add(_quotedSheetRef());
      } else if (ch == 0x5B &&
          _externalPrefix.matchAsPrefix(_src, _i) != null) {
        tokens.add(_externalRef());
      } else if (ch == 0x5B && _tableColumnEnd() != null) {
        final start = _raw;
        final from = _i;
        _i = _tableColumnEnd()!;
        tokens.add(
          FormulaToken(
            FormulaTokenKind.name,
            _src.substring(from, _i),
            start: start,
            end: _raw,
          ),
        );
      } else if (_isDigit(ch) || (ch == 0x2E && _peekIsDigit())) {
        tokens.add(_unqualifiedRowRange() ?? _number());
      } else if (_isIdentStart(ch)) {
        tokens.add(_nameOrRef());
      } else if (ch == 0x28) {
        final int start = _raw;
        _i++;
        tokens.add(
          FormulaToken(FormulaTokenKind.lparen, '(', start: start, end: _raw),
        );
      } else if (ch == 0x29) {
        final int start = _raw;
        _i++;
        tokens.add(
          FormulaToken(FormulaTokenKind.rparen, ')', start: start, end: _raw),
        );
      } else if (ch == 0x2C || ch == 0x3B) {
        final int start = _raw;
        _i++;
        tokens.add(
          FormulaToken(
            FormulaTokenKind.comma,
            String.fromCharCode(ch),
            start: start,
            end: _raw,
          ),
        );
      } else {
        tokens.add(_operator());
      }
    }
    tokens.add(FormulaToken(FormulaTokenKind.eof, '', start: _raw, end: _raw));
    return tokens;
  }

  static final _errorToken = RegExp(
    r'#(?:NULL!|DIV/0!|VALUE!|REF!|NAME\?|NUM!|N/A|SPILL!|CALC!|GETTING_DATA)',
    caseSensitive: false,
  );

  FormulaToken _errorOrOperator() {
    final match = _errorToken.matchAsPrefix(_src, _i);
    if (match == null) return _operator();
    final start = _raw;
    _i = match.end;
    return FormulaToken(
      FormulaTokenKind.error,
      match.group(0)!.toUpperCase(),
      start: start,
      end: _raw,
    );
  }

  /// length API.
  bool get _done => _i >= _src.length;

  void _skipWs() {
    while (!_done && _src.codeUnitAt(_i) == 0x20) {
      _i++;
    }
  }

  bool _peekIsDigit() =>
      _i + 1 < _src.length && _isDigit(_src.codeUnitAt(_i + 1));

  FormulaToken _string() {
    final int rawStart = _raw;
    _i++;
    final value = StringBuffer();
    while (!_done) {
      final char = _src[_i++];
      if (char != '"') {
        value.write(char);
        continue;
      }
      if (!_done && _src[_i] == '"') {
        value.write('"');
        _i++;
        continue;
      }
      return FormulaToken(
        FormulaTokenKind.string,
        value.toString(),
        start: rawStart,
        end: _raw,
      );
    }
    if (strict) throw const FormatException('Unterminated formula string');
    return FormulaToken(
      FormulaTokenKind.string,
      value.toString(),
      start: rawStart,
      end: _raw,
    );
  }

  FormulaToken _number() {
    final int start = _i;
    final int rawStart = _raw;
    while (!_done &&
        (_isDigit(_src.codeUnitAt(_i)) || _src.codeUnitAt(_i) == 0x2E)) {
      _i++;
    }
    if (!_done &&
        (_src.codeUnitAt(_i) == 0x65 || _src.codeUnitAt(_i) == 0x45)) {
      _i++;
      if (!_done &&
          (_src.codeUnitAt(_i) == 0x2B || _src.codeUnitAt(_i) == 0x2D)) {
        _i++;
      }
      while (!_done && _isDigit(_src.codeUnitAt(_i))) {
        _i++;
      }
    }
    final String lex = _src.substring(start, _i);
    return FormulaToken(
      FormulaTokenKind.number,
      lex,
      number: double.parse(lex),
      start: rawStart,
      end: _raw,
    );
  }

  FormulaToken? _unqualifiedRowRange() {
    final match = _rowRangePrefix.matchAsPrefix(_src, _i);
    if (match == null ||
        (match.end < _src.length && _isIdentPart(_src.codeUnitAt(match.end)))) {
      return null;
    }
    final start = _raw;
    _i = match.end;
    return FormulaToken(
      FormulaTokenKind.wholeAxisRange,
      match.group(0)!,
      start: start,
      end: _raw,
    );
  }

  FormulaToken _quotedSheetRef() {
    final int start = _i;
    final int rawStart = _raw;
    _i++;
    final StringBuffer name = StringBuffer();
    while (!_done) {
      final int ch = _src.codeUnitAt(_i);
      if (ch == 0x27) {
        _i++;
        if (!_done && _src.codeUnitAt(_i) == 0x27) {
          name.write("'");
          _i++;
          continue;
        }
        break;
      }
      name.writeCharCode(ch);
      _i++;
    }
    if (_done || _src.codeUnitAt(_i) != 0x21) {
      return FormulaToken(
        FormulaTokenKind.name,
        name.toString(),
        start: rawStart,
        end: _raw,
      );
    }
    _i++;
    while (!_done && _isIdentPart(_src.codeUnitAt(_i))) {
      _i++;
    }
    return _classifyRef(_src.substring(start, _i), start: rawStart, end: _raw);
  }

  /// The place after the brackets at the current one. References to tables have
  /// brackets within brackets, and an apostrophe before those of a name.
  int _bracketsEnd() {
    var depth = 0;
    var end = _i;
    while (end < _src.length) {
      final char = _src[end++];
      if (char == "'" && end < _src.length) {
        end++;
      } else if (char == '[') {
        depth++;
      } else if (char == ']' && --depth == 0) {
        return end;
      }
    }
    return _src.length;
  }

  /// The end of `[@Price]`, which people type within a table. What a name goes
  /// on after is a file, as in `[Book.xlsx]Sheet1!A1`.
  int? _tableColumnEnd() {
    final end = _bracketsEnd();
    return _src[end - 1] != ']' ||
            end < _src.length && _isIdentPart(_src.codeUnitAt(end))
        ? null
        : end;
  }

  FormulaToken _nameOrRef() {
    final int start = _i;
    final int rawStart = _raw;
    while (!_done && _isIdentPart(_src.codeUnitAt(_i))) {
      _i++;
    }
    if (!_done && _src[_i] == '[') _i = _bracketsEnd();
    final lexeme = _src.substring(start, _i);
    final token = _classifyRef(lexeme, start: rawStart, end: _raw);
    if (token.kind != FormulaTokenKind.cell ||
        lexeme.contains('!') ||
        lexeme.contains(r'$')) {
      return token;
    }
    // A name such as LOG10 or DAYS360 is only a cell address when it is
    // followed by a reference/operator rather than a function call.
    var next = _i;
    while (next < _src.length && _src.codeUnitAt(next) == 0x20) {
      next++;
    }
    return next < _src.length && _src[next] == '('
        ? FormulaToken(
            FormulaTokenKind.name,
            lexeme,
            start: rawStart,
            end: _raw,
          )
        : token;
  }

  static final _externalPrefix = RegExp(r'\[[1-9][0-9]*\]');

  FormulaToken _externalRef() {
    final start = _i;
    final rawStart = _raw;
    _i = _externalPrefix.matchAsPrefix(_src, _i)!.end;
    while (!_done && _isIdentPart(_src.codeUnitAt(_i))) {
      _i++;
    }
    return _classifyRef(_src.substring(start, _i), start: rawStart, end: _raw);
  }

  /// start API.
  FormulaToken _classifyRef(String lex, {int start = 0, int end = 0}) {
    final String upper = lex.toUpperCase();
    if (upper == 'TRUE') {
      return FormulaToken(
        FormulaTokenKind.boolTrue,
        'TRUE',
        start: start,
        end: end,
      );
    }
    if (upper == 'FALSE') {
      return FormulaToken(
        FormulaTokenKind.boolFalse,
        'FALSE',
        start: start,
        end: end,
      );
    }
    if (_rangePattern.hasMatch(lex)) {
      return FormulaToken(FormulaTokenKind.range, lex, start: start, end: end);
    }
    final address = lex.substring(lex.lastIndexOf('!') + 1);
    if (wholeColumnPattern.hasMatch(address) ||
        wholeRowPattern.hasMatch(address)) {
      return FormulaToken(
        FormulaTokenKind.wholeAxisRange,
        lex,
        start: start,
        end: end,
      );
    }
    if (_cellPattern.hasMatch(lex)) {
      return FormulaToken(FormulaTokenKind.cell, lex, start: start, end: end);
    }
    return FormulaToken(FormulaTokenKind.name, lex, start: start, end: end);
  }

  FormulaToken _operator() {
    final int rawStart = _raw;
    if (_i + 1 < _src.length) {
      final String two = _src.substring(_i, _i + 2);
      if (two == '<=' || two == '>=' || two == '<>') {
        _i += 2;
        return FormulaToken(
          FormulaTokenKind.op,
          two,
          start: rawStart,
          end: _raw,
        );
      }
    }
    final String one = _src[_i];
    _i++;
    return FormulaToken(FormulaTokenKind.op, one, start: rawStart, end: _raw);
  }

  /// RegExp API.
  static final RegExp _cellPattern = RegExp(
    r"^((?:'[^']+'|[^!]+)!)?\$?[A-Za-z]+\$?\d+$",
  );

  /// RegExp API.
  static final RegExp _rangePattern = RegExp(
    r"^((?:'[^']+'|[^!]+)!)?\$?[A-Za-z]+\$?\d+:\$?[A-Za-z]+\$?\d+$",
  );

  static final _rowRangePrefix = RegExp(r'\d{1,7}:\$?\d{1,7}');
  static final wholeRowPattern = RegExp(r'^\$?\d{1,7}:\$?\d{1,7}$');
  static final wholeColumnPattern = RegExp(
    r'^\$?[A-Za-z]{1,3}:\$?[A-Za-z]{1,3}$',
  );

  /// RegExp API.
  static final RegExp _unicodeLetter = RegExp(r'\p{L}', unicode: true);

  static bool _isDigit(int ch) => ch >= 0x30 && ch <= 0x39;
  static bool _isAlpha(int ch) =>
      (ch >= 65 && ch <= 90) || (ch >= 97 && ch <= 122);
  static bool _isIdentStart(int ch) =>
      _isAlpha(ch) || ch == 0x24 || ch == 0x5F || ch == 0x5C || _isLetter(ch);
  static bool _isIdentPart(int ch) =>
      _isIdentStart(ch) ||
      _isDigit(ch) ||
      ch == 0x21 ||
      ch == 0x3A ||
      ch == 0x2E ||
      ch == 0x3F;
  static bool _isLetter(int ch) =>
      ch > 127 && _unicodeLetter.hasMatch(String.fromCharCode(ch));
}

/// Pratt / recursive-descent parser.
class FormulaParser {
  /// FormulaParser API.
  FormulaParser(this._tokens);

  final List<FormulaToken> _tokens;
  int _i = 0;
  FormulaNode? _terminalGroup;

  /// parse API.
  FormulaNode parse({bool cellResult = false}) {
    final node = _expr(0);
    if (_cur.kind != FormulaTokenKind.eof) {
      throw FormatException('Unparsed formula token ${_cur.lexeme}');
    }
    if (cellResult &&
        node is BinaryNode &&
        (node.op == '+' || node.op == '-') &&
        !identical(node, _terminalGroup)) {
      return BinaryNode(
        node.op,
        node.left,
        node.right,
        correctCancellation: true,
      );
    }
    return node;
  }

  FormulaToken get _cur => _tokens[_i];

  FormulaToken _eat() => _tokens[_i++];

  FormulaNode _expr(int minBp) {
    FormulaNode left = _prefix();
    while (true) {
      final FormulaToken tok = _cur;
      if (tok.kind == FormulaTokenKind.lparen &&
          (left is CallNode ||
              left is LambdaInvocationNode ||
              left is NamedRangeNode)) {
        left = LambdaInvocationNode(left, _arguments());
        continue;
      }
      if (tok.kind != FormulaTokenKind.op) {
        break;
      }
      if (tok.lexeme == '#' && left is CellNode) {
        _eat();
        left = CallNode('_XLFN.ANCHORARRAY', [left]);
        continue;
      }
      if (tok.lexeme == '%') {
        if (60 < minBp) {
          break;
        }
        _eat();
        left = BinaryNode('/', left, LiteralNode(100));
        continue;
      }
      final int? lbp = _lbp(tok.lexeme);
      if (lbp == null || lbp < minBp) {
        break;
      }
      _eat();
      final FormulaNode right = _expr(lbp + 1);
      if (tok.lexeme == ':') {
        left = _rangeJoin(left, right);
      } else {
        left = BinaryNode(tok.lexeme, left, right);
      }
    }
    return left;
  }

  List<FormulaNode> _arguments({String? function}) {
    _eat(); // (
    final args = <FormulaNode>[];
    final allowOmitted =
        function == null ||
        const {
          'ACCRINTM',
          'AGGREGATE',
          'AMORLINC',
          'ARRAYTOTEXT',
          'BASE',
          'BETA.DIST',
          'BETA.INV',
          'BIN2HEX',
          'BIN2OCT',
          'BINOM.DIST.RANGE',
          'CEILING.MATH',
          'CEILING.PRECISE',
          'COMPLEX',
          'COUPDAYBS',
          'COUPDAYS',
          'COUPDAYSNC',
          'COUPNCD',
          'COUPNUM',
          'COUPPCD',
          'DAYS360',
          'DB',
          'DCOUNT',
          'DCOUNTA',
          'DDB',
          'DEC2BIN',
          'DEC2HEX',
          'DEC2OCT',
          'DELTA',
          'DISC',
          'DROP',
          'DURATION',
          'ERF',
          'EXPAND',
          'FILTER',
          'FLOOR.MATH',
          'FLOOR.PRECISE',
          'GESTEP',
          'GROWTH',
          'HEX2BIN',
          'HEX2OCT',
          'HLOOKUP',
          'INDEX',
          'INTRATE',
          'IPMT',
          'LINEST',
          'LOGEST',
          'LOOKUP',
          'MATCH',
          'MDURATION',
          'NETWORKDAYS.INTL',
          'NPER',
          'NUMBERVALUE',
          'OCT2BIN',
          'OCT2HEX',
          'PERCENTRANK',
          'PERCENTRANK.EXC',
          'PERCENTRANK.INC',
          'PPMT',
          'PRICE',
          'PRICEDISC',
          'PRICEMAT',
          'RANK',
          'RANK.AVG',
          'RANK.EQ',
          'RANDARRAY',
          'RATE',
          'RECEIVED',
          'REDUCE',
          'ROMAN',
          'SCAN',
          'SORT',
          'SORTBY',
          'TAKE',
          'TEXTAFTER',
          'TEXTBEFORE',
          'TEXTSPLIT',
          'TOCOL',
          'TOROW',
          'TREND',
          'TRIMRANGE',
          'UNIQUE',
          'VALUETOTEXT',
          'VDB',
          'VLOOKUP',
          'WEEKNUM',
          'WORKDAY',
          'WORKDAY.INTL',
          'XIRR',
          'WRAPCOLS',
          'WRAPROWS',
          'XLOOKUP',
          'XMATCH',
          'YEARFRAC',
          'YIELD',
          'YIELDDISC',
          'ZTEST',
          'Z.TEST',
        }.contains(function);
    if (_cur.kind != FormulaTokenKind.rparen) {
      while (true) {
        if (function == 'SUBTOTAL' &&
            args.isNotEmpty &&
            _isThreeDimensionalRef(_cur)) {
          _eat();
          args.add(LiteralNode(const FormulaErrorValue('#VALUE!')));
        } else {
          args.add(
            allowOmitted &&
                    (_cur.kind == FormulaTokenKind.comma ||
                        _cur.kind == FormulaTokenKind.rparen)
                ? LiteralNode(null)
                : _expr(0),
          );
        }
        if (_cur.kind != FormulaTokenKind.comma) break;
        _eat();
      }
    }
    if (_cur.kind != FormulaTokenKind.rparen) {
      throw const FormatException('Missing closing function parenthesis');
    }
    _eat();
    return args;
  }

  FormulaNode _prefix() {
    final FormulaToken tok = _eat();
    switch (tok.kind) {
      case FormulaTokenKind.number:
        return LiteralNode(tok.number);
      case FormulaTokenKind.string:
        return LiteralNode(tok.lexeme);
      case FormulaTokenKind.error:
        return LiteralNode(FormulaErrorValue(tok.lexeme));
      case FormulaTokenKind.boolTrue:
      case FormulaTokenKind.boolFalse:
        // Boolean constants also have zero-argument function spellings.
        if (_cur.kind == FormulaTokenKind.lparen) {
          _eat();
          if (_cur.kind != FormulaTokenKind.rparen) {
            throw const FormatException('Boolean constants take no arguments');
          }
          _eat();
        }
        return LiteralNode(tok.kind == FormulaTokenKind.boolTrue);
      case FormulaTokenKind.cell:
        return _cell(tok.lexeme);
      case FormulaTokenKind.range:
        return _range(tok.lexeme);
      case FormulaTokenKind.wholeAxisRange:
        final bang = tok.lexeme.lastIndexOf('!');
        return WholeAxisRangeNode(
          wholeAxisRange(tok.lexeme.substring(bang + 1)),
          sheetName: bang < 0
              ? null
              : _sheetName(tok.lexeme.substring(0, bang)),
        );
      case FormulaTokenKind.name:
        if (tok.lexeme.endsWith('!') &&
            _cur.kind == FormulaTokenKind.error &&
            _cur.lexeme == '#REF!') {
          _eat();
          return LiteralNode(const FormulaErrorValue('#REF!'));
        }
        if (_cur.kind == FormulaTokenKind.lparen) {
          final name = tok.lexeme.toUpperCase();
          final function = FormulaFunctions.stripFutureFunctionPrefix(name);
          return CallNode(name, _arguments(function: function));
        }
        // Worksheet-local names have a scope owner independently of their
        // referenced sheet. Unmodeled external and 3-D references cannot
        // be mistaken for ordinary names.
        final prefix = tok.lexeme.split('[').first;
        if (prefix.contains('!')) {
          final bang = tok.lexeme.lastIndexOf('!');
          final owner = _sheetName(tok.lexeme.substring(0, bang));
          final name = tok.lexeme.substring(bang + 1);
          if (!_definedNamePattern.hasMatch(name)) {
            throw UnsupportedError('Unmodeled formula reference ${tok.lexeme}');
          }
          return NamedRangeNode(name, sheetName: owner);
        }
        if (prefix.contains(':')) {
          throw UnsupportedError('Unmodeled formula reference ${tok.lexeme}');
        }
        return NamedRangeNode(tok.lexeme);
      case FormulaTokenKind.lparen:
        final members = <FormulaNode>[_expr(0)];
        while (_cur.kind == FormulaTokenKind.comma) {
          _eat();
          members.add(_expr(0));
        }
        if (_cur.kind != FormulaTokenKind.rparen) {
          throw const FormatException('Missing closing formula parenthesis');
        }
        _eat();
        if (members.length == 1) {
          final grouped = members.single;
          if (_cur.kind == FormulaTokenKind.eof) _terminalGroup = grouped;
          return grouped;
        }
        return CallNode('AREAS.REFERENCE.UNION', members);
      case FormulaTokenKind.op:
        if (tok.lexeme == '{') return _arrayConstant();
        if (tok.lexeme == '-' || tok.lexeme == '+') {
          return UnaryNode(tok.lexeme, _expr(70));
        }
        throw FormatException('Unexpected operator ${tok.lexeme}');
      default:
        throw FormatException('Unexpected token ${tok.lexeme}');
    }
  }

  LiteralNode _arrayConstant() {
    final rows = <List<Object?>>[[]];
    while (true) {
      final token = _eat();
      final value = switch (token) {
        FormulaToken(kind: FormulaTokenKind.number, :final number) => number,
        FormulaToken(kind: FormulaTokenKind.string, :final lexeme) => lexeme,
        FormulaToken(kind: FormulaTokenKind.error, :final lexeme) =>
          FormulaErrorValue(lexeme),
        FormulaToken(kind: FormulaTokenKind.boolTrue) => true,
        FormulaToken(kind: FormulaTokenKind.boolFalse) => false,
        FormulaToken(kind: FormulaTokenKind.op, lexeme: '+' || '-') =>
          _signedArrayNumber(token.lexeme),
        _ => throw const FormatException('Expected an array constant value'),
      };
      rows.last.add(value);
      if (_cur.kind != FormulaTokenKind.comma) break;
      if (_eat().lexeme == ';') rows.add([]);
    }
    if (_cur.lexeme != '}' ||
        rows.any((row) => row.length != rows.first.length)) {
      throw const FormatException('Expected a rectangular array constant');
    }
    _eat();
    return LiteralNode(FormulaSpill(rows));
  }

  double _signedArrayNumber(String sign) {
    final token = _eat();
    if (token.kind != FormulaTokenKind.number) {
      throw const FormatException('Expected a signed array constant number');
    }
    return sign == '-' ? -token.number! : token.number!;
  }

  static bool _inGrid(SmlCellRef ref) =>
      ref.col >= 0 &&
      ref.col < SmlWorksheet.excelColumnCount &&
      ref.row >= 0 &&
      ref.row < SmlWorksheet.excelRowCount;

  static FormulaNode _cell(String lex) {
    final int bang = lex.lastIndexOf('!');
    if (bang >= 0) {
      final qualifier = _unquoteSheet(lex.substring(0, bang));
      final ref = SmlCellRef.parse(lex.substring(bang + 1));
      final external = _externalSheet.firstMatch(qualifier);
      if (external != null && _inGrid(ref)) {
        return ExternalCellNode(int.parse(external[1]!), external[2]!, ref);
      }
      return CellNode(ref, sheetName: _sheetName(lex.substring(0, bang)));
    }
    return CellNode(SmlCellRef.parse(lex));
  }

  static FormulaNode _range(String lex) {
    final int bang = lex.lastIndexOf('!');
    if (bang >= 0) {
      final raw = lex.substring(0, bang);
      final range = SmlRange.parse(lex.substring(bang + 1));
      final external = _externalSheet.firstMatch(_unquoteSheet(raw));
      if (external != null && _inGrid(range.start) && _inGrid(range.end)) {
        return ExternalRangeNode(int.parse(external[1]!), external[2]!, range);
      }
      return RangeNode(range, sheetName: _sheetName(raw));
    }
    return RangeNode(SmlRange.parse(lex));
  }

  /// Decodes a whole-row or whole-column address without materializing cells.
  static SmlRange wholeAxisRange(String address) {
    final colon = address.indexOf(':');
    if (colon < 0) {
      throw FormatException('Invalid whole-axis reference: $address');
    }
    final start = address.substring(0, colon);
    final end = address.substring(colon + 1);
    if (FormulaLexer.wholeColumnPattern.hasMatch(address)) {
      final a = SmlCellRef.parse('${start}1').col;
      final b = SmlCellRef.parse('${end}1').col;
      if (a < SmlWorksheet.excelColumnCount &&
          b < SmlWorksheet.excelColumnCount) {
        return SmlRange(
          SmlCellRef(a, 0),
          SmlCellRef(b, SmlWorksheet.excelRowCount - 1),
        );
      }
    } else if (FormulaLexer.wholeRowPattern.hasMatch(address)) {
      final a = SmlCellRef.parse('A$start').row;
      final b = SmlCellRef.parse('A$end').row;
      if (a >= 0 &&
          b >= 0 &&
          a < SmlWorksheet.excelRowCount &&
          b < SmlWorksheet.excelRowCount) {
        return SmlRange(
          SmlCellRef(0, a),
          SmlCellRef(SmlWorksheet.excelColumnCount - 1, b),
        );
      }
    }
    throw FormatException(
      'Whole row or column outside worksheet bounds: $address',
    );
  }

  static FormulaNode _rangeJoin(FormulaNode left, FormulaNode right) {
    if (left is CellNode && right is CellNode) {
      return RangeNode(
        SmlRange(left.ref, right.ref),
        sheetName: left.sheetName ?? right.sheetName,
      );
    }
    throw const FormatException('Invalid range');
  }

  static final _externalSheet = RegExp(r'^\[([1-9][0-9]*)\]([^\[\]:]+)$');

  static bool _isThreeDimensionalRef(FormulaToken token) {
    if (token.kind != FormulaTokenKind.cell &&
        token.kind != FormulaTokenKind.range &&
        token.kind != FormulaTokenKind.wholeAxisRange) {
      return false;
    }
    final bang = token.lexeme.lastIndexOf('!');
    if (bang < 0) return false;
    final qualifier = token.lexeme.substring(0, bang);
    return qualifier.contains(':') && !qualifier.contains('[');
  }

  static String _unquoteSheet(String raw) =>
      raw.length >= 2 && raw.startsWith("'") && raw.endsWith("'")
      ? raw.substring(1, raw.length - 1).replaceAll("''", "'")
      : raw;

  static String _sheetName(String raw) {
    final name = _unquoteSheet(raw);
    if (name.contains('[') || name.contains(']') || name.contains(':')) {
      throw UnsupportedError(
        'This external or 3-D formula reference is not evaluated',
      );
    }
    return name;
  }

  static final _definedNamePattern = RegExp(
    r'^[\p{L}_\\][\p{L}\p{N}_.?\\]*$',
    unicode: true,
  );

  static int? _lbp(String op) {
    return switch (op) {
      '=' || '<>' || '<' || '>' || '<=' || '>=' => 10,
      '&' => 20,
      '+' || '-' => 30,
      '*' || '/' => 40,
      '^' => 50,
      ':' => 60,
      _ => null,
    };
  }
}

/// parseFormula helper.
FormulaNode parseFormula(String source, {bool cellResult = false}) =>
    FormulaParser(
      FormulaLexer(source, strict: true).tokenize(),
    ).parse(cellResult: cellResult);

/// evaluateFormula helper. Error codes remain plain strings at this public
/// boundary; cache writers use [evaluateFormulaForCache] for scalar type.
Object? evaluateFormula(String source, FormulaContext ctx) =>
    FormulaErrorValue.unwrap(evaluateFormulaForCache(source, ctx));

/// Evaluates with explicit error provenance for a persisted scalar cache.
Object? evaluateFormulaForCache(String source, FormulaContext ctx) =>
    ctx.withErrorTypes(() {
      final origin = ctx.sheet.cellOrNull(ctx.origin);
      ctx.legacyScalar = origin?.arrayMode == (formula: source, scalar: true);
      ctx.evaluatedArray = false;
      try {
        final formula = parseFormula(
          FormulaTables.expand(source, ctx.workbook, ctx.sheet, ctx.origin),
          cellResult: true,
        );
        var result = evaluateOperand(formula, ctx);
        if (ctx.legacyScalar &&
            result is FormulaSpill &&
            !FormulaFunctions.maySpill(formula)) {
          result = result.rows.firstOrNull?.firstOrNull;
        }
        return FormulaFunctions.lambdaCellResult(result) ??
            (formula is CellNode ? 0.0 : null);
      } on Object catch (error) {
        return FormulaErrorValue('#ERROR! $error', isUnsupported: true);
      }
    });

/// Class FormulaEvaluator.
class FormulaEvaluator {
  /// Recognizes a native spreadsheet error code in a typed error cache.
  static bool isNativeErrorCode(Object? value) => const {
    '#NULL!',
    '#DIV/0!',
    '#VALUE!',
    '#REF!',
    '#NAME?',
    '#NUM!',
    '#N/A',
    '#SPILL!',
    '#CALC!',
    '#GETTING_DATA',
  }.contains(value);

  /// Recognizes an ambiguous spelling in an untyped, manually supplied cache.
  /// This never determines whether an evaluated result is text or an error.
  static bool hasErrorSpelling(Object? value) =>
      isNativeErrorCode(value) ||
      value == '#CIRC!' ||
      (value is String && value.startsWith('#ERROR!'));

  /// evaluate API.
  static Object? evaluate(String source, FormulaContext ctx) =>
      evaluateFormula(source, ctx);

  /// evaluateCell API.
  static Object? evaluateCell(
    SmlWorkbook book,
    SmlWorksheet sheet,
    SmlCell cell,
  ) {
    if (cell.formula == null || cell.formula!.isEmpty) {
      return cell.value;
    }
    if (cell.value != null && cell.value != cell.formula) {
      return cell.value;
    }
    final result = evaluateFormula(
      cell.formula!,
      FormulaContext(workbook: book, sheet: sheet, origin: cell.ref),
    );
    return result is FormulaSpill
        ? result.rows.firstOrNull?.firstOrNull
        : result;
  }

  /// Writes a typed value or formula into [cell] and caches the result.
  static void applyInput(
    SmlWorkbook book,
    SmlWorksheet sheet,
    SmlCell cell,
    String text,
  ) {
    final String trimmed = text.trim();
    if (trimmed.startsWith('=')) {
      cell.arrayMode = null;
      final context = FormulaContext(
        workbook: book,
        sheet: sheet,
        origin: cell.ref,
      );
      final Object? result = evaluateFormulaForCache(trimmed, context);
      cell.formula = trimmed;
      if (context.evaluatedArray) {
        cell.arrayMode = (formula: trimmed, scalar: false);
      }
      final placement = FormulaSpillPlacement(sheet);
      final scalar = placement.stage(cell.ref, result);
      placement.writeChildren(cell);
      cell.value = FormulaErrorValue.unwrap(scalar);
      cell.type = scalar is FormulaErrorValue
          ? SmlCellType.error
          : scalar is String
          ? SmlCellType.string
          : SmlCellType.formula;
      return;
    }
    if (cell.spillRange != null || cell.blockedSpillSize != null) {
      final placement = FormulaSpillPlacement(sheet);
      placement.stage(cell.ref, null);
      placement.writeChildren(cell);
    }
    if (book.formulaLocale case final locale?) {
      _applyTyped(book, cell, text, locale);
      return;
    }
    // An apostrophe keeps what looks like a number or a formula a text.
    final marked = text.startsWith("'") ? text.substring(1) : null;
    if (marked != null &&
        (marked.trimLeft().startsWith('=') ||
            double.tryParse(marked.trim()) != null)) {
      cell.formula = null;
      cell.type = SmlCellType.string;
      cell.value = marked;
      return;
    }
    if (text.contains('\n')) {
      cell.formula = null;
      cell.type = SmlCellType.string;
      cell.value = text;
      return;
    }
    if (trimmed.isEmpty) {
      cell.formula = null;
      cell.type = SmlCellType.string;
      cell.value = null;
      return;
    }
    final double? n = double.tryParse(trimmed);
    if (n != null) {
      cell.formula = null;
      cell.type = SmlCellType.number;
      cell.value = n == n.roundToDouble() ? n.toInt() : n;
      return;
    }
    final String upper = trimmed.toUpperCase();
    if (upper == 'TRUE' || upper == 'FALSE') {
      cell.formula = null;
      cell.type = SmlCellType.boolean;
      cell.value = upper == 'TRUE';
      return;
    }
    cell.formula = null;
    cell.type = SmlCellType.string;
    cell.value = text;
  }

  static void _applyTyped(
    SmlWorkbook book,
    SmlCell cell,
    String text,
    String locale,
  ) {
    cell.formula = null;
    final code = book.styles?.numberFormatCodeAt(cell.styleIndex) ?? 'General';
    // Cells formatted as text take what is typed.
    final (:value, :format) = code == '@'
        ? (value: text.isEmpty ? null : text, format: null)
        : readTypedCell(
            text,
            locale: locale,
            uses1904Dates: book.uses1904Dates,
          );
    cell
      ..value = value
      ..type = switch (value) {
        num() => SmlCellType.number,
        bool() => SmlCellType.boolean,
        _ => SmlCellType.string,
      };
    if (value is! num) return;
    if (format == null) {
      // As in Excel, 12 means 12 % in a cell that shows percentages.
      if (code.contains('%') && value.abs() >= 1) cell.value = value / 100;
    } else if (code == 'General') {
      cell
        ..styleIndex = (book.styles ??= SmlStyleSheet()).xfFor(
          baseStyleIndex: cell.styleIndex,
          numFmtCode: format,
          align: cell.horizontalAlign,
          fillRgb: cell.fillRgb,
          fillColorExplicit: cell.hasExplicitFillColorEdit,
          fontRgb: cell.fontRgb,
          fontColorExplicit: cell.hasExplicitFontColorEdit,
          bold: cell.fontBold,
          size: cell.fontSize,
          fontFamily: cell.fontFamily,
          wrapText: cell.wrapText,
          italic: cell.fontItalic,
        )
        ..hasExplicitStyleIndex = true;
    }
  }

  /// recalculate API.
  static List<String> recalculate(SmlWorkbook book, {FormulaBudget? budget}) =>
      FormulaDepGraph(book).recalculate(budget: budget);
}
