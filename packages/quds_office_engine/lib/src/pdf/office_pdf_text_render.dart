part of 'office_pdf_export.dart';

void _collectShaped(String text, Set<int> cps) {
  if (text.isEmpty) {
    return;
  }
  cps.addAll(text.runes);
  for (final ShapedChar shaped in ArabicShaper.shape(text)) {
    cps.add(shaped.codePoint);
  }
}

String _contrast(String hex) {
  final int rgb = int.tryParse(hex.replaceAll('#', ''), radix: 16) ?? 0x4472C4;
  final int r = (rgb >> 16) & 0xFF;
  final int g = (rgb >> 8) & 0xFF;
  final int b = rgb & 0xFF;
  return (0.299 * r + 0.587 * g + 0.114 * b) < 140 ? 'FFFFFF' : '1A1A1A';
}
