import 'recommendation_import.dart';
import 'recommendation_store.dart';

enum SectionLevel { author, cycle, subcycle, rest }

/// A heading over books: an author, a cycle, a cycle inside it, or the books
/// outside of cycles. [books] stand right under it; [all] also has those of
/// the headings inside.
class BookSection<T> {
  final String id, title, author;
  final SectionLevel level;
  final List<T> books, all;

  /// The headings this one is inside of, the outermost first.
  final List<String> inside;
  const BookSection(
    this.id,
    this.title,
    this.level,
    this.books, {
    required this.all,
    this.author = '',
    this.inside = const [],
  });
}

/// The cycle a card belongs to; a record of a cycle belongs to itself.
String cycleOf(CatalogBook card, [String kind = 'book']) => switch (kind) {
  'series' => card.title,
  'author' => '',
  _ => '${card.data['series'] ?? ''}'.trim(),
};

/// The place in the cycle. The number typed in the editor wins over the one
/// that came with the card.
num? cycleNumber(CatalogBook card) =>
    num.tryParse('${card.data['seriesNumber'] ?? ''}'.replaceAll(',', '.')) ??
    (card.data['seriesIndex'] is num ? card.data['seriesIndex'] as num : null);

/// «Плоский мир: Ведьмы, № 3», or nothing outside of cycles.
String cycleLabel(CatalogBook card) {
  final cycle = cycleOf(card);
  if (cycle.isEmpty) return '';
  final sub = '${card.data['subseries'] ?? ''}'.trim(),
      number = cycleNumber(card);
  return [
    sub.isEmpty ? cycle : '$cycle: $sub',
    if (number != null) '№ $number',
  ].join(', ');
}

/// [items] by cycle in reading order. Cycles keep the order they first appear
/// in; the books outside of cycles share one section, and so does a cycle
/// with fewer than [least] books. [byAuthor] puts the cycles under their
/// authors when there are several.
List<BookSection<T>> bookSections<T>(
  Iterable<T> items, {
  required CatalogBook Function(T) card,
  String Function(T)? kind,
  bool byAuthor = false,
  int least = 1,
  String prefix = '',
  List<String> inside = const [],
}) {
  String kindOf(T item) => kind?.call(item) ?? 'book';
  String authorOf(T item) => kindOf(item) == 'author'
      ? card(item).title
      : card(item).authors.join(', ');
  if (byAuthor) {
    final authors = <String, List<T>>{};
    for (final item in items) {
      final words = authorWords(authorOf(item)).toList()..sort();
      (authors[words.join(' ')] ??= []).add(item);
    }
    if (authors.length > 1) {
      return [
        for (final e in authors.entries) ...[
          BookSection(
            '${prefix}author:${e.key}',
            e.key.isEmpty ? 'Автор не указан' : authorOf(e.value.first),
            SectionLevel.author,
            const [],
            all: e.value,
          ),
          ...bookSections(
            e.value,
            card: card,
            kind: kind,
            least: least,
            prefix: '${prefix}author:${e.key}/',
            inside: ['${prefix}author:${e.key}'],
          ),
        ],
      ];
    }
  }

  // Two authors may have a cycle of the same name.
  final byName = <String, List<_Cycle<T>>>{};
  final cycles = <_Cycle<T>>[];
  for (final item in items) {
    final name = cycleOf(card(item), kindOf(item)), author = authorOf(item);
    final same = byName[normalizedTitle(name)] ??= [];
    var cycle = same
        .where(
          (c) =>
              name.isEmpty ||
              author.isEmpty ||
              c.author.isEmpty ||
              sameAuthor(c.author, author),
        )
        .firstOrNull;
    if (cycle == null) {
      cycle = _Cycle('$prefix${normalizedTitle(name)}#${same.length}', name);
      same.add(cycle);
      cycles.add(cycle);
    }
    if (cycle.author.isEmpty) cycle.author = author;
    cycle.items.add(item);
  }
  final rest = <T>{
    for (final c in cycles)
      if (c.name.isEmpty || c.items.length < least) ...c.items,
  };
  final sections = <BookSection<T>>[];
  var restPlaced = false;
  for (final c in cycles) {
    if (rest.contains(c.items.first)) {
      if (restPlaced) continue;
      restPlaced = true;
      final loose = items.where(rest.contains).toList();
      sections.add(
        BookSection(
          '${prefix}rest',
          'Вне циклов',
          SectionLevel.rest,
          loose,
          all: loose,
          inside: inside,
        ),
      );
      continue;
    }
    // The record of the cycle itself stands first.
    num place(T item) => kindOf(item) == 'series'
        ? double.negativeInfinity
        : cycleNumber(card(item)) ?? double.infinity;
    final ordered = c.items.indexed.toList()
      ..sort((a, b) {
        final n = place(a.$2).compareTo(place(b.$2));
        return n != 0 ? n : a.$1.compareTo(b.$1);
      });
    final books = [for (final (_, item) in ordered) item];
    final parts = <String, List<T>>{};
    for (final item in books) {
      (parts['${card(item).data['subseries'] ?? ''}'.trim()] ??= []).add(item);
    }
    sections.add(
      BookSection(
        c.id,
        c.name,
        SectionLevel.cycle,
        parts.remove('') ?? const [],
        all: books,
        author: c.author,
        inside: inside,
      ),
    );
    for (final e in parts.entries) {
      sections.add(
        BookSection(
          '${c.id}/${normalizedTitle(e.key)}',
          e.key,
          SectionLevel.subcycle,
          e.value,
          all: e.value,
          author: c.author,
          inside: [...inside, c.id],
        ),
      );
    }
  }
  return sections;
}

class _Cycle<T> {
  final String id, name;
  String author = '';
  final items = <T>[];
  _Cycle(this.id, this.name);
}
