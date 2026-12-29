import 'dart:async';
import 'dart:io' show Directory, File, Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart' show IconData, Icons;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../services/native_file_operations.dart';
import '../utils/native_home_directory.dart';
import 'bookmarks_provider.dart' show Bookmark;

/// A volume/drive entry shown in the drive bar.
class DriveEntry {
  final String path;
  final String label;
  final IconData icon;
  final Bookmark? bookmark;
  final bool isHome;

  const DriveEntry({
    required this.path,
    required this.label,
    required this.icon,
    this.bookmark,
    this.isHome = false,
  });
}

/// Provider that caches the list of local drives/volumes.
final drivesProvider = FutureProvider<List<DriveEntry>>((ref) async {
  if (kIsWeb) return [];
  if (Platform.isMacOS) return _macVolumes();
  if (Platform.isLinux) return _linuxMounts();
  if (Platform.isWindows) return _windowsDrives();
  return [];
});

/// Schedules one reload for both panes and keeps provider notifications
/// outside widget builds.
final scheduleDriveRefreshProvider = Provider<void Function()>((ref) {
  var scheduled = false;
  var disposed = false;
  ref.onDispose(() => disposed = true);

  return () {
    if (scheduled || !ref.exists(drivesProvider)) return;
    scheduled = true;
    scheduleMicrotask(() {
      scheduled = false;
      if (disposed) return;
      // Rebuild immediately here. Lazy invalidation can defer a synchronous
      // loading notification until the panel header next watches the provider.
      ref.invalidate(drivesProvider);
      ref.read(drivesProvider);
    });
  };
});

Future<List<DriveEntry>> _macVolumes() async {
  final home = Platform.environment['HOME'] ?? '/Users';
  final paths = await const NativeFileOperations().mountedVolumePaths();
  final volumes = {...?paths}.where(_isMacVolumePath).toList()..sort();
  return [
    DriveEntry(path: home, label: 'Home', icon: Icons.home, isHome: true),
    for (final path in volumes)
      DriveEntry(path: path, label: p.basename(path), icon: Icons.storage),
  ];
}

bool _isMacVolumePath(String path) =>
    p.dirname(path) == '/Volumes' && !p.basename(path).startsWith('.');

Future<List<DriveEntry>> _linuxMounts() async {
  try {
    final entries = <DriveEntry>[];
    final home = Platform.environment['HOME'] ?? '/home';
    entries.add(
      DriveEntry(path: home, label: 'Home', icon: Icons.home, isHome: true),
    );
    entries.add(const DriveEntry(path: '/', label: '/', icon: Icons.computer));

    final mountsFile = File('/proc/mounts');
    if (await mountsFile.exists()) {
      final lines = await mountsFile.readAsLines();
      for (final line in lines) {
        final parts = line.split(' ');
        if (parts.length < 2) continue;
        final mountPoint = parts[1].replaceAll(r'\040', ' ');
        final fsType = parts.length > 2 ? parts[2] : '';
        // Skip system pseudo-filesystems
        if (const {
          'proc',
          'sysfs',
          'devtmpfs',
          'devpts',
          'tmpfs',
          'cgroup',
          'bpf',
          'pstore',
          'autofs',
          'mqueue',
          'hugetlbfs',
          'debugfs',
          'tracefs',
          'securityfs',
          'configfs',
          'fusectl',
          'none',
        }.contains(fsType)) {
          continue;
        }
        if (mountPoint == '/' || mountPoint == home) continue;
        if (mountPoint.startsWith('/dev') ||
            mountPoint.startsWith('/proc') ||
            mountPoint.startsWith('/sys') ||
            mountPoint.startsWith('/run')) {
          continue;
        }
        final label = mountPoint.split('/').last;
        entries.add(
          DriveEntry(
            path: mountPoint,
            label: label.isEmpty ? mountPoint : label,
            icon: Icons.usb,
          ),
        );
      }
    }
    return entries;
  } catch (e) {
    // TODO: add logging
    return [];
  }
}

Future<List<DriveEntry>> _windowsDrives() async {
  final entries = <DriveEntry>[];
  final home = nativeHomeDirectory(Platform.environment, windows: true);
  if (home != null && await Directory(home).exists()) {
    entries.add(
      DriveEntry(path: home, label: 'Home', icon: Icons.home, isHome: true),
    );
  }
  // Probe drive roots directly. wmic is absent on recent Windows builds and
  // is blocked by some enterprise policies.
  for (var index = 0; index < 26; index++) {
    final letter = String.fromCharCode(65 + index);
    final root = '$letter:\\';
    try {
      if (!Directory(root).existsSync()) continue;
      entries.add(
        DriveEntry(path: root, label: '$letter:', icon: Icons.storage),
      );
    } catch (_) {
      // An empty removable drive can throw; skip it.
    }
  }
  return entries;
}
