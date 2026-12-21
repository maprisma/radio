import 'dart:convert';
import 'dart:io';

import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

class _FakeHttp implements TopicHttpClient {
  _FakeHttp(this.handler);

  final TopicHttpResponse Function(Uri uri) handler;
  int calls = 0;

  @override
  Future<TopicHttpResponse> get(
    Uri uri, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 10),
    int maxBytes = maxTopicResponseBytes,
  }) async {
    calls++;
    return handler(uri);
  }

  @override
  Future<TopicHttpResponse> postJson(
    Uri uri, {
    required String body,
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 10),
    int maxBytes = maxTopicResponseBytes,
  }) async =>
      const TopicHttpResponse(statusCode: 404, body: '');
}

void main() {
  group('PodcastClient & RSS parser', () {
    test('searchShows parses iTunes directory and filters unsafe feed URLs', () async {
      final http = _FakeHttp((uri) {
        expect(uri.host, 'itunes.apple.com');
        expect(uri.queryParameters['entity'], 'podcast');
        expect(uri.queryParameters['country'], 'de');
        return TopicHttpResponse(
          statusCode: 200,
          body: jsonEncode({
            'results': [
              {
                'collectionName': 'Forschung Aktuell',
                'artistName': 'Deutschlandfunk',
                'feedUrl': 'https://www.deutschlandfunk.de/forschung-aktuell.xml',
                'artworkUrl600': 'https://www.deutschlandfunk.de/cover.jpg',
                'genres': ['Science', 'Podcasts'],
                'trackCount': 42,
              },
              {
                'collectionName': 'Plain HTTP Feed',
                'artistName': 'Bad',
                'feedUrl': 'http://example.com/feed.xml',
              },
              {
                'collectionName': 'Localhost Feed',
                'artistName': 'Bad',
                'feedUrl': 'https://127.0.0.1/feed.xml',
              },
            ],
          }),
        );
      });

      final client = PodcastClient(http: http);
      final shows = await client.searchShows('forschung', language: 'de');
      expect(shows.length, 1);
      expect(shows.first.title, 'Forschung Aktuell');
      expect(shows.first.author, 'Deutschlandfunk');
      expect(shows.first.genres, ['Science']);
      expect(shows.first.episodeCount, 42);
    });

    test('parsePodcastRssXml namespaces episode IDs per feed and refuses XXE', () {
      const rss = '''<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
  <channel>
    <title>Space Talk</title>
    <itunes:author>Astro Team</itunes:author>
    <description><![CDATA[<p>Weekly <b>space</b> podcast.</p>]]></description>
    <language>en-US</language>
    <item>
      <title>Mars Mission Update</title>
      <guid>episode-1</guid>
      <pubDate>Fri, 11 Dec 2026 10:00:00 GMT</pubDate>
      <itunes:duration>01:02:03</itunes:duration>
      <description>New rover findings.</description>
      <enclosure url="https://cdn.example.org/mars-1.mp3" type="audio/mpeg" />
    </item>
  </channel>
</rss>''';

      final feedA = parsePodcastRssXml(rss, feedUrl: 'https://a.example.org/feed.xml');
      final feedB = parsePodcastRssXml(rss, feedUrl: 'https://b.example.org/feed.xml');

      expect(feedA.show.title, 'Space Talk');
      expect(feedA.show.author, 'Astro Team');
      expect(feedA.show.description, 'Weekly space podcast.');
      expect(feedA.episodes.length, 1);
      expect(feedA.episodes.first.durationSec, 3723);
      expect(feedA.episodes.first.providerId, 'podcast_rss');
      // Same guid in two feeds must produce distinct IDs.
      expect(feedA.episodes.first.id, isNot(equals(feedB.episodes.first.id)));

      // Unterminated markup in a long description must strip cleanly without stalling.
      final longUnterminated = '<p>${'a' * 5000}<unclosed attr="x" ' '${'b' * 5000}';
      final rssLong =
          '<?xml version="1.0"?><rss version="2.0"><channel><title>Long</title>'
          '<description><![CDATA[$longUnterminated]]></description>'
          '</channel></rss>';
      final parsedLong = parsePodcastRssXml(
        rssLong,
        feedUrl: 'https://long.example.org/feed.xml',
      );
      expect(parsedLong.show.description.length, lessThanOrEqualTo(600));
      expect(parsedLong.show.description, startsWith('aaa'));

      // Non-RSS HTML/XML error pages must be refused.
      const htmlPage = '<html><body><h1>Not a feed</h1></body></html>';
      expect(
        () => parsePodcastRssXml(htmlPage, feedUrl: 'https://a.example.org/feed.xml'),
        throwsA(isA<TopicSearchException>()),
      );

      // XXE DOCTYPE must be refused.
      const xxe = '<!DOCTYPE foo [<!ENTITY x "boom">]><rss><channel><title>&x;</title></channel></rss>';
      expect(
        () => parsePodcastRssXml(xxe, feedUrl: 'https://a.example.org/feed.xml'),
        throwsA(isA<TopicSearchException>()),
      );
    });

    test('loadFeed caches responses and respects forceRefresh', () async {
      const rss = '''<?xml version="1.0"?>
<rss version="2.0"><channel><title>Tech Cast</title>
  <item><title>Ep 1</title><enclosure url="https://cdn.example.org/ep1.mp3" type="audio/mpeg" /></item>
</channel></rss>''';
      final http = _FakeHttp((_) => const TopicHttpResponse(statusCode: 200, body: rss));
      final client = PodcastClient(http: http);

      final first = await client.loadFeed('https://example.org/feed.xml');
      expect(first.fromCache, isFalse);
      expect(http.calls, 1);

      final second = await client.loadFeed('https://example.org/feed.xml');
      expect(second.fromCache, isTrue);
      expect(http.calls, 1);

      final forced = await client.loadFeed('https://example.org/feed.xml', forceRefresh: true);
      expect(forced.fromCache, isFalse);
      expect(http.calls, 2);

      // Plain HTTP rejected.
      await expectLater(
        client.loadFeed('http://example.org/feed.xml'),
        throwsA(isA<TopicSearchException>()),
      );
    });
  });

  group('PodcastStore', () {
    late Directory tmp;
    late String storeFile;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('radio-podcasts-test-');
      storeFile = p.join(tmp.path, 'podcasts.json');
    });

    tearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test('persists subscriptions and shares progress key across Apple and RSS', () {
      final store = PodcastStore(storeFile);
      final show = PodcastShow(
        id: PodcastShow.idForFeed('https://example.org/feed.xml'),
        title: 'Linux Weekly',
        feedUrl: 'https://example.org/feed.xml',
        author: 'Open Source Crew',
      );
      expect(store.subscribe(show), isTrue);
      expect(store.isSubscribed(show.id), isTrue);

      final fromItunes = AudioContribution(
        id: 'itunes-123',
        title: 'Episode 1',
        broadcaster: 'Podcasts',
        showTitle: 'Linux Weekly',
        audioUrl: 'https://cdn.example.org/ep1.mp3',
        durationSec: 1800,
        providerId: 'itunes_podcasts',
      );
      final fromRss = AudioContribution(
        id: 'pod-abcdef',
        title: 'Episode 1',
        broadcaster: 'Linux Weekly',
        showTitle: 'Linux Weekly',
        audioUrl: 'https://cdn.example.org/ep1.mp3',
        durationSec: 1800,
        providerId: 'podcast_rss',
      );

      expect(store.recordProgress(fromItunes, 240, durationSec: 1800), isTrue);

      final reloaded = PodcastStore(storeFile)..load();
      expect(reloaded.subscriptions.length, 1);
      expect(reloaded.subscriptions.first.title, 'Linux Weekly');

      final prog = reloaded.progressFor(fromRss);
      expect(prog, isNotNull);
      expect(prog!.positionSec, 240);
      expect(prog.canResume, isTrue);

      reloaded.recordProgress(fromRss, 590, durationSec: 600);
      expect(reloaded.progressFor(fromItunes)!.completed, isFalse);
      expect(reloaded.progressFor(fromItunes)!.canResume, isTrue);

      reloaded.markCompleted(fromRss, durationSec: 1800);
      expect(reloaded.progressFor(fromItunes)!.completed, isTrue);
      expect(reloaded.progressFor(fromItunes)!.canResume, isFalse);

      expect(reloaded.unsubscribe(show.id), isTrue);
      expect(reloaded.subscriptions, isEmpty);
    });
  });

  group('Ask AI podcast search', () {
    test('parseRadioAiResponse parses podcastSearches and rejects raw URLs', () {
      const raw = '''
Great science podcasts to try!
```json
{
  "podcastSearches": [
    {"label": "Space shows", "query": "astronomy space", "mode": "shows", "language": "en"},
    {"label": "Quantum episodes", "query": "quantum computing", "mode": "episodes", "language": "de"},
    {"label": "Bad URL", "query": "https://evil.example/feed", "mode": "shows", "language": ""}
  ]
}
```
''';
      final ans = parseRadioAiResponse(raw, helperName: 'Pi');
      expect(ans.text, 'Great science podcasts to try!');
      expect(ans.podcastSearches.length, 2);
      expect(ans.podcastSearches[0].query, 'astronomy space');
      expect(ans.podcastSearches[0].mode, 'shows');
      expect(ans.podcastSearches[0].language, 'en');
      expect(ans.podcastSearches[1].query, 'quantum computing');
      expect(ans.podcastSearches[1].isEpisodes, isTrue);
      expect(ans.podcastSearches[1].language, 'de');
    });

    test('buildRadioAiPrompt omits private RSS feed episodes unless approved', () {
      final rssEp = AudioContribution(
        id: 'pod-1',
        title: 'Private Internal Feed Episode',
        broadcaster: 'Internal Podcast',
        showTitle: 'Internal Podcast',
        audioUrl: 'https://cdn.example.org/internal.mp3',
        providerId: 'podcast_rss',
      );
      final snap = PlaybackSnapshot(
        status: PlaybackStatus.playing,
        isOnDemand: true,
        contribution: rssEp,
      );
      final prompt = buildRadioAiPrompt(
        category: RadioAiCategory.podcasts,
        userPrompt: 'Recommend science podcasts',
        languageCode: 'en',
        playback: snap,
        includePrivateNames: false,
      );
      expect(prompt, isNot(contains('Private Internal Feed Episode')));
      expect(prompt, contains('podcastSearches'));
    });
  });

  group('Podcast map hubs & location metadata', () {
    test('parsePodcastRssXml parses podcast:location geo and country', () {
      const rss = '''<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:podcast="https://podcastindex.org/namespace/1.0">
  <channel>
    <title>Berlin Science Daily</title>
    <podcast:location geo="geo:52.5200,13.4050" country="de">Berlin, Germany</podcast:location>
    <item>
      <title>Episode 1</title>
      <enclosure url="https://cdn.example.org/ep1.mp3" type="audio/mpeg" />
    </item>
  </channel>
</rss>''';

      final parsed = parsePodcastRssXml(rss, feedUrl: 'https://berlin.example.org/rss.xml');
      expect(parsed.show.lat, closeTo(52.52, 0.001));
      expect(parsed.show.lon, closeTo(13.405, 0.001));
      expect(parsed.show.countryCode, 'DE');
      expect(parsed.show.locationLabel, 'Berlin, Germany');

      final roundTrip = PodcastShow.fromJson(parsed.show.toJson());
      expect(roundTrip, isNotNull);
      expect(roundTrip!.lat, closeTo(52.52, 0.001));
      expect(roundTrip.lon, closeTo(13.405, 0.001));
      expect(roundTrip.countryCode, 'DE');
      expect(roundTrip.locationLabel, 'Berlin, Germany');
    });

    test('buildPodcastMapHubs groups located subscriptions and labels country anchors approx', () {
      final subs = [
        const PodcastShow(
          id: 'sub-exact',
          title: 'Osaka Tech',
          feedUrl: 'https://osaka.example.org/rss.xml',
          locationLabel: 'Osaka, JP',
          countryCode: 'JP',
          lat: 34.6937,
          lon: 135.5023,
        ),
        const PodcastShow(
          id: 'sub-exact-2',
          title: 'Osaka Design',
          feedUrl: 'https://osaka-design.example.org/rss.xml',
          locationLabel: 'Osaka, JP',
          countryCode: 'JP',
          lat: 34.6937,
          lon: 135.5023,
        ),
        const PodcastShow(
          id: 'sub-country',
          title: 'Vienna Notes',
          feedUrl: 'https://vienna.example.org/rss.xml',
          countryCode: 'AT',
        ),
        PodcastShow(
          id: 'sub-cologne-merge',
          title: 'Cologne Local Cast',
          feedUrl: 'https://cologne.example.org/rss.xml',
          locationLabel: 'Cologne, DE',
          lat: curatedPodcastHubs.first.lat,
          lon: curatedPodcastHubs.first.lon,
        ),
        const PodcastShow(
          id: 'sub-noloc',
          title: 'Language Only Show',
          feedUrl: 'https://noloc.example.org/rss.xml',
          language: 'ja',
        ),
      ];

      final hubs = buildPodcastMapHubs(subs);
      expect(hubs.length, curatedPodcastHubs.length + 2);
      // Co-located subscription at Cologne studio coordinates merges into Dlf hub.
      final dlfHub = hubs.firstWhere((h) => h.id == curatedPodcastHubs.first.id);
      expect(dlfHub.shows.map((s) => s.id), contains('sub-cologne-merge'));
      final exactHub = hubs.firstWhere((h) => h.locationLabel == 'Osaka, JP');
      expect(exactHub.approximate, isFalse);
      expect(exactHub.shows.map((s) => s.id), containsAll(['sub-exact', 'sub-exact-2']));

      final approxHub = hubs.firstWhere((h) => h.locationLabel.contains('Austria'));
      expect(approxHub.approximate, isTrue);
      expect(approxHub.locationLabel, contains('(approx.)'));
      expect(approxHub.shows.map((s) => s.id), contains('sub-country'));

      // Language-only show must NOT be placed on the map by guessing country.
      expect(
        hubs.any((h) => h.shows.any((s) => s.id == 'sub-noloc')),
        isFalse,
      );
    });
  });

  group('Tool & Whisper detection', () {
    test('detectYtDlpOnPath checks PATH without executing binaries', () {
      final tmp = Directory.systemTemp.createTempSync('radio_ytdlp_test_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final missing = detectYtDlpOnPath(env: {'PATH': tmp.path});
      expect(missing.installed, isFalse);
      expect(missing.binaryPath, isNull);

      final fakeBin = File(p.join(tmp.path, 'yt-dlp'));
      fakeBin.writeAsStringSync('#!/bin/sh\necho should-never-run\n');
      Process.runSync('chmod', ['+x', fakeBin.path]);

      final found = detectYtDlpOnPath(env: {'PATH': tmp.path});
      expect(found.installed, isTrue);
      expect(found.binaryPath, fakeBin.path);
      expect(found.version, isNull);
    });

    test('detectWhisperSetup finds shared ggml models on disk', () {
      final tmp = Directory.systemTemp.createTempSync('radio_whisper_test_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final empty = detectWhisperSetup(
        env: {'HOME': tmp.path, 'PATH': tmp.path},
      );
      expect(empty.hasModel, isFalse);
      expect(empty.hasBinary, isFalse);

      final modelsDir = Directory(
        p.join(tmp.path, '.local', 'share', 'maprisma', 'whisper', 'models'),
      )..createSync(recursive: true);
      File(p.join(modelsDir.path, 'ggml-large-v3-turbo.bin'))
          .writeAsBytesSync(const [1, 2, 3, 4]);

      final found = detectWhisperSetup(
        env: {'HOME': tmp.path, 'PATH': tmp.path},
      );
      expect(found.hasModel, isTrue);
      expect(found.modelPaths.length, 1);
      expect(found.modelNames, contains('ggml-large-v3-turbo.bin'));
    });

    test('PodcastShow and PodcastProgress reject hostile numbers and symlinks', () {
      final show = PodcastShow.fromJson({
        'title': 'Hostile Feed',
        'feedUrl': 'https://example.org/feed.xml',
        'lat': true,
        'lon': double.infinity,
        'episodeCount': double.nan,
      });
      expect(show, isNotNull);
      expect(show!.lat, isNull);
      expect(show.lon, isNull);
      expect(show.episodeCount, 0);

      final show2 = PodcastShow.fromJson({
        'title': 'Hostile Feed 2',
        'feedUrl': 'https://example.org/feed2.xml',
        'lat': '50.0',
        'lon': 'bad',
        'episodeCount': true,
      });
      expect(show2, isNotNull);
      expect(show2!.lat, isNull);
      expect(show2.lon, isNull);
      expect(show2.episodeCount, 0);

      final prog = PodcastProgress.fromJson({
        'key': 'ep-hostile',
        'positionSec': double.nan,
        'durationSec': double.infinity,
        'updatedAtIso': '2026-12-21T12:00:00Z',
      });
      expect(prog, isNotNull);
      expect(prog!.positionSec, 0.0);
      expect(prog.durationSec, 0.0);
      expect(prog.toJson()['positionSec'], 0.0);
      expect(prog.toJson().containsKey('durationSec'), isFalse);

      final prog2 = PodcastProgress.fromJson({
        'key': 'ep-hostile-2',
        'positionSec': true,
        'durationSec': '120',
        'updatedAtIso': '2026-12-21T12:00:00Z',
      });
      expect(prog2, isNotNull);
      expect(prog2!.positionSec, 0.0);
      expect(prog2.durationSec, 0.0);

      final tmp = Directory.systemTemp.createTempSync('radio_podcast_sec_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final realFile = p.join(tmp.path, 'real.json');
      final store = PodcastStore(realFile);
      final ep = const AudioContribution(
        id: 'ep-1',
        title: 'Episode 1',
        broadcaster: 'Show',
        showTitle: 'Show',
        durationSec: 600,
        audioUrl: 'https://example.org/ep1.mp3',
        providerId: 'podcast_rss',
      );
      expect(store.recordProgress(ep, double.nan), isFalse);
      expect(store.recordProgress(ep, double.infinity), isFalse);
      expect(store.recordProgress(ep, -10.0), isFalse);
      expect(store.recordProgress(ep, 0.0), isFalse);
      expect(
        store.recordProgress(ep, 45.0, durationSec: double.infinity),
        isTrue,
      );
      final pod = const PodcastShow(
        id: 'show-test',
        title: 'Safe Show',
        feedUrl: 'https://example.org/safe.xml',
      );
      expect(store.subscribe(pod), isTrue);

      final linkPath = p.join(tmp.path, 'link.json');
      var linked = false;
      try {
        Link(linkPath).createSync(realFile);
        linked = true;
      } on FileSystemException {
        linked = false;
      }
      if (linked) {
        final symStore = PodcastStore(linkPath);
        symStore.load();
        expect(symStore.subscriptions, isEmpty);
        expect(symStore.resumableEntries, isEmpty);
      }
    });
  });
}
