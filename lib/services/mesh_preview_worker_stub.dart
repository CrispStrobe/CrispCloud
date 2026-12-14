import 'dart:async';
import 'dart:typed_data';

import 'mesh_preview.dart';
import 'mesh_rasterizer.dart';

/// Browsers have no isolates: pictures are drawn between two app frames.
class MeshPreviewWorker {
  MeshPreviewWorker._(this._rasterizer);
  final MeshRasterizer _rasterizer;
  Timer? _next;

  static const runsInBackground = false;

  MeshInfo get info => _rasterizer.info;

  static Future<MeshPreviewWorker> start(
    Uint8List bytes,
    String filename,
  ) async {
    await Future<void>.delayed(Duration.zero);
    return MeshPreviewWorker._(
      MeshRasterizer(decodePreviewMesh(bytes, filename: filename)),
    );
  }

  /// One request at a time; the caller waits for the picture. After [dispose]
  /// a waiting picture is neither drawn nor delivered.
  Future<Uint8List> render(MeshFrameRequest request) {
    final done = Completer<Uint8List>();
    _next = Timer(Duration.zero, () {
      try {
        done.complete(_rasterizer.render(request));
      } catch (error, stack) {
        done.completeError(error, stack);
      }
    });
    return done.future;
  }

  void dispose() => _next?.cancel();
}
