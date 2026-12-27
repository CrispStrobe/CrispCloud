import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:watcher/watcher.dart';

import 'local_directory_watch.dart';
import 'log_service.dart';
import 'placeholder_service.dart';
import 'sync_database.dart';

typedef SyncWatchCallback = Future<void> Function(int pairId);

/// Watch each folder independently but send changes through one sync engine.
/// A pair can have at most one outstanding turn in addition to its active run.
class SyncWatcherService {
  SyncWatcherService({
    this.debounceDelay = const Duration(seconds: 5),
    this.pollInterval = const Duration(minutes: 5),
    Stream<String> Function(String)? events,
  }) : _events = events ?? _directoryEvents;

  static const _log = Log('SyncWatcher');
  final Duration debounceDelay;
  final Duration pollInterval;
  final Stream<String> Function(String) _events;
  static Stream<String> _directoryEvents(String path) =>
      DirectoryWatcher(path).events.map((event) => event.path);

  final _watchers =
      <
        int,
        ({SyncPair pair, LocalDirectoryWatch watch, SyncWatchCallback callback})
      >{};
  final _pending = <int>{};
  bool _draining = false;
  bool _disposed = false;

  /// When the foreground engine or schedule prevents a run, the owner calls
  /// [resume] once the restriction lifts. Events remain queued in the meantime.
  bool Function()? canRun;

  void watchPair(SyncPair pair, SyncWatchCallback onChanged) {
    if (kIsWeb || _disposed) return;
    if (!pair.enabled) {
      unwatchPair(pair.id);
      return;
    }
    final previous = _watchers[pair.id];
    if (previous != null && previous.pair.hasSameSyncSettings(pair)) return;
    unwatchPair(pair.id);

    final watch = LocalDirectoryWatch(
      path: pair.localPath,
      pollInterval: pollInterval,
      quietInterval: debounceDelay,
      batchInterval: debounceDelay * 6,
      invalidate: (_) {},
      check: () async {
        _pending.add(pair.id);
        resume();
      },
    );
    _watchers[pair.id] = (pair: pair, watch: watch, callback: onChanged);
    watch.start(
      () => _events(pair.localPath).where((path) {
        // Ignore the same private files as the local scan, especially temporary
        // transfers and cloud-only stubs produced by sync itself.
        final relative = p.relative(path, from: pair.localPath);
        return !p
            .split(relative)
            .any(
              (name) =>
                  name.startsWith('.') ||
                  PlaceholderService.isPlaceholder(name),
            );
      }),
    );
  }

  void resume() {
    if (_disposed || _draining || _pending.isEmpty) return;
    _draining = true;
    scheduleMicrotask(_drain);
  }

  Future<void> _drain() async {
    try {
      while (_pending.isNotEmpty && (canRun?.call() ?? true)) {
        final id = _pending.first;
        _pending.remove(id);
        final registration = _watchers[id];
        if (registration == null) continue;
        try {
          await registration.callback(id);
        } catch (error, stack) {
          _log.error('Automatic sync failed for pair $id', error, stack);
        }
      }
    } finally {
      _draining = false;
    }
  }

  void unwatchPair(int pairId) {
    _pending.remove(pairId);
    _watchers.remove(pairId)?.watch.dispose();
  }

  void unwatchAll() {
    for (final id in watchedPairIds) {
      unwatchPair(id);
    }
  }

  bool isWatching(int pairId) => _watchers.containsKey(pairId);
  Set<int> get watchedPairIds => _watchers.keys.toSet();
  int get watcherCount => _watchers.length;

  void dispose() {
    _disposed = true;
    canRun = null;
    unwatchAll();
  }
}

/// Explicit polling for callers that do not use directory notifications.
class PollingWatcherService {
  PollingWatcherService({this.interval = const Duration(minutes: 5)});

  static const _log = Log('PollingWatcher');
  final Duration interval;
  Timer? _timer;
  bool _running = false;

  void start(List<int> pairIds, SyncWatchCallback callback) {
    stop();
    final ids = pairIds.toSet();
    if (ids.isEmpty) return;
    _timer = Timer.periodic(interval, (timer) async {
      if (_running) return;
      _running = true;
      try {
        for (final id in ids) {
          if (!timer.isActive) break;
          try {
            await callback(id);
          } catch (error, stack) {
            _log.error('Polling sync failed for pair $id', error, stack);
          }
        }
      } finally {
        _running = false;
      }
    });
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  void dispose() => stop();
}
