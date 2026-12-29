import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart' as win32;

final _extendedDiskPath = RegExp(
  r'^\\\\\?\\(?:[a-z]:\\|UNC\\[^\\]+\\[^\\]+(?:\\|$)|Volume\{[a-f0-9-]+\}\\)',
  caseSensitive: false,
);

/// Resolves a Windows filesystem path for the Win32 filesystem calls.
String windowsFilesystemPath(String path) {
  if (path.isEmpty || path.contains('\u0000')) {
    throw ArgumentError.value(path, 'path', 'A file path is required.');
  }
  final separators = path.replaceAll('/', r'\');
  if (separators.startsWith(r'\\?\') || separators.startsWith(r'\\.\')) {
    // Extended disk paths already have literal Win32 semantics. Rewriting
    // their segments or reinterpreting a device path could change the target.
    if (path != separators ||
        !_extendedDiskPath.hasMatch(path) ||
        path.split(r'\').any((part) => part == '.' || part == '..')) {
      throw ArgumentError.value(path, 'path', 'Invalid extended disk path.');
    }
    return path;
  }

  // Resolve ordinary paths with Win32's own drive and UNC rules before opting
  // out of normalization with the extended path prefix.
  final absolute = using((arena) {
    final input = path.toNativeUtf16(allocator: arena);
    final capacity = win32.GetFullPathName(input, 0, nullptr, nullptr);
    if (capacity > 0) {
      final output = arena<Uint16>(capacity).cast<Utf16>();
      final length = win32.GetFullPathName(input, capacity, output, nullptr);
      if (length > 0 && length < capacity) {
        return output.toDartString(length: length);
      }
    }
    throw FileSystemException('Cannot resolve Windows filesystem path.', path);
  });
  if (absolute.startsWith(r'\\.\') || absolute.startsWith(r'\\?\')) {
    throw ArgumentError.value(path, 'path', 'A filesystem path is required.');
  }
  if (absolute.startsWith(r'\\')) {
    final extended = r'\\?\UNC\' + absolute.substring(2);
    if (_extendedDiskPath.hasMatch(extended)) return extended;
    throw ArgumentError.value(path, 'path', 'A UNC share is required.');
  }
  return r'\\?\' + absolute;
}
