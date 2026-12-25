//! The only way out to the internet for book lookups: which hosts may be asked,
//! and how much of an answer is read.
//!
//! A search result travels through the browser and comes back with an address
//! in it (`cover_url`), and what is fetched from there is stored and served.
//! Without a list of hosts that would let any signed-in account read whatever
//! the server can reach on its own network.

use std::time::Duration;

use futures_util::future::BoxFuture;
use reqwest::Url;

/// The largest catalogue answer read. A page of twenty results is far below it.
const MAX_ANSWER: usize = 8 * 1024 * 1024;

/// The largest cover downloaded.
pub const MAX_COVER: usize = 10 * 1024 * 1024;

/// The hosts that serve covers: the only ones a `cover_url` may name.
const COVER_HOSTS: &[&str] = &[
    "covers.openlibrary.org",
    "books.google.com",
    "cover.openbd.jp",
];

const CATALOGUE_HOSTS: &[&str] = &[
    "openlibrary.org",
    "www.google.com",
    "services.dnb.de",
    "catalogue.bnf.fr",
    "catalogo.bne.es",
    "opac.sbn.it",
    "data.bn.org.pl",
    "jsru.kb.nl",
    "libris.kb.se",
    "api.nb.no",
    "api.openbd.jp",
    "swisscovery.slsp.ch",
];

/// The French library refuses requests that do not say what they are.
const USER_AGENT: &str = "book-library/1.0";

/// `url`'s host, when it is a plain https address: no login, no other port.
fn plain_host(url: &Url) -> Option<&str> {
    let plain = url.scheme() == "https"
        && url.port().is_none()
        && url.username().is_empty()
        && url.password().is_none();
    if plain { url.host_str() } else { None }
}

pub fn is_cover_address(url: &Url) -> bool {
    plain_host(url).is_some_and(|h| COVER_HOSTS.contains(&h))
}

/// Whether `url` may be fetched at all. Open Library keeps its covers at the
/// Internet Archive and sends requests on to it.
pub fn is_known_address(url: &Url) -> bool {
    plain_host(url).is_some_and(|h| {
        COVER_HOSTS.contains(&h)
            || CATALOGUE_HOSTS.contains(&h)
            || h == "archive.org"
            || h.ends_with(".us.archive.org")
    })
}

/// The client for every lookup. It follows a redirect only to a host that could
/// have been asked in the first place.
///
/// The timeouts matter: a plain `Client::new()` has none, and an upstream that
/// accepts the connection and then stops talking would hold the handler open.
pub fn http_client() -> reqwest::Client {
    reqwest::Client::builder()
        .timeout(Duration::from_secs(20))
        .connect_timeout(Duration::from_secs(10))
        .redirect(reqwest::redirect::Policy::custom(|attempt| {
            if attempt.previous().len() > 5 {
                attempt.error("too many redirects")
            } else if is_known_address(attempt.url()) {
                attempt.follow()
            } else {
                attempt.stop()
            }
        }))
        .build()
        .expect("the HTTP client has no settings that can fail")
}

/// Fetches one address. A trait so that tests answer in place of the network.
pub trait Web: Send + Sync {
    /// The status and body, or why there was no answer. A body over `limit`
    /// bytes is an error.
    fn get(&self, url: Url, limit: usize) -> BoxFuture<'_, Result<(u16, Vec<u8>), String>>;
}

impl Web for reqwest::Client {
    fn get(&self, url: Url, limit: usize) -> BoxFuture<'_, Result<(u16, Vec<u8>), String>> {
        Box::pin(async move {
            if !is_known_address(&url) {
                return Err("not an address that lookups may use".into());
            }
            let res = reqwest::Client::get(self, url)
                .header(reqwest::header::USER_AGENT, USER_AGENT)
                .send()
                .await
                .map_err(|e| e.to_string())?;
            Ok((res.status().as_u16(), read_up_to(res, limit).await?))
        })
    }
}

/// The body, given up on as soon as it is larger than `limit`, whatever length
/// the header promised.
async fn read_up_to(mut res: reqwest::Response, limit: usize) -> Result<Vec<u8>, String> {
    let mut body = Vec::new();
    while let Some(chunk) = res.chunk().await.map_err(|e| e.to_string())? {
        if body.len() + chunk.len() > limit {
            return Err(format!("the answer is over {limit} bytes"));
        }
        body.extend_from_slice(&chunk);
    }
    Ok(body)
}

/// Asks catalogues for text.
#[derive(Clone, Copy)]
pub struct Asker<'a> {
    pub web: &'a dyn Web,
    /// How long a busy catalogue is left alone before it is asked again.
    pub pause: Duration,
}

impl Asker<'_> {
    /// The body as UTF-8, whatever the header says: half of the libraries leave
    /// the charset out.
    ///
    /// Anything but a 200 is an error, so "does not have the book" and "did not
    /// answer" stay apart. A busy catalogue (429, 5xx) is asked once more.
    pub async fn get(&self, url: Url) -> Result<String, String> {
        let mut asked_before = false;
        loop {
            let (status, body) = self.web.get(url.clone(), MAX_ANSWER).await?;
            if status == 200 {
                let text = String::from_utf8_lossy(&body);
                return Ok(text.trim_start_matches('\u{feff}').to_string());
            }
            let busy = status == 429 || status >= 500;
            if !busy || asked_before {
                return Err(format!("HTTP {status}"));
            }
            asked_before = true;
            tokio::time::sleep(self.pause).await;
        }
    }
}

/// A network made of a function, for tests.
#[cfg(test)]
pub mod fake {
    use super::*;

    pub enum Reply {
        Status(u16, Vec<u8>),
        /// The connection fails.
        Dead,
        /// The connection stays open and says nothing.
        Never,
    }

    impl Reply {
        pub fn ok(body: String) -> Self {
            Reply::Status(200, body.into_bytes())
        }
    }

    type Answers = dyn Fn(&Url) -> Reply + Send + Sync;

    pub struct FakeWeb {
        answers: Box<Answers>,
        asked: std::sync::Mutex<Vec<Url>>,
    }

    impl FakeWeb {
        pub fn new(answers: impl Fn(&Url) -> Reply + Send + Sync + 'static) -> Self {
            FakeWeb {
                answers: Box::new(answers),
                asked: Default::default(),
            }
        }

        pub fn asked(&self) -> Vec<String> {
            let asked = self.asked.lock().unwrap();
            asked.iter().map(Url::to_string).collect()
        }

        /// Everybody asked, each once, in alphabetical order.
        pub fn hosts(&self) -> Vec<String> {
            let asked = self.asked.lock().unwrap();
            let hosts: std::collections::BTreeSet<_> =
                asked.iter().filter_map(Url::host_str).collect();
            hosts.into_iter().map(String::from).collect()
        }
    }

    impl Web for FakeWeb {
        fn get(&self, url: Url, _limit: usize) -> BoxFuture<'_, Result<(u16, Vec<u8>), String>> {
            // The real one would refuse it.
            assert!(is_known_address(&url), "{url} is not on the list");
            let reply = (self.answers)(&url);
            self.asked.lock().unwrap().push(url);
            Box::pin(async move {
                match reply {
                    Reply::Status(status, body) => Ok((status, body)),
                    Reply::Dead => Err("connection refused".into()),
                    Reply::Never => std::future::pending().await,
                }
            })
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn url(s: &str) -> Url {
        Url::parse(s).unwrap()
    }

    #[test]
    fn a_cover_comes_from_a_cover_host_or_not_at_all() {
        assert!(is_cover_address(&url(
            "https://books.google.com/books/content?id=x"
        )));
        assert!(is_cover_address(&url(
            "https://covers.openlibrary.org/b/id/1-L.jpg"
        )));
        for bad in [
            "http://books.google.com/x",
            "https://books.google.com:8443/x",
            "https://books.google.com@10.0.0.1/x",
            "https://user@books.google.com/x",
            "https://books.google.com.evil.example/x",
            "https://evil.example/books.google.com",
            "https://127.0.0.1/x",
            "https://[::1]/x",
            "https://archive.org/x",
            "file:///etc/passwd",
        ] {
            assert!(!is_cover_address(&url(bad)), "{bad}");
        }
    }

    #[test]
    fn redirects_reach_the_archive_but_nothing_that_only_looks_like_it() {
        assert!(is_known_address(&url(
            "https://ia800500.us.archive.org/view_archive.php"
        )));
        assert!(!is_known_address(&url(
            "https://evilus.archive.org.example/"
        )));
        assert!(!is_known_address(&url("https://notarchive.org/")));
        assert!(!is_known_address(&url("http://169.254.169.254/latest")));
    }

    #[tokio::test]
    async fn an_unknown_address_is_refused_before_it_is_asked() {
        let refused = Web::get(&http_client(), url("https://127.0.0.1/x"), 10).await;
        assert!(refused.unwrap_err().contains("not an address"));
    }

    #[tokio::test]
    async fn an_answer_over_the_limit_is_not_read() {
        let answer = || reqwest::Response::from(axum::http::Response::new("0123456789"));
        assert_eq!(read_up_to(answer(), 10).await.unwrap().len(), 10);
        assert!(read_up_to(answer(), 9).await.is_err());
    }
}
