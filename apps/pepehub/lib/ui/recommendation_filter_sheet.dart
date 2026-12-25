part of 'recommendations_page.dart';

/// Genre, folder, tags, kind and files together, with a live count.
class RecommendationFilterSheet extends StatefulWidget {
  final RecommendationIndex index;
  final RecommendationFilter initial;
  final String query;
  const RecommendationFilterSheet({
    super.key,
    required this.index,
    required this.initial,
    this.query = '',
  });
  @override
  State<RecommendationFilterSheet> createState() =>
      _RecommendationFilterSheetState();
}

class _RecommendationFilterSheetState extends State<RecommendationFilterSheet> {
  late var filter = widget.initial;
  late final genres = genreUsage(widget.index.shelf).keys.toList();
  late final tags = tagUsage(widget.index.shelf).keys.toList();

  @override
  Widget build(BuildContext context) {
    final count = widget.index.find(filter: filter, query: widget.query).length;
    Set<String> toggled(Set<String> values, String value) =>
        values.contains(value)
        ? ({...values}..remove(value))
        : {...values, value};
    Widget section(String title, List<Widget> chips) => Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          PepeCaption(title),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 6, children: chips),
        ],
      ),
    );
    Widget chip(String key, String label, bool on, VoidCallback tap) =>
        FilterChip(
          key: ValueKey('recommendation-filter:$key'),
          label: Text(label),
          selected: on,
          onSelected: (_) => setState(tap),
        );
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  section('Жанр', [
                    for (final g in [...genres, ''])
                      chip(
                        'genre:$g',
                        g.isEmpty ? 'Без жанра' : g,
                        filter.genres.contains(g),
                        () => filter = filter.copyWith(
                          genres: toggled(filter.genres, g),
                        ),
                      ),
                  ]),
                  section('Папка', [
                    for (final (id, name) in [
                      for (final c in widget.index.shelf.categories)
                        (c.id, c.name),
                      ('', 'Без папки'),
                    ])
                      chip(
                        'folder:$name',
                        name,
                        filter.folders.contains(id),
                        () => filter = filter.copyWith(
                          folders: toggled(filter.folders, id),
                        ),
                      ),
                  ]),
                  if (tags.isNotEmpty)
                    section('Теги', [
                      for (final t in tags)
                        chip(
                          'tag:$t',
                          '#$t',
                          filter.tags.contains(t),
                          () => filter = filter.copyWith(
                            tags: toggled(filter.tags, t),
                          ),
                        ),
                    ]),
                  section('Что это', [
                    for (final (kind, name) in const [
                      ('book', 'Книги'),
                      ('author', 'Авторы'),
                      ('series', 'Серии'),
                    ])
                      chip(
                        'kind:$kind',
                        name,
                        filter.kind == kind,
                        () => filter = filter.copyWith(
                          kind: () => filter.kind == kind ? null : kind,
                        ),
                      ),
                  ]),
                  section('Ещё', [
                    chip(
                      'file',
                      'Есть файл',
                      filter.withFile,
                      () =>
                          filter = filter.copyWith(withFile: !filter.withFile),
                    ),
                    chip(
                      'read',
                      'Показать прочитанное',
                      filter.showRead,
                      () =>
                          filter = filter.copyWith(showRead: !filter.showRead),
                    ),
                  ]),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            child: Row(
              children: [
                TextButton(
                  onPressed: () =>
                      setState(() => filter = const RecommendationFilter()),
                  child: const Text('Сбросить'),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    key: const ValueKey('recommendation-filter-apply'),
                    onPressed: () => Navigator.pop(context, filter),
                    child: Text('Показать: $count'),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
