import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crisp_cloud/models/file_item.dart';
import 'package:crisp_cloud/services/gallery_export_service.dart';
import 'package:crisp_cloud/services/gallery_folder_export.dart';
import 'package:crisp_cloud/services/gallery_heif.dart';
import 'package:crisp_cloud/services/gallery_media_service.dart';
import 'package:crisp_cloud/services/gallery_zip_export.dart';
import 'package:crisp_cloud/services/local_file_service_native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:path/path.dart' as p;

const _large = bool.fromEnvironment('CRISP_PHOTO_ZIP_7G');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final converter = GalleryExportService(
    loadImage: (_) async => throw StateError('unexpected preview'),
  );
  late Directory directory;
  late GalleryFolderExport folder;
  final png = image.encodePng(image.Image(width: 4, height: 3));
  const options = GalleryConversionOptions(format: GalleryExportFormat.png);
  late Uint8List payload;

  GalleryMediaRequest request(String name, {bool Function()? current}) =>
      GalleryMediaRequest(
        file: FileItem(name: name, path: '/$name', isFolder: false, size: 1),
        namespaceId: 'photos',
        path: '/$name',
        readBytes: (_) async => Uint8List(1),
        isCurrent: current,
      );

  setUp(() async {
    final scratch = Platform.environment['CRISP_PHOTO_ZIP_SCRATCH'];
    directory =
        await (scratch == null ? Directory.systemTemp : Directory(scratch))
            .createTemp('cc-zip-');
    folder = GalleryFolderExport(directory.path, DesktopFileService());
    payload = png;
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    messenger.setMockMethodCallHandler(
      HeifRaster.channel,
      (call) async => {
        'bytes': payload,
        'width': _large ? 8000 : 4,
        'height': _large ? 6000 : 3,
        'sourceWidth': _large ? 8000 : 4,
        'sourceHeight': _large ? 6000 : 3,
        'frameCount': 1,
      },
    );
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(HeifRaster.channel, null);
    debugDefaultTargetPlatformOverride = null;
    await directory.delete(recursive: true);
  });

  if (_large) {
    test('desktop photo ZIP 7 GiB', () async {
      final python = Platform.isWindows ? 'python' : 'python3';
      final fixture = p.join(directory.path, 'photo.png');
      final generated = await Process.run(python, [
        'test/native/large_photo_fixture.py',
        fixture,
      ]);
      expect(generated.exitCode, 0, reason: generated.stderr.toString());
      // The native tests cover conversion separately. Reuse an actual PNG as
      // the channel response to exercise the ZIP writer with 48 MP payloads.
      payload = await File(fixture).readAsBytes();
      final count = (7 << 30) ~/ payload.length + 1;
      final report = await folder.saveZip(
        converter,
        List.generate(count, (i) => request('photo-$i.png')),
        options: options,
        onProgress: (progress) {
          if (progress.stage == GalleryExportStage.loading &&
              progress.completed % 20 == 0) {
            stdout.writeln('Writing photo ${progress.completed + 1} of $count');
          }
        },
      );
      expect(report.succeeded, count);
      final archive = File(report.savedArchivePath!);
      expect(await archive.length(), greaterThan(7 << 30));
      final check = await Process.run(python, [
        '-c',
        r"""
import json, sys, zipfile, zlib
archive, fixture, count = sys.argv[1:]
with open(fixture, "rb") as f:
    crc = zlib.crc32(f.read())
with zipfile.ZipFile(archive) as z:
    assert len(z.infolist()) == int(count) + 1
    assert z.getinfo("crispcloud-export-report.json").header_offset > 2**32
    assert len(json.loads(z.read("crispcloud-export-report.json"))["files"]) == int(count)
    assert all(z.getinfo(f"photo-{i}.png").CRC == crc for i in range(int(count)))
    assert z.testzip() is None
""",
        archive.path,
        fixture,
        '$count',
      ]);
      expect(check.exitCode, 0, reason: check.stderr.toString());
      stdout.writeln(
        'Verified ${await archive.length()} bytes with Python zipfile',
      );
    }, timeout: const Timeout(Duration(minutes: 35)));
    return;
  }

  test(
    'desktop ZIP writes 250 copies plus a report and protects an existing ZIP',
    () async {
      final original = File(p.join(directory.path, 'crispcloud-images.zip'));
      await original.writeAsString('keep');
      final report = await folder.saveZip(converter, [
        ...List.generate(250, (_) => request('photo.heic')),
        request('bad.bmp'),
      ], options: options);
      expect(report.succeeded, 250);
      expect(report.failed, 1);
      expect(report.bytes, isNull);
      expect(
        report.savedArchivePath,
        p.join(directory.path, 'crispcloud-images (2).zip'),
      );
      expect(await original.readAsString(), 'keep');
      final archive = ZipDecoder().decodeBytes(
        await File(report.savedArchivePath!).readAsBytes(),
        verify: true,
      );
      expect(archive.files.length, 251);
      expect(archive.findFile('photo (250).png')!.content, orderedEquals(png));
      final manifest = jsonDecode(
        utf8.decode(archive.findFile(galleryManifestName)!.content),
      );
      expect(manifest['files'].length, 251);
      expect(await directory.list().length, 2);
    },
  );

  test('cancellation while finishing discards the staging file', () async {
    final token = GalleryExportCancellation();
    final report = await folder.saveZip(
      converter,
      [request('photo.png')],
      options: options,
      cancellation: token,
      onProgress: (value) {
        if (value.stage == GalleryExportStage.finishing) token.cancel();
      },
    );
    expect(report.cancelled, isTrue);
    expect(report.savedArchivePath, isNull);
    expect(await directory.list().isEmpty, isTrue);
  });

  test('source changes before publication discard the archive', () async {
    var current = true;
    await expectLater(
      folder.saveZip(
        converter,
        [request('photo.png', current: () => current)],
        onProgress: (value) {
          if (value.stage == GalleryExportStage.finishing) current = false;
        },
      ),
      throwsA(
        isA<GalleryExportException>().having(
          (e) => e.problem,
          'problem',
          GalleryExportProblem.staleSource,
        ),
      ),
    );
    expect(await directory.list().isEmpty, isTrue);
  });

  test(
    'cancel before writing the second photo releases the open file',
    () async {
      final token = GalleryExportCancellation();
      final report = await folder.saveZip(
        converter,
        [request('one.png'), request('two.png')],
        cancellation: token,
        onProgress: (progress) {
          if (progress.stage == GalleryExportStage.writing &&
              progress.completed == 1) {
            token.cancel();
          }
        },
      );
      expect(report.cancelled, isTrue);
      expect(report.savedArchivePath, isNull);
      expect(report.items, hasLength(1));
      expect(await directory.list().isEmpty, isTrue);
    },
  );

  test('all skipped leaves no empty archive', () async {
    final report = await folder.saveZip(converter, [
      request('missing.png', current: () => false),
    ]);
    expect(report.savedArchivePath, isNull);
    expect(report.failed, 1);
    expect(await directory.list().isEmpty, isTrue);
  });
}
