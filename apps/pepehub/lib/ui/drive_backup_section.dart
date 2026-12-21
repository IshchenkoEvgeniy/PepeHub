import 'dart:async';

import 'package:flutter/material.dart';

import '../backup/drive_backup_service.dart';
import '../backup/google_drive.dart';
import '../backup/pepehub_backup.dart';
import '../diagnostics/user_message.dart';
import 'settings_components.dart';
import 'shelf_components.dart';

/// The app's backup service; set by the library page that owns both
/// catalogs. Null before it opens (and in tests that do not need it).
final driveBackupService = ValueNotifier<DriveBackupService?>(null);

String _when(DateTime at) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(at.day)}.${two(at.month)}.${at.year} ${two(at.hour)}:${two(at.minute)}';
}

String _size(int bytes) => bytes >= 1048576
    ? '${(bytes / 1048576).toStringAsFixed(1)} МиБ'
    : '${(bytes / 1024).ceil()} КиБ';

/// Settings → «Резервные копии»: sign-in to Google, the schedule, how many
/// copies to keep, a copy now and the copies on the Drive.
class DriveBackupSection extends StatelessWidget {
  const DriveBackupSection({super.key});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: driveBackupService,
    builder: (context, service, _) => service == null
        ? const SizedBox.shrink()
        : ListenableBuilder(
            listenable: service,
            builder: (context, _) => _DriveBackupPanel(service: service),
          ),
  );
}

class _DriveBackupPanel extends StatefulWidget {
  final DriveBackupService service;
  const _DriveBackupPanel({required this.service});
  @override
  State<_DriveBackupPanel> createState() => _DriveBackupPanelState();
}

class _DriveBackupPanelState extends State<_DriveBackupPanel> {
  ({
    bool signedIn,
    String? email,
    int interval,
    int keep,
    DateTime? last,
    String? error,
  })?
  state;
  bool working = false;

  DriveBackupService get service => widget.service;

  @override
  void initState() {
    super.initState();
    service.addListener(_load);
    unawaited(_load());
  }

  @override
  void dispose() {
    service.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final next = (
      signedIn: await service.account?.signedIn() ?? false,
      email: await service.account?.email(),
      interval: await service.interval(),
      keep: await service.keep(),
      last: await service.lastAt(),
      error: await service.lastError(),
    );
    if (mounted) setState(() => state = next);
  }

  Future<void> _run(Future<void> Function() action) async {
    if (working) return;
    setState(() => working = true);
    try {
      await action();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(describeError(e))));
      }
    } finally {
      if (mounted) setState(() => working = false);
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final account = service.account;
    final s = state;
    final children = <Widget>[];
    if (account == null) {
      children.add(
        const ListTile(
          leading: Icon(Icons.cloud_off_outlined),
          title: Text('Google Диск недоступен на этом устройстве'),
        ),
      );
    } else if (!account.available) {
      children.add(
        const ListTile(
          leading: Icon(Icons.cloud_off_outlined),
          title: Text('Вход в Google на компьютере ещё не настроен'),
          subtitle: Text('Появится в одной из следующих версий'),
        ),
      );
    } else if (s == null) {
      children.add(const LinearProgressIndicator());
    } else if (!s.signedIn) {
      children.add(
        ListTile(
          leading: const Icon(Icons.cloud_upload_outlined),
          title: const Text('Копии на Google Диске'),
          subtitle: const Text(
            'Книги, медиатека, словарь и заметки, статистика и настройки. '
            'PepeHub видит на Диске только свою папку.',
          ),
          trailing: FilledButton(
            key: const ValueKey('drive-sign-in'),
            onPressed: working
                ? null
                : () => _run(() async {
                    if (await service.signIn()) {
                      // The panel turns to the account at once; the first
                      // copy goes on in the background with its progress.
                      unawaited(
                        service.backupNow(force: true).catchError((_) => null),
                      );
                    }
                  }),
            child: const Text('Войти в Google'),
          ),
        ),
      );
    } else {
      final progress = service.progress;
      children.addAll([
        ListTile(
          leading: const Icon(Icons.account_circle_outlined),
          title: Text(s.email ?? 'Аккаунт Google'),
          subtitle: const Text('Папка «${GoogleDrive.folderName}»'),
          trailing: TextButton(
            key: const ValueKey('drive-sign-out'),
            onPressed: working || service.busy
                ? null
                : () => _run(service.signOut),
            child: const Text('Выйти'),
          ),
        ),
        ListTile(
          leading: const Icon(Icons.schedule_outlined),
          title: const Text('Как часто'),
          trailing: DropdownButton<int>(
            key: const ValueKey('drive-interval'),
            value: s.interval,
            onChanged: (value) =>
                value == null ? null : _run(() => service.setInterval(value)),
            items: [
              for (final days in {0, ...backupIntervalChoices, s.interval})
                DropdownMenuItem(
                  value: days,
                  child: Text(backupIntervalLabel(days)),
                ),
            ],
          ),
        ),
        ListTile(
          leading: const Icon(Icons.layers_outlined),
          title: const Text('Хранить копий этого устройства'),
          trailing: DropdownButton<int>(
            key: const ValueKey('drive-keep'),
            value: s.keep,
            onChanged: (value) =>
                value == null ? null : _run(() => service.setKeep(value)),
            items: [
              for (final count in {...backupKeepChoices, s.keep})
                DropdownMenuItem(value: count, child: Text('$count')),
            ],
          ),
        ),
        ListTile(
          leading: Icon(
            s.error == null ? Icons.cloud_done_outlined : Icons.error_outline,
            color: s.error == null
                ? palette.accent
                : Theme.of(context).colorScheme.error,
          ),
          title: Text(
            progress ??
                (s.last == null
                    ? 'Копий ещё не было'
                    : 'Последняя копия: ${_when(s.last!)}'),
          ),
          subtitle: s.error == null || progress != null
              ? null
              : Text(
                  'Не удалось: ${s.error}',
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
        ),
        if (service.busy) const LinearProgressIndicator(),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                key: const ValueKey('drive-backup-now'),
                onPressed: working || service.busy
                    ? null
                    : () => _run(() async {
                        final messenger = ScaffoldMessenger.of(context);
                        await service.backupNow(force: true);
                        if (mounted) {
                          messenger.showSnackBar(
                            const SnackBar(
                              content: Text('Копия сохранена на Google Диске'),
                            ),
                          );
                        }
                      }),
                icon: const Icon(Icons.backup_outlined),
                label: const Text('Создать копию сейчас'),
              ),
              OutlinedButton.icon(
                key: const ValueKey('drive-copies'),
                onPressed: working || service.busy
                    ? null
                    : () => Navigator.push<void>(
                        context,
                        MaterialPageRoute(
                          builder: (_) => DriveBackupsPage(service: service),
                        ),
                      ),
                icon: const Icon(Icons.history),
                label: const Text('Копии на Диске'),
              ),
            ],
          ),
        ),
      ]);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SettingsSubheading('Google Диск'),
        SettingsGroup(children: children),
      ],
    );
  }
}

/// Every copy on the Drive, from all devices, with restore and delete.
class DriveBackupsPage extends StatefulWidget {
  final DriveBackupService service;
  const DriveBackupsPage({super.key, required this.service});
  @override
  State<DriveBackupsPage> createState() => _DriveBackupsPageState();
}

class _DriveBackupsPageState extends State<DriveBackupsPage> {
  List<DriveBackupFile>? files;
  String? error, working;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final next = await widget.service.list();
      if (mounted) {
        setState(() {
          files = next;
          error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => error = describeError(e));
    }
  }

  Future<void> _restore(DriveBackupFile file) async {
    setState(() => working = 'Скачиваю копию…');
    PepeHubBackupPreview preview;
    try {
      preview = await widget.service.open(file);
    } catch (e) {
      if (mounted) {
        setState(() => working = null);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(describeError(e))));
      }
      return;
    }
    if (!mounted) return;
    setState(() => working = null);
    final choice =
        await showDialog<({Set<PepeHubBackupSection> sections, bool replace})>(
          context: context,
          builder: (_) => _RestoreDialog(preview: preview),
        );
    if (choice == null || !mounted) return;
    setState(() => working = 'Восстанавливаю…');
    try {
      await widget.service.backup().restore(
        preview,
        sections: choice.sections,
        replace: choice.replace,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Восстановлено. Часть настроек применится после перезапуска.',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(describeError(e))));
      }
    } finally {
      if (mounted) setState(() => working = null);
    }
  }

  Future<void> _trash(DriveBackupFile file) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Удалить копию?'),
        content: Text(
          '${file.device} · ${_when(file.createdAt)}\n'
          'Копия уйдёт в корзину Google Диска, оттуда её можно вернуть '
          'в течение 30 дней.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    setState(() => working = 'Удаляю…');
    try {
      await widget.service.trash(file);
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(describeError(e))));
      }
    } finally {
      if (mounted) setState(() => working = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final list = files;
    return Scaffold(
      backgroundColor: palette.background,
      appBar: AppBar(
        title: const Text('Копии на Google Диске'),
        bottom: working == null
            ? null
            : const PreferredSize(
                preferredSize: Size.fromHeight(4),
                child: LinearProgressIndicator(),
              ),
      ),
      body: error != null
          ? Center(child: Text(error!))
          : list == null
          ? const Center(child: CircularProgressIndicator())
          : list.isEmpty
          ? const Center(child: Text('Копий на Диске пока нет'))
          : ListView.builder(
              itemCount: list.length,
              itemBuilder: (context, i) {
                final file = list[i];
                return ListTile(
                  key: ValueKey('drive-copy:${file.id}'),
                  leading: const Icon(Icons.inventory_2_outlined),
                  title: Text(_when(file.createdAt)),
                  subtitle: Text(
                    '${file.device.isEmpty ? 'Устройство не указано' : file.device}'
                    ' · ${_size(file.size)}',
                  ),
                  trailing: PopupMenuButton<String>(
                    enabled: working == null,
                    onSelected: (action) =>
                        action == 'restore' ? _restore(file) : _trash(file),
                    itemBuilder: (_) => const [
                      PopupMenuItem(
                        value: 'restore',
                        child: Text('Восстановить…'),
                      ),
                      PopupMenuItem(value: 'trash', child: Text('Удалить')),
                    ],
                  ),
                  onTap: working == null ? () => _restore(file) : null,
                );
              },
            ),
    );
  }
}

/// Which parts to bring back and whether the catalogs replace the current
/// ones or merge with them.
class _RestoreDialog extends StatefulWidget {
  final PepeHubBackupPreview preview;
  const _RestoreDialog({required this.preview});
  @override
  State<_RestoreDialog> createState() => _RestoreDialogState();
}

class _RestoreDialogState extends State<_RestoreDialog> {
  late final chosen = {...widget.preview.sections};
  bool replace = false;

  @override
  Widget build(BuildContext context) {
    final preview = widget.preview;
    final created = DateTime.tryParse(preview.createdAt)?.toLocal();
    return AlertDialog(
      title: const Text('Восстановить из копии?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${preview.device}${created == null ? '' : ' · ${_when(created)}'}',
            ),
            const SizedBox(height: 8),
            for (final section in PepeHubBackupSection.values)
              if (preview.sections.contains(section))
                CheckboxListTile(
                  key: ValueKey('restore-section:${section.name}'),
                  contentPadding: EdgeInsets.zero,
                  value: chosen.contains(section),
                  title: Text(section.label),
                  subtitle: Text('Записей: ${preview.counts[section] ?? 0}'),
                  onChanged: (value) => setState(
                    () => value == true
                        ? chosen.add(section)
                        : chosen.remove(section),
                  ),
                ),
            const Divider(),
            RadioGroup<bool>(
              groupValue: replace,
              onChanged: (value) => setState(() => replace = value ?? false),
              child: const Column(
                children: [
                  RadioListTile(
                    contentPadding: EdgeInsets.zero,
                    value: false,
                    title: Text('Объединить'),
                    subtitle: Text('Добавить из копии то, чего здесь нет'),
                  ),
                  RadioListTile(
                    contentPadding: EdgeInsets.zero,
                    value: true,
                    title: Text('Заменить библиотеку и медиатеку'),
                    subtitle: Text(
                      'Карточки станут как в копии. Перед этим текущие '
                      'данные сохранятся в копию на устройстве.',
                    ),
                  ),
                ],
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
          key: const ValueKey('restore-confirm'),
          onPressed: chosen.isEmpty
              ? null
              : () => Navigator.pop(context, (
                  sections: chosen,
                  replace: replace,
                )),
          child: const Text('Восстановить'),
        ),
      ],
    );
  }
}
