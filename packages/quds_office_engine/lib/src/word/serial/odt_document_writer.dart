import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../builders/image_fit.dart';
import '../../odf/odf_text.dart';
import '../../opc/package_part.dart';
import '../../opc/relationships.dart';
import '../../opc/zip/zip_writer.dart';
import '../../sheet/legacy/ods_charts.dart';
import '../../sheet/serial/native_charts.dart';
import '../../sheet/serial/sheet_drawing_io.dart';
import '../../visual/office_media.dart';
import '../../visual/office_visual.dart';
import '../../xml/namespaces.dart';
import '../../xml/xml_node.dart';
import '../../xml/xml_reader.dart';
import '../../xml/xml_writer.dart';
import '../model/wml_document.dart';
import '../model/word_bookmarks.dart';
import '../model/word_fields.dart';
import '../model/word_notes.dart';
import '../model/word_table.dart';
import '../model/word_table_double_border.dart';
import '../model/word_table_formulas.dart';
import '../model/word_table_style_borders.dart';
import '../properties/wml_properties.dart';
import 'odt_note_start_convention.dart';
import 'odt_table_borders.dart';
import 'odt_writer_zotero.dart';
import 'word_ai_origin_io.dart';

/// Bounded new-document ODT writer for the shared Word model.
///
/// This is an export path. It emits the modeled text, paragraph/run formatting,
/// tables, pictures, frames, page geometry and basic headers/footers. It does
/// not claim to preserve arbitrary imported ODF XML or every Word feature.
/// Simple paragraph PAGE fields and bounded inline PAGE/NUMPAGES fields use
/// native ODF fields, as do supported local table formulas. Other Word and
/// Zotero fields export their visible cached
/// results; their native instructions and editable metadata are not exported.
abstract final class OdtDocumentWriter {
  /// Serializes [document] as a new ODT package.
  static Uint8List writeBytes(WmlDocument document) => _writeBytes(document);

  /// Exports a separate ODT copy with editable native Zotero references.
  ///
  /// Every active field must have complete supported ownership in the body,
  /// visible body table cells or uniquely anchored authored-note paragraphs.
  /// Bibliographies use native TextSections, citations use ReferenceMarks and
  /// preferences use native ODF metadata. Unsafe/unsupported fields refuse the
  /// complete export before bytes are returned. Note-table fields are excluded
  /// because the ordinary writer flattens note tables for its Writer consumer.
  /// The document, its package and its normal DOCX save destination are unchanged.
  /// Ordinary [writeBytes] retains its cached-result export behavior.
  static Uint8List writeEditableZoteroBytes(WmlDocument document) =>
      _writeBytes(document, zotero: OdtWriterZoteroPlan(document));

  static Uint8List _writeBytes(
    WmlDocument document, {
    OdtWriterZoteroPlan? zotero,
  }) {
    document.footnoteSeparator?.validate();
    final layout = _OdtLayout(document, zotero: zotero);
    final body = _bodyXml(layout);
    final styles = _stylesXml(document, layout);
    final content = _contentXml(body, layout);
    final manifest = _manifestXml(layout.media, layout.objects.keys);
    zotero?.verifyComplete();
    final meta = _metaXml(
      document,
      zotero: zotero,
      noteStartOffsets: layout.notes.usesNoteStartOffsets,
    );
    final zip = ZipWriter();
    zip.addFile(
      'mimetype',
      utf8.encode('application/vnd.oasis.opendocument.text'),
      store: true,
    );
    zip.addFile('META-INF/manifest.xml', utf8.encode(manifest));
    zip.addFile('content.xml', utf8.encode(content));
    zip.addFile('styles.xml', utf8.encode(styles));
    zip.addFile('meta.xml', utf8.encode(meta));
    for (final entry in layout.mediaBytes.entries) {
      zip.addFile(entry.key, entry.value);
    }
    for (final MapEntry(key: path, value: xml) in layout.objects.entries) {
      zip.addFile('$path/content.xml', utf8.encode(xml));
    }
    return zip.close();
  }

  static const _mime = 'application/vnd.oasis.opendocument.text';

  static List<({String xml, _OdtSectionStart start})> _bodyXml(
    _OdtLayout layout,
  ) {
    // The synthetic section supplies required default master/page styles only;
    // an explicitly empty document must not gain an authored body paragraph.
    if (layout.document.sections.isEmpty) return const [];
    final parts = <({String xml, _OdtSectionStart start})>[];
    for (var index = 0; index < layout.sections.length; index++) {
      final body = XmlWriter();
      final section = layout.sections[index];
      final start = layout.sectionStarts[index];
      final columns = section.resolvedColumnCount;
      final wrapColumns = columns > 1 && !section.columnsFromPageStyle;
      if (wrapColumns) {
        body.writeStartElement('section', prefix: 'text');
        body.writeAttribute('text:name', 'Section$index');
        body.writeAttribute(
          'text:style-name',
          layout.sectionColumnsStyle(section),
        );
      }
      _writeBlocks(
        body,
        section.blocks,
        layout,
        sectionStart: start,
        pageFlow: true,
      );
      // Empty and entirely unmodeled sections still own a page boundary. The
      // small empty anchor cannot consume a later section's first paragraph.
      if (!start.consumed) {
        start.empty = true;
        _writeSectionAnchor(body, layout, start);
      }
      if (wrapColumns) body.writeEndElement();
      parts.add((xml: body.toXml(), start: start));
    }
    return parts;
  }

  static String _contentXml(
    List<({String xml, _OdtSectionStart start})> body,
    _OdtLayout layout,
  ) {
    final w = XmlWriter();
    w.writeStartDocument();
    w.writeStartElement('document-content', prefix: 'office');
    _namespaces(w);
    w.writeAttribute('office:version', '1.3');
    w.writeStartElement('automatic-styles', prefix: 'office');
    layout.writeContentStyles(w);
    w.writeEndElement();
    w.writeStartElement('body', prefix: 'office');
    w.writeStartElement('text', prefix: 'office');
    for (final part in body) {
      final start = part.start;
      if (start.empty &&
          start.index > 0 &&
          start.kind == WmlSectionBreakKind.continuous &&
          start.masterPage == null) {
        continue;
      }
      w.writeRaw(part.xml);
    }
    w.writeEndElement();
    w.writeEndElement();
    w.writeEndElement();
    return w.toXml();
  }

  static String _stylesXml(WmlDocument document, _OdtLayout layout) {
    // Master-page stories use automatic styles in styles.xml, while body
    // stories use those in content.xml. Keep the style registries separate and
    // share the package media registry so header/footer pictures cannot collide.
    final stories = _OdtLayout(document, sharedMedia: layout);
    final master = XmlWriter();
    master.writeStartElement('master-styles', prefix: 'office');
    String? previousPageKey;
    for (var index = 0; index < layout.sections.length; index++) {
      final section = layout.sections[index];
      final story = XmlWriter();
      void variant(
        String tag,
        List<WmlParagraph> paragraphs,
        List<WmlVisual> visuals,
      ) {
        if (paragraphs.isEmpty && visuals.isEmpty) return;
        story.writeStartElement(tag, prefix: 'style');
        stories.withStory(
          () => _writeBlocks(story, [...paragraphs, ...visuals], stories),
        );
        story.writeEndElement();
      }

      final hasFirstOrEvenHeader =
          section.firstHeader.isNotEmpty ||
          section.firstHeaderVisuals.isNotEmpty ||
          section.evenHeader.isNotEmpty ||
          section.evenHeaderVisuals.isNotEmpty;
      final hasFirstOrEvenFooter =
          section.firstFooter.isNotEmpty ||
          section.firstFooterVisuals.isNotEmpty ||
          section.evenFooter.isNotEmpty ||
          section.evenFooterVisuals.isNotEmpty;
      // ODF master pages require each default story before its left and first
      // variants, with the complete header group before the footer group.
      variant('header', section.header, section.headerVisuals);
      if (hasFirstOrEvenHeader &&
          section.header.isEmpty &&
          section.headerVisuals.isEmpty) {
        story.writeEmptyElement('header', prefix: 'style');
      }
      variant('header-left', section.evenHeader, section.evenHeaderVisuals);
      variant('header-first', section.firstHeader, section.firstHeaderVisuals);
      variant('footer', section.footer, section.footerVisuals);
      if (hasFirstOrEvenFooter &&
          section.footer.isEmpty &&
          section.footerVisuals.isEmpty) {
        story.writeEmptyElement('footer', prefix: 'style');
      }
      variant('footer-left', section.evenFooter, section.evenFooterVisuals);
      variant('footer-first', section.firstFooter, section.firstFooterVisuals);
      final storyXml = story.toXml();
      final pageKey =
          '${_pageLayoutKey(section)}|${_storyKey(storyXml, section, stories)}';
      if (index > 0 &&
          section.breakKind == WmlSectionBreakKind.continuous &&
          pageKey == previousPageKey) {
        // Selecting even an equivalent new master inserts a page break in
        // ODF. Reuse the current master for a continuous, unchanged page style.
        layout.sectionStarts[index].masterPage = null;
      }
      previousPageKey = pageKey;
      final name = index == 0 ? 'Standard' : 'mp$index';
      void writeMaster(
        String masterName,
        String pageLayout, {
        String? next,
        String? contents,
      }) {
        master.writeStartElement('master-page', prefix: 'style');
        master.writeAttribute('style:name', masterName);
        master.writeAttribute('style:page-layout-name', pageLayout);
        if (next != null) master.writeAttribute('style:next-style-name', next);
        master.writeRaw(contents ?? storyXml);
        master.writeEndElement();
      }

      if (layout.sectionStarts[index].parity != null) {
        // The entry and continuation masters repeat visible stories, but a
        // shared annotation definition must appear only once in the package.
        writeMaster(name, 'pm$index', contents: _withoutAnnotations(storyXml));
        writeMaster('${name}Start', 'pm${index}Start', next: name);
      } else {
        writeMaster(name, 'pm$index');
      }
    }
    master.writeEndElement();

    final w = XmlWriter();
    w.writeStartDocument();
    w.writeStartElement('document-styles', prefix: 'office');
    _namespaces(w);
    w.writeAttribute('office:version', '1.3');
    w.writeStartElement('styles', prefix: 'office');
    w.writeStartElement('default-style', prefix: 'style');
    w.writeAttribute('style:family', 'paragraph');
    w.writeStartElement('paragraph-properties', prefix: 'style');
    w.writeAttribute('fo:margin-top', '0in');
    w.writeAttribute('fo:margin-bottom', '0.08in');
    w.writeEndElement();
    w.writeStartElement('text-properties', prefix: 'style');
    w.writeAttribute('fo:font-family', 'Arial');
    w.writeAttribute('fo:font-size', '11pt');
    w.writeEndElement();
    w.writeEndElement();
    w.writeEmptyElement(
      'style',
      prefix: 'style',
      attributes: {'style:name': 'Standard', 'style:family': 'paragraph'},
    );
    if (layout.zotero != null) {
      // Automatic notes declare their qualified per-class sequence. A cached
      // label alone cannot establish the numbering format for later edits.
      // Fixed labels in unrelated note classes remain explicitly authored.
      for (final endnote in [false, true]) {
        if (!layout.notes.emitted.keys.any((key) => key.$1 == endnote)) {
          continue;
        }
        // Writer associates each note class/role with a distinct style pool
        // identity. Reusing one style lets a later role reset the earlier one
        // to its built-in 58% anchor or baseline symbol during an actual save.
        final prefix = endnote ? 'QudsEndnote' : 'QudsFootnote';
        for (final role in ['Symbol', 'Anchor']) {
          w.writeStartElement('style', prefix: 'style');
          w.writeAttribute('style:name', '$prefix$role');
          w.writeAttribute('style:family', 'text');
          w.writeEmptyElement(
            'text-properties',
            prefix: 'style',
            attributes: {'style:text-position': 'super 65%'},
          );
          w.writeEndElement();
        }
        w.writeEmptyElement(
          'notes-configuration',
          prefix: 'text',
          attributes: {
            'text:note-class': endnote ? 'endnote' : 'footnote',
            'style:num-format': layout.notes.automaticFormats[endnote] ?? '1',
            // LibreOffice reads this as its zero-based StartAt offset. Only
            // the explicitly declared producer convention enables that
            // interpretation on Quds import. Write both classes explicitly.
            if (layout.notes.usesNoteStartOffsets)
              'text:start-value':
                  '${(layout.notes.automaticStarts[endnote] ?? 1) - 1}',
            'text:citation-style-name': '${prefix}Symbol',
            'text:citation-body-style-name': '${prefix}Anchor',
            // Native endnotes use the final section's regular page geometry,
            // including when that section entered on an odd/even start master.
            if (endnote)
              'text:master-page-name': layout.sections.length == 1
                  ? 'Standard'
                  : 'mp${layout.sections.length - 1}',
            if (!endnote) 'text:start-numbering-at': 'document',
          },
        );
      }
    }
    if (layout._pageFrameStyles.isNotEmpty ||
        stories._pageFrameStyles.isNotEmpty) {
      // Desktop consumers need a common graphic parent to retain text-box
      // bookmark ranges when converting floating frames to DOCX.
      w.writeEmptyElement(
        'style',
        prefix: 'style',
        attributes: {
          'style:name': _OdtLayout._pageFrameParentStyle,
          'style:family': 'graphic',
        },
      );
    }
    if (layout._hasPictureContours) {
      w.writeEmptyElement(
        'style',
        prefix: 'style',
        attributes: {
          'style:name': _OdtLayout._contourPictureParentStyle,
          'style:family': 'graphic',
        },
      );
    }
    for (var level = 1; level <= 9; level++) {
      w.writeStartElement('style', prefix: 'style');
      w.writeAttribute('style:name', 'Heading_20_$level');
      w.writeAttribute('style:family', 'paragraph');
      w.writeAttribute('style:parent-style-name', 'Standard');
      w.writeAttribute('style:default-outline-level', '$level');
      w.writeStartElement('text-properties', prefix: 'style');
      w.writeAttribute('fo:font-weight', 'bold');
      w.writeAttribute('fo:font-size', '${24 - level * 2}pt');
      w.writeEndElement();
      w.writeEndElement();
    }
    for (final ordered in <bool>[false, true]) {
      w.writeStartElement('list-style', prefix: 'text');
      w.writeAttribute('style:name', ordered ? 'L2' : 'L1');
      for (var level = 1; level <= 9; level++) {
        w.writeStartElement(
          ordered ? 'list-level-style-number' : 'list-level-style-bullet',
          prefix: 'text',
        );
        w.writeAttribute('text:level', '$level');
        if (ordered) {
          w.writeAttribute('style:num-format', '1');
          w.writeAttribute('style:num-suffix', '.');
        } else {
          w.writeAttribute('text:bullet-char', '•');
        }
        w.writeStartElement('list-level-properties', prefix: 'style');
        w.writeAttribute(
          'text:list-level-position-and-space-mode',
          'label-alignment',
        );
        w.writeEmptyElement(
          'list-level-label-alignment',
          prefix: 'style',
          attributes: {
            'text:label-followed-by': 'listtab',
            'text:list-tab-stop-position': '${level * 0.25}in',
            'fo:margin-left': '${level * 0.25}in',
            'fo:text-indent': '-0.25in',
          },
        );
        w.writeEndElement();
        w.writeEndElement();
      }
      w.writeEndElement();
    }
    w.writeEndElement();
    w.writeStartElement('automatic-styles', prefix: 'office');
    for (var index = 0; index < layout.sections.length; index++) {
      final section = layout.sections[index];
      final page = section.pageSize;
      final margins = section.margins;
      void writePageLayout(String name, {String? usage}) {
        w.writeStartElement('page-layout', prefix: 'style');
        w.writeAttribute('style:name', name);
        if (usage != null) w.writeAttribute('style:page-usage', usage);
        w.writeStartElement('page-layout-properties', prefix: 'style');
        if (page.isLandscape) {
          w.writeAttribute('style:print-orientation', 'landscape');
        }
        w.writeAttribute('fo:page-width', '${page.width.toStringAsFixed(2)}pt');
        w.writeAttribute(
          'fo:page-height',
          '${page.height.toStringAsFixed(2)}pt',
        );
        w.writeAttribute(
          'fo:margin-top',
          '${margins.top.toStringAsFixed(2)}pt',
        );
        w.writeAttribute(
          'fo:margin-bottom',
          '${margins.bottom.toStringAsFixed(2)}pt',
        );
        w.writeAttribute(
          'fo:margin-left',
          '${margins.left.toStringAsFixed(2)}pt',
        );
        w.writeAttribute(
          'fo:margin-right',
          '${margins.right.toStringAsFixed(2)}pt',
        );
        if (section.columnsFromPageStyle && section.resolvedColumnCount > 1) {
          w.writeRaw(_OdtLayout.columnsXml(section));
        }
        final separator = document.footnoteSeparator;
        if (separator != null) {
          // Both gaps are meaningful when the line is hidden. Emit explicit
          // values so a consumer does not substitute its own separator preset.
          final roundedHeight =
              double.parse(separator.beforeSpacing.toStringAsFixed(2)) +
              double.parse(separator.afterSpacing.toStringAsFixed(2)) +
              double.parse(separator.thickness.toStringAsFixed(2));
          if ([
            separator.beforeSpacing,
            separator.afterSpacing,
            separator.thickness,
          ].any((value) => value > 1000000)) {
            throw UnsupportedError(
              'ODT footnote separator exceeds the length limit.',
            );
          }
          final roundedContentHeight =
              double.parse(page.height.toStringAsFixed(2)) -
              double.parse(margins.top.toStringAsFixed(2)) -
              double.parse(margins.bottom.toStringAsFixed(2));
          if (document.footnotes.isNotEmpty &&
              roundedHeight >= roundedContentHeight) {
            throw UnsupportedError('ODT footnote separator consumes the page.');
          }
          w.writeEmptyElement(
            'footnote-sep',
            prefix: 'style',
            attributes: {
              'style:width': '${separator.thickness.toStringAsFixed(2)}pt',
              'style:distance-before-sep':
                  '${separator.beforeSpacing.toStringAsFixed(2)}pt',
              'style:distance-after-sep':
                  '${separator.afterSpacing.toStringAsFixed(2)}pt',
              'style:rel-width':
                  '${(separator.relativeWidth * 100).toStringAsFixed(6)}%',
              'style:adjustment': separator.alignment.name,
              'style:color':
                  '#${separator.color.toRadixString(16).padLeft(6, '0')}',
              'style:line-style': separator.lineStyle.name,
            },
          );
        }
        w.writeEndElement();
        w.writeEndElement();
      }

      writePageLayout('pm$index');
      if (layout.sectionStarts[index].parity case final parity?) {
        writePageLayout('pm${index}Start', usage: parity);
      }
    }
    stories.writeContentStyles(w);
    w.writeEndElement();
    w.writeRaw(master.toXml());
    w.writeEndElement();
    return w.toXml();
  }

  static String _pageLayoutKey(WmlSection section) => [
    for (final dimension in [
      section.pageSize.width,
      section.pageSize.height,
      section.margins.top,
      section.margins.bottom,
      section.margins.left,
      section.margins.right,
    ])
      dimension.toStringAsFixed(2),
    if (section.columnsFromPageStyle && section.resolvedColumnCount > 1)
      _OdtLayout.columnsXml(section),
  ].join('|');

  static XmlElement _storyRoot(String xml) {
    final envelope = XmlWriter();
    envelope.writeStartElement('master-styles', prefix: 'office');
    _namespaces(envelope);
    envelope.writeRaw(xml);
    envelope.writeEndElement();
    return XmlDocument.parse(envelope.toXml()).root!;
  }

  static void _removeAnnotations(XmlElement element) {
    element.children.removeWhere(
      (node) =>
          node is XmlElement &&
          node.localName == 'annotation' &&
          node.namespaceUri ==
              'urn:oasis:names:tc:opendocument:xmlns:office:1.0',
    );
    for (final child in element.childElements) {
      _removeAnnotations(child);
    }
  }

  static String _withoutAnnotations(String xml) {
    final root = _storyRoot(xml);
    _removeAnnotations(root);
    final result = XmlWriter();
    for (final child in root.children) {
      child.writeTo(result);
    }
    return result.toXml();
  }

  static String _storyKey(String xml, WmlSection section, _OdtLayout layout) {
    final root = _storyRoot(xml);
    const drawing = 'urn:oasis:names:tc:opendocument:xmlns:drawing:1.0';
    // Annotation emission is deliberately shared across all stories. Its
    // bookkeeping must not turn repeated authored headers into new pages;
    // compare their reference positions below instead of emitted bodies.
    _removeAnnotations(root);
    void normalize(XmlElement element) {
      if (element.localName == 'image' && element.namespaceUri == drawing) {
        final path = element.getAttribute(
          'href',
          namespaceUri: 'http://www.w3.org/1999/xlink',
        );
        final bytes = layout.mediaBytes[path];
        if (bytes != null) {
          final frame = element.parent;
          if (frame != null &&
              frame.localName == 'frame' &&
              frame.namespaceUri ==
                  'urn:oasis:names:tc:opendocument:xmlns:drawing:1.0') {
            final name = frame.getAttribute(
              'name',
              namespaceUri: 'urn:oasis:names:tc:opendocument:xmlns:drawing:1.0',
            );
            final sourceName = layout._pictureNames[name];
            if (sourceName != null) {
              // Allocation names distinguish emitted objects, not authored
              // story content. Compare their original names so equal headers
              // still share a continuous master without hiding real edits.
              frame.setAttribute(
                'name',
                sourceName,
                prefix: 'draw',
                namespaceUri:
                    'urn:oasis:names:tc:opendocument:xmlns:drawing:1.0',
              );
            }
          }
          // This is only a comparison key, never an emitted package URL.
          element.setAttribute(
            'href',
            base64Encode(bytes),
            prefix: 'xlink',
            namespaceUri: 'http://www.w3.org/1999/xlink',
          );
        }
      }
      for (final child in element.childElements) {
        normalize(child);
      }
    }

    normalize(root);
    final normalized = XmlWriter();
    root.writeTo(normalized);
    final commentReferences = [
      for (final paragraphs in [
        section.header,
        section.evenHeader,
        section.firstHeader,
        section.footer,
        section.evenFooter,
        section.firstFooter,
      ])
        [
          for (final paragraph in paragraphs)
            [
              for (final run in paragraph.inlines.whereType<WmlRun>())
                run.commentIds,
            ],
        ],
    ];
    return '${normalized.toXml()}|${jsonEncode(commentReferences)}';
  }

  static void _namespaces(XmlWriter w) {
    w.writeNamespace(
      'office',
      'urn:oasis:names:tc:opendocument:xmlns:office:1.0',
    );
    w.writeNamespace(
      'style',
      'urn:oasis:names:tc:opendocument:xmlns:style:1.0',
    );
    w.writeNamespace('text', 'urn:oasis:names:tc:opendocument:xmlns:text:1.0');
    w.writeNamespace(
      'table',
      'urn:oasis:names:tc:opendocument:xmlns:table:1.0',
    );
    w.writeNamespace(
      'draw',
      'urn:oasis:names:tc:opendocument:xmlns:drawing:1.0',
    );
    w.writeNamespace(
      'fo',
      'urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0',
    );
    w.writeNamespace(
      'svg',
      'urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0',
    );
    w.writeNamespace('xlink', 'http://www.w3.org/1999/xlink');
    w.writeNamespace('dc', 'http://purl.org/dc/elements/1.1/');
    w.writeNamespace('meta', 'urn:oasis:names:tc:opendocument:xmlns:meta:1.0');
    w.writeNamespace('ooow', WordTableOdtFormulas.namespace);
    w.writeNamespace('number', WordTableOdtFormulas.numberNamespace);
    w.writeNamespace('crisp', odtCrispTableNamespace);
  }

  static void _writeBlocks(
    XmlWriter w,
    List<WmlBlock> blocks,
    _OdtLayout layout, {
    _OdtSectionStart? sectionStart,
    bool pageFlow = false,
  }) {
    for (var index = 0; index < blocks.length; index++) {
      final block = blocks[index];
      layout.zotero?.beforeBlock(w, block);
      final start = sectionStart?.consumed == false ? sectionStart : null;
      if (block is WmlParagraph && _isListLabel(block.properties)) {
        final list = _collectList(blocks, index, block, layout);
        index = list.end - 1;
        _writeList(
          w,
          list.items,
          layout,
          sectionStart: start,
          pageFlow: pageFlow,
        );
      } else {
        _writeBlock(w, block, layout, sectionStart: start, pageFlow: pageFlow);
      }
      layout.zotero?.afterBlock(w, block);
    }
  }

  static bool _isListLabel(WmlParagraphProps props) =>
      props.numId != null && props.numId != 0 && !props.numberingSuppressed;

  static ({int end, List<_OdtListItem> items}) _collectList(
    List<WmlBlock> blocks,
    int start,
    WmlParagraph first,
    _OdtLayout layout,
  ) {
    final roots = <_OdtListItem>[];
    final stack = <_OdtListItem>[];
    final rootId = first.properties.numId;
    final rootParent = first.properties.odtListItem?.parent;
    var index = start;
    for (; index < blocks.length; index++) {
      final paragraph = blocks[index];
      if (paragraph is! WmlParagraph) break;
      final props = paragraph.properties;
      final ownership = props.odtListItem;
      final level = props.ilvl.clamp(0, 8);
      if (!_isListLabel(props)) {
        if (ownership == null ||
            !props.numberingSuppressed ||
            props.numId != null ||
            layout.zotero?.isBibliographyParagraph(paragraph) == true) {
          break;
        }
        final owner = stack.lastIndexWhere(
          (item) => item.ownership == ownership && item.level == level,
        );
        if (owner < 0) break;
        stack.removeRange(owner + 1, stack.length);
        stack.last.continuations.add((
          beforeChild: stack.last.children.length,
          paragraph: paragraph,
        ));
        continue;
      }

      if (ownership == null || ownership.numberingId != props.numId) {
        if (props.numId != rootId) break;
        // A skipped authored level must not invent an ancestor.
        while (stack.isNotEmpty && stack.last.level >= level) {
          stack.removeLast();
        }
      } else {
        final parent = ownership.parent;
        final owner = parent == null
            ? -1
            : stack.lastIndexWhere(
                (item) => item.ownership == parent && item.level < level,
              );
        // Earlier source parents can disappear after editing. An orphaned
        // list can start at the outer level and retain its own siblings.
        if (owner < 0 && (props.numId != rootId || parent != rootParent)) break;
        stack.removeRange(owner + 1, stack.length);
      }
      final item = _OdtListItem(paragraph, layout.listMarker(paragraph));
      (stack.lastOrNull?.children ?? roots).add(item);
      stack.add(item);
    }
    return (end: index, items: roots);
  }

  static void _writeList(
    XmlWriter w,
    List<_OdtListItem> roots,
    _OdtLayout layout, {
    _OdtSectionStart? sectionStart,
    required bool pageFlow,
  }) {
    var first = true;
    void writeItems(Iterable<_OdtListItem> items, int depth) {
      final defaultTab = 18.0 * depth;
      var tab = defaultTab;
      for (final item in items) {
        final props = item.paragraph.properties;
        final indent = props.indent;
        if (props.rightToLeft != true &&
            indent.hanging > 0 &&
            indent.hanging <= indent.left) {
          tab = math.min(tab, indent.left);
        }
        for (final continuation in item.continuations) {
          final inset = continuation.paragraph.properties.indent.left;
          if (inset > 0) tab = math.min(tab, inset);
        }
      }
      // The list tab is a minimum text position in Writer. Use the smallest
      // authored inset so the list can keep one numbering sequence while
      // individual paragraph styles supply any larger insets.
      final customTab = tab < defaultTab
          ? (depth, tab.toStringAsFixed(2))
          : null;
      String? previousStyle;
      int? previousId;
      for (final item in items) {
        final style = layout.listStyle(item.marker, customTab: customTab);
        final id = item.paragraph.properties.numId;
        if (previousStyle != style || previousId != id) {
          if (previousStyle != null) w.writeEndElement();
          w.writeStartElement('list', prefix: 'text');
          w.writeAttribute('text:style-name', style);
          previousStyle = style;
          previousId = id;
        }
        w.writeStartElement('list-item', prefix: 'text');
        if (item.marker.start case final start?) {
          w.writeAttribute('text:start-value', '$start');
        }
        final start = first ? sectionStart : null;
        first = false;
        _writeParagraph(
          w,
          item.paragraph,
          layout,
          sectionStart: start,
          pageFlow: pageFlow,
        );
        var childStart = 0;
        for (final continuation in item.continuations) {
          if (childStart < continuation.beforeChild) {
            writeItems(
              item.children.getRange(childStart, continuation.beforeChild),
              depth + 1,
            );
          }
          _writeParagraph(
            w,
            continuation.paragraph,
            layout,
            pageFlow: pageFlow,
          );
          childStart = continuation.beforeChild;
        }
        if (childStart < item.children.length) {
          writeItems(item.children.skip(childStart), depth + 1);
        }
        w.writeEndElement();
      }
      if (previousStyle != null) w.writeEndElement();
    }

    writeItems(roots, 1);
  }

  static void _writeBlock(
    XmlWriter w,
    WmlBlock block,
    _OdtLayout layout, {
    _OdtSectionStart? sectionStart,
    required bool pageFlow,
  }) {
    switch (block) {
      case WmlParagraph():
        _writeParagraph(
          w,
          block,
          layout,
          sectionStart: sectionStart,
          pageFlow: pageFlow,
        );
      case WmlTable():
        if (layout.inNoteBody) {
          _writeNoteTableText(w, block, layout);
        } else {
          _writeTable(w, block, layout, sectionStart: sectionStart);
          sectionStart?.consumed = true;
        }
      case WmlVisual():
        final visual = block.visual;
        final floating = pageFlow ? _floatingPicture(visual, layout) : null;
        w.writeStartElement('p', prefix: 'text');
        final style = floating != null
            ? layout.paragraphStyle(
                WmlParagraphProps(),
                sectionStart: sectionStart,
                emptyAnchor: true,
              )
            : _sectionParagraphStyle(layout, sectionStart, WmlParagraphProps());
        if (floating != null) sectionStart?.consumed = true;
        if (style != null) w.writeAttribute('text:style-name', style);
        _writeVisual(
          w,
          visual,
          layout,
          inline: true,
          floatingStyle: floating?.style,
          contour: floating?.contour,
        );
        w.writeEndElement();
      case WmlFrame():
        // A page-relative frame needs a story anchor even after the section's
        // first block. Desktop consumers can omit a bare page-anchored frame.
        w.writeStartElement('p', prefix: 'text');
        w.writeAttribute(
          'text:style-name',
          layout.paragraphStyle(
            WmlParagraphProps(),
            sectionStart: sectionStart,
            emptyAnchor: true,
          ),
        );
        sectionStart?.consumed = true;
        _writeFrame(w, block, layout);
        w.writeEndElement();
      case WmlEquation():
        break;
      case WmlContentControlBlock():
        _writeBlocks(
          w,
          block.blocks,
          layout,
          sectionStart: sectionStart,
          pageFlow: pageFlow,
        );
      case WmlToc():
        _writeToc(
          w,
          block,
          layout,
          sectionStart: sectionStart,
          pageFlow: pageFlow,
        );
      case WmlOpaqueBlock():
        break;
    }
  }

  static String? _sectionParagraphStyle(
    _OdtLayout layout,
    _OdtSectionStart? start,
    WmlParagraphProps properties, {
    bool pageBreakAfter = false,
  }) {
    if (start == null) return null;
    start.consumed = true;
    if (start.index == 0) return null;
    return layout.paragraphStyle(
      properties,
      heading: properties.headingLevel,
      sectionStart: start,
      pageBreakAfter: pageBreakAfter,
    );
  }

  static void _writeSectionAnchor(
    XmlWriter w,
    _OdtLayout layout,
    _OdtSectionStart start,
  ) {
    w.writeStartElement('p', prefix: 'text');
    w.writeAttribute(
      'text:style-name',
      layout.paragraphStyle(
        WmlParagraphProps(),
        sectionStart: start,
        emptyAnchor: true,
      ),
    );
    start.consumed = true;
    w.writeEndElement();
  }

  static void _writeToc(
    XmlWriter w,
    WmlToc toc,
    _OdtLayout layout, {
    _OdtSectionStart? sectionStart,
    required bool pageFlow,
  }) {
    // A TOC can be the first visible block in a section. Its first emitted
    // paragraph owns the section layout; an empty TOC leaves it pending.
    void writeParagraph(WmlParagraph paragraph) => _writeParagraph(
      w,
      paragraph,
      layout,
      sectionStart: sectionStart?.consumed == false ? sectionStart : null,
      pageFlow: pageFlow,
    );

    if (toc.title.isNotEmpty) {
      writeParagraph(toc.titleParagraph);
    }
    if (toc.itemParagraphs.isNotEmpty) {
      for (final paragraph in toc.itemParagraphs) {
        writeParagraph(paragraph);
      }
      return;
    }
    for (final entry in toc.entries) {
      final indent = (entry.level - toc.minLevel).clamp(0, 8) * 18.0;
      final page = toc.showsPageNumberForLevel(entry.level)
          ? '\t${entry.pageNumber}'
          : '';
      writeParagraph(
        WmlParagraph(
          properties: WmlParagraphProps(indent: WmlIndent(left: indent)),
          inlines: [WmlRun(text: '${entry.text}$page')],
        ),
      );
    }
  }

  static void _writeParagraph(
    XmlWriter w,
    WmlParagraph paragraph,
    _OdtLayout layout, {
    _OdtSectionStart? sectionStart,
    required bool pageFlow,
  }) {
    final pageField =
        layout.fieldDepth == 0 && _isPageNumberParagraph(paragraph);
    final fieldPlan = _paragraphFieldPlan(
      paragraph.inlines,
      initialDepth: layout.fieldDepth,
    );
    final parts = _paragraphParts(
      paragraph,
      pageField: pageField,
      nativeFieldStarts: fieldPlan.fields.keys.toSet(),
      pageFlow: pageFlow,
      moveTrailingMark: layout.document.sourceSplitPageBreakAndParagraphMark,
      sectionStart: sectionStart,
      multicolumnStart:
          sectionStart != null &&
          layout.sections[sectionStart.index].resolvedColumnCount > 1,
    );
    var partIndex = 0;
    var breakIndex = 0;
    String? openLink;
    void closeLink() {
      if (openLink != null) {
        w.writeEndElement();
        openLink = null;
      }
    }

    void startParagraph() {
      final properties = parts.properties[partIndex];
      final heading = properties.headingLevel;
      // An annotation accepts paragraphs and lists. Its heading style
      // still applies when the heading is written as a paragraph.
      final tag = heading == null || layout.inCommentBody ? 'p' : 'h';
      final pageBreakAfter =
          parts.pageBreakAfter && partIndex == parts.properties.length - 1;
      w.writeStartElement(tag, prefix: 'text');
      if (heading != null && !layout.inCommentBody) {
        w.writeAttribute('text:outline-level', '${heading.clamp(1, 9)}');
      }
      final start = partIndex == 0 ? sectionStart : null;
      w.writeAttribute(
        'text:style-name',
        _sectionParagraphStyle(
              layout,
              start,
              properties,
              pageBreakAfter: pageBreakAfter,
            ) ??
            layout.paragraphStyle(
              properties,
              heading: heading,
              pageBreakAfter: pageBreakAfter,
            ),
      );
      if (properties.hasExplicitParagraphMark &&
          properties.importedParagraphMark != null) {
        w.writeNamespace(
          'loext',
          'urn:org:documentfoundation:names:experimental:office:xmlns:loext:1.0',
        );
        w.writeAttribute(
          'loext:marker-style-name',
          layout.runStyle(
            properties.importedParagraphMark!,
            paragraphMark: true,
          ),
        );
      }
    }

    void writeInline(
      WmlInline inline, {
      bool pageNumber = false,
      String? textOverride,
      String? nativeField,
    }) {
      if (layout.zotero?.hasInlineBoundary(inline) == true) closeLink();
      layout.zotero?.beforeInline(w, inline);
      // Writer can lose the tail of a second adjacent equal-target hyperlink
      // at a script boundary when converting separate text:a elements to DOCX.
      // One anchor with independently styled spans represents the same range
      // and matches Writer's own ODT output. Keep structural and comment
      // boundaries outside the group; annotation links use a separate format.
      final groupLink =
          inline is WmlRun &&
              !inline.isAtomic &&
              inline.commentIds.isEmpty &&
              !layout.inCommentBody &&
              !pageNumber &&
              textOverride == null &&
              nativeField == null
          ? _hyperlinkTarget(inline.hyperlink)
          : null;
      final target = groupLink?.isNotEmpty == true ? groupLink : null;
      if (target != openLink) {
        closeLink();
        if (target != null) {
          w.writeStartElement('a', prefix: 'text');
          w.writeAttribute('xlink:href', target);
          w.writeAttribute('xlink:type', 'simple');
          openLink = target;
        }
      }
      if (inline is WmlBreak && _isHardBreak(inline.type, pageFlow)) {
        if (parts.startsPart[breakIndex++]) {
          w.writeEndElement();
          partIndex++;
          startParagraph();
        }
      } else if (inline is WmlRun &&
          inline.paragraphAnchoredPicture != null &&
          (pageFlow ||
              (layout.inTableCell &&
                  inline
                      .paragraphAnchoredPicture!
                      .visual
                      .canAnchorInTableCell))) {
        final picture = inline.paragraphAnchoredPicture!.visual;
        final floating = _floatingPicture(picture, layout);
        _writeVisual(
          w,
          picture,
          layout,
          inline: true,
          floatingStyle: floating?.style,
          contour: floating?.contour,
        );
      } else {
        _writeInline(
          w,
          inline,
          layout,
          pageNumber: pageNumber,
          textOverride: textOverride,
          nativeField: nativeField,
          hyperlinkAlreadyOpen: target != null,
        );
      }
      layout.zotero?.afterInline(w, inline);
    }

    startParagraph();
    if (layout.noteReferenceSpacePending) {
      layout.noteReferenceSpacePending = false;
      final text = paragraph.text;
      if (pageField || (text.isNotEmpty && !RegExp(r'^\s').hasMatch(text))) {
        writeOdfText(w, ' ');
      }
    }
    layout.zotero?.beforeParagraph(w, paragraph);
    if (pageField) {
      _writePageNumberInlines(w, paragraph, writeInline);
    } else {
      // Use the same admitted packets for layout and emission. Even an empty
      // cache produces a live field before a subsequent authored column break.
      layout.fieldDepth = fieldPlan.depth;
      _writeParagraphInlines(paragraph.inlines, fieldPlan.fields, writeInline);
    }
    closeLink();
    layout.zotero?.afterParagraph(w, paragraph);
    w.writeEndElement();
  }

  static bool _isHardBreak(WmlBreakType type, bool pageFlow) =>
      type == WmlBreakType.column || (pageFlow && type == WmlBreakType.page);

  static ({
    List<WmlParagraphProps> properties,
    List<bool> startsPart,
    bool pageBreakAfter,
  })
  _paragraphParts(
    WmlParagraph paragraph, {
    required bool pageField,
    required Set<int> nativeFieldStarts,
    required bool pageFlow,
    required bool moveTrailingMark,
    required _OdtSectionStart? sectionStart,
    required bool multicolumnStart,
  }) {
    final hasRun = paragraph.inlines.any((inline) => inline is WmlRun);
    final startsPart = <bool>[];
    final transitions = <WmlBreakType>[];
    WmlBreakType? leadingBreak;
    WmlBreakType? previousBreak;
    var atStart = true;
    var hasPayload = false;
    var retainedLeadingPage = false;
    var endsWithPageBreak = false;
    var lastTransition = 0;
    for (final (index, inline) in paragraph.inlines.indexed) {
      if (inline is WmlBreak && _isHardBreak(inline.type, pageFlow)) {
        final type = inline.type;
        // The layout treats adjoining inline page markers at the same text
        // offset as one authored break. Consecutive column breaks stay distinct.
        if (type == WmlBreakType.page && previousBreak == type) {
          startsPart.add(false);
          continue;
        }
        final retainLeadingFragment = switch (type) {
          WmlBreakType.column => multicolumnStart,
          WmlBreakType.page =>
            sectionStart != null ||
                paragraph.properties.pageBreakBefore ||
                paragraph.properties.columnBreakBefore,
          _ => false,
        };
        final split = !atStart || retainLeadingFragment;
        if (split) {
          retainedLeadingPage |= atStart && type == WmlBreakType.page;
          lastTransition = startsPart.length;
          transitions.add(type);
        } else {
          leadingBreak = type;
        }
        startsPart.add(split);
        previousBreak = type;
        endsWithPageBreak = type == WmlBreakType.page;
        atStart = false;
      } else {
        final hasContent = switch (inline) {
          WmlRun() =>
            inline.text.isNotEmpty ||
                inline.isAtomic ||
                inline.commentIds.isNotEmpty ||
                pageField,
          // A runless PAGE paragraph emits its field before the first end
          // bookmark. That generated content owns its side of the break too.
          WmlBookmarkBoundary() => pageField && !hasRun && !inline.isStart,
          WmlFieldBoundary() => nativeFieldStarts.contains(index),
          WmlContentControlBoundary() || WmlNoteMarker() => false,
          _ => true,
        };
        if (hasContent) {
          atStart = false;
          hasPayload = true;
          endsWithPageBreak = false;
          previousBreak = null;
        }
      }
    }
    if (startsPart.isEmpty) {
      return (
        properties: [paragraph.properties],
        startsPart: startsPart,
        pageBreakAfter: false,
      );
    }

    // ODF represents hard breaks on paragraphs. An unpainted terminal
    // break can stay on the preceding paragraph as break-after. ODF forbids
    // combining break-before and break-after, so that case needs a new part.
    final hasBreakBefore =
        (leadingBreak != null && transitions.isNotEmpty) ||
        paragraph.properties.pageBreakBefore ||
        paragraph.properties.columnBreakBefore ||
        sectionStart?.breakBefore == true;
    final pageBreakAfter =
        endsWithPageBreak &&
        !moveTrailingMark &&
        transitions.length <= 1 &&
        !hasBreakBefore;
    if (pageBreakAfter) {
      if (transitions.isNotEmpty) {
        transitions.removeLast();
        startsPart[lastTransition] = false;
      }
    }

    final properties = <WmlParagraphProps>[];
    var pageContinuation = false;
    for (var index = 0; index <= transitions.length; index++) {
      final part = paragraph.properties.copy();
      if (index == 0) {
        if (!pageBreakAfter) {
          if (leadingBreak == WmlBreakType.page) part.pageBreakBefore = true;
          if (leadingBreak == WmlBreakType.column) {
            part.columnBreakBefore = true;
          }
        }
        if (retainedLeadingPage && hasPayload && transitions.isNotEmpty) {
          part.headingLevel = null;
        }
      } else {
        final type = transitions[index - 1];
        part
          ..pageBreakBefore = type == WmlBreakType.page
          ..columnBreakBefore = type == WmlBreakType.column;
        // An empty section anchor before a leading page break has not
        // consumed the source paragraph's first-line indent or spacing.
        if (index != 1 || !retainedLeadingPage || !hasPayload) {
          pageContinuation |= type == WmlBreakType.page;
          part
            ..spacingBefore = 0
            ..indent = part.indent.copyWith(firstLine: 0, hanging: 0);
        }
        if (pageContinuation) part.headingLevel = null;
      }
      if (index < transitions.length) part.spacingAfter = 0;
      properties.add(part);
    }
    return (
      properties: properties,
      startsPart: startsPart,
      pageBreakAfter: pageBreakAfter,
    );
  }

  static ({Map<int, _OdtNativeField> fields, int depth}) _paragraphFieldPlan(
    List<WmlInline> inlines, {
    required int initialDepth,
  }) {
    final fields = <int, _OdtNativeField>{};
    var depth = initialDepth;
    var start = -1;
    var nested = false;
    for (var index = 0; index < inlines.length; index++) {
      final inline = inlines[index];
      if (inline is! WmlFieldBoundary) continue;
      if (inline.kind == WmlFieldBoundaryKind.begin) {
        if (depth == 0) {
          start = index;
          nested = false;
        } else {
          nested = true;
        }
        depth++;
      } else if (inline.kind == WmlFieldBoundaryKind.end && depth > 0) {
        depth--;
        if (depth == 0 && start >= 0 && !nested) {
          final field = _simpleInlineField(inlines.sublist(start, index + 1));
          if (field != null) {
            fields[start] = (
              end: index,
              element: field.element,
              cache: field.cache,
            );
          }
        }
        if (depth == 0) start = -1;
      }
    }
    // A field spanning paragraphs prevents conversion of nested packets, but
    // never suppresses cached text. Planning changes no model or story state.
    return (fields: fields, depth: depth);
  }

  static void _writeParagraphInlines(
    List<WmlInline> inlines,
    Map<int, _OdtNativeField> fields,
    void Function(WmlInline, {String? nativeField}) writeInline,
  ) {
    for (var index = 0; index < inlines.length; index++) {
      final field = fields[index];
      if (field == null) {
        writeInline(inlines[index]);
      } else {
        writeInline(field.cache, nativeField: field.element);
        index = field.end;
      }
    }
  }

  static ({String element, WmlRun cache})? _simpleInlineField(
    List<WmlInline> packet,
  ) {
    final instruction = StringBuffer();
    var separated = false;
    WmlRun? cache;
    for (final inline in packet) {
      if (inline is WmlFieldBoundary) {
        if (!_plainFieldBoundary(inline)) return null;
        if (inline.kind == WmlFieldBoundaryKind.instruction) {
          if (separated) return null;
          instruction.write(inline.text);
        } else if (inline.kind == WmlFieldBoundaryKind.separate) {
          if (separated) return null;
          separated = true;
        }
      } else if (inline is WmlRun &&
          separated &&
          cache == null &&
          !inline.isAtomic &&
          !inline.fieldLocked) {
        cache = inline;
      } else {
        return null;
      }
    }
    if (!separated || cache == null) return null;
    // Significant source whitespace needs ODF text children. Keep its original
    // styled run instead of collapsing it inside a text-only native field.
    if (RegExp(r'[\t\r\n]|^\s|\s$| {2,}').hasMatch(cache.text)) {
      return null;
    }
    final element = _simplePageFieldElement(instruction.toString());
    return element == null ? null : (element: element, cache: cache);
  }

  static String? _simplePageFieldElement(String instruction) {
    // Other switches may change the displayed value or number format. Retain
    // that authored cache instead of guessing at an equivalent ODF field.
    final match = RegExp(
      r'^\s*(PAGE|NUMPAGES)(?:\s+\\\*\s+MERGEFORMAT)?\s*$',
      caseSensitive: false,
    ).firstMatch(instruction);
    if (match == null) return null;
    return match[1]!.toUpperCase() == 'PAGE' ? 'page-number' : 'page-count';
  }

  static bool _plainFieldBoundary(WmlFieldBoundary boundary) {
    if (boundary.runPropertiesXml?.trim().isNotEmpty == true) return false;
    final source = boundary.sourceXml;
    if (source == null) return true;
    if (boundary.kind == WmlFieldBoundaryKind.instruction) return false;
    try {
      final reader = XmlPullReader(source.trim());
      if (!reader.next() ||
          reader.eventType != XmlEventType.startElement ||
          reader.localName != 'fldChar' ||
          reader.namespaceUri != OfficeNamespaces.w ||
          reader.getAttribute(
                'fldCharType',
                namespaceUri: OfficeNamespaces.w,
              ) !=
              boundary.kind.name) {
        return false;
      }
      final seen = <String>{};
      for (var index = 0; index < reader.attributeCount; index++) {
        if (reader.attributePrefix(index) == 'xmlns' ||
            reader.attributeQualifiedName(index) == 'xmlns') {
          continue;
        }
        final name = reader.attributeLocalName(index);
        final value = reader.attributeValue(index);
        if (reader.attributeNamespace(index) != OfficeNamespaces.w ||
            !seen.add(name) ||
            !{'fldCharType', 'fldLock', 'dirty'}.contains(name)) {
          return false;
        }
        if (name == 'fldLock' && !{'0', 'false', 'off'}.contains(value)) {
          return false;
        }
        if (name == 'dirty' &&
            !{'0', 'false', 'off', '1', 'true', 'on'}.contains(value)) {
          return false;
        }
      }
      // Require exactly one complete empty boundary element. Form data,
      // malformed XML and foreign source metadata retain the visible cache.
      return reader.next() &&
          reader.eventType == XmlEventType.endElement &&
          reader.next() &&
          reader.eventType == XmlEventType.endDocument;
    } on XmlParseException {
      return false;
    } on FormatException {
      return false;
    } on RangeError {
      return false;
    }
  }

  static bool _isPageNumberParagraph(WmlParagraph paragraph) {
    final instruction = paragraph.properties.fieldInstruction;
    final page = instruction == null || instruction.trim().isEmpty
        ? paragraph.properties.pageNumberField
        : _simplePageFieldElement(instruction) == 'page-number';
    // Mixed native fields, note marks and pictures are not an exact
    // paragraph-wide cache. Keep their existing visible inline content rather
    // than replacing a locked field or moving a separately owned story.
    return page &&
        !paragraph.inlines.any(
          (inline) =>
              inline is WmlFieldBoundary ||
              (inline is WmlRun && inline.isAtomic),
        );
  }

  static void _writePageNumberInlines(
    XmlWriter w,
    WmlParagraph paragraph,
    void Function(WmlInline, {bool pageNumber, String? textOverride})
    writeInline,
  ) {
    final text = paragraph.text;
    // Share the model's supported " | title" suffix, including when the
    // numeric cache and title occupy separate styled runs. Never mutate the
    // authored runs while replacing only their generated numeric result.
    final suffix = WordFields.pageResultWithSuffix(text, '');
    final suffixEnd = text.trimRight().length;
    final suffixStart = suffixEnd - suffix.length;
    final hasRun = paragraph.inlines.any((inline) => inline is WmlRun);
    var offset = 0;
    var emitted = false;
    for (final inline in paragraph.inlines) {
      if (inline is WmlRun) {
        final start = (suffixStart - offset).clamp(0, inline.text.length);
        final end = (suffixEnd - offset).clamp(start, inline.text.length);
        writeInline(
          inline,
          pageNumber: !emitted,
          textOverride: inline.text.substring(start, end),
        );
        emitted = true;
        offset += inline.text.length;
      } else {
        // An empty bookmarked PAGE paragraph still owns its generated field.
        if (!hasRun &&
            !emitted &&
            inline is WmlBookmarkBoundary &&
            !inline.isStart) {
          w.writeEmptyElement('page-number', prefix: 'text');
          emitted = true;
        }
        writeInline(inline);
      }
    }
    if (!emitted) w.writeEmptyElement('page-number', prefix: 'text');
  }

  static String? _hyperlinkTarget(WmlHyperlink? link) =>
      link?.url ??
      link?.file ??
      (link?.anchor == null || link!.anchor!.isEmpty
          ? null
          : '#${link.anchor}');

  static void _writeInline(
    XmlWriter w,
    WmlInline inline,
    _OdtLayout layout, {
    bool pageNumber = false,
    String? textOverride,
    String? nativeField,
    bool hyperlinkAlreadyOpen = false,
  }) {
    switch (inline) {
      case WmlRun():
        final style = layout.runStyle(inline.properties);
        final href = _hyperlinkTarget(inline.hyperlink);
        final commentLink =
            layout.inCommentBody && href != null && href.isNotEmpty;
        final ownLink =
            !hyperlinkAlreadyOpen && href != null && href.isNotEmpty;
        if (ownLink) {
          w.writeStartElement('a', prefix: 'text');
          w.writeAttribute('xlink:href', href);
          w.writeAttribute('xlink:type', 'simple');
          // Writer's annotation importer loses link text nested in a span.
          // text:a can carry the same style directly, with its text unchanged.
          if (commentLink) w.writeAttribute('text:style-name', style);
        }
        if (pageNumber) {
          if (!commentLink) {
            w.writeStartElement('span', prefix: 'text');
            w.writeAttribute('text:style-name', style);
          }
          w.writeEmptyElement('page-number', prefix: 'text');
          if (textOverride != null && textOverride.isNotEmpty) {
            writeOdfText(w, textOverride);
          }
          if (!commentLink) w.writeEndElement();
        } else if (nativeField != null) {
          if (!commentLink) {
            w.writeStartElement('span', prefix: 'text');
            w.writeAttribute('text:style-name', style);
          }
          w.writeStartElement(nativeField, prefix: 'text');
          w.writeText(inline.text);
          w.writeEndElement();
          if (!commentLink) w.writeEndElement();
        } else if (inline.noteRefId != null) {
          final note = layout.notes.resolve(inline);
          if (note != null) {
            final label = layout.notes.labelFor(inline, note);
            if (layout.noteBodiesAllowed) {
              w.writeStartElement('span', prefix: 'text');
              w.writeAttribute('text:style-name', style);
              _writeNote(w, inline, note, label, layout);
              w.writeEndElement();
            } else {
              _writeStyledText(w, label, style, styleOnParent: commentLink);
            }
          } else {
            // Missing or ambiguous definitions must not erase cached text.
            _writeStyledText(w, inline.text, style, styleOnParent: commentLink);
          }
        } else if (inline.inlineVisual?.visual.imageBytes?.isNotEmpty == true &&
            inline.text == '\uFFFC') {
          // The native run's object character is represented by draw:frame.
          // Emitting both the literal U+FFFC and frame duplicates its position
          // when a document processor opens this ODT.
        } else {
          _writeStyledText(
            w,
            textOverride ?? inline.text,
            style,
            styleOnParent: commentLink,
          );
        }
        if (inline.inlineVisual case final visual?) {
          // Annotation links carry the style directly. Other inline pictures,
          // including unlinked annotation pictures, retain their run style.
          if (!commentLink) {
            w.writeStartElement('span', prefix: 'text');
            w.writeAttribute('text:style-name', style);
          }
          _writeVisual(w, visual.visual, layout, inline: true);
          if (!commentLink) w.writeEndElement();
        }
        if (ownLink) w.writeEndElement();
        if (layout.commentsAllowed) {
          for (final commentId in inline.commentIds) {
            final comment = layout.comments.definitions[commentId];
            final eligible =
                layout.noteBodiesAllowed ||
                !layout.comments.bodyAnchors.contains(commentId);
            if (comment != null &&
                eligible &&
                layout.comments.emitted.add(commentId)) {
              _writeComment(w, comment, layout);
            }
          }
        }
      case WmlBreak():
        w.writeEmptyElement(
          inline.type == WmlBreakType.textWrapping
              ? 'line-break'
              : 'soft-page-break',
          prefix: 'text',
        );
      case WmlFieldBoundary():
        // Complete admitted packets are emitted by _writeParagraphInlines.
        // Other boundaries are hidden metadata; every cached run stays visible.
        break;
      case WmlBookmarkBoundary():
        final name = layout.bookmarks.nameFor(inline);
        if (name != null && name.isNotEmpty) {
          w.writeEmptyElement(
            inline.isStart ? 'bookmark-start' : 'bookmark-end',
            prefix: 'text',
            attributes: {'text:name': name},
          );
        }
      case WmlContentControlBoundary() || WmlNoteMarker():
        break;
      case WmlObject():
      case WmlOpaqueInline():
        break;
    }
  }

  static void _writeStyledText(
    XmlWriter w,
    String text,
    String style, {
    bool styleOnParent = false,
  }) {
    if (text.isEmpty) return;
    if (styleOnParent) {
      writeOdfText(w, text);
      return;
    }
    w.writeStartElement('span', prefix: 'text');
    w.writeAttribute('text:style-name', style);
    writeOdfText(w, text);
    w.writeEndElement();
  }

  static void _writeComment(
    XmlWriter w,
    WmlComment comment,
    _OdtLayout layout,
  ) {
    w.writeStartElement('annotation', prefix: 'office');
    w.writeAttribute('office:display', 'true');
    if (comment.author.isNotEmpty) {
      w.writeStartElement('creator', prefix: 'dc');
      w.writeText(comment.author);
      w.writeEndElement();
    }
    if (comment.dateIso.isNotEmpty) {
      final validDate = _OdtComments.isDateTime(comment.dateIso);
      w.writeStartElement(
        validDate ? 'date' : 'date-string',
        prefix: validDate ? 'dc' : 'meta',
      );
      w.writeText(comment.dateIso);
      w.writeEndElement();
    }
    if (comment.initials.isNotEmpty) {
      w.writeStartElement('creator-initials', prefix: 'meta');
      w.writeText(comment.initials);
      w.writeEndElement();
    }
    final previousComments = layout.commentsAllowed;
    final previousCommentBody = layout.inCommentBody;
    final previousNotes = layout.noteBodiesAllowed;
    final previousReferenceSpace = layout.noteReferenceSpacePending;
    layout.commentsAllowed = false;
    layout.inCommentBody = true;
    layout.noteBodiesAllowed = false;
    layout.noteReferenceSpacePending = false;
    try {
      // Comments are a separate story. Nested comment IDs must not consume a
      // later visible anchor, and note references retain marks without moving
      // their bodies here. This also bounds recursive comment/note expansion.
      layout.withStory(() => _writeBlocks(w, comment.paragraphs, layout));
      for (final visual in comment.visuals) {
        w.writeStartElement('p', prefix: 'text');
        _writeVisual(w, visual.visual, layout, inline: true);
        w.writeEndElement();
      }
      if (comment.paragraphs.isEmpty && comment.visuals.isEmpty) {
        _writePlainParagraph(w, '');
      }
    } finally {
      layout.commentsAllowed = previousComments;
      layout.inCommentBody = previousCommentBody;
      layout.noteBodiesAllowed = previousNotes;
      layout.noteReferenceSpacePending = previousReferenceSpace;
    }
    w.writeEndElement();
  }

  static void _writeNote(
    XmlWriter w,
    WmlRun reference,
    WmlNote note,
    String label,
    _OdtLayout layout,
  ) {
    final key = (reference.noteRefEndnote, reference.noteRefId!);
    final noteClass = reference.noteRefEndnote ? 'endnote' : 'footnote';
    final existing = layout.notes.emitted[key];
    if (existing != null) {
      // A differently authored cached mark cannot be represented by a field
      // which a consumer would replace with the first citation's label.
      if (existing.label != label) {
        writeOdfText(w, label);
        return;
      }
      w.writeStartElement('note-ref', prefix: 'text');
      w.writeAttribute('text:ref-name', existing.id);
      w.writeAttribute('text:note-class', noteClass);
      w.writeAttribute('text:reference-format', 'text');
      w.writeText(label);
      w.writeEndElement();
      return;
    }
    final record = _OdtNoteRecord(
      '${reference.noteRefEndnote ? 'end' : 'ftn'}${layout.notes.emitted.length + 1}',
      label,
    );
    layout.notes.emitted[key] = record;
    w.writeStartElement('note', prefix: 'text');
    w.writeAttribute('text:note-class', noteClass);
    w.writeAttribute('text:id', record.id);
    w.writeStartElement('note-citation', prefix: 'text');
    // ODF consumers can renumber the character data when text:label is absent.
    // Preserve the resolved Word label, including custom and Roman marks.
    // LibreOffice treats an empty fixed label as automatic numbering. Keep
    // empty character data, using only a nonprinting metadata label to suppress
    // the extra numeral beside an independently authored custom mark.
    // Fixed ODF labels do not advance the automatic sequence. Counting all
    // emitted definitions would accept a cited decimal note after an uncited
    // Roman/custom note and let the consumer silently renumber it.
    final automaticNumber =
        (layout.notes.automaticCounts[reference.noteRefEndnote] ?? 0) + 1;
    final automaticLabel = layout.zotero != null
        ? layout.notes.useAutomaticLabel(
            reference,
            note,
            label,
            automaticNumber,
          )
        : false;
    if (layout.zotero == null || !automaticLabel) {
      w.writeAttribute('text:label', label.isEmpty ? '\u2060' : label);
    } else {
      layout.notes.automaticCounts[reference.noteRefEndnote] = automaticNumber;
    }
    w.writeText(label);
    w.writeEndElement();
    w.writeStartElement('note-body', prefix: 'text');
    final previous = layout.noteBodiesAllowed;
    final previousNoteBody = layout.inNoteBody;
    final previousReferenceSpace = layout.noteReferenceSpacePending;
    layout.noteBodiesAllowed = false;
    layout.inNoteBody = true;
    layout.noteReferenceSpacePending =
        label.isNotEmpty &&
        note.addReference &&
        note.addReferenceSpace &&
        !note.hasReferenceMarkers;
    try {
      if (note.blocks.isEmpty) {
        _writePlainParagraph(w, '');
      } else {
        layout.withStory(() => _writeBlocks(w, note.blocks, layout));
      }
    } finally {
      layout.noteBodiesAllowed = previous;
      layout.inNoteBody = previousNoteBody;
      layout.noteReferenceSpacePending = previousReferenceSpace;
    }
    w.writeEndElement();
    w.writeEndElement();
  }

  static void _writeNoteTableText(
    XmlWriter w,
    WmlTable table,
    _OdtLayout layout,
  ) {
    // The tested Writer consumer silently omits tables inside note bodies.
    // Preserve visible cell stories as paragraphs in physical source order;
    // ordinary body/frame tables retain their structural export.
    final cells = _OdtTableCells(table);
    void blank() {
      _writePlainParagraph(w, '');
      layout.noteReferenceSpacePending = false;
    }

    if (table.rows.isEmpty) blank();
    for (var row = 0; row < table.rows.length; row++) {
      if (table.rows[row].cells.isEmpty) blank();
      for (var column = 0; column < table.rows[row].cells.length; column++) {
        if (cells.rows[row][column].covered) continue;
        final blocks = table.rows[row].cells[column].blocks;
        if (blocks.isEmpty) {
          blank();
        } else {
          _writeBlocks(w, blocks, layout);
        }
      }
    }
  }

  static void _writeTable(
    XmlWriter w,
    WmlTable table,
    _OdtLayout layout, {
    _OdtSectionStart? sectionStart,
  }) {
    if (layout.zotero != null && table.properties.rightToLeft) {
      throw UnsupportedError(
        'Editable Zotero ODT cannot preserve right-to-left table order.',
      );
    }
    final cells = _OdtTableCells(table);
    final rowPadding = WordTableRowInsets(table);
    if (layout.zotero != null) {
      _validateEditableTablePadding(table, cells, rowPadding);
    }
    final borders = _OdtTableBorderStyles(
      table,
      cells,
      editable: layout.zotero != null,
    );
    final inferredColumns = cells.columnCount - BigInt.from(table.grid.length);
    final props = table.properties;
    final fixedGrid =
        (props.fixedLayout != null || WordTable.hasRowOmissions(table)) &&
        props.preferredWidthPercent == null &&
        inferredColumns == BigInt.zero &&
        table.grid.isNotEmpty &&
        table.grid.every((width) => width.isFinite && width >= 0.01) &&
        (props.alignment == WmlJustification.left ||
            props.alignment == WmlJustification.center ||
            props.alignment == WmlJustification.right);
    final absoluteWidth = (layout.zotero != null || fixedGrid)
        ? table.grid.fold<double>(
                0,
                (sum, width) => sum + double.parse(width.toStringAsFixed(2)),
              ) +
              inferredColumns.toDouble() * 120
        : null;
    w.writeStartElement('table', prefix: 'table');
    w.writeAttribute('table:name', 'Table${layout.tableCount++}');
    w.writeAttribute(
      'table:style-name',
      layout.tableStyle(
        sectionStart: sectionStart,
        width: absoluteWidth,
        relativeWidth: props.preferredWidthPercent,
        alignment: absoluteWidth != null || props.preferredWidthPercent != null
            ? props.alignment
            : null,
        borderModel: borders.model,
        cellSpacingTwips:
            (props.cellSpacingTwips ?? props.styleCellSpacingTwips)?.clamp(
              0,
              32767,
            ),
        collapseUnspacedRows: borders.collapseUnspacedRows,
        contentAutoFit: props.reflowsToContents,
        keepTogether: WordTable.keepsTogether(table),
        rightToLeft: props.rightToLeft,
        leadingIndent: fixedGrid && WordTable.hasRowOmissions(table)
            ? props.leadingIndent
            : null,
      ),
    );
    for (final width in table.grid) {
      w.writeStartElement('table-column', prefix: 'table');
      if (layout.columnStyle(width) case final style?) {
        w.writeAttribute('table:style-name', style);
      }
      w.writeEndElement();
    }
    if (inferredColumns > BigInt.zero) {
      w.writeEmptyElement(
        'table-column',
        prefix: 'table',
        attributes: inferredColumns == BigInt.one
            ? null
            : {'table:number-columns-repeated': '$inferredColumns'},
      );
    }
    if (table.rows.isEmpty) {
      w.writeStartElement('table-row', prefix: 'table');
      _writeOmittedCells(w, cells.columnCount);
      w.writeEndElement();
    }
    final headers = WordTable.headerRowCount(table);
    if (headers > 0) {
      w.writeStartElement('table-header-rows', prefix: 'table');
    }
    final columns = WordTable.columnCount(table, includeOmitted: true);
    final formulas = WordTableOdtFormulas.export(
      table,
      separators: layout.document.fieldNumberSeparators,
    );
    for (var rowIndex = 0; rowIndex < table.rows.length; rowIndex++) {
      final row = table.rows[rowIndex];
      final rowInsets = rowPadding.at(rowIndex);
      w.writeStartElement('table-row', prefix: 'table');
      if (layout.rowStyle(row) case final style?) {
        w.writeAttribute('table:style-name', style);
      }
      if (row.cells.isNotEmpty &&
          row.gridBefore >= 0 &&
          row.gridAfter >= 0 &&
          cells.rowWidths[rowIndex] == cells.columnCount) {
        if (row.gridBefore > 0) {
          w.writeAttribute('crisp:$odtGridBefore', '${row.gridBefore}');
        }
        if (row.gridAfter > 0) {
          w.writeAttribute('crisp:$odtGridAfter', '${row.gridAfter}');
        }
      }
      _writeOmittedCells(
        w,
        BigInt.from(row.gridBefore > 0 ? row.gridBefore : 0),
      );
      var gridColumn = WordTable.omittedBefore(row);
      for (var index = 0; index < row.cells.length; index++) {
        final cell = row.cells[index];
        final placement = cells.rows[rowIndex][index];
        final formula = placement.covered ? null : formulas[cell];
        w.writeStartElement(
          placement.covered ? 'covered-table-cell' : 'table-cell',
          prefix: 'table',
        );
        if (!placement.covered) {
          if (formula != null) {
            final style = formula.numberStyle;
            w.writeAttribute('table:formula', 'ooow:${formula.expression}');
            w.writeAttribute('office:value-type', style?.valueType ?? 'float');
            if (style?.currencyCode case final currency?) {
              w.writeAttribute('office:currency', currency);
            }
            w.writeAttribute('office:value', formula.cache.toString());
          }
          if (placement.columns > 1) {
            w.writeAttribute(
              'table:number-columns-spanned',
              '${placement.columns}',
            );
          }
          if (placement.rows > 1) {
            w.writeAttribute('table:number-rows-spanned', '${placement.rows}');
          }
        }
        final fill = WordTable.cellFill(
          table,
          cell,
          rowIndex,
          gridColumn,
          columns,
        );
        gridColumn += WordTable.spanOf(cell);
        final owner = placement.owner;
        final insets = owner == null
            ? cell.resolveInsets(
                rowInsets,
                rightToLeft: table.properties.rightToLeft,
              )
            : owner.cell.resolveInsets(
                rowPadding.at(owner.row),
                rightToLeft: table.properties.rightToLeft,
              );
        if (layout.cellStyle(
              fillColor: fill,
              padding:
                  layout.zotero != null ||
                      (_validCellInsets(insets) &&
                          (insets.horizontal + insets.vertical > 0))
                  ? insets
                  : null,
              borders: borders.styles[cell] ?? const [],
              numberStyle: formula?.numberStyle,
              verticalAlignment: placement.covered
                  ? null
                  : cell.verticalAlignment,
            )
            case final style?) {
          w.writeAttribute('table:style-name', style);
        }
        final notesAllowed = layout.noteBodiesAllowed;
        final commentsAllowed = layout.commentsAllowed;
        final inTableCell = layout.inTableCell;
        layout.inTableCell = !placement.covered;
        if (placement.covered) {
          layout.noteBodiesAllowed = false;
          layout.commentsAllowed = false;
        }
        try {
          if (placement.covered && _emptyCoveredCell(cell)) {
            // Word requires empty continuation paragraphs. ODF represents the
            // same empty position with an empty covered-cell element. Keep any
            // genuinely stored content rather than silently discarding it.
          } else if (cell.blocks.isEmpty) {
            _writePlainParagraph(w, '');
          } else {
            if (placement.covered) {
              layout.withStory(() => _writeBlocks(w, cell.blocks, layout));
            } else {
              _writeBlocks(w, cell.blocks, layout);
            }
          }
        } finally {
          layout.noteBodiesAllowed = notesAllowed;
          layout.commentsAllowed = commentsAllowed;
          layout.inTableCell = inTableCell;
        }
        w.writeEndElement();
        final extraBorders = borders.coveredTail[cell];
        final split = borders.coveredRuns[cell];
        String? coveredStyle(List<_OdtBorderAttribute?>? sides) => sides == null
            ? null
            : layout.cellStyle(fillColor: null, borders: sides);
        _writeCoveredCells(
          w,
          placement.columns - 1,
          explicitPositions: layout.zotero != null && placement.columns <= 32,
          middleStyle: coveredStyle(extraBorders?.middle),
          lastStyle: coveredStyle(extraBorders?.last),
          partition: split == null
              ? null
              : [
                  for (final run in split)
                    (length: run.length, style: coveredStyle(run.sides)),
                ],
        );
      }
      _writeOmittedCells(
        w,
        BigInt.from(row.gridAfter > 0 ? row.gridAfter : 0) +
            cells.columnCount -
            cells.rowWidths[rowIndex],
      );
      w.writeEndElement();
      if (rowIndex + 1 == headers) w.writeEndElement();
    }
    w.writeEndElement();
  }

  static void _validateEditableTablePadding(
    WmlTable table,
    _OdtTableCells cells,
    WordTableRowInsets rowPadding,
  ) {
    // Check the geometry a reader receives, including two-decimal rounding.
    // A small positive native content width must not become zero on export.
    // Integer hundredths also avoid cancellation when subtracting cumulative
    // offsets, e.g. (240.02 - 240) must equal twice a 0.01 pt margin exactly.
    BigInt hundredths(double points) =>
        BigInt.parse(points.toStringAsFixed(2).replaceFirst('.', ''));
    final offsets = <BigInt>[BigInt.zero];
    for (final width in table.grid) {
      final emitted = BigInt.tryParse(
        _OdtLayout._paragraphDecimal(width)?.replaceFirst('.', '') ?? '',
      );
      if (emitted == null || emitted <= BigInt.zero) {
        throw ArgumentError.value(
          width,
          'grid',
          'Editable Zotero ODT needs positive serialized column widths.',
        );
      }
      offsets.add(offsets.last + emitted);
    }
    final explicitColumns = BigInt.from(table.grid.length);
    BigInt offset(BigInt column) => column <= explicitColumns
        ? offsets[column.toInt()]
        : offsets.last + (column - explicitColumns) * BigInt.from(12000);
    for (var rowIndex = 0; rowIndex < table.rows.length; rowIndex++) {
      final row = table.rows[rowIndex];
      final rowInsets = rowPadding.at(rowIndex);
      var column = BigInt.from(row.gridBefore > 0 ? row.gridBefore : 0);
      for (final placement in cells.rows[rowIndex]) {
        final end = column + BigInt.from(placement.columns);
        if (!placement.covered) {
          final padding = placement.cell.resolveInsets(
            rowInsets,
            rightToLeft: table.properties.rightToLeft,
          );
          if (!_validCellInsets(padding)) {
            throw ArgumentError(
              'Editable Zotero ODT needs finite, nonnegative native cell margins.',
            );
          }
          final horizontal =
              hundredths(padding.left) + hundredths(padding.right);
          final width = offset(end) - offset(column);
          if (horizontal >= width) {
            throw ArgumentError.value(
              padding.horizontal,
              'cellMargin',
              'Editable Zotero ODT padding must leave positive serialized '
                  'content width in every visible cell.',
            );
          }
        }
        column = end;
      }
    }
  }

  static bool _validCellInsets(WmlTableCellInsets insets) => [
    insets.top,
    insets.right,
    insets.bottom,
    insets.left,
  ].every((side) => side.isFinite && side >= 0 && side * 20 <= 32767);

  static bool _emptyCoveredCell(WmlTableCell cell) => cell.blocks.every(
    (block) =>
        block is WmlParagraph &&
        block.properties.fieldInstruction == null &&
        block.properties.bookmarkName == null &&
        block.contentControlWrappers.isEmpty &&
        block.inlines.every(
          (inline) =>
              inline is WmlRun &&
              inline.text.isEmpty &&
              !inline.isAtomic &&
              inline.commentIds.isEmpty &&
              inline.hyperlink == null,
        ),
  );

  static void _writeCoveredCells(
    XmlWriter w,
    int count, {
    bool explicitPositions = false,
    String? middleStyle,
    String? lastStyle,
    List<({int length, String? style})>? partition,
  }) {
    if (count <= 0) return;
    void positions(int length, String? style) {
      if (length <= 0) return;
      final runs = explicitPositions ? length : 1;
      final repeat = explicitPositions ? 1 : length;
      for (var run = 0; run < runs; run++) {
        w.writeEmptyElement(
          'covered-table-cell',
          prefix: 'table',
          attributes: {
            'table:style-name': ?style,
            if (repeat > 1) 'table:number-columns-repeated': '$repeat',
          },
        );
      }
    }

    if (partition != null) {
      for (final run in partition) {
        positions(run.length, run.style);
      }
    } else if (middleStyle == lastStyle) {
      positions(count, middleStyle);
    } else {
      positions(count - 1, middleStyle);
      positions(1, lastStyle);
    }
  }

  static void _writeOmittedCells(XmlWriter w, BigInt count) {
    if (count <= BigInt.zero) return;
    w.writeStartElement('table-cell', prefix: 'table');
    if (count > BigInt.one) {
      w.writeAttribute('table:number-columns-repeated', '$count');
    }
    _writePlainParagraph(w, '');
    w.writeEndElement();
  }

  static void _writeFrame(XmlWriter w, WmlFrame frame, _OdtLayout layout) {
    w.writeStartElement('frame', prefix: 'draw');
    w.writeAttribute('text:anchor-type', 'paragraph');
    w.writeAttribute('draw:style-name', layout.pageFrameStyle(frame));
    w.writeAttribute('svg:x', '${frame.x.toStringAsFixed(2)}pt');
    w.writeAttribute('svg:y', '${frame.y.toStringAsFixed(2)}pt');
    w.writeAttribute('svg:width', '${frame.width.toStringAsFixed(2)}pt');
    w.writeAttribute('svg:height', '${frame.height.toStringAsFixed(2)}pt');
    if (frame.fillColor case final fill?) {
      w.writeAttribute('draw:fill-color', '#${fill.toLowerCase()}');
    }
    w.writeStartElement('text-box', prefix: 'draw');
    final notesAllowed = layout.noteBodiesAllowed;
    layout.noteBodiesAllowed = false;
    try {
      layout.withStory(() => _writeBlocks(w, frame.blocks, layout));
    } finally {
      layout.noteBodiesAllowed = notesAllowed;
    }
    w.writeEndElement();
    w.writeEndElement();
  }

  static ({
    String style,
    ({PictureWrapOutline outline, ImageSize raster})? contour,
  })?
  _floatingPicture(OfficeVisual visual, _OdtLayout layout) {
    if (!visual.isPicture ||
        visual.imageBytes?.isNotEmpty != true ||
        !visual.offsetX.isFinite ||
        visual.offsetX.abs() > 4000 ||
        !visual.offsetY.isFinite ||
        visual.offsetY.abs() > 4000) {
      return null;
    }
    final contour = _pictureContour(visual);
    final style = layout.floatingPictureStyle(
      visual.picture,
      contour: contour != null,
      inTableCell: layout.inTableCell,
    );
    return style == null ? null : (style: style, contour: contour);
  }

  static ({PictureWrapOutline outline, ImageSize raster})? _pictureContour(
    OfficeVisual visual,
  ) {
    final adjustment = visual.picture;
    if (adjustment.wrap != PictureWrap.tight &&
        adjustment.wrap != PictureWrap.through) {
      return null;
    }
    final raster = ImageFit.readSize(visual.imageBytes!);
    if (raster == null) return null;
    const extent = PictureWrapOutline.extent;
    final outline = PictureWrapOutline.manual(
      adjustment.wrapOutline?.points ??
          const [
            (x: 0, y: 0),
            (x: extent, y: 0),
            (x: extent, y: extent),
            (x: 0, y: extent),
          ],
    );
    return outline == null ? null : (outline: outline, raster: raster);
  }

  static void _writeVisual(
    XmlWriter w,
    OfficeVisual visual,
    _OdtLayout layout, {
    bool inline = false,
    String? floatingStyle,
    ({PictureWrapOutline outline, ImageSize raster})? contour,
  }) {
    final bytes = visual.imageBytes;
    if (bytes != null && bytes.isNotEmpty) {
      final path = layout.addMedia(bytes);
      w.writeStartElement('frame', prefix: 'draw');
      final lineRelative =
          visual.picture.verticalReference == PictureVerticalReference.line;
      final characterAnchored =
          visual.picture.followsAnchorLine &&
          (visual.picture.verticalReference !=
                  PictureVerticalReference.paragraph ||
              visual.picture.anchorToCharacter);
      w.writeAttribute(
        'text:anchor-type',
        floatingStyle == null
            ? 'as-char'
            : characterAnchored
            ? 'char'
            : 'paragraph',
      );
      final adjustment = visual.picture;
      final style =
          floatingStyle ??
          (visual.isPicture ? layout.inlinePictureStyle(adjustment) : null);
      if (style != null) w.writeAttribute('draw:style-name', style);
      final rotation = adjustment.rotationDeg.remainder(360);
      final inlineRotation = inline && floatingStyle == null;
      if (rotation.isFinite &&
          rotation != 0 &&
          (inlineRotation || floatingStyle != null)) {
        final radians = rotation * math.pi / 180;
        final cosine = math.cos(radians);
        final sine = math.sin(radians);
        final cx = visual.width / 2;
        final cy = visual.height / 2;
        final angle = (-radians).toStringAsFixed(13);
        if (inlineRotation) {
          // An as-character frame is positioned by the text baseline.
          // Rotate about the frame center without translating its anchor.
          w.writeAttribute(
            'draw:transform',
            'translate (${(-cx).toStringAsFixed(6)}pt ${(-cy).toStringAsFixed(6)}pt) '
                'rotate ($angle) '
                'translate (${cx.toStringAsFixed(6)}pt ${cy.toStringAsFixed(6)}pt)',
          );
        } else {
          // An aligned axis gets its position from the graphic style.
          final offsetX = adjustment.horizontalAlignment == null
              ? visual.offsetX
              : 0;
          final offsetY = adjustment.verticalAlignment == null
              ? visual.offsetY
              : 0;
          final x = offsetX + cx - cosine * cx + sine * cy;
          final y = offsetY + cy - sine * cx - cosine * cy;
          w.writeAttribute(
            'draw:transform',
            'rotate ($angle) '
                'translate (${x.toStringAsFixed(6)}pt ${y.toStringAsFixed(6)}pt)',
          );
        }
      } else if (floatingStyle != null) {
        if (adjustment.horizontalAlignment == null) {
          w.writeAttribute('svg:x', '${visual.offsetX.toStringAsFixed(2)}pt');
        }
        if (adjustment.verticalAlignment == null) {
          final offsetY = lineRelative && visual.offsetY != 0
              ? -visual.offsetY
              : visual.offsetY;
          w.writeAttribute('svg:y', '${offsetY.toStringAsFixed(2)}pt');
        }
      }
      w.writeAttribute('draw:name', layout.pictureName(visual.title));
      w.writeAttribute('svg:width', '${visual.width.toStringAsFixed(2)}pt');
      w.writeAttribute('svg:height', '${visual.height.toStringAsFixed(2)}pt');
      w.writeEmptyElement(
        'image',
        prefix: 'draw',
        attributes: {'xlink:href': path, 'xlink:type': 'simple'},
      );
      if (contour != null) {
        const extent = PictureWrapOutline.extent;
        w.writeEmptyElement(
          'contour-polygon',
          prefix: 'draw',
          attributes: {
            'svg:width': '${contour.raster.widthPx}px',
            'svg:height': '${contour.raster.heightPx}px',
            'svg:viewBox': '0 0 $extent $extent',
            'draw:recreate-on-edit': 'false',
            'draw:points': contour.outline.points
                .take(contour.outline.points.length - 1)
                .map((point) => '${point.x},${point.y}')
                .join(' '),
          },
        );
      }
      if (visual.picture.altTitle.isNotEmpty) {
        w.writeStartElement('title', prefix: 'svg');
        w.writeText(visual.picture.altTitle);
        w.writeEndElement();
      }
      if (visual.picture.altDescription.isNotEmpty) {
        w.writeStartElement('desc', prefix: 'svg');
        w.writeText(visual.picture.altDescription);
        w.writeEndElement();
      }
      w.writeEndElement();
    } else if (_chartObject(visual, layout) case final path?) {
      if (!inline) w.writeStartElement('p', prefix: 'text');
      w.writeStartElement('frame', prefix: 'draw');
      w.writeAttribute('text:anchor-type', 'as-char');
      w.writeAttribute(
        'draw:name',
        layout.pictureName(visual.title.isEmpty ? 'Chart' : visual.title),
      );
      w.writeAttribute('svg:width', '${visual.width.toStringAsFixed(2)}pt');
      w.writeAttribute('svg:height', '${visual.height.toStringAsFixed(2)}pt');
      w.writeEmptyElement(
        'object',
        prefix: 'draw',
        attributes: {
          'xlink:href': './$path',
          'xlink:type': 'simple',
          'xlink:show': 'embed',
          'xlink:actuate': 'onLoad',
        },
      );
      w.writeEndElement();
      if (!inline) w.writeEndElement();
    } else if (inline) {
      writeOdfText(w, visual.title);
    } else {
      _writePlainParagraph(w, visual.title);
    }
  }

  /// The path of the chart of [visual], or null if it is none.
  static String? _chartObject(OfficeVisual visual, _OdtLayout layout) {
    if (!visual.isChart || (visual.points.isEmpty && visual.source == null)) {
      return null;
    }
    final source = NativeCharts.portable(visual, rtl: false);
    final xml = OdsCharts.writeAlone(
      SheetDrawingIo.withInheritedLooks(source.xml),
      width: visual.width,
      height: visual.height,
      titled: source.native || visual.title.isNotEmpty,
      ink: visual.chart.ink,
      framed: visual.chart.ground == null,
    );
    if (xml == null) return null;
    final path = 'Object ${layout.objects.length + 1}';
    layout.objects[path] = xml;
    return path;
  }

  static void _writePlainParagraph(XmlWriter w, String text) {
    w.writeStartElement('p', prefix: 'text');
    if (text.isNotEmpty) writeOdfText(w, text);
    w.writeEndElement();
  }

  static String _manifestXml(List<String> media, Iterable<String> objects) {
    final w = XmlWriter();
    w.writeStartDocument();
    w.writeStartElement(
      'manifest',
      prefix: 'manifest',
      namespaceUri: 'urn:oasis:names:tc:opendocument:xmlns:manifest:1.0',
    );
    w.writeAttribute('manifest:version', '1.3');
    void entry(String path, String type) {
      w.writeEmptyElement(
        'file-entry',
        prefix: 'manifest',
        attributes: {'manifest:full-path': path, 'manifest:media-type': type},
      );
    }

    entry('/', _mime);
    entry('content.xml', 'text/xml');
    entry('styles.xml', 'text/xml');
    entry('meta.xml', 'text/xml');
    for (final path in media) {
      entry(path, _mediaType(path));
    }
    for (final path in objects) {
      entry('$path/', OdsCharts.mime);
      entry('$path/content.xml', 'text/xml');
    }
    w.writeEndElement();
    return w.toXml();
  }

  static String _metaXml(
    WmlDocument document, {
    OdtWriterZoteroPlan? zotero,
    bool noteStartOffsets = false,
  }) {
    final w = XmlWriter();
    w.writeStartDocument();
    w.writeStartElement('document-meta', prefix: 'office');
    _namespaces(w);
    w.writeAttribute('office:version', '1.3');
    w.writeStartElement('meta', prefix: 'office');
    void value(String tag, String prefix, String text) {
      if (text.isEmpty) return;
      w.writeStartElement(tag, prefix: prefix);
      w.writeText(text);
      w.writeEndElement();
    }

    value('title', 'dc', document.properties.title);
    value('subject', 'dc', document.properties.subject);
    value('creator', 'dc', document.properties.creator);
    value('description', 'dc', document.properties.description);
    value('keyword', 'meta', document.properties.keywords);
    value('initial-creator', 'meta', document.properties.creator);
    value('creation-date', 'meta', document.properties.createdIso);
    value('date', 'dc', document.properties.modifiedIso);
    value(
      'generator',
      'meta',
      noteStartOffsets ? odtZoteroNoteOffsetGenerator : 'CrispOffice',
    );
    zotero?.writePreferences(w);
    WordAiOriginIo.writeOdt(document, w);
    w.writeEndElement();
    w.writeEndElement();
    return w.toXml();
  }

  static String _mediaType(String path) =>
      OfficeMedia.named(path)?.mime ?? 'application/octet-stream';
}

/// Infers vertical ownership only for exactly aligned, consecutive cells.
///
/// Like WordTable's logical addressing, a continuation must have the same
/// logical start and column span as its predecessor. An orphan or mismatched
/// continuation stays visible as an ordinary cell, rather than hiding its
/// content under an unrelated anchor. Invalid row metadata breaks all chains
/// through that row. Known row omissions retain their logical positions.
///
/// Storage and iteration are proportional to physical cells, not authored
/// column spans. BigInt offsets prevent cumulative span overflow on VM and web.
class _OdtTableCells {
  _OdtTableCells(WmlTable table)
    : columnCount = BigInt.from(table.grid.isEmpty ? 1 : table.grid.length) {
    var previous = <(BigInt, int), _OdtTableCell>{};
    for (final (rowIndex, row) in table.rows.indexed) {
      final placements = <_OdtTableCell>[];
      rows.add(placements);
      final valid =
          row.gridBefore >= 0 &&
          row.gridAfter >= 0 &&
          row.cells.every((cell) => cell.gridSpan > 0);
      final current = <(BigInt, int), _OdtTableCell>{};
      var column = BigInt.from(row.gridBefore > 0 ? row.gridBefore : 0);
      for (final cell in row.cells) {
        final span = cell.gridSpan > 0 ? cell.gridSpan : 1;
        final placement = _OdtTableCell(
          span,
          cell,
          rowIndex,
          placements.length,
        );
        placements.add(placement);
        final key = (column, span);
        if (valid) {
          if (cell.vMerge == WmlVMerge.restart) {
            current[key] = placement;
          } else if (cell.vMerge == WmlVMerge.cont) {
            final anchor = previous[key];
            if (anchor != null) {
              placement.covered = true;
              placement.owner = anchor;
              anchor.rows++;
              current[key] = anchor;
            }
          }
        }
        column += BigInt.from(span);
      }
      column += BigInt.from(row.gridAfter > 0 ? row.gridAfter : 0);
      rowWidths.add(column);
      if (column > columnCount) columnCount = column;
      previous = current;
    }
  }

  final rows = <List<_OdtTableCell>>[];
  final rowWidths = <BigInt>[];
  BigInt columnCount;
}

class _OdtTableCell {
  _OdtTableCell(this.columns, this.cell, this.row, this.column);

  final int columns;
  final WmlTableCell cell;
  final int row;
  final int column;
  _OdtTableCell? owner;
  int rows = 1;
  bool covered = false;
}

typedef _OdtBorderAttribute = ({String border, String? lineWidths});
typedef _OdtCoveredBorderRun = ({int length, List<_OdtBorderAttribute?> sides});
typedef _OdtBorderInterval = ({int start, int end});
typedef _OdtVerticalBorderNeighbor = ({
  _OdtTableCell fragment,
  _OdtTableCell facing,
  bool blocked,
});
typedef _OdtVerticalBorderChange = ({
  _OdtBorderAttribute? before,
  _OdtBorderAttribute? after,
  Set<WmlTableCell>? blocked,
});
typedef _OdtRowBorderCell = ({
  BigInt start,
  BigInt end,
  _OdtTableCell placement,
});

/// The visible stroke and explicit off state on each physical cell side.
final class _OdtTableBorderStyles {
  _OdtTableBorderStyles(
    WmlTable table,
    _OdtTableCells placements, {
    required bool editable,
  }) {
    final props = table.properties;
    late final inherited = _stroke(
      props.borderWidth,
      props.borderColor,
      props.borderStyle,
      editable,
    );
    late final inheritedSides = List<_OdtBorderAttribute?>.filled(
      OdtTableBorder.edges.length,
      props.borders ? inherited : null,
    );
    _OdtBorderAttribute explicitStroke(WmlCellBorder? ink) => ink == null
        ? inherited
        : _stroke(
            ink.width ?? props.borderWidth,
            ink.color ?? props.borderColor,
            ink.style,
            editable,
          );
    List<_OdtBorderAttribute?> cellSides(
      WmlTableCell cell,
      List<_OdtBorderAttribute?> defaults,
      Map<WmlCellEdge, WmlCellBorder> styled,
    ) {
      if (styled.isEmpty &&
          cell.borderTop == null &&
          cell.borderRight == null &&
          cell.borderBottom == null &&
          cell.borderLeft == null) {
        return defaults;
      }
      final flags = [
        cell.borderTop,
        cell.borderRight,
        cell.borderBottom,
        cell.borderLeft,
      ];
      return [
        for (final (index, edge) in OdtTableBorder.edges.indexed)
          switch (WordTableBorderCascade.visible(styled[edge]) ??
              flags[index]) {
            false => _off,
            null => defaults[index],
            true => explicitStroke(styled[edge] ?? cell.borders[edge]),
          },
      ];
    }

    bool isTerminal(_OdtTableCell placement, _OdtTableCell owner) =>
        placement.row == owner.row + owner.rows - 1;
    var visible = false;
    final borderCascade = WordTableBorderCascade(table);
    final spaced = table.rows.any(
      (row) => WordTable.cellSpacingTwips(table, row: row) != 0,
    );
    final projectConditional = !editable && borderCascade.active;
    final projectSuppression = !editable && !props.separateCellBorders;
    final suppressed = <WmlTableCell, int>{};
    final splitSuppression = <(WmlTableCell, int), List<_OdtBorderInterval>>{};
    final continuationStyles =
        <WmlTableCell, Map<WmlCellEdge, WmlCellBorder>>{};
    final terminalStyle = <WmlTableCell, WmlCellBorder>{};
    if (borderCascade.active) {
      for (final row in placements.rows) {
        for (final placement in row) {
          final owner = placement.owner;
          if (owner == null) continue;
          final resolved = borderCascade.continuationAt(
            placement.row,
            placement.column,
            originRow: owner.row,
            originColumn: owner.column,
            terminal: isTerminal(placement, owner),
          );
          if (resolved.isEmpty) continue;
          continuationStyles[placement.cell] = resolved;
          // A uniform ODF bottom stroke belongs on the spanning owner.
          if (resolved[WmlCellEdge.bottom] case final bottom?) {
            terminalStyle[owner.cell] = bottom;
          }
        }
      }
    }

    for (final row in placements.rows) {
      for (final placement in row) {
        final cell = placement.cell;
        final owner = placement.owner;
        final defaults = owner == null
            ? inheritedSides
            : styles[owner.cell] ??
                  cellSides(owner.cell, inheritedSides, const {});
        final terminal = owner != null && isTerminal(placement, owner);
        var styled = owner == null
            ? borderCascade.at(placement.row, placement.column)
            : continuationStyles[cell] ?? const <WmlCellEdge, WmlCellBorder>{};
        if (terminalStyle[cell] case final bottom?) {
          styled = {...styled, WmlCellEdge.bottom: bottom};
        }
        var sides = cellSides(cell, defaults, styled);
        final terminalEdge = owner == null ? placement.rows == 1 : terminal;
        List<WordTableBorderSection> sections(bool top) {
          if (placement.columns < 2 || (top ? owner != null : !terminalEdge)) {
            return const [];
          }
          final authored = top
              ? cell.topBorderSections
              : cell.bottomBorderSections;
          if (authored.isNotEmpty) {
            // Covered slots consume a complete partition. An unstyled gap
            // inherits the base stroke and still occupies its grid interval.
            final partition = <WordTableBorderSection>[];
            var next = 0;
            for (final section in authored) {
              final start = section.start.clamp(next, placement.columns);
              final end = section.end.clamp(start, placement.columns);
              if (end == start) continue;
              if (start > next) {
                partition.add((start: next, end: start, border: null));
              }
              partition.add((start: start, end: end, border: section.border));
              next = end;
            }
            if (next < placement.columns) {
              partition.add((
                start: next,
                end: placement.columns,
                border: null,
              ));
            }
            return partition;
          }
          if (!projectConditional) return const [];
          if (!top &&
              owner != null &&
              owner.cell.borderBottom != null &&
              owner.cell.borders[WmlCellEdge.bottom]?.style != 'none') {
            return const [];
          }
          return borderCascade.horizontalSections(
            placement.row,
            placement.column,
            top: top,
          );
        }

        final topSections = sections(true);
        final bottomSections = sections(false);
        if (projectSuppression) {
          var mask = 0;
          for (final (index, edge) in OdtTableBorder.edges.indexed) {
            final direct = switch (edge) {
              WmlCellEdge.top => cell.borderTop,
              WmlCellEdge.right => cell.borderRight,
              WmlCellEdge.bottom => cell.borderBottom,
              WmlCellEdge.left => cell.borderLeft,
            };
            final enabled =
                WordTableBorderCascade.visible(styled[edge]) ?? direct;
            if (owner != null && (index == 0 || index == 2 && !terminal)) {
              continue;
            }
            if (owner != null && enabled == null) {
              mask |= (suppressed[owner.cell] ?? 0) & (1 << index);
            } else if (enabled == false &&
                (styled[edge] ?? cell.borders[edge])?.style != 'none') {
              mask |= 1 << index;
            }
          }
          for (final (side, sections) in [
            (0, topSections),
            (2, bottomSections),
          ]) {
            if (sections.isEmpty) continue;
            mask &= ~(1 << side);
            final intervals = [
              for (final section in sections)
                if (section.border?.style == 'nil')
                  (start: section.start, end: section.end),
            ];
            if (intervals.isNotEmpty) {
              splitSuppression[(cell, side)] = intervals;
            }
          }
          if (mask != 0) suppressed[cell] = mask;
        }
        if (topSections.isNotEmpty || bottomSections.isNotEmpty) {
          if (editable) {
            throw UnsupportedError(
              'Editable ODT cannot carry split border strokes through DOCX.',
            );
          }
          final tailSide = props.rightToLeft ? 3 : 1;
          final tail =
              owner != null &&
                  (sides[tailSide] ?? _off) != (defaults[tailSide] ?? _off)
              ? sides[tailSide]
              : null;
          _OdtBorderAttribute stroke(WmlCellBorder? ink, bool top) {
            final visible =
                WordTableBorderCascade.visible(ink) ??
                (top ? cell.borderTop : cell.borderBottom) ??
                props.borders;
            return visible
                ? explicitStroke(
                    ink ??
                        cell.borders[top
                            ? WmlCellEdge.top
                            : WmlCellEdge.bottom],
                  )
                : _off;
          }

          final runs = <_OdtCoveredBorderRun>[];
          var topIndex = 0;
          var bottomIndex = 0;
          var start = 0;
          final tailStart = placement.columns - 1;
          while (start < placement.columns) {
            final top = topSections.isEmpty ? null : topSections[topIndex];
            final bottom = bottomSections.isEmpty
                ? null
                : bottomSections[bottomIndex];
            var end = math.min(
              top?.end ?? placement.columns,
              bottom?.end ?? placement.columns,
            );
            if (tail != null && start < tailStart) {
              end = math.min(end, tailStart);
            }
            final topStroke = top == null ? null : stroke(top.border, true);
            final bottomStroke = bottom == null
                ? null
                : stroke(bottom.border, false);
            final coveredStart = math.max(start, 1);
            if (end > coveredStart) {
              runs.add((
                length: end - coveredStart,
                sides: [topStroke, null, bottomStroke, null]
                  ..[tailSide] = start == tailStart ? tail : null,
              ));
            }
            visible |=
                topStroke != null && topStroke != _off ||
                bottomStroke != null && bottomStroke != _off;
            if (top?.end == end) topIndex++;
            if (bottom?.end == end) bottomIndex++;
            start = end;
          }
          coveredRuns[cell] = runs;
          sides = List<_OdtBorderAttribute?>.of(sides);
          if (topSections.isNotEmpty) {
            sides[0] = stroke(topSections.first.border, true);
          }
          if (bottomSections.isNotEmpty) {
            sides[2] = stroke(bottomSections.first.border, false);
          }
          if (owner != null) sides[tailSide] = defaults[tailSide];
        } else if (owner != null) {
          bool differs(int index) =>
              (sides[index] ?? _off) != (defaults[index] ?? _off);
          for (final (index, edge) in OdtTableBorder.edges.indexed) {
            if (editable &&
                differs(index) &&
                !OdtTableBorder.canOverrideCoveredEdge(
                  edge,
                  terminal: terminal,
                )) {
              throw UnsupportedError(
                'Editable ODT cannot preserve this covered-cell border.',
              );
            }
          }
          if (placement.columns > 1) {
            final tailSide = props.rightToLeft ? 3 : 1;
            final tail = differs(tailSide) ? sides[tailSide] : null;
            final bottom = terminal && differs(2) ? sides[2] : null;
            if (tail != null || bottom != null) {
              coveredTail[cell] = (
                middle: bottom == null ? null : [null, null, bottom, null],
                last: [null, null, bottom, null]..[tailSide] = tail,
              );
              visible |= [
                tail,
                bottom,
              ].any((stroke) => stroke != null && stroke != _off);
              // The first covered position owns the logical leading side.
              sides = List<_OdtBorderAttribute?>.of(sides)
                ..[tailSide] = defaults[tailSide];
            }
          }
        }
        visible |= sides.any((side) => side != null && side != _off);
        if (sides.any((side) => side != null)) styles[cell] = sides;
      }
    }
    if (suppressed.isNotEmpty || splitSuppression.isNotEmpty) {
      _projectSuppressedBorders(
        table,
        placements,
        suppressed,
        splitSuppression,
      );
    }
    model = props.separateCellBorders || spaced
        ? 'separating'
        : visible
        ? 'collapsing'
        : null;
    collapseUnspacedRows = spaced && !props.separateCellBorders;
  }

  // ODF collapses competing strokes by width. Turn off the opposing
  // stroke for the shared portion of each suppressed Word edge.
  void _projectSuppressedBorders(
    WmlTable table,
    _OdtTableCells placements,
    Map<WmlTableCell, int> suppressed,
    Map<(WmlTableCell, int), List<_OdtBorderInterval>> splitSuppression,
  ) {
    final rtl = table.properties.rightToLeft;
    final leading = rtl ? 1 : 3;
    final trailing = rtl ? 3 : 1;
    bool blocks(WmlTableCell cell, int side) =>
        (suppressed[cell] ?? 0) & (1 << side) != 0;

    final sideNeighbors =
        <(_OdtTableCell, int), List<_OdtVerticalBorderNeighbor>>{};
    void projectSide(
      _OdtTableCell source,
      int side,
      _OdtTableCell target,
      int opposite,
    ) {
      final blocked = blocks(source.cell, side);
      final anchor = target.owner ?? target;
      if (anchor.rows == 1) {
        final stroke = styles[target.cell]?[opposite];
        if (blocked && stroke != null && stroke != _off) {
          _setSide(target.cell, opposite, _off);
        }
      } else {
        (sideNeighbors[(anchor, opposite)] ??= []).add((
          fragment: target,
          facing: source,
          blocked: blocked,
        ));
      }
    }

    final changedTops = <_OdtTableCell>{};
    final changedBottoms = <_OdtTableCell, _OdtTableCell>{};
    void markChanged(_OdtTableCell placement, int side) {
      if (side == 0 && placement.rows > 1) changedTops.add(placement);
      final owner = placement.owner;
      if (side == 2 && owner != null) changedBottoms[owner] = placement;
    }

    var previous = <_OdtRowBorderCell>[];
    for (final (rowIndex, row) in placements.rows.indexed) {
      final sourceRow = table.rows[rowIndex];
      final tops = <_OdtRowBorderCell>[];
      final bottoms = <_OdtRowBorderCell>[];
      if (WordTable.cellSpacingTwips(table, row: sourceRow) == 0) {
        var column = BigInt.from(WordTable.omittedBefore(sourceRow));
        _OdtTableCell? preceding;
        for (final placement in row) {
          final end = column + BigInt.from(placement.columns);
          if (preceding != null) {
            projectSide(preceding, trailing, placement, leading);
            projectSide(placement, leading, preceding, trailing);
          }
          preceding = placement;
          final interval = (start: column, end: end, placement: placement);
          final owner = placement.owner;
          if (owner == null) tops.add(interval);
          final anchor = owner ?? placement;
          if (rowIndex == anchor.row + anchor.rows - 1) {
            bottoms.add(interval);
          }
          column = end;
        }
      }

      final cuts = <(_OdtRowBorderCell, int), List<_OdtBorderInterval>>{};
      final neighbors = <(_OdtRowBorderCell, int), List<_OdtRowBorderCell>>{};
      final cursors = <(WmlTableCell, int), int>{};

      void recordOverlap(
        _OdtRowBorderCell source,
        int sourceSide,
        _OdtRowBorderCell target,
        int targetSide,
        BigInt start,
        BigInt end,
      ) {
        final key = (target, targetSide);
        if (target.placement.columns > 1) {
          (neighbors[key] ??= []).add(source);
        }
        final cell = source.placement.cell;
        void cut(BigInt from, BigInt to) {
          final interval = (
            start: (from - target.start).toInt(),
            end: (to - target.start).toInt(),
          );
          final spans = cuts[key] ??= [];
          if (spans.isNotEmpty && spans.last.end == interval.start) {
            spans.last = (start: spans.last.start, end: interval.end);
          } else {
            spans.add(interval);
          }
        }

        if (blocks(cell, sourceSide)) {
          if (sourceSide == 2) markChanged(source.placement, sourceSide);
          cut(start, end);
          return;
        }
        final sourceKey = (cell, sourceSide);
        final segments = splitSuppression[sourceKey];
        if (segments == null) return;
        final localStart = (start - source.start).toInt();
        final localEnd = (end - source.start).toInt();
        var index = cursors[sourceKey] ?? 0;
        while (index < segments.length && segments[index].start < localEnd) {
          final segment = segments[index];
          if (segment.end > localStart) {
            if (sourceSide == 2) markChanged(source.placement, sourceSide);
            cut(
              source.start + BigInt.from(math.max(segment.start, localStart)),
              source.start + BigInt.from(math.min(segment.end, localEnd)),
            );
          }
          if (segment.end > localEnd) break;
          index++;
        }
        cursors[sourceKey] = index;
      }

      var upper = 0;
      var lower = 0;
      while (upper < previous.length && lower < tops.length) {
        final above = previous[upper];
        final below = tops[lower];
        final start = above.start > below.start ? above.start : below.start;
        final end = above.end < below.end ? above.end : below.end;
        if (start < end) {
          recordOverlap(above, 2, below, 0, start, end);
          recordOverlap(below, 0, above, 2, start, end);
        }
        if (above.end <= below.end) upper++;
        if (below.end <= above.end) lower++;
      }
      for (final MapEntry(key: (target, side), value: spans) in cuts.entries) {
        final placement = target.placement;
        markChanged(placement, side);
        if (_moveRemainingStroke(
          target,
          side,
          spans,
          neighbors[(target, side)],
          markChanged,
        )) {
          continue;
        }
        _clipHorizontalBorder(placement.cell, placement.columns, side, spans);
      }
      previous = bottoms;
    }
    // ODF readers take the outside edges from the spanning owner. Remove
    // inherited interior top/bottom attributes before changing that base.
    for (final MapEntry(key: owner, value: terminal)
        in changedBottoms.entries) {
      _setSide(owner.cell, 2, styles[terminal.cell]?[2]);
    }
    if (changedTops.isNotEmpty || changedBottoms.isNotEmpty) {
      for (final row in placements.rows) {
        for (final placement in row) {
          final owner = placement.owner;
          if (owner == null) continue;
          if (changedTops.contains(owner)) _setSide(placement.cell, 0, null);
          final terminal = changedBottoms[owner];
          if (terminal != null && !identical(placement, terminal)) {
            _setSide(placement.cell, 2, null);
          }
        }
      }
    }
    _projectVerticalSides(placements, sideNeighbors, leading, trailing);
  }

  void _projectVerticalSides(
    _OdtTableCells placements,
    Map<(_OdtTableCell, int), List<_OdtVerticalBorderNeighbor>> sideNeighbors,
    int leading,
    int trailing,
  ) {
    final changes = <(_OdtTableCell, int), _OdtVerticalBorderChange>{};
    for (final MapEntry(key: (anchor, side), value: neighbors)
        in sideNeighbors.entries) {
      final blocked = {
        for (final edge in neighbors)
          if (edge.blocked) edge.fragment.cell,
      };
      if (blocked.isEmpty) continue;
      final before = styles[anchor.cell]?[side];
      if (blocked.length == anchor.rows) {
        changes[(anchor, side)] = (before: before, after: _off, blocked: null);
        continue;
      }
      final opposite = side == leading ? trailing : leading;
      final recipients =
          before == null ||
              before == _off ||
              !_canMoveStroke(before) ||
              neighbors.length != anchor.rows
          ? null
          : _verticalStrokeRecipients(neighbors, before, side, opposite);
      if (recipients != null) {
        changes[(anchor, side)] = (before: before, after: _off, blocked: null);
        for (final recipient in recipients) {
          changes[(recipient, opposite)] = (
            before: styles[recipient.cell]?[opposite],
            after: before,
            blocked: null,
          );
        }
      } else {
        changes[(anchor, side)] = (
          before: before,
          after: blocked.contains(anchor.cell) ? _off : before,
          blocked: blocked,
        );
      }
    }
    if (changes.isEmpty) return;
    for (final row in placements.rows) {
      for (final placement in row) {
        final owner = placement.owner;
        for (final side in [leading, trailing]) {
          final change = changes[(owner ?? placement, side)];
          if (change == null) continue;
          if (owner == null) {
            _setSide(placement.cell, side, change.after);
            continue;
          }
          final blocked = change.blocked;
          final stroke = blocked == null
              ? change.after
              : blocked.contains(placement.cell)
              ? _off
              : _verticalStroke(placement.cell, side) ?? change.before;
          _setContinuationSide(
            placement,
            side,
            stroke == change.after ? null : stroke,
            trailing: side == trailing,
          );
        }
      }
    }
  }

  // An opposing merge can carry the stroke if every row that it covers
  // corresponds to a surviving segment and its existing ink is compatible.
  Iterable<_OdtTableCell>? _verticalStrokeRecipients(
    List<_OdtVerticalBorderNeighbor> neighbors,
    _OdtBorderAttribute stroke,
    int side,
    int opposite,
  ) {
    final recipients = <_OdtTableCell, int>{};
    for (final edge in neighbors) {
      if (edge.blocked) continue;
      final facing = edge.facing;
      final recipient = facing.owner ?? facing;
      final ink = _verticalStroke(facing.cell, opposite);
      if (_verticalStroke(edge.fragment.cell, side) != stroke ||
          (ink != null && ink != _off && ink != stroke)) {
        return null;
      }
      recipients[recipient] = (recipients[recipient] ?? 0) + 1;
    }
    return recipients.entries.every((entry) => entry.key.rows == entry.value)
        ? recipients.keys
        : null;
  }

  _OdtBorderAttribute? _verticalStroke(WmlTableCell cell, int side) =>
      coveredRuns[cell]?.last.sides[side] ??
      coveredTail[cell]?.last[side] ??
      styles[cell]?[side];

  // Trailing overrides on a compound continuation belong to the final
  // covered column, even when preceding slots share a repeated style.
  void _setContinuationSide(
    _OdtTableCell placement,
    int side,
    _OdtBorderAttribute? stroke, {
    required bool trailing,
  }) {
    final cell = placement.cell;
    if (!trailing || placement.columns == 1) {
      _setSide(cell, side, stroke);
      return;
    }
    _setSide(cell, side, null);
    if (coveredRuns[cell] case final runs?) {
      final last = runs.last;
      if (last.sides[side] == stroke) return;
      final sides = List.of(last.sides)..[side] = stroke;
      if (last.length == 1) {
        runs[runs.length - 1] = (length: 1, sides: sides);
      } else {
        runs[runs.length - 1] = (length: last.length - 1, sides: last.sides);
        runs.add((length: 1, sides: sides));
      }
    } else {
      final tail = coveredTail[cell];
      if (tail?.last[side] == stroke) return;
      coveredTail[cell] = (
        middle: tail?.middle,
        last: List.of(tail?.last ?? const [null, null, null, null])
          ..[side] = stroke,
      );
    }
  }

  void _setSide(WmlTableCell cell, int side, _OdtBorderAttribute? stroke) {
    final sides = styles[cell];
    if (sides?[side] == stroke) return;
    styles[cell] = List.of(sides ?? const [null, null, null, null])
      ..[side] = stroke;
  }

  // Moving an asymmetric double to the opposing side reverses its appearance.
  static bool _canMoveStroke(_OdtBorderAttribute stroke) {
    final widths = stroke.lineWidths?.split(' ');
    return widths == null || widths.first == widths.last;
  }

  // Some readers paint only the opening cell's stroke across a merged edge.
  // Place its surviving stroke on smaller opposing cells when their edges tile
  // the complete span and have compatible, uniform border styles.
  bool _moveRemainingStroke(
    _OdtRowBorderCell target,
    int side,
    List<_OdtBorderInterval> cuts,
    List<_OdtRowBorderCell>? neighbors,
    void Function(_OdtTableCell, int) markChanged,
  ) {
    final cell = target.placement.cell;
    final sides = styles[cell];
    final stroke = sides?[side];
    if (stroke == null ||
        stroke == _off ||
        !_canMoveStroke(stroke) ||
        coveredRuns[cell]?.any((run) => run.sides[side] != null) == true ||
        neighbors == null ||
        neighbors.length < 2) {
      return false;
    }

    final otherSide = side == 0 ? 2 : 0;
    final recipients = <_OdtTableCell>[];
    var column = target.start;
    var cut = 0;
    for (final neighbor in neighbors) {
      if (neighbor.start != column || neighbor.end > target.end) return false;
      final start = (neighbor.start - target.start).toInt();
      final end = (neighbor.end - target.start).toInt();
      column = neighbor.end;
      while (cut < cuts.length && cuts[cut].end <= start) {
        cut++;
      }
      if (cut < cuts.length && cuts[cut].start < end) {
        if (cuts[cut].start > start || cuts[cut].end < end) return false;
        continue;
      }
      final other = neighbor.placement.cell;
      final ink = styles[other]?[otherSide];
      if ((ink != null && ink != _off && ink != stroke) ||
          coveredRuns[other]?.any((run) => run.sides[otherSide] != null) ==
              true ||
          coveredTail[other]?.last[otherSide] != null) {
        return false;
      }
      recipients.add(neighbor.placement);
    }
    if (column != target.end || recipients.isEmpty) return false;
    _clipHorizontalBorder(cell, target.placement.columns, side, [
      (start: 0, end: target.placement.columns),
    ]);
    for (final recipient in recipients) {
      markChanged(recipient, otherSide);
      _setSide(recipient.cell, otherSide, stroke);
    }
    return true;
  }

  void _clipHorizontalBorder(
    WmlTableCell cell,
    int columns,
    int side,
    List<_OdtBorderInterval> cuts,
  ) {
    final sides = styles[cell];
    final base = sides?[side];
    final cutOpening = cuts.first.start == 0;
    final opening = cutOpening && base != null ? _off : base;
    if (sides != null && base != opening) {
      styles[cell] = List.of(sides)..[side] = opening;
    }
    if (columns == 1) return;
    final tail = coveredTail.remove(cell);
    final existing =
        coveredRuns[cell] ??
        (tail == null
            ? null
            : [
                if (columns > 2)
                  (
                    length: columns - 2,
                    sides: tail.middle ?? const [null, null, null, null],
                  ),
                (length: 1, sides: tail.last),
              ]);
    if (existing == null && (base == null || base == _off)) return;
    final runs = <_OdtCoveredBorderRun>[];
    var start = 1;
    var cutIndex = 0;
    for (final run
        in existing ??
            [
              (length: columns - 1, sides: const [null, null, null, null]),
            ]) {
      final end = start + run.length;
      while (start < end) {
        while (cutIndex < cuts.length && cuts[cutIndex].end <= start) {
          cutIndex++;
        }
        final cut = cutIndex < cuts.length ? cuts[cutIndex] : null;
        final clipped = cut != null && cut.start <= start;
        final next = cut == null
            ? end
            : math.min(end, clipped ? cut.end : cut.start);
        final ink = run.sides[side] ?? base;
        final projected = clipped && ink != null ? _off : ink;
        final attributes = List<_OdtBorderAttribute?>.of(run.sides)
          ..[side] = projected == opening ? null : projected;
        if (runs.isNotEmpty &&
            attributes.indexed.every(
              (attribute) => runs.last.sides[attribute.$1] == attribute.$2,
            )) {
          runs.last = (
            length: runs.last.length + next - start,
            sides: attributes,
          );
        } else {
          runs.add((length: next - start, sides: attributes));
        }
        start = next;
      }
    }
    if (runs.length == 1 && runs.single.sides.every((side) => side == null)) {
      coveredRuns.remove(cell);
    } else {
      coveredRuns[cell] = runs;
    }
  }

  static const _OdtBorderAttribute _off = (border: 'none', lineWidths: null);

  static _OdtBorderAttribute _stroke(
    double width,
    String? color,
    String pattern,
    bool editable,
  ) {
    try {
      final doubleLine = WordTableDoubleBorder.forStyle(pattern);
      final stroke = OdtTableBorder(
        width,
        color ?? '000000',
        pattern: doubleLine != null
            ? 'double'
            : OdtTableBorder.fromNativePattern(pattern),
        doubleLine: doubleLine ?? WordTableDoubleBorder.equal,
        exactNativeWidth: editable,
      );
      return (border: stroke.odf, lineWidths: stroke.odfLineWidths);
    } on UnsupportedError {
      if (editable) rethrow;
      return (border: '0.5pt solid #000000', lineWidths: null);
    }
  }

  late final String? model;
  late final bool collapseUnspacedRows;
  final styles = Map<WmlTableCell, List<_OdtBorderAttribute?>>.identity();
  final coveredRuns = Map<WmlTableCell, List<_OdtCoveredBorderRun>>.identity();
  final coveredTail =
      Map<
        WmlTableCell,
        ({List<_OdtBorderAttribute?>? middle, List<_OdtBorderAttribute?> last})
      >.identity();
}

class _OdtNoteRecord {
  _OdtNoteRecord(this.id, this.label);

  final String id;
  final String label;
}

typedef _OdtNativeField = ({int end, String element, WmlRun cache});

class _OdtBookmarks {
  _OdtBookmarks(WmlDocument document)
    : _endStarts = WordBookmarks.pairedEndsForStories(_stories(document));

  final Map<WmlBookmarkBoundary, WmlBookmarkBoundary> _endStarts;
  final _emittedStarts = Set<WmlBookmarkBoundary>.identity();

  static Iterable<List<WmlParagraph>> _stories(WmlDocument document) sync* {
    yield* _blockStories(document.sections.expand((section) => section.blocks));
    for (final section in document.sections) {
      yield section.header;
      yield section.footer;
      yield section.firstHeader;
      yield section.firstFooter;
      yield section.evenHeader;
      yield section.evenFooter;
    }
    for (final note in [...document.footnotes, ...document.endnotes]) {
      yield* _blockStories(note.blocks);
    }
    for (final comment in document.comments) {
      yield comment.paragraphs;
    }
  }

  static Iterable<List<WmlParagraph>> _blockStories(
    Iterable<WmlBlock> blocks,
  ) sync* {
    final paragraphs = <WmlParagraph>[];
    final independent = <List<WmlBlock>>[];
    void visit(Iterable<WmlBlock> items) {
      for (final block in items) {
        switch (block) {
          case WmlParagraph():
            paragraphs.add(block);
          case WmlFrame():
            independent.add(block.blocks);
          case WmlTable():
            final grid = _OdtTableCells(block);
            for (var row = 0; row < block.rows.length; row++) {
              for (var col = 0; col < block.rows[row].cells.length; col++) {
                final cell = block.rows[row].cells[col];
                if (grid.rows[row][col].covered) {
                  // Hidden merged-cell payload uses withStory during export;
                  // it must neither consume nor invalidate body endpoints.
                  independent.add(cell.blocks);
                } else {
                  visit(cell.blocks);
                }
              }
            }
          case WmlContentControlBlock():
            visit(block.blocks);
          case WmlToc():
            if (block.title.isNotEmpty) paragraphs.add(block.titleParagraph);
            paragraphs.addAll(block.itemParagraphs);
          default:
            break;
        }
      }
    }

    visit(blocks);
    yield paragraphs;
    for (final story in independent) {
      yield* _blockStories(story);
    }
  }

  String? nameFor(WmlBookmarkBoundary marker) {
    final name = marker.name;
    if (marker.isStart) {
      if (name != null && name.isNotEmpty) _emittedStarts.add(marker);
      return name;
    }
    if (name != null && name.isNotEmpty) return name;
    final start = _endStarts[marker];
    // A structurally valid pair may start in content this bounded writer
    // omits, such as an unmodeled TOC cache. Never invent a visible orphan end.
    return start != null && _emittedStarts.contains(start) ? start.name : null;
  }
}

/// Note definitions and labels are independent of per-part style registries.
class _OdtNotes {
  _OdtNotes(this.document, {OdtWriterZoteroPlan? zotero}) {
    for (final endnote in [false, true]) {
      for (final note in endnote ? document.endnotes : document.footnotes) {
        if (note.endnote != endnote) continue;
        final key = (endnote, note.id);
        definitions[key] = definitions.containsKey(key) ? null : note;
        if (zotero?.hasFieldsInNote(note) == true) {
          _activeClasses.add(endnote);
        }
      }
    }
  }

  final WmlDocument document;
  final definitions = <(bool, int), WmlNote?>{};
  final emitted = <(bool, int), _OdtNoteRecord>{};
  final automaticCounts = <bool, int>{};
  final automaticFormats = <bool, String>{};
  final automaticStarts = <bool, int>{};
  final _activeClasses = <bool>{};

  bool get usesNoteStartOffsets => automaticStarts.values.any((v) => v != 1);

  late final numbering = WordNoteNumbering(
    document,
    emptyReferencesAreAutomatic: true,
    paragraphsForSection: (section) => _visibleParagraphs(section.blocks),
  );

  WmlNote? resolve(WmlRun reference) =>
      definitions[(reference.noteRefEndnote, reference.noteRefId!)];

  bool useAutomaticLabel(
    WmlRun reference,
    WmlNote note,
    String label,
    int expectedOrdinal,
  ) {
    if (!_activeClasses.contains(note.endnote)) {
      // Retain the ordinary writer's fixed-label treatment for note classes
      // without active references. Their custom marks do not consume counters.
      return !reference.noteRefCustomMark && label == '$expectedOrdinal';
    }
    final native = numbering.automaticNumberFor(note);
    final format = switch (native?.format) {
      'decimal' => '1',
      'lowerRoman' => 'i',
      'upperRoman' => 'I',
      _ => null,
    };
    final previousFormat = automaticFormats[note.endnote];
    final previousStart = automaticStarts[note.endnote];
    if (reference.noteRefCustomMark ||
        native == null ||
        format == null ||
        native.start < 1 ||
        native.start > odtNoteStartMaximum ||
        native.restart != 'continuous' ||
        native.number > 65535 ||
        native.number != native.start + expectedOrdinal - 1 ||
        numbering.referenceLabel(reference) != label ||
        WordNoteNumbering.formatLabel(native.number, native.format) != label ||
        (previousFormat != null && previousFormat != format) ||
        (previousStart != null && previousStart != native.start)) {
      throw UnsupportedError(
        'Editable Zotero ODT requires one continuous decimal or Roman note sequence with a start from 1 to 32768 per cited note class, with exact automatic labels.',
      );
    }
    automaticFormats[note.endnote] = format;
    automaticStarts[note.endnote] = native.start;
    return true;
  }

  String labelFor(WmlRun reference, WmlNote note) =>
      numbering.referenceLabel(reference) ??
      (reference.noteRefCustomMark
          ? ''
          : reference.text.isNotEmpty
          ? reference.text
          : numbering.labelFor(note));

  static Iterable<WmlParagraph> _visibleParagraphs(
    Iterable<WmlBlock> blocks,
  ) sync* {
    for (final block in blocks) {
      if (block is WmlParagraph) {
        yield block;
      } else if (block is WmlContentControlBlock) {
        yield* _visibleParagraphs(block.blocks);
      } else if (block is WmlTable) {
        final cells = _OdtTableCells(block);
        for (var row = 0; row < block.rows.length; row++) {
          for (
            var column = 0;
            column < block.rows[row].cells.length;
            column++
          ) {
            if (!cells.rows[row][column].covered) {
              yield* _visibleParagraphs(block.rows[row].cells[column].blocks);
            }
          }
        }
      }
      // Frames and master-page/note stories are outside the body sequence.
    }
  }
}

/// Comments use one definition/emission registry across body and master parts.
/// Visible main-body anchors take precedence over auxiliary stories, whose
/// first visible anchor otherwise emits the comment. Hidden/recursive anchors
/// do not consume it. Missing/ambiguous definitions leave source runs untouched.
class _OdtComments {
  _OdtComments(WmlDocument document) {
    for (final comment in document.comments) {
      definitions[comment.id] = definitions.containsKey(comment.id)
          ? null
          : comment;
    }
    for (final section in document.sections) {
      for (final paragraph in _OdtNotes._visibleParagraphs(section.blocks)) {
        for (final run in paragraph.inlines.whereType<WmlRun>()) {
          bodyAnchors.addAll(run.commentIds);
        }
      }
    }
  }

  final definitions = <int, WmlComment?>{};
  final emitted = <int>{};
  final bodyAnchors = <int>{};

  // XML Schema dateTime has stricter lexical/calendar constraints than
  // DateTime.parse, which accepts overflow dates and compact ISO forms.
  static final _dateTime = RegExp(
    r'^(-?)([0-9]{4,})-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])'
    r'T([01][0-9]|2[0-4]):([0-5][0-9]):([0-5][0-9])'
    r'(?:\.([0-9]+))?(Z|[+-](?:0[0-9]|1[0-4]):[0-5][0-9])?$',
  );

  static bool isDateTime(String value) {
    // Scan just the edges. A trailing-whitespace regex can retry at every
    // interior space and take quadratic time on malformed imported metadata.
    var start = 0;
    var end = value.length;
    while (start < end && _isXmlWhitespace(value.codeUnitAt(start))) {
      start++;
    }
    while (end > start && _isXmlWhitespace(value.codeUnitAt(end - 1))) {
      end--;
    }
    final normalized = value.substring(start, end);
    final match = _dateTime.firstMatch(normalized);
    if (match == null || match.end != normalized.length) return false;
    final year = match[2]!;
    if (year == '0000' || (year.length > 4 && year.startsWith('0'))) {
      return false;
    }
    // Only the last four digits affect leap years; do not parse an unbounded
    // extended year into a machine integer or depend on the host time zone.
    final cycle = int.parse(year.substring(year.length - 4));
    final leap = cycle % 4 == 0 && (cycle % 100 != 0 || cycle % 400 == 0);
    final month = int.parse(match[3]!);
    final days = month == 2
        ? (leap ? 29 : 28)
        : const {4, 6, 9, 11}.contains(month)
        ? 30
        : 31;
    if (int.parse(match[4]!) > days) return false;
    if (match[5] == '24' &&
        (match[6] != '00' ||
            match[7] != '00' ||
            (match[8]?.contains(RegExp('[1-9]')) ?? false))) {
      return false;
    }
    final zone = match[9];
    return zone == null ||
        zone == 'Z' ||
        zone.substring(1, 3) != '14' ||
        zone.endsWith(':00');
  }

  static bool _isXmlWhitespace(int unit) =>
      unit == 0x20 || unit == 0x09 || unit == 0x0a || unit == 0x0d;
}

class _OdtSectionStart {
  _OdtSectionStart(this.index, this.kind)
    : masterPage = index == 0
          ? null
          : kind == WmlSectionBreakKind.oddPage ||
                kind == WmlSectionBreakKind.evenPage
          ? 'mp${index}Start'
          : 'mp$index';

  final int index;
  final WmlSectionBreakKind kind;
  String? masterPage;
  bool consumed = false;
  bool empty = false;

  bool get breakBefore => index > 0 && kind != WmlSectionBreakKind.continuous;

  String? get parity => index == 0
      ? null
      : switch (kind) {
          WmlSectionBreakKind.oddPage => 'right',
          WmlSectionBreakKind.evenPage => 'left',
          _ => null,
        };
}

String _pictureAppearanceAttributes(PictureAdjust picture) {
  final mirror = switch ((picture.flipH, picture.flipV)) {
    (false, false) => null,
    (true, false) => 'horizontal',
    (false, true) => 'vertical',
    (true, true) => 'horizontal vertical',
  };
  final properties = StringBuffer();
  if (mirror != null) properties.write(' style:mirror="$mirror"');
  if (picture.transparency > 0) {
    final opacity = (1 - picture.transparency.clamp(0, 1)) * 100;
    properties.write(' draw:image-opacity="${opacity.toStringAsFixed(6)}%"');
  }
  return properties.toString();
}

class _OdtLayout {
  _OdtLayout(
    this.document, {
    _OdtLayout? sharedMedia,
    OdtWriterZoteroPlan? zotero,
  }) : sections = document.sections.isEmpty
           ? <WmlSection>[WmlSection()]
           : document.sections,
       media = sharedMedia?.media ?? <String>[],
       _mediaBytes = sharedMedia?._mediaBytes ?? <String, Uint8List>{},
       _pictureNames = sharedMedia?._pictureNames ?? <String, String>{},
       _pictureNameCounters =
           sharedMedia?._pictureNameCounters ?? <String, int>{},
       notes = sharedMedia?.notes ?? _OdtNotes(document, zotero: zotero),
       comments = sharedMedia?.comments ?? _OdtComments(document),
       bookmarks = sharedMedia?.bookmarks ?? _OdtBookmarks(document),
       zotero = zotero ?? sharedMedia?.zotero,
       noteBodiesAllowed = sharedMedia == null;

  final WmlDocument document;
  final List<WmlSection> sections;
  late final List<_OdtSectionStart> sectionStarts = [
    for (var index = 0; index < sections.length; index++)
      _OdtSectionStart(index, sections[index].breakKind),
  ];
  final List<String> media;
  final Map<String, String> _pictureNames;
  final Map<String, int> _pictureNameCounters;
  final _OdtNotes notes;
  final _OdtComments comments;
  final _OdtBookmarks bookmarks;
  final OdtWriterZoteroPlan? zotero;
  bool noteBodiesAllowed;
  bool commentsAllowed = true;
  bool inTableCell = false;
  bool inCommentBody = false;
  bool inNoteBody = false;
  bool noteReferenceSpacePending = false;
  int fieldDepth = 0;
  final Map<String, String> _runStyles = <String, String>{};
  final Map<String, String> _paragraphStyles = <String, String>{};
  final Map<String, String> _columnStyles = <String, String>{};
  final Map<String, String> _cellStyles = <String, String>{};
  final _numberStyles = <OdtFormulaNumberStyle, String>{};
  final _rowStyles = <(String?, bool, bool, int?), String>{};
  final Map<(String?, String, String, String, (int, String)?), String>
  _listStyles = {};
  late final _listDefinitions = _OdtListDefinitions(document);
  var _listCounters = <int, List<BigInt?>>{};
  final List<String> _styleBuffers = <String>[];
  final List<String Function()> _deferredStyleBuffers = [];
  int tableCount = 0;

  String pictureName(String title) {
    // ODF drawing names identify objects, independently of their alt titles.
    // Writer can drop a later image when two frames reuse the same name.
    // Allocate across every story without mutating the native visual titles.
    final base = title.isEmpty ? 'Picture' : title;
    var name = base;
    if (_pictureNames.containsKey(name)) {
      var suffix = _pictureNameCounters[base] ?? 1;
      do {
        name = '$base ${++suffix}';
      } while (_pictureNames.containsKey(name));
      _pictureNameCounters[base] = suffix;
    }
    _pictureNames[name] = title;
    return name;
  }

  /// The charts by their path.
  final objects = <String, String>{};

  String addMedia(Uint8List bytes) {
    final ext = _extension(bytes);
    final path = 'Pictures/image${media.length + 1}.$ext';
    media.add(path);
    _mediaBytes[path] = bytes;
    return path;
  }

  final Map<String, Uint8List> _mediaBytes;

  Map<String, Uint8List> get mediaBytes => _mediaBytes;

  String runStyle(WmlRunProps props, {bool paragraphMark = false}) {
    // Style identity must use the same color spelling as emitted XML. Apart
    // from redundant styles, different IDs would make equal header/footer
    // stories appear different and force a continuous section onto a new page.
    final color = props.color.toLowerCase();
    final highlight = paragraphMark
        ? WmlHighlight.toRgb(props.highlight)?.toLowerCase()
        : props.highlight?.toLowerCase();
    final repeatedScriptStyle = zotero != null || paragraphMark;
    final key =
        '${props.bold}|${props.italic}|${props.underline.index}|${props.strike}|$color|${props.fontSizeHalfPoints}|${props.asciiFont}|$highlight|${props.vertAlign.index}'
        '${repeatedScriptStyle ? '|${props.smallCaps}|${props.allCaps}|${props.csFont}' : ''}'
        '${paragraphMark ? '|marker|${(props.kerningHalfPoints ?? 0) > 0}' : ''}';
    return _runStyles.putIfAbsent(key, () {
      final name = 'T${_runStyles.length + 1}';
      final buffer = StringBuffer(
        '<style:style style:name="$name" style:family="text">'
        '<style:text-properties',
      );
      if (props.bold || paragraphMark) {
        buffer.write(' fo:font-weight="${props.bold ? 'bold' : 'normal'}"');
      }
      if (props.italic || paragraphMark) {
        buffer.write(' fo:font-style="${props.italic ? 'italic' : 'normal'}"');
      }
      if (repeatedScriptStyle) {
        if (props.smallCaps || paragraphMark) {
          buffer.write(
            ' fo:font-variant="${props.smallCaps ? 'small-caps' : 'normal'}"',
          );
        }
        if (props.allCaps || paragraphMark) {
          buffer.write(
            ' fo:text-transform="${props.allCaps ? 'uppercase' : 'none'}"',
          );
        }
        if (props.csFont.isNotEmpty) {
          buffer.write(' style:font-family-complex="${_escape(props.csFont)}"');
        }
        buffer.write(
          ' style:font-size-complex="${props.fontSizePoints.toStringAsFixed(1)}pt"',
        );
        buffer.write(
          ' style:font-weight-complex="${props.bold ? 'bold' : 'normal'}"',
        );
        buffer.write(
          ' style:font-style-complex="${props.italic ? 'italic' : 'normal'}"',
        );
      }
      if (props.underline != WmlUnderline.none) {
        buffer.write(' style:text-underline-style="solid"');
        buffer.write(' style:text-underline-type="single"');
      } else if (paragraphMark) {
        buffer.write(
          ' style:text-underline-style="none" style:text-underline-type="none"',
        );
      }
      if (props.strike || paragraphMark) {
        buffer.write(
          ' style:text-line-through-style="${props.strike ? 'solid' : 'none'}"',
        );
      }
      if (paragraphMark) {
        buffer.write(
          ' style:letter-kerning="${(props.kerningHalfPoints ?? 0) > 0}"',
        );
      }
      if (color.isNotEmpty) {
        buffer.write(' fo:color="#$color"');
      }
      buffer.write(
        ' fo:font-size="${props.fontSizePoints.toStringAsFixed(1)}pt"',
      );
      if (props.asciiFont.isNotEmpty) {
        buffer.write(' fo:font-family="${_escape(props.asciiFont)}"');
      }
      if (highlight != null) {
        buffer.write(' fo:background-color="#$highlight"');
      } else if (paragraphMark) {
        buffer.write(' fo:background-color="transparent"');
      }
      if (props.vertAlign == WmlVertAlign.superscript) {
        buffer.write(
          ' style:text-position="super ${repeatedScriptStyle ? 65 : 58}%"',
        );
      } else if (props.vertAlign == WmlVertAlign.subscript) {
        buffer.write(
          ' style:text-position="sub ${repeatedScriptStyle ? 65 : 58}%"',
        );
      } else if (paragraphMark) {
        buffer.write(' style:text-position="0% 100%"');
      }
      buffer.write('/></style:style>');
      _styleBuffers.add(buffer.toString());
      return name;
    });
  }

  String paragraphStyle(
    WmlParagraphProps props, {
    int? heading,
    _OdtSectionStart? sectionStart,
    bool emptyAnchor = false,
    bool pageBreakAfter = false,
  }) {
    final shading = _rgbColor(props.shadingFill);
    final border = _rgbColor(props.borderColor);
    final tabs = <({WmlTabStop stop, String position})>[
      for (final stop in props.tabs)
        if (_paragraphDecimal(stop.position) case final position?)
          (stop: stop, position: position),
    ];
    // Cache the serialized tab properties in authored order. Paragraphs with
    // distinct stops must not inherit the first paragraph's tab configuration.
    final tabKey = jsonEncode([
      for (final tab in tabs)
        [tab.position, tab.stop.alignment.index, tab.stop.leader.index],
    ]);
    final key =
        '${heading == null ? 'body' : heading.clamp(1, 9)}|${props.justification.index}|${props.rightToLeft}|${props.lineSpacingRule.index}|${props.lineSpacing}|${props.spacingBefore}|${props.spacingAfter}|${props.indent.left}|${props.indent.right}|${props.indent.firstLine}|${props.indent.hanging}|${props.pageBreakBefore}|${props.columnBreakBefore}|${props.keepTogether}|${props.keepWithNext}|${props.widowControl}|${sectionStart?.index}|$emptyAnchor|$pageBreakAfter|$shading|$border|$tabKey';
    return _paragraphStyles.putIfAbsent(key, () {
      final name = sectionStart == null
          ? 'P${_paragraphStyles.length + 1}'
          : 'SB${sectionStart.index}';
      String styleXml() {
        final buffer = StringBuffer(
          '<style:style style:name="$name" style:family="paragraph" '
          'style:parent-style-name="${heading == null ? 'Standard' : 'Heading_20_${heading.clamp(1, 9)}'}"',
        );
        if (sectionStart?.masterPage case final master?) {
          buffer.write(' style:master-page-name="$master"');
        }
        buffer.write('><style:paragraph-properties');
        // The model's left/right alignment is physical, independently of the
        // paragraph's BiDi base direction. ODF start/end would reverse it in RTL.
        final align = switch (props.justification) {
          WmlJustification.center => 'center',
          WmlJustification.right => 'right',
          WmlJustification.justify || WmlJustification.distributed => 'justify',
          WmlJustification.left => 'left',
        };
        buffer.write(' fo:text-align="$align"');
        if (props.rightToLeft case final direction?) {
          buffer.write(
            ' style:writing-mode="${direction ? 'rl-tb' : 'lr-tb'}"',
          );
          buffer.write(' style:writing-mode-automatic="false"');
        }
        // Write zero margins too: omission inherits the generated default style,
        // whose bottom margin is nonzero. Headings retain their resolved values.
        if (_paragraphDecimal(emptyAnchor ? 0 : props.spacingBefore)
            case final before?) {
          buffer.write(' fo:margin-top="${before}pt"');
        }
        if (_paragraphDecimal(emptyAnchor ? 0 : props.spacingAfter)
            case final after?) {
          buffer.write(' fo:margin-bottom="${after}pt"');
        }
        if (emptyAnchor) {
          buffer.write(' fo:line-height="1pt"');
        } else if (props.lineSpacing > 0) {
          switch (props.lineSpacingRule) {
            case WmlLineSpacingRule.auto:
              if (_paragraphDecimal(props.lineSpacing * 100)
                  case final percent?) {
                buffer.write(' fo:line-height="$percent%"');
              }
            case WmlLineSpacingRule.exact:
              if (_paragraphDecimal(props.lineSpacing) case final points?) {
                buffer.write(' fo:line-height="${points}pt"');
              }
            case WmlLineSpacingRule.atLeast:
              if (_paragraphDecimal(props.lineSpacing) case final points?) {
                buffer.write(' style:line-height-at-least="${points}pt"');
              }
          }
        }
        if (props.pageBreakBefore || sectionStart?.breakBefore == true) {
          buffer.write(' fo:break-before="page"');
        } else if (props.columnBreakBefore) {
          buffer.write(' fo:break-before="column"');
        } else if (pageBreakAfter) {
          buffer.write(' fo:break-after="page"');
        }
        if (props.keepTogether) {
          buffer.write(' fo:keep-together="always"');
        }
        if (props.keepWithNext || heading != null) {
          buffer.write(
            ' fo:keep-with-next="${props.keepWithNext ? 'always' : 'auto'}"',
          );
        }
        if (props.widowControl case final enabled?) {
          final minimum = enabled ? 2 : 1;
          buffer.write(' fo:widows="$minimum" fo:orphans="$minimum"');
        }
        if (sectionStart?.index case final index? when index > 0) {
          buffer.write(' style:page-number="auto"');
        }
        // Model indents are physical. ODF paragraph margins follow the writing
        // direction: margin-left is the right margin for an RTL paragraph.
        final marginLeft = props.rightToLeft == true
            ? props.indent.right
            : props.indent.left;
        final marginRight = props.rightToLeft == true
            ? props.indent.left
            : props.indent.right;
        if (marginLeft != 0) {
          if (_paragraphDecimal(marginLeft) case final left?) {
            buffer.write(' fo:margin-left="${left}pt"');
          }
        }
        if (marginRight != 0) {
          if (_paragraphDecimal(marginRight) case final right?) {
            buffer.write(' fo:margin-right="${right}pt"');
          }
        }
        final firstLine = props.indent.hanging != 0
            ? -props.indent.hanging
            : props.indent.firstLine;
        if (firstLine != 0) {
          if (_paragraphDecimal(firstLine) case final points?) {
            buffer.write(' fo:text-indent="${points}pt"');
          }
        }
        if (shading != null) {
          buffer.write(' fo:background-color="#$shading"');
        }
        if (border != null) {
          buffer.write(' fo:border="0.5pt solid #$border"');
        }
        if (tabs.isEmpty) {
          buffer.write('/>');
        } else {
          buffer.write('><style:tab-stops>');
          for (final tab in tabs) {
            final type = switch (tab.stop.alignment) {
              WmlTabAlignment.center => 'center',
              WmlTabAlignment.right => 'right',
              WmlTabAlignment.decimal => 'char',
              WmlTabAlignment.left => 'left',
            };
            buffer.write(
              '<style:tab-stop style:position="${tab.position}pt" '
              'style:type="$type"',
            );
            if (tab.stop.alignment == WmlTabAlignment.decimal) {
              buffer.write(' style:char="."');
            }
            final leader = switch (tab.stop.leader) {
              WmlTabLeader.dot => 'dotted',
              WmlTabLeader.hyphen || WmlTabLeader.underscore => 'solid',
              WmlTabLeader.none => null,
            };
            final leaderText = switch (tab.stop.leader) {
              WmlTabLeader.dot => '.',
              WmlTabLeader.hyphen => '-',
              WmlTabLeader.underscore => '_',
              WmlTabLeader.none => null,
            };
            if (leader != null) {
              buffer.write(' style:leader-type="single"');
              buffer.write(' style:leader-style="$leader"');
              buffer.write(' style:leader-text="$leaderText"');
            }
            buffer.write('/>');
          }
          buffer.write('</style:tab-stops></style:paragraph-properties>');
        }
        if (emptyAnchor) {
          buffer.write('<style:text-properties fo:font-size="1pt"/>');
        }
        buffer.write('</style:style>');
        return buffer.toString();
      }

      if (sectionStart == null) {
        _styleBuffers.add(styleXml());
      } else {
        // Header/footer comparison resolves continuous master reuse after
        // the body has been written, preserving main-body annotation priority.
        _deferredStyleBuffers.add(styleXml);
      }
      return name;
    });
  }

  static String? _rgbColor(String? value) {
    // The model contract is exactly six RRGGBB digits. Omit invalid imported
    // values before both style deduplication and XML attribute construction.
    if (value == null ||
        value.length != 6 ||
        !RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(value)) {
      return null;
    }
    return value.toLowerCase();
  }

  static String? _paragraphDecimal(double value) {
    if (!value.isFinite) return null;
    final decimal = value.toStringAsFixed(2);
    // ODF lengths and percentages do not accept exponent notation, which
    // toStringAsFixed uses for magnitudes of at least 10^21.
    return decimal.contains('e') ? null : decimal;
  }

  String tableStyle({
    _OdtSectionStart? sectionStart,
    double? width,
    double? relativeWidth,
    WmlJustification? alignment,
    String? borderModel,
    int? cellSpacingTwips,
    bool collapseUnspacedRows = false,
    bool contentAutoFit = false,
    bool keepTogether = false,
    bool rightToLeft = false,
    double? leadingIndent,
  }) {
    final name = 'Tab${tableCount + 1}';
    String styleXml() {
      final buffer = StringBuffer(
        '<style:style style:name="$name" style:family="table"',
      );
      if (sectionStart?.masterPage case final master?) {
        buffer.write(' style:master-page-name="$master"');
      }
      final absoluteWidth = width != null && width > 0
          ? _paragraphDecimal(width)
          : null;
      buffer.write('><style:table-properties');
      if (absoluteWidth != null) {
        buffer.write(' style:width="${absoluteWidth}pt"');
      }
      if (relativeWidth != null || absoluteWidth == null) {
        final percent = relativeWidth == null
            ? '100'
            : _paragraphDecimal(relativeWidth.clamp(0.02, 100));
        buffer.write(' style:rel-width="$percent%"');
      }
      // ODF 1.3 section 20.414 gives `margins` a fill-width meaning. Keeping
      // it beside an absolute width makes Writer rescale the native columns.
      // An absolute grid and a relative-width preference both carry their
      // physical alignment. The default table still fills the story width.
      final align = switch (alignment) {
        null => 'margins',
        WmlJustification.left => 'left',
        WmlJustification.center => 'center',
        WmlJustification.right => 'right',
        _ => throw UnsupportedError(
          'Editable Zotero ODT needs left, center or right table alignment.',
        ),
      };
      buffer.write(' table:align="$align"');
      if (keepTogether) buffer.write(' style:may-break-between-rows="false"');
      if (rightToLeft) buffer.write(' style:writing-mode="rl-tb"');
      if (leadingIndent != null && leadingIndent.abs() <= 4000) {
        if (_paragraphDecimal(leadingIndent) case final indent?) {
          buffer.write(' crisp:$odtLeadingIndent="${indent}pt"');
        }
      }
      if (borderModel != null) {
        buffer.write(' table:border-model="$borderModel"');
      }
      if (cellSpacingTwips != null) {
        buffer.write(' crisp:$odtCellSpacingTwips="$cellSpacingTwips"');
      }
      if (collapseUnspacedRows) {
        buffer.write(' crisp:$odtCollapseUnspacedRows="true"');
      }
      if (contentAutoFit) {
        buffer.write(' crisp:$odtContentAutoFit="true"');
      }
      if (sectionStart?.breakBefore == true) {
        buffer.write(' fo:break-before="page"');
      }
      if (sectionStart?.index case final index? when index > 0) {
        buffer.write(' style:page-number="auto"');
      }
      buffer.write('/></style:style>');
      return buffer.toString();
    }

    if (sectionStart == null) {
      _styleBuffers.add(styleXml());
    } else {
      _deferredStyleBuffers.add(styleXml);
    }
    return name;
  }

  static const _pageFrameParentStyle = 'QudsTextFrame';
  final _pageFrameStyles = <(WmlFrameAnchor, WmlFrameWrap, String), String>{};

  String pageFrameStyle(WmlFrame frame) {
    final padding = StringBuffer();
    for (final (side, inset) in [
      ('left', frame.insetLeft),
      ('top', frame.insetTop),
      ('right', frame.insetRight),
      ('bottom', frame.insetBottom),
    ]) {
      if (_paragraphDecimal(inset) case final points?) {
        padding.write(' fo:padding-$side="${points}pt"');
      }
    }
    final insets = padding.toString();
    return _pageFrameStyles.putIfAbsent((frame.anchor, frame.wrap, insets), () {
      final name = 'SectionFrame${_pageFrameStyles.length + 1}';
      final relation = switch (frame.anchor) {
        WmlFrameAnchor.page => 'page',
        WmlFrameAnchor.margin => 'page-content',
      };
      final wrap = switch (frame.wrap) {
        WmlFrameWrap.none => 'run-through',
        WmlFrameWrap.square => 'parallel',
        WmlFrameWrap.topBottom => 'none',
      };
      final layer = frame.wrap == WmlFrameWrap.none
          ? ' style:run-through="foreground"'
          : '';
      _styleBuffers.add(
        '<style:style style:name="$name" style:family="graphic" '
        'style:parent-style-name="$_pageFrameParentStyle">'
        '<style:graphic-properties style:horizontal-pos="from-left" '
        'style:horizontal-rel="$relation" style:vertical-pos="from-top" '
        'style:vertical-rel="$relation" style:wrap="$wrap"$layer'
        '$insets/></style:style>',
      );
      return name;
    });
  }

  static const _contourPictureParentStyle = 'QudsPictureContour';
  final _inlinePictureStyles = <String, String>{};

  String? inlinePictureStyle(PictureAdjust picture) {
    final properties = _pictureAppearanceAttributes(picture);
    if (properties.isEmpty) return null;
    return _inlinePictureStyles.putIfAbsent(properties, () {
      final name = 'InlinePicture${_inlinePictureStyles.length + 1}';
      _styleBuffers.add(
        '<style:style style:name="$name" style:family="graphic">'
        '<style:graphic-properties$properties/></style:style>',
      );
      return name;
    });
  }

  final _floatingPictureStyles = <String, String>{};
  bool _hasPictureContours = false;

  String? floatingPictureStyle(
    PictureAdjust picture, {
    required bool contour,
    required bool inTableCell,
  }) {
    final wrap = switch (picture.wrap) {
      PictureWrap.square ||
      PictureWrap.tight ||
      PictureWrap.through => switch (picture.wrapSide) {
        PictureWrapSide.bothSides => 'parallel',
        PictureWrapSide.left => 'left',
        PictureWrapSide.right => 'right',
        PictureWrapSide.largest => 'biggest',
      },
      PictureWrap.topAndBottom => 'none',
      PictureWrap.behind || PictureWrap.inFront => 'run-through',
      _ => null,
    };
    final lineRelative =
        picture.verticalReference == PictureVerticalReference.line;
    final characterRelative =
        picture.horizontalReference == PictureHorizontalReference.character;
    final horizontalReference = picture.horizontalReference;
    if (wrap == null ||
        ((lineRelative || characterRelative) && inTableCell) ||
        (horizontalReference != null &&
            horizontalReference.isSideMargin &&
            (inTableCell ||
                horizontalReference.isBindingMargin !=
                    picture.mirrorsHorizontalPosition))) {
      return null;
    }
    final relation = wrap == 'run-through' ? 'page' : 'paragraph';
    final horizontalRelation = switch (horizontalReference) {
      PictureHorizontalReference.page => 'page',
      PictureHorizontalReference.margin => 'page-content',
      PictureHorizontalReference.leftMargin ||
      PictureHorizontalReference.insideMargin => 'page-start-margin',
      PictureHorizontalReference.rightMargin ||
      PictureHorizontalReference.outsideMargin => 'page-end-margin',
      PictureHorizontalReference.paragraphStartMargin =>
        'paragraph-start-margin',
      PictureHorizontalReference.paragraphEndMargin => 'paragraph-end-margin',
      PictureHorizontalReference.character => 'char',
      PictureHorizontalReference.column =>
        picture.horizontalAlignmentUsesParagraphIndent
            ? 'paragraph-content'
            : 'paragraph',
      null => relation,
    };
    final verticalRelation = switch (picture.verticalReference) {
      PictureVerticalReference.page => 'page',
      PictureVerticalReference.margin => 'page-content',
      PictureVerticalReference.line => 'line',
      PictureVerticalReference.paragraph => 'paragraph',
      null => relation,
    };
    final horizontalPosition =
        picture.horizontalAlignment?.name ??
        (picture.mirrorsHorizontalOffset ? 'from-inside' : 'from-left');
    // LibreOffice's line-relative ODF coordinates increase upward.
    final verticalPosition = switch (picture.verticalAlignment) {
      PictureVerticalAlignment.top when lineRelative => 'bottom',
      PictureVerticalAlignment.bottom when lineRelative => 'top',
      PictureVerticalAlignment.center => 'middle',
      final alignment => alignment?.name ?? 'from-top',
    };
    final properties = StringBuffer(
      'style:horizontal-pos="$horizontalPosition" style:horizontal-rel="$horizontalRelation" '
      'style:vertical-pos="$verticalPosition" style:vertical-rel="$verticalRelation" '
      'style:wrap="$wrap" draw:fill="none"',
    );
    properties.write(_pictureAppearanceAttributes(picture));
    if (inTableCell) {
      properties.write(' style:flow-with-text="true"');
      if (picture.wrapOnlyFirstParagraph &&
          (picture.wrap == PictureWrap.square ||
              picture.wrap == PictureWrap.tight ||
              picture.wrap == PictureWrap.through)) {
        properties.write(' style:number-wrapped-paragraphs="1"');
      }
    }
    if (contour) {
      final mode = picture.wrap == PictureWrap.through ? 'full' : 'outside';
      properties.write(
        ' style:wrap-contour="true" style:wrap-contour-mode="$mode"',
      );
    }
    if (wrap == 'run-through') {
      final layer = picture.wrap == PictureWrap.behind
          ? 'background'
          : 'foreground';
      properties.write(' style:run-through="$layer"');
    }
    if (wrap != 'run-through' ||
        (picture.horizontalAlignment != null &&
            picture.horizontalAlignmentUsesWrapDistance) ||
        (picture.verticalAlignment != null &&
            picture.verticalAlignmentUsesWrapDistance)) {
      for (final (side, value) in [
        ('top', picture.wrapDistT),
        ('bottom', picture.wrapDistB),
        ('left', picture.wrapDistL),
        ('right', picture.wrapDistR),
      ]) {
        final length = _paragraphDecimal(value);
        if (length == null || value < 0 || value > 4000) return null;
        properties.write(' fo:margin-$side="${length}pt"');
      }
    }
    return _floatingPictureStyles.putIfAbsent(properties.toString(), () {
      final name = 'FloatingPicture${_floatingPictureStyles.length + 1}';
      final parent = contour
          ? ' style:parent-style-name="$_contourPictureParentStyle"'
          : '';
      // LibreOffice stores the contour on a Writer graphic object.
      // A common graphic parent keeps the frame in that representation.
      if (contour) _hasPictureContours = true;
      _styleBuffers.add(
        '<style:style style:name="$name" style:family="graphic"$parent>'
        '<style:graphic-properties $properties/></style:style>',
      );
      return name;
    });
  }

  String? columnStyle(double width) {
    final key = _paragraphDecimal(width);
    // Column widths are positive ODF lengths. Invalid model values must not
    // introduce NaN, infinity, exponent notation or a zero-width grid column.
    if (width <= 0 || key == null || key == '0.00') return null;
    return _columnStyles.putIfAbsent(key, () {
      final name = 'Co${_columnStyles.length + 1}';
      _styleBuffers.add(
        '<style:style style:name="$name" style:family="table-column">'
        '<style:table-column-properties style:column-width="${key}pt"/>'
        '</style:style>',
      );
      return name;
    });
  }

  /// Independent stories own their list counters and field nesting state.
  void withStory(void Function() write) {
    final previousCounters = _listCounters;
    final previousFieldDepth = fieldDepth;
    final previousTableCell = inTableCell;
    inTableCell = false;
    _listCounters = <int, List<BigInt?>>{};
    fieldDepth = 0;
    try {
      write();
    } finally {
      _listCounters = previousCounters;
      fieldDepth = previousFieldDepth;
      inTableCell = previousTableCell;
    }
  }

  _OdtListMarker listMarker(WmlParagraph paragraph) {
    final props = paragraph.properties;
    final level = props.ilvl.clamp(0, 8);
    // A new parent item resets supported child sequences even when its own
    // marker is a bullet or a literal Roman/multilevel label. Its marker need
    // not be a mapped decimal for the authored hierarchy to remain meaningful.
    final active = _listCounters[props.numId];
    if (active != null) {
      for (var deeper = level + 1; deeper < active.length; deeper++) {
        active[deeper] = null;
      }
    }
    final definition =
        _listDefinitions.levels[(props.numId!, level)] ??
        _listDefinitions.levels[(props.numId!, 0)];
    final label = props.listLabel?.trim() ?? '';
    final bullet = definition?.isBullet ?? false;
    if (bullet || const {'•', '◦', '▪', 'o'}.contains(label)) {
      var text = label;
      if (text.isEmpty) {
        final native = definition!.text.trim();
        // Match the shared model's symbol-font and Courier bullet fallback.
        // Native private-use codes have no useful meaning in the exported
        // default font. An explicit cached glyph remains authoritative.
        text = native.isEmpty || native.codeUnitAt(0) >= 0xf000
            ? '•'
            : native == 'o'
            ? '◦'
            : native;
      }
      if (text.runes.length == 1) return _OdtListMarker.bullet(text);
      return _OdtListMarker.literal(text);
    }

    String? prefix;
    String? suffix;
    BigInt? initial;
    if (definition != null) {
      final token = '%${level + 1}';
      final parts = definition.text.split(token);
      if (definition.format == 'decimal' &&
          !definition.specialRestart &&
          parts.length == 2 &&
          !parts.any((part) => part.contains(RegExp('%[1-9]')))) {
        prefix = parts.first;
        suffix = parts.last;
        initial = definition.start;
      } else if (definition.format == 'none' && label.isEmpty) {
        return _OdtListMarker.literal(
          definition.text.replaceAll(RegExp('%[1-9]'), ''),
        );
      } else {
        // A cached Roman, alphabetic or multilevel label is visible model
        // content. Keep it literal instead of inventing decimal semantics.
        return _OdtListMarker.literal(label);
      }
    } else {
      final match = RegExp(r'^(\(?)(0|[1-9][0-9]*)([.)]?)$').firstMatch(label);
      if (match != null && (match[1]!.isEmpty || match[3] == ')')) {
        prefix = match[1];
        suffix = match[3];
        initial = BigInt.tryParse(match[2]!);
      } else if (label.isEmpty) {
        return const _OdtListMarker.bullet('•');
      } else {
        return _OdtListMarker.literal(label);
      }
    }
    if (prefix == null || suffix == null || initial == null) {
      return _OdtListMarker.literal(label);
    }
    final counters = _listCounters.putIfAbsent(
      props.numId!,
      () => List<BigInt?>.filled(9, null),
    );
    final previous = counters[level];
    final value = props.listRestart == null
        ? (previous == null ? initial : previous + BigInt.one)
        : BigInt.from(props.listRestart!);
    counters[level] = value;
    // ODF start-value is positiveInteger. Nonpositive Word values remain
    // visible literal labels, without emitting schema-invalid attributes.
    if (value <= BigInt.zero) {
      return _OdtListMarker.literal('$prefix$value$suffix');
    }
    return _OdtListMarker.number(prefix, suffix, value);
  }

  String sectionColumnsStyle(WmlSection section) {
    final columns = columnsXml(section);
    final balance = section.balanceColumns;
    final properties = balance == null
        ? '<style:section-properties>$columns</style:section-properties>'
        : '<style:section-properties text:dont-balance-text-columns="${!balance}">'
              '$columns</style:section-properties>';
    return _sectionColumnStyles.putIfAbsent(properties, () {
      final name = 'Sect${_sectionColumnStyles.length + 1}';
      _styleBuffers.add(
        '<style:style style:name="$name" style:family="section">'
        '$properties</style:style>',
      );
      return name;
    });
  }

  static String columnsXml(WmlSection section) {
    // Omit invalid imported gaps without changing the model. Zero, including
    // negative zero, remains an explicit zero-length gap.
    final gap = section.columnSpace;
    final normalizedGap = gap < 0
        ? null
        : _paragraphDecimal(gap == 0 ? 0 : gap);
    final separator = section.columnSep
        ? section.columnSeparatorStyle ?? WmlSection.defaultColumnSeparator
        : null;
    final buffer = StringBuffer(
      '<style:columns fo:column-count="${section.resolvedColumnCount}"',
    );
    final explicit = section.explicitColumns;
    if (normalizedGap != null && explicit.isEmpty) {
      buffer.write(' fo:column-gap="${normalizedGap}pt"');
    }
    if (separator == null && explicit.isEmpty) return '$buffer/>';
    buffer.write('>');
    if (separator != null) {
      final width = _paragraphDecimal(separator.width);
      final height = _paragraphDecimal(separator.heightPercent);
      if (width == null ||
          separator.width <= 0 ||
          height == null ||
          separator.heightPercent <= 0 ||
          separator.heightPercent > 100 ||
          !RegExp(r'^[0-9A-Fa-f]{6}$').hasMatch(separator.color)) {
        throw const FormatException('Invalid ODT column separator.');
      }
      buffer.write(
        '<style:column-sep style:width="${width}pt" '
        'style:height="$height%" style:color="#${separator.color}" '
        'style:style="${separator.stroke.odfValue}" '
        'style:vertical-align="${separator.alignment.name}"/>',
      );
    }
    for (final column in explicit) {
      final start = _paragraphDecimal(column.startIndent);
      final end = _paragraphDecimal(column.endIndent);
      if (column.relativeWidth <= 0 ||
          start == null ||
          column.startIndent < 0 ||
          end == null ||
          column.endIndent < 0) {
        throw const FormatException('Invalid ODT explicit column.');
      }
      buffer.write(
        '<style:column style:rel-width="${column.relativeWidth}*" '
        'fo:start-indent="${start}pt" fo:end-indent="${end}pt"/>',
      );
    }
    buffer.write('</style:columns>');
    return buffer.toString();
  }

  final Map<String, String> _sectionColumnStyles = <String, String>{};

  String listStyle(_OdtListMarker marker, {required (int, String)? customTab}) {
    if (customTab == null) {
      if (marker.bullet == '•') return 'L1';
      if (marker.format == '1' &&
          marker.prefix.isEmpty &&
          marker.suffix == '.') {
        return 'L2';
      }
    }
    return _listStyles.putIfAbsent(
      (marker.bullet, marker.format, marker.prefix, marker.suffix, customTab),
      () {
        final name = 'LM${_listStyles.length + 1}';
        final w = XmlWriter();
        w.writeStartElement('list-style', prefix: 'text');
        w.writeAttribute('style:name', name);
        for (var level = 1; level <= 9; level++) {
          w.writeStartElement(
            marker.bullet == null
                ? 'list-level-style-number'
                : 'list-level-style-bullet',
            prefix: 'text',
          );
          w.writeAttribute('text:level', '$level');
          if (marker.bullet case final bullet?) {
            w.writeAttribute('text:bullet-char', bullet);
          } else {
            w.writeAttribute('style:num-format', marker.format);
            w.writeAttribute('style:num-prefix', marker.prefix);
            w.writeAttribute('style:num-suffix', marker.suffix);
          }
          w.writeStartElement('list-level-properties', prefix: 'style');
          w.writeAttribute(
            'text:list-level-position-and-space-mode',
            'label-alignment',
          );
          w.writeEmptyElement(
            'list-level-label-alignment',
            prefix: 'style',
            attributes: {
              'text:label-followed-by': 'listtab',
              'text:list-tab-stop-position': customTab?.$1 == level
                  ? '${customTab!.$2}pt'
                  : '${level * 0.25}in',
              'fo:margin-left': '${level * 0.25}in',
              'fo:text-indent': '-0.25in',
            },
          );
          w.writeEndElement();
          w.writeEndElement();
        }
        w.writeEndElement();
        _styleBuffers.add(w.toXml());
        return name;
      },
    );
  }

  String _numberStyle(OdtFormulaNumberStyle style) =>
      _numberStyles.putIfAbsent(style, () {
        final name = 'FormulaNumber${_numberStyles.length + 1}';
        final w = XmlWriter();
        w.writeStartElement(style.styleElement, prefix: 'number');
        w.writeAttribute('style:name', name);
        w.writeAttribute('number:language', style.decimalComma ? 'de' : 'en');
        w.writeAttribute('number:country', style.decimalComma ? 'DE' : 'US');
        w.writeEmptyElement(
          'number',
          prefix: 'number',
          attributes: {
            'number:decimal-places': '${style.decimalPlaces}',
            'number:min-decimal-places': '${style.decimalPlaces}',
            'number:min-integer-digits': '${style.integerDigits}',
            if (style.grouped) 'number:grouping': 'true',
          },
        );
        if (style.valueType == 'percentage') {
          w.writeStartElement('text', prefix: 'number');
          w.writeText(style.suffix);
          w.writeEndElement();
        } else if (style.currencyCode != null) {
          if (style.suffix.startsWith(' ')) {
            w.writeStartElement('text', prefix: 'number');
            w.writeText(' ');
            w.writeEndElement();
          }
          w.writeStartElement('currency-symbol', prefix: 'number');
          w.writeText(style.suffix.trim());
          w.writeEndElement();
        }
        w.writeEndElement();
        _styleBuffers.add(w.toXml());
        return name;
      });

  String? cellStyle({
    required String? fillColor,
    required List<_OdtBorderAttribute?> borders,
    WmlTableCellInsets? padding,
    OdtFormulaNumberStyle? numberStyle,
    WmlCellVerticalAlignment? verticalAlignment,
  }) {
    final fill = _rgbColor(fillColor);
    if (numberStyle == null &&
        fill == null &&
        padding == null &&
        verticalAlignment == null &&
        borders.isEmpty) {
      return null;
    }
    final paddingText = padding == null
        ? null
        : [
            padding.top,
            padding.right,
            padding.bottom,
            padding.left,
          ].map((side) => _paragraphDecimal(side == 0 ? 0 : side)!).toList();
    final format = numberStyle == null ? null : _numberStyle(numberStyle);
    final alignment = switch (verticalAlignment) {
      WmlCellVerticalAlignment.center => 'middle',
      _ => verticalAlignment?.name,
    };
    final key = jsonEncode([
      fill,
      paddingText,
      format,
      alignment,
      for (final side in borders)
        side == null ? null : [side.border, side.lineWidths],
    ]);
    return _cellStyles.putIfAbsent(key, () {
      final name = 'Ce${_cellStyles.length + 1}';
      final buffer = StringBuffer(
        '<style:style style:name="$name" style:family="table-cell"'
        '${format == null ? '' : ' style:data-style-name="$format"'}>'
        '<style:table-cell-properties',
      );
      if (fill != null) {
        buffer.write(' fo:background-color="#$fill"');
      }
      if (paddingText != null) {
        final first = paddingText.first;
        if (paddingText.every((side) => side == first)) {
          buffer.write(' fo:padding="${first}pt"');
        } else {
          const sides = ['top', 'right', 'bottom', 'left'];
          for (final (index, side) in sides.indexed) {
            buffer.write(' fo:padding-$side="${paddingText[index]}pt"');
          }
        }
      }
      if (alignment != null) {
        buffer.write(' style:vertical-align="$alignment"');
      }
      for (final (index, stroke) in borders.indexed) {
        if (stroke == null) continue;
        final side = OdtTableBorder.edges[index].name;
        buffer.write(' fo:border-$side="${stroke.border}"');
        if (stroke.lineWidths case final widths?) {
          buffer.write(' style:border-line-width-$side="$widths"');
        }
      }
      buffer.write('/></style:style>');
      _styleBuffers.add(buffer.toString());
      return name;
    });
  }

  String? rowStyle(WmlTableRow row) {
    final height = row.height;
    final value = height == null || height < 0
        ? null
        : _paragraphDecimal(height == 0 ? 0 : height);
    final spacing = (row.cellSpacingTwips ?? row.tableSpacingExceptionTwips)
        ?.clamp(0, 32767);
    if (value == null && !row.cantSplit && spacing == null) return null;
    final exact = row.exactHeight != null && value != null;
    final key = (value, exact, row.cantSplit, spacing);
    return _rowStyles.putIfAbsent(key, () {
      final name = 'Ro${_rowStyles.length + 1}';
      final heightProperty = exact ? 'row-height' : 'min-row-height';
      _styleBuffers.add(
        '<style:style style:name="$name" style:family="table-row">'
        '<style:table-row-properties'
        '${value == null ? '' : ' style:$heightProperty="${value}pt"'}'
        '${row.cantSplit ? ' fo:keep-together="always"' : ''}'
        '${spacing == null ? '' : ' crisp:$odtCellSpacingTwips="$spacing"'}/>'
        '</style:style>',
      );
      return name;
    });
  }

  void writeContentStyles(XmlWriter w) {
    for (final buffer in _styleBuffers) {
      w.writeRaw(buffer);
    }
    for (final writeStyle in _deferredStyleBuffers) {
      w.writeRaw(writeStyle());
    }
  }

  static String _extension(Uint8List bytes) =>
      OfficeMedia.of(bytes)?.extension ?? 'bin';

  static String _escape(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');
}

class _OdtListItem {
  _OdtListItem(this.paragraph, this.marker)
    : level = paragraph.properties.ilvl.clamp(0, 8);

  final WmlParagraph paragraph;
  final int level;
  final _OdtListMarker marker;
  final List<_OdtListItem> children = <_OdtListItem>[];
  final continuations = <({int beforeChild, WmlParagraph paragraph})>[];

  WmlOdtListItem? get ownership {
    final source = paragraph.properties.odtListItem;
    return source?.numberingId == paragraph.properties.numId ? source : null;
  }
}

class _OdtListMarker {
  const _OdtListMarker.bullet(String value)
    : bullet = value,
      format = '',
      prefix = '',
      suffix = '',
      start = null;

  const _OdtListMarker.number(this.prefix, this.suffix, this.start)
    : bullet = null,
      format = '1';

  const _OdtListMarker.literal(this.prefix)
    : bullet = null,
      format = '',
      suffix = '',
      start = null;

  final String? bullet;
  final String format;
  final String prefix;
  final String suffix;
  final BigInt? start;
}

class _OdtListDefinition {
  const _OdtListDefinition({
    required this.format,
    required this.text,
    required this.start,
    required this.specialRestart,
  });

  final String format;
  final String text;
  final BigInt? start;
  final bool specialRestart;

  bool get isBullet =>
      format == 'bullet' || (text.isNotEmpty && text.codeUnitAt(0) >= 0xf000);
}

/// Read only the native metadata needed for an unambiguous decimal mapping.
/// Unsupported definitions retain their cached labels instead of being coerced.
class _OdtListDefinitions {
  _OdtListDefinitions(WmlDocument document) {
    final package = document.package;
    if (package == null) return;
    final office = package.packageRelationships.firstByType(
      RelationshipTypes.officeDocument,
    );
    if (office?.targetMode == RelationshipTargetMode.external) return;
    final main = office == null
        ? '/word/document.xml'
        : package.packageRelationships.resolve(office);
    final relationships = package.relationshipsFor(main);
    final rel = relationships.firstByType(RelationshipTypes.numbering);
    if (rel?.targetMode == RelationshipTargetMode.external) return;
    final part = package.getPart(
      rel == null
          ? OpcUris.resolve(main, 'numbering.xml')
          : relationships.resolve(rel),
    );
    if (part == null) return;
    XmlElement? root;
    try {
      root = XmlDocument.parse(part.readText()).root;
    } on XmlParseException {
      return;
    } on FormatException {
      return;
    } on StateError {
      return;
    }
    if (root?.namespaceUri != OfficeNamespaces.w ||
        root?.localName != 'numbering') {
      return;
    }
    final abstracts = _indexed(root!, 'abstractNum', 'abstractNumId');
    final instances = _indexed(root, 'num', 'numId');
    for (final instance in instances.entries) {
      final node = instance.value;
      if (node == null) continue;
      final abstractId = int.tryParse(_value(node, 'abstractNumId') ?? '');
      final definition = abstracts[abstractId];
      final source = definition == null
          ? <int, XmlElement?>{}
          : _indexed(definition, 'lvl', 'ilvl');
      final overrides = _indexed(node, 'lvlOverride', 'ilvl');
      for (var level = 0; level < 9; level++) {
        if (source.containsKey(level) && source[level] == null ||
            overrides.containsKey(level) && overrides[level] == null) {
          continue;
        }
        final base = source[level];
        final override = overrides[level];
        final own = override?.firstChild(
          'lvl',
          namespaceUri: OfficeNamespaces.w,
        );
        if (base == null && own == null) continue;
        final start =
            _value(override, 'startOverride') ??
            _value(own, 'start') ??
            _value(base, 'start') ??
            '1';
        levels[(instance.key, level)] = _OdtListDefinition(
          format: _value(own, 'numFmt') ?? _value(base, 'numFmt') ?? 'bullet',
          text: _value(own, 'lvlText') ?? _value(base, 'lvlText') ?? '',
          start: BigInt.tryParse(start),
          specialRestart:
              _value(own, 'lvlRestart') != null ||
              _value(base, 'lvlRestart') != null,
        );
      }
    }
  }

  final levels = <(int, int), _OdtListDefinition>{};

  static String? _value(XmlElement? element, String name) => element
      ?.firstChild(name, namespaceUri: OfficeNamespaces.w)
      ?.getAttribute('val', namespaceUri: OfficeNamespaces.w);

  static Map<int, XmlElement?> _indexed(
    XmlElement root,
    String name,
    String attribute,
  ) {
    final result = <int, XmlElement?>{};
    for (final node in root.childrenNamed(
      name,
      namespaceUri: OfficeNamespaces.w,
    )) {
      final id = int.tryParse(
        node.getAttribute(attribute, namespaceUri: OfficeNamespaces.w) ?? '',
      );
      if (id != null && id >= 0 && id <= 0x7fffffff) {
        result[id] = result.containsKey(id) ? null : node;
      }
    }
    return result;
  }
}
