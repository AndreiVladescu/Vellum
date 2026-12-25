//! The catalogues a book is looked up in: Open Library, Google Books and the
//! national libraries. The server-side twin of the app's
//! `library_catalogues.dart`; DESIGN.md, "Metadata fetching", says why these.
//!
//! Each speaks its own dialect. The job of this file is to turn every one of
//! them into a [`BookSearchResult`].

use reqwest::Url;
use serde_json::Value;

use crate::isbn::{to_isbn10, to_isbn13};
use crate::language::{first_language, only_language};
use crate::metadata::BookSearchResult;
use crate::outbound::Asker;

/// What a catalogue said, or why it did not.
pub type Answer = Result<Vec<BookSearchResult>, String>;

fn address(base: &str, query: &[(&str, &str)]) -> Url {
    Url::parse_with_params(base, query).expect("catalogue addresses are constants")
}

// ---- Open Library -----------------------------------------------------------

pub const OPEN_LIBRARY: &str = "Open Library";

/// Searches works by words. `isbn:<n>` asks for a number: the bare digits also
/// match works that merely mention them.
pub async fn open_library_search(ask: Asker<'_>, query: String) -> Answer {
    let body = ask
        .get(address(
            "https://openlibrary.org/search.json",
            &[
                ("q", &query),
                (
                    "fields",
                    "key,title,subtitle,author_name,first_publish_year,isbn,cover_i,\
                     subject,publisher,number_of_pages_median,language",
                ),
                ("limit", "20"),
            ],
        ))
        .await?;
    Ok(maps(&json(&body)?["docs"])
        .filter_map(open_library_doc)
        .collect())
}

fn open_library_doc(doc: &Value) -> Option<BookSearchResult> {
    let isbns = texts(&doc["isbn"]);
    Some(BookSearchResult {
        work_key: text(&doc["key"]).unwrap_or_default(),
        title: text(&doc["title"])?,
        subtitle: text(&doc["subtitle"]),
        authors: texts(&doc["author_name"])
            .iter()
            .map(|n| given_name_first(n))
            .collect(),
        first_publish_year: doc["first_publish_year"].as_i64(),
        isbns: isbns.iter().filter_map(|i| to_isbn13(i)).collect(),
        isbn: isbns.into_iter().next(),
        cover_id: doc["cover_i"].as_i64(),
        subjects: texts(&doc["subject"]),
        publisher: text(&doc["publisher"]),
        page_count: doc["number_of_pages_median"].as_i64(),
        language: only_language(texts(&doc["language"])),
        sources: vec![OPEN_LIBRARY.into()],
        ..Default::default()
    })
}

/// One edition, from its own record. The search index only knows editions that
/// made it into a *work*, so a book is often here and not there.
pub async fn open_library_edition(ask: Asker<'_>, isbn: String) -> Answer {
    let key = format!("ISBN:{isbn}");
    let body = ask
        .get(address(
            "https://openlibrary.org/api/books",
            &[("bibkeys", &key), ("format", "json"), ("jscmd", "data")],
        ))
        .await?;
    let answer = json(&body)?;
    let data = &answer[&key];
    let Some(title) = text(&data["title"]) else {
        return Ok(Vec::new());
    };
    let names = |v: &Value| -> Vec<String> { maps(v).filter_map(|e| text(&e["name"])).collect() };
    let cover = &data["cover"];
    Ok(vec![BookSearchResult {
        title,
        subtitle: text(&data["subtitle"]),
        authors: names(&data["authors"])
            .iter()
            .map(|n| given_name_first(n))
            .collect(),
        // "1990", "March 1990" or "1990-03-01".
        first_publish_year: year_in(&text(&data["publish_date"]).unwrap_or_default()),
        isbns: to_isbn13(&isbn).into_iter().collect(),
        isbn: Some(isbn),
        cover_url: text(&cover["large"]).or_else(|| text(&cover["medium"])),
        subjects: names(&data["subjects"]),
        publisher: names(&data["publishers"]).into_iter().next(),
        page_count: data["number_of_pages"].as_i64(),
        sources: vec![OPEN_LIBRARY.into()],
        ..Default::default()
    }])
}

// ---- Google Books -----------------------------------------------------------

/// Google Books, through its public feed. The JSON API (`googleapis.com`)
/// refuses every request without a key since its free allowance became zero.
pub async fn google_search(ask: Asker<'_>, query: String) -> Answer {
    let body = ask
        .get(address(
            "https://www.google.com/books/feeds/volumes",
            &[("q", &query), ("max-results", "20")],
        ))
        .await?;
    let doc = xml(&body)?;
    Ok(doc
        .descendants()
        .filter(|n| n.tag_name().name() == "entry")
        .filter_map(google_volume)
        .collect())
}

fn google_volume(entry: roxmltree::Node) -> Option<BookSearchResult> {
    let dc = DublinCore::under(entry);
    // The title, then the subtitle, as two elements of the same name.
    let mut titles = dc.all("title");
    let title = titles.next()?.to_string();
    let subtitle = titles.next().map(String::from);
    let id = dc.all("identifier").find(|i| !i.contains(':'));
    let has_cover = entry.children().any(|n| {
        n.tag_name().name() == "link"
            && n.attribute("rel")
                .is_some_and(|r| r.ends_with("/thumbnail"))
    });
    let isbns = dc.isbns();
    Some(BookSearchResult {
        title,
        subtitle,
        authors: dc.all("creator").map(given_name_first).collect(),
        first_publish_year: dc.first("date").and_then(year_in),
        isbn: isbns.first().cloned(),
        isbns,
        cover_url: id.filter(|_| has_cover).map(google_cover),
        // A sentence or two, escaped once more than the rest of the feed.
        description: dc.first("description").map(crate::html_entities::decode),
        subjects: dc.all("subject").map(String::from).collect(),
        publisher: dc.first("publisher").map(String::from),
        page_count: pages_in(dc.all("format")),
        language: first_language(dc.all("language")),
        sources: vec!["Google Books".into()],
        ..Default::default()
    })
}

/// The front cover at a size worth keeping. The feed links a 128-pixel one.
fn google_cover(volume_id: &str) -> String {
    let mut url = address(
        "https://books.google.com/books/publisher/content/images/frontcover",
        &[("fife", "w800-h1200")],
    );
    if let Ok(mut path) = url.path_segments_mut() {
        path.push(volume_id);
    }
    url.into()
}

// ---- the national libraries -------------------------------------------------

/// A library that receives a copy of what is published in its country.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Library {
    German,
    French,
    Spanish,
    Italian,
    Polish,
    Dutch,
    Swedish,
    Norwegian,
    Japanese,
    Swiss,
}

/// Every library, in the order their answers are trusted.
pub const LIBRARIES: [Library; 10] = [
    Library::German,
    Library::French,
    Library::Spanish,
    Library::Italian,
    Library::Polish,
    Library::Dutch,
    Library::Swedish,
    Library::Norwegian,
    Library::Japanese,
    Library::Swiss,
];

impl Library {
    pub fn name(self) -> &'static str {
        match self {
            Library::German => "Deutsche Nationalbibliothek",
            Library::French => "Bibliothèque nationale de France",
            Library::Spanish => "Biblioteca Nacional de España",
            Library::Italian => "OPAC SBN",
            Library::Polish => "Biblioteka Narodowa",
            Library::Dutch => "Koninklijke Bibliotheek",
            Library::Swedish => "Libris",
            Library::Norwegian => "Nasjonalbiblioteket",
            Library::Japanese => "openBD",
            Library::Swiss => "swisscovery",
        }
    }

    /// Whether `isbn13` was issued in a country this library collects.
    pub fn is_home_of(self, isbn13: &str) -> bool {
        let prefixes: &[&str] = match self {
            Library::German => &["9783"],
            Library::French => &["9782", "97910"],
            Library::Spanish => &["97884", "97913"],
            Library::Italian => &["97888", "97912"],
            Library::Polish => &["97883"],
            Library::Dutch => &["97890", "97894"],
            Library::Swedish => &["97891"],
            Library::Norwegian => &["97882"],
            Library::Japanese => &["9784"],
            // Romania and Moldova, which have no open catalogue. Swiss
            // publishers' numbers are inside the German and French ones.
            Library::Swiss => &["978606", "978630", "978973", "9789975"],
        };
        prefixes.iter().any(|p| isbn13.starts_with(p))
    }

    /// Whether [`Library::by_words`] asks anybody.
    pub fn searches_words(self) -> bool {
        matches!(
            self,
            Library::German | Library::French | Library::Spanish | Library::Swiss
        )
    }

    pub async fn by_isbn(self, ask: Asker<'_>, isbn: String) -> Answer {
        match self {
            Library::German => self.sru(ask, &format!("num={isbn}")).await,
            // Both forms at once: a record made before 2007 has only the ten.
            Library::French => {
                let mut query = format!("bib.isbn adj \"{isbn}\"");
                if let Some(ten) = to_isbn10(&isbn) {
                    query.push_str(&format!(" or bib.isbn adj \"{ten}\""));
                }
                self.sru(ask, &query).await
            }
            Library::Spanish | Library::Swiss => self.sru(ask, &format!("alma.isbn={isbn}")).await,
            // The bare number: this one indexes every identifier together.
            Library::Dutch => self.sru(ask, &isbn).await,
            Library::Italian => {
                let answer = ask_json(
                    ask,
                    "https://opac.sbn.it/opacmobilegw/search.json",
                    &[("isbn", &isbn)],
                )
                .await?;
                Ok(self.read(&answer["briefRecords"], italian_record))
            }
            Library::Polish => {
                let answer = ask_json(
                    ask,
                    "https://data.bn.org.pl/api/institutions/bibs.json",
                    &[("isbnIssn", &isbn), ("limit", "3")],
                )
                .await?;
                Ok(self.read(&answer["bibs"], polish_record))
            }
            Library::Swedish => {
                let query = format!("isbn:{isbn}");
                let answer = ask_json(
                    ask,
                    "https://libris.kb.se/xsearch",
                    &[("query", &query), ("format", "json"), ("n", "5")],
                )
                .await?;
                Ok(self.read(&answer["xsearch"]["list"], swedish_record))
            }
            Library::Norwegian => {
                let query = format!("isbn:{isbn}");
                let answer = ask_json(
                    ask,
                    "https://api.nb.no/catalog/v1/items",
                    &[("q", &query), ("size", "3")],
                )
                .await?;
                Ok(self.read(&answer["_embedded"]["items"], norwegian_record))
            }
            // A list with null in it for a number it does not know.
            Library::Japanese => {
                let answer =
                    ask_json(ask, "https://api.openbd.jp/v1/get", &[("isbn", &isbn)]).await?;
                Ok(self.read(&answer, japanese_record))
            }
        }
    }

    pub async fn by_words(self, ask: Asker<'_>, title: String, author: Option<String>) -> Answer {
        let title = cql_words(&title);
        let author = author.map(|a| cql_words(&a)).filter(|a| !a.is_empty());
        let (by_title, and_author) = match self {
            Library::German => (format!("tit=\"{title}\""), "per="),
            Library::French => (format!("bib.title all \"{title}\""), "bib.author all "),
            Library::Spanish | Library::Swiss => {
                (format!("alma.title all \"{title}\""), "alma.creator all ")
            }
            _ => return Ok(Vec::new()),
        };
        let query = match author {
            Some(author) => format!("{by_title} and {and_author}\"{author}\""),
            None => by_title,
        };
        self.sru(ask, &query).await
    }

    /// Asks over SRU, the libraries' own protocol, for Dublin Core records.
    async fn sru(self, ask: Asker<'_>, query: &str) -> Answer {
        const ALMA: (&str, &str) = ("1.2", "dc");
        let (base, (version, schema)) = match self {
            Library::German => ("https://services.dnb.de/sru/dnb", ("1.1", "oai_dc")),
            Library::French => ("https://catalogue.bnf.fr/api/SRU", ("1.2", "dublincore")),
            Library::Spanish => ("https://catalogo.bne.es/view/sru/34BNE_INST", ALMA),
            Library::Swiss => ("https://swisscovery.slsp.ch/view/sru/41SLSP_NETWORK", ALMA),
            Library::Dutch => ("https://jsru.kb.nl/sru/sru", ("1.1", "dcx")),
            _ => return Err("not an SRU library".into()),
        };
        let mut params = vec![
            ("version", version),
            ("operation", "searchRetrieve"),
            ("query", query),
            ("recordSchema", schema),
            ("maximumRecords", "5"),
        ];
        if self == Library::Dutch {
            params.push(("x-collection", "GGC"));
        }
        let body = ask.get(address(base, &params)).await?;
        let doc = xml(&body)?;
        Ok(doc
            .descendants()
            .filter(|n| n.tag_name().name() == "recordData")
            .filter_map(|record| self.sru_record(record))
            .collect())
    }

    fn sru_record(self, record: roxmltree::Node) -> Option<BookSearchResult> {
        let dc = DublinCore::under(record);
        let line = TitleLine::read(dc.first("title")?)?;
        let mut people: Vec<&str> = dc.all("creator").filter(|p| is_author(p)).collect();
        // The Alma libraries file everybody as a contributor, the author first.
        if people.is_empty() && matches!(self, Library::Spanish | Library::Swiss) {
            people.extend(dc.all("contributor").take(1));
        }
        let mut authors: Vec<String> = Vec::new();
        for name in people.into_iter().map(clean_name) {
            if !name.is_empty() && !authors.contains(&name) {
                authors.push(name);
            }
        }
        if authors.is_empty() {
            authors.extend(line.statement);
        }
        let isbns = dc.isbns();
        Some(BookSearchResult {
            title: line.title,
            subtitle: line.subtitle,
            authors,
            first_publish_year: dc.first("date").and_then(year_in),
            isbn: isbns.first().cloned(),
            isbns,
            publisher: clean_publisher(&dc.all("publisher").collect::<Vec<_>>()),
            page_count: pages_in(dc.all("format")),
            language: first_language(dc.all("language")),
            sources: vec![self.name().into()],
            ..Default::default()
        })
    }

    fn read(
        self,
        records: &Value,
        reader: fn(&Value) -> Option<BookSearchResult>,
    ) -> Vec<BookSearchResult> {
        maps(records)
            .filter_map(reader)
            .map(|r| BookSearchResult {
                isbn: r.isbns.first().cloned(),
                sources: vec![self.name().into()],
                ..r
            })
            .collect()
    }
}

fn italian_record(r: &Value) -> Option<BookSearchResult> {
    let line = TitleLine::read(&text(&r["titolo"])?)?;
    let published = text(&r["pubblicazione"]);
    Some(BookSearchResult {
        title: line.title,
        subtitle: line.subtitle,
        authors: text(&r["autorePrincipale"])
            .map(|a| clean_name(&a))
            .or(line.statement)
            .into_iter()
            .collect(),
        first_publish_year: published.as_deref().and_then(year_in),
        isbns: isbns_in(text(&r["isbn"])),
        publisher: published.and_then(|p| clean_publisher(&[&p])),
        ..Default::default()
    })
}

/// Read from the MARC inside the record: the flat fields beside it run every
/// name and every form of the title together.
fn polish_record(r: &Value) -> Option<BookSearchResult> {
    let fields = &r["marc"]["fields"];
    let sub = |tag: &str, code: &str| subfields(fields, tag, code).into_iter().next();
    let title = trim_isbd(&sub("245", "a")?);
    if title.is_empty() {
        return None;
    }
    let mut numbers = subfields(fields, "020", "a");
    numbers.extend(text(&r["isbnIssn"]));
    Some(BookSearchResult {
        title,
        subtitle: sub("245", "b").map(|s| trim_isbd(&s)),
        authors: sub("100", "a").iter().map(|a| clean_name(a)).collect(),
        first_publish_year: text(&r["publicationYear"]).as_deref().and_then(year_in),
        isbns: isbns_in(numbers),
        publisher: sub("260", "b")
            .or_else(|| sub("264", "b"))
            .map(|p| trim_isbd(&p)),
        page_count: pages_in(sub("300", "a")),
        language: first_language(sub("041", "a").into_iter().chain(text(&r["language"]))),
        ..Default::default()
    })
}

/// Every subfield `code` of the fields `tag` in a MARC record's JSON form:
/// `[{"245": {"subfields": [{"a": …}]}}]`.
fn subfields(fields: &Value, tag: &str, code: &str) -> Vec<String> {
    maps(fields)
        .flat_map(|field| maps(&field[tag]["subfields"]))
        .filter_map(|sub| text(&sub[code]))
        .collect()
}

fn swedish_record(r: &Value) -> Option<BookSearchResult> {
    let line = TitleLine::read(&text(&r["title"])?)?;
    Some(BookSearchResult {
        title: line.title,
        subtitle: line.subtitle,
        authors: text(&r["creator"])
            .map(|a| clean_name(&a))
            .or(line.statement)
            .into_iter()
            .collect(),
        first_publish_year: text(&r["date"]).as_deref().and_then(year_in),
        isbns: isbns_in(texts(&r["isbn"])),
        publisher: text(&r["publisher"]).and_then(|p| clean_publisher(&[&p])),
        language: first_language(texts(&r["language"])),
        ..Default::default()
    })
}

fn norwegian_record(item: &Value) -> Option<BookSearchResult> {
    let m = &item["metadata"];
    let line = TitleLine::read(&text(&m["title"])?)?;
    let mut numbers = texts(&m["identifiers"]["isbn13"]);
    numbers.extend(texts(&m["identifiers"]["isbn10"]));
    Some(BookSearchResult {
        title: line.title,
        subtitle: line.subtitle,
        // Everyone who worked on it, with no roles; the author comes first.
        authors: text(&m["creators"]).iter().map(|n| clean_name(n)).collect(),
        first_publish_year: text(&m["originInfo"]["issued"])
            .as_deref()
            .and_then(year_in),
        isbns: isbns_in(numbers),
        publisher: text(&m["originInfo"]["publisher"]),
        page_count: m["pageCount"].as_i64(),
        language: first_language(maps(&m["languages"]).filter_map(|l| text(&l["code"]))),
        ..Default::default()
    })
}

fn japanese_record(r: &Value) -> Option<BookSearchResult> {
    let s = &r["summary"];
    Some(BookSearchResult {
        title: text(&s["title"])?,
        // "夏目,漱石,1867-1916 吉田,…": people by spaces, parts by commas.
        authors: text(&s["author"])
            .unwrap_or_default()
            .split(' ')
            .map(|person| {
                let name = person
                    .split(',')
                    .filter(|part| !part.contains(|c: char| c.is_ascii_digit()))
                    .collect::<Vec<_>>()
                    .join(" ");
                name.split(['／', '/']).next().unwrap_or("").trim().into()
            })
            .filter(|name: &String| !name.is_empty())
            .collect(),
        first_publish_year: text(&s["pubdate"]).as_deref().and_then(year_in),
        isbns: isbns_in(text(&s["isbn"])),
        cover_url: text(&s["cover"]),
        publisher: text(&s["publisher"]),
        ..Default::default()
    })
}

// ---- reading what librarians write ------------------------------------------

fn xml(body: &str) -> Result<roxmltree::Document<'_>, String> {
    roxmltree::Document::parse(body).map_err(|e| format!("unreadable XML: {e}"))
}

/// The Dublin Core elements under a node, whatever prefix they came with.
struct DublinCore(Vec<(String, String)>);

impl DublinCore {
    fn under(root: roxmltree::Node) -> Self {
        let mut values = Vec::new();
        for n in root.descendants().filter(roxmltree::Node::is_element) {
            let tag = n.tag_name();
            if !tag
                .namespace()
                .is_some_and(|ns| ns.starts_with("http://purl.org/dc/"))
            {
                continue;
            }
            // The German library's number for the record, which is built like
            // an ISBN-10, check digit and all.
            if n.attributes().any(|a| a.value().ends_with(":IDN")) {
                continue;
            }
            let text: String = n
                .descendants()
                .filter(roxmltree::Node::is_text)
                .filter_map(|t| t.text())
                .collect();
            let text = one_line(&text);
            if !text.is_empty() {
                values.push((tag.name().to_string(), text));
            }
        }
        DublinCore(values)
    }

    fn all(&self, name: &str) -> impl Iterator<Item = &str> {
        self.0
            .iter()
            .filter(move |(n, _)| n == name)
            .map(|(_, text)| text.as_str())
    }

    fn first(&self, name: &str) -> Option<&str> {
        self.all(name).next()
    }

    fn isbns(&self) -> Vec<String> {
        isbns_in(self.all("identifier"))
    }
}

fn one_line(text: &str) -> String {
    text.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// Every valid ISBN in `texts`, as ISBN-13. Handles "ISBN 978-3-596-29431-2
/// Broschur : EUR 18.00" and a bare ten digits.
///
/// Libraries number their own records too, and one number in eleven passes for
/// an ISBN-10. So ten bare digits count only when nothing better is there.
fn isbns_in<S: AsRef<str>>(texts: impl IntoIterator<Item = S>) -> Vec<String> {
    let (mut sure, mut bare) = (Vec::new(), Vec::new());
    for text in texts {
        let text = text.as_ref();
        let says_isbn = text.to_uppercase().contains("ISBN");
        for number in book_numbers(text) {
            let Some(isbn) = to_isbn13(&number) else {
                continue;
            };
            let labelled = says_isbn || number.contains('-') || number.len() >= 13;
            let list = if labelled { &mut sure } else { &mut bare };
            if !list.contains(&isbn) {
                list.push(isbn);
            }
        }
    }
    if sure.is_empty() { bare } else { sure }
}

/// The runs of ten to thirteen digits in `text`, with single spaces or hyphens
/// between them and perhaps an X at the end.
fn book_numbers(text: &str) -> Vec<String> {
    let c: Vec<char> = text.chars().collect();
    let part_of_number = |c: char| c.is_ascii_digit() || c == '-';
    let mut found = Vec::new();
    let mut i = 0;
    while i < c.len() {
        let starts = c[i].is_ascii_digit()
            && !(i > 0 && (part_of_number(c[i - 1]) || matches!(c[i - 1], 'x' | 'X')));
        if !starts {
            i += 1;
            continue;
        }
        let (mut count, mut at, mut end) = (1, i + 1, None);
        while count < 13 {
            let next = at + usize::from(matches!(c.get(at), Some(' ' | '-')));
            let Some(&ch) = c.get(next) else { break };
            let last = matches!(ch, 'x' | 'X');
            if !last && !ch.is_ascii_digit() {
                break;
            }
            count += 1;
            at = next + 1;
            if count >= 10 && !c.get(at).copied().is_some_and(part_of_number) {
                end = Some(at);
            }
            if last {
                break;
            }
        }
        match end {
            Some(end) => {
                found.push(c[i..end].iter().collect());
                i = end;
            }
            None => i += 1,
        }
    }
    found
}

/// Whether nothing that could belong to a word starts `rest`.
fn word_ends(rest: &str) -> bool {
    !rest.starts_with(|c: char| c.is_ascii_alphanumeric() || c == '_')
}

/// The year in "2019-05-17", "cop. 1972", "200306", "[2015]". None for a year
/// no printed book can have.
fn year_in(text: &str) -> Option<i64> {
    let mut rest = text;
    while let Some(start) = rest.find(|c: char| c.is_ascii_digit()) {
        rest = &rest[start..];
        let len = rest
            .find(|c: char| !c.is_ascii_digit())
            .unwrap_or(rest.len());
        let (digits, after) = rest.split_at(len);
        if (len == 4 || (matches!(len, 6 | 8) && word_ends(after)))
            && let Ok(year @ 1400..=2099) = digits[..4].parse()
        {
            return Some(year);
        }
        rest = after;
    }
    None
}

/// The page count in "843 Seiten", "1 vol. (790 p.) ; 23 cm", "647 pages".
/// Pages numbered apart ("4, 156, [1] s.") count as the longest run.
fn pages_in<S: AsRef<str>>(formats: impl IntoIterator<Item = S>) -> Option<i64> {
    formats.into_iter().find_map(|text| {
        let text = text.as_ref().to_ascii_lowercase();
        let (at, _) = text
            .char_indices()
            .find(|&(i, _)| says_pages(&text[i..]) && !page_runs(&text[..i]).is_empty())?;
        page_runs(&text[..at])
            .into_iter()
            .max()
            .filter(|&pages| pages > 0)
    })
}

/// Whether `rest` starts with a word or abbreviation for "pages".
fn says_pages(rest: &str) -> bool {
    rest.starts_with("pag")
        || rest.starts_with("seiten")
        || ["p", "s", "str", "bl"]
            .iter()
            .any(|unit| rest.strip_prefix(unit).is_some_and(word_ends))
}

/// The numbers `text` ends with: "4, 156, [1]".
fn page_runs(text: &str) -> Vec<i64> {
    let mut runs = Vec::new();
    let mut rest = text.trim_end();
    loop {
        let number = rest.strip_suffix(']').unwrap_or(rest);
        let before = number.trim_end_matches(|c: char| c.is_ascii_digit());
        let digits = &number[before.len()..];
        if digits.is_empty() || digits.len() > 5 {
            return runs;
        }
        runs.extend(digits.parse::<i64>());
        let before = before.strip_suffix('[').unwrap_or(before);
        rest = before.trim_end_matches(|c: char| c == ',' || c.is_whitespace());
        if rest.len() == before.len() {
            return runs;
        }
    }
}

/// A library's title line, taken apart: "Title : subtitle / who wrote it ; who
/// translated it".
#[derive(Debug, PartialEq)]
struct TitleLine {
    title: String,
    subtitle: Option<String>,
    /// Who wrote it, when that is a plain name.
    statement: Option<String>,
}

impl TitleLine {
    fn read(raw: &str) -> Option<Self> {
        // The marks around a word that is not used for sorting.
        let unmarked = raw.replace(['\u{98}', '\u{9c}', '\u{88}', '\u{89}'], "");
        let mut text = unmarked.trim();
        // The German library starts with the series or original title: "[Mann] ; ".
        if text.starts_with('[')
            && let Some((_, rest)) = text.split_once(']')
            && let Some(rest) = rest.trim_start().strip_prefix(';')
        {
            text = rest.trim_start();
        }
        let text = without_kind(text);

        let (names, statement) = match text.split_once(" / ") {
            Some((before, after)) if !before.is_empty() => {
                (before, after.split("; ").next().map(str::trim))
            }
            _ => (text.as_str(), None),
        };
        let (title, subtitle) = match names.split_once(" : ") {
            Some((title, subtitle)) if !title.is_empty() => (title, Some(trim_isbd(subtitle))),
            _ => (names, None),
        };
        let title = trim_isbd(title);
        // "Mircea Cărtărescu", but not "ed. by the Institute for …".
        let is_name = |s: &&str| {
            (2..=4).contains(&s.split(' ').count())
                && s.split(' ').all(|w| w.starts_with(char::is_uppercase))
        };
        (!title.is_empty()).then(|| TitleLine {
            title,
            subtitle: subtitle.filter(|s| !s.is_empty()),
            statement: statement.filter(is_name).map(String::from),
        })
    }
}

/// Without "[Texto impreso]" or "[Text (visual) ; unmediated]", which say what
/// kind of thing it is.
fn without_kind(text: &str) -> String {
    for (at, _) in text.match_indices('[') {
        let inside = &text[at + 1..];
        let is_kind = ["Text", "text", "Micro", "micro", "Recurso", "recurso"]
            .iter()
            .any(|kind| inside.starts_with(kind));
        if is_kind && let Some(end) = inside.find(']') {
            return format!("{}{}", text[..at].trim_end(), &inside[end + 1..]);
        }
    }
    text.to_string()
}

/// Without the punctuation a cataloguer ends a field with.
fn trim_isbd(text: &str) -> String {
    text.trim_matches(|c: char| c.is_whitespace() || matches!(c, ',' | ':' | ';' | '/' | '='))
        .to_string()
}

/// Whether a creator is an author. Libraries note the role after the name, in
/// their own language; a creator with no role is one.
fn is_author(person: &str) -> bool {
    const OTHER_ROLES: &[&str] = &[
        "übersetz",
        "herausgeb",
        "illustrat",
        "vorwort",
        "nachwort",
        "erzähler",
        "sprecher",
        "traducteur",
        "éditeur",
        "préfac",
        "traduct",
        "editor",
        "translat",
    ];
    let person = person.to_lowercase();
    let last = person
        .rsplit(|c: char| !c.is_ascii_alphanumeric())
        .next()
        .unwrap_or("");
    !OTHER_ROLES.iter().any(|role| person.contains(role))
        && !matches!(last, "trl" | "ill" | "edt" | "nrt")
}

/// "Cărtărescu, Mircea (1956-....). Auteur du texte", "Mann, Thomas
/// [Verfasser]" and "Austen, Jane 1775-1817 (DE-588)118505173 aut" as a reader
/// would write them.
fn clean_name(raw: &str) -> String {
    let name = without_person_number(raw);
    let name = name.split(['(', '[', '<']).next().unwrap_or("");
    let name = without_dates(name)
        .trim()
        .trim_end_matches(|c: char| c.is_whitespace() || matches!(c, ',' | ';' | ':'));
    // A final full stop belongs to an initial ("Tolkien, J. R. R.").
    let name = match name.strip_suffix('.') {
        Some(rest)
            if rest
                .chars()
                .rev()
                .take(2)
                .filter(|c| c.is_alphabetic())
                .count()
                == 2 =>
        {
            rest
        }
        _ => name,
    };
    given_name_first(name)
}

/// Without the Spanish library's own number for the person ("XX1721208").
fn without_person_number(name: &str) -> String {
    name.split(' ')
        .filter(|word| {
            !word.strip_prefix("XX").is_some_and(|number| {
                !number.is_empty() && number.bytes().all(|b| b.is_ascii_digit())
            })
        })
        .collect::<Vec<_>>()
        .join(" ")
}

/// Cut off at the dates: "Austen, Jane 1775-1817", "Homer, ca. 750".
fn without_dates(name: &str) -> &str {
    let gap = |c: char| c == ',' || c.is_whitespace();
    for (at, _) in name.match_indices(gap) {
        let rest = name[at..].trim_start_matches(gap);
        let rest = match rest.strip_prefix("ca") {
            Some(r) => {
                let r = r.strip_prefix('.').unwrap_or(r);
                r.strip_prefix(' ').unwrap_or(r)
            }
            None => rest,
        };
        let after = rest.trim_start_matches(|c: char| c.is_ascii_digit());
        if matches!(rest.len() - after.len(), 3 | 4) && word_ends(after) {
            return &name[..at];
        }
    }
    name
}

/// "Călinescu, George" as "George Călinescu". Leaves "King, Jr." alone.
fn given_name_first(name: &str) -> String {
    const SUFFIXES: &[&str] = &[
        "Jr", "Sr", "II", "III", "IV", "PhD", "Ph.D", "Ph D", "Ph. D", "MD", "M.D", "M D", "M. D",
        "Inc", "Ltd",
    ];
    let has_suffix = name.split(',').skip(1).any(|part| {
        SUFFIXES.iter().any(|suffix| {
            part.trim_start()
                .strip_prefix(suffix)
                .is_some_and(word_ends)
        })
    });
    match name.split_once(',') {
        Some((family, given)) if !has_suffix => {
            let given = one_line(&given.replace(',', " "));
            format!("{given} {}", family.trim()).trim().to_string()
        }
        _ => name.trim().to_string(),
    }
}

/// The publisher in "Frankfurt am Main : Fischer Taschenbuch, 2025", "les
/// Éditions Noir sur blanc (Paris)" or the pair "Madrid", "Cátedra".
fn clean_publisher(values: &[&str]) -> Option<String> {
    let text = match values.iter().find_map(|v| v.split(" : ").nth(1)) {
        Some(after_place) => after_place.split(" ; ").next().unwrap_or(""),
        None => values.last()?,
    };
    let mut text = text.trim_end();
    if text.ends_with(')')
        && let Some(open) = text.rfind('(')
    {
        text = text[..open].trim_end();
    }
    let text = trim_isbd(without_year(text));
    (!text.is_empty()).then_some(text)
}

/// Cut off at a year of publication at the end: ", 2025", " cop. 1984", ", [2015]".
fn without_year(text: &str) -> &str {
    let end = text.strip_suffix('.').unwrap_or(text);
    let end = end.strip_suffix(']').unwrap_or(end);
    let before = end.trim_end_matches(|c: char| c.is_ascii_digit());
    if end.len() - before.len() != 4 {
        return text;
    }
    let before = before.strip_suffix('[').unwrap_or(before).trim_end();
    for mark in ["cop.", "cop", "©", "c", "p"] {
        // As a word of its own: not the end of "Penguin Group 2015".
        if let Some(rest) = before.strip_suffix(mark)
            && (rest.is_empty() || rest.ends_with(|c: char| c == ',' || c.is_whitespace()))
        {
            return rest.trim_end();
        }
    }
    before
}

/// Quotes would end the search term early, and a bare `*` or `?` is a wildcard.
fn cql_words(text: &str) -> String {
    one_line(&text.replace(['"', '\\', '*', '?', '=', '<', '>', '(', ')', '/'], " "))
}

// ---- JSON that may be any shape ---------------------------------------------

fn json(body: &str) -> Result<Value, String> {
    serde_json::from_str(body).map_err(|e| format!("unreadable JSON: {e}"))
}

async fn ask_json(ask: Asker<'_>, base: &str, query: &[(&str, &str)]) -> Result<Value, String> {
    json(&ask.get(address(base, query)).await?)
}

/// The objects in a list; nothing when it is not one.
fn maps(value: &Value) -> impl Iterator<Item = &Value> {
    value
        .as_array()
        .into_iter()
        .flatten()
        .filter(|v| v.is_object())
}

/// A string or number, or the first of a list of them.
fn text(value: &Value) -> Option<String> {
    let text = match value {
        Value::Array(list) => return text(list.first()?),
        Value::String(s) => s.trim().to_string(),
        Value::Number(n) => n.to_string(),
        _ => return None,
    };
    (!text.is_empty()).then_some(text)
}

fn texts(value: &Value) -> Vec<String> {
    match value {
        Value::Array(list) => list.iter().filter_map(text).collect(),
        one => text(one).into_iter().collect(),
    }
}

#[cfg(test)]
mod tests {
    //! Shortened copies of real answers, the same ones the app's tests read.
    //! Every library writes names, titles and page counts its own way; what is
    //! pinned is that all of them come out as a reader would write them.

    use std::time::Duration;

    use super::*;
    use crate::outbound::fake::{FakeWeb, Reply};

    fn asker(web: &FakeWeb) -> Asker<'_> {
        Asker {
            web,
            pause: Duration::ZERO,
        }
    }

    fn answers(body: impl Into<String>) -> FakeWeb {
        let body = body.into();
        FakeWeb::new(move |_| Reply::ok(body.clone()))
    }

    fn sru(dc: &str) -> String {
        format!(
            r#"<?xml version="1.0" encoding="UTF-8"?>
<searchRetrieveResponse xmlns="http://www.loc.gov/zing/srw/"><records><record>
<recordData><dc xmlns:dc="http://purl.org/dc/elements/1.1/">{dc}</dc></recordData>
</record></records></searchRetrieveResponse>"#
        )
    }

    async fn only(library: Library, body: impl Into<String>, isbn: &str) -> BookSearchResult {
        let web = answers(body);
        let mut found = library.by_isbn(asker(&web), isbn.into()).await.unwrap();
        assert_eq!(found.len(), 1);
        assert_eq!(found[0].sources, [library.name()]);
        found.remove(0)
    }

    #[tokio::test]
    async fn google_books() {
        let web = answers(
            r#"
<feed xmlns="http://www.w3.org/2005/Atom" xmlns:dc="http://purl.org/dc/terms">
<title type="text">Search results</title>
<entry><title type="text">Solenoid</title>
<link rel="http://schemas.google.com/books/2008/thumbnail" href="http://books.google.com/x"/>
<dc:creator>Mircea Cărtărescu</dc:creator><dc:date>2019-09-23</dc:date>
<dc:description>Genial &amp;amp; it&amp;#39;s long.</dc:description><dc:format>1275 pages</dc:format>
<dc:format>book</dc:format><dc:language>de</dc:language><dc:identifier>ga2WDwAAQBAJ</dc:identifier>
<dc:identifier>ISBN:9783552059634</dc:identifier>
<dc:identifier>ISBN:3552059636</dc:identifier>
<dc:publisher>Paul Zsolnay Verlag</dc:publisher><dc:subject>Fiction</dc:subject>
<dc:title>Solenoid</dc:title><dc:title>Roman</dc:title></entry></feed>"#
                .trim(),
        );
        let found = google_search(asker(&web), "isbn:9783552059634".into()).await;
        let [book] = &found.unwrap()[..] else {
            panic!("one entry")
        };
        assert_eq!(book.title, "Solenoid");
        assert_eq!(book.subtitle.as_deref(), Some("Roman"));
        assert_eq!(book.authors, ["Mircea Cărtărescu"]);
        assert_eq!(book.first_publish_year, Some(2019));
        assert_eq!(book.page_count, Some(1275));
        assert_eq!(book.language.as_deref(), Some("de"));
        assert_eq!(book.publisher.as_deref(), Some("Paul Zsolnay Verlag"));
        assert_eq!(book.isbns, ["9783552059634"], "one book, two spellings");
        assert_eq!(book.description.as_deref(), Some("Genial & it's long."));
        assert_eq!(
            book.cover_url.as_deref(),
            Some(
                "https://books.google.com/books/publisher/content/images/frontcover/\
                 ga2WDwAAQBAJ?fife=w800-h1200"
            )
        );
    }

    #[tokio::test]
    async fn google_books_without_a_thumbnail_has_no_cover_and_0_pages_is_unknown() {
        let web = answers(
            r#"<feed xmlns="http://www.w3.org/2005/Atom" xmlns:dc="http://purl.org/dc/terms">
<entry><dc:format>0 pages</dc:format><dc:identifier>abc</dc:identifier>
<dc:title>Dune</dc:title></entry></feed>"#,
        );
        let found = google_search(asker(&web), "dune".into()).await.unwrap();
        assert_eq!(found[0].cover_url, None);
        assert_eq!(found[0].page_count, None);
    }

    #[tokio::test]
    async fn open_library() {
        let web = answers(
            serde_json::json!({"docs": [
                {"key": "/works/OL45883W", "title": "Dune", "author_name": ["Herbert, Frank"],
                 "first_publish_year": 1965, "isbn": ["0441013597", "nonsense"],
                 "cover_i": 12345, "number_of_pages_median": 412,
                 "language": ["eng"]},
                {"key": "/works/OL3W", "title": "Many", "language": ["eng", "rum"]},
                {"key": "/works/OL2W", "title": ""}
            ]})
            .to_string(),
        );
        let found = open_library_search(asker(&web), "dune".into()).await;
        let [book, many] = &found.unwrap()[..] else {
            panic!("a record without a title is not a book")
        };
        assert_eq!(book.language.as_deref(), Some("en"));
        assert_eq!(many.language, None, "no telling which edition");
        assert_eq!(book.authors, ["Frank Herbert"]);
        assert_eq!(book.isbns, ["9780441013593"]);
        assert_eq!(book.cover_id, Some(12345));
        assert_eq!(book.page_count, Some(412));
    }

    #[tokio::test]
    async fn the_german_library() {
        let book = only(
            Library::German,
            sru(r#"
<dc:title>[Mann] ; Buddenbrooks : Verfall einer Familie : Roman / Thomas Mann ; mit einem Nachwort von Daniel Kehlmann</dc:title>
<dc:creator>Mann, Thomas [Verfasser]</dc:creator>
<dc:creator>Kehlmann, Daniel [Verfasser eines Nachworts]</dc:creator>
<dc:publisher>Frankfurt am Main : Fischer Taschenbuch</dc:publisher>
<dc:date>2025</dc:date>
<dc:identifier>978-3-596-29431-2 Broschur : EUR 18.00 (DE)</dc:identifier>
<dc:identifier xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:type="dnb:IDN">1362379786</dc:identifier><dc:language>ger</dc:language><dc:format>843 Seiten</dc:format>"#),
            "9783596294312",
        )
        .await;
        assert_eq!(book.title, "Buddenbrooks");
        assert_eq!(
            book.subtitle.as_deref(),
            Some("Verfall einer Familie : Roman")
        );
        assert_eq!(book.authors, ["Thomas Mann"]);
        assert_eq!(book.publisher.as_deref(), Some("Fischer Taschenbuch"));
        assert_eq!(book.isbns, ["9783596294312"]);
        assert_eq!(book.page_count, Some(843));
        assert_eq!(book.language.as_deref(), Some("de"));
    }

    #[tokio::test]
    async fn the_french_library_is_asked_for_both_forms_of_the_number() {
        let web = answers(sru("
<dc:title>Solénoïde / Mircea Cărtărescu ; traduit du roumain par Laure Hinckel</dc:title>
<dc:creator>Cărtărescu, Mircea (1956-....). Auteur du texte</dc:creator>
<dc:publisher>les Éditions Noir sur blanc (Paris)</dc:publisher>
<dc:date>2019</dc:date><dc:identifier>ISBN 9782882505804</dc:identifier>
<dc:format>1 vol. (790 p.) ; 23 cm</dc:format>"));
        let found = Library::French
            .by_isbn(asker(&web), "9782882505804".into())
            .await
            .unwrap();
        let asked = Url::parse(&web.asked()[0]).unwrap();
        assert!(asked.query_pairs().any(|(k, v)| k == "query"
            && v == r#"bib.isbn adj "9782882505804" or bib.isbn adj "2882505809""#));
        assert_eq!(found[0].title, "Solénoïde");
        assert_eq!(found[0].authors, ["Mircea Cărtărescu"]);
        assert_eq!(
            found[0].publisher.as_deref(),
            Some("les Éditions Noir sur blanc")
        );
        assert_eq!(found[0].page_count, Some(790));
    }

    #[tokio::test]
    async fn swisscovery_names_only_contributors_the_author_first() {
        let book = only(
            Library::Swiss,
            sru("
<dc:title>Pride and prejudice</dc:title>
<dc:contributor>Austen, Jane 1775-1817 (DE-588)118505173 aut</dc:contributor>
<dc:contributor>Jones, Vivien</dc:contributor><dc:date>2003</dc:date>
<dc:identifier>169005909</dc:identifier>
<dc:identifier>0141439513</dc:identifier>"),
            "9780141439518",
        )
        .await;
        assert_eq!(book.authors, ["Jane Austen"]);
        assert_eq!(book.isbns, ["9780141439518"]);
    }

    #[tokio::test]
    async fn the_spanish_library_gives_the_place_and_the_publisher_apart() {
        let book = only(
            Library::Spanish,
            sru("
<dc:title>Cien años de soledad [Texto impreso]</dc:title>
<dc:contributor>García Márquez, Gabriel 1927-2014</dc:contributor>
<dc:publisher>Madrid</dc:publisher><dc:publisher>Cátedra</dc:publisher>
<dc:date>1984</dc:date>"),
            "9788437604947",
        )
        .await;
        assert_eq!(book.title, "Cien años de soledad");
        assert_eq!(book.authors, ["Gabriel García Márquez"]);
        assert_eq!(book.publisher.as_deref(), Some("Cátedra"));
    }

    #[tokio::test]
    async fn the_italian_libraries() {
        let book = only(
            Library::Italian,
            serde_json::json!({"numFound": 1, "briefRecords": [{
                "isbn": "978-88-06-21935-2",
                "autorePrincipale": "Levi, Primo <1919-1987>",
                "titolo": "Se questo è un uomo / Primo Levi ; postfazione di Cesare Segre",
                "pubblicazione": "Torino : Einaudi, 2015"
            }]})
            .to_string(),
            "9788806219352",
        )
        .await;
        assert_eq!(book.title, "Se questo è un uomo");
        assert_eq!(book.authors, ["Primo Levi"]);
        assert_eq!(book.publisher.as_deref(), Some("Einaudi"));
        assert_eq!(book.first_publish_year, Some(2015));
        assert_eq!(book.isbn.as_deref(), Some("9788806219352"));
    }

    #[tokio::test]
    async fn the_polish_library_from_the_marc_in_the_record() {
        let book = only(
            Library::Polish,
            serde_json::json!({"bibs": [{
                "publicationYear": "2007",
                "isbnIssn": "9788308041086",
                "title": "Wspomnienia z Kornwalii 1947-1957 / Wspomnienia z Kornwalii",
                "marc": {"fields": [
                    {"001": "b0000002199908"},
                    {"041": {"subfields": [{"a": "pol"}, {"h": "fre"}]}},
                    {"100": {"subfields": [{"a": "Kossak, Zofia"}, {"d": "(1889-1968)"}]}},
                    {"245": {"subfields": [{"a": "Wspomnienia z Kornwalii 1947-1957 /"}]}},
                    {"260": {"subfields": [{"a": "Kraków :"}, {"b": "Wydawnictwo Literackie,"}]}},
                    {"300": {"subfields": [{"a": "255, [4] s. :"}]}}
                ]}
            }]})
            .to_string(),
            "9788308041086",
        )
        .await;
        assert_eq!(book.title, "Wspomnienia z Kornwalii 1947-1957");
        assert_eq!(book.authors, ["Zofia Kossak"]);
        assert_eq!(book.publisher.as_deref(), Some("Wydawnictwo Literackie"));
        assert_eq!(book.page_count, Some(255));
        assert_eq!(book.language.as_deref(), Some("pl"));
    }

    #[tokio::test]
    async fn the_swedish_libraries() {
        let book = only(
            Library::Swedish,
            serde_json::json!({"xsearch": {"list": [{
                "title": "Män som hatar kvinnor",
                "creator": "Larsson, Stieg, 1954-2004",
                "isbn": ["9113014080", "9789113014081"],
                "publisher": ["Stockholm : Norstedt", "Smedjebacken : Scandbook"],
                "date": "2005",
                "language": "swe"
            }]}})
            .to_string(),
            "9789113014081",
        )
        .await;
        assert_eq!(book.title, "Män som hatar kvinnor");
        assert_eq!(book.authors, ["Stieg Larsson"]);
        assert_eq!(book.publisher.as_deref(), Some("Norstedt"));
        assert_eq!(book.isbns, ["9789113014081"]);
        assert_eq!(book.language.as_deref(), Some("sv"));
    }

    #[tokio::test]
    async fn the_norwegian_library() {
        let book = only(
            Library::Norwegian,
            serde_json::json!({"_embedded": {"items": [{"metadata": {
                "title": "Kurtby",
                "creators": ["Loe, Erlend", "Hiorthøy, Kim"],
                "identifiers": {"isbn13": ["9788202289331"]},
                "originInfo": {"publisher": "Cappelen Damm", "issued": "2008"},
                "pageCount": 117,
                "languages": [{"code": "nob"}]
            }}]}})
            .to_string(),
            "9788202289331",
        )
        .await;
        assert_eq!(book.authors, ["Erlend Loe"]);
        assert_eq!(book.page_count, Some(117));
        assert_eq!(book.language.as_deref(), Some("no"));
        assert_eq!(book.isbns, ["9788202289331"]);
    }

    #[tokio::test]
    async fn openbd_answers_null_for_a_book_it_does_not_know() {
        let web = answers("[null]");
        let isbn = "9784101010014";
        let found = Library::Japanese.by_isbn(asker(&web), isbn.into()).await;
        assert!(found.unwrap().is_empty());

        let book = only(
            Library::Japanese,
            serde_json::json!([{"summary": {
                "isbn": "9784101010014", "title": "吾輩は猫である", "publisher": "新潮社",
                "pubdate": "200306", "cover": "", "author": "夏目,漱石,1867-1916"
            }}])
            .to_string(),
            isbn,
        )
        .await;
        assert_eq!(book.authors, ["夏目 漱石"]);
        assert_eq!(book.first_publish_year, Some(2003));
        assert_eq!(book.cover_url, None);
    }

    #[tokio::test]
    async fn a_page_that_is_not_a_record_counts_as_no_answer() {
        let web = answers("<html><body>Sorry");
        for library in LIBRARIES {
            let answer = library.by_isbn(asker(&web), "9780441013593".into()).await;
            assert!(answer.is_err(), "{library:?}");
        }
        assert!(google_search(asker(&web), "x".into()).await.is_err());
        assert!(open_library_search(asker(&web), "x".into()).await.is_err());
    }

    #[tokio::test]
    async fn quotes_in_a_title_cannot_break_out_of_the_search_term() {
        let web = answers(sru(""));
        Library::German
            .by_words(
                asker(&web),
                "Say \"Aloha\" and tit=*".into(),
                Some("Ann \"X\"".into()),
            )
            .await
            .unwrap();
        let asked = Url::parse(&web.asked()[0]).unwrap();
        assert!(
            asked
                .query_pairs()
                .any(|(k, v)| k == "query" && v == r#"tit="Say Aloha and tit" and per="Ann X""#)
        );
    }

    #[test]
    fn names() {
        assert_eq!(
            clean_name("Tolkien, J. R. R. 1892-1973"),
            "J. R. R. Tolkien"
        );
        assert_eq!(clean_name("Homer"), "Homer");
        assert_eq!(
            clean_name("Borges, Jorge Luis XX872931"),
            "Jorge Luis Borges"
        );
        assert_eq!(clean_name("Hinckel, Laure."), "Laure Hinckel");
        assert_eq!(
            given_name_first("Martin Luther King, Jr."),
            "Martin Luther King, Jr."
        );
        assert_eq!(given_name_first("Mircea Cărtărescu"), "Mircea Cărtărescu");
        assert!(!is_author("Jones, Vivien edt"));
        assert!(!is_author("Kehlmann, Daniel [Übersetzer]"));
        assert!(is_author("Bill, Max"));
    }

    #[test]
    fn publishers() {
        assert_eq!(
            clean_publisher(&["Paris : Seuil, cop. 1984"]).as_deref(),
            Some("Seuil")
        );
        assert_eq!(
            clean_publisher(&["Penguin Group 2015"]).as_deref(),
            Some("Penguin Group")
        );
        assert_eq!(
            clean_publisher(&["Einaudi, [2015]."]).as_deref(),
            Some("Einaudi")
        );
        assert_eq!(
            clean_publisher(&["Éditions 10/18"]).as_deref(),
            Some("Éditions 10/18")
        );
        assert_eq!(clean_publisher(&[]), None);
    }

    #[test]
    fn isbns_in_running_text() {
        assert_eq!(isbns_in(["ISBN 3-442-77115-3 kart."]), ["9783442771158"]);
        assert_eq!(
            isbns_in(["1272076091", "ISBN 978-3-442-77115-8"]),
            ["9783442771158"],
            "a record number that happens to pass the check"
        );
        assert_eq!(isbns_in(["0141439513"]), ["9780141439518"]);
        assert_eq!(isbns_in(["080442957X (pbk)"]), ["9780804429573"]);
        assert!(isbns_in(["1272076092", "(OCoLC)434639662"]).is_empty());
        assert!(isbns_in(["97804410135931234"]).is_empty());
    }

    #[test]
    fn years_and_pages() {
        assert_eq!(year_in("cop. 1972"), Some(1972));
        assert_eq!(year_in("[2015]"), Some(2015));
        assert_eq!(year_in("20190517"), Some(2019));
        assert_eq!(year_in("[s.a.]"), None);
        assert_eq!(year_in("19991"), None);
        assert_eq!(pages_in(["pdf", "4, 156, [1] s."]), Some(156));
        assert_eq!(pages_in(["647 pages"]), Some(647));
        assert_eq!(pages_in(["23 cm"]), None);
        assert_eq!(pages_in(["2 sprsm"]), None);
    }
}
