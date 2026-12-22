import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

import 'radio_model.dart';
import 'schedule_format.dart';

/// "Stop after" presets in minutes (0 = keep playing, -1 = custom).
const List<int> scheduleStopPresets = [0, 15, 30, 45, 60, 90, 120, 180, -1];

/// Opens the schedule editor: a new start (optionally for [station]) or an edit of
/// [entry]. Returns the saved entry, or null when cancelled.
Future<ScheduleEntry?> showScheduleEditor(
  BuildContext context,
  RadioModel model, {
  RadioStation? station,
  StreamingItem? streamingItem,
  ScheduleEntry? entry,
  ScheduleEntry? prefill,
}) => showDialog<ScheduleEntry>(
  context: context,
  builder: (_) => ScheduleEditorDialog(
    model: model,
    station: station,
    streamingItem: streamingItem,
    entry: entry,
    prefill: prefill,
  ),
);

class ScheduleEditorDialog extends StatefulWidget {
  const ScheduleEditorDialog({
    super.key,
    required this.model,
    this.station,
    this.streamingItem,
    this.entry,
    this.prefill,
  });

  final RadioModel model;
  final RadioStation? station;
  final StreamingItem? streamingItem;

  /// The start being edited (saved in place).
  final ScheduleEntry? entry;

  /// An unsaved start whose values fill a new start (Ask AI: "time has passed").
  final ScheduleEntry? prefill;

  @override
  State<ScheduleEditorDialog> createState() => _ScheduleEditorDialogState();
}

enum _ScheduleTargetMode { radio, streaming }

class _ScheduleEditorDialogState extends State<ScheduleEditorDialog> {
  ScheduleEntry? get _seed => widget.entry ?? widget.prefill;
  late _ScheduleTargetMode _targetMode = (_seed?.isStreaming == true || widget.streamingItem != null)
      ? _ScheduleTargetMode.streaming
      : _ScheduleTargetMode.radio;
  late RadioStation? _station = widget.streamingItem != null
      ? streamingPlaceholderStation(widget.streamingItem!)
      : (_seed?.station ?? widget.station);
  late String? _streamingUri =
      widget.streamingItem?.uri ?? _seed?.streamingUri;
  late String? _streamingTitle =
      widget.streamingItem?.title ?? _seed?.streamingTitle;
  late String? _streamingProvider =
      widget.streamingItem?.provider.wire ?? _seed?.streamingProvider;
  late ScheduleRepeat _repeat = _seed?.rule.kind ?? ScheduleRepeat.once;
  late Set<int> _days = {...?_seed?.rule.daysOfWeek};
  late DateTime _date; // local wall date (UTC fields)
  late TimeOfDay _time;
  late int _stopPreset;
  final _customStop = TextEditingController();
  late final _label = TextEditingController(text: _seed?.label ?? '');
  final _search = TextEditingController();
  String? _saveError;

  RadioModel get model => widget.model;
  LocalZone get zone => model.scheduleZone;

  @override
  void initState() {
    super.initState();
    final now = model.scheduleNow;
    final entry = _seed;
    if (entry != null) {
      final at = entry.rule.kind == ScheduleRepeat.once
          ? localWall(entry.rule.startAt, zone)
          : localWall(now, zone);
      _date = DateTime.utc(at.year, at.month, at.day);
      _time = TimeOfDay(hour: entry.rule.hour, minute: entry.rule.minute);
      if (entry.rule.kind == ScheduleRepeat.once) {
        _time = TimeOfDay(hour: at.hour, minute: at.minute);
      }
      final d = entry.durationMin;
      _stopPreset = scheduleStopPresets.contains(d) ? d : -1;
      if (_stopPreset == -1) _customStop.text = '$d';
    } else {
      // the next full hour
      final w = localWall(now, zone);
      final next = DateTime.utc(w.year, w.month, w.day, w.hour + 1);
      _date = DateTime.utc(next.year, next.month, next.day);
      _time = TimeOfDay(hour: next.hour, minute: 0);
      _stopPreset = 0;
      if (_days.isEmpty) _days = {DateTime.utc(w.year, w.month, w.day).weekday};
    }
  }

  @override
  void dispose() {
    _customStop.dispose();
    _label.dispose();
    _search.dispose();
    super.dispose();
  }

  int get _durationMin {
    if (_stopPreset >= 0) return _stopPreset;
    final v = int.tryParse(_customStop.text.trim()) ?? 0;
    return v.clamp(0, maxScheduleDurationMin);
  }

  ScheduleRule get _rule => _repeat == ScheduleRepeat.once
      ? ScheduleRule.once(
          localWallToEpoch(_date.year, _date.month, _date.day, _time.hour, _time.minute, zone),
          zone: zone,
        )
      : ScheduleRule.repeating(
          _repeat,
          _time.hour,
          _time.minute,
          daysOfWeek: _days.toList(),
          zone: zone,
        );

  /// The validation message, or null when the start can be saved.
  String? get _problem {
    if (_targetMode == _ScheduleTargetMode.streaming) {
      if (_streamingUri == null || _streamingUri!.isEmpty) {
        return tr('Choose a music item.');
      }
    } else if (_station == null) {
      return tr('Choose a station.');
    }
    if (_repeat == ScheduleRepeat.weekly && _days.isEmpty) {
      return tr('Pick at least one day.');
    }
    final supportsAutoStop =
        _targetMode != _ScheduleTargetMode.streaming ||
        _streamingProvider == StreamingProvider.spotify.wire;
    if (supportsAutoStop && _stopPreset == -1) {
      final v = int.tryParse(_customStop.text.trim());
      if (v == null || v < 1 || v > maxScheduleDurationMin) {
        return trf('Enter 1 to {0} minutes.', [maxScheduleDurationMin]);
      }
    }
    final rule = _rule;
    if (rule.kind == ScheduleRepeat.once && rule.startAt <= model.scheduleNow) {
      return tr('This time is in the past.');
    }
    return null;
  }

  static bool _sameDays(List<int> a, List<int> b) =>
      a.length == b.length && {...a}.containsAll(b);

  ScheduleEntry? _preview() {
    if (_problem != null) return null;
    final st = _targetMode == _ScheduleTargetMode.streaming
        ? (_station ??
              streamingPlaceholderStation(
                StreamingItem(
                  id: _streamingUri ?? '',
                  provider:
                      StreamingProvider.fromWire(_streamingProvider) ??
                      StreamingProvider.mpris,
                  kind: StreamingItemKind.url,
                  title: _streamingTitle ?? tr('Music'),
                  uri: _streamingUri ?? '',
                ),
              ))
        : _station;
    if (st == null) return null;
    final rule = _rule;
    final base = widget.entry;
    final next = rule.nextAfter(model.scheduleNow, zone);
    final supportsAutoStop =
        _targetMode != _ScheduleTargetMode.streaming ||
        _streamingProvider == StreamingProvider.spotify.wire;
    final effectiveDuration = supportsAutoStop ? _durationMin : 0;
    if (base != null) {
      // another station or start time: the start no longer belongs to its programme
      final b = base.rule;
      final moved = base.station.uuid != st.uuid ||
          b.kind != rule.kind ||
          (b.kind == ScheduleRepeat.once
              ? b.startAt ~/ 60 != rule.startAt ~/ 60
              : b.hour != rule.hour || b.minute != rule.minute || !_sameDays(b.daysOfWeek, rule.daysOfWeek));
      return base.copyWith(
        clearProgramme: moved,
        station: st,
        rule: rule,
        label: _label.text,
        durationMin: effectiveDuration,
        enabled: true,
        nextFireEpoch: next,
        streamingUri: _targetMode == _ScheduleTargetMode.streaming ? _streamingUri : null,
        streamingTitle: _targetMode == _ScheduleTargetMode.streaming ? _streamingTitle : null,
        streamingProvider: _targetMode == _ScheduleTargetMode.streaming ? _streamingProvider : null,
        clearStreaming: _targetMode != _ScheduleTargetMode.streaming,
      );
    }
    return model
        .draftSchedule(
          station: st,
          rule: rule,
          label: _label.text,
          durationMin: effectiveDuration,
          source: widget.prefill?.source ?? ScheduleSource.manual,
          streamingUri: _targetMode == _ScheduleTargetMode.streaming ? _streamingUri : null,
          streamingTitle: _targetMode == _ScheduleTargetMode.streaming ? _streamingTitle : null,
          streamingProvider: _targetMode == _ScheduleTargetMode.streaming ? _streamingProvider : null,
        )
        .copyWith(nextFireEpoch: next);
  }

  void _save() {
    final preview = _preview();
    if (preview == null) return;
    final saved = widget.entry == null
        ? model.addSchedule(preview)
        : model.updateSchedule(preview);
    if (saved == null) {
      setState(() => _saveError = model.scheduleError ?? tr('Could not save the schedule.'));
      return;
    }
    Navigator.pop(context, saved);
  }

  Future<void> _pickDate() async {
    final now = localWall(model.scheduleNow, zone);
    final today = DateTime(now.year, now.month, now.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime(_date.year, _date.month, _date.day).isBefore(today)
          ? today
          : DateTime(_date.year, _date.month, _date.day),
      firstDate: today,
      lastDate: today.add(const Duration(days: 366)),
    );
    if (picked != null && mounted) {
      setState(() => _date = DateTime.utc(picked.year, picked.month, picked.day));
    }
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _time,
      builder: (ctx, child) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );
    if (picked != null && mounted) setState(() => _time = picked);
  }

  List<RadioStation> _candidates() {
    final q = normalizeSearchText(_search.text);
    final seen = <String>{};
    final out = <RadioStation>[];
    void take(Iterable<RadioStation> list) {
      for (final s in list) {
        if (out.length >= 8) return;
        if (s.uuid.startsWith('topic-') || !seen.add(s.uuid)) continue;
        if (q.isEmpty || s.searchIndex.contains(q)) out.add(s);
      }
    }

    take(model.favorites);
    take(model.history.map((h) => h.station));
    if (q.isNotEmpty) take(model.allStations);
    return out;
  }

  Widget _stationPicker(ThemeData theme) {
    final hasStreamingFavs = model.streamingFavorites.isNotEmpty || _streamingUri != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (hasStreamingFavs) ...[
          Wrap(
            spacing: 6,
            children: [
              ChoiceChip(
                key: const ValueKey('schedule-mode-radio'),
                label: Text(tr('Radio & Podcasts')),
                selected: _targetMode == _ScheduleTargetMode.radio,
                onSelected: (_) => setState(() {
                  _targetMode = _ScheduleTargetMode.radio;
                  if (_station?.uuid.startsWith('streaming:') == true) {
                    _station = null;
                  }
                }),
              ),
              ChoiceChip(
                key: const ValueKey('schedule-mode-streaming'),
                label: Text(tr('Music')),
                selected: _targetMode == _ScheduleTargetMode.streaming,
                onSelected: (_) => setState(() {
                  _targetMode = _ScheduleTargetMode.streaming;
                }),
              ),
            ],
          ),
          const SizedBox(height: 8),
        ],
        if (_targetMode == _ScheduleTargetMode.streaming)
          _streamingPicker(theme)
        else
          _radioAndPodcastPicker(theme),
      ],
    );
  }

  Widget _streamingPicker(ThemeData theme) {
    if (_streamingUri != null && _streamingUri!.isNotEmpty) {
      return ListTile(
        key: const ValueKey('schedule-streaming-selected'),
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.music_note_rounded),
        title: Text(
          _streamingTitle ?? _streamingUri!,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: _streamingProvider != null
            ? Text(
                StreamingProvider.fromWire(_streamingProvider)?.label ?? _streamingProvider!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              )
            : null,
        trailing: TextButton(
          onPressed: () => setState(() {
            _streamingUri = null;
            _streamingTitle = null;
            _streamingProvider = null;
            _station = null;
          }),
          child: Text(tr('Change')),
        ),
      );
    }
    final q = normalizeSearchText(_search.text);
    final items = [
      for (final item in model.streamingFavorites)
        if (q.isEmpty ||
            normalizeSearchText('${item.title} ${item.subtitle} ${item.provider.label}')
                .contains(q))
          item,
    ].take(8).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const ValueKey('schedule-streaming-search'),
          controller: _search,
          decoration: InputDecoration(
            labelText: tr('Music'),
            hintText: tr('Search favorited playlists, tracks, or links'),
            prefixIcon: const Icon(Icons.search_rounded, size: 18),
          ),
          onChanged: (_) => setState(() {}),
        ),
        for (final item in items)
          ListTile(
            key: ValueKey('schedule-pick-stream-${item.id}'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.music_note_rounded, size: 18),
            title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              item.subtitle.isNotEmpty ? '${item.provider.label} · ${item.subtitle}' : item.provider.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: () => setState(() {
              _streamingUri = item.uri;
              _streamingTitle = item.title;
              _streamingProvider = item.provider.wire;
              _station = streamingPlaceholderStation(item);
            }),
          ),
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              tr('Favorite items in the Music tab to schedule them here.'),
              style: theme.textTheme.bodySmall,
            ),
          ),
      ],
    );
  }

  Widget _radioAndPodcastPicker(ThemeData theme) {
    final st = _station;
    if (st != null) {
      return ListTile(
        key: const ValueKey('schedule-station'),
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.radio_rounded),
        title: Text(st.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: st.locationLabel.isEmpty
            ? null
            : Text(st.locationLabel, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: TextButton(
          onPressed: () => setState(() => _station = null),
          child: Text(tr('Change')),
        ),
      );
    }
    final list = _candidates();
    final q = normalizeSearchText(_search.text);
    final podList = [
      for (final p in model.favoritePodcasts)
        if (q.isEmpty || normalizeSearchText('${p.title} ${p.author}').contains(q)) p,
    ].take(4).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const ValueKey('schedule-station-search'),
          controller: _search,
          autofocus: true,
          decoration: InputDecoration(
            labelText: tr('Station'),
            hintText: tr('Search favorites, recent and all stations'),
            prefixIcon: const Icon(Icons.search_rounded, size: 18),
          ),
          onChanged: (_) => setState(() {}),
        ),
        for (final s in list)
          ListTile(
            key: ValueKey('schedule-pick-${s.uuid}'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(s.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: s.locationLabel.isEmpty
                ? null
                : Text(s.locationLabel, maxLines: 1, overflow: TextOverflow.ellipsis),
            onTap: () => setState(() => _station = s),
          ),
        for (final p in podList)
          ListTile(
            key: ValueKey('schedule-pick-podcast-${p.id}'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.podcasts_rounded, size: 18),
            title: Text(p.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: p.author.isEmpty
                ? null
                : Text(p.author, maxLines: 1, overflow: TextOverflow.ellipsis),
            onTap: () => setState(() {
              _station = RadioStation(
                uuid: 'podcast:${p.id}',
                name: p.title,
                streamUrl: p.feedUrl,
                country: p.author,
              );
            }),
          ),
        if (list.isEmpty && podList.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              tr('No matching stations'),
              style: theme.textTheme.bodySmall,
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final days = weekdayShortNames();
    final problem = _problem;
    final preview = _preview();
    final conflicts = preview == null ? const <ScheduleEntry>[] : model.scheduleConflicts(preview);
    final now = model.scheduleNow;
    final dateLabel = MaterialLocalizations.of(context).formatMediumDate(_date);
    final timeLabel =
        '${_time.hour.toString().padLeft(2, '0')}:${_time.minute.toString().padLeft(2, '0')}';

    String live;
    var liveIsError = false;
    if (problem != null) {
      live = problem;
      liveIsError = true;
    } else if (preview == null || preview.nextFireEpoch <= 0) {
      live = tr('This start never happens.');
      liveIsError = true;
    } else {
      live = trf('Starts {0} — {1}', [
        scheduleDateTime(context, preview.nextFireEpoch, zone),
        scheduleIn(preview.nextFireEpoch - now),
      ]);
    }

    return AlertDialog(
      title: Text(widget.entry == null ? tr('Schedule a start') : tr('Edit start')),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400, minWidth: 320),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _stationPicker(theme),
              const SizedBox(height: 10),
              Text(tr('Repeat'), style: theme.textTheme.labelLarge),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final kind in ScheduleRepeat.values)
                    ChoiceChip(
                      key: ValueKey('repeat-${kind.name}'),
                      label: Text(switch (kind) {
                        ScheduleRepeat.once => tr('Once'),
                        ScheduleRepeat.daily => tr('Daily'),
                        ScheduleRepeat.weekdays => tr('Weekdays'),
                        ScheduleRepeat.weekends => tr('Weekends'),
                        ScheduleRepeat.weekly => tr('Weekly'),
                      }),
                      selected: _repeat == kind,
                      onSelected: (_) => setState(() => _repeat = kind),
                    ),
                ],
              ),
              if (_repeat == ScheduleRepeat.weekly) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    for (var d = 1; d <= 7; d++)
                      FilterChip(
                        key: ValueKey('day-$d'),
                        label: Text(days[d - 1]),
                        selected: _days.contains(d),
                        visualDensity: VisualDensity.compact,
                        onSelected: (on) => setState(() {
                          if (on) {
                            _days.add(d);
                          } else {
                            _days.remove(d);
                          }
                        }),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  if (_repeat == ScheduleRepeat.once) ...[
                    Expanded(
                      child: OutlinedButton.icon(
                        key: const ValueKey('schedule-date'),
                        onPressed: _pickDate,
                        icon: const Icon(Icons.event_rounded, size: 18),
                        label: Text(dateLabel, overflow: TextOverflow.ellipsis),
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const ValueKey('schedule-time'),
                      onPressed: _pickTime,
                      icon: const Icon(Icons.schedule_rounded, size: 18),
                      label: Text(timeLabel),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<int>(
                key: const ValueKey('schedule-stop'),
                initialValue:
                    (_targetMode == _ScheduleTargetMode.streaming &&
                            _streamingProvider != StreamingProvider.spotify.wire)
                        ? 0
                        : _stopPreset,
                decoration: InputDecoration(
                  labelText: tr('Stop after'),
                  helperText: (_targetMode == _ScheduleTargetMode.streaming &&
                          _streamingProvider != StreamingProvider.spotify.wire)
                      ? tr('Automatic stop is only supported for radio and Spotify Connect.')
                      : null,
                ),
                items: [
                  for (final m in scheduleStopPresets)
                    DropdownMenuItem(
                      value: m,
                      child: Text(switch (m) {
                        0 => tr("Don't stop"),
                        -1 => tr('Custom…'),
                        _ => trf('{0} min', [m]),
                      }),
                    ),
                ],
                onChanged: (_targetMode == _ScheduleTargetMode.streaming &&
                        _streamingProvider != StreamingProvider.spotify.wire)
                    ? null
                    : (v) => setState(() => _stopPreset = v ?? 0),
              ),
              if (_stopPreset == -1)
                TextField(
                  key: const ValueKey('schedule-stop-custom'),
                  controller: _customStop,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: InputDecoration(
                    labelText: trf('Minutes (1–{0})', [maxScheduleDurationMin]),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              const SizedBox(height: 8),
              TextField(
                key: const ValueKey('schedule-label'),
                controller: _label,
                maxLength: maxScheduleLabelLength,
                decoration: InputDecoration(
                  labelText: tr('Label (optional)'),
                  counterText: '',
                ),
              ),
              const SizedBox(height: 10),
              Text(
                live,
                key: const ValueKey('schedule-live'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: liveIsError ? scheme.error : scheme.onSurface,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (conflicts.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Row(
                    children: [
                      Icon(Icons.warning_amber_rounded, size: 16, color: scheme.tertiary),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          trf('Another start at the same minute: {0}', [
                            conflicts.first.station.displayName,
                          ]),
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    ],
                  ),
                ),
              if (_saveError != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    _saveError!,
                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
                  ),
                ),
              const SizedBox(height: 10),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.info_outline_rounded,
                    size: 15,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      tr(
                        'Plays audio automatically. Does not record or wake a sleeping PC.',
                      ),
                      key: const ValueKey('schedule-editor-note'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
              if (widget.model.scheduleTimerFailed)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    tr(
                      'The system timer for scheduled starts could not be set up: starts happen only while Maprisma Radio is running. It is tried again every minute.',
                    ),
                    key: const ValueKey('schedule-editor-timer-warning'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.error,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Cancel')),
        ),
        FilledButton(
          key: const ValueKey('schedule-save'),
          onPressed: preview == null ? null : _save,
          child: Text(tr('Save')),
        ),
      ],
    );
  }
}
