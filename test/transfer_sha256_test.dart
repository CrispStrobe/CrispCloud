@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:crisp_cloud/services/transfer_sha256.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'desktop transfer verification can use the platform SHA-256 provider',
    () {
      if (Platform.isWindows || Platform.isMacOS) {
        expect(TransferSha256.nativeAvailable, isTrue);
      }
    },
  );

  test(
    'chunk boundaries, offsets and concurrent streams preserve all bytes',
    () async {
      final bytes = Uint8List(700003);
      for (var i = 0; i < bytes.length; i++) {
        bytes[i] = i * 31 + (i >> 10);
      }
      final chunks = <List<int>>[
        const [],
        bytes.take(17).toList(),
        Uint8List.sublistView(bytes, 17, 100),
        Uint8List.sublistView(bytes, 100, 699999),
        bytes.sublist(699999),
      ];
      final other = chunks.reversed.toList();
      final digests = await Future.wait([
        transferSha256(Stream.fromIterable(chunks)),
        transferSha256(Stream.fromIterable(other)),
        transferSha256(const Stream.empty()),
      ]);
      expect(digests, [
        sha256.convert(bytes),
        sha256.convert(other.expand((chunk) => chunk).toList()),
        sha256.convert([]),
      ]);
    },
  );

  test('failed or abandoned streams never return a partial digest', () async {
    Stream<List<int>> failed() async* {
      yield [1, 2];
      throw StateError('read failed');
    }

    await expectLater(transferSha256(failed()), throwsStateError);
    final hash = TransferSha256()..add([1]);
    hash.dispose();
    hash.dispose();
    expect(hash.finish, throwsStateError);
    expect(() => hash.add([2]), throwsStateError);
    final good = TransferSha256()..add([1, 2]);
    expect(good.finish(), sha256.convert([1, 2]));
    expect(good.finish, throwsStateError);
    good.dispose();
  });
}
