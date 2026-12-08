import 'dart:math' as math;
import 'dart:typed_data';

import 'file/model/pdf_file.dart';
import 'file/model/pdf_page_info.dart';
import 'pdf_canvas.dart';
import 'pdf_document.dart';
import 'pdf_image.dart';
import 'pdf_save_options.dart';

/// One losslessly compressed page prepared for [PdfImageArchive].
final class PdfImageArchivePage {
  const PdfImageArchivePage._(this._page);

  final PdfPage _page;

  int get encodedImageBytes => _page.images.single.bytes.length;
}

/// Writes a rendered PDF/A-2b document from decoded sRGB pixels, with optional
/// links, bookmarks, and page labels.
abstract final class PdfImageArchive {
  static bool supportsPageSize(num width, num height) =>
      width >= 3 && width <= 14400 && height >= 3 && height <= 14400;

  /// Writes a single scan as a PDF/A-2b document.
  static Uint8List write({
    required int width,
    required int height,
    required Uint8List rgba,
    String title = 'Scan',
  }) => writePages([
    encodePage(width: width, height: height, rgba: rgba),
  ], title: title);

  /// [rgba] contains straight (unpremultiplied) 8-bit RGBA samples in row order.
  /// Transparency is composited on white. The page uses 150 dpi when its
  /// aspect ratio and the PDF/A page-boundary limits allow it.
  /// A [label] replaces the physical page number, and an empty label is valid.
  static PdfImageArchivePage encodePage({
    required int width,
    required int height,
    required Uint8List rgba,
    ({double width, double height})? pageSize,
    String? label,
    List<PdfLinkAnnot> links = const [],
  }) {
    if (width <= 0 ||
        height <= 0 ||
        width > 65535 ||
        height > 65535 ||
        width > PdfImageCodec.maxPixels ~/ height ||
        rgba.length != width * height * 4) {
      throw const FormatException('Invalid archival image dimensions or data');
    }
    final pixels = width * height;
    final minimumScale = 3 / math.min(width, height);
    final maximumScale = 14400 / math.max(width, height);
    if (minimumScale > maximumScale) {
      throw const FormatException(
        'Image aspect ratio exceeds PDF/A page limits',
      );
    }
    final scale = (72 / 150).clamp(minimumScale, maximumScale);
    final pageWidth = pageSize?.width ?? width * scale;
    final pageHeight = pageSize?.height ?? height * scale;
    if (!supportsPageSize(pageWidth, pageHeight)) {
      throw const FormatException(
        'Archive page dimensions are outside PDF/A limits',
      );
    }

    final rgb = Uint8List(pixels * 3);
    for (var source = 0, target = 0; source < rgba.length; source += 4) {
      final alpha = rgba[source + 3];
      for (var channel = 0; channel < 3; channel++) {
        final value = rgba[source + channel];
        rgb[target++] = alpha == 255
            ? value
            : 255 - ((255 - value) * alpha + 127) ~/ 255;
      }
    }

    final canvas = PdfCanvas(pageWidth, pageHeight)
      ..drawImage('Im0', 0, 0, pageWidth, pageHeight);
    return PdfImageArchivePage._(
      PdfPage(
        width: pageWidth,
        height: pageHeight,
        content: canvas.toStream(),
        label: label == null ? null : _archiveNavigationText(label),
        links: List.unmodifiable(links),
        images: [
          PdfEmbeddedImage.flateRgb(
            name: 'Im0',
            width: width,
            height: height,
            rgb: rgb,
          ),
        ],
      ),
    );
  }

  /// Assembles encoded pages in the supplied order. Bookmark page indices are
  /// zero-based and refer to that order.
  static Uint8List writePages(
    Iterable<PdfImageArchivePage> pages, {
    String title = 'Scan',
    List<PdfOutlineItem> outlines = const [],
    PdfDocInfo? properties,
  }) {
    final source = <PdfPage>[];
    var encodedBytes = 0;
    for (final page in pages) {
      encodedBytes += page.encodedImageBytes;
      if (source.length == PdfFile.maxPageCount ||
          encodedBytes > PdfFile.maxSourceBytes) {
        throw const FormatException('Archive exceeds PDF size limits');
      }
      source.add(page._page);
    }
    if (source.isEmpty) {
      throw const FormatException('Archive requires at least one image');
    }
    final sourceTitle = _archiveProperty(properties?.title);
    final language = properties?.language.trim() ?? '';
    final document = PdfDocument(
      title: sourceTitle.trim().isEmpty ? _archiveProperty(title) : sourceTitle,
      author: _archiveProperty(properties?.author),
      subject: _archiveProperty(properties?.subject),
      keywords: _archiveProperty(properties?.keywords),
      creator: _archiveProperty(properties?.creator),
      language: PdfDocInfo.isValidLanguage(language) ? language : '',
    );
    for (final page in source) {
      document.addPage(
        page.links.isEmpty
            ? page
            : PdfPage(
                width: page.width,
                height: page.height,
                content: page.content,
                label: page.label,
                images: page.images,
                links: [
                  for (final link in page.links)
                    ?_archiveLink(link, page, source),
                ],
              ),
      );
    }
    document.outlines.addAll(_archiveOutlines(outlines, source));
    final bytes = document.save(options: const PdfSaveOptions(pdfA: true));
    if (bytes.length > PdfFile.maxSourceBytes) {
      throw const FormatException('Archive exceeds PDF size limits');
    }
    return bytes;
  }

  static String _archiveProperty(String? value) {
    if (value == null || value.isEmpty) return '';
    final out = StringBuffer();
    for (final rune
        in value.replaceAll('\r\n', '\n').replaceAll('\r', '\n').runes) {
      if (out.length + (rune > 0xffff ? 2 : 1) > PdfDocInfo.maxTextLength) {
        break;
      }
      if ((rune < 32 && rune != 9 && rune != 10) ||
          (rune >= 0xd800 && rune <= 0xdfff) ||
          rune == 0xfffe ||
          rune == 0xffff) {
        continue;
      }
      out.writeCharCode(rune);
    }
    return out.toString();
  }

  static List<PdfOutlineItem> _archiveOutlines(
    List<PdfOutlineItem> source,
    List<PdfPage> pages,
  ) {
    var remaining = 4096;
    List<PdfOutlineItem> collect(List<PdfOutlineItem> items, int depth) {
      if (depth >= 64) return const [];
      final result = <PdfOutlineItem>[];
      for (final item in items) {
        if (remaining == 0) break;
        remaining--;
        final title = _archiveNavigationText(item.title);
        final children = collect(item.children, depth + 1);
        if (title.trim().isEmpty) {
          result.addAll(children);
          continue;
        }
        final index = item.pageIndex;
        if (item.hasDestination && index >= 0 && index < pages.length) {
          result.add(
            PdfOutlineItem(
              title: title,
              pageIndex: index,
              destX:
                  _destinationCoordinate(item.destX, pages[index].width) ?? 0,
              destY:
                  _destinationCoordinate(item.destY, pages[index].height) ?? 0,
              children: children,
              isOpen: item.isOpen,
            ),
          );
        } else if (children.isNotEmpty) {
          result.add(
            PdfOutlineItem.group(
              title: title,
              children: children,
              isOpen: item.isOpen,
            ),
          );
        }
      }
      return result;
    }

    return collect(source, 0);
  }

  static String _archiveNavigationText(String text) {
    final clean = StringBuffer();
    var units = 0;
    // Keep even UTF-16BE with its BOM within the PDF/A-2 string limit.
    for (final rune in text.runes) {
      units += rune > 0xffff ? 2 : 1;
      if (units > 16382) break;
      clean.writeCharCode(switch (rune) {
        < 32 || 127 => 32,
        >= 0xd800 && <= 0xdfff || 0xfffe || 0xffff => 0xfffd,
        _ => rune,
      });
    }
    return clean.toString();
  }

  static PdfLinkAnnot? _archiveLink(
    PdfLinkAnnot link,
    PdfPage page,
    List<PdfPage> pages,
  ) {
    if (![link.x, link.y, link.width, link.height].every((n) => n.isFinite)) {
      return null;
    }
    final x = math.max(0.0, link.x);
    final y = math.max(0.0, link.y);
    final width = math.min(page.width, link.x + link.width) - x;
    final height = math.min(page.height, link.y + link.height) - y;
    // The writer serializes coordinates to thousandths of a point.
    if (width < .001 || height < .001 || link.file != null) return null;

    final destination = link.destPage;
    final rawUri = link.uri;
    if (rawUri != null && destination == null) {
      if (rawUri.codeUnits.any((unit) => unit <= 32 || unit == 127)) {
        return null;
      }
      final uri = Uri.tryParse(rawUri);
      if (uri == null ||
          (uri.scheme != 'http' && uri.scheme != 'https') ||
          uri.host.isEmpty) {
        return null;
      }
      final normalized = uri.toString();
      // The normalized URI is ASCII. PDF/A-2 limits the decoded string size.
      if (normalized.length >= 32768) return null;
      return PdfLinkAnnot(
        x: x,
        y: y,
        width: width,
        height: height,
        uri: normalized,
      );
    }
    if (rawUri != null ||
        destination == null ||
        destination < 0 ||
        destination >= pages.length) {
      return null;
    }
    final target = pages[destination];
    return PdfLinkAnnot(
      x: x,
      y: y,
      width: width,
      height: height,
      destPage: destination,
      destX: _destinationCoordinate(link.destX, target.width),
      destY: _destinationCoordinate(link.destY, target.height),
    );
  }

  static double? _destinationCoordinate(double? coordinate, double limit) =>
      coordinate != null && coordinate.isFinite
      ? coordinate.clamp(0, limit)
      : null;
}
