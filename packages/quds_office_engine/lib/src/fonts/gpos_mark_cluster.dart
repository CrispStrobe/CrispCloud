/// OpenType `GPOS` placement of the combining marks on one base letter.
library;

import 'dart:typed_data';

import 'sfnt_parser.dart';

/// Places every mark of a letter together, as the font's own rules ask.
///
/// A vowel sign and an accent often share the space under one Hebrew letter,
/// and an Arabic vowel sits on the shadda below it. The font states this with
/// mark-to-mark and contextual lookups, so one mark cannot be placed without
/// looking at its neighbors. Lookup types 1 and 4 to 9 of the `mark`, `mkmk`,
/// `abvm` and `blwm` features are applied; kerning between letters is not.
class GposMarkCluster {
  GposMarkCluster._(this._gpos, this._gdef, this._lookupList, this._lookups);

  static const int _maxLookups = 4096;
  static const int _maxSubtables = 4096;
  static const int _maxDepth = 6;
  static const int _maxMarks = 32;
  static const Set<int> _features = <int>{
    0x6d61726b, // mark
    0x6d6b6d6b, // mkmk
    0x6162766d, // abvm
    0x626c776d, // blwm
  };

  final ByteData _gpos;
  final _Gdef _gdef;
  final int _lookupList;
  final List<int> _lookups;
  final Map<int, _Lookup> _parsed = <int, _Lookup>{};

  static final Expando<GposMarkCluster> _cache = Expando<GposMarkCluster>();

  /// Cached parse of [font]. Empty when it has no usable mark features.
  static GposMarkCluster of(SfntFont font) => _cache[font] ??= parse(font);

  static GposMarkCluster parse(SfntFont font) {
    final empty = GposMarkCluster._(
      ByteData(0),
      const _Gdef.none(),
      0,
      const <int>[],
    );
    if (!font.hasTable('GPOS')) return empty;
    try {
      final data = ByteData.sublistView(font.tableBytes('GPOS'));
      if (data.getUint16(0) != 1) return empty;
      final featureList = data.getUint16(6);
      final lookupList = data.getUint16(8);
      final lookupCount = data.getUint16(lookupList);
      if (lookupCount > _maxLookups) return empty;
      final used = <int>{};
      final featureCount = data.getUint16(featureList);
      for (var i = 0; i < featureCount; i++) {
        final record = featureList + 2 + i * 6;
        if (!_features.contains(data.getUint32(record))) continue;
        final feature = featureList + data.getUint16(record + 4);
        final count = data.getUint16(feature + 2);
        for (var k = 0; k < count; k++) {
          final lookup = data.getUint16(feature + 4 + k * 2);
          if (lookup < lookupCount) used.add(lookup);
        }
      }
      return GposMarkCluster._(
        data,
        font.hasTable('GDEF')
            ? _Gdef.parse(ByteData.sublistView(font.tableBytes('GDEF')))
            : const _Gdef.none(),
        lookupList,
        used.toList()..sort(),
      );
    } on Object {
      return empty;
    }
  }

  /// True when the font has no rule that places a mark.
  bool get isEmpty => _lookups.isEmpty;

  /// Font-unit offset of each of [marks] from the origin of [base].
  ///
  /// [codePoints] gives the character of each mark and decides the order in
  /// which the rules see them. [components] tells, for a ligature base, which
  /// letter of the ligature carries the mark. An entry is null when no rule
  /// placed that mark. Results are in the order of [marks].
  List<({int x, int y})?> place(
    int base,
    List<int> marks, {
    required List<int> codePoints,
    List<int>? components,
  }) {
    final none = List<({int x, int y})?>.filled(marks.length, null);
    if (_lookups.isEmpty || base == 0 || marks.length > _maxMarks) return none;
    final order = markOrder(codePoints);
    final run = _Run(
      <int>[base, for (final index in order) marks[index]],
      <int>[0, for (final index in order) components?[index] ?? 0],
    );
    try {
      for (final index in _lookups) {
        final lookup = _lookupAt(index);
        for (var at = 0; at < run.length; at++) {
          if (!_skips(run.glyphs[at], lookup)) _apply(lookup, run, at, 0);
        }
      }
    } on RangeError {
      return none;
    }
    for (var at = 1; at < run.length; at++) {
      final parent = run.parent[at];
      if (parent < 0) continue;
      run.x[at] += run.x[parent];
      run.y[at] += run.y[parent];
      none[order[at - 1]] = (x: run.x[at], y: run.y[at]);
    }
    return none;
  }

  /// Indexes of [codePoints] in the order OpenType rules expect marks: sorted
  /// by combining class, with the Hebrew and Arabic points in the order fonts
  /// are built for (dots, dagesh, vowel, accent; shadda before its vowel).
  static List<int> markOrder(List<int> codePoints) {
    final order = List<int>.generate(codePoints.length, (index) => index);
    if (order.length < 2) return order;
    final classes = <int>[for (final cp in codePoints) _markClass(cp)];
    for (var i = 1; i < order.length; i++) {
      final item = order[i];
      var at = i;
      while (classes[item] != 0 &&
          at > 0 &&
          classes[order[at - 1]] > classes[item]) {
        order[at] = order[at - 1];
        at--;
      }
      order[at] = item;
    }
    // Patah or qamats, then sheva or hiriq, then meteg or a low accent: the
    // form of "Jerusalem" in the Bible. The accent belongs to the first vowel.
    for (var i = 2; i < order.length; i++) {
      final first = classes[order[i - 2]];
      final second = classes[order[i - 1]];
      final third = classes[order[i]];
      if ((first == 20 || first == 21) &&
          (second == 22 || second == 23) &&
          (third == 25 || third == 220)) {
        final item = order[i - 1];
        order[i - 1] = order[i];
        order[i] = item;
        break;
      }
    }
    return order;
  }

  /// Unicode combining class, renumbered inside Hebrew (10 to 26) and Arabic
  /// (27 to 35) the way OpenType shaping engines do it.
  static int _markClass(int cp) {
    if (cp >= 0x05b0 && cp <= 0x05c2) {
      return const <int>[
        // sheva, three hatafs, hiriq, tsere, segol, patah, qamats, holam
        22, 15, 16, 17, 23, 18, 19, 20, 21, 14, 14, 24, 12, 25, 0, 13, 0, 10,
        11,
      ][cp - 0x05b0];
    }
    if (cp >= 0x0591 && cp <= 0x05af) {
      return switch (cp) {
        0x0591 || 0x0596 || 0x059b || 0x05aa => 220,
        >= 0x05a2 && <= 0x05a7 => 220,
        0x059a || 0x05ad => 222,
        0x05ae => 228,
        _ => 230,
      };
    }
    if (cp >= 0x064b && cp <= 0x0652) {
      return const <int>[28, 29, 30, 31, 32, 33, 27, 34][cp - 0x064b];
    }
    return switch (cp) {
      0x05c4 => 230,
      0x05c5 => 220,
      0x05c7 => 21,
      0xfb1e => 26,
      0x0670 => 35,
      0x0711 => 36,
      0x034f => 0,
      0x0655 || 0x0656 || 0x065c || 0x065f => 220,
      0x06e3 || 0x06ea || 0x06ed || 0x08d3 || 0x08e3 => 220,
      0x0731 || 0x0734 || 0x0742 || 0x0744 || 0x0746 || 0x0748 => 220,
      >= 0x0737 && <= 0x0739 || >= 0x073b && <= 0x073c || 0x073e => 220,
      0x0345 => 240,
      0x0327 || 0x0328 || 0x0321 || 0x0322 => 202,
      0x031b => 216,
      >= 0x0334 && <= 0x0338 => 1,
      >= 0x0316 && <= 0x0319 || >= 0x031c && <= 0x0320 => 220,
      >= 0x0323 && <= 0x0326 || >= 0x0329 && <= 0x0333 => 220,
      >= 0x0339 && <= 0x033c || >= 0x0347 && <= 0x0349 => 220,
      0x034d || 0x034e || >= 0x0353 && <= 0x0356 => 220,
      _ => 230,
    };
  }

  _Lookup _lookupAt(int index) => _parsed.putIfAbsent(index, () {
    final at = _lookupList + _gpos.getUint16(_lookupList + 2 + index * 2);
    var type = _gpos.getUint16(at);
    final flag = _gpos.getUint16(at + 2);
    final count = _gpos.getUint16(at + 4);
    if (count > _maxSubtables) return const _Lookup(0, 0, null, <int>[]);
    final subtables = <int>[
      for (var i = 0; i < count; i++) at + _gpos.getUint16(at + 6 + i * 2),
    ];
    if (type == 9) {
      for (var i = 0; i < count; i++) {
        type = _gpos.getUint16(subtables[i] + 2);
        subtables[i] += _gpos.getUint32(subtables[i] + 4);
      }
    }
    return _Lookup(
      type,
      flag,
      flag & 0x10 == 0 ? null : _gpos.getUint16(at + 6 + count * 2),
      subtables,
    );
  });

  bool _skips(int glyph, _Lookup lookup, {bool keepClasses = false}) {
    final kind = _gdef.glyphClass(glyph);
    if (!keepClasses &&
        ((lookup.flag & 2 != 0 && kind == 1) ||
            (lookup.flag & 4 != 0 && kind == 2) ||
            (lookup.flag & 8 != 0 && kind == 3))) {
      return true;
    }
    if (kind != 3) return false;
    final filter = lookup.markFilter;
    if (filter != null) return !_gdef.isInMarkSet(filter, glyph);
    final wanted = lookup.flag >> 8;
    return wanted != 0 && _gdef.markAttachClass(glyph) != wanted;
  }

  bool _apply(_Lookup lookup, _Run run, int at, int depth) {
    if (depth > _maxDepth) return false;
    for (final sub in lookup.subtables) {
      final done = switch (lookup.type) {
        1 => _adjust(sub, run, at),
        4 => _toBase(sub, run, at),
        5 => _toLigature(sub, run, at),
        6 => _toMark(sub, lookup, run, at),
        7 => _context(sub, lookup, run, at, depth, chained: false),
        8 => _context(sub, lookup, run, at, depth, chained: true),
        _ => false,
      };
      if (done) return true;
    }
    return false;
  }

  bool _adjust(int sub, _Run run, int at) {
    final index = _coverage(_gpos, sub + _gpos.getUint16(sub + 2), run, at);
    if (index < 0) return false;
    final format = _gpos.getUint16(sub + 4);
    var size = 0;
    for (var bits = format; bits != 0; bits >>= 1) {
      size += (bits & 1) * 2;
    }
    var value = _gpos.getUint16(sub) == 1 ? sub + 6 : sub + 8 + index * size;
    if (format & 1 != 0) {
      run.x[at] += _gpos.getInt16(value);
      value += 2;
    }
    if (format & 2 != 0) run.y[at] += _gpos.getInt16(value);
    return true;
  }

  bool _toBase(int sub, _Run run, int at) {
    if (at == 0) return false;
    final mark = _coverage(_gpos, sub + _gpos.getUint16(sub + 2), run, at);
    if (mark < 0) return false;
    var base = at - 1;
    while (base > 0 && _gdef.glyphClass(run.glyphs[base]) == 3) {
      base--;
    }
    final index = _coverage(_gpos, sub + _gpos.getUint16(sub + 4), run, base);
    if (index < 0) return false;
    final classes = _gpos.getUint16(sub + 6);
    final bases = sub + _gpos.getUint16(sub + 10);
    if (index >= _gpos.getUint16(bases)) return false;
    return _attach(
      run,
      at,
      base,
      marks: sub + _gpos.getUint16(sub + 8),
      mark: mark,
      classes: classes,
      anchors: bases + 2 + index * classes * 2,
      origin: bases,
    );
  }

  bool _toLigature(int sub, _Run run, int at) {
    if (at == 0) return false;
    final mark = _coverage(_gpos, sub + _gpos.getUint16(sub + 2), run, at);
    if (mark < 0) return false;
    var base = at - 1;
    while (base > 0 && _gdef.glyphClass(run.glyphs[base]) == 3) {
      base--;
    }
    final index = _coverage(_gpos, sub + _gpos.getUint16(sub + 4), run, base);
    if (index < 0) return false;
    final classes = _gpos.getUint16(sub + 6);
    final ligatures = sub + _gpos.getUint16(sub + 10);
    if (index >= _gpos.getUint16(ligatures)) return false;
    final ligature = ligatures + _gpos.getUint16(ligatures + 2 + index * 2);
    final parts = _gpos.getUint16(ligature);
    if (parts == 0) return false;
    final part = run.components[at].clamp(0, parts - 1);
    return _attach(
      run,
      at,
      base,
      marks: sub + _gpos.getUint16(sub + 8),
      mark: mark,
      classes: classes,
      anchors: ligature + 2 + part * classes * 2,
      origin: ligature,
    );
  }

  bool _toMark(int sub, _Lookup lookup, _Run run, int at) {
    final mark = _coverage(_gpos, sub + _gpos.getUint16(sub + 2), run, at);
    if (mark < 0) return false;
    var below = at - 1;
    while (below >= 0 && _skips(run.glyphs[below], lookup, keepClasses: true)) {
      below--;
    }
    if (below < 0 ||
        _gdef.glyphClass(run.glyphs[below]) != 3 ||
        run.components[below] != run.components[at]) {
      return false;
    }
    final index = _coverage(_gpos, sub + _gpos.getUint16(sub + 4), run, below);
    if (index < 0) return false;
    final classes = _gpos.getUint16(sub + 6);
    final marks = sub + _gpos.getUint16(sub + 10);
    if (index >= _gpos.getUint16(marks)) return false;
    return _attach(
      run,
      at,
      below,
      marks: sub + _gpos.getUint16(sub + 8),
      mark: mark,
      classes: classes,
      anchors: marks + 2 + index * classes * 2,
      origin: marks,
    );
  }

  bool _attach(
    _Run run,
    int at,
    int parent, {
    required int marks,
    required int mark,
    required int classes,
    required int anchors,
    required int origin,
  }) {
    if (mark >= _gpos.getUint16(marks)) return false;
    final markClass = _gpos.getUint16(marks + 2 + mark * 4);
    if (markClass >= classes) return false;
    final offset = _gpos.getUint16(anchors + markClass * 2);
    if (offset == 0) return false;
    final own = marks + _gpos.getUint16(marks + 4 + mark * 4);
    final other = origin + offset;
    run.x[at] = _gpos.getInt16(other + 2) - _gpos.getInt16(own + 2);
    run.y[at] = _gpos.getInt16(other + 4) - _gpos.getInt16(own + 4);
    run.parent[at] = parent;
    return true;
  }

  /// Contextual (type 7) and chained contextual (type 8) positioning.
  bool _context(
    int sub,
    _Lookup lookup,
    _Run run,
    int at,
    int depth, {
    required bool chained,
  }) {
    final format = _gpos.getUint16(sub);
    if (format == 3) {
      var cursor = sub + 2;
      List<int> offsets(int count) {
        final list = <int>[
          for (var i = 0; i < count; i++) sub + _gpos.getUint16(cursor + i * 2),
        ];
        cursor += count * 2;
        return list;
      }

      int next() {
        cursor += 2;
        return _gpos.getUint16(cursor - 2);
      }

      bool covers(int table, int glyph) =>
          _coverageIndex(_gpos, table, glyph) >= 0;
      var records = 0;
      var before = const <int>[];
      var after = const <int>[];
      final List<int> input;
      if (chained) {
        before = offsets(next());
        input = offsets(next());
        after = offsets(next());
        records = next();
      } else {
        final count = next();
        records = next();
        input = offsets(count);
      }
      return _match(
        lookup,
        run,
        at,
        depth, //
        before: before,
        input: input,
        after: after,
        beforeTest: covers,
        inputTest: covers,
        afterTest: covers,
        records: records,
        recordsAt: cursor,
      );
    }
    if (format != 1 && format != 2) return false;
    final covered = _coverage(_gpos, sub + _gpos.getUint16(sub + 2), run, at);
    if (covered < 0) return false;
    bool same(int wanted, int glyph) => wanted == glyph;
    var beforeTest = same;
    var inputTest = same;
    var afterTest = same;
    var set = covered;
    var sets = sub + 4;
    if (format == 2) {
      bool Function(int, int) classTest(int field) {
        final table = sub + _gpos.getUint16(field);
        return (wanted, glyph) => _classOf(_gpos, table, glyph) == wanted;
      }

      if (chained) {
        beforeTest = classTest(sub + 4);
        inputTest = classTest(sub + 6);
        afterTest = classTest(sub + 8);
        set = _classOf(_gpos, sub + _gpos.getUint16(sub + 6), run.glyphs[at]);
        sets = sub + 10;
      } else {
        inputTest = classTest(sub + 4);
        set = _classOf(_gpos, sub + _gpos.getUint16(sub + 4), run.glyphs[at]);
        sets = sub + 6;
      }
    }
    if (set >= _gpos.getUint16(sets)) return false;
    final setOffset = _gpos.getUint16(sets + 2 + set * 2);
    if (setOffset == 0) return false;
    final rules = sub + setOffset;
    final count = _gpos.getUint16(rules);
    for (var i = 0; i < count; i++) {
      var cursor = rules + _gpos.getUint16(rules + 2 + i * 2);
      int next() {
        cursor += 2;
        return _gpos.getUint16(cursor - 2);
      }

      List<int> values(int count) => <int>[
        for (var k = 0; k < count; k++) next(),
      ];

      var before = const <int>[];
      var after = const <int>[];
      final List<int> input;
      final int records;
      // The first input value is implied: coverage or class already chose it.
      if (chained) {
        before = values(next());
        input = values(next() - 1);
        after = values(next());
        records = next();
      } else {
        final length = next();
        records = next();
        input = values(length - 1);
      }
      if (_match(
        lookup,
        run,
        at,
        depth, //
        before: before,
        input: <int>[-1, ...input],
        after: after,
        beforeTest: beforeTest,
        inputTest: inputTest,
        afterTest: afterTest,
        records: records,
        recordsAt: cursor,
      )) {
        return true;
      }
    }
    return false;
  }

  bool _match(
    _Lookup lookup,
    _Run run,
    int at,
    int depth, {
    required List<int> before,
    required List<int> input,
    required List<int> after,
    required bool Function(int, int) beforeTest,
    required bool Function(int, int) inputTest,
    required bool Function(int, int) afterTest,
    required int records,
    required int recordsAt,
  }) {
    if (input.isEmpty) return false;
    int step(int from, int by) {
      var next = from + by;
      while (next >= 0 &&
          next < run.length &&
          _skips(run.glyphs[next], lookup)) {
        next += by;
      }
      return next >= 0 && next < run.length ? next : -1;
    }

    final matched = <int>[at];
    if (input.first >= 0 && !inputTest(input.first, run.glyphs[at])) {
      return false;
    }
    for (final wanted in input.skip(1)) {
      final next = step(matched.last, 1);
      if (next < 0 || !inputTest(wanted, run.glyphs[next])) return false;
      matched.add(next);
    }
    var cursor = at;
    for (final wanted in before) {
      cursor = step(cursor, -1);
      if (cursor < 0 || !beforeTest(wanted, run.glyphs[cursor])) return false;
    }
    cursor = matched.last;
    for (final wanted in after) {
      cursor = step(cursor, 1);
      if (cursor < 0 || !afterTest(wanted, run.glyphs[cursor])) return false;
    }
    for (var i = 0; i < records; i++) {
      final index = _gpos.getUint16(recordsAt + i * 4);
      final nested = _gpos.getUint16(recordsAt + 2 + i * 4);
      if (index >= matched.length || nested >= _gpos.getUint16(_lookupList)) {
        continue;
      }
      _apply(_lookupAt(nested), run, matched[index], depth + 1);
    }
    return true;
  }

  static int _coverage(ByteData data, int table, _Run run, int at) =>
      _coverageIndex(data, table, run.glyphs[at]);

  static int _coverageIndex(ByteData data, int at, int glyph) {
    final format = data.getUint16(at);
    var low = 0;
    var high = data.getUint16(at + 2) - 1;
    while (low <= high) {
      final middle = (low + high) >> 1;
      if (format == 1) {
        final value = data.getUint16(at + 4 + middle * 2);
        if (value == glyph) return middle;
        value < glyph ? low = middle + 1 : high = middle - 1;
      } else if (format == 2) {
        final range = at + 4 + middle * 6;
        final start = data.getUint16(range);
        if (glyph < start) {
          high = middle - 1;
        } else if (glyph > data.getUint16(range + 2)) {
          low = middle + 1;
        } else {
          return data.getUint16(range + 4) + glyph - start;
        }
      } else {
        return -1;
      }
    }
    return -1;
  }

  static int _classOf(ByteData data, int at, int glyph) {
    final format = data.getUint16(at);
    if (format == 1) {
      final index = glyph - data.getUint16(at + 2);
      return index >= 0 && index < data.getUint16(at + 4)
          ? data.getUint16(at + 6 + index * 2)
          : 0;
    }
    if (format != 2) return 0;
    var low = 0;
    var high = data.getUint16(at + 2) - 1;
    while (low <= high) {
      final middle = (low + high) >> 1;
      final range = at + 4 + middle * 6;
      if (glyph < data.getUint16(range)) {
        high = middle - 1;
      } else if (glyph > data.getUint16(range + 2)) {
        low = middle + 1;
      } else {
        return data.getUint16(range + 4);
      }
    }
    return 0;
  }
}

class _Lookup {
  const _Lookup(this.type, this.flag, this.markFilter, this.subtables);

  final int type;
  final int flag;
  final int? markFilter;
  final List<int> subtables;
}

class _Run {
  _Run(this.glyphs, this.components)
    : x = Int32List(glyphs.length),
      y = Int32List(glyphs.length),
      parent = List<int>.filled(glyphs.length, -1);

  final List<int> glyphs;
  final List<int> components;
  final Int32List x;
  final Int32List y;
  final List<int> parent;

  int get length => glyphs.length;
}

/// Glyph classes that decide which glyphs a lookup passes over.
class _Gdef {
  const _Gdef.none()
    : _data = null,
      _classes = 0,
      _attachClasses = 0,
      _markSets = 0;
  _Gdef._(this._data, this._classes, this._attachClasses, this._markSets);

  factory _Gdef.parse(ByteData data) => _Gdef._(
    data,
    data.getUint16(4),
    data.getUint16(10),
    data.getUint16(0) == 1 && data.getUint16(2) >= 2 ? data.getUint16(12) : 0,
  );

  final ByteData? _data;
  final int _classes;
  final int _attachClasses;
  final int _markSets;

  /// 1 base, 2 ligature, 3 mark, 4 component, 0 unknown.
  int glyphClass(int glyph) =>
      _classes == 0 ? 0 : GposMarkCluster._classOf(_data!, _classes, glyph);

  int markAttachClass(int glyph) => _attachClasses == 0
      ? 0
      : GposMarkCluster._classOf(_data!, _attachClasses, glyph);

  bool isInMarkSet(int set, int glyph) {
    final data = _data;
    if (data == null || _markSets == 0) return false;
    if (set >= data.getUint16(_markSets + 2)) return false;
    final coverage = _markSets + data.getUint32(_markSets + 4 + set * 4);
    return GposMarkCluster._coverageIndex(data, coverage, glyph) >= 0;
  }
}
