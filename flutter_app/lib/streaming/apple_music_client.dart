import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'media_bridge.dart';
import 'spotify_client.dart';

class AppleMusicApiException implements Exception {
  const AppleMusicApiException(this.message, {this.statusCode});
  final String message;
  final int? statusCode;

  @override
  String toString() => statusCode == null
      ? message
      : 'AppleMusicApiException($statusCode): $message';
}

/// Apple Music API client using Developer JWT + Music User Token.
class AppleMusicClient {
  AppleMusicClient({
    required this.authStore,
    StreamingHttpHandler? http,
    this.offline = false,
  }) : _http = http ?? defaultStreamingHttp;

  final StreamingAuthStore authStore;
  final StreamingHttpHandler _http;
  final bool offline;

  static const _apiBase = 'https://api.music.apple.com/v1';

  Future<StreamingHttpResponse> _authedGet(
    String path, {
    Map<String, String>? query,
    bool requireUserToken = true,
  }) async {
    if (offline) {
      throw const AppleMusicApiException('Offline mode');
    }
    final auth = authStore.load();
    if (auth.appleDeveloperToken.isEmpty ||
        (requireUserToken && auth.appleUserToken.isEmpty)) {
      throw const AppleMusicApiException('Apple Music is not connected');
    }
    final uri = Uri.parse('$_apiBase$path').replace(queryParameters: query);
    final headers = <String, String>{
      'Authorization': 'Bearer ${auth.appleDeveloperToken}',
      if (auth.appleUserToken.isNotEmpty)
        'Music-User-Token': auth.appleUserToken,
    };
    return _http('GET', uri, headers, null);
  }

  Future<List<StreamingItem>> fetchLibraryPlaylists({int limit = 50}) async {
    final res = await _authedGet(
      '/me/library/playlists',
      query: {'limit': '$limit'},
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw AppleMusicApiException(
        'Failed to fetch Apple Music playlists',
        statusCode: res.statusCode,
      );
    }
    final data = tryDecodeJsonMap(res.body);
    final items = data?['data'];
    if (items is! List) return const [];
    return [
      for (final raw in items)
        ? _parseLibraryPlaylist(raw),
    ];
  }

  static String defaultStorefront([String? languageCode]) {
    final code = (languageCode ?? '').trim().toLowerCase().split(RegExp('[-_]')).first;
    const supported = {'de', 'fr', 'es', 'it', 'nl', 'pl', 'pt', 'gb', 'at', 'ch', 'us'};
    if (supported.contains(code)) return code;
    return 'us';
  }

  static String appleUriToWebUrl(String uri, {String storefront = 'us'}) {
    if (uri.startsWith('https://') || uri.startsWith('http://')) return uri;
    final parts = uri.split(':');
    if (parts.length >= 3 && parts[0] == 'apple') {
      final rawKind = parts[1];
      final id = parts.sublist(2).join(':');
      final webKind = switch (rawKind) {
        'track' || 'song' => 'song',
        'playlist' => 'playlist',
        'album' => 'album',
        _ => '',
      };
      if (webKind.isNotEmpty && RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(id)) {
        return 'https://music.apple.com/$storefront/$webKind/$id';
      }
    }
    return 'https://music.apple.com/';
  }

  Future<List<StreamingItem>> search(
    String query, {
    String? storefront,
    int limit = 10,
  }) async {
    final q = query.trim();
    if (q.isEmpty) return const [];
    final sf = (storefront != null && storefront.isNotEmpty)
        ? storefront
        : defaultStorefront(currentLanguage);
    final res = await _authedGet(
      '/catalog/$sf/search',
      query: {
        'term': q,
        'types': 'songs,playlists,albums',
        'limit': '$limit',
      },
      requireUserToken: false,
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw AppleMusicApiException(
        'Apple Music search failed',
        statusCode: res.statusCode,
      );
    }
    final data = tryDecodeJsonMap(res.body);
    final results = data?['results'];
    if (results is! Map) return const [];
    final out = <StreamingItem>[];

    void collect(String sectionKey, StreamingItemKind kind) {
      final sec = results[sectionKey];
      final list = sec is Map ? sec['data'] : null;
      if (list is! List) return;
      for (final raw in list) {
        final item = _parseCatalogItem(raw, kind);
        if (item != null) out.add(item);
      }
    }

    collect('songs', StreamingItemKind.track);
    collect('playlists', StreamingItemKind.playlist);
    collect('albums', StreamingItemKind.album);
    return out;
  }

  /// Opens an Apple Music URL (or `apple:` URI) in the system browser / Apple Music web player.
  Future<bool> openItem(String url) async {
    final trimmed = url.trim();
    if (!isSafeStreamingUri(trimmed)) return false;
    final target = trimmed.startsWith('apple:')
        ? appleUriToWebUrl(trimmed, storefront: defaultStorefront(currentLanguage))
        : trimmed;
    return openExternalStreamingUri(target);
  }

  static StreamingItem? _parseLibraryPlaylist(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'] as String?;
    final attrs = raw['attributes'];
    if (id == null || id.isEmpty || attrs is! Map) return null;
    final name = attrs['name'] as String? ?? '';
    if (name.isEmpty) return null;
    final playParams = attrs['playParams'];
    final catalogId = playParams is Map ? playParams['catalogId'] as String? : null;
    final url = (attrs['url'] as String?) ??
        'https://music.apple.com/library/playlist/${catalogId ?? id}';
    return StreamingItem(
      id: 'apple:playlist:$id',
      provider: StreamingProvider.appleMusic,
      kind: StreamingItemKind.playlist,
      title: name,
      subtitle: (attrs['curatorName'] as String?) ?? 'Apple Music',
      artworkUrl: _artworkUrl(attrs['artwork']),
      uri: isSafeStreamingUri(url) ? url : 'https://music.apple.com/',
    );
  }

  static StreamingItem? _parseCatalogItem(Object? raw, StreamingItemKind kind) {
    if (raw is! Map) return null;
    final id = raw['id'] as String?;
    final attrs = raw['attributes'];
    if (id == null || id.isEmpty || attrs is! Map) return null;
    final name = attrs['name'] as String? ?? '';
    if (name.isEmpty) return null;
    final url = attrs['url'] as String? ?? 'https://music.apple.com/';
    final artist = (attrs['artistName'] as String?) ??
        (attrs['curatorName'] as String?) ??
        'Apple Music';
    final durMs = (attrs['durationInMillis'] as num?)?.toInt();
    return StreamingItem(
      id: 'apple:${kind.wire}:$id',
      provider: StreamingProvider.appleMusic,
      kind: kind,
      title: name,
      subtitle: artist,
      artworkUrl: _artworkUrl(attrs['artwork']),
      uri: isSafeStreamingUri(url) ? url : 'https://music.apple.com/',
      durationSec: durMs != null ? durMs ~/ 1000 : null,
    );
  }

  static String? _artworkUrl(Object? artwork) {
    if (artwork is! Map) return null;
    final template = artwork['url'];
    if (template is! String || template.isEmpty) return null;
    final resolved = template
        .replaceAll('{w}', '256')
        .replaceAll('{h}', '256');
    return isSafeStreamingUri(resolved) ? resolved : null;
  }
}
