import 'dart:convert';
import 'dart:typed_data';

import '../cos/pdf_cos.dart';
import '../cos/pdf_cos_write.dart';
import '../model/pdf_annot.dart';
import '../model/pdf_file.dart';
import '../model/pdf_form.dart';
import '../model/pdf_page_info.dart';
import 'pdf_appearance.dart';
import 'pdf_markup_appearance.dart';
import 'pdf_metadata_save.dart';
import 'pdf_navigation_save.dart';

/// Appends annotation, form, page-tree and navigation updates.
abstract final class PdfIncrementalSave {
  /// write API.
  static Uint8List write({
    required Uint8List originalBytes,
    required PdfFile file,
  }) {
    if (file.redactions.isNotEmpty) {
      throw UnsupportedError(
        'Pending content removal requires a redacted copy',
      );
    }
    return _write(originalBytes: originalBytes, file: file);
  }

  /// Bytes for a raster redaction renderer in a private staging location.
  ///
  /// Pending regions still contain the original content in these bytes.
  static Uint8List redactionSource(PdfFile file) {
    if (file.encrypted) {
      throw UnsupportedError('Redaction requires an unencrypted PDF');
    }
    return _write(originalBytes: file.originalBytes, file: file);
  }

  static Uint8List _write({
    required Uint8List originalBytes,
    required PdfFile file,
  }) {
    if (file.encrypted) {
      if (file.isDirty) {
        throw UnsupportedError(
          'Saving changes to encrypted PDFs is unsupported',
        );
      }
      return originalBytes;
    }
    if (file.permissions != null &&
        !file.permissions!.canAnnotate &&
        !file.permissions!.canModify) {
      throw StateError('PDF permissions forbid modify/annotate');
    }
    int next = file.nextObjectId;
    final BytesBuilder body = BytesBuilder();
    final newObjs = <({PdfCosRef ref, int offset})>[];
    if (originalBytes.isNotEmpty &&
        originalBytes.last != 10 &&
        originalBytes.last != 13) {
      body.addByte(10);
    }

    PdfCosRef ref(int id) =>
        PdfCosRef(id, file.store.xref.entries[id]?.gen ?? 0);

    void writeRef(PdfCosRef object, List<int> dictOrStream) {
      final int offset = originalBytes.length + body.length;
      newObjs.add((ref: object, offset: offset));
      body.add(utf8.encode('${object.id} ${object.gen} obj\n'));
      body.add(dictOrStream);
      body.add(utf8.encode('\nendobj\n'));
    }

    void writeBytes(int id, List<int> dictOrStream) =>
        writeRef(ref(id), dictOrStream);
    void writeObj(int id, String dict) => writeBytes(id, utf8.encode(dict));

    final kids = <PdfCosRef>[];
    for (final PdfPageRec rec in file.pageRecs) {
      final annots = <PdfCosRef>[];
      for (final PdfAnnot annot in rec.annots) {
        if (annot.objectId != null) {
          annots.add(ref(annot.objectId!));
          continue;
        }
        if (annot.directSource case final source?) {
          final id = next++;
          writeBytes(id, PdfCosWrite.encode(source));
          annots.add(PdfCosRef(id));
          continue;
        }
        final int apId;
        if (PdfMarkupAppearance.supports(annot.subtype)) {
          apId = next++;
          writeBytes(apId, PdfCosWrite.encode(PdfMarkupAppearance.draw(annot)));
        } else {
          final ap = PdfAppearance.text(
            startId: next,
            width: annot.rect.width,
            height: annot.rect.height,
            text: annot.subtype == 'FreeText' ? annot.contents : '',
            colorArgb: annot.color,
            font: file.appearanceFont,
            rtl: _looksRtl(annot.contents),
          );
          apId = ap.formId;
          next = ap.nextId;
          for (final obj in ap.objects) {
            writeBytes(obj.id, obj.body);
          }
        }
        final id = next++;
        annots.add(PdfCosRef(id));
        writeObj(id, _annotDict(annot, apId, rec.info.cropBox));
      }

      var id = rec.objectId;
      final newPage = id == null;
      if (!rec.dirty && !file.treeDirty && !newPage) {
        kids.add(ref(id));
        continue;
      }
      final dict = PdfCosDict(Map.of(rec.dict.values));
      if (newPage) {
        final int contentId = next++;
        final Uint8List content = rec.pendingContent ?? Uint8List(0);
        writeBytes(
          contentId,
          PdfCosWrite.encode(
            PdfCosStream(
              PdfCosDict(<String, PdfCos>{'Length': PdfCosInt(content.length)}),
              content,
            ),
          ),
        );
        id = next++;
        dict['Type'] = const PdfCosName('Page');
        dict['MediaBox'] = PdfCosArray(<PdfCos>[
          const PdfCosReal(0),
          const PdfCosReal(0),
          PdfCosReal(rec.info.mediaBox.width),
          PdfCosReal(rec.info.mediaBox.height),
        ]);
        dict['Resources'] = dict['Resources'] ?? PdfCosDict();
        dict['Contents'] = PdfCosRef(contentId);
      }

      dict['Rotate'] = PdfCosInt(rec.info.rotate);
      if (annots.isNotEmpty) {
        dict['Annots'] = PdfCosArray(annots);
      } else if (rec.dirty) {
        dict.values.remove('Annots');
      }
      if ((file.treeDirty || newPage) && file.pagesObjectId > 0) {
        if (!newPage) {
          final resources = _inheritedResources(file, rec.dict);
          if (resources != null) dict['Resources'] = resources;
          dict['MediaBox'] = _box(rec.info.mediaBox);
          dict['CropBox'] = _box(rec.info.cropBox);
        }
        dict['Parent'] = ref(file.pagesObjectId);
      }
      final page = ref(id);
      writeRef(page, PdfCosWrite.encode(dict));
      kids.add(page);
    }

    var needFormAppearances = false;
    for (final PdfFormField field in file.form.fields) {
      final id = field.objectId;
      if (id == null || !field.isDirty || !field.acceptsValue(field.value)) {
        continue;
      }
      final original = file.store.asDict(ref(id));
      if (original == null) continue;
      final updated = PdfCosDict(Map.of(original.values));
      updated['V'] = field.type == 'Btn'
          ? PdfCosName(field.value)
          : PdfCosString(_unicodeBytes(field.value));
      if (field.type == 'Ch') {
        final index = field.optionValues.indexOf(field.value);
        if (index >= 0 && (!field.isCombo || original['I'] != null)) {
          updated['I'] = PdfCosArray([PdfCosInt(index)]);
        } else {
          updated.values.remove('I');
        }
      }

      final buttonStates = field.type == 'Btn'
          ? field.buttonStates
          : const <int, String>{};
      for (final widget in field.widgets) {
        final widgetId = widget.objectId;
        if (widgetId == null) continue;
        final widgetSource = widgetId == id
            ? updated
            : file.store.asDict(ref(widgetId));
        if (widgetSource == null) continue;
        final copy = widgetId == id
            ? updated
            : PdfCosDict(Map.of(widgetSource.values));
        if (field.type == 'Btn') {
          copy['AS'] = PdfCosName(buttonStates[widgetId] ?? 'Off');
        } else {
          final rect = pdfCosRect(file.store.asArray(copy['Rect']));
          if (rect == null) continue;
          final appearance = PdfAppearance.formWidget(
            startId: next,
            width: (rect.urx - rect.llx).abs(),
            height: (rect.ury - rect.lly).abs(),
            field: field,
            topIndex: pdfCosInt(original['TI']) ?? 0,
            font: file.appearanceFont,
          );
          next = appearance.nextId;
          for (final object in appearance.objects) {
            writeBytes(object.id, object.body);
          }
          final old = file.store.asDict(copy['AP']);
          copy['AP'] = PdfCosDict({
            if (old != null) ...old.values,
            'N': PdfCosRef(appearance.formId),
          });
          needFormAppearances =
              needFormAppearances || appearance.needAppearances;
        }
        if (widgetId != id) writeBytes(widgetId, PdfCosWrite.encode(copy));
      }
      writeBytes(id, PdfCosWrite.encode(updated));
    }

    if (file.treeDirty && file.pagesObjectId > 0) {
      final source = file.store.asDict(ref(file.pagesObjectId));
      writeObj(
        file.pagesObjectId,
        PdfCosWrite.encodeDict(
          PdfCosDict(<String, PdfCos>{
            if (source != null) ...source.values,
            'Type': const PdfCosName('Pages'),
            'Kids': PdfCosArray(kids),
            'Count': PdfCosInt(kids.length),
          }),
        ),
      );
    }

    final originalInfo = file.store.xref.trailer['Info'];
    var infoRef = originalInfo is PdfCosRef ? originalInfo : null;
    if (file.infoDirty ||
        file.outlineDirty ||
        file.pageLabelsDirty ||
        needFormAppearances) {
      final root = file.store.xref.trailer['Root'];
      final original = file.store.asDict(root);
      if (root is! PdfCosRef || original == null) {
        throw StateError('PDF catalog is unavailable');
      }
      final catalog = PdfCosDict(Map.of(original.values));
      PdfCosRef allocate() => PdfCosRef(next++);
      void writeObject(PdfCosRef ref, PdfCos value) =>
          writeRef(ref, PdfCosWrite.encode(value));

      final form = needFormAppearances
          ? file.store.asDict(original['AcroForm'])
          : null;
      if (form != null) {
        final copy = PdfCosDict({
          ...form.values,
          'NeedAppearances': const PdfCosBool(true),
        });
        final formRef = original['AcroForm'];
        if (formRef is PdfCosRef) {
          writeObject(formRef, copy);
        } else {
          catalog['AcroForm'] = copy;
        }
      }
      if (file.infoDirty) {
        infoRef = PdfMetadataSave.write(
          file,
          originalInfo: infoRef,
          catalog: catalog,
          allocate: allocate,
          writeObject: writeObject,
        );
      }
      PdfNavigationSave.write(
        file,
        pages: kids,
        catalog: catalog,
        allocate: allocate,
        writeObject: writeObject,
      );
      writeObject(root, catalog);
    }
    if (newObjs.isEmpty) return originalBytes;

    final int prev = _lastStartXref(originalBytes);
    final int size = next;
    final int xrefAt = originalBytes.length + body.length;
    final StringBuffer xref = StringBuffer('xref\n0 1\n0000000000 65535 f \n');
    {
      newObjs.sort((a, b) => a.ref.id - b.ref.id);
      var runStart = 0;
      while (runStart < newObjs.length) {
        var runEnd = runStart;
        while (runEnd + 1 < newObjs.length &&
            newObjs[runEnd + 1].ref.id == newObjs[runEnd].ref.id + 1) {
          runEnd++;
        }
        xref.write('${newObjs[runStart].ref.id} ${runEnd - runStart + 1}\n');
        for (int i = runStart; i <= runEnd; i++) {
          final row = newObjs[i];
          xref.write(
            '${row.offset.toString().padLeft(10, '0')} '
            '${row.ref.gen.toString().padLeft(5, '0')} n \n',
          );
        }
        runStart = runEnd + 1;
      }
    }
    final trailer = PdfCosDict({
      'Size': PdfCosInt(size),
      'Root': ref(file.catalogObjectId),
      'Prev': PdfCosInt(prev),
      'Info': ?infoRef,
      if (file.store.xref.trailer['ID'] case final PdfCos originalId)
        'ID': originalId,
    });
    xref.write(
      'trailer\n${PdfCosWrite.encodeDict(trailer)}\n'
      'startxref\n$xrefAt\n%%EOF\n',
    );
    body.add(utf8.encode(xref.toString()));

    final Uint8List extra = body.takeBytes();
    final Uint8List out = Uint8List(originalBytes.length + extra.length);
    out.setAll(0, originalBytes);
    out.setAll(originalBytes.length, extra);
    return out;
  }

  static PdfCos? _inheritedResources(PdfFile file, PdfCosDict page) {
    PdfCosDict? current = page;
    for (var depth = 0; current != null && depth <= 64; depth++) {
      if (current['Resources'] case final PdfCos resources) return resources;
      current = file.store.asDict(current['Parent']);
    }
    return null;
  }

  static PdfCosArray _box(PdfBox box) => PdfCosArray([
    PdfCosReal(box.llx),
    PdfCosReal(box.lly),
    PdfCosReal(box.urx),
    PdfCosReal(box.ury),
  ]);

  static String _annotDict(PdfAnnot annot, int apId, PdfBox crop) {
    final double llx = annot.rect.x + crop.llx;
    final double ury = crop.ury - annot.rect.y;
    final double urx = llx + annot.rect.width;
    final double lly = ury - annot.rect.height;
    final StringBuffer buf = StringBuffer(
      '<</Type /Annot/Subtype /${annot.subtype}'
      '/Rect [$llx $lly $urx $ury]'
      '/C [${_rgb(annot.color)}]/F ${annot.flags}',
    );
    if (annot.color >>> 24 < 255) {
      buf.write('/CA ${(annot.color >>> 24) / 255}');
    }
    if (annot.contents.isNotEmpty) {
      buf.write('/Contents ${_pdfText(annot.contents)}');
    }
    if (annot.uri != null) {
      buf.write('/A <</S /URI/URI ${_lit(annot.uri!)}>>');
    }
    final quads = PdfMarkupAppearance.quadsFor(annot);
    if (quads.isNotEmpty) {
      buf.write('/QuadPoints [');
      for (final PdfQuad q in quads) {
        buf.write(
          '${q.x1 + crop.llx} ${crop.ury - q.y1} '
          '${q.x2 + crop.llx} ${crop.ury - q.y2} '
          '${q.x4 + crop.llx} ${crop.ury - q.y4} '
          '${q.x3 + crop.llx} ${crop.ury - q.y3} ',
        );
      }
      buf.write(']');
    }
    if (annot.ink.isNotEmpty) {
      buf.write('/InkList [');
      for (final List<PdfPoint> stroke in annot.ink) {
        buf.write('[');
        for (final PdfPoint p in stroke) {
          buf.write('${p.x + crop.llx} ${crop.ury - p.y} ');
        }
        buf.write(']');
      }
      buf.write(']');
    }
    buf.write('/AP <</N $apId 0 R>>>>');
    return buf.toString();
  }

  static bool _looksRtl(String text) {
    for (final int cp in text.runes) {
      if ((cp >= 0x0590 && cp <= 0x08FF) ||
          (cp >= 0xFB1D && cp <= 0xFDFF) ||
          (cp >= 0xFE70 && cp <= 0xFEFF)) {
        return true;
      }
    }
    return false;
  }

  static Uint8List _unicodeBytes(String text) {
    final BytesBuilder out = BytesBuilder();
    out.addByte(0xFE);
    out.addByte(0xFF);
    for (final int unit in text.codeUnits) {
      out.addByte((unit >> 8) & 0xFF);
      out.addByte(unit & 0xFF);
    }
    return out.takeBytes();
  }

  static String _pdfText(String text) {
    var ascii = true;
    for (final int unit in text.codeUnits) {
      if (unit > 127) {
        ascii = false;
        break;
      }
    }
    if (ascii) {
      return _lit(text);
    }
    final StringBuffer hex = StringBuffer('<');
    for (final int b in _unicodeBytes(text)) {
      hex.write(b.toRadixString(16).padLeft(2, '0'));
    }
    hex.write('>');
    return hex.toString();
  }

  static String _rgb(int argb) {
    final double r = ((argb >> 16) & 0xFF) / 255.0;
    final double g = ((argb >> 8) & 0xFF) / 255.0;
    final double b = (argb & 0xFF) / 255.0;
    return '$r $g $b';
  }

  static String _lit(String text) {
    final String escaped = text
        .replaceAll('\\', r'\\')
        .replaceAll('(', r'\(')
        .replaceAll(')', r'\)');
    return '($escaped)';
  }

  static int _lastStartXref(Uint8List bytes) {
    final Uint8List needle = Uint8List.fromList('startxref'.codeUnits);
    for (int i = bytes.length - needle.length; i >= 0; i--) {
      var ok = true;
      for (int j = 0; j < needle.length; j++) {
        if (bytes[i + j] != needle[j]) {
          ok = false;
          break;
        }
      }
      if (ok) {
        var k = i + needle.length;
        while (k < bytes.length && bytes[k] <= 0x20) {
          k++;
        }
        final int start = k;
        while (k < bytes.length && bytes[k] >= 0x30 && bytes[k] <= 0x39) {
          k++;
        }
        return int.tryParse(String.fromCharCodes(bytes.sublist(start, k))) ?? 0;
      }
    }
    return 0;
  }
}
