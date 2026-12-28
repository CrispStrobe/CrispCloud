import 'dart:io' show Directory;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show NumberFormat;

import '../l10n/archive_creation_strings.dart';
import '../services/native_system.dart';

typedef ArchiveFreeSpace = ({int? temporary, int? destination});

ArchiveFreeSpace _readSpace(String directory) => (
  temporary: freeDiskBytes(Directory.systemTemp.path),
  destination: freeDiskBytes(directory),
);

/// Keep a slow or disconnected mount off the UI isolate. The figures are an
/// advisory snapshot. Two paths may share capacity, so never add them up.
Future<ArchiveFreeSpace> readArchiveFreeSpace(String directory) =>
    compute(_readSpace, directory);

class ArchiveZipSpace extends StatefulWidget {
  const ArchiveZipSpace({
    super.key,
    required this.directory,
    this.read = readArchiveFreeSpace,
  });

  final String directory;
  final Future<ArchiveFreeSpace> Function(String) read;

  @override
  State<ArchiveZipSpace> createState() => _ArchiveZipSpaceState();
}

class _ArchiveZipSpaceState extends State<ArchiveZipSpace> {
  late Future<ArchiveFreeSpace> _snapshot = widget.read(widget.directory);

  @override
  void didUpdateWidget(ArchiveZipSpace oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.directory != oldWidget.directory ||
        widget.read != oldWidget.read) {
      _snapshot = widget.read(widget.directory);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<ArchiveFreeSpace>(
    future: _snapshot,
    builder: (context, snapshot) {
      final space = snapshot.data;
      if (snapshot.connectionState != ConnectionState.done ||
          space == null ||
          (space.temporary == null && space.destination == null)) {
        return const SizedBox.shrink();
      }
      final number = NumberFormat(
        '0.#',
        Localizations.localeOf(context).toLanguageTag(),
      );
      String amount(int? bytes) =>
          bytes == null ? '—' : number.format(bytes / (1 << 30));
      return Text(
        archiveCreationText(
          context,
          'Free space in GiB · temporary drive {0} · destination {1}',
          [amount(space.temporary), amount(space.destination)],
        ),
        style: Theme.of(context).textTheme.bodySmall,
      );
    },
  );
}
