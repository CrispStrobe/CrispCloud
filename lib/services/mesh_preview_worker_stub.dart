import 'dart:typed_data';

import 'mesh_preview.dart';
import 'mesh_rasterizer.dart';

/// Browsers have no isolates: pictures are drawn between two app frames.
class MeshPreviewWorker {
  MeshPreviewWorker._(this._rasterizer);
  final MeshRasterizer _rasterizer;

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

  Future<Uint8List> render(MeshFrameRequest request) =>
      Future(() => _rasterizer.render(request));

  void dispose() {}
}
