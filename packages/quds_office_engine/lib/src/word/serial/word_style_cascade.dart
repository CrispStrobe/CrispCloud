part of 'word_deserializer.dart';

typedef _RunStyleProjection = ({
  WmlRunProps properties,
  bool hasColor,
  bool hasUnderline,
  bool hasBaseline,
});

typedef _ParagraphStyleProjection = ({
  String paragraphXml,
  WmlRunProps? marker,
  bool hasSpacingAfter,
  bool hasLineSpacing,
});

/// Resolve only declared properties, from defaults through table/paragraph/
/// character styles to direct formatting. Missing values never reset a parent.
class _StyleCascade {
  _StyleCascade(this.reader, this.document);
  final WordDeserializer reader;
  final WmlDocument document;
  final Map<String, XmlElement> styles = {};
  final Map<String, String> colors = {};
  final Map<String, String> fonts = {};
  XmlElement? defaults;
  String? defaultParagraph;
  bool _missingStyles = false;

  // Reuse effective run formatting within one document cascade. Table
  // formatting can depend on cell coordinates and uses the normal path.
  final _runStyles = <(String?, String?, String), _RunStyleProjection>{};
  final _paragraphStyles =
      <
        (String?, String),
        ({_ParagraphStyleProjection projection, WmlParagraphProps? properties})
      >{};
  final _styleChains = <String, List<XmlElement>>{};

  bool _load({bool includeTheme = true}) {
    final package = document.package;
    if (package == null) return false;
    final office = package.packageRelationships.firstByType(
      RelationshipTypes.officeDocument,
    );
    final uri = office == null
        ? '/word/document.xml'
        : package.packageRelationships.resolve(office);
    final rels = package.relationshipsFor(uri);
    final rel = rels.firstByType(RelationshipTypes.styles);
    final part = package.getPart(
      rel == null ? '/word/styles.xml' : rels.resolve(rel),
    );
    _loadStyleTree(
      part == null ? null : XmlDocument.parse(part.readText()).root,
    );
    if (includeTheme) _loadTheme(package, rels);
    return true;
  }

  void _loadStyleTree(XmlElement? root) {
    defaults = _wordChild(root, 'docDefaults');
    // Resolve native style identities by namespace, independently of prefix.
    // Foreign lookalikes stay in the stored styles XML without entering the
    // effective cascade. All three enabled ST_OnOff spellings are equivalent.
    // An omitted native type has the WordprocessingML default, paragraph.
    for (final style
        in root?.childElements.where((element) => _word(element, 'style')) ??
            <XmlElement>[]) {
      final id = style.getAttribute(
        'styleId',
        namespaceUri: OfficeNamespaces.w,
      );
      if (id == null) continue;
      styles[id] = style;
      final type =
          style.getAttribute('type', namespaceUri: OfficeNamespaces.w) ??
          'paragraph';
      if (type == 'paragraph' &&
          const {'1', 'true', 'on'}.contains(
            style.getAttribute('default', namespaceUri: OfficeNamespaces.w),
          )) {
        defaultParagraph = id;
      }
    }
    _missingStyles = styles.isEmpty && defaults == null;
  }

  void _loadTheme(OpcPackage package, RelationshipCollection rels) {
    final themeRel = rels.firstByType(RelationshipTypes.theme);
    final theme = package.getPart(
      themeRel == null ? '/word/theme/theme1.xml' : rels.resolve(themeRel),
    );
    if (theme != null) {
      final t = XmlDocument.parse(theme.readText()).root!;
      final elements = t.firstChild('themeElements');
      for (final color
          in elements?.firstChild('clrScheme')?.childElements ??
              <XmlElement>[]) {
        final value = color.childElements.firstOrNull;
        if (value != null) {
          colors[color.localName] = value.getAttribute('val') == 'windowText'
              ? '000000'
              : value.getAttribute('lastClr') ??
                    value.getAttribute('val') ??
                    '000000';
        }
      }
      _loadColorMapping(package, rels);
      for (final group
          in elements?.firstChild('fontScheme')?.childElements ??
              <XmlElement>[]) {
        final prefix = group.localName == 'majorFont' ? 'major' : 'minor';
        for (final script in group.childElements) {
          final typeface = script.getAttribute('typeface');
          if (typeface == null || typeface.isEmpty) continue;
          if (script.localName == 'latin') {
            fonts['${prefix}Ascii'] = typeface;
            fonts['${prefix}HAnsi'] = typeface;
          }
          if (script.localName == 'cs') fonts['${prefix}Bidi'] = typeface;
          if (script.localName == 'ea') fonts['${prefix}EastAsia'] = typeface;
        }
      }
    }
  }

  void _loadColorMapping(OpcPackage package, RelationshipCollection rels) {
    const nativeNames = {
      'dark1': 'dk1',
      'dark2': 'dk2',
      'light1': 'lt1',
      'light2': 'lt2',
      'hyperlink': 'hlink',
      'followedHyperlink': 'folHlink',
    };
    const roles = {
      'text1': ('t1', 'dark1'),
      'text2': ('t2', 'dark2'),
      'background1': ('bg1', 'light1'),
      'background2': ('bg2', 'light2'),
      'hyperlink': ('hyperlink', 'hyperlink'),
      'followedHyperlink': ('followedHyperlink', 'followedHyperlink'),
    };
    final settingsRel = rels.firstByType(RelationshipTypes.settings);
    final settings = package.getPart(
      settingsRel == null ? '/word/settings.xml' : rels.resolve(settingsRel),
    );
    final mapping = settings == null
        ? null
        : _wordChild(
            XmlDocument.parse(settings.readText()).root,
            'clrSchemeMapping',
          );
    final palette = Map<String, String>.of(colors);
    for (final (role, (attribute, fallback)) in [
      for (final entry in roles.entries) (entry.key, entry.value),
      for (var index = 1; index <= 6; index++)
        ('accent$index', ('accent$index', 'accent$index')),
    ]) {
      final key =
          mapping?.getAttribute(attribute, namespaceUri: OfficeNamespaces.w) ??
          fallback;
      final color =
          palette[nativeNames[key] ?? key] ??
          palette[nativeNames[fallback] ?? fallback] ??
          (role.startsWith('text')
              ? '000000'
              : role.startsWith('background')
              ? 'FFFFFF'
              : null);
      if (color != null) colors[role] = color;
    }
    for (final entry in nativeNames.entries) {
      if (entry.key == 'hyperlink' || entry.key == 'followedHyperlink') {
        continue;
      }
      if (palette[entry.value] case final color?) colors[entry.key] = color;
    }
  }

  void _applyLoadedStyles() {
    for (final section in document.sections) {
      walk(section.blocks);
      for (final story in [
        section.header,
        section.footer,
        section.firstHeader,
        section.firstFooter,
        section.evenHeader,
        section.evenFooter,
      ]) {
        walk(story);
      }
      for (final part in section.preservedStories.values) {
        if (part.headerAnchor case final anchor?) {
          paragraph(anchor, const []);
        }
      }
    }
    for (final note in [...document.footnotes, ...document.endnotes]) {
      walk(note.blocks);
    }
    for (final comment in document.comments) {
      walk(comment.paragraphs);
    }
  }

  static bool _word(XmlElement element, String name) =>
      element.localName == name &&
      (element.namespaceUri == OfficeNamespaces.w ||
          (element.namespaceUri.isEmpty && element.prefix == 'w'));

  static XmlElement? _wordChild(XmlElement? parent, String name) =>
      parent?.childElements.where((child) => _word(child, name)).firstOrNull;

  static String? _tabAttribute(XmlElement element, String name) => element
      .attributes
      .where(
        (a) =>
            a.localName == name &&
            (a.namespaceUri == OfficeNamespaces.w ||
                (a.namespaceUri.isEmpty && a.prefix == 'w')),
      )
      .firstOrNull
      ?.value;

  /// Native tab layers are cumulative by position, unlike most pPr children.
  /// Keep clear and bar records here: the projection consumes them, while a
  /// subsequent custom-tab edit must also know about non-positioning bars.
  static void _mergeTabs(XmlElement target, XmlElement incoming) {
    target.setAttribute('w', OfficeNamespaces.w, prefix: 'xmlns');
    for (final child in incoming.childElements) {
      if (!_word(child, 'tab')) continue;
      final raw = _tabAttribute(child, 'pos');
      final position = WordDeserializer._measureTwips(raw ?? '0');
      target.children.removeWhere(
        (old) =>
            old is XmlElement &&
            _word(old, 'tab') &&
            WordDeserializer._measureTwips(_tabAttribute(old, 'pos') ?? '0') ==
                position,
      );
      // This node is only the effective projection, never sparse source.
      // Normalize native prefixes so an inherited declaration on the source
      // pPr cannot become an unbound alias when its child is copied here.
      final effective = XmlElement(
        localName: 'tab',
        prefix: 'w',
        namespaceUri: OfficeNamespaces.w,
      );
      for (final name in ['pos', 'val', 'leader']) {
        final value = _tabAttribute(child, name);
        if (value != null) {
          effective.setAttribute(
            name,
            value,
            prefix: 'w',
            namespaceUri: OfficeNamespaces.w,
          );
        }
      }
      target.addChild(effective);
    }
  }

  List<XmlElement> _tabContainers(XmlElement properties) => properties
      .childElements
      .where((child) => _word(child, 'tabs'))
      .toList(growable: false);

  void _checkTabSource(XmlElement properties) {
    if (!_word(properties, 'pPr')) {
      throw UnsupportedError(
        'Tab operations require an unambiguous native paragraph-properties namespace.',
      );
    }
    bool containsTabs(XmlElement node) =>
        _word(node, 'tabs') ||
        _word(node, 'tab') ||
        node.childElements.any(containsTabs);
    void checkAlternatives(XmlElement node) {
      if (node.localName == 'AlternateContent' &&
          node.namespaceUri ==
              'http://schemas.openxmlformats.org/markup-compatibility/2006' &&
          containsTabs(node)) {
        throw UnsupportedError(
          'Tab operations do not edit tabs inside markup-compatibility alternatives.',
        );
      }
      for (final child in node.childElements) {
        checkAlternatives(child);
      }
    }

    checkAlternatives(properties);
    final containers = _tabContainers(properties);
    if (containers.length > 1) {
      throw UnsupportedError(
        'Tab operations require at most one direct native tabs element per formatting layer.',
      );
    }
    final positions = <int>{};
    for (final container in containers) {
      for (final tab in container.childElements.where(
        (child) => _word(child, 'tab'),
      )) {
        final raw = _tabAttribute(tab, 'pos') ?? '';
        final position = RegExp(r'^[+-]?[0-9]+$').hasMatch(raw)
            ? int.tryParse(raw)
            : null;
        if (position == null ||
            position < -2147483648 ||
            position > 2147483647) {
          throw UnsupportedError(
            'Tab operations require signed 32-bit integer twip positions in native source tabs.',
          );
        }
        if (!positions.add(position)) {
          throw UnsupportedError(
            'Tab operations cannot edit duplicate native tab positions in one formatting layer.',
          );
        }
        if (!const {
          'left',
          'center',
          'right',
          'decimal',
          'bar',
          'clear',
          'num',
          'start',
          'end',
        }.contains(_tabAttribute(tab, 'val'))) {
          throw UnsupportedError(
            'Tab operations require a recognized native tab alignment.',
          );
        }
      }
    }
  }

  void _checkPackageTabAlternatives() {
    // The main-story reader selects MC branches before capturing sparse pPr.
    // Inspect original Word XML as well, including wrappers around a pPr or
    // an entire applicable style. Refuse conservatively at document scope:
    // native tab writes cannot keep all alternative branches synchronized.
    for (final part in document.package?.parts ?? <PackagePart>[]) {
      final type = part.contentType;
      if (!type.endsWith('+xml') ||
          (!type.contains('wordprocessingml') &&
              !type.contains('vnd.ms-word'))) {
        continue;
      }
      final source = part.readText();
      if (!source.contains('AlternateContent')) continue;
      final input = XmlPullReader(source);
      final alternatives = <int>[];
      final tabContainers = <int>[];
      while (input.next()) {
        if (input.eventType == XmlEventType.startElement) {
          if (input.namespaceUri == OfficeNamespaces.w &&
              input.localName == 'tabs') {
            tabContainers.add(input.depth);
          }
          if (input.namespaceUri == OfficeNamespaces.mc &&
              input.localName == 'AlternateContent') {
            alternatives.add(input.depth);
          } else if (alternatives.isNotEmpty &&
              input.namespaceUri == OfficeNamespaces.w &&
              (input.localName == 'tabs' ||
                  (input.localName == 'tab' && tabContainers.isNotEmpty))) {
            throw UnsupportedError(
              'Tab operations do not edit documents with tabs inside markup-compatibility alternatives.',
            );
          }
        } else if (input.eventType == XmlEventType.endElement) {
          if (alternatives.isNotEmpty && input.depth < alternatives.last) {
            alternatives.removeLast();
          }
          if (tabContainers.isNotEmpty && input.depth < tabContainers.last) {
            tabContainers.removeLast();
          }
        }
      }
    }
  }

  void editParagraphTabStops(
    WmlParagraph target,
    WmlTabStop? tab, {
    List<WmlTabStop>? replacement,
    WmlParagraphProps? properties,
  }) {
    if (tab != null && replacement != null) {
      throw ArgumentError('Use either one tab or a replacement collection.');
    }
    if (tab != null) {
      final twips = tab.position * 20;
      if (!tab.position.isFinite ||
          tab.position.abs() > 1584 ||
          twips.round() / 20 != tab.position) {
        throw ArgumentError(
          'Tab position must be within -1584..1584 points in exact 0.05-point increments.',
        );
      }
    }
    if (replacement != null &&
        replacement.any(
          (stop) => !stop.position.isFinite || stop.position < 0,
        )) {
      throw ArgumentError(
        'Replacement tab positions must be finite and nonnegative.',
      );
    }
    _checkPackageTabAlternatives();
    _load(includeTheme: false);
    List<XmlElement>? tableLayers;
    var occurrences = 0;
    void locate(
      Iterable<WmlBlock> blocks, [
      List<XmlElement> inherited = const [],
    ]) {
      for (final block in blocks) {
        if (identical(block, target)) {
          tableLayers = inherited;
          occurrences++;
        }
        if (block is WmlTable) {
          final layersForRow = _tableLayers(block);
          for (final (row, cells) in block.rows.indexed) {
            final layers = layersForRow(row);
            for (final (column, cell) in cells.cells.indexed) {
              locate(cell.blocks, layers[column]);
            }
          }
        } else {
          for (final children in WordTree.childLists(block)) {
            locate(children, inherited);
          }
        }
      }
    }

    for (final section in document.sections) {
      locate(section.blocks);
      for (final story in [
        section.header,
        section.footer,
        section.firstHeader,
        section.firstFooter,
        section.evenHeader,
        section.evenFooter,
      ]) {
        locate(story);
      }
    }
    for (final note in [...document.footnotes, ...document.endnotes]) {
      locate(note.blocks);
    }
    for (final comment in document.comments) {
      locate(comment.paragraphs);
    }
    if (occurrences != 1) {
      throw StateError('The paragraph must have one current document owner.');
    }
    final props = (properties ?? target.properties).copy();
    // Commit pending non-tab edits into the detached direct fragment before
    // changing tab ownership. No effective inherited values are copied here.
    final direct = WordPropertyIo.parse(
      WordSerializer().paragraphPropertiesXml(props),
      'pPr',
    );
    final layers = <XmlElement?>[
      _wordChild(_wordChild(defaults, 'pPrDefault'), 'pPr'),
      for (final t in tableLayers!) _wordChild(t, 'pPr'),
      for (final s in chain(props.styleId ?? defaultParagraph))
        _wordChild(s, 'pPr'),
      direct,
    ];
    for (final layer in layers.whereType<XmlElement>()) {
      _checkTabSource(layer);
    }
    if (tab == null) {
      final effective = merged('pPr', layers);
      for (final container in _tabContainers(effective)) {
        for (final stop in container.childElements.where(
          (child) => _word(child, 'tab'),
        )) {
          if (_tabAttribute(stop, 'val') == 'clear') continue;
          WordPropertyIo.writeTabStop(
            direct,
            int.parse(_tabAttribute(stop, 'pos')!),
            'clear',
          );
        }
      }
    }
    for (final stop in replacement ?? [?tab]) {
      WordPropertyIo.writeTabStop(
        direct,
        pointsToTwips(stop.position),
        stop.alignment.name,
        // Explicit none also overrides an inherited leader at this position.
        leader: stop.leader.name,
      );
    }
    final effective = merged('pPr', layers);
    props.tabs.clear();
    for (final container in _tabContainers(effective)) {
      reader._readTabs(
        XmlPullReader(
          XmlDocument(root: container).toXmlString(declaration: false),
        )..next(),
        props,
      );
    }
    props.sourcePropertiesXml = XmlDocument(
      root: direct,
    ).toXmlString(declaration: false);
    props.importedValues = WordPropertyIo.paragraphValues(props);
    target.properties = props;
  }

  bool clearRunProofingLanguage(
    WmlParagraph source,
    WmlParagraph preview,
    int start,
    int end, {
    bool includeComplexScript = false,
    bool activeLanguageOnly = false,
  }) {
    if (identical(source, preview) || source.text != preview.text) {
      throw ArgumentError('Use a detached preview with the source text.');
    }
    if (start < 0 || end < start || end > preview.text.length) {
      throw RangeError('The proofing range must be within the preview text.');
    }
    _load(includeTheme: false);
    List<XmlElement>? tableLayers;
    var occurrences = 0;
    void locate(
      Iterable<WmlBlock> blocks, [
      List<XmlElement> inherited = const [],
    ]) {
      for (final block in blocks) {
        if (identical(block, preview)) {
          throw ArgumentError('The preview must not belong to the document.');
        }
        if (identical(block, source)) {
          tableLayers = inherited;
          occurrences++;
        }
        if (block is WmlTable) {
          final layersForRow = _tableLayers(block);
          for (final (row, cells) in block.rows.indexed) {
            final layers = layersForRow(row);
            for (final (column, cell) in cells.cells.indexed) {
              locate(cell.blocks, layers[column]);
            }
          }
        } else {
          for (final children in WordTree.childLists(block)) {
            locate(children, inherited);
          }
        }
      }
    }

    for (final section in document.sections) {
      locate(section.blocks);
      for (final story in [
        section.header,
        section.footer,
        section.firstHeader,
        section.firstFooter,
        section.evenHeader,
        section.evenFooter,
      ]) {
        locate(story);
      }
    }
    for (final note in [...document.footnotes, ...document.endnotes]) {
      locate(note.blocks);
    }
    for (final comment in document.comments) {
      locate(comment.paragraphs);
    }
    if (occurrences != 1) {
      throw StateError('The source must have one current document owner.');
    }
    if (start == end) return false;
    final paragraphStyles = chain(
      source.properties.styleId ?? defaultParagraph,
    );
    // Also isolate callers that supplied a shallow preview. Publish the
    // prepared inline list only after every selected run has been resolved.
    final prepared = WmlClone.paragraph(preview);
    final range = WmlRunEdit.normalizeRange(prepared, start, end);
    final routingChanged = WmlRunEdit.splitProofingRange(
      prepared,
      range.start,
      range.end,
    );
    final latinProperties = {
      for (final run in prepared.inlines.whereType<WmlRun>())
        if (wordRunUsesLatinScriptLanguage(run)) run.properties,
    };
    final complexProperties = {
      for (final run in prepared.inlines.whereType<WmlRun>())
        if (wordRunUsesComplexScriptLanguage(run)) run.properties,
    };
    var changed = activeLanguageOnly && routingChanged;
    WmlRunEdit.applyRange(prepared, range.start, range.end, (props) {
      final attributes = activeLanguageOnly
          ? [
              if (latinProperties.contains(props)) 'val',
              if (complexProperties.contains(props)) 'bidi',
            ]
          : ['val', if (includeComplexScript) 'bidi'];
      final inheritedLanguage = merged('rPr', [
        for (final layer in tableLayers!) layer.firstChild('rPr'),
        for (final style in paragraphStyles) style.firstChild('rPr'),
        for (final style in chain(props.styleId)) style.firstChild('rPr'),
      ]).firstChild('lang');
      final imported = props.importedValues;
      final hasSparseSource =
          imported != null && props.sourcePropertiesXml != null;
      final direct = _proofingRunProperties(
        hasSparseSource
            ? props.sourcePropertiesXml!
            : WordSerializer().runPropertiesXml(props),
      );
      final updated = <String, String>{};
      for (final attribute in attributes) {
        final complex = attribute == 'bidi';
        final key = complex ? 'lang:bidi' : 'lang';
        final current = complex
            ? props.complexScriptLanguage
            : props.proofingLanguage;
        final inherited = inheritedLanguage?.getAttribute(attribute);
        final directLanguage = direct
            .firstChild('lang', namespaceUri: OfficeNamespaces.w)
            ?.getAttribute(attribute, namespaceUri: OfficeNamespaces.w);
        final pendingOverride = hasSparseSource && imported[key] != '$current';
        if (directLanguage == null &&
            !pendingOverride &&
            current == inherited) {
          continue;
        }
        WordPropertyIo.mergeLanguage(direct, null, attribute: attribute);
        if (complex) {
          props.complexScriptLanguage = inherited;
        } else {
          props.proofingLanguage = inherited;
        }
        updated[key] = '$inherited';
      }
      if (updated.isEmpty) return;
      props.sourcePropertiesXml = XmlDocument(
        root: direct,
      ).toXmlString(declaration: false);
      props.importedValues = hasSparseSource
          ? {...imported, ...updated}
          : WordPropertyIo.runValues(props);
      if (direct.firstChild('lang', namespaceUri: OfficeNamespaces.w) == null) {
        props.explicitProperties.remove('lang');
      }
      changed = true;
    });
    if (changed) preview.inlines = prepared.inlines;
    return changed;
  }

  XmlElement _proofingRunProperties(String xml) {
    // Newly authored runPropertiesXml is a fragment with an inherited `w`
    // prefix. Give that fragment its native context before matching @w:val.
    final wrapper = XmlDocument.parse(
      '<w:proofingContext xmlns:w="${OfficeNamespaces.w}">$xml</w:proofingContext>',
    ).root!;
    final properties = xml.isEmpty
        ? XmlElement(
            localName: 'rPr',
            prefix: 'w',
            namespaceUri: OfficeNamespaces.w,
          )
        : wrapper.firstChild('rPr', namespaceUri: OfficeNamespaces.w);
    if (properties == null) {
      throw const FormatException('Invalid direct run properties.');
    }
    return properties..setAttribute('w', OfficeNamespaces.w, prefix: 'xmlns');
  }

  List<List<XmlElement>> Function(int row) _tableLayers(
    WmlTable table, {
    WmlTableStyleLook? look,
    bool? rightToLeft,
  }) {
    final layers = chain(table.properties.styleId);
    final conditional = <String, List<XmlElement>>{};
    for (final style in layers) {
      for (final element in style.childElements) {
        if (!_word(element, 'tblStylePr') ||
            (_wordChild(element, 'pPr') == null &&
                _wordChild(element, 'rPr') == null)) {
          continue;
        }
        final region = element.getAttribute(
          'type',
          namespaceUri: OfficeNamespaces.w,
        );
        if (region != null) (conditional[region] ??= []).add(element);
      }
    }
    final base = layers.isEmpty
        ? [XmlElement(localName: 'tableDefaults')]
        : layers;
    if (conditional.isEmpty) {
      return (row) => List.filled(table.rows[row].cells.length, base);
    }
    final columns = WordTable.columnCount(table);
    return (row) {
      final cells = table.rows[row];
      var grid = cells.gridBefore;
      final result = <List<XmlElement>>[];
      for (final cell in cells.cells) {
        final span = WordTable.spanOf(cell);
        result.add([
          ...base,
          for (final region in WordTable.styleRegions(
            table,
            row,
            grid,
            span,
            columns,
            styleLook: look,
            rightToLeft: rightToLeft,
          ))
            ...?conditional[region],
        ]);
        grid += span;
      }
      return result;
    };
  }

  void refreshTableLook(
    WmlTable table,
    WmlTableStyleLook previousLook,
    bool previousRightToLeft,
  ) {
    if (chain(table.properties.styleId).isEmpty) return;
    final oldLayers = _tableLayers(
      table,
      look: previousLook,
      rightToLeft: previousRightToLeft,
    );
    final newLayers = _tableLayers(table);
    final columns = WordTable.columnCount(table);
    for (final (rowIndex, row) in table.rows.indexed) {
      final before = oldLayers(rowIndex);
      final after = newLayers(rowIndex);
      var grid = row.gridBefore;
      for (final (col, cell) in row.cells.indexed) {
        final span = WordTable.spanOf(cell);
        cell.importedStyleFill = WordTable.conditionalFill(
          table,
          rowIndex,
          grid,
          span,
          columns,
        );
        grid += span;
        if (_sameTableLayers(before[col], after[col])) continue;
        for (final block in _tableCellParagraphs(cell.blocks)) {
          _refreshTableParagraph(block, after[col]);
        }
      }
    }
  }

  void editTableStructure(
    List<WmlTable> before,
    List<WmlTable> after,
    void Function() edit, {
    bool reassignStyle = false,
  }) {
    final oldLayers = <WmlParagraph, List<XmlElement>>{};
    for (final table in before) {
      if (!reassignStyle && chain(table.properties.styleId).isEmpty) continue;
      final layers = _tableLayers(table);
      for (final (rowIndex, row) in table.rows.indexed) {
        final rowLayers = layers(rowIndex);
        for (final (col, cell) in row.cells.indexed) {
          for (final block in _tableCellParagraphs(cell.blocks)) {
            oldLayers[block] = rowLayers[col];
          }
        }
      }
    }
    edit();
    for (final table in after) {
      if (!reassignStyle && chain(table.properties.styleId).isEmpty) continue;
      final layers = _tableLayers(table);
      final columns = WordTable.columnCount(table);
      for (final (rowIndex, row) in table.rows.indexed) {
        final rowLayers = layers(rowIndex);
        var grid = row.gridBefore;
        for (final (col, cell) in row.cells.indexed) {
          final span = WordTable.spanOf(cell);
          cell.importedStyleFill = WordTable.conditionalFill(
            table,
            rowIndex,
            grid,
            span,
            columns,
          );
          grid += span;
          for (final block in _tableCellParagraphs(cell.blocks)) {
            final previous = oldLayers[block];
            if (previous != null &&
                _sameTableLayers(previous, rowLayers[col])) {
              continue;
            }
            if (previous == null && block.text.isEmpty) {
              _inheritNewTableBlank(block);
            }
            _refreshTableParagraph(block, rowLayers[col]);
          }
        }
      }
    }
  }

  static bool _sameTableLayers(List<XmlElement> a, List<XmlElement> b) =>
      identical(a, b) ||
      (a.length == b.length &&
          a.indexed.every((layer) => identical(layer.$2, b[layer.$1])));

  static Iterable<WmlParagraph> _tableCellParagraphs(
    Iterable<WmlBlock> blocks,
  ) sync* {
    for (final block in blocks) {
      switch (block) {
        case WmlParagraph():
          yield block;
        case WmlContentControlBlock():
          yield* _tableCellParagraphs(block.blocks);
        case WmlFrame():
          yield* _tableCellParagraphs(block.blocks);
        default:
          // Nested tables own their own conditional regions.
          break;
      }
    }
  }

  static final _plainParagraph = WordPropertyIo.paragraphValues(
    WmlParagraphProps(),
  );
  static final _plainRun = WordPropertyIo.runValues(WmlRunProps());

  static bool _sameValues(Map<String, String> a, Map<String, String> b) =>
      a.length == b.length &&
      a.entries.every((entry) => b[entry.key] == entry.value);

  static void _inheritNewTableBlank(WmlParagraph block) {
    // Fresh empty cells use editor defaults as placeholders. Give them a
    // sparse native source so the defaults do not override the table style.
    final props = block.properties;
    if (props.sourcePropertiesXml == null &&
        _sameValues(_plainParagraph, WordPropertyIo.paragraphValues(props))) {
      props.sourcePropertiesXml = '';
    }
    for (final run in block.inlines.whereType<WmlRun>()) {
      final props = run.properties;
      if (props.sourcePropertiesXml == null &&
          props.explicitProperties.isEmpty &&
          _sameValues(_plainRun, WordPropertyIo.runValues(props))) {
        props.sourcePropertiesXml = '';
      }
    }
  }

  void _refreshTableParagraph(WmlParagraph block, List<XmlElement> layers) {
    paragraph(
      block,
      layers,
      preserveTableSpacing: false,
      preserveAuthoredFormatting: true,
    );
  }

  List<XmlElement> chain(String? id) {
    if (id == null) return const [];
    final cached = _styleChains[id];
    if (cached != null) return cached;
    if (!styles.containsKey(id)) return const [];

    final derivedFirst = <XmlElement>[];
    final seen = <String>{};
    // Build from this root so a cyclic source keeps the same precedence
    // regardless of which other style was resolved first.
    String? next = id;
    while (next != null && seen.add(next)) {
      final style = styles[next];
      if (style == null) break;
      derivedFirst.add(style);
      next = _wordChild(
        style,
        'basedOn',
      )?.getAttribute('val', namespaceUri: OfficeNamespaces.w);
    }
    final resolved = List<XmlElement>.unmodifiable(derivedFirst.reversed);
    if (resolved.length <= 64 && _styleChains.length < 256) {
      _styleChains[id] = resolved;
    }
    return resolved;
  }

  static XmlElement _numberingProjection(XmlElement source) {
    final projection = source.copy();
    final bindings = <String, String>{};
    for (XmlElement? node = source; node != null; node = node.parent) {
      for (final attribute in node.attributes) {
        if (attribute.prefix == 'xmlns' || attribute.qualifiedName == 'xmlns') {
          bindings.putIfAbsent(attribute.qualifiedName, () => attribute.value);
        }
      }
    }
    // Moving numPr under the effective pPr must retain the namespace context
    // of its IDs and levels. Their native prefix need not be the literal w.
    for (final entry in bindings.entries) {
      if (projection.attributes.any((a) => a.qualifiedName == entry.key)) {
        continue;
      }
      final prefixed = entry.key.startsWith('xmlns:');
      projection.attributes.add(
        XmlAttribute(
          localName: prefixed ? entry.key.substring(6) : 'xmlns',
          prefix: prefixed ? 'xmlns' : '',
          namespaceUri: 'http://www.w3.org/2000/xmlns/',
          value: entry.value,
        ),
      );
    }
    return projection;
  }

  static XmlElement _layoutAttributeProjection(XmlElement source) {
    // Only native layout, font, or language attributes are projected here. Source
    // prefixes on copied attributes can become unbound, or a later layer rebinds
    // an earlier layer's prefix. Normalize native attributes in this detached
    // projection; the full direct/style XML retains all extension metadata.
    final result =
        XmlElement(
            localName: source.localName,
            prefix: 'w',
            namespaceUri: OfficeNamespaces.w,
          )
          ..attributes.add(
            XmlAttribute(
              localName: 'w',
              prefix: 'xmlns',
              namespaceUri: 'http://www.w3.org/2000/xmlns/',
              value: OfficeNamespaces.w,
            ),
          );
    for (final attribute in source.attributes) {
      if (attribute.namespaceUri == OfficeNamespaces.w ||
          (attribute.namespaceUri.isEmpty && attribute.prefix == 'w')) {
        // Left/right are transitional aliases of start/end. Normalize each
        // detached layer before merging so a direct legacy alias overrides
        // the same logical side from a modern inherited style (and vice
        // versa). Conflicting aliases in one source retain the reader's
        // legacy-first behavior; the sparse source itself is never rewritten.
        final name = source.localName == 'ind'
            ? const {
                    'left': 'start',
                    'right': 'end',
                    'leftChars': 'startChars',
                    'rightChars': 'endChars',
                  }[attribute.localName] ??
                  attribute.localName
            : attribute.localName;
        if (source.localName == 'ind' &&
            const {'start', 'end', 'startChars', 'endChars'}.contains(name)) {
          final legacy = const {
            'start': 'left',
            'end': 'right',
            'startChars': 'leftChars',
            'endChars': 'rightChars',
          }[name]!;
          if (attribute.localName == name &&
              _tabAttribute(source, legacy) != null) {
            continue;
          }
        }
        result.attributes.add(
          XmlAttribute(
            localName: name,
            prefix: 'w',
            namespaceUri: OfficeNamespaces.w,
            value: attribute.value,
          ),
        );
      }
    }
    return result;
  }

  static XmlElement _scalarControlProjection(XmlElement source) {
    // Effective controls use only their native value. Normalize its namespace
    // before layers with different aliases are combined; foreign attributes
    // and nested metadata remain untouched in the original source fragment.
    final result = XmlElement(
      localName: source.localName,
      prefix: 'w',
      namespaceUri: OfficeNamespaces.w,
    );
    final value =
        _tabAttribute(source, 'val') ??
        (source.localName == 'kern' ? null : '1');
    if (value != null) {
      result.setAttribute(
        'val',
        value,
        prefix: 'w',
        namespaceUri: OfficeNamespaces.w,
      );
    }
    return result;
  }

  static XmlElement _nativePropertyProjection(XmlElement source) {
    // A property can inherit its prefix binding from the original document or
    // styles root. Moving it into the detached effective layer must not leave
    // that prefix unbound or let a foreign same-name attribute win. Sparse
    // source properties retain their original nodes and extension metadata.
    final result = XmlElement(
      localName: source.localName,
      prefix: 'w',
      namespaceUri: OfficeNamespaces.w,
    );
    for (final attribute in source.attributes) {
      if (attribute.namespaceUri == OfficeNamespaces.w ||
          (attribute.namespaceUri.isEmpty && attribute.prefix == 'w')) {
        result.attributes.add(
          XmlAttribute(
            localName: attribute.localName,
            prefix: 'w',
            namespaceUri: OfficeNamespaces.w,
            value: attribute.value,
          ),
        );
      }
    }
    for (final child in source.childElements) {
      if (_word(child, child.localName)) {
        result.addChild(_nativePropertyProjection(child));
      }
    }
    return result;
  }

  XmlElement merged(
    String name,
    Iterable<XmlElement?> layers, {
    Set<XmlElement> toggleLayers = const {},
    Set<XmlElement> paragraphRunLayers = const {},
    String? onlyProperty,
  }) {
    final result = WordPropertyIo.parse('', name)
      ..setAttribute('w', OfficeNamespaces.w, prefix: 'xmlns');
    for (final layer in layers) {
      if (layer == null) continue;
      for (final incoming in layer.childElements) {
        if (onlyProperty != null && incoming.localName != onlyProperty) {
          continue;
        }
        if (!_word(incoming, incoming.localName)) continue;
        // These projections create detached trees owned by this merge.
        final scalarControl =
            (name == 'rPr' &&
                (incoming.localName == 'kern' ||
                    incoming.localName == 'noProof' ||
                    incoming.localName == 'caps' ||
                    incoming.localName == 'smallCaps')) ||
            (name == 'pPr' &&
                (incoming.localName == 'suppressAutoHyphens' ||
                    incoming.localName == 'bidi'));
        if (scalarControl && !_word(incoming, incoming.localName)) continue;
        final runAttributes =
            name == 'rPr' &&
            const {'lang', 'rFonts', 'color'}.contains(incoming.localName);
        if (runAttributes && !_word(incoming, incoming.localName)) continue;
        final child = scalarControl
            ? _scalarControlProjection(incoming)
            : runAttributes
            ? _layoutAttributeProjection(incoming)
            : name == 'pPr' && _word(incoming, 'numPr')
            ? _numberingProjection(incoming)
            : name == 'pPr' &&
                  (_word(incoming, 'ind') || _word(incoming, 'spacing'))
            ? _layoutAttributeProjection(incoming)
            : _nativePropertyProjection(incoming);
        if (name == 'pPr' &&
            (child.localName == 'spacing' ||
                child.localName == 'bidi' ||
                child.localName == 'ind' ||
                child.localName == 'tabs') &&
            child.namespaceUri != OfficeNamespaces.w &&
            !(child.namespaceUri.isEmpty && child.prefix == 'w')) {
          // Do not merge opaque same-name extensions into an effective Word
          // property. Their original XML remains in the source style/layer.
          continue;
        }
        if (child.localName == 'sectPr') continue;
        final old = result.firstChild(child.localName);
        if (name == 'pPr' && child.localName == 'tabs') {
          final effective = old ?? WordPropertyIo.parse('', 'tabs');
          _mergeTabs(effective, child);
          if (old == null) result.addChild(effective);
          continue;
        }
        if ((name == 'rPr' &&
                const {'noProof', 'rtl', 'cs'}.contains(child.localName)) ||
            (name == 'pPr' &&
                const {
                  'keepLines',
                  'keepNext',
                  'widowControl',
                  'contextualSpacing',
                }.contains(child.localName))) {
          // An omitted on/off value enables these properties. Do not retain
          // a lower layer's explicit false for a direct empty marker.
          final effective = old ?? child;
          effective.setAttribute(
            'val',
            child.getAttribute('val') ?? '1',
            prefix: 'w',
          );
          if (old == null) result.addChild(effective);
          continue;
        }
        if (name == 'rPr' &&
            const {
              'b',
              'bCs',
              'i',
              'iCs',
              'strike',
              'caps',
              'smallCaps',
              'emboss',
              'imprint',
              'outline',
              'shadow',
              'vanish',
            }.contains(child.localName)) {
          bool enabled(XmlElement? element) =>
              element != null &&
              !const [
                '0',
                'false',
                'off',
              ].contains(element.getAttribute('val'));
          final on = enabled(child);
          // Word uses the declared small-cap value in paragraph styles,
          // including a derived heading which turns off inherited capitals.
          final toggles =
              toggleLayers.contains(layer) &&
              !(child.localName == 'smallCaps' &&
                  paragraphRunLayers.contains(layer));
          if (toggles && !on) continue;
          final value = toggles ? !enabled(old) : on;
          final effective = old ?? child;
          effective.setAttribute('val', value ? '1' : '0', prefix: 'w');
          if (old == null) result.addChild(effective);
          continue;
        }
        if (old == null) {
          result.addChild(child);
          continue;
        }
        if (child.localName == 'color' &&
            child.getAttribute('val') != null &&
            child.getAttribute('themeColor') == null) {
          for (final key in ['themeColor', 'themeShade', 'themeTint']) {
            old.removeAttribute(key);
          }
        }
        if (child.localName == 'rFonts') {
          for (final pair in {
            'ascii': 'asciiTheme',
            'hAnsi': 'hAnsiTheme',
            'cs': 'cstheme',
            'eastAsia': 'eastAsiaTheme',
          }.entries) {
            if (child.getAttribute(pair.key) != null &&
                child.getAttribute(pair.value) == null) {
              old.removeAttribute(pair.value);
            }
          }
        }
        if (name == 'pPr' && child.localName == 'ind') {
          // First-line and hanging indents share one inheritance slot. A
          // direct firstLine=0 must clear a style's hanging value, and a
          // direct hanging value must replace an inherited firstLine.
          const first = ['firstLine', 'firstLineChars'];
          const hanging = ['hanging', 'hangingChars'];
          if (first.any((key) => child.getAttribute(key) != null)) {
            for (final key in hanging) {
              old.removeAttribute(key);
            }
          }
          if (hanging.any((key) => child.getAttribute(key) != null)) {
            for (final key in first) {
              old.removeAttribute(key);
            }
          }
        }
        for (final a in child.attributes) {
          old.setAttribute(
            a.localName,
            a.value,
            prefix: a.prefix,
            namespaceUri: a.namespaceUri,
          );
        }
        if (child.children.isNotEmpty) {
          old.children.clear();
          for (final node in child.children) {
            old.addChild(node);
          }
        }
      }
    }
    final color = result.firstChild('color');
    final themeColor = color?.getAttribute('themeColor');
    if (themeColor != null && colors.containsKey(themeColor)) {
      var rgb = int.tryParse(colors[themeColor]!, radix: 16) ?? 0;
      final shade = int.tryParse(
        color!.getAttribute('themeShade') ?? '',
        radix: 16,
      );
      final tint = int.tryParse(
        color.getAttribute('themeTint') ?? '',
        radix: 16,
      );
      // Word applies themeShade/themeTint to the HSL luminance (accent
      // #4F81BD with shade BF gives Word's #365F91), not per RGB channel.
      if (shade != null || tint != null) {
        rgb = adjustThemeLuminance(rgb, shade: shade, tint: tint);
      }
      color.setAttribute(
        'val',
        rgb.toRadixString(16).padLeft(6, '0').toUpperCase(),
        prefix: 'w',
      );
    }
    final rf = result.firstChild('rFonts');
    for (final entry in {
      'ascii': 'asciiTheme',
      'hAnsi': 'hAnsiTheme',
      'cs': 'cstheme',
      'eastAsia': 'eastAsiaTheme',
    }.entries) {
      final font = fonts[rf?.getAttribute(entry.value)];
      if (font != null) rf!.setAttribute(entry.key, font, prefix: 'w');
    }
    return result;
  }

  void paragraph(
    WmlParagraph p,
    List<XmlElement> tableLayers, {
    bool preserveTableSpacing = true,
    bool preserveAuthoredFormatting = false,
  }) {
    final bool previouslyImported = p.properties.importedValues != null;
    // A fresh import can already contain native numId=0. Its source XML owns
    // extension metadata that a full generated pPr cannot reproduce. Only
    // materialize a new suppression when there is no direct source to retain.
    final authoredSuppression =
        p.properties.numberingSuppressed &&
        (p.properties.sourcePropertiesXml?.isEmpty ?? true);
    if (previouslyImported ||
        authoredSuppression ||
        (preserveAuthoredFormatting &&
            p.properties.sourcePropertiesXml == null)) {
      p.properties.sourcePropertiesXml = WordSerializer()
          .paragraphPropertiesXml(p.properties);
    }
    if (_missingStyles) {
      // Missing style parts are legal. Retain the absence of direct XML rather
      // than serializing the editor's new-document defaults onto this import.
      // Keep the established built-in fallback for an explicit style reference.
      if (!previouslyImported && p.properties.styleId == null) {
        if (!p.properties.explicitSpacingAfter) p.properties.spacingAfter = 0;
        if (!p.properties.explicitLineSpacing) p.properties.lineSpacing = 1;
      }
      for (final run in p.inlines.whereType<WmlRun>()) {
        if (run.properties.hasImportedValues) {
          run.properties.sourcePropertiesXml = WordSerializer()
              .runPropertiesXml(run.properties);
        }
      }
      WordStyles.resolveOntoParagraph(
        p,
        document: document,
        notBold: reader._notBold,
        notItalic: reader._notItalic,
      );
      p.properties.sourcePropertiesXml ??= '';
      p.properties.importedValues = WordPropertyIo.paragraphValues(
        p.properties,
      );
      for (final run in p.inlines.whereType<WmlRun>()) {
        run.properties.sourcePropertiesXml ??= '';
        run.properties.importedValues = WordPropertyIo.runValues(
          run.properties,
        );
      }
      return;
    }
    final source = p.properties.sourcePropertiesXml ?? '';
    final id = p.properties.styleId ?? defaultParagraph;
    // Cached paragraph and run projections need no inheritance traversal.
    late final paragraphChain = chain(id);
    late final paragraphRunStyles = paragraphChain
        .map((style) => _wordChild(style, 'rPr'))
        .whereType<XmlElement>()
        .toSet();
    final old = p.properties;
    final key = (old.styleId, source);
    final canCache = tableLayers.isEmpty && source.length <= 4096;
    final cached = canCache ? _paragraphStyles[key] : null;
    final projection =
        cached?.projection ??
        _projectParagraphStyle(
          source,
          tableLayers,
          paragraphChain,
          paragraphRunStyles,
        );
    final template = cached?.properties;
    final properties =
        template?.copy() ??
        WmlParagraphProps(
          // Native defaults differ from the editor's new-paragraph defaults.
          spacingAfter: 0,
          lineSpacing: 1,
          styleId: old.styleId,
          defaultStyleId: defaultParagraph,
        );
    if (template == null) {
      reader._parsePPr(
        XmlPullReader(projection.paragraphXml)..next(),
        properties,
      );
    }
    if (cached == null && canCache && _paragraphStyles.length < 256) {
      // None of the per-paragraph metadata below belongs to this snapshot.
      final reusable = !projection.paragraphXml.contains('sectPr');
      if (reusable) {
        properties.captureImportedValues(
          WordPropertyIo.paragraphValues(properties),
        );
      }
      _paragraphStyles[key] = (
        projection: projection,
        // A section property can trigger story reads. Keep parsing those
        // projections for each occurrence even if their XML is reused.
        properties: reusable ? properties.copy() : null,
      );
    }
    // Source identity and field metadata belong to the individual paragraph.
    p.properties = properties
      ..fieldInstruction = old.fieldInstruction
      ..fieldBegin = old.fieldBegin
      ..fieldSeparate = old.fieldSeparate
      ..fieldEnd = old.fieldEnd
      ..pageNumberField = old.pageNumberField
      ..bookmarkName = old.bookmarkName
      ..sourceBookmarkName = old.sourceBookmarkName
      ..noteId = old.noteId
      ..endnoteRef = old.endnoteRef
      ..listLabel = old.listLabel
      ..listLabelUsesSpace = old.listLabelUsesSpace
      ..listRestart = old.listRestart
      ..columnBreakBefore = old.columnBreakBefore
      ..hasExplicitParagraphMark = old.hasExplicitParagraphMark;
    if (tableLayers.isNotEmpty && preserveTableSpacing) {
      if (!projection.hasSpacingAfter) {
        p.properties.spacingAfter = old.spacingAfter;
      }
      if (!projection.hasLineSpacing) {
        p.properties.lineSpacing = old.lineSpacing;
      }
    }
    p.properties.sourcePropertiesXml = source;
    if (projection.marker case final marker?) {
      // The projection is shared, while each paragraph owns its mark.
      p.properties.importedParagraphMark = marker.copy();
    }
    p.properties.importedValues ??= WordPropertyIo.paragraphValues(
      p.properties,
    );
    for (var index = 0; index < p.inlines.length; index++) {
      final inline = p.inlines[index];
      final props = switch (inline) {
        WmlRun() => inline.properties,
        WmlNoteMarker() => inline.properties,
        _ => null,
      };
      if (props == null) continue;
      if (props.hasImportedValues ||
          (preserveAuthoredFormatting && props.sourcePropertiesXml == null)) {
        final xml = WordSerializer().runPropertiesXml(props);
        // A run imported without rPr keeps none: never invent <w:rPr/>.
        if (xml != '<w:rPr/>' ||
            (props.sourcePropertiesXml?.isNotEmpty ?? false)) {
          props.sourcePropertiesXml = xml;
        }
      }
      final source = props.sourcePropertiesXml ?? '';
      final key = (id, props.styleId, source);
      final canCache = tableLayers.isEmpty && source.length <= 4096;
      final cached = canCache ? _runStyles[key] : null;
      final projection =
          cached ?? _projectRunStyle(props, tableLayers, paragraphRunStyles);
      if (cached == null && canCache && _runStyles.length < 256) {
        _runStyles[key] = (
          properties: projection.properties.copy(),
          hasColor: projection.hasColor,
          hasUnderline: projection.hasUnderline,
          hasBaseline: projection.hasBaseline,
        );
      }
      final resolved = cached == null
          ? projection.properties
          : projection.properties.copy();
      final hasLinkDefaults =
          inline is WmlRun &&
          inline.hyperlink != null &&
          (!projection.hasColor || !projection.hasUnderline);
      final hasNoteBaseline =
          inline is WmlRun &&
          inline.noteRefId != null &&
          !projection.hasBaseline;
      if (hasLinkDefaults) {
        if (!projection.hasColor) resolved.color = WordLink.color;
        if (!projection.hasUnderline) resolved.underline = WmlUnderline.single;
      }
      if (hasNoteBaseline) {
        resolved.vertAlign = WmlVertAlign.superscript;
      }
      resolved.styleId = props.styleId;
      resolved.sourcePropertiesXml = props.sourcePropertiesXml ?? '';
      resolved.hasEmptyFormattingRevision = props.hasEmptyFormattingRevision;
      final shadingBackground = resolved.explicitProperties.contains(
        'shd:highlight',
      );
      resolved.explicitProperties
        ..clear()
        ..addAll(props.explicitProperties);
      if (shadingBackground) {
        resolved.explicitProperties.add('shd:highlight');
      } else {
        resolved.explicitProperties.remove('shd:highlight');
      }
      // Cached runs share a baseline until edited. Link and note defaults
      // depend on the inline, so keep them out of the style template.
      if (!resolved.hasImportedValues || hasLinkDefaults || hasNoteBaseline) {
        final values = WordPropertyIo.runValues(resolved);
        resolved.importedValues = values;
        if (canCache && !hasLinkDefaults && !hasNoteBaseline) {
          _runStyles[key]?.properties.captureImportedValues(values);
        }
      }
      if (inline is WmlRun) {
        inline.properties = resolved;
      } else if (inline is WmlNoteMarker) {
        p.inlines[index] = WmlNoteMarker(
          endnote: inline.endnote,
          properties: resolved,
          runPropertiesXml: inline.runPropertiesXml,
        );
      }
    }
  }

  _ParagraphStyleProjection _projectParagraphStyle(
    String source,
    List<XmlElement> tableLayers,
    List<XmlElement> paragraphChain,
    Set<XmlElement> paragraphRunStyles,
  ) {
    final pp = merged('pPr', [
      _wordChild(_wordChild(defaults, 'pPrDefault'), 'pPr'),
      for (final t in tableLayers) _wordChild(t, 'pPr'),
      for (final s in paragraphChain) _wordChild(s, 'pPr'),
      WordPropertyIo.parse(source, 'pPr'),
    ]);
    final spacing = pp.firstChild('spacing');
    final markerProperties = _wordChild(pp, 'rPr');
    final markerStyleId = _wordChild(
      markerProperties,
      'rStyle',
    )?.getAttribute('val', namespaceUri: OfficeNamespaces.w);
    final markerStyles = [
      ...paragraphRunStyles,
      for (final s in chain(markerStyleId)) _wordChild(s, 'rPr'),
    ];
    final marker = merged(
      'rPr',
      [
        _wordChild(_wordChild(defaults, 'rPrDefault'), 'rPr'),
        for (final t in tableLayers) _wordChild(t, 'rPr'),
        ...markerStyles,
        markerProperties,
      ],
      toggleLayers: markerStyles.whereType<XmlElement>().toSet(),
      paragraphRunLayers: paragraphRunStyles,
    );
    WmlRunProps? parsedMarker;
    if (marker.childElements.isNotEmpty) {
      parsedMarker = WmlRunProps(kerningHalfPoints: null);
      reader._parseRPr(
        XmlPullReader(XmlDocument(root: marker).toXmlString(declaration: false))
          ..next(),
        parsedMarker,
      );
    }
    return (
      paragraphXml: XmlDocument(root: pp).toXmlString(declaration: false),
      marker: parsedMarker,
      hasSpacingAfter: spacing?.getAttribute('after') != null,
      hasLineSpacing: spacing?.getAttribute('line') != null,
    );
  }

  _RunStyleProjection _projectRunStyle(
    WmlRunProps props,
    List<XmlElement> tableLayers,
    Set<XmlElement> paragraphRunStyles,
  ) {
    final direct = WordPropertyIo.parse(props.sourcePropertiesXml, 'rPr');
    final styleRuns = [
      ...paragraphRunStyles,
      for (final s in chain(props.styleId)) _wordChild(s, 'rPr'),
    ];
    final layers = [
      for (final t in tableLayers) _wordChild(t, 'rPr'),
      ...styleRuns,
      direct,
    ];
    final rp = merged(
      'rPr',
      [_wordChild(_wordChild(defaults, 'rPrDefault'), 'rPr'), ...layers],
      toggleLayers: styleRuns.whereType<XmlElement>().toSet(),
      paragraphRunLayers: paragraphRunStyles,
    );
    final resolved = WmlRunProps(kerningHalfPoints: null);
    reader._parseRPr(
      XmlPullReader(XmlDocument(root: rp).toXmlString(declaration: false))
        ..next(),
      resolved,
    );
    // Keep document-default proofing language live instead of copying it
    // into runs whose own formatting layers do not declare a language.
    final language = merged(
      'rPr',
      layers,
      onlyProperty: 'lang',
    ).firstChild('lang');
    resolved.proofingLanguage = language?.getAttribute('val');
    resolved.complexScriptLanguage = language?.getAttribute('bidi');
    return (
      properties: resolved,
      hasColor: rp.firstChild('color') != null,
      hasUnderline: rp.firstChild('u') != null,
      hasBaseline:
          rp.firstChild('vertAlign') != null ||
          rp.firstChild('position') != null,
    );
  }

  void walk(
    Iterable<WmlBlock> blocks, [
    List<XmlElement> tableLayers = const [],
  ]) {
    for (final block in blocks) {
      if (block is WmlParagraph) {
        paragraph(block, tableLayers);
      } else if (block is WmlContentControlBlock) {
        walk(block.blocks, tableLayers);
      } else if (block is WmlFrame) {
        walk(block.blocks, tableLayers);
      } else if (block is WmlTable) {
        final layersForRow = _tableLayers(block);
        for (int row = 0; row < block.rows.length; row++) {
          final cellLayers = layersForRow(row);
          for (int col = 0; col < block.rows[row].cells.length; col++) {
            walk(block.rows[row].cells[col].blocks, cellLayers[col]);
          }
        }
      }
    }
  }
}

/// Word's themeShade / themeTint: scales the HSL luminance (shade) or moves
/// it toward white (tint); 255 = unchanged.
int adjustThemeLuminance(int rgb, {int? shade, int? tint}) {
  final r = ((rgb >> 16) & 255) / 255;
  final g = ((rgb >> 8) & 255) / 255;
  final b = (rgb & 255) / 255;
  final max = [r, g, b].reduce((x, y) => x > y ? x : y);
  final min = [r, g, b].reduce((x, y) => x < y ? x : y);
  var l = (max + min) / 2;
  final d = max - min;
  final s = d == 0 ? 0.0 : d / (1 - (2 * l - 1).abs());
  double h;
  if (d == 0) {
    h = 0;
  } else if (max == r) {
    h = 60 * (((g - b) / d) % 6);
  } else if (max == g) {
    h = 60 * ((b - r) / d + 2);
  } else {
    h = 60 * ((r - g) / d + 4);
  }
  if (shade != null) l = l * shade / 255;
  if (tint != null) l = l * tint / 255 + (1 - tint / 255);
  final c = (1 - (2 * l - 1).abs()) * s;
  final x = c * (1 - ((h / 60) % 2 - 1).abs());
  final m = l - c / 2;
  final (double, double, double) rgb1 = h < 60
      ? (c, x, 0)
      : h < 120
      ? (x, c, 0)
      : h < 180
      ? (0, c, x)
      : h < 240
      ? (0, x, c)
      : h < 300
      ? (x, 0, c)
      : (c, 0, x);
  // Word truncates when converting back to 0-255 (4F81BD shade BF → 365F91).
  int ch(double v) => ((v + m) * 255 + 1e-6).floor().clamp(0, 255);
  return (ch(rgb1.$1) << 16) | (ch(rgb1.$2) << 8) | ch(rgb1.$3);
}
