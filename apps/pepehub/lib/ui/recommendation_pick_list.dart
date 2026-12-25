import 'package:flutter/material.dart';

import '../recommendations/ai_request.dart';
import '../recommendations/recommendation_import.dart';
import '../recommendations/recommendation_progress.dart';
import '../recommendations/recommendation_store.dart';
import 'app_theme.dart';
import 'library_archive_page.dart' show ShelfBookCover;
import 'shelf_components.dart';

/// The books already written down, found by a catalog card or, for an answer
/// of an assistant, which has no card, by the title and author.
class ShelvedBooks {
  final _byCard = <String, RecommendedBook>{};
  final _byTitle = <String, List<RecommendedBook>>{};

  ShelvedBooks([RecommendationShelf? shelf]) {
    for (final b in shelf?.books ?? const <RecommendedBook>[]) {
      if (!b.isBook) continue;
      if (b.catalog.sourceId.isNotEmpty) {
        _byCard['${b.catalog.source}:${b.catalog.sourceId}'] = b;
      }
      (_byTitle[normalizedTitle(b.catalog.title)] ??= []).add(b);
    }
  }

  RecommendedBook? record(CatalogBook book) =>
      _byCard['${book.source}:${book.sourceId}'] ??
      (book.source != aiSource
          ? null
          : _byTitle[normalizedTitle(book.title)]
                ?.where(
                  (b) =>
                      b.catalog.authors.isEmpty ||
                      book.authors.isEmpty ||
                      sameAuthor(
                        b.catalog.authors.join(' '),
                        book.authors.join(' '),
                      ),
                )
                .firstOrNull);

  /// Where a book stands: read, started, in the library, or written down.
  ({String label, bool strong}) status(
    CatalogBook book, {
    LibraryLookup? library,
    ProgressLookup? progress,
  }) {
    final mine = record(book);
    if (mine?.read ?? false) return (label: 'прочитано', strong: true);
    switch (progress?.call(book.title, book.authors)) {
      case ReadingProgress.done:
        return (label: 'прочитано', strong: true);
      case ReadingProgress.reading:
        return (label: 'читаю', strong: true);
      case null:
        final place = library?.call(book.title, book.authors);
        return place == null
            ? (label: mine == null ? '' : 'записана', strong: false)
            : (label: 'в библиотеке: $place', strong: true);
    }
  }
}

enum PickLevel { author, cycle, subcycle, rest, flat }

/// A heading of the list with the books right under it; [all] also has the
/// books of the headings inside it.
class PickSection {
  final String id, title;
  final PickLevel level;
  final List<CatalogBook> books, all;

  /// The headings this one is inside of, the outermost first.
  final List<String> inside;
  const PickSection(
    this.id,
    this.title,
    this.level,
    this.books, {
    List<CatalogBook>? all,
    this.inside = const [],
  }) : all = all ?? books;

  bool get isFlat => level == PickLevel.flat;
}

/// A cycle and the cycles inside it, each in reading order.
List<PickSection> cycleSections(
  String id,
  String title,
  List<CatalogBook> books, {
  List<String> inside = const [],
}) {
  final parts = <String, List<CatalogBook>>{};
  for (final b in books) {
    (parts['${b.data['subseries'] ?? ''}'] ??= []).add(b);
  }
  return [
    PickSection(
      id,
      title,
      PickLevel.cycle,
      parts.remove('') ?? const [],
      all: books,
      inside: inside,
    ),
    for (final e in parts.entries)
      PickSection(
        '$id/${normalizedTitle(e.key)}',
        e.key,
        PickLevel.subcycle,
        e.value,
        inside: [...inside, id],
      ),
  ];
}

/// An answer as headings to tick: authors, when there are several, their
/// cycles and the cycles inside those. A few guesses at one book stay in
/// the assistant's order, the likeliest first.
List<PickSection> answerSections(AiAnswer answer) {
  String cycle(CatalogBook b) => normalizedTitle('${b.data['series'] ?? ''}');
  final sizes = <String, int>{};
  for (final b in answer.books) {
    if (cycle(b).isNotEmpty) {
      sizes.update(cycle(b), (n) => n + 1, ifAbsent: () => 1);
    }
  }
  if (sizes.values.every((n) => n < 2)) {
    return [PickSection('found', 'Найдено', PickLevel.flat, answer.books)];
  }
  final authors = <String, List<CatalogBook>>{};
  for (final b in answer.books) {
    final words = authorWords(b.authors.join(' ')).toList()..sort();
    (authors[words.join(' ')] ??= []).add(b);
  }
  return [
    for (final e in authors.entries)
      ...() {
        final several = authors.length > 1, id = 'author:${e.key}';
        final name = e.value.first.authors.join(', ');
        final prefix = several ? '$id/' : '';
        final inside = [if (several) id];
        final works = aiBibliography(answer.withBooks(e.value), name);
        return [
          if (several)
            PickSection(
              id,
              name.isEmpty ? 'Автор не указан' : name,
              PickLevel.author,
              const [],
              all: e.value,
            ),
          for (final s in works.series)
            ...cycleSections('$prefix${s.id}', s.name, s.books, inside: inside),
          if (works.standalone.isNotEmpty)
            PickSection(
              '${prefix}standalone',
              'Вне циклов',
              PickLevel.rest,
              works.standalone,
              inside: inside,
            ),
        ];
      }(),
  ];
}

/// Covers by cycle, as in the library: the box ticks a book or a whole
/// cycle, a tap opens the book. Built lazily, an author may have hundreds.
class SliverPickList extends StatelessWidget {
  final List<PickSection> sections;

  /// Ticked books and closed sections; changed here, then [onChanged].
  final Set<String> selected, collapsed;
  final String? highlighted;
  final bool showAuthor;
  final RecommendedBook? Function(CatalogBook) record;
  final ({String label, bool strong}) Function(CatalogBook) status;
  final VoidCallback onChanged;
  final void Function(CatalogBook) onOpen;
  const SliverPickList({
    super.key,
    required this.sections,
    required this.selected,
    required this.collapsed,
    required this.record,
    required this.status,
    required this.onChanged,
    required this.onOpen,
    this.highlighted,
    this.showAuthor = false,
  });

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    // A cycle and the cycles inside it share a panel.
    final panels = <List<PickSection>>[];
    for (final s in sections) {
      if (s.inside.any(collapsed.contains)) continue;
      if (s.level == PickLevel.subcycle && panels.isNotEmpty) {
        panels.last.add(s);
      } else {
        panels.add([s]);
      }
    }
    return SliverMainAxisGroup(
      slivers: [
        for (final panel in panels)
          if (panel.first.level == PickLevel.author)
            SliverToBoxAdapter(child: _header(palette, panel.first))
          else
            SliverPadding(
              padding: const EdgeInsets.only(bottom: 12),
              sliver: DecoratedSliver(
                decoration: BoxDecoration(
                  color: palette.panel,
                  borderRadius: BorderRadius.circular(18),
                ),
                sliver: SliverPadding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                  sliver: SliverMainAxisGroup(
                    slivers: [
                      for (final s in panel) ...[
                        SliverToBoxAdapter(child: _header(palette, s)),
                        if (!collapsed.contains(s.id) && s.books.isNotEmpty)
                          _covers(palette, s),
                      ],
                    ],
                  ),
                ),
              ),
            ),
      ],
    );
  }

  static const _title = TextStyle(fontSize: 13, height: 1.25);
  static const _small = TextStyle(fontSize: 11, height: 1.3);

  Widget _covers(ShelfPalette palette, PickSection section) =>
      SliverLayoutBuilder(
        builder: (context, constraints) {
          const gap = 12.0;
          final available = constraints.crossAxisExtent;
          final columns = (available / 128).floor().clamp(3, 8);
          final width = (available - gap * (columns - 1)) / columns;
          final scaler = MediaQuery.textScalerOf(context);
          return SliverGrid.builder(
            itemCount: section.books.length,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              crossAxisSpacing: gap,
              mainAxisSpacing: gap,
              mainAxisExtent:
                  width * 1.5 +
                  8 +
                  (scaler.scale(13) * 1.25 * 2 +
                          scaler.scale(11) * 1.3 * (section.isFlat ? 2 : 1))
                      .ceil(),
            ),
            itemBuilder: (context, i) =>
                _tile(palette, section, section.books[i], width),
          );
        },
      );

  Widget _header(ShelfPalette palette, PickSection section) {
    final free = [
      for (final b in section.all)
        if (record(b) == null) b.sourceId,
    ];
    final picked = free.where(selected.contains).length;
    final open = !collapsed.contains(section.id);
    final done = section.all.length - free.length;
    final caption = [
      ?switch (section.level) {
        PickLevel.author => 'Автор',
        PickLevel.cycle => 'Цикл',
        PickLevel.subcycle => 'Подцикл',
        PickLevel.rest || PickLevel.flat => null,
      },
      if (done > 0) 'записано $done',
    ].join(' · ');
    return Padding(
      key: ValueKey('expand-section-${section.id}'),
      padding: EdgeInsets.only(
        top: section.level == PickLevel.subcycle ? 12 : 4,
        bottom: 4,
      ),
      child: Row(
        children: [
          Checkbox(
            tristate: true,
            value: picked == 0
                ? false
                : picked == free.length
                ? true
                : null,
            onChanged: free.isEmpty
                ? null
                : (_) {
                    picked == free.length
                        ? selected.removeAll(free)
                        : selected.addAll(free);
                    onChanged();
                  },
          ),
          Expanded(
            child: InkWell(
              onTap: () {
                open ? collapsed.add(section.id) : collapsed.remove(section.id);
                onChanged();
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (caption.isNotEmpty)
                            Text(
                              caption,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: palette.muted,
                              ),
                            ),
                          Text(
                            '${section.title} · ${section.all.length}',
                            style: TextStyle(
                              fontSize: switch (section.level) {
                                PickLevel.author => 19,
                                PickLevel.subcycle => 15,
                                _ => 16.5,
                              },
                              fontWeight: FontWeight.w700,
                              color: section.id == highlighted
                                  ? palette.accent
                                  : palette.text,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Icon(
                      open ? Icons.expand_less : Icons.expand_more,
                      color: palette.muted,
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

  Widget _tile(
    ShelfPalette palette,
    PickSection section,
    CatalogBook book,
    double width,
  ) {
    final shelved = record(book) != null;
    final ticked = selected.contains(book.sourceId);
    final state = status(book);
    final series = '${book.data['series'] ?? ''}';
    final sub = '${book.data['subseries'] ?? ''}';
    final index = book.data['seriesIndex'];
    final year = book.data['publicationDate'];
    void tick() {
      if (shelved) return;
      if (!selected.remove(book.sourceId)) selected.add(book.sourceId);
      onChanged();
    }

    return InkWell(
      key: ValueKey('expand-book-${book.sourceId}'),
      borderRadius: BorderRadius.circular(6),
      onTap: () => onOpen(book),
      onLongPress: tick,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Stack(
            children: [
              Opacity(
                opacity: shelved ? .55 : 1,
                child: ShelfBookCover(
                  title: book.title,
                  mediaType: 'book',
                  cover: book.coverUrl,
                  width: width,
                  height: width * 1.5,
                ),
              ),
              if (ticked)
                Positioned.fill(
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        border: Border.all(color: palette.accent, width: 3),
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
                ),
              // The place in the cycle, unless its name is said below.
              if (index is num && !section.isFlat)
                Positioned(
                  left: 5,
                  top: 5,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: palette.background.withValues(alpha: .88),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      '$index',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: palette.text,
                      ),
                    ),
                  ),
                ),
              Positioned(
                right: 3,
                top: 3,
                child: Material(
                  color: palette.panel.withValues(alpha: .92),
                  shape: const CircleBorder(),
                  child: Checkbox(
                    key: ValueKey('expand-tick-${book.sourceId}'),
                    shape: const CircleBorder(),
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    value: shelved || ticked,
                    onChanged: shelved ? null : (_) => tick(),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            book.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: _title.copyWith(color: palette.text),
          ),
          Text(
            [
              if (state.label.isNotEmpty) state.label,
              if (book.data['confirmed'] == false) 'проверьте',
              if (section.isFlat && series.isNotEmpty)
                [
                  sub.isEmpty ? series : '$series: $sub',
                  if (index is num) '№ $index',
                ].join(', '),
              if (showAuthor && book.authors.isNotEmpty)
                book.authors.join(', '),
              if (year != null) '$year',
            ].join(' · '),
            maxLines: section.isFlat ? 2 : 1,
            overflow: TextOverflow.ellipsis,
            style: _small.copyWith(
              color: state.strong ? palette.accent : palette.muted,
            ),
          ),
        ],
      ),
    );
  }
}

enum BookPreviewAction { add, edit }

/// What is known about a found book, over the list it came from: closing it
/// returns to the list.
Future<BookPreviewAction?> showBookPreview(
  BuildContext context,
  CatalogBook book, {
  bool canEdit = false,
}) => showModalBottomSheet<BookPreviewAction>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  constraints: const BoxConstraints(maxWidth: 640),
  builder: (context) {
    final palette = ShelfPalette.of(context);
    final data = book.data;
    final about = '${data['description'] ?? data['shortDescription'] ?? ''}';
    final series = '${data['series'] ?? ''}';
    final lines = [
      if (book.authors.isNotEmpty) book.authors.join(', '),
      if (series.isNotEmpty)
        [
          'Цикл «$series»',
          if (data['subseries'] != null) 'подцикл «${data['subseries']}»',
          if (data['seriesIndex'] is num) 'книга ${data['seriesIndex']}',
        ].join(', '),
      if (data['originalTitle'] != null) '${data['originalTitle']}',
      if (data['publicationDate'] != null) '${data['publicationDate']}',
      if (strings(data['genres']).isNotEmpty)
        strings(data['genres']).join(', '),
      if (data['confirmed'] == false) 'Нет в каталогах, проверьте',
    ];
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ShelfBookCover(
                  title: book.title,
                  mediaType: 'book',
                  cover: book.coverUrl,
                  width: 104,
                  height: 156,
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        book.title,
                        style: AppFonts.book(palette.text, size: 20),
                      ),
                      for (final line in lines)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            line,
                            style: TextStyle(
                              fontSize: 13,
                              color: palette.muted,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            if (about.isNotEmpty) ...[
              const SizedBox(height: 14),
              Text(about, style: TextStyle(height: 1.4, color: palette.text)),
            ],
            const SizedBox(height: 18),
            FilledButton(
              key: const ValueKey('preview-add'),
              onPressed: () => Navigator.pop(context, BookPreviewAction.add),
              child: const Text('Записать'),
            ),
            if (canEdit)
              TextButton(
                key: const ValueKey('preview-edit'),
                onPressed: () => Navigator.pop(context, BookPreviewAction.edit),
                child: const Text('Изменить перед записью'),
              ),
          ],
        ),
      ),
    );
  },
);
