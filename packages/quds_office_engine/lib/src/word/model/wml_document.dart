import '../../fonts/office_typeface.dart';
import '../../office/office_ai_origin.dart';
import '../../office/office_document_properties.dart';
import '../../opc/ole/embedded_part.dart';
import '../../opc/opc_archive.dart';
import '../../opc/relationships.dart';
import '../../visual/drawing_line_style.dart';
import '../../visual/office_visual.dart';
import '../math/omml_document.dart';
import '../properties/wml_properties.dart';
import 'word_notes.dart';
import 'word_revision.dart';
import 'word_styles.dart';
import 'word_tree.dart';

/// Class WmlBlock.
sealed class WmlBlock {
  /// WmlBlock API.
  WmlBlock();
}

/// An imported block retained for export without claiming layout support.
///
/// Used for `w:altChunk` and for any other unmodeled body-level element, kept
/// as opaque XML in document order. The XML and relationship provenance are
/// immutable, so moving or cloning the block cannot discard its external
/// content or accidentally resolve a story-local relationship in another part.
final class WmlOpaqueBlock extends WmlBlock {
  WmlOpaqueBlock({
    required this.xml,
    required this.sourcePartUri,
    required Iterable<WmlOpaqueRelationship> relationships,
    this.headerAnchor,
  }) : relationships = List<WmlOpaqueRelationship>.unmodifiable(relationships);

  final String xml;
  final String sourcePartUri;
  final List<WmlOpaqueRelationship> relationships;

  /// Flow paragraph of a recognized floating watermark in a preserved header.
  /// The original XML remains the source for export.
  final WmlParagraph? headerAnchor;
}

/// A relationship from a preserved block, resolved against its original owner.
final class WmlOpaqueRelationship {
  const WmlOpaqueRelationship({
    required this.id,
    required this.type,
    required this.target,
    required this.targetMode,
    this.contentType,
    this.sha256,
  });

  final String id;
  final String type;

  /// Absolute OPC part URI for an internal relationship, otherwise its URL.
  final String target;
  final RelationshipTargetMode targetMode;

  /// Internal payload identity prevents silently binding a cross-package copy
  /// to unrelated bytes at the same part name. External targets are not fetched.
  final String? contentType;
  final String? sha256;
}

/// Immutable native content-control metadata with an empty sdtContent shell.
///
/// The editable content is held separately in block lists or ordinary inline
/// runs. Metadata includes unmodeled control settings without claiming their
/// UI, data-binding refresh, or lock enforcement is implemented.
final class WmlContentControlData {
  WmlContentControlData({
    required this.xml,
    required this.sourcePartUri,
    required Iterable<WmlOpaqueRelationship> relationships,
    this.alias,
    this.tag,
    this.id,
  }) : relationships = List<WmlOpaqueRelationship>.unmodifiable(relationships);

  final String xml;
  final String sourcePartUri;
  final List<WmlOpaqueRelationship> relationships;
  final String? alias;
  final String? tag;
  final String? id;
}

/// A block-level content control whose children stay editable and visible.
final class WmlContentControlBlock extends WmlBlock {
  WmlContentControlBlock({required this.control, List<WmlBlock>? blocks})
    : blocks = blocks ?? <WmlBlock>[];

  final WmlContentControlData control;
  final List<WmlBlock> blocks;
}

/// Class WmlInline.
sealed class WmlInline {
  /// WmlInline API.
  WmlInline();
}

/// Zero-width boundary of an inline content control in a paragraph.
///
/// Both endpoints share the same immutable [control] object. Child runs remain
/// ordinary editable runs, so text, formatting, fields and note references are
/// not hidden inside an opaque XML node.
final class WmlContentControlBoundary extends WmlInline {
  WmlContentControlBoundary({required this.control, required this.start});

  final WmlContentControlData control;
  final bool start;
}

/// The zero-width automatic number inside a footnote or endnote body.
///
/// This is distinct from [WmlRun.noteRefId], which links body text to a note.
/// Keeping the marker in the inline sequence preserves imported placement,
/// including a marker between two text nodes in one native run.
final class WmlNoteMarker extends WmlInline {
  WmlNoteMarker({
    required this.endnote,
    required this.properties,
    this.runPropertiesXml,
  });

  final bool endnote;
  final WmlRunProps properties;

  /// Native run properties including formatting history on the marker.
  final String? runPropertiesXml;
}

/// One zero-width endpoint of a native Word bookmark range.
///
/// Endpoints remain in document order and may overlap other ranges. [id]
/// joins a start to its end within a story; [sourceXml] preserves extra native
/// attributes such as colFirst, colLast and displacedByCustomXml.
final class WmlBookmarkBoundary extends WmlInline {
  WmlBookmarkBoundary({
    required this.id,
    required this.isStart,
    this.name,
    this.sourceXml,
  });

  final String id;
  final bool isStart;
  final String? name;
  final String? sourceXml;
}

/// The parts of a complex field (`w:fldChar` / `w:instrText`).
enum WmlFieldBoundaryKind { begin, instruction, separate, end }

/// A complex-field character or instruction fragment, kept in place.
///
/// Fields whose extent is not the whole paragraph (a cross-reference inside a
/// sentence, several fields in one paragraph, nested fields, form fields,
/// fields spanning paragraphs) are kept as boundaries around their result
/// runs, which stay ordinary editable text. A paragraph holding exactly one
/// field that wraps all of its text keeps the paragraph-level representation
/// ([WmlParagraphProps.fieldInstruction]).
final class WmlFieldBoundary extends WmlInline {
  WmlFieldBoundary({
    required this.kind,
    this.text = '',
    this.sourceXml,
    this.runPropertiesXml,
  });

  final WmlFieldBoundaryKind kind;

  /// Instruction text of an [WmlFieldBoundaryKind.instruction] fragment.
  final String text;

  /// The original `w:fldChar` element (a begin keeps its `w:ffData`, i.e.
  /// form-field state, names and entries).
  final String? sourceXml;

  /// The enclosing run's `w:rPr`.
  final String? runPropertiesXml;
}

/// Inline content the model does not interpret, kept verbatim with the
/// provenance of the relationships it references — e.g. legacy VML
/// pictures, shapes and horizontal rules (`w:pict`). Without it such content
/// vanished on the first save.
final class WmlOpaqueInline extends WmlInline {
  WmlOpaqueInline({required this.content, this.runPropertiesXml});

  /// The preserved element and its relationship provenance.
  final WmlOpaqueBlock content;

  /// The enclosing run's `w:rPr`, written back around the content.
  final String? runPropertiesXml;
}

/// Class WmlRun.
class WmlRun extends WmlInline {
  /// WmlRun API.
  WmlRun({
    this.text = '',
    WmlRunProps? properties,
    this.hyperlink,
    List<int>? commentIds,
    this.noteRefId,
    this.noteRefEndnote = false,
    this.noteRefCustomMark = false,
    this.fieldInstruction,
    this.fieldLocked = false,
    this.fieldDirty,
    this.inlineVisual,
    this.formattingAnchor,
  }) : properties = properties ?? WmlRunProps(),
       commentIds = commentIds ?? <int>[];

  /// text API.
  String text;

  /// properties API.
  WmlRunProps properties;

  /// Identity retained when undo snapshots clone an authored empty run.
  Object? formattingAnchor;

  /// hyperlink API.
  WmlHyperlink? hyperlink;

  /// commentIds API.
  List<int> commentIds;

  /// `w:footnoteReference` / `w:endnoteReference` id when this run is a mark.
  int? noteRefId;

  /// True when [noteRefId] points at an endnote.
  bool noteRefEndnote;

  /// Native customMarkFollows suppresses this automatic marker and does not
  /// advance the note sequence. The authored custom text follows separately.
  bool noteRefCustomMark;

  /// Instruction for a single-run native inline field (w:fldSimple).
  ///
  /// The cached result is [text]. Complex and multi-run field containers are
  /// not represented here; paragraph-wide fields retain their existing model.
  String? fieldInstruction;

  /// A locked imported field keeps its cached result during field updates.
  bool fieldLocked;

  /// The imported dirty marker, or null when the marker was absent.
  bool? fieldDirty;

  /// Note marks and inline field results cannot be split into ordinary text.
  bool get isAtomic =>
      noteRefId != null || fieldInstruction != null || inlineVisual != null;

  /// An inline picture inside a line of text. The run's text is a single
  /// U+FFFC (Word also counts an inline picture as one character); layout
  /// gives it the picture's width and places the picture on the baseline.
  WmlVisual? inlineVisual;

  /// A floating picture owned by this paragraph. Its anchor occupies no
  /// text offsets, unlike an inline drawing's object character.
  WmlVisual? get paragraphAnchoredPicture {
    final picture = inlineVisual;
    return text.isEmpty &&
            noteRefId == null &&
            fieldInstruction == null &&
            picture?.visual.isPicture == true &&
            picture!.visual.picture.wrap != PictureWrap.inline
        ? picture
        : null;
  }
}

/// Class WmlComment.
class WmlComment {
  /// WmlComment API.
  WmlComment({
    required this.id,
    this.author = 'CrispOffice',
    this.initials = 'CO',
    this.dateIso = '',
    String text = '',
    List<WmlParagraph>? paragraphs,
    List<WmlVisual>? visuals,
    this.parentId,
    this.resolved = false,
    this.paragraphId,
  }) : paragraphs =
           paragraphs ??
           <WmlParagraph>[
             WmlParagraph(inlines: <WmlInline>[WmlRun(text: text)]),
           ],
       visuals = visuals ?? <WmlVisual>[];

  /// id API.
  int id;

  /// author API.
  String author;

  /// initials API.
  String initials;

  /// dateIso API.
  String dateIso;

  /// paragraphs API.
  List<WmlParagraph> paragraphs;

  /// visuals API.
  List<WmlVisual> visuals;

  /// parentId API.
  int? parentId;

  /// resolved API.
  bool resolved;

  /// The final comment paragraph's w14:paraId, used by native reply metadata.
  /// This is independent of the numeric [id] on the w:comment element.
  String? paragraphId;

  /// isReply API.
  bool get isReply => parentId != null;

  /// text API.
  String get text {
    final StringBuffer buffer = StringBuffer();
    for (final WmlParagraph paragraph in paragraphs) {
      final String line = paragraph.text;
      if (line.isEmpty) {
        continue;
      }
      if (buffer.isNotEmpty) {
        buffer.write('\n');
      }
      buffer.write(line);
    }
    return buffer.toString();
  }

  /// text API.
  set text(String value) {
    final WmlRunProps props = paragraphs.isEmpty
        ? WmlRunProps(fontSizeHalfPoints: 20)
        : (paragraphs.first.inlines
                  .whereType<WmlRun>()
                  .firstOrNull
                  ?.properties
                  .copy() ??
              WmlRunProps(fontSizeHalfPoints: 20));
    paragraphs
      ..clear()
      ..add(
        WmlParagraph(
          inlines: <WmlInline>[WmlRun(text: value, properties: props)],
        ),
      );
  }

  /// copy API.
  WmlComment copy() => WmlComment(
    id: id,
    author: author,
    initials: initials,
    dateIso: dateIso,
    paragraphs: <WmlParagraph>[
      for (final WmlParagraph paragraph in paragraphs)
        WmlParagraph(
          properties: paragraph.properties.copy(),
          inlines: <WmlInline>[
            for (final WmlInline inline in paragraph.inlines)
              if (inline is WmlRun)
                WmlRun(
                  text: inline.text,
                  properties: inline.properties.copy(),
                  hyperlink: inline.hyperlink,
                  commentIds: List<int>.from(inline.commentIds),
                  noteRefId: inline.noteRefId,
                  inlineVisual: inline.inlineVisual,
                  noteRefEndnote: inline.noteRefEndnote,
                  noteRefCustomMark: inline.noteRefCustomMark,
                  fieldInstruction: inline.fieldInstruction,
                  fieldLocked: inline.fieldLocked,
                  fieldDirty: inline.fieldDirty,
                )
              else
                inline,
          ],
        ),
    ],
    visuals: <WmlVisual>[
      for (final WmlVisual visual in visuals)
        WmlVisual(visual: visual.visual.copy()),
    ],
    parentId: parentId,
    resolved: resolved,
    paragraphId: paragraphId,
  );
}

/// Office-style hyperlink: heading/bookmark, web URL, or local file.
class WmlHyperlink {
  /// WmlHyperlink API.
  const WmlHyperlink({this.anchor, this.url, this.file});

  /// Internal bookmark or heading target (`w:anchor`).
  final String? anchor;

  /// url API.
  final String? url;

  /// file API.
  final String? file;

  /// isInternal API.
  bool get isInternal => anchor != null && anchor!.isNotEmpty;

  /// isWeb API.
  bool get isWeb {
    final String? value = url;
    if (value == null || value.isEmpty) {
      return false;
    }
    return value.startsWith('http://') ||
        value.startsWith('https://') ||
        value.startsWith('mailto:');
  }

  /// isFile API.
  bool get isFile => file != null && file!.isNotEmpty;

  /// displayTarget API.
  String get displayTarget => url ?? file ?? anchor ?? '';

  /// copy API.
  WmlHyperlink copy() => WmlHyperlink(anchor: anchor, url: url, file: file);

  /// fromTarget API.
  static WmlHyperlink? fromTarget(String raw) {
    final String value = raw.trim();
    if (value.isEmpty) {
      return null;
    }
    if (value.startsWith('#')) {
      return WmlHyperlink(anchor: value.substring(1));
    }
    if (value.startsWith('http://') ||
        value.startsWith('https://') ||
        value.startsWith('mailto:')) {
      return WmlHyperlink(url: value);
    }
    if (value.startsWith('file:') ||
        value.startsWith('/') ||
        value.contains('\\') ||
        RegExp(r'^[A-Za-z]:[\\/]').hasMatch(value)) {
      return WmlHyperlink(file: value);
    }
    return WmlHyperlink(anchor: value);
  }
}

/// An inline manual line, page, or column break.
sealed class WmlBreak extends WmlInline {
  /// Line breaks use an editable newline. Page and column breaks have no
  /// character offset.
  factory WmlBreak(WmlBreakType type) =>
      type == WmlBreakType.textWrapping ? _WmlTextBreak() : _WmlFlowBreak(type);

  WmlBreak._();

  /// The authored break type.
  WmlBreakType get type;
}

final class _WmlTextBreak extends WmlRun implements WmlBreak {
  _WmlTextBreak() : super(text: '\n');

  @override
  WmlBreakType get type => WmlBreakType.textWrapping;
}

final class _WmlFlowBreak extends WmlBreak {
  _WmlFlowBreak(this.type) : super._();

  @override
  final WmlBreakType type;
}

/// Class WmlObject.
class WmlObject extends WmlInline {
  /// WmlObject API.
  WmlObject({
    required this.relationshipId,
    this.embedded,
    this.width = 200,
    this.height = 120,
  });

  /// relationshipId API.
  String relationshipId;

  /// embedded API.
  IsolatedEmbeddedPackage? embedded;

  /// width API.
  double width;

  /// height API.
  double height;
}

/// Class WmlParagraph.
class WmlParagraph extends WmlBlock {
  /// WmlParagraph API.
  WmlParagraph({
    List<WmlInline>? inlines,
    WmlParagraphProps? properties,
    List<WmlContentControlData>? contentControlWrappers,
  }) : inlines = inlines ?? <WmlInline>[],
       properties = properties ?? WmlParagraphProps(),
       contentControlWrappers =
           contentControlWrappers ?? <WmlContentControlData>[];

  /// inlines API.
  List<WmlInline> inlines;

  /// properties API.
  WmlParagraphProps properties;

  /// Native block controls around this single auxiliary-story paragraph.
  ///
  /// Header/footer/comment stories expose paragraphs directly. These shells,
  /// ordered outermost first, preserve their native block wrappers while text,
  /// formatting and fields remain editable. General body controls use
  /// [WmlContentControlBlock] and retain arbitrary child-block ownership.
  final List<WmlContentControlData> contentControlWrappers;

  /// text API.
  String get text {
    if (inlines.isEmpty) return '';
    if (inlines.length == 1) {
      final inline = inlines.single;
      return inline is WmlRun ? inline.text : '';
    }
    final StringBuffer buffer = StringBuffer();
    for (final WmlInline inline in inlines) {
      if (inline is WmlRun) {
        buffer.write(inline.text);
      }
    }
    return buffer.toString();
  }
}

/// Class WmlTableCell.
enum WmlCellVerticalAlignment { top, center, bottom }

enum WmlCellEdge { top, left, bottom, right }

typedef WmlCellPadding = ({
  double? left,
  double? top,
  double? right,
  double? bottom,
});

/// Imported cell margin XML and the table direction at import.
typedef WmlSourceCellMargins = ({String xml, bool rightToLeft});

/// Direct WordprocessingML border ink. Native style names can round-trip
/// even when the renderer approximates them with a solid line.
class WmlCellBorder {
  const WmlCellBorder({
    required this.style,
    this.color,
    this.width,
    this.nativeAttributes,
  });

  final String style;
  final String? color;
  final double? width;
  final Map<String, String>? nativeAttributes;
}

typedef WordTableBorderSection = ({int start, int end, WmlCellBorder? border});

class WmlTableCell {
  /// WmlTableCell API.
  WmlTableCell({
    List<WmlBlock>? blocks,
    List<WmlContentControlData>? contentControlWrappers,
    this._gridSpan = 1,
    this.vMerge = WmlVMerge.none,
    this.width,
    this.sourceWidthXml,
    this.sourceWidthPoints,
    String? fillColor,
    this.importedStyleFill,
    this.borderTop,
    this.borderBottom,
    this.borderLeft,
    this.borderRight,
    this.verticalAlignment,
    this.noWrap,
    this._padding,
    this.sourceCellMargins,
    this.borders = const {},
    this.topBorderSections = const [],
    this.bottomBorderSections = const [],
    this.nativeTextDirection,
    this.nativeFitText,
    this.nativeShadingXml,
    this.sourceFillColor,
  }) : directFillColor = fillColor,
       blocks = blocks ?? <WmlBlock>[],
       contentControlWrappers =
           contentControlWrappers ?? <WmlContentControlData>[];

  /// blocks API.
  List<WmlBlock> blocks;

  /// Native cell-level content controls, ordered outermost first.
  final List<WmlContentControlData> contentControlWrappers;

  int _gridSpan;

  int get gridSpan => _gridSpan;
  set gridSpan(int value) {
    if (_gridSpan != value) {
      topBorderSections = const [];
      bottomBorderSections = const [];
    }
    _gridSpan = value;
  }

  /// vMerge API.
  WmlVMerge vMerge;

  /// width API.
  double? width;

  /// Native preferred-width element. Percent, automatic and nil widths cannot
  /// be represented as points and are retained until [width] is changed.
  String? sourceWidthXml;

  /// Point projection at import, used to detect an explicit width change.
  double? sourceWidthPoints;

  /// Direct, authored cell fill. A table style is exported separately.
  String? directFillColor;

  /// Style projection for callers inspecting an imported cell in isolation.
  /// Layout resolves conditional styles against the current row and column.
  String? importedStyleFill;

  String? get fillColor => directFillColor ?? importedStyleFill;
  set fillColor(String? value) => directFillColor = value;

  /// `null` inherits table grid; `false` is `w:val="nil"` / none.
  bool? borderTop;

  /// borderBottom API.
  bool? borderBottom;

  /// borderLeft API.
  bool? borderLeft;

  /// borderRight API.
  bool? borderRight;

  WmlCellVerticalAlignment? verticalAlignment;
  bool? noWrap;
  WmlCellPadding? _padding;

  /// Authored physical padding, measured in the import direction for DOCX.
  WmlCellPadding? get padding => _padding;

  set padding(WmlCellPadding? value) {
    _padding = value;
    sourceCellMargins = null;
  }

  /// Native declarations to write until the cell padding is edited.
  WmlSourceCellMargins? sourceCellMargins;

  WmlCellPadding? paddingForDirection(bool rightToLeft) {
    final padding = _padding;
    final source = sourceCellMargins;
    if (padding == null ||
        source == null ||
        source.rightToLeft == rightToLeft) {
      return padding;
    }
    return (
      left: padding.right,
      top: padding.top,
      right: padding.left,
      bottom: padding.bottom,
    );
  }

  Map<WmlCellEdge, WmlCellBorder> borders;

  /// Authored strokes along the top edge, in logical column order.
  List<WordTableBorderSection> topBorderSections;

  /// Authored strokes along the bottom edge, in logical column order.
  List<WordTableBorderSection> bottomBorderSections;

  /// Native settings retained for Word when its text flow is unsupported here.
  String? nativeTextDirection;

  /// Direct DOCX fit setting. Null leaves the setting unspecified.
  String? nativeFitText;

  bool get fitsText => const {'1', 'true', 'on'}.contains(nativeFitText);
  String? nativeShadingXml;
  String? sourceFillColor;

  WmlTableCellInsets resolveInsets(
    WmlTableCellInsets inherited, {
    bool? rightToLeft,
  }) {
    final direct = rightToLeft == null
        ? _padding
        : paddingForDirection(rightToLeft);
    if (direct == null) return inherited;
    return WmlTableCellInsets(
      left: direct.left ?? inherited.left,
      top: direct.top ?? inherited.top,
      right: direct.right ?? inherited.right,
      bottom: direct.bottom ?? inherited.bottom,
    );
  }
}

/// Native row padding with the original DOCX declarations.
typedef WmlRowCellMargins = ({String xml, Map<String, double>? edges});

/// Class WmlTableRow.
class WmlTableRow {
  /// WmlTableRow API.
  WmlTableRow({
    List<WmlTableCell>? cells,
    this.cantSplit = false,
    this.repeatHeader = false,
    this.height,
    this.heightIsExact = false,
    this.cellSpacingTwips,
    this.tableSpacingExceptionTwips,
    this.tableMarginException,
    this.gridBefore = 0,
    this.gridAfter = 0,
  }) : cells = cells ?? <WmlTableCell>[];

  /// cells API.
  List<WmlTableCell> cells;

  /// cantSplit API.
  bool cantSplit;

  /// Whether the row is designated as a table header. Only the leading
  /// contiguous designated rows repeat on continuation pages.
  bool repeatHeader;

  /// height API.
  double? height;

  /// Whether the authored height limits the row as well as sizing it.
  bool heightIsExact;

  /// Direct spacing override in the native row properties.
  int? cellSpacingTwips;

  /// Row-specific table property exception, below the direct row override.
  int? tableSpacingExceptionTwips;

  /// Row-specific padding between the table and individual cell declarations.
  WmlRowCellMargins? tableMarginException;

  WmlTableCellInsets resolveCellInsets(
    WmlTableCellInsets inherited, {
    required bool rightToLeft,
  }) {
    final edges = tableMarginException?.edges;
    if (edges == null || edges.isEmpty) return inherited;
    return WmlTableCellInsets(
      left: edges[rightToLeft ? 'end' : 'start'] ?? inherited.left,
      top: edges['top'] ?? inherited.top,
      right: edges[rightToLeft ? 'start' : 'end'] ?? inherited.right,
      bottom: edges['bottom'] ?? inherited.bottom,
    );
  }

  double? get exactHeight {
    final value = height;
    return heightIsExact && value != null && value.isFinite && value > 0
        ? value
        : null;
  }

  /// Native grid columns omitted before/after this row's physical cells.
  ///
  /// These are preserved without synthesizing editable cells. Grid surgery and
  /// grid-addressed edits require a complete grid with editable cells.
  int gridBefore;
  int gridAfter;
}

/// Class WmlVisual.
class WmlVisual extends WmlBlock {
  /// WmlVisual API.
  WmlVisual({required this.visual});

  /// visual API.
  OfficeVisual visual;
}

/// Absolutely positioned text box / shape, independent of the story flow.
class WmlFrame extends WmlBlock {
  /// WmlFrame API.
  WmlFrame({
    this.x = 72,
    this.y = 72,
    this.width = 200,
    this.height = 120,
    this.anchor = WmlFrameAnchor.page,
    this.wrap = WmlFrameWrap.none,
    this.fillColor,
    this.strokeColor,
    this.insetLeft = 8,
    this.insetTop = 8,
    this.insetRight = 8,
    this.insetBottom = 8,
    this.sourceBodyPropertiesXml,
    this.importedInsets,
    this.sourceLinePropertiesXml,
    this.importedStrokeColor,
    this.anchorParagraphProperties,
    this.hasTextBox = true,
    List<WmlBlock>? blocks,
  }) : blocks = blocks ?? <WmlBlock>[];

  /// False for an imported shape that had no text box (a plain rectangle,
  /// line or callout without text). Such a shape is written back without an
  /// empty text-box body as long as it still has no content.
  bool hasTextBox;

  /// x API.
  double x;

  /// y API.
  double y;

  /// width API.
  double width;

  /// height API.
  double height;

  /// anchor API.
  WmlFrameAnchor anchor;

  /// wrap API.
  WmlFrameWrap wrap;

  /// fillColor API.
  String? fillColor;

  /// strokeColor API.
  String? strokeColor;

  /// Text insets in points. Imported omitted values use DrawingML defaults;
  /// newly created frames match the editor's conventional eight-point padding.
  double insetLeft;
  double insetTop;
  double insetRight;
  double insetBottom;

  /// Sparse native body properties, including unsupported presentation fields.
  String? sourceBodyPropertiesXml;
  Map<String, double>? importedInsets;

  /// Native line properties. An empty string records an omitted line;
  /// null denotes a newly authored frame using the conventional one-point line.
  String? sourceLinePropertiesXml;
  String? importedStrokeColor;

  String? _cachedLineXml;
  DrawingLineStyle? _cachedLineStyle;

  /// Native outline geometry for preview. An omitted imported width retains
  /// the established hairline approximation; newly authored lines are 1 pt.
  DrawingLineStyle get lineStyle {
    if (_cachedLineStyle == null || _cachedLineXml != sourceLinePropertiesXml) {
      _cachedLineXml = sourceLinePropertiesXml;
      _cachedLineStyle = DrawingLineStyle.fromXml(
        sourceLinePropertiesXml,
        fallbackWidth: sourceLinePropertiesXml == null ? 1 : 0.8,
      );
    }
    return _cachedLineStyle!;
  }

  /// Original anchor host paragraph properties, including an omitted pPr.
  WmlParagraphProps? anchorParagraphProperties;

  /// blocks API.
  List<WmlBlock> blocks;

  /// pageX API.
  double pageX(WmlSection section) =>
      anchor == WmlFrameAnchor.margin ? section.margins.left + x : x;

  /// pageY API.
  double pageY(WmlSection section) =>
      anchor == WmlFrameAnchor.margin ? section.margins.bodyTopInset + y : y;
}

/// Class WmlEquation.
class WmlEquation extends WmlBlock {
  /// WmlEquation API.
  WmlEquation({required this.math});

  /// math API.
  OmmlEquation math;
}

/// Class WmlTocEntry.
class WmlTocEntry {
  /// WmlTocEntry API.
  WmlTocEntry({
    required this.text,
    required this.level,
    required this.headingParagraphIndex,
    this.pageNumber = 1,
  });

  /// text API.
  String text;

  /// level API.
  int level;

  /// Document paragraph index, or -1 if the imported destination is unresolved.
  int headingParagraphIndex;

  /// pageNumber API.
  int pageNumber;
}

/// Parsed presentation of an imported TOC cache. The paragraph models retain
/// sparse formatting and field-boundary locations; live items provide the text.
class WmlTocPresentation {
  WmlTocPresentation({required this.configuration, required this.paragraphs});

  (int, int, bool, int?, int?, String?) configuration;
  final List<WmlTocSourceParagraph> paragraphs;
}

/// One native TOC paragraph, with optional live title or entry ownership.
class WmlTocSourceParagraph {
  WmlTocSourceParagraph({
    required this.paragraph,
    this.title = false,
    this.entryIndex,
    this.textStart = 0,
    this.textEnd = 0,
    this.pageStart,
    this.pageEnd,
  });

  final WmlParagraph paragraph;
  final bool title;
  final int? entryIndex;
  final int textStart;
  final int textEnd;
  final int? pageStart;
  final int? pageEnd;
}

/// Live table of contents built from heading paragraphs.
class WmlToc extends WmlBlock {
  /// WmlToc API.
  WmlToc({
    this.minLevel = 1,
    this.maxLevel = 3,
    this.showPageNumbers = true,
    this.omitPageNumbersFromLevel,
    this.omitPageNumbersThroughLevel,
    this.captionLabel,
    String title = 'Table of Contents',
    List<WmlTocEntry>? entries,
    WmlParagraph? titleParagraph,
    List<WmlParagraph>? itemParagraphs,
    this.sourcePresentation,
  }) : title = title,
       entries = entries ?? <WmlTocEntry>[],
       titleParagraph =
           titleParagraph ??
           WmlParagraph(
             properties: WmlParagraphProps(
               styleId: 'TOCHeading',
               spacingAfter: 10,
               spacingBefore: 0,
             ),
             inlines: <WmlInline>[
               WmlRun(
                 text: title,
                 properties: WmlRunProps(
                   bold: true,
                   fontSizeHalfPoints: 28,
                   color: '1F4E79',
                 ),
               ),
             ],
           ),
       itemParagraphs = itemParagraphs ?? <WmlParagraph>[];

  /// minLevel API.
  int minLevel;

  /// maxLevel API.
  int maxLevel;

  /// showPageNumbers API.
  bool showPageNumbers;

  /// Native TOC \\n suppression for a bounded range of outline levels.
  int? omitPageNumbersFromLevel;
  int? omitPageNumbersThroughLevel;

  /// Whether this entry has a visible page number and dotted leader.
  bool showsPageNumberForLevel(int level) {
    if (!showPageNumbers) return false;
    final int? first = omitPageNumbersFromLevel;
    final int? last = omitPageNumbersThroughLevel;
    return first == null || last == null || level < first || level > last;
  }

  /// When set, the TOC is a table of figures for this caption label.
  String? captionLabel;

  /// title API.
  String title;

  /// entries API.
  List<WmlTocEntry> entries;

  /// titleParagraph API.
  WmlParagraph titleParagraph;

  /// itemParagraphs API.
  List<WmlParagraph> itemParagraphs;

  /// Native cached presentation, invalidated by an explicit contents refresh.
  WmlTocPresentation? sourcePresentation;
}

/// Class WmlTable.
class WmlTable extends WmlBlock {
  /// WmlTable API.
  WmlTable({
    List<double>? grid,
    List<WmlTableRow>? rows,
    WmlTableProps? properties,
  }) : grid = grid ?? <double>[],
       rows = rows ?? <WmlTableRow>[],
       properties = properties ?? WmlTableProps();

  /// grid API.
  List<double> grid;

  /// rows API.
  List<WmlTableRow> rows;

  /// properties API.
  WmlTableProps properties;
}

/// A bibliographic source referenced from the document body.
class WmlCitation {
  /// WmlCitation API.
  WmlCitation({
    required this.tag,
    required this.author,
    required this.title,
    this.year = '',
    this.pages = '',
    this.sourceXml,
    Map<String, String>? importedValues,
  }) : importedValues = importedValues == null
           ? null
           : Map<String, String>.unmodifiable(importedValues);

  /// Short tag used in the body (`(Smith 2020)`).
  String tag;

  /// author API.
  String author;

  /// title API.
  String title;

  /// year API.
  String year;

  /// pages API.
  String pages;

  /// Original native source metadata, including structured authors and fields
  /// not represented by this compact editing model.
  final String? sourceXml;

  /// Imported scalar values used to patch only deliberately changed fields.
  final Map<String, String>? importedValues;

  /// inText API.
  String get inText {
    final String yearBit = year.isEmpty ? '' : ' $year';
    return '($author$yearBit)';
  }

  /// bibliographyLine API.
  String get bibliographyLine {
    final String yearBit = year.isEmpty ? '' : ' ($year).';
    return '$author.$yearBit $title';
  }
}

/// An index term marked in the document.
class WmlIndexMark {
  /// WmlIndexMark API.
  WmlIndexMark({required this.term, required this.paragraphIndex});

  /// term API.
  String term;

  /// paragraphIndex API.
  int paragraphIndex;
}

/// How the next section starts.
enum WmlSectionBreakKind { nextPage, continuous, oddPage, evenPage }

/// Imported section XML and the modeled values that were read from it.
///
/// The immutable snapshot lets unrelated edits keep section settings that the
/// layout model does not expose, such as page numbering and document grids.
final class WmlSectionSource {
  WmlSectionSource({required this.xml, required Map<String, String> values})
    : values = Map<String, String>.unmodifiable(values);

  final String xml;
  final Map<String, String> values;
}

/// Vertical alignment of a shortened text-column separator.
enum WmlColumnSeparatorAlignment { top, middle, bottom }

/// Native ODT column separator strokes and their dash lengths in points.
enum WmlColumnSeparatorStroke {
  solid('solid', []),
  // These lengths are independent of the width of the rule.
  dotted('dotted', [0.1, 0.2]),
  dashed('dashed', [1.6, 0.5]),
  dotDashed('dot-dashed', [0.1, 0.5, 1.6, 0.5]);

  const WmlColumnSeparatorStroke(this.odfValue, this.dash);

  final String odfValue;
  final List<double> dash;
}

/// A column separator in points and percent of the column region.
typedef WmlColumnSeparator = ({
  double width,
  String color,
  double heightPercent,
  WmlColumnSeparatorAlignment alignment,
  WmlColumnSeparatorStroke stroke,
});

/// A column's relative share of the text area, including its gutter insets.
typedef WmlTextColumn = ({
  int relativeWidth,
  double startIndent,
  double endIndent,
});

/// Class WmlSection.
class WmlSection {
  /// WmlSection API.
  WmlSection({
    List<WmlBlock>? blocks,
    this.pageSize = const WmlPageSize(),
    this.margins = const WmlPageMargins(),
    this.columnCount = 1,
    this.columnSpace = 36,
    this.textColumns = const [],
    this.columnSep = false,
    this.columnSeparatorStyle,
    this.columnsFromPageStyle = false,
    this.balanceColumns,
    this.breakKind = WmlSectionBreakKind.nextPage,
    this.differentFirstPage = false,
    this.differentOddEven = false,
    this.linkToPrevious = true,
    this.lineNumbers = false,
    this.sourceProperties,
    List<WmlParagraph>? header,
    List<WmlParagraph>? footer,
    List<WmlParagraph>? firstHeader,
    List<WmlParagraph>? firstFooter,
    List<WmlParagraph>? evenHeader,
    List<WmlParagraph>? evenFooter,
    List<WmlVisual>? headerVisuals,
    List<WmlVisual>? footerVisuals,
    List<WmlVisual>? firstHeaderVisuals,
    List<WmlVisual>? firstFooterVisuals,
    List<WmlVisual>? evenHeaderVisuals,
    List<WmlVisual>? evenFooterVisuals,
  }) : blocks = blocks ?? <WmlBlock>[],
       header = header ?? <WmlParagraph>[],
       footer = footer ?? <WmlParagraph>[],
       firstHeader = firstHeader ?? <WmlParagraph>[],
       firstFooter = firstFooter ?? <WmlParagraph>[],
       evenHeader = evenHeader ?? <WmlParagraph>[],
       evenFooter = evenFooter ?? <WmlParagraph>[],
       headerVisuals = headerVisuals ?? <WmlVisual>[],
       footerVisuals = footerVisuals ?? <WmlVisual>[],
       firstHeaderVisuals = firstHeaderVisuals ?? <WmlVisual>[],
       firstFooterVisuals = firstFooterVisuals ?? <WmlVisual>[],
       evenHeaderVisuals = evenHeaderVisuals ?? <WmlVisual>[],
       evenFooterVisuals = evenFooterVisuals ?? <WmlVisual>[];

  /// blocks API.
  List<WmlBlock> blocks;

  /// pageSize API.
  WmlPageSize pageSize;

  /// margins API.
  WmlPageMargins margins;

  /// columnCount API.
  int columnCount;

  /// columnSpace API.
  double columnSpace;

  /// Authored column widths and insets. Empty uses the equal-width settings.
  List<WmlTextColumn> textColumns;

  List<WmlTextColumn> get explicitColumns =>
      textColumns.length == resolvedColumnCount && resolvedColumnCount > 1
      ? textColumns
      : const [];

  /// columnSep API.
  bool columnSep;

  /// Appearance imported from formats with styled column separators.
  WmlColumnSeparator? columnSeparatorStyle;

  /// ODT page-layout columns use the page body rather than the height of
  /// a text section and export as part of the page style.
  bool columnsFromPageStyle;

  /// Whether a text section should distribute its final text across columns.
  /// Null leaves the setting unspecified by the source.
  bool? balanceColumns;

  static const WmlColumnSeparator defaultColumnSeparator = (
    width: 0.7,
    color: 'B0B0B0',
    heightPercent: 100,
    stroke: WmlColumnSeparatorStroke.solid,
    alignment: WmlColumnSeparatorAlignment.top,
  );

  /// breakKind API.
  WmlSectionBreakKind breakKind;

  /// differentFirstPage API.
  bool differentFirstPage;

  /// differentOddEven API.
  bool differentOddEven;

  /// linkToPrevious API.
  bool linkToPrevious;

  /// lineNumbers API.
  bool lineNumbers;

  /// Unmodeled imported section settings, shared safely by section clones.
  WmlSectionSource? sourceProperties;

  /// Header/footer parts kept verbatim because the paragraph-only story
  /// model cannot represent them (e.g. a content control around a logo or a
  /// table), keyed by story: header, footer, firstHeader, firstFooter,
  /// evenHeader, evenFooter. Written back unchanged unless that story gets
  /// model content (the user replaced the header).
  final Map<String, WmlOpaqueBlock> preservedStories =
      <String, WmlOpaqueBlock>{};

  /// header API.
  List<WmlParagraph> header;

  /// footer API.
  List<WmlParagraph> footer;

  /// firstHeader API.
  List<WmlParagraph> firstHeader;

  /// firstFooter API.
  List<WmlParagraph> firstFooter;

  /// evenHeader API.
  List<WmlParagraph> evenHeader;

  /// evenFooter API.
  List<WmlParagraph> evenFooter;

  /// Pictures / drawings from the default header part.
  List<WmlVisual> headerVisuals;

  /// Pictures / drawings from the default footer part.
  List<WmlVisual> footerVisuals;

  /// Pictures / drawings from the first-page header part.
  List<WmlVisual> firstHeaderVisuals;

  /// Pictures / drawings from the first-page footer part.
  List<WmlVisual> firstFooterVisuals;

  /// Pictures / drawings from the even-page header part.
  List<WmlVisual> evenHeaderVisuals;

  /// Pictures / drawings from the even-page footer part.
  List<WmlVisual> evenFooterVisuals;

  /// headerForPage API.
  List<WmlParagraph> headerForPage(
    int pageNumber, {
    required bool firstInSection,
  }) {
    if (differentFirstPage && firstInSection && firstHeader.isNotEmpty) {
      return firstHeader;
    }
    if (differentOddEven && pageNumber.isEven && evenHeader.isNotEmpty) {
      return evenHeader;
    }
    return header;
  }

  /// Header drawings for [pageNumber] (logo, etc.).
  List<WmlVisual> headerVisualsForPage(
    int pageNumber, {
    required bool firstInSection,
  }) {
    if (differentFirstPage && firstInSection && firstHeaderVisuals.isNotEmpty) {
      return firstHeaderVisuals;
    }
    if (differentOddEven && pageNumber.isEven && evenHeaderVisuals.isNotEmpty) {
      return evenHeaderVisuals;
    }
    return headerVisuals;
  }

  /// footerForPage API.
  List<WmlParagraph> footerForPage(
    int pageNumber, {
    required bool firstInSection,
  }) {
    if (differentFirstPage && firstInSection && firstFooter.isNotEmpty) {
      return firstFooter;
    }
    if (differentOddEven && pageNumber.isEven && evenFooter.isNotEmpty) {
      return evenFooter;
    }
    return footer;
  }

  /// Footer drawings for [pageNumber].
  List<WmlVisual> footerVisualsForPage(
    int pageNumber, {
    required bool firstInSection,
  }) {
    if (differentFirstPage && firstInSection && firstFooterVisuals.isNotEmpty) {
      return firstFooterVisuals;
    }
    if (differentOddEven && pageNumber.isEven && evenFooterVisuals.isNotEmpty) {
      return evenFooterVisuals;
    }
    return footerVisuals;
  }

  /// contentWidth API.
  double get contentWidth => pageSize.width - margins.left - margins.right;

  /// contentHeight API.
  double get contentHeight =>
      pageSize.height - margins.bodyTopInset - margins.bodyBottomInset;

  /// resolvedColumnCount API.
  int get resolvedColumnCount => columnCount < 1 ? 1 : columnCount;

  /// columnWidth API.
  double get columnWidth {
    final int n = resolvedColumnCount;
    return ((contentWidth - columnSpace * (n - 1)) / n).clamp(12, contentWidth);
  }

  double _relativeColumnUnit(List<WmlTextColumn> columns) =>
      contentWidth /
      columns.fold(0, (total, column) => total + column.relativeWidth);

  double columnWidthAt(int index) {
    final columns = explicitColumns;
    if (columns.isEmpty) return columnWidth;
    final column = columns[index];
    return (_relativeColumnUnit(columns) * column.relativeWidth -
            column.startIndent -
            column.endIndent)
        .clamp(12, contentWidth);
  }

  double get narrowestColumnWidth {
    var width = columnWidthAt(0);
    for (var index = 1; index < explicitColumns.length; index++) {
      final next = columnWidthAt(index);
      if (next < width) width = next;
    }
    return width;
  }

  double columnGapBefore(int index) {
    final columns = explicitColumns;
    return columns.isEmpty
        ? columnSpace
        : columns[index - 1].endIndent + columns[index].startIndent;
  }

  /// columnOriginX API.
  double columnOriginX(int index) {
    final columns = explicitColumns;
    if (columns.isEmpty) {
      return margins.left + index * (columnWidth + columnSpace);
    }
    var units = 0;
    for (var previous = 0; previous < index; previous++) {
      units += columns[previous].relativeWidth;
    }
    return margins.left +
        units * _relativeColumnUnit(columns) +
        columns[index].startIndent;
  }
}

/// What a restricted document still allows.
enum WmlRestrictMode { readOnly, comments, forms, trackedChanges, none }

/// Optional WordprocessingML decimal and argument symbols for field codes.
typedef WmlFieldNumberSeparators = ({String? decimal, String? list});

/// Class WmlDocument.
class WmlDocument {
  /// WmlDocument API.
  WmlDocument({
    List<WmlSection>? sections,
    List<WmlComment>? comments,
    List<WmlNote>? footnotes,
    List<WmlNote>? endnotes,
    List<WmlRevision>? revisions,
    List<WmlCitation>? citations,
    List<WmlIndexMark>? indexMarks,
    List<WmlStyle>? styles,
    OfficeDocumentProperties? properties,
    this.package,
    this.trackRevisions = false,
    this.proofingLanguage,
    this.autoHyphenation = false,
    this.defaultTabStop,
    this.fieldNumberSeparators,
    this.sourceNoSpaceRaiseLower = false,
    this.sourceSplitPageBreakAndParagraphMark = false,
    this.watermark = '',
    this.restrictEditing = false,
    this.restrictMode = WmlRestrictMode.readOnly,
    this.protectionHasPassword = false,
    this.protectionFormattingRestricted = false,
    List<Map<String, String>>? mailMergeRecords,
    this.mailMergePreview = 0,
    this.sourceFileName = '',
    this.sourceByteLength,
    this.sourceFootnoteSeparatorsPresent,
    this.footnoteSeparator,
    this.zoteroDocumentData,
    this.aiOrigin,
  }) : sections = sections ?? <WmlSection>[WmlSection()],
       comments = comments ?? <WmlComment>[],
       footnotes = footnotes ?? <WmlNote>[],
       endnotes = endnotes ?? <WmlNote>[],
       revisions = revisions ?? <WmlRevision>[],
       citations = citations ?? <WmlCitation>[],
       indexMarks = indexMarks ?? <WmlIndexMark>[],
       styles = styles ?? <WmlStyle>[],
       mailMergeRecords = mailMergeRecords ?? <Map<String, String>>[],
       properties = properties ?? OfficeDocumentProperties();

  /// sections API.
  List<WmlSection> sections;

  /// comments API.
  List<WmlComment> comments;

  /// footnotes API.
  List<WmlNote> footnotes;

  /// Whether an imported footnote part declares any separator/continuation
  /// definitions. Null keeps the conventional rule for a newly authored part;
  /// false preserves explicit native absence in the editor preview.
  bool? sourceFootnoteSeparatorsPresent;

  /// Whether Word defined the normal and continuation separators as empty
  /// paragraphs with no rule. Their XML remains in the source package.
  bool sourceBlankFootnoteSeparators = false;

  /// Explicit supported separator geometry shared by footnote pages.
  /// Null retains the existing conventional or opaque native definition.
  WmlFootnoteSeparator? footnoteSeparator;

  /// endnotes API.
  List<WmlNote> endnotes;

  /// revisions API.
  List<WmlRevision> revisions;

  /// citations API.
  List<WmlCitation> citations;

  /// indexMarks API.
  List<WmlIndexMark> indexMarks;

  /// Paragraph styles written to `styles.xml` when non-empty.
  List<WmlStyle> styles;

  /// Immutable imported style objects used to preserve untouched style XML.
  final Map<String, WmlStyle> importedStyles = <String, WmlStyle>{};

  /// properties API.
  OfficeDocumentProperties properties;

  /// Bounded, immutable AI-origin declarations for exact body-text ranges.
  ///
  /// Imported malformed or future-version data remains available for an
  /// unchanged save. Null explicitly removes the owned carrier on the next
  /// save, including after a saved edit is undone. These declarations are not
  /// provider signatures or proof of how the text was produced.
  OfficeAiOriginData? aiOrigin;

  /// Canonical body projection used by the shared AI-origin contract.
  /// Headers, footers, comments and notes are outside this projection.
  /// The origin contract normalizes CRLF/CR to LF before hashing and applies
  /// entry offsets to that normalized UTF-16 text.
  String get aiOriginBodyText => paragraphs.map((p) => p.text).join('\n');

  /// package API.
  OpcPackage? package;

  /// Native Zotero document preferences staged by an editor transaction.
  /// Null preserves the imported package; an empty string explicitly removes
  /// Zotero preferences. Keeping this override after saving makes undo restore
  /// the previous preferences even though the package has already changed.
  String? zoteroDocumentData;

  /// trackRevisions API.
  bool trackRevisions;

  /// Document default language, stored in styles.xml docDefaults/rPr/lang.
  String? proofingLanguage;

  /// Document default complex-script language (docDefaults `w:lang/@w:bidi`).
  /// Read-only for proofing routing; styles.xml keeps the attribute.
  String? complexScriptLanguage;

  /// Automatic linguistic hyphenation (`w:autoHyphenation`).
  /// Explicit soft hyphens remain usable when this is disabled.
  bool autoHyphenation;

  /// Authored default tab interval in points. Null uses Word’s half inch.
  double? defaultTabStop;

  /// Native `w:decimalSymbol` and `w:listSeparator` document settings.
  WmlFieldNumberSeparators? fieldNumberSeparators;

  /// Imported `w:compat/w:noSpaceRaiseLower`: retain the paragraph's ordinary
  /// line height when raised/lowered text extends beyond it. This read-only
  /// layout snapshot is preserved in the original settings part on save.
  bool sourceNoSpaceRaiseLower;

  /// Imported `w:compat/w:splitPgBreakAndParaMark` moves the paragraph
  /// mark onto the next page after a trailing manual page break.
  /// The original settings part preserves the source on save.
  bool sourceSplitPageBreakAndParagraphMark;

  /// Diagonal / stamp watermark text painted by hosts.
  String watermark;

  /// Text of the watermark that an imported header still has in its own
  /// markup. Saving changes that shape instead of adding another one.
  String headerWatermark = '';

  /// Form / read-only protection (not file encryption).
  bool restrictEditing;

  /// restrictMode API.
  WmlRestrictMode restrictMode;

  /// Imported protection carries password/hash metadata. Hosts must not offer
  /// to remove or change it without a supported password verification flow.
  /// The original metadata remains in the native settings part on save.
  bool protectionHasPassword;

  /// Native formatting restriction, retained even when editing mode is none.
  /// Hosts without a formatting-only permission model conservatively view it.
  bool protectionFormattingRestricted;

  /// Mail-merge data rows.
  final List<Map<String, String>> mailMergeRecords;

  /// mailMergePreview API.
  int mailMergePreview;

  /// Original package file name for FILENAME fields (host-supplied).
  String sourceFileName;

  /// Original package size in bytes for FILESIZE fields (host-supplied).
  int? sourceByteLength;

  /// Content-control IDs that the *source* package already used more than
  /// once, with their counts (set by the importer). Saving tolerates these
  /// pre-existing duplicates — Word does — while edits may not add more.
  /// A field rather than side storage so it survives isolate transfer.
  Map<String, int> sourceDuplicateControlIds = <String, int>{};

  /// empty API.
  factory WmlDocument.empty({String text = '', bool? rtl}) {
    final bool useRtl = rtl ?? OfficeTypeface.isRtlText(text);
    return WmlDocument(
      sections: <WmlSection>[
        WmlSection(
          blocks: <WmlBlock>[
            WmlParagraph(
              properties: WmlParagraphProps(
                rightToLeft: useRtl ? true : null,
                justification: useRtl
                    ? WmlJustification.right
                    : WmlJustification.left,
              ),
              inlines: <WmlInline>[WmlRun(text: text)],
            ),
          ],
        ),
      ],
    );
  }

  /// paragraphs API.
  Iterable<WmlParagraph> get paragraphs sync* {
    for (final WmlSection section in sections) {
      yield* _paragraphsIn(section.blocks);
    }
  }

  /// sectionIndexOf API.
  int sectionIndexOf(WmlParagraph paragraph) {
    for (int i = 0; i < sections.length; i++) {
      for (final WmlParagraph candidate in _paragraphsIn(sections[i].blocks)) {
        if (identical(candidate, paragraph)) {
          return i;
        }
      }
    }
    return 0;
  }

  /// visuals API.
  Iterable<WmlVisual> get visuals sync* {
    for (final WmlSection section in sections) {
      yield* _visualsIn(section.blocks);
    }
    yield* inlineVisuals;
  }

  /// Pictures held inline in body text runs ([WmlRun.inlineVisual]).
  Iterable<WmlVisual> get inlineVisuals sync* {
    for (final WmlParagraph paragraph in paragraphs) {
      for (final inline in paragraph.inlines) {
        if (inline is WmlRun && inline.inlineVisual != null) {
          yield inline.inlineVisual!;
        }
      }
    }
  }

  static Iterable<WmlVisual> _visualsIn(List<WmlBlock> blocks) sync* {
    for (final block in WordTree.descendants(blocks)) {
      if (block is WmlVisual) yield block;
    }
  }

  static Iterable<WmlParagraph> _paragraphsIn(List<WmlBlock> blocks) sync* {
    yield* WordTree.paragraphs(blocks);
  }

  /// equations API.
  Iterable<WmlEquation> get equations sync* {
    for (final WmlSection section in sections) {
      yield* _equationsIn(section.blocks);
    }
  }

  static Iterable<WmlEquation> _equationsIn(List<WmlBlock> blocks) sync* {
    for (final block in WordTree.descendants(blocks)) {
      if (block is WmlEquation) yield block;
    }
  }
}
