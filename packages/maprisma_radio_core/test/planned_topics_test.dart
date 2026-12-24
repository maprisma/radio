import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:test/test.dart';

void main() {
  final fixedNow = DateTime.utc(2026, 12, 24, 12, 0, 0);

  test('parsePodcastRssXml extracts liveItem, future pubDate, and trailer separately from episodes', () {
    const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0"
  xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"
  xmlns:p="https://podcastindex.org/namespace/1.0">
  <channel>
    <title>Science Weekly</title>
    <link>https://example.com/show</link>
    <language>en-US</language>
    <p:liveItem status="pending" start="2026-12-25T18:00:00Z" end="2026-12-25T19:00:00Z">
      <title>Live Q&amp;A on Climate Tech</title>
      <description>Ask our panel anything.</description>
      <guid>live-1</guid>
      <p:contentLink href="https://example.com/live-chat">Watch</p:contentLink>
    </p:liveItem>
    <p:liveItem status="ended" start="2026-12-20T18:00:00Z" end="2026-12-20T19:00:00Z">
      <title>Old Ended Stream</title>
      <guid>live-ended</guid>
    </p:liveItem>
    <item>
      <title>Upcoming AI Special</title>
      <description>Scheduled for next week</description>
      <pubDate>Mon, 28 Dec 2026 10:00:00 GMT</pubDate>
      <guid>sched-1</guid>
    </item>
    <item>
      <title>Season 4 Preview: Quantum</title>
      <description>Teaser for upcoming season</description>
      <pubDate>Tue, 22 Dec 2026 10:00:00 GMT</pubDate>
      <itunes:episodeType>trailer</itunes:episodeType>
      <enclosure url="https://cdn.example.com/trailer.mp3" type="audio/mpeg" />
      <guid>trailer-1</guid>
    </item>
    <item>
      <title>Regular Past Episode</title>
      <pubDate>Mon, 21 Dec 2026 10:00:00 GMT</pubDate>
      <enclosure url="https://cdn.example.com/ep1.mp3" type="audio/mpeg" />
      <guid>ep-1</guid>
    </item>
  </channel>
</rss>''';

    final res = parsePodcastRssXml(
      xml,
      feedUrl: 'https://example.com/feed.xml',
      now: fixedNow,
    );

    // Scheduled future item must NOT enter playable episodes.
    expect(res.episodes.map((e) => e.title), ['Season 4 Preview: Quantum', 'Regular Past Episode']);

    expect(res.plannedItems.length, 3);
    final live = res.plannedItems.firstWhere((p) => p.kind == PlannedPodcastKind.pending);
    expect(live.title, 'Live Q&A on Climate Tech');
    expect(live.audioUrl, isEmpty);
    expect(live.hasPlayableAudio, isFalse);
    expect(live.webUrl, 'https://example.com/live-chat');

    final sched = res.plannedItems.firstWhere((p) => p.kind == PlannedPodcastKind.scheduled);
    expect(sched.title, 'Upcoming AI Special');
    expect(sched.hasPlayableAudio, isFalse);

    final trailer = res.plannedItems.firstWhere((p) => p.kind == PlannedPodcastKind.trailer);
    expect(trailer.title, 'Season 4 Preview: Quantum');
    expect(trailer.hasPlayableAudio, isTrue);
  });

  test('matchesPlannedPodcastItem filters stale trailers and sorts by priority', () {
    const freshTrailer = PlannedPodcastItem(
      id: 't1',
      kind: PlannedPodcastKind.trailer,
      title: 'Climate Preview',
      showTitle: 'Earth Pod',
      feedUrl: 'https://example.com/f1.xml',
      scheduledAt: '2026-12-20T10:00:00Z',
      language: 'en',
    );
    const oldTrailer = PlannedPodcastItem(
      id: 't2',
      kind: PlannedPodcastKind.trailer,
      title: 'Climate Old Preview',
      showTitle: 'Earth Pod',
      feedUrl: 'https://example.com/f1.xml',
      scheduledAt: '2026-10-01T10:00:00Z',
      language: 'en',
    );
    const liveItem = PlannedPodcastItem(
      id: 'l1',
      kind: PlannedPodcastKind.live,
      title: 'Climate Live',
      showTitle: 'Earth Pod',
      feedUrl: 'https://example.com/f1.xml',
      scheduledAt: '2026-12-24T12:00:00Z',
      language: 'en',
    );

    expect(matchesPlannedPodcastItem(freshTrailer, ['climate'], now: fixedNow), isTrue);
    expect(matchesPlannedPodcastItem(oldTrailer, ['climate'], now: fixedNow), isFalse);
    expect(matchesPlannedPodcastItem(freshTrailer, ['climate'], language: 'de', now: fixedNow), isFalse);

    final sorted = sortPlannedPodcastItems([freshTrailer, liveItem]);
    expect(sorted.map((e) => e.id), ['l1', 't1']);
  });

  test('parseRadioAiResponse strictly validates planned boolean and preserves distinct planned actions', () {
    const raw = '''Here are some ideas.
```json
{
  "topicSearches": [
    {"label": "AI on demand", "query": "KI", "language": "de", "broadcaster": "Dlf", "planned": false},
    {"label": "AI planned", "query": "KI", "language": "de", "broadcaster": "Dlf", "planned": true},
    {"label": "AI string bool", "query": "Climate", "planned": "true"}
  ]
}
```''';

    final ans = parseRadioAiResponse(raw);
    expect(ans.topicSearches.length, 3);
    expect(ans.topicSearches[0].planned, isFalse);
    expect(ans.topicSearches[1].planned, isTrue);
    expect(ans.topicSearches[2].planned, isFalse);
  });
}
