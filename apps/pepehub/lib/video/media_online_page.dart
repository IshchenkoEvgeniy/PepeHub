import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../diagnostics/user_message.dart';
import '../library/cover_sync.dart';
import '../library/models.dart';
import '../library/personal_library.dart';
import '../ui/shelf_components.dart';
import 'media_editor_page.dart' show mediaTypeIcon;
import 'media_library.dart';
import 'media_online.dart';

/// Opens the online search for a card of [type]; returns the chosen work
/// with everything its source knows, or null.
Future<MediaOnlineDetails?> searchMediaOnline(
  BuildContext context, {
  required MediaLibrary library,
  required String type,
  required String query,
  http.Client? client,
}) => Navigator.push<MediaOnlineDetails>(
  context,
  MaterialPageRoute(
    builder: (_) => MediaOnlineSearchPage(
      library: library,
      type: type,
      query: query,
      client: client,
    ),
  ),
);

/// What was searched online lately, newest first.
const mediaOnlineHistoryKey = 'media-online-history';
const mediaOnlineHistoryLimit = 20;

/// [history] with [text] put first: once, whatever its case.
List<String> mediaOnlineHistoryWith(List<String> history, String text) {
  final value = text.trim();
  if (value.isEmpty) return history;
  return [
    value,
    for (final old in history)
      if (old.toLowerCase() != value.toLowerCase()) old,
  ].take(mediaOnlineHistoryLimit).toList();
}

class MediaOnlineSearchPage extends StatefulWidget {
  final MediaLibrary library;
  final String type, query;

  /// Tests pass a fake; otherwise the page owns one.
  final http.Client? client;
  const MediaOnlineSearchPage({
    super.key,
    required this.library,
    required this.type,
    required this.query,
    this.client,
  });
  @override
  State<MediaOnlineSearchPage> createState() => _MediaOnlineSearchPageState();
}

class _MediaOnlineSearchPageState extends State<MediaOnlineSearchPage> {
  late final query = TextEditingController(text: widget.query.trim());
  final queryFocus = FocusNode();
  late final http.Client client = widget.client ?? mediaOnlineHttpClient();

  /// Searches of earlier visits, offered under the field.
  List<String> history = const [];
  late String type = widget.type == 'course' ? 'movie' : widget.type;
  String? token;
  Set<String> sources = {};
  List<MediaOnlineHit> hits = const [];
  Map<String, String> failures = const {};
  bool busy = false, searched = false;
  int generation = 0;

  MediaOnlineCatalog get catalog =>
      MediaOnlineCatalog(client, tmdbToken: token);

  /// The sources the user left checked, per type of work.
  Map<String, Set<String>> remembered = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final value = await readMediaTmdbToken(widget.library.local);
    final saved = await widget.library.local.metadataPrefixes([
      mediaOnlineSourcesKey,
    ]);
    List<String> searches = const [];
    try {
      final raw = await widget.library.local.meta(mediaOnlineHistoryKey);
      searches = [
        for (final e in (jsonDecode(raw ?? '[]') as List))
          if (e is String && e.trim().isNotEmpty) e,
      ];
    } catch (_) {
      // A damaged history starts over.
    }
    if (!mounted) return;
    setState(() {
      history = searches;
      token = value;
      remembered = {
        for (final e in saved.entries)
          e.key.substring(mediaOnlineSourcesKey.length): {
            for (final s in e.value.split(','))
              if (s.isNotEmpty) s,
          },
      };
      sources = _sourcesFor(type);
    });
    if (query.text.isNotEmpty) _search();
  }

  /// The type's remembered choice among the sources that can answer now;
  /// all of them the first time, or when none of the chosen is left.
  Set<String> _sourcesFor(String kind) {
    final available = catalog.sourcesFor(kind);
    final chosen = remembered[kind]?.intersection(available);
    return chosen == null || chosen.isEmpty ? available : chosen;
  }

  void _remember() {
    remembered[type] = {...sources};
    widget.library.local.setMeta(
      '$mediaOnlineSourcesKey$type',
      sources.join(','),
    );
  }

  Future<void> _saveHistory(List<String> next) async {
    setState(() => history = next);
    await widget.library.local.setMeta(mediaOnlineHistoryKey, jsonEncode(next));
  }

  @override
  void dispose() {
    generation++;
    queryFocus.dispose();
    query.dispose();
    if (widget.client == null) client.close();
    super.dispose();
  }

  Future<void> _search() async {
    if (query.text.trim().isEmpty || sources.isEmpty) return;
    queryFocus.unfocus();
    unawaited(_saveHistory(mediaOnlineHistoryWith(history, query.text)));
    final current = ++generation;
    setState(() {
      busy = true;
      failures = const {};
    });
    try {
      final found = await catalog.search(query.text, type, sources);
      if (!mounted || current != generation) return;
      setState(() {
        hits = found.hits;
        failures = found.failures;
        searched = true;
      });
    } finally {
      if (mounted && current == generation) setState(() => busy = false);
    }
  }

  Future<void> _choose(MediaOnlineHit hit) async {
    final current = ++generation;
    setState(() => busy = true);
    try {
      final details = await catalog.details(hit);
      if (mounted && current == generation) Navigator.pop(context, details);
    } catch (e) {
      if (mounted && current == generation) {
        setState(() => failures = {hit.source: describeError(e)});
      }
    } finally {
      if (mounted && current == generation) setState(() => busy = false);
    }
  }

  Future<void> _editToken() async {
    final changed = await showDialog<String>(
      context: context,
      builder: (_) => _TmdbTokenDialog(token: token ?? ''),
    );
    if (changed == null || !mounted) return;
    await writeMediaTmdbToken(widget.library.local, changed);
    if (!mounted) return;
    setState(() {
      token = changed.trim().isEmpty ? null : changed.trim();
      if (token != null && mediaOnlineSourceTypes['tmdb']!.contains(type)) {
        sources = {...sources, 'tmdb'};
        _remember();
      } else {
        sources = {...sources}..remove('tmdb');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final available = [
      for (final e in mediaOnlineSourceTypes.entries)
        if (e.value.contains(type)) e.key,
    ];
    return Scaffold(
      appBar: AppBar(
        title: const Text('Найти в интернете'),
        actions: [
          IconButton(
            key: const ValueKey('media-online-token'),
            tooltip: 'Ключ TMDB',
            onPressed: busy ? null : _editToken,
            icon: Icon(token == null ? Icons.key_off_outlined : Icons.key),
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                RawAutocomplete<String>(
                  textEditingController: query,
                  focusNode: queryFocus,
                  optionsBuilder: (value) {
                    final text = value.text.trim().toLowerCase();
                    return [
                      for (final old in history)
                        if (old.toLowerCase() != text &&
                            old.toLowerCase().contains(text))
                          old,
                    ];
                  },
                  onSelected: (value) {
                    query.text = value;
                    _search();
                  },
                  // Enter searches what was typed, not the first suggestion.
                  fieldViewBuilder: (context, controller, focus, _) =>
                      TextField(
                        key: const ValueKey('media-online-query'),
                        controller: controller,
                        focusNode: focus,
                        enabled: !busy,
                        maxLength: 200,
                        textInputAction: TextInputAction.search,
                        onSubmitted: (_) => _search(),
                        decoration: InputDecoration(
                          labelText: 'Название',
                          prefixIcon: const Icon(Icons.search),
                          suffixIcon: IconButton(
                            key: const ValueKey('media-online-go'),
                            tooltip: 'Найти',
                            onPressed: busy || sources.isEmpty ? null : _search,
                            icon: const Icon(Icons.arrow_forward),
                          ),
                        ),
                      ),
                  optionsViewBuilder: (context, onSelected, options) => Align(
                    alignment: Alignment.topLeft,
                    child: Material(
                      key: const ValueKey('media-online-history'),
                      elevation: 4,
                      borderRadius: BorderRadius.circular(12),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxHeight: 280,
                          maxWidth: 560,
                        ),
                        child: ListView(
                          padding: EdgeInsets.zero,
                          shrinkWrap: true,
                          children: [
                            for (final option in options)
                              ListTile(
                                key: ValueKey('media-online-history:$option'),
                                dense: true,
                                leading: const Icon(Icons.history, size: 20),
                                title: Text(option),
                                onTap: () => onSelected(option),
                                trailing: IconButton(
                                  tooltip: 'Убрать из истории',
                                  icon: const Icon(Icons.close, size: 18),
                                  onPressed: () {
                                    _saveHistory([
                                      for (final old in history)
                                        if (old != option) old,
                                    ]);
                                    // The list is built anew when the field is
                                    // focused again.
                                    queryFocus.unfocus();
                                  },
                                ),
                              ),
                            ListTile(
                              key: const ValueKey('media-online-history-clear'),
                              dense: true,
                              leading: const Icon(
                                Icons.delete_sweep_outlined,
                                size: 20,
                              ),
                              title: const Text('Очистить историю'),
                              onTap: () {
                                _saveHistory(const []);
                                queryFocus.unfocus();
                              },
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final kind in ['movie', 'series', 'anime'])
                      ChoiceChip(
                        key: ValueKey('media-online-type:$kind'),
                        label: Text(mediaLibraryTypes[kind]!),
                        selected: type == kind,
                        onSelected: busy
                            ? null
                            : (_) {
                                setState(() {
                                  type = kind;
                                  sources = _sourcesFor(kind);
                                  hits = const [];
                                  searched = false;
                                });
                                if (query.text.trim().isNotEmpty) _search();
                              },
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final source in available)
                      FilterChip(
                        key: ValueKey('media-online-source:$source'),
                        label: Text(
                          source == 'tmdb' && token == null
                              ? 'TMDB — нужен ключ'
                              : mediaOnlineSources[source]!,
                        ),
                        selected: sources.contains(source),
                        onSelected: busy
                            ? null
                            : source == 'tmdb' && token == null
                            ? (_) => _editToken()
                            : (selected) => setState(() {
                                sources = {...sources};
                                selected
                                    ? sources.add(source)
                                    : sources.remove(source);
                                _remember();
                              }),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Запрос с названием уходит выбранным каталогам. Выбор '
                  'источников запоминается отдельно для фильмов, сериалов и '
                  'аниме.',
                  style: TextStyle(color: palette.muted, fontSize: 12),
                ),
              ],
            ),
          ),
          if (busy) const LinearProgressIndicator(),
          for (final failure in failures.entries)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Text(
                '${mediaOnlineSources[failure.key] ?? failure.key}: '
                '${failure.value}',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          if (searched && hits.isEmpty && failures.isEmpty && !busy)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'Ничего не найдено. Попробуйте оригинальное название или '
                'другой тип.',
              ),
            ),
          Expanded(
            child: ListView.builder(
              itemCount: hits.length,
              itemBuilder: (context, index) {
                final hit = hits[index];
                return ListTile(
                  key: ValueKey('media-online-hit:${hit.source}:${hit.id}'),
                  enabled: !busy,
                  onTap: () => _choose(hit),
                  leading: _OnlinePoster(url: hit.posterUrl, type: hit.type),
                  title: Text(
                    hit.title.isEmpty ? hit.originalTitle : hit.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    [
                      if (hit.originalTitle.isNotEmpty &&
                          hit.originalTitle != hit.title)
                        hit.originalTitle,
                      ?hit.year?.toString(),
                      if (hit.note.isNotEmpty) hit.note,
                      mediaOnlineSources[hit.source] ?? hit.source,
                    ].join(' · '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                );
              },
            ),
          ),
          if (sources.contains('tmdb'))
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Text(
                mediaTmdbNotice,
                style: TextStyle(color: palette.muted, fontSize: 11),
              ),
            ),
        ],
      ),
    );
  }
}

class _OnlinePoster extends StatelessWidget {
  final String? url;
  final String type;
  const _OnlinePoster({required this.url, required this.type});
  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final placeholder = ColoredBox(
      color: palette.accent.withValues(alpha: .14),
      child: Icon(mediaTypeIcon(type), color: palette.accent, size: 20),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: SizedBox(
        width: 40,
        height: 60,
        child: url == null
            ? placeholder
            : Image.network(
                url!,
                fit: BoxFit.cover,
                cacheWidth: 120,
                errorBuilder: (_, _, _) => placeholder,
              ),
      ),
    );
  }
}

class _TmdbTokenDialog extends StatefulWidget {
  final String token;
  const _TmdbTokenDialog({required this.token});
  @override
  State<_TmdbTokenDialog> createState() => _TmdbTokenDialogState();
}

class _TmdbTokenDialogState extends State<_TmdbTokenDialog> {
  late final controller = TextEditingController(text: widget.token);
  bool hidden = true;
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Ключ TMDB'),
    content: SizedBox(
      width: 480,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Вставьте «API Read Access Token» (длинный) или «API Key» '
            '(короткий) со страницы themoviedb.org → Настройки → API. '
            'Ключ хранится только на этом устройстве: он не попадает в папку '
            'библиотеки и в резервные копии.',
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('media-online-token-field'),
            controller: controller,
            obscureText: hidden,
            autofocus: true,
            decoration: InputDecoration(
              labelText: 'Ключ',
              suffixIcon: IconButton(
                tooltip: hidden ? 'Показать' : 'Скрыть',
                onPressed: () => setState(() => hidden = !hidden),
                icon: Icon(hidden ? Icons.visibility : Icons.visibility_off),
              ),
            ),
          ),
        ],
      ),
    ),
    actions: [
      if (widget.token.isNotEmpty)
        TextButton(
          onPressed: () => Navigator.pop(context, ''),
          child: const Text('Удалить ключ'),
        ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        key: const ValueKey('media-online-token-save'),
        onPressed: () => Navigator.pop(context, controller.text.trim()),
        child: const Text('Сохранить'),
      ),
    ],
  );
}

/// Which season of [details] a card describes: the one [preferred] names,
/// the only one, or the user's choice. Null when cancelled.
/// [allSeasons]: the first option adds the whole series, every season a
/// card; chosen, it returns [mediaOnlineAllSeasons].
Future<int?> chooseMediaOnlineSeason(
  BuildContext context,
  MediaOnlineDetails details, {
  int? preferred,
  bool allSeasons = false,
}) async {
  final seasons = details.seasons;
  if (seasons.isEmpty) return 0;
  if (preferred != null && details.season(preferred) != null) return preferred;
  if (seasons.length == 1) return seasons.single.number;
  return showDialog<int>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text('Какой сезон «${details.title}»?'),
      children: [
        if (allSeasons)
          SimpleDialogOption(
            key: const ValueKey('media-online-season:all'),
            onPressed: () => Navigator.pop(context, mediaOnlineAllSeasons),
            child: Text(
              'Все сезоны (${seasons.length}) — добавить сериал целиком',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        for (final season in seasons)
          SimpleDialogOption(
            key: ValueKey('media-online-season:${season.number}'),
            onPressed: () => Navigator.pop(context, season.number),
            child: Text(
              [
                mediaPartLabel(details.type, season.number),
                if (season.title.isNotEmpty &&
                    !_genericSeasonTitle(season.title))
                  season.title,
                ?season.year?.toString(),
                if (season.total != null) '${season.total} серий',
              ].join(' · '),
            ),
          ),
      ],
    ),
  );
}

/// Asked when the card already has values: replace them with what the
/// source found (true), fill only the empty fields (false), or cancel (null).
Future<bool?> askMediaOnlineReplace(
  BuildContext context,
  MediaOnlineDetails details,
) => showDialog<bool>(
  context: context,
  builder: (context) => AlertDialog(
    title: Text('Данные из ${details.sourceLabel}'),
    content: const Text(
      'Часть полей уже заполнена. Заменить их найденными данными или '
      'заполнить только пустые? Статус, оценка, даты просмотра и '
      'впечатления не меняются.',
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      TextButton(
        key: const ValueKey('media-online-keep'),
        onPressed: () => Navigator.pop(context, false),
        child: const Text('Только пустые'),
      ),
      FilledButton(
        key: const ValueKey('media-online-replace'),
        onPressed: () => Navigator.pop(context, true),
        child: const Text('Заменить'),
      ),
    ],
  ),
);

/// The season chooser's answer for «the whole series».
const mediaOnlineAllSeasons = -1;

/// «Сезон 2», «Season 2»: a title that only repeats the number.
bool _genericSeasonTitle(String title) => RegExp(
  r'^(сезон|season)\s*\d+$',
  caseSensitive: false,
).hasMatch(title.trim());

/// The title a season card gets: the season's own name, unless it only
/// repeats the number.
String mediaOnlineSeasonTitle(String type, MediaOnlineSeason season) =>
    season.title.isNotEmpty && !_genericSeasonTitle(season.title)
    ? season.title
    : mediaPartLabel(type, season.number);

/// Downloads the poster of [details] (the season's own first) into the
/// library's covers; returns its hash, or null without a poster.
Future<String?> downloadMediaOnlinePoster(
  MediaLibrary library,
  MediaOnlineDetails details, {
  int? season,
  http.Client? client,
}) async {
  final store = library.covers;
  final url =
      (season == null ? null : details.season(season)?.posterUrl) ??
      details.posterUrl;
  if (store == null || url == null) return null;
  final own = client ?? mediaOnlineHttpClient();
  try {
    final bytes = await downloadMediaPoster(own, url);
    return CoverSync.referenceHash(
      'pepehub-cover:${await store.upload(bytes)}',
    );
  } finally {
    if (client == null) own.close();
  }
}

/// Values only the online search fills; the editor keeps them as they are.
const mediaOnlineOnlyKeys = {
  'cast',
  'country',
  'episodes',
  'releaseDate',
  'episodeRuntime',
  'ageRating',
  'ratings',
  'imdbId',
  'network',
  'pepehub_online',
};

/// `source:id` of every work the library already has a card of.
Set<String> mediaOnlineReferences(MediaLibrary library) => {
  for (final entry in library.entries)
    if (!isLibraryDeleted(entry.item) &&
        entry.item.values['pepehub_online'] is Map)
      '${(entry.item.values['pepehub_online'] as Map)['source']}:'
          '${(entry.item.values['pepehub_online'] as Map)['id']}',
};

/// Which parts of [franchise] to keep. The current work is always kept;
/// parts the library has are shown and not offered again. [seasons]: only
/// TV seasons are checked at first, for a series made of them.
Future<List<MediaOnlinePart>?> chooseMediaOnlineFranchise(
  BuildContext context,
  MediaOnlineFranchise franchise, {
  required Set<String> known,
  bool seasons = false,
}) => showDialog<List<MediaOnlinePart>>(
  context: context,
  builder: (_) =>
      _FranchiseDialog(franchise: franchise, known: known, seasons: seasons),
);

class _FranchiseDialog extends StatefulWidget {
  final MediaOnlineFranchise franchise;
  final Set<String> known;
  final bool seasons;
  const _FranchiseDialog({
    required this.franchise,
    required this.known,
    required this.seasons,
  });
  @override
  State<_FranchiseDialog> createState() => _FranchiseDialogState();
}

class _FranchiseDialogState extends State<_FranchiseDialog> {
  late final Set<MediaOnlinePart> chosen = {
    for (final part in widget.franchise.parts)
      if (part.current ||
          (part.main &&
              !_known(part) &&
              (!widget.seasons ||
                  const {
                    'TV Сериал',
                    'ONA',
                    'TV Спецвыпуск',
                    '',
                  }.contains(part.kind))))
        part,
  };
  bool showAll = false;

  bool _known(MediaOnlinePart part) =>
      !part.current &&
      widget.known.contains('${part.hit.source}:${part.hit.id}');

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final parts = [
      for (final part in widget.franchise.parts)
        if (showAll || part.main || chosen.contains(part)) part,
    ];
    final others = widget.franchise.parts.where((p) => !p.main).length;
    return AlertDialog(
      title: Text(
        widget.seasons
            ? 'Сезоны «${widget.franchise.name}»'
            : 'Цикл «${widget.franchise.name}»',
      ),
      content: SizedBox(
        width: 520,
        child: ListView(
          shrinkWrap: true,
          children: [
            Text(
              widget.seasons
                  ? 'Отмеченные части станут сезонами сериала, каждая со своими '
                        'сериями и датами.'
                  : 'Отмеченные части добавятся в библиотеку одним циклом со '
                        'статусом «Не просмотрено».',
              style: TextStyle(color: palette.muted),
            ),
            for (final part in parts)
              CheckboxListTile(
                key: ValueKey('media-franchise:${part.hit.id}'),
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: chosen.contains(part) || _known(part),
                onChanged: part.current || _known(part)
                    ? null
                    : (value) => setState(
                        () => value == true
                            ? chosen.add(part)
                            : chosen.remove(part),
                      ),
                title: Text(part.hit.title),
                subtitle: Text(
                  [
                    ?part.hit.year?.toString(),
                    if (part.kind.isNotEmpty) part.kind,
                    if (part.current) 'эта карточка',
                    if (_known(part)) 'уже в библиотеке',
                  ].join(' · '),
                ),
              ),
            if (others > 0 && !showAll)
              TextButton(
                key: const ValueKey('media-franchise-all'),
                onPressed: () => setState(() => showAll = true),
                child: Text('Показать спин-оффы и спецвыпуски: $others'),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('media-franchise-skip'),
          onPressed: () => Navigator.pop(context),
          child: Text(widget.seasons ? 'Только эту часть' : 'Не добавлять'),
        ),
        FilledButton(
          key: const ValueKey('media-franchise-add'),
          onPressed: () => Navigator.pop(context, [
            for (final part in widget.franchise.parts)
              if (chosen.contains(part)) part,
          ]),
          child: Text(
            widget.seasons
                ? 'Сезонов: ${chosen.length}'
                : 'Добавить: ${chosen.where((p) => !p.current).length}',
          ),
        ),
      ],
    );
  }
}

/// Seasons of a series gathered from franchise [parts], each with what its
/// own page in the source tells.
Future<List<MediaOnlineSeason>> mediaFranchiseSeasons(
  List<MediaOnlinePart> parts, {
  required String? tmdbToken,
  void Function(int done)? progress,
  http.Client? client,
}) async {
  final own = client ?? mediaOnlineHttpClient();
  try {
    final found = await MediaOnlineCatalog(
      own,
      tmdbToken: tmdbToken,
    ).partDetails(parts, progress: progress);
    return [
      for (final (i, part) in parts.indexed)
        _franchiseSeason(i + 1, part, found[i]),
    ];
  } finally {
    if (client == null) own.close();
  }
}

MediaOnlineSeason _franchiseSeason(
  int number,
  MediaOnlinePart part,
  MediaOnlineDetails? details,
) {
  final season = details?.seasons.firstOrNull;
  return MediaOnlineSeason(
    number,
    title: details?.title ?? part.hit.title,
    date: details?.date ?? part.date,
    posterUrl: details?.posterUrl ?? part.hit.posterUrl,
    description: details?.description,
    episodeCount: season?.total,
    episodes: season?.episodes ?? const [],
    reference: {'source': part.hit.source, 'id': part.hit.id},
    own: {
      if (details != null && details.ratings.isNotEmpty)
        'ratings': details.ratings,
      'ageRating': ?details?.ageRating,
      'episodeRuntime': ?details?.episodeRuntime,
    },
  );
}

/// Cards for the other parts of a franchise: one cycle, unwatched, each
/// filled from its own page in the source. A part that fails gets what the
/// franchise told about it.
Future<List<LibraryItem>> mediaFranchiseItems(
  MediaLibrary library,
  List<(MediaOnlinePart, int)> parts, {
  required String cycle,
  required String? seriesId,
  Map? franchise,
  required String? tmdbToken,
  void Function(int done, int total)? progress,
  http.Client? client,
}) async {
  final own = client ?? mediaOnlineHttpClient();
  try {
    final catalog = MediaOnlineCatalog(own, tmdbToken: tmdbToken);
    final found = await catalog.partDetails([
      for (final (part, _) in parts) part,
    ], progress: (done) => progress?.call(done, parts.length * 2));
    final items = <LibraryItem>[];
    for (final (i, (part, index)) in parts.indexed) {
      final details = found[i];
      final type = details?.type ?? part.hit.type;
      String? cover;
      try {
        cover = details == null
            ? await _posterFrom(library, own, part.hit.posterUrl)
            : await downloadMediaOnlinePoster(
                library,
                details,
                season: details.seasons.isEmpty ? null : 1,
                client: own,
              );
      } catch (_) {
        // A part without a poster is still a part of the cycle.
      }
      progress?.call(parts.length + i + 1, parts.length * 2);
      items.add(
        mediaLibraryItem(type, {
          ...mediaDraftValues(type, status: mediaUnwatchedStatus),
          if (details != null)
            ...details.cardValues(season: details.seasons.isEmpty ? null : 1)
          else ...{
            'year': ?part.hit.year,
            'releaseDate': ?part.date,
            'originalTitle': part.hit.originalTitle,
            'pepehub_online': {'source': part.hit.source, 'id': part.hit.id},
          },
          'title': (details?.title ?? '').isNotEmpty
              ? details!.title
              : part.hit.title,
          'series': cycle,
          'seriesIndex': index,
          'pepehub_series_id': ?seriesId,
          'pepehub_franchise': ?franchise,
          'cover': cover == null ? null : 'pepehub-cover:$cover',
        }),
      );
    }
    return items;
  } finally {
    if (client == null) own.close();
  }
}

Future<String?> _posterFrom(
  MediaLibrary library,
  http.Client client,
  String? url,
) async {
  final store = library.covers;
  if (store == null || url == null) return null;
  return CoverSync.referenceHash(
    'pepehub-cover:${await store.upload(await downloadMediaPoster(client, url))}',
  );
}

/// Re-reads a card's work from the source it was filled from and writes the
/// news into it: episodes, counts, cast. The user's own outcome, rating,
/// dates and notes stay.
Future<LibraryItem> refreshMediaOnline(
  MediaLibrary library,
  LibraryItem item, {
  http.Client? client,
}) async {
  // Asking takes seconds: only the news go into the card as it is by now.
  final news = await fetchMediaOnlineNews(library, item, client: client);
  return await library.edit(item.id, news) ?? item;
}

/// Asks the source of [item]; the answer is what [refreshMediaOnline]
/// changes in the card.
Future<Map<String, dynamic> Function(LibraryItem)> fetchMediaOnlineNews(
  MediaLibrary library,
  LibraryItem item, {
  http.Client? client,
}) async {
  final reference = item.values['pepehub_online'];
  if (reference is! Map) {
    throw const MediaOnlineException('Карточка не заполнялась из интернета');
  }
  final own = client ?? mediaOnlineHttpClient();
  try {
    final token = await readMediaTmdbToken(library.local);
    final details = await MediaOnlineCatalog(
      own,
      tmdbToken: token,
    ).refresh(reference, item.mediaType);
    // A season taken from a franchise is a work of its own in the source,
    // kept without a number: its only season is the one.
    final season =
        (reference['season'] as num?)?.toInt() ??
        (details.type != 'movie' && details.seasons.length == 1
            ? details.seasons.single.number
            : null);
    final fresh = details.cardValues(season: season);
    bool empty(Object? value) =>
        value == null ||
        (value is List ? value.isEmpty : '$value'.trim().isEmpty);
    final aired = season == null ? null : details.season(season)?.airedCount;
    return (live) => {
      for (final entry in fresh.entries)
        // New episodes change the count; anything else the user wrote stays.
        if (mediaOnlineOnlyKeys.contains(entry.key) ||
            entry.key == 'total' ||
            empty(live.values[entry.key]))
          entry.key: entry.value,
      // Earlier versions kept the episodes out so far as the total.
      if (!fresh.containsKey('total') &&
          aired != null &&
          (num.tryParse('${live.value('total') ?? ''}') ?? aired + 1) <= aired)
        'total': null,
    };
  } finally {
    if (client == null) own.close();
  }
}
