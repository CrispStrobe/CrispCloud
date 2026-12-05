part of 'pdf_page_graft.dart';

class _GraftForms {
  _GraftForms(this.assembler);

  final _Assembler assembler;
  final _sources = <PdfFile, _SourceForm>{};
  final _widgetCopies = <_SourceField, List<_CopiedWidget>>{};

  void widget(
    PdfFile file,
    PdfCos original,
    PdfCosDict annotation,
    PdfCosRef target,
    int page,
  ) {
    final form = _sources.putIfAbsent(file, () => _SourceForm.read(file));
    final owner = form.widgetOwners[original];
    if (owner == null) {
      throw UnsupportedError('An AcroForm widget has no field in the source');
    }
    final copy = _copyKeys(file.store, annotation, _widgetKeys);
    copy['Type'] = const PdfCosName('Annot');
    copy['Subtype'] = const PdfCosName('Widget');
    copy['P'] = PdfCosRef(page);
    assembler._bodies[target.id] = copy;
    _widgetCopies.putIfAbsent(owner, () => []).add((
      original: original,
      annotation: annotation,
      reference: target,
      body: copy,
    ));
  }

  PdfCosDict? finish() {
    if (_widgetCopies.isEmpty) return null;
    final retained = <_SourceField>{};

    bool keep(_SourceField field) {
      var included = _widgetCopies.containsKey(field);
      for (final child in field.children) {
        if (keep(child)) included = true;
      }
      if (included) retained.add(field);
      return included;
    }

    final roots = <_SourceField>[];
    for (final form in _sources.values) {
      roots.addAll(form.roots.where(keep));
    }
    final reserved = {for (final root in roots) root.name};
    final used = <String>{};
    final fields = <PdfCos>[];
    final resources = PdfCosDict();
    final fontNames = <_SourceForm, Map<String, String>>{};
    final fallbackNames = <String, String>{};
    var needAppearances = false;

    for (final root in roots) {
      final form = root.form;
      needAppearances = needAppearances || form.needAppearances;
      final names = fontNames.putIfAbsent(
        form,
        () => _copyResources(form, resources),
      );
      var name = root.name;
      if (!used.add(name)) {
        var suffix = 2;
        do {
          name = '${root.name}_${suffix++}';
        } while (reserved.contains(name) || !used.add(name));
      }
      fields.add(
        _writeField(
          root,
          retained,
          names,
          resources,
          fallbackNames,
          newName: name == root.name ? null : name,
        ),
      );
    }
    return PdfCosDict({
      'Fields': PdfCosArray(fields),
      if (resources.values.isNotEmpty) 'DR': resources,
      if (needAppearances) 'NeedAppearances': const PdfCosBool(true),
    });
  }

  PdfCosRef _writeField(
    _SourceField field,
    Set<_SourceField> retained,
    Map<String, String> fontNames,
    PdfCosDict resources,
    Map<String, String> fallbackNames, {
    PdfCosRef? parent,
    String? newName,
  }) {
    final self = PdfCosRef(assembler._next++);
    final store = field.form.store;
    final copy = _copyKeys(store, field.body, _fieldKeys);
    if (parent != null) copy['Parent'] = parent;
    if (newName != null) copy['T'] = _encodeText(newName);
    final children = <PdfCos>[];
    final copies = _widgetCopies[field];
    if (copies != null) {
      final type = pdfCosName(field.inherited('FT'));
      if (type != null) copy['FT'] = PdfCosName(type);
      final flags = pdfCosInt(field.inherited('Ff')) ?? 0;
      final isRadio = type == 'Btn' && flags & (1 << 15) != 0;
      final duplicateRadio =
          isRadio &&
          copies.map((copy) => copy.original).toSet().length != copies.length;
      if (duplicateRadio) copy['Ff'] = PdfCosInt(flags | (1 << 25));
      final buttonOptions = type == 'Btn'
          ? store.asArray(field.body['Opt'])
          : null;
      if (buttonOptions != null) {
        if (buttonOptions.items.length != field.widgetIndices.length) {
          throw UnsupportedError(
            'AcroForm button export options are malformed',
          );
        }
        copy['Opt'] = PdfCosArray([
          for (final widget in copies)
            assembler._rewrite(
              store,
              buttonOptions.items[field.widgetIndices[widget.original]!],
            ),
        ]);
      }
      for (final key in ['V', 'DV']) {
        final value = field.inherited(key);
        if (value == null) continue;
        // A selected radio option may have belonged exclusively to an omitted page.
        // Keep the copied field and its widget states consistent in that case.
        final state = pdfCosName(value);
        copy[key] =
            isRadio &&
                state != null &&
                state != 'Off' &&
                !copies.any(
                  (widget) => _hasState(store, widget.annotation, state),
                )
            ? const PdfCosName('Off')
            : assembler._rewrite(store, value);
      }
      for (final widget in copies) {
        widget.body['Parent'] = self;
        children.add(widget.reference);
      }
    }
    // Localize each source's default appearance to its root. Other branches
    // retain their explicit appearance and inherit in the usual PDF field tree.
    final appearance =
        store.deref(field.body['DA']) ??
        (parent == null ? store.deref(field.form.body['DA']) : null);
    if (appearance is PdfCosString) {
      copy['DA'] = _appearance(appearance, fontNames, resources, fallbackNames);
    }
    for (final child in field.children) {
      if (retained.contains(child)) {
        children.add(
          _writeField(
            child,
            retained,
            fontNames,
            resources,
            fallbackNames,
            parent: self,
          ),
        );
      }
    }
    if (children.isNotEmpty) copy['Kids'] = PdfCosArray(children);
    assembler._bodies[self.id] = copy;
    return self;
  }

  static bool _hasState(PdfCosStore store, PdfCosDict widget, String state) {
    final appearance = store.asDict(widget['AP']);
    return store.asDict(appearance?['N'])?[state] != null;
  }

  PdfCosDict _copyKeys(PdfCosStore store, PdfCosDict dict, Set<String> keys) =>
      PdfCosDict({
        for (final key in keys)
          if (dict[key] case final PdfCos value)
            key: assembler._rewrite(store, value),
      });

  Map<String, String> _copyResources(_SourceForm form, PdfCosDict output) {
    final store = form.store;
    final source = store.asDict(form.body['DR']);
    final renamedFonts = <String, String>{};
    if (source == null) return renamedFonts;
    for (final category in source.values.entries) {
      if (category.key == 'ProcSet') {
        final entries = <String>{
          if (output['ProcSet'] case final PdfCosArray current)
            for (final item in current.items)
              if (pdfCosName(item) case final String name) name,
          for (final item
              in store.asArray(category.value)?.items ?? const <PdfCos>[])
            if (pdfCosName(store.deref(item)) case final String name) name,
        };
        output['ProcSet'] = PdfCosArray([
          for (final name in entries) PdfCosName(name),
        ]);
        continue;
      }
      final entries = store.asDict(category.value);
      if (entries == null) {
        throw UnsupportedError('An AcroForm default resource is malformed');
      }
      final target = output[category.key] as PdfCosDict? ?? PdfCosDict();
      output[category.key] = target;
      for (final resource in entries.values.entries) {
        var name = resource.key;
        if (target[name] != null) {
          if (category.key != 'Font') {
            throw UnsupportedError('Conflicting non-font AcroForm resources');
          }
          var suffix = 2;
          do {
            name = '${resource.key}_${suffix++}';
          } while (target[name] != null || entries[name] != null);
        }
        if (category.key == 'Font') renamedFonts[resource.key] = name;
        target[name] = assembler._rewrite(store, resource.value);
      }
    }
    return renamedFonts;
  }

  PdfCosString _appearance(
    PdfCosString value,
    Map<String, String> fontNames,
    PdfCosDict resources,
    Map<String, String> fallbackNames,
  ) {
    final ops = latin1.decode(value.bytes);
    final fonts = resources['Font'] as PdfCosDict? ?? PdfCosDict();
    final rewritten = ops.replaceAllMapped(_fontToken, (match) {
      final sourceName = match.group(1)!.replaceAllMapped(_nameEscape, (m) {
        return String.fromCharCode(int.parse(m.group(1)!, radix: 16));
      });
      var name = fontNames[sourceName];
      final base = _fallbackFonts[sourceName];
      if (name == null && base != null) {
        name = fallbackNames.putIfAbsent(base, () {
          var alias = 'QudsFormFont';
          var suffix = 2;
          while (fonts[alias] != null) {
            alias = 'QudsFormFont${suffix++}';
          }
          fonts[alias] = PdfCosRef(
            assembler._put(
              PdfCosDict({
                'Type': const PdfCosName('Font'),
                'Subtype': const PdfCosName('Type1'),
                'BaseFont': PdfCosName(base),
                if (base != 'ZapfDingbats' && base != 'Symbol')
                  'Encoding': const PdfCosName('WinAnsiEncoding'),
              }),
            ),
          );
          return alias;
        });
      }
      name ??= sourceName;
      if (name == sourceName) return match.group(0)!;
      final encodedName = latin1.decode(PdfCosWrite.encode(PdfCosName(name)));
      return '$encodedName${match.group(2)}';
    });
    if (fonts.values.isNotEmpty) resources['Font'] = fonts;
    return rewritten == ops
        ? value
        : PdfCosString(Uint8List.fromList(latin1.encode(rewritten)));
  }

  static final _fontToken = RegExp(
    r'/([^\x00-\x20()<>\[\]{}/%]+)([\x00\t\n\f\r ]+[+\-]?(?:\d+(?:\.\d*)?|\.\d+)[\x00\t\n\f\r ]+Tf)(?=[\x00-\x20()<>\[\]{}/%]|$)',
  );
  static final _nameEscape = RegExp(r'#([a-fA-F0-9]{2})');

  static PdfCosString _encodeText(String text) => PdfCosString(
    Uint8List.fromList([
      0xfe,
      0xff,
      for (final unit in text.codeUnits) ...[unit >> 8, unit & 0xff],
    ]),
  );

  static const _fieldKeys = {
    'FT',
    'T',
    'TU',
    'TM',
    'Ff',
    'V',
    'DV',
    'Q',
    'Opt',
    'MaxLen',
    'TI',
    'I',
  };
  static const _widgetKeys = {
    'Rect',
    'Contents',
    'NM',
    'M',
    'F',
    'AP',
    'AS',
    'Border',
    'C',
    'OC',
    'H',
    'MK',
    'BS',
    'BE',
    'Lang',
  };
  static const _fallbackFonts = {
    'Helv': 'Helvetica',
    'Helvetica': 'Helvetica',
    'TiRo': 'Times-Roman',
    'Cour': 'Courier',
    'ZaDb': 'ZapfDingbats',
    'Symb': 'Symbol',
  };
}

typedef _CopiedWidget = ({
  PdfCos original,
  PdfCosDict annotation,
  PdfCosRef reference,
  PdfCosDict body,
});

class _SourceForm {
  _SourceForm(this.store, this.body);

  final PdfCosStore store;
  final PdfCosDict body;
  final roots = <_SourceField>[];
  final widgetOwners = <PdfCos, _SourceField>{};
  final _seen = <PdfCosDict>{};
  bool get needAppearances =>
      store.deref(body['NeedAppearances']) is PdfCosBool &&
      (store.deref(body['NeedAppearances']) as PdfCosBool).value;

  static _SourceForm read(PdfFile source) {
    final store = source.store;
    final root = store.asDict(store.xref.trailer['Root']);
    final rawForm = store.deref(root?['AcroForm']);
    if (rawForm == null || rawForm is PdfCosNull) {
      return _SourceForm(store, PdfCosDict());
    }
    if (rawForm is! PdfCosDict) {
      throw UnsupportedError('The PDF AcroForm dictionary is malformed');
    }
    final form = _SourceForm(store, rawForm);
    if (_present(store, rawForm['XFA'])) {
      throw UnsupportedError('XFA forms cannot be organized');
    }
    final calculation = store.deref(rawForm['CO']);
    if (calculation != null &&
        calculation is! PdfCosNull &&
        (calculation is! PdfCosArray || calculation.items.isNotEmpty)) {
      throw UnsupportedError(
        'Forms with calculation actions cannot be organized',
      );
    }
    if ((pdfCosInt(store.deref(rawForm['SigFlags'])) ?? 0) != 0) {
      throw UnsupportedError('PDF signature fields cannot be organized');
    }
    final fields = store.deref(rawForm['Fields']);
    if (fields is! PdfCosArray) {
      throw UnsupportedError('The PDF AcroForm field tree is malformed');
    }
    form.roots.addAll(form._fields(fields, null, 0));
    return form;
  }

  List<_SourceField> _fields(
    PdfCosArray candidates,
    _SourceField? parent,
    int depth,
  ) {
    if (depth > 64) {
      throw UnsupportedError('The PDF AcroForm field tree is too deep');
    }
    final result = <_SourceField>[];
    final names = <String>{};
    for (final candidate in candidates.items) {
      final dictionary = store.asDict(candidate);
      final name = pdfCosText(store.deref(dictionary?['T']));
      if (dictionary == null ||
          name == null ||
          name.isEmpty ||
          name.contains('.') ||
          !names.add(name) ||
          !_seen.add(dictionary) ||
          _seen.length > 20000) {
        throw UnsupportedError('The PDF AcroForm field tree is malformed');
      }
      _checkPassive(dictionary);
      final field = _SourceField(this, dictionary, name, parent);
      result.add(field);
      final kids = store.deref(dictionary['Kids']);
      final isWidget =
          pdfCosName(store.deref(dictionary['Subtype'])) == 'Widget';
      if (isWidget) _widget(candidate, dictionary, field);
      if (kids != null && kids is! PdfCosNull && kids is! PdfCosArray) {
        throw UnsupportedError('The PDF AcroForm field tree is malformed');
      }
      var hasFieldChildren = false;
      if (kids is PdfCosArray && kids.items.isNotEmpty) {
        final widgetChildren = <PdfCos>[];
        final fieldChildren = <PdfCos>[];
        for (final child in kids.items) {
          final widget = store.asDict(child);
          if (widget == null) {
            throw UnsupportedError('The PDF AcroForm field tree is malformed');
          }
          if (pdfCosName(store.deref(widget['Subtype'])) == 'Widget' &&
              !_present(store, widget['T'])) {
            widgetChildren.add(child);
          } else {
            fieldChildren.add(child);
          }
        }
        if (isWidget ||
            (widgetChildren.isNotEmpty && fieldChildren.isNotEmpty)) {
          throw UnsupportedError('The PDF AcroForm field tree is malformed');
        }
        for (final child in widgetChildren) {
          _widget(child, store.asDict(child)!, field);
        }
        hasFieldChildren = fieldChildren.isNotEmpty;
        if (hasFieldChildren) {
          field.children.addAll(
            _fields(PdfCosArray(fieldChildren), field, depth + 1),
          );
        }
      }
      if (!hasFieldChildren) {
        final type = pdfCosName(field.inherited('FT'));
        if (type == 'Sig') {
          throw UnsupportedError('PDF signature fields cannot be organized');
        }
        if (type != 'Tx' && type != 'Btn' && type != 'Ch') {
          throw UnsupportedError('An AcroForm field type cannot be organized');
        }
      }
    }
    return result;
  }

  void _widget(PdfCos object, PdfCosDict dictionary, _SourceField field) {
    _checkPassive(dictionary);
    if (widgetOwners.containsKey(object) ||
        pdfCosRect(store.asArray(dictionary['Rect'])) == null) {
      throw UnsupportedError('The PDF AcroForm widget is malformed');
    }
    field.widgetIndices[object] = field.widgetIndices.length;
    widgetOwners[object] = field;
  }

  void _checkPassive(PdfCosDict dictionary) {
    if (_present(store, dictionary['A']) || _present(store, dictionary['AA'])) {
      throw UnsupportedError(
        'Forms with interactive actions cannot be organized',
      );
    }
    if (_present(store, dictionary['RV'])) {
      throw UnsupportedError('Rich text AcroForm fields cannot be organized');
    }
  }

  static bool _present(PdfCosStore store, PdfCos? item) {
    final value = store.deref(item);
    return value != null && value is! PdfCosNull;
  }
}

class _SourceField {
  _SourceField(this.form, this.body, this.name, this.parent);

  final _SourceForm form;
  final PdfCosDict body;
  final String name;
  final _SourceField? parent;
  final children = <_SourceField>[];
  final widgetIndices = <PdfCos, int>{};

  PdfCos? inherited(String key) {
    final own = form.store.deref(body[key]);
    return own == null || own is PdfCosNull ? parent?.inherited(key) : own;
  }
}
