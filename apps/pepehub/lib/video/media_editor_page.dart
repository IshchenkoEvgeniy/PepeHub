import 'dart:io';

import 'package:flutter/material.dart';

import '../data/repository.dart' show uuid;
import '../diagnostics/user_message.dart';
import '../library/cover_sync.dart';
import '../library/library_features.dart';
import '../library/metadata_values.dart';
import '../library/models.dart';
import '../library/personal_library.dart';
import '../ui/library_cover_search.dart';
import '../ui/shelf_components.dart';
import 'media_cover_frames.dart';
import 'media_library.dart';
import 'media_online.dart';
import 'media_online_page.dart';
import 'media_score_picker.dart';
import 'media_series_editor_page.dart';

/// Adds or edits one card of the media library: a film, a season, an anime
/// or a course. Returns the saved card.
class MediaEditorPage extends StatefulWidget {
  final MediaLibrary library;
  final LibraryItem item;

  /// A card not saved yet (a new one or a proposal from files).
  final bool isNew;

  /// Files a proposal comes from; a saved card finds its own.
  final MediaLibraryLink? link;
  const MediaEditorPage({
    super.key,
    required this.library,
    required this.item,
    this.isNew = false,
    this.link,
  });
  @override
  State<MediaEditorPage> createState() => _MediaEditorPageState();
}

class _MediaEditorPageState extends State<MediaEditorPage> {
  late String type = widget.item.mediaType;
  late String status = mediaStatus(widget.item);
  late num? rating = libraryRating(widget.item);
  late String? cover = CoverSync.referenceHash(
    '${widget.item.value('cover') ?? ''}',
  );
  late final title = _text(widget.item.value('title'));
  late final original = _text(widget.item.values['originalTitle']);
  late final year = _text(widget.item.values['year']);
  late final creator = _text(
    metadataStrings(widget.item.value('author')).join(', '),
  );
  late final genre = _text(
    metadataStrings(widget.item.value('genre')).join(', '),
  );
  late final cycle = _text(widget.item.value('series'));
  late final part = _text(widget.item.value('seriesIndex'));
  late final total = _text(widget.item.value('total'));
  late final progress = _text(widget.item.value('progress'));
  late final rewatches = _text(
    libraryRereads(widget.item) == 0 ? '' : libraryRereads(widget.item),
  );
  late final notes = _text(widget.item.value('notes'));
  late final description = _text(widget.item.values['description']);

  /// What only the online search fills: cast, country, episodes, the
  /// release date and the source. Kept as the card has them otherwise.
  late Map<String, dynamic> online = {
    for (final key in mediaOnlineOnlyKeys)
      if (widget.item.values[key] != null) key: widget.item.values[key],
  };
  bool filling = false;

  /// Other parts of the franchise to add with this card, by cycle index.
  List<(MediaOnlinePart, int)> _franchiseParts = const [];
  String? _franchiseName, _tmdbToken, progressText;

  /// The text of the cycle field: [Autocomplete] keeps its own copy, so a
  /// name set from code must be written there too to be seen.
  TextEditingController? _cycleField;

  void _setCycle(String value) {
    cycle.text = value;
    final field = _cycleField;
    if (field != null && field.text != value) {
      field.value = TextEditingValue(
        text: value,
        selection: TextSelection.collapsed(offset: value.length),
      );
    }
  }

  late String start = '${widget.item.value('startDate') ?? ''}'.trim();
  late String end = '${widget.item.value('endDate') ?? ''}'.trim();
  bool saving = false;
  String? error;
  late MediaLibraryLink? _link = widget.link;

  /// The saved card as it was when the editor opened. [MediaEditorPage.item]
  /// may already differ from it: «Просмотрено» opens it with a new outcome.
  LibraryItem? _base;

  @override
  void initState() {
    super.initState();
    _base = widget.library.byId(widget.item.id)?.item;
    if (_link == null && !widget.isNew) {
      widget.library.link(widget.item.id).then((link) {
        if (mounted && link != null) setState(() => _link = link);
      });
    }
  }

  static TextEditingController _text(Object? value) =>
      TextEditingController(text: value == null ? '' : '$value');

  @override
  void dispose() {
    for (final controller in [
      title,
      original,
      year,
      creator,
      genre,
      cycle,
      part,
      total,
      progress,
      rewatches,
      notes,
      description,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  List<String> _list(TextEditingController controller) => [
    for (final part in controller.text.split(','))
      if (part.trim().isNotEmpty) part.trim(),
  ];

  /// Cycles already in the library, for the cycle field.
  List<String> get _cycles {
    final names = <String>{};
    for (final entry in widget.library.entries) {
      final name = '${entry.item.value('series') ?? ''}'.trim();
      if (name.isNotEmpty && !isLibraryDeleted(entry.item)) names.add(name);
    }
    return names.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  }

  /// The cycle's ID: kept while its name stays, shared with an existing
  /// cycle of the same name, new otherwise.
  String? _cycleId(String name) {
    if (name.isEmpty) return null;
    final key = seriesTextKey(name);
    final own = widget.item.values['pepehub_series_id'];
    if (own is String &&
        own.isNotEmpty &&
        seriesTextKey(widget.item.value('series')) == key) {
      return own;
    }
    final ids = {
      for (final entry in widget.library.entries)
        if (entry.item.id != widget.item.id &&
            seriesTextKey(entry.item.value('series')) == key &&
            entry.item.values['pepehub_series_id'] is String)
          entry.item.values['pepehub_series_id'] as String,
    };
    if (ids.length == 1) return ids.single;
    // A cycle linked by its name alone stays so: an ID given to one card
    // would split it from the others.
    final named = widget.library.entries.any(
      (e) =>
          e.item.id != widget.item.id &&
          !isLibraryDeleted(e.item) &&
          seriesTextKey(e.item.value('series')) == key &&
          '${e.item.values['pepehub_series_id'] ?? ''}'.isEmpty,
    );
    final stays =
        !widget.isNew && seriesTextKey(widget.item.value('series')) == key;
    if (named && (ids.isEmpty || stays)) return null;
    return uuid.v4();
  }

  /// A season joining a series of the library takes what the series shares:
  /// type, creators, genres, original title and cover — where this card
  /// has nothing of its own yet.
  void _fromCycle(String value) {
    final key = seriesTextKey(value);
    final match = widget.library.cycles
        .where((c) => seriesTextKey(c.name) == key)
        .firstOrNull;
    if (match == null) return;
    final shared = widget.library.cycleDefaults(match.key);
    type = match.type;
    if (creator.text.trim().isEmpty) {
      creator.text = metadataStrings(shared['author']).join(', ');
    }
    if (genre.text.trim().isEmpty) {
      genre.text = metadataStrings(shared['genre']).join(', ');
    }
    if (original.text.trim().isEmpty) {
      original.text = '${shared['originalTitle'] ?? ''}';
    }
    cover ??= CoverSync.referenceHash('${shared['cover'] ?? ''}');
    if (mediaFranchiseId(widget.item) == null &&
        shared['pepehub_franchise'] != null) {
      online['pepehub_franchise'] = shared['pepehub_franchise'];
    }
    if (part.text.trim().isEmpty) {
      final parts = match.parts;
      part.text =
          '${parts.isEmpty ? 1 : parts.reduce((a, b) => a > b ? a : b) + 1}';
    }
  }

  Future<void> _save() async {
    final name = cycle.text.trim();
    num? number(TextEditingController c) =>
        num.tryParse(c.text.trim().replaceAll(',', '.'));
    final yearValue = int.tryParse(year.text.trim());
    if (year.text.trim().isNotEmpty &&
        (yearValue == null || yearValue < 1850 || yearValue > 2200)) {
      setState(() => error = 'Год: число от 1850 до 2200');
      return;
    }
    if (title.text.trim().isEmpty && name.isEmpty) {
      setState(() => error = 'Введите название');
      return;
    }
    var chosen = status;
    if (chosen == mediaUnwatchedStatus && name.isEmpty) chosen = 'finished';
    final values = <String, dynamic>{
      ...widget.item.values,
      ...online,
      'description': description.text.trim().isEmpty
          ? null
          : description.text.trim(),
      'title': title.text.trim(),
      'originalTitle': original.text.trim(),
      'year': yearValue,
      'author': _list(creator),
      'genre': _list(genre),
      'series': name,
      'seriesIndex': name.isEmpty ? null : number(part),
      'pepehub_series_id': _cycleId(name),
      'status': chosen,
      'rating': rating,
      'startDate': start.isEmpty ? null : start,
      'endDate': end.isEmpty ? null : end,
      'total': number(total),
      // Marked watched with «Просмотрено серий» empty: all of them.
      'progress':
          number(progress) ??
          (chosen == 'finished' && type != 'movie' ? number(total) : null),
      'unit': mediaUnit(type),
      'rereadCount': int.tryParse(rewatches.text.trim()) ?? 0,
      'notes': notes.text.trim(),
      'cover': cover == null ? null : 'pepehub-cover:$cover',
    };
    setState(() {
      saving = true;
      error = null;
    });
    try {
      final saved = await widget.library.save(
        personalLibraryItem(widget.item.id, type, values),
        base: _base,
      );
      final parts = name == _franchiseName
          ? _franchiseParts
          : const <(MediaOnlinePart, int)>[];
      if (parts.isNotEmpty && name.isNotEmpty) {
        if (mounted) setState(() => progressText = 'Добавляю части цикла…');
        try {
          final items = await mediaFranchiseItems(
            widget.library,
            parts,
            cycle: name,
            seriesId: values['pepehub_series_id'] as String?,
            franchise: values['pepehub_franchise'] as Map?,
            tmdbToken: _tmdbToken,
            progress: (done, total) {
              if (mounted) {
                setState(
                  () => progressText =
                      'Добавляю части цикла: ${(done * 100 / total).round()}%',
                );
              }
            },
          );
          await widget.library.saveAll(items);
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'Карточка сохранена, части цикла не добавились: '
                  '${describeError(e)}',
                ),
              ),
            );
          }
        }
      }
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

  /// Fills the card from an online catalog: a film, or one season of a
  /// series. Empty fields are filled; filled ones only when the user asks.
  Future<void> _fillOnline() async {
    final inCycle = cycle.text.trim().isNotEmpty;
    final query = [
      if (inCycle) cycle.text,
      title.text,
      original.text,
    ].map((t) => t.trim()).firstWhere((t) => t.isNotEmpty, orElse: () => '');
    final details = await searchMediaOnline(
      context,
      library: widget.library,
      type: type,
      query: query,
    );
    if (details == null || !mounted) return;
    final series = details.type != 'movie' && details.seasons.isNotEmpty;
    final season = series
        ? await chooseMediaOnlineSeason(
            context,
            details,
            preferred: int.tryParse(part.text.trim()),
            allSeasons:
                widget.isNew && !inCycle && status != mediaPlannedStatus,
          )
        : null;
    if (series && season == null) return;
    if (!mounted) return;
    if (season == mediaOnlineAllSeasons) {
      await _wholeSeries(details: details);
      return;
    }
    final filled = [
      title,
      original,
      year,
      creator,
      genre,
      total,
      description,
    ].any((c) => c.text.trim().isNotEmpty);
    final replace = !filled
        ? false
        : await askMediaOnlineReplace(context, details);
    if (replace == null || !mounted) return;
    final values = details.cardValues(season: season == 0 ? null : season);
    void put(TextEditingController c, Object? value) {
      final text = value is List ? value.join(', ') : '${value ?? ''}';
      if (text.trim().isNotEmpty && (replace || c.text.trim().isEmpty)) {
        c.text = text.trim();
      }
    }

    setState(() {
      if (type != 'course' && details.type != type) type = details.type;
      final part0 = season == null || season == 0
          ? null
          : details.season(season);
      if (part0 != null && details.seasons.length > 1 && !inCycle) {
        // A season of a series with several: the card joins its cycle.
        _setCycle(details.title);
        part.text = '$season';
        _fromCycle(details.title);
        put(title, mediaOnlineSeasonTitle(details.type, part0));
      } else if (part0 != null && inCycle) {
        if (part.text.trim().isEmpty) part.text = '$season';
        put(title, mediaOnlineSeasonTitle(details.type, part0));
      } else {
        put(title, details.title);
      }
      put(original, values['originalTitle']);
      put(year, values['year']);
      put(creator, values['author']);
      put(genre, values['genre']);
      put(total, values['total']);
      put(description, values['description']);
      for (final key in mediaOnlineOnlyKeys) {
        final value = values[key];
        // Replaced: what the new source does not know is not left from the
        // old one.
        if (replace || value != null && online[key] == null) {
          online[key] = value;
        }
      }
      filling = cover == null || replace;
      error = null;
    });
    if (filling) {
      try {
        final hash = await downloadMediaOnlinePoster(
          widget.library,
          details,
          season: season == 0 ? null : season,
        );
        if (hash != null && mounted) setState(() => cover = hash);
      } catch (e) {
        if (mounted) {
          setState(() => error = 'Постер не скачался: ${describeError(e)}');
        }
      } finally {
        if (mounted) setState(() => filling = false);
      }
    }
    if (!inCycle && mounted) await _offerFranchise(details);
  }

  /// A film of a collection or a season of an anime franchise: offers the
  /// other parts as one cycle with this card.
  Future<void> _offerFranchise(MediaOnlineDetails details) async {
    setState(() => filling = true);
    MediaOnlineFranchise? franchise;
    final token = await readMediaTmdbToken(widget.library.local);
    final client = mediaOnlineHttpClient();
    try {
      franchise = await MediaOnlineCatalog(
        client,
        tmdbToken: token,
      ).franchise(details);
    } catch (_) {
      // Without the franchise the card is still filled.
    } finally {
      client.close();
      if (mounted) setState(() => filling = false);
    }
    if (franchise == null || !mounted) return;
    final chosen = await chooseMediaOnlineFranchise(
      context,
      franchise,
      known: mediaOnlineReferences(widget.library),
    );
    if (chosen == null || chosen.length < 2 || !mounted) return;
    final numbers = franchise.numbers(chosen);
    final current = chosen.where((p) => p.current).firstOrNull;
    setState(() {
      _setCycle(franchise!.name);
      if (current != null) part.text = '${numbers[current]}';
      _franchiseName = franchise.name;
      _tmdbToken = token;
      _franchiseParts = [
        for (final p in chosen)
          if (!p.current) (p, numbers[p]!),
      ];
    });
  }

  /// A new series with all its seasons is the series editor's job: it
  /// takes this card's place, with what was typed or found.
  Future<void> _wholeSeries({MediaOnlineDetails? details}) async {
    await Navigator.pushReplacement<bool, LibraryItem>(
      context,
      MaterialPageRoute(
        builder: (_) => MediaSeriesEditorPage(
          library: widget.library,
          type: details?.type == 'anime' || type == 'anime'
              ? 'anime'
              : 'series',
          initialName: title.text,
          initialDetails: details,
        ),
      ),
    );
  }

  Future<void> _chooseCover() async {
    final store = widget.library.covers;
    if (store == null) return;
    try {
      final chosen = await store.choose();
      if (chosen != null && mounted) {
        setState(() => cover = CoverSync.referenceHash(chosen));
      }
    } catch (e) {
      if (mounted) setState(() => error = describeError(e));
    }
  }

  Future<void> _webCover() async {
    final hash = await findMediaCover(
      context,
      widget.library,
      cycle.text.trim().isNotEmpty ? cycle.text : title.text,
    );
    if (hash != null && mounted) setState(() => cover = hash);
  }

  /// A cover cut out of a frame of the card's files: the files it was
  /// added from, otherwise a folder of the same name.
  Future<void> _frameCover() async {
    try {
      final hash = await chooseMediaFrameCover(
        context,
        widget.library,
        links: [?_link],
        title: cycle.text.trim().isNotEmpty ? cycle.text : title.text,
      );
      if (hash != null && mounted) setState(() => cover = hash);
    } catch (e) {
      if (mounted) setState(() => error = describeError(e));
    }
  }

  Future<void> _date(bool first) async {
    final current = DateTime.tryParse(first ? start : end) ?? DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: current,
      firstDate: DateTime(1900),
      lastDate: DateTime(2200),
    );
    if (picked == null) return;
    final value =
        '${picked.year}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}';
    setState(() => first ? start = value : end = value);
  }

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final planned = status == mediaPlannedStatus;
    final inCycle = cycle.text.trim().isNotEmpty;
    final statuses = {
      if (planned) mediaPlannedStatus: mediaStatusLabel(mediaPlannedStatus),
      ...mediaArchiveStatuses,
      if (inCycle && !planned)
        mediaUnwatchedStatus: mediaStatusLabel(mediaUnwatchedStatus),
    };
    final coverPath = cover == null
        ? null
        : widget.library.covers?.path(cover!);
    Widget field(
      TextEditingController controller,
      String label, {
      String? hint,
      bool number = false,
      int lines = 1,
    }) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
        controller: controller,
        enabled: !saving,
        minLines: lines,
        maxLines: lines == 1 ? 1 : 8,
        keyboardType: number ? TextInputType.number : null,
        decoration: InputDecoration(labelText: label, hintText: hint),
        onChanged: (_) => setState(() {}),
      ),
    );
    Widget row(List<Widget> children) => LayoutBuilder(
      builder: (context, bounds) => bounds.maxWidth < 420
          ? Column(children: children)
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < children.length; i++) ...[
                  if (i > 0) const SizedBox(width: 12),
                  Expanded(child: children[i]),
                ],
              ],
            ),
    );
    Widget heading(String text) => Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 8),
      child: Text(text, style: Theme.of(context).textTheme.titleSmall),
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.isNew
              ? planned
                    ? 'Хочу посмотреть'
                    : 'Добавить в библиотеку'
              : 'Редактировать',
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilledButton(
              key: const ValueKey('media-editor-save'),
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
                    runSpacing: 8,
                    children: [
                      for (final entry in mediaLibraryTypes.entries)
                        ChoiceChip(
                          key: ValueKey('media-type:${entry.key}'),
                          label: Text(entry.value),
                          selected: type == entry.key,
                          onSelected: saving
                              ? null
                              : (_) => setState(() => type = entry.key),
                        ),
                    ],
                  ),
                  // Seasons go to the library: «Хочу посмотреть» keeps
                  // a series as one card.
                  if (widget.isNew &&
                      status != mediaPlannedStatus &&
                      (type == 'series' || type == 'anime') &&
                      cycle.text.trim().isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          key: const ValueKey('media-editor-whole-series'),
                          onPressed: saving ? null : () => _wholeSeries(),
                          icon: const Icon(Icons.video_library_outlined),
                          label: const Text('Сериал целиком — все сезоны'),
                        ),
                      ),
                    ),
                  if (type != 'course') ...[
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 12,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        OutlinedButton.icon(
                          key: const ValueKey('media-online-fill'),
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
                        if (mediaOnlineSummary(online) case final summary?)
                          Text(summary, style: TextStyle(color: palette.muted)),
                      ],
                    ),
                    if (_franchiseParts.isNotEmpty &&
                        cycle.text.trim() == _franchiseName)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          'При сохранении добавятся ещё '
                          '${_franchiseParts.length} частей цикла '
                          '«$_franchiseName» со статусом «Не просмотрено».',
                          key: const ValueKey('media-franchise-pending'),
                          style: TextStyle(color: palette.muted),
                        ),
                      ),
                  ],
                  if (progressText != null) ...[
                    const SizedBox(height: 12),
                    const LinearProgressIndicator(),
                    const SizedBox(height: 4),
                    Text(progressText!),
                  ],
                  const SizedBox(height: 16),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      MediaCoverBox(
                        path: coverPath,
                        type: type,
                        onChoose: saving ? null : _chooseCover,
                        onWeb: saving ? null : _webCover,
                        onFrame: widget.library.videoFiles == null || saving
                            ? null
                            : _frameCover,
                        onClear: cover == null || saving
                            ? null
                            : () => setState(() => cover = null),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          children: [
                            field(
                              title,
                              inCycle && type != 'movie'
                                  ? 'Название сезона (необязательно)'
                                  : 'Название',
                            ),
                            field(original, 'Оригинальное название'),
                            field(year, 'Год выхода', number: true),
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
                  field(description, 'Описание', lines: 3),
                  heading(
                    type == 'series' || type == 'anime'
                        ? 'Сериал и сезон'
                        : 'Цикл',
                  ),
                  row([
                    Autocomplete<String>(
                      initialValue: cycle.value,
                      optionsBuilder: (value) {
                        final needle = value.text.trim().toLowerCase();
                        if (needle.isEmpty) return const [];
                        return _cycles.where(
                          (name) => name.toLowerCase().contains(needle),
                        );
                      },
                      onSelected: (value) => setState(() {
                        cycle.text = value;
                        _fromCycle(value);
                      }),
                      fieldViewBuilder: (context, controller, focus, submit) {
                        _cycleField = controller;
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: TextField(
                            controller: controller,
                            focusNode: focus,
                            enabled: !saving,
                            decoration: InputDecoration(
                              labelText: type == 'series' || type == 'anime'
                                  ? 'Название сериала'
                                  : 'Название цикла',
                              hintText: 'Объединяет сезоны или части',
                            ),
                            onChanged: (value) =>
                                setState(() => cycle.text = value),
                          ),
                        );
                      },
                    ),
                    field(
                      part,
                      type == 'series' || type == 'anime'
                          ? 'Номер сезона'
                          : 'Номер части',
                      number: true,
                    ),
                  ]),
                  heading('Результат'),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final entry in statuses.entries)
                        ChoiceChip(
                          key: ValueKey('media-status:${entry.key}'),
                          label: Text(entry.value),
                          selected: status == entry.key,
                          onSelected: saving
                              ? null
                              : (_) => setState(() => status = entry.key),
                        ),
                    ],
                  ),
                  if (!planned) ...[
                    heading('Оценка'),
                    MediaScorePicker(
                      value: rating,
                      keyPrefix: 'media-rating',
                      shadeChangesValue: true,
                      onClear: () => setState(() => rating = null),
                      onPicked: (score) => setState(() => rating = score),
                    ),
                    const SizedBox(height: 16),
                    row([
                      _DateField(
                        label: 'Начали смотреть',
                        value: start,
                        onPick: saving ? null : () => _date(true),
                        onClear: start.isEmpty
                            ? null
                            : () => setState(() => start = ''),
                      ),
                      _DateField(
                        label: status == 'finished'
                            ? 'Досмотрели'
                            : 'Последний просмотр',
                        value: end,
                        onPick: saving ? null : () => _date(false),
                        onClear: end.isEmpty
                            ? null
                            : () => setState(() => end = ''),
                      ),
                    ]),
                    const SizedBox(height: 12),
                    row([
                      field(
                        progress,
                        type == 'movie'
                            ? 'Просмотрено, мин'
                            : 'Просмотрено ${mediaUnitLabel(type)}',
                        number: true,
                      ),
                      field(
                        total,
                        type == 'movie'
                            ? 'Длительность, мин'
                            : 'Всего ${mediaUnitLabel(type)}',
                        number: true,
                      ),
                      field(rewatches, 'Пересмотров', number: true),
                    ]),
                  ],
                  field(
                    notes,
                    planned ? 'Заметка' : 'Впечатления',
                    hint: planned
                        ? 'Кто посоветовал, где посмотреть'
                        : 'Что запомнилось',
                    lines: 4,
                  ),
                  Text(
                    'Карточка хранится в библиотеке медиа и переносится вместе '
                    'с папкой библиотеки. Видеофайлы она не затрагивает.',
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

/// Looks for a poster in the browser; returns the hash of the saved picture.
Future<String?> findMediaCover(
  BuildContext context,
  MediaLibrary library,
  String query,
) async => CoverSync.referenceHash(
  await Navigator.push<String>(
    context,
    MaterialPageRoute(
      builder: (_) => LibraryCoverSearch.of(
        covers: library.covers,
        query: query.trim(),
        books: false,
      ),
    ),
  ),
);

/// The poster of an editor with what can be done to it: a picture from
/// disk, a frame of the video, or no cover. One choice is a button, several
/// are a menu, so the column stays as wide as the poster.
class MediaCoverBox extends StatelessWidget {
  final String? path;
  final String type;
  final VoidCallback? onChoose, onClear, onFrame, onWeb;
  const MediaCoverBox({
    super.key,
    required this.path,
    required this.type,
    this.onChoose,
    this.onClear,
    this.onFrame,
    this.onWeb,
  });
  @override
  Widget build(BuildContext context) {
    final label = path == null ? 'Обложка' : 'Заменить';
    final actions = <(String, String, IconData, VoidCallback)>[
      if (onChoose != null)
        ('file', 'Картинка с диска…', Icons.image_outlined, onChoose!),
      if (onWeb != null)
        ('web', 'Найти в браузере…', Icons.image_search, onWeb!),
      if (onFrame != null)
        ('frame', 'Кадр из видео…', Icons.movie_filter_outlined, onFrame!),
      if (onClear != null && path != null)
        ('clear', 'Убрать обложку', Icons.hide_image_outlined, onClear!),
    ];
    return SizedBox(
      width: 112,
      child: Column(
        children: [
          MediaPoster(path: path, type: type, width: 96),
          const SizedBox(height: 4),
          if (actions.length < 2)
            TextButton(
              key: const ValueKey('media-cover-menu'),
              onPressed: actions.firstOrNull?.$4,
              child: Text('$label…'),
            )
          else
            PopupMenuButton<String>(
              key: const ValueKey('media-cover-menu'),
              tooltip: 'Обложка',
              onSelected: (value) =>
                  actions.firstWhere((a) => a.$1 == value).$4(),
              itemBuilder: (_) => [
                for (final (value, text, icon, _) in actions)
                  PopupMenuItem(
                    key: ValueKey('media-cover-$value'),
                    value: value,
                    child: Row(
                      children: [
                        Icon(icon, size: 20),
                        const SizedBox(width: 12),
                        Flexible(child: Text(text)),
                      ],
                    ),
                  ),
              ],
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Icon(
                      Icons.arrow_drop_down,
                      color: Theme.of(context).colorScheme.primary,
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

class _DateField extends StatelessWidget {
  final String label, value;
  final VoidCallback? onPick, onClear;
  const _DateField({
    required this.label,
    required this.value,
    this.onPick,
    this.onClear,
  });
  @override
  Widget build(BuildContext context) {
    final date = DateTime.tryParse(value);
    return InputDecorator(
      decoration: InputDecoration(
        labelText: label,
        suffixIcon: onClear == null
            ? const Icon(Icons.event_outlined)
            : IconButton(
                tooltip: 'Очистить дату',
                onPressed: onClear,
                icon: const Icon(Icons.close),
              ),
      ),
      child: InkWell(
        onTap: onPick,
        child: Text(
          date == null
              ? 'Не указано'
              : '${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}.${date.year}',
        ),
      ),
    );
  }
}

/// A 2:3 poster: the card's cover or the type's icon.
class MediaPoster extends StatelessWidget {
  final String? path;
  final String type;
  final double width;
  const MediaPoster({
    super.key,
    required this.path,
    required this.type,
    this.width = 48,
  });
  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final height = width * 3 / 2;
    final file = path == null ? null : File(path!);
    return ClipRRect(
      borderRadius: BorderRadius.circular(width / 8),
      child: SizedBox(
        width: width,
        height: height,
        child: file != null && file.existsSync()
            ? Image.file(
                file,
                fit: BoxFit.cover,
                cacheWidth: (width * 3).round(),
              )
            : ColoredBox(
                color: palette.accent.withValues(alpha: .14),
                child: Icon(
                  mediaTypeIcon(type),
                  color: palette.accent,
                  size: width * .42,
                ),
              ),
      ),
    );
  }
}

IconData mediaTypeIcon(String type) => switch (type) {
  'movie' => Icons.movie_outlined,
  'series' => Icons.live_tv_outlined,
  'anime' => Icons.animation_outlined,
  _ => Icons.school_outlined,
};
