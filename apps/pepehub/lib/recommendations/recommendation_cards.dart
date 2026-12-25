import 'package:uuid/uuid.dart' show Namespace;

import '../data/repository.dart';
import '../library/models.dart';
import '../library/personal_library.dart';
import 'recommendation_import.dart';
import 'recommendation_store.dart';

/// Recommendations as cards of a portable catalog: one card per record,
/// folder and renamed genre, so that a change on one device is merged with
/// changes of other records on another.
const recommendationFolderType = 'folder';
const recommendationGenreType = 'genre';

/// The answer about an author's books, kept to be opened again.
const recommendationWorksType = 'works';

const _recordKey = 'recommendation';

final _uuid = RegExp(
  r'^[a-f0-9]{8}-[a-f0-9]{4}-[1-5][a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$',
);

/// The folder catalog accepts only UUIDs; other IDs get a stable one.
String recommendationCardId(String type, String id) =>
    type != recommendationGenreType &&
        type != recommendationWorksType &&
        _uuid.hasMatch(id)
    ? id
    : uuid.v5(Namespace.url.value, 'pepehub-recommendation:$type:$id');

typedef _Card = ({String type, String id, Map<String, dynamic> values});

_Card _bookCard(RecommendedBook book) => (
  type: book.kind,
  id: recommendationCardId(book.kind, book.id),
  values: {
    'title': book.catalog.title,
    'author': book.catalog.authors,
    // A volume's readable file goes into the folder of its series.
    'series': book.isBook ? '${book.catalog.data['series'] ?? ''}' : null,
    'cover': book.cover,
    _recordKey: book.toJson(),
  },
);

Iterable<_Card> _cards(RecommendationShelf shelf) sync* {
  for (final c in shelf.categories) {
    yield (
      type: recommendationFolderType,
      id: recommendationCardId(recommendationFolderType, c.id),
      values: {'title': c.name, _recordKey: c.toJson()},
    );
  }
  for (final e in shelf.genreNames.entries) {
    yield (
      type: recommendationGenreType,
      id: recommendationCardId(recommendationGenreType, e.key),
      values: {
        'title': e.value,
        _recordKey: {'from': e.key, 'to': e.value},
      },
    );
  }
  for (final b in shelf.books) {
    yield _bookCard(b);
  }
}

/// Writes [shelf] over [cards]. A record that did not change keeps its card
/// and its time of change; cards of other kinds stay.
void writeShelfCards(
  Map<String, LibraryEntry> cards,
  RecommendationShelf shelf,
) {
  final keep = <String>{};
  for (final card in _cards(shelf)) {
    keep.add(card.id);
    final prior = cards[card.id]?.item;
    if (prior != null &&
        prior.mediaType == card.type &&
        card.values.entries.every(
          (e) => sameMetadataValue(prior.values[e.key], e.value),
        )) {
      continue;
    }
    cards[card.id] = LibraryEntry(
      personalLibraryItem(card.id, card.type, card.values),
    );
  }
  cards.removeWhere(
    (id, entry) =>
        entry.item.mediaType != recommendationWorksType && !keep.contains(id),
  );
}

RecommendationShelf readShelfCards(Iterable<LibraryEntry> cards) {
  final folders = <RecommendationCategory>[];
  final books = <RecommendedBook>[];
  final genres = <String, String>{};
  for (final card in cards) {
    final raw = card.item.values[_recordKey];
    if (raw is! Map) continue;
    final record = Map<String, dynamic>.from(raw);
    switch (card.item.mediaType) {
      case recommendationFolderType:
        folders.add(RecommendationCategory.fromJson(record));
      case recommendationGenreType:
        genres['${record['from']}'] = '${record['to']}';
      case recommendationWorksType:
        break;
      default:
        books.add(RecommendedBook.fromJson(record));
    }
  }
  // A folder deleted on another device while a record was put into it here.
  final known = {for (final f in folders) f.id};
  return RecommendationShelf(folders, [
    for (final b in books)
      b.folder == null || known.contains(b.folder)
          ? b
          : b.copyWith(folder: () => null),
  ], genreNames: genres);
}

String _recordIdentity(RecommendedBook b) => ImportedRecommendation(
  kind: b.kind,
  author: b.kind == 'author' ? b.catalog.title : b.catalog.authors.join(' '),
  title: b.kind == 'author' ? '' : b.catalog.title,
  line: '',
).key;

/// Two devices that kept the list apart have the same books under different
/// IDs. Joins records of the same kind, title and authors, and folders of
/// the same name. Every device picks the same survivor, so they agree.
RecommendationShelf mergeRepeatedRecords(RecommendationShelf shelf) {
  final folders = <String, RecommendationCategory>{};
  final folderOf = <String, String>{};
  for (final c in [...shelf.categories]..sort((a, b) => a.id.compareTo(b.id))) {
    folderOf[c.id] = folders
        .putIfAbsent(c.name.trim().toLowerCase(), () => c)
        .id;
  }
  final groups = <String, List<RecommendedBook>>{};
  for (final b in shelf.books) {
    (groups[_recordIdentity(b)] ??= []).add(b);
  }
  if (folders.length == shelf.categories.length &&
      groups.length == shelf.books.length) {
    return shelf;
  }
  RecommendedBook join(List<RecommendedBook> same) {
    same.sort((a, b) {
      final time = a.createdAt.compareTo(b.createdAt);
      return time != 0 ? time : a.id.compareTo(b.id);
    });
    var result = same.first;
    for (final other in same.skip(1)) {
      bool blank(Object? v) => v == null || v == '' || v is List && v.isEmpty;
      final cover = result.catalog.coverUrl == null && result.cover == null;
      result = result.copyWith(
        catalog: result.catalog.withData({
          ...other.catalog.data,
          for (final e in result.catalog.data.entries)
            if (!blank(e.value)) e.key: e.value,
        }),
        notes: {
          for (final n in [result.notes.trim(), other.notes.trim()])
            if (n.isNotEmpty) n,
        }.join('\n'),
        folder: () => result.folder ?? other.folder,
        genres: () => result.genres ?? other.genres,
        tags: cleanTags([...result.tags, ...other.tags]),
        seen: result.seen.isEmpty ? other.seen : result.seen,
        read: result.read || other.read,
        cover: cover ? () => other.cover : null,
        coverFrom: cover ? other.coverFrom : null,
      );
    }
    return result;
  }

  final survivors = <String>{for (final f in folders.values) f.id};
  return shelf.copyWith(
    categories: [
      for (final c in shelf.categories)
        if (survivors.contains(c.id)) c,
    ],
    books: [
      for (final same in groups.values)
        if (same.length == 1 ? same.single : join(same) case final b)
          b.folder == null
              ? b
              : b.copyWith(folder: () => folderOf[b.folder] ?? b.folder),
    ],
  );
}
