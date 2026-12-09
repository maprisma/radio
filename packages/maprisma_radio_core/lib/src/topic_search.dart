import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:maprisma_core_kit/files.dart';

import 'categories.dart';
import 'station.dart';
import 'safe_net.dart';

/// A JSON string field or null: hostile replies never cause cast errors.
String? _tStr(Object? v) => v is String ? v : null;

/// A JSON duration in seconds, clamped to [0, maxDurationSeconds]; 0 when not a finite number.
int _tSecs(Object? v) => v is num && v.isFinite ? v.clamp(0, maxDurationSeconds).toInt() : 0;

/// A finite JSON integer (e.g. a timestamp), clamped to a DateTime-safe range; 0 otherwise.
int _tInt(Object? v) => v is num && v.isFinite ? v.clamp(0, 253402300799999).toInt() : 0;

/// Lower-cases only A–Z, so the result has exactly the same UTF-16 length (String.toLowerCase
/// turns "İ" into two code units, which shifted every later tag offset in the RSS scanner).
String asciiLower(String text) {
  final units = text.codeUnits;
  var changed = false;
  final out = List<int>.of(units);
  for (var i = 0; i < out.length; i++) {
    final c = out[i];
    if (c >= 0x41 && c <= 0x5a) {
      out[i] = c + 0x20;
      changed = true;
    }
  }
  return changed ? String.fromCharCodes(out) : text;
}

/// Items taken from one provider answer (like the RSS parser's cap).
const int maxProviderItems = 120;

/// Longest episode summary kept (provider summaries are cut at this length with "…").
const int maxSummaryLength = 400;

/// Longest episode duration accepted (one week).
const int maxDurationSeconds = 7 * 86400;

// No URL in this agent: some broadcaster CDNs (CBC/Akamai) stall requests whose agent holds a URL.
const String topicUserAgent = 'MaprismaRadio/0.9.19 (Maprisma app)';
const int maxTopicResponseBytes = 2 * 1024 * 1024; // 2 MiB hard cap

/// Validates that [url] is a safe, non-local `https://` URL.
bool isSafeHttpsUrl(String url) {
  if (!isSafeStreamUrl(url)) return false;
  final uri = Uri.tryParse(url.trim());
  return uri != null && uri.scheme.toLowerCase() == 'https';
}

/// Formats a duration in seconds as `m:ss` or `h:mm:ss`.
String formatDurationSeconds(int seconds) {
  if (seconds <= 0) return '0:00';
  final h = seconds ~/ 3600;
  final m = (seconds % 3600) ~/ 60;
  final s = seconds % 60;
  if (h > 0) {
    return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
  return '$m:${s.toString().padLeft(2, '0')}';
}

/// Immutable representation of an on-demand radio report, episode, or podcast contribution.
class AudioContribution {
  const AudioContribution({
    required this.id,
    required this.title,
    required this.broadcaster,
    this.showTitle = '',
    this.summary = '',
    this.publishedAt = '',
    this.durationSec = 0,
    this.language = '',
    required this.audioUrl,
    this.coverUrl = '',
    this.webUrl = '',
    required this.providerId,
  });

  final String id;
  final String title;
  final String broadcaster;
  final String showTitle;
  final String summary;
  final String publishedAt;
  final int durationSec;
  final String language;
  final String audioUrl;
  final String coverUrl;
  final String webUrl;
  final String providerId;

  DateTime? get publishedDate =>
      publishedAt.isEmpty ? null : DateTime.tryParse(publishedAt);

  String get formattedDuration => formatDurationSeconds(durationSec);

  /// Creates a synthetic [RadioStation] (`uuid: 'topic-$id'`) so the contribution
  /// plays seamlessly through `MpvRadioPlayer` & `MprisBridge` without reporting
  /// station clicks to Radio Browser.
  RadioStation toStation() => RadioStation(
    uuid: 'topic-$id',
    name: cleanLabelText(title),
    streamUrl: audioUrl,
    homepage: isSafeHttpsUrl(webUrl) ? webUrl : '',
    favicon: isSafeStreamUrl(coverUrl) ? coverUrl : '',
    country: cleanMetaField(broadcaster, maxPlaceLabelLength),
    state: cleanMetaField(showTitle, maxPlaceLabelLength),
    language: cleanMetaField(language, maxPlaceLabelLength),
    tags: cleanTagList([broadcaster, showTitle]),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'broadcaster': broadcaster,
    if (showTitle.isNotEmpty) 'showTitle': showTitle,
    if (summary.isNotEmpty) 'summary': summary,
    if (publishedAt.isNotEmpty) 'publishedAt': publishedAt,
    if (durationSec > 0) 'durationSec': durationSec,
    if (language.isNotEmpty) 'language': language,
    'audioUrl': audioUrl,
    if (coverUrl.isNotEmpty) 'coverUrl': coverUrl,
    if (webUrl.isNotEmpty) 'webUrl': webUrl,
    'providerId': providerId,
  };

  static AudioContribution? fromJson(Map<String, dynamic> json) {
    final id = (_tStr(json['id']) ?? '').trim();
    // cached and queued episodes are cleaned like fresh provider results
    final title = cleanLabelText(_tStr(json['title']) ?? '');
    final audioUrl = (_tStr(json['audioUrl']) ?? '').trim();
    final providerId = (_tStr(json['providerId']) ?? '').trim();
    if (id.isEmpty ||
        title.isEmpty ||
        providerId.isEmpty ||
        !isSafeStreamUrl(audioUrl)) {
      return null;
    }
    final cover = (_tStr(json['coverUrl']) ?? '').trim();
    final web = (_tStr(json['webUrl']) ?? '').trim();
    final rawDuration = _tSecs(json['durationSec']);
    return AudioContribution(
      id: id,
      title: title,
      broadcaster: cleanLabelText(_tStr(json['broadcaster']) ?? ''),
      showTitle: cleanLabelText(_tStr(json['showTitle']) ?? ''),
      summary: cleanLabelText(_tStr(json['summary']) ?? '', maxLength: maxSummaryLength),
      publishedAt: cleanLabelText(_tStr(json['publishedAt']) ?? '', maxLength: 64),
      durationSec: rawDuration < 0 ? 0 : rawDuration,
      language: cleanMetaField(_tStr(json['language']), 16).toLowerCase(),
      audioUrl: audioUrl,
      coverUrl: isSafeStreamUrl(cover) ? cover : '',
      webUrl: isSafeStreamUrl(web) ? web : '',
      providerId: providerId,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) || (other is AudioContribution && other.id == id);

  @override
  int get hashCode => id.hashCode;
}

/// Sort order for aggregated topic search results.
enum TopicSortMode { relevance, newest }

/// Query specification for searching audio contributions across providers.
class TopicSearchQuery {
  const TopicSearchQuery({
    required this.query,
    this.language = '',
    this.broadcaster = '',
    this.sortMode = TopicSortMode.relevance,
    this.limit = 40,
  });

  final String query;
  final String language;
  final String broadcaster;
  final TopicSortMode sortMode;
  final int limit;

  String get normalizedQuery => normalizeSearchText(query);
  String get normalizedLanguage => language.trim().toLowerCase();
  String get normalizedBroadcaster => broadcaster.trim();

  String get cacheKey =>
      '$normalizedQuery|$normalizedLanguage|${normalizedBroadcaster.toLowerCase()}|${sortMode.name}|$limit';
}

/// Classification for non-fatal per-provider search errors.
enum TopicErrorKind { geoBlocked, timeout, network, parse }

/// Non-fatal error reported by an individual provider during an aggregated search.
class TopicProviderError {
  const TopicProviderError({
    required this.providerId,
    required this.providerLabel,
    required this.kind,
    required this.message,
  });

  final String providerId;
  final String providerLabel;
  final TopicErrorKind kind;
  final String message;

  @override
  String toString() => '$providerLabel: $message';
}

/// Typed exception thrown by providers when an HTTP/parse error occurs.
class TopicSearchException implements Exception {
  const TopicSearchException(this.kind, this.message, {this.statusCode});

  final TopicErrorKind kind;
  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// Aggregated search response containing deduplicated results and any per-provider errors.
class TopicSearchResult {
  const TopicSearchResult({
    this.items = const [],
    this.errors = const [],
    this.fromCache = false,
  });

  final List<AudioContribution> items;
  final List<TopicProviderError> errors;
  final bool fromCache;
}

/// Modular provider contract for topic/episode search sources.
abstract class TopicSearchProvider {
  String get providerId;
  String get label;

  /// ISO-639-1 language codes supported by this provider (empty set = all languages).
  Set<String> get supportedLanguages;

  /// Canonical broadcaster filter chips supported by this provider.
  Set<String> get supportedBroadcasters;

  Future<List<AudioContribution>> search(TopicSearchQuery query);
}

/// HTTP response envelope returned by [TopicHttpClient].
class TopicHttpResponse {
  const TopicHttpResponse({required this.statusCode, required this.body});

  final int statusCode;
  final String body;
}

/// Abstract HTTPS-only HTTP client for topic providers (injectable for tests).
abstract class TopicHttpClient {
  Future<TopicHttpResponse> get(
    Uri uri, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 10),
    int maxBytes = maxTopicResponseBytes,
  });

  Future<TopicHttpResponse> postJson(
    Uri uri, {
    required String body,
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 10),
    int maxBytes = maxTopicResponseBytes,
  });
}

/// Default `dart:io` HTTPS-only HTTP client enforcing safe redirect hops, byte caps, and deadlines.
class DefaultTopicHttpClient implements TopicHttpClient {
  const DefaultTopicHttpClient({this.userAgent = topicUserAgent});

  final String userAgent;

  @override
  Future<TopicHttpResponse> get(
    Uri uri, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 10),
    int maxBytes = maxTopicResponseBytes,
  }) => _request(
    method: 'GET',
    uri: uri,
    headers: headers,
    timeout: timeout,
    maxBytes: maxBytes,
  );

  @override
  Future<TopicHttpResponse> postJson(
    Uri uri, {
    required String body,
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 10),
    int maxBytes = maxTopicResponseBytes,
  }) => _request(
    method: 'POST',
    uri: uri,
    body: body,
    headers: {
      HttpHeaders.contentTypeHeader: 'application/json; charset=utf-8',
      ...?headers,
    },
    timeout: timeout,
    maxBytes: maxBytes,
  );

  Future<TopicHttpResponse> _request({
    required String method,
    required Uri uri,
    String? body,
    Map<String, String>? headers,
    required Duration timeout,
    required int maxBytes,
  }) async {
    if (!isSafeHttpsUrl(uri.toString())) {
      throw const TopicSearchException(
        TopicErrorKind.network,
        'Blocked non-HTTPS or unsafe endpoint URL',
      );
    }

    final client = publicHttpClient(userAgent: userAgent);
    try {
      final deadline = DateTime.now().add(timeout);
      var currentUri = uri;
      HttpClientResponse? res;

      for (var hops = 0; hops < 4; hops++) {
        final remaining = deadline.difference(DateTime.now());
        if (remaining <= Duration.zero) {
          throw TimeoutException('Topic search request timed out');
        }
        final req = method == 'POST' && hops == 0
            ? await client.postUrl(currentUri).timeout(remaining)
            : await client.getUrl(currentUri).timeout(remaining);
        req.followRedirects = false;
        req.headers.set(HttpHeaders.userAgentHeader, userAgent);
        if (headers != null) {
          headers.forEach(req.headers.set);
        }
        if (body != null && method == 'POST' && hops == 0) {
          final bytes = utf8.encode(body);
          req.contentLength = bytes.length;
          req.add(bytes);
        }
        final r = await req.close().timeout(remaining);
        if (r.isRedirect && method == 'GET') {
          final loc = r.headers.value(HttpHeaders.locationHeader);
          if (loc == null) {
            throw const TopicSearchException(
              TopicErrorKind.network,
              'Invalid redirect without Location header',
            );
          }
          final next = currentUri.resolve(loc);
          if (!isSafeHttpsUrl(next.toString())) {
            throw const TopicSearchException(
              TopicErrorKind.network,
              'Blocked unsafe redirect target',
            );
          }
          try {
            await r.drain<void>().timeout(const Duration(seconds: 2));
          } on Object {
            // Connection closes cleanly below if redirect drain stalls.
          }
          currentUri = next;
          continue;
        }
        res = r;
        break;
      }

      if (res == null) {
        throw const TopicSearchException(
          TopicErrorKind.network,
          'Too many redirects',
        );
      }
      if (res.statusCode == 403 || res.statusCode == 451) {
        try {
          await res.drain<void>().timeout(const Duration(seconds: 1));
        } on Object {
          // Ignore drain errors.
        }
        throw TopicSearchException(
          TopicErrorKind.geoBlocked,
          'Geo-blocked or access denied (HTTP ${res.statusCode})',
          statusCode: res.statusCode,
        );
      }

      final builder = BytesBuilder(copy: false);
      final bodyRemaining = deadline.difference(DateTime.now());
      if (bodyRemaining <= Duration.zero) {
        throw TimeoutException('Topic search body timed out');
      }
      // one overall deadline for the whole body (a per-chunk timeout lets a drip run longer)
      final stream = res;
      await () async {
        await for (final chunk in stream) {
          builder.add(chunk);
          if (builder.length > maxBytes) {
            throw TopicSearchException(
              TopicErrorKind.parse,
              'Response exceeded ${maxBytes ~/ 1024} KiB cap',
            );
          }
        }
      }().timeout(bodyRemaining);
      final text = utf8.decode(builder.takeBytes(), allowMalformed: true);
      return TopicHttpResponse(statusCode: res.statusCode, body: text);
    } finally {
      client.close(force: true);
    }
  }
}

/// Checks whether an [AudioContribution] matches the selected broadcaster filter chip.
bool matchesBroadcasterFilter(AudioContribution item, String filter) {
  final f = filter.trim().toLowerCase();
  if (f.isEmpty || f == 'all') return true;
  final b = item.broadcaster.trim().toLowerCase();

  if (f == 'dlf') {
    return b == 'dlf' ||
        b.startsWith('dlf ') ||
        b.contains('deutschlandfunk') ||
        b.contains('deutschlandradio');
  }
  if (f == 'ard') {
    if (matchesBroadcasterFilter(item, 'Dlf')) return false;
    return item.providerId == 'ard_audiothek' ||
        b == 'ard' ||
        b.startsWith('ard ');
  }
  if (f == 'podcasts') {
    return item.providerId == 'itunes_podcasts' || b == 'podcasts';
  }
  if (f == 'radio france') {
    return b.contains('radio france') || b.contains('france inter');
  }
  return b == f || b.startsWith('$f ');
}

String _classifyArdBroadcaster(String rawServiceTitle, String showTitle) {
  final combined = '${rawServiceTitle.trim()} ${showTitle.trim()}'
      .toLowerCase();
  if (combined.contains('deutschlandfunk') ||
      RegExp(r'\bdlf\b').hasMatch(combined)) {
    if (combined.contains('nova')) return 'Dlf Nova';
    if (combined.contains('kultur')) return 'Dlf Kultur';
    return 'Dlf';
  }
  final clean = rawServiceTitle.trim();
  return clean.isNotEmpty ? clean : 'ARD';
}

/// Provider 1: ARD Audiothek GraphQL API (`https://api.ardaudiothek.de/graphql`).
class ArdAudiothekProvider implements TopicSearchProvider {
  ArdAudiothekProvider({TopicHttpClient? http})
    : _http = http ?? const DefaultTopicHttpClient();

  static final Uri endpoint = Uri.parse('https://api.ardaudiothek.de/graphql');

  static const String _searchQuery =
      'query SearchItems(\$query: String!, \$limit: Int!) {'
      ' search(query: \$query, limit: \$limit) {'
      '  items {'
      '   nodes {'
      '    id title summary duration publishDate sharingUrl'
      '    image { url1X1 }'
      '    programSet { title publicationService { title } }'
      '    audios { url downloadUrl mimeType }'
      '   }'
      '  }'
      ' }'
      '}';

  final TopicHttpClient _http;

  @override
  String get providerId => 'ard_audiothek';

  @override
  String get label => 'ARD Audiothek';

  @override
  Set<String> get supportedLanguages => const {'de'};

  @override
  Set<String> get supportedBroadcasters => const {'ARD', 'Dlf'};

  @override
  Future<List<AudioContribution>> search(TopicSearchQuery query) async {
    final q = query.query.trim();
    if (q.isEmpty) return const [];

    final payload = jsonEncode({
      'query': _searchQuery,
      'variables': {'query': q, 'limit': query.limit.clamp(1, 50)},
    });

    final res = await _http.postJson(
      endpoint,
      body: payload,
      headers: const {HttpHeaders.acceptHeader: 'application/json'},
      timeout: const Duration(seconds: 10),
      maxBytes: maxTopicResponseBytes,
    );
    if (res.statusCode == 403 || res.statusCode == 451) {
      throw TopicSearchException(
        TopicErrorKind.geoBlocked,
        'ARD Audiothek geo-blocked (HTTP ${res.statusCode})',
        statusCode: res.statusCode,
      );
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw TopicSearchException(
        TopicErrorKind.network,
        'ARD Audiothek HTTP ${res.statusCode}',
        statusCode: res.statusCode,
      );
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(res.body);
    } on Object {
      throw const TopicSearchException(
        TopicErrorKind.parse,
        'Invalid JSON from ARD Audiothek',
      );
    }
    if (decoded is! Map) {
      throw const TopicSearchException(
        TopicErrorKind.parse,
        'Unexpected ARD Audiothek response shape',
      );
    }
    return parseResponse(Map<String, dynamic>.from(decoded));
  }

  /// Parses an ARD Audiothek GraphQL JSON response into validated [AudioContribution] items.
  static List<AudioContribution> parseResponse(Map<String, dynamic> json) {
    final data = json['data'];
    if (data is! Map) return const [];
    final search = data['search'];
    if (search is! Map) return const [];
    final items = search['items'];
    if (items is! Map) return const [];
    final nodes = items['nodes'];
    if (nodes is! List) return const [];

    final out = <AudioContribution>[];
    for (final raw in nodes.take(maxProviderItems)) {
      if (raw is! Map) continue;
      final id = '${raw['id'] ?? ''}'.trim();
      final title = cleanLabelText('${raw['title'] ?? ''}');
      if (id.isEmpty || title.isEmpty) continue;

      final audios = raw['audios'];
      var audioUrl = '';
      if (audios is List) {
        for (final a in audios) {
          if (a is! Map) continue;
          final primary = (_tStr(a['url']) ?? '').trim();
          final dl = (_tStr(a['downloadUrl']) ?? '').trim();
          if (isSafeStreamUrl(primary)) {
            audioUrl = primary;
            break;
          }
          if (isSafeStreamUrl(dl)) {
            audioUrl = dl;
            break;
          }
        }
      }
      if (audioUrl.isEmpty) continue;

      final programSet = raw['programSet'];
      final showTitle = programSet is Map
          ? cleanLabelText('${programSet['title'] ?? ''}')
          : '';
      final pubService = programSet is Map
          ? programSet['publicationService']
          : null;
      final serviceTitle = pubService is Map
          ? cleanLabelText('${pubService['title'] ?? ''}')
          : '';
      final broadcaster = _classifyArdBroadcaster(serviceTitle, showTitle);

      final image = raw['image'];
      var coverUrl = '';
      if (image is Map) {
        final tpl = (_tStr(image['url1X1']) ?? '').trim();
        if (tpl.isNotEmpty) {
          final resolved = tpl.replaceAll('{width}', '256');
          if (isSafeStreamUrl(resolved)) coverUrl = resolved;
        }
      }

      final sharingUrl = (_tStr(raw['sharingUrl']) ?? '').trim();
      final webUrl = isSafeStreamUrl(sharingUrl) ? sharingUrl : '';

      final duration = _tSecs(raw['duration']);
      final publishedAt = _normalizeIsoDate(
        (_tStr(raw['publishDate']) ?? '').trim(),
      );
      final summary = _stripHtmlAndCollapse(
        (_tStr(raw['summary']) ?? '').trim(),
      );

      out.add(
        AudioContribution(
          id: 'ard-$id',
          title: title,
          broadcaster: broadcaster,
          showTitle: showTitle,
          summary: summary,
          publishedAt: publishedAt,
          durationSec: duration < 0 ? 0 : duration,
          language: 'de',
          audioUrl: audioUrl,
          coverUrl: coverUrl,
          webUrl: webUrl,
          providerId: 'ard_audiothek',
        ),
      );
    }
    return out;
  }
}

/// Curated official public broadcaster RSS feed entry.
class CuratedRssFeed {
  const CuratedRssFeed({
    required this.id,
    required this.broadcaster,
    required this.broadcasterGroup,
    required this.showTitle,
    required this.language,
    required this.url,
  });

  final String id;
  final String broadcaster;
  final String broadcasterGroup;
  final String showTitle;
  final String language;
  final String url;
}

/// Live-verified official RSS feeds for German, Austrian, Swiss, UK, US, French & Canadian public radio.
const List<CuratedRssFeed> curatedPublicRadioFeeds = [
  // Deutschlandfunk
  CuratedRssFeed(
    id: 'dlf-der-tag',
    broadcaster: 'Dlf',
    broadcasterGroup: 'Dlf',
    showTitle: 'Der Tag',
    language: 'de',
    url: 'https://www.deutschlandfunk.de/podcast-104.xml',
  ),
  CuratedRssFeed(
    id: 'dlf-aktuell',
    broadcaster: 'Dlf',
    broadcasterGroup: 'Dlf',
    showTitle: 'Deutschlandfunk aktuell',
    language: 'de',
    url: 'https://www.deutschlandfunk.de/informationen-am-morgen-102.xml',
  ),
  CuratedRssFeed(
    id: 'dlf-forschung',
    broadcaster: 'Dlf',
    broadcasterGroup: 'Dlf',
    showTitle: 'Forschung aktuell',
    language: 'de',
    url: 'https://www.deutschlandfunk.de/forschung-aktuell-104.xml',
  ),
  CuratedRssFeed(
    id: 'dlf-hintergrund',
    broadcaster: 'Dlf',
    broadcasterGroup: 'Dlf',
    showTitle: 'Hintergrund Politik',
    language: 'de',
    url: 'https://www.deutschlandfunk.de/hintergrund-102.xml',
  ),
  // Deutschlandfunk Kultur
  CuratedRssFeed(
    id: 'dlfk-studio9',
    broadcaster: 'Dlf Kultur',
    broadcasterGroup: 'Dlf',
    showTitle: 'Studio 9',
    language: 'de',
    url: 'https://www.deutschlandfunkkultur.de/studio-9-der-tag-mit-102.xml',
  ),
  CuratedRssFeed(
    id: 'dlfk-fazit',
    broadcaster: 'Dlf Kultur',
    broadcasterGroup: 'Dlf',
    showTitle: 'Fazit',
    language: 'de',
    url:
        'https://www.deutschlandfunkkultur.de/podcast-fazit-kultur-vom-tage-100.xml',
  ),
  // Deutschlandfunk Nova
  CuratedRssFeed(
    id: 'dlfn-hoersaal',
    broadcaster: 'Dlf Nova',
    broadcasterGroup: 'Dlf',
    showTitle: 'Hörsaal',
    language: 'de',
    url: 'https://www.deutschlandfunknova.de/podcast/hoersaal-der-podcast',
  ),
  // ORF
  CuratedRssFeed(
    id: 'orf-oe1-journale',
    broadcaster: 'ORF',
    broadcasterGroup: 'ORF',
    showTitle: 'Ö1 Journale',
    language: 'de',
    url: 'https://podcast.orf.at/podcast/oe1/oe1_journale/oe1_journale.xml',
  ),
  CuratedRssFeed(
    id: 'orf-oe1-vertieft',
    broadcaster: 'ORF',
    broadcasterGroup: 'ORF',
    showTitle: 'Ö1 gehört vertieft',
    language: 'de',
    url:
        'https://podcast.orf.at/podcast/oe1/oe1_gehoertvertieft/oe1_gehoertvertieft.xml',
  ),
  // SRF
  CuratedRssFeed(
    id: 'srf-echo',
    broadcaster: 'SRF',
    broadcasterGroup: 'SRF',
    showTitle: 'Echo der Zeit',
    language: 'de',
    url:
        'https://www.srf.ch/feed/podcast/sd/28549e81-c453-4671-92ad-cb28796d06a8.xml',
  ),
  // BBC
  CuratedRssFeed(
    id: 'bbc-global-news',
    broadcaster: 'BBC',
    broadcasterGroup: 'BBC',
    showTitle: 'Global News',
    language: 'en',
    url: 'https://podcasts.files.bbci.co.uk/p02nq0gn.rss',
  ),
  CuratedRssFeed(
    id: 'bbc-docs',
    broadcaster: 'BBC',
    broadcasterGroup: 'BBC',
    showTitle: 'World Service Documentaries',
    language: 'en',
    url: 'https://podcasts.files.bbci.co.uk/p02nq0lx.rss',
  ),
  // NPR
  CuratedRssFeed(
    id: 'npr-up-first',
    broadcaster: 'NPR',
    broadcasterGroup: 'NPR',
    showTitle: 'Up First',
    language: 'en',
    url: 'https://feeds.npr.org/510318/podcast.xml',
  ),
  CuratedRssFeed(
    id: 'npr-consider-this',
    broadcaster: 'NPR',
    broadcasterGroup: 'NPR',
    showTitle: 'Consider This',
    language: 'en',
    url: 'https://feeds.npr.org/510355/podcast.xml',
  ),
  // Radio France
  CuratedRssFeed(
    id: 'rf-inter-710',
    broadcaster: 'Radio France',
    broadcasterGroup: 'Radio France',
    showTitle: 'France Inter Le 7/10',
    language: 'fr',
    url: 'https://radiofrance-podcast.net/podcast09/rss_10241.xml',
  ),
  // CBC
  CuratedRssFeed(
    id: 'cbc-world-report',
    broadcaster: 'CBC',
    broadcasterGroup: 'CBC',
    showTitle: 'CBC World Report',
    language: 'en',
    url: 'https://www.cbc.ca/podcasting/includes/hourlynews.xml',
  ),
];

class _CachedFeedEntry {
  const _CachedFeedEntry(this.fetchedAt, this.items);
  final DateTime fetchedAt;
  final List<AudioContribution> items;
}

/// Provider 2: Curated official public-radio RSS feeds with 15-min per-feed cache,
/// 2 MiB byte cap, and a pure-Dart safe XML/RSS parser refusing `<!DOCTYPE`/`<!ENTITY`.
class PublicRadioRssProvider implements TopicSearchProvider {
  PublicRadioRssProvider({
    TopicHttpClient? http,
    List<CuratedRssFeed>? feeds,
    this.feedCacheTtl = const Duration(minutes: 15),
    DateTime Function()? clock,
  }) : _http = http ?? const DefaultTopicHttpClient(),
       _feeds = feeds ?? curatedPublicRadioFeeds,
       _clock = clock ?? DateTime.now;

  final TopicHttpClient _http;
  final List<CuratedRssFeed> _feeds;
  final Duration feedCacheTtl;
  final DateTime Function() _clock;
  final Map<String, _CachedFeedEntry> _feedCache = {};

  @override
  String get providerId => 'public_radio_rss';

  @override
  String get label => 'Public Radio RSS';

  @override
  Set<String> get supportedLanguages => const {'de', 'en', 'fr'};

  @override
  Set<String> get supportedBroadcasters => const {
    'Dlf',
    'ORF',
    'SRF',
    'BBC',
    'NPR',
    'Radio France',
    'CBC',
  };

  @override
  Future<List<AudioContribution>> search(TopicSearchQuery query) async {
    final matchingFeeds = _feeds.where((feed) {
      if (query.normalizedLanguage.isNotEmpty &&
          feed.language != query.normalizedLanguage) {
        return false;
      }
      if (query.normalizedBroadcaster.isNotEmpty &&
          feed.broadcasterGroup.toLowerCase() !=
              query.normalizedBroadcaster.toLowerCase() &&
          feed.broadcaster.toLowerCase() !=
              query.normalizedBroadcaster.toLowerCase()) {
        return false;
      }
      return true;
    }).toList();

    if (matchingFeeds.isEmpty) return const [];

    TopicSearchException? firstError;
    final fetched = await Future.wait(
      matchingFeeds.map((feed) async {
        try {
          return await _loadFeed(feed);
        } on TopicSearchException catch (e) {
          firstError ??= e;
          return const <AudioContribution>[];
        } on TimeoutException {
          firstError ??= const TopicSearchException(
            TopicErrorKind.timeout,
            'RSS feed timed out',
          );
          return const <AudioContribution>[];
        } on Object catch (e) {
          firstError ??= TopicSearchException(
            TopicErrorKind.network,
            'RSS feed error: $e',
          );
          return const <AudioContribution>[];
        }
      }),
    );

    final allItems = <AudioContribution>[];
    for (final list in fetched) {
      allItems.addAll(list);
    }
    if (allItems.isEmpty && firstError != null) {
      throw firstError!;
    }

    final tokens = query.normalizedQuery
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();
    if (tokens.isEmpty) return allItems;

    final scored = <(double score, AudioContribution item)>[];
    for (final item in allItems) {
      final score = scoreContributionMatch(item, tokens);
      if (score > 0) {
        scored.add((score, item));
      }
    }
    scored.sort((a, b) => b.$1.compareTo(a.$1));
    return [for (final s in scored) s.$2];
  }

  Future<List<AudioContribution>> _loadFeed(CuratedRssFeed feed) async {
    final now = _clock();
    final cached = _feedCache[feed.id];
    if (cached != null && now.difference(cached.fetchedAt) < feedCacheTtl) {
      return cached.items;
    }

    final res = await _http.get(
      Uri.parse(feed.url),
      headers: const {
        HttpHeaders.acceptHeader: 'application/rss+xml, application/xml, */*',
      },
      timeout: const Duration(seconds: 9),
      maxBytes: maxTopicResponseBytes,
    );
    if (res.statusCode == 403 || res.statusCode == 451) {
      throw TopicSearchException(
        TopicErrorKind.geoBlocked,
        '${feed.broadcaster} RSS geo-blocked (HTTP ${res.statusCode})',
        statusCode: res.statusCode,
      );
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw TopicSearchException(
        TopicErrorKind.network,
        '${feed.broadcaster} RSS HTTP ${res.statusCode}',
        statusCode: res.statusCode,
      );
    }

    final items = parseRssXml(res.body, feed: feed);
    _feedCache[feed.id] = _CachedFeedEntry(now, items);
    return items;
  }

  /// Safe pure-Dart RSS/XML parser. Strictly rejects `<!DOCTYPE` and `<!ENTITY`
  /// to prevent XXE and entity-expansion attacks without needing an external XML package.
  static List<AudioContribution> parseRssXml(
    String xml, {
    required CuratedRssFeed feed,
    int maxItems = 60,
  }) {
    final lower = asciiLower(xml); // same length as xml: offsets stay valid
    if (lower.contains('<!doctype') || lower.contains('<!entity')) {
      throw const TopicSearchException(
        TopicErrorKind.parse,
        'Rejected XML containing DOCTYPE or ENTITY declaration',
      );
    }

    // Extract channel-level fallback cover image before the first <item>.
    final firstItemIdx = _findOpenTag(lower, 'item', 0);
    final channelHeader = firstItemIdx >= 0
        ? xml.substring(0, firstItemIdx)
        : xml;
    final channelHeaderLower = firstItemIdx >= 0
        ? lower.substring(0, firstItemIdx)
        : lower;
    final channelCover = _extractCoverUrl(channelHeader, channelHeaderLower);

    final out = <AudioContribution>[];
    var cursor = firstItemIdx;
    while (cursor >= 0 && out.length < maxItems) {
      final startEnd = xml.indexOf('>', cursor);
      if (startEnd < 0) break;
      final closeIdx = _findCloseTag(lower, 'item', startEnd + 1);
      if (closeIdx < 0) break;
      final block = xml.substring(startEnd + 1, closeIdx);
      final blockLower = lower.substring(startEnd + 1, closeIdx);
      cursor = _findOpenTag(lower, 'item', closeIdx + 7);

      final item = _parseRssItem(
        block,
        blockLower,
        feed: feed,
        fallbackCover: channelCover,
      );
      if (item != null) out.add(item);
    }
    return out;
  }

  static AudioContribution? _parseRssItem(
    String block,
    String blockLower, {
    required CuratedRssFeed feed,
    required String fallbackCover,
  }) {
    final title = cleanLabelText(
      _decodeXmlEntities(
        _stripCdata(_extractTagText(block, blockLower, 'title')),
      ),
    );
    if (title.isEmpty) return null;

    final audioUrl = _extractEnclosureUrl(block, blockLower);
    if (audioUrl.isEmpty || !isSafeStreamUrl(audioUrl)) return null;

    final itunesSummary = _extractTagText(block, blockLower, 'itunes:summary');
    final rawSummary = itunesSummary.isNotEmpty
        ? itunesSummary
        : _extractTagText(block, blockLower, 'description');
    final summary = _stripHtmlAndCollapse(
      _decodeXmlEntities(_stripCdata(rawSummary)),
    );

    final rawPubDate = _decodeXmlEntities(
      _stripCdata(_extractTagText(block, blockLower, 'pubdate')),
    ).trim();
    final publishedAt = _parseRssDateToIso(rawPubDate);

    final rawDur = _decodeXmlEntities(
      _stripCdata(_extractTagText(block, blockLower, 'itunes:duration')),
    ).trim();
    final durationSec = _parseDurationString(rawDur);

    final rawLink = _decodeXmlEntities(
      _stripCdata(_extractTagText(block, blockLower, 'link')),
    ).trim();
    final webUrl = isSafeStreamUrl(rawLink) ? rawLink : '';

    final itemCover = _extractCoverUrl(block, blockLower);
    final coverUrl = itemCover.isNotEmpty ? itemCover : fallbackCover;

    final rawGuid = _decodeXmlEntities(
      _stripCdata(_extractTagText(block, blockLower, 'guid')),
    ).trim();
    final idSource = rawGuid.isNotEmpty ? rawGuid : audioUrl;
    final id = 'rss-${feed.id}-${_shortHash(idSource)}';

    return AudioContribution(
      id: id,
      title: title,
      broadcaster: feed.broadcaster,
      showTitle: feed.showTitle,
      summary: summary,
      publishedAt: publishedAt,
      durationSec: durationSec,
      language: feed.language,
      audioUrl: audioUrl,
      coverUrl: coverUrl,
      webUrl: webUrl,
      providerId: 'public_radio_rss',
    );
  }

  static int _findOpenTag(String lowerXml, String lowerTagName, int start) {
    final needle = '<$lowerTagName';
    var idx = start;
    while (true) {
      idx = lowerXml.indexOf(needle, idx);
      if (idx < 0) return -1;
      final after = idx + needle.length;
      if (after < lowerXml.length) {
        final ch = lowerXml.codeUnitAt(after);
        // Must be followed by whitespace, '>' or '/' (not e.g. <items>)
        if (ch == 0x3E || ch == 0x2F || ch <= 0x20) {
          return idx;
        }
      }
      idx = after;
    }
  }

  static int _findCloseTag(String lowerXml, String lowerTagName, int start) =>
      lowerXml.indexOf('</$lowerTagName>', start);

  static String _extractTagText(
    String block,
    String blockLower,
    String lowerTagName,
  ) {
    final openIdx = _findOpenTag(blockLower, lowerTagName, 0);
    if (openIdx < 0) return '';
    final gtIdx = block.indexOf('>', openIdx);
    if (gtIdx < 0) return '';
    // Self-closing tag
    if (gtIdx > openIdx && block.codeUnitAt(gtIdx - 1) == 0x2F) return '';
    final closeIdx = _findCloseTag(blockLower, lowerTagName, gtIdx + 1);
    if (closeIdx < 0) return '';
    return block.substring(gtIdx + 1, closeIdx);
  }

  static String _extractEnclosureUrl(String block, String blockLower) {
    final idx = _findOpenTag(blockLower, 'enclosure', 0);
    if (idx < 0) return '';
    final gt = block.indexOf('>', idx);
    if (gt < 0) return '';
    final tag = block.substring(idx, gt + 1);
    return _decodeXmlEntities(_extractAttribute(tag, 'url')).trim();
  }

  static String _extractCoverUrl(String block, String blockLower) {
    final itunesIdx = _findOpenTag(blockLower, 'itunes:image', 0);
    if (itunesIdx >= 0) {
      final gt = block.indexOf('>', itunesIdx);
      if (gt > itunesIdx) {
        final href = _decodeXmlEntities(
          _extractAttribute(block.substring(itunesIdx, gt + 1), 'href'),
        ).trim();
        if (isSafeStreamUrl(href)) return href;
      }
    }
    final mediaIdx = _findOpenTag(blockLower, 'media:thumbnail', 0);
    if (mediaIdx >= 0) {
      final gt = block.indexOf('>', mediaIdx);
      if (gt > mediaIdx) {
        final url = _decodeXmlEntities(
          _extractAttribute(block.substring(mediaIdx, gt + 1), 'url'),
        ).trim();
        if (isSafeStreamUrl(url)) return url;
      }
    }
    final imgText = _extractTagText(block, blockLower, 'image');
    if (imgText.isNotEmpty) {
      final url = _decodeXmlEntities(
        _stripCdata(_extractTagText(imgText, asciiLower(imgText), 'url')),
      ).trim();
      if (isSafeStreamUrl(url)) return url;
    }
    return '';
  }

  static String _extractAttribute(String tag, String attrName) {
    final re = RegExp(
      '(?:^|\\s)${RegExp.escape(attrName)}\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\')',
      caseSensitive: false,
    );
    final match = re.firstMatch(tag);
    if (match == null) return '';
    return match.group(1) ?? match.group(2) ?? '';
  }
}

/// Provider 3: Apple iTunes Podcast Episode Search API (API-key-free, international).
class ItunesPodcastProvider implements TopicSearchProvider {
  ItunesPodcastProvider({TopicHttpClient? http})
    : _http = http ?? const DefaultTopicHttpClient();

  final TopicHttpClient _http;

  @override
  String get providerId => 'itunes_podcasts';

  @override
  String get label => 'Podcasts (iTunes)';

  @override
  Set<String> get supportedLanguages => const {}; // All languages

  @override
  Set<String> get supportedBroadcasters => const {'Podcasts'};

  static String countryForLanguage(String lang) => switch (lang
      .trim()
      .toLowerCase()) {
    'de' => 'de',
    'fr' => 'fr',
    'es' => 'es',
    'it' => 'it',
    'pt' => 'pt',
    'nl' => 'nl',
    'pl' => 'pl',
    'en' => 'us',
    _ => 'us',
  };

  @override
  Future<List<AudioContribution>> search(TopicSearchQuery query) async {
    final q = query.query.trim();
    if (q.isEmpty) return const [];

    final country = countryForLanguage(query.normalizedLanguage);
    final uri = Uri.https('itunes.apple.com', '/search', {
      'media': 'podcast',
      'entity': 'podcastEpisode',
      'term': q,
      'country': country,
      'limit': '${query.limit.clamp(1, 30)}',
    });

    final res = await _http.get(
      uri,
      headers: const {HttpHeaders.acceptHeader: 'application/json'},
      timeout: const Duration(seconds: 10),
      maxBytes: maxTopicResponseBytes,
    );
    if (res.statusCode == 403 || res.statusCode == 451) {
      throw TopicSearchException(
        TopicErrorKind.geoBlocked,
        'iTunes Podcasts geo-blocked (HTTP ${res.statusCode})',
        statusCode: res.statusCode,
      );
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw TopicSearchException(
        TopicErrorKind.network,
        'iTunes Podcasts HTTP ${res.statusCode}',
        statusCode: res.statusCode,
      );
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(res.body);
    } on Object {
      throw const TopicSearchException(
        TopicErrorKind.parse,
        'Invalid JSON from iTunes Podcasts',
      );
    }
    if (decoded is! Map) {
      throw const TopicSearchException(
        TopicErrorKind.parse,
        'Unexpected iTunes Podcasts response shape',
      );
    }
    return parseResponse(
      Map<String, dynamic>.from(decoded),
      defaultLanguage: query.normalizedLanguage,
    );
  }

  /// Parses an iTunes podcastEpisode JSON payload into validated [AudioContribution] items.
  static List<AudioContribution> parseResponse(
    Map<String, dynamic> json, {
    String defaultLanguage = '',
  }) {
    final results = json['results'];
    if (results is! List) return const [];

    final out = <AudioContribution>[];
    for (final raw in results.take(maxProviderItems)) {
      if (raw is! Map) continue;
      final audioUrl = (_tStr(raw['episodeUrl']) ?? '').trim();
      final title = cleanLabelText('${raw['trackName'] ?? ''}');
      if (title.isEmpty || !isSafeStreamUrl(audioUrl)) continue;

      final showTitle = cleanLabelText('${raw['collectionName'] ?? ''}');
      final rawDesc =
          (_tStr(raw['description'])) ??
          (_tStr(raw['shortDescription'])) ??
          '';
      final summary = _stripHtmlAndCollapse(rawDesc);
      final publishedAt = _normalizeIsoDate(
        (_tStr(raw['releaseDate']) ?? '').trim(),
      );
      final rawMillis = raw['trackTimeMillis'];
      // huge or non-finite numbers (a 400-digit integer decodes to Infinity) never abort the parse
      final durationSec = rawMillis is num && rawMillis.isFinite && rawMillis > 0
          ? (rawMillis.clamp(0, maxDurationSeconds * 1000) / 1000).round()
          : (rawMillis is num && rawMillis > 0 ? maxDurationSeconds : 0);

      final rawCover =
          (_tStr(raw['artworkUrl160'])) ??
          (_tStr(raw['artworkUrl600'])) ??
          (_tStr(raw['artworkUrl60'])) ??
          '';
      final coverUrl = isSafeStreamUrl(rawCover.trim()) ? rawCover.trim() : '';

      final rawWeb =
          (_tStr(raw['trackViewUrl'])) ??
          (_tStr(raw['collectionViewUrl'])) ??
          '';
      final webUrl = isSafeStreamUrl(rawWeb.trim()) ? rawWeb.trim() : '';

      final trackId = '${raw['trackId'] ?? ''}'.trim();
      final guid = '${raw['episodeGuid'] ?? ''}'.trim();
      final idKey = trackId.isNotEmpty
          ? trackId
          : (guid.isNotEmpty ? _shortHash(guid) : _shortHash(audioUrl));

      out.add(
        AudioContribution(
          id: 'itunes-$idKey',
          title: title,
          broadcaster: 'Podcasts',
          showTitle: showTitle,
          summary: summary,
          publishedAt: publishedAt,
          durationSec: durationSec,
          language: defaultLanguage,
          audioUrl: audioUrl,
          coverUrl: coverUrl,
          webUrl: webUrl,
          providerId: 'itunes_podcasts',
        ),
      );
    }
    return out;
  }
}

class _CachedQueryEntry {
  const _CachedQueryEntry(this.fetchedAtMs, this.items);
  final int fetchedAtMs;
  final List<AudioContribution> items;
}

/// Orchestrates parallel searches across modular [TopicSearchProvider]s with
/// per-provider timeouts, non-fatal error classification, disk caching, deduplication,
/// language/broadcaster filtering, and relevance/newest sorting.
class TopicSearchAggregator {
  TopicSearchAggregator({
    List<TopicSearchProvider>? providers,
    this.cacheFilePath,
    this.queryCacheTtl = const Duration(minutes: 10),
    this.perProviderTimeout = const Duration(seconds: 10),
    DateTime Function()? clock,
  }) : providers =
           providers ??
           [
             ArdAudiothekProvider(),
             PublicRadioRssProvider(),
             ItunesPodcastProvider(),
           ],
       _clock = clock ?? DateTime.now;

  final List<TopicSearchProvider> providers;
  final String? cacheFilePath;
  final Duration queryCacheTtl;
  final Duration perProviderTimeout;
  final DateTime Function() _clock;

  final Map<String, _CachedQueryEntry> _memoryCache = {};
  bool _diskCacheLoaded = false;

  static const int _maxCachedQueries = 24;

  bool _providerMatches(TopicSearchProvider provider, TopicSearchQuery query) {
    final lang = query.normalizedLanguage;
    if (lang.isNotEmpty &&
        provider.supportedLanguages.isNotEmpty &&
        !provider.supportedLanguages.contains(lang)) {
      return false;
    }
    final bc = query.normalizedBroadcaster.toLowerCase();
    if (bc.isNotEmpty && bc != 'all') {
      final supported = provider.supportedBroadcasters
          .map((b) => b.toLowerCase())
          .toSet();
      if (!supported.contains(bc)) return false;
    }
    return true;
  }

  /// Searches matching providers in parallel, returning deduplicated, sorted results.
  Future<TopicSearchResult> search(
    TopicSearchQuery query, {
    bool forceRefresh = false,
  }) async {
    final trimmed = query.query.trim();
    if (trimmed.isEmpty) {
      return const TopicSearchResult();
    }

    _ensureDiskCacheLoaded();
    final nowMs = _clock().millisecondsSinceEpoch;

    if (!forceRefresh) {
      final cached = _memoryCache[query.cacheKey];
      if (cached != null) {
        final age = nowMs - cached.fetchedAtMs;
        if (age >= 0 && age < queryCacheTtl.inMilliseconds) {
          return TopicSearchResult(items: cached.items, fromCache: true);
        }
      }
    }

    final activeProviders = providers
        .where((p) => _providerMatches(p, query))
        .toList();
    if (activeProviders.isEmpty) {
      return const TopicSearchResult();
    }

    final errors = <TopicProviderError>[];
    final batches = await Future.wait(
      activeProviders.map((provider) async {
        try {
          return await provider.search(query).timeout(perProviderTimeout);
        } on TimeoutException {
          errors.add(
            TopicProviderError(
              providerId: provider.providerId,
              providerLabel: provider.label,
              kind: TopicErrorKind.timeout,
              message: 'Timed out',
            ),
          );
          return const <AudioContribution>[];
        } on TopicSearchException catch (e) {
          errors.add(
            TopicProviderError(
              providerId: provider.providerId,
              providerLabel: provider.label,
              kind: e.kind,
              message: e.message,
            ),
          );
          return const <AudioContribution>[];
        } on Object catch (e) {
          errors.add(
            TopicProviderError(
              providerId: provider.providerId,
              providerLabel: provider.label,
              kind: TopicErrorKind.network,
              message: '$e',
            ),
          );
          return const <AudioContribution>[];
        }
      }),
    );

    final deduped = <AudioContribution>[];
    final seenAudioUrls = <String>{};
    final seenTitleKeys = <String>{};
    for (final batch in batches) {
      for (final item in batch) {
        if (!isSafeStreamUrl(item.audioUrl)) continue;
        if (query.normalizedLanguage.isNotEmpty &&
            item.language.isNotEmpty &&
            item.language.toLowerCase() != query.normalizedLanguage) {
          continue;
        }
        if (query.normalizedBroadcaster.isNotEmpty &&
            !matchesBroadcasterFilter(item, query.normalizedBroadcaster)) {
          continue;
        }
        final urlKey = _canonicalUrlKey(item.audioUrl);
        final dateDay = item.publishedAt.length >= 10
            ? item.publishedAt.substring(0, 10)
            : '';
        final titleKey =
            '${normalizeSearchText(item.broadcaster)}|${normalizeSearchText(item.showTitle)}|$dateDay|${normalizeSearchText(item.title)}';
        if (!seenAudioUrls.add(urlKey)) continue;
        if (item.title.trim().isNotEmpty && !seenTitleKeys.add(titleKey)) {
          continue;
        }
        deduped.add(item);
      }
    }

    final tokens = query.normalizedQuery
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();

    if (query.sortMode == TopicSortMode.newest) {
      deduped.sort((a, b) {
        final da = a.publishedDate?.millisecondsSinceEpoch ?? 0;
        final db = b.publishedDate?.millisecondsSinceEpoch ?? 0;
        final cmp = db.compareTo(da);
        if (cmp != 0) return cmp;
        return scoreContributionMatch(
          b,
          tokens,
        ).compareTo(scoreContributionMatch(a, tokens));
      });
    } else {
      deduped.sort((a, b) {
        final sa = scoreContributionMatch(a, tokens);
        final sb = scoreContributionMatch(b, tokens);
        final cmp = sb.compareTo(sa);
        if (cmp != 0) return cmp;
        final da = a.publishedDate?.millisecondsSinceEpoch ?? 0;
        final db = b.publishedDate?.millisecondsSinceEpoch ?? 0;
        return db.compareTo(da);
      });
    }

    final limited = deduped.length > query.limit
        ? deduped.sublist(0, query.limit)
        : deduped;

    // Cache only clean, complete results so partial failures are never hidden for 10 min.
    if (errors.isEmpty) {
      _memoryCache[query.cacheKey] = _CachedQueryEntry(nowMs, limited);
      _pruneMemoryCache();
      _saveDiskCache();
    }

    return TopicSearchResult(
      items: List.unmodifiable(limited),
      errors: List.unmodifiable(errors),
      fromCache: false,
    );
  }

  void _pruneMemoryCache() {
    if (_memoryCache.length <= _maxCachedQueries) return;
    final entries = _memoryCache.entries.toList()
      ..sort((a, b) => a.value.fetchedAtMs.compareTo(b.value.fetchedAtMs));
    final removeCount = _memoryCache.length - _maxCachedQueries;
    for (var i = 0; i < removeCount; i++) {
      _memoryCache.remove(entries[i].key);
    }
  }

  void _ensureDiskCacheLoaded() {
    if (_diskCacheLoaded) return;
    _diskCacheLoaded = true;
    final path = cacheFilePath;
    if (path == null || path.isEmpty) return;
    try {
      final raw = readRegularNoFollow(path, maxBytes: 4 * 1024 * 1024);
      if (raw.trim().isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final queries = decoded['queries'];
      if (queries is! Map) return;
      final nowMs = _clock().millisecondsSinceEpoch;
      queries.forEach((key, value) {
        if (key is! String || value is! Map) return;
        final ts = _tInt(value['fetchedAtMs']);
        final age = nowMs - ts;
        if (ts <= 0 || age < 0 || age >= queryCacheTtl.inMilliseconds) return;
        final rawItems = value['items'];
        if (rawItems is! List) return;
        final parsed = <AudioContribution>[];
        for (final entry in rawItems) {
          if (entry is Map) {
            final c = AudioContribution.fromJson(
              Map<String, dynamic>.from(entry),
            );
            if (c != null) parsed.add(c);
          }
        }
        _memoryCache[key] = _CachedQueryEntry(ts, parsed);
      });
    } on Object {
      // Missing or corrupt cache is harmless.
    }
  }

  void _saveDiskCache() {
    final path = cacheFilePath;
    if (path == null || path.isEmpty) return;
    try {
      makePrivateFolder(File(path).parent.path);
      final encodedQueries = <String, dynamic>{};
      _memoryCache.forEach((key, entry) {
        encodedQueries[key] = {
          'fetchedAtMs': entry.fetchedAtMs,
          'items': [for (final c in entry.items) c.toJson()],
        };
      });
      final payload = jsonEncode({'version': 1, 'queries': encodedQueries});
      withFileLock('$path.lock', () {
        atomicPrivateWrite(path, payload);
      });
    } on Object {
      // Cache write failure is non-fatal.
    }
  }
}

/// Computes a weighted keyword relevance score across title, show, summary, and broadcaster.
double scoreContributionMatch(AudioContribution item, List<String> tokens) {
  if (tokens.isEmpty) return 1.0;
  final normTitle = normalizeSearchText(item.title);
  final normShow = normalizeSearchText(item.showTitle);
  final normSummary = normalizeSearchText(item.summary);
  final normBroadcaster = normalizeSearchText(item.broadcaster);

  var score = 0.0;
  var matchedTokens = 0;
  for (final token in tokens) {
    var tokenHit = false;
    if (normTitle.contains(token)) {
      score += 3.0;
      if (normTitle.startsWith(token)) score += 1.0;
      tokenHit = true;
    }
    if (normShow.contains(token)) {
      score += 2.0;
      tokenHit = true;
    }
    if (normBroadcaster.contains(token)) {
      score += 1.5;
      tokenHit = true;
    }
    if (normSummary.contains(token)) {
      score += 1.0;
      tokenHit = true;
    }
    if (tokenHit) matchedTokens++;
  }
  if (matchedTokens == 0) return 0.0;
  // Bonus when every token matches.
  if (matchedTokens == tokens.length) {
    score += 2.0;
  } else {
    // Partial multi-token match gets scaled down.
    score *= matchedTokens / tokens.length;
  }
  return score;
}

const Set<String> _trackingQueryParams = {
  'utm_source',
  'utm_medium',
  'utm_campaign',
  'utm_term',
  'utm_content',
  'utm',
  'refid',
  'fbclid',
  'gclid',
  'dest-id',
  'etag',
};

String _canonicalUrlKey(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return url.trim().toLowerCase();
  final keptParams = <String, String>{};
  uri.queryParameters.forEach((k, v) {
    final lk = k.toLowerCase();
    if (!_trackingQueryParams.contains(lk) && !lk.startsWith('utm_')) {
      keptParams[k] = v;
    }
  });
  if (keptParams.isEmpty) {
    return '${uri.host.toLowerCase()}${uri.path}';
  }
  final sortedKeys = keptParams.keys.toList()..sort();
  final query = [for (final k in sortedKeys) '$k=${keptParams[k]}'].join('&');
  return '${uri.host.toLowerCase()}${uri.path}?$query';
}

String _shortHash(String input) {
  var h = 0x811c9dc5;
  for (var i = 0; i < input.length; i++) {
    h = ((h ^ input.codeUnitAt(i)) * 0x01000193) & 0xffffffff;
  }
  return h.toRadixString(16).padLeft(8, '0');
}

String _stripCdata(String raw) {
  final trimmed = raw.trim();
  if (trimmed.startsWith('<![CDATA[') && trimmed.endsWith(']]>')) {
    return trimmed.substring(9, trimmed.length - 3);
  }
  return raw;
}

String _stripHtmlAndCollapse(String raw, {int maxChars = maxSummaryLength}) {
  if (raw.isEmpty) return '';
  final noTags = raw.replaceAll(RegExp(r'<[^>]*>'), ' ');
  // one line: control characters and whitespace runs become single spaces
  final decoded = _decodeXmlEntities(noTags);
  final cleaned = cleanLabelText(decoded, maxLength: decoded.length + 1);
  if (cleaned.length <= maxChars) return cleaned;
  // cut without splitting a surrogate pair (emoji)
  return '${cleanLabelText(cleaned, maxLength: maxChars - 1)}…';
}

bool _isValidUnicodeScalar(int? code) =>
    code != null &&
    code > 0 &&
    code <= 0x10ffff &&
    !(code >= 0xD800 && code <= 0xDFFF);

String _decodeXmlEntities(String input) {
  if (!input.contains('&')) return input;
  var out = input
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&#39;', "'")
      .replaceAll('&nbsp;', ' ');
  out = out.replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
    final code = int.tryParse(m.group(1)!, radix: 16);
    return _isValidUnicodeScalar(code) ? String.fromCharCode(code!) : '';
  });
  out = out.replaceAllMapped(RegExp(r'&#([0-9]+);'), (m) {
    final code = int.tryParse(m.group(1)!);
    return _isValidUnicodeScalar(code) ? String.fromCharCode(code!) : '';
  });
  // Decode &amp; last so double-encoded entities don't turn into tags/entities unexpectedly.
  return out.replaceAll('&amp;', '&');
}

String _normalizeIsoDate(String raw) {
  if (raw.isEmpty) return '';
  final dt = DateTime.tryParse(raw);
  if (dt == null) return '';
  return dt.toUtc().toIso8601String();
}

const Map<String, int> _rfcMonths = {
  'jan': 1,
  'feb': 2,
  'mar': 3,
  'apr': 4,
  'may': 5,
  'jun': 6,
  'jul': 7,
  'aug': 8,
  'sep': 9,
  'oct': 10,
  'nov': 11,
  'dec': 12,
};

/// Parses RFC-2822 (`Tue, 01 Dec 2026 06:00:00 +0100`) or ISO-8601 RSS dates to ISO-8601 UTC.
String _parseRssDateToIso(String raw) {
  if (raw.isEmpty) return '';
  final iso = DateTime.tryParse(raw);
  if (iso != null) return iso.toUtc().toIso8601String();

  final re = RegExp(
    r'^(?:[A-Za-z]{3},\s*)?(\d{1,2})\s+([A-Za-z]{3})\s+(\d{4})\s+(\d{2}):(\d{2})(?::(\d{2}))?\s*([+-]\d{4}|GMT|UTC|Z)?',
  );
  final m = re.firstMatch(raw);
  if (m == null) return '';
  final day = int.tryParse(m.group(1)!) ?? 1;
  final month = _rfcMonths[m.group(2)!.toLowerCase()];
  final year = int.tryParse(m.group(3)!) ?? 1970;
  final hour = int.tryParse(m.group(4)!) ?? 0;
  final minute = int.tryParse(m.group(5)!) ?? 0;
  final second = int.tryParse(m.group(6) ?? '0') ?? 0;
  if (month == null) return '';

  var dt = DateTime.utc(year, month, day, hour, minute, second);
  final tz = m.group(7);
  if (tz != null && (tz.startsWith('+') || tz.startsWith('-'))) {
    final sign = tz.startsWith('-') ? -1 : 1;
    final tzH = int.tryParse(tz.substring(1, 3)) ?? 0;
    final tzM = int.tryParse(tz.substring(3, 5)) ?? 0;
    dt = dt.subtract(Duration(minutes: sign * (tzH * 60 + tzM)));
  }
  return dt.toIso8601String();
}

int _parseDurationString(String raw) {
  if (raw.isEmpty) return 0;
  final direct = int.tryParse(raw);
  if (direct != null) return direct.clamp(0, maxDurationSeconds);
  final parts = raw.split(':').map((e) => int.tryParse(e.trim())).toList();
  if (parts.any((e) => e == null)) return 0;
  if (parts.length == 2) {
    return (parts[0]! * 60 + parts[1]!).clamp(0, 86400 * 7);
  }
  if (parts.length == 3) {
    return (parts[0]! * 3600 + parts[1]! * 60 + parts[2]!).clamp(0, 86400 * 7);
  }
  return 0;
}
