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
      if (requireUserToken && auth.appleUserToken.isNotEmpty)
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

  static String defaultStorefront([String? localeTag]) {
    final parts = (localeTag ?? '')
        .trim()
        .toLowerCase()
        .split(RegExp('[-_]'))
        .where((s) => s.isNotEmpty)
        .toList();
    if (parts.length >= 2 && RegExp(r'^[a-z]{2}$').hasMatch(parts[1])) {
      return parts[1];
    }
    final code = parts.isNotEmpty ? parts.first : '';
    const supported = {
      'de',
      'fr',
      'es',
      'it',
      'nl',
      'pl',
      'pt',
      'gb',
      'at',
      'ch',
      'us',
    };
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
        'limit': '${limit.clamp(1, 25)}',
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
    return out.length > limit.clamp(1, 25)
        ? out.sublist(0, limit.clamp(1, 25))
        : out;
  }

  /// Track-focused Apple Music catalog search (`types=songs`, `limit<=10`).
  /// Does not attach `Music-User-Token`.
  Future<List<StreamingItem>> searchTracks({
    String artist = '',
    String title = '',
    String genre = '',
    String query = '',
    String? storefront,
    int limit = 10,
  }) async {
    final terms = [artist, title, genre, query]
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .join(' ');
    if (terms.isEmpty) return const [];
    final sf = (storefront != null && storefront.isNotEmpty)
        ? storefront.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '')
        : defaultStorefront(currentLanguage);
    final res = await _authedGet(
      '/catalog/${sf.isEmpty ? 'us' : sf}/search',
      query: {
        'term': terms,
        'types': 'songs',
        'limit': '${limit.clamp(1, 10)}',
      },
      requireUserToken: false,
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw AppleMusicApiException(
        'Apple Music track search failed',
        statusCode: res.statusCode,
      );
    }
    final data = tryDecodeJsonMap(res.body);
    final songs = ((data?['results'] as Map?)?['songs'] as Map?)?['data'];
    if (songs is! List) return const [];
    return [
      for (final raw in songs)
        ? _parseCatalogItem(raw, StreamingItemKind.track),
    ];
  }

  /// Zero-login public iTunes Music catalog search (`https://itunes.apple.com/search`).
  /// Maps results into [StreamingItem]s with `provider: appleMusic` so users can
  /// discover songs and save Apple Music links with zero developer credentials.
  Future<List<StreamingItem>> searchPublicItunesTracks({
    String artist = '',
    String title = '',
    String genre = '',
    String query = '',
    String? storefront,
    int limit = 10,
  }) async {
    if (offline) return const [];
    final a = artist.trim();
    final t = title.trim();
    final g = genre.trim();
    final q = query.trim();
    final terms = [a, t, g, q].where((s) => s.isNotEmpty).join(' ');
    if (terms.isEmpty) return const [];
    final sf = (storefront != null && storefront.isNotEmpty)
        ? storefront.toUpperCase().replaceAll(RegExp(r'[^A-Z]'), '')
        : defaultStorefront(currentLanguage).toUpperCase();
    String? attr;
    if (a.isNotEmpty && t.isEmpty && g.isEmpty && q.isEmpty) {
      attr = 'artistTerm';
    } else if (t.isNotEmpty && a.isEmpty && g.isEmpty && q.isEmpty) {
      attr = 'songTerm';
    }
    final uri = Uri.https('itunes.apple.com', '/search', {
      'term': terms,
      'media': 'music',
      'entity': 'song',
      'country': sf.isEmpty ? 'US' : sf,
      'limit': '${limit.clamp(1, 30)}',
      'attribute': ?attr,
    });
    final res = await _http('GET', uri, const {'Accept': 'application/json'}, null);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw AppleMusicApiException(
        'Public Apple Music catalog search failed',
        statusCode: res.statusCode,
      );
    }
    final data = tryDecodeJsonMap(res.body);
    final list = data?['results'];
    if (list is! List) return const [];
    final out = <StreamingItem>[];
    for (final raw in list) {
      if (raw is! Map) continue;
      final trackId = raw['trackId'];
      final name = (raw['trackName'] as String? ?? '').trim();
      if (trackId == null || name.isEmpty) continue;
      final artistName = (raw['artistName'] as String? ?? '').trim();
      final url = (raw['trackViewUrl'] as String? ?? '').trim();
      if (url.isEmpty || !isSafeStreamingUri(url)) continue;
      final art = (raw['artworkUrl100'] as String? ?? '')
          .replaceAll('100x100bb', '256x256bb');
      final durMs = raw['trackTimeMillis'];
      final durSec = durMs is num && durMs.isFinite && durMs > 0
          ? durMs.toInt() ~/ 1000
          : null;
      out.add(
        StreamingItem(
          id: 'apple:track:$trackId',
          provider: StreamingProvider.appleMusic,
          kind: StreamingItemKind.track,
          title: name,
          subtitle: artistName.isNotEmpty ? artistName : 'Apple Music',
          artworkUrl: isSafeStreamingUri(art) ? art : null,
          uri: url,
          durationSec: durSec,
        ),
      );
    }
    return out;
  }

  /// Parses a validated `https://music.apple.com/...` URL into a [StreamingItem]
  /// so users can save, schedule, and open Apple Music links with zero login.
  static StreamingItem? parseItemFromUrl(String rawUrl, {String? title}) {
    final trimmed = rawUrl.trim();
    if (!isSafeStreamingUri(trimmed)) return null;
    final Uri parsed;
    List<String> segs;
    String songIdParam;
    try {
      parsed = Uri.parse(trimmed);
      segs = parsed.pathSegments.where((s) => s.isNotEmpty).toList();
      songIdParam = parsed.queryParameters['i']?.trim() ?? '';
    } on FormatException {
      return null;
    }
    if (parsed.scheme.toLowerCase() != 'https') return null;
    if (parsed.userInfo.isNotEmpty) return null;
    if (parsed.hasPort) return null;
    if (parsed.host.toLowerCase() != 'music.apple.com') return null;
    if (segs.isEmpty) return null;

    // Optional 2-letter country prefix: /de/album/<slug>/<id> or /album/<slug>/<id>
    var start = 0;
    if (RegExp(r'^[a-z]{2}$', caseSensitive: false).hasMatch(segs[0]) &&
        segs.length >= 2) {
      start = 1;
    }
    final resource = segs[start].toLowerCase();
    final rest = segs.sublist(start + 1);

    StreamingItemKind kind;
    String idPart;
    String? slug;
    var isSongFromAlbum = false;

    if (resource == 'playlist') {
      if (rest.isEmpty || rest.length > 2) return null;
      final candidate = rest.last;
      if (!RegExp(r'^pl\.[A-Za-z0-9._-]+$').hasMatch(candidate)) return null;
      kind = StreamingItemKind.playlist;
      idPart = candidate;
      if (rest.length == 2) slug = rest[0];
    } else if (resource == 'album') {
      if (rest.isEmpty || rest.length > 2) return null;
      final albumId = rest.last;
      if (!RegExp(r'^\d+$').hasMatch(albumId)) return null;
      if (songIdParam.isNotEmpty) {
        if (!RegExp(r'^\d+$').hasMatch(songIdParam)) return null;
        kind = StreamingItemKind.track;
        idPart = songIdParam;
        isSongFromAlbum = true;
      } else {
        kind = StreamingItemKind.album;
        idPart = albumId;
      }
      if (rest.length == 2) slug = rest[0];
    } else if (resource == 'song') {
      if (rest.isEmpty || rest.length > 2) return null;
      final songId = rest.last;
      if (!RegExp(r'^\d+$').hasMatch(songId)) return null;
      kind = StreamingItemKind.track;
      idPart = songId;
      if (rest.length == 2) slug = rest[0];
    } else {
      return null;
    }

    String resolvedTitle = (title ?? '').trim();
    if (resolvedTitle.isEmpty && slug != null && slug.isNotEmpty) {
      String decoded = slug;
      try {
        decoded = Uri.decodeComponent(slug);
      } on Object {
        decoded = slug;
      }
      final words = decoded
          .replaceAll(RegExp(r'[-_]+'), ' ')
          .trim()
          .split(RegExp(r'\s+'))
          .where((w) => w.isNotEmpty)
          .map((w) => '${w[0].toUpperCase()}${w.length > 1 ? w.substring(1) : ''}')
          .join(' ');
      if (words.isNotEmpty &&
          !RegExp(r'^(id|pl\.)', caseSensitive: false).hasMatch(words)) {
        resolvedTitle = isSongFromAlbum ? 'Track ($words)' : words;
      }
    }
    if (resolvedTitle.isEmpty) {
      resolvedTitle = switch (kind) {
        StreamingItemKind.track => 'Apple Music Track',
        StreamingItemKind.album => 'Apple Music Album',
        StreamingItemKind.playlist => 'Apple Music Playlist',
        _ => 'Apple Music',
      };
    }

    return StreamingItem(
      id: 'apple:${kind.wire}:$idPart',
      provider: StreamingProvider.appleMusic,
      kind: kind,
      title: resolvedTitle,
      subtitle: 'Apple Music',
      uri: trimmed,
    );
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
