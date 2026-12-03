/// Who listens on a loopback TCP port (Linux `/proc/net/tcp` and `tcp6`), so Ask AI
/// only talks to a local model server that belongs to this user or to a system
/// service, never to another user's program waiting on the same port.
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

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
