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
  final _active = <String, _SharedDirectoryRead>{};

  String cacheKey(String path) => 'remote-listing:$_id:$_revision:$path';

  Stream<Map<String, dynamic>> read(String path) => Stream.multi((listener) {
    final existing = _active[path];
    final job = existing ?? _SharedDirectoryRead(() => _active.remove(path));
    _active[path] = job;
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
    for (final job in _active.values.toList()) {
      job.finish(const RemoteListingInvalidated(), StackTrace.empty);
    }
  }
}

class _SharedDirectoryRead {
  _SharedDirectoryRead(this._remove);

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
        _history.add(page);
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
