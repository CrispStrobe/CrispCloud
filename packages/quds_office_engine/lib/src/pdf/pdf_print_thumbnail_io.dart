import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

final class _Rect extends Struct {
  @Double()
  external double x;
  @Double()
  external double y;
  @Double()
  external double width;
  @Double()
  external double height;
}

_MacImageIO? _loadMacImageIO() {
  if (!Platform.isMacOS) return null;
  try {
    return _MacImageIO();
  } on ArgumentError {
    return null;
  }
}

final _macImageIO = _loadMacImageIO();

Uint8List? macPrintThumbnail(Uint8List jpeg, int width, int height) {
  try {
    return _macImageIO?.thumbnail(jpeg, width, height);
  } on ArgumentError {
    return null;
  }
}

final class _MacImageIO {
  static DynamicLibrary _framework(String name) =>
      DynamicLibrary.open('/System/Library/Frameworks/$name.framework/$name');

  final _cf = _framework('CoreFoundation');
  final _cg = _framework('CoreGraphics');
  final _imageIO = _framework('ImageIO');
  final _libc = DynamicLibrary.process();

  Uint8List? thumbnail(Uint8List jpeg, int width, int height) {
    final malloc = _libc
        .lookupFunction<
          Pointer<Void> Function(Size),
          Pointer<Void> Function(int)
        >('malloc');
    final free = _libc
        .lookupFunction<
          Void Function(Pointer<Void>),
          void Function(Pointer<Void>)
        >('free');
    final release = _cf
        .lookupFunction<
          Void Function(Pointer<Void>),
          void Function(Pointer<Void>)
        >('CFRelease');

    final scratch = malloc(math.max(jpeg.length, sizeOf<_Rect>()));
    if (scratch == nullptr) return null;
    final objects = <Pointer<Void>>[];
    Pointer<Void> keep(Pointer<Void> object) {
      if (object != nullptr) objects.add(object);
      return object;
    }

    Pointer<Void> constant(DynamicLibrary library, String name) =>
        library.lookup<Pointer<Void>>(name).value;

    try {
      final bytes = scratch.cast<Uint8>();
      bytes.asTypedList(jpeg.length).setAll(0, jpeg);
      final data = keep(
        _cf.lookupFunction<
          Pointer<Void> Function(Pointer<Void>, Pointer<Uint8>, IntPtr),
          Pointer<Void> Function(Pointer<Void>, Pointer<Uint8>, int)
        >('CFDataCreate')(nullptr, bytes, jpeg.length),
      );
      if (data == nullptr) return null;
      final source = keep(
        _imageIO.lookupFunction<
          Pointer<Void> Function(Pointer<Void>, Pointer<Void>),
          Pointer<Void> Function(Pointer<Void>, Pointer<Void>)
        >('CGImageSourceCreateWithData')(data, nullptr),
      );
      if (source == nullptr) return null;

      final maxDimension = scratch.cast<Int32>();
      maxDimension.value = math.max(width, height);
      const cfNumberSInt32 = 3;
      final pixelLimit = keep(
        _cf.lookupFunction<
          Pointer<Void> Function(Pointer<Void>, IntPtr, Pointer<Int32>),
          Pointer<Void> Function(Pointer<Void>, int, Pointer<Int32>)
        >('CFNumberCreate')(nullptr, cfNumberSInt32, maxDimension),
      );
      final options = keep(
        _cf.lookupFunction<
          Pointer<Void> Function(
            Pointer<Void>,
            IntPtr,
            Pointer<Void>,
            Pointer<Void>,
          ),
          Pointer<Void> Function(
            Pointer<Void>,
            int,
            Pointer<Void>,
            Pointer<Void>,
          )
        >('CFDictionaryCreateMutable')(nullptr, 2, nullptr, nullptr),
      );
      if (pixelLimit == nullptr || options == nullptr) return null;
      final setOption = _cf
          .lookupFunction<
            Void Function(Pointer<Void>, Pointer<Void>, Pointer<Void>),
            void Function(Pointer<Void>, Pointer<Void>, Pointer<Void>)
          >('CFDictionarySetValue');
      setOption(
        options,
        constant(_imageIO, 'kCGImageSourceCreateThumbnailFromImageAlways'),
        constant(_cf, 'kCFBooleanTrue'),
      );
      setOption(
        options,
        constant(_imageIO, 'kCGImageSourceThumbnailMaxPixelSize'),
        pixelLimit,
      );
      final image = keep(
        _imageIO.lookupFunction<
          Pointer<Void> Function(Pointer<Void>, Size, Pointer<Void>),
          Pointer<Void> Function(Pointer<Void>, int, Pointer<Void>)
        >('CGImageSourceCreateThumbnailAtIndex')(source, 0, options),
      );
      if (image == nullptr) return null;

      final colorSpace = keep(
        _cg.lookupFunction<
          Pointer<Void> Function(Pointer<Void>),
          Pointer<Void> Function(Pointer<Void>)
        >('CGColorSpaceCreateWithName')(constant(_cg, 'kCGColorSpaceSRGB')),
      );
      if (colorSpace == nullptr) return null;
      const alphaNoneSkipLast = 5;
      final context = keep(
        _cg.lookupFunction<
          Pointer<Void> Function(
            Pointer<Void>,
            Size,
            Size,
            Size,
            Size,
            Pointer<Void>,
            Uint32,
          ),
          Pointer<Void> Function(
            Pointer<Void>,
            int,
            int,
            int,
            int,
            Pointer<Void>,
            int,
          )
        >('CGBitmapContextCreate')(
          nullptr,
          width,
          height,
          8,
          4 * width,
          colorSpace,
          alphaNoneSkipLast,
        ),
      );
      if (context == nullptr) return null;

      final rect = scratch.cast<_Rect>().ref
        ..x = 0
        ..y = 0
        ..width = width.toDouble()
        ..height = height.toDouble();
      _cg.lookupFunction<
        Void Function(Pointer<Void>, _Rect, Pointer<Void>),
        void Function(Pointer<Void>, _Rect, Pointer<Void>)
      >('CGContextDrawImage')(context, rect, image);
      final pixels = _cg
          .lookupFunction<
            Pointer<Uint8> Function(Pointer<Void>),
            Pointer<Uint8> Function(Pointer<Void>)
          >('CGBitmapContextGetData')(context);
      if (pixels == nullptr) return null;
      final rgba = pixels.asTypedList(width * height * 4);
      final rgb = Uint8List(width * height * 3);
      for (
        var target = 0, source = 0;
        target < rgb.length;
        target += 3, source += 4
      ) {
        rgb[target] = rgba[source];
        rgb[target + 1] = rgba[source + 1];
        rgb[target + 2] = rgba[source + 2];
      }
      return rgb;
    } finally {
      for (final object in objects.reversed) {
        release(object);
      }
      free(scratch);
    }
  }
}
