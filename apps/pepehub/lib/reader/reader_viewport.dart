import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;

import 'dart:math' as math;

import 'image_size.dart';
import 'reader_layout.dart';
import 'reading_library.dart';
import 'reading_notes_page.dart';
import 'epub.dart';
import 'reader_ranges.dart';
import 'reader_shortcuts.dart';
import 'reader_selectable_paragraph.dart';
import 'reader_selection_toolbar.dart';
import '../diagnostics/user_message.dart';
export 'reader_selection_toolbar.dart' show readerSelectionToolbar;

/// Appended (transparent) after a justified slice that ends mid-paragraph.
const justifyFillerText = ' ..';

/// Allows deliberate navigation inside the already measured source window.
/// A false result asks the owner to open a new window near the target instead.
class ReaderViewportController {
  /// Current screen in page mode: 1-based page, total and whether the total
  /// is final. Null in scrolling modes.
  final pageInfo = ValueNotifier<({int page, int count, bool complete})?>(null);

  /// Text range of the current screen in viewport coordinates (the whole-book
  /// flow or the chapter); used to mark bookmarked pages.
  final visibleRange = ValueNotifier<({int start, int end})?>(null);

  /// Typical characters on one screen with the current font, margins and
  /// window: the median of the laid-out text pages. The reader counts book
  /// pages in these screens, so a page turn moves the number by one.
  final charsPerScreen = ValueNotifier<double?>(null);

  /// The screens laid out so far for [text] (the viewport's text, to tell a
  /// stale chapter from the current one) and whether the layout reached its
  /// end. Null in the compact mode, whose slices are not screens.
  final screens =
      ValueNotifier<({String text, List<ReaderSlice> pages, bool complete})?>(
        null,
      );

  /// Where the screen begins, in [text] of the viewport. At the end of a book
  /// the reported position is the end of the text, which is not a place to
  /// return to.
  ({String text, int start})? screenStart;
  Object? _owner;
  bool Function(int)? _seek;
  VoidCallback? _flush;
  ValueChanged<int>? _turn;
  bool seek(int offset) => _seek?.call(offset) ?? false;
  void flushPosition() => _flush?.call();

  /// Turns one page (or screen) as a key would: +1 forward, −1 back.
  void turn(int direction) => _turn?.call(direction);
  void _attach(
    Object owner,
    bool Function(int) seek,
    VoidCallback flush,
    ValueChanged<int> turn,
  ) {
    _owner = owner;
    _seek = seek;
    _flush = flush;
    _turn = turn;
  }

  void _detach(Object owner) {
    if (!identical(_owner, owner)) return;
    _owner = null;
    _seek = null;
    _flush = null;
    _turn = null;
  }
}

class ReaderViewport extends StatefulWidget {
  final ReaderViewportController? controller;
  final String text;
  final TextStyle style;
  final TextScaler scaler;
  final double width, height, margin, pageHeightFactor;
  final int anchor;
  final int? highlightStart, highlightEnd;
  final bool scrolling, compactFlow, firstChapter, lastChapter;
  final ValueChanged<int> onPosition, onChapter;
  final ValueChanged<int>? onSeek;
  final ValueChanged<bool>? onBookBoundary;
  final List<ReadingNote> notes;
  final void Function(int start, int end, bool comment)? onAnnotate;
  final void Function(int start, int end)? onAnki;
  final void Function(int start, int end, String color)? onHighlight;
  final VoidCallback? onLoading, onReady;
  final ReaderPreferences? preferences;
  final VoidCallback? onToggleControls;
  final void Function(int offset, bool end)? onBoundary;
  final bool selectingRange;
  final List<BookFootnote> footnotes;
  final ValueChanged<BookFootnote>? onFootnote;

  /// Tap on an illustration (in the zone that would toggle the controls).
  final ValueChanged<BookIllustration>? onImage;
  final List<BookMarkup> markup;
  final List<BookIllustration> illustrations;
  final List<int> chapterBreaks;
  final bool showScrollbar;

  /// [at] is where the link starts in [text], so whole-book flows can resolve
  /// relative links against the chapter that contains them.
  final void Function(String href, int at)? onLink;
  const ReaderViewport({
    super.key,
    this.controller,
    required this.text,
    required this.style,
    required this.scaler,
    required this.width,
    required this.height,
    required this.margin,
    this.pageHeightFactor = 1,
    required this.anchor,
    this.highlightStart,
    this.highlightEnd,
    required this.scrolling,
    this.compactFlow = false,
    required this.firstChapter,
    required this.lastChapter,
    required this.onPosition,
    required this.onChapter,
    this.onSeek,
    this.onBookBoundary,
    this.notes = const [],
    this.onAnnotate,
    this.onAnki,
    this.onHighlight,
    this.onLoading,
    this.onReady,
    this.preferences,
    this.onToggleControls,
    this.onBoundary,
    this.selectingRange = false,
    this.footnotes = const [],
    this.onFootnote,
    this.onImage,
    this.markup = const [],
    this.illustrations = const [],
    this.chapterBreaks = const [],
    this.showScrollbar = false,
    this.onLink,
  });
  @override
  State<ReaderViewport> createState() => _ReaderViewportState();
}

class _ReaderViewportState extends State<ReaderViewport> {
  List<ReaderSlice>? pages;
  PageController? pager;
  ScrollController? scroll;
  int index = 0;
  String? error;
  bool interacted = false;
  Offset? down;
  DateTime? downAt;
  int? tapPointer;
  bool tapMoved = false;
  bool tapLinkHandled = false;
  BookIllustration? tappedImage;
  bool hasSelection = false;
  final selectionArea = GlobalKey<SelectionAreaState>();
  final selectedRanges = <int, TextSelection>{};
  final recognizers = <Object, TapGestureRecognizer>{};
  TextSelection get sourceSelection {
    if (selectedRanges.isEmpty) {
      return const TextSelection.collapsed(offset: -1);
    }
    return TextSelection(
      baseOffset: selectedRanges.values
          .map((s) => s.start)
          .reduce((a, b) => a < b ? a : b),
      extentOffset: selectedRanges.values
          .map((s) => s.end)
          .reduce((a, b) => a > b ? a : b),
    );
  }

  final images = <ReaderSlice, BookIllustration>{};
  bool crossingChapter = false;
  DateTime lastPositionUpdate = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? positionUpdateTimer;
  final starts = <double>[], heights = <double>[];
  final chapterSeparators = <bool>[];
  late List<BookMarkup> markupByStart;
  late List<int> markupPrefixMaxEnd;
  late ReaderRangeIndex<BookFootnote> footnoteIndex;
  late ReaderRangeIndex<ReadingNote> noteIndex;
  double contentHeight = 0;
  bool layoutComplete = false;
  late final int layoutStart = widget.onSeek == null
      ? 0
      : readerWindowStart(widget.text, widget.anchor);
  Completer<void>? morePagesRequested;
  bool get progressiveLayout => widget.text.length > 40000;
  String _text(ReaderSlice page) {
    final text = widget.text.substring(page.start, page.end);
    return text.trimRight();
  }

  // The scroll viewport and a reading page can have different heights.
  double get viewportExtent => widget.height;
  double get extent => widget.scrolling && !widget.compactFlow
      ? viewportExtent * widget.pageHeightFactor
      : viewportExtent;
  double get textHeight =>
      viewportExtent * (widget.scrolling ? widget.pageHeightFactor : 1) - 32;
  double get textWidth => widget.width - widget.margin * 2;
  double _measuredTextWidth(int at) {
    final block = _blockAt(at)?.block;
    final borderAndMargin = block == 'pre'
        ? 8.0
        : block == 'aside'
        ? 9.0
        : 0.0;
    return (textWidth - _indent(at) - borderAndMargin)
        .clamp(1.0, double.infinity)
        .toDouble();
  }

  /// Space above and below an illustration.
  static const imageGap = 12.0;
  final imageSizes = <BookIllustration, Size?>{};

  /// Displayed size of an illustration: its own proportions, never wider than
  /// the text column, never taller than the screen, and never enlarged past
  /// its natural size (small icons and formulas stay small).
  Size illustrationBox(BookIllustration image) {
    final maxWidth = textWidth.clamp(1.0, double.infinity).toDouble();
    final maxHeight = (viewportExtent - 32 - imageGap * 2)
        .clamp(48.0, double.infinity)
        .toDouble();
    final natural = imageSizes.putIfAbsent(
      image,
      () => imageHeaderSize(image.bytes),
    );
    if (natural == null) {
      // Unknown format: a moderate box; the image is fitted inside it.
      return Size(maxWidth, math.min(maxWidth * .75, maxHeight));
    }
    var width = math.min(natural.width, maxWidth);
    var height = width * natural.height / natural.width;
    if (height > maxHeight) {
      height = maxHeight;
      width = height * natural.width / natural.height;
    }
    return Size(width, height);
  }

  double _imageExtent(BookIllustration image) =>
      illustrationBox(image).height + imageGap * 2;

  /// Visible height of one piece of a fixed page (see `pageContent`).
  double _pagePieceExtent(ReaderSlice piece) {
    final image = images[piece];
    return image != null ? _imageExtent(image) : (piece.height ?? 0) + 24;
  }

  double _pageUsed(ReaderSlice page) => (page.segments ?? [page]).fold(
    0.0,
    (sum, piece) => sum + _pagePieceExtent(piece),
  );
  BookMarkup? _blockAt(int at) {
    final ranges = _markupOverlapping(at, at + 1);
    return ranges.where((r) => r.heading > 0).firstOrNull ??
        ranges.where((r) => r.block != null).firstOrNull;
  }

  double _indent(int at) {
    if (!widget.scrolling) return 0;
    final block = _blockAt(at);
    if (block?.block == 'li') return 28.0 * (block!.depth.clamp(1, 3));
    if (const {'blockquote', 'dd', 'aside'}.contains(block?.block)) return 18;
    return 0;
  }

  bool get _justify => widget.preferences?.textAlign == 'justify';

  /// Body text alignment chosen in the reader preferences.
  TextAlign _bodyAlignment(int at) {
    if (!_justify) return TextAlign.left;
    final block = _blockAt(at);
    return block?.code == true || block?.block == 'pre'
        ? TextAlign.left
        : TextAlign.justify;
  }

  TextAlign _alignment(int at) {
    // A page holds several paragraphs, so per-paragraph markup cannot apply.
    if (!widget.scrolling) return _bodyAlignment(at);
    final align = _markupOverlapping(at, at + 1)
        .where((r) => r.start <= at && r.end > at && r.align != null)
        .firstOrNull
        ?.align;
    if (align != null) {
      return switch (align) {
        'center' => TextAlign.center,
        'right' => TextAlign.right,
        // Book-requested justification follows the reader's own choice:
        // without hyphenation it leaves gaps on narrow phone screens.
        'left' => TextAlign.left,
        _ => _bodyAlignment(at),
      };
    }
    return (_blockAt(at)?.heading ?? 0) > 0
        ? TextAlign.center
        : _bodyAlignment(at);
  }

  /// True when a justified slice stops inside a paragraph (a page or screen
  /// boundary). Its last line must stay justified like the lines above it.
  bool _needsJustifyFiller(int start, int length) {
    if (_alignment(start) != TextAlign.justify) return false;
    final text = widget.text;
    for (var i = start + length; i < text.length; i++) {
      final unit = text.codeUnitAt(i);
      if (unit == 10) return false;
      if (unit != 32 && unit != 9 && unit != 0xA0 && unit != 13) return true;
    }
    return false;
  }

  /// Flutter never justifies the last line of a text. A transparent word that
  /// cannot fit on that line moves to a new (clipped) line, so the real last
  /// line is justified. It is appended after the text and shifts no offsets.
  InlineSpan _withJustifyFiller(InlineSpan span, double width) => TextSpan(
    children: [
      span,
      TextSpan(
        text: justifyFillerText,
        style: widget.style.copyWith(
          color: const Color(0x00000000),
          backgroundColor: const Color(0x00000000),
          letterSpacing: width * .35,
          decoration: TextDecoration.none,
        ),
      ),
    ],
  );

  @override
  void initState() {
    super.initState();
    _reportStart(widget.anchor);
    _indexMarkup();
    _indexFootnotes();
    _indexNotes();
    widget.controller?._attach(
      this,
      _seekCached,
      _updateScrolledPosition,
      _keyStep,
    );
    widget.onLoading?.call();
    _layout();
  }

  @override
  void didUpdateWidget(covariant ReaderViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.markup, widget.markup)) _indexMarkup();
    if (!identical(oldWidget.footnotes, widget.footnotes)) _indexFootnotes();
    if (!identical(oldWidget.notes, widget.notes)) _indexNotes();
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller?._detach(this);
      widget.controller?._attach(
        this,
        _seekCached,
        _updateScrolledPosition,
        _keyStep,
      );
    }
  }

  void _indexNotes() {
    noteIndex = ReaderRangeIndex(
      widget.notes,
      start: (note) => note.start,
      end: (note) => note.end,
    );
  }

  bool _seekCached(int anchor) {
    final list = pages;
    if (!mounted ||
        list == null ||
        list.isEmpty ||
        anchor < layoutStart ||
        anchor > list.last.end) {
      return false;
    }
    var low = 0, high = list.length;
    while (low < high) {
      final middle = (low + high) >> 1;
      if (list[middle].start <= anchor) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    final target = (low - 1).clamp(0, list.length - 1);
    if (widget.scrolling && scroll?.hasClients != true ||
        !widget.scrolling && pager?.hasClients != true) {
      return false;
    }
    positionUpdateTimer?.cancel();
    positionUpdateTimer = null;
    interacted = false;
    selectionArea.currentState?.selectableRegion.clearSelection();
    selectedRanges.clear();
    hasSelection = false;
    if (widget.scrolling) {
      var pixels = starts[target];
      for (final segment in list[target].segments ?? [list[target]]) {
        if (images.containsKey(segment)) {
          if (anchor <= segment.start) break;
        } else if (anchor <= segment.end) {
          final text = _text(segment);
          final painter = _painter(text, start: segment.start);
          pixels +=
              5 +
              painter
                  .getOffsetForCaret(
                    TextPosition(
                      offset: (anchor - segment.start).clamp(0, text.length),
                    ),
                    Rect.zero,
                  )
                  .dy;
          painter.dispose();
          break;
        }
        pixels += _segmentExtent(segment);
      }
      scroll!.jumpTo(pixels.clamp(0, scroll!.position.maxScrollExtent));
    } else {
      pager!.jumpToPage(target);
    }
    setState(() => index = target);
    _reportStart(anchor);
    _reportPage();
    if (!layoutComplete && list.length - target <= 8) _requestMorePages();
    return true;
  }

  void _indexFootnotes() {
    footnoteIndex = ReaderRangeIndex(
      widget.footnotes,
      start: (note) => note.start,
      end: (note) => note.end,
    );
  }

  void _indexMarkup() {
    final ordered = widget.markup.asMap().entries.toList()
      ..sort((a, b) {
        final byStart = a.value.start.compareTo(b.value.start);
        return byStart != 0 ? byStart : a.key.compareTo(b.key);
      });
    markupByStart = [for (final entry in ordered) entry.value];
    var maxEnd = -1;
    final prefixMaxEnd = <int>[];
    for (final item in markupByStart) {
      if (item.end > maxEnd) maxEnd = item.end;
      prefixMaxEnd.add(maxEnd);
    }
    markupPrefixMaxEnd = prefixMaxEnd;
  }

  Iterable<BookMarkup> _markupOverlapping(int start, int end) sync* {
    var low = 0, high = markupPrefixMaxEnd.length;
    while (low < high) {
      final middle = (low + high) >> 1;
      if (markupPrefixMaxEnd[middle] > start) {
        high = middle;
      } else {
        low = middle + 1;
      }
    }
    for (var i = low; i < markupByStart.length; i++) {
      final range = markupByStart[i];
      if (range.start >= end) break;
      if (range.end > start) yield range;
    }
  }

  @override
  void dispose() {
    widget.controller?._detach(this);
    for (final recognizer in recognizers.values) {
      recognizer.dispose();
    }
    pager?.dispose();
    scroll?.dispose();
    positionUpdateTimer?.cancel();
    final pending = morePagesRequested;
    morePagesRequested = null;
    if (pending != null && !pending.isCompleted) pending.complete();
    super.dispose();
  }

  TextStyle _styleAt(int offset, [Iterable<BookMarkup>? matching]) {
    var style = widget.style;
    for (final range in matching ?? _markupOverlapping(offset, offset + 1)) {
      if (range.start > offset || range.end <= offset) continue;
      if (range.heading > 0) {
        style = style.copyWith(
          fontSize:
              (widget.style.fontSize ?? 22) * (range.heading == 1 ? 1.4 : 1.2),
          fontWeight: FontWeight.w700,
          height: 1.25,
        );
      }
      if (range.bold) style = style.copyWith(fontWeight: FontWeight.w700);
      if (range.italic) style = style.copyWith(fontStyle: FontStyle.italic);
      if (range.code) {
        style = style.copyWith(
          fontFamily: 'monospace',
          fontSize: (widget.style.fontSize ?? 22) * .88,
        );
      }
      if (range.href != null) {
        style = style.copyWith(
          color: (widget.style.color?.computeLuminance() ?? 0) > .5
              ? const Color(0xff8acbea)
              : const Color(0xff17658a),
          decoration: TextDecoration.underline,
        );
      }
    }
    return style;
  }

  BookFootnote? _footnoteAt(int offset, List<BookFootnote> local) => local
      .where((note) => note.start <= offset && note.end > offset)
      .firstOrNull;

  String _noteMarker(String text) => text.replaceAllMapped(
    RegExp(r'[0-9]'),
    (match) => '⁰¹²³⁴⁵⁶⁷⁸⁹'[int.parse(match.group(0)!)],
  );

  TextStyle _noteMarkerStyle(TextStyle base) => base.copyWith(
    fontSize: (base.fontSize ?? widget.style.fontSize ?? 22) * .68,
    height: 1,
  );

  TextSpan _richText(int start, int end) {
    final matching = _markupOverlapping(start, end).toList();
    final footnotes = footnoteIndex.overlapping(start, end);
    final points = <int>{
      start,
      end,
      for (final r in matching) ...[
        r.start.clamp(start, end),
        r.end.clamp(start, end),
      ],
      for (final note in footnotes) ...[
        note.start.clamp(start, end),
        note.end.clamp(start, end),
      ],
    }.toList()..sort();
    return TextSpan(
      style: widget.style,
      children: [
        for (var i = 0; i < points.length - 1; i++)
          TextSpan(
            text: _footnoteAt(points[i], footnotes) == null
                ? widget.text.substring(points[i], points[i + 1])
                : _noteMarker(widget.text.substring(points[i], points[i + 1])),
            style: _footnoteAt(points[i], footnotes) == null
                ? _styleAt(points[i], matching)
                : _noteMarkerStyle(_styleAt(points[i], matching)),
          ),
      ],
    );
  }

  TextPainter _painter(String text, {int start = 0}) => TextPainter(
    text: _needsJustifyFiller(start, text.length)
        ? _withJustifyFiller(
            _richText(start, start + text.length),
            _measuredTextWidth(start),
          )
        : _richText(start, start + text.length),
    textDirection: TextDirection.ltr,
    textScaler: widget.scaler,
    textAlign: _alignment(start),
    strutStyle: StrutStyle.fromTextStyle(widget.style),
  )..layout(maxWidth: _measuredTextWidth(start));

  double _segmentExtent(ReaderSlice segment) {
    final image = images[segment];
    if (image != null) return _imageExtent(image);
    final block = _blockAt(segment.start)?.block;
    final blockMargin = const {'aside', 'pre'}.contains(block) ? 8.0 : 0.0;
    return (segment.height ?? 0) + (widget.scrolling ? 10 : 24) + blockMargin;
  }

  void _requestMorePages() {
    final pending = morePagesRequested;
    morePagesRequested = null;
    if (pending != null && !pending.isCompleted) pending.complete();
  }

  void _publishLayout(List<ReaderSlice> result) {
    if (!mounted || result.isEmpty) return;
    final chapterEnds = widget.chapterBreaks
        .where((at) => at >= 2)
        .map((at) => at - 2)
        .toSet();
    for (var i = starts.length; i < result.length; i++) {
      starts.add(contentHeight);
      final divider = chapterEnds.contains(result[i].end);
      chapterSeparators.add(divider);
      final height = widget.scrolling
          ? widget.compactFlow
                ? _segmentExtent(result[i]) + 4 + (divider ? 1 : 0)
                : extent
          : extent;
      heights.add(height);
      contentHeight += height;
    }
    if (pages != null) {
      setState(() => pages = List.unmodifiable(result));
      _reportPage();
      return;
    }
    final imageAtAnchor = result.indexWhere(
      (page) => images.containsKey(page) && page.start == widget.anchor,
    );
    index =
        (imageAtAnchor >= 0
                ? imageAtAnchor
                : result.lastIndexWhere((p) => p.start <= widget.anchor))
            .clamp(0, result.length - 1);
    if (widget.anchor == 0) index = 0;
    pager = PageController(initialPage: index);
    var pixels = starts[index];
    if (widget.scrolling) {
      final page = result[index];
      var withinPage = 0.0;
      for (final segment in page.segments ?? [page]) {
        if (images.containsKey(segment)) {
          if (widget.anchor <= segment.start) break;
          withinPage += _segmentExtent(segment);
          continue;
        }
        final text = _text(segment);
        if (widget.anchor <= segment.end) {
          final painter = _painter(text, start: segment.start);
          withinPage +=
              5 +
              painter
                  .getOffsetForCaret(
                    TextPosition(
                      offset: (widget.anchor - segment.start).clamp(
                        0,
                        text.length,
                      ),
                    ),
                    Rect.zero,
                  )
                  .dy;
          painter.dispose();
          break;
        }
        withinPage += _segmentExtent(segment);
      }
      pixels += withinPage;
    }
    scroll = ScrollController(
      initialScrollOffset: pixels.clamp(
        0,
        (contentHeight - viewportExtent).clamp(0, double.infinity),
      ),
    );
    setState(() => pages = List.unmodifiable(result));
    _reportPage();
    widget.onReady?.call();
  }

  /// Median page length of the laid-out text pages. Chapter ends, the last
  /// page and illustrations are short by nature and left out.
  void _measureScreen(List<ReaderSlice> list) {
    final controller = widget.controller;
    if (controller == null) return;
    if (widget.compactFlow) {
      // Items here are paragraphs: a screen is as many as fill its height.
      final screens = <int>[];
      var chars = 0, used = 0.0;
      for (var i = 0; i < list.length && i < heights.length; i++) {
        if (screens.length == 400) break;
        chars += list[i].end - list[i].start;
        used += heights[i];
        if (used < viewportExtent) continue;
        screens.add((chars * viewportExtent / used).round());
        chars = 0;
        used = 0;
      }
      if (screens.length < 3) return;
      screens.sort();
      controller.charsPerScreen.value = screens[screens.length ~/ 2].toDouble();
      return;
    }
    final chapterEnds = widget.chapterBreaks.map((at) => at - 2).toSet();
    final lengths = <int>[
      for (var i = 0; i < list.length - 1 && i < 400; i++)
        if (!images.containsKey(list[i]) &&
            !chapterEnds.contains(list[i].end) &&
            list[i].end > list[i].start)
          list[i].end - list[i].start,
    ]..sort();
    if (lengths.length < 3) return;
    controller.charsPerScreen.value = lengths[lengths.length ~/ 2].toDouble();
  }

  void _reportStart(int at) =>
      widget.controller?.screenStart = (text: widget.text, start: at);

  void _reportPage() {
    final list = pages;
    if (!widget.scrolling && list != null && list.isNotEmpty) {
      _reportStart(list[index.clamp(0, list.length - 1)].start);
    }
    if (list != null) _measureScreen(list);
    widget.controller?.screens.value = widget.compactFlow || list == null
        ? null
        : (text: widget.text, pages: list, complete: layoutComplete);
    final info = widget.controller?.pageInfo;
    if (info == null || !mounted) return;
    info.value = widget.compactFlow || list == null || layoutStart > 0
        ? null
        : (page: index + 1, count: list.length, complete: layoutComplete);
    widget.controller?.visibleRange.value = list == null || list.isEmpty
        ? null
        : (
            start: list[index.clamp(0, list.length - 1)].start,
            end: list[index.clamp(0, list.length - 1)].end,
          );
  }

  Future<void> _layout() async {
    try {
      final result = <ReaderSlice>[];
      final orderedImages = [...widget.illustrations]
        ..sort((a, b) => a.offset.compareTo(b.offset));
      final currentPage = <ReaderSlice>[];
      var usedPageHeight = 0.0;
      void finishPage() {
        if (currentPage.isEmpty) return;
        result.add(
          ReaderSlice(
            currentPage.first.start,
            currentPage.last.end,
            height: extent,
            segments: List.unmodifiable(currentPage),
          ),
        );
        currentPage.clear();
        usedPageHeight = 0;
      }

      void addSegment(ReaderSlice segment) {
        if (!widget.scrolling || widget.compactFlow) {
          result.add(segment);
          return;
        }
        final segmentHeight = _segmentExtent(segment);
        final pageCapacity = extent - 16;
        if (currentPage.isNotEmpty &&
            usedPageHeight + segmentHeight > pageCapacity) {
          finishPage();
        }
        currentPage.add(segment);
        usedPageHeight += segmentHeight;
        if (usedPageHeight >= pageCapacity) finishPage();
      }

      // Page mode: an illustration shares its page with the text around it.
      // [openImagePage] still has room below its last illustration for the
      // first lines of the text that follows.
      int? openImagePage;
      double? roomBelowImage;
      final minimumRoom =
          widget.scaler.scale(widget.style.fontSize ?? 22) *
          (widget.style.height ?? 1.4) *
          2;

      var from = layoutStart;
      var laidOutSlices = 0;
      Future<void> appendText(int end) async {
        if (end <= from) return;
        Future<void> paginateRange(int base, int limit) async {
          if (limit <= base) return;
          final paragraphBoundaries = <int>{
            base,
            if (widget.scrolling)
              ...RegExp(r'\n\n')
                  .allMatches(widget.text.substring(base, limit))
                  .map((match) => base + match.end),
            limit,
          }.toList()..sort();
          for (
            var paragraph = 0;
            paragraph < paragraphBoundaries.length - 1;
            paragraph++
          ) {
            final paragraphStart = paragraphBoundaries[paragraph];
            final paragraphEnd = paragraphBoundaries[paragraph + 1];
            if (paragraphStart == paragraphEnd) continue;
            if (widget.text
                .substring(paragraphStart, paragraphEnd)
                .trim()
                .isEmpty) {
              continue;
            }
            final block = _blockAt(paragraphStart)?.block;
            final blockMargin = const {'aside', 'pre'}.contains(block)
                ? 8.0
                : 0.0;
            final firstHeight = !widget.scrolling
                ? roomBelowImage
                : widget.scrolling &&
                      !widget.compactFlow &&
                      currentPage.isNotEmpty
                ? (extent - 16 - usedPageHeight - 10 - blockMargin)
                      .clamp(0.0, textHeight)
                      .toDouble()
                : null;
            // Each page is placed as soon as it is measured: a long chapter
            // (or a book without chapters) shows its first screens and waits
            // for the reader instead of laying out every page up front.
            Future<bool> place(ReaderSlice slice) async {
              final piece = ReaderSlice(
                paragraphStart + slice.start,
                paragraphStart + slice.end,
                height: slice.height,
              );
              final host = openImagePage;
              openImagePage = null;
              roomBelowImage = null;
              if (host != null &&
                  host < result.length &&
                  _pageUsed(result[host]) + _pagePieceExtent(piece) <=
                      extent + .5) {
                final page = result[host];
                result[host] = ReaderSlice(
                  page.start,
                  piece.end,
                  height: extent,
                  segments: List.unmodifiable([
                    ...page.segments ?? [page],
                    piece,
                  ]),
                );
              } else {
                addSegment(piece);
              }
              if (progressiveLayout && result.isNotEmpty) {
                if (pages == null && result.last.end >= widget.anchor) {
                  final anchorPage = result.lastIndexWhere(
                    (page) => page.start <= widget.anchor,
                  );
                  if (result.length - anchorPage >= 4) {
                    _publishLayout(result);
                  }
                } else if (pages != null &&
                    result.length - starts.length >= 4) {
                  _publishLayout(result);
                }
                if (pages != null && result.length - index >= 16) {
                  _publishLayout(result);
                  morePagesRequested ??= Completer<void>();
                  await morePagesRequested!.future;
                  if (!mounted) return false;
                }
              }
              if (++laidOutSlices % 24 == 0) {
                await Future<void>.delayed(Duration.zero);
                if (!mounted) return false;
              }
              return true;
            }

            await paginateReader(
              widget.text.substring(paragraphStart, paragraphEnd),
              widget.style,
              _measuredTextWidth(paragraphStart),
              textHeight,
              widget.scaler,
              cancelled: () => !mounted,
              firstPageHeight: firstHeight,
              widthAt: (start) => _measuredTextWidth(paragraphStart + start),
              styledText: (a, b) =>
                  _richText(paragraphStart + a, paragraphStart + b),
              onPage: place,
            );
            if (!mounted) return;
          }
          // The room below an illustration belongs to its own chapter.
          openImagePage = null;
          roomBelowImage = null;
        }

        var cursor = from;
        final chapterStarts =
            widget.chapterBreaks.where((at) => at > from && at <= end).toList()
              ..sort();
        for (var part = 0; part < chapterStarts.length; part++) {
          final chapterStart = chapterStarts[part];
          // Whole-book flow inserts two newlines before a chapter. Keep them
          // out of text layout; fixed-page mode still starts that chapter on
          // a fresh screen, while compact mode keeps the flow tight.
          final chapterEnd = (chapterStart - 2).clamp(cursor, end);
          await paginateRange(cursor, chapterEnd);
          if (widget.scrolling && !widget.compactFlow) finishPage();
          cursor = chapterStart;
          if (part % 32 == 31) {
            await Future<void>.delayed(Duration.zero);
            if (!mounted) return;
          }
        }
        await paginateRange(cursor, end);
        from = end;
      }

      for (final image in orderedImages.where(
        (image) => image.offset >= layoutStart,
      )) {
        final at = image.offset.clamp(from, widget.text.length);
        await appendText(at);
        final slice = ReaderSlice(at, at, height: _imageExtent(image));
        images[slice] = image;
        if (widget.scrolling) {
          // Vertical pages take the figure like a paragraph: it starts a new
          // page only when the rest of the current one is too short.
          addSegment(slice);
          continue;
        }
        final last = result.lastOrNull;
        final sameChapter =
            last != null &&
            !widget.chapterBreaks.any((b) => b > last.start && b <= at);
        if (last != null &&
            sameChapter &&
            _pageUsed(last) + _pagePieceExtent(slice) <= extent + .5) {
          result[result.length - 1] = ReaderSlice(
            last.start,
            math.max(last.end, at),
            height: extent,
            segments: List.unmodifiable([
              ...last.segments ?? [last],
              slice,
            ]),
          );
        } else {
          result.add(
            ReaderSlice(
              at,
              at,
              height: extent,
              segments: List.unmodifiable([slice]),
            ),
          );
        }
        final room = extent - _pageUsed(result.last) - 24 - 4;
        if (room >= minimumRoom) {
          openImagePage = result.length - 1;
          roomBelowImage = room;
        }
      }
      await appendText(widget.text.length);
      if (widget.scrolling && !widget.compactFlow) finishPage();
      if (result.isEmpty) {
        result.add(
          widget.scrolling
              ? ReaderSlice(
                  0,
                  0,
                  height: extent,
                  segments: const [ReaderSlice(0, 0, height: 0)],
                )
              : const ReaderSlice(0, 0),
        );
      }
      if (!mounted) return;
      layoutComplete = true;
      _publishLayout(result);
    } catch (e) {
      if (mounted) setState(() => error = describeError(e));
    }
  }

  void _scrolled() {
    if (!interacted || pages == null || !scroll!.hasClients) return;
    final elapsed = DateTime.now().difference(lastPositionUpdate);
    const interval = Duration(milliseconds: 250);
    if (elapsed < interval) {
      positionUpdateTimer ??= Timer(interval - elapsed, () {
        positionUpdateTimer = null;
        _updateScrolledPosition();
      });
      return;
    }
    _updateScrolledPosition();
  }

  /// The reader went on from the last screen of the last chapter.
  bool passedEnd = false;

  void _updateScrolledPosition() {
    if (!interacted || pages == null || !scroll!.hasClients) return;
    positionUpdateTimer?.cancel();
    positionUpdateTimer = null;
    lastPositionUpdate = DateTime.now();
    final pixels = scroll!.offset.clamp(0, scroll!.position.maxScrollExtent);
    final next = starts
        .lastIndexWhere((s) => s <= pixels)
        .clamp(0, pages!.length - 1);
    if (!layoutComplete && pages!.length - next <= 8) _requestMorePages();
    final page = pages![next];
    var withinPage = (pixels - starts[next]).clamp(0, heights[next]).toDouble();
    var position = page.start;
    for (final segment in page.segments ?? [page]) {
      if (images.containsKey(segment)) {
        position = segment.start;
        final itemExtent = _segmentExtent(segment);
        if (withinPage <= itemExtent) break;
        withinPage -= itemExtent;
        position = segment.end;
        continue;
      }
      final itemExtent = _segmentExtent(segment);
      if (withinPage <= itemExtent) {
        final text = _text(segment);
        final painter = _painter(text, start: segment.start);
        final within = painter
            .getPositionForOffset(
              Offset(0, (withinPage - 5).clamp(0, segment.height ?? 0)),
            )
            .offset;
        position = (segment.start + within).clamp(segment.start, segment.end);
        painter.dispose();
        break;
      }
      withinPage -= itemExtent;
      position = segment.end;
    }
    if (index != next) {
      setState(() => index = next);
      _reportPage();
    }
    _reportStart(position.clamp(page.start, page.end));
    final bottom =
        layoutComplete &&
        widget.lastChapter &&
        pixels >= scroll!.position.maxScrollExtent - 1;
    if (!bottom) passedEnd = false;
    // A text that fits the screen ends only when it is swiped past.
    final atEnd = bottom && (pixels > 0 || passedEnd);
    widget.onPosition(
      atEnd ? widget.text.length : position.clamp(page.start, page.end),
    );
  }

  void _step(int delta) {
    hasSelection = false;
    final list = pages;
    if (list == null) return;
    if (widget.scrolling && scroll!.hasClients) {
      final at = scroll!.offset, max = scroll!.position.maxScrollExtent;
      if (delta > 0 && at >= max - 1) {
        if (!layoutComplete) {
          _requestMorePages();
          return;
        }
        if (!widget.lastChapter) {
          widget.onChapter(1);
        } else {
          passedEnd = true;
          widget.onPosition(widget.text.length);
        }
        return;
      }
      if (delta < 0 && at <= 1) {
        _earlier();
        return;
      }
      interacted = true;
      scroll!.animateTo(
        (at + delta * extent).clamp(0, max),
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
      );
      return;
    }
    final next = index + delta;
    if (next < 0) {
      _earlier();
      return;
    }
    if (next >= list.length) {
      if (!layoutComplete) {
        _requestMorePages();
        return;
      }
      if (!widget.lastChapter) {
        widget.onChapter(1);
      } else {
        widget.onPosition(widget.text.length);
      }
      return;
    }
    interacted = true;
    if (!layoutComplete && list.length - next <= 8) _requestMorePages();
    if (widget.scrolling) {
      scroll!.animateTo(
        next * extent,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
      );
    } else {
      pager!.animateToPage(
        next,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
      );
    }
  }

  void _keyStep(int direction, {bool line = false}) {
    if (!readerShortcutsAllowed(context) || hasSelection) return;
    if (line && widget.scrolling && scroll?.hasClients == true) {
      interacted = true;
      final target =
          (scroll!.offset + direction * (widget.style.fontSize ?? 22) * 1.5)
              .clamp(0.0, scroll!.position.maxScrollExtent);
      scroll!.animateTo(
        target,
        duration: const Duration(milliseconds: 80),
        curve: Curves.linear,
      );
    } else {
      _step(direction);
    }
  }

  void _keyBoundary(bool end) {
    if (!readerShortcutsAllowed(context) || hasSelection) return;
    if (widget.onBookBoundary != null) {
      widget.onBookBoundary!(end);
    } else {
      widget.onSeek?.call(end ? widget.text.length : 0);
    }
  }

  void _tapAt(double fraction) {
    if (hasSelection) return;
    final action = widget.preferences?.tapAt(fraction);
    if (action == 'previous') _step(-1);
    if (action == 'next') _step(1);
    if (action == 'controls') widget.onToggleControls?.call();
  }

  bool _isReadingTap(PointerUpEvent event) =>
      tapPointer == event.pointer &&
      !tapMoved &&
      !hasSelection &&
      down != null &&
      (event.position - down!).distance <= kTouchSlop &&
      downAt != null &&
      DateTime.now().difference(downAt!).inMilliseconds <= 350;

  void _dispatchLink(VoidCallback activate) {
    if (tapLinkHandled) return;
    tapLinkHandled = true;
    // Native span taps, the selectable-text fallback and accessibility all
    // share one activation, regardless of pointer dispatch order.
    scheduleMicrotask(() => tapLinkHandled = false);
    activate();
  }

  // SelectableText does not dispatch inline TextSpan recognizers. Resolve
  // short pointer taps against the same glyph boxes used to measure the page,
  // before considering the configured reading tap zones.
  bool _activateTextLink(ReaderSlice segment, Offset position) {
    final raw = _text(segment);
    final end = segment.start + raw.length;
    final painter = _painter(raw, start: segment.start);
    bool contains(int start, int finish) => painter
        .getBoxesForSelection(
          TextSelection(
            baseOffset: (start - segment.start).clamp(0, raw.length),
            extentOffset: (finish - segment.start).clamp(0, raw.length),
          ),
        )
        .any((box) => box.toRect().inflate(2).contains(position));
    try {
      for (final note in footnoteIndex.overlapping(segment.start, end)) {
        if (contains(note.start, note.end)) {
          _dispatchLink(() => widget.onFootnote?.call(note));
          return true;
        }
      }
      for (final link in _markupOverlapping(segment.start, end)) {
        if (link.href != null && contains(link.start, link.end)) {
          _dispatchLink(() => widget.onLink?.call(link.href!, link.start));
          return true;
        }
      }
      return false;
    } finally {
      painter.dispose();
    }
  }

  Widget _scrollingList(
    List<ReaderSlice> list,
    Widget Function(int index) item,
  ) => ListView.builder(
    physics: const AlwaysScrollableScrollPhysics(
      parent: ClampingScrollPhysics(),
    ),
    controller: scroll,
    itemExtentBuilder: (i, _) => heights[i],
    padding: EdgeInsets.zero,
    itemCount: list.length,
    itemBuilder: (_, i) => item(i),
  );

  void _earlier() {
    if (layoutStart > 0) {
      widget.onSeek?.call(layoutStart - 1);
    } else if (!widget.firstChapter) {
      widget.onChapter(-1);
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = pages;
    if (list == null) {
      return Center(
        child: error == null
            ? const CircularProgressIndicator()
            : Padding(padding: const EdgeInsets.all(24), child: Text(error!)),
      );
    }
    InlineSpan span(ReaderSlice segment) {
      final raw = _text(segment);
      final base = segment.start;
      final markupRanges = _markupOverlapping(base, base + raw.length).toList();
      final footnotes = footnoteIndex.overlapping(base, base + raw.length);
      final ranges = <({int start, int end, Color color})>[
        for (final note
            in (widget.preferences?.showHighlights ?? true)
                ? noteIndex.overlapping(base, base + raw.length)
                : const <ReadingNote>[])
          (
            start: note.start,
            end: note.end,
            color: noteColors[note.color] ?? noteColors['yellow']!,
          ),
        if (widget.highlightStart != null && widget.highlightEnd != null)
          (
            start: widget.highlightStart!,
            end: widget.highlightEnd!,
            color: noteColors['yellow']!,
          ),
      ].where((r) => r.start < base + raw.length && r.end > base).toList();
      final points = <int>{
        0,
        raw.length,
        for (final r in ranges) ...[
          (r.start - base).clamp(0, raw.length),
          (r.end - base).clamp(0, raw.length),
        ],
        for (final note in footnotes) ...[
          (note.start - base).clamp(0, raw.length),
          (note.end - base).clamp(0, raw.length),
        ],
        for (final r in markupRanges) ...[
          (r.start - base).clamp(0, raw.length),
          (r.end - base).clamp(0, raw.length),
        ],
      }.toList()..sort();
      final spans = <InlineSpan>[];
      for (var j = 0; j < points.length - 1; j++) {
        final link = markupRanges
            .where(
              (range) =>
                  range.href != null &&
                  range.start <= base + points[j] &&
                  range.end > base + points[j],
            )
            .firstOrNull;
        final footnote = footnotes
            .where(
              (n) => n.start <= base + points[j] && n.end > base + points[j],
            )
            .firstOrNull;
        final range = ranges
            .where(
              (r) => r.start <= base + points[j] && r.end > base + points[j],
            )
            .lastOrNull;
        spans.add(
          TextSpan(
            text: footnote == null
                ? raw.substring(points[j], points[j + 1])
                : _noteMarker(raw.substring(points[j], points[j + 1])),
            recognizer: footnote != null
                ? recognizers.putIfAbsent(
                    footnote,
                    () => TapGestureRecognizer()
                      ..onTap = () => _dispatchLink(
                        () => widget.onFootnote?.call(footnote),
                      ),
                  )
                : link == null
                ? null
                : recognizers.putIfAbsent(
                    (link.start, link.href),
                    () => TapGestureRecognizer()
                      ..onTap = () => _dispatchLink(
                        () => widget.onLink?.call(link.href!, link.start),
                      ),
                  ),
            style:
                (footnote == null
                        ? _styleAt(base + points[j], markupRanges)
                        : _noteMarkerStyle(
                            _styleAt(base + points[j], markupRanges),
                          ))
                    .merge(
                      range == null
                          ? (footnote == null
                                ? null
                                : const TextStyle(
                                    decoration: TextDecoration.underline,
                                  ))
                          : TextStyle(
                              backgroundColor: range.color,
                              color: const Color(0xff262626),
                            ),
                    ),
          ),
        );
      }
      return TextSpan(children: spans);
    }

    TextSpan justifiedSpan(ReaderSlice segment) {
      final text = span(segment) as TextSpan;
      return _needsJustifyFiller(segment.start, _text(segment).length)
          ? _withJustifyFiller(text, _measuredTextWidth(segment.start))
                as TextSpan
          : text;
    }

    double? fillerHeight(ReaderSlice segment) =>
        _needsJustifyFiller(segment.start, _text(segment).length)
        ? segment.height
        : null;

    Widget selectionToolbar(
      BuildContext context,
      TextSelection savedSelection,
      int base,
      TextSelectionToolbarAnchors anchors,
      VoidCallback hideToolbar,
      List<ContextMenuButtonItem> items,
    ) {
      final selectedText = savedSelection.isCollapsed
          ? null
          : widget.text.substring(
              (base + savedSelection.start).clamp(0, widget.text.length),
              (base + savedSelection.end).clamp(0, widget.text.length),
            );
      return readerSelectionToolbar(
        onDismiss: hideToolbar,
        selectedText: selectedText,
        context: context,
        width: widget.width,
        anchors: anchors,
        palette: widget.onHighlight == null || savedSelection.isCollapsed
            ? null
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final color in noteColors.entries)
                    IconButton(
                      tooltip:
                          'Выделить: ${switch (color.key) {
                            'green' => 'зелёный',
                            'blue' => 'синий',
                            'pink' => 'розовый',
                            _ => 'жёлтый',
                          }}',
                      onPressed: () {
                        hideToolbar();
                        widget.onHighlight!(
                          base + savedSelection.start,
                          base + savedSelection.end,
                          color.key,
                        );
                      },
                      icon: DecoratedBox(
                        decoration: BoxDecoration(
                          color: color.value,
                          shape: BoxShape.circle,
                        ),
                        child: SizedBox.square(
                          dimension: 26,
                          child: widget.preferences?.highlightColor == color.key
                              ? const Icon(
                                  Icons.check,
                                  size: 18,
                                  color: Colors.black87,
                                )
                              : null,
                        ),
                      ),
                    ),
                ],
              ),
        buttonItems: [
          if (widget.onBoundary != null && !savedSelection.isCollapsed)
            ContextMenuButtonItem(
              label: widget.selectingRange
                  ? 'Закончить здесь'
                  : 'Начать длинную цитату',
              onPressed: () {
                final selection = savedSelection;
                hideToolbar();
                widget.onBoundary!(
                  base +
                      (widget.selectingRange ? selection.end : selection.start),
                  widget.selectingRange,
                );
              },
            ),
          if (widget.onAnnotate != null && !savedSelection.isCollapsed)
            for (final comment in [false, true])
              ContextMenuButtonItem(
                label: comment ? 'Заметка' : 'Выделить',
                onPressed: () {
                  final selection = savedSelection;
                  hideToolbar();
                  widget.onAnnotate!(
                    base + selection.start,
                    base + selection.end,
                    comment,
                  );
                },
              ),
          if (widget.onAnki != null && !savedSelection.isCollapsed)
            ContextMenuButtonItem(
              label: 'Карточка Anki',
              onPressed: () {
                hideToolbar();
                widget.onAnki!(
                  base + savedSelection.start,
                  base + savedSelection.end,
                );
              },
            ),
          ...items,
        ],
      );
    }

    Widget pageContent(ReaderSlice segment) {
      final image = images[segment];
      if (image != null) {
        final box = illustrationBox(image);
        final ink = widget.style.color ?? const Color(0xff302b24);
        final darkPaper = ink.computeLuminance() > .5;
        Widget picture = Image.memory(
          image.bytes,
          width: box.width,
          height: box.height,
          fit: BoxFit.contain,
          cacheWidth: math.min(1600, (box.width * 3).round()),
          semanticLabel: image.label,
          errorBuilder: (_, _, _) => Center(
            child: Text(
              image.label,
              textAlign: TextAlign.center,
              style: widget.style.copyWith(
                fontSize: (widget.style.fontSize ?? 22) * .8,
                color: ink.withValues(alpha: .6),
              ),
            ),
          ),
        );
        if (darkPaper) {
          // White figure backgrounds glare on a dark page: tone them down.
          picture = ColorFiltered(
            colorFilter: const ColorFilter.mode(
              Color(0xffcfcfcf),
              BlendMode.modulate,
            ),
            child: picture,
          );
        }
        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerUp: (event) {
            if (_isReadingTap(event)) tappedImage = image;
          },
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: widget.margin,
              vertical: imageGap,
            ),
            child: Center(
              child: Semantics(
                button: widget.onImage != null,
                hint: widget.onImage == null ? null : 'Открыть иллюстрацию',
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: SizedBox(
                    width: box.width,
                    height: box.height,
                    child: picture,
                  ),
                ),
              ),
            ),
          ),
        );
      }
      final text = Listener(
        behavior: HitTestBehavior.opaque,
        onPointerUp: (event) {
          if (!_isReadingTap(event)) return;
          final position =
              event.localPosition -
              Offset(
                widget.margin + _indent(segment.start),
                widget.scrolling ? 5 : 12,
              );
          tapLinkHandled = _activateTextLink(segment, position);
        },
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            widget.margin + _indent(segment.start),
            widget.scrolling ? 5 : 12,
            widget.margin,
            widget.scrolling ? 5 : 12,
          ),
          child: SizedBox(
            width: textWidth - _indent(segment.start),
            // The justification filler line falls below the measured height
            // and is clipped by the text itself.
            height: fillerHeight(segment),
            child: widget.scrolling
                ? ReaderSelectableParagraph(
                    key: ValueKey((segment.start, segment.end)),
                    span: justifiedSpan(segment),
                    style: widget.style,
                    scaler: widget.scaler,
                    alignment: _alignment(segment.start),
                    onSelection: (range) {
                      if (range == null || range.isCollapsed) {
                        selectedRanges.remove(segment.start);
                      } else {
                        final length = _text(segment).length;
                        selectedRanges[segment.start] = TextSelection(
                          baseOffset:
                              segment.start + range.start.clamp(0, length),
                          extentOffset:
                              segment.start + range.end.clamp(0, length),
                        );
                      }
                      hasSelection = selectedRanges.isNotEmpty;
                    },
                  )
                : SelectableText.rich(
                    justifiedSpan(segment),
                    key: ValueKey((segment.start, segment.end)),
                    style: widget.style.copyWith(
                      inherit: false,
                      fontSize: widget.style.fontSize ?? 22,
                      textBaseline:
                          widget.style.textBaseline ?? TextBaseline.alphabetic,
                    ),
                    strutStyle: StrutStyle.fromTextStyle(widget.style),
                    textHeightBehavior: const TextHeightBehavior(),
                    textScaler: widget.scaler,
                    // The chapter flow owns scrolling. SelectableText must
                    // never create a nested scrollable viewport of its own.
                    scrollPhysics: const NeverScrollableScrollPhysics(),
                    textAlign: _alignment(segment.start),
                    onSelectionChanged: (s, cause) =>
                        hasSelection = !s.isCollapsed,
                    contextMenuBuilder: (context, state) {
                      // The justification filler is not book text.
                      final length = _text(segment).length;
                      final raw = state.textEditingValue.selection;
                      final selection = TextSelection(
                        baseOffset: raw.baseOffset.clamp(0, length),
                        extentOffset: raw.extentOffset.clamp(0, length),
                      );
                      return selectionToolbar(
                        context,
                        selection,
                        segment.start,
                        state.contextMenuAnchors,
                        state.hideToolbar,
                        [
                          for (final item in state.contextMenuButtonItems)
                            item.type == ContextMenuButtonType.copy &&
                                    !selection.isCollapsed
                                ? ContextMenuButtonItem(
                                    type: ContextMenuButtonType.copy,
                                    onPressed: () {
                                      Clipboard.setData(
                                        ClipboardData(
                                          text: widget.text.substring(
                                            segment.start + selection.start,
                                            segment.start + selection.end,
                                          ),
                                        ),
                                      );
                                      state.hideToolbar();
                                    },
                                  )
                                : item,
                        ],
                      );
                    },
                  ),
          ),
        ),
      );
      final block = _blockAt(segment.start);
      Widget styledText = text;
      if (const {'aside', 'pre'}.contains(block?.block)) {
        final foreground =
            widget.style.color ?? Theme.of(context).colorScheme.onSurface;
        final isCode = block?.block == 'pre';
        // Book typography: a sidebar is set off by a hairline rule, not by a
        // filled card; code keeps a faint plate so its spacing reads clearly.
        styledText = Container(
          margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 3),
          decoration: isCode
              ? BoxDecoration(
                  color: foreground.withValues(alpha: .05),
                  borderRadius: BorderRadius.circular(3),
                )
              : BoxDecoration(
                  border: Border(
                    left: BorderSide(
                      color: foreground.withValues(alpha: .28),
                      width: 1.5,
                    ),
                  ),
                ),
          child: text,
        );
      }
      final marker = block?.marker;
      if (marker == null || block?.start != segment.start) return styledText;
      return Stack(
        clipBehavior: Clip.none,
        children: [
          styledText,
          Positioned(
            left: widget.margin + _indent(segment.start) - 28,
            top: 5,
            child: Text(marker, style: widget.style, textScaler: widget.scaler),
          ),
        ],
      );
    }

    Widget page(int i) {
      final current = list[i];
      final segments = current.segments;
      if (segments == null) return pageContent(current);
      if (!widget.scrolling && segments.every(images.containsKey)) {
        // A page of illustrations only: keep them in the middle of the screen.
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [for (final segment in segments) pageContent(segment)],
          ),
        );
      }
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [for (final segment in segments) pageContent(segment)],
      );
    }

    Widget decoratedPage(int i) {
      if (widget.scrolling) {
        if (widget.compactFlow) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              page(i),
              if (i < chapterSeparators.length && chapterSeparators[i])
                Divider(
                  height: 1,
                  thickness: 1,
                  color: widget.style.color?.withValues(alpha: .36),
                ),
            ],
          );
        }
        return SizedBox(
          height: extent,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(
                child: GestureDetector(behavior: HitTestBehavior.opaque),
              ),
              Positioned.fill(
                child: ClipRect(
                  child: Align(
                    alignment: images.containsKey(list[i])
                        ? Alignment.center
                        : Alignment.topCenter,
                    child: page(i),
                  ),
                ),
              ),
              if (i < list.length - 1)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Divider(
                    height: 1,
                    thickness: 1,
                    color: widget.style.color?.withValues(alpha: .36),
                  ),
                ),
            ],
          ),
        );
      }
      return Stack(fit: StackFit.expand, children: [page(i)]);
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _keyStep(1),
        const SingleActivator(LogicalKeyboardKey.pageDown): () => _keyStep(1),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _keyStep(-1),
        const SingleActivator(LogicalKeyboardKey.pageUp): () => _keyStep(-1),
        const SingleActivator(LogicalKeyboardKey.space): () => _keyStep(1),
        const SingleActivator(LogicalKeyboardKey.space, shift: true): () =>
            _keyStep(-1),
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            _keyStep(1, line: true),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            _keyStep(-1, line: true),
        const SingleActivator(LogicalKeyboardKey.home): () =>
            _keyBoundary(false),
        const SingleActivator(LogicalKeyboardKey.end): () => _keyBoundary(true),
        // Volume buttons are intercepted natively (see ReaderWindow): the
        // key events never reach Flutter's focus tree reliably.
      },
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (event) {
          if (event.buttons != kPrimaryButton) return;
          tapPointer = event.pointer;
          down = event.position;
          downAt = DateTime.now();
          tapMoved = false;
          tapLinkHandled = false;
        },
        onPointerMove: (event) {
          if (tapPointer == event.pointer &&
              down != null &&
              (event.position - down!).distance > kTouchSlop) {
            tapMoved = true;
          }
        },
        onPointerCancel: (_) => tapPointer = null,
        onPointerUp: (event) {
          final image = tappedImage;
          tappedImage = null;
          if (_isReadingTap(event) && !tapLinkHandled) {
            final fraction = event.localPosition.dx / widget.width;
            final action = widget.preferences?.tapAt(fraction) ?? 'controls';
            // Side zones keep turning pages over a picture; the middle opens it.
            if (image != null &&
                widget.onImage != null &&
                !hasSelection &&
                (action == 'controls' || action == 'none')) {
              widget.onImage!(image);
            } else {
              _tapAt(fraction);
            }
          }
          tapPointer = null;
        },
        onPointerSignal: (event) {
          if (event is PointerScrollEvent &&
              widget.scrolling &&
              scroll?.hasClients == true) {
            final position = scroll!.position;
            if (event.scrollDelta.dy > 0 &&
                    position.pixels >= position.maxScrollExtent - 1 ||
                event.scrollDelta.dy < 0 && position.pixels <= 1) {
              _cross(event.scrollDelta.dy);
            }
          }
        },
        child: Focus(
          autofocus: ModalRoute.of(context)?.isCurrent ?? true,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(
                child: widget.scrolling
                    ? Actions(
                        actions: {
                          CopySelectionTextIntent:
                              CallbackAction<CopySelectionTextIntent>(
                                onInvoke: (_) {
                                  final selection = sourceSelection;
                                  if (!selection.isCollapsed) {
                                    Clipboard.setData(
                                      ClipboardData(
                                        text: widget.text.substring(
                                          selection.start,
                                          selection.end,
                                        ),
                                      ),
                                    );
                                    selectionArea.currentState?.selectableRegion
                                        .hideToolbar();
                                  }
                                  return null;
                                },
                              ),
                        },
                        child: SelectionArea(
                          key: selectionArea,
                          onSelectionChanged: (content) {
                            if (content == null) {
                              selectedRanges.clear();
                              hasSelection = false;
                            }
                          },
                          contextMenuBuilder: (context, state) {
                            final selection = sourceSelection;
                            final items = state.contextMenuButtonItems.map((
                              item,
                            ) {
                              if (item.type != ContextMenuButtonType.copy ||
                                  selection.isCollapsed) {
                                return item;
                              }
                              return ContextMenuButtonItem(
                                type: ContextMenuButtonType.copy,
                                onPressed: () {
                                  Clipboard.setData(
                                    ClipboardData(
                                      text: widget.text.substring(
                                        selection.start,
                                        selection.end,
                                      ),
                                    ),
                                  );
                                  state.hideToolbar();
                                },
                              );
                            }).toList();
                            return selectionToolbar(
                              context,
                              selection,
                              0,
                              state.contextMenuAnchors,
                              state.hideToolbar,
                              items,
                            );
                          },
                          child: NotificationListener<ScrollNotification>(
                            onNotification: (n) {
                              if (n.depth != 0) return false;
                              if (n is ScrollStartNotification &&
                                      n.dragDetails != null ||
                                  n is UserScrollNotification &&
                                      n.direction != ScrollDirection.idle) {
                                interacted = true;
                              }
                              if (n is ScrollUpdateNotification) _scrolled();
                              if (n is ScrollEndNotification) {
                                _updateScrolledPosition();
                              }
                              if (n is OverscrollNotification) {
                                _cross(n.overscroll);
                              }
                              return false;
                            },
                            child: ScrollConfiguration(
                              behavior: ScrollConfiguration.of(context)
                                  .copyWith(scrollbars: false),
                              child: widget.showScrollbar
                                  ? Scrollbar(
                                      controller: scroll,
                                      thumbVisibility: true,
                                      child: _scrollingList(
                                        list,
                                        decoratedPage,
                                      ),
                                    )
                                  : _scrollingList(list, decoratedPage),
                            ),
                          ),
                        ),
                      )
                    : NotificationListener<ScrollNotification>(
                        onNotification: (n) {
                          if (n.depth != 0) return false;
                          if (n is ScrollStartNotification &&
                              n.dragDetails != null) {
                            interacted = true;
                          }
                          if (n is OverscrollNotification) _cross(n.overscroll);
                          return false;
                        },
                        child: PageView.builder(
                          physics: const AlwaysScrollableScrollPhysics(
                            parent: ClampingScrollPhysics(),
                          ),
                          controller: pager,
                          itemCount: list.length,
                          onPageChanged: (i) {
                            setState(() => index = i);
                            _reportPage();
                            if (!layoutComplete && list.length - i <= 8) {
                              _requestMorePages();
                            }
                            if (interacted) widget.onPosition(list[i].start);
                          },
                          itemBuilder: (_, i) => decoratedPage(i),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _cross(double overscroll) {
    if (crossingChapter || hasSelection || overscroll.abs() < 2) return;
    final delta = overscroll > 0 ? 1 : -1;
    if (delta > 0 && !layoutComplete) {
      _requestMorePages();
      return;
    }
    if (delta < 0 && layoutStart > 0) {
      crossingChapter = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _earlier();
      });
      return;
    }
    if (delta > 0 && widget.lastChapter) {
      // A swipe past the last page ends the book, like a tap there.
      passedEnd = true;
      widget.onPosition(widget.text.length);
      return;
    }
    if (delta < 0 && widget.firstChapter) return;
    crossingChapter = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onChapter(delta);
    });
  }
}
