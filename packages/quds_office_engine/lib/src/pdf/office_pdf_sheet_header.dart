part of 'office_pdf_export.dart';

typedef _SheetPrintStyle = ({
  double size,
  String color,
  String? family,
  bool bold,
  bool italic,
});

typedef _SheetPrintRun = ({String text, _SheetPrintStyle style});

/// Interpret the text and font codes in one left, center, or right section.
List<List<_SheetPrintRun>> _sheetPrintLines(
  String template,
  _SheetPrintStyle initial, {
  required String sheetName,
  required String fileName,
  required String directory,
  required int page,
  required int pageCount,
  required DateTime printTime,
  required String locale,
  bool nativeStyleNames = false,
}) {
  final lines = <List<_SheetPrintRun>>[<_SheetPrintRun>[]];
  final text = StringBuffer();
  var style = initial;
  final explicitColor = RegExp(r'^[0-9a-fA-F]{6}$');
  void flush() {
    if (text.isEmpty) return;
    lines.last.add((text: text.toString(), style: style));
    text.clear();
  }

  void format({
    double? size,
    String? color,
    String? family,
    bool? bold,
    bool? italic,
  }) {
    flush();
    style = (
      size: size ?? style.size,
      color: color ?? style.color,
      family: family ?? style.family,
      bold: bold ?? style.bold,
      italic: italic ?? style.italic,
    );
  }

  var index = 0;
  while (index < template.length) {
    final ch = template[index++];
    if (ch == '\r') continue;
    if (ch == '\n') {
      flush();
      lines.add(<_SheetPrintRun>[]);
      continue;
    }
    if (ch != '&' || index == template.length) {
      text.write(ch);
      continue;
    }
    final code = template[index++];
    switch (code) {
      case '&':
        text.write('&');
      case 'A':
        text.write(sheetName);
      case 'F':
        text.write(fileName);
      case 'Z':
        text.write(directory);
      case 'P':
        text.write(page);
      case 'N':
        text.write(pageCount);
      case 'D':
        text.write(formatSpreadsheetShortDate(printTime, locale));
      case 'T':
        text.write('${_two(printTime.hour)}:${_two(printTime.minute)}');
      case '"':
        final end = template.indexOf('"', index);
        if (end < 0) {
          index = template.length;
          continue;
        }
        final value = template.substring(index, end);
        final comma = value.lastIndexOf(',');
        final family = comma < 0 ? value : value.substring(0, comma);
        final variant = comma < 0
            ? null
            : value.substring(comma + 1).toLowerCase();
        index = end + 1;
        format(
          family: family.isEmpty || family == '-' ? null : family,
          bold: variant == null
              ? null
              : variant.contains('bold') ||
                    (!nativeStyleNames &&
                        (variant.contains('fett') || variant.contains('gras'))),
          italic: variant == null
              ? null
              : variant.contains('italic') ||
                    (!nativeStyleNames &&
                        (variant.contains('kursiv') ||
                            variant.contains('italique'))),
        );
      case 'B':
        format(bold: !style.bold);
      case 'I':
        format(italic: !style.italic);
      case 'K':
        final end = math.min(index + 6, template.length);
        final value = template.substring(index, end);
        index = end;
        if (explicitColor.hasMatch(value)) format(color: value);
      default:
        // The remaining supported visual slot ('&G') is painted separately.
        if (_sheetPrintDigit(code.codeUnitAt(0))) {
          final start = index - 1;
          while (index < template.length &&
              _sheetPrintDigit(template.codeUnitAt(index))) {
            index++;
          }
          final points = int.tryParse(template.substring(start, index));
          if (points != null && points >= 1 && points <= 409) {
            format(size: points.toDouble());
          }
        }
    }
  }
  flush();
  return lines;
}

String _sheetPrintDirectory(String? directory) {
  if (directory == null || directory.isEmpty) return '';
  if (directory.endsWith('/') || directory.endsWith(r'\')) return directory;
  return directory + (directory.contains(r'\') ? r'\' : '/');
}

List<List<_SheetPrintRun>> _wrapSheetPrintLines(
  _PageSink sink,
  List<List<_SheetPrintRun>> lines,
  double width,
  double scale,
) {
  final wrapped = <List<_SheetPrintRun>>[];
  for (final line in lines) {
    if (line.isEmpty) {
      wrapped.add(line);
      continue;
    }
    final text = line.map((run) => run.text).join();
    final styles = _PageSink._sheetRunStyles([
      for (final run in line)
        (
          text: run.text,
          size: run.style.size * scale,
          family: run.style.family,
          bold: run.style.bold,
          italic: run.style.italic,
          color: run.style.color,
          underline: 'none',
          segmentedUnderline: false,
          baselineOffset: 0.0,
        ),
    ]);
    final pieces = sink._layoutLines(
      text,
      styles.first.size,
      maxWidth: width,
      runStyles: styles,
      nativeScale: scale,
      justify: false,
    );
    for (final piece in pieces) {
      var offset = 0;
      final runs = <_SheetPrintRun>[];
      for (final run in line) {
        final end = offset + run.text.length;
        final from = math.max(offset, piece.logicalStart);
        final to = math.min(end, piece.logicalEnd);
        if (from < to) {
          runs.add((
            text: run.text.substring(from - offset, to - offset),
            style: run.style,
          ));
        }
        offset = end;
      }
      wrapped.add(runs);
    }
  }
  return wrapped;
}

bool _sheetPrintDigit(int code) => code >= 0x30 && code <= 0x39;

String _two(int number) => number.toString().padLeft(2, '0');
