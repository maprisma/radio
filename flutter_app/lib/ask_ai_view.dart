import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'ai_destination.dart';
import 'playlist_builder_dialog.dart';
import 'playlists_panel.dart';
import 'programme_answer_card.dart';
import 'radio_model.dart';
import 'streaming/streaming_view.dart';
import 'theme.dart';

/// Interactive Ask AI workspace for Maprisma Radio: Topics scout, Station finder,
/// Now playing context, and Listening briefing with bounded plain-text answers
/// and validated, URL-free Topic Search & Station Filter action chips.
class AskAiView extends StatefulWidget {
  const AskAiView({
    super.key,
    required this.model,
    required this.settings,
    required this.onSetting,
    required this.onOpenSettings,
    required this.onRunTopicAction,
    this.onRunPodcastAction,
    required this.onRunStationAction,
    required this.onCopyToast,
    this.programmeActions,
    this.initialCategory,
    this.initialPrompt,
    this.promptTrigger = 0,
  });

  /// Shell actions of the "Programme & schedule" card (schedule page, editor, …).
  final ProgrammeAskActions? programmeActions;

  final RadioModel model;
  final Map<String, dynamic> settings;
  final void Function(String key, Object? value) onSetting;
  final VoidCallback onOpenSettings;
  final void Function(RadioAiTopicAction action) onRunTopicAction;
  final void Function(RadioAiPodcastAction action)? onRunPodcastAction;
  final void Function(RadioAiStationAction action) onRunStationAction;
  final void Function(String message) onCopyToast;
  final RadioAiCategory? initialCategory;
  final String? initialPrompt;
  final int promptTrigger;

  @override
  State<AskAiView> createState() => _AskAiViewState();
}

class _AskAiViewState extends State<AskAiView> {
  late final TextEditingController _promptController = TextEditingController(
    text: widget.model.aiDraft,
  );
  final _focusNode = FocusNode(debugLabel: 'radio-ask-ai-prompt');
  String? _pendingFavConfirmKey;

  RadioAiCategory get _category => widget.model.aiCategory;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialPrompt;
    if (widget.initialCategory != null) {
      widget.model.setAiCategory(widget.initialCategory!);
    }
    if (initial != null && initial.isNotEmpty) {
      _setPromptText(initial);
    }
  }

  @override
  void didUpdateWidget(covariant AskAiView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.promptTrigger != oldWidget.promptTrigger &&
        widget.promptTrigger > 0) {
      if (widget.initialCategory != null) {
        widget.model.setAiCategory(widget.initialCategory!);
      }
      final next = widget.initialPrompt;
      final desired = (next != null && next.isNotEmpty)
          ? next
          : widget.model.aiDraft;
      if (_promptController.text != desired) {
        _setPromptText(desired);
      }
      _focusNode.requestFocus();
    }
  }

  void _setPromptText(String text) {
    _promptController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    widget.model.setAiDraft(text);
  }

  @override
  void dispose() {
    _promptController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  IconData _categoryIcon(RadioAiCategory cat) => switch (cat) {
    RadioAiCategory.topics => Icons.travel_explore_rounded,
    RadioAiCategory.podcasts => Icons.podcasts_rounded,
    RadioAiCategory.playlists => Icons.queue_music_rounded,
    RadioAiCategory.stations => Icons.public_rounded,
    RadioAiCategory.nowPlaying => Icons.radio_rounded,
    RadioAiCategory.briefing => Icons.newspaper_rounded,
    RadioAiCategory.programme => Icons.view_agenda_outlined,
  };

  String _categoryDescription(RadioAiCategory cat) => switch (cat) {
    RadioAiCategory.topics => tr(
      'Discover radio reports, features, and podcast topics across ARD, Dlf, BBC, NPR, Radio France, ORF, SRF, and CBC.',
    ),
    RadioAiCategory.podcasts => tr(
      'Discover podcast shows and search podcast episodes by topic, then jump straight into the Podcasts tab.',
    ),
    RadioAiCategory.playlists => tr(
      'Create, rename, sort, add to, or clean up mixed playlists combining podcasts and music streaming items.',
    ),
    RadioAiCategory.stations => tr(
      'Find live radio stations by mood, genre, region, or HD quality and jump straight to the globe.',
    ),
    RadioAiCategory.nowPlaying => tr(
      'Learn about the active station, song, artist, or on-demand episode and explore related broadcasts.',
    ),
    RadioAiCategory.briefing => tr(
      'Build a tailored listening briefing from your recent stations, songs, and on-demand queue.',
    ),
    RadioAiCategory.programme => tr(
      'Search the programme guides of public stations and schedule, list, change, or delete starts.',
    ),
  };

  String _promptHint(RadioAiCategory cat) => switch (cat) {
    RadioAiCategory.topics => tr(
      'Ask for report themes, documentaries, or deep-dive topics…',
    ),
    RadioAiCategory.podcasts => tr(
      'Ask for podcast recommendations or episodes on a specific topic…',
    ),
    RadioAiCategory.playlists => tr(
      'Ask to create, sort, expand, rename, or clean up a playlist…',
    ),
    RadioAiCategory.stations => tr(
      'Describe a mood, genre, city, or region to tune into…',
    ),
    RadioAiCategory.nowPlaying => tr(
      'Ask about the current song, station, or on-demand episode…',
    ),
    RadioAiCategory.briefing => tr(
      'Ask for a morning briefing, science round-up, or weekend listening plan…',
    ),
    RadioAiCategory.programme => tr(
      'Ask what is on, or say when a station should start…',
    ),
  };

  List<String> _examples(RadioAiCategory cat) => switch (cat) {
    RadioAiCategory.topics => [
      tr('Current European climate & energy radio documentaries'),
      tr('In-depth AI and technology reports on Dlf and ARD'),
      tr('Science and space podcasts in English and German'),
      tr('Cultural history and cinema features on Radio France or ORF'),
    ],
    RadioAiCategory.podcasts => [
      tr('Best science and space podcasts in English and German'),
      tr('Podcast episodes about Linux desktop and open-source AI'),
      tr('History and investigative storytelling podcasts'),
      tr('Daily news and tech briefing podcasts'),
    ],
    RadioAiCategory.playlists => [
      tr('Create a playlist "Evening Classics" with Pink Floyd, Dire Straits and Queen'),
      tr('Show me jazz and blues tracks to choose from for a new playlist'),
      tr('Add five space podcast episodes to my existing playlist'),
      tr('Sort my playlist by artist A–Z'),
      tr('Duplicate my Morning Mix playlist as Weekend'),
    ],
    RadioAiCategory.stations => [
      tr('Calm late-night jazz and lo-fi stations in HD'),
      tr('Independent rock and alternative stations in Europe'),
      tr('Classical concert stations from Vienna, Switzerland, or London'),
      tr('International English news and public talk stations'),
    ],
    RadioAiCategory.nowPlaying => [
      tr('Tell me about what is currently playing'),
      tr('What genre and background does this station or show have?'),
      tr('Recommend similar stations or related radio reports'),
      tr('Give me listening notes for this episode or track'),
    ],
    RadioAiCategory.briefing => [
      tr('Build a 30-minute listening briefing based on my recent taste'),
      tr('Suggest a focused work soundtrack plus two short news features'),
      tr('Create a weekend discovery mix from my recent stations and queue'),
      tr('What fresh topics match the stations I listened to recently?'),
    ],
    RadioAiCategory.programme => [
      tr("What's on Deutschlandfunk tomorrow evening?"),
      tr('Jazz shows this weekend'),
      tr('Science programmes next week'),
      tr('Start WDR 5 tomorrow at 7 for an hour'),
      tr('Every weekday at 6:30 play Deutschlandfunk'),
      tr('Show my scheduled starts'),
      tr('Delete the WDR 5 start'),
    ],
  };

  void _fillExample(String text) {
    setState(() {
      _setPromptText(text);
    });
    _focusNode.requestFocus();
  }

  Future<void> _submit() async {
    final text = _promptController.text.trim();
    if (text.isEmpty || widget.model.aiBusy) return;
    await widget.model.askAi(
      _category,
      text,
      language: currentLanguage,
      settings: widget.settings,
    );
  }

  String _activeContextSummary(PlaybackSnapshot snap) {
    if (snap.isOnDemand && snap.contribution != null) {
      final c = snap.contribution!;
      final parts = <String>[
        c.title,
        if (c.broadcaster.isNotEmpty) c.broadcaster,
        if (c.showTitle.isNotEmpty) c.showTitle,
      ];
      return parts.join(' · ');
    }
    final st = snap.station;
    if (st == null) return '';
    final parts = <String>[
      st.displayName,
      if (snap.streamTitle.isNotEmpty) snap.streamTitle,
      if (snap.streamTitle.isEmpty && st.locationLabel.isNotEmpty)
        st.locationLabel,
    ];
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    final model = widget.model;
    final busy = model.aiBusy;
    final enabled = model.effectiveAiEnabled(widget.settings);
    final activeHelper = model.activeAiHelper(widget.settings);
    final canAsk = enabled && activeHelper != null && !busy;
    final showTokenHint = model.showAiTokenHint(widget.settings);
    final typedOnly = widget.settings['ai_typed_only'] == true;
    final shareFavorites = aiShareFavoritesMatchesHelper(
      widget.settings,
      activeHelper,
    );
    // saved favorites only go to an AI agent the user approved for them (never a model
    // server: no consent key for one; the approval names it, so another helper asks again)
    final activeConsentKey = aiHelperConsentKey(activeHelper);
    final missingHelper = model.aiHelpersLoaded && !model.aiHelpersLoading
        ? model.missingAiHelper(widget.settings)
        : null;
    final favoritesAllowed = activeConsentKey.isNotEmpty;
    final showFavConfirm =
        !busy &&
        !typedOnly &&
        !shareFavorites &&
        _category == RadioAiCategory.programme &&
        activeHelper != null &&
        favoritesAllowed &&
        _pendingFavConfirmKey != null &&
        _pendingFavConfirmKey == activeConsentKey;
    final contextSummary = _activeContextSummary(model.playback);
    final examples = _examples(_category);

    return Container(
      key: const ValueKey('ask-ai-view'),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(radii.radius),
        border: Border.all(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (busy)
            const LinearProgressIndicator(
              key: ValueKey('ask-ai-loading'),
              minHeight: 3,
            ),
          Expanded(
            child: ListView(
              key: const ValueKey('ask-ai-scroll'),
              padding: const EdgeInsets.all(14),
              children: [
                // Header + Helper Status pill
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  alignment: WrapAlignment.spaceBetween,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.auto_awesome_rounded,
                          size: 19,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          tr('Ask AI'),
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                    _HelperSelectorBar(
                      helpers: model.readyAiHelpers,
                      activeHelper: activeHelper,
                      sharedHelperId: model.sharedAiHelper,
                      helpersReady:
                          model.aiHelpersLoaded && !model.aiHelpersLoading,
                      selectedHelperId: normalizeAiHelperSetting(
                        widget.settings['ai_helper'],
                      ),
                      loading: model.aiHelpersLoading,
                      busy: busy,
                      onSelectHelper: (v) => widget.onSetting('ai_helper', v),
                      onRefresh: () => unawaited(model.refreshAiHelpers()),
                      onOpenSettings: widget.onOpenSettings,
                    ),
                  ],
                ),
                const SizedBox(height: 10),

                // A chosen helper that is not ready: an error, never replaced by another one
                if (missingHelper != null && enabled) ...[
                  Container(
                    key: const ValueKey('ask-ai-missing-helper'),
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                    decoration: BoxDecoration(
                      color: scheme.errorContainer.withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(radii.control),
                      border: Border.all(
                        color: scheme.error.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Text(
                      model.missingAiHelperText(missingHelper),
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  const SizedBox(height: 10),
                ],

                // Token hint card (closable; an AI agent's plan limits or API tokens; the
                // setting hides only this cost note, never the destination below)
                if (showTokenHint && activeHelper != null) ...[
                  _TokenHintCard(
                    helperName: activeHelper.name,
                    onClose: model.dismissTokenHint,
                    onDontShowAgain: () {
                      model.dismissTokenHint();
                      widget.onSetting('ai_token_hint', false);
                    },
                  ),
                  const SizedBox(height: 10),
                ],

                // 4 Category ChoiceChips
                Wrap(
                  key: const ValueKey('ask-ai-categories'),
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final cat in RadioAiCategory.values)
                      ChoiceChip(
                        key: ValueKey('ask-category-${cat.id}'),
                        selected: _category == cat,
                        showCheckmark: false,
                        avatar: Icon(
                          _categoryIcon(cat),
                          size: 15,
                          color: _category == cat
                              ? scheme.onPrimary
                              : scheme.onSurfaceVariant,
                        ),
                        label: Text(
                          tr(cat.labelKey),
                          style: TextStyle(
                            color: _category == cat
                                ? scheme.onPrimary
                                : scheme.onSurface,
                            fontWeight: _category == cat
                                ? FontWeight.w600
                                : FontWeight.w500,
                          ),
                        ),
                        backgroundColor: scheme.surfaceContainer,
                        selectedColor: scheme.primary,
                        side: BorderSide(
                          color: _category == cat
                              ? scheme.primary
                              : scheme.outlineVariant,
                        ),
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) {
                          widget.model.setAiCategory(cat);
                          _focusNode.requestFocus();
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 10),

                // Active playback context card (hidden when Only send what I typed is on)
                if (contextSummary.isNotEmpty && !typedOnly) ...[
                  Container(
                    key: const ValueKey('ask-ai-context'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.primary.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(radii.control),
                      border: Border.all(
                        color: scheme.primary.withValues(alpha: 0.30),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          model.playback.isOnDemand
                              ? Icons.podcasts_rounded
                              : Icons.radio_rounded,
                          size: 16,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            trf('Active context: {0}', [contextSummary]),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                ],

                // Category help + clickable example chips (fill only; Ask/Enter sends)
                Container(
                  key: ValueKey('ask-ai-examples-${_category.id}'),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainer,
                    borderRadius: BorderRadius.circular(radii.control),
                    border: Border.all(color: scheme.outlineVariant),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${_categoryDescription(_category)} ${tr('Clicking an example fills the box — only Ask or Enter sends.')}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (var i = 0; i < examples.length; i++)
                            ActionChip(
                              key: ValueKey('ask-example-${_category.id}-$i'),
                              visualDensity: VisualDensity.compact,
                              avatar: Icon(
                                _categoryIcon(_category),
                                size: 14,
                                color: scheme.primary,
                              ),
                              label: Text(
                                examples[i],
                                style: theme.textTheme.bodySmall,
                              ),
                              onPressed: busy
                                  ? null
                                  : () => _fillExample(examples[i]),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),

                // Inline approval before saved favorites go to this helper: names the
                // destination and carries the forwarding warning
                if (showFavConfirm) ...[
                  FavoritesApprovalCard(
                    keyPrefix: 'ask-ai',
                    helper: activeHelper,
                    radius: radii.control,
                    onCancel: () =>
                        setState(() => _pendingFavConfirmKey = null),
                    onApprove: () {
                      setState(() => _pendingFavConfirmKey = null);
                      widget.onSetting('ai_share_favorites', true);
                    },
                  ),
                  const SizedBox(height: 10),
                ],

                // Where the question goes, before it is sent: always shown (the token
                // hint setting never hides it)
                if (activeHelper != null) ...[
                  AiDestinationNote(helper: activeHelper),
                  const SizedBox(height: 10),
                ],

                // Prompt composer
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainer,
                    borderRadius: BorderRadius.circular(radii.control),
                    border: Border.all(
                      color: busy
                          ? scheme.primary.withValues(alpha: 0.6)
                          : scheme.outlineVariant,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        key: const ValueKey('ask-ai-input'),
                        controller: _promptController,
                        focusNode: _focusNode,
                        enabled: !busy && enabled && activeHelper != null,
                        minLines: 1,
                        maxLines: 3,
                        textInputAction: TextInputAction.send,
                        onChanged: (v) {
                          widget.model.setAiDraft(v);
                          setState(() {});
                        },
                        onSubmitted: (_) => unawaited(_submit()),
                        decoration: InputDecoration(
                          hintText: _promptHint(_category),
                          prefixIcon: const Icon(
                            Icons.auto_awesome_outlined,
                            size: 18,
                          ),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 10,
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 12,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Tooltip(
                            message: tr(
                              'Limit the request to the text you type — no playing station, recent songs, or station list.',
                            ),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(6),
                              onTap: busy
                                  ? null
                                  : () {
                                      final next = !typedOnly;
                                      if (next) {
                                        setState(
                                          () => _pendingFavConfirmKey = null,
                                        );
                                      }
                                      widget.onSetting('ai_typed_only', next);
                                    },
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Checkbox(
                                    key: const ValueKey('ask-ai-typed-only'),
                                    value: typedOnly,
                                    visualDensity: VisualDensity.compact,
                                    onChanged: busy
                                        ? null
                                        : (v) {
                                            final next = v == true;
                                            if (next) {
                                              setState(
                                                () =>
                                                    _pendingFavConfirmKey = null,
                                              );
                                            }
                                            widget.onSetting(
                                              'ai_typed_only',
                                              next,
                                            );
                                          },
                                  ),
                                  Text(
                                    tr('Only send what I typed'),
                                    style: theme.textTheme.bodySmall,
                                  ),
                                  const SizedBox(width: 6),
                                ],
                              ),
                            ),
                          ),
                          if (_category == RadioAiCategory.programme &&
                              activeHelper != null)
                            Tooltip(
                              key: const ValueKey('ask-ai-share-favorites-tip'),
                              // never a model server (0.9.11): the box is off and says why
                              message: radioHelperTakesPrivateData(activeHelper.id)
                                  ? tr(
                                      'Send saved favorite station names (including custom nicknames) with Programme & schedule AI prompts. Only after you approve this helper for them; another helper asks again.',
                                    )
                                  : tr(
                                      'Saved favorites are never sent to a model server: what answers at its address cannot be identified.',
                                    ),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(6),
                                onTap: (busy || typedOnly || !favoritesAllowed)
                                    ? null
                                    : () {
                                        if (shareFavorites) {
                                          setState(
                                            () => _pendingFavConfirmKey = null,
                                          );
                                          widget.onSetting(
                                            'ai_share_favorites',
                                            false,
                                          );
                                        } else {
                                          setState(
                                            () => _pendingFavConfirmKey =
                                                activeConsentKey,
                                          );
                                        }
                                      },
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Checkbox(
                                      key: const ValueKey(
                                        'ask-ai-share-favorites',
                                      ),
                                      value: shareFavorites,
                                      visualDensity: VisualDensity.compact,
                                      onChanged: (busy || typedOnly || !favoritesAllowed)
                                          ? null
                                          : (v) {
                                              if (v == true) {
                                                setState(
                                                  () => _pendingFavConfirmKey =
                                                      activeConsentKey,
                                                );
                                              } else {
                                                setState(
                                                  () => _pendingFavConfirmKey =
                                                      null,
                                                );
                                                widget.onSetting(
                                                  'ai_share_favorites',
                                                  false,
                                                );
                                              }
                                            },
                                    ),
                                    Text(
                                      tr('Include saved favorites'),
                                      style: theme.textTheme.bodySmall?.copyWith(
                                        color: (typedOnly || !favoritesAllowed)
                                            ? scheme.onSurfaceVariant
                                            : null,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        alignment: WrapAlignment.end,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (_promptController.text.isNotEmpty ||
                              model.aiAnswer != null ||
                              model.programmeAnswer != null ||
                              model.aiError != null)
                            TextButton(
                              key: const ValueKey('ask-ai-clear-composer'),
                              onPressed: busy
                                  ? null
                                  : () {
                                      _setPromptText('');
                                      model.clearAiAnswer();
                                      setState(() {});
                                    },
                              child: Text(tr('Clear')),
                            ),
                          if (busy)
                            OutlinedButton(
                              key: const ValueKey('ask-ai-cancel'),
                              onPressed: model.cancelAskAi,
                              child: Text(tr('Cancel')),
                            ),
                          FilledButton.icon(
                            key: const ValueKey('ask-ai-submit'),
                            onPressed: canAsk ? () => unawaited(_submit()) : null,
                            icon: busy
                                ? SizedBox.square(
                                    dimension: 15,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: scheme.onPrimary,
                                    ),
                                  )
                                : const Icon(
                                    Icons.auto_awesome_rounded,
                                    size: 17,
                                  ),
                            label: Text(
                              busy ? tr('Asking AI…') : tr('Ask'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),

                // Error card
                if (model.aiError != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    key: const ValueKey('ask-ai-error'),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: scheme.errorContainer.withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(radii.control),
                      border: Border.all(
                        color: scheme.error.withValues(alpha: 0.55),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.error_outline_rounded,
                          size: 18,
                          color: scheme.error,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            model.aiError!,
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],

                // Programme search progress
                if (model.programmeProgress case (final done, final total) when busy && total > 0) ...[
                  const SizedBox(height: 10),
                  Column(
                    key: const ValueKey('programme-progress'),
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      LinearProgressIndicator(value: done / total),
                      const SizedBox(height: 4),
                      Text(
                        trf('Loading programme guides {0}/{1}…', [done, total]),
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ],

                // Programme & schedule answer
                if (model.programmeAnswer case final programme?)
                  if (widget.programmeActions case final actions?) ...[
                    const SizedBox(height: 10),
                    ProgrammeAnswerCard(
                      model: model,
                      answer: programme,
                      question: model.aiQuestion,
                      actions: actions,
                      onClear: model.clearAiAnswer,
                    ),
                  ],

                // Plain-text Answer card + clickable validated Action Chips
                if (model.aiAnswer case final answer?) ...[
                  const SizedBox(height: 10),
                  _AnswerCard(
                    model: model,
                    question: model.aiQuestion,
                    answer: answer,
                    onCopy: () {
                      unawaited(Clipboard.setData(ClipboardData(text: answer.text)));
                      widget.onCopyToast(tr('Answer copied to clipboard'));
                    },
                    onClear: model.clearAiAnswer,
                    onRunTopicAction: widget.onRunTopicAction,
                    onRunPodcastAction: widget.onRunPodcastAction,
                    onRunStationAction: widget.onRunStationAction,
                  ),
                ],
                if (model.aiStreamingHits.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Card(
                    key: const ValueKey('ask-ai-streaming-hits'),
                    margin: EdgeInsets.zero,
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            tr('Music Services'),
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 6),
                          for (final item in model.aiStreamingHits)
                            StreamingItemTile(item: item, model: model),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HelperSelectorBar extends StatelessWidget {
  const _HelperSelectorBar({
    required this.helpers,
    required this.activeHelper,
    required this.sharedHelperId,
    required this.helpersReady,
    required this.selectedHelperId,
    required this.loading,
    required this.busy,
    required this.onSelectHelper,
    required this.onRefresh,
    required this.onOpenSettings,
  });

  final List<RadioAiHelper> helpers;
  final RadioAiHelper? activeHelper;
  final String sharedHelperId;
  final bool helpersReady;
  final String selectedHelperId;
  final bool loading;
  final bool busy;
  final void Function(String value) onSelectHelper;
  final VoidCallback onRefresh;
  final VoidCallback onOpenSettings;

  static String _helperDisplayLabel(RadioAiHelper h) => h.name;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    final marks = markColors(context);

    final ready = activeHelper != null;
    final normalizedSelected =
        (selectedHelperId.isEmpty ||
            selectedHelperId == 'auto' ||
            selectedHelperId == 'shared')
        ? ''
        : selectedHelperId;
    final normalizedShared = normalizeAiHelperSetting(sharedHelperId);

    final autoResolved = resolveRadioAiHelper(
      sharedHelper: normalizedShared,
      helpers: helpers,
    );
    final autoLabel = autoResolved != null
        ? trf('Automatic ({0})', [_helperDisplayLabel(autoResolved)])
        : (helpersReady && normalizedShared.isNotEmpty)
        ? trf('{0} (not available)', [normalizedShared])
        : tr('Automatic');

    // the bool: a model server (llama-server, LM Studio, Ollama), for its icon only
    final choices = <(String, String, bool)>[
      ('', autoLabel, autoResolved?.modelServer ?? false),
      for (final h in helpers) (h.id, _helperDisplayLabel(h), h.modelServer),
    ];
    if (normalizedSelected.isNotEmpty &&
        !choices.any((c) => c.$1 == normalizedSelected)) {
      choices.add((
        normalizedSelected,
        helpersReady
            ? trf('{0} (not available)', [normalizedSelected])
            : normalizedSelected,
        false,
      ));
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxDropdownW = (constraints.maxWidth - 155).clamp(96.0, 250.0);
        return Container(
          key: const ValueKey('ask-ai-helper-status'),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: scheme.surfaceContainer,
            borderRadius: BorderRadius.circular(radii.control),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: ready ? marks.running : scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 6),
              if (loading && helpers.isEmpty)
                Flexible(
                  child: Text(
                    tr('Checking AI helpers…'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                )
              else if (helpers.isEmpty)
                Flexible(
                  child: Text(
                    tr('No AI helper ready'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                )
              else
                Flexible(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: maxDropdownW),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        key: const ValueKey('ask-ai-helper-selector'),
                        value: normalizedSelected,
                        isDense: true,
                        isExpanded: true,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurface,
                          fontWeight: FontWeight.w600,
                        ),
                        items: [
                          for (final (id, label, isServer) in choices)
                            DropdownMenuItem<String>(
                              value: id,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    isServer
                                        ? Icons.dns_rounded
                                        : Icons.auto_awesome_outlined,
                                    size: 14,
                                    color: isServer
                                        ? marks.running
                                        : scheme.onSurfaceVariant,
                                  ),
                                  const SizedBox(width: 6),
                                  Flexible(
                                    child: Text(
                                      label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                        onChanged: busy
                            ? null
                            : (v) {
                                if (v != null) onSelectHelper(v);
                              },
                      ),
                    ),
                  ),
                ),
              const SizedBox(width: 4),
              IconButton(
                key: const ValueKey('ask-ai-refresh-helpers'),
                tooltip: tr('Refresh AI helpers'),
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                onPressed: loading || busy ? null : onRefresh,
                icon: loading
                    ? const SizedBox.square(
                        dimension: 13,
                        child: CircularProgressIndicator(strokeWidth: 1.8),
                      )
                    : Icon(
                        Icons.refresh_rounded,
                        size: 16,
                        color: scheme.onSurfaceVariant,
                      ),
              ),
              TextButton(
                key: const ValueKey('ask-ai-open-settings'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: onOpenSettings,
                child: Text(
                  tr('Settings'),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: accentText(context),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _TokenHintCard extends StatelessWidget {
  const _TokenHintCard({
    required this.helperName,
    required this.onClose,
    required this.onDontShowAgain,
  });

  final String helperName;
  final VoidCallback onClose;
  final VoidCallback onDontShowAgain;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);

    return Container(
      key: const ValueKey('ask-ai-token-hint'),
      padding: const EdgeInsets.fromLTRB(12, 8, 6, 6),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(radii.control),
        border: Border.all(color: scheme.primary.withValues(alpha: 0.30)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(
              Icons.info_outline_rounded,
              size: 17,
              color: accentText(context),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  trf('Uses the tokens of {0}', [helperName]),
                  key: const ValueKey('ask-ai-token-hint-title'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  tr(
                    'Each question uses this agent\'s plan limits or API tokens. llama-server and LM Studio use no API tokens of an online service (Settings › AI).',
                  ),
                  key: const ValueKey('ask-ai-token-hint-body'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                TextButton(
                  key: const ValueKey('ask-ai-token-hint-never'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: onDontShowAgain,
                  child: Text(tr('Don\'t show again')),
                ),
              ],
            ),
          ),
          IconButton(
            key: const ValueKey('ask-ai-token-hint-close'),
            tooltip: tr('Close'),
            visualDensity: VisualDensity.compact,
            iconSize: 17,
            onPressed: onClose,
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
    );
  }
}

class _AnswerCard extends StatefulWidget {
  const _AnswerCard({
    required this.model,
    required this.question,
    required this.answer,
    required this.onCopy,
    required this.onClear,
    required this.onRunTopicAction,
    this.onRunPodcastAction,
    required this.onRunStationAction,
  });

  final RadioModel model;
  final String? question;
  final RadioAiAnswer answer;
  final VoidCallback onCopy;
  final VoidCallback onClear;
  final void Function(RadioAiTopicAction action) onRunTopicAction;
  final void Function(RadioAiPodcastAction action)? onRunPodcastAction;
  final void Function(RadioAiStationAction action) onRunStationAction;

  @override
  State<_AnswerCard> createState() => _AnswerCardState();
}

class _AnswerCardState extends State<_AnswerCard> {
  final Set<int> _applying = {};
  final Set<int> _applied = {};

  @override
  void didUpdateWidget(covariant _AnswerCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.answer, widget.answer)) {
      _applying.clear();
      _applied.clear();
    }
  }

  Future<AudioPlaylist?> _pickTargetPlaylist(String hint) async {
    final matches = hint.isNotEmpty
        ? widget.model.findPlaylistsByName(hint)
        : widget.model.audioPlaylists;
    if (matches.length == 1) return matches.first;
    final candidates = matches.length > 1 ? matches : widget.model.audioPlaylists;
    if (candidates.isEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(trf('Playlist "{0}" not found.', [hint]))),
      );
      return null;
    }
    return showDialog<AudioPlaylist>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(tr('Select playlist')),
        children: [
          for (final pl in candidates)
            SimpleDialogOption(
              onPressed: () => Navigator.of(ctx).pop(pl),
              child: Text('${pl.name} (${pl.items.length})'),
            ),
        ],
      ),
    );
  }

  Future<void> _applyPlaylistAction(int idx, RadioAiPlaylistAction action) async {
    if (_applying.contains(idx)) return;
    final messenger = ScaffoldMessenger.maybeOf(context);

    // Interactive Preview -> Select -> Name -> Save builder for create & addItems.
    if (action.kind == RadioAiPlaylistActionKind.create ||
        action.kind == RadioAiPlaylistActionKind.addItems) {
      final res = await showPlaylistBuilderDialog(
        context,
        widget.model,
        initialAction: action,
        onUndone: () {
          if (mounted) setState(() => _applied.remove(idx));
        },
      );
      if (res != null && res.ok && mounted) {
        setState(() => _applied.add(idx));
      }
      return;
    }

    if (action.kind == RadioAiPlaylistActionKind.undo) {
      final u = widget.model.undoLastPlaylistCommand();
      if (mounted && u.ok) setState(() => _applied.add(idx));
      messenger?.showSnackBar(
        SnackBar(content: Text(u.ok ? tr('Undone.') : tr(u.message))),
      );
      return;
    }

    final pl = await _pickTargetPlaylist(action.targetPlaylist);
    if (pl == null || !mounted) return;

    void finish(PlaylistCommandResult res, String okText) {
      if (!mounted) return;
      setState(() {
        _applying.remove(idx);
        if (res.ok) _applied.add(idx);
      });
      messenger?.showSnackBar(
        SnackBar(
          content: Text(res.ok ? okText : tr(res.message)),
          action: res.ok && res.undoToken != null
              ? SnackBarAction(
                  label: tr('Undo'),
                  onPressed: () {
                    final u = widget.model.undoPlaylistToken(res.undoToken!);
                    if (u.ok) {
                      if (mounted) setState(() => _applied.remove(idx));
                    } else {
                      messenger.showSnackBar(
                        SnackBar(content: Text(tr(u.message))),
                      );
                    }
                  },
                )
              : null,
        ),
      );
    }

    if (action.kind == RadioAiPlaylistActionKind.delete ||
        action.kind == RadioAiPlaylistActionKind.clear) {
      final isDelete = action.kind == RadioAiPlaylistActionKind.delete;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('Confirm playlist change')),
          content: Text(
            isDelete
                ? trf('Delete "{0}" ({1} items)?', [pl.name, pl.items.length])
                : trf('Remove all {0} items from "{1}"?', [
                    pl.items.length,
                    pl.name,
                  ]),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(tr('Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(isDelete ? tr('Delete') : tr('Clear')),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      setState(() => _applying.add(idx));
      final res = isDelete
          ? widget.model.executePlaylistDelete(
              pl.id,
              expectedRevision: pl.revision,
            )
          : widget.model.executePlaylistClear(
              pl.id,
              expectedRevision: pl.revision,
            );
      finish(
        res,
        isDelete
            ? trf('Deleted "{0}"', [pl.name])
            : trf('Cleared "{0}"', [pl.name]),
      );
      return;
    }

    if (action.kind == RadioAiPlaylistActionKind.removeItems) {
      final needles = {
        for (final t in action.itemTitles) t.trim().toLowerCase(),
      }..remove('');
      final checked = {
        for (final e in pl.items)
          if (needles.contains(e.title.trim().toLowerCase())) e.id,
      };
      if (checked.isEmpty && needles.isNotEmpty) {
        messenger?.showSnackBar(
          SnackBar(content: Text(tr('No matching items found to remove.'))),
        );
        return;
      }
      final picked = await showDialog<Set<String>>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDlg) => AlertDialog(
            title: Text(tr('Remove selected items')),
            content: SizedBox(
              width: 380,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 320),
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final e in pl.items)
                      CheckboxListTile(
                        dense: true,
                        value: checked.contains(e.id),
                        onChanged: (v) => setDlg(() {
                          if (v == true) {
                            checked.add(e.id);
                          } else {
                            checked.remove(e.id);
                          }
                        }),
                        title: Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(e.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: Text(tr('Cancel')),
              ),
              FilledButton(
                onPressed: checked.isEmpty
                    ? null
                    : () => Navigator.of(ctx).pop(Set<String>.from(checked)),
                child: Text(tr('Remove')),
              ),
            ],
          ),
        ),
      );
      if (picked == null || picked.isEmpty || !mounted) return;
      setState(() => _applying.add(idx));
      final res = widget.model.executePlaylistRemoveByIds(
        pl.id,
        picked,
        expectedRevision: pl.revision,
      );
      finish(
        res,
        trf('Removed {0} items from "{1}"', [res.affectedCount, pl.name]),
      );
      return;
    }

    if (action.kind == RadioAiPlaylistActionKind.rename ||
        action.kind == RadioAiPlaylistActionKind.duplicate) {
      final isRename = action.kind == RadioAiPlaylistActionKind.rename;
      final chosen = await promptPlaylistNameDialog(
        context,
        title: isRename ? tr('Rename playlist') : tr('Duplicate playlist'),
        initial: action.newName.isNotEmpty
            ? action.newName
            : (isRename ? pl.name : '${pl.name} (Copy)'),
        confirmLabel: isRename ? tr('Save') : tr('Duplicate'),
      );
      if (chosen == null || chosen.isEmpty || !mounted) return;
      setState(() => _applying.add(idx));
      final res = isRename
          ? widget.model.executePlaylistRename(pl.id, chosen)
          : widget.model.executePlaylistDuplicate(pl.id, chosen);
      finish(
        res,
        isRename
            ? trf('Renamed "{0}" to "{1}"', [pl.name, chosen])
            : trf('Duplicated "{0}" as "{1}"', [pl.name, chosen]),
      );
      return;
    }

    if (action.kind == RadioAiPlaylistActionKind.reorder) {
      setState(() => _applying.add(idx));
      final res = (action.fromIndex != null && action.toIndex != null)
          ? widget.model.executePlaylistMove(
              pl.id,
              action.fromIndex! - 1,
              action.toIndex! - 1,
            )
          : (action.order != null
                ? widget.model.executePlaylistSort(pl.id, action.order!)
                : const PlaylistCommandResult(
                    ok: false,
                    message: 'Could not update playlist.',
                  ));
      finish(res, trf('Sorted "{0}"', [pl.name]));
      return;
    }

    if (action.kind == RadioAiPlaylistActionKind.play) {
      final ok = await widget.model.playPlaylist(pl.id);
      if (mounted && ok) setState(() => _applied.add(idx));
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            ok ? trf('Playing "{0}"', [pl.name]) : tr('Could not start playback.'),
          ),
        ),
      );
      return;
    }

    if (action.kind == RadioAiPlaylistActionKind.sendToSpotifyQueue) {
      final summary = widget.model.spotifyQueueSummary(pl.id);
      if (summary.eligibleTotal == 0) {
        messenger?.showSnackBar(
          SnackBar(
            content: Text(tr('No Spotify tracks or episodes in this playlist.')),
          ),
        );
        return;
      }
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('Send to Spotify Queue')),
          content: Text(
            [
              trf('{0} Spotify items ready to queue.', [summary.batchCount]),
              if (summary.eligibleTotal > 25)
                trf('First 25 of {0} eligible items will be sent.', [
                  summary.eligibleTotal,
                ]),
              if (summary.skipped > 0)
                trf('{0} non-Spotify items will be skipped.', [summary.skipped]),
            ].join('\n'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(tr('Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(tr('Queue on Spotify')),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
      setState(() => _applying.add(idx));
      final qres = await widget.model.sendPlaylistToSpotifyQueue(pl.id);
      if (!mounted) return;
      setState(() {
        _applying.remove(idx);
        if (!qres.failed && qres.queued > 0) _applied.add(idx);
      });
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            qres.failed
                ? trf('Queued {0} of {1} items on Spotify.', [
                    qres.queued,
                    qres.total,
                  ])
                : trf('Queued {0} items on Spotify.', [qres.queued]),
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final question = widget.question;
    final answer = widget.answer;
    final onCopy = widget.onCopy;
    final onClear = widget.onClear;
    final onRunTopicAction = widget.onRunTopicAction;
    final onRunPodcastAction = widget.onRunPodcastAction;
    final onRunStationAction = widget.onRunStationAction;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);

    return Container(
      key: const ValueKey('ask-ai-answer'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(radii.control),
        border: Border.all(color: scheme.primary.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.auto_awesome_rounded,
                size: 16,
                color: scheme.primary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  question ?? tr('Ask AI'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: accentText(context),
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey('ask-ai-copy'),
                tooltip: tr('Copy answer'),
                visualDensity: VisualDensity.compact,
                iconSize: 17,
                onPressed: onCopy,
                icon: const Icon(Icons.content_copy_rounded),
              ),
              IconButton(
                key: const ValueKey('ask-ai-answer-clear'),
                tooltip: tr('Clear'),
                visualDensity: VisualDensity.compact,
                iconSize: 17,
                onPressed: onClear,
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
          if (answer.text.isNotEmpty) ...[
            const SizedBox(height: 8),
            SelectableText(
              answer.text,
              key: const ValueKey('ask-ai-answer-text'),
              style: theme.textTheme.bodyMedium?.copyWith(height: 1.45),
            ),
          ],
          if (answer.topicSearches.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              tr('Search topics'),
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              key: const ValueKey('ask-ai-topic-actions'),
              spacing: 6,
              runSpacing: 6,
              children: [
                for (var i = 0; i < answer.topicSearches.length; i++)
                  Tooltip(
                    message: [
                      answer.topicSearches[i].query,
                      if (answer.topicSearches[i].broadcaster.isNotEmpty)
                        answer.topicSearches[i].broadcaster,
                      if (answer.topicSearches[i].language.isNotEmpty)
                        answer.topicSearches[i].language.toUpperCase(),
                    ].join(' · '),
                    child: ActionChip(
                      key: ValueKey('ask-topic-action-$i'),
                      visualDensity: VisualDensity.compact,
                      avatar: Icon(
                        answer.topicSearches[i].planned
                            ? Icons.event_note_rounded
                            : Icons.travel_explore_rounded,
                        size: 15,
                        color: scheme.primary,
                      ),
                      label: Text(answer.topicSearches[i].label),
                      onPressed: () =>
                          onRunTopicAction(answer.topicSearches[i]),
                    ),
                  ),
              ],
            ),
          ],
          if (answer.podcastSearches.isNotEmpty &&
              onRunPodcastAction != null) ...[
            const SizedBox(height: 12),
            Text(
              tr('Search podcasts'),
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              key: const ValueKey('ask-ai-podcast-actions'),
              spacing: 6,
              runSpacing: 6,
              children: [
                for (var i = 0; i < answer.podcastSearches.length; i++)
                  Tooltip(
                    message: [
                      answer.podcastSearches[i].query,
                      answer.podcastSearches[i].isEpisodes
                          ? tr('Episodes')
                          : tr('Shows'),
                      if (answer.podcastSearches[i].language.isNotEmpty)
                        answer.podcastSearches[i].language.toUpperCase(),
                    ].join(' · '),
                    child: ActionChip(
                      key: ValueKey('ask-podcast-action-$i'),
                      visualDensity: VisualDensity.compact,
                      avatar: Icon(
                        answer.podcastSearches[i].isEpisodes
                            ? Icons.graphic_eq_rounded
                            : Icons.podcasts_rounded,
                        size: 15,
                        color: scheme.primary,
                      ),
                      label: Text(answer.podcastSearches[i].label),
                      onPressed: () =>
                          onRunPodcastAction(answer.podcastSearches[i]),
                    ),
                  ),
              ],
            ),
          ],
          if (answer.stationFilters.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              tr('Explore stations'),
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              key: const ValueKey('ask-ai-station-actions'),
              spacing: 6,
              runSpacing: 6,
              children: [
                for (var i = 0; i < answer.stationFilters.length; i++)
                  Tooltip(
                    message: [
                      if (answer.stationFilters[i].query.isNotEmpty)
                        answer.stationFilters[i].query,
                      if (answer.stationFilters[i].category !=
                          RadioCategory.all)
                        tr(answer.stationFilters[i].category.labelKey),
                      if (answer.stationFilters[i].hdOnly) 'HD',
                    ].join(' · '),
                    child: ActionChip(
                      key: ValueKey('ask-station-action-$i'),
                      visualDensity: VisualDensity.compact,
                      avatar: Icon(
                        Icons.public_rounded,
                        size: 15,
                        color: scheme.primary,
                      ),
                      label: Text(answer.stationFilters[i].label),
                      onPressed: () =>
                          onRunStationAction(answer.stationFilters[i]),
                    ),
                  ),
              ],
            ),
          ],
          if (answer.playlistActions.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              tr('Playlist actions'),
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Column(
              key: const ValueKey('ask-ai-playlist-actions'),
              children: [
                for (var i = 0; i < answer.playlistActions.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
                        borderRadius: BorderRadius.circular(radii.control),
                        border: Border.all(color: scheme.outlineVariant),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            switch (answer.playlistActions[i].kind) {
                              RadioAiPlaylistActionKind.create =>
                                Icons.playlist_add_rounded,
                              RadioAiPlaylistActionKind.rename =>
                                Icons.edit_outlined,
                              RadioAiPlaylistActionKind.duplicate =>
                                Icons.copy_rounded,
                              RadioAiPlaylistActionKind.delete =>
                                Icons.delete_outline_rounded,
                              RadioAiPlaylistActionKind.clear =>
                                Icons.clear_all_rounded,
                              RadioAiPlaylistActionKind.addItems =>
                                Icons.add_to_queue_rounded,
                              RadioAiPlaylistActionKind.removeItems =>
                                Icons.playlist_remove_rounded,
                              RadioAiPlaylistActionKind.reorder =>
                                Icons.sort_rounded,
                              RadioAiPlaylistActionKind.play =>
                                Icons.play_arrow_rounded,
                              RadioAiPlaylistActionKind.sendToSpotifyQueue =>
                                Icons.queue_music_rounded,
                              RadioAiPlaylistActionKind.undo =>
                                Icons.undo_rounded,
                            },
                            size: 18,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              answer.playlistActions[i].label,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton.tonal(
                            key: ValueKey('ask-ai-apply-pl-$i'),
                            style: FilledButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                            ),
                            onPressed: _applying.contains(i) || _applied.contains(i)
                                ? null
                                : () => unawaited(
                                      _applyPlaylistAction(
                                        i,
                                        answer.playlistActions[i],
                                      ),
                                    ),
                            child: _applying.contains(i)
                                ? const SizedBox.square(
                                    dimension: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : Text(
                                    _applied.contains(i)
                                        ? tr('Applied')
                                        : (answer.playlistActions[i].kind ==
                                                  RadioAiPlaylistActionKind.create
                                              ? tr('Review & Build')
                                              : (answer.playlistActions[i].kind ==
                                                        RadioAiPlaylistActionKind
                                                            .addItems
                                                    ? tr('Review & Add')
                                                    : tr('Apply'))),
                                  ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ],
          if (answer.helperName.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              trf('Answered by {0}', [answer.helperName]),
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
