import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/reader/reading_activity.dart';

void main() {
  late DateTime now;
  Future<ReadingActivity> open({double? screen}) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    now = DateTime(2027, 1, 2, 12);
    final a = ReadingActivity(
      Repository(db),
      bookId: 'b',
      hash: 'h',
      length: 249684,
      clock: () => now,
      screenChars: () => screen,
    );
    await a.start(0, runTimer: false);
    addTearDown(a.close);
    return a;
  }

  double rate(ReadingActivity a) => a.speedChars * 60000 / a.speedActiveMs;

  // A screen of 1600 characters a minute, moved on by two or three flicks.
  for (final flicks in [
    [(60000, 1600)],
    [(59000, 800), (1000, 800)],
    [(58000, 534), (1000, 533), (1000, 533)],
  ]) {
    test('${flicks.length} flicks a screen give the same speed', () async {
      final a = await open();
      var at = 0;
      for (var i = 0; i < 15; i++) {
        for (final (ms, chars) in flicks) {
          now = now.add(Duration(milliseconds: ms));
          a.move(at += chars);
        }
      }
      expect(a.fresh, 24000);
      expect(rate(a), closeTo(1600, 1));
    });
  }

  test('flipping on past the read screen is still not reading', () async {
    final a = await open();
    now = now.add(const Duration(seconds: 60));
    a.move(1600);
    for (var i = 2; i < 8; i++) {
      now = now.add(const Duration(seconds: 1));
      a.move(1600 * i);
    }
    expect(a.fresh, 1600);
    expect(rate(a), closeTo(1600, 1));
  });

  test('with a large font a second quick page is not reading', () async {
    final a = await open(screen: 600);
    now = now.add(const Duration(seconds: 30));
    a.move(600);
    now = now.add(const Duration(seconds: 1));
    a.move(1200);
    expect(a.fresh, 600);
  });

  test('a quick move after a jump or back is not reading', () async {
    final a = await open();
    now = now.add(const Duration(seconds: 60));
    a.move(800);
    a.move(50000, jump: true);
    now = now.add(const Duration(seconds: 1));
    a.move(50800);
    expect(a.fresh, 800);
    now = now.add(const Duration(seconds: 60));
    a.move(51600);
    now = now.add(const Duration(seconds: 1));
    a.move(51000);
    now = now.add(const Duration(seconds: 1));
    a.move(51600);
    expect(a.fresh + a.repeated, 1600);
  });

  Map<String, dynamic> session(
    String id,
    int seconds, {
    String? group,
    String? source,
    int offset = 0,
  }) {
    final start = DateTime(2027, 1, 2, 12).add(Duration(seconds: offset));
    return {
      'id': id,
      'bookId': 'b',
      'sessionGroup': ?group,
      'source': ?source,
      'spans': [
        {
          'start': start.toUtc().toIso8601String(),
          'end': start
              .add(Duration(seconds: seconds))
              .toUtc()
              .toIso8601String(),
        },
      ],
    };
  }

  test('a visit shorter than a minute keeps its time but is no session', () {
    final totals = readingTotals([
      session('a', 859),
      session('b', 13),
      session('c', 59),
      session('d', 60),
    ]);
    expect(totals.sessions, 2);
    expect(totals.milliseconds, 991000);
  });

  test('parts of one session are measured together', () {
    final totals = readingTotals([
      session('a', 40, group: 'g'),
      session('b', 40, group: 'g', offset: 100),
    ]);
    expect(totals.sessions, 1);
  });

  test('a session written down by hand always counts', () {
    expect(readingTotals([session('a', 30, source: 'manual')]).sessions, 1);
  });
}
