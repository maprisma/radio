import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_radio/radio_model.dart';
import 'package:maprisma_radio/services.dart';
import 'package:maprisma_radio/settings_store.dart';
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
}
