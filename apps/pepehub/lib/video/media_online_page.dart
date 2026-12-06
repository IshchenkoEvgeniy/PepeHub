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
  late final http.Client client = widget.client ?? mediaOnlineHttpClient();
  late String type = widget.type == 'course' ? 'movie' : widget.type;
  String? token;
  Set<String> sources = {};
  List<MediaOnlineHit> hits = const [];
  Map<String, String> failures = const {};
  bool busy = false, searched = false;
  int generation = 0;

  MediaOnlineCatalog get catalog =>
      MediaOnlineCatalog(client, tmdbToken: token);

  @override
  void initState() {
    super.initState();
    readMediaTmdbToken(widget.library.local).then((value) {
      if (!mounted) return;
      setState(() {
        token = value;
        sources = catalog.sourcesFor(type);
      });
      if (query.text.isNotEmpty) _search();
    });
  }

  @override
  void dispose() {
    generation++;
    query.dispose();
    if (widget.client == null) client.close();
    super.dispose();
  }

  Future<void> _search() async {
    if (query.text.trim().isEmpty || sources.isEmpty) return;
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
                TextField(
                  key: const ValueKey('media-online-query'),
                  controller: query,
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
                            : (_) => setState(() {
                                type = kind;
                                sources = catalog.sourcesFor(kind);
                                hits = const [];
                                searched = false;
                              }),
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
                              }),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Запрос с названием уходит выбранным каталогам. Выбранные '
                  'данные и постер сохраняются в карточке.',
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
Future<int?> chooseMediaOnlineSeason(
  BuildContext context,
  MediaOnlineDetails details, {
  int? preferred,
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
  'pepehub_online',
};

/// Re-reads a card's work from the source it was filled from and writes the
/// news into it: episodes, counts, cast. The user's own outcome, rating,
/// dates and notes stay.
Future<LibraryItem> refreshMediaOnline(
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
    final season = (reference['season'] as num?)?.toInt();
    final fresh = details.cardValues(season: season);
    bool empty(Object? value) =>
        value == null ||
        (value is List ? value.isEmpty : '$value'.trim().isEmpty);
    final values = <String, dynamic>{...item.values};
    for (final entry in fresh.entries) {
      // New episodes change the count; anything else the user wrote stays.
      if (mediaOnlineOnlyKeys.contains(entry.key) ||
          entry.key == 'total' ||
          empty(values[entry.key])) {
        values[entry.key] = entry.value;
      }
    }
    return await library.save(
      personalLibraryItem(item.id, item.mediaType, values),
    );
  } finally {
    if (client == null) own.close();
  }
}
