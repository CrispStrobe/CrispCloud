part of 'pdf_file.dart';

typedef _SourceLayer = ({
  String name,
  PdfCosRef? reference,
  PdfCosDict dictionary,
  Set<String> intents,
});

class _LayerCatalog {
  _LayerCatalog(this.store, this.groups, this.definitions)
    : options = List.unmodifiable([
        for (final definition in definitions)
          PdfLayerConfiguration(
            name: pdfCosText(store.deref(definition?['Name'])) ?? '',
            creator: pdfCosText(store.deref(definition?['Creator'])) ?? '',
          ),
      ]),
      _refs = {for (final group in groups) ?group.reference};

  final PdfCosStore store;
  final List<_SourceLayer> groups;
  final List<PdfCosDict?> definitions;
  final List<PdfLayerConfiguration> options;
  final Set<PdfCosRef> _refs;
  final _orders = <int, List<PdfLayerOrderEntry>>{};
  final _usage = <(int, String), Map<int, bool>>{};

  static _LayerCatalog read(PdfCosStore store, PdfCosDict catalog) {
    final properties = store.asDict(catalog['OCProperties']);
    final groups = <_SourceLayer>[];
    final seen = <int>{};
    for (final item in _layerItems(store, properties?['OCGs']).take(8192)) {
      final dict = store.asDict(item);
      if (dict == null) continue;
      final type = pdfCosName(store.deref(dict['Type']));
      if (type != null && type != 'OCG') continue;
      final ref = item is PdfCosRef ? item : null;
      if (ref != null && !seen.add(ref.id)) continue;
      groups.add((
        name: pdfCosText(store.deref(dict['Name'])) ?? 'Layer',
        reference: ref,
        dictionary: dict,
        intents: _layerIntents(store, dict['Intent']),
      ));
    }
    if (groups.isEmpty) return _LayerCatalog(store, groups, []);
    final defaults = store.asDict(properties?['D']);
    final configurations = <PdfCosDict?>[defaults];
    final added = <PdfCosDict>{?defaults};
    for (final entry in _layerItems(store, properties?['Configs']).take(128)) {
      final config = store.asDict(entry);
      if (config != null && added.add(config)) configurations.add(config);
    }
    return _LayerCatalog(store, groups, configurations);
  }

  List<PdfLayer> activate(int index, {List<PdfLayer> previous = const []}) {
    if (definitions.isEmpty) return [];
    final config = definitions[index];
    final base = pdfCosName(store.deref(config?['BaseState']));
    final before = {
      if (base == 'Unchanged')
        for (final layer in previous) ?layer.objectId: layer.visible,
    };
    final on = _ids(config?['ON']);
    final off = _ids(config?['OFF']);
    final locked = _ids(config?['Locked']);
    final intents = _layerIntents(store, config?['Intent']);
    final radio = <int, Set<int>>{};
    final radioGroups = _layerItems(
      store,
      config?['RBGroups'] ?? definitions.first?['RBGroups'],
    );
    var memberships = 0;
    for (final (index, group) in radioGroups.take(8192).indexed) {
      final members = _ids(group);
      memberships += members.length;
      if (memberships > 65536) break;
      for (final id in members) {
        (radio[id] ??= {}).add(index);
      }
    }
    final viewStates = usage(index, 'View');
    return [
      for (final group in groups)
        PdfLayer(
          name: group.name,
          visible:
              viewStates[group.reference?.id] ??
              (!off.contains(group.reference?.id) &&
                  (on.contains(group.reference?.id) ||
                      (before[group.reference?.id] ?? base != 'OFF'))),
          objectId: group.reference?.id,
          locked: locked.contains(group.reference?.id),
          radioGroups: Set.unmodifiable(
            radio[group.reference?.id] ?? const <int>{},
          ),
          matchesIntent:
              group.intents.isNotEmpty &&
              intents.isNotEmpty &&
              (intents.contains('All') ||
                  group.intents.contains('All') ||
                  group.intents.any(intents.contains)),
        ),
    ];
  }

  Set<int> _ids(PdfCos? value) => {
    for (final item in _layerItems(store, value).take(8192))
      if (item is PdfCosRef && _refs.contains(item)) item.id,
  };

  Map<int, bool> usage(int index, String event) =>
      _usage.putIfAbsent((index, event), () => _readUsage(index, event));

  Map<int, bool> _readUsage(int index, String event) {
    if (definitions.isEmpty) return const {};
    final result = <int, bool>{};
    final config = definitions[index];
    final applications = _layerItems(store, config?['AS']);
    if (applications.isEmpty) return const {};
    final byId = {
      for (final group in groups)
        if (group.reference case final ref?) ref.id: group.dictionary,
    };
    for (final item in applications.take(1024)) {
      final application = store.asDict(item);
      if (pdfCosName(store.deref(application?['Event'])) != event) continue;
      final categories = _layerItems(store, application?['Category']);
      // The print path has always applied PrintState in combined rules.
      // View rules need a complete static category list to be evaluated here.
      if ((event == 'View' && categories.length != 1) ||
          !categories.any(
            (category) => pdfCosName(store.deref(category)) == event,
          )) {
        continue;
      }
      final configured = application?['OCGs'];
      final affected = configured == null ? byId.keys : _ids(configured);
      for (final id in affected) {
        final usage = store.asDict(byId[id]?['Usage']);
        final rule = store.asDict(usage?[event]);
        final state = pdfCosName(store.deref(rule?['${event}State']));
        if (state == 'ON' || state == 'OFF') {
          result[id] = (result[id] ?? true) && state == 'ON';
        }
      }
    }
    return result;
  }

  List<PdfLayerOrderEntry> order(int index) => _orders.putIfAbsent(index, () {
    if (definitions.isEmpty) return const [];
    final authored =
        definitions[index]?['Order'] ?? definitions.first?['Order'];
    final root = store.asArray(authored);
    if (root == null) {
      // Keep layer controls available for older files without a panel order.
      return List.unmodifiable([
        for (final group in groups)
          PdfLayerOrderEntry(objectId: group.reference?.id, label: group.name),
      ]);
    }
    final seenGroups = <PdfCosRef>{};
    final activeArrays = <PdfCosArray>{};
    var remaining = 8192;
    List<PdfLayerOrderEntry> walk(
      PdfCosArray array,
      int depth, {
      int start = 0,
    }) {
      if (depth >= 32 || !activeArrays.add(array)) return const [];
      final nodes = <PdfLayerOrderEntry>[];
      for (var i = start; i < array.items.length && remaining > 0; i++) {
        remaining--;
        final item = array.items[i];
        if (item is PdfCosRef && _refs.contains(item)) {
          final isFirst = seenGroups.add(item);
          final next = i + 1 < array.items.length
              ? store.asArray(array.items[i + 1])
              : null;
          List<PdfLayerOrderEntry> children = const [];
          if (next != null &&
              (next.items.isEmpty ||
                  pdfCosText(store.deref(next.items.first)) == null)) {
            i++;
            children = walk(next, depth + 1);
          }
          if (isFirst) {
            nodes.add(
              PdfLayerOrderEntry(
                objectId: item.id,
                children: List.unmodifiable(children),
              ),
            );
          } else {
            nodes.addAll(children);
          }
        } else if (store.asArray(item) case final nested?) {
          final label = pdfCosText(store.deref(nested.items.firstOrNull));
          final children = walk(
            nested,
            depth + 1,
            start: label == null ? 0 : 1,
          );
          if (label != null && label.trim().isNotEmpty && children.isNotEmpty) {
            nodes.add(
              PdfLayerOrderEntry(
                label: label,
                children: List.unmodifiable(children),
              ),
            );
          } else {
            nodes.addAll(children);
          }
        }
      }
      activeArrays.remove(array);
      return nodes;
    }

    return List.unmodifiable(walk(root, 0));
  });
}

List<PdfCos> _layerItems(PdfCosStore store, PdfCos? value) =>
    store.asArray(value)?.items ?? const [];

Set<String> _layerIntents(PdfCosStore store, PdfCos? value) {
  final resolved = store.deref(value);
  if (resolved is PdfCosName) return {resolved.value};
  if (resolved is PdfCosArray) {
    return {
      for (final item in resolved.items.take(64))
        ?pdfCosName(store.deref(item)),
    };
  }
  return const {'View'};
}
