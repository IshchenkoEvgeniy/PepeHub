import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/ui/app_theme.dart';
import 'package:pepehub/updates/changelog.dart';
import 'package:pepehub/updates/changelog_page.dart';
import 'package:pepehub/updates/update_page.dart';
import 'package:pepehub/updates/update_service.dart';

import 'update_test.dart' show UpdateFixture;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('notes keep headings and lists without Markdown signs', () {
    final lines = parseReleaseNotes('''
# PepeHub 0.44.0

**Аудиокниги**

* Файл `a.mp3` и **важное**,
  перенос строки.
- Второй \\*
1. По номеру

Просто [текст](https://example.org).

| А | Б |
|---|---|

Windows x64 и Android ARM64, сборка 158. Android versionCode 2158.
''');
    expect(
      [for (final l in lines) (l.kind, l.text)],
      [
        (NoteKind.heading, 'Аудиокниги'),
        (NoteKind.bullet, 'Файл a.mp3 и важное, перенос строки.'),
        (NoteKind.bullet, 'Второй *'),
        (NoteKind.bullet, 'По номеру'),
        (NoteKind.text, 'Просто текст.'),
        (NoteKind.text, 'А · Б'),
      ],
    );
  });

  test('every version of the history can be shown', () async {
    final entries = await loadChangelog();
    expect(entries.length, greaterThan(100));
    for (final entry in entries) {
      expect(parseReleaseNotes(entry.notes), isNotEmpty, reason: entry.version);
      expect(entry.date, isNotNull, reason: entry.version);
    }
  });

  testWidgets('the history opens from the update window', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final f = UpdateFixture();
    late UpdateService service;
    await tester.runAsync(() async {
      await f.open();
      f.native.current = const UpdateAppInfo('0.21.0', 2051, 'android-arm64');
      service = await f.service();
      await service.check();
    });
    addTearDown(() async {
      service.dispose();
      await f.close();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.data(Brightness.dark),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.5)),
          child: child!,
        ),
        home: UpdatePage(service: service),
      ),
    );
    await tester.ensureVisible(find.text('История обновлений'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('История обновлений'));
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.byType(ChangelogPage), findsOneWidget);
    final newest = tester
        .widgetList<ExpansionTile>(find.byType(ExpansionTile))
        .first;
    expect(newest.initiallyExpanded, isTrue);
    // Hundreds of versions: rows are made as they are scrolled to.
    expect(find.byType(ExpansionTile).evaluate().length, lessThan(20));
    await tester.scrollUntilVisible(
      find.textContaining('Установлена'),
      600,
      maxScrolls: 200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Версия 0.21.0'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
