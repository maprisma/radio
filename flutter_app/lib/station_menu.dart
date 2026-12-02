import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

/// What the station menu can do; built once in the home screen and shared by Favorites,
/// Recent and the station drawer (list and search results).
class StationMenuActions {
  const StationMenuActions({
    required this.isFavorite,
    required this.onPlay,
    required this.onProgramme,
    required this.onSchedule,
    required this.onShowOnMap,
    required this.onToggleFavorite,
    this.onOpenWebsite,
    this.onCopyStreamUrl,
    this.onRename,
    this.onSetGroup,
  });

  final bool Function(String uuid) isFavorite;
  final void Function(RadioStation station) onPlay;
  final void Function(RadioStation station) onProgramme;
  final void Function(RadioStation station) onSchedule;
  final void Function(RadioStation station) onShowOnMap;

  /// Adds, or removes with Undo.
  final void Function(RadioStation station) onToggleFavorite;
  final void Function(RadioStation station)? onOpenWebsite;
  final void Function(RadioStation station)? onCopyStreamUrl;
  final void Function(RadioStation station)? onRename;
  final void Function(RadioStation station)? onSetGroup;
}

bool _canFavorite(RadioStation st) => !st.uuid.startsWith('topic-');

PopupMenuItem<String> _item(
  String value,
  IconData icon,
  String label, {
  bool enabled = true,
  Color? color,
}) => PopupMenuItem<String>(
  value: value,
  enabled: enabled,
  child: Row(
    children: [
      Icon(icon, size: 17, color: color),
      const SizedBox(width: 8),
      Flexible(
        child: Text(
          label,
          overflow: TextOverflow.ellipsis,
          style: color == null ? null : TextStyle(color: color),
        ),
      ),
    ],
  ),
);

/// The unified station menu: Play, Programme…, Schedule start… — Show on map, Open
/// website, Copy stream URL, Add to favorites — and for favorites Rename…, Set group…,
/// Remove from favorites (destructive, last).
List<PopupMenuEntry<String>> stationMenuItems(
  BuildContext context,
  RadioStation st,
  StationMenuActions a,
) {
  final scheme = Theme.of(context).colorScheme;
  final favorite = _canFavorite(st) && a.isFavorite(st.uuid);
  return [
    _item('play', Icons.play_arrow_rounded, tr('Play')),
    _item('programme', Icons.view_agenda_outlined, tr('Programme…')),
    _item('schedule', Icons.alarm_add_rounded, tr('Schedule start…')),
    const PopupMenuDivider(),
    _item('fly', Icons.public_rounded, tr('Show on map'), enabled: st.hasValidGeo),
    if (a.onOpenWebsite != null && isSafeStreamUrl(st.homepage))
      _item('website', Icons.open_in_new_rounded, tr('Open website')),
    if (a.onCopyStreamUrl != null && isSafeStreamUrl(st.streamUrl))
      _item('copy_url', Icons.link_rounded, tr('Copy stream URL')),
    if (_canFavorite(st) && !favorite)
      _item('favorite', Icons.star_outline_rounded, tr('Add to favorites')),
    if (favorite) ...[
      const PopupMenuDivider(),
      if (a.onRename != null) _item('rename', Icons.edit_rounded, tr('Rename…')),
      if (a.onSetGroup != null) _item('group', Icons.folder_outlined, tr('Set group…')),
      _item(
        'favorite',
        Icons.delete_outline_rounded,
        tr('Remove from favorites'),
        color: scheme.error,
      ),
    ],
  ];
}

/// Runs the menu entry [action] for [st].
void runStationMenuAction(String action, RadioStation st, StationMenuActions a) {
  switch (action) {
    case 'play':
      a.onPlay(st);
    case 'programme':
      a.onProgramme(st);
    case 'schedule':
      a.onSchedule(st);
    case 'fly':
      if (st.hasValidGeo) a.onShowOnMap(st);
    case 'website':
      a.onOpenWebsite?.call(st);
    case 'copy_url':
      a.onCopyStreamUrl?.call(st);
    case 'favorite':
      if (_canFavorite(st)) a.onToggleFavorite(st);
    case 'rename':
      a.onRename?.call(st);
    case 'group':
      a.onSetGroup?.call(st);
  }
}

/// Opens the station menu at a right-click position.
Future<void> showStationContextMenu(
  BuildContext context,
  Offset globalPosition,
  RadioStation st,
  StationMenuActions a,
) async {
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
  if (overlay == null) return;
  final local = overlay.globalToLocal(globalPosition);
  final action = await showMenu<String>(
    context: context,
    position: RelativeRect.fromRect(
      Rect.fromLTWH(local.dx, local.dy, 1, 1),
      Offset.zero & overlay.size,
    ),
    items: stationMenuItems(context, st, a),
  );
  if (action != null) runStationMenuAction(action, st, a);
}

/// The always visible "…" button of a station row.
class StationMenuButton extends StatelessWidget {
  const StationMenuButton({
    super.key,
    required this.station,
    required this.actions,
    this.iconSize = 16,
  });

  final RadioStation station;
  final StationMenuActions actions;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopupMenuButton<String>(
      key: ValueKey('station-menu-${station.uuid}'),
      tooltip: tr('Station options'),
      icon: Icon(
        Icons.more_vert_rounded,
        size: iconSize,
        color: scheme.onSurfaceVariant,
      ),
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
      onSelected: (action) => runStationMenuAction(action, station, actions),
      itemBuilder: (ctx) => stationMenuItems(ctx, station, actions),
    );
  }
}
