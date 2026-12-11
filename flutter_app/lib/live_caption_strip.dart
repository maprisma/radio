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
  });

  final RadioModel model;
  final VoidCallback onOpenSettings;

  Future<void> _showTranscriptDialog(BuildContext context) async {
    final captions = model.liveCaptions;
    final title = model.playback.isOnDemand
        ? (model.playback.contribution?.title ?? '')
        : (model.playback.station?.displayName ?? '');

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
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
                          style: Theme.of(ctx).textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        if (c.originalText.isNotEmpty &&
                            c.originalText != c.translatedText) ...[
                          const SizedBox(height: 3),
                          Text(
                            c.originalText,
                            style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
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
                  SnackBar(content: Text(tr('Copied transcript to clipboard'))),
                );
              },
            ),
          if (captions.isNotEmpty)
            TextButton(
              onPressed: () {
                model.clearLiveTranscript();
                Navigator.of(ctx).pop();
              },
              child: Text(tr('Clear')),
            ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(tr('Close')),
          ),
        ],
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
          Container(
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
              ],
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
            tooltip: tr('Close'),
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.close_rounded, size: 17),
            onPressed: () {
              model.stopLiveTranslation();
              model.clearLiveTranscript();
            },
          ),
        ],
      ),
    );
  }
}
