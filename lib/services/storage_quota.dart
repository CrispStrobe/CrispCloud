import 'package:xml/xml.dart';

/// Builds the status bar's byte counts without turning an unknown value into 0.
Map<String, int>? storageQuota({Object? used, Object? total, Object? free}) {
  int? bytes(Object? value) {
    final number = switch (value) {
      final int value => value,
      final String value => int.tryParse(value.trim()),
      _ => null,
    };
    return number != null && number >= 0 ? number : null;
  }

  final usedBytes = bytes(used);
  final freeBytes = bytes(free);
  final totalBytes =
      bytes(total) ??
      (usedBytes != null &&
              freeBytes != null &&
              usedBytes <= 0x1fffffffffffff - freeBytes
          ? usedBytes + freeBytes
          : null);
  if (usedBytes == null &&
      freeBytes == null &&
      (totalBytes == null || totalBytes == 0)) {
    return null;
  }
  return {
    if (usedBytes != null) 'used': usedBytes,
    if (totalBytes != null && totalBytes > 0) 'total': totalBytes,
    if (freeBytes != null) 'free': freeBytes,
  };
}

const davQuotaProperties =
    '<d:propfind xmlns:d="DAV:"><d:prop>'
    '<d:quota-used-bytes/><d:quota-available-bytes/>'
    '</d:prop></d:propfind>';

/// Only properties in successful DAV propstat responses describe the quota.
Map<String, int>? parseDavQuota(String body) {
  final document = XmlDocument.parse(body);
  const namespace = 'DAV:';
  for (final response in document.findAllElements(
    'response',
    namespace: namespace,
  )) {
    String? used;
    String? free;
    for (final stat in response.findElements(
      'propstat',
      namespace: namespace,
    )) {
      final status = stat.getElement('status', namespace: namespace)?.innerText;
      if (status == null ||
          !RegExp(r'^HTTP/\S+ 200(?:\s|$)').hasMatch(status.trim())) {
        continue;
      }
      final props = stat.getElement('prop', namespace: namespace);
      used ??= props
          ?.getElement('quota-used-bytes', namespace: namespace)
          ?.innerText;
      free ??= props
          ?.getElement('quota-available-bytes', namespace: namespace)
          ?.innerText;
    }
    final quota = storageQuota(used: used, free: free);
    if (quota != null) return quota;
  }
  return null;
}
