import 'dart:convert';
import 'dart:typed_data';

import '../../../fonts/sfnt_parser.dart';
import '../cos/pdf_cos.dart';
import '../cos/pdf_cos_reader.dart';
import '../cos/pdf_store.dart';
import '../model/pdf_form.dart';
import 'pdf_appearance.dart';

/// Overrides widget appearances while drawing unsaved field values.
abstract final class PdfFormPreview {
  static PdfCosStore forPage(
    PdfCosStore source,
    PdfAcroForm form,
    int page,
    int nextObjectId,
    SfntFont? font,
  ) {
    final overrides = <PdfCosRef, PdfCos>{};
    for (final field in form.fields) {
      if (!field.isDirty || !field.acceptsValue(field.value)) continue;
      final state = field.type == 'Btn'
          ? field.buttonStates
          : const <int, String>{};
      final topIndex = field.objectId == null
          ? 0
          : pdfCosInt(source.asDict(_ref(source, field.objectId!))?['TI']) ?? 0;
      for (final widget in field.widgets) {
        final id = widget.objectId;
        if (widget.pageIndex != page || id == null) continue;
        final reference = _ref(source, id);
        final original = source.asDict(reference);
        if (original == null) continue;
        final copy = PdfCosDict(Map.of(original.values));
        if (field.type == 'Btn') {
          copy['AS'] = PdfCosName(state[id] ?? 'Off');
        } else {
          final rect = pdfCosRect(source.asArray(original['Rect']));
          if (rect == null) continue;
          final appearance = PdfAppearance.formWidget(
            startId: nextObjectId,
            width: (rect.urx - rect.llx).abs(),
            height: (rect.ury - rect.lly).abs(),
            field: field,
            topIndex: topIndex,
            font: font,
          );
          nextObjectId = appearance.nextId;
          for (final object in appearance.objects) {
            final wrapped = BytesBuilder(copy: false)
              ..add(ascii.encode('${object.id} 0 obj\n'))
              ..add(object.body)
              ..add(ascii.encode('\nendobj\n'));
            overrides[PdfCosRef(object.id)] = PdfCosReader(
              wrapped.takeBytes(),
            ).parseObjectAt(0);
          }
          final old = source.asDict(copy['AP']);
          copy['AP'] = PdfCosDict({
            if (old != null) ...old.values,
            'N': PdfCosRef(appearance.formId),
          });
        }
        overrides[reference] = copy;
      }
    }
    return overrides.isEmpty ? source : _PreviewStore(source, overrides);
  }

  static PdfCosRef _ref(PdfCosStore store, int id) =>
      PdfCosRef(id, store.xref.entries[id]?.gen ?? 0);
}

class _PreviewStore extends PdfCosStore {
  _PreviewStore(this.source, this.overrides)
    : super(
        bytes: source.bytes,
        xref: source.xref,
        reader: source.reader,
        security: source.security,
      );

  final PdfCosStore source;
  final Map<PdfCosRef, PdfCos> overrides;

  @override
  PdfCos? get(PdfCosRef ref) => overrides[ref] ?? source.get(ref);
}
