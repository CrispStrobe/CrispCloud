import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:dartssh2/src/message/msg_channel.dart';
import 'package:dartssh2/src/sftp/sftp_packet.dart';
import 'package:dartssh2/src/ssh_channel.dart';
import 'package:dartssh2/src/ssh_message.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late _DirectoryPeer peer;

  setUp(() {
    peer = _DirectoryPeer();
  });
  tearDown(() => peer.dispose());

  group('SFTP directory handle lifecycle', () {
    test(
      'normal EOF releases the handle once and leaves the session usable',
      () async {
        final names = await peer.client.listdir('/directory');

        expect(names.map((name) => name.filename), ['first.txt', 'second.txt']);
        expect(peer.opened, hasLength(1));
        expect(peer.reads, hasLength(2));
        expect(peer.closed, hasLength(1));
        expect(peer.activeHandles, isEmpty);
        expect((await peer.client.stat('/healthy')).size, 42);
      },
    );

    test('an empty directory still releases its acquired handle', () async {
      peer.onRead = (request, _) => _status(request.requestId, 1, 'EOF');

      expect(await peer.client.listdir('/empty'), isEmpty);
      expect(peer.reads, hasLength(1));
      expect(peer.closed, hasLength(1));
      expect(peer.activeHandles, isEmpty);
    });

    test('failed OPENDIR does not try to close an unacquired handle', () async {
      peer.openFailure = 3;

      await expectLater(peer.client.listdir('/denied'), throwsA(_code(3)));
      expect(peer.opened, hasLength(1));
      expect(peer.reads, isEmpty);
      expect(peer.closed, isEmpty);
      expect(peer.activeHandles, isEmpty);
    });

    test(
      'canceling after one batch releases the handle without another READDIR',
      () async {
        final iterator = StreamIterator(peer.client.readdir('/directory'));
        expect(await iterator.moveNext(), isTrue);
        expect(iterator.current, hasLength(2));

        await iterator.cancel();

        expect(peer.reads, hasLength(1));
        expect(peer.closed, hasLength(1));
        expect(peer.activeHandles, isEmpty);
        expect((await peer.client.stat('/healthy')).size, 42);
      },
    );

    test(
      'a READDIR error releases the handle before reporting failure',
      () async {
        peer.onRead = (request, _) =>
            _status(request.requestId, 3, 'read denied');

        await expectLater(peer.client.listdir('/directory'), throwsA(_code(3)));

        expect(peer.closed, hasLength(1));
        expect(peer.activeHandles, isEmpty);
        expect((await peer.client.stat('/healthy')).size, 42);
      },
    );

    test('an unexpected READDIR reply also releases the handle', () async {
      peer.onRead = (request, _) =>
          SftpAttrsPacket(request.requestId, SftpFileAttrs(size: 99));

      await expectLater(
        peer.client.listdir('/directory'),
        throwsA(
          isA<SftpError>().having(
            (error) => error.message,
            'message',
            'Unexpected reply',
          ),
        ),
      );

      expect(peer.closed, hasLength(1));
      expect(peer.activeHandles, isEmpty);
      expect((await peer.client.stat('/healthy')).size, 42);
    });

    test('a close error after normal EOF is reported', () async {
      peer.closeFailure = 4;

      await expectLater(peer.client.listdir('/directory'), throwsA(_code(4)));

      expect(peer.reads, hasLength(2));
      expect(peer.closed, hasLength(1));
      // The peer rejected CLOSE; the client must not claim normal completion.
      expect(peer.activeHandles, hasLength(1));
    });

    test(
      'a cleanup error does not replace the original READDIR error',
      () async {
        peer.onRead = (request, _) =>
            _status(request.requestId, 3, 'read denied');
        peer.closeFailure = 4;

        await expectLater(
          peer.client.listdir('/directory'),
          throwsA(
            _code(3).having((error) => error.message, 'message', 'read denied'),
          ),
        );

        expect(peer.closed, hasLength(1));
        expect(peer.activeHandles, hasLength(1));
        expect((await peer.client.stat('/healthy')).size, 42);
      },
    );

    test('canceling surfaces a directory-close failure', () async {
      peer.closeFailure = 4;
      final iterator = StreamIterator(peer.client.readdir('/directory'));
      expect(await iterator.moveNext(), isTrue);

      await expectLater(iterator.cancel(), throwsA(_code(4)));

      expect(peer.reads, hasLength(1));
      expect(peer.closed, hasLength(1));
    });
  });

  group('SFTP download cleanup failures', () {
    test(
      'download preserves a read error when file CLOSE also fails',
      () async {
        peer.readFailure = 3;
        peer.closeFailure = 4;
        final destination = _DownloadSink();

        await expectLater(
          peer.client.download('/file', destination),
          throwsA(_code(3)),
        );

        expect(peer.openedFiles, hasLength(1));
        expect(peer.fileReads, hasLength(1));
        expect(peer.closed, hasLength(1));
        expect(destination.closeCalls, 0);
        expect((await peer.client.stat('/healthy')).size, 42);
      },
    );

    test(
      'download preserves a sink error when file CLOSE also fails',
      () async {
        peer.closeFailure = 4;
        final original = StateError('destination write failed');
        final destination = _DownloadSink(writeError: original);

        await expectLater(
          peer.client.download('/file', destination),
          throwsA(same(original)),
        );

        expect(peer.closed, hasLength(1));
        expect(destination.closeCalls, 0);
      },
    );

    test(
      'download reports file CLOSE failure after a successful read',
      () async {
        peer.closeFailure = 4;
        final destination = _DownloadSink();

        await expectLater(
          peer.client.download('/file', destination),
          throwsA(_code(4)),
        );

        expect(destination.bytes, utf8.encode('hello'));
        expect(peer.closed, hasLength(1));
        expect(destination.closeCalls, 0);
      },
    );

    test(
      'downloadTo preserves a read error when destination CLOSE fails',
      () async {
        peer.readFailure = 3;
        final destination = _DownloadSink(
          closeError: StateError('destination close failed'),
        );
        final file = await peer.client.open('/file');

        await expectLater(
          file.downloadTo(destination, closeDestination: true),
          throwsA(_code(3)),
        );

        expect(destination.closeCalls, 1);
        expect(file.isClosed, isFalse);
        expect(peer.closed, isEmpty);
        await file.close();
        expect(peer.closed, hasLength(1));
      },
    );

    test(
      'downloadTo preserves a sink error when destination CLOSE fails',
      () async {
        final original = StateError('destination write failed');
        final destination = _DownloadSink(
          writeError: original,
          closeError: StateError('destination close failed'),
        );
        final file = await peer.client.open('/file');

        await expectLater(
          file.downloadTo(destination, closeDestination: true),
          throwsA(same(original)),
        );

        expect(destination.closeCalls, 1);
        expect(file.isClosed, isFalse);
        expect(peer.closed, isEmpty);
        await file.close();
      },
    );

    test(
      'downloadTo reports destination CLOSE failure after success',
      () async {
        final closeError = StateError('destination close failed');
        final destination = _DownloadSink(closeError: closeError);
        final file = await peer.client.open('/file');

        await expectLater(
          file.downloadTo(destination, closeDestination: true),
          throwsA(same(closeError)),
        );

        expect(destination.bytes, utf8.encode('hello'));
        expect(destination.closeCalls, 1);
        expect(file.isClosed, isFalse);
        await file.close();
      },
    );

    test(
      'successful download closes each owned resource exactly once',
      () async {
        final destination = _DownloadSink();

        expect(
          await peer.client.download(
            '/file',
            destination,
            closeDestination: true,
          ),
          5,
        );

        expect(destination.bytes, utf8.encode('hello'));
        expect(destination.closeCalls, 1);
        expect(peer.openedFiles, hasLength(1));
        expect(peer.closed, hasLength(1));
        expect(peer.activeHandles, isEmpty);
      },
    );
  });

  test('close completes even when the subsystem peer stays silent', () async {
    await peer.client.handshake;
    expect(peer.client.isClosed, isFalse);
    final closing = peer.client.close();
    expect(peer.client.isClosed, isTrue);
    expect(identical(peer.client.close(), closing), isTrue);

    await closing.timeout(const Duration(seconds: 2));

    expect(
      peer.channelMessages.whereType<SSH_Message_Channel_Close>(),
      hasLength(1),
    );
  });

  test('ordinary operation errors leave the SFTP session usable', () async {
    await peer.client.handshake;
    peer.openFailure = 3;

    await expectLater(peer.client.listdir('/denied'), throwsA(_code(3)));

    expect(peer.client.isClosed, isFalse);
    peer.openFailure = null;
    expect(await peer.client.listdir('/directory'), hasLength(2));
  });

  test(
    'close aborts pending requests without affecting a sibling channel',
    () async {
      final sibling = _DirectoryPeer();
      addTearDown(sibling.dispose);
      await sibling.client.handshake;
      final requested = Completer<void>();
      peer.onRead = (_, _) {
        requested.complete();
        return null;
      };
      final failedRead = expectLater(
        peer.client.listdir('/directory'),
        throwsA(isA<SftpAbortError>()),
      );
      await requested.future;

      await peer.client.close().timeout(const Duration(seconds: 2));
      await failedRead;

      expect(peer.client.isClosed, isTrue);
      expect(peer.activeHandles, isEmpty);
      expect(sibling.client.isClosed, isFalse);
      expect((await sibling.client.stat('/healthy')).size, 42);
      expect(
        sibling.channelMessages.whereType<SSH_Message_Channel_Close>(),
        isEmpty,
      );
    },
  );

  test('peer channel closure marks only that SFTP session closed', () async {
    final requested = Completer<void>();
    peer.onRead = (_, _) {
      requested.complete();
      return null;
    };
    final failedRead = expectLater(
      peer.client.listdir('/directory'),
      throwsA(isA<SftpAbortError>()),
    );
    await requested.future;

    peer.finishFromPeer();
    await failedRead;

    expect(peer.client.isClosed, isTrue);
    final dispatched = peer.channelMessages.length;
    await expectLater(
      peer.client.stat('/after-close'),
      throwsA(isA<SftpAbortError>()),
    );
    expect(peer.channelMessages, hasLength(dispatched));
  });

  test('close before handshake fails pending handshake and requests', () async {
    await peer.dispose();
    peer = _DirectoryPeer(respondToInit: false);
    final handshakeFailure = expectLater(
      peer.client.handshake,
      throwsA(isA<SftpAbortError>()),
    );
    final requestFailure = expectLater(
      peer.client.stat('/pending'),
      throwsA(isA<SftpAbortError>()),
    );

    await peer.client.close().timeout(const Duration(seconds: 2));
    await Future.wait([handshakeFailure, requestFailure]);

    expect(peer.client.isClosed, isTrue);
    expect(peer.opened, isEmpty);
  });

  test('failed subsystem version handshake is terminal', () async {
    await peer.dispose();
    peer = _DirectoryPeer(protocolVersion: 4);

    await expectLater(
      peer.client.handshake,
      throwsA(
        isA<SftpError>().having(
          (error) => error.message,
          'message',
          contains('Version mismatch'),
        ),
      ),
    );

    expect(peer.client.isClosed, isTrue);
    await expectLater(peer.client.stat('/pending'), throwsA(isA<SftpError>()));
  });
}

TypeMatcher<SftpStatusError> _code(int code) =>
    isA<SftpStatusError>().having((error) => error.code, 'status', code);

SftpStatusPacket _status(int request, int code, String message) =>
    SftpStatusPacket(requestId: request, code: code, message: message);

class _DownloadSink implements StreamSink<List<int>> {
  _DownloadSink({this.writeError, this.closeError}) {
    _done.future.ignore();
  }

  final Object? writeError;
  final Object? closeError;
  final List<int> bytes = [];
  final _done = Completer<void>();
  int closeCalls = 0;

  @override
  Future<void> get done => _done.future;

  @override
  void add(List<int> event) {
    final error = writeError;
    if (error != null) throw error;
    bytes.addAll(event);
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {
    Error.throwWithStackTrace(error, stackTrace ?? StackTrace.current);
  }

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final chunk in stream) {
      add(chunk);
    }
  }

  @override
  Future<void> close() {
    closeCalls++;
    if (!_done.isCompleted) {
      final error = closeError;
      if (error == null) {
        _done.complete();
      } else {
        _done.completeError(error, StackTrace.current);
      }
    }
    return _done.future;
  }
}

/// A deterministic SFTP peer attached to a real SSH channel controller. Only
/// filesystem protocol messages are modeled; no sockets or SSH login are used.
class _DirectoryPeer {
  _DirectoryPeer({this.respondToInit = true, this.protocolVersion = 3}) {
    controller = SSHChannelController(
      localId: 1,
      localMaximumPacketSize: 32768,
      localInitialWindowSize: 2 * 1024 * 1024,
      remoteId: 11,
      remoteMaximumPacketSize: 32768,
      remoteInitialWindowSize: 2 * 1024 * 1024,
      sendMessage: _receiveMessage,
    );
    client = SftpClient(controller.channel);
  }

  late final SSHChannelController controller;
  late final SftpClient client;
  final bool respondToInit;
  final int protocolVersion;
  final List<SftpOpenDirPacket> opened = [];
  final List<SftpReadDirPacket> reads = [];
  final List<SftpOpenPacket> openedFiles = [];
  final List<SftpReadPacket> fileReads = [];
  final List<SftpClosePacket> closed = [];
  final List<SSHMessage> channelMessages = [];
  final Set<String> activeHandles = {};
  final Map<String, int> _readCounts = {};
  final List<int> _input = [];
  int? openFailure;
  int? readFailure;
  int? closeFailure;
  SftpPacket? Function(SftpReadDirPacket, int)? onRead;

  void _receiveMessage(SSHMessage message) {
    channelMessages.add(message);
    if (message is SSH_Message_Channel_Close) activeHandles.clear();
    if (message is! SSH_Message_Channel_Data) return;
    _input.addAll(message.data);
    while (_input.length >= 4) {
      final bytes = Uint8List.fromList(_input);
      final length = ByteData.sublistView(bytes).getUint32(0);
      if (_input.length < length + 4) return;
      final packet = Uint8List.sublistView(bytes, 4, length + 4);
      _input.removeRange(0, length + 4);
      _receivePacket(packet);
    }
  }

  void _receivePacket(Uint8List payload) {
    switch (payload.first) {
      case SftpInitPacket.packetType:
        if (respondToInit) reply(SftpVersionPacket(protocolVersion));
      case SftpOpenDirPacket.packetType:
        final request = SftpOpenDirPacket.decode(payload);
        opened.add(request);
        final failure = openFailure;
        if (failure != null) {
          reply(_status(request.requestId, failure, 'open denied'));
          return;
        }
        final handle = 'directory-${opened.length}';
        activeHandles.add(handle);
        _readCounts[handle] = 0;
        reply(SftpHandlePacket(request.requestId, utf8.encode(handle)));
      case SftpReadDirPacket.packetType:
        final request = SftpReadDirPacket.decode(payload);
        reads.add(request);
        final handle = utf8.decode(request.handle);
        expect(activeHandles, contains(handle));
        final count = _readCounts.update(handle, (value) => value + 1);
        final response = onRead == null
            ? count == 1
                  ? SftpNamePacket(request.requestId, [
                      for (final name in ['first.txt', 'second.txt'])
                        SftpName(
                          filename: name,
                          longname: name,
                          attr: SftpFileAttrs(size: 1),
                        ),
                    ])
                  : _status(request.requestId, 1, 'EOF')
            : onRead!(request, count);
        if (response != null) reply(response);
      case SftpOpenPacket.packetType:
        final request = SftpOpenPacket.decode(payload);
        openedFiles.add(request);
        final handle = 'file-${openedFiles.length}';
        activeHandles.add(handle);
        reply(SftpHandlePacket(request.requestId, utf8.encode(handle)));
      case SftpFStatPacket.packetType:
        final request = SftpFStatPacket.decode(payload);
        expect(activeHandles, contains(utf8.decode(request.handle)));
        reply(SftpAttrsPacket(request.requestId, SftpFileAttrs(size: 5)));
      case SftpReadPacket.packetType:
        final request = SftpReadPacket.decode(payload);
        fileReads.add(request);
        expect(activeHandles, contains(utf8.decode(request.handle)));
        final failure = readFailure;
        if (failure != null) {
          reply(_status(request.requestId, failure, 'read denied'));
          return;
        }
        final bytes = utf8.encode('hello');
        if (request.offset >= bytes.length) {
          reply(_status(request.requestId, 1, 'EOF'));
          return;
        }
        final end = request.offset + request.length;
        reply(
          SftpDataPacket(
            request.requestId,
            Uint8List.fromList(
              bytes.sublist(
                request.offset,
                end > bytes.length ? bytes.length : end,
              ),
            ),
          ),
        );
      case SftpClosePacket.packetType:
        final request = SftpClosePacket.decode(payload);
        closed.add(request);
        final handle = utf8.decode(request.handle);
        expect(activeHandles, contains(handle));
        if (closeFailure == null) activeHandles.remove(handle);
        reply(_status(request.requestId, closeFailure ?? 0, 'close result'));
      case SftpStatPacket.packetType:
        final request = SftpStatPacket.decode(payload);
        reply(SftpAttrsPacket(request.requestId, SftpFileAttrs(size: 42)));
      default:
        fail('Unexpected client SFTP packet: ${payload.first}');
    }
  }

  void reply(SftpPacket packet) {
    final payload = packet.encode();
    final frame = SSHMessageWriter()
      ..writeUint32(payload.length)
      ..writeBytes(payload);
    controller.handleMessage(
      SSH_Message_Channel_Data(
        recipientChannel: controller.localId,
        data: frame.takeBytes(),
      ),
    );
  }

  void finishFromPeer() {
    controller.handleMessage(
      SSH_Message_Channel_EOF(recipientChannel: controller.localId),
    );
    controller.handleMessage(
      SSH_Message_Channel_Close(recipientChannel: controller.localId),
    );
  }

  Future<void> dispose() async {
    controller.destroy();
    activeHandles.clear();
    await client.close();
  }
}
