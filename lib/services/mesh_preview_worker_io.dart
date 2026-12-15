import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'mesh_preview.dart';
import 'mesh_rasterizer.dart';

/// An isolate that keeps the triangles, so that neither reading nor drawing
/// holds up the app and only finished pictures are handed over.
class MeshPreviewWorker {
  MeshPreviewWorker._(this._isolate, this._port);

  static const runsInBackground = true;

  final Isolate _isolate;
  final ReceivePort _port;
  late final SendPort _requests;
  late final MeshInfo info;
  Completer<Object?>? _reply;

  static Future<MeshPreviewWorker> start(
    Uint8List bytes,
    String filename,
  ) async {
    final port = ReceivePort();
    final MeshPreviewWorker worker;
    try {
      worker = MeshPreviewWorker._(
        await Isolate.spawn(
          _run,
          (port.sendPort, TransferableTypedData.fromList([bytes]), filename),
          onError: port.sendPort,
          onExit: port.sendPort,
        ),
        port,
      );
    } catch (_) {
      port.close();
      rethrow;
    }
    final ready = worker._reply = Completer<Object?>();
    port.listen(worker._receive);
    try {
      final (requests, info) = await ready.future as (SendPort, MeshInfo);
      worker._requests = requests;
      worker.info = info;
      return worker;
    } catch (_) {
      worker.dispose();
      rethrow;
    }
  }

  /// One request at a time; the caller waits for the picture.
  Future<Uint8List> render(MeshFrameRequest request) async {
    final reply = _reply = Completer<Object?>();
    _requests.send(request);
    final data = await reply.future as TransferableTypedData;
    return data.materialize().asUint8List();
  }

  void _receive(Object? message) {
    final reply = _reply;
    _reply = null;
    switch (message) {
      case FormatException():
        reply?.completeError(message);
      case null || [_, _]: // Exit, or an uncaught error with its stack trace.
        reply?.completeError(StateError('3D preview stopped.'));
      default:
        reply?.complete(message);
    }
  }

  void dispose() {
    _port.close();
    _isolate.kill(priority: Isolate.immediate);
  }

  static void _run((SendPort, TransferableTypedData, String) start) {
    final (reply, data, filename) = start;
    final MeshRasterizer rasterizer;
    try {
      rasterizer = MeshRasterizer(
        decodePreviewMesh(data.materialize().asUint8List(), filename: filename),
      );
    } on FormatException catch (error) {
      // Without the source, which can be the whole file.
      Isolate.exit(reply, FormatException(error.message));
    }
    final requests = ReceivePort()
      ..listen((message) {
        reply.send(
          TransferableTypedData.fromList([
            rasterizer.render(message as MeshFrameRequest),
          ]),
        );
      });
    reply.send((requests.sendPort, rasterizer.info));
  }
}
