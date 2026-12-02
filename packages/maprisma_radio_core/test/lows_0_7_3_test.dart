// Hostile-input / regression tests for the Low findings left after 0.7.2 (fixed in 0.7.3).
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:test/test.dart';

bool _hasControl(String s) => s.runes.any((r) => r < 0x20 || (r >= 0x7f && r <= 0x9f));

RadioStation _station({String name = 'Radio One', String uuid = 'u-1'}) => RadioStation(
  uuid: uuid,
  name: name,
  streamUrl: 'https://example.org/live',
);

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('radio-lows-073-'));
  tearDown(() => dir.deleteSync(recursive: true));

  group('SongLogStore.record', () {
    test('a long station name sent as the ICY title is not logged as a song', () {
      final longName = 'N' * 220; // 181–256 characters: kept as name, clipped as title
      final store = SongLogStore('${dir.path}/songs.json');
      expect(store.record(_station(name: longName), longName), isFalse);
      expect(store.isEmpty, isTrue);
      expect(store.record(_station(name: longName), 'Real Song'), isTrue);
    });
  });

  group('nicknames made only of control characters clear the nickname', () {
    const hostile = '\u0001\u0002\n\t\u0085';

    test('FavoritesStore.rename', () {
      final store = FavoritesStore('${dir.path}/fav.json')..add(_station());
      store.rename('u-1', 'Nick');
      expect(store.items.first.customName, 'Nick');
      expect(store.rename('u-1', hostile), isTrue);
      expect(store.items.first.customName, isNull);
      store.rename('u-1', 'A\u0007\nB');
      expect(store.items.first.customName, 'A B');
    });

    test('HistoryStore.renameStation', () {
      final store = HistoryStore('${dir.path}/history.json')..record(_station());
      store.renameStation('u-1', 'Nick');
      expect(store.items.first.station.customName, 'Nick');
      store.renameStation('u-1', hostile);
      expect(store.items.first.station.customName, isNull);
    });

    test('player updateStationLabel', () {
      final player = FakeRadioPlayer();
      addTearDown(player.dispose);
      player.setSelectedStation(_station().copyWith(customName: 'Nick'));
      player.updateStationLabel('u-1', hostile);
      expect(player.snapshot.station!.customName, isNull);
      player.updateStationLabel('u-1', 'X' * 400);
      expect(player.snapshot.station!.customName!.length, maxStationLabelLength);
    });
  });

  group('FavoritesStore.save', () {
    test('a write error (unwritable folder) does not escape', () {
      final ro = Directory('${dir.path}/ro')..createSync();
      Process.runSync('chmod', ['0500', ro.path]);
      addTearDown(() => Process.runSync('chmod', ['0700', ro.path]));
      final store = FavoritesStore('${ro.path}/sub/fav.json');
      expect(() => store.add(_station()), returnsNormally);
      expect(store.contains('u-1'), isTrue);
      expect(() => store.rename('u-1', 'x'), returnsNormally);
      expect(() => store.remove('u-1'), returnsNormally);
    });
  });

  group('country, state, countryCode, codec, language, tags', () {
    final dirty = 'Ger\u0000many\n\u001b[31m${'x' * 500}';

    void expectClean(RadioStation st) {
      for (final v in [st.country, st.state, st.countryCode, st.codec, st.language, ...st.tags]) {
        expect(_hasControl(v), isFalse, reason: v);
      }
      expect(st.country.length, lessThanOrEqualTo(maxPlaceLabelLength));
      expect(st.state.length, lessThanOrEqualTo(maxPlaceLabelLength));
      expect(st.language.length, lessThanOrEqualTo(maxPlaceLabelLength));
      expect(st.countryCode.length, lessThanOrEqualTo(maxCountryCodeLength));
      expect(st.codec.length, lessThanOrEqualTo(maxCodecLength));
      for (final t in st.tags) {
        expect(t.length, lessThanOrEqualTo(maxTagLength));
        expect(t, isNotEmpty);
      }
    }

    test('Radio Browser', () {
      final st = RadioStation.fromRadioBrowserJson({
        'stationuuid': 'rb-1',
        'name': 'Name',
        'url_resolved': 'https://example.org/s',
        'country': dirty,
        'state': dirty,
        'countrycode': 'd\u0001e$dirty',
        'codec': 'mp3\n$dirty',
        'language': dirty,
        'tags': 'jazz,\u0001\u0002,${'t' * 300},rock\nroll',
      })!;
      expectClean(st);
      expect(st.country.startsWith('Ger many'), isTrue);
      expect(st.tags, contains('rock roll'));
    });

    test('cache / favorites JSON', () {
      final st = RadioStation.fromJson({
        'uuid': 'c-1',
        'name': 'Name',
        'streamUrl': 'https://example.org/s',
        'country': dirty,
        'state': dirty,
        'countryCode': dirty,
        'codec': dirty,
        'language': dirty,
        'tags': ['ok', '\u0007', 't' * 300, 'a\nb'],
      })!;
      expectClean(st);
      expect(st.tags, ['ok', 't' * maxTagLength, 'a b']);
      final again = RadioStation.fromJson(jsonDecode(jsonEncode(st.toJson())) as Map<String, dynamic>)!;
      expectClean(again);
    });

    test('custom stations (imports)', () {
      final st = createCustomStation(
        name: 'n',
        streamUrl: 'https://example.org/c',
        country: dirty,
        countryCode: dirty,
        state: dirty,
        tags: ['\u0000', 'pop\r\n'],
      )!;
      expectClean(st);
      expect(st.tags, ['pop']);
    });

    test('episode stations', () {
      final st = AudioContribution(
        id: 'e1',
        title: 'T',
        broadcaster: dirty,
        showTitle: dirty,
        language: dirty,
        audioUrl: 'https://example.org/e.mp3',
        providerId: 'p',
      ).toStation();
      expectClean(st);
    });
  });

  group('episode titles, show titles and broadcasters are cleaned', () {
    final evil = 'Line\u0000one\n\u001b]0;pwn\u0007${'z' * 400}';

    void expectCleanEpisode(AudioContribution c) {
      for (final v in [c.title, c.showTitle, c.broadcaster, c.summary, c.language, c.publishedAt]) {
        expect(_hasControl(v), isFalse, reason: v);
      }
      expect(c.title.length, lessThanOrEqualTo(maxStationLabelLength));
      expect(c.showTitle.length, lessThanOrEqualTo(maxStationLabelLength));
      expect(c.broadcaster.length, lessThanOrEqualTo(maxStationLabelLength));
      expect(c.summary.length, lessThanOrEqualTo(maxSummaryLength));
    }

    test('ARD Audiothek', () {
      final items = ArdAudiothekProvider.parseResponse({
        'data': {
          'search': {
            'items': {
              'nodes': [
                {
                  'id': '1',
                  'title': evil,
                  'summary': evil,
                  'audios': [
                    {'url': 'https://example.org/a.mp3'},
                  ],
                  'programSet': {
                    'title': evil,
                    'publicationService': {'title': 'WDR\u0000$evil'},
                  },
                },
              ],
            },
          },
        },
      });
      expect(items, hasLength(1));
      expectCleanEpisode(items.single);
      expect(items.single.title.startsWith('Line one'), isTrue);
    });

    test('ARD title of only control characters is skipped', () {
      final items = ArdAudiothekProvider.parseResponse({
        'data': {
          'search': {
            'items': {
              'nodes': [
                {
                  'id': '1',
                  'title': '\u0001\u0002',
                  'audios': [
                    {'url': 'https://example.org/a.mp3'},
                  ],
                },
              ],
            },
          },
        },
      });
      expect(items, isEmpty);
    });

    test('RSS', () {
      const feed = CuratedRssFeed(
        id: 'f',
        broadcaster: 'Dlf',
        broadcasterGroup: 'Dlf',
        showTitle: 'Show',
        language: 'de',
        url: 'https://example.org/feed.xml',
      );
      final xml =
          '<rss><channel><item><title>A&#1;B\u0002C ${'q' * 400}</title>'
          '<description>S&#27;[31m\u0003x</description>'
          '<enclosure url="https://example.org/e.mp3" /></item></channel></rss>';
      final items = PublicRadioRssProvider.parseRssXml(xml, feed: feed);
      expect(items, hasLength(1));
      expectCleanEpisode(items.single);
    });

    test('iTunes', () {
      final items = ItunesPodcastProvider.parseResponse({
        'results': [
          {
            'episodeUrl': 'https://example.org/i.mp3',
            'trackName': evil,
            'collectionName': evil,
            'description': evil,
            'trackId': 7,
          },
        ],
      });
      expect(items, hasLength(1));
      expectCleanEpisode(items.single);
    });

    test('AudioContribution.fromJson (cache, queue)', () {
      final c = AudioContribution.fromJson({
        'id': 'x',
        'title': evil,
        'broadcaster': evil,
        'showTitle': evil,
        'summary': evil * 3,
        'publishedAt': evil,
        'language': evil,
        'audioUrl': 'https://example.org/q.mp3',
        'providerId': 'p',
      })!;
      expectCleanEpisode(c);
      expect(c.language.length, lessThanOrEqualTo(16));
      expect(
        AudioContribution.fromJson({
          'id': 'x',
          'title': '\u0000\n',
          'audioUrl': 'https://example.org/q.mp3',
          'providerId': 'p',
        }),
        isNull,
      );
    });

    test('summary cut keeps surrogate pairs whole', () {
      final items = ItunesPodcastProvider.parseResponse({
        'results': [
          {
            'episodeUrl': 'https://example.org/i.mp3',
            'trackName': 't',
            'description': '${'a' * (maxSummaryLength - 2)}😀😀😀',
          },
        ],
      });
      final s = items.single.summary;
      expect(s.endsWith('…'), isTrue);
      final last = s.codeUnitAt(s.length - 2);
      expect(last >= 0xd800 && last <= 0xdbff, isFalse);
    });
  });
}
