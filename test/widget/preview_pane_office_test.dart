import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crisp_cloud/l10n/app_localizations.dart';
import 'package:crisp_cloud/models/panel_side.dart';
import 'package:crisp_cloud/providers/providers.dart';
import 'package:crisp_cloud/services/local_file_service.dart';
import 'package:crisp_cloud/widgets/preview_pane.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../support/workspace_fixture.dart';
import '../support/workflow_fake_client.dart';

const _wordNamespace =
    'http://schemas.openxmlformats.org/wordprocessingml/2006/main';

/// A minimal macro-enabled Word template package with one formatted paragraph.
Uint8List _wordTemplate() {
  final archive = Archive()
    ..addFile(
      ArchiveFile.bytes(
        '[Content_Types].xml',
        utf8.encode('''
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/word/document.xml" ContentType="application/vnd.ms-word.template.macroEnabledTemplate.main+xml"/>
</Types>
'''),
      ),
    )
    ..addFile(
      ArchiveFile.bytes(
        '_rels/.rels',
        utf8.encode('''
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="main" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
</Relationships>
'''),
      ),
    )
    ..addFile(
      ArchiveFile.bytes(
        'word/document.xml',
        utf8.encode('''
<w:document xmlns:w="$_wordNamespace">
  <w:body>
    <w:p><w:r><w:t>Template preview body</w:t></w:r></w:p>
  </w:body>
</w:document>
'''),
      ),
    );
  return Uint8List.fromList(ZipEncoder().encode(archive)!);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late LocalFileService local;
  late ProviderContainer container;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('dotm_preview_');
    await File(p.join(root.path, 'template.dotm')).writeAsBytes(_wordTemplate());
    local = LocalFileService()..currentPath = root.path;
    container = ProviderContainer(
      overrides: [
        authProvider.overrideWith(
          (_) => WorkspaceTestAuth(WorkflowFakeClient()),
        ),
        localFileServiceProvider.overrideWithValue(local),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    if (await root.exists()) await root.delete(recursive: true);
  });

  testWidgets('a .dotm side preview renders the formatted Word body', (
    tester,
  ) async {
    final panel = container.read(panelProvider(PanelSide.local));
    await tester.runAsync(() => panel.navigateToPath(root.path));
    final file = panel.files!.firstWhere((file) => file.name == 'template.dotm');
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 800,
              height: 600,
              child: PreviewPane(file: file, side: PanelSide.local),
            ),
          ),
        ),
      ),
    );
    // The package parse is asynchronous; wait for the formatted body.
    for (var pass = 0; pass < 200; pass++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 20));
      if (find.textContaining('Template preview body').evaluate().isNotEmpty) {
        break;
      }
    }
    expect(find.textContaining('Template preview body'), findsOneWidget);
    expect(
      find.byType(Markdown),
      findsOneWidget,
      reason: 'the side preview must render the formatted body, not raw text',
    );
    expect(tester.takeException(), isNull);
  });
}
