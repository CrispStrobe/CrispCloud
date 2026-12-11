part of 'pdf_file.dart';

/// Page metadata and content that is interpreted on first access.
final class DeferredPdfDisplayList extends PdfDisplayList {
  DeferredPdfDisplayList._({
    required PdfFile file,
    required super.page,
    PdfDisplayList? resolved,
    List<PdfTextRun>? selectableRuns,
    // The public parameter names are part of this internal constructor, so the
    // private fields keep their names instead of becoming positional formals.
    // ignore: prefer_initializing_formals
  }) : _file = file,
       // ignore: prefer_initializing_formals
       _resolved = resolved,
       // ignore: prefer_initializing_formals
       _selectableRuns = selectableRuns,
       super(ops: const [], runs: const [], hotspots: const []);

  final PdfFile _file;
  PdfDisplayList? _resolved;
  List<PdfTextRun>? _selectableRuns;

  /// Whether this page's content has been interpreted.
  bool get isResolved => _resolved != null;

  PdfDisplayList get _content {
    final resolved = _resolved ??= _file.displayList(page.index);
    _selectableRuns = null;
    return resolved;
  }

  @override
  List<PdfTextRun> get selectableRuns =>
      _resolved?.runs ??
      (_selectableRuns ??= _file
          ._displayList(page.index, printing: false, paintImages: false)
          .runs);

  @override
  List<PdfPaintOp> get ops => _content.ops;

  @override
  List<PdfTextRun> get runs => _content.runs;

  @override
  List<PdfHotspot> get hotspots => _content.hotspots;

  @override
  Set<PdfPageRenderIssue> get issues => _content.issues;

  @override
  String? get error => _content.error;

  @override
  PdfDisplayList withPage(PdfPageInfo page) =>
      DeferredPdfDisplayList._(
        file: _file,
        page: page,
        resolved: _resolved,
        selectableRuns: _selectableRuns,
      );
}
