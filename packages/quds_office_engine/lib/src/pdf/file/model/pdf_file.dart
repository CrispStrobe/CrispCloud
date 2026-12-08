import 'dart:convert';
import 'dart:typed_data';

import '../../../fonts/sfnt_parser.dart';
import '../cos/pdf_cos.dart';
import '../cos/pdf_cos_reader.dart';
import '../cos/pdf_open_error.dart';
import '../cos/pdf_search_budget.dart';
import '../cos/pdf_store.dart';
import '../cos/pdf_xref.dart';
import '../crypto/pdf_security.dart';
import '../decode/pdf_cms.dart';
import '../interp/pdf_decoded_image_cache.dart';
import '../interp/pdf_display_list.dart';
import '../interp/pdf_interpreter.dart';
import '../io/pdf_form_preview.dart';
import '../io/pdf_markup_appearance.dart';
import '../tools/pdf_page_graft.dart';
import 'pdf_annot.dart';
import 'pdf_extra.dart';
import 'pdf_form.dart';
import 'pdf_metadata_xmp.dart';
import 'pdf_optional_content.dart';
import 'pdf_page_info.dart';

part 'pdf_deferred_display_list.dart';
part 'pdf_struct_tree.dart';
part 'pdf_layer_configurations.dart';
part 'pdf_signature_policy.dart';

/// Opened PDF file (ISO 32000). Parallel to OOXML models — not the writer.
class PdfFile {
  /// Maximum supported number of pages in a PDF.
  static const maxPageCount = 10000;

  /// Maximum supported size of a PDF in bytes.
  static const maxSourceBytes = 256 * 1024 * 1024;

  /// PdfFile API.
  PdfFile._({
    required this.originalBytes,
    required this.version,
    required this.store,
    required this._namedDestinations,
    required this.info,
    required this._sourceXmp,
    required this._pages,
    required this.outline,
    required List<PdfPageLabelRange> pageLabelRanges,
    required this.form,
    required this.permissions,
    required this.encrypted,
    required this.catalogObjectId,
    required this.pagesObjectId,
    required this.infoObjectId,
    required this.layers,
    required this._layerCatalog,
    required this.embeddedFiles,
    this.structTree,
    this.viewerPrefs = const PdfViewerPrefs(),
  }) : _sourceOutline = outline,
       _sourceInfo = info,
       _sourcePageLabelRanges = pageLabelRanges,
       _pageLabelRanges = pageLabelRanges;

  /// Original file bytes (for incremental save).
  Uint8List originalBytes;

  /// Header version, e.g. `1.7`.
  String version;

  /// store API.
  PdfCosStore store;

  /// info API.
  PdfDocInfo info;
  PdfDocInfo _sourceInfo;
  PdfMetadataXmp? _sourceXmp;

  /// outline API.
  PdfOutlineNode? outline;
  PdfOutlineNode? _sourceOutline;
  List<PdfPageLabelRange> _sourcePageLabelRanges;
  List<PdfPageLabelRange> _pageLabelRanges;

  /// form API.
  PdfAcroForm form;

  /// permissions API.
  PdfSecurity? permissions;

  /// encrypted API.
  bool encrypted;

  /// Catalog object number (`trailer /Root`).
  int catalogObjectId;

  /// `/Pages` tree object number.
  int pagesObjectId;

  /// Trailer `/Info` object number when present.
  int? infoObjectId;

  /// Optional content groups.
  List<PdfLayer> layers;
  _LayerCatalog _layerCatalog;
  var _activeLayerConfiguration = 0;

  /// Available optional-content configurations in document order.
  List<PdfLayerConfiguration> get layerConfigurations => _layerCatalog.options;

  /// Index of the active view configuration. Zero is the document default.
  int get activeLayerConfiguration => _activeLayerConfiguration;

  /// Layer rows in the active configuration's display order.
  List<PdfLayerOrderEntry> get layerOrder =>
      _layerCatalog.order(_activeLayerConfiguration);

  /// Embedded files (not loaded until listed).
  List<PdfEmbeddedFile> embeddedFiles;

  /// Tagged structure when `/StructTreeRoot` is present (PDF/UA read).
  PdfStructNode? structTree;

  /// Catalog `/ViewerPreferences`.
  PdfViewerPrefs viewerPrefs;

  /// Face used when generating FreeText / Tx `/AP` streams.
  SfntFont? appearanceFont;

  /// Page-tree mutations need a `/Kids` rewrite.
  var treeDirty = false;

  /// Info dictionary was edited.
  var infoDirty = false;

  /// Content-removal redaction rectangles (extract filter).
  final List<PdfRedactRect> redactions = <PdfRedactRect>[];

  final List<PdfPageRec> _pages;
  final _decodedImages = PdfDecodedImageCache();
  _NamedPdfDestinations _namedDestinations;
  var _nextAnnotId = 1;

  /// Accept a small amount of producer preamble before the `%PDF-` header.
  /// Some archives prepend blank lines or a byte-order marker.
  static Uint8List _trimLeadingNoise(Uint8List bytes) {
    if (bytes.length >= 5 &&
        bytes[0] == 0x25 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x44 &&
        bytes[3] == 0x46 &&
        bytes[4] == 0x2D) {
      return bytes;
    }
    final int limit = bytes.length - 5 < 4096 ? bytes.length - 5 : 4096;
    for (var i = 1; i <= limit; i++) {
      if (bytes[i] == 0x25 &&
          bytes[i + 1] == 0x50 &&
          bytes[i + 2] == 0x44 &&
          bytes[i + 3] == 0x46 &&
          bytes[i + 4] == 0x2D) {
        return Uint8List.sublistView(bytes, i);
      }
    }
    return bytes;
  }

  /// open API.
  static PdfFile open(Uint8List bytes, {String? password}) {
    if (bytes.length > maxSourceBytes) {
      throw const PdfOpenException(PdfOpenError.limit, 'File too large');
    }
    final Uint8List source = _trimLeadingNoise(bytes);
    final PdfCosReader reader = PdfCosReader(source);
    final String version = reader.readHeaderVersion();
    final PdfXrefTable xref = PdfXref.parse(source, reader);
    PdfSecurity? security;
    final PdfCos? encryptRef = xref.trailer['Encrypt'];
    if (encryptRef != null && encryptRef is! PdfCosNull) {
      final PdfCosStore probe = PdfCosStore(
        bytes: source,
        xref: xref,
        reader: reader,
      );
      final PdfCosDict? enc = probe.asDict(encryptRef);
      if (enc == null) {
        throw const PdfOpenException(
          PdfOpenError.unsupportedHandler,
          'Invalid encryption dictionary',
        );
      }
      final PdfCos? idArr = xref.trailer['ID'];
      final PdfCos? id0 = idArr is PdfCosArray && idArr.items.isNotEmpty
          ? idArr.items.first
          : null;
      security = PdfSecurity.open(enc, id0, password: password);
    }
    final PdfCosStore store = PdfCosStore(
      bytes: source,
      xref: xref,
      reader: reader,
      security: security,
    );
    PdfCosDict? catalog = store.asDict(xref.trailer['Root']);
    if (catalog == null) {
      for (final PdfXrefEntry entry in xref.entries.values) {
        if (!entry.inUse) {
          continue;
        }
        final PdfCosDict? dict = store.asDict(PdfCosRef(entry.id, entry.gen));
        if (pdfCosName(dict?['Type']) == 'Catalog') {
          catalog = dict;
          break;
        }
      }
    }
    if (catalog == null) {
      throw const PdfOpenException(PdfOpenError.badXref, 'Missing catalog');
    }
    final List<PdfPageRec> pages = <PdfPageRec>[];
    _walkPages(store, catalog['Pages'], pages, _Inherit.empty, 0);
    if (pages.length > maxPageCount) {
      throw const PdfOpenException(PdfOpenError.limit, 'Too many pages');
    }
    final pageLabelRanges = _readPageLabelRanges(store, catalog, pages.length);
    _applyPageLabels(pages, pageLabelRanges);
    final namedDestinations = _NamedPdfDestinations(store, catalog);
    final metadata = _readInfo(store, xref.trailer, catalog);
    final PdfOutlineNode? outline = _readOutline(
      store,
      namedDestinations,
      catalog['Outlines'],
      pages,
    );
    final PdfAcroForm form = _readForm(store, catalog['AcroForm'], pages);
    final PdfCos? rootRef = xref.trailer['Root'];
    final PdfCos? pagesRef = catalog['Pages'];
    final PdfCos? infoRef = xref.trailer['Info'];
    final layerCatalog = _LayerCatalog.read(store, catalog);
    final PdfFile file = PdfFile._(
      originalBytes: source,
      version: version,
      store: store,
      namedDestinations: namedDestinations,
      info: metadata.info,
      sourceXmp: metadata.xmp,
      pages: pages,
      outline: outline,
      pageLabelRanges: pageLabelRanges,
      form: form,
      permissions: security,
      encrypted: security != null,
      catalogObjectId: rootRef is PdfCosRef ? rootRef.id : 1,
      pagesObjectId: pagesRef is PdfCosRef ? pagesRef.id : 0,
      infoObjectId: infoRef is PdfCosRef ? infoRef.id : null,
      layers: layerCatalog.activate(0),
      layerCatalog: layerCatalog,
      embeddedFiles: _readEmbedded(store, catalog),
      structTree: _PdfStructTreeReader.read(store, catalog, pages),
      viewerPrefs: _readViewerPrefs(store, catalog),
    );
    for (final PdfPageRec rec in pages) {
      rec.annots = _readAnnots(
        store,
        rec.dict,
        pages,
        file,
        rec.info.cropBox,
        namedDestinations,
      );
    }
    return file;
  }

  /// Extracts embedded page text for search without loading display media,
  /// actions, annotations, attachments or embedded font programs.
  ///
  /// Password-protected and out-of-budget files have no search projection.
  static String searchText(Uint8List bytes, {int maxTextCodeUnits = 65536}) {
    final budget = PdfSearchBudget(maxTextCodeUnits.clamp(1, 65536));
    if (bytes.length > 1024 * 1024 || maxTextCodeUnits < 1) budget.exceeded();
    final reader = PdfCosReader(bytes, searchBudget: budget);
    reader.readHeaderVersion();
    final xref = PdfXref.parse(bytes, reader);
    if (xref.trailer['Encrypt'] != null) {
      throw const PdfOpenException(PdfOpenError.encrypted);
    }
    final store = PdfCosStore(bytes: bytes, xref: xref, reader: reader);
    final catalog = store.asDict(xref.trailer['Root']);
    if (catalog == null || pdfCosName(catalog['Type']) != 'Catalog') {
      throw const PdfOpenException(PdfOpenError.badXref, 'Missing catalog');
    }
    final pages = <PdfPageRec>[];
    _walkPages(store, catalog['Pages'], pages, _Inherit.empty, 0);
    final interpreter = PdfInterpreter(
      store,
      maxFormDepth: 8,
      layers: _LayerCatalog.read(store, catalog).activate(0),
    );
    final out = StringBuffer();
    for (final page in pages) {
      final display = interpreter.interpret(
        page: page.info,
        pageDict: page.dict,
        hotspots: const [],
      );
      if (display.failed) {
        throw const PdfOpenException(
          PdfOpenError.badXref,
          'Unsupported page content',
        );
      }
      final text = display.plainText;
      if (text.isEmpty) continue;
      if (out.isNotEmpty) {
        budget.text(1);
        out.writeln();
      }
      out.write(text);
    }
    return out.toString();
  }

  /// pageCount API.
  int get pageCount => _pages.length;

  /// Physical indices whose printed page label matches the supplied text.
  /// An exact label takes priority over a match after trimming pasted spaces.
  Iterable<int> matchingPageLabels(String input) sync* {
    final trimmed = input.trim();
    if (trimmed.isEmpty) return;
    var found = false;
    for (final (index, page) in _pages.indexed) {
      if (page.info.label == input) {
        found = true;
        yield index;
      }
    }
    if (!found && input != trimmed) {
      for (final (index, page) in _pages.indexed) {
        if (page.info.label == trimmed) yield index;
      }
    }
  }

  /// Resolves a displayed label or a one-based physical page number.
  /// Duplicate labels resolve to their first page for callers needing a
  /// single result. Use [matchingPageLabels] to present all candidates.
  int? resolvePageLabel(String input, {bool physical = false}) {
    if (!physical) {
      final match = matchingPageLabels(input).firstOrNull;
      if (match != null) return match;
    }
    final number = _parsePageNumber(input);
    return number != null && number >= 1 && number <= pageCount
        ? number - 1
        : null;
  }

  /// Resolves an explicit signed offset from a zero-based physical page.
  int? resolveRelativePage(String input, {required int from}) {
    if (from < 0 || from >= pageCount) return null;
    final step = _parsePageNumber(input, relative: true);
    return step != null && step >= -from && step < pageCount - from
        ? from + step
        : null;
  }

  static int? _parsePageNumber(String input, {bool relative = false}) {
    final normalized = String.fromCharCodes(
      input.trim().runes.map(
        (rune) => switch (rune) {
          >= 0x0660 && <= 0x0669 => rune - 0x0660 + 0x30,
          >= 0x06f0 && <= 0x06f9 => rune - 0x06f0 + 0x30,
          0x2212 => 0x2d,
          _ => rune,
        },
      ),
    );
    final pattern = relative ? _relativePageNumber : _absolutePageNumber;
    return pattern.hasMatch(normalized) ? int.tryParse(normalized) : null;
  }

  static final _absolutePageNumber = RegExp(r'^[0-9]+$');
  static final _relativePageNumber = RegExp(r'^[+-][0-9]+$');

  /// Finds named local destinations from the name tree and legacy dictionary.
  /// Prefix matches precede substring matches. Checks up to 256 matching
  /// entries so malformed destinations cannot overwhelm the search.
  Iterable<({String name, PdfDestination destination})> findNamedDestinations(
    String input,
  ) sync* {
    final query = input.trim().toLowerCase();
    var remaining = 256;
    for (final prefix in [true, false]) {
      for (final name in _namedDestinations.names) {
        final folded = name.toLowerCase();
        if (prefix
            ? !folded.startsWith(query)
            : folded.startsWith(query) || !folded.contains(query)) {
          continue;
        }
        if (remaining-- == 0) return;
        if (resolveNamedDestination(name) case final destination?) {
          yield (name: name, destination: destination);
        }
      }
      if (query.isEmpty) return;
    }
  }

  /// Resolves a named destination to a page and view in this document.
  PdfDestination? resolveNamedDestination(String name) {
    final value = _namedDestinations.lookup(name, preferTree: true);
    return resolveLocalDestination(value);
  }

  /// Resolves an explicit or named COS destination within this document.
  PdfDestination? resolveLocalDestination(PdfCos? value) =>
      _dest(store, _namedDestinations, value, _pages).destination;

  /// Whether this PDF can accept navigation metadata changes.
  bool get canEditNavigation {
    if (_pages.isEmpty) return false;
    return _canEditCatalog;
  }

  bool get _canEditCatalog {
    final root = store.xref.trailer['Root'];
    if (encrypted ||
        permissions?.canModify == false ||
        root is! PdfCosRef ||
        root.id != catalogObjectId) {
      return false;
    }
    final catalog = store.asDict(root);
    return catalog != null && store.asDict(catalog['Perms'])?['DocMDP'] == null;
  }

  /// Whether document properties can be safely synchronized and saved.
  bool get canEditMetadata =>
      _canEditCatalog &&
      (_sourceXmp != null ||
          store.asDict(store.xref.trailer['Root'])?['Metadata'] == null);

  /// Pending changes to standard Info fields. Empty values remove a key.
  Map<String, String> get documentInfoChanges => {
    for (final field in _changedMetadataFields)
      field.infoKey: field.valueIn(info),
  };

  Iterable<PdfMetadataField> get _changedMetadataFields => PdfMetadataField
      .values
      .where((field) => field.valueIn(info) != field.valueIn(_sourceInfo));

  /// Whether the catalog default language differs from the saved source.
  bool get documentLanguageChanged => info.language != _sourceInfo.language;

  /// The current XMP packet, including changes awaiting incremental save.
  String get documentXmp {
    final changed = _changedMetadataFields;
    return changed.isEmpty
        ? _sourceInfo.xmp
        : PdfMetadataXmp.update(_sourceXmp, info, changed);
  }

  /// Read-only access to the parsed XMP for file-level inspection.
  ///
  /// Ordinary opens reuse the packet parsed while loading document properties.
  PdfMetadataXmp? get parsedDocumentXmp {
    final changed = _changedMetadataFields;
    return changed.isEmpty
        ? _sourceXmp
        : PdfMetadataXmp.parse(PdfMetadataXmp.update(_sourceXmp, info, changed));
  }

  /// Whether a replacement bookmark tree needs writing.
  bool get outlineDirty => !identical(outline, _sourceOutline);

  /// Whether replacement page-label rules need writing.
  bool get pageLabelsDirty =>
      !identical(_pageLabelRanges, _sourcePageLabelRanges);

  /// Current immutable page label rules. An empty list means physical numbering.
  List<PdfPageLabelRange> get pageLabelRanges => _pageLabelRanges;

  /// Returns the page-label rule anchored at the requested physical page.
  PdfPageLabelRange pageLabelRuleAt(int index) {
    RangeError.checkValidIndex(index, _pages);
    return _pageLabelRuleAt(_pageLabelRanges, index);
  }

  /// Replaces the document outline. [root] is a container for the top-level
  /// bookmarks. An empty or null root removes the outline from the catalog.
  bool replaceOutline(PdfOutlineNode? root) {
    if (!canEditNavigation || identical(root, outline)) return false;
    final path = Set<PdfOutlineNode>.identity();
    var count = -1; // The root container is not a visible bookmark.
    void validate(PdfOutlineNode node, int depth) {
      if (depth > 64 || ++count > 4096 || !path.add(node)) {
        throw ArgumentError('Invalid or oversized PDF bookmark tree');
      }
      final destination = node.destination;
      final page = node.pageIndex;
      if (node.title.length > PdfOutlineNode.maxTitleLength ||
          (page != null && (page < 0 || page >= pageCount)) ||
          [
            destination?.left,
            node.destY,
            destination?.right,
            destination?.bottom,
            destination?.zoom,
          ].whereType<double>().any(
            (value) => !value.isFinite || value.abs() > 1e15,
          )) {
        throw ArgumentError('Invalid PDF bookmark title or destination');
      }
      for (final child in node.children) {
        validate(child, depth + 1);
      }
      path.remove(node);
    }

    final replacement = root == null || root.children.isEmpty ? null : root;
    if (replacement != null) validate(replacement, 0);
    if (_sameOutline(outline, replacement)) return false;
    outline = _sameOutline(_sourceOutline, replacement)
        ? _sourceOutline
        : replacement;
    return true;
  }

  static bool _sameOutline(PdfOutlineNode? first, PdfOutlineNode? second) {
    if (identical(first, second)) return true;
    if (first == null ||
        second == null ||
        first.title != second.title ||
        first.pageIndex != second.pageIndex ||
        first.destY != second.destY ||
        first.destination != second.destination ||
        first.uri != second.uri ||
        first.isOpen != second.isOpen ||
        first.children.length != second.children.length ||
        !identical(first.sourceDictionary, second.sourceDictionary)) {
      return false;
    }
    for (var index = 0; index < first.children.length; index++) {
      if (!_sameOutline(first.children[index], second.children[index])) {
        return false;
      }
    }
    return true;
  }

  /// Sets the whole document's page-label rules. An empty list resets numbering.
  bool replacePageLabelRanges(List<PdfPageLabelRange> ranges) {
    if (!canEditNavigation) return false;
    final replacement = _canonicalPageLabels(ranges, pageCount);
    if (_samePageLabels(
      replacement,
      _canonicalPageLabels(_pageLabelRanges, pageCount),
    )) {
      return false;
    }
    _pageLabelRanges =
        _samePageLabels(
          replacement,
          _canonicalPageLabels(
            _sourcePageLabelRanges,
            pageCount,
            validate: false,
          ),
        )
        ? _sourcePageLabelRanges
        : replacement;
    _applyPageLabels(_pages, _pageLabelRanges);
    return true;
  }

  /// Returns the rules for changing the zero-based inclusive [first] to [last]
  /// range. The labels of pages outside the selected range are retained.
  List<PdfPageLabelRange> pageLabelRangesFor(
    int first,
    int last, {
    required PdfPageLabelStyle style,
    String prefix = '',
    int start = 1,
  }) {
    RangeError.checkValidRange(first, last + 1, pageCount);
    if (first > last) throw ArgumentError('Page label range is empty');
    if (style != PdfPageLabelStyle.prefixOnly &&
        (start < 1 ||
            start > style.maximumOrdinal ||
            last - first > style.maximumOrdinal - start)) {
      throw ArgumentError('Page label range exceeds its numbering style');
    }
    final next = last + 1;
    final following = _pageLabelRuleAt(_pageLabelRanges, next);
    return _canonicalPageLabels([
      for (final rule in _pageLabelRanges)
        if (rule.pageIndex < first || rule.pageIndex > next) rule,
      PdfPageLabelRange(
        pageIndex: first,
        style: style,
        prefix: prefix,
        start: start,
      ),
      if (next < pageCount) following,
    ], pageCount);
  }

  static PdfPageLabelRange _pageLabelRuleAt(
    List<PdfPageLabelRange> ranges,
    int index,
  ) {
    var low = 0;
    var high = ranges.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (ranges[mid].pageIndex <= index) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    final rule = low == 0
        ? const PdfPageLabelRange(pageIndex: 0)
        : ranges[low - 1];
    return PdfPageLabelRange(
      pageIndex: index,
      style: rule.style,
      prefix: rule.prefix,
      start: rule.style == PdfPageLabelStyle.prefixOnly
          ? 1
          : rule.start + index - rule.pageIndex,
    );
  }

  static bool _samePageLabels(
    List<PdfPageLabelRange> first,
    List<PdfPageLabelRange> second,
  ) {
    if (first.length != second.length) return false;
    for (var index = 0; index < first.length; index++) {
      if (first[index] != second[index]) return false;
    }
    return true;
  }

  static List<PdfPageLabelRange> _canonicalPageLabels(
    List<PdfPageLabelRange> source,
    int pageCount, {
    bool validate = true,
  }) {
    if (source.isEmpty) return const [];
    final ordered = source.toList()
      ..sort((a, b) => a.pageIndex.compareTo(b.pageIndex));
    final result = <PdfPageLabelRange>[
      if (ordered.first.pageIndex > 0) const PdfPageLabelRange(pageIndex: 0),
    ];
    var previousIndex = -1;
    for (var index = 0; index < ordered.length; index++) {
      final rule = ordered[index];
      if (validate &&
          (rule.pageIndex <= previousIndex ||
              rule.pageIndex >= pageCount ||
              (rule.style != PdfPageLabelStyle.prefixOnly &&
                  (rule.start < 1 || rule.start > 0x7fffffff)) ||
              rule.prefix.length > PdfPageLabelRange.maxPrefixLength)) {
        throw ArgumentError('Invalid PDF page label rule');
      }
      previousIndex = rule.pageIndex;
      final previous = result.lastOrNull;
      if (previous != null &&
          previous.style == rule.style &&
          previous.prefix == rule.prefix &&
          (rule.style == PdfPageLabelStyle.prefixOnly ||
              previous.start + rule.pageIndex - previous.pageIndex ==
                  rule.start)) {
        continue;
      }
      result.add(
        rule.style == PdfPageLabelStyle.prefixOnly
            ? PdfPageLabelRange(
                pageIndex: rule.pageIndex,
                style: rule.style,
                prefix: rule.prefix,
              )
            : rule,
      );
    }
    return result.length == 1 &&
            result.single == const PdfPageLabelRange(pageIndex: 0)
        ? const []
        : List.unmodifiable(result);
  }

  /// pageAt API.
  PdfPageInfo pageAt(int index) =>
      _pages[index.clamp(0, _pages.isEmpty ? 0 : _pages.length - 1)].info;

  /// pageRec API.
  PdfPageRec pageRec(int index) =>
      _pages[index.clamp(0, _pages.isEmpty ? 0 : _pages.length - 1)];

  /// pageRecs API.
  List<PdfPageRec> get pageRecs => _pages;

  /// pageDict API.
  PdfCosDict pageDict(int index) => _pages[index].dict;

  /// isDirty API.
  bool get isDirty =>
      treeDirty ||
      infoDirty ||
      outlineDirty ||
      pageLabelsDirty ||
      form.fields.any((field) => field.isDirty) ||
      _pages.any((PdfPageRec p) => p.dirty);

  /// annotsOn API.
  List<PdfAnnot> annotsOn(int index) {
    final annots = _pages[index].annots;
    if (annots.every(
      (annot) => annot.flags & 34 == 0 && annot.optionalContent == null,
    )) {
      return annots;
    }
    final states = _visibleLayerStates();
    return [
      for (final annot in annots)
        if (annot.flags & 34 == 0 &&
            pdfOptionalContentVisible(store, annot.optionalContent, states))
          annot,
    ];
  }

  /// displayList API.
  PdfDisplayList displayList(int pageIndex) =>
      _displayList(pageIndex, printing: false);

  /// Paint operations for a permitted print job. Applies printable
  /// annotation flags and the active configuration's print usage rules.
  PdfDisplayList printDisplayList(int pageIndex) {
    if (printQuality == PdfPrintQuality.denied || redactions.isNotEmpty) {
      throw UnsupportedError('This PDF does not permit printing');
    }
    RangeError.checkValidIndex(pageIndex, _pages, 'pageIndex');
    return _displayList(pageIndex, printing: true);
  }

  PdfDisplayList _displayList(
    int pageIndex, {
    required bool printing,
    bool paintImages = true,
  }) {
    final index = pageIndex.clamp(0, _pages.length - 1);
    final PdfPageRec rec = _pages[index];
    final List<PdfHotspot> spots = <PdfHotspot>[
      for (final PdfAnnot annot
          in printing || !paintImages ? const <PdfAnnot>[] : annotsOn(index))
        if (annot.uri != null ||
            annot.goToPage != null ||
            annot.layerAction != null)
          PdfHotspot(
            rect: annot.rect,
            action: PdfLinkAction(
              uri: annot.uri,
              pageIndex: annot.goToPage,
              destY: annot.goToY,
              destination: annot.destination,
              layerAction: annot.layerAction,
              kind: annot.layerAction != null
                  ? PdfLinkKind.layer
                  : annot.uri != null
                  ? PdfLinkKind.uri
                  : PdfLinkKind.goTo,
            ),
            annotId: annot.id,
          ),
    ];
    try {
      final preview = form.fields.any((field) => field.isDirty)
          ? PdfFormPreview.forPage(
              store,
              form,
              index,
              nextObjectId,
              appearanceFont,
            )
          : store;
      return PdfInterpreter(
        preview,
        layers: layers,
        printing: printing,
        paintImages: paintImages,
        decodedImages: identical(preview, store) ? _decodedImages : null,
        layerStates: printing ? _printLayerStates() : null,
      ).interpret(
        page: rec.info,
        pageDict: _annotationPage(rec),
        hotspots: spots,
      );
    } on Exception catch (error) {
      return PdfDisplayList(
        page: rec.info,
        ops: const <PdfPaintOp>[],
        runs: const <PdfTextRun>[],
        hotspots: spots,
        error: error.toString(),
        issues: error is PdfOpenException && error.error == PdfOpenError.limit
            ? const {PdfPageRenderIssue.contentLimit}
            : const {PdfPageRenderIssue.interpreterFailure},
      );
    }
  }

  PdfCosDict _annotationPage(PdfPageRec rec) {
    bool needsMarkup(PdfAnnot annot) =>
        !annot.hasAppearance && PdfMarkupAppearance.supports(annot.subtype);
    if (!rec.dirty && !rec.annots.any(needsMarkup)) return rec.dict;
    final items = <PdfCos>[];
    for (final annot in rec.annots) {
      final ref = switch (annot.objectId) {
        final int id => PdfCosRef(id, store.xref.entries[id]?.gen ?? 0),
        _ => null,
      };
      if (needsMarkup(annot) && annot.rect.width > 0 && annot.rect.height > 0) {
        items.add(
          PdfCosDict({
            'Rect': PdfMarkupAppearance.annotationRect(
              annot.rect,
              rec.info.cropBox,
            ),
            'F': PdfCosInt(annot.flags),
            'OC': ?annot.optionalContent,
            'AP': PdfCosDict({'N': PdfMarkupAppearance.draw(annot)}),
          }),
        );
      } else if (ref != null) {
        items.add(ref);
      } else if (annot.directSource case final source?) {
        items.add(source);
      }
    }
    return PdfCosDict({...rec.dict.values, 'Annots': PdfCosArray(items)});
  }

  Map<int, bool> _visibleLayerStates() => {
    for (final layer in layers)
      if (layer.matchesIntent) ?layer.objectId: layer.visible,
  };

  Map<int, bool> _printLayerStates() {
    final states = _visibleLayerStates();
    final overrides = _layerCatalog.usage(_activeLayerConfiguration, 'Print');
    for (final entry in overrides.entries) {
      if (states.containsKey(entry.key)) states[entry.key] = entry.value;
    }
    return states;
  }

  /// displayLists API.
  List<PdfDisplayList> displayLists() => <PdfDisplayList>[
    for (int i = 0; i < _pages.length; i++) displayList(i),
  ];

  /// Creates page lists whose geometry is available before interpreting
  /// content. Optionally prepares the page where the viewer will start.
  List<PdfDisplayList> deferredDisplayLists({int? initialPage}) {
    final first = initialPage == null || _pages.isEmpty
        ? null
        : initialPage.clamp(0, _pages.length - 1);
    return [
      for (var index = 0; index < _pages.length; index++)
        if (index == first)
          displayList(index)
        else
          deferredDisplayList(index),
    ];
  }

  /// One page with geometry available before its content is interpreted.
  DeferredPdfDisplayList deferredDisplayList(int index) =>
      DeferredPdfDisplayList._(file: this, page: _pages[index].info);

  /// addAnnot API.
  PdfAnnot addAnnot(int pageIndex, PdfAnnot annot) {
    final PdfPageRec rec = _pages[pageIndex.clamp(0, _pages.length - 1)];
    final PdfAnnot next = PdfAnnot(
      id: _nextAnnotId++,
      subtype: annot.subtype,
      rect: annot.rect,
      quads: annot.quads,
      contents: annot.contents,
      color: annot.color,
      uri: annot.uri,
      goToPage: annot.goToPage,
      goToY: annot.goToY,
      destination: annot.destination,
      ink: annot.ink,
      fieldName: annot.fieldName,
      flags: annot.flags,
    );
    rec.annots.add(next);
    rec.dirty = true;
    return next;
  }

  /// removeAnnot API.
  bool removeAnnot(int pageIndex, int annotId) {
    final PdfPageRec rec = _pages[pageIndex.clamp(0, _pages.length - 1)];
    final int before = rec.annots.length;
    rec.annots.removeWhere((PdfAnnot a) => a.id == annotId);
    if (rec.annots.length == before) return false;
    rec.dirty = true;
    return true;
  }

  /// Restores an annotation removed by an edit, with its original identity.
  void restoreAnnot(int pageIndex, int index, PdfAnnot annot) {
    final rec = _pages[pageIndex];
    if (rec.annots.any((existing) => existing.id == annot.id)) return;
    rec.annots.insert(index.clamp(0, rec.annots.length), annot);
    rec.dirty = true;
  }

  /// markDirty API.
  void markDirty(int pageIndex) {
    _pages[pageIndex.clamp(0, _pages.length - 1)].dirty = true;
  }

  /// dirtyPages API.
  List<PdfPageRec> get dirtyPages =>
      _pages.where((PdfPageRec p) => p.dirty).toList();

  /// nextObjectId API.
  int get nextObjectId {
    var max = 0;
    for (final int id in store.xref.entries.keys) {
      if (id > max) {
        max = id;
      }
    }
    return max + 1;
  }

  /// insertPage API.
  void insertBlankPage(
    int index, {
    double width = 595.28,
    double height = 841.89,
  }) {
    if (redactions.isNotEmpty) {
      throw UnsupportedError(
        'Page insertion requires clearing pending redactions',
      );
    }
    final int at = index.clamp(0, _pages.length);
    final oldCount = pageCount;
    final PdfPageInfo info = PdfPageInfo(
      index: at,
      mediaBox: PdfBox(llx: 0, lly: 0, urx: width, ury: height),
      cropBox: PdfBox(llx: 0, lly: 0, urx: width, ury: height),
    );
    _pages.insert(
      at,
      PdfPageRec(
        info: info,
        dict: PdfCosDict(),
        annots: <PdfAnnot>[],
        dirty: true,
        pendingContent: Uint8List(0),
      ),
    );
    treeDirty = true;
    _reindex();
    _refreshStructTree();
    if (canEditNavigation) {
      final before = _pageLabelRanges;
      if (before.isNotEmpty) {
        _setPageLabelsAfterPageEdit([
          for (final rule in before)
            if (rule.pageIndex < at) rule,
          PdfPageLabelRange(pageIndex: at, start: at + 1),
          if (at < oldCount)
            _rebasePageLabel(_pageLabelRuleAt(before, at), at + 1),
          for (final rule in before)
            if (rule.pageIndex > at) _rebasePageLabel(rule, rule.pageIndex + 1),
        ]);
      }
      _setOutlineAfterPageEdit((page) => page < at ? page : page + 1);
    }
  }

  /// deletePage API.
  void deletePage(int index) {
    if (redactions.isNotEmpty) {
      throw UnsupportedError(
        'Page deletion requires clearing pending redactions',
      );
    }
    if (_pages.length <= 1) {
      return;
    }
    final at = index.clamp(0, _pages.length - 1);
    _pages.removeAt(at);
    treeDirty = true;
    _reindex();
    _refreshStructTree();
    if (canEditNavigation) {
      final before = _pageLabelRanges;
      if (before.isNotEmpty) {
        _setPageLabelsAfterPageEdit([
          for (final rule in before)
            if (rule.pageIndex < at) rule,
          if (at < pageCount)
            _rebasePageLabel(_pageLabelRuleAt(before, at + 1), at),
          for (final rule in before)
            if (rule.pageIndex > at + 1)
              _rebasePageLabel(rule, rule.pageIndex - 1),
        ]);
      }
      _setOutlineAfterPageEdit(
        (page) => page == at ? null : (page < at ? page : page - 1),
      );
    }
    if (_pages.isNotEmpty) {
      _pages.first.dirty = true;
    }
  }

  void _refreshStructTree() {
    if (structTree == null) return;
    final catalog = store.asDict(store.xref.trailer['Root']);
    if (catalog != null) {
      structTree = _PdfStructTreeReader.read(
        store,
        catalog,
        _pages,
        language: info.language,
      );
    }
  }

  static PdfPageLabelRange _rebasePageLabel(
    PdfPageLabelRange rule,
    int newIndex,
  ) {
    final isPhysical =
        rule.style == PdfPageLabelStyle.decimal &&
        rule.prefix.isEmpty &&
        rule.start == rule.pageIndex + 1;
    return PdfPageLabelRange(
      pageIndex: newIndex,
      style: rule.style,
      prefix: rule.prefix,
      start: isPhysical ? newIndex + 1 : rule.start,
    );
  }

  void _setPageLabelsAfterPageEdit(List<PdfPageLabelRange> rules) {
    final replacement = _canonicalPageLabels(rules, pageCount, validate: false);
    _pageLabelRanges = _samePageLabels(replacement, _sourcePageLabelRanges)
        ? _sourcePageLabelRanges
        : replacement;
    _applyPageLabels(_pages, _pageLabelRanges);
  }

  void _setOutlineAfterPageEdit(int? Function(int) pageMap) {
    final root = outline;
    if (root == null) return;
    final shifted = _remapOutline(root, pageMap);
    if (!_sameOutline(root, shifted)) {
      outline = _sameOutline(_sourceOutline, shifted)
          ? _sourceOutline
          : shifted;
    }
  }

  static PdfOutlineNode _remapOutline(
    PdfOutlineNode node,
    int? Function(int) pageMap, {
    bool keepSource = true,
  }) {
    final children = [
      for (final child in node.children)
        _remapOutline(child, pageMap, keepSource: keepSource),
    ];
    final page = node.pageIndex;
    final targetPage = page == null ? null : pageMap(page);
    if (keepSource && page == targetPage) {
      for (var index = 0; index < children.length; index++) {
        if (!identical(children[index], node.children[index])) {
          return node.copyWith(children: children);
        }
      }
      return node;
    }

    final target = node.destination;
    return PdfOutlineNode(
      title: node.title,
      uri: node.uri,
      destination: targetPage == null
          ? null
          : PdfDestination(
              pageIndex: targetPage,
              mode:
                  target?.mode ??
                  (node.destY == null
                      ? PdfDestinationMode.fit
                      : PdfDestinationMode.xyz),
              left: target?.left,
              top: node.destY,
              right: target?.right,
              bottom: target?.bottom,
              zoom: target?.zoom,
            ),
      sourceDictionary: keepSource && targetPage != null
          ? node.sourceDictionary
          : null,
      isOpen: node.isOpen,
      children: children,
    );
  }

  /// rotatePage API.
  void rotatePage(int index, int degrees) {
    final PdfPageRec rec = _pages[index.clamp(0, _pages.length - 1)];
    rec.info = PdfPageInfo(
      index: rec.info.index,
      mediaBox: rec.info.mediaBox,
      cropBox: rec.info.cropBox,
      bleedBox: rec.info.bleedBox,
      trimBox: rec.info.trimBox,
      artBox: rec.info.artBox,
      rotate: ((rec.info.rotate + degrees) % 360 + 360) % 360,
      label: rec.info.label,
    );
    rec.dirty = true;
  }

  /// Updates the supplied editable properties. An empty value clears its field.
  bool setInfo({
    String? title,
    String? author,
    String? subject,
    String? keywords,
    String? creator,
    String? language,
  }) => replaceDocumentInfo(
    info.copyWith(
      title: title,
      author: author,
      subject: subject,
      keywords: keywords,
      creator: creator,
      language: language,
    ),
  );

  /// Replaces editable document properties, preserving the original producer,
  /// dates and other source metadata. Returns false when no change can apply.
  bool replaceDocumentInfo(PdfDocInfo next) {
    if (!canEditMetadata) return false;
    var changed = false;
    for (final field in PdfMetadataField.values) {
      final value = field.valueIn(next);
      if (value == field.valueIn(info)) continue;
      if (value != field.valueIn(_sourceInfo) &&
          !PdfDocInfo.isValidText(value)) {
        return false;
      }
      changed = true;
    }
    if (next.language != info.language) {
      if (next.language != _sourceInfo.language &&
          !PdfDocInfo.isValidLanguage(next.language)) {
        return false;
      }
      changed = true;
    }
    if (!changed) return false;
    final languageChanged = next.language != info.language;
    info = _sourceInfo.copyWith(
      title: next.title,
      author: next.author,
      subject: next.subject,
      keywords: next.keywords,
      creator: next.creator,
      language: next.language,
    );
    infoDirty = _changedMetadataFields.isNotEmpty || documentLanguageChanged;
    if (languageChanged) _refreshStructTree();
    if (!infoDirty) info = _sourceInfo;
    return true;
  }

  /// appendPages API. Grafts both files so fonts and images survive.
  void appendPages(PdfFile other) {
    if (other.pageCount == 0) {
      return;
    }
    final oldCount = pageCount;
    final sourceInfo = info;
    final left = outline;
    final right = other.outline;
    final keepNavigation = !encrypted && !other.encrypted;
    final labels = [
      ..._pageLabelRanges,
      if (other._pageLabelRanges.isEmpty ||
          other._pageLabelRanges.first.pageIndex > 0)
        PdfPageLabelRange(pageIndex: oldCount, start: oldCount + 1),
      for (final rule in other._pageLabelRanges)
        _rebasePageLabel(rule, oldCount + rule.pageIndex),
    ];
    final Uint8List bytes = PdfPageGraft.write(<PdfGraftSlot>[
      for (int i = 0; i < pageCount; i++) PdfGraftSlot.page(this, i),
      for (int i = 0; i < other.pageCount; i++) PdfGraftSlot.page(other, i),
    ]);
    _adopt(PdfFile.open(bytes));
    // A graft is a new document. Carry draft properties from its first input
    // without inheriting that input's conformance or historical metadata.
    setInfo(
      title: PdfDocInfo.isValidText(sourceInfo.title) ? sourceInfo.title : null,
      author: PdfDocInfo.isValidText(sourceInfo.author)
          ? sourceInfo.author
          : null,
      subject: PdfDocInfo.isValidText(sourceInfo.subject)
          ? sourceInfo.subject
          : null,
      keywords: PdfDocInfo.isValidText(sourceInfo.keywords)
          ? sourceInfo.keywords
          : null,
      creator: PdfDocInfo.isValidText(sourceInfo.creator)
          ? sourceInfo.creator
          : null,
      language: PdfDocInfo.isValidLanguage(sourceInfo.language)
          ? sourceInfo.language
          : null,
    );
    if (keepNavigation) {
      _setPageLabelsAfterPageEdit(labels);
      final children = [
        if (left != null)
          ..._remapOutline(left, (page) => page, keepSource: false).children,
        if (right != null)
          ..._remapOutline(
            right,
            (page) => oldCount + page,
            keepSource: false,
          ).children,
      ];
      if (children.isNotEmpty) {
        outline = PdfOutlineNode(title: '', children: children);
      }
    }
  }

  /// mergeFrom API. Same graft as [appendPages].
  void mergeFrom(PdfFile other) => appendPages(other);

  void _adopt(PdfFile src) {
    final SfntFont? keepFont = appearanceFont;
    originalBytes = src.originalBytes;
    version = src.version;
    store = src.store;
    _decodedImages.clear();
    _namedDestinations = src._namedDestinations;
    info = src.info;
    _sourceInfo = src._sourceInfo;
    _sourceXmp = src._sourceXmp;
    outline = src.outline;
    _sourceOutline = src._sourceOutline;
    _sourcePageLabelRanges = src._sourcePageLabelRanges;
    _pageLabelRanges = src._pageLabelRanges;
    form = src.form;
    permissions = src.permissions;
    encrypted = src.encrypted;
    catalogObjectId = src.catalogObjectId;
    pagesObjectId = src.pagesObjectId;
    infoObjectId = src.infoObjectId;
    layers = src.layers;
    _layerCatalog = src._layerCatalog;
    _activeLayerConfiguration = src._activeLayerConfiguration;
    embeddedFiles = src.embeddedFiles;
    structTree = src.structTree;
    viewerPrefs = src.viewerPrefs;
    appearanceFont = keepFont ?? src.appearanceFont;
    _pages
      ..clear()
      ..addAll(src._pages);
    treeDirty = false;
    infoDirty = false;
    redactions
      ..clear()
      ..addAll(src.redactions);
    _nextAnnotId = src._nextAnnotId;
  }

  /// extractPages API. Copies page resources; indices may repeat a page.
  Uint8List extractPages(List<int> indices) {
    if (encrypted) {
      throw UnsupportedError('Extraction from encrypted PDFs is unsupported');
    }
    return PdfPageGraft.write(_pageSlots(indices));
  }

  /// Printing allowed by the document's security handler.
  PdfPrintQuality get printQuality =>
      permissions?.printQuality ??
      (encrypted ? PdfPrintQuality.denied : PdfPrintQuality.full);

  /// Prepares an in-memory PDF for a full-quality print job.
  Uint8List printPages(List<int> indices) {
    if (printQuality != PdfPrintQuality.full) {
      throw UnsupportedError('PDF permissions forbid full-quality printing');
    }
    if (encrypted) {
      PdfPageGraft.checkFormSource(this);
      PdfPageGraft.checkOptionalContent(this);
    }
    return PdfPageGraft.write(
      _pageSlots(indices),
      organize: encrypted,
      forPrinting: true,
    );
  }

  List<PdfGraftSlot> _pageSlots(List<int> indices) => <PdfGraftSlot>[
    for (final int i in indices)
      if (i >= 0 && i < _pages.length) PdfGraftSlot.page(this, i),
  ];

  /// Writes selected vector pages onto paper for printing or PDF export.
  Uint8List placePagesOnPaper(List<int> indices, PdfPaperPlacement placement) {
    if (encrypted) {
      throw UnsupportedError(
        'Page placement from encrypted PDFs is unsupported',
      );
    }
    return PdfPageGraft.write([
      for (final index in indices)
        PdfGraftSlot.page(this, index, placement: placement),
    ]);
  }

  /// Applies a configuration to the current view without editing the PDF.
  bool selectLayerConfiguration(int index) {
    if (index < 0 ||
        index >= layerConfigurations.length ||
        index == _activeLayerConfiguration) {
      return false;
    }
    layers = _layerCatalog.activate(index, previous: index == 0 ? const [] : layers);
    _activeLayerConfiguration = index;
    return true;
  }

  /// Whether a manual toggle can change a layer without violating its policy.
  bool canSetLayerVisible(int objectId, bool visible) {
    final layer = layers.where((item) => item.objectId == objectId).firstOrNull;
    return layer != null && _canChangeLayer(layer, visible);
  }

  /// Updates a manually selectable layer and its radio peers.
  bool setLayerVisible(int objectId, bool visible) {
    final layer = layers
        .where((layer) => layer.objectId == objectId)
        .firstOrNull;
    return layer != null && _changeLayer(layer, visible, manual: true);
  }

  /// Toggle a layer by list index. Re-interpret via [displayList].
  bool setLayerVisibleAt(int index, bool visible) =>
      index >= 0 &&
      index < layers.length &&
      _changeLayer(layers[index], visible, manual: true);

  /// Restore the visibility established when the active configuration loaded.
  bool resetLayers() {
    var changed = false;
    for (final layer in layers) {
      if (layer.visible != layer.visibleByDefault) {
        layer.visible = layer.visibleByDefault;
        changed = true;
      }
    }
    return changed;
  }

  /// Applies a local SetOCGState link without interpreting action chains.
  bool applyLayerAction(PdfLayerAction action) {
    final byId = {for (final layer in layers) ?layer.objectId: layer};
    if (action.changes.any((change) => !byId.containsKey(change.objectId))) {
      return false;
    }
    var changed = false;
    for (final step in action.changes) {
      final layer = byId[step.objectId]!;
      final visible = switch (step.change) {
        PdfLayerChange.on => true,
        PdfLayerChange.off => false,
        PdfLayerChange.toggle => !layer.visible,
      };
      final updated = _changeLayer(
        layer,
        visible,
        manual: false,
        preserveRadio: action.preserveRadioGroups,
      );
      changed = updated || changed;
    }
    return changed;
  }

  bool _canChangeLayer(PdfLayer layer, bool visible) =>
      !layer.locked &&
      layer.matchesIntent &&
      (!visible ||
          layer.radioGroups.isEmpty ||
          !layers.any(
            (peer) =>
                !identical(peer, layer) &&
                peer.locked &&
                peer.visible &&
                peer.radioGroups.any(layer.radioGroups.contains),
          ));

  bool _changeLayer(
    PdfLayer layer,
    bool visible, {
    required bool manual,
    bool preserveRadio = true,
  }) {
    if (manual && !_canChangeLayer(layer, visible)) return false;
    final peers = visible && preserveRadio && layer.radioGroups.isNotEmpty
        ? [
            for (final peer in layers)
              if (!identical(peer, layer) &&
                  peer.visible &&
                  peer.radioGroups.any(layer.radioGroups.contains))
                peer,
          ]
        : const <PdfLayer>[];
    final changed = layer.visible != visible || peers.isNotEmpty;
    for (final peer in peers) {
      peer.visible = false;
    }
    layer.visible = visible;
    return changed;
  }

  /// Records a redaction annotation and, when requested, a pending mask for
  /// an isolated raster export. The source stream is left intact.
  void redactRect(
    int pageIndex,
    PdfRect rect, {
    PdfRedactMode mode = PdfRedactMode.visual,
  }) {
    RangeError.checkValidIndex(pageIndex, _pages, 'pageIndex');
    if (!rect.x.isFinite ||
        !rect.y.isFinite ||
        !rect.width.isFinite ||
        !rect.height.isFinite ||
        rect.width <= 0 ||
        rect.height <= 0) {
      throw ArgumentError.value(
        rect,
        'rect',
        'Expected a finite nonempty region',
      );
    }
    addAnnot(
      pageIndex,
      PdfAnnot(id: 0, subtype: 'Redact', rect: rect, color: 0xFF000000),
    );
    if (mode == PdfRedactMode.removeContent) {
      redactions.add(PdfRedactRect(pageIndex: pageIndex, rect: rect));
    }
  }

  /// signatures API — ByteRange coverage plus CMS `messageDigest` when present.
  List<PdfSignatureInfo> get signatures {
    final List<PdfSignatureInfo> out = <PdfSignatureInfo>[];
    for (final PdfFormField field in form.fields) {
      if (field.type != 'Sig') {
        continue;
      }
      final PdfCosDict? widget = field.objectId == null
          ? null
          : store.asDict(PdfCosRef(field.objectId!));
      final PdfCosDict? value = widget == null
          ? null
          : store.asDict(widget['V']);
      out.add(
        PdfSignatureInfo(
          fieldName: field.name,
          status: _signatureStatus(value),
          byteRangeLength: _byteRangeCovered(value),
        ),
      );
    }
    return out;
  }

  /// Maximum number of signature fields inspected per document.
  static const maxSignatureInputs = 16;

  /// Largest PDF admitted to the in-memory signature verification path.
  static const maxSignatureSourceBytes = 64 * 1024 * 1024;

  /// Inputs for host verification of detached CMS signatures. A valid range
  /// omits exactly the signature dictionary's direct hexadecimal Contents.
  List<PdfSignatureInput> signatureInputs() {
    final history = <int, _PdfSignatureSnapshot?>{};
    return [
      for (final field
          in form.fields
              .where((field) => field.type == 'Sig')
              .take(maxSignatureInputs))
        _signatureInput(field, history),
    ];
  }

  PdfSignatureInput _signatureInput(
    PdfFormField field,
    Map<int, _PdfSignatureSnapshot?> history,
  ) {
    PdfSignatureInput result(PdfSignatureInputStatus status) =>
        PdfSignatureInput(fieldName: field.name, status: status);
    final malformed = result(PdfSignatureInputStatus.malformed);
    final unsupported = result(PdfSignatureInputStatus.unsupported);
    if (encrypted || originalBytes.length > maxSignatureSourceBytes) {
      return unsupported;
    }
    try {
      final fieldId = field.objectId;
      final fieldEntry = fieldId == null ? null : store.xref.entries[fieldId];
      if (fieldId == null || fieldEntry == null || !fieldEntry.inUse) {
        return malformed;
      }
      final widget = store.asDict(PdfCosRef(fieldId, fieldEntry.gen));
      final reference = widget?['V'];
      if (reference is! PdfCosRef) return unsupported;
      final entry = store.xref.entries[reference.id];
      if (entry == null ||
          !entry.inUse ||
          entry.gen != reference.gen ||
          entry.objectStreamId != null ||
          entry.offset <= 0 ||
          entry.offset >= originalBytes.length) {
        return malformed;
      }
      final limit = (entry.offset + 2 * 1024 * 1024).clamp(
        entry.offset,
        originalBytes.length,
      );
      final reader = PdfCosReader(
        Uint8List.sublistView(originalBytes, entry.offset, limit),
        searchBudget: PdfSearchBudget(0),
      );
      final object = reader.readSignatureObject(reference);
      if (object == null) return malformed;
      final dict = object.dictionary;
      final subfilter = pdfCosName(dict['SubFilter']);
      if (subfilter != 'adbe.pkcs7.detached' &&
          subfilter != 'ETSI.CAdES.detached') {
        return unsupported;
      }
      final range = dict['ByteRange'];
      if (range is! PdfCosArray ||
          range.items.length != 4 ||
          pdfCosInt(range.items[0]) != 0) {
        return malformed;
      }
      final start = pdfCosInt(range.items[1]) ?? -1;
      final end = pdfCosInt(range.items[2]) ?? -1;
      final trailing = pdfCosInt(range.items[3]) ?? -1;
      if (start <= entry.offset ||
          end <= start ||
          end > originalBytes.length ||
          trailing <= 0 ||
          trailing > originalBytes.length - end ||
          end - entry.offset > 2 * 1024 * 1024) {
        return malformed;
      }
      final signedEnd = end + trailing;
      if (object.start + entry.offset != start ||
          object.end + entry.offset != end ||
          object.objectEnd + entry.offset > signedEnd) {
        return malformed;
      }
      final contents = dict['Contents'];
      final cms = contents is PdfCosString
          ? PdfCms.unpad(contents.bytes)
          : null;
      if (cms == null) return unsupported;
      final revisions = store.xref.revisions;
      final historical = signedEnd != originalBytes.length;
      final revision = revisions.indexWhere(
        (section) => PdfXref.revisionEndsAt(originalBytes, section, signedEnd),
      );
      if (revisions.isEmpty ||
          !PdfXref.revisionEndsAt(
            originalBytes,
            revisions.first,
            originalBytes.length,
          )) {
        return historical
            ? result(PdfSignatureInputStatus.earlierRevision)
            : malformed;
      }
      var fieldName = field.name;
      _PdfSignatureSnapshot? snapshot;
      if (historical) {
        if (revision < 1 ||
            signedEnd > revisions[revision - 1].offset ||
            entry.offset >= revisions[revision].offset) {
          return result(PdfSignatureInputStatus.earlierRevision);
        }
        for (var index = 1; index <= revision; index++) {
          if (revisions[index].sectionEnd <= revisions[index].offset ||
              revisions[index].offset >= revisions[index - 1].offset) {
            return result(PdfSignatureInputStatus.earlierRevision);
          }
        }
        snapshot = history.putIfAbsent(
          signedEnd,
          () => _signatureRevision(signedEnd, revisions[revision].offset),
        );
        if (snapshot == null) {
          return result(PdfSignatureInputStatus.earlierRevision);
        }
        final previousField = snapshot.store.xref.entries[fieldId];
        final previousSignature = snapshot.store.xref.entries[reference.id];
        final signedField = snapshot.form.fields
            .where((item) => item.objectId == fieldId && item.type == 'Sig')
            .firstOrNull;
        if (signedField == null ||
            previousField?.gen != fieldEntry.gen ||
            previousField?.inUse != true ||
            previousSignature?.offset != entry.offset ||
            previousSignature?.gen != reference.gen ||
            previousSignature?.inUse != true ||
            snapshot.store.asDict(PdfCosRef(fieldId, fieldEntry.gen))?['V'] !=
                reference) {
          return result(PdfSignatureInputStatus.earlierRevision);
        }
        fieldName = signedField.name;
      } else if (revision != 0 || entry.offset >= revisions.first.offset) {
        return malformed;
      }
      return PdfSignatureInput(
        fieldName: fieldName,
        status: PdfSignatureInputStatus.ready,
        cms: cms,
        gapStart: start,
        gapEnd: end,
        signedEnd: signedEnd,
        laterRevisions: revision,
        modifications: _signatureModifications(
          dict,
          reference,
          snapshot,
          history,
        ),
      );
    } on PdfOpenException {
      return malformed;
    }
  }

  _PdfSignatureSnapshot? _signatureRevision(int end, int xrefOffset) {
    try {
      final bytes = Uint8List.sublistView(originalBytes, 0, end);
      final reader = PdfCosReader(bytes, searchBudget: PdfSearchBudget(0));
      final xref = PdfXref.parse(bytes, reader);
      if (xref.revisions.firstOrNull?.offset != xrefOffset ||
          xref.trailer['Encrypt'] != null) {
        return null;
      }
      final store = PdfCosStore(bytes: bytes, xref: xref, reader: reader);
      final catalog = store.asDict(xref.trailer['Root']);
      if (catalog == null || pdfCosName(catalog['Type']) != 'Catalog') {
        return null;
      }
      return _PdfSignatureSnapshot(store, catalog);
    } on PdfOpenException {
      return null;
    }
  }

  PdfSignatureStatus _signatureStatus(PdfCosDict? value) {
    if (value == null) {
      return PdfSignatureStatus.broken;
    }
    final String filter = pdfCosName(value['Filter']) ?? '';
    if (filter.isNotEmpty && !_knownSigFilters.contains(filter)) {
      return PdfSignatureStatus.unsupported;
    }
    final PdfCosArray? range = store.asArray(value['ByteRange']);
    if (range == null || range.items.length < 4) {
      return PdfSignatureStatus.broken;
    }
    final int a = pdfCosInt(range.items[0]) ?? -1;
    final int b = pdfCosInt(range.items[1]) ?? -1;
    final int c = pdfCosInt(range.items[2]) ?? -1;
    final int d = pdfCosInt(range.items[3]) ?? -1;
    final int len = originalBytes.length;
    if (a != 0 || b < 0 || c < a + b || d < 0 || c + d > len) {
      return PdfSignatureStatus.broken;
    }
    if (c + d != len) {
      return PdfSignatureStatus.broken;
    }
    final PdfCos? contents = value['Contents'];
    final Uint8List cms = contents is PdfCosString
        ? contents.bytes
        : Uint8List(0);
    final Uint8List signed = Uint8List(b + d);
    signed.setAll(0, originalBytes.sublist(a, a + b));
    signed.setAll(b, originalBytes.sublist(c, c + d));
    return PdfCms.verify(contents: cms, signedBytes: signed);
  }

  static int _byteRangeCovered(PdfCosDict? value) {
    final PdfCos? raw = value?['ByteRange'];
    if (raw is! PdfCosArray || raw.items.length < 4) {
      return 0;
    }
    return (pdfCosInt(raw.items[1]) ?? 0) + (pdfCosInt(raw.items[3]) ?? 0);
  }

  static const Set<String> _knownSigFilters = <String>{
    'Adobe.PPKLite',
    'Adobe.PPKMS',
    'ETSI.CAdES.detached',
  };

  /// pdfAProfile API — detection only; never a certification claim.
  String? get pdfAProfile {
    if (info.pdfAPart == null) {
      return null;
    }
    return 'PDF/A-${info.pdfAPart}${info.pdfAConformance ?? ''}';
  }

  /// incrementalSaveWarnsPdfA API.
  bool get incrementalSaveWarnsPdfA => info.pdfAPart != null;

  void _reindex() {
    for (int i = 0; i < _pages.length; i++) {
      final PdfPageRec rec = _pages[i];
      rec.info = PdfPageInfo(
        index: i,
        mediaBox: rec.info.mediaBox,
        cropBox: rec.info.cropBox,
        bleedBox: rec.info.bleedBox,
        trimBox: rec.info.trimBox,
        artBox: rec.info.artBox,
        rotate: rec.info.rotate,
        label: rec.info.label,
      );
    }
  }

  static void _walkPages(
    PdfCosStore store,
    PdfCos? node,
    List<PdfPageRec> out,
    _Inherit inherit,
    int depth, {
    PdfCos? resources,
  }) {
    final budget = store.reader.searchBudget;
    budget?.steps();
    if (depth > 64 || out.length > maxPageCount) {
      throw const PdfOpenException(PdfOpenError.limit);
    }
    final PdfCosDict? dict = store.asDict(node);
    if (dict == null) {
      return;
    }
    final _Inherit next = inherit.child(dict);
    final String type = pdfCosName(dict['Type']) ?? '';
    if (type == 'Page' ||
        (type.isEmpty && dict['Kids'] == null && dict['MediaBox'] != null)) {
      if (budget != null && out.length >= PdfSearchBudget.maxPages) {
        budget.exceeded();
      }
      final PdfBox media =
          next.media ?? const PdfBox(llx: 0, lly: 0, urx: 595.28, ury: 841.89);
      final PdfBox crop = next.crop ?? media;
      out.add(
        PdfPageRec(
          info: PdfPageInfo(
            index: out.length,
            mediaBox: media,
            cropBox: crop,
            bleedBox: next.bleed,
            trimBox: next.trim,
            artBox: next.art,
            rotate: next.rotate,
          ),
          dict: budget != null && dict['Resources'] == null && resources != null
              ? (PdfCosDict()
                  ..values.addAll(dict.values)
                  ..['Resources'] = resources)
              : dict,
          annots: <PdfAnnot>[],
          objectId: node is PdfCosRef ? node.id : null,
        ),
      );
      return;
    }
    final PdfCosArray? kids = store.asArray(dict['Kids']);
    if (kids == null) {
      return;
    }
    for (final PdfCos kid in kids.items) {
      _walkPages(
        store,
        kid,
        out,
        next,
        depth + 1,
        resources: budget == null ? null : dict['Resources'] ?? resources,
      );
    }
  }

  static List<PdfPageLabelRange> _readPageLabelRanges(
    PdfCosStore store,
    PdfCosDict catalog,
    int pageCount,
  ) {
    final root = catalog['PageLabels'];
    if (root == null || pageCount == 0) return const [];
    final ranges = <int, PdfCosDict>{};
    final visited = <PdfCosRef>{};
    var remainingNodes = 32768;
    var remainingEntries = 32768;
    void collect(PdfCos node, int depth) {
      if (depth > 32 || remainingNodes == 0 || remainingEntries == 0) return;
      remainingNodes--;
      if (node is PdfCosRef && !visited.add(node)) return;
      final dict = store.asDict(node);
      if (dict == null) return;
      final entries = store.asArray(dict['Nums'])?.items ?? const <PdfCos>[];
      for (var index = 0; index + 1 < entries.length; index += 2) {
        if (remainingEntries == 0) break;
        remainingEntries--;
        final key = store.deref(entries[index]);
        if (key is! PdfCosInt || key.value < 0 || key.value >= pageCount) {
          continue;
        }
        final spec = store.asDict(entries[index + 1]);
        if (spec != null) ranges[key.value] = spec;
      }
      if (depth == 32) return;
      for (final child
          in store.asArray(dict['Kids'])?.items ?? const <PdfCos>[]) {
        if (remainingNodes == 0 || remainingEntries == 0) break;
        collect(child, depth + 1);
      }
    }

    collect(root, 0);
    final starts = ranges.keys.toList()..sort();
    final parsed = <PdfPageLabelRange>[];
    for (final from in starts) {
      final spec = ranges[from]!;
      final style = switch (pdfCosName(store.deref(spec['S']))) {
        null => PdfPageLabelStyle.prefixOnly,
        'R' => PdfPageLabelStyle.upperRoman,
        'r' => PdfPageLabelStyle.lowerRoman,
        'A' => PdfPageLabelStyle.upperLetters,
        'a' => PdfPageLabelStyle.lowerLetters,
        _ => PdfPageLabelStyle.decimal,
      };
      final explicitStart = store.deref(spec['St']);
      // PDF integer values within the signed 32-bit range are portable.
      final start =
          explicitStart is PdfCosInt &&
              explicitStart.value >= 1 &&
              explicitStart.value <= 0x7fffffff
          ? explicitStart.value
          : 1;
      parsed.add(
        PdfPageLabelRange(
          pageIndex: from,
          style: style,
          prefix: pdfCosText(store.deref(spec['P'])) ?? '',
          start: start,
        ),
      );
    }
    return List.unmodifiable(parsed);
  }

  static void _applyPageLabels(
    List<PdfPageRec> pages,
    List<PdfPageLabelRange> ranges,
  ) {
    var range = -1;
    for (var index = 0; index < pages.length; index++) {
      if (range + 1 < ranges.length && ranges[range + 1].pageIndex == index) {
        range++;
      }
      final rule = range < 0 ? null : ranges[range];
      final label = rule == null
          ? ''
          : '${rule.prefix}'
                '${_pageLabelSuffix(rule.style, rule.start + index - rule.pageIndex)}';
      final page = pages[index];
      final info = page.info;
      if (info.label == label) continue;
      page.info = PdfPageInfo(
        index: info.index,
        mediaBox: info.mediaBox,
        cropBox: info.cropBox,
        bleedBox: info.bleedBox,
        trimBox: info.trimBox,
        artBox: info.artBox,
        rotate: info.rotate,
        label: label,
      );
    }
  }

  static String _pageLabelSuffix(PdfPageLabelStyle style, int number) {
    // Unusually large ordinals can otherwise expand to millions of letters.
    if (style == PdfPageLabelStyle.upperLetters ||
        style == PdfPageLabelStyle.lowerLetters) {
      final index = number - 1;
      final copies = index ~/ 26 + 1;
      if (copies > 256) return '$number';
      final first = style == PdfPageLabelStyle.upperLetters ? 65 : 97;
      return String.fromCharCode(first + index % 26) * copies;
    }
    if (style == PdfPageLabelStyle.upperRoman ||
        style == PdfPageLabelStyle.lowerRoman) {
      if (number >= 250000) return '$number';
      var remaining = number;
      final roman = StringBuffer();
      for (final (value, letter) in const [
        (1000, 'M'),
        (900, 'CM'),
        (500, 'D'),
        (400, 'CD'),
        (100, 'C'),
        (90, 'XC'),
        (50, 'L'),
        (40, 'XL'),
        (10, 'X'),
        (9, 'IX'),
        (5, 'V'),
        (4, 'IV'),
        (1, 'I'),
      ]) {
        roman.write(letter * (remaining ~/ value));
        remaining %= value;
      }
      final result = roman.toString();
      return style == PdfPageLabelStyle.lowerRoman
          ? result.toLowerCase()
          : result;
    }
    return style == PdfPageLabelStyle.prefixOnly ? '' : '$number';
  }

  static ({PdfDocInfo info, PdfMetadataXmp? xmp}) _readInfo(
    PdfCosStore store,
    PdfCosDict trailer,
    PdfCosDict catalog,
  ) {
    final dictionary = store.asDict(trailer['Info']);
    final ref = catalog['Metadata'];
    final metadata = ref == null
        ? null
        : store
              .streamResult(ref, maxOutputBytes: PdfMetadataXmp.maxPacketLength)
              .bytes;
    var packet = '';
    PdfMetadataXmp? xmp;
    if (metadata != null && metadata.length <= PdfMetadataXmp.maxPacketLength) {
      try {
        packet = _decodeXmp(metadata);
        xmp = PdfMetadataXmp.parse(packet);
      } on FormatException {
        packet = utf8.decode(metadata, allowMalformed: true);
      }
    }
    final (part, conformance) = xmp?.pdfAIdentification ?? (null, null);
    String? read(String key) => pdfCosText(store.deref(dictionary?[key]));
    String value(PdfMetadataField field) =>
        (part == '4' ? null : read(field.infoKey)) ?? xmp?.read(field) ?? '';
    return (
      info: PdfDocInfo(
        title: value(PdfMetadataField.title),
        author: value(PdfMetadataField.author),
        subject: value(PdfMetadataField.subject),
        keywords: value(PdfMetadataField.keywords),
        creator: value(PdfMetadataField.creator),
        producer: read('Producer') ?? xmp?.producer ?? '',
        language: pdfCosText(store.deref(catalog['Lang'])) ?? '',
        creationDate: read('CreationDate') ?? xmp?.creationDate ?? '',
        modificationDate: read('ModDate') ?? xmp?.modificationDate ?? '',
        xmp: packet,
        pdfAPart: part,
        pdfAConformance: conformance,
      ),
      xmp: xmp,
    );
  }

  static String _decodeXmp(Uint8List bytes) {
    if (bytes.length >= 2 &&
        ((bytes[0] == 0xfe && bytes[1] == 0xff) ||
            (bytes[0] == 0xff && bytes[1] == 0xfe))) {
      if (bytes.length.isOdd) {
        throw const FormatException('Odd XMP UTF-16 length');
      }
      final little = bytes[0] == 0xff;
      final data = ByteData.sublistView(bytes, 2);
      final units = <int>[];
      var needsLowSurrogate = false;
      for (var index = 0; index < data.lengthInBytes; index += 2) {
        final unit = data.getUint16(index, little ? Endian.little : Endian.big);
        if (needsLowSurrogate != (unit >= 0xdc00 && unit <= 0xdfff)) {
          throw const FormatException('Unpaired XMP UTF-16 surrogate');
        }
        needsLowSurrogate = unit >= 0xd800 && unit <= 0xdbff;
        units.add(unit);
      }
      if (needsLowSurrogate) {
        throw const FormatException('Unpaired XMP UTF-16 surrogate');
      }
      return String.fromCharCodes(units);
    }
    return utf8.decode(bytes);
  }

  static PdfOutlineNode? _readOutline(
    PdfCosStore store,
    _NamedPdfDestinations namedDestinations,
    PdfCos? outlines,
    List<PdfPageRec> pages,
  ) {
    final dict = store.asDict(outlines);
    if (dict == null) return null;
    final seen = Set<PdfCosDict>.identity()..add(dict);
    var remaining = 4096;

    List<PdfOutlineNode> readLevel(PdfCos? first, int depth) {
      if (depth > 64) return const [];
      final nodes = <PdfOutlineNode>[];
      var current = first;
      while (current != null && remaining > 0) {
        remaining--;
        final entry = store.asDict(current);
        if (entry == null || !seen.add(entry)) break;
        final action = _dest(
          store,
          namedDestinations,
          entry['Dest'] ?? entry['A'],
          pages,
        );
        nodes.add(
          PdfOutlineNode(
            title: pdfCosText(store.deref(entry['Title'])) ?? '',
            destination: action.destination,
            isOpen: (pdfCosInt(store.deref(entry['Count'])) ?? 0) >= 0,
            uri: action.uri,
            sourceDictionary: entry,
            children: readLevel(entry['First'], depth + 1),
          ),
        );
        current = entry['Next'];
      }
      return List.unmodifiable(nodes);
    }

    final children = readLevel(dict['First'], 0);
    return children.isEmpty
        ? null
        : PdfOutlineNode(title: '', children: children, sourceDictionary: dict);
  }

  static PdfLinkAction _dest(
    PdfCosStore store,
    _NamedPdfDestinations namedDestinations,
    PdfCos? dest,
    List<PdfPageRec> pages,
  ) {
    var value = store.deref(dest);
    Set<(String, bool)>? aliases;
    for (var depth = 0; depth <= 16; depth++) {
      if (value is PdfCosDict) {
        final action = pdfCosName(store.deref(value['S']));
        switch (action) {
          case 'URI':
            return PdfLinkAction(uri: pdfCosText(store.deref(value['URI'])));
          case 'GoToR':
            return PdfLinkAction(
              remoteFile: pdfCosText(store.deref(value['F'])),
              kind: PdfLinkKind.goToR,
            );
          case 'GoTo':
          case null:
            value = store.deref(value['D']);
            continue;
          default:
            return const PdfLinkAction(kind: PdfLinkKind.ignored);
        }
      }
      if (value is PdfCosName || value is PdfCosString) {
        final name = pdfCosName(value) ?? pdfCosText(value)!;
        final preferTree = value is PdfCosString;
        aliases ??= {};
        if (!aliases.add((name, preferTree))) break;
        final named = namedDestinations.lookup(name, preferTree: preferTree);
        if (named == null) return const PdfLinkAction(kind: PdfLinkKind.named);
        value = store.deref(named);
        continue;
      }
      if (value is PdfCosArray && value.items.isNotEmpty) {
        final pageIndex = _pageIndex(store, value.items.first, pages);
        if (pageIndex == null) break;
        return PdfLinkAction(
          destination: _readDestination(store, pageIndex, value.items),
          kind: PdfLinkKind.goTo,
        );
      }
      break;
    }
    return const PdfLinkAction(kind: PdfLinkKind.ignored);
  }

  static PdfDestination _readDestination(
    PdfCosStore store,
    int page,
    List<PdfCos> items,
  ) {
    double? coordinate(int index) {
      if (index >= items.length) return null;
      final value = pdfCosNumber(store.deref(items[index]));
      return value != null && value.isFinite ? value : null;
    }

    final type = items.length > 1 ? pdfCosName(store.deref(items[1])) : null;
    return switch (type) {
      'XYZ' => PdfDestination(
        pageIndex: page,
        left: coordinate(2),
        top: coordinate(3),
        zoom: switch (coordinate(4)) {
          final double zoom when zoom > 0 => zoom,
          _ => null,
        },
      ),
      'FitH' || 'FitBH' => PdfDestination(
        pageIndex: page,
        mode: type == 'FitH'
            ? PdfDestinationMode.fitH
            : PdfDestinationMode.fitBH,
        top: coordinate(2),
      ),
      'FitV' || 'FitBV' => PdfDestination(
        pageIndex: page,
        mode: type == 'FitV'
            ? PdfDestinationMode.fitV
            : PdfDestinationMode.fitBV,
        left: coordinate(2),
      ),
      'FitR' => PdfDestination(
        pageIndex: page,
        mode: PdfDestinationMode.fitR,
        left: coordinate(2),
        bottom: coordinate(3),
        right: coordinate(4),
        top: coordinate(5),
      ),
      'Fit' => PdfDestination(pageIndex: page, mode: PdfDestinationMode.fit),
      'FitB' => PdfDestination(pageIndex: page, mode: PdfDestinationMode.fitB),
      _ => PdfDestination(pageIndex: page),
    };
  }

  static int? _pageIndex(
    PdfCosStore store,
    PdfCos ref,
    List<PdfPageRec> pages,
  ) {
    if (ref is PdfCosNull) {
      return null;
    }
    final PdfCos? dict = store.deref(ref);
    for (int i = 0; i < pages.length; i++) {
      if (identical(pages[i].dict, dict)) {
        return i;
      }
      if (ref is PdfCosRef && pages[i].objectId == ref.id) {
        return i;
      }
    }
    if (ref is PdfCosInt) {
      final int v = ref.value;
      if (v >= 0 && v < pages.length) {
        return v;
      }
    }
    return null;
  }

  static List<PdfAnnot> _readAnnots(
    PdfCosStore store,
    PdfCosDict page,
    List<PdfPageRec> pages,
    PdfFile file,
    PdfBox crop,
    _NamedPdfDestinations namedDestinations,
  ) {
    final PdfCosArray? arr = store.asArray(page['Annots']);
    if (arr == null) {
      return <PdfAnnot>[];
    }
    final List<PdfAnnot> out = <PdfAnnot>[];
    for (final PdfCos item in arr.items) {
      final PdfCosDict? dict = store.asDict(item);
      if (dict == null) {
        continue;
      }
      final ({double llx, double lly, double urx, double ury})? r = pdfCosRect(
        store.asArray(dict['Rect']),
      );
      if (r == null || ![r.llx, r.lly, r.urx, r.ury].every((v) => v.isFinite)) {
        continue;
      }
      final PdfLinkAction action = _dest(
        store,
        namedDestinations,
        dict['A'] ?? dict['Dest'],
        pages,
      );
      final String subtype = pdfCosName(dict['Subtype']) ?? 'Unknown';
      final double llx = r.llx < r.urx ? r.llx : r.urx;
      final double urx = r.llx < r.urx ? r.urx : r.llx;
      final double lly = r.lly < r.ury ? r.lly : r.ury;
      final opacity = pdfCosNumber(store.deref(dict['CA']));
      final color = _annotRgb(store, dict) ?? 0xFFFFE066;
      final double ury = r.lly < r.ury ? r.ury : r.lly;
      out.add(
        PdfAnnot(
          id: file._nextAnnotId++,
          subtype: subtype,
          rect: PdfRect(
            x: llx - crop.llx,
            y: crop.ury - ury,
            width: urx - llx,
            height: ury - lly,
          ),
          contents: pdfCosText(dict['Contents']) ?? '',
          color: opacity != null && opacity.isFinite
              ? (color & 0xFFFFFF) | ((opacity.clamp(0, 1) * 255).round() << 24)
              : color,
          quads: _annotationQuads(store, dict['QuadPoints'], crop),
          ink: _annotationInk(store, dict['InkList'], crop),
          flags: pdfCosInt(store.deref(dict['F'])) ?? 0,
          hasAppearance: _hasNormalAppearance(store, dict),
          directSource: item is PdfCosDict ? item : null,
          uri: action.uri,
          destination: action.destination,
          layerAction: subtype == 'Link'
              ? _readLayerAction(store, dict['A'])
              : null,
          optionalContent: dict['OC'],
          objectId: item is PdfCosRef ? item.id : null,
        ),
      );
    }
    return out;
  }

  static bool _hasNormalAppearance(PdfCosStore store, PdfCosDict dict) {
    final appearance = store.asDict(dict['AP']);
    final normal = store.deref(appearance?['N']);
    return normal is PdfCosStream ||
        normal is PdfCosDict &&
            normal.values.values.any(
              (value) => store.deref(value) is PdfCosStream,
            );
  }

  static List<double>? _annotationCoordinates(
    PdfCosStore store,
    PdfCos? value,
  ) {
    final coordinates = store.asArray(value)?.items;
    if (coordinates == null || coordinates.length > 32768) return null;
    final result = <double>[];
    for (final item in coordinates) {
      final number = pdfCosNumber(store.deref(item));
      if (number == null || !number.isFinite) return null;
      result.add(number);
    }
    return result;
  }

  static List<PdfQuad> _annotationQuads(
    PdfCosStore store,
    PdfCos? value,
    PdfBox crop,
  ) {
    final coords = _annotationCoordinates(store, value);
    if (coords == null || coords.length % 8 != 0) return const [];
    final quads = <PdfQuad>[];
    for (var i = 0; i < coords.length; i += 8) {
      final dx = coords[i + 2] - coords[i];
      final dy = coords[i + 3] - coords[i + 1];
      final bottomDirection =
          (coords[i + 6] - coords[i + 4]) * dx +
          (coords[i + 7] - coords[i + 5]) * dy;
      final right = bottomDirection >= 0 ? i + 6 : i + 4;
      final left = bottomDirection >= 0 ? i + 4 : i + 6;
      quads.add(
        PdfQuad(
          x1: coords[i] - crop.llx,
          y1: crop.ury - coords[i + 1],
          x2: coords[i + 2] - crop.llx,
          y2: crop.ury - coords[i + 3],
          x3: coords[right] - crop.llx,
          y3: crop.ury - coords[right + 1],
          x4: coords[left] - crop.llx,
          y4: crop.ury - coords[left + 1],
        ),
      );
    }
    return quads;
  }

  static List<List<PdfPoint>> _annotationInk(
    PdfCosStore store,
    PdfCos? value,
    PdfBox crop,
  ) {
    final items = store.asArray(value)?.items;
    if (items == null) return const [];
    final strokes = <List<PdfPoint>>[];
    var remaining = 16384;
    for (final item in items.take(1024)) {
      final points = _annotationCoordinates(store, item);
      if (points == null || points.length < 4 || points.length.isOdd) continue;
      final count = points.length ~/ 2;
      if (count > remaining) break;
      remaining -= count;
      strokes.add([
        for (var i = 0; i < points.length; i += 2)
          PdfPoint(points[i] - crop.llx, crop.ury - points[i + 1]),
      ]);
    }
    return strokes;
  }

  static PdfLayerAction? _readLayerAction(PdfCosStore store, PdfCos? value) {
    final action = store.asDict(value);
    if (action == null ||
        pdfCosName(store.deref(action['S'])) != 'SetOCGState') {
      return null;
    }
    final items = store.asArray(action['State'])?.items;
    if (items == null || items.isEmpty || items.length > 4096) return null;
    PdfLayerChange? operation;
    var hasTarget = false;
    final changes = <({int objectId, PdfLayerChange change})>[];
    for (final item in items) {
      if (item is PdfCosRef) {
        if (operation == null) return null;
        changes.add((objectId: item.id, change: operation));
        hasTarget = true;
      } else {
        if (operation != null && !hasTarget) return null;
        operation = switch (pdfCosName(item)) {
          'ON' => PdfLayerChange.on,
          'OFF' => PdfLayerChange.off,
          'Toggle' => PdfLayerChange.toggle,
          _ => null,
        };
        if (operation == null) return null;
        hasTarget = false;
      }
    }
    if (!hasTarget) return null;
    final preserveRadio = store.deref(action['PreserveRB']);
    return PdfLayerAction(
      changes,
      preserveRadioGroups: preserveRadio is! PdfCosBool || preserveRadio.value,
    );
  }

  /// `/C` RGB annotation color (ISO 32000-1 §12.5.3), else null.
  static int? _annotRgb(PdfCosStore store, PdfCosDict dict) {
    final PdfCosArray? arr = store.asArray(dict['C']);
    if (arr == null || arr.items.length < 3) {
      return null;
    }
    final double r = (pdfCosNumber(arr.items[0]) ?? 0).clamp(0, 1);
    final double g = (pdfCosNumber(arr.items[1]) ?? 0).clamp(0, 1);
    final double b = (pdfCosNumber(arr.items[2]) ?? 0).clamp(0, 1);
    return (0xFF << 24) |
        ((r * 255).round() << 16) |
        ((g * 255).round() << 8) |
        (b * 255).round();
  }

  static PdfAcroForm _readForm(
    PdfCosStore store,
    PdfCos? acro,
    List<PdfPageRec> pages, {
    Map<String, _PdfPolicyField?>? signatureValues,
  }) {
    final dictionary = store.asDict(acro);
    if (dictionary == null) return PdfAcroForm();
    final form = PdfAcroForm(
      needAppearances: _flag(store.deref(dictionary['NeedAppearances'])),
      hasXfa: _formEntryPresent(store, dictionary['XFA']),
    );
    final fields = store.asArray(dictionary['Fields']);
    if (fields == null || fields.items.isEmpty) return form;
    final pageByWidget = <PdfCos, int>{};
    final pageById = <int, int>{};
    for (final (index, page) in pages.indexed) {
      if (page.objectId case final id?) pageById[id] = index;
      for (final item
          in store.asArray(page.dict['Annots'])?.items ?? const <PdfCos>[]) {
        pageByWidget.putIfAbsent(item, () => index);
      }
    }

    final seen = <PdfCosDict>{};
    void walk(
      List<PdfCos> nodes,
      String prefix,
      Map<String, PdfCos> inherited,
      bool inheritedActions,
      int depth,
    ) {
      if (depth > 64 || seen.length >= 20000) return;
      for (final node in nodes) {
        if (seen.length >= 20000) return;
        final field = store.asDict(node);
        if (field == null || !seen.add(field)) continue;
        final partial = pdfCosText(store.deref(field['T']));
        final name = [
          if (prefix.isNotEmpty) prefix,
          if (partial != null && partial.isNotEmpty) partial,
        ].join('.');
        final properties = <String, PdfCos>{
          ...inherited,
          for (final key in ['FT', 'Ff', 'V', 'DV', 'Opt', 'MaxLen'])
            if (store.deref(field[key]) case final PdfCos value
                when value is! PdfCosNull)
              key: value,
        };
        final children = <PdfCos>[];
        final widgetNodes = <(PdfCos, PdfCosDict)>[
          if (pdfCosName(store.deref(field['Subtype'])) == 'Widget')
            (node, field),
        ];
        for (final child
            in store.asArray(field['Kids'])?.items ?? const <PdfCos>[]) {
          final widget = store.asDict(child);
          if (widget != null &&
              pdfCosName(store.deref(widget['Subtype'])) == 'Widget' &&
              !_formEntryPresent(store, widget['T'])) {
            widgetNodes.add((child, widget));
          } else {
            children.add(child);
          }
        }
        final hasActions = inheritedActions || _fieldHasActions(store, field);
        if (children.isNotEmpty) {
          walk(children, name, properties, hasActions, depth + 1);
          continue;
        }
        final type = pdfCosName(properties['FT']) ?? 'Tx';
        final flags = pdfCosInt(properties['Ff']) ?? 0;
        final widgets = <PdfFormWidget>[];
        var hasWidgetActions = false;
        for (final (object, widget) in widgetNodes) {
          hasWidgetActions =
              hasWidgetActions || _fieldHasActions(store, widget);
          final pageRef = widget['P'];
          final page =
              pageByWidget[object] ??
              (pageRef is PdfCosRef ? pageById[pageRef.id] : null);
          if (page == null) continue;
          final appearances = store.asDict(widget['AP']);
          final normal = store.asDict(appearances?['N']);
          widgets.add(
            PdfFormWidget(
              pageIndex: page,
              objectId: object is PdfCosRef ? object.id : null,
              onStates: [
                for (final state in normal?.values.keys ?? const <String>[])
                  if (state != 'Off') state,
              ],
            ),
          );
        }
        final options = _formOptions(store, properties['Opt']);
        final value = properties['V'];
        if (signatureValues != null && name.isNotEmpty) {
          signatureValues[name] = signatureValues.containsKey(name)
              ? null
              : (type: type, value: _policyValue(store, type, value));
        }
        final text =
            pdfCosText(value) ??
            pdfCosName(value) ??
            (value is PdfCosArray
                ? value.items
                      .map((item) => pdfCosText(store.deref(item)))
                      .nonNulls
                      .join(', ')
                : type == 'Btn'
                ? 'Off'
                : '');
        final defaultValue = properties['DV'];
        final maxLength = pdfCosInt(properties['MaxLen']);
        form.fields.add(
          PdfFormField(
            name: name,
            type: type,
            value: text,
            defaultValue: pdfCosText(defaultValue) ?? pdfCosName(defaultValue),
            label: pdfCosText(store.deref(field['TU'])) ?? '',
            exportValue:
                widgets.expand((widget) => widget.onStates).firstOrNull ?? '',
            options: options
                .map((option) => option.label)
                .toList(growable: false),
            optionValues: options
                .map((option) => option.value)
                .toList(growable: false),
            fieldFlags: flags,
            multiline: flags & 4096 != 0,
            readOnly: flags & 1 != 0,
            hasActions: hasActions || hasWidgetActions || form.hasXfa,
            maxLength: maxLength != null && maxLength > 0 ? maxLength : null,
            widgets: List.unmodifiable(widgets),
            pageIndex: widgets.firstOrNull?.pageIndex ?? 0,
            objectId: node is PdfCosRef ? node.id : null,
          ),
        );
      }
    }

    walk(fields.items, '', const {}, false, 0);
    return form;
  }

  static bool _formEntryPresent(PdfCosStore store, PdfCos? object) {
    final value = store.deref(object);
    return value != null && value is! PdfCosNull;
  }

  static bool _fieldHasActions(PdfCosStore store, PdfCosDict field) =>
      ['A', 'AA', 'RV'].any((key) => _formEntryPresent(store, field[key]));

  static List<({String value, String label})> _formOptions(
    PdfCosStore store,
    PdfCos? options,
  ) => [
    for (final raw in store.asArray(options)?.items ?? const <PdfCos>[])
      if (pdfCosText(store.deref(raw)) case final String text)
        (value: text, label: text)
      else if (store.asArray(raw) case final PdfCosArray pair
          when pair.items.length >= 2)
        if ((
              pdfCosText(store.deref(pair.items[0])),
              pdfCosText(store.deref(pair.items[1])),
            )
            case (final String value, final String label))
          (value: value, label: label),
  ];

  static bool _flag(PdfCos? value) => value is PdfCosBool && value.value;

  static PdfViewerPrefs _readViewerPrefs(
    PdfCosStore store,
    PdfCosDict catalog,
  ) {
    final PdfCosDict? dict = store.asDict(catalog['ViewerPreferences']);
    if (dict == null) {
      return const PdfViewerPrefs();
    }
    return PdfViewerPrefs(
      direction: pdfCosName(dict['Direction']) ?? 'L2R',
      fitWindow: _flag(dict['FitWindow']),
      centerWindow: _flag(dict['CenterWindow']),
      hideToolbar: _flag(dict['HideToolbar']),
      hideMenubar: _flag(dict['HideMenubar']),
      hideWindowUI: _flag(dict['HideWindowUI']),
      displayDocTitle: _flag(dict['DisplayDocTitle']),
    );
  }

  static List<PdfEmbeddedFile> _readEmbedded(
    PdfCosStore store,
    PdfCosDict catalog,
  ) {
    final PdfCosDict? names = store.asDict(catalog['Names']);
    final PdfCosDict? tree = names == null
        ? null
        : store.asDict(names['EmbeddedFiles']);
    final PdfCosArray? arr = tree == null ? null : store.asArray(tree['Names']);
    if (arr == null) {
      return <PdfEmbeddedFile>[];
    }
    final List<PdfEmbeddedFile> out = <PdfEmbeddedFile>[];
    for (int i = 0; i + 1 < arr.items.length; i += 2) {
      final String name = pdfCosText(arr.items[i]) ?? 'file';
      final PdfCosDict? spec = store.asDict(arr.items[i + 1]);
      final PdfCosDict? ef = spec == null ? null : store.asDict(spec['EF']);
      final Uint8List? bytes = ef == null ? null : store.streamBytes(ef['F']);
      if (bytes != null) {
        out.add(PdfEmbeddedFile(name: name, bytes: bytes));
      }
    }
    return out;
  }
}

/// Indexed lazily because ordinary PDFs frequently lack named destinations.
class _NamedPdfDestinations {
  _NamedPdfDestinations(this.store, this.catalog);

  final PdfCosStore store;
  final PdfCosDict catalog;
  late final PdfCosDict? _legacy = store.asDict(catalog['Dests']);
  late final Map<String, PdfCos> _entries = _readNameTree();
  late final List<String> names = {
    ..._entries.keys,
    ...?_legacy?.values.keys.take(32768),
  }.where((name) => name.isNotEmpty).toList()..sort();

  PdfCos? lookup(String name, {required bool preferTree}) {
    if (name.isEmpty) return null;
    PdfCos? legacy() => _legacy?[name] ?? _legacy?['/$name'];
    return preferTree ? _entries[name] ?? legacy() : legacy() ?? _entries[name];
  }

  Map<String, PdfCos> _readNameTree() {
    final names = store.asDict(catalog['Names']);
    final entries = <String, PdfCos>{};
    final visited = Set<PdfCosDict>.identity();
    var remaining = 32768;

    void walk(PdfCos? value, int depth) {
      if (value == null || depth > 32 || remaining <= 0) return;
      remaining--;
      final dict = store.asDict(value);
      if (dict == null || !visited.add(dict)) return;
      final names = store.asArray(dict['Names'])?.items ?? const <PdfCos>[];
      for (
        var index = 0;
        index + 1 < names.length && remaining > 0;
        index += 2
      ) {
        remaining--;
        final key = store.deref(names[index]);
        final name = pdfCosText(key) ?? pdfCosName(key);
        if (name != null && name.isNotEmpty) {
          entries.putIfAbsent(name, () => names[index + 1]);
        }
      }
      if (depth == 32) return;
      for (final item
          in store.asArray(dict['Kids'])?.items ?? const <PdfCos>[]) {
        if (remaining <= 0) break;
        walk(item, depth + 1);
      }
    }

    walk(names?['Dests'], 0);
    return entries;
  }
}

/// Internal page record.
class PdfPageRec {
  /// PdfPageRec API.
  PdfPageRec({
    required this.info,
    required this.dict,
    required this.annots,
    this.dirty = false,
    this.objectId,
    this.pendingContent,
  });

  /// info API.
  PdfPageInfo info;

  /// dict API.
  final PdfCosDict dict;

  /// annots API.
  List<PdfAnnot> annots;

  /// dirty API.
  bool dirty;

  /// COS object number when the page already exists in the file.
  int? objectId;

  /// Decoded content to write for inserted / merged pages.
  Uint8List? pendingContent;
}

class _Inherit {
  const _Inherit({
    this.media,
    this.crop,
    this.bleed,
    this.trim,
    this.art,
    this.rotate = 0,
  });

  static const _Inherit empty = _Inherit();

  final PdfBox? media;
  final PdfBox? crop;
  final PdfBox? bleed;
  final PdfBox? trim;
  final PdfBox? art;
  final int rotate;

  _Inherit child(PdfCosDict dict) {
    return _Inherit(
      media: _box(dict['MediaBox']) ?? media,
      crop: _box(dict['CropBox']) ?? crop,
      bleed: _box(dict['BleedBox']) ?? bleed,
      trim: _box(dict['TrimBox']) ?? trim,
      art: _box(dict['ArtBox']) ?? art,
      rotate: pdfCosInt(dict['Rotate']) ?? rotate,
    );
  }

  static PdfBox? _box(PdfCos? value) {
    final ({double llx, double lly, double urx, double ury})? r = pdfCosRect(
      value,
    );
    if (r == null) {
      return null;
    }
    return PdfBox(llx: r.llx, lly: r.lly, urx: r.urx, ury: r.ury);
  }
}
