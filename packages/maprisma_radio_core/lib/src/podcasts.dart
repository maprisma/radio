import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:maprisma_core_kit/files.dart';

import 'safe_xml.dart';
import 'station.dart';
import 'topic_search.dart';

const int maxPodcastSubscriptions = 200;
const int maxPodcastProgressEntries = 500;
const int maxPodcastStoreBytes = 512 * 1024;
const int maxPodcastFeedBytes = 2 * 1024 * 1024;
const int maxPodcastFeedEpisodes = 100;
const int maxPodcastFeedCacheEntries = 30;
const Duration podcastFeedCacheTtl = Duration(minutes: 10);

String _shortHash(String input) =>
    sha256.convert(utf8.encode(input)).toString().substring(0, 16);

double _finiteDouble(Object? raw, {double fallback = 0.0}) {
  if (raw is bool || raw is! num) return fallback;
  final d = raw.toDouble();
  return d.isFinite ? d : fallback;
}

double? _nullableFiniteDouble(Object? raw) {
  if (raw is bool || raw is! num) return null;
  final d = raw.toDouble();
  return d.isFinite ? d : null;
}

int _safeInt(Object? raw, {int fallback = 0, int min = 0}) {
  if (raw is bool || raw is! num) return fallback;
  final d = raw.toDouble();
  if (!d.isFinite) return fallback;
  final i = d.toInt();
  return i < min ? min : i;
}

String _capText(String? value, int maxLen) {
  if (value == null) return '';
  final collapsed = value
      .replaceAll(RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (collapsed.length <= maxLen) return collapsed;
  return collapsed.substring(0, maxLen).trimRight();
}

String _stripHtml(String raw) {
  final bounded = raw.length > 16384 ? raw.substring(0, 16384) : raw;
  final buf = StringBuffer();
  var inTag = false;
  for (var i = 0; i < bounded.length; i++) {
    final code = bounded.codeUnitAt(i);
    if (code == 0x3C /* < */) {
      inTag = true;
      buf.write(' ');
    } else if (code == 0x3E /* > */) {
      if (inTag) {
        inTag = false;
      } else {
        buf.writeCharCode(code);
      }
    } else if (!inTag) {
      buf.writeCharCode(code);
    }
  }
  final s = buf
      .toString()
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&apos;', "'");
  return _capText(s, 600);
}

String? _validHttpsUrl(String? raw) {
  if (raw == null) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed.length > 1024) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.scheme.toLowerCase() != 'https') return null;
  if (!isSafeStreamUrl(trimmed)) return null;
  return trimmed;
}

String? _validMediaUrl(String? raw) {
  if (raw == null) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed.length > 1024) return null;
  if (!isSafeStreamUrl(trimmed)) return null;
  return trimmed;
}

String? _canonicalYouTubeWatchUrl(String contributionId, String webUrl) {
  final id = contributionId.trim();
  if (id.startsWith('yt_') && id.length == 14) {
    final vid = id.substring(3);
    if (RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(vid)) {
      return 'https://www.youtube.com/watch?v=$vid';
    }
  }
  final uri = Uri.tryParse(webUrl.trim());
  final v = uri?.queryParameters['v']?.trim() ?? '';
  if (RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(v)) {
    return 'https://www.youtube.com/watch?v=$v';
  }
  return null;
}

/// Shared progress key across iTunes episode search and RSS feed playback.
/// Prefers the normalized audio enclosure URL so both sources share one bookmark.
String podcastProgressKey(AudioContribution contribution) {
  if (contribution.providerId == 'youtube_audio') {
    final id = contribution.id.trim();
    if (id.startsWith('yt_') && id.length == 14) {
      return 'yt:${id.substring(3)}';
    }
    final webUri = Uri.tryParse(contribution.webUrl.trim());
    final v = webUri?.queryParameters['v']?.trim() ?? '';
    if (v.length == 11) return 'yt:$v';
  }
  final audio = contribution.audioUrl.trim();
  if (audio.isNotEmpty) {
    return 'url-${_shortHash(audio)}';
  }
  return contribution.id;
}

/// A podcast show (from directory search or subscribed RSS feed).
class PodcastShow {
  const PodcastShow({
    required this.id,
    required this.title,
    required this.feedUrl,
    this.author = '',
    this.description = '',
    this.coverUrl,
    this.websiteUrl,
    this.language = '',
    this.genres = const [],
    this.episodeCount = 0,
    this.countryCode = '',
    this.locationLabel = '',
    this.lat,
    this.lon,
  });

  final String id;
  final String title;
  final String feedUrl;
  final String author;
  final String description;
  final String? coverUrl;
  final String? websiteUrl;
  final String language;
  final List<String> genres;
  final int episodeCount;
  final String countryCode;
  final String locationLabel;
  final double? lat;
  final double? lon;

  static String idForFeed(String feedUrl) => 'show-${_shortHash(feedUrl.trim())}';

  static double? _validLat(double? v) =>
      (v != null && v.isFinite && v >= -90 && v <= 90) ? v : null;
  static double? _validLon(double? v) =>
      (v != null && v.isFinite && v >= -180 && v <= 180) ? v : null;

  static String _validCountry(String? raw) {
    final s = (raw ?? '').trim().toUpperCase();
    return RegExp(r'^[A-Z]{2}$').hasMatch(s) ? s : '';
  }

  PodcastShow bounded() {
    final vLat = _validLat(lat);
    final vLon = _validLon(lon);
    return PodcastShow(
      id: idForFeed(feedUrl),
      title: _capText(title, 200),
      feedUrl: feedUrl.trim(),
      author: _capText(author, 150),
      description: _capText(description, 400),
      coverUrl: _validMediaUrl(coverUrl),
      websiteUrl: _validMediaUrl(websiteUrl),
      language: _capText(language, 16).toLowerCase(),
      genres: [
        for (final g in genres.take(6))
          if (_capText(g, 40).isNotEmpty) _capText(g, 40),
      ],
      episodeCount: episodeCount < 0 ? 0 : episodeCount,
      countryCode: _validCountry(countryCode),
      locationLabel: _capText(locationLabel, 80),
      lat: (vLat != null && vLon != null) ? vLat : null,
      lon: (vLat != null && vLon != null) ? vLon : null,
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'feedUrl': feedUrl,
    if (author.isNotEmpty) 'author': author,
    if (description.isNotEmpty) 'description': description,
    if (coverUrl != null) 'coverUrl': coverUrl,
    if (websiteUrl != null) 'websiteUrl': websiteUrl,
    if (language.isNotEmpty) 'language': language,
    if (genres.isNotEmpty) 'genres': genres,
    if (episodeCount > 0) 'episodeCount': episodeCount,
    if (countryCode.isNotEmpty) 'countryCode': countryCode,
    if (locationLabel.isNotEmpty) 'locationLabel': locationLabel,
    if (lat != null && lon != null) 'lat': lat,
    if (lat != null && lon != null) 'lon': lon,
  };

  static PodcastShow? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final feedUrl = _validHttpsUrl(raw['feedUrl']?.toString());
    final title = _capText(raw['title']?.toString(), 200);
    if (feedUrl == null || title.isEmpty) return null;
    final genresRaw = raw['genres'];
    final genres = <String>[
      if (genresRaw is List)
        for (final g in genresRaw.take(6))
          if (_capText(g?.toString(), 40).isNotEmpty)
            _capText(g?.toString(), 40),
    ];
    final lat = _validLat(_nullableFiniteDouble(raw['lat']));
    final lon = _validLon(_nullableFiniteDouble(raw['lon']));
    return PodcastShow(
      id: idForFeed(feedUrl),
      title: title,
      feedUrl: feedUrl,
      author: _capText(raw['author']?.toString(), 150),
      description: _capText(raw['description']?.toString(), 400),
      coverUrl: _validMediaUrl(raw['coverUrl']?.toString()),
      websiteUrl: _validMediaUrl(raw['websiteUrl']?.toString()),
      language: _capText(raw['language']?.toString(), 16).toLowerCase(),
      genres: genres,
      episodeCount: _safeInt(raw['episodeCount']),
      countryCode: _validCountry(raw['countryCode']?.toString()),
      locationLabel: _capText(raw['locationLabel']?.toString(), 80),
      lat: (lat != null && lon != null) ? lat : null,
      lon: (lat != null && lon != null) ? lon : null,
    );
  }
}

/// Saved playback position and completion flag for one podcast episode.
class PodcastProgress {
  const PodcastProgress({
    required this.key,
    required this.positionSec,
    this.durationSec = 0,
    this.completed = false,
    required this.updatedAtIso,
    this.contributionId = '',
    this.title = '',
    this.broadcaster = '',
    this.showTitle = '',
    this.audioUrl = '',
    this.coverUrl = '',
    this.webUrl = '',
    this.providerId = '',
  });

  final String key;
  final double positionSec;
  final double durationSec;
  final bool completed;
  final String updatedAtIso;
  final String contributionId;
  final String title;
  final String broadcaster;
  final String showTitle;
  final String audioUrl;
  final String coverUrl;
  final String webUrl;
  final String providerId;

  double get fraction {
    if (completed) return 1.0;
    if (durationSec <= 0) return 0.0;
    return (positionSec / durationSec).clamp(0.0, 1.0);
  }

  bool get canResume =>
      !completed &&
      positionSec >= 5.0 &&
      (durationSec <= 0 || positionSec < durationSec);

  /// Reconstructs a playable [AudioContribution] if enough metadata was stored.
  AudioContribution? toContribution() {
    final id = contributionId.isNotEmpty ? contributionId : key;
    if (title.isEmpty) return null;
    if (providerId == 'youtube_audio') {
      final watchUrl = _canonicalYouTubeWatchUrl(id, webUrl);
      if (watchUrl == null) return null;
      return AudioContribution(
        id: id,
        title: title,
        broadcaster: broadcaster,
        showTitle: showTitle,
        durationSec: durationSec > 0 ? durationSec.round() : 0,
        audioUrl: '',
        coverUrl: _validMediaUrl(coverUrl) ?? '',
        webUrl: watchUrl,
        providerId: 'youtube_audio',
      );
    }
    final safeAudio = _validMediaUrl(audioUrl);
    if (safeAudio == null) return null;
    return AudioContribution(
      id: id,
      title: title,
      broadcaster: broadcaster,
      showTitle: showTitle,
      durationSec: durationSec > 0 ? durationSec.round() : 0,
      audioUrl: safeAudio,
      coverUrl: _validMediaUrl(coverUrl) ?? '',
      webUrl: _validHttpsUrl(webUrl) ?? '',
      providerId: providerId.isNotEmpty ? providerId : 'podcast_rss',
    );
  }

  Map<String, Object?> toJson() {
    final safePos = positionSec.isFinite && positionSec >= 0 ? positionSec : 0.0;
    final safeDur = durationSec.isFinite && durationSec > 0 ? durationSec : 0.0;
    return {
      'key': key,
      'positionSec': double.parse(safePos.toStringAsFixed(1)),
      if (safeDur > 0)
        'durationSec': double.parse(safeDur.toStringAsFixed(1)),
      if (completed) 'completed': true,
      'updatedAtIso': updatedAtIso,
      if (contributionId.isNotEmpty) 'contributionId': contributionId,
      if (title.isNotEmpty) 'title': title,
      if (broadcaster.isNotEmpty) 'broadcaster': broadcaster,
      if (showTitle.isNotEmpty) 'showTitle': showTitle,
      if (audioUrl.isNotEmpty) 'audioUrl': audioUrl,
      if (coverUrl.isNotEmpty) 'coverUrl': coverUrl,
      if (webUrl.isNotEmpty) 'webUrl': webUrl,
      if (providerId.isNotEmpty) 'providerId': providerId,
    };
  }

  static PodcastProgress? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final key = _capText(raw['key']?.toString(), 120);
    if (key.isEmpty) return null;
    final pos = _finiteDouble(raw['positionSec']);
    final dur = _finiteDouble(raw['durationSec']);
    final updated = _capText(raw['updatedAtIso']?.toString(), 40);
    return PodcastProgress(
      key: key,
      positionSec: pos < 0 ? 0.0 : pos,
      durationSec: dur < 0 ? 0.0 : dur,
      completed: raw['completed'] == true,
      updatedAtIso: updated,
      contributionId: _capText(raw['contributionId']?.toString(), 160),
      title: _capText(raw['title']?.toString(), 140),
      broadcaster: _capText(raw['broadcaster']?.toString(), 80),
      showTitle: _capText(raw['showTitle']?.toString(), 100),
      audioUrl: _validMediaUrl(raw['audioUrl']?.toString()) ?? '',
      coverUrl: _validMediaUrl(raw['coverUrl']?.toString()) ?? '',
      webUrl: _validHttpsUrl(raw['webUrl']?.toString()) ?? '',
      providerId: _capText(raw['providerId']?.toString(), 40),
    );
  }
}

/// Kind of planned or preview podcast item discovered in an RSS feed.
enum PlannedPodcastKind {
  live('live'),
  pending('pending'),
  scheduled('scheduled'),
  trailer('trailer');

  const PlannedPodcastKind(this.id);
  final String id;
}

/// A live, upcoming, scheduled, or trailer podcast item parsed from RSS
/// (`<podcast:liveItem>`, future `<pubDate>`, or `<itunes:episodeType>trailer`).
///
/// Kept separate from playable [AudioContribution] episodes so unreleased or
/// browser-only items never enter normal playback queues or resume history.
class PlannedPodcastItem {
  const PlannedPodcastItem({
    required this.id,
    required this.kind,
    required this.title,
    required this.showTitle,
    required this.feedUrl,
    this.summary = '',
    this.scheduledAt = '',
    this.endAt = '',
    this.audioUrl = '',
    this.webUrl = '',
    this.coverUrl = '',
    this.language = '',
    this.durationSec = 0,
  });

  final String id;
  final PlannedPodcastKind kind;
  final String title;
  final String showTitle;
  final String feedUrl;
  final String summary;
  final String scheduledAt;
  final String endAt;
  final String audioUrl;
  final String webUrl;
  final String coverUrl;
  final String language;
  final int durationSec;

  DateTime? get scheduledDate =>
      scheduledAt.isEmpty ? null : DateTime.tryParse(scheduledAt);

  DateTime? get endDate => endAt.isEmpty ? null : DateTime.tryParse(endAt);

  bool get hasPlayableAudio =>
      (kind == PlannedPodcastKind.live || kind == PlannedPodcastKind.trailer) &&
      isSafeStreamUrl(audioUrl);

  /// Converts to a playable [AudioContribution] only when [hasPlayableAudio] is true.
  AudioContribution? toContribution() {
    if (!hasPlayableAudio) return null;
    return AudioContribution(
      id: id,
      title: title,
      broadcaster: showTitle,
      showTitle: showTitle,
      summary: summary,
      publishedAt: scheduledAt,
      durationSec: durationSec,
      language: language,
      audioUrl: audioUrl,
      coverUrl: coverUrl,
      webUrl: webUrl,
      providerId: 'podcast_rss',
    );
  }
}

/// Loaded podcast feed (metadata + parsed episodes).
class PodcastFeedResult {
  const PodcastFeedResult({
    required this.show,
    required this.episodes,
    this.plannedItems = const [],
    this.fromCache = false,
  });

  final PodcastShow show;
  final List<AudioContribution> episodes;
  final List<PlannedPodcastItem> plannedItems;
  final bool fromCache;
}

/// Parsed reference to an Apple Podcasts show/episode URL.
class ApplePodcastRef {
  const ApplePodcastRef({
    required this.podcastId,
    this.countryCode,
    this.episodeId,
    required this.canonicalUrl,
  });

  final String podcastId;
  final String? countryCode;
  final String? episodeId;
  final String canonicalUrl;
}

/// Result of resolving an Apple Podcasts URL via Apple's public iTunes Lookup API.
class ApplePodcastResolution {
  const ApplePodcastResolution({
    this.show,
    this.episodeId,
    this.webFallbackUrl,
    this.error,
  });

  final PodcastShow? show;
  final String? episodeId;
  final String? webFallbackUrl;
  final String? error;
}

final RegExp _applePodcastIdRe = RegExp(r'/id(\d{4,15})(?:[/?#]|$)');
final RegExp _applePodcastCountryRe = RegExp(r'^/([a-zA-Z]{2})/podcast/');
final RegExp _appleEpisodeIdRe = RegExp(r'^\d{4,18}$');

/// Parses an HTTPS `podcasts.apple.com` (or `itunes.apple.com/.../podcast/...`) URL.
/// Returns null if the URL is not a valid Apple Podcasts link.
ApplePodcastRef? parseApplePodcastUrl(String rawUrl) {
  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty || trimmed.length > 1024) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      uri.scheme.toLowerCase() != 'https' ||
      uri.userInfo.isNotEmpty) {
    return null;
  }
  final host = uri.host.toLowerCase();
  final path = uri.path;
  final isPodcastsHost = host == 'podcasts.apple.com';
  final isItunesPodcast =
      host == 'itunes.apple.com' && path.toLowerCase().contains('/podcast/');
  if (!isPodcastsHost && !isItunesPodcast) return null;
  if (!isSafeStreamUrl(trimmed)) return null;

  final idMatch = _applePodcastIdRe.firstMatch(path);
  if (idMatch == null) return null;
  final podcastId = idMatch.group(1)!;
  final countryMatch = _applePodcastCountryRe.firstMatch(path);
  final countryCode = countryMatch?.group(1)?.toLowerCase();
  final rawEp = uri.queryParameters['i']?.trim() ?? '';
  final episodeId = _appleEpisodeIdRe.hasMatch(rawEp) ? rawEp : null;

  final canonicalPath = countryCode != null
      ? '/$countryCode/podcast/id$podcastId'
      : '/podcast/id$podcastId';
  final canonicalUri = Uri.https(
    'podcasts.apple.com',
    canonicalPath,
    episodeId != null ? {'i': episodeId} : null,
  );
  return ApplePodcastRef(
    podcastId: podcastId,
    countryCode: countryCode,
    episodeId: episodeId,
    canonicalUrl: canonicalUri.toString(),
  );
}

class _CachedFeed {
  const _CachedFeed(this.result, this.storedAt);
  final PodcastFeedResult result;
  final DateTime storedAt;
}

class _CachedAppleLookup {
  const _CachedAppleLookup(this.resolution, this.storedAt);
  final ApplePodcastResolution resolution;
  final DateTime storedAt;
}

/// Podcast directory search (iTunes Search API, free, no API key) and safe RSS
/// feed loader backed by [TopicHttpClient] and [parseSafeXml].
class PodcastClient {
  PodcastClient({TopicHttpClient? http, DateTime Function()? clock})
    : _http = http ?? const DefaultTopicHttpClient(),
      _episodesProvider = ItunesPodcastProvider(
        http: http ?? const DefaultTopicHttpClient(),
      ),
      _clock = clock ?? DateTime.now;

  final TopicHttpClient _http;
  final ItunesPodcastProvider _episodesProvider;
  final DateTime Function() _clock;
  final Map<String, _CachedFeed> _feedCache = <String, _CachedFeed>{};
  final Map<String, _CachedAppleLookup> _appleLookupCache =
      <String, _CachedAppleLookup>{};

  /// Resolves an Apple Podcasts URL to a subscribable RSS [PodcastShow] using
  /// the public iTunes Lookup API (no API key or Apple Music token needed).
  Future<ApplePodcastResolution> resolveApplePodcastUrl(String rawUrl) async {
    final ref = parseApplePodcastUrl(rawUrl);
    if (ref == null) {
      return const ApplePodcastResolution(
        error: 'Not a valid https://podcasts.apple.com/ link.',
      );
    }
    final cacheKey = '${ref.countryCode ?? ''}:${ref.podcastId}';
    final now = _clock();
    final cached = _appleLookupCache[cacheKey];
    if (cached != null && now.difference(cached.storedAt) < podcastFeedCacheTtl) {
      return ApplePodcastResolution(
        show: cached.resolution.show,
        episodeId: ref.episodeId,
        webFallbackUrl: cached.resolution.webFallbackUrl,
        error: cached.resolution.error,
      );
    }

    final query = <String, String>{
      'id': ref.podcastId,
      'entity': 'podcast',
      if (ref.countryCode != null) 'country': ref.countryCode!.toUpperCase(),
    };
    final uri = Uri.https('itunes.apple.com', '/lookup', query);
    final res = await _http.get(
      uri,
      headers: const {HttpHeaders.acceptHeader: 'application/json'},
      timeout: const Duration(seconds: 10),
      maxBytes: maxTopicResponseBytes,
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw TopicSearchException(
        TopicErrorKind.network,
        'Apple Podcasts lookup HTTP ${res.statusCode}',
        statusCode: res.statusCode,
      );
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(res.body);
    } on FormatException catch (e) {
      throw TopicSearchException(
        TopicErrorKind.parse,
        'Invalid Apple Podcasts lookup JSON: ${e.message}',
      );
    }
    final results = decoded is Map ? decoded['results'] : null;
    if (results is! List || results.isEmpty) {
      return ApplePodcastResolution(
        episodeId: ref.episodeId,
        webFallbackUrl: ref.canonicalUrl,
        error: 'Podcast not found on Apple Podcasts.',
      );
    }

    Map? match;
    for (final raw in results) {
      if (raw is! Map) continue;
      final kind = raw['kind']?.toString().toLowerCase() ?? '';
      final wrapper = raw['wrapperType']?.toString().toLowerCase() ?? '';
      if (kind == 'podcast' || wrapper == 'track') {
        match = raw;
        break;
      }
    }
    if (match == null) {
      return ApplePodcastResolution(
        episodeId: ref.episodeId,
        webFallbackUrl: ref.canonicalUrl,
        error: 'Podcast not found on Apple Podcasts.',
      );
    }

    final feedUrl = _validHttpsUrl(match['feedUrl']?.toString());
    if (feedUrl == null) {
      final fallback = ApplePodcastResolution(
        episodeId: ref.episodeId,
        webFallbackUrl:
            _validHttpsUrl(match['collectionViewUrl']?.toString()) ??
            ref.canonicalUrl,
        error: 'This Apple Podcast does not publish a public RSS feed.',
      );
      _cacheAppleLookup(cacheKey, fallback, now);
      return fallback;
    }

    final title = _capText(
      (match['collectionName'] ?? match['trackName'])?.toString(),
      200,
    );
    final genresRaw = match['genres'];
    final genres = <String>[
      if (genresRaw is List)
        for (final g in genresRaw.take(6))
          if (_capText(g?.toString(), 40).isNotEmpty &&
              g?.toString().toLowerCase() != 'podcasts')
            _capText(g?.toString(), 40),
    ];
    final show = PodcastShow(
      id: 'apple_${ref.podcastId}',
      title: title.isNotEmpty ? title : 'Apple Podcast ${ref.podcastId}',
      feedUrl: feedUrl,
      author: _capText(match['artistName']?.toString(), 150),
      coverUrl: _validMediaUrl(
        (match['artworkUrl600'] ?? match['artworkUrl100'])?.toString(),
      ),
      websiteUrl:
          _validHttpsUrl(match['collectionViewUrl']?.toString()) ??
          ref.canonicalUrl,
      genres: genres,
      episodeCount: _safeInt(match['trackCount']),
      countryCode: (ref.countryCode ?? '').toUpperCase(),
    ).bounded();
    final resolved = ApplePodcastResolution(
      show: show,
      episodeId: ref.episodeId,
      webFallbackUrl: show.websiteUrl,
    );
    _cacheAppleLookup(cacheKey, resolved, now);
    return resolved;
  }

  void _cacheAppleLookup(
    String key,
    ApplePodcastResolution resolution,
    DateTime now,
  ) {
    if (_appleLookupCache.length >= maxPodcastFeedCacheEntries) {
      final oldestKey = _appleLookupCache.keys.first;
      _appleLookupCache.remove(oldestKey);
    }
    _appleLookupCache[key] = _CachedAppleLookup(resolution, now);
  }

  /// Search podcast shows via the free iTunes Search API (same storefront
  /// mapping as [ItunesPodcastProvider]).
  Future<List<PodcastShow>> searchShows(
    String query, {
    String language = '',
    int limit = 20,
  }) async {
    final q = query.trim();
    if (q.isEmpty) return const [];

    final country = ItunesPodcastProvider.countryForLanguage(language);
    final uri = Uri.https('itunes.apple.com', '/search', {
      'media': 'podcast',
      'entity': 'podcast',
      'term': q,
      'country': country,
      'limit': '${limit.clamp(1, 30)}',
    });

    final res = await _http.get(
      uri,
      headers: const {HttpHeaders.acceptHeader: 'application/json'},
      timeout: const Duration(seconds: 10),
      maxBytes: maxTopicResponseBytes,
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw TopicSearchException(
        TopicErrorKind.network,
        'Podcast directory HTTP ${res.statusCode}',
        statusCode: res.statusCode,
      );
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(res.body);
    } on FormatException catch (e) {
      throw TopicSearchException(
        TopicErrorKind.parse,
        'Invalid podcast directory JSON: ${e.message}',
      );
    }
    if (decoded is! Map) return const [];
    final results = decoded['results'];
    if (results is! List) return const [];

    final seen = <String>{};
    final shows = <PodcastShow>[];
    for (final raw in results) {
      if (raw is! Map) continue;
      final feedUrl = _validHttpsUrl(raw['feedUrl']?.toString());
      if (feedUrl == null || !seen.add(feedUrl)) continue;
      final title = _capText(
        (raw['collectionName'] ?? raw['trackName'])?.toString(),
        200,
      );
      if (title.isEmpty) continue;
      final genresRaw = raw['genres'];
      final genres = <String>[
        if (genresRaw is List)
          for (final g in genresRaw.take(6))
            if (_capText(g?.toString(), 40).isNotEmpty &&
                g?.toString().toLowerCase() != 'podcasts')
              _capText(g?.toString(), 40),
      ];
      shows.add(
        PodcastShow(
          id: PodcastShow.idForFeed(feedUrl),
          title: title,
          feedUrl: feedUrl,
          author: _capText(raw['artistName']?.toString(), 150),
          coverUrl: _validMediaUrl(
            (raw['artworkUrl600'] ?? raw['artworkUrl100'])?.toString(),
          ),
          websiteUrl: _validMediaUrl(raw['collectionViewUrl']?.toString()),
          language: language.trim().toLowerCase(),
          genres: genres,
          episodeCount: _safeInt(raw['trackCount']),
        ).bounded(),
      );
    }
    return shows;
  }

  /// Search podcast episodes by topic/keyword via [ItunesPodcastProvider].
  Future<List<AudioContribution>> searchEpisodes(
    String query, {
    String language = '',
    int limit = 25,
  }) {
    final q = query.trim();
    if (q.isEmpty) return Future.value(const []);
    return _episodesProvider.search(
      TopicSearchQuery(
        query: q,
        language: language.trim().toLowerCase(),
        broadcaster: 'Podcasts',
        limit: limit.clamp(1, 30),
      ),
    );
  }

  /// Load and safely parse an HTTPS podcast RSS feed.
  Future<PodcastFeedResult> loadFeed(
    String feedUrl, {
    PodcastShow? fallbackShow,
    bool forceRefresh = false,
  }) async {
    final safeUrl = _validHttpsUrl(feedUrl);
    if (safeUrl == null) {
      throw const TopicSearchException(
        TopicErrorKind.parse,
        'Only public HTTPS podcast feed URLs are supported.',
      );
    }

    final now = _clock();
    if (!forceRefresh) {
      final cached = _feedCache[safeUrl];
      if (cached != null && now.difference(cached.storedAt) < podcastFeedCacheTtl) {
        return PodcastFeedResult(
          show: cached.result.show,
          episodes: cached.result.episodes,
          plannedItems: cached.result.plannedItems,
          fromCache: true,
        );
      }
    }

    final uri = Uri.parse(safeUrl);
    final res = await _http.get(
      uri,
      headers: const {
        HttpHeaders.acceptHeader: 'application/rss+xml, application/xml, text/xml',
      },
      timeout: const Duration(seconds: 12),
      maxBytes: maxPodcastFeedBytes,
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw TopicSearchException(
        TopicErrorKind.network,
        'Podcast feed HTTP ${res.statusCode}',
        statusCode: res.statusCode,
      );
    }

    final parsed = parsePodcastRssXml(
      res.body,
      feedUrl: safeUrl,
      fallbackShow: fallbackShow,
      now: now,
    );

    if (_feedCache.length >= maxPodcastFeedCacheEntries &&
        !_feedCache.containsKey(safeUrl)) {
      _feedCache.remove(_feedCache.keys.first);
    }
    _feedCache[safeUrl] = _CachedFeed(parsed, now);
    return parsed;
  }

  void clearCache() => _feedCache.clear();
}

/// Pure, safe RSS XML parser for podcast feeds using [parseSafeXml]
/// (refuses `<!DOCTYPE>` / `<!ENTITY>` and bounds depth/nodes).
const int maxPlannedPodcastItems = 40;

PodcastFeedResult parsePodcastRssXml(
  String xml, {
  required String feedUrl,
  PodcastShow? fallbackShow,
  DateTime? now,
}) {
  final XmlElement root;
  try {
    root = parseSafeXml(xml);
  } on XmlRefusedException catch (e) {
    throw TopicSearchException(
      TopicErrorKind.parse,
      'Unsafe podcast RSS XML refused: ${e.message}',
    );
  } on FormatException catch (e) {
    throw TopicSearchException(
      TopicErrorKind.parse,
      'Invalid podcast RSS XML: ${e.message}',
    );
  }

  final XmlElement channel;
  if (root.localName == 'rss') {
    final ch = root.childrenNamed('channel').firstOrNull;
    if (ch == null) {
      throw const TopicSearchException(
        TopicErrorKind.parse,
        'RSS document does not contain a <channel> element.',
      );
    }
    channel = ch;
  } else {
    throw const TopicSearchException(
      TopicErrorKind.parse,
      'URL did not return a valid RSS podcast feed.',
    );
  }

  String? textOf(XmlElement el, String name) {
    final c = el.childrenNamed(name).firstOrNull;
    if (c == null) return null;
    final t = c.text.trim();
    return t.isEmpty ? null : t;
  }

  String? imageOf(XmlElement el) {
    for (final child in el.children) {
      if (child.localName == 'image') {
        final href = child.attributes['href'];
        if (href != null && href.trim().isNotEmpty) return href.trim();
        final url = textOf(child, 'url');
        if (url != null) return url;
      }
    }
    return null;
  }

  final chTitle = _capText(
    textOf(channel, 'title') ?? fallbackShow?.title,
    200,
  );
  final chAuthor = _capText(
    textOf(channel, 'author') ??
        textOf(channel, 'managingEditor') ??
        fallbackShow?.author,
    150,
  );
  final chDesc = _stripHtml(
    textOf(channel, 'description') ??
        textOf(channel, 'summary') ??
        fallbackShow?.description ??
        '',
  );
  final chCover = _validMediaUrl(imageOf(channel)) ?? fallbackShow?.coverUrl;
  final chLink = _validMediaUrl(textOf(channel, 'link')) ?? fallbackShow?.websiteUrl;
  final chLang = _capText(
    textOf(channel, 'language') ?? fallbackShow?.language,
    16,
  ).toLowerCase();

  // Optional Podcasting 2.0 <podcast:location geo="geo:lat,lon" country="DE">City</podcast:location>
  double? chLat = fallbackShow?.lat;
  double? chLon = fallbackShow?.lon;
  String chCountry = fallbackShow?.countryCode ?? '';
  String chLocLabel = fallbackShow?.locationLabel ?? '';
  final locEl = channel.childrenNamed('location').firstOrNull;
  if (locEl != null) {
    final locText = _capText(locEl.text, 80);
    if (locText.isNotEmpty) chLocLabel = locText;
    final cc = (locEl.attributes['country'] ?? '').trim().toUpperCase();
    if (RegExp(r'^[A-Z]{2}$').hasMatch(cc)) chCountry = cc;
    final geo = (locEl.attributes['geo'] ?? '').trim();
    final geoMatch = RegExp(
      r'^geo:(-?\d+(?:\.\d+)?),\s*(-?\d+(?:\.\d+)?)',
      caseSensitive: false,
    ).firstMatch(geo);
    if (geoMatch != null) {
      final parsedLat = double.tryParse(geoMatch.group(1)!);
      final parsedLon = double.tryParse(geoMatch.group(2)!);
      if (parsedLat != null &&
          parsedLon != null &&
          parsedLat >= -90 &&
          parsedLat <= 90 &&
          parsedLon >= -180 &&
          parsedLon <= 180) {
        chLat = parsedLat;
        chLon = parsedLon;
      }
    }
  }

  final nowUtc = (now ?? DateTime.now()).toUtc();
  final showTitle = chTitle.isNotEmpty ? chTitle : (fallbackShow?.title ?? 'Podcast');
  final lang2 = chLang.length >= 2 ? chLang.substring(0, 2) : '';
  final episodes = <AudioContribution>[];
  final plannedItems = <PlannedPodcastItem>[];
  final seenIds = <String>{};
  final seenPlannedIds = <String>{};

  String? extractAudioUrl(XmlElement el) {
    for (final enc in el.childrenNamed('enclosure')) {
      final url = _validMediaUrl(enc.attributes['url']);
      final type = (enc.attributes['type'] ?? '').toLowerCase();
      if (url != null &&
          (type.isEmpty ||
              type.startsWith('audio/') ||
              type.contains('mpeg') ||
              type.contains('mp4') ||
              type.contains('ogg'))) {
        return url;
      }
    }
    for (final alt in el.childrenNamed('alternateEnclosure')) {
      final type = (alt.attributes['type'] ?? '').toLowerCase();
      if (type.isNotEmpty &&
          !type.startsWith('audio/') &&
          !type.contains('mpeg') &&
          !type.contains('mp4') &&
          !type.contains('ogg') &&
          !type.contains('mpegurl')) {
        continue;
      }
      for (final src in alt.childrenNamed('source')) {
        final uri = _validMediaUrl(src.attributes['uri']);
        if (uri != null) return uri;
      }
    }
    return null;
  }

  String? extractContentLink(XmlElement el) {
    for (final cl in el.childrenNamed('contentLink')) {
      final href = _validMediaUrl(cl.attributes['href']);
      if (href != null) return href;
    }
    return _validMediaUrl(textOf(el, 'link'));
  }

  // Parse Podcasting 2.0 <podcast:liveItem status="pending|live" start="..." end="...">
  for (final liveEl in channel.childrenNamed('liveItem')) {
    if (plannedItems.length >= maxPlannedPodcastItems) break;
    final status = (liveEl.attributes['status'] ?? '').trim().toLowerCase();
    if (status != 'live' && status != 'pending') continue;
    final start = _parseRssDate(liveEl.attributes['start']);
    final end = _parseRssDate(liveEl.attributes['end']);
    // Stale-feed protection: ignore liveItems that ended > 2h ago or started > 24h ago with no end.
    if (end != null && end.isBefore(nowUtc.subtract(const Duration(hours: 2)))) {
      continue;
    }
    if (end == null &&
        start != null &&
        start.isBefore(nowUtc.subtract(const Duration(hours: 24)))) {
      continue;
    }
    final title = _capText(textOf(liveEl, 'title'), 240);
    if (title.isEmpty) continue;
    final guid = textOf(liveEl, 'guid') ?? '$title|${start?.toIso8601String() ?? status}';
    final pid = 'pod-plan-${_shortHash('$feedUrl\nlive\n$guid')}';
    if (!seenPlannedIds.add(pid)) continue;
    final summary = _stripHtml(
      textOf(liveEl, 'description') ?? textOf(liveEl, 'summary') ?? '',
    );
    final audioUrl = extractAudioUrl(liveEl) ?? '';
    final webUrl = extractContentLink(liveEl) ?? chLink ?? '';
    final cover = _validMediaUrl(imageOf(liveEl)) ?? chCover ?? '';
    plannedItems.add(
      PlannedPodcastItem(
        id: pid,
        kind: status == 'live' ? PlannedPodcastKind.live : PlannedPodcastKind.pending,
        title: title,
        showTitle: showTitle,
        feedUrl: feedUrl,
        summary: summary,
        scheduledAt: start?.toIso8601String() ?? '',
        endAt: end?.toIso8601String() ?? '',
        audioUrl: audioUrl,
        webUrl: webUrl,
        coverUrl: cover,
        language: lang2,
      ),
    );
  }

  for (final item in channel.childrenNamed('item')) {
    if (episodes.length >= maxPodcastFeedEpisodes &&
        plannedItems.length >= maxPlannedPodcastItems) {
      break;
    }

    final audioUrl = extractAudioUrl(item);
    final title = _capText(textOf(item, 'title'), 240);
    if (title.isEmpty) continue;

    final guid = textOf(item, 'guid') ?? audioUrl ?? title;
    final summary = _stripHtml(
      textOf(item, 'description') ?? textOf(item, 'summary') ?? '',
    );
    final pubDate = _parseRssDate(textOf(item, 'pubDate'));
    final durSec = _parseItunesDuration(textOf(item, 'duration'));
    final epCover = _validMediaUrl(imageOf(item)) ?? chCover;
    final epLink = _validMediaUrl(textOf(item, 'link')) ?? chLink;
    final epType = (textOf(item, 'episodeType') ?? '').trim().toLowerCase();
    final isFuture = pubDate != null &&
        pubDate.isAfter(nowUtc.add(const Duration(minutes: 5)));

    if (isFuture) {
      if (plannedItems.length < maxPlannedPodcastItems) {
        final pid = 'pod-plan-${_shortHash('$feedUrl\nsched\n$guid')}';
        if (seenPlannedIds.add(pid)) {
          plannedItems.add(
            PlannedPodcastItem(
              id: pid,
              kind: PlannedPodcastKind.scheduled,
              title: title,
              showTitle: showTitle,
              feedUrl: feedUrl,
              summary: summary,
              scheduledAt: pubDate.toIso8601String(),
              audioUrl: audioUrl ?? '',
              webUrl: epLink ?? '',
              coverUrl: epCover ?? '',
              language: lang2,
              durationSec: durSec ?? 0,
            ),
          );
        }
      }
      continue;
    }

    if (epType == 'trailer' && plannedItems.length < maxPlannedPodcastItems) {
      final pid = 'pod-plan-${_shortHash('$feedUrl\ntrailer\n$guid')}';
      if (seenPlannedIds.add(pid)) {
        plannedItems.add(
          PlannedPodcastItem(
            id: pid,
            kind: PlannedPodcastKind.trailer,
            title: title,
            showTitle: showTitle,
            feedUrl: feedUrl,
            summary: summary,
            scheduledAt: pubDate?.toIso8601String() ?? '',
            audioUrl: audioUrl ?? '',
            webUrl: epLink ?? '',
            coverUrl: epCover ?? '',
            language: lang2,
            durationSec: durSec ?? 0,
          ),
        );
      }
    }

    if (audioUrl == null || episodes.length >= maxPodcastFeedEpisodes) continue;
    final id = 'pod-${_shortHash('$feedUrl\n$guid')}';
    if (!seenIds.add(id)) continue;

    episodes.add(
      AudioContribution(
        id: id,
        title: title,
        broadcaster: showTitle,
        showTitle: showTitle,
        summary: summary,
        publishedAt: pubDate?.toIso8601String() ?? '',
        durationSec: durSec ?? 0,
        language: lang2,
        audioUrl: audioUrl,
        coverUrl: epCover ?? '',
        webUrl: epLink ?? '',
        providerId: 'podcast_rss',
      ),
    );
  }

  final show = PodcastShow(
    id: PodcastShow.idForFeed(feedUrl),
    title: showTitle,
    feedUrl: feedUrl,
    author: chAuthor,
    description: chDesc,
    coverUrl: chCover,
    websiteUrl: chLink,
    language: chLang,
    genres: fallbackShow?.genres ?? const [],
    episodeCount: episodes.isNotEmpty
        ? episodes.length
        : (fallbackShow?.episodeCount ?? 0),
    countryCode: chCountry,
    locationLabel: chLocLabel,
    lat: chLat,
    lon: chLon,
  ).bounded();

  return PodcastFeedResult(
    show: show,
    episodes: episodes,
    plannedItems: plannedItems,
  );
}

int? _parseItunesDuration(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  final trimmed = raw.trim();
  final asInt = int.tryParse(trimmed);
  if (asInt != null && asInt > 0 && asInt < 7 * 86400) return asInt;
  final parts = trimmed.split(':');
  if (parts.length == 2 || parts.length == 3) {
    final nums = parts.map(int.tryParse).toList();
    if (nums.every((n) => n != null && n >= 0)) {
      final total = parts.length == 3
          ? nums[0]! * 3600 + nums[1]! * 60 + nums[2]!
          : nums[0]! * 60 + nums[1]!;
      if (total > 0 && total < 7 * 86400) return total;
    }
  }
  return null;
}

DateTime? _parseRssDate(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  final s = raw.trim();
  final iso = DateTime.tryParse(s);
  if (iso != null) return iso.toUtc();
  try {
    return HttpDate.parse(s).toUtc();
  } on Object {
    // Handle RFC 2822 numeric timezone offsets such as "+0100" / "-0500".
    final m = RegExp(
      r'^(?:[A-Za-z]{3},\s*)?(\d{1,2})\s+([A-Za-z]{3})\s+(\d{4})\s+(\d{2}):(\d{2})(?::(\d{2}))?\s*([+-]\d{4}|GMT|UTC|Z)?$',
    ).firstMatch(s);
    if (m == null) return null;
    const months = {
      'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'may': 5, 'jun': 6,
      'jul': 7, 'aug': 8, 'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12,
    };
    final mon = months[m.group(2)!.toLowerCase()];
    if (mon == null) return null;
    final day = int.tryParse(m.group(1)!);
    final year = int.tryParse(m.group(3)!);
    final hour = int.tryParse(m.group(4)!);
    final min = int.tryParse(m.group(5)!);
    final sec = int.tryParse(m.group(6) ?? '0');
    if (day == null || year == null || hour == null || min == null || sec == null) {
      return null;
    }
    var dt = DateTime.utc(year, mon, day, hour, min, sec);
    final tz = m.group(7);
    if (tz != null && (tz.startsWith('+') || tz.startsWith('-')) && tz.length == 5) {
      final sign = tz.startsWith('+') ? 1 : -1;
      final oh = int.tryParse(tz.substring(1, 3)) ?? 0;
      final om = int.tryParse(tz.substring(3, 5)) ?? 0;
      dt = dt.subtract(Duration(minutes: sign * (oh * 60 + om)));
    }
    return dt;
  }
}

/// Persistent store for podcast subscriptions and per-episode resume progress
/// (`~/.config/maprisma-radio/podcasts.json`), enforcing [maxPodcastStoreBytes].
class PodcastStore {
  PodcastStore(this.filePath, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final String filePath;
  final DateTime Function() _clock;
  final List<PodcastShow> _subscriptions = <PodcastShow>[];
  final Map<String, PodcastProgress> _progress = <String, PodcastProgress>{};

  List<PodcastShow> get subscriptions => List.unmodifiable(_subscriptions);

  bool isSubscribed(String showId) =>
      _subscriptions.any((s) => s.id == showId);

  PodcastProgress? progressFor(AudioContribution contribution) =>
      _progress[podcastProgressKey(contribution)];

  /// Unfinished, resumable episodes with playable metadata, newest first.
  List<PodcastProgress> get resumableEntries {
    final list = [
      for (final p in _progress.values)
        if (p.canResume && p.toContribution() != null) p,
    ]..sort((a, b) => b.updatedAtIso.compareTo(a.updatedAtIso));
    return list;
  }

  void load() {
    _subscriptions.clear();
    _progress.clear();
    final f = File(filePath);
    if (FileSystemEntity.typeSync(filePath, followLinks: false) !=
        FileSystemEntityType.file) {
      return;
    }
    try {
      final stat = f.statSync();
      if (stat.size > maxPodcastStoreBytes) return;
      final decoded = jsonDecode(f.readAsStringSync());
      if (decoded is! Map) return;
      final subs = decoded['subscriptions'];
      if (subs is List) {
        final seen = <String>{};
        for (final raw in subs) {
          if (_subscriptions.length >= maxPodcastSubscriptions) break;
          final show = PodcastShow.fromJson(raw);
          if (show != null && seen.add(show.id)) {
            _subscriptions.add(show);
          }
        }
      }
      final prog = decoded['progress'];
      if (prog is List) {
        for (final raw in prog) {
          if (_progress.length >= maxPodcastProgressEntries) break;
          final item = PodcastProgress.fromJson(raw);
          if (item != null) _progress[item.key] = item;
        }
      }
    } catch (_) {
      // Corrupt or unreadable file: start clean without crashing.
    }
  }

  /// Subscribe to [show] (or update its metadata if already subscribed).
  /// Returns `false` without altering the file if persistence would exceed caps.
  bool subscribe(PodcastShow show) {
    final clean = show.bounded();
    if (clean.title.isEmpty || _validHttpsUrl(clean.feedUrl) == null) {
      return false;
    }
    final existingIdx = _subscriptions.indexWhere((s) => s.id == clean.id);
    if (existingIdx < 0 && _subscriptions.length >= maxPodcastSubscriptions) {
      return false;
    }
    final prev = List<PodcastShow>.from(_subscriptions);
    if (existingIdx >= 0) {
      _subscriptions[existingIdx] = clean;
    } else {
      _subscriptions.insert(0, clean);
    }
    if (!_save()) {
      _subscriptions
        ..clear()
        ..addAll(prev);
      return false;
    }
    return true;
  }

  bool unsubscribe(String showId) {
    final before = _subscriptions.length;
    _subscriptions.removeWhere((s) => s.id == showId);
    if (_subscriptions.length == before) return false;
    return _save();
  }

  /// Record playback position for [contribution]. Never overwrites a completed
  /// episode with a near-zero position unless explicitly restarted past 5s.
  bool recordProgress(
    AudioContribution contribution,
    double positionSec, {
    double durationSec = 0,
  }) {
    if (!positionSec.isFinite || positionSec <= 0) return false;
    final key = podcastProgressKey(contribution);
    final dur = durationSec.isFinite && durationSec > 0
        ? durationSec
        : (contribution.durationSec > 0 ? contribution.durationSec.toDouble() : 0.0);
    final clampedPos = dur > 0 ? positionSec.clamp(0.0, dur) : positionSec;
    final isYouTube = contribution.providerId == 'youtube_audio';
    final ytWatchUrl = isYouTube
        ? _canonicalYouTubeWatchUrl(contribution.id, contribution.webUrl)
        : null;
    final entry = PodcastProgress(
      key: key,
      positionSec: clampedPos,
      durationSec: dur,
      completed: false,
      updatedAtIso: _clock().toUtc().toIso8601String(),
      contributionId: _capText(contribution.id, 160),
      title: _capText(contribution.title, 140),
      broadcaster: _capText(contribution.broadcaster, 80),
      showTitle: _capText(contribution.showTitle, 100),
      // Never persist temporary resolved YouTube media URLs; reconstruct via canonical watch URL.
      audioUrl: isYouTube ? '' : (_validMediaUrl(contribution.audioUrl) ?? ''),
      coverUrl: _validMediaUrl(contribution.coverUrl) ?? '',
      webUrl: isYouTube
          ? (ytWatchUrl ?? '')
          : (_validHttpsUrl(contribution.webUrl) ?? ''),
      providerId: _capText(contribution.providerId, 40),
    );
    _progress[key] = entry;
    _pruneProgress();
    return _save();
  }

  bool clearProgress(AudioContribution contribution) {
    final key = podcastProgressKey(contribution);
    if (_progress.remove(key) == null) return false;
    return _save();
  }

  bool markCompleted(AudioContribution contribution, {double durationSec = 0}) {
    final key = podcastProgressKey(contribution);
    final dur = durationSec.isFinite && durationSec > 0
        ? durationSec
        : (contribution.durationSec > 0 ? contribution.durationSec.toDouble() : 0.0);
    _progress[key] = PodcastProgress(
      key: key,
      positionSec: dur,
      durationSec: dur,
      completed: true,
      updatedAtIso: _clock().toUtc().toIso8601String(),
    );
    _pruneProgress();
    return _save();
  }

  void _pruneProgress() {
    if (_progress.length <= maxPodcastProgressEntries) return;
    final sorted = _progress.values.toList()
      ..sort((a, b) => b.updatedAtIso.compareTo(a.updatedAtIso));
    _progress
      ..clear()
      ..addEntries(
        sorted.take(maxPodcastProgressEntries).map((e) => MapEntry(e.key, e)),
      );
  }

  bool _save() {
    String encodePayload() => jsonEncode({
      'version': 1,
      'subscriptions': [for (final s in _subscriptions) s.toJson()],
      'progress': [for (final p in _progress.values) p.toJson()],
    });
    var payload = encodePayload();
    // If subscriptions grew near the store cap, prune oldest progress entries
    // first so newer bookmarks can still persist cleanly.
    while (utf8.encode(payload).length > maxPodcastStoreBytes &&
        _progress.length > 1) {
      final oldestKey = _progress.entries
          .reduce(
            (a, b) => a.value.updatedAtIso.compareTo(b.value.updatedAtIso) <= 0
                ? a
                : b,
          )
          .key;
      _progress.remove(oldestKey);
      payload = encodePayload();
    }
    if (utf8.encode(payload).length > maxPodcastStoreBytes) {
      return false;
    }
    try {
      atomicPrivateWrite(filePath, payload);
      return true;
    } catch (_) {
      return false;
    }
  }
}
