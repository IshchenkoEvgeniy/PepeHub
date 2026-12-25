/// The genre shelves offered by default. A record may use any other name:
/// typing a new one creates a shelf.
const standardGenres = [
  'Фантастика',
  'Фэнтези',
  'ЛитРПГ',
  'Попаданцы',
  'Ужасы',
  'Мистика',
  'Детективы',
  'Триллеры',
  'Приключения',
  'Романтика',
  'Юмор',
  'История',
  'Проза',
  'Детские',
  'Биографии',
  'Саморазвитие',
  'Наука и техника',
];

/// What a catalog, an FB2 code or a file calls a genre, by shelf.
final _patterns = <(String, RegExp)>[
  ('ЛитРПГ', RegExp(r'лит-?рпг|реал-?рпг|lit-?rpg|gamelit')),
  ('Попаданцы', RegExp(r'попадан|popadan')),
  (
    'Фантастика',
    RegExp(
      r'фантастик|science[ -]?fiction|sci-?fi|^sf$|^sf_(?!fantasy|humor|horror|mystic)|foreign_sf|киберпанк|cyberpunk|космоопер|космическая опера|space opera|постапокал|dystopia|антиутоп',
    ),
  ),
  ('Фэнтези', RegExp(r'фэнтези|фентези|fantasy|sword and sorcery')),
  ('Ужасы', RegExp(r'ужас|хоррор|horror|вампир|vampire')),
  ('Мистика', RegExp(r'мистик|мистич|sf_mystic|supernatural|occult')),
  (
    'Детективы',
    RegExp(r'детектив|detective|^det_|mystery fiction|crime fiction|криминал'),
  ),
  ('Триллеры', RegExp(r'триллер|thriller|suspense')),
  ('Приключения', RegExp(r'приключен|adventure|^adv_')),
  ('Романтика', RegExp(r'любовн|романтич|romance|love stor|^love_')),
  (
    'Юмор',
    RegExp(r'юмор|сатир|комедия|комическ|humor|humour|comic fant|satire'),
  ),
  ('История', RegExp(r'^история|историческ|historical|^history$|^sci_history')),
  ('Детские', RegExp(r'детск|сказк|juvenile|children|child_|fairy tale')),
  ('Биографии', RegExp(r'биограф|мемуар|biograph|memoir')),
  (
    'Саморазвитие',
    RegExp(r'саморазвит|психолог|self-help|self help|psychology'),
  ),
  (
    'Наука и техника',
    RegExp(
      r'программир|programming|computer|компьютер|научно-популяр|popular science|геймдев|геймдизайн|game design|^science$|технолог',
    ),
  ),
  ('Проза', RegExp(r'^проза|современная проза|классическая проза|^prose')),
];

/// The shelves a single source label names: a humorous fantasy is two.
Iterable<String> _shelvesOf(String raw) sync* {
  final label = raw.toLowerCase().trim();
  // Machine subjects («award:hugo_award=1990») and prizes are no genres.
  if (label.isEmpty || label.contains(':') || label.contains('award')) return;
  for (final (shelf, pattern) in _patterns) {
    if (pattern.hasMatch(label)) yield shelf;
  }
}

/// Turns the labels of a source into at most [limit] shelves. Catalogs add
/// dozens of loose subjects («Fantasy», «Drama» on «Hyperion»), so a second
/// shelf must be named at least half as often as the first.
List<String> genresFromSource(Iterable<String> raw, {int limit = 2}) {
  final counts = <String, int>{};
  for (final label in raw) {
    for (final shelf in _shelvesOf(label)) {
      counts[shelf] = (counts[shelf] ?? 0) + 1;
    }
  }
  if (counts.isEmpty) return const [];
  final names = counts.keys.toList();
  final order = {for (var i = 0; i < names.length; i++) names[i]: i};
  names.sort((a, b) {
    final byCount = counts[b]!.compareTo(counts[a]!);
    return byCount != 0 ? byCount : order[a]!.compareTo(order[b]!);
  });
  final top = counts[names.first]!;
  return names.where((n) => counts[n]! * 2 >= top).take(limit).toList();
}
