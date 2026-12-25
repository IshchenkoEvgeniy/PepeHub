import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Uint8List;
import 'package:http/http.dart' as http;

import '../library/cover_download.dart';
import '../library/cover_sync.dart';
import '../library/library_service.dart';
import '../library/models.dart';
import '../recommendations/book_catalog.dart';
import '../recommendations/recommendation_store.dart';
import '../diagnostics/user_message.dart';
import 'web_cover.dart';

class LibraryCoverSearch extends StatefulWidget {
  final CoverSync? covers;
  final String query;

  /// Whether the book catalogs can help, too.
  final bool books;
  LibraryCoverSearch({
    super.key,
    required LibraryService library,
    required LibraryItem item,
  }) : covers = library.covers,
       query = '${item.title} ${item.authors}'.trim(),
       books = true;

  /// For a catalog with covers of its own.
  const LibraryCoverSearch.of({
    super.key,
    required this.covers,
    required this.query,
    this.books = true,
  });
  @override
  State<LibraryCoverSearch> createState() => _LibraryCoverSearchState();
}

class _LibraryCoverSearchState extends State<LibraryCoverSearch> {
  late final query = TextEditingController(text: widget.query);
  final client = http.Client();
  final sources = catalogSources.keys.toSet();
  List<CatalogBook> results = [];
  bool busy = false;
  String? error;
  int generation = 0;
  @override
  void dispose() {
    generation++;
    query.dispose();
    client.close();
    super.dispose();
  }

  Future<void> search() async {
    final current = ++generation;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final found = await BookCatalog(client).search(query.text, sources);
      if (!mounted || current != generation) return;
      final seen = <String>{};
      setState(() {
        results = found.books
            .where((b) => b.coverUrl != null && seen.add(b.coverUrl!))
            .toList();
        error = found.failures.isEmpty
            ? null
            : found.failures.entries
                  .map((e) => '${catalogSources[e.key]}: ${e.value}')
                  .join('\n');
        if (results.isEmpty && error == null) error = 'Обложки не найдены. Попробуйте название без имени автора или другое написание.';
      });
    } catch (e) {
      if (mounted && current == generation) {
        setState(() => error = describeError(e));
      }
    } finally {
      if (mounted && current == generation) setState(() => busy = false);
    }
  }

  Future<void> save(Uint8List data) async {
    final store = widget.covers;
    if (store == null) throw StateError('Хранилище обложек недоступно');
    final hash = await store.upload(data);
    if (mounted) Navigator.pop(context, 'pepehub-cover:$hash');
  }

  Future<void> choose(CatalogBook book) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await save(await downloadCover(client, Uri.parse(book.coverUrl!)));
    } catch (e) {
      if (mounted) setState(() => error = describeError(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Найти обложку')),
    // One scroll: on a phone the panel and the keyboard leave no room for
    // the results otherwise.
    body: CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.all(16),
          sliver: SliverList.list(
            children: [
              TextField(
                controller: query,
                enabled: !busy,
                maxLength: 300,
                onSubmitted: (_) => busy || !widget.books ? null : search(),
                decoration: InputDecoration(
                  labelText: widget.books ? 'Название и автор' : 'Название',
                  prefixIcon: const Icon(Icons.search),
                ),
              ),
              WebCoverPanel(
                query: () => query.text,
                client: client,
                onChosen: save,
                word: widget.books ? 'обложка' : 'постер',
              ),
              if (widget.books) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final source in catalogSources.entries)
                      FilterChip(
                        label: Text(source.value),
                        selected: sources.contains(source.key),
                        onSelected: busy
                            ? null
                            : (selected) => setState(() {
                                selected
                                    ? sources.add(source.key)
                                    : sources.remove(source.key);
                              }),
                      ),
                  ],
                ),
                const Text(
                  'Поиск отправляет введённый запрос выбранным каталогам. Выбранная обложка сохраняется на устройстве.',
                ),
                FilledButton(
                  onPressed: busy || sources.isEmpty ? null : search,
                  child: const Text('Найти в каталогах'),
                ),
              ],
            ],
          ),
        ),
        if (busy) const SliverToBoxAdapter(child: LinearProgressIndicator()),
        if (error != null)
          SliverPadding(
            padding: const EdgeInsets.all(12),
            sliver: SliverToBoxAdapter(child: Text(error!)),
          ),
        SliverPadding(
          padding: const EdgeInsets.all(16),
          sliver: SliverGrid.builder(
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 190,
              mainAxisExtent: 300,
              crossAxisSpacing: 12,
              mainAxisSpacing: 12,
            ),
            itemCount: results.length,
            itemBuilder: (context, index) {
              final book = results[index];
              return Card(
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: busy ? null : () => choose(book),
                  child: Column(
                    children: [
                      Expanded(
                        child: Image.network(
                          book.coverUrl!,
                          fit: BoxFit.contain,
                          errorBuilder: (_, _, _) =>
                              const Icon(Icons.broken_image_outlined),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.all(8),
                        child: Column(
                          children: [
                            Text(
                              book.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              book.authors.join(', '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              book.sourceLabel,
                              style: Theme.of(context).textTheme.labelSmall,
                            ),
                          ],
                        ),
                      ),
                    ],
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
