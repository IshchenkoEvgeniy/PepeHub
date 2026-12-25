import 'package:flutter/material.dart';

import '../recommendations/book_sections.dart';
import '../recommendations/recommendation_import.dart';
import '../recommendations/recommendation_progress.dart';
import '../recommendations/recommendation_store.dart';
import 'app_theme.dart';
import 'library_archive_page.dart' show ShelfBookCover;
import 'recommendations_page.dart' show RecommendationCover;
import 'shelf_components.dart';

/// The books already written down, found by a card or by title and author.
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
      (book.sourceId.isEmpty
          ? null
          : _byCard['${book.source}:${book.sourceId}']) ??
      _byTitle[normalizedTitle(book.title)]
          ?.where(
            (b) =>
                b.catalog.authors.isEmpty ||
                book.authors.isEmpty ||
                sameAuthor(b.catalog.authors.join(' '), book.authors.join(' ')),
          )
          .firstOrNull;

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

/// Rows of panels, one per cycle: its heading, then its books as covers in
/// [columns] columns, or as lines when [tile] gets no width. Every row is
/// built only when seen, so the caller puts them into a lazy list.
List<WidgetBuilder> cyclePanelRows<T>({
  required List<BookSection<T>> sections,

  /// Width between the edges of the panels.
  required double extent,
  required bool grid,
  required Set<String> collapsed,
  required VoidCallback onChanged,
  required Widget Function(BookSection<T> section, T item, double? width) tile,
  Widget? Function(BookSection<T>)? leading,
  Widget? Function(BookSection<T>)? trailing,
  String Function(BookSection<T>)? caption,
}) {
  const gap = 12.0;
  final columns = grid ? ((extent - 24) / 128).floor().clamp(3, 10) : 1;
  final width = grid ? (extent - 24 - gap * (columns - 1)) / columns : null;
  // Books without a single cycle need no heading over them.
  final plain =
      sections.length == 1 && sections.single.level == SectionLevel.rest;
  final rows = <WidgetBuilder>[];
  for (var i = 0; i < sections.length; i++) {
    final s = sections[i];
    if (s.inside.any(collapsed.contains)) continue;
    final open = !collapsed.contains(s.id);
    Widget heading(BuildContext context) => _SectionHeading(
      section: s,
      open: open,
      caption: caption?.call(s) ?? '',
      leading: leading?.call(s),
      trailing: trailing?.call(s),
      onTap: () {
        open ? collapsed.add(s.id) : collapsed.remove(s.id);
        onChanged();
      },
    );
    if (s.level == SectionLevel.author) {
      rows.add(heading);
      continue;
    }
    // A cycle and the cycles inside it share a panel.
    final next = i + 1 < sections.length ? sections[i + 1] : null;
    final goesOn =
        next != null &&
        next.level == SectionLevel.subcycle &&
        !next.inside.any(collapsed.contains);
    final parts = <WidgetBuilder>[
      if (!plain) heading,
      if (open)
        for (var from = 0; from < s.books.length; from += columns)
          (_) => Padding(
            padding: EdgeInsets.only(bottom: grid ? 12 : 4),
            child: width == null
                ? tile(s, s.books[from], null)
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (
                        var k = from;
                        k < from + columns && k < s.books.length;
                        k++
                      ) ...[
                        if (k > from) const SizedBox(width: gap),
                        SizedBox(
                          width: width,
                          child: tile(s, s.books[k], width),
                        ),
                      ],
                    ],
                  ),
          ),
    ];
    for (final (k, part) in parts.indexed) {
      final first = k == 0 && s.level != SectionLevel.subcycle;
      final last = k == parts.length - 1 && !goesOn;
      rows.add(
        (context) => Container(
          margin: EdgeInsets.only(bottom: last ? 12 : 0),
          padding: EdgeInsets.fromLTRB(
            12,
            first ? (plain ? 12 : 4) : 0,
            12,
            last ? 4 : 0,
          ),
          decoration: BoxDecoration(
            color: ShelfPalette.of(context).panel,
            borderRadius: BorderRadius.vertical(
              top: Radius.circular(first ? 18 : 0),
              bottom: Radius.circular(last ? 18 : 0),
            ),
          ),
          // Ink of the tiles is drawn over the panel's colour.
          child: Material(
            type: MaterialType.transparency,
            child: part(context),
          ),
        ),
      );
    }
  }
  return rows;
}

class _SectionHeading extends StatelessWidget {
  final BookSection<Object?> section;
  final bool open;
  final String caption;
  final Widget? leading, trailing;
  final VoidCallback onTap;
  const _SectionHeading({
    required this.section,
    required this.open,
    required this.caption,
    required this.onTap,
    this.leading,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final line = [
      ?switch (section.level) {
        SectionLevel.author => 'Автор',
        SectionLevel.cycle => 'Цикл',
        SectionLevel.subcycle => 'Подцикл',
        SectionLevel.rest => null,
      },
      if (caption.isNotEmpty) caption,
    ].join(' · ');
    return Row(
      key: ValueKey('section:${section.id}'),
      children: [
        ?leading,
        Expanded(
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (line.isNotEmpty)
                          Text(
                            line,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: palette.muted,
                            ),
                          ),
                        Text(
                          '${section.title} · ${section.all.length}',
                          style: TextStyle(
                            fontSize: switch (section.level) {
                              SectionLevel.author => 19,
                              SectionLevel.subcycle => 15,
                              _ => 16.5,
                            },
                            fontWeight: FontWeight.w700,
                            color: palette.text,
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
        ?trailing,
      ],
    );
  }
}

/// A book in a panel: its cover with the number in the cycle, the title and
/// one or two small lines.
class BookTile extends StatelessWidget {
  final Widget cover;
  final String title, line;
  final String? badge;
  final double width;
  final bool ticked, faded, strong;
  final Widget? corner;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  const BookTile({
    super.key,
    required this.cover,
    required this.title,
    required this.line,
    required this.width,
    required this.onTap,
    this.badge,
    this.corner,
    this.onLongPress,
    this.ticked = false,
    this.faded = false,
    this.strong = false,
  });

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: onTap,
      onLongPress: onLongPress,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Stack(
            children: [
              Opacity(opacity: faded ? .55 : 1, child: cover),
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
              if (badge case final badge?)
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
                      badge,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        color: palette.text,
                      ),
                    ),
                  ),
                ),
              if (corner case final corner?)
                Positioned(
                  right: 3,
                  top: 3,
                  child: Material(
                    color: palette.panel.withValues(alpha: .92),
                    shape: const CircleBorder(),
                    clipBehavior: Clip.antiAlias,
                    child: corner,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, height: 1.25, color: palette.text),
          ),
          if (line.isNotEmpty)
            Text(
              line,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                height: 1.3,
                color: strong ? palette.accent : palette.muted,
              ),
            ),
        ],
      ),
    );
  }
}

/// A round box for the corner of a cover.
Widget cornerCheckbox({
  Key? key,
  required bool value,
  required ValueChanged<bool?>? onChanged,
}) => Checkbox(
  key: key,
  shape: const CircleBorder(),
  visualDensity: VisualDensity.compact,
  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
  value: value,
  onChanged: onChanged,
);

/// What tells a found book from the others in a list.
String pickId(CatalogBook book) =>
    book.sourceId.isEmpty ? 'title:${book.title}' : book.sourceId;

/// Found books by author and cycle. With [selected] a book, a cycle or an
/// author can be ticked; a tap opens the book.
class SliverPickList extends StatelessWidget {
  final List<CatalogBook> books;
  final Set<String>? selected;
  final Set<String> collapsed;
  final RecommendedBook? Function(CatalogBook) record;
  final ({String label, bool strong}) Function(CatalogBook) status;
  final VoidCallback onChanged;
  final void Function(CatalogBook) onOpen;

  /// The books may be guesses at a single one, the likeliest first.
  final bool guesses;
  const SliverPickList({
    super.key,
    required this.books,
    required this.selected,
    required this.collapsed,
    required this.record,
    required this.status,
    required this.onChanged,
    required this.onOpen,
    this.guesses = false,
  });

  @override
  Widget build(BuildContext context) {
    CatalogBook self(CatalogBook b) => b;
    var sections = bookSections(books, card: self, byAuthor: true);
    if (guesses && sections.every((s) => s.all.length < 2)) {
      sections = bookSections(books, card: self, least: books.length + 1);
    }
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final rows = cyclePanelRows<CatalogBook>(
          sections: sections,
          extent: constraints.crossAxisExtent,
          grid: true,
          collapsed: collapsed,
          onChanged: onChanged,
          leading: selected == null ? null : _box,
          caption: (s) {
            final done = s.all.where((b) => record(b) != null).length;
            return done == 0 ? '' : 'записано $done';
          },
          tile: (section, book, width) =>
              _tile(section, book, width!, sections.length == 1),
        );
        return SliverList.builder(
          itemCount: rows.length,
          itemBuilder: (context, i) => rows[i](context),
        );
      },
    );
  }

  Widget _box(BookSection<CatalogBook> section) {
    final free = [
      for (final b in section.all)
        if (record(b) == null) pickId(b),
    ];
    final picked = free.where(selected!.contains).length;
    return Checkbox(
      tristate: true,
      value: free.isEmpty || picked == free.length
          ? true
          : picked == 0
          ? false
          : null,
      onChanged: free.isEmpty
          ? null
          : (_) {
              picked == free.length
                  ? selected!.removeAll(free)
                  : selected!.addAll(free);
              onChanged();
            },
    );
  }

  Widget _tile(
    BookSection<CatalogBook> section,
    CatalogBook book,
    double width,
    bool alone,
  ) {
    final mine = record(book), id = pickId(book);
    final ticked = selected?.contains(id) ?? false;
    final state = status(book);
    final rest = section.level == SectionLevel.rest;
    final number = cycleNumber(book), year = book.data['publicationDate'];
    void tick() {
      if (mine != null) return;
      if (!selected!.remove(id)) selected!.add(id);
      onChanged();
    }

    return BookTile(
      key: ValueKey('book:$id'),
      width: width,
      title: book.title,
      badge: rest || number == null ? null : '$number',
      line: [
        if (state.label.isNotEmpty) state.label,
        if (rest && cycleLabel(book).isNotEmpty) cycleLabel(book),
        if (rest && alone && book.authors.isNotEmpty) book.authors.join(', '),
        if ('${year ?? ''}'.isNotEmpty) '$year',
      ].join(' · '),
      strong: state.strong,
      ticked: ticked,
      faded: mine != null && selected != null,
      cover: mine == null
          ? ShelfBookCover(
              title: book.title,
              mediaType: 'book',
              cover: book.coverUrl,
              width: width,
              height: width * 1.5,
            )
          : RecommendationCover(mine, width: width, height: width * 1.5),
      corner: selected == null
          ? null
          : cornerCheckbox(
              key: ValueKey('tick:$id'),
              value: mine != null || ticked,
              onChanged: mine != null ? null : (_) => tick(),
            ),
      onTap: () => onOpen(book),
      onLongPress: selected == null ? null : tick,
    );
  }
}

enum BookPreviewAction { add, edit }

/// What is known about a found book, over the list it came from: closing it
/// returns to the list.
Future<BookPreviewAction?> showBookPreview(
  BuildContext context,
  CatalogBook book,
) => showModalBottomSheet<BookPreviewAction>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  constraints: const BoxConstraints(maxWidth: 640),
  builder: (context) {
    final palette = ShelfPalette.of(context);
    final data = book.data;
    final about = '${data['description'] ?? ''}';
    final lines = [
      if (book.authors.isNotEmpty) book.authors.join(', '),
      if (cycleLabel(book).isNotEmpty) 'Цикл: ${cycleLabel(book)}',
      if (data['originalTitle'] != null) '${data['originalTitle']}',
      if (data['publicationDate'] != null) '${data['publicationDate']}',
      if (strings(data['genres']).isNotEmpty)
        strings(data['genres']).join(', '),
    ];
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(book.title, style: AppFonts.book(palette.text, size: 21)),
            for (final line in lines)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  line,
                  style: TextStyle(fontSize: 13, color: palette.muted),
                ),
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
