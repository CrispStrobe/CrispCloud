import 'dart:io';
import 'dart:typed_data';

Uint8List? loadPlatformCmykPrintProfile() {
  if (!Platform.isMacOS) return null;
  try {
    final file = File(
      '/System/Library/ColorSync/Profiles/Generic CMYK Profile.icc',
    );
    final profile = file.openSync();
    try {
      final length = profile.lengthSync();
      if (length < 132 || length > 4 * 1024 * 1024) return null;
      return profile.readSync(length);
    } finally {
      profile.closeSync();
    }
  } on FileSystemException {
    return null;
  }
}
