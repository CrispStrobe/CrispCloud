import 'pml_presentation.dart';

/// The numbers before the paragraphs of a list on a slide.
class PmlNumbering {
  const PmlNumbering(this.type, {this.startAt = 1});

  /// The name of a file, such as `arabicPeriod`: the kind of number, and what
  /// is around it.
  final String type;

  /// The first number of the list.
  final int startAt;

  @override
  bool operator ==(Object other) =>
      other is PmlNumbering && other.type == type && other.startAt == startAt;

  @override
  int get hashCode => Object.hash(type, startAt);

  /// What is before each of the [paragraphs] of one text: the number of a list,
  /// a bullet or null. Paragraphs without any text have none.
  static List<String?> markersOf(List<PmlTextParagraph> paragraphs) => [
    for (final (index, number) in numbersOf(paragraphs).indexed)
      if (number != null)
        paragraphs[index].numbering!.label(number)
      else if (paragraphs[index].runs.any((run) => run.text.isNotEmpty))
        paragraphs[index].bullet
      else
        null,
  ];

  /// The numbers of those [paragraphs] of one text that are in numbered lists.
  static List<int?> numbersOf(List<PmlTextParagraph> paragraphs) {
    // The list that goes on in each level, and its last number.
    final open = <int, (PmlNumbering, int)>{};
    return [
      for (final paragraph in paragraphs)
        if (paragraph.runs.every((run) => run.text.isEmpty))
          null
        else
          _numberOf(paragraph, open),
    ];
  }

  static int? _numberOf(
    PmlTextParagraph paragraph,
    Map<int, (PmlNumbering, int)> open,
  ) {
    final level = paragraph.level;
    open.removeWhere((other, _) => other > level);
    final numbering = paragraph.numbering;
    if (numbering == null) {
      open.remove(level);
      return null;
    }
    final number = switch (open[level]) {
      (final list, final last) when list == numbering => last + 1,
      _ => numbering.startAt,
    };
    open[level] = (numbering, number);
    return number;
  }

  /// The kind of number in OpenDocument files, where most have the first ones
  /// as their name.
  String get openDocument => switch (type) {
    _ when type.startsWith('alphaLc') => 'a',
    _ when type.startsWith('alphaUc') => 'A',
    _ when type.startsWith('romanLc') => 'i',
    _ when type.startsWith('romanUc') => 'I',
    _ when type.startsWith(RegExp('arabic(Period|Plain|Paren)')) => '1',
    _ => '${[for (var i = 1; i <= 3; i++) _text(i)].join(', ')}, ...',
  };

  /// A [bullet] of a symbol font as a letter that other fonts have, too, or
  /// null if it is of another font.
  static String? symbol(String bullet, String? font) {
    if (bullet.length != 1) return null;
    final code = bullet.codeUnitAt(0) & 0xFF;
    return switch (font?.toLowerCase()) {
      'wingdings' =>
        const {
              0x6C: '●',
              0x6E: '■',
              0x6F: '□',
              0x71: '❑',
              0x73: '⬧',
              0x75: '◆',
              0x76: '❖',
              0x9F: '•',
              0xA7: '▪',
              0xA8: '◻',
              0xD8: '➢',
              0xE0: '→',
              0xE8: '➔',
              0xF0: '⇨',
              0xFB: '✗',
              0xFC: '✓',
              0xFE: '☑',
            }[code] ??
            '•',
      'symbol' => const {0xAE: '→', 0xDE: '⇒'}[code] ?? '•',
      _ => null,
    };
  }

  /// What is before and after a number of this [type].
  (String, String) get around => switch (type) {
    _ when type.endsWith('ParenBoth') => ('(', ')'),
    _ when type.endsWith('ParenR') => ('', ')'),
    _ when type.endsWith('Period') => ('', '.'),
    _ when type.endsWith('Minus') => ('', '-'),
    _ => ('', ''),
  };

  /// How a list has its [number].
  String label(int number) {
    final (before, after) = around;
    return '$before${_text(number)}$after';
  }

  String _text(int number) {
    if (number < 1) return '$number';
    bool has(String kind) => type.startsWith(kind);
    if (has('alphaLc')) return _latin(number).toLowerCase();
    if (has('alphaUc')) return _latin(number);
    if (has('romanLc')) return _roman(number).toLowerCase();
    if (has('romanUc')) return _roman(number);
    if (has('arabicDb')) return _digits(number, 0xFF10);
    if (has('thaiNum')) return _digits(number, 0x0E50);
    if (has('hindiNum')) return _digits(number, 0x0966);
    if (has('arabic1')) return _letter(number, 'أبتثجحخدذرزسشصضطظعغفقكلمنهوي');
    if (has('arabic2')) return _letter(number, 'أبجدهوزحطيكلمنسعفصقرشتثخذضظغ');
    if (has('hebrew2')) return _letter(number, 'אבגדהוזחטיכלמנסעפצקרשת');
    if (has('thaiAlpha')) {
      return _letter(number, 'กขคงจฉชซฌญฎฏฐฑฒณดตถทธนบปผฝพฟภมยรลวศษสหฬอฮ');
    }
    if (has('hindiAlpha1')) return _letter(number, 'अआइईउऊऋऌऍऎएऐऑऒओऔ');
    if (has('hindiAlpha')) {
      return _letter(number, 'कखगघङचछजझञटठडढणतथदधनपफबभमयरलवशषसह');
    }
    if (has('circleNumWdBlack') && number <= 20) {
      return String.fromCharCode(
        number <= 10 ? 0x2775 + number : 0x24EB + number - 11,
      );
    }
    if (has('circleNum') && number <= 20) {
      return String.fromCharCode(0x245F + number);
    }
    if (has('ea1') && number < 100) return _chinese(number);
    return '$number';
  }

  static String _digits(int number, int zero) => String.fromCharCodes([
    for (final digit in '$number'.codeUnits) zero + digit - 0x30,
  ]);

  /// One of the [letters], more than once if there are not enough.
  static String _letter(int number, String letters) {
    final (index, length) = (number - 1, letters.length);
    return letters[index % length] * (index ~/ length + 1).clamp(1, 10);
  }

  static String _latin(int number) {
    var text = '';
    for (var rest = number; rest > 0; rest = (rest - 1) ~/ 26) {
      text = String.fromCharCode(0x41 + (rest - 1) % 26) + text;
    }
    return text;
  }

  static String _roman(int number) {
    if (number > 3999) return '$number';
    const parts = {
      'M': 1000,
      'CM': 900,
      'D': 500,
      'CD': 400,
      'C': 100,
      'XC': 90,
      'L': 50,
      'XL': 40,
      'X': 10,
      'IX': 9,
      'V': 5,
      'IV': 4,
      'I': 1,
    };
    final text = StringBuffer();
    var rest = number;
    parts.forEach((letters, value) {
      for (; rest >= value; rest -= value) {
        text.write(letters);
      }
    });
    return text.toString();
  }

  static String _chinese(int number) {
    const digits = ['', '一', '二', '三', '四', '五', '六', '七', '八', '九'];
    final (tens, ones) = (number ~/ 10, number % 10);
    if (tens == 0) return digits[ones];
    return '${tens == 1 ? '' : digits[tens]}十${digits[ones]}';
  }
}
