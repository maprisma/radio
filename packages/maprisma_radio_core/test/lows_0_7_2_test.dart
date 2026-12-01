// Hostile-input tests for the Low findings fixed in 0.7.2 (agy review of 2026-12-01).
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:test/test.dart';

int _deadPid() {
  for (var p = 4194000; p > 1000; p--) {
    if (!Directory('/proc/$p').existsSync()) return p;
  }
  throw StateError('no free pid');
}

bool _hasControl(String s) => s.runes.any((r) => r < 0x20 || (r >= 0x7f && r <= 0x9f));

void main() {
  group('orphan mpv socket cleanup', () {
    late Directory root;
    setUp(() => root = Directory.systemTemp.createTempSync('radio-lows-'));
    tearDown(() => root.deleteSync(recursive: true));

    Future<(String, ServerSocket)> orphanIn(String dir) async {
      final path = '$dir/mpv-${_deadPid()}.sock';
      final server = await ServerSocket.bind(InternetAddress(path, type: InternetAddressType.unix), 0);
      server.listen((c) => c.destroy());
      return (path, server);
    }

    test('a shared (0755) folder is left alone', () async {
      final shared = Directory('${root.path}/shared')..createSync();
      Process.runSync('chmod', ['0755', shared.path]);
      final (sock, server) = await orphanIn(shared.path);
      addTearDown(server.close);
      await MpvRadioPlayer.cleanupOrphanSockets(shared.path);
      expect(FileSystemEntity.typeSync(sock, followLinks: false), FileSystemEntityType.unixDomainSock);
    });

    test('a link to a private folder is left alone', () async {
      final private = Directory('${root.path}/private')..createSync();
      Process.runSync('chmod', ['0700', private.path]);
      final link = Link('${root.path}/link')..createSync(private.path);
      final (sock, server) = await orphanIn(private.path);
      addTearDown(server.close);
      await MpvRadioPlayer.cleanupOrphanSockets(link.path);
      expect(FileSystemEntity.typeSync(sock, followLinks: false), FileSystemEntityType.unixDomainSock);
    });

    test('an own 0700 folder is cleaned', () async {
      final private = Directory('${root.path}/own')..createSync();
      Process.runSync('chmod', ['0700', private.path]);
      final (sock, server) = await orphanIn(private.path);
      addTearDown(server.close);
      await MpvRadioPlayer.cleanupOrphanSockets(private.path);
      expect(FileSystemEntity.typeSync(sock, followLinks: false), FileSystemEntityType.notFound);
      // a missing folder is no error
      await MpvRadioPlayer.cleanupOrphanSockets('${root.path}/missing');
    });
  });

  group('playlist import cap', () {
    late Directory root;
    setUp(() => root = Directory.systemTemp.createTempSync('radio-lows-'));
    tearDown(() => root.deleteSync(recursive: true));

    test('a full favorites export (> 512 KiB) imports again', () {
      final stations = [
        for (var i = 0; i < maxFavorites; i++)
          RadioStation(
            uuid: 'u$i',
            name: 'Station $i ${'x' * 200}',
            streamUrl: 'https://example.org/$i.mp3',
            homepage: 'https://example.org/home/$i',
          ),
      ];
      final file = '${root.path}/export/favorites.json';
      exportJsonFavoritesFile(file, stations);
      expect(File(file).lengthSync(), greaterThan(512 * 1024));
      expect(File(file).lengthSync(), lessThan(maxPlaylistFileBytes));
      final back = importPlaylistFile(file);
      expect(back.length, maxFavorites);
      expect(back.last.uuid, 'u${maxFavorites - 1}');
    });

    test('files over the cap and bad entries fail safely', () {
      final big = File('${root.path}/big.m3u')
        ..writeAsStringSync('#EXTM3U\n${'#' * (maxPlaylistFileBytes + 1)}\nhttps://example.org/a.mp3\n');
      expect(importPlaylistFile(big.path), isEmpty);
      final mixed = File('${root.path}/mixed.json')
        ..writeAsStringSync(
          '{"favorites":[{"uuid":"a","name":"A","streamUrl":"https://example.org/a"},'
          '{"uuid":7,"name":[1],"streamUrl":{}},"junk",'
          '{"uuid":"b","name":"B","streamUrl":"https://example.org/b","bitrate":1e400}]}',
        );
      expect(importPlaylistFile(mixed.path).map((s) => s.uuid), ['a', 'b']);
    });
  });

  group('per-entry guards', () {
    late Directory root;
    setUp(() => root = Directory.systemTemp.createTempSync('radio-lows-'));
    tearDown(() => root.deleteSync(recursive: true));

    const station = '{"uuid":"%","name":"N%","streamUrl":"https://example.org/%"}';
    String st(String id) => station.replaceAll('%', id);

    test('one bad history entry never drops the file', () {
      final file = File('${root.path}/history.json')
        ..writeAsStringSync(
          '{"history":['
          '{"station":${st('a')},"lastTitle":"Song","playedAtMs":1700000000000},'
          '{"station":${st('b')},"lastTitle":42,"playedAtMs":"soon"},'
          '{"station":${st('c')},"lastTitle":"x","playedAtMs":1e400},'
          '{"station":"nope"},7,null,'
          '{"station":${st('d')},"lastTitle":"Line\\u0000one\\nTwo","playedAtMs":-5}'
          ']}',
        );
      final items = HistoryStore(file.path).load();
      expect(items.map((e) => e.station.uuid), ['a', 'b', 'c', 'd']);
      expect(items[0].playedAtMs, 1700000000000);
      expect(items[1].lastTitle, '');
      expect(items[1].playedAtMs, 0);
      expect(items[2].playedAtMs, 0); // Infinity is no time
      expect(items[3].lastTitle, 'Line one Two');
      expect(items[3].playedAtMs, 0);
    });

    test('one bad song-log entry never drops the file', () {
      final file = File('${root.path}/songs.json')
        ..writeAsStringSync(
          '{"songs":['
          '{"title":"Ok","stationName":"FIP","stationUuid":"u1","heardAtMs":1700000000000},'
          '{"title":"Typed","stationName":5,"station_name":"Alt","stationUuid":[1],"heardAtMs":"x"},'
          '{"title":7},{"title":"Inf","heardAtMs":1e400},"junk",'
          '{"title":"Secs","heard_at":1700000000}'
          ']}',
        );
      final items = SongLogStore(file.path).load();
      expect(items.map((e) => e.title), ['Ok', 'Typed', 'Inf', 'Secs']);
      expect(items[1].stationName, 'Alt');
      expect(items[1].stationUuid, '');
      expect(items[1].heardAtMs, 0);
      expect(items[2].heardAtMs, 0);
      expect(items[3].heardAtMs, 1700000000000);
    });
  });

  group('station names', () {
    final hostile = 'Evil\u0000FM\r\n\u0007\u001b[31m\u0085\u009b ${'Z' * 1000}';

    test('directory, cache and import names are clean and capped', () {
      final fromRb = RadioStation.fromRadioBrowserJson({
        'stationuuid': '96062a7b-0601-11e8-ae97-52543be04c81',
        'name': hostile,
        'url': 'https://example.org/s',
      })!;
      final fromJson = RadioStation.fromJson({
        'uuid': 'x',
        'name': hostile,
        'streamUrl': 'https://example.org/s',
        'customName': 'Nick\u0000\nname',
        'group': 'G\u009broup ${'g' * 400}',
      })!;
      for (final name in [fromRb.name, fromJson.name, fromJson.customName!, fromJson.group!]) {
        expect(_hasControl(name), isFalse, reason: jsonEncode(name));
        expect(name.length, lessThanOrEqualTo(maxStationLabelLength));
      }
      expect(fromJson.name, startsWith('Evil FM [31m Z'));
      expect(fromJson.customName, 'Nick name');
      final renamed = fromJson.copyWith(customName: 'A\u0007B', group: 'x\ny');
      expect(renamed.customName, 'A B');
      expect(renamed.group, 'x y');
    });

    test('playlists, custom stations and episodes are cleaned too', () {
      final m3u = parseM3uPlaylist('#EXTM3U\n#EXTINF:-1,Bad\u0007Name\u009b\nhttps://example.org/a.mp3\n');
      expect(m3u.single.name, 'Bad Name');
      final custom = createCustomStation(name: hostile, streamUrl: 'https://example.org/c', group: '\u0000')!;
      expect(_hasControl(custom.name), isFalse);
      expect(custom.name.length, lessThanOrEqualTo(maxStationLabelLength));
      expect(custom.group, isNull);
      final episode = AudioContribution(
        id: 'e1',
        title: hostile,
        broadcaster: 'B',
        audioUrl: 'https://example.org/e.mp3',
        providerId: 'p',
      ).toStation();
      expect(_hasControl(episode.name), isFalse);
      expect(episode.name.length, lessThanOrEqualTo(maxStationLabelLength));
    });

    test('the cap never splits a surrogate pair', () {
      final text = '${'a' * 255}\u{1F4FB}tail';
      final clean = cleanLabelText(text);
      expect(clean, 'a' * 255);
      expect(cleanLabelText('${'a' * 254}\u{1F4FB}tail'), '${'a' * 254}\u{1F4FB}');
      expect(cleanStreamTitle('x\u0000y'), 'x y');
    });
  });

  group('write paths keep surrogate pairs whole (agy round 1 Lows)', () {
    late Directory root;
    setUp(() => root = Directory.systemTemp.createTempSync('radio-lows-'));
    tearDown(() => root.deleteSync(recursive: true));

    bool loneHigh(String s) => s.isNotEmpty && (s.codeUnitAt(s.length - 1) & 0xfc00) == 0xd800;
    final station = RadioStation(uuid: 'u1', name: 'FIP', streamUrl: 'https://example.org/s');
    final cut = '${'a' * 179}\u{1F4FB}tail';

    test('history record and updateTrack', () {
      final history = HistoryStore('${root.path}/history.json');
      history.record(station, lastTitle: cut);
      expect(history.items.single.lastTitle, 'a' * 179);
      expect(history.updateTrack('u1', 'Bad\u0000title\nhere'), isTrue);
      expect(history.items.single.lastTitle, 'Bad title here');
      history.updateTrack('u1', '${'b' * 178}\u{1F4FB}tail');
      expect(history.items.single.lastTitle, '${'b' * 178}\u{1F4FB}');
      expect(utf8.decode(File('${root.path}/history.json').readAsBytesSync()), isNot(contains('\uFFFD')));
    });

    test('song log record', () {
      final songs = SongLogStore('${root.path}/songs.json');
      expect(songs.record(station, cut), isTrue);
      expect(songs.items.first.title, 'a' * 179);
      expect(loneHigh(songs.items.first.title), isFalse);
    });

    test('playback.json truncation', () {
      final file = '${root.path}/state/playback.json';
      final publisher = PlaybackStatePublisher(file);
      publisher.publish(PlaybackSnapshot(
        status: PlaybackStatus.playing,
        station: RadioStation(uuid: 'u2', name: '${'s' * 158}\u{1F4FB}x', streamUrl: 'https://example.org/s'),
        streamTitle: '${'t' * 238}\u{1F4FB}x',
      ));
      expect(File(file).existsSync(), isTrue);
      final raw = File(file).readAsStringSync();
      expect(raw, isNot(contains('\uFFFD')));
      final json = jsonDecode(raw) as Map<String, dynamic>;
      expect(json['station'], '${'s' * 158}…');
      expect(json['title'], '${'t' * 238}…');
    });

    test('control-only titles count as empty (agy round 2 Lows)', () {
      final history = HistoryStore('${root.path}/history.json');
      history.record(station, lastTitle: 'Song');
      expect(history.updateTrack('u1', '\u0000\u0007\u009b'), isFalse);
      history.record(station, lastTitle: '\u001b\u0000');
      expect(history.items.single.lastTitle, 'Song');
      final songs = SongLogStore('${root.path}/songs.json');
      expect(songs.record(station, '\u0000\u0007'), isFalse);
      expect(songs.record(station, 'FIP\u0000'), isFalse);
      expect(songs.items, isEmpty);
    });

    test('favorite group names keep surrogate pairs and drop controls', () {
      final favorites = FavoritesStore('${root.path}/favorites.json');
      favorites.add(station);
      favorites.setGroup('u1', '${'g' * 47}\u{1F4FB}rest');
      expect(favorites.items.single.group, 'g' * 47);
      favorites.setGroup('u1', '\u0000\u0007');
      expect(favorites.items.single.group, isNull);
    });

    test('episode titles reach the player cleaned', () {
      expect(cleanStreamTitle('Ep\u001b[2J\nisode ${'e' * 400}').length, lessThanOrEqualTo(256));
    });
  });
}
