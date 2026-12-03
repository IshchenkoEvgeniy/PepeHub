import 'package:flutter/material.dart';

import '../data/repository.dart' show uuid;
import '../diagnostics/user_message.dart';
import '../library/cover_sync.dart';
import '../library/metadata_values.dart';
import '../ui/shelf_components.dart';
import 'media_cover_frames.dart';
import 'media_editor_page.dart';
import 'media_library.dart';

/// A series described once: its name, type, creators, genres, original
/// title and cover belong to every season. New: also how many seasons it has
/// and how many are watched. Editing [cycleKey] rewrites all its seasons.
class MediaSeriesEditorPage extends StatefulWidget {
  final MediaLibrary library;
  final String? cycleKey;

  /// Type of a new series: `series` or `anime`.
  final String type;
  const MediaSeriesEditorPage({
    super.key,
    required this.library,
    this.cycleKey,
    this.type = 'series',
  });
  @override
  State<MediaSeriesEditorPage> createState() => _MediaSeriesEditorPageState();
}

class _MediaSeriesEditorPageState extends State<MediaSeriesEditorPage> {
  late final Map<String, dynamic> shared = widget.cycleKey == null
      ? const {}
      : widget.library.cycleDefaults(widget.cycleKey!);
  late String type = widget.cycleKey == null
      ? widget.type
      : widget.library.cycleByKey(widget.cycleKey!)?.type ?? widget.type;
  late final name = TextEditingController(text: '${shared['series'] ?? ''}');
  late final original = TextEditingController(
    text: '${shared['originalTitle'] ?? ''}',
  );
  late final creator = TextEditingController(
    text: metadataStrings(shared['author']).join(', '),
  );
  late final genre = TextEditingController(
    text: metadataStrings(shared['genre']).join(', '),
  );
  final seasons = TextEditingController(text: '1');
  final watched = TextEditingController(text: '1');
  final year = TextEditingController();
  late String? cover = CoverSync.referenceHash('${shared['cover'] ?? ''}');
  bool saving = false;
  String? error;

  bool get creating => widget.cycleKey == null;

  /// Files the seasons were added from: frames for the cover.
  List<MediaLibraryLink> links = const [];

  @override
  void initState() {
    super.initState();
    final key = widget.cycleKey;
    if (key != null) _links(key);
  }

  Future<void> _links(String key) async {
    final found = <MediaLibraryLink>[];
    for (final entry in widget.library.cycle(key)) {
      final link = await widget.library.link(entry.item.id);
      if (link != null) found.add(link);
    }
    if (mounted) setState(() => links = found);
  }

  Future<void> _frameCover() async {
    try {
      final hash = await chooseMediaFrameCover(
        context,
        widget.library,
        links: links,
        title: name.text,
      );
      if (hash != null && mounted) setState(() => cover = hash);
    } catch (e) {
      if (mounted) setState(() => error = describeError(e));
    }
  }

  @override
  void dispose() {
    for (final c in [name, original, creator, genre, seasons, watched, year]) {
      c.dispose();
    }
    super.dispose();
  }

  List<String> _list(TextEditingController c) => [
    for (final part in c.text.split(','))
      if (part.trim().isNotEmpty) part.trim(),
  ];

  Future<void> _save() async {
    final title = name.text.trim();
    if (title.isEmpty) {
      setState(() => error = 'Введите название сериала');
      return;
    }
    final count = int.tryParse(seasons.text.trim()) ?? 0;
    final done = int.tryParse(watched.text.trim()) ?? 0;
    final first = int.tryParse(year.text.trim());
    if (creating && (count < 1 || count > 100)) {
      setState(() => error = 'Сезонов: от 1 до 100');
      return;
    }
    if (creating && (done < 0 || done > count)) {
      setState(() => error = 'Просмотрено не больше, чем сезонов');
      return;
    }
    final values = <String, dynamic>{
      'series': title,
      'originalTitle': original.text.trim(),
      'author': _list(creator),
      'genre': _list(genre),
      'cover': cover == null ? null : 'pepehub-cover:$cover',
    };
    setState(() {
      saving = true;
      error = null;
    });
    try {
      if (creating) {
        final id = uuid.v4();
        await widget.library.saveAll([
          for (var season = 1; season <= count; season++)
            mediaLibraryItem(type, {
              ...mediaDraftValues(
                type,
                status: season <= done ? 'finished' : mediaUnwatchedStatus,
              ),
              ...values,
              'title': mediaPartLabel(type, season),
              'seriesIndex': season,
              'pepehub_series_id': id,
              if (first != null) 'year': first + season - 1,
            }),
        ]);
      } else {
        await widget.library.updateCycle(
          widget.cycleKey!,
          type: type,
          values: values,
        );
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          saving = false;
          error = describeError(e);
        });
      }
    }
  }

  Future<void> _chooseCover() async {
    try {
      final chosen = await widget.library.covers?.choose();
      if (chosen != null && mounted) {
        setState(() => cover = CoverSync.referenceHash(chosen));
      }
    } catch (e) {
      if (mounted) setState(() => error = describeError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    Widget field(
      TextEditingController c,
      String label, {
      String? hint,
      bool number = false,
      Key? key,
    }) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
        key: key,
        controller: c,
        enabled: !saving,
        keyboardType: number ? TextInputType.number : null,
        decoration: InputDecoration(labelText: label, hintText: hint),
      ),
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(creating ? 'Новый сериал' : 'Изменить сериал'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilledButton(
              key: const ValueKey('media-series-save'),
              onPressed: saving ? null : _save,
              child: const Text('Сохранить'),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(
                        error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final kind in ['series', 'anime'])
                        ChoiceChip(
                          label: Text(mediaLibraryTypes[kind]!),
                          selected: type == kind,
                          onSelected: saving
                              ? null
                              : (_) => setState(() => type = kind),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      MediaCoverBox(
                        path: cover == null
                            ? null
                            : widget.library.covers?.path(cover!),
                        type: type,
                        onChoose: saving ? null : _chooseCover,
                        onFrame: widget.library.videoFiles == null || saving
                            ? null
                            : _frameCover,
                        onClear: saving
                            ? null
                            : () => setState(() => cover = null),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          children: [
                            field(
                              name,
                              'Название сериала',
                              key: const ValueKey('media-series-title'),
                            ),
                            field(original, 'Оригинальное название'),
                            if (creating)
                              field(year, 'Год первого сезона', number: true),
                          ],
                        ),
                      ),
                    ],
                  ),
                  field(
                    creator,
                    mediaCreatorLabel(type),
                    hint: 'Через запятую',
                  ),
                  field(genre, 'Жанры', hint: 'Через запятую'),
                  if (creating) ...[
                    Row(
                      children: [
                        Expanded(
                          child: field(
                            seasons,
                            'Сезонов',
                            number: true,
                            key: const ValueKey('media-series-count'),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: field(
                            watched,
                            'Из них просмотрено',
                            number: true,
                            key: const ValueKey('media-series-watched'),
                          ),
                        ),
                      ],
                    ),
                    Text(
                      'Каждый сезон станет карточкой этого сериала со своей '
                      'оценкой и датами. Сезоны из файлов «Медиа» добавятся к '
                      'нему сами: данные сериала заполнятся автоматически.',
                      style: TextStyle(color: palette.muted, fontSize: 12),
                    ),
                  ] else
                    Text(
                      'Изменения войдут во все сезоны сериала. Оценки, даты и '
                      'впечатления сезонов не меняются.',
                      style: TextStyle(color: palette.muted, fontSize: 12),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
