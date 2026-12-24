import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'programme_ask.dart';
import 'radio_model.dart';
import 'schedule_format.dart';
import 'theme.dart';

/// What the programme card can open in the app shell.
class ProgrammeAskActions {
  const ProgrammeAskActions({
    required this.openSchedule,
    required this.editSchedule,
    required this.newSchedule,
    required this.openProgramme,
    required this.play,
    required this.toast,
  });

  final VoidCallback openSchedule;
  final void Function(ScheduleEntry entry) editSchedule;

  /// A new start in the editor, optionally prefilled.
  final void Function({ScheduleEntry? prefill}) newSchedule;
  final void Function(RadioStation station) openProgramme;
  final void Function(RadioStation station) play;

  /// A short message, with Undo when [undo] is given.
  final void Function(String message, {VoidCallback? undo}) toast;
}

/// The "Programme & schedule" answer: search rows grouped by day, a proposed start /
/// change / deletion with every affected start and Confirm / Cancel (nothing is saved
/// before Confirm), the start that was created / changed / deleted after Confirm (Undo,
/// Edit, Open schedule), pick chips, or a hint.
class ProgrammeAnswerCard extends StatelessWidget {
  const ProgrammeAnswerCard({
    super.key,
    required this.model,
    required this.answer,
    required this.question,
    required this.actions,
    required this.onClear,
  });

  final RadioModel model;
  final ProgrammeAskResult answer;
  final String? question;
  final ProgrammeAskActions actions;
  final VoidCallback onClear;

  LocalZone get zone => model.scheduleZone;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radii = cornerSizes(context);
    final a = answer;
    return Container(
      key: const ValueKey('programme-answer'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(radii.control),
        border: Border.all(color: scheme.primary.withValues(alpha: 0.45)),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.view_agenda_outlined, size: 16, color: scheme.primary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    question ?? tr('Programme & schedule'),
                    style: theme.textTheme.labelLarge,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  key: const ValueKey('programme-answer-clear'),
                  tooltip: tr('Clear'),
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.close_rounded, size: 16),
                  onPressed: onClear,
                ),
              ],
            ),
            if (a.ruleParser)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  tr('The AI reply could not be used; the built-in parser understood the request.'),
                  key: const ValueKey('programme-rule-parser'),
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
            ..._body(context, a),
          ],
        ),
      ),
    );
  }

  List<Widget> _body(BuildContext context, ProgrammeAskResult a) {
    final theme = Theme.of(context);
    Widget text(String s, {Key? key}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Text(s, key: key, style: theme.textTheme.bodyMedium),
    );
    Widget buttons(List<Widget> children) => Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Wrap(spacing: 8, runSpacing: 6, children: children),
    );
    final openSchedule = TextButton(
      key: const ValueKey('programme-answer-open-schedule'),
      onPressed: actions.openSchedule,
      child: Text(tr('Open schedule')),
    );
    final newStart = OutlinedButton(
      key: const ValueKey('programme-answer-new-start'),
      onPressed: () => actions.newSchedule(),
      child: Text(tr('Schedule a start…')),
    );
    switch (a) {
      case ProgrammeSearchAnswer():
        return _search(context, a);
      case ProgrammeConfirmAnswer():
        return _proposal(context, a, text, buttons);
      case ProgrammeStaleAnswer():
        return [
          text(
            tr('This scheduled start was changed in the meantime. Nothing was saved; please ask again.'),
            key: const ValueKey('programme-answer-stale'),
          ),
          buttons([openSchedule]),
        ];
      case ProgrammeCancelledAnswer():
        return [
          text(tr('Cancelled. Nothing was saved.'), key: const ValueKey('programme-answer-cancelled')),
        ];
      case ProgrammeUndoStaleAnswer():
        return [
          text(
            tr('Cannot undo: this scheduled start was changed in the meantime.'),
            key: const ValueKey('programme-answer-undo-stale'),
          ),
          buttons([openSchedule]),
        ];
      case ProgrammeScheduledAnswer(:final entry):
        return [
          text(
            trf('Start scheduled: {0}', [_entryLine(context, entry)]),
            key: const ValueKey('programme-answer-scheduled'),
          ),
          ..._assumed(context, a.assumed),
          buttons([_undo(), _edit(entry), openSchedule]),
        ];
      case ProgrammeModifiedAnswer(:final after):
        return [
          text(
            trf('Start changed: {0}', [_entryLine(context, after)]),
            key: const ValueKey('programme-answer-modified'),
          ),
          ..._assumed(context, a.assumed),
          buttons([_undo(), _edit(after), openSchedule]),
        ];
      case ProgrammeDeletedAnswer(:final removed):
        return [
          text(
            removed.length == 1
                ? trf('Deleted start: {0}', [_entryLine(context, removed.single.$2)])
                : trf('Deleted starts: {0}', [removed.length]),
            key: const ValueKey('programme-answer-deleted'),
          ),
          buttons([_undo(), openSchedule]),
        ];
      case ProgrammeListAnswer(:final entries):
        return [
          if (entries.isEmpty)
            text(
              tr('No matching scheduled starts.'),
              key: const ValueKey('programme-answer-list-empty'),
            ),
          for (final e in entries)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(scheduleSourceIcon(e.source), size: 18),
              title: Text(
                e.label.isNotEmpty
                    ? '${e.station.displayName} · ${e.label}'
                    : e.station.displayName,
              ),
              subtitle: Text(
                [
                  if (e.nextFireEpoch > 0) scheduleDateTime(context, e.nextFireEpoch, zone),
                  scheduleRepeatLabel(e.rule),
                  ?scheduleStopLabel(e.durationMin),
                  if (!e.enabled) tr('Off'),
                ].join(' · '),
              ),
              onTap: () => actions.editSchedule(e),
            ),
          buttons([openSchedule]),
        ];
      case ProgrammeChooseStationAnswer(:final name, :final candidates):
        return [
          text(trf('Which station do you mean by "{0}"?', [name])),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final (i, k) in candidates.indexed)
                ActionChip(
                  key: ValueKey('programme-pick-station-$i'),
                  avatar: const Icon(Icons.radio_rounded, size: 16),
                  label: Text(_stationLabel(k)),
                  onPressed: model.aiBusy ? null : () => model.chooseProgrammeStation(k),
                ),
            ],
          ),
        ];
      case ProgrammeChooseScheduleAnswer(:final candidates, :final request):
        final delete = request.intent == ProgrammeIntentKind.deleteSchedule;
        return [
          text(
            delete
                ? tr('Several starts match. Which one should be deleted?')
                : tr('Several starts match. Which one should change?'),
          ),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final (i, e) in candidates.indexed)
                ActionChip(
                  key: ValueKey('programme-pick-schedule-$i'),
                  avatar: Icon(scheduleSourceIcon(e.source), size: 16),
                  label: Text(_entryLine(context, e)),
                  onPressed: model.aiBusy ? null : () => model.chooseProgrammeSchedule(e),
                ),
            ],
          ),
          if (delete)
            buttons([
              OutlinedButton(
                key: const ValueKey('programme-delete-all'),
                onPressed: model.deleteAllProgrammeCandidates,
                child: Text(trf('Delete all ({0})', [candidates.length])),
              ),
            ]),
        ];
      case ProgrammeNoScheduleAnswer():
        return [
          text(
            tr('No matching scheduled start found.'),
            key: const ValueKey('programme-answer-no-schedule'),
          ),
          buttons([openSchedule]),
        ];
      case ProgrammeNoStationAnswer(:final name, :final unplayable):
        return [
          text(
            name.isEmpty
                ? tr('Please name a station.')
                : unplayable
                ? trf(
                    '{0} is not in the station list yet. Find it on the map or in the directory, then schedule it.',
                    [name],
                  )
                : trf('No station called "{0}" was found.', [name]),
            key: const ValueKey('programme-answer-no-station'),
          ),
          buttons([newStart]),
        ];
      case ProgrammeInvalidAnswer(:final message, :final prefill, :final edit):
        return [
          text(message, key: const ValueKey('programme-answer-invalid')),
          buttons([
            if (edit != null)
              OutlinedButton(
                key: const ValueKey('programme-answer-edit'),
                onPressed: () => actions.editSchedule(edit),
                child: Text(tr('Edit start')),
              )
            else
              OutlinedButton(
                key: const ValueKey('programme-answer-new-start'),
                onPressed: () => actions.newSchedule(prefill: prefill),
                child: Text(tr('Schedule a start…')),
              ),
          ]),
        ];
      case ProgrammeUnclearAnswer():
        return [
          text(
            tr(
              'Ask about radio programmes or scheduled starts, for example "What is on Deutschlandfunk tonight?" or "Start WDR 5 tomorrow at 7".',
            ),
            key: const ValueKey('programme-answer-unclear'),
          ),
        ];
    }
  }

  /// A proposal: the action, every affected start, Confirm / Cancel. Only Confirm saves.
  List<Widget> _proposal(
    BuildContext context,
    ProgrammeConfirmAnswer a,
    Widget Function(String s, {Key? key}) text,
    Widget Function(List<Widget> children) buttons,
  ) {
    final title = switch (a.action) {
      ProgrammeConfirmAction.create => tr('Create this scheduled start?'),
      ProgrammeConfirmAction.modify => tr('Change this scheduled start?'),
      ProgrammeConfirmAction.delete => tr('Delete these scheduled starts?'),
    };
    final lines = switch (a.action) {
      ProgrammeConfirmAction.create => [_proposalLine(context, a.entry!)],
      ProgrammeConfirmAction.modify => [
        trf('Now: {0}', [_proposalLine(context, a.before!)]),
        trf('New: {0}', [_proposalLine(context, a.after!)]),
      ],
      ProgrammeConfirmAction.delete => [for (final e in a.entries) _proposalLine(context, e)],
    };
    final theme = Theme.of(context);
    final open = !a.applied && !model.aiBusy;
    return [
      text(title, key: const ValueKey('programme-answer-confirm-title')),
      for (final (i, line) in lines.indexed)
        Padding(
          key: ValueKey('programme-confirm-line-$i'),
          padding: const EdgeInsets.only(left: 8, bottom: 2),
          child: Text('• $line', style: theme.textTheme.bodyMedium),
        ),
      ..._assumed(context, a.assumed),
      Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Text(
          tr('Nothing is saved until you click Confirm.'),
          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ),
      buttons([
        FilledButton(
          key: const ValueKey('programme-answer-confirm'),
          onPressed: open ? model.confirmProgrammeAnswer : null,
          child: Text(tr('Confirm')),
        ),
        OutlinedButton(
          key: const ValueKey('programme-answer-cancel'),
          onPressed: open ? model.cancelProgrammeAnswer : null,
          child: Text(tr('Cancel')),
        ),
      ]),
    ];
  }

  /// One affected start: station, label, next start (or its time), repeat, stop, off.
  String _proposalLine(BuildContext context, ScheduleEntry e) => [
    e.station.displayName,
    if (e.label.isNotEmpty) e.label,
    if (e.nextFireEpoch > 0) scheduleDateTime(context, e.nextFireEpoch, zone) else e.rule.localTime,
    scheduleRepeatLabel(e.rule),
    ?scheduleStopLabel(e.durationMin),
    if (!e.enabled) tr('Off'),
  ].join(' · ');

  Widget _undo() => FilledButton.tonal(
    key: const ValueKey('programme-answer-undo'),
    onPressed: () {
      switch (model.undoProgrammeAnswer()) {
        case ProgrammeUndo.undone:
          actions.toast(tr('Undone'));
        case ProgrammeUndo.stale:
          break; // the card now says why nothing was undone
        case ProgrammeUndo.failed:
          final error = model.scheduleError;
          if (error != null) actions.toast(error);
      }
    },
    child: Text(tr('Undo')),
  );

  Widget _edit(ScheduleEntry entry) => OutlinedButton(
    key: const ValueKey('programme-answer-edit'),
    onPressed: () {
      final current = model.scheduleEntries.where((e) => e.id == entry.id).firstOrNull;
      if (current != null) actions.editSchedule(current);
    },
    child: Text(tr('Edit')),
  );

  String _entryLine(BuildContext context, ScheduleEntry e) => [
    e.station.displayName,
    if (e.nextFireEpoch > 0) scheduleDateTime(context, e.nextFireEpoch, zone),
    if (e.rule.kind != ScheduleRepeat.once) scheduleRepeatLabel(e.rule),
    ?scheduleStopLabel(e.durationMin),
  ].join(' · ');

  String _stationLabel(KnownStation k) {
    final c = k.registry?.country ?? k.station?.countryCode ?? '';
    return c.isEmpty ? k.name : '${k.name} ($c)';
  }

  List<Widget> _assumed(BuildContext context, Set<String> assumed) {
    if (assumed.isEmpty) return const [];
    final scheme = Theme.of(context).colorScheme;
    final names = <String>{
      for (final f in assumed.toList()..sort())
        switch (f) {
          'day_from' || 'day_to' => tr('day'),
          'time_from' || 'time_to' => tr('time'),
          'duration_min' => tr('duration'),
          'stations' => tr('station'),
          _ => f,
        },
    };
    return [
      Row(
        key: const ValueKey('programme-answer-assumed'),
        children: [
          Icon(Icons.help_outline_rounded, size: 15, color: scheme.tertiary),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              trf('Assumed: {0} — check it, or use Edit.', [names.join(', ')]),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.tertiary),
            ),
          ),
        ],
      ),
    ];
  }

  List<Widget> _search(BuildContext context, ProgrammeSearchAnswer a) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final res = a.result;
    final out = <Widget>[
      Text(
        trf('{0} programmes on {1} stations', [res.totalMatches, res.stationCount]),
        key: const ValueKey('programme-answer-summary'),
        style: theme.textTheme.bodyMedium,
      ),
      if (res.totalMatches > res.hits.length)
        Text(trf('Showing the first {0}.', [res.hits.length]), style: theme.textTheme.bodySmall),
      if (res.incomplete)
        Text(
          tr('Some guides could not be loaded.'),
          key: const ValueKey('programme-answer-incomplete'),
          style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
      ..._assumed(context, a.assumed),
    ];
    if (res.hits.isEmpty && a.podcastHits.isEmpty) {
      out.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Text(
            tr('No matching programmes found.'),
            key: const ValueKey('programme-answer-empty'),
          ),
        ),
      );
      return out;
    }
    if (res.hits.isEmpty) {
      out.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Text(
            tr('No matching radio programmes found.'),
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
      );
    }
    var row = 0;
    if (a.ranked.isNotEmpty) {
      out.add(_dayHeader(context, tr('Best matches')));
      for (final h in a.ranked) {
        out.add(_HitRow(card: this, hit: h, index: row++, showDay: true));
      }
    }
    DateTime? day;
    for (final h in res.hits) {
      final d = localDayOf(h.item.startUtc, zone);
      if (day == null || d != day) {
        day = d;
        out.add(_dayHeader(context, _dayTitle(d)));
      }
      out.add(_HitRow(card: this, hit: h, index: row++));
    }
    if (a.podcastHits.isNotEmpty) {
      out.add(_dayHeader(context, tr('Podcasts (where available)')));
      for (final p in a.podcastHits.take(15)) {
        final kindLabel = switch (p.kind) {
          PlannedPodcastKind.live => tr('Live now'),
          PlannedPodcastKind.pending => tr('Upcoming live'),
          PlannedPodcastKind.scheduled => tr('Scheduled'),
          PlannedPodcastKind.trailer => tr('Preview / trailer'),
        };
        final dt = p.scheduledDate?.toLocal();
        final when = dt == null
            ? ''
            : '${dt.year.toString().padLeft(4, '0')}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
        out.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  when.isNotEmpty
                      ? '[$kindLabel] ${p.showTitle} · $when'
                      : '[$kindLabel] ${p.showTitle}',
                  style: theme.textTheme.labelSmall?.copyWith(color: scheme.primary),
                ),
                Text(
                  p.title,
                  style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
                if (p.summary.isNotEmpty)
                  Text(
                    p.summary,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
              ],
            ),
          ),
        );
      }
    }
    final sources = {for (final h in res.hits) h.sourceLabel}.toList()..sort();
    out.add(
      Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Text(
          trf('Programme data: {0}', [sources.join(', ')]),
          key: const ValueKey('programme-answer-source'),
          style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
      ),
    );
    return out;
  }

  String _dayTitle(DateTime d) {
    final today = localDayOf(model.scheduleNow, zone);
    final diff = d.difference(today).inDays;
    final name = '${weekdayShortNames()[d.weekday - 1]} ${d.day}.${d.month}.';
    if (diff == 0) return '${tr('Today')} · $name';
    if (diff == 1) return '${tr('Tomorrow')} · $name';
    return name;
  }

  Widget _dayHeader(BuildContext context, String title) => Padding(
    padding: const EdgeInsets.only(top: 10, bottom: 2),
    child: Text(title, style: Theme.of(context).textTheme.titleSmall),
  );
}

class _HitRow extends StatelessWidget {
  const _HitRow({required this.card, required this.hit, required this.index, this.showDay = false});

  final ProgrammeAnswerCard card;
  final ProgrammeHit hit;
  final int index;
  final bool showDay;

  RadioModel get model => card.model;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final z = model.scheduleZone;
    final it = hit.item;
    final st = model.playableForKnown(hit.station);
    final scheduled = model.scheduleForProgramme(it.provider, it.id);
    final notListed = tr('Not in the station list');
    final when =
        '${showDay ? '${weekdayShortNames()[localWall(it.startUtc, z).weekday - 1]} ' : ''}'
        '${formatLocalHm(it.startUtc, z)}–${formatLocalHm(it.endUtc, z)}';
    final future = it.startUtc > model.scheduleNow;
    return Padding(
      key: ValueKey('programme-hit-$index'),
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: showDay ? 118 : 92,
            child: Text(
              when,
              style: theme.textTheme.bodySmall?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  it.title,
                  style: theme.textTheme.bodyMedium,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  [hit.station.name, ?it.subtitle].join(' · '),
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (hit.reason != null)
                  Text(
                    hit.reason!,
                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.primary),
                  ),
              ],
            ),
          ),
          IconButton(
            key: ValueKey('programme-hit-schedule-$index'),
            tooltip: st == null
                ? notListed
                : scheduled != null
                ? tr('Scheduled — click to remove')
                : tr('Schedule'),
            isSelected: scheduled != null,
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.alarm_add_rounded, size: 18),
            selectedIcon: Icon(Icons.alarm_on_rounded, size: 18, color: scheme.primary),
            onPressed: st == null || (!future && scheduled == null)
                ? null
                : () => _toggle(st, scheduled),
          ),
          IconButton(
            key: ValueKey('programme-hit-guide-$index'),
            tooltip: st == null ? notListed : tr('Programme…'),
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.view_agenda_outlined, size: 18),
            onPressed: st == null ? null : () => card.actions.openProgramme(st),
          ),
          IconButton(
            key: ValueKey('programme-hit-play-$index'),
            tooltip: st == null ? notListed : tr('Play now'),
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.play_arrow_rounded, size: 18),
            onPressed: st == null ? null : () => card.actions.play(st),
          ),
        ],
      ),
    );
  }

  void _toggle(RadioStation st, ScheduleEntry? scheduled) {
    if (scheduled != null) {
      final removed = model.removeSchedule(scheduled.id);
      if (removed == null) {
        card.actions.toast(model.scheduleError ?? tr('Could not save the schedule.'));
        return;
      }
      card.actions.toast(
        trf('Deleted start: {0}', [scheduled.station.displayName]),
        undo: () => model.restoreSchedule(removed.$1, removed.$2),
      );
      return;
    }
    final saved = model.scheduleProgramme(
      st,
      hit.item,
      stopAtEnd: model.programmeStopAtEnd,
      source: ScheduleSource.ai,
    );
    if (saved == null) {
      card.actions.toast(model.scheduleError ?? tr('Could not save the schedule.'));
      return;
    }
    card.actions.toast(
      trf('Start scheduled: {0}', [
        '${st.displayName} · ${formatLocalHm(saved.nextFireEpoch, model.scheduleZone)}',
      ]),
      // compare-and-undo: deleted only while still exactly the start saved here
      undo: () {
        try {
          model.removeSchedulesIfUnchanged([saved]);
        } on ScheduleStaleException {
          card.actions.toast(tr('Cannot undo: this scheduled start was changed in the meantime.'));
        }
      },
    );
  }
}
