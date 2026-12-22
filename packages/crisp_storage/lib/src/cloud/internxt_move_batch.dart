import 'package:path/path.dart' as p;

/// A provider listing row or a caller's captured selection. CLI selections may
/// omit the UUID and size until the fresh source snapshot is loaded.
class InternxtMoveItem {
  const InternxtMoveItem(
    this.name, {
    this.uuid,
    this.size,
    this.modified,
    this.folder = false,
  });

  final String name;
  final String? uuid;
  final int? size;
  final DateTime? modified;
  final bool folder;
}

enum InternxtMoveState { moved, unconfirmed, notStarted }

enum InternxtMovePhase { preflight, moves, verification }

typedef InternxtMoveResult = ({
  InternxtMoveItem item,
  InternxtMoveState state,
  Object? error,
});

typedef InternxtUuidMove = Future<void> Function(String source, String target);
typedef InternxtFolderRead =
    Future<List<InternxtMoveItem>> Function(String uuid);
typedef InternxtBatchTransport = ({
  InternxtFolderRead listFolder,
  InternxtUuidMove moveOnce,
  void Function() close,
});

/// A bounded, short-lived cache owned by a single authenticated Drive session.
/// Only complete provider listings can seed the snapshots used by a move.
class InternxtMoveDirectoryCache {
  InternxtMoveDirectoryCache({DateTime Function()? now})
    : _now = now ?? DateTime.now;

  static const _listingTtl = Duration(seconds: 2);
  static const _pathTtl = Duration(seconds: 15);
  static const _capacity = 16;
  final DateTime Function() _now;
  final _folders = <String, (List<InternxtMoveItem>, DateTime)>{};
  final _paths = <String, (String, DateTime)>{};
  int _revision = 0;
  int _writers = 0;
  int get revision => _revision;
  bool get changing => _writers > 0;

  bool _fresh(DateTime at, Duration ttl) {
    final age = _now().difference(at);
    return !age.isNegative && age < ttl;
  }

  List<InternxtMoveItem>? listing(String uuid) {
    final entry = _folders[uuid];
    return !changing && entry != null && _fresh(entry.$2, _listingTtl)
        ? entry.$1
        : null;
  }

  String? folderUuid(String path) {
    final entry = _paths[path];
    return !changing && entry != null && _fresh(entry.$2, _pathTtl)
        ? entry.$1
        : null;
  }

  void rememberListing(
    String uuid,
    List<InternxtMoveItem> listing,
    int revision,
  ) {
    if (changing || _revision != revision || listing.length > 4096) return;
    _folders.remove(uuid);
    if (_folders.length >= _capacity) _folders.remove(_folders.keys.first);
    _folders[uuid] = (List.unmodifiable(listing), _now());
  }

  void rememberPath(
    String path,
    String uuid,
    int revision, {
    DateTime? observedAt,
  }) {
    if (changing || _revision != revision || uuid.isEmpty) return;
    final observed = observedAt ?? _now();
    if (!_fresh(observed, _pathTtl)) return;
    _paths.remove(path);
    if (_paths.length >= _capacity) _paths.remove(_paths.keys.first);
    _paths[path] = (uuid, observed);
  }

  void rememberChildFolders(
    String parent,
    Iterable<InternxtMoveItem> listing,
    int revision,
    DateTime observedAt,
  ) {
    if (changing || _revision != revision || !_fresh(observedAt, _pathTtl))
      return;
    final names = <String, List<InternxtMoveItem>>{};
    for (final item in listing) {
      names.putIfAbsent(item.name.toLowerCase(), () => []).add(item);
    }
    _paths.removeWhere(
      (path, _) => path != parent && p.posix.dirname(path) == parent,
    );
    for (final matching in names.values) {
      if (matching.length != 1) continue;
      final item = matching.single;
      if (item.folder &&
          item.uuid != null &&
          item.name.isNotEmpty &&
          p.posix.basename(item.name) == item.name &&
          !item.name.contains(r'\') &&
          item.name != '.' &&
          item.name != '..') {
        rememberPath(
          p.posix.join(parent, item.name),
          item.uuid!,
          revision,
          observedAt: observedAt,
        );
      }
    }
  }

  void invalidate([Iterable<String>? folders]) =>
      _invalidate(folders, preservePaths: false);

  void _invalidate(Iterable<String>? folders, {required bool preservePaths}) {
    _revision++;
    if (folders == null) {
      _folders.clear();
      _paths.clear();
    } else {
      final affected = folders.toSet();
      _folders.removeWhere((uuid, _) => affected.contains(uuid));
      if (!preservePaths)
        _paths.removeWhere((_, entry) => affected.contains(entry.$1));
    }
  }

  void _startMutation([Iterable<String>? folders]) {
    _writers++;
    _invalidate(folders, preservePaths: folders != null);
  }

  void _finishMutation([Iterable<String>? folders]) {
    _writers--;
    _invalidate(folders, preservePaths: folders != null);
  }

  Future<T> withMutation<T>(Future<T> Function() action) async {
    _startMutation();
    try {
      return await action();
    } finally {
      _finishMutation();
    }
  }
}

/// File moves between two existing folders in one captured Internxt session.
class InternxtMoveBatch {
  const InternxtMoveBatch({
    this.resolveFolder,
    required this.listFolder,
    required this.moveOnce,
    this.rootUuid,
    this.cache,
    this.checkCurrent,
    this.openTransport,
  });

  final Future<String?> Function(String path)? resolveFolder;
  final InternxtFolderRead listFolder;
  final InternxtUuidMove moveOnce;
  final String? rootUuid;
  final InternxtMoveDirectoryCache? cache;
  final void Function()? checkCurrent;
  final InternxtBatchTransport Function()? openTransport;

  InternxtMoveBatch guarded(void Function() check) => InternxtMoveBatch(
    resolveFolder: resolveFolder,
    listFolder: listFolder,
    moveOnce: moveOnce,
    rootUuid: rootUuid,
    cache: cache,
    openTransport: openTransport,
    checkCurrent: () {
      checkCurrent?.call();
      check();
    },
  );

  /// A null result means the preflight found a conflict or changed source,
  /// before any request was sent. The caller can use its normal conflict UI.
  Future<List<InternxtMoveResult>?> run(
    String sourceDirectory,
    String targetDirectory,
    List<InternxtMoveItem> selection, {
    bool stopOnError = true,
    Future<bool> Function(InternxtMoveItem item)? beforeMove,
    Future<bool> Function(List<InternxtMoveItem> items)? beforeMoves,
    Map<String, (String, DateTime)> folderHints = const {},
    void Function(InternxtMovePhase phase, Duration elapsed)? onPhase,
    int? concurrency,
  }) async {
    if (selection.isEmpty) return const [];
    if (beforeMove != null && beforeMoves != null) {
      throw ArgumentError('Choose one Internxt move admission callback.');
    }
    final limit = concurrency ?? (selection.length >= 32 ? 8 : 4);
    RangeError.checkValueInInterval(limit, 1, 8, 'concurrency');
    checkCurrent?.call();
    final transport = openTransport?.call();
    try {
      return await _run(
        sourceDirectory,
        targetDirectory,
        selection,
        transport?.listFolder ?? listFolder,
        transport?.moveOnce ?? moveOnce,
        stopOnError: stopOnError,
        beforeMove: beforeMove,
        beforeMoves: beforeMoves,
        folderHints: folderHints,
        onPhase: onPhase,
        concurrency: limit,
      );
    } finally {
      transport?.close();
    }
  }

  Future<List<InternxtMoveResult>?> _run(
    String sourceDirectory,
    String targetDirectory,
    List<InternxtMoveItem> selection,
    InternxtFolderRead listFolder,
    InternxtUuidMove send, {
    required bool stopOnError,
    required Future<bool> Function(InternxtMoveItem item)? beforeMove,
    required Future<bool> Function(List<InternxtMoveItem> items)? beforeMoves,
    required Map<String, (String, DateTime)> folderHints,
    required void Function(InternxtMovePhase, Duration)? onPhase,
    required int concurrency,
  }) async {
    final clock = onPhase == null ? null : (Stopwatch()..start());
    void finishPhase(InternxtMovePhase phase) {
      if (clock == null) return;
      final elapsed = clock.elapsed;
      clock.reset();
      onPhase!(phase, elapsed);
    }

    final directoryCache = cache ?? InternxtMoveDirectoryCache();
    if (directoryCache.changing) return null;
    final revision = directoryCache.revision;
    for (final MapEntry(key: path, value: (uuid, observedAt))
        in folderHints.entries) {
      directoryCache.rememberPath(path, uuid, revision, observedAt: observedAt);
    }
    final reads = <String, Future<(List<InternxtMoveItem>, DateTime)>>{};
    Future<(List<InternxtMoveItem>, DateTime)> read(String uuid) =>
        reads.putIfAbsent(uuid, () async {
          final cached = directoryCache.listing(uuid);
          if (cached != null)
            return (cached, directoryCache._folders[uuid]!.$2);
          final listing = await listFolder(uuid);
          directoryCache.rememberListing(uuid, listing, revision);
          return (listing, directoryCache._now());
        });
    Future<String?> resolve(String path) async {
      final known = directoryCache.folderUuid(path);
      if (known != null) return known;
      final root = rootUuid;
      if (root == null) return resolveFolder?.call(path);
      var parent = root;
      var prefix = '/';
      for (final component
          in path.split('/').where((part) => part.isNotEmpty)) {
        prefix = p.posix.join(prefix, component);
        final known = directoryCache.folderUuid(prefix);
        if (known != null) {
          parent = known;
          continue;
        }
        final (listing, observedAt) = await read(parent);
        final found = listing
            .where((item) => item.name.toLowerCase() == component.toLowerCase())
            .toList();
        if (found.length != 1 ||
            !found.single.folder ||
            found.single.name != component ||
            found.single.uuid == null ||
            found.single.uuid!.isEmpty)
          return null;
        parent = found.single.uuid!;
        directoryCache.rememberPath(
          prefix,
          parent,
          revision,
          observedAt: observedAt,
        );
      }
      return parent;
    }

    Future<(String, List<InternxtMoveItem>)?> resolveAndRead(
      String path,
    ) async {
      final uuid = await resolve(path);
      if (uuid == null) return null;
      final (items, _) = await read(uuid);
      return (uuid, items);
    }

    final initial = await Future.wait([
      resolveAndRead(sourceDirectory),
      resolveAndRead(targetDirectory),
    ]);
    final from = initial.first;
    final to = initial.last;
    if (from == null || to == null || from.$1 == to.$1) return null;
    final (source, sourceItems) = from;
    final (target, targetItems) = to;
    checkCurrent?.call();
    if (directoryCache.revision != revision) return null;
    final sourceByName = <String, List<InternxtMoveItem>>{};
    for (final item in sourceItems) {
      sourceByName.putIfAbsent(item.name.toLowerCase(), () => []).add(item);
    }
    final occupied = targetItems.map((item) => item.name.toLowerCase()).toSet();
    final selectedIds = <String>{};
    final candidates = <InternxtMoveItem>[];
    for (final item in selection) {
      final name = item.name.toLowerCase();
      final matches = sourceByName[name];
      if (item.folder ||
          p.posix.basename(item.name) != item.name ||
          item.name == '.' ||
          item.name == '..' ||
          item.name.contains(r'\') ||
          matches == null ||
          matches.length != 1 ||
          !occupied.add(name)) {
        return null;
      }
      final current = matches.single;
      final id = current.uuid;
      if (current.folder ||
          current.name != item.name ||
          id == null ||
          id.isEmpty ||
          !selectedIds.add(id) ||
          (item.uuid != null && item.uuid != id) ||
          (item.size != null && item.size != current.size) ||
          (item.modified != null &&
              (current.modified == null ||
                  !item.modified!.isAtSameMomentAs(current.modified!)))) {
        return null;
      }
      candidates.add(current);
    }

    finishPhase(InternxtMovePhase.preflight);
    // Admission stays ordered so the caller can journal each item before it
    // is sent.
    final attempted = <InternxtMoveItem, Object?>{};
    final running = <Future<void>>{};
    final affected = [source, target];
    var activeRevision = revision;
    Object? admissionError;
    var stopped = false;
    var started = false;
    try {
      var index = 0;
      while (index < candidates.length) {
        if (stopped) break;
        if (running.length == concurrency) await Future.any(running.toList());
        if (stopped) break;
        final available = beforeMoves == null
            ? 1
            : concurrency - running.length;
        final end = (index + available).clamp(0, candidates.length);
        try {
          final admitted = beforeMoves != null
              ? await beforeMoves(candidates.sublist(index, end))
              : beforeMove == null || await beforeMove(candidates[index]);
          if (!admitted) {
            stopped = true;
            break;
          }
          checkCurrent?.call();
          if (directoryCache.revision != activeRevision) {
            throw StateError(
              'Internxt folder metadata changed during the move.',
            );
          }
        } catch (error) {
          admissionError = error;
          break;
        }
        if (stopped) break;
        if (!started) {
          directoryCache._startMutation(affected);
          activeRevision = directoryCache.revision;
          started = true;
        }
        while (index < end && !stopped) {
          final item = candidates[index++];
          late final Future<void> request;
          request = Future<void>.sync(() async {
            try {
              await send(item.uuid!, target);
              attempted[item] = null;
            } catch (error) {
              attempted[item] = error;
              if (stopOnError) stopped = true;
            }
          }).whenComplete(() => running.remove(request));
          running.add(request);
        }
      }
      await Future.wait(running.toList());
    } finally {
      if (started) directoryCache._finishMutation(affected);
    }

    finishPhase(InternxtMovePhase.moves);
    final confirmed = <String>{};
    Object? verificationError;
    if (attempted.isNotEmpty) {
      final verificationRevision = directoryCache.revision;
      // Internxt listings can lag a successful mutation. Read both by UUID.
      // Polling is read-only and never replays a move.
      for (final delay in const [
        Duration.zero,
        Duration(milliseconds: 250),
        Duration(seconds: 1),
      ]) {
        if (delay != Duration.zero) await Future<void>.delayed(delay);
        try {
          checkCurrent?.call();
          final current = await Future.wait([
            listFolder(source),
            listFolder(target),
          ]);
          checkCurrent?.call();
          final stillInSource = current.first.map((item) => item.uuid).toSet();
          final atDestination = {
            for (final item in current.last) item.uuid: item,
          };
          final destinationNames = <String, int>{};
          for (final item in current.last) {
            destinationNames.update(
              item.name.toLowerCase(),
              (count) => count + 1,
              ifAbsent: () => 1,
            );
          }
          confirmed
            ..clear()
            ..addAll(
              attempted.keys
                  .where((item) {
                    final actual = atDestination[item.uuid];
                    return !stillInSource.contains(item.uuid) &&
                        actual != null &&
                        !actual.folder &&
                        actual.name == item.name &&
                        destinationNames[item.name.toLowerCase()] == 1;
                  })
                  .map((item) => item.uuid!),
            );
          if (confirmed.length == attempted.length) {
            directoryCache.rememberListing(
              source,
              current.first,
              verificationRevision,
            );
            directoryCache.rememberListing(
              target,
              current.last,
              verificationRevision,
            );
            break;
          }
        } catch (error) {
          verificationError = error;
          break;
        }
      }
      if (confirmed.length != attempted.length)
        directoryCache.invalidate(affected);
    }
    finishPhase(InternxtMovePhase.verification);
    return [
      for (final item in candidates)
        (
          item: item,
          state: confirmed.contains(item.uuid)
              ? InternxtMoveState.moved
              : attempted.containsKey(item)
              ? InternxtMoveState.unconfirmed
              : InternxtMoveState.notStarted,
          error: attempted.containsKey(item)
              ? attempted[item] ?? verificationError
              : admissionError,
        ),
    ];
  }
}
