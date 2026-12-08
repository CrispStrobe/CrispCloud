import 'dart:typed_data';

import '../cos/pdf_cos.dart';
import '../io/pdf_incremental_save.dart';
import '../model/pdf_file.dart';
import '../model/pdf_page_info.dart';
import 'pdf_page_graft.dart';
import 'pdf_page_view.dart';

/// One page in the new PDF, with independent orientation for each occurrence.
class PdfOrganizedPage {
  /// Copies [pageIndex] (zero-based) from [source].
  const PdfOrganizedPage(
    PdfFile this.source,
    this.pageIndex, {
    this.rotation = 0,
  }) : width = 0,
       height = 0;

  /// Inserts a blank sheet with dimensions in PDF points.
  const PdfOrganizedPage.blank({
    this.width = 595.28,
    this.height = 841.89,
    this.rotation = 0,
  }) : source = null,
       pageIndex = 0;

  /// Source PDF. Null indicates a blank sheet.
  final PdfFile? source;

  /// Physical index within [source].
  final int pageIndex;

  /// Extra clockwise rotation in 90-degree steps.
  final int rotation;

  /// Unrotated width for a blank sheet.
  final double width;

  /// Unrotated height for a blank sheet.
  final double height;
}

abstract final class PdfPageOrganizer {
  static const maxPages = PdfFile.maxPageCount;

  /// Validates a source that is about to contribute pages or properties.
  static void checkSource(PdfFile source) {
    if (source.encrypted || source.permissions != null) {
      throw UnsupportedError('Encrypted PDF sources cannot be organized');
    }
    if (source.pageCount == 0) {
      throw ArgumentError('The PDF source has no pages');
    }
    if (source.isDirty) {
      throw ArgumentError('Save the PDF source changes before organizing');
    }
    final catalog = source.store.asDict(source.store.xref.trailer['Root']);
    if (catalog == null) {
      throw UnsupportedError('The PDF catalog is unavailable');
    }
    final permissions = source.store.asDict(catalog['Perms']);
    if (permissions?['DocMDP'] != null ||
        permissions?['UR'] != null ||
        permissions?['UR3'] != null ||
        source.form.fields.any((field) => field.type == 'Sig')) {
      throw UnsupportedError('Signed and certified PDFs cannot be organized');
    }
    PdfPageGraft.checkFormSource(source);
    PdfPageGraft.checkOptionalContent(source);
  }

  static Uint8List write(
    List<PdfOrganizedPage> pages, {
    PdfFile? propertiesFrom,
  }) {
    if (pages.isEmpty || pages.length > maxPages) {
      throw ArgumentError('A PDF copy needs between 1 and $maxPages pages');
    }
    final sources = <PdfFile, Map<int, int>>{};
    final slots = <PdfGraftSlot>[];
    final labels = <PdfPageLabelRange>[];
    for (final (index, page) in pages.indexed) {
      final rotation = PdfPageView.normalizeQuarter(page.rotation);
      final source = page.source;
      if (source == null) {
        if (!page.width.isFinite ||
            !page.height.isFinite ||
            page.width < 1 ||
            page.height < 1 ||
            page.width > 14400 ||
            page.height > 14400) {
          throw ArgumentError('Blank page dimensions must be 1–14400 points');
        }
        slots.add(
          PdfGraftSlot.blank(
            width: page.width,
            height: page.height,
            extraRotate: rotation,
          ),
        );
        labels.add(_physicalLabel(index));
        continue;
      }

      final indices = sources.putIfAbsent(source, () {
        checkSource(source);
        return {};
      });
      RangeError.checkValidIndex(page.pageIndex, source.pageRecs, 'pageIndex');
      indices.putIfAbsent(page.pageIndex, () => index);
      slots.add(
        PdfGraftSlot.page(source, page.pageIndex, extraRotate: rotation),
      );
      labels.add(_labelInCopy(source, page.pageIndex, index));
    }
    final propertySource = propertiesFrom ?? sources.keys.firstOrNull;
    if (propertySource != null && !sources.containsKey(propertySource)) {
      checkSource(propertySource);
    }

    final bytes = PdfPageGraft.write(slots, organize: true);
    final bookmarks = [
      for (final entry in sources.entries)
        for (final node in entry.key.outline?.children ?? <PdfOutlineNode>[])
          ?_bookmarkInCopy(entry.key, node, entry.value),
    ];
    final info = propertySource?.info;
    final hasProperties =
        info != null &&
        [
          info.title,
          info.author,
          info.subject,
          info.keywords,
          info.creator,
          info.language,
        ].any((value) => value.isNotEmpty);
    if (!hasProperties &&
        bookmarks.isEmpty &&
        labels.every((label) => label == _physicalLabel(label.pageIndex))) {
      return bytes;
    }
    final copy = PdfFile.open(bytes);
    if (info != null) {
      copy.setInfo(
        title: _validProperty(info.title),
        author: _validProperty(info.author),
        subject: _validProperty(info.subject),
        keywords: _validProperty(info.keywords),
        creator: _validProperty(info.creator),
        language: PdfDocInfo.isValidLanguage(info.language)
            ? info.language
            : null,
      );
    }
    if (bookmarks.isNotEmpty) {
      copy.replaceOutline(PdfOutlineNode(title: '', children: bookmarks));
    }
    copy.replacePageLabelRanges(labels);
    if (!copy.isDirty) return bytes;
    final result = PdfIncrementalSave.write(originalBytes: bytes, file: copy);
    if (result.length > PdfPageGraft.maxOrganizedOutputBytes) {
      throw StateError('The organized PDF exceeds the 256 MiB file limit');
    }
    return result;
  }

  static String? _validProperty(String value) =>
      PdfDocInfo.isValidText(value) ? value : null;

  static PdfPageLabelRange _physicalLabel(int outputIndex) =>
      PdfPageLabelRange(pageIndex: outputIndex, start: outputIndex + 1);

  static PdfPageLabelRange _labelInCopy(
    PdfFile source,
    int inputIndex,
    int outputIndex,
  ) {
    final rule = source.pageLabelRuleAt(inputIndex);
    // Implicit/default numbering follows the physical page. Explicit
    // non-physical labels follow the page, including repeated labels.
    if (rule == _physicalLabel(inputIndex)) return _physicalLabel(outputIndex);
    if (rule.start > 0x7fffffff) {
      return PdfPageLabelRange(
        pageIndex: outputIndex,
        prefix: source.pageAt(inputIndex).label,
        style: PdfPageLabelStyle.prefixOnly,
      );
    }
    return PdfPageLabelRange(
      pageIndex: outputIndex,
      prefix: rule.prefix,
      style: rule.style,
      start: rule.start,
    );
  }

  static PdfOutlineNode? _bookmarkInCopy(
    PdfFile source,
    PdfOutlineNode node,
    Map<int, int> indices,
  ) {
    final children = [
      for (final child in node.children)
        ?_bookmarkInCopy(source, child, indices),
    ];
    final index = indices[node.pageIndex];
    if (index == null && node.uri == null && children.isEmpty) return null;
    final target = node.destination;
    final raw = node.sourceDictionary;
    final style = source.store.asArray(raw?['C']);
    return PdfOutlineNode(
      title: node.title,
      isOpen: node.isOpen,
      children: children,
      uri: node.uri,
      sourceDictionary: PdfCosDict({
        if (style != null &&
            style.items.every((item) => pdfCosNumber(item) != null))
          'C': style,
        if (source.store.deref(raw?['F']) case final PdfCosInt flags)
          'F': flags,
      }),
      destination: index == null
          ? null
          : PdfDestination(
              pageIndex: index,
              mode: target?.mode ?? PdfDestinationMode.fit,
              left: target?.left,
              top: target?.top,
              right: target?.right,
              bottom: target?.bottom,
              zoom: target?.zoom,
            ),
    );
  }
}
