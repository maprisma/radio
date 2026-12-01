//! The bar's texts in the app's 8 languages (shared with translations/*.json).
use std::collections::HashMap;
use std::sync::LazyLock;
use std::sync::atomic::{AtomicUsize, Ordering};

pub const LANGUAGES: [&str; 8] = ["en", "de", "fr", "es", "it", "pt", "nl", "pl"];

static SOURCES: [&str; 8] = [
    include_str!("../../translations/en.json"),
    include_str!("../../translations/de.json"),
    include_str!("../../translations/fr.json"),
    include_str!("../../translations/es.json"),
    include_str!("../../translations/it.json"),
    include_str!("../../translations/pt.json"),
    include_str!("../../translations/nl.json"),
    include_str!("../../translations/pl.json"),
];

static CATALOGS: LazyLock<Vec<HashMap<String, String>>> =
    LazyLock::new(|| SOURCES.iter().map(|s| serde_json::from_str(s).unwrap_or_default()).collect());

static CURRENT: AtomicUsize = AtomicUsize::new(0);

pub fn resolve(setting: &str, env: &[Option<String>; 3]) -> usize {
    if let Some(i) = LANGUAGES.iter().position(|l| *l == setting) {
        return i;
    }
    let locale = env.iter().flatten().find(|v| !v.is_empty()).map(String::as_str).unwrap_or("en");
    let code = locale.split(['_', '.', '@', '-', ' ']).next().unwrap_or("en").to_lowercase();
    LANGUAGES.iter().position(|l| *l == code).unwrap_or(0)
}

pub fn set_language(setting: &str) {
    let env = ["LC_ALL", "LC_MESSAGES", "LANG"].map(|k| std::env::var(k).ok());
    CURRENT.store(resolve(setting, &env), Ordering::Relaxed);
}

pub fn current() -> &'static str {
    LANGUAGES[CURRENT.load(Ordering::Relaxed)]
}

pub fn tr_in(i: usize, english: &str) -> String {
    CATALOGS.get(i).and_then(|c| c.get(english)).cloned().unwrap_or_else(|| english.to_string())
}

pub fn tr(english: &str) -> String {
    tr_in(CURRENT.load(Ordering::Relaxed), english)
}

/// Fills `{0}`, `{1}`, … in one pass, so a value that contains `{1}` is never expanded again.
pub fn trf(english: &str, values: &[&str]) -> String {
    fill(&tr(english), values)
}

fn fill(template: &str, values: &[&str]) -> String {
    let mut out = String::with_capacity(template.len());
    let mut rest = template;
    while let Some(start) = rest.find('{') {
        out.push_str(&rest[..start]);
        let after = &rest[start + 1..];
        let slot = after
            .find('}')
            .and_then(|end| after[..end].parse::<usize>().ok().map(|i| (i, end)))
            .and_then(|(i, end)| values.get(i).map(|v| (*v, end)));
        match slot {
            Some((v, end)) => {
                out.push_str(v);
                rest = &after[end + 1..];
            }
            None => {
                out.push('{');
                rest = after;
            }
        }
    }
    out.push_str(rest);
    out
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
