import '../../xml/xml_node.dart';

const _number = 'urn:oasis:names:tc:opendocument:xmlns:datastyle:1.0';
const _style = 'urn:oasis:names:tc:opendocument:xmlns:style:1.0';
const _fo = 'urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0';

/// Number formats of ODS files. These are not a code such as `#,##0.00`, but
/// elements for each of its parts, and one style for each of its sections.
abstract final class OdsNumberFormat {
  static const _colors = {
    'black': '#000000',
    'blue': '#0000ff',
    'green': '#00ff00',
    'cyan': '#00ffff',
    'red': '#ff0000',
    'magenta': '#ff00ff',
    'yellow': '#ffff00',
    'white': '#ffffff',
  };

  /// The styles for the format [code]. The one named [name] belongs to cells.
  static String write(String code, String name) {
    final sections = [for (final text in _sections(code)) _Section(text)];
    if (sections.length == 1) return sections.single.xml(name);
    final defaults = switch (sections.length) {
      2 => const ['>=0', null],
      3 => const ['>0', '<0', null],
      _ => const ['>0', '<0', '=0', null],
    };
    final out = StringBuffer();
    final maps = StringBuffer();
    final last = sections.length.clamp(0, defaults.length) - 1;
    for (var i = 0; i < last; i++) {
      final condition = sections[i].condition ?? defaults[i]!;
      out.write(sections[i].xml('${name}P$i', volatile: true));
      maps.write(
        '<style:map style:condition="value()${_escape(condition)}" '
        'style:apply-style-name="${name}P$i"/>',
      );
    }
    out.write(sections[last].xml(name, maps: '$maps'));
    return '$out';
  }

  /// The format code of [style], whose sections are among [styles].
  static String? read(XmlElement style, Map<String, XmlElement> styles) {
    final sections = <(String, String)>[];
    for (final map in style.childElements) {
      if (map.localName != 'map' || map.namespaceUri != _style) continue;
      final condition = RegExp(
        r'^value\(\)\s*(>=|<=|<>|!=|=|>|<)\s*(-?[0-9.]+)$',
      ).firstMatch(map.getAttribute('condition', namespaceUri: _style) ?? '');
      final part =
          styles[map.getAttribute('apply-style-name', namespaceUri: _style)];
      if (condition == null || part == null || identical(part, style)) {
        return null;
      }
      final sign = condition[1] == '!=' ? '<>' : condition[1];
      final code = _section(part);
      if (code == null) return null;
      sections.add((
        '$sign${condition[2]!.replaceFirst(RegExp(r'\.0+$'), '')}',
        code,
      ));
    }
    final main = _section(style);
    if (main == null || sections.isEmpty) return main;
    final usual = switch (sections.length) {
      1 => const [
        ['>=0'],
      ],
      2 => const [
        ['>0', '<0'],
      ],
      _ => const [
        ['>0', '<0', '=0'],
      ],
    };
    final conditions = [for (final (condition, _) in sections) condition];
    final known = usual.any((list) => '$list' == '$conditions');
    return [
      for (final (condition, code) in sections)
        known ? code : '[$condition]$code',
      main,
    ].join(';');
  }

  static String? _section(XmlElement style) {
    final code = switch (style.localName) {
      'date-style' || 'time-style' => _dates(style),
      'boolean-style' => 'General',
      _ => _numbers(style),
    };
    if (code == null) return null;
    for (final child in style.childElements) {
      if (child.localName != 'text-properties') continue;
      final value = child
          .getAttribute('color', namespaceUri: _fo)
          ?.toLowerCase();
      for (final MapEntry(key: name, value: color) in _colors.entries) {
        if (color == value) {
          return '[${name[0].toUpperCase()}${name.substring(1)}]$code';
        }
      }
    }
    return code;
  }

  static String? _attribute(XmlElement element, String name) =>
      element.getAttribute(name, namespaceUri: _number);

  static int _count(XmlElement element, String name, [int otherwise = 0]) =>
      (int.tryParse(_attribute(element, name) ?? '') ?? otherwise).clamp(0, 30);

  /// Characters that a format shows as they are.
  static const _plain = r' $-+/():!^&~{}<>=%€£¥';

  static String literal(String text) {
    if (text.isEmpty) return '';
    if (text.split('').every(_plain.contains)) return text;
    return text.contains('"')
        ? text.runes.map((rune) => '\\${String.fromCharCode(rune)}').join()
        : '"$text"';
  }

  static String? _numbers(XmlElement style) {
    final out = StringBuffer();
    for (final child in style.childElements) {
      if (child.namespaceUri != _number) continue;
      switch (child.localName) {
        case 'number':
          // Without a number of decimals, as many as needed are shown.
          if (_attribute(child, 'decimal-places') == null &&
              style.localName == 'number-style') {
            out.write('General');
            continue;
          }
          out.write(_digits(child));
        case 'scientific-number':
          final sign = _attribute(child, 'forced-exponent-sign') == 'false'
              ? '-'
              : '+';
          out.write(
            '${_digits(child)}E$sign'
            '${'0' * _count(child, 'min-exponent-digits', 2).clamp(1, 30)}',
          );
        case 'fraction':
          final whole = _count(child, 'min-integer-digits');
          if (_attribute(child, 'min-integer-digits') != null) {
            out.write('${whole == 0 ? '#' : '0' * whole} ');
          }
          final below = _attribute(child, 'denominator-value');
          out.write(
            '${'?' * _count(child, 'min-numerator-digits', 1).clamp(1, 9)}/'
            '${below ?? '?' * _count(child, 'min-denominator-digits', 1).clamp(1, 9)}',
          );
        case 'currency-symbol':
          final symbol = child.text;
          out.write(symbol == r'$' ? r'[$$-409]' : literal(symbol));
        case 'text':
          final text = child.text;
          out.write(text == '%' ? '%' : literal(text));
        case 'text-content':
          out.write('@');
      }
    }
    return out.isEmpty ? null : '$out';
  }

  static String _digits(XmlElement element) {
    final decimals = _count(element, 'decimal-places');
    final fixed = _count(element, 'min-decimal-places', decimals);
    final least = _count(element, 'min-integer-digits', 1);
    var whole = least == 0 ? '#' : '0' * least;
    if (_attribute(element, 'grouping') == 'true') {
      whole = whole.padLeft(4, '#');
      whole =
          '${whole.substring(0, whole.length - 3)},'
          '${whole.substring(whole.length - 3)}';
    }
    // Text within the number stands before so many of its digits.
    final texts = <(int, String)>[
      for (final child in element.childElements)
        if (child.localName == 'embedded-text')
          (_count(child, 'position'), child.text),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    for (final (position, text) in texts.reversed) {
      final at = whole.length - position;
      if (at < 0) continue;
      whole = '${whole.substring(0, at)}${literal(text)}${whole.substring(at)}';
    }
    var factor = double.tryParse(_attribute(element, 'display-factor') ?? '');
    final scale = StringBuffer();
    while (factor != null && factor >= 1000) {
      scale.write(',');
      factor /= 1000;
    }
    final dot = decimals == 0
        ? ''
        : '.${'0' * fixed.clamp(0, decimals)}'
              '${'#' * (decimals - fixed.clamp(0, decimals))}';
    return '$whole$dot$scale';
  }

  /// Keeps the order of the parts of a date or time, and the text in between.
  static String _dates(XmlElement style) {
    final time = style.localName == 'time-style';
    final out = StringBuffer();
    var elapsed =
        time &&
        const {
          'false',
          '0',
        }.contains(_attribute(style, 'truncate-on-overflow'));
    String part(XmlElement child, String letter, {bool shortByDefault = true}) {
      final style = _attribute(child, 'style');
      final long = style == 'long' || style == null && !shortByDefault;
      return letter * (long ? 2 : 1);
    }

    String leading(String token) {
      if (!elapsed) return token;
      elapsed = false;
      return '[$token]';
    }

    // Some programs leave out the colons.
    final bare =
        time && !style.childElements.any((child) => child.localName == 'text');
    for (final child in style.childElements) {
      if (child.namespaceUri != _number) continue;
      if (bare &&
          out.isNotEmpty &&
          const {'minutes', 'seconds'}.contains(child.localName)) {
        out.write(':');
      }
      final long = _attribute(child, 'style') == 'long';
      switch (child.localName) {
        case 'era':
          break;
        case 'year':
          out.write(_attribute(child, 'style') == 'short' ? 'YY' : 'YYYY');
        case 'month':
          final short = _attribute(child, 'style') == 'short';
          final textual = _attribute(child, 'textual');
          out.write(
            textual == 'true' || textual == '1'
                ? (short ? 'MMM' : 'MMMM')
                : (short ? 'M' : 'MM'),
          );
        case 'day':
          out.write(_attribute(child, 'style') == 'short' ? 'D' : 'DD');
        case 'day-of-week':
          out.write(long ? 'DDDD' : 'DDD');
        case 'hours':
          out.write(
            time
                ? leading(part(child, 'h'))
                : part(child, 'H', shortByDefault: false),
          );
        case 'minutes':
          out.write(
            time
                ? elapsed
                      ? leading(part(child, 'm'))
                      : 'mm'
                : part(child, 'M', shortByDefault: false),
          );
        case 'seconds':
          final decimals = _count(child, 'decimal-places');
          out
            ..write(
              time
                  ? elapsed
                        ? leading(part(child, 's'))
                        : 'ss'
                  : part(child, 'S', shortByDefault: false),
            )
            ..write(decimals == 0 ? '' : '.${'0' * decimals}');
        case 'am-pm':
          out.write('AM/PM');
        case 'text':
          // Every character is escaped, so that none becomes part of the code.
          for (final rune in child.text.runes) {
            final char = String.fromCharCode(rune);
            out.write(time && ': '.contains(char) ? char : '\\$char');
          }
      }
    }
    if (out.isEmpty) return time ? 'h:mm:ss' : 'DD.MM.YYYY';
    return '$out';
  }

  /// [code] at the semicolons that are not part of its text.
  static List<String> _sections(String code) {
    final parts = <String>[];
    var start = 0;
    for (var i = 0; i < code.length; i++) {
      switch (code[i]) {
        case '"':
          final end = code.indexOf('"', i + 1);
          i = end < 0 ? code.length : end;
        case '[':
          final end = code.indexOf(']', i + 1);
          i = end < 0 ? code.length : end;
        case r'\' || '_' || '*':
          i++;
        case ';':
          parts.add(code.substring(start, i));
          start = i + 1;
      }
    }
    return parts..add(code.substring(start));
  }

  static String _escape(String text) => text
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');
}

enum _Kind {
  text,
  literal,
  currency,
  digit,
  dot,
  comma,
  percent,
  exponent,
  slash,
  general,
  year,
  month,
  day,
  hour,
  minute,
  second,
  half,
}

class _Token {
  _Token(this.kind, this.text, {this.elapsed = false});

  _Kind kind;
  final String text;
  final bool elapsed;
}

/// One section of a format code.
class _Section {
  _Section(String code) {
    var i = 0;
    void add(_Kind kind, String text) {
      if (kind == _Kind.literal &&
          tokens.isNotEmpty &&
          tokens.last.kind == _Kind.literal) {
        final before = tokens.removeLast().text;
        tokens.add(_Token(kind, before + text));
      } else {
        tokens.add(_Token(kind, text));
      }
    }

    while (i < code.length) {
      final char = code[i];
      if (char == '"') {
        final end = code.indexOf('"', i + 1);
        add(_Kind.literal, code.substring(i + 1, end < 0 ? code.length : end));
        i = end < 0 ? code.length : end + 1;
      } else if (char == r'\') {
        if (i + 1 < code.length) add(_Kind.literal, code[i + 1]);
        i += 2;
      } else if (char == '_') {
        // The width of a character that is not shown.
        add(_Kind.literal, ' ');
        i += 2;
      } else if (char == '*') {
        i += 2;
      } else if (char == '[') {
        final end = code.indexOf(']', i);
        final inner = code.substring(i + 1, end < 0 ? code.length : end);
        i = end < 0 ? code.length : end + 1;
        final lower = inner.toLowerCase();
        if (inner.startsWith(r'$')) {
          final symbol = inner.substring(1).split('-').first;
          if (symbol.isNotEmpty) add(_Kind.currency, symbol);
        } else if (OdsNumberFormat._colors[lower] case final value?) {
          color = value;
        } else if (RegExp(r'^(<>|<=|>=|<|>|=)-?[0-9.]+$').hasMatch(inner)) {
          condition = inner.replaceFirst('<>', '!=');
        } else if (RegExp(r'^(h+|m+|s+)$').hasMatch(lower)) {
          tokens.add(
            _Token(
              switch (lower[0]) {
                'h' => _Kind.hour,
                'm' => _Kind.minute,
                _ => _Kind.second,
              },
              lower,
              elapsed: true,
            ),
          );
        }
      } else if (code.toLowerCase().startsWith('general', i)) {
        add(_Kind.general, 'General');
        i += 7;
      } else if (RegExp(
            '^(am/pm|a/p)',
            caseSensitive: false,
          ).firstMatch(code.substring(i))
          case final match?) {
        add(_Kind.half, match[0]!);
        i += match[0]!.length;
      } else if (RegExp(
            r'^E[+-]0+',
            caseSensitive: false,
          ).firstMatch(code.substring(i))
          case final match? when tokens.any((t) => t.kind == _Kind.digit)) {
        add(_Kind.exponent, match[0]!);
        i += match[0]!.length;
      } else if ('ymdhs'.contains(char.toLowerCase())) {
        var end = i;
        while (end < code.length &&
            code[end].toLowerCase() == char.toLowerCase()) {
          end++;
        }
        add(switch (char.toLowerCase()) {
          'y' => _Kind.year,
          'm' => _Kind.month,
          'd' => _Kind.day,
          'h' => _Kind.hour,
          _ => _Kind.second,
        }, code.substring(i, end));
        i = end;
      } else {
        add(switch (char) {
          '0' || '#' || '?' => _Kind.digit,
          '.' => _Kind.dot,
          ',' => _Kind.comma,
          '%' => _Kind.percent,
          '/' => _Kind.slash,
          '@' => _Kind.text,
          r'$' || '€' || '£' || '¥' => _Kind.currency,
          _ => _Kind.literal,
        }, char);
        i++;
      }
    }
    // An m is a minute after hours and before seconds.
    final times = [
      for (final token in tokens)
        if (const {
          _Kind.year,
          _Kind.month,
          _Kind.day,
          _Kind.hour,
          _Kind.minute,
          _Kind.second,
        }.contains(token.kind))
          token,
    ];
    for (final (i, token) in times.indexed) {
      if (token.kind != _Kind.month || token.text.length > 2) continue;
      if (i > 0 && times[i - 1].kind == _Kind.hour ||
          i + 1 < times.length && times[i + 1].kind == _Kind.second) {
        token.kind = _Kind.minute;
      }
    }
  }

  final tokens = <_Token>[];
  String? color;
  String? condition;

  bool _has(_Kind kind) => tokens.any((token) => token.kind == kind);

  String xml(String name, {bool volatile = false, String maps = ''}) {
    final date = _has(_Kind.year) || _has(_Kind.month) || _has(_Kind.day);
    final time =
        !date &&
        (_has(_Kind.hour) ||
            _has(_Kind.minute) ||
            _has(_Kind.second) ||
            _has(_Kind.half));
    final element = date
        ? 'date-style'
        : time
        ? 'time-style'
        : _has(_Kind.text) && !_has(_Kind.digit)
        ? 'text-style'
        : _has(_Kind.percent)
        ? 'percentage-style'
        : _has(_Kind.currency)
        ? 'currency-style'
        : 'number-style';
    final elapsed = tokens.any((token) => token.elapsed);
    return '<number:$element style:name="$name"'
        '${volatile ? ' style:volatile="true"' : ''}'
        '${elapsed ? ' number:truncate-on-overflow="false"' : ''}>'
        '${color == null ? '' : '<style:text-properties fo:color="$color"/>'}'
        '${date || time ? _dates() : _numbers()}$maps</number:$element>';
  }

  static String _literal(String text) => text.isEmpty
      ? ''
      : '<number:text>${OdsNumberFormat._escape(text)}</number:text>';

  String _dates() {
    final out = StringBuffer();
    for (var i = 0; i < tokens.length; i++) {
      final token = tokens[i];
      final length = token.text.length;
      String part(String name, {bool? long, String more = ''}) =>
          '<number:$name number:style="${long ?? length > 1 ? 'long' : 'short'}"'
          '$more/>';
      switch (token.kind) {
        case _Kind.year:
          out.write(part('year', long: length > 2));
        case _Kind.month:
          out.write(
            length > 2
                ? part(
                    'month',
                    long: length > 3,
                    more: ' number:textual="true"',
                  )
                : part('month'),
          );
        case _Kind.day:
          out.write(
            length > 2 ? part('day-of-week', long: length > 3) : part('day'),
          );
        case _Kind.hour:
          out.write(part('hours'));
        case _Kind.minute:
          out.write(part('minutes'));
        case _Kind.second:
          var decimals = 0;
          if (i + 1 < tokens.length && tokens[i + 1].kind == _Kind.dot) {
            while (i + 2 + decimals < tokens.length &&
                tokens[i + 2 + decimals].kind == _Kind.digit) {
              decimals++;
            }
          }
          out.write(
            part(
              'seconds',
              more: decimals == 0 ? '' : ' number:decimal-places="$decimals"',
            ),
          );
          if (decimals > 0) i += decimals + 1;
        case _Kind.half:
          out.write('<number:am-pm/>');
        case _:
          out.write(_literal(token.text));
      }
    }
    return '$out';
  }

  String _numbers() {
    bool numeric(_Token token) =>
        const {_Kind.digit, _Kind.dot, _Kind.comma}.contains(token.kind);
    final first = tokens.indexWhere(numeric);
    final last = tokens.lastIndexWhere(
      (token) => numeric(token) || token.kind == _Kind.exponent,
    );
    final slash = tokens.indexWhere((token) => token.kind == _Kind.slash);
    final out = StringBuffer();
    var done = false;
    for (var i = 0; i < tokens.length; i++) {
      final token = tokens[i];
      if (first >= 0 && i >= first && i <= last) {
        if (!done) {
          done = true;
          out.write(
            slash > first && slash <= last
                ? _fraction(first, slash, last)
                : _digits(first, last),
          );
        }
        if (token.kind != _Kind.percent && token.kind != _Kind.currency) {
          continue;
        }
      }
      out.write(switch (token.kind) {
        _Kind.general => '<number:number number:min-integer-digits="1"/>',
        _Kind.text => '<number:text-content/>',
        _Kind.currency =>
          '<number:currency-symbol>${OdsNumberFormat._escape(token.text)}'
              '</number:currency-symbol>',
        _ => _literal(token.text),
      });
    }
    return '$out';
  }

  String _fraction(int first, int slash, int last) {
    var start = slash;
    while (start > first && tokens[start - 1].kind == _Kind.digit) {
      start--;
    }
    final whole = tokens
        .sublist(first, start)
        .where((token) => token.kind == _Kind.digit)
        .toList();
    final below = tokens
        .sublist(slash + 1, last + 1)
        .map((token) => token.text)
        .join();
    // A number below the line, such as 16, is fixed.
    final fixed = int.tryParse(
      tokens.sublist(slash + 1).map((token) => token.text).join().trim(),
    );
    final digits = below.replaceAll(RegExp('[^0#?]'), '').length;
    return '<number:fraction'
        '${whole.isEmpty ? '' : ' number:min-integer-digits="${whole.where((token) => token.text == '0').length}"'}'
        ' number:min-numerator-digits="${slash - start}"'
        '${fixed != null && fixed > 0 ? ' number:denominator-value="$fixed"' : ' number:min-denominator-digits="${digits.clamp(1, 9)}"'}/>';
  }

  String _digits(int first, int last) {
    var decimals = 0;
    var fixed = 0;
    var least = 0;
    var whole = 0;
    var dot = false;
    var grouping = false;
    var trailing = 0;
    final texts = <(int, String)>[];
    String? exponent;
    for (var i = first; i <= last; i++) {
      final token = tokens[i];
      switch (token.kind) {
        case _Kind.digit:
          if (trailing > 0 && !dot) grouping = true;
          trailing = 0;
          if (dot) {
            decimals++;
            if (token.text == '0') fixed = decimals;
          } else {
            whole++;
            if (token.text == '0' || least > 0) least++;
          }
        case _Kind.dot:
          dot = true;
        case _Kind.comma:
          trailing++;
        case _Kind.exponent:
          exponent = token.text;
        case _Kind.literal || _Kind.slash when !dot:
          texts.add((whole, token.text));
        case _:
          break;
      }
    }
    final attributes =
        'number:decimal-places="$decimals" '
        'number:min-decimal-places="$fixed" '
        'number:min-integer-digits="$least"'
        '${grouping ? ' number:grouping="true"' : ''}';
    if (exponent != null) {
      return '<number:scientific-number $attributes '
          'number:min-exponent-digits="${exponent.length - 2}" '
          'number:forced-exponent-sign="${exponent[1] == '+'}"/>';
    }
    final factor = trailing == 0
        ? ''
        : ' number:display-factor="1${'000' * trailing}"';
    final embedded = [
      for (final (before, text) in texts)
        '<number:embedded-text number:position="${whole - before}">'
            '${OdsNumberFormat._escape(text)}</number:embedded-text>',
    ].join();
    return embedded.isEmpty
        ? '<number:number $attributes$factor/>'
        : '<number:number $attributes$factor>$embedded</number:number>';
  }
}
