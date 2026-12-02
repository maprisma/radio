import 'dart:async';
import 'dart:io';

/// Public-only connections for every web request (Radio Browser, Topic Search, map tiles).
///
/// [publicOnlyConnection] is installed as [HttpClient.connectionFactory]: the host is resolved
/// once, the request is refused when ANY answer is not a plainly public address (private,
/// loopback, link-local, CGNAT, NAT64/6to4/Teredo, multicast, reserved, documentation), and the
/// socket connects to the checked IP itself, so DNS rebinding cannot redirect the connection.
/// TLS still verifies the certificate for the real host name (SNI). Every redirect hop opens a
/// new connection through the same factory, so redirects are checked the same way.

/// Thrown when a host is local, non-public or cannot be resolved.
class BlockedHostException implements Exception {
  const BlockedHostException(this.message);
  final String message;
  @override
  String toString() => 'BlockedHostException: $message';
}

final RegExp _hostChars = RegExp(r'^[a-z0-9._:-]+$');
final RegExp _numericLabel = RegExp(r'^(0x[0-9a-f]*|[0-9]+)$');

/// The host name lower-cased without trailing dots / brackets; throws for local or odd names.
String bareHost(String host) {
  var h = host.trim().toLowerCase();
  if (h.startsWith('[') && h.endsWith(']')) h = h.substring(1, h.length - 1);
  while (h.endsWith('.')) {
    h = h.substring(0, h.length - 1);
  }
  if (h.isEmpty || h.length > 253 || !_hostChars.hasMatch(h)) {
    throw const BlockedHostException('invalid host name');
  }
  if (h == 'localhost' ||
      h.endsWith('.localhost') ||
      h.endsWith('.local') ||
      h.endsWith('.internal') ||
      h.endsWith('.home.arpa') ||
      h.endsWith('.lan')) {
    throw BlockedHostException('local host $h');
  }
  return h;
}

bool _inV4(List<int> b, List<int> net, int bits) {
  for (var i = 0; i < 4; i++) {
    final take = bits - i * 8;
    if (take <= 0) return true;
    final mask = take >= 8 ? 0xff : (0xff << (8 - take)) & 0xff;
    if ((b[i] & mask) != (net[i] & mask)) return false;
  }
  return true;
}

const List<(List<int>, int)> _blockedV4 = [
  ([0, 0, 0, 0], 8),
  ([10, 0, 0, 0], 8),
  ([100, 64, 0, 0], 10),
  ([127, 0, 0, 0], 8),
  ([169, 254, 0, 0], 16),
  ([172, 16, 0, 0], 12),
  ([192, 0, 0, 0], 24),
  ([192, 0, 2, 0], 24),
  ([192, 88, 99, 0], 24),
  ([192, 168, 0, 0], 16),
  ([198, 18, 0, 0], 15),
  ([198, 51, 100, 0], 24),
  ([203, 0, 113, 0], 24),
  ([224, 0, 0, 0], 4),
  ([240, 0, 0, 0], 4),
];

bool _blockedV4Bytes(List<int> b) {
  for (final (net, bits) in _blockedV4) {
    if (_inV4(b, net, bits)) return true;
  }
  return false;
}

/// True for every address that is not plainly public.
bool isBlockedAddress(InternetAddress a) {
  if (a.type == InternetAddressType.unix) return true;
  final b = a.rawAddress;
  if (a.type == InternetAddressType.IPv4) return _blockedV4Bytes(b);
  // IPv6
  bool allZeroTo(int n) {
    for (var i = 0; i < n; i++) {
      if (b[i] != 0) return false;
    }
    return true;
  }
  // ::ffff:a.b.c.d (mapped) and ::a.b.c.d (compatible): judge the IPv4 part
  if (allZeroTo(10) && b[10] == 0xff && b[11] == 0xff) return _blockedV4Bytes(b.sublist(12));
  if (allZeroTo(12)) return true; // ::, ::1 and IPv4-compatible forms
  final w0 = (b[0] << 8) | b[1];
  final w1 = (b[2] << 8) | b[3];
  if (w0 == 0x0064 && w1 == 0xff9b) return true; // NAT64 64:ff9b::/96 and 64:ff9b:1::/48
  if (w0 == 0x0100 && w1 == 0 && b[4] == 0 && b[5] == 0 && b[6] == 0 && b[7] == 0) return true; // 100::/64
  if (w0 == 0x2001 && w1 < 0x0200) return true; // 2001::/23 (Teredo, ORCHID …)
  if (w0 == 0x2001 && w1 == 0x0db8) return true; // documentation
  if (w0 == 0x2002) return true; // 6to4
  if (w0 == 0x3fff && (w1 & 0xf000) == 0) return true; // 3fff::/20 documentation
  if ((b[0] & 0xfe) == 0xfc) return true; // fc00::/7 ULA
  if (b[0] == 0xfe && (b[1] & 0xc0) == 0x80) return true; // fe80::/10 link-local
  if (b[0] == 0xfe && (b[1] & 0xc0) == 0xc0) return true; // fec0::/10 site-local
  if (b[0] == 0xff) return true; // multicast
  if ((b[0] & 0xe0) != 0x20) return true; // only 2000::/3 is global unicast
  return false;
}

/// Overridable for tests.
Future<List<InternetAddress>> Function(String host) resolveHost =
    (host) => InternetAddress.lookup(host);

/// Every checked address of [host] (at most 8); throws when any answer is not public.
Future<List<InternetAddress>> resolvePublic(String host, {Duration timeout = const Duration(seconds: 5)}) async {
  final h = bareHost(host);
  final literal = InternetAddress.tryParse(h);
  if (literal != null) {
    if (isBlockedAddress(literal)) throw BlockedHostException('non-public address $h');
    return [literal];
  }
  final labels = h.split('.');
  if (labels.every(_numericLabel.hasMatch)) {
    throw const BlockedHostException('non-standard numeric IPv4 literal');
  }
  final List<InternetAddress> found;
  try {
    found = await resolveHost(h).timeout(timeout);
  } on TimeoutException {
    throw BlockedHostException('DNS lookup timed out for $h');
  } on SocketException {
    throw BlockedHostException('could not resolve $h');
  }
  if (found.isEmpty) throw BlockedHostException('no addresses for $h');
  for (final a in found) {
    if (isBlockedAddress(a)) throw BlockedHostException('$h resolves to a non-public address');
  }
  return found.take(8).toList();
}

/// True when the http(s) URL's host is a public literal or resolves only to public addresses.
Future<bool> hostIsPublic(String url, {Duration timeout = const Duration(seconds: 4)}) async {
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return false;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return false;
  if (uri.hasPort && (uri.port <= 0 || uri.port > 65535)) return false;
  try {
    await resolvePublic(uri.host, timeout: timeout);
    return true;
  } on BlockedHostException {
    return false;
  }
}

/// Overridable for tests (fake upstream servers): opens the TCP connection to a checked address.
Future<Socket> Function(InternetAddress address, int port, Duration timeout) connectSocket =
    (address, port, timeout) => Socket.connect(address, port, timeout: timeout);

/// Port of an http(s) [uri] (explicit or the scheme default); throws for other schemes.
int publicPort(Uri uri) {
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') throw const BlockedHostException('only http(s)');
  final port = uri.hasPort ? uri.port : (scheme == 'https' ? 443 : 80);
  if (port <= 0 || port > 65535) throw const BlockedHostException('invalid port');
  return port;
}

/// A connection to [uri]'s host that only reaches a checked public address: the host is resolved
/// once ([resolvePublic]), the socket connects to that IP, and https verifies the certificate for
/// the real host name (SNI). [isCancelled] stops trying further addresses; [addresses] are the
/// already checked answers of [resolvePublic] for this host.
Future<Socket> openPublicSocket(
  Uri uri, {
  List<InternetAddress>? addresses,
  bool Function()? isCancelled,
  void Function(Socket raw)? onRawSocket,
  Duration connectTimeout = const Duration(seconds: 5),
}) async {
  final secure = uri.scheme.toLowerCase() == 'https';
  final port = publicPort(uri);
  final addrs = addresses ?? await resolvePublic(uri.host);
  final host = bareHost(uri.host);
  Socket? raw;
  Object? last;
  for (final a in addrs) {
    if (isCancelled?.call() ?? false) break;
    if (isBlockedAddress(a)) continue; // never connect to an unchecked address
    try {
      raw = await connectSocket(a, port, connectTimeout);
      break;
    } on Object catch (e) {
      last = e;
    }
  }
  final sock = raw;
  if (sock == null) throw last ?? const SocketException('connection failed');
  onRawSocket?.call(sock);
  if (isCancelled?.call() ?? false) {
    sock.destroy();
    throw const SocketException('cancelled');
  }
  if (!secure) return sock;
  return SecureSocket.secure(sock, host: host).timeout(const Duration(seconds: 10), onTimeout: () {
    sock.destroy();
    throw TimeoutException('TLS handshake timed out');
  });
}

/// [HttpClient.connectionFactory] that only connects to checked public addresses.
Future<ConnectionTask<Socket>> publicOnlyConnection(Uri uri, String? proxyHost, int? proxyPort) async {
  if (proxyHost != null) {
    throw const BlockedHostException('proxies are not used');
  }
  publicPort(uri);
  final addrs = await resolvePublic(uri.host); // refusals surface from the factory itself
  var cancelled = false;
  Socket? raw;
  final task = openPublicSocket(uri, addresses: addrs, isCancelled: () => cancelled, onRawSocket: (s) => raw = s);
  return ConnectionTask.fromSocket(task, () {
    cancelled = true;
    raw?.destroy();
  });
}

/// A new [HttpClient] that connects only to checked public addresses, never through a proxy.
HttpClient publicHttpClient({required String userAgent, Duration connectionTimeout = const Duration(seconds: 6)}) {
  return HttpClient()
    ..connectionTimeout = connectionTimeout
    ..userAgent = userAgent
    ..findProxy = ((_) => 'DIRECT')
    ..connectionFactory = publicOnlyConnection;
}
