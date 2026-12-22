import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'media_bridge.dart';

/// Validates `https://music.amazon.*` URLs and builds [StreamingItem]s for
/// Amazon Music playlists, albums, stations, or tracks.
class AmazonMusicHelper {
  const AmazonMusicHelper._();

  static final RegExp _amazonMusicHost = RegExp(
    r'^music\.amazon\.[a-z]{2,3}(\.[a-z]{2})?$',
    caseSensitive: false,
  );

  /// Returns true when [rawUrl] is a valid `https://music.amazon.*` URL.
  static bool isValidUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (!isSafeStreamingUri(trimmed)) return false;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.scheme != 'https') return false;
    return _amazonMusicHost.hasMatch(uri.host);
  }

  /// Parses an Amazon Music URL into a [StreamingItem], or returns null if invalid.
  static StreamingItem? parseItem(String rawUrl, {String? title}) {
    final trimmed = rawUrl.trim();
    if (!isValidUrl(trimmed)) return null;
    final uri = Uri.parse(trimmed);
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    var kind = StreamingItemKind.url;
    if (segments.contains('playlists')) {
      kind = StreamingItemKind.playlist;
    } else if (segments.contains('albums')) {
      kind = StreamingItemKind.album;
    } else if (segments.contains('tracks')) {
      kind = StreamingItemKind.track;
    } else if (segments.contains('stations')) {
      kind = StreamingItemKind.show;
    }
    final digest = sha256.convert(utf8.encode(trimmed)).toString().substring(0, 12);
    final cleanTitle = (title ?? '').trim();
    final inferredTitle = cleanTitle.isNotEmpty
        ? cleanTitle
        : (segments.isNotEmpty ? segments.last : 'Amazon Music');
    return StreamingItem(
      id: 'amazon:$digest',
      provider: StreamingProvider.amazonMusic,
      kind: kind,
      title: inferredTitle,
      subtitle: uri.host,
      uri: trimmed,
    );
  }

  /// Opens a validated Amazon Music URL in the default browser (controlled via MPRIS/SMTC).
  static Future<bool> openUrl(String url) async {
    if (!isValidUrl(url)) return false;
    return openExternalStreamingUri(url.trim());
  }
}
