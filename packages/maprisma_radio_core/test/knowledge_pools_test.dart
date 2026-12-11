import 'dart:io';

import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

AudioContribution _ep(
  String id, {
  int durationSec = 900,
  String publishedAt = '2026-12-10T10:00:00Z',
}) => AudioContribution(
  id: id,
  title: 'Episode $id',
  broadcaster: 'Test Cast',
  showTitle: 'Test Cast',
  audioUrl: 'https://cdn.example.org/$id.mp3',
  publishedAt: publishedAt,
  durationSec: durationSec,
  providerId: 'podcast_rss',
);

void main() {
  group('KnowledgePool & KnowledgePoolStore', () {
    test('sanitizes keywords, YouTube channel IDs, and persists atomically', () {
      final tmp = Directory.systemTemp.createTempSync('radio_pools_test_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final path = p.join(tmp.path, 'knowledge_pools.json');
      final store = KnowledgePoolStore(path);

      final pool = KnowledgePool.sanitized(
        id: 'pool-ai',
        name: '  AI & Local LLMs  ',
        iconName: 'invalid_icon',
        keywords: ['LLM', 'llm', 'Agents', 'k3', 'k4', 'k5', 'k6', 'k7', 'k8', 'k9'],
        youtubeChannelIds: ['UC1234567890abcdefghij12', 'bad-id'],
        language: 'EN',
      );

      expect(pool.iconName, 'auto_awesome');
      expect(pool.keywords.length, maxPoolKeywords);
      expect(pool.youtubeChannelIds, ['UC1234567890abcdefghij12']);
      expect(pool.language, 'en');

      expect(store.upsert(pool), isTrue);
      final reloaded = KnowledgePoolStore(path);
      expect(reloaded.pools.length, 1);
      expect(reloaded.byId('pool-ai')!.name, 'AI & Local LLMs');
      expect(reloaded.delete('pool-ai'), isTrue);
      expect(reloaded.pools, isEmpty);
    });
  });

  group('Duration filter & Timed Listening Planner', () {
    test('matchesPoolDurationFilter excludes unknown durations from timed buckets', () {
      final unknown = _ep('u', durationSec: 0);
      final short = _ep('s', durationSec: 600);
      final medium = _ep('m', durationSec: 1800);
      final long = _ep('l', durationSec: 3600);

      expect(matchesPoolDurationFilter(unknown, PoolDurationFilter.all), isTrue);
      expect(matchesPoolDurationFilter(unknown, PoolDurationFilter.short), isFalse);
      expect(matchesPoolDurationFilter(short, PoolDurationFilter.short), isTrue);
      expect(matchesPoolDurationFilter(medium, PoolDurationFilter.medium), isTrue);
      expect(matchesPoolDurationFilter(long, PoolDurationFilter.long), isTrue);
    });

    test('planListeningSession packs unheard timed items and excludes unknown durations', () {
      final epDone = _ep('done', durationSec: 600);
      final epQueued = _ep('queued', durationSec: 600);
      final epUnknown = _ep('unknown', durationSec: 0);
      final epTrailer = _ep('trailer', durationSec: 30); // sub-minute trailer must not throw
      final epPartial = _ep('partial', durationSec: 1800); // 30m, 15m already heard -> 15m left
      final epFresh = _ep('fresh', durationSec: 870); // 14.5m -> fits with trailer + partial = 30m
      final epOverflow = _ep('overflow', durationSec: 1200); // 20m -> won't fit in 30m

      final plan = planListeningSession(
        [epDone, epQueued, epUnknown, epTrailer, epPartial, epFresh, epOverflow],
        targetMinutes: 30,
        completedKeys: {podcastProgressKey(epDone)},
        alreadyQueuedKeys: {podcastProgressKey(epQueued)},
        resumePositionSecByKey: {podcastProgressKey(epPartial): 900.0},
      );

      expect(plan.items.map((e) => e.id), ['trailer', 'partial', 'fresh']);
      expect(plan.totalDurationSec, 1800);
      expect(plan.skippedUnknownDuration, 1);
    });

    test('TopicQueueStore.addBatchNonEvicting never evicts existing items and Undo removes only batch', () {
      final tmp = Directory.systemTemp.createTempSync('radio_queue_batch_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final queue = TopicQueueStore(p.join(tmp.path, 'q.json'), maxItems: 3);
      queue.add(_ep('existing-1'));
      queue.add(_ep('existing-2'));

      // Only 1 slot remains; batch of 2 must add only 1 without evicting existing-1.
      final added = queue.addBatchNonEvicting([_ep('batch-1'), _ep('batch-2')]);
      expect(added, ['batch-1']);
      expect(queue.items.map((e) => e.id), ['existing-1', 'existing-2', 'batch-1']);

      // Safe Undo removes only batch-1, keeping existing-1 and existing-2 intact.
      expect(queue.removeIds(added), 1);
      expect(queue.items.map((e) => e.id), ['existing-1', 'existing-2']);
    });
  });
}
