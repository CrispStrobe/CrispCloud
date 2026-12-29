// Bounded BIFF8 (Excel 97–2003 `.xls`) workbook reader.
//
// CrispCloud used to depend on the preview worker for `.xls`, which returns a
// rendered grid: values became strings and formulas, number formats and styles
// were lost. This reader produces the same workbook model as the OOXML path, so
// an imported `.xls` can be edited and saved as `.xlsx` without a conversion
// service.
//
// Scope: BIFF8 (`Workbook` stream) produced by Excel 97+ and LibreOffice.
// BIFF5/7 (`Book`) is rejected with a clear message; encrypted workbooks fail
// closed because the CFB stream is not readable without the key.

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../opc/ole/bounded_cfb_reader.dart';
import '../../opc/ole/cfbf_reader.dart';
import '../formula/formula_array_marks.dart';
import '../formula/formula_ast.dart' show FormulaErrorValue;
import '../formula/formula_eval.dart';
import '../model/sml_analysis.dart';
import '../model/sml_external_book.dart';
import '../model/sml_workbook.dart';
import '../serial/shape_anchor.dart';
import '../serial/sheet_drawing_io.dart';
import '../shared_strings.dart';
import '../styles/sml_styles.dart';
import 'biff_charts.dart';
import 'biff_drawings.dart';
import 'biff_formula.dart';
import 'biff_shapes.dart';
import 'biff_sheet_details.dart';

/// Thrown when a legacy workbook cannot be read safely.
class LegacySheetFormatException implements Exception {
  /// LegacySheetFormatException API.
  const LegacySheetFormatException(this.message);

  /// message API.
  final String message;

  @override
  String toString() => 'LegacySheetFormatException: $message';
}

/// Reads `.xls` (BIFF8) into [SmlWorkbook].
abstract final class LegacySheetReader {
  /// True when [bytes] start with the OLE/CFB signature.
  static bool isCompoundFile(Uint8List bytes) =>
      bytes.length >= 8 &&
      bytes[0] == 0xD0 &&
      bytes[1] == 0xCF &&
      bytes[2] == 0x11 &&
      bytes[3] == 0xE0 &&
      bytes[4] == 0xA1 &&
      bytes[5] == 0xB1 &&
      bytes[6] == 0x1A &&
      bytes[7] == 0xE1;

  /// Reads a BIFF8 workbook. Throws [LegacySheetFormatException] on malformed
  /// or unsupported input.
  static SmlWorkbook readBytes(Uint8List bytes) {
    if (!isCompoundFile(bytes)) {
      // Excel 2003 can save an HTML table with an .xls extension. That is not
      // BIFF, but it is a real workbook users expect to open.
      final text = _decodeText(bytes);
      if (_looksLikeHtml(text)) return LegacyHtmlSheetReader.read(text);
      throw const LegacySheetFormatException(
        'Not an OLE compound file or an Excel HTML workbook',
      );
    }
    final Uint8List? stream;
    try {
      final cfb = BoundedCfbReader(bytes);
      stream =
          cfb.readPath('Workbook') ??
          cfb.readPath('Book') ??
          cfb.readPath('workbook');
    } on FormatException catch (error) {
      throw LegacySheetFormatException(error.message);
    } on CfbfException catch (error) {
      throw LegacySheetFormatException('$error');
    }
    if (stream == null) {
      throw const LegacySheetFormatException(
        'No Workbook stream (encrypted or not a spreadsheet)',
      );
    }
    try {
      return _BiffWorkbookParser(stream).parse();
    } on FormatException catch (error) {
      throw LegacySheetFormatException(error.message);
    }
  }
}

String _decodeText(Uint8List bytes) {
  var start = 0;
  if (bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF) {
    start = 3;
  }
  return utf8.decode(bytes.sublist(start), allowMalformed: true);
}

bool _looksLikeHtml(String text) {
  final head = text.trimLeft().toLowerCase();
  return head.startsWith('<html') ||
      head.startsWith('<!doctype html') ||
      head.contains('<table');
}

/// Reads the HTML-table flavour of `.xls` (Excel 2003 "Save as Web Page").
abstract final class LegacyHtmlSheetReader {
  static SmlWorkbook read(String html) {
    // Sheet names live in an Office XML block that Excel wraps in a
    // downlevel-revealed conditional comment, so read them before stripping
    // comments.
    final names = RegExp(
      r'<[A-Za-z0-9]+:Name>(.*?)</[A-Za-z0-9]+:Name>',
      caseSensitive: false,
      dotAll: true,
    ).allMatches(html).map((match) => _text(match.group(1)!)).toList();
    final source = html.replaceAll(RegExp(r'<!--.*?-->', dotAll: true), '');
    final tables = RegExp(
      r'<table\b.*?</table>',
      caseSensitive: false,
      dotAll: true,
    ).allMatches(source).toList();
    if (tables.isEmpty) {
      throw const LegacySheetFormatException('HTML workbook has no tables');
    }
    final book = SmlWorkbook(sheets: <SmlWorksheet>[], styles: SmlStyleSheet());
    for (var index = 0; index < tables.length; index++) {
      final name = index < names.length && names[index].isNotEmpty
          ? names[index]
          : 'Sheet${index + 1}';
      final sheet = SmlWorksheet(name: name, sheetId: index + 1);
      var row = 0;
      final table = tables[index].group(0)!;
      final caption = RegExp(
        r'<caption\b[^>]*>(.*?)</caption>',
        caseSensitive: false,
        dotAll: true,
      ).firstMatch(table);
      var captionColumns = 0;
      if (caption != null) {
        final text = _text(caption.group(1)!);
        if (text.isNotEmpty) {
          sheet
              .cellA1('A1')
            ..value = text
            ..type = SmlCellType.string;
          row = 1;
        }
      }
      for (final rowMatch in RegExp(
        r'<tr\b.*?</tr>',
        caseSensitive: false,
        dotAll: true,
      ).allMatches(tables[index].group(0)!)) {
        var col = 0;
        for (final cellMatch in RegExp(
          r'<t[dh]\b([^>]*)>(.*?)</t[dh]>',
          caseSensitive: false,
          dotAll: true,
        ).allMatches(rowMatch.group(0)!)) {
          final attributes = cellMatch.group(1)!;
          final body = cellMatch.group(2)!;
          final rowspan = _span(attributes, 'rowspan');
          final colspan = _span(attributes, 'colspan');
          final isHeader = cellMatch
              .group(0)!
              .toLowerCase()
              .startsWith('<th');
          final numeric = RegExp(
            r'x:num\s*=\s*"([^"]*)"',
            caseSensitive: false,
          ).firstMatch(attributes);
          final raw = numeric?.group(1) ?? _text(body);
          final value = num.tryParse(raw.trim());
          final target = sheet.cell(SmlCellRef(col, row));
          if (value != null) {
            target
              ..value = value
              ..type = SmlCellType.number;
          } else if (raw.isNotEmpty) {
            target
              ..value = raw
              ..type = SmlCellType.string;
          }
          // Excel's HTML table import applies a 10 pt wrapped cell style;
          // header cells are bold and centred.
          target.fontSize = 10;
          target.wrapText = true;
          if (isHeader) {
            target
              ..fontBold = true
              ..horizontalAlign = SmlHAlign.center;
          }
          if (rowspan > 1 || colspan > 1) {
            sheet.merges.add(
              SmlMerge(
                c0: col,
                r0: row,
                c1: col + colspan - 1,
                r1: row + rowspan - 1,
              ),
            );
          }
          col += colspan;
          if (col > captionColumns) captionColumns = col;
        }
        row++;
      }
      if (caption != null && captionColumns > 1) {
        sheet.merges.add(
          SmlMerge(c0: 0, r0: 0, c1: captionColumns - 1, r1: 0),
        );
      }
      book.sheets.add(sheet);
    }
    return book;
  }

  static int _span(String attributes, String name) {
    final match = RegExp(
      '$name\\s*=\\s*"?(\\d+)',
      caseSensitive: false,
    ).firstMatch(attributes);
    final value = int.tryParse(match?.group(1) ?? '') ?? 1;
    return value < 1 ? 1 : value;
  }

  static String _text(String html) {
    final withoutTags = html.replaceAll(RegExp(r'<[^>]*>'), '');
    return withoutTags
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .trim();
  }
}

class _Record {
  _Record(this.id, this.offset, this.data);

  final int id;
  final int offset;
  final Uint8List data;
}

class _Reader {
  _Reader(this.data);

  final Uint8List data;
  int pos = 0;

  int get remaining => data.length - pos;
  bool get done => pos >= data.length;

  int u8() {
    if (pos + 1 > data.length) throw const FormatException('Truncated BIFF');
    return data[pos++];
  }

  int u16() {
    if (pos + 2 > data.length) throw const FormatException('Truncated BIFF');
    final value = data[pos] | (data[pos + 1] << 8);
    pos += 2;
    return value;
  }

  int u32() {
    if (pos + 4 > data.length) throw const FormatException('Truncated BIFF');
    final value =
        data[pos] |
        (data[pos + 1] << 8) |
        (data[pos + 2] << 16) |
        (data[pos + 3] << 24);
    pos += 4;
    return value;
  }

  double f64() {
    if (pos + 8 > data.length) throw const FormatException('Truncated BIFF');
    final value = ByteData.sublistView(data, pos, pos + 8).getFloat64(0, Endian.little);
    pos += 8;
    return value;
  }

  Uint8List take(int count) {
    if (count < 0 || pos + count > data.length) {
      throw const FormatException('Truncated BIFF');
    }
    final slice = Uint8List.sublistView(data, pos, pos + count);
    pos += count;
    return slice;
  }

  int get peek => pos < data.length ? data[pos] : 0;
}

class _BiffWorkbookParser {
  _BiffFont? _fontAt(int index) {
    // BIFF reserves font index 4 for a dummy/Normal face; real fonts from 5
    // onwards are stored one slot earlier than their XF index.
    if (index == 4) return _fonts.isNotEmpty ? _fonts.first : null;
    final adjusted = index >= 5 ? index - 1 : index;
    return adjusted >= 0 && adjusted < _fonts.length ? _fonts[adjusted] : null;
  }
  _BiffWorkbookParser(this.bytes);

  final Uint8List bytes;
  final Map<int, String> _formats = <int, String>{};
  final List<_BiffFont> _fonts = <_BiffFont>[];
  final List<_BiffXf> _xfs = <_BiffXf>[];
  final List<String> _strings = <String>[];
  final List<_BoundSheet> _sheets = <_BoundSheet>[];
  final List<_SupBook> _supBooks = <_SupBook>[];
  final List<_BiffName> _names = <_BiffName>[];
  final Map<int, String> _paletteOverride = <int, String>{};
  final List<({int supBook, int first, int last})> _externSheets =
      <({int supBook, int first, int last})>[];
  final BiffNames _formulaNames = BiffNames();
  bool _locksStructure = false;
  int? _activeSheet;
  bool _sawGlobals = false;
  bool _uses1904Dates = false;
  double? _defaultRowHeightPx;

  SmlWorkbook parse() {
    final records = _records(0, bytes.length);
    final fonts = <Uint8List>[];
    for (var recordIndex = 0; recordIndex < records.length; recordIndex++) {
      final record = records[recordIndex];
      switch (record.id) {
        case 0x0809: // BOF
          final bof = _Reader(record.data)..skip(2);
          final type = record.data.length >= 4 ? bof.u16() : 0x0005;
          if (type == 0x0005) _sawGlobals = true;
          if (type == 0x0010) {
            throw const LegacySheetFormatException(
              'Unexpected worksheet substream before globals',
            );
          }
        case 0x0022: // DATEMODE
          final reader = _Reader(record.data);
          if (reader.remaining >= 2) _uses1904Dates = reader.u16() == 1;
        case 0x0042: // CODEPAGE
          break;
        case 0x0225: // DEFAULTROWHEIGHT
          _defaultRowHeightPx = _readDefaultRowHeight(_Reader(record.data));
        case 0x0085: // BOUNDSHEET
          final reader = _Reader(record.data);
          final position = reader.u32();
          final hidden = reader.u8() & 0x03 != 0;
          reader.u8(); // sheet type
          final name = _shortString(reader);
          _sheets.add(_BoundSheet(name, position, hidden));
        case 0x0012: // PROTECT
          final reader = _Reader(record.data);
          if (reader.remaining >= 2) _locksStructure = reader.u16() == 1;
        case 0x003D: // WINDOW1
          if (record.data.length >= 12) {
            _activeSheet = (_Reader(record.data)..skip(10)).u16();
          }
        case 0x0018: // NAME
          if (_BiffName.read(_joined(records, recordIndex)) case final name?) {
            _names.add(name);
          }
        case 0x0023: // EXTERNNAME
          final reader = _Reader(record.data);
          if (_supBooks.isNotEmpty) {
            var name = '';
            if (reader.remaining > 8) name = _shortString(reader..skip(6));
            _supBooks.last.names.add(name);
          }
        case 0x00EB: // MSODRAWINGGROUP
          _drawingGroup.add(_joined(records, recordIndex));
        case 0x00FC: // SST
          _readSst(records, recordIndex);
        case 0x041E: // FORMAT
          final reader = _Reader(record.data);
          final id = reader.u16();
          _formats[id] = _unicodeString(reader);
        case 0x00E0: // XF
          _xfs.add(_BiffXf.parse(record.data));
        case 0x0092: // PALETTE
          final reader = _Reader(record.data);
          if (reader.remaining >= 2) {
            final count = reader.u16();
            for (var i = 0; i < count && reader.remaining >= 4; i++) {
              final r = reader.u8();
              final g = reader.u8();
              final b = reader.u8();
              reader.u8(); // reserved
              // Palette entries start at colour index 8.
              _paletteOverride[8 + i] =
                  '${r.toRadixString(16).padLeft(2, '0')}'
                  '${g.toRadixString(16).padLeft(2, '0')}'
                  '${b.toRadixString(16).padLeft(2, '0')}'
                      .toUpperCase();
            }
          }
        case 0x01AE: // SUPBOOK
          final reader = _Reader(record.data);
          if (reader.remaining >= 2) {
            final count = reader.u16();
            final kind = reader.remaining >= 2 ? reader.u16() : 0;
            final other = _SupBook(own: kind == 0x0401, addIn: kind == 0x3A01);
            _supBooks.add(other);
            if (!other.own && !other.addIn) {
              _readOtherFile(_joined(records, recordIndex), count, other);
            }
          }
        case 0x0059: // XCT
          final reader = _Reader(record.data);
          if (reader.remaining >= 4 && _supBooks.isNotEmpty) {
            _supBooks.last.tab = (reader..skip(2)).u16();
          }
        case 0x005A: // CRN
          if (_supBooks.lastOrNull case final other? when other.target != null) {
            _readOtherCells(_joined(records, recordIndex), other);
          }
        case 0x0017: // EXTERNSHEET
          final reader = _Reader(_joined(records, recordIndex));
          if (reader.remaining >= 2) {
            final count = reader.u16();
            for (var i = 0; i < count && reader.remaining >= 6; i++) {
              _externSheets.add((
                supBook: reader.u16(),
                first: reader.u16(),
                last: reader.u16(),
              ));
            }
          }
        case 0x0031: // FONT
          fonts.add(record.data);
        case 0x000A: // EOF
          break;
      }
    }
    // The colors that their numbers stand for come after the fonts.
    _fonts.addAll([
      for (final data in fonts) _BiffFont.parse(data, _paletteColor),
    ]);
    if (!_sawGlobals && _sheets.isEmpty) {
      throw const LegacySheetFormatException('Missing BIFF workbook globals');
    }
    if (_sheets.isEmpty) {
      throw const LegacySheetFormatException('Workbook has no worksheets');
    }
    // BIFF's first style XF defines the workbook's built-in Normal style.
    final normalFont = _xfs.isNotEmpty && _xfs.first.isStyle
        ? _fontAt(_xfs.first.fontIndex)
        : null;
    final book = SmlWorkbook(
      sheets: <SmlWorksheet>[],
      styles: SmlStyleSheet(
        normalFont: normalFont == null
            ? null
            : SmlNormalFont(
                family: normalFont.family,
                sizePoints: normalFont.size,
                bold: normalFont.bold,
                italic: normalFont.italic,
              ),
      ),
      uses1904Dates: _uses1904Dates,
    );
    for (final other in _supBooks) {
      if (other.target case final target?) {
        book.externalBooks.add(SmlExternalBook(target, sheets: other.sheets));
        other.number = book.externalBooks.length;
        other.values.forEach((cell, value) {
          final (tab, address) = cell;
          final sheet = other.sheets.elementAtOrNull(tab)?.toLowerCase();
          if (sheet == null) return;
          book.externalCellValues[(other.number, sheet, address)] = value;
        });
      }
    }
    _collectNames();
    final styles = book.styles!;
    final styleCache = <int, int>{};
    var sheetId = 0;
    for (final bound in _sheets) {
      sheetId++;
      final sheet = _parseSheet(bound, sheetId, styles, styleCache);
      book.sheets.add(sheet);
    }
    if (book.sheets.isEmpty) {
      throw const LegacySheetFormatException('Workbook has no readable sheets');
    }
    _defineNames(book);
    _addCharts(book);
    book.locksStructure = _locksStructure;
    final active = _activeSheet;
    if (active != null &&
        active < book.sheets.length &&
        !book.sheets[active].hidden) {
      book.importedActiveSheetIndex = active;
    }
    return book;
  }

  /// The data of the record at [index] with that of those that continue it.
  static Uint8List _joined(List<_Record> records, int index) {
    var end = index + 1;
    while (end < records.length && records[end].id == 0x003C) {
      end++;
    }
    if (end == index + 1) return records[index].data;
    return Uint8List.fromList([
      for (var i = index; i < end; i++) ...records[i].data,
    ]);
  }

  /// The place and the [count] sheets of another file whose cells are used.
  void _readOtherFile(Uint8List data, int count, _SupBook other) {
    try {
      final reader = _Reader(data)..skip(2);
      final target = _otherTarget(_unicodeString(reader));
      if (target == null) return;
      for (var i = 0; i < count && reader.remaining >= 3; i++) {
        other.sheets.add(_unicodeString(reader));
      }
      other.target = target;
    } on FormatException {
      // Its formulas keep their values.
    }
  }

  /// A path of BIFF, whose parts are divided by characters with a meaning, as
  /// a URL. Null for what is no file, such as the cells of other programs.
  static String? _otherTarget(String path) {
    if (path.trim().isEmpty) return null;
    final encoded = path.startsWith('\x01');
    if (!encoded && path.contains('\x03')) return null;
    final units = path.runes.skip(encoded ? 1 : 0).toList();
    final target = StringBuffer();
    final plain = StringBuffer();
    void close() {
      final text = '$plain';
      plain.clear();
      target.write(
        text.contains('://') ? Uri.encodeFull(text) : Uri.encodeComponent(text),
      );
    }

    for (var i = 0; i < units.length; i++) {
      final unit = units[i];
      if (unit > 8) {
        plain.writeCharCode(unit);
        continue;
      }
      close();
      switch (unit) {
        case 1 when i + 1 < units.length:
          final volume = String.fromCharCode(units[++i]);
          target.write(volume == '@' ? 'file://' : 'file:///$volume:/');
        case 2 || 3:
          target.write('/');
        case 4:
          target.write('../');
        case 5:
          // The length of a long name comes before it.
          i++;
      }
    }
    close();
    return target.isEmpty ? null : '$target';
  }

  /// The values that the file keeps of the cells in a row of another one.
  static void _readOtherCells(Uint8List data, _SupBook other) {
    try {
      final reader = _Reader(data);
      final last = reader.u8();
      final first = reader.u8();
      final row = reader.u16();
      for (var col = first; col <= last && reader.remaining > 0; col++) {
        final Object? value;
        switch (reader.u8()) {
          case 0x01:
            value = reader.f64();
          case 0x02:
            value = _unicodeString(reader);
          case 0x04:
            value = reader.u8() != 0;
            reader.skip(7);
          case 0x10:
            value = FormulaErrorValue(BiffFormula.errorText(reader.u8()));
            reader.skip(7);
          default:
            value = null;
            reader.skip(8);
        }
        if (value == null || value is double && !value.isFinite) continue;
        other.values[(other.tab, SmlCellRef(col, row).a1)] = value;
      }
    } on FormatException {
      // The rest of the row is not known.
    }
  }

  /// Makes the sheets and names known that formulas have by their numbers.
  void _collectNames() {
    for (final entry in _externSheets) {
      final own =
          entry.supBook < _supBooks.length && _supBooks[entry.supBook].own;
      String? name;
      if (own && entry.first == 0xFFFF) {
        name = BiffNames.deleted;
      } else if (own &&
          entry.first < _sheets.length &&
          entry.last < _sheets.length) {
        name = BiffNames.quoted(
          _sheets[entry.first].name,
          _sheets[entry.last].name,
        );
      } else if (_supBooks.elementAtOrNull(entry.supBook) case final other?
          when other.target != null &&
              entry.first == entry.last &&
              entry.first < other.sheets.length) {
        name = SmlExternalBook.reference(
          other.number,
          other.sheets[entry.first],
        );
      }
      _formulaNames.sheets.add(name);
    }
    _formulaNames.names.addAll(_names.map((name) => name.name));
    _formulaNames.external = (sheet, index) {
      if (sheet >= _externSheets.length) return null;
      final supBook = _externSheets[sheet].supBook;
      if (supBook >= _supBooks.length) return null;
      final book = _supBooks[supBook];
      final names = book.own ? _formulaNames.names : book.names;
      if (!book.own && !book.addIn || index < 1 || index > names.length) {
        return null;
      }
      return names[index - 1];
    };
  }

  /// Adds the names of the file, and what some of them say about its sheets.
  void _defineNames(SmlWorkbook book) {
    for (final name in _names) {
      if (name.name.startsWith('_xlfn.') || name.tokens.isEmpty) continue;
      final sheet = name.sheet == 0
          ? null
          : book.sheets.elementAtOrNull(name.sheet - 1);
      final formula = BiffFormula.decode(name.tokens, _formulaNames);
      if (formula == null || name.sheet > 0 && sheet == null) continue;
      final areas = [
        for (final part in _parts(formula))
          ?_area(part),
      ];
      switch (name.name) {
        case '_xlnm.Print_Area':
          sheet?.printArea = areas.firstOrNull?.range;
          continue;
        case '_xlnm.Print_Titles':
          for (final (sheet: _, :range) in areas) {
            if (range.maxCol >= 255) {
              sheet?.printTitleRows = SmlRange(
                SmlCellRef(0, range.minRow),
                SmlCellRef(0, range.maxRow),
              );
            } else {
              sheet?.printTitleCols = SmlRange(
                SmlCellRef(range.minCol, 0),
                SmlCellRef(range.maxCol, 0),
              );
            }
          }
          continue;
        case '_xlnm._FilterDatabase':
          if (sheet != null && _filtered.contains(name.sheet - 1)) {
            final range = areas.firstOrNull?.range;
            if (range != null) sheet.autoFilter = SmlAutoFilter(range: range);
          }
          continue;
      }
      if (name.name.startsWith('_xlnm.')) continue;
      final local = name.sheet > 0 ? name.sheet - 1 : null;
      final attributes = {if (name.hidden) 'hidden': '1'};
      final area = areas.length == 1 && !formula.contains(RegExp('[(,]'))
          ? areas.single
          : null;
      if (area != null && book.sheetByName(area.sheet) != null) {
        book.namedRanges.add(
          SmlNamedRange(
            name: name.name,
            sheetName: area.sheet,
            range: area.range,
            localSheetId: local,
            attributes: attributes,
          ),
        );
      } else {
        book.formulaNames.add(
          SmlFormulaName(
            name: name.name,
            formula: formula,
            localSheetId: local,
            attributes: attributes,
          ),
        );
      }
    }
  }

  final Set<int> _filtered = <int>{};

  final _charts =
      <({SmlWorksheet sheet, BiffChartPlace place, List<_Record> records})>[];

  /// Whether the records of a chart begin at [position].
  bool _isChart(int position) =>
      position >= 0 &&
      position + 8 <= bytes.length &&
      bytes[position] == 0x09 &&
      bytes[position + 1] == 0x08 &&
      bytes[position + 6] == 0x20 &&
      bytes[position + 7] == 0;

  final _shapes =
      <SmlWorksheet, List<({int drawings, int charts, String anchor})>>{};

  /// Puts the charts among the pictures, now that all cells are known, and then
  /// the shapes among both.
  void _addCharts(SmlWorkbook book) {
    final before = <SmlWorksheet, int>{};
    final shown = <SmlWorksheet, List<bool>>{};
    for (final (:sheet, :place, :records) in _charts) {
      final chart = BiffCharts.read(
        records.map((record) => (id: record.id, data: record.data)),
        book,
        _formulaNames,
        _paletteColor,
      );
      (shown[sheet] ??= []).add(chart != null);
      if (chart == null) continue;
      final drawing = SheetDrawingIo.addNativeChart(
        book,
        sheet,
        chart.xml,
        name: chart.title,
        col: place.col,
        row: place.row,
        offsetX: place.x,
        offsetY: place.y,
        width: place.width,
        height: place.height,
        endMarker: place.end,
        twoCellEditAs: place.moves,
      );
      final added = before[sheet] = (before[sheet] ?? 0) + 1;
      sheet.drawings
        ..removeLast()
        ..insert(place.at + added - 1, drawing);
    }
    for (final MapEntry(key: sheet, value: shapes) in _shapes.entries) {
      SheetDrawingIo.addShapes(book, sheet, [
        for (final (:drawings, :charts, :anchor) in shapes)
          (
            below:
                drawings +
                (shown[sheet] ?? const []).take(charts).where((it) => it).length,
            anchor: anchor,
          ),
      ], ShapeAnchor.namespaces);
    }
  }

  final BytesBuilder _drawingGroup = BytesBuilder(copy: false);
  late final BiffDrawings _drawings = BiffDrawings(_drawingGroup.takeBytes());

  /// The parts of [formula] between commas, without the braces around it.
  static Iterable<String> _parts(String formula) =>
      formula.replaceAll(RegExp(r'^\(|\)$'), '').split(',');

  static final _absolute = RegExp(
    r"^(?:('(?:[^']|'')+'|[^'!:]+)!)?"
    r'(?:\$([A-Z]+)\$([0-9]+)(?::\$([A-Z]+)\$([0-9]+))?'
    r'|\$([A-Z]+):\$([A-Z]+)|\$([0-9]+):\$([0-9]+))$',
  );

  /// The cells that [text] stands for, if it is nothing but those.
  static ({String sheet, SmlRange range})? _area(String text) {
    final match = _absolute.firstMatch(text);
    if (match == null) return null;
    final raw = match[1] ?? '';
    final sheet = raw.startsWith("'")
        ? raw.substring(1, raw.length - 1).replaceAll("''", "'")
        : raw;
    final SmlRange range;
    if (match[2] != null) {
      final first = SmlCellRef.parse('${match[2]}${match[3]}');
      range = SmlRange(
        first,
        match[4] == null
            ? first
            : SmlCellRef.parse('${match[4]}${match[5]}'),
      );
    } else if (match[6] != null) {
      range = SmlRange(
        SmlCellRef(SmlCellRef.parse('${match[6]}1').col, 0),
        SmlCellRef(SmlCellRef.parse('${match[7]}1').col, SmlWorksheet.excelRowCount - 1),
      );
    } else {
      range = SmlRange(
        SmlCellRef(0, int.parse(match[8]!) - 1),
        SmlCellRef(SmlWorksheet.excelColumnCount - 1, int.parse(match[9]!) - 1),
      );
    }
    return (sheet: sheet, range: range);
  }

  SmlWorksheet _parseSheet(
    _BoundSheet bound,
    int sheetId,
    SmlStyleSheet styles,
    Map<int, int> styleCache,
  ) {
    final sheet = SmlWorksheet(
      name: bound.name,
      sheetId: sheetId,
      hidden: bound.hidden,
    )
      ..importedDefaultRowHeightPx = _defaultRowHeightPx
      ..nativeStyles = styles;
    if (bound.position <= 0 || bound.position >= bytes.length) {
      return sheet;
    }
    final records = _records(bound.position, bytes.length);
    if (_isChart(bound.position)) {
      // A chart that takes a whole sheet lies on an empty one here.
      _charts.add((
        sheet: sheet,
        place: (
          object: 0,
          at: 0,
          col: 0,
          row: 0,
          x: 0,
          y: 0,
          width: 720,
          height: 450,
          end: null,
          moves: null,
        ),
        records: records,
      ));
      return sheet;
    }
    final hasPrinterSettings = records.any(
      (record) => record.id == 0x004d && record.data.length > 2,
    );
    SmlPageSetup printSetup() => sheet.pageSetup ??= SmlPageSetup(
      marginLeftIn: 0.75,
      marginRightIn: 0.75,
      marginTopIn: 1,
      marginBottomIn: 1,
      headerMarginIn: 0.5,
      footerMarginIn: 0.5,
    );
    var pendingRow = -1;
    var paneRow = 0;
    var paneCol = 0;
    var frozen = false;
    // Formulas that several cells share, by the first of these cells.
    final shared = <(int, int), Uint8List>{};
    final arrays = <(int, int), ({SmlRange range, String formula})>{};
    final members = <(SmlCell, (int, int))>[];
    (int, int)? group;
    final drawing = BytesBuilder(copy: false);
    final objects = <BiffObject>[];
    final charts = <int, List<_Record>>{};
    final details = BiffSheetDetails(
      sheet,
      (tokens, origin) =>
          BiffFormula.decode(tokens, _formulaNames, origin: origin),
      _paletteColor,
    );
    var pendingCol = -1;
    for (var index = 0; index < records.length; index++) {
      final record = records[index];
      final reader = _Reader(record.data);
      if (record.id == 0x003C) continue; // read with what it continues
      var next = index + 1;
      while (next < records.length && records[next].id == 0x003C) {
        next++;
      }
      details.read(record.id, record.data, [
        for (var i = index + 1; i < next; i++) records[i].data,
      ]);
      switch (record.id) {
        case 0x000A: // EOF
          if (frozen) {
            if (paneRow > 0) sheet.freezeRows = paneRow;
            if (paneCol > 0) sheet.freezeCols = paneCol;
          }
          for (final (cell, group) in members) {
            if (arrays[group] case final array?) {
              final start = array.range.start;
              if (cell.ref.row == start.row && cell.ref.col == start.col) {
                cell
                  ..formula = array.formula
                  ..spillRange = array.range;
              } else {
                cell.spillAnchor = start;
              }
              continue;
            }
            final tokens = shared[group];
            if (tokens == null) continue;
            _setFormula(
              cell,
              BiffFormula.decode(tokens, _formulaNames, origin: cell.ref),
            );
          }
          details.finish();
          if (drawing.isNotEmpty) {
            final shapes = <({int drawings, int charts, String anchor})>[];
            final places = _drawings.read(
              drawing.takeBytes(),
              sheet,
              charts: charts.keys.toSet(),
              objects: objects,
              color: _paletteColor,
              shapes: shapes,
            );
            if (shapes.isNotEmpty) _shapes[sheet] = shapes;
            for (final place in places) {
              _charts.add((
                sheet: sheet,
                place: place,
                records: charts[place.object]!,
              ));
            }
          }
          if (details.hasFilter) _filtered.add(sheetId - 1);
          return sheet;
        case 0x005D: // OBJ, which the records of a chart can follow
          final chart = record.offset + 4 + record.data.length;
          if (_isChart(chart)) charts[objects.length] = _records(chart, bytes.length);
          objects.add(BiffObject(record.data));
        case 0x01B6 when objects.isNotEmpty: // TXO, the text of an object
          objects.last.readText(record.data, [
            for (var i = index + 1; i < next; i++) records[i].data,
          ], _textFont);
        case 0x00EC: // MSODRAWING
          drawing.add(_joined(records, index));
        case 0x002A: // PrintRowCol
          if (reader.remaining >= 2) {
            printSetup().printHeadings = reader.u16() == 1;
          }
        case 0x002B: // PrintGrid
          if (reader.remaining >= 2) {
            printSetup().printGridlines = reader.u16() == 1;
          }
        case 0x0081: // WsBool
          if (reader.remaining >= 2) {
            printSetup().fitToPage = reader.u16() & 0x0100 != 0;
          }
        case 0x0083: // HCenter
          if (reader.remaining >= 2) {
            printSetup().centerHorizontally = reader.u16() == 1;
          }
        case 0x0084: // VCenter
          if (reader.remaining >= 2) {
            printSetup().centerVertically = reader.u16() == 1;
          }
        case 0x0026: // LeftMargin
        case 0x0027: // RightMargin
        case 0x0028: // TopMargin
        case 0x0029: // BottomMargin
          if (reader.remaining >= 8) {
            final margin = reader.f64();
            if (_validPrintMargin(margin)) {
              final setup = printSetup();
              switch (record.id) {
                case 0x0026:
                  setup.marginLeftIn = margin;
                case 0x0027:
                  setup.marginRightIn = margin;
                case 0x0028:
                  setup.marginTopIn = margin;
                case 0x0029:
                  setup.marginBottomIn = margin;
              }
            }
          }
        case 0x00A1: // Setup
          if (reader.remaining >= 34) {
            _readPrintSetup(
              reader,
              printSetup(),
              hasPrinterSettings: hasPrinterSettings,
            );
          }
        case 0x0200: // DIMENSIONS
          break;
        case 0x00FD: // LABELSST
          final row = reader.u16();
          final col = reader.u16();
          final xf = reader.u16();
          final index = reader.u32();
          _put(
            sheet,
            row,
            col,
            index >= 0 && index < _strings.length ? _strings[index] : '',
            xf,
            styles,
            styleCache,
          ).sourceRichString = _rich(index);
        case 0x0204: // LABEL
          final row = reader.u16();
          final col = reader.u16();
          final xf = reader.u16();
          _put(sheet, row, col, _unicodeString(reader), xf, styles, styleCache);
        case 0x0203: // NUMBER
          final row = reader.u16();
          final col = reader.u16();
          final xf = reader.u16();
          _put(sheet, row, col, reader.f64(), xf, styles, styleCache);
        case 0x027E: // RK
          final row = reader.u16();
          final col = reader.u16();
          final xf = reader.u16();
          _put(sheet, row, col, _rk(reader.u32()), xf, styles, styleCache);
        case 0x00BD: // MULRK
          final row = reader.u16();
          final first = reader.u16();
          // Layout is row, colFirst, (xf, rk)*, colLast — colLast is last.
          var col = first;
          while (reader.remaining > 2) {
            final xf = reader.u16();
            _put(sheet, row, col, _rk(reader.u32()), xf, styles, styleCache);
            col++;
          }
          if (reader.remaining >= 2) reader.u16(); // colLast
        case 0x0006: // FORMULA
          final row = reader.u16();
          final col = reader.u16();
          final xf = reader.u16();
          final result = reader.take(8);
          final marker = result[6] == 0xFF && result[7] == 0xFF;
          String? formula;
          group = null;
          // FORMULA: rw, col, ixfe, result(8), grbit(2), chn(4), cce(2), rgce.
          if (reader.remaining >= 8) {
            reader.u16(); // flags
            reader.u32(); // chn
            final cce = reader.u16();
            if (cce > 0 && reader.remaining >= cce) {
              final tokens = reader.take(cce);
              group = BiffFormula.groupOf(tokens);
              if (group == null) {
                formula = BiffFormula.decode(
                  tokens,
                  _formulaNames,
                  origin: SmlCellRef(col, row),
                  extra: reader.take(reader.remaining),
                );
              }
            }
          }
          Object? value;
          if (!marker) {
            value = ByteData.sublistView(result).getFloat64(0, Endian.little);
          } else {
            switch (result[0]) {
              case 0: // string result in the next STRING record
                pendingRow = row;
                pendingCol = col;
              case 1:
                value = result[2] != 0;
              case 2:
                value = BiffFormula.errorText(result[2]);
              default:
                value = null;
            }
          }
          final cell = _put(
            sheet,
            row,
            col,
            value,
            xf,
            styles,
            styleCache,
            overwrite: true,
          );
          if (group != null) members.add((cell, group));
          _setFormula(cell, formula);
        case 0x0207: // STRING (result of the preceding FORMULA)
          if (pendingRow >= 0) {
            final text = _unicodeString(reader);
            final cell = sheet.cell(SmlCellRef(pendingCol, pendingRow));
            cell.value = text;
            if (cell.formula == null) cell.type = SmlCellType.string;
            pendingRow = -1;
          }
        case 0x0205: // BOOLERR
          final row = reader.u16();
          final col = reader.u16();
          final xf = reader.u16();
          final value = reader.u8();
          final isError = reader.u8();
          _put(
            sheet,
            row,
            col,
            isError == 1 ? BiffFormula.errorText(value) : value != 0,
            xf,
            styles,
            styleCache,
          );
        case 0x0201: // BLANK
          final row = reader.u16();
          final col = reader.u16();
          final xf = reader.u16();
          _styleOnly(sheet, row, col, xf, styles, styleCache);
        case 0x00BE: // MULBLANK
          final row = reader.u16();
          final first = reader.u16();
          var col = first;
          while (reader.remaining > 2) {
            _styleOnly(sheet, row, col, reader.u16(), styles, styleCache);
            col++;
          }
          if (reader.remaining >= 2) reader.u16(); // colLast
        case 0x0208: // ROW
          final row = reader.u16();
          reader.u16(); // first column
          reader.u16(); // last column
          final height = reader.u16() / 20;
          if (reader.remaining >= 8) {
            reader.u32();
            // The look of cells that are not in the file.
            final own = reader.u16() & 0x80 != 0;
            final style = own
                ? _ownStyle(reader.u16() & 0x0FFF, styles, styleCache)
                : null;
            if (style != null) {
              sheet.row(row).nativeLayout = (
                styleIndex: style,
                customFormat: true,
                thickTop: false,
                thickBottom: false,
              );
            }
          }
          final px = SmlWorksheet.rowHeightFromExcel(height);
          final baseline = sheet.importedDefaultRowHeightPx;
          // ROW records are written for every used row; only non-default
          // heights are explicit formatting.
          if (height > 0 &&
              (baseline == null || (px - baseline).abs() > 0.01)) {
            sheet.rowHeights[row] = px;
          }
        case 0x0055: // DEFCOLWIDTH, in Normal-style characters
          if (reader.remaining >= 2) {
            final width = reader.u16();
            if (width <= 255) {
              sheet.importDefaultColumnWidth(baseCharacters: width);
            }
          }
        case 0x007D: // COLINFO
          final first = reader.u16();
          final last = reader.u16();
          final width = reader.u16() / 256.0;
          final xf = reader.u16();
          reader.u16(); // flags
          // A record spanning dozens of columns is the sheet default, not an
          // explicit width for each column in the span.
          final broad = (last - first) >= 32;
          if (width > 0 && broad) {
            sheet.importDefaultColumnWidth(excelWidth: width);
          }
          if (width > 0 && !broad) {
            for (var col = first; col <= last && col < 1024; col++) {
              sheet.importColumnWidth(col, width);
            }
          }
          if (_ownStyle(xf, styles, styleCache) case final style?) {
            for (var col = first; col <= last && col < 256; col++) {
              (sheet.columnProperties[col] ??= {})['style'] = '$style';
            }
          }
        case 0x04BC: // SHRFMLA, after the first formula of its cells
          if (group != null && reader.remaining >= 10) {
            reader.skip(8);
            final cce = reader.u16();
            if (reader.remaining >= cce) shared[group] = reader.take(cce);
          }
        case 0x0221: // ARRAY, after the formula of its first cell
          if (group != null && reader.remaining >= 14) {
            final top = reader.u16();
            final bottom = reader.u16();
            final left = reader.u8();
            final right = reader.u8();
            reader.skip(6);
            final cce = reader.u16();
            if (reader.remaining < cce) break;
            final formula = BiffFormula.decode(
              reader.take(cce),
              _formulaNames,
              origin: SmlCellRef(left, top),
              extra: reader.take(reader.remaining),
            );
            if (formula != null) {
              arrays[group] = (
                range: SmlRange(
                  SmlCellRef(left, top),
                  SmlCellRef(right, bottom),
                ),
                formula: formula,
              );
            }
          }
        case 0x00E5: // MERGEDCELLS
          final count = reader.u16();
          for (var i = 0; i < count && reader.remaining >= 8; i++) {
            final rowFirst = reader.u16();
            final rowLast = reader.u16();
            final colFirst = reader.u16();
            final colLast = reader.u16();
            sheet.merges.add(
              SmlMerge(c0: colFirst, r0: rowFirst, c1: colLast, r1: rowLast),
            );
          }
        case 0x0041: // PANE
          reader.u16(); // x split
          reader.u16(); // y split
          paneRow = reader.u16();
          paneCol = reader.u16();
        case 0x023E: // WINDOW2
          // Bit 2 selects a frozen pane; otherwise this is a movable split.
          final options = reader.u16();
          frozen = (options & 0x0004) != 0;
        case 0x0225: // DEFAULTROWHEIGHT inside the worksheet substream
          sheet.importedDefaultRowHeightPx =
              _readDefaultRowHeight(reader) ?? _defaultRowHeightPx;
      }
    }
    return sheet;
  }

  static void _setFormula(SmlCell cell, String? formula) {
    if (formula == null) return;
    cell
      ..formula = formula
      ..type =
          cell.value is String && FormulaEvaluator.hasErrorSpelling(cell.value)
          ? SmlCellType.error
          : SmlCellType.formula;
    if (mayTakeOneValue(formula)) {
      cell.arrayMode = (formula: formula, scalar: true);
    }
  }

  static double? _readDefaultRowHeight(_Reader reader) {
    if (reader.remaining < 4) return null;
    reader.u16(); // flags
    final pixels = SmlWorksheet.rowHeightFromExcel(reader.u16() / 20);
    return pixels > 0 && pixels <= SmlWorksheet.maxRowHeightPx ? pixels : null;
  }

  static bool _validPrintMargin(double margin) => margin >= 0 && margin < 49;

  static void _readPrintSetup(
    _Reader reader,
    SmlPageSetup setup, {
    required bool hasPrinterSettings,
  }) {
    final paper = reader.u16();
    final scale = reader.u16();
    final firstPage = reader.u16().toSigned(16);
    final fitWidth = reader.u16();
    final fitHeight = reader.u16();
    final flags = reader.u16();
    reader.skip(4); // horizontal and vertical print resolution
    final header = reader.f64();
    final footer = reader.f64();

    // fNoPls marks printer-specific fields as undefined.
    if (flags & 0x0004 == 0) {
      // A custom size needs the printer data to identify its dimensions.
      // When those data are absent, retain the PDF renderer's A4 fallback
      // in the saved XLSX too.
      if (paper <= 118 && (paper != 0 || hasPrinterSettings)) {
        setup.setExcelPaperSize(paper);
      }
      if (scale >= 10 && scale <= 400) setup.scale = scale;
      setup.orientation = flags & 0x0042 == 0
          ? SmlPageOrientation.landscape
          : SmlPageOrientation.portrait;
    }
    if (fitWidth <= 32767) setup.fitToWidth = fitWidth;
    if (fitHeight <= 32767) setup.fitToHeight = fitHeight;
    setup.printAcrossThenDown = flags & 0x0001 != 0;
    setup.blackAndWhite = flags & 0x0008 != 0;
    setup.draft = flags & 0x0010 != 0;
    setup.useFirstPageNumber = flags & 0x0080 != 0;
    setup.firstPageNumber = setup.useFirstPageNumber ? firstPage : null;
    if (_validPrintMargin(header)) setup.headerMarginIn = header;
    if (_validPrintMargin(footer)) setup.footerMarginIn = footer;
  }

  SmlCell _put(
    SmlWorksheet sheet,
    int row,
    int col,
    Object? value,
    int xfIndex,
    SmlStyleSheet styles,
    Map<int, int> styleCache, {
    bool overwrite = false,
  }) {
    final cell = sheet.cell(SmlCellRef(col, row));
    if (!overwrite && cell.hasContent && cell.value != null) {
      // Later records win in BIFF; keep the last value.
    }
    if (value != null) {
      cell.value = value;
      cell.type = value is bool
          ? SmlCellType.boolean
          : value is num
          ? SmlCellType.number
          : SmlCellType.string;
    }
    _applyStyle(cell, xfIndex, styles, styleCache);
    return cell;
  }

  void _styleOnly(
    SmlWorksheet sheet,
    int row,
    int col,
    int xfIndex,
    SmlStyleSheet styles,
    Map<int, int> styleCache,
  ) {
    final cell = sheet.cell(SmlCellRef(col, row));
    _applyStyle(cell, xfIndex, styles, styleCache);
  }

  /// The look of a whole row or column, unless it is that of the workbook.
  int? _ownStyle(int xfIndex, SmlStyleSheet styles, Map<int, int> styleCache) {
    const normal = 15;
    if (xfIndex == normal || math.max(xfIndex, normal) >= _xfs.length) {
      return null;
    }
    final style = _styleIndex(xfIndex, styles, styleCache);
    return style == _styleIndex(normal, styles, styleCache) ? null : style;
  }

  int _styleIndex(
    int xfIndex,
    SmlStyleSheet styles,
    Map<int, int> styleCache,
  ) => styleCache.putIfAbsent(xfIndex, () {
    final xf = _xfs[xfIndex];
    final font = _fontAt(xf.fontIndex);
    final code = _formatCode(xf.formatIndex);
    final fill = _fillRgb(xf);
    final align = _align(xf);
    final look = xf.look;
    final base = styles.xfFor(
      align: align,
      fillRgb: fill,
      fillColorExplicit: fill.isNotEmpty,
      fontRgb: font?.color ?? '',
      fontColorExplicit: (font?.color ?? '').isNotEmpty,
      bold: font?.bold ?? false,
      size: font?.size ?? 11,
      fontFamily: font?.family ?? 'Calibri',
      numFmtCode: code,
      wrapText: look.wrap,
      italic: font?.italic ?? false,
    );
    return styles.xfWithDecorations(
      base,
      borders: look.borders(_paletteColor),
      vertical: look.vertical,
      underline: font?.underline ?? '',
      strike: font?.strike ?? false,
      rotation: look.rotation,
      indent: look.indent,
      locked: look.locked,
    );
  });

  void _applyStyle(
    SmlCell cell,
    int xfIndex,
    SmlStyleSheet styles,
    Map<int, int> styleCache,
  ) {
    if (xfIndex < 0 || xfIndex >= _xfs.length) return;
    cell.styleIndex = _styleIndex(xfIndex, styles, styleCache);
    cell.hasExplicitStyleIndex = true;
    final xf = _xfs[xfIndex];
    final font = _fontAt(xf.fontIndex);
    if (font != null) {
      cell.fontBold = font.bold;
      if (font.italic) cell.fontItalic = true;
      cell.fontSize = font.size;
      cell.fontFamily = font.family;
      if (font.color.isNotEmpty) {
        cell.fontRgb = font.color;
        cell.hasExplicitFontColorEdit = true;
      }
    }
    final fill = _fillRgb(xf);
    if (fill.isNotEmpty) cell.fillRgb = fill;
    cell
      ..horizontalAlign = _align(xf)
      ..wrapText = xf.look.wrap
      ..locked = xf.look.locked;
  }

  /// The parts of the text with this number that have fonts of their own.
  BiffTextFont? _textFont(int number) => _fontAt(number)?.ofText;

  SmlRichString? _rich(int index) {
    final runs = _runs[index];
    if (runs == null) return null;
    return _richStrings.putIfAbsent(index, () {
      final text = _strings[index];
      final parts = <SmlRichStringPart>[];
      var start = 0;
      _BiffFont? font;
      for (final (place, number) in [...runs, (text.length, -1)]) {
        final end = place.clamp(start, text.length);
        if (end > start) {
          parts.add((
            text: text.substring(start, end),
            font: font?.ofText,
          ));
        }
        start = end;
        if (number >= 0) font = _fontAt(number);
      }
      return parts.every((part) => part.font == null)
          ? null
          : SmlRichString.of(parts);
    });
  }

  final Map<int, List<(int, int)>> _runs = <int, List<(int, int)>>{};
  final Map<int, SmlRichString?> _richStrings = <int, SmlRichString?>{};

  String? _paletteColor(int index) {
    final override = _paletteOverride[index];
    if (override != null) return override;
    return index >= 0 && index < _palette.length ? _palette[index] : null;
  }

  String _formatCode(int index) {
    if (_formats.containsKey(index)) return _formats[index]!;
    return _builtInFormats[index] ?? 'General';
  }

  String _fillRgb(_BiffXf xf) {
    if (xf.fillPattern == 0) return '';
    return _paletteColor(xf.fillForeground & 0x7F) ?? '';
  }

  SmlHAlign _align(_BiffXf xf) => switch (xf.horizontal) {
    1 => SmlHAlign.left,
    2 => SmlHAlign.center,
    3 => SmlHAlign.right,
    4 => SmlHAlign.left, // fill
    5 => SmlHAlign.general, // justify
    6 => SmlHAlign.center, // center across selection
    _ => SmlHAlign.general,
  };

  void _readSst(List<_Record> records, int index) {
    final segments = <Uint8List>[records[index].data];
    for (var i = index + 1; i < records.length; i++) {
      if (records[i].id != 0x003C) break; // CONTINUE
      segments.add(records[i].data);
    }
    final reader = _SstReader(segments);
    try {
      reader.u32(); // total refs
      final unique = reader.u32();
      for (var i = 0; i < unique; i++) {
        final (text, runs) = reader.string();
        _strings.add(text);
        if (runs.isNotEmpty) _runs[i] = runs;
      }
    } on FormatException {
      // Keep the strings decoded so far; LABEL records still carry text.
    }
  }

  List<_Record> _records(int start, int limit) {
    final out = <_Record>[];
    var pos = start;
    var depth = 0;
    while (pos + 4 <= limit) {
      final id = bytes[pos] | (bytes[pos + 1] << 8);
      final length = bytes[pos + 2] | (bytes[pos + 3] << 8);
      if (pos + 4 + length > limit) break;
      // Charts have records of their own within those of the sheet.
      if (id == 0x0809) depth++;
      if (depth <= 1) {
        out.add(
          _Record(id, pos, Uint8List.sublistView(bytes, pos + 4, pos + 4 + length)),
        );
      }
      pos += 4 + length;
      if (id == 0x000A && --depth <= 0 && out.length > 1) break; // EOF
    }
    return out;
  }

  static double _rk(int rk) {
    final int value = rk & 0xFFFFFFFF;
    double number;
    if ((value & 0x02) != 0) {
      number = ((value & 0xFFFFFFFC).toSigned(32) >> 2).toDouble();
    } else {
      final bytes = ByteData(8);
      bytes.setUint32(4, value & 0xFFFFFFFC, Endian.little);
      number = bytes.getFloat64(0, Endian.little);
    }
    if ((value & 0x01) != 0) number /= 100;
    return number;
  }

  static String _shortString(_Reader reader) {
    final count = reader.u8();
    final flags = reader.u8();
    return _chars(reader, count, (flags & 0x01) != 0);
  }

  static String _unicodeString(_Reader reader) {
    final count = reader.u16();
    final flags = reader.u8();
    final high = (flags & 0x01) != 0;
    final rich = (flags & 0x08) != 0;
    final ext = (flags & 0x04) != 0;
    final runs = rich ? reader.u16() : 0;
    final extLength = ext ? reader.u32() : 0;
    final text = _chars(reader, count, high);
    if (runs > 0) reader.skip(runs * 4);
    if (extLength > 0) reader.skip(extLength);
    return text;
  }

  static String _chars(_Reader reader, int count, bool high) {
    if (high) {
      final units = List<int>.generate(count, (_) => reader.u16());
      return String.fromCharCodes(units);
    }
    final bytes = reader.take(count);
    return String.fromCharCodes(bytes);
  }
}

extension on _Reader {
  void skip(int count) {
    if (count < 0 || pos + count > data.length) {
      throw const FormatException('Truncated BIFF');
    }
    pos += count;
  }
}

/// This workbook, another one, or the functions of add-ins.
class _SupBook {
  _SupBook({required this.own, required this.addIn});

  final bool own;
  final bool addIn;
  final List<String> names = <String>[];

  /// The other file that this is, its number in formulas, its sheets, and the
  /// values of its cells by the numbers of their sheets.
  String? target;
  int number = 0;
  final sheets = <String>[];
  final values = <(int, String), Object>{};

  /// The sheet whose cells come next.
  int tab = 0;
}

/// A name with its formula, and the number of the sheet that it is for.
class _BiffName {
  _BiffName(this.name, this.sheet, this.tokens, {required this.hidden});

  final String name;
  final int sheet;
  final Uint8List tokens;
  final bool hidden;

  static const _builtIn = <int, String>{
    0x06: 'Print_Area',
    0x07: 'Print_Titles',
    0x0D: '_FilterDatabase',
  };

  static _BiffName? read(Uint8List data) {
    try {
      final bytes = BiffBytes(data);
      final flags = bytes.u16();
      bytes.u8(); // key
      final length = bytes.u8();
      final size = bytes.u16();
      bytes.u16(); // reserved
      final sheet = bytes.u16();
      bytes.take(4); // lengths of texts that Excel no longer has
      var name = bytes.text(length);
      if (flags & 0x20 != 0) {
        final code = name.codeUnitAt(0);
        name = '_xlnm.${_builtIn[code] ?? 'Builtin$code'}';
      }
      return _BiffName(
        name,
        sheet,
        // Macros have names, too, that are of no use here.
        flags & 0x0E != 0 ? Uint8List(0) : bytes.take(size),
        hidden: flags & 1 != 0,
      );
    } on FormatException {
      // Formulas count the names, so that there has to be one.
      return _BiffName('#NAME?', 0, Uint8List(0), hidden: true);
    } on RangeError {
      return _BiffName('#NAME?', 0, Uint8List(0), hidden: true);
    }
  }
}

class _BoundSheet {
  _BoundSheet(this.name, this.position, this.hidden);
  final bool hidden;
  final String name;
  final int position;
}

class _BiffFont {
  _BiffFont({
    required this.size,
    required this.bold,
    required this.color,
    required this.family,
    required this.italic,
    required this.underline,
    required this.strike,
    required this.position,
  });

  final double size;
  final bool bold;
  final bool italic;
  final String underline;
  final bool strike;
  final String color;
  final String family;
  final SmlRunVerticalPosition position;

  BiffTextFont get ofText => (
    family: family,
    size: size,
    bold: bold,
    italic: italic,
    strike: strike,
    underline: underline,
    rgb: color,
    position: position,
  );

  static _BiffFont parse(
    Uint8List data,
    String? Function(int) paletteColor,
  ) {
    final reader = _Reader(data);
    final height = reader.u16();
    final attributes = reader.u16();
    final colorIndex = reader.u16();
    final weight = reader.u16();
    final escapement = reader.u16();
    final underline = reader.u8();
    reader.u8(); // family
    reader.u8(); // charset
    reader.u8(); // reserved
    final nameLength = reader.u8();
    final flags = reader.u8();
    final name = _BiffWorkbookParser._chars(
      reader,
      nameLength,
      (flags & 0x01) != 0,
    );
    final rgb = paletteColor(colorIndex);
    return _BiffFont(
      size: height / 20,
      bold: (weight >= 700) || (attributes & 0x01) != 0,
      italic: (attributes & 0x02) != 0,
      underline: switch (underline) {
        0x01 => 'single',
        0x02 => 'double',
        0x21 => 'singleAccounting',
        0x22 => 'doubleAccounting',
        _ => '',
      },
      strike: (attributes & 0x08) != 0,
      color: rgb ?? '',
      family: name.isEmpty ? 'Calibri' : name,
      position: switch (escapement) {
        1 => SmlRunVerticalPosition.superscript,
        2 => SmlRunVerticalPosition.subscript,
        _ => SmlRunVerticalPosition.baseline,
      },
    );
  }
}

class _BiffXf {
  _BiffXf({
    required this.fontIndex,
    required this.formatIndex,
    required this.horizontal,
    required this.isStyle,
    required this.fillPattern,
    required this.fillForeground,
    required this.look,
  });

  final int fontIndex;
  final int formatIndex;
  final int horizontal;
  final bool isStyle;
  final int fillPattern;
  final int fillForeground;
  final BiffCellLook look;

  static _BiffXf parse(Uint8List data) {
    final reader = _Reader(data);
    final fontIndex = reader.u16();
    final formatIndex = reader.u16();
    final flags = reader.u16();
    final alignment = reader.u8();
    reader.u8(); // rotation
    reader.u8(); // indent
    reader.u8(); // shrink/merge/reading order
    reader.skip(4); // border line styles (10-13)
    // BIFF8 packs the fill into brdbkg2 (bits 26-31 = pattern) and brdbkg3
    // (bits 0-6 = foreground colour index, 7-13 = background).
    final int brdbkg2 = reader.remaining >= 6 ? reader.u32() : 0;
    final int brdbkg3 = reader.remaining >= 2 ? reader.u16() : 0;
    return _BiffXf(
      fontIndex: fontIndex,
      formatIndex: formatIndex,
      horizontal: alignment & 0x07,
      isStyle: (flags & 0x0004) != 0,
      fillPattern: (brdbkg2 >> 26) & 0x3F,
      fillForeground: brdbkg3 & 0x007F,
      look: BiffCellLook.read(data),
    );
  }
}

/// SST reader that follows strings across CONTINUE records.
class _SstReader {
  _SstReader(this.segments) : _reader = _Reader(segments.first);

  final List<Uint8List> segments;
  _Reader _reader;
  int _segment = 0;

  int u8() => _reader.u8();
  int u16() => _reader.u16();
  int u32() => _reader.u32();

  bool _advance() {
    if (_segment + 1 >= segments.length) return false;
    _segment++;
    _reader = _Reader(segments[_segment]);
    return true;
  }

  int _byteAcross() {
    while (_reader.done) {
      if (!_advance()) throw const FormatException('Truncated SST');
    }
    return _reader.u8();
  }

  int _u16Across() => _byteAcross() | (_byteAcross() << 8);

  /// A text, and the numbers of the fonts from places in it on.
  (String, List<(int, int)>) string() {
    final count = _u16Across();
    final flags = _byteAcross();
    final high = (flags & 0x01) != 0;
    final rich = (flags & 0x08) != 0;
    final ext = (flags & 0x04) != 0;
    final runs = rich ? _u16Across() : 0;
    final extLength = ext ? _u32Across() : 0;
    final codes = <int>[];
    var wide = high;
    while (codes.length < count) {
      if (_reader.done) {
        if (!_advance()) throw const FormatException('Truncated SST string');
        // The rest of a split string says again how wide its letters are.
        wide = _reader.u8() & 0x01 != 0;
        continue;
      }
      codes.add(wide ? _reader.u16() : _reader.u8());
    }
    final fonts = [
      for (var i = 0; i < runs; i++) (_u16Across(), _u16Across()),
    ];
    for (var i = 0; i < extLength; i++) {
      _byteAcross();
    }
    return (String.fromCharCodes(codes), fonts);
  }

  int _u32Across() {
    final a = _byteAcross();
    final b = _byteAcross();
    final c = _byteAcross();
    final d = _byteAcross();
    return a | (b << 8) | (c << 16) | (d << 24);
  }
}

/// Paletted BIFF8 colours (index 8 = black … index 63).
const List<String?> _palette = <String?>[
  null, null, null, null, null, null, null, null,
  '000000', 'FFFFFF', 'FF0000', '00FF00', '0000FF', 'FFFF00', 'FF00FF', '00FFFF',
  '800000', '008000', '000080', '808000', '800080', '008080', 'C0C0C0', '808080',
  '9999FF', '993366', 'FFFFCC', 'CCFFFF', '660066', 'FF8080', '0066CC', 'CCCCFF',
  '000080', 'FF00FF', 'FFFF00', '00FFFF', '800080', '800000', '008080', '0000FF',
  '00CCFF', 'CCFFFF', 'CCFFCC', 'FFFF99', '99CCFF', 'FF99CC', 'CC99FF', 'FFCC99',
  '3366FF', '33CCCC', '99CC00', 'FFCC00', 'FF9900', 'FF6600', '666699', '969696',
  '003366', '339966', '003300', '333300', '993300', '993366', '333399', '333333',
];

/// Built-in `.xls` number formats (ECMA-376 §18.8.30 ids).
const Map<int, String> _builtInFormats = <int, String>{
  0: 'General',
  1: '0',
  2: '0.00',
  3: '#,##0',
  4: '#,##0.00',
  9: '0%',
  10: '0.00%',
  11: '0.00E+00',
  12: '# ?/?',
  13: '# ??/??',
  14: 'mm-dd-yy',
  15: 'd-mmm-yy',
  16: 'd-mmm',
  17: 'mmm-yy',
  18: 'h:mm AM/PM',
  19: 'h:mm:ss AM/PM',
  20: 'h:mm',
  21: 'h:mm:ss',
  22: 'm/d/yy h:mm',
  37: '#,##0 ;(#,##0)',
  38: '#,##0 ;[Red](#,##0)',
  39: '#,##0.00;(#,##0.00)',
  40: '#,##0.00;[Red](#,##0.00)',
  45: 'mm:ss',
  46: '[h]:mm:ss',
  47: 'mmss.0',
  48: '##0.0E+0',
  49: '@',
};
