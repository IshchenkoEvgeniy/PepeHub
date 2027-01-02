import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../data/repository.dart';
import 'shelf_components.dart';

/// Everything the bottom bar and the rail can show: the sections and a few
/// pages that are otherwise reached through a section.
enum PepeNavItem {
  books('Книги', Icons.menu_book_outlined, Icons.menu_book),
  audio('Аудиокниги', Icons.headphones_outlined, Icons.headphones),
  video('Медиа', Icons.perm_media_outlined, Icons.perm_media),
  music('Музыка', Icons.library_music_outlined, Icons.library_music),
  library('Библиотека', Icons.local_library_outlined, Icons.local_library),
  recommendations('Рекомендации', Icons.star_outline, Icons.star_rounded),
  statistics('Статистика', Icons.bar_chart_outlined, Icons.bar_chart_rounded),
  pets('Питомник', Icons.pets_outlined, Icons.pets),
  notes('Заметки', Icons.edit_note_outlined, Icons.edit_note),
  vocabulary('Словарь', Icons.style_outlined, Icons.style),
  settings('Настройки', Icons.tune_outlined, Icons.tune_rounded);

  final String label;
  final IconData icon, selectedIcon;
  const PepeNavItem(this.label, this.icon, this.selectedIcon);

  /// The section this entry switches to; null for pages opened on top.
  PepeSection? get section => switch (this) {
    books => PepeSection.books,
    audio => PepeSection.audio,
    video => PepeSection.video,
    music => PepeSection.music,
    library => PepeSection.library,
    recommendations => PepeSection.recommendations,
    statistics => PepeSection.statistics,
    pets => PepeSection.pets,
    notes || vocabulary || settings => null,
  };

  /// «Питомник» is taken out of the app; its code and data stay. Hidden
  /// entries are in no bar, menu or settings list.
  bool get hidden => this == pets;

  static PepeNavItem of(PepeSection section) => values.byName(section.name);

  String get hint => switch (this) {
    notes => 'Цитаты и заметки из всех книг',
    vocabulary => 'Карточки Anki из книг и видео',
    settings => 'На телефоне также есть кнопка в шапке',
    pets => 'Питомцы за чтение и прослушивание',
    _ => 'Раздел приложения',
  };
}

/// Order of every entry and which of them stand in the bar. The others are
/// behind «Ещё», as are the ones a narrow screen cannot fit.
@immutable
class PepeNavLayout {
  final List<PepeNavItem> order;
  final Set<PepeNavItem> inBar;

  /// Buttons a phone bar holds, «Ещё» included: 3–8, or 0 for as many as
  /// the width fits.
  final int slots;

  /// Phones only: no bottom bar at all; a button in the top left corner
  /// opens every entry in a menu on the right.
  final bool menu;
  const PepeNavLayout._(this.order, this.inBar, this.slots, this.menu);

  static const minSlots = 3, maxSlots = 8;

  factory PepeNavLayout(
    List<PepeNavItem> order,
    Set<PepeNavItem> inBar, {
    int slots = 0,
    bool menu = false,
  }) {
    final seen = <PepeNavItem>{};
    final full = [
      for (final item in order)
        if (!item.hidden && seen.add(item)) item,
      for (final item in PepeNavItem.values)
        if (!item.hidden && !seen.contains(item)) item,
    ];
    final shown = {
      for (final item in inBar)
        if (!item.hidden) item,
    };
    return PepeNavLayout._(
      List.unmodifiable(full),
      Set.unmodifiable(shown.isEmpty ? {PepeNavItem.books} : shown),
      slots == 0 ? 0 : slots.clamp(minSlots, maxSlots),
      menu,
    );
  }

  /// All sections in the bar in their usual order; the extra pages behind
  /// «Ещё».
  factory PepeNavLayout.defaults() => PepeNavLayout(PepeNavItem.values, {
    for (final item in PepeNavItem.values)
      if (item.section != null) item,
  });

  static const storageKey = 'navigation-layout-v1';

  /// Width one bar entry needs for its icon and label.
  static const slotWidth = 72.0;

  /// The narrowest a chosen number of buttons may make one: still a finger.
  static const minSlotWidth = 44.0;

  static final current = ValueNotifier<PepeNavLayout>(PepeNavLayout.defaults());

  static Repository? _repository;

  List<PepeNavItem> get bar => [
    for (final item in order)
      if (inBar.contains(item)) item,
  ];

  List<PepeNavItem> get more => [
    for (final item in order)
      if (!inBar.contains(item)) item,
  ];

  /// What a bottom bar of [width] shows and what goes behind «Ещё».
  ({List<PepeNavItem> bar, List<PepeNavItem> more}) split(double width) {
    final slots = this.slots == 0
        ? (width / slotWidth).floor().clamp(minSlots, maxSlots)
        : math.min(
            this.slots,
            (width / minSlotWidth).floor().clamp(minSlots, maxSlots),
          );
    var shown = bar, rest = more;
    final needed = shown.length + (rest.isEmpty ? 0 : 1);
    if (needed > slots) {
      final keep = slots - 1;
      rest = [...shown.skip(keep), ...rest];
      shown = shown.take(keep).toList();
    }
    return (bar: shown, more: rest);
  }

  /// The rail is tall enough for every entry in the bar; settings keep
  /// their own place at its bottom.
  ({List<PepeNavItem> bar, List<PepeNavItem> more}) get rail => (
    bar: [
      for (final item in bar)
        if (item != PepeNavItem.settings) item,
    ],
    more: [
      for (final item in more)
        if (item != PepeNavItem.settings) item,
    ],
  );

  PepeNavLayout copyWith({
    List<PepeNavItem>? order,
    Set<PepeNavItem>? inBar,
    int? slots,
    bool? menu,
  }) => PepeNavLayout(
    order ?? this.order,
    inBar ?? this.inBar,
    slots: slots ?? this.slots,
    menu: menu ?? this.menu,
  );

  Map<String, Object> toJson() => {
    'order': [for (final item in order) item.name],
    'bar': [for (final item in bar) item.name],
    if (slots != 0) 'slots': slots,
    if (menu) 'menu': true,
  };

  /// Unknown names (from a newer version) are skipped; entries this file
  /// does not mention are appended behind «Ещё». «Музыка» split from
  /// «Медиа» takes its place right after it, in the bar if «Медиа» is.
  static PepeNavLayout? fromJson(Object? json) {
    if (json is! Map) return null;
    PepeNavItem? named(Object? name) =>
        PepeNavItem.values.where((item) => item.name == name).firstOrNull;
    final order = [
      for (final name in json['order'] as List? ?? const []) ?named(name),
    ];
    final bar = {
      for (final name in json['bar'] as List? ?? const []) ?named(name),
    };
    if (order.isEmpty) return null;
    final video = order.indexOf(PepeNavItem.video);
    if (!order.contains(PepeNavItem.music) && video >= 0) {
      order.insert(video + 1, PepeNavItem.music);
      if (bar.contains(PepeNavItem.video)) bar.add(PepeNavItem.music);
    }
    final slots = json['slots'];
    return PepeNavLayout(
      order,
      bar,
      slots: slots is int ? slots : 0,
      menu: json['menu'] == true,
    );
  }

  static Future<void> load(Repository repository) async {
    _repository = repository;
    PepeNavLayout? stored;
    try {
      final raw = await repository.meta(storageKey);
      stored = raw == null ? null : fromJson(jsonDecode(raw));
    } catch (_) {
      stored = null;
    }
    current.value = stored ?? PepeNavLayout.defaults();
  }

  static Future<void> save(PepeNavLayout layout) async {
    final previous = current.value;
    current.value = layout;
    final repository = _repository;
    if (repository == null) return;
    try {
      await repository.setMeta(storageKey, jsonEncode(layout.toJson()));
    } catch (_) {
      current.value = previous;
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is PepeNavLayout &&
      _listEquals(order, other.order) &&
      slots == other.slots &&
      menu == other.menu &&
      inBar.length == other.inBar.length &&
      inBar.containsAll(other.inBar);

  @override
  int get hashCode => Object.hash(
    Object.hashAll(order),
    Object.hashAllUnordered(inBar),
    slots,
    menu,
  );

  static bool _listEquals(List<Object> a, List<Object> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// Settings → «Навигация»: bar or menu, buttons in the bar; drag to reorder, the switch puts an entry in
/// the bar or behind «Ещё». The preview shows a phone-wide bar.
class NavigationLayoutPage extends StatefulWidget {
  const NavigationLayoutPage({super.key});
  @override
  State<NavigationLayoutPage> createState() => _NavigationLayoutPageState();
}

class _NavigationLayoutPageState extends State<NavigationLayoutPage> {
  late PepeNavLayout draft = PepeNavLayout.current.value;
  String? error;

  Future<void> _change(PepeNavLayout next) async {
    setState(() {
      draft = next;
      error = null;
    });
    try {
      await PepeNavLayout.save(next);
    } catch (e) {
      if (mounted) {
        setState(() {
          draft = PepeNavLayout.current.value;
          error = 'Не удалось сохранить панель: $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final phone = draft.split(360);
    final order = draft.order;
    return Scaffold(
      backgroundColor: palette.background,
      appBar: AppBar(
        title: const Text('Навигация'),
        actions: [
          TextButton(
            onPressed: draft == PepeNavLayout.defaults()
                ? null
                : () => _change(PepeNavLayout.defaults()),
            child: const Text('Сбросить'),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SegmentedButton<bool>(
                  key: const ValueKey('nav-layout-mode'),
                  segments: const [
                    ButtonSegment(
                      value: false,
                      icon: Icon(Icons.call_to_action_outlined),
                      label: Text('Панель снизу'),
                    ),
                    ButtonSegment(
                      value: true,
                      icon: Icon(Icons.menu_open),
                      label: Text('Меню справа'),
                    ),
                  ],
                  selected: {draft.menu},
                  onSelectionChanged: (value) =>
                      _change(draft.copyWith(menu: value.first)),
                ),
                if (!draft.menu)
                  DropdownButton<int>(
                    key: const ValueKey('nav-layout-slots'),
                    value: draft.slots,
                    onChanged: (value) =>
                        _change(draft.copyWith(slots: value ?? 0)),
                    items: [
                      const DropdownMenuItem(
                        value: 0,
                        child: Text('Кнопок: по ширине'),
                      ),
                      for (
                        var n = PepeNavLayout.minSlots;
                        n <= PepeNavLayout.maxSlots;
                        n++
                      )
                        DropdownMenuItem(value: n, child: Text('Кнопок: $n')),
                    ],
                  ),
              ],
            ),
          ),
          if (draft.menu)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Text(
                'На телефоне нижней панели нет: кнопка в левом верхнем углу '
                'открывает меню справа со всеми разделами в этом порядке. '
                'На широком окне остаётся боковая колонка.',
                style: TextStyle(color: palette.muted, fontSize: 13),
              ),
            )
          else ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Text(
                'Перетащите, чтобы поменять порядок. Выключенные пункты '
                'открываются кнопкой «Ещё». На телефоне шириной 360 точек '
                'будет ${phone.bar.length + (phone.more.isEmpty ? 0 : 1)} '
                'кнопок — лишние тоже уйдут в «Ещё».',
                style: TextStyle(color: palette.muted, fontSize: 13),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Center(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: SizedBox(
                    width: 360,
                    child: MediaQuery.removePadding(
                      context: context,
                      removeBottom: true,
                      child: ShelfBottomBar(
                        key: const ValueKey('navigation-preview'),
                        layout: draft,
                        navigation: ShelfNavigation(
                          current: PepeSection.books,
                          onSelect: (_) {},
                          onSettings: () {},
                          enabled: false,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
          if (error != null)
            Padding(
              padding: const EdgeInsets.all(8),
              child: Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          Expanded(
            child: ReorderableListView.builder(
              buildDefaultDragHandles: false,
              padding: const EdgeInsets.only(bottom: 24),
              itemCount: order.length,
              onReorderItem: (from, to) {
                final next = [...order];
                final item = next.removeAt(from);
                next.insert(to, item);
                _change(draft.copyWith(order: next));
              },
              itemBuilder: (context, i) {
                final item = order[i];
                final on = draft.inBar.contains(item);
                final last = on && draft.inBar.length == 1;
                return Material(
                  key: ValueKey('nav-layout:${item.name}'),
                  color: palette.background,
                  child: ListTile(
                    leading: ReorderableDragStartListener(
                      index: i,
                      child: const Padding(
                        padding: EdgeInsets.all(4),
                        child: Icon(Icons.drag_indicator),
                      ),
                    ),
                    title: Row(
                      children: [
                        Icon(item.icon, size: 20, color: palette.muted),
                        const SizedBox(width: 10),
                        Flexible(child: Text(item.label)),
                      ],
                    ),
                    subtitle: Text(
                      on ? 'В панели' : 'В «Ещё» · ${item.hint}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: Switch(
                      key: ValueKey('nav-layout-switch:${item.name}'),
                      value: on,
                      onChanged: last
                          ? null
                          : (value) => _change(
                              draft.copyWith(
                                inBar: value
                                    ? {...draft.inBar, item}
                                    : ({...draft.inBar}..remove(item)),
                              ),
                            ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

Future<void> openNavigationLayout(BuildContext context) => Navigator.push(
  context,
  MaterialPageRoute<void>(builder: (_) => const NavigationLayoutPage()),
);
