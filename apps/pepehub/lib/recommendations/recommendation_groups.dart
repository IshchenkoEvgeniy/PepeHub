import 'recommendation_import.dart';
import 'recommendation_store.dart';

/// What the records are stacked by.
enum RecommendationGrouping { genre, author, folder, tag, all }

const recommendationGroupingNames = {
  RecommendationGrouping.genre: 'Жанры',
  RecommendationGrouping.author: 'Авторы',
  RecommendationGrouping.folder: 'Папки',
  RecommendationGrouping.tag: 'Теги',
  RecommendationGrouping.all: 'Все записи',
};

enum RecommendationOrder { newest, title, author }

const recommendationOrderNames = {
  RecommendationOrder.newest: 'Сначала новые',
  RecommendationOrder.title: 'По названию',
  RecommendationOrder.author: 'По автору',
};

/// A stack of records: a genre, an author, a folder or a tag. An empty [name] collects
/// the records without one.
class RecommendationGroup {
  final RecommendationGrouping grouping;
  final String key, name;
  final List<RecommendedBook> books;
  const RecommendationGroup(this.grouping, this.key, this.name, this.books);

  bool get isRest => name.isEmpty;
  String get label => switch (grouping) {
    RecommendationGrouping.genre => isRest ? 'Без жанра' : name,
    RecommendationGrouping.author => isRest ? 'Без автора' : name,
    RecommendationGrouping.folder => isRest ? 'Без папки' : name,
    RecommendationGrouping.tag => isRest ? 'Без тегов' : '#$name',
    RecommendationGrouping.all => name,
  };
}

/// Conditions of different kinds narrow each other. Several genres or
/// folders widen the choice; several tags must all be present.
class RecommendationFilter {
  /// '' stands for «Без жанра» and «Без папки».
  final Set<String> genres, folders, tags;
  final String? kind;
  final bool withFile, showRead;
  const RecommendationFilter({
    this.genres = const {},
    this.folders = const {},
    this.tags = const {},
    this.kind,
    this.withFile = false,
    this.showRead = false,
  });

  /// Whether it narrows the list; showing what was read only adds to it.
  bool get narrows =>
      genres.isNotEmpty ||
      folders.isNotEmpty ||
      tags.isNotEmpty ||
      kind != null ||
      withFile;
  int get count =>
      genres.length +
      folders.length +
      tags.length +
      (kind == null ? 0 : 1) +
      (withFile ? 1 : 0) +
      (showRead ? 1 : 0);

  RecommendationFilter copyWith({
    Set<String>? genres,
    Set<String>? folders,
    Set<String>? tags,
    String? Function()? kind,
    bool? withFile,
    bool? showRead,
  }) => RecommendationFilter(
    genres: genres ?? this.genres,
    folders: folders ?? this.folders,
    tags: tags ?? this.tags,
    kind: kind == null ? this.kind : kind(),
    withFile: withFile ?? this.withFile,
    showRead: showRead ?? this.showRead,
  );
}

String _plain(String text) => text.toLowerCase().replaceAll('ё', 'е');

/// The shelf prepared for a screen: what is read, what has a file and the
/// searchable text of each record are worked out once per load, not on
/// every keystroke.
class RecommendationIndex {
  final RecommendationShelf shelf;
  final Set<String> _read = {}, _filed = {};
  final Map<String, String> _text = {};
  late final Map<String, String> _folders = {
    for (final c in shelf.categories) c.id: c.name,
  };

  RecommendationIndex(
    this.shelf, {
    bool Function(RecommendedBook)? isRead,
    bool Function(RecommendedBook)? hasFile,
  }) {
    for (final b in shelf.books) {
      if (b.read || (isRead?.call(b) ?? false)) _read.add(b.id);
      if (hasFile?.call(b) ?? false) _filed.add(b.id);
    }
  }

  bool isRead(RecommendedBook b) => _read.contains(b.id);
  bool hasFile(RecommendedBook b) => _filed.contains(b.id);
  String? folderName(RecommendedBook b) => _folders[b.folder];

  String _searchText(RecommendedBook b) => _text[b.id] ??= _plain(
    [
      b.catalog.title,
      ...b.catalog.authors,
      '${b.catalog.data['series'] ?? ''}',
      '${b.catalog.data['subseries'] ?? ''}',
      '${b.catalog.data['originalTitle'] ?? ''}',
      '${b.catalog.data['importedAs'] ?? ''}',
      b.notes,
      b.seen,
      ...shelf.genresOf(b),
      folderName(b) ?? '',
      for (final t in b.tags) '#$t',
    ].join(' '),
  );

  /// Records that answer [filter] and every word of [query], in [order].
  List<RecommendedBook> find({
    RecommendationFilter filter = const RecommendationFilter(),
    String query = '',
    RecommendationOrder order = RecommendationOrder.newest,
  }) {
    final words = _plain(query)
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    bool matches(RecommendedBook b) {
      if (!filter.showRead && _read.contains(b.id)) return false;
      if (filter.kind != null && b.kind != filter.kind) return false;
      if (filter.withFile && !_filed.contains(b.id)) return false;
      if (filter.folders.isNotEmpty &&
          !filter.folders.contains(b.folder ?? '')) {
        return false;
      }
      if (!filter.tags.every(b.tags.contains)) return false;
      if (filter.genres.isNotEmpty) {
        final genres = shelf.genresOf(b);
        if (genres.isEmpty
            ? !filter.genres.contains('')
            : !genres.any(filter.genres.contains)) {
          return false;
        }
      }
      if (words.isEmpty) return true;
      final text = _searchText(b);
      return words.every(text.contains);
    }

    final found = shelf.books.where(matches).toList();
    // Ties keep a stable order, so cards do not jump between loads.
    final keys = {
      for (final b in found)
        b.id: switch (order) {
          RecommendationOrder.newest => b.createdAt,
          RecommendationOrder.title => _plain(b.catalog.title),
          // An author is filed under their own name.
          RecommendationOrder.author => _plain(
            b.kind == 'author'
                ? b.catalog.title
                : b.catalog.authors.isEmpty
                ? '\uffff'
                : b.catalog.authors.first,
          ),
        },
    };
    found.sort((a, b) {
      var result = keys[a.id]!.compareTo(keys[b.id]!);
      if (order == RecommendationOrder.newest) result = -result;
      if (result == 0) {
        result = _plain(a.catalog.title).compareTo(_plain(b.catalog.title));
      }
      return result != 0 ? result : a.id.compareTo(b.id);
    });
    return found;
  }

  /// Stacks [books] keeping their order inside each. A record with two
  /// genres stands in both stacks. Empty folders are kept only when [books]
  /// is the whole shelf ([emptyFolders]): a new folder must be seen.
  List<RecommendationGroup> group(
    List<RecommendedBook> books,
    RecommendationGrouping by, {
    bool byName = false,
    bool emptyFolders = false,
  }) {
    final people = by == RecommendationGrouping.author
        ? _Authors(shelf.books)
        : null;
    final stacks = <String, List<RecommendedBook>>{
      if (by == RecommendationGrouping.folder && emptyFolders)
        for (final c in shelf.categories) c.id: [],
    };
    for (final b in books) {
      final keys = switch (by) {
        RecommendationGrouping.genre => shelf.genresOf(b),
        RecommendationGrouping.author => people!.keysOf(b),
        RecommendationGrouping.folder => [
          if (_folders.containsKey(b.folder)) b.folder!,
        ],
        RecommendationGrouping.tag => b.tags,
        RecommendationGrouping.all => const <String>[],
      };
      for (final key in keys.isEmpty ? const [''] : keys) {
        (stacks[key] ??= []).add(b);
      }
    }
    final groups = [
      for (final e in stacks.entries)
        RecommendationGroup(by, e.key, switch (by) {
          RecommendationGrouping.folder => _folders[e.key] ?? '',
          RecommendationGrouping.author => people!.names[e.key] ?? '',
          _ => e.key,
        }, e.value),
    ];
    groups.sort((a, b) {
      if (a.isRest != b.isRest) return a.isRest ? 1 : -1;
      if (!byName && a.books.length != b.books.length) {
        return b.books.length.compareTo(a.books.length);
      }
      return _plain(a.name).compareTo(_plain(b.name));
    });
    return groups;
  }
}

/// Authors of the shelf under one key each: «Желязны» joins «Роджер
/// Желязны» unless two authors share the surname.
class _Authors {
  final names = <String, String>{};
  final _keys = <String, String>{};

  _Authors(List<RecommendedBook> books) {
    final full = <String, Set<String>>{};
    for (final name in books.expand(_of).toSet()) {
      final words = authorWords(name).toList()..sort();
      final key = words.join(' ');
      if (key.isEmpty) continue;
      _keys[name] = key;
      names.putIfAbsent(key, () => name);
      if (words.length > 1) {
        for (final w in words) {
          (full[w] ??= {}).add(key);
        }
      }
    }
    _keys.updateAll((_, key) {
      final owners = full[key];
      return owners?.length == 1 ? owners!.single : key;
    });
  }

  static List<String> _of(RecommendedBook b) =>
      b.kind == 'author' ? [b.catalog.title] : b.catalog.authors;

  List<String> keysOf(RecommendedBook b) =>
      {for (final name in _of(b)) ?_keys[name]}.toList();
}

final _tag = RegExp(
  r'(^|\s)#([\p{L}\p{N}_-]*\p{L}[\p{L}\p{N}_-]*)',
  unicode: true,
);

/// «Гиперион #на-отпуск» is the text «Гиперион» and the tag «на-отпуск».
({String text, List<String> tags}) parseQuickNote(String input) => (
  text: input.replaceAll(_tag, ' ').replaceAll(RegExp(r'[ \t]+'), ' ').trim(),
  tags: cleanTags(_tag.allMatches(input).map((m) => m[2]!)),
);

/// The record a quick line describes, before the catalog has its say. A
/// line the list parser cannot read is kept word for word as a title.
ImportedRecommendation quickEntry(String text) {
  final parsed = parseRecommendationList(text);
  return parsed.length == 1
      ? parsed.single
      : ImportedRecommendation(
          kind: 'book',
          author: '',
          title: text,
          line: text,
        );
}
