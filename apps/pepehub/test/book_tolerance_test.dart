import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pepehub/data/database.dart';
import 'package:pepehub/data/repository.dart';
import 'package:pepehub/reader/epub.dart';
import 'package:pepehub/reader/reader_bookmarks.dart';
import 'package:pepehub/reader/reader_layout.dart';
import 'package:pepehub/reader/reader_rebase.dart';
import 'package:pepehub/reader/reading_library.dart';
import 'package:pepehub/reader/text_book.dart';
import 'package:pepehub/video/video_subtitles.dart';

/// An EPUB of [chapters] XHTML bodies and other [files].
Uint8List _epub(List<String> chapters, Map<String, List<int>> files) {
  final n = [for (var i = 0; i < chapters.length; i++) i];
  final archive = Archive();
  void add(String name, List<int> bytes) =>
      archive.add(ArchiveFile.bytes(name, bytes));
  add('mimetype', utf8.encode('application/epub+zip'));
  add(
    'META-INF/container.xml',
    utf8.encode(
      '<container><rootfiles><rootfile full-path="OPS/book.opf"/></rootfiles></container>',
    ),
  );
  add(
    'OPS/book.opf',
    utf8.encode(
      '<package xmlns:dc="http://purl.org/dc/elements/1.1/"><metadata><dc:title>Книга</dc:title></metadata><manifest>'
      '${n.map((i) => '<item id="c$i" href="c$i.xhtml" media-type="application/xhtml+xml"/>').join()}'
      '</manifest><spine>${n.map((i) => '<itemref idref="c$i"/>').join()}</spine></package>',
    ),
  );
  for (final i in n) {
    add('OPS/c$i.xhtml', utf8.encode(chapters[i]));
  }
  files.forEach(add);
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

void main() {
  group('EPUB opens in spite of', () {
    test('more pictures than are shown', () {
      final picture = Uint8List(1150000);
      final book = parseEpub(
        _epub(
          [
            for (var i = 0; i < 40; i++)
              '<html><body><p>Глава $i</p><img src="p$i.png"/><p>${'слово ' * 12000}</p></body></html>',
          ],
          {for (var i = 0; i < 40; i++) 'OPS/p$i.png': picture},
        ),
      );
      expect(book.chapters, hasLength(40));
      expect(book.chapters.last.text, startsWith('Глава 39'));
      expect(book.chapters.first.illustrations, hasLength(1));
    });

    test('a large style sheet shared by hundreds of chapters', () {
      final book = parseEpub(
        _epub(
          [
            for (var i = 0; i < 400; i++)
              '<html><head><link rel="stylesheet" href="s.css"/></head>'
                  '<body><p>Глава $i</p><p>${'слово ' * 300}</p></body></html>',
          ],
          {'OPS/s.css': utf8.encode('/*${'x' * 90000}*/')},
        ),
      );
      expect(book.chapters, hasLength(400));
    });

    test('links in an old encoding', () {
      final book = parseEpub(
        _epub([
          '<html><head><link rel="stylesheet" href="%F1.css"/></head><body>'
              '<p>Текст<a href="%F0.xhtml#n">1</a></p>'
              '<img src="%F0%E8%F1.jpg"/></body></html>',
        ], const {}),
      );
      expect(book.chapters.single.text, contains('Текст'));
    });

    test('and text over the limit is still refused', () {
      expect(
        () => parseEpub(
          _epub([
            for (var i = 0; i < 9; i++)
              '<html><body><p>${'a' * 3900000}</p></body></html>',
          ], const {}),
        ),
        throwsFormatException,
      );
    });
  });

  group('RTF of TextEdit', () {
    final source = Uint8List.fromList(
      latin1.encode(
        '{\\rtf1\\ansi First one.\\\nSecond \\b two\\b0 .\\\r\n\\\nThird.}',
      ),
    );

    test('keeps its paragraphs', () {
      expect(parseTextBook(source, 'a.rtf').chapters.single.paragraphs, [
        'First one.',
        'Second two.',
        'Third.',
      ]);
    });

    test('carries saved places to the new paragraphs', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = Repository(db), library = ReadingLibrary(repo);
      final before = ReaderDocument(parseTextBook(source, 'a.rtf', layout: 7));
      final after = ReaderDocument(parseTextBook(source, 'a.rtf'));
      final old = before.texts.single.indexOf('Third');
      expect(before.texts.single, isNot(after.texts.single));
      await repo.setMeta('reader-layout-version:h', '7');
      await library.update('reader:h', {
        'chapter': 0,
        'textOffset': old,
        'layoutVersion': 2,
      });
      final marks = ReaderBookmarkStore(repo, 'h');
      await marks.add(
        title: 'Два',
        chapter: 0,
        offset: before.texts.single.indexOf('two'),
      );
      await migrateReaderLayout(
        library,
        'h',
        after,
        () async => before,
        sourceLayout: (layout) async =>
            ReaderDocument(parseTextBook(source, 'a.rtf', layout: layout)),
      );
      expect(
        (await library.value('reader:h'))['textOffset'],
        after.texts.single.indexOf('Third'),
      );
      expect(
        (await marks.list()).single.offset,
        after.texts.single.indexOf('two'),
      );
    });
  });

  group('subtitles', () {
    List<(int, int, String)> srt(String text) => [
      for (final c in parseVideoSubtitles(
        VideoSubtitleParseRequest(text, VideoSubtitleFormat.srt),
      ).cues)
        (c.startMs, c.endMs, c.text),
    ];

    test('an empty line inside a cue does not end the file', () {
      expect(
        srt(
          '1\n00:00:01,000 --> 00:00:02,000\nОдин\n\nещё\n\n'
          '2\n00:00:03,000 --> 00:00:04,000\n\nДва\n\n'
          '3\n\n00:00:05,000 --> 00:00:06,000\nТри\n',
        ),
        [(1000, 2000, 'Один\nещё'), (3000, 4000, 'Два'), (5000, 6000, 'Три')],
      );
    });

    test('a cue without length is passed over, one digit of hours is read', () {
      expect(
        srt(
          '1\n0:00:01,000 --> 0:00:02,000\nОдин\n\n'
          '2\n00:00:03,000 --> 00:00:03,000\nПусто\n\n'
          '3\n00:00:05,000 --> 00:00:06,000\nТри\n',
        ),
        [(1000, 2000, 'Один'), (5000, 6000, 'Три')],
      );
    });
  });
}
