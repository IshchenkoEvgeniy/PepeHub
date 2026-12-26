import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../diagnostics/user_message.dart';
import '../library/library_dates.dart';
import '../library/library_features.dart';
import '../library/metadata_values.dart';
import '../library/models.dart';
import '../library/personal_library.dart';
import '../ui/shelf_components.dart';
import 'media_editor_page.dart';
import 'media_episodes.dart';
import 'media_franchise.dart';
import 'media_library.dart';
import 'media_library_filters.dart';
import 'media_library_page.dart';
import 'media_online.dart';
import 'media_online_page.dart';
import 'media_score_picker.dart';
import 'media_series_editor_page.dart';

/// Opens the files of a linked video item, if this device has them.
typedef MediaOpenFiles = Future<void> Function(MediaLibraryLink link);

Future<LibraryItem?> openMediaEditor(
  BuildContext context,
  MediaLibrary library,
  LibraryItem item, {
  bool isNew = false,
  MediaLibraryLink? link,
}) => Navigator.push<LibraryItem>(
  context,
  MaterialPageRoute(
    builder: (_) =>
        MediaEditorPage(library: library, item: item, isNew: isNew, link: link),
  ),
);

String _date(Object? value) {
  final date = libraryDate(value);
  return date == null
      ? ''
      : '${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}.${date.year}';
}

/// «Фильм · 2010 · Кристофер Нолан».
String mediaSubtitle(LibraryItem item) => [
  mediaLibraryTypes[item.mediaType] ?? item.mediaType,
  ?mediaYear(item)?.toString(),
  if (metadataStrings(item.value('author')).isNotEmpty)
    metadataStrings(item.value('author')).take(2).join(', '),
].join(' · ');

/// One film, season or course: everything the card holds and its actions.
class MediaWorkPage extends StatelessWidget {
  final MediaLibrary library;
  final String id;
  final MediaOpenFiles? openFiles;
  const MediaWorkPage({
    super.key,
    required this.library,
    required this.id,
    this.openFiles,
  });

  Future<void> _run(
    BuildContext context,
    Future<void> Function() action,
  ) async {
    try {
      await action();
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(describeError(e))));
      }
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: library,
    builder: (context, _) {
      final entry = library.byId(id);
      if (entry == null) {
        return Scaffold(
          appBar: AppBar(),
          body: const Center(child: Text('Карточка удалена')),
        );
      }
      final item = entry.item;
      final palette = ShelfPalette.of(context);
      final status = mediaStatus(item);
      final planned = status == mediaPlannedStatus;
      final deleted = isLibraryDeleted(item);
      final cycle = '${item.value('series') ?? ''}'.trim();
      final total = num.tryParse('${item.value('total') ?? ''}');
      final progress = num.tryParse('${item.value('progress') ?? ''}');
      final rewatches = libraryRereads(item);
      final genres = metadataStrings(item.value('genre'));
      final notes = '${item.value('notes') ?? ''}'.trim();
      final original = mediaOriginalTitle(item);
      final description = '${item.values['description'] ?? ''}'.trim();
      final country = '${item.values['country'] ?? ''}'.trim();
      final cast = metadataStrings(item.values['cast']);
      final episodes = mediaEpisodes(item.values);
      final source = mediaOnlineSummary(item.values);
      final ratings = mediaOnlineRatings(item.values);
      final imdb = '${item.values['imdbId'] ?? ''}'.trim();
      final network = '${item.values['network'] ?? ''}'.trim();
      final runtime = num.tryParse('${item.values['episodeRuntime'] ?? ''}');
      final age = '${item.values['ageRating'] ?? ''}'.trim();
      Widget fact(String label, String value) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 150,
              child: Text(label, style: TextStyle(color: palette.muted)),
            ),
            Expanded(child: Text(value)),
          ],
        ),
      );
      void browse(String title, MediaLibraryFilter filter) =>
          Navigator.push<void>(
            context,
            MaterialPageRoute(
              builder: (_) => MediaFilteredLibraryPage(
                library: library,
                filter: filter,
                title: title,
                openFiles: openFiles,
              ),
            ),
          );
      // Each value opens the library filtered by it.
      Widget linked(
        String label,
        List<String> values,
        MediaLibraryFilter Function(String value) filterFor,
      ) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 150,
              child: Text(label, style: TextStyle(color: palette.muted)),
            ),
            Expanded(
              child: Wrap(
                spacing: 4,
                runSpacing: 2,
                children: [
                  for (final (i, value) in values.indexed)
                    InkWell(
                      key: ValueKey('media-work-link:$label:$value'),
                      borderRadius: BorderRadius.circular(4),
                      onTap: () => browse(value, filterFor(value)),
                      child: Text(
                        i < values.length - 1 ? '$value,' : value,
                        style: TextStyle(
                          color: palette.accent,
                          decoration: TextDecoration.underline,
                          decorationColor: palette.accent.withValues(alpha: .4),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
      List<String> split(String value) => [
        for (final part in value.split(','))
          if (part.trim().isNotEmpty) part.trim(),
      ];
      return Scaffold(
        appBar: AppBar(
          title: Text(
            mediaDisplayTitle(item),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
            if (!deleted)
              IconButton(
                key: const ValueKey('media-work-pin'),
                tooltip: isMediaPinned(item) ? 'Открепить' : 'Закрепить вверху',
                onPressed: () => _run(
                  context,
                  () => library.setPinned(
                    library.pinGroup(item),
                    !isMediaPinned(item),
                  ),
                ),
                icon: Icon(
                  isMediaPinned(item)
                      ? Icons.push_pin
                      : Icons.push_pin_outlined,
                ),
              ),
            if (!deleted)
              IconButton(
                key: const ValueKey('media-work-edit'),
                tooltip: 'Редактировать',
                onPressed: () => openMediaEditor(context, library, item),
                icon: const Icon(Icons.edit_outlined),
              ),
            PopupMenuButton<String>(
              key: const ValueKey('media-work-menu'),
              tooltip: 'Ещё',
              onSelected: (action) => _run(context, () async {
                switch (action) {
                  case 'rewatch':
                    await library.rewatch(id);
                  case 'delete':
                    await library.delete([id]);
                    if (context.mounted) Navigator.pop(context);
                  case 'restore':
                    await library.restore([id]);
                  case 'franchise':
                    if (context.mounted) {
                      await editMediaFranchise(
                        context,
                        library,
                        MediaFranchiseMember(mediaDisplayTitle(item), [entry]),
                      );
                    }
                }
              }),
              itemBuilder: (_) => [
                if (!deleted && status == 'finished')
                  const PopupMenuItem(
                    value: 'rewatch',
                    child: Text('Пересмотрел ещё раз'),
                  ),
                if (!deleted && cycle.isEmpty)
                  PopupMenuItem(
                    key: const ValueKey('media-work-franchise'),
                    value: 'franchise',
                    child: Text(
                      mediaFranchiseId(item) == null
                          ? 'Во франшизу…'
                          : 'Франшиза «${mediaFranchiseName(item)}»…',
                    ),
                  ),
                if (deleted)
                  const PopupMenuItem(
                    value: 'restore',
                    child: Text('Восстановить из корзины'),
                  )
                else
                  const PopupMenuItem(
                    value: 'delete',
                    child: Text('В корзину'),
                  ),
              ],
            ),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        MediaPoster(
                          path: library.coverPath(item),
                          type: item.mediaType,
                          width: 120,
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                mediaDisplayTitle(item),
                                style: Theme.of(context).textTheme.titleLarge,
                              ),
                              if (original.isNotEmpty)
                                Text(
                                  original,
                                  style: TextStyle(color: palette.muted),
                                ),
                              const SizedBox(height: 6),
                              Text(
                                mediaSubtitle(item),
                                style: TextStyle(color: palette.muted),
                              ),
                              const SizedBox(height: 10),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  Chip(label: Text(mediaStatusLabel(status))),
                                  if (libraryRating(item) != null)
                                    ActionChip(
                                      key: const ValueKey('media-work-rating'),
                                      tooltip: 'Изменить оценку',
                                      avatar: const Icon(
                                        Icons.star_rounded,
                                        size: 18,
                                      ),
                                      label: Text(mediaRatingText(item)!),
                                      onPressed: deleted
                                          ? null
                                          : () => rateMediaCards(
                                              context,
                                              library,
                                              [id],
                                              title: mediaDisplayTitle(item),
                                              current: libraryRating(item),
                                            ),
                                    )
                                  else if (!planned &&
                                      !deleted &&
                                      status != mediaUnwatchedStatus)
                                    ActionChip(
                                      key: const ValueKey('media-work-rating'),
                                      avatar: const Icon(
                                        Icons.star_border_rounded,
                                        size: 18,
                                      ),
                                      label: const Text('Оценить'),
                                      onPressed: () => rateMediaCards(
                                        context,
                                        library,
                                        [id],
                                        title: mediaDisplayTitle(item),
                                      ),
                                    ),
                                  if (rewatches > 0)
                                    Chip(
                                      label: Text('Пересмотров: $rewatches'),
                                    ),
                                  for (final MapEntry(:key, :value)
                                      in ratings.entries)
                                    Chip(
                                      key: ValueKey('media-work-rating:$key'),
                                      visualDensity: VisualDensity.compact,
                                      label: Text(
                                        '${mediaOnlineSources[key] ?? key} '
                                        '${value.toStringAsFixed(1)}',
                                      ),
                                    ),
                                  if (age.isNotEmpty)
                                    Chip(
                                      visualDensity: VisualDensity.compact,
                                      label: Text(age),
                                    ),
                                  if (RegExp(r'^tt\d+$').hasMatch(imdb))
                                    ActionChip(
                                      key: const ValueKey('media-work-imdb'),
                                      visualDensity: VisualDensity.compact,
                                      avatar: const Icon(
                                        Icons.open_in_new,
                                        size: 16,
                                      ),
                                      label: const Text('IMDb'),
                                      onPressed: () => launchUrl(
                                        Uri.https(
                                          'www.imdb.com',
                                          '/title/$imdb/',
                                        ),
                                        mode: LaunchMode.externalApplication,
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              if (planned && !deleted)
                                FilledButton.icon(
                                  key: const ValueKey('media-work-watched'),
                                  onPressed: () => openMediaEditor(
                                    context,
                                    library,
                                    item.withValues({
                                      ...item.values,
                                      'status': 'finished',
                                      'endDate': _today(),
                                    }),
                                  ),
                                  icon: const Icon(Icons.check),
                                  label: const Text('Посмотрел'),
                                ),
                              if (openFiles != null && !deleted)
                                FutureBuilder<MediaLibraryLink?>(
                                  future: library.link(id),
                                  builder: (context, snapshot) {
                                    final link = snapshot.data;
                                    if (link == null) {
                                      return const SizedBox.shrink();
                                    }
                                    return TextButton.icon(
                                      onPressed: () => openFiles!(link),
                                      icon: const Icon(Icons.folder_open),
                                      label: const Text('Открыть файлы'),
                                    );
                                  },
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    if (total != null && total > 0 && progress != null) ...[
                      LinearProgressIndicator(
                        value: (progress / total).clamp(0, 1).toDouble(),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        item.mediaType == 'movie'
                            ? 'Просмотрено ${progress.round()} из ${total.round()} мин'
                            : 'Просмотрено ${progress.round()} из ${total.round()} ${mediaUnitLabel(item.mediaType)}',
                        style: TextStyle(color: palette.muted),
                      ),
                      const SizedBox(height: 16),
                    ],
                    if (mediaNextEpisode(item) case final next?)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: 16),
                          child: OutlinedButton.icon(
                            key: const ValueKey('media-work-add-episode'),
                            onPressed: () =>
                                addMediaEpisode(context, library, item),
                            icon: const Icon(Icons.plus_one),
                            label: Text(
                              item.mediaType == 'course'
                                  ? 'Пройден урок $next'
                                  : 'Просмотрена серия $next',
                            ),
                          ),
                        ),
                      ),
                    if (cycle.isNotEmpty)
                      Card(
                        margin: const EdgeInsets.only(bottom: 16),
                        child: ListTile(
                          leading: Icon(mediaTypeIcon(item.mediaType)),
                          title: Text(cycle),
                          subtitle: Text(
                            '${library.cycle(librarySeriesKey(item)).length} в цикле',
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => Navigator.push<void>(
                            context,
                            MaterialPageRoute(
                              builder: (_) => MediaCyclePage(
                                library: library,
                                cycleKey: librarySeriesKey(item),
                                openFiles: openFiles,
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (_date(item.value('startDate')).isNotEmpty)
                      fact('Начали смотреть', _date(item.value('startDate'))),
                    if (_date(item.value('endDate')).isNotEmpty)
                      fact(
                        status == 'finished' ? 'Досмотрели' : 'Последний раз',
                        _date(item.value('endDate')),
                      ),
                    if (genres.isNotEmpty)
                      linked(
                        'Жанры',
                        genres,
                        (g) => MediaLibraryFilter(genres: {g.toLowerCase()}),
                      ),
                    if (metadataStrings(item.value('author')).isNotEmpty)
                      linked(
                        mediaCreatorLabel(item.mediaType),
                        metadataStrings(item.value('author')),
                        (p) => MediaLibraryFilter(people: {p}),
                      ),
                    if (network.isNotEmpty &&
                        network !=
                            metadataStrings(item.value('author')).join(', '))
                      linked(
                        item.mediaType == 'movie' ? 'Студия' : 'Канал',
                        split(network),
                        (n) => MediaLibraryFilter(networks: {n.toLowerCase()}),
                      ),
                    if (runtime != null && runtime > 0)
                      fact('Длительность серии', '${runtime.round()} мин'),
                    if (country.isNotEmpty)
                      linked(
                        'Страна',
                        split(country),
                        (c) => MediaLibraryFilter(countries: {c.toLowerCase()}),
                      ),
                    if (_date(item.values['releaseDate']).isNotEmpty)
                      fact('Дата выхода', _date(item.values['releaseDate'])),
                    if (description.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        'Описание',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      const SizedBox(height: 6),
                      SelectableText(description),
                    ],
                    if (cast.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        item.mediaType == 'anime' ? 'Персонажи' : 'В ролях',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      const SizedBox(height: 6),
                      for (final line in cast)
                        InkWell(
                          key: ValueKey('media-work-cast:$line'),
                          onTap: () => browse(
                            mediaPersonName(line),
                            MediaLibraryFilter(people: {mediaPersonName(line)}),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 3),
                            child: Text.rich(
                              TextSpan(
                                children: [
                                  TextSpan(
                                    text: mediaPersonName(line),
                                    style: TextStyle(color: palette.accent),
                                  ),
                                  if (line.contains(' — '))
                                    TextSpan(
                                      text:
                                          ' — ${line.split(' — ').skip(1).join(' — ')}',
                                      style: TextStyle(color: palette.muted),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                    if (episodes.isNotEmpty)
                      Padding(
                        // Rows above come and go as episodes are ticked
                        // («Начали смотреть»): the key keeps it open.
                        key: const ValueKey('media-work-episode-list'),
                        padding: const EdgeInsets.only(top: 12),
                        child: _EpisodeList(
                          episodes: episodes,
                          watched: mediaWatchedEpisodeSet(item),
                          onMark: planned || deleted
                              ? null
                              : (watched) => markMediaEpisodes(
                                  context,
                                  library,
                                  item,
                                  watched,
                                ),
                        ),
                      ),
                    if (source != null && !deleted)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 8,
                          children: [
                            Text(
                              source,
                              style: TextStyle(color: palette.muted),
                            ),
                            _OnlineRefreshButton(library: library, item: item),
                          ],
                        ),
                      ),
                    if (notes.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        planned ? 'Заметка' : 'Впечатления',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      const SizedBox(height: 6),
                      SelectableText(notes),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    },
  );

  static String _today() {
    final now = DateTime.now();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }
}

/// A season's episodes with their air dates; the watched ones ticked. A tap
/// ticks or unticks one; a long press ticks every one up to it.
class _EpisodeList extends StatelessWidget {
  final List<MediaOnlineEpisode> episodes;
  final Set<int> watched;
  final ValueChanged<Set<int>>? onMark;
  const _EpisodeList({
    required this.episodes,
    required this.watched,
    this.onMark,
  });
  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final today = DateTime.now();
    final upcoming = episodes.where((e) {
      final date = DateTime.tryParse(e.date ?? '');
      return date != null && date.isAfter(today);
    }).length;
    final seen = episodes.where((e) => watched.contains(e.number)).length;
    return Card(
      margin: EdgeInsets.zero,
      child: ExpansionTile(
        key: const ValueKey('media-work-episodes'),
        leading: const Icon(Icons.format_list_numbered),
        title: Text('Серии: ${episodes.length}'),
        subtitle: Text(
          [
            'просмотрено $seen',
            if (upcoming > 0) 'ещё не вышло: $upcoming',
            if (onMark != null) 'нажмите на серию, чтобы отметить',
          ].join(' · '),
        ),
        children: [
          for (final episode in episodes)
            ListTile(
              key: ValueKey('media-episode:${episode.number}'),
              dense: true,
              onTap: onMark == null
                  ? null
                  : () => onMark!(
                      watched.contains(episode.number)
                          ? ({...watched}..remove(episode.number))
                          : {...watched, episode.number},
                    ),
              onLongPress: onMark == null
                  ? null
                  : () => onMark!({
                      ...watched,
                      for (final e in episodes)
                        if (e.number <= episode.number) e.number,
                    }),
              leading: Icon(
                watched.contains(episode.number)
                    ? Icons.check_circle
                    : Icons.radio_button_unchecked,
                size: 18,
                color: watched.contains(episode.number)
                    ? palette.accent
                    : palette.muted,
              ),
              title: Text(
                [
                  '${episode.number}.',
                  if (episode.title.isNotEmpty) episode.title,
                ].join(' '),
              ),
              trailing: episode.date == null
                  ? null
                  : Text(
                      _date(episode.date),
                      style: TextStyle(color: palette.muted),
                    ),
            ),
        ],
      ),
    );
  }
}

/// Makes [watched] the watched episodes of [item]; tells when that finished
/// the season or took it back, with «Вернуть».
Future<void> markMediaEpisodes(
  BuildContext context,
  MediaLibrary library,
  LibraryItem item,
  Set<int> watched,
) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    final before = mediaStatus(item);
    final previous = await library.markEpisodes(
      item.id,
      watched,
      seen: mediaWatchedEpisodeSet(item),
    );
    if (previous == null) return;
    final after = library.byId(item.id)?.item;
    if (after == null) return;
    _episodeOutcome(messenger, library, item.id, previous, before, after);
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(describeError(e))));
  }
}

/// «+1 серия»: ticks the next episode of [item] and says which one.
Future<void> addMediaEpisode(
  BuildContext context,
  MediaLibrary library,
  LibraryItem item,
) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    final before = mediaStatus(item);
    final previous = await library.addEpisode(item.id);
    final next = previous?.added.firstOrNull;
    if (previous == null || next == null) return;
    final after = library.byId(item.id)?.item;
    if (after == null) return;
    if (!_episodeOutcome(
      messenger,
      library,
      item.id,
      previous,
      before,
      after,
    )) {
      final title = mediaDisplayTitle(item);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            key: const ValueKey('media-episode-added'),
            persist: false,
            duration: const Duration(seconds: 4),
            content: Text(
              item.mediaType == 'course'
                  ? '$title: урок $next пройден'
                  : '$title: серия $next просмотрена',
            ),
            action: SnackBarAction(
              label: 'Вернуть',
              onPressed: () => library.undoEpisodes(item.id, previous),
            ),
          ),
        );
    }
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(describeError(e))));
  }
}

/// A season finished or reopened by its episodes: says so, with
/// «Вернуть». False when the outcome did not change.
bool _episodeOutcome(
  ScaffoldMessengerState messenger,
  MediaLibrary library,
  String id,
  MediaEpisodeEdit previous,
  String before,
  LibraryItem after,
) {
  final now = mediaStatus(after);
  // Starting to watch is no news: the episode ticked says enough.
  if (now == before || now == mediaWatchingStatus) return false;
  final title = mediaDisplayTitle(after);
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        key: const ValueKey('media-episode-outcome'),
        persist: false,
        duration: const Duration(seconds: 6),
        content: Text(
          now == 'finished'
              ? 'Все серии отмечены: «$title» просмотрено'
              : '«$title»: ${mediaStatusLabel(now).toLowerCase()}',
        ),
        action: SnackBarAction(
          label: 'Вернуть',
          onPressed: () => library.undoEpisodes(id, previous),
        ),
      ),
    );
  return true;
}

/// Your rating of [ids], or of the whole series [cycleKey], picked from
/// 1–10.
Future<void> rateMediaCards(
  BuildContext context,
  MediaLibrary library,
  List<String> ids, {
  required String title,
  num? current,
  String? cycleKey,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final picked = await showDialog<({num? score})>(
    context: context,
    builder: (context) => AlertDialog(
      key: const ValueKey('media-rating-dialog'),
      title: Text(cycleKey == null ? 'Ваша оценка' : 'Оценка сериала'),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 12),
            MediaScorePicker(
              value: current,
              onPicked: (score) =>
                  Navigator.pop(context, (score: score as num?)),
            ),
            if (cycleKey != null) ...[
              const SizedBox(height: 12),
              Text(
                'Оценка всего сериала. Оценки сезонов не меняются.',
                style: TextStyle(color: ShelfPalette.of(context).muted),
              ),
            ],
          ],
        ),
      ),
      actions: [
        if (current != null)
          TextButton(
            key: const ValueKey('media-rate-clear'),
            onPressed: () => Navigator.pop(context, (score: null)),
            child: const Text('Без оценки'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
      ],
    ),
  );
  if (picked == null) return;
  try {
    if (cycleKey != null) {
      await library.setCycleRating(cycleKey, picked.score);
    } else {
      await library.setRating(ids, picked.score);
    }
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(describeError(e))));
  }
}

/// Re-reads the card from its source: new episodes, updated counts.
class _OnlineRefreshButton extends StatefulWidget {
  final MediaLibrary library;
  final LibraryItem item;
  const _OnlineRefreshButton({required this.library, required this.item});
  @override
  State<_OnlineRefreshButton> createState() => _OnlineRefreshButtonState();
}

class _OnlineRefreshButtonState extends State<_OnlineRefreshButton> {
  bool busy = false;

  Future<void> _refresh() async {
    setState(() => busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await refreshMediaOnline(widget.library, widget.item);
      messenger.showSnackBar(
        const SnackBar(content: Text('Данные карточки обновлены')),
      );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(describeError(e))));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => TextButton.icon(
    key: const ValueKey('media-work-online-refresh'),
    onPressed: busy ? null : _refresh,
    icon: busy
        ? const SizedBox.square(
            dimension: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : const Icon(Icons.refresh),
    label: const Text('Обновить из интернета'),
  );
}

/// Seasons (or parts) of one cycle in order, unwatched ones included.
class MediaCyclePage extends StatelessWidget {
  final MediaLibrary library;
  final String cycleKey;
  final MediaOpenFiles? openFiles;
  const MediaCyclePage({
    super.key,
    required this.library,
    required this.cycleKey,
    this.openFiles,
  });

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: library,
    builder: (context, _) {
      final parts = library.cycle(cycleKey);
      final palette = ShelfPalette.of(context);
      if (parts.isEmpty) {
        return Scaffold(
          appBar: AppBar(),
          body: const Center(child: Text('В цикле не осталось карточек')),
        );
      }
      final first = parts.first.item;
      final name = '${first.value('series') ?? ''}'.trim();
      final watched = parts
          .where((e) => mediaStatus(e.item) == 'finished')
          .length;
      final ratings = [for (final e in parts) ?libraryRating(e.item)];
      final average = ratings.isEmpty
          ? null
          : ratings.reduce((a, b) => a + b) / ratings.length;
      final indexes = [
        for (final e in parts)
          ?num.tryParse('${e.item.value('seriesIndex') ?? ''}'),
      ];
      final next = indexes.isEmpty
          ? 1
          : indexes.reduce((a, b) => a > b ? a : b).floor() + 1;
      return Scaffold(
        appBar: AppBar(
          title: Text(name),
          actions: [
            IconButton(
              key: const ValueKey('media-cycle-edit'),
              tooltip: 'Изменить сериал',
              onPressed: () => Navigator.push<bool>(
                context,
                MaterialPageRoute(
                  builder: (_) => MediaSeriesEditorPage(
                    library: library,
                    cycleKey: cycleKey,
                  ),
                ),
              ),
              icon: const Icon(Icons.edit_outlined),
            ),
            PopupMenuButton<String>(
              key: const ValueKey('media-cycle-menu'),
              tooltip: 'Ещё',
              onSelected: (action) => switch (action) {
                'extend' => extendMediaCycle(context, library, cycleKey),
                _ => editMediaFranchise(
                  context,
                  library,
                  MediaFranchiseMember(
                    name,
                    library.cycle(cycleKey),
                    cycle: true,
                  ),
                ),
              },
              itemBuilder: (_) => [
                const PopupMenuItem(
                  key: ValueKey('media-cycle-extend'),
                  value: 'extend',
                  child: Text('Дополнить из франшизы'),
                ),
                PopupMenuItem(
                  key: const ValueKey('media-cycle-franchise'),
                  value: 'franchise',
                  child: Text(
                    mediaFranchiseId(first) == null
                        ? 'Во франшизу…'
                        : 'Франшиза «${mediaFranchiseName(first)}»…',
                  ),
                ),
              ],
            ),
          ],
        ),
        floatingActionButton: FloatingActionButton.extended(
          key: const ValueKey('media-cycle-add'),
          onPressed: () => openMediaEditor(
            context,
            library,
            mediaLibraryItem(first.mediaType, {
              ...mediaDraftValues(
                first.mediaType,
                status: mediaUnwatchedStatus,
              ),
              'title': mediaPartLabel(first.mediaType, next),
              'series': name,
              'seriesIndex': next,
              'pepehub_series_id': first.values['pepehub_series_id'],
              'author': first.value('author'),
              'genre': first.value('genre'),
              'cover': first.value('cover'),
              'pepehub_franchise': ?library.cycleDefaults(
                cycleKey,
              )['pepehub_franchise'],
            }),
            isNew: true,
          ),
          icon: const Icon(Icons.add),
          label: Text(
            first.mediaType == 'series' || first.mediaType == 'anime'
                ? 'Добавить сезон'
                : 'Добавить часть',
          ),
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
          children: [
            Text(
              [
                mediaLibraryTypes[first.mediaType] ?? '',
                'просмотрено $watched из ${parts.length}',
                if (average != null)
                  'средняя оценка сезонов ${average.toStringAsFixed(1)}',
              ].join(' · '),
              style: TextStyle(color: palette.muted),
            ),
            if (parts.any((e) => mediaCanRate(e.item))) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: ActionChip(
                  key: const ValueKey('media-cycle-rating'),
                  avatar: Icon(
                    mediaSeriesRating(parts) == null
                        ? Icons.star_border_rounded
                        : Icons.star_rounded,
                    size: 18,
                  ),
                  label: Text(switch (mediaSeriesRating(parts)) {
                    final score? => 'Оценка сериала: ${mediaScoreText(score)}',
                    null => 'Оценить сериал целиком',
                  }),
                  onPressed: () => rateMediaCards(
                    context,
                    library,
                    const [],
                    title: name,
                    current: mediaSeriesRating(parts),
                    cycleKey: cycleKey,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 12),
            for (final entry in parts)
              Builder(
                builder: (context) {
                  final add = mediaAddEpisodeAction(
                    context,
                    library,
                    entry.item,
                  );
                  return MediaLibraryRow(
                    library: library,
                    item: entry.item,
                    title: mediaPartTitle(entry.item),
                    onAddEpisode: add?.run,
                    addEpisodeLabel: add?.label,
                    onRate: mediaCanRate(entry.item)
                        ? () => rateMediaCards(
                            context,
                            library,
                            [entry.item.id],
                            title: mediaDisplayTitle(entry.item),
                            current: libraryRating(entry.item),
                          )
                        : null,
                    onTap: () => Navigator.push<void>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => MediaWorkPage(
                          library: library,
                          id: entry.item.id,
                          openFiles: openFiles,
                        ),
                      ),
                    ),
                  );
                },
              ),
          ],
        ),
      );
    },
  );
}

/// The rating as a number («9», «8.5»); a star icon goes next to it.
String? mediaRatingText(LibraryItem item) {
  final rating = libraryRating(item);
  if (rating == null) return null;
  return mediaScoreText(rating);
}

/// «Сезон 2» or «Сезон 2 · Тёмная сторона» inside its cycle.
String mediaPartTitle(LibraryItem item) {
  final index = num.tryParse('${item.value('seriesIndex') ?? ''}');
  final part = index == null ? null : mediaPartLabel(item.mediaType, index);
  final title = item.title.trim();
  if (part == null) return title;
  return title == part || title == 'Без названия' || title.isEmpty
      ? part
      : '$part · $title';
}

/// A row of the library list, a cycle page or the trash.
class MediaLibraryRow extends StatelessWidget {
  final MediaLibrary library;
  final LibraryItem item;
  final String? title, subtitle;
  final VoidCallback? onTap, onLongPress;
  final Widget? trailing;

  /// A cycle row names its average in [subtitle] instead.
  final bool showRating;

  /// Selection mode: whether the row is chosen; null outside it.
  final bool? selected;

  /// A poster tile of the grid view instead of a list row.
  final bool tile;

  /// A cycle's tile names its size on the poster: «3 сезона».
  final String? badge;

  /// Episodes aired lately and not watched yet.
  final int fresh;

  /// «+1 серия» on the row, and what its tooltip says; null without it.
  final VoidCallback? onAddEpisode;
  final String? addEpisodeLabel;

  /// Changes the rating from the row; null keeps it plain text.
  final VoidCallback? onRate;

  /// A rating shown instead of the card's: a series rated as a whole.
  final String? ratingText;

  /// Pinned to the top of the library list: marked with a pin.
  final bool pinned;
  const MediaLibraryRow({
    super.key,
    required this.library,
    required this.item,
    this.title,
    this.subtitle,
    this.onTap,
    this.onLongPress,
    this.trailing,
    this.showRating = true,
    this.selected,
    this.tile = false,
    this.badge,
    this.fresh = 0,
    this.onAddEpisode,
    this.addEpisodeLabel,
    this.onRate,
    this.ratingText,
    this.pinned = false,
  });

  Widget _tile(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final rating = ratingText ?? (showRating ? mediaRatingText(item) : null);
    final status = mediaStatus(item);
    final year = mediaYear(item);
    return Material(
      color: selected == true ? palette.selected : Colors.transparent,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        key: ValueKey('media-row:${item.id}'),
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LayoutBuilder(
                builder: (context, bounds) => Stack(
                  children: [
                    MediaPoster(
                      path: library.coverPath(item),
                      type: item.mediaType,
                      width: bounds.maxWidth,
                    ),
                    if (rating != null)
                      Positioned(
                        left: 6,
                        top: 6,
                        child: _PosterBadge(
                          icon: Icons.star_rounded,
                          text: rating,
                        ),
                      ),
                    if (badge != null)
                      Positioned(
                        left: 6,
                        bottom: 6,
                        child: _PosterBadge(text: badge!),
                      ),
                    if (fresh > 0)
                      Positioned(
                        right: 6,
                        bottom: 6,
                        child: _PosterBadge(
                          icon: Icons.fiber_new,
                          text: '+$fresh',
                        ),
                      ),
                    if (selected != null)
                      Positioned(
                        right: 0,
                        top: 0,
                        child: Checkbox(
                          value: selected,
                          onChanged: onTap == null ? null : (_) => onTap!(),
                        ),
                      )
                    else if (pinned)
                      const Positioned(
                        right: 6,
                        top: 6,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: Color(0xB8000000),
                            shape: BoxShape.circle,
                          ),
                          child: Padding(
                            padding: EdgeInsets.all(4),
                            child: Icon(
                              Icons.push_pin,
                              size: 14,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Text(
                title ?? mediaDisplayTitle(item),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
              Text(
                [
                  ?year?.toString(),
                  if (status != 'finished') mediaStatusLabel(status),
                ].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: palette.muted, fontSize: 11),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (tile) return _tile(context);
    final palette = ShelfPalette.of(context);
    final status = mediaStatus(item);
    final total = num.tryParse('${item.value('total') ?? ''}');
    final progress = num.tryParse('${item.value('progress') ?? ''}');
    final detail = [
      subtitle ?? mediaSubtitle(item),
      if (status != 'finished') mediaStatusLabel(status),
      if (item.mediaType != 'movie' &&
          total != null &&
          total > 0 &&
          progress != null &&
          status != 'finished')
        '${progress.round()}/${total.round()} ${mediaUnitLabel(item.mediaType)}',
      if (_date(item.value('endDate')).isNotEmpty && status == 'finished')
        _date(item.value('endDate')),
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: selected == true ? palette.selected : palette.panel,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          key: ValueKey('media-row:${item.id}'),
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          onLongPress: onLongPress,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Row(
              children: [
                if (selected != null)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Checkbox(
                      value: selected,
                      onChanged: onTap == null ? null : (_) => onTap!(),
                    ),
                  ),
                MediaPoster(
                  path: library.coverPath(item),
                  type: item.mediaType,
                  width: 44,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title ?? mediaDisplayTitle(item),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        detail,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: palette.muted, fontSize: 12),
                      ),
                      if (fresh > 0)
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Text(
                            fresh == 1
                                ? 'Вышла новая серия'
                                : 'Новых серий: $fresh',
                            key: ValueKey('media-row-fresh:${item.id}'),
                            style: TextStyle(
                              color: palette.accent,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (onAddEpisode != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: Tooltip(
                      message: addEpisodeLabel ?? '+1 серия',
                      child: OutlinedButton(
                        key: ValueKey('media-row-add-episode:${item.id}'),
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          minimumSize: const Size(0, 34),
                        ),
                        onPressed: onAddEpisode,
                        child: const Text('+1'),
                      ),
                    ),
                  ),
                if (ratingText ?? (showRating ? mediaRatingText(item) : null)
                    case final rating?)
                  Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: InkWell(
                      key: ValueKey('media-row-rating:${item.id}'),
                      borderRadius: BorderRadius.circular(8),
                      onTap: onRate,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 6,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.star_rounded,
                              size: 16,
                              color: palette.accent,
                            ),
                            const SizedBox(width: 2),
                            Text(
                              rating,
                              style: TextStyle(
                                color: palette.accent,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                else if (onRate != null)
                  IconButton(
                    key: ValueKey('media-row-rating:${item.id}'),
                    tooltip: 'Оценить',
                    visualDensity: VisualDensity.compact,
                    onPressed: onRate,
                    icon: Icon(
                      Icons.star_border_rounded,
                      size: 20,
                      color: palette.muted,
                    ),
                  ),
                if (pinned)
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: Icon(
                      Icons.push_pin,
                      key: ValueKey('media-row-pinned:${item.id}'),
                      size: 16,
                      color: palette.muted,
                    ),
                  ),
                ?trailing,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Deleted cards: restore or remove for good.
class MediaTrashPage extends StatelessWidget {
  final MediaLibrary library;
  const MediaTrashPage({super.key, required this.library});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: library,
    builder: (context, _) {
      final trash = library.trash;
      return Scaffold(
        appBar: AppBar(
          title: const Text('Корзина медиатеки'),
          actions: [
            if (trash.isNotEmpty)
              TextButton(
                onPressed: () async {
                  final sure = await showDialog<bool>(
                    context: context,
                    builder: (context) => AlertDialog(
                      title: const Text('Очистить корзину?'),
                      content: Text(
                        'Карточек: ${trash.length}. Их нельзя будет восстановить.',
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(context, false),
                          child: const Text('Отмена'),
                        ),
                        FilledButton(
                          onPressed: () => Navigator.pop(context, true),
                          child: const Text('Удалить'),
                        ),
                      ],
                    ),
                  );
                  if (sure == true) {
                    await library.purge(trash.map((e) => e.item.id));
                  }
                },
                child: const Text('Очистить'),
              ),
          ],
        ),
        body: trash.isEmpty
            ? const Center(child: Text('Корзина пуста'))
            : ListView.builder(
                padding: const EdgeInsets.all(16),
                itemCount: trash.length,
                itemBuilder: (context, i) {
                  final item = trash[i].item;
                  return MediaLibraryRow(
                    key: ValueKey(item.id),
                    library: library,
                    item: item,
                    trailing: IconButton(
                      tooltip: 'Восстановить',
                      onPressed: () => library.restore([item.id]),
                      icon: const Icon(Icons.restore),
                    ),
                  );
                },
              ),
      );
    },
  );
}

/// A small label on a poster: the rating, the number of seasons.
class _PosterBadge extends StatelessWidget {
  final IconData? icon;
  final String text;
  const _PosterBadge({required this.text, this.icon});
  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: .72),
      borderRadius: BorderRadius.circular(6),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: Colors.amber),
            const SizedBox(width: 2),
          ],
          Text(
            text,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 11,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    ),
  );
}

/// Episodes of a season watched: every aired one once it is marked
/// watched, whatever «Просмотрено серий» says; otherwise the ticked ones.
int mediaWatchedEpisodes(
  LibraryItem item,
  List<MediaOnlineEpisode> episodes, {
  DateTime? now,
}) => mediaWatchedEpisodeSet(item, now: now).length;

/// «+1 серия» of a card's row and what its tooltip says: the next episode
/// of a season or lesson of a course being watched. Null for films and
/// cards watched to the end.
({VoidCallback run, String label})? mediaAddEpisodeAction(
  BuildContext context,
  MediaLibrary library,
  LibraryItem item, {
  bool namePart = false,
}) {
  final next = mediaNextEpisode(item);
  if (next == null) return null;
  return (
    run: () => addMediaEpisode(context, library, item),
    label: [
      if (namePart) mediaPartTitle(item),
      item.mediaType == 'course'
          ? 'Урок $next пройден'
          : 'Серия $next просмотрена',
    ].join(': '),
  );
}

/// Whether a card's rating can be changed from its row: an outcome, not a
/// plan or a season not watched yet.
bool mediaCanRate(LibraryItem item) {
  final status = mediaStatus(item);
  return !isLibraryDeleted(item) &&
      status != mediaPlannedStatus &&
      status != mediaUnwatchedStatus;
}
