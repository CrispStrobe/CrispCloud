// STL decoding is adapted from Brickwright CAD's BSD-3-Clause files.ts.
// Copyright (c) 2026 Christian Ströbele (CrispStrobe).
// Modified for bounded Dart decoding and portable read-only previews.
// See docs/third-party/brickwright-cad/ for attribution and scope.
import 'dart:convert';
import 'dart:typed_data';

import 'package:quds_office_engine/quds_office_engine.dart' show ZipReader;
import 'package:xml/xml.dart';
import 'package:xml/xml_events.dart';

const meshPreviewByteLimit = 16 * 1024 * 1024;

/// Any binary STL within the byte limit; compact or repeated 3MF meshes stop
/// here.
const meshPreviewTriangleLimit = 350000;
const meshPreviewTriangleLimitMessage =
    '3D preview is limited to 350,000 triangles.';
const _core = 'http://schemas.microsoft.com/3dmanufacturing/core/2015/02';
const _production =
    'http://schemas.microsoft.com/3dmanufacturing/production/2015/06';

/// Expanded triangles, in millimetres for 3MF; STL carries no unit metadata.
class PreviewMesh {
  PreviewMesh(this.positions, {required this.format, required this.unit});
  final Float64List positions;
  final String format;

  /// Null when the file format has no unit.
  final String? unit;
  int get triangleCount => positions.length ~/ 9;
}

/// Growing list of unboxed coordinates: large models stay within a few times
/// their file size.
class _Coordinates {
  Float64List _values = Float64List(9 * 64);
  int length = 0;

  void add(double value) {
    if (length == _values.length) {
      _values = Float64List(length * 2)..setAll(0, _values);
    }
    _values[length++] = value;
  }

  Float64List take() => Float64List.sublistView(_values, 0, length);
}

Never _invalid(String message) => throw FormatException(message);

double _number(String? value) {
  final n = double.tryParse(value ?? '');
  if (n == null || !n.isFinite || n.abs() > 1e9) {
    _invalid('Invalid or excessive model coordinate.');
  }
  return n;
}

PreviewMesh decodePreviewMesh(Uint8List bytes, {required String filename}) {
  if (bytes.length > meshPreviewByteLimit) {
    _invalid('3D preview is limited to 16 MiB.');
  }
  if (filename.toLowerCase().endsWith('.3mf') ||
      (bytes.length >= 4 && bytes[0] == 0x50 && bytes[1] == 0x4b)) {
    return _threeMf(bytes);
  }
  return _stl(bytes);
}

PreviewMesh _stl(Uint8List bytes) {
  final view = ByteData.sublistView(bytes);
  final count = bytes.length >= 84 ? view.getUint32(80, Endian.little) : 0;
  final values = _Coordinates();
  void add(double value) {
    if (!value.isFinite || value.abs() > 1e9) {
      _invalid('Invalid STL coordinate.');
    }
    values.add(value);
    if (values.length > meshPreviewTriangleLimit * 9) {
      _invalid(meshPreviewTriangleLimitMessage);
    }
  }

  // A binary STL may start with "solid"; its exact byte count takes priority.
  if (count > 0 && bytes.length == 84 + count * 50) {
    if (count > meshPreviewTriangleLimit) {
      _invalid(meshPreviewTriangleLimitMessage);
    }
    for (var i = 0; i < count; i++) {
      for (var j = 0; j < 9; j++) {
        add(view.getFloat32(84 + i * 50 + 12 + j * 4, Endian.little));
      }
    }
  } else {
    final text = utf8.decode(bytes);
    final tokens = RegExp(r'\S+')
        .allMatches(text)
        .map((m) => m.group(0)!)
        .iterator;
    String next() {
      if (!tokens.moveNext()) _invalid('Truncated ASCII STL.');
      return tokens.current;
    }

    if (next() != 'solid') _invalid('Not a binary or ASCII STL.');
    // Solid names are arbitrary text to the end of the first line.
    final firstLine = text.indexOf('\n');
    if (firstLine < 0) _invalid('Missing STL facets.');
    final body = RegExp(r'\S+')
        .allMatches(text.substring(firstLine + 1))
        .map((m) => m.group(0)!)
        .iterator;
    String take() {
      if (!body.moveNext()) _invalid('Truncated ASCII STL.');
      return body.current;
    }

    void expect(String word) {
      if (take() != word) _invalid('Malformed ASCII STL facet.');
    }

    var closed = false;
    while (body.moveNext()) {
      if (body.current == 'endsolid') {
        closed = true;
        break;
      }
      if (body.current != 'facet') _invalid('Malformed ASCII STL facet.');
      expect('normal');
      for (var j = 0; j < 3; j++) {
        _number(take());
      }
      expect('outer');
      expect('loop');
      for (var j = 0; j < 3; j++) {
        expect('vertex');
        for (var k = 0; k < 3; k++) {
          add(_number(take()));
        }
      }
      expect('endloop');
      expect('endfacet');
    }
    if (!closed) _invalid('Missing STL endsolid.');
    while (body.moveNext()) {
      if (body.current == 'solid' || body.current == 'facet') {
        _invalid('Multiple ASCII STL solids are unsupported.');
      }
    }
  }
  if (values.length == 0) _invalid('The model contains no triangles.');
  return PreviewMesh(values.take(), format: 'STL', unit: null);
}

XmlElement _xml(Uint8List bytes) {
  final text = utf8.decode(bytes);
  // No entity declarations, DTDs, network references or XML expansion.
  if (text.contains('<!DOCTYPE') || text.contains('<!ENTITY')) {
    _invalid('DTD/entity declarations are unsupported.');
  }
  var depth = 0;
  var events = 0;
  for (final event in parseEvents(text)) {
    if (++events > 1000000) _invalid('3MF XML is too complex.');
    if (event is XmlStartElementEvent && !event.isSelfClosing && ++depth > 48) {
      _invalid('3MF XML is too deeply nested.');
    }
    if (event is XmlEndElementEvent) depth--;
  }
  return XmlDocument.parse(text).rootElement;
}

List<XmlElement> _children(XmlElement element, String name) => element
    .childElements
    .where(
      (e) => e.name.local == name && e.namespaceUri == element.namespaceUri,
    )
    .toList();
XmlElement _one(XmlElement element, String name) {
  final children = _children(element, name);
  if (children.length != 1) _invalid('Expected one 3MF $name element.');
  return children.single;
}

int _id(String? value) {
  final result = int.tryParse(value ?? '');
  if (result == null || result < 0 || result > 0x7fffffff) {
    _invalid('Invalid 3MF reference.');
  }
  return result;
}

List<double>? _transform(XmlElement e) {
  final value = e.getAttribute('transform');
  if (value == null) return null;
  final result = value.trim().split(RegExp(r'\s+')).map(_number).toList();
  if (result.length != 12) _invalid('Invalid 3MF transform.');
  return result;
}

PreviewMesh _threeMf(Uint8List bytes) {
  final zip = ZipReader.fromBytes(
    bytes,
    maxEntries: 4096,
    rejectDuplicateNames: true,
  );
  for (final entry in zip.entries) {
    final name = entry.fileName;
    if (name.contains('\\') ||
        name.startsWith('/') ||
        name.split('/').contains('..')) {
      _invalid('Unsafe 3MF package path.');
    }
  }
  final relations = _xml(zip.read('_rels/.rels', maxBytes: 256 * 1024));
  final models = relations.childElements
      .where(
        (e) =>
            e.name.local == 'Relationship' &&
            e.getAttribute('Type') ==
                'http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel',
      )
      .toList();
  if (models.length != 1 ||
      models.single.getAttribute('TargetMode') == 'External') {
    _invalid('Missing or external 3MF model relationship.');
  }
  var path = models.single.getAttribute('Target') ?? '';
  if (path.startsWith('/')) path = path.substring(1);
  if (path.isEmpty ||
      path.split('/').any((p) => p == '..' || p == '.') ||
      path.contains('\\') ||
      path.contains(':') ||
      path.contains('%')) {
    _invalid('Unsupported 3MF model path.');
  }
  final parts =
      <
        String,
        ({XmlElement model, double scale, Map<int, XmlElement> objects})
      >{};
  var remainingXml = meshPreviewByteLimit;
  ({XmlElement model, double scale, Map<int, XmlElement> objects}) loadPart(
    String name,
  ) {
    final cached = parts[name];
    if (cached != null) return cached;
    if (parts.length >= 128) _invalid('Too many 3MF model parts.');
    if (!zip.contains(name)) _invalid('Missing 3MF model part.');
    final bytes = zip.read(name, maxBytes: remainingXml);
    remainingXml -= bytes.length;
    final model = _xml(bytes);
    if (model.name.local != 'model' || model.namespaceUri != _core) {
      _invalid('Not a 3MF core model.');
    }
    final declarations = {
      for (final a in model.attributes)
        if (a.name.prefix == 'xmlns') a.name.local: a.value,
    };
    for (final prefix
        in (model.getAttribute('requiredextensions') ?? '').trim().split(
          RegExp(r'\s+'),
        )) {
      if (prefix.isNotEmpty && declarations[prefix] != _production) {
        _invalid('This model requires unsupported 3MF extensions.');
      }
    }
    final scale = switch (model.getAttribute('unit') ?? 'millimeter') {
      'micron' => 0.001,
      'millimeter' => 1.0,
      'centimeter' => 10.0,
      'inch' => 25.4,
      'foot' => 304.8,
      'meter' => 1000.0,
      _ => throw const FormatException('Unsupported 3MF unit.'),
    };
    final objects = <int, XmlElement>{};
    for (final object in _children(_one(model, 'resources'), 'object')) {
      final id = _id(object.getAttribute('id'));
      if (objects.containsKey(id)) _invalid('Duplicate 3MF object ID.');
      objects[id] = object;
    }
    final result = (model: model, scale: scale, objects: objects);
    parts[name] = result;
    return result;
  }

  // Production paths are absolute package paths, never filesystem/URL paths.
  // Only the root model can reference another part; child build lists are ignored.
  String targetPart(XmlElement element, String owner) {
    final paths = element.attributes
        .where((a) => a.name.local == 'path')
        .toList();
    if (paths.isEmpty) return owner;
    if (paths.length != 1 ||
        paths.single.namespaceUri != _production ||
        owner != path) {
      _invalid('Unsupported or non-root 3MF part reference.');
    }
    final value = paths.single.value;
    if (!value.startsWith('/') ||
        value.startsWith('//') ||
        value.contains('\\') ||
        value.contains(':') ||
        value.contains('%') ||
        value.contains('?') ||
        value.contains('#') ||
        value
            .substring(1)
            .split('/')
            .any((s) => s.isEmpty || s == '.' || s == '..')) {
      _invalid('Unsafe 3MF production part path.');
    }
    return value.substring(1);
  }

  final rootPart = loadPart(path);
  final scale = rootPart.scale;
  final values = _Coordinates();
  final parsedMeshes = <(String, int), (List<List<double>>, List<List<int>>)>{};
  var vertexBudget = 0;
  var visits = 0;
  void emit(
    String owner,
    int id,
    List<List<double>> transforms,
    Set<(String, int)> active,
  ) {
    final key = (owner, id);
    if (active.contains(key) || active.length >= 32 || ++visits > 4096) {
      _invalid('Cyclic or excessive 3MF components.');
    }
    final part = loadPart(owner);
    if (part.scale != scale) {
      _invalid('Mixed-unit 3MF model parts are unsupported.');
    }
    final object = part.objects[id];
    if (object == null) _invalid('Missing 3MF object.');
    final meshes = _children(object, 'mesh');
    final components = _children(object, 'components');
    if (meshes.length + components.length != 1) {
      _invalid('Unsupported 3MF object geometry.');
    }
    if (components.isNotEmpty) {
      for (final component in _children(components.single, 'component')) {
        final transform = _transform(component);
        emit(
          targetPart(component, owner),
          _id(component.getAttribute('objectid')),
          [...transforms, if (transform != null) transform],
          {...active, key},
        );
      }
      return;
    }
    var decoded = parsedMeshes[key];
    if (decoded == null) {
      final mesh = meshes.single;
      final vertexElements = _children(_one(mesh, 'vertices'), 'vertex');
      vertexBudget += vertexElements.length;
      if (vertexBudget > 150000) _invalid('Too many 3MF vertices.');
      final vertices = vertexElements
          .map(
            (v) => [
              _number(v.getAttribute('x')),
              _number(v.getAttribute('y')),
              _number(v.getAttribute('z')),
            ],
          )
          .toList();
      final triangleElements = _children(_one(mesh, 'triangles'), 'triangle');
      if (triangleElements.length > meshPreviewTriangleLimit) {
        _invalid(meshPreviewTriangleLimitMessage);
      }
      final indices = triangleElements
          .map(
            (t) => ['v1', 'v2', 'v3'].map((a) {
              final index = _id(t.getAttribute(a));
              if (index >= vertices.length) {
                _invalid('Invalid 3MF triangle index.');
              }
              return index;
            }).toList(),
          )
          .toList();
      decoded = (vertices, indices);
      parsedMeshes[key] = decoded;
    }
    final vertices = decoded.$1;
    for (final triangle in decoded.$2) {
      if (values.length >= meshPreviewTriangleLimit * 9) {
        _invalid(meshPreviewTriangleLimitMessage);
      }
      for (final index in triangle) {
        var [x, y, z] = vertices[index];
        for (final t in transforms.reversed) {
          final nx = x * t[0] + y * t[3] + z * t[6] + t[9];
          final ny = x * t[1] + y * t[4] + z * t[7] + t[10];
          final nz = x * t[2] + y * t[5] + z * t[8] + t[11];
          x = nx;
          y = ny;
          z = nz;
        }
        for (final n in [x * scale, y * scale, z * scale]) {
          if (!n.isFinite || n.abs() > 1e9) {
            _invalid('Excessive transformed coordinate.');
          }
          values.add(n);
        }
      }
    }
  }

  for (final item in _children(_one(rootPart.model, 'build'), 'item')) {
    if (item.getAttribute('printable') == '0' ||
        item.getAttribute('printable') == 'false') {
      continue;
    }
    final transform = _transform(item);
    emit(targetPart(item, path), _id(item.getAttribute('objectid')), [
      if (transform != null) transform,
    ], {});
  }
  if (values.length == 0) {
    _invalid('The model contains no printable triangles.');
  }
  return PreviewMesh(values.take(), format: '3MF', unit: 'mm');
}
