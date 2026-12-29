import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../odf/odf_text.dart';
import '../../odf/odf_zotero.dart';
import '../../opc/office_package_parts.dart';
import '../../opc/opc_archive.dart';
import '../../opc/zip/zip_reader.dart';
import '../../visual/office_visual.dart' show PictureWrap;
import '../../xml/namespaces.dart';
import '../../xml/xml_node.dart';
import '../model/wml_document.dart';
import '../model/word_lists.dart';
import '../model/word_notes.dart';
import '../model/word_table.dart';
import '../model/word_table_double_border.dart';
import '../model/word_table_formulas.dart';
import '../model/word_zotero.dart';
import '../model/word_zotero_data.dart';
import '../properties/wml_properties.dart';
import 'odt_note_start_convention.dart';
import 'odt_reader_images.dart';
import 'odt_reader_styles.dart';
import 'odt_reader_text_style.dart';
import 'odt_table_borders.dart';
import 'word_ai_origin_io.dart';

const _svg = 'urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0';
const _style = 'urn:oasis:names:tc:opendocument:xmlns:style:1.0';
const _fo = 'urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0';
const _xlink = 'http://www.w3.org/1999/xlink';
const _xml = 'http://www.w3.org/XML/1998/namespace';
const _meta = 'urn:oasis:names:tc:opendocument:xmlns:meta:1.0';
const _loext =
    'urn:org:documentfoundation:names:experimental:office:xmlns:loext:1.0';
const _tableNumericTypes = {'float', 'percentage', 'currency'};

/// Converts a bounded native ODT into an editable Word document.
///
/// This is an explicit conversion boundary, not a lossless ODF round trip.
/// Supported paragraphs, styles, hyperlinks, simple lists, bounded merged tables and
/// authored notes keep their native structure. Canonical Zotero fields use the
/// inventory's exact paragraph identities and UTF-16 positions. Unsupported
/// content or ambiguous fields refuse the whole import before publication.
/// Save the result as DOCX to retain active Word/Zotero fields. Ordinary ODT
/// export retains its separate cached-result contract.
abstract final class OdtDocumentReader {
  static Future<WmlDocument> readBytes(
    Uint8List bytes, {
    OdfZoteroLimits limits = const OdfZoteroLimits(),
  }) async {
    limits.validate();
    if (bytes.length > limits.maxArchiveBytes) {
      throw const OdfZoteroLimitException('archive bytes');
    }
    // Bind inventory and rich parsing to the same immutable input across awaits.
    final source = Uint8List.fromList(bytes);
    final inventory = await OdfZotero.inspect(source, limits: limits);
    for (final issue in inventory.issues) {
      // Drawing observations remain conservative in the read-only inventory.
      // The rich reader must account for their exact paths after successfully
      // validating and materializing complete supported drawing frames.
      if (issue.code != OdfZoteroIssueCode.unsupportedContent ||
          issue.location?.part != 'content.xml') {
        throw UnsupportedError(issue.message);
      }
    }
    for (final field in inventory.fields) {
      // The inventory conservatively guards a whole paragraph containing a
      // note anchor. This richer reader may qualify its supported content, but
      // never repairs ambiguous endpoints, stories, owners or field metadata.
      final needsRichQualification =
          field.isValid &&
          field.issues.every(
            (issue) => issue.code == OdfZoteroIssueCode.unsupportedContent,
          );
      if (!field.isImportCandidate && !needsRichQualification) {
        throw FormatException(
          'The native Zotero field cannot be imported: '
          '${field.issues.map((issue) => issue.code.name).join(', ')}.',
        );
      }
    }
    final preferences = inventory.preferences;
    if (!preferences.isValid || preferences.issues.isNotEmpty) {
      throw const FormatException('Invalid native ODT Zotero preferences.');
    }
    if (preferences.rawData?.isNotEmpty == true &&
        !preferences.usesReferenceMarks) {
      throw const FormatException(
        'Native ODT import requires ReferenceMark Zotero preferences.',
      );
    }
    final zip = ZipReader.fromBytes(
      source,
      maxEntries: limits.maxZipEntries,
      rejectDuplicateNames: true,
    );
    // These exact parts have already passed cumulative XML/element/depth and
    // duplicate-attribute validation in the inventory, using the same bytes.
    final parts = OfficePackageParts(
      (name) => zip.contains(name)
          ? utf8.decode(zip.read(name, maxBytes: limits.maxPartBytes))
          : null,
      maxXmlDepth: limits.maxXmlDepth,
    );
    final content = (await parts.xml('content.xml'))!.root!;
    final styles = (await parts.xml('styles.xml'))?.root;
    final metadata = (await parts.xml('meta.xml'))?.root;
    final generator = _generator(metadata);
    final libreOfficeNoteOffsets = _usesLibreOfficeNoteOffsets(generator);
    final crispOfficeNoteOffsets = generator == odtZoteroNoteOffsetGenerator;
    if (!libreOfficeNoteOffsets &&
        !crispOfficeNoteOffsets &&
        _declaresNoteOffsets(metadata)) {
      // A malformed declaration of a known offset convention cannot become a
      // generic start-one document just because its cached labels are empty.
      throw UnsupportedError(
        'Ambiguous or unsupported note-offset producer declaration.',
      );
    }
    final reader = _OdtReader(
      content,
      styles,
      inventory,
      limits,
      zip,
      libreOfficeNoteOffsets: libreOfficeNoteOffsets,
      crispOfficeNoteOffsets: crispOfficeNoteOffsets,
    );
    final document = reader.read();
    reader.readMetadata(metadata);
    WordAiOriginIo.readOdt(document, metadata);
    if (metadata != null) {
      // Preserve unrelated and future ODF metadata verbatim in the DOCX.
      // Active Zotero settings remain in their separately owned native Word
      // custom properties; this archival custom XML part is never consulted
      // by ordinary Zotero callbacks.
      final package = document.package ??= OpcPackage.create(
        OpcPackageKind.word,
      );
      package.createPart(
        '/customXml/qudsOdtMetadata.xml',
        'application/xml',
        zip.read('meta.xml', maxBytes: limits.maxPartBytes),
      );
      package
          .relationshipsFor('/word/document.xml')
          .add(
            type:
                'http://schemas.openxmlformats.org/officeDocument/2006/relationships/customXml',
            target: '../customXml/qudsOdtMetadata.xml',
          );
    }
    // Only a fully reconstructed document may adopt foreign storage settings.
    document.zoteroDocumentData = WordZoteroDocumentData.fromOdt(
      preferences.rawData ?? '',
    );
    document.sourceByteLength = source.length;
    return document;
  }

  /// Byte-based dispatch for the Word loader, independent of a file extension.
  /// Malformed ZIP packages continue to the normal loader's error handling.
  static bool isOdt(Uint8List bytes) {
    if (bytes.length < 4 || bytes[0] != 0x50 || bytes[1] != 0x4b) {
      return false;
    }
    final ZipReader zip;
    try {
      zip = ZipReader.fromBytes(bytes);
    } on ZipException {
      return false;
    }
    if (!zip.contains('mimetype') &&
        zip.contains('content.xml') &&
        !zip.contains('[Content_Types].xml')) {
      // Route damaged ODF-looking input through the strict native reader,
      // rather than repairing it into an empty DOCX model.
      return true;
    }
    return zip.contains('mimetype') &&
        utf8.decode(zip.read('mimetype', maxBytes: 128)) ==
            'application/vnd.oasis.opendocument.text';
  }

  /// Only one unwrapped, attribute-free producer declaration may select an
  /// offset convention. Ambiguous metadata retains generic ODF semantics.
  static String? _generator(XmlElement? root) {
    if (root == null || !_is(root, odfOfficeNamespace, 'document-meta')) {
      return null;
    }
    final containers = root
        .childrenNamed('meta', namespaceUri: odfOfficeNamespace)
        .toList();
    if (containers.length != 1) return null;
    final generators = containers.single
        .childrenNamed('generator', namespaceUri: _meta)
        .toList();
    if (generators.length != 1) return null;
    // A second declaration inside a wrapper cannot silently lend a meaning
    // to the direct declaration. The inventory has already bounded this DOM.
    var containerCount = 0;
    var generatorCount = 0;
    final pending = <XmlElement>[root];
    while (pending.isNotEmpty) {
      final element = pending.removeLast();
      if (_is(element, odfOfficeNamespace, 'meta')) containerCount++;
      if (_is(element, _meta, 'generator')) generatorCount++;
      if (containerCount > 1 || generatorCount > 1) return null;
      pending.addAll(element.childElements);
    }
    final generator = generators.single;
    if (generator.childElements.isNotEmpty ||
        generator.attributes.any(
          (attribute) =>
              attribute.prefix != 'xmlns' && attribute.qualifiedName != 'xmlns',
        )) {
      return null;
    }
    return generator.text;
  }

  static bool _declaresNoteOffsets(XmlElement? root) {
    if (root == null) return false;
    final pending = <XmlElement>[root];
    while (pending.isNotEmpty) {
      final element = pending.removeLast();
      // A recognizable but wrongly namespaced declaration is malformed too;
      // its offset cannot safely fall back to literal generic numbering.
      if (element.localName == 'generator') {
        final value = element.text;
        if (value.contains('CrispOffice Zotero ODT note-offsets') ||
            value.contains('LibreOffice/') ||
            value.contains('LibreOfficeDev/')) {
          return true;
        }
      }
      pending.addAll(element.childElements);
    }
    return false;
  }

  /// LibreOffice's ODF exporter stores a zero-based note offset where ODF
  /// describes an initial number. Use that convention only for an unambiguous
  /// stock producer declaration; note import still verifies the visible labels.
  static bool _usesLibreOfficeNoteOffsets(String? generator) {
    if (generator == null) return false;
    final match = RegExp(
      r'^LibreOffice(?:Dev)?/[0-9]+(?:\.[0-9]+){1,3}'
      r'(?:\.(?:alpha|beta|rc)[0-9]+)?\$[A-Za-z0-9_]+'
      // Ubuntu, Debian and others name their own build in place of the source.
      r' LibreOffice_project/(?:[0-9a-f]{40}|[0-9]{1,6}(?:m[0-9]+)?\$Build-[0-9]{1,3})$',
    ).firstMatch(generator);
    return match != null && match.end == generator.length;
  }
}

final class _OdtReader {
  _OdtReader(
    this.content,
    XmlElement? styleRoot,
    this.inventory,
    this.limits,
    ZipReader zip, {
    required this.libreOfficeNoteOffsets,
    required this.crispOfficeNoteOffsets,
  }) : styles = OdtReaderStyles(content, styles: styleRoot),
       textBudget = OdfTextBudget(limits.maxTextBytes) {
    images = OdtReaderImages(zip, styles);
    _index(content, '/0');
  }

  final XmlElement content;
  final OdfZoteroInventory inventory;
  final OdfZoteroLimits limits;
  final bool libreOfficeNoteOffsets;
  final bool crispOfficeNoteOffsets;
  final OdtReaderStyles styles;
  late final OdtReaderImages images;
  final OdfTextBudget textBudget;
  final runBudget = OdtReaderRunBudget();
  final document = WmlDocument(sections: []);
  final paths = Map<XmlElement, String>.identity();
  final sourceOrder = <String, int>{};
  final markOffsets = <String, _RichAnchor>{};
  final noteOrders = <int>[];
  final noteRunOrders = Map<WmlRun, int>.identity();
  final drawingOrders = <int>[];
  final _drawingPaths = <String>{};
  final listParagraphs = Set<WmlParagraph>.identity();
  final paragraphs = <String, WmlParagraph>{};
  final _bibliographySections = <String>{};
  final _nativeMarks = <String>{};
  final _noteIds = <String>{};
  final _noteConfigurations = <bool, OdtReaderNoteConfiguration>{};
  var _tableCount = 0;
  var _cellCount = 0;
  var _listCount = 0;
  var _generatedParagraphs = 0;
  var _inCoveredCell = false;
  int? _lastFrameOrder;

  void _index(XmlElement element, String path) {
    paths[element] = path;
    sourceOrder[path] = sourceOrder.length;
    var index = 0;
    for (final child in element.childElements) {
      _index(child, '$path/${index++}');
    }
  }

  WmlDocument read() {
    _structuralText(content);
    for (final field in inventory.fields) {
      if (field.storage == OdfZoteroStorage.section) {
        _bibliographySections.add(field.name);
      } else {
        _nativeMarks.add(field.name);
      }
    }
    _attributes(content, {
      odfOfficeNamespace: {'version'},
    });
    for (final child in content.childElements) {
      if (_is(child, odfOfficeNamespace, 'scripts')) {
        _attributes(child, {});
        _empty(child);
        continue;
      }
      if (child.namespaceUri != odfOfficeNamespace ||
          !{
            'font-face-decls',
            'automatic-styles',
            'body',
          }.contains(child.localName)) {
        _unsupported(child);
      }
    }
    final body = content
        .childrenNamed('body', namespaceUri: odfOfficeNamespace)
        .single;
    _attributes(body, {});
    _structuralText(body);
    final text = body
        .childrenNamed('text', namespaceUri: odfOfficeNamespace)
        .single;
    if (body.childElements.length != 1) _unsupported(body);
    _attributes(text, {
      odfTextNamespace: {'use-soft-page-breaks'},
    });
    final softPageBreaks = _attr(
      text,
      'use-soft-page-breaks',
      odfTextNamespace,
    );
    if (softPageBreaks != null &&
        !RegExp(
          r'^[ \t\r\n]*(?:true|false|1|0)[ \t\r\n]*$',
        ).hasMatch(softPageBreaks)) {
      throw const FormatException('Invalid ODT soft-page-break hint.');
    }
    // ODF 1.3 19.903 makes these cached pagination hints optional. The native
    // layout recomputes pagination; authored hard breaks retain their separate
    // paragraph/run properties. The writer does not export stale soft hints.
    final regions = <({List<WmlBlock> blocks, OdtSectionColumns? columns})>[];
    final columnSectionNames = <String>{};
    final tail = _blocks(
      text,
      onColumnSection: (node, preceding) {
        final name = _attr(node, 'name', odfTextNamespace);
        if (name == null ||
            name.trim().isEmpty ||
            !columnSectionNames.add(name)) {
          throw const FormatException(
            'Invalid or duplicate ODT text section name.',
          );
        }
        final columns = styles.sectionColumns(
          _attr(node, 'style-name', odfTextNamespace),
        );
        if (preceding.isNotEmpty) {
          regions.add((blocks: preceding.toList(), columns: null));
        }
        regions.add((blocks: _blocks(node), columns: columns));
      },
    );
    if (tail.isNotEmpty || regions.isEmpty) {
      regions.add((blocks: tail, columns: null));
    }
    for (final issue in inventory.issues) {
      if (!_drawingPaths.contains(issue.location?.path)) {
        throw UnsupportedError(issue.message);
      }
    }
    final page = WmlSection();
    document.footnoteSeparator = styles.applyPageLayout(
      page,
      hasFootnotes: document.footnotes.isNotEmpty,
      libreOfficeZeroSeparatorLengths: libreOfficeNoteOffsets,
    );
    for (final (index, region) in regions.indexed) {
      final columns = region.columns;
      if (columns != null && page.columnCount > 1) {
        throw UnsupportedError(
          'ODT text columns inside page columns are not supported.',
        );
      }
      final geometry = columns?.geometryFor(page.contentWidth);
      document.sections.add(
        WmlSection(
          blocks: region.blocks,
          pageSize: page.pageSize,
          margins: page.margins,
          breakKind: index == 0
              ? page.breakKind
              : WmlSectionBreakKind.continuous,
          columnCount: columns?.count ?? page.columnCount,
          columnSep: columns == null
              ? page.columnSep
              : columns.separator != null,
          columnSeparatorStyle: columns == null
              ? page.columnSeparatorStyle
              : columns.separator,
          columnsFromPageStyle: columns == null && page.columnsFromPageStyle,
          balanceColumns: columns?.balance,
          columnSpace: geometry?.gap ?? page.columnSpace,
          textColumns: geometry?.columns ?? page.textColumns,
        ),
      );
    }
    if (_noteConfigurations.isNotEmpty) {
      // Automatic numbering has one exact, continuous sequence per
      // note class. Store both classes explicitly: Word defaults endnotes to
      // lower Roman and cannot infer the ODT format from cached labels.
      final noteProperties = StringBuffer();
      for (final endnote in [false, true]) {
        final configuration = _noteConfigurations[endnote];
        if (configuration == null) continue;
        final tag = endnote ? 'endnotePr' : 'footnotePr';
        noteProperties.write(
          '<w:$tag><w:numFmt w:val="${configuration.nativeFormat}"/>'
          '<w:numStart w:val="${configuration.start}"/>'
          '<w:numRestart w:val="continuous"/>'
          '</w:$tag>',
        );
      }
      final source = WmlSectionSource(
        xml:
            '<w:sectPr xmlns:w="${OfficeNamespaces.w}">'
            '$noteProperties</w:sectPr>',
        values: const <String, String>{},
      );
      for (final section in document.sections) {
        section.sourceProperties = source;
      }
    }
    _attachFields();
    // Source ODF offsets exclude the visible note number. After reconstruction,
    // use the same numbered anchor representation as the DOCX reader/layout.
    for (final reference in noteRunOrders.keys) {
      reference.text = '${reference.noteRefId}';
    }
    final actual = WordZotero.fields(document);
    if (actual.length != inventory.fields.length) {
      throw const FormatException(
        'Native ODT field reconstruction is incomplete.',
      );
    }
    final expected = <String, Map<String, int>>{};
    for (final field in inventory.fields) {
      final caches = expected.putIfAbsent(
        ' ADDIN ZOTERO_${field.logicalCode} ',
        () => <String, int>{},
      );
      caches.update(field.cachedText, (count) => count + 1, ifAbsent: () => 1);
    }
    for (final field in actual) {
      final values = expected[field.instruction];
      final count = values?[field.cachedText] ?? 0;
      if (count == 0) {
        throw const FormatException(
          'Native ODT field content changed during import.',
        );
      }
      values![field.cachedText] = count - 1;
      if (!field.isValid ||
          field.locked ||
          field.nested ||
          field.opaqueMetadata ||
          (field.kind == ZoteroFieldKind.citation && !field.canEdit)) {
        throw const FormatException(
          'Native ODT field has unsupported editable ownership.',
        );
      }
    }
    return document;
  }

  List<WmlBlock> _blocks(
    XmlElement owner, {
    bool inNote = false,
    int tableDepth = 0,
    int listDepth = 0,
    String? inheritedListStyle,
    WmlOdtListItem? containingListItem,
    void Function(XmlElement, List<WmlBlock>)? onColumnSection,
  }) {
    final result = <WmlBlock>[];
    for (final node in owner.children) {
      if (node is XmlText || node is XmlCdata) {
        final value = node is XmlText ? node.text : (node as XmlCdata).text;
        if (value.trim().isNotEmpty) _unsupported(owner);
        continue;
      }
      if (node is! XmlElement) continue;
      if (isOdfParagraph(node)) {
        final children = node.childElements.take(2).toList();
        final frame =
            !inNote &&
                tableDepth == 0 &&
                listDepth == 0 &&
                children.length == 1 &&
                _is(children.single, odfDrawingNamespace, 'frame')
            ? children.single
            : null;
        if (frame?.firstChild('text-box', namespaceUri: odfDrawingNamespace) !=
            null) {
          _validateDedicatedDrawingHost(node);
          result.add(_textFrame(frame!));
        } else if (frame != null &&
            _attr(frame, 'anchor-type', odfTextNamespace) == 'paragraph' &&
            frame.firstChild('image', namespaceUri: odfDrawingNamespace) !=
                null &&
            frame.firstChild('object', namespaceUri: odfDrawingNamespace) ==
                null &&
            _isDedicatedDrawingHost(node)) {
          _validateDedicatedDrawingHost(node);
          final picture = images.read(frame, floating: true);
          _recordFrameOrder(frame);
          _recordImagePaths(frame);
          result.add(WmlVisual(visual: picture));
        } else {
          result.add(
            _paragraph(
              node,
              inNote: inNote,
              inTable: tableDepth > 0,
              allowParagraphPictures: !inNote && !_inCoveredCell,
              containingListStyle: inheritedListStyle,
            ),
          );
        }
      } else if (_is(node, odfTableNamespace, 'table')) {
        result.add(_table(node, inNote: inNote, depth: tableDepth + 1));
      } else if (_is(node, odfTextNamespace, 'list')) {
        result.addAll(
          _list(
            node,
            inNote: inNote,
            tableDepth: tableDepth,
            depth: listDepth,
            inheritedStyle: inheritedListStyle,
            containingListItem: containingListItem,
          ),
        );
      } else if (_is(node, odfTextNamespace, 'section')) {
        if (_inCoveredCell) _unsupported(node);
        _attributes(node, {
          odfTextNamespace: {'name', 'style-name', 'protected'},
        });
        final name = _attr(node, 'name', odfTextNamespace);
        final protection = _attr(node, 'protected', odfTextNamespace);
        if (protection != null && protection != 'false' && protection != '0') {
          _unsupported(node);
        }
        if (_bibliographySections.contains(name)) {
          styles.validateBibliographySection(
            _attr(node, 'style-name', odfTextNamespace),
          );
          result.addAll(_blocks(node, inNote: inNote, tableDepth: tableDepth));
        } else if (onColumnSection != null) {
          onColumnSection(node, result);
          result.clear();
        } else {
          _unsupported(node);
        }
      } else if (_is(node, odfTextNamespace, 'sequence-decls')) {
        if (_inCoveredCell) _unsupported(node);
        // Inert declarations generated by LibreOffice do not author content.
        // A later sequence field is rejected by the inline parser.
        _attributes(node, {});
        final names = <String>{};
        if (node.children.any(
          (child) =>
              (child is XmlText || child is XmlCdata) &&
              !(child is XmlText ? child.text : (child as XmlCdata).text)
                  .codeUnits
                  .every(_whitespace),
        )) {
          _unsupported(node);
        }
        for (final declaration in node.childElements) {
          if (!_is(declaration, odfTextNamespace, 'sequence-decl') ||
              declaration.childElements.isNotEmpty ||
              !declaration.text.codeUnits.every(_whitespace)) {
            _unsupported(declaration);
          }
          _attributes(declaration, {
            odfTextNamespace: {
              'name',
              'display-outline-level',
              'separation-character',
            },
          });
          final name = _attr(declaration, 'name', odfTextNamespace);
          final level = _attr(
            declaration,
            'display-outline-level',
            odfTextNamespace,
          );
          final separator = _attr(
            declaration,
            'separation-character',
            odfTextNamespace,
          );
          if (name == null ||
              name.isEmpty ||
              !names.add(name) ||
              level == null ||
              !RegExp(
                r'^[ \t\r\n]*(?:\+?[0-9]+|-0+)[ \t\r\n]*$',
              ).hasMatch(level) ||
              (separator != null && separator.runes.length != 1)) {
            _unsupported(declaration);
          }
        }
      } else {
        _unsupported(node);
      }
    }
    return result;
  }

  void _validateDedicatedDrawingHost(XmlElement host) {
    _attributes(host, {
      odfTextNamespace: {'style-name'},
    });
    if (!_isDedicatedDrawingHost(host)) _unsupported(host);
  }

  bool _isDedicatedDrawingHost(XmlElement host) {
    if (host.localName != 'p' || _attr(host, 'id', _xml) != null) return false;
    for (final node in host.children) {
      final text = node is XmlText
          ? node.text
          : node is XmlCdata
          ? node.text
          : '';
      if (!text.codeUnits.every(_whitespace)) return false;
    }
    final hostStyle = _attr(host, 'style-name', odfTextNamespace);
    final hostProps = styles.paragraphProperties(hostStyle);
    return hostProps.lineSpacingRule == WmlLineSpacingRule.exact &&
        (hostProps.lineSpacing - 1).abs() <= 0.01 &&
        hostProps.spacingBefore == 0 &&
        hostProps.spacingAfter == 0 &&
        !hostProps.pageBreakBefore &&
        !hostProps.columnBreakBefore &&
        !hostProps.keepWithNext &&
        hostProps.shadingFill == null &&
        hostProps.borderColor == null &&
        !styles.paragraphPageBreakAfter(hostStyle) &&
        styles.paragraphRunProperties(hostStyle).fontSizeHalfPoints == 2;
  }

  WmlFrame _textFrame(XmlElement frame) {
    _attributes(frame, {
      odfTextNamespace: {'anchor-type'},
      odfDrawingNamespace: {'name', 'style-name', 'fill-color', 'z-index'},
      _svg: {'x', 'y', 'width', 'height'},
    });
    _structuralText(frame);
    final children = frame.childElements.take(2).toList();
    if (_attr(frame, 'anchor-type', odfTextNamespace) != 'paragraph' ||
        children.length != 1 ||
        !_is(children.single, odfDrawingNamespace, 'text-box')) {
      _unsupported(frame);
    }
    _recordFrameOrder(frame);

    double dimension(String name, {bool offset = false}) {
      final value = _attr(frame, name, _svg);
      if (value == null) _unsupported(frame);
      final points = _length(value, allowNegative: offset);
      if (!offset && points <= 0) _unsupported(frame);
      return points;
    }

    final graphic = styles.textFrameProperties(
      _attr(frame, 'style-name', odfDrawingNamespace),
    );
    final box = children.single;
    _attributes(box, {});
    _structuralText(box);
    final blocks = <WmlBlock>[];
    for (final child in box.childElements) {
      if (!isOdfParagraph(child)) _unsupported(child);
      final paragraph = _paragraph(child, inNote: false, inTable: false);
      if (paragraph.properties.pageBreakBefore ||
          paragraph.properties.columnBreakBefore ||
          paragraph.inlines.any(
            (inline) =>
                (inline is WmlRun &&
                    (inline.noteRefId != null ||
                        inline.inlineVisual != null)) ||
                (inline is WmlBreak &&
                    inline.type != WmlBreakType.textWrapping),
          )) {
        _unsupported(child);
      }
      blocks.add(paragraph);
    }
    final fill = _attr(frame, 'fill-color', odfDrawingNamespace);
    if (fill != null && !RegExp(r'^#[a-fA-F0-9]{6}$').hasMatch(fill)) {
      _unsupported(frame);
    }
    final path = paths[frame]!;
    _drawingPaths.add(path);
    _drawingPaths.add(paths[box]!);
    drawingOrders.add(sourceOrder[path]!);
    return WmlFrame(
      x: dimension('x', offset: true),
      y: dimension('y', offset: true),
      width: dimension('width'),
      height: dimension('height'),
      anchor: graphic.anchor,
      wrap: graphic.wrap,
      insetLeft: graphic.padding.left,
      insetTop: graphic.padding.top,
      insetRight: graphic.padding.right,
      insetBottom: graphic.padding.bottom,
      fillColor: fill?.substring(1).toUpperCase() ?? graphic.fill,
      blocks: blocks,
    );
  }

  void _recordFrameOrder(XmlElement frame) {
    final order = _attr(frame, 'z-index', odfDrawingNamespace);
    if (order != null) {
      final index = int.tryParse(order);
      if (index == null ||
          index < 0 ||
          (_lastFrameOrder != null && index <= _lastFrameOrder!)) {
        _unsupported(frame);
      }
      _lastFrameOrder = index;
    }
  }

  void _recordImagePaths(XmlElement frame) {
    final path = paths[frame]!;
    final image = frame
        .childrenNamed('image', namespaceUri: odfDrawingNamespace)
        .single;
    _drawingPaths.add(path);
    _drawingPaths.add(paths[image]!);
    final contour = frame.firstChild(
      'contour-polygon',
      namespaceUri: odfDrawingNamespace,
    );
    if (contour != null) _drawingPaths.add(paths[contour]!);
    if (!_inCoveredCell) drawingOrders.add(sourceOrder[path]!);
  }

  WmlParagraph _paragraph(
    XmlElement element, {
    required bool inNote,
    required bool inTable,
    bool allowParagraphPictures = false,
    String? containingListStyle,
  }) {
    if (paragraphs.length + _generatedParagraphs >= limits.maxParagraphs) {
      throw const OdfZoteroLimitException('paragraphs');
    }
    _attributes(element, {
      odfTextNamespace: {'style-name', 'outline-level'},
      _xml: {'id'},
      _loext: {'marker-style-name'},
    });
    final styleName = _attr(element, 'style-name', odfTextNamespace);
    final markerName = _attr(element, 'marker-style-name', _loext);
    if (markerName != null && markerName.trim().isEmpty) _unsupported(element);
    final properties = styles.paragraphProperties(
      styleName,
      containingListStyle: containingListStyle,
      markerStyleName: markerName,
    );
    if (element.localName == 'h') {
      styles.validateHeadingConfiguration();
      final level = int.tryParse(
        _attr(element, 'outline-level', odfTextNamespace) ?? '1',
      );
      if (level == null || level < 1 || level > 9) _unsupported(element);
      properties.headingLevel = level;
    }
    final runProperties = styles.paragraphRunProperties(styleName);
    final paragraph = WmlParagraph(properties: properties);
    paragraphs[paths[element]!] = paragraph;
    final buffer = _RichText(paragraph, textBudget, runBudget);
    _inlines(
      element,
      buffer,
      runProperties,
      null,
      inNote: inNote,
      inTable: inTable,
      allowParagraphPictures: allowParagraphPictures,
    );
    buffer.finish();
    styles.validateParagraphContent(styleName, paragraph);
    if (styles.paragraphPageBreakAfter(styleName)) {
      if (inNote || inTable) _unsupported(element);
      paragraph.inlines.add(WmlBreak(WmlBreakType.page));
    }
    return paragraph;
  }

  void _inlines(
    XmlElement parent,
    _RichText buffer,
    WmlRunProps properties,
    WmlHyperlink? hyperlink, {
    required bool inNote,
    required bool inTable,
    bool allowParagraphPictures = false,
  }) {
    for (final node in parent.children) {
      if (node is XmlText || node is XmlCdata) {
        buffer.literal(
          node is XmlText ? node.text : (node as XmlCdata).text,
          properties,
          hyperlink,
        );
        continue;
      }
      if (node is! XmlElement) continue;
      if (_is(node, odfDrawingNamespace, 'frame')) {
        final anchor = _attr(node, 'anchor-type', odfTextNamespace);
        final chart = images.readChart(node);
        // Charts stand in the text, whatever they are anchored to.
        final floating =
            chart == null && (anchor == 'paragraph' || anchor == 'char');
        if (floating && !allowParagraphPictures) _unsupported(node);
        final visual =
            chart ??
            images.read(node, floating: floating, inTableCell: inTable);
        if (chart == null) {
          _recordImagePaths(node);
        } else {
          _drawingPaths.add(paths[node]!);
          for (final child in node.childElements) {
            _drawingPaths.add(paths[child]!);
          }
          if (!_inCoveredCell) drawingOrders.add(sourceOrder[paths[node]!]!);
        }
        if (floating) {
          if (inTable && !visual.canAnchorInTableCell) _unsupported(node);
          _recordFrameOrder(node);
          buffer.anchoredPicture(WmlVisual(visual: visual));
          continue;
        }
        buffer.picture(
          WmlRun(
            text: '\uFFFC',
            properties: properties is OdtReaderTextStyle
                ? properties.nativeProperties()
                : properties.copy(),
            hyperlink: hyperlink,
            inlineVisual: WmlVisual(visual: visual),
          ),
        );
        continue;
      }
      if (node.namespaceUri != odfTextNamespace) _unsupported(node);
      switch (node.localName) {
        case 'span':
          _attributes(node, {
            odfTextNamespace: {'style-name'},
          });
          final resolved = styles.runProperties(
            _attr(node, 'style-name', odfTextNamespace),
            inherited: properties,
          );
          _inlines(
            node,
            buffer,
            resolved,
            hyperlink,
            inNote: inNote,
            inTable: inTable,
          );
        case 'a':
          if (hyperlink != null) _unsupported(node);
          _attributes(node, {
            _xlink: {'href', 'type'},
            odfTextNamespace: {'style-name', 'visited-style-name'},
          });
          final target = _attr(node, 'href', _xlink);
          final type = _attr(node, 'type', _xlink);
          if (target == null ||
              target.isEmpty ||
              (type != null && type != 'simple')) {
            _unsupported(node);
          }
          final uri = Uri.tryParse(target);
          if (uri == null ||
              !{'https', 'http', 'mailto', 'zotero'}.contains(uri.scheme) ||
              ((uri.scheme == 'http' || uri.scheme == 'https') &&
                  uri.host.isEmpty)) {
            throw UnsupportedError(
              'Native ODT import requires an absolute web, mail or Zotero hyperlink.',
            );
          }
          final link = WmlHyperlink(url: target);
          final styleName = _attr(node, 'style-name', odfTextNamespace);
          final visited = _attr(node, 'visited-style-name', odfTextNamespace);
          final resolved = styles.runProperties(
            styleName,
            inherited: properties,
          );
          if (visited != null && visited.isNotEmpty && visited != styleName) {
            if (OdtReaderImages.isImageOnlyLink(node)) {
              // No authored glyphs use this state. Writer can reference an
              // undefined built-in visited style for a picture-only link.
              // Validate supplied definitions without inventing missing ones.
              if (styles.hasTextStyle(visited)) {
                styles
                    .runProperties(visited, inherited: properties)
                    .validateEffective();
              }
            } else {
              final visitedProperties = styles.runProperties(
                visited,
                inherited: properties,
              );
              if (!resolved.hasSameResolvedFormattingAs(visitedProperties)) {
                throw UnsupportedError(
                  'ODT hyperlink visited and unvisited text formatting differ.',
                );
              }
            }
          }
          _inlines(
            node,
            buffer,
            resolved,
            link,
            inNote: inNote,
            inTable: inTable,
          );
        case 'table-formula':
          if (!inTable || hyperlink != null || _inCoveredCell) {
            _unsupported(node);
          }
          _attributes(node, {
            odfTextNamespace: {'formula'},
            _style: {'data-style-name'},
          });
          styles.validateGeneralNumberStyle(
            _attr(node, 'data-style-name', _style),
          );
          if (node.children.any((child) => child is XmlElement)) {
            _unsupported(node);
          }
          buffer.formula(
            _tableFormula(node, odfTextNamespace),
            node.text,
            properties,
          );
        case 's':
          _attributes(node, {
            odfTextNamespace: {'c'},
          });
          _empty(node);
          final count = int.tryParse(_attr(node, 'c', odfTextNamespace) ?? '1');
          if (count == null || count < 0 || count > textBudget.remaining) {
            throw const OdfZoteroLimitException('decoded text');
          }
          buffer.spaces(count, properties, hyperlink);
        case 'tab':
        case 'line-break':
          _attributes(node, {});
          _empty(node);
          buffer.explicit(
            node.localName == 'tab' ? '\t' : '\n',
            properties,
            hyperlink,
          );
        case 'soft-page-break':
          _attributes(node, {});
          _empty(node);
        case 'reference-mark-start':
        case 'reference-mark-end':
          if (_inCoveredCell) _unsupported(node);
          _attributes(node, {
            odfTextNamespace: {'name'},
          });
          _empty(node);
          if (!_nativeMarks.contains(_attr(node, 'name', odfTextNamespace))) {
            _unsupported(node);
          }
          final anchor = _RichAnchor(buffer.length);
          markOffsets[paths[node]!] = anchor;
          buffer.anchor(anchor);
        case 'note':
          if (inNote || hyperlink != null || _inCoveredCell) _unsupported(node);
          buffer.inline(_note(node, properties));
        default:
          _unsupported(node);
      }
    }
  }

  WmlRun _note(XmlElement element, WmlRunProps properties) {
    _structuralText(element);
    noteOrders.add(sourceOrder[paths[element]!]!);
    _attributes(element, {
      odfTextNamespace: {'id', 'note-class'},
    });
    final sourceId = _attr(element, 'id', odfTextNamespace);
    if (sourceId != null && !_noteIds.add(sourceId)) {
      throw const FormatException('Duplicate ODT note identity.');
    }
    final kind = _attr(element, 'note-class', odfTextNamespace) ?? 'footnote';
    if (kind != 'footnote' && kind != 'endnote') _unsupported(element);
    final configuration = _noteConfigurations.putIfAbsent(
      kind == 'endnote',
      () => styles.validateNoteConfiguration(
        kind == 'endnote',
        libreOfficeNoteOffsets: libreOfficeNoteOffsets,
        crispOfficeNoteOffsets: crispOfficeNoteOffsets,
      ),
    );
    final children = element.childElements.toList();
    if (children.length != 2 ||
        !_is(children[0], odfTextNamespace, 'note-citation') ||
        !_is(children[1], odfTextNamespace, 'note-body')) {
      _unsupported(element);
    }
    _attributes(children[0], {
      odfTextNamespace: {'label'},
    });
    _attributes(children[1], {});
    if (children[0].childElements.isNotEmpty) _unsupported(children[0]);
    final notes = kind == 'endnote' ? document.endnotes : document.footnotes;
    if (notes.length >= 10000) throw const OdfZoteroLimitException('notes');
    final id = notes.length + 1;
    final rawLabel = children[0].text;
    final label = configuration.verifyCachedOrdinal
        ? rawLabel
        : rawLabel.trim();
    final expectedLabel = configuration.labelFor(id);
    final fixedLabel = _attr(children[0], 'label', odfTextNamespace);
    if (expectedLabel == null ||
        (fixedLabel != null &&
            (fixedLabel != expectedLabel || rawLabel != fixedLabel)) ||
        ((configuration.verifyCachedOrdinal || label.isNotEmpty) &&
            label != expectedLabel)) {
      throw UnsupportedError('Custom ODT note numbering is not supported.');
    }
    final blocks = _blocks(children[1], inNote: true);
    if (blocks.isEmpty || blocks.first is! WmlParagraph) {
      _unsupported(children[1]);
    }
    final first = blocks.first as WmlParagraph;
    first.inlines.insert(
      0,
      WmlNoteMarker(
        endnote: kind == 'endnote',
        properties: WmlRunProps(vertAlign: WmlVertAlign.superscript),
      ),
    );
    notes.add(
      WmlNote(
        id: id,
        endnote: kind == 'endnote',
        addReference: false,
        addReferenceSpace: false,
        blocks: blocks,
      ),
    );
    final reference = WmlRun(
      properties:
          (properties is OdtReaderTextStyle
                ? properties.nativeProperties()
                : properties.copy())
            ..vertAlign = WmlVertAlign.superscript,
      noteRefId: id,
      noteRefEndnote: kind == 'endnote',
    );
    noteRunOrders[reference] = sourceOrder[paths[element]!]!;
    return reference;
  }

  WmlTable _table(
    XmlElement element, {
    required bool inNote,
    required int depth,
  }) {
    _structuralText(element);
    if (depth > 8 || ++_tableCount > 64) {
      throw const OdfZoteroLimitException('tables');
    }
    _attributes(element, {
      odfTableNamespace: {'name', 'style-name'},
    });
    final table = WmlTable(
      properties: WmlTableProps(borders: false, cellMargin: 0),
    );
    double? tableWidth;
    var fillWidth = false;
    String? borderModel;
    var collapseUnspacedRows = false;
    final explicitWidths = <bool>[];
    final relativeWidths = <double?>[];
    final tableStyle = _attr(element, 'style-name', odfTableNamespace);
    for (final style in styles.styleChain('table', tableStyle)) {
      for (final props in style.childElements) {
        if (!_is(props, _style, 'table-properties')) _unsupported(props);
        _attributes(props, {
          odfTableNamespace: {'align', 'border-model'},
          _fo: {'margin-left', 'margin-right'},
          _style: {
            'width',
            'rel-width',
            'writing-mode',
            'may-break-between-rows',
          },
          odtCrispTableNamespace: {
            odtCellSpacingTwips,
            odtCollapseUnspacedRows,
            odtContentAutoFit,
            odtLeadingIndent,
          },
        });
        _empty(props);
        final model = _attr(props, 'border-model', odfTableNamespace);
        if (model != null && model != 'separating' && model != 'collapsing') {
          _unsupported(props);
        }
        borderModel = model ?? borderModel;
        if (_attr(props, 'may-break-between-rows', _style) case final split?) {
          if (!const {'true', 'false', '1', '0'}.contains(split)) {
            _unsupported(props);
          }
          table.properties.keepTogether = split == 'false' || split == '0';
        }
        if (_tableCellSpacing(props) case final spacing?) {
          table.properties.cellSpacingTwips = spacing;
        }
        if (_attr(props, odtCollapseUnspacedRows, odtCrispTableNamespace)
            case final collapse?) {
          if (collapse != 'true' && collapse != 'false') _unsupported(props);
          collapseUnspacedRows = collapse == 'true';
        }
        if (_attr(props, odtContentAutoFit, odtCrispTableNamespace)
            case final fit?) {
          if (fit != 'true' && fit != 'false') _unsupported(props);
          table.properties.contentAutoFit = fit == 'true';
        }
        if (_attr(props, odtLeadingIndent, odtCrispTableNamespace)
            case final indent?) {
          table.properties.leadingIndent = _length(indent, allowNegative: true);
        }
        if (_attr(props, 'writing-mode', _style) case final mode?) {
          switch (mode) {
            case 'lr':
            case 'lr-tb':
              table.properties.rightToLeft = false;
            case 'rl':
            case 'rl-tb':
              table.properties.rightToLeft = true;
            default:
              _unsupported(props);
          }
        }
        final width = _attr(props, 'width', _style);
        if (width != null) tableWidth = _length(width);
        if (_attr(props, 'rel-width', _style) case final relative?) {
          final raw = relative.trim();
          final percent = raw.endsWith('%')
              ? double.tryParse(raw.substring(0, raw.length - 1))
              : null;
          if (percent == null ||
              !percent.isFinite ||
              percent <= 0 ||
              percent > 100) {
            _unsupported(props);
          }
          table.properties.preferredWidthPercent = percent;
        }
        final align = _attr(props, 'align', odfTableNamespace);
        if (align != null) {
          fillWidth = align == 'margins';
          table.properties.alignment = switch (align) {
            'left' || 'margins' => WmlJustification.left,
            'center' => WmlJustification.center,
            'right' => WmlJustification.right,
            _ => throw UnsupportedError('Unsupported ODT table alignment.'),
          };
        }
        for (final name in ['margin-left', 'margin-right']) {
          final margin = _attr(props, name, _fo);
          if (margin != null && _length(margin) != 0) _unsupported(props);
        }
      }
    }
    if (collapseUnspacedRows && borderModel != 'separating') {
      _unsupported(element);
    }
    table.properties.separateCellBorders =
        borderModel == 'separating' && !collapseUnspacedRows;
    final sourceRows =
        <
          ({
            XmlElement source,
            List<XmlElement> cells,
            bool header,
            int gridBefore,
            int gridAfter,
          })
        >[];
    final columnCellStyles = <String?>[];
    void addRow(XmlElement row, {required bool header}) {
      if (_is(row, odfTextNamespace, 'soft-page-break')) {
        _attributes(row, {});
        _empty(row);
        return;
      }
      if (!_is(row, odfTableNamespace, 'table-row')) _unsupported(row);
      _structuralText(row);
      if (sourceRows.length >= 256) {
        throw const OdfZoteroLimitException('table rows');
      }
      _attributes(row, {
        odfTableNamespace: {'style-name', 'default-cell-style-name'},
        odtCrispTableNamespace: {odtGridBefore, odtGridAfter},
      });
      final before = _tableOmissionCount(row, odtGridBefore);
      final after = _tableOmissionCount(row, odtGridAfter);
      final children = row.childElements.toList();
      final first = before > 0 ? 1 : 0;
      final end = children.length - (after > 0 ? 1 : 0);
      if (first >= end) _unsupported(row);
      if (before > 0) _validateOmittedSlots(children.first, before);
      if (after > 0) _validateOmittedSlots(children.last, after);
      final cells = <XmlElement>[];
      for (var index = first; index < end; index++) {
        final cell = children[index];
        final count = _is(cell, odfTableNamespace, 'covered-table-cell')
            ? _tableSpan(cell, 'number-columns-repeated', 32)
            : 1;
        if (before + cells.length + after + count > 32) {
          throw const OdfZoteroLimitException('table cells');
        }
        for (var index = 0; index < count; index++) {
          cells.add(cell);
        }
      }
      if (cells.isEmpty) _unsupported(row);
      sourceRows.add((
        source: row,
        cells: cells,
        header: header,
        gridBefore: before,
        gridAfter: after,
      ));
    }

    for (final child in element.childElements) {
      if (_is(child, odfTableNamespace, 'table-column') && sourceRows.isEmpty) {
        _attributes(child, {
          odfTableNamespace: {
            'style-name',
            'number-columns-repeated',
            'default-cell-style-name',
          },
        });
        _empty(child);
        final count = int.tryParse(
          _attr(child, 'number-columns-repeated', odfTableNamespace) ?? '1',
        );
        if (count == null || count < 1 || table.grid.length + count > 32) {
          throw const OdfZoteroLimitException('table columns');
        }
        var width = 120.0;
        var explicitWidth = false;
        double? relativeWidth;
        for (final style in styles.styleChain(
          'table-column',
          _attr(child, 'style-name', odfTableNamespace),
        )) {
          for (final props in style.childElements) {
            if (!_is(props, _style, 'table-column-properties')) {
              _unsupported(props);
            }
            _attributes(props, {
              _style: {'column-width', 'rel-column-width'},
            });
            _empty(props);
            final value = _attr(props, 'column-width', _style);
            if (value != null) {
              width = _length(value);
              explicitWidth = true;
            }
            if (_attr(props, 'rel-column-width', _style) case final relative?) {
              final value = relative.trim();
              final magnitude = RegExp(r'^([0-9]+)\*$').firstMatch(value)?[1];
              relativeWidth = magnitude == null
                  ? null
                  : double.tryParse(magnitude);
              if (relativeWidth == null ||
                  !relativeWidth.isFinite ||
                  relativeWidth <= 0) {
                _unsupported(props);
              }
            }
          }
        }
        if (width <= 0 || width > 4000) _unsupported(child);
        table.grid.addAll(List<double>.filled(count, width));
        columnCellStyles.addAll(
          List<String?>.filled(
            count,
            _attr(child, 'default-cell-style-name', odfTableNamespace),
          ),
        );
        explicitWidths.addAll(List<bool>.filled(count, explicitWidth));
        relativeWidths.addAll(List<double?>.filled(count, relativeWidth));
      } else if (_is(child, odfTableNamespace, 'table-header-rows') &&
          sourceRows.isEmpty) {
        _structuralText(child);
        _attributes(child, {});
        if (child.childElements.isEmpty) _unsupported(child);
        for (final row in child.childElements) {
          addRow(row, header: true);
        }
      } else if (_is(child, odfTableNamespace, 'table-row') ||
          _is(child, odfTextNamespace, 'soft-page-break')) {
        addRow(child, header: false);
      } else {
        _unsupported(child);
      }
    }
    if (sourceRows.isEmpty) _unsupported(element);
    if (table.grid.isEmpty) {
      final first = sourceRows.first;
      final columns = first.gridBefore + first.cells.length + first.gridAfter;
      table.grid.addAll(List<double>.filled(columns, 120));
      explicitWidths.addAll(List<bool>.filled(columns, false));
      columnCellStyles.addAll(List<String?>.filled(columns, null));
    }
    final columns = table.grid.length;
    final coverage = [
      for (final _ in sourceRows) List<_OdtTableCell?>.filled(columns, null),
    ];
    final owners = <_OdtTableCell>[];
    final coveredStyles = <(int, int), (_OdtTableCell, _OdtCellStyle)>{};
    // ODF 1.3 section 9.1.5 requires an explicit covered cell at every
    // occupied position. Validate this source grid before parsing rich content
    // or creating native continuation cells. A populated leading covered
    // slot in a later row maps to that row's native vertical continuation.
    // Other covered slots have no independent storage location in Word.
    for (var rowIndex = 0; rowIndex < sourceRows.length; rowIndex++) {
      final sourceRow = sourceRows[rowIndex];
      final rowCellStyle = _attr(
        sourceRow.source,
        'default-cell-style-name',
        odfTableNamespace,
      );
      final rowEnd = columns - sourceRow.gridAfter;
      if (sourceRow.gridBefore + sourceRow.cells.length != rowEnd) {
        _unsupported(sourceRow.source);
      }
      for (var column = sourceRow.gridBefore; column < rowEnd; column++) {
        final sourceCell = sourceRow.cells[column - sourceRow.gridBefore];
        final styleName =
            _attr(sourceCell, 'style-name', odfTableNamespace) ??
            rowCellStyle ??
            columnCellStyles[column];
        final origin = coverage[rowIndex][column];
        if (_is(sourceCell, odfTableNamespace, 'covered-table-cell')) {
          if (origin == null) _unsupported(sourceCell);
          _attributes(sourceCell, {
            odfTableNamespace: {'style-name', 'number-columns-repeated'},
            odfOfficeNamespace: {'value-type'},
          });
          _validateCoveredCell(
            sourceCell,
            hasContinuation: rowIndex > origin.row && column == origin.column,
          );
          final style = _tableCellStyle(sourceCell, styleName);
          // An empty style contributes no appearance. An explicit effective
          // background must agree with the one retained by the merged owner;
          // do not discard a distinct covered-cell override, even transparent.
          if (style.hasFill && style.fill != origin.fill) {
            _unsupported(sourceCell);
          }
          coveredStyles[(rowIndex, column)] = (origin, style);
          continue;
        }
        if (!_is(sourceCell, odfTableNamespace, 'table-cell') ||
            origin != null) {
          _unsupported(sourceCell);
        }
        _attributes(sourceCell, {
          odfTableNamespace: {
            'style-name',
            'number-columns-spanned',
            'number-rows-spanned',
            'formula',
          },
          odfOfficeNamespace: {'value-type', 'value', 'currency'},
        });
        final valueType = _attr(sourceCell, 'value-type', odfOfficeNamespace);
        final rawValue = _attr(sourceCell, 'value', odfOfficeNamespace);
        final number = double.tryParse(rawValue ?? '');
        final formula = _attr(sourceCell, 'formula', odfTableNamespace);
        final numeric = _tableNumericTypes.contains(valueType);
        if (_inCoveredCell && formula != null) {
          _unsupported(sourceCell);
        }
        final currency = _attr(sourceCell, 'currency', odfOfficeNamespace);
        if ((numeric
                ? number == null || !number.isFinite
                : (valueType != null && valueType != 'string') ||
                      rawValue != null) ||
            (formula != null && !numeric) ||
            (numeric && valueType != 'float' && formula == null) ||
            (currency != null && valueType != 'currency')) {
          _unsupported(sourceCell);
        }
        final columnSpan = _tableSpan(sourceCell, 'number-columns-spanned', 32);
        final rowSpan = _tableSpan(sourceCell, 'number-rows-spanned', 256);
        if (column + columnSpan > columns ||
            rowIndex + rowSpan > sourceRows.length) {
          _unsupported(sourceCell);
        }
        // Reserve every native owner/continuation before descending into
        // nested tables. The shared bound includes all tables and generated
        // cells in the complete document, rather than restarting per table.
        _cellCount += rowSpan;
        if (_cellCount > 4096) {
          throw const OdfZoteroLimitException('table cells');
        }
        final cellStyle = _tableCellStyle(sourceCell, styleName);
        if (numeric &&
            valueType != 'float' &&
            cellStyle.numberStyle?.matchesValueMetadata(valueType, currency) !=
                true) {
          _unsupported(sourceCell);
        }
        final cell = _OdtTableCell(
          source: sourceCell,
          row: rowIndex,
          column: column,
          columnSpan: columnSpan,
          rowSpan: rowSpan,
          fill: cellStyle.fill,
          style: cellStyle,
        );
        owners.add(cell);
        for (var row = rowIndex; row < rowIndex + rowSpan; row++) {
          final coveredRow = sourceRows[row];
          if (column < coveredRow.gridBefore ||
              column + columnSpan > columns - coveredRow.gridAfter) {
            _unsupported(sourceCell);
          }
          for (var col = column; col < column + columnSpan; col++) {
            if (coverage[row][col] != null) _unsupported(sourceCell);
            coverage[row][col] = cell;
          }
        }
      }
    }
    if (relativeWidths.isNotEmpty &&
        relativeWidths.every((width) => width != null)) {
      final weights = relativeWidths.cast<double>();
      final largest = weights.reduce(math.max);
      final total = weights.fold(0.0, (sum, value) => sum + value / largest);
      final width = tableWidth ?? WordTable.gridWidth(table);
      for (final (index, weight) in weights.indexed) {
        table.grid[index] = width * (weight / largest) / total;
      }
    } else if (tableWidth != null) {
      var fixed = 0.0;
      var unspecified = 0;
      for (var column = 0; column < table.grid.length; column++) {
        if (explicitWidths[column]) {
          fixed += table.grid[column];
        } else {
          unspecified++;
        }
      }
      if (unspecified == 0 && (fixed - tableWidth).abs() > 0.02) {
        throw const FormatException('ODT table and column widths disagree.');
      }
      if (unspecified > 0) {
        final remaining = tableWidth - fixed;
        if (remaining <= 0) _unsupported(element);
        for (var column = 0; column < table.grid.length; column++) {
          if (!explicitWidths[column]) {
            table.grid[column] = remaining / unspecified;
          }
        }
      }
    }
    if (table.grid.any((width) => width <= 0 || !width.isFinite) ||
        table.grid.fold<double>(0, (sum, width) => sum + width) > 4000) {
      _unsupported(element);
    }
    if (tableWidth != null &&
        !fillWidth &&
        table.properties.preferredWidthPercent == null) {
      table.properties.fixedLayout = !table.properties.contentAutoFit;
    }
    OdtTableBorder? border;
    var mixedBorders = false;
    void includeStroke(OdtTableBorder? side) {
      if (side == null) return;
      border ??= side;
      mixedBorders |= border != side;
    }

    for (final owner in owners) {
      for (final side in owner.style.borders) {
        includeStroke(side);
      }
    }
    final commonPadding = owners.firstOrNull?.style.padding.first ?? 0;
    var uniformPadding = true;
    for (final owner in owners) {
      for (final margin in owner.style.padding) {
        if (margin * 20 > 32767) {
          throw UnsupportedError(
            'ODT cell padding exceeds native Word margins.',
          );
        }
        uniformPadding &= (margin - commonPadding).abs() <= 0.000001;
      }
    }
    final coveredBorders = <(int, int), Map<int, OdtTableBorder?>>{};
    final partitionCandidates = <(int, int, int), _OdtTableCell>{};
    final rtl = table.properties.rightToLeft;
    for (final MapEntry(key: at, value: (owner, style))
        in coveredStyles.entries) {
      for (final (side, edge) in OdtTableBorder.edges.indexed) {
        if (style.hasPadding[side] &&
            (style.padding[side] - owner.style.padding[side]).abs() >
                0.000001) {
          throw UnsupportedError(
            'ODT covered-cell padding differs from its merged owner.',
          );
        }
        if (style.hasBorders[side] &&
            style.borders[side] != owner.style.borders[side]) {
          final leading = rtl ? WmlCellEdge.right : WmlCellEdge.left;
          final trailing = rtl ? WmlCellEdge.left : WmlCellEdge.right;
          final opening = at.$1 == owner.row;
          final terminal = at.$1 == owner.row + owner.rowSpan - 1;
          final partition =
              (edge == WmlCellEdge.top && opening) ||
              (edge == WmlCellEdge.bottom && terminal);
          if ((!partition &&
                  (opening ||
                      !OdtTableBorder.canOverrideCoveredEdge(
                        edge,
                        terminal: terminal,
                      ))) ||
              (edge == leading && at.$2 != owner.column) ||
              (edge == trailing &&
                  at.$2 != owner.column + owner.columnSpan - 1)) {
            throw UnsupportedError(
              'ODT covered-cell border has no native continuation edge.',
            );
          }
          final stroke = style.borders[side];
          final position = (at.$1, owner.column);
          coveredBorders.putIfAbsent(position, () => {})[side] = stroke;
          if (partition) {
            partitionCandidates[(at.$1, owner.column, side)] = owner;
          }
          includeStroke(stroke);
        }
      }
    }
    final edgeSections = <(int, int, int), List<WordTableBorderSection>>{};
    for (final MapEntry(key: (row, column, side), value: owner)
        in partitionCandidates.entries) {
      final strokes = [
        for (var offset = 0; offset < owner.columnSpan; offset++)
          switch (coveredStyles[(row, column + offset)]?.$2) {
            final style? when style.hasBorders[side] => style.borders[side],
            _ => owner.style.borders[side],
          },
      ];
      coveredBorders[(row, column)]![side] = strokes.first;
      if (strokes.every((stroke) => stroke == strokes.first)) continue;
      final sections = <WordTableBorderSection>[];
      var start = 0;
      for (var end = 1; end <= strokes.length; end++) {
        if (end < strokes.length && strokes[end] == strokes[start]) continue;
        sections.add((
          start: start,
          end: end,
          border: strokes[start]?.native ?? const WmlCellBorder(style: 'none'),
        ));
        start = end;
      }
      edgeSections[(row, column, side)] = List.unmodifiable(sections);
    }
    if (border != null && borderModel == null) {
      throw UnsupportedError(
        'Visible ODT borders need an explicit border model.',
      );
    }
    final commonStroke = border;
    table.properties
      ..cellMargin = uniformPadding ? commonPadding : 0
      ..borders = commonStroke != null && !mixedBorders;
    if (commonStroke != null && !mixedBorders) {
      table.properties
        ..borderColor = commonStroke.color
        ..borderWidth = commonStroke.width
        ..borderStyle = commonStroke.nativePattern;
    }
    final formulas = <(int, int)>[];
    for (var rowIndex = 0; rowIndex < sourceRows.length; rowIndex++) {
      final source = sourceRows[rowIndex];
      final row = _tableRow(source.source)
        ..repeatHeader = source.header
        ..gridBefore = source.gridBefore
        ..gridAfter = source.gridAfter;
      var column = source.gridBefore;
      while (column < columns - source.gridAfter) {
        final owner = coverage[rowIndex][column]!;
        final blocks = owner.row == rowIndex
            ? _blocks(owner.source, inNote: inNote, tableDepth: depth)
            : _coveredCellBlocks(
                source.cells[column - source.gridBefore],
                inNote: inNote,
                tableDepth: depth,
              );
        if (blocks.isEmpty || blocks.last is! WmlParagraph) {
          if (paragraphs.length + ++_generatedParagraphs >
              limits.maxParagraphs) {
            throw const OdfZoteroLimitException('native paragraphs');
          }
          blocks.add(WmlParagraph());
        }
        final paragraph = blocks.singleOrNull;
        final run = paragraph is WmlParagraph
            ? paragraph.inlines.singleOrNull
            : null;
        if (owner.row == rowIndex &&
            _tableNumericTypes.contains(
              _attr(owner.source, 'value-type', odfOfficeNamespace),
            )) {
          final cache = double.parse(
            _attr(owner.source, 'value', odfOfficeNamespace)!,
          );
          final numberStyle = owner.style.numberStyle;
          if (run is! WmlRun ||
              run.fieldInstruction != null ||
              run.hyperlink != null ||
              run.inlineVisual != null ||
              run.noteRefId != null ||
              (numberStyle == null && double.tryParse(run.text) != cache)) {
            _unsupported(owner.source);
          }
          if (_attr(owner.source, 'formula', odfTableNamespace) != null) {
            final code = _tableFormula(owner.source, odfTableNamespace);
            run.fieldInstruction = numberStyle == null
                ? code
                : WordTableOdtFormulas.importFormattedCode(
                    code,
                    numberStyle,
                    cache,
                    run.text,
                  );
            if (run.fieldInstruction == null) _unsupported(owner.source);
            formulas.add((rowIndex, row.cells.length));
          }
        } else if (blocks.whereType<WmlParagraph>().any(
          (paragraph) => paragraph.inlines.whereType<WmlRun>().any(
            (run) => run.fieldInstruction != null,
          ),
        )) {
          if (run is! WmlRun || run.fieldInstruction == null) {
            _unsupported(owner.source);
          }
          formulas.add((rowIndex, row.cells.length));
        }
        var width = 0.0;
        for (var offset = 0; offset < owner.columnSpan; offset++) {
          width += table.grid[column + offset];
        }
        final [top, right, bottom, left] = owner.style.padding;
        if (left + right >= width) {
          throw UnsupportedError(
            'ODT cell padding consumes its content width.',
          );
        }
        final overrides = coveredBorders[(rowIndex, column)];
        final strokes = [
          for (var side = 0; side < 4; side++)
            overrides?.containsKey(side) == true
                ? overrides![side]
                : owner.style.borders[side],
        ];
        final flags = [
          for (var side = 0; side < 4; side++)
            strokes[side] != null
                ? true
                : table.properties.borders ||
                      owner.style.hasBorders[side] ||
                      overrides?.containsKey(side) == true
                ? false
                : null,
        ];
        row.cells.add(
          WmlTableCell(
            blocks: blocks,
            gridSpan: owner.columnSpan,
            vMerge: owner.rowSpan == 1
                ? WmlVMerge.none
                : owner.row == rowIndex
                ? WmlVMerge.restart
                : WmlVMerge.cont,
            fillColor: owner.fill,
            verticalAlignment: owner.style.verticalAlignment,
            padding: uniformPadding
                ? null
                : (left: left, top: top, right: right, bottom: bottom),
            borderTop: flags[0],
            borderRight: flags[1],
            borderBottom: flags[2],
            borderLeft: flags[3],
            borders: {
              for (final (index, edge) in OdtTableBorder.edges.indexed)
                if (mixedBorders && strokes[index] != null)
                  edge: strokes[index]!.native
                else if (flags[index] == false)
                  edge: const WmlCellBorder(style: 'none'),
            },
            topBorderSections: edgeSections[(rowIndex, column, 0)] ?? const [],
            bottomBorderSections:
                edgeSections[(rowIndex, column, 2)] ?? const [],
            width: width,
          ),
        );
        column += owner.columnSpan;
      }
      table.rows.add(row);
    }
    if (!WordTableOdtFormulas.resolveImportedFields(table, formulas)) {
      _unsupported(element);
    }
    return table;
  }

  int _tableOmissionCount(XmlElement row, String name) {
    final raw = _attr(row, name, odtCrispTableNamespace);
    if (raw == null) return 0;
    final value = int.tryParse(raw);
    if (value == null || value < 1 || value >= 32 || '$value' != raw) {
      _unsupported(row);
    }
    return value;
  }

  // The writer uses an empty cell solely to occupy omitted ODF grid slots.
  // Validate the entire placeholder so an extension cannot hide real content.
  void _validateOmittedSlots(XmlElement cell, int count) {
    if (!_is(cell, odfTableNamespace, 'table-cell') ||
        _tableSpan(cell, 'number-columns-repeated', 32) != count) {
      _unsupported(cell);
    }
    _attributes(cell, {
      odfTableNamespace: {'number-columns-repeated'},
    });
    final children = cell.childElements.toList();
    if (children.length != 1 || !_is(children.single, odfTextNamespace, 'p')) {
      _unsupported(cell);
    }
    final paragraph = children.single;
    _attributes(paragraph, {});
    if (paragraph.children.isNotEmpty ||
        cell.children.any(
          (node) =>
              node != paragraph &&
              (node is XmlText || node is XmlCdata) &&
              !(node is XmlText ? node.text : (node as XmlCdata).text).codeUnits
                  .every(_whitespace),
        )) {
      _unsupported(cell);
    }
  }

  int? _tableCellSpacing(XmlElement props) {
    final raw = _attr(props, odtCellSpacingTwips, odtCrispTableNamespace);
    if (raw == null) return null;
    final value = RegExp(r'^\d+$').hasMatch(raw) ? int.tryParse(raw) : null;
    if (value == null || value > 32767) _unsupported(props);
    return value;
  }

  WmlTableRow _tableRow(XmlElement element) {
    final row = WmlTableRow();
    for (final style in styles.styleChain(
      'table-row',
      _attr(element, 'style-name', odfTableNamespace),
    )) {
      for (final props in style.childElements) {
        if (!_is(props, _style, 'table-row-properties')) _unsupported(props);
        _attributes(props, {
          _style: {'min-row-height', 'row-height'},
          _fo: {'keep-together'},
          odtCrispTableNamespace: {odtCellSpacingTwips},
        });
        _empty(props);
        if (_tableCellSpacing(props) case final spacing?) {
          row.cellSpacingTwips = spacing;
        }
        final exact = _attr(props, 'row-height', _style);
        final height = exact ?? _attr(props, 'min-row-height', _style);
        if (height != null) {
          row.height = _length(height);
          row.heightIsExact = exact != null && row.height! > 0;
        }
        final keep = _attr(props, 'keep-together', _fo);
        if (keep != null && keep != 'auto' && keep != 'always') {
          _unsupported(props);
        }
        if (keep != null) row.cantSplit = keep == 'always';
      }
    }
    return row;
  }

  _OdtCellStyle _tableCellStyle(XmlElement element, String? styleName) {
    String? fill;
    WmlCellVerticalAlignment? verticalAlignment;
    OdtFormulaNumberStyle? formulaStyle;
    var hasFill = false;
    final hasPadding = List<bool>.filled(4, false);
    final padding = List<double>.filled(4, 0);
    final hasBorders = List<bool>.filled(4, false);
    final borderValues = List<String?>.filled(4, null);
    final lineWidths = List<String?>.filled(4, null);
    for (final style in styles.styleChain('table-cell', styleName)) {
      final numberStyle = _attr(style, 'data-style-name', _style);
      // Writer also attaches the owner's number style to empty covered cells.
      // The covered cell's attributes and lack of content are checked first.
      if (numberStyle != null &&
          !_is(element, odfTableNamespace, 'covered-table-cell')) {
        if (!_tableNumericTypes.contains(
          _attr(element, 'value-type', odfOfficeNamespace),
        )) {
          _unsupported(element);
        }
        formulaStyle = styles.formulaNumberStyle(numberStyle);
        if (formulaStyle != null &&
            _attr(element, 'formula', odfTableNamespace) == null) {
          _unsupported(element);
        }
      }
      for (final props in style.childElements) {
        if (!_is(props, _style, 'table-cell-properties')) _unsupported(props);
        _attributes(props, {
          _style: {
            'vertical-align',
            'border-line-width',
            'border-line-width-top',
            'border-line-width-right',
            'border-line-width-bottom',
            'border-line-width-left',
          },
          _fo: {
            'background-color',
            'padding',
            'padding-top',
            'padding-right',
            'padding-bottom',
            'padding-left',
            'border',
            'border-top',
            'border-right',
            'border-bottom',
            'border-left',
          },
        });
        _structuralText(props);
        final children = props.childElements;
        if (children.isNotEmpty) {
          // LibreOffice emits an empty reset next to a solid cell fill.
          // An image source or another property still requires full support.
          if (children.length != 1 ||
              !_is(children.single, _style, 'background-image')) {
            _unsupported(props);
          }
          _attributes(children.single, const {});
          _empty(children.single);
        }
        final alignment = _attr(props, 'vertical-align', _style);
        if (alignment != null) {
          verticalAlignment = switch (alignment) {
            'top' || 'auto' => WmlCellVerticalAlignment.top,
            'middle' => WmlCellVerticalAlignment.center,
            'bottom' => WmlCellVerticalAlignment.bottom,
            _ => throw UnsupportedError('Unsupported ODT cell alignment.'),
          };
        }
        const sides = ['top', 'right', 'bottom', 'left'];
        final commonBorder = _attr(props, 'border', _fo);
        if (commonBorder != null) {
          borderValues.fillRange(0, 4, commonBorder);
          hasBorders.fillRange(0, 4, true);
        }
        final commonLineWidths = _attr(props, 'border-line-width', _style);
        if (commonLineWidths != null) {
          lineWidths.fillRange(0, 4, commonLineWidths);
        }
        for (var side = 0; side < 4; side++) {
          final value = _attr(props, 'border-${sides[side]}', _fo);
          if (value != null) {
            borderValues[side] = value;
            hasBorders[side] = true;
          }
          final lines = _attr(
            props,
            'border-line-width-${sides[side]}',
            _style,
          );
          if (lines != null) lineWidths[side] = lines;
        }
        // Resolve shorthands within each inheritance layer. A child shorthand
        // resets inherited sides; individual values on the same layer then
        // override it regardless of XML attribute order (XSL 1.0, 5.2).
        final common = _attr(props, 'padding', _fo);
        if (common != null) {
          final length = _length(common);
          padding.fillRange(0, padding.length, length);
          hasPadding.fillRange(0, 4, true);
        }
        for (var side = 0; side < sides.length; side++) {
          final value = _attr(props, 'padding-${sides[side]}', _fo);
          if (value != null) {
            padding[side] = _length(value);
            hasPadding[side] = true;
          }
        }
        final value = _attr(props, 'background-color', _fo);
        if (value == null) continue;
        hasFill = true;
        if (value == 'transparent') {
          fill = null;
        } else {
          if (!RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(value)) {
            _unsupported(props);
          }
          fill = value.substring(1).toUpperCase();
        }
      }
    }
    return _OdtCellStyle(
      fill: fill,
      hasFill: hasFill,
      padding: padding,
      hasPadding: hasPadding,
      borders: [
        for (final (side, value) in borderValues.indexed)
          value == null ? null : _tableBorder(value, lineWidths[side]),
      ],
      hasBorders: hasBorders,
      numberStyle: formulaStyle,
      verticalAlignment: verticalAlignment,
    );
  }

  OdtTableBorder? _tableBorder(String value, String? lineWidths) {
    if (value == 'none') return null;
    final parts = value.split(RegExp(r'[ \t\r\n]+'));
    if (parts.length != 3 ||
        !OdtTableBorder.supportsPattern(parts[1]) ||
        !RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(parts[2])) {
      throw UnsupportedError('Unsupported visible ODT cell border.');
    }
    final pattern = parts[1];
    var width = _length(parts[0]);
    var doubleLine = WordTableDoubleBorder.equal;
    if (pattern == 'double' && lineWidths != null) {
      final lines = lineWidths
          .trim()
          .split(RegExp(r'\s+'))
          .map(_length)
          .toList();
      if (lines.length != 3 || lines.any((line) => line <= 0)) {
        throw UnsupportedError('Invalid ODT double border widths.');
      }
      final native = WordTableDoubleBorder.fromComponents((
        inner: lines[0],
        gap: lines[1],
        outer: lines[2],
      ), totalWidth: width);
      if (native == null) {
        throw UnsupportedError('Unsupported ODT double border widths.');
      }
      width = native.width;
      doubleLine = native.style;
    }
    return OdtTableBorder(
      width,
      parts[2].substring(1),
      pattern: pattern,
      doubleLine: doubleLine,
    );
  }

  int _tableSpan(XmlElement element, String name, int maximum) {
    final raw = _attr(element, name, odfTableNamespace);
    if (raw == null) return 1;
    // Positive-integer XML values may carry a plus sign, leading zeros and
    // XML whitespace. Validate the original value before String.trim can
    // remove non-XML Unicode spaces; hexadecimal syntax is not an ODF span.
    if (!RegExp(r'^[ \t\r\n]*\+?[0-9]+[ \t\r\n]*$').hasMatch(raw)) {
      _unsupported(element);
    }
    final value = int.tryParse(raw.trim());
    if (value == null || value < 1 || value > maximum) _unsupported(element);
    return value;
  }

  void _validateCoveredCell(
    XmlElement element, {
    required bool hasContinuation,
  }) {
    final valueType = _attr(element, 'value-type', odfOfficeNamespace);
    if ((valueType != null && (!hasContinuation || valueType != 'string')) ||
        (element.childElements.isNotEmpty &&
            (!hasContinuation ||
                _tableSpan(element, 'number-columns-repeated', 32) != 1))) {
      _unsupported(element);
    }
    for (final node in element.children) {
      final text = node is XmlText
          ? node.text
          : node is XmlCdata
          ? node.text
          : '';
      // XML indentation is inert. Other Unicode spaces and zero-width text
      // are authored content, even when String.trim would remove them.
      if (text.codeUnits.any((unit) => !_whitespace(unit))) {
        _unsupported(element);
      }
    }
  }

  List<WmlBlock> _coveredCellBlocks(
    XmlElement element, {
    required bool inNote,
    required int tableDepth,
  }) {
    if (element.childElements.isEmpty) return [];
    final previous = _inCoveredCell;
    _inCoveredCell = true;
    try {
      return _blocks(element, inNote: inNote, tableDepth: tableDepth);
    } finally {
      _inCoveredCell = previous;
    }
  }

  List<WmlBlock> _list(
    XmlElement element, {
    required bool inNote,
    required int tableDepth,
    required int depth,
    String? inheritedStyle,
    WmlOdtListItem? containingListItem,
  }) {
    _structuralText(element);
    if (depth >= 9 || ++_listCount > 1000) {
      throw const OdfZoteroLimitException('lists');
    }
    _attributes(element, {
      odfTextNamespace: {'style-name'},
      _xml: {'id'},
    });
    final name =
        _attr(element, 'style-name', odfTextNamespace) ?? inheritedStyle;
    final definition = styles.listStyle(name);
    if (definition == null) _unsupported(element);
    final levels = definition.childElements
        .where(
          (node) =>
              node.namespaceUri == odfTextNamespace &&
              _attr(node, 'level', odfTextNamespace) == '${depth + 1}',
        )
        .toList();
    if (levels.length != 1) _unsupported(definition);
    final level = levels.single;
    final numbered = level.localName == 'list-level-style-number';
    if (!numbered && level.localName != 'list-level-style-bullet') {
      _unsupported(level);
    }
    _attributes(level, {
      odfTextNamespace: {'level', 'start-value', 'bullet-char'},
      _style: {'num-format', 'num-prefix', 'num-suffix'},
      _loext: {'num-list-format'},
    });
    // Writer also emits a template for an ordinary single-level label.
    // Accept it only when it represents the same marker as the ODF attributes.
    final format = _attr(level, 'num-list-format', _loext);
    final placeholder = '%${depth + 1}%';
    if (format != null &&
        format != (numbered ? '$placeholder.' : placeholder)) {
      _unsupported(level);
    }
    final start = int.tryParse(
      _attr(level, 'start-value', odfTextNamespace) ?? '1',
    );
    if (start == null || start < 1 || start > 1000000) _unsupported(level);
    if (numbered &&
        (_attr(level, 'num-format', _style) != '1' ||
            (_attr(level, 'num-prefix', _style) ?? '').isNotEmpty ||
            (_attr(level, 'num-suffix', _style) ?? '.') != '.')) {
      _unsupported(level);
    }
    final bullet = _attr(level, 'bullet-char', odfTextNamespace);
    // A formerly nested item can move to the outer list after an edit.
    // Keep its stock glyph when depth and marker are no longer paired.
    if (!numbered && !const {'•', '◦', '▪'}.contains(bullet)) {
      _unsupported(level);
    }
    if (!numbered &&
        ((_attr(level, 'num-prefix', _style) ?? '').isNotEmpty ||
            (_attr(level, 'num-suffix', _style) ?? '').isNotEmpty)) {
      _unsupported(level);
    }
    var left = 18.0 * (depth + 1);
    var hanging = 9.0;
    var alignedLabel = false;
    var labelTab = 0.0;
    for (final props in level.childElements) {
      if (!_is(props, _style, 'list-level-properties')) _unsupported(props);
      final mode = _attr(
        props,
        'list-level-position-and-space-mode',
        odfTextNamespace,
      );
      if (mode == 'label-alignment') {
        _attributes(props, {
          odfTextNamespace: {'list-level-position-and-space-mode'},
        });
        _structuralText(props);
        final children = props.childElements.toList();
        if (children.length != 1 ||
            !_is(children.single, _style, 'list-level-label-alignment')) {
          _unsupported(props);
        }
        final alignment = children.single;
        _attributes(alignment, {
          odfTextNamespace: {'label-followed-by', 'list-tab-stop-position'},
          _fo: {'margin-left', 'text-indent'},
        });
        _empty(alignment);
        final margin = _attr(alignment, 'margin-left', _fo);
        final indent = _attr(alignment, 'text-indent', _fo);
        final tab = _attr(
          alignment,
          'list-tab-stop-position',
          odfTextNamespace,
        );
        if (_attr(alignment, 'label-followed-by', odfTextNamespace) !=
                'listtab' ||
            margin == null ||
            indent == null ||
            tab == null) {
          _unsupported(alignment);
        }
        left = _length(margin);
        hanging = -_length(indent, allowNegative: true);
        labelTab = _length(tab);
        alignedLabel = true;
        if (left < 0 ||
            hanging < 0 ||
            hanging > left ||
            labelTab > left + 0.000001) {
          _unsupported(alignment);
        }
        continue;
      }
      _attributes(props, {
        odfTextNamespace: {'space-before', 'min-label-width'},
      });
      _empty(props);
      final before = _attr(props, 'space-before', odfTextNamespace);
      final width = _attr(props, 'min-label-width', odfTextNamespace);
      if (before != null) left = _length(before);
      if (width != null) hanging = _length(width);
      if (before != null) left += hanging;
    }
    final id = WordLists.numberingId(
      document,
      numbered: numbered,
      independent: true,
      outline: false,
    );
    final result = <WmlBlock>[];
    var index = 0;
    for (final item in element.childElements) {
      if (!_is(item, odfTextNamespace, 'list-item')) _unsupported(item);
      _attributes(item, {
        odfTextNamespace: {'start-value'},
      });
      final restartRaw = _attr(item, 'start-value', odfTextNamespace);
      final restart = restartRaw == null ? null : int.tryParse(restartRaw);
      if (restartRaw != null &&
          (restart == null || restart < 1 || restart > 1000000)) {
        _unsupported(item);
      }
      final ownership = WmlOdtListItem(id, parent: containingListItem);
      final blocks = _blocks(
        item,
        inNote: inNote,
        tableDepth: tableDepth,
        listDepth: depth + 1,
        inheritedListStyle: name,
        containingListItem: ownership,
      );
      if (blocks.isEmpty || blocks.first is! WmlParagraph) _unsupported(item);
      if (listParagraphs.contains(blocks.first) ||
          blocks.any((block) => block is! WmlParagraph)) {
        _unsupported(item);
      }
      var first = true;
      for (final block in blocks) {
        if (block is WmlParagraph && !listParagraphs.contains(block)) {
          final sourceIndent = block.properties.indent;
          final expectedHanging = first ? hanging : 0.0;
          // Writer uses the paragraph's explicit margin and negative first-line
          // indent as the complete geometry for a label-aligned item. This
          // also lets siblings share a numbered list while positioning their
          // markers independently.
          final hasAuthoredLabelIndent =
              alignedLabel &&
              first &&
              sourceIndent.hanging > 0 &&
              sourceIndent.hanging <= sourceIndent.left &&
              sourceIndent.left + 0.000001 >= labelTab;
          // Exported continuation paragraphs can carry the projected inset
          // without a marker. Do not accumulate the list margin on reopen.
          final hasProjectedIndent =
              hasAuthoredLabelIndent ||
              (alignedLabel &&
                  block.properties.explicitIndent &&
                  sourceIndent.left + 0.000001 >= (first ? left : labelTab) &&
                  (sourceIndent.hanging - expectedHanging).abs() <= 0.000001);
          if (sourceIndent.firstLine != 0 ||
              (sourceIndent.hanging != 0 && !hasProjectedIndent)) {
            throw UnsupportedError(
              'Conflicting native ODT list paragraph indentation.',
            );
          }
          final paragraphLeft = hasProjectedIndent
              ? sourceIndent.left
              : left + sourceIndent.left;
          if (paragraphLeft > 4000) {
            throw const FormatException(
              'ODT list indentation is out of bounds.',
            );
          }
          block.properties
            ..odtListItem = ownership
            ..numId = first ? id : null
            ..numberingSuppressed = !first
            ..ilvl = depth
            ..listLabel = first
                ? (numbered ? '${restart ?? start + index}. ' : '$bullet ')
                : null
            ..listRestart = first && numbered
                ? (restart ?? (index == 0 ? start : null))
                : null
            ..indent = WmlIndent(
              left: paragraphLeft,
              right: sourceIndent.right,
              hanging: hasAuthoredLabelIndent
                  ? sourceIndent.hanging
                  : expectedHanging,
            )
            ..explicitIndent = true;
          listParagraphs.add(block);
          first = false;
        }
      }
      result.addAll(blocks);
      index = restart == null ? index + 1 : restart - start + 1;
    }
    if (result.isEmpty) _unsupported(element);
    return result;
  }

  void _attachFields() {
    final events = <String, List<_FieldEvent>>{};
    final textByParagraph = <String, String>{};
    for (final entry in paragraphs.entries) {
      textByParagraph[entry.key] = entry.value.text;
    }
    noteOrders.sort();
    drawingOrders.sort();
    var identity = 0;
    for (final field in inventory.fields) {
      if (field.ranges.isEmpty) {
        throw const FormatException('Empty native Zotero field ownership.');
      }
      var start = field.ranges.first.start;
      var end = field.ranges.last.end;
      var firstOrder = sourceOrder[field.ranges.first.location.paragraphPath]!;
      var lastOrder =
          sourceOrder[field.ranges.last.location.paragraphPath]! + 1;
      if (field.storage == OdfZoteroStorage.referenceMark) {
        final first = field.starts.single;
        final last = field.ends.single;
        final richStart = markOffsets[first.path];
        final richEnd = markOffsets[last.path];
        if (richStart == null || richEnd == null) {
          throw const FormatException('Missing rich native field endpoints.');
        }
        start = richStart.offset;
        end = richEnd.offset;
        firstOrder = sourceOrder[first.path]!;
        lastOrder = sourceOrder[last.path]!;
        // Source order distinguishes a touching field from a zero-width note
        // anchor inside it, including an anchor at the final text offset.
        var low = 0;
        var high = noteOrders.length;
        while (low < high) {
          final middle = (low + high) ~/ 2;
          if (noteOrders[middle] <= firstOrder) {
            low = middle + 1;
          } else {
            high = middle;
          }
        }
        if (low < noteOrders.length && noteOrders[low] < lastOrder) {
          throw const FormatException(
            'A native Zotero field contains a note anchor.',
          );
        }
      }
      // The inventory leaves drawings outside the text ranges. Preserve
      // their ownership by refusing field caches that cross a drawing.
      if (drawingOrders.any(
            (order) => order > firstOrder && order < lastOrder,
          ) ||
          (field.storage == OdfZoteroStorage.section &&
              field.ranges.any(
                (range) => paragraphs[range.location.paragraphPath]!.inlines
                    .whereType<WmlRun>()
                    .any((run) => run.inlineVisual != null),
              ))) {
        throw const FormatException(
          'A native Zotero field contains a drawing.',
        );
      }
      for (var rangeIndex = 0; rangeIndex < field.ranges.length; rangeIndex++) {
        final range = field.ranges[rangeIndex];
        final paragraph = paragraphs[range.location.paragraphPath];
        final text = textByParagraph[range.location.paragraphPath];
        final rangeStart = rangeIndex == 0 ? start : range.start;
        final rangeEnd = rangeIndex == field.ranges.length - 1
            ? end
            : range.end;
        if (range.location.part != 'content.xml' ||
            paragraph == null ||
            text == null ||
            rangeStart < 0 ||
            rangeEnd < rangeStart ||
            rangeEnd > text.length ||
            text.substring(rangeStart, rangeEnd) != range.text) {
          throw const FormatException(
            'Native ODT field offsets do not match rich content.',
          );
        }
      }
      final first = field.ranges.first;
      final last = field.ranges.last;
      final instruction = ' ADDIN ZOTERO_${field.logicalCode} ';
      events
          .putIfAbsent(first.location.paragraphPath!, () => [])
          .add(_FieldEvent(start, true, instruction, identity, firstOrder));
      events
          .putIfAbsent(last.location.paragraphPath!, () => [])
          .add(_FieldEvent(end, false, instruction, identity, lastOrder));
      identity++;
    }
    for (final entry in events.entries) {
      final paragraph = paragraphs[entry.key]!;
      final sorted = entry.value
        ..sort((a, b) {
          final order = a.offset.compareTo(b.offset);
          if (order != 0) return order;
          final nativeOrder = a.sourceOrder.compareTo(b.sourceOrder);
          if (nativeOrder != 0) return nativeOrder;
          if (a.identity == b.identity) return a.start ? -1 : 1;
          return a.start == b.start
              ? a.identity.compareTo(b.identity)
              : (a.start ? 1 : -1);
        });
      final result = <WmlInline>[];
      var index = 0;
      var offset = 0;
      void emit(int at, {int? beforeOrder}) {
        while (index < sorted.length &&
            sorted[index].offset == at &&
            (beforeOrder == null || sorted[index].sourceOrder < beforeOrder)) {
          final event = sorted[index++];
          if (event.start) {
            result.addAll([
              WmlFieldBoundary(kind: WmlFieldBoundaryKind.begin),
              WmlFieldBoundary(
                kind: WmlFieldBoundaryKind.instruction,
                text: event.instruction,
              ),
              WmlFieldBoundary(kind: WmlFieldBoundaryKind.separate),
            ]);
          } else {
            result.add(WmlFieldBoundary(kind: WmlFieldBoundaryKind.end));
          }
        }
      }

      for (final inline in paragraph.inlines) {
        // The automatic note number belongs to the note story, before any
        // citation beginning at its first visible text position.
        if (inline is WmlNoteMarker) {
          result.add(inline);
          continue;
        }
        if (inline is WmlRun && inline.noteRefId != null) {
          emit(offset, beforeOrder: noteRunOrders[inline]!);
          result.add(inline);
          continue;
        }
        emit(offset);
        if (inline is WmlRun && inline.inlineVisual != null) {
          result.add(inline);
          offset += inline.text.length;
          continue;
        }
        if (inline is! WmlRun || inline.text.isEmpty) {
          result.add(inline);
          continue;
        }
        var start = 0;
        while (index < sorted.length &&
            sorted[index].offset < offset + inline.text.length) {
          final cut = sorted[index].offset - offset;
          if (cut < start) {
            throw const FormatException('Reversed native field offset.');
          }
          if (cut > start) result.add(_slice(inline, start, cut));
          emit(offset + cut);
          start = cut;
        }
        if (start < inline.text.length) {
          result.add(_slice(inline, start, inline.text.length));
        }
        offset += inline.text.length;
      }
      emit(offset);
      if (index != sorted.length) {
        throw const FormatException('Unresolved native field endpoint.');
      }
      paragraph.inlines = result;
    }
  }

  void readMetadata(XmlElement? root) {
    if (root == null) return;
    const dc = 'http://purl.org/dc/elements/1.1/';
    final owners = root.childrenNamed('meta', namespaceUri: odfOfficeNamespace);
    if (owners.isEmpty) return;
    final owner = owners.single;
    final seen = <String>{};
    for (final child in owner.childElements) {
      if (child.namespaceUri != dc &&
          child.namespaceUri != odfMetadataNamespace) {
        continue;
      }
      final key = '${child.namespaceUri}:${child.localName}';
      if (child.localName == 'user-defined') continue;
      if (!seen.add(key) || child.childElements.isNotEmpty) continue;
      final value = child.text;
      if (child.namespaceUri == dc) {
        switch (child.localName) {
          case 'title':
            document.properties.title = value;
          case 'subject':
            document.properties.subject = value;
          case 'description':
            document.properties.description = value;
          case 'creator':
            document.properties.lastModifiedBy = value;
          case 'date':
            document.properties.modifiedIso = value;
        }
      } else {
        switch (child.localName) {
          case 'initial-creator':
            document.properties.creator = value;
          case 'creation-date':
            document.properties.createdIso = value;
          case 'keyword':
            document.properties.keywords = value;
        }
      }
    }
  }
}

/// A single source owner occupying a bounded rectangular ODF cell range.
/// Covered positions never acquire the source owner's paragraphs or fields.
final class _OdtTableCell {
  const _OdtTableCell({
    required this.source,
    required this.row,
    required this.column,
    required this.columnSpan,
    required this.rowSpan,
    required this.fill,
    required this.style,
  });

  final XmlElement source;
  final int row;
  final int column;
  final int columnSpan;
  final int rowSpan;
  final String? fill;
  final _OdtCellStyle style;
}

final class _OdtCellStyle {
  const _OdtCellStyle({
    required this.fill,
    required this.hasFill,
    required this.padding,
    required this.hasPadding,
    required this.borders,
    required this.hasBorders,
    required this.numberStyle,
    required this.verticalAlignment,
  });

  final String? fill;
  final bool hasFill;
  final List<double> padding;
  final List<bool> hasPadding;
  final List<OdtTableBorder?> borders;
  final List<bool> hasBorders;
  final OdtFormulaNumberStyle? numberStyle;
  final WmlCellVerticalAlignment? verticalAlignment;
}

final class _RichText {
  _RichText(this.paragraph, this.budget, this.runBudget);
  final WmlParagraph paragraph;
  final OdfTextBudget budget;
  final OdtReaderRunBudget runBudget;
  final _scriptContext = OdtReaderScriptContext();
  bool _started = false;
  WmlRunProps? _pending;
  WmlHyperlink? _pendingLink;
  final _runText = StringBuffer();
  WmlRunProps? _runProperties;
  WmlHyperlink? _runLink;
  int length = 0;
  final _pendingAnchors = <_RichAnchor>[];
  List<WmlRun>? _openingPictures;

  void anchor(_RichAnchor anchor) {
    if (_pending != null) _pendingAnchors.add(anchor);
  }

  void literal(String value, WmlRunProps props, WmlHyperlink? link) {
    var index = 0;
    while (index < value.length) {
      if (_whitespace(value.codeUnitAt(index))) {
        if (_pending == null) {
          _pending = props;
          _pendingLink = link;
        }
        index++;
      } else {
        final start = index;
        while (index < value.length && !_whitespace(value.codeUnitAt(index))) {
          index++;
        }
        _flush();
        _append(value.substring(start, index), props, link);
        _started = true;
      }
    }
  }

  void explicit(String value, WmlRunProps props, WmlHyperlink? link) {
    _flush();
    _append(value, props, link);
    _started = true;
  }

  void spaces(int count, WmlRunProps props, WmlHyperlink? link) {
    _flush();
    budget.consume(count);
    length += count;
    if (count > 0) {
      _write(' ' * count, props, link);
    }
    _started = true;
  }

  void inline(WmlInline value) {
    _flush();
    _finishRun();
    paragraph.inlines.add(value);
    _scriptContext.previous = null;
    _started = true;
  }

  void formula(String code, String cache, WmlRunProps props) {
    final text = cache.trim().replaceAll(RegExp(r'[ \t\r\n]+'), ' ');
    if (text.isEmpty) {
      throw UnsupportedError('An ODT table formula needs a visible result.');
    }
    budget.consume(utf8.encode(text).length);
    runBudget.consume();
    inline(
      WmlRun(
        text: text,
        properties: props is OdtReaderTextStyle
            ? props.nativeProperties()
            : props.copy(),
        fieldInstruction: code,
      ),
    );
    length += text.length;
  }

  void anchoredPicture(WmlVisual picture) {
    // A paragraph anchor has no inline character. In particular it must not
    // turn XML whitespace at either end of the paragraph into authored text.
    runBudget.consume();
    final run = WmlRun(text: '', inlineVisual: picture);
    final adjustment = picture.visual.picture;
    if (!adjustment.followsAnchorLine &&
        (adjustment.wrap == PictureWrap.inFront ||
            adjustment.wrap == PictureWrap.behind)) {
      // DOCX follows the drawing run. An ODT paragraph anchor belongs at
      // the paragraph start even when the frame XML is among later text.
      (_openingPictures ??= []).add(run);
    } else {
      _finishRun();
      paragraph.inlines.add(run);
    }
  }

  void picture(WmlRun value) {
    inline(value);
    // Unlike the temporary zero-width note reference, a native inline picture
    // owns one U+FFFC character. Later rich mark offsets include that position.
    budget.consume(3);
    runBudget.consume();
    length++;
  }

  void _flush() {
    if (_pending != null && _started) _append(' ', _pending!, _pendingLink);
    for (final anchor in _pendingAnchors) {
      anchor.offset = length;
    }
    _pendingAnchors.clear();
    _pending = null;
    _pendingLink = null;
  }

  void _append(String value, WmlRunProps props, WmlHyperlink? link) {
    budget.consume(utf8.encode(value).length);
    length += value.length;
    _write(value, props, link);
  }

  void _write(String value, WmlRunProps props, WmlHyperlink? link) {
    if (!identical(props, _runProperties) || !identical(link, _runLink)) {
      _finishRun();
      _runProperties = props;
      _runLink = link;
    }
    _runText.write(value);
  }

  void _finishRun() {
    if (_runText.isEmpty) return;
    final text = _runText.toString();
    final properties = _runProperties!;
    final materialized = properties is OdtReaderTextStyle
        ? properties.materialize(text, context: _scriptContext)
        : [(text: text, properties: properties.copy())];
    for (final segment in materialized) {
      runBudget.consume();
      paragraph.inlines.add(
        WmlRun(
          text: segment.text,
          properties: segment.properties,
          hyperlink: _runLink,
        ),
      );
    }
    _runText.clear();
  }

  void finish() {
    _finishRun();
    if (_openingPictures case final pictures?) {
      paragraph.inlines.insertAll(0, pictures);
    }
    _pending = null;
    _pendingLink = null;
    _pendingAnchors.clear();
  }
}

final class _RichAnchor {
  _RichAnchor(this.offset);
  int offset;
}

final class _FieldEvent {
  const _FieldEvent(
    this.offset,
    this.start,
    this.instruction,
    this.identity,
    this.sourceOrder,
  );
  final int offset;
  final bool start;
  final String instruction;
  final int identity;
  final int sourceOrder;
}

WmlRun _slice(WmlRun run, int start, int end) => WmlRun(
  text: run.text.substring(start, end),
  properties: run.properties.copy(),
  hyperlink: run.hyperlink,
);

bool _is(XmlElement node, String namespace, String local) =>
    node.namespaceUri == namespace && node.localName == local;
String? _attr(XmlElement node, String name, String namespace) =>
    node.getAttribute(name, namespaceUri: namespace);
bool _whitespace(int unit) =>
    unit == 0x20 || unit == 0x09 || unit == 0x0a || unit == 0x0d;

Never _unsupported(XmlElement element) => throw UnsupportedError(
  'Native ODT import does not yet support ${element.qualifiedName} '
  'with these properties. The document was not opened.',
);

void _empty(XmlElement element) {
  if (element.childElements.isNotEmpty || element.text.trim().isNotEmpty) {
    _unsupported(element);
  }
}

void _structuralText(XmlElement element) {
  for (final node in element.children) {
    final text = node is XmlText
        ? node.text
        : node is XmlCdata
        ? node.text
        : '';
    if (text.trim().isNotEmpty) _unsupported(element);
  }
}

String _tableFormula(XmlElement element, String attributeNamespace) {
  final formula = _attr(element, 'formula', attributeNamespace) ?? '';
  final separator = formula.indexOf(':');
  if (separator > 0) {
    final prefix = formula.substring(0, separator);
    for (XmlElement? owner = element; owner != null; owner = owner.parent) {
      final declaration = owner.attributes
          .where(
            (attribute) =>
                attribute.prefix == 'xmlns' && attribute.localName == prefix,
          )
          .firstOrNull;
      if (declaration == null) continue;
      if (declaration.value == WordTableOdtFormulas.namespace) {
        final code = WordTableOdtFormulas.importExpression(
          formula.substring(separator + 1),
        );
        if (code != null) return code;
      }
      break;
    }
  }
  _unsupported(element);
}

void _attributes(XmlElement element, Map<String, Set<String>> allowed) {
  for (final attribute in element.attributes) {
    if (attribute.prefix == 'xmlns' || attribute.qualifiedName == 'xmlns') {
      continue;
    }
    if (allowed[attribute.namespaceUri]?.contains(attribute.localName) !=
        true) {
      _unsupported(element);
    }
  }
}

double _length(String value, {bool allowNegative = false}) {
  final match = RegExp(
    r'^([+-]?(?:\d+(?:\.\d*)?|\.\d+))(pt|in|cm|mm|pc)$',
  ).firstMatch(value.trim());
  if (match == null) throw UnsupportedError('Unsupported ODT length: $value.');
  final number = double.parse(match.group(1)!);
  final factor = switch (match.group(2)) {
    'in' => 72.0,
    'cm' => 72 / 2.54,
    'mm' => 72 / 25.4,
    'pc' => 12.0,
    _ => 1.0,
  };
  final points = number * factor;
  if (!points.isFinite ||
      (!allowNegative && points < 0) ||
      points.abs() > 4000) {
    throw const FormatException('ODT length is out of bounds.');
  }
  return points;
}
