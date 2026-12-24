import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'playlists_panel.dart';
import 'radio_model.dart';
import 'scroll_row.dart';
import 'theme.dart';

const List<String> _topicSuggestions = [
  'Klima',
  'KI',
  'Wissenschaft',
  'Science',
  'Europe',
  'Jazz',
];

const List<(String code, String labelKey)> _languageFilters = [
  ('', 'All'),
  ('de', 'DE'),
  ('en', 'EN'),
  ('fr', 'FR'),
];

const List<String> _broadcasterFilters = [
  '',
  'ARD',
  'Dlf',
  'BBC',
  'NPR',
  'Radio France',
  'ORF',
  'SRF',
  'CBC',
  'Podcasts',
];

/// Responsive topic search workspace for national & international public radio
/// reports, features, and podcast episodes.
class TopicSearchView extends StatefulWidget {
  const TopicSearchView({
    super.key,
    required this.model,
    required this.onPlayContribution,
    required this.onOpenUrl,
    this.onAskAi,
    this.searchFocusNode,
  });

  final RadioModel model;
  final void Function(AudioContribution contribution) onPlayContribution;
  final void Function(String url) onOpenUrl;
  final VoidCallback? onAskAi;
  final FocusNode? searchFocusNode;

  @override
  State<TopicSearchView> createState() => _TopicSearchViewState();
}

class _TopicSearchViewState extends State<TopicSearchView> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.model.topicQuery,
  );

  @override
  void didUpdateWidget(covariant TopicSearchView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_controller.text != widget.model.topicQuery) {
      _controller.value = TextEditingValue(
        text: widget.model.topicQuery,
        selection: TextSelection.collapsed(
          offset: widget.model.topicQuery.length,
        ),
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _pickSuggestion(String term) {
    _controller.value = TextEditingValue(
      text: term,
      selection: TextSelection.collapsed(offset: term.length),
    );
    widget.model.setTopicQuery(term, immediate: true);
  }

  String _formatDate(AudioContribution item) {
    final dt = item.publishedDate?.toLocal();
    if (dt == null) return '';
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  String _formatErrorSummary(List<TopicProviderError> errors) {
    final hasGeo = errors.any((e) => e.kind == TopicErrorKind.geoBlocked);
    final hasTimeout = errors.any((e) => e.kind == TopicErrorKind.timeout);
    final providers = errors.map((e) => e.providerLabel).toSet().join(', ');
    if (hasGeo) {
      return trf('Some sources are geo-blocked or unavailable ({0}).', [
        providers,
      ]);
    }
    if (hasTimeout) {
      return trf('Some sources timed out ({0}).', [providers]);
    }
    return trf('Could not reach all sources ({0}).', [providers]);
  }

  double _measureTextWidth(
    String text,
    TextStyle? style,
    TextScaler textScaler,
    TextDirection textDirection,
  ) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      maxLines: 1,
      textDirection: textDirection,
      textScaler: textScaler,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    final model = widget.model;
    final results = model.topicResults;
    final errors = model.topicErrors;
    final loading = model.topicLoading;
    final hasQuery = model.topicQuery.trim().isNotEmpty;
    final activeContributionId = model.playback.isOnDemand
        ? model.playback.contribution?.id
        : null;
    final isPlaying = model.playback.isActive;

    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(radii.radius),
        border: Border.all(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Top search + filter bar
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Search input + Mode + Sort toggle
                      LayoutBuilder(
                        builder: (ctx, c) {
                          final searchField = TextField(
                            key: const ValueKey('topic-search-input'),
                            controller: _controller,
                            focusNode: widget.searchFocusNode,
                            onChanged: model.setTopicQuery,
                            onSubmitted: (_) => unawaited(model.searchTopics()),
                            decoration: InputDecoration(
                              hintText: tr(
                                'Search radio reports & episodes by topic…',
                              ),
                              prefixIcon: const Icon(
                                Icons.search_rounded,
                                size: 19,
                              ),
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 10,
                              ),
                              suffixIcon: hasQuery
                                  ? IconButton(
                                      key: const ValueKey('topic-search-clear'),
                                      tooltip: tr('Clear search'),
                                      iconSize: 18,
                                      onPressed: () {
                                        _controller.clear();
                                        model.setTopicQuery('');
                                      },
                                      icon: const Icon(Icons.close_rounded),
                                    )
                                  : null,
                            ),
                          );

                          final modeControl = Container(
                            padding: const EdgeInsets.all(2),
                            decoration: BoxDecoration(
                              color: scheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(
                                radii.control,
                              ),
                            ),
                            child: Wrap(
                              spacing: 0,
                              runSpacing: 2,
                              children: [
                                _SortPill(
                                  key: const ValueKey('topic-mode-ondemand'),
                                  label: tr('On-demand'),
                                  selected: !model.topicPlannedMode,
                                  onTap: () => model.setTopicPlannedMode(false),
                                ),
                                _SortPill(
                                  key: const ValueKey('topic-mode-planned'),
                                  label: tr('Planned'),
                                  selected: model.topicPlannedMode,
                                  onTap: () => model.setTopicPlannedMode(true),
                                ),
                              ],
                            ),
                          );

                          final sortControl = model.topicPlannedMode
                              ? null
                              : Container(
                                  padding: const EdgeInsets.all(2),
                                  decoration: BoxDecoration(
                                    color: scheme.surfaceContainerHighest,
                                    borderRadius: BorderRadius.circular(
                                      radii.control,
                                    ),
                                  ),
                                  child: Wrap(
                                    spacing: 0,
                                    runSpacing: 2,
                                    children: [
                                      _SortPill(
                                        key: const ValueKey(
                                          'topic-sort-relevance',
                                        ),
                                        label: tr('Relevance'),
                                        selected:
                                            model.topicSortMode ==
                                            TopicSortMode.relevance,
                                        onTap: () => model.setTopicSortMode(
                                          TopicSortMode.relevance,
                                        ),
                                      ),
                                      _SortPill(
                                        key: const ValueKey(
                                          'topic-sort-newest',
                                        ),
                                        label: tr('Newest'),
                                        selected:
                                            model.topicSortMode ==
                                            TopicSortMode.newest,
                                        onTap: () => model.setTopicSortMode(
                                          TopicSortMode.newest,
                                        ),
                                      ),
                                    ],
                                  ),
                                );

                          final askAiButton = widget.onAskAi == null
                              ? null
                              : OutlinedButton.icon(
                                  key: const ValueKey('topic-ask-ai'),
                                  onPressed: widget.onAskAi,
                                  style: OutlinedButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 8,
                                    ),
                                  ),
                                  icon: Icon(
                                    Icons.auto_awesome_rounded,
                                    size: 16,
                                    color: scheme.primary,
                                  ),
                                  label: Text(tr('Ask AI for themes')),
                                );

                          // Measure actual rendered label widths (respecting active
                          // locale, font, and textScaler) plus paddings and 8px gaps
                          // so the desktop Row never overflows and searchField keeps
                          // at least 240px of usable width.
                          final textScaler = MediaQuery.textScalerOf(ctx);
                          final textDirection = Directionality.of(ctx);
                          final pillStyle = theme.textTheme.labelSmall
                              ?.copyWith(fontWeight: FontWeight.w600);
                          final buttonStyle = theme.textTheme.labelLarge;
                          double pillGroupWidth(String a, String b) =>
                              4.0 +
                              (20.0 +
                                  _measureTextWidth(
                                    a,
                                    pillStyle,
                                    textScaler,
                                    textDirection,
                                  )) +
                              (20.0 +
                                  _measureTextWidth(
                                    b,
                                    pillStyle,
                                    textScaler,
                                    textDirection,
                                  )) +
                              4.0;
                          final controlsWidth =
                              (askAiButton != null
                                  ? 8.0 +
                                        48.0 +
                                        _measureTextWidth(
                                          tr('Ask AI for themes'),
                                          buttonStyle,
                                          textScaler,
                                          textDirection,
                                        )
                                  : 0.0) +
                              8.0 +
                              pillGroupWidth(tr('On-demand'), tr('Planned')) +
                              (sortControl != null
                                  ? 8.0 +
                                        pillGroupWidth(
                                          tr('Relevance'),
                                          tr('Newest'),
                                        )
                                  : 0.0);
                          final narrow = c.maxWidth < 240.0 + controlsWidth;

                          if (narrow) {
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                searchField,
                                const SizedBox(height: 6),
                                Wrap(
                                  alignment: WrapAlignment.end,
                                  spacing: 6,
                                  runSpacing: 6,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    ?askAiButton,
                                    modeControl,
                                    ?sortControl,
                                  ],
                                ),
                              ],
                            );
                          }
                          return Row(
                            children: [
                              Expanded(child: searchField),
                              if (askAiButton != null) ...[
                                const SizedBox(width: 8),
                                askAiButton,
                              ],
                              const SizedBox(width: 8),
                              modeControl,
                              if (sortControl != null) ...[
                                const SizedBox(width: 8),
                                sortControl,
                              ],
                            ],
                          );
                        },
                      ),

                      const SizedBox(height: 8),

                      // Quick topic suggestions
                      ScrollRow(
                        keyPrefix: 'topic-suggestions',
                        height: 30,
                        fadeColor: scheme.surfaceContainerLow,
                        builder: (context, controller) => ListView.separated(
                          controller: controller,
                          scrollDirection: Axis.horizontal,
                          itemCount: _topicSuggestions.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 6),
                          itemBuilder: (_, i) {
                            final term = _topicSuggestions[i];
                            return ActionChip(
                              key: ValueKey('topic-suggestion-$term'),
                              visualDensity: VisualDensity.compact,
                              label: Text(term),
                              onPressed: () => _pickSuggestion(term),
                            );
                          },
                        ),
                      ),

                      const SizedBox(height: 6),

                      // Language filter row
                      ScrollRow(
                        keyPrefix: 'topic-languages',
                        height: 32,
                        fadeColor: scheme.surfaceContainerLow,
                        builder: (context, controller) => ListView(
                          controller: controller,
                          scrollDirection: Axis.horizontal,
                          children: [
                            Center(
                              child: Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: Text(
                                  '${tr('Language')}:',
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                            for (final (code, labelKey) in _languageFilters)
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: ChoiceChip(
                                  key: ValueKey(
                                    'topic-lang-${code.isEmpty ? 'all' : code}',
                                  ),
                                  selected: model.topicLanguage == code,
                                  showCheckmark: false,
                                  visualDensity: VisualDensity.compact,
                                  label: Text(
                                    code.isEmpty ? tr(labelKey) : labelKey,
                                  ),
                                  onSelected: (_) =>
                                      model.setTopicLanguage(code),
                                ),
                              ),
                          ],
                        ),
                      ),

                      const SizedBox(height: 4),

                      // Broadcaster filter row
                      ScrollRow(
                        keyPrefix: 'topic-broadcasters',
                        height: 32,
                        fadeColor: scheme.surfaceContainerLow,
                        builder: (context, controller) => ListView(
                          controller: controller,
                          scrollDirection: Axis.horizontal,
                          children: [
                            Center(
                              child: Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: Text(
                                  '${tr('Broadcaster')}:',
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                            for (final bc in _broadcasterFilters)
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: ChoiceChip(
                                  key: ValueKey(
                                    'topic-bc-${bc.isEmpty ? 'all' : bc}',
                                  ),
                                  selected: model.topicBroadcaster == bc,
                                  showCheckmark: false,
                                  visualDensity: VisualDensity.compact,
                                  label: Text(
                                    bc.isEmpty
                                        ? tr('All')
                                        : (bc == 'Podcasts'
                                              ? tr('Podcasts')
                                              : bc),
                                  ),
                                  onSelected: (_) =>
                                      model.setTopicBroadcaster(bc),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),

                if (loading)
                  const LinearProgressIndicator(minHeight: 2)
                else
                  Divider(height: 1, color: scheme.outlineVariant),

                // Non-fatal error / geo-block / timeout banner
                if (errors.isNotEmpty)
                  Container(
                    key: const ValueKey('topic-error-banner'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    color: scheme.errorContainer.withValues(alpha: 0.55),
                    child: Row(
                      children: [
                        Icon(
                          Icons.warning_amber_rounded,
                          size: 18,
                          color: scheme.onErrorContainer,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _formatErrorSummary(errors),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onErrorContainer,
                            ),
                          ),
                        ),
                        TextButton(
                          key: const ValueKey('topic-retry-button'),
                          onPressed: () => unawaited(
                            model.searchTopics(forceRefresh: true),
                          ),
                          child: Text(tr('Retry')),
                        ),
                        IconButton(
                          key: const ValueKey('topic-dismiss-errors'),
                          tooltip: tr('Dismiss'),
                          visualDensity: VisualDensity.compact,
                          iconSize: 16,
                          onPressed: model.dismissTopicErrors,
                          icon: const Icon(Icons.close_rounded),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),

          // Main results area
          if (!hasQuery)
            _FillOrGrow(
              child: _TopicIntroState(
                onPickSuggestion: _pickSuggestion,
                scheme: scheme,
                theme: theme,
              ),
            )
          else if (loading &&
              (model.topicPlannedMode
                  ? model.plannedTopicResult == null
                  : results.isEmpty))
            _FillOrGrow(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const CircularProgressIndicator(),
                      const SizedBox(height: 12),
                      Text(
                        model.topicPlannedMode
                            ? tr('Searching upcoming radio & podcasts…')
                            : tr('Searching radio archives & podcasts…'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            )
          else if (model.topicPlannedMode)
            SliverPadding(
              padding: const EdgeInsets.all(12),
              sliver: SliverToBoxAdapter(
                child: _PlannedTopicResultsSection(
                  model: model,
                  result:
                      model.plannedTopicResult ??
                      const PlannedTopicSearchResult(),
                  onPlayContribution: widget.onPlayContribution,
                  onOpenUrl: widget.onOpenUrl,
                ),
              ),
            )
          else if (model.topicSearched && results.isEmpty)
            _FillOrGrow(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.podcasts_rounded,
                        size: 38,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        tr('No matching contributions found'),
                        style: theme.textTheme.titleSmall,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        tr(
                          'Try another keyword, broaden the language filter, or pick All broadcasters.',
                        ),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.all(12),
              sliver: SliverList.separated(
                itemCount: results.length,
                separatorBuilder: (_, _) => const SizedBox(height: 8),
                itemBuilder: (ctx, i) {
                  final item = results[i];
                  final playingThis =
                      isPlaying && activeContributionId == item.id;
                  final queued = model.isInTopicQueue(item.id);
                  return _ContributionCard(
                    item: item,
                    dateLabel: _formatDate(item),
                    isPlaying: playingThis,
                    isQueued: queued,
                    onPlayOrPause: () {
                      if (playingThis) {
                        unawaited(model.pausePlayback());
                      } else {
                        widget.onPlayContribution(item);
                      }
                    },
                    onToggleQueue: () => model.toggleTopicQueue(item),
                    onAddToPlaylist: () => unawaited(
                      showAddToPlaylistDialog(context, model, contribution: item),
                    ),
                    onOpenWebsite: isSafeHttpsUrl(item.webUrl)
                        ? () => widget.onOpenUrl(item.webUrl)
                        : null,
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

/// Fills the rest of the scroll view and centres [child] in it, or grows
/// with the child (and scrolls) when the window is too short for it.
/// SliverFillRemaining(hasScrollBody: false) measures the child by its
/// intrinsic height, which is too small for wrapping chip rows.
class _PlannedTopicResultsSection extends StatelessWidget {
  const _PlannedTopicResultsSection({
    required this.model,
    required this.result,
    required this.onPlayContribution,
    required this.onOpenUrl,
  });

  final RadioModel model;
  final PlannedTopicSearchResult result;
  final void Function(AudioContribution contribution) onPlayContribution;
  final void Function(String url) onOpenUrl;

  String _formatEpochTime(int epochSec) {
    final dt = DateTime.fromMillisecondsSinceEpoch(epochSec * 1000).toLocal();
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '$y-$m-$d $hh:$mm';
  }

  String _formatIso(String raw) {
    final dt = DateTime.tryParse(raw)?.toLocal();
    if (dt == null) return '';
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '$y-$m-$d $hh:$mm';
  }

  String _kindLabel(PlannedPodcastKind kind) => switch (kind) {
    PlannedPodcastKind.live => tr('Live now'),
    PlannedPodcastKind.pending => tr('Upcoming live'),
    PlannedPodcastKind.scheduled => tr('Scheduled'),
    PlannedPodcastKind.trailer => tr('Preview / trailer'),
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    final radioHits = result.radioHits;
    final podHits = result.podcastHits;

    if (model.topicSearched && radioHits.isEmpty && podHits.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.event_note_rounded,
              size: 38,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
            ),
            const SizedBox(height: 10),
            Text(
              tr('No planned topics found'),
              style: theme.textTheme.titleSmall,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 6),
            Text(
              tr(
                'Radio guides cover up to 7 days ahead; podcasts rarely publish upcoming episodes in advance.',
              ),
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (radioHits.isNotEmpty) ...[
          Text(
            '${tr('Radio (upcoming)')} (${radioHits.length})',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          for (final hit in radioHits) ...[
            Builder(
              builder: (ctx) {
                final playable = model.playableForKnown(hit.station);
                final existing = model.scheduleForProgramme(
                  hit.item.provider,
                  hit.item.id,
                );
                final canSchedule = playable != null &&
                    hit.item.startUtc > model.scheduleNow;
                return Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainer,
                    borderRadius: BorderRadius.circular(radii.control),
                    border: Border.all(color: scheme.outlineVariant),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${_formatEpochTime(hit.item.startUtc)} · ${hit.station.name}',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.primary,
                                fontWeight: FontWeight.w600,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (canSchedule)
                            TextButton.icon(
                              onPressed: existing != null
                                  ? null
                                  : () {
                                      model.scheduleProgramme(
                                        playable,
                                        hit.item,
                                        stopAtEnd: model.programmeStopAtEnd,
                                      );
                                    },
                              icon: Icon(
                                existing != null
                                    ? Icons.check_rounded
                                    : Icons.alarm_add_rounded,
                                size: 15,
                              ),
                              label: Text(
                                existing != null
                                    ? tr('Scheduled')
                                    : tr('Schedule'),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        hit.item.title,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if ((hit.item.description ?? '').isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          hit.item.description!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ],
          const SizedBox(height: 12),
        ],
        Text(
          '${tr('Podcasts (where available)')} (${podHits.length})',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 6),
        if (podHits.isEmpty)
          Text(
            tr(
              'Podcasts rarely publish upcoming episodes in advance — no live streams, scheduled items, or recent trailers matched this topic.',
            ),
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          )
        else
          for (final item in podHits) ...[
            Builder(
              builder: (ctx) {
                final showId = PodcastShow.idForFeed(item.feedUrl);
                final isSub = model.isPodcastSubscribed(showId);
                final when = _formatIso(item.scheduledAt);
                return Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainer,
                    borderRadius: BorderRadius.circular(radii.control),
                    border: Border.all(color: scheme.outlineVariant),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: scheme.secondaryContainer,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              _kindLabel(item.kind),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSecondaryContainer,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          Text(
                            when.isNotEmpty
                                ? '${item.showTitle} · $when'
                                : item.showTitle,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        item.title,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (item.summary.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          item.summary,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        children: [
                          if (item.hasPlayableAudio)
                            FilledButton.tonalIcon(
                              onPressed: () {
                                final c = item.toContribution();
                                if (c != null) onPlayContribution(c);
                              },
                              icon: const Icon(Icons.play_arrow_rounded, size: 16),
                              label: Text(tr('Play')),
                            ),
                          if (isSafeHttpsUrl(item.webUrl))
                            OutlinedButton.icon(
                              onPressed: () => onOpenUrl(item.webUrl),
                              icon: const Icon(Icons.open_in_new_rounded, size: 15),
                              label: Text(tr('Open')),
                            ),
                          if (!isSub)
                            OutlinedButton.icon(
                              onPressed: () => model.subscribePodcast(
                                PodcastShow(
                                  id: showId,
                                  title: item.showTitle,
                                  feedUrl: item.feedUrl,
                                  language: item.language,
                                ),
                              ),
                              icon: const Icon(Icons.add_rounded, size: 15),
                              label: Text(tr('Subscribe')),
                            ),
                        ],
                      ),
                    ],
                  ),
                );
              },
            ),
          ],
      ],
    );
  }
}

class _FillOrGrow extends StatelessWidget {
  const _FillOrGrow({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => SliverLayoutBuilder(
    builder: (context, constraints) => SliverToBoxAdapter(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          // stable while scrolling, unlike remainingPaintExtent
          minHeight: math.max(
            0,
            constraints.viewportMainAxisExtent -
                constraints.precedingScrollExtent,
          ),
        ),
        child: Center(child: child),
      ),
    ),
  );
}

class _SortPill extends StatelessWidget {
  const _SortPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    return InkWell(
      borderRadius: BorderRadius.circular(radii.control - 1),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? scheme.primary : Colors.transparent,
          borderRadius: BorderRadius.circular(radii.control - 1),
        ),
        child: Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            fontWeight: FontWeight.w600,
            color: selected ? scheme.onPrimary : scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

class _TopicIntroState extends StatelessWidget {
  const _TopicIntroState({
    required this.onPickSuggestion,
    required this.scheme,
    required this.theme,
  });

  final void Function(String term) onPickSuggestion;
  final ColorScheme scheme;
  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.podcasts_rounded,
                size: 42,
                color: scheme.primary.withValues(alpha: 0.85),
              ),
              const SizedBox(height: 12),
              Text(
                tr('Topic Search'),
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 6),
              Text(
                tr(
                  'Search on-demand radio reports and episodes from ARD, Deutschlandfunk, ORF, SRF, BBC, NPR, Radio France, CBC, and international podcasts.',
                ),
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 14),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final s in _topicSuggestions)
                    ActionChip(
                      label: Text(s),
                      onPressed: () => onPickSuggestion(s),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ContributionCard extends StatelessWidget {
  const _ContributionCard({
    required this.item,
    required this.dateLabel,
    required this.isPlaying,
    required this.isQueued,
    required this.onPlayOrPause,
    required this.onToggleQueue,
    this.onAddToPlaylist,
    this.onOpenWebsite,
  });

  final AudioContribution item;
  final String dateLabel;
  final bool isPlaying;
  final bool isQueued;
  final VoidCallback onPlayOrPause;
  final VoidCallback onToggleQueue;
  final VoidCallback? onAddToPlaylist;
  final VoidCallback? onOpenWebsite;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);

    final metaParts = <String>[
      if (item.showTitle.isNotEmpty) item.showTitle,
      if (dateLabel.isNotEmpty) dateLabel,
      if (item.durationSec > 0) item.formattedDuration,
    ];

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isPlaying
            ? scheme.primary.withValues(alpha: 0.10)
            : scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(radii.control),
        border: Border.all(
          color: isPlaying ? scheme.primary : scheme.outlineVariant,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Broadcaster pill + show/date/duration metadata
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(radii.small),
                ),
                child: Text(
                  item.broadcaster.isEmpty ? tr('Podcasts') : item.broadcaster,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: accentText(context),
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (metaParts.isNotEmpty) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    metaParts.join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 6),
          Text(
            item.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
              color: isPlaying ? accentText(context) : scheme.onSurface,
            ),
          ),
          if (item.summary.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              item.summary,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              FilledButton.tonalIcon(
                key: ValueKey('topic-play-${item.id}'),
                onPressed: onPlayOrPause,
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                ),
                icon: Icon(
                  isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  size: 18,
                ),
                label: Text(isPlaying ? tr('Pause') : tr('Play')),
              ),
              OutlinedButton.icon(
                key: ValueKey('topic-queue-${item.id}'),
                onPressed: onToggleQueue,
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  backgroundColor: isQueued
                      ? scheme.primary.withValues(alpha: 0.12)
                      : null,
                  side: BorderSide(
                    color: isQueued ? scheme.primary : scheme.outlineVariant,
                  ),
                ),
                icon: Icon(
                  isQueued
                      ? Icons.playlist_add_check_rounded
                      : Icons.playlist_add_rounded,
                  size: 18,
                ),
                label: Text(isQueued ? tr('In Queue') : tr('+ Queue')),
              ),
              if (onAddToPlaylist != null)
                IconButton(
                  key: ValueKey('topic-playlist-${item.id}'),
                  tooltip: tr('Add to playlist'),
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.queue_music_rounded, size: 18),
                  onPressed: onAddToPlaylist,
                ),
              if (onOpenWebsite != null)
                TextButton.icon(
                  key: ValueKey('topic-web-${item.id}'),
                  onPressed: onOpenWebsite,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 6,
                    ),
                  ),
                  icon: const Icon(Icons.open_in_new_rounded, size: 16),
                  label: Text(tr('Open website')),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
