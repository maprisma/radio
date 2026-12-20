import 'dart:typed_data';

import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:test/test.dart';

void main() {
  test('ffmpegArguments locks down protocols, formats, redirects, and proxy', () {
    final args = ffmpegArguments(
      relayUrl: 'http://127.0.0.1:9999/r/1/tok/stream.mp3',
      proxyUrl: 'http://127.0.0.1:9999',
      startAtSec: 30.0,
    );
    expect(args, containsAllInOrder(['-protocol_whitelist', 'http,tcp,crypto']));
    expect(args, containsAllInOrder(['-max_redirects', '0']));
    expect(args, containsAllInOrder(['-http_proxy', 'http://127.0.0.1:9999']));
    expect(args, containsAllInOrder(['-ss', '30.0']));
    expect(args.last, 'pipe:1');

    final fmtIdx = args.indexOf('-format_whitelist');
    expect(fmtIdx, greaterThanOrEqualTo(0));
    expect(args[fmtIdx + 1], isNot(contains('dash')));

    final noSeek = ffmpegArguments(
      relayUrl: 'http://127.0.0.1:9999/r/1/tok/stream.mp3',
      proxyUrl: 'http://127.0.0.1:9999',
      startAtSec: 0.5,
    );
    expect(noSeek, isNot(contains('-ss')));
  });

  test('scaleS16le handles mute, 0%, 50%, and 100%', () {
    final raw = Uint8List(8);
    final bd = ByteData.sublistView(raw);
    bd.setInt16(0, 10000, Endian.little);
    bd.setInt16(2, -10000, Endian.little);
    bd.setInt16(4, 4000, Endian.little);
    bd.setInt16(6, -4000, Endian.little);

    expect(MpvRadioPlayer.scaleS16le(raw, 100, false), same(raw));
    expect(MpvRadioPlayer.scaleS16le(raw, 0, false), everyElement(0));
    expect(MpvRadioPlayer.scaleS16le(raw, 80, true), everyElement(0));

    final half = MpvRadioPlayer.scaleS16le(raw, 50, false);
    final outBd = ByteData.sublistView(half);
    expect(outBd.getInt16(0, Endian.little), inInclusiveRange(1, 9999));
    expect(outBd.getInt16(2, Endian.little), inInclusiveRange(-9999, -1));
  });

  test('audioSinkCommand returns a valid sink on Linux when pw-play or aplay exists', () {
    final cmd = MpvRadioPlayer.audioSinkCommand();
    if (cmd != null) {
      expect(cmd.first, anyOf(endsWith('pw-play'), endsWith('aplay'), endsWith('ffplay'), endsWith('ffplay.exe')));
    }
  });
}
