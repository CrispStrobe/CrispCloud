import '../cos/pdf_cos.dart';

/// Numbering styles available in a PDF page-label dictionary.
enum PdfPageLabelStyle {
  decimal,
  upperRoman,
  lowerRoman,
  upperLetters,
  lowerLetters,
  prefixOnly;

  /// Largest ordinal the editor permits for a newly authored range.
  int get maximumOrdinal => switch (this) {
    upperRoman || lowerRoman => 249999,
    upperLetters || lowerLetters => 6656,
    decimal || prefixOnly => 0x7fffffff,
  };
}

const _maxNavigationTextLength = 16382;

/// A label rule in effect from [pageIndex] until the next rule.
class PdfPageLabelRange {
  /// UTF-16 code-unit limit for a new page-label prefix.
  static const maxPrefixLength = _maxNavigationTextLength;

  const PdfPageLabelRange({
    required this.pageIndex,
    this.style = PdfPageLabelStyle.decimal,
    this.prefix = '',
    this.start = 1,
  });

  /// Zero-based index of the first page in the range.
  final int pageIndex;
  final PdfPageLabelStyle style;
  final String prefix;
  final int start;

  @override
  bool operator ==(Object other) =>
      other is PdfPageLabelRange &&
      pageIndex == other.pageIndex &&
      style == other.style &&
      prefix == other.prefix &&
      start == other.start;

  @override
  int get hashCode => Object.hash(pageIndex, style, prefix, start);
}

/// Page boxes and rotation after inheritance (ISO 32000-1 §7.7.3 / §14.11.2).
class PdfPageInfo {
  /// PdfPageInfo API.
  const PdfPageInfo({
    required this.index,
    required this.mediaBox,
    required this.cropBox,
    this.bleedBox,
    this.trimBox,
    this.artBox,
    this.rotate = 0,
    this.label = '',
  });

  /// Zero-based page index.
  final int index;

  /// mediaBox API.
  final PdfBox mediaBox;

  /// cropBox API.
  final PdfBox cropBox;

  /// bleedBox API.
  final PdfBox? bleedBox;

  /// trimBox API.
  final PdfBox? trimBox;

  /// artBox API.
  final PdfBox? artBox;

  /// /Rotate in degrees (0, 90, 180, 270).
  final int rotate;

  /// Page label when `/PageLabels` is present.
  final String label;

  /// Paint width after rotation.
  double get width =>
      rotate == 90 || rotate == 270 ? cropBox.height : cropBox.width;

  /// Paint height after rotation.
  double get height =>
      rotate == 90 || rotate == 270 ? cropBox.width : cropBox.height;
}

/// Axis-aligned PDF rectangle in user space.
class PdfBox {
  /// PdfBox API.
  const PdfBox({
    required this.llx,
    required this.lly,
    required this.urx,
    required this.ury,
  });

  /// llx API.
  final double llx;

  /// lly API.
  final double lly;

  /// urx API.
  final double urx;

  /// ury API.
  final double ury;

  /// width API.
  double get width => (urx - llx).abs();

  /// height API.
  double get height => (ury - lly).abs();
}

/// Document Info dictionary (ISO 32000-1 §14.3.3).
class PdfDocInfo {
  /// PdfDocInfo API.
  const PdfDocInfo({
    this.title = '',
    this.author = '',
    this.subject = '',
    this.keywords = '',
    this.creator = '',
    this.producer = '',
    this.language = '',
    this.creationDate = '',
    this.modificationDate = '',
    this.xmp = '',
    this.pdfAPart,
    this.pdfAConformance,
  });

  /// title API.
  final String title;

  /// author API.
  final String author;

  /// subject API.
  final String subject;

  /// keywords API.
  final String keywords;

  /// creator API.
  final String creator;

  /// producer API.
  final String producer;

  /// Document language from the catalog, or an empty string when unset.
  final String language;

  /// Original PDF date syntax when supplied by the source file.
  final String creationDate;

  /// Original PDF date syntax when supplied by the source file.
  final String modificationDate;

  /// Raw XMP packet when present.
  final String xmp;

  /// pdfAPart API.
  final String? pdfAPart;

  /// pdfAConformance API.
  final String? pdfAConformance;

  /// Maximum number of UTF-16 code units for a single edited text field.
  static const int maxTextLength = 8191;

  /// The synchronizable text must fit both a PDF string and XML 1.0.
  static bool isValidText(String value) =>
      value.length <= maxTextLength &&
      value.runes.every(
        (rune) =>
            rune == 9 ||
            rune == 10 ||
            rune == 13 ||
            (rune >= 0x20 && rune <= 0xd7ff) ||
            (rune >= 0xe000 && rune <= 0xfffd) ||
            rune >= 0x10000,
      );

  // RFC 5646 syntax, including the registered grandfathered forms that do
  // not match a regular language tag. Checking registration needs a registry
  // and is independent of writing PDF catalog language values.
  static final _languageTag = RegExp(
    r'^(?:(?:[a-z]{2,3}(?:-[a-z]{3}){0,3}|[a-z]{4,8})'
    r'(?:-[a-z]{4})?(?:-(?:[a-z]{2}|[0-9]{3}))?'
    r'(?:-(?:[0-9][a-z0-9]{3}|[a-z0-9]{5,8}))*'
    r'(?:-[0-9a-wy-z](?:-[a-z0-9]{2,8})+)*(?:-x(?:-[a-z0-9]{1,8})+)?'
    r'|x(?:-[a-z0-9]{1,8})+)$',
    caseSensitive: false,
  );
  static const _grandfatheredLanguages = {
    'en-gb-oed',
    'i-ami',
    'i-bnn',
    'i-default',
    'i-enochian',
    'i-hak',
    'i-klingon',
    'i-lux',
    'i-mingo',
    'i-navajo',
    'i-pwn',
    'i-tao',
    'i-tay',
    'i-tsu',
    'sgn-be-fr',
    'sgn-be-nl',
    'sgn-ch-de',
    'art-lojban',
    'cel-gaulish',
    'no-bok',
    'no-nyn',
    'zh-guoyu',
    'zh-hakka',
    'zh-min',
    'zh-min-nan',
    'zh-xiang',
  };

  /// Checks BCP 47 tag syntax. Empty unsets the document default language.
  static bool isValidLanguage(String value) =>
      value.isEmpty ||
      (value.length <= 255 &&
          (_languageTag.stringMatch(value) == value ||
              _grandfatheredLanguages.contains(value.toLowerCase())));

  /// Copies editable properties while retaining source metadata and markers.
  PdfDocInfo copyWith({
    String? title,
    String? author,
    String? subject,
    String? keywords,
    String? creator,
    String? language,
  }) => PdfDocInfo(
    title: title ?? this.title,
    author: author ?? this.author,
    subject: subject ?? this.subject,
    keywords: keywords ?? this.keywords,
    creator: creator ?? this.creator,
    producer: producer,
    language: language ?? this.language,
    creationDate: creationDate,
    modificationDate: modificationDate,
    xmp: xmp,
    pdfAPart: pdfAPart,
    pdfAConformance: pdfAConformance,
  );
}

/// View of a page requested by an explicit PDF destination.
enum PdfDestinationMode { xyz, fit, fitH, fitV, fitR, fitB, fitBH, fitBV }

/// A same-document destination. Coordinates are in the target page's raw PDF
/// user space, before cropping or rotation. Where the mode permits it, an
/// unspecified coordinate or [zoom] retains that component of the view.
final class PdfDestination {
  /// Creates a destination for the selected mode and target page.
  const PdfDestination({
    required this.pageIndex,
    this.mode = PdfDestinationMode.xyz,
    this.left,
    this.top,
    this.right,
    this.bottom,
    this.zoom,
  });

  /// Zero-based index of the target page.
  final int pageIndex;

  /// Positioning and scale requested by the destination.
  final PdfDestinationMode mode;

  /// Left coordinate for XYZ, FitV, FitBV and FitR.
  final double? left;

  /// Top coordinate for XYZ, FitH, FitBH and FitR.
  final double? top;

  /// Right edge of a FitR rectangle.
  final double? right;

  /// Bottom edge of a FitR rectangle.
  final double? bottom;

  /// Positive XYZ magnification factor.
  final double? zoom;

  @override
  bool operator ==(Object other) =>
      other is PdfDestination &&
      pageIndex == other.pageIndex &&
      mode == other.mode &&
      left == other.left &&
      top == other.top &&
      right == other.right &&
      bottom == other.bottom &&
      zoom == other.zoom;

  @override
  int get hashCode =>
      Object.hash(pageIndex, mode, left, top, right, bottom, zoom);
}

/// Outline node (ISO 32000-1 §12.3.3).
class PdfOutlineNode {
  /// UTF-16 code-unit limit for a new bookmark title.
  static const maxTitleLength = _maxNavigationTextLength;

  /// PdfOutlineNode API.
  PdfOutlineNode({
    required this.title,
    this._pageIndex,
    this._destY,
    this.destination,
    this.isOpen = true,
    this.uri,
    this.sourceDictionary,
    List<PdfOutlineNode>? children,
  }) : children = List.unmodifiable(children ?? const <PdfOutlineNode>[]);

  /// title API.
  final String title;

  /// pageIndex API.
  int? get pageIndex => destination?.pageIndex ?? _pageIndex;
  final int? _pageIndex;

  /// destY API.
  double? get destY => destination == null ? _destY : destination!.top;
  final double? _destY;

  /// Target page and requested view, when the item links within the document.
  final PdfDestination? destination;

  /// Initial expansion state as declared in the PDF outline.
  final bool isOpen;

  /// uri API.
  final String? uri;

  /// children API.
  final List<PdfOutlineNode> children;

  /// Original outline dictionary, for carrying presentation and destination metadata through edits.
  final PdfCosDict? sourceDictionary;

  /// Copies the bookmark with optional changes to its title, branch, or order.
  PdfOutlineNode copyWith({
    String? title,
    List<PdfOutlineNode>? children,
    bool? isOpen,
  }) => PdfOutlineNode(
    title: title ?? this.title,
    pageIndex: _pageIndex,
    destY: _destY,
    destination: destination,
    isOpen: isOpen ?? this.isOpen,
    uri: uri,
    sourceDictionary: sourceDictionary,
    children: children ?? this.children,
  );

  /// Replaces the original action with [destination]. Null creates a group.
  PdfOutlineNode withDestination(PdfDestination? destination) {
    if (destination == this.destination &&
        (destination != null || (uri == null && pageIndex == null))) {
      return this;
    }
    return PdfOutlineNode(
      title: title,
      destination: destination,
      isOpen: isOpen,
      sourceDictionary: sourceDictionary == null
          ? null
          : PdfCosDict({
              for (final key in ['C', 'F'])
                if (sourceDictionary![key] case final PdfCos value) key: value,
            }),
      children: children,
    );
  }
}

/// Resolved navigation action the host may follow.
class PdfLinkAction {
  /// PdfLinkAction API.
  const PdfLinkAction({
    this.uri,
    this._pageIndex,
    this._destY,
    this.destination,
    this.remoteFile,
    this.layerAction,
    this.kind = PdfLinkKind.uri,
  });

  /// uri API.
  final String? uri;

  /// pageIndex API.
  int? get pageIndex => destination?.pageIndex ?? _pageIndex;
  final int? _pageIndex;

  /// destY API.
  double? get destY => destination == null ? _destY : destination!.top;
  final double? _destY;

  /// Target page and requested view for internal links.
  final PdfDestination? destination;

  /// remoteFile API.
  final String? remoteFile;

  /// Optional-content state changes for a local layer link.
  final PdfLayerAction? layerAction;

  /// kind API.
  final PdfLinkKind kind;
}

/// Class PdfLinkKind.
enum PdfLinkKind { uri, goTo, goToR, named, ignored, layer }

/// One operation in a local SetOCGState navigation action.
enum PdfLayerChange { on, off, toggle }

/// State changes performed in source order without running PDF scripts.
class PdfLayerAction {
  PdfLayerAction(
    Iterable<({int objectId, PdfLayerChange change})> changes, {
    this.preserveRadioGroups = true,
  }) : changes = List.unmodifiable(changes);

  final List<({int objectId, PdfLayerChange change})> changes;
  final bool preserveRadioGroups;
}
