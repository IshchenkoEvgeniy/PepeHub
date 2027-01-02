import 'package:flutter/material.dart';

/// Asks before «Назад» drops what was typed into a form. A page that closes
/// itself with [Navigator.pop] is not asked.
class LeaveGuard extends StatelessWidget {
  /// Checked when the page is being left, so typing needs no rebuilds.
  final bool Function() changed;
  final Widget child;
  const LeaveGuard({super.key, required this.changed, required this.child});

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) async {
      if (didPop) return;
      if (changed()) {
        final leave = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Выйти без сохранения?'),
            content: const Text('Изменения не сохранены и пропадут.'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Не сохранять'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Продолжить правку'),
              ),
            ],
          ),
        );
        if (leave != true) return;
      }
      if (context.mounted) Navigator.pop(context);
    },
    child: child,
  );
}
