import 'recommendation_store.dart';

/// One line of a pasted list, a text file or a recognised screenshot,
/// understood as an author, an author's series, or a book.
class ImportedRecommendation {
  /// 'author', 'series' or 'book'.
  final String kind;

  /// The author as written, maybe only a surname. Empty when unknown.
  final String author;

  /// The series or the book title; empty for an author.
  final String title;

  /// A remark that is neither a title nor a series («отечественное»).
  final String note;

  /// The line it came from, shown when the reading looks doubtful.
  final String line;

  const ImportedRecommendation({
    required this.kind,
    required this.author,
    required this.title,
    required this.line,
    this.note = '',
  });

  /// The name shown on the shelf: the author, the series or the book.
  String get name => kind == 'author' ? author : title;

  ImportedRecommendation copyWith({
    String? kind,
    String? author,
    String? title,
  }) {
    final next = kind ?? this.kind;
    var nextAuthor = author ?? this.author, nextTitle = title ?? this.title;
    // Switching an author to a book keeps the words as the title.
    if (next != 'author' && this.kind == 'author' && nextTitle.isEmpty) {
      nextTitle = nextAuthor;
      nextAuthor = '';
    } else if (next == 'author' &&
        this.kind != 'author' &&
        nextAuthor.isEmpty) {
      nextAuthor = nextTitle;
      nextTitle = '';
    }
    return ImportedRecommendation(
      kind: next,
      author: nextAuthor,
      title: next == 'author' ? '' : nextTitle,
      line: line,
      note: note,
    );
  }

  /// A key that is equal for the same author, series or book written in a
  /// different case, with ё, or with the name and surname swapped.
  String get key {
    final words = (authorWords(author).toList()..sort()).join(' ');
    // A name of signs alone («???») is compared as written: nothing left of
    // it must not make it equal to every other such name.
    final name = words.isEmpty ? author.trim().toLowerCase() : words;
    if (kind == 'author') return 'author:$name';
    final plain = normalizedTitle(title);
    return '$kind:${plain.isEmpty ? title.trim().toLowerCase() : plain}:$name';
  }
}

const _remarks = {
  'отечественное',
  'отечественные',
  'всё',
  'все',
  'любое',
  'любые',
  'разное',
  'ранее',
  'раннее',
  'позднее',
  'избранное',
  'рассказы',
  'повести',
};

final _leadingNumber = RegExp(r'^\s*\d{1,4}\s*(?:[.)\]:]\s*|[-–—]\s+|\s+)');
final _numberWithMark = RegExp(r'^\s*\d{1,4}\s*[.)\]:]\s*');
final _bullet = RegExp(r'^\s*[-–—•*·○◦▪►▸➤✓✔]+\s*');
final _rating = RegExp(r'^\s*\d+(?:[.,]\d+)?\s*(?:/\s*\d+)?\s*$');
final _letters = RegExp(r'[A-Za-zА-Яа-яЁёІіЇїЄєҐґ]');

/// Reads a free-form list: one recommendation per line, numbered or not.
///
/// Understands «Автор (Серия)», «Автор (Книга, Книга)», «Название // Автор»
/// (FantLab-style lists), «Автор — Название», «Автор «Название»» and plain
/// names. Lines without letters (ratings such as «8.7/102») are skipped.
List<ImportedRecommendation> parseRecommendationList(String text) {
  final lines = _repairRecognized(
    text
        .replaceAll('\r', '\n')
        .split('\n')
        .map((l) => l.replaceAll(RegExp(r'\s+'), ' ').trim())
        .where((l) => l.isNotEmpty)
        .toList(),
  );
  final numbered = _isNumbered(lines);
  final result = <ImportedRecommendation>[];
  for (final original in lines) {
    var line = original;
    final mark = numbered ? _leadingNumber : _numberWithMark;
    line = line.replaceFirst(mark, '').replaceFirst(_bullet, '').trim();
    if (_rating.hasMatch(line) || _letters.allMatches(line).length < 2) {
      continue;
    }
    result.addAll(_parseLine(line, original));
  }
  return result;
}

int? _numberOf(String line) => _leadingNumber.hasMatch(line)
    ? int.parse(RegExp(r'\d+').firstMatch(line)![0]!)
    : null;

/// «26 Нортон Андре» is numbered only when the list as a whole is: then a
/// number followed by a space is a position, not part of «451 градус…».
/// Positions go up one by one, or nearly so when lines are missing.
bool _isNumbered(List<String> lines) {
  final numbers = [for (final line in lines) ?_numberOf(line)];
  if (numbers.length < 2 || numbers.length * 2 < lines.length) return false;
  var steps = 0;
  for (var i = 1; i < numbers.length; i++) {
    final step = numbers[i] - numbers[i - 1];
    if (step >= 1 && step <= 3) steps++;
  }
  return steps * 2 >= numbers.length - 1;
}

/// Undoes the usual misreadings of a recognised screenshot: «З —» for
/// «3 —» at the start of a numbered line, and «Н» or «П» for the «//» that
/// the other lines of the same list have.
List<String> _repairRecognized(List<String> lines) {
  const digits = {'З': '3', 'з': '3', 'б': '6', 'О': '0', 'O': '0', 'l': '1'};
  final slashes = lines.where((l) => l.contains('//')).length >= 2;
  final misread = RegExp(r'\s(?:Н|П|И|/|\||II|ll|11|\\\\)\s');
  return [
    for (final (i, original) in lines.indexed)
      () {
        var line = original;
        final number = RegExp(r'^([ЗзбОOl])(?=\s*[-–—.)])').firstMatch(line);
        if (number != null) {
          final digit = digits[number.group(1)]!, value = int.parse(digit);
          // Only where that number is due: «О. Генри» is a name.
          if (i > 0 && _numberOf(lines[i - 1]) == value - 1 ||
              i + 1 < lines.length && _numberOf(lines[i + 1]) == value + 1) {
            line = digit + line.substring(1);
          }
        }
        if (slashes && !line.contains('//')) {
          final match = misread.allMatches(line).lastOrNull;
          if (match != null) {
            line = line.replaceRange(match.start, match.end, ' // ');
          }
        }
        return line;
      }(),
  ];
}

List<ImportedRecommendation> _parseLine(String line, String original) {
  ImportedRecommendation entry(
    String kind,
    String author,
    String title, {
    String note = '',
  }) => ImportedRecommendation(
    kind: kind,
    author: _clean(author),
    title: _clean(title),
    line: original,
    note: note,
  );

  // «Ещё один великолепный миф // Роберт Асприн»
  final slashes = line.indexOf('//');
  if (slashes > 0) {
    final title = line.substring(0, slashes),
        author = line.substring(slashes + 2);
    if (_clean(title).isNotEmpty) return [entry('book', author, title)];
  }

  // «Пратчетт (Плоский мир)», «Логинов (Колодезь, Многорукий бог)»
  final paren = RegExp(r'^(.*?)\s*[(\[](.+?)[)\]]\s*(.*)$').firstMatch(line);
  if (paren != null && _clean(paren.group(1)!).isNotEmpty) {
    final author = '${paren.group(1)} ${paren.group(3)}';
    final inner = _clean(paren.group(2)!);
    if (_remarks.contains(inner.toLowerCase())) {
      return [entry('author', author, '', note: inner)];
    }
    final parts = inner
        .split(RegExp(r'\s*[,;]\s*'))
        .map(_clean)
        .where((p) => p.isNotEmpty)
        .toList();
    return [
      for (final part in parts)
        if (_remarks.contains(part.toLowerCase()))
          entry('author', author, '', note: part)
        else
          entry('series', author, part),
    ];
  }

  // «Желязны «Хроники Амбера»», «Желязны "Хроники Амбера"»
  final quoted = RegExp(r'[«"“„](.+?)[»"”“]').firstMatch(line);
  if (quoted != null) {
    final author = line.replaceRange(quoted.start, quoted.end, ' ');
    return [entry('book', author, quoted.group(1)!)];
  }

  // «Желязны — Девять принцев Амбера» or «Девять принцев Амбера — Желязны»
  final dash = RegExp(r'\s+[-–—]\s+|:\s+').firstMatch(line);
  if (dash != null) {
    final left = line.substring(0, dash.start),
        right = line.substring(dash.end);
    if (_clean(left).isNotEmpty && _clean(right).isNotEmpty) {
      return looksLikePersonName(_clean(left)) ||
              !looksLikePersonName(_clean(right))
          ? [entry('book', left, right)]
          : [entry('book', right, left)];
    }
  }

  return looksLikePersonName(_clean(line))
      ? [entry('author', line, '')]
      : [entry('book', '', line)];
}

String _clean(String value) => value
    .replaceAll(RegExp(r'\s+'), ' ')
    .replaceAll(RegExp(r'^[\s,.;:–—\-]+|[\s,.;:–—\-]+$'), '')
    .trim();

/// One to four capitalised words of letters: «Гейман Нил», «Ле Гуинн Урсула»,
/// «Лайон Спрег де Камп». Not «МИФОтолкования» or «Плоский мир».
bool looksLikePersonName(String value) {
  final words = value.split(' ').where((w) => w.isNotEmpty).toList();
  if (words.isEmpty || words.length > 5) return false;
  const particles = {'де', 'ле', 'ла', 'дю', 'фон', 'ван', 'дер', 'и', 'du'};
  var capitalised = 0;
  for (final word in words) {
    if (particles.contains(word.toLowerCase())) continue;
    final bare = word.replaceAll(
      RegExp(
        r'[.\-’'
        "'"
        r']',
      ),
      '',
    );
    if (bare.isEmpty) continue;
    final match = RegExp(
      r'^[A-ZА-ЯЁІЇЄҐ][a-zа-яёіїєґ]*(?:-[A-ZА-ЯЁІЇЄҐ]?[a-zа-яёіїєґ]+)*$',
    );
    if (!match.hasMatch(
      word.replaceAll(
        RegExp(
          r'[.’'
          "'"
          r']',
        ),
        '',
      ),
    )) {
      return false;
    }
    capitalised++;
  }
  return capitalised > 0;
}

/// Lowercased words of a name, without ё, initials and particles; equal sets
/// mean the same person whatever the order («Деннинг Трой», «Трой Деннинг»).
Set<String> authorWords(String name) => {
  for (final w
      in name
          .toLowerCase()
          .replaceAll('ё', 'е')
          .split(RegExp(r'[^\p{L}\p{M}]+', unicode: true)))
    // One letter is an initial, except in scripts where it is a word.
    if ((w.length > 1 || RegExp(r'^\p{Lo}$', unicode: true).hasMatch(w)) &&
        !const {'де', 'ле', 'ла', 'дю', 'фон', 'ван', 'дер'}.contains(w))
      w,
};

/// Whether two spellings name the same author: one name's words contain the
/// other's («Асприн» and «Роберт Линн Асприн», «Дяченко» and «Марина и
/// Сергей Дяченко»). Spelling variants beyond that are not guessed.
bool sameAuthor(String a, String b) {
  final x = authorWords(a), y = authorWords(b);
  if (x.isEmpty || y.isEmpty) return false;
  return x.length <= y.length ? y.containsAll(x) : x.containsAll(y);
}

/// Letters and digits of any script, in lower case and without ё.
String normalizedTitle(String title) => title
    .toLowerCase()
    .replaceAll('ё', 'е')
    .replaceAll(RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true), ' ')
    .trim();

/// How well [label] answers [wanted]: the share of [wanted]'s significant
/// word stems found in [label]. «Цикл Льда и Огня» finds «Песнь льда и
/// огня» (0.67), «Нарния» finds «Хроники Нарнии».
double titleMatch(String wanted, String label) {
  Set<String> stems(String s) => {
    for (final w in normalizedTitle(s).split(' '))
      if (w.length >= 3 && !const {'цикл', 'серия', 'трилогия'}.contains(w))
        w.length > 5 ? w.substring(0, 5) : w,
  };
  final want = stems(wanted), have = stems(label);
  if (want.isEmpty) return 0;
  var found = 0;
  for (final w in want) {
    if (have.any((h) => h.startsWith(w) || w.startsWith(h))) found++;
  }
  return found / want.length;
}

/// Finds a book in the personal library by title (and author, when both
/// sides know it). Returns the library status, such as «Завершённая».
typedef LibraryLookup = String? Function(String title, List<String> authors);

LibraryLookup libraryLookup(
  Iterable<({String title, String authors, String status})> items,
) {
  final byTitle = <String, List<({String authors, String status})>>{};
  for (final item in items) {
    final key = normalizedTitle(item.title);
    if (key.isEmpty) continue;
    (byTitle[key] ??= []).add((authors: item.authors, status: item.status));
  }
  return (title, authors) {
    final found = byTitle[normalizedTitle(title)];
    if (found == null) return null;
    final author = authors.join(' ');
    for (final item in found) {
      if (author.isEmpty ||
          item.authors.isEmpty ||
          sameAuthor(author, item.authors)) {
        return item.status;
      }
    }
    return null;
  };
}

/// Marks lines that repeat each other or something already on the shelf.
/// Returns, for each entry, why it should not be added again, or null.
List<String?> importDuplicates(
  List<ImportedRecommendation> entries,
  List<RecommendedBook> shelf,
) {
  final seen = <String>{};
  return [
    for (final e in entries)
      if (!seen.add(e.key))
        'повтор в списке'
      else if (shelf.any((b) => _onShelf(e, b)))
        'уже записано'
      else
        null,
  ];
}

bool _onShelf(ImportedRecommendation e, RecommendedBook b) {
  final bookAuthor = b.catalog.authors.join(' ');
  if (e.kind == 'author') {
    return b.kind == 'author' && sameAuthor(e.author, b.catalog.title);
  }
  final title = normalizedTitle(e.title);
  if (title.isEmpty || normalizedTitle(b.catalog.title) != title) return false;
  return e.author.isEmpty ||
      bookAuthor.isEmpty ||
      sameAuthor(e.author, bookAuthor);
}

/// The shelf entry for an imported line.
RecommendedBook importedToRecommendation(
  ImportedRecommendation entry, {
  required String id,
  required Map<String, int?> categories,
  required String createdAt,
}) {
  final title = entry.kind == 'author' ? entry.author : entry.title;
  return RecommendedBook(
    id: id,
    kind: entry.kind,
    catalog: CatalogBook(
      source: 'manual',
      sourceId: '',
      sourceUrl: '',
      data: {
        'title': title,
        'authors': entry.kind == 'author' || entry.author.isEmpty
            ? <String>[]
            : [entry.author],
        if (entry.kind == 'series') 'series': entry.title,
      },
    ),
    notes: entry.note,
    categories: categories,
    createdAt: createdAt,
  );
}
