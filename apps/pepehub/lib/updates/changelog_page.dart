import 'package:flutter/material.dart';

import '../diagnostics/user_message.dart';
import '../ui/audio_mini_player.dart';
import '../ui/settings_components.dart';
import '../ui/shelf_components.dart';
import 'changelog.dart';
import 'update_manifest.dart';

/// Release notes with their headings and lists.
class ReleaseNotes extends StatelessWidget {
  final String notes;
  const ReleaseNotes(this.notes, {super.key});

  @override
  Widget build(BuildContext context) {
    final muted = ShelfPalette.of(context).muted;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, line) in parseReleaseNotes(notes).indexed)
          Padding(
            padding: EdgeInsets.only(
              top: index == 0
                  ? 0
                  : line.kind == NoteKind.heading
                  ? 16
                  : 6,
            ),
            child: switch (line.kind) {
              NoteKind.heading => Text(
                line.text,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              NoteKind.text => Text(line.text),
              NoteKind.bullet => Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ExcludeSemantics(
                    child: Text('•  ', style: TextStyle(color: muted)),
                  ),
                  Expanded(child: Text(line.text)),
                ],
              ),
            },
          ),
      ],
    );
  }
}

/// «История обновлений»: every version with what it changed.
class ChangelogPage extends StatefulWidget {
  final String? installed;

  /// A version that can be downloaded; the app has no notes of it yet.
  final UpdateRelease? available;
  final Future<List<ChangelogEntry>> Function() load;
  const ChangelogPage({
    super.key,
    this.installed,
    this.available,
    this.load = loadChangelog,
  });

  @override
  State<ChangelogPage> createState() => _ChangelogPageState();
}

class _ChangelogPageState extends State<ChangelogPage> {
  late final entries = widget.load();

  Widget _entry(BuildContext context, ChangelogEntry entry, bool first) {
    final date = entry.date;
    final about = [
      if (entry.version == widget.installed) 'Установлена',
      if (entry.version == widget.available?.version) 'Доступна',
      if (date != null)
        MaterialLocalizations.of(context).formatMediumDate(date.toLocal()),
    ].join(' · ');
    return SettingsGroup(
      children: [
        ExpansionTile(
          key: PageStorageKey('changelog:${entry.version}'),
          initiallyExpanded: first,
          title: Text(
            'Версия ${entry.version}',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          subtitle: about.isEmpty ? null : Text(about),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          children: [ReleaseNotes(entry.notes)],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('История обновлений')),
    bottomNavigationBar: const AudioPlayerFooter(),
    body: FutureBuilder(
      future: entries,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Text(
                'Не удалось открыть историю: ${describeError(snapshot.error)}',
              ),
            ),
          );
        }
        final saved = snapshot.data;
        if (saved == null) {
          return const Center(child: CircularProgressIndicator());
        }
        final next = widget.available;
        final list = [
          if (next != null && saved.every((e) => e.version != next.version))
            ChangelogEntry(next.version, next.notes, next.publishedAt),
          ...saved,
        ];
        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(20, 24, 20, 32),
              itemCount: list.length,
              itemBuilder: (context, i) => _entry(context, list[i], i == 0),
            ),
          ),
        );
      },
    ),
  );
}
