import 'dart:io';

import 'package:flutter/material.dart';

import '../ui/shelf_components.dart';
import 'music_catalog.dart';

/// Starts [tracks] at [index] as one queue named [title]; [id] keeps its
/// queue, shuffle and repeat between launches.
typedef MusicPlay = Future<void> Function(
  List<MusicTrack> tracks,
  int index, {
  required String id,
  required String title,
});

String _plural(int n, String one, String few, String many) {
  final ten = n % 100, unit = n % 10;
  return ten >= 11 && ten <= 14
      ? many
      : unit == 1
      ? one
      : unit >= 2 && unit <= 4
      ? few
      : many;
}

String musicTracksLabel(int n) => '$n ${_plural(n, 'трек', 'трека', 'треков')}';
String musicAlbumsLabel(int n) =>
    '$n ${_plural(n, 'альбом', 'альбома', 'альбомов')}';

String _duration(int ms) {
  final minutes = ms ~/ 60000;
  return minutes >= 60
      ? '${minutes ~/ 60} ч ${minutes % 60} мин'
      : '$minutes мин';
}

String _clock(int? ms) {
  if (ms == null || ms <= 0) return '';
  final seconds = ms ~/ 1000;
  return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
}

/// A square cover, or a note when there is none.
class MusicCover extends StatelessWidget {
  final String? path;
  final double size;
  final IconData icon;
  const MusicCover({
    super.key,
    required this.path,
    this.size = 48,
    this.icon = Icons.album_outlined,
  });

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final fallback = Container(
      width: size,
      height: size,
      color: palette.raised,
      child: Icon(icon, size: size * .55, color: palette.muted),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * .14),
      child: path == null
          ? fallback
          : Image.file(
              File(path!),
              width: size,
              height: size,
              fit: BoxFit.cover,
              cacheWidth: (size * 2).round(),
              errorBuilder: (_, _, _) => fallback,
            ),
    );
  }
}

/// The artists of the music section, built lazily.
Widget musicArtistsSliver(
  List<MusicArtist> artists, {
  required void Function(MusicArtist) onOpen,
}) => SliverPadding(
  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
  sliver: SliverList.builder(
    itemCount: artists.length,
    itemBuilder: (context, i) {
      final artist = artists[i];
      return ListTile(
        key: ValueKey('music-artist:${artist.name}'),
        contentPadding: const EdgeInsets.symmetric(horizontal: 4),
        leading: MusicCover(path: artist.coverPath, icon: Icons.person_outline),
        title: Text(artist.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          '${musicAlbumsLabel(artist.albums.length)} · '
          '${musicTracksLabel(artist.tracks.length)}',
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => onOpen(artist),
      );
    },
  ),
);

/// The albums of the music section, built lazily.
Widget musicAlbumsSliver(
  List<MusicAlbum> albums, {
  required void Function(MusicAlbum) onOpen,
}) => SliverPadding(
  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
  sliver: SliverList.builder(
    itemCount: albums.length,
    itemBuilder: (context, i) {
      final album = albums[i];
      return ListTile(
        key: ValueKey('music-album:${album.key}'),
        contentPadding: const EdgeInsets.symmetric(horizontal: 4),
        leading: MusicCover(path: album.coverPath),
        title: Text(album.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          [
            album.artist,
            ?album.year?.toString(),
            musicTracksLabel(album.tracks.length),
          ].join(' · '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => onOpen(album),
      );
    },
  ),
);

class _TrackTile extends StatelessWidget {
  final MusicTrack track;
  final String leading;
  final bool showAlbum;
  final VoidCallback onTap;
  const _TrackTile({
    required this.track,
    required this.leading,
    required this.onTap,
    this.showAlbum = false,
  });

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    return ListTile(
      key: ValueKey('music-track:${track.lesson.id}'),
      enabled: track.lesson.available,
      leading: SizedBox(
        width: 32,
        child: Center(
          child: Text(leading, style: TextStyle(color: palette.muted)),
        ),
      ),
      title: Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        [
          if (showAlbum) track.album,
          if (!track.lesson.available) 'файл недоступен',
        ].join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Text(
        _clock(track.lesson.durationMs),
        style: TextStyle(color: palette.muted),
      ),
      onTap: onTap,
    );
  }
}

/// Plays [tracks] from the first available one.
Future<void> _playAll(
  MusicPlay play,
  List<MusicTrack> tracks, {
  required String id,
  required String title,
}) async {
  final first = tracks.indexWhere((t) => t.lesson.available);
  if (first >= 0) await play(tracks, first, id: id, title: title);
}

/// One album: its songs in order.
class MusicAlbumPage extends StatelessWidget {
  final MusicAlbum album;
  final MusicPlay play;
  const MusicAlbumPage({super.key, required this.album, required this.play});

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final id = 'music-album:${album.key}';
    return Scaffold(
      appBar: AppBar(title: Text(album.title)),
      body: ListView.builder(
        padding: const EdgeInsets.only(bottom: 24),
        itemCount: album.tracks.length + 1,
        itemBuilder: (context, i) {
          if (i == 0) {
            return Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  MusicCover(path: album.coverPath, size: 120),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          album.title,
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        Text(album.artist),
                        const SizedBox(height: 4),
                        Text(
                          [
                            ?album.year?.toString(),
                            musicTracksLabel(album.tracks.length),
                            if (album.durationMs > 0)
                              _duration(album.durationMs),
                          ].join(' · '),
                          style: TextStyle(color: palette.muted),
                        ),
                        const SizedBox(height: 10),
                        FilledButton.icon(
                          key: const ValueKey('music-album-play'),
                          onPressed: () => _playAll(
                            play,
                            album.tracks,
                            id: id,
                            title: album.title,
                          ),
                          icon: const Icon(Icons.play_arrow),
                          label: const Text('Слушать'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          }
          final track = album.tracks[i - 1];
          return _TrackTile(
            track: track,
            leading: '${track.trackNumber ?? i}',
            onTap: () => play(album.tracks, i - 1, id: id, title: album.title),
          );
        },
      ),
    );
  }
}

/// One artist: albums first, then every song.
class MusicArtistPage extends StatelessWidget {
  final MusicArtist artist;
  final MusicPlay play;
  const MusicArtistPage({super.key, required this.artist, required this.play});

  @override
  Widget build(BuildContext context) {
    final palette = ShelfPalette.of(context);
    final id = 'music-artist:${artist.name.toLowerCase()}';
    final albums = artist.albums;
    final tracks = artist.tracks;
    return Scaffold(
      appBar: AppBar(title: Text(artist.name)),
      body: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.all(16),
            sliver: SliverToBoxAdapter(
              child: Row(
                children: [
                  MusicCover(
                    path: artist.coverPath,
                    size: 96,
                    icon: Icons.person_outline,
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          artist.name,
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        Text(
                          '${musicAlbumsLabel(albums.length)} · '
                          '${musicTracksLabel(tracks.length)}',
                          style: TextStyle(color: palette.muted),
                        ),
                        const SizedBox(height: 10),
                        FilledButton.icon(
                          key: const ValueKey('music-artist-play'),
                          onPressed: () => _playAll(
                            play,
                            tracks,
                            id: id,
                            title: artist.name,
                          ),
                          icon: const Icon(Icons.play_arrow),
                          label: const Text('Слушать всё'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (albums.length > 1) ...[
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
              sliver: SliverToBoxAdapter(
                child: Text(
                  'Альбомы',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
            ),
            musicAlbumsSliver(
              albums,
              onOpen: (album) => Navigator.push<void>(
                context,
                MaterialPageRoute(
                  builder: (_) => MusicAlbumPage(album: album, play: play),
                ),
              ),
            ),
          ],
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            sliver: SliverToBoxAdapter(
              child: Text(
                'Треки',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          ),
          SliverList.builder(
            itemCount: tracks.length,
            itemBuilder: (context, i) => _TrackTile(
              track: tracks[i],
              leading: '${i + 1}',
              showAlbum: true,
              onTap: () => play(tracks, i, id: id, title: artist.name),
            ),
          ),
          const SliverPadding(padding: EdgeInsets.only(bottom: 24)),
        ],
      ),
    );
  }
}
