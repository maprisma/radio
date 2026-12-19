import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:maprisma_ui/settings.dart';

/// Built-in Help & Feature Guide page for Maprisma Radio / Audio Atlas.
class RadioHelpPage extends StatelessWidget {
  const RadioHelpPage({super.key, required this.onBack});

  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    Widget sectionCard({
      required IconData icon,
      required String title,
      required List<String> paragraphs,
    }) => Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 20, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            for (var i = 0; i < paragraphs.length; i++) ...[
              if (i > 0) const SizedBox(height: 6),
              Text(
                paragraphs[i],
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.45,
                ),
              ),
            ],
          ],
        ),
      ),
    );

    Widget shortcutRow(String keys, String action) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              keys,
              style: theme.textTheme.labelMedium?.copyWith(
                fontFamily: 'monospace',
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(child: Text(action, style: theme.textTheme.bodyMedium)),
        ],
      ),
    );

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: Row(
            children: [
              TextButton.icon(
                key: const ValueKey('help-back'),
                onPressed: onBack,
                icon: const Icon(Icons.arrow_back_rounded, size: 18),
                label: Text(tr('Back')),
              ),
            ],
          ),
        ),
        Expanded(
          child: SettingsPage(
            title: tr('Help & Guide'),
            children: [
              sectionCard(
                icon: Icons.public_rounded,
                title: tr('World Radio & Podcast Map'),
                paragraphs: [
                  tr(
                    'Explore live radio stations across the 3D Earth Atlas and 2D continent maps. Click any glowing station marker to tune in or browse the local cluster.',
                  ),
                  tr(
                    'Violet markers highlight podcast studio hubs (such as Deutschlandfunk, BBC, NPR, Radio France, SRF, and NHK) as well as your subscribed podcasts that include location metadata. You can toggle podcast hubs on or off under Settings → Podcasts & YouTube.',
                  ),
                ],
              ),
              sectionCard(
                icon: Icons.podcasts_rounded,
                title: tr('Podcasts & Subscriptions'),
                paragraphs: [
                  tr(
                    'Open the Podcasts tab to search for podcast shows or search episodes directly by topic across the free directory, or paste any public HTTPS RSS feed URL to load and subscribe.',
                  ),
                  tr(
                    'Your playback position is saved automatically per episode and shared across search and RSS feeds, so you can stop, switch stations, or restart the app and resume right where you left off.',
                  ),
                ],
              ),
              sectionCard(
                icon: Icons.hub_rounded,
                title: tr('Topic Knowledge Pools & Planner'),
                paragraphs: [
                  tr(
                    'Open the Pools tab to create themed knowledge pools (such as AI & Local LLMs, Science & Space, or World Politics) combining topic keywords, subscribed podcasts, and optional YouTube channels.',
                  ),
                  tr(
                    'Use the timed listening planner (30, 60, or 90 min) to pack unheard episodes with known durations into your Listening Queue with one click and instant Undo.',
                  ),
                ],
              ),
              sectionCard(
                icon: Icons.ondemand_video_rounded,
                title: tr('Optional YouTube Audio (yt-dlp)'),
                paragraphs: [
                  tr(
                    'YouTube audio channels are opt-in and turned off by default. When enabled in Settings → Podcasts & YouTube, you can follow public YouTube channels via their standard Atom feeds without a Google API key and listen audio-only.',
                  ),
                  tr(
                    'Audio playback requires yt-dlp on your PATH. Settings automatically checks whether yt-dlp is installed and gives copy-and-paste install commands for Arch/CachyOS, Fedora, Debian/Ubuntu, and pipx.',
                  ),
                ],
              ),
              sectionCard(
                icon: Icons.translate_rounded,
                title: tr('Live & Podcast Translation'),
                paragraphs: [
                  tr(
                    'Configure your preferred Source language (such as Auto-detect or Japanese) and Target language (such as English or German) under Settings → Live & Podcast Translation.',
                  ),
                  tr(
                    'Choose any installed local model server (llama.cpp, Ollama, LM Studio) or online/CLI agent (such as Antigravity or Pi) as your translation engine. Speech recognition reuses local Whisper GGML models shared with Maprisma Dictation so nothing is downloaded twice.',
                  ),
                ],
              ),
              sectionCard(
                icon: Icons.auto_awesome_rounded,
                title: tr('Ask AI & Privacy'),
                paragraphs: [
                  tr(
                    'Use the Ask AI tab to discover radio reports, podcast shows, podcast episodes on specific topics, live stations, or scheduled public-radio programmes. Clicking any suggestion chip runs the search directly inside the app.',
                  ),
                  tr(
                    'Your private RSS subscriptions and custom feeds stay local by default and are never sent to AI helpers without your explicit approval. Enable "Only send what I typed" in Settings for strict prompt-only mode.',
                  ),
                ],
              ),
              Card(
                margin: EdgeInsets.zero,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.keyboard_rounded, size: 20, color: scheme.primary),
                          const SizedBox(width: 8),
                          Text(
                            tr('Keyboard shortcuts'),
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      shortcutRow('Space', tr('Play / Pause')),
                      shortcutRow('S', tr('Stop')),
                      shortcutRow('M', tr('Mute / Unmute')),
                      shortcutRow('[  /  ]', tr('Previous / Next')),
                      shortcutRow('R', tr('Surprise me')),
                      shortcutRow('F', tr('Favorite')),
                      shortcutRow('C', tr('Copy song title')),
                      shortcutRow('X', tr('Scan mode (12s preview)')),
                      shortcutRow('T', tr('Sleep timer')),
                      shortcutRow('1–9', tr('Play favorite slot')),
                      shortcutRow('/  ·  Ctrl+F', tr('Search')),
                      shortcutRow('Ctrl+1..6', tr('Switch workspace')),
                      shortcutRow('Ctrl+0', tr('Ask AI')),
                      shortcutRow('B', tr('Toggle borders')),
                      shortcutRow('0  ·  Home', tr('Reset view')),
                      shortcutRow('+  /  −', tr('Zoom in / out')),
                      shortcutRow('? / F1', tr('Open Help & Guide')),
                      shortcutRow('Esc', tr('Close overlays, panels or hide window')),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
