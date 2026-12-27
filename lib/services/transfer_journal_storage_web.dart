import 'dart:async';
import 'dart:js_interop';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:web/web.dart' as web;

import 'transfer_journal_storage.dart';

TransferJournalStorage createTransferJournalStorage() =>
    WebTransferJournalStorage();

/// Numeric keys keep events in replay order. Key zero is a generation counter
/// and migration marker, even when compaction removes the last job.
class WebTransferJournalStorage implements TransferJournalStorage {
  WebTransferJournalStorage({this.databaseName = 'crispcloud_transfers_v2'});

  static const key = 'commander_transfer_journal_v1';
  final String databaseName;
  Future<web.IDBDatabase>? _opening;
  int? _generation;
  int _length = 0;
  @override
  bool get hasUnterminatedTail => false;

  Future<web.IDBDatabase> _open() async {
    final done = Completer<web.IDBDatabase>();
    final request = web.window.indexedDB.open(databaseName, 1);
    request.onupgradeneeded = ((web.Event _) {
      (request.result as web.IDBDatabase).createObjectStore('events');
    }).toJS;
    request.onsuccess = ((web.Event _) {
      final database = request.result as web.IDBDatabase;
      if (done.isCompleted) {
        database.close();
        return;
      }
      database.onversionchange = ((web.Event _) => database.close()).toJS;
      done.complete(database);
    }).toJS;
    void failed(web.Event _) {
      if (!done.isCompleted) {
        done.completeError(
          StateError(
            'Cannot open transfer history. Close other CrispCloud tabs and try again.',
          ),
        );
      }
    }

    request.onerror = failed.toJS;
    request.onblocked = failed.toJS;
    return done.future;
  }

  /// Read and compare the generation inside the same transaction as the write.
  /// A stale tab must reload before it can append or compact over newer jobs.
  Future<void> _transaction(
    void Function(web.IDBObjectStore, int?) action,
  ) async {
    final db = await (_opening ??= _open());
    final tx = db.transaction('events'.toJS, 'readwrite');
    final store = tx.objectStore('events');
    final done = Completer<void>();
    Object? failure;
    tx.oncomplete = ((web.Event _) => done.complete()).toJS;
    tx.onabort = ((web.Event _) {
      done.completeError(
        failure ??
            StateError(
              'Transfer journal transaction aborted: ${tx.error?.message}',
            ),
      );
    }).toJS;
    final version = store.get(0.toJS);
    version.onsuccess = ((web.Event _) {
      try {
        final value = version.result;
        action(
          store,
          value.isUndefinedOrNull ? null : (value as JSNumber).toDartInt,
        );
      } catch (error) {
        failure = error;
        tx.abort();
      }
    }).toJS;
    await done.future;
  }

  @override
  Future<List<String>> readLines() async {
    SharedPreferences? prefs;
    try {
      prefs = await SharedPreferences.getInstance();
    } catch (_) {
      // An existing IndexedDB journal can still be read without localStorage.
    }
    late web.IDBRequest read;
    await _transaction((store, generation) {
      if (generation == null) {
        // Check the marker before decoding legacy data. Never mark migration
        // complete if the only copy of the previous history is unreadable.
        if (prefs == null) {
          throw StateError('Cannot access the previous transfer history.');
        }
        final List<String>? legacy;
        try {
          legacy = prefs.getStringList(key);
        } on TypeError {
          throw const FormatException('Invalid previous transfer history.');
        }
        store.add(0.toJS, 0.toJS);
        if (legacy != null) _insert(store, legacy);
      }
      read = store.getAll();
    });
    final values = (read.result as JSArray<JSAny>).toDart;
    final lines = [
      for (final value in values.skip(1)) (value as JSString).toDart,
    ];
    _generation = (values.first as JSNumber).toDartInt;
    _length = lines.length;
    // The marker makes migration idempotent even if cleanup is interrupted.
    if (prefs != null && prefs.containsKey(key)) {
      try {
        await prefs.remove(key);
      } catch (_) {
        // Retry cleanup on the next open. IndexedDB is already authoritative.
      }
    }
    return lines;
  }

  void _insert(web.IDBObjectStore store, List<String> lines) {
    for (var i = 0; i < lines.length; i++) {
      store.add(lines[i].toJS, (i + 1).toJS);
    }
  }

  Future<void> _write(List<String>? replacement, String? line) async {
    if (_generation == null) await readLines();
    final expected = _generation!;
    final nextLength = replacement?.length ?? _length + 1;
    await _transaction((store, current) {
      if (current != expected) {
        throw StateError(
          'Transfer history changed in another tab. Reload before continuing.',
        );
      }
      if (replacement != null) {
        store.clear();
        _insert(store, replacement);
      } else {
        store.add(line!.toJS, nextLength.toJS);
      }
      store.put((expected + 1).toJS, 0.toJS);
    });
    _generation = expected + 1;
    _length = nextLength;
  }

  @override
  Future<void> append(String line) => _write(null, line);

  @override
  Future<void> rewrite(List<String> lines) => _write(lines, null);
}
