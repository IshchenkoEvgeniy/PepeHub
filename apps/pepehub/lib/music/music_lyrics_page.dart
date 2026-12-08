import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../diagnostics/user_message.dart';
import '../ui/shelf_components.dart';
import '../video/models.dart';
import '../video/video_controller.dart';
import 'music_lyrics.dart';

/// Lyrics of the song playing now. Synced lyrics follow the song and a tap
/// on a line goes there; the page follows the queue to the next song.
class MusicLyricsPage extends StatefulWidget {
  final VideoPlaybackController player;
  final MusicLyricsStore store;

  /// The online catalog; tests replace it.
  final LrcLibClient Function()? online;
  const MusicLyricsPage({
    super.key,
    required this.player,
    required this.store,
    this.online,
  });

  @override
  State<MusicLyricsPage> createState() => _MusicLyricsPageState();
}

class _MusicLyricsPageState extends State<MusicLyricsPage> {
  VideoLesson? song;
  MusicLyricsText? found;
  bool loading = false, searching = false;
  String? error;
  int _request = 0;
  final _scroll = ScrollController();
  final _keys = <int, GlobalKey>{};
  int _shown = -1;

  @override
  void initState() {
    super.initState();
    widget.player.addListener(_changed);
    _changed();
  }

  @override
  void dispose() {
    widget.player.removeListener(_changed);
    _scroll.dispose();
    super.dispose();
  }

  void _changed() {
    final current = widget.player.current;
    if (current == null || !mounted) return;
    if (current.id != song?.id || current.mediaVersion != song?.mediaVersion) {
      song = current;
      _load(current);
    } else {
      _follow();
      setState(() {});
    }
  }

  Future<void> _load(VideoLesson lesson) async {
    final request = ++_request;
    setState(() {
      loading = true;
      found = null;
      error = null;
      _keys.clear();
      _shown = -1;
    });
    try {
      final result = await findMusicLyrics(
        lesson,
        widget.store,
        embedded: widget.player.engine.readLyrics,
      );
      if (!mounted || request != _request) return;
      setState(() {
        found = result;
        loading = false;
      });
    } catch (e) {
      if (mounted && request == _request) {
        setState(() {
          loading = false;
          error = describeError(e);
        });
      }
    }
  }

  /// Keeps the line being sung in view.
  void _follow() {
    final lyrics = found?.lyrics;
    if (lyrics == null || !lyrics.synced) return;
    final line = lyrics.lineAt(widget.player.positionMs);
    if (line == _shown || line < 0) return;
    _shown = line;
    final target = _keys[line]?.currentContext;
    if (target != null) {
      Scrollable.ensureVisible(
        target,
        alignment: .4,
        duration: const Duration(milliseconds: 250),
      );
    }
  }

  Future<void> _search() async {
    final lesson = song;
    if (lesson == null) return;
    setState(() {
      searching = true;
      error = null;
    });
    final client =
        widget.online?.call() ?? LrcLibClient(musicLyricsHttpClient());
    try {
      final text = await client.find(
        artist: lesson.music?.artist ?? '',
        title: lesson.title,
        album: lesson.music?.album ?? '',
        durationMs: widget.player.state.durationMs > 0
            ? widget.player.state.durationMs
            : lesson.durationMs,
      );
      if (!mounted || song?.id != lesson.id) return;
      if (text == null) {
        setState(() => error = 'В LRCLIB текста этой песни нет.');
        return;
      }
      final value = MusicLyricsText(text, MusicLyricsSource.online);
      await widget.store.save(lesson, value);
      if (mounted) setState(() => found = value);
    } catch (e) {
      if (mounted) setState(() => error = describeError(e));
    } finally {
      if (widget.online == null) client.client.close();
      if (mounted) setState(() => searching = false);
    }
  }

  Future<void> _paste() async {
    final lesson = song;
    if (lesson == null) return;
    final clipboard = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    final text = await showDialog<String>(
      context: context,
      builder: (_) =>
          _LyricsDialog(initial: found?.text ?? clipboard?.text ?? ''),
    );
    if (text == null || text.trim().isEmpty || !mounted) return;
    try {
      final value = MusicLyricsText(text, MusicLyricsSource.manual);
      await widget.store.save(lesson, value);
      if (mounted) setState(() => found = value);
    } catch (e) {
      if (mounted) setState(() => error = describeError(e));
    }
  }

  Future<void> _clear() async {
    final lesson = song;
    if (lesson == null) return;
    await widget.store.clear(lesson);
    if (mounted) await _load(lesson);
  }

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final lesson = song;
    final lyrics = found?.lyrics;
    final current = lyrics?.lineAt(widget.player.positionMs) ?? -1;
    return Scaffold(
      key: const ValueKey('music-lyrics'),
      appBar: AppBar(
        title: Text(
          lesson == null ? 'Текст песни' : lesson.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            key: const ValueKey('music-lyrics-online'),
            tooltip: 'Найти текст в интернете (LRCLIB)',
            onPressed: searching || lesson == null ? null : _search,
            icon: searching
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.travel_explore),
          ),
          PopupMenuButton<String>(
            tooltip: 'Ещё',
            onSelected: (action) => action == 'paste' ? _paste() : _clear(),
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'paste',
                child: Text(
                  found == null ? 'Добавить текст' : 'Изменить текст',
                ),
              ),
              if (found != null)
                const PopupMenuItem(
                  value: 'clear',
                  child: Text('Забыть сохранённый текст'),
                ),
            ],
          ),
        ],
      ),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : lyrics == null || lyrics.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.lyrics_outlined, size: 48, color: palette.muted),
                    const SizedBox(height: 12),
                    const Text(
                      'Текста нет ни в тегах песни, ни в файле .lrc рядом с ней.',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      key: const ValueKey('music-lyrics-search'),
                      onPressed: searching ? null : _search,
                      icon: const Icon(Icons.travel_explore),
                      label: const Text('Найти в интернете'),
                    ),
                    TextButton(
                      onPressed: _paste,
                      child: const Text('Вставить свой текст'),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Поиск идёт в открытом каталоге LRCLIB: туда уходят только '
                      'исполнитель, название, альбом и длительность песни.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: palette.muted, fontSize: 12),
                    ),
                    if (error != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Text(error!, textAlign: TextAlign.center),
                      ),
                  ],
                ),
              ),
            )
          : ListView.builder(
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 160),
              itemCount: lyrics.lines.length + 1,
              itemBuilder: (context, i) {
                if (i == lyrics.lines.length) {
                  return Padding(
                    padding: const EdgeInsets.only(top: 24),
                    child: Text(
                      [
                        found!.source.label,
                        if (lyrics.synced) 'синхронизирован',
                        ?error,
                      ].join(' · '),
                      style: TextStyle(color: palette.muted, fontSize: 12),
                    ),
                  );
                }
                final line = lyrics.lines[i];
                final active = i == current;
                final text = Text(
                  line.text.isEmpty ? '♪' : line.text,
                  style: TextStyle(
                    fontSize: lyrics.synced ? 20 : 17,
                    height: 1.35,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                    color: !lyrics.synced || active
                        ? palette.text
                        : palette.muted,
                  ),
                );
                if (!lyrics.synced) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: text,
                  );
                }
                return InkWell(
                  key: _keys[i] ??= GlobalKey(),
                  borderRadius: BorderRadius.circular(8),
                  onTap: line.timeMs == null
                      ? null
                      : () => widget.player.seek(line.timeMs!),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: text,
                  ),
                );
              },
            ),
    );
  }
}

/// Lyrics typed or pasted by hand.
class _LyricsDialog extends StatefulWidget {
  final String initial;
  const _LyricsDialog({required this.initial});
  @override
  State<_LyricsDialog> createState() => _LyricsDialogState();
}

class _LyricsDialogState extends State<_LyricsDialog> {
  late final input = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Текст песни'),
    content: SizedBox(
      width: 520,
      child: TextField(
        key: const ValueKey('music-lyrics-input'),
        controller: input,
        maxLines: 14,
        minLines: 8,
        decoration: const InputDecoration(
          hintText: 'Вставьте текст. Строки вида [01:23.45] покажутся вместе с песней.',
          border: OutlineInputBorder(),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        key: const ValueKey('music-lyrics-save'),
        onPressed: () => Navigator.pop(context, input.text),
        child: const Text('Сохранить'),
      ),
    ],
  );
}
