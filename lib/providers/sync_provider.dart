// lib/providers/sync_provider.dart
//
// Riverpod provider for the sync engine. Manages sync pairs,
// triggers sync runs, and exposes sync status to the UI.

import 'dart:async';
import 'dart:ui' show Locale;

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/storage_reference.dart';
import '../services/background_sync_service.dart';
import '../services/placeholder_service.dart';
import '../services/sync_database.dart';
import '../services/sync_engine.dart';
import '../services/sync_offline_service.dart';
import '../services/sync_source_binding.dart';
import '../services/storage_identity.dart';
import '../services/sync_watcher.dart';
import '../services/transfer_journal.dart';
import '../services/tray_service.dart';
import '../services/log_service.dart';
import 'auth_provider.dart';
import 'core_providers.dart' show localeProvider;
import 'error_provider.dart';
import '../services/auth_sync_notice.dart';

class SyncNotifier extends ChangeNotifier {
  static const _log = Log('SyncNotifier');
  final Ref _ref;
  late final SyncDatabase _db;
  late final SyncEngine _engine;
  late final SyncWatcherService _watcher;
  final TrayService _tray = TrayService();
  bool _watchEnabled = false;
  Timer? _watchResume;
  DateTime Function() _now = DateTime.now;
  bool _disposed = false;
  bool _trayInitialized = false;

  List<SyncPair> _pairs = [];
  bool _isSyncing = false;
  SyncResult? _lastResult;
  String? _currentPairName;
  bool _backgroundSyncEnabled = false;
  int _backgroundSyncIntervalMinutes = 15;
  int _autoEvictDays = 0; // 0 = disabled

  // Bandwidth scheduling
  bool _syncOnlyOnWifi = false;
  int _syncStartHour = 0; // 0 = no restriction
  int _syncEndHour = 0; // 0 = no restriction

  static const _autoEvictDaysKey = 'sync_auto_evict_days';
  static const _syncOnlyOnWifiKey = 'sync_only_on_wifi';
  static const _syncStartHourKey = 'sync_start_hour';
  static const _syncEndHourKey = 'sync_end_hour';

  SyncNotifier(this._ref) {
    _db = SyncDatabase();
    _engine = SyncEngine(_db, journal: _ref.read(transferJournalProvider));
    _watcher = SyncWatcherService();
    _loadPairs();
    _loadBackgroundSyncState();
    _loadAutoEvictDays();
    _loadBandwidthSchedule();
  }

  /// Testing constructor: injects a pre-built [SyncDatabase] (e.g. in-memory)
  /// and skips background loading so no disk / tray access occurs in tests.
  @visibleForTesting
  SyncNotifier.forTesting(
    this._ref,
    SyncDatabase db, {
    SyncWatcherService? watcher,
    SyncEngine? engine,
    DateTime Function()? now,
  }) {
    _now = now ?? DateTime.now;
    _db = db;
    _engine =
        engine ?? SyncEngine(_db, journal: _ref.read(transferJournalProvider));
    _watcher = watcher ?? SyncWatcherService();
    // Do NOT call _loadPairs / _loadBackgroundSyncState etc. in tests.
  }

  // --- Getters ---
  List<SyncPair> get pairs => _pairs;
  bool get isSyncing => _isSyncing;
  SyncResult? get lastResult => _lastResult;
  String? get currentPairName => _currentPairName;
  SyncDatabase get database => _db;
  bool get isWatchEnabled => _watchEnabled;
  int get watcherCount => _watcher.watcherCount;
  bool get isTrayActive => _trayInitialized;
  int get autoEvictDays => _autoEvictDays;
  bool get syncOnlyOnWifi => _syncOnlyOnWifi;
  int get syncStartHour => _syncStartHour;
  int get syncEndHour => _syncEndHour;

  /// Check if sync is allowed right now based on bandwidth schedule.
  bool get isSyncAllowedNow {
    // Check time window
    if (_syncStartHour != 0 || _syncEndHour != 0) {
      final hour = _now().hour;
      if (_syncStartHour < _syncEndHour) {
        // e.g. 2-6: allowed between 2:00 and 5:59
        if (hour < _syncStartHour || hour >= _syncEndHour) return false;
      } else if (_syncStartHour > _syncEndHour) {
        // e.g. 22-6: allowed from 22:00 to 5:59 (overnight)
        if (hour < _syncStartHour && hour >= _syncEndHour) return false;
      }
    }
    // WiFi check would require connectivity_plus package — for now just expose the flag
    return true;
  }

  /// Whether background sync is currently scheduled on this device.
  bool get isBackgroundSyncEnabled => _backgroundSyncEnabled;

  /// The interval (in minutes) between background sync runs.
  int get backgroundSyncIntervalMinutes => _backgroundSyncIntervalMinutes;

  /// Initialize system tray (call once from app startup on desktop).
  Future<void> initTray({
    required VoidCallback onShowApp,
    required VoidCallback onQuit,
  }) async {
    if (!TrayService.isSupported || _trayInitialized) return;
    await _tray.initialize(
      onSyncAll: () => syncAll(),
      onShowApp: onShowApp,
      onQuit: onQuit,
      locale: _ref.read(localeProvider),
    );
    _trayInitialized = true;
    _updateTray();
  }

  /// Refresh tray text when the app's language override changes.
  void setTrayLocale(Locale? locale) {
    unawaited(_tray.setLocale(locale));
  }

  // --- Auto-eviction ---

  Future<void> _loadAutoEvictDays() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _autoEvictDays = prefs.getInt(_autoEvictDaysKey) ?? 0;
      notifyListeners();
    } catch (e) {
      _log.warn('operation failed', e);
    }
  }

  Future<void> _loadBandwidthSchedule() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _syncOnlyOnWifi = prefs.getBool(_syncOnlyOnWifiKey) ?? false;
      _syncStartHour = prefs.getInt(_syncStartHourKey) ?? 0;
      _syncEndHour = prefs.getInt(_syncEndHourKey) ?? 0;
      _rescheduleWatch();
    } catch (e) {
      _log.warn('operation failed', e);
    }
  }

  /// Set bandwidth scheduling: sync only on WiFi.
  Future<void> setSyncOnlyOnWifi(bool value) async {
    _syncOnlyOnWifi = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_syncOnlyOnWifiKey, value);
  }

  /// Set allowed sync hours (0,0 = no restriction). Uses 24h format.
  Future<void> setSyncHours(int startHour, int endHour) async {
    _syncStartHour = startHour;
    _syncEndHour = endHour;
    _rescheduleWatch();
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_syncStartHourKey, startHour);
    await prefs.setInt(_syncEndHourKey, endHour);
  }

  /// Get the current auto-evict threshold (days). 0 = disabled.
  int getAutoEvictDays() => _autoEvictDays;

  /// Persist the auto-evict threshold and refresh state.
  Future<void> setAutoEvictDays(int days) async {
    _autoEvictDays = days;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_autoEvictDaysKey, days);
    } catch (e) {
      _log.error('Failed to persist auto-evict days: $e');
    }
  }

  /// Run auto-eviction for all pairs that have placeholders enabled.
  Future<int> runAutoEviction() async {
    if (_autoEvictDays <= 0) return 0;
    try {
      final service = PlaceholderService(
        _db,
        journal: _ref.read(transferJournalProvider),
      );
      final client = _ref.read(authProvider).client;
      final count = await service.autoEvict(
        _autoEvictDays,
        _db,
        client: client,
        isCurrent: () =>
            !_disposed && identical(_ref.read(authProvider).client, client),
      );
      if (count > 0) {
        _log.info('Auto-eviction freed $count file(s)');
        await _loadPairs();
      }
      return count;
    } catch (e) {
      _log.error('Auto-eviction failed: $e');
      return 0;
    }
  }

  // --- Background sync ---

  /// Load persisted background-sync state from SharedPreferences.
  Future<void> _loadBackgroundSyncState() async {
    if (!BackgroundSyncService.isSupported) return;
    _backgroundSyncEnabled = await BackgroundSyncService.isScheduled();
    _backgroundSyncIntervalMinutes =
        await BackgroundSyncService.getIntervalMinutes();
    notifyListeners();
  }

  /// Enable background sync with an optional custom [intervalMinutes].
  Future<void> enableBackgroundSync({int intervalMinutes = 15}) async {
    if (!BackgroundSyncService.isSupported) return;
    await BackgroundSyncService.schedulePeriodicSync(
      intervalMinutes: intervalMinutes,
    );
    _backgroundSyncEnabled = true;
    _backgroundSyncIntervalMinutes = intervalMinutes;
    _log.info('Background sync enabled — interval: $intervalMinutes min');
    notifyListeners();
  }

  /// Disable and cancel the background sync task.
  Future<void> disableBackgroundSync() async {
    if (!BackgroundSyncService.isSupported) return;
    await BackgroundSyncService.cancelSync();
    _backgroundSyncEnabled = false;
    _log.info('Background sync disabled');
    notifyListeners();
  }

  void _updateTray() {
    if (!_trayInitialized) return;
    _tray.updateStatus(
      isSyncing: _isSyncing,
      currentPairName: _currentPairName,
      lastResult: _lastResult,
      pairCount: _pairs.where((p) => p.enabled).length,
    );
  }

  // --- Pair management ---

  Future<void> _loadPairs() async {
    if (_disposed) return;
    final pairs = await _db.getAllPairs();
    if (_disposed) return;
    _pairs = pairs;
    if (_watchEnabled) _reconcileWatches();
    notifyListeners();
  }

  Future<void> addPair({
    required String name,
    required String localPath,
    required String remotePath,
    required String provider,
    ConflictPolicy conflictPolicy = ConflictPolicy.newestWins,
    SyncDirection direction = SyncDirection.twoWay,
    String includePatterns = '',
    String excludePatterns = '',
    bool usePlaceholders = false,
  }) async {
    final auth = _ref.read(authProvider);
    if (auth.currentProvider.name != provider) {
      throw StateError(
        'Connect the selected provider before creating a sync pair.',
      );
    }
    final binding = SyncSourceBinding.capture(
      localPath: localPath,
      remotePath: remotePath,
      client: auth.client,
    );
    await _db.insertPair(
      SyncPairsCompanion.insert(
        name: name,
        localPath: localPath,
        remotePath: remotePath,
        provider: provider,
        sourceBinding: Value(binding.encode()),
        conflictPolicy: Value(conflictPolicy.name),
        direction: Value(direction.name),
        includePatterns: Value(includePatterns),
        excludePatterns: Value(excludePatterns),
        usePlaceholders: Value(usePlaceholders),
      ),
    );
    await _loadPairs();
  }

  bool isPairLocallyBound(SyncPair pair) =>
      SyncSourceBinding.decode(pair.sourceBinding)?.matchesLocal(pair) ?? false;

  bool isPairBound(SyncPair pair) {
    final auth = _ref.read(authProvider);
    return auth.currentProvider.name == pair.provider &&
        (SyncSourceBinding.decode(pair.sourceBinding)
                ?.matches(pair, auth.client) ??
            false);
  }

  Future<void> rebindPair(int id, {StorageReference? reviewedRemote}) async {
    if (_disposed || _isSyncing) throw StateError('Synchronization is busy.');
    final pair = await _db.getPair(id);
    final auth = _ref.read(authProvider);
    if (reviewedRemote != null &&
        reviewedRemote != storageReferenceForClient(auth.client)) {
      throw StateError('The connected account changed during review.');
    }
    if (auth.currentProvider.name != pair.provider) {
      throw StateError(
        'Connect the ${pair.provider} account before binding this pair.',
      );
    }
    final binding = SyncSourceBinding.capture(
      localPath: pair.localPath,
      remotePath: pair.remotePath,
      client: auth.client,
    );
    await _db.rebindPair(id, binding.encode());
    await _loadPairs();
  }

  Future<void> removePair(int id) async {
    await _db.deletePair(id);
    await _loadPairs();
  }

  Future<void> togglePair(int id, bool enabled) async {
    await (_db.update(_db.syncPairs)..where((t) => t.id.equals(id))).write(
      SyncPairsCompanion(enabled: Value(enabled)),
    );
    await _loadPairs();
  }

  // --- Sync execution ---

  /// Sync all enabled pairs (respects bandwidth schedule).
  Future<SyncResult> syncAll() async {
    if (_disposed || _isSyncing) return const SyncResult();
    if (!isSyncAllowedNow) {
      _log.info(
        'Sync skipped: outside allowed schedule ($_syncStartHour:00-$_syncEndHour:00)',
      );
      return const SyncResult();
    }

    _isSyncing = true;
    notifyListeners();
    _updateTray();

    var totalResult = const SyncResult();

    try {
      final auth = _ref.read(authProvider);
      final client = auth.client;
      final enabledPairs = await _db.getEnabledPairs();

      for (final pair in enabledPairs) {
        if (_disposed) break;
        if (pair.provider != auth.currentProvider.name) continue;
        _currentPairName = pair.name;
        notifyListeners();
        _updateTray();

        try {
          final result = await _engine.syncPair(
            pair,
            client,
            isCurrent: () =>
                !_disposed && identical(_ref.read(authProvider).client, client),
          );
          totalResult = totalResult + result;
        } catch (e) {
          if (_disposed) break;
          _log.error('Error syncing "${pair.name}"', e);
          _ref
              .read(errorProvider)
              .addError('Sync failed for "${pair.name}": $e');
          totalResult =
              totalResult +
              SyncResult(errors: 1, errorMessages: ['${pair.name}: $e']);
        }
      }
    } finally {
      _lastResult = totalResult;
      await _finishSync(reload: true);
    }

    // Run auto-eviction after sync completes (fire-and-forget)
    if (!_disposed) unawaited(runAutoEviction());

    return totalResult;
  }

  /// Sync a single pair by ID.
  Future<SyncResult> syncOne(int pairId) => _syncOne(pairId);

  Future<SyncResult> _syncOne(int pairId, {SyncPair? watched}) async {
    if (_disposed || _isSyncing) return const SyncResult();

    _isSyncing = true;
    notifyListeners();

    try {
      final pair = await _db.getPair(pairId);
      if (_disposed) return const SyncResult(cancelled: true);
      if (watched != null &&
          (!_watchEnabled ||
              !pair.enabled ||
              !pair.hasSameSyncSettings(watched) ||
              !isPairBound(pair))) {
        return const SyncResult(cancelled: true);
      }
      final auth = _ref.read(authProvider);
      _currentPairName = pair.name;
      notifyListeners();

      if (auth.currentProvider.name != pair.provider) {
        throw StateError(
          'Connect to the ${pair.provider} account for this pair.',
        );
      }
      final client = auth.client;
      final result = await _engine.syncPair(
        pair,
        client,
        isCurrent: () =>
            !_disposed && identical(_ref.read(authProvider).client, client),
      );
      _lastResult = result;
      return result;
    } catch (e) {
      if (_disposed) return const SyncResult(cancelled: true);
      _log.warn('operation failed', e);
      _ref
          .read(errorProvider)
          .addError(
            'Sync failed: $e',
            cause: AuthSyncNotice(AuthSyncNoticeCode.sync, cause: e),
          );
      return _lastResult = SyncResult(
        errors: 1,
        errorMessages: [e.toString()],
        failureDetails: [
          SyncFailureDetail(location: _currentPairName ?? 'Sync', cause: e),
        ],
      );
    } finally {
      await _finishSync(reload: true);
    }
  }

  /// Compare without changing files or database state. The returned plan
  /// retains the connection that was active at the start of comparison.
  Future<SyncPlan> planOne(
    int pairId, {
    bool Function()? isCancelled,
    bool compareContents = false,
    void Function(int completed, int total, String path)? onCompareProgress,
  }) async {
    if (_disposed || _isSyncing) throw StateError('Synchronization is busy.');
    _isSyncing = true;
    notifyListeners();
    try {
      final pair = await _db.getPair(pairId);
      if (_disposed) throw StateError('Synchronization was closed.');
      final auth = _ref.read(authProvider);
      if (auth.currentProvider.name != pair.provider) {
        throw StateError(
          'Connect to the ${pair.provider} account for this pair.',
        );
      }
      final client = auth.client;
      final userId = client.userId;
      final bucket = client.bucketId;
      return await _engine.planPair(
        pair,
        client,
        isCancelled: isCancelled,
        compareContents: compareContents,
        onCompareProgress: onCompareProgress,
        isCurrent: () =>
            !_disposed &&
            identical(_ref.read(authProvider).client, client) &&
            client.userId == userId &&
            client.bucketId == bucket,
      );
    } finally {
      await _finishSync();
    }
  }

  Future<SyncResult> executeReviewedPlan(
    SyncPlan plan, {
    Map<String, SyncActionType> decisions = const {},
    bool Function()? isCancelled,
    void Function(int completed, int total, String path)? onProgress,
  }) async {
    if (_disposed || _isSyncing) throw StateError('Synchronization is busy.');
    _isSyncing = true;
    _currentPairName = plan.pair.name;
    notifyListeners();
    try {
      final result = await _engine.executePlan(
        plan,
        decisions: decisions,
        isCancelled: isCancelled,
        onProgress: onProgress,
      );
      _lastResult = result;
      return result;
    } finally {
      await _finishSync(reload: true);
    }
  }

  Future<void> _finishSync({bool reload = false}) async {
    try {
      // Reconcile disabled or replaced pairs before admitting pending work.
      if (reload) await _loadPairs();
    } finally {
      _isSyncing = false;
      _currentPairName = null;
      if (!_disposed) {
        notifyListeners();
        _updateTray();
        _watcher.resume();
      }
    }
  }

  // --- Filesystem watching ---

  void _reconcileWatches() {
    final active = <int>{};
    for (final pair in _pairs) {
      if (!pair.enabled || !isPairLocallyBound(pair)) continue;
      active.add(pair.id);
      _watcher.watchPair(pair, (id) async {
        await _syncOne(id, watched: pair);
      });
    }
    for (final id in _watcher.watchedPairIds.difference(active)) {
      _watcher.unwatchPair(id);
    }
  }

  bool _canRunWatch() {
    if (_disposed || !_watchEnabled || _isSyncing) return false;
    if (isSyncAllowedNow) return true;
    final now = _now();
    final next = DateTime(
      now.year,
      now.month,
      now.day + (now.hour >= _syncStartHour ? 1 : 0),
      _syncStartHour,
    );
    _watchResume ??= Timer(next.difference(now), _rescheduleWatch);
    return false;
  }

  void _rescheduleWatch() {
    _watchResume?.cancel();
    _watchResume = null;
    if (_watchEnabled && !_disposed) _watcher.resume();
  }

  /// Enable real-time watching on all enabled pairs' local directories.
  void enableWatch() {
    if (_disposed || _watchEnabled) return;
    _watchEnabled = true;
    _watcher.canRun = _canRunWatch;
    _reconcileWatches();
    notifyListeners();
  }

  void disableWatch() {
    _watchEnabled = false;
    _rescheduleWatch();
    _watcher.unwatchAll();
    notifyListeners();
  }

  /// Get conflicts for a pair.
  Future<List<SyncEntry>> getConflicts(int pairId) => _db.getConflicts(pairId);

  /// Resolve a conflict by choosing a side.
  Future<void> resolveConflict(
    int pairId,
    String relativePath,
    SyncActionType resolution,
  ) async {
    final status = resolution == SyncActionType.upload
        ? 'pendingUpload'
        : 'pendingDownload';
    await _db.upsertEntry(
      SyncEntriesCompanion.insert(
        pairId: pairId,
        relativePath: relativePath,
        status: Value(status),
        error: const Value(null),
      ),
    );
    notifyListeners();
  }

  // --- Offline Queue ---

  /// Enqueue an operation for later replay (when offline).
  Future<void> enqueueOfflineOp({
    required int pairId,
    required String operation,
    required String path,
    String? targetPath,
  }) async {
    await SyncOfflineService(_db).enqueue(
      pairId: pairId,
      operation: operation,
      path: path,
      targetPath: targetPath,
    );
    notifyListeners();
  }

  /// Replay each pair in enqueue order for the initially connected account.
  Future<SyncResult> replayOfflineQueue() async {
    if (_disposed || _isSyncing) return const SyncResult();

    _isSyncing = true;
    _currentPairName = 'Replaying offline queue';
    notifyListeners();
    var result = const SyncResult(isOfflineReplay: true);
    try {
      final auth = _ref.read(authProvider);
      final provider = auth.currentProvider;
      final client = auth.client;
      final account = storageReferenceForClient(client);
      bool current() =>
          !_disposed &&
          _ref.read(authProvider).currentProvider == provider &&
          identical(_ref.read(authProvider).client, client) &&
          storageReferenceForClient(client) == account;

      final offline = SyncOfflineService(
        _db,
        journal: _ref.read(transferJournalProvider),
      );
      for (final pair in await _db.getAllPairs()) {
        if (pair.provider != provider.name) continue;
        if (!current()) {
          result += const SyncResult(cancelled: true);
          break;
        }
        result += await offline.replayPair(pair, client, isCurrent: current);
        if (result.cancelled) break;
      }
      if (!_disposed) await _db.clearCompletedOffline();
    } catch (error, stack) {
      if (_disposed) return result + const SyncResult(cancelled: true);
      _log.error('Offline replay failed', error, stack);
      result += SyncResult(
        errors: 1,
        errorMessages: [error.toString()],
        failureDetails: [
          SyncFailureDetail(location: 'Offline queue', cause: error),
        ],
      );
    } finally {
      _lastResult = result;
      await _finishSync();
    }
    return result;
  }

  // --- Placeholder / Cloud-Only Files ---

  /// Toggle placeholder mode for a sync pair.
  Future<void> setPlaceholders(int pairId, bool enabled) async {
    await (_db.update(_db.syncPairs)..where((t) => t.id.equals(pairId))).write(
      SyncPairsCompanion(usePlaceholders: Value(enabled)),
    );
    await _loadPairs();
  }

  /// Hydrate (download) a single placeholder file.
  Future<String?> hydratePlaceholder(int pairId, String relativePath) async {
    try {
      final pair = await _db.getPair(pairId);
      final auth = _ref.read(authProvider);
      final client = auth.client;
      final placeholder = PlaceholderService(
        _db,
        journal: _ref.read(transferJournalProvider),
      );
      final localPath = await placeholder.hydrate(
        pairId: pairId,
        localBasePath: pair.localPath,
        relativePath: relativePath,
        client: client,
        isCurrent: () =>
            !_disposed && identical(_ref.read(authProvider).client, client),
      );
      notifyListeners();
      return localPath;
    } catch (e) {
      _log.error('Failed to hydrate placeholder: $e');
      _ref
          .read(errorProvider)
          .addError(
            'Failed to download file: $e',
            cause: AuthSyncNotice(AuthSyncNoticeCode.download, cause: e),
          );
      return null;
    }
  }

  /// Free up space: convert a synced file back to a placeholder.
  Future<void> dehydrateFile(int pairId, String relativePath) async {
    try {
      final pair = await _db.getPair(pairId);
      final remoteBase = pair.remotePath;
      final client = _ref.read(authProvider).client;
      final placeholder = PlaceholderService(
        _db,
        journal: _ref.read(transferJournalProvider),
      );
      await placeholder.dehydrate(
        pairId: pairId,
        localBasePath: pair.localPath,
        relativePath: relativePath,
        remotePath: '$remoteBase/$relativePath',
        provider: pair.provider,
        client: client,
        isCurrent: () =>
            !_disposed && identical(_ref.read(authProvider).client, client),
      );
      notifyListeners();
    } catch (e) {
      _log.error('Failed to dehydrate file: $e');
      _ref
          .read(errorProvider)
          .addError(
            'Failed to free up space: $e',
            cause: AuthSyncNotice(AuthSyncNoticeCode.freeSpace, cause: e),
          );
    }
  }

  /// Download all placeholder files for a pair.
  Future<int> hydrateAllPlaceholders(int pairId) async {
    try {
      final pair = await _db.getPair(pairId);
      final auth = _ref.read(authProvider);
      final client = auth.client;
      final placeholder = PlaceholderService(
        _db,
        journal: _ref.read(transferJournalProvider),
      );
      final count = await placeholder.hydrateAll(
        pairId: pairId,
        localBasePath: pair.localPath,
        client: client,
        isCurrent: () =>
            !_disposed && identical(_ref.read(authProvider).client, client),
      );
      notifyListeners();
      return count;
    } catch (e) {
      _log.error('Failed to hydrate all: $e');
      _ref
          .read(errorProvider)
          .addError(
            'Failed to download all files: $e',
            cause: AuthSyncNotice(AuthSyncNoticeCode.downloadAll, cause: e),
          );
      return 0;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _watchResume?.cancel();
    _watcher.dispose();
    _tray.dispose();
    _db.close();
    super.dispose();
  }
}

final syncProvider = ChangeNotifierProvider<SyncNotifier>((ref) {
  final notifier = SyncNotifier(ref);
  ref.listen(localeProvider, (_, next) => notifier.setTrayLocale(next));
  return notifier;
});
