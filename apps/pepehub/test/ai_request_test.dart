import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/recommendations/ai_request.dart';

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
    expect(continueRequest(first), contains('последняя «Книга 2»'));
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

  test('hostile text does not hang the reader', () {
    final watch = Stopwatch()..start();
    expect(parseAiAnswer('{' * 600000), isNull);
    expect(watch.elapsed, lessThan(const Duration(seconds: 20)));
  });

  test('books are laid out by series in reading order', () {
    final answer = parseAiAnswer(
      '{"author": "А Б", "books": [${_book(2)}, ${_book(1)}, ${_book(7, series: '')}], "complete": true}',
    )!;
    final works = aiBibliography(answer, 'А Б');
    expect(works.series.single.name, 'Хроники Амбера');
    expect(works.series.single.books.map((b) => b.title), [
      'Книга 1',
      'Книга 2',
    ]);
    expect(works.standalone.single.title, 'Книга 7');
    final again = AiAnswer.fromJson(answer.toJson());
    expect(
      again.books.map((b) => b.sourceId),
      answer.books.map((b) => b.sourceId),
    );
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
