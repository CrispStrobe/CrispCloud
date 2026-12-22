import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:crisp_catalog/crisp_catalog.dart';
import 'package:uuid/uuid.dart';

import 'catalogue_files.dart';
import 'local_file_service.dart';

/// Holds access scopes until native work has actually settled, even if a
/// dialog closes while it is stopping. Cancellation is cooperative and output
/// publication stays owned by the native operation.
class CatalogueJob {
  CatalogueJob(this.backend, this.local, this.request, this.scopes) {
    future = _run();
  }
  final CatalogBackend backend;
  final LocalFileService local;
  final Map<String, Object?> request;
  final List<String> scopes;
  final String id = const Uuid().v4();
  final progress = ValueNotifier<Map<String, dynamic>>({'phase': 'starting'});
  late final Future<Map<String, dynamic>> future;
  Timer? _timer;
  bool _polling = false, _finished = false;
  bool stopRequested = false;
  Future<Map<String, dynamic>> _run() async {
    _timer = Timer.periodic(
      const Duration(milliseconds: 500),
      (_) => unawaited(_poll()),
    );
    Future<Map<String, dynamic>> enter(int at) {
      if (at == scopes.length) {
        return backend.execute({...request, 'jobId': id});
      }
      return local.withFileOperationAccess(scopes[at], () => enter(at + 1));
    }

    try {
      return await enter(0);
    } finally {
      _finished = true;
      _timer?.cancel();
      unawaited(
        backend
            .execute({'op': 'forget_job', 'jobId': id})
            .catchError((Object _) => <String, dynamic>{}),
      );
    }
  }

  Future<void> _poll() async {
    if (_finished || _polling) return;
    _polling = true;
    try {
      final value = await backend.execute({'op': 'status', 'jobId': id});
      if (!_finished) progress.value = value;
    } catch (_) {
      // Main operation retains and reports its own failure.
    } finally {
      _polling = false;
    }
  }

  Future<void> stop() async {
    if (_finished || stopRequested) return;
    stopRequested = true;
    progress.value = {...progress.value, 'stopRequested': true};
    await backend.execute({'op': 'cancel', 'jobId': id});
  }
}

/// Keeps the selected folder's access scope open for the watcher lifetime.
/// An uncertain event invalidates the batch and requires a new baseline.
class CatalogueWatch {
  CatalogueWatch._(this.root, this.onChange);

  final String root;
  final void Function(CatalogueWatch) onChange;
  final _ready = Completer<void>();
  final _closed = Completer<void>();
  final _settled = Completer<void>();
  final _pending = <String>{};
  bool _lostEvents = false;
  bool get lostEvents => _lostEvents;
  bool get hasChanges => _pending.isNotEmpty;

  static Future<CatalogueWatch> start({
    required LocalFileService local,
    required String root,
    required String output,
    required void Function(CatalogueWatch) onChange,
    Future<Stream<List<String>>> Function(String, String) open =
        openCatalogueWatch,
  }) async {
    final watch = CatalogueWatch._(root, onChange);
    unawaited(watch._listen(local, output, open));
    await watch._ready.future;
    return watch;
  }

  Future<void> _listen(
    LocalFileService local,
    String output,
    Future<Stream<List<String>>> Function(String, String) open,
  ) async {
    try {
      await local.withFileOperationAccess(root, () async {
        final stream = await open(root, output);
        final subscription = stream.listen(
          _add,
          onError: (Object _) => _invalidate(),
          onDone: _invalidate,
        );
        _ready.complete();
        try {
          await _closed.future;
        } finally {
          await subscription.cancel();
        }
      });
    } catch (error, stack) {
      if (_ready.isCompleted) {
        _invalidate();
      } else {
        _ready.completeError(error, stack);
      }
    } finally {
      _settled.complete();
    }
  }

  void _add(List<String> paths) {
    if (_closed.isCompleted) return;
    for (final path in paths) {
      if (_pending.any(
        (parent) => path == parent || path.startsWith('$parent/'),
      )) {
        continue;
      }
      _pending.removeWhere((child) => child.startsWith('$path/'));
      _pending.add(path);
      if (_pending.length > 32) {
        _invalidate();
        return;
      }
    }
    onChange(this);
  }

  void _invalidate() {
    if (_closed.isCompleted) return;
    _lostEvents = true;
    _pending.clear();
    _closed.complete();
    onChange(this);
  }

  List<String> takeChanges() {
    final paths = _pending.toList(growable: false);
    _pending.clear();
    return paths;
  }

  Future<void> stop() async {
    if (!_closed.isCompleted) _closed.complete();
    _pending.clear();
    await _settled.future;
  }
}
