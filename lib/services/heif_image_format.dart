import 'dart:typed_data';

bool isHeifName(String name) => const {
  'heic',
  'heif',
  'heics',
  'heifs',
}.contains(name.split('.').last.toLowerCase());

/// HEIF and video both use ISO BMFF. Inspect the ftyp brands before assigning
/// a media player. Only the first box and bytes present in the prefix count.
bool isHeifHeader(Uint8List header) {
  if (header.length < 12 ||
      header[4] != 0x66 ||
      header[5] != 0x74 ||
      header[6] != 0x79 ||
      header[7] != 0x70) {
    return false;
  }
  final size =
      header[0] * 0x1000000 +
      header[1] * 0x10000 +
      header[2] * 0x100 +
      header[3];
  if (size < 16) return false;
  const brands = {
    'heic',
    'heix',
    'hevc',
    'hevx',
    'heim',
    'heis',
    'hevm',
    'hevs',
    'mif1',
    'msf1',
  };
  final major = String.fromCharCodes(header, 8, 12);
  if (major == 'avif' || major == 'avis') return false;
  if (brands.contains(major)) return true;
  final limit = size.clamp(0, header.length);
  for (var offset = 16; offset + 4 <= limit; offset += 4) {
    if (brands.contains(String.fromCharCodes(header, offset, offset + 4))) {
      return true;
    }
  }
  return false;
}
