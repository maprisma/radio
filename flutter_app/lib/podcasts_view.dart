import 'dart:async';

import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'playlists_panel.dart';
import 'radio_model.dart';

/// Dedicated Podcasts workspace: search podcast shows or topic episodes,
/// paste HTTPS RSS feed URLs, manage subscriptions, and play/resume episodes.
class PodcastsView extends StatefulWidget {
  const PodcastsView({
    super.key,
    required this.model,
    required this.onPlayContribution,
    required this.onToggleQueue,
    this.searchFocusNode,
  });

  final RadioModel model;
  final ValueChanged<AudioContribution> onPlayContribution;
  final ValueChanged<AudioContribution> onToggleQueue;
  final FocusNode? searchFocusNode;

  @override
  State<PodcastsView> createState() => _PodcastsViewState();
}

class _PodcastsViewState extends State<PodcastsView> {
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _episodeFilterCtrl = TextEditingController();
  String _episodeFilter = '';
  String _lastModelQuery = '';

  @override
  void initState() {
    super.initState();
    _lastModelQuery = widget.model.podcastQuery;
    _searchCtrl.text = _lastModelQuery;
    widget.model.addListener(_syncFromModel);
  }

  @override
  void didUpdateWidget(covariant PodcastsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.model != widget.model) {
      oldWidget.model.removeListener(_syncFromModel);
      widget.model.addListener(_syncFromModel);
      _lastModelQuery = widget.model.podcastQuery;
      _searchCtrl.text = _lastModelQuery;
    }
  }

  void _syncFromModel() {
    final q = widget.model.podcastQuery;
    if (q != _lastModelQuery) {
      _lastModelQuery = q;
      if (_searchCtrl.text != q) {
        _searchCtrl.value = TextEditingValue(
          text: q,
          selection: TextSelection.collapsed(offset: q.length),
        );
      }
    }
  }

  @override
  void dispose() {
    widget.model.removeListener(_syncFromModel);
    _searchCtrl.dispose();
    _episodeFilterCtrl.dispose();
    super.dispose();
  }

  void _submitSearch() {
    widget.model.setPodcastQuery(_searchCtrl.text, immediate: true);
  }

  Future<void> _openAddRssDialog() async {
    final ctrl = TextEditingController();
    String? error;
    final url = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          key: const ValueKey('podcast-add-rss-dialog'),
          title: Text(tr('Add RSS or Apple Podcasts URL')),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: TextField(
              key: const ValueKey('podcast-rss-url-input'),
              controller: ctrl,
              autofocus: true,
              decoration: InputDecoration(
                labelText: tr('HTTPS RSS or podcasts.apple.com URL'),
                hintText: 'https://podcasts.apple.com/… or https://example.org/feed.xml',
                errorText: error,
              ),
              onSubmitted: (_) {
                final raw = ctrl.text.trim();
                if (!raw.toLowerCase().startsWith('https://')) {
                  setDialogState(
                    () => error = tr(
                      'Only public https:// podcast RSS feed URLs are supported.',
                    ),
                  );
                  return;
                }
                Navigator.of(ctx).pop(raw);
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(tr('Cancel')),
            ),
            FilledButton(
              key: const ValueKey('podcast-rss-submit'),
              onPressed: () {
                final raw = ctrl.text.trim();
                if (!raw.toLowerCase().startsWith('https://')) {
                  setDialogState(
                    () => error = tr(
                      'Only public https:// podcast RSS feed URLs are supported.',
                    ),
                  );
                  return;
                }
                Navigator.of(ctx).pop(raw);
              },
              child: Text(tr('Add feed')),
            ),
          ],
        ),
      ),
    );
    ctrl.dispose();
    if (url == null || !mounted) return;
    widget.model.setPodcastMode('shows');
    widget.model.setPodcastQuery(url, immediate: true);
  }

  Future<void> _openAddYouTubeDialog() async {
    final ctrl = TextEditingController();
    final url = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('podcast-add-youtube-dialog'),
        title: Text(tr('Follow YouTube channel')),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: TextField(
            key: const ValueKey('podcast-youtube-url-input'),
            controller: ctrl,
            autofocus: true,
            decoration: InputDecoration(
              labelText: tr('Channel URL or @handle'),
              hintText: 'https://www.youtube.com/@handle',
            ),
            onSubmitted: (_) => Navigator.of(ctx).pop(ctrl.text.trim()),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(tr('Cancel')),
          ),
          FilledButton(
            key: const ValueKey('podcast-youtube-submit'),
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: Text(tr('Follow')),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (url == null || url.isEmpty || !mounted) return;
    widget.model.setPodcastMode('youtube');
    unawaited(widget.model.openYouTubeChannelInput(url));
  }

  String _fmtDuration(int? sec) {
    if (sec == null || sec <= 0) return '';
    final m = sec ~/ 60;
    final h = m ~/ 60;
    final rem = m % 60;
    if (h > 0) return '${h}h ${rem}m';
    return '${m}m';
  }

  String _fmtPos(double sec) {
    final total = sec.round();
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  String _fmtDate(String raw) {
    if (raw.isEmpty) return '';
    final dt = DateTime.tryParse(raw);
    if (dt == null) return raw.length >= 10 ? raw.substring(0, 10) : raw;
    final local = dt.toLocal();
    return '${local.year}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final model = widget.model;
    final scheme = Theme.of(context).colorScheme;
    final ytEnabled = model.youtubeEnabled;
    final mode = (!ytEnabled && model.podcastMode == 'youtube')
        ? 'shows'
        : model.podcastMode;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Top toolbar: search input, Shows/Episodes mode toggle, language filter.
          Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 340,
                child: TextField(
                  key: const ValueKey('podcast-search-input'),
                  controller: _searchCtrl,
                  focusNode: widget.searchFocusNode,
                  onSubmitted: (_) => _submitSearch(),
                  onChanged: (v) {
                    if (v.trim().isEmpty) model.setPodcastQuery('');
                  },
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: mode == 'youtube'
                        ? tr('Paste YouTube channel URL (/channel/UC… or /@handle)…')
                        : tr('Search podcasts or paste HTTPS RSS URL…'),
                    prefixIcon: Icon(
                      mode == 'youtube'
                          ? Icons.ondemand_video_rounded
                          : Icons.podcasts_rounded,
                      size: 18,
                    ),
                    suffixIcon: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_searchCtrl.text.isNotEmpty)
                          IconButton(
                            tooltip: tr('Clear'),
                            icon: const Icon(Icons.close_rounded, size: 16),
                            onPressed: () {
                              _searchCtrl.clear();
                              model.setPodcastQuery('');
                            },
                          ),
                        IconButton(
                          key: const ValueKey('podcast-search-submit'),
                          tooltip: tr('Search'),
                          icon: const Icon(Icons.search_rounded, size: 18),
                          onPressed: _submitSearch,
                        ),
                      ],
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),
              SegmentedButton<String>(
                key: const ValueKey('podcast-mode-toggle'),
                segments: [
                  ButtonSegment(
                    value: 'shows',
                    label: Text(tr('Shows')),
                    icon: const Icon(Icons.library_music_rounded, size: 16),
                  ),
                  ButtonSegment(
                    value: 'episodes',
                    label: Text(tr('Episodes')),
                    icon: const Icon(Icons.graphic_eq_rounded, size: 16),
                  ),
                  if (ytEnabled)
                    const ButtonSegment(
                      value: 'youtube',
                      label: Text('YouTube'),
                      icon: Icon(Icons.ondemand_video_rounded, size: 16),
                    ),
                ],
                selected: {mode},
                onSelectionChanged: (s) => model.setPodcastMode(s.first),
                showSelectedIcon: false,
                style: ButtonStyle(
                  visualDensity: VisualDensity.compact,
                ),
              ),
              if (mode != 'youtube')
                DropdownButton<String>(
                  key: const ValueKey('podcast-lang-filter'),
                  value: model.podcastLanguage,
                  isDense: true,
                  underline: const SizedBox.shrink(),
                  items: [
                    DropdownMenuItem(value: '', child: Text(tr('All languages'))),
                    const DropdownMenuItem(value: 'de', child: Text('DE')),
                    const DropdownMenuItem(value: 'en', child: Text('EN')),
                    const DropdownMenuItem(value: 'fr', child: Text('FR')),
                  ],
                  onChanged: (v) {
                    if (v != null) model.setPodcastLanguage(v);
                  },
                ),
              OutlinedButton.icon(
                key: const ValueKey('podcast-add-rss'),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                ),
                onPressed: _openAddRssDialog,
                icon: const Icon(Icons.rss_feed_rounded, size: 16),
                label: Text(tr('RSS')),
              ),
              if (ytEnabled)
                OutlinedButton.icon(
                  key: const ValueKey('podcast-add-youtube'),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                  ),
                  onPressed: _openAddYouTubeDialog,
                  icon: const Icon(Icons.ondemand_video_rounded, size: 16),
                  label: Text(tr('Add channel')),
                ),
            ],
          ),
          if (model.podcastError != null ||
              (mode == 'youtube' && model.youtubeError != null)) ...[
            const SizedBox(height: 8),
            Text(
              (mode == 'youtube' && model.youtubeError != null)
                  ? model.youtubeError!
                  : model.podcastError!,
              style: TextStyle(color: scheme.error, fontSize: 12),
            ),
          ],
          const SizedBox(height: 12),
          Expanded(
            child: mode == 'youtube'
                ? _buildYouTubeWorkspace(context)
                : mode == 'episodes' &&
                    model.podcastQuery.trim().isNotEmpty &&
                    !model.podcastQuery.trim().toLowerCase().startsWith('https://') &&
                    model.selectedPodcastShow == null &&
                    !model.podcastFeedLoading &&
                    model.podcastFeedError == null
                ? _buildEpisodeSearchResults(context)
                : LayoutBuilder(
                    builder: (context, constraints) {
                      final wide = constraints.maxWidth >= 720;
                      if (wide) {
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SizedBox(
                              width: 310,
                              child: _buildShowsPane(context),
                            ),
                            const SizedBox(width: 14),
                            Expanded(child: _buildShowDetailPane(context)),
                          ],
                        );
                      }
                      if (model.selectedPodcastShow != null ||
                          model.podcastFeedLoading ||
                          model.podcastFeedError != null) {
                        return _buildShowDetailPane(context, compactBack: true);
                      }
                      return _buildShowsPane(context);
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildEpisodeSearchResults(BuildContext context) {
    final model = widget.model;
    final scheme = Theme.of(context).colorScheme;
    if (model.podcastSearching) {
      return const Center(child: CircularProgressIndicator());
    }
    final eps = model.podcastEpisodeResults;
    if (eps.isEmpty) {
      return Center(
        child: Text(
          tr('No matching podcast episodes found.'),
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
      );
    }
    return ListView.separated(
      itemCount: eps.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, i) => _buildEpisodeTile(context, eps[i], showShowName: true),
    );
  }

  Widget _buildShowsPane(BuildContext context) {
    final model = widget.model;
    final scheme = Theme.of(context).colorScheme;
    final subs = model.podcastSubscriptions;
    final results = model.podcastShowResults;
    final hasQuery = model.podcastQuery.trim().isNotEmpty;

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: ListView(
          children: [
            if (model.podcastSearching)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Center(child: CircularProgressIndicator()),
              ),
            if (hasQuery && !model.podcastSearching) ...[
              Text(
                tr('Search results'),
                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 6),
              if (results.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Text(
                    tr('No podcasts found.'),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                )
              else
                for (final show in results) _buildShowTile(context, show),
              const Divider(height: 20),
            ],
            Text(
              tr('My podcasts'),
              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w700,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 6),
            if (subs.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  tr('Search for a podcast or paste an HTTPS RSS feed URL to subscribe.'),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              )
            else
              for (final show in subs) _buildShowTile(context, show),
          ],
        ),
      ),
    );
  }

  Widget _buildShowTile(BuildContext context, PodcastShow show) {
    final model = widget.model;
    final scheme = Theme.of(context).colorScheme;
    final selected = model.selectedPodcastShow?.id == show.id;
    final subscribed = model.isPodcastSubscribed(show.id);
    final favorited = model.isPodcastFavorite(show.id);

    return ListTile(
      key: ValueKey('podcast-show-${show.id}'),
      dense: true,
      selected: selected,
      selectedTileColor: scheme.primaryContainer.withValues(alpha: 0.35),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      leading: CircleAvatar(
        radius: 16,
        backgroundColor: scheme.surfaceContainerHighest,
        child: Icon(Icons.podcasts_rounded, size: 18, color: scheme.primary),
      ),
      title: Text(
        show.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      subtitle: show.author.isNotEmpty
          ? Text(show.author, maxLines: 1, overflow: TextOverflow.ellipsis)
          : null,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            key: ValueKey('podcast-fav-${show.id}'),
            tooltip: favorited
                ? tr('Remove from favorites')
                : tr('Add to favorites'),
            visualDensity: VisualDensity.compact,
            icon: Icon(
              favorited ? Icons.star_rounded : Icons.star_outline_rounded,
              size: 18,
              color: favorited ? scheme.primary : scheme.onSurfaceVariant,
            ),
            onPressed: () => model.toggleFavoritePodcast(show),
          ),
          IconButton(
            key: ValueKey('podcast-sub-${show.id}'),
            tooltip: subscribed ? tr('Unsubscribe') : tr('Subscribe'),
            visualDensity: VisualDensity.compact,
            icon: Icon(
              subscribed ? Icons.bookmark_rounded : Icons.bookmark_add_outlined,
              size: 18,
              color: subscribed ? scheme.primary : scheme.onSurfaceVariant,
            ),
            onPressed: () {
              if (subscribed) {
                model.unsubscribePodcast(show.id);
              } else {
                model.subscribePodcast(show);
              }
            },
          ),
        ],
      ),
      onTap: () {
        setState(() {
          _episodeFilter = '';
          _episodeFilterCtrl.clear();
        });
        unawaited(model.openPodcastShow(show));
      },
    );
  }

  Widget _buildShowDetailPane(BuildContext context, {bool compactBack = false}) {
    final model = widget.model;
    final scheme = Theme.of(context).colorScheme;
    final show = model.selectedPodcastShow;

    if (show == null) {
      if (model.podcastFeedLoading) {
        return Card(
          margin: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (compactBack)
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                  child: TextButton.icon(
                    onPressed: model.clearSelectedPodcastShow,
                    icon: const Icon(Icons.arrow_back_rounded, size: 18),
                    label: Text(tr('Back')),
                  ),
                ),
              const Expanded(child: Center(child: CircularProgressIndicator())),
            ],
          ),
        );
      }
      if (model.podcastFeedError != null) {
        return Card(
          margin: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (compactBack)
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                  child: TextButton.icon(
                    onPressed: model.clearSelectedPodcastShow,
                    icon: const Icon(Icons.arrow_back_rounded, size: 18),
                    label: Text(tr('Back')),
                  ),
                ),
              Expanded(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      model.podcastFeedError!,
                      style: TextStyle(color: scheme.error),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      }
      return Card(
        margin: EdgeInsets.zero,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.podcasts_rounded,
                  size: 40,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
                ),
                const SizedBox(height: 10),
                Text(
                  tr('Select a podcast to browse its episodes'),
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final subscribed = model.isPodcastSubscribed(show.id);
    final favorited = model.isPodcastFavorite(show.id);
    final filterLower = _episodeFilter.trim().toLowerCase();
    final episodes = filterLower.isEmpty
        ? model.selectedPodcastEpisodes
        : model.selectedPodcastEpisodes
            .where(
              (e) =>
                  e.title.toLowerCase().contains(filterLower) ||
                  e.summary.toLowerCase().contains(filterLower),
            )
            .toList();

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (compactBack)
                  IconButton(
                    icon: const Icon(Icons.arrow_back_rounded),
                    onPressed: model.clearSelectedPodcastShow,
                  ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        show.title,
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (show.author.isNotEmpty)
                        Text(
                          show.author,
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      if (show.description.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(
                          show.description,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                IconButton(
                  key: const ValueKey('podcast-detail-favorite'),
                  tooltip: favorited
                      ? tr('Remove from favorites')
                      : tr('Add to favorites'),
                  icon: Icon(
                    favorited
                        ? Icons.star_rounded
                        : Icons.star_outline_rounded,
                    size: 20,
                    color: favorited ? scheme.primary : scheme.onSurfaceVariant,
                  ),
                  onPressed: () => model.toggleFavoritePodcast(show),
                ),
                const SizedBox(width: 4),
                FilledButton.tonalIcon(
                  key: const ValueKey('podcast-detail-subscribe'),
                  onPressed: () {
                    if (subscribed) {
                      model.unsubscribePodcast(show.id);
                    } else {
                      model.subscribePodcast(show);
                    }
                  },
                  icon: Icon(
                    subscribed ? Icons.check_rounded : Icons.add_rounded,
                    size: 16,
                  ),
                  label: Text(subscribed ? tr('Subscribed') : tr('Subscribe')),
                ),
                const SizedBox(width: 6),
                IconButton(
                  tooltip: tr('Refresh'),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  onPressed: model.podcastFeedLoading
                      ? null
                      : () => model.openPodcastShow(show, forceRefresh: true),
                ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _episodeFilterCtrl,
              onChanged: (v) => setState(() => _episodeFilter = v),
              decoration: InputDecoration(
                isDense: true,
                hintText: tr('Filter episodes…'),
                prefixIcon: const Icon(Icons.filter_list_rounded, size: 16),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
            const SizedBox(height: 10),
            if (model.podcastFeedLoading)
              const Expanded(child: Center(child: CircularProgressIndicator()))
            else if (model.podcastFeedError != null)
              Expanded(
                child: Center(
                  child: Text(
                    model.podcastFeedError!,
                    style: TextStyle(color: scheme.error),
                  ),
                ),
              )
            else if (episodes.isEmpty)
              Expanded(
                child: Center(
                  child: Text(
                    tr('No episodes found.'),
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                ),
              )
            else
              Expanded(
                child: ListView.separated(
                  itemCount: episodes.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (context, i) => _buildEpisodeTile(context, episodes[i]),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildEpisodeTile(
    BuildContext context,
    AudioContribution ep, {
    bool showShowName = false,
  }) {
    final model = widget.model;
    final scheme = Theme.of(context).colorScheme;
    final playing = model.playback.isOnDemand &&
        model.playback.contribution != null &&
        podcastProgressKey(model.playback.contribution!) == podcastProgressKey(ep);
    final epKey = podcastProgressKey(ep);
    final queuedItem = model.topicQueue
        .where((q) => q.id == ep.id || podcastProgressKey(q) == epKey)
        .firstOrNull;
    final queued = queuedItem != null;
    final progress = model.podcastProgressFor(ep);
    final meta = <String>[
      if (showShowName && ep.showTitle.isNotEmpty) ep.showTitle,
      if (_fmtDate(ep.publishedAt).isNotEmpty) _fmtDate(ep.publishedAt),
      if (_fmtDuration(ep.durationSec).isNotEmpty) _fmtDuration(ep.durationSec),
    ].join(' · ');

    return Container(
      decoration: BoxDecoration(
        color: playing
            ? scheme.primaryContainer.withValues(alpha: 0.25)
            : scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: playing
              ? scheme.primary.withValues(alpha: 0.5)
              : scheme.outlineVariant.withValues(alpha: 0.4),
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      ep.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (meta.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        meta,
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (progress != null && progress.completed)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Tooltip(
                    message: tr('Played'),
                    child: Icon(
                      Icons.check_circle_rounded,
                      size: 16,
                      color: scheme.primary,
                    ),
                  ),
                ),
              if (progress != null && progress.canResume)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                    ),
                    onPressed: () {
                      if (playing &&
                          model.playback.status == PlaybackStatus.playing) {
                        unawaited(model.pausePlayback());
                      } else if (playing &&
                          model.playback.status == PlaybackStatus.paused) {
                        unawaited(model.resumePlayback());
                      } else {
                        widget.onPlayContribution(ep);
                      }
                    },
                    icon: Icon(
                      playing && model.playback.status == PlaybackStatus.playing
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                      size: 16,
                    ),
                    label: Text(
                      trf('Resume · {0}', [_fmtPos(progress.positionSec)]),
                      style: const TextStyle(fontSize: 11),
                    ),
                  ),
                ),
              IconButton(
                tooltip: tr('Add to playlist'),
                icon: Icon(
                  Icons.playlist_add_rounded,
                  size: 18,
                  color: scheme.onSurfaceVariant,
                ),
                onPressed: () => unawaited(
                  showAddToPlaylistDialog(context, model, contribution: ep),
                ),
              ),
              IconButton(
                tooltip: queued ? tr('Remove from queue') : tr('Add to queue'),
                icon: Icon(
                  queued ? Icons.queue_music_rounded : Icons.add_to_queue_rounded,
                  size: 18,
                  color: queued ? scheme.primary : scheme.onSurfaceVariant,
                ),
                onPressed: () => widget.onToggleQueue(queuedItem ?? ep),
              ),
              if (progress == null || !progress.canResume)
                IconButton(
                  tooltip: tr('Play'),
                  icon: ep.providerId == 'youtube_audio' &&
                          model.youtubeResolvingVideoId != null &&
                          model.youtubeResolvingVideoId ==
                              extractYouTubeVideoId(ep.id)
                      ? const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(
                          playing &&
                                  model.playback.status ==
                                      PlaybackStatus.playing
                              ? Icons.pause_circle_filled_rounded
                              : Icons.play_circle_filled_rounded,
                          size: 26,
                          color: scheme.primary,
                        ),
                  onPressed: () {
                    if (playing &&
                        model.playback.status == PlaybackStatus.playing) {
                      unawaited(model.pausePlayback());
                    } else if (playing &&
                        model.playback.status == PlaybackStatus.paused) {
                      unawaited(model.resumePlayback());
                    } else {
                      widget.onPlayContribution(ep);
                    }
                  },
                ),
            ],
          ),
          if (ep.summary.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              ep.summary,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
          if (progress != null && progress.fraction > 0 && !progress.completed) ...[
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: progress.fraction,
                minHeight: 4,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildYouTubeWorkspace(BuildContext context) {
    final model = widget.model;
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 720;
        if (wide) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(width: 310, child: _buildYouTubeChannelsPane(context)),
              const SizedBox(width: 14),
              Expanded(child: _buildYouTubeDetailPane(context)),
            ],
          );
        }
        if (model.selectedYouTubeChannel != null ||
            model.youtubeFeedLoading ||
            model.youtubeError != null) {
          return _buildYouTubeDetailPane(context, compactBack: true);
        }
        return _buildYouTubeChannelsPane(context);
      },
    );
  }

  Widget _buildYouTubeChannelsPane(BuildContext context) {
    final model = widget.model;
    final scheme = Theme.of(context).colorScheme;
    final channels = model.youtubeChannels;

    return Card(
      margin: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
            child: Text(
              '${tr('YouTube channels')} (${channels.length})',
              style: Theme.of(
                context,
              ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: channels.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Text(
                        tr(
                          'Paste a YouTube channel URL (/channel/UC… or /@handle) above to follow its audio feed without an API key.',
                        ),
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  )
                : ListView.separated(
                    itemCount: channels.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, i) {
                      final ch = channels[i];
                      final selected =
                          model.selectedYouTubeChannel?.id == ch.id;
                      return ListTile(
                        dense: true,
                        selected: selected,
                        leading: Icon(
                          Icons.ondemand_video_rounded,
                          size: 20,
                          color: selected
                              ? scheme.primary
                              : scheme.onSurfaceVariant,
                        ),
                        title: Text(
                          ch.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          ch.handle.isNotEmpty ? ch.handle : ch.id,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11),
                        ),
                        trailing: IconButton(
                          tooltip: tr('Unsubscribe'),
                          icon: const Icon(Icons.delete_outline_rounded, size: 18),
                          onPressed: () =>
                              model.unsubscribeYouTubeChannel(ch.id),
                        ),
                        onTap: () => unawaited(model.openYouTubeChannel(ch)),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildYouTubeDetailPane(
    BuildContext context, {
    bool compactBack = false,
  }) {
    final model = widget.model;
    final scheme = Theme.of(context).colorScheme;
    final channel = model.selectedYouTubeChannel;

    if (channel == null) {
      if (model.youtubeFeedLoading) {
        return Card(
          margin: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (compactBack)
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                  child: TextButton.icon(
                    onPressed: model.clearSelectedYouTubeChannel,
                    icon: const Icon(Icons.arrow_back_rounded, size: 18),
                    label: Text(tr('Back')),
                  ),
                ),
              const Expanded(child: Center(child: CircularProgressIndicator())),
            ],
          ),
        );
      }
      if (model.youtubeError != null) {
        return Card(
          margin: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (compactBack)
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                  child: TextButton.icon(
                    onPressed: model.clearSelectedYouTubeChannel,
                    icon: const Icon(Icons.arrow_back_rounded, size: 18),
                    label: Text(tr('Back')),
                  ),
                ),
              Expanded(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      model.youtubeError!,
                      style: TextStyle(color: scheme.error),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      }
      return Card(
        margin: EdgeInsets.zero,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.ondemand_video_rounded,
                  size: 40,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
                ),
                const SizedBox(height: 10),
                Text(
                  tr('Select a YouTube channel to listen audio-only'),
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final entries = model.selectedYouTubeEntries;
    final subbed = model.isYouTubeChannelSubscribed(channel.id);

    return Card(
      margin: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
            child: Row(
              children: [
                if (compactBack) ...[
                  IconButton(
                    tooltip: tr('Back'),
                    icon: const Icon(Icons.arrow_back_rounded, size: 20),
                    onPressed: model.clearSelectedYouTubeChannel,
                  ),
                  const SizedBox(width: 4),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        channel.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      Text(
                        channel.handle.isNotEmpty ? channel.handle : channel.id,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: tr('Refresh'),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  onPressed: () => unawaited(model.openYouTubeChannel(channel)),
                ),
                const SizedBox(width: 4),
                FilledButton.tonalIcon(
                  icon: Icon(
                    subbed ? Icons.check_rounded : Icons.add_rounded,
                    size: 16,
                  ),
                  label: Text(subbed ? tr('Subscribed') : tr('Subscribe')),
                  onPressed: () {
                    if (subbed) {
                      model.unsubscribeYouTubeChannel(channel.id);
                    } else {
                      model.subscribeYouTubeChannel(channel);
                    }
                  },
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: model.youtubeFeedLoading
                ? const Center(child: CircularProgressIndicator())
                : entries.isEmpty
                ? Center(
                    child: Text(
                      tr('No entries found in this channel feed.'),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.all(12),
                    itemCount: entries.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (context, i) =>
                        _buildEpisodeTile(context, entries[i]),
                  ),
          ),
        ],
      ),
    );
  }
}
