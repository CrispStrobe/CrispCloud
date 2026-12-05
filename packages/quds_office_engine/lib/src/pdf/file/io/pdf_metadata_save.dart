import 'dart:convert';
import 'dart:typed_data';

import '../cos/pdf_cos.dart';
import '../model/pdf_file.dart';
import '../model/pdf_page_info.dart';

/// Applies metadata edits to the document catalog and document information.
abstract final class PdfMetadataSave {
  static PdfCosRef? write(
    PdfFile file, {
    required PdfCosRef? originalInfo,
    required PdfCosDict catalog,
    required PdfCosRef Function() allocate,
    required void Function(PdfCosRef, PdfCos) writeObject,
  }) {
    if (!file.canEditMetadata) {
      throw StateError('PDF document properties cannot be edited');
    }
    var infoRef = originalInfo;
    final changes = file.documentInfoChanges;
    if (changes.values.any((value) => !PdfDocInfo.isValidText(value)) ||
        (file.documentLanguageChanged &&
            !PdfDocInfo.isValidLanguage(file.info.language))) {
      throw StateError('Invalid PDF document properties');
    }
    if (changes.isNotEmpty) {
      // PDF/A-4 stores authored descriptive properties in XMP. A conforming
      // source may have a legacy Info reference only for PieceInfo dates.
      if (file.info.pdfAPart != '4') {
        final source = file.store.asDict(infoRef);
        final data = PdfCosDict(source == null ? null : Map.of(source.values));
        for (final entry in changes.entries) {
          if (entry.value.isEmpty) {
            data.values.remove(entry.key);
          } else {
            data[entry.key] = _pdfString(entry.value);
          }
        }
        if (infoRef != null || data.values.isNotEmpty) {
          infoRef ??= allocate();
          writeObject(infoRef, data);
        }
      }

      final previous = file.store.asDict(catalog['Metadata']);
      final stream = PdfCosDict({
        if (previous != null) ...previous.values,
        'Type': const PdfCosName('Metadata'),
        'Subtype': const PdfCosName('XML'),
      });
      // The new packet is stored inline and unfiltered, as required by
      // PDF/A-1. Retain the old stream if another object references it.
      for (final key in [
        'Length',
        'Filter',
        'DecodeParms',
        'F',
        'FFilter',
        'FDecodeParms',
        'DL',
      ]) {
        stream.values.remove(key);
      }
      final metadata = allocate();
      writeObject(
        metadata,
        PdfCosStream(stream, Uint8List.fromList(utf8.encode(file.documentXmp))),
      );
      catalog['Metadata'] = metadata;
    }
    if (file.documentLanguageChanged) {
      if (file.info.language.isEmpty) {
        catalog.values.remove('Lang');
      } else {
        catalog['Lang'] = _pdfString(file.info.language);
      }
    }
    return infoRef;
  }

  static PdfCosString _pdfString(String text) {
    final units = text.codeUnits;
    if (units.every((unit) => unit < 0x7f)) {
      return PdfCosString(Uint8List.fromList(units));
    }
    final bytes = Uint8List(2 + units.length * 2);
    final data = ByteData.sublistView(bytes)..setUint16(0, 0xfeff);
    for (var index = 0; index < units.length; index++) {
      data.setUint16(2 + 2 * index, units[index]);
    }
    return PdfCosString(bytes);
  }
}
