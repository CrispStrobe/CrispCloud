import 'dart:math' as math;

import '../model/wml_document.dart';
import '../properties/wml_properties.dart';
import 'word_layout.dart';

/// Shows a document on pages as wide as a window, so that its lines are
/// wrapped there and need no sideways scrolling.
///
/// The document keeps its own page setup: the view is another document whose
/// sections hold the same paragraphs, tables and pictures. Lay it out with a
/// [WordLayoutEngine] that [WordLayoutEngine.fitsNarrowPages], and without
/// updating fields, as its page numbers are not those of the document.
class WordWindowView {
  static const double _margin = 12;

  final _sections = Expando<WmlSection>();
  WmlDocument? _source;
  WmlDocument? _view;

  /// The view of [source] with pages at most [width] points wide. Between two
  /// calls it is the same object for the same document, for layouts to reuse.
  WmlDocument of(WmlDocument source, double width) {
    final view = identical(_source, source) ? _view! : WmlDocument();
    _source = source;
    _view = view
      ..sections = [
        for (final section in source.sections) _sectionOf(section, width),
      ]
      ..comments = source.comments
      ..footnotes = source.footnotes
      ..endnotes = source.endnotes
      ..sourceFootnoteSeparatorsPresent = source.sourceFootnoteSeparatorsPresent
      ..sourceBlankFootnoteSeparators = source.sourceBlankFootnoteSeparators
      ..footnoteSeparator = source.footnoteSeparator
      ..revisions = source.revisions
      ..citations = source.citations
      ..indexMarks = source.indexMarks
      ..styles = source.styles
      ..properties = source.properties
      ..trackRevisions = source.trackRevisions
      ..proofingLanguage = source.proofingLanguage
      ..complexScriptLanguage = source.complexScriptLanguage
      ..autoHyphenation = source.autoHyphenation
      ..defaultTabStop = source.defaultTabStop
      ..fieldNumberSeparators = source.fieldNumberSeparators
      ..sourceNoSpaceRaiseLower = source.sourceNoSpaceRaiseLower
      ..sourceSplitPageBreakAndParagraphMark =
          source.sourceSplitPageBreakAndParagraphMark
      ..watermark = source.watermark;
    return view;
  }

  WmlSection _sectionOf(WmlSection source, double width) {
    final size = source.pageSize;
    final fitted = math.min(size.width, width);
    var view = _sections[source];
    if (view == null || view.pageSize.width != fitted) {
      // Another section tells an incremental layout that every line of the
      // former one is out of date.
      view = _sections[source] = WmlSection();
    }
    return view
      ..blocks = source.blocks
      // No blank pages, which only keep a printed chapter on the right side.
      ..breakKind = source.breakKind == WmlSectionBreakKind.continuous
          ? WmlSectionBreakKind.continuous
          : WmlSectionBreakKind.nextPage
      ..pageSize = WmlPageSize(width: fitted, height: size.height)
      ..margins = const WmlPageMargins(
        left: _margin,
        right: _margin,
        top: _margin,
        bottom: _margin,
        header: 0,
        footer: 0,
      );
  }
}
