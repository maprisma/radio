import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

/// Snapshot of an active external media player (MPRIS on Linux, SMTC on Windows, or Spotify Connect).
class ExternalMediaState {
  const ExternalMediaState({
    required this.playerName,
    this.playerIdentity = '',
    required this.provider,
    required this.status,
    required this.title,
    this.artist = '',
    this.album = '',
    this.artworkUrl,
    this.trackId,
    this.canGoNext = true,
    this.canGoPrevious = true,
  });

  final String playerName;
  final String playerIdentity;
  final StreamingProvider provider;
  final String status; // 'Playing', 'Paused', 'Stopped'
  final String title;
  final String artist;
  final String album;
  final String? artworkUrl;
  final String? trackId;
  final bool canGoNext;
  final bool canGoPrevious;

  bool get isPlaying => status.toLowerCase() == 'playing';

  String get subtitle {
    if (artist.isNotEmpty && album.isNotEmpty) return '$artist · $album';
    if (artist.isNotEmpty) return artist;
    if (album.isNotEmpty) return album;
    return playerIdentity.isNotEmpty ? playerIdentity : provider.label;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ExternalMediaState &&
          playerName == other.playerName &&
          provider == other.provider &&
          status == other.status &&
          title == other.title &&
          artist == other.artist &&
          album == other.album &&
          artworkUrl == other.artworkUrl &&
          trackId == other.trackId &&
          canGoNext == other.canGoNext &&
          canGoPrevious == other.canGoPrevious;

  @override
  int get hashCode => Object.hash(
        playerName,
        provider,
        status,
        title,
        artist,
        album,
        artworkUrl,
        trackId,
        canGoNext,
        canGoPrevious,
      );
}

StreamingProvider? _providerFromMetadataUrl(
  String? raw, {
  required bool allowArtworkCdn,
}) {
  if (raw == null) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
    return null;
  }
  final host = uri.host.toLowerCase();
  if (host.isEmpty) return null;
  if (host == 'music.apple.com' ||
      host == 'beta.music.apple.com' ||
      (allowArtworkCdn &&
          (host == 'mzstatic.com' || host.endsWith('.mzstatic.com')))) {
    return StreamingProvider.appleMusic;
  }
  if (host == 'open.spotify.com' ||
      host == 'play.spotify.com' ||
      (allowArtworkCdn && (host == 'scdn.co' || host.endsWith('.scdn.co')))) {
    return StreamingProvider.spotify;
  }
  if (!allowArtworkCdn && host.startsWith('music.amazon.')) {
    return StreamingProvider.amazonMusic;
  }
  return null;
}

/// Maps a player bus name / app ID (plus optional metadata URL/artwork host)
/// to a [StreamingProvider].
StreamingProvider detectProviderFromPlayer(
  String playerName, {
  String? url,
  String? artworkUrl,
}) {
  final lower = playerName.toLowerCase();
  if (lower.contains('spotify') || lower.contains('librespot')) {
    return StreamingProvider.spotify;
  }
  if (lower.contains('apple') ||
      lower.contains('cider') ||
      lower.contains('itunes')) {
    return StreamingProvider.appleMusic;
  }
  if (lower.contains('amazon')) {
    return StreamingProvider.amazonMusic;
  }
  return _providerFromMetadataUrl(url, allowArtworkCdn: false) ??
      _providerFromMetadataUrl(artworkUrl, allowArtworkCdn: true) ??
      StreamingProvider.mpris;
}

/// Opens a validated `https://`, `http://`, `spotify:`, or `apple:` URI in the OS handler.
Future<bool> openExternalStreamingUri(String uri) async {
  if (!isSafeStreamingUri(uri)) return false;
  try {
    if (Platform.isLinux) {
      final res = await Process.run('xdg-open', [uri]);
      return res.exitCode == 0;
    }
    if (Platform.isWindows) {
      try {
        final ok = await const MethodChannel('maprisma-radio/window')
            .invokeMethod<bool>('open_external', uri);
        return ok == true;
      } on Object {
        return false;
      }
    }
    if (Platform.isMacOS) {
      final res = await Process.run('open', [uri]);
      return res.exitCode == 0;
    }
  } on Object {
    return false;
  }
  return false;
}

/// Universal external media bridge:
/// - Linux: queries/controls `org.mpris.MediaPlayer2.*` via `playerctl` or `gdbus`
/// - Windows: queries/controls SMTC via MethodChannel (`com.maprisma.radio/smtc`) with safe no-op fallback
class UniversalMediaBridge {
  UniversalMediaBridge({this.disabled = false});

  static const _smtcChannel = MethodChannel('com.maprisma.radio/smtc');
  final bool disabled;

  Future<ExternalMediaState?> queryActivePlayer() async {
    if (disabled) return null;
    if (Platform.isLinux) {
      return _queryLinuxMpris();
    }
    if (Platform.isWindows) {
      return _queryWindowsSmtc();
    }
    return null;
  }

  Future<bool> playPause([String? playerName]) =>
      _sendControl('PlayPause', 'playPause', playerName);

  Future<bool> play([String? playerName]) =>
      _sendControl('Play', 'play', playerName);

  Future<bool> pause([String? playerName]) =>
      _sendControl('Pause', 'pause', playerName);

  Future<bool> next([String? playerName]) =>
      _sendControl('Next', 'next', playerName);

  Future<bool> previous([String? playerName]) =>
      _sendControl('Previous', 'previous', playerName);

  Future<bool> _sendControl(
    String mprisMethod,
    String smtcMethod,
    String? playerName,
  ) async {
    if (disabled) return false;
    if (Platform.isLinux) {
      return _controlLinuxMpris(mprisMethod, playerName);
    }
    if (Platform.isWindows) {
      try {
        final ok = await _smtcChannel.invokeMethod<bool>(
          smtcMethod,
          playerName,
        );
        return ok ?? false;
      } on Object {
        return false;
      }
    }
    return false;
  }

  Future<ExternalMediaState?> _queryLinuxMpris() async {
    // 1. Try playerctl first (fast, clean, handles metadata escaping).
    try {
      final listRes = await Process.run('playerctl', ['-l'])
          .timeout(const Duration(seconds: 2));
      if (listRes.exitCode == 0) {
        final players = (listRes.stdout as String)
            .split('\n')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty && !_isOwnPlayer(e))
            .toList();
        ExternalMediaState? best;
        for (final player in players) {
          final metaRes = await Process.run('playerctl', [
            '-p',
            player,
            'metadata',
            '--format',
            '{{status}}\t{{title}}\t{{artist}}\t{{album}}\t{{mpris:artUrl}}\t{{mpris:trackid}}\t{{xesam:url}}',
          ]).timeout(const Duration(seconds: 2));
          if (metaRes.exitCode == 0) {
            final parts = (metaRes.stdout as String).trimRight().split('\t');
            if (parts.length >= 2) {
              final status = parts[0].trim();
              final title = parts[1].trim();
              if (title.isEmpty && status.toLowerCase() == 'stopped') continue;
              final artist = parts.length > 2 ? parts[2].trim() : '';
              final album = parts.length > 3 ? parts[3].trim() : '';
              final art = parts.length > 4 ? parts[4].trim() : '';
              final trackId = parts.length > 5 ? parts[5].trim() : '';
              final mediaUrl = parts.length > 6 ? parts[6].trim() : '';
              final state = ExternalMediaState(
                playerName: player,
                playerIdentity: player.split('.').first,
                provider: detectProviderFromPlayer(
                  player,
                  url: mediaUrl,
                  artworkUrl: art,
                ),
                status: status.isEmpty ? 'Paused' : status,
                title: title.isEmpty ? player : title,
                artist: artist,
                album: album,
                artworkUrl: isSafeStreamingUri(art) ? art : null,
                trackId: trackId.isEmpty ? null : trackId,
              );
              if (state.isPlaying) return state;
              best ??= state;
            }
          }
        }
        return best;
      }
    } on Object {
      // Fall back to gdbus below.
    }

    // 2. Fallback: gdbus session bus query.
    try {
      final namesRes = await Process.run('gdbus', [
        'call',
        '--session',
        '--dest',
        'org.freedesktop.DBus',
        '--object-path',
        '/org/freedesktop/DBus',
        '--method',
        'org.freedesktop.DBus.ListNames',
      ]).timeout(const Duration(seconds: 2));
      if (namesRes.exitCode != 0) return null;
      final busMatches = RegExp(r'org\.mpris\.MediaPlayer2\.[A-Za-z0-9._-]+')
          .allMatches(namesRes.stdout as String)
          .map((m) => m.group(0)!)
          .where((bus) => !_isOwnPlayer(bus))
          .toList();
      ExternalMediaState? best;
      for (final bus in busMatches) {
        final statusRes = await Process.run('gdbus', [
          'call',
          '--session',
          '--dest',
          bus,
          '--object-path',
          '/org/mpris/MediaPlayer2',
          '--method',
          'org.freedesktop.DBus.Properties.GetAll',
          'org.mpris.MediaPlayer2.Player',
        ]).timeout(const Duration(seconds: 2));
        if (statusRes.exitCode != 0) continue;
        final raw = statusRes.stdout as String;
        final status = extractGVariantString(raw, 'PlaybackStatus');
        final title = extractGVariantString(raw, 'xesam:title');
        final artist = extractGVariantString(raw, 'xesam:artist');
        final album = extractGVariantString(raw, 'xesam:album');
        final art = extractGVariantString(raw, 'mpris:artUrl');
        final mediaUrl = extractGVariantString(raw, 'xesam:url');
        final resolvedStatus = status.isEmpty ? 'Paused' : status;
        if (title.isEmpty && resolvedStatus.toLowerCase() == 'stopped') continue;
        final shortName = bus.replaceFirst('org.mpris.MediaPlayer2.', '');
        final state = ExternalMediaState(
          playerName: shortName,
          playerIdentity: shortName.split('.').first,
          provider: detectProviderFromPlayer(
            shortName,
            url: mediaUrl,
            artworkUrl: art,
          ),
          status: resolvedStatus,
          title: title.isEmpty ? shortName : title,
          artist: artist,
          album: album,
          artworkUrl: isSafeStreamingUri(art) ? art : null,
        );
        if (state.isPlaying) return state;
        best ??= state;
      }
      return best;
    } on Object {
      return null;
    }
  }

  Future<bool> _controlLinuxMpris(String method, String? playerName) async {
    final cmd = switch (method) {
      'PlayPause' => 'play-pause',
      'Play' => 'play',
      'Pause' => 'pause',
      'Next' => 'next',
      'Previous' => 'previous',
      _ => 'play-pause',
    };
    try {
      final args = <String>[
        if (playerName != null && playerName.isNotEmpty) ...['-p', playerName],
        cmd,
      ];
      final res =
          await Process.run('playerctl', args).timeout(const Duration(seconds: 2));
      if (res.exitCode == 0) return true;
    } on Object {
      // Fallback to gdbus below.
    }

    try {
      final bus = (playerName != null && playerName.isNotEmpty)
          ? (playerName.startsWith('org.mpris.MediaPlayer2.')
              ? playerName
              : 'org.mpris.MediaPlayer2.$playerName')
          : null;
      if (bus == null) return false;
      final res = await Process.run('gdbus', [
        'call',
        '--session',
        '--dest',
        bus,
        '--object-path',
        '/org/mpris/MediaPlayer2',
        '--method',
        'org.mpris.MediaPlayer2.Player.$method',
      ]).timeout(const Duration(seconds: 2));
      return res.exitCode == 0;
    } on Object {
      return false;
    }
  }

  Future<ExternalMediaState?> _queryWindowsSmtc() async {
    try {
      final map = await _smtcChannel
          .invokeMapMethod<String, dynamic>('getCurrentMedia');
      if (map == null) return null;
      final title = (map['title'] as String? ?? '').trim();
      final player = (map['playerName'] as String? ?? 'Windows Media').trim();
      if (title.isEmpty) return null;
      final art = (map['artworkUrl'] as String? ?? '').trim();
      return ExternalMediaState(
        playerName: player,
        playerIdentity: player,
        provider: detectProviderFromPlayer(player, artworkUrl: art),
        status: (map['status'] as String? ?? 'Paused').trim(),
        title: title,
        artist: (map['artist'] as String? ?? '').trim(),
        album: (map['album'] as String? ?? '').trim(),
        artworkUrl: isSafeStreamingUri(art) ? art : null,
      );
    } on Object {
      // MethodChannel not implemented on Windows runner yet — graceful no-op.
      return null;
    }
  }

  /// Returns true if [name] belongs to Maprisma Radio's own MPRIS registration.
  static bool isOwnPlayer(String name) {
    final lower = name.toLowerCase();
    return lower.contains('maprisma_radio') ||
        lower.contains('maprisma-radio') ||
        lower.contains('maprismaradio') ||
        lower.contains('com.maprisma.radio');
  }

  static bool _isOwnPlayer(String name) => isOwnPlayer(name);

  /// Extracts a single- or double-quoted GVariant string (or first array element)
  /// decoding standard backslash escapes in a single pass.
  static String extractGVariantString(String raw, String key) {
    final re = RegExp(
      "'${RegExp.escape(key)}':\\s*<(?:\\[)?(?:'((?:\\\\.|[^'\\\\])*)'|\"((?:\\\\.|[^\"\\\\])*)\")",
    );
    final m = re.firstMatch(raw);
    if (m == null) return '';
    final body = m.group(1) ?? m.group(2);
    if (body == null) return '';
    return body.replaceAllMapped(RegExp(r'\\(.)'), (em) {
      return switch (em.group(1)) {
        'n' => '\n',
        't' => '\t',
        'r' => '\r',
        "'" => "'",
        '"' => '"',
        r'\' => r'\',
        final ch? => ch,
        null => '',
      };
    });
  }
}

/// Helper to decode JSON safely without throwing on malformed payloads.
Map<String, dynamic>? tryDecodeJsonMap(String body) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
  } on Object {
    return null;
  }
  return null;
}
