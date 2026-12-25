//! Online book metadata — the server-side twin of the app's `metadata.dart`:
//! asks the catalogues, checks their answers against each other, and makes one
//! result of them. Who is asked, and why, is in DESIGN.md ("Metadata fetching").

use std::collections::HashSet;
use std::time::Duration;

use futures_util::StreamExt;
use futures_util::future::BoxFuture;
use futures_util::stream::FuturesUnordered;
use reqwest::Url;
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::blobs::{Sniffed, image_ext, sniff};
use crate::catalogues::{self, Answer, LIBRARIES, Library};
use crate::isbn::{to_isbn10, to_isbn13};
use crate::outbound::{Asker, MAX_COVER, Web, is_cover_address};
use crate::title_match::{match_words, title_key, titles_agree, words_found};

/// One edition/work found by a metadata search. Doubles as the body the console
/// posts back to add the chosen book, so nothing in it can be trusted then.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct BookSearchResult {
    #[serde(default)]
    pub work_key: String,
    pub title: String,
    #[serde(default)]
    pub subtitle: Option<String>,
    #[serde(default)]
    pub authors: Vec<String>,
    #[serde(default)]
    pub first_publish_year: Option<i64>,
    #[serde(default)]
    pub isbn: Option<String>,
    #[serde(default)]
    pub cover_id: Option<i64>,
    #[serde(default)]
    pub cover_url: Option<String>,
    #[serde(default)]
    pub description: Option<String>,
    #[serde(default)]
    pub subjects: Vec<String>,
    #[serde(default)]
    pub publisher: Option<String>,
    #[serde(default)]
    pub page_count: Option<i64>,
    /// ISO 639 code, when the catalogue says which language the edition is in.
    #[serde(default)]
    pub language: Option<String>,
    /// Covers to try after the result's own, from the other catalogues.
    #[serde(default)]
    pub other_covers: Vec<String>,
    /// The catalogues that know this book, by name.
    #[serde(default)]
    pub sources: Vec<String>,
    /// True when a lookup by ISBN was answered with a record that does not
    /// carry that ISBN, so the book is likely but not certain.
    #[serde(default)]
    pub unconfirmed: bool,
    /// Every ISBN on the record, to check an answer against the one asked for.
    #[serde(skip)]
    pub isbns: Vec<String>,
}

impl BookSearchResult {
    /// Full-size cover URL, preferring the Open Library cover id.
    pub fn large_cover_url(&self) -> Option<String> {
        match self.cover_id {
            Some(id) => Some(format!("https://covers.openlibrary.org/b/id/{id}-L.jpg")),
            None => self.cover_url.clone(),
        }
    }
}

/// No catalogue answered: the server is offline, or everything asked was down.
/// Not the same as a book nobody knows.
#[derive(Debug, PartialEq)]
pub struct Unreachable;

type Ask<'a> = BoxFuture<'a, Answer>;

/// The catalogues, and how long to wait for them.
pub struct Catalogues<'a> {
    ask: Asker<'a>,
    /// How long any one is waited for. A source that hangs must not hold the
    /// request.
    patience: Duration,
    /// How long the others may still take once one has answered.
    grace: Duration,
}

impl<'a> Catalogues<'a> {
    pub fn new(web: &'a dyn Web) -> Self {
        Catalogues {
            ask: Asker {
                web,
                pause: Duration::from_millis(700),
            },
            patience: Duration::from_secs(8),
            grace: Duration::from_millis(1200),
        }
    }

    /// Books matching `query`, best match first. `author` narrows it when the
    /// two are known apart.
    ///
    /// Open Library and Google Books are asked together; the national libraries
    /// only when those two have next to nothing, which is where they help. An
    /// ISBN is looked up as one.
    pub async fn search(
        &self,
        query: &str,
        author: Option<&str>,
    ) -> Result<Vec<BookSearchResult>, Unreachable> {
        if let Some(isbn13) = crate::isbn::typed(query) {
            return Ok(self.by_isbn(&isbn13).await?.into_iter().collect());
        }
        let author = author.map(str::trim).filter(|a| !a.is_empty());
        let words = match author {
            Some(author) => format!("{query} {author}"),
            None => query.to_string(),
        };
        let ask = self.ask;
        let mut anyone_answered = false;
        let mut found = self
            .round(
                vec![
                    Box::pin(catalogues::open_library_search(ask, words.clone())),
                    Box::pin(catalogues::google_search(ask, words.clone())),
                ],
                &mut anyone_answered,
            )
            .await;
        if found.len() < 3 {
            let libraries = LIBRARIES
                .into_iter()
                .filter(|l| l.searches_words())
                .map(|l| -> Ask {
                    Box::pin(l.by_words(ask, query.to_string(), author.map(String::from)))
                })
                .collect();
            found.extend(self.round(libraries, &mut anyone_answered).await);
        }
        if found.is_empty() && !anyone_answered {
            return Err(Unreachable);
        }
        Ok(rank(without_repeats(found), &match_words(&words)))
    }

    /// The one book with this ISBN, or None if nothing knows it.
    ///
    /// First, all at once: Open Library's edition record, Google Books, the
    /// national library of the country the ISBN was issued in, and Open
    /// Library's search index. If none of them knows it, the same again under
    /// the ISBN-10 (records made before 2007 are keyed by it), and every other
    /// library. The answers are checked by [`combine_lookups`].
    pub async fn by_isbn(&self, isbn13: &str) -> Result<Option<BookSearchResult>, Unreachable> {
        let ask = self.ask;
        let (home, abroad): (Vec<Library>, Vec<Library>) =
            LIBRARIES.into_iter().partition(|l| l.is_home_of(isbn13));
        // In the order their answers are trusted: records of the edition itself
        // first. The search index describes the *work*, with the publisher and
        // page count of whichever edition comes first.
        let known_as = |isbn: &str| -> Vec<Ask<'a>> {
            let mut asks: Vec<Ask> = vec![
                Box::pin(catalogues::open_library_edition(ask, isbn.to_string())),
                Box::pin(catalogues::google_search(ask, format!("isbn:{isbn}"))),
            ];
            for library in &home {
                asks.push(Box::pin(library.by_isbn(ask, isbn.to_string())));
            }
            asks.push(Box::pin(catalogues::open_library_search(
                ask,
                format!("isbn:{isbn}"),
            )));
            asks
        };

        let mut anyone_answered = false;
        let found = self.round(known_as(isbn13), &mut anyone_answered).await;
        if let Some(result) = combine_lookups(&found, isbn13) {
            return Ok(Some(result));
        }

        let mut asks = to_isbn10(isbn13).map_or_else(Vec::new, |ten| known_as(&ten));
        for library in abroad {
            asks.push(Box::pin(library.by_isbn(ask, isbn13.to_string())));
        }
        let found = self.round(asks, &mut anyone_answered).await;
        match combine_lookups(&found, isbn13) {
            None if !anyone_answered => Err(Unreachable),
            result => Ok(result),
        }
    }

    /// The match good enough to fill in a stored book without anyone looking:
    /// by its ISBN when it has one, else by title and author.
    ///
    /// By title only the same title is accepted. A search for "Dune" returns
    /// twenty things, and the cover of a companion book is worse than none.
    pub async fn for_book(
        &self,
        isbn: Option<&str>,
        title: &str,
        author: Option<&str>,
    ) -> Result<Option<BookSearchResult>, Unreachable> {
        // A book added by typing its number has it for a title.
        let isbn13 = isbn
            .and_then(to_isbn13)
            .or_else(|| crate::isbn::typed(title));
        if let Some(isbn13) = isbn13
            && let Some(found) = self.by_isbn(&isbn13).await?
        {
            return Ok(Some(found));
        }
        let wanted = title_key(title);
        if wanted.is_empty() || crate::isbn::typed(title).is_some() {
            return Ok(None);
        }
        let results = self.search(title.trim(), author).await?;
        Ok(results.into_iter().find(|r| title_key(&r.title) == wanted))
    }

    /// The description for a chosen result: Open Library's, which is whole,
    /// else the sentence or two the result came with.
    pub async fn description_of(&self, result: &BookSearchResult) -> Option<String> {
        self.work_description(&result.work_key)
            .await
            .or_else(|| result.description.clone())
    }

    async fn work_description(&self, work_key: &str) -> Option<String> {
        if !is_work_key(work_key) {
            return None;
        }
        let url = Url::parse(&format!("https://openlibrary.org{work_key}.json")).ok()?;
        let body = tokio::time::timeout(self.patience, self.ask.get(url))
            .await
            .ok()?
            .ok()?;
        let work: Value = serde_json::from_str(&body).ok()?;
        let description = &work["description"];
        description
            .as_str()
            .or_else(|| description["value"].as_str())
            .filter(|d| !d.trim().is_empty())
            .map(String::from)
    }

    /// The best cover there is for a result: its own, then the one Open Library
    /// has under its ISBN, then the other catalogues'.
    ///
    /// The addresses may have come from a browser, so only the hosts that serve
    /// covers are asked (see `outbound.rs`).
    pub async fn download_cover(&self, result: &BookSearchResult) -> Option<Vec<u8>> {
        let by_isbn = result
            .isbn
            .as_deref()
            .filter(|isbn| to_isbn13(isbn).is_some())
            .map(|isbn| {
                let isbn = crate::isbn::normalize(isbn);
                format!("https://covers.openlibrary.org/b/isbn/{isbn}-L.jpg?default=false")
            });
        let mut tried = HashSet::new();
        let addresses = result
            .large_cover_url()
            .into_iter()
            .chain(by_isbn)
            .chain(result.other_covers.iter().take(MAX_OTHER_COVERS).cloned());
        for address in addresses {
            let Some(url) = Url::parse(&address).ok().filter(is_cover_address) else {
                continue;
            };
            if !tried.insert(address) {
                continue;
            }
            let get = self.ask.web.get(url.clone(), MAX_COVER);
            if let Ok(Ok((200, bytes))) = tokio::time::timeout(self.patience, get).await
                && is_cover_picture(&url, &bytes)
            {
                return Some(bytes);
            }
        }
        None
    }

    /// Asks several catalogues at once and gathers what they say, in the order
    /// they were asked. Notes in `anyone_answered` whether any of them did.
    async fn round(&self, asks: Vec<Ask<'_>>, anyone_answered: &mut bool) -> Vec<BookSearchResult> {
        let mut answers: Vec<Vec<BookSearchResult>> = vec![Vec::new(); asks.len()];
        let mut waiting: FuturesUnordered<_> = asks
            .into_iter()
            .enumerate()
            .map(|(i, ask)| async move { (i, tokio::time::timeout(self.patience, ask).await) })
            .collect();
        let mut enough: Option<tokio::time::Instant> = None;
        loop {
            let next = match enough {
                Some(at) => match tokio::time::timeout_at(at, waiting.next()).await {
                    Ok(next) => next,
                    Err(_) => break,
                },
                None => waiting.next().await,
            };
            let Some((i, answer)) = next else { break };
            match answer {
                Ok(Ok(found)) => {
                    *anyone_answered = true;
                    if !found.is_empty() {
                        enough.get_or_insert(tokio::time::Instant::now() + self.grace);
                    }
                    answers[i] = found;
                }
                Ok(Err(why)) => tracing::debug!("a book catalogue did not answer: {why}"),
                Err(_) => tracing::debug!("a book catalogue was too slow"),
            }
        }
        answers.into_iter().flatten().collect()
    }
}

/// How many of a result's other covers are tried. There are never more than a
/// few, except in a request somebody made up.
const MAX_OTHER_COVERS: usize = 8;

/// "/works/OL45883W". The key comes back from the browser and goes into an
/// address, where "@evil.example/" would name another host.
fn is_work_key(key: &str) -> bool {
    key.strip_prefix("/works/OL")
        .and_then(|rest| rest.strip_suffix('W'))
        .is_some_and(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()))
}

/// Whether `bytes` are a picture, and not Google's grey "image not available"
/// card: that is a PNG, and its real covers are all JPEGs.
fn is_cover_picture(from: &Url, bytes: &[u8]) -> bool {
    let kind = sniff(bytes);
    let placeholder = kind == Sniffed::Png && from.host_str() == Some("books.google.com");
    image_ext(kind).is_some() && !placeholder
}

/// One result out of everything the catalogues said about `isbn13`, or None.
///
/// `found` is in order of trust. The checks:
///
///  * A record that carries other ISBNs and not this one is another book, and
///    is dropped.
///  * Records that carry this ISBN beat records that carry none.
///  * Where the titles disagree, the title most catalogues give wins.
///  * Where only the spelling differs, the one with its accents wins.
///  * The winner's blanks are filled from the records that agree with it, and
///    from no others.
fn combine_lookups(found: &[BookSearchResult], isbn13: &str) -> Option<BookSearchResult> {
    let certain: Vec<&BookSearchResult> = found
        .iter()
        .filter(|r| r.isbns.iter().any(|i| i == isbn13))
        .collect();
    let likely: Vec<&BookSearchResult> = found.iter().filter(|r| r.isbns.is_empty()).collect();
    let candidates = if certain.is_empty() {
        &likely
    } else {
        &certain
    };

    // Two for each catalogue, however many records it holds. A title in the
    // book's own alphabet beats a transliteration of it, which costs one.
    let weight = |r: &BookSearchResult| {
        let votes: HashSet<&String> = found
            .iter()
            .filter(|other| titles_agree(&r.title, &other.title))
            .flat_map(|other| &other.sources)
            .collect();
        2 * votes.len() as i64 - i64::from(is_transliterated(r))
    };
    let mut best = *candidates.first()?;
    let mut most = weight(best);
    for &r in &candidates[1..] {
        let w = weight(r);
        if w > most {
            (best, most) = (r, w);
        }
    }

    let mut agreeing = vec![best];
    agreeing.extend(
        certain
            .iter()
            .chain(&likely)
            .filter(|r| !std::ptr::eq(**r, best) && titles_agree(&r.title, &best.title)),
    );
    fn first<T>(from: &[&BookSearchResult], f: fn(&BookSearchResult) -> Option<T>) -> Option<T> {
        from.iter().find_map(|r| f(r))
    }

    // The edition's own cover, if Open Library has one; `download_cover` then
    // asks for one by ISBN before settling for the others.
    let own = agreeing
        .iter()
        .filter_map(|r| r.cover_url.clone())
        .find(|c| c.starts_with("https://covers.openlibrary.org/"));
    let linked = agreeing.iter().filter_map(|r| r.cover_url.clone());
    let numbered = agreeing
        .iter()
        .filter(|r| r.cover_id.is_some())
        .filter_map(|r| r.large_cover_url());
    let other_covers = linked
        .chain(numbered)
        .filter(|c| Some(c) != own.as_ref())
        .collect();

    let mut sources: Vec<String> = Vec::new();
    for source in agreeing.iter().flat_map(|r| &r.sources) {
        if !sources.contains(source) {
            sources.push(source.clone());
        }
    }
    let titles: Vec<&String> = agreeing.iter().map(|r| &r.title).collect();
    let names: Vec<&String> = agreeing.iter().flat_map(|r| &r.authors).collect();
    Some(BookSearchResult {
        work_key: agreeing
            .iter()
            .map(|r| r.work_key.clone())
            .find(|k| !k.is_empty())
            .unwrap_or_default(),
        title: best_spelling(&best.title, &titles),
        subtitle: first(&agreeing, |r| r.subtitle.clone()),
        authors: agreeing
            .iter()
            .map(|r| &r.authors)
            .find(|a| !a.is_empty())
            .into_iter()
            .flatten()
            .map(|name| best_spelling(name, &names))
            .collect(),
        first_publish_year: first(&agreeing, |r| r.first_publish_year),
        // The number asked for, whatever form it was found under.
        isbn: Some(isbn13.to_string()),
        cover_id: None,
        cover_url: own,
        description: first(&agreeing, |r| r.description.clone()),
        subjects: agreeing
            .iter()
            .map(|r| r.subjects.clone())
            .find(|s| !s.is_empty())
            .unwrap_or_default(),
        publisher: first(&agreeing, |r| r.publisher.clone()),
        page_count: first(&agreeing, |r| r.page_count),
        language: first(&agreeing, |r| r.language.clone()),
        other_covers,
        sources,
        unconfirmed: certain.is_empty(),
        isbns: vec![isbn13.to_string()],
    })
}

/// Whether a record was written in Latin letters for a book that is not: the
/// libraries' transliteration joins letters with a mark nothing else uses.
fn is_transliterated(r: &BookSearchResult) -> bool {
    std::iter::once(&r.title)
        .chain(&r.authors)
        .chain(&r.publisher)
        .any(|text| text.contains(['\u{fe20}', '\u{fe21}']))
}

/// `text` as the most careful of `others` spells it: with its accents, and not
/// all in capitals. Only the same words count.
fn best_spelling(text: &str, others: &[&String]) -> String {
    let care = |s: &str| -> i64 {
        let accents = s.chars().filter(|&c| !c.is_ascii() && c != '’').count() as i64;
        let shouted = s.chars().count() > 4 && s == s.to_uppercase();
        accents - if shouted { 100 } else { 0 }
    };
    let words = match_words(text);
    let mut best = text;
    for other in others {
        if care(other) > care(best) && match_words(other) == words {
            best = other;
        }
    }
    best.to_string()
}

/// `found` with the same edition listed once: the same ISBN, or the same title,
/// author and year.
fn without_repeats(found: Vec<BookSearchResult>) -> Vec<BookSearchResult> {
    let mut seen: HashSet<String> = HashSet::new();
    let mut kept = Vec::new();
    for r in found {
        let mut author = match_words(r.authors.first().map_or("", String::as_str));
        author.sort();
        let mut keys = vec![format!(
            "{}|{}|{:?}",
            title_key(&r.title),
            author.join(" "),
            r.first_publish_year
        )];
        if let Some(isbn) = &r.isbn {
            let isbn = to_isbn13(isbn).unwrap_or_else(|| isbn.clone());
            keys.push(format!("isbn {isbn}"));
        }
        if keys.iter().any(|k| seen.contains(k)) {
            continue;
        }
        seen.extend(keys);
        kept.push(r);
    }
    kept
}

/// `found` with the closest matches for the `wanted` words first. Results that
/// match equally well keep the catalogues' own order.
fn rank(found: Vec<BookSearchResult>, wanted: &[String]) -> Vec<BookSearchResult> {
    let score = |r: &BookSearchResult| {
        let title = match_words(&r.title);
        let mut all = title.clone();
        all.extend(match_words(r.subtitle.as_deref().unwrap_or("")));
        all.extend(r.authors.iter().flat_map(|a| match_words(a)));
        // Mostly: is everything asked for there? Then: is the title about
        // that, or does it only mention it ("A companion to Dune")?
        words_found(wanted, &all) + 0.5 * words_found(&title, wanted)
    };
    let mut scored: Vec<_> = found.into_iter().map(|r| (score(&r), r)).collect();
    scored.sort_by(|a, b| b.0.total_cmp(&a.0));
    scored.into_iter().map(|(_, r)| r).collect()
}

/// Metadata parsed out of a download's file name.
#[derive(Debug, Default, PartialEq)]
pub struct FilenameMeta {
    pub authors: Vec<String>,
    pub title: Option<String>,
    pub publisher: Option<String>,
    pub year: Option<i64>,
}

/// Parse the common `Author(s) - Title-Publisher (Year)` naming convention out
/// of a file-name stem (extension already removed). Every part is optional: the
/// authors run up to the first " - " (comma/`&`-separated), a trailing `(YYYY)`
/// is the year, and within what's left the last `-` splits title from
/// publisher. A name that fits no part of the pattern yields just the whole
/// string as the title.
pub fn parse_filename(stem: &str) -> FilenameMeta {
    let mut s = stem.trim().to_string();
    let mut meta = FilenameMeta::default();

    // Trailing "(YYYY)".
    if s.ends_with(')')
        && let Some(open) = s.rfind('(')
    {
        let inner = &s[open + 1..s.len() - 1];
        if inner.len() == 4 && inner.chars().all(|c| c.is_ascii_digit()) {
            meta.year = inner.parse::<i64>().ok();
            s = s[..open].trim_end().to_string();
        }
    }

    // Authors up to the first " - ".
    let rest = if let Some(i) = s.find(" - ") {
        meta.authors = s[..i]
            .split([',', '&'])
            .map(str::trim)
            .filter(|a| !a.is_empty())
            .map(String::from)
            .collect();
        s[i + 3..].trim().to_string()
    } else {
        s
    };

    // The last "-" splits title from publisher.
    match rest.rfind('-') {
        Some(i) if !rest[..i].trim().is_empty() && !rest[i + 1..].trim().is_empty() => {
            meta.title = Some(rest[..i].trim().to_string());
            meta.publisher = Some(rest[i + 1..].trim().to_string());
        }
        _ => {
            let t = rest.trim();
            meta.title = (!t.is_empty()).then(|| t.to_string());
        }
    }
    meta
}

#[cfg(test)]
mod tests {
    use std::collections::HashMap;

    use super::*;
    use crate::outbound::fake::{FakeWeb, Reply};

    const DUNE13: &str = "9780441013593";
    const DUNE10: &str = "0441013597";
    const ROMANIAN: &str = "9789735020231";

    fn quick(web: &FakeWeb) -> Catalogues<'_> {
        Catalogues {
            ask: Asker {
                web,
                pause: Duration::ZERO,
            },
            patience: Duration::from_secs(5),
            grace: Duration::from_millis(20),
        }
    }

    /// Google's feed with one volume in it, or none.
    fn google_feed(title: Option<&str>, author: Option<&str>, isbn: &str) -> String {
        let entry = title.map_or(String::new(), |title| {
            let author = author.map_or(String::new(), |a| format!("<dc:creator>{a}</dc:creator>"));
            format!(
                "<entry><title type=\"text\">{title}</title>{author}\
                 <dc:identifier>volumeId</dc:identifier>\
                 <dc:identifier>ISBN:{isbn}</dc:identifier><dc:title>{title}</dc:title></entry>"
            )
        });
        format!(
            "<feed xmlns=\"http://www.w3.org/2005/Atom\" \
             xmlns:dc=\"http://purl.org/dc/terms\">{entry}</feed>"
        )
    }

    /// The catalogues, each answering only for the numbers it is told about.
    #[derive(Default)]
    struct Shelf {
        open_library_search: HashMap<&'static str, &'static str>,
        open_library_editions: HashMap<&'static str, Value>,
        google: HashMap<&'static str, &'static str>,
        swiss: HashMap<&'static str, &'static str>,
    }

    impl Shelf {
        fn reply(&self, url: &Url) -> Reply {
            let query: HashMap<String, String> = url.query_pairs().into_owned().collect();
            let get = |k: &str| query.get(k).cloned().unwrap_or_default();
            match (url.host_str().unwrap(), url.path()) {
                ("openlibrary.org", "/search.json") => {
                    let q = get("q");
                    let isbn = q.trim_start_matches("isbn:");
                    let docs: Vec<Value> = self
                        .open_library_search
                        .get(isbn)
                        .map(|title| {
                            serde_json::json!({"key": "/works/OL1W", "title": title, "isbn": [isbn]})
                        })
                        .into_iter()
                        .collect();
                    Reply::ok(serde_json::json!({ "docs": docs }).to_string())
                }
                ("openlibrary.org", _) => {
                    let key = get("bibkeys");
                    let edition = self
                        .open_library_editions
                        .get(key.trim_start_matches("ISBN:"));
                    Reply::ok(match edition {
                        Some(data) => serde_json::json!({ key.as_str(): data }).to_string(),
                        None => "{}".into(),
                    })
                }
                ("www.google.com", _) => {
                    let q = get("q");
                    let isbn = q.trim_start_matches("isbn:");
                    Reply::ok(google_feed(self.google.get(isbn).copied(), None, isbn))
                }
                ("swisscovery.slsp.ch", _) => {
                    let q = get("query");
                    let isbn = q.trim_start_matches("alma.isbn=");
                    let record = self.swiss.get(isbn).map_or(String::new(), |title| {
                        format!("<dc:title>{title}</dc:title><dc:identifier>{isbn}</dc:identifier>")
                    });
                    Reply::ok(format!(
                        "<r><recordData xmlns:dc=\"http://purl.org/dc/elements/1.1/\">\
                         {record}</recordData></r>"
                    ))
                }
                _ => Reply::Status(404, b"not here".to_vec()),
            }
        }

        fn web(self) -> FakeWeb {
            FakeWeb::new(move |url| self.reply(url))
        }
    }

    fn record(title: &str, source: &str) -> BookSearchResult {
        BookSearchResult {
            title: title.into(),
            isbns: vec![DUNE13.into()],
            sources: vec![source.into()],
            ..Default::default()
        }
    }

    fn without_isbn(r: BookSearchResult) -> BookSearchResult {
        BookSearchResult { isbns: vec![], ..r }
    }

    // ---- who is asked ----

    #[tokio::test]
    async fn open_library_and_google_are_asked_together_and_nobody_else() {
        let web = Shelf {
            open_library_search: [(DUNE13, "Dune")].into(),
            ..Default::default()
        }
        .web();
        let found = quick(&web).by_isbn(DUNE13).await.unwrap().unwrap();
        assert_eq!(found.title, "Dune");
        assert_eq!(web.hosts(), ["openlibrary.org", "www.google.com"]);
    }

    #[tokio::test]
    async fn google_alone_is_enough() {
        let web = Shelf {
            google: [(DUNE13, "Dune")].into(),
            ..Default::default()
        }
        .web();
        let found = quick(&web).by_isbn(DUNE13).await.unwrap().unwrap();
        assert_eq!(found.sources, ["Google Books"]);
        assert!(!found.unconfirmed);
    }

    #[tokio::test]
    async fn the_edition_record_is_used_when_no_index_has_the_book() {
        let web = Shelf {
            open_library_editions: [(
                DUNE13,
                serde_json::json!({
                    "title": "Dune",
                    "authors": [{"name": "Herbert, Frank"}],
                    "publishers": [{"name": "Ace"}],
                    "number_of_pages": 617,
                    "publish_date": "August 1990",
                    "cover": {"large": "https://covers.openlibrary.org/b/id/1-L.jpg"}
                }),
            )]
            .into(),
            ..Default::default()
        }
        .web();
        let found = quick(&web).by_isbn(DUNE13).await.unwrap().unwrap();
        assert_eq!(found.authors, ["Frank Herbert"]);
        assert_eq!(found.publisher.as_deref(), Some("Ace"));
        assert_eq!(found.page_count, Some(617));
        assert_eq!(found.first_publish_year, Some(1990));
        assert_eq!(
            found.large_cover_url().as_deref(),
            Some("https://covers.openlibrary.org/b/id/1-L.jpg")
        );
    }

    #[tokio::test]
    async fn the_library_of_the_country_is_asked_in_the_first_round() {
        let web = Shelf {
            swiss: [(ROMANIAN, "Adevărata călătorie")].into(),
            ..Default::default()
        }
        .web();
        let found = quick(&web).by_isbn(ROMANIAN).await.unwrap().unwrap();
        assert_eq!(found.title, "Adevărata călătorie");
        assert!(!web.hosts().contains(&"services.dnb.de".to_string()));
    }

    #[tokio::test]
    async fn every_library_and_the_ten_digit_form_are_tried_before_giving_up() {
        let web = Shelf::default().web();
        assert!(quick(&web).by_isbn(DUNE13).await.unwrap().is_none());
        assert_eq!(web.hosts().len(), 12, "{:?}", web.hosts());
        assert!(web.asked().iter().any(|u| u.contains(DUNE10)));

        // A 979 number has no ten-digit form to ask for.
        let web = Shelf::default().web();
        quick(&web).by_isbn("9791234567896").await.unwrap();
        let google = web.asked().iter().filter(|u| u.contains("google")).count();
        assert_eq!(google, 1);
    }

    #[tokio::test]
    async fn a_record_under_the_ten_digits_is_found_and_keeps_the_thirteen() {
        let web = Shelf {
            open_library_search: [(DUNE10, "Dune")].into(),
            ..Default::default()
        }
        .web();
        let found = quick(&web).by_isbn(DUNE13).await.unwrap().unwrap();
        assert_eq!(found.isbn.as_deref(), Some(DUNE13));
    }

    // ---- when a catalogue is down ----

    #[tokio::test]
    async fn the_others_answer_for_one_that_is_down_or_never_answers() {
        for broken in [|| Reply::Dead, || Reply::Never] {
            let shelf = Shelf {
                open_library_search: [(DUNE13, "Dune")].into(),
                ..Default::default()
            };
            let web = FakeWeb::new(move |url| match url.host_str() {
                Some("www.google.com") => broken(),
                _ => shelf.reply(url),
            });
            let lookup = quick(&web);
            let found = tokio::time::timeout(Duration::from_secs(2), lookup.by_isbn(DUNE13)).await;
            assert_eq!(found.unwrap().unwrap().unwrap().title, "Dune");
        }
    }

    #[tokio::test]
    async fn a_busy_one_is_asked_once_more() {
        let asked = std::sync::atomic::AtomicUsize::new(0);
        let web = FakeWeb::new(move |url| {
            if url.host_str() != Some("www.google.com") {
                return Reply::Status(404, vec![]);
            }
            match asked.fetch_add(1, std::sync::atomic::Ordering::SeqCst) {
                0 => Reply::Status(429, b"slow down".to_vec()),
                _ => Reply::ok(google_feed(Some("Dune"), None, DUNE13)),
            }
        });
        let found = quick(&web).by_isbn(DUNE13).await.unwrap();
        assert_eq!(found.unwrap().title, "Dune");

        // And only once.
        let web = FakeWeb::new(|_| Reply::Status(503, vec![]));
        assert_eq!(
            quick(&web).search("Dune", None).await.err(),
            Some(Unreachable)
        );
        let google = web.asked().iter().filter(|u| u.contains("google")).count();
        assert_eq!(google, 2);
    }

    #[tokio::test]
    async fn nothing_answering_at_all_is_not_the_same_as_no_such_book() {
        let web = FakeWeb::new(|_| Reply::Dead);
        let lookup = quick(&web);
        assert_eq!(lookup.by_isbn(DUNE13).await.err(), Some(Unreachable));
        assert_eq!(lookup.search("Dune", None).await.err(), Some(Unreachable));

        let web = Shelf::default().web();
        assert!(quick(&web).search("Dune", None).await.unwrap().is_empty());
    }

    // ---- checking the answers against each other ----

    #[test]
    fn a_record_of_another_book_is_dropped() {
        let mut other = record("Something Else", "A");
        other.isbns = vec!["9780575081581".into()];
        assert!(combine_lookups(std::slice::from_ref(&other), DUNE13).is_none());
        let found = combine_lookups(&[other, record("Dune", "B")], DUNE13).unwrap();
        assert_eq!(found.title, "Dune");
        assert_eq!(found.sources, ["B"]);
    }

    #[test]
    fn a_record_without_any_isbn_is_taken_marked_and_beaten_by_one_with_it() {
        let found = combine_lookups(&[without_isbn(record("Dune", "A"))], DUNE13).unwrap();
        assert!(found.unconfirmed);
        assert_eq!(found.isbn.as_deref(), Some(DUNE13));

        let found = combine_lookups(
            &[without_isbn(record("Duna", "A")), record("Dune", "B")],
            DUNE13,
        )
        .unwrap();
        assert_eq!(found.title, "Dune");
        assert!(!found.unconfirmed);
    }

    #[test]
    fn the_title_most_catalogues_give_wins_one_vote_each() {
        let found = combine_lookups(
            &[
                record("Wrongly filed book", "A"),
                record("Dune", "B"),
                record("Dune: a novel", "C"),
            ],
            DUNE13,
        )
        .unwrap();
        assert_eq!(found.title, "Dune");
        assert_eq!(found.sources, ["B", "C"]);

        let found = combine_lookups(
            &[
                record("Dune", "A"),
                record("Wrong", "B"),
                record("Wrong", "B"),
            ],
            DUNE13,
        )
        .unwrap();
        assert_eq!(found.title, "Dune");
    }

    #[test]
    fn blanks_are_filled_from_those_that_agree_never_from_the_others() {
        let mut a = record("Dune", "A");
        a.publisher = Some("Ace".into());
        let mut b = record("Dune", "B");
        b.authors = vec!["Frank Herbert".into()];
        let mut c = record("Other Book", "C");
        c.page_count = Some(99);
        c.language = Some("fr".into());
        let found = combine_lookups(&[a, b, c], DUNE13).unwrap();
        assert_eq!(found.publisher.as_deref(), Some("Ace"));
        assert_eq!(found.authors, ["Frank Herbert"]);
        assert_eq!(found.page_count, None);
        assert_eq!(found.language, None);
    }

    #[test]
    fn accents_and_the_books_own_alphabet_win() {
        let found = combine_lookups(
            &[
                record("PADUREA SPANZURATILOR", "A"),
                record("Pădurea spânzuraților", "B"),
            ],
            DUNE13,
        )
        .unwrap();
        assert_eq!(found.title, "Pădurea spânzuraților");

        let found = combine_lookups(
            &[
                record("Gosudarstvennai\u{fe20}a\u{fe21}", "A"),
                record("Государственная", "B"),
            ],
            DUNE13,
        )
        .unwrap();
        assert_eq!(found.title, "Государственная");
    }

    // ---- searching by words ----

    #[tokio::test]
    async fn both_big_catalogues_answer_the_same_book_listed_once() {
        let web = FakeWeb::new(|url| match url.host_str().unwrap() {
            "openlibrary.org" => Reply::ok(
                serde_json::json!({"docs": [
                    {"key": "/works/OL1W", "title": "A Companion to Dune",
                     "author_name": ["Somebody"]},
                    {"key": "/works/OL2W", "title": "Dune",
                     "author_name": ["Frank Herbert"], "isbn": [DUNE10]}
                ]})
                .to_string(),
            ),
            "www.google.com" => Reply::ok(google_feed(Some("Dune"), Some("Frank Herbert"), DUNE13)),
            _ => Reply::Status(404, vec![]),
        });
        let found = quick(&web)
            .search("Dune", Some("Frank Herbert"))
            .await
            .unwrap();
        let titles: Vec<_> = found.iter().map(|r| r.title.as_str()).collect();
        assert_eq!(titles, ["Dune", "A Companion to Dune"]);
        assert_eq!(web.hosts().len(), 2, "three results are enough");
    }

    #[tokio::test]
    async fn an_isbn_typed_as_the_query_is_looked_up_as_one() {
        let web = Shelf {
            google: [(DUNE13, "Dune")].into(),
            ..Default::default()
        }
        .web();
        let found = quick(&web).search("978-0-441-01359-3", None).await.unwrap();
        assert_eq!(found[0].isbn.as_deref(), Some(DUNE13));

        // A title made of digits is still a title.
        let web = Shelf::default().web();
        assert!(quick(&web).search("1984", None).await.unwrap().is_empty());
        assert!(web.asked().iter().any(|u| u.contains("q=1984")));
        assert!(web.hosts().contains(&"services.dnb.de".to_string()));
    }

    // ---- filling in a stored book ----

    #[tokio::test]
    async fn a_stored_book_is_looked_up_by_its_isbn_first() {
        let web = Shelf {
            google: [(DUNE13, "Dune"), ("Emma", "Emma")].into(),
            ..Default::default()
        }
        .web();
        let lookup = quick(&web);
        let found = lookup.for_book(Some(DUNE10), "My copy", None).await;
        assert_eq!(found.unwrap().unwrap().title, "Dune");
        // A number nobody knows, or none: the title.
        let found = lookup.for_book(Some("9780141439518"), "Emma", None).await;
        assert_eq!(found.unwrap().unwrap().title, "Emma");
        let found = lookup.for_book(Some("not a number"), "Emma", None).await;
        assert_eq!(found.unwrap().unwrap().title, "Emma");
        // A book made by typing only its number.
        let found = lookup.for_book(None, DUNE13, None).await;
        assert_eq!(found.unwrap().unwrap().title, "Dune");
    }

    #[tokio::test]
    async fn a_different_title_does_not_fill_in_a_stored_book() {
        let web = Shelf {
            google: [("Dune", "A Companion to Dune")].into(),
            ..Default::default()
        }
        .web();
        let lookup = quick(&web);
        assert!(lookup.for_book(None, "Dune", None).await.unwrap().is_none());
        assert!(lookup.for_book(None, "...", None).await.unwrap().is_none());
    }

    // ---- covers and descriptions ----

    const JPEG: &[u8] = &[0xff, 0xd8, 0xff, 0xe0, 1, 2];
    const PNG: &[u8] = &[0x89, 0x50, 0x4e, 0x47, 1, 2];
    const GOOGLE: &str = "https://books.google.com/x";

    #[tokio::test]
    async fn covers_are_tried_in_turn_until_one_is_a_picture() {
        let result = BookSearchResult {
            title: "Dune".into(),
            isbn: Some("978-0-441-01359-3".into()),
            cover_id: Some(7),
            other_covers: vec![GOOGLE.into()],
            ..Default::default()
        };
        let web = FakeWeb::new(|url| match url.host_str().unwrap() {
            "books.google.com" => Reply::Status(200, JPEG.to_vec()),
            _ => Reply::ok("<html>".into()),
        });
        let cover = quick(&web).download_cover(&result).await;
        assert_eq!(cover.as_deref(), Some(JPEG));
        assert_eq!(
            web.asked(),
            [
                "https://covers.openlibrary.org/b/id/7-L.jpg",
                "https://covers.openlibrary.org/b/isbn/9780441013593-L.jpg?default=false",
                GOOGLE,
            ]
        );

        // Google's "no cover" card is a PNG.
        let web = FakeWeb::new(|_| Reply::Status(200, PNG.to_vec()));
        let google_only = BookSearchResult {
            other_covers: vec![GOOGLE.into()],
            ..Default::default()
        };
        assert!(quick(&web).download_cover(&google_only).await.is_none());
    }

    #[tokio::test]
    async fn addresses_a_client_made_up_are_never_asked() {
        let web = FakeWeb::new(|_| Reply::Status(200, JPEG.to_vec()));
        let lookup = quick(&web);
        let made_up = BookSearchResult {
            work_key: "@127.0.0.1/x".into(),
            cover_url: Some("http://127.0.0.1:3000/api/admin".into()),
            isbn: Some("../../x".into()),
            other_covers: vec![
                "https://10.0.0.1/x".into(),
                "https://books.google.com@10.0.0.1/x".into(),
                "file:///etc/passwd".into(),
            ],
            ..Default::default()
        };
        assert!(lookup.download_cover(&made_up).await.is_none());
        assert!(lookup.description_of(&made_up).await.is_none());
        assert!(web.asked().is_empty(), "{:?}", web.asked());
    }

    #[tokio::test]
    async fn the_whole_description_is_preferred_to_the_short_one() {
        let result = BookSearchResult {
            work_key: "/works/OL1W".into(),
            description: Some("Short".into()),
            ..Default::default()
        };
        let web = FakeWeb::new(|_| Reply::ok(r#"{"description": {"value": "Whole"}}"#.into()));
        let found = quick(&web).description_of(&result).await;
        assert_eq!(found.as_deref(), Some("Whole"));
        let web = FakeWeb::new(|_| Reply::Dead);
        let found = quick(&web).description_of(&result).await;
        assert_eq!(found.as_deref(), Some("Short"));
    }

    #[test]
    fn a_result_from_an_older_console_still_reads() {
        let r: BookSearchResult =
            serde_json::from_str(r#"{"title": "Dune", "cover_id": 12345}"#).unwrap();
        assert_eq!(
            r.large_cover_url().as_deref(),
            Some("https://covers.openlibrary.org/b/id/12345-L.jpg")
        );
    }

    #[test]
    fn parses_the_download_naming_convention() {
        let m = parse_filename("Istvan Nagy - Complex Digital Hardware Design-CRC Press (2024)");
        assert_eq!(m.authors, vec!["Istvan Nagy".to_string()]);
        assert_eq!(m.title.as_deref(), Some("Complex Digital Hardware Design"));
        assert_eq!(m.publisher.as_deref(), Some("CRC Press"));
        assert_eq!(m.year, Some(2024));

        let m = parse_filename(
            "Andrew S. Tanenbaum, Herbert Bos - Modern Operating Systems-Pearson (2023)",
        );
        assert_eq!(
            m.authors,
            vec!["Andrew S. Tanenbaum".to_string(), "Herbert Bos".to_string()]
        );
        assert_eq!(m.title.as_deref(), Some("Modern Operating Systems"));
        assert_eq!(m.publisher.as_deref(), Some("Pearson"));
        assert_eq!(m.year, Some(2023));
    }

    #[test]
    fn parse_filename_falls_back_to_a_plain_title() {
        let m = parse_filename("just_a_book_name");
        assert!(m.authors.is_empty());
        assert_eq!(m.title.as_deref(), Some("just_a_book_name"));
        assert_eq!(m.publisher, None);
        assert_eq!(m.year, None);
    }
}
