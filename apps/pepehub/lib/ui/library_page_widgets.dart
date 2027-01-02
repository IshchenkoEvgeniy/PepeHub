part of 'library_page.dart';

/// Android home screen widgets: their data and what a tap opens.
extension _LibraryPageHomeWidgets on _LibraryPageState {
  void _startHomeWidgets() {
    final service = homeWidgets = HomeWidgetService(
      data: HomeWidgetData(
        widget.repository,
        assets: widget.assets,
        videos: videoLibrary,
        mediaLibrary: () => mediaLibrary,
      ),
      audio: widget.audio,
      media: VideoSessionScope.read(context),
      onOpen: _openFromWidget,
    );
    unawaited(
      service.start().catchError((Object error, StackTrace stack) {
        ErrorLog.record(error, stack, context: 'home widgets');
      }),
    );
  }

  void _widgetNotice(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  /// Opens above whatever is on screen, like a book sent from another app:
  /// an unsaved form underneath stays as it was.
  Future<void> _openFromWidget(Map<String, dynamic> target) async {
    if (!mounted) return;
    final id = '${target['id'] ?? ''}';
    switch (target['open']) {
      case 'book':
        final asset = await widget.assets?.byHash('${target['hash']}');
        if (!mounted) return;
        if (asset == null) return _widgetNotice('Файл этой книги не найден');
        await _openReader(asset);
      case 'audio':
        final tracks = await widget.assets?.audioTracks(id, firstOnly: true);
        if (!mounted) return;
        if (tracks == null || tracks.isEmpty) {
          return _widgetNotice('Аудиокнига не найдена');
        }
        await _openAudio(tracks.first, play: target['play'] == true);
      case 'video':
        await _openWidgetVideo(id, '${target['lesson']}');
      case 'recommendation':
        // Already writing one down: a second form would only cover it.
        if (!RecommendationsPage.adding) await _writeDown('');
      case 'music':
        await _openWidgetMusic(play: target['play'] == true);
      case 'statistics':
        await _openWidgetStatistics();
      case 'upcoming':
        if (mediaLibrary.entries.isEmpty) await mediaLibrary.loadCached();
        if (!mounted) return;
        await Navigator.push<void>(
          context,
          MaterialPageRoute(
            builder: (_) => id.isNotEmpty && mediaLibrary.byId(id) != null
                ? MediaWorkPage(library: mediaLibrary, id: id)
                : MediaUpcomingPage(library: mediaLibrary),
          ),
        );
    }
  }

  Future<void> _openWidgetVideo(String id, String lessonId) async {
    final session = VideoSessionScope.read(context);
    if (session != null && session.pageAttached && session.item?.id == id) {
      return;
    }
    final item = (await videoLibrary.items())
        .where((item) => item.id == id)
        .firstOrNull;
    final lessons = [
      for (final lesson in await videoLibrary.lessons(
        itemId: id,
        hideMissing: true,
      ))
        if (!lesson.isAudio) lesson,
    ];
    final index = lessons.indexWhere((lesson) => lesson.id == lessonId);
    if (!mounted) return;
    if (item == null || index < 0) return _widgetNotice('Видео не найдено');
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => VideoPlayerPage(
          repository: videoLibrary,
          item: item,
          lessons: lessons,
          initialIndex: index,
          beforePlaying: widget.audio?.pause,
        ),
      ),
    );
  }

  Future<void> _openWidgetMusic({required bool play}) async {
    final session = VideoSessionScope.read(context);
    final player = session?.controller;
    final loaded = player?.current?.isAudio == true;
    if (loaded && session!.pageAttached) return;
    // Nothing plays: a tap beside the buttons shows the music, not starts it.
    if (!loaded && !play && !Navigator.canPop(context) && !busy && !loading) {
      return _selectSection(PepeSection.music);
    }
    final queue = loaded && session!.item != null
        ? (item: session.item!, lessons: player!.lessons, index: player.index)
        : await homeWidgets?.data.lastMusic();
    if (!mounted) return;
    if (queue == null) return _widgetNotice('Музыка не найдена');
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => VideoPlayerPage(
          repository: videoLibrary,
          item: queue.item,
          lessons: queue.lessons,
          initialIndex: queue.index,
          beforePlaying: widget.audio?.pause,
        ),
      ),
    );
  }

  Future<void> _openWidgetStatistics() async {
    if (statisticsSection && !Navigator.canPop(context)) return;
    if (!Navigator.canPop(context) && !busy && !loading) {
      return _selectSection(PepeSection.statistics);
    }
    void home(VoidCallback then) {
      Navigator.of(context).popUntil((route) => route.isFirst);
      then();
    }

    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => StatisticsHubPage(
          repository: widget.repository,
          library: personalLibrary,
          audio: widget.audio,
          onJournal: _journal,
          navigation: ShelfNavigation(
            current: PepeSection.statistics,
            subpage: true,
            onSettings: () => home(_appSettings),
            onSelect: (section) =>
                home(() => unawaited(_selectSection(section))),
            onOpen: (item) => home(() => _openNavigationPage(item)),
          ),
        ),
      ),
    );
  }
}
