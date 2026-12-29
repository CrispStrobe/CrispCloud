import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

void main() {
  /// The [count] cells after [source], or before it if negative.
  List<Object?> fill(
    List<Object?> source,
    int count, {
    String locale = 'en',
    String? format,
    SmlFillMode mode = SmlFillMode.auto,
    bool from1904 = false,
  }) {
    final styles = SmlStyleSheet();
    final series = SmlFillSeries(
      [
        for (final (row, value) in source.indexed)
          SmlCell(
            ref: SmlCellRef(0, row),
            value: value,
            styleIndex: format == null || value is! num
                ? 0
                : styles.xfFor(numFmtCode: format),
          ),
      ],
      styles: styles,
      locale: locale,
      mode: mode,
      uses1904Dates: from1904,
    );
    Object? at(int index) {
      final next = series.valueAt(index);
      return next == null ? series.cellAt(index).value : next.value;
    }

    return count < 0
        ? [for (var i = count; i < 0; i++) at(i)]
        : [for (var i = 0; i < count; i++) at(source.length + i)];
  }

  int day(int year, int month, int day) =>
      spreadsheetDateSerial(DateTime.utc(year, month, day));

  test('numbers go on with their trend, a single one is copied', () {
    expect(fill([5], 3), [5, 5, 5]);
    expect(fill([5], 3, mode: SmlFillMode.series), [6, 7, 8]);
    expect(fill([1, 2], 3), [3, 4, 5]);
    expect(fill([1, 2], 3, mode: SmlFillMode.copy), [1, 2, 1]);
    expect(fill([0.1, 0.2], 3), [0.3, 0.4, 0.5]);
    expect(fill([10, 8, 6], -2), [14, 12]);
    // As Excel does it, along the line through all of them.
    expect(
      (fill([1, 2, 4], 1).single! as num).toDouble(),
      closeTo(16 / 3, 1e-9),
    );
  });

  test('days, months and times go on in their own way', () {
    const format = 'yyyy-mm-dd';
    expect(fill([day(2026, 12, 31)], 2, format: format), [
      day(2027, 1, 1),
      day(2027, 1, 2),
    ]);
    expect(fill([day(2026, 1, 5), day(2026, 1, 12)], 1, format: format), [
      day(2026, 1, 19),
    ]);
    // The last days of months, and a day that February does not have.
    expect(fill([day(2026, 1, 31), day(2026, 2, 28)], 3, format: format), [
      day(2026, 3, 31),
      day(2026, 4, 30),
      day(2026, 5, 31),
    ]);
    expect(fill([day(2026, 12, 30), day(2027, 1, 30)], 2, format: format), [
      day(2027, 2, 28),
      day(2027, 3, 30),
    ]);
    expect(fill([day(2025, 3, 1), day(2026, 3, 1)], 1, format: format), [
      day(2027, 3, 1),
    ]);
    expect(
      fill([0, 31], 2, format: format, from1904: true),
      isNot(contains(isNull)),
    );
    final hours = fill([0.375], 2, format: 'hh:mm');
    expect(hours.first, closeTo(10 / 24, 1e-9));
    expect(hours.last, closeTo(11 / 24, 1e-9));
  });

  test('names of days and months are known in many languages', () {
    expect(fill(['Monday'], 2), ['Tuesday', 'Wednesday']);
    expect(fill(['SAT'], 2), ['SUN', 'MON']);
    expect(fill(['Mo.', 'Mi.'], 2, locale: 'de'), ['Fr.', 'So.']);
    expect(fill(['November'], 3, locale: 'de'), [
      'Dezember',
      'Januar',
      'Februar',
    ]);
    expect(fill(['Mai'], -1, locale: 'de'), ['April']);
    expect(fill(['يناير'], 1, locale: 'ar'), ['فبراير']);
    expect(fill(['الأحد'], 1, locale: 'de'), ['الاثنين']);
    expect(fill(['יום ראשון'], 1, locale: 'de'), ['יום שני']);
    expect(fill(['Δευτέρα'], 1, locale: 'de'), ['Τρίτη']);
    // Words that are none of them are repeated.
    expect(fill(['Monday', 'Apple'], 2), ['Monday', 'Apple']);
    expect(fill(['a'], 1), ['a']);
  });

  test('texts count up their number', () {
    expect(fill(['Week 1'], 2), ['Week 2', 'Week 3']);
    expect(fill(['Kap. 2', 'Kap. 4'], 2), ['Kap. 6', 'Kap. 8']);
    expect(fill(['A009'], 2), ['A010', 'A011']);
    expect(fill(['1. Teil'], 2), ['2. Teil', '3. Teil']);
    expect(fill(['سورة ٩'], 2), ['سورة ١٠', 'سورة ١١']);
    expect(fill(['Gen 1,1'], 1), ['Gen 1,2']);
  });

  test('a pattern keeps its places', () {
    expect(fill(['x', 1, 'y', 1], 4), ['x', 2, 'y', 2]);
    expect(fill([1, null], 4), [2, null, 3, null]);
    expect(fill([true], 2), [true, true]);
  });
}
