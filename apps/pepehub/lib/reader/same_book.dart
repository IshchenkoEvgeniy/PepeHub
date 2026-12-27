import 'dart:math' as math;

/// Whether two shelf indexes describe editions of one book: the same title and
/// author named inside the file, or mostly the same text. The text itself is
/// not kept, but the lengths of three paragraphs in a row are as good as a
/// fingerprint of a place in it.
/// A PDF index has no text, so its page count and first page ([sameCover]) are
/// compared instead.
bool sameBookIndex(
  Map<String, dynamic> before,
  Map<String, dynamic> after, {
  bool sameCover = false,
}) {
  final pages = before['pdfPages'];
  if (pages != null || after['pdfPages'] != null) {
    return sameCover && pages == after['pdfPages'];
  }
  String named(Map<String, dynamic> index) {
    final authors = (index['authors'] as List? ?? const []).join(';').trim();
    // Without an author the title is often only the name of the file.
    return authors.isEmpty
        ? ''
        : '${index['title']}\n$authors'.toLowerCase().trim();
  }

  final name = named(before);
  if (name.isNotEmpty && name == named(after)) return true;
  final a = _fingerprint(before), b = _fingerprint(after);
  if (a.isEmpty || b.isEmpty) return false;
  return a.intersection(b).length * 2 >= math.min(a.length, b.length);
}

Set<String> _fingerprint(Map<String, dynamic> index) {
  final lengths = <int>[];
  for (final chapter in index['paragraphStarts'] as List? ?? const []) {
    if (chapter is! List) continue;
    for (var i = 1; i < chapter.length; i++) {
      lengths.add(
        (chapter[i] as num).toInt() - (chapter[i - 1] as num).toInt(),
      );
    }
  }
  return {
    for (var i = 2; i < lengths.length; i++)
      '${lengths[i - 2]},${lengths[i - 1]},${lengths[i]}',
  };
}
