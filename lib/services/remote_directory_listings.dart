import 'dart:async';

import 'cloud_storage_interface.dart';

class RemoteListingInvalidated implements Exception {
  const RemoteListingInvalidated();
}

/// Shares presentation reads by exact client instance and path. Mutation
/// checks and transfer planning continue to use their independent fresh reads.
class RemoteDirectoryListings {
  RemoteDirectoryListings._(this._client);

  static final _byClient = Expando<RemoteDirectoryListings>();
  static int _nextId = 0;

  static RemoteDirectoryListings forClient(CloudStorageClient client) =>
      _byClient[client] ??= RemoteDirectoryListings._(client);

  final CloudStorageClient _client;
  final int _id = _nextId++;
  int _revision = 0;
  int get revision => _revision;
  final _active = <_SharedDirectoryRead>{};
  final _joinable = <String, _SharedDirectoryRead>{};

  String cacheKey(String path) => 'remote-listing:$_id:$_revision:$path';

  Stream<Map<String, dynamic>> read(String path) => Stream.multi((listener) {
    final existing = _joinable[path];
    late final _SharedDirectoryRead job;
    void detach() {
      if (identical(_joinable[path], job)) _joinable.remove(path);
    }

    job =
        existing ??
        _SharedDirectoryRead(detach, () {
          detach();
          _active.remove(job);
        });
    _active.add(job);
    _joinable[path] = job;
    job.attach(listener);
    if (existing == null) {
      try {
        final client = _client;
        final pages = client is ProgressiveCloudDirectoryReader
            ? (client as ProgressiveCloudDirectoryReader).listPathPages(path)
            : Stream.fromFuture(Future.sync(() => client.listPath(path)));
        job.start(pages);
      } catch (error, stack) {
        job.finish(error, stack);
      }
    }
  });

  void invalidate() {
    _revision++;
    for (final job in _active.toList()) {
      job.finish(const RemoteListingInvalidated(), StackTrace.empty);
    }
  }
}

class _SharedDirectoryRead {
  _SharedDirectoryRead(this._stopReplay, this._remove);

  final void Function() _stopReplay;
  int _replayRows = 0;
  bool _replaying = true;

  final void Function() _remove;
  final _history = <Map<String, dynamic>>[];
  final _listeners = <MultiStreamController<Map<String, dynamic>>>{};
  StreamSubscription<Map<String, dynamic>>? _upstream;
  bool _closed = false;

  void attach(MultiStreamController<Map<String, dynamic>> listener) {
    _listeners.add(listener);
    listener.onCancel = () {
      _listeners.remove(listener);
      if (_listeners.isEmpty) finish();
    };
    for (final page in _history) {
      listener.add(page);
    }
  }

  void start(Stream<Map<String, dynamic>> pages) {
    final subscription = pages.listen(
      (page) {
        if (_closed) return;
        // Subscribers already attached keep receiving the full stream.
        // Late subscribers start a fresh read once replay would be excessive.
        if (_replaying) {
          for (final key in const ['files', 'folders']) {
            final rows = page[key];
            if (rows is List) _replayRows += rows.length;
          }
          if (_replayRows > 4096 || _history.length >= 128) {
            _replaying = false;
            _history.clear();
            _stopReplay();
          } else {
            _history.add(page);
          }
        }
        for (final listener in _listeners) {
          listener.add(page);
        }
      },
      onError: finish,
      onDone: finish,
    );
    if (_closed) {
      _cancel(subscription);
    } else {
      _upstream = subscription;
    }
  }

  void finish([Object? error, StackTrace? stack]) {
    if (_closed) return;
    _closed = true;
    _remove();
    _history.clear();
    final listeners = _listeners.toList();
    _listeners.clear();
    for (final listener in listeners) {
      if (error != null) listener.addError(error, stack);
      listener.close();
    }
    if (_upstream case final subscription?) _cancel(subscription);
  }

  void _cancel(StreamSubscription<Map<String, dynamic>> subscription) {
    unawaited(subscription.cancel().catchError((Object _) {}));
  }
}

/// Accumulate only comparison fields from each page, independent of page order.
/// This signature is for refresh decisions only, never for mutation checks.
class RemoteListingFingerprint {
  RemoteListingFingerprint({required this.showHidden});
  final bool showHidden;
  final _rows = <String>[];
  int count = 0;

  void addPage(Map<String, dynamic> result) {
    void add(Map item, String kind, {bool file = false}) {
      count++;
      final name = item['name']?.toString() ?? '';
      if (name.isEmpty || (!showHidden && name.startsWith('.'))) return;
      final date = _remoteFingerprintDate(
        item['modificationTime'] ?? item['lastModified'] ?? item['timestamp'],
      );
      final type = file
          ? (item['fileType'] ?? item['type'] ?? '').toString()
          : '';
      final size = file ? (item['size']?.toString() ?? '') : '';
      _rows.add('$kind:$name|${item['uuid'] ?? ''}|$date|$type|$size');
    }

    for (final item in (result['folders'] as List<dynamic>?) ?? const []) {
      if (item is Map) add(item, 'd');
    }
    for (final item in (result['files'] as List<dynamic>?) ?? const []) {
      if (item is Map) add(item, 'f', file: true);
    }
  }

  String finish() {
    _rows.sort();
    return _rows.join('\u0001');
  }

  String _remoteFingerprintDate(dynamic value) {
    if (value == null) return '';
    if (value is int) return value.toString();
    final text = value.toString();
    final parsed = DateTime.tryParse(text);
    return parsed?.microsecondsSinceEpoch.toString() ?? text;
  }
}
