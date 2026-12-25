import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../diagnostics/user_message.dart';
import '../media/android_book_files.dart' show bookFilesChannel;
import '../recommendations/ai_request.dart';
import '../recommendations/recommendation_store.dart';
import 'pepe_widgets.dart';
import 'shelf_components.dart';

/// Hands [prompt] to the assistant: its Android application, or its site.
/// The request is in the clipboard as well, for a field that stayed empty.
/// Returns whether the application took the text itself.
Future<bool> openAiService(AiService service, String prompt) async {
  await Clipboard.setData(ClipboardData(text: prompt));
  if (Platform.isAndroid) {
    final result = await bookFilesChannel.invokeMethod<String>('ask', {
      'text': prompt,
      'package': service.package,
    });
    if (result == 'shared') return true;
    if (result == 'opened') return false;
  }
  if (!await launchUrl(
    Uri.parse(service.site),
    mode: LaunchMode.externalApplication,
  )) {
    throw StateError('Не удалось открыть ${service.name}');
  }
  return false;
}

/// Panels waiting for an answer, the topmost last: text shared to PepeHub
/// goes to the one on screen.
abstract final class AiInbox {
  static final _panels = <bool Function(String)>[];
  static bool deliver(String text) => _panels.isNotEmpty && _panels.last(text);
}

/// Ask, carry the answer back, read it: the steps of a request to an AI
/// assistant without an account in PepeHub.
class AiAskPanel extends StatefulWidget {
  final RecommendationStore store;

  /// The request, or null while there is nothing to ask about.
  final String? Function() request;
  final void Function(AiAnswer) onAnswer;

  /// What was read so far; one that broke off can be continued.
  final AiAnswer? answer;
  final String hint;

  /// Asks anew instead of going on with an incomplete [answer].
  final VoidCallback? onRestart;
  const AiAskPanel({
    super.key,
    required this.store,
    required this.request,
    required this.onAnswer,
    required this.hint,
    this.answer,
    this.onRestart,
  });

  @override
  State<AiAskPanel> createState() => _AiAskPanelState();
}

class _AiAskPanelState extends State<AiAskPanel>
    with AutomaticKeepAliveClientMixin {
  // Scrolled away, the panel still waits for what is brought back.
  @override
  bool get wantKeepAlive => true;

  AiService service = aiServices.first;
  AppLifecycleListener? _lifecycle;
  bool asked = false, busy = false;
  String? message;
  bool failed = false;

  @override
  void initState() {
    super.initState();
    AiInbox._panels.add(_receive);
    // Back from the assistant with the answer copied: take it at once.
    _lifecycle = AppLifecycleListener(
      onResume: () {
        if (!asked) return;
        // Android gives the clipboard only to a window in focus.
        Timer(const Duration(milliseconds: 400), () {
          if (mounted && asked) unawaited(_paste(quiet: true));
        });
      },
    );
    unawaited(_loadService());
  }

  @override
  void dispose() {
    AiInbox._panels.remove(_receive);
    _lifecycle?.dispose();
    super.dispose();
  }

  Future<void> _loadService() async {
    final id = await widget.store.repository.meta(aiServiceKey);
    if (mounted) setState(() => service = aiServiceOf(id));
  }

  Future<void> _choose(AiService next) async {
    setState(() => service = next);
    await widget.store.repository.setMeta(aiServiceKey, next.id);
  }

  void _say(String? text, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      message = text;
      failed = error;
    });
  }

  Future<void> _ask({bool more = false}) async {
    final request = widget.request();
    final prompt = more && request != null
        ? continueRequest(request, widget.answer!)
        : request;
    if (prompt == null) {
      return _say('Сначала напишите, что искать', error: true);
    }
    setState(() => busy = true);
    try {
      final sent = await openAiService(service, prompt);
      asked = true;
      _say(
        sent
            ? 'Запрос передан. Когда ${service.name} ответит, скопируйте ответ и вернитесь сюда.'
            : 'Запрос скопирован. Вставьте его в ${service.name}, скопируйте ответ и вернитесь сюда.',
      );
    } catch (e) {
      _say(
        '${describeError(e)}. Запрос скопирован, его можно вставить вручную.',
        error: true,
      );
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  bool _receive(String text) {
    if (!mounted) return false;
    final answer = parseAiAnswer(text);
    if (answer == null) return false;
    asked = false;
    _say(null);
    final before = widget.answer;
    // A continuation joins the part already here.
    widget.onAnswer(
      before == null || before.complete ? answer : before.and(answer),
    );
    return true;
  }

  Future<void> _paste({bool quiet = false}) async {
    String text;
    try {
      text = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
    } catch (_) {
      text = '';
    }
    if (!mounted) return;
    if (text.trim().isEmpty) {
      if (!quiet) {
        _say('В буфере нет ответа. Скопируйте его целиком.', error: true);
      }
      return;
    }
    if (!_receive(text) && !quiet) {
      _say(
        'В скопированном тексте нет книг в нужном виде. Скопируйте ответ целиком. Если ИИ прислал обычный список, вставьте его через «+» → «Список или скриншот».',
        error: true,
      );
    }
  }

  Future<void> _show() async {
    final prompt = widget.request();
    if (prompt == null) {
      return _say('Сначала напишите, что искать', error: true);
    }
    final copy = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Запрос'),
        content: SingleChildScrollView(child: SelectableText(prompt)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Закрыть'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Скопировать'),
          ),
        ],
      ),
    );
    if (copy != true) return;
    asked = true;
    await Clipboard.setData(ClipboardData(text: prompt));
    _say('Запрос скопирован');
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final palette = ShelfPalette.of(context);
    final answer = widget.answer;
    final broken = answer != null && !answer.complete;
    return PepePanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            broken
                ? message ??
                      'Список неполный, получено книг: ${answer.books.length}. Попросите ИИ дописать остальные.'
                : message ?? widget.hint,
            style: TextStyle(
              fontSize: 13,
              height: 1.4,
              color: failed
                  ? Theme.of(context).colorScheme.error
                  : palette.muted,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                key: const ValueKey('ai-ask'),
                onPressed: busy ? null : () => _ask(more: broken),
                icon: const Icon(Icons.auto_awesome_outlined, size: 18),
                label: Text(broken ? 'Продолжить' : 'Спросить ${service.name}'),
              ),
              FilledButton.tonalIcon(
                key: const ValueKey('ai-paste'),
                onPressed: busy ? null : _paste,
                icon: const Icon(Icons.content_paste_go, size: 18),
                label: const Text('Вставить ответ'),
              ),
              if (broken && widget.onRestart != null)
                TextButton(
                  key: const ValueKey('ai-restart'),
                  onPressed: busy ? null : widget.onRestart,
                  child: const Text('Спросить заново'),
                ),
              PopupMenuButton<Object>(
                key: const ValueKey('ai-more'),
                tooltip: 'Другой ИИ и текст запроса',
                onSelected: (value) => value is AiService
                    ? unawaited(_choose(value))
                    : unawaited(_show()),
                itemBuilder: (_) => [
                  for (final s in aiServices)
                    CheckedPopupMenuItem(
                      value: s,
                      checked: s.id == service.id,
                      child: Text(s.name),
                    ),
                  const PopupMenuDivider(),
                  const PopupMenuItem(
                    value: 'prompt',
                    child: Text('Показать запрос'),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}
