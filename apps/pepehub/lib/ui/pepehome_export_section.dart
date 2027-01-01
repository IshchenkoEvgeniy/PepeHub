import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../diagnostics/user_message.dart';
import '../export/pepehome_export_service.dart';
import '../storage/folder_files.dart';
import 'library_data_page.dart' show libraryMoment;
import 'reading_roots_page.dart' show readableFolderPath;
import 'settings_components.dart';

/// Settings → «Данные для PepeHome»: the folder PepeHome reads the reading
/// and listening time from.
class PepeHomeExportSection extends StatelessWidget {
  const PepeHomeExportSection({super.key});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: pepeHomeExportService,
    builder: (context, service, _) => service == null
        ? const SizedBox.shrink()
        : ListenableBuilder(
            listenable: service,
            builder: (context, _) => _panel(context, service),
          ),
  );

  Future<void> _choose(
    BuildContext context,
    PepeHomeExportService service,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final String? root;
      if (Platform.isAndroid) {
        final picked = await folderFilesChannel
            .invokeMapMethod<String, dynamic>('pick');
        root = picked?['root'] as String?;
      } else {
        root = await getDirectoryPath(confirmButtonText: 'Выбрать папку');
      }
      if (root != null) await service.connect(root);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(describeError(e))));
    }
  }

  Widget _panel(BuildContext context, PepeHomeExportService service) {
    final folder = service.folder, error = service.error;
    final last = service.lastAt;
    return Column(
      key: const ValueKey('pepehome-export'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SettingsSubheading('Данные для PepeHome'),
        SettingsGroup(
          children: [
            ListTile(
              leading: Icon(
                error == null ? Icons.home_outlined : Icons.error_outline,
                color: error == null
                    ? null
                    : Theme.of(context).colorScheme.error,
              ),
              title: Text(
                folder == null
                    ? 'Передавать время чтения в PepeHome'
                    : readableFolderPath(folder),
              ),
              subtitle: Text(
                folder == null
                    ? 'В выбранную папку записываются время чтения и '
                          'прослушивания по дням и названия книг. '
                          'Для этого нужна отдельная папка.'
                    : error != null
                    ? 'Не удалось записать: $error'
                    : last == null
                    ? 'Ещё не записано'
                    : 'Записано ${libraryMoment(last, DateTime.now())}',
              ),
            ),
            if (service.busy) const LinearProgressIndicator(),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: folder == null
                    ? [
                        FilledButton.icon(
                          onPressed: () => _choose(context, service),
                          icon: const Icon(Icons.folder_open),
                          label: const Text('Выбрать папку…'),
                        ),
                      ]
                    : [
                        OutlinedButton.icon(
                          onPressed: service.busy
                              ? null
                              : () => service.exportNow(force: true),
                          icon: const Icon(Icons.sync),
                          label: const Text('Записать сейчас'),
                        ),
                        TextButton(
                          onPressed: service.busy
                              ? null
                              : () => _choose(context, service),
                          child: const Text('Другая папка…'),
                        ),
                        TextButton(
                          onPressed: service.busy ? null : service.disconnect,
                          child: const Text('Отключить'),
                        ),
                      ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}
