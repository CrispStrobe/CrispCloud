import 'dart:typed_data';

import 'pdf_annot.dart';

/// Catalog `/ViewerPreferences` (ISO 32000-1 §12.2).
class PdfViewerPrefs {
  /// PdfViewerPrefs API.
  const PdfViewerPrefs({
    this.direction = 'L2R',
    this.fitWindow = false,
    this.centerWindow = false,
    this.hideToolbar = false,
    this.hideMenubar = false,
    this.hideWindowUI = false,
    this.displayDocTitle = false,
  });

  /// `/Direction`: `L2R` or `R2L`.
  final String direction;

  /// `/FitWindow`.
  final bool fitWindow;

  /// `/CenterWindow`.
  final bool centerWindow;

  /// `/HideToolbar`.
  final bool hideToolbar;

  /// `/HideMenubar`.
  final bool hideMenubar;

  /// `/HideWindowUI`.
  final bool hideWindowUI;

  /// `/DisplayDocTitle`.
  final bool displayDocTitle;
}

/// Optional content group (ISO 32000-1 §8.11).
class PdfLayer {
  /// PdfLayer API.
  PdfLayer({
    required this.name,
    required this.visible,
    this.objectId,
    this.locked = false,
    this.radioGroups = const {},
    this.matchesIntent = true,
  }) : visibleByDefault = visible;

  /// name API.
  final String name;

  /// visible API.
  bool visible;

  /// Visibility when the active configuration was applied.
  final bool visibleByDefault;

  /// Whether this layer is fixed for manual viewer toggles.
  final bool locked;

  /// Radio groups to which this layer belongs in the active configuration.
  final Set<int> radioGroups;

  /// Whether this layer affects rendering in the current configuration.
  final bool matchesIntent;

  /// objectId API.
  final int? objectId;
}

/// A PDF-authored layer configuration that can be selected in the viewer.
class PdfLayerConfiguration {
  const PdfLayerConfiguration({required this.name, this.creator = ''});

  final String name;
  final String creator;
}

/// One row of the layer panel: a heading or a selectable group with children.
class PdfLayerOrderEntry {
  const PdfLayerOrderEntry({
    this.objectId,
    this.label = '',
    this.children = const [],
  });

  final int? objectId;
  final String label;
  final List<PdfLayerOrderEntry> children;
}

/// Embedded file from the `/EmbeddedFiles` name tree.
class PdfEmbeddedFile {
  /// PdfEmbeddedFile API.
  const PdfEmbeddedFile({required this.name, required this.bytes});

  /// name API.
  final String name;

  /// bytes API.
  final Uint8List bytes;
}

/// How a signature field is treated (P6.6).
enum PdfSignatureStatus {
  /// No `/Sig` fields.
  none,

  /// `/ByteRange` covers the file except `/Contents`, but CMS was not compared.
  unverified,

  /// CMS `messageDigest` matches the ByteRange payload.
  ///
  /// This is a digest check only. It does **not** verify the signer's RSA or
  /// ECDSA signature, certificate chain, revocation or system trust. Use
  /// [PdfSignatureInfo.signatureVerified] / [PdfSignatureInfo.trusted] before
  /// presenting a document as signed.
  valid,

  /// CMS parsed, but the digest does not match the ByteRange payload.
  invalid,

  /// `/ByteRange` missing or does not cover the file (excluding `/Contents`).
  broken,

  /// Filter / SubFilter / digest algorithm is not a CMS name we inspect.
  unsupported,
}

/// Tagged-PDF node from `/StructTreeRoot` (ISO 32000 §14.7). Read-only.
class PdfStructNode {
  /// PdfStructNode API.
  PdfStructNode({
    required this.role,
    String? sourceRole,
    String? alt,
    String? actualText,
    List<PdfStructNode>? kids,
    this.pageIndex,
    this.mcid,
    this.language = '',
    this.title = '',
    this.expansion = '',
    this.namespaceUri = '',
    this.streamObjectId,
    this.streamGeneration,
    this.objectId,
    this.objectGeneration,
    this.objectText = '',
    this.hasUnresolvedPage = false,
    this.truncated = false,
  }) : sourceRole = sourceRole ?? role,
       alt = alt ?? '',
       hasAlt = alt != null,
       actualText = actualText ?? '',
       hasActualText = actualText != null,
       kids = kids == null || kids.isEmpty ? const [] : List.unmodifiable(kids);

  /// Structure type after applying the document's role mappings.
  final String role;

  /// Structure type as written in the document.
  final String sourceRole;

  /// `/Alt` when present.
  final String alt;

  /// Whether `/Alt` is present, including an explicit empty value.
  final bool hasAlt;

  /// `/ActualText` when present.
  final String actualText;

  /// Whether `/ActualText` is present, including an explicit empty value.
  final bool hasActualText;

  /// Children in logical reading order.
  final List<PdfStructNode> kids;

  /// Effective zero-based page index, inherited from an enclosing element.
  final int? pageIndex;

  /// Marked-content identifier.
  final int? mcid;

  /// Effective natural language after inheritance from the document or parent.
  final String language;

  /// Human-readable title stored in `/T`.
  final String title;

  /// Expansion of an abbreviation or acronym stored in `/E`.
  final String expansion;

  /// Explicit source namespace URI from the namespace dictionary's `/NS`.
  final String namespaceUri;

  /// MCR's optional `/Stm` object number.
  final int? streamObjectId;

  /// Generation of the MCR's optional `/Stm` object.
  final int? streamGeneration;

  /// OBJR's referenced `/Obj` object number.
  final int? objectId;

  /// Generation of the OBJR's referenced object.
  final int? objectGeneration;

  /// An annotation's description or a form widget's alternate field name.
  final String objectText;

  /// The authored or inherited page reference is not in the live page tree.
  final bool hasUnresolvedPage;

  /// The root's traversal encountered one of the reader's resource limits.
  final bool truncated;
}

/// Signature field snapshot. Creation of new signatures is out of Phase 6.
class PdfSignatureInfo {
  /// PdfSignatureInfo API.
  const PdfSignatureInfo({
    required this.fieldName,
    required this.status,
    this.byteRangeLength = 0,
  });

  /// fieldName API.
  final String fieldName;

  /// status API.
  final PdfSignatureStatus status;

  /// Length of `/ByteRange` when present.
  final int byteRangeLength;

  /// Whether the CMS `messageDigest` matched the covered bytes.
  bool get digestMatches => status == PdfSignatureStatus.valid;

  /// Whether the signer's public-key signature was cryptographically checked.
  ///
  /// Always false in the current engine; digest matching alone is not proof
  /// that the signer possessed the private key.
  bool get signatureVerified => false;

  /// Whether the signer certificate chained to a trusted root and was valid
  /// at signing time. Always false until PKIX trust is implemented.
  bool get trusted => false;
}

/// Why a PDF signature could or could not be passed to a native CMS verifier.
enum PdfSignatureInputStatus { ready, unsupported, malformed, earlierRevision }

/// Certification permissions declared by the signer in the PDF DocMDP transform.
enum PdfCertificationPermission { noChanges, formsAndSignatures, annotations }

/// Scope of a FieldMDP lock in the signed revision.
enum PdfSignedFieldScope { all, include, exclude }

/// Bounded observations about signed restrictions and the opened revision.
/// An empty list of differences does not establish DocMDP or FieldMDP compliance.
class PdfSignatureModifications {
  const PdfSignatureModifications({
    this.certification,
    this.fieldScope,
    this.fieldNames = const [],
    this.changedFields = const [],
    this.changedPages = const [],
    this.limited = false,
  });

  final PdfCertificationPermission? certification;
  final PdfSignedFieldScope? fieldScope;
  final List<String> fieldNames;
  final List<String> changedFields;

  /// One-based opened-page numbers whose existing content streams differ.
  final List<int> changedPages;

  /// A policy or comparison encountered unsupported data or reached a limit.
  final bool limited;
}

/// A signature's byte ranges, matched to its physical PDF dictionary.
/// The host verifies [cms] using bytes from zero to [gapStart] and from
/// [gapEnd] to [signedEnd]. Later bytes belong outside this verification.
class PdfSignatureInput {
  const PdfSignatureInput({
    required this.fieldName,
    required this.status,
    this.cms,
    this.gapStart = 0,
    this.gapEnd = 0,
    this.signedEnd = 0,
    this.laterRevisions = 0,
    this.modifications,
  });

  final String fieldName;
  final PdfSignatureInputStatus status;
  final Uint8List? cms;
  final int gapStart;
  final int gapEnd;
  final int signedEnd;
  final int laterRevisions;
  final PdfSignatureModifications? modifications;
}

/// Visual markup vs content-removal redaction (ISO 32000-1 §12.5.6).
enum PdfRedactMode {
  /// Annotation only; glyphs stay in the stream.
  visual,

  /// Queue the region for raster redaction. Ordinary PDF writes reject it.
  removeContent,
}

/// One redaction rectangle recorded on a page.
class PdfRedactRect {
  /// PdfRedactRect API.
  const PdfRedactRect({required this.pageIndex, required this.rect});

  /// pageIndex API.
  final int pageIndex;

  /// rect API.
  final PdfRect rect;
}
