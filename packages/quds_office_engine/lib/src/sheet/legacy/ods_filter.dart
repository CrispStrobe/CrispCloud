import '../../xml/xml_node.dart';
import '../model/sml_analysis.dart';
import '../model/sml_workbook.dart';
import '../styles/sml_styles.dart';

const _table = 'urn:oasis:names:tc:opendocument:xmlns:table:1.0';

String? _attribute(XmlElement element, String name) =>
    element.getAttribute(name, namespaceUri: _table);

/// The filter that [element], a `table:filter` or null, puts on [range]. If it
/// combines columns in a way that lists of values cannot, the filter has none,
/// and the rows are only hidden.
SmlAutoFilter readOdsFilter(
  XmlElement? element,
  SmlWorksheet sheet,
  SmlRange range,
  SmlStyleSheet? styles,
) {
  final filter = SmlAutoFilter(range: range);
  if (element == null) return filter;
  final tests = <int, List<bool Function(String, String)>>{};

  /// The test of one column. Null if there are several, or if it is unknown.
  (int, bool Function(String, String))? read(XmlElement node) {
    if (node.localName == 'filter-condition') {
      final field = int.tryParse(_attribute(node, 'field-number') ?? '');
      final test = _condition(node);
      return field == null || field < 0 || test == null ? null : (field, test);
    }
    final parts = [
      for (final child in node.childElements)
        if (child.namespaceUri == _table) read(child),
    ];
    final first = parts.firstOrNull;
    if (first == null || parts.any((part) => part?.$1 != first.$1)) return null;
    final all = [for (final part in parts) part!.$2];
    return (
      first.$1,
      node.localName == 'filter-or'
          ? (raw, shown) => all.any((test) => test(raw, shown))
          : (raw, shown) => all.every((test) => test(raw, shown)),
    );
  }

  Iterable<XmlElement> each(XmlElement node) => node.childElements
      .where((child) => child.namespaceUri == _table)
      .expand(
        (child) => child.localName == 'filter-and' ? each(child) : [child],
      );
  for (final node in each(element)) {
    final part = read(node);
    if (part == null || part.$1 > range.maxCol - range.minCol) return filter;
    tests.putIfAbsent(part.$1, () => []).add(part.$2);
  }
  for (final MapEntry(key: field, value: checks) in tests.entries) {
    final hidden = <String>{};
    for (var row = range.minRow + 1; row <= range.maxRow; row++) {
      final cell = sheet.cellOrNull(SmlCellRef(range.minCol + field, row));
      final raw = SmlAutoFilter.valueOf(cell);
      if (hidden.contains(raw)) continue;
      final value = cell?.value;
      final shown = value is num
          ? styles?.format(value, cell!.styleIndex) ?? raw
          : raw;
      if (!checks.every((test) => test(raw, shown))) hidden.add(raw);
    }
    if (hidden.isNotEmpty) filter.hiddenValues[field] = hidden;
  }
  return filter;
}

/// Tests the value of a cell, and how it is shown. Null if it is unknown here.
bool Function(String raw, String shown)? _condition(XmlElement node) {
  final operator = _attribute(node, 'operator') ?? '=';
  final exact = _attribute(node, 'case-sensitive') == 'true';
  String fold(String text) => exact ? text : text.toLowerCase();
  final value = fold(_attribute(node, 'value') ?? '');
  final number = double.tryParse(value);
  bool Function(String, String) text(bool Function(String text) test) =>
      (raw, shown) => test(fold(raw)) || test(fold(shown));
  bool Function(String, String) not(bool Function(String text) test) {
    final is_ = text(test);
    return (raw, shown) => !is_(raw, shown);
  }

  bool Function(String, String) order(bool Function(int order) test) =>
      (raw, shown) {
        if (raw.isEmpty) return false;
        final own = double.tryParse(raw);
        return own != null && number != null
            ? test(own.compareTo(number))
            : (own == null) == (number == null) &&
                  test(fold(raw).compareTo(value));
      };
  final items = {
    for (final item in node.childElements)
      if (item.localName == 'filter-set-item' && item.namespaceUri == _table)
        fold(_attribute(item, 'value') ?? ''),
  };
  bool equal(String text) =>
      text == value ||
      number != null && double.tryParse(text) == number && text.isNotEmpty;
  return switch (operator) {
    '=' when items.isNotEmpty => text(items.contains),
    '=' => text(equal),
    '<>' || '!=' => not(equal),
    '<' => order((order) => order < 0),
    '<=' => order((order) => order <= 0),
    '>' => order((order) => order > 0),
    '>=' => order((order) => order >= 0),
    'empty' => (raw, _) => raw.isEmpty,
    '!empty' || 'not-empty' => (raw, _) => raw.isNotEmpty,
    'contains' => text((text) => text.contains(value)),
    '!contains' => not((text) => text.contains(value)),
    'begins' || 'begins-with' => text((text) => text.startsWith(value)),
    '!begins' => not((text) => text.startsWith(value)),
    'ends' || 'ends-with' => text((text) => text.endsWith(value)),
    '!ends' => not((text) => text.endsWith(value)),
    _ => null,
  };
}
