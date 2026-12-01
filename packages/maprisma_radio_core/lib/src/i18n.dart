import 'package:maprisma_core_kit/i18n.dart';

import 'translations_generated.dart';

final _i18n = MaprismaI18n(catalogs: catalogs);

/// Supported interface languages in Maprisma order.
Map<String, String> get languageNames => maprismaLanguageNames;

/// Active 2-letter language code (`en`, `de`, `fr`, `es`, `it`, `pt`, `nl`, `pl`).
String get currentLanguage => _i18n.currentLanguage;

/// Configure active language (`null` or `'auto'` follows system locale).
String configureLanguage(String? setting) {
  _i18n.setLanguage(setting);
  return _i18n.currentLanguage;
}

/// Translate an English interface string.
String tr(String key) => _i18n.tr(key);

/// Translate an English template with positional placeholders `{0}`, `{1}`, ...
String trf(String key, List<Object?> args) => _i18n.trf(key, args);
