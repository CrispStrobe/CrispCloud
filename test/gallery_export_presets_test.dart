import 'dart:convert';

import 'package:crisp_cloud/services/gallery_export_presets.dart';
import 'package:crisp_cloud/services/gallery_export_service.dart';
import 'package:crisp_cloud/widgets/gallery_export_presets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _custom = GalleryConversionOptions(
  format: GalleryExportFormat.png,
  quality: 81,
  maxWidth: 4096,
  allowUpscale: true,
  quarterTurns: 3,
  flipHorizontal: true,
  flipVertical: true,
  brightness: 0.8,
  contrast: 1.2,
  saturation: 0.5,
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'custom presets round-trip complete settings without losing updates',
    () async {
      const store = GalleryExportPresetStore();
      await Future.wait([
        store.save('  Photo archive  ', _custom),
        store.save('Small JPEGs', GalleryExportPreset.jpeg2048.options),
      ]);
      final preferences = await SharedPreferences.getInstance();
      await preferences.reload();

      final presets = await const GalleryExportPresetStore().load();
      expect(presets.map((preset) => preset.name), [
        'Photo archive',
        'Small JPEGs',
      ]);
      final options = presets.first.options;
      expect(options.format, GalleryExportFormat.png);
      expect(options.quality, 81);
      expect(options.maxWidth, 4096);
      expect(options.maxHeight, isNull);
      expect(options.allowUpscale, isTrue);
      expect(options.quarterTurns, 3);
      expect(options.flipHorizontal, isTrue);
      expect(options.flipVertical, isTrue);
      expect(options.brightness, 0.8);
      expect(options.contrast, 1.2);
      expect(options.saturation, 0.5);
      expect(
        await store.save(
          'photo ARCHIVE',
          GalleryExportPreset.fullResolutionJpeg.options,
        ),
        GalleryExportPresetSaveResult.duplicateName,
      );
      expect(
        await store.save('2048 px jpeg', _custom),
        GalleryExportPresetSaveResult.duplicateName,
      );
      await store.delete('small jpegs');
      expect(
        (await store.load()).single.options.format,
        GalleryExportFormat.png,
      );
    },
  );

  test('invalid stored entries leave valid custom presets available', () async {
    const store = GalleryExportPresetStore();
    await store.save('Photo archive', _custom);
    final preferences = await SharedPreferences.getInstance();
    final data = jsonDecode(
      preferences.getString(GalleryExportPresetStore.key)!,
    ) as Map<String, dynamic>;
    data['Bad entry'] = {'format': 'bad'};
    await preferences.setString(GalleryExportPresetStore.key, jsonEncode(data));

    expect((await store.load()).single.name, 'Photo archive');
  });

  testWidgets('picker applies built-ins and saves and deletes custom presets', (
    tester,
  ) async {
    GalleryConversionOptions? selected;
    Future<void> mount() => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: GalleryExportPresetPicker(
              enabled: true,
              readOptions: () => _custom,
              onApply: (options) => selected = options,
            ),
          ),
        ),
      ),
    );
    Future<void> openMenu() async {
      await tester.tap(find.byTooltip('Export presets'));
      await tester.pumpAndSettle();
    }

    await mount();
    await tester.pumpAndSettle();
    await openMenu();
    await tester.tap(find.text('2048 px JPEG'));
    await tester.pumpAndSettle();
    expect(selected?.format, GalleryExportFormat.jpeg);
    expect(selected?.maxWidth, 2048);
    expect(selected?.maxHeight, 2048);

    await openMenu();
    await tester.tap(find.text('Full-resolution JPEG'));
    await tester.pumpAndSettle();
    expect(selected?.maxWidth, isNull);
    expect(selected?.maxHeight, isNull);

    await openMenu();
    await tester.tap(find.text('Save current settings…'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'Photo archive');
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();

    await tester.pumpWidget(const SizedBox.shrink());
    await mount();
    await tester.pumpAndSettle();
    await openMenu();
    await tester.tap(find.text('Photo archive'));
    await tester.pumpAndSettle();
    expect(selected?.format, GalleryExportFormat.png);
    expect(selected?.flipVertical, isTrue);

    await openMenu();
    await tester.tap(find.text('Delete preset…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Photo archive'));
    await tester.pumpAndSettle();
    await openMenu();
    expect(find.text('Photo archive'), findsNothing);
  });
}
