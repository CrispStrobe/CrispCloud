import 'dart:convert';
import 'dart:typed_data';
import 'package:crisp_link_safety/crisp_link_safety.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

enum ThreatFeed {
  phishDestroy(
    'PhishDestroy',
    'https://raw.githubusercontent.com/phishdestroy/destroylist/main/dns/active_domains.json',
    Duration(hours: 24),
    Duration(days: 7),
  ),
  certPolska(
    'CERT Polska',
    'https://hole.cert.pl/domains/v2/domains.txt',
    Duration(minutes: 5),
    Duration(days: 1),
  );

  const ThreatFeed(this.label, this.url, this.refreshAfter, this.expiresAfter);
  final String label;
  final String url;
  final Duration refreshAfter;
  final Duration expiresAfter;
  bool get available => this != certPolska || !kIsWeb;
}

const maxFeedBytes = 32 * 1024 * 1024;

class FeedSnapshot {
  const FeedSnapshot(
    this.data,
    this.text,
    this.checked,
    this.etag,
    this.skipped,
  );
  final ThreatDataset data;
  final String text;
  final DateTime checked;
  final String? etag;
  final int skipped;

  FeedSnapshot revalidated(DateTime now) =>
      FeedSnapshot(data, text, now, etag, skipped);
  bool usable(ThreatFeed feed, DateTime now) {
    final age = now.difference(checked);
    return !age.isNegative && age < feed.expiresAfter;
  }

  String encode() =>
      '${jsonEncode({'checked': checked.toUtc().toIso8601String(), 'etag': etag})}\n$text';
  static FeedSnapshot decode(ThreatFeed feed, String saved) {
    if (saved.length > maxFeedBytes + 4096) {
      throw const FormatException('Oversize stored feed');
    }
    final end = saved.indexOf('\n');
    if (end <= 0 || end > 4096) {
      throw const FormatException('Bad snapshot header');
    }
    final meta = jsonDecode(saved.substring(0, end));
    if (meta is! Map<String, Object?> || meta['checked'] is! String) {
      throw const FormatException('Invalid snapshot metadata');
    }
    final tag = meta['etag'];
    if (tag != null &&
        (tag is! String ||
            tag.length > 1024 ||
            tag.contains(RegExp(r'[\r\n]')))) {
      throw const FormatException('Invalid validator');
    }
    return parse(
      feed,
      saved.substring(end + 1),
      DateTime.parse(meta['checked']! as String),
      tag as String?,
    );
  }

  static FeedSnapshot parse(
    ThreatFeed feed,
    String text,
    DateTime checked,
    String? etag,
  ) {
    if (text.isEmpty || text.length > maxFeedBytes) {
      throw const FormatException('Invalid feed size');
    }
    final Iterable<String> rows;
    if (feed == ThreatFeed.phishDestroy) {
      final input = jsonDecode(text);
      if (input is! List ||
          input.length > 1000000 ||
          input.any((v) => v is! String)) {
        throw const FormatException('Expected a JSON array of domains');
      }
      rows = input.cast<String>();
    } else {
      rows = const LineSplitter()
          .convert(text)
          .where((line) => line.isNotEmpty);
    }
    var skipped = 0;
    final valid = <String>[];
    for (final row in rows) {
      if (valid.length + skipped >= 1000000) {
        throw const FormatException('Too many entries');
      }
      if (ThreatDataset.isValidDomain(row)) {
        valid.add(row);
      } else {
        skipped++;
      }
    }
    if (valid.isEmpty || skipped * 100 > valid.length + skipped) {
      throw const FormatException('Too many invalid domains');
    }
    final data = ThreatDataset.domains(
      source: feed.label,
      domains: valid,
      includeSubdomains: feed == ThreatFeed.certPolska,
    );
    return FeedSnapshot(data, text, checked, etag, skipped);
  }
}

typedef FetchFeed =
    Future<FeedSnapshot> Function(
      ThreatFeed feed,
      FeedSnapshot? previous,
      DateTime now,
    );
Future<FeedSnapshot> fetchThreatFeed(
  ThreatFeed feed,
  FeedSnapshot? previous,
  DateTime now,
) async {
  final client = http.Client();
  try {
    // Only catalog URLs can reach this path, regardless of which link was tapped.
    final request = http.Request('GET', Uri.parse(feed.url))
      ..followRedirects = false;
    if (!kIsWeb && previous?.etag != null) {
      request.headers['If-None-Match'] = previous!.etag!;
    }
    return await _download(
      client,
      request,
      feed,
      previous,
      now,
    ).timeout(const Duration(seconds: 90));
  } finally {
    client.close();
  }
}

Future<FeedSnapshot> _download(
  http.Client client,
  http.Request request,
  ThreatFeed feed,
  FeedSnapshot? previous,
  DateTime now,
) async {
  final response = await client.send(request);
  if (response.statusCode == 304 && previous != null) {
    return previous.revalidated(now);
  }
  if (response.statusCode != 200) {
    throw const FormatException('Unexpected feed response');
  }
  if ((response.contentLength ?? 0) > maxFeedBytes) {
    throw const FormatException('Feed too large');
  }
  final bytes = BytesBuilder(copy: false);
  await for (final part in response.stream) {
    if (bytes.length + part.length > maxFeedBytes) {
      throw const FormatException('Feed too large');
    }
    bytes.add(part);
  }
  final text = utf8.decode(bytes.takeBytes());
  final etag = response.headers['etag'];
  return compute(_parseDownload, (feed, text, now, etag));
}

FeedSnapshot _parseDownload((ThreatFeed, String, DateTime, String?) input) =>
    FeedSnapshot.parse(input.$1, input.$2, input.$3, input.$4);
Future<FeedSnapshot> restoreFeed(ThreatFeed feed, String saved) =>
    compute(_decodeSnapshot, (feed, saved));
FeedSnapshot _decodeSnapshot((ThreatFeed, String) input) =>
    FeedSnapshot.decode(input.$1, input.$2);
