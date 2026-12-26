import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:audio_session/audio_session.dart';

import '../data/repository.dart' show uuid;
import 'models.dart';
import 'video_activity.dart';
import 'video_engine.dart';
import 'video_repository.dart';
import 'video_tools.dart';
import '../music/music_effects.dart';
import '../music/music_metadata.dart';
import '../music/music_tags.dart';
import '../diagnostics/user_message.dart';

class VideoPlaybackController extends ChangeNotifier {
  final VideoRepository repository;
  final VideoPlaybackEngine engine;
  final List<VideoLesson> lessons;

  /// Key of the saved music queue: the item, or the user playlist playing.
  final String? queueKey;
  final Future<void> Function()? beforePlaying;
  final Future<void> Function()? afterPaused;
  final Future<void> Function(VideoLesson)? configureLesson;
  final Future<void> Function(VideoLesson)? validateSource;

  /// Opening and closing titles to skip in a file, from its course.
  final Future<({int introMs, int outroMs})?> Function(VideoLesson)? skipFor;
  final int Function() nowMonotonic;
  final DateTime Function() now;
  final Timer Function(Duration, void Function()) createSleepTimer;
  final Random _random;
  late List<int> _originalOrder = List.unmodifiable(
    List.generate(lessons.length, (i) => i),
  );
  List<int> get _musicOrder => [
    for (final i in _originalOrder)
      if (lessons[i].isAudio && lessons[i].available) i,
  ];
  List<int> _shuffledOrder = const [];
  bool _shuffleEnabled = false;
  int _shuffleCursor = 0;
  bool _queueRestored = false;
  bool _focusInterrupted = false, _resumeFocus = false;
  AudioInterruptionType? _focusType;
  int _focusRevision = 0;
  bool get retainsAudioFocus =>
      _focusInterrupted &&
      _resumeFocus &&
      _focusType != AudioInterruptionType.unknown;

  void _cancelFocusResume() {
    _resumeFocus = false;
    _focusRevision++;
  }

  void _clearFocusInterruption() {
    _cancelFocusResume();
    _focusInterrupted = false;
    _focusType = null;
  }

  /// Pause briefly without abandoning the OS request that delivers focus gain.
  /// Manual actions, timer expiry and a replaced source invalidate this intent.
  Future<void> handleInterruption(AudioInterruptionEvent event) async {
    if (_closed || _closing || current == null) return;
    if (event.begin) {
      if (_focusInterrupted) {
        if (event.type == AudioInterruptionType.unknown) {
          _focusType = event.type;
          _cancelFocusResume();
          await _command(() async {
            if (state.playing) {
              _stopLoop();
              await _pausePlayback();
            }
          });
        }
        return;
      }
      _focusInterrupted = true;
      _focusType = event.type;
      _resumeFocus =
          state.playing && event.type != AudioInterruptionType.unknown;
      final revision = ++_focusRevision;
      await _command(() async {
        if (_focusInterrupted && revision == _focusRevision && state.playing) {
          _stopLoop();
          await _pausePlayback();
        }
      });
    } else {
      final resume =
          _focusInterrupted &&
          _resumeFocus &&
          event.type != AudioInterruptionType.unknown &&
          (_sleepDeadline == null || nowMonotonic() < _sleepDeadline!);
      final revision = _focusRevision;
      _focusInterrupted = false;
      _resumeFocus = false;
      _focusType = null;
      if (resume) {
        await _command(() async {
          if (revision == _focusRevision &&
              !_closed &&
              !_closing &&
              (_sleepDeadline == null || nowMonotonic() < _sleepDeadline!)) {
            await _play();
          }
        });
      }
    }
  }

  MusicRepeat repeatMode = MusicRepeat.off;
  bool get shuffleEnabled => _shuffleEnabled;
  bool get canShuffle => _musicOrder.length > 1;
  List<int> get playbackOrder =>
      _shuffleEnabled ? _shuffledOrder : _originalOrder;
  int get queueIndex =>
      _shuffleEnabled ? _shuffleCursor : _originalOrder.indexOf(index);
  bool get canGoNext => _nextIndex != null;
  bool get canGoPrevious => _previousIndex != null;
  int? get _nextIndex => _neighbour(1);
  int? get _previousIndex => _neighbour(-1);

  /// The next or previous file of the queue that can play: a missing one
  /// is skipped. «Repeat all» wraps forward.
  int? _neighbour(int step) {
    final order = playbackOrder;
    if (order.isEmpty) return null;
    // A song that failed to open is not the current one.
    final audio =
        (current ??
                (index >= 0 && index < lessons.length ? lessons[index] : null))
            ?.isAudio ==
        true;
    final wrap = step > 0 && audio && repeatMode == MusicRepeat.all;
    var position = queueIndex;
    for (var k = 0; k < order.length; k++) {
      position += step;
      if (position >= order.length) {
        if (!wrap) return null;
        position %= order.length;
      }
      if (position < 0) return null;
      final lesson = lessons[order[position]];
      if (!lesson.available) continue;
      return order[position];
    }
    return null;
  }

  final VideoActivitySampler sampler = VideoActivitySampler();
  final Map<String, VideoInterval> _unwritten = {};
  String sessionId = uuid.v4();
  int? _inactiveSince;
  Future<void> _tail = Future.value();
  Future<void>? _closeFuture;
  Timer? _checkpointTimer;
  bool _transition = true,
      _foreground = true,
      _closed = false,
      _closing = false;
  bool _disposed = false, _lastCompleted = false;
  int _lastPosition = -1;
  bool _lastActive = false;
  int index = 0;
  VideoLesson? current;
  String? storageError;
  bool loading = false;
  VideoLoopSettings? loop;
  bool loopRunning = false, loopWaiting = false, _loopPending = false;
  bool _loopArmed = false;
  int loopCompletedPasses = 0, _loopEpoch = 0;
  Timer? _loopTimer;
  final List<VideoSeekEntry> _seekHistory = [];
  List<VideoSeekEntry> get seekHistory => List.unmodifiable(_seekHistory);
  double _unmutedVolume = 100;
  bool audioOnly = false, pipVisible = false;

  /// Skip of the current file; the closing titles end it early once.
  ({int introMs, int outroMs}) titleSkip = (introMs: 0, outroMs: 0);
  bool _outroDone = false;
  bool _requestedAudioOnly = false;
  bool get _playAllowed => _foreground || pipVisible || audioOnly;

  /// The video lesson that starts when the end-of-lesson countdown runs out.
  int? upNextIndex;
  int? _upNextDeadline;
  Timer? _upNextTimer;
  static const upNextDelay = Duration(seconds: 5);
  int? get upNextRemainingMs => _upNextDeadline == null
      ? null
      : (_upNextDeadline! - nowMonotonic()).clamp(0, 60000);

  void _clearUpNext() {
    _upNextTimer?.cancel();
    _upNextTimer = null;
    _upNextDeadline = null;
    upNextIndex = null;
  }

  /// Stays on the finished lesson.
  void cancelUpNext() {
    if (upNextIndex == null) return;
    _clearUpNext();
    _notify();
  }

  /// Skips the rest of the countdown.
  Future<void> playUpNext() => _command(() async {
    final target = upNextIndex;
    _clearUpNext();
    if (target != null) await _load(target);
  });

  Timer? _sleepTimer;
  int? _sleepDeadline;
  int _sleepEpoch = 0;
  String? _sleepEndLesson;
  int? get sleepRemainingMs => _sleepDeadline == null
      ? null
      : (_sleepDeadline! - nowMonotonic()).clamp(0, 86400000);
  bool get sleepAtLessonEnd => _sleepEndLesson != null;

  VideoPlaybackController({
    required this.repository,
    required this.engine,
    required this.lessons,
    this.queueKey,
    this.beforePlaying,
    this.afterPaused,
    this.configureLesson,
    this.validateSource,
    this.skipFor,
    int Function()? nowMonotonic,
    DateTime Function()? now,
    Random? random,
    Timer Function(Duration, void Function())? createSleepTimer,
    Duration? checkpointPeriod = const Duration(seconds: 10),
  }) : _random = random ?? Random(),
       nowMonotonic =
           nowMonotonic ?? (Stopwatch()..start()).elapsedMillisecondsNow,
       now = now ?? DateTime.now,
       createSleepTimer = createSleepTimer ?? Timer.new {
    engine.addListener(_engineChanged);
    if (checkpointPeriod != null) {
      _checkpointTimer = Timer.periodic(checkpointPeriod, (_) {
        if (!_closed && !_closing && current != null && !loading) {
          unawaited(flush().catchError((Object _) {}));
        }
      });
    }
  }

  VideoEngineState get state => engine.state;
  bool get active =>
      !_transition &&
      _playAllowed &&
      !_closed &&
      state.playing &&
      !state.buffering &&
      !state.completed &&
      state.error == null;
  int get positionMs => state.completed && state.durationMs > 0
      ? state.durationMs
      : state.positionMs;
  String? get error =>
      storageError ??
      (state.error == null
          ? null
          : 'Не удалось воспроизвести источник. Проверьте файл или ссылку.');

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// True while listeners are told only that playback moved on a little: the
  /// decoder reports that for every frame, and most of them can skip some.
  bool get positionTick => _positionTick;
  bool _positionTick = false;
  VideoEngineState? _seenState;

  bool _isPositionTick() {
    final before = _seenState, now = _seenState = state;
    if (before == null || _transition || loading) return false;
    final moved = now.positionMs - before.positionMs;
    return moved > 0 &&
        moved < 1000 &&
        now.playing &&
        before.playing &&
        now.durationMs == before.durationMs &&
        now.buffering == before.buffering &&
        now.completed == before.completed &&
        now.speed == before.speed &&
        now.volume == before.volume &&
        now.error == before.error;
  }

  void _sample() {
    final lesson = current;
    if (lesson == null || _closed) return;
    final repeat = loop;
    if (loopRunning &&
        !loopWaiting &&
        active &&
        repeat != null &&
        positionMs >= repeat.startMs &&
        positionMs < repeat.endMs &&
        positionMs - repeat.startMs <= (repeat.endMs - repeat.startMs) ~/ 2) {
      _loopArmed = true;
    }
    if (active && !_lastActive) _resumeSession();
    if (!active && _lastActive) _inactiveSince ??= nowMonotonic();
    if (_lastPosition == positionMs && _lastActive == active) return;
    for (final interval in sampler.sample(
      sessionId: sessionId,
      lessonId: lesson.id,
      mediaVersion: lesson.mediaVersion,
      positionMs: positionMs,
      monotonicMs: nowMonotonic(),
      at: now(),
      speed: state.speed,
      active: active,
      mode: audioOnly ? VideoActivityMode.audio : VideoActivityMode.visual,
    )) {
      _unwritten[interval.id] = interval;
    }
    _lastPosition = positionMs;
    _lastActive = active;
  }

  void _resumeSession() {
    final inactive = _inactiveSince;
    if (inactive != null &&
        nowMonotonic() - inactive > const Duration(minutes: 5).inMilliseconds) {
      sessionId = uuid.v4();
    }
    _inactiveSince = null;
  }

  Future<void> _event(
    VideoLesson lesson,
    String kind,
    int position, {
    Map<String, dynamic> extra = const {},
  }) => repository.event(
    lesson,
    kind,
    position,
    at: now(),
    extra: {'sessionId': sessionId, ...extra},
  );

  void _boundary() {
    _sample();
    sampler.reset();
    _lastPosition = -1;
    _lastActive = false;
  }

  /// Files already reported as not opening, so each is reported once.
  final _unplayable = <String>{};
  Future<void> _marks = Future.value();
  void _mark(Future<void> Function() write) =>
      _marks = _marks.then((_) => write()).catchError((Object _) {});

  /// Counts the files opened; the last one a failure was handled for.
  int _opened = 0, _passedOver = 0;

  /// Songs passed over since one last played.
  int _brokenInRow = 0;

  /// The file before was over: a song that fails to open gives way to the
  /// next one. A song chosen by hand shows its error instead.
  bool _advancing = false;
  bool get _failedToOpen => state.error != null && state.durationMs <= 0;

  void _engineChanged() {
    if (_closed || _disposed) return;
    final tick = _isPositionTick();
    if (!_transition) _sample();
    // Not even its length could be read: the lists stop offering the file.
    if (state.error != null &&
        state.durationMs <= 0 &&
        index >= 0 &&
        index < lessons.length) {
      final failed = lessons[index];
      if (_unplayable.add('${failed.id}:${failed.mediaVersion}')) {
        _mark(() => repository.markUnplayable(failed));
      }
      // mpv reports it after the file was opened.
      if (!_transition &&
          _advancing &&
          _playAllowed &&
          failed.isAudio &&
          _passedOver != _opened) {
        final opened = _passedOver = _opened;
        unawaited(
          _command(() async {
            if (_opened != opened || !_failedToOpen) return;
            await _passOver();
          }).catchError((Object _) {}),
        );
      }
    } else if (state.playing && state.durationMs > 0) {
      _brokenInRow = 0;
    }
    // It plays after all: an early decoder message was not the end of it.
    if (_unplayable.isNotEmpty &&
        state.error == null &&
        state.playing &&
        state.durationMs > 0) {
      if (current case final lesson?
          when _unplayable.remove('${lesson.id}:${lesson.mediaVersion}')) {
        _mark(() => repository.clearUnplayable([lesson.id]));
      }
    }
    final repeat = loop;
    if (!_transition &&
        loopRunning &&
        !loopWaiting &&
        _loopArmed &&
        !_loopPending &&
        _playAllowed &&
        repeat != null &&
        state.error == null &&
        !state.buffering &&
        (state.playing || state.completed) &&
        positionMs >= repeat.endMs) {
      final epoch = _loopEpoch;
      _loopPending = true;
      _loopArmed = false;
      unawaited(
        _command(() => _advanceLoop(epoch))
            .catchError((Object _) {
              _stopLoop();
              _notify();
            })
            .whenComplete(() {
              if (_loopEpoch == epoch) _loopPending = false;
            }),
      );
    }
    final outroAt = state.durationMs - titleSkip.outroMs;
    if (_outroDone && positionMs < outroAt - 3000) _outroDone = false;
    if (!_transition &&
        !loopRunning &&
        !_outroDone &&
        titleSkip.outroMs > 0 &&
        state.durationMs > titleSkip.outroMs + 10000 &&
        state.playing &&
        !state.completed &&
        current != null &&
        !current!.isAudio &&
        positionMs >= outroAt) {
      // The closing titles count as the end: the file is watched and the
      // next one counts down as after a real end.
      _outroDone = true;
      final lesson = current!,
          position = positionMs,
          at = now(),
          session = sessionId;
      unawaited(
        _command(() async {
          if (current?.id != lesson.id) return;
          await _pause();
          await repository.setLearningState(lesson, manualComplete: true);
          await _finish(lesson, position, at, session);
        }).catchError((Object _) {}),
      );
    }
    if (!_transition &&
        !loopRunning &&
        !_outroDone &&
        state.completed &&
        !_lastCompleted &&
        current != null) {
      final lesson = current!,
          position = positionMs,
          at = now(),
          session = sessionId;
      unawaited(
        _command(() async {
          if (current?.id != lesson.id) return;
          await _finish(lesson, position, at, session);
        }).catchError((Object _) {}),
      );
    }
    _lastCompleted = state.completed;
    _positionTick = tick;
    try {
      _notify();
    } finally {
      _positionTick = false;
    }
  }

  /// Plays song [target] of the queue, or the first after it that opens.
  Future<void> _advance(int target) async {
    _advancing = true;
    try {
      await _load(target, advancing: true);
    } catch (_) {
      // The error of the last one is shown.
      if (!await _passOver()) rethrow;
      return;
    }
    if (_failedToOpen && _passedOver != _opened) {
      _passedOver = _opened;
      await _passOver();
    }
  }

  /// On from a song that did not open; false when there is nowhere to go or
  /// the whole queue has failed.
  Future<bool> _passOver() async {
    final next = _nextIndex;
    if (next == null || ++_brokenInRow >= playbackOrder.length) return false;
    await _advance(next);
    return true;
  }

  /// After the end of a file: save, sleep timer, the next file.
  Future<void> _finish(
    VideoLesson lesson,
    int position,
    DateTime at,
    String session,
  ) async {
    await _persistLeaving();
    final sleepAtEnd = _sleepEndLesson == '${lesson.id}:${lesson.mediaVersion}';
    if (sleepAtEnd) {
      _cancelSleep();
      await _pause();
    }
    await repository.event(
      lesson,
      'end',
      position,
      at: at,
      extra: {'sessionId': session},
    );
    // Music playlists advance; courses retain their existing lesson behavior.
    final nextIndex = repeatMode == MusicRepeat.one && lesson.isAudio
        ? index
        : _nextIndex;
    if (!sleepAtEnd &&
        lesson.isAudio &&
        _playAllowed &&
        current?.id == lesson.id &&
        nextIndex != null &&
        lessons[nextIndex].isAudio &&
        lessons[nextIndex].available) {
      await _advance(nextIndex);
    } else if (!sleepAtEnd &&
        !lesson.isAudio &&
        _playAllowed &&
        current?.id == lesson.id &&
        nextIndex != null &&
        !lessons[nextIndex].isAudio &&
        lessons[nextIndex].available &&
        await repository.autoNext()) {
      // Courses, series and playlists count down into the next lesson;
      // the player shows the countdown with «Cancel».
      _clearUpNext();
      upNextIndex = nextIndex;
      _upNextDeadline = nowMonotonic() + upNextDelay.inMilliseconds;
      _upNextTimer = createSleepTimer(upNextDelay, () {
        if (upNextIndex == nextIndex && current?.id == lesson.id) {
          unawaited(playUpNext().catchError((Object _) {}));
        }
      });
      _notify();
    }
  }

  /// Applies a changed skip to the file being played.
  void applySkip(VideoLesson lesson, ({int introMs, int outroMs}) value) {
    if (current?.id != lesson.id) return;
    titleSkip = value;
    _outroDone = false;
    _notify();
  }

  Future<void> _command(Future<void> Function() action) {
    if (_closed || _closing) return Future.value();
    return _enqueue(action);
  }

  Future<void> _enqueue(Future<void> Function() action) {
    final operation = _tail.then((_) => action());
    _tail = operation.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {
        storageError =
            'Не удалось выполнить действие или сохранить медиа: ${describeError(error)}';
        _notify();
      },
    );
    return operation;
  }

  Future<void> load(int nextIndex, {bool play = true}) => _command(() async {
    await _restoreQueue();
    await _load(nextIndex, play: play);
  });
  Future<void> next() => _command(() async {
    final target = _nextIndex;
    if (target != null) await _load(target);
  });
  Future<void> previous() => _command(() async {
    final target = _previousIndex;
    if (target != null) await _load(target);
  });
  Future<void> setShuffle(bool enabled) => _command(() async {
    if (_shuffleEnabled == enabled) return;
    if (enabled) {
      if (!canShuffle || current?.isAudio != true) return;
      final remaining = _musicOrder.where((i) => i != index).toList()
        ..shuffle(_random);
      _shuffledOrder = List.unmodifiable([index, ...remaining]);
      _shuffleCursor = 0;
    }
    _shuffleEnabled = enabled;
    await _saveQueue();
    _notify();
  });

  Future<void> setRepeat(MusicRepeat mode) => _command(() async {
    if (current?.isAudio != true) return;
    repeatMode = mode;
    await _saveQueue();
    _notify();
  });

  Future<void> reorderQueue(int from, int to) => _command(() async {
    if (current?.isAudio != true) return;
    final order = [...playbackOrder];
    if (from < 0 || from >= order.length || to < 0 || to >= order.length) {
      throw RangeError('Позиция в очереди');
    }
    order.insert(to, order.removeAt(from));
    await _replaceQueue(order);
  });

  Future<void> playNext(int lessonIndex) => _command(() async {
    if (lessonIndex < 0 ||
        lessonIndex >= lessons.length ||
        !lessons[lessonIndex].isAudio ||
        !lessons[lessonIndex].available) {
      throw ArgumentError('Выберите доступный музыкальный трек');
    }
    if (current?.isAudio != true || lessonIndex == index) return;
    final order = [...playbackOrder]..remove(lessonIndex);
    order.insert(order.indexOf(index) + 1, lessonIndex);
    await _replaceQueue(order);
  });

  Future<void> removeFromQueue(int lessonIndex) => _command(() async {
    if (current?.isAudio != true || lessonIndex == index) return;
    _originalOrder = List.unmodifiable(
      _originalOrder.where((i) => i != lessonIndex),
    );
    await _replaceQueue([...playbackOrder]..remove(lessonIndex));
  });

  Future<void> _replaceQueue(List<int> order) async {
    if (_shuffleEnabled) {
      _shuffledOrder = List.unmodifiable(order);
      _shuffleCursor = order.indexOf(index);
      _originalOrder = List.unmodifiable([
        ..._originalOrder,
        ...order.where((i) => !_originalOrder.contains(i)),
      ]);
    } else {
      _originalOrder = List.unmodifiable(order);
    }
    await _saveQueue();
    _notify();
  }

  Future<void> _restoreQueue() async {
    if (_queueRestored || lessons.isEmpty) return;
    _queueRestored = true;
    final saved = await repository.musicQueue(queueKey ?? lessons.first.itemId);
    if (saved == null || saved['version'] != 1) return;
    final byId = {for (var i = 0; i < lessons.length; i++) lessons[i].id: i};
    List<int> decode(Object? raw) => raw is! List
        ? []
        : [
            for (final id in raw.whereType<String>().toSet())
              if (byId[id] != null && lessons[byId[id]!].available) byId[id]!,
          ];
    final base = decode(saved['base']), shuffled = decode(saved['order']);
    final known = saved['known'] is List
        ? (saved['known'] as List).toSet()
        : <Object?>{};
    final added = [
      for (var i = 0; i < lessons.length; i++)
        if (!known.contains(lessons[i].id) && lessons[i].available) i,
    ];
    if (saved['base'] is List) {
      _originalOrder = List.unmodifiable([...base, ...added]);
    }
    if (saved['shuffle'] == true && shuffled.isNotEmpty) {
      _shuffledOrder = List.unmodifiable([
        ...shuffled,
        ...added.where((i) => lessons[i].isAudio && lessons[i].available),
      ]);
      _shuffleEnabled = true;
    }
    repeatMode = MusicRepeat.values.firstWhere(
      (mode) => mode.name == saved['repeat'],
      orElse: () => MusicRepeat.off,
    );
  }

  /// What the saved queue was made from: its lists are never edited in place.
  Object? _savedQueue;

  Future<void> _saveQueue() async {
    if (current?.isAudio != true || lessons.isEmpty) return;
    final queue = (
      current!.id,
      _shuffleEnabled,
      repeatMode,
      _originalOrder,
      playbackOrder,
    );
    if (queue == _savedQueue) return;
    await repository.saveMusicQueue(queueKey ?? lessons.first.itemId, {
      'version': 1,
      'shuffle': _shuffleEnabled,
      'repeat': repeatMode.name,
      'current': current!.id,
      // A song that is unavailable now was not removed from the queue: left
      // out here, it joins the queue again when it is back.
      'known': [
        for (final (i, lesson) in lessons.indexed)
          if (lesson.available || _originalOrder.contains(i)) lesson.id,
      ],
      'base': [for (final i in _originalOrder) lessons[i].id],
      'order': [for (final i in playbackOrder) lessons[i].id],
    });
    _savedQueue = queue;
  }

  /// Saves how music sounds and applies it to the track playing now.
  Future<void> setAudioEffects(MusicAudioEffects effects) async {
    await effects.save(repository.repository);
    if (current?.isAudio == true) await engine.setAudioEffects(effects);
  }

  Future<void> updateMusicDetails(
    String title,
    MusicMetadata metadata, {
    String? lessonId,
    String? mediaVersion,
  }) => _command(() async {
    final lesson = current;
    if (lesson == null || !lesson.isAudio) return;
    if (lessonId != null && lesson.id != lessonId ||
        mediaVersion != null && lesson.mediaVersion != mediaVersion) {
      throw StateError('Трек изменился. Откройте сведения заново.');
    }
    final updated = await repository.saveMusicDetails(lesson, title, metadata);
    lessons[index] = current = updated;
    _notify();
  });
  Future<void> _load(
    int nextIndex, {
    bool play = true,
    bool advancing = false,
  }) async {
    _advancing = advancing;
    _opened++;
    _clearFocusInterruption();
    if (nextIndex < 0 || nextIndex >= lessons.length) return;
    if (!lessons[nextIndex].available) {
      throw StateError(
        lessons[nextIndex].isAudio
            ? 'Трек недоступен. Обновите или переподключите папку музыки'
            : 'Файл недоступен. Обновите или переподключите папку',
      );
    }
    _stopLoop(clear: true);
    _clearUpNext();
    _seekHistory.clear();
    _boundary();
    _transition = true;
    loading = true;
    _notify();
    try {
      // The speed the user is watching at carries over to lessons that have
      // none of their own.
      final carriedSpeed = current != null ? state.speed : null;
      if (current != null) {
        await engine.pause();
        await _persistLeaving();
      }
      final lesson = lessons[nextIndex];
      final saved = await repository.progress(lesson);
      final restartTrack = lesson.isAudio && current != null;
      var startMs = restartTrack ? 0 : saved?.positionMs ?? 0;
      final duration = lesson.durationMs;
      // A finished lesson starts over instead of opening on its last frame.
      if (duration != null && duration > 20000 && startMs >= duration - 10000) {
        startMs = 0;
      }
      final nextSkip = lesson.isAudio
          ? null
          : await skipFor?.call(lesson).catchError((Object _) => null);
      titleSkip = nextSkip ?? (introMs: 0, outroMs: 0);
      _outroDone = false;
      // Left on the closing titles: watched, starts over like a finished one.
      if (duration != null &&
          titleSkip.outroMs > 0 &&
          startMs >= duration - titleSkip.outroMs - 10000) {
        startMs = 0;
      }
      if (titleSkip.introMs > 0 &&
          startMs < titleSkip.introMs &&
          (duration == null || titleSkip.introMs < duration - 10000)) {
        startMs = titleSkip.introMs;
      }
      final speed =
          saved?.speed ??
          carriedSpeed ??
          await repository.recentSpeed(lessons.map((l) => l.id)) ??
          1;
      // Clear the old lesson before opening, so a failed open cannot save the
      // new engine's position as progress for the previous lesson.
      current = null;
      index = nextIndex;
      if (lesson.isAudio && !playbackOrder.contains(nextIndex)) {
        if (_shuffleEnabled) {
          _shuffledOrder = List.unmodifiable([..._shuffledOrder, nextIndex]);
          if (!_originalOrder.contains(nextIndex)) {
            _originalOrder = List.unmodifiable([..._originalOrder, nextIndex]);
          }
        } else {
          _originalOrder = List.unmodifiable([..._originalOrder, nextIndex]);
        }
      }
      if (_shuffleEnabled) {
        if (lesson.isAudio) {
          _shuffleCursor = _shuffledOrder.indexOf(nextIndex);
        } else {
          _shuffleEnabled = false;
        }
      }
      await validateSource?.call(lesson);
      await engine.open(
        lesson,
        positionMs: startMs,
        speed: speed.isFinite ? speed.clamp(.5, 3).toDouble() : 1,
      );
      current = lesson;
      // Music gets the listener's sound; videos and courses play as made.
      try {
        await engine.setAudioEffects(
          lesson.isAudio
              ? await MusicAudioEffects.load(repository.repository)
              : MusicAudioEffects.none,
        );
      } catch (_) {
        /* Sound effects are optional and never stop playback. */
      }
      if (lesson.isAudio) {
        try {
          final decoded = await engine.readMusicMetadata(lesson);
          if (decoded != null) {
            final existing = lesson.music;
            // The decoder does not know Windows-1251: what the file's own
            // tags say, as the list shows them, goes first.
            final own = await readLessonTags(lesson)
                .catchError((Object _) => null);
            String first(String? a, String b) => a?.isNotEmpty == true ? a! : b;
            final tags = (
              first(own?.title, decoded.$1),
              MusicMetadata(
                artist: first(own?.artist, decoded.$2.artist),
                album: first(own?.album, decoded.$2.album),
                trackNumber: own?.trackNumber ?? decoded.$2.trackNumber,
                coverPath: decoded.$2.coverPath,
              ),
            );
            final merged = MusicMetadata(
              artist: existing?.artist.isNotEmpty == true
                  ? existing!.artist
                  : tags.$2.artist,
              album: existing?.album.isNotEmpty == true
                  ? existing!.album
                  : tags.$2.album,
              trackNumber: existing?.trackNumber ?? tags.$2.trackNumber,
              coverPath: existing?.coverPath ?? tags.$2.coverPath,
            );
            lessons[index] = current = await repository.saveMusicDetails(
              lesson,
              existing == null && tags.$1.isNotEmpty ? tags.$1 : lesson.title,
              merged,
            );
          }
        } catch (_) {
          /* Optional tags must never prevent playback. */
        }
      }
      final nextAudioOnly = lesson.isAudio || _requestedAudioOnly;
      await engine.setAudioOnly(nextAudioOnly);
      audioOnly = nextAudioOnly;
      if (_sleepEndLesson != null &&
          _sleepEndLesson != '${lesson.id}:${lesson.mediaVersion}') {
        _cancelSleep();
      }
      await configureLesson?.call(lesson);
      _lastCompleted = false;
      storageError = null;
      if (play && _playAllowed) {
        await beforePlaying?.call();
        await engine.play();
      }
      await _event(lesson, 'open', positionMs);
      await _saveQueue();
    } finally {
      loading = false;
      _transition = false;
      _boundary();
      _sample();
      _notify();
    }
  }

  Future<void> toggle() => _command(() async {
    if (state.playing) {
      await _pause();
    } else {
      _clearFocusInterruption();
      await _play();
    }
  });
  Future<void> play() {
    _clearFocusInterruption();
    return _command(_play);
  }

  Future<void> _play() async {
    if (current == null || !_playAllowed || _focusInterrupted) return;
    _clearUpNext();
    if (loopWaiting) _stopLoop();
    await beforePlaying?.call();
    _boundary();
    _transition = true;
    try {
      if (state.completed) await engine.seek(0);
      await engine.play();
    } finally {
      _transition = false;
      _boundary();
    }
    _sample();
    await _event(current!, 'play', positionMs);
    _notify();
  }

  Future<void> pause() {
    _cancelFocusResume();
    return _command(_pause);
  }

  Future<void> _pause() async {
    _clearUpNext();
    _cancelFocusResume();
    _stopLoop();
    await _pausePlayback();
  }

  Future<void> _pausePlayback() async {
    _boundary();
    _transition = true;
    try {
      await engine.pause();
      _inactiveSince ??= nowMonotonic();
      await afterPaused?.call();
      // Also asked by an audiobook that takes the sound: a file replaced
      // meanwhile must not keep it from starting.
      if (await _persistLeaving() && current != null) {
        await _event(current!, 'pause', positionMs);
      }
    } finally {
      _transition = false;
      _sample();
      _notify();
    }
  }

  Future<void> seek(int targetMs) => _command(() => _seek(targetMs));
  Future<void> _seek(
    int targetMs, {
    String reason = 'user',
    bool stopLoop = true,
    bool remember = true,
  }) async {
    if (current == null) return;
    _clearUpNext();
    if (stopLoop) _stopLoop();
    final target = state.durationMs > 0
        ? targetMs.clamp(0, state.durationMs)
        : targetMs.clamp(0, 1 << 53);
    final from = positionMs;
    _boundary();
    _transition = true;
    try {
      // Persist the preceding interval before a discontinuity moves the clock.
      await _persist();
      await engine.seek(target);
      if (remember && target != from) {
        _seekHistory.add(VideoSeekEntry(from, target));
        if (_seekHistory.length > 50) _seekHistory.removeAt(0);
      }
      await _event(
        current!,
        'seek',
        target,
        extra: {'fromMs': from, 'toMs': target, 'reason': reason},
      );
      await _persist();
    } finally {
      _transition = false;
      _boundary();
      _sample();
      _notify();
    }
  }

  Future<void> skip(int milliseconds) =>
      _command(() => _seek(positionMs + milliseconds));
  Future<void> setSpeed(double speed) => _command(() async {
    if (!speed.isFinite || speed < .5 || speed > 3) {
      throw ArgumentError('Скорость: 0,5–3×');
    }
    _boundary();
    _transition = true;
    try {
      await _persist();
      await engine.setSpeed(speed);
      if (current != null) {
        await _event(current!, 'speed', positionMs, extra: {'speed': speed});
      }
      await _persist();
    } finally {
      _transition = false;
      _boundary();
      _sample();
      _notify();
    }
  });

  Future<void> setVolume(double volume) =>
      _command(() => engine.setVolume(volume.clamp(0, 100)));

  /// Presentation changes share the playback queue and never apply to a lesson
  /// that was replaced while an import dialog or settings save was pending.
  Future<bool> changePresentation(
    VideoLesson lesson,
    Future<void> Function() change,
  ) async {
    var applied = false;
    await _command(() async {
      if (current?.id != lesson.id ||
          current?.mediaVersion != lesson.mediaVersion) {
        return;
      }
      _boundary();
      _transition = true;
      try {
        await _persist();
        await change();
        applied = true;
      } finally {
        _transition = false;
        _boundary();
        _sample();
        _notify();
      }
    });
    return applied;
  }

  Future<void> adjustVolume(double delta) =>
      _command(() => engine.setVolume((state.volume + delta).clamp(0, 100)));
  Future<void> toggleMute() => _command(() async {
    if (state.volume > 0) {
      _unmutedVolume = state.volume.clamp(1, 100);
      await engine.setVolume(0);
    } else {
      await engine.setVolume(_unmutedVolume);
    }
  });

  Future<void> returnFromSeek() => _command(() async {
    if (_seekHistory.isEmpty) return;
    final previous = _seekHistory.last;
    await _seek(previous.fromMs, reason: 'undo', remember: false);
    _seekHistory.removeLast();
  });

  void _stopLoop({bool clear = false}) {
    _loopEpoch++;
    _loopTimer?.cancel();
    _loopTimer = null;
    loopRunning = loopWaiting = _loopPending = _loopArmed = false;
    if (clear) {
      loop = null;
      loopCompletedPasses = 0;
    }
  }

  Future<void> startLoop(VideoLoopSettings settings) => _command(() async {
    settings.validate(durationMs: state.durationMs);
    if (current == null || !_playAllowed) return;
    _stopLoop();
    loop = settings;
    loopCompletedPasses = 0;
    await _seek(
      settings.startMs,
      reason: 'loop-start',
      stopLoop: false,
      remember: false,
    );
    loopRunning = true;
    try {
      await _play();
      await _event(
        current!,
        'loop-start',
        positionMs,
        extra: {
          'startMs': settings.startMs,
          'endMs': settings.endMs,
          'totalPasses': settings.totalPasses,
          'pauseMs': settings.pauseMs,
        },
      );
    } catch (_) {
      _stopLoop();
      rethrow;
    }
    _notify();
  });

  Future<void> stopLoop() => _command(() async {
    _stopLoop();
    _notify();
  });

  Future<void> _advanceLoop(int epoch) async {
    final repeat = loop;
    if (_loopEpoch != epoch ||
        !loopRunning ||
        !_playAllowed ||
        repeat == null) {
      return;
    }
    await _pausePlayback();
    if (_loopEpoch != epoch || !loopRunning || !_playAllowed || _closing) {
      return;
    }
    loopCompletedPasses++;
    await _event(
      current!,
      'loop-pass',
      positionMs,
      extra: {'pass': loopCompletedPasses},
    );
    if (repeat.totalPasses != null &&
        loopCompletedPasses >= repeat.totalPasses!) {
      _stopLoop();
      if (positionMs != repeat.endMs) {
        await _seek(repeat.endMs, reason: 'loop-end', remember: false);
      }
      _notify();
      return;
    }
    if (repeat.pauseMs > 0) {
      loopWaiting = true;
      _loopTimer = Timer(Duration(milliseconds: repeat.pauseMs), () {
        unawaited(
          _command(() => _resumeLoop(epoch)).catchError((Object _) {
            _stopLoop();
            _notify();
          }),
        );
      });
      _notify();
    } else {
      await _resumeLoop(epoch);
    }
  }

  Future<void> _resumeLoop(int epoch) async {
    final repeat = loop;
    if (_loopEpoch != epoch ||
        !loopRunning ||
        !_playAllowed ||
        repeat == null ||
        _closing) {
      return;
    }
    loopWaiting = false;
    _loopArmed = false;
    await _seek(
      repeat.startMs,
      reason: 'loop-repeat',
      stopLoop: false,
      remember: false,
    );
    await _play();
    _notify();
  }

  Future<void> setForeground(bool visible, {bool pauseHidden = true}) {
    if (_closed || _closing) return Future.value();
    _boundary();
    _foreground = visible;
    if (!visible) _inactiveSince ??= nowMonotonic();
    _sample();
    return _command(() async {
      if (pauseHidden && !_playAllowed) await _pause();
      _sample();
      _notify();
    });
  }

  Future<void> setAudioOnly(bool enabled) => _command(() async {
    if (current?.isAudio == true && !enabled) return;
    _requestedAudioOnly = enabled;
    if (audioOnly == enabled) return;
    _boundary();
    await _persist();
    _transition = true;
    try {
      await engine.setAudioOnly(enabled);
      audioOnly = enabled;
      if (!_playAllowed) await _pause();
      if (current != null) {
        await _event(
          current!,
          'mode',
          positionMs,
          extra: {'mode': enabled ? 'audio' : 'visual'},
        );
      }
    } finally {
      _transition = false;
      _boundary();
      _sample();
      _notify();
    }
  });

  Future<void> setPipVisible(bool visible) => _command(() async {
    if (pipVisible == visible) return;
    _boundary();
    await _persist();
    pipVisible = visible;
    if (!_playAllowed) await _pause();
    _sample();
    _notify();
  });

  void _cancelSleep() {
    _sleepEpoch++;
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepDeadline = null;
    _sleepEndLesson = null;
  }

  Future<void> setSleepTimer(
    Duration? duration, {
    bool untilLessonEnd = false,
  }) => _command(() async {
    if (duration != null &&
        (duration < const Duration(seconds: 1) ||
            duration > const Duration(hours: 24))) {
      throw ArgumentError('Таймер: от 1 секунды до 24 часов');
    }
    _cancelSleep();
    if (untilLessonEnd && current != null) {
      _sleepEndLesson = '${current!.id}:${current!.mediaVersion}';
    }
    if (duration != null) {
      _sleepDeadline = nowMonotonic() + duration.inMilliseconds;
      final epoch = _sleepEpoch;
      _sleepTimer = createSleepTimer(
        duration,
        () => unawaited(
          _command(() async {
            if (epoch != _sleepEpoch) return;
            _cancelSleep();
            await _pause();
          }).catchError((Object _) {}),
        ),
      );
    }
    _notify();
  });

  /// The position last written: standing on pause writes nothing more, so the
  /// file does not keep looking like the one watched most recently.
  Object? _savedProgress;

  /// Saves before leaving a file. One deleted meanwhile has nowhere to save
  /// to; that must not lock the player on it. Returns whether it was saved.
  Future<bool> _persistLeaving() async {
    try {
      await _persist();
      return true;
    } on VideoLessonGoneError {
      final id = current?.id;
      _unwritten.removeWhere((_, interval) => interval.lessonId == id);
      return false;
    }
  }

  Future<void> _persist() async {
    final lesson = current;
    if (lesson == null) return;
    final pending = _unwritten.values.toList();
    final progress = (
      lesson.id,
      lesson.mediaVersion,
      positionMs,
      state.speed,
      state.durationMs,
    );
    if (pending.isEmpty && progress == _savedProgress) {
      await _saveQueue();
      storageError = null;
      return;
    }
    await repository.checkpoint(
      lesson: lesson,
      progress: VideoProgress(
        lessonId: lesson.id,
        mediaVersion: lesson.mediaVersion,
        positionMs: positionMs.clamp(0, 1 << 53),
        speed: state.speed,
        updatedAt: now(),
      ),
      intervals: pending,
      durationMs: state.durationMs > 0 ? state.durationMs : null,
    );
    _savedProgress = progress;
    await _saveQueue();
    for (final interval in pending) {
      if (identical(_unwritten[interval.id], interval)) {
        _unwritten.remove(interval.id);
      }
    }
    storageError = null;
  }

  Future<void> flush() => _command(() async {
    _sample();
    await _persist();
  });

  Future<void> close() {
    _clearFocusInterruption();
    if (_closed) return Future.value();
    final previous = _closeFuture;
    if (previous != null) return previous;
    _closing = true;
    _clearUpNext();
    _cancelSleep();
    _stopLoop(clear: true);
    final operation = _enqueue(() async {
      _boundary();
      _transition = true;
      await engine.pause();
      if (await _persistLeaving() && current != null) {
        await _event(current!, 'close', positionMs);
      }
      // Kept running until here: after a failed close watching may go on.
      _checkpointTimer?.cancel();
      engine.removeListener(_engineChanged);
      await engine.close();
      _closed = true;
    });
    _closeFuture = operation.then<void>(
      (_) {},
      onError: (Object e, StackTrace s) {
        _closing = false;
        _closeFuture = null;
        _transition = false;
        Error.throwWithStackTrace(e, s);
      },
    );
    return _closeFuture!;
  }

  @override
  void dispose() {
    _disposed = true;
    _clearUpNext();
    _cancelSleep();
    _stopLoop(clear: true);
    _checkpointTimer?.cancel();
    super.dispose();
  }
}

extension on Stopwatch {
  int elapsedMillisecondsNow() => elapsedMilliseconds;
}
