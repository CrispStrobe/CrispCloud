import 'dart:async';
import 'dart:io';

import 'package:crisp_cloud/widgets/archive_zip_space.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'native archive space reads both directories outside the UI isolate',
    () async {
      final path = Directory.systemTemp.path;
      final space = await readArchiveFreeSpace(path);
      expect(space.temporary, greaterThan(0));
      expect(space.destination, greaterThan(0));
      final missing = await readArchiveFreeSpace(
        '$path/does-not-exist-${DateTime.now().microsecondsSinceEpoch}',
      );
      expect(missing.temporary, greaterThan(0));
      expect(missing.destination, isNull);
    },
    skip: !(Platform.isWindows || Platform.isLinux || Platform.isMacOS),
  );

  testWidgets(
    'a slow disk probe stays optional and refreshes on destination change',
    (tester) async {
      final first = Completer<ArchiveFreeSpace>();
      var reads = 0;
      Future<ArchiveFreeSpace> read(String path) async {
        reads++;
        if (path == '/first') return first.future;
        if (path == '/second') return (temporary: 0, destination: null);
        throw const FileSystemException('offline');
      }

      Future<void> show(String path) async {
        await tester.pumpWidget(
          MaterialApp(
            home: ArchiveZipSpace(directory: path, read: read),
          ),
        );
        await tester.pump();
      }

      await show('/first');
      await show('/first');
      expect(reads, 1);
      expect(find.textContaining('Free space'), findsNothing);
      first.complete((temporary: 7 << 30, destination: 15 << 29));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('temporary drive 7 · destination 7.5'),
        findsOneWidget,
      );
      await show('/second');
      expect(
        find.textContaining('temporary drive 0 · destination —'),
        findsOneWidget,
      );
      await show('/offline');
      expect(find.textContaining('Free space'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
