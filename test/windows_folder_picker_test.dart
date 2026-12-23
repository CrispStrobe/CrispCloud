import 'package:crisp_cloud/services/windows_folder_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const home = r'C:\Users\fixture';
  const env = {'USERPROFILE': home, 'HOME': '/c/ignored'};

  test(
    'Windows folder picker rejects drive-relative and root-relative hints',
    () async {
      for (final hint in ['/', r'\Windows', 'C:Dokumente und Einstellungen']) {
        final result = await pickWindowsFolder(
          initialDirectory: hint,
          environment: env,
          exists: (path) async {
            expect(path, home);
            return true;
          },
          showDialog: ({initialDirectory}) async {
            expect(initialDirectory, home);
            return null;
          },
          verifySelection: (_) async =>
              fail('A cancellation cannot select a folder'),
        );
        expect(result, isNull);
      }
    },
  );

  test(
    'an invalid Windows starting folder retries once without a hint',
    () async {
      final attempts = <String?>[];
      const chosen = r'D:\Projects';
      final result = await pickWindowsFolder(
        initialDirectory: r'C:\Old',
        environment: env,
        exists: (_) async => true,
        showDialog: ({initialDirectory}) async {
          attempts.add(initialDirectory);
          if (attempts.length == 1) {
            throw PlatformException(code: 'System error', details: -2147024809);
          }
          return chosen;
        },
        verifySelection: (path) async => expect(path, chosen),
      );
      expect(attempts, [r'C:\Old', null]);
      expect(result, chosen);
    },
  );

  test(
    'a folder-access error is kept separate from picker initialization',
    () async {
      const chosen = r'C:\Dokumente und Einstellungen';
      await expectLater(
        pickWindowsFolder(
          environment: env,
          exists: (_) async => true,
          showDialog: ({initialDirectory}) async => chosen,
          verifySelection: (path) async => throw WindowsFolderFailure(
            WindowsFolderProblem.inaccessible,
            path: path,
          ),
        ),
        throwsA(
          isA<WindowsFolderFailure>()
              .having((error) => error.path, 'path', chosen)
              .having(
                (error) => error.message('de'),
                'German help',
                contains('Datei-Explorer'),
              ),
        ),
      );
    },
  );
}
