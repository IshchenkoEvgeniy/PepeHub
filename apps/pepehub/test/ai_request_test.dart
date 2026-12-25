import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/recommendations/ai_request.dart';
import 'package:pepehub/recommendations/book_sections.dart';
import 'package:pepehub/recommendations/recommendation_store.dart';

String _book(int n, {String series = 'Хроники Амбера'}) =>
    '{"title": "Книга $n", "original": "Book $n", "author": null, '
    '"year": ${1970 + n}, "series": "$series", "number": $n, '
    '"genres": ["Фэнтези", "Выдуманный жанр"], "about": "О чём $n"}';

void main() {
  test('an answer with text around the code block is read in full', () {
    final answer = parseAiAnswer(
      'Конечно! Вот список:\n```json\n{"author": "Роджер Желязны", '
      '"author_original": "Roger Zelazny", "books": [${_book(1)}, ${_book(2)}], '
      '"complete": true}\n```\nНужно что-то ещё?',
    )!;
    expect(answer.complete, isTrue);
    expect(answer.author, 'Роджер Желязны');
    expect(answer.originalAuthor, 'Roger Zelazny');
    expect(answer.books.map((b) => b.title), ['Книга 1', 'Книга 2']);
    final data = answer.books.first.data;
    expect(data['originalTitle'], 'Book 1');
    expect(data['authors'], ['Роджер Желязны']);
    expect(data['seriesIndex'], 1);
    expect(data['publicationDate'], '1971');
    expect(data['genres'], ['Фэнтези']);
    expect(data['description'], 'О чём 1');
  });

  test('a broken off answer keeps its whole books and can be continued', () {
    final whole =
        '{"author": "Роджер Желязны", "author_original": "Roger Zelazny", '
        '"books": [${_book(1)}, ${_book(2)}, ${_book(3)}';
    final first = parseAiAnswer(whole.substring(0, whole.length - 30))!;
    expect(first.complete, isFalse);
    expect(first.books, hasLength(2));
    expect(first.author, 'Роджер Желязны');
    final more = continueRequest(authorRequest('Желязны'), first);
    expect(more, contains('автор «Желязны»'));
    expect(more, contains('уже получена: «Книга 1», «Книга 2».'));
    final next = parseAiAnswer(
      '{"author": "Роджер Желязны", "books": [${_book(2)}, ${_book(3)}], "complete": true}',
    )!;
    final all = first.and(next);
    expect(all.books.map((b) => b.title), ['Книга 1', 'Книга 2', 'Книга 3']);
    expect(all.complete, isTrue);
  });

  test('curly quotes, trailing commas and nulls are forgiven', () {
    final answer = parseAiAnswer(
      '{“books”: [{“title”: “Дюна”, “author”: “Фрэнк Герберт”, '
      '“series”: “null”, “number”: null,},], “complete”: true}',
    )!;
    expect(answer.books.single.title, 'Дюна');
    expect(answer.books.single.data.containsKey('series'), isFalse);
  });

  test('other text and the request itself are not an answer', () {
    expect(parseAiAnswer('Привет, купи хлеба'), isNull);
    expect(parseAiAnswer('{"books": [], "complete": true}'), isNull);
    expect(parseAiAnswer(authorRequest('Желязны')), isNull);
    expect(parseAiAnswer(findRequest('про Марс')), isNull);
    // The whole chat copied: the example is not a book.
    final both = parseAiAnswer(
      '${authorRequest('Желязны')}\n{"author": "Желязны", "books": [${_book(1)}], "complete": true}',
    )!;
    expect(both.books.single.title, 'Книга 1');
  });

  test('one request serves a list of any length and a single book', () {
    final request = findRequest('все книги Конна Иггульдена по циклам');
    expect(request, contains('число не ограничено'));
    expect(request, contains('от одного до пяти'));
    // The whole chat copied, and the answer in it broke off: the mark in the
    // request does not make it whole.
    final cut = parseAiAnswer(
      '$request\n{"author": "А Б", "books": [${_book(1)}, ${_book(2)}, {"title": "Кни',
    )!;
    expect(cut.books, hasLength(2));
    expect(cut.complete, isFalse);
  });

  test('an answer is laid out by author, cycle and the cycle inside', () {
    String book(String title, String author, [String? cycle, String? sub]) =>
        '{"title": "$title", "author": "$author", "series": ${cycle == null ? null : '"$cycle"'}, "subseries": ${sub == null ? null : '"$sub"'}}';
    List<String> lines(String books) => [
      for (final s in bookSections(
        parseAiAnswer('{"books": [$books], "complete": true}')!.books,
        card: (b) => b,
        byAuthor: true,
      ))
        '${'  ' * s.inside.length}${s.level.name} ${s.title} ${s.books.length}/${s.all.length}',
    ];
    final pratchett = [
      book('Цвет волшебства', 'Терри Пратчетт', 'Плоский мир'),
      book('Творцы заклинаний', 'Терри Пратчетт', 'Плоский мир', 'Ведьмы'),
      book('Вещие сестрички', 'Терри Пратчетт', 'Плоский мир', 'Ведьмы'),
      book('Народ', 'Терри Пратчетт'),
    ].join(',');
    expect(lines(pratchett), [
      'cycle Плоский мир 1/3',
      '  subcycle Ведьмы 2/2',
      'rest Вне циклов 1/1',
    ]);
    expect(lines('$pratchett, ${book('Дюна', 'Фрэнк Герберт', 'Дюна')}'), [
      'author Терри Пратчетт 0/4',
      '  cycle Плоский мир 1/3',
      '    subcycle Ведьмы 2/2',
      '  rest Вне циклов 1/1',
      'author Фрэнк Герберт 0/1',
      '  cycle Дюна 1/1',
    ]);
  });

  test('two authors may name a cycle alike', () {
    CatalogBook book(String title, String author, num n) => CatalogBook(
      source: aiSource,
      sourceId: title,
      sourceUrl: '',
      data: {
        'title': title,
        'authors': [author],
        'series': 'Хроники',
        'seriesNumber': '$n',
        // An old number, corrected by hand since.
        'seriesIndex': 99 - n,
      },
    );
    final sections = bookSections([
      book('Б2', 'Борис Б', 2),
      book('А1', 'Анна А', 1),
      book('Б1', 'Борис Б', 1),
    ], card: (b) => b);
    expect(
      [for (final s in sections) s.books.map((b) => b.title).join(' ')],
      ['Б1 Б2', 'А1'],
    );
  });

  test('hostile text does not hang the reader', () {
    final watch = Stopwatch()..start();
    expect(parseAiAnswer('{' * 600000), isNull);
    expect(watch.elapsed, lessThan(const Duration(seconds: 20)));
  });

  test('the request carries only the words it was given', () {
    expect(
      authorRequest('Кук', series: 'Чёрный отряд'),
      contains('цикл «Чёрный отряд»'),
    );
    expect(findRequest(' про Марс '), contains('«про Марс»'));
  });

  test('shared text is split into a line, a link and a note', () {
    final note = sharedNote(
      'Гиперион — Дэн Симмонс\nСоветуют всем\nhttps://t.me/books/1',
    );
    expect(note.line, 'Гиперион — Дэн Симмонс');
    expect(note.seen, 'https://t.me/books/1');
    expect(note.note, 'Советуют всем');
    expect(sharedNote('https://example.com/a').line, '');
  });
}
