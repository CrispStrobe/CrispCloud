part of 'pdf_file.dart';

typedef _StructContext = ({int? page, bool missingPage, String language});

/// Reads the logical hierarchy independently of the page's paint order.
/// ISO 32000-2 §14.7 and the PDF Association's errata define the child forms,
/// namespace role mapping and the precedence of an MCR/OBJR's own /Pg.
class _PdfStructTreeReader {
  _PdfStructTreeReader(this.store, this.roleMap, List<PdfPageRec> pages) {
    for (final (index, page) in pages.indexed) {
      _pageByDictionary[page.dict] = index;
      final id = page.objectId;
      if (id != null) {
        final entry = store.xref.entries[id];
        _pageByRef[PdfCosRef(id, entry?.gen ?? 0)] = index;
      }
    }
  }

  static const _maxDepth = 64;
  static const _maxItems = 100000;
  static const _maxRoleHops = 32;
  static const _maxTextBytes = 16 * 1024 * 1024;

  final PdfCosStore store;
  final PdfCosDict? roleMap;
  final _pageByRef = <PdfCosRef, int>{};
  final _pageByDictionary = Map<PdfCosDict, int>.identity();
  final _elements = Set<PdfCosDict>.identity();
  final _roles = <(String, PdfCosDict?), String>{};
  var _items = 0;
  var _textBytes = 0;
  var _truncated = false;

  static PdfStructNode? read(
    PdfCosStore store,
    PdfCosDict catalog,
    List<PdfPageRec> pages, {
    String? language,
  }) {
    final rawRoot = store.deref(catalog['StructTreeRoot']);
    if (rawRoot is! PdfCosDict) return null;
    final reader = _PdfStructTreeReader(
      store,
      store.asDict(rawRoot['RoleMap']),
      pages,
    );
    final rootContext = (
      page: null,
      missingPage: false,
      language: language ?? reader._text(catalog['Lang']) ?? '',
    );
    reader._elements.add(rawRoot);
    final children = reader._children(rawRoot, rootContext, 1);
    return PdfStructNode(
      role: 'StructTreeRoot',
      language: rootContext.language,
      kids: children,
      truncated: reader._truncated,
    );
  }

  List<PdfStructNode> _children(
    PdfCosDict dict,
    _StructContext context,
    int depth,
  ) {
    final raw = store.deref(dict['K']);
    if (raw == null || raw is PdfCosNull) return const [];
    if (depth > _maxDepth) {
      _truncated = true;
      return const [];
    }
    final values = raw is PdfCosArray ? raw.items : [raw];
    final children = <PdfStructNode>[];
    for (final child in values) {
      if (_items >= _maxItems) {
        _truncated = true;
        break;
      }
      _items++;
      final parsed = _child(child, context, depth);
      if (parsed != null) children.add(parsed);
    }
    return children;
  }

  PdfStructNode? _child(PdfCos child, _StructContext parent, int depth) {
    final value = store.deref(child);
    if (value is PdfCosInt) {
      if (value.value < 0) return null;
      return PdfStructNode(
        role: 'MCR',
        pageIndex: parent.page,
        language: parent.language,
        hasUnresolvedPage: parent.missingPage,
        mcid: value.value,
      );
    }
    if (value is! PdfCosDict) return null;
    final type = pdfCosName(store.deref(value['Type']));
    final context = _context(value, parent);
    if (type == 'MCR') {
      final mcid = pdfCosInt(store.deref(value['MCID']));
      final stream = value['Stm'];
      if (mcid == null ||
          mcid < 0 ||
          (stream != null && stream is! PdfCosNull && stream is! PdfCosRef)) {
        return null;
      }
      return PdfStructNode(
        role: 'MCR',
        pageIndex: context.page,
        language: context.language,
        hasUnresolvedPage: context.missingPage,
        mcid: mcid,
        streamObjectId: stream is PdfCosRef ? stream.id : null,
        streamGeneration: stream is PdfCosRef ? stream.gen : null,
      );
    }
    if (type == 'OBJR') {
      final object = value['Obj'];
      if (object is! PdfCosRef) return null;
      return PdfStructNode(
        role: 'OBJR',
        pageIndex: context.page,
        language: context.language,
        hasUnresolvedPage: context.missingPage,
        objectId: object.id,
        objectGeneration: object.gen,
        objectText: context.missingPage ? '' : _objectText(object),
      );
    }
    if (type != null && type != 'StructElem') return null;
    if (!_elements.add(value)) return null;

    final sourceRole = pdfCosName(store.deref(value['S'])) ?? 'NonStruct';
    final namespace = store.asDict(value['NS']);
    return PdfStructNode(
      role: _roles.putIfAbsent((
        sourceRole,
        namespace,
      ), () => _role(sourceRole, namespace)),
      sourceRole: sourceRole,
      namespaceUri: _text(namespace?['NS']) ?? '',
      language: context.language,
      pageIndex: context.page,
      hasUnresolvedPage: context.missingPage,
      title: _text(value['T']) ?? '',
      alt: context.missingPage ? null : _text(value['Alt']),
      actualText: context.missingPage ? null : _text(value['ActualText']),
      expansion: context.missingPage ? '' : _text(value['E']) ?? '',
      kids: _children(value, context, depth + 1),
    );
  }

  _StructContext _context(PdfCosDict value, _StructContext parent) {
    final raw = value['Pg'];
    final language = _text(value['Lang']) ?? parent.language;
    if (raw == null || raw is PdfCosNull) {
      return (
        page: parent.page,
        missingPage: parent.missingPage,
        language: language,
      );
    }
    final page = switch (raw) {
      final PdfCosRef ref => _pageByRef[ref],
      final PdfCosDict dict => _pageByDictionary[dict],
      _ => null,
    };
    return (page: page, missingPage: page == null, language: language);
  }

  String _role(String source, PdfCosDict? sourceNamespace) {
    var role = source;
    var namespace = sourceNamespace;
    final visited = <(String, PdfCosDict?)>{};
    for (var hop = 0; hop < _maxRoleHops; hop++) {
      if (!visited.add((role, namespace))) return source;
      final map = namespace == null
          ? roleMap
          : store.asDict(namespace['RoleMapNS']);
      final target = store.deref(map?[role]);
      if (target is PdfCosName) {
        if (namespace != null) return target.value;
        role = target.value;
      } else if (namespace != null &&
          target is PdfCosArray &&
          target.items.length == 2) {
        final name = pdfCosName(store.deref(target.items[0]));
        final dict = store.asDict(target.items[1]);
        if (name == null || dict == null) return source;
        role = name;
        namespace = dict;
      } else {
        return role;
      }
    }
    _truncated = true;
    return source;
  }

  String _objectText(PdfCosRef object) {
    final entry = store.xref.entries[object.id];
    if (entry == null || !entry.inUse || entry.gen != object.gen) return '';
    final value = store.deref(object);
    if (value is! PdfCosDict) return '';
    final subtype = pdfCosName(store.deref(value['Subtype']));
    if (subtype == 'Widget') {
      // The alternate field name may be on a widget's associated field.
      PdfCosDict? field = value;
      final visited = Set<PdfCosDict>.identity();
      for (
        var hop = 0;
        hop < 16 && field != null && visited.add(field);
        hop++
      ) {
        final label = _text(field['TU']);
        if (label != null) return label;
        field = store.asDict(field['Parent']);
      }
    }
    return subtype != null ? _text(value['Contents']) ?? '' : '';
  }

  String? _text(PdfCos? value) {
    final text = store.deref(value);
    if (text is! PdfCosString) return null;
    if (_textBytes + text.bytes.length > _maxTextBytes) {
      _truncated = true;
      return null;
    }
    _textBytes += text.bytes.length;
    return text.asText;
  }
}
