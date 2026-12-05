part of 'pdf_file.dart';

typedef _PdfPolicyField = ({String type, String? value});

String? _policyValue(PdfCosStore store, String type, PdfCos? value) {
  if (type != 'Tx' && type != 'Btn' && type != 'Ch') return null;
  if (value == null || value is PdfCosNull) return 'null';
  return switch (value) {
    PdfCosString() when type != 'Btn' => jsonEncode(value.asText),
    PdfCosName(:final value) when type == 'Btn' => jsonEncode(value),
    PdfCosArray(:final items) when type == 'Ch' => _policyChoiceValues(
      store,
      items,
    ),
    _ => null,
  };
}

String? _policyChoiceValues(PdfCosStore store, List<PdfCos> items) {
  if (items.length > 256) return null;
  final choices = <String>[];
  for (final item in items) {
    final value = store.deref(item);
    if (value is! PdfCosString) return null;
    choices.add(value.asText);
  }
  choices.sort();
  return jsonEncode(choices);
}

class _PdfSignatureSnapshot {
  _PdfSignatureSnapshot(this.store, this.catalog);

  final PdfCosStore store;
  final PdfCosDict catalog;
  final values = <String, _PdfPolicyField?>{};
  late final form = PdfFile._readForm(
    store,
    catalog['AcroForm'],
    const [],
    signatureValues: values,
  );
}

extension _PdfSignaturePolicy on PdfFile {
  PdfSignatureModifications? _signatureModifications(
    PdfCosDict signature,
    PdfCosRef reference,
    _PdfSignatureSnapshot? earlier,
    Map<int, _PdfSignatureSnapshot?> history,
  ) {
    _PdfSignatureSnapshot? opened() => history.putIfAbsent(
      originalBytes.length,
      () => _signatureRevision(
        originalBytes.length,
        store.xref.revisions.first.offset,
      ),
    );

    final refs = signature['Reference'];
    try {
      final signed = earlier ?? opened();
      if (signed == null) {
        return refs == null
            ? null
            : const PdfSignatureModifications(limited: true);
      }
      final permissions = signed.store.asDict(signed.catalog['Perms']);
      final certified = permissions?['DocMDP'] == reference;
      if (refs == null && !certified) return null;
      if (refs is! PdfCosArray || refs.items.length > 16) {
        return const PdfSignatureModifications(limited: true);
      }

      PdfCertificationPermission? certification;
      PdfSignedFieldScope? fieldScope;
      final fieldNames = <String>[];
      var limited = false;
      var docCount = 0;
      var fieldCount = 0;
      for (final item in refs.items) {
        if (item is! PdfCosDict) {
          limited = true;
          continue;
        }
        final method = pdfCosName(item['TransformMethod']);
        final params = item['TransformParams'];
        if (method == 'DocMDP') {
          docCount++;
          if (!certified ||
              params is! PdfCosDict ||
              !_policySupportedVersion(params) ||
              item['Data'] != null &&
                  item['Data'] != signed.store.xref.trailer['Root']) {
            limited = true;
            continue;
          }
          certification = switch (params['P']) {
            PdfCosInt(value: 1) => PdfCertificationPermission.noChanges,
            null || PdfCosInt(value: 2) =>
              PdfCertificationPermission.formsAndSignatures,
            PdfCosInt(value: 3) => PdfCertificationPermission.annotations,
            _ => null,
          };
          limited = limited || certification == null;
        } else if (method == 'FieldMDP') {
          fieldCount++;
          if (params is! PdfCosDict ||
              !_policySupportedVersion(params) ||
              item['Data'] is! PdfCosRef ||
              item['Data'] != signed.store.xref.trailer['Root']) {
            limited = true;
            continue;
          }
          final scope = switch (pdfCosName(params['Action'])) {
            'All' => PdfSignedFieldScope.all,
            'Include' => PdfSignedFieldScope.include,
            'Exclude' => PdfSignedFieldScope.exclude,
            _ => null,
          };
          final names = params['Fields'];
          if (scope == null ||
              scope != PdfSignedFieldScope.all &&
                  (names is! PdfCosArray ||
                      names.items.length > 256 ||
                      names.items.any(
                        (item) =>
                            item is! PdfCosString ||
                            item.bytes.length > 1024 ||
                            item.asText.isEmpty,
                      ))) {
            limited = true;
            continue;
          }
          fieldScope = scope;
          if (scope != PdfSignedFieldScope.all && names is PdfCosArray) {
            fieldNames.addAll(
              names.items.cast<PdfCosString>().map((item) => item.asText),
            );
          }
        } else if (method != 'UR' && method != 'UR3') {
          limited = true;
        }
      }
      if (docCount > 1 || certified && certification == null) {
        certification = null;
        limited = true;
      }
      if (fieldCount > 1) {
        fieldScope = null;
        fieldNames.clear();
        limited = true;
      }
      if (certification == null && fieldScope == null && !limited) return null;

      final changedFields = <String>[];
      final changedPages = <int>[];
      if (earlier != null && (certification != null || fieldScope != null)) {
        final current = opened();
        if (current == null) {
          limited = true;
        } else {
          if (fieldScope != null ||
              certification == PdfCertificationPermission.noChanges) {
            try {
              if (signed.form.hasXfa || current.form.hasXfa) {
                limited = true;
              } else {
                for (final MapEntry(key: name, value: before)
                    in signed.values.entries) {
                  final listed = fieldNames.any(
                    (field) => name == field || name.startsWith('$field.'),
                  );
                  if (certification != PdfCertificationPermission.noChanges &&
                      fieldScope != PdfSignedFieldScope.all &&
                      !(fieldScope == PdfSignedFieldScope.include && listed) &&
                      !(fieldScope == PdfSignedFieldScope.exclude && !listed)) {
                    continue;
                  }
                  final after = current.values[name];
                  if (before == null ||
                      before.value == null ||
                      current.values.containsKey(name) &&
                          after?.value == null) {
                    limited = true;
                  } else if (before != after) {
                    if (changedFields.length == 32) {
                      limited = true;
                      break;
                    }
                    changedFields.add(name);
                  }
                }
              }
            } on PdfOpenException {
              limited = true;
            }
          }
          if (certification != null) {
            try {
              limited =
                  _comparePolicyPages(signed, current, changedPages) || limited;
            } on PdfOpenException {
              limited = true;
            }
          }
        }
      }
      return PdfSignatureModifications(
        certification: certification,
        fieldScope: fieldScope,
        fieldNames: List.unmodifiable(fieldNames),
        changedFields: List.unmodifiable(changedFields),
        changedPages: List.unmodifiable(changedPages),
        limited: limited,
      );
    } on PdfOpenException {
      return const PdfSignatureModifications(limited: true);
    }
  }
}

bool _policySupportedVersion(PdfCosDict parameters) =>
    parameters['V'] == null || pdfCosName(parameters['V']) == '1.2';

bool _comparePolicyPages(
  _PdfSignatureSnapshot signed,
  _PdfSignatureSnapshot current,
  List<int> changed,
) {
  final oldPages = <PdfPageRec>[];
  final newPages = <PdfPageRec>[];
  PdfFile._walkPages(
    signed.store,
    signed.catalog['Pages'],
    oldPages,
    _Inherit.empty,
    0,
  );
  PdfFile._walkPages(
    current.store,
    current.catalog['Pages'],
    newPages,
    _Inherit.empty,
    0,
  );
  final byId = {for (final page in oldPages) ?page.objectId: page};
  var limited = false;
  for (final page in newPages) {
    final id = page.objectId;
    final previous = byId[id];
    if (id == null ||
        previous == null ||
        signed.store.xref.entries[id]?.gen !=
            current.store.xref.entries[id]?.gen) {
      limited = true;
      continue;
    }
    final before = _policyPageBytes(signed.store, previous.dict['Contents']);
    final after = _policyPageBytes(current.store, page.dict['Contents']);
    if (before == null || after == null) {
      limited = true;
    } else if (!_policySameBytes(before, after)) {
      changed.add(page.info.index + 1);
    }
  }
  return limited || oldPages.length != newPages.length;
}

Uint8List? _policyPageBytes(PdfCosStore store, PdfCos? reference) {
  final contents = store.deref(reference);
  if (contents is PdfCosNull || reference == null) return Uint8List(0);
  if (contents is! PdfCosArray) return store.streamBytes(contents);
  final builder = BytesBuilder(copy: false);
  for (final item in contents.items) {
    final bytes = store.streamBytes(item);
    if (bytes == null) return null;
    if (builder.isNotEmpty) builder.addByte(10);
    builder.add(bytes);
  }
  return builder.takeBytes();
}

bool _policySameBytes(Uint8List first, Uint8List second) {
  if (first.length != second.length) return false;
  for (var index = 0; index < first.length; index++) {
    if (first[index] != second[index]) return false;
  }
  return true;
}
