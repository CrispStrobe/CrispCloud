import 'dart:typed_data';

import '../cos/pdf_cos.dart';
import '../model/pdf_file.dart';
import '../model/pdf_page_info.dart';

/// Navigation objects written into the latest incremental PDF revision.
abstract final class PdfNavigationSave {
  static void write(
    PdfFile file, {
    required List<PdfCosRef> pages,
    required PdfCosDict catalog,
    required PdfCosRef Function() allocate,
    required void Function(PdfCosRef, PdfCosDict) writeObject,
  }) {
    if (!file.outlineDirty && !file.pageLabelsDirty) return;
    if (!file.canEditNavigation) {
      throw StateError('PDF navigation metadata cannot be edited');
    }
    if (file.outlineDirty) {
      final outline = file.outline;
      catalog.values.remove('Outlines');
      if (outline != null && outline.children.isNotEmpty) {
        final id = allocate();
        final level = _writeOutline(
          file,
          outline.children,
          id,
          pages,
          allocate,
          writeObject,
        );
        writeObject(
          id,
          PdfCosDict({
            'Type': const PdfCosName('Outlines'),
            'First': level.first,
            'Last': level.last,
            'Count': PdfCosInt(level.visible),
          }),
        );
        catalog['Outlines'] = id;
      }
    }

    if (file.pageLabelsDirty) {
      final rules = file.pageLabelRanges;
      catalog.values.remove('PageLabels');
      if (rules.isNotEmpty) {
        final id = allocate();
        writeObject(
          id,
          PdfCosDict({
            'Nums': PdfCosArray([
              for (final rule in rules) ...[
                PdfCosInt(rule.pageIndex),
                _pageLabel(rule),
              ],
            ]),
          }),
        );
        catalog['PageLabels'] = id;
      }
    }
  }

  static PdfCosDict _pageLabel(PdfPageLabelRange rule) {
    final style = switch (rule.style) {
      PdfPageLabelStyle.decimal => 'D',
      PdfPageLabelStyle.upperRoman => 'R',
      PdfPageLabelStyle.lowerRoman => 'r',
      PdfPageLabelStyle.upperLetters => 'A',
      PdfPageLabelStyle.lowerLetters => 'a',
      PdfPageLabelStyle.prefixOnly => null,
    };
    return PdfCosDict({
      if (style != null) 'S': PdfCosName(style),
      if (rule.prefix.isNotEmpty || style == null) 'P': _pdfText(rule.prefix),
      if (style != null && rule.start != 1) 'St': PdfCosInt(rule.start),
    });
  }

  static ({PdfCosRef first, PdfCosRef last, int visible}) _writeOutline(
    PdfFile file,
    List<PdfOutlineNode> nodes,
    PdfCosRef parent,
    List<PdfCosRef> pages,
    PdfCosRef Function() allocate,
    void Function(PdfCosRef, PdfCosDict) writeObject,
  ) {
    final refs = [for (final _ in nodes) allocate()];
    var visible = nodes.length;
    for (var index = 0; index < nodes.length; index++) {
      final node = nodes[index];
      final source = node.sourceDictionary;
      final dict = PdfCosDict({
        'Title': _pdfText(node.title),
        'Parent': parent,
        if (index > 0) 'Prev': refs[index - 1],
        if (index + 1 < nodes.length) 'Next': refs[index + 1],
        for (final key in ['C', 'F', 'SE'])
          if (source?[key] case final PdfCos value) key: value,
      });
      _writeTarget(file, dict, node, pages);
      if (node.children.isNotEmpty) {
        final child = _writeOutline(
          file,
          node.children,
          refs[index],
          pages,
          allocate,
          writeObject,
        );
        dict['First'] = child.first;
        dict['Last'] = child.last;
        dict['Count'] = PdfCosInt(node.isOpen ? child.visible : -child.visible);
        if (node.isOpen) visible += child.visible;
      }
      writeObject(refs[index], dict);
    }
    return (first: refs.first, last: refs.last, visible: visible);
  }

  static void _writeTarget(
    PdfFile file,
    PdfCosDict dict,
    PdfOutlineNode node,
    List<PdfCosRef> pages,
  ) {
    final index = node.pageIndex;
    if (index != null && index >= 0 && index < pages.length) {
      // Retain a named destination when its bookmark still resolves to that
      // target. A retargeted bookmark drops its original action provenance.
      final source = node.sourceDictionary;
      final action = file.store.asDict(source?['A']);
      final isGoTo = pdfCosName(file.store.deref(action?['S'])) == 'GoTo';
      final named = isGoTo ? (action?['D']) : null;
      final original = file.store.deref(source?['Dest'] ?? named);
      if (original is PdfCosName || original is PdfCosString) {
        // Name objects use the legacy /Dests lookup, whereas strings prefer
        // the name tree. Keep the original COS type and let readers resolve it.
        dict['Dest'] = original!;
        return;
      }
      final target =
          node.destination ??
          PdfDestination(
            pageIndex: index,
            top: node.destY,
            mode: node.destY == null
                ? PdfDestinationMode.fit
                : PdfDestinationMode.xyz,
          );
      dict['Dest'] = explicitTarget(pages[index], target);
      return;
    }

    final uri = node.uri;
    if (uri == null) return;
    final url = Uri.tryParse(uri);
    final safe = switch (url?.scheme.toLowerCase()) {
      'http' || 'https' => url!.host.isNotEmpty,
      'mailto' => url!.path.isNotEmpty,
      _ => false,
    };
    if (safe && uri.length <= PdfOutlineNode.maxTitleLength) {
      // Reconstruct only the recognized action. Imported action chains and
      // unsupported actions cannot be reattached by a navigation edit.
      dict['A'] = PdfCosDict({
        'S': const PdfCosName('URI'),
        'URI': PdfCosString(Uint8List.fromList(url!.toString().codeUnits)),
      });
    }
  }

  /// Encodes the requested view using the destination page in the output.
  static PdfCosArray explicitTarget(PdfCosRef page, PdfDestination target) {
    PdfCos coordinate(double? value) =>
        value == null ? const PdfCosNull() : PdfCosReal(value);
    return PdfCosArray([
      page,
      PdfCosName(switch (target.mode) {
        PdfDestinationMode.xyz => 'XYZ',
        PdfDestinationMode.fit => 'Fit',
        PdfDestinationMode.fitH => 'FitH',
        PdfDestinationMode.fitV => 'FitV',
        PdfDestinationMode.fitR => 'FitR',
        PdfDestinationMode.fitB => 'FitB',
        PdfDestinationMode.fitBH => 'FitBH',
        PdfDestinationMode.fitBV => 'FitBV',
      }),
      ...switch (target.mode) {
        PdfDestinationMode.xyz => [
          coordinate(target.left),
          coordinate(target.top),
          coordinate(target.zoom),
        ],
        PdfDestinationMode.fitH ||
        PdfDestinationMode.fitBH => [coordinate(target.top)],
        PdfDestinationMode.fitV ||
        PdfDestinationMode.fitBV => [coordinate(target.left)],
        PdfDestinationMode.fitR => [
          coordinate(target.left),
          coordinate(target.bottom),
          coordinate(target.right),
          coordinate(target.top),
        ],
        PdfDestinationMode.fit || PdfDestinationMode.fitB => const <PdfCos>[],
      },
    ]);
  }

  static PdfCosString _pdfText(String value) {
    final units = value.codeUnits;
    final bytes = Uint8List(2 + units.length * 2);
    bytes[0] = 0xfe;
    bytes[1] = 0xff;
    for (var index = 0; index < units.length; index++) {
      bytes[2 + 2 * index] = units[index] >> 8;
      bytes[3 + 2 * index] = units[index] & 0xff;
    }
    return PdfCosString(bytes);
  }
}
