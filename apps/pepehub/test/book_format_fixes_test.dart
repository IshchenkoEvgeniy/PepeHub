import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/reader/epub.dart';
import 'package:pepehub/reader/reader_layout.dart';
import 'package:pepehub/reader/reader_rebase.dart';
import 'package:pepehub/reader/reading_library.dart';
import 'package:pepehub/reader/text_book.dart';

Uint8List _zip(Map<String, List<int>> files) {
  final archive = Archive();
  files.forEach((name, bytes) => archive.add(ArchiveFile.bytes(name, bytes)));
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Uint8List _epub(
  List<String> chapters, [
  Map<String, List<int>> files = const {},
]) => _zip({
  'mimetype': utf8.encode('application/epub+zip'),
  'META-INF/container.xml': utf8.encode(
    '<container><rootfiles><rootfile full-path="b.opf"/></rootfiles></container>',
  ),
  'b.opf': utf8.encode(
    '<package xmlns:dc="http://purl.org/dc/elements/1.1/"><metadata><dc:title>Книга</dc:title></metadata><manifest>'
    '${[for (var i = 0; i < chapters.length; i++) '<item id="c$i" href="c$i.xhtml" media-type="application/xhtml+xml"/>'].join()}'
    '</manifest><spine>${[for (var i = 0; i < chapters.length; i++) '<itemref idref="c$i"/>'].join()}</spine></package>',
  ),
  for (var i = 0; i < chapters.length; i++)
    'c$i.xhtml': utf8.encode(chapters[i]),
  ...files,
});

Uint8List _bytes(String text) => Uint8List.fromList(utf8.encode(text));

String _fb2(String body, {String tail = ''}) =>
    '<?xml version="1.0" encoding="UTF-8"?><FictionBook xmlns:l="http://www.w3.org/1999/xlink"><description><title-info>'
    '<book-title>Книга</book-title></title-info></description><body><section>$body</section></body>$tail</FictionBook>';

String _p(String text, {String? style}) =>
    '<w:p>${style == null ? '' : '<w:pPr><w:pStyle w:val="$style"/></w:pPr>'}<w:r><w:t>$text</w:t></w:r></w:p>';

Uint8List _docx(String body, {String? styles}) => _zip({
  'word/document.xml': utf8.encode(
    '<w:document xmlns:w="w" xmlns:mc="mc"><w:body>$body</w:body></w:document>',
  ),
  if (styles != null)
    'word/styles.xml': utf8.encode('<w:styles xmlns:w="w">$styles</w:styles>'),
});

List<List<String>> _text(EpubBook book) => [
  for (final chapter in book.chapters) chapter.paragraphs,
];

void main() {
  group('EPUB', () {
    test('a style rule for a state or position does not stop the book', () {
      for (final selector in ['a:hover', 'p:nth-of-type(2)', 'p::first-line']) {
        final book = parseEpub(
          _epub([
            '<html><head><style>$selector{font-weight:bold} p{font-style:italic}</style></head><body><p>Текст</p></body></html>',
          ]),
        );
        expect(_text(book), [
          ['Текст'],
        ]);
        expect(book.chapters.single.markup.any((m) => m.italic), isTrue);
      }
    });

    test('chapters with self-closed tags keep their text', () {
      final book = parseEpub(
        _epub([
          '<html><head><title/><script src="a.js"/></head><body><p>Первая</p></body></html>',
          '<html><head><title>x</title></head><body><a id="q"/><div/><p>Вторая<br/>строка</p><img src="n.png"/></body></html>',
        ]),
      );
      expect(_text(book), [
        ['Первая'],
        ['Вторая', 'строка'],
      ]);
    });

    test('pictures after the first 12 MB are shown', () {
      final book = parseEpub(
        _epub(
          [
            for (var i = 0; i < 8; i++)
              '<html><body><p>Глава $i</p><img src="p$i.png"/></body></html>',
          ],
          {for (var i = 0; i < 8; i++) 'p$i.png': Uint8List(3000000)},
        ),
      );
      expect(book.chapters.map((c) => c.illustrations.length), everyElement(1));
    });
  });

  group('FB2', () {
    test('a zipped book is held to the limit of a plain one', () {
      final book = _bytes(
        _fb2(
          '<p>Текст</p>',
          tail: '<binary id="i">${'A' * (34 << 20)}</binary>',
        ),
      );
      expect(_text(parseTextBook(_zip({'a.fb2': book}), 'a.fb2.zip')), [
        ['Текст'],
      ]);
    });

    test('table rows are paragraphs', () {
      final book = parseTextBook(
        _bytes(
          _fb2(
            '<p>До</p><table><tr><th>Год</th><th>Событие</th></tr>\n<tr><td>988</td><td><strong>Крещение</strong> Руси</td></tr></table><p>После</p>',
          ),
        ),
        'a.fb2',
      );
      expect(_text(book), [
        ['До', 'Год │ Событие', '988 │ Крещение Руси', 'После'],
      ]);
    });

    test('a note mark inside and after a table points at its own text', () {
      final book = parseTextBook(
        _bytes(
          _fb2(
            '<table><tr><td>Год</td><td>988<a l:href="#n1" type="note">[1]</a></td></tr></table><p>Конец<a l:href="#n1" type="note">[1]</a></p>',
            tail: '<body name="notes"><section id="n1"><p>Сноска</p></section></body>',
          ),
        ),
        'a.fb2',
      );
      final chapter = book.chapters.first,
          text = chapter.paragraphs.join('\n\n');
      expect(chapter.footnotes, hasLength(2));
      for (final note in chapter.footnotes) {
        expect(text.substring(note.start, note.end), '[1]');
      }
    });
  });

  group('damaged and old encodings', () {
    test('a cut letter does not change the encoding of the book', () {
      final cut = Uint8List.fromList([...utf8.encode('Привет, мир'), 0xD0]);
      expect(
        _text(parseTextBook(cut, 'a.txt')).single.single,
        startsWith('Привет, мир'),
      );
      final source = _fb2('<p>Привет, мир</p>'), at = source.indexOf(', мир');
      final broken = Uint8List.fromList([
        ...utf8.encode(source.substring(0, at)),
        0xD0,
        ...utf8.encode(source.substring(at)),
      ]);
      expect(
        _text(parseTextBook(broken, 'a.fb2')).single.single,
        contains('Привет'),
      );
    });

    test('Windows-1251 is still recognized without a declaration', () {
      final bytes = Uint8List.fromList([0xCF, 0xF0, 0xE8, 0xE2, 0xE5, 0xF2]);
      expect(_text(parseTextBook(bytes, 'a.txt')).single, ['Привет']);
    });

    test('page breaks and the DOS end mark are not binary data', () {
      expect(
        _text(parseTextBook(_bytes('Одна\x0cДве\x1a'), 'a.txt')).single
            .join('\n'),
        'Одна\nДве',
      );
      expect(
        () => parseTextBook(_bytes('PK\x00\x00\x03\x04'), 'a.txt'),
        throwsFormatException,
      );
      expect(
        () => parseTextBook(_bytes('a\x01\x02\x03\x04b\x05\x06'), 'a.txt'),
        throwsFormatException,
      );
    });

    test('declared single-byte encodings', () {
      List<String> read(String charset, List<int> word) => _text(
        parseTextBook(
          Uint8List.fromList([
            ...latin1.encode(
              '<html><head><meta charset="$charset"></head><body><p>',
            ),
            ...word,
            ...latin1.encode('</p></body></html>'),
          ]),
          'a.html',
        ),
      ).single;
      expect(read('iso-8859-1', [0x63, 0x61, 0x66, 0xE9]), ['café']);
      expect(read('latin1', [0x63, 0x61, 0x66, 0xE9]), ['café']);
      expect(read('iso-8859-5', [0xBF, 0xE0, 0xD8, 0xD2, 0xD5, 0xE2, 0xF1]), [
        'Приветё',
      ]);
      expect(read('cp866', [0x8F, 0xE0, 0xA8, 0xA2, 0xA5, 0xE2, 0xF1]), [
        'Приветё',
      ]);
      expect(read('x-unknown', utf8.encode('Привет')), ['Привет']);
    });

    test('RTF letters follow the character set of their font', () {
      final book = parseTextBook(
        _bytes(
          r"{\rtf1\ansi\ansicpg1252\deff0{\fonttbl{\f0\fcharset204 Arial;}{\f1\fcharset0 Times;}}\'cf\'f0{\f1 caf\'e9}\'e8}",
        ),
        'a.rtf',
      );
      expect(_text(book), [
        ['Прcaféи'],
      ]);
    });
  });

  group('DOCX', () {
    test('text of a frame is shown once', () {
      final frame = '<w:txbxContent>${_p('Цитата')}</w:txbxContent>';
      final book = parseTextBook(
        _docx(
          '<w:p><w:r><w:t>До</w:t></w:r><w:r><mc:AlternateContent><mc:Choice>$frame</mc:Choice><mc:Fallback>$frame</mc:Fallback></mc:AlternateContent></w:r></w:p>${_p('После')}',
        ),
        'a.docx',
      );
      expect(_text(book), [
        ['До', 'Цитата', 'После'],
      ]);
    });

    const russian =
        '<w:style w:styleId="1"><w:name w:val="heading 1"/></w:style>'
        '<w:style w:styleId="2"><w:name w:val="heading 2"/></w:style>'
        '<w:style w:styleId="my"><w:name w:val="Моя глава"/><w:basedOn w:val="1"/></w:style>';
    final manuscript = _docx(
      '${_p('Титул')}${_p('Глава первая', style: '1')}${_p('Текст один')}${_p('Сцена', style: '2')}${_p('Текст два')}'
      '${_p('Глава вторая', style: 'my')}${_p('Текст три')}',
      styles: russian,
    );

    test('headings of any Word language make chapters', () {
      final book = parseTextBook(manuscript, 'a.docx');
      expect(book.chapters.map((c) => c.title), [
        'a',
        'Глава первая',
        'Глава вторая',
      ]);
      expect(_text(book), [
        ['Титул'],
        ['Глава первая', 'Текст один', 'Сцена', 'Текст два'],
        ['Глава вторая', 'Текст три'],
      ]);
      final second = book.chapters[1], text = second.paragraphs.join('\n\n');
      expect(
        {
          for (final m in second.markup)
            if (m.heading != 0) text.substring(m.start, m.end): m.heading,
        },
        {'Глава первая': 1, 'Сцена': 2},
      );
    });

    test('a saved place and quote move with the new chapters', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = Repository(db), library = ReadingLibrary(repo);
      ReaderDocument load(int layout) =>
          ReaderDocument(parseTextBook(manuscript, 'a.docx', layout: layout));
      final before = load(8), after = load(currentBookLayout);
      expect(before.texts, hasLength(1));
      final at = before.texts.single.indexOf('Текст три');
      await repo.setMeta('reader-layout-version:h', '8');
      await library.update('reader:h', {
        'chapter': 0,
        'textOffset': at,
        'layoutVersion': 2,
      });
      await migrateReaderLayout(
        library,
        'h',
        after,
        () async => before,
        sourceLayout: (v) async => load(v),
      );
      final saved = await library.value('reader:h');
      expect(
        after.texts[saved['chapter'] as int].substring(
          saved['textOffset'] as int,
        ),
        'Текст три',
      );
    });
  });

  test('places move over text that a new layout adds or drops', () async {
    final chapters = [
      '<html><head><title/></head><body><p>Потерянная глава</p></body></html>',
      '<html><body><p>***</p><p>Начало второй</p><p>***</p><p>Нужное место</p></body></html>',
    ];
    final fb2 = _bytes(
      _fb2(
        '<p>***</p><table><tr><td>1</td></tr></table><p>***</p><p>Нужное место</p>',
      ),
    );
    for (final (name, bytes) in [('a.epub', _epub(chapters)), ('a.fb2', fb2)]) {
      final db = AppDatabase(NativeDatabase.memory());
      final repo = Repository(db), library = ReadingLibrary(repo);
      ReaderDocument load(int layout) =>
          ReaderDocument(parseTextBook(bytes, name, layout: layout));
      final before = load(8), after = load(currentBookLayout);
      final chapter = before.texts.indexWhere((t) => t.contains('Нужное'));
      final start = before.texts[chapter].indexOf('место');
      await repo.setMeta('reader-layout-version:h', '8');
      await library.update('reading-note:n', {
        'id': 'n',
        'hash': 'h',
        'chapter': chapter,
        'start': start,
        'end': start + 5,
        'quote': 'место',
      });
      await migrateReaderLayout(
        library,
        'h',
        after,
        () async => before,
        sourceLayout: (v) async => load(v),
      );
      final note = await library.value('reading-note:n');
      expect(
        after.texts[note['chapter'] as int].substring(
          note['start'] as int,
          note['end'] as int,
        ),
        'место',
        reason: name,
      );
      await db.close();
    }
  });
}
