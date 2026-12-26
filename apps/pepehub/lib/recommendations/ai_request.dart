import 'dart:convert';

import 'recommendation_genres.dart';
import 'recommendation_import.dart';
import 'recommendation_store.dart';

/// An AI assistant the user already has. PepeHub writes the request and
/// reads the answer; the user carries both, so no key or account is stored.
class AiService {
  final String id, name, site;

  /// The Android application, tried before the site.
  final String package;
  const AiService(this.id, this.name, this.site, this.package);
}

const aiServices = [
  AiService(
    'gemini',
    'Gemini',
    'https://gemini.google.com/app',
    'com.google.android.apps.bard',
  ),
  AiService('chatgpt', 'ChatGPT', 'https://chatgpt.com/', 'com.openai.chatgpt'),
  AiService(
    'claude',
    'Claude',
    'https://claude.ai/new',
    'com.anthropic.claude',
  ),
  AiService(
    'deepseek',
    'DeepSeek',
    'https://chat.deepseek.com/',
    'com.deepseek.chat',
  ),
];

const aiServiceKey = 'recommendations-ai-service';

AiService aiServiceOf(String? id) =>
    aiServices.where((s) => s.id == id).firstOrNull ?? aiServices.first;

const _exampleTitle = 'название на русском';

final _bookFormat = '''
{"title": "$_exampleTitle", "original": "название на языке оригинала", "author": "автор на русском", "year": 1990, "series": "цикл на русском", "subseries": null, "number": 1, "genres": ["Фантастика"], "about": "одно короткое предложение без спойлеров"}''';

final _rules =
    '''
Правила:
- Только существующие книги. Если не уверен, что книга есть, не включай её.
- Проверь список по поиску в интернете, если он тебе доступен.
- Русское название бери из русского издания; если его не было, переведи сам.
- subseries: подцикл внутри большого цикла, например series «Плоский мир», subseries «Ведьмы». Если подциклов нет, пиши null. number: номер книги в самом цикле, series.
- Чего не знаешь, пиши null. Ссылки и обложки не нужны.
- Жанры выбирай только из списка: ${standardGenres.join(', ')}.
- Ответь одним блоком кода JSON, без текста до и после него.''';

/// Asks for every book of [author], or for the books of one [series].
String authorRequest(String author, {String series = ''}) =>
    '''
Составь полный список книг: ${[if (author.isNotEmpty) 'автор «$author»', if (series.isNotEmpty) 'цикл «$series»'].join(', ')}.
Включи романы, повести и авторские сборники. Отдельные рассказы, переиздания и чужие антологии не включай. Сначала циклы, книги в них по порядку чтения, затем книги вне циклов.

Формат ответа:
{"author": "имя на русском", "author_original": "имя на языке оригинала", "books": [${_bookFormat.trim()}], "complete": true}

У книги вне цикла series и number равны null. Поле author у книги указывай, только если авторов несколько. "complete": true ставь в самом конце, когда перечислены все книги.
$_rules''';

/// [request] again, for the books the [answer] has not named. It holds the
/// whole question, so it works in a new conversation too.
String continueRequest(String request, AiAnswer answer) =>
    '''
$request

Часть списка уже получена: ${answer.books.map((b) => '«${b.title}»').join(', ')}.
Не повторяй эти книги, перечисли в том же формате все остальные.''';

/// Asks whatever the user wrote: for a list of books, however long, or for
/// one book remembered by its title, plot or a scrap of memory.
String findRequest(String text) =>
    '''
Запрос о книгах: «${text.trim()}».

Пойми, что нужно, и ответь одним из двух способов:
1. Просят список (все книги автора, цикл, книги по теме): перечисли все подходящие книги, число не ограничено. Для автора это все романы, повести и авторские сборники: сначала циклы, в каждом все книги по порядку чтения, затем книги вне циклов. Не ограничивайся первыми книгами циклов и самыми известными.
2. Ищут одну книгу (название, сюжет, то, что запомнилось): дай от одного до пяти вариантов, самый вероятный первым.

Формат ответа:
{"author": "имя на русском", "author_original": "имя на языке оригинала", "books": [${_bookFormat.trim()}], "complete": true}

Общие author и author_original указывай, если все книги одного автора, иначе null. У книги вне цикла series и number равны null. "complete": true ставь, когда перечислено всё. Если список не помещается в один ответ, закончи на целой книге и поставь "complete": false.
$_rules''';

/// Asks for the genre and cycle of what is already written down.
String sortRequest(
  List<({String kind, String title, String author})> records,
) =>
    '''
Определи жанры и циклы. Список:
${[for (final (i, r) in records.indexed) '${i + 1}. ${switch (r.kind) {
        'author' => 'Автор',
        'series' => 'Цикл',
        _ => 'Книга',
      }}: ${r.title}${r.author.isEmpty ? '' : ' (${r.author})'}'].join('\n')}

Ответь на каждую строку списка одним объектом. line это номер строки, title повтори из списка. Для автора и цикла укажи один или два главных жанра, а series, subseries и number оставь null.

Формат ответа:
{"books": [{"line": 1, ${_bookFormat.trim().substring(1)}], "complete": true}

"complete": true ставь, когда разобраны все строки.
$_rules''';

/// What the user or an earlier answer already filled in.
Map<String, dynamic> filledFields(Map<String, dynamic> data) => {
  for (final e in data.entries)
    if (e.value != null &&
        '${e.value}'.trim().isNotEmpty &&
        !(e.value is List && (e.value as List).isEmpty))
      e.key: e.value,
};

/// [card] with its empty fields taken from the [answer] about it. A cycle is
/// taken whole or not at all: its number means nothing beside another name.
CatalogBook filledFromAnswer(
  CatalogBook card,
  CatalogBook answer, {
  String kind = 'book',
}) {
  final own = filledFields(card.data);
  final cycle = kind == 'book' && own['series'] == null;
  return card.withData({
    ...card.data,
    for (final key in [
      if (kind == 'book') ...[
        'originalTitle',
        'authors',
        'publicationDate',
        'description',
      ],
      if (cycle) ...['series', 'subseries', 'seriesIndex', 'seriesNumber'],
    ])
      if (own[key] == null && answer.data[key] != null) key: answer.data[key],
  });
}

/// What was read from an assistant's answer.
class AiAnswer {
  final String author, originalAuthor;
  final List<CatalogBook> books;

  /// False when the text broke off before its end.
  final bool complete;
  const AiAnswer({
    this.author = '',
    this.originalAuthor = '',
    required this.books,
    required this.complete,
  });

  /// This answer with the books of the [next] part added.
  AiAnswer and(AiAnswer next) {
    final known = {for (final b in books) b.sourceId};
    return AiAnswer(
      author: author.isEmpty ? next.author : author,
      originalAuthor: originalAuthor.isEmpty
          ? next.originalAuthor
          : originalAuthor,
      books: [...books, ...next.books.where((b) => known.add(b.sourceId))],
      complete: next.complete,
    );
  }

  AiAnswer withBooks(List<CatalogBook> books) => AiAnswer(
    author: author,
    originalAuthor: originalAuthor,
    books: books,
    complete: complete,
  );

  Map<String, dynamic> toJson() => {
    'author': author,
    'originalAuthor': originalAuthor,
    'complete': complete,
    'books': [for (final b in books) b.data],
  };

  factory AiAnswer.fromJson(Map<String, dynamic> json) => AiAnswer(
    author: '${json['author'] ?? ''}',
    originalAuthor: '${json['originalAuthor'] ?? ''}',
    complete: json['complete'] != false,
    books: [
      for (final b in json['books'] as List? ?? const [])
        if (b is Map) _card(Map<String, dynamic>.from(b)),
    ],
  );
}

CatalogBook _card(Map<String, dynamic> data) {
  final original = normalizedTitle('${data['originalTitle'] ?? ''}');
  return CatalogBook(
    source: aiSource,
    // The same book named twice, in two answers, is one card.
    sourceId:
        '${original.isEmpty ? normalizedTitle('${data['title']}') : original}'
        '|${(authorWords(strings(data['authors']).firstOrNull ?? '').toList()..sort()).join(' ')}',
    sourceUrl: '',
    data: data,
  );
}

const _longestAnswer = 600000;

/// Reads an answer copied from an assistant. Text around the JSON, a missing
/// end and curly quotes are forgiven; null when no book was found in it.
AiAnswer? parseAiAnswer(String text) {
  if (text.length > _longestAnswer) text = text.substring(0, _longestAnswer);
  return _parse(text) ??
      // Some applications «improve» quotes while copying.
      _parse(text.replaceAll(RegExp('[“”„«»]'), '"'));
}

AiAnswer? _parse(String text) {
  final rows = <Map<String, dynamic>>[];
  var author = '', original = '';
  var complete = false;
  void take(Map<String, dynamic> value) {
    if (value['books'] case final List books) {
      if (books.length == 1 &&
          books.first is Map &&
          (books.first as Map)['title'] == _exampleTitle) {
        return;
      }
      author = _text(value['author']);
      original = _text(value['author_original']);
      // Without the mark the brackets still close: the list is whole.
      complete = value['complete'] != false;
      rows.addAll([
        for (final b in books)
          if (b is Map) Map<String, dynamic>.from(b),
      ]);
    } else if (value['title'] != null || value['original'] != null) {
      rows.add(value);
    }
  }

  var i = 0;
  var failures = 0;
  while (true) {
    i = text.indexOf('{', i);
    if (i < 0) break;
    final end = _closing(text, i);
    final value = end == null ? null : _decode(text.substring(i, end));
    if (value != null) {
      take(value);
      i = end!;
    } else {
      // The outer object broke off: read the whole books inside it.
      if (++failures > 500) break;
      i++;
    }
  }
  if (failures > 0) {
    String field(String key) =>
        RegExp('"$key"\\s*:\\s*"([^"]*)"')
            .firstMatch(text.substring(0, text.length.clamp(0, 2000)))
            ?.group(1)
            ?.trim() ??
        '';
    if (RegExp(r'"books"\s*:').hasMatch(text)) {
      original = field('author_original');
      final head = text.split(RegExp(r'"books"\s*:')).first;
      if (RegExp(r'"author"\s*:').hasMatch(head)) author = field('author');
    }
    // The request may be copied along, and it has the mark in its example.
    final last = text.lastIndexOf('"books"');
    complete = RegExp(r'"complete"\s*:\s*true')
        .hasMatch(last < 0 ? text : text.substring(last));
  }
  final seen = <String>{};
  final books = [
    for (final row in rows)
      if (_book(row, author, original) case final book?)
        // Two numbered lines may be the same title: a cycle and its book.
        if (seen.add('${book.data['line'] ?? ''}|${book.sourceId}')) book,
  ];
  if (books.isEmpty) return null;
  return AiAnswer(
    author: author,
    originalAuthor: original,
    books: books,
    complete: complete,
  );
}

/// The index after the brace that closes the one at [start].
int? _closing(String text, int start) {
  var depth = 0;
  var quoted = false;
  for (var i = start; i < text.length; i++) {
    final c = text.codeUnitAt(i);
    if (quoted) {
      if (c == 0x5c) {
        i++;
      } else if (c == 0x22) {
        quoted = false;
      }
    } else if (c == 0x22) {
      quoted = true;
    } else if (c == 0x7b) {
      depth++;
    } else if (c == 0x7d && --depth == 0) {
      return i + 1;
    }
  }
  return null;
}

Map<String, dynamic>? _decode(String raw) {
  for (final text in [raw, raw.replaceAll(RegExp(r',(?=\s*[}\]])'), '')]) {
    try {
      final value = jsonDecode(text);
      return value is Map ? Map<String, dynamic>.from(value) : null;
    } on FormatException {
      // Try without trailing commas.
    }
  }
  return null;
}

String _text(Object? value) {
  final text = value is String || value is num ? '$value'.trim() : '';
  final short = text.length > 2000 ? text.substring(0, 2000) : text;
  return const {'null', '-', '—', 'нет'}.contains(short.toLowerCase())
      ? ''
      : short;
}

CatalogBook? _book(Map<String, dynamic> row, String author, String original) {
  final ownTitle = _text(row['title']), first = _text(row['original']);
  final title = ownTitle.isEmpty ? first : ownTitle;
  // The example from the request, copied along with the answer.
  if (title.isEmpty || title.length > 300 || title == _exampleTitle) {
    return null;
  }
  final own = row['author'] is List
      ? strings(row['author'])
      : _text(row['author'])
            .split(RegExp(r'\s*[,;]\s*'))
            .where((a) => a.isNotEmpty)
            .toList();
  final year = int.tryParse(_text(row['year']));
  final number = num.tryParse(_text(row['number']).replaceAll(',', '.'));
  final series = _text(row['series']);
  final subseries = _text(row['subseries']);
  final genres = [
    for (final g in strings(row['genres']))
      if (standardGenres.any((s) => s.toLowerCase() == g.toLowerCase())) g,
  ];
  final about = _text(row['about']);
  final line = int.tryParse(_text(row['line']));
  return _card({
    'title': title,
    'line': ?line,
    if (first.isNotEmpty && first != title) 'originalTitle': first,
    'authors': own.isNotEmpty
        ? own
        : author.isEmpty
        ? <String>[]
        : [author],
    if (original.isNotEmpty) 'originalAuthor': original,
    if (series.isNotEmpty) 'series': series,
    if (series.isNotEmpty && subseries.isNotEmpty && subseries != series)
      'subseries': subseries,
    if (series.isNotEmpty && number != null) ...{
      'seriesIndex': number,
      'seriesNumber': '$number',
    },
    if (year != null && year > -3000 && year < 2200) 'publicationDate': '$year',
    if (genres.isNotEmpty) 'genres': cleanGenres(genres),
    if (about.isNotEmpty) 'description': about,
  });
}

/// Text shared from another application, as the quick line takes it: the
/// first line, the link it came with, and the rest as a note.
({String line, String seen, String note}) sharedNote(String text) {
  final links = RegExp(r'https?://\S+').allMatches(text).map((m) => m[0]!);
  final lines = [
    for (final l in text.replaceAll(RegExp(r'https?://\S+'), '').split('\n'))
      if (l.trim().isNotEmpty) l.trim(),
  ];
  final first = lines.firstOrNull ?? '';
  return (
    line: first.length > 200 ? '' : first,
    seen: links.firstOrNull ?? '',
    note: (first.length > 200 ? lines : lines.skip(1)).join('\n'),
  );
}
