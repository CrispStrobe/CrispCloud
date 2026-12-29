part of 'sheet_serial.dart';

const _sheetMetadataRelationship =
    'http://schemas.openxmlformats.org/'
    'officeDocument/2006/relationships/sheetMetadata';
const _sheetMetadataContentType =
    'application/vnd.openxmlformats-officedocument.spreadsheetml.sheetMetadata+xml';
const _dynamicArrayNamespace =
    'http://schemas.microsoft.com/office/spreadsheetml/2017/dynamicarray';
const _dynamicArrayMetadata = 'XLDAPR';

PackagePart? _sheetMetadataPart(
  OpcPackage package,
  RelationshipCollection rels,
) => _formulaPart(
  package,
  rels,
  _sheetMetadataRelationship,
  _sheetMetadataContentType,
);

PackagePart? _formulaPart(
  OpcPackage package,
  RelationshipCollection rels,
  String relationship,
  String contentType,
) {
  final rel = rels.firstByType(relationship);
  if (rel == null || rel.targetMode != RelationshipTargetMode.internal) {
    return null;
  }
  final part = package.getPart(rels.resolve(rel));
  return part?.contentType.toLowerCase() == contentType.toLowerCase()
      ? part
      : null;
}

XmlElement? _readFormulaPart(PackagePart? part) {
  if (part == null) return null;
  try {
    return XmlDocument.parse(part.readText()).root;
  } on FormatException {
    return null;
  }
}

XmlElement _formulaElement(
  XmlElement root,
  String name, [
  Map<String, String> attributes = const {},
]) {
  final node = XmlElement(
    localName: name,
    prefix: root.prefix,
    namespaceUri: root.namespaceUri,
  );
  attributes.forEach(node.setAttribute);
  return node;
}

XmlElement _metadataBlock(
  XmlElement root,
  String name,
  Set<String> following, {
  String? metadataName,
}) {
  final old = root
      .childrenNamed(name)
      .where(
        (node) =>
            metadataName == null || node.getAttribute('name') == metadataName,
      )
      .firstOrNull;
  if (old != null) return old;
  final node = _formulaElement(root, name, {'name': ?metadataName});
  final before = root.children.indexWhere(
    (child) => child is XmlElement && following.contains(child.localName),
  );
  root.children.insert(before < 0 ? root.children.length : before, node);
  return node;
}

int _metadataType(XmlElement root, String name, {bool cellMetadata = false}) {
  final types = _metadataBlock(root, 'metadataTypes', {
    'futureMetadata',
    'cellMetadata',
    'valueMetadata',
    'extLst',
  });
  final entries = types.childrenNamed('metadataType');
  final index = entries.indexWhere((node) => node.getAttribute('name') == name);
  if (index >= 0) return index + 1;
  types.addChild(
    _formulaElement(root, 'metadataType', {
      'name': name,
      'minSupportedVersion': '120000',
      for (final attribute in [
        'copy',
        'pasteAll',
        'pasteValues',
        'merge',
        'splitFirst',
        'rowColShift',
        'clearFormats',
        'clearComments',
        'assign',
        'coerce',
        if (cellMetadata) 'cellMeta',
      ])
        attribute: '1',
    }),
  );
  final count = entries.length + 1;
  types.setAttribute('count', '$count');
  return count;
}

void _writeFormulaPart(
  PackagePart? source,
  XmlElement root,
  OpcPackage package,
  RelationshipCollection rels,
  String name,
  String relationship,
  String contentType,
) {
  final xml = XmlDocument(root: root).toXmlString();
  if (source != null) {
    source.writeText(xml);
    return;
  }
  var uri = '/xl/$name.xml';
  for (var index = 2; package.getPart(uri) != null; index++) {
    uri = '/xl/$name$index.xml';
  }
  package.createPart(uri, contentType, utf8.encode(xml));
  rels.add(
    type: relationship,
    target: OpcUris.relativize('/xl/workbook.xml', uri),
  );
}

Iterable<int> _dynamicMetadataIndexes(XmlElement? root) sync* {
  final types = root
      ?.firstChild('metadataTypes')
      ?.childrenNamed('metadataType');
  final futures = _dynamicMetadataRecords(root);
  final cells = root?.firstChild('cellMetadata')?.childrenNamed('bk');
  if (types == null || futures.isEmpty || cells == null) return;
  for (final (index, record) in cells.indexed) {
    for (final entry in record.childrenNamed('rc')) {
      final type = int.tryParse(entry.getAttribute('t') ?? '');
      final value = int.tryParse(entry.getAttribute('v') ?? '');
      if (type != null &&
          type > 0 &&
          type <= types.length &&
          types[type - 1].getAttribute('name') == _dynamicArrayMetadata &&
          value != null &&
          futures.contains(value)) {
        yield index + 1;
        break;
      }
    }
  }
}

Set<int> _dynamicMetadataRecords(XmlElement? root) => {
  for (final future in root?.childrenNamed('futureMetadata') ?? <XmlElement>[])
    if (future.getAttribute('name') == _dynamicArrayMetadata)
      for (final (index, record) in future.childrenNamed('bk').indexed)
        if (record
                .firstChild('extLst')
                ?.childrenNamed('ext')
                .any(
                  (element) => SheetDeserializer._readBoolean(
                    element
                        .firstChild(
                          'dynamicArrayProperties',
                          namespaceUri: _dynamicArrayNamespace,
                        )
                        ?.getAttribute('fDynamic'),
                  ),
                ) ==
            true)
          index,
};

int _ensureDynamicMetadata(OpcPackage package, RelationshipCollection rels) {
  final source = _sheetMetadataPart(package, rels);
  final doc = source == null
      ? XmlDocument.parse('<metadata xmlns="${OfficeNamespaces.x}"/>')
      : XmlDocument.parse(source.readText());
  final root = doc.root!;
  final existing = _dynamicMetadataIndexes(root).firstOrNull;
  if (existing != null) return existing;

  XmlElement element(
    String name, [
    Map<String, String> attributes = const {},
  ]) => _formulaElement(root, name, attributes);

  final type = _metadataType(root, _dynamicArrayMetadata, cellMetadata: true);
  final future = _metadataBlock(root, 'futureMetadata', {
    'cellMetadata',
    'valueMetadata',
    'extLst',
  }, metadataName: _dynamicArrayMetadata);
  var futureIndex = _dynamicMetadataRecords(root).firstOrNull;
  if (futureIndex == null) {
    futureIndex = future.childrenNamed('bk').length;
    final extension = element('ext', {
      'uri': '{bdbb8cdc-fa1e-496e-a857-3c3f30c029c3}',
    });
    extension.addChild(
      XmlElement(localName: 'dynamicArrayProperties', prefix: 'xda')
        ..setAttribute('xmlns:xda', _dynamicArrayNamespace)
        ..setAttribute('fDynamic', '1')
        ..setAttribute('fCollapsed', '0'),
    );
    future.addChild(
      element('bk')..addChild(element('extLst')..addChild(extension)),
    );
    future.setAttribute('count', '${futureIndex + 1}');
  }

  final cells = _metadataBlock(root, 'cellMetadata', {
    'valueMetadata',
    'extLst',
  });
  cells.addChild(
    element('bk')..addChild(element('rc', {'t': '$type', 'v': '$futureIndex'})),
  );
  final index = cells.childrenNamed('bk').length;
  cells.setAttribute('count', '$index');
  _writeFormulaPart(
    source,
    root,
    package,
    rels,
    'metadata',
    _sheetMetadataRelationship,
    _sheetMetadataContentType,
  );
  return index;
}

/// XLSX stores future function names and spill references with Excel prefixes.
String _storedFutureFormula(String formula) {
  const functions = {
    'BITAND': '_xlfn.',
    'BITLSHIFT': '_xlfn.',
    'BITOR': '_xlfn.',
    'BITRSHIFT': '_xlfn.',
    'BITXOR': '_xlfn.',
    'CHISQ.DIST': '_xlfn.',
    'CHISQ.DIST.RT': '_xlfn.',
    'CHISQ.INV': '_xlfn.',
    'CHISQ.INV.RT': '_xlfn.',
    'CHISQ.TEST': '_xlfn.',
    'CONFIDENCE.T': '_xlfn.',
    'T.DIST': '_xlfn.',
    'T.DIST.2T': '_xlfn.',
    'T.DIST.RT': '_xlfn.',
    'T.INV': '_xlfn.',
    'T.INV.2T': '_xlfn.',
    'T.TEST': '_xlfn.',
    'AGGREGATE': '_xlfn.',
    'PDURATION': '_xlfn.',
    'PERCENTOF': '_xlfn.',
    'PERCENTRANK.EXC': '_xlfn.',
    'PERCENTRANK.INC': '_xlfn.',
    'RRI': '_xlfn.',
    'SKEW.P': '_xlfn.',
    'ARRAYTOTEXT': '_xlfn.',
    'BYCOL': '_xlfn.',
    'BYROW': '_xlfn.',
    'ISOMITTED': '_xlfn.',
    'LAMBDA': '_xlfn.',
    'MAKEARRAY': '_xlfn.',
    'MAP': '_xlfn.',
    'RANDARRAY': '_xlfn.',
    'REDUCE': '_xlfn.',
    'SCAN': '_xlfn.',
    'TRIMRANGE': '_xlfn.',
    'VALUETOTEXT': '_xlfn.',
    'ACOT': '_xlfn.',
    'ACOTH': '_xlfn.',
    'BINOM.DIST': '_xlfn.',
    'BINOM.INV': '_xlfn.',
    'COMBINA': '_xlfn.',
    'CONFIDENCE.NORM': '_xlfn.',
    'COT': '_xlfn.',
    'COTH': '_xlfn.',
    'COVARIANCE.P': '_xlfn.',
    'COVARIANCE.S': '_xlfn.',
    'CSC': '_xlfn.',
    'CSCH': '_xlfn.',
    'EXPON.DIST': '_xlfn.',
    'FORECAST.LINEAR': '_xlfn.',
    'GAUSS': '_xlfn.',
    'MODE.MULT': '_xlfn.',
    'MUNIT': '_xlfn.',
    'NORM.DIST': '_xlfn.',
    'NORM.INV': '_xlfn.',
    'NORM.S.DIST': '_xlfn.',
    'NORM.S.INV': '_xlfn.',
    'PERMUTATIONA': '_xlfn.',
    'PHI': '_xlfn.',
    'POISSON.DIST': '_xlfn.',
    'SEC': '_xlfn.',
    'SECH': '_xlfn.',
    'WEIBULL.DIST': '_xlfn.',
    'BETA.DIST': '_xlfn.',
    'BETA.INV': '_xlfn.',
    'BINOM.DIST.RANGE': '_xlfn.',
    'GAMMA': '_xlfn.',
    'GAMMA.DIST': '_xlfn.',
    'GAMMA.INV': '_xlfn.',
    'GAMMALN.PRECISE': '_xlfn.',
    'HYPGEOM.DIST': '_xlfn.',
    'LOGNORM.DIST': '_xlfn.',
    'LOGNORM.INV': '_xlfn.',
    'NEGBINOM.DIST': '_xlfn.',
    'ARABIC': '_xlfn.',
    'ERF.PRECISE': '_xlfn.',
    'ERFC.PRECISE': '_xlfn.',
    'F.DIST': '_xlfn.',
    'F.DIST.RT': '_xlfn.',
    'F.INV': '_xlfn.',
    'F.INV.RT': '_xlfn.',
    'F.TEST': '_xlfn.',
    'Z.TEST': '_xlfn.',
    'IMCOSH': '_xlfn.',
    'IMCOT': '_xlfn.',
    'IMCSC': '_xlfn.',
    'IMCSCH': '_xlfn.',
    'IMSEC': '_xlfn.',
    'IMSECH': '_xlfn.',
    'IMSINH': '_xlfn.',
    'IMTAN': '_xlfn.',
    'BASE': '_xlfn.',
    'CEILING.MATH': '_xlfn.',
    'CEILING.PRECISE': '_xlfn.',
    'CHOOSECOLS': '_xlfn.',
    'CHOOSEROWS': '_xlfn.',
    'DECIMAL': '_xlfn.',
    'DROP': '_xlfn.',
    'EXPAND': '_xlfn.',
    'FLOOR.MATH': '_xlfn.',
    'FLOOR.PRECISE': '_xlfn.',
    'HSTACK': '_xlfn.',
    'IFNA': '_xlfn.',
    'ISFORMULA': '_xlfn.',
    'ISOWEEKNUM': '_xlfn.',
    'PERCENTILE.EXC': '_xlfn.',
    'PERCENTILE.INC': '_xlfn.',
    'QUARTILE.EXC': '_xlfn.',
    'QUARTILE.INC': '_xlfn.',
    'RANK.AVG': '_xlfn.',
    'RANK.EQ': '_xlfn.',
    'SORTBY': '_xlfn.',
    'TAKE': '_xlfn.',
    'TOCOL': '_xlfn.',
    'TOROW': '_xlfn.',
    'VSTACK': '_xlfn.',
    'WRAPCOLS': '_xlfn.',
    'WRAPROWS': '_xlfn.',
    'FILTER': '_xlfn._xlws.',
    'SORT': '_xlfn._xlws.',
    'LET': '_xlfn.',
    'MAXIFS': '_xlfn.',
    'MINIFS': '_xlfn.',
    'MODE.SNGL': '_xlfn.',
    'SEQUENCE': '_xlfn.',
    'TEXTAFTER': '_xlfn.',
    'TEXTBEFORE': '_xlfn.',
    'TEXTJOIN': '_xlfn.',
    'TEXTSPLIT': '_xlfn.',
    'UNIQUE': '_xlfn.',
    'XLOOKUP': '_xlfn.',
    'XMATCH': '_xlfn.',
    'CONCAT': '_xlfn.',
    'DAYS': '_xlfn.',
    'ENCODEURL': '_xlfn.',
    'FILTERXML': '_xlfn.',
    'FORECAST.ETS': '_xlfn.',
    'FORECAST.ETS.CONFINT': '_xlfn.',
    'FORECAST.ETS.SEASONALITY': '_xlfn.',
    'FORECAST.ETS.STAT': '_xlfn.',
    'FORMULATEXT': '_xlfn.',
    'GROUPBY': '_xlfn.',
    'IFS': '_xlfn.',
    'IMAGE': '_xlfn.',
    'NUMBERVALUE': '_xlfn.',
    'PIVOTBY': '_xlfn.',
    'REGEXEXTRACT': '_xlfn.',
    'REGEXREPLACE': '_xlfn.',
    'REGEXTEST': '_xlfn.',
    'SHEET': '_xlfn.',
    'SHEETS': '_xlfn.',
    'STDEV.P': '_xlfn.',
    'STDEV.S': '_xlfn.',
    'SWITCH': '_xlfn.',
    'UNICHAR': '_xlfn.',
    'UNICODE': '_xlfn.',
    'VAR.P': '_xlfn.',
    'VAR.S': '_xlfn.',
    'WEBSERVICE': '_xlfn.',
    'XOR': '_xlfn.',
  };
  var start = formula.startsWith('=') ? 1 : 0;
  final List<FormulaToken> tokens;
  try {
    tokens = FormulaLexer(formula).tokenize();
  } on FormatException {
    // Serialization must preserve opaque formula text and its imported cache.
    return formula.substring(start);
  }
  final lambdaParameters =
      RegExp(r'\b(?:LAMBDA|LET)\b', caseSensitive: false).hasMatch(formula)
      ? _lambdaParameterTokens(tokens)
      : const <int>{};
  final result = StringBuffer();
  for (var i = 0; i < tokens.length - 1; i++) {
    final token = tokens[i];
    final next = tokens[i + 1];
    final prefix = lambdaParameters.contains(i)
        ? '_xlpm.'
        : next.kind == FormulaTokenKind.lparen &&
              token.kind == FormulaTokenKind.name
        ? functions[token.lexeme.toUpperCase()]
        : null;
    if (prefix != null) {
      result.write(formula.substring(start, token.start));
      result.write(prefix);
      start = token.start;
    } else if (token.kind == FormulaTokenKind.cell &&
        next.kind == FormulaTokenKind.op &&
        next.lexeme == '#') {
      result.write(formula.substring(start, token.start));
      result.write(
        '_xlfn.ANCHORARRAY(${formula.substring(token.start, token.end)})',
      );
      start = next.end;
      i++;
    }
  }
  result.write(formula.substring(start));
  return result.toString();
}

/// Only rewrite lexical parameters. A worksheet name, reference or string
/// with the same spelling outside its declaring LAMBDA remains unchanged.
Set<int> _lambdaParameterTokens(List<FormulaToken> tokens) {
  final delimiters = <int, int>{};
  final openings = <int>[];
  for (final (index, token) in tokens.indexed) {
    switch (token.kind) {
      case FormulaTokenKind.lparen:
      case FormulaTokenKind.op when token.lexeme == '{':
        openings.add(index);
      case FormulaTokenKind.rparen:
      case FormulaTokenKind.op when token.lexeme == '}':
        if (openings.isEmpty) return {};
        delimiters[openings.removeLast()] = index;
      default:
        break;
    }
  }
  if (openings.isNotEmpty) return {};

  String nameAt(int index) =>
      FormulaFunctions.lambdaParameterName(tokens[index].lexeme).toUpperCase();
  final marked = <int>{};
  void mark(int index) {
    final token = tokens[index];
    if (token.kind == FormulaTokenKind.name &&
        nameAt(index) == token.lexeme.toUpperCase()) {
      marked.add(index);
    }
  }

  final jobs = <(int, int, Set<String>)>[(0, tokens.length - 1, const {})];
  while (jobs.isNotEmpty) {
    final (start, end, scope) = jobs.removeLast();
    for (var index = start; index < end; index++) {
      if (tokens[index].kind != FormulaTokenKind.name) continue;
      final function = FormulaFunctions.stripFutureFunctionPrefix(
        tokens[index].lexeme.toUpperCase(),
      );
      final next = index + 1;
      final close = delimiters[next];
      if ((function == 'LAMBDA' || function == 'LET') &&
          tokens[next].kind == FormulaTokenKind.lparen &&
          close != null &&
          close < end) {
        final args = <(int, int)>[];
        var startArgument = next + 1;
        for (var i = startArgument; i < close; i++) {
          final finish = delimiters[i];
          if (finish != null) {
            i = finish;
          } else if (tokens[i].kind == FormulaTokenKind.comma) {
            args.add((startArgument, i));
            startArgument = i + 1;
          }
        }
        args.add((startArgument, close));
        final local = {...scope};
        if (function == 'LAMBDA') {
          for (final (begin, finish) in args.take(args.length - 1)) {
            if (finish != begin + 1 ||
                tokens[begin].kind != FormulaTokenKind.name) {
              continue;
            }
            mark(begin);
            local.add(nameAt(begin));
          }
        } else {
          // A LET initializer sees the previous binding, and the rest of the
          // LET sees its override. The callable's own parameters stay scoped.
          for (var i = 0; i + 1 < args.length - 1; i += 2) {
            final (begin, finish) = args[i + 1];
            jobs.add((begin, finish, {...local}));
            final (name, end) = args[i];
            if (end != name + 1 || tokens[name].kind != FormulaTokenKind.name) {
              continue;
            }
            mark(name);
            local.add(nameAt(name));
          }
        }
        jobs.add((args.last.$1, args.last.$2, local));
        index = close;
      } else if (scope.contains(nameAt(index))) {
        mark(index);
      }
    }
  }
  return marked;
}
