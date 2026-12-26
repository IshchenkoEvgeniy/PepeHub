import 'package:flutter/material.dart';

import '../data/repository.dart' show uuid;
import '../diagnostics/user_message.dart';
import '../library/library_features.dart';
import '../library/models.dart';
import '../ui/shelf_components.dart';
import 'media_library.dart';
import 'media_online.dart';
import 'media_online_page.dart';
import 'media_work_page.dart';

/// One row a franchise is made of: a series (all its seasons) or a single
/// card.
class MediaFranchiseMember {
  final String name;
  final List<LibraryEntry> entries;
  final bool cycle;
  const MediaFranchiseMember(this.name, this.entries, {this.cycle = false});

  LibraryItem get first => entries.first.item;
  Iterable<String> get ids => entries.map((e) => e.item.id);
  String? get franchise => mediaFranchiseId(first);
}

/// The library's rows that can join a franchise: every series and every
/// card outside a series, «Хочу посмотреть» and the trash aside.
List<MediaFranchiseMember> mediaFranchiseMembers(MediaLibrary library) => [
  for (final group in groupLibrarySeries(library.archive))
    if (group.isSeries)
      MediaFranchiseMember(group.name, group.entries, cycle: true)
    else
      for (final entry in group.entries)
        MediaFranchiseMember(mediaDisplayTitle(entry.item), [entry]),
];

/// Puts [member] (and the rows the user checks with it) into a franchise,
/// renames it, or takes the member out. Rows whose titles start alike are
/// offered checked: «Декстер», «Декстер: Новая кровь».
///
/// [whole]: opened from the franchise's own page, «remove» takes every
/// row out of it.
Future<void> editMediaFranchise(
  BuildContext context,
  MediaLibrary library,
  MediaFranchiseMember member, {
  bool whole = false,
}) async {
  final result = await showDialog<_FranchiseChoice>(
    context: context,
    builder: (_) =>
        _FranchiseEditDialog(library: library, member: member, whole: whole),
  );
  if (result == null) return;
  if (result.remove) {
    final id = member.franchise;
    await library.setFranchise(
      whole && id != null
          ? [for (final e in library.franchise(id)) e.item.id]
          : member.ids,
      null,
    );
    return;
  }
  final franchise = {'id': result.id, 'name': result.name};
  await library.setFranchise({
    for (final m in [member, ...result.together]) ...m.ids,
    // A rename reaches every card of the franchise.
    for (final e in library.franchise(result.id)) e.item.id,
  }, franchise);
}

class _FranchiseChoice {
  final String id, name;
  final List<MediaFranchiseMember> together;
  final bool remove;
  const _FranchiseChoice(
    this.id,
    this.name,
    this.together, {
    this.remove = false,
  });
}

class _FranchiseEditDialog extends StatefulWidget {
  final MediaLibrary library;
  final MediaFranchiseMember member;
  final bool whole;
  const _FranchiseEditDialog({
    required this.library,
    required this.member,
    this.whole = false,
  });
  @override
  State<_FranchiseEditDialog> createState() => _FranchiseEditDialogState();
}

class _FranchiseEditDialogState extends State<_FranchiseEditDialog> {
  late final String? current = widget.member.franchise;
  late final Map<String, String> existing = widget.library.franchises;
  late String id = current ?? uuid.v4();
  late final name = TextEditingController(
    text: current != null
        ? existing[current] ?? ''
        : _capitalize(mediaFranchiseStem(widget.member.name)),
  );

  /// Rows not in this franchise yet, alike ones first and checked.
  late final List<MediaFranchiseMember> others;
  late final Set<MediaFranchiseMember> chosen;
  bool showAll = false;

  static String _capitalize(String value) =>
      value.isEmpty ? value : value[0].toUpperCase() + value.substring(1);

  @override
  void initState() {
    super.initState();
    final stem = mediaFranchiseStem(widget.member.name);
    final all = [
      for (final m in mediaFranchiseMembers(widget.library))
        if (!m.ids.contains(widget.member.first.id) &&
            (current == null || m.franchise != current))
          m,
    ];
    bool alike(MediaFranchiseMember m) =>
        stem.length >= 3 && mediaFranchiseStem(m.name) == stem;
    others = [...all.where(alike), ...all.where((m) => !alike(m))];
    chosen = {...all.where(alike).where((m) => m.franchise == null)};
  }

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final stem = mediaFranchiseStem(widget.member.name);
    final alike = others
        .where((m) => stem.length >= 3 && mediaFranchiseStem(m.name) == stem)
        .length;
    final shown = showAll ? others : others.take(alike).toList();
    return AlertDialog(
      title: Text(current == null ? 'Во франшизу' : 'Франшиза'),
      content: SizedBox(
        width: 520,
        child: CustomScrollView(
          shrinkWrap: true,
          slivers: [
            SliverList.list(
              children: [
                Text(
                  'Франшиза объединяет несколько сериалов и фильмов одной строкой '
                  'библиотеки. Оценки, сезоны и даты у них остаются свои.',
                  style: TextStyle(color: palette.muted),
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const ValueKey('media-franchise-name'),
                  controller: name,
                  decoration: const InputDecoration(
                    labelText: 'Название франшизы',
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                if (current == null && existing.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final e in existing.entries)
                        ChoiceChip(
                          label: Text(e.value),
                          selected: id == e.key,
                          onSelected: (_) => setState(() {
                            id = e.key;
                            name.text = e.value;
                          }),
                        ),
                    ],
                  ),
                ],
                if (others.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(
                    alike > 0 ? 'Добавить вместе' : 'Добавить другие',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ],
              ],
            ),
            // The whole library may be listed here.
            SliverList.builder(
              itemCount: shown.length,
              itemBuilder: (context, i) {
                final m = shown[i];
                return CheckboxListTile(
                  key: ValueKey('media-franchise-member:${m.first.id}'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: chosen.contains(m),
                  onChanged: (on) => setState(
                    () => on == true ? chosen.add(m) : chosen.remove(m),
                  ),
                  title: Text(m.name),
                  subtitle: Text(
                    [
                      mediaLibraryTypes[m.first.mediaType] ?? '',
                      if (m.cycle) 'сезонов: ${m.entries.length}',
                      if (m.franchise != null)
                        'франшиза «${mediaFranchiseName(m.first)}»',
                    ].join(' · '),
                  ),
                );
              },
            ),
            if (!showAll && others.length > shown.length)
              SliverToBoxAdapter(
                child: TextButton(
                  onPressed: () => setState(() => showAll = true),
                  child: Text('Показать всю библиотеку: ${others.length}'),
                ),
              ),
          ],
        ),
      ),
      actions: [
        if (current != null)
          TextButton(
            key: const ValueKey('media-franchise-leave'),
            onPressed: () => Navigator.pop(
              context,
              _FranchiseChoice('', '', const [], remove: true),
            ),
            child: Text(
              widget.whole ? 'Распустить франшизу' : 'Убрать из франшизы',
            ),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          key: const ValueKey('media-franchise-save'),
          onPressed: name.text.trim().isEmpty
              ? null
              : () => Navigator.pop(
                  context,
                  _FranchiseChoice(id, name.text.trim(), chosen.toList()),
                ),
          child: const Text('Сохранить'),
        ),
      ],
    );
  }
}

/// A franchise's series and films in release order.
class MediaFranchisePage extends StatelessWidget {
  final MediaLibrary library;
  final String franchiseId;
  final MediaOpenFiles? openFiles;
  const MediaFranchisePage({
    super.key,
    required this.library,
    required this.franchiseId,
    this.openFiles,
  });

  static String _released(MediaFranchiseMember m) {
    final dates = [
      for (final e in m.entries)
        '${e.item.values['releaseDate'] ?? mediaYear(e.item) ?? '9999'}',
    ]..sort();
    return dates.first;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: library,
    builder: (context, _) {
      final members = [
        for (final m in mediaFranchiseMembers(library))
          if (m.franchise == franchiseId) m,
      ]..sort((a, b) => _released(a).compareTo(_released(b)));
      final name = library.franchises[franchiseId] ?? '';
      if (members.isEmpty) {
        return Scaffold(
          appBar: AppBar(),
          body: const Center(child: Text('Во франшизе ничего не осталось')),
        );
      }
      return Scaffold(
        appBar: AppBar(
          title: Text(name),
          actions: [
            IconButton(
              key: const ValueKey('media-franchise-edit'),
              tooltip: 'Изменить франшизу',
              onPressed: () => editMediaFranchise(
                context,
                library,
                members.first,
                whole: true,
              ),
              icon: const Icon(Icons.edit_outlined),
            ),
          ],
        ),
        body: ListView.builder(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          itemCount: members.length,
          itemBuilder: (context, i) {
            final m = members[i];
            return MediaLibraryRow(
              library: library,
              item: m.first,
              title: m.name,
              subtitle: m.cycle
                  ? [
                      mediaLibraryTypes[m.first.mediaType] ?? '',
                      'сезонов: ${m.entries.length}',
                      'просмотрено ${m.entries.where((e) => mediaStatus(e.item) == 'finished').length}',
                    ].join(' · ')
                  : null,
              showRating: !m.cycle,
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push<void>(
                context,
                MaterialPageRoute(
                  builder: (_) => m.cycle
                      ? MediaCyclePage(
                          library: library,
                          cycleKey: librarySeriesKey(m.first),
                          openFiles: openFiles,
                        )
                      : MediaWorkPage(
                          library: library,
                          id: m.first.id,
                          openFiles: openFiles,
                        ),
                ),
              ),
            );
          },
        ),
      );
    },
  );
}

/// The parts of a cycle, its [own] and the [found] ones, in release order.
/// An own part without a date keeps its place after the part before it.
List<T> mediaCycleOrder<T>(List<(String?, T)> own, List<(String?, T)> found) {
  final dated = <(String, T)>[];
  var last = '';
  for (final (date, part) in own) {
    dated.add((last = date ?? last, part));
  }
  dated.addAll([for (final (date, part) in found) (date ?? '9999', part)]);
  // The place breaks a tie: the sort alone may swap equal dates.
  final order = dated.indexed.toList()
    ..sort((a, b) {
      final date = a.$2.$1.compareTo(b.$2.$1);
      return date != 0 ? date : a.$1.compareTo(b.$1);
    });
  return [for (final (_, (_, part)) in order) part];
}

/// The cycle's parts the source knows and the library does not: a film
/// collection's other films, an anime's other seasons. Parts are numbered
/// anew in release order.
Future<void> extendMediaCycle(
  BuildContext context,
  MediaLibrary library,
  String cycleKey,
) async {
  final messenger = ScaffoldMessenger.of(context);
  void say(String text) =>
      messenger.showSnackBar(SnackBar(content: Text(text)));
  final parts = library.cycle(cycleKey);
  final filled = {
    for (final e in parts)
      if (e.item.values['pepehub_online'] case final Map r)
        '${r['source']}:${r['id']}': e,
  }.values.toList();
  if (filled.isEmpty) {
    say('Сначала заполните любую часть кнопкой «Найти в интернете»');
    return;
  }
  final progress = ValueNotifier<String>('Ищу франшизу…');
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => AlertDialog(
      content: ValueListenableBuilder<String>(
        valueListenable: progress,
        builder: (_, text, _) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const LinearProgressIndicator(),
            const SizedBox(height: 12),
            Text(text),
          ],
        ),
      ),
    ),
  );
  var open = true;
  void close() {
    if (open && context.mounted) Navigator.of(context).pop();
    open = false;
  }

  final client = mediaOnlineHttpClient();
  try {
    final token = await readMediaTmdbToken(library.local);
    final catalog = MediaOnlineCatalog(client, tmdbToken: token);
    MediaOnlineFranchise? found;
    for (final entry in filled) {
      final reference = entry.item.values['pepehub_online'] as Map;
      // Only these know franchises: a TV series is not asked for in vain.
      if (reference['source'] == 'tvmaze' ||
          '${reference['id']}'.startsWith('tv/')) {
        continue;
      }
      final details = await catalog.refresh(reference, entry.item.mediaType);
      found = await catalog.franchise(details);
      if (found != null) break;
    }
    close();
    if (!context.mounted) return;
    if (found == null) {
      say(
        'Источник не знает франшизы этого цикла. Сериалы можно объединить '
        'вручную: меню ⋮ → «Франшиза…».',
      );
      return;
    }
    final known = mediaOnlineReferences(library);
    final chosen = await chooseMediaOnlineFranchise(
      context,
      found,
      known: known,
    );
    final fresh = [
      for (final p in chosen ?? const <MediaOnlinePart>[])
        if (!known.contains('${p.hit.source}:${p.hit.id}')) p,
    ];
    if (fresh.isEmpty || !context.mounted) return;
    // Old and new parts in release order; numbers follow it. Main parts
    // left out keep their places, so the parts after them keep their
    // numbers.
    String? dateOf(LibraryItem item) =>
        (item.values['releaseDate'] ?? mediaYear(item))?.toString();
    String? partDate(MediaOnlinePart p) => p.date ?? p.hit.year?.toString();
    final own = {
      for (final e in parts)
        if (e.item.values['pepehub_online'] case final Map r)
          '${r['source']}:${r['id']}',
    };
    final skipped = [
      for (final p in found.parts)
        if (p.main &&
            !fresh.contains(p) &&
            !own.contains('${p.hit.source}:${p.hit.id}'))
          p,
    ];
    final order = mediaCycleOrder<Object>(
      [for (final e in parts) (dateOf(e.item), e)],
      [
        for (final p in fresh) (partDate(p), p),
        for (final p in skipped) (partDate(p), p),
      ],
    );
    final renumber = <String, Map<String, dynamic>>{};
    final added = <(MediaOnlinePart, int)>[];
    for (final (i, value) in order.indexed) {
      if (value is LibraryEntry) {
        if (num.tryParse('${value.item.value('seriesIndex')}') != i + 1) {
          renumber[value.item.id] = {'seriesIndex': i + 1};
        }
      } else if (fresh.contains(value)) {
        added.add((value as MediaOnlinePart, i + 1));
      }
    }
    final first = parts.first.item;
    final seriesId = first.values['pepehub_series_id'] as String? ?? uuid.v4();
    open = true;
    progress.value = 'Добавляю части: 0 из ${added.length}';
    if (!context.mounted) return;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        content: ValueListenableBuilder<String>(
          valueListenable: progress,
          builder: (_, text, _) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const LinearProgressIndicator(),
              const SizedBox(height: 12),
              Text(text),
            ],
          ),
        ),
      ),
    );
    final items = await mediaFranchiseItems(
      library,
      added,
      cycle: '${first.value('series') ?? ''}'.trim(),
      seriesId: seriesId,
      franchise: library.cycleDefaults(cycleKey)['pepehub_franchise'] as Map?,
      tmdbToken: token,
      client: client,
      progress: (done, total) =>
          progress.value = 'Добавляю части: ${(done * 100 / total).round()}%',
    );
    if (first.values['pepehub_series_id'] == null) {
      for (final e in parts) {
        (renumber[e.item.id] ??= {})['pepehub_series_id'] = seriesId;
      }
    }
    await library.updateParts(renumber, added: items);
    close();
    say('Добавлено частей: ${items.length}');
  } catch (e) {
    close();
    say(describeError(e));
  } finally {
    client.close();
    progress.dispose();
  }
}
