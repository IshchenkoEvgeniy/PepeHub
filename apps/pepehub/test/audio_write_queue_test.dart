import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';

import 'audio_resume_controller_test.dart' show Harness;

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 200));

/// A save that keeps failing used to stay at the head of the write queue and
/// fail again before every later save: no newer position was stored for the
/// rest of the session and the book reopened at the old place.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);
  tearDownAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = false);

  late Harness h;
  setUp(() async {
    h = Harness();
    await h.open();
  });
  tearDown(() async => h.close());

  test(
    'a position write that keeps failing does not stop later ones',
    () async {
      await h.db.customStatement(
        'CREATE TRIGGER fail_progress BEFORE UPDATE ON audio_progress '
        "WHEN NEW.position_ms=20000 BEGIN SELECT RAISE(ABORT,'disk busy'); END",
      );
      await h.controller.play();
      await h.controller.seek(const Duration(seconds: 20));
      await h.controller.pause();
      await _settle();
      expect(h.controller.error, contains('сохранить позицию'));

      await h.controller.play();
      await h.controller.seek(const Duration(seconds: 40));
      await h.controller.pause();
      await _settle();
      final saved = await h.controller.audioLibrary.progressForTrack('track1');
      expect(saved.locator.positionMs, 40000);
    },
  );

  test(
    'a session deleted while listening does not block the position',
    () async {
      await h.controller.play();
      // The session clock runs on real time.
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      // A save in the middle of listening writes the session so far.
      await h.controller.setSpeed(1.5);
      await _settle();
      final session = await h.db
          .customSelect("SELECT id FROM records WHERE type='session'")
          .getSingle();
      await h.db.customStatement('UPDATE records SET deleted=1 WHERE id=?', [
        session.read<String>('id'),
      ]);

      await h.controller.seek(const Duration(seconds: 40));
      h.now = h.now.add(const Duration(seconds: 30));
      await h.controller.pause();
      await _settle();
      var saved = await h.controller.audioLibrary.progressForTrack('track1');
      expect(saved.locator.positionMs, 40000);

      await h.controller.play();
      await h.controller.seek(const Duration(seconds: 60));
      await h.controller.pause();
      await _settle();
      saved = await h.controller.audioLibrary.progressForTrack('track1');
      expect(saved.locator.positionMs, 60000);
    },
  );
}
