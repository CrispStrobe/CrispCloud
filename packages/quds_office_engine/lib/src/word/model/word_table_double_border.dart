typedef WordTableDoubleBorderWidths = ({
  double inner,
  double gap,
  double outer,
});

/// Word widths are eighths of a point. OpenDocument stores the three
/// components separately, in inner, gap, outer order.
enum WordTableDoubleBorder {
  equal('double'),
  thinThickSmall('thinThickSmallGap'),
  thickThinSmall('thickThinSmallGap'),
  thinThickMedium('thinThickMediumGap'),
  thickThinMedium('thickThinMediumGap'),
  thinThickLarge('thinThickLargeGap'),
  thickThinLarge('thickThinLargeGap');

  const WordTableDoubleBorder(this.nativeStyle);

  final String nativeStyle;
  static final _byStyle = {
    for (final style in values) style.nativeStyle: style,
  };

  static WordTableDoubleBorder? forStyle(String name) => _byStyle[name];

  WordTableDoubleBorderWidths components(double width) => switch (this) {
    equal => (inner: width / 3, gap: width / 3, outer: width / 3),
    thinThickSmall => (inner: 0.75, gap: 0.75, outer: width),
    thickThinSmall => (inner: width, gap: 0.75, outer: 0.75),
    thinThickMedium => (inner: width / 2, gap: width / 2, outer: width),
    thickThinMedium => (inner: width, gap: width / 2, outer: width / 2),
    thinThickLarge => (inner: 0.75, gap: width, outer: 1.5),
    thickThinLarge => (inner: 1.5, gap: width, outer: 0.75),
  };

  static ({WordTableDoubleBorder style, double width})? fromComponents(
    WordTableDoubleBorderWidths ink, {
    double? totalWidth,
  }) {
    bool matches(WordTableDoubleBorderWidths expected, double tolerance) =>
        (ink.inner - expected.inner).abs() <= tolerance &&
        (ink.gap - expected.gap).abs() <= tolerance &&
        (ink.outer - expected.outer).abs() <= tolerance;

    if (totalWidth != null) {
      // Prefer the declared width when the three authored components agree.
      // This keeps custom ODT widths without changing the preset matching
      // used for documents that round total and component widths separately.
      for (final style in values) {
        final width = switch (style) {
          equal => totalWidth,
          thinThickSmall || thickThinSmall => totalWidth - 1.5,
          thinThickMedium || thickThinMedium => totalWidth / 2,
          thinThickLarge || thickThinLarge => totalWidth - 2.25,
        };
        if (width >= 0.25 &&
            width <= 12 &&
            matches(style.components(width), 0.000002)) {
          return (style: style, width: width);
        }
      }
    }
    for (final style in values) {
      final approximate = switch (style) {
        equal => ink.inner + ink.gap + ink.outer,
        thinThickSmall || thinThickMedium => ink.outer,
        thickThinSmall || thickThinMedium => ink.inner,
        thinThickLarge || thickThinLarge => ink.gap,
      };
      final width = (approximate * 8).round() / 8;
      if (width < 0.25 || width > 12) continue;
      final expected = style.components(width);
      // Writer rounds the serialized component widths independently.
      const tolerance = 0.017;
      if (matches(expected, tolerance)) {
        return (style: style, width: width);
      }
    }
    return null;
  }
}
