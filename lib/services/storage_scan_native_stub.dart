import '../models/storage_analysis.dart';
import '../models/file_item.dart';

typedef PanelMetadataBatch = ({
  List<FileItem?> rows,
  int nativeRows,
  int fallbackRows,
  int targetReads,
});

Future<StorageScanDirectory> readNativeStorageScanDirectory(String path) =>
    throw UnsupportedError('Native metadata scanning is unavailable.');

class NativeStorageScanWorker {
  NativeStorageScanWorker._();

  static Future<NativeStorageScanWorker> start() =>
      throw UnsupportedError('Native metadata scanning is unavailable.');

  Future<StorageScanDirectory> readDirectory(String path) =>
      throw UnsupportedError('Native metadata scanning is unavailable.');

  Future<PanelMetadataBatch> readPanelMetadata(List<(String, String?)> rows) =>
      throw UnsupportedError('Native metadata scanning is unavailable.');

  Future<void> close() async {}
}
