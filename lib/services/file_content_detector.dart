// lib/services/file_content_detector.dart
//
// Bounded, pure-Dart content detection for viewer/editor routing.
//
// The detector never trusts a filename on its own. It combines a small
// signature matcher with structural hints from ZIP and OLE containers, and
// falls back to a conservative text heuristic. It only reads the prefix the
// caller supplies; no decompression, network access, or native library is
// involved.

import 'dart:convert';
import 'dart:typed_data';

import '../utils/text_content_heuristic.dart';

/// The format family found in the supplied bytes.
enum FileContentKind {
  text,
  markdown,
  html,
  xml,
  rtf,
  pdf,
  image,
  audio,
  video,
  font,
  zip,
  gzip,
  sevenZip,
  rar,
  tar,
  otherArchive,
  ole,
  ooxmlWord,
  ooxmlSheet,
  ooxmlSlides,
  ooxmlPackage,
  odfText,
  odfSheet,
  odfSlides,
  odfPackage,
  epub,
  legacyWord,
  legacySheet,
  legacySlides,
  executable,
  binary,
  unknown,
}

/// How strongly the bytes support the reported [FileContentKind].
enum FileContentConfidence {
  /// Nothing useful was supplied.
  none,

  /// A fixed signature matched.
  signature,

  /// The text heuristic selected a presentation mode.
  heuristic,

  /// A container signature plus a bounded local-header hint matched.
  containerHint,

  /// A structural record (for example a ZIP mimetype entry) was validated.
  structureVerified,
}

/// Result of inspecting a bounded file prefix.
class FileContentDetection {
  const FileContentDetection({
    required this.kind,
    required this.confidence,
    required this.matchesExtension,
    required this.hasBinaryExtension,
    required this.hasOfficeExtension,
    this.mimeType,
    this.evidence = const <String>[],
    this.warnings = const <String>[],
  });

  final FileContentKind kind;
  final FileContentConfidence confidence;
  final String? mimeType;
  final bool matchesExtension;
  final bool hasBinaryExtension;
  final bool hasOfficeExtension;
  final List<String> evidence;
  final List<String> warnings;

  /// True when the bytes should open in the text viewer/editor.
  bool get isTextual => switch (kind) {
    FileContentKind.text ||
    FileContentKind.markdown ||
    FileContentKind.html ||
    FileContentKind.xml => true,
    _ => false,
  };

  /// True when the bytes belong on an Office/document reader.
  bool get isOfficeContainer => switch (kind) {
    FileContentKind.rtf ||
    FileContentKind.ole ||
    FileContentKind.ooxmlWord ||
    FileContentKind.ooxmlSheet ||
    FileContentKind.ooxmlSlides ||
    FileContentKind.ooxmlPackage ||
    FileContentKind.odfText ||
    FileContentKind.odfSheet ||
    FileContentKind.odfSlides ||
    FileContentKind.odfPackage ||
    FileContentKind.epub ||
    FileContentKind.legacyWord ||
    FileContentKind.legacySheet ||
    FileContentKind.legacySlides => true,
    _ => false,
  };

  @override
  String toString() =>
      'FileContentDetection(kind=${kind.name}, '
      'confidence=${confidence.name}, matchesExtension=$matchesExtension)';
}

/// Pure-Dart content detector used before selecting a viewer or editor.
abstract final class FileContentDetector {
  /// Inspect [header] (normally the first 4 KiB) for [filename].
  ///
  /// The extension is only used to disambiguate container families; it is
  /// never accepted as proof of the content. A missing or empty header is
  /// reported as [FileContentKind.unknown] so callers can keep their existing
  /// conservative route.
  static FileContentDetection detect({
    required String filename,
    required Uint8List header,
  }) {
    final extension = _extensionOf(filename);
    final evidence = <String>[];
    final warnings = <String>[];

    if (header.isEmpty) {
      return _result(
        kind: FileContentKind.unknown,
        confidence: FileContentConfidence.none,
        extension: extension,
        evidence: const <String>['No header bytes'],
      );
    }

    FileContentKind? kind;
    var confidence = FileContentConfidence.signature;

    if (_hasPrefix(header, _oleSignature)) {
      kind = _legacyOfficeKind(extension) ?? FileContentKind.ole;
      confidence = FileContentConfidence.containerHint;
      evidence.add('OLE compound-file signature');
    } else if (_isZip(header)) {
      final zip = _classifyZip(header, extension, evidence);
      kind = zip.kind;
      confidence = zip.confidence;
    } else if (_looksLikeRtf(header)) {
      kind = FileContentKind.rtf;
      evidence.add('RTF signature');
    } else if (_hasPrefix(header, _pdfSignature)) {
      kind = FileContentKind.pdf;
      evidence.add('PDF signature');
    } else if (_hasPrefix(header, _pngSignature)) {
      kind = FileContentKind.image;
      evidence.add('PNG signature');
    } else if (_hasPrefix(header, _jpegSignature)) {
      kind = FileContentKind.image;
      evidence.add('JPEG signature');
    } else if (_hasPrefix(header, _gifSignature)) {
      kind = FileContentKind.image;
      evidence.add('GIF signature');
    } else if (_hasPrefix(header, _bmpSignature)) {
      kind = FileContentKind.image;
      evidence.add('BMP signature');
    } else if (_hasPrefix(header, _sevenZipSignature)) {
      kind = FileContentKind.sevenZip;
      evidence.add('7z signature');
    } else if (_hasPrefix(header, _rarSignature)) {
      kind = FileContentKind.rar;
      evidence.add('RAR signature');
    } else if (_hasPrefix(header, _gzipSignature)) {
      kind = FileContentKind.gzip;
      evidence.add('gzip signature');
    } else if (_hasPrefix(header, _xzSignature)) {
      kind = FileContentKind.otherArchive;
      evidence.add('XZ signature');
    } else if (_hasPrefix(header, _zstdSignature)) {
      kind = FileContentKind.otherArchive;
      evidence.add('Zstandard signature');
    } else if (_hasPrefix(header, _elfSignature) ||
        _hasPrefix(header, _peSignature)) {
      kind = FileContentKind.executable;
      evidence.add('Executable signature');
    } else if (looksLikeTextBytes(header)) {
      kind = _textKind(header);
      confidence = FileContentConfidence.heuristic;
      evidence.add('Text heuristic');
      if (kind == FileContentKind.html) evidence.add('HTML root tag');
      if (kind == FileContentKind.xml) evidence.add('XML declaration');
    } else {
      kind = FileContentKind.binary;
      evidence.add('No text or known signature');
    }

    return _result(
      kind: kind,
      confidence: confidence,
      extension: extension,
      evidence: evidence,
      warnings: warnings,
    );
  }

  static FileContentDetection _result({
    required FileContentKind kind,
    required FileContentConfidence confidence,
    required String extension,
    List<String> evidence = const <String>[],
    List<String> warnings = const <String>[],
  }) {
    final matches = _matchesExtension(kind, extension);
    final binaryExtension = _binaryExtensions.contains(extension);
    final officeExtension = _officeExtensions.contains(extension);
    final allWarnings = <String>[
      ...warnings,
      if (!matches && extension.isNotEmpty)
        'Extension .$extension does not match detected ${kind.name} content.',
    ];
    return FileContentDetection(
      kind: kind,
      confidence: confidence,
      mimeType: _mimeFor(kind),
      matchesExtension: matches,
      hasBinaryExtension: binaryExtension,
      hasOfficeExtension: officeExtension,
      evidence: List<String>.unmodifiable(evidence),
      warnings: List<String>.unmodifiable(allWarnings),
    );
  }

  static FileContentKind _textKind(Uint8List header) {
    final prefix = utf8
        .decode(
          Uint8List.sublistView(header, 0, header.length.clamp(0, 32768)),
          allowMalformed: true,
        )
        .replaceFirst('\uFEFF', '')
        .trimLeft()
        .toLowerCase();
    if (prefix.startsWith('<!doctype html') || prefix.startsWith('<html')) {
      return FileContentKind.html;
    }
    if (prefix.startsWith('<?xml')) {
      return FileContentKind.xml;
    }
    return FileContentKind.text;
  }

  static ({FileContentKind kind, FileContentConfidence confidence})
  _classifyZip(Uint8List header, String extension, List<String> evidence) {
    final entry = _firstZipEntry(header);
    if (entry != null) {
      evidence.add('ZIP local header: ${entry.name}');
      if (entry.name.toLowerCase() == 'mimetype' && entry.storedData != null) {
        final mime = ascii
            .decode(entry.storedData!, allowInvalid: true)
            .trim()
            .toLowerCase();
        evidence.add('ZIP stored mimetype: $mime');
        final kind = switch (mime) {
          'application/epub+zip' => FileContentKind.epub,
          'application/vnd.oasis.opendocument.text' => FileContentKind.odfText,
          'application/vnd.oasis.opendocument.spreadsheet' =>
            FileContentKind.odfSheet,
          'application/vnd.oasis.opendocument.presentation' =>
            FileContentKind.odfSlides,
          _ => null,
        };
        if (kind != null) {
          return (
            kind: kind,
            confidence: FileContentConfidence.structureVerified,
          );
        }
      }
      final lowerName = entry.name.toLowerCase();
      if (lowerName == '[content_types].xml') {
        return (
          kind: _ooxmlKind(extension) ?? FileContentKind.ooxmlPackage,
          confidence: FileContentConfidence.containerHint,
        );
      }
      if (lowerName.startsWith('word/')) {
        return (
          kind: FileContentKind.ooxmlWord,
          confidence: FileContentConfidence.containerHint,
        );
      }
      if (lowerName.startsWith('xl/')) {
        return (
          kind: FileContentKind.ooxmlSheet,
          confidence: FileContentConfidence.containerHint,
        );
      }
      if (lowerName.startsWith('ppt/')) {
        return (
          kind: FileContentKind.ooxmlSlides,
          confidence: FileContentConfidence.containerHint,
        );
      }
    }

    final byExtension = _ooxmlKind(extension) ?? _odfKind(extension);
    if (byExtension != null) {
      return (
        kind: byExtension,
        confidence: FileContentConfidence.containerHint,
      );
    }
    if (extension == 'epub') {
      return (
        kind: FileContentKind.epub,
        confidence: FileContentConfidence.containerHint,
      );
    }
    return (
      kind: FileContentKind.zip,
      confidence: FileContentConfidence.signature,
    );
  }

  static FileContentKind? _legacyOfficeKind(String extension) =>
      switch (extension) {
        'doc' || 'dot' => FileContentKind.legacyWord,
        'xls' || 'xlt' || 'xla' => FileContentKind.legacySheet,
        'ppt' || 'pps' || 'pot' => FileContentKind.legacySlides,
        _ => null,
      };

  static FileContentKind? _ooxmlKind(String extension) => switch (extension) {
    'docx' || 'docm' || 'dotx' || 'dotm' => FileContentKind.ooxmlWord,
    'xlsx' ||
    'xlsm' ||
    'xltx' ||
    'xltm' ||
    'xlam' => FileContentKind.ooxmlSheet,
    'pptx' ||
    'pptm' ||
    'potx' ||
    'potm' ||
    'ppsx' ||
    'ppsm' => FileContentKind.ooxmlSlides,
    _ => null,
  };

  static FileContentKind? _odfKind(String extension) => switch (extension) {
    'odt' || 'ott' => FileContentKind.odfText,
    'ods' || 'ots' => FileContentKind.odfSheet,
    'odp' || 'otp' => FileContentKind.odfSlides,
    _ => null,
  };

  static bool _matchesExtension(FileContentKind kind, String extension) {
    if (extension.isEmpty) return true;
    if (kind == FileContentKind.text) {
      // An unknown suffix is a normal text fallback. An explicit Office,
      // archive, image, media or executable suffix is a real mismatch.
      return !_binaryExtensions.contains(extension) &&
          !_officeExtensions.contains(extension);
    }
    final expected = _expectedExtensions[kind];
    if (expected == null || expected.isEmpty) return true;
    return expected.contains(extension);
  }

  static const Set<String> _officeExtensions = {
    'doc',
    'dot',
    'docx',
    'docm',
    'dotx',
    'dotm',
    'xls',
    'xlt',
    'xla',
    'xlsx',
    'xlsm',
    'xltx',
    'xltm',
    'xlam',
    'ppt',
    'pps',
    'pot',
    'pptx',
    'pptm',
    'potx',
    'potm',
    'ppsx',
    'ppsm',
    'odt',
    'ott',
    'ods',
    'ots',
    'odp',
    'otp',
    'epub',
    'rtf',
  };

  static const Set<String> _binaryExtensions = {
    'zip',
    'jar',
    'apk',
    'xpi',
    'crx',
    'nupkg',
    'vsix',
    'cbz',
    '7z',
    'rar',
    'tar',
    'gz',
    'tgz',
    'zst',
    'xz',
    'pdf',
    'png',
    'jpg',
    'jpeg',
    'gif',
    'bmp',
    'webp',
    'ico',
    'tif',
    'tiff',
    'heic',
    'avif',
    'mp3',
    'wav',
    'aac',
    'flac',
    'ogg',
    'm4a',
    'wma',
    'opus',
    'aiff',
    'mp4',
    'mov',
    'avi',
    'mkv',
    'webm',
    'wmv',
    'flv',
    'm4v',
    'mpeg',
    'mpg',
    '3gp',
    'ttf',
    'otf',
    'woff',
    'woff2',
    'ttc',
    'exe',
    'dll',
    'so',
    'dylib',
    'bin',
    'dat',
    'db',
    'sqlite',
    'sqlite3',
    'o',
    'obj',
    'class',
    'pyc',
    'rpm',
    'img',
    'vhd',
    'vhdx',
    'wasm',
    'z',
    'cab',
    'pak',
    'pack',
    'cache',
    'swp',
    'core',
    'lib',
    'kdbx',
    'msg',
    'msi',
  };

  static String? _mimeFor(FileContentKind kind) => switch (kind) {
    FileContentKind.text => 'text/plain',
    FileContentKind.markdown => 'text/markdown',
    FileContentKind.html => 'text/html',
    FileContentKind.xml => 'application/xml',
    FileContentKind.rtf => 'application/rtf',
    FileContentKind.pdf => 'application/pdf',
    FileContentKind.image => 'image/*',
    FileContentKind.audio => 'audio/*',
    FileContentKind.video => 'video/*',
    FileContentKind.font => 'font/*',
    FileContentKind.zip => 'application/zip',
    FileContentKind.gzip => 'application/gzip',
    FileContentKind.sevenZip => 'application/x-7z-compressed',
    FileContentKind.rar => 'application/vnd.rar',
    FileContentKind.tar => 'application/x-tar',
    FileContentKind.ole => 'application/x-ole-storage',
    FileContentKind.legacyWord => 'application/msword',
    FileContentKind.legacySheet => 'application/vnd.ms-excel',
    FileContentKind.legacySlides => 'application/vnd.ms-powerpoint',
    FileContentKind.ooxmlWord =>
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    FileContentKind.ooxmlSheet =>
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    FileContentKind.ooxmlSlides => 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    FileContentKind.ooxmlPackage => 'application/vnd.openxmlformats-package',
    FileContentKind.odfText => 'application/vnd.oasis.opendocument.text',
    FileContentKind.odfSheet =>
      'application/vnd.oasis.opendocument.spreadsheet',
    FileContentKind.odfSlides =>
      'application/vnd.oasis.opendocument.presentation',
    FileContentKind.odfPackage => 'application/vnd.oasis.opendocument.package',
    FileContentKind.epub => 'application/epub+zip',
    FileContentKind.executable => 'application/octet-stream',
    FileContentKind.binary => 'application/octet-stream',
    FileContentKind.unknown => null,
    FileContentKind.otherArchive => 'application/octet-stream',
  };

  static const Map<FileContentKind, Set<String>> _expectedExtensions = {
    FileContentKind.text: {
      'txt',
      'text',
      'log',
      'log2',
      'json',
      'json5',
      'jsonl',
      'ndjson',
      'yaml',
      'yml',
      'toml',
      'ini',
      'cfg',
      'conf',
      'env',
      'properties',
      'md',
      'markdown',
      'rst',
      'adoc',
      'asciidoc',
      'org',
      'tex',
      'bib',
      'bas',
      'vba',
      'vb',
      'vbs',
      'dart',
      'js',
      'ts',
      'jsx',
      'tsx',
      'py',
      'rb',
      'go',
      'rs',
      'java',
      'kt',
      'swift',
      'c',
      'cpp',
      'h',
      'hpp',
      'cs',
      'php',
      'sh',
      'bash',
      'zsh',
      'ps1',
      'bat',
      'r',
      'lua',
      'vim',
      'sql',
      'html',
      'htm',
      'xhtml',
      'xml',
      'xsd',
      'xsl',
      'xslt',
      'plist',
      'csv',
      'tsv',
      'rtf',
      'eml',
      'srt',
      'vtt',
      'lrc',
      'makefile',
      'dockerfile',
      'gitignore',
      'gitattributes',
      'editorconfig',
    },
    FileContentKind.html: {'html', 'htm', 'xhtml'},
    FileContentKind.xml: {
      'xml',
      'xsd',
      'xsl',
      'xslt',
      'plist',
      'xaml',
      'resx',
      'csproj',
      'vcxproj',
      'props',
      'targets',
      'nuspec',
      'storyboard',
      'xib',
      'xcscheme',
      'xcworkspacedata',
      'entitlements',
      'strings',
      'kbdx',
    },
    FileContentKind.rtf: {'rtf'},
    FileContentKind.pdf: {'pdf'},
    FileContentKind.image: {
      'png',
      'jpg',
      'jpeg',
      'gif',
      'bmp',
      'webp',
      'svg',
      'ico',
      'tif',
      'tiff',
      'heic',
      'avif',
    },
    FileContentKind.audio: {
      'mp3',
      'wav',
      'aac',
      'flac',
      'ogg',
      'm4a',
      'wma',
      'opus',
      'aiff',
    },
    FileContentKind.video: {
      'mp4',
      'mov',
      'avi',
      'mkv',
      'webm',
      'wmv',
      'flv',
      'm4v',
      'mpeg',
      'mpg',
      '3gp',
    },
    FileContentKind.font: {'ttf', 'otf', 'woff', 'woff2', 'ttc'},
    FileContentKind.zip: {
      'zip',
      'jar',
      'apk',
      'xpi',
      'crx',
      'nupkg',
      'vsix',
      'cbz',
      'epub',
    },
    FileContentKind.gzip: {'gz', 'tgz'},
    FileContentKind.sevenZip: {'7z'},
    FileContentKind.rar: {'rar'},
    FileContentKind.tar: {'tar'},
    FileContentKind.ole: {'doc', 'xls', 'ppt', 'msi', 'msg'},
    FileContentKind.legacyWord: {'doc', 'dot'},
    FileContentKind.legacySheet: {'xls', 'xlt', 'xla'},
    FileContentKind.legacySlides: {'ppt', 'pps', 'pot'},
    FileContentKind.ooxmlWord: {'docx', 'docm', 'dotx', 'dotm'},
    FileContentKind.ooxmlSheet: {'xlsx', 'xlsm', 'xltx', 'xltm', 'xlam'},
    FileContentKind.ooxmlSlides: {
      'pptx',
      'pptm',
      'potx',
      'potm',
      'ppsx',
      'ppsm',
    },
    FileContentKind.ooxmlPackage: {'docx', 'docm', 'xlsx', 'xlsm', 'pptx'},
    FileContentKind.odfText: {'odt', 'ott'},
    FileContentKind.odfSheet: {'ods', 'ots'},
    FileContentKind.odfSlides: {'odp', 'otp'},
    FileContentKind.odfPackage: {'odt', 'ods', 'odp'},
    FileContentKind.epub: {'epub'},
  };

  static String _extensionOf(String name) {
    final lower = name.toLowerCase();
    final slash = lower.lastIndexOf('/');
    final backslash = lower.lastIndexOf('\\');
    final basename = lower.substring(
      (slash > backslash ? slash : backslash) + 1,
    );
    final dot = basename.lastIndexOf('.');
    return dot < 0 ? '' : basename.substring(dot + 1);
  }

  static bool _isZip(Uint8List header) =>
      _hasPrefix(header, _zipSignature) ||
      _hasPrefix(header, _emptyZipSignature) ||
      _hasPrefix(header, _spannedZipSignature);

  static bool _looksLikeRtf(Uint8List header) {
    var start = 0;
    if (header.length >= 3 &&
        header[0] == 0xEF &&
        header[1] == 0xBB &&
        header[2] == 0xBF) {
      start = 3;
    }
    while (start < header.length &&
        (header[start] == 0x20 ||
            header[start] == 0x09 ||
            header[start] == 0x0A ||
            header[start] == 0x0D)) {
      start++;
    }
    return header.length - start >= 5 &&
        header[start] == 0x7B &&
        header[start + 1] == 0x5C &&
        header[start + 2] == 0x72 &&
        header[start + 3] == 0x74 &&
        header[start + 4] == 0x66;
  }

  static _ZipEntry? _firstZipEntry(Uint8List header) {
    if (header.length < 30 || !_hasPrefix(header, _zipSignature)) return null;
    final method = _u16(header, 8);
    final compressedSize = _u32(header, 18);
    final nameLength = _u16(header, 26);
    final extraLength = _u16(header, 28);
    const nameStart = 30;
    final nameEnd = nameStart + nameLength;
    if (nameEnd > header.length) return null;
    final name = utf8.decode(
      Uint8List.sublistView(header, nameStart, nameEnd),
      allowMalformed: true,
    );
    final dataStart = nameEnd + extraLength;
    Uint8List? storedData;
    if (method == 0 &&
        compressedSize >= 0 &&
        dataStart <= header.length &&
        compressedSize <= header.length - dataStart) {
      storedData = Uint8List.sublistView(
        header,
        dataStart,
        dataStart + compressedSize,
      );
    }
    return _ZipEntry(name: name, storedData: storedData);
  }

  static int _u16(Uint8List bytes, int offset) =>
      bytes[offset] | (bytes[offset + 1] << 8);

  static int _u32(Uint8List bytes, int offset) =>
      bytes[offset] |
      (bytes[offset + 1] << 8) |
      (bytes[offset + 2] << 16) |
      (bytes[offset + 3] << 24);

  static bool _hasPrefix(Uint8List bytes, List<int> prefix) {
    if (bytes.length < prefix.length) return false;
    for (var i = 0; i < prefix.length; i++) {
      if (bytes[i] != prefix[i]) return false;
    }
    return true;
  }

  static const _oleSignature = <int>[
    0xD0,
    0xCF,
    0x11,
    0xE0,
    0xA1,
    0xB1,
    0x1A,
    0xE1,
  ];
  static const _zipSignature = <int>[0x50, 0x4B, 0x03, 0x04];
  static const _emptyZipSignature = <int>[0x50, 0x4B, 0x05, 0x06];
  static const _spannedZipSignature = <int>[0x50, 0x4B, 0x07, 0x08];
  static const _pdfSignature = <int>[0x25, 0x50, 0x44, 0x46];
  static const _pngSignature = <int>[0x89, 0x50, 0x4E, 0x47];
  static const _jpegSignature = <int>[0xFF, 0xD8, 0xFF];
  static const _gifSignature = <int>[0x47, 0x49, 0x46, 0x38];
  static const _bmpSignature = <int>[0x42, 0x4D];
  static const _sevenZipSignature = <int>[0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C];
  static const _rarSignature = <int>[0x52, 0x61, 0x72, 0x21, 0x1A, 0x07];
  static const _gzipSignature = <int>[0x1F, 0x8B];
  static const _xzSignature = <int>[0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00];
  static const _zstdSignature = <int>[0x28, 0xB5, 0x2F, 0xFD];
  static const _elfSignature = <int>[0x7F, 0x45, 0x4C, 0x46];
  static const _peSignature = <int>[0x4D, 0x5A];
}

class _ZipEntry {
  const _ZipEntry({required this.name, this.storedData});

  final String name;
  final Uint8List? storedData;
}
