import 'dart:async';
import 'package:crisp_link_safety/crisp_link_safety.dart';
import 'package:crisp_link_safety/crisp_link_safety_starter.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'feed.dart';
import 'storage.dart';

class LinkSafetyController extends ChangeNotifier {
  LinkSafetyController({
    SnapshotStore? storage,
    FetchFeed? fetch,
    DateTime Function()? clock,
  }) : _store = storage ?? SnapshotStore(),
       _fetch = fetch ?? fetchThreatFeed,
       _now = clock ?? DateTime.now;
  static final instance = LinkSafetyController();
  final SnapshotStore _store;
  final FetchFeed _fetch;
  final DateTime Function() _now;
  final _snapshots = <ThreatFeed, FeedSnapshot>{};
  final _attempted = <ThreatFeed, DateTime>{};
  final _operations = <ThreatFeed, Completer<void>>{};
  final _errors = <ThreatFeed>{};
  final _damaged = <ThreatFeed>{};
  SharedPreferences? _prefs;
  Future<void>? _loading;
  Timer? _timer;
  bool _started = false;
  bool enabled = true;
  bool saving = false;
  bool settingsError = false;
  bool ready = false;
  bool get hasStarter => starterCount != 0;
  int get starterCount => bundledLinkSafetyDataset(_now())?.length ?? 0;
  FeedSnapshot? snapshot(ThreatFeed feed) => _snapshots[feed];
  bool busy(ThreatFeed feed) => _operations.containsKey(feed);
  bool failed(ThreatFeed feed) => _errors.contains(feed);
  bool installed(ThreatFeed feed) =>
      _snapshots.containsKey(feed) || _damaged.contains(feed);
  bool expired(ThreatFeed feed) =>
      !(_snapshots[feed]?.usable(feed, _now()) ?? false);

  Future<void> load() => _loading ??= _restore();
  Future<void> _restore() async {
    try {
      _prefs = await SharedPreferences.getInstance();
      enabled = _prefs!.getBool('crisp_link_safety.enabled.v1') ?? true;
    } catch (_) {
      settingsError = true;
    }
    for (final feed in ThreatFeed.values.where((f) => f.available)) {
      try {
        final text = await _store.read(feed.name);
        if (text != null) {
          try {
            _snapshots[feed] = await restoreFeed(feed, text);
          } on FormatException {
            _damaged.add(feed);
            _errors.add(feed);
          }
        }
      } catch (_) {
        _errors.add(feed);
      }
    }
    ready = true;
    notifyListeners();
  }

  Future<void> setEnabled(bool value) async {
    await load();
    if (saving) return;
    saving = true;
    notifyListeners();
    try {
      final prefs = _prefs ??= await SharedPreferences.getInstance();
      if (!await prefs.setBool('crisp_link_safety.enabled.v1', value)) {
        throw StateError('Settings');
      }
      enabled = value;
      settingsError = false;
    } catch (_) {
      settingsError = true;
    } finally {
      saving = false;
      notifyListeners();
      _schedule();
    }
  }

  /// Call on app startup or resume. Only a user-installed feed is refreshed.
  Future<void> start() async {
    _started = true;
    await load();
    await _refreshDue();
  }

  Future<void> resume() => start();
  void pause() {
    _started = false;
    _timer?.cancel();
  }

  void _schedule() {
    _timer?.cancel();
    if (_started && enabled && _snapshots.isNotEmpty) {
      _timer = Timer(
        const Duration(minutes: 5),
        () => unawaited(_refreshDue()),
      );
    }
  }

  Future<void> _refreshDue() async {
    final now = _now();
    if (_started && enabled) {
      await Future.wait([
        for (final entry in _snapshots.entries.toList())
          if ((now.isBefore(entry.value.checked) ||
                  now.difference(entry.value.checked) >=
                      entry.key.refreshAfter) &&
              (_attempted[entry.key] == null ||
                  now.isBefore(_attempted[entry.key]!) ||
                  now.difference(_attempted[entry.key]!) >=
                      const Duration(minutes: 5)))
            update(entry.key),
      ]);
    }
    _schedule();
  }

  /// A replacement becomes visible only after validation and durable storage.
  Future<void> update(ThreatFeed feed) async {
    await load();
    if (!feed.available) return;
    final active = _operations[feed];
    if (active != null) return active.future;
    final operation = _operations[feed] = Completer<void>();
    _errors.remove(feed);
    notifyListeners();
    try {
      _attempted[feed] = _now();
      final next = await _fetch(feed, _snapshots[feed], _now());
      await _store.write(feed.name, next.encode());
      _snapshots[feed] = next;
      _damaged.remove(feed);
    } catch (_) {
      _errors.add(feed);
    } finally {
      _operations.remove(feed);
      operation.complete();
      notifyListeners();
      _schedule();
    }
  }

  Future<void> remove(ThreatFeed feed) async {
    await load();
    // A remove requested during a refresh takes effect after the pending
    // durable write. A second remove is safe even if the file is gone.
    while (_operations.containsKey(feed)) {
      await _operations[feed]!.future;
    }
    final operation = _operations[feed] = Completer<void>();
    notifyListeners();
    try {
      await _store.remove(feed.name);
      _snapshots.remove(feed);
      _attempted.remove(feed);
      _errors.remove(feed);
      _damaged.remove(feed);
    } catch (_) {
      _errors.add(feed);
    } finally {
      _operations.remove(feed);
      operation.complete();
      notifyListeners();
      _schedule();
    }
  }

  LinkAssessment assess(String href, {String? displayedText}) {
    final now = _now();
    final starter = bundledLinkSafetyDataset(now);
    final checker = LinkSafetyChecker(
      datasets: [
        if (enabled) ...[
          if (starter != null && snapshot(ThreatFeed.phishDestroy) == null)
            starter,
          for (final entry in _snapshots.entries)
            if (entry.value.usable(entry.key, now)) entry.value.data,
        ],
      ],
    );
    return checker.check(href, displayedText: displayedText);
  }

  @override
  void dispose() {
    pause();
    super.dispose();
  }
}
