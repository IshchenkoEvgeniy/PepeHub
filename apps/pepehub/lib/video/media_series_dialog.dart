import 'package:flutter/material.dart';

import '../ui/dialogs.dart';

import '../ui/shelf_components.dart';
import 'media_library.dart';
import 'media_library_import.dart';

/// Puts a folder of episodes into a series of the library. The series is
/// chosen once — found by name when it exists — and gives every new season
/// its details; the files only say which season, how far and when.
class MediaSeriesDialog extends StatefulWidget {
  final MediaLibrary library;
  final String folderTitle;
  final List<MediaLibraryProposal> proposals;
  final bool planned;
  const MediaSeriesDialog({
    super.key,
    required this.library,
    required this.folderTitle,
    required this.proposals,
    this.planned = false,
  });
  @override
  State<MediaSeriesDialog> createState() => _MediaSeriesDialogState();
}

class _MediaSeriesDialogState extends State<MediaSeriesDialog> {
  late MediaCycle? cycle = mediaMatchingCycle(
    widget.library,
    widget.folderTitle,
  );
  late final name = TextEditingController(text: _cleanTitle());
  late final season = TextEditingController(text: '${_defaultSeason()}');
  String type = 'series';
  late final Set<int> chosen = {
    for (var i = 0; i < widget.proposals.length; i++) i,
  };

  /// The folder is one season, not split into seasons.
  bool get _whole =>
      widget.proposals.every((p) => p.item.value('seriesIndex') == null);

  /// «Dark Season 2» names the series «Dark».
  String _cleanTitle() => widget.folderTitle
      .replaceAll(
        RegExp(
          r'(?:^|[\s._\-\[(]+)(?:сезон|season|s)\s*0*\d{1,3}(?!\d).*$',
          caseSensitive: false,
        ),
        '',
      )
      .trim()
      .ifEmpty(widget.folderTitle);

  /// The season the folder's title names, otherwise the series' first
  /// season not watched yet, otherwise the next one.
  num _defaultSeason() {
    final named = mediaSeasonOf(widget.folderTitle);
    if (named != null) return named;
    final current = cycle;
    if (current == null) return 1;
    final open = [
      for (final e in current.entries)
        if (mediaStatus(e.item) != 'finished')
          ?num.tryParse('${e.item.value('seriesIndex') ?? ''}'),
    ]..sort();
    if (open.isNotEmpty) return open.first;
    final parts = current.parts;
    return parts.isEmpty ? 1 : parts.reduce((a, b) => a > b ? a : b) + 1;
  }

  @override
  void dispose() {
    name.dispose();
    season.dispose();
    super.dispose();
  }

  List<MediaSeasonPlan> get _plans => mediaPlanSeasons(
    widget.library,
    widget.proposals,
    cycle: cycle,
    name: name.text,
    type: type,
    whole: num.tryParse(season.text.trim()) ?? 1,
  );

  Future<void> _pickCycle() async {
    final picked = await showDialog<Object>(
      context: context,
      builder: (_) => _CyclePicker(library: widget.library, current: cycle),
    );
    if (picked == null || !mounted) return;
    setState(() {
      cycle = picked is MediaCycle ? picked : null;
      if (_whole && mediaSeasonOf(widget.folderTitle) == null) {
        season.text = '${_defaultSeason()}';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final plans = _plans;
    final valid =
        chosen.isNotEmpty &&
        (cycle != null || name.text.trim().isNotEmpty) &&
        (!_whole || (num.tryParse(season.text.trim()) ?? 0) > 0);
    return AlertDialog(
      title: Text(widget.planned ? 'Хочу посмотреть' : 'В библиотеку'),
      content: SizedBox(
        width: 480,
        child: ListView(
          shrinkWrap: true,
          children: [
            Text(
              'Сериал в библиотеке',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 6),
            Material(
              color: palette.raised,
              borderRadius: BorderRadius.circular(12),
              child: ListTile(
                key: const ValueKey('media-series-pick'),
                leading: Icon(
                  cycle == null ? Icons.add_circle_outline : Icons.live_tv,
                ),
                title: Text(cycle?.name ?? 'Новый сериал'),
                subtitle: Text(
                  cycle == null
                      ? 'Нажмите, чтобы выбрать сериал из библиотеки'
                      : '${mediaLibraryTypes[cycle!.type]} · в библиотеке '
                            'сезонов: ${cycle!.entries.length}',
                ),
                trailing: const Icon(Icons.unfold_more),
                onTap: _pickCycle,
              ),
            ),
            if (cycle == null) ...[
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('media-series-name'),
                controller: name,
                decoration: const InputDecoration(
                  labelText: 'Название сериала',
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  for (final kind in ['series', 'anime'])
                    ChoiceChip(
                      label: Text(mediaLibraryTypes[kind]!),
                      selected: type == kind,
                      onSelected: (_) => setState(() => type = kind),
                    ),
                ],
              ),
            ] else
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'Создатели, жанры, оригинальное название и обложка '
                  'возьмутся из сериала. Уже добавленные сезоны обновятся: '
                  'оценки и впечатления сохранятся.',
                  style: TextStyle(color: palette.muted, fontSize: 12),
                ),
              ),
            if (_whole) ...[
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('media-series-season'),
                controller: season,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Номер сезона'),
                onChanged: (_) => setState(() {}),
              ),
            ],
            const SizedBox(height: 12),
            for (var i = 0; i < plans.length; i++)
              CheckboxListTile(
                key: ValueKey('media-season:$i'),
                contentPadding: EdgeInsets.zero,
                value: chosen.contains(i),
                onChanged: (value) => setState(
                  () => value == true ? chosen.add(i) : chosen.remove(i),
                ),
                title: Text(
                  mediaPartLabel(plans[i].item.mediaType, plans[i].season),
                ),
                subtitle: Text(
                  [
                    mediaStatusLabel(mediaStatus(plans[i].proposal.item)),
                    'серий ${plans[i].proposal.watchedFiles} из '
                        '${plans[i].proposal.files}',
                    plans[i].updates
                        ? 'обновит сезон в библиотеке'
                        : 'новый сезон',
                  ].join(' · '),
                ),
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
          key: const ValueKey('media-series-add'),
          onPressed: valid
              ? () => Navigator.pop(context, [
                  for (final i in chosen.toList()..sort()) plans[i],
                ])
              : null,
          child: Text(
            chosen.length == 1 ? 'Добавить' : 'Добавить (${chosen.length})',
          ),
        ),
      ],
    );
  }
}

/// Series of the library to choose from, or a new one.
class _CyclePicker extends StatefulWidget {
  final MediaLibrary library;
  final MediaCycle? current;
  const _CyclePicker({required this.library, this.current});
  @override
  State<_CyclePicker> createState() => _CyclePickerState();
}

class _CyclePickerState extends State<_CyclePicker> {
  String query = '';
  @override
  Widget build(BuildContext context) {
    final needle = query.toLowerCase();
    final cycles = [
      for (final cycle in widget.library.cycles)
        if ((cycle.type == 'series' || cycle.type == 'anime') &&
            (needle.isEmpty || cycle.name.toLowerCase().contains(needle)))
          cycle,
    ];
    return AlertDialog(
      title: const Text('Какой сериал'),
      contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      content: SizedBox(
        width: 440,
        height: dialogBodyHeight(context, 420),
        child: Column(
          children: [
            TextField(
              autofocus: true,
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Название сериала',
              ),
              onChanged: (value) => setState(() => query = value.trim()),
            ),
            ListTile(
              key: const ValueKey('media-series-new'),
              leading: const Icon(Icons.add_circle_outline),
              title: const Text('Новый сериал'),
              selected: widget.current == null,
              onTap: () => Navigator.pop(context, 'new'),
            ),
            const Divider(height: 1),
            Expanded(
              child: cycles.isEmpty
                  ? const Center(child: Text('В библиотеке нет сериалов'))
                  : ListView.builder(
                      itemCount: cycles.length,
                      itemBuilder: (context, i) => ListTile(
                        key: ValueKey('media-series:${cycles[i].key}'),
                        leading: const Icon(Icons.live_tv_outlined),
                        title: Text(cycles[i].name),
                        subtitle: Text(
                          '${mediaLibraryTypes[cycles[i].type]} · сезонов: '
                          '${cycles[i].entries.length}',
                        ),
                        selected: widget.current?.key == cycles[i].key,
                        onTap: () => Navigator.pop(context, cycles[i]),
                      ),
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
      ],
    );
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}
