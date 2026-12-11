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
  }) async => const TopicHttpResponse(statusCode: 404, body: '');
}

void main() {
  const validChannelId = 'UC1234567890abcdefghij12';
  const validVideoId = 'dQw4w9WgXcQ';

  group('YouTube ID and URL validation', () {
    test('extracts valid channel IDs, handles, and video IDs and rejects unsafe inputs', () {
      expect(extractYouTubeChannelId(validChannelId), validChannelId);
      expect(
        extractYouTubeChannelId('https://www.youtube.com/channel/$validChannelId'),
        validChannelId,
      );
      expect(
        extractYouTubeChannelId(
          'https://www.youtube.com/feeds/videos.xml?channel_id=$validChannelId',
        ),
        validChannelId,
      );
      expect(extractYouTubeChannelId('http://www.youtube.com/channel/$validChannelId'), isNull);
      expect(extractYouTubeChannelId('https://evil.example/channel/$validChannelId'), isNull);
      expect(extractYouTubeChannelId('UCshort'), isNull);

      expect(extractYouTubeHandleUrl('@ScienceTalk'), 'https://www.youtube.com/@ScienceTalk');
      expect(
        extractYouTubeHandleUrl('https://www.youtube.com/@ScienceTalk/videos'),
        'https://www.youtube.com/@ScienceTalk',
      );
      expect(extractYouTubeHandleUrl('http://www.youtube.com/@ScienceTalk'), isNull);
      expect(extractYouTubeHandleUrl('https://evil.example/@ScienceTalk'), isNull);

      expect(extractYouTubeVideoId(validVideoId), validVideoId);
      expect(extractYouTubeVideoId('yt_$validVideoId'), validVideoId);
      expect(
        extractYouTubeVideoId('https://www.youtube.com/watch?v=$validVideoId'),
        validVideoId,
      );
      expect(extractYouTubeVideoId('https://youtu.be/$validVideoId'), validVideoId);
      expect(extractYouTubeVideoId('http://youtu.be/$validVideoId'), isNull);
      expect(isYouTubeUrl('https://www.youtube.com/@Test'), isTrue);
      expect(isYouTubeUrl('https://youtu.be/$validVideoId'), isTrue);
      expect(isYouTubeUrl('https://example.org/feed.xml'), isFalse);
    });
  });

  group('YouTube Atom XML parser', () {
    test('parses valid Atom feed into AudioContributions and refuses XXE', () {
      const atom = '''<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns:yt="http://www.youtube.com/xml/schemas/2015"
      xmlns:media="http://search.yahoo.com/mrss/"
      xmlns="http://www.w3.org/2005/Atom">
  <yt:channelId>$validChannelId</yt:channelId>
  <title>Physics Weekly</title>
  <entry>
    <yt:videoId>$validVideoId</yt:videoId>
    <title>Fusion Breakthrough Explained</title>
    <published>2026-12-10T18:00:00+00:00</published>
    <author><name>Dr. Ada</name></author>
    <media:group>
      <media:description>Deep dive into stellarators.</media:description>
      <media:thumbnail url="https://i.ytimg.com/vi/$validVideoId/hqdefault.jpg" />
    </media:group>
  </entry>
  <entry>
    <yt:videoId>bad</yt:videoId>
    <title>Should be skipped</title>
  </entry>
</feed>''';

      final feed = parseYouTubeAtomXml(
        atom,
        expectedChannelId: validChannelId,
        handle: '@PhysicsWeekly',
      );
      expect(feed.channel.id, validChannelId);
      expect(feed.channel.title, 'Physics Weekly');
      expect(feed.channel.handle, '@PhysicsWeekly');
      expect(feed.entries.length, 1);
      final ep = feed.entries.first;
      expect(ep.id, 'yt_$validVideoId');
      expect(ep.providerId, 'youtube_audio');
      expect(ep.audioUrl, 'https://www.youtube.com/watch?v=$validVideoId');
      expect(ep.broadcaster, 'Dr. Ada');
      expect(ep.coverUrl, 'https://i.ytimg.com/vi/$validVideoId/hqdefault.jpg');

      // Canonical bookmark key stays yt:<videoId> even after direct URL resolution.
      final resolved = AudioContribution(
        id: ep.id,
        title: ep.title,
        broadcaster: ep.broadcaster,
        showTitle: ep.showTitle,
        audioUrl: 'https://rr1---sn-example.googlevideo.com/videoplayback?expire=123',
        webUrl: ep.webUrl,
        providerId: 'youtube_audio',
      );
      expect(podcastProgressKey(ep), 'yt:$validVideoId');
      expect(podcastProgressKey(resolved), 'yt:$validVideoId');

      const xxe = '<!DOCTYPE foo [<!ENTITY x "boom">]><feed><title>&x;</title></feed>';
      expect(
        () => parseYouTubeAtomXml(xxe, expectedChannelId: validChannelId),
        throwsA(isA<TopicSearchException>()),
      );
    });
  });

  group('YouTubeClient hardened yt-dlp wrapper', () {
    test('passes hardened flags and rejects unsafe or non-HTTPS resolved URLs', () async {
      final recordedArgs = <List<String>>[];
      var nextStdout = 'https://rr1---sn-test.googlevideo.com/videoplayback?id=1\n';

      final client = YouTubeClient(
        http: _FakeHttp((_) => const TopicHttpResponse(statusCode: 200, body: '')),
        detectTool: () => const ToolInstallStatus(
          installed: true,
          binaryPath: '/usr/bin/yt-dlp',
        ),
        commandRunner: (exe, args, timeout) async {
          expect(exe, '/usr/bin/yt-dlp');
          recordedArgs.add(args);
          return YouTubeCommandResult(exitCode: 0, stdout: nextStdout, stderr: '');
        },
      );

      final url = await client.resolveAudioStreamUrl(validVideoId);
      expect(url, startsWith('https://rr1---sn-test.googlevideo.com/'));
      expect(recordedArgs.last, containsAllInOrder([
        '--ignore-config',
        '--no-plugin-dirs',
        '--no-playlist',
        '--no-warnings',
      ]));
      expect(recordedArgs.last.last, 'https://www.youtube.com/watch?v=$validVideoId');

      // Non-HTTPS URL from yt-dlp must be refused.
      nextStdout = 'http://rr1---sn-test.googlevideo.com/audio.webm\n';
      await expectLater(
        () => client.resolveAudioStreamUrl(validVideoId),
        throwsA(isA<TopicSearchException>()),
      );

      // Loopback / LAN URL from yt-dlp must be refused.
      nextStdout = 'https://127.0.0.1/secret\n';
      await expectLater(
        () => client.resolveAudioStreamUrl(validVideoId),
        throwsA(isA<TopicSearchException>()),
      );

      // Handle resolution passes --playlist-items 0 and validates UC... ID.
      nextStdout = '$validChannelId\n';
      final resolvedId = await client.resolveHandleToChannelId('@ScienceTalk');
      expect(resolvedId, validChannelId);
      expect(recordedArgs.last, containsAllInOrder([
        '--ignore-config',
        '--no-plugin-dirs',
        '--playlist-items',
        '0',
        '--print',
        'channel_id',
        '--',
        'https://www.youtube.com/@ScienceTalk',
      ]));
    });

    test('fails cleanly without spawning when yt-dlp is missing', () async {
      var ran = false;
      final client = YouTubeClient(
        http: _FakeHttp((_) => const TopicHttpResponse(statusCode: 200, body: '')),
        detectTool: () => const ToolInstallStatus(installed: false),
        commandRunner: (_, _, _) async {
          ran = true;
          return const YouTubeCommandResult(exitCode: 0, stdout: '', stderr: '');
        },
      );
      await expectLater(
        () => client.resolveAudioStreamUrl(validVideoId),
        throwsA(isA<TopicSearchException>()),
      );
      expect(ran, isFalse);
    });
  });

  group('YouTubeChannelStore & Ask AI privacy', () {
    test('persists channels atomically and omits youtube_audio from Ask AI unless approved', () {
      final tmp = Directory.systemTemp.createTempSync('radio_yt_store_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final path = p.join(tmp.path, 'youtube_channels.json');
      final store = YouTubeChannelStore(path);
      expect(
        store.subscribe(
          const YouTubeChannel(
            id: validChannelId,
            title: 'Private Research Channel',
            handle: '@PrivateResearch',
          ),
        ),
        isTrue,
      );

      final reloaded = YouTubeChannelStore(path);
      expect(reloaded.channels.length, 1);
      expect(reloaded.channels.first.title, 'Private Research Channel');
      expect(reloaded.isSubscribed(validChannelId), isTrue);
      expect(reloaded.unsubscribe(validChannelId), isTrue);
      expect(reloaded.channels, isEmpty);

      final ytItem = AudioContribution(
        id: 'yt_$validVideoId',
        title: 'Private Internal YouTube Talk',
        broadcaster: 'Private Channel',
        showTitle: 'Private Channel',
        audioUrl: 'https://www.youtube.com/watch?v=$validVideoId',
        providerId: 'youtube_audio',
      );
      final prompt = buildRadioAiPrompt(
        category: RadioAiCategory.podcasts,
        userPrompt: 'Suggest science shows',
        languageCode: 'en',
        playback: PlaybackSnapshot(
          status: PlaybackStatus.playing,
          isOnDemand: true,
          contribution: ytItem,
        ),
        topicQueue: [ytItem],
        includePrivateNames: false,
      );
      expect(prompt, isNot(contains('Private Internal YouTube Talk')));
    });
  });
}
