import 'package:crypto/crypto.dart';

import 'transfer_sha256_stub.dart'
    if (dart.library.io) 'transfer_sha256_io.dart'
    as platform;

/// One incremental SHA-256 per active content stream. Only the implementation
/// changes across platforms. Saved digests and recovery proofs use the same
/// bytes as package:crypto. Always dispose, including on early stream exit.
abstract interface class TransferSha256 {
  factory TransferSha256() => platform.newNativeHash() ?? _DartHash();

  static bool get nativeAvailable => platform.nativeAvailable;

  void add(List<int> chunk);
  Digest finish();
  void dispose();
}

Future<Digest> transferSha256(Stream<List<int>> contents) async {
  final hash = TransferSha256();
  try {
    await for (final chunk in contents) {
      hash.add(chunk);
    }
    return hash.finish();
  } finally {
    hash.dispose();
  }
}

class _Result implements Sink<Digest> {
  late final Digest value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

class _DartHash implements TransferSha256 {
  final _result = _Result();
  late final _sink = sha256.startChunkedConversion(_result);
  bool _closed = false;

  @override
  void add(List<int> chunk) {
    if (_closed) throw StateError('Hash already closed');
    _sink.add(chunk);
  }

  @override
  Digest finish() {
    if (_closed) throw StateError('Hash already closed');
    _closed = true;
    _sink.close();
    return _result.value;
  }

  @override
  void dispose() => _closed = true;
}
