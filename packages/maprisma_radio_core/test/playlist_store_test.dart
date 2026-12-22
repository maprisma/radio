import 'dart:convert';
import 'dart:io';

import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

class _FakeHttpClient implements TopicHttpClient {
  _FakeHttpClient(this.handler);
  final Future<TopicHttpResponse> Function(Uri uri) handler;

  @override
  Future<TopicHttpResponse> get(
    Uri uri, {
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 10),
    int maxBytes = maxTopicResponseBytes,
  }) => handler(uri);

  @override
  Future<TopicHttpResponse> postJson(
    Uri uri, {
    required String body,
    Map<String, String>? headers,
    Duration timeout = const Duration(seconds: 10),
    int maxBytes = maxTopicResponseBytes,
  }) => handler(uri);
}

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('maprisma_pl_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  AudioContribution makeEpisode(String id, String title, String url) =>
      AudioContribution(
        id: id,
        title: title,
        broadcaster: 'Test Show',
        showTitle: 'Test Show',
        durationSec: 1800,
        audioUrl: url,
        providerId: 'podcast_rss',
      );

  StreamingItem makeSpotifyTrack(String id, String title) => StreamingItem(
    id: 'spotify:track:$id',
    provider: StreamingProvider.spotify,
    kind: StreamingItemKind.track,
    title: title,
    subtitle: 'Artist',
    uri: 'spotify:track:$id',
    durationSec: 210,
  );

  StreamingItem makeSpotifyEpisode(String id, String title) => StreamingItem(
    id: 'spotify:episode:$id',
    provider: StreamingProvider.spotify,
    kind: StreamingItemKind.episode,
    title: title,
    subtitle: 'Show · 10:00',
    uri: 'spotify:episode:$id',
    durationSec: 1200,
  );

  group('AudioPlaylistStore', () {
    test('creates, renames, mixes podcast + streaming, persists, reloads', () {
      final path = p.join(tempDir.path, 'playlists.json');
      final store = AudioPlaylistStore(path, clockSec: () => 1766000000);
      final pl = store.createPlaylist('  Morning   Mix \x00 ');
      expect(pl, isNotNull);
      expect(pl!.name, 'Morning Mix');

      final ep = makeEpisode(
        'ep1',
        'Morning News',
        'https://cdn.example.org/ep1.mp3',
      );
      final trk = makeSpotifyTrack('abc123', 'Sunrise');
      final spEp = makeSpotifyEpisode('ep999', 'Tech Daily');

      expect(store.addPodcastEpisode(pl.id, ep), isTrue);
      expect(store.addPodcastEpisode(pl.id, ep), isFalse); // dedupe
      expect(store.addStreamingItem(pl.id, trk), isTrue);
      expect(store.addStreamingItem(pl.id, trk), isFalse); // dedupe
      expect(store.addStreamingItem(pl.id, spEp), isTrue);

      expect(store.renamePlaylist(pl.id, 'Commute Mix'), isTrue);

      final reloaded = AudioPlaylistStore(path)..load();
      expect(reloaded.length, 1);
      final rpl = reloaded.byId(pl.id)!;
      expect(rpl.name, 'Commute Mix');
      expect(rpl.items.length, 3);
      expect(rpl.items[0].kind, AudioPlaylistEntryKind.podcastEpisode);
      expect(rpl.items[1].kind, AudioPlaylistEntryKind.streaming);
      expect(rpl.items[2].streaming?.kind, StreamingItemKind.episode);
    });

    test('reorders with ReorderableListView semantics and navigates next/prev', () {
      final path = p.join(tempDir.path, 'playlists.json');
      final store = AudioPlaylistStore(path);
      final pl = store.createPlaylist('Order Test')!;
      store.addStreamingItem(pl.id, makeSpotifyTrack('t1', 'One'));
      store.addStreamingItem(pl.id, makeSpotifyTrack('t2', 'Two'));
      store.addStreamingItem(pl.id, makeSpotifyTrack('t3', 'Three'));

      expect(
        store.moveEntry(pl.id, 0, 3, reorderableListViewSemantics: true),
        isTrue,
      );
      final items = store.byId(pl.id)!.items;
      expect([for (final e in items) e.title], ['Two', 'Three', 'One']);
      expect(store.nextAfter(pl.id, items[0].id)?.title, 'Three');
      expect(store.previousBefore(pl.id, items[2].id)?.title, 'Three');
      expect(store.nextAfter(pl.id, items[2].id), isNull);
      expect(store.previousBefore(pl.id, items[0].id), isNull);
    });

    test('supports remove/insert and delete/restore for Undo', () {
      final path = p.join(tempDir.path, 'playlists.json');
      final store = AudioPlaylistStore(path);
      final pl = store.createPlaylist('Undo Mix')!;
      store.addStreamingItem(pl.id, makeSpotifyTrack('t1', 'One'));
      store.addStreamingItem(pl.id, makeSpotifyTrack('t2', 'Two'));

      final firstId = store.byId(pl.id)!.items.first.id;
      final removedEntry = store.removeEntry(pl.id, firstId);
      expect(removedEntry, isNotNull);
      expect(store.byId(pl.id)!.items.length, 1);

      expect(
        store.insertEntry(pl.id, removedEntry!.index, removedEntry.entry),
        isTrue,
      );
      expect([for (final e in store.byId(pl.id)!.items) e.title], ['One', 'Two']);

      final deleted = store.deletePlaylist(pl.id);
      expect(deleted, isNotNull);
      expect(store.isEmpty, isTrue);

      expect(store.restorePlaylist(deleted!.playlist, index: deleted.index), isTrue);
      expect(store.length, 1);
      expect(store.byId(pl.id)!.items.length, 2);
    });

    test('drops unsafe URLs and survives corrupt JSON on load', () {
      final path = p.join(tempDir.path, 'playlists.json');
      File(path).writeAsStringSync(
        jsonEncode({
          'version': 1,
          'playlists': [
            {
              'id': 'pl_1',
              'name': 'Mixed',
              'created_at': 1,
              'updated_at': 1,
              'items': [
                {
                  'id': 'ent_bad',
                  'kind': 'streaming',
                  'added_at': 1,
                  'streaming': {
                    'id': 'bad',
                    'provider': 'spotify',
                    'kind': 'track',
                    'title': 'Bad',
                    'uri': 'javascript:alert(1)',
                  },
                },
                {
                  'id': 'ent_good',
                  'kind': 'streaming',
                  'added_at': 1,
                  'streaming': makeSpotifyTrack('ok1', 'Safe').toJson(),
                },
              ],
            },
          ],
        }),
      );
      final store = AudioPlaylistStore(path)..load();
      expect(store.byId('pl_1')!.items.map((e) => e.id).toList(), ['ent_good']);

      File(path).writeAsStringSync('{not valid json');
      final corrupt = AudioPlaylistStore(path)..load();
      expect(corrupt.isEmpty, isTrue);
    });
  });

  group('Apple Podcasts URL parsing & lookup', () {
    test('parses valid podcasts.apple.com URLs and rejects invalid hosts/schemes', () {
      final ref = parseApplePodcastUrl(
        'https://podcasts.apple.com/de/podcast/methodisch-inkorrekt/id644460619?i=1000678901234',
      );
      expect(ref, isNotNull);
      expect(ref!.podcastId, '644460619');
      expect(ref.countryCode, 'de');
      expect(ref.episodeId, '1000678901234');

      expect(
        parseApplePodcastUrl('http://podcasts.apple.com/us/podcast/id123456'),
        isNull,
      );
      expect(
        parseApplePodcastUrl('https://evil.example/us/podcast/id123456'),
        isNull,
      );
      expect(
        parseApplePodcastUrl('https://user:pass@podcasts.apple.com/us/podcast/id123456'),
        isNull,
      );
    });

    test('resolves Apple Podcasts URL to RSS PodcastShow via iTunes lookup', () async {
      Uri? seen;
      final client = PodcastClient(
        http: _FakeHttpClient((uri) async {
          seen = uri;
          return TopicHttpResponse(
            statusCode: 200,
            body: jsonEncode({
              'resultCount': 1,
              'results': [
                {
                  'wrapperType': 'track',
                  'kind': 'podcast',
                  'collectionName': 'Methodisch inkorrekt',
                  'artistName': 'Nicolas Wöhrl & Reinhard Remfort',
                  'feedUrl': 'https://minkorrekt.podigee.io/feed/mp3',
                  'collectionViewUrl': 'https://podcasts.apple.com/de/podcast/id644460619',
                  'trackCount': 320,
                  'genres': ['Science', 'Podcasts'],
                },
              ],
            }),
          );
        }),
      );
      final res = await client.resolveApplePodcastUrl(
        'https://podcasts.apple.com/de/podcast/methodisch-inkorrekt/id644460619',
      );
      expect(seen?.host, 'itunes.apple.com');
      expect(seen?.queryParameters['id'], '644460619');
      expect(seen?.queryParameters['country'], 'DE');
      expect(res.show, isNotNull);
      expect(res.show!.feedUrl, 'https://minkorrekt.podigee.io/feed/mp3');
      expect(res.show!.title, 'Methodisch inkorrekt');
    });

    test('returns web fallback when Apple Podcast has no public feedUrl', () async {
      final client = PodcastClient(
        http: _FakeHttpClient((uri) async {
          return TopicHttpResponse(
            statusCode: 200,
            body: jsonEncode({
              'resultCount': 1,
              'results': [
                {
                  'wrapperType': 'track',
                  'kind': 'podcast',
                  'collectionName': 'Exclusive Show',
                  'collectionViewUrl': 'https://podcasts.apple.com/us/podcast/id999888',
                },
              ],
            }),
          );
        }),
      );
      final res = await client.resolveApplePodcastUrl(
        'https://podcasts.apple.com/us/podcast/id999888',
      );
      expect(res.show, isNull);
      expect(res.webFallbackUrl, 'https://podcasts.apple.com/us/podcast/id999888');
      expect(res.error, isNotNull);
    });
  });

  group('Ask AI Playlist Management', () {
    test('parses valid playlistActions and rejects URL-bearing fields', () {
      const raw = '''
Here is a plan for your playlists.

```json
{
  "playlistActions": [
    {
      "action": "create",
      "label": "Create Morning Mix",
      "name": "Morning Mix",
      "podcastQueries": ["daily science", "https://evil.example/feed"],
      "streamingQueries": ["calm jazz"]
    },
    {
      "action": "reorder",
      "targetPlaylist": "Commute",
      "order": "podcasts_first"
    },
    {
      "action": "rename",
      "targetPlaylist": "Old",
      "newName": "https://bad.example/name"
    }
  ]
}
```
''';
      final ans = parseRadioAiResponse(raw, helperName: 'Test');
      expect(ans.playlistActions.length, 2);
      expect(ans.playlistActions[0].kind, RadioAiPlaylistActionKind.create);
      expect(ans.playlistActions[0].podcastQueries, ['daily science']);
      expect(ans.playlistActions[0].streamingQueries, ['calm jazz']);
      expect(ans.playlistActions[1].kind, RadioAiPlaylistActionKind.reorder);
      expect(ans.playlistActions[1].order, RadioAiPlaylistSortOrder.podcastsFirst);
    });

    test('includes playlist summary in prompt unless typedOnly is true', () {
      final path = p.join(tempDir.path, 'ai_pl.json');
      final store = AudioPlaylistStore(path);
      final pl = store.createPlaylist('Evening Focus')!;
      store.addStreamingItem(pl.id, makeSpotifyTrack('t1', 'Ambient Drift'));

      final withCtx = buildRadioAiPrompt(
        category: RadioAiCategory.playlists,
        userPrompt: 'Sort my playlist',
        languageCode: 'en',
        playlists: store.playlists,
        includeFavorites: true,
        includePrivateNames: true,
      );
      expect(withCtx, contains('Evening Focus'));
      expect(withCtx, contains('Ambient Drift'));

      final noConsent = buildRadioAiPrompt(
        category: RadioAiCategory.playlists,
        userPrompt: 'Sort my playlist',
        languageCode: 'en',
        playlists: store.playlists,
      );
      expect(noConsent, isNot(contains('Evening Focus')));
      expect(noConsent, isNot(contains('Ambient Drift')));

      final typed = buildRadioAiPrompt(
        category: RadioAiCategory.playlists,
        userPrompt: 'Sort my playlist',
        languageCode: 'en',
        playlists: store.playlists,
        includeFavorites: true,
        includePrivateNames: true,
        typedOnly: true,
      );
      expect(typed, isNot(contains('Evening Focus')));
      expect(typed, isNot(contains('Ambient Drift')));
    });

    test('sorts playlist entries deterministically', () {
      final path = p.join(tempDir.path, 'sort_pl.json');
      final store = AudioPlaylistStore(path);
      final pl = store.createPlaylist('Mixed')!;
      store.addStreamingItem(pl.id, makeSpotifyTrack('t1', 'Short Song'));
      store.addPodcastEpisode(
        pl.id,
        makeEpisode('e1', 'Long Podcast', 'https://cdn.example.org/e1.mp3'),
      );
      final prev = store.sortEntries(pl.id, 'podcasts_first');
      expect(prev, isNotNull);
      expect(
        store.byId(pl.id)!.items.map((e) => e.title).toList(),
        ['Long Podcast', 'Short Song'],
      );
      final prev2 = store.sortEntries(pl.id, 'shortest_first');
      expect(prev2, isNotNull);
      expect(
        store.byId(pl.id)!.items.map((e) => e.title).toList(),
        ['Short Song', 'Long Podcast'],
      );
      expect(store.replaceEntries(pl.id, prev!), isTrue);
      expect(
        store.byId(pl.id)!.items.map((e) => e.title).toList(),
        ['Short Song', 'Long Podcast'],
      );
    });
  });
}
