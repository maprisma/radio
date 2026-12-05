import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;

import 'map_skins.dart';
import 'safe_net.dart';

const int maxTileBytes = 1024 * 1024; // 1 MiB cap

/// Cache folders of dropped tile sources. CARTO now only answers with an
/// "API key required" placeholder image, so those cached tiles are useless.
const legacyTileCacheDirs = ['dark', 'voyager', 'light', 'hybrid_labels'];
const int maxTileDimension = 512; // blocks decompression bombs
const Duration tileCacheTtl = Duration(days: 14);
const int maxCachedTileFiles = 2500;
const int maxConcurrentPerHost = 2;

/// Parses PNG IHDR or JPEG SOF pixel dimensions without decoding pixel data.
(int width, int height)? parseTileImageDimensions(Uint8List data) {
  if (data.length < 24) return null;
  // PNG: 8-byte signature + 4-byte length + "IHDR" + 4-byte width + 4-byte height
  if (data[0] == 0x89 &&
      data[1] == 0x50 &&
      data[2] == 0x4E &&
      data[3] == 0x47 &&
      data[4] == 0x0D &&
      data[5] == 0x0A &&
      data[6] == 0x1A &&
      data[7] == 0x0A &&
      data[12] == 0x49 &&
      data[13] == 0x48 &&
      data[14] == 0x44 &&
      data[15] == 0x52) {
    final bd = ByteData.sublistView(data, 16, 24);
    return (bd.getUint32(0), bd.getUint32(4));
  }
  // JPEG SOI + SOF marker scan
  if (data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF) {
    var i = 2;
    final n = data.length;
    while (i + 3 < n) {
      if (data[i] != 0xFF) return null;
      while (i < n && data[i] == 0xFF) {
        i++;
      }
      if (i >= n) return null;
      final marker = data[i++];
      if (marker == 0xD8 ||
          marker == 0xD9 ||
          marker == 0x01 ||
          (marker >= 0xD0 && marker <= 0xD7)) {
        continue;
      }
      if (i + 2 > n) return null;
      final segLen = (data[i] << 8) | data[i + 1];
      if (segLen < 2 || i + segLen > n) return null;
      const sofMarkers = {
        0xC0,
        0xC1,
        0xC2,
        0xC3,
        0xC5,
        0xC6,
        0xC7,
        0xC9,
        0xCA,
        0xCB,
        0xCD,
        0xCE,
        0xCF,
      };
      if (sofMarkers.contains(marker)) {
        if (segLen < 7) return null;
        final h = (data[i + 3] << 8) | data[i + 4];
        final w = (data[i + 5] << 8) | data[i + 6];
        return (w, h);
      }
      i += segLen;
    }
  }
  return null;
}

/// Validates PNG/JPEG magic bytes, total byte cap, and <= 512x512 dimensions.
bool isValidTileImageBytes(Uint8List data) {
  if (data.length < 24 || data.length > maxTileBytes) return false;
  final dims = parseTileImageDimensions(data);
  if (dims == null) return false;
  return dims.$1 >= 1 &&
      dims.$1 <= maxTileDimension &&
      dims.$2 >= 1 &&
      dims.$2 <= maxTileDimension;
}

class _TileJob {
  _TileJob(
    this.generation,
    this.skinId,
    this.layer,
    this.z,
    this.x,
    this.y,
    this.url,
    this.completer,
  );

  final int generation;
  final String skinId;
  final String layer;
  final int z;
  final int x;
  final int y;
  final String url;
  final Completer<Uint8List?> completer;
}

/// Rate-limited async OpenStreetMap & map skin tile fetcher with safe disk caching.
class MapTileCache {
  MapTileCache({
    required this.cacheDir,
    this.userAgent = 'MaprismaRadio/0.9.10 (https://maprisma.com)',
    this.allowNetwork = true,
  }) {
    unawaited(removeLegacyCacheDirs());
  }

  final String cacheDir;
  final String userAgent;
  final bool allowNetwork;

  int _generation = 0;
  int _writeCount = 0;
  bool _disposed = false;

  final Map<String, Future<Uint8List?>> _inFlight = {};
  final Map<String, DateTime> _failedUntil = {};
  final Map<String, int> _hostActive = {};
  final Map<String, Queue<_TileJob>> _hostQueues = {};

  int bumpGeneration() {
    _generation++;
    for (final q in _hostQueues.values) {
      while (q.isNotEmpty) {
        final job = q.removeFirst();
        if (!job.completer.isCompleted) job.completer.complete(null);
      }
    }
    _inFlight.clear();
    final now = DateTime.now();
    _failedUntil.removeWhere((_, exp) => now.isAfter(exp));
    return _generation;
  }

  /// Safe integer-only disk path inside [cacheDir].
  String tilePath(String skinId, String layer, int z, int x, int y) {
    if (!mapSkinById.containsKey(skinId)) {
      throw ArgumentError.value(skinId, 'skinId', 'Unknown skin');
    }
    if (layer != 'base' && layer != 'overlay') {
      throw ArgumentError.value(layer, 'layer', 'Invalid layer');
    }
    if (z < 0 || z > 19) throw RangeError.range(z, 0, 19, 'z');
    final n = 1 << z;
    if (y < 0 || y >= n) throw RangeError.range(y, 0, n - 1, 'y');
    final wx = ((x % n) + n) % n;
    // One folder per tile source (Satellite and Hybrid share Esri imagery).
    final skin = mapSkinById[skinId]!;
    final folder = layer == 'base'
        ? (skin.baseCache.isNotEmpty ? skin.baseCache : skinId)
        : (skin.overlayCache.isNotEmpty
              ? skin.overlayCache
              : '${skinId}_labels');
    return p.join(cacheDir, folder, '$z', '$wx', '$y.tile');
  }

  /// Reads a valid non-expired regular tile file from disk, or null.
  Uint8List? readCachedSync(String skinId, String layer, int z, int x, int y) {
    final String path;
    try {
      path = tilePath(skinId, layer, z, x, y);
    } on Object {
      return null;
    }
    return _readTileFile(path);
  }

  /// One bounded read of our own regular tile file: never through a link, never blocking on a
  /// FIFO, at most [maxTileBytes], fresh enough and a valid tile image.
  static Uint8List? _readTileFile(String path) {
    try {
      if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.file) {
        return null;
      }
      final modified = File(path).lastModifiedSync();
      if (DateTime.now().difference(modified) > tileCacheTtl) return null;
      final bytes = readRegularBytes(path, maxBytes: maxTileBytes, follow: false, requireOwner: true);
      if (bytes == null || bytes.isEmpty) return null;
      return isValidTileImageBytes(bytes) ? bytes : null;
    } on Object {
      return null;
    }
  }

  /// Fetches tile bytes asynchronously (disk cache first, then rate-limited network).
  Future<Uint8List?> fetchTile(
    String skinId,
    String layer,
    int z,
    int x,
    int y,
  ) {
    if (_disposed) return Future.value(null);
    final skin = mapSkinById[skinId];
    if (skin == null) return Future.value(null);
    final template = layer == 'base' ? skin.tileUrl : skin.overlayUrl;
    if (template == null || z < 0 || z > skin.maxZoom) {
      return Future.value(null);
    }
    final n = 1 << z;
    if (y < 0 || y >= n) return Future.value(null);
    final wx = ((x % n) + n) % n;

    final key = '$skinId:$layer:$z:$wx:$y';
    final existing = _inFlight[key];
    if (existing != null) return existing;

    final failExp = _failedUntil[key];
    if (failExp != null && DateTime.now().isBefore(failExp)) {
      return Future.value(null);
    }

    final String url;
    try {
      url = formatTileUrl(template, z, wx, y);
    } on Object {
      return Future.value(null);
    }

    final gen = _generation;
    final fut = _runTileFetch(key, gen, skinId, layer, z, wx, y, url);
    _inFlight[key] = fut;
    fut.whenComplete(() {
      if (identical(_inFlight[key], fut)) {
        _inFlight.remove(key);
      }
    });
    return fut;
  }

  Future<Uint8List?> _readCachedAsync(
    String skinId,
    String layer,
    int z,
    int x,
    int y,
  ) async {
    final String path;
    try {
      path = tilePath(skinId, layer, z, x, y);
    } on Object {
      return null;
    }
    return _readTileFile(path);
  }

  Future<Uint8List?> _runTileFetch(
    String key,
    int gen,
    String skinId,
    String layer,
    int z,
    int wx,
    int y,
    String url,
  ) async {
    // Yield so paint() never runs synchronous disk I/O inline.
    await Future<void>.delayed(Duration.zero);
    if (_disposed || gen != _generation) return null;
    final cached = await _readCachedAsync(skinId, layer, z, wx, y);
    if (cached != null) return cached;
    if (_disposed || gen != _generation) return null;
    if (!allowNetwork) {
      // offline: back off like a failed download instead of re-reading the disk every frame
      _failedUntil[key] = DateTime.now().add(const Duration(seconds: 30));
      return null;
    }

    final host = Uri.parse(url).host.toLowerCase();
    final completer = Completer<Uint8List?>();
    final job = _TileJob(gen, skinId, layer, z, wx, y, url, completer);
    (_hostQueues[host] ??= Queue<_TileJob>()).addLast(job);
    _pumpHost(host);
    final bytes = await completer.future;
    if (_disposed || gen != _generation) return null; // superseded while downloading
    if (bytes == null) {
      if (gen == _generation) {
        _failedUntil[key] = DateTime.now().add(const Duration(seconds: 30));
      }
      return null;
    }
    _failedUntil.remove(key);
    _writeCached(skinId, layer, z, wx, y, bytes);
    return bytes;
  }

  void _pumpHost(String host) {
    if (_disposed) return;
    final active = _hostActive[host] ?? 0;
    final q = _hostQueues[host];
    if (q == null || q.isEmpty || active >= maxConcurrentPerHost) return;

    while (q.isNotEmpty && (_hostActive[host] ?? 0) < maxConcurrentPerHost) {
      final job = q.removeFirst();
      if (_disposed || job.generation != _generation) {
        if (!job.completer.isCompleted) job.completer.complete(null);
        continue;
      }
      _hostActive[host] = (_hostActive[host] ?? 0) + 1;
      unawaited(
        _download(job)
            .then((bytes) {
              if (!job.completer.isCompleted) job.completer.complete(bytes);
            })
            .whenComplete(() {
              _hostActive[host] = ((_hostActive[host] ?? 1) - 1).clamp(0, 99);
              _pumpHost(host);
            }),
      );
    }
  }

  Future<Uint8List?> _download(_TileJob job) async {
    final client = publicHttpClient(userAgent: userAgent);
    try {
      final uri = Uri.parse(job.url);
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 8));
      req.followRedirects = false;
      req.headers.set(HttpHeaders.userAgentHeader, userAgent);
      req.headers.set(HttpHeaders.acceptHeader, 'image/png,image/jpeg');
      final res = await req.close().timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) {
        return null;
      }
      final builder = BytesBuilder(copy: false);
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      await for (final chunk in res.timeout(const Duration(seconds: 6))) {
        if (_disposed || DateTime.now().isAfter(deadline)) {
          return null;
        }
        builder.add(chunk);
        if (builder.length > maxTileBytes) {
          return null;
        }
      }
      final data = builder.takeBytes();
      return isValidTileImageBytes(data) ? data : null;
    } on Object {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  void _writeCached(
    String skinId,
    String layer,
    int z,
    int x,
    int y,
    Uint8List bytes,
  ) {
    try {
      final path = tilePath(skinId, layer, z, x, y);
      makePrivateFolder(p.dirname(path));
      // exclusive O_NOFOLLOW 0600 temp file with a unique name, then an atomic rename
      atomicPrivateWriteBytes(path, bytes);
      _writeCount++;
      if (_writeCount % 200 == 0) {
        unawaited(_pruneCache());
      }
    } on Object {
      // Tile cache write errors are non-fatal.
    }
  }

  /// Deletes cached `*.tile` files (then empty folders) of dropped tile sources.
  /// Symlinks are never followed.
  Future<void> removeLegacyCacheDirs() async {
    for (final name in legacyTileCacheDirs) {
      final top = p.join(cacheDir, name);
      try {
        if (FileSystemEntity.typeSync(top, followLinks: false) !=
            FileSystemEntityType.directory) {
          continue;
        }
        final dirs = <Directory>[];
        await for (final entity in Directory(
          top,
        ).list(recursive: true, followLinks: false)) {
          if (entity is File && entity.path.endsWith('.tile')) {
            try {
              await entity.delete();
            } on Object {
              // Ignore.
            }
          } else if (entity is Directory) {
            dirs.add(entity);
          }
        }
        dirs.sort((a, b) => b.path.length.compareTo(a.path.length));
        for (final d in [...dirs, Directory(top)]) {
          try {
            await d.delete();
          } on Object {
            // Not empty or gone: leave it.
          }
        }
      } on Object {
        // Non-fatal.
      }
    }
  }

  Future<void> _pruneCache() async {
    try {
      final root = Directory(cacheDir);
      if (!root.existsSync()) return;
      final files = <(DateTime mtime, File file)>[];
      await for (final entity in root.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is File && entity.path.endsWith('.tile')) {
          try {
            final st = entity.statSync();
            files.add((st.modified, entity));
          } on Object {
            // Ignore disappeared files.
          }
        }
      }
      if (files.length <= maxCachedTileFiles) return;
      files.sort((a, b) => a.$1.compareTo(b.$1));
      final removeCount = files.length - (maxCachedTileFiles * 4 ~/ 5);
      for (var i = 0; i < removeCount; i++) {
        try {
          files[i].$2.deleteSync();
        } on Object {
          // Ignore.
        }
      }
    } on Object {
      // Non-fatal.
    }
  }

  void dispose() {
    _disposed = true;
    bumpGeneration();
  }
}
