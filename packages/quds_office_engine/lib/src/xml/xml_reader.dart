import 'dart:convert';
import 'dart:typed_data';

/// Event kinds emitted by [XmlPullReader].
enum XmlEventType {
  none,
  xmlDeclaration,
  processingInstruction,
  comment,
  dtd,
  startElement,
  endElement,
  characters,
  cdata,
  endDocument,
}

/// Low-allocation XML 1.0 pull parser.
///
/// The reader walks the source with integer indexes and only allocates
/// [String] values when a property is read. Namespace prefixes are resolved
/// against a stack of `xmlns` declarations.
class XmlPullReader {
  /// XmlPullReader API.
  XmlPullReader(
    String source, {
    Map<String, String>? inheritedNamespaces,
    this.preserveTextCarriageReturns = false,
  }) : _source = _stripBom(source),
       _namespaceScope =
           inheritedNamespaces == null || inheritedNamespaces.isEmpty
           ? _NsScope.root()
           : _NsScope.inherited(inheritedNamespaces);

  /// fromBytes API.
  factory XmlPullReader.fromBytes(Uint8List bytes) {
    return XmlPullReader(utf8.decode(bytes, allowMalformed: false));
  }

  final String _source;

  /// Preserves character-reference CRs in text while normalizing literal line endings.
  final bool preserveTextCarriageReturns;
  int _pos = 0;

  /// none API.
  XmlEventType _type = XmlEventType.none;
  int _depth = 0;
  bool _emptyElement = false;
  bool _documentEnded = false;

  int _nameStart = 0;
  int _nameEnd = 0;
  int _prefixEnd = 0;
  String? _qualifiedName;
  String? _localName;
  String? _prefix;
  String? _namespaceUri;
  int _textStart = 0;
  int _textEnd = 0;
  bool _textHasEntities = false;

  // Only elements that declare a namespace introduce a scope.
  _NsScope _namespaceScope;
  // Word elements and their attributes often share the same prefix.
  _NsScope? _lastPrefixScope;
  String _lastPrefix = '';
  String _lastPrefixUri = '';
  // Reuse the first few attribute slots. Only the active prefix of the list
  // belongs to the current tag.
  final List<_AttrSlice> _attrs = <_AttrSlice>[];
  int _attributeCount = 0;
  static const _retainedAttributeLimit = 16;
  // Each open tag contributes its start and end offsets into _source.
  final List<int> _elementStack = <int>[];

  /// eventType API.
  XmlEventType get eventType => _type;

  /// depth API.
  int get depth => _depth;

  /// isEmptyElement API.
  bool get isEmptyElement =>
      _emptyElement && _type == XmlEventType.startElement;

  /// isWhitespace API.
  bool get isWhitespace {
    if (_type != XmlEventType.characters) {
      return false;
    }
    for (int i = _textStart; i < _textEnd; i++) {
      if (!_isXmlSpace(_source.codeUnitAt(i))) {
        return false;
      }
    }
    return true;
  }

  /// qualifiedName API.
  String get qualifiedName => _qualifiedName ??= _slice(_nameStart, _nameEnd);

  /// localName API.
  String get localName => _localName ??= _slice(
    _prefixEnd > _nameStart ? _prefixEnd + 1 : _nameStart,
    _nameEnd,
  );

  /// Tests the current local name without allocating its string.
  bool hasLocalName(String name) {
    final start = _prefixEnd > _nameStart ? _prefixEnd + 1 : _nameStart;
    return name.length == _nameEnd - start && _source.startsWith(name, start);
  }

  /// prefix API.
  String get prefix =>
      _prefix ??= _prefixEnd > _nameStart ? _slice(_nameStart, _prefixEnd) : '';

  /// namespaceUri API.
  String get namespaceUri {
    if (_type != XmlEventType.startElement &&
        _type != XmlEventType.endElement) {
      return '';
    }
    return _namespaceUri ??= _resolveSourcePrefix(_nameStart, _prefixEnd);
  }

  /// Resolves a prefix in the current element's namespace scope.
  ///
  /// Markup-compatibility `Requires` values contain prefixes rather than
  /// namespace URIs, so consumers must resolve them where the attribute occurs.
  String lookupNamespace(String prefix) => _resolvePrefix(prefix);

  /// A read-only snapshot of the namespace declarations currently in scope.
  ///
  /// Inherited declarations and default namespace unbindings are included.
  /// The predefined `xml` and `xmlns` bindings are not added implicitly.
  /// Capturing this before advancing retains prefixes that appear only in
  /// QName-valued attributes, such as markup-compatibility requirements.
  Map<String, String> get inScopeNamespaces => _namespaceScope.snapshot;

  /// text API.
  String get text {
    if (_type == XmlEventType.characters || _type == XmlEventType.cdata) {
      final source = _source.substring(_textStart, _textEnd);
      if (_textHasEntities && _type == XmlEventType.characters) {
        return decodeXmlEntities(
          source,
          preserveCarriageReturnReferences: preserveTextCarriageReturns,
        );
      }
      return preserveTextCarriageReturns
          ? _normalizeXmlNewlines(source)
          : source;
    }
    if (_type == XmlEventType.comment ||
        _type == XmlEventType.processingInstruction ||
        _type == XmlEventType.dtd ||
        _type == XmlEventType.xmlDeclaration) {
      return _source.substring(_textStart, _textEnd);
    }
    return '';
  }

  /// attributeCount API.
  int get attributeCount => _attributeCount;

  /// Advances to the next event. Returns `false` after [XmlEventType.endDocument].
  bool next() {
    if (_documentEnded) {
      return false;
    }
    // The synthetic closing event retains the token's name but pops its
    // namespace scope, so resolve the URI again for that event.
    _namespaceUri = null;
    if (_emptyElement) {
      _emptyElement = false;
      _type = XmlEventType.endElement;
      if (_elementStack.isNotEmpty) {
        _elementStack.length -= 2;
      }
      _depth = _elementStack.length ~/ 2;
      if (_namespaceScope.depth > _depth) {
        _namespaceScope = _namespaceScope.parent!;
        _lastPrefixScope = null;
      }
      return true;
    }

    _attributeCount = 0;
    if (_attrs.length > _retainedAttributeLimit) {
      _attrs.length = _retainedAttributeLimit;
    }
    _qualifiedName = _localName = _prefix = null;
    _emptyElement = false;
    _textHasEntities = false;
    _nameStart = _nameEnd = _prefixEnd = 0;
    _textStart = _textEnd = 0;

    if (_pos >= _source.length) {
      _type = XmlEventType.endDocument;
      _documentEnded = true;
      return true;
    }

    final int ch = _source.codeUnitAt(_pos);
    if (ch == _lt) {
      _pos++;
      if (_pos >= _source.length) {
        throw XmlParseException('Unterminated tag', _pos);
      }
      final int nextCh = _source.codeUnitAt(_pos);
      if (nextCh == _slash) {
        _readEndElement();
      } else if (nextCh == _bang) {
        _readBang();
      } else if (nextCh == _quest) {
        _readPiOrDeclaration();
      } else {
        _readStartElement();
      }
      return true;
    }

    _readText();
    return true;
  }

  /// Skips whitespace-only character events until a tag or document end.
  bool nextTag() {
    while (next()) {
      if (_type == XmlEventType.characters && isWhitespace) {
        continue;
      }
      if (_type == XmlEventType.comment) {
        continue;
      }
      return _type != XmlEventType.endDocument;
    }
    return false;
  }

  /// Skips the current start-element and all of its descendants.
  ///
  /// With [validateTextEntities], validate entity references as a materialized
  /// XML subtree would, without decoding ordinary character data.
  void skip({bool validateTextEntities = false}) {
    if (_type != XmlEventType.startElement) {
      return;
    }
    if (isEmptyElement) {
      next();
      return;
    }
    final int startDepth = _depth;
    while (next()) {
      if (validateTextEntities &&
          _type == XmlEventType.characters &&
          _textHasEntities) {
        _validateXmlEntities(_source, _textStart, _textEnd);
      }
      if (_type == XmlEventType.endElement && _depth < startDepth) {
        return;
      }
      if (_type == XmlEventType.endDocument) {
        return;
      }
    }
  }

  /// Consumes the current element and returns its original lexical fragment.
  /// The caller can retain [inScopeNamespaces] first to reparse the fragment
  /// with the namespace declarations inherited from its surrounding story.
  String readRawElement() {
    if (_type != XmlEventType.startElement) {
      throw StateError('Expected an XML start element');
    }
    final start = _nameStart - 1;
    skip();
    return _source.substring(start, _pos);
  }

  /// Advances past an exact fragment already read and validated by the caller.
  ///
  /// Use only with the same inherited namespaces and reader behavior. The
  /// matching start token is already open, and the usual end-token path
  /// still restores the parent depth and namespace scope.
  bool trySkipKnownElement(String fragment) {
    if (_type != XmlEventType.startElement) return false;
    final start = _nameStart - 1;
    if (!_source.startsWith(fragment, start)) return false;
    if (_emptyElement) {
      if (start + fragment.length != _pos) return false;
    } else {
      final close = fragment.lastIndexOf('</');
      if (close < 0 || start + close < _pos) return false;
      _pos = start + close;
    }
    next();
    return true;
  }

  _AttrSlice _attributeAt(int index) {
    RangeError.checkValidIndex(index, _attrs, 'index', _attributeCount);
    return _attrs[index];
  }

  /// attributeQualifiedName API.
  String attributeQualifiedName(int index) =>
      _attributeAt(index).qualified(_source);

  /// attributeLocalName API.
  String attributeLocalName(int index) => _attributeAt(index).local(_source);

  /// attributePrefix API.
  String attributePrefix(int index) => _attributeAt(index).prefix(_source);

  /// attributeValue API.
  String attributeValue(int index) => _attributeAt(index).decodedValue(_source);

  /// Offsets of the attribute value in the source, excluding quotes.
  ({int start, int end}) attributeValueRange(int index) {
    final attr = _attributeAt(index);
    return (start: attr.valueStart, end: attr.valueEnd);
  }

  /// attributeNamespace API.
  String attributeNamespace(int index) {
    final _AttrSlice attr = _attributeAt(index);
    if (attr.isXmlns || attr.prefixEnd <= attr.nameStart) {
      return '';
    }
    return _resolveSourcePrefix(attr.nameStart, attr.prefixEnd);
  }

  /// getAttribute API.
  String? getAttribute(String localName, {String? namespaceUri}) {
    for (int i = 0; i < _attributeCount; i++) {
      final _AttrSlice attr = _attrs[i];
      if (!attr.hasLocalName(_source, localName)) {
        continue;
      }
      if (namespaceUri == null) {
        return attr.decodedValue(_source);
      }
      if (attributeNamespace(i) == namespaceUri) {
        return attr.decodedValue(_source);
      }
    }
    return null;
  }

  /// attributesAsMap API.
  Map<String, String> attributesAsMap() {
    final Map<String, String> map = <String, String>{};
    for (int i = 0; i < _attributeCount; i++) {
      map[attributeQualifiedName(i)] = attributeValue(i);
    }
    return map;
  }

  void _readStartElement() {
    _type = XmlEventType.startElement;
    _readQName();
    _skipSpaces();
    final inherited = _namespaceScope;
    var scope = inherited;
    while (_pos < _source.length) {
      final int ch = _source.codeUnitAt(_pos);
      if (ch == _gt) {
        _pos++;
        break;
      }
      if (ch == _slash) {
        _pos++;
        _expect(_gt, 'Expected > after / in empty element');
        _emptyElement = true;
        break;
      }
      final attr = _readAttribute();
      _attributeCount++;
      if (attr.isXmlns) {
        if (identical(scope, inherited)) {
          scope = _NsScope(inherited, _depth + 1);
        }
        final key = attr.prefixEnd == attr.nameStart ? '' : attr.local(_source);
        scope.declare(key, attr.decodedValue(_source));
      } else if (attr.hasEntities) {
        // Validate entities even when no caller reads this attribute.
        _validateXmlEntities(_source, attr.valueStart, attr.valueEnd);
      }
      _skipSpaces();
    }
    _namespaceScope = scope;
    _elementStack
      ..add(_nameStart)
      ..add(_nameEnd);
    _depth = _elementStack.length ~/ 2;
  }

  void _readEndElement() {
    _type = XmlEventType.endElement;
    _pos++; // skip /
    final matched = _readMatchingCloseName();
    if (!matched) _readQName();
    _skipSpaces();
    _expect(_gt, 'Expected > at end of closing tag');
    if (_elementStack.isEmpty) {
      throw XmlParseException('Unexpected end tag </$qualifiedName>', _pos);
    }
    final openEnd = _elementStack.removeLast();
    final openStart = _elementStack.removeLast();
    if (!matched) {
      final open = _slice(openStart, openEnd);
      throw XmlParseException(
        'Mismatched end tag: expected </$open> but found </$qualifiedName>',
        _pos,
      );
    }
    _depth = _elementStack.length ~/ 2;
    if (_namespaceScope.depth > _depth) {
      _namespaceScope = _namespaceScope.parent!;
      _lastPrefixScope = null;
    }
  }

  // The expected name was tokenized on entry. Match it and capture the close
  // event in one pass. Re-tokenize mismatches for the normal diagnostics.
  bool _readMatchingCloseName() {
    final stackLength = _elementStack.length;
    if (stackLength == 0) return false;
    final openStart = _elementStack[stackLength - 2];
    final length = _elementStack[stackLength - 1] - openStart;
    final start = _pos;
    final end = start + length;
    final source = _source;
    if (end >= source.length) return false;
    final terminator = source.codeUnitAt(end);
    if (terminator != _gt && !_isXmlSpace(terminator)) return false;
    var prefixEnd = start;
    for (var i = 0; i < length; i++) {
      final ch = source.codeUnitAt(start + i);
      if (ch != source.codeUnitAt(openStart + i)) return false;
      if (ch == _colon && prefixEnd == start) prefixEnd = start + i;
    }
    _nameStart = start;
    _nameEnd = end;
    _prefixEnd = prefixEnd;
    _pos = end;
    return true;
  }

  void _readQName() {
    final start = _pos;
    var prefixEnd = start;
    var end = start;
    final source = _source;
    final length = source.length;
    while (end < length) {
      final ch = source.codeUnitAt(end);
      if (!_isNameChar(ch)) break;
      if (ch == _colon && prefixEnd == start) prefixEnd = end;
      end++;
    }
    if (end == start) {
      throw XmlParseException('Expected qualified name', start);
    }
    _pos = end;
    _nameStart = start;
    _nameEnd = end;
    _prefixEnd = prefixEnd;
  }

  _AttrSlice _readAttribute() {
    final int qStart = _pos;
    final source = _source;
    final length = source.length;
    int prefixEnd = qStart;
    int qEnd = qStart;
    while (qEnd < length) {
      final ch = source.codeUnitAt(qEnd);
      if (!_isNameChar(ch)) break;
      if (ch == _colon && prefixEnd == qStart) prefixEnd = qEnd;
      qEnd++;
    }
    if (qEnd == qStart) {
      throw XmlParseException('Expected attribute name', qStart);
    }
    _pos = qEnd;
    _skipSpaces();
    _expect(_eq, 'Expected = after attribute name');
    _skipSpaces();
    final int quote = source.codeUnitAt(_pos);
    if (quote != _quot && quote != _apos) {
      throw XmlParseException('Expected quoted attribute value', _pos);
    }
    final int vStart = _pos + 1;
    int vEnd = vStart;
    bool hasEntities = false;
    while (vEnd < length) {
      final ch = source.codeUnitAt(vEnd);
      if (ch == quote) break;
      if (ch == _amp) hasEntities = true;
      vEnd++;
    }
    _pos = vEnd;
    _expect(quote, 'Unterminated attribute value');

    final _AttrSlice attr;
    if (_attributeCount < _attrs.length) {
      attr = _attrs[_attributeCount];
    } else {
      attr = _AttrSlice();
      _attrs.add(attr);
    }
    return attr
      ..nameStart = qStart
      ..nameEnd = qEnd
      ..prefixEnd = prefixEnd
      ..valueStart = vStart
      ..valueEnd = vEnd
      ..hasEntities = hasEntities
      ..isXmlns =
          (prefixEnd == qStart ? qEnd : prefixEnd) == qStart + 5 &&
          _source.startsWith('xmlns', qStart);
  }

  void _readText() {
    _type = XmlEventType.characters;
    _textStart = _pos;
    while (_pos < _source.length) {
      final ch = _source.codeUnitAt(_pos);
      if (ch == _lt) break;
      if (ch == _amp) {
        _textHasEntities = true;
      }
      _pos++;
    }
    _textEnd = _pos;
  }

  void _readBang() {
    _pos++; // !
    if (_startsWith('--')) {
      _pos += 2;
      _type = XmlEventType.comment;
      _textStart = _pos;
      final int end = _source.indexOf('-->', _pos);
      if (end < 0) {
        throw XmlParseException('Unterminated comment', _pos);
      }
      _textEnd = end;
      _pos = end + 3;
      return;
    }
    if (_startsWith('[CDATA[')) {
      _pos += 7;
      _type = XmlEventType.cdata;
      _textStart = _pos;
      final int end = _source.indexOf(']]>', _pos);
      if (end < 0) {
        throw XmlParseException('Unterminated CDATA', _pos);
      }
      _textEnd = end;
      _pos = end + 3;
      return;
    }
    if (_startsWith('DOCTYPE')) {
      _type = XmlEventType.dtd;
      _textStart = _pos;
      _skipToBalancedGt();
      _textEnd = _pos - 1;
      return;
    }
    throw XmlParseException('Unsupported declaration after <!', _pos);
  }

  void _readPiOrDeclaration() {
    _pos++; // ?
    final int nameStart = _pos;
    while (_pos < _source.length && _isNameChar(_source.codeUnitAt(_pos))) {
      _pos++;
    }
    final String target = _source.substring(nameStart, _pos);
    _skipSpaces();
    _textStart = _pos;
    final int end = _source.indexOf('?>', _pos);
    if (end < 0) {
      throw XmlParseException('Unterminated processing instruction', _pos);
    }
    _textEnd = end;
    _pos = end + 2;
    if (target == 'xml') {
      _type = XmlEventType.xmlDeclaration;
      _nameStart = nameStart;
      _nameEnd = nameStart + 3;
    } else {
      _type = XmlEventType.processingInstruction;
      _nameStart = nameStart;
      _nameEnd = nameStart + target.length;
    }
  }

  void _skipToBalancedGt() {
    int depth = 1;
    bool inQuote = false;
    int quote = 0;
    while (_pos < _source.length) {
      final int ch = _source.codeUnitAt(_pos);
      _pos++;
      if (inQuote) {
        if (ch == quote) {
          inQuote = false;
        }
        continue;
      }
      if (ch == _quot || ch == _apos) {
        inQuote = true;
        quote = ch;
        continue;
      }
      if (ch == _lt) {
        depth++;
      } else if (ch == _gt) {
        depth--;
        if (depth == 0) {
          return;
        }
      }
    }
    throw XmlParseException('Unterminated DOCTYPE', _pos);
  }

  String _resolveSourcePrefix(int start, int end) {
    if (start == end) return _resolvePrefix('');
    if (identical(_namespaceScope, _lastPrefixScope) &&
        end - start == _lastPrefix.length &&
        _source.startsWith(_lastPrefix, start)) {
      return _lastPrefixUri;
    }
    _lastPrefixScope = _namespaceScope;
    _lastPrefix = _slice(start, end);
    return _lastPrefixUri = _resolvePrefix(_lastPrefix);
  }

  String _resolvePrefix(String prefix) {
    if (prefix == 'xml') {
      return 'http://www.w3.org/XML/1998/namespace';
    }
    if (prefix == 'xmlns') {
      return 'http://www.w3.org/2000/xmlns/';
    }
    return _namespaceScope.resolve(prefix);
  }

  void _skipSpaces() {
    while (_pos < _source.length && _isXmlSpace(_source.codeUnitAt(_pos))) {
      _pos++;
    }
  }

  void _expect(int codeUnit, String message) {
    if (_pos >= _source.length || _source.codeUnitAt(_pos) != codeUnit) {
      throw XmlParseException(message, _pos);
    }
    _pos++;
  }

  bool _startsWith(String token) {
    if (_pos + token.length > _source.length) {
      return false;
    }
    return _source.startsWith(token, _pos);
  }

  /// substring API.
  String _slice(int start, int end) => _source.substring(start, end);

  static String _stripBom(String source) {
    if (source.isNotEmpty && source.codeUnitAt(0) == 0xFEFF) {
      return source.substring(1);
    }
    return source;
  }
}

/// Decodes XML predefined and numeric character entities.
String decodeXmlEntities(
  String raw, {
  bool preserveCarriageReturnReferences = false,
}) {
  if (preserveCarriageReturnReferences) raw = _normalizeXmlNewlines(raw);
  var amp = raw.indexOf('&');
  if (amp < 0) return _normalizeXmlNewlines(raw);

  final out = StringBuffer();
  var cursor = 0;
  final end = raw.length;
  while (amp >= 0) {
    if (amp > cursor) out.write(raw.substring(cursor, amp));
    // Embedded XML in Word fields contains many escaped tags.
    final angle = _escapedAngleAt(raw, amp);
    if (angle != null) {
      out.writeCharCode(angle);
      cursor = amp + 4;
    } else {
      final semi = _entityEnd(raw, amp, end, 0);
      out.writeCharCode(_entityCodePoint(raw.substring(amp + 1, semi)));
      cursor = semi + 1;
    }
    if (cursor == end) break;
    amp = raw.indexOf('&', cursor);
  }
  if (cursor < end) out.write(raw.substring(cursor));
  final decoded = out.toString();
  return preserveCarriageReturnReferences
      ? decoded
      : _normalizeXmlNewlines(decoded);
}

String _normalizeXmlNewlines(String value) => value.contains('\r')
    ? value.replaceAll('\r\n', '\n').replaceAll('\r', '\n')
    : value;

int? _escapedAngleAt(String source, int amp) => source.startsWith('&lt;', amp)
    ? _lt
    : source.startsWith('&gt;', amp)
    ? _gt
    : null;

int _entityEnd(String source, int amp, int end, int start) {
  final semi = source.indexOf(';', amp + 1);
  if (semi < 0 || semi >= end) {
    throw XmlParseException('Unterminated entity', amp - start);
  }
  return semi;
}

// Validate directly against the source token without building decoded text.
void _validateXmlEntities(String source, int start, int end) {
  var amp = source.indexOf('&', start);
  while (amp >= 0 && amp < end) {
    final int next;
    if (amp + 4 <= end && _escapedAngleAt(source, amp) != null) {
      next = amp + 4;
    } else {
      final semi = _entityEnd(source, amp, end, start);
      final code = _entityCodePoint(source.substring(amp + 1, semi));
      RangeError.checkValueInInterval(code, 0, 0x10FFFF);
      next = semi + 1;
    }
    if (next == end) return;
    amp = source.indexOf('&', next);
  }
}

/// Encodes text for XML character data.
String encodeXmlText(String raw) => _escape(raw, escapeQuot: false);

/// Encodes text for a double-quoted XML attribute.
String encodeXmlAttribute(String raw) => _escape(raw, escapeQuot: true);

String _escape(String raw, {required bool escapeQuot}) {
  StringBuffer? buffer;
  var start = 0;
  final length = raw.length;
  for (var index = 0; index < length; index++) {
    final ch = raw.codeUnitAt(index);
    final String replacement;
    switch (ch) {
      case _amp:
        replacement = '&amp;';
      case _lt:
        replacement = '&lt;';
      case _gt:
        replacement = '&gt;';
      case _quot when escapeQuot:
        replacement = '&quot;';
      default:
        if ((ch >= 0x20 && ch <= 0xD7FF) ||
            (ch >= 0xE000 && ch <= 0xFFFD) ||
            ch == 0x09 ||
            ch == 0x0A ||
            ch == 0x0D) {
          continue;
        }
        if (ch >= 0xD800 && ch <= 0xDBFF && index + 1 < length) {
          final low = raw.codeUnitAt(index + 1);
          if (low >= 0xDC00 && low <= 0xDFFF) {
            index++;
            continue;
          }
        }
        // Strict XML 1.0 consumers reject controls and unpaired surrogates.
        replacement = '\uFFFD';
    }
    // Copy intact ranges in bulk, including any supplementary characters.
    buffer ??= StringBuffer();
    if (index > start) buffer.write(raw.substring(start, index));
    buffer.write(replacement);
    start = index + 1;
  }
  if (buffer == null) return raw;
  if (start < length) buffer.write(raw.substring(start));
  return buffer.toString();
}

int _entityCodePoint(String body) {
  switch (body) {
    case 'lt':
      return _lt;
    case 'gt':
      return _gt;
    case 'amp':
      return _amp;
    case 'quot':
      return _quot;
    case 'apos':
      return _apos;
  }
  if (body.startsWith('#x') || body.startsWith('#X')) {
    return int.parse(body.substring(2), radix: 16);
  }
  if (body.startsWith('#')) {
    return int.parse(body.substring(1), radix: 10);
  }
  throw XmlParseException('Unknown entity &$body;', 0);
}

class _AttrSlice {
  int nameStart = 0;
  int nameEnd = 0;
  int prefixEnd = 0;
  int valueStart = 0;
  int valueEnd = 0;
  bool hasEntities = false;
  bool isXmlns = false;

  /// qualified API.
  String qualified(String source) => source.substring(nameStart, nameEnd);

  /// local API.
  String local(String source) {
    if (prefixEnd > nameStart) {
      return source.substring(prefixEnd + 1, nameEnd);
    }
    return source.substring(nameStart, nameEnd);
  }

  bool hasLocalName(String source, String name) {
    final start = prefixEnd > nameStart ? prefixEnd + 1 : nameStart;
    return name.length == nameEnd - start && source.startsWith(name, start);
  }

  /// prefix API.
  String prefix(String source) {
    if (prefixEnd > nameStart) {
      return source.substring(nameStart, prefixEnd);
    }
    return '';
  }

  /// decodedValue API.
  String decodedValue(String source) {
    final String raw = source.substring(valueStart, valueEnd);
    if (!hasEntities) {
      return raw;
    }
    return decodeXmlEntities(raw);
  }
}

class _NsScope {
  _NsScope(this.parent, this.depth);

  /// root API.
  _NsScope.root() : parent = null, depth = 0;

  _NsScope.inherited(Map<String, String> namespaces)
    : parent = null,
      depth = 0 {
    _map.addAll(namespaces);
  }

  final _NsScope? parent;
  final int depth;
  final Map<String, String> _map = <String, String>{};

  // Declaration scopes are populated before publishing their start event.
  // Descendants without declarations reuse the same immutable snapshot.
  late final Map<String, String> snapshot = _map.isEmpty
      ? parent?.snapshot ?? const <String, String>{}
      : Map.unmodifiable({...?parent?.snapshot, ..._map});

  /// declare API.
  void declare(String prefix, String uri) {
    _map[prefix] = uri;
  }

  /// resolve API.
  String resolve(String prefix) {
    final String? local = _map[prefix];
    if (local != null) {
      return local;
    }
    final _NsScope? up = parent;
    if (up == null) {
      return '';
    }
    return up.resolve(prefix);
  }
}

/// Thrown when the pull parser encounters malformed XML.
class XmlParseException implements Exception {
  /// XmlParseException API.
  XmlParseException(this.message, this.position);

  /// message API.
  final String message;

  /// position API.
  final int position;

  @override
  /// toString API.
  String toString() => 'XmlParseException: $message (at $position)';
}

bool _isXmlSpace(int ch) =>
    ch == 0x20 || ch == 0x09 || ch == 0x0A || ch == 0x0D;

bool _isNameChar(int ch) {
  return (ch >= 65 && ch <= 90) ||
      (ch >= 97 && ch <= 122) ||
      (ch >= 48 && ch <= 57) ||
      ch == 95 ||
      ch == 45 ||
      ch == 46 ||
      ch == 58 ||
      ch >= 0xC0;
}

const int _lt = 0x3C;
const int _gt = 0x3E;
const int _slash = 0x2F;
const int _bang = 0x21;
const int _quest = 0x3F;
const int _eq = 0x3D;
const int _quot = 0x22;
const int _apos = 0x27;
const int _amp = 0x26;
const int _colon = 0x3A;
