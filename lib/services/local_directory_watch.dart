import 'dart:async';

import 'log_service.dart';

/// One folder subscription. Coalesce bursts without postponing a check
/// indefinitely, and keep at most one follow-up while a check is running.
class LocalDirectoryWatch {
  LocalDirectoryWatch({
    required this.path,
    required this.check,
    required this.invalidate,
    required this.pollInterval,
    this.batchInterval = const Duration(milliseconds: 350),
    this.quietInterval,
  });

  static const _log = Log('LocalDirectoryWatch');
  final String path;
  final Future<void> Function() check;
  final void Function(String) invalidate;
  final Duration pollInterval;
  final Duration batchInterval;

  /// Optionally run earlier once a burst settles. [batchInterval] remains
  /// the upper bound even when a writer never goes quiet.
  final Duration? quietInterval;
  StreamSubscription<String>? _events;
  Timer? _batch;
  Timer? _quiet;
  Timer? _poll;
  bool _checking = false;
  bool _pending = false;
  bool _closed = false;

  /// A missing event source means the filesystem only supports polling.
  void start(Stream<String> Function()? events) {
    if (_closed || _poll != null || _events != null) return;
    if (events == null) {
      _startPolling();
      return;
    }
    try {
      _events = events().listen(
        (changed) {
          if (_closed) return;
          invalidate(changed);
          _batch ??= Timer(batchInterval, _flush);
          if (quietInterval case final delay?) {
            _quiet?.cancel();
            _quiet = Timer(delay, _flush);
          }
        },
        onError: (Object error) {
          _log.debug('Directory notifications failed: $error');
          _notificationsStopped();
        },
        onDone: _notificationsStopped,
        cancelOnError: true,
      );
    } catch (error) {
      _log.debug('Directory notifications unavailable: $error');
      _startPolling();
    }
  }

  void _cancelBatch() {
    _batch?.cancel();
    _batch = null;
    _quiet?.cancel();
    _quiet = null;
  }

  void _flush() {
    _cancelBatch();
    unawaited(_run());
  }

  void _notificationsStopped() {
    if (_closed || _poll != null) return;
    _startPolling();
    // Removing the watched folder can close the stream without a final event.
    _flush();
  }

  void _startPolling() {
    _poll = Timer.periodic(pollInterval, (_) {
      if (!_checking) unawaited(_run());
    });
  }

  Future<void> _run() async {
    if (_closed) return;
    if (_checking) {
      _pending = true;
      return;
    }
    _checking = true;
    try {
      do {
        _pending = false;
        try {
          await check();
        } catch (error) {
          _log.warn('Directory change check failed', error);
        }
      } while (!_closed && _pending);
    } finally {
      _checking = false;
    }
  }

  void dispose() {
    _closed = true;
    _poll?.cancel();
    _cancelBatch();
    unawaited(
      _events?.cancel().catchError((Object error) {
        _log.warn('Stopping directory notifications failed', error);
      }),
    );
  }
}
