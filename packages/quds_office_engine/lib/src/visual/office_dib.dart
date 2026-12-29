import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// The pixels of a bitmap of Windows, as BMP files, metafiles and old office
/// files have them.
class OfficeDib {
  const OfficeDib._(this.width, this.height, this._rgba);

  final int width, height;

  /// Red, green, blue and opacity, from the top.
  final Uint8List _rgba;

  static const _maxPixels = 16 * 1024 * 1024;

  /// Reads a bitmap that begins with the header of its [info]. The pixels
  /// follow the header and its colors, unless there are separate [bits]. With
  /// [alpha], a fourth byte of a pixel is its opacity.
  static OfficeDib? decode(
    Uint8List info, {
    Uint8List? bits,
    bool alpha = false,
  }) {
    if (info.length < 12) return null;
    final data = ByteData.sublistView(info);
    int u16(int at) => data.getUint16(at, Endian.little);
    int u32(int at) => data.getUint32(at, Endian.little);
    final size = u32(0);
    final old = size == 12;
    if (!old && (size < 40 || size > info.length)) return null;
    final width = old ? u16(4) : data.getInt32(4, Endian.little);
    final tall = old ? u16(6) : data.getInt32(8, Endian.little);
    final height = tall.abs();
    final depth = u16(old ? 10 : 14);
    final packing = old ? 0 : u32(16);
    if (width <= 0 ||
        height <= 0 ||
        width > _maxPixels ||
        height > _maxPixels ||
        width * height > _maxPixels ||
        !const {1, 4, 8, 16, 24, 32}.contains(depth) ||
        !(packing == 0 ||
            packing == 1 && depth == 8 ||
            packing == 2 && depth == 4 ||
            packing == 3 && depth >= 16)) {
      return null;
    }
    var pos = size;
    var masks = depth == 16 ? [0x7C00, 0x3E0, 0x1F] : [0xFF0000, 0xFF00, 0xFF];
    if (packing == 3) {
      // Longer headers have the places of the colors inside.
      final start = size >= 52 ? 40 : pos;
      if (start + 12 > info.length) return null;
      masks = [for (var i = 0; i < 3; i++) u32(start + 4 * i)];
      if (size < 52) pos += 12;
    }
    var colors = 0;
    if (depth <= 8) {
      final used = old ? 0 : u32(32);
      colors = used == 0 || used > 1 << depth ? 1 << depth : used;
    } else if (!old) {
      final used = u32(32);
      if (used <= 256) pos += 4 * used;
    }
    final step = old ? 3 : 4;
    if (depth <= 8) {
      // A file that is too short has fewer colors.
      colors = math.min(colors, (info.length - pos) ~/ step);
    }
    final palette = [
      for (var i = 0; i < colors; i++)
        info[pos + step * i + 2] << 16 |
            info[pos + step * i + 1] << 8 |
            info[pos + step * i],
    ];
    pos += step * colors;
    final source =
        bits ?? Uint8List.sublistView(info, math.min(pos, info.length));
    final stride = (width * depth + 31) ~/ 32 * 4;
    var rows = source;
    if (packing == 1 || packing == 2) {
      rows = _unpacked(source, width, height, stride, small: packing == 2);
    }
    // Old programs leave out unused rows at the end.
    if (rows.length < math.min(stride, (width * depth + 7) ~/ 8)) return null;
    final rgba = Uint8List(width * height * 4);
    ({int shift, int most}) partOf(int mask) {
      if (mask == 0) return (shift: 0, most: 0);
      var shift = 0;
      while (mask >> shift & 1 == 0) {
        shift++;
      }
      return (shift: shift, most: mask >> shift);
    }

    final parts = masks.map(partOf).toList();
    for (var y = 0; y < height; y++) {
      final row = (tall < 0 ? y : height - 1 - y) * stride;
      if (row + (width * depth + 7) ~/ 8 > rows.length) continue;
      var out = y * width * 4;
      for (var x = 0; x < width; x++, out += 4) {
        var opacity = 255;
        int color;
        switch (depth) {
          case 1:
            color = rows[row + (x >> 3)] >> (7 - (x & 7)) & 1;
          case 4:
            color = rows[row + (x >> 1)] >> (x.isEven ? 4 : 0) & 0xF;
          case 8:
            color = rows[row + x];
          case 16:
            color = rows[row + 2 * x] | rows[row + 2 * x + 1] << 8;
          case 24:
            final at = row + 3 * x;
            color = rows[at + 2] << 16 | rows[at + 1] << 8 | rows[at];
          default:
            final at = row + 4 * x;
            color = rows[at + 2] << 16 | rows[at + 1] << 8 | rows[at];
            if (packing == 3) color |= rows[at + 3] << 24;
            if (alpha) opacity = rows[at + 3];
        }
        if (depth <= 8) {
          color = color < palette.length ? palette[color] : 0;
        } else if (depth == 16 || packing == 3) {
          var made = 0;
          for (final (i, part) in parts.indexed) {
            final value = part.most == 0
                ? 0
                : ((color & masks[i]) >> part.shift) * 255 ~/ part.most;
            made = made << 8 | value;
          }
          color = made;
        }
        for (var i = 0; i < 3; i++) {
          var value = color >> (16 - 8 * i) & 0xFF;
          // Colors with an opacity are already mixed with it.
          if (alpha && opacity > 0) {
            value = math.min(255, value * 255 ~/ opacity);
          }
          rgba[out + i] = value;
        }
        rgba[out + 3] = opacity;
      }
    }
    return OfficeDib._(width, height, rgba);
  }

  /// The rows of a bitmap in which the same pixels are counted.
  static Uint8List _unpacked(
    Uint8List source,
    int width,
    int height,
    int stride, {
    required bool small,
  }) {
    final rows = Uint8List(stride * height);
    var (x, y, pos) = (0, 0, 0);
    void put(int value) {
      if (x < width && y < height) {
        if (!small) {
          rows[y * stride + x] = value;
        } else {
          rows[y * stride + (x >> 1)] |= x.isEven ? value << 4 : value;
        }
      }
      x++;
    }

    while (pos + 1 < source.length && y < height) {
      final (count, value) = (source[pos], source[pos + 1]);
      pos += 2;
      if (count > 0) {
        for (var i = 0; i < count; i++) {
          put(small ? (i.isEven ? value >> 4 : value & 0xF) : value);
        }
        continue;
      }
      switch (value) {
        case 0:
          x = 0;
          y++;
        case 1:
          return rows;
        case 2:
          if (pos + 1 >= source.length) return rows;
          x += source[pos];
          y += source[pos + 1];
          pos += 2;
        default:
          final bytes = small ? (value + 1) ~/ 2 : value;
          if (pos + bytes > source.length) return rows;
          for (var i = 0; i < value; i++) {
            put(
              small
                  ? source[pos + (i >> 1)] >> (i.isEven ? 4 : 0) & 0xF
                  : source[pos + i],
            );
          }
          pos += bytes + (bytes & 1);
      }
    }
    return rows;
  }

  OfficeDib _changed(
    int width,
    int height,
    void Function(int x, int y, Uint8List rgba, int at) set,
  ) {
    final next = Uint8List(width * height * 4);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        set(x, y, next, (y * width + x) * 4);
      }
    }
    return OfficeDib._(width, height, next);
  }

  void _take(int x, int y, Uint8List to, int at) {
    final from = (y * width + x) * 4;
    for (var i = 0; i < 4; i++) {
      to[at + i] = _rgba[from + i];
    }
  }

  /// The rectangle from ([left], [top]), as far as this has it.
  OfficeDib part(int left, int top, int width, int height) {
    final x = left.clamp(0, this.width - 1);
    final y = top.clamp(0, this.height - 1);
    final right = (left + width.abs()).clamp(x + 1, this.width);
    final bottom = (top + height.abs()).clamp(y + 1, this.height);
    if (x == 0 && y == 0 && right == this.width && bottom == this.height) {
      return this;
    }
    return _changed(
      right - x,
      bottom - y,
      (toX, toY, to, at) => _take(x + toX, y + toY, to, at),
    );
  }

  OfficeDib flipped({required bool across, required bool down}) =>
      !across && !down
      ? this
      : _changed(
          width,
          height,
          (x, y, to, at) => _take(
            across ? width - 1 - x : x,
            down ? height - 1 - y : y,
            to,
            at,
          ),
        );

  OfficeDib _seen(int Function(int x, int y, int at) opacity) =>
      _changed(width, height, (x, y, to, at) {
        _take(x, y, to, at);
        to[at + 3] = opacity(x, y, at);
      });

  int _light(int at) =>
      math.max(_rgba[at], math.max(_rgba[at + 1], _rgba[at + 2]));

  /// This with [opacity] from 0 to 255.
  OfficeDib faded(int opacity) => opacity == 255
      ? this
      : _seen((_, _, at) => _rgba[at + 3] * opacity ~/ 255);

  /// This, seen only where [mask] is black.
  OfficeDib shownWhereDark(OfficeDib mask) => _seen(
    (x, y, _) =>
        mask._light(
              (y * mask.height ~/ height * mask.width +
                      x * mask.width ~/ width) *
                  4,
            ) <
            128
        ? 255
        : 0,
  );

  OfficeDib withoutDark() => _seen((_, _, at) => _light(at));

  OfficeDib withoutLight() => _seen((_, _, at) => 255 - _light(at));

  /// This without the color [value], in which red is the last byte.
  OfficeDib without(int value) => _seen(
    (_, _, at) =>
        _rgba[at] == value & 0xFF &&
            _rgba[at + 1] == value >> 8 & 0xFF &&
            _rgba[at + 2] == value >> 16 & 0xFF
        ? 0
        : _rgba[at + 3],
  );

  /// The mean of all colors.
  String get mean {
    final sums = [0, 0, 0];
    for (var i = 0; i < _rgba.length; i += 4) {
      for (var part = 0; part < 3; part++) {
        sums[part] += _rgba[i + part];
      }
    }
    return [
      for (final sum in sums)
        (sum ~/ (width * height)).toRadixString(16).padLeft(2, '0'),
    ].join().toUpperCase();
  }

  /// This as a PNG file.
  Uint8List png() {
    var opaque = true;
    for (var i = 3; opaque && i < _rgba.length; i += 4) {
      opaque = _rgba[i] == 255;
    }
    final picture = img.Image.fromBytes(
      width: width,
      height: height,
      bytes: _rgba.buffer,
      bytesOffset: _rgba.offsetInBytes,
      numChannels: 4,
    );
    return img.encodePng(opaque ? picture.convert(numChannels: 3) : picture);
  }
}
