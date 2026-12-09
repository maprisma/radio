//! The bar's texts in the app's 8 languages (shared with translations/*.json).
//! The language and lookup are maprisma-kit-applet's `i18n`; the catalogs are the app's.
use maprisma_kit_applet::i18n::Catalogs;
pub use maprisma_kit_applet::i18n::{LANGUAGES, fill, resolve};

static TEXTS: Catalogs = Catalogs::new([
    include_str!("../../translations/en.json"),
    include_str!("../../translations/de.json"),
    include_str!("../../translations/fr.json"),
    include_str!("../../translations/es.json"),
    include_str!("../../translations/it.json"),
    include_str!("../../translations/pt.json"),
    include_str!("../../translations/nl.json"),
    include_str!("../../translations/pl.json"),
]);

/// Shows the language `setting` means from now on (`auto`: LC_ALL, LC_MESSAGES, LANG).
pub fn set_language(setting: &str) {
    TEXTS.set_language(setting);
}

pub fn current() -> &'static str {
    TEXTS.current()
}

pub fn tr_in(i: usize, english: &str) -> String {
    TEXTS.tr_in(i, english)
}

pub fn tr(english: &str) -> String {
    TEXTS.tr(english)
}

/// Fills `{0}`, `{1}`, … in one pass, so a value that contains `{1}` is never expanded again.
pub fn trf(english: &str, values: &[&str]) -> String {
    TEXTS.trf(english, values)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fill_is_single_pass() {
        assert_eq!(fill("Playing: {0} — {1}", &["A {1} B", "T"]), "Playing: A {1} B — T");
        assert_eq!(fill("{1}/{0}/{2}/{x}/{", &["a", "b"]), "b/a/{2}/{x}/{");
        assert_eq!(fill("{0}", &["{0}{0}"]), "{0}{0}");
    }

    #[test]
    fn languages() {
        let none = [None, None, None];
        assert_eq!(resolve("de", &none), 1);
        assert_eq!(resolve("auto", &[None, None, Some("fr_FR.UTF-8".into())]), 2);
        assert_eq!(resolve("auto", &[Some(String::new()), Some("pl_PL".into()), Some("de_DE".into())]), 7);
        assert_eq!(resolve("auto", &[None, None, Some("ja_JP.UTF-8".into())]), 0);
        assert_eq!(resolve("auto", &none), 0);
    }

    #[test]
    fn bar_texts_are_translated() {
        for key in crate::state::TEXTS {
            for (i, code) in LANGUAGES.iter().enumerate().skip(1) {
                assert_ne!(tr_in(i, key), *key, "{code}: {key}");
            }
        }
    }
}
