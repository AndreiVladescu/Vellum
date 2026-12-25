//! `GET /api/capabilities` (plan 5 #6) — an unauthenticated, cheap-to-compute
//! handshake so the app can learn what a server actually supports before (or
//! instead of) discovering it via 404s. A phone that hasn't updated in months
//! can end up talking to a rebuilt server; this is how it finds out.

use axum::Json;
use axum::extract::State;
use serde::Serialize;

use crate::AppState;

/// The sync protocol's *shape* version — bump only for a breaking response
/// change (a field renamed or removed, a new one that's required), not for a
/// purely-additive one (older clients already ignore fields they don't know).
/// Nothing has ever advertised a protocol number before this, so there is no
/// prior "1" to be newer than — start here, not at the plan's illustrative 2.
const SYNC_PROTOCOL: u32 = 1;

#[derive(Serialize)]
pub struct Capabilities {
    pub server_version: &'static str,
    pub sync_protocol: u32,
    pub features: Vec<&'static str>,
}

/// Built from routes that actually exist in `lib.rs`, not from the plan's
/// example list — a capability handshake that claims a feature no route
/// backs is worse than not having one.
///
/// `mail` and `content_search` are the entries that are **not** constants: they
/// depend on whether this particular server has SMTP configured (plan 5 #31) and
/// whether it indexes book contents (`VELLUM_INDEX_TEXT`, plan 5 #32). That is
/// the whole reason a capability handshake exists — the app hides "Forgot
/// password?" and the "In book contents" search tab instead of offering buttons
/// that can only fail.
///
/// `shelf_sync`, `copy_sync`, `loan_sync` (plan 5 #4), and `batch_push`
/// (plan 5 #7) are the entries that became true after this handshake
/// shipped, exactly as its original commit predicted: shelves, physical
/// copies, and loan history all sync (`shelves.rs`, `physical_copies.rs`,
/// `loans.rs`), and `POST /books:batch` (`books::batch_upsert`) lets a large
/// first push skip one round trip per book.
///
/// `reading_progress` (plan 5 #5) is the subtle one: it advertises the
/// *separate, opt-in, per-device* channel in `reading.rs`, and emphatically
/// **not** reading state on the book row — that stays app-local-only, off the
/// LWW clock, and absent from `book`'s columns and payload (migration 0006,
/// CLAUDE.md, and the `book_upsert_ignores_reading_state` test that pins it).
const FEATURES: &[&str] = &[
    "delta_pull",
    "deletions",
    "groups",
    "shares",
    "share_links",
    "opds",
    "shelf_sync",
    "copy_sync",
    "loan_sync",
    "batch_push",
    "reading_progress",
    // Reading status on the personal channel (migration 0034): "finished",
    // "wishlist" and the dates that go with them, per user. Still not on the
    // `book` row — that is what migration 0006 settled, and this is the same
    // per-user channel `book_note` uses, for the same reason. Migration 0038
    // adds the rating to the same row, on its own clock; a client tells a
    // server that has it by the `rating_updated_at` key in each row, so it
    // needs no feature name of its own.
    "book_status",
    // Writing on the page (migration 0036): annotations of kind 'ink', with
    // their marks in the `ink` column. Advertised because a server without it
    // answers 400 to that kind — and a client that read *that* as "not
    // supported" would have to guess, while one that reads it as an error
    // reports a failed sync on every pass, for good.
    "ink_annotations",
    "layouts",
    "borrow_requests",
    // Live sync hints over SSE (plan 5 #8). Always on: the endpoint costs
    // nothing when nobody subscribes, and a client that can't use it simply
    // syncs at launch as before.
    "live_events",
    // Per-device app passwords for OPDS e-readers (migration 0039): a client
    // can offer "make one for this device" instead of the account password.
    "app_passwords",
    // KOReader's sync protocol under /koreader (migration 0042), fed by app
    // passwords made with `koreader: true`.
    "koreader_sync",
    // Two-factor sign-in (migration 0040). A client does not need this to
    // sign in — the login answer itself says when a code is owed — but it
    // lets one offer "turn on two-factor" only where it exists.
    "two_factor",
    // Audiobooks (migration 0043): m4b/m4a/mp3 uploads with their part
    // fields, audio in the delta pull behind `?audio=1`, and the
    // `audio_position`/`audio_duration` pair on reading_progress. A server
    // without it rejects audio uploads and drops the position, so the app
    // keeps audiobooks local there rather than failing every sync.
    "audiobooks",
    // Listening sittings (migration 0044): `kind`, `start_second` and
    // `end_second` on /api/sessions, and `?kinds=read,listen` on the list. A
    // server without it would store a listening sitting as reading time, so
    // the app keeps those sittings dirty until it sees this.
    "listening_sessions",
    // The "Up next" list (migration 0048), per user, on /api/up-next. Named so
    // the app can tell a server without it from a book the server does not
    // have: both answer a push with 404.
    "up_next",
    // Smart shelves (migration 0049): `rules` on a shelf, listed with
    // `?smart=1`. A server without it would drop the rules and keep an empty
    // shelf, so the app holds smart shelves back until it sees this.
    "smart_shelves",
    // A book's language (migration 0050). The app does not need this to push
    // one: a server without it ignores the field. It is how the app knows that
    // the languages it already holds are worth sending, once.
    "book_language",
];

pub async fn get(State(state): State<AppState>) -> Json<Capabilities> {
    let mut features = FEATURES.to_vec();
    if crate::mail::is_enabled(&state.mailer) {
        features.push("mail");
        // Send-to-device (plan 5 #53) exists only where mail does, but it is a
        // separate feature: a server may gain mail for password resets long
        // before a client learns to offer "send to my Kindle", and the client
        // should gate on the thing it actually calls.
        features.push("send_to_device");
    }
    if state.index_text {
        features.push("content_search");
    }
    Json(Capabilities {
        server_version: env!("CARGO_PKG_VERSION"),
        sync_protocol: SYNC_PROTOCOL,
        features,
    })
}
