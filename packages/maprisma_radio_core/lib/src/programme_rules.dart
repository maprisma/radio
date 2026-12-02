import 'programme.dart';
import 'programme_intent.dart';
import 'programme_registry.dart';
import 'programme_service.dart' show localDayOf;
import 'schedule.dart';
import 'station.dart';

// Deterministic DE + EN rule parser (fallback for the AI intent pass and cross-check of its
// `when_text`, SPEC §7, `corpus/date_rules.md`) and the resolver that turns an intent into
// absolute local days, times and a first start instant.

// ---------------------------------------------------------------- station index

/// Station names → known stations: exact (spaces ignored) or without a leading brand
/// ("BBC Radio 3" → "Radio 3", "BBC 5 Live" → "5 Live").
class ProgrammeStationIndex {
  ProgrammeStationIndex(this.stations) {
    for (final s in stations) {
      for (final a in {s.name, ...s.aliases}) {
        final toks = nameTokens(a);
        if (toks.isEmpty) continue;
        _add(_exact, toks.join(), s);
        if (toks.length >= 3 && _brands.contains(toks.first)) _add(_dropped, toks.skip(1).join(), s);
        if (toks.length > _maxSpan) _maxSpan = toks.length.clamp(1, 8);
      }
    }
  }

  final List<KnownStation> stations;
  final Map<String, List<KnownStation>> _exact = {};
  final Map<String, List<KnownStation>> _dropped = {};
  int _maxSpan = 1;

  static const Set<String> _brands = {'bbc', 'npo', 'orf', 'rbb', 'mdr', 'swr', 'wdr', 'ndr', 'hr', 'br', 'sr', 'dlf'};

  static void _add(Map<String, List<KnownStation>> m, String k, KnownStation s) {
    final list = m.putIfAbsent(k, () => []);
    if (!list.any((x) => x.key == s.key)) list.add(s);
  }

  /// Lower-case, accent-folded (ä→a, ß→ss) alphanumeric tokens.
  static List<String> nameTokens(String s) => normalizeSearchTextFolded(s)
      .split(RegExp(r'[^a-z0-9]+'))
      .where((t) => t.isNotEmpty)
      .toList();

  /// Stations for a span of name tokens (exact tier first), or empty.
  List<KnownStation> lookupTokens(List<String> toks) {
    final c = toks.join();
    final exact = _exact[c] ?? const <KnownStation>[];
    final dropped = _dropped[c] ?? const <KnownStation>[];
    if (dropped.isEmpty) return exact;
    if (exact.isEmpty) return dropped;
    // "Radio 3" is rbb radio3 and BBC Radio 3: both are candidates
    return [...exact, for (final s in dropped) if (!exact.any((e) => e.key == s.key)) s];
  }

  /// Stations for a name the AI returned: exact, brand-dropped, then containment (≥ 4
  /// characters) as candidates.
  List<KnownStation> lookup(String name) {
    final toks = nameTokens(name);
    if (toks.isEmpty) return const [];
    final hit = lookupTokens(toks);
    if (hit.isNotEmpty) return hit;
    final c = toks.join();
    if (c.length < 4) return const [];
    final out = <KnownStation>[];
    for (final e in [..._exact.entries, ..._dropped.entries]) {
      // the user's name is part of an alias, or an alias covers most of the user's name
      if (e.key.contains(c) || (e.key.length >= 6 && e.key.length * 10 >= c.length * 7 && c.contains(e.key))) {
        for (final s in e.value) {
          if (!out.any((x) => x.key == s.key)) out.add(s);
        }
      }
      if (out.length >= 6) break;
    }
    return out;
  }

  int get maxSpan => _maxSpan;
}

// ---------------------------------------------------------------- tokens

class _Tok {
  _Tok(this.f, this.orig, {this.station = -1});

  /// Folded form (ä→ae, ö→oe, ü→ue, ß→ss), numbers as digits.
  String f;
  final String orig;

  /// Index into the station mentions (the token stands for that mention).
  final int station;
  bool used = false;

  bool get isNum => _intRe.hasMatch(f);
  int get n => int.parse(f);
}

final RegExp _intRe = RegExp(r'^\d{1,3}$');
final RegExp _tokenRe = RegExp(r'\d{1,2}[:.]\d{2}|[\p{L}\p{N}]+', unicode: true);
final RegExp _hmTok = RegExp(r'^(\d{1,2})[:.h](\d{2})$');

String _aeFold(String s) => s
    .replaceAll('ä', 'ae')
    .replaceAll('ö', 'oe')
    .replaceAll('ü', 'ue')
    .replaceAll('ß', 'ss')
    .replaceAll('é', 'e')
    .replaceAll('è', 'e');

const Map<String, int> _numberWords = {
  'null': 0, 'eins': 1, 'zwei': 2, 'drei': 3, 'vier': 4, 'fuenf': 5, 'sechs': 6, 'sieben': 7, //
  'acht': 8, 'neun': 9, 'zehn': 10, 'elf': 11, 'zwoelf': 12, 'dreizehn': 13, 'vierzehn': 14,
  'fuenfzehn': 15, 'sechzehn': 16, 'siebzehn': 17, 'achtzehn': 18, 'neunzehn': 19, 'zwanzig': 20,
  'einundzwanzig': 21, 'zweiundzwanzig': 22, 'dreiundzwanzig': 23, 'vierundzwanzig': 24,
  'dreissig': 30, 'vierzig': 40, 'fuenfundvierzig': 45, 'fuenfzig': 50, 'sechzig': 60, 'neunzig': 90,
  'zero': 0, 'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7,
  'eight': 8, 'nine': 9, 'ten': 10, 'eleven': 11, 'twelve': 12, 'thirteen': 13, 'fourteen': 14,
  'fifteen': 15, 'sixteen': 16, 'seventeen': 17, 'eighteen': 18, 'nineteen': 19, 'twenty': 20,
  'thirty': 30, 'forty': 40, 'fifty': 50, 'sixty': 60, 'ninety': 90,
};

const Set<String> _articleOne = {'ein', 'eine', 'einer', 'einem', 'einen', 'a', 'an'};
const Set<String> _hourUnits = {'stunde', 'stunden', 'std', 'hour', 'hours', 'hrs', 'h'};
const Set<String> _minuteUnits = {'minute', 'minuten', 'min', 'mins', 'minutes'};
const Set<String> _dayUnits = {'tag', 'tage', 'tagen', 'day', 'days'};

const List<String> _deWeekdays = ['montag', 'dienstag', 'mittwoch', 'donnerstag', 'freitag', 'samstag', 'sonntag'];
const List<String> _enWeekdays = ['monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday'];

/// ISO weekday (1..7) of a singular weekday token, else 0.
int _weekdayOf(String f) {
  final i = _deWeekdays.indexOf(f);
  if (i >= 0) return i + 1;
  final j = _enWeekdays.indexOf(f);
  return j >= 0 ? j + 1 : 0;
}

/// ISO weekday of a plural weekday token (montags, mondays), else 0.
int _pluralWeekdayOf(String f) {
  for (var i = 0; i < 7; i++) {
    if (f == '${_deWeekdays[i]}s' || f == '${_enWeekdays[i]}s') return i + 1;
  }
  return 0;
}

final RegExp _weekdayPart = RegExp(
  r'^(montag|dienstag|mittwoch|donnerstag|freitag|samstag|sonntag)(morgen|frueh|vormittag|mittag|nachmittag|abend|nacht)$',
);

// Day parts (search windows), minutes; night ends on the next day.
const (int, int) _morning = (5 * 60, 12 * 60);
const (int, int) _noon = (12 * 60, 14 * 60);
const (int, int) _afternoon = (12 * 60, 18 * 60);
const (int, int) _evening = (18 * 60, 23 * 60);
const (int, int) _night = (22 * 60, 5 * 60);

(int, int)? _dayPartOf(String f) => switch (f) {
  'morgens' || 'frueh' || 'vormittags' || 'vormittag' || 'morning' => _morning,
  'mittags' || 'noon' || 'midday' => _noon,
  'nachmittags' || 'nachmittag' || 'afternoon' => _afternoon,
  'abends' || 'abend' || 'evening' || 'tonight' => _evening,
  'nachts' || 'nacht' || 'night' || 'overnight' => _night,
  _ => null,
};

const Set<String> _pmWords = {'abends', 'abend', 'nachmittags', 'nachmittag', 'tonight', 'evening', 'pm'};

/// Request words that are not topics (search keywords skip them).
const Set<String> _stopWords = {
  // German
  'was', 'laeuft', 'kommt', 'kommen', 'gibt', 'es', 'im', 'in', 'auf', 'am', 'an', 'zum', 'zur', 'der', 'die', //
  'das', 'den', 'dem', 'des', 'ein', 'eine', 'einen', 'einer', 'einem', 'mit', 'ueber', 'von', 'und', 'oder',
  'sendung', 'sendungen', 'programm', 'programme', 'heute', 'morgen', 'wann', 'naechste', 'naechsten',
  'naechstes', 'welche', 'welcher', 'welches', 'ich', 'mir', 'mich', 'zeig', 'zeige', 'bitte', 'etwas',
  'irgendwas', 'alle', 'sendet', 'senden', 'laufen', 'gibts', 'diese', 'dieses', 'diesen', 'woche', 'wochenende',
  'uhr', 'um', 'bis', 'zwischen', 'tag', 'tage', 'tagen', 'sender', 'radio', 'bei', 'fuer', 'noch', 'mal', 'so',
  'ist', 'sind', 'wird', 'wo', 'wie', 'welchem', 'nach', 'vor', 'kann', 'man', 'hoeren', 'gerne',
  // English
  'what', 'whats', 's', 'on', 'is', 'are', 'any', 'the', 'a', 'about', 'show', 'shows', 'programmes', 'program',
  'programs', 'me', 'of', 'for', 'there', 'some', 'find', 'when', 'which', 'please', 'tell', 'and', 'or', 'with',
  'to', 'from', 'at', 'by', 'this', 'next', 'week', 'weekend', 'days', 'day', 'today', 'tomorrow', 'between',
  'until', 'till', 'station', 'stations', 'airing', 'aired', 'broadcast', 'broadcasts', 'playing', 'play',
  'listen', 'i', 'can', 'do', 'does', 'have', 'want', 'like', 'my', 'it', 'be', 'will', 'get', 'list',
};

const Map<String, String> _keywordTwins = {
  'wissenschaft': 'science', 'science': 'Wissenschaft', 'nachrichten': 'news', 'news': 'Nachrichten',
  'geschichte': 'history', 'history': 'Geschichte', 'wirtschaft': 'economy', 'economy': 'Wirtschaft',
  'kinder': 'children', 'children': 'Kinder', 'hoerspiel': 'radio drama', 'krimi': 'crime',
  'klassik': 'classical', 'classical': 'Klassik', 'konzert': 'concert', 'concert': 'Konzert',
  'fussball': 'football', 'football': 'Fußball', 'politik': 'politics', 'politics': 'Politik',
  'kultur': 'culture', 'culture': 'Kultur', 'musik': 'music', 'music': 'Musik', 'literatur': 'literature',
  'literature': 'Literatur', 'natur': 'nature', 'nature': 'Natur', 'klima': 'climate', 'climate': 'Klima',
  'religion': 'Religion', 'kabarett': 'comedy', 'comedy': 'Kabarett', 'sport': 'Sport',
};

const Set<String> _searchTriggers = {
  'laeuft', 'kommt', 'gibt', 'gibts', 'programm', 'programme', 'programmes', 'program', 'programs', 'sendung',
  'sendungen', 'sendet', 'shows', 'show', 'any', 'when', 'wann', 'airing', 'on',
};
const Set<String> _startVerbs = {
  'starte', 'start', 'starten', 'spiel', 'spiele', 'spielen', 'play', 'einschalten', 'schalte', 'schalt', 'weck',
  'wecke', 'wake', 'plane', 'schedule', 'turn', 'nimm',
};
const Set<String> _deleteVerbs = {
  'loesch', 'loesche', 'loeschen', 'entfern', 'entferne', 'entfernen', 'streich', 'streiche', 'streichen',
  'delete', 'remove', 'cancel',
};
const Set<String> _modifyVerbs = {
  'aender', 'aendere', 'aendern', 'verschieb', 'verschiebe', 'verschieben', 'mach', 'mache', 'machen', 'change',
  'move', 'reschedule', 'make', 'let', 'set', 'stell', 'stelle',
};
const Set<String> _scheduleNouns = {'start', 'starts', 'termin', 'termine', 'schedule', 'schedules', 'zeitplan', 'zeitplaene'};

/// Parser output: the intent object plus what only the text tells (relative start,
/// bare hour, station mentions with their candidates).
class ParsedProgrammeRequest {
  ParsedProgrammeRequest({
    required this.intent,
    this.relativeStartUtc,
    this.bareHour = false,
    this.mentions = const [],
    this.durationTooLong = false,
  });

  final ProgrammeIntent intent;

  /// The text asked for more than 12 hours (not in [intent], which must validate).
  final bool durationTooLong;
  final int? relativeStartUtc;
  final bool bareHour;

  /// Per station mention: candidate stations (empty = unknown name).
  final List<List<KnownStation>> mentions;
}

/// The deterministic DE + EN rule parser.
class ProgrammeRuleParser {
  ProgrammeRuleParser(this.index, {ProgrammeRegistry? registry}) : registry = registry ?? ProgrammeRegistry.builtIn;

  final ProgrammeStationIndex index;
  final ProgrammeRegistry registry;

  ParsedProgrammeRequest parse(String text, {required int now, required LocalZone zone}) =>
      _Parse(this, text, now, zone, whenOnly: false).run();

  /// Days and times of a time phrase alone (the AI's `when_text`), whatever the intent.
  ParsedProgrammeRequest parseWhen(String text, {required int now, required LocalZone zone}) =>
      _Parse(this, text, now, zone, whenOnly: true).run();
}

class _Parse {
  _Parse(this.p, this.text, this.now, this.zone, {required this.whenOnly});

  final ProgrammeRuleParser p;
  final bool whenOnly;
  final String text;
  final int now;
  final LocalZone zone;

  late List<_Tok> t;
  final List<List<KnownStation>> mentions = [];
  final List<String> mentionNames = [];
  final List<int> whenIdx = [];

  DateTime get today => localDayOf(now, zone);

  DateTime addDays(DateTime d, int n) => DateTime.utc(d.year, d.month, d.day + n);

  bool _is(int i, String alternatives) => i >= 0 && i < t.length && alternatives.split('|').contains(t[i].f);

  void _use(int from, int len) {
    for (var k = from; k < from + len && k < t.length; k++) {
      t[k].used = true;
      whenIdx.add(k);
    }
  }

  void _tokenize() {
    final lower = text.toLowerCase().replaceAll(RegExp('[\u2010-\u2015]'), '-');
    final raw = <({String f, String name, String orig})>[];
    for (final m in _tokenRe.allMatches(lower)) {
      final orig = text.substring(m.start, m.end);
      raw.add((f: _aeFold(m.group(0)!), name: ProgrammeStationIndex.nameTokens(m.group(0)!).join(), orig: orig));
    }
    // stations: longest span first
    final taken = List<bool>.filled(raw.length, false);
    final spanStart = <int, (int, int)>{}; // start → (len, mention)
    for (var len = p.index.maxSpan; len >= 1; len--) {
      for (var i = 0; i + len <= raw.length; i++) {
        if (List.generate(len, (k) => taken[i + k]).any((x) => x)) continue;
        final toks = [for (var k = 0; k < len; k++) raw[i + k].name];
        if (toks.any((x) => x.isEmpty)) continue;
        // a lone number is never a station ("um 7")
        if (len == 1 && RegExp(r'^\d+$').hasMatch(toks.single)) continue;
        final hits = p.index.lookupTokens(toks);
        if (hits.isEmpty || mentions.length >= 5) continue;
        for (var k = 0; k < len; k++) {
          taken[i + k] = true;
        }
        spanStart[i] = (len, mentions.length);
        mentions.add(hits);
        mentionNames.add(len == 1 && hits.length == 1 ? hits.single.name : [for (var k = 0; k < len; k++) raw[i + k].orig].join(' '));
      }
    }
    t = [];
    for (var i = 0; i < raw.length; i++) {
      final span = spanStart[i];
      if (span != null) {
        t.add(_Tok('§st', mentionNames[span.$2], station: span.$2));
        i += span.$1 - 1;
        continue;
      }
      t.add(_Tok(raw[i].f, raw[i].orig));
    }
    // canonical names for single matches
    for (var m = 0; m < mentions.length; m++) {
      if (mentions[m].length == 1) mentionNames[m] = mentions[m].single.name;
    }
  }

  void _numbers() {
    final out = <_Tok>[];
    bool unitAt(int i) =>
        i < t.length && (_hourUnits.contains(t[i].f) || _minuteUnits.contains(t[i].f) || _dayUnits.contains(t[i].f));
    for (var i = 0; i < t.length; i++) {
      final f = t[i].f;
      String at(int k) => i + k < t.length ? t[i + k].f : '';
      // phrases → "N min"
      int? minutes;
      var len = 0;
      final lead = _articleOne.contains(f) ? 1 : 0;
      final h0 = at(lead);
      if ((h0 == 'halbe' || h0 == 'halben') && (at(lead + 1) == 'stunde')) {
        minutes = 30;
        len = lead + 2;
      } else if (f == 'half' && (at(1) == 'an' || at(1) == 'a') && at(2) == 'hour') {
        minutes = 30;
        len = 3;
      } else if (f == 'half' && at(1) == 'hour') {
        minutes = 30;
        len = 2;
      } else if ((f == 'anderthalb' || f == 'eineinhalb') && (at(1) == 'stunden' || at(1) == 'stunde')) {
        minutes = 90;
        len = 2;
      } else if (f == 'one' && at(1) == 'and' && at(2) == 'a' && at(3) == 'half' && (at(4) == 'hours' || at(4) == 'hour')) {
        minutes = 90;
        len = 5;
      } else if ((f == 'an' || f == 'a' || f == 'one') && at(1) == 'hour' && at(2) == 'and' && at(3) == 'a' && at(4) == 'half') {
        minutes = 90;
        len = 5;
      } else if (f == 'dreiviertelstunde' || (f == 'dreiviertel' && at(1) == 'stunde')) {
        minutes = 45;
        len = f == 'dreiviertel' ? 2 : 1;
      } else if (f == 'viertelstunde' || (f == 'viertel' && at(1) == 'stunde')) {
        minutes = 15;
        len = f == 'viertel' ? 2 : 1;
      } else if (f == 'quarter' && at(1) == 'of' && (at(2) == 'an' || at(2) == 'a') && at(3) == 'hour') {
        minutes = 15;
        len = 4;
      }
      if (minutes != null) {
        final orig = [for (var k = 0; k < len; k++) t[i + k].orig].join(' ');
        out
          ..add(_Tok('$minutes', orig))
          ..add(_Tok('min', ''));
        i += len - 1;
        continue;
      }
      if (_articleOne.contains(f) && unitAt(i + 1)) {
        out.add(_Tok('1', t[i].orig));
        continue;
      }
      final word = _numberWords[f];
      if (word != null) {
        // twenty one / forty five
        final next = _numberWords[at(1)];
        if ((word == 20 && next != null && next >= 1 && next <= 4) || (word == 40 && next == 5)) {
          out.add(_Tok('${word + next!}', '${t[i].orig} ${t[i + 1].orig}'));
          i++;
          continue;
        }
        out.add(_Tok('$word', t[i].orig));
        continue;
      }
      out.add(t[i]);
    }
    t = out;
  }

  // ---- clocks

  /// A clock at [i]: minutes after midnight, token count, whether it is a bare hour (no
  /// minutes words, no am/pm), whether am/pm was given.
  ({int min, int len, bool bare, bool ampm})? _clockAt(int i, {bool allowBare = false}) {
    if (i < 0 || i >= t.length || t[i].station >= 0) return null;
    final f = t[i].f;
    int? h, m;
    var len = 0;
    var bare = false;
    final hm = _hmTok.firstMatch(f);
    int? num(int k) => (k < t.length && t[k].isNum) ? t[k].n : null;
    if (hm != null) {
      h = int.parse(hm.group(1)!);
      m = int.parse(hm.group(2)!);
      len = 1;
    } else if (f == 'halb' && num(i + 1) != null) {
      h = num(i + 1)! - 1;
      m = 30;
      len = 2;
      bare = true;
    } else if (f == 'viertel' && _is(i + 1, 'nach') && num(i + 2) != null) {
      h = num(i + 2)!;
      m = 15;
      len = 3;
      bare = true;
    } else if (f == 'viertel' && _is(i + 1, 'vor') && num(i + 2) != null) {
      h = num(i + 2)! - 1;
      m = 45;
      len = 3;
      bare = true;
    } else if (f == 'dreiviertel' && num(i + 1) != null) {
      h = num(i + 1)! - 1;
      m = 45;
      len = 2;
      bare = true;
    } else if (f == 'viertel' && num(i + 1) != null) {
      h = num(i + 1)! - 1;
      m = 15;
      len = 2;
      bare = true;
    } else if (f == 'half' && _is(i + 1, 'past') && num(i + 2) != null) {
      h = num(i + 2)!;
      m = 30;
      len = 3;
      bare = true;
    } else if (f == 'quarter' && _is(i + 1, 'past') && num(i + 2) != null) {
      h = num(i + 2)!;
      m = 15;
      len = 3;
      bare = true;
    } else if (f == 'quarter' && _is(i + 1, 'to') && num(i + 2) != null) {
      h = num(i + 2)! - 1;
      m = 45;
      len = 3;
      bare = true;
    } else if (t[i].isNum && t[i].n <= 24) {
      h = t[i].n;
      if (_is(i + 1, 'uhr')) {
        final mm = num(i + 2);
        if (mm != null && mm < 60 && !_unitAt(i + 3)) {
          m = mm;
          len = 3;
        } else {
          m = 0;
          len = 2;
          bare = true;
        }
      } else if (_is(i + 1, 'o') && _is(i + 2, 'clock')) {
        m = 0;
        len = 3;
        bare = true;
      } else if (_is(i + 1, 'am|pm')) {
        m = 0;
        len = 1;
      } else if (allowBare) {
        m = 0;
        len = 1;
        bare = true;
      }
    }
    if (h == null || m == null || len == 0) return null;
    if (h < 0) h += 24;
    // am / pm (German "am" only when no day word follows: "um 7 am Montag")
    var ampm = false;
    if (_is(i + len, 'pm')) {
      if (h >= 1 && h <= 11) h += 12;
      len++;
      ampm = true;
      bare = false;
    } else if (_is(i + len, 'am') && !_isDayWordAt(i + len + 1)) {
      if (h == 12) h = 0;
      len++;
      ampm = true;
      bare = false;
    } else if (_is(i + len, 'uhr')) {
      len++;
    }
    if (h > 24 || m > 59) return null;
    return (min: (h % 24) * 60 + m, len: len, bare: bare, ampm: ampm);
  }

  bool _unitAt(int i) =>
      i < t.length && (_hourUnits.contains(t[i].f) || _minuteUnits.contains(t[i].f));

  bool _isDayWordAt(int i) =>
      i < t.length &&
      (_weekdayOf(t[i].f) > 0 ||
          _weekdayPart.hasMatch(t[i].f) ||
          const {'wochenende', 'weekend', 'morgen', 'heute', 'abend', 'nachmittag', 'vormittag'}.contains(t[i].f));

  // ---- results

  int? relativeSeconds;
  int? durationMin;
  int? stopMin;
  bool stopBare = false;
  (int, int)? window;
  int? startMin;
  bool startBare = false;
  bool startAmPm = false;
  DateTime? dayFrom;
  DateTime? dayTo;
  int weekday = 0; // a single weekday still to resolve
  bool weekdayNextWeek = false;
  (int, int)? dayPart;
  bool explicitToday = false;
  bool midnight = false;
  ScheduleRepeat? repeat;
  final List<int> repeatDays = [];
  bool pmQualifier = false;
  bool nightQualifier = false;

  void _scanRelativeAndDurations() {
    for (var i = 0; i < t.length; i++) {
      if (t[i].used) continue;
      // in N minutes / hours (not days)
      if (_is(i, 'in') && i + 2 < t.length && t[i + 1].isNum) {
        final unit = t[i + 2].f;
        if (_minuteUnits.contains(unit)) {
          relativeSeconds = t[i + 1].n * 60;
          _use(i, 3);
          continue;
        }
        if (_hourUnits.contains(unit)) {
          relativeSeconds = t[i + 1].n * 3600;
          _use(i, 3);
          continue;
        }
      }
      // für/for N unit; stop after N unit; stoppen nach N unit
      if (_is(i, 'fuer|for|after|nach') && i + 2 < t.length && t[i + 1].isNum && _unitAt(i + 2)) {
        if (_is(i, 'nach') && !(i > 0 && _is(i - 1, 'stoppen|stopp|aufhoeren|enden'))) {
          // "nach N Minuten" without a stop verb is not a duration
        } else {
          final n = t[i + 1].n;
          durationMin = _hourUnits.contains(t[i + 2].f) ? n * 60 : n;
          _use(i, 3);
          if (i > 0 && _is(i - 1, 'stop|stoppen|stopp')) _use(i - 1, 1);
          if (_is(i + 3, 'lang')) _use(i + 3, 1);
          continue;
        }
      }
      // N Stunden lang
      if (t[i].isNum && _unitAt(i + 1) && _is(i + 2, 'lang')) {
        final n = t[i].n;
        durationMin = _hourUnits.contains(t[i + 1].f) ? n * 60 : n;
        _use(i, 3);
      }
    }
  }

  void _scanWindowsAndStops() {
    for (var i = 0; i < t.length; i++) {
      if (t[i].used) continue;
      final opener = _is(i, 'zwischen|between|von|from');
      if (opener) {
        final a = _clockAt(i + 1, allowBare: true);
        if (a != null) {
          final j = i + 1 + a.len;
          if (_is(j, 'und|and|bis|to|until|till')) {
            final b = _clockAt(j + 1, allowBare: true);
            if (b != null) {
              var from = a.min, to = b.min;
              if (b.ampm == false && a.ampm && to < from && to + 720 > from) to += 720;
              window = (from, to);
              _use(i, j + 1 + b.len - i);
              continue;
            }
          }
        }
      }
      if (_is(i, 'bis|until|till')) {
        final c = _clockAt(i + 1, allowBare: true);
        if (c != null) {
          stopMin = c.min;
          stopBare = c.bare && !c.ampm;
          _use(i, 1 + c.len);
        }
      }
    }
  }

  void _scanDays() {
    for (var i = 0; i < t.length; i++) {
      if (t[i].used) continue;
      final f = t[i].f;
      // in den nächsten N Tagen / (in) the next N days / next N days
      if ((_is(i, 'naechsten|next')) && i + 2 < t.length && t[i + 1].isNum && _is(i + 2, 'tagen|tage|days')) {
        final n = t[i + 1].n.clamp(1, 14);
        dayFrom = today;
        dayTo = addDays(today, n - 1);
        var start = i;
        if (i >= 2 && _is(i - 1, 'den') && _is(i - 2, 'in')) start = i - 2;
        if (i >= 1 && _is(i - 1, 'the')) start = (i >= 2 && _is(i - 2, 'in')) ? i - 2 : i - 1;
        _use(start, i + 3 - start);
        continue;
      }
      if (_is(i, 'in') && i + 2 < t.length && t[i + 1].isNum && _is(i + 2, 'tagen|tage|days')) {
        dayFrom = dayTo = addDays(today, t[i + 1].n.clamp(0, 14));
        _use(i, 3);
        continue;
      }
      if (f == 'heute' || f == 'today') {
        dayFrom = dayTo = today;
        explicitToday = true;
        _use(i, 1);
        // heute Morgen = this morning
        if (_is(i + 1, 'morgen')) {
          dayPart = _morning;
          _use(i + 1, 1);
        }
        continue;
      }
      if (f == 'tonight') {
        dayFrom = dayTo = today;
        explicitToday = true;
        dayPart = _evening;
        pmQualifier = true;
        _use(i, 1);
        continue;
      }
      if (f == 'uebermorgen' || (f == 'day' && _is(i + 1, 'after') && _is(i + 2, 'tomorrow'))) {
        dayFrom = dayTo = addDays(today, 2);
        _use(i, f == 'day' ? 3 : 1);
        continue;
      }
      if (f == 'morgen' || f == 'tomorrow') {
        dayFrom = dayTo = addDays(today, 1);
        _use(i, 1);
        if (_is(i + 1, 'frueh')) {
          dayPart = _morning;
          _use(i + 1, 1);
        }
        continue;
      }
      if (f == 'mitternacht' || f == 'midnight') {
        midnight = true;
        _use(i, 1);
        if (i > 0 && _is(i - 1, 'um|at')) _use(i - 1, 1);
        continue;
      }
      // compound weekday + part (Mittwochmorgen, mittwochabend)
      final wp = _weekdayPart.firstMatch(f);
      if (wp != null) {
        weekday = _deWeekdays.indexOf(wp.group(1)!) + 1;
        dayPart = _dayPartOf(wp.group(2)!) ?? (wp.group(2) == 'morgen' ? _morning : null);
        _use(i, 1);
        if (i > 0 && _is(i - 1, 'am|on')) _use(i - 1, 1);
        continue;
      }
      // nächste Woche <Tag>, next week <day>
      if (_is(i, 'naechste|next') && _is(i + 1, 'woche|week') && i + 2 < t.length && _weekdayOf(t[i + 2].f) > 0) {
        weekday = _weekdayOf(t[i + 2].f);
        weekdayNextWeek = true;
        _use(i, 3);
        continue;
      }
      if (_is(i, 'diese|this') && _is(i + 1, 'woche|week')) {
        dayFrom = today;
        dayTo = addDays(today, 7 - today.weekday);
        _use(i, 2);
        continue;
      }
      if (_is(i, 'naechste|next|kommende') && _is(i + 1, 'woche|week')) {
        dayFrom = addDays(today, 8 - today.weekday);
        dayTo = addDays(dayFrom!, 6);
        _use(i, 2);
        continue;
      }
      if (_is(i, 'naechstes|next|kommendes') && _is(i + 1, 'wochenende|weekend')) {
        dayFrom = addDays(today, 13 - today.weekday);
        dayTo = addDays(today, 14 - today.weekday);
        _use(i, 2);
        continue;
      }
      if (f == 'wochenende' || f == 'weekend') {
        // "am Wochenende jeweils" / "jedes Wochenende" / "every weekend" are repeats
        if (_is(i + 1, 'jeweils') || _is(i - 1, 'jedes|every')) continue;
        dayFrom = today.weekday >= 6 ? today : addDays(today, 6 - today.weekday);
        dayTo = addDays(today, 7 - today.weekday);
        var start = i;
        if (_is(i - 1, 'am|dieses|this')) start = i - 1;
        if (_is(i - 1, 'the') && _is(i - 2, 'at|on')) start = i - 2;
        _use(start, i + 1 - start);
        continue;
      }
      final wd = _weekdayOf(f);
      if (wd > 0) {
        // part of a repeat ("jeden Montag und Mittwoch", "every Monday")?
        if (_inRepeatList(i)) continue;
        // "Montag bis Freitag" / "Monday to Friday" are weekdays repeats
        if (wd == 1 && _is(i + 1, 'bis|to') && _is(i + 2, 'freitag|friday')) continue;
        weekday = wd;
        _use(i, 1);
        if (i > 0 && _is(i - 1, 'am|on|naechsten|next|kommenden|this')) _use(i - 1, 1);
        if (i > 1 && _is(i - 1, 'naechsten|next') && _is(i - 2, 'am|on')) _use(i - 2, 1);
        continue;
      }
    }
  }

  bool _inRepeatList(int i) {
    // walk back over "und/and/," and weekday tokens to jeden/every
    var k = i - 1;
    while (k >= 0) {
      if (_weekdayOf(t[k].f) > 0 || _is(k, 'und|and')) {
        k--;
        continue;
      }
      return _is(k, 'jeden|every');
    }
    return false;
  }

  void _scanRepeats() {
    for (var i = 0; i < t.length; i++) {
      final f = t[i].f;
      if (f == 'taeglich' || f == 'daily' || (_is(i, 'jeden') && _is(i + 1, 'tag')) || (_is(i, 'every') && _is(i + 1, 'day'))) {
        repeat = ScheduleRepeat.daily;
        _use(i, (f == 'jeden' || f == 'every') ? 2 : 1);
        continue;
      }
      if (f == 'werktags' || f == 'weekdays' || (_is(i, 'jeden') && _is(i + 1, 'werktag')) || (_is(i, 'every') && _is(i + 1, 'weekday'))) {
        repeat = ScheduleRepeat.weekdays;
        _use(i, (f == 'jeden' || f == 'every') ? 2 : 1);
        continue;
      }
      if (_is(i, 'montag|monday') && _is(i + 1, 'bis|to') && _is(i + 2, 'freitag|friday')) {
        repeat = ScheduleRepeat.weekdays;
        _use(i, 3);
        continue;
      }
      if ((f == 'wochenende' && _is(i + 1, 'jeweils')) ||
          (_is(i, 'jedes|every') && _is(i + 1, 'wochenende|weekend')) ||
          f == 'weekends') {
        repeat = ScheduleRepeat.weekends;
        if (f == 'wochenende') {
          _use(i, 2);
          if (_is(i - 1, 'am')) _use(i - 1, 1);
        } else {
          _use(i, f == 'weekends' ? 1 : 2);
        }
        continue;
      }
      // jeden Montag (und Mittwoch), every Monday (and Wednesday), montags (und mittwochs)
      final plural = _pluralWeekdayOf(f);
      if ((_is(i, 'jeden|every') && i + 1 < t.length && _weekdayOf(t[i + 1].f) > 0) || plural > 0) {
        final days = <int>[];
        var k = plural > 0 ? i : i + 1;
        final from = i;
        while (k < t.length) {
          final d = _weekdayOf(t[k].f) > 0 ? _weekdayOf(t[k].f) : _pluralWeekdayOf(t[k].f);
          if (d > 0) {
            if (!days.contains(d)) days.add(d);
            k++;
            continue;
          }
          if (_is(k, 'und|and') && k + 1 < t.length && (_weekdayOf(t[k + 1].f) > 0 || _pluralWeekdayOf(t[k + 1].f) > 0)) {
            k++;
            continue;
          }
          break;
        }
        if (days.isEmpty) continue;
        days.sort();
        if (_listEq(days, const [6, 7])) {
          repeat = ScheduleRepeat.weekends;
        } else if (_listEq(days, const [1, 2, 3, 4, 5])) {
          repeat = ScheduleRepeat.weekdays;
        } else {
          repeat = ScheduleRepeat.weekly;
          repeatDays
            ..clear()
            ..addAll(days);
        }
        var start = from;
        if (_is(from - 1, 'on')) start = from - 1;
        _use(start, k - start);
        i = k - 1;
      }
    }
  }

  static bool _listEq(List<int> a, List<int> b) =>
      a.length == b.length && [for (var i = 0; i < a.length; i++) a[i] == b[i]].every((x) => x);

  void _scanClock() {
    for (var i = 0; i < t.length; i++) {
      if (t[i].used) continue;
      final afterPrep = i > 0 && _is(i - 1, 'um|at|gegen|ab') && !t[i - 1].used;
      final c = _clockAt(i, allowBare: afterPrep);
      if (c == null) continue;
      startMin ??= c.min;
      startBare = c.bare && !c.ampm;
      startAmPm = c.ampm;
      _use(afterPrep ? i - 1 : i, c.len + (afterPrep ? 1 : 0));
      break;
    }
  }

  void _scanDayParts() {
    for (var i = 0; i < t.length; i++) {
      final f = t[i].f;
      if (_pmWords.contains(f)) pmQualifier = true;
      if (f == 'nachts' || f == 'nacht' || f == 'night') nightQualifier = true;
      if (f == 'morning' && _is(i - 1, 'the') && _is(i - 2, 'in')) _use(i - 2, 2);
      if (f == 'evening' && _is(i - 1, 'the') && _is(i - 2, 'in')) _use(i - 2, 2);
      if (t[i].used) continue;
      final part = _dayPartOf(f);
      if (part != null) {
        dayPart ??= part;
        _use(i, 1);
        if (_is(i - 1, 'in') && _is(i, 'nacht')) _use(i - 1, 1);
        if (_is(i - 1, 'der') && _is(i - 2, 'in') && _is(i, 'nacht')) _use(i - 2, 2);
      }
    }
  }

  bool _hasAny(Set<String> words) => t.any((x) => words.contains(x.f));

  ProgrammeIntentKind _intent({required bool hasTime, required bool hasDay, required bool hasGenre}) {
    final s = t.map((x) => x.f).toList();
    final joined = ' ${s.join(' ')} ';
    final hasScheduleNoun = t.any((x) => _scheduleNouns.contains(x.f) || x.f.endsWith('starts'));
    if ((_hasAny(const {'zeig', 'zeige', 'liste', 'list', 'show', 'welche', 'which'}) &&
            _hasAny(const {'starts', 'termine', 'zeitplaene', 'schedules', 'scheduled', 'geplant', 'geplanten'})) ||
        joined.contains(' what s scheduled ') ||
        joined.contains(' whats scheduled ') ||
        joined.contains(' what is scheduled ') ||
        joined.contains(' was ist geplant ')) {
      return ProgrammeIntentKind.listSchedules;
    }
    if (_hasAny(_deleteVerbs) && hasScheduleNoun) return ProgrammeIntentKind.deleteSchedule;
    if (_hasAny(_modifyVerbs) && hasScheduleNoun) return ProgrammeIntentKind.modifySchedule;
    final hasStation = mentions.isNotEmpty;
    final searchTrigger = _hasAny(_searchTriggers) ||
        t.any((x) => x.f.endsWith('sendungen') || x.f.endsWith('sendung') || x.f.endsWith('programme')) ||
        joined.contains(' what s on ') ||
        joined.contains(' whats on ');
    final startish = hasTime || repeat != null || relativeSeconds != null || midnight;
    final startVerb = _hasAny(_startVerbs);
    final question = text.contains('?') || _hasAny(const {'was', 'what', 'wann', 'when', 'gibt', 'any'});
    if (searchTrigger && !(startVerb && startish && !question)) {
      if (hasStation || hasDay || hasGenre || window != null || dayPart != null) {
        return ProgrammeIntentKind.searchProgrammes;
      }
      return ProgrammeIntentKind.unclear;
    }
    if (startVerb && startish) return ProgrammeIntentKind.scheduleStart;
    if (hasStation && startish && !question) return ProgrammeIntentKind.scheduleStart;
    if ((hasGenre || hasStation) && (hasDay || dayPart != null || window != null)) {
      return ProgrammeIntentKind.searchProgrammes;
    }
    return ProgrammeIntentKind.unclear;
  }

  List<String> _keywords() {
    final out = <String>[];
    for (final x in t) {
      if (x.used || x.station >= 0 || x.isNum || x.orig.isEmpty) continue;
      var f = x.f;
      var orig = x.orig;
      if (_stopWords.contains(f) || _startVerbs.contains(f) || _modifyVerbs.contains(f) || _deleteVerbs.contains(f)) continue;
      if (_dayPartOf(f) != null || _weekdayOf(f) > 0 || _pluralWeekdayOf(f) > 0 || _numberWords.containsKey(f)) continue;
      for (final suffix in const ['sendungen', 'sendung', 'programme', 'programm']) {
        if (f.length > suffix.length + 2 && f.endsWith(suffix)) {
          final cut = orig.length - suffix.length;
          orig = orig.substring(0, cut);
          f = f.substring(0, f.length - suffix.length);
          if (f.endsWith('s') && f.length > 4) {
            f = f.substring(0, f.length - 1);
            orig = orig.substring(0, orig.length - 1);
          }
          break;
        }
      }
      if (f.length < 2) continue;
      if (!out.any((k) => _aeFold(k.toLowerCase()) == f)) out.add(orig);
      final twin = _keywordTwins[f] ?? _keywordTwins[_stem(f)];
      if (twin != null && !out.any((k) => k.toLowerCase() == twin.toLowerCase())) out.add(twin);
      if (out.length >= 8) break;
    }
    return out.take(8).toList();
  }

  static String _stem(String f) {
    for (final e in const ['en', 'er', 'es', 'e', 's', 'n']) {
      if (f.length > e.length + 3 && f.endsWith(e)) return f.substring(0, f.length - e.length);
    }
    return f;
  }

  List<String> _genres(List<String> keywords) {
    final out = <String>[];
    for (final k in keywords) {
      final folded = foldForMatch(k);
      for (final e in p.registry.labelKeywords.entries) {
        if (e.value.any((lk) => lk.length >= 3 && (folded.contains(lk) || (folded.length >= 4 && lk.startsWith(folded))))) {
          if (!out.contains(e.key) && programmeGenres.contains(e.key)) out.add(e.key);
        }
      }
    }
    return out.take(5).toList();
  }

  String? _unknownStationName() {
    // a capitalised span after start/spiel/play up to the next used (time/day) word
    for (var i = 0; i < t.length; i++) {
      if (!_startVerbs.contains(t[i].f)) continue;
      final parts = <String>[];
      for (var k = i + 1; k < t.length; k++) {
        final x = t[k];
        if (x.used || x.isNum || x.orig.isEmpty) break;
        final c = x.orig.codeUnitAt(0);
        final upper = x.orig[0] != x.orig[0].toLowerCase() || (c >= 0x30 && c <= 0x39);
        if (!upper) break;
        parts.add(x.orig);
        if (parts.length >= 5) break;
      }
      if (parts.isNotEmpty) return parts.join(' ');
    }
    return null;
  }

  String? _whenText() {
    if (whenIdx.isEmpty) return null;
    final idx = whenIdx.toSet().toList()..sort();
    final s = [for (final i in idx) t[i].orig].where((x) => x.isNotEmpty).join(' ');
    return s.isEmpty ? null : cleanLabelText(s, maxLength: 120);
  }

  ParsedProgrammeRequest run() {
    _tokenize();
    _numbers();
    _scanRelativeAndDurations();
    _scanRepeats();
    _scanWindowsAndStops();
    _scanDays();
    _scanClock();
    _scanDayParts();
    if (midnight) startMin ??= 0;

    final keywordsAll = _keywords();
    final genresAll = _genres(keywordsAll);
    final hasTime = startMin != null;
    final hasDay = dayFrom != null || weekday > 0;
    var kind = _intent(hasTime: hasTime, hasDay: hasDay, hasGenre: genresAll.isNotEmpty);
    if (whenOnly) {
      // cross-check of the AI's when_text: only the days and times matter
      kind = hasTime || relativeSeconds != null || repeat != null
          ? ProgrammeIntentKind.scheduleStart
          : ProgrammeIntentKind.searchProgrammes;
    }
    if (kind == ProgrammeIntentKind.unclear) {
      return ParsedProgrammeRequest(intent: const ProgrammeIntent(intent: ProgrammeIntentKind.unclear));
    }

    // weekday → date: next occurrence; today only while the asked time / window is ahead
    if (weekday > 0) {
      DateTime d;
      if (weekdayNextWeek) {
        d = addDays(today, 8 - today.weekday + weekday - 1);
      } else {
        final delta = (weekday - today.weekday) % 7;
        d = addDays(today, delta);
        if (delta == 0) {
          final w = localWall(now, zone);
          final nowMin = w.hour * 60 + w.minute;
          final endMin = startMin ?? window?.$2 ?? dayPart?.$2;
          final crossesMidnight = (window ?? dayPart) != null && (window ?? dayPart)!.$2 < (window ?? dayPart)!.$1;
          if (endMin != null && !crossesMidnight && endMin <= nowMin) d = addDays(d, 7);
        }
      }
      dayFrom = dayTo = d;
    }

    final search = kind == ProgrammeIntentKind.searchProgrammes;
    final start = kind == ProgrammeIntentKind.scheduleStart;
    int? timeFrom, timeTo;
    if (search) {
      final win = window ?? dayPart;
      if (win != null) {
        timeFrom = win.$1;
        timeTo = win.$2;
        if (win.$2 < win.$1 && dayFrom != null) dayTo = addDays(dayFrom!, 1);
      } else if (startMin != null) {
        timeFrom = startMin;
      }
    } else {
      var s = startMin;
      if (s != null && !startAmPm && startBare) {
        final h = s ~/ 60;
        if (h >= 1 && h <= 11 && (pmQualifier || (nightQualifier && h >= 8))) s += 720;
        if (pmQualifier || (nightQualifier && h >= 8)) startBare = false;
      } else if (s != null && !startAmPm && (pmQualifier || nightQualifier)) {
        final h = s ~/ 60;
        if (h >= 1 && h <= 11 && (pmQualifier || h >= 8)) s += 720;
      }
      timeFrom = s;
      if (stopMin != null && s != null) {
        var stop = stopMin!;
        if (stopBare && stop < 13 * 60) {
          // the first of H:MM and (H+12):MM after the start
          var cand = stop;
          if (cand <= s) cand += 720;
          if (cand <= s) cand += 720;
          stop = cand % 1440;
        }
        var d = stop - s;
        if (d <= 0) d += 1440;
        durationMin ??= d;
      }
      if (relativeSeconds != null) {
        final at = now + relativeSeconds!;
        final w = localWall(at, zone);
        timeFrom = w.hour * 60 + w.minute;
        dayFrom = dayTo = DateTime.utc(w.year, w.month, w.day);
      }
    }

    List<String>? stations;
    if (mentions.isNotEmpty) {
      stations = List.of(mentionNames);
    } else if (start) {
      final unknown = _unknownStationName();
      if (unknown != null) {
        stations = [unknown];
        mentions.add(const []);
      }
    }
    final when = _whenText();
    String? ref;
    if (kind == ProgrammeIntentKind.deleteSchedule || kind == ProgrammeIntentKind.modifySchedule) {
      ref = stations?.join(', ') ?? when;
    }
    final intent = ProgrammeIntent(
      intent: kind,
      stations: stations,
      dayFrom: dayFrom == null ? null : formatIntentDay(dayFrom!),
      dayTo: (dayTo ?? dayFrom) == null ? null : formatIntentDay((dayTo ?? dayFrom)!),
      timeFrom: timeFrom == null ? null : formatIntentTime(timeFrom),
      timeTo: timeTo == null ? null : formatIntentTime(timeTo),
      durationMin: search || (durationMin ?? 0) > maxScheduleDurationMin || (durationMin ?? 1) < 1 ? null : durationMin,
      repeat: start ? (repeat ?? ScheduleRepeat.once) : (kind == ProgrammeIntentKind.modifySchedule ? repeat : null),
      weekdays: repeat == ScheduleRepeat.weekly ? [for (final d in repeatDays) programmeWeekdayWire[d - 1]] : null,
      keywords: search && keywordsAll.isNotEmpty ? keywordsAll : null,
      genres: search && genresAll.isNotEmpty ? genresAll : null,
      scheduleRef: ref,
      whenText: when,
    );
    return ParsedProgrammeRequest(
      intent: intent,
      relativeStartUtc: relativeSeconds == null ? null : now + relativeSeconds!,
      bareHour: startBare && relativeSeconds == null,
      mentions: mentions,
      durationTooLong: !search && (durationMin ?? 0) > maxScheduleDurationMin,
    );
  }
}

// ---------------------------------------------------------------- resolver

/// A request resolved to absolute local days/times (SPEC §7: "code resolves everything").
class ResolvedProgrammeRequest {
  ResolvedProgrammeRequest({
    required this.intent,
    this.stationNames = const [],
    this.stationMatches = const [],
    this.dayFrom,
    this.dayTo,
    this.timeFrom,
    this.timeTo,
    this.durationMin,
    this.repeat,
    this.weekdays = const [],
    this.keywords = const [],
    this.genres = const [],
    this.scheduleRef,
    this.whenText,
    this.startUtc,
    Set<String>? assumed,
    this.error,
  }) : assumed = assumed ?? {};

  final ProgrammeIntentKind intent;
  final List<String> stationNames;

  /// Per mentioned station: candidates (several → pick chips, none → unknown).
  final List<List<KnownStation>> stationMatches;
  final DateTime? dayFrom;
  final DateTime? dayTo;

  /// Minutes after local midnight.
  final int? timeFrom;
  final int? timeTo;
  final int? durationMin;
  final ScheduleRepeat? repeat;

  /// ISO weekdays (weekly).
  final List<int> weekdays;
  final List<String> keywords;
  final List<String> genres;
  final String? scheduleRef;
  final String? whenText;

  /// First start (schedule_start).
  final int? startUtc;

  /// Fields the resolver had to guess ("assumed" in the card).
  final Set<String> assumed;

  /// Validation problem ("time is in the past", "longer than 12 hours"); the app opens the
  /// editor prefilled.
  final String? error;

  /// Station keys after resolution: null when no station was named.
  List<String>? get stationKeys =>
      stationMatches.isEmpty ? null : [for (final m in stationMatches) for (final s in m) s.key];

  bool get ambiguousStation => stationMatches.any((m) => m.length > 1);
}

/// Resolves [intent] (from the AI or the rule parser) against the clock and the stations.
/// [parsed] adds what only the text tells (relative starts, bare hours, mentions).
ResolvedProgrammeRequest resolveProgrammeIntent(
  ProgrammeIntent intent, {
  required int now,
  required LocalZone zone,
  required ProgrammeStationIndex index,
  ParsedProgrammeRequest? parsed,
  ProgrammeRuleParser? crossCheck,
}) {
  final today = localDayOf(now, zone);
  final matches = parsed?.mentions.isNotEmpty == true
      ? parsed!.mentions
      : [for (final n in intent.stations ?? const <String>[]) index.lookup(n)];
  var dayFrom = parseIntentDay(intent.dayFrom);
  var dayTo = parseIntentDay(intent.dayTo);
  var timeFrom = parseIntentTime(intent.timeFrom);
  var timeTo = parseIntentTime(intent.timeTo);
  var duration = intent.durationMin;
  final assumed = <String>{};
  String? error;
  int? startUtc;
  final weekdays = [
    for (final w in intent.weekdays ?? const <String>[])
      if (programmeWeekdayWire.contains(w)) programmeWeekdayWire.indexOf(w) + 1,
  ]..sort();
  var repeat = intent.repeat;

  // range sanity: day_to ≥ day_from, at most 14 days
  if (dayFrom != null && dayTo != null) {
    if (dayTo.isBefore(dayFrom)) dayTo = dayFrom;
    if (dayTo.difference(dayFrom).inDays > 13) dayTo = dayFrom.add(const Duration(days: 13));
  }

  if (intent.intent == ProgrammeIntentKind.scheduleStart) {
    repeat ??= ScheduleRepeat.once;
    if (duration == null && timeFrom != null && timeTo != null) {
      var d = timeTo - timeFrom;
      if (d <= 0) d += 1440;
      duration = d;
    }
    if ((duration != null && duration > maxScheduleDurationMin) || parsed?.durationTooLong == true) {
      error = 'longer than 12 hours';
    }
    if (parsed?.relativeStartUtc != null) {
      startUtc = parsed!.relativeStartUtc;
    } else if (timeFrom != null) {
      final h = timeFrom ~/ 60, m = timeFrom % 60;
      if (repeat != ScheduleRepeat.once) {
        final rule = ScheduleRule.repeating(repeat, h, m, daysOfWeek: weekdays, zone: zone);
        final first = rule.isValid ? rule.nextAfter(now + 59, zone) : 0;
        if (first > 0) {
          startUtc = first;
          dayFrom = localDayOf(first, zone);
          dayTo = null;
        } else {
          error = 'no repeat day';
        }
      } else {
        DateTime day;
        if (dayFrom != null) {
          day = dayFrom;
        } else {
          day = today;
          if (localWallToEpoch(day.year, day.month, day.day, h, m, zone) <= now + 59) day = today.add(const Duration(days: 1));
        }
        var t = localWallToEpoch(day.year, day.month, day.day, h, m, zone);
        final bare = parsed?.bareHour ?? true;
        if (t <= now + 59 && day == today && bare && h >= 1 && h <= 11) {
          final pm = localWallToEpoch(day.year, day.month, day.day, h + 12, m, zone);
          if (pm > now + 59) {
            t = pm;
            timeFrom = timeFrom + 720;
            assumed.add('time_from');
          }
        }
        if (t <= now + 59) error ??= 'time is in the past';
        // spring-forward gap: fires at the first valid minute after it
        final w = localWall(t, zone);
        if (w.hour * 60 + w.minute != timeFrom) assumed.add('time_from');
        startUtc = t;
        dayFrom = dayTo = day;
      }
    }
    if (duration != null && timeFrom != null) timeTo = (timeFrom + duration) % 1440;
  } else if (intent.intent == ProgrammeIntentKind.searchProgrammes) {
    if (dayFrom != null && dayTo == null) dayTo = dayFrom;
  }

  // cross-check the AI's when_text with the rule parser
  if (crossCheck != null && parsed == null && intent.whenText != null && intent.intent != ProgrammeIntentKind.unclear) {
    final check = crossCheck.parseWhen(intent.whenText!, now: now, zone: zone).intent;
    if (check.dayFrom != null &&
        intent.dayFrom != null &&
        check.dayFrom != intent.dayFrom &&
        (intent.repeat == null || intent.repeat == ScheduleRepeat.once)) {
      assumed.add('day_from');
    }
    if (check.timeFrom != null && intent.timeFrom != null && check.timeFrom != intent.timeFrom) {
      assumed.add('time_from');
    }
  }

  return ResolvedProgrammeRequest(
    intent: intent.intent,
    stationNames: intent.stations ?? const [],
    stationMatches: matches,
    dayFrom: dayFrom,
    dayTo: dayTo,
    timeFrom: timeFrom,
    timeTo: timeTo,
    durationMin: duration,
    repeat: intent.intent == ProgrammeIntentKind.scheduleStart || intent.intent == ProgrammeIntentKind.modifySchedule
        ? repeat
        : null,
    weekdays: weekdays,
    keywords: intent.keywords ?? const [],
    genres: intent.genres ?? const [],
    scheduleRef: intent.scheduleRef,
    whenText: intent.whenText,
    startUtc: startUtc,
    assumed: assumed,
    error: error,
  );
}
