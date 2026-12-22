import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'favorites_panel.dart';
import 'radio_model.dart';
import 'station_menu.dart';

/// Full-width Library workspace combining Favorites (with groups, search,
/// custom streams & import/export), Continue Listening (unfinished episodes),
/// Recent stations, and Song Log.
class LibraryView extends StatelessWidget {
  const LibraryView({
    super.key,
    required this.model,
    required this.onPlayAndFly,
    required this.onFlyOnly,
    required this.menu,
    this.onCopySong,
    this.onLookupSong,
    this.onExportSongs,
    this.onAddCustom,
    this.onImportPlaylist,
    this.onExportM3u,
    this.onExportJson,
    this.onSyncEarthRadioMap,
    this.onPlayContribution,
    this.onAskAiPlaylists,
    required this.onRemoved,
    this.searchFocusNode,
    this.searchTrigger = 0,
  });

  final RadioModel model;
  final void Function(RadioStation station) onPlayAndFly;
  final void Function(RadioStation station) onFlyOnly;
  final StationMenuActions menu;
  final void Function(String title)? onCopySong;
  final void Function(String provider, String title)? onLookupSong;
  final VoidCallback? onExportSongs;
  final VoidCallback? onAddCustom;
  final VoidCallback? onImportPlaylist;
  final VoidCallback? onExportM3u;
  final VoidCallback? onExportJson;
  final VoidCallback? onSyncEarthRadioMap;
  final void Function(AudioContribution contribution)? onPlayContribution;
  final VoidCallback? onAskAiPlaylists;
  final void Function(int index, RadioStation station) onRemoved;
  final FocusNode? searchFocusNode;
  final int searchTrigger;

  @override
  Widget build(BuildContext context) {
    return FavoritesPanel(
      key: const ValueKey('library-view'),
      model: model,
      width: null,
      showQueueTab: false,
      showContinueTab: true,
      searchFocusNode: searchFocusNode,
      searchTrigger: searchTrigger,
      onPlayAndFly: onPlayAndFly,
      onFlyOnly: onFlyOnly,
      menu: menu,
      onCopySong: onCopySong,
      onLookupSong: onLookupSong,
      onExportSongs: onExportSongs,
      onAddCustom: onAddCustom,
      onImportPlaylist: onImportPlaylist,
      onExportM3u: onExportM3u,
      onExportJson: onExportJson,
      onSyncEarthRadioMap: onSyncEarthRadioMap,
      onPlayContribution: onPlayContribution,
      onAskAiPlaylists: onAskAiPlaylists,
      onRemoved: onRemoved,
    );
  }
}
