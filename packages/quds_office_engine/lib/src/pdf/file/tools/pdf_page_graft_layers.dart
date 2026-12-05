part of 'pdf_page_graft.dart';

/// Rebuilds the catalog-level OCG graph for the exact object identities used by
/// the copied page resources, XObjects, annotations, and group membership.
class _OrganizedLayers {
  _OrganizedLayers(this.file, this.groups, this.defaults, this.alternates);

  static const _maxConfigItems = 32768;
  static const _maxSourceItems = 131072;
  static const _maxCopyItems = 524288;

  final PdfFile file;
  final Set<PdfCosRef> groups;
  final _LayerConfiguration defaults;
  final List<_LayerConfiguration> alternates;

  static void checkSource(PdfFile source) {
    _read(source);
  }

  static bool isMembershipDictionary(PdfCosStore store, PdfCosDict dict) =>
      pdfCosName(store.deref(dict['Type'])) == 'OCMD' ||
      (dict['OCGs'] != null &&
          const {
            'AllOn',
            'AnyOn',
            'AnyOff',
            'AllOff',
          }.contains(pdfCosName(store.deref(dict['P']))));

  static _OrganizedLayers? _read(PdfFile file) {
    final store = file.store;
    final catalog = store.asDict(store.xref.trailer['Root']);
    final optionalContent = store.deref(catalog?['OCProperties']);
    if (optionalContent == null || optionalContent is PdfCosNull) return null;
    if (optionalContent is! PdfCosDict) {
      _invalid('expected a dictionary for OCProperties');
    }

    final declarations = _array(
      store,
      optionalContent['OCGs'],
      'OCGs',
      required: true,
    );
    final groups = <PdfCosRef>{};
    for (final item in declarations) {
      final group = store.asDict(item);
      if (item is! PdfCosRef ||
          group == null ||
          pdfCosName(store.deref(group['Type'])) != 'OCG' ||
          store.deref(group['Name']) is! PdfCosString ||
          !groups.add(item)) {
        _invalid('expected distinct indirect OCG declarations with names');
      }
    }
    final defaults = _LayerConfiguration.read(
      store,
      optionalContent['D'],
      groups,
      isDefault: true,
    );
    final configured = _array(store, optionalContent['Configs'], 'Configs');
    if (configured.length > 256) _invalid('too many layer configurations');
    var configItems = defaults.itemCount;
    final alternates = <_LayerConfiguration>[];
    for (final value in configured) {
      final config = _LayerConfiguration.read(store, value, groups);
      configItems += config.itemCount;
      if (configItems > _maxSourceItems) {
        _invalid('too many entries across the layer configurations');
      }
      alternates.add(config);
    }
    return _OrganizedLayers(file, groups, defaults, alternates);
  }

  static PdfCosDict? build(_Assembler assembler, Iterable<PdfFile> files) {
    final sources = [
      for (final file in files)
        if (_read(file) case final source? when source.groups.isNotEmpty)
          source,
    ];
    _checkReferencedGroups(assembler, {
      for (final source in sources) source.file.store: source.groups,
    });
    if (sources.isEmpty) return null;

    final combined = sources.length > 1;
    if (combined &&
        sources.any(
          (source) => source.alternates.any((config) => !config.hasViewIntent),
        )) {
      _invalid(
        'cannot combine alternate configurations with different intents',
      );
    }
    if (combined &&
        sources.map((source) => source.defaults.listMode).toSet().length > 1) {
      _invalid('cannot combine different layer list modes');
    }

    final bases = [
      for (final source in sources) (source: source, config: source.defaults),
    ];
    final baseItems = bases.fold<int>(
      0,
      (count, base) =>
          count + base.config.itemCount + base.source.groups.length,
    );
    var copyItems = baseItems;
    if (copyItems > _maxCopyItems) _invalid('the layer catalog is too large');
    final alternateConfigs = <PdfCos>[];
    for (final source in sources) {
      for (final alternate in source.alternates) {
        copyItems += baseItems + alternate.itemCount;
        if (copyItems > _maxCopyItems) {
          _invalid('the layer catalog is too large');
        }
        final placements = [
          for (final base in bases)
            base.source == source ? (source: source, config: alternate) : base,
        ];
        alternateConfigs.add(
          _writeConfiguration(assembler, placements, alternate: source),
        );
      }
    }

    return PdfCosDict({
      'OCGs': PdfCosArray([
        for (final source in sources)
          for (final group in source.groups)
            assembler._rewrite(source.file.store, group),
      ]),
      'D': _writeConfiguration(assembler, bases),
      if (alternateConfigs.isNotEmpty) 'Configs': PdfCosArray(alternateConfigs),
    });
  }

  static void _checkReferencedGroups(
    _Assembler assembler,
    Map<PdfCosStore, Set<PdfCosRef>> declarations,
  ) {
    for (final entry in assembler._ids.entries) {
      final (store, ref) = entry.key;
      final body = assembler._bodies[entry.value];
      if (body is! PdfCosDict || declarations[store]?.contains(ref) == true) {
        continue;
      }
      final type = body['Type'] is PdfCosRef
          ? store.deref(store.asDict(ref)?['Type'])
          : body['Type'];
      if (pdfCosName(type) == 'OCG') {
        _invalid('a page references an undeclared layer');
      }
    }
  }

  static PdfCosDict _writeConfiguration(
    _Assembler assembler,
    List<({_OrganizedLayers source, _LayerConfiguration config})> placements, {
    _OrganizedLayers? alternate,
  }) {
    final defaultConfig = alternate == null;
    final selected = placements.firstWhere(
      (placement) => alternate == null || placement.source == alternate,
    );
    final selections = [for (final p in placements) p.config.listMode];
    if (selections.toSet().length > 1) {
      _invalid('cannot combine an alternate with a different layer list mode');
    }
    final multiple = placements.length > 1;
    final normalize = defaultConfig || multiple;
    final on = <PdfCos>[];
    final off = <PdfCos>[];
    final order = <PdfCos>[];
    final radio = <PdfCos>[];
    final locked = <PdfCos>[];
    final usage = <PdfCos>[];
    for (final (source: source, config: config) in placements) {
      final store = source.file.store;
      PdfCos rewrite(PdfCos value) => assembler._rewrite(store, value);
      if (defaultConfig) {
        off.addAll(config.disabled(source.groups).map(rewrite));
      } else if (source == alternate) {
        on.addAll(
          (normalize ? config.enabled(source.groups) : config.on).map(rewrite),
        );
        off.addAll(
          (normalize ? config.disabled(source.groups) : config.off).map(
            rewrite,
          ),
        );
      }
      order.addAll(
        (config.order ?? source.defaults.order ?? const <PdfCos>[]).map(
          rewrite,
        ),
      );
      radio.addAll(
        (config.radio ?? source.defaults.radio ?? const <PdfCos>[]).map(
          rewrite,
        ),
      );
      locked.addAll(config.locked.map(rewrite));
      usage.addAll(config.usage.map(rewrite));
    }
    final config = selected.config;
    final store = selected.source.file.store;
    return PdfCosDict({
      if (!multiple || !defaultConfig) ...{
        if (config.name case final name?)
          'Name': assembler._rewrite(store, name),
        if (config.creator case final creator?)
          'Creator': assembler._rewrite(store, creator),
      },
      'BaseState': PdfCosName(
        defaultConfig
            ? 'ON'
            : multiple
            ? 'Unchanged'
            : config.base,
      ),
      if (on.isNotEmpty) 'ON': PdfCosArray(on),
      if (off.isNotEmpty) 'OFF': PdfCosArray(off),
      if (!defaultConfig && !multiple && config.intent != null)
        'Intent': assembler._rewrite(store, config.intent!),
      'Order': PdfCosArray(order),
      'ListMode': PdfCosName(selections.first),
      'RBGroups': PdfCosArray(radio),
      if (locked.isNotEmpty) 'Locked': PdfCosArray(locked),
      if (usage.isNotEmpty) 'AS': PdfCosArray(usage),
    });
  }

  static PdfCosDict copyAction(
    _Assembler assembler,
    PdfFile file,
    PdfCosDict action,
  ) {
    final store = file.store;
    final states = _array(store, action['State'], 'State', required: true);
    if (states.isEmpty || states.length > 4096) {
      _invalid('invalid layer action length');
    }
    final rewritten = <PdfCos>[];
    var hasOperator = false;
    var hasGroup = false;
    for (final item in states) {
      final name = pdfCosName(store.deref(item));
      if (name == 'ON' || name == 'OFF' || name == 'Toggle') {
        if (hasOperator && !hasGroup) _invalid('empty layer action group');
        rewritten.add(PdfCosName(name!));
        hasOperator = true;
        hasGroup = false;
      } else {
        if (!hasOperator ||
            item is! PdfCosRef ||
            pdfCosName(store.deref(store.asDict(item)?['Type'])) != 'OCG') {
          _invalid('layer action references an invalid group');
        }
        rewritten.add(assembler._rewrite(store, item));
        hasGroup = true;
      }
    }
    if (!hasGroup) _invalid('empty layer action group');
    final preserveRadio = store.deref(action['PreserveRB']);
    if (preserveRadio != null && preserveRadio is! PdfCosBool) {
      _invalid('invalid PreserveRB flag');
    }
    return PdfCosDict({
      'S': const PdfCosName('SetOCGState'),
      'State': PdfCosArray(rewritten),
      'PreserveRB': ?preserveRadio,
    });
  }

  static Never _invalid(String detail) =>
      throw UnsupportedError('Cannot organize PDF layers: $detail');

  static List<PdfCos> _array(
    PdfCosStore store,
    PdfCos? value,
    String name, {
    bool required = false,
  }) {
    final raw = store.deref(value);
    if (!required && (raw == null || raw is PdfCosNull)) return const [];
    if (raw is! PdfCosArray) _invalid('expected an array for $name');
    if (raw.items.length > _maxConfigItems) {
      _invalid('too many entries for $name');
    }
    return raw.items;
  }
}

class _LayerConfiguration {
  const _LayerConfiguration({
    this.name,
    this.creator,
    this.intent,
    required this.base,
    required this.on,
    required this.off,
    required this.listMode,
    this.order,
    this.radio,
    required this.locked,
    required this.usage,
    required this.hasViewIntent,
    required this.itemCount,
  });

  final PdfCosString? name;
  final PdfCosString? creator;
  final PdfCos? intent;
  final String base;
  final Set<PdfCosRef> on;
  final Set<PdfCosRef> off;
  final List<PdfCos>? order;
  final String listMode;
  final List<PdfCosArray>? radio;
  final Set<PdfCosRef> locked;
  final List<PdfCosDict> usage;
  final bool hasViewIntent;
  final int itemCount;

  Iterable<PdfCosRef> enabled(Set<PdfCosRef> groups) =>
      (base == 'ON' ? groups : on).where((group) => !off.contains(group));

  Iterable<PdfCosRef> disabled(Set<PdfCosRef> groups) =>
      base == 'OFF' ? groups.where((group) => !on.contains(group)) : off;

  static _LayerConfiguration read(
    PdfCosStore store,
    PdfCos? value,
    Set<PdfCosRef> groups, {
    bool isDefault = false,
  }) {
    final raw = store.asDict(value);
    if (raw == null) {
      _OrganizedLayers._invalid('expected a layer configuration dictionary');
    }
    var budget = _OrganizedLayers._maxConfigItems;
    List<PdfCos> list(PdfCos? value, String name, {bool required = false}) {
      final entries = _OrganizedLayers._array(
        store,
        value,
        name,
        required: required,
      );
      budget -= entries.length;
      if (budget < 0) {
        _OrganizedLayers._invalid('the layer configuration is too large');
      }
      return entries;
    }

    final base = pdfCosName(store.deref(raw['BaseState'])) ?? 'ON';
    if (!const {'ON', 'OFF', 'Unchanged'}.contains(base) ||
        (isDefault && base == 'Unchanged')) {
      _OrganizedLayers._invalid('invalid layer base state');
    }
    final listMode = pdfCosName(store.deref(raw['ListMode'])) ?? 'AllPages';
    if (listMode != 'AllPages' && listMode != 'VisiblePages') {
      _OrganizedLayers._invalid('invalid layer list mode');
    }
    final intent = store.deref(raw['Intent']);
    final intentNames = switch (intent) {
      null => const ['View'],
      PdfCosName(:final value) => [value],
      PdfCosArray(:final items) => [
        for (final item in items) pdfCosName(store.deref(item)),
      ],
      _ => const <String?>[null],
    };
    final hasViewIntent =
        intentNames.length == 1 && intentNames.single == 'View';
    if (intentNames.contains(null) || (isDefault && !hasViewIntent)) {
      _OrganizedLayers._invalid('invalid default layer intent');
    }

    Set<PdfCosRef> refs(PdfCos? value, String name) => {
      for (final item in list(value, name)) group(item, groups),
    };
    final on = refs(raw['ON'], 'ON');
    final off = refs(raw['OFF'], 'OFF');
    if (on.intersection(off).isNotEmpty) {
      _OrganizedLayers._invalid('a layer cannot be both ON and OFF');
    }
    final radio = raw['RBGroups'] == null
        ? null
        : [
            for (final group in list(raw['RBGroups'], 'RBGroups'))
              PdfCosArray(refs(group, 'radio group').toList()),
          ];
    final usage = <PdfCosDict>[];
    for (final item in list(raw['AS'], 'AS')) {
      final application = store.asDict(item);
      if (application == null) {
        _OrganizedLayers._invalid('invalid layer usage dictionary');
      }
      final event = pdfCosName(store.deref(application['Event']));
      final categories = list(
        application['Category'],
        'usage category',
        required: true,
      );
      if (!const {'View', 'Print', 'Export'}.contains(event) ||
          categories.any((value) => pdfCosName(store.deref(value)) == null)) {
        _OrganizedLayers._invalid('invalid layer usage event or category');
      }
      usage.add(
        PdfCosDict({
          'Event': PdfCosName(event!),
          'Category': PdfCosArray(categories),
          'OCGs': PdfCosArray(
            refs(application['OCGs'], 'usage groups').toList(),
          ),
        }),
      );
    }

    List<PdfCos> readOrder(PdfCos? value, int depth) {
      if (depth > 64) {
        _OrganizedLayers._invalid('layer order is nested too deeply');
      }
      final children = list(value, 'Order', required: true);
      return [
        for (final (index, item) in children.indexed)
          if (store.deref(item) is PdfCosArray)
            PdfCosArray(readOrder(item, depth + 1))
          else if (store.deref(item) case final PdfCosString label
              when depth > 0 && index == 0)
            label
          else
            group(item, groups),
      ];
    }

    final name = store.deref(raw['Name']);
    final creator = store.deref(raw['Creator']);
    return _LayerConfiguration(
      name: name is PdfCosString ? name : null,
      creator: creator is PdfCosString ? creator : null,
      intent: intent,
      base: base,
      on: on,
      off: off,
      order: raw['Order'] == null ? null : readOrder(raw['Order'], 0),
      listMode: listMode,
      radio: radio,
      locked: refs(raw['Locked'], 'Locked'),
      usage: usage,
      hasViewIntent: hasViewIntent,
      itemCount: _OrganizedLayers._maxConfigItems - budget,
    );
  }

  static PdfCosRef group(PdfCos raw, Set<PdfCosRef> groups) {
    if (raw is! PdfCosRef || !groups.contains(raw)) {
      _OrganizedLayers._invalid(
        'a configuration references an undeclared layer',
      );
    }
    return raw;
  }
}
