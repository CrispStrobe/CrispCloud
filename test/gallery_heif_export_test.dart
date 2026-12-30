import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crisp_cloud/models/file_item.dart';
import 'package:crisp_cloud/services/gallery_export_service.dart';
import 'package:crisp_cloud/services/gallery_folder_export.dart';
import 'package:crisp_cloud/services/gallery_heif.dart';
import 'package:crisp_cloud/services/gallery_media_service.dart';
import 'package:crisp_cloud/services/local_file_service_native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;

GalleryMediaRequest request(String name, {bool Function()? current}) =>
    GalleryMediaRequest(
      file: FileItem(name: name, path: '/$name', isFolder: false, size: 1),
      namespaceId: 'photos',
      path: '/$name',
      readBytes: (_) async =>
          Uint8List.fromList([name.startsWith('bad') ? 0 : 1]),
      isCurrent: current,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final service = GalleryExportService(
    loadImage: (_) async => throw StateError('Expected native HEIF converter'),
    limits: const GalleryExportLimits(maxTotalInputBytes: 1),
  );
  final calls = <Map>[];
  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    calls.clear();
    messenger.setMockMethodCallHandler(HeifRaster.channel, (call) async {
      final args = call.arguments as Map;
      calls.add(args);
      if ((args['bytes'] as Uint8List).first == 0) {
        throw PlatformException(code: 'unsupported');
      }
      final pixels = image.Image(width: 2, height: 1);
      return {
        'bytes': args['format'] == 'jpeg'
            ? image.encodeJpg(pixels)
            : image.encodePng(pixels),
        'width': 2,
        'height': 1,
        'sourceWidth': 4,
        'sourceHeight': 2,
        'frameCount': 1,
      };
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(HeifRaster.channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test(
    'folder output protects originals and continues after unavailable codecs',
    () async {
      final dir = await Directory.systemTemp.createTemp('cc-heif');
      addTearDown(() => dir.delete(recursive: true));
      final folder = GalleryFolderExport(dir.path, DesktopFileService());
      final original = File('${dir.path}/a.jpg');
      await original.writeAsString('keep');
      final report = await service.convertToFolder(
        [request('a.HEIC'), request('bad.heic'), request('b.heif')],
        options: const GalleryConversionOptions(quality: 84, maxWidth: 2),
        save: folder.save,
      );
      expect(report.savedToFolder, isTrue);
      expect(report.bytes, isNull);
      expect(report.succeeded, 2);
      expect(report.items[1].problem, GalleryExportProblem.heifUnavailable);
      expect(await original.readAsString(), 'keep');
      for (final name in ['a (2).jpg', 'b.jpg']) {
        expect(
          image.decodeJpg(await File('${dir.path}/$name').readAsBytes())?.width,
          2,
        );
      }
      expect(calls.first['quality'], 84);
      expect(calls.first['maxWidth'], 2);
      await expectLater(
        folder.save('../escape.jpg', Uint8List(1)),
        throwsArgumentError,
      );
    },
  );

  test('folder streams 250 images to disk while ZIP remains bounded', () async {
    final dir = await Directory.systemTemp.createTemp('cc-large-folder');
    addTearDown(() => dir.delete(recursive: true));
    final folder = GalleryFolderExport(dir.path, DesktopFileService());
    final inputs = List.generate(250, (_) => request('photo.heic'));
    final report = await service.convertToFolder(inputs, save: folder.save);
    expect(report.succeeded, 250);
    expect(report.bytes, isNull);
    expect(await dir.list().length, 250);
    expect(await File('${dir.path}/photo (250).jpg').exists(), isTrue);
    await expectLater(
      service.convert(inputs),
      throwsA(
        isA<GalleryExportException>().having(
          (e) => e.problem,
          'problem',
          GalleryExportProblem.tooManyFiles,
        ),
      ),
    );
    expect(calls, hasLength(250));
  });

  test(
    'desktop direct copies bypass preview limits for 48 MP stills',
    () async {
      final converter = GalleryExportService(
        loadImage: (_) async => throw StateError('preview'),
      );
      messenger.setMockMethodCallHandler(HeifRaster.channel, (call) async {
        final args = call.arguments as Map;
        calls.add(args);
        return {
          'bytes': Uint8List.fromList([1]),
          'width': 8064,
          'height': 6048,
          'sourceWidth': 8064,
          'sourceHeight': 6048,
          'frameCount': 1,
        };
      });
      final reads = <int>[];
      GalleryMediaRequest large(String name, int mb) => GalleryMediaRequest(
        file: FileItem(
          name: name,
          path: '/$name',
          isFolder: false,
          size: mb * 1024 * 1024,
        ),
        namespaceId: 'photos',
        path: '/$name',
        readBytes: (limit) async {
          reads.add(limit);
          return Uint8List(1);
        },
      );
      final report = await converter.convertToFolder([
        large('a.heic', 33),
        large('b.JPEG', 50),
        large('c.png', 64),
        large('d.heic', 65),
      ], save: (name, _) async => name);
      expect(report.succeeded, 3);
      expect(report.items.first.width, 8064);
      expect(report.items.last.problem, GalleryExportProblem.inputTooLarge);
      expect(reads, List.filled(3, 64 * 1024 * 1024));
      expect(calls.map((args) => args['inputFormat']), ['heif', 'jpeg', 'png']);
      expect(calls.first['maxOutputBytes'], 256 * 1024 * 1024);
      expect(calls.first['maxOutputPixels'], 64000000);
      expect(calls.first['maxInputPixels'], 64000000);
    },
  );

  test('PNG zip contains converted pixels', () async {
    final report = await service.convert(
      [request('a.heif')],
      options: const GalleryConversionOptions(format: GalleryExportFormat.png),
    );
    final entry = ZipDecoder().decodeBytes(report.bytes!).findFile('a.png')!;
    expect(
      image.decodePng(Uint8List.fromList(entry.content as List<int>))?.height,
      1,
    );
    expect(calls.single['format'], 'png');
  });

  test(
    'skips stale sources and keeps completed copies on cancellation',
    () async {
      final token = GalleryExportCancellation();
      final report = await service.convertToFolder(
        [
          request('old.heic', current: () => false),
          request('first.heic'),
          request('last.heic'),
        ],
        cancellation: token,
        save: (name, bytes) async {
          token.cancel();
          return name;
        },
      );
      expect(report.cancelled, isTrue);
      expect(report.items.first.problem, GalleryExportProblem.staleSource);
      expect(report.items.last.outputName, 'first.jpg');
      expect(calls, hasLength(1));
    },
  );
}
