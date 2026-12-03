import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../diagnostics/user_message.dart';
import '../library/library_features.dart';
import '../ui/shelf_components.dart';
import 'media_library.dart';
import 'models.dart';
import 'video_import.dart' show videoFilesChannel;
import 'video_repository.dart';
import 'video_seek_previews.dart';
import 'video_thumbnails.dart';
import 'video_tools.dart';

/// Decodes a large frame of a video at a given moment. Replaceable in tests.
abstract interface class MediaFrameDecoder {
  Future<Uint8List?> frame(VideoLesson lesson, int positionMs);
  Future<void> close();
}

/// Android's frame retriever or the desktop player, 960 px wide: enough for
/// a 2:3 poster cut out of a 16:9 frame.
class PlatformMediaFrameDecoder implements MediaFrameDecoder {
  static const width = 960;
  NativeVideoPreviewDecoder? _native;

  @override
  Future<Uint8List?> frame(VideoLesson lesson, int positionMs) async {
    if (Platform.isAndroid) {
      return videoFilesChannel.invokeMethod<Uint8List>('thumbnail', {
        'uri': lesson.source,
        'size': width,
        'positionMs': positionMs,
      });
    }
    if (!Platform.isWindows && !Platform.isLinux && !Platform.isMacOS) {
      return null;
    }
    return (_native ??= NativeVideoPreviewDecoder(
      width: width,
    )).read(lesson, positionMs);
  }

  @override
  Future<void> close() async {
    final native = _native;
    _native = null;
    await native?.close();
  }
}

/// Video files of the «Файлы» tab, seen from the media library: where a
/// card's frames come from.
class MediaVideoFiles {
  final VideoRepository repository;
  final MediaFrameDecoder Function() decoder;
  MediaVideoFiles(this.repository, {MediaFrameDecoder Function()? decoder})
    : decoder = decoder ?? PlatformMediaFrameDecoder.new;

  /// Folders and videos of the tab.
  Future<List<VideoItem>> items() => repository.items();

  /// Local video files of [itemId], only those of [season] when given.
  Future<List<VideoLesson>> lessons(String itemId, {String? season}) async => [
    for (final lesson in await repository.lessons(
      itemId: itemId,
      hideMissing: true,
    ))
      if (VideoThumbnails.supports(lesson) &&
          (season == null || lesson.module == season))
        lesson,
  ];
}

/// One frame to decode: a file and a moment of it.
typedef MediaFrameSpot = ({VideoLesson lesson, int positionMs});

/// [count] moments spread over [lessons] as if they were one timeline, past
/// the first and last few percent of every file (intros and credits).
/// [round] shifts them, so «Другие кадры» shows new moments.
List<MediaFrameSpot> mediaFrameSpots(
  List<VideoLesson> lessons, {
  int count = 12,
  int round = 0,
}) {
  if (lessons.isEmpty || count <= 0) return const [];
  // The golden ratio never repeats a shift.
  final offset = (round * 0.6180339887) % 1;
  final files = lessons.length;
  return [
    for (var k = 0; k < count; k++)
      () {
        final t = (k + offset) / count * files;
        final index = math.min(t.floor(), files - 1);
        final fraction = 0.06 + 0.88 * (t - t.floor());
        final lesson = lessons[index];
        final duration = lesson.durationMs;
        return (
          lesson: lesson,
          positionMs: duration != null && duration > 0
              ? (duration * fraction).round()
              : (fraction * 600000).round(),
        );
      }(),
  ];
}

/// The 2:3 poster part of [frame]: [shift] 0 takes its left edge, 1 its
/// right edge. A frame narrower than a poster keeps its middle.
Future<Uint8List> mediaPosterCrop(Uint8List frame, double shift) async {
  final codec = await ui.instantiateImageCodec(frame);
  final ui.Image image;
  try {
    image = (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
  try {
    final w = image.width.toDouble(), h = image.height.toDouble();
    final Rect source;
    if (w * 3 > h * 2) {
      final width = (h * 2 / 3).roundToDouble();
      source = Rect.fromLTWH(
        ((w - width) * shift.clamp(0.0, 1.0)).roundToDouble(),
        0,
        width,
        h,
      );
    } else {
      final height = (w * 3 / 2).roundToDouble();
      source = Rect.fromLTWH(0, ((h - height) / 2).roundToDouble(), w, height);
    }
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawImageRect(
      image,
      source,
      Rect.fromLTWH(0, 0, source.width, source.height),
      Paint()..filterQuality = FilterQuality.high,
    );
    final picture = recorder.endRecording();
    final cropped = await picture.toImage(
      source.width.round(),
      source.height.round(),
    );
    picture.dispose();
    try {
      final data = await cropped.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) throw StateError('Кадр не прочитан');
      return data.buffer.asUint8List();
    } finally {
      cropped.dispose();
    }
  } finally {
    image.dispose();
  }
}

/// A cover from a frame of the card's videos, saved to the library's
/// covers. Returns the cover's hash, or null when nothing was chosen.
Future<String?> chooseMediaFrameCover(
  BuildContext context,
  MediaLibrary library, {
  List<MediaLibraryLink> links = const [],
  String title = '',
}) async {
  final files = library.videoFiles, store = library.covers;
  if (files == null || store == null) return null;
  return Navigator.push<String>(
    context,
    MaterialPageRoute(
      builder: (_) => MediaFramePickerPage(
        files: files,
        links: links,
        title: title,
        save: store.upload,
      ),
    ),
  );
}

/// Frames of a card's video files to make its cover from: the files it was
/// added from, a folder of the same name, or a folder the user picks.
/// Closes with what [save] returned for the chosen 2:3 poster.
class MediaFramePickerPage extends StatefulWidget {
  final MediaVideoFiles files;
  final List<MediaLibraryLink> links;

  /// Name of the work, to find its folder when the card has no link.
  final String title;
  final Future<String> Function(Uint8List poster) save;
  const MediaFramePickerPage({
    super.key,
    required this.files,
    required this.save,
    this.links = const [],
    this.title = '',
  });
  @override
  State<MediaFramePickerPage> createState() => _MediaFramePickerPageState();
}

class _Frame {
  final MediaFrameSpot spot;
  Uint8List? bytes;
  bool done = false;
  _Frame(this.spot);
}

class _MediaFramePickerPageState extends State<MediaFramePickerPage> {
  late final MediaFrameDecoder decoder = widget.files.decoder();
  List<VideoItem> items = const [];
  VideoItem? source;
  List<VideoLesson> lessons = const [];
  List<_Frame> frames = const [];
  int round = 0, _generation = 0;
  int? chosen;
  double shift = .5;
  bool loading = true, saving = false;
  String? error;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _generation++;
    decoder.close();
    super.dispose();
  }

  Future<void> _start() async {
    try {
      items = await widget.files.items();
      final byId = {for (final item in items) item.id: item};
      // Seasons of one series may be linked to several folders: the first
      // one present gives the frames, with every linked season of it.
      for (final link in widget.links) {
        final item = byId[link.itemId];
        if (item == null) continue;
        final seasons = widget.links.where((l) => l.itemId == item.id).toList();
        final whole = seasons.any((l) => l.season == null);
        final result = <VideoLesson>[];
        if (whole) {
          result.addAll(await widget.files.lessons(item.id));
        } else {
          for (final l in seasons) {
            result.addAll(
              await widget.files.lessons(item.id, season: l.season),
            );
          }
        }
        if (result.isNotEmpty) {
          return _use(item, result);
        }
      }
      final named = _sameName();
      if (named != null) {
        return _use(named, await widget.files.lessons(named.id));
      }
      if (mounted) setState(() => loading = false);
    } catch (e) {
      if (mounted) {
        setState(() {
          loading = false;
          error = describeError(e);
        });
      }
    }
  }

  /// A folder named like the work: «Тьма» finds «Тьма. Сезон 2».
  VideoItem? _sameName() {
    final name = seriesTextKey(widget.title);
    if (name.isEmpty) return null;
    VideoItem? best;
    for (final item in items) {
      final key = seriesTextKey(item.title);
      if (key.isEmpty) continue;
      if (key == name) return item;
      if ((key.contains(name) || name.contains(key)) &&
          (best == null || key.length < seriesTextKey(best.title).length)) {
        best = item;
      }
    }
    return best;
  }

  void _use(VideoItem item, List<VideoLesson> files) {
    if (!mounted) return;
    setState(() {
      source = item;
      lessons = files;
      loading = false;
      round = 0;
    });
    _decode();
  }

  Future<void> _decode() async {
    final generation = ++_generation;
    final next = [
      for (final spot in mediaFrameSpots(lessons, round: round)) _Frame(spot),
    ];
    setState(() {
      frames = next;
      chosen = null;
      shift = .5;
    });
    for (final frame in next) {
      Uint8List? bytes;
      try {
        bytes = await decoder
            .frame(frame.spot.lesson, frame.spot.positionMs)
            .timeout(const Duration(seconds: 20));
      } catch (_) {
        bytes = null;
      }
      if (!mounted || generation != _generation) return;
      setState(() {
        frame.bytes = bytes == null || bytes.isEmpty ? null : bytes;
        frame.done = true;
      });
    }
  }

  Future<void> _pickSource() async {
    final picked = await showDialog<VideoItem>(
      context: context,
      builder: (_) => _SourcePicker(items: items, current: source),
    );
    if (picked == null || !mounted) return;
    setState(() => loading = true);
    try {
      _use(picked, await widget.files.lessons(picked.id));
    } catch (e) {
      if (mounted) {
        setState(() {
          loading = false;
          error = describeError(e);
        });
      }
    }
  }

  Future<void> _done() async {
    final bytes = frames[chosen!].bytes;
    if (bytes == null) return;
    setState(() => saving = true);
    try {
      final saved = await widget.save(await mediaPosterCrop(bytes, shift));
      if (mounted) Navigator.pop(context, saved);
    } catch (e) {
      if (mounted) {
        setState(() {
          saving = false;
          error = describeError(e);
        });
      }
    }
  }

  String _label(MediaFrameSpot spot) {
    final time = videoTimestamp(spot.positionMs);
    if (lessons.length < 2) return time;
    return '${lessons.indexOf(spot.lesson) + 1} · $time';
  }

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final picked = chosen == null ? null : frames[chosen!].bytes;
    Widget body;
    if (loading) {
      body = const Center(child: CircularProgressIndicator());
    } else if (source == null || lessons.isEmpty) {
      body = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.video_file_outlined, size: 48, color: palette.accent),
              const SizedBox(height: 12),
              Text(
                source == null
                    ? 'Не нашлось видео этой карточки'
                    : 'В «${source!.title}» нет видео на этом устройстве',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Text(
                'Выберите папку или видео во вкладке «Файлы», из которого '
                'взять кадр.',
                textAlign: TextAlign.center,
                style: TextStyle(color: palette.muted),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                key: const ValueKey('media-frame-source-empty'),
                onPressed: items.isEmpty ? null : _pickSource,
                icon: const Icon(Icons.folder_open_outlined),
                label: const Text('Выбрать видео…'),
              ),
            ],
          ),
        ),
      );
    } else {
      body = GridView.builder(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 240,
          childAspectRatio: 16 / 9,
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
        ),
        itemCount: frames.length,
        itemBuilder: (context, i) {
          final frame = frames[i];
          final selected = chosen == i;
          return Material(
            color: palette.accent.withValues(alpha: .1),
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: selected
                  ? BorderSide(color: palette.accent, width: 3)
                  : BorderSide.none,
            ),
            child: InkWell(
              key: ValueKey('media-frame:$i'),
              onTap: frame.bytes == null || saving
                  ? null
                  : () => setState(() {
                      chosen = i;
                      shift = .5;
                    }),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (frame.bytes != null)
                    Image.memory(
                      frame.bytes!,
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                      cacheWidth: 480,
                      errorBuilder: (_, _, _) => Icon(
                        Icons.broken_image_outlined,
                        color: palette.muted,
                      ),
                    )
                  else
                    Center(
                      child: frame.done
                          ? Icon(
                              Icons.broken_image_outlined,
                              color: palette.muted,
                            )
                          : const SizedBox.square(
                              dimension: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                    ),
                  Positioned(
                    right: 4,
                    bottom: 4,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: .7),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 1,
                        ),
                        child: Text(
                          _label(frame.spot),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('Кадр для обложки'),
        actions: [
          if (source != null && lessons.isNotEmpty)
            IconButton(
              key: const ValueKey('media-frame-more'),
              tooltip: 'Другие кадры',
              onPressed: saving
                  ? null
                  : () {
                      round++;
                      _decode();
                    },
              icon: const Icon(Icons.refresh),
            ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        children: [
          if (source != null)
            ListTile(
              key: const ValueKey('media-frame-source'),
              leading: const Icon(Icons.video_library_outlined),
              title: Text(
                source!.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                lessons.length == 1
                    ? 'Кадры из этого видео'
                    : 'Кадры из ${lessons.length} видео',
              ),
              trailing: TextButton(
                onPressed: saving || items.isEmpty ? null : _pickSource,
                child: const Text('Другое видео…'),
              ),
            ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          Expanded(child: body),
          if (picked != null)
            Material(
              color: palette.panel,
              elevation: 3,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: SizedBox(
                          width: 72,
                          height: 108,
                          child: Image.memory(
                            picked,
                            key: const ValueKey('media-frame-preview'),
                            fit: BoxFit.cover,
                            alignment: Alignment(shift * 2 - 1, 0),
                            gaplessPlayback: true,
                            errorBuilder: (_, _, _) => const SizedBox(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('Какая часть кадра попадёт на обложку'),
                            Slider(
                              key: const ValueKey('media-frame-shift'),
                              value: shift,
                              onChanged: saving
                                  ? null
                                  : (value) => setState(() => shift = value),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        key: const ValueKey('media-frame-done'),
                        onPressed: saving ? null : _done,
                        child: const Text('Готово'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Folders and videos of the «Файлы» tab, searchable.
class _SourcePicker extends StatefulWidget {
  final List<VideoItem> items;
  final VideoItem? current;
  const _SourcePicker({required this.items, this.current});
  @override
  State<_SourcePicker> createState() => _SourcePickerState();
}

class _SourcePickerState extends State<_SourcePicker> {
  String query = '';
  @override
  Widget build(BuildContext context) {
    final needle = query.toLowerCase();
    final shown = [
      for (final item in widget.items)
        if (needle.isEmpty || item.title.toLowerCase().contains(needle)) item,
    ];
    return AlertDialog(
      title: const Text('Откуда взять кадр'),
      contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      content: SizedBox(
        width: 440,
        height: 420,
        child: Column(
          children: [
            TextField(
              autofocus: true,
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Название папки или видео',
              ),
              onChanged: (value) => setState(() => query = value.trim()),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: shown.isEmpty
                  ? const Center(child: Text('Ничего не найдено'))
                  : ListView.builder(
                      itemCount: shown.length,
                      itemBuilder: (context, i) => ListTile(
                        key: ValueKey('media-frame-item:${shown[i].id}'),
                        leading: Icon(
                          shown[i].kind == VideoItemKind.video
                              ? Icons.movie_outlined
                              : Icons.folder_outlined,
                        ),
                        title: Text(
                          shown[i].title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        selected: widget.current?.id == shown[i].id,
                        onTap: () => Navigator.pop(context, shown[i]),
                      ),
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
      ],
    );
  }
}
