import 'dart:async';

import 'package:crisp_storage/crisp_storage.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:test/test.dart';

void main() {
  group('withSftpFile', () {
    test(
      'returns the result after closing the same handle exactly once',
      () async {
        final file = _FileHandle();
        final result = await withSftpFile(file, (opened) async {
          expect(identical(opened, file), isTrue);
          expect(file.closeCalls, 0);
          return 'downloaded';
        });
        expect(result, 'downloaded');
        expect(file.closeCalls, 1);
      },
    );

    test('keeps the handle open while the operation is pending', () async {
      final body = Completer<int>();
      final file = _FileHandle();
      final result = withSftpFile(file, (_) => body.future);
      expect(file.closeCalls, 0);
      body.complete(23);
      expect(await result, 23);
      expect(file.closeCalls, 1);
    });

    test('closes after a synchronous operation failure', () async {
      final file = _FileHandle();
      final failure = StateError('failed before the first read');
      await expectLater(
        withSftpFile<void>(file, (_) => throw failure),
        throwsA(same(failure)),
      );
      expect(file.closeCalls, 1);
    });

    test(
      'preserves the original error and stack when CLOSE also fails',
      () async {
        final failure = StateError('read failed');
        final originalStack = StackTrace.fromString(
          'original read failure stack',
        );
        final file = _FileHandle(closeError: StateError('close failed'));
        try {
          await withSftpFile<void>(file, (_) async {
            Error.throwWithStackTrace(failure, originalStack);
          });
          fail('Expected the read failure');
        } catch (error, stack) {
          expect(error, same(failure));
          expect(stack.toString(), originalStack.toString());
        }
        expect(file.closeCalls, 1);
      },
    );

    test('propagates a CLOSE failure after a successful operation', () async {
      final failure = StateError('close failed');
      final file = _FileHandle(closeError: failure);
      await expectLater(
        withSftpFile(file, (_) async => 'read succeeded'),
        throwsA(same(failure)),
      );
      expect(file.closeCalls, 1);
    });

    test('waits for cleanup before reporting an operation failure', () async {
      final gate = Completer<void>();
      final file = _FileHandle(closeGate: gate.future);
      final failure = StateError('read failed');
      var completed = false;
      final result = withSftpFile<void>(file, (_) async => throw failure);
      final assertion = expectLater(
        result.whenComplete(() => completed = true),
        throwsA(same(failure)),
      );
      await file.closeStarted.future;
      expect(completed, isFalse);
      gate.complete();
      await assertion;
      expect(completed, isTrue);
      expect(file.closeCalls, 1);
    });
  });
}

class _FileHandle implements SftpFile {
  _FileHandle({this.closeError, this.closeGate});

  final Object? closeError;
  final Future<void>? closeGate;
  final closeStarted = Completer<void>();
  int closeCalls = 0;

  @override
  Future<void> close() async {
    closeCalls++;
    closeStarted.complete();
    await closeGate;
    if (closeError != null) throw closeError!;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'Unexpected file operation: ${invocation.memberName}',
  );
}
