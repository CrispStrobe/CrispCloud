import 'dart:math' as math;
import 'dart:typed_data';

import '../../opc/zip/deflate_codec.dart';
import '../../visual/drawingml_visual_io.dart';
import '../../visual/office_dib.dart';
import '../../visual/office_emf_bitmap.dart';
import '../../visual/office_media.dart';
import '../../visual/office_metafile.dart';
import '../../visual/office_visual.dart';
import '../model/sml_workbook.dart';
import 'biff_formula.dart';
import 'biff_shapes.dart';

/// A part of an old Office drawing, which can have others within it.
typedef _Part = ({int id, int instance, Uint8List data});

/// Where a chart lies on its sheet, and which of the objects it is there.
typedef BiffChartPlace = ({
  int object,
  int at,
  int col,
  int row,
  double x,
  double y,
  double width,
  double height,
  SmlDrawingMarker? end,
  String? moves,
});

/// The pictures and shapes of a BIFF8 file.
class BiffDrawings {
  /// [group] is the data of all MSODRAWINGGROUP records.
  BiffDrawings(Uint8List group) {
    for (final part in _parts(group)) {
      if (part.id != 0xF000) continue;
      for (final store in _parts(part.data).where((e) => e.id == 0xF001)) {
        for (final entry in _parts(store.data)) {
          _stored.add(_entry(entry));
        }
      }
    }
  }

  static const _maxPictures = 2000;
  static const _maxPictureBytes = 16 * 1024 * 1024;

  final List<_Part?> _stored = [];
  final Map<int, Uint8List?> _pictures = {};
  int _inflated = 0;

  /// Puts the pictures of [drawing], which is the data of all MSODRAWING
  /// records of [sheet], on the sheet, and tells where its [charts] are, which
  /// are the numbers of their objects.
  ///
  /// The shapes among the [objects] go to [shapes], each with the numbers of
  /// the drawings and charts that are under it.
  List<BiffChartPlace> read(
    Uint8List drawing,
    SmlWorksheet sheet, {
    Set<int> charts = const {},
    List<BiffObject> objects = const [],
    String? Function(int index)? color,
    List<({int drawings, int charts, String anchor})>? shapes,
  }) {
    _objects = 0;
    _known = objects;
    _color = color;
    _shapes = shapes;
    _charts = charts;
    final places = _places = [];
    for (final part in _parts(drawing)) {
      if (part.id != 0xF002) continue;
      for (final group in _parts(part.data)) {
        if (group.id == 0xF003) _group(group.data, sheet, null, 0);
      }
    }
    return places;
  }

  List<BiffObject> _known = const [];
  String? Function(int index)? _color;
  List<({int drawings, int charts, String anchor})>? _shapes;

  int _objects = 0;
  Set<int> _charts = const {};
  List<BiffChartPlace> _places = [];

  void _group(
    Uint8List data,
    SmlWorksheet sheet,
    ({math.Rectangle<double> space, math.Rectangle<double> place})? outer,
    int depth,
  ) {
    if (depth > 16) return;
    var inner = outer;
    for (final (index, part) in _parts(data).indexed) {
      if (sheet.drawings.length >= _maxPictures) return;
      if (part.id == 0xF003) {
        _group(part.data, sheet, inner, depth + 1);
      } else if (part.id == 0xF004) {
        final shape = _Shape(part.data);
        if (shape.hasObject) shape.object = _objects++;
        final place = switch (shape.child) {
          final child? when outer != null => _within(child, outer),
          _ => shape.placeOn(sheet),
        };
        if (index == 0) {
          // The first shape of a group is the group itself.
          final space = shape.space;
          if (space != null && place != null) {
            inner = (space: space, place: place);
          }
          continue;
        }
        if (inner != null && shape.child != null) {
          _add(shape, sheet, _within(shape.child!, inner));
        } else {
          _add(shape, sheet, place, markers: true);
        }
      }
    }
  }

  static math.Rectangle<double>? _within(
    math.Rectangle<double> child,
    ({math.Rectangle<double> space, math.Rectangle<double> place}) group,
  ) {
    final (:space, :place) = group;
    if (space.width <= 0 || space.height <= 0) return null;
    final (x, y) = (place.width / space.width, place.height / space.height);
    return math.Rectangle(
      place.left + (child.left - space.left) * x,
      place.top + (child.top - space.top) * y,
      child.width * x,
      child.height * y,
    );
  }

  void _add(
    _Shape shape,
    SmlWorksheet sheet,
    math.Rectangle<double>? place, {
    bool markers = false,
  }) {
    if (place == null || place.width < 0 || place.height < 0) return;
    if (shape.picture == 0 && !_charts.contains(shape.object)) {
      _addShape(shape, sheet, place, markers: markers);
      return;
    }
    if (place.width == 0 || place.height == 0) return;
    final (left, top) = (math.max(0.0, place.left), math.max(0.0, place.top));
    final (col, row) = (sheet.columnAt(left), sheet.rowAt(top));
    if (_charts.contains(shape.object)) {
      _places.add((
        object: shape.object,
        at: sheet.drawings.length,
        col: col,
        row: row,
        x: left - sheet.columnLeft(col),
        y: top - sheet.rowTop(row),
        width: place.width * 0.75,
        height: place.height * 0.75,
        end: markers ? shape.endOn(sheet) : null,
        moves: markers ? shape.moves : null,
      ));
      return;
    }
    final bytes = _picture(shape.picture);
    if (bytes == null) return;
    double crop(int property) =>
        ((shape.numbers[property] ?? 0).toSigned(32) / 65536).clamp(0, 0.99);
    sheet.drawings.add(
      SmlDrawing(
        visual: OfficeVisual(
          kind: OfficeVisualKind.picture,
          title: shape.name.isEmpty ? 'Picture' : shape.name,
          imageBytes: bytes,
          width: place.width * 0.75,
          height: place.height * 0.75,
          picture: PictureAdjust(
            cropTop: crop(0x0100),
            cropBottom: crop(0x0101),
            cropLeft: crop(0x0102),
            cropRight: crop(0x0103),
            altDescription: shape.description,
          ),
        ),
        col: col,
        row: row,
        offsetX: left - sheet.columnLeft(col),
        offsetY: top - sheet.rowTop(row),
        importedEndMarker: markers ? shape.endOn(sheet) : null,
        twoCellEditAs: markers ? shape.moves : null,
      ),
    );
  }

  void _addShape(
    _Shape shape,
    SmlWorksheet sheet,
    math.Rectangle<double> place, {
    required bool markers,
  }) {
    final object = shape.object < 0
        ? null
        : _known.elementAtOrNull(shape.object);
    final shapes = _shapes;
    if (object == null || shapes == null || shapes.length >= _maxPictures) {
      return;
    }
    final (left, top) = (math.max(0.0, place.left), math.max(0.0, place.top));
    SmlDrawingMarker at(double x, double y) {
      final (col, row) = (sheet.columnAt(x), sheet.rowAt(y));
      return (
        col: col,
        row: row,
        colEmu: DrawingmlVisualIo.pixelsToEmu(x - sheet.columnLeft(col)),
        rowEmu: DrawingmlVisualIo.pixelsToEmu(y - sheet.rowTop(row)),
      );
    }

    final anchor =
        BiffShape(
          kind: shape.kind,
          flags: shape.flags,
          numbers: shape.numbers,
          arrays: shape.arrays,
          name: shape.name,
          description: shape.description,
          object: object,
          color: _color ?? (_) => null,
        ).anchor(
          // Pictures and charts have numbers from two on.
          10000 + shapes.length,
          at(left, top),
          (markers ? shape.endOn(sheet) : null) ??
              at(place.left + place.width, place.top + place.height),
          place.width,
          place.height,
          moves: markers ? shape.moves : null,
        );
    if (anchor != null) {
      shapes.add((
        drawings: sheet.drawings.length,
        charts: _places.length,
        anchor: anchor,
      ));
    }
  }

  static _Part? _entry(_Part part) {
    if (part.id != 0xF007) return part;
    // The kinds for Windows and the Mac, a checksum, the size, how often it is
    // used, and the length of a name before the picture itself.
    if (part.data.length < 36) return null;
    final start = 36 + part.data[33];
    if (start > part.data.length) return null;
    return _parts(Uint8List.sublistView(part.data, start)).firstOrNull;
  }

  /// The picture with this number, which starts at one.
  Uint8List? _picture(int number) {
    if (number < 1 || number > _stored.length) return null;
    return _pictures.putIfAbsent(number, () {
      final part = _stored[number - 1];
      if (part == null) return null;
      // One checksum of 16 bytes or two, which the instance tells apart.
      final sums = switch (part.id) {
        0xF01D || 0xF02A => part.instance == 0x46B || part.instance == 0x6E3,
        0xF01E => part.instance == 0x6E1,
        0xF01F => part.instance == 0x7A9,
        0xF029 => part.instance == 0x6E5,
        0xF01A => part.instance == 0x3D5,
        0xF01B => part.instance == 0x217,
        _ => null,
      };
      if (sums == null) return null;
      var start = sums ? 32 : 16;
      final data = part.data;
      if (part.id != 0xF01A && part.id != 0xF01B) {
        start++; // the tag
        if (data.length <= start) return null;
        final bytes = Uint8List.fromList(Uint8List.sublistView(data, start));
        // Other programs do not know bitmaps without the head of their file.
        if (part.id == 0xF01F) return OfficeDib.decode(bytes)?.png();
        return switch (OfficeMedia.of(bytes)) {
          OfficeMedia.png || OfficeMedia.jpeg => bytes,
          OfficeMedia.tiff => OfficeMedia.asPng(bytes),
          _ => null,
        };
      }
      if (data.length < start + 36) return null;
      final frame = ByteData.sublistView(data, start + 4, start + 20);
      final size = ByteData.sublistView(data).getUint32(start, Endian.little);
      final packed = data[start + 32] == 0;
      start += 34;
      if (size > _maxPictureBytes ||
          (_inflated += size) > 4 * _maxPictureBytes) {
        return null;
      }
      final bytes = packed
          ? RawDeflate.inflate(
              // After the two bytes that say how it is packed.
              Uint8List.sublistView(data, start + 2),
              maxOutputBytes: size,
            )
          : Uint8List.fromList(Uint8List.sublistView(data, start));
      if (part.id == 0xF01A) {
        return OfficeEmfBitmap.hasSignature(bytes) ? bytes : null;
      }
      return OfficeMetafile.isWmf(bytes)
          ? OfficeMetafile.framed(bytes, [
              for (var i = 0; i < 4; i++) frame.getInt32(4 * i, Endian.little),
            ])
          : null;
    });
  }

  static Iterable<_Part> _parts(Uint8List data) sync* {
    final view = ByteData.sublistView(data);
    var pos = 0;
    while (pos + 8 <= data.length) {
      final head = view.getUint16(pos, Endian.little);
      final id = view.getUint16(pos + 2, Endian.little);
      final length = view.getUint32(pos + 4, Endian.little);
      pos += 8;
      final end = math.min(pos + length, data.length);
      yield (
        id: id,
        instance: head >> 4,
        data: Uint8List.sublistView(data, pos, end),
      );
      pos = end;
    }
  }
}

/// A shape with where it is and which picture it shows.
class _Shape {
  _Shape(Uint8List data) {
    for (final part in BiffDrawings._parts(data)) {
      final bytes = BiffBytes(part.data);
      math.Rectangle<double> rectangle() {
        final [left, top, right, bottom] = [
          for (var i = 0; i < 4; i++) bytes.u32().toSigned(32).toDouble(),
        ];
        return math.Rectangle(left, top, right - left, bottom - top);
      }

      switch (part.id) {
        case 0xF00A when bytes.remaining >= 8:
          kind = part.instance;
          bytes.u32();
          flags = bytes.u32();
        case 0xF009 when bytes.remaining >= 16:
          space = rectangle();
        case 0xF00F when bytes.remaining >= 16:
          child = rectangle();
        case 0xF010 when bytes.remaining >= 18:
          _anchor = [for (var i = 0; i < 9; i++) bytes.u16()];
        case 0xF011:
          hasObject = true;
        case 0xF00B when bytes.remaining >= part.instance * 6:
          _properties(bytes, part.instance);
      }
    }
  }

  /// The numbers that the shapes of a group count in.
  math.Rectangle<double>? space;

  /// The place within a group.
  math.Rectangle<double>? child;

  /// Whether an OBJ record belongs to this shape, and which one.
  bool hasObject = false;
  int object = -1;

  /// What it is, and how it is turned over.
  int kind = 0;
  int flags = 0;

  List<int>? _anchor;
  final Map<int, int> numbers = {};

  /// The properties that are lists.
  final Map<int, Uint8List> arrays = {};
  String name = '';
  String description = '';

  int get picture => numbers[0x0104] ?? 0;

  /// What happens to the picture when its cells change.
  String? get moves => switch (_anchor?.first) {
    0 => 'twoCell',
    2 => 'oneCell',
    3 => 'absolute',
    _ => null,
  };

  void _properties(BiffBytes bytes, int count) {
    // Those with a text have only its length here, and the text after all.
    final long = <(int, int)>[];
    for (var i = 0; i < count; i++) {
      final id = bytes.u16();
      final value = bytes.u32();
      if (id & 0x8000 != 0) {
        long.add((id & 0x3FFF, value));
      } else {
        numbers[id & 0x3FFF] = value;
      }
    }
    for (var (id, length) in long) {
      const lists = {
        0x0145,
        0x0146,
        0x0151,
        0x0155,
        0x0156,
        0x0157,
        0x0197,
        0x01CF,
      };
      if (lists.contains(id) && bytes.remaining >= 6) {
        // Some have the length without that of the head.
        final head = BiffBytes(
          Uint8List.sublistView(bytes.data, bytes.pos, bytes.pos + 6),
        );
        final count = head.u16();
        head.u16();
        final size = switch (head.u16()) {
          0xFFF0 => 4,
          final size => size,
        };
        if (length > 0 && length == count * size) length += 6;
      }
      if (length > bytes.remaining) return;
      if (lists.contains(id)) {
        arrays[id] = bytes.take(length);
        continue;
      }
      final data = BiffBytes(bytes.take(length));
      if (id != 0x0380 && id != 0x0381) continue;
      final text = String.fromCharCodes([
        for (var i = 0; i < length ~/ 2; i++) data.u16(),
      ]).replaceAll('\u0000', '');
      if (id == 0x0380) name = text;
      if (id == 0x0381) description = text;
    }
  }

  static double _x(SmlWorksheet sheet, int col, int part) =>
      sheet.columnLeft(col) +
      (sheet.columnLeft(col + 1) - sheet.columnLeft(col)) *
          math.min(part, 1024) /
          1024;

  static double _y(SmlWorksheet sheet, int row, int part) {
    final offsets = sheet.rowOffsets();
    final top = offsets.offset(row);
    return top + (offsets.offset(row + 1) - top) * math.min(part, 256) / 256;
  }

  math.Rectangle<double>? placeOn(SmlWorksheet sheet) {
    final anchor = _anchor;
    if (anchor == null) return null;
    final [_, left, dx, top, dy, right, dx2, bottom, dy2] = anchor;
    final (x, y) = (_x(sheet, left, dx), _y(sheet, top, dy));
    return math.Rectangle(
      x,
      y,
      _x(sheet, right, dx2) - x,
      _y(sheet, bottom, dy2) - y,
    );
  }

  SmlDrawingMarker? endOn(SmlWorksheet sheet) {
    final anchor = _anchor;
    if (anchor == null) return null;
    final [_, _, _, _, _, col, dx, row, dy] = anchor;
    return (
      col: col,
      row: row,
      colEmu: DrawingmlVisualIo.pixelsToEmu(
        _x(sheet, col, dx) - sheet.columnLeft(col),
      ),
      rowEmu: DrawingmlVisualIo.pixelsToEmu(
        _y(sheet, row, dy) - sheet.rowTop(row),
      ),
    );
  }
}
