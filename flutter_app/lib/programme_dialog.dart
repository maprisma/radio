import 'dart:async';

import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'radio_model.dart';
import 'schedule_format.dart';
import 'scroll_row.dart';

/// What the Programme dialog asks its caller to do after closing.
enum ProgrammeDialogAction { openSchedule, scheduleStart, openWebsite }

String _collapseDescription(String text) {
  if (!text.contains('\n') && !text.contains('\r')) return text;
  return text
      .split(RegExp(r'\r?\n'))
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .join(' · ');
}

/// Station menu "Programme…": the station's guide (SPEC §6) with a day switcher, a Now
/// card, the upcoming list with "Start at this time" toggles, the source line, Refresh,
/// and "Open schedule". Stations without a guide get "Schedule a start…" / "Open website".
Future<ProgrammeDialogAction?> showProgrammeDialog(
  BuildContext context,
  RadioModel model,
  RadioStation station,
) => showDialog<ProgrammeDialogAction>(
  context: context,
  builder: (_) => ProgrammeDialog(model: model, station: station),
);

class ProgrammeDialog extends StatefulWidget {
  const ProgrammeDialog({super.key, required this.model, required this.station});

  final RadioModel model;
  final RadioStation station;

  @override
  State<ProgrammeDialog> createState() => _ProgrammeDialogState();
}

class _ProgrammeDialogState extends State<ProgrammeDialog> {
  ProgrammeSource? _source;
  List<DateTime> _days = const [];
  int _dayIndex = 0;
  ProgrammeGuide? _guide;
  bool _loading = false;
  int _seq = 0;
  final Set<String> _expanded = {};
  String? _toggleError;
  Timer? _tick;
  late bool _stopAtEnd = widget.model.programmeStopAtEnd;

  RadioModel get model => widget.model;

  @override
  void initState() {
    super.initState();
    _source = model.programmes.sourceFor(widget.station);
    if (_source != null) {
      _days = model.programmes.guideDays(_source!);
      unawaited(_load());
    }
    // keeps the Now card's progress moving
    _tick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _load({bool refresh = false}) async {
    final src = _source;
    if (src == null || _days.isEmpty) return;
    final seq = ++_seq;
    setState(() {
      _loading = true;
      if (refresh) _guide = null;
    });
    final day = _days[_dayIndex];
    ProgrammeGuide guide;
    try {
      guide = await model.programmes.load(widget.station, from: day, refresh: refresh, source: src);
    } on Object catch (e) {
      guide = ProgrammeGuide(state: ProgrammeGuideState.error, source: src, error: '$e');
    }
    if (!mounted || seq != _seq) return;
    setState(() {
      _guide = guide;
      _loading = false;
    });
  }

  void _selectDay(int i) {
    if (i == _dayIndex) return;
    setState(() {
      _dayIndex = i;
      _guide = null;
      _expanded.clear();
    });
    unawaited(_load());
  }

  void _toggle(ProgrammeItem item) {
    final existing = model.scheduleForProgramme(item.provider, item.id);
    setState(() => _toggleError = null);
    if (existing != null) {
      final removed = model.removeSchedule(existing.id);
      if (removed == null) setState(() => _toggleError = model.scheduleError);
    } else {
      final saved = model.scheduleProgramme(widget.station, item, stopAtEnd: _stopAtEnd);
      if (saved == null) setState(() => _toggleError = model.scheduleError ?? tr('Could not save the schedule.'));
    }
    setState(() {});
  }

  String _dayLabel(int i) {
    if (i == 0) return tr('Today');
    if (i == 1) return tr('Tomorrow');
    final d = _days[i];
    return '${weekdayShortNames()[d.weekday - 1]} ${d.day}.${d.month}.';
  }

  String _range(ProgrammeItem it) {
    final z = model.scheduleZone;
    return '${formatLocalHm(it.startUtc, z)}–${formatLocalHm(it.endUtc, z)}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final size = MediaQuery.sizeOf(context);
    return Dialog(
      insetPadding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 560, maxHeight: (size.height - 48).clamp(320, 720)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.view_agenda_outlined, color: scheme.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      widget.station.displayName,
                      key: const ValueKey('programme-title'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                  if (_source != null)
                    IconButton(
                      key: const ValueKey('programme-refresh'),
                      tooltip: tr('Refresh'),
                      onPressed: _loading ? null : () => unawaited(_load(refresh: true)),
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                  IconButton(
                    tooltip: tr('Close'),
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (_source == null) _noGuide(theme) else ...[
                _daySwitcher(),
                const SizedBox(height: 8),
                Flexible(child: _body(theme)),
              ],
              const SizedBox(height: 8),
              _footer(theme),
            ],
          ),
        ),
      ),
    );
  }

  Widget _noGuide(ThemeData theme) {
    final website = isSafeStreamUrl(widget.station.homepage);
    return Padding(
      padding: const EdgeInsets.only(right: 8, top: 8, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            tr('No programme guide found for this station.'),
            key: const ValueKey('programme-none'),
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                key: const ValueKey('programme-schedule'),
                onPressed: () => Navigator.pop(context, ProgrammeDialogAction.scheduleStart),
                icon: const Icon(Icons.alarm_add_rounded, size: 18),
                label: Text(tr('Schedule a start…')),
              ),
              if (website)
                OutlinedButton.icon(
                  key: const ValueKey('programme-website'),
                  onPressed: () => Navigator.pop(context, ProgrammeDialogAction.openWebsite),
                  icon: const Icon(Icons.open_in_new_rounded, size: 18),
                  label: Text(tr('Open website')),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _daySwitcher() => ScrollRow(
    key: const ValueKey('programme-days'),
    keyPrefix: 'programme-days',
    height: 40,
    fadeColor: Theme.of(context).colorScheme.surfaceContainerHigh,
    builder: (context, controller) => ListView.separated(
      controller: controller,
      scrollDirection: Axis.horizontal,
      itemCount: _days.length,
      separatorBuilder: (_, _) => const SizedBox(width: 6),
      itemBuilder: (_, i) => ChoiceChip(
        key: ValueKey('programme-day-$i'),
        label: Text(_dayLabel(i)),
        selected: i == _dayIndex,
        onSelected: (_) => _selectDay(i),
      ),
    ),
  );

  Widget _body(ThemeData theme) {
    final guide = _guide;
    if (guide == null || (_loading && guide.items.isEmpty)) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator(key: ValueKey('programme-loading'))),
      );
    }
    switch (guide.state) {
      case ProgrammeGuideState.noGuide:
        return _noGuide(theme);
      case ProgrammeGuideState.error:
        return Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                tr('The programme guide could not be loaded.'),
                key: const ValueKey('programme-error'),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              FilledButton.tonalIcon(
                key: const ValueKey('programme-retry'),
                onPressed: () => unawaited(_load(refresh: true)),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: Text(tr('Retry')),
              ),
            ],
          ),
        );
      case ProgrammeGuideState.empty:
        return Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            tr('No programmes for this day.'),
            key: const ValueKey('programme-empty'),
            textAlign: TextAlign.center,
          ),
        );
      case ProgrammeGuideState.ok:
        break;
    }
    final now = model.scheduleNow;
    final today = _dayIndex == 0;
    final onAir = today ? guide.items.where((i) => i.isOnAirAt(now)).firstOrNull : null;
    final upcoming = [
      for (final it in guide.items)
        if (!today || it.startUtc >= now) it,
    ];
    return ListView(
      key: const ValueKey('programme-list'),
      shrinkWrap: true,
      padding: const EdgeInsets.only(right: 8),
      children: [
        if (onAir != null) _nowCard(theme, onAir, now),
        if (upcoming.isEmpty && onAir == null)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(tr('No more programmes today.'), key: const ValueKey('programme-empty')),
          ),
        for (var i = 0; i < upcoming.length; i++) _row(theme, upcoming[i], i, now),
      ],
    );
  }

  Widget _nowCard(ThemeData theme, ProgrammeItem it, int now) {
    final scheme = theme.colorScheme;
    final progress = ((now - it.startUtc) / it.durationSeconds).clamp(0.0, 1.0);
    final left = ((it.endUtc - now) / 60).ceil();
    final expanded = _expanded.contains(it.id);
    return Card(
      key: const ValueKey('programme-now'),
      margin: const EdgeInsets.only(bottom: 8),
      color: scheme.primaryContainer,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: it.description == null
            ? null
            : () => setState(() => expanded ? _expanded.remove(it.id) : _expanded.add(it.id)),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${tr('Now')} · ${_range(it)}',
                style: theme.textTheme.labelMedium?.copyWith(color: scheme.onPrimaryContainer),
              ),
              const SizedBox(height: 4),
              Text(
                it.title,
                style: theme.textTheme.titleMedium?.copyWith(color: scheme.onPrimaryContainer),
              ),
              if (it.subtitle != null)
                Text(it.subtitle!, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onPrimaryContainer)),
              if (it.description != null) ...[
                const SizedBox(height: 4),
                Text(
                  expanded ? it.description! : _collapseDescription(it.description!),
                  maxLines: expanded ? 30 : 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onPrimaryContainer),
                ),
              ],
              const SizedBox(height: 8),
              LinearProgressIndicator(value: progress),
              const SizedBox(height: 4),
              Text(
                trf('{0} min left', [left]),
                style: theme.textTheme.labelSmall?.copyWith(color: scheme.onPrimaryContainer),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(ThemeData theme, ProgrammeItem it, int index, int now) {
    final scheme = theme.colorScheme;
    final scheduled = model.scheduleForProgramme(it.provider, it.id) != null;
    final future = it.startUtc > now;
    final expanded = _expanded.contains(it.id);
    return InkWell(
      key: ValueKey('programme-item-$index'),
      borderRadius: BorderRadius.circular(8),
      onTap: it.description == null
          ? null
          : () => setState(() => expanded ? _expanded.remove(it.id) : _expanded.add(it.id)),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 96,
              child: Text(_range(it), style: theme.textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant)),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(it.title, style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                  if (it.subtitle != null) Text(it.subtitle!, style: theme.textTheme.bodySmall),
                  if (it.description != null)
                    Text(
                      expanded ? it.description! : _collapseDescription(it.description!),
                      maxLines: expanded ? 30 : 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                ],
              ),
            ),
            if (future)
              IconButton(
                key: ValueKey('programme-clock-$index'),
                tooltip: scheduled ? tr('Remove this start') : tr('Start at this time'),
                isSelected: scheduled,
                onPressed: () => _toggle(it),
                icon: const Icon(Icons.alarm_add_outlined),
                selectedIcon: Icon(Icons.alarm_on_rounded, color: scheme.primary),
              )
            else
              const SizedBox(width: 48),
          ],
        ),
      ),
    );
  }

  Widget _footer(ThemeData theme) {
    final src = _guide?.source ?? _source;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_toggleError != null)
          Text(_toggleError!, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
        if (src != null)
          CheckboxListTile(
            key: const ValueKey('programme-stop-at-end'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _stopAtEnd,
            onChanged: (v) {
              setState(() => _stopAtEnd = v ?? false);
              model.setProgrammeStopAtEnd(_stopAtEnd);
            },
            title: Text(tr('Stop when the programme ends')),
          ),
        Row(
          children: [
            Expanded(
              child: src == null
                  ? const SizedBox.shrink()
                  : Text(
                      trf('Programme data: {0}', [src.label]),
                      key: const ValueKey('programme-source'),
                      style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
            ),
            TextButton.icon(
              key: const ValueKey('programme-open-schedule'),
              onPressed: () => Navigator.pop(context, ProgrammeDialogAction.openSchedule),
              icon: const Icon(Icons.event_note_rounded, size: 18),
              label: Text(tr('Open schedule')),
            ),
          ],
        ),
      ],
    );
  }
}
