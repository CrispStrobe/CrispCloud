import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

import 'gallery_export_service.dart';
import 'gallery_folder_export.dart';
import 'gallery_media_service.dart';
import 'local_file_service.dart';
import 'native_file_primitives.dart';

const _writeFailure = GalleryExportException(GalleryExportProblem.writeFailed);

extension GalleryZipExport on GalleryFolderExport {
  /// Keep the sandbox grant active until the last write and exclusive rename.
  Future<GalleryExportReport> saveZip(
    GalleryExportService service,
    List<GalleryMediaRequest> requests, {
    GalleryConversionOptions options = const GalleryConversionOptions(),
    GalleryExportCancellation? cancellation,
    void Function(GalleryExportProgress)? onProgress,
  }) async {
    final access = files;
    if (access is! LocalMediaFileAccess) throw _writeFailure;
    final token = cancellation ?? GalleryExportCancellation();
    const name = 'crispcloud-images.zip';
    return (access as LocalMediaFileAccess).withMediaFileAccess(
      p.join(directory, name),
      (target) async {
        final parent = Directory(p.dirname(target));
        final stage = await parent.createTemp('.crispcloud-photos-');
        final pending = File(p.join(stage.path, name));
        final writer = _ZipWriter();
        try {
          await writer.open(pending.path);
          var writeFailed = false;
          final batch = await service.convertToFolder(
            requests,
            options: options,
            cancellation: token,
            onProgress: onProgress,
            save: (entry, bytes) async {
              try {
                await writer.add(entry, bytes);
                return entry;
              } catch (_) {
                // A partially written entry invalidates the entire archive.
                writeFailed = true;
                token.cancel();
                rethrow;
              }
            },
          );
          if (writeFailed) throw _writeFailure;
          GalleryExportReport result([String? path]) => GalleryExportReport(
            suggestedName: name,
            mimeType: 'application/zip',
            items: batch.items,
            cancelled: path == null && token.isCancelled,
            savedArchivePath: path,
          );
          if (token.isCancelled || batch.succeeded == 0) return result();
          onProgress?.call(
            GalleryExportProgress(
              stage: GalleryExportStage.finishing,
              completed: batch.items.length,
              total: requests.length,
            ),
          );
          if (token.isCancelled) return result();
          await writer.add(
            galleryManifestName,
            galleryManifest(options, batch.items),
          );
          await writer.finish();
          if (token.isCancelled) return result();
          String? published;
          await allocateGalleryCopy(name, (candidate) async {
            if (token.isCancelled) return;
            if (requests.any((request) => !request.isCurrent)) {
              throw const GalleryExportException(
                GalleryExportProblem.staleSource,
              );
            }
            if (!await moveNativeNoReplace(
              pending.path,
              p.join(parent.path, candidate),
            )) {
              throw _writeFailure;
            }
            published = p.join(directory, candidate);
          });
          return result(published);
        } finally {
          await writer.dispose();
          try {
            if (await pending.exists()) await pending.delete();
            await stage.delete();
          } on FileSystemException {
            // The volume may have been disconnected during export.
          }
        }
      },
      forWrite: true,
    );
  }
}

/// One acknowledged entry at a time bounds the worker queue. The encoder
/// retains directory records and releases each image once written.
class _ZipWriter {
  final _messages = ReceivePort();
  late final _responses = StreamIterator<dynamic>(_messages);
  SendPort? _commands;
  bool _running = false;

  Future<void> open(String path) async {
    await Isolate.spawn(
      _encode,
      (_messages.sendPort, path),
      onExit: _messages.sendPort,
      onError: _messages.sendPort,
      debugName: 'gallery-zip',
    );
    _running = true;
    final ready = await _next();
    if (ready is! SendPort) throw _writeFailure;
    _commands = ready;
  }

  Future<dynamic> _next() async {
    if (!await _responses.moveNext() || _responses.current == null) {
      _running = false;
      throw _writeFailure;
    }
    return _responses.current;
  }

  Future<void> add(String name, Uint8List bytes) async {
    _commands!.send((name, TransferableTypedData.fromList([bytes])));
    if (await _next() != true) throw _writeFailure;
  }

  Future<void> finish() async {
    _commands!.send(true);
    if (await _next() != true) throw _writeFailure;
  }

  Future<void> dispose() async {
    if (_running) {
      _commands?.send(false);
      // Wait for the worker to release the file handle before cleanup.
      while (await _responses.moveNext() && _responses.current != null) {}
    }
    _messages.close();
    await _responses.cancel();
  }

  static Future<void> _encode((SendPort, String) start) async {
    final (reply, path) = start;
    final input = ReceivePort();
    final output = OutputFileStream(path);
    try {
      final zip = ZipEncoder(streamed: true)..startEncode(output, level: 0);
      reply.send(input.sendPort);
      await for (final message in input) {
        if (message is bool) {
          if (message) {
            zip.endEncode();
            output.closeSync();
            reply.send(true);
          }
          break;
        }
        final (name, data) = message as (String, TransferableTypedData);
        zip.add(
          ArchiveFile.bytes(name, data.materialize().asUint8List())
            ..compression = CompressionType.none,
        );
        reply.send(true);
      }
    } finally {
      input.close();
      output.closeSync();
    }
  }
}
