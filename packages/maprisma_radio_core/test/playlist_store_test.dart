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

  group('Playlist Store v2 revisions & atomic batch commands', () {
    test('loads legacy v1 JSON as revision 0 and bumps revisions on v2 writes', () {
      final path = p.join(tempDir.path, 'legacy_v1.json');
      File(path).writeAsStringSync(
        jsonEncode({
          'version': 1,
          'playlists': [
            {
              'id': 'pl_legacy',
              'name': 'Old Mix',
              'created_at': 100,
              'updated_at': 100,
              'items': [
                {
                  'id': 'e1',
                  'kind': 'streaming',
                  'added_at': 100,
                  'streaming': makeSpotifyTrack('old1', 'Alpha').toJson(),
                },
              ],
            },
          ],
        }),
      );
      final store = AudioPlaylistStore(path)..load();
      expect(store.storeRevision, 0);
      expect(store.byId('pl_legacy')!.revision, 0);

      final res = store.renamePlaylistChecked('pl_legacy', 'Fresh Mix');
      expect(res.ok, isTrue);
      expect(res.undoToken, isNotNull);
      expect(store.storeRevision, 1);
      expect(store.byId('pl_legacy')!.revision, 1);

      final disk = jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
      expect(disk['version'], 2);
      expect(disk['storeRevision'], 1);
      expect((disk['playlists'] as List).first['revision'], 1);
    });

    test('createWithEntries, appendEntries dedupe, duplicate, removeByIds, clear, sort', () {
      final path = p.join(tempDir.path, 'v2_ops.json');
      final store = AudioPlaylistStore(path, clockSec: () => 1766000000);
      final e1 = AudioPlaylistEntry(
        id: 'ent1',
        kind: AudioPlaylistEntryKind.streaming,
        addedAt: 1,
        streaming: const StreamingItem(
          id: 't1',
          provider: StreamingProvider.spotify,
          kind: StreamingItemKind.track,
          title: 'Zulu',
          subtitle: 'Betsy',
          uri: 'spotify:track:t1',
          durationSec: 200,
        ),
      );
      final e2 = AudioPlaylistEntry(
        id: 'ent2',
        kind: AudioPlaylistEntryKind.streaming,
        addedAt: 2,
        streaming: const StreamingItem(
          id: 't2',
          provider: StreamingProvider.spotify,
          kind: StreamingItemKind.track,
          title: 'Alpha',
          subtitle: 'Aaron',
          uri: 'spotify:track:t2',
          durationSec: 180,
        ),
      );

      final created = store.createWithEntries('Road Trip', [e1, e2, e1]);
      expect(created.ok, isTrue);
      expect(created.affectedCount, 2);
      expect(created.skippedDuplicates, 1);
      final plId = created.playlistId!;

      final e3 = AudioPlaylistEntry(
        id: 'ent3',
        kind: AudioPlaylistEntryKind.streaming,
        addedAt: 3,
        streaming: const StreamingItem(
          id: 't3',
          provider: StreamingProvider.spotify,
          kind: StreamingItemKind.track,
          title: 'Middle',
          subtitle: 'Clara',
          uri: 'spotify:track:t3',
          durationSec: 240,
        ),
      );
      final appended = store.appendEntries(plId, [e2, e3]);
      expect(appended.ok, isTrue);
      expect(appended.affectedCount, 1);
      expect(appended.skippedDuplicates, 1);

      final sortedTitle = store.sortEntriesChecked(plId, 'title_asc');
      expect(sortedTitle.ok, isTrue);
      expect(
        store.byId(plId)!.items.map((e) => e.title).toList(),
        ['Alpha', 'Middle', 'Zulu'],
      );
      final unchanged = store.sortEntriesChecked(plId, 'title_asc');
      expect(unchanged.ok, isTrue);
      expect(unchanged.errorCode, 'unchanged');
      expect(unchanged.undoToken, isNull);

      final sortedArtist = store.sortEntriesChecked(plId, 'artist_asc');
      expect(sortedArtist.ok, isTrue);
      expect(
        store.byId(plId)!.items.map((e) => e.subtitle).toList(),
        ['Aaron', 'Betsy', 'Clara'],
      );

      final dup = store.duplicatePlaylist(plId, 'Road Trip Copy');
      expect(dup.ok, isTrue);
      final dupId = dup.playlistId!;
      expect(store.byId(dupId)!.items.length, 3);
      expect(store.byId(dupId)!.items.first.id, isNot(store.byId(plId)!.items.first.id));

      final rmIds = {store.byId(plId)!.items.first.id};
      final removed = store.removeEntriesByIds(plId, rmIds);
      expect(removed.ok, isTrue);
      expect(removed.affectedCount, 1);
      expect(store.byId(plId)!.items.length, 2);

      final cleared = store.clearPlaylist(plId);
      expect(cleared.ok, isTrue);
      expect(cleared.affectedCount, 2);
      expect(store.byId(plId)!.items, isEmpty);

      expect(store.undo(cleared.undoToken!).ok, isTrue);
      expect(store.byId(plId)!.items.length, 2);
    });

    test('rejects stale undo tokens after subsequent edits', () {
      final path = p.join(tempDir.path, 'stale_undo.json');
      final store = AudioPlaylistStore(path);
      final created = store.createWithEntries('Focus', [
        AudioPlaylistEntry(
          id: 'ent1',
          kind: AudioPlaylistEntryKind.streaming,
          addedAt: 1,
          streaming: makeSpotifyTrack('s1', 'Track One'),
        ),
      ]);
      final plId = created.playlistId!;
      final firstRename = store.renamePlaylistChecked(plId, 'Focus v2');
      expect(firstRename.ok, isTrue);
      final secondRename = store.renamePlaylistChecked(plId, 'Focus v3');
      expect(secondRename.ok, isTrue);

      final stale = store.undo(firstRename.undoToken!);
      expect(stale.ok, isFalse);
      expect(stale.errorCode, 'stale');
      expect(store.byId(plId)!.name, 'Focus v3');

      final fresh = store.undo(secondRename.undoToken!);
      expect(fresh.ok, isTrue);
      expect(store.byId(plId)!.name, 'Focus v2');
    });

    test('aborts mutations when existing disk file is unreadable/corrupt', () {
      final path = p.join(tempDir.path, 'corrupt_guard.json');
      final store = AudioPlaylistStore(path);
      final init = store.createWithEntries('Keep Me', [
        AudioPlaylistEntry(
          id: 'ent1',
          kind: AudioPlaylistEntryKind.streaming,
          addedAt: 1,
          streaming: makeSpotifyTrack('k1', 'Keeper'),
        ),
      ]);
      expect(init.ok, isTrue);

      File(path).writeAsStringSync('{broken json');
      final blocked = store.createWithEntries('Should Abort', const []);
      expect(blocked.ok, isFalse);
      expect(File(path).readAsStringSync(), '{broken json');
    });
  });

  group('Enhanced Ask AI PlaylistAction parsing', () {
    test('parses all 11 actions, structured criteria, and rejects unsafe URIs & mixed reorder', () {
      const raw = '''
```json
{
  "playlistActions": [
    {
      "action": "create",
      "name": "Evening Classics",
      "artists": ["Pink Floyd", "Queen", "https://evil.example/a"],
      "titles": ["Wish You Were Here"],
      "genres": ["classic rock"],
      "tracks": [{"title": "Comfortably Numb", "artist": "Pink Floyd"}],
      "providers": ["spotify", "apple_music", "invalid_prov"],
      "limit": 20
    },
    {
      "action": "reorder",
      "targetPlaylist": "Evening Classics",
      "fromIndex": 1,
      "toIndex": 3
    },
    {
      "action": "reorder",
      "targetPlaylist": "Evening Classics",
      "order": "artist_asc",
      "fromIndex": 1,
      "toIndex": 2
    },
    {
      "action": "reorder",
      "targetPlaylist": "Evening Classics",
      "fromIndex": 2
    },
    {
      "action": "add_items",
      "targetPlaylist": "Evening Classics",
      "artists": ["spotify:artist:123"]
    },
    {
      "action": "duplicate",
      "targetPlaylist": "Evening Classics",
      "newName": "Weekend Classics"
    },
    {
      "action": "clear",
      "targetPlaylist": "Evening Classics"
    },
    {
      "action": "play",
      "targetPlaylist": "Weekend Classics"
    }
  ]
}
```
''';
      final ans = parseRadioAiResponse(raw, helperName: 'Test');
      final actions = ans.playlistActions;
      expect(
        actions.map((a) => a.kind).toList(),
        [
          RadioAiPlaylistActionKind.create,
          RadioAiPlaylistActionKind.reorder,
          RadioAiPlaylistActionKind.addItems,
          RadioAiPlaylistActionKind.duplicate,
          RadioAiPlaylistActionKind.clear,
          RadioAiPlaylistActionKind.play,
        ],
      );
      expect(actions[0].artists, ['Pink Floyd', 'Queen']);
      expect(actions[0].titles, ['Wish You Were Here']);
      expect(actions[0].genres, ['classic rock']);
      expect(actions[0].tracks.single.artist, 'Pink Floyd');
      expect(actions[0].providers, ['spotify', 'apple_music']);
      expect(actions[0].limit, 20);
      expect(actions[1].fromIndex, 1);
      expect(actions[1].toIndex, 3);
      expect(actions[2].artists, isEmpty);
      expect(actions[3].newName, 'Weekend Classics');

      const raw2 = '''
```json
{
  "playlistActions": [
    {"action": "send_to_spotify_queue", "targetPlaylist": "Weekend Classics"},
    {"action": "undo"}
  ]
}
```
''';
      final ans2 = parseRadioAiResponse(raw2, helperName: 'Test');
      expect(
        ans2.playlistActions.map((a) => a.kind).toList(),
        [
          RadioAiPlaylistActionKind.sendToSpotifyQueue,
          RadioAiPlaylistActionKind.undo,
        ],
      );
    });
  });
}
