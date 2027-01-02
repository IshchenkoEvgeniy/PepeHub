import 'package:flutter/material.dart';

import '../reader/book_formats.dart';

class AddBookDialog extends StatefulWidget {
  final bool? audioOnly;
  const AddBookDialog({super.key, this.audioOnly});
  @override
  State<AddBookDialog> createState() => _AddBookDialogState();
}

class _AddBookDialogState extends State<AddBookDialog> {
  final form = GlobalKey<FormState>();
  final title = TextEditingController(), author = TextEditingController();
  late String format = widget.audioOnly == true ? 'audio' : 'epub';
  @override
  void dispose() {
    title.dispose();
    author.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Новая карточка без файла'),
    content: SizedBox(
      width: 440,
      child: Form(
        key: form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              controller: title,
              autofocus: true,
              maxLength: 500,
              decoration: const InputDecoration(labelText: 'Название'),
              validator: (v) =>
                  v == null || v.trim().isEmpty ? 'Введите название' : null,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: author,
              maxLength: 200,
              decoration: const InputDecoration(labelText: 'Автор'),
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<String>(
              initialValue: format,
              decoration: const InputDecoration(labelText: 'Формат'),
              items: [
                for (final entry in {
                  if (widget.audioOnly != true) ...bookFormats,
                  if (widget.audioOnly != false) 'audio': 'Аудиокнига',
                }.entries)
                  DropdownMenuItem(value: entry.key, child: Text(entry.value)),
              ],
              onChanged: (value) {
                if (value != null) setState(() => format = value);
              },
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: () {
          if (form.currentState!.validate()) {
            Navigator.pop(context, {
              'title': title.text,
              'author': author.text,
              'format': format,
            });
          }
        },
        child: const Text('Добавить'),
      ),
    ],
  );
}

/// Returns the minutes and the start, which is null for «only just».
class SessionDialog extends StatefulWidget {
  const SessionDialog({super.key});
  @override
  State<SessionDialog> createState() => _SessionDialogState();
}

class _SessionDialogState extends State<SessionDialog> {
  final form = GlobalKey<FormState>();
  final minutes = TextEditingController(text: '20');
  DateTime? start;
  String? error;
  @override
  void dispose() {
    minutes.dispose();
    super.dispose();
  }

  Future<void> _pickStart() async {
    final now = DateTime.now();
    final shown = start ?? now;
    final date = await showDatePicker(
      context: context,
      initialDate: shown,
      firstDate: DateTime(1900),
      lastDate: now,
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(shown),
    );
    if (time == null || !mounted) return;
    setState(() {
      start = DateTime(date.year, date.month, date.day, time.hour, time.minute);
      error = null;
    });
  }

  String get _startLabel {
    final d = start;
    if (d == null) return 'Только что';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(d.day)}.${two(d.month)}.${d.year}, ${two(d.hour)}:${two(d.minute)}';
  }

  void _submit() {
    if (!form.currentState!.validate()) return;
    final length = int.parse(minutes.text);
    final end = start?.add(Duration(minutes: length));
    if (end != null && end.isAfter(DateTime.now())) {
      setState(() => error = 'Сессия не может закончиться в будущем.');
      return;
    }
    Navigator.pop(context, (minutes: length, start: start));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Записать сессию'),
    content: SizedBox(
      width: 420,
      child: Form(
        key: form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Чтение и прослушивание в PepeHub учитываются сами: записывайте только то, что было вне приложения.',
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: minutes,
              autofocus: true,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Минуты'),
              validator: (v) {
                final n = int.tryParse(v ?? '');
                return n == null || n < 1 || n > 1440
                    ? 'Введите от 1 до 1440 минут'
                    : null;
              },
            ),
            ListTile(
              key: const ValueKey('session-start'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Начало'),
              subtitle: Text(_startLabel),
              trailing: const Icon(Icons.edit_calendar_outlined),
              onTap: _pickStart,
            ),
            if (error != null)
              Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(onPressed: _submit, child: const Text('Сохранить')),
    ],
  );
}

/// Height for the list or text inside a dialog: [preferred] where the screen
/// has room, less on a short phone or above the keyboard, so the dialog's
/// title and buttons stay on screen.
double dialogBodyHeight(BuildContext context, double preferred) {
  final media = MediaQuery.of(context);
  final room = media.size.height - media.viewInsets.bottom - 260;
  return room.clamp(160.0, preferred);
}
