/// Where rows or columns begin, when some of them have a size of their own.
///
/// A snapshot: it does not follow later changes of the sheet.
final class SmlAxisOffsets {
  /// [sizes] are those that differ from [defaultSize], of indices below [count].
  SmlAxisOffsets(Map<int, double> sizes, this.defaultSize, this.count)
    : _indices =
          sizes.keys.where((index) => index >= 0 && index < count).toList()
            ..sort() {
    for (final index in _indices) {
      _adjustments.add(_adjustments.last + sizes[index]! - defaultSize);
    }
  }

  final double defaultSize;
  final int count;
  final List<int> _indices;
  final List<double> _adjustments = [0];

  /// The place where the row or column [index] begins.
  double offset(int index) {
    final at = index.clamp(0, count);
    var first = 0;
    var end = _indices.length;
    while (first < end) {
      final middle = (first + end) >> 1;
      if (_indices[middle] < at) {
        first = middle + 1;
      } else {
        end = middle;
      }
    }
    return at * defaultSize + _adjustments[first];
  }

  /// The row or column at [target]. One without a size is never there.
  int indexAt(double target) {
    if (target <= 0) return 0;
    var start = 0;
    var end = count;
    while (start + 1 < end) {
      final middle = (start + end) >> 1;
      if (offset(middle) <= target) {
        start = middle;
      } else {
        end = middle;
      }
    }
    return start;
  }
}
