import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../../fonts/sfnt_parser.dart';
import '../cos/pdf_cos.dart';
import '../cos/pdf_cos_write.dart';
import '../cos/pdf_store.dart';
import '../io/pdf_navigation_save.dart';
import '../model/pdf_file.dart';
import '../model/pdf_page_info.dart';
import 'pdf_page_view.dart';

part 'pdf_page_graft_forms.dart';
part 'pdf_page_graft_layers.dart';

/// Places an existing page on paper without reflowing its content.
class PdfPaperPlacement {
  const PdfPaperPlacement({
    this.paper,
    this.landscape,
    this.margin = 0,
    this.scale,
    this.border = false,
  });

  final ({double width, double height})? paper;
  final bool? landscape;
  final double margin;

  /// When null, shrink oversized pages to fit the printable area.
  final double? scale;
  final bool border;
}

/// One page to emit, from an open file or a blank sheet.
class PdfGraftSlot {
  /// PdfGraftSlot API.
  const PdfGraftSlot.page(
    this.file,
    this.index, {
    this.extraRotate = 0,
    this.overlay,
    this.overlayOpacity = 1,
    this.cropLeft = 0,
    this.cropBottom = 0,
    this.cropRight = 0,
    this.cropTop = 0,
    this.embeddedFont,
    this.placement,
  }) : width = 0,
       height = 0,
       blank = false;

  /// Blank sheet. Does not change orientation of neighbouring pages.
  const PdfGraftSlot.blank({
    this.width = 595.28,
    this.height = 841.89,
    this.extraRotate = 0,
  }) : file = null,
       index = 0,
       overlay = null,
       overlayOpacity = 1,
       cropLeft = 0,
       cropBottom = 0,
       cropRight = 0,
       cropTop = 0,
       embeddedFont = null,
       placement = null,
       blank = true;

  /// file API.
  final PdfFile? file;

  /// Zero-based page index in [file].
  final int index;

  /// Added to the page's `/Rotate`, in 90° steps. Does not edit MediaBox.
  final int extraRotate;

  /// Extra content stream painted after the page (stamp, numbers).
  /// Helvetica unless [embeddedFont] is set.
  final String? overlay;

  /// Subset TrueType used as `/QzF` when the overlay shows glyph ids.
  final Uint8List? embeddedFont;

  /// `/ca` and `/CA` for [overlay]. Viewers that honor ExtGState use this.
  final double overlayOpacity;

  /// Insets applied to CropBox, in unrotated PDF points. MediaBox stays.
  final double cropLeft;

  /// cropBottom API.
  final double cropBottom;

  /// cropRight API.
  final double cropRight;

  /// cropTop API.
  final double cropTop;

  /// blank API.
  final bool blank;

  final PdfPaperPlacement? placement;

  /// width API.
  final double width;

  /// height API.
  final double height;
}

/// Writes a new PDF whose pages carry their fonts, images, and other resources.
abstract final class PdfPageGraft {
  static const int maxOrganizedOutputBytes = 256 * 1024 * 1024;

  static void checkFormSource(PdfFile source) => _SourceForm.read(source);

  static void checkOptionalContent(PdfFile source) =>
      _OrganizedLayers.checkSource(source);

  /// Assembles [slots] into a standalone PDF.
  static Uint8List write(
    List<PdfGraftSlot> slots, {
    bool organize = false,
    bool forPrinting = false,
  }) {
    if (slots.isEmpty || slots.length > PdfFile.maxPageCount) {
      throw ArgumentError('A PDF output needs 1–${PdfFile.maxPageCount} pages');
    }
    if (slots.any((slot) => slot.file?.redactions.isNotEmpty == true)) {
      throw UnsupportedError(
        'Pending content removal requires a redacted copy',
      );
    }
    if (slots.any(
      (slot) =>
          slot.file?.encrypted == true &&
          (!forPrinting ||
              !organize ||
              slot.file?.permissions?.canPrintHighQuality != true),
    )) {
      throw UnsupportedError(
        'Copying encrypted PDF page content is unsupported',
      );
    }
    final _Assembler asm = _Assembler(organize: organize);
    final reserved = organize ? asm.reservePages(slots) : null;
    final List<int> kids = <int>[];
    for (var index = 0; index < slots.length; index++) {
      final slot = slots[index];
      kids.add(
        slot.blank
            ? asm.blank(slot, reserved?[index])
            : asm.page(slot, reserved?[index]),
      );
    }
    final sources = {for (final slot in slots) ?slot.file};
    final version = sources.any(_requiresPdf2) ? '2.0' : '1.7';
    return asm.finish(kids, version, sources);
  }

  static bool _requiresPdf2(PdfFile source) {
    if (source.version == '2.0') return true;
    final store = source.store;
    final catalog = store.asDict(store.xref.trailer['Root']);
    return pdfCosName(store.deref(catalog?['Version'])) == '2.0';
  }
}

class _Assembler {
  _Assembler({required this.organize});

  final bool organize;
  static const int _catalogId = 1;
  static const int _pagesId = 2;

  int _next = 3;
  final _ids = <(PdfCosStore, PdfCosRef), int>{};
  final Map<int, PdfCos> _bodies = <int, PdfCos>{};
  final _firstPages = <(PdfFile, int), int>{};
  final _sourcePageRefs = <(PdfCosStore, int), int>{};
  late final _GraftForms _forms = _GraftForms(this);

  List<int> reservePages(List<PdfGraftSlot> slots) {
    return [for (final slot in slots) _reservePage(slot)];
  }

  int _reservePage(PdfGraftSlot slot) {
    final id = _next++;
    final file = slot.file;
    if (file != null) {
      _firstPages.putIfAbsent((file, slot.index), () => id);
      final sourceId = file.pageRec(slot.index).objectId;
      if (sourceId != null) {
        _sourcePageRefs.putIfAbsent((file.store, sourceId), () => id);
      }
    }
    return id;
  }

  int page(PdfGraftSlot slot, int? reserved) {
    final PdfFile file = slot.file!;
    final PdfPageRec rec = file.pageRec(slot.index);
    final PdfCosDict cloned = _rewriteDict(
      file.store,
      rec.dict,
      skip: organize
          ? const {
              'Parent',
              'Annots',
              'AA',
              'StructParents',
              'B',
              'PresSteps',
              'AF',
              'Metadata',
              'PieceInfo',
              'Thumb',
            }
          : const {'Parent'},
    );
    cloned['Type'] = const PdfCosName('Page');
    cloned['Parent'] = const PdfCosRef(_pagesId);
    cloned['MediaBox'] = _box(rec.info.mediaBox);
    cloned['CropBox'] = _box(rec.info.cropBox);
    final int turn = PdfPageView.normalizeQuarter(
      rec.info.rotate + slot.extraRotate,
    );
    if (turn == 0) {
      cloned.values.remove('Rotate');
    } else {
      cloned['Rotate'] = PdfCosInt(turn);
    }
    if (cloned['Resources'] == null) {
      final PdfCos? inherited = _inheritedResources(file.store, rec.dict);
      if (inherited != null) {
        cloned['Resources'] = _rewrite(file.store, inherited);
      } else if (organize) {
        cloned['Resources'] = PdfCosDict();
      }
    }
    if (reserved != null) {
      for (final (name, box) in [
        ('BleedBox', rec.info.bleedBox),
        ('TrimBox', rec.info.trimBox),
        ('ArtBox', rec.info.artBox),
      ]) {
        if (box != null) cloned[name] = _box(box);
      }
      final annots = _organizeAnnots(file, rec, reserved);
      if (annots.items.isNotEmpty) cloned['Annots'] = annots;
    }
    _applyCrop(cloned, rec.info, slot);
    if (rec.pendingContent != null) {
      final int contentId = _next++;
      _bodies[contentId] = PdfCosStream(
        PdfCosDict(<String, PdfCos>{}),
        rec.pendingContent!,
      );
      cloned['Contents'] = PdfCosRef(contentId);
    }
    final String? overlay = slot.overlay;
    if (overlay != null && overlay.isNotEmpty) {
      _appendOverlay(cloned, rec.info, overlay, slot);
    }
    final placement = slot.placement;
    if (placement != null) _placeOnPaper(cloned, rec.info, placement);
    final int id = reserved ?? _next++;
    _bodies[id] = cloned;
    return id;
  }

  PdfCosArray _organizeAnnots(PdfFile file, PdfPageRec page, int pageId) {
    final store = file.store;
    final items = store.asArray(page.dict['Annots'])?.items ?? const [];
    final annots = [
      for (final item in items)
        if (store.asDict(item) case final annot?)
          (source: item, annot: annot, target: PdfCosRef(_next++)),
    ];
    final annotationRefs = {
      for (final annot in annots) annot.source: annot.target,
    };
    for (final row in annots) {
      final source = row.annot;
      if (pdfCosName(store.deref(source['Subtype'])) == 'Widget') {
        _forms.widget(file, row.source, source, row.target, pageId);
        continue;
      }
      final copy = _rewriteDict(
        store,
        source,
        skip: const {
          'P',
          'Parent',
          'Popup',
          'IRT',
          'Dest',
          'A',
          'AA',
          'PA',
          'StructParent',
          'AF',
        },
      );
      copy['P'] = PdfCosRef(pageId);
      for (final key in ['Popup', 'Parent', 'IRT']) {
        if (annotationRefs[source[key]] case final target?) {
          copy[key] = target;
        }
      }
      final action = store.asDict(source['A']);
      if (pdfCosName(store.deref(action?['S'])) == 'URI') {
        if (store.deref(action?['URI']) case final PdfCosString uri) {
          copy['A'] = PdfCosDict({
            'S': const PdfCosName('URI'),
            'URI': _uriForPage(file, uri),
            if (store.deref(action?['IsMap']) case final PdfCosBool isMap)
              'IsMap': isMap,
          });
        }
      } else if (action != null &&
          pdfCosName(store.deref(action['S'])) == 'SetOCGState') {
        copy['A'] = _OrganizedLayers.copyAction(this, file, action);
      } else {
        final destination = file.resolveLocalDestination(
          source['A'] ?? source['Dest'],
        );
        if (destination != null) {
          final target = destination.pageIndex == page.info.index
              ? pageId
              : _firstPages[(file, destination.pageIndex)];
          if (target != null) {
            copy['Dest'] = PdfNavigationSave.explicitTarget(
              PdfCosRef(target),
              destination,
            );
          }
        }
      }
      _bodies[row.target.id] = copy;
    }
    return PdfCosArray([for (final row in annots) row.target]);
  }

  PdfCosString _uriForPage(PdfFile file, PdfCosString uri) {
    final link = Uri.tryParse(utf8.decode(uri.bytes, allowMalformed: true));
    if (link == null || link.hasScheme) return uri;
    final store = file.store;
    final catalog = store.asDict(store.xref.trailer['Root']);
    final settings = store.asDict(catalog?['URI']);
    final base = Uri.tryParse(pdfCosText(store.deref(settings?['Base'])) ?? '');
    if (base == null || !base.hasScheme) return uri;
    return PdfCosString(
      Uint8List.fromList(utf8.encode('${base.resolveUri(link)}')),
    );
  }

  void _placeOnPaper(
    PdfCosDict page,
    PdfPageInfo info,
    PdfPaperPlacement placement,
  ) {
    final paper = placement.paper;
    final w = paper?.width ?? info.width;
    final h = paper?.height ?? info.height;
    final landscape = placement.landscape ?? (info.width > info.height);
    final width = landscape ? math.max(w, h) : math.min(w, h);
    final height = landscape ? math.min(w, h) : math.max(w, h);
    if (!width.isFinite ||
        !height.isFinite ||
        width < 1 ||
        height < 1 ||
        info.width < 1 ||
        info.height < 1) {
      throw ArgumentError(
        'Paper and page dimensions must be positive and finite',
      );
    }
    final margin = placement.margin.clamp(
      0.0,
      math.min(width, height) / 2 - 0.5,
    );
    final areaWidth = width - 2 * margin;
    final areaHeight = height - 2 * margin;
    final scale =
        placement.scale ??
        math.min(
          1.0,
          math.min(areaWidth / info.width, areaHeight / info.height),
        );
    if (!scale.isFinite || scale <= 0) {
      throw ArgumentError('Page scale must be positive and finite');
    }
    final dx = (width - info.width * scale) / 2;
    final dy = (height - info.height * scale) / 2;
    final crop = info.cropBox;
    final (a, b, c, d, tx, ty) = switch (info.rotate) {
      90 => (0, -1, 1, 0, -crop.lly, crop.urx),
      180 => (-1, 0, 0, -1, crop.urx, crop.ury),
      270 => (0, 1, -1, 0, crop.ury, -crop.llx),
      _ => (1, 0, 0, 1, -crop.llx, -crop.lly),
    };
    (double, double) mapPoint(double x, double y) =>
        (scale * (a * x + c * y + tx) + dx, scale * (b * x + d * y + ty) + dy);
    String n(num value) => value.toStringAsFixed(6);
    PdfCosRef stream(String text) => PdfCosRef(
      _put(PdfCosStream(PdfCosDict(), Uint8List.fromList(ascii.encode(text)))),
    );

    final matrix = [
      a * scale,
      b * scale,
      c * scale,
      d * scale,
      tx * scale + dx,
      ty * scale + dy,
    ].map(n).join(' ');
    final inset = math.max(margin, math.min(6.0, math.min(width, height) / 4));
    page['Contents'] = PdfCosArray(<PdfCos>[
      stream(
        'q ${n(margin)} ${n(margin)} ${n(areaWidth)} ${n(areaHeight)} re W n '
        '$matrix cm ${n(crop.llx)} ${n(crop.lly)} ${n(crop.width)} '
        '${n(crop.height)} re W n\n',
      ),
      ..._pageContents(page),
      stream(
        placement.border
            ? 'Q q 0 G 0.6 w ${n(inset)} ${n(inset)} '
                  '${n(width - 2 * inset)} ${n(height - 2 * inset)} re S Q\n'
            : 'Q\n',
      ),
    ]);
    final paperBox = _box(PdfBox(llx: 0, lly: 0, urx: width, ury: height));
    page['MediaBox'] = paperBox;
    page['CropBox'] = paperBox;
    for (final key in ['Rotate', 'BleedBox', 'TrimBox', 'ArtBox', 'UserUnit']) {
      page.values.remove(key);
    }

    final annots = page['Annots'];
    final annotations = annots is PdfCosRef ? _bodies[annots.id] : annots;
    if (annotations is! PdfCosArray) return;
    page['Annots'] = PdfCosArray([
      for (final entry in annotations.items)
        if (_asDict(entry) case final annot?)
          PdfCosRef(_put(_placedAnnotation(annot, mapPoint))),
    ]);
  }

  PdfCosDict _placedAnnotation(
    PdfCosDict source,
    (double, double) Function(double, double) mapPoint,
  ) {
    final copy = PdfCosDict(Map.of(source.values));
    final rect = source['Rect'];
    if (rect is PdfCosArray &&
        rect.items.length == 4 &&
        rect.items.every((value) => pdfCosNumber(value) != null)) {
      final values = rect.items.map((value) => pdfCosNumber(value)!).toList();
      final (x0, y0) = mapPoint(values[0], values[1]);
      final (x1, y1) = mapPoint(values[2], values[3]);
      copy['Rect'] = _box(
        PdfBox(
          llx: math.min(x0, x1),
          lly: math.min(y0, y1),
          urx: math.max(x0, x1),
          ury: math.max(y0, y1),
        ),
      );
    }
    PdfCosArray? points(PdfCos? value) {
      final array = value is PdfCosRef ? _bodies[value.id] : value;
      if (array is! PdfCosArray || array.items.length.isOdd) return null;
      final result = <PdfCos>[];
      for (var i = 0; i < array.items.length; i += 2) {
        final x = pdfCosNumber(array.items[i]);
        final y = pdfCosNumber(array.items[i + 1]);
        if (x == null || y == null) return null;
        final (px, py) = mapPoint(x, y);
        result.addAll([PdfCosReal(px), PdfCosReal(py)]);
      }
      return PdfCosArray(result);
    }

    for (final key in ['QuadPoints', 'Vertices', 'L', 'CL']) {
      final mapped = points(source[key]);
      if (mapped != null) copy[key] = mapped;
    }
    final inkRef = source['InkList'];
    final ink = inkRef is PdfCosRef ? _bodies[inkRef.id] : inkRef;
    if (ink is PdfCosArray) {
      copy['InkList'] = PdfCosArray([
        for (final stroke in ink.items) points(stroke) ?? stroke,
      ]);
    }
    return copy;
  }

  int blank(PdfGraftSlot slot, int? reserved) {
    if (!slot.width.isFinite ||
        !slot.height.isFinite ||
        slot.width < 1 ||
        slot.height < 1 ||
        slot.width > 14400 ||
        slot.height > 14400) {
      throw ArgumentError('Blank page dimensions must be 1–14400 points');
    }
    final int contentId = _next++;
    _bodies[contentId] = PdfCosStream(
      PdfCosDict(<String, PdfCos>{}),
      Uint8List(0),
    );
    final int id = reserved ?? _next++;
    final angle = PdfPageView.normalizeQuarter(slot.extraRotate);
    _bodies[id] = PdfCosDict(<String, PdfCos>{
      'Type': const PdfCosName('Page'),
      'Parent': const PdfCosRef(_pagesId),
      'MediaBox': PdfCosArray(<PdfCos>[
        const PdfCosReal(0),
        const PdfCosReal(0),
        PdfCosReal(slot.width),
        PdfCosReal(slot.height),
      ]),
      'Resources': PdfCosDict(),
      'Contents': PdfCosRef(contentId),
      if (angle != 0) 'Rotate': PdfCosInt(angle),
    });
    return id;
  }

  Uint8List finish(List<int> kids, String version, Set<PdfFile> sources) {
    final form = organize ? _forms.finish() : null;
    final layers = organize ? _OrganizedLayers.build(this, sources) : null;
    final BytesBuilder out = BytesBuilder(copy: false);
    out.add(utf8.encode('%PDF-$version\n%\xE2\xE3\xCF\xD3\n'));
    final Map<int, int> xref = <int, int>{};
    void obj(int id, PdfCos body) {
      xref[id] = out.length;
      out.add(utf8.encode('$id 0 obj\n'));
      out.add(PdfCosWrite.encode(body));
      out.add(utf8.encode('\nendobj\n'));
      _checkOutputSize(out.length);
    }

    obj(
      _pagesId,
      PdfCosDict(<String, PdfCos>{
        'Type': const PdfCosName('Pages'),
        'Kids': PdfCosArray(<PdfCos>[for (final int id in kids) PdfCosRef(id)]),
        'Count': PdfCosInt(kids.length),
      }),
    );
    obj(
      _catalogId,
      PdfCosDict(<String, PdfCos>{
        'Type': const PdfCosName('Catalog'),
        'Pages': const PdfCosRef(_pagesId),
        'AcroForm': ?form,
        'OCProperties': ?layers,
      }),
    );
    final List<int> ids = _bodies.keys.toList()..sort();
    for (final int id in ids) {
      obj(id, _bodies[id]!);
    }
    final int xrefAt = out.length;
    final int size = _next;
    final StringBuffer table = StringBuffer('xref\n0 $size\n');
    table.write('0000000000 65535 f \n');
    for (int id = 1; id < size; id++) {
      final int at = xref[id] ?? 0;
      table.write('${at.toString().padLeft(10, '0')} 00000 n \n');
    }
    table.write(
      'trailer\n<</Size $size/Root 1 0 R>>\nstartxref\n$xrefAt\n%%EOF\n',
    );
    out.add(utf8.encode(table.toString()));
    _checkOutputSize(out.length);
    return out.takeBytes();
  }

  void _checkOutputSize(int length) {
    if (organize && length > PdfPageGraft.maxOrganizedOutputBytes) {
      throw StateError('The organized PDF exceeds the 256 MiB file limit');
    }
  }

  PdfCos _rewrite(PdfCosStore store, PdfCos value) {
    if (value is PdfCosRef) {
      return _take(store, value);
    }
    if (value is PdfCosDict) {
      return _rewriteDict(store, value);
    }
    if (value is PdfCosArray) {
      return PdfCosArray(<PdfCos>[
        for (final PdfCos item in value.items) _rewrite(store, item),
      ]);
    }
    if (value is PdfCosStream) {
      return PdfCosStream(_rewriteDict(store, value.dict), value.raw);
    }
    return value;
  }

  PdfCosDict _rewriteDict(
    PdfCosStore store,
    PdfCosDict dict, {
    Set<String> skip = const <String>{'Parent', 'P'},
  }) {
    final PdfCosDict out = PdfCosDict();
    dict.values.forEach((String key, PdfCos item) {
      if (skip.contains(key) &&
          !(organize &&
              key == 'P' &&
              _OrganizedLayers.isMembershipDictionary(store, dict))) {
        return;
      }
      out[key] = _rewrite(store, item);
    });
    return out;
  }

  PdfCos _take(PdfCosStore store, PdfCosRef ref) {
    final key = (store, ref);
    final int? hit = _ids[key];
    if (hit != null) {
      return PdfCosRef(hit);
    }
    if (_ids.length >= 8000) {
      throw StateError('page graft exceeded 8000 objects');
    }
    final obj = store.get(ref);
    if (organize && obj is PdfCosDict) {
      final type = pdfCosName(store.deref(obj['Type']));
      if (type == 'Page' || type == 'Pages' || type == 'Catalog') {
        final target = _sourcePageRefs[(store, ref.id)];
        return target == null ? const PdfCosNull() : PdfCosRef(target);
      }
    }
    final int neu = _next++;
    _ids[key] = neu;
    _bodies[neu] = obj == null ? const PdfCosNull() : _rewrite(store, obj);
    return PdfCosRef(neu);
  }

  PdfCos? _inheritedResources(PdfCosStore store, PdfCosDict page) {
    PdfCos? node = page['Parent'];
    var guard = 0;
    while (node != null && guard++ < 32) {
      final PdfCosDict? dict = store.asDict(node);
      if (dict == null) {
        return null;
      }
      final PdfCos? resources = dict['Resources'];
      if (resources != null) {
        return resources;
      }
      node = dict['Parent'];
    }
    return null;
  }

  int? _stampFontId;
  final _embeddedFontIds = Map<Uint8List, int>.identity();
  int? _savePageState;
  int? _restorePageState;

  int _embedFace(Uint8List bytes) {
    final SfntFont face = SfntFont.parse(bytes);
    final int fileId = _put(
      PdfCosStream(
        PdfCosDict(<String, PdfCos>{'Length1': PdfCosInt(bytes.length)}),
        bytes,
      ),
    );
    final int units = face.unitsPerEm <= 0 ? 1000 : face.unitsPerEm;
    int pdf(int value) => (value * 1000 / units).round();
    final List<PdfCos> widths = <PdfCos>[];
    for (int gid = 1; gid < face.numGlyphs && gid < 4096; gid++) {
      widths
        ..add(PdfCosInt(gid))
        ..add(PdfCosArray(<PdfCos>[PdfCosInt(pdf(face.advanceWidth(gid)))]));
    }
    final int descriptorId = _put(
      PdfCosDict(<String, PdfCos>{
        'Type': const PdfCosName('FontDescriptor'),
        'FontName': const PdfCosName('QudsStamp'),
        'Flags': const PdfCosInt(4),
        'FontBBox': PdfCosArray(<PdfCos>[
          PdfCosInt(pdf(face.xMin)),
          PdfCosInt(pdf(face.yMin)),
          PdfCosInt(pdf(face.xMax)),
          PdfCosInt(pdf(face.yMax)),
        ]),
        'ItalicAngle': const PdfCosInt(0),
        'Ascent': PdfCosInt(pdf(face.ascender)),
        'Descent': PdfCosInt(pdf(face.descender)),
        'CapHeight': PdfCosInt(pdf(face.capHeight)),
        'StemV': const PdfCosInt(80),
        'FontFile2': PdfCosRef(fileId),
      }),
    );
    final int cidId = _put(
      PdfCosDict(<String, PdfCos>{
        'Type': const PdfCosName('Font'),
        'Subtype': const PdfCosName('CIDFontType2'),
        'BaseFont': const PdfCosName('QudsStamp'),
        'CIDSystemInfo': PdfCosDict(<String, PdfCos>{
          'Registry': PdfCosString(Uint8List.fromList(utf8.encode('Adobe'))),
          'Ordering': PdfCosString(Uint8List.fromList(utf8.encode('Identity'))),
          'Supplement': const PdfCosInt(0),
        }),
        'FontDescriptor': PdfCosRef(descriptorId),
        'DW': const PdfCosInt(500),
        'W': PdfCosArray(widths),
        'CIDToGIDMap': const PdfCosName('Identity'),
      }),
    );
    return _put(
      PdfCosDict(<String, PdfCos>{
        'Type': const PdfCosName('Font'),
        'Subtype': const PdfCosName('Type0'),
        'BaseFont': const PdfCosName('QudsStamp'),
        'Encoding': const PdfCosName('Identity-H'),
        'DescendantFonts': PdfCosArray(<PdfCos>[PdfCosRef(cidId)]),
      }),
    );
  }

  void _applyCrop(PdfCosDict page, PdfPageInfo info, PdfGraftSlot slot) {
    if (slot.cropLeft == 0 &&
        slot.cropBottom == 0 &&
        slot.cropRight == 0 &&
        slot.cropTop == 0) {
      return;
    }
    if ([
      slot.cropLeft,
      slot.cropBottom,
      slot.cropRight,
      slot.cropTop,
    ].any((inset) => !inset.isFinite || inset < 0)) {
      throw ArgumentError('Crop insets must be finite and nonnegative');
    }
    final PdfBox box = info.cropBox;
    final double llx = box.llx + slot.cropLeft;
    final double lly = box.lly + slot.cropBottom;
    final double urx = box.urx - slot.cropRight;
    final double ury = box.ury - slot.cropTop;
    if (![llx, lly, urx, ury].every((coordinate) => coordinate.isFinite) ||
        urx - llx < 1 ||
        ury - lly < 1) {
      throw ArgumentError('crop leaves no visible page');
    }
    page['CropBox'] = PdfCosArray(<PdfCos>[
      PdfCosReal(llx),
      PdfCosReal(lly),
      PdfCosReal(urx),
      PdfCosReal(ury),
    ]);
  }

  void _appendOverlay(
    PdfCosDict page,
    PdfPageInfo info,
    String overlay,
    PdfGraftSlot slot,
  ) {
    if (!slot.overlayOpacity.isFinite) {
      throw ArgumentError('Overlay opacity must be finite');
    }
    final embedded = slot.embeddedFont;
    final font = embedded == null
        ? (_stampFontId ??= _put(
            PdfCosDict({
              'Type': const PdfCosName('Font'),
              'Subtype': const PdfCosName('Type1'),
              'BaseFont': const PdfCosName('Helvetica'),
              'Encoding': const PdfCosName('WinAnsiEncoding'),
            }),
          ))
        : _embeddedFontIds.putIfAbsent(embedded, () => _embedFace(embedded));
    final alpha = slot.overlayOpacity.clamp(0.0, 1.0);
    final form = _put(
      PdfCosStream(
        PdfCosDict({
          'Type': const PdfCosName('XObject'),
          'Subtype': const PdfCosName('Form'),
          'BBox': _box(info.mediaBox),
          'Resources': PdfCosDict({
            'Font': PdfCosDict({'QzF': PdfCosRef(font)}),
            'ExtGState': PdfCosDict({
              'QzG': PdfCosDict({
                'Type': const PdfCosName('ExtGState'),
                'ca': PdfCosReal(alpha),
                'CA': PdfCosReal(alpha),
              }),
            }),
          }),
        }),
        Uint8List.fromList(utf8.encode(overlay)),
      ),
    );
    final resources = _privateDict(page, 'Resources');
    final xObjects = _privateDict(resources, 'XObject');
    var name = 'QzOverlay';
    for (var suffix = 1; xObjects[name] != null; suffix++) {
      name = 'QzOverlay$suffix';
    }
    xObjects[name] = PdfCosRef(form);
    final contents = _pageContents(page);
    final paint = _overlayStream('q /$name Do Q\n');
    page['Contents'] = contents.isEmpty
        ? PdfCosRef(paint)
        : PdfCosArray([
            PdfCosRef(_savePageState ??= _overlayStream('q\n')),
            ...contents,
            PdfCosRef(_restorePageState ??= _overlayStream('Q\n')),
            PdfCosRef(paint),
          ]);
  }

  /// Page content streams execute as one sequence, even through an indirect array.
  List<PdfCos> _pageContents(PdfCosDict page) {
    final content = page['Contents'];
    final resolved = content is PdfCosRef ? _bodies[content.id] : content;
    if (resolved is PdfCosArray) return resolved.items;
    if (resolved is PdfCosStream && content != null) return [content];
    return const [];
  }

  int _overlayStream(String source) => _put(
    PdfCosStream(PdfCosDict(), Uint8List.fromList(ascii.encode(source))),
  );

  PdfCosDict _privateDict(PdfCosDict parent, String key) {
    final PdfCosDict source = _asDict(parent[key]) ?? PdfCosDict();
    final PdfCosDict copy = PdfCosDict(Map<String, PdfCos>.of(source.values));
    parent[key] = copy;
    return copy;
  }

  PdfCosDict? _asDict(PdfCos? value) {
    if (value is PdfCosDict) {
      return value;
    }
    if (value is PdfCosRef) {
      final PdfCos? body = _bodies[value.id];
      if (body is PdfCosDict) {
        return body;
      }
    }
    return null;
  }

  int _put(PdfCos body) {
    final int id = _next++;
    _bodies[id] = body;
    return id;
  }

  PdfCosArray _box(PdfBox box) {
    return PdfCosArray(<PdfCos>[
      PdfCosReal(box.llx),
      PdfCosReal(box.lly),
      PdfCosReal(box.urx),
      PdfCosReal(box.ury),
    ]);
  }
}
