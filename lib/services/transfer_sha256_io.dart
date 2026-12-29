import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';

import 'transfer_sha256.dart';

// Load once per isolate. Do not switch providers partway through a stream.
// A failure after initialization must fail the transfer before publication.
final _create = _selectProvider();
bool get nativeAvailable => _create != null;
TransferSha256? newNativeHash() => _create?.call();

TransferSha256 Function()? _selectProvider() {
  try {
    final _Provider provider;
    if (Platform.isWindows) {
      provider = _Cng();
    } else if (Platform.isMacOS) {
      provider = _CommonCrypto();
    } else {
      return null;
    }
    _NativeHash create() => _NativeHash(provider);
    final probe = create();
    try {
      probe.add([97]);
      probe.add([98, 99]);
      if (probe.finish() != sha256.convert([97, 98, 99])) return null;
    } finally {
      probe.dispose();
    }
    return create;
  } catch (_) {
    return null;
  }
}

abstract interface class _Provider {
  Pointer<Void> start();
  bool update(Pointer<Void> state, Pointer<Uint8> bytes, int length);
  bool finish(Pointer<Void> state, Pointer<Uint8> result);
  void release(Pointer<Void> state);
}

class _NativeHash implements TransferSha256 {
  _NativeHash(this._provider) : _state = _provider.start();

  final _Provider _provider;
  Pointer<Void> _state;
  Pointer<Uint8> _buffer = nullptr;
  static const _capacity = 256 * 1024;

  @override
  void add(List<int> chunk) {
    if (_state == nullptr) throw StateError('Hash already closed');
    if (chunk.isEmpty) return;
    if (_buffer == nullptr) _buffer = malloc<Uint8>(_capacity);
    final bytes = _buffer.asTypedList(_capacity);
    for (var at = 0; at < chunk.length; at += _capacity) {
      final length = (chunk.length - at).clamp(0, _capacity);
      bytes.setRange(0, length, chunk, at);
      if (!_provider.update(_state, _buffer, length)) {
        throw StateError('Could not update SHA-256');
      }
    }
  }

  @override
  Digest finish() {
    if (_state == nullptr) throw StateError('Hash already closed');
    try {
      if (_buffer == nullptr) _buffer = malloc<Uint8>(32);
      if (!_provider.finish(_state, _buffer)) {
        throw StateError('Could not finish SHA-256');
      }
      return Digest(Uint8List.fromList(_buffer.asTypedList(32)));
    } finally {
      dispose();
    }
  }

  @override
  void dispose() {
    if (_state == nullptr) return;
    _provider.release(_state);
    _state = nullptr;
    if (_buffer != nullptr) malloc.free(_buffer);
    _buffer = nullptr;
  }
}

// CommonCrypto/CommonDigest.h defines CC_SHA256_CTX as 2 + 8 + 16 CC_LONGs.
class _CommonCrypto implements _Provider {
  final _lib = DynamicLibrary.process();
  late final _init = _lib
      .lookupFunction<
        Int32 Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('CC_SHA256_Init');
  late final _update = _lib
      .lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<Uint8>, Uint32),
        int Function(Pointer<Void>, Pointer<Uint8>, int)
      >('CC_SHA256_Update');
  late final _finish = _lib
      .lookupFunction<
        Int32 Function(Pointer<Uint8>, Pointer<Void>),
        int Function(Pointer<Uint8>, Pointer<Void>)
      >('CC_SHA256_Final');

  @override
  Pointer<Void> start() {
    final init = _init;
    final state = calloc<Uint32>(26).cast<Void>();
    if (init(state) == 1) return state;
    calloc.free(state);
    throw StateError('Could not initialize SHA-256');
  }

  @override
  bool update(Pointer<Void> state, Pointer<Uint8> bytes, int length) =>
      _update(state, bytes, length) == 1;

  @override
  bool finish(Pointer<Void> state, Pointer<Uint8> result) =>
      _finish(result, state) == 1;

  @override
  void release(Pointer<Void> state) => calloc.free(state);
}

class _Cng implements _Provider {
  final _lib = DynamicLibrary.open('bcrypt.dll');
  late final _init = _lib
      .lookupFunction<
        Int32 Function(
          Pointer<Void>,
          Pointer<Pointer<Void>>,
          Pointer<Uint8>,
          Uint32,
          Pointer<Uint8>,
          Uint32,
          Uint32,
        ),
        int Function(
          Pointer<Void>,
          Pointer<Pointer<Void>>,
          Pointer<Uint8>,
          int,
          Pointer<Uint8>,
          int,
          int,
        )
      >('BCryptCreateHash');
  late final _update = _lib
      .lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<Uint8>, Uint32, Uint32),
        int Function(Pointer<Void>, Pointer<Uint8>, int, int)
      >('BCryptHashData');
  late final _finish = _lib
      .lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<Uint8>, Uint32, Uint32),
        int Function(Pointer<Void>, Pointer<Uint8>, int, int)
      >('BCryptFinishHash');
  late final _destroy = _lib
      .lookupFunction<
        Int32 Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('BCryptDestroyHash');

  @override
  Pointer<Void> start() => using((arena) {
    // BCRYPT_SHA256_ALG_HANDLE is a Windows 10+ pseudo-handle. CNG allocates
    // and frees the backing object with BCryptCreateHash/BCryptDestroyHash.
    final algorithm = Pointer<Void>.fromAddress(0x41);
    final handle = arena<Pointer<Void>>();
    if (_init(algorithm, handle, nullptr, 0, nullptr, 0, 0) != 0 ||
        handle.value == nullptr) {
      throw StateError('Could not initialize SHA-256');
    }
    return handle.value;
  });

  @override
  bool update(Pointer<Void> state, Pointer<Uint8> bytes, int length) =>
      _update(state, bytes, length, 0) == 0;

  @override
  bool finish(Pointer<Void> state, Pointer<Uint8> result) =>
      _finish(state, result, 32, 0) == 0;

  @override
  void release(Pointer<Void> state) => _destroy(state);
}
