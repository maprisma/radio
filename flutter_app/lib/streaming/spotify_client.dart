import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'media_bridge.dart';

/// HTTP response abstraction for testable Spotify & Apple Music clients.
class StreamingHttpResponse {
  const StreamingHttpResponse(this.statusCode, this.body);
  final int statusCode;
  final String body;
}

typedef StreamingHttpHandler = Future<StreamingHttpResponse> Function(
  String method,
  Uri uri,
  Map<String, String> headers,
  String? body,
);

/// Default `dart:io` HTTP transport with strict timeouts.
Future<StreamingHttpResponse> defaultStreamingHttp(
  String method,
  Uri uri,
  Map<String, String> headers,
  String? body,
) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final req = await client.openUrl(method, uri);
    headers.forEach((k, v) => req.headers.set(k, v));
    if (body != null) {
      req.write(body);
    }
    final res = await req.close().timeout(const Duration(seconds: 15));
    final text = await res.transform(utf8.decoder).join();
    return StreamingHttpResponse(res.statusCode, text);
  } finally {
    client.close();
  }
}

enum StreamingPlayOutcome { playing, openedExternal, failed }

class SpotifyApiException implements Exception {
  const SpotifyApiException(this.message, {this.statusCode});
  final String message;
  final int? statusCode;

  @override
  String toString() =>
      statusCode == null ? message : 'SpotifyApiException($statusCode): $message';
}

/// Spotify Web API + OAuth 2.0 PKCE client.
class SpotifyClient {
  SpotifyClient({
    required this.authStore,
    StreamingHttpHandler? http,
    Future<bool> Function(String uri)? openExternal,
    this.offline = false,
  }) : _http = http ?? defaultStreamingHttp,
       _openExternal = openExternal ?? openExternalStreamingUri;

  final StreamingAuthStore authStore;
  final StreamingHttpHandler _http;
  final Future<bool> Function(String uri) _openExternal;
  final bool offline;

  static const _authEndpoint = 'https://accounts.spotify.com/authorize';
  static const _tokenEndpoint = 'https://accounts.spotify.com/api/token';
  static const _apiBase = 'https://api.spotify.com/v1';

  static const List<String> defaultScopes = [
    'user-library-read',
    'user-read-playback-position',
    'playlist-read-private',
    'playlist-read-collaborative',
    'user-read-playback-state',
    'user-modify-playback-state',
    'user-read-currently-playing',
  ];

  static final RegExp _spotifyIdRe = RegExp(r'^[A-Za-z0-9]{1,64}$');

  /// Parses a validated `https://open.spotify.com/...` URL or `spotify:<type>:<id>` URI
  /// into a [StreamingItem] so users can save, schedule, and open Spotify links without signing in.
  static StreamingItem? parseItemFromUrl(String rawUrl, {String? title}) {
    final trimmed = rawUrl.trim();
    if (!isSafeStreamingUri(trimmed)) return null;

    const allowed = {'track', 'album', 'playlist', 'show', 'episode'};
    String? kindStr;
    String? itemId;

    if (trimmed.toLowerCase().startsWith('spotify:')) {
      final parts = trimmed.split(':');
      if (parts.length == 3 && allowed.contains(parts[1].toLowerCase())) {
        kindStr = parts[1].toLowerCase();
        itemId = parts[2].trim();
      }
    } else {
      final Uri parsed;
      try {
        parsed = Uri.parse(trimmed);
      } on FormatException {
        return null;
      }
      if (parsed.scheme.toLowerCase() != 'https') return null;
      if (parsed.userInfo.isNotEmpty) return null;
      if (parsed.hasPort) return null;
      if (parsed.host.toLowerCase() != 'open.spotify.com') return null;
      List<String> segs;
      try {
        segs = parsed.pathSegments.where((s) => s.isNotEmpty).toList();
      } on FormatException {
        return null;
      }
      final offset =
          segs.isNotEmpty &&
                  RegExp(r'^intl-[a-z]{2}(-[a-z]{2})?$', caseSensitive: false)
                      .hasMatch(segs[0])
              ? 1
              : 0;
      if (segs.length == offset + 2 &&
          allowed.contains(segs[offset].toLowerCase())) {
        kindStr = segs[offset].toLowerCase();
        itemId = segs[offset + 1].trim();
      }
    }

    if (kindStr == null ||
        itemId == null ||
        !RegExp(r'^[A-Za-z0-9]{15,32}$').hasMatch(itemId)) {
      return null;
    }

    final kind = switch (kindStr) {
      'track' => StreamingItemKind.track,
      'album' => StreamingItemKind.album,
      'playlist' => StreamingItemKind.playlist,
      'show' => StreamingItemKind.show,
      'episode' => StreamingItemKind.episode,
      _ => StreamingItemKind.url,
    };
    final kindLabel = '${kindStr[0].toUpperCase()}${kindStr.substring(1)}';
    final cleanTitle = (title ?? '').trim();
    final canonicalUri = 'spotify:$kindStr:$itemId';

    return StreamingItem(
      id: canonicalUri,
      provider: StreamingProvider.spotify,
      kind: kind,
      title: cleanTitle.isNotEmpty ? cleanTitle : 'Spotify $kindLabel',
      subtitle: 'Spotify',
      uri: canonicalUri,
    );
  }

  /// Extracts a Spotify resource ID from a bare ID, `spotify:<type>:<id>` URI,
  /// or `https://open.spotify.com/<type>/<id>` URL.
  static String? extractSpotifyId(
    String idOrUri, {
    String expectedType = 'show',
  }) {
    final trimmed = idOrUri.trim();
    if (trimmed.isEmpty) return null;
    if (_spotifyIdRe.hasMatch(trimmed)) return trimmed;
    final parts = trimmed.split(':');
    if (parts.length == 3 &&
        parts[0] == 'spotify' &&
        parts[1] == expectedType &&
        _spotifyIdRe.hasMatch(parts[2])) {
      return parts[2];
    }
    final uri = Uri.tryParse(trimmed);
    if (uri != null &&
        uri.host.toLowerCase() == 'open.spotify.com' &&
        uri.pathSegments.length >= 2 &&
        uri.pathSegments[0] == expectedType &&
        _spotifyIdRe.hasMatch(uri.pathSegments[1])) {
      return uri.pathSegments[1];
    }
    return null;
  }

  static const int preferredCallbackPort = 8888;
  static const String preferredRedirectUri =
      'http://127.0.0.1:$preferredCallbackPort/callback';

  int _authGeneration = 0;
  Future<StreamingAuthData>? _refreshInFlight;

  /// Invalidates any in-flight token refresh so it cannot resurrect signed-out credentials.
  void invalidatePendingAuth() {
    _authGeneration++;
    _refreshInFlight = null;
  }

  static String _friendlyStatusMessage(int statusCode, String fallback) =>
      switch (statusCode) {
        401 => 'Spotify session expired. Please sign in again.',
        403 =>
          'Spotify denied access (403). Direct playback requires Spotify Premium and (in Personal/Development Mode) your account must be added to your app allowlist.',
        404 =>
          'No active Spotify device found. Open Spotify on this device or another device and try again.',
        429 => 'Spotify rate limit reached. Please wait a moment and try again.',
        _ => fallback,
      };

  /// Runs the full OAuth 2.0 Authorization Code + PKCE flow via a temporary
  /// loopback HTTP server (`http://127.0.0.1:<port>/callback`).
  Future<StreamingAuthData> authenticatePkce({
    required String clientId,
    required Future<bool> Function(Uri authUrl) launchBrowser,
    int? port,
    Duration timeout = const Duration(minutes: 3),
  }) async {
    final cleanId = clientId.trim();
    if (cleanId.isEmpty) {
      throw const SpotifyApiException('Spotify Client ID is required.');
    }
    final gen = _authGeneration;
    final pkce = PkcePair.generate();
    final state = _randomState();
    HttpServer server;
    if (port != null) {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    } else {
      try {
        server = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          preferredCallbackPort,
        );
      } on SocketException {
        server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      }
    }
    final redirectUri = 'http://127.0.0.1:${server.port}/callback';

    try {
      final authUrl = Uri.parse(_authEndpoint).replace(
        queryParameters: {
          'client_id': cleanId,
          'response_type': 'code',
          'redirect_uri': redirectUri,
          'code_challenge_method': 'S256',
          'code_challenge': pkce.codeChallenge,
          'state': state,
          'scope': defaultScopes.join(' '),
        },
      );

      final codeCompleter = Completer<String>();
      late StreamSubscription<HttpRequest> sub;
      sub = server.listen((req) async {
        if (req.uri.path != '/callback') {
          req.response
            ..statusCode = HttpStatus.notFound
            ..close();
          return;
        }
        final err = req.uri.queryParameters['error'];
        final gotState = req.uri.queryParameters['state'];
        final code = req.uri.queryParameters['code'];
        req.response.headers.contentType = ContentType.html;
        if (err != null || gotState != state || code == null || code.isEmpty) {
          req.response.write(
            '<html><body><h3>Spotify sign-in cancelled or failed.</h3>'
            '<p>You may close this tab.</p></body></html>',
          );
          await req.response.close();
          if (!codeCompleter.isCompleted) {
            codeCompleter.completeError(
              SpotifyApiException(err ?? 'Invalid OAuth callback state'),
            );
          }
          return;
        }
        req.response.write(
          '<html><body><h3>Signed in to Maprisma Radio.</h3>'
          '<p>You may close this tab and return to the app.</p></body></html>',
        );
        await req.response.close();
        if (!codeCompleter.isCompleted) {
          codeCompleter.complete(code);
        }
      });

      final launched = await launchBrowser(authUrl);
      if (!launched) {
        throw const SpotifyApiException(
          'Could not open the browser for Spotify sign-in.',
        );
      }
      final code = await codeCompleter.future.timeout(
        timeout,
        onTimeout: () => throw const SpotifyApiException('Spotify sign-in timed out.'),
      );
      await sub.cancel();

      return await exchangeCode(
        clientId: cleanId,
        code: code,
        redirectUri: redirectUri,
        codeVerifier: pkce.codeVerifier,
        expectedGeneration: gen,
      );
    } finally {
      await server.close(force: true);
    }
  }

  Future<StreamingAuthData> exchangeCode({
    required String clientId,
    required String code,
    required String redirectUri,
    required String codeVerifier,
    int? expectedGeneration,
  }) async {
    final gen = expectedGeneration ?? _authGeneration;
    final res = await _http(
      'POST',
      Uri.parse(_tokenEndpoint),
      {'Content-Type': 'application/x-www-form-urlencoded'},
      Uri(
        queryParameters: {
          'grant_type': 'authorization_code',
          'code': code,
          'redirect_uri': redirectUri,
          'client_id': clientId,
          'code_verifier': codeVerifier,
        },
      ).query,
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw SpotifyApiException(
        _friendlyStatusMessage(res.statusCode, 'Token exchange failed'),
        statusCode: res.statusCode,
      );
    }
    final json = tryDecodeJsonMap(res.body);
    if (json == null || json['access_token'] is! String) {
      throw const SpotifyApiException('Invalid token response');
    }
    if (gen != _authGeneration) {
      throw const SpotifyApiException('Spotify signed out during sign-in');
    }
    final expiresIn = (json['expires_in'] as num?)?.toInt() ?? 3600;
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final newAccess = json['access_token'] as String;
    final newRefresh = json['refresh_token'] as String?;
    final (next, saved) = authStore.update((disk) {
      if (gen != _authGeneration) return disk;
      return disk.copyWith(
        spotifyClientId: clientId,
        spotifyAccessToken: newAccess,
        // Never inherit a previous account's refresh token on a fresh sign-in.
        spotifyRefreshToken: newRefresh ?? '',
        spotifyExpiresAt: nowSec + expiresIn,
      );
    });
    if (gen != _authGeneration) {
      throw const SpotifyApiException('Spotify signed out during sign-in');
    }
    if (!saved) {
      throw SpotifyApiException(
        authStore.lastError ?? 'Could not save Spotify credentials',
      );
    }
    // Invalidate any pre-existing refresh requests from a previous session.
    _authGeneration++;
    return next;
  }

  Future<StreamingAuthData> refreshToken([StreamingAuthData? current]) {
    final existing = _refreshInFlight;
    if (existing != null) return existing;
    final gen = _authGeneration;
    late final Future<StreamingAuthData> future;
    future = () async {
      try {
        return await _performRefresh(current, gen);
      } finally {
        if (identical(_refreshInFlight, future)) {
          _refreshInFlight = null;
        }
      }
    }();
    _refreshInFlight = future;
    return future;
  }

  Future<StreamingAuthData> _performRefresh(
    StreamingAuthData? current,
    int gen,
  ) async {
    final auth = current ?? authStore.load();
    if (auth.spotifyRefreshToken.isEmpty || auth.spotifyClientId.isEmpty) {
      throw const SpotifyApiException('No Spotify refresh token available');
    }
    final res = await _http(
      'POST',
      Uri.parse(_tokenEndpoint),
      {'Content-Type': 'application/x-www-form-urlencoded'},
      Uri(
        queryParameters: {
          'grant_type': 'refresh_token',
          'refresh_token': auth.spotifyRefreshToken,
          'client_id': auth.spotifyClientId,
        },
      ).query,
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final errBody = tryDecodeJsonMap(res.body);
      final errCode = errBody?['error'] as String? ?? '';
      final isRevoked =
          res.statusCode == 401 ||
          (res.statusCode == 400 && errCode == 'invalid_grant');
      if (isRevoked) {
        authStore.update((disk) {
          if (disk.spotifyRefreshToken != auth.spotifyRefreshToken ||
              gen != _authGeneration) {
            return disk;
          }
          return disk.copyWith(
            spotifyAccessToken: '',
            spotifyRefreshToken: '',
            spotifyExpiresAt: 0,
          );
        });
        throw SpotifyApiException(
          'Spotify session expired. Please sign in again.',
          statusCode: res.statusCode,
        );
      }
      throw SpotifyApiException(
        _friendlyStatusMessage(res.statusCode, 'Token refresh failed'),
        statusCode: res.statusCode,
      );
    }
    final json = tryDecodeJsonMap(res.body);
    if (json == null || json['access_token'] is! String) {
      throw const SpotifyApiException('Invalid refresh response');
    }
    if (gen != _authGeneration) {
      throw const SpotifyApiException('Spotify signed out during token refresh');
    }
    final expiresIn = (json['expires_in'] as num?)?.toInt() ?? 3600;
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final newAccess = json['access_token'] as String;
    final newRefresh =
        json['refresh_token'] as String? ?? auth.spotifyRefreshToken;
    final (next, saved) = authStore.update((disk) {
      // Do not resurrect credentials if signed out or switched account while refreshing.
      if (disk.spotifyRefreshToken.isEmpty ||
          disk.spotifyRefreshToken != auth.spotifyRefreshToken ||
          gen != _authGeneration) {
        return disk;
      }
      return disk.copyWith(
        spotifyAccessToken: newAccess,
        spotifyRefreshToken: newRefresh,
        spotifyExpiresAt: nowSec + expiresIn,
      );
    });
    if (!saved) {
      throw SpotifyApiException(
        authStore.lastError ?? 'Could not save refreshed Spotify credentials',
      );
    }
    return next;
  }

  Future<String> _validAccessToken() async {
    var auth = authStore.load();
    if (!auth.isSpotifyConnected) {
      throw const SpotifyApiException('Spotify is not connected');
    }
    if (auth.isSpotifyExpired && auth.spotifyRefreshToken.isNotEmpty) {
      auth = await refreshToken(auth);
    }
    return auth.spotifyAccessToken;
  }

  Future<StreamingHttpResponse> _authedRequest(
    String method,
    String path, {
    Map<String, String>? query,
    Object? jsonBody,
  }) async {
    if (offline) {
      throw const SpotifyApiException('Offline mode');
    }
    var token = await _validAccessToken();
    final uri = Uri.parse('$_apiBase$path').replace(queryParameters: query);
    final headers = <String, String>{
      'Authorization': 'Bearer $token',
      if (jsonBody != null) 'Content-Type': 'application/json',
    };
    final bodyStr = jsonBody != null ? jsonEncode(jsonBody) : null;
    var res = await _http(method, uri, headers, bodyStr);
    if (res.statusCode == 401) {
      final auth = authStore.load();
      if (auth.spotifyRefreshToken.isNotEmpty) {
        final refreshed = await refreshToken(auth);
        token = refreshed.spotifyAccessToken;
        res = await _http(
          method,
          uri,
          {
            'Authorization': 'Bearer $token',
            if (jsonBody != null) 'Content-Type': 'application/json',
          },
          bodyStr,
        );
      }
    }
    return res;
  }

  Future<List<StreamingItem>> fetchPlaylists({int limit = 50}) async {
    final res = await _authedRequest(
      'GET',
      '/me/playlists',
      query: {'limit': '$limit'},
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw SpotifyApiException('Failed to fetch playlists', statusCode: res.statusCode);
    }
    final data = tryDecodeJsonMap(res.body);
    final items = data?['items'];
    if (items is! List) return const [];
    return [
      for (final raw in items)
        ? _parsePlaylist(raw),
    ];
  }

  Future<List<StreamingItem>> fetchSavedTracks({int limit = 50}) async {
    final res = await _authedRequest(
      'GET',
      '/me/tracks',
      query: {'limit': '$limit'},
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw SpotifyApiException('Failed to fetch saved tracks', statusCode: res.statusCode);
    }
    final data = tryDecodeJsonMap(res.body);
    final items = data?['items'];
    if (items is! List) return const [];
    return [
      for (final raw in items)
        if (raw is Map) ? _parseTrack(raw['track']),
    ];
  }

  Future<List<StreamingItem>> fetchSavedShows({int limit = 50}) async {
    final res = await _authedRequest(
      'GET',
      '/me/shows',
      query: {'limit': '$limit'},
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw SpotifyApiException('Failed to fetch saved shows', statusCode: res.statusCode);
    }
    final data = tryDecodeJsonMap(res.body);
    final items = data?['items'];
    if (items is! List) return const [];
    return [
      for (final raw in items)
        if (raw is Map) ? _parseShow(raw['show']),
    ];
  }

  /// Fetches the user's saved podcast episodes (`GET /v1/me/episodes`).
  /// Requires `user-library-read` (and `user-read-playback-position` for resume points).
  Future<List<StreamingItem>> fetchSavedEpisodes({int limit = 50}) async {
    final res = await _authedRequest(
      'GET',
      '/me/episodes',
      query: {'limit': '${limit.clamp(1, 50)}'},
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw SpotifyApiException(
        _friendlyStatusMessage(res.statusCode, 'Failed to fetch saved episodes'),
        statusCode: res.statusCode,
      );
    }
    final data = tryDecodeJsonMap(res.body);
    final items = data?['items'];
    if (items is! List) return const [];
    return [
      for (final raw in items)
        if (raw is Map) ? _parseEpisode(raw['episode']),
    ];
  }

  /// Fetches episodes of a Spotify podcast show (`GET /v1/shows/{id}/episodes`).
  Future<List<StreamingItem>> fetchShowEpisodes(
    String showIdOrUri, {
    String? showName,
    int limit = 30,
  }) async {
    final id = extractSpotifyId(showIdOrUri, expectedType: 'show');
    if (id == null) {
      throw const SpotifyApiException('Invalid Spotify show ID.');
    }
    final res = await _authedRequest(
      'GET',
      '/shows/$id/episodes',
      query: {'limit': '${limit.clamp(1, 50)}'},
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw SpotifyApiException(
        _friendlyStatusMessage(res.statusCode, 'Failed to fetch show episodes'),
        statusCode: res.statusCode,
      );
    }
    final data = tryDecodeJsonMap(res.body);
    final items = data?['items'];
    if (items is! List) return const [];
    return [
      for (final raw in items)
        ? _parseEpisode(raw, fallbackShowName: showName),
    ];
  }

  /// Last human-readable failure message from [addToQueue], if any.
  String? lastQueueError;

  /// Appends a Spotify track or episode URI to the active Spotify Connect queue
  /// (`POST /v1/me/player/queue`).
  Future<bool> addToQueue(String uri) async {
    lastQueueError = null;
    final trimmed = uri.trim();
    if (!isSafeStreamingUri(trimmed)) {
      lastQueueError = 'Invalid Spotify URI.';
      return false;
    }
    if (!trimmed.startsWith('spotify:track:') &&
        !trimmed.startsWith('spotify:episode:')) {
      lastQueueError = 'Only Spotify tracks and episodes can be queued.';
      return false;
    }
    if (!authStore.load().isSpotifyConnected) {
      lastQueueError = 'Sign in to Spotify first to add items to your queue.';
      return false;
    }
    try {
      final res = await _authedRequest(
        'POST',
        '/me/player/queue',
        query: {'uri': trimmed},
      );
      if (res.statusCode >= 200 && res.statusCode < 300) {
        return true;
      }
      lastQueueError = _friendlyStatusMessage(
        res.statusCode,
        'Could not add to Spotify queue.',
      );
      return false;
    } on SpotifyApiException catch (e) {
      lastQueueError = e.message;
      return false;
    } on Object {
      lastQueueError = 'Could not add to Spotify queue.';
      return false;
    }
  }

  Future<List<StreamingItem>> search(String query, {int limit = 10}) async {
    final q = query.trim();
    if (q.isEmpty) return const [];
    final res = await _authedRequest(
      'GET',
      '/search',
      query: {
        'q': q,
        'type': 'track,playlist,album,show,episode',
        'limit': '$limit',
      },
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw SpotifyApiException(
        _friendlyStatusMessage(res.statusCode, 'Spotify search failed'),
        statusCode: res.statusCode,
      );
    }
    final data = tryDecodeJsonMap(res.body);
    if (data == null) return const [];
    final out = <StreamingItem>[];
    final tracks = (data['tracks'] as Map?)?['items'];
    if (tracks is List) {
      for (final t in tracks) {
        final item = _parseTrack(t);
        if (item != null) out.add(item);
      }
    }
    final playlists = (data['playlists'] as Map?)?['items'];
    if (playlists is List) {
      for (final pl in playlists) {
        final item = _parsePlaylist(pl);
        if (item != null) out.add(item);
      }
    }
    final albums = (data['albums'] as Map?)?['items'];
    if (albums is List) {
      for (final al in albums) {
        final item = _parseAlbum(al);
        if (item != null) out.add(item);
      }
    }
    final shows = (data['shows'] as Map?)?['items'];
    if (shows is List) {
      for (final sh in shows) {
        final item = _parseShow(sh);
        if (item != null) out.add(item);
      }
    }
    final episodes = (data['episodes'] as Map?)?['items'];
    if (episodes is List) {
      for (final ep in episodes) {
        final item = _parseEpisode(ep);
        if (item != null) out.add(item);
      }
    }
    return out;
  }

  static String _sanitizeQueryTerm(String raw) => raw
      .replaceAll('"', ' ')
      .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  /// Track-focused Spotify Web API search (`type=track`, `limit<=10`) supporting
  /// structured `artist:"..."`, `track:"..."`, `genre:"..."` field filters with
  /// an automatic plain-text fallback if the structured search returns empty.
  Future<List<StreamingItem>> searchTracks({
    String artist = '',
    String title = '',
    String genre = '',
    String query = '',
    int limit = 10,
  }) async {
    final a = _sanitizeQueryTerm(artist);
    final t = _sanitizeQueryTerm(title);
    final g = _sanitizeQueryTerm(genre);
    final q = _sanitizeQueryTerm(query);
    final parts = <String>[
      if (a.isNotEmpty) 'artist:"$a"',
      if (t.isNotEmpty) 'track:"$t"',
      if (g.isNotEmpty) 'genre:"$g"',
      if (q.isNotEmpty) q,
    ];
    if (parts.isEmpty) return const [];
    final clampedLimit = limit.clamp(1, 10);

    Future<List<StreamingItem>> runQuery(String expr) async {
      final res = await _authedRequest(
        'GET',
        '/search',
        query: {
          'q': expr,
          'type': 'track',
          'limit': '$clampedLimit',
        },
      );
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw SpotifyApiException(
          _friendlyStatusMessage(res.statusCode, 'Spotify track search failed'),
          statusCode: res.statusCode,
        );
      }
      final data = tryDecodeJsonMap(res.body);
      final tracks = (data?['tracks'] as Map?)?['items'];
      if (tracks is! List) return const [];
      return [
        for (final raw in tracks)
          ? _parseTrack(raw),
      ];
    }

    final structured = parts.join(' ');
    var out = await runQuery(structured);
    final plain = [a, t, g, q].where((s) => s.isNotEmpty).join(' ');
    if (out.isEmpty && plain.isNotEmpty && plain != structured) {
      out = await runQuery(plain);
    }
    return out;
  }

  /// Resumes the current Spotify Connect playback position without restarting the track.
  Future<bool> resume() async {
    try {
      final res = await _authedRequest('PUT', '/me/player/play');
      return res.statusCode >= 200 && res.statusCode < 300;
    } on Object {
      return false;
    }
  }

  /// Starts playback of [uri] via Spotify Connect (`PUT /me/player/play`) and
  /// distinguishes confirmed playback from browser fallback or failure.
  Future<StreamingPlayOutcome> playUriWithOutcome(String uri) async {
    final trimmed = uri.trim();
    if (!isSafeStreamingUri(trimmed)) return StreamingPlayOutcome.failed;
    if (!authStore.load().isSpotifyConnected) {
      final opened = await _openExternal(spotifyUriToWebUrl(trimmed));
      return opened
          ? StreamingPlayOutcome.openedExternal
          : StreamingPlayOutcome.failed;
    }
    try {
      final isTrack = trimmed.startsWith('spotify:track:') ||
          trimmed.startsWith('spotify:episode:');
      final res = await _authedRequest(
        'PUT',
        '/me/player/play',
        jsonBody: isTrack ? {'uris': [trimmed]} : {'context_uri': trimmed},
      );
      if (res.statusCode >= 200 && res.statusCode < 300) {
        return StreamingPlayOutcome.playing;
      }
      if (res.statusCode == 403 || res.statusCode == 404) {
        final opened = await _openExternal(spotifyUriToWebUrl(trimmed));
        return opened
            ? StreamingPlayOutcome.openedExternal
            : StreamingPlayOutcome.failed;
      }
      return StreamingPlayOutcome.failed;
    } on Object {
      final opened = await _openExternal(spotifyUriToWebUrl(trimmed));
      return opened
          ? StreamingPlayOutcome.openedExternal
          : StreamingPlayOutcome.failed;
    }
  }

  /// Starts playback of [uri] via Spotify Connect (`PUT /me/player/play`).
  /// Returns true if Spotify accepted the command or the OS opened the web link.
  Future<bool> playUri(String uri) async =>
      (await playUriWithOutcome(uri)) != StreamingPlayOutcome.failed;

  Future<bool> pause() async {
    try {
      final res = await _authedRequest('PUT', '/me/player/pause');
      return res.statusCode >= 200 && res.statusCode < 300;
    } on Object {
      return false;
    }
  }

  Future<bool> next() async {
    try {
      final res = await _authedRequest('POST', '/me/player/next');
      return res.statusCode >= 200 && res.statusCode < 300;
    } on Object {
      return false;
    }
  }

  Future<bool> previous() async {
    try {
      final res = await _authedRequest('POST', '/me/player/previous');
      return res.statusCode >= 200 && res.statusCode < 300;
    } on Object {
      return false;
    }
  }

  Future<ExternalMediaState?> currentlyPlaying() async {
    try {
      final res = await _authedRequest(
        'GET',
        '/me/player/currently-playing',
        query: {'additional_types': 'track,episode'},
      );
      if (res.statusCode == 204 || res.statusCode < 200 || res.statusCode >= 300) {
        return null;
      }
      final data = tryDecodeJsonMap(res.body);
      if (data == null) return null;
      final item = data['item'];
      if (item is! Map) return null;
      final title = item['name'] as String? ?? '';
      if (title.isEmpty) return null;
      final isEpisode =
          item['type'] == 'episode' ||
          (item['uri'] is String &&
              (item['uri'] as String).startsWith('spotify:episode:'));
      final artists = isEpisode
          ? (((item['show'] as Map?)?['publisher'] as String?) ??
              ((item['show'] as Map?)?['name'] as String?) ??
              '')
          : ((item['artists'] as List?)
                  ?.whereType<Map>()
                  .map((a) => a['name'] as String? ?? '')
                  .where((s) => s.isNotEmpty)
                  .join(', ') ??
              '');
      final album = isEpisode
          ? (((item['show'] as Map?)?['name'] as String?) ?? '')
          : (((item['album'] as Map?)?['name'] as String?) ?? '');
      final art = isEpisode
          ? (_firstImageUrl(item['images']) ??
              _firstImageUrl((item['show'] as Map?)?['images']))
          : _firstImageUrl((item['album'] as Map?)?['images']);
      final playing = data['is_playing'] == true;
      return ExternalMediaState(
        playerName: 'spotify_connect',
        playerIdentity: 'Spotify Connect',
        provider: StreamingProvider.spotify,
        status: playing ? 'Playing' : 'Paused',
        title: title,
        artist: artists,
        album: album,
        artworkUrl: art,
        trackId: item['uri'] as String?,
      );
    } on Object {
      return null;
    }
  }

  static String spotifyUriToWebUrl(String uri) {
    if (uri.startsWith('https://') || uri.startsWith('http://')) return uri;
    final parts = uri.split(':');
    if (parts.length >= 3 && parts[0] == 'spotify') {
      return 'https://open.spotify.com/${parts[1]}/${parts[2]}';
    }
    return 'https://open.spotify.com/';
  }

  static String? _firstImageUrl(Object? images) {
    if (images is! List || images.isEmpty) return null;
    final first = images.first;
    if (first is Map && first['url'] is String) {
      final url = first['url'] as String;
      return isSafeStreamingUri(url) ? url : null;
    }
    return null;
  }

  static StreamingItem? _parsePlaylist(Object? raw) {
    if (raw is! Map) return null;
    final uri = raw['uri'] as String?;
    final name = raw['name'] as String?;
    if (uri == null || name == null || name.isEmpty) return null;
    final owner = ((raw['owner'] as Map?)?['display_name'] as String?) ?? '';
    return StreamingItem(
      id: uri,
      provider: StreamingProvider.spotify,
      kind: StreamingItemKind.playlist,
      title: name,
      subtitle: owner.isNotEmpty ? owner : 'Spotify Playlist',
      artworkUrl: _firstImageUrl(raw['images']),
      uri: uri,
    );
  }

  static StreamingItem? _parseTrack(Object? raw) {
    if (raw is! Map) return null;
    final uri = raw['uri'] as String?;
    final name = raw['name'] as String?;
    if (uri == null || name == null || name.isEmpty) return null;
    final artists = (raw['artists'] as List?)
            ?.whereType<Map>()
            .map((a) => a['name'] as String? ?? '')
            .where((s) => s.isNotEmpty)
            .join(', ') ??
        '';
    final durMs = (raw['duration_ms'] as num?)?.toInt();
    return StreamingItem(
      id: uri,
      provider: StreamingProvider.spotify,
      kind: StreamingItemKind.track,
      title: name,
      subtitle: artists,
      artworkUrl: _firstImageUrl((raw['album'] as Map?)?['images']),
      uri: uri,
      durationSec: durMs != null ? durMs ~/ 1000 : null,
    );
  }

  static StreamingItem? _parseAlbum(Object? raw) {
    if (raw is! Map) return null;
    final uri = raw['uri'] as String?;
    final name = raw['name'] as String?;
    if (uri == null || name == null || name.isEmpty) return null;
    final artists = (raw['artists'] as List?)
            ?.whereType<Map>()
            .map((a) => a['name'] as String? ?? '')
            .where((s) => s.isNotEmpty)
            .join(', ') ??
        '';
    return StreamingItem(
      id: uri,
      provider: StreamingProvider.spotify,
      kind: StreamingItemKind.album,
      title: name,
      subtitle: artists,
      artworkUrl: _firstImageUrl(raw['images']),
      uri: uri,
    );
  }

  static StreamingItem? _parseShow(Object? raw) {
    if (raw is! Map) return null;
    final uri = raw['uri'] as String?;
    final name = raw['name'] as String?;
    if (uri == null || name == null || name.isEmpty) return null;
    final publisher = raw['publisher'] as String? ?? '';
    return StreamingItem(
      id: uri,
      provider: StreamingProvider.spotify,
      kind: StreamingItemKind.show,
      title: name,
      subtitle: publisher,
      artworkUrl: _firstImageUrl(raw['images']),
      uri: uri,
    );
  }

  static String _fmtMs(int ms) {
    final totalSec = ms ~/ 1000;
    final h = totalSec ~/ 3600;
    final m = (totalSec % 3600) ~/ 60;
    final s = totalSec % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  static StreamingItem? _parseEpisode(
    Object? raw, {
    String? fallbackShowName,
  }) {
    if (raw is! Map) return null;
    final uri = raw['uri'] as String?;
    final name = raw['name'] as String?;
    if (uri == null || name == null || name.isEmpty) return null;
    final showMap = raw['show'];
    final showName = (showMap is Map ? showMap['name'] as String? : null) ??
        fallbackShowName ??
        '';
    final releaseDate = (raw['release_date'] as String?) ?? '';
    final durMs = (raw['duration_ms'] as num?)?.toInt();
    final resumePoint = raw['resume_point'];
    final parts = <String>[
      if (showName.trim().isNotEmpty) showName.trim(),
      if (releaseDate.trim().isNotEmpty) releaseDate.trim(),
    ];
    if (resumePoint is Map) {
      final posMs = (resumePoint['resume_position_ms'] as num?)?.toInt() ?? 0;
      final played = resumePoint['fully_played'] == true;
      if (played) {
        parts.add('Played');
      } else if (posMs >= 5000) {
        parts.add(_fmtMs(posMs));
      }
    }
    return StreamingItem(
      id: uri,
      provider: StreamingProvider.spotify,
      kind: StreamingItemKind.episode,
      title: name,
      subtitle: parts.join(' · '),
      artworkUrl: _firstImageUrl(raw['images']) ??
          (showMap is Map ? _firstImageUrl(showMap['images']) : null),
      uri: uri,
      durationSec: durMs != null && durMs >= 0 ? durMs ~/ 1000 : null,
    );
  }

  static String _randomState() {
    final rng = Random.secure();
    const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
    return List.generate(24, (_) => chars[rng.nextInt(chars.length)]).join();
  }
}
