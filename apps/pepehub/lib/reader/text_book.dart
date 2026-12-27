import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;
import 'package:markdown/markdown.dart' as md;
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import '../audio/audio_folder.dart';
import 'book_archive.dart';
import 'book_encodings.dart';
import 'book_formats.dart';
import 'epub.dart';
import 'rtf.dart';

/// Chapter layout produced by [parseTextBook]. Saved positions, notes and
/// bookmarks are rebased when this changes (see `migrateReaderLayout`).
/// 3: FB2 nested sections become chapters; FB2 note bodies form one chapter.
/// 4: TXT headings form chapters without changing a single source code unit.
/// 5: TXT headings require paragraph boundaries; restore paragraphs and styling.
/// 6: single-line TXT paragraphs keep their original separator and exact text.
/// 7: require indentation to distinguish single-line paragraphs from hard wraps.
/// 8: RTF paragraphs ended by a backslash at the end of a line.
/// 9: EPUB pages with self-closed tags; FB2 tables; DOCX frames once and
/// chapters by headings.
const currentBookLayout = 9;

Future<EpubBook> loadTextBook(
  String path,
  String filename, {
  Uint8List? sourceBytes,
  bool legacyProjection = false,
  int layout = currentBookLayout,
}) {
  final transferred = sourceBytes == null
      ? null
      : TransferableTypedData.fromList([sourceBytes]);
  return _loadTextBook(path, filename, transferred, legacyProjection, layout);
}

Future<EpubBook> _loadTextBook(
  String path,
  String filename,
  TransferableTypedData? source,
  bool legacyProjection,
  int layout,
) => Isolate.run(() {
  final file = source == null ? File(path) : null;
  if (file != null && file.lengthSync() > 64 * 1024 * 1024) {
    throw const FormatException('Книга превышает 64 МБ');
  }
  final bytes = source?.materialize().asUint8List() ?? file!.readAsBytesSync();
  final localImages = <String, Uint8List>{};
  dom.Document? preparedDocument;
  String? preparedSource;
  final format = bookFormat(filename);
  if (format == 'html' || format == 'md') {
    var source = decodeBookText(bytes);
    if (format == 'md') {
      source = md.markdownToHtml(
        source,
        extensionSet: md.ExtensionSet.gitHubFlavored,
      );
    }
    preparedSource = source;
    preparedDocument = html.parse(source);
    var total = 0;
    for (final image
        in path.startsWith('content:')
            ? const <dom.Element>[]
            : preparedDocument.querySelectorAll('img')) {
      final href = image.attributes['src'] ?? '';
      final relative = bookResourcePath(p.basename(path), href);
      if (relative == null ||
          localImages.containsKey(href) ||
          localImages.length >= maxChapterPictures) {
        continue;
      }
      final resource = File(p.join(p.dirname(path), relative));
      if (!resource.existsSync()) continue;
      final size = resource.lengthSync();
      if (size > maxBookPicture || total + size > maxBookPictures) continue;
      total += size;
      localImages[href] = resource.readAsBytesSync();
    }
  }
  return parseTextBook(
    bytes,
    filename,
    localImages: localImages,
    legacyProjection: legacyProjection,
    layout: layout,
    parsedHtml: preparedDocument,
    preparedHtml: preparedSource,
  );
});

Future<Uint8List> readLinkedTextBook(SafAudioFile file, String hash) async {
  if (file.bytes <= 0 || file.bytes > 64 * 1024 * 1024) {
    throw const FormatException('Недопустимый размер книги');
  }
  final data = BytesBuilder(copy: false);
  await for (final chunk in file.openRead()) {
    if (data.length + chunk.length > file.bytes) {
      throw StateError('Файл книги изменился. Добавьте его заново.');
    }
    data.add(chunk);
  }
  final bytes = data.takeBytes();
  if (bytes.length != file.bytes || sha256.convert(bytes).toString() != hash) {
    throw StateError('Файл книги изменился. Добавьте его заново.');
  }
  return bytes;
}

String decodeBookText(Uint8List bytes) {
  String result;
  if (bytes.length >= 3 &&
      bytes[0] == 239 &&
      bytes[1] == 187 &&
      bytes[2] == 191) {
    result = utf8.decode(bytes);
  } else if (bytes.length >= 2 &&
      ((bytes[0] == 255 && bytes[1] == 254) ||
          (bytes[0] == 254 && bytes[1] == 255))) {
    if (bytes.length.isOdd) throw const FormatException('Повреждённый UTF-16');
    final little = bytes[0] == 255;
    final units = <int>[];
    for (var i = 2; i < bytes.length; i += 2) {
      units.add(
        little ? bytes[i] | bytes[i + 1] << 8 : bytes[i] << 8 | bytes[i + 1],
      );
    }
    result = String.fromCharCodes(units);
    for (var i = 0; i < units.length; i++) {
      if (units[i] >= 0xD800 && units[i] <= 0xDBFF) {
        if (++i >= units.length || units[i] < 0xDC00 || units[i] > 0xDFFF) {
          throw const FormatException('Повреждённый UTF-16');
        }
      } else if (units[i] >= 0xDC00 && units[i] <= 0xDFFF) {
        throw const FormatException('Повреждённый UTF-16');
      }
    }
  } else {
    final prefix = latin1.decode(bytes.take(1024).toList()).toLowerCase();
    final declared = RegExp('(?:encoding|charset)\\s*=\\s*["\']?([a-z0-9_-]+)')
        .firstMatch(prefix)
        ?.group(1);
    result = decodeDeclaredText(bytes, declared);
  }
  result = result.replaceFirst(RegExp('^\uFEFF'), '');
  return dropControlCharacters(result);
}

List<String> htmlParagraphs(
  String source, {
  bool legacyProjection = false,
  dom.Document? parsed,
}) {
  final document = parsed ?? html.parse(source);
  if (legacyProjection) {
    for (final node in document.querySelectorAll('svg,nav')) {
      node.remove();
    }
  }
  for (final e in document.querySelectorAll(
    'script,style,iframe,object,head',
  )) {
    e.remove();
  }
  final result = <String>[];
  var buffer = StringBuffer();
  void flush() {
    final text = collapseBookWhitespace(buffer.toString()).trim();
    if (text.isNotEmpty) result.add(text);
    buffer = StringBuffer();
  }

  void visit(dom.Node node, int depth) {
    if (depth > 256) throw const FormatException('Слишком глубокая разметка');
    if (node is dom.Text) {
      buffer.write(node.data);
      return;
    }
    final tag = node is dom.Element ? node.localName : null;
    if (!legacyProjection && node is dom.Element && tag == 'pre') {
      flush();
      final code = node.text.trim();
      if (code.isNotEmpty) result.add(code);
      return;
    }
    final block = const {
      'h1',
      'h2',
      'h3',
      'h4',
      'h5',
      'h6',
      'p',
      'li',
      'dt',
      'dd',
      'blockquote',
      'aside',
      'pre',
      'div',
      'section',
      'article',
      'figure',
      'figcaption',
      'table',
      'caption',
      'tr',
      'br',
    }.contains(tag);
    if (block) flush();
    if (node is dom.Element && (tag == 'td' || tag == 'th')) {
      final parent = node.parent;
      final siblings = parent is dom.Element
          ? parent.children
          : const <dom.Element>[];
      final position = siblings.indexOf(node);
      if (position > 0 &&
          const {'td', 'th'}.contains(siblings[position - 1].localName)) {
        buffer.write('  │  ');
      }
    }
    for (final child in node.nodes) {
      visit(child, depth + 1);
    }
    if (block) flush();
  }

  if (document.body != null) visit(document.body!, 0);
  flush();
  return result;
}

XmlDocument _xml(Uint8List bytes) {
  checkXmlEncoding(bytes);
  final source = decodeBookText(bytes);
  if (source.contains('<!ENTITY') || source.contains('<!DOCTYPE')) {
    throw const FormatException('DTD и XML entities не поддерживаются');
  }
  return XmlDocument.parse(source);
}

typedef _DocxBlock = ({
  String text,
  int? level,
  List<BookMarkup> markup,
  List<BookIllustration> images,
});

/// Word writes a drawing twice: for itself and, as a fallback, for old
/// versions. Only one of them is content.
bool _docxFallback(XmlElement e) =>
    e.name.local == 'Fallback' &&
    (e.parentElement?.childElements.any((s) => s.name.local == 'Choice') ??
        false);

/// Paragraphs in reading order; the text of a frame follows the paragraph
/// that holds the frame.
Iterable<XmlElement> _docxParagraphs(XmlElement node, int layout) sync* {
  if (layout < 9) {
    yield* node.descendants.whereType<XmlElement>().where(
      (e) => e.name.local == 'p',
    );
    return;
  }
  for (final child in node.childElements) {
    if (_docxFallback(child)) continue;
    if (child.name.local == 'p') yield child;
    yield* _docxParagraphs(child, layout);
  }
}

/// What belongs to [node] itself, without the paragraphs of its frames.
Iterable<XmlElement> _docxOwn(XmlElement node) sync* {
  for (final child in node.childElements) {
    if (child.name.local == 'p' || _docxFallback(child)) continue;
    yield child;
    yield* _docxOwn(child);
  }
}

/// Heading levels by style id. Word translates ids («1» in a Russian one) but
/// keeps the name «heading 1»; own styles inherit it.
Map<String, int> _docxHeadings(BookArchive zip) {
  if (!zip.entries.containsKey('word/styles.xml')) return const {};
  final own = <String, int>{}, parents = <String, String>{};
  try {
    for (final style in _xml(
      zip.read('word/styles.xml'),
    ).descendants.whereType<XmlElement>()) {
      if (style.name.local != 'style') continue;
      String? value(XmlElement? e, String name) =>
          e?.attributes.where((a) => a.name.local == name).firstOrNull?.value;
      final id = value(style, 'styleId');
      if (id == null) continue;
      XmlElement? child(String name) =>
          style.childElements.where((e) => e.name.local == name).firstOrNull;
      final level = RegExp(
        r'^heading ([1-6])$',
        caseSensitive: false,
      ).firstMatch(value(child('name'), 'val') ?? '');
      if (level != null) own[id] = int.parse(level.group(1)!);
      final parent = value(child('basedOn'), 'val');
      if (parent != null) parents[id] = parent;
    }
  } on FormatException {
    // Styles are optional: the text is still readable.
    return const {};
  }
  final result = {...own};
  for (final id in parents.keys) {
    var at = id;
    for (var depth = 0; depth < 16 && !own.containsKey(at); depth++) {
      at = parents[at] ?? '';
    }
    if (own[at] case final level?) result[id] = level;
  }
  return result;
}

/// Splits the document at its highest heading level used more than once.
List<EpubChapter> _docxChapters(
  List<_DocxBlock> blocks,
  String title, {
  required bool split,
}) {
  final counts = <int, int>{};
  for (final block in blocks) {
    if (block.level case final level?) {
      counts[level] = (counts[level] ?? 0) + 1;
    }
  }
  final levels = counts.keys.toList()..sort();
  final top = !split
      ? null
      : levels.where((l) => counts[l]! > 1).firstOrNull ?? levels.firstOrNull;
  final result = <EpubChapter>[];
  var label = title;
  var paragraphs = <String>[], markup = <BookMarkup>[];
  var images = <BookIllustration>[];
  var start = 0;
  void flush() {
    if (paragraphs.isEmpty) return;
    result.add(
      EpubChapter(
        'section-${result.length}',
        label,
        paragraphs,
        markup: markup,
        illustrations: images,
      ),
    );
    paragraphs = [];
    markup = [];
    images = [];
    start = 0;
  }

  for (final block in blocks) {
    if (top != null && block.level != null && block.level! <= top) {
      flush();
      label = block.text.length > 200
          ? '${block.text.substring(0, 199)}…'
          : block.text;
    }
    for (final image in block.images) {
      images.add(BookIllustration(image.label, image.bytes, offset: start));
    }
    if (block.text.isEmpty) continue;
    paragraphs.add(block.text);
    markup.addAll([
      for (final m in block.markup)
        BookMarkup(
          start + m.start,
          start + m.end,
          bold: m.bold,
          italic: m.italic,
          heading: m.heading,
        ),
    ]);
    start += block.text.length + 2;
  }
  flush();
  return result;
}

EpubBook parseTextBook(
  Uint8List bytes,
  String filename, {
  Map<String, Uint8List> localImages = const {},
  bool legacyProjection = false,
  int layout = currentBookLayout,
  dom.Document? parsedHtml,
  String? preparedHtml,
  int pictureBytes = maxBookPictures,
}) {
  if (bytes.isEmpty || bytes.length > 64 * 1024 * 1024) {
    throw const FormatException('Недопустимый размер книги');
  }
  final format = bookFormat(filename);
  if (const {'txt', 'md', 'html', 'rtf'}.contains(format) &&
      bytes.length > 16 * 1024 * 1024) {
    throw const FormatException('Текстовый файл превышает 16 МБ');
  }
  if (format == 'epub') {
    return parseEpub(
      bytes,
      legacyProjection: legacyProjection,
      closeEmptyTags: layout >= 9,
      pictureBytes: pictureBytes,
    );
  }
  var title = p.basenameWithoutExtension(filename);
  final authors = <String>[];
  String? series, seriesNumber, description;
  final extra = <String, dynamic>{};
  Uint8List? cover;
  final chapters = <EpubChapter>[];
  void chapter(
    String label,
    List<String> paragraphs, {
    dom.Node? rich,
    String separator = '\n\n',
  }) {
    if (paragraphs.isNotEmpty) {
      chapters.add(
        EpubChapter(
          'section-${chapters.length}',
          label,
          paragraphs,
          paragraphSeparator: separator,
          markup: rich == null
              ? const []
              : htmlMarkup(rich, paragraphs.join('\n\n')),
        ),
      );
    }
  }

  if (format == 'fb2') {
    final tables = layout >= 9;
    if (filename.toLowerCase().endsWith('.zip')) {
      final zip = BookArchive(bytes);
      final matches = zip.entries.keys
          .where((s) => s.toLowerCase().endsWith('.fb2'))
          .toList();
      if (matches.length != 1) {
        throw const FormatException('FB2.ZIP должен содержать одну книгу FB2');
      }
      bytes = zip.read(matches.single, limit: 64 * 1024 * 1024);
    }
    final doc = _xml(bytes);
    if (doc.rootElement.name.local != 'FictionBook') {
      throw const FormatException('Это не FB2');
    }
    final info = doc.descendants
        .whereType<XmlElement>()
        .where((e) => e.name.local == 'title-info')
        .firstOrNull;
    title =
        info?.childElements
            .where((e) => e.name.local == 'book-title')
            .firstOrNull
            ?.innerText
            .trim() ??
        title;
    for (final author
        in info?.childElements.where((e) => e.name.local == 'author') ??
            <XmlElement>[]) {
      final parts = author.childElements
          .where(
            (e) => const {
              'first-name',
              'middle-name',
              'last-name',
            }.contains(e.name.local),
          )
          .map((e) => e.innerText.trim())
          .where((s) => s.isNotEmpty)
          .toList();
      final name = parts.isEmpty
          ? author.childElements
                .where((e) => e.name.local == 'nickname')
                .firstOrNull
                ?.innerText
                .trim()
          : parts.join(' ');
      if (name != null && name.isNotEmpty) authors.add(name);
    }
    final sequence = info?.childElements
        .where((e) => e.name.local == 'sequence')
        .firstOrNull;
    series = sequence?.getAttribute('name');
    seriesNumber = sequence?.getAttribute('number');
    description = info?.childElements
        .where((e) => e.name.local == 'annotation')
        .firstOrNull
        ?.innerText
        .trim();
    final raw = <String, dynamic>{};
    for (final parentName in ['title-info', 'publish-info', 'document-info']) {
      final parent = doc.descendants
          .whereType<XmlElement>()
          .where((e) => e.name.local == parentName)
          .firstOrNull;
      for (final e in parent?.childElements ?? <XmlElement>[]) {
        if (!const {
          'genre',
          'lang',
          'src-lang',
          'date',
          'keywords',
          'publisher',
          'year',
          'isbn',
          'city',
          'program-used',
          'version',
        }.contains(e.name.local)) {
          continue;
        }
        final value = (e.getAttribute('value') ?? e.innerText).trim();
        if (value.isEmpty || value.length > 10000) continue;
        final key = '$parentName:${e.name.local}';
        (raw.putIfAbsent(key, () => <String>[]) as List<String>).add(value);
      }
    }
    for (final mapping in {
      'title-info:genre': 'genres',
      'title-info:lang': 'language',
      'title-info:src-lang': 'sourceLanguage',
      'publish-info:publisher': 'publisher',
      'publish-info:year': 'year',
      'publish-info:isbn': 'isbn',
      'publish-info:city': 'publicationCity',
      'title-info:date': 'publicationDate',
    }.entries) {
      final values = raw[mapping.key] as List<String>?;
      if (values != null) {
        extra[mapping.value] = mapping.value == 'genres'
            ? values
            : values.first;
      }
    }
    extra['embeddedMetadata'] = raw;
    final image = info?.childElements
        .where((e) => e.name.local == 'coverpage')
        .firstOrNull
        ?.descendants
        .whereType<XmlElement>()
        .where((e) => e.name.local == 'image')
        .firstOrNull;
    final href = image?.attributes
        .where((a) => a.name.local == 'href')
        .firstOrNull
        ?.value;
    if (href != null && href.startsWith('#')) {
      final binary = doc.rootElement.childElements
          .where(
            (e) =>
                e.name.local == 'binary' &&
                e.getAttribute('id') == href.substring(1),
          )
          .firstOrNull;
      if (binary != null && binary.innerText.length < 6 * 1024 * 1024) {
        try {
          cover = base64Decode(binary.innerText.replaceAll(RegExp(r'\s'), ''));
        } on FormatException {
          /* Invalid optional cover. */
        }
      }
    }
    final byId = <String, XmlElement>{
      for (final e in doc.descendants.whereType<XmlElement>())
        if (e.getAttribute('id') != null) e.getAttribute('id')!: e,
    };
    final images = <String, Uint8List>{};
    var imageBytes = 0;
    void attachResources(List<XmlElement> nodes, String source, int before) {
      if (chapters.length == before) return;
      final previous = chapters.last;
      final text = previous.paragraphs.join('\n\n');
      final footnotes = <BookFootnote>[];
      final illustrations = <BookIllustration>[];
      final anchors = <XmlElement, int>{};
      final imageOffsets = <XmlElement, int>{};
      var paragraphOffset = 0;
      void indexParagraphs(XmlElement node) {
        if (node.name.local == 'image') imageOffsets[node] = paragraphOffset;
        if (const {
              'p',
              'v',
              'subtitle',
              'text-author',
            }.contains(node.name.local) ||
            tables && node.name.local == 'tr') {
          final normalized = _fbBlockText(node);
          final row = node.name.local == 'tr';
          if (row || normalized.isEmpty) {
            // A picture is not shown inside a cell: it goes above the row.
            for (final e in node.descendants.whereType<XmlElement>()) {
              if (e.name.local == 'image') imageOffsets[e] = paragraphOffset;
            }
          }
          if (normalized.isEmpty) return;
          final prefix = StringBuffer();
          int here() =>
              paragraphOffset +
              collapseBookWhitespace(prefix.toString()).trimLeft().length;
          void walk(XmlNode child) {
            if (child is XmlElement && child.name.local == 'tr') {
              for (final (i, cell) in child.childElements.indexed) {
                if (i > 0) prefix.write(_fbCellGap);
                walk(cell);
              }
              return;
            }
            if (child is XmlText) {
              prefix.write(child.value);
              return;
            }
            if (child is XmlElement && child.name.local == 'a') {
              anchors[child] = here();
            }
            if (!row && child is XmlElement && child.name.local == 'image') {
              imageOffsets[child] = here();
            }
            final apart = row && _fbTextBlock(child);
            if (apart) prefix.write(' ');
            for (final sub in child.children) {
              walk(sub);
            }
            if (apart) prefix.write(' ');
          }

          walk(node);
          paragraphOffset += normalized.length + 2;
        } else {
          for (final child in node.childElements) {
            indexParagraphs(child);
          }
        }
      }

      for (final node in nodes) {
        indexParagraphs(node);
      }
      for (final e in [
        for (final node in nodes) ...[
          node,
          ...node.descendants.whereType<XmlElement>(),
        ],
      ]) {
        final href = e.attributes
            .where((a) => a.name.local == 'href')
            .firstOrNull
            ?.value;
        if (href == null || !href.startsWith('#')) continue;
        final id = href.substring(1), target = byId[href.substring(1)];
        if (target == null) continue;
        final noteBody = target.ancestors
            .whereType<XmlElement>()
            .where((parent) => parent.name.local == 'body')
            .any(
              (parent) => RegExp(
                r'notes?|footnotes?',
                caseSensitive: false,
              ).hasMatch(parent.getAttribute('name') ?? ''),
            );
        final noteId = RegExp(
          r'^(fn|ftn|note)[-_]?[0-9]+$',
          caseSensitive: false,
        ).hasMatch(id);
        if (e.name.local == 'a' &&
            (e.getAttribute('type') == 'note' || noteBody || noteId) &&
            footnotes.length < 2048) {
          final label = collapseBookWhitespace(e.innerText).trim();
          final content = _fbParagraphs(target, tables: tables).join('\n\n');
          final start = anchors[e] ?? -1;
          if (start >= 0 && content.isNotEmpty && content.length <= 32000) {
            if (start + label.length <= text.length &&
                text.substring(start, start + label.length) == label) {
              footnotes.add(
                BookFootnote(label, content, start, start + label.length),
              );
            }
          }
        }
        if (e.name.local == 'image' &&
            target.name.local == 'binary' &&
            illustrations.length < maxChapterPictures) {
          if (!images.containsKey(id) &&
              target.innerText.length < maxBookPicture * 3 ~/ 2 &&
              imageBytes < pictureBytes) {
            try {
              final bytes = base64Decode(
                target.innerText.replaceAll(RegExp(r'\s'), ''),
              );
              if (imageBytes + bytes.length <= pictureBytes) {
                images[id] = bytes;
                imageBytes += bytes.length;
              }
            } on FormatException {
              /* Optional invalid illustration. */
            }
          }
          if (images[id] != null) {
            illustrations.add(
              BookIllustration(
                'Иллюстрация ${illustrations.length + 1}',
                images[id]!,
                offset: imageOffsets[e] ?? paragraphOffset,
              ),
            );
          }
        }
      }
      chapters[chapters.length - 1] = EpubChapter(
        previous.path,
        previous.title,
        previous.paragraphs,
        footnotes: footnotes,
        illustrations: illustrations,
        markup: htmlMarkup(
          html.parse(
            closeEmptyElements(source)
                .replaceAll('<title>', '<h2>')
                .replaceAll('</title>', '</h2>')
                .replaceAll('<emphasis>', '<em>')
                .replaceAll('</emphasis>', '</em>')
                .replaceAll('<subtitle>', '<h3>')
                .replaceAll('</subtitle>', '</h3>'),
          ),
          text,
        ),
      );
    }

    final bodies = doc.rootElement.childElements
        .where((e) => e.name.local == 'body')
        .toList();
    if (layout < 3) {
      for (final body in bodies) {
        final sections = body.childElements
            .where((e) => e.name.local == 'section')
            .toList();
        // Top-level body text is kept, nested sections remain in their original order.
        var loose = <String>[];
        for (final node in body.childElements) {
          if (node.name.local == 'section') {
            chapter('Вступление', loose);
            loose = [];
            final heading = node.childElements
                .where((e) => e.name.local == 'title')
                .firstOrNull
                ?.innerText
                .trim();
            final before = chapters.length;
            chapter(
              heading == null || heading.isEmpty
                  ? 'Раздел ${chapters.length + 1}'
                  : heading,
              _fbParagraphs(node, tables: tables),
            );
            attachResources(
              node.childElements.toList(),
              node.toXmlString(),
              before,
            );
          } else {
            loose.addAll(_fbParagraphs(node, tables: tables));
          }
        }
        chapter(sections.isEmpty ? title : 'Примечания', loose);
      }
    } else {
      // Paragraphs keep their document order; only chapter boundaries differ
      // from layout 2, so saved anchors can be rebased paragraph by paragraph.
      void emit(String label, List<XmlElement> nodes) {
        final paragraphs = [
          for (final node in nodes) ..._fbParagraphs(node, tables: tables),
        ];
        if (paragraphs.isEmpty) return;
        final before = chapters.length;
        chapter(label, paragraphs);
        attachResources(
          nodes,
          '<section>${nodes.map((n) => n.toXmlString()).join()}</section>',
          before,
        );
      }

      void section(XmlElement node, int depth) {
        final heading = _fbTitle(node);
        final own = <XmlElement>[];
        var part = 0;
        void flush() {
          if (own.isEmpty) return;
          final label = heading ?? 'Раздел ${chapters.length + 1}';
          emit(part++ == 0 ? label : '$label (продолжение)', [...own]);
          own.clear();
        }

        for (final child in node.childElements) {
          if (child.name.local == 'section' &&
              depth < 8 &&
              _fbTitle(child) != null) {
            // Untitled subsections are scene breaks; they stay in place.
            flush();
            section(child, depth + 1);
          } else {
            own.add(child);
          }
        }
        flush();
      }

      for (final body in bodies) {
        if (RegExp(
          r'^(notes?|footnotes?|comments?)$',
          caseSensitive: false,
        ).hasMatch(body.getAttribute('name') ?? '')) {
          // Hundreds of note sections are one chapter, not hundreds.
          emit(_fbTitle(body) ?? 'Примечания', body.childElements.toList());
          continue;
        }
        final hasSections = body.childElements.any(
          (e) => e.name.local == 'section',
        );
        final loose = <XmlElement>[];
        for (final node in body.childElements) {
          if (node.name.local == 'section') {
            emit('Вступление', [...loose]);
            loose.clear();
            section(node, 0);
          } else {
            loose.add(node);
          }
        }
        emit(hasSections ? 'Примечания' : title, loose);
      }
    }
  } else if (format == 'docx') {
    final zip = BookArchive(bytes);
    final doc = _xml(zip.read('word/document.xml'));
    if (zip.entries.containsKey('docProps/core.xml')) {
      final core = _xml(zip.read('docProps/core.xml'));
      final raw = <String, dynamic>{};
      for (final e in core.descendants.whereType<XmlElement>()) {
        final value = e.innerText.trim();
        if (e.childElements.isEmpty &&
            value.isNotEmpty &&
            value.length <= 10000) {
          raw[e.name.local] = value;
        }

        if (e.name.local == 'title' && e.innerText.trim().isNotEmpty) {
          title = e.innerText.trim();
        }
        if (e.name.local == 'creator' && e.innerText.trim().isNotEmpty) {
          authors.add(e.innerText.trim());
        }
      }
      for (final mapping in {
        'description': 'description',
        'language': 'language',
        'subject': 'subject',
        'keywords': 'keywords',
        'created': 'createdAt',
        'modified': 'modifiedAt',
      }.entries) {
        if (raw.containsKey(mapping.key)) {
          extra[mapping.value] = raw[mapping.key];
        }
      }
      extra['embeddedMetadata'] = raw;
    }
    final thumbnail = zip.entries.keys
        .where(
          (s) => RegExp(
            r'^docProps/thumbnail\.(jpeg|jpg|png)$',
            caseSensitive: false,
          ).hasMatch(s),
        )
        .firstOrNull;
    if (thumbnail != null) {
      try {
        cover = zip.read(thumbnail, limit: 4 * 1024 * 1024);
      } on FormatException {
        /* Optional thumbnail. */
      }
    }
    final relationships = <String, String>{};
    if (zip.entries.containsKey('word/_rels/document.xml.rels')) {
      for (final e in _xml(
        zip.read('word/_rels/document.xml.rels'),
      ).descendants.whereType<XmlElement>()) {
        final id = e.getAttribute('Id'), target = e.getAttribute('Target');
        if (id != null &&
            target != null &&
            e.getAttribute('TargetMode') != 'External') {
          relationships[id] = target;
        }
      }
    }
    final headings = layout >= 9 ? _docxHeadings(zip) : const <String, int>{};
    final blocks = <_DocxBlock>[];
    var illustrationBytes = 0, pictures = 0;
    for (final para in _docxParagraphs(doc.rootElement, layout)) {
      final content = layout >= 9
          ? _docxOwn(para).toList()
          : para.descendants.whereType<XmlElement>().toList();
      final images = <BookIllustration>[];
      for (final image in content.where((e) => e.name.local == 'blip')) {
        final id = image.attributes
            .where((a) => a.name.local == 'embed')
            .firstOrNull
            ?.value;
        final target = relationships[id];
        final path = target == null
            ? null
            : bookResourcePath('word/document.xml', target);
        if (path == null ||
            !zip.entries.containsKey(path) ||
            pictures >= maxChapterPictures ||
            illustrationBytes + zip.entries[path]!.uncompressedSize >
                pictureBytes) {
          continue;
        }
        try {
          final bytes = zip.read(path, limit: maxBookPicture, counted: false);
          illustrationBytes += bytes.length;
          images.add(BookIllustration('Иллюстрация ${++pictures}', bytes));
        } on FormatException {
          /* Unsupported optional image. */
        }
      }
      final buffer = StringBuffer();
      for (final e in content) {
        if (e.name.local == 't') buffer.write(e.innerText);
        if (const {'tab', 'br', 'cr'}.contains(e.name.local)) buffer.write(' ');
      }
      final text = buffer.toString().trim();
      final markup = <BookMarkup>[];
      int? level;
      if (text.isNotEmpty) {
        final style =
            content
                .where((e) => e.name.local == 'pStyle')
                .firstOrNull
                ?.attributes
                .where((a) => a.name.local == 'val')
                .firstOrNull
                ?.value ??
            '';
        final named = RegExp(
          r'heading([1-6])',
          caseSensitive: false,
        ).firstMatch(style);
        level =
            headings[style] ??
            (named == null ? null : int.parse(named.group(1)!));
        if (level != null) {
          markup.add(BookMarkup(0, text.length, heading: level));
        }
        var cursor = 0;
        for (final run in content.where((e) => e.name.local == 'r')) {
          final parts = layout >= 9
              ? _docxOwn(run).toList()
              : run.descendants.whereType<XmlElement>().toList();
          final value = parts
              .where((e) => e.name.local == 't')
              .map((e) => e.innerText)
              .join();
          final at = text.indexOf(value, cursor);
          if (value.isEmpty || at < 0) continue;
          cursor = at + value.length;
          bool enabled(String name) => parts.any(
            (e) =>
                e.name.local == name &&
                !e.attributes.any(
                  (a) =>
                      a.name.local == 'val' &&
                      const {'0', 'false', 'off'}.contains(a.value),
                ),
          );
          markup.add(
            BookMarkup(at, cursor, bold: enabled('b'), italic: enabled('i')),
          );
        }
      }
      if (text.isNotEmpty || images.isNotEmpty) {
        blocks.add((text: text, level: level, markup: markup, images: images));
      }
    }
    chapters.addAll(_docxChapters(blocks, title, split: layout >= 9));
  } else if (format == 'html' || format == 'md') {
    var source = preparedHtml ?? decodeBookText(bytes);
    if (format == 'md' && preparedHtml == null) {
      source = md.markdownToHtml(
        source,
        extensionSet: md.ExtensionSet.gitHubFlavored,
      );
    }
    final richDocument = parsedHtml ?? html.parse(source);
    final heading = richDocument.querySelector('title,h1')?.text.trim();
    final author = richDocument
        .querySelector('meta[name="author"]')
        ?.attributes['content']
        ?.trim();
    if (author != null && author.isNotEmpty) authors.add(author);
    if (heading != null && heading.isNotEmpty) title = heading;
    final raw = <String, dynamic>{};
    for (final meta in richDocument.querySelectorAll(
      'meta[name],meta[property]',
    )) {
      final key = meta.attributes['name'] ?? meta.attributes['property'],
          value = meta.attributes['content'];
      if (key != null &&
          value != null &&
          value.length <= 10000 &&
          raw.length < 100) {
        raw[key] = value;
      }
    }
    final language = richDocument.documentElement?.attributes['lang'];
    if (language != null) extra['language'] = language;
    for (final mapping in {
      'description': 'description',
      'keywords': 'keywords',
      'publisher': 'publisher',
      'isbn': 'isbn',
      'dc.language': 'language',
      'dc.publisher': 'publisher',
      'dc.date': 'publicationDate',
    }.entries) {
      if (raw.containsKey(mapping.key)) extra[mapping.value] = raw[mapping.key];
    }
    if (raw.isNotEmpty) extra['embeddedMetadata'] = raw;

    applyBookCss(
      richDocument,
      richDocument.querySelectorAll('style').map((e) => e.text).toList(),
    );
    chapter(
      title,
      htmlParagraphs(
        source,
        legacyProjection: legacyProjection,
        parsed: richDocument.clone(true),
      ),
      rich: richDocument,
    );
    if (chapters.isNotEmpty) {
      final previous = chapters.removeLast();
      final text = previous.paragraphs.join('\n\n');
      final pictures = <BookIllustration>[];
      var offset = 0, total = 0;
      void visit(dom.Node node) {
        if (node is dom.Text) {
          final value = collapseBookWhitespace(node.data).trim();
          if (value.isNotEmpty) {
            final at = text.indexOf(value, offset);
            if (at >= 0) offset = at + value.length;
          }
        }
        if (node is dom.Element &&
            node.localName == 'img' &&
            pictures.length < maxChapterPictures) {
          final src = node.attributes['src'] ?? '';
          Uint8List? image = localImages[src];
          if (src.startsWith('data:image/')) {
            try {
              image = Uri.parse(src).data?.contentAsBytes();
            } on FormatException {
              /* Invalid optional data URL. */
            }
          }
          if (image != null &&
              image.length <= maxBookPicture &&
              total + image.length <= pictureBytes) {
            total += image.length;
            pictures.add(
              BookIllustration(
                node.attributes['alt'] ?? 'Иллюстрация',
                image,
                offset: offset,
              ),
            );
          }
        }
        for (final child in node.nodes) {
          visit(child);
        }
      }

      final body = richDocument.body;
      if (body != null) visit(body);
      chapters.add(
        EpubChapter(
          previous.path,
          previous.title,
          previous.paragraphs,
          markup: previous.markup,
          illustrations: pictures,
        ),
      );
    }
  } else if (format == 'txt' || format == 'rtf') {
    final styles = <BookMarkup>[];
    final source = format == 'rtf'
        ? rtfText(
            bytes,
            lineBreaks: layout >= 8,
            onStyle: (start, end, bold, italic) {
              if (styles.isNotEmpty &&
                  styles.last.end == start &&
                  styles.last.bold == bold &&
                  styles.last.italic == italic) {
                start = styles.removeLast().start;
              }
              styles.add(BookMarkup(start, end, bold: bold, italic: italic));
            },
          )
        : decodeBookText(bytes);
    final paragraphs = source
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .split(RegExp(r'\n\s*\n'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (format == 'txt' && layout >= 4) {
      final text = paragraphs.join('\n\n');
      final lineCount = '\n'.allMatches(text).length;
      final singleLines =
          layout >= 6 &&
          lineCount >= 2 &&
          RegExp(r'\n\s*\n').allMatches(text).length * 10 < lineCount &&
          (layout == 6 ||
              RegExp(r'^[ \t]+\S', multiLine: true).allMatches(text).length *
                      2 >=
                  lineCount + 1);
      final separator = singleLines ? '\n' : '\n\n';
      final headings = <({int start, String title})>[];
      final heading = RegExp(
        r'^(?:глава|часть|chapter|part)\s+(?:[0-9]+|[ivxlcdm]+|'
        r'первая|вторая|третья|четв[её]ртая|пятая|шестая|седьмая|восьмая|девятая|десятая|'
        r'one|two|three|four|five|six|seven|eight|nine|ten)(?:[.:\s].{0,160})?$',
        caseSensitive: false,
        unicode: true,
      );
      final strictHeading = RegExp(
        r'^(?:глава|часть|chapter|part)\s+(?:[0-9]+|[ivxlcdm]+|'
        r'первая|вторая|третья|четв[её]ртая|пятая|шестая|седьмая|восьмая|девятая|десятая|'
        r'one|two|three|four|five|six|seven|eight|nine|ten)(?:\s*[.:—–-]\s*.{0,80})?$',
        caseSensitive: false,
        unicode: true,
      );
      for (final line in RegExp(r'^[^\n]+', multiLine: true).allMatches(text)) {
        final label = line.group(0)!.trim();
        final boundary =
            singleLines ||
            line.start == 0 ||
            line.start >= 2 &&
                text.substring(line.start - 2, line.start) == '\n\n';
        final recognized = layout == 4
            ? label.length <= 180 && heading.hasMatch(label)
            : boundary &&
                  label.length <= 100 &&
                  label.isNotEmpty &&
                  label[0] == label[0].toUpperCase() &&
                  strictHeading.hasMatch(label);
        if (recognized) {
          headings.add((start: line.start, title: label));
          if (headings.length == 2000) break;
        }
      }
      if (headings.isEmpty) {
        chapter(
          title,
          singleLines ? text.split('\n') : paragraphs,
          separator: separator,
        );
      } else {
        if (headings.first.start > 0) {
          final intro = text.substring(0, headings.first.start);
          chapter(
            'Вступление',
            layout == 4 ? [intro] : intro.split(separator),
            separator: separator,
          );
        }
        for (var i = 0; i < headings.length; i++) {
          final chunk = text.substring(
            headings[i].start,
            i + 1 < headings.length ? headings[i + 1].start : text.length,
          );
          chapter(
            headings[i].title,
            layout == 4 ? [chunk] : chunk.split(separator),
            separator: separator,
          );
          if (layout >= 5) {
            final old = chapters.removeLast();
            chapters.add(
              EpubChapter(
                old.path,
                old.title,
                old.paragraphs,
                paragraphSeparator: old.paragraphSeparator,
                markup: [
                  BookMarkup(
                    chunk.length - chunk.trimLeft().length,
                    chunk.length -
                        chunk.trimLeft().length +
                        headings[i].title.length,
                    heading: 1,
                  ),
                ],
              ),
            );
          }
        }
      }
    } else {
      chapter(title, paragraphs);
    }
    if (styles.isNotEmpty && chapters.isNotEmpty) {
      final previous = chapters.removeLast();
      var sourceOffset = 0, targetOffset = 0;
      final mapped = <BookMarkup>[];
      var styleCursor = 0;
      for (final paragraph in previous.paragraphs) {
        final at = source.indexOf(paragraph, sourceOffset);
        if (at >= 0) {
          while (styleCursor < styles.length && styles[styleCursor].end <= at) {
            styleCursor++;
          }
          for (
            var styleIndex = styleCursor;
            styleIndex < styles.length &&
                styles[styleIndex].start < at + paragraph.length;
            styleIndex++
          ) {
            final style = styles[styleIndex];
            mapped.add(
              BookMarkup(
                targetOffset + (style.start - at).clamp(0, paragraph.length),
                targetOffset + (style.end - at).clamp(0, paragraph.length),
                bold: style.bold,
                italic: style.italic,
              ),
            );
          }
          sourceOffset = at + paragraph.length;
        }
        targetOffset += paragraph.length + 2;
      }
      chapters.add(
        EpubChapter(
          previous.path,
          previous.title,
          previous.paragraphs,
          markup: mapped,
        ),
      );
    }
  } else {
    throw const FormatException('PDF открывается в просмотрщике страниц');
  }
  if (chapters.isEmpty) {
    throw const FormatException('В книге нет читаемого текста');
  }
  description ??= extra['description'] as String?;
  return EpubBook(
    title,
    authors.take(30).toList(),
    chapters,
    series: series,
    description: description,
    seriesNumber: seriesNumber,
    cover: cover,
    metadata: extra,
  );
}

String? _fbTitle(XmlElement node) {
  final element = node.childElements
      .where((e) => e.name.local == 'title')
      .firstOrNull;
  if (element == null) return null;
  final parts = _fbParagraphs(element);
  final text = (parts.isEmpty ? [element.innerText] : parts)
      .join('. ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAllMapped(RegExp(r'([.!?…:])\. '), (m) => '${m[1]} ')
      .trim();
  if (text.isEmpty) return null;
  return text.length > 200 ? '${text.substring(0, 199)}…' : text;
}

const _fbCellGap = '  │  ';

bool _fbTextBlock(XmlNode node) =>
    node is XmlElement &&
    const {'p', 'v', 'subtitle', 'text-author'}.contains(node.name.local);

/// The text of a table cell; its paragraphs do not run together.
String _fbCellText(XmlElement cell) {
  final out = StringBuffer();
  void visit(XmlNode node) {
    if (node is XmlText || node is XmlCDATA) {
      out.write(node.value);
      return;
    }
    final apart = _fbTextBlock(node);
    if (apart) out.write(' ');
    node.children.forEach(visit);
    if (apart) out.write(' ');
  }

  visit(cell);
  return out.toString();
}

String _fbBlockText(XmlElement e) => collapseBookWhitespace(
  e.name.local == 'tr'
      ? e.childElements.map(_fbCellText).join(_fbCellGap)
      : e.innerText,
).trim();

List<String> _fbParagraphs(XmlElement root, {bool tables = true}) {
  final output = <String>[];
  void visit(XmlElement e, int depth) {
    if (depth > 256) {
      throw const FormatException('Слишком глубокая структура FB2');
    }
    if (const {'p', 'v', 'subtitle', 'text-author'}.contains(e.name.local) ||
        tables && e.name.local == 'tr') {
      final text = _fbBlockText(e);
      if (text.isNotEmpty) output.add(text);
    } else {
      for (final child in e.childElements) {
        visit(child, depth + 1);
      }
    }
  }

  visit(root, 0);
  return output;
}
