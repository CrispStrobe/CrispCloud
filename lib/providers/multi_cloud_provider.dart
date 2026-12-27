// lib/providers/multi_cloud_provider.dart
//
// Riverpod provider wrapping MultiCloudService.
// Exposes connection management, cloud-to-cloud transfer, comparison,
// and unified search to the UI layer.

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/operation_progress.dart';
import '../services/cloud_storage_interface.dart';
import '../services/log_service.dart';
import '../services/file_operation_backend.dart';
import '../services/file_operation_service.dart';
import 'transfer_provider.dart';
import '../services/multi_cloud_service.dart';
import 'error_provider.dart';

export '../services/multi_cloud_service.dart'
    show CloudConnection, FileDiff, FileDiffKind, MultiCloudSearchResult;

class MultiCloudNotifier extends ChangeNotifier {
  static const _log = Log('MultiCloudNotifier');

  final Ref _ref;
  final MultiCloudService _service = MultiCloudService();

  bool _isComparing = false;
  bool _isSearching = false;
  bool _isTransferring = false;
  bool _disposed = false;

  List<FileDiff> _lastDiffs = [];
  List<MultiCloudSearchResult> _lastSearchResults = [];
  OperationProgress? _activeTransfer;

  MultiCloudNotifier(this._ref);

  // ---------------------------------------------------------------------------
  // State getters
  // ---------------------------------------------------------------------------

  List<CloudConnection> get connections => _service.getAllConnections();
  bool get isComparing => _isComparing;
  bool get isSearching => _isSearching;
  bool get isTransferring => _isTransferring;
  List<FileDiff> get lastDiffs => List.unmodifiable(_lastDiffs);
  List<MultiCloudSearchResult> get lastSearchResults =>
      List.unmodifiable(_lastSearchResults);
  OperationProgress? get activeTransfer => _activeTransfer;

  // ---------------------------------------------------------------------------
  // Connection management
  // ---------------------------------------------------------------------------

  void addConnection({
    required String id,
    required String label,
    required CloudProvider provider,
    required CloudStorageClient client,
  }) {
    _service.addConnection(
      id: id,
      label: label,
      provider: provider,
      client: client,
    );
    _log.info('Connection added: $id');
    notifyListeners();
  }

  CloudConnection? getConnection(String id) => _service.getConnection(id);

  Future<void> removeConnection(String id) async {
    _log.info('Removing connection: $id');
    await _service.removeConnection(id);
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Cloud-to-cloud transfer
  // ---------------------------------------------------------------------------

  /// Capture both connections and paths before listing. A disconnect or
  /// replacement invalidates the plan even if the new account has the same path.
  Future<void> transferBetweenClouds({
    required CloudConnection source,
    required String sourcePath,
    required CloudConnection target,
    required String targetPath,
    VoidCallback? onEmpty,
    void Function(Object error)? onFailure,
    DetailedFileConflictResolver Function(FileOperationPlan)? conflicts,
  }) async {
    if (_isTransferring) return;
    _isTransferring = true;
    _activeTransfer = null;
    CloudOperationBackend capture(CloudConnection connection) =>
        CloudOperationBackend(
          connection.client,
          isCurrent: () =>
              !_disposed && identical(getConnection(connection.id), connection),
        );

    void update() {
      if (!_disposed) notifyListeners();
    }

    try {
      final from = capture(source);
      final to = capture(target);
      final transfers = _ref.read(transferProvider);
      final control = FileOperationControl();
      update();
      if (!from.isCurrent || !to.isCurrent) {
        throw StateError('The original cloud connection is unavailable.');
      }
      if (!from.paths.isAbsolute(sourcePath) ||
          !to.paths.isAbsolute(targetPath)) {
        throw StateError('Choose absolute source and destination directories.');
      }
      final files = await from.list(sourcePath);
      if (!from.isCurrent || !to.isCurrent) {
        throw StateError('The original cloud connection is unavailable.');
      }
      if (files.isEmpty) {
        onEmpty?.call();
        return;
      }
      final plan = await const FileOperationService().prepare(
        files: files,
        source: from,
        destination: to,
        targetDirectory: targetPath,
        options: const FileOperationOptions(stopOnError: false),
        control: control,
      );
      if (!plan.canExecute) throw StateError(plan.errors.join('\n'));
      if (!from.isCurrent || !to.isCurrent) {
        throw StateError('The original cloud connection is unavailable.');
      }
      await transfers.runFileOperation(
        plan,
        control: control,
        resolveDetailedConflict: conflicts?.call(plan),
        onAdmitted: (operation) {
          _activeTransfer = operation;
          update();
        },
        onProgress: (_, __, ___) => update(),
        onEntryComplete: (_) => update(),
      );
      if (!_disposed) await transfers.refreshExistingPanels();
    } catch (e, st) {
      _log.error('Cloud-to-cloud transfer failed', e, st);
      if (!_disposed) {
        onFailure?.call(e);
        _ref
            .read(errorProvider)
            .addError(
              'Transfer failed: $e',
              code: PanelErrorCode.cloudTransferFailed,
              arguments: {'error': e},
            );
      }
    } finally {
      _isTransferring = false;
      update();
    }
  }

  // ---------------------------------------------------------------------------
  // Cross-provider comparison
  // ---------------------------------------------------------------------------

  Future<void> compareFiles({
    required CloudStorageClient clientA,
    required String pathA,
    required CloudStorageClient clientB,
    required String pathB,
  }) async {
    if (_isComparing) return;

    _log.info('Starting comparison');
    _isComparing = true;
    _lastDiffs = [];
    notifyListeners();

    try {
      _lastDiffs = await _service.compareFiles(
        clientA: clientA,
        pathA: pathA,
        clientB: clientB,
        pathB: pathB,
      );
    } catch (e, st) {
      _log.error('Comparison failed', e, st);
      _ref
          .read(errorProvider)
          .addError(
            'Comparison failed: $e',
            code: PanelErrorCode.cloudCompareFailed,
            arguments: {'error': e},
          );
    } finally {
      _isComparing = false;
      notifyListeners();
    }
  }

  void clearDiffs() {
    _lastDiffs = [];
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Unified search
  // ---------------------------------------------------------------------------

  Future<void> searchAcrossProviders(String query) async {
    if (_isSearching) return;

    _log.info('Unified search: "$query"');
    _isSearching = true;
    _lastSearchResults = [];
    notifyListeners();

    try {
      _lastSearchResults = await _service.searchAcrossProviders(
        query,
        _service.getAllConnections(),
      );
    } catch (e, st) {
      _log.error('Unified search failed', e, st);
      _ref
          .read(errorProvider)
          .addError(
            'Search failed: $e',
            code: PanelErrorCode.cloudSearchFailed,
            arguments: {'error': e},
          );
    } finally {
      _isSearching = false;
      notifyListeners();
    }
  }

  void clearSearchResults() {
    _lastSearchResults = [];
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Cleanup
  // ---------------------------------------------------------------------------

  @override
  void dispose() {
    _disposed = true;
    _service.dispose();
    super.dispose();
  }
}

final multiCloudProvider = ChangeNotifierProvider<MultiCloudNotifier>((ref) {
  return MultiCloudNotifier(ref);
});
