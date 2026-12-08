/// A visible occurrence of an AcroForm field.
class PdfFormWidget {
  const PdfFormWidget({
    required this.pageIndex,
    required this.objectId,
    this.onStates = const [],
  });

  /// Physical page index, zero based.
  final int pageIndex;

  /// Indirect annotation number, when present.
  final int? objectId;

  /// Button appearance names other than Off.
  final List<String> onStates;
}

/// AcroForm field (ISO 32000-1 §12.7).
class PdfFormField {
  /// PdfFormField API.
  PdfFormField({
    required this.name,
    required this.type,
    String value = '',
    this.defaultValue,
    this.label = '',
    this.exportValue = '',
    this.options = const <String>[],
    List<String>? optionValues,
    this.fieldFlags = 0,
    this.widgets = const <PdfFormWidget>[],
    this.hasActions = false,
    this.maxLength,
    this.multiline = false,
    this.readOnly = false,
    this.pageIndex = 0,
    this.objectId,
  }) : value = value,
       originalValue = value,
       optionValues = optionValues ?? options;

  /// Fully qualified field name.
  final String name;

  /// `Tx`, `Btn`, `Ch`, or `Sig`.
  final String type;

  /// value API.
  String value;

  /// Inherited author-supplied reset value, when present.
  final String? defaultValue;

  /// Alternate user-facing field name.
  final String label;

  /// Reset target for fields supported by the passive editor.
  String? get resetValue {
    final target = defaultValue ?? (type == 'Btn' ? 'Off' : '');
    return acceptsValue(target) ? target : null;
  }

  /// exportValue API.
  String exportValue;

  /// options API.
  final List<String> options;

  /// Stored choice values in the same order as the display labels.
  final List<String> optionValues;

  /// The PDF field flags, after inheritance.
  final int fieldFlags;

  /// Widgets displayed on retained pages.
  final List<PdfFormWidget> widgets;

  /// Whether this field or one of its widgets requires PDF actions.
  final bool hasActions;

  /// Maximum text field length when specified by the source.
  final int? maxLength;

  /// Effective field value at load time.
  final String originalValue;

  bool get isDirty => value != originalValue;

  bool get isRequired => fieldFlags & 2 != 0;
  bool get isPassword => type == 'Tx' && fieldFlags & (1 << 13) != 0;
  bool get isRadio => type == 'Btn' && fieldFlags & (1 << 15) != 0;
  bool get isPushButton => type == 'Btn' && fieldFlags & (1 << 16) != 0;
  bool get isCombo => type == 'Ch' && fieldFlags & (1 << 17) != 0;
  bool get allowsCustomChoice => isCombo && fieldFlags & (1 << 18) != 0;
  bool get isMultiSelect => type == 'Ch' && fieldFlags & (1 << 21) != 0;

  List<String> get buttonValues => [
    ...{
      for (final widget in widgets) ...widget.onStates,
      if (exportValue.isNotEmpty && exportValue != 'Off') exportValue,
    },
  ];

  /// Widget appearance state for the current button value.
  Map<int, String> get buttonStates {
    var selectedRadio = false;
    final states = <int, String>{};
    for (final widget in widgets) {
      final id = widget.objectId;
      if (id == null) continue;
      final on =
          widget.onStates.contains(value) &&
          (!isRadio || !selectedRadio || fieldFlags & (1 << 25) != 0);
      states[id] = on ? value : 'Off';
      selectedRadio = selectedRadio || on;
    }
    return states;
  }

  /// Whether the supported, passive field can be changed through the editor.
  bool get canEdit =>
      !readOnly &&
      !hasActions &&
      objectId != null &&
      widgets.every((widget) => widget.objectId != null) &&
      (type == 'Tx' && fieldFlags & (1 << 25) == 0 ||
          type == 'Ch' && !isMultiSelect ||
          type == 'Btn' && !isPushButton && buttonValues.isNotEmpty);

  /// Validates a text, choice, or button state before changing it.
  bool acceptsValue(String input) {
    if (!canEdit || input.contains('\x00') || input.length > 65536) {
      return false;
    }
    if (type == 'Btn') {
      return buttonValues.contains(input) ||
          input == 'Off' && !(isRadio && fieldFlags & (1 << 14) != 0);
    }
    if (type == 'Ch') {
      return allowsCustomChoice ||
          input.isEmpty ||
          optionValues.contains(input);
    }
    return maxLength == null || input.runes.length <= maxLength!;
  }

  /// multiline API.
  final bool multiline;

  /// readOnly API.
  final bool readOnly;

  /// pageIndex API.
  final int pageIndex;

  /// objectId API.
  final int? objectId;
}

/// Class PdfAcroForm.
class PdfAcroForm {
  /// PdfAcroForm API.
  PdfAcroForm({
    List<PdfFormField>? fields,
    this.needAppearances = false,
    this.hasXfa = false,
  }) : fields = fields ?? <PdfFormField>[];

  /// fields API.
  final List<PdfFormField> fields;

  /// needAppearances API.
  bool needAppearances;

  /// `/XFA` is present. Deprecated; extract nothing from the packet.
  final bool hasXfa;

  /// Fields that can be addressed unambiguously by their qualified names.
  Map<String, PdfFormField> get namedFields {
    final unique = <String, PdfFormField>{};
    final seen = <String>{};
    for (final item in fields) {
      if (item.name.isEmpty) continue;
      if (seen.add(item.name)) {
        unique[item.name] = item;
      } else {
        unique.remove(item.name);
      }
    }
    return unique;
  }

  /// Looks up a field only if its name identifies a single field.
  PdfFormField? field(String name) {
    if (name.isEmpty) return null;
    PdfFormField? match;
    for (final item in fields) {
      if (item.name != name) continue;
      if (match != null) return null;
      match = item;
    }
    return match;
  }
}
