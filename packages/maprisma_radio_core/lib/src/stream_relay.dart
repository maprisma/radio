import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'safe_net.dart';
import 'station.dart' show isSafeStreamUrl;

/// Local stream relay: mpv never receives a remote URL.
///
/// Every playback starts a [StreamRelay]: an HTTP server on 127.0.0.1 (random port) that only
/// answers GET requests for paths carrying this play's unguessable token. The relay fetches the
/// station through [UpstreamClient], which opens every connection with [openPublicSocket]
/// (resolve once, every answer public, connect to the checked IP, TLS for the real host name) and
/// follows at most [maxRelayRedirects] redirects itself, each hop checked and pinned again.
/// `.pls`/`.m3u` playlists are resolved here (each entry checked the same way, the first good
/// entry is used); every URI in an HLS playlist is rewritten to a relay URL of its own and fetched
/// the same way when mpv asks for it. DASH and other manifests are refused.

/// English UI keys for relay refusals (translated where they are shown; `/*i18n*/` marks them
/// for tools/i18n-keys).
const String relayMsgBlocked = /*i18n*/ 'Blocked stream on a private or unresolvable host';
const String relayMsgPlaylist = /*i18n*/ 'The station playlist has no playable public entry';
const String relayMsgManifest = /*i18n*/ 'Unsupported stream format (DASH or another manifest type)';
const String relayMsgHlsTag = /*i18n*/ 'The HLS stream uses a tag the player does not relay';
const String relayMsgHeaders = /*i18n*/ 'The stream sent invalid response headers';
const String relayMsgRedirects = /*i18n*/ 'The stream redirects too often';
const String relayMsgStart = /*i18n*/ 'Could not start the local stream relay';

/// Redirect hops the relay follows (each one checked and pinned like the first request).
const int maxRelayRedirects = 5;

/// Cap for the status line plus all response headers of an upstream answer.
const int maxUpstreamHeaderBytes = 32 * 1024;

/// Cap for the number of upstream header lines.
const int maxUpstreamHeaderLines = 128;

/// Cap for a playlist (`.pls`, `.m3u`, HLS) read into memory.
const int maxManifestBytes = 1024 * 1024;

/// Cap for the URIs of one HLS playlist and for the resources one relay remembers.
/// The resource cap is twice the per-playlist cap, so one rewritten playlist never evicts its own
/// entries; eviction is least-recently-used, segments before playlists, never the root.
const int maxHlsUris = 4000;
const int maxRelayResources = 8192;

/// Cap for a forwarded header value (icy-name, content-type …).
const int maxForwardedHeaderValue = 256;

/// User agent the relay sends upstream.
const String relayUserAgent = 'MaprismaRadio/0.9.20';

/// Thrown when a stream is refused for good; [message] is one of the `relayMsg…` keys.
class RelayRefusal implements Exception {
  const RelayRefusal(this.message, [this.detail = '']);
  final String message;
  final String detail;
  @override
  String toString() => 'RelayRefusal: $message${detail.isEmpty ? '' : ' ($detail)'}';
}

/// Keeps printable ASCII only (no CR, LF, NUL or other control characters; dart:io also refuses
/// bytes from 0x80 in header values) and caps the length of a forwarded header value.
String cleanHeaderValue(String raw, {int maxLength = maxForwardedHeaderValue}) {
  final out = StringBuffer();
  for (final r in raw.runes) {
    if (r < 0x20 || r >= 0x7f) continue;
    out.writeCharCode(r);
  }
  var s = out.toString().trim();
  if (s.length > maxLength) {
    s = s.substring(0, maxLength);
    // never end on half a surrogate pair
    if (s.isNotEmpty && (s.codeUnitAt(s.length - 1) & 0xfc00) == 0xd800) s = s.substring(0, s.length - 1);
  }
  return s;
}

final RegExp _rangeRe = RegExp(r'^bytes=\d{0,19}-\d{0,19}$');

/// The Range header mpv sent, when it is one simple byte range; otherwise null (not forwarded).
String? cleanRangeHeader(String? raw) {
  if (raw == null) return null;
  final v = raw.trim();
  if (v.length > 48 || !_rangeRe.hasMatch(v) || v == 'bytes=-') return null;
  return v;
}

final RegExp _tokenName = RegExp(r"^[!#$%&'*+.^_`|~0-9A-Za-z-]+$");
final RegExp _statusLine = RegExp(r'^(?:HTTP/1\.[01]|ICY) (\d{3})(?: .*)?$');
final RegExp _digits = RegExp(r'^\d{1,15}$');
final RegExp _pathChars = RegExp(r'^[\x21-\x7e]*$');

/// Status line and headers of an upstream answer (header names lower-case).
class UpstreamHead {
  const UpstreamHead(this.statusCode, this.headers);
  final int statusCode;
  final Map<String, String> headers;
}

/// Parses the bytes before the empty line of an HTTP/1.x (or ICY) answer.
UpstreamHead parseUpstreamHead(List<int> bytes) {
  final text = latin1.decode(bytes);
  final lines = text.split('\n').map((l) => l.endsWith('\r') ? l.substring(0, l.length - 1) : l).toList();
  while (lines.isNotEmpty && lines.last.isEmpty) {
    lines.removeLast();
  }
  if (lines.isEmpty) throw const RelayRefusal(relayMsgHeaders, 'empty answer');
  final m = _statusLine.firstMatch(lines.first);
  if (m == null) throw const RelayRefusal(relayMsgHeaders, 'bad status line');
  final status = int.parse(m.group(1)!);
  if (lines.length - 1 > maxUpstreamHeaderLines) throw const RelayRefusal(relayMsgHeaders, 'too many header lines');
  final headers = <String, String>{};
  for (final line in lines.skip(1)) {
    if (line.isEmpty) continue;
    if (line.startsWith(' ') || line.startsWith('\t')) continue; // obsolete line folding: ignored
    final colon = line.indexOf(':');
    if (colon <= 0) continue;
    final name = line.substring(0, colon).trim().toLowerCase();
    if (!_tokenName.hasMatch(name)) continue;
    final value = line.substring(colon + 1).trim();
    final prev = headers[name];
    if (prev == null) {
      headers[name] = value;
    } else if (name == 'content-length') {
      if (prev != value) throw const RelayRefusal(relayMsgHeaders, 'conflicting content-length');
    } else if (name == 'location' || name == 'content-type' || name.startsWith('icy-')) {
      // keep the first value of single-value headers
    } else {
      headers[name] = '$prev, $value';
    }
  }
  final cl = headers['content-length'];
  if (cl != null && !_digits.hasMatch(cl)) throw const RelayRefusal(relayMsgHeaders, 'bad content-length');
  return UpstreamHead(status, headers);
}

/// Opens a connection that may only reach a public address (tests swap in fakes).
typedef PublicSocketOpener = Future<Socket> Function(Uri url);

/// One upstream answer: head plus the body as a stream with backpressure.
class UpstreamResponse {
  UpstreamResponse._(this.url, this.head, this._reader);
  final Uri url;
  final UpstreamHead head;
  final _HttpReader _reader;
  int get statusCode => head.statusCode;
  Map<String, String> get headers => head.headers;

  /// Body bytes (chunked transfer decoded). Listen once.
  Stream<List<int>> get body => _reader.body;

  /// Closes the connection (also when the body was never read).
  void close() => _reader.close();
}

/// Minimal HTTP/1.1 GET client on top of [openPublicSocket]: bounded headers, no proxy, no
/// decompression, redirects followed here (at most [maxRedirects]) with every hop checked and
/// pinned again, an idle timeout on the body and a deadline for the answer's headers.
class UpstreamClient {
  UpstreamClient({
    this.userAgent = relayUserAgent,
    this.headerTimeout = const Duration(seconds: 15),
    this.idleTimeout = const Duration(seconds: 30),
    this.maxRedirects = maxRelayRedirects,
    PublicSocketOpener? openSocket,
  }) : _openSocket = openSocket ?? ((u) => openPublicSocket(u));

  final String userAgent;
  final Duration headerTimeout;
  final Duration idleTimeout;
  final int maxRedirects;
  final PublicSocketOpener _openSocket;
  final Set<_HttpReader> _readers = {};
  bool _closed = false;

  /// GET [url]; [range] and [icy] are forwarded. Throws [RelayRefusal] for blocked hosts, bad
  /// headers or too many redirects; other errors for network trouble.
  Future<UpstreamResponse> get(Uri url, {String? range, bool icy = false}) async {
    var current = url.removeFragment();
    for (var hop = 0;; hop++) {
      final resp = await _request(current, range: range, icy: icy);
      final code = resp.statusCode;
      if (code == 301 || code == 302 || code == 303 || code == 307 || code == 308) {
        final loc = resp.headers['location'] ?? '';
        resp.close();
        if (hop >= maxRedirects) throw const RelayRefusal(relayMsgRedirects);
        if (loc.isEmpty) throw const HttpException('redirect without a location');
        try {
          current = current.resolve(loc.trim()).removeFragment();
        } on FormatException {
          throw const RelayRefusal(relayMsgBlocked, 'bad redirect target');
        }
        continue;
      }
      return resp;
    }
  }

  Future<UpstreamResponse> _request(Uri url, {String? range, required bool icy}) async {
    if (_closed) throw const SocketException('relay closed');
    final text = url.toString();
    if (!isSafeStreamUrl(text)) throw RelayRefusal(relayMsgBlocked, 'unsafe URL');
    final path = url.path.isEmpty ? '/' : url.path;
    final target = url.hasQuery ? '$path?${url.query}' : path;
    if (!_pathChars.hasMatch(target) || !target.startsWith('/')) {
      throw const RelayRefusal(relayMsgBlocked, 'unsafe URL');
    }
    final Socket sock;
    try {
      sock = await _openSocket(url);
    } on BlockedHostException catch (e) {
      throw RelayRefusal(relayMsgBlocked, e.message);
    }
    final reader = _HttpReader(sock, idleTimeout, onClosed: (r) => _readers.remove(r));
    _readers.add(reader);
    if (_closed) {
      reader.close();
      throw const SocketException('relay closed');
    }
    final host = url.host.contains(':') ? '[${url.host}]' : url.host;
    final secure = url.scheme.toLowerCase() == 'https';
    final defaultPort = secure ? 443 : 80;
    final hostHeader = (url.hasPort && url.port != defaultPort) ? '$host:${url.port}' : host;
    final req = StringBuffer()
      ..write('GET $target HTTP/1.1\r\n')
      ..write('Host: $hostHeader\r\n')
      ..write('User-Agent: $userAgent\r\n')
      ..write('Accept: */*\r\n')
      ..write('Accept-Encoding: identity\r\n')
      ..write('Connection: close\r\n');
    if (range != null) req.write('Range: $range\r\n');
    if (icy) req.write('Icy-MetaData: 1\r\n');
    req.write('\r\n');
    try {
      sock.add(ascii.encode(req.toString()));
      final head = await reader.readHead(headerTimeout);
      return UpstreamResponse._(url, head, reader);
    } on Object {
      reader.close();
      rethrow;
    }
  }

  /// Closes every open upstream connection; later requests fail.
  void close() {
    _closed = true;
    for (final r in _readers.toList()) {
      r.close();
    }
    _readers.clear();
  }
}

enum _BodyMode { none, length, chunked, untilClose }

/// Reads one HTTP/1.x answer from a socket: bounded head, then the body (identity or chunked)
/// into a stream that pauses the socket while its listener is paused (bounded buffering).
class _HttpReader {
  _HttpReader(this._socket, this._idle, {required this.onClosed}) {
    _sub = _socket.listen(_onData, onError: _onError, onDone: _onDone, cancelOnError: true);
    _headDone.future.ignore(); // errors reach readHead's caller; none go unhandled
    _socket.done.ignore(); // write errors (reset) surface on the read side
  }

  final Socket _socket;
  final Duration _idle;
  final void Function(_HttpReader) onClosed;
  late final StreamSubscription<Uint8List> _sub;
  final Completer<UpstreamHead> _headDone = Completer<UpstreamHead>();
  Uint8List _headBuf = Uint8List(4096);
  int _headLen = 0;
  bool _inBody = false;
  bool _closed = false;
  _BodyMode _mode = _BodyMode.untilClose;
  int _remaining = 0;
  Timer? _headTimer;
  Timer? _idleTimer;
  bool _paused = false;
  final List<Uint8List> _pending = [];
  late final StreamController<List<int>> _out = StreamController<List<int>>(
    onListen: _onListen,
    onPause: () {
      _paused = true;
      _idleTimer?.cancel();
      if (!_closed) _sub.pause();
    },
    onResume: () {
      _paused = false;
      _armIdle();
      if (!_closed) _sub.resume();
    },
    onCancel: close,
  );
  bool _listened = false;
  bool _socketDone = false;

  // chunked state
  int _chunkState = 0; // 0 size line, 1 data, 2 CRLF after data, 3 trailers
  final BytesBuilder _line = BytesBuilder(copy: true);
  int _trailerBytes = 0;

  Stream<List<int>> get body => _out.stream;

  Future<UpstreamHead> readHead(Duration timeout) {
    _headTimer = Timer(timeout, () {
      if (!_headDone.isCompleted) {
        _headDone.completeError(TimeoutException('upstream headers timed out'));
        close();
      }
    });
    return _headDone.future;
  }

  void _onData(Uint8List data) {
    if (_closed) return;
    if (!_inBody) {
      _addHead(data);
      return;
    }
    _armIdle();
    _feedBody(data);
  }

  void _addHead(Uint8List data) {
    final start = _headLen < 3 ? 0 : _headLen - 3;
    if (_headLen + data.length > _headBuf.length) {
      var size = _headBuf.length * 2;
      while (size < _headLen + data.length) {
        size *= 2;
      }
      final grown = Uint8List(min(size, maxUpstreamHeaderBytes + data.length));
      grown.setRange(0, _headLen, _headBuf);
      _headBuf = grown;
    }
    _headBuf.setRange(_headLen, _headLen + data.length, data);
    _headLen += data.length;
    var end = -1;
    var bodyStart = -1;
    for (var i = start; i < _headLen; i++) {
      if (_headBuf[i] != 0x0a) continue;
      if (i + 1 < _headLen && _headBuf[i + 1] == 0x0a) {
        end = i;
        bodyStart = i + 2;
        break;
      }
      if (i + 2 < _headLen && _headBuf[i + 1] == 0x0d && _headBuf[i + 2] == 0x0a) {
        end = i;
        bodyStart = i + 3;
        break;
      }
    }
    if (end < 0) {
      if (_headLen > maxUpstreamHeaderBytes) {
        _failHead(const RelayRefusal(relayMsgHeaders, 'headers too large'));
      }
      return;
    }
    if (end > maxUpstreamHeaderBytes) {
      _failHead(const RelayRefusal(relayMsgHeaders, 'headers too large'));
      return;
    }
    final UpstreamHead head;
    try {
      head = parseUpstreamHead(Uint8List.sublistView(_headBuf, 0, end));
    } on Object catch (e) {
      _failHead(e);
      return;
    }
    _headTimer?.cancel();
    _inBody = true;
    final te = (head.headers['transfer-encoding'] ?? '').toLowerCase();
    final code = head.statusCode;
    if (code == 204 || code == 304 || (code >= 100 && code < 200)) {
      _mode = _BodyMode.none;
    } else if (te.isNotEmpty) {
      _mode = te.split(',').last.trim() == 'chunked' ? _BodyMode.chunked : _BodyMode.untilClose;
    } else if (head.headers['content-length'] != null) {
      _mode = _BodyMode.length;
      _remaining = int.parse(head.headers['content-length']!);
      if (_remaining == 0) _mode = _BodyMode.none;
    }
    final rest = Uint8List.fromList(Uint8List.sublistView(_headBuf, bodyStart, _headLen));
    _headBuf = Uint8List(0);
    _headLen = 0;
    if (rest.isNotEmpty) _pending.add(rest);
    _sub.pause(); // until the body is listened to
    _headDone.complete(head);
  }

  void _failHead(Object e) {
    if (!_headDone.isCompleted) _headDone.completeError(e);
    close();
  }

  void _onListen() {
    _listened = true;
    if (_closed) {
      _out.close();
      return;
    }
    if (_mode == _BodyMode.none) {
      _finish();
      return;
    }
    final pending = List<Uint8List>.of(_pending);
    _pending.clear();
    for (final p in pending) {
      _feedBody(p);
      if (_closed) return;
    }
    if (_socketDone) {
      _endOfSocket();
      return;
    }
    _armIdle();
    _sub.resume();
  }

  void _armIdle() {
    _idleTimer?.cancel();
    if (_closed || !_inBody || _paused || !_listened) return;
    _idleTimer = Timer(_idle, () {
      if (_closed) return;
      if (!_out.isClosed) _out.addError(TimeoutException('upstream stalled'));
      close();
    });
  }

  void _emit(List<int> bytes) {
    if (bytes.isEmpty || _out.isClosed) return;
    _out.add(bytes);
  }

  void _feedBody(Uint8List data) {
    switch (_mode) {
      case _BodyMode.none:
        _finish();
      case _BodyMode.untilClose:
        _emit(data);
      case _BodyMode.length:
        if (data.length >= _remaining) {
          _emit(Uint8List.sublistView(data, 0, _remaining));
          _remaining = 0;
          _finish();
        } else {
          _remaining -= data.length;
          _emit(data);
        }
      case _BodyMode.chunked:
        _feedChunked(data);
    }
  }

  void _feedChunked(Uint8List data) {
    var i = 0;
    while (i < data.length && !_closed) {
      switch (_chunkState) {
        case 0: // size line
          final nl = data.indexOf(0x0a, i);
          final stop = nl < 0 ? data.length : nl;
          _line.add(Uint8List.sublistView(data, i, stop));
          if (_line.length > 1024) {
            _bodyError(const FormatException('chunk size line too long'));
            return;
          }
          if (nl < 0) return;
          i = nl + 1;
          var text = latin1.decode(_line.takeBytes()).trim();
          final semi = text.indexOf(';');
          if (semi >= 0) text = text.substring(0, semi).trim();
          if (text.isEmpty || text.length > 12 || !RegExp(r'^[0-9a-fA-F]+$').hasMatch(text)) {
            _bodyError(const FormatException('bad chunk size'));
            return;
          }
          _remaining = int.parse(text, radix: 16);
          _chunkState = _remaining == 0 ? 3 : 1;
        case 1: // data
          final take = min(_remaining, data.length - i);
          _emit(Uint8List.sublistView(data, i, i + take));
          i += take;
          _remaining -= take;
          if (_remaining == 0) _chunkState = 2;
        case 2: // CRLF after data
          final b = data[i++];
          if (b == 0x0a) {
            _chunkState = 0;
          } else if (b != 0x0d) {
            _bodyError(const FormatException('missing chunk terminator'));
            return;
          }
        case 3: // trailers up to an empty line
          final nl = data.indexOf(0x0a, i);
          final stop = nl < 0 ? data.length : nl;
          _line.add(Uint8List.sublistView(data, i, stop));
          _trailerBytes += stop - i;
          if (_trailerBytes > 8192) {
            _bodyError(const FormatException('trailers too large'));
            return;
          }
          if (nl < 0) return;
          i = nl + 1;
          final t = latin1.decode(_line.takeBytes()).trim();
          if (t.isEmpty) {
            _finish();
            return;
          }
      }
    }
  }

  void _bodyError(Object e) {
    if (!_out.isClosed) _out.addError(e);
    close();
  }

  void _finish() {
    if (_closed) return;
    _closed = true;
    _cleanup();
    if (!_out.isClosed) _out.close();
  }

  void _onError(Object e) {
    if (!_inBody) {
      _failHead(e);
      return;
    }
    _bodyError(e);
  }

  void _onDone() {
    if (!_inBody) {
      _failHead(const SocketException('connection closed before the answer'));
      return;
    }
    _socketDone = true;
    if (!_listened) return; // delivered once someone listens
    _endOfSocket();
  }

  void _endOfSocket() {
    if (_closed) return;
    if (_mode == _BodyMode.length && _remaining > 0 || _mode == _BodyMode.chunked) {
      _bodyError(const SocketException('connection closed mid-body'));
      return;
    }
    _finish();
  }

  void _cleanup() {
    _headTimer?.cancel();
    _idleTimer?.cancel();
    _pending.clear();
    unawaited(_sub.cancel().catchError((_) {}));
    _socket.destroy();
    onClosed(this);
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _cleanup();
    if (!_headDone.isCompleted) _headDone.completeError(const SocketException('closed'));
    if (_listened && !_out.isClosed) _out.close();
  }
}

/// The first bytes of a body plus the rest as a stream (backpressure kept).
class _Peeked {
  _Peeked(this.head, this.rest);
  final Uint8List head;
  final Stream<List<int>> rest;
}

/// Bytes looked at before a body is classified (more while leading ID3v2 tags last).
const int relayPeekBytes = 512;

/// Cap for the look-ahead past leading ID3v2 tags. mpv's format probe reads at most 1 MiB, so a
/// playlist hidden behind a longer tag is never seen by it either.
const int maxRelayPeekBytes = 2 * 1024 * 1024;

/// Leading ID3v2 tags beyond this count make a body refused (ffmpeg's probe skips them all).
const int maxLeadingId3Tags = 64;

/// End offsets of the leading ID3v2 tags (where a demuxer probe looks next), at most
/// [maxLeadingId3Tags] + 1 of them and never past [maxRelayPeekBytes].
List<int> id3TagEnds(Uint8List b) {
  final ends = <int>[];
  var off = 0;
  while (ends.length <= maxLeadingId3Tags && off < maxRelayPeekBytes) {
    if (b.length < off + 10) break;
    if (b[off] != 0x49 || b[off + 1] != 0x44 || b[off + 2] != 0x33) break; // "ID3"
    if (b[off + 3] == 0xff || b[off + 4] == 0xff) break;
    if ((b[off + 6] | b[off + 7] | b[off + 8] | b[off + 9]) & 0x80 != 0) break;
    final size = (b[off + 6] << 21) | (b[off + 7] << 14) | (b[off + 8] << 7) | b[off + 9];
    off += 10 + size + ((b[off + 5] & 0x10) != 0 ? 10 : 0);
    ends.add(off);
  }
  return ends;
}

/// How many bytes [_peek] wants before classifying [head].
int _peekNeed(Uint8List head) {
  final ends = id3TagEnds(head);
  if (ends.isEmpty || ends.length > maxLeadingId3Tags) return relayPeekBytes;
  return min(ends.last + relayPeekBytes, maxRelayPeekBytes);
}

/// Reads the first bytes of a body (see [_peekNeed]); the rest stays a paused stream. A body that
/// does not deliver them within [timeout] is an error, never classified on partial data.
Future<_Peeked> _peek(Stream<List<int>> body, Duration timeout) {
  final done = Completer<_Peeked>();
  final buf = BytesBuilder(copy: false);
  late final StreamSubscription<List<int>> sub;
  late final StreamController<List<int>> rest;
  var restListened = false;
  var ended = false;
  var want = relayPeekBytes;
  Object? endError;
  Timer? timer;
  void complete() {
    if (done.isCompleted) return;
    timer?.cancel();
    if (!ended) sub.pause();
    done.complete(_Peeked(buf.takeBytes(), rest.stream));
  }

  rest = StreamController<List<int>>(
    onListen: () {
      restListened = true;
      if (ended) {
        if (endError != null) rest.addError(endError!);
        rest.close();
      } else {
        sub.resume();
      }
    },
    onPause: () => sub.pause(),
    onResume: () => sub.resume(),
    onCancel: () => sub.cancel(),
  );
  sub = body.listen(
    (chunk) {
      if (!done.isCompleted) {
        buf.add(chunk);
        if (buf.length >= want) {
          want = _peekNeed(buf.toBytes());
          if (buf.length >= want) complete();
        }
      } else {
        rest.add(chunk);
      }
    },
    onError: (Object e) {
      if (!done.isCompleted) {
        timer?.cancel();
        done.completeError(e);
        return;
      }
      ended = true;
      if (restListened) {
        rest.addError(e);
        rest.close();
      } else {
        endError = e;
      }
    },
    onDone: () {
      ended = true;
      if (!done.isCompleted) {
        complete();
      }
      if (restListened) rest.close();
    },
    cancelOnError: true,
  );
  timer = Timer(timeout, () {
    if (done.isCompleted) return;
    unawaited(sub.cancel().catchError((Object _) {}));
    done.completeError(TimeoutException('upstream body did not start in time'));
  });
  return done.future;
}

/// Reads at most [maxBytes] of a body (bounded; throws when it is longer or stalls).
Future<Uint8List> _readBounded(Uint8List head, Stream<List<int>> rest, int maxBytes, Duration timeout) async {
  final buf = BytesBuilder(copy: false)..add(head);
  if (buf.length > maxBytes) throw const RelayRefusal(relayMsgManifest, 'playlist too large');
  await for (final chunk in rest.timeout(timeout)) {
    buf.add(chunk);
    if (buf.length > maxBytes) throw const RelayRefusal(relayMsgManifest, 'playlist too large');
  }
  return buf.takeBytes();
}

/// What an upstream body is, judged from its first bytes, type and path.
enum RelayContentKind { media, m3u, pls, refused }

const Set<String> _playlistTypes = {
  'audio/x-scpls',
  'audio/scpls',
  'audio/mpegurl',
  'audio/x-mpegurl',
  'application/x-mpegurl',
  'application/mpegurl',
  'application/vnd.apple.mpegurl',
  'application/vnd.apple.mpegurl.audio',
  'video/x-mpegurl',
};

bool _isTexty(Uint8List b) {
  if (b.isEmpty) return false;
  for (final c in b) {
    if (c < 0x20 && c != 0x09 && c != 0x0a && c != 0x0d) return false;
    if (c == 0x7f) return false;
  }
  return true;
}

String _baseType(String contentType) => contentType.split(';').first.trim().toLowerCase();

/// Classifies a body from its first bytes ([head]), Content-Type and URL path.
RelayContentKind classifyBody(Uint8List head, String contentType, String path) {
  // demuxer probes skip leading ID3v2 tags: a playlist behind them counts as a playlist, and a
  // flood of tags is refused outright
  final id3Ends = id3TagEnds(head);
  if (id3Ends.length > maxLeadingId3Tags) return RelayContentKind.refused;
  for (final end in id3Ends) {
    if (end >= head.length) break;
    var behind = latin1.decode(Uint8List.sublistView(head, end, min(head.length, end + 64)));
    if (behind.startsWith('\u00ef\u00bb\u00bf')) behind = behind.substring(3);
    final b = behind.trimLeft().toLowerCase();
    if (b.startsWith('#extm3u')) return RelayContentKind.m3u;
    if (b.startsWith('[playlist]')) return RelayContentKind.pls;
  }
  var text = latin1.decode(head.length > 4096 ? Uint8List.sublistView(head, 0, 4096) : head);
  if (text.startsWith('ï»¿')) text = text.substring(3); // UTF-8 BOM
  final trimmed = text.trimLeft();
  final lower = trimmed.toLowerCase();
  final type = _baseType(contentType);
  final p = path.toLowerCase();
  if (lower.startsWith('#extm3u')) return RelayContentKind.m3u;
  if (lower.startsWith('[playlist]')) return RelayContentKind.pls;
  if (type == 'application/dash+xml' || p.endsWith('.mpd')) return RelayContentKind.refused;
  final texty = _isTexty(head.length > 4096 ? Uint8List.sublistView(head, 0, 4096) : head);
  if (texty) {
    if (lower.startsWith('<') ||
        lower.startsWith('ffconcat') ||
        lower.startsWith('[reference]') ||
        lower.contains('<?xml') ||
        lower.contains('<mpd') ||
        lower.contains('<asx') ||
        lower.contains('<smil') ||
        lower.contains('<html')) {
      return RelayContentKind.refused;
    }
    final firstLine = trimmed.split('\n').first.trim().toLowerCase();
    if (firstLine.startsWith('http://') || firstLine.startsWith('https://')) return RelayContentKind.m3u;
    if (type == 'audio/x-scpls' || type == 'audio/scpls' || p.endsWith('.pls')) return RelayContentKind.pls;
    if (_playlistTypes.contains(type) || p.endsWith('.m3u') || p.endsWith('.m3u8')) return RelayContentKind.m3u;
  }
  return RelayContentKind.media;
}

/// Cap for the entries of a `.pls`/`.m3u` playlist that are tried.
const int maxPlaylistEntriesTried = 8;

/// The stream URLs of a `.pls` (`FileN=`) or `.m3u` playlist, relative entries resolved against
/// [base]; only safe http(s) URLs (their hosts are checked again when they are fetched).
List<Uri> playlistEntries(String text, Uri base, {required bool pls}) {
  final raw = <(int, String)>[];
  var order = 0;
  for (final line in const LineSplitter().convert(text)) {
    final l = line.trim();
    if (l.isEmpty) continue;
    if (pls) {
      final eq = l.indexOf('=');
      if (eq <= 0) continue;
      final key = l.substring(0, eq).trim().toLowerCase();
      if (!key.startsWith('file')) continue;
      raw.add((int.tryParse(key.substring(4)) ?? 1 << 30, l.substring(eq + 1).trim()));
    } else {
      if (l.startsWith('#')) continue;
      raw.add((order++, l));
    }
  }
  raw.sort((a, b) => a.$1.compareTo(b.$1));
  final out = <Uri>[];
  final seen = <String>{};
  for (final (_, v) in raw) {
    Uri u;
    try {
      u = base.resolve(v).removeFragment();
    } on FormatException {
      continue;
    }
    final s = u.toString();
    if (!isSafeStreamUrl(s) || !seen.add(s)) continue;
    out.add(u);
    if (out.length >= 64) break;
  }
  return out;
}

/// True when an `#EXTM3U` text is an HLS playlist (it carries `#EXT-X-` tags).
bool isHlsText(String text) {
  for (final raw in const LineSplitter().convert(text)) {
    if (raw.trimLeft().startsWith('#EXT-X-')) return true;
  }
  return false;
}

/// How a URI found in an HLS playlist is fetched later.
enum HlsUriKind { playlist, raw }

// Tags whose URI attribute the relay rewrites (kind of the referenced resource).
const Map<String, HlsUriKind> _hlsUriTags = {
  'EXT-X-MEDIA': HlsUriKind.playlist,
  'EXT-X-I-FRAME-STREAM-INF': HlsUriKind.playlist,
  'EXT-X-RENDITION-REPORT': HlsUriKind.playlist,
  'EXT-X-KEY': HlsUriKind.raw,
  'EXT-X-SESSION-KEY': HlsUriKind.raw,
  'EXT-X-MAP': HlsUriKind.raw,
  'EXT-X-PART': HlsUriKind.raw,
  'EXT-X-PRELOAD-HINT': HlsUriKind.raw,
  'EXT-X-SESSION-DATA': HlsUriKind.raw,
};

// Tags that point elsewhere but that no player here uses: dropped from the relayed playlist.
const Set<String> _hlsDroppedTags = {'EXT-X-CONTENT-STEERING', 'EXT-X-DATERANGE', 'EXT-X-DEFINE'};

// Tags without URIs that are passed on unchanged.
const Set<String> _hlsPlainTags = {
  'EXTM3U',
  'EXTINF',
  'EXT-X-VERSION',
  'EXT-X-TARGETDURATION',
  'EXT-X-MEDIA-SEQUENCE',
  'EXT-X-DISCONTINUITY-SEQUENCE',
  'EXT-X-DISCONTINUITY',
  'EXT-X-ENDLIST',
  'EXT-X-PLAYLIST-TYPE',
  'EXT-X-I-FRAMES-ONLY',
  'EXT-X-INDEPENDENT-SEGMENTS',
  'EXT-X-START',
  'EXT-X-PROGRAM-DATE-TIME',
  'EXT-X-BYTERANGE',
  'EXT-X-GAP',
  'EXT-X-BITRATE',
  'EXT-X-SERVER-CONTROL',
  'EXT-X-PART-INF',
  'EXT-X-SKIP',
  'EXT-X-ALLOW-CACHE',
  'EXT-X-CUE-OUT',
  'EXT-X-CUE-IN',
  'EXT-X-CUE-OUT-CONT',
};

// One attribute in the strict form the relay accepts and re-emits: KEY=value or KEY="quoted".
// Quoted values never hold a quote, a backslash (ffmpeg's parser reads \" as an escape) or a
// control character; plain values never hold whitespace (ffmpeg ends them there), a comma, a
// quote, '=' or a backslash. ffmpeg therefore reads the re-emitted line exactly as parsed here.
final RegExp _strictAttr = RegExp(r'([A-Za-z0-9-]+)=("[^"\\\x00-\x1f\x7f]*"|[^",=\\\s\x00-\x1f\x7f]+)');

/// Parses an HLS attribute list strictly (see [_strictAttr]); null when it is anything else.
List<(String, String)>? _parseAttributes(String s) {
  final out = <(String, String)>[];
  var pos = 0;
  while (true) {
    final m = _strictAttr.matchAsPrefix(s, pos);
    if (m == null) return null;
    out.add((m.group(1)!.toUpperCase(), m.group(2)!));
    pos = m.end;
    if (pos == s.length) return out;
    if (s.codeUnitAt(pos) != 0x2c) return null; // ','
    pos++;
    while (pos < s.length && (s.codeUnitAt(pos) == 0x20 || s.codeUnitAt(pos) == 0x09)) {
      pos++;
    }
    if (pos == s.length) return out;
  }
}

String _unquote(String v) => v.length >= 2 && v.startsWith('"') && v.endsWith('"') ? v.substring(1, v.length - 1) : v;

final RegExp _badPlaylistChars = RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f\\]');
final RegExp _extinfDuration = RegExp(r'^\s*(-?[0-9]{1,9}(?:\.[0-9]{1,9})?)');

/// Rewrites an HLS playlist: every URI (variant playlists, segments, keys, init sections,
/// renditions …), relative or absolute, becomes the relay URL [register] returns for it. Tags
/// with attributes are re-emitted in a strict canonical form, `#EXTINF` loses its title, plain
/// comments and unknown URI-free tags are dropped. Throws [RelayRefusal] for unknown tags that
/// carry a URI, attribute lists outside the strict form, backslashes or control characters, and
/// URIs that are not plain public http(s) URLs. With [relayPrefix], the result is checked once
/// more: every `://` in it must start a URL under that prefix.
String rewriteHlsPlaylist(
  String text,
  Uri base,
  String Function(Uri target, HlsUriKind kind) register, {
  String? relayPrefix,
}) {
  if (_badPlaylistChars.hasMatch(text)) {
    throw const RelayRefusal(relayMsgHlsTag, 'backslash or control character in the playlist');
  }
  final out = StringBuffer();
  var nextIsVariant = false;
  var uris = 0;
  Uri resolve(String raw) {
    final v = raw.trim();
    Uri target;
    try {
      target = base.resolve(v).removeFragment();
    } on FormatException {
      throw const RelayRefusal(relayMsgBlocked, 'bad HLS URI');
    }
    if (!isSafeStreamUrl(target.toString())) throw const RelayRefusal(relayMsgBlocked, 'unsafe HLS URI');
    if (++uris > maxHlsUris) throw const RelayRefusal(relayMsgManifest, 'too many HLS URIs');
    return target;
  }

  List<String> canonical(String tag, String attrs, HlsUriKind? uriKind) {
    final parsed = _parseAttributes(attrs);
    if (parsed == null) throw RelayRefusal(relayMsgHlsTag, 'unreadable $tag');
    final rebuilt = <String>[];
    for (final (k, v) in parsed) {
      if (k == 'URI' && uriKind != null) {
        rebuilt.add('URI="${register(resolve(_unquote(v)), uriKind)}"');
      } else if (k.endsWith('URI') || v.contains('://')) {
        throw RelayRefusal(relayMsgHlsTag, '$k in $tag');
      } else {
        rebuilt.add('$k=$v');
      }
    }
    return rebuilt;
  }

  var first = true;
  for (final raw in const LineSplitter().convert(text)) {
    final line = raw.trim();
    if (first) {
      first = false;
      final l = line.startsWith('﻿') ? line.substring(1) : line;
      if (l != '#EXTM3U') throw const RelayRefusal(relayMsgManifest, 'not an HLS playlist');
      out.write('#EXTM3U\n');
      continue;
    }
    if (line.isEmpty) continue;
    if (line.startsWith('#')) {
      if (!line.startsWith('#EXT')) continue; // plain comments are dropped
      final colon = line.indexOf(':');
      final tag = (colon < 0 ? line.substring(1) : line.substring(1, colon)).toUpperCase();
      final attrs = colon < 0 ? '' : line.substring(colon + 1);
      if (tag == 'EXT-X-STREAM-INF') {
        out.write('#$tag:${canonical(tag, attrs, null).join(',')}\n');
        nextIsVariant = true;
        continue;
      }
      final uriKind = _hlsUriTags[tag];
      if (uriKind != null) {
        out.write('#$tag:${canonical(tag, attrs, uriKind).join(',')}\n');
        continue;
      }
      if (tag == 'EXTINF') {
        out.write('#EXTINF:${_extinfDuration.firstMatch(attrs)?.group(1) ?? '0'},\n');
        continue;
      }
      if (_hlsDroppedTags.contains(tag)) continue;
      if (_hlsPlainTags.contains(tag)) {
        if (RegExp(r'URI\s*=|://', caseSensitive: false).hasMatch(attrs)) {
          throw RelayRefusal(relayMsgHlsTag, 'URI in $tag');
        }
        out.write(colon < 0 ? '#$tag\n' : '#$tag:$attrs\n');
        continue;
      }
      // unknown tag: refused when it carries anything that looks like a URI, dropped otherwise
      if (RegExp(r'URI\s*=|://', caseSensitive: false).hasMatch(attrs)) {
        throw RelayRefusal(relayMsgHlsTag, tag);
      }
      continue;
    }
    final target = resolve(line);
    out.write('${register(target, nextIsVariant ? HlsUriKind.playlist : HlsUriKind.raw)}\n');
    nextIsVariant = false;
  }
  if (first) throw const RelayRefusal(relayMsgManifest, 'empty playlist');
  final result = out.toString();
  if (relayPrefix != null) {
    // the last word: nothing in the relayed playlist may point anywhere but this relay
    var i = result.indexOf('://');
    while (i >= 0) {
      if (i < 4 || result.substring(i - 4, i) != 'http' || !result.startsWith(relayPrefix, i - 4)) {
        throw const RelayRefusal(relayMsgHlsTag, 'a URL outside the relay survived the rewrite');
      }
      i = result.indexOf('://', i + 3);
    }
    for (final l in const LineSplitter().convert(result)) {
      if (l.isNotEmpty && !l.startsWith('#') && !l.startsWith(relayPrefix)) {
        throw const RelayRefusal(relayMsgHlsTag, 'a URI outside the relay survived the rewrite');
      }
    }
  }
  return result;
}

enum _ResKind { root, hlsPlaylist, raw }

class _Resource {
  _Resource(this.id, this.url, this.kind, this.name);
  final String id;
  final Uri url;
  final _ResKind kind;
  final String name;

  /// For the root: the URL that turned out to be media (the station URL or a playlist entry).
  Uri? mediaUrl;
}

String _randomToken() {
  final rnd = Random.secure();
  final bytes = Uint8List.fromList(List<int>.generate(16, (_) => rnd.nextInt(256)));
  return base64Url.encode(bytes).replaceAll('=', '');
}

/// Constant-time comparison of two ASCII tokens.
bool tokensEqual(String a, String b) {
  var diff = a.length ^ b.length;
  for (var i = 0; i < b.length; i++) {
    final ca = i < a.length ? a.codeUnitAt(i) : 0;
    diff |= ca ^ b.codeUnitAt(i);
  }
  return diff == 0;
}

final RegExp _manifestExt = RegExp(r'\.(m3u8?|pls|mpd|xspf|asx|smil?|ism|f4m|ffconcat|txt|xml)$', caseSensitive: false);

/// The relay path name of a resource: the upstream file name (segments keep their extension for
/// ffmpeg's checks), but never a playlist/manifest extension (ffmpeg's HLS probe accepts any
/// body under a `.m3u8` name). Rewritten HLS playlists are always `index.m3u8`.
String _safeName(Uri url) {
  final segs = url.pathSegments.where((s) => s.isNotEmpty).toList();
  var name = segs.isEmpty ? 'stream' : segs.last;
  name = name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  if (name.length > 64) name = name.substring(name.length - 64);
  if (name.isEmpty || name.startsWith('.')) name = 'stream$name';
  if (_manifestExt.hasMatch(name)) name = '$name.bin';
  return name;
}

/// Response headers passed back to mpv (all others are dropped).
const List<String> relayForwardedHeaders = [
  'content-type',
  'content-length',
  'content-range',
  'accept-ranges',
  'icy-name',
  'icy-genre',
  'icy-br',
  'icy-metaint',
  'icy-description',
];

final RegExp _contentRangeRe = RegExp(r'^bytes (\d{1,19}-\d{1,19}|\*)/(\d{1,19}|\*)$');
final RegExp _mediaTypeRe = RegExp(r'^[a-z0-9][a-z0-9!#$&^_.+-]{0,63}/[a-z0-9][a-z0-9!#$&^_.+-]{0,63}$');

/// The allowlisted, cleaned headers of an upstream media answer as mpv gets them.
Map<String, String> forwardableHeaders(Map<String, String> upstream) {
  final out = <String, String>{};
  for (final name in relayForwardedHeaders) {
    final raw = upstream[name];
    if (raw == null) continue;
    final v = cleanHeaderValue(raw);
    if (v.isEmpty) continue;
    switch (name) {
      case 'content-type':
        final base = _baseType(v);
        if (_mediaTypeRe.hasMatch(base) && !_playlistTypes.contains(base) && !base.contains('xml') && !base.startsWith('text/')) {
          out[name] = base;
        }
      case 'content-length':
        if (_digits.hasMatch(v)) out[name] = v;
      case 'content-range':
        if (_contentRangeRe.hasMatch(v)) out[name] = v;
      case 'accept-ranges':
        if (v == 'bytes' || v == 'none') out[name] = v;
      case 'icy-metaint':
      case 'icy-br':
        if (RegExp(r'^\d{1,7}$').hasMatch(v)) out[name] = v;
      default:
        out[name] = v;
    }
  }
  return out;
}

/// Starts a relay for one playback; [onRefused] gets a `relayMsg…` key when the stream is refused.
typedef StreamRelayStarter = Future<StreamRelay> Function(Uri upstream, void Function(String message) onRefused);

/// Per-play local HTTP relay (see the library comment above).
class StreamRelay {
  /// Binds 127.0.0.1 on a random port; [upstream] must be a safe http(s) URL.
  static Future<StreamRelay> start(
    Uri upstream, {
    UpstreamClient? client,
    void Function(String message)? onRefused,
    Duration peekTimeout = const Duration(seconds: 10),
    int maxConnections = 8,
    String procNetTcpPath = '/proc/net/tcp',
    int? localUidOverride,
  }) async {
    if (!isSafeStreamUrl(upstream.toString())) throw const RelayRefusal(relayMsgBlocked, 'unsafe URL');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server
      ..autoCompress = false
      ..serverHeader = null
      ..idleTimeout = const Duration(seconds: 30);
    server.defaultResponseHeaders.clear();
    final relay = StreamRelay._(
      server,
      _randomToken(),
      client ?? UpstreamClient(),
      onRefused,
      peekTimeout,
      maxConnections,
      procNetTcpPath,
      localUidOverride ?? (Platform.isLinux ? _readLinuxSelfUid() : null),
    );
    relay._root = relay._register(upstream, _ResKind.root);
    server.listen(relay._onRequest, onError: (_) {});
    return relay;
  }

  StreamRelay._(
    this._server,
    this._token,
    this._client,
    this._onRefused,
    this.peekTimeout,
    this.maxConnections,
    this._procNetTcpPath,
    this._localUid,
  ) : port = _server.port;

  final HttpServer _server;
  final String _token;
  final UpstreamClient _client;
  final void Function(String message)? _onRefused;
  final Duration peekTimeout;
  final int maxConnections;
  final String _procNetTcpPath;
  final int? _localUid;
  final Map<String, _Resource> _resources = {};
  final Map<String, String> _byUrl = {};
  late final _Resource _root;
  int _active = 0;
  bool _closed = false;

  bool get isClosed => _closed;

  /// Port on 127.0.0.1.
  final int port;

  /// The only URL mpv gets for this playback.
  Uri get playUrl => _urlFor(_root);

  Uri _urlFor(_Resource r) => Uri(scheme: 'http', host: '127.0.0.1', port: port, path: '/$_token/${r.id}/${r.name}');

  _Resource _register(Uri url, _ResKind kind) {
    final key = '${kind.index} $url';
    final known = _byUrl[key];
    if (known != null && _resources.containsKey(known)) return _touch(known);
    while (_resources.length >= maxRelayResources) {
      // least recently used first: old segments before playlists; the root stays
      var victim = _resources.keys.firstWhere((k) => _resources[k]!.kind == _ResKind.raw, orElse: () => '');
      if (victim.isEmpty) {
        victim = _resources.keys.firstWhere((k) => _resources[k]!.kind == _ResKind.hlsPlaylist, orElse: () => '');
      }
      if (victim.isEmpty) break;
      final r = _resources.remove(victim)!;
      _byUrl.remove('${r.kind.index} ${r.url}');
    }
    final name = switch (kind) {
      _ResKind.root => 'stream',
      _ResKind.hlsPlaylist => 'index.m3u8',
      _ResKind.raw => _safeName(url),
    };
    final r = _Resource(_randomToken(), url, kind, name);
    _resources[r.id] = r;
    _byUrl[key] = r.id;
    return r;
  }

  /// Marks a resource as just used (moves it to the end of the eviction order).
  _Resource _touch(String id) {
    final r = _resources.remove(id)!;
    _resources[id] = r;
    return r;
  }

  void _refuse(RelayRefusal e) {
    if (_closed) return;
    try {
      _onRefused?.call(e.message);
    } on Object {
      // the player's callback must never take the relay down
    }
  }

  static int? _readLinuxSelfUid() {
    try {
      final lines = File('/proc/self/status').readAsLinesSync();
      for (final line in lines) {
        if (line.startsWith('Uid:')) {
          final parts = line.split(RegExp(r'\s+'));
          // Uid: real effective saved fs -> kernel sk_uid matches effective/fs UID.
          if (parts.length >= 3) return int.tryParse(parts[2]);
        }
      }
    } on Object {
      return null;
    }
    return null;
  }

  static String? procTcpAddr(InternetAddress addr, int port) {
    final raw = addr.rawAddress;
    if (raw.length != 4 || port < 0 || port > 65535) return null;
    final val = ByteData.sublistView(raw).getUint32(0, Endian.host);
    final ipHex = val.toRadixString(16).toUpperCase().padLeft(8, '0');
    final portHex = port.toRadixString(16).toUpperCase().padLeft(4, '0');
    return '$ipHex:$portHex';
  }

  static String? _procTcp6V4MappedAddr(InternetAddress addr, int port) {
    final raw = addr.rawAddress;
    if (raw.length != 4 || port < 0 || port > 65535) return null;
    final val = ByteData.sublistView(raw).getUint32(0, Endian.host);
    final mappedWord = ByteData.sublistView(Uint8List.fromList([0, 0, 0xff, 0xff])).getUint32(0, Endian.host);
    final ipHex = '0000000000000000${mappedWord.toRadixString(16).toUpperCase().padLeft(8, '0')}${val.toRadixString(16).toUpperCase().padLeft(8, '0')}';
    final portHex = port.toRadixString(16).toUpperCase().padLeft(4, '0');
    return '$ipHex:$portHex';
  }

  static int? _scanProcTcp(String path, String wantLocal, String wantRemote) {
    try {
      final lines = File(path).readAsLinesSync();
      for (var i = 1; i < lines.length; i++) {
        final parts = lines[i].trim().split(RegExp(r'\s+'));
        if (parts.length < 8) continue;
        if (parts[1] == wantLocal && parts[2] == wantRemote && parts[3] != '06') {
          return int.tryParse(parts[7]);
        }
      }
    } on Object {
      return null;
    }
    return null;
  }

  static int? linuxPeerUid({
    required InternetAddress remoteAddress,
    required int remotePort,
    required int localPort,
    String procNetTcpPath = '/proc/net/tcp',
  }) {
    if (remoteAddress.address != '127.0.0.1') return null;
    final wantLocal = procTcpAddr(remoteAddress, remotePort);
    final wantRemote = procTcpAddr(InternetAddress.loopbackIPv4, localPort);
    if (wantLocal == null || wantRemote == null) return null;
    final uid = _scanProcTcp(procNetTcpPath, wantLocal, wantRemote);
    if (uid != null || procNetTcpPath != '/proc/net/tcp') return uid;
    final wantLocal6 = _procTcp6V4MappedAddr(remoteAddress, remotePort);
    final wantRemote6 = _procTcp6V4MappedAddr(InternetAddress.loopbackIPv4, localPort);
    if (wantLocal6 != null && wantRemote6 != null) {
      return _scanProcTcp('/proc/net/tcp6', wantLocal6, wantRemote6);
    }
    return null;
  }

  bool _isPeerAllowed(HttpRequest req) {
    if (!Platform.isLinux) return true;
    final localUid = _localUid;
    final info = req.connectionInfo;
    if (localUid == null || info == null) return false;
    final peerUid = linuxPeerUid(
      remoteAddress: info.remoteAddress,
      remotePort: info.remotePort,
      localPort: info.localPort,
      procNetTcpPath: _procNetTcpPath,
    );
    return peerUid != null && peerUid == localUid;
  }

  Future<void> _onRequest(HttpRequest req) async {
    final res = req.response;
    try {
      if (_closed) {
        res.statusCode = HttpStatus.serviceUnavailable;
        await res.close();
        return;
      }
      if (!_isPeerAllowed(req)) {
        res.statusCode = HttpStatus.forbidden;
        await res.close();
        return;
      }
      if (req.method != 'GET') {
        res.statusCode = HttpStatus.methodNotAllowed;
        res.headers.set(HttpHeaders.allowHeader, 'GET');
        await res.close();
        return;
      }
      final parts = req.uri.path.split('/');
      // ['', token, id, name]
      if (parts.length != 4 || parts[0].isNotEmpty || !tokensEqual(parts[1], _token)) {
        res.statusCode = HttpStatus.notFound;
        await res.close();
        return;
      }
      final resource = _resources.containsKey(parts[2]) ? _touch(parts[2]) : null;
      if (resource == null) {
        res.statusCode = HttpStatus.notFound;
        await res.close();
        return;
      }
      if (_active >= maxConnections) {
        res.statusCode = HttpStatus.serviceUnavailable;
        await res.close();
        return;
      }
      _active++;
      try {
        await _serve(req, resource);
      } finally {
        _active--;
      }
    } on Object {
      try {
        res.statusCode = HttpStatus.badGateway;
      } on Object {
        // headers already sent
      }
      try {
        await res.close();
      } on Object {
        // client went away
      }
    }
  }

  Future<void> _serve(HttpRequest req, _Resource resource) async {
    final res = req.response;
    final range = cleanRangeHeader(req.headers.value(HttpHeaders.rangeHeader));
    final icy = req.headers.value('icy-metadata')?.trim() == '1';
    try {
      switch (resource.kind) {
        case _ResKind.root:
          await _serveRoot(res, resource, range, icy);
        case _ResKind.hlsPlaylist:
          // must be HLS again (rewritten); anything else is refused, never passed through
          final up = await _client.get(resource.url);
          await _serveFetched(res, up, allowHls: true, allowPlaylist: false, range: null, requireHls: true);
        case _ResKind.raw:
          // segments, keys, init sections: only playlists are refused here (mpv's format
          // whitelist keeps every other manifest type from being opened)
          final up = await _client.get(resource.url, range: range, icy: icy);
          await _serveFetched(res, up, allowHls: false, allowPlaylist: false, range: range, strict: false);
      }
    } on RelayRefusal catch (e) {
      _refuse(e);
      await _fail(res);
    }
  }

  Future<void> _fail(HttpResponse res, [int code = HttpStatus.badGateway]) async {
    try {
      res.statusCode = code;
      res.contentLength = 0;
    } on Object {
      // already streaming
    }
    try {
      await res.close();
    } on Object {
      // client went away
    }
  }

  Future<void> _serveRoot(HttpResponse res, _Resource root, String? range, bool icy) async {
    final known = root.mediaUrl;
    if (known != null) {
      final up = await _client.get(known, range: range, icy: icy);
      try {
        await _serveFetched(res, up, allowHls: true, allowPlaylist: false, range: range);
      } on RelayRefusal {
        root.mediaUrl = null;
        rethrow;
      }
      return;
    }
    // first request: the station URL may be media, HLS or a .pls/.m3u playlist
    final firstRange = range;
    final up = await _client.get(root.url, range: firstRange, icy: icy);
    final served = await _serveFetched(res, up, allowHls: true, allowPlaylist: true, range: firstRange);
    if (served is _PlaylistEntries) {
      await _servePlaylistEntries(res, root, served, range: firstRange, icy: icy, depth: 1);
    } else if (served == _Served.media || served == _Served.hls) {
      root.mediaUrl = root.url;
    }
  }

  Future<void> _servePlaylistEntries(
    HttpResponse res,
    _Resource root,
    _PlaylistEntries entries, {
    required String? range,
    required bool icy,
    required int depth,
  }) async {
    var blocked = false;
    for (final entry in entries.urls.take(maxPlaylistEntriesTried)) {
      if (_closed) return;
      UpstreamResponse up;
      try {
        up = await _client.get(entry, range: range, icy: icy);
      } on RelayRefusal catch (e) {
        if (e.message == relayMsgBlocked || e.message == relayMsgRedirects) blocked = true;
        continue;
      } on Object {
        continue;
      }
      if (up.statusCode < 200 || up.statusCode > 299) {
        up.close();
        continue;
      }
      Object served;
      try {
        served = await _serveFetched(res, up, allowHls: true, allowPlaylist: depth < 2, range: range);
      } on RelayRefusal catch (e) {
        if (e.message == relayMsgBlocked) blocked = true;
        continue;
      } on Object {
        up.close();
        continue;
      }
      if (served is _PlaylistEntries) {
        await _servePlaylistEntries(res, root, served, range: range, icy: icy, depth: depth + 1);
        return;
      }
      root.mediaUrl = entry;
      return;
    }
    throw RelayRefusal(relayMsgPlaylist, blocked ? 'entries blocked' : 'no entry answered');
  }

  /// Serves an upstream answer to mpv: media is streamed (allowlisted headers), HLS is rewritten;
  /// a `.pls`/`.m3u` playlist is returned as [_PlaylistEntries] (when [allowPlaylist]) without
  /// answering mpv yet. Other manifests are refused.
  Future<Object> _serveFetched(
    HttpResponse res,
    UpstreamResponse up, {
    required bool allowHls,
    required bool allowPlaylist,
    required String? range,
    bool strict = true,
    bool requireHls = false,
  }) async {
    final code = up.statusCode;
    if (code == HttpStatus.requestedRangeNotSatisfiable) {
      up.close();
      res.statusCode = code;
      final cr = forwardableHeaders(up.headers)['content-range'];
      if (cr != null) res.headers.set('content-range', cr);
      res.contentLength = 0;
      await res.close();
      return _Served.status;
    }
    if (code < 200 || code > 299) {
      up.close();
      await _fail(res);
      return _Served.status;
    }
    final _Peeked peeked;
    try {
      peeked = await _peek(up.body, peekTimeout);
    } on Object {
      up.close();
      rethrow;
    }
    var kind = classifyBody(peeked.head, up.headers['content-type'] ?? '', up.url.path);
    if (!strict && kind == RelayContentKind.refused && id3TagEnds(peeked.head).length <= maxLeadingId3Tags) {
      kind = RelayContentKind.media;
    }
    if (requireHls && kind != RelayContentKind.m3u) {
      up.close();
      throw const RelayRefusal(relayMsgManifest, 'not HLS where a playlist was expected');
    }
    switch (kind) {
      case RelayContentKind.refused:
        up.close();
        throw const RelayRefusal(relayMsgManifest);
      case RelayContentKind.pls:
      case RelayContentKind.m3u:
        final Uint8List all;
        try {
          all = await _readBounded(peeked.head, peeked.rest, maxManifestBytes, const Duration(seconds: 15));
        } finally {
          up.close();
        }
        final text = utf8.decode(all, allowMalformed: true);
        if (requireHls && !isHlsText(text)) {
          throw const RelayRefusal(relayMsgManifest, 'not HLS where a playlist was expected');
        }
        if (kind == RelayContentKind.m3u && isHlsText(text)) {
          if (!allowHls) throw const RelayRefusal(relayMsgManifest, 'HLS where media was expected');
          final rewritten = rewriteHlsPlaylist(
            text,
            up.url,
            (target, k) {
              final r = _register(target, k == HlsUriKind.playlist ? _ResKind.hlsPlaylist : _ResKind.raw);
              return _urlFor(r).toString();
            },
            relayPrefix: 'http://127.0.0.1:$port/$_token/',
          );
          final bytes = utf8.encode(rewritten);
          res.statusCode = HttpStatus.ok;
          res.headers.set(HttpHeaders.contentTypeHeader, 'application/vnd.apple.mpegurl');
          res.contentLength = bytes.length;
          res.add(bytes);
          await res.close();
          return _Served.hls;
        }
        if (!allowPlaylist) throw const RelayRefusal(relayMsgManifest, 'playlist where media was expected');
        var urls = playlistEntries(text, up.url, pls: kind == RelayContentKind.pls);
        if (urls.isEmpty) urls = playlistEntries(text, up.url, pls: kind != RelayContentKind.pls);
        if (urls.isEmpty) throw const RelayRefusal(relayMsgPlaylist, 'no entries');
        return _PlaylistEntries(urls);
      case RelayContentKind.media:
        try {
          final headers = forwardableHeaders(up.headers);
          res.statusCode = code == HttpStatus.partialContent ? HttpStatus.partialContent : HttpStatus.ok;
          res.bufferOutput = false;
          for (final e in headers.entries) {
            if (e.key == 'content-length') continue;
            res.headers.set(e.key, e.value);
          }
          final len = headers['content-length'];
          if (len != null && up.headers['transfer-encoding'] == null) {
            res.contentLength = int.parse(len);
          }
          try {
            // an upstream error or stall ends the body; a short body with a known length makes
            // close() fail, which drops mpv's connection
            await res.addStream(_concat(peeked.head, peeked.rest).handleError((Object _) {}));
          } on Object {
            // mpv went away
          }
        } finally {
          up.close();
        }
        try {
          await res.close();
        } on Object {
          // connection already dropped
        }
        return _Served.media;
    }
  }

  /// Stops serving and closes every upstream connection.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _client.close();
    try {
      await _server.close(force: true);
    } on Object {
      // already closed
    }
  }
}

enum _Served { media, hls, status }

class _PlaylistEntries {
  _PlaylistEntries(this.urls);
  final List<Uri> urls;
}

Stream<List<int>> _concat(Uint8List head, Stream<List<int>> rest) async* {
  if (head.isNotEmpty) yield head;
  yield* rest;
}
