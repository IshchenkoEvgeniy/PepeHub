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

class _OpenSubtitlesDialogState extends State<OpenSubtitlesDialog> {
  late final OpenSubtitlesQuery guess = OpenSubtitlesQuery.guess(
    _fileName(widget.lesson),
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

  static String _fileName(VideoLesson lesson) {
    final source = lesson.source;
    String name;
    if (RegExp(
      r'^(https?|content|file):',
      caseSensitive: false,
    ).hasMatch(source)) {
      final last = Uri.tryParse(source)?.pathSegments.lastOrNull ?? '';
      // A document ID keeps its folders inside one encoded segment.
      name = Uri.decodeComponent(last).split('/').last.split(':').last;
    } else {
      name = p.basename(source);
    }
    // A file name tells season and episode better than a lesson title.
    return name.contains('.') ? name : lesson.title;
  }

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

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final found = hits;
    return AlertDialog(
      key: const ValueKey('opensubtitles-dialog'),
      titlePadding: const EdgeInsets.fromLTRB(24, 20, 12, 0),
      title: Row(
        children: [
          const Expanded(child: Text('Субтитры из OpenSubtitles')),
          IconButton(
            key: const ValueKey('opensubtitles-edit-key'),
            tooltip: 'Ключ API',
            onPressed: busy ? null : _editKey,
            icon: Icon(key.isEmpty ? Icons.key_off_outlined : Icons.key),
          ),
        ],
      ),
      content: SizedBox(
        width: 560,
        height: (MediaQuery.sizeOf(context).height - 240).clamp(280.0, 520.0),
        child: !ready
            ? const Center(child: CircularProgressIndicator())
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          key: const ValueKey('opensubtitles-query'),
                          controller: query,
                          textInputAction: TextInputAction.search,
                          onSubmitted: (_) => busy ? null : _search(),
                          decoration: const InputDecoration(
                            labelText: 'Название',
                            prefixIcon: Icon(Icons.search),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 64,
                        child: TextField(
                          controller: season,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'Сезон'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 64,
                        child: TextField(
                          controller: episode,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'Серия'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final entry in openSubtitlesLanguages.entries)
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: FilterChip(
                              key: ValueKey('opensubtitles-lang:${entry.key}'),
                              label: Text(entry.value),
                              selected: languages.contains(entry.key),
                              onSelected: (on) => setState(() {
                                if (on) {
                                  languages = {...languages, entry.key};
                                } else if (languages.length > 1) {
                                  languages = {...languages}..remove(entry.key);
                                }
                              }),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      FilledButton.icon(
                        key: const ValueKey('opensubtitles-search'),
                        onPressed: busy ? null : _search,
                        icon: const Icon(Icons.search),
                        label: const Text('Найти'),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          hash == null
                              ? 'Поиск по названию'
                              : 'Поиск по названию и по самому файлу',
                          style: TextStyle(color: palette.muted, fontSize: 12),
                        ),
                      ),
                    ],
                  ),
                  if (busy) const LinearProgressIndicator(),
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
                  const SizedBox(height: 8),
                  Expanded(
                    child: found == null
                        ? Center(
                            child: Text(
                              key.isEmpty
                                  ? 'Нужен ваш ключ API OpenSubtitles: нажмите значок ключа.'
                                  : 'Нажмите «Найти».',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: palette.muted),
                            ),
                          )
                        : found.isEmpty
                        ? Center(
                            child: Text(
                              'Ничего не найдено. Уточните название или языки.',
                              style: TextStyle(color: palette.muted),
                            ),
                          )
                        : ListView.builder(
                            itemCount: found.length,
                            itemBuilder: (context, i) {
                              final hit = found[i];
                              return ListTile(
                                key: ValueKey(
                                  'opensubtitles-hit:${hit.fileId}',
                                ),
                                contentPadding: EdgeInsets.zero,
                                enabled: downloading == null,
                                leading: CircleAvatar(
                                  radius: 18,
                                  child: Text(
                                    hit.language.toUpperCase(),
                                    style: const TextStyle(fontSize: 11),
                                  ),
                                ),
                                title: Text(
                                  hit.release.isNotEmpty
                                      ? hit.release
                                      : hit.fileName,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  [
                                    if (hit.hashMatch) '✓ для этого файла',
                                    if (hit.title.isNotEmpty)
                                      [
                                        hit.title,
                                        if (hit.season != null &&
                                            hit.episode != null)
                                          'S${hit.season}E${hit.episode}',
                                        ?hit.year?.toString(),
                                      ].join(' '),
                                    'скачиваний: ${hit.downloads}',
                                    if (hit.hearingImpaired)
                                      'для слабослышащих',
                                    if (hit.machineTranslated)
                                      'машинный перевод',
                                  ].join(' · '),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                trailing: downloading == hit.fileId
                                    ? const SizedBox.square(
                                        dimension: 20,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Icon(Icons.download),
                                onTap: downloading == null
                                    ? () => _download(hit)
                                    : null,
                              );
                            },
                          ),
                  ),
                ],
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Закрыть'),
        ),
      ],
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
