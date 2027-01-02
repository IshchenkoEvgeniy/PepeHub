import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/ui/app_theme.dart';
import 'package:pepehub/ui/shelf_components.dart';

void main() {
  tearDown(() => PepeNavLayout.current.value = PepeNavLayout.defaults());

  test('the chosen number of buttons holds while the width allows it', () {
    final auto = PepeNavLayout.defaults();
    // 360 / 72: five buttons, «Ещё» among them.
    expect(auto.split(360).bar.length, 4);
    final three = auto.copyWith(slots: 3);
    expect(three.split(360).bar.length, 2);
    expect(three.split(1000).bar.length, 2);
    final eight = auto.copyWith(slots: 8);
    expect(eight.split(360).bar.length, 7);
    // Too narrow for eight fingers: as many as fit 44 points each.
    expect(eight.split(300).bar.length, 5);
    final back = PepeNavLayout.fromJson(eight.copyWith(menu: true).toJson())!;
    expect(back.slots, 8);
    expect(back.menu, isTrue);
    expect(PepeNavLayout.fromJson(auto.toJson()), auto);
  });

  test('«Питомник» is hidden everywhere, also in a layout saved with it', () {
    final all = [
      PepeNavLayout.defaults(),
      PepeNavLayout.fromJson({
        'order': ['pets', 'books', 'audio'],
        'bar': ['pets', 'books'],
      })!,
      // Only the hidden entry stood in the bar: the bar is not left empty.
      PepeNavLayout.fromJson({
        'order': ['pets', 'books'],
        'bar': ['pets'],
      })!,
    ];
    for (final layout in all) {
      expect(layout.order, isNot(contains(PepeNavItem.pets)));
      expect(layout.more, isNot(contains(PepeNavItem.pets)));
      expect(layout.bar, contains(PepeNavItem.books));
      expect(layout.order.length, PepeNavItem.values.length - 1);
    }
  });

  testWidgets('menu mode: no bar on a phone, the button in the top left '
      'corner opens the menu on the right', (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    PepeSection? opened;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.data(Brightness.dark),
        home: ShelfShell(
          title: 'Книги',
          navigation: ShelfNavigation(
            current: PepeSection.books,
            onSelect: (section) => opened = section,
            onSettings: () {},
          ),
          body: const SizedBox.expand(),
        ),
      ),
    );
    expect(find.byType(ShelfBottomBar), findsOneWidget);
    expect(find.byKey(const ValueKey('nav-menu')), findsNothing);

    PepeNavLayout.current.value = PepeNavLayout.defaults().copyWith(menu: true);
    await tester.pumpAndSettle();
    expect(find.byType(ShelfBottomBar), findsNothing);
    final button = tester.getCenter(find.byKey(const ValueKey('nav-menu')));
    expect(button.dx, lessThan(60));
    expect(button.dy, lessThan(80));
    // The section title stays beside the button.
    expect(find.text('КНИГИ'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('nav-menu')));
    await tester.pumpAndSettle();
    final drawer = tester.getTopLeft(
      find.byKey(const ValueKey('nav-menu-drawer')),
    );
    expect(drawer.dx, greaterThan(50));
    await tester.tap(find.byKey(const ValueKey('nav-menu:library')));
    await tester.pumpAndSettle();
    expect(opened, PepeSection.library);
    expect(find.byKey(const ValueKey('nav-menu-drawer')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
