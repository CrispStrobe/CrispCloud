import 'dart:async';

import 'package:crisp_cloud/widgets/viewer_pane_workspace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('pin, swap, focus, restore folders and reopen recent viewers', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final workspace = container.read(viewerPaneWorkspaceProvider);
    var photoOpens = 0;
    var docCurrent = true;
    final photo = PaneViewerRequest(
      identity: ('account A', '/photo.jpg'),
      title: 'photo.jpg',
      sourceLabel: 'Account A',
      isCurrent: () => true,
      builder: (_) => _PhotoFixture(onMount: () => photoOpens++),
    );
    final doc = PaneViewerRequest(
      identity: ('account B', '/letter.doc'),
      title: 'letter.doc',
      sourceLabel: 'Account B',
      isCurrent: () => docCurrent,
      builder: (_) =>
          const _ViewerFixture(title: 'letter.doc', content: 'DOC content'),
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: ViewerPaneHost(
            files: (_, left, right) => Row(
              children: [
                Expanded(
                  child: left ?? const Center(child: Text('Left folder')),
                ),
                Expanded(
                  child:
                      right ??
                      Center(
                        child: TextButton(
                          onPressed: () => unawaited(workspace.open(doc)),
                          child: const Text('Open DOC from right folder'),
                        ),
                      ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(workspace.available, isTrue);

    Future<void> tap(Finder finder) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    Future<void> choose(String label, {bool left = false}) async {
      final menus = find.byKey(const ValueKey('viewer-pane-menu'));
      await tap(left ? menus.first : menus.last);
      await tap(
        find.ancestor(
          of: find.text(label),
          matching: find.byWidgetPredicate(
            (widget) => widget is PopupMenuItem<Object>,
          ),
        ),
      );
    }

    unawaited(workspace.open(photo));
    await tester.pumpAndSettle();
    expect(find.text('Photo content'), findsOneWidget);
    expect(find.text('Left folder'), findsNothing);
    expect(find.widgetWithText(AppBar, 'photo.jpg'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byKey(const ValueKey('viewer-pane-menu')),
      ),
      findsOneWidget,
    );
    await choose('Pin to left pane');
    expect(find.text('Left viewer'), findsNothing);
    expect(find.text('Open DOC from right folder'), findsOneWidget);
    await tap(find.text('Open DOC from right folder'));
    expect(find.text('DOC content'), findsOneWidget);
    expect(find.text('Photo content'), findsNothing);
    await choose('Pin to right pane');
    expect(find.text('Photo content'), findsOneWidget);
    expect(find.text('DOC content'), findsOneWidget);
    expect(
      tester.getCenter(find.text('Photo content')).dx,
      lessThan(tester.getCenter(find.text('DOC content')).dx),
    );
    await choose('Swap pinned viewers');
    expect(
      tester.getCenter(find.text('Photo content')).dx,
      greaterThan(tester.getCenter(find.text('DOC content')).dx),
    );
    await choose('Focus viewer');
    expect(find.text('Photo content'), findsOneWidget);
    expect(find.text('DOC content'), findsNothing);
    await choose('Restore split view');
    expect(find.text('DOC content'), findsOneWidget);
    await choose('Show folder', left: true);
    expect(find.text('Left folder'), findsOneWidget);
    expect(find.text('Photo content'), findsOneWidget);

    await tap(find.byKey(const ValueKey('viewer-pane-menu')).last);
    expect(find.text('Recent files'), findsOneWidget);
    expect(find.text('Account B'), findsOneWidget);
    await tap(
      find.widgetWithText(PopupMenuItem<PaneViewerRequest>, 'letter.doc'),
    );
    expect(find.text('DOC content'), findsOneWidget);
    expect(find.text('Photo content'), findsNothing);
    await tap(find.byKey(const ValueKey('viewer-pane-menu')).last);
    expect(find.text('Recent files'), findsOneWidget);
    await tap(
      find.widgetWithText(PopupMenuItem<PaneViewerRequest>, 'photo.jpg'),
    );
    expect(find.text('Photo content'), findsOneWidget);
    expect(find.text('DOC content'), findsNothing);
    expect(
      photoOpens,
      1,
      reason: 'Moving the viewer must keep its route mounted.',
    );

    docCurrent = false;
    await tap(find.byKey(const ValueKey('viewer-pane-menu')).last);
    expect(find.text('Recent files'), findsOneWidget);
    final docEntry = tester.widget<PopupMenuItem<PaneViewerRequest>>(
      find.widgetWithText(PopupMenuItem<PaneViewerRequest>, 'letter.doc'),
    );
    expect(docEntry.enabled, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('phone toolbar keeps the pin available in the existing app bar', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final workspace = container.read(viewerPaneWorkspaceProvider);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: ViewerPaneHost(
            files: (_, left, right) => left ?? right ?? const SizedBox.shrink(),
          ),
        ),
      ),
    );
    unawaited(
      workspace.open(
        PaneViewerRequest(
          identity: 'photo.jpg',
          title: 'photo.jpg',
          sourceLabel: 'Photos',
          isCurrent: () => true,
          builder: (_) =>
              const _ViewerFixture(title: 'photo.jpg', content: 'Photo'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final menu = find.byKey(const ValueKey('viewer-pane-menu'));
    expect(find.byType(AppBar), findsOneWidget);
    expect(
      find.descendant(of: find.byType(AppBar), matching: menu),
      findsOneWidget,
    );
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(
      find.ancestor(
        of: find.text('Pin to right pane'),
        matching: find.byWidgetPredicate(
          (widget) => widget is PopupMenuItem<Object>,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('viewer-pane-menu')), findsOneWidget);
    expect(find.byIcon(Icons.push_pin), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.all());
}

class _PhotoFixture extends StatefulWidget {
  const _PhotoFixture({required this.onMount});

  final VoidCallback onMount;

  @override
  State<_PhotoFixture> createState() => _PhotoFixtureState();
}

class _PhotoFixtureState extends State<_PhotoFixture> {
  @override
  void initState() {
    super.initState();
    widget.onMount();
  }

  @override
  Widget build(BuildContext context) {
    return const _ViewerFixture(title: 'photo.jpg', content: 'Photo content');
  }
}

class _ViewerFixture extends StatelessWidget {
  const _ViewerFixture({required this.title, required this.content});

  final String title;
  final String content;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      automaticallyImplyLeading: false,
      title: Text(title),
      actions: [if (ViewerPaneMenu.forContext(context) case final menu?) menu],
    ),
    body: Center(child: Text(content)),
  );
}
