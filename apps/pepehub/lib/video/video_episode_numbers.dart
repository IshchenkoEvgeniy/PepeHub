/// Season and episode a file names: «Gold Rush S09E14», «Dark 1x05»,
/// «Серия 14». A folder of episodes need not start with the first one.
class VideoEpisodeNumber {
  /// Null when the name gives the episode alone.
  final int? season;
  final int episode;
  const VideoEpisodeNumber(this.episode, {this.season});

  @override
  bool operator ==(Object other) =>
      other is VideoEpisodeNumber &&
      other.season == season &&
      other.episode == episode;

  @override
  int get hashCode => Object.hash(season, episode);

  @override
  String toString() => season == null
      ? 'E$episode'
      : 'S${'$season'.padLeft(2, '0')}E${'$episode'.padLeft(2, '0')}';
}

// S09E14, s9.e14, S01 E02; the Cyrillic «Е» too.
final _seasonEpisode = RegExp(
  r'(?:^|[^a-zа-я0-9])s\s*(\d{1,3})[\s._-]*[eе]\s*(\d{1,4})(?!\d)',
  caseSensitive: false,
);

// 1x05; not 1920x1080: a digit before or a fourth digit after rules it out.
final _crossed = RegExp(r'(?<!\d)(\d{1,2})x(\d{2,3})(?!\d)');

// «Серия 14», «Episode 14», «Ep.14», «E14».
final _episodeWord = RegExp(
  r'(?:^|[^a-zа-я0-9])(?:серия|эпизод|episode|ep|e)[\s._#-]*(\d{1,4})(?!\d)',
  caseSensitive: false,
);

// «14 серия», «14-я серия».
final _episodeAfter = RegExp(
  r'(?<!\d)(\d{1,4})(?:-?я)?\s*(?:серия|эпизод)',
  caseSensitive: false,
);

/// Season and episode of a file named [title], if the name gives them.
VideoEpisodeNumber? videoEpisodeNumber(String title) {
  final text = title.trim();
  if (text.isEmpty) return null;
  if (_seasonEpisode.firstMatch(text) ?? _crossed.firstMatch(text)
      case final match?) {
    final season = int.parse(match.group(1)!);
    final episode = int.parse(match.group(2)!);
    return episode < 1 ? null : VideoEpisodeNumber(episode, season: season);
  }
  if (_episodeWord.firstMatch(text) ?? _episodeAfter.firstMatch(text)
      case final match?) {
    final episode = int.parse(match.group(1)!);
    return episode < 1 ? null : VideoEpisodeNumber(episode);
  }
  return null;
}

/// Episode numbers of files named [titles], in their order: null unless
/// every file names one and no two name the same.
List<int>? videoEpisodeNumbers(Iterable<String> titles) {
  final numbers = <int>[];
  for (final title in titles) {
    final found = videoEpisodeNumber(title);
    if (found == null) return null;
    numbers.add(found.episode);
  }
  return numbers.toSet().length == numbers.length ? numbers : null;
}
