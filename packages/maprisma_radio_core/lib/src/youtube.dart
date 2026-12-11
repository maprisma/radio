import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:maprisma_core_kit/files.dart';

import 'safe_xml.dart';
import 'station.dart';
import 'tools_detect.dart';
import 'topic_search.dart';

/// Strict YouTube channel ID format (`UC` + 22 base64url chars).
final RegExp youtubeChannelIdPattern = RegExp(r'^UC[A-Za-z0-9_-]{22}$');

/// Strict YouTube video ID format (11 base64url chars).
final RegExp youtubeVideoIdPattern = RegExp(r'^[A-Za-z0-9_-]{11}$');

final RegExp _youtubeHandlePattern = RegExp(r'^@[A-Za-z0-9._-]{3,60}$');

const Set<String> _youtubeHosts = {
  'youtube.com',
  'www.youtube.com',
  'm.youtube.com',
};

const int maxYouTubeChannels = 50;
const int maxYouTubeAtomEntries = 50;
const int maxYtDlpOutputBytes = 8 * 1024;
const int maxYouTubeStoreBytes = 256 * 1024;

bool isValidYouTubeChannelId(String id) =>
    youtubeChannelIdPattern.hasMatch(id.trim());

bool isValidYouTubeVideoId(String id) =>
    youtubeVideoIdPattern.hasMatch(id.trim());

/// Returns `true` if [input] looks like a YouTube URL (used to give a clear
/// opt-in hint when YouTube audio is disabled, without touching the network).
bool isYouTubeUrl(String input) {
  final uri = Uri.tryParse(input.trim());
  if (uri == null || !uri.hasScheme) return false;
  final host = uri.host.toLowerCase();
  return _youtubeHosts.contains(host) || host == 'youtu.be';
}

/// Canonical HTTPS Atom feed URL for a validated YouTube [channelId].
String youtubeAtomFeedUrl(String channelId) {
  final id = channelId.trim();
  if (!isValidYouTubeChannelId(id)) {
    throw const TopicSearchException(TopicErrorKind.parse, 'Invalid YouTube channel ID.');
  }
  return 'https://www.youtube.com/feeds/videos.xml?channel_id=$id';
}

/// Canonical HTTPS watch URL for a validated YouTube [videoId].
String youtubeWatchUrl(String videoId) {
  final id = videoId.trim();
  if (!isValidYouTubeVideoId(id)) {
    throw const TopicSearchException(TopicErrorKind.parse, 'Invalid YouTube video ID.');
  }
  return 'https://www.youtube.com/watch?v=$id';
}

/// Extracts a validated `UC...` channel ID from a raw ID, `/channel/UC...` URL,
/// or Atom feed URL (`feeds/videos.xml?channel_id=UC...`). Returns `null` if
/// [input] is not a direct channel ID reference.
String? extractYouTubeChannelId(String input) {
  final trimmed = input.trim();
  if (isValidYouTubeChannelId(trimmed)) return trimmed;
  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.scheme.toLowerCase() != 'https') return null;
  if (!_youtubeHosts.contains(uri.host.toLowerCase())) return null;

  final qId = uri.queryParameters['channel_id']?.trim() ?? '';
  if (isValidYouTubeChannelId(qId)) return qId;

  final segs = uri.pathSegments;
  if (segs.length >= 2 &&
      segs[0].toLowerCase() == 'channel' &&
      isValidYouTubeChannelId(segs[1])) {
    return segs[1];
  }
  return null;
}

/// Extracts and canonicalizes a `https://www.youtube.com/@handle` URL from a
/// raw `@handle` or YouTube handle URL. Returns `null` if invalid.
String? extractYouTubeHandleUrl(String input) {
  final trimmed = input.trim();
  if (_youtubeHandlePattern.hasMatch(trimmed)) {
    return 'https://www.youtube.com/$trimmed';
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.scheme.toLowerCase() != 'https') return null;
  if (!_youtubeHosts.contains(uri.host.toLowerCase())) return null;
  if (uri.pathSegments.isEmpty) return null;
  final first = uri.pathSegments.first;
  if (!_youtubeHandlePattern.hasMatch(first)) return null;
  return 'https://www.youtube.com/$first';
}

/// Extracts a validated 11-character YouTube video ID from a watch/short/live
/// URL or `yt_<id>` contribution ID.
String? extractYouTubeVideoId(String input) {
  final trimmed = input.trim();
  if (trimmed.startsWith('yt_')) {
    final candidate = trimmed.substring(3);
    if (isValidYouTubeVideoId(candidate)) return candidate;
  }
  if (isValidYouTubeVideoId(trimmed)) return trimmed;
  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.scheme.toLowerCase() != 'https') return null;
  final host = uri.host.toLowerCase();
  if (host == 'youtu.be') {
    if (uri.pathSegments.isNotEmpty &&
        isValidYouTubeVideoId(uri.pathSegments.first)) {
      return uri.pathSegments.first;
    }
    return null;
  }
  if (!_youtubeHosts.contains(host)) return null;
  final v = uri.queryParameters['v']?.trim() ?? '';
  if (isValidYouTubeVideoId(v)) return v;
  final segs = uri.pathSegments;
  if (segs.length >= 2 &&
      (segs[0] == 'live' || segs[0] == 'shorts' || segs[0] == 'embed') &&
      isValidYouTubeVideoId(segs[1])) {
    return segs[1];
  }
  return null;
}

String _capYouTubeText(String? value, int maxLen) {
  if (value == null) return '';
  final collapsed = value
      .replaceAll(RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (collapsed.length <= maxLen) return collapsed;
  return collapsed.substring(0, maxLen).trimRight();
}

/// A user-subscribed YouTube channel (polled via its public Atom XML feed).
class YouTubeChannel {
  const YouTubeChannel({
    required this.id,
    required this.title,
    this.handle = '',
    this.addedAtIso = '',
  });

  final String id;
  final String title;
  final String handle;
  final String addedAtIso;

  String get feedUrl => youtubeAtomFeedUrl(id);
  String get webUrl => handle.isNotEmpty
      ? 'https://www.youtube.com/$handle'
      : 'https://www.youtube.com/channel/$id';

  YouTubeChannel copyWith({String? title, String? handle}) => YouTubeChannel(
    id: id,
    title: _capYouTubeText(title ?? this.title, 150),
    handle: handle ?? this.handle,
    addedAtIso: addedAtIso,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    if (handle.isNotEmpty) 'handle': handle,
    if (addedAtIso.isNotEmpty) 'addedAtIso': addedAtIso,
  };

  static YouTubeChannel? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id']?.toString().trim() ?? '';
    if (!isValidYouTubeChannelId(id)) return null;
    final title = _capYouTubeText(raw['title']?.toString(), 150);
    final rawHandle = raw['handle']?.toString().trim() ?? '';
    final handle = _youtubeHandlePattern.hasMatch(rawHandle) ? rawHandle : '';
    final added = _capYouTubeText(raw['addedAtIso']?.toString(), 40);
    return YouTubeChannel(
      id: id,
      title: title.isEmpty ? id : title,
      handle: handle,
      addedAtIso: added,
    );
  }
}

/// Parsed result of a YouTube channel Atom XML feed.
class YouTubeChannelFeed {
  const YouTubeChannelFeed({
    required this.channel,
    required this.entries,
  });

  final YouTubeChannel channel;
  final List<AudioContribution> entries;
}

/// Parses a YouTube Atom XML feed (`https://www.youtube.com/feeds/videos.xml?channel_id=...`)
/// using [parseSafeXml] (refusing DOCTYPE / ENTITY).
YouTubeChannelFeed parseYouTubeAtomXml(
  String xmlText, {
  required String expectedChannelId,
  String handle = '',
}) {
  if (!isValidYouTubeChannelId(expectedChannelId)) {
    throw const TopicSearchException(TopicErrorKind.parse, 'Invalid YouTube channel ID.');
  }
  final XmlElement root;
  try {
    root = parseSafeXml(xmlText);
  } on XmlRefusedException {
    throw const TopicSearchException(
      TopicErrorKind.parse,
      'YouTube feed contained disallowed XML.',
    );
  } on FormatException {
    throw const TopicSearchException(
      TopicErrorKind.parse,
      'Invalid YouTube Atom XML feed.',
    );
  }

  String childText(XmlElement parent, String localName) {
    for (final child in parent.children) {
      if (child.name == localName || child.name.endsWith(':$localName')) {
        return child.text.trim();
      }
    }
    return '';
  }

  XmlElement? firstChildLocal(XmlElement parent, String localName) {
    for (final child in parent.children) {
      if (child.name == localName || child.name.endsWith(':$localName')) {
        return child;
      }
    }
    return null;
  }

  final feedChannelId = childText(root, 'channelId');
  final channelId = isValidYouTubeChannelId(feedChannelId)
      ? feedChannelId
      : expectedChannelId;
  final channelTitle = _capYouTubeText(childText(root, 'title'), 150);
  final effectiveTitle = channelTitle.isEmpty ? channelId : channelTitle;

  final entries = <AudioContribution>[];
  final seenIds = <String>{};

  for (final entry in root.children) {
    if (entry.name != 'entry' && !entry.name.endsWith(':entry')) continue;
    if (entries.length >= maxYouTubeAtomEntries) break;

    final videoId = childText(entry, 'videoId');
    if (!isValidYouTubeVideoId(videoId) || !seenIds.add(videoId)) continue;

    final title = _capYouTubeText(childText(entry, 'title'), 240);
    if (title.isEmpty) continue;

    final published = _capYouTubeText(childText(entry, 'published'), 40);
    final authorEl = firstChildLocal(entry, 'author');
    final authorName = authorEl != null
        ? _capYouTubeText(childText(authorEl, 'name'), 120)
        : effectiveTitle;

    var description = '';
    var coverUrl = '';
    final mediaGroup = firstChildLocal(entry, 'group');
    if (mediaGroup != null) {
      description = _capYouTubeText(childText(mediaGroup, 'description'), 600);
      final thumb = firstChildLocal(mediaGroup, 'thumbnail');
      final rawThumb = thumb?.attributes['url']?.trim() ?? '';
      if (rawThumb.startsWith('https://') && isSafeStreamUrl(rawThumb)) {
        coverUrl = rawThumb;
      }
    }

    final watchUrl = youtubeWatchUrl(videoId);
    entries.add(
      AudioContribution(
        id: 'yt_$videoId',
        title: title,
        broadcaster: authorName.isNotEmpty ? authorName : effectiveTitle,
        showTitle: effectiveTitle,
        summary: description,
        audioUrl: watchUrl,
        webUrl: watchUrl,
        coverUrl: coverUrl,
        publishedAt: published,
        durationSec: 0,
        providerId: 'youtube_audio',
      ),
    );
  }

  return YouTubeChannelFeed(
    channel: YouTubeChannel(
      id: channelId,
      title: effectiveTitle,
      handle: _youtubeHandlePattern.hasMatch(handle) ? handle : '',
    ),
    entries: entries,
  );
}

/// Output of a bounded external command execution (injectable for tests).
class YouTubeCommandResult {
  const YouTubeCommandResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });

  final int exitCode;
  final String stdout;
  final String stderr;
}

typedef YouTubeCommandRunner = Future<YouTubeCommandResult> Function(
  String executable,
  List<String> args,
  Duration timeout,
);

/// Default bounded subprocess runner (no shell, strict timeout & output cap).
Future<YouTubeCommandResult> runBoundedYtDlpCommand(
  String executable,
  List<String> args,
  Duration timeout,
) async {
  final proc = await Process.start(executable, args, runInShell: false);
  final outBuf = BytesBuilder(copy: false);
  final errBuf = BytesBuilder(copy: false);
  var outExceeded = false;

  final outDone = Completer<void>();
  final errDone = Completer<void>();

  proc.stdout.listen(
    (chunk) {
      if (outBuf.length + chunk.length > maxYtDlpOutputBytes) {
        outExceeded = true;
        proc.kill(ProcessSignal.sigkill);
      } else {
        outBuf.add(chunk);
      }
    },
    onDone: () {
      if (!outDone.isCompleted) outDone.complete();
    },
    onError: (_) {
      if (!outDone.isCompleted) outDone.complete();
    },
    cancelOnError: true,
  );

  proc.stderr.listen(
    (chunk) {
      if (errBuf.length < maxYtDlpOutputBytes) {
        final take = (maxYtDlpOutputBytes - errBuf.length).clamp(0, chunk.length);
        if (take > 0) errBuf.add(chunk.sublist(0, take));
      }
    },
    onDone: () {
      if (!errDone.isCompleted) errDone.complete();
    },
    onError: (_) {
      if (!errDone.isCompleted) errDone.complete();
    },
    cancelOnError: true,
  );

  int code;
  try {
    code = await proc.exitCode.timeout(timeout);
  } on TimeoutException {
    proc.kill(ProcessSignal.sigkill);
    throw const TopicSearchException(
      TopicErrorKind.timeout,
      'yt-dlp timed out while resolving audio.',
    );
  }
  await Future.wait([outDone.future, errDone.future]);
  if (outExceeded) {
    throw const TopicSearchException(
      TopicErrorKind.parse,
      'yt-dlp returned unexpected output size.',
    );
  }
  return YouTubeCommandResult(
    exitCode: code,
    stdout: utf8.decode(outBuf.takeBytes(), allowMalformed: true),
    stderr: utf8.decode(errBuf.takeBytes(), allowMalformed: true),
  );
}

/// Client for optional YouTube Atom feeds and hardened `yt-dlp` audio URL
/// resolution. Never executes `yt-dlp` or contacts YouTube unless explicitly
/// called when YouTube audio is enabled by the user.
class YouTubeClient {
  YouTubeClient({
    TopicHttpClient? http,
    YouTubeCommandRunner? commandRunner,
    ToolInstallStatus Function()? detectTool,
  }) : _http = http ?? DefaultTopicHttpClient(),
       _runCommand = commandRunner ?? runBoundedYtDlpCommand,
       _detectTool = detectTool ?? detectYtDlpOnPath;

  final TopicHttpClient _http;
  final YouTubeCommandRunner _runCommand;
  final ToolInstallStatus Function() _detectTool;

  /// Fetches and parses a YouTube channel's public Atom XML feed (no API key,
  /// no `yt-dlp` subprocess required).
  Future<YouTubeChannelFeed> loadChannelFeed(
    String channelId, {
    String handle = '',
  }) async {
    final url = youtubeAtomFeedUrl(channelId);
    final res = await _http.get(
      Uri.parse(url),
      headers: const {'Accept': 'application/atom+xml, application/xml, text/xml'},
      timeout: const Duration(seconds: 10),
      maxBytes: 1024 * 1024,
    );
    if (res.statusCode != 200) {
      throw TopicSearchException(
        TopicErrorKind.network,
        'Could not load YouTube channel feed (HTTP ${res.statusCode}).',
      );
    }
    return parseYouTubeAtomXml(
      res.body,
      expectedChannelId: channelId.trim(),
      handle: handle,
    );
  }

  /// Resolves a `@handle` URL to a validated `UC...` channel ID via hardened
  /// `yt-dlp` (`--ignore-config --no-plugins --playlist-items 0`).
  Future<String> resolveHandleToChannelId(String input) async {
    final handleUrl = extractYouTubeHandleUrl(input);
    if (handleUrl == null) {
      throw const TopicSearchException(
        TopicErrorKind.parse,
        'Invalid YouTube channel handle.',
      );
    }
    final status = _detectTool();
    if (!status.installed || status.binaryPath == null) {
      throw const TopicSearchException(
        TopicErrorKind.parse,
        'yt-dlp is required to resolve @handles. Install yt-dlp or paste a channel URL with /channel/UC…',
      );
    }
    final result = await _runCommand(
      status.binaryPath!,
      [
        '--ignore-config',
        '--no-plugin-dirs',
        '--playlist-items',
        '0',
        '--no-warnings',
        '--socket-timeout',
        '10',
        '--print',
        'channel_id',
        '--',
        handleUrl,
      ],
      const Duration(seconds: 12),
    );
    if (result.exitCode != 0) {
      throw const TopicSearchException(
        TopicErrorKind.network,
        'Could not resolve YouTube channel handle.',
      );
    }
    for (final line in result.stdout.split('\n')) {
      final candidate = line.trim();
      if (isValidYouTubeChannelId(candidate)) return candidate;
    }
    throw const TopicSearchException(
      TopicErrorKind.parse,
      'yt-dlp did not return a valid channel ID.',
    );
  }

  /// Resolves a validated YouTube [videoId] to a direct HTTPS audio stream URL
  /// using hardened `yt-dlp`, then validates the resulting URL with
  /// [isSafeStreamUrl] before returning it for `StreamRelay` + `mpv`.
  Future<String> resolveAudioStreamUrl(String videoId) async {
    final cleanId = videoId.trim();
    if (!isValidYouTubeVideoId(cleanId)) {
      throw const TopicSearchException(
        TopicErrorKind.parse,
        'Invalid YouTube video ID.',
      );
    }
    final status = _detectTool();
    if (!status.installed || status.binaryPath == null) {
      throw const TopicSearchException(
        TopicErrorKind.parse,
        'yt-dlp is not installed. See Settings → Podcasts & YouTube for install instructions.',
      );
    }
    final watchUrl = youtubeWatchUrl(cleanId);
    final result = await _runCommand(
      status.binaryPath!,
      [
        '--ignore-config',
        '--no-plugin-dirs',
        '--no-playlist',
        '--no-warnings',
        '--socket-timeout',
        '10',
        '-f',
        'bestaudio[protocol^=https]/bestaudio',
        '--get-url',
        '--',
        watchUrl,
      ],
      const Duration(seconds: 15),
    );
    if (result.exitCode != 0) {
      throw const TopicSearchException(
        TopicErrorKind.network,
        'yt-dlp could not resolve an audio stream.',
      );
    }
    for (final line in result.stdout.split('\n')) {
      final url = line.trim();
      if (url.isEmpty) continue;
      final uri = Uri.tryParse(url);
      if (uri == null || uri.scheme.toLowerCase() != 'https') {
        throw const TopicSearchException(
          TopicErrorKind.parse,
          'yt-dlp returned a non-HTTPS stream URL.',
        );
      }
      if (!isSafeStreamUrl(url)) {
        throw const TopicSearchException(
          TopicErrorKind.parse,
          'yt-dlp returned an unsafe stream URL.',
        );
      }
      return url;
    }
    throw const TopicSearchException(
      TopicErrorKind.parse,
      'yt-dlp did not return a playable audio URL.',
    );
  }
}

/// Persistent store of subscribed YouTube channels (`youtube_channels.json`,
/// atomic `0600` writes).
class YouTubeChannelStore {
  YouTubeChannelStore(this.filePath, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now {
    _load();
  }

  final String filePath;
  final DateTime Function() _clock;
  final List<YouTubeChannel> _channels = [];

  List<YouTubeChannel> get channels => List.unmodifiable(_channels);

  bool isSubscribed(String channelId) =>
      _channels.any((c) => c.id == channelId);

  void _load() {
    _channels.clear();
    final f = File(filePath);
    if (!f.existsSync()) return;
    try {
      if (f.lengthSync() > maxYouTubeStoreBytes) return;
      final decoded = jsonDecode(f.readAsStringSync());
      if (decoded is! Map) return;
      final rawList = decoded['channels'];
      if (rawList is! List) return;
      final seen = <String>{};
      for (final item in rawList) {
        if (_channels.length >= maxYouTubeChannels) break;
        final ch = YouTubeChannel.fromJson(item);
        if (ch != null && seen.add(ch.id)) {
          _channels.add(ch);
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
        'channels': [for (final c in _channels) c.toJson()],
      });
      atomicPrivateWrite(filePath, '$payload\n');
      return true;
    } catch (_) {
      return false;
    }
  }

  bool subscribe(YouTubeChannel channel) {
    if (!isValidYouTubeChannelId(channel.id)) return false;
    final idx = _channels.indexWhere((c) => c.id == channel.id);
    final entry = YouTubeChannel(
      id: channel.id,
      title: _capYouTubeText(channel.title, 150).isEmpty
          ? channel.id
          : _capYouTubeText(channel.title, 150),
      handle: _youtubeHandlePattern.hasMatch(channel.handle)
          ? channel.handle
          : (idx >= 0 ? _channels[idx].handle : ''),
      addedAtIso: idx >= 0 && _channels[idx].addedAtIso.isNotEmpty
          ? _channels[idx].addedAtIso
          : _clock().toUtc().toIso8601String(),
    );
    if (idx >= 0) {
      _channels[idx] = entry;
    } else {
      if (_channels.length >= maxYouTubeChannels) return false;
      _channels.insert(0, entry);
    }
    return _save();
  }

  bool unsubscribe(String channelId) {
    final before = _channels.length;
    _channels.removeWhere((c) => c.id == channelId);
    if (_channels.length == before) return false;
    return _save();
  }
}
