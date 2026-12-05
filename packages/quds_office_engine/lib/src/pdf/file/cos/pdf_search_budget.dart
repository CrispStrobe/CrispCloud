import 'dart:math' as math;

import '../decode/pdf_filters.dart';
import 'pdf_cos.dart';
import 'pdf_open_error.dart';

/// Cumulative limits shared by the cross-reference, COS and text readers.
final class PdfSearchBudget {
  PdfSearchBudget(this.textUnits);

  static const maxDepth = 48;
  static const maxXrefRevisions = 8;
  static const maxXrefEntries = 8192;
  static const maxPages = 48;
  static const _maxStream = 384 * 1024;
  int _remainingSteps = 120000;
  int _remainingInput = 2 * 1024 * 1024;
  int _remainingStream = 2 * 1024 * 1024;
  int textUnits;

  void steps([int count = 1]) {
    _remainingSteps -= count;
    if (_remainingSteps < 0) exceeded();
  }

  void input(int count) {
    _remainingInput -= count;
    if (_remainingInput < 0) exceeded();
  }

  void text(int count) {
    textUnits -= count;
    if (textUnits < 0) exceeded();
  }

  Never exceeded() => throw const PdfOpenException(
    PdfOpenError.limit,
    'PDF search budget exceeded',
  );

  PdfFilterResult decode(
    PdfCosStream stream, {
    PdfCos? Function(PdfCos?)? resolve,
    int maxOutputBytes = _maxStream,
  }) {
    steps();
    input(stream.raw.length);
    final PdfCos? filter = resolve == null
        ? stream.dict['Filter']
        : resolve(stream.dict['Filter']);
    final filters = filter is PdfCosArray
        ? filter.items
        : [if (filter != null && filter is! PdfCosNull) filter];
    if (filters.length > 3) exceeded();
    for (final (index, item) in filters.indexed) {
      final name = pdfCosName(resolve == null ? item : resolve(item));
      final wrapper = const {
        'ASCIIHexDecode',
        'AHx',
        'ASCII85Decode',
        'A85',
      }.contains(name);
      final compressed = const {
        'FlateDecode',
        'Fl',
        'LZWDecode',
        'LZW',
        'RunLengthDecode',
        'RL',
      }.contains(name);
      // A growing filter must come last so its entire output is accounted for.
      if (!wrapper && (!compressed || index != filters.length - 1)) {
        return const PdfFilterResult.unsupported('SearchStreamFilter');
      }
    }
    final result = PdfFilters.decodeResult(
      stream.raw,
      stream.dict,
      resolve: resolve,
      maxOutputBytes: math.min(
        math.min(maxOutputBytes, _maxStream),
        _remainingStream,
      ),
    );
    if (result.limitExceeded) exceeded();
    _remainingStream -= result.bytes?.length ?? 0;
    return result;
  }
}
