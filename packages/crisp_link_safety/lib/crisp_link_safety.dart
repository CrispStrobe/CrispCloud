/// Local checks for absolute HTTP(S) links in untrusted documents and messages.
library;

enum LinkVerdict { noKnownIndicators, suspicious, knownThreat, blocked }

final class LinkReason {
  const LinkReason(this.code, this.message, {this.source});

  final String code;
  final String message;
  final String? source;

  Map<String, Object?> toJson() => {
    'code': code,
    'message': message,
    if (source != null) 'source': source,
  };
}

final class LinkAssessment {
  LinkAssessment._(this.verdict, this.uri, List<LinkReason> reasons)
    : reasons = List.unmodifiable(reasons);

  final LinkVerdict verdict;

  /// The exact URI to pass to the launcher upon approval. Null when blocked.
  final Uri? uri;
  final List<LinkReason> reasons;

  /// Deliberately omits credentials, path, query, fragment, and displayed text.
  Map<String, Object?> toJson() => {
    'verdict': verdict.name,
    if (uri != null) 'host': uri!.host,
    'reasons': [for (final reason in reasons) reason.toJson()],
  };
}

enum _EntryType { domains, urls }

/// An immutable index. Construction rejects the whole input on malformed data.
final class ThreatDataset {
  ThreatDataset._(
    this.source,
    this._type,
    this._entries,
    this.includeSubdomains,
  );

  /// Accepts DNS names in ASCII form, including internationalized A-labels.
  static bool isValidDomain(String input) {
    final host = _domainKey(input);
    return !_nonAscii.hasMatch(input) &&
        _validDnsName(host) &&
        host.contains('.');
  }

  factory ThreatDataset.domains({
    required String source,
    required Iterable<String> domains,
    bool includeSubdomains = false,
  }) {
    final entries = <String>{};
    for (final domain in domains) {
      final key = _domainKey(domain);
      if (!isValidDomain(domain)) {
        throw const FormatException('Invalid ASCII feed domain');
      }
      entries.add(key);
    }
    return ThreatDataset._(
      _checkedSource(source),
      _EntryType.domains,
      entries,
      includeSubdomains,
    );
  }

  factory ThreatDataset.urls({
    required String source,
    required Iterable<String> urls,
  }) {
    final entries = <String>{};
    for (final value in urls) {
      final uri = parseWebLink(value);
      if (uri == null) throw const FormatException('Invalid feed URL');
      entries.add(_urlKey(uri));
    }
    return ThreatDataset._(
      _checkedSource(source),
      _EntryType.urls,
      entries,
      false,
    );
  }

  /// Loads a version 1 portable list as consumed by the CLI.
  factory ThreatDataset.fromJson(Map<String, dynamic> json) {
    final entries = json['entries'];
    final source = json['source'];
    if (json['schemaVersion'] != 1 ||
        source is! String ||
        entries is! List ||
        !entries.every((entry) => entry is String)) {
      throw const FormatException('Expected a version 1 threat list');
    }
    switch (json['type']) {
      case 'domains':
        final subdomains = json['includeSubdomains'];
        if (subdomains != null && subdomains is! bool) {
          throw const FormatException('Invalid includeSubdomains');
        }
        return ThreatDataset.domains(
          source: source,
          domains: entries.cast<String>(),
          includeSubdomains: subdomains == true,
        );
      case 'urls':
        if (json.containsKey('includeSubdomains')) {
          throw const FormatException(
            'Subdomain matching is for domain lists only',
          );
        }
        return ThreatDataset.urls(source: source, urls: entries.cast<String>());
      default:
        throw const FormatException('Unknown list type');
    }
  }

  final String source;
  final _EntryType _type;
  final Set<String> _entries;
  final bool includeSubdomains;
  int get length => _entries.length;

  bool _matches(Uri uri) {
    if (_type == _EntryType.urls) {
      return _entries.contains(_urlKey(uri)) ||
          (uri.hasFragment && _entries.contains(_urlKey(uri.removeFragment())));
    }
    var host = _domainKey(uri.host);
    if (_entries.contains(host)) return true;
    if (!includeSubdomains) return false;
    while (host.contains('.')) {
      host = host.substring(host.indexOf('.') + 1);
      if (_entries.contains(host)) return true;
    }
    return false;
  }
}

String _checkedSource(String source) {
  if (source.trim().isEmpty ||
      source.length > 200 ||
      _invisible.hasMatch(source)) {
    throw const FormatException('Invalid source name');
  }
  return source;
}

final _dnsLabel = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
final _invisible = RegExp(
  r'[\x00-\x1f\x7f-\x9f\u061c\u200b-\u200f\u202a-\u202e\u2066-\u2069\ufeff]',
);
final _webPrefix = RegExp(r'^https?://', caseSensitive: false);
final _endOfAuthority = RegExp(r'[/#?]');
// Typed Dart URIs encode Unicode hostnames as UTF-8 percent escapes. Reject
// encoded ASCII, including delimiters, before decoding non-ASCII bytes.
final _invalidHostEscape = RegExp(r'%(?![89a-fA-F][a-fA-F0-9])');
final _nonAscii = RegExp(r'[^\x00-\x7f]');
final _numericLabel = RegExp(r'^(?:[0-9]+|0x[0-9a-f]*)$');
final _bareUrlLabel = RegExp(
  r'^(?:[a-z0-9-]+\.)+[a-z][a-z0-9-]+(?::[0-9]+)?(?:[/?#]|$)',
  caseSensitive: false,
);

String _domainKey(String host) {
  final lower = host.toLowerCase();
  return lower.endsWith('.') ? lower.substring(0, lower.length - 1) : lower;
}

bool _validDnsName(String host) =>
    host.isNotEmpty &&
    host.length <= 253 &&
    host.split('.').every(_dnsLabel.hasMatch);

/// Reject ambiguous browser syntax before Uri.parse can normalize it away.
Uri? parseWebLink(String value) {
  if (value.length > 65536 ||
      value.trim() != value ||
      !_webPrefix.hasMatch(value) ||
      _invisible.hasMatch(value) ||
      value.contains('\\')) {
    return null;
  }
  final start = value.indexOf('//') + 2;
  final end = value.indexOf(_endOfAuthority, start);
  final authority = value.substring(start, end < 0 ? value.length : end);
  final hostPort = authority.substring(authority.lastIndexOf('@') + 1);
  if (hostPort.isEmpty ||
      _invalidHostEscape.hasMatch(hostPort) ||
      hostPort.contains(RegExp(r'\s')) ||
      authority.indexOf('@') != authority.lastIndexOf('@')) {
    return null;
  }

  // Dart accepts some non-decimal port spellings that web browsers reject.
  final portStart = hostPort.startsWith('[')
      ? hostPort.indexOf(']') + 1
      : hostPort.indexOf(':');
  if (portStart >= 0 &&
      portStart < hostPort.length &&
      !RegExp(r'^:[0-9]+$').hasMatch(hostPort.substring(portStart))) {
    return null;
  }

  try {
    final uri = Uri.parse(value);
    if (uri.host.isEmpty || uri.port > 65535) return null;
    if (hostPort.startsWith('[')) {
      if (hostPort.contains('%')) return null;
      // Uri.parse validates bracketed IPv6 literals.
      return uri;
    }
    final rawHost = hostPort.split(':').first;
    final decoded = rawHost.contains('%')
        ? Uri.decodeComponent(rawHost)
        : rawHost;
    if (_invisible.hasMatch(decoded) || decoded.contains(RegExp(r'\s'))) {
      return null;
    }
    final host = _domainKey(decoded);
    if (_nonAscii.hasMatch(host)) {
      // Dart's core URI parser does not perform UTS #46 domain conversion.
      // Require explicit review for Unicode hosts. Reject embedded ASCII
      // punctuation that could make browsers interpret the authority differently.
      if (!_validDnsName(host.replaceAll(_nonAscii, 'x'))) return null;
    } else if (!_validDnsName(host)) {
      return null;
    }
    return uri;
  } on FormatException {
    return null;
  }
}

String _urlKey(Uri uri) {
  final host = _domainKey(uri.host);
  return uri
      .replace(host: host, path: uri.path.isEmpty ? '/' : uri.path)
      .toString();
}

/// The hostname claimed by a visible, URL-shaped label, when recognizable.
String? displayedWebHost(String? text) {
  if (text == null || text.length > 65536) return null;
  final trimmed = text.trim();
  if (trimmed.isEmpty || trimmed.contains(RegExp(r'\s'))) return null;
  final url = _webPrefix.hasMatch(trimmed)
      ? trimmed
      : _bareUrlLabel.hasMatch(trimmed)
      ? 'https://$trimmed'
      : null;
  return url == null ? null : parseWebLink(url)?.host;
}

final class LinkSafetyChecker {
  LinkSafetyChecker({Iterable<ThreatDataset> datasets = const []})
    : _datasets = List.unmodifiable(datasets);

  final List<ThreatDataset> _datasets;

  /// Performs no I/O and never resolves redirects or fetches the destination.
  LinkAssessment check(String href, {String? displayedText}) {
    final uri = parseWebLink(href);
    if (uri == null) {
      return LinkAssessment._(LinkVerdict.blocked, null, const [
        LinkReason(
          'unsupportedOrAmbiguousUrl',
          'This link is not an unambiguous HTTP or HTTPS web address.',
        ),
      ]);
    }

    final reasons = <LinkReason>[];
    for (final dataset in _datasets) {
      if (!dataset._matches(uri)) continue;
      final isDomain = dataset._type == _EntryType.domains;
      reasons.add(
        LinkReason(
          isDomain ? 'listedDomain' : 'listedUrl',
          isDomain
              ? 'The destination host appears in a threat list.'
              : 'The destination URL appears in a threat list.',
          source: dataset.source,
        ),
      );
    }
    final listed = reasons.isNotEmpty;

    final host = _domainKey(uri.host);
    final claimed = displayedWebHost(displayedText);
    if (claimed != null && _domainKey(claimed) != host) {
      reasons.add(
        const LinkReason(
          'displayedHostMismatch',
          'The host in the visible link text differs from the destination host.',
        ),
      );
    }
    if (uri.userInfo.isNotEmpty) {
      reasons.add(
        const LinkReason(
          'userInfo',
          'The destination includes a username or credentials before the host.',
        ),
      );
    }
    if (host.contains(':') || host.split('.').every(_numericLabel.hasMatch)) {
      reasons.add(
        const LinkReason(
          'numericHost',
          'The destination uses a numerical address in place of a domain name.',
        ),
      );
    }
    if (host.contains('%') ||
        _nonAscii.hasMatch(host) ||
        host.split('.').any((label) => label.startsWith('xn--'))) {
      reasons.add(
        const LinkReason(
          'unicodeHost',
          'Review the spelling of this internationalized destination host.',
        ),
      );
    }
    final verdict = listed
        ? LinkVerdict.knownThreat
        : reasons.isEmpty
        ? LinkVerdict.noKnownIndicators
        : LinkVerdict.suspicious;
    return LinkAssessment._(verdict, uri, reasons);
  }
}
