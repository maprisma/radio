import 'package:flutter/material.dart';
import 'package:maprisma_radio_core/maprisma_radio_core.dart';

/// Short weekday names, ISO order (1 = Monday); shared with the bar icon.
List<String> weekdayShortNames() => [
  tr('Mon'),
  tr('Tue'),
  tr('Wed'),
  tr('Thu'),
  tr('Fri'),
  tr('Sat'),
  tr('Sun'),
];

String _two(int v) => v.toString().padLeft(2, '0');

/// "07:00" of [epoch] in [zone].
String scheduleTime(int epoch, LocalZone zone) => formatLocalHm(epoch, zone);

/// "Wed, Dec 3, 07:00" (localized date) of [epoch] in [zone].
String scheduleDateTime(BuildContext context, int epoch, LocalZone zone) {
  final w = localWall(epoch, zone);
  final date = MaterialLocalizations.of(context).formatMediumDate(w);
  return '$date, ${_two(w.hour)}:${_two(w.minute)}';
}

/// "in 2 h 10 min" for [seconds] ahead.
String scheduleIn(int seconds) {
  if (seconds < 60) return tr('in less than a minute');
  final minutes = (seconds + 59) ~/ 60;
  if (minutes < 60) return trf('in {0} min', [minutes]);
  final hours = minutes ~/ 60;
  if (hours < 48) return trf('in {0} h {1} min', [hours, minutes % 60]);
  return trf('in {0} days', [hours ~/ 24]);
}

/// "Once", "Daily", "Weekdays", "Weekends", "Mon, Wed".
String scheduleRepeatLabel(ScheduleRule rule) => switch (rule.kind) {
  ScheduleRepeat.once => tr('Once'),
  ScheduleRepeat.daily => tr('Daily'),
  ScheduleRepeat.weekdays => tr('Weekdays'),
  ScheduleRepeat.weekends => tr('Weekends'),
  ScheduleRepeat.weekly => () {
    final names = weekdayShortNames();
    return rule.daysOfWeek.map((d) => names[d - 1]).join(', ');
  }(),
};

/// "Stops after 60 min" or null.
String? scheduleStopLabel(int durationMin) =>
    durationMin > 0 ? trf('Stops after {0} min', [durationMin]) : null;

/// Translated last status, or null.
String? scheduleStatusLabel(ScheduleStatus status) => switch (status) {
  ScheduleStatus.none => null,
  ScheduleStatus.played => tr('Played'),
  ScheduleStatus.missed => tr('Missed'),
  ScheduleStatus.error => tr('Error'),
  ScheduleStatus.skipped => tr('Skipped'),
};

/// Icon for who made the entry.
IconData scheduleSourceIcon(ScheduleSource source) => switch (source) {
  ScheduleSource.manual => Icons.alarm_rounded,
  ScheduleSource.programme => Icons.view_agenda_outlined,
  ScheduleSource.ai => Icons.auto_awesome_rounded,
};
