//! Comparing titles and names from different catalogues, which never spell one
//! the same way. The server-side twin of the app's `title_match.dart`.
//!
//! Not `import_check::normalize_for_match`: that one mirrors the import dialog's
//! rule and keeps only ASCII, which leaves nothing of a Russian title.

use std::collections::HashSet;

const FOLDS: &[(&str, &str)] = &[
    ("a", "àáâãäåāăąǎạảấầẩẫậắằẳẵặ"),
    ("c", "çćĉċč"),
    ("d", "ďđð"),
    ("e", "èéêëēĕėęěẹẻẽếềểễệ"),
    ("g", "ĝğġģ"),
    ("h", "ĥħ"),
    ("i", "ìíîïĩīĭįıỉị"),
    ("j", "ĵ"),
    ("k", "ķ"),
    ("l", "ĺļľŀł"),
    ("n", "ñńņňŋ"),
    ("o", "òóôõöøōŏőơọỏốồổỗộớờởỡợ"),
    ("r", "ŕŗř"),
    ("s", "śŝşšș"),
    ("t", "ţťŧț"),
    ("u", "ùúûüũūŭůűųưụủứừửữự"),
    ("w", "ŵ"),
    ("y", "ýÿŷỳỵỷỹ"),
    ("z", "źżž"),
    ("ae", "æ"),
    ("oe", "œ"),
    ("ss", "ß"),
    ("th", "þ"),
];

/// `text` in lower case with its accents removed, the ones written as separate
/// marks too.
fn fold_accents(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.to_lowercase().chars() {
        if ('\u{300}'..='\u{36f}').contains(&c) {
            continue;
        }
        if c.is_ascii() {
            out.push(c);
            continue;
        }
        match FOLDS.iter().find(|(_, from)| from.contains(c)) {
            Some((to, _)) => out.push_str(to),
            None => out.push(c),
        }
    }
    out
}

/// The words of `text`, folded, without punctuation. An apostrophe joins:
/// "L'Étranger" and "Letranger" are one word.
pub fn match_words(text: &str) -> Vec<String> {
    fold_accents(text)
        .replace(['\'', '’', 'ʼ', '`'], "")
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty())
        .map(String::from)
        .collect()
}

/// `title` as a key: the same for "The Dispossessed" and "Dispossessed, The".
pub fn title_key(title: &str) -> String {
    let words = match_words(title);
    let kept: Vec<&str> = words
        .iter()
        .map(String::as_str)
        .filter(|w| !matches!(*w, "the" | "a" | "an"))
        .collect();
    if kept.is_empty() {
        words.join(" ")
    } else {
        kept.join(" ")
    }
}

/// Whether two catalogues' titles name the same book. One often carries the
/// subtitle and the other leaves it out, so a title that begins with the whole
/// of the other agrees with it.
pub fn titles_agree(a: &str, b: &str) -> bool {
    let (x, y) = (title_key(a), title_key(b));
    if x.is_empty() || y.is_empty() {
        return false;
    }
    if x == y || x.starts_with(&format!("{y} ")) || y.starts_with(&format!("{x} ")) {
        return true;
    }
    let xs: HashSet<&str> = x.split(' ').collect();
    let ys: HashSet<&str> = y.split(' ').collect();
    let shared = xs.intersection(&ys).count();
    shared >= 2 && shared as f64 / xs.union(&ys).count() as f64 >= 0.6
}

/// How much of what was asked for is in a result, from 0 to 1.
pub fn words_found(wanted: &[String], in_result: &[String]) -> f64 {
    let words: HashSet<&String> = wanted.iter().collect();
    if words.is_empty() {
        return 0.0;
    }
    let there: HashSet<&String> = in_result.iter().collect();
    words.intersection(&there).count() as f64 / words.len() as f64
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn accents_capitals_and_articles_do_not_matter() {
        assert_eq!(
            title_key("PĂDUREA SPÂNZURAŢILOR"),
            title_key("Padurea spanzuratilor")
        );
        assert_eq!(
            title_key("Pădurea spânzuraților"),
            title_key("Pădurea spânzuraţilor"),
            "comma-below and cedilla are both in use"
        );
        assert_eq!(title_key("Ca\u{306}rt\u{327}i"), "carti");
        assert_eq!(
            title_key("The Dispossessed"),
            title_key("Dispossessed, The")
        );
        assert_eq!(title_key("L’Étranger"), title_key("L'etranger"));
        assert_eq!(title_key("A"), "a", "a title of articles alone keeps them");
    }

    #[test]
    fn other_alphabets_are_compared_not_thrown_away() {
        assert_ne!(title_key("Мастер и Маргарита"), title_key("Война и мир"));
        assert!(!titles_agree("Мастер и Маргарита", "Война и мир"));
    }

    #[test]
    fn a_missing_subtitle_is_still_the_same_book() {
        assert!(titles_agree(
            "Buddenbrooks",
            "Buddenbrooks: Verfall einer Familie"
        ));
        assert!(!titles_agree("Dune", "Dungeon"));
        assert!(!titles_agree("", "Dune"));
    }
}
