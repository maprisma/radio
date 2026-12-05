import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';
import 'package:maprisma_ui/settings.dart';

import 'radio_model.dart';
import 'schedule_format.dart';

/// The "Schedule" side page: every scheduled start grouped Today / Tomorrow / Later /
/// Off & past, with Add, Pause all, enable switches, Edit and Delete (Undo).
class SchedulePage extends StatelessWidget {
  const SchedulePage({
    super.key,
    required this.model,
    required this.onBack,
    required this.onAdd,
    required this.onEdit,
    required this.onDelete,
  });

  final RadioModel model;
  final VoidCallback onBack;
  final VoidCallback onAdd;
  final void Function(ScheduleEntry entry) onEdit;
  final void Function(ScheduleEntry entry) onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final zone = model.scheduleZone;
    final now = model.scheduleNow;
    final paused = model.schedulesPaused;
    final wall = localWall(now, zone);
    final today = DateTime.utc(wall.year, wall.month, wall.day);
    final tomorrow = today.add(const Duration(days: 1));

    final upcoming = [
      for (final e in model.scheduleEntries)
        if (e.enabled && e.nextFireEpoch > 0) e,
    ]..sort((a, b) => a.nextFireEpoch.compareTo(b.nextFireEpoch));
    final offAndPast = [
      for (final e in model.scheduleEntries)
        if (!e.enabled || e.nextFireEpoch <= 0) e,
    ]..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    final groups = <String, List<ScheduleEntry>>{
      tr('Today'): [],
      tr('Tomorrow'): [],
      tr('Later'): [],
    };
    for (final e in upcoming) {
      final w = localWall(e.nextFireEpoch, zone);
      final day = DateTime.utc(w.year, w.month, w.day);
      if (day == today || day.isBefore(today)) {
        groups[tr('Today')]!.add(e);
      } else if (day == tomorrow) {
        groups[tr('Tomorrow')]!.add(e);
      } else {
        groups[tr('Later')]!.add(e);
      }
    }

    Widget row(ScheduleEntry e) {
      final next = e.nextFireEpoch;
      final when = next > 0
          ? '${scheduleDateTime(context, next, zone)} · ${scheduleIn(next - now)}'
          : (e.rule.kind == ScheduleRepeat.once
                ? scheduleDateTime(context, e.rule.startAt, zone)
                : '${scheduleRepeatLabel(e.rule)} ${e.rule.localTime}');
      final badges = [
        if (e.rule.kind.repeats) '${scheduleRepeatLabel(e.rule)} ${e.rule.localTime}',
        ?scheduleStopLabel(e.durationMin),
        ?scheduleStatusLabel(e.lastStatus),
      ];
      final pastOnce = e.rule.kind == ScheduleRepeat.once && e.rule.startAt <= now;
      return SettingsItem(
        key: ValueKey('schedule-row-${e.id}'),
        leading: Tooltip(
          message: switch (e.source) {
            ScheduleSource.manual => tr('Scheduled by you'),
            ScheduleSource.programme => tr('From the programme guide'),
            ScheduleSource.ai => tr('Scheduled by Ask AI'),
          },
          child: Icon(
            scheduleSourceIcon(e.source),
            size: 20,
            color: e.enabled ? scheme.primary : scheme.onSurfaceVariant,
          ),
        ),
        title: e.label.isNotEmpty
            ? '${e.station.displayName} · ${e.label}'
            : e.station.displayName,
        description: [when, ...badges].join('  ·  '),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Tooltip(
              message: pastOnce ? tr('Edit to pick a new time') : (e.enabled ? tr('On') : tr('Off')),
              child: Switch(
                key: ValueKey('schedule-enabled-${e.id}'),
                value: e.enabled,
                onChanged: pastOnce && !e.enabled
                    ? null
                    : (on) => model.setScheduleEnabled(e.id, on),
              ),
            ),
            IconButton(
              key: ValueKey('schedule-edit-${e.id}'),
              tooltip: tr('Edit'),
              icon: const Icon(Icons.edit_rounded, size: 18),
              onPressed: () => onEdit(e),
            ),
            IconButton(
              key: ValueKey('schedule-delete-${e.id}'),
              tooltip: tr('Delete'),
              icon: Icon(Icons.delete_outline_rounded, size: 18, color: scheme.error),
              onPressed: () => onDelete(e),
            ),
          ],
        ),
      );
    }

    final sections = <Widget>[
      SettingsSection(
        children: [
          SettingsToggle(
            title: tr('Pause all'),
            description: tr('No scheduled start plays while paused.'),
            value: paused,
            onChanged: (v) => model.setSchedulesPaused(v),
          ),
        ],
      ),
      for (final g in groups.entries)
        if (g.value.isNotEmpty)
          SettingsSection(title: g.key, children: [for (final e in g.value) row(e)]),
      if (offAndPast.isNotEmpty)
        SettingsSection(title: tr('Off & past'), children: [for (final e in offAndPast) row(e)]),
      if (model.scheduleEntries.isEmpty)
        SettingsSection(
          children: [
            SettingsItem(
              leading: Icon(Icons.alarm_add_rounded, color: scheme.onSurfaceVariant),
              title: tr('No scheduled starts yet'),
              description: tr(
                'Use "Schedule start…" in a station menu or the Add start button.',
              ),
            ),
          ],
        ),
      Text(
        tr('Starts also work while the app is closed. A sleeping PC is not woken.'),
        style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
      ),
      // the systemd timer could not be armed: closed-app starts will not happen (retried)
      if (model.scheduleTimerFailed)
        Text(
          tr(
            'The system timer for scheduled starts could not be set up: starts happen only while Maprisma Radio is running. It is tried again every minute.',
          ),
          key: const ValueKey('schedule-timer-failed'),
          style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
        ),
    ];

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 16, 4),
          child: Row(
            children: [
              TextButton.icon(
                key: const ValueKey('schedule-back'),
                onPressed: onBack,
                icon: const Icon(Icons.arrow_back_rounded, size: 18),
                label: Text(tr('Back to globe')),
              ),
            ],
          ),
        ),
        Expanded(
          child: SettingsPage(
            title: tr('Schedule'),
            actions: [
              FilledButton.tonalIcon(
                key: const ValueKey('schedule-add'),
                onPressed: onAdd,
                icon: const Icon(Icons.alarm_add_rounded, size: 18),
                label: Text(tr('Add start…')),
              ),
            ],
            children: sections,
          ),
        ),
      ],
    );
  }
}
