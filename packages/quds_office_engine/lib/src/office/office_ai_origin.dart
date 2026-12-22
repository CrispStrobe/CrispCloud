import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;

/// A content match is a match to a self-declared record, not authenticated origin.
enum OfficeAiOriginStatus {
  matching,
  changedOrUnbound,
  absent,
  malformed,
  unsupported,
}

/// Bounds shared by document carriers and the portable JSON interchange.
abstract final class OfficeAiOriginLimits {
  static const int maxCarrierBytes = 256 * 1024;
  static const int maxEntries = 128;
  static const int maxTextLength = 8 * 1024 * 1024;
  static const int maxProviderIdLength = 128;
  static const int maxModelLength = 1024;
  static const int maxTaskLength = 64;
  static const int maxEndpointOriginLength = 2048;
}

const String _originProtocol = 'crispoffice-ai-origin/1';
const String _manifestProtocol = 'crispoffice-ai-origin-manifest/1';
const String _bundleProtocol = 'crispoffice-ai-origin-bundle/1';
const String _normalization = 'crlf-cr-to-lf/1';
const String _sourceType =
    'https://schema.org/TrainedAlgorithmicMediaDigitalSource';

/// Normalizes line endings only. Offsets and lengths use the resulting UTF-16.
///
/// No trimming or Unicode normalization is applied. Ill-formed UTF-16 and text
/// exceeding [OfficeAiOriginLimits.maxTextLength] are rejected, so UTF-8
/// replacement characters cannot make distinct invalid strings share a digest.
String normalizeOfficeAiOriginText(String text) {
  if (text.length > OfficeAiOriginLimits.maxTextLength) {
    throw const FormatException('AI origin text exceeds the supported bound.');
  }
  _requireWellFormedUtf16(text);
  return text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
}

/// Immutable record of a declared generated output, without prompts or keys.
///
/// The hash binds text to this declaration. It does not authenticate its author,
/// provider, model, declared observation time, or actual AI origin.
final class OfficeAiOrigin {
  OfficeAiOrigin._({
    required this.providerId,
    required this.endpointOrigin,
    required this.requestedModel,
    required this.reportedModel,
    required this.task,
    required this.recordedAtUtc,
    required this.textSha256,
    required this.textLength,
  });

  factory OfficeAiOrigin.create({
    required String text,
    required String providerId,
    required String endpointOrigin,
    required String requestedModel,
    String? reportedModel,
    required String task,
    DateTime? recordedAtUtc,
  }) {
    final _BodyBinding binding = _BodyBinding.create(text);
    if (binding.text.isEmpty) {
      throw const FormatException('AI origin output must not be empty.');
    }
    return OfficeAiOrigin._(
      providerId: _boundedString(
        providerId,
        OfficeAiOriginLimits.maxProviderIdLength,
      ),
      endpointOrigin: _endpointOrigin(endpointOrigin),
      requestedModel: _boundedString(
        requestedModel,
        OfficeAiOriginLimits.maxModelLength,
      ),
      reportedModel: reportedModel == null
          ? null
          : _boundedString(reportedModel, OfficeAiOriginLimits.maxModelLength),
      task: _boundedString(task, OfficeAiOriginLimits.maxTaskLength),
      recordedAtUtc: (recordedAtUtc ?? DateTime.now()).toUtc(),
      textSha256: binding.sha256,
      textLength: binding.text.length,
    );
  }

  factory OfficeAiOrigin.fromJson(Map<String, Object?> json) {
    _requireValue(json, 'protocol', _originProtocol);
    _requireKeys(
      json,
      const <String>{
        'protocol',
        'assertion',
        'digitalSourceType',
        'providerId',
        'endpointOrigin',
        'requestedModel',
        'task',
        'recordedAtUtc',
        'algorithm',
        'encoding',
        'normalization',
        'textSha256',
        'textLength',
      },
      optional: const <String>{'reportedModel'},
    );
    _requireValue(json, 'assertion', 'self-declared');
    _requireValue(json, 'digitalSourceType', _sourceType);
    _requireHashMethod(json);
    final String date = _string(json, 'recordedAtUtc', 40);
    final DateTime? parsedDate = DateTime.tryParse(date);
    if (parsedDate == null ||
        !parsedDate.isUtc ||
        parsedDate.toIso8601String() != date) {
      throw const FormatException('AI origin time must be canonical UTC.');
    }
    return OfficeAiOrigin._(
      providerId: _string(
        json,
        'providerId',
        OfficeAiOriginLimits.maxProviderIdLength,
      ),
      endpointOrigin: _endpointOrigin(
        _string(
          json,
          'endpointOrigin',
          OfficeAiOriginLimits.maxEndpointOriginLength,
        ),
      ),
      requestedModel: _string(
        json,
        'requestedModel',
        OfficeAiOriginLimits.maxModelLength,
      ),
      reportedModel: json.containsKey('reportedModel')
          ? _string(json, 'reportedModel', OfficeAiOriginLimits.maxModelLength)
          : null,
      task: _string(json, 'task', OfficeAiOriginLimits.maxTaskLength),
      recordedAtUtc: parsedDate,
      textSha256: _digest(json, 'textSha256'),
      textLength: _integer(
        json,
        'textLength',
        min: 1,
        max: OfficeAiOriginLimits.maxTextLength,
      ),
    );
  }

  final String providerId;
  final String endpointOrigin;
  final String requestedModel;
  final String? reportedModel;
  final String task;

  /// Declared observation time; not a trusted or cryptographic timestamp.
  final DateTime recordedAtUtc;
  final String textSha256;
  final int textLength;

  /// Vocabulary for this output fragment, never for the whole mixed document.
  String get digitalSourceType => _sourceType;

  Map<String, Object?> toJson() => <String, Object?>{
    'protocol': _originProtocol,
    'assertion': 'self-declared',
    'digitalSourceType': digitalSourceType,
    'providerId': providerId,
    'endpointOrigin': endpointOrigin,
    'requestedModel': requestedModel,
    if (reportedModel != null) 'reportedModel': reportedModel,
    'task': task,
    'recordedAtUtc': recordedAtUtc.toIso8601String(),
    'algorithm': 'sha256',
    'encoding': 'utf-8',
    'normalization': _normalization,
    'textSha256': textSha256,
    'textLength': textLength,
  };

  bool matchesText(String text) {
    try {
      final _BodyBinding binding = _BodyBinding.create(text);
      return _matches(binding);
    } on FormatException {
      return false;
    }
  }

  bool _matches(_BodyBinding binding) =>
      textLength == binding.text.length && textSha256 == binding.sha256;
}

/// A fragment declaration bound to both its range and a complete body snapshot.
///
/// Appending another entry must preserve this binding. No relocation or rebasing
/// is inferred, even when identical text occurs elsewhere after an edit.
final class OfficeAiOriginEntry {
  OfficeAiOriginEntry._({
    required this.origin,
    required this.start,
    required this.end,
    required this.bodySha256,
    required this.bodyLength,
  });

  factory OfficeAiOriginEntry.create({
    required OfficeAiOrigin origin,
    required String bodyText,
    required int start,
    required int end,
  }) {
    final _BodyBinding binding = _BodyBinding.create(bodyText);
    _requireRange(start, end, binding.text.length, origin.textLength);
    if (!origin.matchesText(binding.text.substring(start, end))) {
      throw const FormatException('AI origin range does not match the output.');
    }
    return OfficeAiOriginEntry._(
      origin: origin,
      start: start,
      end: end,
      bodySha256: binding.sha256,
      bodyLength: binding.text.length,
    );
  }

  factory OfficeAiOriginEntry.fromJson(Map<String, Object?> json) {
    _requireKeys(json, const <String>{
      'origin',
      'start',
      'end',
      'bodySha256',
      'bodyLength',
    });
    final OfficeAiOrigin origin = OfficeAiOrigin.fromJson(
      _object(json['origin']),
    );
    final int start = _integer(json, 'start');
    final int end = _integer(json, 'end');
    final int bodyLength = _integer(json, 'bodyLength');
    _requireRange(start, end, bodyLength, origin.textLength);
    return OfficeAiOriginEntry._(
      origin: origin,
      start: start,
      end: end,
      bodySha256: _digest(json, 'bodySha256'),
      bodyLength: bodyLength,
    );
  }

  final OfficeAiOrigin origin;
  final int start;
  final int end;
  final String bodySha256;
  final int bodyLength;

  Map<String, Object?> toJson() => <String, Object?>{
    'origin': origin.toJson(),
    'start': start,
    'end': end,
    'bodySha256': bodySha256,
    'bodyLength': bodyLength,
  };

  bool matchesBody(String bodyText) {
    try {
      return _matches(_BodyBinding.create(bodyText));
    } on FormatException {
      return false;
    }
  }

  OfficeAiOriginVerification verify(String bodyText) {
    final OfficeAiOriginStatus status = matchesBody(bodyText)
        ? OfficeAiOriginStatus.matching
        : OfficeAiOriginStatus.changedOrUnbound;
    return OfficeAiOriginVerification(
      status: status,
      entryCount: 1,
      matchingEntries: status == OfficeAiOriginStatus.matching ? 1 : 0,
      entries: <OfficeAiOriginEntryVerification>[
        OfficeAiOriginEntryVerification(
          index: 0,
          status: status,
          start: start,
          end: end,
        ),
      ],
    );
  }

  bool _matches(_BodyBinding binding) {
    if (bodyLength != binding.text.length ||
        bodySha256 != binding.sha256 ||
        start < 0 ||
        end > binding.text.length) {
      return false;
    }
    return origin.matchesText(binding.text.substring(start, end));
  }
}

/// A bounded collection of fragment declarations for a body-text projection.
///
/// The projection is paragraph texts joined by LF, then line-ending normalized.
/// Historical entries retain their own body bindings. Distinct overlapping
/// declarations are permitted; they do not imply document-wide AI authorship.
final class OfficeAiOriginManifest {
  OfficeAiOriginManifest._({
    required this.bodySha256,
    required this.bodyLength,
    required List<OfficeAiOriginEntry> entries,
  }) : entries = List<OfficeAiOriginEntry>.unmodifiable(entries);

  factory OfficeAiOriginManifest.create({
    required String bodyText,
    required List<OfficeAiOriginEntry> entries,
  }) {
    final _BodyBinding binding = _BodyBinding.create(bodyText);
    _requireEntries(entries);
    final OfficeAiOriginManifest manifest = OfficeAiOriginManifest._(
      bodySha256: binding.sha256,
      bodyLength: binding.text.length,
      entries: entries,
    );
    _requireCarrier(manifest.toJsonString());
    return manifest;
  }

  factory OfficeAiOriginManifest.fromJson(Map<String, Object?> json) {
    _requireValue(json, 'protocol', _manifestProtocol);
    _requireKeys(json, const <String>{
      'protocol',
      'assertion',
      'algorithm',
      'encoding',
      'normalization',
      'bodySha256',
      'bodyLength',
      'entries',
    });
    _requireValue(json, 'assertion', 'self-declared');
    _requireHashMethod(json);
    final Object? rawEntries = json['entries'];
    if (rawEntries is! List<Object?> ||
        rawEntries.length > OfficeAiOriginLimits.maxEntries) {
      throw const FormatException('Invalid AI origin entry collection.');
    }
    final List<OfficeAiOriginEntry> entries = <OfficeAiOriginEntry>[
      for (final Object? entry in rawEntries)
        OfficeAiOriginEntry.fromJson(_object(entry)),
    ];
    _requireEntries(entries);
    final OfficeAiOriginManifest manifest = OfficeAiOriginManifest._(
      bodySha256: _digest(json, 'bodySha256'),
      bodyLength: _integer(json, 'bodyLength'),
      entries: entries,
    );
    _requireCarrier(manifest.toJsonString());
    return manifest;
  }

  final String bodySha256;
  final int bodyLength;
  final List<OfficeAiOriginEntry> entries;

  Map<String, Object?> toJson() => <String, Object?>{
    'protocol': _manifestProtocol,
    'assertion': 'self-declared',
    'algorithm': 'sha256',
    'encoding': 'utf-8',
    'normalization': _normalization,
    'bodySha256': bodySha256,
    'bodyLength': bodyLength,
    'entries': <Map<String, Object?>>[
      for (final OfficeAiOriginEntry entry in entries) entry.toJson(),
    ],
  };

  String toJsonString() => jsonEncode(toJson());

  OfficeAiOriginVerification verify(String bodyText) {
    if (entries.isEmpty) {
      return OfficeAiOriginVerification(status: OfficeAiOriginStatus.absent);
    }
    _BodyBinding? binding;
    try {
      binding = _BodyBinding.create(bodyText);
    } on FormatException {
      // Unsupported candidate text cannot establish a content match.
    }
    final bool manifestMatches =
        binding != null &&
        binding.text.length == bodyLength &&
        binding.sha256 == bodySha256;
    int matchingEntries = 0;
    final List<OfficeAiOriginEntryVerification> results =
        <OfficeAiOriginEntryVerification>[];
    for (int index = 0; index < entries.length; index += 1) {
      final OfficeAiOriginEntry entry = entries[index];
      final bool matching = manifestMatches && entry._matches(binding);
      if (matching) {
        matchingEntries += 1;
      }
      results.add(
        OfficeAiOriginEntryVerification(
          index: index,
          status: matching
              ? OfficeAiOriginStatus.matching
              : OfficeAiOriginStatus.changedOrUnbound,
          start: entry.start,
          end: entry.end,
        ),
      );
    }
    return OfficeAiOriginVerification(
      status: matchingEntries == entries.length
          ? OfficeAiOriginStatus.matching
          : OfficeAiOriginStatus.changedOrUnbound,
      entryCount: entries.length,
      matchingEntries: matchingEntries,
      entries: results,
    );
  }
}

/// Preserves a bounded raw carrier even when its schema cannot be interpreted.
///
/// Malformed/unsupported carriers must not be silently replaced when appending
/// records. Oversized carriers or raw ill-formed UTF-16 throw [FormatException]
/// because they cannot be preserved losslessly within this format's bounds.
final class OfficeAiOriginData {
  OfficeAiOriginData._(this.rawJson, this.manifest, this.parseFailure);

  factory OfficeAiOriginData.parse(String rawJson) {
    _requireCarrier(rawJson);
    try {
      final OfficeAiOriginManifest manifest = OfficeAiOriginManifest.fromJson(
        _object(_BoundedJsonReader(rawJson).read()),
      );
      return OfficeAiOriginData._(rawJson, manifest, null);
    } on _UnsupportedOriginFormat {
      return OfficeAiOriginData._(
        rawJson,
        null,
        OfficeAiOriginStatus.unsupported,
      );
    } on FormatException {
      return OfficeAiOriginData._(
        rawJson,
        null,
        OfficeAiOriginStatus.malformed,
      );
    }
  }

  factory OfficeAiOriginData.fromManifest(OfficeAiOriginManifest manifest) {
    final String rawJson = manifest.toJsonString();
    _requireCarrier(rawJson);
    return OfficeAiOriginData._(rawJson, manifest, null);
  }

  final String rawJson;
  final OfficeAiOriginManifest? manifest;
  final OfficeAiOriginStatus? parseFailure;

  OfficeAiOriginVerification verify(String bodyText) =>
      manifest?.verify(bodyText) ??
      OfficeAiOriginVerification(status: parseFailure!);

  static OfficeAiOriginVerification verifyOptional(
    OfficeAiOriginData? data,
    String bodyText,
  ) =>
      data?.verify(bodyText) ??
      OfficeAiOriginVerification(status: OfficeAiOriginStatus.absent);
}

/// Explicit portable JSON containing text plus its self-declared origin record.
///
/// Ordinary plain-text copying is not marked by this API. This envelope is a
/// separate user-visible interchange, with the same 256 KiB UTF-8 carrier bound.
final class OfficeAiOriginBundle {
  OfficeAiOriginBundle._({required this.text, required this.origin});

  factory OfficeAiOriginBundle.create({
    required String text,
    required OfficeAiOrigin origin,
  }) {
    final String normalized = normalizeOfficeAiOriginText(text);
    if (!origin.matchesText(normalized)) {
      throw const FormatException('AI origin bundle text does not match.');
    }
    final OfficeAiOriginBundle bundle = OfficeAiOriginBundle._(
      text: normalized,
      origin: origin,
    );
    _requireCarrier(bundle.toJsonString());
    return bundle;
  }

  factory OfficeAiOriginBundle.parse(String rawJson) {
    _requireCarrier(rawJson);
    return OfficeAiOriginBundle.fromJson(
      _object(_BoundedJsonReader(rawJson).read()),
    );
  }

  factory OfficeAiOriginBundle.fromJson(Map<String, Object?> json) {
    _requireValue(json, 'protocol', _bundleProtocol);
    _requireKeys(json, const <String>{'protocol', 'text', 'origin'});
    final Object? text = json['text'];
    if (text is! String) {
      throw const FormatException('AI origin bundle text must be a string.');
    }
    final OfficeAiOriginBundle bundle = OfficeAiOriginBundle._(
      text: normalizeOfficeAiOriginText(text),
      origin: OfficeAiOrigin.fromJson(_object(json['origin'])),
    );
    _requireCarrier(bundle.toJsonString());
    return bundle;
  }

  final String text;
  final OfficeAiOrigin origin;

  Map<String, Object?> toJson() => <String, Object?>{
    'protocol': _bundleProtocol,
    'text': text,
    'origin': origin.toJson(),
  };

  String toJsonString() => jsonEncode(toJson());

  OfficeAiOriginVerification verify() {
    final bool matching = origin.matchesText(text);
    return OfficeAiOriginVerification(
      status: matching
          ? OfficeAiOriginStatus.matching
          : OfficeAiOriginStatus.changedOrUnbound,
      entryCount: 1,
      matchingEntries: matching ? 1 : 0,
    );
  }

  static OfficeAiOriginVerification verifyJson(String rawJson) {
    try {
      _requireCarrier(rawJson);
      if (rawJson.trim().isEmpty) {
        return OfficeAiOriginVerification(status: OfficeAiOriginStatus.absent);
      }
      return OfficeAiOriginBundle.parse(rawJson).verify();
    } on _UnsupportedOriginFormat {
      return OfficeAiOriginVerification(
        status: OfficeAiOriginStatus.unsupported,
      );
    } on FormatException {
      return OfficeAiOriginVerification(status: OfficeAiOriginStatus.malformed);
    }
  }
}

/// One range's match result. It does not classify text outside that range.
final class OfficeAiOriginEntryVerification {
  const OfficeAiOriginEntryVerification({
    required this.index,
    required this.status,
    required this.start,
    required this.end,
  });

  final int index;
  final OfficeAiOriginStatus status;
  final int start;
  final int end;

  Map<String, Object?> toJson() => <String, Object?>{
    'index': index,
    'status': status.name,
    'start': start,
    'end': end,
  };
}

/// Hash comparison results; never an assertion of authenticated AI origin.
final class OfficeAiOriginVerification {
  OfficeAiOriginVerification({
    required this.status,
    this.entryCount = 0,
    this.matchingEntries = 0,
    List<OfficeAiOriginEntryVerification> entries =
        const <OfficeAiOriginEntryVerification>[],
  }) : entries = List<OfficeAiOriginEntryVerification>.unmodifiable(entries);

  final OfficeAiOriginStatus status;
  final int entryCount;
  final int matchingEntries;
  final List<OfficeAiOriginEntryVerification> entries;

  Map<String, Object?> toJson() => <String, Object?>{
    'assertion': 'self-declared',
    'authenticated': false,
    'status': status.name,
    'entryCount': entryCount,
    'matchingEntries': matchingEntries,
    'entries': <Map<String, Object?>>[
      for (final OfficeAiOriginEntryVerification entry in entries)
        entry.toJson(),
    ],
  };
}

final class _BodyBinding {
  _BodyBinding._(this.text, this.sha256);

  factory _BodyBinding.create(String text) {
    final String normalized = normalizeOfficeAiOriginText(text);
    return _BodyBinding._(
      normalized,
      crypto.sha256.convert(utf8.encode(normalized)).toString(),
    );
  }

  final String text;
  final String sha256;
}

final class _UnsupportedOriginFormat extends FormatException {
  const _UnsupportedOriginFormat()
    : super('Unsupported AI origin schema or feature.');
}

void _requireWellFormedUtf16(String value) {
  for (int index = 0; index < value.length; index += 1) {
    final int unit = value.codeUnitAt(index);
    if (unit >= 0xd800 && unit <= 0xdbff) {
      if (index + 1 >= value.length) {
        throw const FormatException('Ill-formed UTF-16 in AI origin data.');
      }
      final int next = value.codeUnitAt(index + 1);
      if (next < 0xdc00 || next > 0xdfff) {
        throw const FormatException('Ill-formed UTF-16 in AI origin data.');
      }
      index += 1;
    } else if (unit >= 0xdc00 && unit <= 0xdfff) {
      throw const FormatException('Ill-formed UTF-16 in AI origin data.');
    }
  }
}

void _requireCarrier(String rawJson) {
  if (rawJson.length > OfficeAiOriginLimits.maxCarrierBytes) {
    throw const FormatException(
      'AI origin carrier exceeds the supported bound.',
    );
  }
  _requireWellFormedUtf16(rawJson);
  if (utf8.encode(rawJson).length > OfficeAiOriginLimits.maxCarrierBytes) {
    throw const FormatException(
      'AI origin carrier exceeds the supported bound.',
    );
  }
}

String _boundedString(String value, int maxLength) {
  if (value.isEmpty || value.length > maxLength || value.trim() != value) {
    throw const FormatException('Invalid bounded AI origin metadata string.');
  }
  _requireWellFormedUtf16(value);
  for (int index = 0; index < value.length; index += 1) {
    final int unit = value.codeUnitAt(index);
    if (unit < 0x20 || (unit >= 0x7f && unit <= 0x9f)) {
      throw const FormatException('Control character in AI origin metadata.');
    }
  }
  return value;
}

String _endpointOrigin(String value) {
  _boundedString(value, OfficeAiOriginLimits.maxEndpointOriginLength);
  final Uri? uri = Uri.tryParse(value);
  if (uri == null ||
      (uri.scheme != 'https' && uri.scheme != 'http') ||
      !uri.hasAuthority ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.path.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      uri.port < 1 ||
      uri.port > 65535 ||
      uri.origin != value) {
    throw const FormatException(
      'AI origin endpoint must be an HTTP(S) origin.',
    );
  }
  return value;
}

String _string(Map<String, Object?> json, String key, int maxLength) {
  final Object? value = json[key];
  if (value is! String) {
    throw const FormatException('Invalid AI origin metadata string.');
  }
  return _boundedString(value, maxLength);
}

String _digest(Map<String, Object?> json, String key) {
  final String value = _string(json, key, 64);
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(value)) {
    throw const FormatException('Invalid AI origin SHA-256 digest.');
  }
  return value;
}

int _integer(
  Map<String, Object?> json,
  String key, {
  int min = 0,
  int max = OfficeAiOriginLimits.maxTextLength,
}) {
  final Object? value = json[key];
  if (value is! int || value < min || value > max) {
    throw const FormatException('Invalid AI origin length or offset.');
  }
  return value;
}

Map<String, Object?> _object(Object? value) {
  if (value is! Map<String, Object?>) {
    throw const FormatException('AI origin JSON object expected.');
  }
  return value;
}

void _requireValue(Map<String, Object?> json, String key, String expected) {
  final Object? value = json[key];
  if (value is! String) {
    throw const FormatException('Required AI origin feature is missing.');
  }
  if (value != expected) {
    throw const _UnsupportedOriginFormat();
  }
}

void _requireHashMethod(Map<String, Object?> json) {
  _requireValue(json, 'algorithm', 'sha256');
  _requireValue(json, 'encoding', 'utf-8');
  _requireValue(json, 'normalization', _normalization);
}

void _requireKeys(
  Map<String, Object?> json,
  Set<String> required, {
  Set<String> optional = const <String>{},
}) {
  for (final String key in json.keys) {
    if (!required.contains(key) && !optional.contains(key)) {
      throw const _UnsupportedOriginFormat();
    }
  }
  if (!required.every(json.containsKey)) {
    throw const FormatException('Required AI origin field is missing.');
  }
}

void _requireRange(int start, int end, int bodyLength, int textLength) {
  if (start < 0 ||
      end <= start ||
      end > bodyLength ||
      end - start != textLength) {
    throw const FormatException('Invalid AI origin body range.');
  }
}

void _requireEntries(List<OfficeAiOriginEntry> entries) {
  if (entries.length > OfficeAiOriginLimits.maxEntries) {
    throw const FormatException('Too many AI origin entries.');
  }
  final Set<String> seen = <String>{};
  for (final OfficeAiOriginEntry entry in entries) {
    if (!seen.add(jsonEncode(entry.toJson()))) {
      throw const FormatException('Duplicate AI origin entry.');
    }
  }
}

/// Bounded JSON parser that rejects duplicate keys, including escaped aliases.
/// Dart's general jsonDecode overwrites duplicates; accepting that here could
/// make the preserved carrier and another verifier disagree about a claim.
final class _BoundedJsonReader {
  _BoundedJsonReader(this.source);

  final String source;
  int _offset = 0;
  int _nodes = 0;

  Object? read() {
    final Object? result = _readValue(0);
    _whitespace();
    if (_offset != source.length) {
      throw const FormatException('Trailing AI origin JSON content.');
    }
    return result;
  }

  Object? _readValue(int depth) {
    _nodes += 1;
    if (depth > 16 || _nodes > 8192) {
      throw const FormatException('AI origin JSON structure exceeds bounds.');
    }
    _whitespace();
    if (_offset >= source.length) {
      throw const FormatException('Incomplete AI origin JSON.');
    }
    switch (source.codeUnitAt(_offset)) {
      case 0x7b:
        return _readObject(depth + 1);
      case 0x5b:
        return _readArray(depth + 1);
      case 0x22:
        return _readString();
      case 0x74:
        _literal('true');
        return true;
      case 0x66:
        _literal('false');
        return false;
      case 0x6e:
        _literal('null');
        return null;
      default:
        return _readNumber();
    }
  }

  Map<String, Object?> _readObject(int depth) {
    _offset += 1;
    final Map<String, Object?> result = <String, Object?>{};
    _whitespace();
    if (_take(0x7d)) {
      return result;
    }
    while (true) {
      _whitespace();
      if (_offset >= source.length || source.codeUnitAt(_offset) != 0x22) {
        throw const FormatException('Invalid AI origin JSON object key.');
      }
      final String key = _readString();
      if (result.containsKey(key)) {
        throw const FormatException('Duplicate AI origin JSON object key.');
      }
      _whitespace();
      if (!_take(0x3a)) {
        throw const FormatException('Invalid AI origin JSON object.');
      }
      result[key] = _readValue(depth);
      _whitespace();
      if (_take(0x7d)) {
        return result;
      }
      if (!_take(0x2c)) {
        throw const FormatException('Invalid AI origin JSON object.');
      }
    }
  }

  List<Object?> _readArray(int depth) {
    _offset += 1;
    final List<Object?> result = <Object?>[];
    _whitespace();
    if (_take(0x5d)) {
      return result;
    }
    while (true) {
      result.add(_readValue(depth));
      _whitespace();
      if (_take(0x5d)) {
        return result;
      }
      if (!_take(0x2c)) {
        throw const FormatException('Invalid AI origin JSON array.');
      }
    }
  }

  String _readString() {
    final int start = _offset;
    _offset += 1;
    bool escaped = false;
    while (_offset < source.length) {
      final int unit = source.codeUnitAt(_offset);
      _offset += 1;
      if (unit < 0x20) {
        throw const FormatException('Control character in AI origin JSON.');
      }
      if (!escaped && unit == 0x22) {
        final Object? value = jsonDecode(source.substring(start, _offset));
        if (value is! String) {
          throw const FormatException('Invalid AI origin JSON string.');
        }
        _requireWellFormedUtf16(value);
        return value;
      }
      if (!escaped && unit == 0x5c) {
        escaped = true;
      } else {
        escaped = false;
      }
    }
    throw const FormatException('Unterminated AI origin JSON string.');
  }

  num _readNumber() {
    final int start = _offset;
    while (_offset < source.length) {
      final int unit = source.codeUnitAt(_offset);
      if ((unit >= 0x30 && unit <= 0x39) ||
          unit == 0x2d ||
          unit == 0x2b ||
          unit == 0x2e ||
          unit == 0x65 ||
          unit == 0x45) {
        _offset += 1;
        if (_offset - start > 64) {
          throw const FormatException('AI origin JSON number exceeds bounds.');
        }
      } else {
        break;
      }
    }
    final String token = source.substring(start, _offset);
    if (!RegExp(
      r'^-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?$',
    ).hasMatch(token)) {
      throw const FormatException('Invalid AI origin JSON number.');
    }
    final num? value = num.tryParse(token);
    if (value == null || !value.isFinite) {
      throw const FormatException('Invalid AI origin JSON number.');
    }
    return value;
  }

  void _literal(String value) {
    if (!source.startsWith(value, _offset)) {
      throw const FormatException('Invalid AI origin JSON literal.');
    }
    _offset += value.length;
  }

  bool _take(int unit) {
    if (_offset < source.length && source.codeUnitAt(_offset) == unit) {
      _offset += 1;
      return true;
    }
    return false;
  }

  void _whitespace() {
    while (_offset < source.length) {
      final int unit = source.codeUnitAt(_offset);
      if (unit != 0x20 && unit != 0x09 && unit != 0x0a && unit != 0x0d) {
        return;
      }
      _offset += 1;
    }
  }
}
