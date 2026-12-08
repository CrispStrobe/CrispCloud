import 'dart:typed_data';

import '../../../bidi/arabic_shaping.dart';
import '../../../fonts/font_subsetter.dart';
import '../../../fonts/sfnt_parser.dart';
import '../model/pdf_file.dart';
import '../model/pdf_page_info.dart';
import '../text/pdf_std14.dart';
import 'pdf_page_graft.dart';
import 'pdf_page_organizer.dart';
import 'pdf_page_view.dart';

export 'pdf_page_organizer.dart' show PdfOrganizedPage;

/// How [PdfToolbox.extract] writes several ranges.
enum PdfExtractMode {
  /// Every range, from every source, in order, one file.
  oneFile,

  /// One file per range, including several ranges from the same file.
  perRange,
}

/// How [PdfToolbox.split] cuts one file.
enum PdfSplitKind {
  /// Groups of [PdfSplitSpec.chunk] pages.
  every,

  /// One file per page.
  burst,

  /// Odd pages (1-based) in one file.
  odd,

  /// Even pages (1-based) in one file.
  even,

  /// A file starting at each outline entry that has a page.
  bookmarks,
}

/// Split rule.
class PdfSplitSpec {
  /// PdfSplitSpec API.
  const PdfSplitSpec.every(this.chunk) : kind = PdfSplitKind.every;

  /// PdfSplitSpec API.
  const PdfSplitSpec.burst() : kind = PdfSplitKind.burst, chunk = 1;

  /// PdfSplitSpec API.
  const PdfSplitSpec.odd() : kind = PdfSplitKind.odd, chunk = 1;

  /// PdfSplitSpec API.
  const PdfSplitSpec.even() : kind = PdfSplitKind.even, chunk = 1;

  /// PdfSplitSpec API.
  const PdfSplitSpec.bookmarks() : kind = PdfSplitKind.bookmarks, chunk = 1;

  /// kind API.
  final PdfSplitKind kind;

  /// Pages per output when [kind] is [PdfSplitKind.every].
  final int chunk;
}

/// One input file and the ranges to take from it.
///
/// [ranges] is a list of range groups. A single file may contribute several
/// groups (`1-3`, `8-10`, `15`). Commas inside a group select pages of that
/// group. An empty list means the whole file, as one group.
class PdfPageSource {
  /// PdfPageSource API.
  const PdfPageSource(
    this.bytes, {
    this.ranges = const <String>[],
    this.rotate = 0,
    this.reverse = false,
  });

  /// File bytes.
  final Uint8List bytes;

  /// Range groups, 1-based. `8-` runs to the last page. Empty means all pages.
  final List<String> ranges;

  /// Extra clockwise `/Rotate`, in 90° steps. Does not swap the page box.
  final int rotate;

  /// reverse API.
  final bool reverse;
}

/// Page assembly: merge, split, extract, reorder, rotate.
///
/// Outputs are new files. Resources travel with each page.
abstract final class PdfToolbox {
  /// Maximum page count for a new copy made in the page organizer.
  static const maxOrganizedPages = PdfPageOrganizer.maxPages;

  /// Verifies that [source] can contribute pages to an organized copy.
  static void checkOrganizable(PdfFile source) =>
      PdfPageOrganizer.checkSource(source);

  /// Writes [pages] in the supplied order as a new, standalone PDF.
  ///
  /// Duplicate pages can rotate independently. Links and bookmarks to a
  /// duplicated destination use its first occurrence, except link targets
  /// within a duplicate page itself. Targets to omitted pages are removed.
  /// Original catalog-level tagging, attachments, and conformance metadata
  /// do not transfer. Standard properties come from [propertiesFrom], or
  /// from the first contributing source when omitted.
  static Uint8List organize(
    List<PdfOrganizedPage> pages, {
    PdfFile? propertiesFrom,
  }) => PdfPageOrganizer.write(pages, propertiesFrom: propertiesFrom);

  /// Concatenates [sources] in order into one PDF.
  static Uint8List merge(List<PdfPageSource> sources) {
    return _one(_slots(sources));
  }

  /// Extracts ranges. [PdfExtractMode.perRange] yields one file per group,
  /// so one source with three ranges yields three files.
  static List<Uint8List> extract(
    List<PdfPageSource> sources, {
    PdfExtractMode mode = PdfExtractMode.oneFile,
  }) {
    if (mode == PdfExtractMode.oneFile) {
      return <Uint8List>[_one(_slots(sources))];
    }
    final List<Uint8List> out = <Uint8List>[];
    for (final PdfPageSource source in sources) {
      final PdfFile file = PdfFile.open(source.bytes);
      for (final List<int> group in _groups(file, source)) {
        out.add(_one(_fromIndices(file, group, source.rotate)));
      }
    }
    if (out.isEmpty) {
      throw ArgumentError('extract produced no pages');
    }
    return out;
  }

  /// Cuts [bytes] according to [spec].
  static List<Uint8List> split(Uint8List bytes, PdfSplitSpec spec) {
    final PdfFile file = PdfFile.open(bytes);
    final List<List<int>> groups = _splitGroups(file, spec);
    final outputs = <Uint8List>[
      for (final List<int> group in groups)
        if (group.isNotEmpty) _one(_fromIndices(file, group, 0)),
    ];
    if (outputs.isEmpty) throw ArgumentError('split selected no pages');
    return outputs;
  }

  /// Keeps [order] (0-based, duplicates allowed) and drops the rest.
  static Uint8List reorder(Uint8List bytes, List<int> order) {
    final PdfFile file = PdfFile.open(bytes);
    if (order.isEmpty) {
      throw ArgumentError('reorder requires at least one page');
    }
    return _one(_fromIndices(file, order, 0));
  }

  /// Drops pages selected by [ranges] (1-based groups).
  static Uint8List remove(Uint8List bytes, List<String> ranges) {
    final PdfFile file = PdfFile.open(bytes);
    final Set<int> drop = <int>{
      for (final List<int> group in _groups(
        file,
        PdfPageSource(bytes, ranges: ranges),
      ))
        ...group,
    };
    final List<int> keep = <int>[
      for (int i = 0; i < file.pageCount; i++)
        if (!drop.contains(i)) i,
    ];
    if (keep.isEmpty) {
      throw ArgumentError('remove would leave no pages');
    }
    return _one(_fromIndices(file, keep, 0));
  }

  /// Adds [degrees] (90, 180, 270, or negative) to `/Rotate`.
  ///
  /// [ranges] empty rotates every page. The media box is not rewritten.
  static Uint8List rotate(
    Uint8List bytes, {
    int degrees = 90,
    List<String> ranges = const <String>[],
  }) {
    PdfPageView.normalizeQuarter(degrees);
    final PdfFile file = PdfFile.open(bytes);
    final Set<int> chosen = ranges.isEmpty
        ? <int>{for (int i = 0; i < file.pageCount; i++) i}
        : <int>{
            for (final List<int> group in _groups(
              file,
              PdfPageSource(bytes, ranges: ranges),
            ))
              ...group,
          };
    return _one(<PdfGraftSlot>[
      for (int i = 0; i < file.pageCount; i++)
        PdfGraftSlot.page(
          file,
          i,
          extraRotate: chosen.contains(i) ? degrees : 0,
        ),
    ]);
  }

  /// Reverses page order.
  static Uint8List reverse(Uint8List bytes) {
    final PdfFile file = PdfFile.open(bytes);
    return _one(
      _fromIndices(file, <int>[
        for (int i = file.pageCount - 1; i >= 0; i--) i,
      ], 0),
    );
  }

  /// Inserts a blank page at [index] (0-based, clamped). Does not rotate.
  static Uint8List insertBlank(
    Uint8List bytes,
    int index, {
    double width = 595.28,
    double height = 841.89,
  }) {
    final PdfFile file = PdfFile.open(bytes);
    final int at = index.clamp(0, file.pageCount);
    final List<PdfGraftSlot> slots = <PdfGraftSlot>[
      for (int i = 0; i < file.pageCount; i++) PdfGraftSlot.page(file, i),
    ];
    slots.insert(at, PdfGraftSlot.blank(width: width, height: height));
    return _one(slots);
  }

  /// Paints [text] over selected pages. Without [fontBytes] the face is
  /// Helvetica and non-Latin letters are skipped. With [fontBytes] the face
  /// is embedded and Arabic is shaped before the glyphs are shown.
  static Uint8List stamp(
    Uint8List bytes, {
    required String text,
    double fontSize = 48,
    double opacity = 0.22,
    List<String> ranges = const <String>[],
    Uint8List? fontBytes,
  }) {
    if (!fontSize.isFinite || !opacity.isFinite) {
      throw ArgumentError('Stamp font size and opacity must be finite');
    }
    final double size = fontSize < 6 ? 6 : fontSize;
    final value = text.trim();
    final face = fontBytes == null ? null : _EmbeddedStamp(fontBytes, [value]);
    if (face == null ? _pdfLiteral(value).isEmpty : face.hex(value).isEmpty) {
      throw ArgumentError('stamp text is empty');
    }
    return _decorate(
      bytes,
      ranges: ranges,
      embeddedFont: face?.bytes,
      overlay: (page, _, _) {
        final width = _textWidth(value, size, face);
        return _paintText(
          value,
          size,
          (page.width - width) / 2,
          page.height / 2,
          face,
        );
      },
      opacity: opacity,
    );
  }

  /// Footer page numbers. [pattern] may contain `{n}` and `{N}`.
  ///
  /// Optional [bates] is a prefix in the top corner (`FILE-000001`).
  /// [fontBytes] embeds that face and shapes Arabic; otherwise Helvetica.
  static Uint8List numberPages(
    Uint8List bytes, {
    String pattern = '{n} / {N}',
    int start = 1,
    String bates = '',
    int batesDigits = 6,
    String header = '',
    List<String> ranges = const <String>[],
    Uint8List? fontBytes,
  }) {
    if (batesDigits > 32) {
      throw ArgumentError('Bates padding must be at most 32 digits');
    }
    final prefix = bates.trim();
    final heading = header.trim();
    final face = fontBytes == null
        ? null
        : _EmbeddedStamp(fontBytes, [pattern, prefix, heading, '0123456789-/']);
    return _decorate(
      bytes,
      ranges: ranges,
      embeddedFont: face?.bytes,
      overlay: (page, index, count) {
        final shown = start + index;
        final label = pattern
            .replaceAll('{n}', '$shown')
            .replaceAll('{N}', '$count');
        const size = 10.0;
        final width = _textWidth(label, size, face);
        final ops = StringBuffer(
          _paintText(label, size, (page.width - width) / 2, 28, face),
        );
        if (prefix.isNotEmpty) {
          final mark =
              '$prefix-${shown.toString().padLeft(batesDigits < 1 ? 1 : batesDigits, '0')}';
          final markWidth = _textWidth(mark, 9, face);
          ops.write(
            _paintText(
              mark,
              9,
              page.width - 36 - markWidth,
              page.height - 36,
              face,
            ),
          );
        }
        if (heading.isNotEmpty) {
          ops.write(_paintText(heading, size, 36, page.height - 36, face));
        }
        return ops.toString();
      },
    );
  }

  /// Insets the visible edges by the given PDF points, preserving MediaBox.
  static Uint8List crop(
    Uint8List bytes, {
    double left = 0,
    double bottom = 0,
    double right = 0,
    double top = 0,
    List<String> ranges = const <String>[],
  }) {
    if ([
      left,
      bottom,
      right,
      top,
    ].any((inset) => !inset.isFinite || inset < 0)) {
      throw ArgumentError('Crop insets must be finite and nonnegative');
    }
    final PdfFile file = PdfFile.open(bytes);
    final Set<int> chosen = ranges.isEmpty
        ? <int>{for (int i = 0; i < file.pageCount; i++) i}
        : <int>{
            for (final List<int> group in _groups(
              file,
              PdfPageSource(bytes, ranges: ranges),
            ))
              ...group,
          };
    return _one([
      for (var index = 0; index < file.pageCount; index++)
        if (chosen.contains(index))
          _cropVisibleEdges(file, index, left, bottom, right, top)
        else
          PdfGraftSlot.page(file, index),
    ]);
  }

  static PdfGraftSlot _cropVisibleEdges(
    PdfFile file,
    int index,
    double left,
    double bottom,
    double right,
    double top,
  ) {
    final (l, b, r, t) = switch (file.pageAt(index).rotate) {
      90 => (top, left, bottom, right),
      180 => (right, top, left, bottom),
      270 => (bottom, right, top, left),
      _ => (left, bottom, right, top),
    };
    return PdfGraftSlot.page(
      file,
      index,
      cropLeft: l,
      cropBottom: b,
      cropRight: r,
      cropTop: t,
    );
  }

  static Uint8List _decorate(
    Uint8List bytes, {
    required List<String> ranges,
    required String Function(PdfPageInfo page, int index, int count) overlay,
    double opacity = 1,
    Uint8List? embeddedFont,
  }) {
    final PdfFile file = PdfFile.open(bytes);
    final Set<int> chosen = ranges.isEmpty
        ? <int>{for (int i = 0; i < file.pageCount; i++) i}
        : <int>{
            for (final List<int> group in _groups(
              file,
              PdfPageSource(bytes, ranges: ranges),
            ))
              ...group,
          };
    return _one(<PdfGraftSlot>[
      for (int i = 0; i < file.pageCount; i++)
        PdfGraftSlot.page(
          file,
          i,
          overlay: chosen.contains(i)
              ? _orientOverlay(
                  file.pageAt(i),
                  overlay(file.pageAt(i), i, file.pageCount),
                )
              : null,
          overlayOpacity: opacity,
          embeddedFont: chosen.contains(i) ? embeddedFont : null,
        ),
    ]);
  }

  static String _orientOverlay(PdfPageInfo page, String content) {
    if (content.isEmpty) return content;
    final crop = page.cropBox;
    final matrix = switch (page.rotate) {
      90 => '0 1 -1 0 ${crop.urx} ${crop.lly}',
      180 => '-1 0 0 -1 ${crop.urx} ${crop.ury}',
      270 => '0 -1 1 0 ${crop.llx} ${crop.ury}',
      _ => '1 0 0 1 ${crop.llx} ${crop.lly}',
    };
    return 'q $matrix cm\n$content Q\n';
  }

  static double _textWidth(String text, double size, _EmbeddedStamp? face) {
    if (face != null) return face.width(text, size);
    var units = 0;
    for (final rune in text.runes) {
      final byte = PdfStd14.winAnsiByte(rune);
      if (byte != null) units += PdfStd14.width('Helvetica', byte);
    }
    return units * size / 1000;
  }

  static String _paintText(
    String text,
    double size,
    double x,
    double y,
    _EmbeddedStamp? face,
  ) {
    final encoded = face == null ? _pdfLiteral(text) : face.hex(text);
    if (encoded.isEmpty) return '';
    final operand = face == null ? '($encoded)' : '<$encoded>';
    final actualText = face == null
        ? ''
        : '/Span << /ActualText <FEFF${text.codeUnits.map((unit) => unit.toRadixString(16).padLeft(4, '0')).join()}> >> BDC\n';
    final endActualText = face == null ? '' : ' EMC';
    return '${actualText}q /QzG gs 0.35 0.35 0.35 rg BT /QzF $size Tf '
        '1 0 0 1 $x $y Tm $operand Tj ET Q$endActualText\n';
  }

  static String _pdfLiteral(String text) {
    final out = StringBuffer();
    for (final rune in text.runes) {
      final byte = PdfStd14.winAnsiByte(rune);
      if (byte == null) continue;
      if (byte == 0x28 || byte == 0x29 || byte == 0x5C) {
        out.writeCharCode(0x5C);
      }
      if (byte > 0x7E) {
        out.write('\\${byte.toRadixString(8).padLeft(3, '0')}');
      } else {
        out.writeCharCode(byte);
      }
    }
    return out.toString();
  }

  /// Inserts pages from [source] at [index] (0-based).
  static Uint8List insertFrom(
    Uint8List bytes,
    int index,
    PdfPageSource source,
  ) {
    final PdfFile dest = PdfFile.open(bytes);
    final int at = index.clamp(0, dest.pageCount);
    final List<PdfGraftSlot> incoming = _slots(<PdfPageSource>[source]);
    final List<PdfGraftSlot> slots = <PdfGraftSlot>[
      for (int i = 0; i < dest.pageCount; i++) PdfGraftSlot.page(dest, i),
    ];
    slots.insertAll(at, incoming);
    return _one(slots);
  }

  /// Interleaves pages: A1, B1, A2, B2, then any remainder.
  static Uint8List mix(PdfPageSource a, PdfPageSource b) {
    final List<PdfGraftSlot> left = _slots(<PdfPageSource>[a]);
    final List<PdfGraftSlot> right = _slots(<PdfPageSource>[b]);
    final List<PdfGraftSlot> slots = <PdfGraftSlot>[];
    final int n = left.length > right.length ? left.length : right.length;
    for (int i = 0; i < n; i++) {
      if (i < left.length) {
        slots.add(left[i]);
      }
      if (i < right.length) {
        slots.add(right[i]);
      }
    }
    return _one(slots);
  }

  /// Resolves a 1-based range group against [pageCount].
  static List<int> resolveRange(String spec, int pageCount) {
    if (pageCount < 1 || pageCount > maxOrganizedPages) {
      throw ArgumentError(
        'Page count must be between 1 and $maxOrganizedPages',
      );
    }
    final raw = _normalizeRange(spec.trim());
    if (raw.isEmpty) {
      return <int>[for (int i = 0; i < pageCount; i++) i];
    }
    final List<int> out = <int>[];
    for (final String part in raw.split(',')) {
      final String token = part.trim();
      if (token.isEmpty || token == '-') {
        throw ArgumentError('Empty page range');
      }
      final int dash = token.indexOf('-');
      if (dash < 0) {
        _checkPageLimit(out.length + 1);
        out.add(_oneBased(token, pageCount) - 1);
        continue;
      }
      final String startRaw = token.substring(0, dash).trim();
      final String endRaw = token.substring(dash + 1).trim();
      final int start = startRaw.isEmpty ? 1 : _oneBased(startRaw, pageCount);
      final int end = endRaw.isEmpty ? pageCount : _oneBased(endRaw, pageCount);
      if (end < start) {
        throw ArgumentError('range $token is reversed; use reverse()');
      }
      _checkPageLimit(out.length + end - start + 1);
      for (int page = start; page <= end; page++) {
        out.add(page - 1);
      }
    }
    return out;
  }

  static String _normalizeRange(String value) {
    final out = StringBuffer();
    for (final rune in value.runes) {
      out.writeCharCode(switch (rune) {
        >= 0x0660 && <= 0x0669 => rune - 0x0660 + 0x30,
        >= 0x06F0 && <= 0x06F9 => rune - 0x06F0 + 0x30,
        0x060C => 0x2C,
        0x2013 || 0x2014 => 0x2D,
        _ => rune,
      });
    }
    return out.toString();
  }

  static void _checkPageLimit(int count) {
    if (count > maxOrganizedPages) {
      throw ArgumentError(
        'A PDF output can contain at most $maxOrganizedPages pages',
      );
    }
  }

  static List<PdfGraftSlot> _slots(List<PdfPageSource> sources) {
    final List<PdfGraftSlot> slots = <PdfGraftSlot>[];
    for (final PdfPageSource source in sources) {
      final PdfFile file = PdfFile.open(source.bytes);
      for (final List<int> group in _groups(file, source)) {
        _checkPageLimit(slots.length + group.length);
        slots.addAll(_fromIndices(file, group, source.rotate));
      }
    }
    if (slots.isEmpty) {
      throw ArgumentError('no pages selected');
    }
    return slots;
  }

  static Iterable<List<int>> _groups(PdfFile file, PdfPageSource source) sync* {
    final List<String> specs = source.ranges.isEmpty
        ? const <String>['']
        : source.ranges;
    for (final spec in specs) {
      final indices = resolveRange(spec, file.pageCount);
      yield source.reverse ? indices.reversed.toList(growable: false) : indices;
    }
  }

  static List<PdfGraftSlot> _fromIndices(
    PdfFile file,
    List<int> indices,
    int rotate,
  ) {
    return <PdfGraftSlot>[
      for (final int index in indices)
        PdfGraftSlot.page(file, index, extraRotate: rotate),
    ];
  }

  static List<List<int>> _splitGroups(PdfFile file, PdfSplitSpec spec) {
    final int n = file.pageCount;
    switch (spec.kind) {
      case PdfSplitKind.burst:
        return <List<int>>[
          for (int i = 0; i < n; i++) <int>[i],
        ];
      case PdfSplitKind.odd:
        return <List<int>>[
          <int>[for (int i = 0; i < n; i += 2) i],
        ];
      case PdfSplitKind.even:
        return <List<int>>[
          <int>[for (int i = 1; i < n; i += 2) i],
        ];
      case PdfSplitKind.every:
        final chunk = spec.chunk;
        if (chunk < 1) throw ArgumentError('Split size must be positive');
        final List<List<int>> groups = <List<int>>[];
        for (int i = 0; i < n; i += chunk) {
          final int end = i + chunk > n ? n : i + chunk;
          groups.add(<int>[for (int p = i; p < end; p++) p]);
        }
        return groups;
      case PdfSplitKind.bookmarks:
        final pages = <int>{};
        void walk(PdfOutlineNode? node) {
          if (node == null) {
            return;
          }
          final int? page = node.pageIndex;
          if (page != null && page >= 0 && page < n) pages.add(page);
          for (final PdfOutlineNode child in node.children) {
            walk(child);
          }
        }
        walk(file.outline);
        final marks = pages.toList()..sort();
        if (marks.isEmpty || marks.first != 0) {
          marks.insert(0, 0);
        }
        final List<List<int>> groups = <List<int>>[];
        for (int i = 0; i < marks.length; i++) {
          final int start = marks[i];
          final int end = i + 1 < marks.length ? marks[i + 1] : n;
          if (end > start) {
            groups.add(<int>[for (int p = start; p < end; p++) p]);
          }
        }
        return groups.isEmpty
            ? <List<int>>[
                <int>[for (int i = 0; i < n; i++) i],
              ]
            : groups;
    }
  }

  static int _oneBased(String token, int pageCount) {
    final page = RegExp(r'^[0-9]+$').hasMatch(token)
        ? int.tryParse(token)
        : null;
    if (page == null || page < 1 || page > pageCount) {
      throw ArgumentError('page $token is outside 1-$pageCount');
    }
    return page;
  }

  static Uint8List _one(List<PdfGraftSlot> slots) {
    _checkPageLimit(slots.length);
    return PdfPageGraft.write(slots);
  }
}

class _EmbeddedStamp {
  factory _EmbeddedStamp(Uint8List fontBytes, List<String> samples) {
    final font = SfntFont.parse(fontBytes);
    final subset = FontSubsetter(font).subset({
      for (final sample in samples)
        for (final char in ArabicShaper.shape(sample)) char.codePoint,
    });
    return _EmbeddedStamp._(font, subset);
  }

  _EmbeddedStamp._(this.font, this.subset);

  final SfntFont font;
  final FontSubset subset;

  Uint8List get bytes => subset.bytes;

  String hex(String text) {
    final StringBuffer out = StringBuffer();
    for (final ShapedChar char in ArabicShaper.shape(text)) {
      final int gid = subset.unicodeToNewGlyph[char.codePoint] ?? 0;
      if (gid == 0 || char.advanceFactor == 0) {
        continue;
      }
      out.write(gid.toRadixString(16).padLeft(4, '0'));
    }
    return out.toString();
  }

  double width(String text, double size) {
    var w = 0.0;
    for (final ShapedChar char in ArabicShaper.shape(text)) {
      if (char.advanceFactor == 0) {
        continue;
      }
      final int old = font.glyphIdFor(char.codePoint);
      w += font.advanceWidth(old) * size / font.unitsPerEm * char.advanceFactor;
    }
    return w;
  }
}
