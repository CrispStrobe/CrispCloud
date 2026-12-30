import 'dart:convert';
import 'dart:typed_data';

import 'package:crisp_cloud/models/file_item.dart';
import 'package:crisp_cloud/services/gallery_device_export.dart';
import 'package:crisp_cloud/services/gallery_export_service.dart';
import 'package:crisp_cloud/services/gallery_media_service.dart';
import 'package:crisp_cloud/services/gallery_folder_export.dart';
import 'package:crisp_cloud/widgets/gallery_export_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _PreparedService extends GalleryExportService {
  _PreparedService(this.report) : super(loadImage: (_) async =>
    throw StateError('The prepared dialog fixture does not read files.'));

  final GalleryExportReport report;

  @override
  Future<GalleryExportReport> convert(List<GalleryMediaRequest> requests, {
    GalleryConversionOptions options = const GalleryConversionOptions(),
    GalleryExportCancellation? cancellation,
    void Function(GalleryExportProgress)? onProgress,
  }) async => report;
}

class _PreviewService extends _PreparedService {
  _PreviewService() : super(_ready());

  @override
  Future<GalleryExportPreview> preview(
    GalleryMediaRequest request, {
    GalleryConversionOptions options = const GalleryConversionOptions(),
    bool desktopOutput = false,
  }) async => GalleryExportPreview(
    base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg=='),
    6000, 8000,
  );
}

GalleryMediaRequest _request({bool Function()? current}) => GalleryMediaRequest(
  file: FileItem(name: 'photo.png', path: '/photo.png', isFolder: false),
  namespaceId: 'test', path: '/photo.png',
  readBytes: (_) async => Uint8List(0), isCurrent: current,
);

GalleryExportReport _ready() => GalleryExportReport(
  suggestedName: 'crispcloud-images.zip', mimeType: 'application/zip',
  bytes: Uint8List.fromList([1, 2, 3]),
  items: const [GalleryExportItemResult(sourceName: 'photo.png',
    outputName: 'photo.jpg', width: 24, height: 16)],
);

Future<void> _pump(WidgetTester tester, {
  required GalleryExportReport report,
  required GalleryDeviceExporter exporter,
  GalleryMediaRequest? request,
}) async {
  await tester.pumpWidget(MaterialApp(home: Scaffold(body: GalleryExportDialog(
    requests: [request ?? _request()], service: _PreparedService(report),
    exporter: exporter,
  ))));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('large selections offer separate copies and direct ZIP output', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: GalleryExportDialog(
      requests: List.generate(250, (_) => _request()), service: _PreparedService(_ready()),
      chooseZipFolder: () async => null,
    ))));
    await tester.pumpAndSettle();
    expect(find.text('Convert to folder…'), findsOneWidget);
    expect(find.text('Create ZIP'), findsNothing);
    await tester.tap(find.text('Save ZIP…'));
    await tester.pumpAndSettle();
    expect(find.text('Save copy'), findsNothing);
    expect(find.textContaining('250 selected'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, skip: !GalleryFolderExport.supported);

  testWidgets('preview shows the first image and clears when edits change', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: GalleryExportDialog(
      requests: [_request()],
      service: _PreviewService(),
    ))));
    final previewButton = find.text('Preview first image');
    await tester.ensureVisible(previewButton);
    await tester.tap(previewButton);
    await tester.pumpAndSettle();
    expect(find.text('Output: 6000 × 8000 px'), findsOneWidget);
    final flip = find.widgetWithText(FilterChip, 'Flip horizontally');
    await tester.ensureVisible(flip);
    await tester.tap(flip);
    await tester.pumpAndSettle();
    expect(find.text('Output: 6000 × 8000 px'), findsNothing);
  });

  testWidgets('reset edits clears the selected flip and resize controls', (tester) async {
    await _pump(tester, report: _ready(),
      exporter: (bytes, name, {mimeType, dialogTitle}) async => null);
    final flip = find.widgetWithText(FilterChip, 'Flip horizontally');
    final reset = find.text('Reset edits');
    expect(reset, findsNothing);
    await tester.ensureVisible(flip);
    await tester.tap(flip);
    await tester.pumpAndSettle();
    expect(tester.widget<FilterChip>(flip).selected, isTrue);
    final resize = find.text('Resize to fit');
    await tester.ensureVisible(resize);
    await tester.tap(resize);
    await tester.pumpAndSettle();
    expect(find.text('Maximum width'), findsOneWidget);
    await tester.ensureVisible(reset);
    await tester.tap(reset);
    await tester.pumpAndSettle();
    expect(tester.widget<FilterChip>(flip).selected, isFalse);
    expect(find.text('Maximum width'), findsNothing);
    expect(reset, findsNothing);
  });

  testWidgets('cancelled save keeps the prepared export and does not claim success', (tester) async {
    var saves = 0;
    await _pump(tester, report: _ready(),
      exporter: (bytes, name, {mimeType, dialogTitle}) async {
        saves++;
        expect(name, 'crispcloud-images.zip');
        expect(mimeType, 'application/zip');
        return null;
      });
    await tester.tap(find.text('Create ZIP'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save copy'));
    await tester.pumpAndSettle();
    expect(saves, 1);
    expect(find.text('Save cancelled. Your prepared export is still available.'), findsOneWidget);
    expect(find.text('Copy saved.'), findsNothing);
    expect(find.text('Save copy'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a batch with no converted images never offers to save', (tester) async {
    var saves = 0;
    await _pump(tester, report: GalleryExportReport(
      suggestedName: 'crispcloud-images.zip', mimeType: 'application/zip',
      items: const [GalleryExportItemResult(sourceName: 'photo.png',
        problem: GalleryExportProblem.invalidImage)],
    ), exporter: (bytes, name, {mimeType, dialogTitle}) async {
      saves++;
      return GalleryExportResult.savedCopy;
    });
    await tester.tap(find.text('Create ZIP'));
    await tester.pumpAndSettle();
    expect(find.text('No images could be exported.'), findsOneWidget);
    expect(find.text('Save copy'), findsNothing);
    expect(saves, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a stale source is checked again at the save boundary', (tester) async {
    var current = true;
    var saves = 0;
    await _pump(tester, report: _ready(), request: _request(current: () => current),
      exporter: (bytes, name, {mimeType, dialogTitle}) async {
        saves++;
        return GalleryExportResult.savedCopy;
      });
    await tester.tap(find.text('Create ZIP'));
    await tester.pumpAndSettle();
    current = false;
    await tester.tap(find.text('Save copy'));
    await tester.pumpAndSettle();
    expect(saves, 0);
    expect(find.text('The source or connection changed. Reopen the export.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('batch export controls fit a narrow screen', (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _pump(tester, report: _ready(),
      exporter: (bytes, name, {mimeType, dialogTitle}) async => null);
    expect(find.text('Create ZIP'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
