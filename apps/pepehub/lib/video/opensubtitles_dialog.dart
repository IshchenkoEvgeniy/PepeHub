import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import '../data/repository.dart';
import '../diagnostics/user_message.dart';
import '../ui/shelf_components.dart';
import 'models.dart';
import 'opensubtitles.dart';
import 'video_subtitle_import.dart';

/// Searches OpenSubtitles for [lesson] and downloads the chosen file.
/// Null when closed without one.
Future<VideoSubtitleFile?> showOpenSubtitlesSearch(
  BuildContext context, {
  required VideoLesson lesson,
  required Repository repository,
  OpenSubtitlesClient Function(String key)? client,
}) => showDialog<VideoSubtitleFile>(
  context: context,
  builder: (_) => OpenSubtitlesDialog(
    lesson: lesson,
    repository: repository,
    client: client,
  ),
);

class OpenSubtitlesDialog extends StatefulWidget {
  final VideoLesson lesson;
  final Repository repository;
  final OpenSubtitlesClient Function(String key)? client;
  const OpenSubtitlesDialog({
    super.key,
    required this.lesson,
    required this.repository,
    this.client,
  });

  @override
  State<OpenSubtitlesDialog> createState() => _OpenSubtitlesDialogState();
}

/// The name the subtitles of [lesson] are looked up by.
String openSubtitlesFileName(VideoLesson lesson) {
  final source = lesson.source;
  String name;
  if (RegExp(
    r'^(https?|content|file):',
    caseSensitive: false,
  ).hasMatch(source)) {
    // A document ID keeps its folders inside one encoded segment, decoded
    // here already.
    final last = Uri.tryParse(source)?.pathSegments.lastOrNull ?? '';
    name = last.split('/').last.split(':').last;
  } else {
    name = p.basename(source);
  }
  // A file name tells season and episode better than a lesson title.
  return name.contains('.') ? name : lesson.title;
}

class _OpenSubtitlesDialogState extends State<OpenSubtitlesDialog> {
  late final OpenSubtitlesQuery guess = OpenSubtitlesQuery.guess(
    openSubtitlesFileName(widget.lesson),
  );
  late final query = TextEditingController(text: guess.text);
  late final season = TextEditingController(
    text: guess.season?.toString() ?? '',
  );
  late final episode = TextEditingController(
    text: guess.episode?.toString() ?? '',
  );
  Set<String> languages = {'ru', 'en'};
  String key = '';
  List<OpenSubtitlesHit>? hits;
  bool busy = false, ready = false;
  int? downloading;
  String? error, hash;

  @override
  void initState() {
    super.initState();
    _restore();
  }

  Future<void> _restore() async {
    final saved = await widget.repository.meta(openSubtitlesKeyKey);
    final langs = await widget.repository.meta(openSubtitlesLanguagesKey);
    final fileHash = await openSubtitlesHash(widget.lesson);
    if (!mounted) return;
    setState(() {
      key = saved ?? '';
      if (langs != null && langs.trim().isNotEmpty) {
        languages = {
          for (final code in langs.split(','))
            if (code.trim().isNotEmpty) code.trim(),
        };
      }
      hash = fileHash;
      ready = true;
    });
    if (key.isNotEmpty) await _search();
  }

  @override
  void dispose() {
    query.dispose();
    season.dispose();
    episode.dispose();
    super.dispose();
  }

  OpenSubtitlesClient _client() =>
      widget.client?.call(key) ??
      OpenSubtitlesClient(openSubtitlesHttpClient(), key);

  Future<void> _search() async {
    if (key.trim().isEmpty) {
      await _editKey();
      if (key.trim().isEmpty) return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    final client = _client();
    try {
      await widget.repository.setMeta(
        openSubtitlesLanguagesKey,
        languages.join(','),
      );
      final found = await client.search(
        OpenSubtitlesQuery(
          query.text,
          season: int.tryParse(season.text.trim()),
          episode: int.tryParse(episode.text.trim()),
        ),
        languages: languages.toList(),
        hash: hash,
      );
      if (mounted) setState(() => hits = found);
    } catch (e) {
      if (mounted) setState(() => error = describeError(e));
    } finally {
      if (widget.client == null) client.client.close();
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _download(OpenSubtitlesHit hit) async {
    setState(() {
      downloading = hit.fileId;
      error = null;
    });
    final client = _client();
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final (file, remaining) = await client.download(hit);
      if (!mounted) return;
      if (remaining != null) {
        messenger?.showSnackBar(
          SnackBar(
            content: Text(
              'OpenSubtitles: осталось скачиваний сегодня — $remaining',
            ),
          ),
        );
      }
      Navigator.pop(context, file);
    } catch (e) {
      if (mounted) setState(() => error = describeError(e));
    } finally {
      if (widget.client == null) client.client.close();
      if (mounted) setState(() => downloading = null);
    }
  }

  Future<void> _editKey() async {
    final next = await showDialog<String>(
      context: context,
      builder: (_) => _KeyDialog(initial: key),
    );
    if (next == null || !mounted) return;
    await widget.repository.setMeta(openSubtitlesKeyKey, next);
    if (mounted) setState(() => key = next);
  }

  /// Release names are one long word of dots: let them wrap at the dots.
  static String _breakable(String text) =>
      text.replaceAllMapped(RegExp(r'[._\-]'), (m) => '${m[0]}​');

  static String _details(OpenSubtitlesHit hit) {
    String two(int n) => n.toString().padLeft(2, '0');
    return [
      if (hit.hashMatch) '✓ подходит к этому файлу',
      if (hit.season != null && hit.episode != null)
        'S${two(hit.season!)}E${two(hit.episode!)}',
      if (hit.title.isNotEmpty) hit.title,
      if (hit.year != null && hit.episode == null) '${hit.year}',
      if (hit.downloads > 0) '↓ ${hit.downloads}',
      if (hit.hearingImpaired) 'для слабослышащих',
      if (hit.machineTranslated) 'машинный перевод',
    ].join(' · ');
  }

  Widget _hit(BuildContext context, OpenSubtitlesHit hit) {
    final palette = ShelfPalette.of(context);
    final details = _details(hit);
    final idle = downloading == null;
    return InkWell(
      key: ValueKey('opensubtitles-hit:${hit.fileId}'),
      borderRadius: BorderRadius.circular(10),
      onTap: idle ? () => _download(hit) : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 34,
              padding: const EdgeInsets.symmetric(vertical: 4),
              margin: const EdgeInsets.only(top: 1),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: palette.raised,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                hit.language.toUpperCase(),
                maxLines: 1,
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _breakable(
                      hit.release.isNotEmpty ? hit.release : hit.fileName,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      height: 1.25,
                    ),
                  ),
                  if (details.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(
                      details,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: hit.hashMatch ? palette.accent : palette.muted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            SizedBox.square(
              dimension: 24,
              child: downloading == hit.fileId
                  ? const Padding(
                      padding: EdgeInsets.all(2),
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(
                      Icons.download,
                      color: idle ? palette.text : palette.muted,
                    ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final size = MediaQuery.sizeOf(context);
    final narrow = size.width < 600;
    final found = hits;
    final status = [
      hash == null
          ? 'OpenSubtitles · поиск по названию'
          : 'OpenSubtitles · поиск по названию и по самому файлу',
      if (found != null && found.isNotEmpty) 'найдено: ${found.length}',
    ].join(' · ');
    Widget number(TextEditingController controller, String label) => SizedBox(
      width: 84,
      child: TextField(
        controller: controller,
        keyboardType: TextInputType.number,
        textInputAction: TextInputAction.search,
        onSubmitted: (_) => busy ? null : _search(),
        decoration: InputDecoration(labelText: label, isDense: true),
      ),
    );
    return Dialog(
      key: const ValueKey('opensubtitles-dialog'),
      insetPadding: EdgeInsets.symmetric(
        horizontal: narrow ? 12 : 40,
        vertical: narrow ? 16 : 24,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 600,
          maxHeight: (size.height - 32).clamp(320.0, 680.0),
        ),
        child: Padding(
          padding: EdgeInsets.fromLTRB(narrow ? 16 : 24, 8, 8, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Поиск субтитров',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('opensubtitles-edit-key'),
                    tooltip: 'Ключ API',
                    onPressed: busy ? null : _editKey,
                    icon: Icon(
                      key.isEmpty ? Icons.key_off_outlined : Icons.key,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Закрыть',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              if (!ready)
                const Padding(
                  padding: EdgeInsets.all(32),
                  child: Center(child: CircularProgressIndicator()),
                )
              else
                Flexible(
                  child: Padding(
                    padding: EdgeInsets.only(right: narrow ? 8 : 16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const SizedBox(height: 4),
                        TextField(
                          key: const ValueKey('opensubtitles-query'),
                          controller: query,
                          textInputAction: TextInputAction.search,
                          onSubmitted: (_) => busy ? null : _search(),
                          decoration: const InputDecoration(
                            labelText: 'Название',
                            prefixIcon: Icon(Icons.search),
                            isDense: true,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            number(season, 'Сезон'),
                            const SizedBox(width: 8),
                            number(episode, 'Серия'),
                            const SizedBox(width: 12),
                            Expanded(
                              child: FilledButton.icon(
                                key: const ValueKey('opensubtitles-search'),
                                onPressed: busy ? null : _search,
                                icon: const Icon(Icons.search),
                                label: const Text('Найти'),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              for (final entry
                                  in openSubtitlesLanguages.entries)
                                Padding(
                                  padding: const EdgeInsets.only(right: 6),
                                  child: FilterChip(
                                    key: ValueKey(
                                      'opensubtitles-lang:${entry.key}',
                                    ),
                                    showCheckmark: false,
                                    visualDensity: VisualDensity.compact,
                                    label: Text(entry.value),
                                    selected: languages.contains(entry.key),
                                    onSelected: (on) => setState(() {
                                      if (on) {
                                        languages = {...languages, entry.key};
                                      } else if (languages.length > 1) {
                                        languages = {...languages}
                                          ..remove(entry.key);
                                      }
                                    }),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          status,
                          style: TextStyle(color: palette.muted, fontSize: 12),
                        ),
                        const SizedBox(height: 4),
                        SizedBox(
                          height: 3,
                          child: busy ? const LinearProgressIndicator() : null,
                        ),
                        if (error != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Text(
                              error!,
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                          ),
                        const SizedBox(height: 4),
                        Flexible(
                          child: found == null || found.isEmpty
                              ? Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 32,
                                  ),
                                  child: Text(
                                    found != null
                                        ? 'Ничего не найдено. Уточните название или языки.'
                                        : key.isEmpty
                                        ? 'Нужен ваш ключ API OpenSubtitles: нажмите значок ключа.'
                                        : 'Нажмите «Найти».',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(color: palette.muted),
                                  ),
                                )
                              : ListView.separated(
                                  shrinkWrap: true,
                                  itemCount: found.length,
                                  separatorBuilder: (_, _) =>
                                      Divider(height: 1, color: palette.line),
                                  itemBuilder: (context, i) =>
                                      _hit(context, found[i]),
                                ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Asks for the user's own OpenSubtitles API key.
class _KeyDialog extends StatefulWidget {
  final String initial;
  const _KeyDialog({required this.initial});
  @override
  State<_KeyDialog> createState() => _KeyDialogState();
}

class _KeyDialogState extends State<_KeyDialog> {
  late final input = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Ключ API OpenSubtitles'),
    scrollable: true,
    content: SizedBox(
      width: 420,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Зарегистрируйтесь на opensubtitles.com, затем в разделе API '
            'consumers создайте ключ и вставьте его сюда. Ключ хранится '
            'только на этом устройстве. Бесплатный аккаунт может скачивать '
            'ограниченное число субтитров в день.',
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('opensubtitles-key'),
            controller: input,
            autofocus: true,
            onSubmitted: (value) => Navigator.pop(context, value.trim()),
            decoration: const InputDecoration(
              labelText: 'Ключ API',
              border: OutlineInputBorder(),
            ),
          ),
          TextButton.icon(
            onPressed: () => launchUrl(
              Uri.https('www.opensubtitles.com', '/en/consumers'),
              mode: LaunchMode.externalApplication,
            ),
            icon: const Icon(Icons.open_in_new, size: 16),
            label: const Text('Открыть opensubtitles.com'),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        key: const ValueKey('opensubtitles-key-save'),
        onPressed: () => Navigator.pop(context, input.text.trim()),
        child: const Text('Сохранить'),
      ),
    ],
  );
}
