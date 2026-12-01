/// Curated radio categories with tag normalization and diacritic folding.
enum RadioCategory {
  all('all', 'All'),
  news('news', 'News'),
  jazz('jazz', 'Jazz'),
  rock('rock', 'Rock'),
  pop('pop', 'Pop'),
  classical('classical', 'Classical'),
  electronic('electronic', 'Electronic'),
  chill('chill', 'Chill & Lo-Fi'),
  hiphop('hiphop', 'Hip-Hop & Soul'),
  blues('blues', 'Blues'),
  metal('metal', 'Metal'),
  folk('folk', 'Folk & Country'),
  world('world', 'World & Latin'),
  talk('talk', 'Talk & Culture'),
  sports('sports', 'Sports');

  const RadioCategory(this.id, this.labelKey);

  final String id;

  /// English i18n key for this category.
  final String labelKey;

  int get bit => this == RadioCategory.all ? 0 : (1 << (index - 1));

  static RadioCategory fromId(String? id) {
    for (final c in values) {
      if (c.id == id) return c;
    }
    return RadioCategory.all;
  }
}

/// Maps normalized tag tokens/substrings to [RadioCategory] bitmasks.
const Map<RadioCategory, List<String>> _categoryKeywords = {
  RadioCategory.news: [
    'news',
    'nachrichten',
    'info',
    'information',
    'actualite',
    'noticias',
    'notizie',
    'nieuws',
    'wiadomosci',
    'public radio',
    'npr',
    'bbc',
    'dlf',
    'deutschlandfunk',
    'breaking',
    'current affairs',
    'journal',
  ],
  RadioCategory.jazz: [
    'jazz',
    'smooth jazz',
    'bebop',
    'swing',
    'bossa',
    'fusion',
    'nu-jazz',
    'acid jazz',
    'big band',
    'dixieland',
  ],
  RadioCategory.rock: [
    'rock',
    'indie',
    'alternative',
    'punk',
    'grunge',
    'classic rock',
    'hard rock',
    'prog',
    'britpop',
    'garage',
    'post-rock',
    'shoegaze',
  ],
  RadioCategory.pop: [
    'pop',
    'top 40',
    'top40',
    'charts',
    'hits',
    'adult contemporary',
    'mainstream',
    '80s',
    '90s',
    '00s',
    'oldies',
    'disco',
  ],
  RadioCategory.classical: [
    'classical',
    'classic',
    'klassik',
    'classique',
    'clasica',
    'classica',
    'opera',
    'symphony',
    'baroque',
    'orchestra',
    'chamber',
    'piano',
    'violin',
    'choral',
  ],
  RadioCategory.electronic: [
    'electronic',
    'electro',
    'techno',
    'house',
    'trance',
    'edm',
    'dance',
    'club',
    'dnb',
    'drum and bass',
    'drum & bass',
    'dubstep',
    'synthwave',
    'minimal',
    'psytrance',
    'deep house',
    'idm',
    'breakbeat',
  ],
  RadioCategory.chill: [
    'chill',
    'lofi',
    'lo-fi',
    'ambient',
    'lounge',
    'downtempo',
    'relax',
    'meditation',
    'sleep',
    'study',
    'easy listening',
    'new age',
    'trip hop',
    'triphop',
    'spa',
  ],
  RadioCategory.hiphop: [
    'hiphop',
    'hip-hop',
    'hip hop',
    'rap',
    'rnb',
    'r&b',
    'soul',
    'funk',
    'urban',
    'motown',
    'groove',
    'trap',
    'neo-soul',
  ],
  RadioCategory.blues: [
    'blues',
    'rhythm and blues',
    'delta blues',
    'chicago blues',
    'boogie',
  ],
  RadioCategory.metal: [
    'metal',
    'heavy metal',
    'death metal',
    'black metal',
    'thrash',
    'doom',
    'metalcore',
    'hardcore',
  ],
  RadioCategory.folk: [
    'folk',
    'country',
    'americana',
    'bluegrass',
    'acoustic',
    'singer-songwriter',
    'schlager',
    'volksmusik',
    'chanson',
    'celtic',
  ],
  RadioCategory.world: [
    'world',
    'latin',
    'salsa',
    'reggae',
    'dub',
    'ska',
    'afrobeat',
    'africa',
    'arabic',
    'oriental',
    'bollywood',
    'indian',
    'kpop',
    'k-pop',
    'jpop',
    'j-pop',
    'flamenco',
    'fado',
    'cumbia',
    'samba',
    'tango',
    'mpb',
    'balkan',
    'greek',
    'turkish',
    'tropical',
    'caribbean',
  ],
  RadioCategory.talk: [
    'talk',
    'culture',
    'kultur',
    'podcast',
    'comedy',
    'spoken',
    'speech',
    'education',
    'science',
    'documentary',
    'audiobook',
    'literature',
    'interview',
    'debate',
    'community',
  ],
  RadioCategory.sports: [
    'sport',
    'sports',
    'football',
    'soccer',
    'basketball',
    'baseball',
    'hockey',
    'tennis',
    'f1',
    'racing',
  ],
};

/// Compute the category bitmask from raw tags and optional station name.
int computeCategoryMask(List<String> tags, {String name = ''}) {
  var mask = 0;
  final normalizedTags = [
    for (final t in tags) normalizeSearchText(t),
  ].where((t) => t.isNotEmpty).toList();
  final foldedName = normalizeSearchText(name);

  for (final entry in _categoryKeywords.entries) {
    final cat = entry.key;
    final keywords = entry.value;
    var matched = false;
    for (final tag in normalizedTags) {
      for (final kw in keywords) {
        // Avoid matching "classic rock" as "classical".
        if (cat == RadioCategory.classical &&
            kw == 'classic' &&
            (tag.contains('rock') || tag.contains('hits') || tag.contains('pop'))) {
          continue;
        }
        if (tag == kw ||
            tag.contains(' $kw') ||
            tag.startsWith('$kw ') ||
            (kw.length >= 4 && tag.contains(kw))) {
          matched = true;
          break;
        }
      }
      if (matched) break;
    }
    if (!matched && foldedName.isNotEmpty) {
      for (final kw in keywords) {
        if (kw.length >= 4 &&
            !(cat == RadioCategory.classical && kw == 'classic') &&
            foldedName.contains(kw)) {
          matched = true;
          break;
        }
      }
    }
    if (matched) mask |= cat.bit;
  }
  return mask;
}

/// Lowercases and folds common Latin accents/diacritics for reliable search.
String normalizeSearchText(String input) {
  if (input.isEmpty) return '';
  final lower = input.toLowerCase();
  final buf = StringBuffer();
  for (var i = 0; i < lower.length; i++) {
    final ch = lower[i];
    buf.write(_diacriticMap[ch] ?? ch);
  }
  return buf.toString().trim();
}

const Map<String, String> _diacriticMap = {
  'á': 'a', 'à': 'a', 'â': 'a', 'ä': 'a', 'ã': 'a', 'å': 'a', 'ā': 'a', 'ą': 'a',
  'é': 'e', 'è': 'e', 'ê': 'e', 'ë': 'e', 'ē': 'e', 'ę': 'e', 'ě': 'e',
  'í': 'i', 'ì': 'i', 'î': 'i', 'ï': 'i', 'ī': 'i',
  'ó': 'o', 'ò': 'o', 'ô': 'o', 'ö': 'o', 'õ': 'o', 'ø': 'o', 'ō': 'o',
  'ú': 'u', 'ù': 'u', 'û': 'u', 'ü': 'u', 'ū': 'u', 'ů': 'u',
  'ñ': 'n', 'ń': 'n', 'ň': 'n',
  'ç': 'c', 'ć': 'c', 'č': 'c',
  'ś': 's', 'š': 's', 'ş': 's', 'ß': 'ss',
  'ź': 'z', 'ż': 'z', 'ž': 'z',
  'ł': 'l', 'ý': 'y', 'ÿ': 'y', 'ř': 'r', 'ť': 't', 'ď': 'd', 'đ': 'd',
  'ğ': 'g', 'ı': 'i',
};
