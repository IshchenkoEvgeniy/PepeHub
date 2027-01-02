import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../diagnostics/error_log.dart';
import '../media/audio_controller.dart';
import '../video/video_session.dart';
import 'home_widget_data.dart';

const homeWidgetChannel = MethodChannel('app.pepehub/home_widgets');

/// Keeps the Android home screen widgets up to date and carries out their
/// taps. Everything is refreshed when the app leaves the screen; the player
/// also while an audiobook plays. There is no background polling.
class HomeWidgetService {
  final HomeWidgetData data;
  final AudioController? audio;

  /// The player of «Музыка» and «Медиа».
  final VideoPlaybackSession? media;

  /// Opens what a widget points at: `{open: book|audio|video|…, id, …}`.
  final Future<void> Function(Map<String, dynamic> target) onOpen;
  final Duration settle;
  HomeWidgetService({
    required this.data,
    required this.onOpen,
    this.audio,
    this.media,
    this.settle = const Duration(milliseconds: 1200),
  });

  AppLifecycleListener? _lifecycle;
  Timer? _tick, _settle, _playerSoon, _musicSoon;
  Set<String> _placed = {};
  String? _playerState, _musicState, _songKey;
  int _ticks = 0;
  bool _disposed = false, _opening = false;
  Future<void> _work = Future.value();

  Future<void> start() async {
    homeWidgetChannel.setMethodCallHandler(_call);
    _lifecycle = AppLifecycleListener(onHide: refreshSoon);
    audio?.addListener(_audioChanged);
    media?.addListener(_musicChanged);
    _tick = Timer.periodic(const Duration(minutes: 1), (_) => _minute());
    // First data for widgets placed before the first launch of this version.
    refreshSoon();
    await _drain();
    if (!_disposed) await homeWidgetChannel.invokeMethod<void>('ready');
  }

  void dispose() {
    _disposed = true;
    homeWidgetChannel.setMethodCallHandler(null);
    _lifecycle?.dispose();
    audio?.removeListener(_audioChanged);
    media?.removeListener(_musicChanged);
    _tick?.cancel();
    _settle?.cancel();
    _playerSoon?.cancel();
    _musicSoon?.cancel();
  }

  Future<void> _call(MethodCall call) async {
    if (_disposed) return;
    switch (call.method) {
      case 'open':
        await _drain();
      case 'command':
        await command('${call.arguments}');
      case 'placed':
        refreshSoon();
    }
  }

  /// Opens the taps waiting on the Android side, a cold start included.
  Future<void> _drain() async {
    if (_opening) return;
    _opening = true;
    try {
      while (!_disposed) {
        final raw = await homeWidgetChannel.invokeMethod<String>('next');
        if (raw == null) return;
        final target = jsonDecode(raw);
        // Not awaited: opening ends only when the opened screen closes.
        if (target is Map<String, dynamic>) {
          unawaited(_guard('open', () => onOpen(target)));
        }
      }
    } on PlatformException catch (error, stack) {
      ErrorLog.record(error, stack, context: 'home widget');
    } finally {
      _opening = false;
    }
  }

  /// The buttons of the player widget and of the music widget.
  Future<void> command(String name) => _guard('command', () async {
    if (name.startsWith('music-')) return _music(name);
    final player = audio;
    if (player == null) return;
    if (player.current == null) {
      final last = await data.lastAudio();
      if (last == null) return;
      final tracks = await player.assets.audioTracks(
        last.bookId,
        firstOnly: true,
      );
      if (tracks.isEmpty) return;
      await player.open(tracks.first, last.title);
    }
    switch (name) {
      case 'play':
        await (player.playing ? player.pause() : player.play());
      case 'back':
        await player.rewind();
      case 'forward':
        await player.fastForward();
      case 'sleep':
        final next = nextHomeWidgetSleep(
          player.sleepMode,
          player.sleepUntil?.difference(player.now()),
        );
        player.setSleepTimer(next.minutes, mode: next.mode);
    }
    await _push(const {'player'});
  });

  Future<void> _music(String name) async {
    final session = media;
    if (session == null) return;
    final player = session.controller;
    if (player?.current?.isAudio == true) {
      switch (name) {
        case 'music-play':
          await (player!.state.playing ? session.pause() : session.play());
        case 'music-next':
          await session.skipToNext();
        case 'music-previous':
          await session.skipToPrevious();
      }
    } else if (session.pageAttached) {
      // A video page is open: the music gets a page of its own above it.
      await onOpen({'open': 'music', 'play': true});
      return;
    } else {
      final last = await data.lastMusic();
      if (last == null) return;
      await session.open(last.item, last.lessons, last.index);
    }
    await _push(const {'music'});
  }

  void _musicChanged() {
    final session = media;
    if (session == null || _disposed) return;
    final item = session.item, lesson = session.controller?.current;
    final song = lesson != null && lesson.isAudio;
    // Called several times a second while something plays.
    final state = song
        ? '${lesson.id}|${lesson.title}|${session.controller!.state.playing}'
        : '';
    if (state == _musicState) return;
    _musicState = state;
    if (song && item != null) {
      final key = '${item.id}|${lesson.id}';
      if (key != _songKey) {
        _songKey = key;
        unawaited(_guard('music', () => data.rememberSong(item, lesson)));
      }
    }
    if (!_placed.contains('music')) return;
    _musicSoon?.cancel();
    _musicSoon = Timer(
      const Duration(milliseconds: 250),
      () => unawaited(_push(const {'music'})),
    );
  }

  /// After the reader and the player have saved their positions.
  void refreshSoon() {
    if (_disposed) return;
    _settle?.cancel();
    _settle = Timer(settle, () => unawaited(refresh()));
  }

  Future<void> refresh() => _push(const {
    'theme',
    'continue',
    'player',
    'goal',
    'upcoming',
    'recent',
    'music',
    'week',
  });

  void _minute() {
    if (audio?.playing != true) return;
    _ticks++;
    // Time goes on for the player each minute, for the goal every fifth.
    final sections = {
      if (_placed.contains('player')) 'player',
      if (_ticks % 5 == 0)
        for (final kind in const ['goal', 'week'])
          if (_placed.contains(kind)) kind,
    };
    if (sections.isNotEmpty) unawaited(_push(sections));
  }

  void _audioChanged() {
    final player = audio;
    if (player == null || _disposed) return;
    final state = [
      player.current?.id,
      player.playing,
      player.sleepMode,
      player.sleepUntil?.minute,
      player.chapters.length,
      player.bookDuration == null,
    ].join('|');
    if (state == _playerState) return;
    _playerState = state;
    if (_placed.intersection(const {'player', 'continue', 'recent'}).isEmpty) {
      return;
    }
    _playerSoon?.cancel();
    _playerSoon = Timer(
      const Duration(milliseconds: 250),
      () => unawaited(
        _push({
          'player',
          if (!player.playing) ...const {'continue', 'recent'},
        }),
      ),
    );
  }

  Future<void> _push(Set<String> sections) =>
      _work = _work.then((_) => _guard('update', () => _send(sections)));

  Future<void> _send(Set<String> sections) async {
    if (_disposed) return;
    final values = <String, String>{};
    // One section that fails must not leave the others stale.
    Future<void> add(
      String name,
      Future<Map<String, Object?>> Function() load,
    ) async {
      if (!sections.contains(name)) return;
      await _guard(name, () async => values[name] = jsonEncode(await load()));
    }

    if (sections.contains('goal') || sections.contains('week')) {
      await audio?.flushJournal();
    }
    await add('theme', data.theme);
    await add('continue', data.continueItems);
    await add('player', () => data.player(audio));
    await add('goal', data.goal);
    await add('upcoming', data.upcoming);
    await add('recent', data.recent);
    await add('music', () => data.music(media));
    await add('week', data.week);
    if (_disposed || values.isEmpty) return;
    final placed = await homeWidgetChannel.invokeListMethod<String>(
      'update',
      values,
    );
    _placed = {...?placed};
  }

  Future<void> _guard(String what, Future<void> Function() action) async {
    try {
      await action();
    } on MissingPluginException {
      // The Android side goes away with the activity's engine.
    } catch (error, stack) {
      ErrorLog.record(error, stack, context: 'home widget $what');
    }
  }
}
