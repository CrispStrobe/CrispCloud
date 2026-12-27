import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/src/embed/word_zotero_transfer.dart';

void main() {
  testWidgets('a verified restore offers new references only on request', (
    tester,
  ) async {
    final calls = <List<String>>[];
    String? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                selected = await showDialog<String>(
                  context: context,
                  builder: (_) => ZoteroTransferDialog(
                    browse: (_) async => '/tmp/source.zip',
                    run: (args) async {
                      calls.add(args);
                      if (args.last == 'csl') return '[{"id":"new"}]';
                      return '{"verified":true,"records":1,"files":1,"unresolved":[],"citationIdentities":{"changed":["BOOK1234"],"added":[],"missing":[]}}';
                    },
                  ),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    Future<void> tap(String text) async {
      await tester.tap(find.text(text).last);
      await tester.pumpAndSettle();
    }

    await tap('Open');
    await tap('Verify ZIP');
    await tap('Restore library');
    await tester.enterText(find.byType(TextField).first, '/tmp/new library');
    await tester.tap(find.byIcon(Icons.folder_open));
    await tester.pumpAndSettle();
    await tap('Run');
    expect(calls.single, [
      '--library',
      '/tmp/new library',
      'restore',
      '/tmp/source.zip',
    ]);
    expect(find.textContaining('1 changed citation IDs'), findsOneWidget);
    expect(selected, isNull);
    await tap('Load restored references');
    expect(calls.last, ['--library', '/tmp/new library', 'csl']);
    expect(selected, '[{"id":"new"}]');
  });
}
