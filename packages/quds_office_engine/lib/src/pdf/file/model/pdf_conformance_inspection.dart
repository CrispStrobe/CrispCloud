import '../cos/pdf_cos.dart';
import 'pdf_file.dart';
import 'pdf_metadata_xmp.dart';

/// Whether document-level XMP was available for inspection.
enum PdfConformanceMetadataStatus { absent, parsed, unreadable, malformed }

/// Observed contradictions or missing evidence in a declared PDF profile.
enum PdfConformanceIssue {
  metadataUnreadable,
  metadataMalformed,
  pdfAIdentificationMalformed,
  pdfUaIdentificationMalformed,
  pdfAUnsupportedEdition,
  pdfUaUnsupportedEdition,
  pdfAVersionMismatch,
  pdfUaVersionMismatch,
  pdfAEncrypted,
  structureTreeMissing,
  structureTreeEmpty,
  structureTreeTruncated,
  markedFlagMissing,
  suspectsFlagSet,
  xmpTitleMissing,
  displayDocTitleDisabled,
  documentLanguageMissing,
}

/// The family of the PDF subset declared by the document.
enum PdfProfileFamily { archival, accessibility }

/// A declaration found in the document XMP. It is not a validation result.
final class PdfDeclaredProfile {
  const PdfDeclaredProfile._({
    required this.family,
    required this.part,
    this.conformance,
    this.revision,
    this.amendment,
    this.corrigendum,
  });

  final PdfProfileFamily family;
  final int part;
  final String? conformance;
  final int? revision;
  final String? amendment;
  final String? corrigendum;

  /// Common profile name without implying the document passed validation.
  String get label => switch (family) {
    PdfProfileFamily.archival => 'PDF/A-$part${conformance ?? ''}',
    PdfProfileFamily.accessibility => 'PDF/UA-$part',
  };
}

/// Limited inspection of file-level metadata and structural signals.
///
/// This does not test the many page, font, semantic, and manual requirements
/// of PDF/A or PDF/UA. An empty issue list only means these checks found no
/// concern. Identification metadata alone does not establish conformance.
final class PdfConformanceInspection {
  const PdfConformanceInspection._({
    required this.pdfA,
    required this.pdfUa,
    required this.hasPdfAIdentification,
    required this.hasPdfUaIdentification,
    required this.metadataStatus,
    required this.effectivePdfVersion,
    required this.hasStructureTree,
    required this.marked,
    required this.suspects,
    required this.documentLanguage,
    required this.xmpTitle,
    required this.displayDocTitle,
    required this.issues,
  });

  final PdfDeclaredProfile? pdfA;
  final PdfDeclaredProfile? pdfUa;

  /// Includes malformed identification metadata whose profile is ambiguous.
  final bool hasPdfAIdentification;
  final bool hasPdfUaIdentification;
  final PdfConformanceMetadataStatus metadataStatus;
  final String effectivePdfVersion;
  final bool hasStructureTree;

  /// Null indicates a missing flag or a value other than a COS boolean.
  final bool? marked;
  final bool? suspects;
  final String documentLanguage;
  final String xmpTitle;
  final bool displayDocTitle;
  final List<PdfConformanceIssue> issues;

  /// Inspects the current metadata, including pending document property edits.
  ///
  /// The parser resolves RDF by namespace URI and limits XML size, node count
  /// and nesting. Only the document subject participates in identification.
  static PdfConformanceInspection inspect(PdfFile file) {
    final store = file.store;
    final catalog = store.asDict(store.xref.trailer['Root']);
    final xmp = file.parsedDocumentXmp;
    final rawMetadata = catalog?['Metadata'];
    final metadataStatus = xmp != null
        ? PdfConformanceMetadataStatus.parsed
        : file.documentXmp.isNotEmpty
        ? PdfConformanceMetadataStatus.malformed
        : rawMetadata != null && rawMetadata is! PdfCosNull
        ? PdfConformanceMetadataStatus.unreadable
        : PdfConformanceMetadataStatus.absent;

    final archival = _Identification.read(xmp, PdfProfileFamily.archival);
    final accessibility = _Identification.read(
      xmp,
      PdfProfileFamily.accessibility,
    );
    final pdfA = archival.profile;
    final pdfUa = accessibility.profile;
    final version = _effectiveVersion(
      file.version,
      pdfCosName(store.deref(catalog?['Version'])),
    );
    final markInfo = store.asDict(catalog?['MarkInfo']);
    final preferences = store.asDict(catalog?['ViewerPreferences']);
    bool? flag(PdfCosDict? dictionary, String key) =>
        switch (store.deref(dictionary?[key])) {
          PdfCosBool(:final value) => value,
          _ => null,
        };
    final marked = flag(markInfo, 'Marked');
    final suspects = flag(markInfo, 'Suspects');
    final displayDocTitle = flag(preferences, 'DisplayDocTitle') ?? false;
    final structure = file.structTree;
    final language = file.info.language;
    final xmpTitle =
        xmp?.read(PdfMetadataField.title, allowPdfAlias: false) ?? '';
    final uaPart = pdfUa?.part;
    final isKnownUa = uaPart == 1 || uaPart == 2;
    final expectsTree = pdfA?.conformance == 'A' || isKnownUa || marked == true;
    final issues = [
      if (metadataStatus == PdfConformanceMetadataStatus.unreadable)
        PdfConformanceIssue.metadataUnreadable,
      if (metadataStatus == PdfConformanceMetadataStatus.malformed)
        PdfConformanceIssue.metadataMalformed,
      if (archival.malformed) PdfConformanceIssue.pdfAIdentificationMalformed,
      if (accessibility.malformed)
        PdfConformanceIssue.pdfUaIdentificationMalformed,
      if (archival.unknownEdition) PdfConformanceIssue.pdfAUnsupportedEdition,
      if (accessibility.unknownEdition)
        PdfConformanceIssue.pdfUaUnsupportedEdition,
      if (pdfA != null &&
          (pdfA.part == 4 && !_pdfA4Header.hasMatch(file.version) ||
              pdfA.part <= 3 && !version.startsWith('1.')))
        PdfConformanceIssue.pdfAVersionMismatch,
      if (uaPart == 2 && version != '2.0' ||
          uaPart == 1 && !version.startsWith('1.'))
        PdfConformanceIssue.pdfUaVersionMismatch,
      if (archival.present && file.encrypted) PdfConformanceIssue.pdfAEncrypted,
      if (expectsTree && structure == null)
        PdfConformanceIssue.structureTreeMissing,
      if (expectsTree && structure != null && structure.kids.isEmpty)
        PdfConformanceIssue.structureTreeEmpty,
      if (structure?.truncated ?? false)
        PdfConformanceIssue.structureTreeTruncated,
      if (uaPart == 1 && marked != true) PdfConformanceIssue.markedFlagMissing,
      if (suspects == true) PdfConformanceIssue.suspectsFlagSet,
      if (isKnownUa && xmpTitle.trim().isEmpty)
        PdfConformanceIssue.xmpTitleMissing,
      if (isKnownUa && !displayDocTitle)
        PdfConformanceIssue.displayDocTitleDisabled,
      if (uaPart == 2 && language.trim().isEmpty)
        PdfConformanceIssue.documentLanguageMissing,
    ];
    return PdfConformanceInspection._(
      pdfA: pdfA,
      pdfUa: pdfUa,
      hasPdfAIdentification: archival.present,
      hasPdfUaIdentification: accessibility.present,
      metadataStatus: metadataStatus,
      effectivePdfVersion: version,
      hasStructureTree: structure != null,
      marked: marked,
      suspects: suspects,
      documentLanguage: _excerpt(language, 255),
      xmpTitle: _excerpt(xmpTitle, 8191),
      displayDocTitle: displayDocTitle,
      issues: List.unmodifiable(issues),
    );
  }
}

String _excerpt(String value, int codeUnits) {
  if (value.length <= codeUnits) return value;
  final last = value.codeUnitAt(codeUnits - 1);
  final end = last >= 0xd800 && last <= 0xdbff ? codeUnits - 1 : codeUnits;
  return '${value.substring(0, end)}…';
}

final _pdfVersion = RegExp(r'^([1-9][0-9]{0,2})\.([0-9]{1,3})$');
// ISO 19005-4 §6.1.2 requires the %PDF-2.n header, with any one-digit n.
final _pdfA4Header = RegExp(r'^2\.[0-9]$');

String _effectiveVersion(String header, String? catalog) {
  (int, int)? number(String? version) {
    final match = version == null ? null : _pdfVersion.firstMatch(version);
    return match == null
        ? null
        : (int.parse(match.group(1)!), int.parse(match.group(2)!));
  }

  final fromHeader = number(header);
  final fromCatalog = number(catalog);
  if (fromCatalog != null &&
      (fromHeader == null ||
          fromCatalog.$1 > fromHeader.$1 ||
          fromCatalog.$1 == fromHeader.$1 && fromCatalog.$2 > fromHeader.$2)) {
    return catalog!;
  }
  return header;
}

final _partNumber = RegExp(r'^[1-9][0-9]{0,5}$');
final _revisionYear = RegExp(r'^[1-9][0-9]{3}$');
final _conformanceLetter = RegExp(r'^[A-Z]$');

final class _Identification {
  const _Identification({
    this.profile,
    this.present = false,
    this.malformed = false,
    this.unknownEdition = false,
  });

  final PdfDeclaredProfile? profile;
  final bool present;
  final bool malformed;
  final bool unknownEdition;

  static _Identification read(PdfMetadataXmp? xmp, PdfProfileFamily family) {
    if (xmp == null) return const _Identification();
    final archival = family == PdfProfileFamily.archival;
    final namespace = archival
        ? 'http://www.aiim.org/pdfa/ns/id/'
        : 'http://www.aiim.org/pdfua/ns/id/';
    final declarations = xmp.identificationValues(namespace, {
      'part',
      'rev',
      'amd',
      'corr',
      if (archival) 'conformance',
    });
    if (declarations.isEmpty) return const _Identification();
    var malformed = false;

    String? scalar(String key) {
      final values = declarations[key];
      if (values == null) return null;
      if (values.remove(null)) malformed = true;
      // The standards treat empty optional ID fields as absent.
      values.remove('');
      if (values.length > 1) malformed = true;
      return values.singleOrNull;
    }

    final partValue = scalar('part');
    final revisionValue = scalar('rev');
    final amendment = scalar('amd');
    final corrigendum = scalar('corr');
    final conformance = archival ? scalar('conformance') : null;

    final part = partValue != null && _partNumber.hasMatch(partValue)
        ? int.tryParse(partValue)
        : null;
    if (part == null) {
      return const _Identification(present: true, malformed: true);
    }
    final revision =
        revisionValue != null && _revisionYear.hasMatch(revisionValue)
        ? int.tryParse(revisionValue)
        : null;
    if (revisionValue != null && revision == null) malformed = true;

    final expectedRevision = switch ((family, part)) {
      (PdfProfileFamily.archival, 4) => 2020,
      (PdfProfileFamily.accessibility, 2) => 2024,
      _ => null,
    };
    if (expectedRevision != null && revision == null) malformed = true;
    if (archival) {
      final acceptedLevel = switch (part) {
        1 => conformance == 'A' || conformance == 'B',
        2 || 3 => const {'A', 'B', 'U'}.contains(conformance),
        4 => conformance == null || conformance == 'E' || conformance == 'F',
        _ => true,
      };
      if (!acceptedLevel) malformed = true;
    }

    return _Identification(
      profile: PdfDeclaredProfile._(
        family: family,
        part: part,
        conformance:
            conformance != null && _conformanceLetter.hasMatch(conformance)
            ? conformance
            : null,
        revision: revision,
        amendment: amendment == null ? null : _excerpt(amendment, 64),
        corrigendum: corrigendum == null ? null : _excerpt(corrigendum, 64),
      ),
      present: true,
      malformed: malformed,
      unknownEdition:
          part > (archival ? 4 : 2) ||
          revision != null && revision != expectedRevision ||
          amendment != null ||
          corrigendum != null,
    );
  }
}
