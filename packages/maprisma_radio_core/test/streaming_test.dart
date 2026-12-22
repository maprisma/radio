import 'dart:io';

import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('PkcePair', () {
    test('generates valid verifier length and RFC 7636 S256 challenge', () {
      final pair = PkcePair.generate();
      expect(pair.codeVerifier.length, 64);
      expect(
        RegExp(r'^[A-Za-z0-9\-._~]+$').hasMatch(pair.codeVerifier),
        isTrue,
      );
      expect(pair.codeChallenge.contains('='), isFalse);
      expect(
        pair.codeChallenge,
        PkcePair.codeChallengeS256(pair.codeVerifier),
      );
      // Known RFC 7636 Appendix B test vector:
      const rfcVerifier = 'dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk';
      expect(
        PkcePair.codeChallengeS256(rfcVerifier),
        'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM',
      );
    });
  });

  group('StreamingItem', () {
    test('round-trips JSON and rejects unsafe URIs', () {
      const item = StreamingItem(
        id: 'spotify:playlist:37i9dQZF1DXcBWIGoYBM5M',
        provider: StreamingProvider.spotify,
        kind: StreamingItemKind.playlist,
        title: "Today's Top Hits",
        subtitle: 'Spotify',
        artworkUrl: 'https://i.scdn.co/image/ab67706f00000002test',
        uri: 'spotify:playlist:37i9dQZF1DXcBWIGoYBM5M',
        durationSec: 180,
      );

      final decoded = StreamingItem.fromJson(item.toJson());
      expect(decoded, item);

      final bad = StreamingItem.fromJson({
        'id': 'bad',
        'provider': 'spotify',
        'kind': 'track',
        'title': 'Bad',
        'uri': 'javascript:alert(1)',
      });
      expect(bad, isNull);
    });
  });

  group('StreamingFavoritesStore', () {
    test('persists add, toggle, remove atomically with 0600 permissions', () {
      final dir = Directory.systemTemp.createTempSync('streaming_favs_test_');
      addTearDown(() => dir.deleteSync(recursive: true));

      final file = p.join(dir.path, 'streaming_favorites.json');
      final store = StreamingFavoritesStore(file);
      expect(store.load(), isEmpty);

      const item = StreamingItem(
        id: 'apple:playlist:pl.u-1234',
        provider: StreamingProvider.appleMusic,
        kind: StreamingItemKind.playlist,
        title: 'Chill Mix',
        subtitle: 'Apple Music',
        uri: 'https://music.apple.com/us/playlist/chill-mix/pl.u-1234',
      );

      expect(store.add(item), isTrue);
      expect(store.add(item), isFalse);
      expect(store.contains(item.id), isTrue);

      final reloaded = StreamingFavoritesStore(file)..load();
      expect(reloaded.length, 1);
      expect(reloaded.items.first, item);

      if (Platform.isLinux) {
        final mode = File(file).statSync().mode & 0x1ff;
        expect(mode, 0x180); // 0600
      }

      expect(reloaded.toggle(item), isFalse);
      expect(reloaded.contains(item.id), isFalse);
      expect(reloaded.toggle(item), isTrue);
      expect(reloaded.remove(item.id), isTrue);
      expect(reloaded.isEmpty, isTrue);
    });
  });

  group('StreamingAuthStore', () {
    test('persists auth data with 0600 permissions and redacts toString', () {
      final dir = Directory.systemTemp.createTempSync('streaming_auth_test_');
      addTearDown(() => dir.deleteSync(recursive: true));

      final file = p.join(dir.path, 'streaming_auth.json');
      final store = StreamingAuthStore(file);
      const auth = StreamingAuthData(
        spotifyClientId: 'client-123',
        spotifyAccessToken: 'secret-access-token',
        spotifyRefreshToken: 'secret-refresh-token',
        spotifyExpiresAt: 1999999999,
        appleDeveloperToken: 'apple-dev-jwt',
        appleUserToken: 'apple-user-tok',
      );
      expect(auth.toString().contains('secret-access-token'), isFalse);
      expect(auth.toString().contains('apple-user-tok'), isFalse);

      store.save(auth);
      final loaded = store.load();
      expect(loaded.spotifyClientId, 'client-123');
      expect(loaded.spotifyAccessToken, 'secret-access-token');
      expect(loaded.appleUserToken, 'apple-user-tok');
      expect(loaded.isSpotifyConnected, isTrue);
      expect(loaded.isAppleMusicConnected, isTrue);

      if (Platform.isLinux) {
        final mode = File(file).statSync().mode & 0x1ff;
        expect(mode, 0x180); // 0600
      }

      store.clearSpotify();
      expect(store.load().isSpotifyConnected, isFalse);
      expect(store.load().isAppleMusicConnected, isTrue);
    });
  });

  group('ScheduleEntry streaming fields', () {
    test('round-trips streamingUri, streamingTitle, and streamingProvider and stays backwards-compatible', () {
      const item = StreamingItem(
        id: 'spotify:playlist:abc',
        provider: StreamingProvider.spotify,
        kind: StreamingItemKind.playlist,
        title: 'Morning Coffee',
        uri: 'spotify:playlist:abc',
      );
      final entry = ScheduleEntry(
        id: 'sched-001122334455',
        station: streamingPlaceholderStation(item),
        rule: ScheduleRule.repeating(ScheduleRepeat.daily, 8, 30),
        streamingUri: item.uri,
        streamingTitle: item.title,
        streamingProvider: item.provider.wire,
      );

      expect(entry.isStreaming, isTrue);
      expect(entry.title, 'Morning Coffee');

      final json = entry.toJson();
      final decoded = ScheduleEntry.fromJson(json);
      expect(decoded, isNotNull);
      expect(decoded!.streamingUri, 'spotify:playlist:abc');
      expect(decoded.streamingTitle, 'Morning Coffee');
      expect(decoded.streamingProvider, 'spotify');
      expect(decoded.isStreaming, isTrue);

      // Backwards compatibility: legacy schedule JSON without streaming fields
      final legacyJson = Map<String, dynamic>.from(json)
        ..remove('streaming_uri')
        ..remove('streaming_title')
        ..remove('streaming_provider');
      final legacy = ScheduleEntry.fromJson(legacyJson);
      expect(legacy, isNotNull);
      expect(legacy!.isStreaming, isFalse);
      expect(legacy.streamingUri, isNull);
    });
  });

  group('Hardening & edge cases', () {
    test('isSafeStreamingUri rejects quotes, backticks, backslashes, and whitespace', () {
      expect(isSafeStreamingUri('https://open.spotify.com/track/123'), isTrue);
      expect(isSafeStreamingUri('https://music.amazon.com/x"calc'), isFalse);
      expect(isSafeStreamingUri("https://music.amazon.com/x'calc"), isFalse);
      expect(isSafeStreamingUri('https://music.amazon.com/x`calc`'), isFalse);
      expect(isSafeStreamingUri(r'https://music.amazon.com/x\calc'), isFalse);
    });

    test('StreamingAuthStore.update preserves concurrent provider fields', () {
      final tmp = Directory.systemTemp.createTempSync('stream-auth-upd-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final store = StreamingAuthStore(p.join(tmp.path, 'auth.json'));
      store.update(
        (c) => c.copyWith(
          appleDeveloperToken: 'dev-jwt',
          appleUserToken: 'usr-tok',
        ),
      );
      final (next, ok) = store.update(
        (c) => c.copyWith(
          spotifyClientId: 'cid',
          spotifyAccessToken: 'sp-acc',
          spotifyRefreshToken: 'sp-ref',
        ),
      );
      expect(ok, isTrue);
      expect(next.appleDeveloperToken, 'dev-jwt');
      expect(next.appleUserToken, 'usr-tok');
      expect(next.spotifyAccessToken, 'sp-acc');
    });

    test('StreamingFavoritesStore.toggle returns false when at capacity', () {
      final tmp = Directory.systemTemp.createTempSync('stream-fav-cap-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final store = StreamingFavoritesStore(p.join(tmp.path, 'favs.json'));
      for (var i = 0; i < maxStreamingFavorites; i++) {
        expect(
          store.add(
            StreamingItem(
              id: 'spotify:track:$i',
              provider: StreamingProvider.spotify,
              kind: StreamingItemKind.track,
              title: 'Track $i',
              uri: 'spotify:track:$i',
            ),
          ),
          isTrue,
        );
      }
      final added = store.toggle(
        const StreamingItem(
          id: 'spotify:track:overflow',
          provider: StreamingProvider.spotify,
          kind: StreamingItemKind.track,
          title: 'Overflow',
          uri: 'spotify:track:overflow',
        ),
      );
      expect(added, isFalse);
    });

    test('StreamingFavoritesStore enforces 4 MiB serialized size cap', () {
      final tmp = Directory.systemTemp.createTempSync('stream-fav-bytes-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final store = StreamingFavoritesStore(p.join(tmp.path, 'favs.json'));
      expect(StreamingFavoritesStore.maxFileBytes, 4 * 1024 * 1024);
      final bigSubtitle = 'a' * (4 * 1024 * 1024);
      final added = store.add(
        StreamingItem(
          id: 'spotify:track:huge',
          provider: StreamingProvider.spotify,
          kind: StreamingItemKind.track,
          title: 'Huge',
          subtitle: bigSubtitle,
          uri: 'spotify:track:huge',
        ),
      );
      expect(added, isFalse);
      expect(store.items, isEmpty);
      expect(store.lastError, isNotNull);
    });
  });
}
