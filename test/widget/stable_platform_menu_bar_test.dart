import 'package:crisp_cloud/widgets/stable_platform_menu_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

List<PlatformMenuItem> _menus(String label) => <PlatformMenuItem>[
  PlatformMenu(
    label: 'Edit',
    menus: <PlatformMenuItem>[PlatformMenuItem(label: label)],
  ),
];

void main() {
  testWidgets('same revision keeps the published native menu hierarchy', (
    tester,
  ) async {
    await tester.pumpWidget(
      StablePlatformMenuBar(
        revision: 'a',
        menus: _menus('Copy'),
        child: const SizedBox(),
      ),
    );
    final first = tester.widget<PlatformMenuBar>(find.byType(PlatformMenuBar));
    final firstMenu = first.menus.single as PlatformMenu;
    expect(firstMenu.menus.single.label, 'Copy');

    await tester.pumpWidget(
      StablePlatformMenuBar(
        revision: 'a',
        menus: _menus('Paste'),
        child: const SizedBox(),
      ),
    );
    final second = tester.widget<PlatformMenuBar>(find.byType(PlatformMenuBar));
    expect(identical(first.menus, second.menus), isTrue);
    expect((second.menus.single as PlatformMenu).menus.single.label, 'Copy');
  });

  testWidgets('new revision waits until the open menu closes', (tester) async {
    await tester.pumpWidget(
      StablePlatformMenuBar(
        revision: 'a',
        menus: _menus('Copy'),
        child: const SizedBox(),
      ),
    );
    var menu =
        tester
                .widget<PlatformMenuBar>(find.byType(PlatformMenuBar))
                .menus
                .single
            as PlatformMenu;
    menu.onOpen!();

    await tester.pumpWidget(
      StablePlatformMenuBar(
        revision: 'b',
        menus: _menus('Paste'),
        child: const SizedBox(),
      ),
    );
    menu =
        tester
                .widget<PlatformMenuBar>(find.byType(PlatformMenuBar))
                .menus
                .single
            as PlatformMenu;
    expect(menu.menus.single.label, 'Copy');

    menu.onClose!();
    await tester.pump();
    menu =
        tester
                .widget<PlatformMenuBar>(find.byType(PlatformMenuBar))
                .menus
                .single
            as PlatformMenu;
    expect(menu.menus.single.label, 'Paste');
  });
}
