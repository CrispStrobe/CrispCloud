// models/file_item.dart

import 'package:cross_file/cross_file.dart'; // Add this import

class FileItem {
  final String name;
  final String? path;
  final String? uuid;

  /// Storage/account scope for rows in collections and cross-source results.
  /// Unscoped legacy rows remain comparable only with other unscoped rows.
  final String? storageId;
  final bool isFolder;
  final int? size;
  final DateTime? updatedAt;
  final XFile? xFile;

  /// Extra provider-specific metadata not covered by the standard fields.
  final Map<String, dynamic>? metadata;

  /// Identity of the immutable encrypted object referenced by an Internxt row.
  String? get internxtFileId => metadata?['internxtFileId'] is String
      ? metadata!['internxtFileId'] as String
      : null;

  /// Whether this item is a symbolic link (detected on local filesystem).
  final bool? isSymlink;

  /// A regular file whose filesystem object has multiple directory entries.
  final bool isHardLink;

  /// The target path of a symbolic link.
  final String? symlinkTarget;

  /// Pre-calculated folder size (populated on demand, not by default listing).
  final int? calculatedSize;

  FileItem({
    required this.name,
    this.path,
    this.uuid,
    this.storageId,
    required this.isFolder,
    this.size,
    this.updatedAt,
    this.xFile,
    this.metadata,
    this.isSymlink,
    this.isHardLink = false,
    this.symlinkTarget,
    this.calculatedSize,
  });

  /// File extension (lowercase), or empty string for folders / files without extension.
  String get extension => isFolder
      ? ''
      : (name.contains('.') ? name.split('.').last.toLowerCase() : '');

  /// Display size: uses [calculatedSize] if available, else [size].
  int? get displaySize => calculatedSize ?? size;

  String get sizeFormatted {
    final s = displaySize;
    if (s == null) return '';
    if (s < 1024) return '$s B';
    if (s < 1024 * 1024) return '${(s / 1024).toStringAsFixed(1)} KB';
    if (s < 1024 * 1024 * 1024) {
      return '${(s / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(s / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }

  /// Create a copy with selectively overridden fields.
  FileItem copyWith({
    String? name,
    String? path,
    String? uuid,
    String? storageId,
    bool? isFolder,
    int? size,
    DateTime? updatedAt,
    XFile? xFile,
    Map<String, dynamic>? metadata,
    bool? isSymlink,
    bool? isHardLink,
    String? symlinkTarget,
    int? calculatedSize,
    bool clearCalculatedSize = false,
  }) {
    return FileItem(
      name: name ?? this.name,
      path: path ?? this.path,
      uuid: uuid ?? this.uuid,
      storageId: storageId ?? this.storageId,
      isFolder: isFolder ?? this.isFolder,
      size: size ?? this.size,
      updatedAt: updatedAt ?? this.updatedAt,
      xFile: xFile ?? this.xFile,
      metadata: metadata ?? this.metadata,
      isSymlink: isSymlink ?? this.isSymlink,
      isHardLink: isHardLink ?? this.isHardLink,
      symlinkTarget: symlinkTarget ?? this.symlinkTarget,
      calculatedSize: clearCalculatedSize
          ? null
          : calculatedSize ?? this.calculatedSize,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FileItem &&
          runtimeType == other.runtimeType &&
          storageId == other.storageId &&
          (uuid != null
              ? uuid == other.uuid
              : other.uuid == null && path != null && path == other.path);

  @override
  int get hashCode => uuid == null && path == null
      ? identityHashCode(this)
      : Object.hash(storageId, uuid ?? path);
}
