import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:maprisma_core_kit/files.dart';

import 'podcasts.dart';
import 'topic_search.dart';
import 'youtube.dart';

const int maxKnowledgePools = 25;
const int maxPoolKeywords = 8;
const int maxKnowledgePoolsBytes = 512 * 1024;

String _capPoolText(String? value, int maxLen) {
  if (value == null) return '';
  final collapsed = value
      .replaceAll(RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (collapsed.length <= maxLen) return collapsed;
  return collapsed.substring(0, maxLen).trimRight();
}

/// Duration filter for a Knowledge Pool inbox.
enum PoolDurationFilter {
  all,
  short, // < 15 min (known duration only)
  medium, // 15..45 min
  long, // > 45 min
}

/// Returns `true` if [contribution] matches [filter].
/// Items with unknown duration (`durationSec <= 0`) appear only in `all`.
bool matchesPoolDurationFilter(
  AudioContribution contribution,
  PoolDurationFilter filter,
) {
  if (filter == PoolDurationFilter.all) return true;
  final dur = contribution.durationSec;
  if (dur <= 0) return false;
  return switch (filter) {
    PoolDurationFilter.all => true,
    PoolDurationFilter.short => dur < 15 * 60,
    PoolDurationFilter.medium => dur >= 15 * 60 && dur <= 45 * 60,
    PoolDurationFilter.long => dur > 45 * 60,
  };
}

/// User-defined Topic Knowledge Pool uniting keywords, subscribed podcast RSS
/// feeds, and optional YouTube channels into a single scannable inbox.
class KnowledgePool {
  const KnowledgePool({
    required this.id,
    required this.name,
    this.iconName = 'auto_awesome',
    this.keywords = const [],
    this.podcastFeedIds = const [],
    this.youtubeChannelIds = const [],
    this.language = '',
    this.createdAtIso = '',
  });

  final String id;
  final String name;
  final String iconName;
  final List<String> keywords;
  final List<String> podcastFeedIds;
  final List<String> youtubeChannelIds;
  final String language;
  final String createdAtIso;

  static const Set<String> allowedIcons = {
    'auto_awesome',
    'science',
    'public',
    'history_edu',
    'newspaper',
    'school',
    'headphones',
    'podcasts',
  };

  static String idForName(String name, {int salt = 0}) {
    final hash = sha256
        .convert(utf8.encode('${name.trim().toLowerCase()}::$salt'))
        .toString()
        .substring(0, 12);
    return 'pool_$hash';
  }

  factory KnowledgePool.sanitized({
    required String id,
    required String name,
    String iconName = 'auto_awesome',
    Iterable<String> keywords = const [],
    Iterable<String> podcastFeedIds = const [],
    Iterable<String> youtubeChannelIds = const [],
    String language = '',
    String createdAtIso = '',
  }) {
    final cleanName = _capPoolText(name, 80);
    final cleanId = _capPoolText(id, 64);
    final cleanIcon = allowedIcons.contains(iconName) ? iconName : 'auto_awesome';
    final cleanKeywords = <String>[];
    final seenKw = <String>{};
    for (final k in keywords) {
      if (cleanKeywords.length >= maxPoolKeywords) break;
      final t = _capPoolText(k, 60);
      if (t.isNotEmpty && seenKw.add(t.toLowerCase())) {
        cleanKeywords.add(t);
      }
    }
    final cleanFeeds = <String>[];
    final seenFeeds = <String>{};
    for (final f in podcastFeedIds) {
      final t = _capPoolText(f, 80);
      if (t.isNotEmpty && seenFeeds.add(t)) cleanFeeds.add(t);
    }
    final cleanYt = <String>[];
    final seenYt = <String>{};
    for (final y in youtubeChannelIds) {
      final t = y.trim();
      if (isValidYouTubeChannelId(t) && seenYt.add(t)) cleanYt.add(t);
    }
    final lang = const {'de', 'en', 'fr'}.contains(language.trim().toLowerCase())
        ? language.trim().toLowerCase()
        : '';
    return KnowledgePool(
      id: cleanId.isEmpty ? idForName(cleanName) : cleanId,
      name: cleanName.isEmpty ? 'Topic Pool' : cleanName,
      iconName: cleanIcon,
      keywords: cleanKeywords,
      podcastFeedIds: cleanFeeds,
      youtubeChannelIds: cleanYt,
      language: lang,
      createdAtIso: _capPoolText(createdAtIso, 40),
    );
  }

  KnowledgePool copyWith({
    String? name,
    String? iconName,
    List<String>? keywords,
    List<String>? podcastFeedIds,
    List<String>? youtubeChannelIds,
    String? language,
  }) => KnowledgePool.sanitized(
    id: id,
    name: name ?? this.name,
    iconName: iconName ?? this.iconName,
    keywords: keywords ?? this.keywords,
    podcastFeedIds: podcastFeedIds ?? this.podcastFeedIds,
    youtubeChannelIds: youtubeChannelIds ?? this.youtubeChannelIds,
    language: language ?? this.language,
    createdAtIso: createdAtIso,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'iconName': iconName,
    'keywords': keywords,
    'podcastFeedIds': podcastFeedIds,
    'youtubeChannelIds': youtubeChannelIds,
    if (language.isNotEmpty) 'language': language,
    if (createdAtIso.isNotEmpty) 'createdAtIso': createdAtIso,
  };

  static KnowledgePool? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = _capPoolText(raw['id']?.toString(), 64);
    final name = _capPoolText(raw['name']?.toString(), 80);
    if (id.isEmpty || name.isEmpty) return null;
    List<String> strList(Object? v) => v is List
        ? [for (final item in v) if (item != null) item.toString()]
        : const [];
    return KnowledgePool.sanitized(
      id: id,
      name: name,
      iconName: raw['iconName']?.toString() ?? 'auto_awesome',
      keywords: strList(raw['keywords']),
      podcastFeedIds: strList(raw['podcastFeedIds']),
      youtubeChannelIds: strList(raw['youtubeChannelIds']),
      language: raw['language']?.toString() ?? '',
      createdAtIso: raw['createdAtIso']?.toString() ?? '',
    );
  }
}

/// Curated one-click starter templates for new users.
const List<KnowledgePool> starterKnowledgePools = [
  KnowledgePool(
    id: 'starter_ai_llm',
    name: 'AI & Local LLMs',
    iconName: 'auto_awesome',
    keywords: ['artificial intelligence', 'local LLM', 'machine learning'],
  ),
  KnowledgePool(
    id: 'starter_science_space',
    name: 'Science & Space',
    iconName: 'science',
    keywords: ['quantum physics', 'space exploration', 'climate science'],
  ),
  KnowledgePool(
    id: 'starter_world_politics',
    name: 'World Politics',
    iconName: 'public',
    keywords: ['geopolitics', 'European policy', 'economics'],
  ),
  KnowledgePool(
    id: 'starter_history_culture',
    name: 'History & Culture',
    iconName: 'history_edu',
    keywords: ['world history', 'philosophy', 'literature'],
  ),
];

/// Result of planning a timed listening session from a Knowledge Pool inbox.
class PlannedListeningSession {
  const PlannedListeningSession({
    required this.items,
    required this.totalDurationSec,
    required this.skippedUnknownDuration,
  });

  final List<AudioContribution> items;
  final int totalDurationSec;
  final int skippedUnknownDuration;

  bool get isEmpty => items.isEmpty;
}

/// Greedily packs unheard, non-queued items with known durations up to
/// [targetMinutes] minutes.
///
/// Items with unknown duration (`durationSec <= 0`) are strictly excluded so
/// they never silently overrun a timed listening budget.
PlannedListeningSession planListeningSession(
  List<AudioContribution> candidates, {
  required int targetMinutes,
  Set<String> completedKeys = const {},
  Set<String> alreadyQueuedKeys = const {},
  Map<String, double> resumePositionSecByKey = const {},
}) {
  final budgetSec = (targetMinutes.clamp(5, 360)) * 60;
  final picked = <AudioContribution>[];
  final seenKeys = <String>{};
  var usedSec = 0;
  var skippedUnknown = 0;

  for (final item in candidates) {
    final key = podcastProgressKey(item);
    if (!seenKeys.add(key)) continue;
    if (completedKeys.contains(key)) continue;
    if (alreadyQueuedKeys.contains(key)) continue;

    if (item.durationSec <= 0) {
      skippedUnknown++;
      continue;
    }
    final resumePos = (resumePositionSecByKey[key] ?? 0.0).clamp(
      0.0,
      item.durationSec.toDouble(),
    );
    final remaining = (item.durationSec - resumePos.round()).clamp(
      1,
      item.durationSec,
    );
    if (usedSec + remaining <= budgetSec) {
      picked.add(item);
      usedSec += remaining;
    }
    if (usedSec >= budgetSec) break;
  }

  return PlannedListeningSession(
    items: picked,
    totalDurationSec: usedSec,
    skippedUnknownDuration: skippedUnknown,
  );
}

/// Deduplicates pool inbox items by [podcastProgressKey] and sorts newest first.
List<AudioContribution> deduplicateAndSortPoolItems(
  Iterable<AudioContribution> items,
) {
  final byKey = <String, AudioContribution>{};
  for (final item in items) {
    final key = podcastProgressKey(item);
    final existing = byKey[key];
    if (existing == null ||
        (existing.durationSec <= 0 && item.durationSec > 0)) {
      byKey[key] = item;
    }
  }
  final list = byKey.values.toList();
  list.sort((a, b) => b.publishedAt.compareTo(a.publishedAt));
  return list;
}

/// Persistent local store of user-defined Topic Knowledge Pools
/// (`knowledge_pools.json`, atomic private `0600` writes).
class KnowledgePoolStore {
  KnowledgePoolStore(this.filePath, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now {
    _load();
  }

  final String filePath;
  final DateTime Function() _clock;
  final List<KnowledgePool> _pools = [];

  List<KnowledgePool> get pools => List.unmodifiable(_pools);

  KnowledgePool? byId(String id) {
    for (final p in _pools) {
      if (p.id == id) return p;
    }
    return null;
  }

  void _load() {
    _pools.clear();
    final f = File(filePath);
    if (!f.existsSync()) return;
    try {
      if (f.lengthSync() > maxKnowledgePoolsBytes) return;
      final decoded = jsonDecode(f.readAsStringSync());
      if (decoded is! Map) return;
      final rawList = decoded['pools'];
      if (rawList is! List) return;
      final seen = <String>{};
      for (final item in rawList) {
        if (_pools.length >= maxKnowledgePools) break;
        final pool = KnowledgePool.fromJson(item);
        if (pool != null && seen.add(pool.id)) {
          _pools.add(pool);
        }
      }
    } catch (_) {
      // Corrupt or unreadable file: start empty without crashing.
    }
  }

  bool _save() {
    try {
      final payload = jsonEncode({
        'version': 1,
        'pools': [for (final p in _pools) p.toJson()],
      });
      if (utf8.encode(payload).length > maxKnowledgePoolsBytes) return false;
      atomicPrivateWrite(filePath, '$payload\n');
      return true;
    } catch (_) {
      return false;
    }
  }

  bool upsert(KnowledgePool pool) {
    final idx = _pools.indexWhere((p) => p.id == pool.id);
    final sanitized = KnowledgePool.sanitized(
      id: pool.id,
      name: pool.name,
      iconName: pool.iconName,
      keywords: pool.keywords,
      podcastFeedIds: pool.podcastFeedIds,
      youtubeChannelIds: pool.youtubeChannelIds,
      language: pool.language,
      createdAtIso: idx >= 0 && _pools[idx].createdAtIso.isNotEmpty
          ? _pools[idx].createdAtIso
          : _clock().toUtc().toIso8601String(),
    );
    if (idx >= 0) {
      _pools[idx] = sanitized;
    } else {
      if (_pools.length >= maxKnowledgePools) return false;
      _pools.add(sanitized);
    }
    return _save();
  }

  bool delete(String id) {
    final before = _pools.length;
    _pools.removeWhere((p) => p.id == id);
    if (_pools.length == before) return false;
    return _save();
  }
}
