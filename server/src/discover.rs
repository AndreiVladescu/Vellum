//! Book discovery: search the online metadata sources and add a chosen result
//! as a real book (the console's search flow; the app has its own client).

use axum::Json;
use axum::extract::{Path, Query, State};
use serde::Deserialize;

use crate::AppState;
use crate::access::book_access;
use crate::auth::AuthUser;
use crate::books::{BookDto, fetch_book};
use crate::error::{AppError, AppResult};
use crate::metadata::{self, BookSearchResult, Catalogues, Unreachable};

#[derive(Deserialize)]
pub struct SearchQuery {
    pub q: String,
}

/// Search the online catalogues. Requires a logged-in user.
///
/// 502 when none of them answered, which is worth another try; an empty list
/// means that nobody knows the book. Either way one can be created by hand.
pub async fn search(
    State(state): State<AppState>,
    user: AuthUser,
    Query(query): Query<SearchQuery>,
) -> AppResult<Json<Vec<BookSearchResult>>> {
    // Per-user cap: a misbehaving client can't burn the shared outbound quota
    // of the catalogues with a fan-out of searches.
    if !state.search_limiter.check(&user.id) {
        return Err(AppError::TooManyRequests(
            "too many searches — slow down".into(),
        ));
    }
    let q = query.q.trim();
    if q.is_empty() {
        return Ok(Json(Vec::new()));
    }
    match Catalogues::new(&state.http).search(q, None).await {
        Ok(found) => Ok(Json(found)),
        Err(Unreachable) => {
            log_unreachable();
            Err(AppError::BadGateway(
                "No online catalogue answered. Try again later, or fill in the details yourself."
                    .into(),
            ))
        }
    }
}

fn log_unreachable() {
    tracing::warn!("no online book catalogue answered; is the server offline?");
}

#[derive(Deserialize)]
pub struct AnalyzeInput {
    #[serde(default)]
    pub filename: Option<String>,
    #[serde(default)]
    pub query: Option<String>,
}

/// Propose metadata for a not-yet-created book without saving anything: parse
/// the file name (if given) for the `Author(s) - Title-Publisher (Year)`
/// convention, run one online search, and merge them — file-name
/// author/year/publisher win (they describe this exact edition), the rest comes
/// from the match. The console pre-fills its Add-book form with the result, then
/// posts it back to `from-search` to actually create the book.
pub async fn analyze(
    State(state): State<AppState>,
    _user: AuthUser,
    Json(input): Json<AnalyzeInput>,
) -> AppResult<Json<BookSearchResult>> {
    let parsed = input.filename.as_deref().map(|f| {
        let stem = std::path::Path::new(f)
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or(f);
        metadata::parse_filename(stem)
    });

    // Pick the online query: an explicit one, else the parsed title + author.
    let (query, author) = match input.query.as_deref().map(str::trim) {
        Some(q) if !q.is_empty() => (q.to_string(), None),
        _ => parsed
            .as_ref()
            .map(|p| (p.title.clone().unwrap_or_default(), p.authors.first()))
            .unwrap_or_default(),
    };

    let catalogues = Catalogues::new(&state.http);
    let online = if query.trim().is_empty() {
        None
    } else {
        catalogues
            .search(query.trim(), author.map(String::as_str))
            .await
            .unwrap_or_else(|Unreachable| {
                log_unreachable();
                Vec::new()
            })
            .into_iter()
            .next()
    };

    let mut result = online.unwrap_or_default();
    if let Some(p) = parsed {
        if !p.authors.is_empty() {
            result.authors = p.authors;
        }
        if p.year.is_some() {
            result.first_publish_year = p.year;
        }
        if p.publisher.is_some() {
            result.publisher = p.publisher;
        }
        if result.title.is_empty()
            && let Some(t) = p.title
        {
            result.title = t;
        }
    }
    if result.title.is_empty() {
        result.title = query.trim().to_string();
    }

    // A description makes the form preview nicer.
    result.description = catalogues.description_of(&result).await;

    Ok(Json(result))
}

/// Create a book from a chosen search result: fetch its description and cover,
/// then store it (owned by the caller) with its authors and a few genres.
pub async fn add_from_search(
    State(state): State<AppState>,
    user: AuthUser,
    Json(result): Json<BookSearchResult>,
) -> AppResult<Json<BookDto>> {
    if result.title.trim().is_empty() {
        return Err(AppError::BadRequest("title is required".into()));
    }
    let id = uuid::Uuid::new_v4().to_string();

    let catalogues = Catalogues::new(&state.http);
    // What was posted may have been edited in the form, so it is not replaced.
    let description = match &result.description {
        Some(d) => Some(d.clone()),
        None => catalogues.description_of(&result).await,
    };
    let cover_path = match catalogues.download_cover(&result).await {
        Some(bytes) => crate::blobs::store_new_cover(&state, &id, &bytes).await,
        None => None,
    };

    sqlx::query(
        "INSERT INTO book (id, title, subtitle, description, isbn, publisher, \
            published_year, page_count, cover_path, language, owner_id) \
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
    )
    .bind(&id)
    .bind(result.title.trim())
    .bind(&result.subtitle)
    .bind(&description)
    .bind(&result.isbn)
    .bind(&result.publisher)
    .bind(result.first_publish_year)
    .bind(result.page_count)
    .bind(&cover_path)
    // Posted by the console, so it is read again like anything else.
    .bind(
        result
            .language
            .as_deref()
            .and_then(crate::language::language_code),
    )
    .bind(&user.id)
    .execute(&state.db)
    .await?;

    for (position, name) in result.authors.iter().enumerate() {
        let author_id = id_for_name(&state, "author", name).await?;
        sqlx::query(
            "INSERT OR IGNORE INTO book_author (book_id, author_id, position) VALUES (?, ?, ?)",
        )
        .bind(&id)
        .bind(&author_id)
        .bind(position as i64)
        .execute(&state.db)
        .await?;
    }

    // Open Library subjects are noisy; keep a few short, clean ones as genres.
    for name in result
        .subjects
        .iter()
        .filter(|s| s.len() <= 28 && !s.contains(':'))
        .take(3)
    {
        let genre_id = id_for_name(&state, "genre", name).await?;
        sqlx::query("INSERT OR IGNORE INTO book_genre (book_id, genre_id) VALUES (?, ?)")
            .bind(&id)
            .bind(&genre_id)
            .execute(&state.db)
            .await?;
    }

    Ok(Json(fetch_book(&state, &id).await?.0))
}

/// Fill a book's *empty* fields from an online metadata lookup: by its ISBN when
/// it has one, else by its title (plus its first author, if it already has one),
/// where only a match with the same title counts. Never overwrites values the
/// user set — every column uses COALESCE and authors / genres are only added when
/// the book has none. Used when a book is created by title alone or gets a file
/// uploaded, so the shelf fills itself in. A missing match or a source error
/// leaves the book untouched (returns it unchanged).
pub async fn enrich(
    State(state): State<AppState>,
    user: AuthUser,
    Path(id): Path<String>,
) -> AppResult<Json<BookDto>> {
    let access = book_access(&state, &user, &id).await?;
    if !access.can_view() {
        return Err(AppError::NotFound("book not found".into()));
    }
    if !access.can_edit() {
        return Err(AppError::Forbidden(
            "you have read-only access to this book".into(),
        ));
    }

    let book = fetch_book(&state, &id).await?.0;
    let author_count: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM book_author WHERE book_id = ?")
            .bind(&id)
            .fetch_one(&state.db)
            .await?;
    let genre_count: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM book_genre WHERE book_id = ?")
        .bind(&id)
        .fetch_one(&state.db)
        .await?;

    let need_author = author_count == 0;
    let need_genre = genre_count == 0;
    let need_desc = book.description.is_none();
    let need_cover = book.cover_path.is_none();
    // Nothing to fill — skip the network round-trip entirely.
    if !(need_author
        || need_genre
        || need_desc
        || need_cover
        || book.published_year.is_none()
        || book.publisher.is_none()
        || book.isbn.is_none()
        || book.page_count.is_none()
        || book.subtitle.is_none()
        || book.language.is_none())
    {
        return Ok(Json(book));
    }

    let first_author: Option<String> = sqlx::query_scalar(
        "SELECT a.name FROM author a JOIN book_author ba ON ba.author_id = a.id \
         WHERE ba.book_id = ? ORDER BY ba.position LIMIT 1",
    )
    .bind(&id)
    .fetch_optional(&state.db)
    .await?;

    let catalogues = Catalogues::new(&state.http);
    let top = match catalogues
        .for_book(book.isbn.as_deref(), &book.title, first_author.as_deref())
        .await
        .unwrap_or_else(|Unreachable| {
            log_unreachable();
            None
        }) {
        Some(top) => top,
        None => {
            // No online match — still salvage a cover from the PDF if we can.
            if need_cover && let Some(rel) = crate::blobs::render_pdf_cover(&state, &id).await {
                sqlx::query(
                    "UPDATE book SET cover_path = ?, updated_at = datetime('now') WHERE id = ?",
                )
                .bind(&rel)
                .bind(&id)
                .execute(&state.db)
                .await?;
            }
            return fetch_book(&state, &id).await;
        }
    };

    // Fetch the description separately (Open Library) only when we still need it.
    let description = if need_desc {
        catalogues.description_of(&top).await
    } else {
        None
    };

    // Cover, preferring the PDF's own first page and only reaching for an online
    // cover when the book has no PDF to render (or no renderer is installed).
    let mut cover_path: Option<String> = None;
    if need_cover {
        if let Some(rel) = crate::blobs::render_pdf_cover(&state, &id).await {
            cover_path = Some(rel);
        } else if let Some(bytes) = catalogues.download_cover(&top).await {
            cover_path = crate::blobs::store_new_cover(&state, &id, &bytes).await;
        }
    }

    sqlx::query(
        "UPDATE book SET \
            subtitle = COALESCE(subtitle, ?), \
            description = COALESCE(description, ?), \
            isbn = COALESCE(isbn, ?), \
            publisher = COALESCE(publisher, ?), \
            published_year = COALESCE(published_year, ?), \
            page_count = COALESCE(page_count, ?), \
            cover_path = COALESCE(cover_path, ?), \
            language = COALESCE(language, ?), \
            updated_at = datetime('now') \
         WHERE id = ?",
    )
    .bind(&top.subtitle)
    .bind(&description)
    .bind(&top.isbn)
    .bind(&top.publisher)
    .bind(top.first_publish_year)
    .bind(top.page_count)
    .bind(&cover_path)
    .bind(&top.language)
    .bind(&id)
    .execute(&state.db)
    .await?;

    if need_author {
        for (position, name) in top.authors.iter().enumerate() {
            let author_id = id_for_name(&state, "author", name).await?;
            sqlx::query(
                "INSERT OR IGNORE INTO book_author (book_id, author_id, position) VALUES (?, ?, ?)",
            )
            .bind(&id)
            .bind(&author_id)
            .bind(position as i64)
            .execute(&state.db)
            .await?;
        }
    }
    if need_genre {
        for name in top
            .subjects
            .iter()
            .filter(|s| s.len() <= 28 && !s.contains(':'))
            .take(3)
        {
            let genre_id = id_for_name(&state, "genre", name).await?;
            sqlx::query("INSERT OR IGNORE INTO book_genre (book_id, genre_id) VALUES (?, ?)")
                .bind(&id)
                .bind(&genre_id)
                .execute(&state.db)
                .await?;
        }
    }

    Ok(Json(fetch_book(&state, &id).await?.0))
}

/// Fill a book's empty fields from its uploaded file's *name*, following the
/// `Author(s) - Title-Publisher (Year)` download convention (see
/// [`metadata::parse_filename`]). Authors are added only when the book has none;
/// year/publisher fill only when empty; and the title is rewritten only while it
/// is still the raw file name (i.e. the user hasn't set one), which then lets the
/// online lookup search a clean title. Called from the file-upload handler.
pub async fn apply_filename_metadata(
    state: &AppState,
    book_id: &str,
    filename: &str,
) -> AppResult<()> {
    let stem = std::path::Path::new(filename)
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or(filename)
        .to_string();
    let parsed = metadata::parse_filename(&stem);

    let book = fetch_book(state, book_id).await?.0;
    // Only tidy the title if it's still verbatim the uploaded file name.
    let new_title = match &parsed.title {
        Some(t) if book.title == stem && *t != stem => Some(t.clone()),
        _ => None,
    };

    sqlx::query(
        "UPDATE book SET \
            title = COALESCE(?, title), \
            publisher = COALESCE(publisher, ?), \
            published_year = COALESCE(published_year, ?), \
            updated_at = datetime('now') \
         WHERE id = ?",
    )
    .bind(&new_title)
    .bind(&parsed.publisher)
    .bind(parsed.year)
    .bind(book_id)
    .execute(&state.db)
    .await?;

    if !parsed.authors.is_empty() {
        let author_count: i64 =
            sqlx::query_scalar("SELECT COUNT(*) FROM book_author WHERE book_id = ?")
                .bind(book_id)
                .fetch_one(&state.db)
                .await?;
        if author_count == 0 {
            for (position, name) in parsed.authors.iter().enumerate() {
                let author_id = id_for_name(state, "author", name).await?;
                sqlx::query(
                    "INSERT OR IGNORE INTO book_author (book_id, author_id, position) \
                     VALUES (?, ?, ?)",
                )
                .bind(book_id)
                .bind(&author_id)
                .bind(position as i64)
                .execute(&state.db)
                .await?;
            }
        }
    }
    Ok(())
}

/// Get-or-create by name for the `author` / `genre` lookup tables. `table` is a
/// fixed literal from this module, never user input.
async fn id_for_name(state: &AppState, table: &str, name: &str) -> AppResult<String> {
    let name = name.trim();
    let existing: Option<String> = sqlx::query_scalar(sqlx::AssertSqlSafe(format!(
        "SELECT id FROM {table} WHERE name = ?"
    )))
    .bind(name)
    .fetch_optional(&state.db)
    .await?;
    if let Some(id) = existing {
        return Ok(id);
    }
    let id = uuid::Uuid::new_v4().to_string();
    sqlx::query(sqlx::AssertSqlSafe(format!(
        "INSERT INTO {table} (id, name) VALUES (?, ?)"
    )))
    .bind(&id)
    .bind(name)
    .execute(&state.db)
    .await?;
    Ok(id)
}
