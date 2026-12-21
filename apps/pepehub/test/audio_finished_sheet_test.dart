import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/audio/audio_journal.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/ui/audio_finished_sheet.dart';

void main() {
  testWidgets('a finished audiobook shows its listening and offers the '
      'library', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repository = Repository(db);
    final journal = AudioJournal(repository);
    Map<String, dynamic> listen(String book, String day, int minutes) => {
      'kind': 'listen',
      'bookId': book,
      'trackId': 't',
      'positionMs': 0,
      'endMs': minutes * 60000 * 3 ~/ 2,
      'wallMs': minutes * 60000,
      'speed': 1.5,
      'localDay': day,
      'at': '${day}T10:00:00.000Z',
    };
    final stats = (await tester.runAsync(() async {
      await journal.put('audio_event', 'a', listen('book', '2026-12-01', 90));
      await journal.put('audio_event', 'b', listen('book', '2026-12-03', 60));
      // Another book's listening is not counted.
      await journal.put('audio_event', 'c', listen('other', '2026-12-02', 500));
      return loadAudioBookFinishStats(repository, 'book', lengthMs: 13500000);
    }))!;
    expect(stats.listenedMs, 150 * 60000);
    expect(stats.days, 2);
    expect(stats.firstDay, '2026-12-01');
    expect(stats.lastDay, '2026-12-03');
    expect(stats.speed, 1.5);

    AudioFinishedChoice? choice;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => choice = await showAudioFinishedSheet(
              context,
              title: 'Дюна',
              author: 'Фрэнк Герберт',
              stats: stats,
            ),
            child: const Text('Открыть'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Открыть'));
    await tester.pumpAndSettle();
    expect(find.text('Книга прослушана'), findsOneWidget);
    expect(find.text('2 ч 30 мин'), findsOneWidget);
    expect(find.text('3 ч 45 мин'), findsOneWidget);
    expect(find.text('2 дня'), findsOneWidget);
    expect(find.text('×1.5'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('audio-finished-library')));
    await tester.pumpAndSettle();
    expect(choice, AudioFinishedChoice.library);
  });
}
