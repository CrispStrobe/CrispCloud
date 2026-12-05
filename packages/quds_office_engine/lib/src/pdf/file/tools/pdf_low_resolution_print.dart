import 'dart:math' as math;
import 'dart:typed_data';

import '../../pdf_canvas.dart';
import '../../pdf_document.dart';
import '../cos/pdf_cos.dart';
import '../crypto/pdf_security.dart';
import '../model/pdf_file.dart';
import '../model/pdf_page_info.dart';

/// Geometry for one page in a restricted print job.
final class PdfLowResolutionPrintPageSpec {
  const PdfLowResolutionPrintPageSpec._({
    required this.sourcePage,
    required this.width,
    required this.height,
    required this.pixelWidth,
    required this.pixelHeight,
  });

  /// Crop and rotation in source user space, before applying `/UserUnit`.
  final PdfPageInfo sourcePage;

  /// Zero-based index of this page in the source document.
  int get pageIndex => sourcePage.index;

  /// Physical width in points, after crop, rotation and `/UserUnit`.
  final double width;

  /// Physical height in points, after crop, rotation and `/UserUnit`.
  final double height;

  /// Required bitmap width.
  final int pixelWidth;

  /// Required bitmap height.
  final int pixelHeight;
}

/// A compressed, opaque raster page ready for the print spool.
final class PdfLowResolutionPrintPage {
  const PdfLowResolutionPrintPage._(this._page);

  final PdfPage _page;

  /// Compressed pixel bytes retained until the spool is assembled.
  int get encodedByteLength => _page.images.single.bytes.length;
}

/// Builds an image-only print spool when the source permits low-quality print.
/// A graphics host renders each planned page using its print appearance. No
/// source document objects are written to the spool.
abstract final class PdfLowResolutionPrint {
  /// Useful resolution allowed for a restricted print job.
  static const int maxDpi = 150;

  /// Maximum edge to keep single-page bitmap allocations bounded.
  static const int maxRasterEdge = 4096;

  /// Maximum number of pages in one spool.
  static const int maxPageCount = 1024;

  /// Maximum encoded spool size in bytes.
  static const int maxSpoolBytes = 128 * 1024 * 1024;

  static const double _maxPageExtent = 14400;

  /// Validates [indices] without losing their order or repeated page numbers.
  ///
  /// Plan this job from the same PDF snapshot the host will render.
  static List<PdfLowResolutionPrintPageSpec> plan(
    PdfFile file,
    List<int> indices,
  ) {
    if (file.printQuality != PdfPrintQuality.lowResolution) {
      throw UnsupportedError('PDF does not permit a restricted print job');
    }
    if (file.redactions.isNotEmpty) {
      throw UnsupportedError(
        'Pending content removal requires a redacted copy',
      );
    }
    if (indices.isEmpty || indices.length > maxPageCount) {
      throw ArgumentError.value(
        indices.length,
        'indices',
        'Invalid page count',
      );
    }
    final geometry = <int, PdfLowResolutionPrintPageSpec>{};
    final pages = <PdfLowResolutionPrintPageSpec>[];
    for (final index in indices) {
      RangeError.checkValueInInterval(
        index,
        0,
        file.pageCount - 1,
        'pageIndex',
      );
      pages.add(geometry.putIfAbsent(index, () => _pageSpec(file, index)));
    }
    return List.unmodifiable(pages);
  }

  static PdfLowResolutionPrintPageSpec _pageSpec(PdfFile file, int index) {
    final page = file.pageAt(index);
    final crop = page.cropBox;
    final rawUnit = file.pageDict(index)['UserUnit'];
    final unit = rawUnit == null
        ? 1.0
        : pdfCosNumber(file.store.deref(rawUnit));
    if (!const {0, 90, 180, 270}.contains(page.rotate) ||
        !crop.llx.isFinite ||
        !crop.lly.isFinite ||
        !crop.urx.isFinite ||
        !crop.ury.isFinite ||
        crop.llx >= crop.urx ||
        crop.lly >= crop.ury ||
        unit == null ||
        !unit.isFinite ||
        unit <= 0) {
      throw const FormatException('Invalid PDF print page geometry');
    }
    final width = _physicalExtent(page.width * unit);
    final height = _physicalExtent(page.height * unit);
    final scale = math.min(
      maxDpi / 72,
      maxRasterEdge / math.max(width, height),
    );
    return PdfLowResolutionPrintPageSpec._(
      sourcePage: page,
      width: width,
      height: height,
      pixelWidth: math.max(1, (width * scale).floor()),
      pixelHeight: math.max(1, (height * scale).floor()),
    );
  }

  static double _physicalExtent(double extent) {
    if (!extent.isFinite || extent < 72 / maxDpi || extent > _maxPageExtent) {
      throw const FormatException('Unsupported PDF print page dimensions');
    }
    // The writer uses three decimal places. Compute the pixel limit from
    // that same size so a rounded-down MediaBox cannot raise the effective DPI.
    return double.parse(extent.toStringAsFixed(3));
  }

  /// Compresses one row-major image of straight 8-bit RGBA samples.
  /// Transparent pixels are composited onto white.
  static PdfLowResolutionPrintPage encodePage(
    PdfLowResolutionPrintPageSpec spec, {
    required Uint8List rgba,
  }) {
    final pixels = spec.pixelWidth * spec.pixelHeight;
    if (rgba.length != pixels * 4) {
      throw const FormatException('Invalid restricted print raster data');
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
    final canvas = PdfCanvas(spec.width, spec.height)
      ..drawImage('Im0', 0, 0, spec.width, spec.height);
    return PdfLowResolutionPrintPage._(
      PdfPage(
        width: spec.width,
        height: spec.height,
        content: canvas.toStream(),
        images: [
          PdfEmbeddedImage.flateRgb(
            name: 'Im0',
            width: spec.pixelWidth,
            height: spec.pixelHeight,
            rgb: rgb,
          ),
        ],
      ),
    );
  }

  /// Writes the encoded page images in order into a fresh in-memory PDF.
  static Uint8List writePages(Iterable<PdfLowResolutionPrintPage> pages) {
    final document = PdfDocument(title: 'Print job');
    var imageBytes = 0;
    for (final page in pages) {
      imageBytes += page.encodedByteLength;
      if (document.pages.length == maxPageCount || imageBytes > maxSpoolBytes) {
        throw const FormatException('Restricted print job is too large');
      }
      document.addPage(page._page);
    }
    if (document.pages.isEmpty) {
      throw ArgumentError('At least one printed page is required');
    }
    final result = document.save();
    if (result.length > maxSpoolBytes) {
      throw const FormatException('Restricted print job is too large');
    }
    return result;
  }
}
