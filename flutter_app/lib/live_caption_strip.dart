import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'radio_model.dart';

/// Sleek live caption strip rendered directly above [NowPlayingBar] when
/// opt-in live radio/podcast translation is active or has captions.
class LiveCaptionStrip extends StatelessWidget {
  const LiveCaptionStrip({
    super.key,
    required this.model,
    required this.onOpenSettings,
    this.onSetting,
    this.onHide,
  });

  final RadioModel model;
  final VoidCallback onOpenSettings;
  final void Function(String key, Object? value)? onSetting;
  final VoidCallback? onHide;

  static const _sourceLangs = <(String, String)>[
    ('auto', 'Auto'),
    ('de', 'DE'),
    ('en', 'EN'),
    ('fr', 'FR'),
    ('es', 'ES'),
    ('it', 'IT'),
    ('pt', 'PT'),
    ('nl', 'NL'),
    ('pl', 'PL'),
    ('ja', 'JA'),
    ('zh', 'ZH'),
    ('ko', 'KO'),
    ('ru', 'RU'),
    ('ar', 'AR'),
  ];

  static const _targetLangs = <(String, String)>[
    ('en', 'EN'),
    ('de', 'DE'),
    ('fr', 'FR'),
    ('es', 'ES'),
    ('it', 'IT'),
    ('pt', 'PT'),
    ('nl', 'NL'),
    ('pl', 'PL'),
  ];

  Future<void> _showLanguagePicker(BuildContext context) async {
    if (onSetting == null) {
      onOpenSettings();
      return;
    }
    var src = model.translationSourceLang;
    var dst = model.translationTargetLang;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          key: const ValueKey('caption-lang-dialog'),
          title: Text(tr('Translation languages')),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 340),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DropdownButtonFormField<String>(
                  key: const ValueKey('caption-source-lang'),
                  initialValue: _sourceLangs.any((e) => e.$1 == src)
                      ? src
                      : 'auto',
                  decoration: InputDecoration(labelText: tr('Source language')),
                  items: [
                    for (final entry in _sourceLangs)
                      DropdownMenuItem(value: entry.$1, child: Text(entry.$2)),
                  ],
                  onChanged: (v) {
                    if (v != null) setDialogState(() => src = v);
                  },
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  key: const ValueKey('caption-target-lang'),
                  initialValue: _targetLangs.any((e) => e.$1 == dst)
                      ? dst
                      : 'en',
                  decoration: InputDecoration(labelText: tr('Target language')),
                  items: [
                    for (final entry in _targetLangs)
                      DropdownMenuItem(value: entry.$1, child: Text(entry.$2)),
                  ],
                  onChanged: (v) {
                    if (v != null) setDialogState(() => dst = v);
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.of(ctx).pop();
                onOpenSettings();
              },
              child: Text(tr('Settings')),
            ),
            FilledButton(
              key: const ValueKey('caption-lang-apply'),
              onPressed: () {
                onSetting!('translation_source_lang', src);
                onSetting!('translation_target_lang', dst);
                Navigator.of(ctx).pop();
              },
              child: Text(tr('Apply')),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showTranscriptDialog(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => ListenableBuilder(
        listenable: model,
        builder: (ctx, _) {
          final captions = model.liveCaptions;
          final title = model.playback.isOnDemand
              ? (model.playback.contribution?.title ?? '')
              : (model.playback.station?.displayName ?? '');
          return AlertDialog(
            key: const ValueKey('live-transcript-dialog'),
            title: Row(
              children: [
                const Icon(Icons.translate_rounded, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    tr('Live Transcript'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: 560,
              height: 380,
              child: captions.isEmpty
                  ? Center(
                      child: Text(
                        tr('Listening for speech…'),
                        style: Theme.of(ctx).textTheme.bodyMedium?.copyWith(
                          color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  : ListView.separated(
                      itemCount: captions.length,
                      separatorBuilder: (_, _) => const Divider(height: 16),
                      itemBuilder: (ctx, i) {
                        final c = captions[i];
                        final scheme = Theme.of(ctx).colorScheme;
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              c.translatedText,
                              style: Theme.of(ctx).textTheme.bodyMedium
                                  ?.copyWith(fontWeight: FontWeight.w500),
                            ),
                            if (c.originalText.isNotEmpty &&
                                c.originalText != c.translatedText) ...[
                              const SizedBox(height: 3),
                              Text(
                                c.originalText,
                                style: Theme.of(ctx).textTheme.bodySmall
                                    ?.copyWith(color: scheme.onSurfaceVariant),
                              ),
                            ],
                          ],
                        );
                      },
                    ),
            ),
            actions: [
              if (captions.isNotEmpty)
                TextButton.icon(
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  label: Text(tr('Copy')),
                  onPressed: () {
                    final md = formatTranscriptMarkdown(captions, title: title);
                    unawaited(Clipboard.setData(ClipboardData(text: md)));
                    ScaffoldMessenger.of(ctx).showSnackBar(
                      SnackBar(
                        content: Text(tr('Copied transcript to clipboard')),
                      ),
                    );
                  },
                ),
              if (captions.isNotEmpty)
                TextButton(
                  onPressed: () {
                    model.clearLiveTranscript();
                  },
                  child: Text(tr('Clear')),
                ),
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: Text(tr('Close')),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final active = model.liveTranslationActive;
    final error = model.liveTranslationError;
    final latest = model.latestLiveCaption;
    if (!active && error == null && latest == null) {
      return const SizedBox.shrink();
    }

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final src = model.translationSourceLang.toUpperCase();
    final dst = model.translationTargetLang.toUpperCase();

    return Container(
      key: const ValueKey('live-caption-strip'),
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: error != null
              ? scheme.error.withValues(alpha: 0.5)
              : (active
                    ? scheme.primary.withValues(alpha: 0.45)
                    : scheme.outlineVariant),
        ),
      ),
      child: Row(
        children: [
          Tooltip(
            message: tr('Translation languages'),
            child: InkWell(
              key: const ValueKey('caption-lang-button'),
              borderRadius: BorderRadius.circular(6),
              onTap: () => unawaited(_showLanguagePicker(context)),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (model.liveTranslationBusy)
                      const Padding(
                        padding: EdgeInsets.only(right: 5),
                        child: SizedBox(
                          width: 10,
                          height: 10,
                          child: CircularProgressIndicator(strokeWidth: 1.8),
                        ),
                      )
                    else
                      Icon(
                        Icons.translate_rounded,
                        size: 13,
                        color: scheme.onPrimaryContainer,
                      ),
                    const SizedBox(width: 4),
                    Text(
                      '$src → $dst',
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: scheme.onPrimaryContainer,
                      ),
                    ),
                    const SizedBox(width: 2),
                    Icon(
                      Icons.arrow_drop_down_rounded,
                      size: 14,
                      color: scheme.onPrimaryContainer,
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: error != null
                ? Text(
                    error,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.error,
                    ),
                  )
                : latest == null
                ? Text(
                    tr('Listening for speech…'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontStyle: FontStyle.italic,
                    ),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        latest.translatedText,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      if (latest.originalText.isNotEmpty &&
                          latest.originalText != latest.translatedText)
                        Text(
                          latest.originalText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
          ),
          if (error != null)
            TextButton(
              onPressed: onOpenSettings,
              child: Text(tr('Settings')),
            ),
          if (model.liveCaptions.isNotEmpty)
            IconButton(
              tooltip: tr('Live Transcript'),
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.subtitles_outlined, size: 18),
              onPressed: () => unawaited(_showTranscriptDialog(context)),
            ),
          IconButton(
            tooltip: active ? tr('Stop translation') : tr('Start translation'),
            visualDensity: VisualDensity.compact,
            icon: Icon(
              active ? Icons.stop_circle_outlined : Icons.play_arrow_rounded,
              size: 19,
              color: active ? scheme.primary : scheme.onSurfaceVariant,
            ),
            onPressed: model.toggleLiveTranslation,
          ),
          IconButton(
            key: const ValueKey('caption-hide-button'),
            tooltip: onHide != null ? tr('Hide captions') : tr('Close'),
            visualDensity: VisualDensity.compact,
            icon: Icon(
              onHide != null
                  ? Icons.keyboard_arrow_down_rounded
                  : Icons.close_rounded,
              size: 18,
            ),
            onPressed: () {
              if (onHide != null) {
                onHide!();
              } else {
                model.stopLiveTranslation();
              }
            },
          ),
        ],
      ),
    );
  }
}
