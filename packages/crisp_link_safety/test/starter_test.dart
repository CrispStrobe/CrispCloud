import 'package:crisp_link_safety/crisp_link_safety_starter.dart';
import 'package:test/test.dart';

void main() {
  test('starter is usable only within its source-time window', () {
    final start = bundledLinkSafetyUpdatedAt;
    final end = start.add(bundledLinkSafetyLifetime);
    const tick = Duration(milliseconds: 1);
    expect(bundledLinkSafetyDataset(start.subtract(tick)), isNull);
    final active = bundledLinkSafetyDataset(start)!;
    expect(active.length, greaterThan(0));
    expect(active.length, lessThanOrEqualTo(256));
    expect(active.includeSubdomains, isFalse);
    expect(active.source, contains('PhishDestroy'));
    expect(bundledLinkSafetyDataset(end.subtract(tick)), same(active));
    expect(bundledLinkSafetyDataset(end), isNull);
  });
}
