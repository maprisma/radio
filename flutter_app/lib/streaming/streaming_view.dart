import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import '../playlists_panel.dart';
import '../radio_model.dart';
import '../schedule_editor.dart';
import '../theme.dart';
import 'amazon_music_helper.dart';
import 'apple_music_client.dart';
import 'media_bridge.dart';
import 'remote_playback_guide.dart';
import 'spotify_client.dart';

/// Visual tier for a music service's registration/connection state.
enum ServiceStatusLevel { full, partial, none }

/// Compact status pill with a colored indicator dot (`●`) + clear label.
class ServiceStatusBadge extends StatelessWidget {
  const ServiceStatusBadge({
    super.key,
    required this.level,
    required this.label,
    this.tooltip,
    this.onTap,
  });

  final ServiceStatusLevel level;
  final String label;
  final String? tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final marks = theme.extension<MarkColors>();
    final isLight = theme.brightness == Brightness.light;
    final dotColor = switch (level) {
      ServiceStatusLevel.full =>
        isLight
            ? const Color(0xff059669)
            : (marks?.running ?? const Color(0xff34d399)),
      ServiceStatusLevel.partial =>
        isLight
            ? const Color(0xffb45309)
            : (marks?.fresh ?? const Color(0xffc88800)),
      ServiceStatusLevel.none => scheme.onSurfaceVariant,
    };
    final bgColor = switch (level) {
      ServiceStatusLevel.full => dotColor.withValues(alpha: 0.14),
      ServiceStatusLevel.partial => dotColor.withValues(alpha: 0.14),
      ServiceStatusLevel.none => scheme.surfaceContainerHighest.withValues(
        alpha: 0.55,
      ),
    };
    final borderColor = switch (level) {
      ServiceStatusLevel.full => dotColor.withValues(alpha: 0.45),
      ServiceStatusLevel.partial => dotColor.withValues(alpha: 0.45),
      ServiceStatusLevel.none => scheme.outline.withValues(alpha: 0.35),
    };

    final body = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: borderColor),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: dotColor,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Tooltip(
              message: tooltip ?? label,
              child: Text(
                label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: level == ServiceStatusLevel.none
                      ? scheme.onSurfaceVariant
                      : scheme.onSurface,
                ),
              ),
            ),
          ),
        ],
      ),
    );
    if (onTap == null) return body;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: body,
    );
  }
}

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
  final _spotifyLinkCtrl = TextEditingController();
  final _spotifyLinkTitleCtrl = TextEditingController();
  final _appleSearch = TextEditingController();
  final _applePodcastInput = TextEditingController();
  final _amazonUrl = TextEditingController();
  final _amazonTitle = TextEditingController();

  String? _spotifyLinkError;
  bool _appleSearched = false;
  int _appleSearchLimit = 20;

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
    _spotifyLinkCtrl.dispose();
    _spotifyLinkTitleCtrl.dispose();
    _appleSearch.dispose();
    _applePodcastInput.dispose();
    _amazonUrl.dispose();
    _amazonTitle.dispose();
    super.dispose();
  }

  void _addSpotifyLink() {
    final raw = _spotifyLinkCtrl.text.trim();
    final item = SpotifyClient.parseItemFromUrl(
      raw,
      title: _spotifyLinkTitleCtrl.text,
    );
    if (item == null) {
      setState(
        () => _spotifyLinkError = tr('Enter a valid Spotify link or URI.'),
      );
      return;
    }
    if (widget.model.isStreamingFavorite(item.id)) {
      _spotifyLinkCtrl.clear();
      _spotifyLinkTitleCtrl.clear();
      setState(() => _spotifyLinkError = null);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(tr('Already in Music Favorites'))),
      );
      return;
    }
    if (!widget.model.addStreamingFavorite(item)) {
      setState(
        () => _spotifyLinkError =
            widget.model.services.streamingFavorites.lastError ??
            tr('Could not save the setting.'),
      );
      return;
    }
    _spotifyLinkCtrl.clear();
    _spotifyLinkTitleCtrl.clear();
    setState(() => _spotifyLinkError = null);
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(tr('Added to Music Favorites'))),
    );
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
    final seq = ++_appleSeq;
    final q = _appleSearch.text.trim();

    // Direct Apple Music link paste works with zero sign-in.
    final qLower = q.toLowerCase();
    final looksLikeUrl =
        q.contains('://') ||
        qLower.startsWith('http:') ||
        qLower.startsWith('https:') ||
        qLower.startsWith('music.apple.com') ||
        qLower.startsWith('apple:');
    final pasted = AppleMusicClient.parseItemFromUrl(q);
    if (pasted != null) {
      if (widget.model.isStreamingFavorite(pasted.id)) {
        _appleSearch.clear();
        setState(() {
          _appleError = null;
          _appleLoading = false;
        });
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text(tr('Already in Music Favorites'))),
        );
        return;
      }
      if (!widget.model.addStreamingFavorite(pasted)) {
        setState(() {
          _appleError =
              widget.model.services.streamingFavorites.lastError ??
              tr('Could not save the setting.');
          _appleLoading = false;
        });
        return;
      }
      _appleSearch.clear();
      setState(() {
        _appleError = null;
        _appleLoading = false;
      });
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(tr('Added to Music Favorites'))),
      );
      return;
    }
    if (looksLikeUrl) {
      setState(() {
        _appleError = tr('Enter a valid https://music.apple.com/... link.');
        _appleLoading = false;
      });
      return;
    }

    if (q.isEmpty) {
      if (!widget.model.isAppleMusicConnected) {
        setState(() {
          _appleItems = const [];
          _appleSearched = false;
          _appleLoading = false;
          _appleError = null;
        });
        return;
      }
    }

    setState(() {
      _appleLoading = true;
      _appleError = null;
    });
    try {
      final items = q.isEmpty
          ? await widget.model.services.appleMusic.fetchLibraryPlaylists()
          : widget.model.isAppleMusicCatalogConfigured
          ? await widget.model.services.appleMusic.search(
              q,
              limit: _appleSearchLimit,
            )
          : await widget.model.services.appleMusic.searchPublicItunesTracks(
              query: q,
              limit: _appleSearchLimit,
            );
      if (!mounted || seq != _appleSeq) return;
      setState(() {
        _appleItems = items;
        _appleSearched = q.isNotEmpty;
        _appleLoading = false;
      });
    } on Object catch (e) {
      if (!mounted || seq != _appleSeq) return;
      setState(() {
        _appleError = '$e';
        _appleSearched = q.isNotEmpty;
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
    final appleFavs = model.streamingFavorites
        .where((i) => i.provider == StreamingProvider.appleMusic)
        .toList();
    final spotifyFavs = model.streamingFavorites
        .where((i) => i.provider == StreamingProvider.spotify)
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

        // Service Registration Status bar
        Wrap(
          key: const ValueKey('music-registration-status-bar'),
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ServiceStatusBadge(
              key: const ValueKey('music-status-spotify'),
              level: model.isSpotifyConnected
                  ? ServiceStatusLevel.full
                  : ServiceStatusLevel.none,
              label: model.isSpotifyConnected
                  ? 'Spotify · ${tr('Connected')}'
                  : 'Spotify · ${tr('Not connected')}',
              onTap: widget.onOpenMusicSettings,
            ),
            ServiceStatusBadge(
              key: const ValueKey('music-status-apple'),
              level: model.isAppleMusicConnected
                  ? ServiceStatusLevel.full
                  : ServiceStatusLevel.partial,
              label: model.isAppleMusicConnected
                  ? 'Apple Music · ${tr('Connected · Private library')}'
                  : model.isAppleMusicCatalogConfigured
                  ? 'Apple Music · ${tr('Catalog API only')}'
                  : 'Apple Music · ${tr('Search ready · External player')}',
              onTap: widget.onOpenMusicSettings,
            ),
            if (media?.provider == StreamingProvider.appleMusic)
              ServiceStatusBadge(
                key: const ValueKey('music-status-apple-browser'),
                level: ServiceStatusLevel.full,
                label: tr('Apple Music active'),
                tooltip:
                    '${tr('Apple Music active')} (${media!.playerIdentity.isNotEmpty ? media.playerIdentity : media.playerName})',
              ),
            if (media?.provider == StreamingProvider.spotify)
              ServiceStatusBadge(
                key: const ValueKey('music-status-spotify-active'),
                level: ServiceStatusLevel.full,
                label: tr('Spotify active'),
                tooltip:
                    '${tr('Spotify active')} (${media!.playerIdentity.isNotEmpty ? media.playerIdentity : media.playerName})',
              ),
          ],
        ),
        const SizedBox(height: 10),

        // Plain-language explanation of direct vs DRM external playback
        Card(
          key: const ValueKey('music-how-it-works-card'),
          color: theme.colorScheme.surfaceContainerHighest.withValues(
            alpha: 0.45,
          ),
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.info_outline_rounded,
                      size: 18,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        tr(
                          'Radio & Podcasts play directly inside this app. Apple Music, Spotify & Amazon Music are DRM-protected — clicking Play opens them in your browser or desktop player, and playback controls sync back here automatically.',
                        ),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    key: const ValueKey('music-open-guide-btn'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    icon: const Icon(Icons.menu_book_rounded, size: 16),
                    label: Text(tr('Step-by-step guide')),
                    onPressed: () => unawaited(
                      showRemotePlaybackGuideDialog(
                        context,
                        onOpenMusicSettings: widget.onOpenMusicSettings,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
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
          statusLevel: model.isSpotifyConnected
              ? ServiceStatusLevel.full
              : ServiceStatusLevel.none,
          statusLabel: model.isSpotifyConnected
              ? tr('Connected · Remote control')
              : tr('Links only · Not connected'),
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
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      tr(
                        'Paste Spotify links or play in the Spotify app/browser for instant media controls. Connect your Spotify account in Settings to search, browse playlists & use Spotify Queue (Premium).',
                      ),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      key: const ValueKey('spotify-link-field'),
                      controller: _spotifyLinkCtrl,
                      decoration: InputDecoration(
                        hintText: 'https://open.spotify.com/...',
                        errorText: _spotifyLinkError,
                      ),
                      onSubmitted: (_) => _addSpotifyLink(),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            key: const ValueKey('spotify-link-title-field'),
                            controller: _spotifyLinkTitleCtrl,
                            decoration: InputDecoration(
                              hintText: tr('Title (optional)'),
                            ),
                            onSubmitted: (_) => _addSpotifyLink(),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.icon(
                          key: const ValueKey('spotify-link-add'),
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: Text(tr('Add')),
                          onPressed: _addSpotifyLink,
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.tonalIcon(
                          icon: const Icon(Icons.open_in_new_rounded, size: 16),
                          label: Text(tr('Open Spotify')),
                          onPressed: () => unawaited(
                            openExternalStreamingUri('https://open.spotify.com'),
                          ),
                        ),
                        OutlinedButton.icon(
                          key: const ValueKey('spotify-get-app-btn'),
                          icon: const Icon(Icons.download_rounded, size: 16),
                          label: Text(tr('Get Spotify App')),
                          onPressed: () => unawaited(
                            openExternalStreamingUri(
                              'https://www.spotify.com/download',
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (spotifyFavs.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      for (final item in spotifyFavs)
                        StreamingItemTile(item: item, model: model),
                    ],
                  ],
                ),
        ),
        const SizedBox(height: 12),

        // Apple Music Section (works immediately with zero sign-in via public catalog + link paste)
        Card(
          key: const ValueKey('apple-music-card'),
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Icon(Icons.music_note_rounded, size: 20),
                    Text(
                      'Apple Music',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    ServiceStatusBadge(
                      level: model.isAppleMusicConnected
                          ? ServiceStatusLevel.full
                          : ServiceStatusLevel.partial,
                      label: model.isAppleMusicConnected
                          ? tr('Connected · Private library')
                          : model.isAppleMusicCatalogConfigured
                          ? tr('Catalog API only')
                          : tr('Search ready · External player'),
                    ),
                    TextButton.icon(
                      icon: const Icon(Icons.open_in_new_rounded, size: 16),
                      label: Text(tr('Open Web Player')),
                      onPressed: () => unawaited(
                        openExternalStreamingUri('https://music.apple.com'),
                      ),
                    ),
                    if (Platform.isWindows)
                      TextButton.icon(
                        key: const ValueKey('apple-music-store-btn'),
                        icon: const Icon(Icons.download_rounded, size: 16),
                        label: Text(tr('Apple Music App')),
                        onPressed: () => unawaited(
                          openExternalStreamingUri(
                            'https://apps.microsoft.com/detail/9pfhdd62mxs1',
                          ),
                        ),
                      ),
                    TextButton.icon(
                      key: const ValueKey('apple-music-cider-btn'),
                      icon: const Icon(Icons.desktop_windows_rounded, size: 16),
                      label: Text(
                        Platform.isWindows
                            ? 'Cider'
                            : tr('Cider Desktop App'),
                      ),
                      onPressed: () => unawaited(
                        openExternalStreamingUri('https://cider.sh'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  Platform.isWindows
                      ? tr(
                          'Full songs play via your signed-in browser (music.apple.com), the official Apple Music app, or Cider — playback controls appear at the top once playing.',
                        )
                      : tr(
                          'Full songs play via your signed-in browser (music.apple.com) or the Cider desktop app — playback controls appear at the top once playing.',
                        ),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('apple-music-search-field'),
                        controller: _appleSearch,
                        decoration: InputDecoration(
                          hintText: tr(
                            'Artist or song name, or paste an Apple Music link…',
                          ),
                          prefixIcon: const Icon(Icons.search_rounded, size: 18),
                          suffixIcon: IconButton(
                            tooltip: tr('Search Apple Music'),
                            icon: const Icon(
                              Icons.arrow_forward_rounded,
                              size: 18,
                            ),
                            onPressed: () => unawaited(_loadApplePlaylists()),
                          ),
                        ),
                        onSubmitted: (_) => unawaited(_loadApplePlaylists()),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Tooltip(
                      message: tr('Search results limit'),
                      child: DropdownButton<int>(
                        key: const ValueKey('apple-music-limit-dropdown'),
                        value: _appleSearchLimit,
                        isDense: true,
                        underline: const SizedBox.shrink(),
                        items: const [
                          DropdownMenuItem(value: 10, child: Text('10')),
                          DropdownMenuItem(value: 20, child: Text('20')),
                          DropdownMenuItem(value: 30, child: Text('30')),
                        ],
                        onChanged: (v) {
                          if (v != null) setState(() => _appleSearchLimit = v);
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (_appleLoading)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Center(
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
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
                else if (_appleItems.isNotEmpty)
                  for (final item in _appleItems)
                    StreamingItemTile(item: item, model: model)
                else if (_appleSearched)
                  Text(
                    tr('No matching Apple Music songs found.'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  )
                else if (appleFavs.isEmpty)
                  Text(
                    tr(
                      'Search above or paste any music.apple.com link to save and open it.',
                    ),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                if (appleFavs.isNotEmpty) ...[
                  if (_appleItems.isNotEmpty) const Divider(height: 16),
                  for (final item in appleFavs)
                    StreamingItemTile(item: item, model: model),
                ],
              ],
            ),
          ),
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
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Icon(Icons.podcasts_rounded, size: 20),
                    Text(
                      'Apple Podcasts',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    ServiceStatusBadge(
                      level: ServiceStatusLevel.full,
                      label: tr('Ready · Public directory'),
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
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Icon(Icons.music_video_rounded, size: 20),
                    Text(
                      'Amazon Music',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    ServiceStatusBadge(
                      level: ServiceStatusLevel.none,
                      label: tr('Links only · No sign-in'),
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
    required this.statusLevel,
    required this.statusLabel,
    required this.onConnect,
    this.child,
  });

  final String title;
  final IconData icon;
  final bool connected;
  final ServiceStatusLevel statusLevel;
  final String statusLabel;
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
            Wrap(
              spacing: 8,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Icon(icon, size: 20),
                    Text(
                      title,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    ServiceStatusBadge(
                      level: statusLevel,
                      label: statusLabel,
                    ),
                  ],
                ),
                if (!connected)
                  OutlinedButton(
                    key: const ValueKey('spotify-connect-settings-btn'),
                    onPressed: onConnect,
                    child: Text(tr('Connect in Settings')),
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
                StreamingProvider.appleMusic => Icons.music_note_rounded,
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
