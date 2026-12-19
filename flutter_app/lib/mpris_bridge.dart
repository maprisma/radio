import 'dart:async';

import 'package:flutter/services.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

/// Bridges Dart playback state & commands with the native Linux GDBus MPRIS2 server.
class MprisBridge {
  MprisBridge({
    required this.onPlay,
    required this.onPause,
    required this.onPlayPause,
    required this.onStop,
    required this.onNext,
    required this.onPrevious,
    required this.onVolume,
    required this.onQuit,
  }) {
    _channel.setMethodCallHandler(_handleCall);
  }

  static const _channel = MethodChannel('com.maprisma.radio/mpris');

  final VoidCallback onPlay;
  final VoidCallback onPause;
  final VoidCallback onPlayPause;
  final VoidCallback onStop;
  final VoidCallback onNext;
  final VoidCallback onPrevious;
  final void Function(double volume) onVolume;
  final VoidCallback onQuit;

  Future<void> _handleCall(MethodCall call) async {
    switch (call.method) {
      case 'play':
        onPlay();
      case 'pause':
        onPause();
      case 'playPause':
        onPlayPause();
      case 'stop':
        onStop();
      case 'next':
        onNext();
      case 'previous':
        onPrevious();
      case 'volume':
        if (call.arguments is num) {
          onVolume((call.arguments as num).toDouble());
        }
      case 'quit':
        onQuit();
    }
  }

  void update(
    PlaybackSnapshot snap, {
    bool canGoNext = true,
    bool canGoPrevious = true,
  }) {
    final status = switch (snap.status) {
      PlaybackStatus.playing ||
      PlaybackStatus.connecting ||
      PlaybackStatus.buffering =>
        'Playing',
      PlaybackStatus.paused => 'Paused',
      PlaybackStatus.stopped || PlaybackStatus.error => 'Stopped',
    };
    final st = snap.station;
    final contrib = snap.contribution;
    String trackId = '/org/mpris/MediaPlayer2/TrackList/NoTrack';
    String title = '';
    String artist = '';
    String album = '';
    if (snap.isOnDemand && contrib != null) {
      final safe = contrib.id.replaceAll(RegExp(r'[^A-Za-z0-9]'), '_');
      trackId =
          '/com/maprisma/radio/episode/${safe.isEmpty ? 'episode' : safe.substring(0, safe.length > 64 ? 64 : safe.length)}';
      title = contrib.title;
      artist = contrib.broadcaster;
      album = contrib.showTitle;
    } else if (st != null) {
      final safe = st.uuid.replaceAll(RegExp(r'[^A-Za-z0-9]'), '_');
      trackId =
          '/com/maprisma/radio/station/${safe.isEmpty ? 'station' : safe.substring(0, safe.length > 64 ? 64 : safe.length)}';
      if (snap.streamTitle.isNotEmpty) {
        title = snap.streamTitle;
        artist = st.displayName;
        album = st.locationLabel;
      } else {
        title = st.displayName;
        artist = st.locationLabel;
      }
    }
    final vol = snap.muted ? 0.0 : (snap.volume / 100.0).clamp(0.0, 1.0);
    unawaited(
      _channel
          .invokeMethod<void>('update', {
            'status': status,
            'trackId': trackId,
            'title': title,
            'artist': artist,
            'album': album,
            'volume': vol,
            'canGoNext': canGoNext,
            'canGoPrevious': canGoPrevious,
          })
          .catchError((Object _) {
            // Safe no-op in headless widget tests without native runner.
          }),
    );
  }

  void dispose() {
    _channel.setMethodCallHandler(null);
  }
}
