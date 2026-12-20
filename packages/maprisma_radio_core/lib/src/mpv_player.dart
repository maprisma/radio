import 'dart:async';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;

import 'safe_net.dart';
import 'station.dart';
import 'stream_relay.dart';
import 'topic_search.dart';

/// IPC transport abstraction for mpv JSON IPC (UNIX domain socket on Linux/macOS,
/// Windows named pipe via `kernel32.dll` on Windows).
abstract class _MpvIpc {
  Stream<String> get lines;
  void writeLine(String line);
  Future<void> flush();
  void destroy();
}

final class _UnixSocketIpc implements _MpvIpc {
  _UnixSocketIpc(this._socket) {
    _socket.done.ignore();
    lines = _socket.cast<List<int>>().transform(const BoundedLineSplitter(maxMpvIpcLineBytes));
  }

  static Future<_UnixSocketIpc> connect(String path) async {
    final sock = await Socket.connect(
      InternetAddress(path, type: InternetAddressType.unix),
      0,
      timeout: const Duration(milliseconds: 500),
    );
    return _UnixSocketIpc(sock);
  }

  final Socket _socket;
  @override
  late final Stream<String> lines;

  @override
  void writeLine(String line) => _socket.write(line);

  @override
  Future<void> flush() => _socket.flush();

  @override
  void destroy() => _socket.destroy();
}

typedef _CreateFileWNative =
    ffi.IntPtr Function(
      ffi.Pointer<ffi.Uint16> lpFileName,
      ffi.Uint32 dwDesiredAccess,
      ffi.Uint32 dwShareMode,
      ffi.Pointer<ffi.Void> lpSecurityAttributes,
      ffi.Uint32 dwCreationDisposition,
      ffi.Uint32 dwFlagsAndAttributes,
      ffi.IntPtr hTemplateFile,
    );
typedef _CreateFileWDart =
    int Function(
      ffi.Pointer<ffi.Uint16> lpFileName,
      int dwDesiredAccess,
      int dwShareMode,
      ffi.Pointer<ffi.Void> lpSecurityAttributes,
      int dwCreationDisposition,
      int dwFlagsAndAttributes,
      int hTemplateFile,
    );
typedef _ReadWriteFileNative =
    ffi.Int32 Function(
      ffi.IntPtr hFile,
      ffi.Pointer<ffi.Uint8> lpBuffer,
      ffi.Uint32 nNumberOfBytesToReadOrWrite,
      ffi.Pointer<ffi.Uint32> lpNumberOfBytesReadOrWritten,
      ffi.Pointer<ffi.Void> lpOverlapped,
    );
typedef _ReadWriteFileDart =
    int Function(
      int hFile,
      ffi.Pointer<ffi.Uint8> lpBuffer,
      int nNumberOfBytesToReadOrWrite,
      ffi.Pointer<ffi.Uint32> lpNumberOfBytesReadOrWritten,
      ffi.Pointer<ffi.Void> lpOverlapped,
    );
typedef _CloseHandleNative = ffi.Int32 Function(ffi.IntPtr hObject);
typedef _CloseHandleDart = int Function(int hObject);

final class _WindowsPipeIpc implements _MpvIpc {
  _WindowsPipeIpc._(this._handle, this._receivePort, this._readerIsolate) {
    lines = _bytesController.stream.transform(const BoundedLineSplitter(maxMpvIpcLineBytes));
    _receivePort.listen((msg) {
      if (msg is Uint8List) {
        if (!_bytesController.isClosed) _bytesController.add(msg);
      } else if (msg == null) {
        _receivePort.close();
        unawaited(_bytesController.close());
      }
    });
  }

  static const _invalidHandle = -1;
  static const _genericRead = 0x80000000;
  static const _genericWrite = 0x40000000;
  static const _openExisting = 3;
  static const _fileFlagOverlapped = 0x40000000;
  static const _securitySqosPresent = 0x00100000;
  static const _errorIoPending = 997;
  static const _heapZeroMemory = 0x00000008;

  static final ffi.DynamicLibrary _k32 = ffi.DynamicLibrary.open('kernel32.dll');
  static final _createFileW = _k32.lookupFunction<_CreateFileWNative, _CreateFileWDart>('CreateFileW');
  static final _readFile = _k32.lookupFunction<_ReadWriteFileNative, _ReadWriteFileDart>('ReadFile');
  static final _writeFile = _k32.lookupFunction<_ReadWriteFileNative, _ReadWriteFileDart>('WriteFile');
  static final _closeHandle = _k32.lookupFunction<_CloseHandleNative, _CloseHandleDart>('CloseHandle');
  static final _getLastError = _k32.lookupFunction<ffi.Uint32 Function(), int Function()>('GetLastError');
  static final _createEventW = _k32.lookupFunction<
      ffi.IntPtr Function(ffi.Pointer<ffi.Void>, ffi.Int32, ffi.Int32, ffi.Pointer<ffi.Void>),
      int Function(ffi.Pointer<ffi.Void>, int, int, ffi.Pointer<ffi.Void>)>('CreateEventW');
  static final _getOverlappedResult = _k32.lookupFunction<
      ffi.Int32 Function(ffi.IntPtr, ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Uint32>, ffi.Int32),
      int Function(int, ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Uint32>, int)>('GetOverlappedResult');
  static final _cancelIoEx = _k32.lookupFunction<
      ffi.Int32 Function(ffi.IntPtr, ffi.Pointer<ffi.Void>),
      int Function(int, ffi.Pointer<ffi.Void>)>('CancelIoEx');
  static final _malloc = _k32.lookupFunction<
      ffi.Pointer<ffi.Void> Function(ffi.IntPtr, ffi.Uint32, ffi.Size),
      ffi.Pointer<ffi.Void> Function(int, int, int)>('HeapAlloc');
  static final _getProcessHeap = _k32.lookupFunction<ffi.IntPtr Function(), int Function()>('GetProcessHeap');
  static final _free = _k32.lookupFunction<
      ffi.Int32 Function(ffi.IntPtr, ffi.Uint32, ffi.Pointer<ffi.Void>),
      int Function(int, int, ffi.Pointer<ffi.Void>)>('HeapFree');

  static ffi.Pointer<ffi.Uint8> _alloc(int bytes) {
    final ptr = _malloc(_getProcessHeap(), _heapZeroMemory, bytes).cast<ffi.Uint8>();
    if (ptr == ffi.nullptr) throw StateError('HeapAlloc failed ($bytes bytes)');
    return ptr;
  }

  static void _dealloc(ffi.Pointer<ffi.Void> ptr) {
    if (ptr != ffi.nullptr) _free(_getProcessHeap(), 0, ptr);
  }

  static ffi.Pointer<ffi.Void> _makeOverlapped(int eventHandle) {
    final ov = _alloc(32); // 64-bit OVERLAPPED is 32 bytes; hEvent is at offset 24.
    ov.asTypedList(32).buffer.asByteData().setInt64(24, eventHandle, Endian.host);
    return ov.cast();
  }

  static Future<_WindowsPipeIpc?> connect(String pipePath) async {
    final units = pipePath.codeUnits;
    final ptr = _alloc((units.length + 1) * 2).cast<ffi.Uint16>();
    int handle;
    try {
      final slice = ptr.asTypedList(units.length + 1);
      slice.setAll(0, units);
      slice[units.length] = 0;
      handle = _createFileW(
        ptr,
        _genericRead | _genericWrite,
        0,
        ffi.nullptr,
        _openExisting,
        _fileFlagOverlapped | _securitySqosPresent,
        0,
      );
    } finally {
      _dealloc(ptr.cast());
    }
    if (handle == _invalidHandle || handle == 0) return null;

    final port = ReceivePort();
    try {
      final iso = await Isolate.spawn(_readLoop, (handle, port.sendPort));
      return _WindowsPipeIpc._(handle, port, iso);
    } catch (_) {
      port.close();
      _closeHandle(handle);
      rethrow;
    }
  }

  static void _readLoop((int, SendPort) args) {
    final (handle, send) = args;
    final buf = _alloc(4096);
    final bytesReadPtr = _alloc(4).cast<ffi.Uint32>();
    final event = _createEventW(ffi.nullptr, 1, 0, ffi.nullptr);
    final ov = _makeOverlapped(event);
    try {
      while (event != 0) {
        bytesReadPtr.value = 0;
        final ok = _readFile(handle, buf, 4096, bytesReadPtr, ov);
        if (ok == 0) {
          if (_getLastError() != _errorIoPending) break;
          if (_getOverlappedResult(handle, ov, bytesReadPtr, 1) == 0) break;
        }
        final count = bytesReadPtr.value;
        if (count == 0) break;
        send.send(Uint8List.fromList(buf.asTypedList(count)));
      }
    } finally {
      _dealloc(ov);
      if (event != 0) _closeHandle(event);
      _dealloc(buf.cast());
      _dealloc(bytesReadPtr.cast());
      send.send(null);
    }
  }

  final int _handle;
  final ReceivePort _receivePort;
  final Isolate _readerIsolate;
  final _bytesController = StreamController<List<int>>();
  bool _closed = false;

  @override
  late final Stream<String> lines;

  @override
  void writeLine(String line) {
    if (_closed) return;
    final encoded = utf8.encode(line);
    if (encoded.isEmpty) return;
    final buf = _alloc(encoded.length);
    final writtenPtr = _alloc(4).cast<ffi.Uint32>();
    final event = _createEventW(ffi.nullptr, 1, 0, ffi.nullptr);
    final ov = _makeOverlapped(event);
    try {
      if (event == 0) return;
      buf.asTypedList(encoded.length).setAll(0, encoded);
      var offset = 0;
      while (offset < encoded.length) {
        writtenPtr.value = 0;
        final ok = _writeFile(_handle, buf + offset, encoded.length - offset, writtenPtr, ov);
        if (ok == 0) {
          if (_getLastError() != _errorIoPending) break;
          if (_getOverlappedResult(_handle, ov, writtenPtr, 1) == 0) break;
        }
        final n = writtenPtr.value;
        if (n == 0) break;
        offset += n;
      }
    } finally {
      _dealloc(ov);
      if (event != 0) _closeHandle(event);
      _dealloc(buf.cast());
      _dealloc(writtenPtr.cast());
    }
  }

  @override
  Future<void> flush() async {}

  @override
  void destroy() {
    if (_closed) return;
    _closed = true;
    _cancelIoEx(_handle, ffi.nullptr);
    _closeHandle(_handle);
    _readerIsolate.kill(priority: Isolate.immediate);
    _receivePort.close();
    unawaited(_bytesController.close());
  }
}

/// Playback lifecycle status of the live internet radio stream.
enum PlaybackStatus { stopped, connecting, buffering, playing, paused, error }

/// Immutable snapshot of current radio playback state.
class PlaybackSnapshot {
  const PlaybackSnapshot({
    this.status = PlaybackStatus.stopped,
    this.station,
    this.streamTitle = '',
    this.volume = 80.0,
    this.muted = false,
    this.errorMessage,
    this.liveCodec,
    this.liveBitrate,
    this.isOnDemand = false,
    this.positionSec = 0.0,
    this.durationSec = 0.0,
    this.contribution,
  });

  final PlaybackStatus status;
  final RadioStation? station;
  final String streamTitle;
  final double volume;
  final bool muted;
  final String? errorMessage;
  final String? liveCodec;
  final int? liveBitrate;
  final bool isOnDemand;
  final double positionSec;
  final double durationSec;
  final AudioContribution? contribution;

  /// True while actively streaming (connecting, buffering, or playing audio).
  bool get isActive =>
      status == PlaybackStatus.connecting ||
      status == PlaybackStatus.buffering ||
      status == PlaybackStatus.playing;

  bool get isPaused => status == PlaybackStatus.paused;

  PlaybackSnapshot copyWith({
    PlaybackStatus? status,
    RadioStation? station,
    bool clearStation = false,
    String? streamTitle,
    double? volume,
    bool? muted,
    String? errorMessage,
    bool clearError = false,
    String? liveCodec,
    bool clearLiveCodec = false,
    int? liveBitrate,
    bool clearLiveBitrate = false,
    bool? isOnDemand,
    double? positionSec,
    double? durationSec,
    AudioContribution? contribution,
    bool clearContribution = false,
  }) => PlaybackSnapshot(
    status: status ?? this.status,
    station: clearStation ? null : (station ?? this.station),
    streamTitle: streamTitle ?? this.streamTitle,
    volume: volume ?? this.volume,
    muted: muted ?? this.muted,
    errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    liveCodec: clearLiveCodec ? null : (liveCodec ?? this.liveCodec),
    liveBitrate: clearLiveBitrate ? null : (liveBitrate ?? this.liveBitrate),
    isOnDemand: isOnDemand ?? this.isOnDemand,
    positionSec: positionSec ?? this.positionSec,
    durationSec: durationSec ?? this.durationSec,
    contribution: clearContribution ? null : (contribution ?? this.contribution),
  );
}

/// Abstract player contract so UI & tests can swap in a fake player cleanly.
abstract class RadioPlayer {
  PlaybackSnapshot get snapshot;
  Stream<PlaybackSnapshot> get states;
  Stream<AudioContribution> get onDemandEnded;

  /// Active loopback StreamRelay URL (`http://127.0.0.1:<port>/...`) when
  /// playing through [StreamRelay], or `null` when idle or in fake players.
  String? get activeRelayUrl => null;

  void setSelectedStation(RadioStation station);
  void updateStationLabel(String uuid, String? customName);
  Future<void> play(RadioStation station);
  Future<void> playContribution(
    AudioContribution contribution, {
    double startAtSec = 0.0,
  });
  Future<void> seek(double seconds);
  Future<void> seekRelative(double deltaSeconds);
  Future<void> pause();
  Future<void> resume();
  Future<void> stop();
  Future<void> setVolume(double volume);
  Future<void> setMuted(bool muted);
  Future<void> dispose();
}

/// Live internet radio player powered by system `mpv` over UNIX JSON IPC.
///
/// Never invokes a shell. mpv never gets a remote URL: every playback goes through a per-play
/// [StreamRelay] on 127.0.0.1, and mpv is started with [mpvArguments], which keep it on that relay
/// (no redirects, no youtube-dl, no playlists of its own, http only, a short list of formats).

/// Format demuxers mpv's libavformat may use: audio containers and HLS only, so no manifest type
/// that names other servers (DASH, concat, IMF …) can be opened.
const String mpvFormatWhitelist =
    'aac,ac3,eac3,mp3,ogg,flac,wav,matroska,mov,mpegts,hls,asf,aiff,caf,loas,mpeg,adts';

/// mpv's command line: no URL at all (the relay URL is sent over IPC with `loadfile`), only
/// options that keep mpv on the local relay.
List<String> mpvArguments({required String socketPath, required double volume, required bool muted}) => [
  '--idle=yes',
  '--no-video',
  '--no-config',
  '--no-terminal',
  '--ytdl=no',
  '--load-scripts=no',
  '--load-unsafe-playlists=no',
  '--demuxer=lavf',
  '--access-references=yes',
  '--ordered-chapters=no',
  '--cover-art-auto=no',
  '--sub-auto=no',
  '--audio-file-auto=no',
  '--autoload-files=no',
  '--curl-max-redirects=0',
  '--http-proxy=',
  '--stream-lavf-o=max_redirects=0,protocol_whitelist=[http,tcp],reconnect=1,reconnect_streamed=1,reconnect_delay_max=5,reconnect_on_network_error=1',
  '--demuxer-lavf-o=protocol_whitelist=[http,tcp,crypto],format_whitelist=[$mpvFormatWhitelist]',
  '--audio-display=no',
  '--force-window=no',
  '--cache=yes',
  '--demuxer-max-bytes=4MiB',
  '--demuxer-readahead-secs=5',
  '--user-agent=$relayUserAgent',
  '--volume=${volume.round()}',
  if (muted) '--mute=yes',
  '--input-ipc-server=$socketPath',
];

/// mpv's environment: the app's own without proxy variables (mpv only talks to 127.0.0.1).
Map<String, String> mpvEnvironment(Map<String, String> base) => {
  for (final e in base.entries)
    if (!e.key.toLowerCase().endsWith('_proxy')) e.key: e.value,
};

/// ffmpeg's command line for the stock-Linux fallback: no remote URL, same lavf lockdown as mpv,
/// outputting raw 48 kHz stereo s16le PCM to stdout.
List<String> ffmpegArguments({
  required String relayUrl,
  required String proxyUrl,
  double startAtSec = 0.0,
  bool realtime = false,
}) => [
  '-hide_banner',
  '-nostdin',
  '-loglevel',
  'info',
  '-vn',
  '-sn',
  '-dn',
  if (realtime) '-re',
  '-protocol_whitelist',
  'http,tcp,crypto',
  '-format_whitelist',
  mpvFormatWhitelist,
  '-max_redirects',
  '0',
  '-http_proxy',
  proxyUrl,
  '-user-agent',
  relayUserAgent,
  '-reconnect',
  '1',
  '-reconnect_streamed',
  '1',
  '-reconnect_delay_max',
  '5',
  '-reconnect_on_network_error',
  '1',
  if (startAtSec > 1.0) ...['-ss', startAtSec.toStringAsFixed(1)],
  '-i',
  relayUrl,
  '-f',
  's16le',
  '-ac',
  '2',
  '-ar',
  '48000',
  'pipe:1',
];

final RegExp _ffDurationRe = RegExp(r'Duration:\s*(\d+):(\d+):(\d+(?:\.\d+)?)');
final RegExp _ffAudioRe = RegExp(r'Audio:\s*([A-Za-z0-9_+-]+).*?(\d+)\s*kb/s');
final RegExp _ffStreamTitleRe = RegExp(r'^\s*StreamTitle\s*:\s*(.+)$');

/// Longest mpv IPC line accepted (stream metadata arrives through it); longer lines are dropped.
const int maxMpvIpcLineBytes = 256 * 1024;

/// Positions / durations beyond a week are not real episodes (and would overflow MPRIS int64 µs).
const double maxMediaSeconds = 7 * 86400.0;

/// A finite media time in [0, maxMediaSeconds], or null.
double? clampMediaSeconds(Object? value) {
  if (value is! num) return null;
  final d = value.toDouble();
  if (!d.isFinite) return null;
  return d.clamp(0.0, maxMediaSeconds).toDouble();
}

/// Stream metadata as shown and passed on (MPRIS, tooltips, clipboard): control characters
/// become spaces, runs of spaces collapse, at most 256 characters.
String cleanStreamTitle(String raw) => cleanLabelText(raw, maxLength: 256);

/// Splits UTF-8 bytes into lines, dropping every line longer than [maxBytes] (never buffers more).
class BoundedLineSplitter extends StreamTransformerBase<List<int>, String> {
  const BoundedLineSplitter(this.maxBytes);
  final int maxBytes;

  @override
  Stream<String> bind(Stream<List<int>> stream) async* {
    final buf = BytesBuilder(copy: false);
    var skipping = false;
    await for (final chunk in stream) {
      var start = 0;
      for (var i = 0; i < chunk.length; i++) {
        if (chunk[i] != 0x0a) continue;
        if (!skipping && buf.length + (i - start) <= maxBytes) {
          buf.add(chunk.sublist(start, i));
          yield utf8.decode(buf.takeBytes(), allowMalformed: true);
        }
        buf.clear();
        skipping = false;
        start = i + 1;
      }
      if (!skipping && start < chunk.length) {
        if (buf.length + (chunk.length - start) > maxBytes) {
          buf.clear();
          skipping = true;
        } else {
          buf.add(chunk.sublist(start));
        }
      }
    }
  }
}

class MpvRadioPlayer implements RadioPlayer {
  MpvRadioPlayer({
    required this.socketPath,
    this.mpvExecutable,
    this.ffmpegExecutable,
    double initialVolume = 80.0,
    Future<bool> Function(String url)? streamHostCheck,
    StreamRelayStarter? relayStarter,
  }) : _snapshot = PlaybackSnapshot(volume: initialVolume.clamp(0.0, 100.0)),
       _streamHostCheck = streamHostCheck ?? hostIsPublic,
       _relayStarter = relayStarter ?? ((url, onRefused) => StreamRelay.start(url, onRefused: onRefused)) {
    unawaited(cleanupOrphanSockets(File(socketPath).parent.path));
  }

  final String socketPath;
  final String? mpvExecutable;
  final String? ffmpegExecutable;

  /// Early check of the station host (a quick, clear error); the guard itself is the relay,
  /// which checks every connection, redirect, playlist entry and HLS URI.
  final Future<bool> Function(String url) _streamHostCheck;

  /// Starts the per-play relay; mpv only ever gets its URL.
  final StreamRelayStarter _relayStarter;
  StreamRelay? _relay;

  /// The relay of the current playback (tests).
  StreamRelay? get currentRelay => _relay;

  @override
  String? get activeRelayUrl => _relay?.playUrl.toString();

  final _controller = StreamController<PlaybackSnapshot>.broadcast();
  final _eofController = StreamController<AudioContribution>.broadcast();
  PlaybackSnapshot _snapshot;

  Process? _process;
  _MpvIpc? _socket;
  StreamSubscription<String>? _socketSub;
  Process? _ffProcess;
  Process? _sinkProcess;
  StreamSubscription<List<int>>? _ffOutSub;
  StreamSubscription<String>? _ffErrSub;
  int _ffGen = 0;
  Future<bool>? _starting;
  Timer? _reconnectTimer;
  Timer? _connectTimeoutTimer;
  int _reconnectAttempts = 0;
  int _requestId = 1;
  bool _disposed = false;
  bool _wantPlaying = false;
  bool _hasIcyMetadata = false;
  bool _onDemandFileLoaded = false;
  double _pendingSeekSec = 0.0;
  int _generation = 0;

  @override
  PlaybackSnapshot get snapshot => _snapshot;

  @override
  Stream<PlaybackSnapshot> get states => _controller.stream;

  @override
  Stream<AudioContribution> get onDemandEnded => _eofController.stream;

  void _emit(PlaybackSnapshot next) {
    if (_disposed) return;
    _snapshot = next;
    _controller.add(next);
  }

  /// Cleans up orphan mpv sockets/processes left behind after a SIGKILL crash.
  ///
  /// Only inside this account's own 0700 folder (never a link): a shared or foreign
  /// folder may hold another user's sockets, which are neither contacted nor deleted.
  static Future<void> cleanupOrphanSockets(String dirPath) async {
    if (!Platform.isLinux) return;
    try {
      if (FileSystemEntity.typeSync(dirPath, followLinks: false) ==
          FileSystemEntityType.notFound) {
        return;
      }
      requirePrivateFolder(dirPath);
      final dir = Directory(dirPath);
      final re = RegExp(r'^mpv-(\d+)\.sock$');
      for (final entity in dir.listSync(followLinks: false)) {
        final name = p.basename(entity.path);
        final match = re.firstMatch(name);
        if (match == null) continue;
        // only real sockets in our own folder, never links or other entries
        if (FileSystemEntity.typeSync(entity.path, followLinks: false) != FileSystemEntityType.unixDomainSock) {
          continue;
        }
        final ownerPid = int.tryParse(match.group(1)!) ?? 0;
        if (ownerPid <= 0 || ownerPid == pid) continue;
        if (Directory('/proc/$ownerPid').existsSync()) continue;
        // Owner app died without cleanup: politely ask any orphaned mpv on this socket to quit.
        try {
          final sock = await Socket.connect(
            InternetAddress(entity.path, type: InternetAddressType.unix),
            0,
            timeout: const Duration(milliseconds: 250),
          );
          sock.write(
            '${jsonEncode({
              'command': ['quit'],
            })}\n',
          );
          await sock.flush().timeout(const Duration(milliseconds: 200));
          sock.destroy();
        } on Object {
          // Stale socket with no listener.
        }
        try {
          File(entity.path).deleteSync();
        } on Object {
          // Ignore delete errors.
        }
      }
    } on Object {
      // Best-effort cleanup.
    }
  }

  @override
  void setSelectedStation(RadioStation station) {
    if (_disposed || _snapshot.station != null) return;
    _emit(_snapshot.copyWith(station: station));
  }

  @override
  void updateStationLabel(String uuid, String? customName) {
    if (_disposed) return;
    final st = _snapshot.station;
    if (st == null || st.uuid != uuid) return;
    final clean = cleanLabelText(customName ?? '');
    _emit(
      _snapshot.copyWith(
        station: st.copyWith(
          customName: clean.isEmpty ? null : clean,
          clearCustomName: clean.isEmpty,
        ),
      ),
    );
  }

  Future<bool> _ensureStarted() {
    if (_disposed) return Future.value(false);
    if (_process != null && _socket != null) return Future.value(true);
    return _starting ??= _startInternal().whenComplete(() => _starting = null);
  }

  Future<bool> _startInternal() async {
    if (_disposed) return false;
    final exe = mpvExecutable ?? whichCommand('mpv');
    if (exe == null || exe.isEmpty) {
      _emit(
        _snapshot.copyWith(
          status: PlaybackStatus.error,
          errorMessage: /*i18n*/ 'mpv is not installed',
        ),
      );
      return false;
    }

    await _teardownProcess();
    if (_disposed) return false;

    final isWinPipe = Platform.isWindows;
    final ipcPath = isWinPipe && !socketPath.startsWith(r'\\.\pipe\')
        ? r'\\.\pipe\maprisma-radio-' + p.basename(socketPath)
        : socketPath;

    if (!isWinPipe) {
      final sockFile = File(ipcPath);
      try {
        makePrivateFolder(sockFile.parent.path);
        // the IPC socket controls mpv: its folder must be this account's own 0700 folder
        requirePrivateFolder(sockFile.parent.path);
      } on Object {
        _emit(
          _snapshot.copyWith(
            status: PlaybackStatus.error,
            errorMessage: /*i18n*/ 'The runtime folder for mpv is not private',
          ),
        );
        return false;
      }
      if (FileSystemEntity.typeSync(ipcPath, followLinks: false) !=
          FileSystemEntityType.notFound) {
        try {
          sockFile.deleteSync();
        } on Object {
          // Ignore stale socket cleanup errors.
        }
      }
    }

    final Process proc;
    try {
      proc = await Process.start(
        exe,
        mpvArguments(socketPath: ipcPath, volume: _snapshot.volume, muted: _snapshot.muted),
        environment: mpvEnvironment(Platform.environment),
        includeParentEnvironment: false,
      );
    } on Object {
      _emit(
        _snapshot.copyWith(
          status: PlaybackStatus.error,
          errorMessage: /*i18n*/ 'Could not start mpv',
        ),
      );
      return false;
    }

    if (_disposed) {
      proc.kill(ProcessSignal.sigterm);
      return false;
    }

    _process = proc;
    unawaited(proc.stdout.drain<void>());
    unawaited(proc.stderr.drain<void>());
    unawaited(
      proc.exitCode.then((_) {
        if (!identical(_process, proc)) return;
        _process = null;
        _onDemandFileLoaded = false;
        final sock = _socket;
        _socket = null;
        sock?.destroy();
        if (!_disposed && _wantPlaying) {
          _scheduleReconnect();
        }
      }),
    );

    _MpvIpc? connected;
    final deadline = DateTime.now().add(const Duration(seconds: 4));
    while (DateTime.now().isBefore(deadline) &&
        !_disposed &&
        identical(_process, proc)) {
      try {
        connected = isWinPipe
            ? await _WindowsPipeIpc.connect(ipcPath)
            : await _UnixSocketIpc.connect(ipcPath);
        if (connected != null) break;
      } on Object {
        // Socket/pipe not created or listening yet.
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }

    if (connected == null || _disposed || !identical(_process, proc)) {
      connected?.destroy();
      await _teardownProcess();
      if (!_disposed) {
        _emit(
          _snapshot.copyWith(
            status: PlaybackStatus.error,
            errorMessage: /*i18n*/ 'Could not connect to mpv IPC socket',
          ),
        );
      }
      return false;
    }

    final sock = connected;
    _socket = sock;
    _socketSub = sock.lines.listen(
          _onIpcLine,
          onError: (_) {
            if (!identical(_socket, sock)) return;
            _socket = null;
            sock.destroy();
            if (_wantPlaying && !_disposed) _scheduleReconnect();
          },
          onDone: () {
            if (!identical(_socket, sock)) return;
            _socket = null;
            if (_wantPlaying && !_disposed) _scheduleReconnect();
          },
        );

    _sendCommand(['observe_property', 1, 'metadata']);
    _sendCommand(['observe_property', 2, 'media-title']);
    _sendCommand(['observe_property', 3, 'paused-for-cache']);
    _sendCommand(['observe_property', 4, 'core-idle']);
    _sendCommand(['observe_property', 5, 'audio-codec-name']);
    _sendCommand(['observe_property', 6, 'audio-bitrate']);
    _sendCommand(['observe_property', 7, 'time-pos']);
    _sendCommand(['observe_property', 8, 'duration']);
    return true;
  }

  void _sendCommand(List<Object?> command) {
    final sock = _socket;
    if (sock == null || _disposed) return;
    final payload = jsonEncode({
      'command': command,
      'request_id': _requestId++,
    });
    try {
      sock.writeLine('$payload\n');
    } on Object {
      // Handled by socket onDone/onError.
    }
  }

  void _onIpcLine(String line) {
    try {
      _handleIpcLine(line);
    } on Object {
      // One malformed line must never stop playback updates.
    }
  }

  void _handleIpcLine(String line) {
    if (_disposed || line.trim().isEmpty) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on Object {
      return;
    }
    if (decoded is! Map) return;
    final event = decoded['event'] as String?;
    if (event == null) return;

    switch (event) {
      case 'start-file':
        if (_wantPlaying) {
          _emit(
            _snapshot.copyWith(
              status: PlaybackStatus.connecting,
              clearError: true,
            ),
          );
        }
      case 'file-loaded':
        _connectTimeoutTimer?.cancel();
        _reconnectAttempts = 0;
        if (_wantPlaying) {
          if (_snapshot.isOnDemand) {
            _onDemandFileLoaded = true;
            if (_pendingSeekSec > 0.5) {
              final target = _pendingSeekSec;
              _pendingSeekSec = 0.0;
              _sendCommand(['seek', target, 'absolute']);
            }
          }
          _emit(
            _snapshot.copyWith(
              status: PlaybackStatus.playing,
              clearError: true,
            ),
          );
        }
      case 'end-file':
        _connectTimeoutTimer?.cancel();
        final reason = decoded['reason'] as String? ?? '';
        final wasLoaded = _onDemandFileLoaded;
        if (_snapshot.isOnDemand && reason != 'redirect') {
          _onDemandFileLoaded = false;
        }
        if (!_wantPlaying || reason == 'stop' || reason == 'redirect') return;
        if (reason == 'eof' && _snapshot.isOnDemand) {
          // Ignore stale EOF from a replaced/unloaded track.
          if (!wasLoaded) return;
          _wantPlaying = false;
          _reconnectAttempts = 0;
          _pendingSeekSec = 0.0;
          _generation++;
          _closeRelay();
          final ended = _snapshot.contribution;
          _emit(
            _snapshot.copyWith(
              status: PlaybackStatus.stopped,
              positionSec: _snapshot.durationSec > 0
                  ? _snapshot.durationSec
                  : _snapshot.positionSec,
              clearError: true,
            ),
          );
          if (ended != null && !_eofController.isClosed) {
            _eofController.add(ended);
          }
          return;
        }
        if (reason == 'error' || reason == 'eof') {
          _scheduleReconnect();
        }
      case 'property-change':
        _handlePropertyChange(
          decoded['name'] as String? ?? '',
          decoded['data'],
        );
    }
  }

  static bool _looksLikeStreamFilename(String value) {
    final lower = value.toLowerCase();
    return lower.contains('://') ||
        RegExp(r'\.(mp3|aac|aacp|ogg|opus|flac|m3u|m3u8|pls|stream)(\?.*)?$')
            .hasMatch(lower) ||
        lower == 'stream' ||
        lower == 'live';
  }

  void _handlePropertyChange(String name, Object? data) {
    if (!_wantPlaying) return;
    switch (name) {
      case 'metadata':
        if (_snapshot.isOnDemand) return;
        if (data is Map) {
          final title = cleanStreamTitle(_extractIcyTitle(data) ?? '');
          if (title.isNotEmpty) {
            _hasIcyMetadata = true;
            if (title != _snapshot.streamTitle) {
              _emit(_snapshot.copyWith(streamTitle: title));
            }
          } else if (_hasIcyMetadata && _snapshot.streamTitle.isNotEmpty) {
            _emit(_snapshot.copyWith(streamTitle: ''));
          }
        }
      case 'media-title':
        if (_snapshot.isOnDemand) return;
        if (data is String) {
          final cleaned = cleanStreamTitle(data);
          final stationUrl = _snapshot.station?.streamUrl ?? '';
          if (!_hasIcyMetadata &&
              cleaned.isNotEmpty &&
              cleaned != stationUrl &&
              !_looksLikeStreamFilename(cleaned) &&
              cleaned != _snapshot.streamTitle) {
            _emit(_snapshot.copyWith(streamTitle: cleaned));
          }
        }
      case 'paused-for-cache':
        if (data == true && _snapshot.status == PlaybackStatus.playing) {
          _emit(_snapshot.copyWith(status: PlaybackStatus.buffering));
        } else if (data == false &&
            _snapshot.status == PlaybackStatus.buffering) {
          _emit(_snapshot.copyWith(status: PlaybackStatus.playing));
        }
      case 'core-idle':
        if (data == false &&
            (_snapshot.status == PlaybackStatus.connecting ||
                _snapshot.status == PlaybackStatus.buffering)) {
          _connectTimeoutTimer?.cancel();
          _reconnectAttempts = 0;
          _emit(
            _snapshot.copyWith(
              status: PlaybackStatus.playing,
              clearError: true,
            ),
          );
        }
      case 'audio-codec-name':
        if (data is String && data.trim().isNotEmpty) {
          _emit(_snapshot.copyWith(liveCodec: data.trim().toUpperCase()));
        }
      case 'audio-bitrate':
        if (data is num && data.isFinite && data > 0) {
          _emit(_snapshot.copyWith(liveBitrate: (data.clamp(0, 1e8) / 1000).round()));
        }
      case 'time-pos':
        final pos = clampMediaSeconds(data);
        if (_snapshot.isOnDemand && pos != null) {
          if ((pos - _snapshot.positionSec).abs() >= 0.5) {
            _emit(_snapshot.copyWith(positionSec: pos));
          }
        }
      case 'duration':
        final dur = clampMediaSeconds(data);
        if (_snapshot.isOnDemand && dur != null && dur > 0) {
          if ((dur - _snapshot.durationSec).abs() >= 0.5) {
            _emit(_snapshot.copyWith(durationSec: dur));
          }
        }
    }
  }

  String? _extractIcyTitle(Map<dynamic, dynamic> meta) {
    String? pick(List<String> keys) {
      for (final k in keys) {
        final v = meta[k];
        if (v is String && v.trim().isNotEmpty) return v.trim();
      }
      return null;
    }

    final icy = pick(['icy-title', 'ICY-TITLE', 'StreamTitle']);
    if (icy != null) return icy;
    final artist = pick(['artist', 'ARTIST']);
    final title = pick(['title', 'TITLE']);
    if (artist != null && title != null) return '$artist – $title';
    return title;
  }

  /// Stops the current relay (stop, next station, error, quit).
  void _closeRelay() {
    final r = _relay;
    _relay = null;
    if (r != null) unawaited(r.close().catchError((Object _) {}));
  }

  void _stopAudio() {
    _sendCommand(['stop']);
    unawaited(_teardownFfmpeg());
  }

  /// The relay refused the stream for good (private address, unsupported manifest …).
  void _onRelayRefused(int gen, String message) {
    if (_disposed || _generation != gen || !_wantPlaying) return;
    _wantPlaying = false;
    _generation++;
    _reconnectTimer?.cancel();
    _connectTimeoutTimer?.cancel();
    _reconnectAttempts = 0;
    _onDemandFileLoaded = false;
    _stopAudio();
    _closeRelay();
    _emit(_snapshot.copyWith(status: PlaybackStatus.error, errorMessage: message));
  }

  void _scheduleReconnect({String reason = 'Stream unavailable'}) {
    if (_disposed || !_wantPlaying || _snapshot.station == null) return;
    if (_reconnectTimer?.isActive == true) return;
    if (_reconnectAttempts >= 3) {
      _wantPlaying = false;
      _generation++;
      _connectTimeoutTimer?.cancel();
      _stopAudio();
      _closeRelay();
      _emit(
        _snapshot.copyWith(status: PlaybackStatus.error, errorMessage: reason),
      );
      return;
    }
    _reconnectAttempts += 1;
    final delay = Duration(seconds: 1 << _reconnectAttempts);
    final gen = _generation;
    final station = _snapshot.station!;
    if (_snapshot.isOnDemand && _snapshot.positionSec > 0.5) {
      _pendingSeekSec = _snapshot.positionSec;
    }
    _emit(
      _snapshot.copyWith(status: PlaybackStatus.buffering, clearError: true),
    );
    _reconnectTimer = Timer(delay, () {
      if (_disposed || !_wantPlaying || _generation != gen) return;
      unawaited(_loadStation(station, gen));
    });
  }

  @override
  Future<void> play(RadioStation station) async {
    if (_disposed) return;
    if (!isSafeStreamUrl(station.streamUrl)) {
      _reconnectTimer?.cancel();
      _connectTimeoutTimer?.cancel();
      _reconnectAttempts = 0;
      _wantPlaying = false;
      _hasIcyMetadata = false;
      _generation++;
      _stopAudio();
      _closeRelay();
      _emit(
        _snapshot.copyWith(
          status: PlaybackStatus.error,
          station: station,
          streamTitle: '',
          isOnDemand: false,
          positionSec: 0.0,
          durationSec: 0.0,
          clearContribution: true,
          clearLiveCodec: true,
          clearLiveBitrate: true,
          errorMessage: /*i18n*/ 'Blocked unsafe stream URL',
        ),
      );
      return;
    }

    _reconnectTimer?.cancel();
    _connectTimeoutTimer?.cancel();
    _reconnectAttempts = 0;
    _wantPlaying = true;
    _hasIcyMetadata = false;
    _onDemandFileLoaded = false;
    _pendingSeekSec = 0.0;
    final gen = ++_generation;

    _emit(
      _snapshot.copyWith(
        status: PlaybackStatus.connecting,
        station: station,
        streamTitle: '',
        isOnDemand: false,
        positionSec: 0.0,
        durationSec: 0.0,
        clearContribution: true,
        clearError: true,
        clearLiveCodec: true,
        clearLiveBitrate: true,
      ),
    );

    await _loadStation(station, gen);
  }

  @override
  Future<void> playContribution(
    AudioContribution contribution, {
    double startAtSec = 0.0,
  }) async {
    if (_disposed) return;
    final station = contribution.toStation();
    if (!isSafeStreamUrl(contribution.audioUrl)) {
      _reconnectTimer?.cancel();
      _connectTimeoutTimer?.cancel();
      _reconnectAttempts = 0;
      _wantPlaying = false;
      _hasIcyMetadata = false;
      _onDemandFileLoaded = false;
      _pendingSeekSec = 0.0;
      _generation++;
      _stopAudio();
      _closeRelay();
      _emit(
        _snapshot.copyWith(
          status: PlaybackStatus.error,
          station: station,
          streamTitle: cleanStreamTitle(contribution.title),
          isOnDemand: true,
          positionSec: 0.0,
          durationSec: clampMediaSeconds(contribution.durationSec) ?? 0.0,
          contribution: contribution,
          clearLiveCodec: true,
          clearLiveBitrate: true,
          errorMessage: /*i18n*/ 'Blocked unsafe stream URL',
        ),
      );
      return;
    }

    _reconnectTimer?.cancel();
    _connectTimeoutTimer?.cancel();
    _reconnectAttempts = 0;
    _wantPlaying = true;
    _hasIcyMetadata = false;
    _onDemandFileLoaded = false;
    final safeStart = clampMediaSeconds(startAtSec) ?? 0.0;
    _pendingSeekSec = safeStart;
    final gen = ++_generation;

    _emit(
      _snapshot.copyWith(
        status: PlaybackStatus.connecting,
        station: station,
        streamTitle: cleanStreamTitle(contribution.title),
        isOnDemand: true,
        positionSec: safeStart,
        durationSec: contribution.durationSec.toDouble(),
        contribution: contribution,
        clearError: true,
        clearLiveCodec: true,
        clearLiveBitrate: true,
      ),
    );

    await _loadStation(station, gen);
  }

  @override
  Future<void> seek(double seconds) async {
    if (_disposed || !_snapshot.isOnDemand) return;
    if (!seconds.isFinite) return;
    final maxDur = _snapshot.durationSec;
    final target = maxDur > 0
        ? seconds.clamp(0.0, math.max(0.0, maxDur - 0.05)).toDouble()
        : seconds.clamp(0.0, maxMediaSeconds).toDouble();
    if (_ffProcess != null ||
        (_socket == null && _usingFfmpegBackend() && _snapshot.contribution != null)) {
      if (_snapshot.isActive && _snapshot.contribution == null) return;
      _pendingSeekSec = target;
      _emit(_snapshot.copyWith(positionSec: target));
      if (_snapshot.isActive && _snapshot.contribution != null) {
        await playContribution(_snapshot.contribution!, startAtSec: target);
      }
      return;
    }
    if (_onDemandFileLoaded) {
      _sendCommand(['seek', target, 'absolute']);
    } else {
      _pendingSeekSec = target;
    }
    _emit(_snapshot.copyWith(positionSec: target));
  }

  @override
  Future<void> seekRelative(double deltaSeconds) async {
    if (_disposed || !_snapshot.isOnDemand) return;
    await seek(_snapshot.positionSec + deltaSeconds);
  }

  Future<void> _loadStation(RadioStation station, int gen) async {
    final public = await _streamHostCheck(station.streamUrl);
    if (_disposed || _generation != gen || !_wantPlaying) return;
    if (!public) {
      _wantPlaying = false;
      _stopAudio(); // never leave the previous station playing behind the error
      _closeRelay();
      _emit(
        _snapshot.copyWith(
          status: PlaybackStatus.error,
          errorMessage: relayMsgBlocked,
        ),
      );
      return;
    }
    // a fresh relay for this play; the previous one stops once mpv has the new URL
    final StreamRelay relay;
    try {
      relay = await _relayStarter(Uri.parse(station.streamUrl.trim()), (msg) => _onRelayRefused(gen, msg));
    } on Object catch (e) {
      if (_disposed || _generation != gen || !_wantPlaying) return;
      _wantPlaying = false;
      _stopAudio();
      _closeRelay();
      _emit(_snapshot.copyWith(
        status: PlaybackStatus.error,
        errorMessage: e is RelayRefusal ? e.message : relayMsgStart,
      ));
      return;
    }
    if (_disposed || _generation != gen || !_wantPlaying) {
      unawaited(relay.close().catchError((Object _) {}));
      return;
    }
    final previous = _relay;
    _relay = relay;
    void closePrevious() {
      if (previous != null && !identical(previous, relay)) {
        unawaited(previous.close().catchError((Object _) {}));
      }
    }

    if (_usingFfmpegBackend()) {
      await _loadStationFfmpeg(station, gen, relay, closePrevious);
      return;
    }

    final ready = await _ensureStarted();
    if (!ready || _disposed || _generation != gen || !_wantPlaying) {
      closePrevious();
      if (identical(_relay, relay)) _closeRelay();
      return;
    }

    _sendCommand(['set_property', 'volume', _snapshot.volume]);
    _sendCommand(['set_property', 'mute', _snapshot.muted]);
    _sendCommand(['set_property', 'pause', false]);
    _sendCommand(['loadfile', relay.playUrl.toString(), 'replace']);
    closePrevious();

    _connectTimeoutTimer?.cancel();
    _connectTimeoutTimer = Timer(const Duration(seconds: 16), () {
      if (_disposed || _generation != gen || !_wantPlaying) return;
      if (_snapshot.status == PlaybackStatus.connecting ||
          _snapshot.status == PlaybackStatus.buffering) {
        _sendCommand(['stop']);
        _scheduleReconnect(reason: 'Connection timed out');
      }
    });
  }

  /// Pauses live radio cleanly by stopping the stream (so [resume] rejoins the live edge),
  /// or pauses mpv in place for on-demand audio so playback position is preserved.
  @override
  Future<void> pause() async {
    if (_disposed || !_snapshot.isActive) return;
    _generation++;
    _wantPlaying = false;
    _reconnectTimer?.cancel();
    _connectTimeoutTimer?.cancel();
    _reconnectAttempts = 0;
    _hasIcyMetadata = false;
    if (_ffProcess != null) {
      _onDemandFileLoaded = false;
      await _teardownFfmpeg();
      _closeRelay();
    } else if (_snapshot.isOnDemand && _onDemandFileLoaded) {
      _sendCommand(['set_property', 'pause', true]);
    } else {
      _onDemandFileLoaded = false;
      _sendCommand(['stop']);
      _closeRelay();
    }
    _emit(_snapshot.copyWith(status: PlaybackStatus.paused, clearError: true));
  }

  @override
  Future<void> resume() async {
    if (_disposed) return;
    if (_snapshot.isOnDemand && _snapshot.contribution != null) {
      if (_snapshot.isPaused &&
          _onDemandFileLoaded &&
          _process != null &&
          _socket != null) {
        _wantPlaying = true;
        _sendCommand(['set_property', 'pause', false]);
        _emit(
          _snapshot.copyWith(status: PlaybackStatus.playing, clearError: true),
        );
        return;
      }
      await playContribution(
        _snapshot.contribution!,
        startAtSec: _snapshot.positionSec,
      );
      return;
    }
    final st = _snapshot.station;
    if (st == null) return;
    await play(st);
  }

  @override
  Future<void> stop() async {
    if (_disposed) return;
    _generation++;
    _wantPlaying = false;
    _onDemandFileLoaded = false;
    _pendingSeekSec = 0.0;
    _reconnectTimer?.cancel();
    _connectTimeoutTimer?.cancel();
    _reconnectAttempts = 0;
    _hasIcyMetadata = false;
    _sendCommand(['stop']);
    _sendCommand(['set_property', 'pause', false]);
    await _teardownFfmpeg();
    _closeRelay();
    _emit(
      _snapshot.copyWith(
        status: PlaybackStatus.stopped,
        streamTitle: _snapshot.isOnDemand
            ? cleanStreamTitle(_snapshot.contribution?.title ?? '')
            : '',
        positionSec: 0.0,
        clearError: true,
        clearLiveCodec: true,
        clearLiveBitrate: true,
      ),
    );
  }

  @override
  Future<void> setVolume(double volume) async {
    final clamped = volume.clamp(0.0, 100.0);
    _emit(_snapshot.copyWith(volume: clamped));
    _sendCommand(['set_property', 'volume', clamped]);
  }

  @override
  Future<void> setMuted(bool muted) async {
    _emit(_snapshot.copyWith(muted: muted));
    _sendCommand(['set_property', 'mute', muted]);
  }

  Future<void> _teardownProcess() async {
    await _teardownFfmpeg();
    final sub = _socketSub;
    _socketSub = null;
    try {
      // the line splitter only notices a cancel at its next line: never wait on a silent mpv
      await sub?.cancel().timeout(const Duration(milliseconds: 300));
    } on Object {
      // socket is destroyed below
    }

    final sock = _socket;
    _socket = null;
    if (sock != null) {
      try {
        sock.writeLine(
          '${jsonEncode({
            'command': ['quit'],
          })}\n',
        );
        await sock.flush().timeout(const Duration(milliseconds: 200));
      } on Object {
        // Ignore flush errors during shutdown.
      }
      sock.destroy();
    }

    final proc = _process;
    _process = null;
    if (proc != null) {
      proc.kill(ProcessSignal.sigterm);
      try {
        await proc.exitCode.timeout(const Duration(milliseconds: 600));
      } on Object {
        proc.kill(ProcessSignal.sigkill);
      }
    }

    if (!Platform.isWindows &&
        FileSystemEntity.typeSync(socketPath, followLinks: false) !=
            FileSystemEntityType.notFound) {
      try {
        File(socketPath).deleteSync();
      } on Object {
        // Ignore cleanup errors.
      }
    }
  }

  static List<String>? audioSinkCommand() {
    final pw = whichCommand('pw-play');
    if (pw != null && pw.isNotEmpty) {
      return [pw, '--raw', '--rate=48000', '--channels=2', '--format=s16', '-'];
    }
    final aplay = whichCommand('aplay');
    if (aplay != null && aplay.isNotEmpty) {
      return [aplay, '-q', '-f', 'S16_LE', '-r', '48000', '-c', '2', '-t', 'raw', '-'];
    }
    final ffplay = whichCommand('ffplay');
    if (ffplay != null && ffplay.isNotEmpty) {
      return [
        ffplay,
        '-hide_banner',
        '-loglevel',
        'quiet',
        '-nodisp',
        '-vn',
        '-autoexit',
        '-f',
        's16le',
        '-sample_rate',
        '48000',
        '-ch_layout',
        'stereo',
        '-i',
        '-',
      ];
    }
    return null;
  }

  static Uint8List scaleS16le(Uint8List chunk, double volume, bool muted) {
    if (muted || volume <= 0) {
      return Uint8List(chunk.length);
    }
    if (volume >= 100) {
      return chunk;
    }
    final evenLen = chunk.length & ~1;
    if (evenLen <= 0) return chunk;
    final out = Uint8List.fromList(chunk);
    final bd = ByteData.sublistView(out, 0, evenLen);
    final gain = math.pow(volume / 100.0, 1.5).toDouble();
    for (var i = 0; i < evenLen; i += 2) {
      final sample = bd.getInt16(i, Endian.little);
      final scaled = (sample * gain).round().clamp(-32768, 32767);
      bd.setInt16(i, scaled, Endian.little);
    }
    return out;
  }

  bool _usingFfmpegBackend() {
    if (mpvExecutable != null && mpvExecutable!.isNotEmpty) return false;
    if (whichCommand('mpv') != null) return false;
    final ff = ffmpegExecutable ?? whichCommand('ffmpeg');
    return ff != null && ff.isNotEmpty;
  }

  Future<void> _teardownFfmpeg() async {
    _ffGen++;
    final outSub = _ffOutSub;
    _ffOutSub = null;
    await outSub?.cancel();
    final errSub = _ffErrSub;
    _ffErrSub = null;
    await errSub?.cancel();

    final ffProc = _ffProcess;
    _ffProcess = null;
    final sinkProc = _sinkProcess;
    _sinkProcess = null;

    if (sinkProc != null) {
      try {
        await sinkProc.stdin.close().timeout(const Duration(milliseconds: 200));
      } on Object {
        // Ignore close errors.
      }
      sinkProc.kill(ProcessSignal.sigterm);
      try {
        await sinkProc.exitCode.timeout(const Duration(milliseconds: 400));
      } on Object {
        sinkProc.kill(ProcessSignal.sigkill);
      }
    }
    if (ffProc != null) {
      ffProc.kill(ProcessSignal.sigterm);
      try {
        await ffProc.exitCode.timeout(const Duration(milliseconds: 400));
      } on Object {
        ffProc.kill(ProcessSignal.sigkill);
      }
    }
  }

  Future<void> _loadStationFfmpeg(
    RadioStation station,
    int gen,
    StreamRelay relay,
    void Function() closePrevious,
  ) async {
    final ffExe = ffmpegExecutable ?? whichCommand('ffmpeg');
    final sinkCmd = audioSinkCommand();
    if (ffExe == null || ffExe.isEmpty || sinkCmd == null) {
      closePrevious();
      if (identical(_relay, relay)) _closeRelay();
      _wantPlaying = false;
      _emit(
        _snapshot.copyWith(
          status: PlaybackStatus.error,
          errorMessage: /*i18n*/ 'Audio player (mpv or ffmpeg) is not installed',
        ),
      );
      return;
    }

    await _teardownFfmpeg();
    if (_disposed || _generation != gen || !_wantPlaying) {
      closePrevious();
      if (identical(_relay, relay)) _closeRelay();
      return;
    }

    final ffGen = _ffGen;
    final startAtSec = (_snapshot.isOnDemand && _pendingSeekSec > 1.0) ? _pendingSeekSec : 0.0;
    final env = mpvEnvironment(Platform.environment);
    final ffArgs = ffmpegArguments(
      relayUrl: relay.playUrl.toString(),
      proxyUrl: 'http://127.0.0.1:${relay.playUrl.port}',
      startAtSec: startAtSec,
      realtime: _snapshot.isOnDemand,
    );

    final Process ffProc;
    Process? sinkProc;
    try {
      sinkProc = await Process.start(
        sinkCmd.first,
        sinkCmd.sublist(1),
        environment: env,
        includeParentEnvironment: false,
      );
      ffProc = await Process.start(
        ffExe,
        ffArgs,
        environment: env,
        includeParentEnvironment: false,
      );
    } on Object {
      sinkProc?.kill(ProcessSignal.sigterm);
      closePrevious();
      if (identical(_relay, relay)) _closeRelay();
      _wantPlaying = false;
      _emit(
        _snapshot.copyWith(
          status: PlaybackStatus.error,
          errorMessage: /*i18n*/ 'Could not start ffmpeg',
        ),
      );
      return;
    }

    final sink = sinkProc;
    if (_disposed || _generation != gen || !_wantPlaying || _ffGen != ffGen) {
      ffProc.kill(ProcessSignal.sigterm);
      sink.kill(ProcessSignal.sigterm);
      closePrevious();
      if (identical(_relay, relay)) _closeRelay();
      return;
    }

    _ffProcess = ffProc;
    _sinkProcess = sink;
    unawaited(sink.stdin.done.catchError((Object _) {}));
    unawaited(
      sink.exitCode.then((_) {
        if (!identical(_sinkProcess, sink)) return;
        _sinkProcess = null;
        if (!_disposed && _generation == gen && _ffGen == ffGen && _wantPlaying) {
          unawaited(_teardownFfmpeg());
          _scheduleReconnect();
        }
      }),
    );
    closePrevious();

    _connectTimeoutTimer?.cancel();
    _connectTimeoutTimer = Timer(const Duration(seconds: 16), () {
      if (_disposed || _generation != gen || _ffGen != ffGen || !_wantPlaying) return;
      if (_snapshot.status == PlaybackStatus.connecting ||
          _snapshot.status == PlaybackStatus.buffering) {
        unawaited(_teardownFfmpeg());
        _scheduleReconnect(reason: 'Connection timed out');
      }
    });

    _ffErrSub = ffProc.stderr
        .transform(const BoundedLineSplitter(maxMpvIpcLineBytes))
        .listen(
          (line) => _handleFfmpegStderrLine(line, gen, ffGen),
          onError: (Object _) {},
        );

    var wasLoaded = false;
    var bytesWritten = 0;
    var pending = <int>[];
    var lastPosEmitMs = 0;

    _ffOutSub = ffProc.stdout.listen(
      (chunk) async {
        if (_disposed || _generation != gen || _ffGen != ffGen || !_wantPlaying) {
          return;
        }
        final data = pending.isEmpty ? Uint8List.fromList(chunk) : Uint8List.fromList([...pending, ...chunk]);
        final rem = data.length % 4;
        final alignedLen = data.length - rem;
        pending = rem > 0 ? data.sublist(alignedLen) : <int>[];
        if (alignedLen <= 0) return;

        final frameBytes = Uint8List.sublistView(data, 0, alignedLen);
        if (!wasLoaded) {
          wasLoaded = true;
          _onDemandFileLoaded = _snapshot.isOnDemand;
          _reconnectAttempts = 0;
          _connectTimeoutTimer?.cancel();
          _emit(_snapshot.copyWith(status: PlaybackStatus.playing, clearError: true));
        }

        final scaled = scaleS16le(frameBytes, _snapshot.volume, _snapshot.muted);
        final sub = _ffOutSub;
        sub?.pause();
        try {
          sink.stdin.add(scaled);
          await sink.stdin.flush();
        } on Object {
          // Sink closed; exit/done handler will clean up.
          return;
        } finally {
          if (identical(_ffOutSub, sub)) {
            sub?.resume();
          }
        }
        if (_disposed || _generation != gen || _ffGen != ffGen || !_wantPlaying) {
          return;
        }
        bytesWritten += alignedLen;
        if (_snapshot.isOnDemand) {
          final pos = (startAtSec + bytesWritten / (48000.0 * 4.0)).clamp(0.0, maxMediaSeconds).toDouble();
          final nowMs = DateTime.now().millisecondsSinceEpoch;
          if (pos.toInt() != _snapshot.positionSec.toInt() || (nowMs - lastPosEmitMs) >= 500) {
            lastPosEmitMs = nowMs;
            _emit(_snapshot.copyWith(positionSec: pos));
          }
        }
      },
      onError: (Object _) {
        if (_disposed || _generation != gen || _ffGen != ffGen) return;
        unawaited(_teardownFfmpeg());
        if (_wantPlaying) {
          _scheduleReconnect();
        }
      },
      onDone: () async {
        try {
          await sink.stdin.close().timeout(const Duration(milliseconds: 200));
        } on Object {
          // Ignore close errors.
        }
        final rc = await ffProc.exitCode.catchError((_) => -1);
        if (identical(_ffProcess, ffProc)) _ffProcess = null;
        if (identical(_sinkProcess, sink)) _sinkProcess = null;
        if (_disposed || _generation != gen || _ffGen != ffGen) return;
        _onDemandFileLoaded = false;
        final atEnd = _snapshot.durationSec > 0 && _snapshot.positionSec >= _snapshot.durationSec - 1.0;
        if (rc == 0 && _snapshot.isOnDemand && _wantPlaying && (wasLoaded || atEnd || startAtSec > 0.0)) {
          final dur = _snapshot.durationSec;
          final pos = _snapshot.positionSec;
          final prematureDrop = wasLoaded && dur > 30.0 && pos > 0.0 && (dur - pos) > 15.0;
          if (prematureDrop) {
            _pendingSeekSec = pos;
            _scheduleReconnect();
          } else {
            _wantPlaying = false;
            _pendingSeekSec = 0.0;
            _reconnectTimer?.cancel();
            _connectTimeoutTimer?.cancel();
            _closeRelay();
            final contrib = _snapshot.contribution;
            _emit(
              _snapshot.copyWith(
                status: PlaybackStatus.stopped,
                positionSec: dur > 0 ? dur : pos,
                clearError: true,
              ),
            );
            if (contrib != null && !_eofController.isClosed) {
              _eofController.add(contrib);
            }
          }
        } else if (_wantPlaying && _relay != null) {
          if (_snapshot.isOnDemand && _snapshot.positionSec > 1.0) {
            _pendingSeekSec = _snapshot.positionSec;
          }
          _scheduleReconnect();
        }
      },
    );
  }

  void _handleFfmpegStderrLine(String line, int gen, int ffGen) {
    if (_disposed || _generation != gen || _ffGen != ffGen) return;
    final durM = _ffDurationRe.firstMatch(line);
    if (durM != null && _snapshot.isOnDemand) {
      final h = int.tryParse(durM.group(1) ?? '') ?? 0;
      final m = int.tryParse(durM.group(2) ?? '') ?? 0;
      final s = double.tryParse(durM.group(3) ?? '') ?? 0.0;
      final dur = clampMediaSeconds(h * 3600 + m * 60 + s);
      if (dur != null && dur > 0 && (dur - _snapshot.durationSec).abs() >= 0.5) {
        _emit(_snapshot.copyWith(durationSec: dur));
      }
    }
    final audM = _ffAudioRe.firstMatch(line);
    if (audM != null) {
      final codec = cleanLabelText(audM.group(1) ?? '', maxLength: 16).toUpperCase();
      final kbps = (int.tryParse(audM.group(2) ?? '') ?? 0).clamp(0, 100000);
      if (codec != _snapshot.liveCodec || kbps != _snapshot.liveBitrate) {
        _emit(_snapshot.copyWith(liveCodec: codec, liveBitrate: kbps));
      }
    }
    final stM = _ffStreamTitleRe.firstMatch(line);
    if (stM != null && !_snapshot.isOnDemand) {
      final title = cleanStreamTitle(stM.group(1) ?? '');
      if (title.isNotEmpty) {
        _hasIcyMetadata = true;
        if (title != _snapshot.streamTitle) {
          _emit(_snapshot.copyWith(streamTitle: title));
        }
      }
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _wantPlaying = false;
    _reconnectTimer?.cancel();
    _connectTimeoutTimer?.cancel();
    final relay = _relay;
    _relay = null;
    await _teardownProcess();
    try {
      await relay?.close();
    } on Object {
      // already closed
    }
    await _eofController.close();
    await _controller.close();
  }
}

/// Deterministic in-memory player for unit and widget tests.
class FakeRadioPlayer implements RadioPlayer {
  FakeRadioPlayer({double initialVolume = 80.0})
    : _snapshot = PlaybackSnapshot(volume: initialVolume);

  final _controller = StreamController<PlaybackSnapshot>.broadcast();
  final _eofController = StreamController<AudioContribution>.broadcast();
  PlaybackSnapshot _snapshot;
  final List<RadioStation> playedStations = [];
  final List<AudioContribution> playedContributions = [];
  final List<double> seekPositions = [];

  @override
  PlaybackSnapshot get snapshot => _snapshot;

  @override
  Stream<PlaybackSnapshot> get states => _controller.stream;

  @override
  Stream<AudioContribution> get onDemandEnded => _eofController.stream;

  @override
  String? get activeRelayUrl => null;

  void emitForTest(PlaybackSnapshot next) {
    _snapshot = next;
    if (!_controller.isClosed) _controller.add(next);
  }

  void emitOnDemandEofForTest() {
    final ended = _snapshot.contribution;
    if (!_snapshot.isOnDemand || ended == null) return;
    emitForTest(
      _snapshot.copyWith(
        status: PlaybackStatus.stopped,
        positionSec: _snapshot.durationSec > 0
            ? _snapshot.durationSec
            : _snapshot.positionSec,
        clearError: true,
      ),
    );
    if (!_eofController.isClosed) _eofController.add(ended);
  }

  @override
  void setSelectedStation(RadioStation station) {
    if (_snapshot.station != null) return;
    emitForTest(_snapshot.copyWith(station: station));
  }

  @override
  void updateStationLabel(String uuid, String? customName) {
    final st = _snapshot.station;
    if (st == null || st.uuid != uuid) return;
    final clean = cleanLabelText(customName ?? '');
    emitForTest(
      _snapshot.copyWith(
        station: st.copyWith(
          customName: clean.isEmpty ? null : clean,
          clearCustomName: clean.isEmpty,
        ),
      ),
    );
  }

  @override
  Future<void> play(RadioStation station) async {
    playedStations.add(station);
    emitForTest(
      _snapshot.copyWith(
        status: PlaybackStatus.playing,
        station: station,
        streamTitle: 'Live Broadcast · ${station.displayName}',
        isOnDemand: false,
        positionSec: 0.0,
        durationSec: 0.0,
        clearContribution: true,
        clearError: true,
      ),
    );
  }

  @override
  Future<void> playContribution(
    AudioContribution contribution, {
    double startAtSec = 0.0,
  }) async {
    playedContributions.add(contribution);
    emitForTest(
      _snapshot.copyWith(
        status: PlaybackStatus.playing,
        station: contribution.toStation(),
        streamTitle: cleanStreamTitle(contribution.title),
        isOnDemand: true,
        positionSec: startAtSec > 0 ? startAtSec : 0.0,
        durationSec: contribution.durationSec.toDouble(),
        contribution: contribution,
        clearError: true,
      ),
    );
  }

  @override
  Future<void> seek(double seconds) async {
    if (!_snapshot.isOnDemand) return;
    final maxDur = _snapshot.durationSec;
    final target = maxDur > 0
        ? seconds.clamp(0.0, maxDur)
        : (seconds < 0 ? 0.0 : seconds);
    seekPositions.add(target);
    emitForTest(_snapshot.copyWith(positionSec: target));
  }

  @override
  Future<void> seekRelative(double deltaSeconds) async {
    if (!_snapshot.isOnDemand) return;
    await seek(_snapshot.positionSec + deltaSeconds);
  }

  @override
  Future<void> pause() async {
    if (!_snapshot.isActive) return;
    emitForTest(
      _snapshot.copyWith(status: PlaybackStatus.paused, clearError: true),
    );
  }

  @override
  Future<void> resume() async {
    if (_snapshot.isOnDemand && _snapshot.contribution != null) {
      if (_snapshot.isPaused) {
        emitForTest(
          _snapshot.copyWith(status: PlaybackStatus.playing, clearError: true),
        );
      } else {
        await playContribution(_snapshot.contribution!);
      }
      return;
    }
    final st = _snapshot.station;
    if (st != null) await play(st);
  }

  @override
  Future<void> stop() async {
    emitForTest(
      _snapshot.copyWith(
        status: PlaybackStatus.stopped,
        streamTitle: _snapshot.isOnDemand
            ? cleanStreamTitle(_snapshot.contribution?.title ?? '')
            : '',
        positionSec: 0.0,
        clearError: true,
      ),
    );
  }

  @override
  Future<void> setVolume(double volume) async {
    emitForTest(_snapshot.copyWith(volume: volume.clamp(0.0, 100.0)));
  }

  @override
  Future<void> setMuted(bool muted) async {
    emitForTest(_snapshot.copyWith(muted: muted));
  }

  @override
  Future<void> dispose() async {
    await _eofController.close();
    await _controller.close();
  }
}
