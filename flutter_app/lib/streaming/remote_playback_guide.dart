import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'media_bridge.dart';

/// Opens a step-by-step guide explaining how browsers and remote desktop
/// music apps (Cider, official Apple Music app on Windows, Spotify Desktop App)
/// work with Radio playlists, podcasts, and media controls.
Future<void> showRemotePlaybackGuideDialog(
  BuildContext context, {
  VoidCallback? onOpenMusicSettings,
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => _RemotePlaybackGuideDialog(
      onOpenMusicSettings: onOpenMusicSettings,
    ),
  );
}

class _RemotePlaybackGuideDialog extends StatelessWidget {
  const _RemotePlaybackGuideDialog({this.onOpenMusicSettings});

  final VoidCallback? onOpenMusicSettings;

  Future<void> _openLink(BuildContext context, String url) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final ok = await openExternalStreamingUri(url);
    if (!ok) {
      messenger?.showSnackBar(
        SnackBar(content: Text(tr('Could not open the link.'))),
      );
    }
  }

  Widget _section(
    BuildContext context, {
    required IconData icon,
    required String title,
    required List<String> lines,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: scheme.outline.withValues(alpha: 0.2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: scheme.primary),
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
          const SizedBox(height: 6),
          for (var i = 0; i < lines.length; i++) ...[
            if (i > 0) const SizedBox(height: 4),
            Text(
              lines[i],
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurface,
                height: 1.35,
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isWindows = Platform.isWindows;
    return AlertDialog(
      key: const ValueKey('remote-playback-guide-dialog'),
      title: Row(
        children: [
          Icon(
            Icons.help_outline_rounded,
            size: 22,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              tr('How Remote Music Apps & Browsers Work'),
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 580),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _section(
                context,
                icon: Icons.playlist_play_rounded,
                title: tr('4 Quick Steps to Play Playlist Titles'),
                lines: [
                  tr(
                    '1. Sign in once: log in with your subscription in your browser (music.apple.com or open.spotify.com) or in a desktop music player (Cider, Apple Music app, or Spotify app).',
                  ),
                  tr(
                    '2. Build playlists in Radio: search songs in the Music tab, paste links, or use Ask AI to collect titles into your Playlists.',
                  ),
                  tr(
                    '3. Click Play on any playlist title: Radio stops live radio and opens or starts that item in your browser or player app for full playback.',
                  ),
                  tr(
                    '4. Control from Radio: keep MPRIS / Media bridge turned on in Settings › Music Services — Now Playing and Previous / Play-Pause / Next appear inside Radio automatically once music plays.',
                  ),
                ],
              ),
              const SizedBox(height: 10),
              _section(
                context,
                icon: Icons.language_rounded,
                title: tr('Using Your Web Browser (Free)'),
                lines: [
                  tr(
                    'Stay signed in at music.apple.com, open.spotify.com, or music.amazon.com in your default browser. Clicking Play opens that song, album, or playlist so your subscription plays the full item.',
                  ),
                  tr(
                    'Tip: If your browser blocks autoplay on new tabs, allow autoplay for music.apple.com or open.spotify.com in browser site settings (or click Play once on the opened page).',
                  ),
                  tr(
                    'Note: Browser logins stay private inside your browser, so the setup/token badge stays unchanged — when Apple Music or Spotify starts playing, a separate green active badge appears.',
                  ),
                ],
              ),
              const SizedBox(height: 10),
              _section(
                context,
                icon: Icons.music_note_rounded,
                title: tr('Apple Music Player Apps'),
                lines: [
                  if (isWindows)
                    tr(
                      'On Windows, the free official Apple Music app from the Microsoft Store (or Cider) plays full subscription tracks and syncs playback controls automatically via Windows SMTC.',
                    )
                  else
                    tr(
                      'On Linux, Cider (paid one-time desktop app at cider.sh) plays full Apple Music subscription tracks and syncs playback controls automatically via MPRIS.',
                    ),
                  tr(
                    'Optional Apple Developer tokens enable authenticated catalog search inside Radio; adding a User Token also imports your private Apple Music library playlists (neither is needed for full playback in your browser or player app).',
                  ),
                ],
              ),
              const SizedBox(height: 10),
              _section(
                context,
                icon: Icons.graphic_eq_rounded,
                title: tr('Spotify App & Account Integration'),
                lines: [
                  tr(
                    'Without signing in inside Radio: use your Spotify account in the free Spotify Desktop App or open.spotify.com — paste Spotify links into playlists and control playback via MPRIS/SMTC right away.',
                  ),
                  tr(
                    'With Spotify sign-in in Settings: search Spotify inside Radio, browse your playlists & podcasts, and send playlist tracks to Spotify Queue (direct remote playback requires Spotify Premium and an open Spotify player).',
                  ),
                ],
              ),
              const SizedBox(height: 10),
              _section(
                context,
                icon: Icons.podcasts_rounded,
                title: tr('Podcasts: Apple vs. Spotify'),
                lines: [
                  tr(
                    'Apple Podcasts & RSS podcasts: play directly inside Radio with no login or external app needed — full episodes, seek bar, and playlists work built-in (only paid Apple Podcasts subscriber channels open in the browser).',
                  ),
                  tr(
                    'Spotify Podcasts: play via the Spotify app or open.spotify.com just like Spotify music (with Spotify sign-in in Radio you can browse Saved Shows & Episodes and queue them on Spotify Premium).',
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    key: const ValueKey('remote-guide-open-apple-web'),
                    icon: const Icon(Icons.open_in_new_rounded, size: 16),
                    label: Text(tr('Open Apple Music')),
                    onPressed: () => unawaited(
                      _openLink(context, 'https://music.apple.com'),
                    ),
                  ),
                  if (isWindows)
                    OutlinedButton.icon(
                      key: const ValueKey('remote-guide-open-apple-store'),
                      icon: const Icon(Icons.download_rounded, size: 16),
                      label: Text(tr('Apple Music App')),
                      onPressed: () => unawaited(
                        _openLink(
                          context,
                          'https://apps.microsoft.com/detail/9pfhdd62mxs1',
                        ),
                      ),
                    ),
                  OutlinedButton.icon(
                    key: const ValueKey('remote-guide-open-cider'),
                    icon: const Icon(Icons.desktop_windows_rounded, size: 16),
                    label: const Text('Cider'),
                    onPressed: () =>
                        unawaited(_openLink(context, 'https://cider.sh')),
                  ),
                  FilledButton.tonalIcon(
                    key: const ValueKey('remote-guide-open-spotify-web'),
                    icon: const Icon(Icons.open_in_new_rounded, size: 16),
                    label: Text(tr('Open Spotify')),
                    onPressed: () => unawaited(
                      _openLink(context, 'https://open.spotify.com'),
                    ),
                  ),
                  OutlinedButton.icon(
                    key: const ValueKey('remote-guide-get-spotify-app'),
                    icon: const Icon(Icons.download_rounded, size: 16),
                    label: Text(tr('Get Spotify App')),
                    onPressed: () => unawaited(
                      _openLink(context, 'https://www.spotify.com/download'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [
        if (onOpenMusicSettings != null)
          TextButton(
            key: const ValueKey('remote-guide-open-settings'),
            onPressed: () {
              Navigator.of(context).pop();
              onOpenMusicSettings!();
            },
            child: Text(tr('Music Services')),
          ),
        FilledButton(
          key: const ValueKey('remote-guide-close'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(tr('Close')),
        ),
      ],
    );
  }
}
