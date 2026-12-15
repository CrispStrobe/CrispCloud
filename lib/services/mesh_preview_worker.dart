// Reads a model and draws its pictures: in an isolate on native platforms,
// between two app frames in the browser.
export 'mesh_preview_worker_stub.dart'
    if (dart.library.io) 'mesh_preview_worker_io.dart';
