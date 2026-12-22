import 'dart:async';

import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import '../playlists_panel.dart';
import '../radio_model.dart';
import '../schedule_editor.dart';
import 'amazon_music_helper.dart';
import 'media_bridge.dart';

/// Main Music Streaming tab: External Player (MPRIS/SMTC/Spotify Connect),
/// Spotify, Apple Music, and Amazon Music with Play, Favorite, and Schedule actions.
class StreamingView extends StatefulWidget {
  const StreamingView({
    super.key,
    required this.model,
    required this.onOpenMusicSettings,
  });

  final RadioModel model;
  final VoidCallback onOpenMusicSettings;

  @override
  State<StreamingView> createState() => _StreamingViewState();
}

enum _SpotifySection { playlists, tracks, shows, episodes, search }

class _StreamingViewState extends State<StreamingView> {
  final _spotifySearch = TextEditingController();
  final _appleSearch = TextEditingController();
  final _applePodcastInput = TextEditingController();
  final _amazonUrl = TextEditingController();
  final _amazonTitle = TextEditingController();

  _SpotifySection _spotifyTab = _SpotifySection.playlists;
  List<StreamingItem> _spotifyItems = const [];
  bool _spotifyLoading = false;
  String? _spotifyError;
  int _spotifySeq = 0;

  StreamingItem? _expandedSpotifyShow;
  List<StreamingItem> _spotifyShowEpisodes = const [];
  bool _spotifyShowEpLoading = false;
  String? _spotifyShowEpError;
  int _spotifyShowEpSeq = 0;

  List<StreamingItem> _appleItems = const [];
  bool _appleLoading = false;
  String? _appleError;
  int _appleSeq = 0;

  List<PodcastShow> _applePodcastResults = const [];
  bool _applePodcastLoading = false;
  String? _applePodcastError;
  String? _applePodcastFallbackUrl;
  int _applePodcastSeq = 0;

  String? _amazonError;

  @override
  void initState() {
    super.initState();
    if (widget.model.services.autoLoadCatalog) {
      if (widget.model.isSpotifyConnected) {
        unawaited(_loadSpotify());
      }
      if (widget.model.isAppleMusicConnected) {
        unawaited(_loadApplePlaylists());
      }
    }
  }

  @override
  void dispose() {
    _spotifySearch.dispose();
    _appleSearch.dispose();
    _applePodcastInput.dispose();
    _amazonUrl.dispose();
    _amazonTitle.dispose();
    super.dispose();
  }

  Future<void> _loadSpotify() async {
    if (!widget.model.isSpotifyConnected) return;
    final seq = ++_spotifySeq;
    setState(() {
      _spotifyLoading = true;
      _spotifyError = null;
      _expandedSpotifyShow = null;
      _spotifyShowEpisodes = const [];
      _spotifyShowEpError = null;
    });
    try {
      final spotify = widget.model.services.spotify;
      final items = switch (_spotifyTab) {
        _SpotifySection.playlists => await spotify.fetchPlaylists(),
        _SpotifySection.tracks => await spotify.fetchSavedTracks(),
        _SpotifySection.shows => await spotify.fetchSavedShows(),
        _SpotifySection.episodes => await spotify.fetchSavedEpisodes(),
        _SpotifySection.search => await spotify.search(_spotifySearch.text),
      };
      if (!mounted || seq != _spotifySeq) return;
      setState(() {
        _spotifyItems = items;
        _spotifyLoading = false;
      });
    } on Object catch (e) {
      if (!mounted || seq != _spotifySeq) return;
      setState(() {
        _spotifyError = '$e';
        _spotifyLoading = false;
      });
    }
  }

  Future<void> _openSpotifyShowEpisodes(StreamingItem show) async {
    if (_expandedSpotifyShow?.id == show.id) {
      setState(() {
        _expandedSpotifyShow = null;
        _spotifyShowEpisodes = const [];
        _spotifyShowEpError = null;
      });
      return;
    }
    final seq = ++_spotifyShowEpSeq;
    setState(() {
      _expandedSpotifyShow = show;
      _spotifyShowEpisodes = const [];
      _spotifyShowEpLoading = true;
      _spotifyShowEpError = null;
    });
    try {
      final eps = await widget.model.services.spotify.fetchShowEpisodes(
        show.uri,
        showName: show.title,
      );
      if (!mounted || seq != _spotifyShowEpSeq) return;
      setState(() {
        _spotifyShowEpisodes = eps;
        _spotifyShowEpLoading = false;
      });
    } on Object catch (e) {
      if (!mounted || seq != _spotifyShowEpSeq) return;
      setState(() {
        _spotifyShowEpError = '$e';
        _spotifyShowEpLoading = false;
      });
    }
  }

  Future<void> _submitApplePodcastInput() async {
    final raw = _applePodcastInput.text.trim();
    if (raw.isEmpty) return;
    final seq = ++_applePodcastSeq;
    setState(() {
      _applePodcastLoading = true;
      _applePodcastError = null;
      _applePodcastFallbackUrl = null;
      _applePodcastResults = const [];
    });
    if (parseApplePodcastUrl(raw) != null) {
      final res = await widget.model.openApplePodcastUrl(raw);
      if (!mounted || seq != _applePodcastSeq) return;
      setState(() {
        _applePodcastLoading = false;
        if (res.show != null) {
          _applePodcastResults = [res.show!];
          _applePodcastError = null;
          _applePodcastFallbackUrl = null;
        } else {
          _applePodcastError =
              res.error ?? tr('Could not resolve this Apple Podcasts link.');
          _applePodcastFallbackUrl = res.webFallbackUrl;
        }
      });
      return;
    }
    try {
      final shows = await widget.model.services.podcasts.searchShows(raw);
      if (!mounted || seq != _applePodcastSeq) return;
      setState(() {
        _applePodcastResults = shows;
        _applePodcastLoading = false;
      });
    } on Object {
      if (!mounted || seq != _applePodcastSeq) return;
      setState(() {
        _applePodcastLoading = false;
        _applePodcastError = tr('Could not search podcasts right now.');
      });
    }
  }

  Future<void> _loadApplePlaylists() async {
    if (!widget.model.isAppleMusicCatalogConfigured) return;
    final seq = ++_appleSeq;
    final q = _appleSearch.text.trim();
    if (q.isEmpty && !widget.model.isAppleMusicConnected) {
      setState(() {
        _appleItems = const [];
        _appleLoading = false;
        _appleError = null;
      });
      return;
    }
    setState(() {
      _appleLoading = true;
      _appleError = null;
    });
    try {
      final items = q.isEmpty
          ? await widget.model.services.appleMusic.fetchLibraryPlaylists()
          : await widget.model.services.appleMusic.search(q);
      if (!mounted || seq != _appleSeq) return;
      setState(() {
        _appleItems = items;
        _appleLoading = false;
      });
    } on Object catch (e) {
      if (!mounted || seq != _appleSeq) return;
      setState(() {
        _appleError = '$e';
        _appleLoading = false;
      });
    }
  }

  void _addAmazonLink() {
    final rawUrl = _amazonUrl.text.trim();
    final item = AmazonMusicHelper.parseItem(rawUrl, title: _amazonTitle.text);
    if (item == null) {
      setState(() => _amazonError = tr('Enter a valid https://music.amazon.* link.'));
      return;
    }
    if (!widget.model.addStreamingFavorite(item)) {
      setState(
        () => _amazonError =
            widget.model.services.streamingFavorites.lastError ??
            tr('Could not save the setting.'),
      );
      return;
    }
    _amazonUrl.clear();
    _amazonTitle.clear();
    setState(() => _amazonError = null);
  }

  @override
  Widget build(BuildContext context) {
    final model = widget.model;
    final theme = Theme.of(context);
    final media = model.externalMedia;
    final amazonFavs = model.streamingFavorites
        .where((i) => i.provider == StreamingProvider.amazonMusic)
        .toList();

    return ListView(
      key: const ValueKey('music-streaming-view'),
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            const Icon(Icons.music_note_rounded, size: 22),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                tr('Music'),
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            IconButton(
              tooltip: tr('Refresh external player'),
              icon: const Icon(Icons.refresh_rounded, size: 20),
              onPressed: () => unawaited(model.refreshExternalMedia()),
            ),
            TextButton.icon(
              key: const ValueKey('music-open-settings'),
              icon: const Icon(Icons.settings_rounded, size: 16),
              label: Text(tr('Music Services')),
              onPressed: widget.onOpenMusicSettings,
            ),
          ],
        ),
        const SizedBox(height: 12),

        // External Player Banner (MPRIS / SMTC / Spotify Connect)
        if (media != null) ...[
          _ExternalPlayerBanner(media: media, model: model),
          const SizedBox(height: 16),
        ],

        // Spotify Section
        _ServiceCard(
          title: 'Spotify',
          icon: Icons.graphic_eq_rounded,
          connected: model.isSpotifyConnected,
          onConnect: widget.onOpenMusicSettings,
          child: model.isSpotifyConnected
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final tab in _SpotifySection.values)
                          ChoiceChip(
                            label: Text(switch (tab) {
                              _SpotifySection.playlists => tr('Playlists'),
                              _SpotifySection.tracks => tr('Saved Tracks'),
                              _SpotifySection.shows => tr('Shows'),
                              _SpotifySection.episodes => tr('Episodes'),
                              _SpotifySection.search => tr('Search'),
                            }),
                            selected: _spotifyTab == tab,
                            onSelected: (_) {
                              setState(() {
                                _spotifyTab = tab;
                                if (tab == _SpotifySection.search &&
                                    _spotifySearch.text.trim().isEmpty) {
                                  _spotifySeq++;
                                  _spotifyItems = const [];
                                  _spotifyLoading = false;
                                  _spotifyError = null;
                                }
                              });
                              if (tab != _SpotifySection.search ||
                                  _spotifySearch.text.trim().isNotEmpty) {
                                unawaited(_loadSpotify());
                              }
                            },
                          ),
                      ],
                    ),
                    if (_spotifyTab == _SpotifySection.search) ...[
                      const SizedBox(height: 8),
                      TextField(
                        key: const ValueKey('spotify-search-field'),
                        controller: _spotifySearch,
                        decoration: InputDecoration(
                          hintText: tr('Search Spotify tracks, playlists, albums…'),
                          prefixIcon: const Icon(Icons.search_rounded, size: 18),
                          suffixIcon: IconButton(
                            tooltip: tr('Search Spotify'),
                            icon: const Icon(Icons.arrow_forward_rounded, size: 18),
                            onPressed: () => unawaited(_loadSpotify()),
                          ),
                        ),
                        onSubmitted: (_) => unawaited(_loadSpotify()),
                      ),
                    ],
                    const SizedBox(height: 8),
                    if (_spotifyLoading)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                      )
                    else if (_spotifyError != null)
                      Semantics(
                        container: true,
                        liveRegion: true,
                        child: Text(
                          _spotifyError!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.error,
                          ),
                        ),
                      )
                    else if (_spotifyItems.isEmpty)
                      Text(
                        tr('No items loaded yet.'),
                        style: theme.textTheme.bodySmall,
                      )
                    else
                      for (final item in _spotifyItems) ...[
                        StreamingItemTile(
                          item: item,
                          model: model,
                          onShowEpisodes: item.kind == StreamingItemKind.show
                              ? () => unawaited(_openSpotifyShowEpisodes(item))
                              : null,
                        ),
                        if (_expandedSpotifyShow?.id == item.id)
                          Padding(
                            padding: const EdgeInsets.only(left: 24, bottom: 8),
                            child: _spotifyShowEpLoading
                                ? const Padding(
                                    padding: EdgeInsets.all(8),
                                    child: Center(
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    ),
                                  )
                                : _spotifyShowEpError != null
                                    ? Text(
                                        _spotifyShowEpError!,
                                        style: theme.textTheme.bodySmall?.copyWith(
                                          color: theme.colorScheme.error,
                                        ),
                                      )
                                    : _spotifyShowEpisodes.isEmpty
                                        ? Text(
                                            tr('No episodes found.'),
                                            style: theme.textTheme.bodySmall,
                                          )
                                        : Column(
                                            children: [
                                              for (final ep
                                                  in _spotifyShowEpisodes)
                                                StreamingItemTile(
                                                  item: ep,
                                                  model: model,
                                                ),
                                            ],
                                          ),
                          ),
                      ],
                  ],
                )
              : null,
        ),
        const SizedBox(height: 12),

        // Apple Music Section
        _ServiceCard(
          title: 'Apple Music',
          icon: Icons.album_rounded,
          connected: model.isAppleMusicCatalogConfigured,
          onConnect: widget.onOpenMusicSettings,
          child: model.isAppleMusicCatalogConfigured
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      key: const ValueKey('apple-music-search-field'),
                      controller: _appleSearch,
                      decoration: InputDecoration(
                        hintText: tr('Search Apple Music or leave blank for library playlists'),
                        prefixIcon: const Icon(Icons.search_rounded, size: 18),
                        suffixIcon: IconButton(
                          tooltip: tr('Search Apple Music'),
                          icon: const Icon(Icons.arrow_forward_rounded, size: 18),
                          onPressed: () => unawaited(_loadApplePlaylists()),
                        ),
                      ),
                      onSubmitted: (_) => unawaited(_loadApplePlaylists()),
                    ),
                    const SizedBox(height: 8),
                    if (_appleLoading)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                      )
                    else if (_appleError != null)
                      Semantics(
                        container: true,
                        liveRegion: true,
                        child: Text(
                          _appleError!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.error,
                          ),
                        ),
                      )
                    else if (_appleItems.isEmpty)
                      Text(
                        tr('No items loaded yet.'),
                        style: theme.textTheme.bodySmall,
                      )
                    else
                      for (final item in _appleItems)
                        StreamingItemTile(item: item, model: model),
                  ],
                )
              : null,
        ),
        const SizedBox(height: 12),

        // Apple Podcasts Section (Public iTunes Lookup + RSS, no sign-in required)
        Card(
          key: const ValueKey('apple-podcasts-card'),
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(Icons.podcasts_rounded, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Apple Podcasts',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Chip(
                      label: Text(tr('No sign-in needed')),
                      visualDensity: VisualDensity.compact,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  key: const ValueKey('apple-podcasts-input'),
                  controller: _applePodcastInput,
                  decoration: InputDecoration(
                    hintText: tr('Search Apple Podcasts or paste podcasts.apple.com URL'),
                    prefixIcon: const Icon(Icons.search_rounded, size: 18),
                    suffixIcon: IconButton(
                      tooltip: tr('Search'),
                      icon: const Icon(Icons.arrow_forward_rounded, size: 18),
                      onPressed: () => unawaited(_submitApplePodcastInput()),
                    ),
                  ),
                  onSubmitted: (_) => unawaited(_submitApplePodcastInput()),
                ),
                if (_applePodcastLoading) ...[
                  const SizedBox(height: 10),
                  const Center(child: CircularProgressIndicator(strokeWidth: 2)),
                ] else if (_applePodcastError != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _applePodcastError!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                  if (_applePodcastFallbackUrl != null) ...[
                    const SizedBox(height: 6),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton.icon(
                        onPressed: () => unawaited(
                          openExternalStreamingUri(_applePodcastFallbackUrl!),
                        ),
                        icon: const Icon(Icons.open_in_new_rounded, size: 16),
                        label: Text(tr('Open in Apple Podcasts')),
                      ),
                    ),
                  ],
                ],
                if (_applePodcastResults.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  for (final show in _applePodcastResults)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.podcasts_rounded, size: 20),
                      title: Text(
                        show.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        show.author.isNotEmpty
                            ? 'Apple Podcasts · ${show.author}'
                            : 'Apple Podcasts',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: IconButton(
                        tooltip: model.isPodcastSubscribed(show.id)
                            ? tr('Unsubscribe')
                            : tr('Subscribe'),
                        icon: Icon(
                          model.isPodcastSubscribed(show.id)
                              ? Icons.bookmark_rounded
                              : Icons.bookmark_add_outlined,
                          size: 18,
                        ),
                        onPressed: () {
                          if (model.isPodcastSubscribed(show.id)) {
                            model.unsubscribePodcast(show.id);
                          } else {
                            model.subscribePodcast(show);
                          }
                          setState(() {});
                        },
                      ),
                      onTap: () {
                        model.setActiveView('podcasts');
                        unawaited(model.openPodcastShow(show));
                      },
                    ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),

        // Amazon Music Section
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(Icons.music_video_rounded, size: 20),
                    const SizedBox(width: 8),
                    Text(
                      'Amazon Music',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  key: const ValueKey('amazon-url-field'),
                  controller: _amazonUrl,
                  decoration: InputDecoration(
                    labelText: tr('Amazon Music URL'),
                    hintText: 'https://music.amazon.com/playlists/...',
                    errorText: _amazonError,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('amazon-title-field'),
                        controller: _amazonTitle,
                        decoration: InputDecoration(
                          labelText: tr('Title (optional)'),
                        ),
                        onSubmitted: (_) => _addAmazonLink(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      key: const ValueKey('amazon-add-button'),
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: Text(tr('Add')),
                      onPressed: _addAmazonLink,
                    ),
                  ],
                ),
                if (amazonFavs.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  for (final item in amazonFavs)
                    StreamingItemTile(item: item, model: model),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _ExternalPlayerBanner extends StatelessWidget {
  const _ExternalPlayerBanner({required this.media, required this.model});

  final ExternalMediaState media;
  final RadioModel model;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      key: const ValueKey('external-player-banner'),
      color: scheme.secondaryContainer.withValues(alpha: 0.45),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            const Icon(Icons.speaker_group_rounded, size: 22),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    media.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    '${media.provider.label} · ${media.subtitle}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            IconButton(
              key: const ValueKey('external-prev'),
              tooltip: tr('Previous'),
              icon: const Icon(Icons.skip_previous_rounded),
              onPressed: media.canGoPrevious
                  ? () => unawaited(model.externalPrevious())
                  : null,
            ),
            IconButton(
              key: const ValueKey('external-play-pause'),
              tooltip: media.isPlaying ? tr('Pause') : tr('Play'),
              icon: Icon(
                media.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
              ),
              onPressed: () => unawaited(model.externalPlayPause()),
            ),
            IconButton(
              key: const ValueKey('external-next'),
              tooltip: tr('Next'),
              icon: const Icon(Icons.skip_next_rounded),
              onPressed: media.canGoNext
                  ? () => unawaited(model.externalNext())
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}

class _ServiceCard extends StatelessWidget {
  const _ServiceCard({
    required this.title,
    required this.icon,
    required this.connected,
    required this.onConnect,
    this.child,
  });

  final String title;
  final IconData icon;
  final bool connected;
  final VoidCallback onConnect;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(icon, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (!connected)
                  OutlinedButton(
                    onPressed: onConnect,
                    child: Text(tr('Connect in Settings')),
                  )
                else
                  Chip(
                    label: Text(tr('Connected')),
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
            if (child != null) ...[
              const SizedBox(height: 10),
              child!,
            ],
          ],
        ),
      ),
    );
  }
}

/// Reusable row for a [StreamingItem] with Play, Queue, Playlist, Favorite, and Schedule actions.
class StreamingItemTile extends StatelessWidget {
  const StreamingItemTile({
    super.key,
    required this.item,
    required this.model,
    this.onShowEpisodes,
  });

  final StreamingItem item;
  final RadioModel model;
  final VoidCallback? onShowEpisodes;

  static String _kindLabel(StreamingItemKind kind) => switch (kind) {
    StreamingItemKind.track => tr('Track'),
    StreamingItemKind.playlist => tr('Playlist'),
    StreamingItemKind.album => tr('Album'),
    StreamingItemKind.show => tr('Show'),
    StreamingItemKind.episode => tr('Episode'),
    StreamingItemKind.url => tr('Link'),
  };

  static String _fmtDuration(int? sec) {
    if (sec == null || sec <= 0) return '';
    final h = sec ~/ 3600;
    final m = (sec % 3600) ~/ 60;
    final s = sec % 60;
    if (h > 0) return '${h}h ${m}m';
    if (m > 0) return '${m}m';
    return '${s}s';
  }

  @override
  Widget build(BuildContext context) {
    final isFav = model.isStreamingFavorite(item.id);
    final dur = _fmtDuration(item.durationSec);
    final canSpotifyQueue = model.isSpotifyConnected &&
        item.provider == StreamingProvider.spotify &&
        (item.uri.startsWith('spotify:track:') ||
            item.uri.startsWith('spotify:episode:'));
    final subParts = [
      '${item.provider.label} · ${_kindLabel(item.kind)}',
      if (item.subtitle.isNotEmpty) item.subtitle,
      if (dur.isNotEmpty) dur,
    ];
    return ListTile(
      key: ValueKey('streaming-item-${item.id}'),
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        item.kind == StreamingItemKind.episode ||
                item.kind == StreamingItemKind.show
            ? Icons.podcasts_rounded
            : switch (item.provider) {
                StreamingProvider.spotify => Icons.graphic_eq_rounded,
                StreamingProvider.appleMusic => Icons.album_rounded,
                StreamingProvider.amazonMusic => Icons.music_video_rounded,
                StreamingProvider.mpris => Icons.music_note_rounded,
              },
        size: 20,
      ),
      title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        subParts.join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (onShowEpisodes != null)
            IconButton(
              key: ValueKey('streaming-episodes-${item.id}'),
              tooltip: tr('Episodes'),
              icon: const Icon(Icons.list_rounded, size: 18),
              onPressed: onShowEpisodes,
            ),
          IconButton(
            key: ValueKey('streaming-play-${item.id}'),
            tooltip: tr('Play'),
            icon: const Icon(Icons.play_arrow_rounded, size: 20),
            onPressed: () => unawaited(model.playStreamingItem(item)),
          ),
          if (canSpotifyQueue)
            IconButton(
              key: ValueKey('streaming-queue-${item.id}'),
              tooltip: tr('Add to Spotify queue'),
              icon: const Icon(Icons.queue_music_rounded, size: 18),
              onPressed: () async {
                final messenger = ScaffoldMessenger.maybeOf(context);
                final ok = await model.addSpotifyItemToQueue(item);
                messenger?.showSnackBar(
                  SnackBar(
                    content: Text(
                      ok
                          ? tr('Added to Spotify queue.')
                          : tr('Could not add to Spotify queue.'),
                    ),
                    duration: const Duration(seconds: 2),
                  ),
                );
              },
            ),
          IconButton(
            key: ValueKey('streaming-playlist-${item.id}'),
            tooltip: tr('Add to playlist'),
            icon: const Icon(Icons.playlist_add_rounded, size: 18),
            onPressed: () => unawaited(
              showAddToPlaylistDialog(context, model, streamingItem: item),
            ),
          ),
          IconButton(
            key: ValueKey('streaming-fav-${item.id}'),
            tooltip: isFav ? tr('Remove from favorites') : tr('Add to favorites'),
            icon: Icon(
              isFav ? Icons.favorite_rounded : Icons.favorite_border_rounded,
              size: 18,
              color: isFav ? Theme.of(context).colorScheme.primary : null,
            ),
            onPressed: () => model.toggleStreamingFavorite(item),
          ),
          IconButton(
            key: ValueKey('streaming-sched-${item.id}'),
            tooltip: tr('Schedule a start'),
            icon: const Icon(Icons.schedule_rounded, size: 18),
            onPressed: () => unawaited(
              showScheduleEditor(context, model, streamingItem: item),
            ),
          ),
        ],
      ),
      onTap: onShowEpisodes ?? () => unawaited(model.playStreamingItem(item)),
    );
  }
}
