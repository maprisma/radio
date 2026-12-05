/// Who listens on a loopback TCP port (Linux `/proc/net/tcp` and `tcp6`), so Ask AI
/// only talks to a local model server that belongs to this user or to a system
/// service, never to another user's program waiting on the same port.
///
/// [checkLoopbackPeer] binds that check to the connection itself: after connecting and
/// before the first byte it looks up the socket that accepted this very connection.
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

/// Highest uid of a system service (systemd's `SYS_UID_MAX` default).
const int systemUidMax = 999;

final int Function()? _getuid = Platform.isLinux
    ? DynamicLibrary.open('libc.so.6')
        .lookupFunction<Uint32 Function(), int Function()>('getuid')
    : null;

/// The uids owning the sockets that listen on a loopback-reachable address on [port]
/// (`127.x`, `0.0.0.0`, `::1`, `::`, `::ffff:127.x`). `null` when neither table can be
/// read (the owner cannot be told).
List<int>? loopbackListeners(int port, {String procNet = '/proc/net'}) {
  final owners = <int>[];
  var readAny = false;
  for (final name in const ['tcp', 'tcp6']) {
    final String text;
    try {
      text = File('$procNet/$name').readAsStringSync();
    } on FileSystemException {
      continue;
    }
    readAny = true;
    for (final line in const LineSplitter().convert(text).skip(1)) {
      final f = line.trim().split(RegExp(r'\s+'));
      if (f.length < 8 || f[3] != '0A') continue; // 0A = LISTEN
      final at = f[1].lastIndexOf(':');
      if (at < 0 || int.tryParse(f[1].substring(at + 1), radix: 16) != port) {
        continue;
      }
      final address = f[1].substring(0, at).toUpperCase();
      if (address.length != (name == 'tcp' ? 8 : 32)) return null; // not procfs' fixed width
      final reachable = name == 'tcp'
          ? address == '00000000' || address.endsWith('7F')
          : address == '0' * 32 ||
                address == '${'0' * 24}01000000' ||
                (address.startsWith('${'0' * 16}FFFF0000') && address.endsWith('7F'));
      if (!reachable) continue;
      final uid = int.tryParse(f[7]);
      if (uid == null || uid < 0) return null;
      owners.add(uid);
    }
  }
  return readAny ? owners : null;
}

/// `true`: every socket listening on loopback [port] belongs to this user or a system
/// service (uid <= [systemUidMax]); `null`: nothing listens there; `false`: another
/// user's program, or the owner cannot be told.
bool? loopbackPortTrusted(int port, {String procNet = '/proc/net', int? uid}) {
  final found = loopbackListeners(port, procNet: procNet);
  if (found == null) return false;
  if (found.isEmpty) return null;
  final mine = uid ?? _getuid?.call();
  if (mine == null) return false;
  return found.every((owner) => owner == mine || owner <= systemUidMax);
}

// --- the listener that accepted one connection ---------------------------------------

/// States of the server side of one loopback connection in `/proc/net/tcp(6)` that carry
/// the owner of the listener that took it: `01` ESTABLISHED (the kernel copies the
/// listener's owner into the socket it accepts) and `03` SYN_RECV (printed with the
/// listener's owner). Other states (TIME_WAIT prints uid 0) never count.
const Set<String> _acceptedStates = {'01', '03'};

/// Polls for the kernel to list the accepted side (it is listed at once): 25 × 20 ms.
const int loopbackPeerTries = 25;

/// Raw bytes of an address of `/proc/net/tcp(6)` (hex, 32-bit words in host byte order);
/// an IPv4-mapped IPv6 address (a dual-stack listener) as its IPv4 bytes. Null when it is
/// not procfs' fixed width.
List<int>? _procAddressBytes(String hex) {
  if (hex.length != 8 && hex.length != 32) return null;
  final raw = <int>[];
  for (var i = 0; i < hex.length; i += 2) {
    final b = int.tryParse(hex.substring(i, i + 2), radix: 16);
    if (b == null) return null;
    raw.add(b);
  }
  final bytes = <int>[];
  for (var i = 0; i < raw.length; i += 4) {
    final word = raw.sublist(i, i + 4);
    bytes.addAll(Endian.host == Endian.little ? word.reversed : word);
  }
  if (bytes.length == 16 &&
      bytes.take(10).every((b) => b == 0) &&
      bytes[10] == 0xff &&
      bytes[11] == 0xff) {
    return bytes.sublist(12);
  }
  return bytes;
}

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// The owners (uids) of the sockets that accepted the loopback connection from
/// [peerAddress]:[peerPort] (our socket's own address and port) to `127.0.0.1:`[port]: the
/// server side of exactly that connection, so the owner of whichever listener took it,
/// not of a listener seen earlier. `[]`: not listed (yet); `null`: cannot be told
/// (`/proc/net/tcp` unreadable or not in procfs' format).
List<int>? acceptingOwners(
  int port,
  InternetAddress peerAddress,
  int peerPort, {
  String procNet = '/proc/net',
}) {
  var want = peerAddress.rawAddress.toList();
  if (want.length == 16 &&
      want.take(10).every((b) => b == 0) &&
      want[10] == 0xff &&
      want[11] == 0xff) {
    want = want.sublist(12);
  }
  final host = InternetAddress.loopbackIPv4.rawAddress;
  final owners = <int>[];
  for (final name in const ['tcp', 'tcp6']) {
    final String text;
    try {
      text = File('$procNet/$name').readAsStringSync();
    } on FileSystemException {
      if (name == 'tcp') return null; // tcp6 is missing without IPv6
      continue;
    }
    for (final line in const LineSplitter().convert(text).skip(1)) {
      final f = line.trim().split(RegExp(r'\s+'));
      if (f.length < 8 || !_acceptedStates.contains(f[3])) continue;
      final local = f[1].lastIndexOf(':');
      final remote = f[2].lastIndexOf(':');
      if (local < 0 || remote < 0) return null;
      if (int.tryParse(f[1].substring(local + 1), radix: 16) != port ||
          int.tryParse(f[2].substring(remote + 1), radix: 16) != peerPort) {
        continue;
      }
      final localIp = _procAddressBytes(f[1].substring(0, local));
      final remoteIp = _procAddressBytes(f[2].substring(0, remote));
      if (localIp == null || remoteIp == null) return null;
      if (!_sameBytes(localIp, host) || !_sameBytes(remoteIp, want)) continue;
      final uid = int.tryParse(f[7]);
      if (uid == null || uid < 0) return null;
      owners.add(uid);
    }
  }
  return owners;
}

/// Why [checkLoopbackPeer] refused a connection; nothing was sent on it.
final class LoopbackPeerRefused implements Exception {
  const LoopbackPeerRefused(this.message);
  final String message;
  @override
  String toString() => message;
}

/// A request with saved favorites to a model server whose accepting socket is not this
/// account's own.
const String loopbackNotOwnListenerError =
    'The program answering at this address does not run under your account: saved favorites are not sent to it.';

/// On a connected [socket] to `127.0.0.1:`[port], before any byte is sent: the socket
/// that accepted this very connection (its server side in `/proc/net/tcp(6)`,
/// [acceptingOwners]) belongs to this user or a system service (uid <= [systemUidMax]);
/// with [ownOnly] (private data) to this user only. Throws [LoopbackPeerRefused]
/// otherwise, also when it cannot be told. Binds the check to the listener that answers,
/// not to one that listened on the port before (a replacement listener is checked itself).
Future<void> checkLoopbackPeer(
  Socket socket,
  int port, {
  bool ownOnly = false,
  String procNet = '/proc/net',
  int? uid,
  int tries = loopbackPeerTries,
  Duration pause = const Duration(milliseconds: 20),
}) async {
  final cannotTell = LoopbackPeerRefused('Cannot tell who answers at 127.0.0.1:$port.');
  final InternetAddress ours;
  final int ourPort;
  try {
    if (socket.remotePort != port ||
        !_sameBytes(socket.remoteAddress.rawAddress, InternetAddress.loopbackIPv4.rawAddress)) {
      throw cannotTell;
    }
    ours = socket.address;
    ourPort = socket.port;
  } on SocketException {
    throw cannotTell;
  }
  List<int>? owners = const [];
  for (var i = 0; i < tries; i++) {
    owners = acceptingOwners(port, ours, ourPort, procNet: procNet);
    if (owners == null || owners.isNotEmpty) break;
    await Future<void>.delayed(pause);
  }
  if (owners == null || owners.isEmpty) throw cannotTell;
  final mine = uid ?? _getuid?.call();
  if (mine == null) throw cannotTell;
  if (ownOnly) {
    if (owners.any((owner) => owner != mine)) {
      throw const LoopbackPeerRefused(loopbackNotOwnListenerError);
    }
  } else if (!owners.every((owner) => owner == mine || owner <= systemUidMax)) {
    throw LoopbackPeerRefused('Port $port is not your model server.');
  }
}
