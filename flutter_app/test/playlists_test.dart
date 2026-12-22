import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_radio/playlist_builder_dialog.dart';
import 'package:maprisma_radio/playlists_panel.dart';
import 'package:maprisma_radio/radio_model.dart';
import 'package:maprisma_radio/services.dart';
import 'package:maprisma_radio/settings_store.dart';
import 'package:maprisma_radio/streaming/apple_music_client.dart';
import 'package:maprisma_radio/streaming/spotify_client.dart';
import 'package:maprisma_radio/widget_background.dart';
import 'package:maprisma_radio/widget_player_view.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:path/path.dart' as p;

class _FakePlayer implements RadioPlayer {
  final _states = StreamController<PlaybackSnapshot>.broadcast();
  final _eof = StreamController<AudioContribution>.broadcast();
  PlaybackSnapshot _snapshot = const PlaybackSnapshot();
  final List<AudioContribution> playedContributions = [];
  int stopCalls = 0;

  @override
  PlaybackSnapshot get snapshot => _snapshot;

  @override
  Stream<PlaybackSnapshot> get states => _states.stream;

  @override
  Stream<AudioContribution> get onDemandEnded => _eof.stream;

  void emitEnded(AudioContribution item) {
    _eof.add(item);
  }

  @override
  Future<void> play(RadioStation station) async {
    _snapshot = _snapshot.copyWith(
      status: PlaybackStatus.playing,
      station: station,
      isOnDemand: false,
    );
    _states.add(_snapshot);
  }

  @override
  String? get activeRelayUrl => null;

  @override
  Future<void> playContribution(
    AudioContribution contribution, {
    double startAtSec = 0,
  }) async {
    playedContributions.add(contribution);
    _snapshot = PlaybackSnapshot(
      status: PlaybackStatus.playing,
      contribution: contribution,
      positionSec: startAtSec,
      durationSec: contribution.durationSec.toDouble(),
    );
    _states.add(_snapshot);
  }

  @override
  Future<void> pause() async {}

  @override
  Future<void> resume() async {}

  @override
  Future<void> stop() async {
    stopCalls++;
    _snapshot = const PlaybackSnapshot(status: PlaybackStatus.stopped);
    _states.add(_snapshot);
  }

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> setMuted(bool muted) async {}

  @override
  Future<void> seek(double seconds) async {}

  @override
  Future<void> seekRelative(double deltaSeconds) async {}

  @override
  void setSelectedStation(RadioStation? station) {}

  @override
  void updateStationLabel(String uuid, String? customName) {}

  @override
  Future<void> dispose() async {
    await _states.close();
    await _eof.close();
  }
}

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('maprisma_pl_flutter_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  group('Spotify Podcasts & Queue', () {
    test('requests user-read-playback-position and parses episodes + queue', () async {
      expect(
        SpotifyClient.defaultScopes,
        contains('user-read-playback-position'),
      );
      expect(
        SpotifyClient.extractSpotifyId('spotify:show:4rOoJ6Egrf8K2IrywzwOMk'),
        '4rOoJ6Egrf8K2IrywzwOMk',
      );
      expect(
        SpotifyClient.extractSpotifyId(
          'https://open.spotify.com/show/4rOoJ6Egrf8K2IrywzwOMk?si=xyz',
        ),
        '4rOoJ6Egrf8K2IrywzwOMk',
      );

      final calls = <String>[];
      final authStore = StreamingAuthStore(p.join(tempDir.path, 'auth.json'));
      authStore.save(
        const StreamingAuthData(
          spotifyClientId: 'cid',
          spotifyAccessToken: 'tok',
          spotifyExpiresAt: 4102444800,
        ),
      );
      final client = SpotifyClient(
        authStore: authStore,
        http: (method, uri, headers, body) async {
          calls.add('$method ${uri.path}?${uri.query}');
          if (uri.path == '/v1/search') {
            return StreamingHttpResponse(
              200,
              jsonEncode({
                'tracks': {'items': []},
                'playlists': {'items': []},
                'albums': {'items': []},
                'shows': {'items': []},
                'episodes': {
                  'items': [
                    {
                      'uri': 'spotify:episode:ep1',
                      'name': 'AI Special',
                      'duration_ms': 1800000,
                      'release_date': '2026-12-01',
                      'show': {'name': 'Tech Pod'},
                      'resume_point': {
                        'resume_position_ms': 125000,
                        'fully_played': false,
                      },
                    },
                  ],
                },
              }),
            );
          }
          if (uri.path == '/v1/me/episodes') {
            return StreamingHttpResponse(
              200,
              jsonEncode({
                'items': [
                  {
                    'episode': {
                      'uri': 'spotify:episode:saved1',
                      'name': 'Saved Ep',
                      'duration_ms': 600000,
                      'show': {'name': 'Science'},
                    },
                  },
                ],
              }),
            );
          }
          if (uri.path == '/v1/shows/show123/episodes') {
            return StreamingHttpResponse(
              200,
              jsonEncode({
                'items': [
                  {
                    'uri': 'spotify:episode:shEp1',
                    'name': 'Show Ep 1',
                    'duration_ms': 900000,
                  },
                ],
              }),
            );
          }
          if (uri.path == '/v1/me/player/queue' && method == 'POST') {
            return const StreamingHttpResponse(204, '');
          }
          return const StreamingHttpResponse(404, '');
        },
      );

      final searchRes = await client.search('AI');
      expect(searchRes.length, 1);
      expect(searchRes.first.kind, StreamingItemKind.episode);
      expect(searchRes.first.subtitle, contains('Tech Pod'));
      expect(searchRes.first.subtitle, contains('02:05'));
      expect(calls.first, contains('type=track%2Cplaylist%2Calbum%2Cshow%2Cepisode'));

      final saved = await client.fetchSavedEpisodes();
      expect(saved.length, 1);
      expect(saved.first.uri, 'spotify:episode:saved1');

      final showEps = await client.fetchShowEpisodes(
        'spotify:show:show123',
        showName: 'My Show',
      );
      expect(showEps.length, 1);
      expect(showEps.first.subtitle, 'My Show');

      expect(await client.addToQueue('spotify:episode:saved1'), isTrue);
      expect(await client.addToQueue('spotify:show:show123'), isFalse);
    });
  });

  group('RadioModel Mixed Playlist Auto-Advance & Widget Filter', () {
    test('auto-advances from podcast episode to Spotify item in playlist', () async {
      final paths = RadioPaths(
        configDir: tempDir.path,
        cacheDir: tempDir.path,
        runtimeDir: tempDir.path,
      );
      final player = _FakePlayer();
      final authStore = StreamingAuthStore(paths.streamingAuthFile);
      authStore.save(
        const StreamingAuthData(
          spotifyClientId: 'cid',
          spotifyAccessToken: 'tok',
          spotifyExpiresAt: 4102444800,
        ),
      );
      final playedUris = <String>[];
      final spotify = SpotifyClient(
        authStore: authStore,
        http: (method, uri, headers, body) async {
          if (uri.path == '/v1/me/player/play' && method == 'PUT') {
            playedUris.add(body ?? '');
            return const StreamingHttpResponse(204, '');
          }
          return const StreamingHttpResponse(404, '');
        },
      );
      final model = RadioModel(
        RadioServices(
          paths: paths,
          settings: SettingsStore(paths.settingsFile),
          favorites: FavoritesStore(paths.favoritesFile),
          lastStation: LastStationStore(paths.lastStationFile),
          playbackPublisher: PlaybackStatePublisher(paths.playbackStateFile),
          client: RadioBrowserClient(cacheFilePath: paths.stationsCacheFile),
          player: player,
          streamingAuth: authStore,
          spotify: spotify,
          readLook: () async => {},
          autoLoadCatalog: false,
        ),
      );

      final pl = model.createAudioPlaylist('Mixed Run')!;
      final ep = const AudioContribution(
        id: 'ep1',
        title: 'Episode 1',
        broadcaster: 'Feed',
        durationSec: 100,
        audioUrl: 'https://cdn.example.org/ep1.mp3',
        providerId: 'podcast_rss',
      );
      const spTrack = StreamingItem(
        id: 'spotify:track:trk1',
        provider: StreamingProvider.spotify,
        kind: StreamingItemKind.track,
        title: 'Track 1',
        uri: 'spotify:track:trk1',
      );
      model.addPodcastEpisodeToPlaylist(pl.id, ep);
      model.addStreamingItemToPlaylist(pl.id, spTrack);

      await model.playPlaylist(pl.id);
      expect(player.playedContributions.length, 1);
      expect(model.activePlaylistId, pl.id);

      player.emitEnded(ep);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(playedUris.length, 1);
      expect(playedUris.first, contains('spotify:track:trk1'));
      expect(player.stopCalls, greaterThanOrEqualTo(1));

      model.dispose();
    });

    testWidgets('WidgetPlayerView shows Playlists filter chip when playlists exist', (
      tester,
    ) async {
      final paths = RadioPaths(
        configDir: tempDir.path,
        cacheDir: tempDir.path,
        runtimeDir: tempDir.path,
      );
      final model = RadioModel(
        RadioServices(
          paths: paths,
          settings: SettingsStore(paths.settingsFile),
          favorites: FavoritesStore(paths.favoritesFile),
          lastStation: LastStationStore(paths.lastStationFile),
          playbackPublisher: PlaybackStatePublisher(paths.playbackStateFile),
          client: RadioBrowserClient(cacheFilePath: paths.stationsCacheFile),
          player: _FakePlayer(),
          readLook: () async => {},
          autoLoadCatalog: false,
        ),
      );
      final pl = model.createAudioPlaylist('Focus Mix')!;
      model.addStreamingItemToPlaylist(
        pl.id,
        const StreamingItem(
          id: 'spotify:track:focus1',
          provider: StreamingProvider.spotify,
          kind: StreamingItemKind.track,
          title: 'Deep Focus',
          uri: 'spotify:track:focus1',
        ),
      );

      await tester.binding.setSurfaceSize(const Size(360, 620));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: WidgetPlayerView(
              model: model,
              onOpenFullApp: () {},
              onOpenSettings: () {},
              onPlayStation: (_) {},
              onToggleFavorite: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final chip = find.byKey(const ValueKey('widget-filter-playlists'));
      expect(chip, findsOneWidget);
      await tester.ensureVisible(chip);
      await tester.pumpAndSettle();
      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey('widget-playlist-${pl.id}')), findsOneWidget);
      expect(find.text('Focus Mix'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
    });

    test('applyAiPlaylistAction supports create, rename, reorder, remove, delete with Undo', () async {
      final paths = RadioPaths(
        configDir: tempDir.path,
        cacheDir: tempDir.path,
        runtimeDir: tempDir.path,
      );
      final model = RadioModel(
        RadioServices(
          paths: paths,
          settings: SettingsStore(paths.settingsFile),
          favorites: FavoritesStore(paths.favoritesFile),
          lastStation: LastStationStore(paths.lastStationFile),
          playbackPublisher: PlaybackStatePublisher(paths.playbackStateFile),
          client: RadioBrowserClient(cacheFilePath: paths.stationsCacheFile),
          player: _FakePlayer(),
          readLook: () async => {},
          autoLoadCatalog: false,
        ),
      );

      final created = await model.applyAiPlaylistAction(
        const RadioAiPlaylistAction(
          kind: RadioAiPlaylistActionKind.create,
          label: 'Create Morning Mix',
          name: 'Morning Mix',
        ),
      );
      expect(created.ok, isTrue);
      expect(model.audioPlaylists.length, 1);
      final plId = model.audioPlaylists.first.id;

      model.addStreamingItemToPlaylist(
        plId,
        const StreamingItem(
          id: 'spotify:track:s1',
          provider: StreamingProvider.spotify,
          kind: StreamingItemKind.track,
          title: 'Calm Jazz',
          uri: 'spotify:track:s1',
          durationSec: 180,
        ),
      );
      model.addPodcastEpisodeToPlaylist(
        plId,
        const AudioContribution(
          id: 'p1',
          title: 'Space News',
          broadcaster: 'Feed',
          durationSec: 900,
          audioUrl: 'https://cdn.example.org/space.mp3',
          providerId: 'podcast_rss',
        ),
      );

      final renamed = await model.applyAiPlaylistAction(
        const RadioAiPlaylistAction(
          kind: RadioAiPlaylistActionKind.rename,
          label: 'Rename',
          targetPlaylist: 'Morning Mix',
          newName: 'Commute Mix',
        ),
      );
      expect(renamed.ok, isTrue);
      expect(model.audioPlaylistById(plId)!.name, 'Commute Mix');
      renamed.undo!();
      expect(model.audioPlaylistById(plId)!.name, 'Morning Mix');

      final sorted = await model.applyAiPlaylistAction(
        const RadioAiPlaylistAction(
          kind: RadioAiPlaylistActionKind.reorder,
          label: 'Sort',
          targetPlaylist: 'Morning Mix',
          order: RadioAiPlaylistSortOrder.podcastsFirst,
        ),
      );
      expect(sorted.ok, isTrue);
      expect(
        model.audioPlaylistById(plId)!.items.map((e) => e.title).toList(),
        ['Space News', 'Calm Jazz'],
      );
      sorted.undo!();
      expect(
        model.audioPlaylistById(plId)!.items.map((e) => e.title).toList(),
        ['Calm Jazz', 'Space News'],
      );

      final removed = await model.applyAiPlaylistAction(
        const RadioAiPlaylistAction(
          kind: RadioAiPlaylistActionKind.removeItems,
          label: 'Remove Jazz',
          targetPlaylist: 'Morning Mix',
          itemTitles: ['Calm Jazz'],
        ),
      );
      expect(removed.ok, isTrue);
      expect(model.audioPlaylistById(plId)!.items.length, 1);
      removed.undo!();
      expect(model.audioPlaylistById(plId)!.items.length, 2);

      final deleted = await model.applyAiPlaylistAction(
        const RadioAiPlaylistAction(
          kind: RadioAiPlaylistActionKind.delete,
          label: 'Delete',
          targetPlaylist: 'Morning Mix',
        ),
      );
      expect(deleted.ok, isTrue);
      expect(model.audioPlaylists, isEmpty);
      deleted.undo!();
      expect(model.audioPlaylists.length, 1);

      model.dispose();
    });

    testWidgets('all colorful player backgrounds & corner overrides render cleanly', (
      tester,
    ) async {
      expect(playerCornerRadius('follow', 8.0), 8.0);
      expect(playerCornerRadius('pill', 8.0), 22.0);
      expect(playerCornerRadius('rounded', 8.0), 14.0);
      expect(playerCornerRadius('slight', 8.0), 6.0);
      expect(playerCornerRadius('square', 8.0), 0.0);

      for (final style in widgetBackgroundStyles) {
        for (final palette in widgetBackgroundColors) {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 340,
                  height: 220,
                  child: WidgetAnimatedBackground(
                    style: style,
                    colorPalette: palette,
                    animate: false,
                    playing: true,
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
        }
      }
    });
  });

  group('Track search, public iTunes catalog & Playlist Builder UI', () {
    test('SpotifyClient.searchTracks clamps limit<=10 and falls back from structured query', () async {
      final authStore = StreamingAuthStore(p.join(tempDir.path, 'sp_auth.json'));
      authStore.save(
        const StreamingAuthData(
          spotifyClientId: 'cid',
          spotifyAccessToken: 'tok',
          spotifyExpiresAt: 4102444800,
        ),
      );
      final queries = <String>[];
      final limits = <String>[];
      final client = SpotifyClient(
        authStore: authStore,
        http: (method, uri, headers, body) async {
          queries.add(uri.queryParameters['q'] ?? '');
          limits.add(uri.queryParameters['limit'] ?? '');
          if ((uri.queryParameters['q'] ?? '').contains('artist:')) {
            return StreamingHttpResponse(200, jsonEncode({'tracks': {'items': []}}));
          }
          return StreamingHttpResponse(
            200,
            jsonEncode({
              'tracks': {
                'items': [
                  {
                    'uri': 'spotify:track:fb1',
                    'name': 'Wish You Were Here',
                    'duration_ms': 334000,
                    'artists': [{'name': 'Pink Floyd'}],
                  },
                ],
              },
            }),
          );
        },
      );
      final items = await client.searchTracks(
        artist: 'Pink Floyd',
        title: 'Wish You Were Here',
        limit: 50,
      );
      expect(items.length, 1);
      expect(items.first.title, 'Wish You Were Here');
      expect(limits.first, '10');
      expect(queries.length, 2);
      expect(queries[0], contains('artist:"Pink Floyd"'));
      expect(queries[1], 'Pink Floyd Wish You Were Here');
    });

    test('AppleMusicClient storefront, catalog omits Music-User-Token, public iTunes fallback', () async {
      expect(AppleMusicClient.defaultStorefront('de-AT'), 'at');
      expect(AppleMusicClient.defaultStorefront('en-GB'), 'gb');
      expect(AppleMusicClient.defaultStorefront('pt-BR'), 'br');

      final authStore = StreamingAuthStore(p.join(tempDir.path, 'am_auth.json'));
      authStore.save(
        const StreamingAuthData(
          appleDeveloperToken: 'dev-jwt',
          appleUserToken: 'user-tok-should-omit',
        ),
      );
      final seenHeaders = <Map<String, String>>[];
      final seenUris = <Uri>[];
      final client = AppleMusicClient(
        authStore: authStore,
        http: (method, uri, headers, body) async {
          seenHeaders.add(headers);
          seenUris.add(uri);
          if (uri.host == 'api.music.apple.com') {
            return StreamingHttpResponse(
              200,
              jsonEncode({
                'results': {
                  'songs': {
                    'data': [
                      {
                        'id': '123',
                        'attributes': {
                          'name': 'Money',
                          'artistName': 'Pink Floyd',
                          'url': 'https://music.apple.com/de/album/money/123',
                          'durationInMillis': 382000,
                        },
                      },
                    ],
                  },
                },
              }),
            );
          }
          return StreamingHttpResponse(
            200,
            jsonEncode({
              'results': [
                {
                  'trackId': 999,
                  'trackName': 'Time',
                  'artistName': 'Pink Floyd',
                  'trackViewUrl': 'https://music.apple.com/at/album/time/999',
                  'trackTimeMillis': 413000,
                },
              ],
            }),
          );
        },
      );

      final cat = await client.searchTracks(artist: 'Pink Floyd', storefront: 'de', limit: 25);
      expect(cat.length, 1);
      expect(seenUris.first.queryParameters['limit'], '10');
      expect(seenHeaders.first.containsKey('Music-User-Token'), isFalse);

      final pub = await client.searchPublicItunesTracks(artist: 'Pink Floyd', storefront: 'at');
      expect(pub.length, 1);
      expect(pub.first.title, 'Time');
      expect(pub.first.provider, StreamingProvider.appleMusic);
      expect(seenUris.last.host, 'itunes.apple.com');
      expect(seenUris.last.queryParameters['attribute'], 'artistTerm');
      expect(seenUris.last.queryParameters['country'], 'AT');
    });

    test('RadioModel.searchPlaylistCandidates round-robins across artists and marks saved duplicates', () async {
      final paths = RadioPaths(
        configDir: tempDir.path,
        cacheDir: tempDir.path,
        runtimeDir: tempDir.path,
      );
      final authStore = StreamingAuthStore(paths.streamingAuthFile);
      authStore.save(
        const StreamingAuthData(
          spotifyClientId: 'cid',
          spotifyAccessToken: 'tok',
          spotifyExpiresAt: 4102444800,
        ),
      );
      final spotify = SpotifyClient(
        authStore: authStore,
        http: (method, uri, headers, body) async {
          final q = uri.queryParameters['q'] ?? '';
          if (q.contains('Artist A')) {
            return StreamingHttpResponse(
              200,
              jsonEncode({
                'tracks': {
                  'items': [
                    {'uri': 'spotify:track:a1', 'name': 'A1', 'duration_ms': 180000, 'artists': [{'name': 'Artist A'}]},
                    {'uri': 'spotify:track:a2', 'name': 'A2', 'duration_ms': 180000, 'artists': [{'name': 'Artist A'}]},
                  ],
                },
              }),
            );
          }
          return StreamingHttpResponse(
            200,
            jsonEncode({
              'tracks': {
                'items': [
                  {'uri': 'spotify:track:b1', 'name': 'B1', 'duration_ms': 180000, 'artists': [{'name': 'Artist B'}]},
                  {'uri': 'spotify:track:b2', 'name': 'B2', 'duration_ms': 180000, 'artists': [{'name': 'Artist B'}]},
                ],
              },
            }),
          );
        },
      );
      final model = RadioModel(
        RadioServices(
          paths: paths,
          settings: SettingsStore(paths.settingsFile),
          favorites: FavoritesStore(paths.favoritesFile),
          lastStation: LastStationStore(paths.lastStationFile),
          playbackPublisher: PlaybackStatePublisher(paths.playbackStateFile),
          client: RadioBrowserClient(cacheFilePath: paths.stationsCacheFile),
          player: _FakePlayer(),
          streamingAuth: authStore,
          spotify: spotify,
          readLook: () async => {},
          autoLoadCatalog: false,
        ),
      );
      final existing = model.createAudioPlaylist('Saved')!;
      model.addStreamingItemToPlaylist(
        existing.id,
        const StreamingItem(
          id: 'spotify:track:a1',
          provider: StreamingProvider.spotify,
          kind: StreamingItemKind.track,
          title: 'A1',
          uri: 'spotify:track:a1',
        ),
      );

      final res = await model.searchPlaylistCandidates(
        PlaylistSearchRequest(
          targetPlaylistId: existing.id,
          artists: const ['Artist A', 'Artist B'],
          providers: const ['spotify'],
          limit: 4,
        ),
      );
      expect(res.candidates.map((c) => c.entry.title).toList(), ['A1', 'B1', 'A2', 'B2']);
      expect(res.candidates.first.alreadySaved, isTrue);
      expect(res.candidates[1].alreadySaved, isFalse);
      model.dispose();
    });

    testWidgets('PlaylistBuilderDialog does NOT auto-search on open, searches on click, saves atomically & undoes', (
      tester,
    ) async {
      final paths = RadioPaths(
        configDir: tempDir.path,
        cacheDir: tempDir.path,
        runtimeDir: tempDir.path,
      );
      var searchCalls = 0;
      final apple = AppleMusicClient(
        authStore: StreamingAuthStore(paths.streamingAuthFile),
        http: (method, uri, headers, body) async {
          searchCalls++;
          return StreamingHttpResponse(
            200,
            jsonEncode({
              'results': [
                {
                  'trackId': 11,
                  'trackName': 'Sultans of Swing',
                  'artistName': 'Dire Straits',
                  'trackViewUrl': 'https://music.apple.com/us/album/sultans/11',
                  'trackTimeMillis': 348000,
                },
                {
                  'trackId': 22,
                  'trackName': 'Bohemian Rhapsody',
                  'artistName': 'Queen',
                  'trackViewUrl': 'https://music.apple.com/us/album/bohemian/22',
                  'trackTimeMillis': 354000,
                },
              ],
            }),
          );
        },
      );
      final model = RadioModel(
        RadioServices(
          paths: paths,
          settings: SettingsStore(paths.settingsFile),
          favorites: FavoritesStore(paths.favoritesFile),
          lastStation: LastStationStore(paths.lastStationFile),
          playbackPublisher: PlaybackStatePublisher(paths.playbackStateFile),
          client: RadioBrowserClient(cacheFilePath: paths.stationsCacheFile),
          player: _FakePlayer(),
          appleMusic: apple,
          readLook: () async => {},
          autoLoadCatalog: false,
        ),
      );

      await tester.binding.setSurfaceSize(const Size(720, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () => showPlaylistBuilderDialog(
                  ctx,
                  model,
                  initialAction: const RadioAiPlaylistAction(
                    kind: RadioAiPlaylistActionKind.create,
                    label: 'Build Classics',
                    name: 'Evening Classics',
                    artists: ['Dire Straits'],
                    providers: ['apple_music'],
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      // Zero outbound requests on open!
      expect(searchCalls, 0);
      expect(find.byKey(const ValueKey('playlist-builder-dialog')), findsOneWidget);

      // Edit name and click Search & Preview
      await tester.enterText(find.byKey(const ValueKey('builder-playlist-name')), 'Rock Night');
      await tester.tap(find.byKey(const ValueKey('builder-search-btn')));
      await tester.pumpAndSettle();

      expect(searchCalls, 1);
      expect(find.text('Sultans of Swing'), findsOneWidget);
      expect(find.text('Bohemian Rhapsody'), findsOneWidget);

      // Uncheck second track, then click "Search more" with empty input:
      // existing selection must be preserved (not cleared/reset).
      await tester.tap(find.byKey(const ValueKey('builder-result-1')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('builder-search-btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('builder-search-btn')));
      await tester.pumpAndSettle();
      expect(searchCalls, 2);

      await tester.tap(find.byKey(const ValueKey('builder-save-btn')));
      await tester.pumpAndSettle();

      expect(model.audioPlaylists.length, 1);
      expect(model.audioPlaylists.first.name, 'Rock Night');
      expect(model.audioPlaylists.first.items.map((e) => e.title).toList(), ['Sultans of Swing']);

      // Undo restores empty state
      expect(model.undoLastPlaylistCommand().ok, isTrue);
      expect(model.audioPlaylists, isEmpty);

      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
    });

    testWidgets('PlaylistsPanel sorts, duplicates, multi-select removes, and clears', (
      tester,
    ) async {
      final paths = RadioPaths(
        configDir: tempDir.path,
        cacheDir: tempDir.path,
        runtimeDir: tempDir.path,
      );
      final model = RadioModel(
        RadioServices(
          paths: paths,
          settings: SettingsStore(paths.settingsFile),
          favorites: FavoritesStore(paths.favoritesFile),
          lastStation: LastStationStore(paths.lastStationFile),
          playbackPublisher: PlaybackStatePublisher(paths.playbackStateFile),
          client: RadioBrowserClient(cacheFilePath: paths.stationsCacheFile),
          player: _FakePlayer(),
          readLook: () async => {},
          autoLoadCatalog: false,
        ),
      );
      final pl = model.createAudioPlaylist('Mix')!;
      model.addStreamingItemToPlaylist(
        pl.id,
        const StreamingItem(
          id: 'spotify:track:z',
          provider: StreamingProvider.spotify,
          kind: StreamingItemKind.track,
          title: 'Zulu',
          subtitle: 'Betsy',
          uri: 'spotify:track:z',
        ),
      );
      model.addStreamingItemToPlaylist(
        pl.id,
        const StreamingItem(
          id: 'spotify:track:a',
          provider: StreamingProvider.spotify,
          kind: StreamingItemKind.track,
          title: 'Alpha',
          subtitle: 'Aaron',
          uri: 'spotify:track:a',
        ),
      );

      await tester.binding.setSurfaceSize(const Size(600, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: PlaylistsPanel(model: model))),
      );
      await tester.pumpAndSettle();

      // Open playlist detail
      await tester.tap(find.byKey(ValueKey('playlist-row-${pl.id}')));
      await tester.pumpAndSettle();

      // Open Sort menu (verifies IgnorePointer fix) and pick Title A–Z
      await tester.tap(find.byKey(ValueKey('playlist-sort-menu-${pl.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Title A–Z'));
      await tester.pumpAndSettle();
      expect(model.audioPlaylistById(pl.id)!.items.map((e) => e.title).toList(), ['Alpha', 'Zulu']);

      // Multi-select remove first item
      await tester.tap(find.byKey(ValueKey('playlist-select-mode-${pl.id}')));
      await tester.pumpAndSettle();
      final firstEntryId = model.audioPlaylistById(pl.id)!.items.first.id;
      await tester.tap(find.byKey(ValueKey('pl-entry-$firstEntryId')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('playlist-remove-selected-${pl.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('playlist-remove-selected-confirm')));
      await tester.pumpAndSettle();
      expect(model.audioPlaylistById(pl.id)!.items.map((e) => e.title).toList(), ['Zulu']);

      // Duplicate via More menu
      await tester.tap(find.byKey(ValueKey('playlist-more-menu-${pl.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Duplicate'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('playlist-name-dialog-confirm')));
      await tester.pumpAndSettle();
      expect(model.audioPlaylists.length, 2);

      // Clear via More menu on active duplicated playlist
      final dupId = model.audioPlaylists.last.id;
      await tester.tap(find.byKey(ValueKey('playlist-more-menu-$dupId')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clear playlist'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('playlist-clear-confirm')));
      await tester.pumpAndSettle();
      expect(model.audioPlaylistById(dupId)!.items, isEmpty);

      await tester.pumpWidget(const SizedBox.shrink());
      model.dispose();
    });
  });
}
