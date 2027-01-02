import 'package:flutter/material.dart';

/// Shown on closing a book right after a jump (search, contents, a note): the
/// place looked up must not silently replace the place being read. Returns true
/// to go back to [from], false to keep [to], null to stay in the book.
Future<bool?> askReadingPlace(
  BuildContext context, {
  required String from,
  required String to,
}) => showDialog<bool>(
  context: context,
  builder: (context) => AlertDialog(
    title: const Text('Где продолжить чтение?'),
    content: Text('Вы читали: $from\nСейчас открыто: $to'),
    actions: [
      TextButton(
        key: const ValueKey('reading-place-keep'),
        onPressed: () => Navigator.pop(context, false),
        child: const Text('Здесь'),
      ),
      FilledButton(
        key: const ValueKey('reading-place-return'),
        onPressed: () => Navigator.pop(context, true),
        child: const Text('Где читал'),
      ),
    ],
  ),
);
