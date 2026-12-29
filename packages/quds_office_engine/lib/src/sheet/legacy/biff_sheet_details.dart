import 'dart:typed_data';

import '../formula/formula_refs.dart';
import '../model/sml_analysis.dart';
import '../model/sml_workbook.dart';
import '../styles/sml_styles.dart';
import 'biff_formula.dart';

/// What the sheets of old Excel files have beside the values, formulas and
/// looks of their cells.
class BiffSheetDetails {
  BiffSheetDetails(this.sheet, this.formula, this.color);

  final SmlWorksheet sheet;

  /// Turns the steps of a formula into text, seen from a cell.
  final String? Function(Uint8List tokens, SmlCellRef origin) formula;

  /// The color with an index of the file.
  final String? Function(int index) color;

  final _attributes = <String, String>{};
  final _notes = <int, String>{};
  final _links = <(SmlRange, String)>[];
  bool _protected = false;
  int? _object;
  _Conditions? _conditions;

  /// Whether the sheet has buttons to filter its rows.
  bool hasFilter = false;

  static const _maxLinks = 10000;

  /// Takes in a record, with [more] of its data from those that continue it.
  void read(int id, Uint8List data, List<Uint8List> more) {
    try {
      _read(id, data, more);
    } on FormatException {
      // What cannot be read is left out. The cells are more important.
    }
  }

  void _read(int id, Uint8List data, List<Uint8List> more) {
    final bytes = BiffBytes(data);
    BiffBytes joined() => more.isEmpty
        ? bytes
        : BiffBytes(Uint8List.fromList([...data, ...more.expand((e) => e)]));
    switch (id) {
      case 0x0012:
        _protected = bytes.u16() == 1;
      case 0x0013:
        final hash = bytes.u16();
        if (hash != 0) {
          _attributes['password'] = hash
              .toRadixString(16)
              .toUpperCase()
              .padLeft(4, '0');
        }
      case 0x0063:
        if (bytes.u16() == 1) _attributes['objects'] = '1';
      case 0x00DD:
        if (bytes.u16() == 1) _attributes['scenarios'] = '1';
      case 0x0867:
        _permissions(bytes);
      case 0x0014:
        _headerFooter(bytes, header: true);
      case 0x0015:
        _headerFooter(bytes, header: false);
      case 0x001B:
        _breaks(bytes, rows: true);
      case 0x001A:
        _breaks(bytes, rows: false);
      case 0x023E:
        _window(bytes);
      case 0x00A0:
        final zoom = bytes.u16();
        final whole = bytes.u16();
        final percent = whole == 0 ? 0 : (zoom * 100 / whole).round();
        if (percent >= 10 && percent <= 400 && percent != 100) {
          sheet.viewZoomPercent = percent;
        }
      case 0x0208:
        final row = bytes.u16();
        bytes.take(10);
        final flags = bytes.u16();
        if (flags & 0x20 != 0) sheet.hiddenRows.add(row);
        if (flags & 7 != 0) sheet.rowOutlineLevels[row] = flags & 7;
      case 0x007D:
        _columns(bytes);
      case 0x0862:
        bytes.take(16);
        final tab = color(bytes.u16() & 0x7F);
        if (tab != null) sheet.tabColorRgb = tab;
      case 0x01B8:
        _link(joined());
      case 0x005D:
        // The first part of an object has its kind and its number.
        bytes.take(6);
        _object = bytes.u16();
      case 0x01B6:
        _text(bytes, more);
      case 0x001C:
        _note(bytes);
      case 0x01BE:
        _validation(joined());
      case 0x01B0:
        final count = bytes.u16();
        bytes.u16();
        final area = bytes.range();
        _conditions = (
          count: count,
          origin: area.start,
          ranges: bytes.ranges(),
        );
      case 0x01B1:
        _condition(joined());
      case 0x009D:
        hasFilter = true;
    }
  }

  /// Puts what belongs together into the sheet after its last record.
  void finish() {
    if (_protected) {
      sheet.protection = SmlSheetProtection(nativeAttributes: _attributes);
    }
    // A link can be for whole columns, so it is not given to empty cells.
    for (final (range, target) in _links) {
      sheet.cell(range.start).hyperlink = target;
    }
    final wide = [
      for (final link in _links)
        if (!link.$1.isSingleCell) link,
    ];
    if (wide.isEmpty) return;
    for (final cell in sheet.allCells) {
      for (final (range, target) in wide) {
        if (range.containsRef(cell.ref)) cell.hyperlink = target;
      }
    }
  }

  void _permissions(BiffBytes bytes) {
    bytes.take(12);
    if (bytes.u16() != 2) return;
    bytes.u8();
    if (bytes.u32() == 0) return;
    final allowed = bytes.u32();
    for (final (index, name) in const [
      'objects',
      'scenarios',
      'formatCells',
      'formatColumns',
      'formatRows',
      'insertColumns',
      'insertRows',
      'insertHyperlinks',
      'deleteColumns',
      'deleteRows',
      'selectLockedCells',
      'sort',
      'autoFilter',
      'pivotTables',
      'selectUnlockedCells',
    ].indexed) {
      final free = allowed & 1 << index != 0;
      // Files only name what differs from a sheet that is newly protected.
      final usual = const {
        'objects',
        'scenarios',
        'selectLockedCells',
        'selectUnlockedCells',
      }.contains(name);
      if (free == usual) {
        _attributes.remove(name);
      } else {
        _attributes[name] = free ? '0' : '1';
      }
    }
  }

  void _headerFooter(BiffBytes bytes, {required bool header}) {
    if (bytes.remaining == 0) return;
    final text = bytes.longText();
    if (text.isEmpty) return;
    (sheet.headerFooter ??= SmlHeaderFooter()).readSections(
      text,
      header: header,
    );
  }

  void _breaks(BiffBytes bytes, {required bool rows}) {
    for (var i = bytes.u16(); i > 0; i--) {
      sheet.importManualPageBreak(bytes.u16(), rows: rows);
      bytes.take(4);
    }
  }

  void _window(BiffBytes bytes) {
    final flags = bytes.u16();
    if (flags & 0x02 == 0) sheet.viewShowGridlines = false;
    sheet.rightToLeft = flags & 0x40 != 0;
  }

  void _columns(BiffBytes bytes) {
    final first = bytes.u16();
    final last = bytes.u16();
    bytes.take(4);
    final flags = bytes.u16();
    final level = flags >> 8 & 7;
    if (flags & 1 == 0 && level == 0) return;
    for (var col = first; col <= last && col < 256; col++) {
      final properties = sheet.columnProperties[col] ??= {};
      if (flags & 1 != 0) properties['hidden'] = '1';
      if (level != 0) properties['outlineLevel'] = '$level';
    }
  }

  void _text(BiffBytes bytes, List<Uint8List> more) {
    final object = _object;
    if (object == null) return;
    bytes.take(10);
    var left = bytes.u16();
    final text = StringBuffer();
    for (final part in more) {
      if (left <= 0) break;
      final letters = BiffBytes(part);
      final wide = part.isNotEmpty && part.first & 1 != 0;
      final here = (part.length - 1) ~/ (wide ? 2 : 1);
      final count = here < left ? here : left;
      text.write(letters.text(count));
      left -= count;
    }
    _notes[object] = '$text';
  }

  void _note(BiffBytes bytes) {
    final row = bytes.u16();
    final col = bytes.u16();
    bytes.u16();
    final text = _notes[bytes.u16()];
    final author = bytes.longText();
    if (text == null) return;
    sheet.comments.add(
      SmlComment(ref: SmlCellRef(col, row), text: text, author: author),
    );
  }

  void _link(BiffBytes bytes) {
    final range = bytes.range();
    bytes.take(20);
    final flags = bytes.u32();
    String text() {
      final units = bytes.take(bytes.u32() * 2);
      return _ended(
        String.fromCharCodes([
          for (var i = 0; i < units.length; i += 2)
            units[i] | units[i + 1] << 8,
        ]),
      );
    }

    if (flags & 0x10 != 0) text();
    if (flags & 0x80 != 0) text();
    var target = '';
    if (flags & 0x101 == 0x101) {
      target = text();
    } else if (flags & 0x01 != 0) {
      final kind = bytes.take(16)[0];
      if (kind == 0xE0) {
        final units = bytes.take(bytes.u32());
        target = _ended(
          String.fromCharCodes([
            for (var i = 0; i + 1 < units.length; i += 2)
              units[i] | units[i + 1] << 8,
          ]),
        );
      } else if (kind == 0x03) {
        final up = bytes.u16();
        target = _ended(String.fromCharCodes(bytes.take(bytes.u32())));
        bytes.take(24);
        if (bytes.u32() > 0) {
          final units = bytes.take(bytes.u32() + 2);
          target = String.fromCharCodes([
            for (var i = 2; i + 1 < units.length; i += 2)
              units[i] | units[i + 1] << 8,
          ]);
        }
        target = '${'../' * up}${target.replaceAll(r'\', '/')}';
      } else {
        return;
      }
    }
    if (flags & 0x08 != 0) target = '$target#${text()}';
    if (target.isNotEmpty && _links.length < _maxLinks) {
      _links.add((range, target));
    }
  }

  static String _ended(String text) {
    final end = text.indexOf('\u0000');
    return end < 0 ? text : text.substring(0, end);
  }

  void _validation(BiffBytes bytes) {
    final flags = bytes.u32();
    String text() {
      final value = bytes.longText();
      return value == '\u0000' ? '' : value;
    }

    final promptTitle = text();
    final errorTitle = text();
    final prompt = text();
    final error = text();
    Uint8List tokens() {
      final count = bytes.u16();
      bytes.u16();
      return bytes.take(count);
    }

    final first = tokens();
    final second = tokens();
    final ranges = bytes.ranges();
    if (ranges.isEmpty) return;
    final origin = _corner(ranges);
    final kind =
        SmlValidationKind.values.asNameMap()[const [
          'any',
          'whole',
          'decimal',
          'list',
          'date',
          'time',
          'textLength',
          'custom',
        ].elementAtOrNull(flags & 0x0F)] ??
        SmlValidationKind.any;
    var formula1 = formula(first, origin) ?? '';
    if (kind == SmlValidationKind.list && formula1.isNotEmpty) {
      // Items of a text are apart by a character that no cell can have.
      formula1 = formula1.startsWith('"')
          ? formula1.replaceAll('\u0000', ',')
          : SmlDataValidation.listReference.hasMatch(formula1)
          ? formula1
          : '=$formula1';
    }
    final operator =
        SmlValidationOperator.values.elementAtOrNull(flags >> 20 & 0x0F) ??
        SmlValidationOperator.between;
    final pair =
        kind != SmlValidationKind.list &&
        kind != SmlValidationKind.custom &&
        (operator == SmlValidationOperator.between ||
            operator == SmlValidationOperator.notBetween);
    final rule = SmlDataValidation(
      range: ranges.first,
      kind: kind,
      formula1: formula1,
      formula2: pair ? formula(second, origin) ?? '' : '',
      operator: operator,
      allowBlank: flags & 0x100 != 0,
      promptTitle: promptTitle,
      prompt: prompt,
      errorTitle: errorTitle,
      error: error,
      errorStyle: switch (flags >> 4 & 7) {
        1 => 'warning',
        2 => 'information',
        _ => 'stop',
      },
      showInputMessage: flags & 0x40000 != 0,
      showErrorMessage: flags & 0x80000 != 0,
    );
    for (final range in ranges) {
      String moved(String formula) => formula.isEmpty || formula.startsWith('"')
          ? formula
          : FormulaRefShift.shift(
              formula,
              rows: range.minRow - origin.row,
              columns: range.minCol - origin.col,
            );
      sheet.validations.add(
        rule.copyWith(
          range: range,
          formula1: moved(rule.formula1),
          formula2: moved(rule.formula2),
        ),
      );
    }
  }

  static SmlCellRef _corner(List<SmlRange> ranges) {
    var SmlCellRef(:col, :row) = ranges.first.start;
    for (final range in ranges) {
      if (range.minCol < col) col = range.minCol;
      if (range.minRow < row) row = range.minRow;
    }
    return SmlCellRef(col, row);
  }

  void _condition(BiffBytes bytes) {
    final group = _conditions;
    if (group == null || group.ranges.isEmpty) return;
    final kind = bytes.u8();
    final operator = bytes.u8();
    final size1 = bytes.u16();
    final size2 = bytes.u16();
    final flags = bytes.u32();
    final more = bytes.u16();
    var font = '';
    var fill = '';
    bool has(int bit) => flags & 1 << bit != 0;
    if (has(25)) bytes.take(more & 1 != 0 ? bytes.u16() - 2 : 2);
    if (has(26)) {
      final look = BiffBytes(bytes.take(118))..take(80);
      final index = look.u32();
      if (index < 0x7FFF) font = color(index) ?? '';
    }
    if (has(27)) bytes.take(8);
    if (has(28)) bytes.take(8);
    if (has(29)) {
      final pattern = bytes.u16() >> 10;
      final colors = bytes.u16();
      // The color behind the pattern is that of cells filled with one color.
      if ((has(16) || pattern <= 1) && !has(18)) {
        fill = color(colors >> 7 & 0x7F) ?? '';
      } else if (!has(17)) {
        fill = color(colors & 0x7F) ?? '';
      }
    }
    if (has(30)) bytes.take(2);
    final formula1 = formula(bytes.take(size1), group.origin);
    final formula2 = formula(bytes.take(size2), group.origin);
    if (formula1 == null) return;
    sheet.conditionalFormats.add(
      SmlConditionalRule(
        range: group.ranges.first,
        additionalRanges: group.ranges.skip(1).toList(),
        kind: kind == 2
            ? SmlConditionalKind.expression
            : switch (operator) {
                1 => SmlConditionalKind.between,
                2 => SmlConditionalKind.notBetween,
                3 => SmlConditionalKind.equal,
                4 => SmlConditionalKind.notEqual,
                5 => SmlConditionalKind.greaterThan,
                6 => SmlConditionalKind.lessThan,
                7 => SmlConditionalKind.greaterOrEqual,
                _ => SmlConditionalKind.lessOrEqual,
              },
        formula: formula1,
        formula2: formula2 ?? '',
        fillRgb: fill,
        fontRgb: font,
        priority: sheet.conditionalFormats.length + 1,
        // Old Excel only ever used the first rule that was met.
        stopIfTrue: true,
      ),
    );
  }
}

typedef _Conditions = ({int count, SmlCellRef origin, List<SmlRange> ranges});

/// The borders and the place of the text of a cell format.
class BiffCellLook {
  const BiffCellLook._({
    required this.locked,
    required this.wrap,
    required this.vertical,
    required this.rotation,
    required this.indent,
    required this.lines,
  });

  final bool locked;
  final bool wrap;
  final SmlVAlign? vertical;
  final int rotation;
  final int indent;

  /// Style and color of the lines on the left, right, top and bottom.
  final List<(int, int)> lines;

  static BiffCellLook read(Uint8List data) {
    final bytes = BiffBytes(data)..take(4);
    final flags = bytes.u16();
    final alignment = bytes.u8();
    final turn = bytes.u8();
    final indent = bytes.u8() & 0x0F;
    bytes.u8();
    final sides = bytes.remaining >= 8 ? bytes.u32() : 0;
    final more = bytes.remaining >= 4 ? bytes.u32() : 0;
    return BiffCellLook._(
      locked: flags & 1 != 0,
      wrap: alignment & 8 != 0,
      vertical: switch (alignment >> 4 & 7) {
        0 => SmlVAlign.top,
        1 => SmlVAlign.center,
        _ => null,
      },
      rotation: turn <= 90
          ? turn
          : turn <= 180
          ? 90 - turn
          : 0,
      indent: indent,
      lines: [
        (sides & 0x0F, sides >> 16 & 0x7F),
        (sides >> 4 & 0x0F, sides >> 23 & 0x7F),
        (sides >> 8 & 0x0F, more & 0x7F),
        (sides >> 12 & 0x0F, more >> 7 & 0x7F),
      ],
    );
  }

  Map<String, SmlBorderLine> borders(String? Function(int index) color) => {
    for (final (index, (style, own)) in lines.indexed)
      if (style != 0)
        smlBorderSides[index]: (
          style:
              const [
                'thin',
                'medium',
                'dashed',
                'dotted',
                'thick',
                'double',
                'hair',
                'mediumDashed',
                'dashDot',
                'mediumDashDot',
                'dashDotDot',
                'mediumDashDotDot',
                'slantDashDot',
              ].elementAtOrNull(style - 1) ??
              'thin',
          color: color(own) ?? '000000',
        ),
  };
}
