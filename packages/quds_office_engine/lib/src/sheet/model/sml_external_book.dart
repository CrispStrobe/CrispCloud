/// Another file whose cells formulas use. The first one of a workbook is `[1]`
/// in them, as in `[1]Prices!A1`. It is never opened: only the values that the
/// workbook itself keeps of it are used.
class SmlExternalBook {
  /// A file at [target], with the [sheets] that are known.
  SmlExternalBook(this.target, {Iterable<String> sheets = const []})
    : sheets = [...sheets];

  /// Where the file is, as a URL or a path from that of the workbook. Empty if
  /// this is not known.
  final String target;

  /// The names of its sheets.
  final List<String> sheets;

  /// [target] with a whole address, as ODS files need it. The path from the
  /// workbook stands beside it there, in the place of the cells.
  String get address => target.isEmpty || target.contains(':')
      ? target
      : 'file:///${target.replaceFirst(RegExp(r'^(?:\.{0,2}/)+'), '')}';

  static final _plain = RegExp(r'^[A-Za-z_][A-Za-z0-9_.]*$');

  /// How formulas write [sheet] of the file with [number] before the
  /// exclamation mark.
  static String reference(int number, String sheet) => _plain.hasMatch(sheet)
      ? '[$number]$sheet'
      : "'[$number]${sheet.replaceAll("'", "''")}'";
}
