import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Uint8List;
import 'package:http/http.dart' as http;

import '../library/cover_sync.dart';
import '../library/library_service.dart';
import '../library/models.dart';
import 'web_cover.dart';

/// A cover found with a picture search in the browser, or picked as a file.
/// Returns its `pepehub-cover:` reference.
class LibraryCoverSearch extends StatefulWidget {
  final CoverSync? covers;
  final String query;

  /// What to look for beside the title: a cover, or a poster.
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

  @override
  void dispose() {
    query.dispose();
    client.close();
    super.dispose();
  }

  Future<void> save(Uint8List data) async {
    final store = widget.covers;
    if (store == null) throw StateError('Хранилище обложек недоступно');
    final hash = await store.upload(data);
    if (mounted) Navigator.pop(context, 'pepehub-cover:$hash');
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Найти обложку')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        TextField(
          controller: query,
          maxLength: 300,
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
      ],
    ),
  );
}
