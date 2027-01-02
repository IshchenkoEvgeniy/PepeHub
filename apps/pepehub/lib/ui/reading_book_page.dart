import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../data/repository.dart';
import '../library/shelf_status.dart';
import '../media/asset_store.dart';
import '../reader/reading_activity.dart';
import '../reader/reading_library.dart';
import '../reader/reading_notes_page.dart';
import '../reader/reading_plan.dart';
import 'audio_statistics_page.dart' show statTime;
import 'leave_guard.dart';
import 'pepe_widgets.dart';
import 'reading_plan_page.dart';
import 'reading_statistics_page.dart';
import 'shelf_book_details.dart';
import 'shelf_components.dart';
import '../diagnostics/error_log.dart';
import '../diagnostics/user_message.dart';

/// Statuses of a text book, in the words of its card and of the shelf menu.
const readingStatusNames = {
  'planned': 'В планах',
  'active': 'Читаю',
  'paused': 'Отложена',
  'abandoned': 'Брошена',
  'finished': 'Завершена',
};

/// Everything about one text book: where the reader is, statistics, notes and
/// details. The shelf hands over what needs its files and lists.
class ReadingBookPage extends StatefulWidget {
  final Repository repository;
  final LibraryRecord book;
  final LocalAsset? asset;
  final AssetStore? assets;

  /// Opens the text, at [ReadingNote] when given. Null without a file.
  final Future<void> Function(ReadingNote? note)? onRead;

  /// Shelf actions this book supports now: id → label.
  final Map<String, String> Function()? actions;

  /// Runs an action; false when the book has left the shelf.
  final Future<bool> Function(String id)? onAction;
  const ReadingBookPage({
    super.key,
    required this.repository,
    required this.book,
    this.asset,
    this.assets,
    this.onRead,
    this.actions,
    this.onAction,
  });
  @override
  State<ReadingBookPage> createState() => _ReadingBookPageState();
}

enum _BookTab {
  overview('Обзор'),
  statistics('Статистика'),
  notes('Заметки'),
  details('О книге');

  final String label;
  const _BookTab(this.label);
}

class _ReadingBookPageState extends State<ReadingBookPage> {
  late final library = ReadingLibrary(widget.repository);
  final title = TextEditingController(),
      authors = TextEditingController(),
      series = TextEditingController(),
      number = TextEditingController(),
      description = TextEditingController();
  String? cover, started, finished, error;
  String status = 'planned';
  Uint8List? pickedCover;

  /// What the card showed when opened, and the fields already set by hand.
  Map<String, String> _shown = const {};

  /// A newer load or a status change makes an unfinished load outdated.
  int _request = 0;
  String? _shownCover;
  bool loading = true, saving = false;
  bool startEdited = false, endEdited = false;
  _BookTab tab = _BookTab.overview;
  bool editing = false, favorite = false;
  double fraction = 0;
  String? _remaining;
  List<ReadingNote> notes = const [];
  List<({DateTime start, int ms})> _recent = const [];
  ReadingPlanData? plan;
  ReadingForecast? _forecast;
  ReadingTotals _totals = ReadingTotals();
  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final c in [title, authors, series, number, description]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    final request = ++_request;
    try {
      final book =
          await widget.repository.record(widget.book.id) ?? widget.book;
      final info = await library.bookInfo(book, widget.asset?.hash);
      final prefs = await library.value('reading-book:${widget.book.id}');
      final overrides = prefs['overrides'] as Map? ?? {};
      ReadingPlanData? planData;
      try {
        planData = await ReadingPlans(widget.repository).load(widget.book.id);
      } catch (_) {
        planData = null;
      }
      final analysis = planData == null
          ? null
          : await analyzeReadingPlan(planData, widget.book.id, DateTime.now());
      final hash = widget.asset?.hash;
      final read = hash == null
          ? 0.0
          : readingFraction(info, await library.value('reader:$hash'));
      final bookNotes = await library.notes(bookIds: {widget.book.id});
      final remaining = await _remainingLabel(info, read);
      final manual = overrides['status'] as String?;
      if (!mounted || request != _request) return;
      setState(() {
        _forecast = analysis?.forecast;
        _totals = analysis?.totals ?? ReadingTotals();
        _recent = analysis?.recent ?? const [];
        plan = planData;
        fraction = read;
        _remaining = remaining;
        notes = bookNotes;
        favorite = prefs['favorite'] == true;
        loading = false;
        status = textShelfStatus(
          manual: manual,
          stored: book.payload?['status'] as String? ?? 'planned',
          fraction: read,
        );
        if (!editing || !startEdited) started = info['startedAt'] as String?;
        if (!editing || !endEdited) finished = info['finishedAt'] as String?;
        // Text being typed is never replaced by a refresh.
        if (editing) return;
        title.text = info['title'] as String? ?? widget.book.title;
        authors.text = (info['authors'] as List? ?? []).join('; ');
        series.text = info['series'] as String? ?? '';
        number.text = '${info['seriesNumber'] ?? ''}';
        description.text = info['description'] as String? ?? '';
        cover = _shownCover = info['cover'] as String?;
        _shown = {
          'title': title.text,
          'authors': authors.text,
          'series': series.text,
          'seriesNumber': number.text,
          'description': description.text,
        };
        startEdited = endEdited = false;
        pickedCover = null;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          error = describeError(e);
          loading = false;
        });
      }
    }
  }

  /// The same estimate as on the shelf: this book's speed, or the usual one.
  Future<String?> _remainingLabel(
    Map<String, dynamic> info,
    double read,
  ) async {
    final samples = await library.speedSamples();
    final own = samples[widget.book.id];
    var ms = 0, chars = 0;
    for (final sample in samples.values) {
      ms += sample.ms;
      chars += sample.chars;
    }
    return textRemainingLabel(
      length: (info['length'] as num?)?.toInt() ?? 0,
      fraction: read,
      rate:
          (own == null ? null : readingRate(own.ms, own.chars)) ??
          readingRate(ms, chars),
    );
  }

  Future<void> _guard(Future<void> Function() work) async {
    try {
      await work();
    } catch (e) {
      if (mounted) setState(() => error = describeError(e));
    }
  }

  Future<void> _read([ReadingNote? note]) async {
    await widget.onRead!(note);
    if (mounted) await _load();
  }

  Future<void> _setStatus(String value) => _guard(() async {
    if (value == status) return;
    final book = await widget.repository.record(widget.book.id);
    if (book?.payload == null) return;
    await setShelfStatus(widget.repository, book!, value);
    if (!mounted) return;
    setState(() {
      error = null;
      status = value;
    });
    await _load();
  });

  Future<void> _toggleFavorite() => _guard(() async {
    await library.update('reading-book:${widget.book.id}', {
      'favorite': !favorite,
    });
    if (mounted) setState(() => favorite = !favorite);
  });

  Future<void> _action(String id) async {
    final stays = await widget.onAction!(id);
    if (!mounted) return;
    if (!stays) {
      // The book left the shelf: its card has nothing to show.
      Navigator.pop(context);
      return;
    }
    await _load();
  }

  Future<void> _cover() async {
    try {
      final file = await openFile(
        acceptedTypeGroups: [
          const XTypeGroup(
            label: 'Обложка',
            extensions: ['jpg', 'jpeg', 'png', 'webp'],
            mimeTypes: ['image/jpeg', 'image/png', 'image/webp'],
          ),
        ],
      );
      if (file == null) return;
      if (await file.length() > 8 * 1024 * 1024) {
        throw const FormatException('Изображение больше 8 МиБ');
      }
      final codec = await ui.instantiateImageCodec(
        await file.readAsBytes(),
        targetWidth: 600,
      );
      try {
        final frame = await codec.getNextFrame();
        try {
          final data = await frame.image.toByteData(
            format: ui.ImageByteFormat.png,
          );
          if (mounted) setState(() => pickedCover = data!.buffer.asUint8List());
        } finally {
          frame.image.dispose();
        }
      } finally {
        codec.dispose();
      }
    } catch (e) {
      if (mounted) {
        setState(() => error = 'Обложка не выбрана: ${describeError(e)}');
      }
    }
  }

  Future<void> _date(bool first) async {
    final previous = DateTime.tryParse((first ? started : finished) ?? '')
        ?.toLocal();
    final date = await showDatePicker(
      context: context,
      initialDate: previous ?? DateTime.now(),
      firstDate: DateTime(1900),
      lastDate: DateTime(2100),
    );
    if (date != null && mounted) {
      setState(() {
        if (first) {
          startEdited = true;
          started = date.toIso8601String();
        } else {
          endEdited = true;
          finished = date.toIso8601String();
        }
      });
    }
  }

  Future<void> _save() async {
    if (saving) return;
    setState(() {
      saving = true;
      error = null;
    });
    try {
      if (pickedCover != null && widget.assets != null) {
        final directory = Directory(
          p.join(widget.assets!.directory.path, 'reading-covers'),
        );
        await directory.create(recursive: true);
        final file = File(
          p.join(directory.path, 'manual-${sha256.convert(pickedCover!)}.png'),
        );
        await file.writeAsBytes(pickedCover!, flush: true);
        cover = file.path;
      }
      bool edited(String key, TextEditingController field) =>
          field.text != _shown[key];
      final changes = {
        // Only what was changed: the rest keeps following the file.
        if (edited('title', title)) 'title': title.text,
        if (edited('authors', authors))
          'authors': authors.text
              .split(';')
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty)
              .toList(),
        if (edited('series', series)) 'series': series.text.trim(),
        if (edited('seriesNumber', number)) 'seriesNumber': number.text.trim(),
        if (edited('description', description))
          'description': description.text.trim(),
        if (cover != _shownCover) 'cover': cover,
        if (startEdited) 'startedAt': started,
        if (endEdited) 'finishedAt': finished,
      };
      final repo = widget.repository;
      await repo.db.transaction(() async {
        // Reading may have changed the marks while the form was open.
        final saved = await library.value('reading-book:${widget.book.id}');
        await library.saveDetails(widget.book.id, {
          ...Map<String, dynamic>.from(saved['overrides'] as Map? ?? {}),
          ...changes,
        });
      });
      if (!mounted) return;
      setState(() => editing = false);
      await _load();
    } catch (e) {
      if (mounted) {
        setState(() {
          error = describeError(e);
        });
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  String _label(String? value) {
    final d = DateTime.tryParse(value ?? '')?.toLocal();
    return d == null
        ? 'Не указано'
        : '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year}';
  }

  Future<void> _openPlan() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => ReadingPlanPage(
          repository: widget.repository,
          bookId: widget.book.id,
        ),
      ),
    );
    if (!mounted) return;
    try {
      final data = await ReadingPlans(widget.repository).load(widget.book.id);
      final analysis = await analyzeReadingPlan(
        data,
        widget.book.id,
        DateTime.now(),
      );
      if (mounted) {
        setState(() {
          plan = data;
          _forecast = analysis.forecast;
          _totals = analysis.totals;
          _recent = analysis.recent;
        });
      }
    } catch (error, stack) {
      // The plan forecast is optional on the book page.
      ErrorLog.record(error, stack, context: 'reading plan forecast');
    }
  }

  Future<void> _openStatistics() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => ReadingStatisticsPage(
          repository: widget.repository,
          bookId: widget.book.id,
        ),
      ),
    );
    if (mounted) await _load();
  }

  Widget _coverImage(ShelfPalette palette, double width) {
    final placeholder = Container(
      color: palette.raised,
      alignment: Alignment.center,
      child: Icon(Icons.menu_book, size: width / 3, color: palette.muted),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: SizedBox(
        width: width,
        height: width * 1.45,
        child: pickedCover != null
            ? Image.memory(pickedCover!, fit: BoxFit.cover)
            : cover != null
            ? Image.file(
                File(cover!),
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => placeholder,
              )
            : placeholder,
      ),
    );
  }

  Widget _coverButtons() => Wrap(
    spacing: 4,
    children: [
      TextButton(
        onPressed: widget.assets == null ? null : _cover,
        child: const Text('Выбрать обложку'),
      ),
      TextButton(
        onPressed: () {
          setState(() {
            cover = null;
            pickedCover = null;
          });
        },
        child: const Text('Убрать обложку'),
      ),
    ],
  );

  Widget _status(ShelfPalette palette) => PopupMenuButton<String>(
    key: const ValueKey('book-status'),
    tooltip: 'Изменить статус',
    onSelected: _setStatus,
    itemBuilder: (_) => [
      for (final MapEntry(:key, :value) in readingStatusNames.entries)
        CheckedPopupMenuItem(
          value: key,
          checked: key == status,
          child: Text(value),
        ),
    ],
    child: Container(
      padding: const EdgeInsets.fromLTRB(14, 9, 8, 9),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: palette.strongLine),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              readingStatusNames[status] ?? status,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          const Icon(Icons.arrow_drop_down, size: 20),
        ],
      ),
    ),
  );

  bool get _edited =>
      editing &&
      (title.text != _shown['title'] ||
          authors.text != _shown['authors'] ||
          series.text != _shown['series'] ||
          number.text != _shown['seriesNumber'] ||
          description.text != _shown['description'] ||
          cover != _shownCover ||
          pickedCover != null ||
          startEdited ||
          endEdited);

  /// «Продолжить» with the place in the book, the main thing on the card.
  Widget _readButton() {
    final percent = (fraction * 100).round();
    return FilledButton.icon(
      key: const ValueKey('book-read'),
      onPressed: widget.onRead == null ? null : _read,
      icon: const Icon(Icons.menu_book, size: 20),
      label: Text(
        widget.onRead == null
            ? 'Файл недоступен'
            : fraction >= 1
            ? 'Открыть'
            : fraction > 0
            ? 'Продолжить · $percent%'
            : 'Читать',
      ),
    );
  }

  Widget _planPanel(
    ShelfPalette palette,
    ReadingPlanData data,
    ReadingForecast forecast,
  ) {
    final saved = data.saved;
    String date(DateTime d) =>
        '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year}';
    return PepePanel(
      title: 'План чтения',
      trailing: TextButton(
        onPressed: _openPlan,
        child: Text(saved == null ? 'Составить' : 'Изменить'),
      ),
      child: saved == null
          ? Text(
              'Плана пока нет. Задайте минуты в день и срок — приложение посчитает, когда вы закончите.',
              style: TextStyle(fontSize: 13, height: 1.4, color: palette.muted),
            )
          : Row(
              children: [
                PepeRing(
                  value: forecast.todayMs / (saved.dailyMinutes * 60000),
                  center: '${forecast.todayMs ~/ 60000}',
                  below: 'из ${saved.dailyMinutes} мин',
                  size: 96,
                ),
                const SizedBox(width: 18),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        forecast.complete
                            ? 'Цель по объёму достигнута'
                            : forecast.remainingMinutes == null
                            ? 'Мало данных для прогноза'
                            : 'Осталось ≈ ${statTime(forecast.remainingMinutes! * 60000)}',
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        [
                          saved.targetPercent == 100
                              ? 'цель — вся книга'
                              : 'цель — первые ${saved.targetPercent}%',
                          if (saved.deadline != null)
                            'срок ${date(saved.deadline!)}',
                          if (forecast.expectedDate != null &&
                              !forecast.complete)
                            'закончите ${date(forecast.expectedDate!)}',
                        ].join(' · '),
                        style: TextStyle(fontSize: 12.5, color: palette.muted),
                      ),
                      if (forecast.overdue)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            'Срок прошёл',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
    );
  }

  Widget _details(ShelfPalette palette, bool wide) {
    Widget field(TextEditingController controller, String label) => TextField(
      controller: controller,
      maxLength: controller == description ? 10000 : 500,
      maxLines: controller == description ? 5 : 1,
      decoration: InputDecoration(labelText: label),
    );
    Widget pair(Widget a, Widget b) => wide
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: a),
              const SizedBox(width: 16),
              Expanded(child: b),
            ],
          )
        : Column(children: [a, const SizedBox(height: 6), b]);
    Widget dateTile(bool first) => Material(
      color: palette.raised,
      borderRadius: BorderRadius.circular(14),
      child: ListTile(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        title: Text(first ? 'Начало чтения' : 'Завершение чтения'),
        subtitle: Text(_label(first ? started : finished)),
        onTap: () => _date(first),
        trailing: IconButton(
          tooltip: 'Очистить дату',
          icon: const Icon(Icons.clear),
          onPressed: () => setState(() {
            if (first) {
              started = null;
              startEdited = true;
            } else {
              finished = null;
              endEdited = true;
            }
          }),
        ),
      ),
    );
    return PepePanel(
      title: 'Сведения',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          pair(field(title, 'Название'), field(authors, 'Авторы через ;')),
          const SizedBox(height: 6),
          pair(field(series, 'Серия'), field(number, 'Номер в серии')),
          const SizedBox(height: 6),
          field(description, 'Описание'),
          const SizedBox(height: 10),
          pair(dateTile(true), dateTile(false)),
          const SizedBox(height: 12),
          Text(
            'Ручные сведения сохраняются при повторном сканировании файла.',
            style: TextStyle(fontSize: 12, color: palette.muted),
          ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            children: [
              FilledButton(
                onPressed: _save,
                child: Text(saving ? 'Сохранение…' : 'Сохранить'),
              ),
              TextButton(
                onPressed: () {
                  setState(() {
                    editing = false;
                    error = null;
                  });
                  _load();
                },
                child: const Text('Отмена'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _about(ShelfPalette palette) {
    Widget row(String label, String value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 120,
            child: Text(
              label,
              style: TextStyle(fontSize: 13, color: palette.muted),
            ),
          ),
          Expanded(child: Text(value)),
        ],
      ),
    );
    final actions = widget.actions?.call() ?? const <String, String>{};
    const fileActions = {
      'source': Icons.folder_outlined,
      'reveal-book': Icons.folder_open,
      'share': Icons.share_outlined,
      'metadata': Icons.refresh,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PepePanel(
          title: 'Сведения',
          trailing: TextButton(
            onPressed: () => setState(() => editing = true),
            child: const Text('Изменить'),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              row('Название', title.text.trim()),
              if (authors.text.trim().isNotEmpty)
                row('Авторы', authors.text.trim()),
              if (series.text.trim().isNotEmpty)
                row(
                  'Серия',
                  number.text.trim().isEmpty
                      ? series.text.trim()
                      : '${series.text.trim()} · №${number.text.trim()}',
                ),
              row('Начало', _label(started)),
              row('Завершение', _label(finished)),
            ],
          ),
        ),
        if (fileActions.keys.any(actions.containsKey)) ...[
          const SizedBox(height: 18),
          PepePanel(
            title: 'Файл',
            child: Column(
              children: [
                for (final MapEntry(:key, :value) in fileActions.entries)
                  if (actions[key] case final label?)
                    ListTile(
                      key: ValueKey('book-action:$key'),
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(value),
                      title: Text(label),
                      onTap: () => _action(key),
                    ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _notes(ShelfPalette palette) => PepePanel(
    title: 'Заметки и цитаты',
    trailing: notes.isEmpty
        ? null
        : TextButton(
            onPressed: () async {
              await Navigator.push<void>(
                context,
                MaterialPageRoute(
                  builder: (_) => ReadingNotesPage(
                    repository: widget.repository,
                    bookIds: {widget.book.id},
                    onOpen: widget.onRead,
                  ),
                ),
              );
              if (mounted) await _load();
            },
            child: const Text('Поиск и правка'),
          ),
    child: notes.isEmpty
        ? Text(
            'Пока пусто. Выделите текст в книге, чтобы сохранить цитату или заметку.',
            style: TextStyle(fontSize: 13, height: 1.4, color: palette.muted),
          )
        : Column(
            children: [
              for (final note in notes.take(20))
                ListTile(
                  key: ValueKey('book-note:${note.id}'),
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    Icons.format_quote,
                    color: noteColors[note.color],
                  ),
                  title: Text(
                    note.quote,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    [
                      if (note.comment.isNotEmpty) note.comment,
                      if (note.chapterTitle.isNotEmpty) note.chapterTitle,
                    ].join('\n'),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: widget.onRead == null ? null : () => _read(note),
                ),
              if (notes.length > 20)
                Text(
                  'Показаны 20 из ${notes.length}',
                  style: TextStyle(fontSize: 12, color: palette.muted),
                ),
            ],
          ),
  );

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final wide = pepeWide(context);
    final data = plan;
    final forecast = _forecast, totals = _totals;
    final now = DateTime.now();
    final fortnight = [
      for (var i = 13; i >= 0; i--) DateTime(now.year, now.month, now.day - i),
    ];
    // The heading shows what is saved, not what is being typed.
    String saved(String key) => (_shown[key] ?? '').trim();
    final authorLine = [
      if (saved('authors').isNotEmpty) saved('authors'),
      if (saved('series').isNotEmpty)
        saved('seriesNumber').isEmpty
            ? saved('series')
            : '${saved('series')} · №${saved('seriesNumber')}',
    ].join(' · ');
    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // On a phone the page heading breaks long words: the title is here.
        if (!wide && saved('title').isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(
              saved('title'),
              key: const ValueKey('book-title'),
              style: AppFonts.book(
                palette.text,
                size: 19,
              ).copyWith(height: 1.25, fontWeight: FontWeight.w600),
            ),
          ),
        if (authorLine.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              authorLine,
              style: AppFonts.book(palette.muted, size: wide ? 20 : 16),
            ),
          ),
        _status(palette),
        if (_remaining != null && status != 'finished')
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              _remaining!,
              key: const ValueKey('book-remaining'),
              style: TextStyle(fontSize: 13, color: palette.muted),
            ),
          ),
        if (wide)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: _readButton(),
          ),
      ],
    );
    final description = this.description.text.trim();
    final overview = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PepeFigureStrip([
          // The reading button shows it otherwise.
          if (widget.onRead == null)
            ('${(fraction * 100).round()}%', 'Прочитано'),
          (pepeTime(totals.milliseconds), 'Всего за книгу'),
          ('${totals.sessions}', 'Сессий'),
        ]),
        if (description.isNotEmpty) ...[
          const SizedBox(height: 18),
          Text(
            description,
            maxLines: 8,
            overflow: TextOverflow.ellipsis,
            style: AppFonts.book(palette.text, size: 16).copyWith(height: 1.55),
          ),
        ],
        if (data != null && forecast != null) ...[
          const SizedBox(height: 18),
          _planPanel(palette, data, forecast),
        ],
      ],
    );
    final statistics = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PepePanel(
          title: 'Две недели',
          trailing: TextButton(
            onPressed: _openStatistics,
            child: const Text('Подробно'),
          ),
          child: PepeBars(
            height: 110,
            values: [
              for (final d in fortnight) totals.days[readingDay(d)] ?? 0,
            ],
            tooltips: [
              for (final d in fortnight)
                '${pepeDate(d)} · ${pepeTime(totals.days[readingDay(d)] ?? 0)}',
            ],
            goalMinutes: data?.saved?.dailyMinutes ?? 0,
            startLabel: pepeDate(fortnight.first),
            endLabel: 'сегодня',
          ),
        ),
        const SizedBox(height: 18),
        PepePanel(
          title: 'Последние сессии',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final session in _recent)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${pepeDate(session.start)}, ${pepeClock(session.start)}',
                        ),
                      ),
                      Text(pepeTime(session.ms)),
                    ],
                  ),
                ),
              Text(
                _recent.isEmpty
                    ? 'Сессий пока нет. Чтение короче минуты сессией не считается.'
                    : 'Чтение короче минуты сессией не считается, но входит в общее время.',
                style: TextStyle(fontSize: 12, color: palette.muted),
              ),
            ],
          ),
        ),
      ],
    );
    final main = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (wide) ...[heading, const SizedBox(height: 22)],
        if (error != null && !editing)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        PepeChoices<_BookTab>(
          keyPrefix: 'book-tab',
          singleRow: true,
          options: [
            for (final value in _BookTab.values)
              (
                value,
                value == _BookTab.notes && notes.isNotEmpty
                    ? '${value.label} · ${notes.length}'
                    : value.label,
              ),
          ],
          selected: tab,
          onSelect: (value) => setState(() => tab = value),
        ),
        const SizedBox(height: 18),
        switch (tab) {
          _BookTab.overview => overview,
          _BookTab.statistics => statistics,
          _BookTab.notes => _notes(palette),
          _BookTab.details =>
            editing
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [_coverButtons(), _details(palette, wide)],
                  )
                : _about(palette),
        },
      ],
    );
    final content = wide
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _coverImage(palette, 240),
              const SizedBox(width: 32),
              Expanded(child: main),
            ],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _coverImage(palette, 112),
                  const SizedBox(width: 16),
                  Expanded(child: heading),
                ],
              ),
              const SizedBox(height: 16),
              _readButton(),
              const SizedBox(height: 18),
              main,
            ],
          );
    final actions = widget.actions?.call() ?? const <String, String>{};
    const more = [
      'obsidian',
      'collections',
      'session',
      'restore-deleted',
      'delete-library-card',
      'hide-book',
      'delete-book',
    ];
    final page = PepeSubpage(
      title: loading || saved('title').isEmpty
          ? 'Карточка книги'
          : wide
          ? saved('title')
          : 'Книга',
      back: 'Книги',
      section: PepeSection.books,
      actions: [
        IconButton(
          tooltip: favorite ? 'Убрать из избранного' : 'В избранное',
          icon: Icon(favorite ? Icons.star : Icons.star_outline),
          onPressed: loading ? null : _toggleFavorite,
        ),
        if (more.any(actions.containsKey))
          PopupMenuButton<String>(
            tooltip: 'Ещё',
            onSelected: _action,
            itemBuilder: (_) => [
              for (final id in more)
                if (actions[id] case final label?)
                  PopupMenuItem(value: id, child: Text(label)),
            ],
          ),
      ],
      children: loading
          ? const [
              Padding(
                padding: EdgeInsets.all(40),
                child: Center(child: CircularProgressIndicator()),
              ),
            ]
          : [AbsorbPointer(absorbing: saving, child: content)],
    );
    return editing ? LeaveGuard(changed: () => _edited, child: page) : page;
  }
}
