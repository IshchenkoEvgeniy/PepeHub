import 'package:flutter/material.dart';

import '../data/repository.dart' show uuid;
import '../diagnostics/user_message.dart';
import '../library/cover_sync.dart';
import '../library/metadata_values.dart';
import '../library/models.dart';
import '../ui/shelf_components.dart';
import 'media_cover_frames.dart';
import 'media_editor_page.dart';
import 'media_library.dart';
import 'media_online.dart';
import 'media_online_page.dart';

/// A series described once: its name, type, creators, genres, original
/// title and cover belong to every season. New: also how many seasons it has
/// and how many are watched. Editing [cycleKey] rewrites all its seasons.
class MediaSeriesEditorPage extends StatefulWidget {
  final MediaLibrary library;
  final String? cycleKey;

  /// Type of a new series: `series` or `anime`.
  final String type;

  /// A new series' name typed elsewhere, and a work already found online:
  /// the editor opens filled with it.
  final String? initialName;
  final MediaOnlineDetails? initialDetails;
  const MediaSeriesEditorPage({
    super.key,
    required this.library,
    this.cycleKey,
    this.type = 'series',
    this.initialName,
    this.initialDetails,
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

  /// The cover the series had when the editor opened: a cover left as it
  /// was does not replace the seasons' own posters.
  late final String? _initialCover = cover;

  /// The cover came from the source, not from the user: each season then
  /// takes its own poster from the source when it has one.
  bool _sourceCover = false;
  bool saving = false;
  String? error;

  /// The work found online: each season takes its own episodes and dates.
  MediaOnlineDetails? found;

  /// Filled fields of the seasons are replaced too, not only empty ones.
  bool replace = false;

  /// Seasons the source knows and the library does not: added unwatched.
  bool addMissing = true;
  bool filling = false;

  bool get creating => widget.cycleKey == null;

  /// Files the seasons were added from: frames for the cover.
  List<MediaLibraryLink> links = const [];

  @override
  void initState() {
    super.initState();
    final key = widget.cycleKey;
    if (key != null) _links(key);
    if (widget.initialName case final initial? when creating) {
      name.text = initial.trim();
    }
    if (widget.initialDetails case final details?) {
      name.text = '';
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _apply(details);
      });
    }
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
      if (hash != null && mounted) {
        setState(() {
          cover = hash;
          _sourceCover = false;
        });
      }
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

  Set<int> get _ownSeasons => {
    if (!creating)
      for (final e in widget.library.cycle(widget.cycleKey!)) ?_season(e.item),
  };

  /// The season of the source a card stands for; a special («2.5») or a
  /// film among the seasons is none of them.
  static int? _season(LibraryItem item) {
    final index = num.tryParse('${item.value('seriesIndex') ?? ''}');
    return index == null || index != index.floor() || item.mediaType == 'movie'
        ? null
        : index.toInt();
  }

  List<MediaOnlineSeason> get _missing => [
    for (final season in found?.seasons ?? const <MediaOnlineSeason>[])
      if (!_ownSeasons.contains(season.number)) season,
  ];

  Future<void> _fillOnline() async {
    final details = await searchMediaOnline(
      context,
      library: widget.library,
      type: type,
      query: name.text.trim().isNotEmpty ? name.text : original.text,
    );
    if (details == null || !mounted) return;
    await _apply(details);
  }

  Future<void> _apply(MediaOnlineDetails details) async {
    final filled = [
      name,
      original,
      creator,
      genre,
    ].any((c) => c.text.trim().isNotEmpty);
    final overwrite = !filled
        ? false
        : await askMediaOnlineReplace(context, details);
    if (overwrite == null || !mounted) return;
    void put(TextEditingController c, Object? value) {
      final text = value is List ? value.join(', ') : '${value ?? ''}';
      if (text.trim().isNotEmpty && (overwrite || c.text.trim().isEmpty)) {
        c.text = text.trim();
      }
    }

    setState(() {
      found = details;
      replace = overwrite;
      if (details.type == 'series' || details.type == 'anime') {
        type = details.type;
      }
      put(name, details.title);
      put(original, details.originalTitle);
      put(creator, details.creators);
      put(genre, details.genres);
      if (creating) {
        if (details.year != null) year.text = '${details.year}';
        final count = details.seasons.length;
        if (count > 0) {
          seasons.text = '$count';
          final done = int.tryParse(watched.text.trim()) ?? 0;
          if (done > count) watched.text = '$count';
        }
      }
      filling = cover == null || overwrite;
      error = null;
    });
    if (filling) {
      try {
        final hash = await downloadMediaOnlinePoster(widget.library, details);
        if (hash != null && mounted) {
          setState(() {
            cover = hash;
            _sourceCover = true;
          });
        }
      } catch (e) {
        if (mounted) {
          setState(() => error = 'Постер не скачался: ${describeError(e)}');
        }
      } finally {
        if (mounted) setState(() => filling = false);
      }
    }
    if (details.malId != null && mounted) {
      await _franchiseSeasons(details, renamed: overwrite || !filled);
    }
  }

  String? progressText;

  /// An anime is a season per entry: its sequels and prequels become the
  /// seasons of this series.
  Future<void> _franchiseSeasons(
    MediaOnlineDetails details, {
    required bool renamed,
  }) async {
    setState(() => filling = true);
    final token = await readMediaTmdbToken(widget.library.local);
    MediaOnlineFranchise? franchise;
    final client = mediaOnlineHttpClient();
    try {
      franchise = await MediaOnlineCatalog(
        client,
        tmdbToken: token,
      ).franchise(details);
    } catch (_) {
      // The series keeps the one season it was found with.
    } finally {
      client.close();
      if (mounted) setState(() => filling = false);
    }
    if (franchise == null || !mounted) return;
    final chosen = await chooseMediaOnlineFranchise(
      context,
      franchise,
      known: const {},
      seasons: true,
    );
    if (chosen == null || chosen.length < 2 || !mounted) return;
    setState(() {
      filling = true;
      progressText = 'Загружаю сезоны…';
    });
    try {
      final seasons = await mediaFranchiseSeasons(
        chosen,
        tmdbToken: token,
        progress: (done) {
          if (mounted) {
            setState(
              () => progressText = 'Загружаю сезоны: $done из ${chosen.length}',
            );
          }
        },
      );
      if (!mounted) return;
      setState(() {
        found = details.withSeasons(seasons);
        if (renamed) name.text = franchise!.name;
        if (creating) {
          this.seasons.text = '${seasons.length}';
          year.text = '${seasons.first.year ?? details.year ?? ''}';
          final done = int.tryParse(watched.text.trim()) ?? 0;
          if (done > seasons.length) watched.text = '${seasons.length}';
        }
      });
    } catch (e) {
      if (mounted) setState(() => error = describeError(e));
    } finally {
      if (mounted) {
        setState(() {
          filling = false;
          progressText = null;
        });
      }
    }
  }

  /// What season [number] takes from [found]: its own episodes, count,
  /// year and description; [current] keeps what the user wrote unless
  /// [replace].
  Map<String, dynamic> _seasonValues(int number, [Map? current]) {
    final details = found;
    if (details == null || details.season(number) == null) return const {};
    final fresh = details.cardValues(season: number)
      ..remove('author')
      ..remove('genre')
      ..remove('originalTitle');
    bool empty(Object? value) =>
        value == null ||
        (value is List ? value.isEmpty : '$value'.trim().isEmpty);
    final before = current?['pepehub_online'], after = fresh['pepehub_online'];
    final other =
        before is Map &&
        after is Map &&
        (before['source'] != after['source'] || before['id'] != after['id']);
    return {
      // What only another source told does not stay under the new one.
      if (current != null && (replace || other))
        for (final key in mediaOnlineOnlyKeys)
          if (current[key] != null && !fresh.containsKey(key)) key: null,
      for (final e in fresh.entries)
        if (current == null ||
            replace ||
            mediaOnlineOnlyKeys.contains(e.key) ||
            empty(current[e.key]))
          e.key: e.value,
    };
  }

  /// Posters of the seasons [numbers] that have their own in the work
  /// found online, by season number. Only when the series' cover came from
  /// the source too: a cover the user chose stays on every season. A
  /// poster that fails leaves its season the series' cover.
  Future<Map<int, String>> _seasonPosters(Iterable<int> numbers) async {
    final details = found;
    if (details == null || !(_sourceCover || cover == null)) return const {};
    final wanted = [
      for (final n in {...numbers})
        if (details.season(n)?.posterUrl case final url?
            when url != details.posterUrl)
          n,
    ];
    if (wanted.isEmpty) return const {};
    final result = <int, String>{};
    final client = mediaOnlineHttpClient();
    try {
      // A few at a time: a long series has a few dozen seasons.
      for (var start = 0; start < wanted.length; start += 4) {
        if (mounted) {
          setState(
            () => progressText =
                'Постеры сезонов: ${start + 1} из ${wanted.length}',
          );
        }
        await Future.wait([
          for (final n in wanted.skip(start).take(4))
            downloadMediaOnlinePoster(
                  widget.library,
                  details,
                  season: n,
                  client: client,
                )
                .then((hash) {
                  if (hash != null) result[n] = hash;
                })
                .catchError((Object _) {}),
        ]);
      }
    } finally {
      client.close();
      if (mounted) setState(() => progressText = null);
    }
    return result;
  }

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
    // Parts of a cycle may differ (each film has its director): only what
    // was changed here is written into all of them.
    bool changed(String key, Object value) =>
        creating ||
        (value is List
            ? value.join(', ') != metadataStrings(shared[key]).join(', ')
            : value != '${shared[key] ?? ''}'.trim());
    final values = <String, dynamic>{
      'series': title,
      if (changed('originalTitle', original.text.trim()))
        'originalTitle': original.text.trim(),
      if (changed('author', _list(creator))) 'author': _list(creator),
      if (changed('genre', _list(genre))) 'genre': _list(genre),
      if (creating || cover != _initialCover)
        'cover': cover == null ? null : 'pepehub-cover:$cover',
      if (found != null) ...{
        'cast': ?found!.sharedValues()['cast'],
        'country': ?found!.sharedValues()['country'],
      },
    };
    setState(() {
      saving = true;
      error = null;
    });
    try {
      if (creating) {
        final id = uuid.v4();
        final known = found?.seasons ?? const <MediaOnlineSeason>[];
        // The source's season numbers when they match the count; otherwise
        // the seasons are simply numbered.
        final numbers = known.length == count
            ? [for (final s in known) s.number]
            : [for (var n = 1; n <= count; n++) n];
        final posters = await _seasonPosters(numbers);
        await widget.library.saveAll([
          for (final (i, season) in numbers.indexed)
            mediaLibraryItem(type, {
              ...mediaDraftValues(
                type,
                status: i < done ? 'finished' : mediaUnwatchedStatus,
              ),
              if (first != null) 'year': first + i,
              ..._seasonValues(season),
              ...values,
              'title': switch (found?.season(season)) {
                final MediaOnlineSeason s => mediaOnlineSeasonTitle(type, s),
                null => mediaPartLabel(type, season),
              },
              'seriesIndex': season,
              'pepehub_series_id': id,
              if (posters[season] case final poster?)
                'cover': 'pepehub-cover:$poster',
              // A watched season has all its episodes watched.
              if (i < done) 'progress': ?_seasonValues(season)['total'],
            }),
        ]);
      } else {
        final parts = widget.library.cycle(widget.cycleKey!);
        final missing = addMissing ? _missing : const <MediaOnlineSeason>[];
        final seriesId =
            parts.first.item.values['pepehub_series_id'] as String? ??
            uuid.v4();
        await widget.library.updateCycle(
          widget.cycleKey!,
          type: type,
          values: {...values, 'pepehub_series_id': seriesId},
        );
        if (found != null) {
          final posters = await _seasonPosters([
            for (final e in parts) ?_season(e.item),
            for (final season in missing) season.number,
          ]);
          await widget.library.updateParts(
            {
              for (final e in parts)
                if (_season(e.item) case final index?)
                  if ({
                        ..._seasonValues(index, e.item.values),
                        if (posters[index] case final poster?)
                          'cover': 'pepehub-cover:$poster',
                      }
                      case final own when own.isNotEmpty)
                    e.item.id: own,
            },
            added: [
              for (final season in missing)
                mediaLibraryItem(type, {
                  ...mediaDraftValues(type, status: mediaUnwatchedStatus),
                  ..._seasonValues(season.number),
                  'originalTitle': original.text.trim(),
                  'author': _list(creator),
                  'genre': _list(genre),
                  if (cover != null) 'cover': 'pepehub-cover:$cover',
                  'pepehub_franchise': ?shared['pepehub_franchise'],
                  ...values,
                  'title': mediaOnlineSeasonTitle(type, season),
                  'seriesIndex': season.number,
                  'pepehub_series_id': seriesId,
                  if (posters[season.number] case final poster?)
                    'cover': 'pepehub-cover:$poster',
                }),
            ],
          );
        }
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

  Future<void> _webCover() async {
    final hash = await findMediaCover(context, widget.library, name.text);
    if (hash == null || !mounted) return;
    setState(() {
      cover = hash;
      _sourceCover = false;
    });
  }

  Future<void> _chooseCover() async {
    try {
      final chosen = await widget.library.covers?.choose();
      if (chosen != null && mounted) {
        setState(() {
          cover = CoverSync.referenceHash(chosen);
          _sourceCover = false;
        });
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
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 12,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      OutlinedButton.icon(
                        key: const ValueKey('media-series-online'),
                        onPressed: saving || filling ? null : _fillOnline,
                        icon: filling
                            ? const SizedBox.square(
                                dimension: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.travel_explore),
                        label: const Text('Найти в интернете'),
                      ),
                      if (progressText != null)
                        Text(progressText!)
                      else if (found case final details?)
                        Text(
                          'Данные: ${details.sourceLabel} · '
                          'сезонов: ${details.seasons.length}',
                          style: TextStyle(color: palette.muted),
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
                        onWeb: saving ? null : _webCover,
                        onFrame: widget.library.videoFiles == null || saving
                            ? null
                            : _frameCover,
                        onClear: saving
                            ? null
                            : () => setState(() {
                                cover = null;
                                _sourceCover = false;
                              }),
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
                  ] else ...[
                    if (found != null && _missing.isNotEmpty)
                      CheckboxListTile(
                        key: const ValueKey('media-series-add-missing'),
                        contentPadding: EdgeInsets.zero,
                        value: addMissing,
                        onChanged: saving
                            ? null
                            : (value) =>
                                  setState(() => addMissing = value ?? false),
                        title: Text(
                          'Добавить недостающие сезоны: '
                          '${_missing.map((s) => s.number).join(', ')}',
                        ),
                        subtitle: const Text('Со статусом «Не просмотрено»'),
                      ),
                    Text(
                      found == null
                          ? 'Изменения войдут во все сезоны сериала. Оценки, '
                                'даты и впечатления сезонов не меняются.'
                          : 'Каждый сезон получит свои серии с датами выхода. '
                                'Оценки, даты просмотра и впечатления сезонов '
                                'не меняются.',
                      style: TextStyle(color: palette.muted, fontSize: 12),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
