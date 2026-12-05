import '../cos/pdf_cos.dart';
import '../cos/pdf_store.dart';

/// Resolves an OCG or OCMD against current group states (ISO 32000-1 §8.11).
/// Missing and invalid optional-content objects fall back to visible content.
bool pdfOptionalContentVisible(
  PdfCosStore store,
  PdfCos? value,
  Map<int, bool> states,
) {
  if (value == null || states.isEmpty) return true;
  if (value is PdfCosRef) {
    final visible = states[value.id];
    if (visible != null) return visible;
  }
  final membership = store.asDict(value);
  if (membership == null ||
      pdfCosName(store.deref(membership['Type'])) != 'OCMD') {
    return true;
  }

  bool? state(PdfCos raw) => raw is PdfCosRef ? states[raw.id] : null;
  final expression = membership['VE'];
  if (expression != null) {
    var remaining = 4096;
    bool? evaluate(PdfCos value, int depth) {
      if (--remaining < 0 || depth > 32) return null;
      final directState = state(value);
      if (directState != null) return directState;
      final items = store.asArray(value)?.items;
      if (items == null || items.length < 2) return null;
      final operator = pdfCosName(store.deref(items.first));
      if (operator == 'Not') {
        if (items.length != 2) return null;
        final operand = evaluate(items[1], depth + 1);
        return operand == null ? null : !operand;
      }
      if (operator != 'And' && operator != 'Or') return null;
      var result = operator == 'And';
      for (var index = 1; index < items.length; index++) {
        final operand = evaluate(items[index], depth + 1);
        if (operand == null) return null;
        result = operator == 'And' ? result && operand : result || operand;
      }
      return result;
    }

    final visible = evaluate(expression, 0);
    if (visible != null) return visible;
  }

  final groups = membership['OCGs'];
  final groupList = store.asArray(groups)?.items ?? [?groups];
  if (groupList.isEmpty || groupList.length > 4096) return true;
  final visibility = groupList
      .map(state)
      .whereType<bool>()
      .toList(growable: false);
  if (visibility.isEmpty) return true;
  return switch (pdfCosName(store.deref(membership['P']))) {
    'AllOn' => visibility.every((visible) => visible),
    'AnyOff' => visibility.any((visible) => !visible),
    'AllOff' => visibility.every((visible) => !visible),
    'AnyOn' || null => visibility.any((visible) => visible),
    _ => true,
  };
}
