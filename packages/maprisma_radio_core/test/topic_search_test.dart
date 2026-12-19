import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

class _StubTopicHttpClient implements TopicHttpClient {
  _StubTopicHttpClient({this.onGet, this.onPost});

  final Future<TopicHttpResponse> Function(Uri uri)? onGet;
  final Future<TopicHttpResponse> Function(Uri uri, String body)? onPost;
  int getCalls = 0;
  int postCalls = 0;

  @override
  Future<TopicHttpResponse> get(
    Uri uri, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 10),
    int maxBytes = maxTopicResponseBytes,
  }) async {
    getCalls++;
    if (onGet == null) {
      return const TopicHttpResponse(statusCode: 404, body: '');
    }
    return onGet!(uri);
  }

  @override
  Future<TopicHttpResponse> postJson(
    Uri uri, {
    required String body,
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 10),
    int maxBytes = maxTopicResponseBytes,
  }) async {
    postCalls++;
    if (onPost == null) {
      return const TopicHttpResponse(statusCode: 404, body: '');
    }
    return onPost!(uri, body);
  }
}

class _FakeProvider implements TopicSearchProvider {
  _FakeProvider({
    required this.providerId,
    required this.label,
    required this.supportedLanguages,
    required this.supportedBroadcasters,
    required this.handler,
  });

  @override
  final String providerId;
  @override
  final String label;
  @override
  final Set<String> supportedLanguages;
  @override
  final Set<String> supportedBroadcasters;
  final Future<List<AudioContribution>> Function(TopicSearchQuery query)
  handler;
  int calls = 0;

  @override
  Future<List<AudioContribution>> search(TopicSearchQuery query) {
    calls++;
    return handler(query);
  }
}

void main() {
  group('AudioContribution & URL helpers', () {
    test('isSafeHttpsUrl allows public HTTPS and blocks HTTP/local/file', () {
      expect(isSafeHttpsUrl('https://www.deutschlandfunk.de/test'), isTrue);
      expect(isSafeHttpsUrl('http://www.deutschlandfunk.de/test'), isFalse);
      expect(isSafeHttpsUrl('https://127.0.0.1/test'), isFalse);
      expect(isSafeHttpsUrl('https://localhost/test'), isFalse);
      expect(isSafeHttpsUrl('file:///etc/passwd'), isFalse);
    });

    test('formatDurationSeconds formats mm:ss and h:mm:ss', () {
      expect(formatDurationSeconds(0), '0:00');
      expect(formatDurationSeconds(65), '1:05');
      expect(formatDurationSeconds(1305), '21:45');
      expect(formatDurationSeconds(3665), '1:01:05');
    });

    test('toJson / fromJson round-trips and filters unsafe URLs', () {
      const item = AudioContribution(
        id: 'ard-42',
        title: 'Klimawandel in Europa',
        broadcaster: 'Dlf',
        showTitle: 'Der Tag',
        summary: 'Ein Bericht über Extremwetter.',
        publishedAt: '2026-11-30T10:00:00.000Z',
        durationSec: 1240,
        language: 'de',
        audioUrl: 'https://podcast-mp3.dradio.de/clip.mp3',
        coverUrl: 'https://www.deutschlandfunk.de/cover.jpg',
        webUrl: 'https://www.deutschlandfunk.de/episode-42',
        providerId: 'ard_audiothek',
      );
      final parsed = AudioContribution.fromJson(item.toJson());
      expect(parsed, isNotNull);
      expect(parsed!.id, item.id);
      expect(parsed.title, item.title);
      expect(parsed.broadcaster, 'Dlf');
      expect(parsed.durationSec, 1240);
      expect(parsed.webUrl, item.webUrl);

      final station = parsed.toStation();
      expect(station.uuid, 'topic-ard-42');
      expect(station.name, item.title);
      expect(station.streamUrl, item.audioUrl);
      expect(station.homepage, item.webUrl);

      // Unsafe audioUrl is rejected
      expect(
        AudioContribution.fromJson({
          ...item.toJson(),
          'audioUrl': 'file:///etc/passwd',
        }),
        isNull,
      );
      expect(
        AudioContribution.fromJson({
          ...item.toJson(),
          'audioUrl': 'http://127.0.0.1/evil.mp3',
        }),
        isNull,
      );

      // Unsafe coverUrl/webUrl are stripped cleanly
      final sanitized = AudioContribution.fromJson({
        ...item.toJson(),
        'coverUrl': 'javascript:alert(1)',
        'webUrl': 'http://192.168.1.1/admin',
      });
      expect(sanitized, isNotNull);
      expect(sanitized!.coverUrl, isEmpty);
      expect(sanitized.webUrl, isEmpty);
    });
  });

  group('ArdAudiothekProvider', () {
    test(
      'parses GraphQL nodes, resolves {width} covers, and separates Dlf vs ARD',
      () async {
        final payload = {
          'data': {
            'search': {
              'items': {
                'nodes': [
                  {
                    'id': '101',
                    'title': 'Klima-Gipfel Analyse',
                    'summary': '<p>Wichtige &amp; aktuelle Debatte.</p>',
                    'duration': 1305,
                    'publishDate': '2026-11-23T10:59:02+01:00',
                    'sharingUrl': 'https://www.ardsounds.de/episode/101',
                    'image': {
                      'url1X1':
                          'https://api.ardmediathek.de/img/101?w={width}&q=80',
                    },
                    'programSet': {
                      'title': 'hr INFO Das Thema',
                      'publicationService': {'title': 'hr INFO'},
                    },
                    'audios': [
                      {
                        'url': 'https://swr-dl.ard-mcdn.de/ep101.mp3',
                        'downloadUrl': null,
                        'mimeType': 'audio/mp3',
                      },
                    ],
                  },
                  {
                    'id': '102',
                    'title': 'KI im Labor',
                    'summary': 'Forschung heute',
                    'duration': 900,
                    'publishDate': '2026-11-24T08:00:00Z',
                    'sharingUrl': 'https://www.deutschlandfunk.de/ki',
                    'image': {'url1X1': ''},
                    'programSet': {
                      'title': 'Forschung aktuell',
                      'publicationService': {'title': 'Deutschlandfunk Kultur'},
                    },
                    'audios': [
                      {
                        'url': 'file:///etc/passwd',
                        'downloadUrl': 'https://podcast-mp3.dradio.de/ep102.mp3',
                        'mimeType': 'audio/mp3',
                      },
                    ],
                  },
                  {
                    'id': '103',
                    'title': 'Unsafe Only',
                    'audios': [
                      {'url': 'http://127.0.0.1/local.mp3'},
                    ],
                  },
                ],
              },
            },
          },
        };

        final http = _StubTopicHttpClient(
          onPost: (uri, body) async {
            expect(uri, ArdAudiothekProvider.endpoint);
            return TopicHttpResponse(
              statusCode: 200,
              body: jsonEncode(payload),
            );
          },
        );
        final provider = ArdAudiothekProvider(http: http);
        final items = await provider.search(
          const TopicSearchQuery(query: 'Klima'),
        );

        expect(items.length, 2);
        expect(items[0].id, 'ard-101');
        expect(items[0].broadcaster, 'hr INFO');
        expect(items[0].showTitle, 'hr INFO Das Thema');
        expect(items[0].summary, 'Wichtige & aktuelle Debatte.');
        expect(
          items[0].coverUrl,
          'https://api.ardmediathek.de/img/101?w=256&q=80',
        );
        expect(matchesBroadcasterFilter(items[0], 'ARD'), isTrue);
        expect(matchesBroadcasterFilter(items[0], 'Dlf'), isFalse);

        expect(items[1].id, 'ard-102');
        expect(items[1].broadcaster, 'Dlf Kultur');
        expect(items[1].audioUrl, 'https://podcast-mp3.dradio.de/ep102.mp3');
        expect(matchesBroadcasterFilter(items[1], 'Dlf'), isTrue);
        expect(matchesBroadcasterFilter(items[1], 'ARD'), isFalse);
      },
    );

    test('maps HTTP 451 to geoBlocked exception', () async {
      final http = _StubTopicHttpClient(
        onPost: (_, _) async =>
            const TopicHttpResponse(statusCode: 451, body: 'Blocked'),
      );
      final provider = ArdAudiothekProvider(http: http);
      await expectLater(
        () => provider.search(const TopicSearchQuery(query: 'Klima')),
        throwsA(
          isA<TopicSearchException>().having(
            (e) => e.kind,
            'kind',
            TopicErrorKind.geoBlocked,
          ),
        ),
      );
    });
  });

  group('PublicRadioRssProvider', () {
    const sampleFeed = CuratedRssFeed(
      id: 'dlf-der-tag',
      broadcaster: 'Dlf',
      broadcasterGroup: 'Dlf',
      showTitle: 'Der Tag',
      language: 'de',
      url: 'https://www.deutschlandfunk.de/podcast-104.xml',
    );

    test('curatedPublicRadioFeeds ships all 16 HTTPS feeds', () {
      expect(curatedPublicRadioFeeds.length, 16);
      for (final f in curatedPublicRadioFeeds) {
        expect(isSafeHttpsUrl(f.url), isTrue, reason: 'Feed URL: ${f.url}');
      }
    });

    test(
      'parses RSS XML with CDATA, entities, RFC-2822 dates, and durations',
      () {
        const xml = '''
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
  <channel>
    <title>Der Tag</title>
    <itunes:image href="https://www.deutschlandfunk.de/channel-cover.jpg" />
    <item>
      <guid>ep-1</guid>
      <title><![CDATA[Klimaschutz &amp; Energie: Neue Wege]]></title>
      <description><![CDATA[<p>Ein <b>Report</b> &#8211; live aus Berlin.</p>]]></description>
      <pubDate>Tue, 01 Dec 2026 06:00:00 +0100</pubDate>
      <itunes:duration>21:45</itunes:duration>
      <link>https://www.deutschlandfunk.de/klimaschutz-100.html</link>
      <enclosure type="audio/mpeg" length="12345" url="https://podcast-mp3.dradio.de/klima.mp3?a=1&amp;b=2" />
    </item>
    <item>
      <guid>ep-unsafe</guid>
      <title>Unsafe Episode</title>
      <enclosure url="http://127.0.0.1/local.mp3" type="audio/mpeg" />
    </item>
  </channel>
</rss>
''';
        final items = PublicRadioRssProvider.parseRssXml(xml, feed: sampleFeed);
        expect(items.length, 1);
        final item = items.first;
        expect(item.title, 'Klimaschutz & Energie: Neue Wege');
        expect(item.summary, 'Ein Report – live aus Berlin.');
        expect(item.durationSec, 21 * 60 + 45);
        expect(item.publishedAt, '2026-12-01T05:00:00.000Z');
        expect(item.audioUrl, 'https://podcast-mp3.dradio.de/klima.mp3?a=1&b=2');
        expect(item.coverUrl, 'https://www.deutschlandfunk.de/channel-cover.jpg');
        expect(
          item.webUrl,
          'https://www.deutschlandfunk.de/klimaschutz-100.html',
        );
      },
    );

    test('refuses XML with DOCTYPE or ENTITY declarations (XXE guard)', () {
      const xxeDoctype = '''
<?xml version="1.0"?>
<!DOCTYPE foo [ <!ENTITY xxe SYSTEM "file:///etc/passwd"> ]>
<rss><channel><item><title>&xxe;</title></item></channel></rss>
''';
      expect(
        () => PublicRadioRssProvider.parseRssXml(xxeDoctype, feed: sampleFeed),
        throwsA(
          isA<TopicSearchException>().having(
            (e) => e.kind,
            'kind',
            TopicErrorKind.parse,
          ),
        ),
      );

      const entityOnly = '<?xml version="1.0"?><!entity lol "lol"><rss/>';
      expect(
        () => PublicRadioRssProvider.parseRssXml(entityOnly, feed: sampleFeed),
        throwsA(isA<TopicSearchException>()),
      );
    });

    test('caches fetched RSS feeds for 15 minutes and filters by language', () async {
      var now = DateTime.utc(2026, 12, 1, 12, 0, 0);
      const xml = '''
<rss><channel><item>
  <title>Klima Update</title>
  <description>Wetter und Klima</description>
  <enclosure url="https://podcast-mp3.dradio.de/klima.mp3" type="audio/mpeg" />
</item></channel></rss>
''';
      final http = _StubTopicHttpClient(
        onGet: (_) async => const TopicHttpResponse(statusCode: 200, body: xml),
      );
      final provider = PublicRadioRssProvider(
        http: http,
        feeds: const [sampleFeed],
        clock: () => now,
      );

      final first = await provider.search(
        const TopicSearchQuery(query: 'Klima', language: 'de'),
      );
      expect(first.length, 1);
      expect(http.getCalls, 1);

      // Within 15-min TTL -> uses cache
      now = now.add(const Duration(minutes: 10));
      final second = await provider.search(
        const TopicSearchQuery(query: 'Klima', language: 'de'),
      );
      expect(second.length, 1);
      expect(http.getCalls, 1);

      // Past 15-min TTL -> re-fetches
      now = now.add(const Duration(minutes: 6));
      await provider.search(
        const TopicSearchQuery(query: 'Klima', language: 'de'),
      );
      expect(http.getCalls, 2);

      // Non-matching language skips feed without HTTP call
      final fr = await provider.search(
        const TopicSearchQuery(query: 'Klima', language: 'fr'),
      );
      expect(fr, isEmpty);
      expect(http.getCalls, 2);
    });

    test('rejects lone UTF-16 surrogate entities and truncates long summaries', () {
      final longText = 'word ' * 120;
      final xml = '''
<rss><channel><item>
  <title>Safe &#xD800; Title</title>
  <description>$longText</description>
  <enclosure url="https://cdn.example.com/safe.mp3" type="audio/mpeg" />
</item></channel></rss>
''';
      final items = PublicRadioRssProvider.parseRssXml(xml, feed: sampleFeed);
      expect(items.length, 1);
      expect(items.first.title, 'Safe Title');
      expect(items.first.summary.length, lessThanOrEqualTo(400));
    });
  });

  group('ItunesPodcastProvider', () {
    test('maps languages to country and parses podcast episodes', () async {
      expect(ItunesPodcastProvider.countryForLanguage('de'), 'de');
      expect(ItunesPodcastProvider.countryForLanguage('fr'), 'fr');
      expect(ItunesPodcastProvider.countryForLanguage('en'), 'us');
      expect(ItunesPodcastProvider.countryForLanguage(''), 'us');

      Uri? requestedUri;
      final http = _StubTopicHttpClient(
        onGet: (uri) async {
          requestedUri = uri;
          return TopicHttpResponse(
            statusCode: 200,
            body: jsonEncode({
              'results': [
                {
                  'trackId': 9988,
                  'trackName': 'Science Weekly: Quantum Leap',
                  'collectionName': 'Science Weekly',
                  'releaseDate': '2026-11-28T12:00:00Z',
                  'trackTimeMillis': 1800000,
                  'description': '<p>Exploring quantum physics.</p>',
                  'artworkUrl160': 'https://example.com/art160.jpg',
                  'trackViewUrl': 'https://podcasts.apple.com/episode/9988',
                  'episodeUrl': 'https://cdn.example.com/ep9988.mp3',
                },
                {
                  'trackId': 9989,
                  'trackName': 'Bad Local Episode',
                  'episodeUrl': 'http://localhost:8080/bad.mp3',
                },
              ],
            }),
          );
        },
      );

      final provider = ItunesPodcastProvider(http: http);
      final items = await provider.search(
        const TopicSearchQuery(query: 'Science', language: 'en'),
      );

      expect(requestedUri?.queryParameters['country'], 'us');
      expect(requestedUri?.queryParameters['entity'], 'podcastEpisode');
      expect(items.length, 1);
      expect(items.first.id, 'itunes-9988');
      expect(items.first.broadcaster, 'Podcasts');
      expect(items.first.showTitle, 'Science Weekly');
      expect(items.first.durationSec, 1800);
      expect(items.first.summary, 'Exploring quantum physics.');
      expect(items.first.coverUrl, 'https://example.com/art160.jpg');
    });
  });

  group('TopicSearchAggregator', () {
    test(
      'deduplicates, filters, sorts by relevance/newest, caches to disk, and surfaces non-fatal errors',
      () async {
        final tmp = Directory.systemTemp.createTempSync('maprisma-topic-agg-');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final cachePath = p.join(tmp.path, 'topic_cache.json');
        var now = DateTime.utc(2026, 12, 1, 14, 0, 0);

        const olderExact = AudioContribution(
          id: 'p1-1',
          title: 'Klima Politik heute',
          broadcaster: 'Dlf',
          showTitle: 'Der Tag',
          summary: 'Diskussion zur Klimapolitik',
          publishedAt: '2026-11-20T10:00:00Z',
          durationSec: 600,
          language: 'de',
          audioUrl: 'https://cdn.example.com/shared.mp3?utm=1',
          providerId: 'p1',
        );
        const dupByUrl = AudioContribution(
          id: 'p2-1',
          title: 'Klima Politik heute (Dup)',
          broadcaster: 'Dlf',
          publishedAt: '2026-11-20T10:00:00Z',
          durationSec: 600,
          language: 'de',
          audioUrl: 'https://cdn.example.com/shared.mp3?utm=2',
          providerId: 'p2',
        );
        const newerBodyMatch = AudioContribution(
          id: 'p1-2',
          title: 'Abendjournal Spezial',
          broadcaster: 'ORF',
          showTitle: 'Ö1',
          summary: 'Bericht über Klima in den Alpen',
          publishedAt: '2026-12-01T09:00:00Z',
          durationSec: 900,
          language: 'de',
          audioUrl: 'https://cdn.example.com/orf.mp3',
          providerId: 'p1',
        );

        final pGood = _FakeProvider(
          providerId: 'p1',
          label: 'Good Source',
          supportedLanguages: const {'de'},
          supportedBroadcasters: const {'Dlf', 'ORF'},
          handler: (_) async => [olderExact, dupByUrl, newerBodyMatch],
        );
        final pGeo = _FakeProvider(
          providerId: 'pGeo',
          label: 'Geo Source',
          supportedLanguages: const {'de'},
          supportedBroadcasters: const {'Dlf', 'ORF'},
          handler: (_) async => throw const TopicSearchException(
            TopicErrorKind.geoBlocked,
            'Geo blocked',
            statusCode: 451,
          ),
        );
        final pTimeout = _FakeProvider(
          providerId: 'pSlow',
          label: 'Slow Source',
          supportedLanguages: const {'de'},
          supportedBroadcasters: const {'Dlf', 'ORF'},
          handler: (_) async {
            await Future<void>.delayed(const Duration(milliseconds: 120));
            return const [];
          },
        );

        final agg = TopicSearchAggregator(
          providers: [pGood, pGeo, pTimeout],
          cacheFilePath: cachePath,
          perProviderTimeout: const Duration(milliseconds: 40),
          clock: () => now,
        );

        // Relevance sort: title match (olderExact) comes before summary-only match (newerBodyMatch)
        final rel = await agg.search(
          const TopicSearchQuery(
            query: 'Klima',
            language: 'de',
            sortMode: TopicSortMode.relevance,
          ),
        );
        expect(rel.fromCache, isFalse);
        expect(rel.items.map((e) => e.id).toList(), ['p1-1', 'p1-2']);
        expect(rel.errors.length, 2);
        expect(
          rel.errors.map((e) => e.kind),
          unorderedEquals([TopicErrorKind.geoBlocked, TopicErrorKind.timeout]),
        );

        // Newest sort: newerBodyMatch comes first
        final newest = await agg.search(
          const TopicSearchQuery(
            query: 'Klima',
            language: 'de',
            sortMode: TopicSortMode.newest,
          ),
        );
        expect(newest.items.map((e) => e.id).toList(), ['p1-2', 'p1-1']);

        // Partial-error results must NOT be cached so retries recover cleanly.
        expect(File(cachePath).existsSync(), isFalse);

        // Clean search without errors populates disk cache and hits on reload.
        final aggClean = TopicSearchAggregator(
          providers: [pGood],
          cacheFilePath: cachePath,
          clock: () => now,
        );
        final cleanFirst = await aggClean.search(
          const TopicSearchQuery(
            query: 'Klima',
            language: 'de',
            sortMode: TopicSortMode.relevance,
          ),
        );
        expect(cleanFirst.fromCache, isFalse);
        expect(cleanFirst.items.map((e) => e.id).toList(), ['p1-1', 'p1-2']);

        // Disk cache hit from a brand-new aggregator instance within 10-min TTL
        final aggReloaded = TopicSearchAggregator(
          providers: [pGood],
          cacheFilePath: cachePath,
          clock: () => now.add(const Duration(minutes: 5)),
        );
        final callsBefore = pGood.calls;
        final cached = await aggReloaded.search(
          const TopicSearchQuery(
            query: 'Klima',
            language: 'de',
            sortMode: TopicSortMode.relevance,
          ),
        );
        expect(cached.fromCache, isTrue);
        expect(cached.items.map((e) => e.id).toList(), ['p1-1', 'p1-2']);
        expect(pGood.calls, callsBefore);

        // forceRefresh bypasses cache
        final refreshed = await aggReloaded.search(
          const TopicSearchQuery(
            query: 'Klima',
            language: 'de',
            sortMode: TopicSortMode.relevance,
          ),
          forceRefresh: true,
        );
        expect(refreshed.fromCache, isFalse);
        expect(pGood.calls, callsBefore + 1);

        // Broadcaster filter
        final orfOnly = await aggReloaded.search(
          const TopicSearchQuery(
            query: 'Klima',
            language: 'de',
            broadcaster: 'ORF',
          ),
        );
        expect(orfOnly.items.map((e) => e.id).toList(), ['p1-2']);

        // Distinct identifying query params (?id=1 vs ?id=2) must NOT collide in dedup
        final pParams = _FakeProvider(
          providerId: 'params',
          label: 'Param Source',
          supportedLanguages: const {'en'},
          supportedBroadcasters: const {'Podcasts'},
          handler: (_) async => const [
            AudioContribution(
              id: 'q1',
              title: 'Episode 1',
              broadcaster: 'Podcasts',
              showTitle: 'Show A',
              publishedAt: '2026-12-01T10:00:00Z',
              language: 'en',
              audioUrl: 'https://cdn.example.com/play.php?id=1',
              providerId: 'params',
            ),
            AudioContribution(
              id: 'q2',
              title: 'Episode 1',
              broadcaster: 'Podcasts',
              showTitle: 'Show B',
              publishedAt: '2026-12-01T10:00:00Z',
              language: 'en',
              audioUrl: 'https://cdn.example.com/play.php?id=2',
              providerId: 'params',
            ),
          ],
        );
        final aggParams = TopicSearchAggregator(providers: [pParams]);
        final paramRes = await aggParams.search(
          const TopicSearchQuery(query: 'Episode', language: 'en'),
        );
        expect(paramRes.items.length, 2);
      },
    );
  });

  group('TopicQueueStore & On-Demand playback helpers', () {
    test('persists add, dedup, cap, nextAfter, remove, and clear', () {
      final tmp = Directory.systemTemp.createTempSync('maprisma-topic-queue-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final path = p.join(tmp.path, 'topic_queue.json');
      final store = TopicQueueStore(path, maxItems: 3);

      AudioContribution make(int n) => AudioContribution(
        id: 'ep-$n',
        title: 'Episode $n',
        broadcaster: 'Dlf',
        audioUrl: 'https://cdn.example.com/ep-$n.mp3',
        providerId: 'test',
      );

      final a = make(1);
      final b = make(2);
      final c = make(3);
      final d = make(4);

      expect(store.add(a), isTrue);
      expect(store.add(a), isFalse); // duplicate id
      expect(
        store.add(
          AudioContribution(
            id: 'ep-dup-url',
            title: 'Dup URL',
            broadcaster: 'Dlf',
            audioUrl: a.audioUrl,
            providerId: 'test',
          ),
        ),
        isFalse,
      );
      expect(store.add(b), isTrue);
      expect(store.add(c), isTrue);
      expect(store.nextAfter(a.id)?.id, b.id);
      expect(store.nextAfter(b.id)?.id, c.id);
      expect(store.nextAfter(c.id), isNull);

      // Adding 4th trims oldest (a) when maxItems == 3
      expect(store.add(d), isTrue);
      expect(store.items.map((e) => e.id).toList(), ['ep-2', 'ep-3', 'ep-4']);

      // Reload from disk
      final reloaded = TopicQueueStore(path, maxItems: 3)..load();
      expect(reloaded.items.map((e) => e.id).toList(), ['ep-2', 'ep-3', 'ep-4']);
      expect(reloaded.remove('ep-3'), isTrue);
      expect(reloaded.contains('ep-3'), isFalse);

      reloaded.clear();
      expect(reloaded.isEmpty, isTrue);

      // previousBefore, reorder, clearWithSnapshot, restoreAll
      reloaded.add(a);
      reloaded.add(b);
      reloaded.add(c);
      expect(reloaded.previousBefore(a.id), isNull);
      expect(reloaded.previousBefore(b.id)?.id, a.id);
      expect(reloaded.previousBefore(c.id)?.id, b.id);
      reloaded.reorder(2, 0);
      expect(reloaded.items.map((e) => e.id).toList(), ['ep-3', 'ep-1', 'ep-2']);
      final snap = reloaded.clearWithSnapshot();
      expect(snap.map((e) => e.id).toList(), ['ep-3', 'ep-1', 'ep-2']);
      expect(reloaded.isEmpty, isTrue);
      reloaded.restoreAll(snap);
      expect(reloaded.items.map((e) => e.id).toList(), ['ep-3', 'ep-1', 'ep-2']);

      // Clear -> Add new item -> Undo preserves both restored snapshot and new item
      const addedAfterClear = AudioContribution(
        id: 'ep-4',
        title: 'Four',
        broadcaster: 'SRF',
        audioUrl: 'https://cdn.example.com/4.mp3',
        providerId: 'test',
      );
      final snap2 = reloaded.clearWithSnapshot();
      reloaded.add(addedAfterClear);
      reloaded.restoreAll(snap2);
      // maxItems is 3 in this store: newly added 'ep-4' is preserved alongside snapshot items
      expect(
        reloaded.items.map((e) => e.id).toList(),
        ['ep-3', 'ep-1', 'ep-4'],
      );
      expect(viewTabFromId('library').isLibrary, isTrue);
      expect(viewTabFromId('library').isNonMap, isTrue);
    });

    test('PodcastStore stores canonical watch URL for YouTube bookmarks', () {
      final tmp = Directory.systemTemp.createTempSync('maprisma-yt-bookmark-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final store = PodcastStore(p.join(tmp.path, 'podcasts.json'));
      final longStream =
          'https://rr1.googlevideo.com/videoplayback?sig=${'a' * 1200}';
      const yt = AudioContribution(
        id: 'yt_dQw4w9WgXcQ',
        title: 'Sample Video',
        broadcaster: 'Channel',
        audioUrl: '',
        webUrl: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
        providerId: 'youtube_audio',
        durationSec: 212,
      );
      final withStream = AudioContribution(
        id: yt.id,
        title: yt.title,
        broadcaster: yt.broadcaster,
        audioUrl: longStream,
        webUrl: yt.webUrl,
        providerId: yt.providerId,
        durationSec: yt.durationSec,
      );
      expect(store.recordProgress(withStream, 45, durationSec: 212), isTrue);
      final entry = store.progressFor(yt);
      expect(entry, isNotNull);
      expect(entry!.audioUrl, isEmpty);
      expect(entry.webUrl, 'https://www.youtube.com/watch?v=dQw4w9WgXcQ');
      final rebuilt = entry.toContribution();
      expect(rebuilt, isNotNull);
      expect(rebuilt!.providerId, 'youtube_audio');
      expect(rebuilt.audioUrl, isEmpty);
      expect(rebuilt.webUrl, 'https://www.youtube.com/watch?v=dQw4w9WgXcQ');
    });

    test('MpvRadioPlayer.playContribution blocks unsafe audio URLs', () async {
      final tmp = Directory.systemTemp.createTempSync('maprisma-mpv-ondemand-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final player = MpvRadioPlayer(socketPath: p.join(tmp.path, 'mpv.sock'));
      addTearDown(player.dispose);

      await player.playContribution(
        const AudioContribution(
          id: 'bad-1',
          title: 'Bad Clip',
          broadcaster: 'Evil',
          audioUrl: 'file:///etc/passwd',
          providerId: 'test',
        ),
      );
      expect(player.snapshot.status, PlaybackStatus.error);
      expect(player.snapshot.isOnDemand, isTrue);
      expect(player.snapshot.errorMessage, contains('unsafe'));
    });

    test('RadioBrowserClient.reportClick skips topic- UUIDs cleanly', () async {
      final tmp = Directory.systemTemp.createTempSync('maprisma-rb-topic-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final client = RadioBrowserClient(
        cacheFilePath: p.join(tmp.path, 'cache.json'),
        fallbackMirrors: const [],
      );
      await expectLater(client.reportClick('topic-ard-123'), completes);
    });
  });
}
