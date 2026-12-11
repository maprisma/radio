import 'podcasts.dart';

/// A selectable podcast hub marker on the 3D globe and 2D continent maps.
///
/// Groups one or more shows at a single studio coordinate or explicit country
/// anchor so markers never overlap or hide each other.
class PodcastMapHub {
  const PodcastMapHub({
    required this.id,
    required this.name,
    required this.locationLabel,
    required this.lat,
    required this.lon,
    required this.shows,
    this.approximate = false,
  });

  final String id;
  final String name;
  final String locationLabel;
  final double lat;
  final double lon;
  final List<PodcastShow> shows;
  final bool approximate;
}

/// Explicit country-code anchors (used ONLY when a show carries a confirmed
/// ISO-3166-1 alpha-2 country code; language alone is never mapped to a country).
const Map<String, ({String label, double lat, double lon})> podcastCountryAnchors = {
  'DE': (label: 'Germany', lat: 51.1657, lon: 10.4515),
  'AT': (label: 'Austria', lat: 47.5162, lon: 14.5501),
  'CH': (label: 'Switzerland', lat: 46.8182, lon: 8.2275),
  'GB': (label: 'United Kingdom', lat: 51.5074, lon: -0.1278),
  'US': (label: 'United States', lat: 38.9072, lon: -77.0369),
  'CA': (label: 'Canada', lat: 45.4215, lon: -75.6972),
  'FR': (label: 'France', lat: 48.8566, lon: 2.3522),
  'ES': (label: 'Spain', lat: 40.4168, lon: -3.7038),
  'IT': (label: 'Italy', lat: 41.9028, lon: 12.4964),
  'PT': (label: 'Portugal', lat: 38.7223, lon: -9.1393),
  'NL': (label: 'Netherlands', lat: 52.3676, lon: 4.9041),
  'PL': (label: 'Poland', lat: 52.2297, lon: 21.0122),
  'JP': (label: 'Japan', lat: 35.6762, lon: 139.6503),
  'AU': (label: 'Australia', lat: -33.8688, lon: 151.2093),
};

/// Curated public-radio podcast hubs with verified studio coordinates.
final List<PodcastMapHub> curatedPodcastHubs = [
  PodcastMapHub(
    id: 'hub-dlf-cologne',
    name: 'Deutschlandfunk',
    locationLabel: 'Cologne, DE',
    lat: 50.9036,
    lon: 6.9603,
    shows: [
      PodcastShow(
        id: PodcastShow.idForFeed('https://www.deutschlandfunk.de/forschung-aktuell-100.xml'),
        title: 'Forschung Aktuell',
        author: 'Deutschlandfunk',
        feedUrl: 'https://www.deutschlandfunk.de/forschung-aktuell-100.xml',
        language: 'de',
        countryCode: 'DE',
        locationLabel: 'Cologne, DE',
        lat: 50.9036,
        lon: 6.9603,
      ),
      PodcastShow(
        id: PodcastShow.idForFeed('https://www.deutschlandfunk.de/hintergrund-100.xml'),
        title: 'Hintergrund',
        author: 'Deutschlandfunk',
        feedUrl: 'https://www.deutschlandfunk.de/hintergrund-100.xml',
        language: 'de',
        countryCode: 'DE',
        locationLabel: 'Cologne, DE',
        lat: 50.9036,
        lon: 6.9603,
      ),
    ],
  ),
  PodcastMapHub(
    id: 'hub-bbc-london',
    name: 'BBC Podcasts',
    locationLabel: 'London, GB',
    lat: 51.5186,
    lon: -0.1438,
    shows: [
      PodcastShow(
        id: PodcastShow.idForFeed('https://podcasts.files.bbci.co.uk/p02nq0gn.rss'),
        title: 'Global News Podcast',
        author: 'BBC World Service',
        feedUrl: 'https://podcasts.files.bbci.co.uk/p02nq0gn.rss',
        language: 'en',
        countryCode: 'GB',
        locationLabel: 'London, GB',
        lat: 51.5186,
        lon: -0.1438,
      ),
      PodcastShow(
        id: PodcastShow.idForFeed('https://podcasts.files.bbci.co.uk/p002w557.rss'),
        title: 'Discovery',
        author: 'BBC World Service',
        feedUrl: 'https://podcasts.files.bbci.co.uk/p002w557.rss',
        language: 'en',
        countryCode: 'GB',
        locationLabel: 'London, GB',
        lat: 51.5186,
        lon: -0.1438,
      ),
    ],
  ),
  PodcastMapHub(
    id: 'hub-npr-dc',
    name: 'NPR Podcasts',
    locationLabel: 'Washington, US',
    lat: 38.9047,
    lon: -77.0075,
    shows: [
      PodcastShow(
        id: PodcastShow.idForFeed('https://feeds.npr.org/510318/podcast.xml'),
        title: 'Up First',
        author: 'NPR',
        feedUrl: 'https://feeds.npr.org/510318/podcast.xml',
        language: 'en',
        countryCode: 'US',
        locationLabel: 'Washington, US',
        lat: 38.9047,
        lon: -77.0075,
      ),
      PodcastShow(
        id: PodcastShow.idForFeed('https://feeds.npr.org/510351/podcast.xml'),
        title: 'Short Wave',
        author: 'NPR',
        feedUrl: 'https://feeds.npr.org/510351/podcast.xml',
        language: 'en',
        countryCode: 'US',
        locationLabel: 'Washington, US',
        lat: 38.9047,
        lon: -77.0075,
      ),
    ],
  ),
  PodcastMapHub(
    id: 'hub-rf-paris',
    name: 'Radio France',
    locationLabel: 'Paris, FR',
    lat: 48.8524,
    lon: 2.2782,
    shows: [
      PodcastShow(
        id: PodcastShow.idForFeed('https://radiofrance-podcast.net/podcast09/rss_14312.xml'),
        title: 'La Science, CQFD',
        author: 'France Culture',
        feedUrl: 'https://radiofrance-podcast.net/podcast09/rss_14312.xml',
        language: 'fr',
        countryCode: 'FR',
        locationLabel: 'Paris, FR',
        lat: 48.8524,
        lon: 2.2782,
      ),
    ],
  ),
  PodcastMapHub(
    id: 'hub-srf-zurich',
    name: 'SRF Podcasts',
    locationLabel: 'Zurich, CH',
    lat: 47.4179,
    lon: 8.5608,
    shows: [
      PodcastShow(
        id: PodcastShow.idForFeed('https://www.srf.ch/feed/podcast/sd/28549e81-c453-4671-92ad-cb28796d06a8.xml'),
        title: 'Echo der Zeit',
        author: 'SRF',
        feedUrl: 'https://www.srf.ch/feed/podcast/sd/28549e81-c453-4671-92ad-cb28796d06a8.xml',
        language: 'de',
        countryCode: 'CH',
        locationLabel: 'Zurich, CH',
        lat: 47.4179,
        lon: 8.5608,
      ),
    ],
  ),
  PodcastMapHub(
    id: 'hub-nhk-tokyo',
    name: 'NHK World Radio',
    locationLabel: 'Tokyo, JP',
    lat: 35.6646,
    lon: 139.6960,
    shows: [
      PodcastShow(
        id: PodcastShow.idForFeed('https://www3.nhk.or.jp/nhkworld/en/news/podcast.xml'),
        title: 'NHK World News',
        author: 'NHK',
        feedUrl: 'https://www3.nhk.or.jp/nhkworld/en/news/podcast.xml',
        language: 'en',
        countryCode: 'JP',
        locationLabel: 'Tokyo, JP',
        lat: 35.6646,
        lon: 139.6960,
      ),
    ],
  ),
];

/// Builds deduplicated selectable [PodcastMapHub] markers combining curated
/// studio hubs and any user-subscribed [subscriptions] with explicit coordinates
/// (`<podcast:location>`) or an explicit ISO country code.
List<PodcastMapHub> buildPodcastMapHubs(List<PodcastShow> subscriptions) {
  final curatedByCoord = <String, int>{};
  final hubs = <PodcastMapHub>[];
  final curatedFeedIds = <String>{};
  for (final h in curatedPodcastHubs) {
    final key = '${h.lat.toStringAsFixed(2)},${h.lon.toStringAsFixed(2)}';
    curatedByCoord[key] = hubs.length;
    hubs.add(
      PodcastMapHub(
        id: h.id,
        name: h.name,
        locationLabel: h.locationLabel,
        lat: h.lat,
        lon: h.lon,
        shows: [...h.shows],
        approximate: h.approximate,
      ),
    );
    for (final s in h.shows) {
      curatedFeedIds.add(s.id);
    }
  }

  final byExactCoord = <String, List<PodcastShow>>{};
  final byApproxCountry = <String, List<PodcastShow>>{};
  for (final show in subscriptions) {
    if (curatedFeedIds.contains(show.id)) continue;
    if (show.lat != null && show.lon != null) {
      final key =
          '${show.lat!.toStringAsFixed(2)},${show.lon!.toStringAsFixed(2)}';
      final curatedIdx = curatedByCoord[key];
      if (curatedIdx != null) {
        final existing = hubs[curatedIdx];
        hubs[curatedIdx] = PodcastMapHub(
          id: existing.id,
          name: existing.name,
          locationLabel: existing.locationLabel,
          lat: existing.lat,
          lon: existing.lon,
          shows: [...existing.shows, show],
          approximate: existing.approximate,
        );
      } else {
        byExactCoord.putIfAbsent(key, () => <PodcastShow>[]).add(show);
      }
      continue;
    }
    final cc = show.countryCode.trim().toUpperCase();
    if (cc.isNotEmpty && podcastCountryAnchors.containsKey(cc)) {
      byApproxCountry.putIfAbsent(cc, () => <PodcastShow>[]).add(show);
    }
  }

  for (final entry in byExactCoord.entries) {
    final shows = entry.value;
    final first = shows.first;
    final label = shows
        .map((s) => s.locationLabel.trim())
        .firstWhere((l) => l.isNotEmpty, orElse: () => entry.key);
    hubs.add(
      PodcastMapHub(
        id: shows.length == 1 ? 'sub-${first.id}' : 'coord-${entry.key}',
        name: shows.length == 1 ? first.title : label,
        locationLabel: label,
        lat: first.lat!,
        lon: first.lon!,
        shows: shows,
        approximate: false,
      ),
    );
  }

  for (final entry in byApproxCountry.entries) {
    final anchor = podcastCountryAnchors[entry.key]!;
    hubs.add(
      PodcastMapHub(
        id: 'country-${entry.key}',
        name: entry.value.length == 1
            ? entry.value.first.title
            : '${anchor.label} Podcasts',
        locationLabel: '${anchor.label} (approx.)',
        lat: anchor.lat,
        lon: anchor.lon,
        shows: entry.value,
        approximate: true,
      ),
    );
  }

  return hubs;
}
