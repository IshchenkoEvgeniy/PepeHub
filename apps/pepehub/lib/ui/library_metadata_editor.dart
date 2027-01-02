import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'dialogs.dart';
import 'leave_guard.dart';

import 'audio_mini_player.dart';

import '../library/models.dart';
import '../library/metadata_values.dart';
import '../library/personal_library.dart';
import 'metadata_input.dart';
import '../library/library_features.dart';
import 'library_duration_input.dart';
import 'shelf_components.dart';
import '../diagnostics/user_message.dart';

export 'library_archive_page.dart' show LibraryArchivePage;

const libraryLabels = {
  'title': 'Название',
  'author': 'Авторы',
  'narrator': 'Чтецы',
  'genre': 'Жанры',
  'series': 'Серия',
  'seriesIndex': 'Номер в серии',
  'status': 'Статус',
  'total': 'Общий объём',
  'progress': 'Прочитано / прослушано',
  'rating': 'Рейтинг',
  'cover': 'Обложка (ссылка)',
  'format': 'Формат',
  'libraryType': 'Тип библиотеки',
  'startDate': 'Дата начала',
  'endDate': 'Дата завершения',
  'season': 'Сезон',
  'episode': 'Эпизод',
  'queueOrder': 'Порядок в очереди',
  'targetDate': 'Целевая дата',
  'unit': 'Единица прогресса',
  'readingTime': 'Время чтения / прослушивания',
  'rereadCount': 'Счётчик перечитываний',
  'notes': 'Впечатления',
};

String libraryState(LibraryEntry entry) => switch (entry.state) {
  'pending' => 'Сохранена локально',
  'conflict' => 'Конфликт изменений',
  'error' => 'Не удалось сохранить',
  'removed' => 'Архивная карточка',
  _ => 'В библиотеке',
};

class LibraryMetadataEditor extends StatefulWidget {
  final LibraryItem item;
  final LibraryEntry? entry;
  final Future<void> Function(Map<String, dynamic>) onSave;
  final String saveLabel;

  /// Shown above the form, for example why a status was chosen.
  final String? notice;
  final Future<String?> Function()? onPickCover, onSearchCover;
  final Map<String, List<String>> suggestions;
  final List<LibraryEntry> seriesEntries;
  final Map<String, dynamic>? collection;
  final List<Map<String, dynamic>> collections;
  final Map<String, String> syncPolicy;
  final Future<void> Function(Map<String, String>)? onSavePolicy;
  final String? Function(String)? coverResolver;
  final Future<bool> Function()? onDelete;
  final Set<String> lockedFields;
  const LibraryMetadataEditor({
    super.key,
    required this.item,
    required this.onSave,
    this.entry,
    this.saveLabel = 'Сохранить',
    this.notice,
    this.onPickCover,
    this.onSearchCover,
    this.suggestions = const {},
    this.seriesEntries = const [],
    this.collection,
    this.collections = const [],
    this.syncPolicy = const {},
    this.onSavePolicy,
    this.coverResolver,
    this.onDelete,
    this.lockedFields = const {},
  });
  @override
  State<LibraryMetadataEditor> createState() => _LibraryMetadataEditorState();
}

class _LibraryMetadataEditorState extends State<LibraryMetadataEditor> {
  final form = GlobalKey<FormState>();
  final controllers = <String, TextEditingController>{};
  final focusNodes = <String, FocusNode>{};
  late final policy = Map<String, String>.from(widget.syncPolicy);
  late final fields = {
    for (final field in widget.item.fields) field.key: field,
  };
  late final values = Map<String, dynamic>.from(widget.item.values);
  bool saving = false;
  late final Map<String, String> _opened;
  Map<String, String> get _typed => {
    for (final e in controllers.entries)
      // Filled in along with the series name, which is compared itself.
      if (e.key != 'pepehub_series_id' && e.value.text.isNotEmpty)
        e.key: e.value.text,
  };
  bool get _changed =>
      !mapEquals(_typed, _opened) || !mapEquals(policy, widget.syncPolicy);
  int editGeneration = 0;
  String? error;
  final seriesGroups = <String, List<LibrarySeriesGroup>>{};
  String? selectedSeriesKey;
  String? _propertyKey(String field) =>
      fields.values.where((f) => f.field == field).firstOrNull?.key;
  String get seriesName =>
      controllers[_propertyKey('series')]?.text.trim() ?? '';
  LibrarySeriesGroup? get matchedSeries {
    final matches = seriesGroups[seriesTextKey(seriesName)] ?? const [];
    return matches.where((g) => g.key == selectedSeriesKey).firstOrNull ??
        (matches.length == 1 ? matches.single : null);
  }

  Map<String, String> get currentStatuses => libraryItemStatuses(
    widget.item.withValues({...widget.item.values, 'series': seriesName}),
  );
  bool get personal =>
      widget.item.fields == personalLibraryFields ||
      widget.item.fields.any((f) => f.key == 'title' && f.field == 'title') &&
          widget.item.path.isEmpty;
  bool get editable =>
      personal || widget.entry == null || widget.entry!.state == 'synced';
  Map<String, dynamic>? get selectedCollection {
    final key = fields.values
        .where((f) => f.field == 'libraryType')
        .firstOrNull
        ?.key;
    final id = controllers[key]?.text;
    return widget.collections.where((c) => c['id'] == id).firstOrNull ??
        widget.collection;
  }

  @override
  void initState() {
    super.initState();
    if (personal && widget.item.mediaType == 'audiobook') {
      values.putIfAbsent('narrator', () => <String>[]);
    }
    for (final key in values.keys) {
      controllers[key] = TextEditingController(
        text: _fieldText(key, values[key]),
      );
    }
    if (widget.collection?['statuses'] is Map) {
      final key = fields.values
          .where((f) => f.field == 'status')
          .firstOrNull
          ?.key;
      if (key != null) {
        controllers[key]!.text = exportLibraryStatus(
          values[key],
          widget.collection,
        );
      }
    }
    if (personal) {
      final key = fields.values
          .where((f) => f.field == 'status')
          .firstOrNull
          ?.key;
      if (key != null && !currentStatuses.containsKey(controllers[key]!.text)) {
        controllers[key]!.text = 'finished';
      }
      for (final group in groupLibrarySeries(
        widget.seriesEntries
            .where(
              (e) => isSeriesCatalogItem(e.item) && !isLibraryDeleted(e.item),
            )
            .toList(),
      )) {
        if (group.name.isNotEmpty) {
          (seriesGroups[seriesTextKey(group.name)] ??= []).add(group);
        }
      }
      selectedSeriesKey = librarySeriesKey(widget.item);
      controllers[_propertyKey('series')]?.addListener(_seriesChanged);
    }
    _opened = _typed;
  }

  void _seriesChanged() {
    if (!personal || widget.lockedFields.contains('series')) return;
    final group = matchedSeries;
    final id =
        group?.entries.first.item.values['pepehub_series_id'] ??
        (seriesTextKey(seriesName) == seriesTextKey(widget.item.value('series'))
            ? widget.item.values['pepehub_series_id']
            : null);
    (controllers['pepehub_series_id'] ??= TextEditingController()).text =
        id is String ? id : '';
    setState(() {});
  }

  Future<void> _chooseSeries() async {
    final matches = seriesGroups[seriesTextKey(seriesName)] ?? const [];
    final selected = await showDialog<LibrarySeriesGroup>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Выбрать цикл'),
        content: SizedBox(
          width: 440,
          height: dialogBodyHeight(context, 320),
          child: ListView.builder(
            itemCount: matches.length,
            itemBuilder: (context, index) {
              final group = matches[index];
              return ListTile(
                title: Text(group.name),
                subtitle: Text(
                  '${group.entries.first.item.authors} · томов: ${group.entries.length}',
                ),
                onTap: () => Navigator.pop(context, group),
              );
            },
          ),
        ),
      ),
    );
    if (selected == null || !mounted) return;
    selectedSeriesKey = selected.key;
    controllers[_propertyKey('series')]!.text = selected.name;
    _seriesChanged();
  }

  Future<void> _borrowSeriesMetadata(LibrarySeriesGroup group) async {
    final proposal = commonLibrarySeriesMetadata(group, widget.item);
    final chosen = <String>{};
    for (final field in proposal.keys) {
      final key = _propertyKey(field) ?? field;
      final current = _parse(key, controllers[key]?.text ?? '');
      if (current == null ||
          current == '' ||
          current is List && current.isEmpty) {
        chosen.add(field);
      }
    }
    String label(String key) =>
        libraryLabels[key] ??
        const {
          'language': 'Язык',
          'publisher': 'Издательство',
          'tags': 'Теги',
        }[key] ??
        key;
    String text(Object? value) =>
        value is List ? value.join(', ') : '${value ?? ''}';
    final apply = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('Данные из других книг цикла'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '«${group.name}». Выберите поля для заполнения. Уже заполненные поля не отмечены; различающиеся данные других томов не предлагаются.',
                  ),
                  for (final entry in proposal.entries)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(label(entry.key)),
                      subtitle: Text(text(entry.value)),
                      value: chosen.contains(entry.key),
                      onChanged: (value) => update(() {
                        value == true
                            ? chosen.add(entry.key)
                            : chosen.remove(entry.key);
                      }),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: chosen.isEmpty
                  ? null
                  : () => Navigator.pop(context, true),
              child: const Text('Заполнить выбранные поля'),
            ),
          ],
        ),
      ),
    );
    if (apply != true || !mounted) return;
    setState(() {
      for (final field in chosen) {
        final key = _propertyKey(field) ?? field;
        final value = proposal[field];
        values[key] = value;
        (controllers[key] ??= TextEditingController()).text = value is List
            ? jsonEncode(value)
            : '$value';
      }
      editGeneration++;
    });
  }

  Widget _seriesProposal() {
    if (!personal || widget.lockedFields.contains('series')) {
      return const SizedBox.shrink();
    }
    final matches = seriesGroups[seriesTextKey(seriesName)] ?? const [];
    if (matches.isEmpty) return const SizedBox.shrink();
    final group = matchedSeries;
    if (group == null) {
      return TextButton.icon(
        onPressed: saving ? null : _chooseSeries,
        icon: const Icon(Icons.library_books_outlined),
        label: const Text('Найдено несколько циклов — выбрать нужный'),
      );
    }
    if (commonLibrarySeriesMetadata(group, widget.item).isEmpty) {
      return const SizedBox.shrink();
    }
    return TextButton.icon(
      onPressed: saving ? null : () => _borrowSeriesMetadata(group),
      icon: const Icon(Icons.auto_fix_high_outlined),
      label: const Text('Взять данные из других книг цикла…'),
    );
  }

  @override
  void dispose() {
    controllers[_propertyKey('series')]?.removeListener(_seriesChanged);
    for (final controller in controllers.values) {
      controller.dispose();
    }
    for (final node in focusNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  String _fieldText(String key, dynamic value) {
    if (value is String &&
        value.length > 10 &&
        [
          'startDate',
          'endDate',
          'targetDate',
        ].contains(fields[key]?.field ?? key)) {
      // The time of day is kept unless the date is changed, but not shown.
      final date = DateTime.tryParse(value)?.toLocal();
      if (date != null) {
        return '${date.year.toString().padLeft(4, '0')}-'
            '${date.month.toString().padLeft(2, '0')}-'
            '${date.day.toString().padLeft(2, '0')}';
      }
    }
    return value is List && value.every((v) => v is String)
        ? value.join(', ')
        : metadataText(value);
  }

  dynamic _parse(String key, String text) {
    if (text == _fieldText(key, widget.item.values[key])) {
      return widget.item.values[key];
    }
    if (text.trim().isEmpty) return null;
    final original = values[key], kind = fields[key]?.kind;
    if (kind == 'list' ||
        [
          'author',
          'genre',
          'tags',
          'narrator',
        ].contains(fields[key]?.field ?? key) ||
        (original is List && original.every((v) => v is String))) {
      if (text.trimLeft().startsWith('[')) {
        final parsed = jsonDecode(text);
        if (parsed is! List) {
          throw const FormatException('Введите имена через запятую');
        }
        return parsed;
      }
      return text
          .split(RegExp(r'[,;\n]'))
          .map((v) => v.trim())
          .where((v) => v.isNotEmpty)
          .toList();
    }
    if (original is Map ||
        original is List ||
        original is bool ||
        kind == 'json' ||
        (kind == 'list' && original is! String)) {
      final parsed = jsonDecode(text);
      if ((original is List || kind == 'list') && parsed is! List) {
        throw const FormatException(
          'Укажите список в JSON, например ["Автор"]',
        );
      }
      if (original is Map && parsed is! Map) {
        throw const FormatException('Укажите объект JSON');
      }
      if (original is bool && parsed is! bool) {
        throw const FormatException('Укажите true или false');
      }
      return parsed;
    }
    if (original is num ||
        (kind == 'number' && original is! String) ||
        ['total', 'progress', 'seriesIndex'].contains(fields[key]?.field)) {
      final number = num.tryParse(text.replaceAll(',', '.'));
      if (number == null || !number.isFinite) {
        throw const FormatException('Введите число');
      }
      return number;
    }
    return text;
  }

  Future<void> _save() async {
    if (saving || !editable) return;
    if (!form.currentState!.validate()) return;
    setState(() {
      saving = true;
      error = null;
    });
    try {
      final next = {
        for (final entry in controllers.entries)
          entry.key: _parse(entry.key, entry.value.text),
      };
      dynamic property(String field) =>
          next[fields.values.where((f) => f.field == field).firstOrNull?.key];
      final start = DateTime.tryParse('${property('startDate')}');
      final end = DateTime.tryParse('${property('endDate')}');
      if (start != null && end != null && end.isBefore(start)) {
        throw const FormatException('Дата завершения раньше даты начала');
      }
      final total = num.tryParse('${property('total')}');
      final progress = num.tryParse('${property('progress')}');
      if (total != null && total > 0 && progress != null && progress > total) {
        throw const FormatException('Прогресс больше общего объёма');
      }
      await widget.onSavePolicy?.call(policy);
      await widget.onSave(next);
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) setState(() => error = describeError(e));
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> _suggestTitle() async {
    final proposal = suggestAudioTitle(widget.item.title);
    if (proposal == null) return;
    final chosen = proposal.keys.toSet();
    final apply = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('Разобрать название'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Предложение по имени файла. Проверьте автора, часть и чтеца перед применением.',
                ),
                for (final entry in proposal.entries)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(libraryLabels[entry.key] ?? 'Чтец'),
                    subtitle: Text(
                      entry.value is List
                          ? (entry.value as List).join(', ')
                          : '${entry.value}',
                    ),
                    value: chosen.contains(entry.key),
                    onChanged: (value) => update(() {
                      if (value == true) {
                        chosen.add(entry.key);
                      } else {
                        chosen.remove(entry.key);
                      }
                    }),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Применить'),
            ),
          ],
        ),
      ),
    );
    if (apply != true || !mounted) return;
    setState(() {
      for (final field in chosen) {
        final key =
            fields.values.where((f) => f.field == field).firstOrNull?.key ??
            field;
        final value = proposal[field];
        values[key] = value;
        (controllers[key] ??= TextEditingController()).text = value is List
            ? jsonEncode(value)
            : '$value';
      }
      editGeneration++;
    });
  }

  Widget _policyPanel() => ShelfPanel(
    child: ExpansionTile(
      title: const Text('Автообновление из приложения'),
      subtitle: const Text('Статус, прогресс и ручные правки'),
      childrenPadding: const EdgeInsets.all(16),
      children: [
        const Text(
          'Авто обновляет данные, заполненные приложением. Ручные изменения сохраняются. Для связанных карточек можно явно выбрать источник.',
        ),
        const SizedBox(height: 12),
        for (final field in [
          'status',
          'progress',
          'startDate',
          'endDate',
          'readingTime',
          'author',
          'genre',
          'series',
        ])
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: DropdownButtonFormField<String>(
              initialValue: policy[field] ?? 'auto',
              isExpanded: true,
              decoration: InputDecoration(
                labelText: field == 'progress'
                    ? 'Прогресс, объём и единицы'
                    : libraryLabels[field],
              ),
              items: const [
                DropdownMenuItem(
                  value: 'auto',
                  child: Text('Авто · сохранять мои правки'),
                ),
                DropdownMenuItem(
                  value: 'local',
                  child: Text('Обновлять из приложения'),
                ),
                DropdownMenuItem(
                  value: 'obsidian',
                  child: Text('Сохранять ручное значение'),
                ),
              ],
              onChanged: !editable || saving
                  ? null
                  : (value) {
                      policy[field] = value!;
                      if (field == 'progress') {
                        policy['total'] = value;
                        policy['unit'] = value;
                      }
                    },
            ),
          ),
      ],
    ),
  );

  Future<void> _addProperty() async {
    var name = '';
    final key = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Дополнительное свойство'),
        content: TextField(
          onChanged: (value) => name = value,
          decoration: const InputDecoration(labelText: 'Название свойства'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, name.trim()),
            child: const Text('Добавить'),
          ),
        ],
      ),
    );
    if (key == null || key.isEmpty || !mounted) return;
    if (['pepehub_id', '__proto__', 'constructor', 'prototype'].contains(key) ||
        key.length > 200) {
      setState(() => error = 'Это имя свойства недоступно.');
      return;
    }
    setState(() {
      values.putIfAbsent(key, () => null);
      controllers.putIfAbsent(key, () => TextEditingController());
    });
  }

  String? _validate(String key, String? text) {
    try {
      final parsed = _parse(key, text ?? '');
      final field = fields[key]?.field ?? key;
      if (field == 'rereadCount' &&
          parsed != null &&
          (parsed is! num ||
              !parsed.isFinite ||
              parsed < 0 ||
              parsed > 99999 ||
              parsed != parsed.round())) {
        return 'Введите целое число от 0 до 99999';
      }
      if (field == 'title' && '${parsed ?? ''}'.trim().isEmpty) {
        return 'Укажите название';
      }
      if (['startDate', 'endDate', 'targetDate'].contains(field) &&
          parsed != null &&
          DateTime.tryParse('$parsed') == null) {
        return 'Выберите дату';
      }
      if (parsed is num &&
          ['progress', 'total', 'rating', 'seriesIndex'].contains(field) &&
          parsed < 0) {
        return 'Укажите число не меньше нуля';
      }
      return null;
    } catch (_) {
      return 'Проверьте значение';
    }
  }

  Future<void> _date(String key) async {
    final value =
        DateTime.tryParse(controllers[key]!.text)?.toLocal() ?? DateTime.now();
    final selected = await showDatePicker(
      context: context,
      initialDate: value.isBefore(DateTime(1900))
          ? DateTime(1900)
          : value.isAfter(DateTime(2200))
          ? DateTime(2200)
          : value,
      firstDate: DateTime(1900),
      lastDate: DateTime(2200),
    );
    if (selected != null && mounted) {
      setState(
        () => controllers[key]!.text =
            '${selected.year}-${selected.month.toString().padLeft(2, '0')}-${selected.day.toString().padLeft(2, '0')}',
      );
    }
  }

  Future<void> _audioPercent(String key) async {
    final totalKey = fields.values
        .where((f) => f.field == 'total')
        .firstOrNull
        ?.key;
    final total = num.tryParse(controllers[totalKey]?.text ?? '');
    if (total == null || !total.isFinite || total <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Сначала укажите общую длительность аудиокниги.'),
        ),
      );
      return;
    }
    final controller = TextEditingController(
      text:
          '${(((num.tryParse(controllers[key]!.text) ?? 0) / total) * 100).clamp(0, 100).round()}',
    );
    final formKey = GlobalKey<FormState>();
    final percent = await showDialog<num>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('Сколько прослушано?'),
          content: Form(
            key: formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: controller,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Процент аудиокниги',
                    suffixText: '%',
                  ),
                  onChanged: (_) => update(() {}),
                  validator: (text) {
                    final n = num.tryParse((text ?? '').replaceAll(',', '.'));
                    return n == null || !n.isFinite || n < 0 || n > 100
                        ? 'Укажите от 0 до 100'
                        : null;
                  },
                ),
                Slider(
                  value:
                      (double.tryParse(controller.text.replaceAll(',', '.')) ??
                              0)
                          .clamp(0, 100),
                  min: 0,
                  max: 100,
                  divisions: 1000,
                  onChanged: (value) =>
                      update(() => controller.text = value.toStringAsFixed(1)),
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
              onPressed: () {
                if (formKey.currentState!.validate()) {
                  Navigator.pop(
                    context,
                    num.parse(controller.text.replaceAll(',', '.')),
                  );
                }
              },
              child: const Text('Применить'),
            ),
          ],
        ),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 300));
    controller.dispose();
    if (percent != null && mounted) {
      controllers[key]!.text = '${total * percent / 100}';
    }
  }

  Future<void> _rating(String key) async {
    final selected = await showDialog<int>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Выбрать оценку'),
        content: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (var score = 0; score <= 10; score++)
              ActionChip(
                label: Text('$score'),
                onPressed: () => Navigator.pop(context, score),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Отмена'),
          ),
        ],
      ),
    );
    if (selected != null && mounted) {
      setState(() => controllers[key]!.text = '$selected');
    }
  }

  Widget _field(String key) {
    final semantic = fields[key]?.field ?? key;
    final unitKey = fields.values
        .where((f) => f.field == 'unit')
        .firstOrNull
        ?.key;
    final unit = controllers[unitKey]?.text ?? 'minutes';
    final timedAudio =
        widget.item.mediaType == 'audiobook' &&
        ['minutes', 'hours'].contains(unit);
    if (timedAudio && semantic == 'unit') return const SizedBox.shrink();
    if (timedAudio && ['total', 'progress'].contains(semantic)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LibraryDurationInput(
            key: ValueKey('duration:$key:$unit:$editGeneration'),
            controller: controllers[key]!,
            label: semantic == 'total'
                ? 'Общая длительность аудиокниги'
                : 'Прослушано',
            unit: unit,
            enabled: editable && !saving,
          ),
          if (semantic == 'progress')
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: OutlinedButton.icon(
                onPressed: editable && !saving
                    ? () => _audioPercent(key)
                    : null,
                icon: const Icon(Icons.percent),
                label: const Text('Указать прослушанный процент'),
              ),
            ),
        ],
      );
    }
    if (personal && semantic == 'libraryType') {
      return const SizedBox.shrink();
    }
    final label =
        libraryLabels[semantic] ??
        {
          'language': 'Язык',
          'publisher': 'Издательство',
          'tags': 'Теги',
        }[key] ??
        key;
    final enabled =
        editable && !saving && !widget.lockedFields.contains(semantic);
    final suggestions = semantic == 'series' && personal
        ? metadataStrings([
            ...widget.suggestions[semantic] ?? const <String>[],
            for (final groups in seriesGroups.values)
              for (final group in groups) group.name,
          ])
        : widget.suggestions[semantic] ?? const <String>[];
    if (['author', 'genre', 'tags', 'narrator'].contains(semantic)) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: MetadataTokensField(
          key: ValueKey('tokens:$key:$editGeneration'),
          controller: controllers[key]!,
          initial: _parse(key, controllers[key]!.text),
          label: label,
          suggestions: suggestions,
          enabled: enabled,
        ),
      );
    }
    if (semantic == 'status' ||
        semantic == 'unit' ||
        semantic == 'format' ||
        semantic == 'libraryType') {
      final statuses = personal
          ? currentStatuses
          : libraryStatuses(selectedCollection);
      final options = <String>{
        if (controllers[key]!.text.isNotEmpty) controllers[key]!.text,
        ...suggestions.map(
          (s) => semantic == 'status'
              ? (personal
                    ? canonicalLibraryStatus(s)
                    : statuses[canonicalLibraryStatus(s)] ?? s)
              : s,
        ),
        if (semantic == 'status') ...personal ? statuses.keys : statuses.values,
        if (semantic == 'unit')
          ...((selectedCollection?['progressUnits'] as List?)?.cast<String>() ??
                  ['pages', 'minutes', 'hours', 'characters'])
              .where(
                (unit) =>
                    widget.item.mediaType != 'audiobook' ||
                    ['minutes', 'hours'].contains(unit),
              ),
        if (semantic == 'format') ...['E-book', 'Audiobook', 'Paper'],
        if (semantic == 'libraryType')
          ...widget.collections
              .where(
                (c) =>
                    c['mediaType'] == widget.item.mediaType ||
                    c['id'] == 'book',
              )
              .map((c) => '${c['id']}'),
      };
      if (personal && semantic == 'status') {
        options.removeWhere((status) => !statuses.containsKey(status));
      }
      const unitLabels = {
        'pages': 'Страницы',
        'minutes': 'Минуты',
        'hours': 'Часы',
        'percent': 'Проценты',
        'characters': 'Символы',
      };
      return Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: DropdownButtonFormField<String>(
          key: ValueKey('choice:$key:${controllers[key]!.text}'),
          initialValue: !options.contains(controllers[key]!.text)
              ? null
              : controllers[key]!.text,
          isExpanded: true,
          decoration: InputDecoration(labelText: label),
          validator: personal && semantic == 'status'
              ? (_) => currentStatuses.containsKey(controllers[key]!.text)
                    ? null
                    : 'Выберите статус; непрочитанному тому нужен цикл'
              : null,
          items: [
            for (final value in options)
              DropdownMenuItem(
                value: value,
                child: Text(
                  semantic == 'unit'
                      ? unitLabels[value] ?? value
                      : statuses[canonicalLibraryStatus(value)] ?? value,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: !enabled
              ? null
              : (value) {
                  final old = statuses;
                  final previous = controllers[key]!.text;
                  controllers[key]!.text = value ?? '';
                  String? propertyKey(String field) => fields.values
                      .where((f) => f.field == field)
                      .firstOrNull
                      ?.key;
                  if (semantic == 'status') {
                    final canonical =
                        statuses.entries
                            .where((e) => e.value == value)
                            .firstOrNull
                            ?.key ??
                        canonicalLibraryStatus(value);
                    if (canonical == 'finished' || canonical == 'active') {
                      final dateKey = propertyKey(
                        canonical == 'finished' ? 'endDate' : 'startDate',
                      );
                      if (dateKey != null &&
                          controllers[dateKey]!.text.isEmpty) {
                        final now = DateTime.now();
                        controllers[dateKey]!.text =
                            '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
                      }
                    }
                    if (canonical == 'finished') {
                      final totalKey = propertyKey('total'),
                          progressKey = propertyKey('progress');
                      if (totalKey != null &&
                          progressKey != null &&
                          controllers[totalKey]!.text.isNotEmpty) {
                        controllers[progressKey]!.text =
                            controllers[totalKey]!.text;
                      }
                    }
                    setState(() {});
                  }
                  if (semantic == 'unit' && previous != value) {
                    final totalKey = propertyKey('total'),
                        progressKey = propertyKey('progress');
                    final total = num.tryParse(
                      controllers[totalKey]?.text ?? '',
                    );
                    for (final target in [
                      totalKey,
                      progressKey,
                    ].whereType<String>()) {
                      final amount = num.tryParse(controllers[target]!.text);
                      if (amount == null) continue;
                      final factor = previous == 'minutes' && value == 'hours'
                          ? 1 / 60
                          : previous == 'hours' && value == 'minutes'
                          ? 60
                          : value == 'percent' && total != null && total > 0
                          ? 100 / total
                          : null;
                      if (factor != null) {
                        controllers[target]!.text =
                            '${(amount * factor * 100).round() / 100}';
                      }
                    }
                    setState(() {});
                  }
                  if (semantic == 'libraryType') {
                    final statusKey = fields.values
                        .where((f) => f.field == 'status')
                        .firstOrNull
                        ?.key;
                    if (statusKey != null) {
                      final text = controllers[statusKey]!.text;
                      final canonical =
                          old.entries
                              .where((e) => e.value == text)
                              .firstOrNull
                              ?.key ??
                          canonicalLibraryStatus(text);
                      controllers[statusKey]!.text =
                          libraryStatuses(selectedCollection)[canonical] ??
                          text;
                    }
                    setState(() {});
                  }
                },
        ),
      );
    }
    final numeric =
        fields[key]?.kind == 'number' ||
        values[key] is num ||
        ['total', 'progress', 'seriesIndex'].contains(semantic);
    final isDate = ['startDate', 'endDate', 'targetDate'].contains(semantic);
    final decoration = InputDecoration(
      labelText: label,
      helperMaxLines: 3,
      helperText: semantic == 'total' || semantic == 'progress'
          ? 'В выбранных единицах объёма'
          : semantic == 'readingTime'
          ? 'Фактическое время, ЧЧ:ММ:СС'
          : null,
      suffixIcon: isDate
          ? IconButton(
              tooltip: 'Выбрать дату',
              onPressed: enabled ? () => _date(key) : null,
              icon: const Icon(Icons.calendar_today_outlined),
            )
          : semantic == 'rating'
          ? IconButton(
              tooltip: 'Выбрать оценку',
              onPressed: enabled ? () => _rating(key) : null,
              icon: const Icon(Icons.star_outline_rounded),
            )
          : semantic == 'cover' && widget.onPickCover != null
          ? IconButton(
              tooltip: 'Выбрать файл обложки',
              icon: const Icon(Icons.image_outlined),
              onPressed: !enabled
                  ? null
                  : () async {
                      try {
                        final selected = await widget.onPickCover!();
                        if (selected != null && mounted) {
                          setState(() => controllers[key]!.text = selected);
                        }
                      } catch (e) {
                        if (mounted) setState(() => error = describeError(e));
                      }
                    },
            )
          : null,
    );
    Widget input(
      TextEditingController controller,
      FocusNode? node,
      VoidCallback? submit,
    ) => TextFormField(
      key: ValueKey('metadata:$key'),
      controller: controller,
      focusNode: node,
      enabled: enabled,
      minLines: 1,
      maxLines: numeric || isDate || suggestions.isNotEmpty
          ? 1
          : semantic == 'title'
          ? 2
          : 5,
      keyboardType: numeric
          ? const TextInputType.numberWithOptions(decimal: true)
          : null,
      decoration: decoration,
      validator: (text) => _validate(key, text),
      onChanged: semantic == 'cover' ? (_) => setState(() {}) : null,
      onFieldSubmitted: submit == null ? null : (_) => submit(),
    );
    final field = suggestions.isEmpty
        ? input(controllers[key]!, null, null)
        : RawAutocomplete<String>(
            textEditingController: controllers[key],
            focusNode: focusNodes.putIfAbsent(key, () => FocusNode()),
            optionsBuilder: (value) => suggestions
                .where(
                  (s) => s.toLowerCase().contains(value.text.toLowerCase()),
                )
                .take(8),
            fieldViewBuilder: (context, controller, node, submit) =>
                input(controller, node, submit),
            optionsViewBuilder: (context, onSelected, options) => Align(
              alignment: Alignment.topLeft,
              child: Material(
                elevation: 6,
                borderRadius: BorderRadius.circular(16),
                clipBehavior: Clip.antiAlias,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: (MediaQuery.sizeOf(context).width - 96).clamp(
                      160,
                      420,
                    ),
                    maxHeight: 240,
                  ),
                  child: ListView(
                    shrinkWrap: true,
                    padding: EdgeInsets.zero,
                    children: [
                      for (final option in options)
                        ListTile(
                          title: Text(option),
                          onTap: () => onSelected(option),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          );
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          field,
          if (semantic == 'series') _seriesProposal(),
          if (semantic == 'cover') _coverPreview(key),
          if (semantic == 'cover' && widget.onSearchCover != null)
            TextButton.icon(
              onPressed: enabled
                  ? () async {
                      final cover = await widget.onSearchCover!();
                      if (cover != null && mounted) {
                        setState(() => controllers[key]!.text = cover);
                      }
                    }
                  : null,
              icon: const Icon(Icons.travel_explore),
              label: const Text('Найти обложку в интернете'),
            ),
        ],
      ),
    );
  }

  Widget _coverPreview(String key) {
    final reference = controllers[key]!.text;
    final path = widget.coverResolver?.call(reference);
    final remote = Uri.tryParse(reference);
    final Widget? picture = path != null
        ? Image.file(
            File(path),
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined),
          )
        : remote?.scheme == 'https'
        ? Image.network(
            reference,
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined),
          )
        : null;
    if (picture == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Align(
        alignment: Alignment.centerLeft,
        child: SizedBox(width: 88, height: 120, child: picture),
      ),
    );
  }

  Widget _fieldsPanel(String title, IconData icon, Iterable<String> keys) =>
      ShelfPanel(
        padding: const EdgeInsets.all(22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(icon, size: 18, color: ShelfPalette.of(context).accent),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 24),
            for (final key in keys) _field(key),
          ],
        ),
      );
  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    const progressFields = {
      'status',
      'total',
      'progress',
      'rating',
      'startDate',
      'endDate',
      'season',
      'episode',
      'queueOrder',
      'targetDate',
      'unit',
      'readingTime',
      'rereadCount',
    };
    const editionFields = {'format', 'language', 'publisher', 'tags'};
    final main = controllers.keys
        .where(
          (key) =>
              !editionFields.contains(fields[key]?.field ?? key) &&
              ((fields.containsKey(key) &&
                      !progressFields.contains(fields[key]!.field)) ||
                  ['narrator', 'notes'].contains(key)),
        )
        .toList();
    // Put the people together, before the genre and series, even in old cards
    // where descriptive properties were appended at the end of the schema.
    final narrator = main
        .where((key) => (fields[key]?.field ?? key) == 'narrator')
        .firstOrNull;
    if (narrator != null) {
      main.remove(narrator);
      final author = main.indexWhere((key) => fields[key]?.field == 'author');
      main.insert(author < 0 ? main.length : author + 1, narrator);
    }
    final progress = controllers.keys.where(
      (key) => progressFields.contains(fields[key]?.field),
    );
    final extra = controllers.keys.where(
      (key) =>
          (editionFields.contains(fields[key]?.field ?? key) ||
              !fields.containsKey(key)) &&
          !key.startsWith('pepehub_') &&
          !['narrator', 'notes', 'embeddedMetadata'].contains(key),
    );
    return LeaveGuard(
      changed: () => !saving && editable && _changed,
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            widget.entry == null
                ? 'Добавление ${widget.item.mediaType == 'audiobook' ? 'аудиокниги' : 'книги'}'
                : 'Метаданные книги',
          ),
          actions: [
            if (widget.onDelete != null)
              IconButton(
                tooltip: 'Удалить…',
                icon: const Icon(Icons.delete_outline),
                onPressed: saving
                    ? null
                    : () async {
                        if (await widget.onDelete!() && context.mounted) {
                          Navigator.pop(context);
                        }
                      },
              ),
          ],
        ),
        bottomNavigationBar: AudioPlayerFooter(
          child: editable
              ? SafeArea(
                  child: Container(
                    decoration: BoxDecoration(
                      color: palette.panel,
                      border: Border(top: BorderSide(color: palette.line)),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 14,
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton(
                          onPressed: saving
                              ? null
                              : () => Navigator.pop(context),
                          child: const Text('Отмена'),
                        ),
                        const SizedBox(width: 12),
                        Flexible(
                          child: FilledButton.icon(
                            onPressed: saving ? null : _save,
                            icon: saving
                                ? const SizedBox(
                                    width: 15,
                                    height: 15,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.check_rounded, size: 17),
                            label: Text(
                              saving ? 'Сохранение…' : widget.saveLabel,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : null,
        ),
        body: Form(
          key: form,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1120),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (widget.notice != null)
                      Container(
                        key: const ValueKey('editor-notice'),
                        margin: const EdgeInsets.only(bottom: 18),
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: palette.raised,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(widget.notice!),
                      ),
                    Text(
                      widget.item.mediaType == 'audiobook'
                          ? 'Аудиокнига'
                          : 'Книга',
                      style: TextStyle(fontSize: 11, color: palette.muted),
                    ),
                    const SizedBox(height: 9),
                    ValueListenableBuilder<TextEditingValue>(
                      valueListenable:
                          controllers[fields.values
                              .where((f) => f.field == 'title')
                              .firstOrNull
                              ?.key] ??
                          controllers.values.first,
                      builder: (context, value, _) => Text(
                        value.text.isEmpty
                            ? (widget.item.mediaType == 'audiobook'
                                  ? 'Новая аудиокнига'
                                  : 'Новая книга')
                            : value.text,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                    if (editable &&
                        widget.item.mediaType == 'audiobook' &&
                        suggestAudioTitle(widget.item.title) != null)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          onPressed: saving ? null : _suggestTitle,
                          icon: const Icon(Icons.auto_fix_high_outlined),
                          label: const Text('Разобрать имя файла'),
                        ),
                      ),
                    if (widget.item.authors.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 7),
                        child: Text(
                          widget.item.authors,
                          style: TextStyle(color: palette.muted),
                        ),
                      ),
                    if (widget.entry != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        child: Row(
                          children: [
                            Icon(
                              Icons.local_library_outlined,
                              size: 15,
                              color: palette.accent,
                            ),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                libraryState(widget.entry!),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: palette.muted,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (widget.entry?.message != null)
                      Text(widget.entry!.message!),
                    const SizedBox(height: 10),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final primary = _fieldsPanel(
                          'Основное',
                          Icons.auto_stories_outlined,
                          main,
                        );
                        final activity = _fieldsPanel(
                          'Чтение и прослушивание',
                          Icons.schedule_outlined,
                          progress,
                        );
                        if (constraints.maxWidth < 780) {
                          return Column(
                            children: [
                              primary,
                              const SizedBox(height: 20),
                              activity,
                            ],
                          );
                        }
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: primary),
                            const SizedBox(width: 20),
                            Expanded(child: activity),
                          ],
                        );
                      },
                    ),
                    if (widget.onSavePolicy != null) ...[
                      const SizedBox(height: 20),
                      _policyPanel(),
                    ],
                    if (extra.isNotEmpty) ...[
                      const SizedBox(height: 20),
                      ExpansionTile(
                        title: const Text('Дополнительные свойства'),
                        children: [
                          _fieldsPanel(
                            'Сведения об издании',
                            Icons.tune_rounded,
                            extra,
                          ),
                        ],
                      ),
                    ],
                    if (editable)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          child: TextButton.icon(
                            onPressed: saving ? null : _addProperty,
                            icon: const Icon(Icons.add, size: 17),
                            label: const Text('Добавить свойство'),
                          ),
                        ),
                      ),
                    if (error != null)
                      Text(
                        error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    const SizedBox(height: 10),
                    ShelfPanel(
                      child: ExpansionTile(
                        title: Text(
                          'Источник и служебные данные',
                          style: TextStyle(fontSize: 12, color: palette.muted),
                        ),
                        childrenPadding: const EdgeInsets.fromLTRB(
                          20,
                          0,
                          20,
                          18,
                        ),
                        expandedAlignment: Alignment.centerLeft,
                        children: [
                          for (final field in fields.values)
                            Text(
                              '${libraryLabels[field.field] ?? field.field}: ${field.key}',
                              style: TextStyle(
                                fontSize: 11,
                                color: palette.muted,
                              ),
                            ),
                          if (widget.item.path.isNotEmpty)
                            SelectableText(
                              widget.item.path,
                              style: TextStyle(
                                fontSize: 11,
                                color: palette.muted,
                              ),
                            ),
                          const SizedBox(height: 8),
                          SelectableText(
                            'ID: ${widget.item.id}',
                            style: TextStyle(
                              fontSize: 11,
                              color: palette.muted,
                            ),
                          ),
                          if (widget.item.modifiedAt > 0)
                            Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Text(
                                'Изменено: ${DateTime.fromMillisecondsSinceEpoch(widget.item.modifiedAt).toLocal()}',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: palette.muted,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
