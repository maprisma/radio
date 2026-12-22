import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:maprisma_core_kit/files.dart';

import 'station.dart';

/// Maximum number of favorited streaming items persisted in `streaming_favorites.json`.
const int maxStreamingFavorites = 2000;

/// Supported music streaming providers and universal media bridge.
enum StreamingProvider {
  spotify('spotify', 'Spotify'),
  appleMusic('apple_music', 'Apple Music'),
  amazonMusic('amazon_music', 'Amazon Music'),
  mpris('mpris', 'Media Player');

  const StreamingProvider(this.wire, this.label);

  final String wire;
  final String label;

  static StreamingProvider? fromWire(Object? raw) {
    if (raw is! String) return null;
    for (final v in values) {
      if (v.wire == raw || v.name == raw) return v;
    }
    return null;
  }
}

/// Kind of item returned by a streaming service or saved by the user.
enum StreamingItemKind {
  track('track'),
  playlist('playlist'),
  album('album'),
  show('show'),
  episode('episode'),
  url('url');

  const StreamingItemKind(this.wire);

  final String wire;

  static StreamingItemKind fromWire(Object? raw) {
    if (raw is! String) return StreamingItemKind.url;
    for (final v in values) {
      if (v.wire == raw || v.name == raw) return v;
    }
    return StreamingItemKind.url;
  }
}

/// Validates that [uri] is a safe streaming URI (`spotify:`, `apple:`, `https://`, `http://`).
bool isSafeStreamingUri(String uri) {
  final trimmed = uri.trim();
  if (trimmed.isEmpty || trimmed.length > 2048) return false;
  if (RegExp("[\\x00-\\x1f\\x7f\\s\"'`\\\\]").hasMatch(trimmed)) return false;
  if (trimmed.startsWith('spotify:') || trimmed.startsWith('apple:')) {
    return trimmed.length > 8;
  }
  final parsed = Uri.tryParse(trimmed);
  if (parsed == null) return false;
  return (parsed.scheme == 'https' || parsed.scheme == 'http') &&
      parsed.host.isNotEmpty;
}

/// A playable music streaming item (track, playlist, album, show, episode, or web link).
class StreamingItem {
  const StreamingItem({
    required this.id,
    required this.provider,
    required this.kind,
    required this.title,
    this.subtitle = '',
    this.artworkUrl,
    required this.uri,
    this.durationSec,
  });

  final String id;
  final StreamingProvider provider;
  final StreamingItemKind kind;
  final String title;
  final String subtitle;
  final String? artworkUrl;
  final String uri;
  final int? durationSec;

  StreamingItem copyWith({
    String? id,
    StreamingProvider? provider,
    StreamingItemKind? kind,
    String? title,
    String? subtitle,
    String? artworkUrl,
    bool clearArtworkUrl = false,
    String? uri,
    int? durationSec,
    bool clearDurationSec = false,
  }) => StreamingItem(
    id: id ?? this.id,
    provider: provider ?? this.provider,
    kind: kind ?? this.kind,
    title: title ?? this.title,
    subtitle: subtitle ?? this.subtitle,
    artworkUrl: clearArtworkUrl ? null : (artworkUrl ?? this.artworkUrl),
    uri: uri ?? this.uri,
    durationSec: clearDurationSec ? null : (durationSec ?? this.durationSec),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'provider': provider.wire,
    'kind': kind.wire,
    'title': title,
    'subtitle': subtitle,
    if (artworkUrl != null && artworkUrl!.isNotEmpty) 'artwork_url': artworkUrl,
    'uri': uri,
    if (durationSec != null) 'duration_sec': durationSec,
  };

  static StreamingItem? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final title = raw['title'];
    final uri = raw['uri'];
    final provider = StreamingProvider.fromWire(raw['provider']);
    if (id is! String || id.trim().isEmpty) return null;
    if (title is! String || title.trim().isEmpty) return null;
    if (uri is! String || !isSafeStreamingUri(uri)) return null;
    if (provider == null) return null;

    final subtitle = raw['subtitle'] is String ? raw['subtitle'] as String : '';
    final art = raw['artwork_url'];
    String? artworkUrl;
    if (art is String && isSafeStreamingUri(art)) {
      artworkUrl = art;
    }
    final dur = raw['duration_sec'];
    final durationSec = dur is num && dur.isFinite && dur >= 0 ? dur.toInt() : null;

    return StreamingItem(
      id: id.trim(),
      provider: provider,
      kind: StreamingItemKind.fromWire(raw['kind']),
      title: title.trim(),
      subtitle: subtitle.trim(),
      artworkUrl: artworkUrl,
      uri: uri.trim(),
      durationSec: durationSec,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is StreamingItem &&
          id == other.id &&
          provider == other.provider &&
          kind == other.kind &&
          title == other.title &&
          subtitle == other.subtitle &&
          artworkUrl == other.artworkUrl &&
          uri == other.uri &&
          durationSec == other.durationSec;

  @override
  int get hashCode =>
      Object.hash(id, provider, kind, title, subtitle, artworkUrl, uri, durationSec);
}

/// Persistent store for user-favorited [StreamingItem]s in `streaming_favorites.json`.
class StreamingFavoritesStore {
  StreamingFavoritesStore(this.filePath);

  final String filePath;
  final List<StreamingItem> _items = [];

  List<StreamingItem> get items => List.unmodifiable(_items);
  int get length => _items.length;
  bool get isEmpty => _items.isEmpty;

  bool contains(String id) => _items.any((e) => e.id == id);

  StreamingItem? byId(String id) {
    for (final item in _items) {
      if (item.id == id) return item;
    }
    return null;
  }

  List<StreamingItem> byProvider(StreamingProvider provider) => [
    for (final item in _items)
      if (item.provider == provider) item,
  ];

  static const int maxFileBytes = 4 * 1024 * 1024;
  String? lastError;

  /// Loads favorites from disk. Safe on missing or corrupt files.
  List<StreamingItem> load() {
    _items.clear();
    try {
      final raw = readRegularNoFollow(filePath, maxBytes: maxFileBytes);
      if (raw.trim().isEmpty) return items;
      final decoded = jsonDecode(raw);
      final list = decoded is Map ? decoded['items'] : decoded;
      if (list is List) {
        final seen = <String>{};
        for (final entry in list) {
          if (_items.length >= maxStreamingFavorites) break;
          final item = StreamingItem.fromJson(entry);
          if (item != null && seen.add(item.id)) {
            _items.add(item);
          }
        }
      }
    } on Object {
      // Keep empty list on unreadable or corrupt file.
    }
    return items;
  }

  /// Atomically persists favorites to disk with 0600 permissions.
  /// Returns false (and sets [lastError]) on size-cap overflow or write failure.
  bool save() {
    try {
      final parent = File(filePath).parent.path;
      makePrivateFolder(parent);
      final payload = jsonEncode({
        'version': 1,
        'items': [for (final item in _items) item.toJson()],
      });
      if (utf8.encode(payload).length > maxFileBytes) {
        lastError = 'Streaming favorites exceed 4 MiB limit';
        return false;
      }
      withFileLock('$filePath.lock', () {
        atomicPrivateWrite(filePath, payload);
      });
      lastError = null;
      return true;
    } on Object catch (e) {
      lastError = '$e';
      return false;
    }
  }

  /// Adds [item] if not already present. Rolls back and returns false if save fails.
  bool add(StreamingItem item) {
    if (contains(item.id) || _items.length >= maxStreamingFavorites) {
      return false;
    }
    _items.add(item);
    if (!save()) {
      _items.removeLast();
      return false;
    }
    return true;
  }

  /// Removes item with [id]. Rolls back and returns false if save fails.
  bool remove(String id) {
    final idx = _items.indexWhere((e) => e.id == id);
    if (idx < 0) return false;
    final removed = _items.removeAt(idx);
    if (!save()) {
      _items.insert(idx, removed);
      return false;
    }
    return true;
  }

  /// Toggles [item] in favorites. Returns true if now favorited, false if removed or rejected.
  bool toggle(StreamingItem item) {
    if (contains(item.id)) {
      return !remove(item.id);
    }
    return add(item);
  }

  bool clear() {
    if (_items.isEmpty) return true;
    final prev = List<StreamingItem>.from(_items);
    _items.clear();
    if (!save()) {
      _items.addAll(prev);
      return false;
    }
    return true;
  }
}

/// OAuth / MusicKit credentials persisted in `streaming_auth.json` (0600, never logged).
class StreamingAuthData {
  const StreamingAuthData({
    this.spotifyClientId = '',
    this.spotifyAccessToken = '',
    this.spotifyRefreshToken = '',
    this.spotifyExpiresAt = 0,
    this.appleDeveloperToken = '',
    this.appleUserToken = '',
  });

  final String spotifyClientId;
  final String spotifyAccessToken;
  final String spotifyRefreshToken;
  final int spotifyExpiresAt;
  final String appleDeveloperToken;
  final String appleUserToken;

  bool get isSpotifyConnected => spotifyAccessToken.isNotEmpty;

  bool get isSpotifyExpired =>
      spotifyExpiresAt > 0 &&
      DateTime.now().millisecondsSinceEpoch ~/ 1000 >= spotifyExpiresAt - 60;

  bool get isAppleMusicConnected =>
      appleDeveloperToken.isNotEmpty && appleUserToken.isNotEmpty;

  StreamingAuthData copyWith({
    String? spotifyClientId,
    String? spotifyAccessToken,
    String? spotifyRefreshToken,
    int? spotifyExpiresAt,
    String? appleDeveloperToken,
    String? appleUserToken,
  }) => StreamingAuthData(
    spotifyClientId: spotifyClientId ?? this.spotifyClientId,
    spotifyAccessToken: spotifyAccessToken ?? this.spotifyAccessToken,
    spotifyRefreshToken: spotifyRefreshToken ?? this.spotifyRefreshToken,
    spotifyExpiresAt: spotifyExpiresAt ?? this.spotifyExpiresAt,
    appleDeveloperToken: appleDeveloperToken ?? this.appleDeveloperToken,
    appleUserToken: appleUserToken ?? this.appleUserToken,
  );

  Map<String, dynamic> toJson() => {
    'spotify_client_id': spotifyClientId,
    'spotify_access_token': spotifyAccessToken,
    'spotify_refresh_token': spotifyRefreshToken,
    'spotify_expires_at': spotifyExpiresAt,
    'apple_developer_token': appleDeveloperToken,
    'apple_user_token': appleUserToken,
  };

  static StreamingAuthData fromJson(Object? raw) {
    if (raw is! Map) return const StreamingAuthData();
    final exp = raw['spotify_expires_at'];
    return StreamingAuthData(
      spotifyClientId: raw['spotify_client_id'] is String
          ? (raw['spotify_client_id'] as String).trim()
          : '',
      spotifyAccessToken: raw['spotify_access_token'] is String
          ? (raw['spotify_access_token'] as String).trim()
          : '',
      spotifyRefreshToken: raw['spotify_refresh_token'] is String
          ? (raw['spotify_refresh_token'] as String).trim()
          : '',
      spotifyExpiresAt: exp is num && exp.isFinite ? exp.toInt() : 0,
      appleDeveloperToken: raw['apple_developer_token'] is String
          ? (raw['apple_developer_token'] as String).trim()
          : '',
      appleUserToken: raw['apple_user_token'] is String
          ? (raw['apple_user_token'] as String).trim()
          : '',
    );
  }

  /// Never expose secret tokens in logs or string conversions.
  @override
  String toString() =>
      'StreamingAuthData(spotifyConnected=$isSpotifyConnected, appleConnected=$isAppleMusicConnected)';
}

/// Persistent store for OAuth / MusicKit credentials in `streaming_auth.json` (0600 on Linux).
class StreamingAuthStore {
  StreamingAuthStore(this.filePath);

  final String filePath;

  StreamingAuthData load() {
    try {
      final raw = readRegularNoFollow(filePath, maxBytes: 256 * 1024);
      if (raw.trim().isEmpty) return const StreamingAuthData();
      return StreamingAuthData.fromJson(jsonDecode(raw));
    } on Object {
      return const StreamingAuthData();
    }
  }

  String? lastError;

  bool save(StreamingAuthData data) {
    try {
      final parent = File(filePath).parent.path;
      makePrivateFolder(parent);
      withFileLock('$filePath.lock', () {
        atomicPrivateWrite(filePath, jsonEncode(data.toJson()));
      });
      lastError = null;
      return true;
    } on Object catch (e) {
      lastError = '$e';
      return false;
    }
  }

  /// Atomically loads, transforms, and saves credentials under the file lock.
  /// Returns `(updated, saved)`.
  (StreamingAuthData, bool) update(
    StreamingAuthData Function(StreamingAuthData current) mutate,
  ) {
    try {
      final parent = File(filePath).parent.path;
      makePrivateFolder(parent);
      late StreamingAuthData next;
      withFileLock('$filePath.lock', () {
        final current = _loadUnlocked();
        next = mutate(current);
        atomicPrivateWrite(filePath, jsonEncode(next.toJson()));
      });
      lastError = null;
      return (next, true);
    } on Object catch (e) {
      lastError = '$e';
      return (load(), false);
    }
  }

  StreamingAuthData _loadUnlocked() {
    try {
      final raw = readRegularNoFollow(filePath, maxBytes: 256 * 1024);
      if (raw.trim().isEmpty) return const StreamingAuthData();
      return StreamingAuthData.fromJson(jsonDecode(raw));
    } on Object {
      return const StreamingAuthData();
    }
  }

  StreamingAuthData clearSpotify() {
    final (next, _) = update(
      (c) => c.copyWith(
        spotifyAccessToken: '',
        spotifyRefreshToken: '',
        spotifyExpiresAt: 0,
      ),
    );
    return next;
  }

  StreamingAuthData clearAppleMusic() {
    final (next, _) = update(
      (c) => c.copyWith(
        appleDeveloperToken: '',
        appleUserToken: '',
      ),
    );
    return next;
  }

  bool clearAll() {
    return save(const StreamingAuthData());
  }
}

/// RFC 7636 PKCE verifier & S256 challenge pair for OAuth 2.0 public clients.
class PkcePair {
  const PkcePair({required this.codeVerifier, required this.codeChallenge});

  final String codeVerifier;
  final String codeChallenge;

  static const _charset =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~';

  /// Generates a cryptographically random [codeVerifier] (64 chars) and its S256 [codeChallenge].
  factory PkcePair.generate({int length = 64, Random? random}) {
    final rng = random ?? Random.secure();
    final clamped = length.clamp(43, 128);
    final buf = StringBuffer();
    for (var i = 0; i < clamped; i++) {
      buf.write(_charset[rng.nextInt(_charset.length)]);
    }
    final verifier = buf.toString();
    return PkcePair(
      codeVerifier: verifier,
      codeChallenge: codeChallengeS256(verifier),
    );
  }

  /// Computes `BASE64URL-ENCODE(SHA256(ASCII(verifier)))` without padding.
  static String codeChallengeS256(String verifier) {
    final digest = sha256.convert(ascii.encode(verifier));
    return base64UrlEncode(digest.bytes).replaceAll('=', '');
  }
}

/// Creates a backwards-compatible synthetic [RadioStation] representing a scheduled
/// [StreamingItem] so `ScheduleEntry` retains a valid `station` field.
RadioStation streamingPlaceholderStation(StreamingItem item) {
  final fallbackUrl = switch (item.provider) {
    StreamingProvider.spotify => 'https://open.spotify.com/',
    StreamingProvider.appleMusic => 'https://music.apple.com/',
    StreamingProvider.amazonMusic => 'https://music.amazon.com/',
    StreamingProvider.mpris => 'https://maprisma.com/',
  };
  final url = item.uri.startsWith('http://') || item.uri.startsWith('https://')
      ? item.uri
      : fallbackUrl;
  return RadioStation(
    uuid: 'streaming:${item.id}',
    name: item.title,
    streamUrl: url,
    country: item.provider.label,
    countryCode: '',
    tags: [item.provider.wire, item.kind.wire],
  );
}
