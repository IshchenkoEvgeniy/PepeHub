import 'package:flutter/material.dart';

import 'dialogs.dart';

/// Asks which library card a file belongs to. Only visible rows are built, so
/// it opens at once for a library of any size.
Future<String?> pickLibraryCard(
  BuildContext context,
  List<({String id, String title, String details})> cards,
) => showDialog<String>(
  context: context,
  builder: (_) => _LibraryCardPicker(cards),
);

class _LibraryCardPicker extends StatefulWidget {
  final List<({String id, String title, String details})> cards;
  const _LibraryCardPicker(this.cards);
  @override
  State<_LibraryCardPicker> createState() => _LibraryCardPickerState();
}

class _LibraryCardPickerState extends State<_LibraryCardPicker> {
  late final cards = [
    for (final card in widget.cards)
      (card: card, text: '${card.title}\n${card.details}'.toLowerCase()),
  ]..sort((a, b) => a.text.compareTo(b.text));
  String query = '';

  @override
  Widget build(BuildContext context) {
    final visible = [
      for (final row in cards)
        if (row.text.contains(query)) row.card,
    ];
    return AlertDialog(
      title: const Text('Карточка библиотеки'),
      content: SizedBox(
        width: 480,
        height: dialogBodyHeight(context, 480),
        child: Column(
          children: [
            TextField(
              autofocus: true,
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Название или автор',
              ),
              onChanged: (text) =>
                  setState(() => query = text.trim().toLowerCase()),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: visible.isEmpty
                  ? const Center(child: Text('Карточки не найдены'))
                  : ListView.builder(
                      itemCount: visible.length,
                      itemBuilder: (_, index) {
                        final card = visible[index];
                        return ListTile(
                          title: Text(
                            card.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            card.details,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: () => Navigator.pop(context, card.id),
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
          child: const Text('Отмена'),
        ),
      ],
    );
  }
}
